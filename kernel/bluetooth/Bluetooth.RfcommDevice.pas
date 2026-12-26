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
  /dev/rfcomm (PendingBluetoothAbi.inc has its requests): RFCOMM
  channels for the Bluetooth service (the hands-free gateway's AT
  channel), as Linux's rfcomm/sock.c gives them to user space. Each
  open is one DLC or a listener on a server channel; the requests are
  /dev/l2cap's (Bluetooth.L2capDevice): connect, listen, the next
  incoming one and attach, keep with a tag so the DLC outlives its open
  (a restarted service takes the headset's service level connection
  back), the kept list, disconnect. Frames wait in the open's queue
  (Bluetooth.FrameQueue) for reads; the multiplexer (Bluetooth.Rfcomm)
  is the kernel's.

  The stack's lock (the controller's) is taken first, then this
  device's.
}
unit Bluetooth.RfcommDevice;

{$mode objfpc}
{$pointermath on}

interface

{ Creates /dev/rfcomm (once). }
procedure CreateRfcommDevice;
{ The thread, stack's lock held: incoming DLCs nobody took go. }
procedure CheckRfcommDeviceTimeouts;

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
  Bluetooth.Rfcomm,
  Bluetooth.FrameQueue,
  Debug.Output;

const
  OwnerOnly = $180;
  MaximumEndpoints = RfcommMaximumEntries;
  MaximumListeners = 4;
  IncomingTimeoutMilliseconds = 10000;
  QueueFrames = 16;
  SlotBytes = 1024;

type
  POpenState = ^TOpenState;
  PListener = ^TListener;

  PEndpoint = ^TEndpoint;
  TEndpoint = record
    InUse: Boolean;
    Id: LongWord;
    Channel: PRfcommChannel;
    Address: TBluetoothAddress;
    AddressType: Byte;
    ServerChannel: Byte;
    State: LongWord;
    Status: LongWord;
    Owner: POpenState;
    Listener: PListener;
    IncomingAt: QWord;
    Offered: Boolean;
    Tag: LongWord;
    Changed: Boolean;
    Queue: TFrameQueue;
  end;

  TListener = record
    InUse: Boolean;
    ServerChannel: Byte;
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
  Handlers: TRfcommHandlers;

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

function ListenerHasWaiting(Listener: PListener): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Listener = Listener) and (Endpoints[Index].Owner = nil) and
       (Endpoints[Index].State = L2capStateOpen) and not Endpoints[Index].Offered then
      Exit(True);
  Result := False;
end;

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
  Storage := AllocateKernelMemory(FrameQueueBytes(QueueFrames, SlotBytes));
  if Storage = nil then
    Exit(nil);
  ZeroMemory(Result, SizeOf(TEndpoint));
  StartFrameQueue(Result^.Queue, Storage, QueueFrames, SlotBytes);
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

procedure CloseChannelOf(Endpoint: PEndpoint);
begin
  if Endpoint^.Channel = nil then
    Exit;
  Endpoint^.Channel^.Context := nil;
  CloseRfcommChannel(Endpoint^.Channel);
  Endpoint^.Channel := nil;
end;

procedure EndpointClosed(Endpoint: PEndpoint);
begin
  Endpoint^.Channel := nil;
  Endpoint^.State := L2capStateClosed;
  if Endpoint^.Owner = nil then
    FreeEndpoint(Endpoint)
  else
    EndpointChanged(Endpoint);
end;

