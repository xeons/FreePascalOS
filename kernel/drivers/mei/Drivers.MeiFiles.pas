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
  /dev/meiN's file operations (Linux 7.3.7's drivers/misc/mei/main.c),
  without the waiting: open (mei_open), release (mei_release), read
  (mei_read) and write (mei_write) return MeiErrorTryAgain where Linux
  would wait, and Drivers.MeiCharDevice keeps the request until the
  client changes; the connect ioctls (IOCTL_MEI_CONNECT_CLIENT and
  IOCTL_MEI_CONNECT_CLIENT_VTAG, include/uapi/linux/mei.h) wait for
  the firmware themselves, as Linux does. Each open has a host client
  of its own; its vtag map holds that one file (a vtag connect never
  takes over another file's host client, which Linux does when two
  files connect to one firmware client with different vtags). The
  notification ioctls (IOCTL_MEI_NOTIFY_SET and _GET) are left out:
  -EOPNOTSUPP, which Linux answers only when the firmware has no
  notifications (hbm_f_ev_supported). Device lock held throughout.
}
unit Drivers.MeiFiles;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

const
  { _IOWR('H', 1, struct mei_connect_client_data): 16 bytes. }
  MeiIoctlConnectClient = $C0104801;
  { _IOW('H', 2, __u32) and _IOR('H', 3, __u32). }
  MeiIoctlNotifySet = $40044802;
  MeiIoctlNotifyGet = $80044803;
  { _IOWR('H', 4, struct mei_connect_client_data_vtag): 20 bytes. }
  MeiIoctlConnectClientVtag = $C0144804;
  { -ENOIOCTLCMD. }
  MeiErrorNoIoctl = -515;

