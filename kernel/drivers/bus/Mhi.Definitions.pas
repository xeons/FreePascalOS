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
  The Modem Host Interface's definitions (Linux 7.3.7's
  drivers/bus/mhi/common.h, host/internal.h and include/linux/mhi.h,
  GPL-2.0): the MMIO register map, the BHI and BHIe boot registers, the
  context structures the host shares with the device (channel, event
  and command contexts, ring elements, BHIe vector entries) and the
  element encodings. Pure: the host test checks every offset, size and
  value against Linux's headers compiled on the host
  (tools/WirelessTest/make-ath11k-layouts.py).
}
unit Mhi.Definitions;

{$mode objfpc}

interface

const
  { MMIO registers (common.h). }
  MhiRegisterLength = $00;
  MhiVersion = $08;
  MhiConfiguration = $10;
  MhiChannelDoorbellOffset = $18;
  MhiEventDoorbellOffset = $20;
  MhiBhiOffset = $28;
  MhiBhieOffset = $2C;
  MhiDebugOffset = $30;
  MhiControl = $38;
  MhiStatus = $48;
  MhiChannelContextBaseLower = $58;
  MhiChannelContextBaseHigher = $5C;
  MhiEventContextBaseLower = $60;
  MhiEventContextBaseHigher = $64;
  MhiCommandContextBaseLower = $68;
  MhiCommandContextBaseHigher = $6C;
  MhiCommandDoorbellLower = $70;
  MhiCommandDoorbellHigher = $74;
  MhiControlBaseLower = $80;
  MhiControlBaseHigher = $84;
  MhiControlLimitLower = $88;
  MhiControlLimitHigher = $8C;
  MhiDataBaseLower = $98;
  MhiDataBaseHigher = $9C;
  MhiDataLimitLower = $A0;
  MhiDataLimitHigher = $A4;
  { MHI_SOC_RESET_REQ_OFFSET and MHI_SOC_RESET_REQ (internal.h). }
  MhiSocResetRequestOffset = $B0;
  MhiSocResetRequest = 1;

  { BHI, from the offset in BHIOFF. }
  BhiVersionMinor = $00;
  BhiVersionMajor = $04;
  BhiImageAddressLow = $08;
  BhiImageAddressHigh = $0C;
  BhiImageSize = $10;
  BhiImageTransferDoorbell = $18;
  BhiInterruptVector = $20;
  BhiExecutionEnvironment = $28;
  BhiStatusRegister = $2C;
  BhiErrorCode = $30;
  BhiErrorDebug1 = $34;
  BhiErrorDebug2 = $38;
  BhiErrorDebug3 = $3C;
  BhiSerialNumber = $40;
  BhiSblAntiRollbackVersion = $44;
  BhiSegmentCount = $48;
  BhiTransferDoorbellSequenceMask = $3FFFFFFF;
  BhiStatusMask = LongWord($C0000000);
  BhiStatusShift = 30;
  BhiStatusError = 3;
  BhiStatusSuccess = 2;
  BhiStatusReset = 0;

  { BHIe, from the offset in BHIEOFF. }
  BhieMsmSocId = $00;
  BhieTransmitVectorAddressLow = $2C;
  BhieTransmitVectorAddressHigh = $30;
  BhieTransmitVectorSize = $34;
  BhieTransmitVectorDoorbell = $3C;
  BhieTransmitVectorStatus = $44;
  BhieReceiveVectorAddressLow = $60;
  BhieReceiveVectorAddressHigh = $64;
  BhieReceiveVectorSize = $68;
  BhieReceiveVectorDoorbell = $70;
  BhieReceiveVectorStatus = $78;
  BhieSequenceMask = $3FFFFFFF;
  BhieStatusMask = LongWord($C0000000);
  BhieStatusShift = 30;
  BhieStatusReset = 0;
  BhieStatusTransferComplete = 2;
  BhieStatusError = 3;

  { Register fields. }
  MhiConfigurationHardwareEventRingsMask = LongWord($FF000000);
  MhiConfigurationHardwareEventRingsShift = 24;
  MhiConfigurationEventRingsMask = $00FF0000;
  MhiConfigurationEventRingsShift = 16;
  MhiConfigurationHardwareChannelsMask = $0000FF00;
  MhiConfigurationChannelsMask = $000000FF;
  MhiControlStateMask = $0000FF00;
  MhiControlStateShift = 8;
  MhiControlResetMask = $2;
  MhiStatusStateMask = $0000FF00;
  MhiStatusStateShift = 8;
  MhiStatusSystemErrorMask = $4;
  MhiStatusReadyMask = $1;

  { enum mhi_pkt_type. }
  MhiPacketInvalid = $00;
  MhiPacketNoOperationCommand = $01;
  MhiPacketTransfer = $02;
  MhiPacketCoalescing = $08;
  MhiPacketResetChannelCommand = $10;
  MhiPacketStopChannelCommand = $11;
  MhiPacketStartChannelCommand = $12;
  MhiPacketStateChangeEvent = $20;
  MhiPacketCommandCompletionEvent = $21;
  MhiPacketTransferEvent = $22;
  MhiPacketCoalescedTransferEvent = $28;
  MhiPacketExecutionEnvironmentEvent = $40;
  MhiPacketTimeSyncEvent = $48;
  MhiPacketBandwidthRequestEvent = $50;

  { enum mhi_ev_ccs. }
  MhiCompletionInvalid = $0;
  MhiCompletionSuccess = $1;
  MhiCompletionEndOfTransfer = $2;
  MhiCompletionOverflow = $3;
  MhiCompletionEndOfBlock = $4;
  MhiCompletionOutOfBlock = $5;
  MhiCompletionDoorbellMode = $6;
  MhiCompletionUndefinedError = $10;
  MhiCompletionBadElement = $11;

  { enum mhi_ch_state. }
  MhiChannelDisabled = 0;
  MhiChannelEnabled = 1;
  MhiChannelRunning = 2;
  MhiChannelSuspended = 3;
  MhiChannelStopped = 4;
  MhiChannelError = 5;

  { enum mhi_cmd_type. }
  MhiCommandNoOperation = 1;
  MhiCommandResetChannel = 16;
  MhiCommandStopChannel = 17;
  MhiCommandStartChannel = 18;

  { Context fields. }
  EventContextModerationCountMask = $0000FF00;
  EventContextModerationTimeMask = LongWord($FFFF0000);
  EventContextModerationTimeShift = 16;
  ChannelContextStateMask = $000000FF;
  ChannelContextBurstModeMask = $00000300;
  ChannelContextBurstModeShift = 8;
  ChannelContextPollConfigurationMask = $0000FC00;
  ChannelContextPollConfigurationShift = 10;

  { enum mhi_state. }
  MhiStateReset = $0;
  MhiStateReady = $1;
  MhiStateM0 = $2;
  MhiStateM1 = $3;
  MhiStateM2 = $4;
  MhiStateM3 = $5;
  MhiStateM3Fast = $6;
  MhiStateBhi = $7;
  MhiStateSystemError = $FF;

  { enum mhi_ee_type. }
  MhiEnvironmentPrimaryBootLoader = 0;
  MhiEnvironmentSecondaryBootLoader = 1;
  MhiEnvironmentMissionMode = 2;
  MhiEnvironmentRamDump = 3;
  MhiEnvironmentWlanFirmware = 4;
  MhiEnvironmentPassThrough = 5;
  MhiEnvironmentEmergencyDownload = 6;
  MhiEnvironmentFlashProgrammer = 7;
  MhiEnvironmentDisableTransition = 8;
  MhiEnvironmentNotSupported = 9;
  MhiEnvironmentMaximum = 10;

  { enum mhi_callback. }
  MhiCallbackIdle = 0;
  MhiCallbackPendingData = 1;
  MhiCallbackLowPowerEnter = 2;
  MhiCallbackLowPowerExit = 3;
  MhiCallbackRamDump = 4;
  MhiCallbackMissionMode = 5;
  MhiCallbackSystemError = 6;
  MhiCallbackFatalError = 7;
  MhiCallbackBandwidthRequest = 8;

  { enum mhi_ch_type (DMA_TO_DEVICE 1, DMA_FROM_DEVICE 2). }
  MhiChannelOutbound = 1;
  MhiChannelInbound = 2;
  MhiChannelInboundCoalesced = 3;
  { enum mhi_er_data_type. }
  MhiEventRingData = 0;
  MhiEventRingControl = 1;
  { enum mhi_db_brst_mode. }
  MhiDoorbellBurstDisable = 2;
  MhiDoorbellBurstEnable = 3;
  { MHI_ER_TYPE_VALID. }
  MhiEventRingTypeValid = 1;

  { enum mhi_pm_state (internal.h). }
  MhiPmDisable = 1 shl 0;
  MhiPmPowerOnReset = 1 shl 1;
  MhiPmM0 = 1 shl 2;
  MhiPmM2 = 1 shl 3;
  MhiPmM3Enter = 1 shl 4;
  MhiPmM3 = 1 shl 5;
  MhiPmM3Exit = 1 shl 6;
  MhiPmFirmwareDownloadError = 1 shl 7;
  MhiPmSystemErrorDetect = 1 shl 8;
  MhiPmSystemErrorProcess = 1 shl 9;
  MhiPmSystemErrorFail = 1 shl 10;
  MhiPmShutdownProcess = 1 shl 11;
  MhiPmLinkDownFatal = 1 shl 12;
  MhiPmRegisterAccessValid = MhiPmPowerOnReset or MhiPmM0 or MhiPmM2 or MhiPmM3Enter or MhiPmM3Exit or
    MhiPmSystemErrorDetect or MhiPmSystemErrorProcess or MhiPmSystemErrorFail or MhiPmShutdownProcess or
    MhiPmFirmwareDownloadError;
  MhiPmWakeDoorbellClearValid = MhiPmM0 or MhiPmM2 or MhiPmM3Exit;
  MhiPmWakeDoorbellSetValid = MhiPmM2;

  { enum dev_st_transition. }
  MhiTransitionPrimaryBootLoader = 0;
  MhiTransitionReady = 1;
  MhiTransitionSecondaryBootLoader = 2;
  MhiTransitionMissionMode = 3;
  MhiTransitionFlashProgrammer = 4;
  MhiTransitionSystemError = 5;
  MhiTransitionDisable = 6;
  MhiTransitionDisableDestroyDevice = 7;

  { internal.h. }
  MhiCommandRings = 1;
  MhiCommandElementsPerRing = 128;
  MhiPrimaryCommandRing = 0;
  MhiDeviceWakeDoorbell = 127;
  MhiMaximumTransferUnit = $FFFF;