{ --- RFCOMM's calls ----------------------------------------------------------- }

function EndpointOf(Channel: PRfcommChannel): PEndpoint;
begin
  Result := PEndpoint(Channel^.Context);
  if (Result <> nil) and (not Result^.InUse or (Result^.Channel <> Channel)) then
    Result := nil;
end;

procedure DlcOpened(Channel: PRfcommChannel);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  Endpoint := EndpointOf(Channel);
  if Endpoint <> nil then
  begin
    Endpoint^.State := L2capStateOpen;
    Endpoint^.IncomingAt := UptimeMilliseconds;
    EndpointChanged(Endpoint);
  end;
  LeaveDevice(Entered);
end;

procedure DlcReceived(Channel: PRfcommChannel; Data: PByte; Length: LongWord);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  Endpoint := EndpointOf(Channel);
  if Endpoint <> nil then
  begin
    PutFrame(Endpoint^.Queue, Data, Length);
    UpdateReady(Endpoint^.Owner);
  end;
  LeaveDevice(Entered);
end;

procedure DlcClosed(Channel: PRfcommChannel);
var
  Entered: Boolean;
  Endpoint: PEndpoint;
begin
  Entered := EnterDevice;
  Endpoint := EndpointOf(Channel);
  if Endpoint <> nil then
    EndpointClosed(Endpoint);
  LeaveDevice(Entered);
end;

function ListenerFor(ServerChannel: Byte): PListener;
var
  Index: Integer;
begin
  for Index := 0 to MaximumListeners - 1 do
    if Listeners[Index].InUse and (Listeners[Index].ServerChannel = ServerChannel) then
      Exit(@Listeners[Index]);
  Result := nil;
end;

function AcceptDlc(Channel: PRfcommChannel): Boolean;
var
  Entered: Boolean;
  Listener: PListener;
  Endpoint: PEndpoint;
begin
  Result := False;
  Entered := EnterDevice;
  Listener := ListenerFor(Channel^.ServerChannel);
  if (Listener <> nil) and IsPaired(Channel^.Connection^.Device) then
  begin
    Endpoint := NewEndpoint;
    if Endpoint <> nil then
    begin
      Endpoint^.Channel := Channel;
      Endpoint^.Address := Channel^.Connection^.Address;
      Endpoint^.AddressType := Channel^.Connection^.AddressType;
      Endpoint^.ServerChannel := Channel^.ServerChannel;
      Endpoint^.State := L2capStateConnecting;
      Endpoint^.Listener := Listener;
      Endpoint^.IncomingAt := UptimeMilliseconds;
      Channel^.Handlers := @Handlers;
      Channel^.Context := Endpoint;
      Result := True;
    end;
  end;
  LeaveDevice(Entered);
end;

procedure CheckRfcommDeviceTimeouts;
var
  Entered: Boolean;
  Index: Integer;
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  Entered := EnterDevice;
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Owner = nil) and (Endpoints[Index].Listener <> nil) and
       (Now - Endpoints[Index].IncomingAt > IncomingTimeoutMilliseconds) then
    begin
      CloseChannelOf(@Endpoints[Index]);
      FreeEndpoint(@Endpoints[Index]);
    end;
  LeaveDevice(Entered);
end;

{ --- Requests ---------------------------------------------------------------- }

function ConnectEndpoint(Open: POpenState; const Request: TAbiRfcommConnect): LongInt;
var
  Address: TBluetoothAddress;
  Connection: PConnection;
  Device: PKnownDevice;
  Endpoint: PEndpoint;
begin
  if (Open^.Endpoint <> nil) or (Open^.Listener <> nil) then
    Exit(ErrorBusy);
  if (Request.Channel < 1) or (Request.Channel > 30) then
    Exit(ErrorInvalidArgument);
  Move(Request.Address[0], Address[0], 6);
  Connection := nil;
  Device := FindKnownDevice(Address, Request.AddressType);
  if Device <> nil then
    Connection := ConnectionForDevice(Device);
  if Connection = nil then
    Connection := ConnectionByAddress(Address);
  if (Connection = nil) or Connection^.IsLe then
    Exit(ErrorNotFound);
  Endpoint := NewEndpoint;
  if Endpoint = nil then
    Exit(ErrorNoSpace);
  Endpoint^.Address := Connection^.Address;
  Endpoint^.AddressType := Connection^.AddressType;
  Endpoint^.ServerChannel := Request.Channel;
  Endpoint^.State := L2capStateConnecting;
  Endpoint^.Owner := Open;
  Open^.Endpoint := Endpoint;
  Endpoint^.Channel := OpenRfcommChannel(Connection, Request.Channel, @Handlers, Endpoint);
  if Endpoint^.Channel = nil then
  begin
    Open^.Endpoint := nil;
    Endpoint^.Owner := nil;
    FreeEndpoint(Endpoint);
    Exit(ErrorNoSpace);
  end;
  Result := ErrorNone;
end;

function Listen(Open: POpenState; const Request: TAbiRfcommConnect): LongInt;
var
  Index: Integer;
  Listener: PListener;
begin
  if (Open^.Endpoint <> nil) or (Open^.Listener <> nil) then
    Exit(ErrorBusy);
  if (Request.Channel < 1) or (Request.Channel > 30) then
    Exit(ErrorInvalidArgument);
  if ListenerFor(Request.Channel) <> nil then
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
  RegisterRfcommServer(Request.Channel, @AcceptDlc);
  Listener^.InUse := True;
  Listener^.ServerChannel := Request.Channel;
  Listener^.Owner := Open;
  Open^.Listener := Listener;
  Result := ErrorNone;
