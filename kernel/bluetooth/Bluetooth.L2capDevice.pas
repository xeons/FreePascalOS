{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  /dev/l2cap (PendingBluetoothAbi.inc has its requests): L2CAP channels
  for the Bluetooth service, as Linux's l2cap_sock.c gives bluetoothd
  its sockets. Each open is one endpoint: a channel it connected or
  attached, the fixed ATT channel of an LE link, or a listener.

  - Connect (l2cap_sock_connect): a basic mode channel on a BR/EDR link
    or an LE credit based one on an LE link (Bluetooth.L2cap), or the
    ATT channel of an LE link that is up; the link must be up (the
    service connects the device first, through /dev/bluetooth).
  - Listen (l2cap_sock_listen) adds a server for the PSM: incoming
    channels are taken, configured and queued on the listener until an
    open attaches them (l2cap_sock_accept's new socket), 10 s at most.
    Listening on the ATT channel queues each LE link's first ATT frame.
  - Received SDUs wait in the endpoint's queue (Bluetooth.FrameQueue,
    16 frames) for reads; the open is ready while one waits or the
    state changed.
  - Kept channels (ControlL2capKeep's tag) and handed-off ones
    (ControlL2capHandToA2dp: the A2DP source in Bluetooth.Audio owns the
    media channel then) outlive their open: a restarted service lists
    and attaches them, so a crash does not drop the signalling channel
    of a stream that plays.

  The stack's lock (the controller's) is taken first, then this
  device's; L2CAP calls back under the stack's lock.
}
unit Bluetooth.L2capDevice;

{$mode objfpc}
{$pointermath on}

interface

{ Creates /dev/l2cap (once) and takes the ATT channel. }
procedure CreateL2capDevice;
{ The thread, stack's lock held: incoming channels nobody took go. }
procedure CheckL2capDeviceTimeouts;

implementation

uses
  Abi.SystemCalls,
  PendingBluetoothAbi,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Clock,
  Io.Manager,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.Connections,
  Bluetooth.L2cap,
  Bluetooth.FrameQueue,
  Bluetooth.Audio,
  Debug.Output;

const
  OwnerOnly = $180;
  MaximumEndpoints = L2capMaximumEntries;
  MaximumListeners = 8;
  IncomingTimeoutMilliseconds = 10000;
  SlotBytes = L2capMaximumSdu;

type
  TEndpointKind = (EndpointChannel, EndpointAttribute);

  PListener = ^TListener;
  POpenState = ^TOpenState;

  PEndpoint = ^TEndpoint;
  TEndpoint = record
    InUse: Boolean;
    Id: LongWord;
    Kind: TEndpointKind;
    Channel: PL2capChannel;
    Connection: PConnection;
    Address: TBluetoothAddress;
    AddressType: Byte;
    Mode: Byte;
    Psm: Word;
    Cid: Word;
    Security: LongWord;
    State: LongWord;
    Status: LongWord;
    { The open that has it (nil: queued at a listener, or kept). }
    Owner: POpenState;
    Listener: PListener;
    IncomingAt: QWord;
    Tag: LongWord;
    HandedOff: Boolean;
    Changed: Boolean;
    { Given out by NextIncoming (not offered again). }
    Offered: Boolean;
    Queue: TFrameQueue;
  end;

  TListener = record
    InUse: Boolean;
    Psm: Word;
    Cid: Word;
    Le: Boolean;
    Mode: Byte;
    Security: LongWord;
    ReceiveMtu: Word;
    Owner: POpenState;
  end;

  TOpenState = record
    Ready: TEvent;
    Endpoint: PEndpoint;
    Listener: PListener;
  end;

var
  Created: Boolean;
  DeviceLock: TMutex;
  Endpoints: array[0..MaximumEndpoints - 1] of TEndpoint;
  Listeners: array[0..MaximumListeners - 1] of TListener;
  NextId: LongWord = 1;
  Handlers: TChannelHandlers;

{ --- Locking ------------------------------------------------------------------- }

function LockStack: PBluetoothController;
begin
  Result := BluetoothController;
  if Result <> nil then
    AcquireMutex(Result^.Lock);
  AcquireMutex(DeviceLock);
end;

procedure UnlockStack(Controller: PBluetoothController);
begin
  ReleaseMutex(DeviceLock);
  if Controller <> nil then
    ReleaseMutex(Controller^.Lock);
end;

{ L2CAP's calls come from the thread, and also from within a request
  that holds the lock already (a channel refused at once): taken only
  when this thread does not hold it. }
function EnterDevice: Boolean;
begin
  Result := not MutexIsOwnedByCurrentThread(DeviceLock);
  if Result then
    AcquireMutex(DeviceLock);
end;

procedure LeaveDevice(Entered: Boolean);
begin
  if Entered then
    ReleaseMutex(DeviceLock);
end;

{ --- Endpoints ----------------------------------------------------------------- }

function ListenerHasWaiting(Listener: PListener): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Listener = Listener) and
       (Endpoints[Index].Owner = nil) and (Endpoints[Index].State = L2capStateOpen) and
       not Endpoints[Index].Offered then
      Exit(True);
  Result := False;
