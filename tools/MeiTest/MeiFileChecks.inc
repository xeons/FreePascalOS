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
  MeiTest's checks of /dev/meiN's file operations (Drivers.MeiFiles,
  main.c): the ioctl numbers and records of include/uapi/linux/mei.h,
  open, the connect ioctls with their errors, write and read (in parts,
  through the file's offset), the ready state poll sees, the
  notification and unknown ioctls, and release.
}

procedure UuidOf(Address: Byte; out Uuid: TMeiUuid);
begin
  FillChar(Uuid, SizeOf(Uuid), 0);
  Uuid[0] := Address;
end;

procedure CheckIoctlEncoding;
begin
  CheckNumber(MeiIoctlNumber(3, Ord('H'), 1, 16), MeiIoctlConnectClient, '_IOWR(''H'', 1, 16)');
  CheckNumber(MeiIoctlConnectClient, $C0104801, 'IOCTL_MEI_CONNECT_CLIENT');
  CheckNumber(MeiIoctlNumber(1, Ord('H'), 2, 4), MeiIoctlNotifySet, 'IOCTL_MEI_NOTIFY_SET');
  CheckNumber(MeiIoctlNumber(2, Ord('H'), 3, 4), MeiIoctlNotifyGet, 'IOCTL_MEI_NOTIFY_GET');
  CheckNumber(MeiIoctlNumber(3, Ord('H'), 4, 20), MeiIoctlConnectClientVtag, 'IOCTL_MEI_CONNECT_CLIENT_VTAG');
  CheckNumber(MeiIoctlConnectClientVtag, $C0144804, 'its number');
  CheckNumber(SizeOf(TMeiClientAnswer), 8, 'struct mei_client: 8 bytes');
  CheckNumber(SizeOf(TMeiConnectVtag), 20, 'struct mei_connect_client_vtag: 20 bytes');
  { The ioctl's size field is what the C library copies. }
  CheckNumber((MeiIoctlConnectClient shr 16) and $3FFF, 16, 'connect: 16 bytes copied in and out');
  CheckNumber((MeiIoctlConnectClientVtag shr 16) and $3FFF, 20, 'vtag connect: 20 bytes');
  CheckNumber(MeiIoctlConnectClient shr 30, 3, 'both ways');
end;

procedure CheckFileConnect;
var
  Host: TMeiHostClient;
  Owner: Integer;
  Data: array[0..19] of Byte;
  Uuid: TMeiUuid;
begin
  NewDevice;
  CheckNumber(MeiFileOpen(@Device, @Host, @Owner), MeiErrorNoDevice, 'open before the link is up: -ENODEV');
  Started;
  RunWork;
  CheckNumber(MeiFileOpen(@Device, @Host, @Owner), 0, 'open');
  Check(Host.State = MeiFileInitializing, 'linked, not connected');
  Check(MeiFileReadable(@Host, @Owner), 'not connected: poll says EPOLLERR');
  UuidOf(42, Uuid);
  Move(Uuid, Data, 16);
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 16), MeiErrorNotTty,
    'an unknown uuid: -ENOTTY');
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 8), MeiErrorFault,
    'a short record: -EFAULT');
  Move(MkhiFixUuid, Data, 16);
  Device.FeatureFixedAddress := False;
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 16), MeiErrorNotTty,
    'a fixed address client without hbm_f_fa_supported: -ENOTTY');
  Device.FeatureFixedAddress := True;
  UuidOf(DynamicAddress, Uuid);
  Move(Uuid, Data, 16);
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClientVtag, @Data[0], 20), MeiErrorNotSupported,
    'a vtag connect without vtags: -EOPNOTSUPP');
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 16), 0, 'connect');
  CheckNumber(PMeiClientAnswer(@Data[0])^.MaximumMessageLength, 512, 'max_msg_length');
  CheckNumber(PMeiClientAnswer(@Data[0])^.ProtocolVersion, 1, 'protocol_version');
  Check(MeiClientIsConnected(@Host), 'connected');
  Move(Uuid, Data, 16);
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 16), MeiErrorBusy,
    'connected already: -EBUSY');
  FillChar(Data, 4, 0);
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlNotifySet, @Data[0], 4), MeiErrorNotSupported,
    'notifications: -EOPNOTSUPP');
  Data[0] := 2;
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlNotifySet, @Data[0], 4), MeiErrorInvalid,
    'a notify request other than 0 or 1: -EINVAL first');
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlNotifySet, @Data[0], 2), MeiErrorFault,
    'a short notify request: -EFAULT');
  CheckNumber(MeiFileControl(@Host, @Owner, $C0044899, @Data[0], 4), MeiErrorNoIoctl, 'unknown: -ENOIOCTLCMD');
  CheckNumber(MeiFileRelease(@Host, @Owner), 0, 'release');
  Check(Host.State = MeiFileUninitialized, 'unlinked');
  CheckNumber(Device.OpenHandleCount, 0, 'no open handle');
  CheckNumber(LiveBlocks, 0, 'no request block left');