end;

procedure FillEntry(Endpoint: PEndpoint; out Entry: TAbiRfcommEntry);
begin
  ZeroMemory(@Entry, SizeOf(Entry));
  Entry.Id := Endpoint^.Id;
  Move(Endpoint^.Address[0], Entry.Address[0], 6);
  Entry.AddressType := Endpoint^.AddressType;
  Entry.Channel := Endpoint^.ServerChannel;
  Entry.Tag := Endpoint^.Tag;
  if Endpoint^.Listener <> nil then
    Entry.Flags := Entry.Flags or L2capEntryIncoming;
  if Endpoint^.Tag <> 0 then
    Entry.Flags := Entry.Flags or L2capEntryKept;
end;

function NextIncoming(Open: POpenState; var Request: TIoRequest): LongInt;
var
  Index: Integer;
  Oldest: PEndpoint;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiRfcommEntry)) or (Open^.Listener = nil) then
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
  FillEntry(Oldest, PAbiRfcommEntry(Request.Buffer)^);
  Oldest^.Offered := True;
  Oldest^.IncomingAt := UptimeMilliseconds;
  UpdateReady(Open);
  Result := ErrorNone;
end;

function Attach(Open: POpenState; Id: LongWord): LongInt;
var
  Index: Integer;
  Endpoint: PEndpoint;
begin
  if (Open^.Endpoint <> nil) or (Open^.Listener <> nil) then
    Exit(ErrorBusy);
  Endpoint := nil;
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Id = Id) then
      Endpoint := @Endpoints[Index];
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
  List: PAbiRfcommList;
  Index: Integer;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiRfcommList)) then
    Exit(ErrorInvalidArgument);
  List := PAbiRfcommList(Request.Buffer);
  ZeroMemory(List, SizeOf(TAbiRfcommList));
  for Index := 0 to MaximumEndpoints - 1 do
    if Endpoints[Index].InUse and (Endpoints[Index].Owner = nil) and (Endpoints[Index].Listener = nil) and
       (List^.Count < RfcommMaximumEntries) then
    begin
      FillEntry(@Endpoints[Index], List^.Entries[List^.Count]);
      Inc(List^.Count);
    end;
  Result := ErrorNone;
end;

function GetInfo(Open: POpenState; var Request: TIoRequest): LongInt;
var
  Info: PAbiRfcommInfo;
  Endpoint: PEndpoint;
  Entry: TAbiRfcommEntry;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiRfcommInfo)) then
    Exit(ErrorInvalidArgument);
  Info := PAbiRfcommInfo(Request.Buffer);
  ZeroMemory(Info, SizeOf(TAbiRfcommInfo));
  Result := ErrorNone;
  if Open^.Listener <> nil then
  begin
    Info^.State := L2capStateListening;
    Info^.Channel := Open^.Listener^.ServerChannel;
    Exit;
  end;
  Endpoint := Open^.Endpoint;
  if Endpoint = nil then
    Exit;
  Info^.State := Endpoint^.State;
  Info^.Status := Endpoint^.Status;
  Move(Endpoint^.Address[0], Info^.Address[0], 6);
  Info^.AddressType := Endpoint^.AddressType;
  Info^.Channel := Endpoint^.ServerChannel;
  Info^.Tag := Endpoint^.Tag;
  FillEntry(Endpoint, Entry);
  Info^.Flags := Entry.Flags;
  if Endpoint^.Channel <> nil then
    Info^.Mtu := Endpoint^.Channel^.MaximumFrame;
  Endpoint^.Changed := False;
  UpdateReady(Open);
end;

{ --- Dispatch ----------------------------------------------------------------- }

function OpenRfcomm(Device: PDeviceObject; var Request: TIoRequest): LongInt;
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

function CloseRfcomm(Device: PDeviceObject; var Request: TIoRequest): LongInt;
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
    if (Endpoint^.State = L2capStateClosed) or (Endpoint^.Tag = 0) then
    begin
      CloseChannelOf(Endpoint);
      FreeEndpoint(Endpoint);
    end;
  end;
  if Open^.Listener <> nil then
  begin
    RemoveRfcommServer(Open^.Listener^.ServerChannel);
    for Index := 0 to MaximumEndpoints - 1 do
      if Endpoints[Index].InUse and (Endpoints[Index].Listener = Open^.Listener) and
         (Endpoints[Index].Owner = nil) then
      begin
        CloseChannelOf(@Endpoints[Index]);
        FreeEndpoint(@Endpoints[Index]);
      end;
    Open^.Listener^.InUse := False;
    Open^.Listener := nil;
  end;
  UnlockStack(Controller);
  FreeKernelMemory(Open);
  Result := ErrorNone;
