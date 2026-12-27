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
  The Intel Management Engine Interface (MEI): the values and records
  its units share, from Linux 7.3.7's drivers/misc/mei (hw.h,
  hw-me-regs.h, mei_dev.h, hbm.h, client.h).

  A device record carries the hardware (registers and configuration
  space as routines, so the host test can play the firmware) and the
  environment: the device lock, waits for the firmware, the work that
  Linux runs on its workqueue (reset_work, bus_rescan_work) and the
  2 s stall timer. Errors are negative Linux errno values.

  Requests are Linux's request blocks (struct mei_cl_cb) on its lists:
  the device's control messages to write (ctrl_wr_list) and those
  waiting for their answer (ctrl_rd_list), the writes to send
  (write_list) and those the firmware has not taken yet
  (write_waiting_list), and each client's pending and completed reads
  (rd_pending, rd_completed). The interrupt thread moves the finished
  ones to a list of its own and completes them at its end
  (mei_irq_compl_handler). Memory comes from the device's Allocate and
  Release routines.
}
unit Drivers.MeiTypes;

{$mode objfpc}

interface

const
  { Errors (negative errno, as Linux returns them). }
  MeiErrorNoEntry = -2;
  MeiErrorIo = -5;
  MeiErrorTryAgain = -11;
  MeiErrorNoMemory = -12;
  MeiErrorFault = -14;
  MeiErrorBusy = -16;
  MeiErrorNoDevice = -19;
  MeiErrorInvalid = -22;
  MeiErrorTooManyFiles = -24;
  MeiErrorNotTty = -25;
  MeiErrorFileTooBig = -27;
  MeiErrorRange = -34;
  MeiErrorNoData = -61;
  MeiErrorTimerExpired = -62;
  MeiErrorProtocol = -71;
  MeiErrorBadMessage = -74;
  MeiErrorOverflow = -75;
  MeiErrorMessageSize = -90;
  MeiErrorNotSupported = -95;

  { Registers (hw-me-regs.h): the host circular buffer's write window,
    the host control and status, the ME's read window, the ME's control
    and status as the host sees it, power gating, D0i3 and ME_TRC. }
  MeiHostBufferWindow = $00;
  MeiHostStatus = $04;
  MeiMeBufferWindow = $08;
  MeiMeStatus = $0C;
  MeiHostPowerGating = $10;
  MeiD0i3Control = $800;
  MeiTraceRegister = $30;

  { H_CSR. }
  MeiHostDepthMask = $FF000000;
  MeiHostWritePointerMask = $00FF0000;
  MeiHostReadPointerMask = $0000FF00;
  MeiHostReset = $00000010;
  MeiHostReady = $00000008;
  MeiHostInterruptGenerate = $00000004;
  MeiHostInterruptStatus = $00000002;
  MeiHostInterruptEnable = $00000001;
  MeiD0i3InterruptEnable = $00000020;
  MeiD0i3InterruptStatus = $00000040;
  MeiHostEnableMask = MeiHostInterruptEnable or MeiD0i3InterruptEnable;
  MeiHostStatusMask = MeiHostInterruptStatus or MeiD0i3InterruptStatus;

  { ME_CSR_HA. }
  MeiMeDepthMask = $FF000000;
  MeiMeWritePointerMask = $00FF0000;
  MeiMeReadPointerMask = $0000FF00;
  MeiMePowerGatingCapable = $00000040;
  MeiMeReset = $00000010;
  MeiMeReady = $00000008;

  { H_HPG_CSR and H_D0I3C. }
  MeiPowerGatingExit = $00000001;
  MeiPowerGatingIsolation = $00000002;
  MeiD0i3InProgress = $00000001;
  MeiD0i3InterruptRequest = $00000002;
  MeiD0i3Entered = $00000004;

  { Configuration space: the firmware status registers. }
  MeiFirmwareStatus1 = $40;
  MeiFirmwareStatus2 = $48;
  MeiFirmwareStatus3 = $60;
  MeiFirmwareStatus4 = $64;
  MeiFirmwareStatus5 = $68;
  MeiFirmwareStatus6 = $6C;
  MeiStatus1D0i3Supported = $80000000;
  MeiStatus1OperationModeMask = $000F0000;
  MeiStatus1OperationModeSps = $000F0000;
  MeiStatus2D3Block = $00000080;
  MeiStatus3ExtendedSkuMask = $0000000F;
  MeiStatus3ExtendedSkuIoe = $00000001;
  MeiStatus3SkuMask = $00000070;
  MeiStatus3SkuIgnition = $00000000;
  MeiStatus3SkuSps = $00000060;
  MeiFirmwareStatusMaximum = 6;

  { Timeouts (hw.h, init.c), milliseconds; the stall timer's ticks are
    2 s (MEI_STALL_TIMER_FREQ). }
  MeiHardwareReadyMilliseconds = 2000;
  MeiConnectTicks = 3;
  MeiClientConnectMilliseconds = 15000;
  MeiClientsInitTicks = 15;
  MeiPowerGatingMilliseconds = 1000;
  MeiD0i3Milliseconds = 5000;
  MeiHbmMilliseconds = 1000;
  MeiMkhiReceiveMilliseconds = 500;
  MeiStallTimerMilliseconds = 2000;
  MeiMaximumConsecutiveResets = 3;

  { The HBM protocol (hw.h): the version spoken and where features
    begin. }
  HbmMajorVersion = 2;
  HbmMinorVersion = 2;
  HbmMajorVersionPgi = 1; HbmMinorVersionPgi = 1;
  HbmMajorVersionDc = 2;
  HbmMajorVersionIe = 2;
  HbmMajorVersionDot = 2;
  HbmMajorVersionEv = 2;
  HbmMajorVersionFa = 2;
  HbmMajorVersionOs = 2;
  HbmMajorVersionDr = 2; HbmMinorVersionDr = 1;
  HbmMajorVersionVt = 2; HbmMinorVersionVt = 2;
  HbmMajorVersionGsc = 2; HbmMinorVersionGsc = 2;
  HbmMajorVersionCap = 2; HbmMinorVersionCap = 2;
  HbmMajorVersionCd = 2; HbmMinorVersionCd = 2;

  HbmHostStartRequest = $01;
  HbmHostStartAnswer = $81;
  HbmHostStopRequest = $02;
  HbmHostStopAnswer = $82;
  HbmMeStopRequest = $03;
  HbmEnumerateRequest = $04;
  HbmEnumerateAnswer = $84;
  HbmPropertiesRequest = $05;
  HbmPropertiesAnswer = $85;
  HbmConnectRequest = $06;
  HbmConnectAnswer = $86;
  HbmDisconnectRequest = $07;
  HbmDisconnectAnswer = $87;
  HbmFlowControl = $08;
  HbmIsolationEntryRequest = $0A;
  HbmIsolationEntryAnswer = $8A;
  HbmIsolationExitRequest = $0B;
  HbmIsolationExitAnswer = $8B;
  HbmAddClientRequest = $0F;
  HbmAddClientAnswer = $8F;
  HbmNotifyRequest = $10;
  HbmNotifyAnswer = $90;
  HbmNotification = $11;
  HbmDmaSetupRequest = $12;
  HbmDmaSetupAnswer = $92;
  HbmCapabilitiesRequest = $13;
  HbmCapabilitiesAnswer = $93;
  HbmClientDmaMapAnswer = $94;
  HbmClientDmaUnmapAnswer = $95;

  { enum mei_hbm_status. }
  HbmStatusSuccess = 0;
  HbmStatusClientNotFound = 1;
  HbmStatusAlreadyExists = 2;
  HbmStatusRejected = 3;
  HbmStatusInvalidParameter = 4;
  HbmStatusNotAllowed = 5;
  HbmStatusAlreadyStarted = 6;
  HbmStatusNotStarted = 7;

  HbmEnumerateAllowAdd = $01;
  HbmEnumerateImmediate = $02;
  HbmCapabilityVtag = $01;
  HbmCapabilityGsc = $02;
  HbmCapabilityClientDma = $04;
  HbmStopReasonDriver = 0;

  { The message header (struct mei_msg_hdr): me_addr 0-7, host_addr
    8-15, length 16-24, reserved 25-27, extended, dma_ring, internal,
    msg_complete. MEI_MSG_MAX_LEN_MASK is GENMASK(9, 0). }
  MeiMessageMaximumLengthMask = $3FF;
  MeiHeaderReservedMask = $07 shl 25;
  MeiHeaderExtended = 1 shl 28;
  MeiHeaderDmaRing = 1 shl 29;
  MeiHeaderInternal = 1 shl 30;
  MeiHeaderComplete = LongWord(1) shl 31;
  MeiExtendedVtag = 1;
  MeiExtendedGsc = 2;

  MeiSlotBytes = 4;
  MeiReadBufferBytes = 128 * MeiSlotBytes;
  MeiClientsMaximum = 256;
  MeiOpenHandlesMaximum = MeiClientsMaximum - 1;
  MeiFirmwareVersionBlocks = 3;
  { MEI_TX_QUEUE_LIMIT_DEFAULT: writes a client may have queued. }
  MeiTransmitQueueLimit = 50;
  { MEI_LINK_RESET_WAIT_TIMEOUT_MSEC: a connect caught in a link reset
    waits this long for it to end (mei_ioctl_connect_client). }
  MeiLinkResetWaitMilliseconds = 500;
  { The vtag extended header (struct mei_ext_hdr_vtag): one slot. }
  MeiVtagHeaderSlots = 1;