end;

procedure CheckFileVtagConnect;
var
  Host: TMeiHostClient;
  Owner: Integer;
  Data: array[0..19] of Byte;
  Uuid: TMeiUuid;
begin
  NewDevice;
  Started;
  RunWork;
  Device.FeatureVtag := True;
  Device.MeClients[DynamicAddress].Properties.Flags := 2;
  MeiFileOpen(@Device, @Host, @Owner);
  UuidOf(DynamicAddress, Uuid);
  FillChar(Data, SizeOf(Data), 0);
  Move(Uuid, Data, 16);
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClientVtag, @Data[0], 20), MeiErrorInvalid,
    'vtag 0: -EINVAL');
  Data[16] := 3;
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClientVtag, @Data[0], 20), 0, 'vtag 3 connects');
  Check(Host.HasVtag and (Host.Vtag = 3) and (Host.VtagOwner = @Owner), 'the vtag map holds the file');
  CheckNumber(PMeiClientAnswer(@Data[0])^.MaximumMessageLength, 512, 'its max_msg_length');
  MeiFileRelease(@Host, @Owner);
  Check(not Host.HasVtag, 'the vtag goes with the file');
  { With vtags, IOCTL_MEI_CONNECT_CLIENT is a vtag connect with vtag 0. }
  MeiFileOpen(@Device, @Host, @Owner);
  Move(Uuid, Data, 16);
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 16), 0, 'connect');
  Check(Host.HasVtag and (Host.Vtag = 0), 'as vtag 0');
  MeiFileRelease(@Host, @Owner);
  CheckNumber(LiveBlocks, 0, 'no request block left');
end;

procedure CheckFileTransfer;
var
  Host: TMeiHostClient;
  Owner: Integer;
  Data: array[0..15] of Byte;
  Answer: array[0..7] of Byte;
  Offset: LongWord;
  Uuid: TMeiUuid;