end;

{ The open's ready event follows what it would read. }
procedure UpdateReady(Open: POpenState);
var
  Ready: Boolean;
begin
  if Open = nil then
    Exit;
  Ready := False;
  if Open^.Endpoint <> nil then
    Ready := (Open^.Endpoint^.Queue.Count > 0) or Open^.Endpoint^.Changed or
      (Open^.Endpoint^.State = L2capStateClosed)
  else if Open^.Listener <> nil then
    Ready := ListenerHasWaiting(Open^.Listener);
  if Ready then
    SignalEvent(Open^.Ready)
  else
    ResetEvent(Open^.Ready);
end;

procedure EndpointChanged(Endpoint: PEndpoint);
begin
  Endpoint^.Changed := True;
  if Endpoint^.Owner <> nil then
    UpdateReady(Endpoint^.Owner)
  else if (Endpoint^.Listener <> nil) and (Endpoint^.Listener^.Owner <> nil) then
    UpdateReady(Endpoint^.Listener^.Owner);
end;

function NewEndpoint: PEndpoint;
var
  Index: Integer;
  Storage: PByte;
begin
  Result := nil;
  for Index := 0 to MaximumEndpoints - 1 do
    if not Endpoints[Index].InUse then
    begin
      Result := @Endpoints[Index];
      Break;
    end;
  if Result = nil then
    Exit;
  Storage := AllocateKernelMemory(FrameQueueBytes(L2capKeptFrames, SlotBytes));
  if Storage = nil then
    Exit(nil);
  ZeroMemory(Result, SizeOf(TEndpoint));
  StartFrameQueue(Result^.Queue, Storage, L2capKeptFrames, SlotBytes);
  Result^.InUse := True;
  Result^.Id := NextId;
  Inc(NextId);
  if NextId = 0 then
    NextId := 1;
end;

procedure FreeEndpoint(Endpoint: PEndpoint);
begin
  if Endpoint^.Queue.Storage <> nil then
    FreeKernelMemory(Endpoint^.Queue.Storage);
  if Endpoint^.Owner <> nil then
    Endpoint^.Owner^.Endpoint := nil;
  Endpoint^.InUse := False;
end;

function EndpointById(Id: LongWord): PEndpoint;
var
  Index: Integer;
begin
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Id = Id) then
      Exit(@Endpoints[Index]);
  Result := nil;
end;

function ListenerFor(Psm: Word; Le: Boolean; Cid: Word): PListener;
var
  Index: Integer;
begin
  for Index := 0 to MaximumListeners - 1 do
    if Listeners[Index].InUse and (Listeners[Index].Le = Le) and (Listeners[Index].Psm = Psm) and
       (Listeners[Index].Cid = Cid) then
      Exit(@Listeners[Index]);
  Result := nil;
end;

{ An endpoint that lost its channel and has no open goes. }
procedure EndpointClosed(Endpoint: PEndpoint; Status: LongWord);
begin
  Endpoint^.Channel := nil;
  Endpoint^.Connection := nil;
  Endpoint^.HandedOff := False;
  Endpoint^.State := L2capStateClosed;
  if Status <> 0 then
    Endpoint^.Status := Status;
  if Endpoint^.Owner = nil then
    FreeEndpoint(Endpoint)
  else
    EndpointChanged(Endpoint);
end;

