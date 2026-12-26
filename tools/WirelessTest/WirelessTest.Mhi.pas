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
  The MHI host (Mhi.Definitions, Mhi.Host) against Linux: every register
  offset, mask, enum value and context layout against the numbers the C
  compiler gives for Linux's own headers (WirelessTest.QualcommLayouts.inc),
  then the whole power up, transfer and power down against a modelled
  device that answers as the QCA6390's MHI does: the SBL by BHI, READY,
  M0, the SBL execution environment, the AMSS image by BHIe, mission
  mode, channel commands, transfers both ways, M1, the RDDM crash and
  the reset.
}
unit WirelessTest.Mhi;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestMhi;

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Mhi.Definitions,
  Mhi.Host;

{$I WirelessTest.QualcommLayouts.inc}

const
  ModelRegisterSpace = $2000;
  ModelBhi = $200;
  ModelBhie = $300;
  ModelChannelDoorbells = $800;
  ModelEventDoorbells = $C00;

type
  TModelDevice = record
    Registers: array[0..ModelRegisterSpace div 4 - 1] of LongWord;
    Clock: QWord;
    Writes: TStringList;
    BhiImage: array of Byte;
    BhieImage: array of Byte;
    BhieSegments: Integer;
    CommandRead: QWord;
    Commands: TStringList;
    EventRead: array[0..1] of QWord;
    UplinkRead: QWord;
    Uplink: TStringList;
    DownlinkRead: QWord;
    DownlinkQueued: QWord;
    WakeValue: Integer;
    WakeWrites: Integer;
    Statuses: TStringList;
    Received: TStringList;
    Allocations: Integer;
    Frees: Integer;
    RandomSeed: LongWord;
    Controller: PMhiController;
    Firmware: array of Byte;
  end;
  PModelDevice = ^TModelDevice;

var
  Model: TModelDevice;

function Reg(Offset: LongWord): LongWord;
begin
  Result := Model.Registers[Offset div 4];
end;

procedure SetReg(Offset, Value: LongWord);
begin
  Model.Registers[Offset div 4] := Value;
end;

function Bus64(Low, High: LongWord): QWord;
begin
  Result := QWord(Low) or (QWord(High) shl 32);
end;

function ChannelContext(Channel: LongWord): PMhiContext;
begin
  Result := PMhiContext(PtrUInt(Bus64(Reg(MhiChannelContextBaseLower), Reg(MhiChannelContextBaseHigher)))) + Channel;
end;

function EventContext(Ring: LongWord): PMhiContext;
begin
  Result := PMhiContext(PtrUInt(Bus64(Reg(MhiEventContextBaseLower), Reg(MhiEventContextBaseHigher)))) + Ring;
end;

function CommandContext: PMhiContext;
begin
  Result := PMhiContext(PtrUInt(Bus64(Reg(MhiCommandContextBaseLower), Reg(MhiCommandContextBaseHigher))));
end;