begin
  NewDevice;
  Started;
  RunWork;
  MeiFileOpen(@Device, @Host, @Owner);
  UuidOf(DynamicAddress, Uuid);
  Move(Uuid, Data, 16);
  MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 16);
  Pump;
  Offset := 0;
  CheckNumber(MeiFileRead(@Host, @Owner, @Answer[0], 0, Offset), 0, 'a read of 0 bytes');
  CheckNumber(MeiFileRead(@Host, @Owner, nil, 4, Offset), MeiErrorMessageSize, 'no buffer: -EMSGSIZE');
  Me.SentCount := 0;
  CheckNumber(MeiFileRead(@Host, @Owner, @Answer[0], 8, Offset), MeiErrorTryAgain, 'nothing yet: it waits');
  CheckNumber(Me.SentCount, 1, 'after asking the firmware (flow control)');
  Check(not MeiFileReadable(@Host, @Owner), 'poll: not readable yet');
  CheckNumber(MeiFileWrite(@Host, @Owner, @Data[0], 0), 0, 'a write of 0 bytes');
  CheckNumber(MeiFileWrite(@Host, @Owner, @Data[0], 600), MeiErrorFileTooBig, 'over the mtu: -EFBIG');
  Me.GrantCredits := True;
  Data[0] := 7; Data[1] := 8; Data[2] := 9;
  CheckNumber(MeiFileWrite(@Host, @Owner, @Data[0], 3), 3, 'write');
  Pump;
  Check(MeiFileReadable(@Host, @Owner), 'poll: readable');
  FillChar(Answer, SizeOf(Answer), 0);
  CheckNumber(MeiFileRead(@Host, @Owner, @Answer[0], 1, Offset), 1, 'the first byte');
  CheckNumber(Offset, 1, 'the file''s offset');
  CheckNumber(MeiListCount(Host.ReadCompleted), 1, 'the message is kept');
  CheckNumber(MeiFileRead(@Host, @Owner, @Answer[1], 8, Offset), 1, 'the rest');
  Check((Answer[0] = 9) and (Answer[1] = 7), 'the echo''s bytes');
  CheckNumber(Offset, 0, 'the offset back to 0');
  CheckNumber(MeiListCount(Host.ReadCompleted), 0, 'the message freed');
  Check(MeiFileWritable(@Host), 'poll: writable');
  Device.TransmitQueueLimit := 0;
  Check(not MeiFileWritable(@Host), 'poll: not writable with the queue full');
  CheckNumber(MeiFileWrite(@Host, @Owner, @Data[0], 3), MeiErrorTryAgain, 'the queue full: it waits');
  Device.TransmitQueueLimit := MeiTransmitQueueLimit;
  { A read woken by the disconnect: -ENODEV, even with a message there.
    The firmware grants a write credit back after each message. }
  Data[0] := 5; Data[1] := 6;
  MeiFileRead(@Host, @Owner, @Answer[0], 8, Offset);
  MeiFileWrite(@Host, @Owner, @Data[0], 2);
  Pump;
  CheckNumber(MeiListCount(Host.ReadCompleted), 1, 'a message waits');
  CheckNumber(MeiFileReadAgain(@Host, @Owner, @Answer[0], 8, Offset), 2, 'a read after waiting takes it');
  MeiFileRead(@Host, @Owner, @Answer[0], 8, Offset);
  MeiFileWrite(@Host, @Owner, @Data[0], 2);
  Pump;
  CheckNumber(MeiListCount(Host.ReadCompleted), 1, 'another waits');
  MeiSetClientDisconnected(@Host);
  CheckNumber(MeiFileReadAgain(@Host, @Owner, @Answer[0], 8, Offset), MeiErrorNoDevice,
    'disconnected while waiting: -ENODEV');
  Check(MeiFileWritable(@Host), 'poll: not connected is writable (EPOLLERR)');
  MeiFileRelease(@Host, @Owner);
  CheckNumber(LiveBlocks, 0, 'no request block left after a disconnect with a message');
  MeiFileOpen(@Device, @Host, @Owner);
  Move(Uuid, Data, 16);
  CheckNumber(MeiFileControl(@Host, @Owner, MeiIoctlConnectClient, @Data[0], 16), 0, 'connect again');
  Pump;
  MeiFileArmRead(@Host, @Owner);
  CheckNumber(Host.ReceiveCredits, 1, 'poll''s read start');
  MeiFileRelease(@Host, @Owner);
  CheckNumber(Me.Sent[Me.SentCount - 1][1] and $FF, HbmDisconnectRequest, 'release disconnects');
  CheckNumber(LiveBlocks, 0, 'no request block left');
  CheckNumber(MeiFileWrite(@Host, @Owner, @Data[0], 3), MeiErrorNoDevice, 'released: -ENODEV');
end;

procedure CheckFiles;
begin
  CheckIoctlEncoding;
  CheckFileConnect;
  CheckFileVtagConnect;
  CheckFileTransfer;
end;