{ --- L2CAP's calls ------------------------------------------------------------ }

procedure ChannelOpened(Channel: PL2capChannel);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  Endpoint := PEndpoint(Channel^.Context);
  if (Endpoint <> nil) and Endpoint^.InUse and (Endpoint^.Channel = Channel) then
  begin
    Endpoint^.State := L2capStateOpen;
    Endpoint^.IncomingAt := UptimeMilliseconds;
    EndpointChanged(Endpoint);
  end;
  LeaveDevice(Entered);
end;

procedure ChannelReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  Endpoint := PEndpoint(Channel^.Context);
  if (Endpoint <> nil) and Endpoint^.InUse and (Endpoint^.Channel = Channel) then
  begin
    { Data nil: credits came (a writer may go on). }
    if Data <> nil then
      PutFrame(Endpoint^.Queue, Data, Length);
    if Endpoint^.Owner <> nil then
      UpdateReady(Endpoint^.Owner);
  end;
  LeaveDevice(Entered);
end;

procedure ChannelClosed(Channel: PL2capChannel);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  Endpoint := PEndpoint(Channel^.Context);
  if (Endpoint <> nil) and Endpoint^.InUse and (Endpoint^.Channel = Channel) then
    EndpointClosed(Endpoint, Channel^.CloseStatus);
  LeaveDevice(Entered);
end;

{ The A2DP source let a handed-off media channel go (it closed). }
procedure MediaGone(Context: Pointer);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  Endpoint := PEndpoint(Context);
  if (Endpoint <> nil) and Endpoint^.InUse and Endpoint^.HandedOff then
    EndpointClosed(Endpoint, 0);
  LeaveDevice(Entered);
end;

function AcceptIncoming(Channel: PL2capChannel): Boolean;
var
  Entered: Boolean;
  Listener: PListener;
  Endpoint: PEndpoint;
begin
  Result := False;
  Entered := EnterDevice;
  Listener := ListenerFor(Channel^.Psm, Channel^.Connection^.IsLe, 0);
  if Listener <> nil then
  begin
    Endpoint := NewEndpoint;
    if Endpoint <> nil then
    begin
      Endpoint^.Kind := EndpointChannel;
      Endpoint^.Channel := Channel;
      Endpoint^.Connection := Channel^.Connection;
      Endpoint^.Address := Channel^.Connection^.Address;
      Endpoint^.AddressType := Channel^.Connection^.AddressType;
      Endpoint^.Psm := Channel^.Psm;
      Endpoint^.Mode := Listener^.Mode;
      Endpoint^.Security := Listener^.Security;
      Endpoint^.State := L2capStateConnecting;
      Endpoint^.Listener := Listener;
      Endpoint^.IncomingAt := UptimeMilliseconds;
      Channel^.Security := Listener^.Security;
      if Listener^.ReceiveMtu <> 0 then
        Channel^.ReceiveMtu := Listener^.ReceiveMtu;
      Channel^.Handlers := @Handlers;
      Channel^.Context := Endpoint;
      Result := True;
    end;
  end;
  LeaveDevice(Entered);
end;

function AttributeEndpointOf(Connection: PConnection): PEndpoint;
var
  Index: Integer;
begin
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Kind = EndpointAttribute) and
       (Endpoints[Index].Connection = Connection) then
      Exit(@Endpoints[Index]);
  Result := nil;
end;

procedure AttributeFrame(Connection: PConnection; Data: PByte; Length: LongWord);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
  Listener: PListener;