type
  { struct mhi_event_ctxt, mhi_chan_ctxt and mhi_cmd_ctxt: three 32-bit
    words, then four 64-bit fields aligned to 4 (44 bytes). }
  TMhiContext = packed record
    Word0: LongWord;
    Word1: LongWord;
    Word2: LongWord;
    RingBase: QWord;
    RingLength: QWord;
    ReadPointer: QWord;
    WritePointer: QWord;
  end;
  PMhiContext = ^TMhiContext;

  { struct mhi_ring_element. }
  TMhiRingElement = packed record
    Pointer: QWord;
    Dword0: LongWord;
    Dword1: LongWord;
  end;
  PMhiRingElement = ^TMhiRingElement;

  { struct bhi_vec_entry. }
  TBhiVectorEntry = packed record
    BusAddress: QWord;
    Size: QWord;
  end;
  PBhiVectorEntry = ^TBhiVectorEntry;

const
  { Within a context: intmod/chcfg, ertype/chtype, msivec/erindex. }
  MhiContextModerationOrConfiguration = 0;
  MhiContextTypeWord = 4;
  MhiContextVectorOrEventRing = 8;
  MhiContextRingBase = 12;
  MhiContextRingLength = 20;
  MhiContextReadPointer = 28;
  MhiContextWritePointer = 36;