type
  TMeiDeviceState = (MeiStateUninitialized, MeiStateInitializing, MeiStateInitClients, MeiStateEnabled,
    MeiStateResetting, MeiStateDisabled, MeiStatePoweringDown, MeiStatePowerDown, MeiStatePowerUp);
  TMeiHbmState = (HbmIdle, HbmStarting, HbmCapabilitySetup, HbmDmaRingSetup, HbmEnumerateClients,
    HbmClientProperties, HbmStarted, HbmStopped);
  TMeiPowerGateState = (MeiPowerGateOff, MeiPowerGateOn);
  TMeiPowerGateEvent = (MeiPgEventIdle, MeiPgEventWait, MeiPgEventReceived, MeiPgEventInterruptWait,
    MeiPgEventInterruptReceived);
  TMeiClientState = (MeiFileUninitialized, MeiFileInitializing, MeiFileConnecting, MeiFileConnected,
    MeiFileDisconnecting, MeiFileDisconnectReply, MeiFileDisconnectRequired, MeiFileDisconnected);
  TMeiWritingState = (MeiWriteIdle, MeiWriting, MeiWriteComplete);
  { enum mei_cb_file_ops: what a request block is for (notifications
    and client DMA are never asked for here). }
  TMeiOperation = (MeiOperationRead, MeiOperationWrite, MeiOperationConnect, MeiOperationDisconnect,
    MeiOperationDisconnectAnswer);
  TMeiWork = (MeiWorkReset, MeiWorkRescan);
  TMeiLogKind = (MeiLogText, MeiLogDecimal, MeiLogHex);

  TMeiUuid = array[0..15] of Byte;

  { struct mei_client_properties, 24 bytes. }
  PMeiClientProperties = ^TMeiClientProperties;
  TMeiClientProperties = packed record
    ProtocolName: TMeiUuid;
    ProtocolVersion: Byte;
    MaximumConnections: Byte;
    FixedAddress: Byte;
    { single_recv_buf (bit 0), vt_supported (bit 1). }
    Flags: Byte;
    MaximumMessageLength: LongWord;
  end;

  PMeiMeClient = ^TMeiMeClient;
  TMeiMeClient = record
    Active: Boolean;
    Properties: TMeiClientProperties;
    ClientId: Byte;
    TransmitCredits: LongInt;
    ConnectCount: LongInt;
    { The bus has seen it (bus_added): its fixups ran. }
    BusAdded: Boolean;
  end;

  PMeiDevice = ^TMeiDevice;
  PMeiHostClient = ^TMeiHostClient;
  PMeiRequest = ^TMeiRequest;
  PMeiRequestList = ^TMeiRequestList;

  { A list_head of request blocks, oldest first. }
  TMeiRequestList = record
    First, Last: PMeiRequest;
  end;

  { struct mei_cl_cb. }
  TMeiRequest = record
    Next, Previous: PMeiRequest;
    { The list it is on; nil when on none (list_del_init). }
    List: PMeiRequestList;
    Client: PMeiHostClient;
    Operation: TMeiOperation;
    { The open file it belongs to (cb->fp); nil for the kernel's. }
    Owner: Pointer;
    { buf.data and buf.size (rounded up to a slot when allocated), and
      how far it was written or filled (buf_idx). }
    Data: PByte;
    Size: LongWord;
    Index: LongWord;
    Status: LongInt;
    Vtag: Byte;
    Internal: Boolean;
    Blocking: Boolean;
  end;

  { struct mei_cl. }
  TMeiHostClient = record
    Next: PMeiHostClient;
    Device: PMeiDevice;
    MeClient: PMeiMeClient;
    HostId: Byte;
    State: TMeiClientState;
    Status: LongInt;
    TimerCount: LongInt;
    TransmitCredits: LongInt;
    ReceiveCredits: LongInt;
    WritingState: TMeiWritingState;
    { Writes on the write lists (tx_cb_queued). }
    TransmitQueued: LongInt;
    ReadPending: TMeiRequestList;
    ReadCompleted: TMeiRequestList;
    { The open file (cl->fp). }
    Owner: Pointer;
    { The vtag map, of one open file here: its vtag and whether it waits
      for a read (struct mei_cl_vtag). }
    HasVtag: Boolean;
    Vtag: Byte;
    VtagOwner: Pointer;
    VtagPendingRead: Boolean;
    { The /dev/mei open's own state. }
    Context: Pointer;
  end;

  TMeiRegisterRead = function(Context: Pointer; Offset: LongWord): LongWord;
  TMeiRegisterWrite = procedure(Context: Pointer; Offset, Value: LongWord);
  { pci_read_config_dword as an errno. }
  TMeiConfigRead = function(Context: Pointer; Offset: LongWord; out Value: LongWord): LongInt;
  TMeiDeviceRoutine = procedure(Device: PMeiDevice);
  { Waits at most Milliseconds for Wake, with the device lock released;
    False when nothing came. }
  TMeiWaitRoutine = function(Device: PMeiDevice; Milliseconds: LongWord): Boolean;
  TMeiWorkRoutine = procedure(Device: PMeiDevice; Work: TMeiWork);
  TMeiClockRoutine = function(Device: PMeiDevice): QWord;
  TMeiLogRoutine = procedure(Device: PMeiDevice; Text: PChar; Kind: TMeiLogKind; Number: Int64);
  TMeiCondition = function(Device: PMeiDevice; Context: Pointer): Boolean;
  TMeiAllocateRoutine = function(Device: PMeiDevice; Bytes: LongWord): Pointer;
  TMeiReleaseRoutine = procedure(Device: PMeiDevice; Memory: Pointer);
  TMeiClientRoutine = procedure(Client: PMeiHostClient);

  TMeiFirmwareVersion = record
    Platform: Byte;
    Major: Byte;
    Minor: Word;
    Hotfix: Word;
    BuildNumber: Word;
  end;

  TMeiDevice = record
    Context: Pointer;
    ReadRegister: TMeiRegisterRead;
    WriteRegister: TMeiRegisterWrite;
    ReadConfig: TMeiConfigRead;
    Lock: TMeiDeviceRoutine;
    Unlock: TMeiDeviceRoutine;
    WaitForChange: TMeiWaitRoutine;
    Wake: TMeiDeviceRoutine;
    ScheduleWork: TMeiWorkRoutine;
    { The stall timer: mei_timer in 2 s. }
    ScheduleTimer: TMeiDeviceRoutine;
    { Synchronizes with an interrupt being handled (synchronize_irq). }
    SynchronizeInterrupt: TMeiDeviceRoutine;
    { mei_cancel_work: queued work dropped, running work waited for,
      the timer stopped; called without the lock. }
    CancelWork: TMeiDeviceRoutine;
    { The bus's devices go (mei_cl_bus_remove_devices); no lock. }
    RemoveBusDevices: TMeiDeviceRoutine;
    Clock: TMeiClockRoutine;
    Log: TMeiLogRoutine;
    { Zeroed memory for request blocks, and its release. }
    Allocate: TMeiAllocateRoutine;
    Release: TMeiReleaseRoutine;
    { A client's reads, writes or connection changed (its rx_wait,
      tx_wait and wait woken); may be nil. }
    ClientChanged: TMeiClientRoutine;

    { The configuration (struct mei_cfg). }
    StatusRegisterCount: Integer;
    StatusRegisters: array[0..MeiFirmwareStatusMaximum - 1] of Word;
    FirmwareVersionSupported: Boolean;
    TraceSupported: Boolean;
    UsesPolling: Boolean;

    { struct mei_me_hw. }
    HostBufferDepth: Byte;
    D0i3Supported: Boolean;
    PowerGateState: TMeiPowerGateState;
    PowerGateEvent: TMeiPowerGateEvent;
    PowerGateBlocked: Boolean;

    State: TMeiDeviceState;
    HbmState: TMeiHbmState;
    ResetCount: Integer;
    HardwareReadyReceived: Boolean;
    HostBufferReady: Boolean;
    InitClientsTimer: Integer;
    VersionMajor: Byte;
    VersionMinor: Byte;
    FeaturePowerGating, FeatureDynamicClients, FeatureImmediateEnumerate, FeatureDisconnectOnTimeout,
    FeatureNotifications, FeatureFixedAddress, FeatureOsVersion, FeatureDmaRing, FeatureVtag,
    FeatureGsc, FeatureCapabilities, FeatureClientDma: Boolean;

    { The header being read (rd_msg_hdr) and the message buffer. }
    ReadHeader: array[0..7] of LongWord;
    ReadHeaderCount: Integer;
    ReadMessage: array[0..MeiReadBufferBytes - 1] of Byte;

    ClientMap: array[0..31] of Byte;
    HostClientMap: array[0..31] of Byte;
    MeClients: array[0..MeiClientsMaximum - 1] of TMeiMeClient;
    { me_clients' list: the last added first (list_add). }
    MeClientOrder: array[0..MeiClientsMaximum - 1] of Byte;
    MeClientCount: Integer;
    { file_list, in the order clients were linked. }
    HostClients: PMeiHostClient;
    OpenHandleCount: Integer;
    ControlWriteList: TMeiRequestList;
    ControlReadList: TMeiRequestList;
    WriteList: TMeiRequestList;
    WriteWaitingList: TMeiRequestList;
    TransmitQueueLimit: LongInt;

    FirmwareVersions: array[0..MeiFirmwareVersionBlocks - 1] of TMeiFirmwareVersion;
    FirmwareVersionReceived: Boolean;
    FirmwareVersionCount: Integer;
  end;

{ The header word of a message to or from Me (an ME client's id) and
  Host (a host client's). }
function MeiHeader(MeAddress, HostAddress: Byte; Length: LongWord; Complete: Boolean): LongWord;
function MeiHeaderMe(Header: LongWord): Byte;
function MeiHeaderHost(Header: LongWord): Byte;
function MeiHeaderLength(Header: LongWord): LongWord;
function MeiDataToSlots(Length: LongWord): LongWord;

procedure MeiSay(Device: PMeiDevice; Text: PChar);
procedure MeiSayNumber(Device: PMeiDevice; Text: PChar; Number: Int64);
procedure MeiSayHex(Device: PMeiDevice; Text: PChar; Number: Int64);

{ Waits until Condition holds (checked with the lock held) or
  Milliseconds pass; True if it held. The lock is released while
  waiting, as wait_event_timeout between mutex_unlock and mutex_lock. }
function MeiWaitUntil(Device: PMeiDevice; Condition: TMeiCondition; Context: Pointer;
  Milliseconds: LongWord): Boolean;

{ Building a message: Text, or Number in decimal, at Position. }
procedure MeiAppendText(var Buffer: array of Char; var Position: Integer; Text: PChar);
procedure MeiAppendDecimal(var Buffer: array of Char; var Position: Integer; Number: Int64);

procedure MeiSetState(Device: PMeiDevice; State: TMeiDeviceState);
function MeiStateName(State: TMeiDeviceState): PChar;
function MeiUuidEqual(constref Left, Right: TMeiUuid): Boolean;

implementation

function MeiHeader(MeAddress, HostAddress: Byte; Length: LongWord; Complete: Boolean): LongWord;
begin
  Result := LongWord(MeAddress) or (LongWord(HostAddress) shl 8) or ((Length and $1FF) shl 16);
  if Complete then
    Result := Result or MeiHeaderComplete;
end;

function MeiHeaderMe(Header: LongWord): Byte;
begin
  Result := Byte(Header);
end;

function MeiHeaderHost(Header: LongWord): Byte;
begin
  Result := Byte(Header shr 8);
end;

function MeiHeaderLength(Header: LongWord): LongWord;
begin
  { u32 length:9. }
  Result := (Header shr 16) and $1FF;
end;

function MeiDataToSlots(Length: LongWord): LongWord;
begin
  Result := (Length + MeiSlotBytes - 1) div MeiSlotBytes;
end;

procedure MeiSay(Device: PMeiDevice; Text: PChar);
begin
  if Device^.Log <> nil then
    Device^.Log(Device, Text, MeiLogText, 0);
end;

procedure MeiSayNumber(Device: PMeiDevice; Text: PChar; Number: Int64);
begin
  if Device^.Log <> nil then
    Device^.Log(Device, Text, MeiLogDecimal, Number);
end;

procedure MeiSayHex(Device: PMeiDevice; Text: PChar; Number: Int64);
begin
  if Device^.Log <> nil then
    Device^.Log(Device, Text, MeiLogHex, Number);
end;

function MeiWaitUntil(Device: PMeiDevice; Condition: TMeiCondition; Context: Pointer;
  Milliseconds: LongWord): Boolean;
var
  Deadline, Now: QWord;
begin
  Deadline := Device^.Clock(Device) + Milliseconds;
  repeat
    if Condition(Device, Context) then
      Exit(True);
    Now := Device^.Clock(Device);
    if Now >= Deadline then
      Exit(False);
    Device^.Unlock(Device);
    Device^.WaitForChange(Device, LongWord(Deadline - Now));
    Device^.Lock(Device);
  until False;
end;

procedure MeiAppendText(var Buffer: array of Char; var Position: Integer; Text: PChar);
begin
  while (Text^ <> #0) and (Position < High(Buffer)) do
  begin
    Buffer[Position] := Text^;
    Inc(Position);
    Inc(Text);
  end;
  Buffer[Position] := #0;
end;

procedure MeiAppendDecimal(var Buffer: array of Char; var Position: Integer; Number: Int64);
var
  Digits: array[0..20] of Char;
  Count: Integer;
  Value: QWord;
begin
  if Number < 0 then
  begin
    MeiAppendText(Buffer, Position, '-');
    Value := QWord(-Number);
  end
  else
    Value := QWord(Number);
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while (Count > 0) and (Position < High(Buffer)) do
  begin
    Dec(Count);
    Buffer[Position] := Digits[Count];
    Inc(Position);
  end;
  Buffer[Position] := #0;
end;

procedure MeiSetState(Device: PMeiDevice; State: TMeiDeviceState);
begin
  if Device^.State = State then
    Exit;
  Device^.State := State;
  { wake_up_interruptible_all(&dev->wait_dev_state). }
  Device^.Wake(Device);
end;

function MeiStateName(State: TMeiDeviceState): PChar;
const
  Names: array[TMeiDeviceState] of PChar = ('unknown', 'INITIALIZING', 'INIT_CLIENTS', 'ENABLED',
    'RESETTING', 'DISABLED', 'POWERING_DOWN', 'POWER_DOWN', 'POWER_UP');
begin
  Result := Names[State];
end;

function MeiUuidEqual(constref Left, Right: TMeiUuid): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    if Left[Index] <> Right[Index] then
      Exit(False);
  Result := True;
end;

end.