begin
  Entered := EnterDevice;
  Endpoint := AttributeEndpointOf(Connection);
  if Endpoint = nil then
  begin
    { The ATT listener (bluetoothd's) hears of the link with its first
      frame. }
    Listener := ListenerFor(0, True, L2capCidAttribute);
    if Listener <> nil then
    begin
      Endpoint := NewEndpoint;
      if Endpoint <> nil then
      begin
        Endpoint^.Kind := EndpointAttribute;
        Endpoint^.Connection := Connection;
        Endpoint^.Address := Connection^.Address;
        Endpoint^.AddressType := Connection^.AddressType;
        Endpoint^.Cid := L2capCidAttribute;
        Endpoint^.State := L2capStateOpen;
        Endpoint^.Listener := Listener;
        Endpoint^.IncomingAt := UptimeMilliseconds;
      end;
    end;
  end;
  if Endpoint <> nil then
  begin
    PutFrame(Endpoint^.Queue, Data, Length);
    if Endpoint^.Owner <> nil then
      UpdateReady(Endpoint^.Owner)
    else
      EndpointChanged(Endpoint);
  end;
  LeaveDevice(Entered);
end;

procedure LinkGone(Connection: PConnection);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  repeat
    Endpoint := AttributeEndpointOf(Connection);
    if Endpoint <> nil then
      EndpointClosed(Endpoint, HciConnectionTimeout);
  until Endpoint = nil;
  LeaveDevice(Entered);
end;

procedure CheckL2capDeviceTimeouts;
var
  Index: Integer;
  Endpoint: PEndpoint;
  Now: QWord;
  Entered: Boolean;
begin
  Now := UptimeMilliseconds;
  Entered := EnterDevice;
  for Index := 0 to MaximumEndpoints - 1 do
  begin
    Endpoint := @Endpoints[Index];
    if not Endpoint^.InUse or (Endpoint^.Owner <> nil) or (Endpoint^.Listener = nil) or
       (Now - Endpoint^.IncomingAt <= IncomingTimeoutMilliseconds) then
      Continue;
    if Endpoint^.Channel <> nil then
      CloseL2capChannel(Endpoint^.Channel);
    FreeEndpoint(Endpoint);
  end;
  LeaveDevice(Entered);
end;

{ --- Requests ---------------------------------------------------------------- }

function LinkTo(const Address: TBluetoothAddress; AddressType: Byte): PConnection;
var
  Device: PKnownDevice;
begin
  Result := nil;
  Device := FindKnownDevice(Address, AddressType);
  if Device <> nil then
    Result := ConnectionForDevice(Device);
  if Result = nil then
    Result := ConnectionByAddress(Address);
end;

function ConnectEndpoint(Open: POpenState; const Request: TAbiL2capConnect): LongInt;
var
  Address: TBluetoothAddress;
  Connection: PConnection;
  Endpoint: PEndpoint;
begin
  if (Open^.Endpoint <> nil) or (Open^.Listener <> nil) then
    Exit(ErrorBusy);
  Move(Request.Address[0], Address[0], 6);
  Connection := LinkTo(Address, Request.AddressType);
  if Connection = nil then
    Exit(ErrorNotFound);
  if Request.Cid = L2capCidAttribute then
  begin
    if not Connection^.IsLe then
      Exit(ErrorInvalidArgument);
    if AttributeEndpointOf(Connection) <> nil then
      Exit(ErrorExists);
  end
  else if (Request.Cid <> 0) or ((Request.Mode = L2capModeLeFlowControl) <> Connection^.IsLe) then
    Exit(ErrorInvalidArgument);
  Endpoint := NewEndpoint;
  if Endpoint = nil then
    Exit(ErrorNoSpace);
  Endpoint^.Connection := Connection;
  Endpoint^.Address := Connection^.Address;
  Endpoint^.AddressType := Connection^.AddressType;
  Endpoint^.Mode := Request.Mode;
  Endpoint^.Psm := Request.Psm;
  Endpoint^.Cid := Request.Cid;
  Endpoint^.Security := Request.Security;
  Endpoint^.Owner := Open;
  Open^.Endpoint := Endpoint;
  if Request.Cid = L2capCidAttribute then
  begin
    Endpoint^.Kind := EndpointAttribute;
    Endpoint^.State := L2capStateOpen;
    EndpointChanged(Endpoint);
    Exit(ErrorNone);
  end;
  Endpoint^.Kind := EndpointChannel;
  Endpoint^.State := L2capStateConnecting;
  Endpoint^.Channel := OpenL2capChannelWith(Connection, Request.Psm, Request.Mode, Request.Security,
    Request.ReceiveMtu, @Handlers, Endpoint);
  if Endpoint^.Channel = nil then
  begin
    Open^.Endpoint := nil;
    Endpoint^.Owner := nil;
    FreeEndpoint(Endpoint);
    Exit(ErrorNoSpace);
  end;
  Result := ErrorNone;
end;

function Listen(Open: POpenState; const Request: TAbiL2capListen): LongInt;
var
  Index: Integer;
  Listener: PListener;
  Le: Boolean;
begin
  if (Open^.Endpoint <> nil) or (Open^.Listener <> nil) then
    Exit(ErrorBusy);
  Le := (Request.Mode = L2capModeLeFlowControl) or (Request.Cid = L2capCidAttribute);
  if (Request.Cid <> 0) and (Request.Cid <> L2capCidAttribute) then
    Exit(ErrorInvalidArgument);
  if ListenerFor(Request.Psm, Le, Request.Cid) <> nil then
    Exit(ErrorAddressInUse);
  Listener := nil;
  for Index := 0 to MaximumListeners - 1 do
    if not Listeners[Index].InUse then
    begin
      Listener := @Listeners[Index];
      Break;
    end;
  if Listener = nil then
    Exit(ErrorNoSpace);
  { A PSM the kernel serves (HID's) is in the server table already. }
  if (Request.Cid = 0) and not AddL2capServer(Request.Psm, Le, @AcceptIncoming) then
    Exit(ErrorAddressInUse);
  ZeroMemory(Listener, SizeOf(TListener));
  Listener^.InUse := True;
  Listener^.Psm := Request.Psm;
  Listener^.Cid := Request.Cid;
  Listener^.Le := Le;
  Listener^.Mode := Request.Mode;
  Listener^.Security := Request.Security;
  Listener^.ReceiveMtu := Request.ReceiveMtu;
  Listener^.Owner := Open;
  Open^.Listener := Listener;
  Result := ErrorNone;
end;

procedure FillEntry(Endpoint: PEndpoint; out Entry: TAbiL2capEntry);
begin
  ZeroMemory(@Entry, SizeOf(Entry));
  Entry.Id := Endpoint^.Id;
  Move(Endpoint^.Address[0], Entry.Address[0], 6);
  Entry.AddressType := Endpoint^.AddressType;
  Entry.Mode := Endpoint^.Mode;
  Entry.Psm := Endpoint^.Psm;
  Entry.Cid := Endpoint^.Cid;
  Entry.Tag := Endpoint^.Tag;
  if Endpoint^.Listener <> nil then
    Entry.Flags := Entry.Flags or L2capEntryIncoming;
  if Endpoint^.Tag <> 0 then
    Entry.Flags := Entry.Flags or L2capEntryKept;
  if Endpoint^.HandedOff then
  begin
    Entry.Flags := Entry.Flags or L2capEntryHandedOff;
    if MediaChannelStreaming(Endpoint^.Channel) then
      Entry.Flags := Entry.Flags or L2capEntryStreaming;
  end;
end;

function NextIncoming(Open: POpenState; var Request: TIoRequest): LongInt;
var
  Index: Integer;
  Oldest: PEndpoint;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiL2capEntry)) then
    Exit(ErrorInvalidArgument);
  if Open^.Listener = nil then
    Exit(ErrorInvalidArgument);
  Oldest := nil;
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Listener = Open^.Listener) and
       (Endpoints[Index].Owner = nil) and (Endpoints[Index].State = L2capStateOpen) and
       not Endpoints[Index].Offered and ((Oldest = nil) or (Endpoints[Index].IncomingAt < Oldest^.IncomingAt)) then
      Oldest := @Endpoints[Index];
  if Oldest = nil then
  begin
    UpdateReady(Open);
    Exit(ErrorWouldBlock);
  end;
  FillEntry(Oldest, PAbiL2capEntry(Request.Buffer)^);
  { Handed out once: not offered again while it waits for its Attach. }
  Oldest^.Offered := True;
  Oldest^.IncomingAt := UptimeMilliseconds;
  UpdateReady(Open);
  Result := ErrorNone;