type
  PMeiUuid = ^TMeiUuid;

  { struct mei_client. }
  TMeiClientAnswer = packed record
    MaximumMessageLength: LongWord;
    ProtocolVersion: Byte;
    Reserved: array[0..2] of Byte;
  end;
  PMeiClientAnswer = ^TMeiClientAnswer;

  { struct mei_connect_client_vtag (the union's input). }
  TMeiConnectVtag = packed record
    ClientUuid: TMeiUuid;
    Vtag: Byte;
    Reserved: array[0..2] of Byte;
  end;
  PMeiConnectVtag = ^TMeiConnectVtag;

{ The ioctl numbers from _IOC (asm-generic/ioctl.h). }
function MeiIoctlNumber(Direction, Kind, Number, Size: LongWord): LongWord;

{ mei_open: Client gets linked for the open file Owner. }
function MeiFileOpen(Device: PMeiDevice; Client: PMeiHostClient; Owner: Pointer): LongInt;
{ mei_release. }
function MeiFileRelease(Client: PMeiHostClient; Owner: Pointer): LongInt;
{ mei_read: the bytes copied (Offset is the file's position in the
  message), an error, or MeiErrorTryAgain to wait. }
function MeiFileRead(Client: PMeiHostClient; Owner: Pointer; Buffer: PByte; Length: LongWord;
  var Offset: LongWord): LongInt;
{ mei_write: Length, an error, or MeiErrorTryAgain while the queue is
  full (tx_queue_limit). }
function MeiFileWrite(Client: PMeiHostClient; Owner: Pointer; Data: PByte; Length: LongWord): LongInt;
{ mei_ioctl: Data is the argument record, Length its size. 0 or an
  error. }
function MeiFileControl(Client: PMeiHostClient; Owner: Pointer; Code: LongWord; Data: Pointer;
  Length: LongWord): LongInt;
{ mei_read after its wait: -ENODEV if the client is no longer
  connected (even with a message there), else as MeiFileRead. }
function MeiFileReadAgain(Client: PMeiHostClient; Owner: Pointer; Buffer: PByte; Length: LongWord;
  var Offset: LongWord): LongInt;
{ mei_poll's EPOLLIN (or EPOLLERR): a message for Owner, or the client
  is not connected. }
function MeiFileReadable(Client: PMeiHostClient; Owner: Pointer): Boolean;
{ mei_poll's EPOLLOUT (or EPOLLERR): fewer than tx_queue_limit writes
  queued, or the client is not connected. }
function MeiFileWritable(Client: PMeiHostClient): Boolean;
{ mei_poll's read start: a read asked for when none is there. }
procedure MeiFileArmRead(Client: PMeiHostClient; Owner: Pointer);

implementation

uses
  Runtime.Memory,
  Drivers.MeiClients,
  Drivers.MeiRequests,
  Drivers.MeiTransfers;

const
  ConnectRecordBytes = 16;
  ConnectVtagRecordBytes = 20;

function MeiIoctlNumber(Direction, Kind, Number, Size: LongWord): LongWord;
begin
  Result := (Direction shl 30) or (Size shl 16) or (Kind shl 8) or Number;
end;

function MeiFileOpen(Device: PMeiDevice; Client: PMeiHostClient; Owner: Pointer): LongInt;
begin
  if Device^.State <> MeiStateEnabled then
  begin
    MeiSayNumber(Device, 'dev_state != MEI_ENABLED  dev_state = ', Ord(Device^.State));
    Exit(MeiErrorNoDevice);
  end;
  { mei_cl_alloc_linked. }
  MeiInitializeClient(Client, Device);
  Result := MeiLinkClient(Client);
  if Result <> 0 then
    Exit;
  Client^.Owner := Owner;
end;

function MeiFileRelease(Client: PMeiHostClient; Owner: Pointer): LongInt;
begin
  { mei_cl_vtag_remove_by_fp: the map is empty after. }
  if Client^.HasVtag and (Client^.VtagOwner = Owner) then
    Client^.HasVtag := False;
  Result := MeiDisconnectClient(Client);
  MeiFlushQueues(Client, nil);
  MeiUnlinkClient(Client);
end;

function MeiFileRead(Client: PMeiHostClient; Owner: Pointer; Buffer: PByte; Length: LongWord;
  var Offset: LongWord): LongInt;
var
  Device: PMeiDevice;
  Request: PMeiRequest;
begin
  Device := Client^.Device;
  if Device^.State <> MeiStateEnabled then
    Exit(MeiErrorNoDevice);
  if Length = 0 then
    Exit(0);
  if Buffer = nil then
    Exit(MeiErrorMessageSize);
  Request := MeiCompletedRead(Client, Owner);
  if Request = nil then
  begin
    Offset := 0;
    Result := MeiStartRead(Client, Length, Owner);
    if (Result <> 0) and (Result <> MeiErrorBusy) then
      Exit;
    Exit(MeiErrorTryAgain);
  end;
  if Request^.Status <> 0 then
    Result := Request^.Status
  else if Offset >= Request^.Index then
    Result := 0
  else
  begin
    if Length > Request^.Index - Offset then
      Length := Request^.Index - Offset;
    CopyMemory(Buffer, Request^.Data + Offset, Length);
    Result := Length;
    Inc(Offset, Length);
    { Not all of it read: the rest stays for the next read. }
    if Offset < Request^.Index then
      Exit;
  end;
  MeiDeleteCompletedRead(Request);
  Offset := 0;
end;

function MeiFileReadAgain(Client: PMeiHostClient; Owner: Pointer; Buffer: PByte; Length: LongWord;
  var Offset: LongWord): LongInt;
begin
  if Client^.Device^.State <> MeiStateEnabled then
    Exit(MeiErrorNoDevice);
  if not MeiClientIsConnected(Client) then
    Exit(MeiErrorNoDevice);
  Result := MeiFileRead(Client, Owner, Buffer, Length, Offset);
end;

{ mei_cl_vtag_by_fp. }
function VtagOf(Client: PMeiHostClient; Owner: Pointer): Byte;
begin
  Result := 0;
  if (Owner <> nil) and Client^.HasVtag and (Client^.VtagOwner = Owner) then
    Result := Client^.Vtag;
end;

function MeiFileWrite(Client: PMeiHostClient; Owner: Pointer; Data: PByte; Length: LongWord): LongInt;
var
  Device: PMeiDevice;
  Request: PMeiRequest;
begin
  Device := Client^.Device;
  if (Device^.State <> MeiStateEnabled) or not MeiClientIsConnected(Client) then
    Exit(MeiErrorNoDevice);
  if not Client^.MeClient^.Active then
    Exit(MeiErrorNotTty);
  if Length > MeiClientMtu(Client) then
    Exit(MeiErrorFileTooBig);
  if Length = 0 then
    Exit(0);
  if Client^.TransmitQueued >= Device^.TransmitQueueLimit then
    Exit(MeiErrorTryAgain);
  Request := MeiAllocateRequest(Client, Length, MeiOperationWrite, Owner);
  if Request = nil then
    Exit(MeiErrorNoMemory);
  Request^.Vtag := VtagOf(Client, Owner);
  CopyMemory(Request^.Data, Data, Length);
  Result := MeiWriteRequest(Client, Request, 0);
end;

function DeviceEnabled(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := Device^.State = MeiStateEnabled;
end;

procedure FillAnswer(MeClient: PMeiMeClient; Answer: PMeiClientAnswer);
begin
  Answer^.MaximumMessageLength := MeClient^.Properties.MaximumMessageLength;
  Answer^.ProtocolVersion := MeClient^.Properties.ProtocolVersion;
end;

{ mei_ioctl_connect_client. }
function ConnectClient(Client: PMeiHostClient; Owner: Pointer; constref Uuid: TMeiUuid;
  Answer: PMeiClientAnswer): LongInt;
var
  Device: PMeiDevice;
  MeClient: PMeiMeClient;
begin
  Device := Client^.Device;
  if not (Client^.State in [MeiFileInitializing, MeiFileDisconnected]) then
    Exit(MeiErrorBusy);
  repeat
    MeClient := MeiMeClientByUuid(Device, Uuid);
    if MeClient = nil then
    begin
      MeiSay(Device, 'Cannot connect to FW Client UUID');
      Exit(MeiErrorNotTty);
    end;
    { No debugfs override here: allowed only if the firmware does. }
    if (MeClient^.Properties.FixedAddress <> 0) and not Device^.FeatureFixedAddress then
    begin
      MeiSay(Device, 'Connection forbidden to FW Client UUID');
      Exit(MeiErrorNotTty);
    end;
    FillAnswer(MeClient, Answer);
    Result := MeiConnectClient(Client, MeClient, Owner);
    if (Result = 0) or (Client^.Status <> MeiErrorFault) or
      not (Device^.State in [MeiStateResetting, MeiStateInitClients]) then
      Exit;
    { In a link reset: wait for it to end, then again. }
    MeiWaitUntil(Device, @DeviceEnabled, nil, MeiLinkResetWaitMilliseconds);
    if Device^.State <> MeiStateEnabled then
      Exit(MeiErrorTimerExpired);
  until False;
end;

{ mei_vt_support_check. }
function VtagSupportFor(Device: PMeiDevice; constref Uuid: TMeiUuid): LongInt;
var
  MeClient: PMeiMeClient;
begin
  if not Device^.FeatureVtag then
    Exit(MeiErrorNotSupported);
  MeClient := MeiMeClientByUuid(Device, Uuid);
  if MeClient = nil then
  begin
    MeiSay(Device, 'Cannot connect to FW Client UUID');
    Exit(MeiErrorNotTty);
  end;
  if (MeClient^.Properties.Flags and 2) = 0 then
    Exit(MeiErrorNotSupported);
  Result := 0;
end;

function ConnectSettled(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := PMeiHostClient(Context)^.State in [MeiFileConnected, MeiFileDisconnected,
    MeiFileDisconnectRequired, MeiFileDisconnectReply];
end;

{ mei_ioctl_connect_vtag. }
function ConnectVtag(Client: PMeiHostClient; Owner: Pointer; constref Uuid: TMeiUuid; Vtag: Byte;
  Answer: PMeiClientAnswer): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  case Client^.State of
    MeiFileDisconnected:
      if VtagOf(Client, Owner) <> Vtag then
      begin
        MeiSay(Device, 'reconnect with different vtag');
        Exit(MeiErrorInvalid);
      end;
    MeiFileInitializing:
      begin
        { mei_cl_fp_by_vtag finds it: filled already. }
        if Client^.HasVtag and (Client^.Vtag = Vtag) then
        begin
          MeiSay(Device, 'vtag already filled');
          Exit(MeiErrorInvalid);
        end;
        Client^.HasVtag := True;
        Client^.Vtag := Vtag;
        Client^.VtagOwner := Owner;
        Client^.VtagPendingRead := False;
      end;
  else
    Exit(MeiErrorBusy);
  end;
  while not (Client^.State in [MeiFileInitializing, MeiFileDisconnected, MeiFileConnected]) do
    MeiWaitUntil(Device, @ConnectSettled, Client, MeiClientConnectMilliseconds);
  if not MeiClientIsConnected(Client) then
    Exit(ConnectClient(Client, Owner, Uuid, Answer));
  FillAnswer(Client^.MeClient, Answer);
  Result := 0;
end;

function MeiFileControl(Client: PMeiHostClient; Owner: Pointer; Code: LongWord; Data: Pointer;
  Length: LongWord): LongInt;
var
  Device: PMeiDevice;
  Uuid: TMeiUuid;
  Vtag: Byte;
begin
  Device := Client^.Device;
  if Device^.State <> MeiStateEnabled then
    Exit(MeiErrorNoDevice);
  case Code of
    MeiIoctlConnectClient:
      begin
        if (Data = nil) or (Length < ConnectRecordBytes) then
          Exit(MeiErrorFault);
        Uuid := PMeiUuid(Data)^;
        Result := VtagSupportFor(Device, Uuid);
        if Result = MeiErrorNotTty then
          Exit;
        if Result = 0 then
          Result := ConnectVtag(Client, Owner, Uuid, 0, PMeiClientAnswer(Data))
        else
          Result := ConnectClient(Client, Owner, Uuid, PMeiClientAnswer(Data));
      end;
    MeiIoctlConnectClientVtag:
      begin
        if (Data = nil) or (Length < ConnectVtagRecordBytes) then
          Exit(MeiErrorFault);
        Uuid := PMeiConnectVtag(Data)^.ClientUuid;
        Vtag := PMeiConnectVtag(Data)^.Vtag;
        Result := VtagSupportFor(Device, Uuid);
        if Result = MeiErrorNotSupported then
          MeiSay(Device, 'FW Client does not support vtags');
        if Result <> 0 then
          Exit;
        if Vtag = 0 then
          Exit(MeiErrorInvalid);
        Result := ConnectVtag(Client, Owner, Uuid, Vtag, PMeiClientAnswer(Data));
      end;
    { Notifications are left out (see above). The request's value is
      checked first, as mei_ioctl_client_notify_request does. }
    MeiIoctlNotifySet:
      begin
        if (Data = nil) or (Length < 4) then
          Exit(MeiErrorFault);
        if PLongWord(Data)^ > 1 then
          Exit(MeiErrorInvalid);
        Result := MeiErrorNotSupported;
      end;
    MeiIoctlNotifyGet:
      Result := MeiErrorNotSupported;
  else
    Result := MeiErrorNoIoctl;
  end;
end;

function MeiFileReadable(Client: PMeiHostClient; Owner: Pointer): Boolean;
begin
  if (Client^.Device^.State <> MeiStateEnabled) or not MeiClientIsConnected(Client) then
    Exit(True);
  Result := MeiCompletedRead(Client, Owner) <> nil;
end;

function MeiFileWritable(Client: PMeiHostClient): Boolean;
begin
  if (Client^.Device^.State <> MeiStateEnabled) or not MeiClientIsConnected(Client) then
    Exit(True);
  Result := Client^.TransmitQueued < Client^.Device^.TransmitQueueLimit;
end;

procedure MeiFileArmRead(Client: PMeiHostClient; Owner: Pointer);
begin
  if (Client^.Device^.State <> MeiStateEnabled) or not MeiClientIsConnected(Client) then
    Exit;
  if MeiCompletedRead(Client, Owner) = nil then
    MeiStartRead(Client, MeiClientMtu(Client), Owner);
end;

end.
