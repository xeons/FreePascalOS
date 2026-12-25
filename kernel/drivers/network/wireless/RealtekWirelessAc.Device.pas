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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  One Realtek 802.11ac adapter (rtw88) as the driver's units share it:
  the PCI function and its registers, what the efuse and the chip said,
  the DMA rings, the firmware's state, the PHY's state; the register
  accessors (rtw_read32, rtw_write32_mask, rtw_read_rf, rtw_write_rf
  through SIPI, check_hw_ready) and the log lines.
}
unit RealtekWirelessAc.Device;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Pci,
  Io.Dma,
  Io.PciMessageInterrupts,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.DeviceState,
  RealtekWirelessAc.EfuseMap,
  RealtekWirelessAc.PowerLimits,
  RealtekWirelessAc.RateSelection;

const
  { RTK_MAX_TX_QUEUE_NUM: BK, BE, VI, VO, BCN, MGMT, HI0, H2C. }
  TransmitQueueCount = 8;
  { The bytes of one transmit slot: the 48-byte packet descriptor and
    the frame (an A-MSDU is not sent, so an MPDU of up to 2346 bytes
    plus the security header and MIC), or a 4 KiB firmware chunk on the
    beacon queue. }
  TransmitSlotBytes = 2560;
  BeaconSlotBytes = ChipTransmitPacketDescriptorBytes + MaximumFirmwareChunk;
  ReceiveRingEntries = RtkMaxRxDescNum;

  { How far StartAdapter goes (rtw88.stage=N). }
  StagePowerOn = 1;
  StagePcie = 2;
  StageFirmware = 3;
  StageMac = 4;
  StagePhy = 5;
  StageCalibration = 6;
  StageRegistered = 7;

  { The RF path count of the RTL8821C (rf_path_num / rf_phy_num). }
  RfPathA = 0;