end;

function Attach(Open: POpenState; Id: LongWord): LongInt;
var
  Endpoint: PEndpoint;
begin
  if (Open^.Endpoint <> nil) or (Open^.Listener <> nil) then
    Exit(ErrorBusy);
  Endpoint := EndpointById(Id);
  if (Endpoint = nil) or (Endpoint^.Owner <> nil) then
    Exit(ErrorNotFound);
  Endpoint^.Owner := Open;
  Endpoint^.Listener := nil;
  Endpoint^.Changed := True;
  Open^.Endpoint := Endpoint;
  UpdateReady(Open);
  Result := ErrorNone;
end;

function ListKept(var Request: TIoRequest): LongInt;
var
  List: PAbiL2capList;
  Index: Integer;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiL2capList)) then
    Exit(ErrorInvalidArgument);
  List := PAbiL2capList(Request.Buffer);
  ZeroMemory(List, SizeOf(TAbiL2capList));
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Owner = nil) and (Endpoints[Index].Listener = nil) and
       (List^.Count < L2capMaximumEntries) then
    begin
      FillEntry(@Endpoints[Index], List^.Entries[List^.Count]);
      Inc(List^.Count);
    end;
  Result := ErrorNone;
end;

function GetInfo(Open: POpenState; var Request: TIoRequest): LongInt;
var
  Info: PAbiL2capInfo;
  Endpoint: PEndpoint;
  Entry: TAbiL2capEntry;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiL2capInfo)) then
    Exit(ErrorInvalidArgument);
  Info := PAbiL2capInfo(Request.Buffer);
  ZeroMemory(Info, SizeOf(TAbiL2capInfo));
  Result := ErrorNone;
  if Open^.Listener <> nil then
  begin
    Info^.State := L2capStateListening;
    Info^.Psm := Open^.Listener^.Psm;
    Info^.LocalCid := Open^.Listener^.Cid;
    Info^.Mode := Open^.Listener^.Mode;
    Info^.Security := Open^.Listener^.Security;
    Exit;
  end;
  Endpoint := Open^.Endpoint;
  if Endpoint = nil then
    Exit;
  Info^.State := Endpoint^.State;
  Info^.Status := Endpoint^.Status;
  Move(Endpoint^.Address[0], Info^.Address[0], 6);
  Info^.AddressType := Endpoint^.AddressType;
  Info^.Mode := Endpoint^.Mode;
  Info^.Psm := Endpoint^.Psm;
  Info^.Security := Endpoint^.Security;
  Info^.Tag := Endpoint^.Tag;
  FillEntry(Endpoint, Entry);
  Info^.Flags := Entry.Flags;
  if Endpoint^.Kind = EndpointAttribute then
  begin
    Info^.LocalCid := L2capCidAttribute;
    Info^.RemoteCid := L2capCidAttribute;
    Info^.SendMtu := L2capMaximumSdu;
    Info^.ReceiveMtu := L2capMaximumSdu;
  end
  else if Endpoint^.Channel <> nil then
  begin
    Info^.LocalCid := Endpoint^.Channel^.LocalChannel;
    Info^.RemoteCid := Endpoint^.Channel^.RemoteChannel;
    Info^.ReceiveMtu := Endpoint^.Channel^.ReceiveMtu;
    if Endpoint^.Mode = L2capModeLeFlowControl then
    begin
      Info^.SendMtu := Endpoint^.Channel^.Flow.RemoteMtu;
      Info^.RemoteMps := Endpoint^.Channel^.Flow.RemoteMps;
      Info^.SendCredits := Word(Endpoint^.Channel^.Flow.TransmitCredits);
    end
    else
      Info^.SendMtu := Endpoint^.Channel^.RemoteMtu;
  end;
  Endpoint^.Changed := False;
  UpdateReady(Open);