{ The ring element encodings (MHI_TRE_* in common.h). }
function MhiCommandDword1(Channel, Command: LongWord): LongWord;
function MhiTransferDword0(Length: LongWord): LongWord;
function MhiTransferDword1(BlockEventInterrupt, EndOfTransfer, EndOfBlock, Chain: Boolean): LongWord;
function MhiEventCode(const Element: TMhiRingElement): LongWord;
function MhiEventLength(const Element: TMhiRingElement): LongWord;
function MhiEventChannel(const Element: TMhiRingElement): LongWord;
function MhiEventType(const Element: TMhiRingElement): LongWord;
{ MHI_TRE_GET_EV_STATE and MHI_TRE_GET_EV_EXECENV (the same field). }
function MhiEventState(const Element: TMhiRingElement): LongWord;
function MhiCommandChannel(const Element: TMhiRingElement): LongWord;
function MhiTransferChain(const Element: TMhiRingElement): Boolean;

{ MHI_IN_PBL, MHI_POWER_UP_CAPABLE, MHI_FW_LOAD_CAPABLE,
  MHI_IN_MISSION_MODE. }
function MhiInPrimaryBootLoader(Environment: LongWord): Boolean;
function MhiPowerUpCapable(Environment: LongWord): Boolean;
function MhiFirmwareLoadCapable(Environment: LongWord): Boolean;
function MhiInMissionMode(Environment: LongWord): Boolean;
{ MHI_PM_IN_ERROR_STATE, MHI_PM_IN_FATAL_STATE, MHI_PM_FATAL_ERROR,
  MHI_PM_IN_SUSPEND_STATE, MHI_EVENT_ACCESS_INVALID. }