type
  PAcDevice = ^TAcDevice;

  TAcTransmitRing = record
    Entries: Word;
    Descriptors: TDmaBuffer;
    Slots: TDmaBuffer;
    SlotBytes: LongWord;
    WritePointer: Word;
    ReadPointer: Word;
    Stopped: Boolean;
    NumberRegister, AddressRegister, IndexRegister: LongWord;
  end;
  PAcTransmitRing = ^TAcTransmitRing;

  TAcReceiveRing = record
    Descriptors: TDmaBuffer;
    Buffers: array[0..ReceiveRingEntries - 1] of TDmaBuffer;
    ReadPointer: Word;
    WritePointer: Word;
  end;

  { Called for each C2H packet (rtw_fw_c2h_cmd_handle): the id, the
    sequence and the payload after them. }
  TAcC2hHandler = procedure(Device: PAcDevice; Id: Byte; Payload: PByte; Length: Integer);
  { Called for each received frame (the 802.11 header first, the FCS at
    the end), with its receive descriptor's fields. }
  TAcFrameHandler = procedure(Device: PAcDevice; Status: Pointer; Frame: PByte; Length: Integer);
  { Called when a ring stopped as full has room again. }
  TAcTransmitReadyHandler = procedure(Device: PAcDevice);

  TAcDevice = record
    Pci: PPciDevice;
    Registers: PByte;
    Stage: Integer;
    PoweredOn: Boolean;

    { rtw_chip_parameter_setup: SYS_CFG1's chip version and RF type. }
    CutVersion: Byte;
    RfType: Byte;
    RfPathCount: Byte;
    { hal->rcr: the receive configuration written after power on. }
    ReceiveConfiguration: LongWord;
    { rtw_dump_hw_feature. }
    HardwareCapabilityBandwidth: Byte;
    HardwareCapabilityStreams: Byte;
    HardwareCapabilityAntennas: Byte;
    HardwareCapabilityProtocol: Byte;
    HardwareCapabilityInterface: Byte;
    Efuse: TAcEfuse;
    Address: array[0..5] of Byte;

    { DMA. }
    Dma: TDmaAttributes;
    Rings: array[0..TransmitQueueCount - 1] of TAcTransmitRing;
    Receive: TAcReceiveRing;
    ReceiveTag: Word;
    RingLock: TSpinLock;
    ServiceLock: TSpinLock;
    RingsAllocated: Boolean;

    { Interrupts (rtw_pci's irq_mask[0], [1], [3]). }
    InterruptKind: TPciInterruptKind;
    InterruptMask0, InterruptMask1, InterruptMask3: LongWord;
    Running: Boolean;
    ServiceCall: TDeferredCall;
    PollCall: TDeferredCall;
    PollTimer: TTimer;
    InterruptCount: LongWord;
    ReceivedFrames: LongWord;
    C2hPackets: LongWord;
    ReceiveErrors: LongWord;
    { The PCIe link: LNKCTL as read, the ASPM usage count, whether ASPM
      L1 is kept off around the receive poll (an Intel bridge above). }
    LinkControl: Word;
    LinkUsage: Int64;
    ReceiveNoAspm: Boolean;
    AspmDisabled: Boolean;

    { The firmware. }
    FirmwareReady: Boolean;
    FirmwareVersion: Word;
    FirmwareSubVersion, FirmwareSubIndex: Byte;
    FirmwareFeatures: LongWord;
    FirmwareData: PByte;
    FirmwareSize: LongWord;
    FirmwareH2cVersion: Word;
    H2cLastBox: Byte;
    H2cSequence: Word;
    C2hHandler: TAcC2hHandler;
    FrameHandler: TAcFrameHandler;
    TransmitReadyHandler: TAcTransmitReadyHandler;
    { After each pass over the receive ring (under ServiceLock), and to
      wake the worker (from the deferred call). }
    ReceiveDoneHandler: TAcTransmitReadyHandler;
    WakeWorkerHandler: TAcTransmitReadyHandler;

    { rtw_set_trx_fifo_info (in pages of 128 bytes). }
    TransmitFifoPages: Word;
    ReservedBoundary: Word;
    ReservedDriverAddress: Word;
    ReservedH2cInfoAddress: Word;
    ReservedH2cQueueAddress: Word;
    ReservedCpuInstructionAddress: Word;
    ReservedFirmwareBufferAddress: Word;
    ReservedStationInfoAddress: Word;
    AvailablePages: Word;

    { The PHY: the channel tuned to (rtw_hal current_*), what DIG and
      the receive path track. }
    Band: Byte;
    Channel: Byte;
    Bandwidth: Byte;
    PrimaryChannelIndex: Byte;
    CenterChannel: Byte;
    Frequency: Word;
    { hal->ch_param: the CCK filter words the tables left. }
    ChannelParameters: array[0..2] of LongWord;
    { rtw_dm_info's DIG state. }
    GainHistory: array[0..3] of Byte;
    FalseAlarmHistory: array[0..3] of Word;
    GainBitmap: Byte;
    Damping: Boolean;
    DampingCount: Byte;
    DampingRssi: Byte;
    PreviousMinimumRssi: Byte;
    CckPdDefault: Byte;
    { The power tracking (rtw8821c_pwrtrack_init, rtw8821c_pwr_track):
      ewma_thermal's internal value, thermal_avg[A], thermal_meter_k,
      delta_power_index(_last)[A], pwr_trk_triggered, pwr_trk_init_trigger. }
    DefaultOfdmIndex: Byte;
    ThermalAverageState: LongWord;
    ThermalAverage: Byte;
    ThermalMeterCalibrated: Byte;
    DeltaPowerIndex, DeltaPowerIndexLast: ShortInt;
    PowerTrackTriggered, PowerTrackInitTrigger: Boolean;
    { dm_info->tx_rate and the station's ra_report (the firmware's RA
      report C2H). }
    TransmitRate: Byte;
    ReportedRate: Byte;
    ReportedShortGi: Boolean;
    ReportedBandwidth: Byte;
    RateReported: Boolean;
    { dm_info->rrsr_val_init (0 until a station is set up). }
    RrsrInitial: Word;
    Rssi: Byte;
    MinimumRssi: Byte;
    FalseAlarmCount: LongWord;
    { rtw_phy_cck_pd: dm_info->cck_fa_cnt, cck_fa_avg, cck_pd_lv[20M][A]. }
    CckFalseAlarmCount: LongWord;
    CckFalseAlarmAverage: LongWord;
    CckPdLevel: Byte;
    PowerLimits: PAcPowerTables;
    { hal->cch_by_bw and hal->tx_pwr_tbl[path A]. }
    CenterByBandwidth: array[0..2] of Byte;
    PowerIndexTable: array[0..PowerRateCount - 1] of Byte;
    { rtw_regd_get by band: rtwdev->regd.regulatory's txpwr_regd_2g and
      txpwr_regd_5g. }
    Regulatory: array[0..1] of Byte;
    TransmitPowerLevel: Byte;
    IqkDone: Boolean;
    IqkCounter: Integer;
    IqkFailMask: LongWord;

    { The station role (RealtekWirelessAc.Station). }
    MacId: Byte;
    Port: Byte;
    NetType: Byte;
    Associated: Boolean;
    AssociationId: Word;
    Bssid: array[0..5] of Byte;
    StationRateId: Byte;
    StationBandwidth: Byte;
    StationRateMask: QWord;
    StationVht, StationHt: Boolean;
    StationVhtTransmitMap: Word;
    { si->stbc_en and si->ldpc_en: HT_*_EN (1) or VHT_*_EN (2). }
    StationStbc, StationLdpc: Byte;
    StationShortGi: Boolean;
    StationAmpduFactor, StationAmpduDensity: Byte;
    StationAdded: Boolean;
    { sta->last_seq_ctrl (IEEE80211_NUM_TIDS + 1): the access point's
      last sequence control per TID, then for its non-QoS frames;
      ieee80211_rx_h_check_dup drops a retry that repeats it. }
    StationLastSequenceControl: array[0..16] of Word;
    StationPeer: TPeerCapabilities;
    StationSupportedRates: LongWord;
    StationDataRate: Byte;
    StationRssiAverage: LongWord;
    StationRssiLevel: Byte;
    StationInitialLevel: Byte;
    WatchdogCount: LongWord;
    BasicRates: Word;
    SecurityCamUsed: LongWord;
    Scanning: Boolean;
    { rtwdev->need_rfk: a channel set outside a scan wants IQK before
      the next connection's frames (mgd_prepare_tx). }
    NeedCalibration: Boolean;
    { Transmitting (RealtekWirelessAc.Transmit): the pairwise key (the
      CCMP header is the driver's, IEEE80211_KEY_FLAG_GENERATE_IV). }
    TransmitLock: TSpinLock;
    TransmitBuffer: PByte;
    PairwiseKeyInstalled: Boolean;
    PairwiseKeyIndex: Byte;
    TransmitPacketNumber: QWord;
    LastSignal: LongInt;
    LastReceiveRate: LongWord;
    { The software scan (RealtekWirelessAc.Scan). }
    ScanState: Pointer;

    { Coexistence (RealtekWirelessAc.Coexistence): rtw_coex's rfe, dm
      and stat fields that the 8821C paths use. }
    CoexStopped: Boolean;
    CoexFreeze: Boolean;
    CoexWifiRadioOff: Boolean;
    CoexUnder5g: Boolean;
    CoexAntennaSwitchExists: Boolean;
    CoexWlgAtBtg: Boolean;
    CoexAntennaPolarity: Byte;
    CoexRfeModule: Byte;
    CoexSwitchStatus: LongWord;
    CoexAntennaPhase: Byte;
    CoexTable: Byte;
    CoexTdma: Byte;
    CoexTdmaOn: Boolean;
    CoexTimerBase: Byte;
    CoexReason: Byte;
    CoexScoreBoard: Word;
    CoexKtVersion: Byte;
    CoexWifiPowerLevel: Byte;
    CoexBluetoothPowerLevel: Byte;
    CoexBluetoothLnaLevel: Byte;
    CoexBluetoothDisabled: Boolean;
    CoexBluetoothDisableCount: Byte;
    CoexBluetoothStatus: Byte;
    CoexBluetoothIqkState: Byte;
    CoexSlotExtend: Boolean;
    CoexWifiConnected: Boolean;
    CoexWifiConnecting: Boolean;
    CoexLinkScan: Boolean;
    CoexHighPriorityTask1, CoexHighPriorityTask2: Boolean;
    CoexWifiBusy: Boolean;
    CoexBusyTraffic: Boolean;
    CoexMode: Byte;
    CoexRssiState: array[0..3] of Byte;
    CoexTransmitLimit, CoexAmpduLimit: Boolean;
    CoexSavedDarfrc, CoexSavedDarfrch: LongWord;
    CoexSavedRetryLimit: Word;
    CoexSavedAmpduTime: Byte;
    CoexHighPriorityTransmit, CoexHighPriorityReceive: Word;
    CoexLowPriorityTransmit, CoexLowPriorityReceive: Word;
    CoexChannelInfo: array[0..2] of Byte;

    { RealtekWirelessAc.DeviceState: power save, the rest of the
      coexistence state, the C2H queue, TX reports, aggregation, the
      traffic counters, recovery. }
    PowerSave: TAcPowerSave;
    Coex: TAcCoexState;
    C2hQueue: TAcC2hQueue;
    Reports: TAcTransmitReports;
    Aggregation: TAcAggregation;
    Traffic: TAcTraffic;
    Recovery: TAcRecovery;

    { The driver's state above the hardware (Drivers.RealtekWirelessAc). }
    Owner: Pointer;
  end;

procedure Say(Device: PAcDevice; Text: PChar);
procedure SayEnd;
procedure SayLine(Device: PAcDevice; Text: PChar);
procedure SayValue(Device: PAcDevice; Text: PChar; Value: LongWord);

function Read32(Device: PAcDevice; Offset: LongWord): LongWord;
function Read16(Device: PAcDevice; Offset: LongWord): Word;
function Read8(Device: PAcDevice; Offset: LongWord): Byte;
procedure Write32(Device: PAcDevice; Offset, Value: LongWord);
procedure Write16(Device: PAcDevice; Offset: LongWord; Value: Word);
procedure Write8(Device: PAcDevice; Offset: LongWord; Value: Byte);
procedure Set32(Device: PAcDevice; Offset, Bits: LongWord);
procedure Clear32(Device: PAcDevice; Offset, Bits: LongWord);
procedure Set16(Device: PAcDevice; Offset: LongWord; Bits: Word);
procedure Clear16(Device: PAcDevice; Offset: LongWord; Bits: Word);
procedure Set8(Device: PAcDevice; Offset: LongWord; Bits: Byte);
procedure Clear8(Device: PAcDevice; Offset: LongWord; Bits: Byte);
function LowestBit(Mask: LongWord): Integer;
{ rtw_write32_mask: the field under Mask set to Value. }
procedure WriteMask32(Device: PAcDevice; Offset, Mask, Value: LongWord);
procedure WriteMask16(Device: PAcDevice; Offset: LongWord; Mask, Value: Word);
procedure WriteMask8(Device: PAcDevice; Offset: LongWord; Mask, Value: Byte);
function ReadMask32(Device: PAcDevice; Offset, Mask: LongWord): LongWord;
{ check_hw_ready: 1000 reads 10 us apart for the field under Mask to
  be Target. }
function CheckHardwareReady(Device: PAcDevice; Offset, Mask, Target: LongWord): Boolean;
{ rtw_phy_read_rf: the direct window (0x2800 + address * 4). }
function ReadRf(Device: PAcDevice; Path: Byte; Address, Mask: LongWord): LongWord;
{ rtw_phy_write_rf_reg_sipi: through LSSI (0xc90), 13 us each. }
function WriteRf(Device: PAcDevice; Path: Byte; Address, Mask, Data: LongWord): Boolean;
procedure WaitMicroseconds(Microseconds: LongWord);
procedure WaitMilliseconds(Milliseconds: LongWord);

implementation

uses
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Scheduler,
  Debug.Output;

procedure Say(Device: PAcDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('rtw88');
  DebugWriteHex(Device^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Pci^.FunctionNumber);
  DebugWrite(' 10ec:');
  DebugWriteHex(Device^.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SayLine(Device: PAcDevice; Text: PChar);
begin
  Say(Device, Text);
  SayEnd;
end;

procedure SayValue(Device: PAcDevice; Text: PChar; Value: LongWord);
begin
  Say(Device, Text);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 8);
  SayEnd;
end;

function Read32(Device: PAcDevice; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Read16(Device: PAcDevice; Offset: LongWord): Word;
begin
  Result := PWord(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Read8(Device: PAcDevice; Offset: LongWord): Byte;
begin
  Result := PByte(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure Write32(Device: PAcDevice; Offset, Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Device^.Registers + Offset)^ := Value;
end;

procedure Write16(Device: PAcDevice; Offset: LongWord; Value: Word);
begin
  FullMemoryBarrier;
  PWord(Device^.Registers + Offset)^ := Value;
end;

procedure Write8(Device: PAcDevice; Offset: LongWord; Value: Byte);
begin
  FullMemoryBarrier;
  PByte(Device^.Registers + Offset)^ := Value;
end;

procedure Set32(Device: PAcDevice; Offset, Bits: LongWord);
begin
  Write32(Device, Offset, Read32(Device, Offset) or Bits);
end;

procedure Clear32(Device: PAcDevice; Offset, Bits: LongWord);
begin
  Write32(Device, Offset, Read32(Device, Offset) and not Bits);
end;

procedure Set16(Device: PAcDevice; Offset: LongWord; Bits: Word);
begin
  Write16(Device, Offset, Read16(Device, Offset) or Bits);
end;

procedure Clear16(Device: PAcDevice; Offset: LongWord; Bits: Word);
begin
  Write16(Device, Offset, Read16(Device, Offset) and not Bits);
end;

procedure Set8(Device: PAcDevice; Offset: LongWord; Bits: Byte);
begin
  Write8(Device, Offset, Read8(Device, Offset) or Bits);
end;

procedure Clear8(Device: PAcDevice; Offset: LongWord; Bits: Byte);
begin
  Write8(Device, Offset, Read8(Device, Offset) and not Bits);
end;

function LowestBit(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask <> 0) and ((Mask and 1) = 0) do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

procedure WriteMask32(Device: PAcDevice; Offset, Mask, Value: LongWord);
begin
  Write32(Device, Offset, (Read32(Device, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

procedure WriteMask16(Device: PAcDevice; Offset: LongWord; Mask, Value: Word);
begin
  Write16(Device, Offset, (Read16(Device, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

procedure WriteMask8(Device: PAcDevice; Offset: LongWord; Mask, Value: Byte);
begin
  Write8(Device, Offset, (Read8(Device, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

function ReadMask32(Device: PAcDevice; Offset, Mask: LongWord): LongWord;
begin
  Result := (Read32(Device, Offset) and Mask) shr LowestBit(Mask);
end;

procedure WaitMicroseconds(Microseconds: LongWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

procedure WaitMilliseconds(Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

function CheckHardwareReady(Device: PAcDevice; Offset, Mask, Target: LongWord): Boolean;
var
  Attempt: Integer;
begin
  for Attempt := 1 to 1000 do
  begin
    if ReadMask32(Device, Offset, Mask) = Target then
      Exit(True);
    WaitMicroseconds(10);
  end;
  Result := False;
end;

function ReadRf(Device: PAcDevice; Path: Byte; Address, Mask: LongWord): LongWord;
begin
  if Path >= Device^.RfPathCount then
    Exit(InvRfData);
  Address := Address and $FF;
  Result := ReadMask32(Device, ChipRfBaseAddress + (Address shl 2), Mask and RfregMask);
end;

function WriteRf(Device: PAcDevice; Path: Byte; Address, Mask, Data: LongWord): Boolean;
var
  OldData: LongWord;
begin
  if Path >= Device^.RfPathCount then
    Exit(False);
  Address := Address and $FF;
  Mask := Mask and RfregMask;
  if Mask <> RfregMask then
  begin
    OldData := ReadRf(Device, Path, Address, RfregMask);
    if OldData = InvRfData then
      Exit(False);
    Data := (OldData and not Mask) or (Data shl LowestBit(Mask));
  end;
  Write32(Device, ChipRfSerialAddress, ((Address shl 20) or (Data and $000FFFFF)) and $0FFFFFFF);
  WaitMicroseconds(13);
  Result := True;
end;

end.