end;

procedure DisconnectEndpoint(Open: POpenState);
var
  Endpoint: PEndpoint;
begin
  Endpoint := Open^.Endpoint;
  if Endpoint = nil then
    Exit;
  if Endpoint^.HandedOff then
    ReleaseMediaChannel(Endpoint^.Channel);
  if Endpoint^.Channel <> nil then
    CloseL2capChannel(Endpoint^.Channel);
  Endpoint^.Channel := nil;
  Endpoint^.HandedOff := False;
  Endpoint^.Tag := 0;
  Endpoint^.State := L2capStateClosed;
  EndpointChanged(Endpoint);
end;

function HandToA2dp(Open: POpenState; var Request: TIoRequest): LongInt;
var
  Endpoint: PEndpoint;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiA2dpConfiguration)) then
    Exit(ErrorInvalidArgument);
  Endpoint := Open^.Endpoint;
  if (Endpoint = nil) or (Endpoint^.Kind <> EndpointChannel) or (Endpoint^.State <> L2capStateOpen) or
     (Endpoint^.Mode <> L2capModeBasic) or Endpoint^.HandedOff then
    Exit(ErrorInvalidArgument);
  if not TakeMediaChannel(Endpoint^.Channel, PAbiA2dpConfiguration(Request.Buffer)^, @MediaGone, Endpoint) then
    Exit(ErrorBusy);
  Endpoint^.HandedOff := True;
  ClearFrames(Endpoint^.Queue);
  Result := ErrorNone;