function MhiPmInErrorState(State: LongWord): Boolean;
function MhiPmInFatalState(State: LongWord): Boolean;
function MhiPmFatalError(State: LongWord): Boolean;
function MhiPmInSuspendState(State: LongWord): Boolean;
function MhiEventAccessInvalid(State: LongWord): Boolean;
{ mhi_tryset_pm_state's table (dev_state_transitions in pm.c): the state
  after asking for To from From (From itself when not allowed). }
function MhiTrySetPmState(From, ToState: LongWord): LongWord;

function MhiEnvironmentName(Environment: LongWord): PChar;
function MhiStateName(State: LongWord): PChar;
function MhiPmStateName(State: LongWord): PChar;

implementation

function MhiCommandDword1(Channel, Command: LongWord): LongWord;
begin
  Result := ((Channel and $FF) shl 24) or ((Command and $FF) shl 16);
end;

function MhiTransferDword0(Length: LongWord): LongWord;
begin
  Result := Length and $FFFF;
end;

function MhiTransferDword1(BlockEventInterrupt, EndOfTransfer, EndOfBlock, Chain: Boolean): LongWord;
begin
  Result := MhiPacketTransfer shl 16;
  if BlockEventInterrupt then
    Result := Result or (1 shl 10);
  if EndOfTransfer then
    Result := Result or (1 shl 9);
  if EndOfBlock then
    Result := Result or (1 shl 8);
  if Chain then
    Result := Result or 1;
end;

function MhiEventCode(const Element: TMhiRingElement): LongWord;
begin
  Result := Element.Dword0 shr 24;
end;

function MhiEventLength(const Element: TMhiRingElement): LongWord;
begin
  Result := Element.Dword0 and $FFFF;
end;

function MhiEventChannel(const Element: TMhiRingElement): LongWord;
begin
  Result := Element.Dword1 shr 24;
end;

function MhiEventType(const Element: TMhiRingElement): LongWord;
begin
  Result := (Element.Dword1 shr 16) and $FF;
end;

function MhiEventState(const Element: TMhiRingElement): LongWord;
begin
  Result := Element.Dword0 shr 24;