end;

function ReadRfcomm(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
  Controller: PBluetoothController;
  Length: LongInt;
begin
  Open := POpenState(Request.OpenFile^.Context);
  Request.Information := 0;
  Controller := LockStack;
  if (Open = nil) or (Open^.Endpoint = nil) then
    Result := ErrorInvalidArgument
  else
  begin
    Result := ErrorWouldBlock;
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

function WriteRfcomm(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
  Controller: PBluetoothController;
begin
  Open := POpenState(Request.OpenFile^.Context);
  Request.Information := 0;
  Controller := LockStack;
  if (Open = nil) or (Open^.Endpoint = nil) or (Request.Length > SlotBytes) then
    Result := ErrorInvalidArgument
  else if (Open^.Endpoint^.State <> L2capStateOpen) or (Open^.Endpoint^.Channel = nil) then
    Result := ErrorBrokenPipe
  else if SendRfcomm(Open^.Endpoint^.Channel, PByte(Request.Buffer), Request.Length) then
  begin
    Request.Information := Request.Length;
    Result := ErrorNone;
    if Controller <> nil then
      WakeController(Controller);
  end
  else
    Result := ErrorWouldBlock;
  UnlockStack(Controller);
end;

function ControlRfcomm(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: POpenState;
  Controller: PBluetoothController;
begin
  Open := POpenState(Request.OpenFile^.Context);
  Request.Information := 0;
  if Open = nil then
    Exit(ErrorInvalidArgument);
  Controller := LockStack;
  if (Controller = nil) and ((Request.ControlCode = ControlRfcommConnect) or
     (Request.ControlCode = ControlRfcommListen)) then
  begin
    UnlockStack(Controller);
    Exit(ErrorNotFound);
  end;
  case Request.ControlCode of
    ControlRfcommConnect, ControlRfcommListen:
      if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiRfcommConnect)) then
        Result := ErrorInvalidArgument
      else if Request.ControlCode = ControlRfcommConnect then
        Result := ConnectEndpoint(Open, PAbiRfcommConnect(Request.Buffer)^)
      else
        Result := Listen(Open, PAbiRfcommConnect(Request.Buffer)^);
    ControlRfcommNextIncoming:
      Result := NextIncoming(Open, Request);
    ControlRfcommAttach:
      Result := Attach(Open, LongWord(Request.ControlArgument));
    ControlRfcommGetInfo:
      Result := GetInfo(Open, Request);
    ControlRfcommKeep:
      if Open^.Endpoint = nil then
        Result := ErrorInvalidArgument
      else
      begin
        Open^.Endpoint^.Tag := LongWord(Request.ControlArgument);
        Result := ErrorNone;
      end;
    ControlRfcommListKept:
      Result := ListKept(Request);
    ControlRfcommDisconnect:
      begin
        if Open^.Endpoint <> nil then
        begin
          CloseChannelOf(Open^.Endpoint);
          Open^.Endpoint^.Tag := 0;
          Open^.Endpoint^.State := L2capStateClosed;
          EndpointChanged(Open^.Endpoint);
        end;
        Result := ErrorNone;
      end;
  else
    Result := ErrorUnsupported;
  end;
  if Controller <> nil then
    WakeController(Controller);
  UnlockStack(Controller);
end;

procedure CreateRfcommDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  if Created then
    Exit;
  Created := True;
  InitializeMutex(DeviceLock);
  Handlers.Opened := @DlcOpened;
  Handlers.Received := @DlcReceived;
  Handlers.Closed := @DlcClosed;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenRfcomm;
  Dispatch[IoFunctionClose] := @CloseRfcomm;
  Dispatch[IoFunctionRead] := @ReadRfcomm;
  Dispatch[IoFunctionWrite] := @WriteRfcomm;
  Dispatch[IoFunctionControl] := @ControlRfcomm;
  Driver := CreateDriver('rfcomm', Dispatch);
  if CreateDevice(Driver, 'rfcomm', DeviceKindCharacter, OwnerOnly, 0) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWriteLine('could not create /dev/rfcomm');
    DebugEndMessage;
  end;
end;

end.