{ The device writes an event at its read pointer and moves it on (the
  host gave it the ring's elements up to the write pointer). }
procedure SendEvent(Ring: LongWord; Pointer: QWord; Dword0, Dword1: LongWord);
var
  Context: PMhiContext;
  Element: PMhiRingElement;
begin
  Context := EventContext(Ring);
  Element := PMhiRingElement(PtrUInt(Context^.ReadPointer));
  Element^.Pointer := Pointer;
  Element^.Dword0 := Dword0;
  Element^.Dword1 := Dword1;
  Inc(Context^.ReadPointer, SizeOf(TMhiRingElement));
  if Context^.ReadPointer >= Context^.RingBase + Context^.RingLength then
    Context^.ReadPointer := Context^.RingBase;
end;

procedure SendStateChange(State: LongWord);
begin
  SendEvent(0, 0, State shl 24, MhiPacketStateChangeEvent shl 16);
end;

procedure SendEnvironment(Environment: LongWord);
begin
  SendEvent(0, 0, Environment shl 24, MhiPacketExecutionEnvironmentEvent shl 16);
end;

procedure ModelProcessCommands(Doorbell: QWord);
var
  Element: PMhiRingElement;
  Context: PMhiContext;
  Channel, Command: LongWord;
begin
  Context := CommandContext;
  if Model.CommandRead = 0 then
    Model.CommandRead := Context^.RingBase;
  while Model.CommandRead <> Doorbell do
  begin
    Element := PMhiRingElement(PtrUInt(Model.CommandRead));
    Channel := Element^.Dword1 shr 24;
    Command := (Element^.Dword1 shr 16) and $FF;
    Model.Commands.Add(Format('%d:%d', [Command, Channel]));
    if Command = MhiCommandStartChannel then
      ChannelContext(Channel)^.Word0 := (ChannelContext(Channel)^.Word0 and not $FF) or MhiChannelRunning;
    SendEvent(0, Model.CommandRead, MhiCompletionSuccess shl 24, MhiPacketCommandCompletionEvent shl 16);
    Inc(Model.CommandRead, SizeOf(TMhiRingElement));
    if Model.CommandRead >= Context^.RingBase + Context^.RingLength then
      Model.CommandRead := Context^.RingBase;
    Context^.ReadPointer := Model.CommandRead;
  end;
end;

procedure ModelUplink(Doorbell: QWord);
var
  Context: PMhiContext;
  Element: PMhiRingElement;
  Text: string;
  Length: LongWord;
begin
  Context := ChannelContext(20);
  if Model.UplinkRead = 0 then
    Model.UplinkRead := Context^.RingBase;
  while Model.UplinkRead <> Doorbell do
  begin
    Element := PMhiRingElement(PtrUInt(Model.UplinkRead));
    Length := Element^.Dword0 and $FFFF;
    SetString(Text, PChar(PtrUInt(Element^.Pointer)), Length);
    Model.Uplink.Add(Text + ' ' + IntToHex(Element^.Dword1, 1));
    SendEvent(1, Model.UplinkRead, (MhiCompletionEndOfTransfer shl 24) or Length,
      (20 shl 24) or (MhiPacketTransferEvent shl 16));
    Inc(Model.UplinkRead, SizeOf(TMhiRingElement));
    if Model.UplinkRead >= Context^.RingBase + Context^.RingLength then
      Model.UplinkRead := Context^.RingBase;
    Context^.ReadPointer := Model.UplinkRead;
  end;
end;

{ The device fills the next host buffer on the downlink channel. }
procedure ModelDownlink(const Text: string);
var
  Context: PMhiContext;
  Element: PMhiRingElement;
begin
  Context := ChannelContext(21);
  if Model.DownlinkRead = 0 then
    Model.DownlinkRead := Context^.RingBase;
  Element := PMhiRingElement(PtrUInt(Model.DownlinkRead));
  Move(Text[1], PByte(PtrUInt(Element^.Pointer))^, Length(Text));
  SendEvent(1, Model.DownlinkRead, (MhiCompletionEndOfTransfer shl 24) or LongWord(Length(Text)),
    (21 shl 24) or (MhiPacketTransferEvent shl 16));
  Inc(Model.DownlinkRead, SizeOf(TMhiRingElement));
  if Model.DownlinkRead >= Context^.RingBase + Context^.RingLength then
    Model.DownlinkRead := Context^.RingBase;
  Context^.ReadPointer := Model.DownlinkRead;
end;

procedure ModelWrite(Context: Pointer; Offset, Value: LongWord);
var
  Base: PByte;
  Vector: PBhiVectorEntry;
  Index, Size, Old: Integer;
begin
  Model.Writes.Add(IntToHex(Offset, 1) + '=' + IntToHex(Value, 1));
  if Offset = MhiControl then
  begin
    if (Value and MhiControlResetMask) <> 0 then
    begin
      { The reset done at once: READY, state RESET. }
      SetReg(MhiControl, 0);
      SetReg(MhiStatus, MhiStatusReadyMask);
      Exit;
    end;
    SetReg(MhiControl, Value);
    case (Value and MhiControlStateMask) shr 8 of
      MhiStateM0:
        begin
          SetReg(MhiStatus, (MhiStateM0 shl 8) or MhiStatusReadyMask);
          SendStateChange(MhiStateM0);
          if Reg(ModelBhi + BhiExecutionEnvironment) = MhiEnvironmentSecondaryBootLoader then
            SendEnvironment(MhiEnvironmentSecondaryBootLoader);
        end;
      MhiStateM2: SetReg(MhiStatus, (MhiStateM2 shl 8) or MhiStatusReadyMask);
    end;
    Exit;
  end;
  if Offset = ModelBhi + BhiImageTransferDoorbell then
  begin
    Base := PByte(PtrUInt(Bus64(Reg(ModelBhi + BhiImageAddressLow), Reg(ModelBhi + BhiImageAddressHigh))));
    SetLength(Model.BhiImage, Reg(ModelBhi + BhiImageSize));
    Move(Base^, Model.BhiImage[0], Length(Model.BhiImage));
    SetReg(ModelBhi + BhiStatusRegister, BhiStatusSuccess shl 30);
    SetReg(ModelBhi + BhiExecutionEnvironment, MhiEnvironmentSecondaryBootLoader);
    SetReg(MhiStatus, MhiStatusReadyMask);
    SetReg(Offset, Value);
    Exit;
  end;
  if Offset = ModelBhie + BhieTransmitVectorDoorbell then
  begin
    Vector := PBhiVectorEntry(PtrUInt(Bus64(Reg(ModelBhie + BhieTransmitVectorAddressLow),
      Reg(ModelBhie + BhieTransmitVectorAddressHigh))));
    Size := Reg(ModelBhie + BhieTransmitVectorSize) div SizeOf(TBhiVectorEntry);
    Model.BhieSegments := Size;
    SetLength(Model.BhieImage, 0);
    for Index := 0 to Size - 1 do
    begin
      Old := Length(Model.BhieImage);
      SetLength(Model.BhieImage, Old + Integer(Vector[Index].Size));
      if Vector[Index].Size > 0 then
        Move(PByte(PtrUInt(Vector[Index].BusAddress))^, Model.BhieImage[Old], Vector[Index].Size);
    end;
    SetReg(ModelBhie + BhieTransmitVectorStatus, (BhieStatusTransferComplete shl 30) or (Value and BhieSequenceMask));
    SetReg(ModelBhi + BhiExecutionEnvironment, MhiEnvironmentMissionMode);
    SendEnvironment(MhiEnvironmentMissionMode);
    SetReg(Offset, Value);
    Exit;
  end;
  SetReg(Offset, Value);
  if Offset = MhiCommandDoorbellLower then
    ModelProcessCommands(Bus64(Value, Reg(MhiCommandDoorbellHigher)))
  else if Offset = ModelChannelDoorbells + 8 * 20 then
    ModelUplink(Bus64(Value, Reg(Offset + 4)))
  else if Offset = ModelChannelDoorbells + 8 * 21 then
    Model.DownlinkQueued := Bus64(Value, Reg(Offset + 4))
  else if Offset = ModelChannelDoorbells + 8 * MhiDeviceWakeDoorbell then
  begin
    Model.WakeValue := Value;
    Inc(Model.WakeWrites);
  end;
end;

function ModelRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := Reg(Offset);
end;

function ModelAllocate(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
begin
  Result := AllocMem(Size);
  BusAddress := PtrUInt(Result);
  Inc(Model.Allocations);
end;

procedure ModelFree(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
begin
  Check(PtrUInt(Memory) = BusAddress, 'mhi: a DMA block is freed with its own bus address');
  FreeMem(Memory);
  Inc(Model.Frees);
end;

procedure ModelIdle(Context: Pointer; Milliseconds: LongWord);
begin
  Inc(Model.Clock, Milliseconds);
end;

function ModelClock(Context: Pointer): QWord;
begin
  Result := Model.Clock;
end;

{$push}{$R-}{$Q-}
function ModelRandom(Context: Pointer): LongWord;
begin
  Model.RandomSeed := Model.RandomSeed * 1103515245 + 12345;
  Result := Model.RandomSeed;
end;
{$pop}

procedure ModelStatus(Context: Pointer; Reason: LongWord);
begin
  Model.Statuses.Add(IntToStr(Reason));
end;

procedure ModelReceived(Context: Pointer; Channel: LongWord; Data: PByte; Length: LongWord; Status: Integer);
var
  Text: string;
begin
  SetString(Text, PChar(Data), Length);
  Model.Received.Add(Format('%d %s %d', [Channel, Text, Status]));
end;

procedure TestLayouts;
begin
  Check(SizeOf(TMhiContext) = QcomSize_mhi_event_ctxt, 'mhi: mhi_event_ctxt size');
  Check(SizeOf(TMhiContext) = QcomSize_mhi_chan_ctxt, 'mhi: mhi_chan_ctxt size');
  Check(SizeOf(TMhiContext) = QcomSize_mhi_cmd_ctxt, 'mhi: mhi_cmd_ctxt size');
  Check(MhiContextTypeWord = QcomAt_mhi_chan_ctxt_chtype, 'mhi: chtype offset');
  Check(MhiContextVectorOrEventRing = QcomAt_mhi_event_ctxt_msivec, 'mhi: msivec offset');
  Check(MhiContextRingBase = QcomAt_mhi_chan_ctxt_rbase, 'mhi: rbase offset');
  Check(MhiContextRingLength = QcomAt_mhi_chan_ctxt_rlen, 'mhi: rlen offset');
  Check(MhiContextReadPointer = QcomAt_mhi_event_ctxt_rp, 'mhi: rp offset');
  Check(MhiContextWritePointer = QcomAt_mhi_cmd_ctxt_wp, 'mhi: wp offset');
  Check(PtrUInt(@PMhiContext(nil)^.RingBase) = QcomAt_mhi_chan_ctxt_rbase, 'mhi: the record''s rbase');
  Check(PtrUInt(@PMhiContext(nil)^.WritePointer) = QcomAt_mhi_chan_ctxt_wp, 'mhi: the record''s wp');
  Check(SizeOf(TMhiRingElement) = QcomSize_mhi_ring_element, 'mhi: mhi_ring_element size');
  Check(PtrUInt(@PMhiRingElement(nil)^.Dword0) = QcomAt_mhi_ring_element_dword, 'mhi: dword offset');
  Check(SizeOf(TBhiVectorEntry) = QcomSize_bhi_vec_entry, 'mhi: bhi_vec_entry size');
  Check(PtrUInt(@PBhiVectorEntry(nil)^.Size) = QcomAt_bhi_vec_entry_size, 'mhi: bhi_vec_entry size offset');
  Check((MhiRegisterLength = QcomValue_MHIREGLEN) and (MhiVersion = QcomValue_MHIVER) and
    (MhiConfiguration = QcomValue_MHICFG) and (MhiChannelDoorbellOffset = QcomValue_CHDBOFF) and
    (MhiEventDoorbellOffset = QcomValue_ERDBOFF) and (MhiBhiOffset = QcomValue_BHIOFF) and
    (MhiBhieOffset = QcomValue_BHIEOFF) and (MhiDebugOffset = QcomValue_DEBUGOFF) and
    (MhiControl = QcomValue_MHICTRL) and (MhiStatus = QcomValue_MHISTATUS), 'mhi: the first MMIO registers');
  Check((MhiChannelContextBaseLower = QcomValue_CCABAP_LOWER) and (MhiChannelContextBaseHigher = QcomValue_CCABAP_HIGHER) and
    (MhiEventContextBaseLower = QcomValue_ECABAP_LOWER) and (MhiEventContextBaseHigher = QcomValue_ECABAP_HIGHER) and
    (MhiCommandContextBaseLower = QcomValue_CRCBAP_LOWER) and (MhiCommandContextBaseHigher = QcomValue_CRCBAP_HIGHER) and
    (MhiCommandDoorbellLower = QcomValue_CRDB_LOWER) and (MhiCommandDoorbellHigher = QcomValue_CRDB_HIGHER),
    'mhi: the context base and command doorbell registers');
  Check((MhiControlBaseLower = QcomValue_MHICTRLBASE_LOWER) and (MhiControlBaseHigher = QcomValue_MHICTRLBASE_HIGHER) and
    (MhiControlLimitLower = QcomValue_MHICTRLLIMIT_LOWER) and (MhiControlLimitHigher = QcomValue_MHICTRLLIMIT_HIGHER) and
    (MhiDataBaseLower = QcomValue_MHIDATABASE_LOWER) and (MhiDataBaseHigher = QcomValue_MHIDATABASE_HIGHER) and
    (MhiDataLimitLower = QcomValue_MHIDATALIMIT_LOWER) and (MhiDataLimitHigher = QcomValue_MHIDATALIMIT_HIGHER),
    'mhi: the IOVA window registers');
  Check((BhiVersionMinor = QcomValue_BHI_BHIVERSION_MINOR) and (BhiVersionMajor = QcomValue_BHI_BHIVERSION_MAJOR) and
    (BhiImageAddressLow = QcomValue_BHI_IMGADDR_LOW) and (BhiImageAddressHigh = QcomValue_BHI_IMGADDR_HIGH) and
    (BhiImageSize = QcomValue_BHI_IMGSIZE) and (BhiImageTransferDoorbell = QcomValue_BHI_IMGTXDB) and
    (BhiInterruptVector = QcomValue_BHI_INTVEC) and (BhiExecutionEnvironment = QcomValue_BHI_EXECENV) and
    (BhiStatusRegister = QcomValue_BHI_STATUS) and (BhiErrorCode = QcomValue_BHI_ERRCODE) and
    (BhiErrorDebug1 = QcomValue_BHI_ERRDBG1) and (BhiErrorDebug2 = QcomValue_BHI_ERRDBG2) and
    (BhiErrorDebug3 = QcomValue_BHI_ERRDBG3) and (BhiSerialNumber = QcomValue_BHI_SERIALNU) and
    (BhiSblAntiRollbackVersion = QcomValue_BHI_SBLANTIROLLVER) and (BhiSegmentCount = QcomValue_BHI_NUMSEG),
    'mhi: the BHI registers');
  Check((BhiTransferDoorbellSequenceMask = QcomValue_BHI_TXDB_SEQNUM_BMSK) and (BhiStatusMask = QcomValue_BHI_STATUS_MASK) and
    (BhiStatusError = QcomValue_BHI_STATUS_ERROR) and (BhiStatusSuccess = QcomValue_BHI_STATUS_SUCCESS) and
    (BhiStatusReset = QcomValue_BHI_STATUS_RESET), 'mhi: the BHI fields');
  Check((BhieMsmSocId = QcomValue_BHIE_MSMSOCID_OFFS) and (BhieTransmitVectorAddressLow = QcomValue_BHIE_TXVECADDR_LOW_OFFS) and
    (BhieTransmitVectorAddressHigh = QcomValue_BHIE_TXVECADDR_HIGH_OFFS) and (BhieTransmitVectorSize = QcomValue_BHIE_TXVECSIZE_OFFS) and
    (BhieTransmitVectorDoorbell = QcomValue_BHIE_TXVECDB_OFFS) and (BhieTransmitVectorStatus = QcomValue_BHIE_TXVECSTATUS_OFFS) and
    (BhieReceiveVectorAddressLow = QcomValue_BHIE_RXVECADDR_LOW_OFFS) and (BhieReceiveVectorAddressHigh = QcomValue_BHIE_RXVECADDR_HIGH_OFFS) and
    (BhieReceiveVectorSize = QcomValue_BHIE_RXVECSIZE_OFFS) and (BhieReceiveVectorDoorbell = QcomValue_BHIE_RXVECDB_OFFS) and
    (BhieReceiveVectorStatus = QcomValue_BHIE_RXVECSTATUS_OFFS), 'mhi: the BHIe registers');
  Check((BhieSequenceMask = QcomValue_BHIE_TXVECDB_SEQNUM_BMSK) and (BhieStatusMask = QcomValue_BHIE_TXVECSTATUS_STATUS_BMSK) and
    (BhieStatusShift = QcomValue_BHIE_TXVECSTATUS_STATUS_SHFT) and
    (BhieStatusTransferComplete = QcomValue_BHIE_TXVECSTATUS_STATUS_XFER_COMPL) and
    (BhieStatusError = QcomValue_BHIE_TXVECSTATUS_STATUS_ERROR), 'mhi: the BHIe fields');
  Check((MhiConfigurationHardwareEventRingsMask = QcomValue_MHICFG_NHWER_MASK) and
    (MhiConfigurationEventRingsMask = QcomValue_MHICFG_NER_MASK) and
    (MhiConfigurationHardwareChannelsMask = QcomValue_MHICFG_NHWCH_MASK) and
    (MhiConfigurationChannelsMask = QcomValue_MHICFG_NCH_MASK) and (MhiControlStateMask = QcomValue_MHICTRL_MHISTATE_MASK) and
    (MhiControlResetMask = QcomValue_MHICTRL_RESET_MASK) and (MhiStatusStateMask = QcomValue_MHISTATUS_MHISTATE_MASK) and
    (MhiStatusSystemErrorMask = QcomValue_MHISTATUS_SYSERR_MASK) and (MhiStatusReadyMask = QcomValue_MHISTATUS_READY_MASK),
    'mhi: the MMIO fields');
  Check((EventContextModerationCountMask = QcomValue_EV_CTX_INTMODC_MASK) and
    (EventContextModerationTimeMask = QcomValue_EV_CTX_INTMODT_MASK) and (ChannelContextStateMask = QcomValue_CHAN_CTX_CHSTATE_MASK) and
    (ChannelContextBurstModeMask = QcomValue_CHAN_CTX_BRSTMODE_MASK) and
    (ChannelContextPollConfigurationMask = QcomValue_CHAN_CTX_POLLCFG_MASK), 'mhi: the context fields');
  Check((MhiPacketInvalid = QcomValue_MHI_PKT_TYPE_INVALID) and (MhiPacketNoOperationCommand = QcomValue_MHI_PKT_TYPE_NOOP_CMD) and
    (MhiPacketTransfer = QcomValue_MHI_PKT_TYPE_TRANSFER) and (MhiPacketCoalescing = QcomValue_MHI_PKT_TYPE_COALESCING) and
    (MhiPacketResetChannelCommand = QcomValue_MHI_PKT_TYPE_RESET_CHAN_CMD) and
    (MhiPacketStopChannelCommand = QcomValue_MHI_PKT_TYPE_STOP_CHAN_CMD) and
    (MhiPacketStartChannelCommand = QcomValue_MHI_PKT_TYPE_START_CHAN_CMD) and
    (MhiPacketStateChangeEvent = QcomValue_MHI_PKT_TYPE_STATE_CHANGE_EVENT) and
    (MhiPacketCommandCompletionEvent = QcomValue_MHI_PKT_TYPE_CMD_COMPLETION_EVENT) and
    (MhiPacketTransferEvent = QcomValue_MHI_PKT_TYPE_TX_EVENT) and (MhiPacketCoalescedTransferEvent = QcomValue_MHI_PKT_TYPE_RSC_TX_EVENT) and
    (MhiPacketExecutionEnvironmentEvent = QcomValue_MHI_PKT_TYPE_EE_EVENT) and (MhiPacketTimeSyncEvent = QcomValue_MHI_PKT_TYPE_TSYNC_EVENT) and
    (MhiPacketBandwidthRequestEvent = QcomValue_MHI_PKT_TYPE_BW_REQ_EVENT) and (MhiPacketTransfer = QcomValue_MHI_TRE_TYPE_TRANSFER),
    'mhi: enum mhi_pkt_type');
  Check((MhiCompletionInvalid = QcomValue_MHI_EV_CC_INVALID) and (MhiCompletionSuccess = QcomValue_MHI_EV_CC_SUCCESS) and
    (MhiCompletionEndOfTransfer = QcomValue_MHI_EV_CC_EOT) and (MhiCompletionOverflow = QcomValue_MHI_EV_CC_OVERFLOW) and
    (MhiCompletionEndOfBlock = QcomValue_MHI_EV_CC_EOB) and (MhiCompletionOutOfBlock = QcomValue_MHI_EV_CC_OOB) and
    (MhiCompletionDoorbellMode = QcomValue_MHI_EV_CC_DB_MODE) and (MhiCompletionUndefinedError = QcomValue_MHI_EV_CC_UNDEFINED_ERR) and
    (MhiCompletionBadElement = QcomValue_MHI_EV_CC_BAD_TRE), 'mhi: enum mhi_ev_ccs');
  Check((MhiChannelDisabled = QcomValue_MHI_CH_STATE_DISABLED) and (MhiChannelEnabled = QcomValue_MHI_CH_STATE_ENABLED) and
    (MhiChannelRunning = QcomValue_MHI_CH_STATE_RUNNING) and (MhiChannelSuspended = QcomValue_MHI_CH_STATE_SUSPENDED) and
    (MhiChannelStopped = QcomValue_MHI_CH_STATE_STOP) and (MhiChannelError = QcomValue_MHI_CH_STATE_ERROR) and
    (MhiCommandNoOperation = QcomValue_MHI_CMD_NOP) and (MhiCommandResetChannel = QcomValue_MHI_CMD_RESET_CHAN) and
    (MhiCommandStopChannel = QcomValue_MHI_CMD_STOP_CHAN) and (MhiCommandStartChannel = QcomValue_MHI_CMD_START_CHAN),
    'mhi: enum mhi_ch_state and mhi_cmd_type');
  Check((MhiStateReset = QcomValue_MHI_STATE_RESET) and (MhiStateReady = QcomValue_MHI_STATE_READY) and
    (MhiStateM0 = QcomValue_MHI_STATE_M0) and (MhiStateM1 = QcomValue_MHI_STATE_M1) and (MhiStateM2 = QcomValue_MHI_STATE_M2) and
    (MhiStateM3 = QcomValue_MHI_STATE_M3) and (MhiStateM3Fast = QcomValue_MHI_STATE_M3_FAST) and
    (MhiStateBhi = QcomValue_MHI_STATE_BHI) and (MhiStateSystemError = QcomValue_MHI_STATE_SYS_ERR), 'mhi: enum mhi_state');
  Check((MhiEnvironmentPrimaryBootLoader = QcomValue_MHI_EE_PBL) and (MhiEnvironmentSecondaryBootLoader = QcomValue_MHI_EE_SBL) and
    (MhiEnvironmentMissionMode = QcomValue_MHI_EE_AMSS) and (MhiEnvironmentRamDump = QcomValue_MHI_EE_RDDM) and
    (MhiEnvironmentWlanFirmware = QcomValue_MHI_EE_WFW) and (MhiEnvironmentPassThrough = QcomValue_MHI_EE_PTHRU) and
    (MhiEnvironmentEmergencyDownload = QcomValue_MHI_EE_EDL) and (MhiEnvironmentFlashProgrammer = QcomValue_MHI_EE_FP) and
    (MhiEnvironmentDisableTransition = QcomValue_MHI_EE_DISABLE_TRANSITION) and
    (MhiEnvironmentNotSupported = QcomValue_MHI_EE_NOT_SUPPORTED) and (MhiEnvironmentMaximum = QcomValue_MHI_EE_MAX),
    'mhi: enum mhi_ee_type');
  Check((MhiCallbackIdle = QcomValue_MHI_CB_IDLE) and (MhiCallbackPendingData = QcomValue_MHI_CB_PENDING_DATA) and
    (MhiCallbackLowPowerEnter = QcomValue_MHI_CB_LPM_ENTER) and (MhiCallbackLowPowerExit = QcomValue_MHI_CB_LPM_EXIT) and
    (MhiCallbackRamDump = QcomValue_MHI_CB_EE_RDDM) and (MhiCallbackMissionMode = QcomValue_MHI_CB_EE_MISSION_MODE) and
    (MhiCallbackSystemError = QcomValue_MHI_CB_SYS_ERROR) and (MhiCallbackFatalError = QcomValue_MHI_CB_FATAL_ERROR) and
    (MhiCallbackBandwidthRequest = QcomValue_MHI_CB_BW_REQ), 'mhi: enum mhi_callback');
  Check((MhiChannelOutbound = QcomValue_MHI_CH_TYPE_OUTBOUND) and (MhiChannelInbound = QcomValue_MHI_CH_TYPE_INBOUND) and
    (MhiChannelInboundCoalesced = QcomValue_MHI_CH_TYPE_INBOUND_COALESCED) and (MhiChannelOutbound = QcomValue_DMA_TO_DEVICE) and
    (MhiChannelInbound = QcomValue_DMA_FROM_DEVICE) and (MhiEventRingData = QcomValue_MHI_ER_DATA) and
    (MhiEventRingControl = QcomValue_MHI_ER_CTRL) and (MhiDoorbellBurstDisable = QcomValue_MHI_DB_BRST_DISABLE) and
    (MhiDoorbellBurstEnable = QcomValue_MHI_DB_BRST_ENABLE) and (MhiEventRingTypeValid = QcomValue_MHI_ER_TYPE_VALID),
    'mhi: channel, event ring and doorbell types');
  Check((MhiPmDisable = QcomValue_MHI_PM_DISABLE) and (MhiPmPowerOnReset = QcomValue_MHI_PM_POR) and
    (MhiPmM0 = QcomValue_MHI_PM_M0) and (MhiPmM2 = QcomValue_MHI_PM_M2) and (MhiPmM3Enter = QcomValue_MHI_PM_M3_ENTER) and
    (MhiPmM3 = QcomValue_MHI_PM_M3) and (MhiPmM3Exit = QcomValue_MHI_PM_M3_EXIT) and
    (MhiPmFirmwareDownloadError = QcomValue_MHI_PM_FW_DL_ERR) and (MhiPmSystemErrorDetect = QcomValue_MHI_PM_SYS_ERR_DETECT) and
    (MhiPmSystemErrorProcess = QcomValue_MHI_PM_SYS_ERR_PROCESS) and (MhiPmSystemErrorFail = QcomValue_MHI_PM_SYS_ERR_FAIL) and
    (MhiPmShutdownProcess = QcomValue_MHI_PM_SHUTDOWN_PROCESS) and (MhiPmLinkDownFatal = QcomValue_MHI_PM_LD_ERR_FATAL_DETECT),
    'mhi: the power management states');
  Check((MhiTransitionPrimaryBootLoader = QcomValue_DEV_ST_TRANSITION_PBL) and (MhiTransitionReady = QcomValue_DEV_ST_TRANSITION_READY) and
    (MhiTransitionSecondaryBootLoader = QcomValue_DEV_ST_TRANSITION_SBL) and
    (MhiTransitionMissionMode = QcomValue_DEV_ST_TRANSITION_MISSION_MODE) and
    (MhiTransitionFlashProgrammer = QcomValue_DEV_ST_TRANSITION_FP) and (MhiTransitionSystemError = QcomValue_DEV_ST_TRANSITION_SYS_ERR) and
    (MhiTransitionDisable = QcomValue_DEV_ST_TRANSITION_DISABLE) and
    (MhiTransitionDisableDestroyDevice = QcomValue_DEV_ST_TRANSITION_DISABLE_DESTROY_DEVICE), 'mhi: enum dev_st_transition');
  Check((MhiSocResetRequestOffset = QcomValue_MHI_SOC_RESET_REQ_OFFSET) and (MhiSocResetRequest = QcomValue_MHI_SOC_RESET_REQ) and
    (MhiCommandRings = QcomValue_NR_OF_CMD_RINGS) and (MhiCommandElementsPerRing = QcomValue_CMD_EL_PER_RING) and
    (MhiPrimaryCommandRing = QcomValue_PRIMARY_CMD_RING) and (MhiDeviceWakeDoorbell = QcomValue_MHI_DEV_WAKE_DB) and
    (MhiMaximumTransferUnit = QcomValue_MHI_MAX_MTU), 'mhi: internal.h''s constants');
  Check(MhiCommandDword1(20, MhiCommandStartChannel) = QcomValue_MHI_TRE_CMD_START_DWORD1_20, 'mhi: MHI_TRE_CMD_START_DWORD1');
  Check(MhiCommandDword1(21, MhiCommandResetChannel) = QcomValue_MHI_TRE_CMD_RESET_DWORD1_21, 'mhi: MHI_TRE_CMD_RESET_DWORD1');
  Check(MhiCommandDword1(127, MhiCommandStopChannel) = QcomValue_MHI_TRE_CMD_STOP_DWORD1_127, 'mhi: MHI_TRE_CMD_STOP_DWORD1');
  Check(MhiTransferDword0(8192) = QcomValue_MHI_TRE_DATA_DWORD0_8192, 'mhi: MHI_TRE_DATA_DWORD0');
  Check(MhiTransferDword1(False, True, False, False) = QcomValue_MHI_TRE_DATA_DWORD1_EOT, 'mhi: MHI_TRE_DATA_DWORD1 (EOT)');
  Check(MhiTransferDword1(True, True, True, True) = QcomValue_MHI_TRE_DATA_DWORD1_ALL, 'mhi: MHI_TRE_DATA_DWORD1 (all)');
end;

procedure TestPmTable;
begin
  Check(MhiTrySetPmState(MhiPmDisable, MhiPmPowerOnReset) = MhiPmPowerOnReset, 'mhi: DISABLE to POR');
  Check(MhiTrySetPmState(MhiPmDisable, MhiPmM0) = MhiPmDisable, 'mhi: DISABLE to M0 refused');
  Check(MhiTrySetPmState(MhiPmM0, MhiPmM2) = MhiPmM2, 'mhi: M0 to M2');
  Check(MhiTrySetPmState(MhiPmM2, MhiPmM3Enter) = MhiPmM2, 'mhi: M2 to M3 enter refused');
  Check(MhiTrySetPmState(MhiPmShutdownProcess, MhiPmDisable) = MhiPmDisable, 'mhi: shutdown to DISABLE');
  Check(MhiTrySetPmState(MhiPmLinkDownFatal, MhiPmPowerOnReset) = MhiPmLinkDownFatal, 'mhi: fatal stays fatal');
  Check(MhiPmInErrorState(MhiPmFirmwareDownloadError) and not MhiPmInErrorState(MhiPmM3Exit), 'mhi: MHI_PM_IN_ERROR_STATE');
  Check(MhiPmFatalError(MhiPmFirmwareDownloadError) and MhiPmFatalError(MhiPmSystemErrorFail) and
    not MhiPmFatalError(MhiPmSystemErrorDetect), 'mhi: MHI_PM_FATAL_ERROR');
end;

{ ath11k_mhi_config_qca6390 (ath11k/mhi.c). }
procedure Qca6390Configuration(out Configuration: TMhiControllerConfiguration);
begin
  FillChar(Configuration, SizeOf(Configuration), 0);
  Configuration.MaximumChannels := 128;
  Configuration.TimeoutMs := 2000;
  Configuration.BufferLength := 8192;
  Configuration.ChannelCount := 2;
  with Configuration.Channels[0] do
  begin
    Number := 20; Elements := 64; EventRing := 1; Direction := 1; ExecutionMask := 4; Doorbell := 2;
  end;
  with Configuration.Channels[1] do
  begin
    Number := 21; Elements := 64; EventRing := 1; Direction := 2; ExecutionMask := 4; Doorbell := 2;
  end;
  Configuration.EventCount := 2;
  with Configuration.Events[0] do
  begin
    Elements := 32; ModerationMs := 0; Vector := 1; Mode := 2; DataType := MhiEventRingControl;
  end;
  with Configuration.Events[1] do
  begin
    Elements := 256; ModerationMs := 1; Vector := 2; Mode := 2; DataType := MhiEventRingData;
  end;
end;

procedure ResetModel;
begin
  FillChar(Model.Registers, SizeOf(Model.Registers), 0);
  SetReg(MhiBhiOffset, ModelBhi);
  SetReg(MhiBhieOffset, ModelBhie);
  SetReg(MhiChannelDoorbellOffset, ModelChannelDoorbells);
  SetReg(MhiEventDoorbellOffset, ModelEventDoorbells);
  SetReg(ModelBhi + BhiExecutionEnvironment, MhiEnvironmentPrimaryBootLoader);
  SetReg(ModelBhi + BhiSerialNumber, $1234ABCD);
  Model.Writes.Clear;
  Model.Commands.Clear;
  Model.Uplink.Clear;
  Model.Statuses.Clear;
  Model.Received.Clear;
  Model.CommandRead := 0;
  Model.UplinkRead := 0;
  Model.DownlinkRead := 0;
end;

function Platform: TMhiPlatform;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.ReadRegister := @ModelRead;
  Result.WriteRegister := @ModelWrite;
  Result.AllocateDma := @ModelAllocate;
  Result.FreeDma := @ModelFree;
  Result.Idle := @ModelIdle;
  Result.Milliseconds := @ModelClock;
  Result.Random := @ModelRandom;
  Result.Status := @ModelStatus;
  Result.Received := @ModelReceived;
end;

procedure TestPowerUp(SecondElf: Boolean);
var
  Configuration: TMhiControllerConfiguration;
  Controller: TMhiController;
  Index, Expected: Integer;
  Same: Boolean;
  Context: PMhiContext;
  Tag: string;
begin
  if SecondElf then
    Tag := 'mhi (SBL and WLAN ELF images): '
  else
    Tag := 'mhi: ';
  ResetModel;
  Model.Allocations := 0;
  Model.Frees := 0;
  SetLength(Model.Firmware, 1300000);
  for Index := 0 to High(Model.Firmware) do
    Model.Firmware[Index] := Byte(Index * 7 + Index shr 9);
  if SecondElf then
  begin
    Model.Firmware[$80000] := $7F;
    Model.Firmware[$80001] := Ord('E');
    Model.Firmware[$80002] := Ord('L');
    Model.Firmware[$80003] := Ord('F');
  end;
  Qca6390Configuration(Configuration);
  Check(MhiRegisterController(Controller, Configuration, Platform) = 0, Tag + 'the controller registers');
  Controller.RegisterLength := ModelRegisterSpace;
  Controller.FirmwareData := @Model.Firmware[0];
  Controller.FirmwareSize := Length(Model.Firmware);
  { ath11k_mhi_register and ath11k_mhi_start. }
  Controller.SblSize := $80000;
  Controller.SegmentLength := $80000;
  Controller.FbcDownload := True;
  Controller.IovaStart := 0;
  Controller.IovaStop := $FFFFFFFF;
  Controller.TimeoutMs := 20000;
  Check(MhiPrepareForPowerUp(Controller) = 0, Tag + 'prepare for power up');
  Check((Controller.Bhi = ModelBhi) and (Controller.Bhie = ModelBhie), Tag + 'BHI and BHIe offsets read');
  Context := @Controller.ChannelContexts[20];
  Check((Context^.Word0 = (MhiDoorbellBurstDisable shl 8)) and (Context^.Word1 = 1) and (Context^.Word2 = 1),
    Tag + 'channel 20''s context: chcfg brstmode 2, chtype 1, erindex 1');
  Context := @Controller.ChannelContexts[21];
  Check((Context^.Word1 = 2) and (Context^.Word2 = 1), Tag + 'channel 21''s context: chtype 2');
  Context := @Controller.EventContexts[1];
  Check((Context^.Word0 = 1 shl 16) and (Context^.Word1 = 1) and (Context^.Word2 = 2) and (Context^.RingLength = 256 * 16) and
    (Context^.ReadPointer = Context^.RingBase) and ((Context^.RingBase and (256 * 16 - 1)) = 0),
    Tag + 'event ring 1: intmodt 1, valid, vector 2, 4096 bytes aligned to its length');
  Check(MhiSyncPowerUp(Controller) = 0, Tag + 'sync power up reaches mission mode');
  Check(Model.Writes.IndexOf(IntToHex(ModelBhi + BhiInterruptVector, 1) + '=0') = 0, Tag + 'BHI_INTVEC written 0 first');
  Check(Length(Model.BhiImage) = $80000, Tag + 'the SBL by BHI: sbl_size bytes');
  Same := CompareMem(@Model.BhiImage[0], @Model.Firmware[0], $80000);
  Check(Same, Tag + 'the BHI image is the file''s start');
  if SecondElf then
    Expected := Length(Model.Firmware) - $80000
  else
    Expected := Length(Model.Firmware);
  Check(Length(Model.BhieImage) = Expected, Tag + 'the BHIe image''s length');
  if SecondElf then
    Same := CompareMem(@Model.BhieImage[0], @Model.Firmware[$80000], Expected)
  else
    Same := CompareMem(@Model.BhieImage[0], @Model.Firmware[0], Expected);
  Check(Same, Tag + 'the BHIe image''s bytes');
  Check(Model.BhieSegments = MhiImageSegments(Expected, $80000) - 1, Tag + 'the vector table''s entries');
  Check(Controller.SerialNumber = $1234ABCD, Tag + 'BHI_SERIALNU kept');
  Check((Reg(MhiChannelContextBaseLower) = LongWord(Controller.ChannelContextsBus)) and
    (Reg(MhiEventContextBaseLower) = LongWord(Controller.EventContextsBus)) and
    (Reg(MhiCommandContextBaseLower) = LongWord(Controller.CommandContextsBus)) and
    (Reg(MhiControlLimitLower) = $FFFFFFFF) and (Reg(MhiDataLimitLower) = $FFFFFFFF), Tag + 'mhi_init_mmio''s registers');
  Check((Reg(MhiConfiguration) shr 16) and $FF = 2, Tag + 'MHICFG NER 2');
  Check(Model.Writes.IndexOf(IntToHex(ModelEventDoorbells + 8, 1) + '=' +
    IntToHex(LongWord(Controller.Events[1].Ring.BusBase + 255 * 16), 1)) >= 0, Tag + 'event ring 1''s doorbell: the last element');
  Check(Controller.PmState = MhiPmM0, Tag + 'PM state M0');
  Check(Controller.Environment = MhiEnvironmentMissionMode, Tag + 'execution environment AMSS');
  Check((Model.WakeWrites >= 2) and (Model.WakeValue = 0), Tag + 'device wake asserted then released');
  Check(Model.Statuses.IndexOf(IntToStr(MhiCallbackMissionMode)) >= 0, Tag + 'MHI_CB_EE_MISSION_MODE');

  Check(MhiPrepareForTransfer(Controller, 20, 21) = 0, Tag + 'the IPCR channels start');
  Check((Model.Commands.Count = 2) and (Model.Commands[0] = '18:20') and (Model.Commands[1] = '18:21'),
    Tag + 'START_CHAN 20 then 21');
  Check(MhiFreeElements(Controller.Channels[1].Ring) = 0, Tag + '63 receive buffers queued');
  Check(Model.DownlinkQueued = Controller.Channels[1].Ring.BusBase + 63 * 16, Tag + 'the downlink doorbell');
  Check(MhiQueueTransfer(Controller, 20, PChar('hello'), 5) = 0, Tag + 'a transfer queued');
  Check((Model.Uplink.Count = 1) and (Model.Uplink[0] = 'hello 20200'), Tag + 'the device has it, EOT set');
  MhiService(Controller);
  Check(Controller.PendingPackets = 0, Tag + 'its completion');
  ModelDownlink('world');
  MhiService(Controller);
  Check((Model.Received.Count = 1) and (Model.Received[0] = '21 world 0'), Tag + 'a received transfer');
  Check(MhiFreeElements(Controller.Channels[1].Ring) = 0, Tag + 'its buffer queued again');
  { The device fills every buffer it was given; the host reads them all
    in one pass and gives each back. }
  for Index := 1 to 63 do
    ModelDownlink('x' + IntToStr(Index));
  Check(Model.Received.Count = 1, Tag + 'nothing read before servicing');
  MhiService(Controller);
  Check((Model.Received.Count = 64) and (Model.Received[63] = '21 x63 0'), Tag + 'a ring''s worth read in one pass');
  Check(MhiFreeElements(Controller.Channels[1].Ring) = 0, Tag + 'and every buffer queued again');
  for Index := 1 to 10 do
    ModelDownlink('y' + IntToStr(Index));
  MhiService(Controller);
  Check((Model.Received.Count = 74) and (Model.Received[73] = '21 y10 0'), Tag + 'the ring goes round');

  SendStateChange(MhiStateM1);
  MhiService(Controller);
  Check((Controller.PmState = MhiPmM2) and ((Reg(MhiControl) shr 8) and $FF = MhiStateM2), Tag + 'M1: the host sets M2');
  Check(Model.Statuses.IndexOf(IntToStr(MhiCallbackIdle)) >= 0, Tag + 'MHI_CB_IDLE');
  Check(MhiQueueTransfer(Controller, 20, PChar('again'), 5) = 0, Tag + 'sending in M2 rings the doorbell');
  SendStateChange(MhiStateM0);
  MhiService(Controller);
  Check(Controller.PmState = MhiPmM0, Tag + 'back to M0');

  Model.Commands.Clear;
  MhiPowerDown(Controller, True);
  Check(Controller.PmState = MhiPmDisable, Tag + 'power down: DISABLE');
  Check(Model.Commands.Count = 0, Tag + 'no channel reset commands with the EE gone (as Linux)');
  { The reset bit set over the state the host last wrote (M2 here). }
  Check(Model.Writes.IndexOf(IntToHex(MhiControl, 1) + '=' + IntToHex(MhiControlResetMask or (MhiStateM2 shl 8), 1)) >= 0,
    Tag + 'MHICTRL reset');
  Check(Controller.ChannelContexts[20].RingBase = 0, Tag + 'channel 20''s context cleared');
  MhiUnprepareAfterPowerDown(Controller);
  Check(Model.Allocations = Model.Frees, Tag + 'every DMA block freed (' + IntToStr(Model.Allocations) + ')');
end;

procedure TestRamDump;
var
  Configuration: TMhiControllerConfiguration;
  Controller: TMhiController;
begin
  ResetModel;
  Qca6390Configuration(Configuration);
  MhiRegisterController(Controller, Configuration, Platform);
  Controller.RegisterLength := ModelRegisterSpace;
  Controller.FirmwareData := @Model.Firmware[0];
  Controller.FirmwareSize := Length(Model.Firmware);
  Controller.SblSize := $80000;
  Controller.SegmentLength := $80000;
  Controller.FbcDownload := True;
  Controller.RddmSize := $420000;
  Controller.IovaStop := $FFFFFFFF;
  Check(MhiPrepareForPowerUp(Controller) = 0, 'mhi rddm: prepare with an RDDM table');
  Check(Controller.RddmImage.Entries = 10, 'mhi rddm: 0x420000 bytes in 9 segments and the table');
  Check(Reg(ModelBhie + BhieReceiveVectorSize) = 9 * 16, 'mhi rddm: BHIE_RXVECSIZE');
  Check(MhiSyncPowerUp(Controller) = 0, 'mhi rddm: power up');
  { The firmware crashes: SYS_ERR, RDDM. }
  SetReg(MhiStatus, MhiStateSystemError shl 8);
  SetReg(ModelBhi + BhiExecutionEnvironment, MhiEnvironmentRamDump);
  MhiService(Controller);
  Check(Model.Statuses.IndexOf(IntToStr(MhiCallbackRamDump)) >= 0, 'mhi rddm: MHI_CB_EE_RDDM');
  Check(Controller.PmState = MhiPmSystemErrorDetect, 'mhi rddm: SYS_ERR_DETECT');
  Check(Controller.TransitionCount = 0, 'mhi rddm: no SYS_ERR transition with an RDDM table');
  SetReg(ModelBhie + BhieReceiveVectorStatus, BhieStatusTransferComplete shl 30);
  Check(MhiDownloadRamDump(Controller) = 0, 'mhi rddm: the dump is complete');
  MhiPowerDown(Controller, False);
  MhiUnprepareAfterPowerDown(Controller);
  Check(Controller.PmState = MhiPmDisable, 'mhi rddm: power down from the crash');
end;

procedure TestMhi;
begin
  Model.Writes := TStringList.Create;
  Model.Commands := TStringList.Create;
  Model.Uplink := TStringList.Create;
  Model.Statuses := TStringList.Create;
  Model.Received := TStringList.Create;
  TestLayouts;
  TestPmTable;
  TestPowerUp(False);
  TestPowerUp(True);
  TestRamDump;
  Model.Writes.Free;
  Model.Commands.Free;
  Model.Uplink.Free;
  Model.Statuses.Free;
  Model.Received.Free;
end;

end.
