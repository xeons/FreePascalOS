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
{ MeiTest's checks. }

procedure CheckEncoding;
var
  Request: array[0..MkhiOsVersionBytes - 1] of Byte;
  Answer: array[0..27] of Byte;
begin
  CheckNumber(MeiHeader(7, 0, 4, True), $80040007, 'header: me 7, host 0, 4 bytes, complete');
  CheckNumber(MeiHeader(3, 1, 511, False), $01FF0103, 'header: the length is 9 bits');
  CheckNumber(MeiHeaderLength($80040007), 4, 'header length');
  CheckNumber(MeiHeaderMe($80040107), 7, 'header me address');
  CheckNumber(MeiHeaderHost($80040107), 1, 'header host address');
  CheckNumber(MeiHeaderInternal, $40000000, 'internal is bit 30');
  MkhiVersionRequest(Request);
  CheckNumber(PLongWord(@Request[0])^, $000002FF, 'MKHI GEN_GET_FW_VERSION request');
  MkhiOsVersionRequest(Request);
  CheckNumber(PLongWord(@Request[0])^, $00000603, 'MKHI SET_OS_VER_APP_RULE header');
  Check((Request[6] = $10) and (Request[8] = 8) and (Request[13] = 2) and (Request[16] = 0),
    'MKHI OS version: PTT feature, 8 bytes, OS type 2');
  NewDevice;
  FillChar(Answer, SizeOf(Answer), 0);
  Answer[0] := $FF; Answer[1] := $82;
  Answer[4] := 5; Answer[6] := 11; Answer[7] := 3; Answer[8] := $2C; Answer[9] := $01; Answer[10] := 7;
  Check(MkhiDecodeVersion(@Device, @Answer[0], 12), 'one version block decodes');
  CheckNumber(Device.FirmwareVersionCount, 1, 'one block');
  with Device.FirmwareVersions[0] do
    Check((Platform = 3) and (Major = 11) and (Minor = 5) and (BuildNumber = 300) and (Hotfix = 7),
      'block: minor, major, platform, build, hotfix');
  Check(not MkhiDecodeVersion(@Device, @Answer[0], 11), 'under one block is no answer');
  Check(not MkhiDecodeVersion(@Device, @Answer[0], -62), 'an error is no answer');
  Check(MkhiDecodeVersion(@Device, @Answer[0], 28) and (Device.FirmwareVersionCount = 3), 'three blocks at most');
end;

procedure CheckRegisters;
var
  Header: LongWord;
  Data: array[0..199] of Byte;
  Buffer: array[0..7] of Byte;
begin
  NewDevice;
  CheckNumber(MeiHardwareConfig(@Device), 0, 'hw_config');
  CheckNumber(Device.HostBufferDepth, Depth, 'host buffer depth from H_CSR');
  Check(not Device.D0i3Supported, 'no D0i3 without HFS_1 bit 31');
  Me.HostWrite := 30; Me.HostRead := 2;
  CheckNumber(MeiHostBufferEmptySlots(@Device), 4, 'empty slots: depth less filled');
  Me.HostWrite := 2; Me.HostRead := 250;
  CheckNumber(MeiHostBufferEmptySlots(@Device), 24, 'the pointers wrap at 256');
  Me.HostWrite := 42; Me.HostRead := 2;
  CheckNumber(MeiHostBufferEmptySlots(@Device), MeiErrorOverflow, 'more filled than the depth: -EOVERFLOW');
  Me.HostWrite := 0; Me.HostRead := 0;
  Me.MeReady := True;
  Header := MeiHeader(3, 1, 6, True);
  Data[0] := 1; Data[1] := 2; Data[2] := 3; Data[3] := 4; Data[4] := 5; Data[5] := 6;
  CheckNumber(MeiWriteMessage(@Device, @Header, 4, @Data[0], 6), 0, 'hbuf write');
  CheckNumber(Me.HostWrite, 3, 'header and two slots');
  CheckNumber(Me.HostBuffer[2], $0605, 'the last slot holds the rest, zero padded');
  CheckNumber(MeiWriteMessage(@Device, @Header, 4, @Data[0], 200), MeiErrorMessageSize, 'too big: -EMSGSIZE');
  CheckNumber(MeiWriteMessage(@Device, @Header, 3, @Data[0], 1), MeiErrorInvalid, 'header not whole slots');
  Me.MeReady := False;
  CheckNumber(MeiWriteMessage(@Device, @Header, 4, @Data[0], 1), MeiErrorIo, 'ME not ready after the write: -EIO');
  PushWord($44332211); PushWord($88776655);
  CheckNumber(MeiCountFullReadSlots(@Device), 2, 'full read slots');
  FillChar(Buffer, SizeOf(Buffer), 0);
  MeiReadSlots(@Device, @Buffer[0], 6);
  Check((Buffer[0] = $11) and (Buffer[5] = $66) and (Buffer[6] = 0), 'read slots: the last one cut');
  CheckNumber(Me.MeRead, 2, 'both slots read');
  Me.MeWrite := 40; Me.MeRead := 0;
  CheckNumber(MeiCountFullReadSlots(@Device), MeiErrorOverflow, 'ME buffer overflow');
  Me.MeWrite := 0;
  Me.HostFlags := MeiHostInterruptEnable or MeiD0i3InterruptEnable;
  Check(not MeiQuickInterrupt(@Device), 'no status: not ours');
  Me.HostStatusBits := MeiHostInterruptStatus;
  Check(MeiQuickInterrupt(@Device), 'H_IS: ours');
  CheckNumber(Me.HostFlags and MeiHostEnableMask, 0, 'the quick handler turns interrupts off');
  CheckNumber(Me.HostStatusBits, MeiHostInterruptStatus, 'without clearing the status');
  MeiClearInterrupts(@Device);
  CheckNumber(Me.HostStatusBits, 0, 'the status is written back to clear it');
  Me.MeReady := True;
  CheckNumber(MeiHardwareReset(@Device, True), 0, 'hw_reset with interrupts');
  Check((Me.HostFlags and MeiHostReset) <> 0, 'H_RST stays until the ME is ready');
  CheckNumber(Me.HostFlags and MeiHostEnableMask, MeiHostEnableMask, 'interrupts on for the ready interrupt');
  CheckNumber(Me.ResetCount, 1, 'the ME saw H_RST with H_IG');
  Device.UsesPolling := True;
  MeiHardwareReset(@Device, True);
  CheckNumber(Me.HostFlags and MeiHostEnableMask, 0, 'polling: interrupts stay off');
  Device.UsesPolling := False;
  Me.HostFlags := MeiHostReset;
  Lines.Clear;
  MeiHardwareReset(@Device, False);
  Check(Logged('H_RST is set = 0x20000012'), 'H_RST found lit is cleared first');
  CheckNumber(Me.HostFlags and (MeiHostReset or MeiHostEnableMask), 0, 'stopping: H_RST released, interrupts off');
end;

procedure CheckStartVersion20;
begin
  NewDevice;
  CheckNumber(Started, 0, 'mei_start');
  Check(Device.State = MeiStateEnabled, 'ENABLED after the properties');
  Check(Device.HbmState = HbmStarted, 'HBM started');
  CheckNumber(Device.VersionMajor * 10 + Device.VersionMinor, 20, 'the firmware''s 2.0, lower than ours');
  Check(Device.FeaturePowerGating and Device.FeatureDynamicClients and Device.FeatureImmediateEnumerate and
    Device.FeatureDisconnectOnTimeout and Device.FeatureFixedAddress and Device.FeatureOsVersion,
    '2.0: power gating, dynamic clients, immediate enumeration, DOT, fixed address, OS version');
  Check(not Device.FeatureDmaRing and not Device.FeatureVtag and not Device.FeatureCapabilities and
    not Device.FeatureClientDma, '2.0: no DMA ring, vtags, capabilities, client DMA');
  CheckNumber(Me.Sent[0][0], MeiHeader(0, 0, 4, True), 'HOST_START header');
  CheckNumber(Me.Sent[0][1], $02020001, 'HOST_START: version 2.2');
  CheckNumber(Me.Sent[1][1], $00000304, 'enumeration with ALLOW_ADD and IMMEDIATE');
  CheckNumber(Me.Sent[2][1], $00000305, 'properties of client 3');
  CheckNumber(Me.Sent[3][1], $00000705, 'properties of client 7');
  CheckNumber(Me.Sent[4][1], $00000905, 'properties of client 9');
  CheckNumber(Me.SentCount, 5, 'five messages');
  CheckNumber(Device.MeClientCount, 3, 'three firmware clients');
  Check(MeiMeClientByUuid(@Device, MkhiFixUuid) = @Device.MeClients[MkhiAddress], 'the MKHI client at 7');
  CheckNumber(Device.MeClients[MkhiAddress].Properties.MaximumMessageLength, 512, 'its mtu');
  Check(MeiWorkRescan in PendingWork, 'the bus rescan is scheduled');
  Check(TimerArmed > 0, 'the stall timer was armed');
  CheckNumber(Device.InitClientsTimer, 0, 'and cleared by the last answer');
  Check(not Logged('unexpected reset'), 'the first reset is expected');
  Check(Device.HostBufferReady, 'the host buffer is free');
end;

procedure CheckStartVersion22;
begin
  NewDevice;
  Me.VersionMinor := 2;
  Me.Granted := HbmCapabilityVtag;
  CheckNumber(Started, 0, 'mei_start at 2.2');
  CheckNumber(Device.VersionMajor * 10 + Device.VersionMinor, 22, 'our version, supported');
  CheckNumber(Me.LastCapabilities, HbmCapabilityVtag or HbmCapabilityGsc or HbmCapabilityClientDma,
    'capabilities asked: vtag, GSC, client DMA');
  Check(Device.FeatureVtag and not Device.FeatureGsc and not Device.FeatureClientDma, 'only the granted stay');
  Check(not Device.FeatureDmaRing, 'no DMA ring memory: it is dropped');
  Check(Device.State = MeiStateEnabled, 'enabled after capabilities');
  CheckNumber(Me.Sent[1][1], $00000013 or (7 shl 8), 'capabilities request');
  CheckNumber(Me.Sent[2][1], $00000304, 'then the enumeration');
end;

procedure CheckMkhi;
begin
  NewDevice;
  Started;
  RunWork;
  Check(Device.FirmwareVersionReceived, 'the MKHI version came');
  CheckNumber(Device.FirmwareVersionCount, 2, 'two version blocks');
  Check(Logged('FW version0 0:4.0.30.1316'), 'version 0 logged as platform:major.minor.hotfix.build');
  Check(Logged('FW version1 5:1.2.3.4'), 'version 1 logged');
  Check(Me.OsVersionSeen, 'the OS version was told');
  Check(Me.OsVersionInternal, 'as an internal message');
  CheckNumber(Me.Sent[5][0], MeiHeader(MkhiAddress, 0, 4, True), 'MKHI request to 7 from host address 0');
  Check(Client.State = MeiFileUninitialized, 'the client went again');
  CheckNumber(Device.MeClients[MkhiAddress].ConnectCount, 0, 'no connection left');
  Check(Device.MeClients[MkhiAddress].BusAdded, 'the bus saw it');
  CheckNumber(Device.OpenHandleCount, 0, 'no handle left');
  Me.SentCount := 0;
  RunWork;
  CheckNumber(Me.SentCount, 0, 'a client is fixed up once');
  NewDevice;
  Me.VersionBlocks := 0;
  Started;
  RunWork;
  Check(Logged('Could not read FW version ret = 4'), 'a short answer');
  Check(Logged('FW version command failed -5'), 'is -EIO');
  Check(Me.OsVersionSeen, 'the OS version goes all the same');
end;

procedure CheckDynamicClient;
var
  Other: TMeiHostClient;
  Data: array[0..2] of Byte;
  Answer: array[0..7] of Byte;
begin
  NewDevice;
  Started;
  RunWork;
  MeiInitializeClient(@Other, @Device);
  CheckNumber(MeiLinkClient(@Other), 0, 'link');
  CheckNumber(Other.HostId, 1, 'host id 1 (0 is the bus)');
  Me.SentCount := 0;
  CheckNumber(MeiConnectClient(@Other, @Device.MeClients[DynamicAddress], nil), 0, 'connect');
  Check(MeiClientIsConnected(@Other), 'connected');
  CheckNumber(Me.Sent[0][1], $00010306, 'CLIENT_CONNECT_REQ: me 3, host 1');
  CheckNumber(Other.TransmitCredits, 1, 'the firmware''s flow control credit');
  CheckNumber(MeiStartRead(@Other, 1, nil), 0, 'read started');
  CheckNumber(Me.Sent[1][0], MeiHeader(0, 0, 8, True), 'flow control is 8 bytes');
  CheckNumber(Me.Sent[1][1], $00010308, 'flow control: me 3, host 1');
  CheckNumber(MeiStartRead(@Other, 1, nil), MeiErrorBusy, 'one read at a time');
  Data[0] := 1; Data[1] := 2; Data[2] := 3;
  CheckNumber(MeiSend(@Other, @Data[0], 3, 0, False, True, 1000), 3, 'write');
  CheckNumber(Me.Sent[2][0], MeiHeader(DynamicAddress, 1, 3, True), 'the message header');
  CheckNumber(Other.TransmitCredits, 0, 'the credit is spent');
  CheckNumber(MeiReceive(@Other, @Answer[0], SizeOf(Answer), 500), 2, 'the answer');
  Check((Answer[0] = 3) and (Answer[1] = 1), 'the answer''s bytes');
  CheckNumber(Other.ReceiveCredits, 0, 'the read''s credit is back');
  CheckNumber(MeiSend(@Other, @Data[0], 3, 0, False, True, 50), MeiErrorTimerExpired, 'no credit: the write times out');
  CheckNumber(MeiSend(@Other, @Data[0], 600, 0, False, True, 50), MeiErrorFileTooBig, 'over the mtu: -EFBIG');
  Me.SentCount := 0;
  CheckNumber(MeiDisconnectClient(@Other), 0, 'disconnect');
  CheckNumber(Me.Sent[0][1], $00010307, 'CLIENT_DISCONNECT_REQ');
  Check(Other.State = MeiFileDisconnected, 'disconnected');
  CheckNumber(Device.MeClients[DynamicAddress].ConnectCount, 0, 'the firmware client is free');
  MeiUnlinkClient(@Other);
  CheckNumber(Device.OpenHandleCount, 0, 'unlinked');
end;

procedure CheckFirmwareReset;
begin
  NewDevice;
  Started;
  RunWork;
  Me.MeReady := False;
  RaiseInterrupt;
  Deliver;
  Check(Logged('FW not ready: resetting: dev_state = 3'), 'the firmware went not ready');
  Check(MeiWorkReset in PendingWork, 'reset_work scheduled');
  Lines.Clear;
  Me.SentCount := 0;
  RunWork;
  Check(Logged('unexpected reset: dev_state = ENABLED fw status = 00000000 00010048 00000000 00000000 00000000 00000000'),
    'unexpected reset with the firmware status');
  Check(Device.State = MeiStateEnabled, 'enabled again');
  CheckNumber(Me.ResetCount, 2, 'a second link reset');
  Check(Device.FirmwareVersionReceived, 'the version was asked again');
  CheckNumber(Device.ResetCount, 0, 'the reset count starts again once enabled');
end;

procedure CheckStop;
begin
  NewDevice;
  Started;
  RunWork;
  MeiStop(@Device);
  Check(Device.State = MeiStateDisabled, 'disabled after the stop');
  CheckNumber(Me.ResetCount, 2, 'the stop resets the link');
  CheckNumber(Me.HostFlags and (MeiHostReset or MeiHostEnableMask or MeiHostReady), 0,
    'H_RST released, interrupts off, not ready');
  CheckNumber(Device.MeClientCount, 0, 'the firmware clients are gone');
  Check(not Me.StopSeen, 'no HOST_STOP (mei_stop sends none)');
end;

procedure CheckD0i3;
begin
  NewDevice;
  Me.Status1 := MeiStatus1D0i3Supported;
  Me.D0i3 := MeiD0i3Entered;
  CheckNumber(Started, 0, 'start from D0i3');
  Check(Device.D0i3Supported, 'D0i3 from HFS_1');
  Check(Device.PowerGateState = MeiPowerGateOff, 'D0i3 left before the reset');
  CheckNumber(Me.D0i3 and MeiD0i3Entered, 0, 'I3 cleared');
  Check(Device.State = MeiStateEnabled, 'and the link is up');
  MeiStop(@Device);
  CheckNumber(Me.D0i3, MeiD0i3Entered, 'the stop enters D0i3 without an interrupt request');
  Check(Device.PowerGateState = MeiPowerGateOn, 'power gated after the stop');
end;

procedure CheckFailures;
var
  Other: TMeiHostClient;
begin
  NewDevice;
  Me.Dead := True;
  CheckNumber(Started, MeiErrorNoDevice, 'no ready from the ME');
  Check(Logged('wait hw ready failed'), 'wait hw ready failed');
  Check(Logged('hw_start failed ret = -62 fw status = '), 'hw_start failed with the status');
  Check(Logged('reset: reached maximal consecutive resets: disabling the device'), 'three resets at most');
  Check(Logged('link layer initialization failed.'), 'the link failed');
  Check(Device.State = MeiStateDisabled, 'disabled');
  NewDevice;
  Me.Silent := True;
  CheckNumber(Started, MeiErrorNoDevice, 'no HBM answer');
  Check(Logged('waiting for mei start failed'), 'waiting for mei start failed');
  Check(Logged('HBM haven''t started'), 'HBM haven''t started');
  NewDevice;
  Me.Unsupported := True;
  Me.VersionMajor := 3;
  CheckNumber(Started, MeiErrorNoDevice, 'a version we do not speak');
  Check(Logged('hbm: start: version mismatch - stopping the driver.'), 'version mismatch');
  Check(Me.StopSeen, 'HOST_STOP sent');
  Check(Logged('hbm: stop response: resetting.'), 'the stop answer');
  NewDevice;
  Started;
  PushWord(MeiHeaderReservedMask or 4);
  PushWord(0);
  RaiseInterrupt;
  Deliver;
  Check(Logged('corrupted message header 0x0E000004'), 'a reserved bit: corrupted');
  Check(Logged('mei_irq_read_handler ret = -74'), '-EBADMSG');
  Check(MeiWorkReset in PendingWork, 'and a reset');
  NewDevice;
  Started;
  PushWord(MeiHeader(5, 9, 4, True));
  PushWord(0);
  RaiseInterrupt;
  Lines.Clear;
  Deliver;
  Check(Logged('no destination client found 0x80040905'), 'a message for nobody');
  NewDevice;
  Started;
  PushWord(MeiHeader(5, 0, 4, True));
  PushWord(0);
  RaiseInterrupt;
  PendingWork := [];
  Lines.Clear;
  Deliver;
  Check(PendingWork = [], 'a fixed address message nobody connected is dropped');
  CheckNumber(MeiCountFullReadSlots(@Device), 0, 'and read away');
  NewDevice;
  Device.State := MeiStateInitClients;
  Device.HbmState := HbmEnumerateClients;
  Device.InitClientsTimer := 2;
  Check(MeiTimer(@Device), 'the stall timer runs again');
  Check(not MeiTimer(@Device), 'until it expires');
  Check(Logged('timer: init clients timeout hbm_state = 4'), 'init clients timeout');
  Check(MeiWorkReset in PendingWork, 'resets');
  NewDevice;
  Started;
  MeiInitializeClient(@Other, @Device);
  MeiLinkClient(@Other);
  Other.State := MeiFileConnecting;
  Other.TimerCount := 1;
  PendingWork := [];
  Check(not MeiTimer(@Device), 'a connect timed out');
  Check(Other.State = MeiFileDisconnectRequired, 'HBM 2.0: disconnect rather than reset');
  Check(PendingWork = [], 'no reset');
end;