end;

function MhiCommandChannel(const Element: TMhiRingElement): LongWord;
begin
  Result := Element.Dword1 shr 24;
end;

function MhiTransferChain(const Element: TMhiRingElement): Boolean;
begin
  Result := (Element.Dword1 and 1) <> 0;
end;

function MhiInPrimaryBootLoader(Environment: LongWord): Boolean;
begin
  Result := (Environment = MhiEnvironmentPrimaryBootLoader) or (Environment = MhiEnvironmentPassThrough) or
    (Environment = MhiEnvironmentEmergencyDownload);
end;

function MhiPowerUpCapable(Environment: LongWord): Boolean;
begin
  Result := MhiInPrimaryBootLoader(Environment) or (Environment = MhiEnvironmentMissionMode);
end;

function MhiFirmwareLoadCapable(Environment: LongWord): Boolean;
begin
  Result := (Environment = MhiEnvironmentPrimaryBootLoader) or (Environment = MhiEnvironmentEmergencyDownload);
end;

function MhiInMissionMode(Environment: LongWord): Boolean;
begin
  Result := (Environment = MhiEnvironmentMissionMode) or (Environment = MhiEnvironmentWlanFirmware) or
    (Environment = MhiEnvironmentFlashProgrammer);
end;

function MhiPmInErrorState(State: LongWord): Boolean;
begin
  Result := State >= MhiPmFirmwareDownloadError;
end;

function MhiPmInFatalState(State: LongWord): Boolean;
begin
  Result := State = MhiPmLinkDownFatal;
end;

function MhiPmFatalError(State: LongWord): Boolean;
begin
  Result := (State = MhiPmFirmwareDownloadError) or (State >= MhiPmSystemErrorFail);
end;

function MhiPmInSuspendState(State: LongWord): Boolean;
begin
  Result := (State and (MhiPmM3Enter or MhiPmM3)) <> 0;
end;

function MhiEventAccessInvalid(State: LongWord): Boolean;
begin
  Result := (State = MhiPmDisable) or MhiPmInErrorState(State);
end;

type
  TPmTransition = record
    FromState: LongWord;
    ToStates: LongWord;
  end;

const
  { dev_state_transitions, in its order: entry N is for the state BIT(N). }
  PmTransitions: array[0..12] of TPmTransition = (
    (FromState: MhiPmDisable; ToStates: MhiPmPowerOnReset),
    (FromState: MhiPmPowerOnReset; ToStates: MhiPmPowerOnReset or MhiPmDisable or MhiPmM0 or
      MhiPmSystemErrorDetect or MhiPmShutdownProcess or MhiPmLinkDownFatal or MhiPmFirmwareDownloadError),
    (FromState: MhiPmM0; ToStates: MhiPmM0 or MhiPmM2 or MhiPmM3Enter or MhiPmSystemErrorDetect or
      MhiPmShutdownProcess or MhiPmLinkDownFatal or MhiPmFirmwareDownloadError),
    (FromState: MhiPmM2; ToStates: MhiPmM0 or MhiPmSystemErrorDetect or MhiPmShutdownProcess or
      MhiPmLinkDownFatal),
    (FromState: MhiPmM3Enter; ToStates: MhiPmM3 or MhiPmSystemErrorDetect or MhiPmShutdownProcess or
      MhiPmLinkDownFatal),
    (FromState: MhiPmM3; ToStates: MhiPmM3Exit or MhiPmSystemErrorDetect or MhiPmLinkDownFatal),
    (FromState: MhiPmM3Exit; ToStates: MhiPmM0 or MhiPmSystemErrorDetect or MhiPmShutdownProcess or
      MhiPmLinkDownFatal),
    (FromState: MhiPmFirmwareDownloadError; ToStates: MhiPmFirmwareDownloadError or MhiPmSystemErrorDetect or
      MhiPmShutdownProcess or MhiPmLinkDownFatal),
    (FromState: MhiPmSystemErrorDetect; ToStates: MhiPmSystemErrorProcess or MhiPmShutdownProcess or
      MhiPmLinkDownFatal),
    (FromState: MhiPmSystemErrorProcess; ToStates: MhiPmPowerOnReset or MhiPmSystemErrorFail or
      MhiPmShutdownProcess or MhiPmLinkDownFatal),
    (FromState: MhiPmSystemErrorFail; ToStates: MhiPmSystemErrorDetect or MhiPmShutdownProcess or
      MhiPmLinkDownFatal),
    (FromState: MhiPmShutdownProcess; ToStates: MhiPmDisable or MhiPmLinkDownFatal),
    (FromState: MhiPmLinkDownFatal; ToStates: MhiPmLinkDownFatal or MhiPmDisable));