end;

function GetA2dp(Open: POpenState; var Request: TIoRequest): LongInt;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiA2dpConfiguration)) then
    Exit(ErrorInvalidArgument);
  if (Open^.Endpoint = nil) or not Open^.Endpoint^.HandedOff or
     not GetMediaConfiguration(Open^.Endpoint^.Channel, PAbiA2dpConfiguration(Request.Buffer)^) then
    Exit(ErrorNotFound);
  Result := ErrorNone;
end;

{ --- Dispatch ----------------------------------------------------------------- }

function OpenL2cap(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
begin
  Open := AllocateZeroedKernelMemory(SizeOf(TOpenState));
  if Open = nil then
    Exit(ErrorOutOfMemory);
  InitializeEvent(Open^.Ready, EventKindNotification, False);
  Request.OpenFile^.Context := Open;
  Request.OpenFile^.ReadyEvent := @Open^.Ready;
  Result := ErrorNone;
end;

function CloseL2cap(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
  Controller: PBluetoothController;
  Endpoint: PEndpoint;
  Index: Integer;
begin
  Open := POpenState(Request.OpenFile^.Context);
  Request.OpenFile^.ReadyEvent := nil;
  Request.OpenFile^.Context := nil;
  if Open = nil then
    Exit(ErrorNone);
  Controller := LockStack;
  Endpoint := Open^.Endpoint;
  if Endpoint <> nil then
  begin
    Endpoint^.Owner := nil;
    Open^.Endpoint := nil;
    if (Endpoint^.State = L2capStateClosed) or ((Endpoint^.Tag = 0) and not Endpoint^.HandedOff) then
    begin
      { Not kept: the channel closes with its open (the socket's release). }
      if Endpoint^.Channel <> nil then
        CloseL2capChannel(Endpoint^.Channel);
      FreeEndpoint(Endpoint);
    end;
  end;
  if Open^.Listener <> nil then
  begin
    if Open^.Listener^.Cid = 0 then
      RemoveL2capServer(Open^.Listener^.Psm, Open^.Listener^.Le);
    for Index := 0 to MaximumEndpoints - 1 do
      if Endpoints[Index].InUse and (Endpoints[Index].Listener = Open^.Listener) and
         (Endpoints[Index].Owner = nil) then
      begin
        if Endpoints[Index].Channel <> nil then
          CloseL2capChannel(Endpoints[Index].Channel);
        FreeEndpoint(@Endpoints[Index]);
      end;
    Open^.Listener^.InUse := False;
    Open^.Listener := nil;
  end;
  UnlockStack(Controller);
  FreeKernelMemory(Open);
  Result := ErrorNone;
end;

function ReadL2cap(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
  Controller: PBluetoothController;
  Length: LongInt;
begin
  Open := POpenState(Request.OpenFile^.Context);
  Request.Information := 0;
  Controller := LockStack;
  Result := ErrorWouldBlock;
  if (Open = nil) or (Open^.Endpoint = nil) then
    Result := ErrorInvalidArgument
  else
  begin
    Length := PeekFrameLength(Open^.Endpoint^.Queue);
    if (Length >= 0) and (QWord(Length) > Request.Length) then
      Result := ErrorInvalidArgument
    else if Length >= 0 then
    begin
      TakeFrame(Open^.Endpoint^.Queue, PByte(Request.Buffer), Request.Length);
      Request.Information := Length;
      Result := ErrorNone;
    end
    else if Open^.Endpoint^.State = L2capStateClosed then
      Result := ErrorNone;
    UpdateReady(Open);
  end;
  UnlockStack(Controller);
end;

function WriteL2cap(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
  Controller: PBluetoothController;
  Endpoint: PEndpoint;
begin
  Open := POpenState(Request.OpenFile^.Context);
  Request.Information := 0;
  Controller := LockStack;
  Endpoint := nil;
  if Open <> nil then
    Endpoint := Open^.Endpoint;
  if (Endpoint = nil) or Endpoint^.HandedOff or (Request.Length > L2capMaximumSdu) then
    Result := ErrorInvalidArgument
  else if Endpoint^.State <> L2capStateOpen then
    Result := ErrorBrokenPipe
  else if Endpoint^.Kind = EndpointAttribute then
  begin
    if SendAttributeFrame(Endpoint^.Connection, PByte(Request.Buffer), Request.Length) then
      Result := ErrorNone
    else
      Result := ErrorWouldBlock;
  end
  else if not ChannelCanSend(Endpoint^.Channel, Request.Length) then
    Result := ErrorWouldBlock
  else if SendOnChannel(Endpoint^.Channel, PByte(Request.Buffer), Request.Length) then
    Result := ErrorNone
  else
    Result := ErrorWouldBlock;
  if Result = ErrorNone then
  begin
    Request.Information := Request.Length;
    if Controller <> nil then
      WakeController(Controller);
  end;
  UnlockStack(Controller);
end;

function ControlL2cap(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
  Controller: PBluetoothController;
begin
  Open := POpenState(Request.OpenFile^.Context);
  Request.Information := 0;
  if Open = nil then
    Exit(ErrorInvalidArgument);
  Controller := LockStack;
  if (Controller = nil) and ((Request.ControlCode = ControlL2capConnect) or
     (Request.ControlCode = ControlL2capListen) or (Request.ControlCode = ControlL2capHandToA2dp)) then
  begin
    UnlockStack(Controller);
    Exit(ErrorNotFound);
  end;
  case Request.ControlCode of
    ControlL2capConnect:
      if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiL2capConnect)) then
        Result := ErrorInvalidArgument
      else
        Result := ConnectEndpoint(Open, PAbiL2capConnect(Request.Buffer)^);
    ControlL2capListen:
      if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiL2capListen)) then
        Result := ErrorInvalidArgument
      else
        Result := Listen(Open, PAbiL2capListen(Request.Buffer)^);
    ControlL2capNextIncoming:
      Result := NextIncoming(Open, Request);
    ControlL2capAttach:
      Result := Attach(Open, LongWord(Request.ControlArgument));
    ControlL2capGetInfo:
      Result := GetInfo(Open, Request);
    ControlL2capKeep:
      if Open^.Endpoint = nil then
        Result := ErrorInvalidArgument
      else
      begin
        Open^.Endpoint^.Tag := LongWord(Request.ControlArgument);
        Result := ErrorNone;
      end;
    ControlL2capListKept:
      Result := ListKept(Request);
    ControlL2capDisconnect:
      begin
        DisconnectEndpoint(Open);
        Result := ErrorNone;
      end;
    ControlL2capHandToA2dp:
      Result := HandToA2dp(Open, Request);
    ControlL2capSetStreaming:
      if (Open^.Endpoint = nil) or not Open^.Endpoint^.HandedOff then
        Result := ErrorInvalidArgument
      else
      begin
        SetMediaStreaming(Open^.Endpoint^.Channel, Request.ControlArgument <> 0);
        Result := ErrorNone;
      end;
    ControlL2capGetA2dp:
      Result := GetA2dp(Open, Request);
  else
    Result := ErrorUnsupported;
  end;
  if Controller <> nil then
    WakeController(Controller);
  UnlockStack(Controller);
end;

procedure CreateL2capDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  if Created then
    Exit;
  Created := True;
  InitializeMutex(DeviceLock);
  Handlers.Opened := @ChannelOpened;
  Handlers.Received := @ChannelReceived;
  Handlers.Closed := @ChannelClosed;
  AttributeFrameHandler := @AttributeFrame;
  LinkGoneHandler := @LinkGone;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenL2cap;
  Dispatch[IoFunctionClose] := @CloseL2cap;
  Dispatch[IoFunctionRead] := @ReadL2cap;
  Dispatch[IoFunctionWrite] := @WriteL2cap;
  Dispatch[IoFunctionControl] := @ControlL2cap;
  Driver := CreateDriver('l2cap', Dispatch);
  if CreateDevice(Driver, 'l2cap', DeviceKindCharacter, OwnerOnly, 0) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWriteLine('could not create /dev/l2cap');
    DebugEndMessage;
  end;
end;

end.