function MhiTrySetPmState(From, ToState: LongWord): LongWord;
var
  Index: Integer;
begin
  Result := From;
  if From = 0 then
    Exit;
  { find_last_bit }
  Index := 31;
  while (Index > 0) and ((From and (LongWord(1) shl Index)) = 0) do
    Dec(Index);
  if Index > High(PmTransitions) then
    Exit;
  if PmTransitions[Index].FromState <> From then
    Exit;
  if (PmTransitions[Index].ToStates and ToState) = 0 then
    Exit;
  Result := ToState;
end;

function MhiEnvironmentName(Environment: LongWord): PChar;
begin
  case Environment of
    MhiEnvironmentPrimaryBootLoader: Result := 'PRIMARY BOOTLOADER';
    MhiEnvironmentSecondaryBootLoader: Result := 'SECONDARY BOOTLOADER';
    MhiEnvironmentMissionMode: Result := 'MISSION MODE';
    MhiEnvironmentRamDump: Result := 'RAMDUMP DOWNLOAD MODE';
    MhiEnvironmentWlanFirmware: Result := 'WLAN FIRMWARE';
    MhiEnvironmentPassThrough: Result := 'PASS THROUGH';
    MhiEnvironmentEmergencyDownload: Result := 'EMERGENCY DOWNLOAD';
    MhiEnvironmentFlashProgrammer: Result := 'FLASH PROGRAMMER';
    MhiEnvironmentDisableTransition: Result := 'DISABLE';
    MhiEnvironmentNotSupported: Result := 'NOT SUPPORTED';
  else
    Result := 'INVALID_EE';
  end;
end;

function MhiStateName(State: LongWord): PChar;
begin
  case State of
    MhiStateReset: Result := 'RESET';
    MhiStateReady: Result := 'READY';
    MhiStateM0: Result := 'M0';
    MhiStateM1: Result := 'M1';
    MhiStateM2: Result := 'M2';
    MhiStateM3: Result := 'M3';
    MhiStateM3Fast: Result := 'M3 FAST';
    MhiStateBhi: Result := 'BHI';
    MhiStateSystemError: Result := 'SYS ERROR';
  else
    Result := 'INVALID MHI STATE';
  end;
end;

function MhiPmStateName(State: LongWord): PChar;
begin
  case State of
    MhiPmDisable: Result := 'DISABLE';
    MhiPmPowerOnReset: Result := 'POWER ON RESET';
    MhiPmM0: Result := 'M0';
    MhiPmM2: Result := 'M2';
    MhiPmM3Enter: Result := 'M?->M3';
    MhiPmM3: Result := 'M3';
    MhiPmM3Exit: Result := 'M3->M0';
    MhiPmFirmwareDownloadError: Result := 'Firmware Download Error';
    MhiPmSystemErrorDetect: Result := 'SYS ERROR Detect';
    MhiPmSystemErrorProcess: Result := 'SYS ERROR Process';
    MhiPmSystemErrorFail: Result := 'SYS ERROR Failure';
    MhiPmShutdownProcess: Result := 'SHUTDOWN Process';
    MhiPmLinkDownFatal: Result := 'Linkdown or Error Fatal Detect';
  else
    Result := 'Invalid State';
  end;
end;

end.
