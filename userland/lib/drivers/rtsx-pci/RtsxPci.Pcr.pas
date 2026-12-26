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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The Realtek PCI Express card reader's core (Linux 7.3.7's
  drivers/misc/cardreader/rtsx_pcr.c and the inline routines of
  include/linux/rtsx_pci.h), in user mode over a PCI function's grant
  (Driver.PciBus):

    the chip's internal registers, reached one at a time through HAIMR
      (rtsx_pci_write_register, rtsx_pci_read_register) or many in a
      host command buffer the chip runs by DMA (rtsx_pci_add_cmd,
      rtsx_pci_send_cmd: up to 256 commands, the read results put back
      at the buffer's start), and its PHY's (PHYDATA, PHYADDR, PHYRWCTL)
    data by ADMA (rtsx_pci_dma_transfer: a table of 64-bit entries,
      address, length and VALID, TRANS_DATA, END) or the ping-pong
      buffer (rtsx_pci_read_ppbuf, rtsx_pci_write_ppbuf)
    the interrupt (rtsx_pci_isr: BIPR read and written back to clear;
      a transfer's TRANS_OK or TRANS_FAIL completing the wait, a card's
      SD_INT noted and looked at 200 ms later, rtsx_pci_card_detect;
      over-current), MSI when the function has it, else INTx
    the clock (rtsx_pci_switch_clock: the SSC's divider N, the clock
      divider and the MCU count, the spread spectrum depth), the card's
      power and output voltage, the pull-up tables, ASPM and LTR, the
      over-current protection, OOBS polling, and the chip's set-up
      (rtsx_pci_init_chip, rtsx_pci_init_hw), power off and power
      saving (rtsx_pci_power_off, rtsx_pci_runtime_idle)

  What differs per chip is its pcr_ops (TRtsxPcrOperations here: a nil
  routine is one the chip does not have, as Linux checks each) and the
  parameters its init_params sets; the chips are the RtsxPci.Rts*
  units, chosen by RtsxPci.Chips. Linux dispatches rtsx_pci_switch_clock
  to rts5261_pci_switch_clock, rts5228_pci_switch_clock and
  rts5264_pci_switch_clock by device id; here those chips set
  SwitchClockOfChip.

  Routines return 0 or a negative error as Linux's do (-ErrorIo for
  -EIO, -ErrorTimedOut, -ErrorInvalidArgument, -ErrorNoDevice and
  RtsxIllegalSequence for -EILSEQ, a transfer's CRC failure).

  Linux waits for a transfer on a completion the interrupt completes; a
  user-mode host waits on its interrupt object (WaitForTransfer) and
  runs the interrupt routine itself, so an INTx line is acknowledged as
  soon as BIPR is cleared. The card detect work is a deadline the
  driver's timer runs (CardDetectDue, RunCardDetect). Delays go through
  Delay (microseconds), which a test can watch instead of sleeping.
}
unit RtsxPci.Pcr;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.PciBus,
  RtsxPci.Registers,
  RtsxPci.Rts5228Registers,
  RtsxPci.Rts5261Registers,
  RtsxPci.Rts5264Registers;

const
  { -EILSEQ (a CRC or response bit error). }
  RtsxIllegalSequence = -84;
  { PCI_PID values Linux compares with (rtsx_pci.h's PID_*, and the
    chips' own). }
  RtsxPid5209 = $5209;
  RtsxPid5229 = $5229;
  RtsxPid5289 = $5289;
  RtsxPid5227 = $5227;
  RtsxPid522A = $522A;
  RtsxPid5249 = $5249;
  RtsxPid5287 = $5287;
  RtsxPid5286 = $5286;
  RtsxPid524A = $524A;
  RtsxPid5250 = $5250;
  RtsxPid525A = $525A;
  RtsxPid5260 = $5260;
  RtsxPid5261 = $5261;
  RtsxPid5228 = $5228;
  RtsxPid5264 = $5264;
  RealtekVendorId = $10EC;

  { pci_regs.h. }
  PciCapabilityIdExpress = $10;
  PciExpressLinkControl = $10;
  PciExpressLinkControlAspm = $0003;
  PciExpressLinkControlAspmL1 = $0002;
  PciExpressLinkControlClockRequest = $0100;
  PciExpressDeviceControl2 = $28;
  PciExpressDeviceControl2Ltr = $0400;
  PciExtendedCapabilityL1ss = $1E;
  PciL1ssControl1 = $08;
  PciL1ssControl1PciPmL12 = $00000001;
  PciL1ssControl1PciPmL11 = $00000002;
  PciL1ssControl1AspmL12 = $00000004;
  PciL1ssControl1AspmL11 = $00000008;

  { include/linux/mmc/card.h. }
  UhsSdr104MaxDtr = 208000000;

  { ADMA table entries a transfer may have (HOST_SG_TBL_BUF_LEN / 8),
    and the bytes of one entry here (the block layer's segments are at
    most 64 KiB, rtsx_pci_sdmmc's max_seg_size). }
  RtsxMaximumSgEntries = HostSgTblBufLen div 8;
  RtsxSgEntryBytes = 65536;

type
  TRtsxPcr = class;

  TRtsxAspmMode = (AspmModeCfg, AspmModeReg);
  TRtsxDeviceState = (PdevStatIdle, PdevStatRun);

  { pcr_ops. }
  TRtsxPcrOperations = record
    WritePhy: function(Pcr: TRtsxPcr; Address: Byte; Value: Word): LongInt;
    ReadPhy: function(Pcr: TRtsxPcr; Address: Byte; out Value: Word): LongInt;
    ExtraInitHw: function(Pcr: TRtsxPcr): LongInt;
    OptimizePhy: function(Pcr: TRtsxPcr): LongInt;
    TurnOnLed: function(Pcr: TRtsxPcr): LongInt;
    TurnOffLed: function(Pcr: TRtsxPcr): LongInt;
    EnableAutoBlink: function(Pcr: TRtsxPcr): LongInt;
    DisableAutoBlink: function(Pcr: TRtsxPcr): LongInt;
    CardPowerOn: function(Pcr: TRtsxPcr; Card: LongInt): LongInt;
    CardPowerOff: function(Pcr: TRtsxPcr; Card: LongInt): LongInt;
    SwitchOutputVoltage: function(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
    CdDeglitch: function(Pcr: TRtsxPcr): LongWord;
    ConvClkAndDivN: function(Clock, Direction: LongInt): LongInt;
    FetchVendorSettings: procedure(Pcr: TRtsxPcr);
    ForcePowerDown: procedure(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
    StopCmd: procedure(Pcr: TRtsxPcr);
    SetAspm: procedure(Pcr: TRtsxPcr; Enable: Boolean);
    SetL1offCfgSubD0: procedure(Pcr: TRtsxPcr; Active: LongInt);
    EnableOcp: procedure(Pcr: TRtsxPcr);
    DisableOcp: procedure(Pcr: TRtsxPcr);
    InitOcp: procedure(Pcr: TRtsxPcr);
    ProcessOcp: procedure(Pcr: TRtsxPcr);
    GetOcpstat: function(Pcr: TRtsxPcr; out Value: Byte): LongInt;
    ClearOcpstat: procedure(Pcr: TRtsxPcr);
  end;

  { rts5261_pci_switch_clock and its kin. }
  TRtsxSwitchClock = function(Pcr: TRtsxPcr; CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
    Vpclk: Boolean): LongInt;

  { rtsx_cr_option. }
  TRtsxCrOption = record
    DevFlags: LongWord;
    ForceClkreq0: Boolean;
    LtrEn: Boolean;
    LtrEnabled: Boolean;
    LtrActive: Boolean;
    LtrActiveLatency: LongWord;
    LtrIdleLatency: LongWord;
    LtrL1offLatency: LongWord;
    L1SnoozeDelay: LongWord;
    LtrL1offSspwrgate: Byte;
    LtrL1offSnoozeSspwrgate: Byte;
    OcpEn: Boolean;
    Sd400mAOcpThd: Byte;
    Sd800mAOcpThd: Byte;
    SdCdReverseEn: Byte;
    SdWpReverseEn: Byte;
  end;

  { rtsx_hw_param. }
  TRtsxHwParam = record
    InterruptEn: LongWord;
    OcpGlitch: Byte;
  end;

  { A chip's init_params. }
  TRtsxInitParams = procedure(Pcr: TRtsxPcr);
  { A slot's card_event (rtsx_slot). }
  TRtsxCardEvent = procedure of object;
  { A delay, in microseconds. }
  TRtsxDelayHook = procedure(Microseconds: LongWord) of object;

  { struct rtsx_pcr. }
  TRtsxPcr = class
  private
    FBus: TPciFunctionBus;
    FBar: LongWord;
    FBuffer: TPciDmaBuffer;
    FInterrupt: TDeviceInterrupt;
    FDoneArmed: Boolean;
    FDone: Boolean;
    FCardDetectDue: QWord;
    FIdleDue: QWord;
    FExpressCapability: LongWord;
    function ConfigWordUpdate(Offset: LongWord; Clear, SetBits: Word): LongInt;
  public
    { The PCI function's ids (pcr->pci->vendor, ->device). }
    VendorId: Word;
    { pci->subsystem_vendor, pci->subsystem_device. }
    SubsystemVendorId: Word;
    SubsystemDeviceId: Word;
    DeviceId: Word;
    Option: TRtsxCrOption;
    HwParam: TRtsxHwParam;
    HostCmdsPtr: PByte;
    HostCmdsAddr: QWord;
    Ci: LongInt;
    HostSgTblPtr: PByte;
    HostSgTblAddr: QWord;
    Sgi: LongInt;
    Bier: LongWord;
    TransResult: ShortInt;
    CardInserted: LongWord;
    CardRemoved: LongWord;
    { card_exist. }
    CardsPresent: LongWord;
    CurClock: LongWord;
    RemovePci: Boolean;
    MsiEn: Boolean;
    ExtraCaps: LongWord;
    IcVersion: Byte;
    Sd30DriveSel1v8: Byte;
    Sd30DriveSel3v3: Byte;
    { card_drive_sel. }
    CardDriveSelect: Byte;
    AspmEn: Byte;
    AspmMode: TRtsxAspmMode;
    AspmEnabled: Boolean;
    Flags: LongWord;
    TxInitialPhase: LongWord;
    RxInitialPhase: LongWord;
    SdPullCtlEnableTbl: PLongWord;
    SdPullCtlDisableTbl: PLongWord;
    MsPullCtlEnableTbl: PLongWord;
    MsPullCtlDisableTbl: PLongWord;
    Ops: TRtsxPcrOperations;
    SwitchClockOfChip: TRtsxSwitchClock;
    State: TRtsxDeviceState;
    RegPmCtrl3: Word;
    NumSlots: LongInt;
    DmaErrorCount: Byte;
    OcpStat: Byte;
    OcpStat2: Byte;
    OvpStat: Byte;
    Rtd3En: Byte;
    { The slots' card_event (RTSX_SD_CARD, RTSX_MS_CARD). }
    SdCardEvent: TRtsxCardEvent;
    MsCardEvent: TRtsxCardEvent;
    { Set by a test: delays are told to it instead of slept. }
    OnDelay: TRtsxDelayHook;
    constructor Create(Bus: TPciFunctionBus);
    destructor Destroy; override;

    { The PCI side (rtsx_pci_probe up to rtsx_pci_init_chip): the
      registers' BAR mapped, the reserved DMA buffer, the interrupt
      (MSI if UseMsi and the function has it), bus mastering. }
    function Probe(UseMsi: Boolean): LongInt;
    { rtsx_pci_remove's part: the chip's interrupts off. }
    procedure Remove;
    property Interrupt: TDeviceInterrupt read FInterrupt;
    property Bus: TPciFunctionBus read FBus;
    property Bar: LongWord read FBar;

    { rtsx_pci_readl and its kin: the chip's memory-mapped registers. }
    function ReadL(Register: LongWord): LongWord;
    procedure WriteL(Register: LongWord; Value: LongWord);
    function ReadW(Register: LongWord): Word;
    procedure WriteW(Register: LongWord; Value: Word);
    function ReadB(Register: LongWord): Byte;
    procedure WriteB(Register: LongWord; Value: Byte);
    { pci_read_config_* / pci_write_config_*. }
    function ReadConfigByte(Offset: LongWord; out Value: Byte): LongInt;
    function ReadConfigWord(Offset: LongWord; out Value: Word): LongInt;
    function ReadConfigDword(Offset: LongWord; out Value: LongWord): LongInt;
    function WriteConfigByte(Offset: LongWord; Value: Byte): LongInt;
    function WriteConfigWord(Offset: LongWord; Value: Word): LongInt;
    function WriteConfigDword(Offset: LongWord; Value: LongWord): LongInt;
    { pcie_capability_read_word, pcie_capability_clear_and_set_word. }
    function PcieCapabilityReadWord(Offset: LongWord; out Value: Word): LongInt;
    function PcieCapabilityClearAndSetWord(Offset: LongWord; Clear, SetBits: Word): LongInt;
    { udelay, mdelay, msleep, usleep_range (its least). }
    procedure Delay(Microseconds: LongWord);

    function CheckDevFlag(Flag: LongWord): Boolean;
    { is_version: this device id at this IC version. }
    function IsVersion(Pid: Word; Version: Byte): Boolean;
    procedure SetDevFlag(Flag: LongWord);
    procedure ClearDevFlag(Flag: LongWord);

    function WriteRegister(Address: Word; Mask, Data: Byte): LongInt;
    function ReadRegister(Address: Word; out Data: Byte): LongInt;
    { __rtsx_pci_write_phy_register / __rtsx_pci_read_phy_register: the
      common PHY access, which a chip's write_phy may wrap. }
    function WritePhyRegisterCommon(Address: Byte; Value: Word): LongInt;
    function ReadPhyRegisterCommon(Address: Byte; out Value: Word): LongInt;
    function WritePhyRegister(Address: Byte; Value: Word): LongInt;
    function ReadPhyRegister(Address: Byte; out Value: Word): LongInt;
    function UpdatePhy(Address: Byte; Mask, Append: Word): LongInt;
    { rtsx_pci_stop_cmd. }
    procedure StopCommand;
    procedure InitCmd;
    procedure AddCmd(CommandType: Byte; RegisterAddress: Word; Mask, Data: Byte);
    procedure WriteBe32(Register: Word; Value: LongWord);
    procedure SendCmdNoWait;
    function SendCmd(TimeoutMilliseconds: LongInt): LongInt;
    function GetCmdData: PByte;
    { rtsx_pci_dma_transfer over Count ADMA entries of a buffer the
      device reaches at DeviceAddress (Bytes long). }
    function DmaTransfer(DeviceAddress: QWord; Bytes: LongWord; Read: Boolean; TimeoutMilliseconds: LongInt): LongInt;
    function ReadPpbuf(Buffer: PByte; Length: LongInt): LongInt;
    function WritePpbuf(Buffer: PByte; Length: LongInt): LongInt;
    function CardPullCtlEnable(Card: LongInt): LongInt;
    function CardPullCtlDisable(Card: LongInt): LongInt;
    function SwitchClock(CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock, Vpclk: Boolean): LongInt;
    function CardPowerOn(Card: LongInt): LongInt;
    function CardPowerOff(Card: LongInt): LongInt;
    function CardExclusiveCheck(Card: LongInt): LongInt;
    function SwitchOutputVoltage(Voltage: Byte): LongInt;
    function CardExistNow: LongWord;
    procedure CompleteUnfinishedTransfer;
    procedure StartRun;
    function SetLtrLatency(Latency: LongWord): LongInt;
    function SetL1offSub(Value: Byte): LongInt;
    procedure CommonSetAspm(Enable: Boolean);
    procedure DisableAspm;
    procedure EnableAspm;
    procedure InitOcp;
    procedure EnableOcp;
    procedure DisableOcp;
    function GetOcpstat(out Value: Byte): LongInt;
    procedure ClearOcpstat;
    procedure EnableOobsPolling;
    procedure DisableOobsPolling;
    { rtsx_pci_init_chip: the chip's init_params (InitParams, RtsxPci.Chips'),
      what the configuration space says of ASPM, L1 substates and LTR,
      the vendor settings, then rtsx_pci_init_hw. }
    function InitChip(InitParams: TRtsxInitParams): LongInt;
    function InitHw: LongInt;
    { rtsx_pci_power_off (suspend, shutdown, runtime suspend). }
    procedure PowerOff(PmState: Byte; Runtime: Boolean);
    { rtsx_pci_resume / rtsx_pci_runtime_resume. }
    function Resume: LongInt;
    { rtsx_pci_runtime_idle's work: power saving. }
    procedure RuntimeIdle;
    { pm_runtime_mark_last_busy on the slot (autosuspend 200 ms, set by
      rtsx_pci_sdmmc's probe): its device suspends 200 ms after the last
      use, and the reader with no active child then runs its runtime idle
      (power saving). The deadline (0: none) and its work. }
    procedure MarkBusy;
    property IdleDue: QWord read FIdleDue;
    procedure RunIdle;

    { rtsx_pci_isr: True if it was the chip's. }
    function Isr: Boolean;
    { The interrupt object's interrupts taken and the ISR run (the host's
      InterruptFired, and the waits). }
    procedure ServiceInterrupt;
    { The card detect work's deadline (0: none) and the work. }
    property CardDetectDue: QWord read FCardDetectDue;
    procedure RunCardDetect;
  end;

{ RTSX_REG_PAIR. }
function RtsxRegPair(Register: Word; Value: Byte): LongWord;
{ map_sd_drive (rtsx_pcr.h). }
function MapSdDrive(Index: LongInt): Byte;
{ The tables' phases (SDR104_PHASE and its kin, SET_CLOCK_PHASE). }
{ double_ssc_depth (rtsx_pcr.c, and the RTS5228/5261/5264 copies). }
function DoubleSscDepth(Depth: Byte): Byte;
function SetClockPhase(Sdr104, Sdr50, Ddr50: LongWord): LongWord;
function Sdr104Phase(Value: LongWord): Byte;
function Sdr50Phase(Value: LongWord): Byte;
function Ddr50Phase(Value: LongWord): Byte;
{ The vendor settings' fields (rtsx_pci.h's rtsx_reg_to_* and kin). }
function RtsxVendorSettingValid(Register: LongWord): Boolean;
function Rts5209VendorSetting1Valid(Register: LongWord): Boolean;
function Rts5209VendorSetting2Valid(Register: LongWord): Boolean;
function RtsxCheckMmcSupport(Register: LongWord): Boolean;
function RtsxRegToRtd3(Register: LongWord): Byte;
function RtsxRegToRtd3Uhsii(Register: LongWord): Byte;
function RtsxRegToAspm(Register: LongWord): Byte;
function RtsxRegToSd30DriveSel1v8(Register: LongWord): Byte;
function RtsxRegToSd30DriveSel3v3(Register: LongWord): Byte;
function RtsxRegToCardDriveSel(Register: LongWord): Byte;
function RtsxRegCheckReverseSocket(Register: LongWord): Boolean;
function RtsxRegCheckCdReverse(Register: LongWord): Boolean;
function RtsxRegCheckWpReverse(Register: LongWord): Boolean;
function Rts5209RegToAspm(Register: LongWord): Byte;
function Rts5209RegCheckMsPmos(Register: LongWord): Boolean;
function Rts5209RegToSd30DriveSel1v8(Register: LongWord): Byte;
function Rts5209RegToSd30DriveSel3v3(Register: LongWord): Byte;
function Rts5209RegToCardDriveSel(Register: LongWord): Byte;
function Rtl8411RegToSd30DriveSel3v3(Register: LongWord): Byte;
function Rtl8411bRegToSd30DriveSel3v3(Register: LongWord): Byte;

implementation

function RtsxRegPair(Register: Word; Value: Byte): LongWord;
begin
  Result := (LongWord(Register) shl 16) or Value;
end;

function MapSdDrive(Index: LongInt): Byte;
const
  SdDrive: array[0..3] of Byte = (
    $01, { Type D }
    $02, { Type C }
    $05, { Type A }
    $03  { Type B }
  );
begin
  Result := SdDrive[Index];
end;

function SetClockPhase(Sdr104, Sdr50, Ddr50: LongWord): LongWord;
begin
  Result := (Ddr50 shl 16) or (Sdr50 shl 8) or Sdr104;
end;

function Sdr104Phase(Value: LongWord): Byte;
begin
  Result := Value and $FF;
end;

function Sdr50Phase(Value: LongWord): Byte;
begin
  Result := (Value shr 8) and $FF;
end;

function Ddr50Phase(Value: LongWord): Byte;
begin
  Result := (Value shr 16) and $FF;
end;

{ rtsx_pci.h's vendor setting macros. }
function RtsxVendorSettingValid(Register: LongWord): Boolean;
begin
  Result := (Register and $1000000) = 0;
end;

function Rts5209VendorSetting1Valid(Register: LongWord): Boolean;
begin
  Result := (Register and $80) = 0;
end;

function Rts5209VendorSetting2Valid(Register: LongWord): Boolean;
begin
  Result := (Register and $80) <> 0;
end;

function RtsxCheckMmcSupport(Register: LongWord): Boolean;
begin
  { rtsx_check_mmc_support: set means no MMC (the callers set
    EXTRA_CAPS_NO_MMC on it). }
  Result := (Register and $10) <> 0;
end;

function RtsxRegToRtd3(Register: LongWord): Byte;
begin
  Result := Register and $02;
end;

function RtsxRegToRtd3Uhsii(Register: LongWord): Byte;
begin
  Result := Register and $04;
end;

function RtsxRegToAspm(Register: LongWord): Byte;
begin
  Result := (Register shr 28) and $03;
end;

function RtsxRegToSd30DriveSel1v8(Register: LongWord): Byte;
begin
  Result := (Register shr 26) and $03;
end;

function RtsxRegToSd30DriveSel3v3(Register: LongWord): Byte;
begin
  Result := (Register shr 5) and $03;
end;

function RtsxRegToCardDriveSel(Register: LongWord): Byte;
begin
  Result := ((Register shr 25) and $01) shl 6;
end;

function RtsxRegCheckReverseSocket(Register: LongWord): Boolean;
begin
  Result := (Register and $4000) <> 0;
end;

function RtsxRegCheckCdReverse(Register: LongWord): Boolean;
begin
  Result := (Register and $800000) <> 0;
end;

function RtsxRegCheckWpReverse(Register: LongWord): Boolean;
begin
  Result := (Register and $400000) <> 0;
end;

function Rts5209RegToAspm(Register: LongWord): Byte;
begin
  Result := (Register shr 5) and $03;
end;

function Rts5209RegCheckMsPmos(Register: LongWord): Boolean;
begin
  Result := (Register and $08) = 0;
end;

function Rts5209RegToSd30DriveSel1v8(Register: LongWord): Byte;
begin
  Result := (Register shr 3) and $07;
end;

function Rts5209RegToSd30DriveSel3v3(Register: LongWord): Byte;
begin
  Result := Register and $07;
end;

function Rts5209RegToCardDriveSel(Register: LongWord): Byte;
begin
  Result := Register shr 8;
end;

function Rtl8411RegToSd30DriveSel3v3(Register: LongWord): Byte;
begin
  Result := (Register shr 5) and $07;
end;

function Rtl8411bRegToSd30DriveSel3v3(Register: LongWord): Byte;
begin
  Result := Register and $03;
end;

{ --- The function ----------------------------------------------------------------- }

constructor TRtsxPcr.Create(Bus: TPciFunctionBus);
begin
  inherited Create;
  FBus := Bus;
end;

destructor TRtsxPcr.Destroy;
begin
  if (FBuffer <> nil) and (FBus <> nil) then
    FBus.FreeDma(FBuffer);
  FInterrupt.Free;
  inherited Destroy;
end;

function TRtsxPcr.Probe(UseMsi: Boolean): LongInt;
var
  Description: TAbiGrantPciDescription;
  Status: LongInt;
begin
  Result := FBus.DescribePci(Description);
  if Result <> ErrorNone then
    Exit(-Result);
  VendorId := Description.VendorId;
  DeviceId := Description.DeviceId;
  SubsystemVendorId := Description.SubsystemVendorId;
  SubsystemDeviceId := Description.SubsystemId;
  { rtsx_pci_probe: BAR 1 for the 525A and the 5264, else BAR 0. }
  FBar := 0;
  if (DeviceId = RtsxPid525A) or (DeviceId = RtsxPid5264) then
    FBar := 1;
  if not FBus.BarIsMemory(FBar) then
    Exit(-ErrorNoDevice);
  Status := FBus.EnableDevice(GrantEnableMemory);
  if Status <> ErrorNone then
    Exit(-Status);
  if FBus.BarIsMappable(FBar) then
    FBus.MapBar(FBar, False);
  FExpressCapability := FBus.FindCapability(PciCapabilityIdExpress);
  { dma_set_mask(DMA_BIT_MASK(32)), dma_alloc_coherent(RTSX_RESV_BUF_LEN). }
  Status := FBus.AllocateDma(RtsxResvBufLen, GrantDma32Bit, FBuffer);
  if Status <> ErrorNone then
    Exit(-Status);
  HostCmdsPtr := FBuffer.Address;
  HostCmdsAddr := FBuffer.DeviceAddress;
  HostSgTblPtr := FBuffer.Address + HostCmdsBufLen;
  HostSgTblAddr := FBuffer.DeviceAddress + HostCmdsBufLen;
  CardInserted := 0;
  CardRemoved := 0;
  { msi_en (on by default): pci_enable_msi, else the shared line. }
  MsiEn := UseMsi and (Description.MessageKind <> GrantPciMessageNone);
  Status := ErrorNoDevice;
  if MsiEn then
  begin
    Status := FBus.ConnectInterrupt(GrantPciMessageResource, FInterrupt);
    if Status <> ErrorNone then
      MsiEn := False;
  end;
  if not MsiEn then
    Status := FBus.ConnectInterrupt(GrantPciLineResource, FInterrupt);
  if Status <> ErrorNone then
    Exit(-Status);
  Status := FBus.SetBusMaster(True);
  if Status <> ErrorNone then
    Exit(-Status);
  Result := 0;
end;

procedure TRtsxPcr.Remove;
begin
  RemovePci := True;
  WriteL(RtsxBier, 0);
  Bier := 0;
  FCardDetectDue := 0;
end;

function TRtsxPcr.ReadL(Register: LongWord): LongWord;
begin
  Result := FBus.ReadLong(FBar, Register);
end;

procedure TRtsxPcr.WriteL(Register: LongWord; Value: LongWord);
begin
  FBus.WriteLong(FBar, Register, Value);
end;

function TRtsxPcr.ReadW(Register: LongWord): Word;
begin
  Result := FBus.Read16(FBar, Register);
end;

procedure TRtsxPcr.WriteW(Register: LongWord; Value: Word);
begin
  FBus.Write16(FBar, Register, Value);
end;

function TRtsxPcr.ReadB(Register: LongWord): Byte;
begin
  Result := FBus.Read8(FBar, Register);
end;

procedure TRtsxPcr.WriteB(Register: LongWord; Value: Byte);
begin
  FBus.Write8(FBar, Register, Value);
end;

function TRtsxPcr.ReadConfigByte(Offset: LongWord; out Value: Byte): LongInt;
var
  Raw: LongWord;
begin
  Result := -FBus.ReadConfig(Offset, 1, Raw);
  Value := Raw;
end;

function TRtsxPcr.ReadConfigWord(Offset: LongWord; out Value: Word): LongInt;
var
  Raw: LongWord;
begin
  Result := -FBus.ReadConfig(Offset, 2, Raw);
  Value := Raw;
end;

function TRtsxPcr.ReadConfigDword(Offset: LongWord; out Value: LongWord): LongInt;
begin
  Result := -FBus.ReadConfig(Offset, 4, Value);
end;

function TRtsxPcr.WriteConfigByte(Offset: LongWord; Value: Byte): LongInt;
begin
  Result := -FBus.WriteConfig(Offset, 1, Value);
end;

function TRtsxPcr.WriteConfigWord(Offset: LongWord; Value: Word): LongInt;
begin
  Result := -FBus.WriteConfig(Offset, 2, Value);
end;

function TRtsxPcr.WriteConfigDword(Offset: LongWord; Value: LongWord): LongInt;
begin
  Result := -FBus.WriteConfig(Offset, 4, Value);
end;

function TRtsxPcr.PcieCapabilityReadWord(Offset: LongWord; out Value: Word): LongInt;
begin
  Value := 0;
  if FExpressCapability = 0 then
    Exit(0);
  Result := ReadConfigWord(FExpressCapability + Offset, Value);
end;

function TRtsxPcr.ConfigWordUpdate(Offset: LongWord; Clear, SetBits: Word): LongInt;
var
  Value: Word;
begin
  Result := ReadConfigWord(Offset, Value);
  if Result <> 0 then
    Exit;
  Result := WriteConfigWord(Offset, (Value and not Clear) or SetBits);
end;

function TRtsxPcr.PcieCapabilityClearAndSetWord(Offset: LongWord; Clear, SetBits: Word): LongInt;
begin
  if FExpressCapability = 0 then
    Exit(0);
  Result := ConfigWordUpdate(FExpressCapability + Offset, Clear, SetBits);
end;

procedure TRtsxPcr.Delay(Microseconds: LongWord);
begin
  if Assigned(OnDelay) then
    OnDelay(Microseconds)
  else
    Sleep((Microseconds + 999) div 1000);
end;

function TRtsxPcr.IsVersion(Pid: Word; Version: Byte): Boolean;
begin
  Result := (DeviceId = Pid) and (IcVersion = Version);
end;

function TRtsxPcr.CheckDevFlag(Flag: LongWord): Boolean;
begin
  Result := (Option.DevFlags and Flag) <> 0;
end;

procedure TRtsxPcr.SetDevFlag(Flag: LongWord);
begin
  Option.DevFlags := Option.DevFlags or Flag;
end;

procedure TRtsxPcr.ClearDevFlag(Flag: LongWord);
begin
  Option.DevFlags := Option.DevFlags and not Flag;
end;

{ --- Registers ---------------------------------------------------------------------- }

function TRtsxPcr.SetLtrLatency(Latency: LongWord): LongInt;
begin
  { rtsx_comm_set_ltr_latency. }
  WriteRegister(Msgtxdata0, Mask8BitDef, Byte(Latency and $FF));
  WriteRegister(Msgtxdata1, Mask8BitDef, Byte((Latency shr 8) and $FF));
  WriteRegister(Msgtxdata2, Mask8BitDef, Byte((Latency shr 16) and $FF));
  WriteRegister(Msgtxdata3, Mask8BitDef, Byte((Latency shr 24) and $FF));
  WriteRegister(LtrCtl, LtrTxEnMask or LtrLatencyModeMask, LtrTxEn1 or LtrLatencyModeSw);
  Result := 0;
end;

procedure TRtsxPcr.CommonSetAspm(Enable: Boolean);
var
  Value: Byte;
begin
  if AspmEnabled = Enable then
    Exit;
  if AspmMode = AspmModeCfg then
  begin
    if Enable then
      PcieCapabilityClearAndSetWord(PciExpressLinkControl, PciExpressLinkControlAspm, AspmEn)
    else
      PcieCapabilityClearAndSetWord(PciExpressLinkControl, PciExpressLinkControlAspm, 0);
  end
  else if AspmMode = AspmModeReg then
  begin
    if (AspmEn and $02) <> 0 then
    begin
      if Enable then
        Value := 0
      else
        Value := ForceAspmCtl0 or ForceAspmCtl1;
      WriteRegister(AspmForceCtl, ForceAspmCtl0 or ForceAspmCtl1, Value);
    end
    else
      WriteRegister(AspmForceCtl, ForceAspmCtl0 or ForceAspmCtl1, ForceAspmCtl0 or ForceAspmCtl1);
  end;
  if (not Enable) and ((AspmEn and $02) <> 0) then
    Delay(10000);
  AspmEnabled := Enable;
end;

procedure TRtsxPcr.DisableAspm;
begin
  if Assigned(Ops.SetAspm) then
    Ops.SetAspm(Self, False)
  else
    CommonSetAspm(False);
end;

procedure TRtsxPcr.EnableAspm;
begin
  if Assigned(Ops.SetAspm) then
    Ops.SetAspm(Self, True)
  else
    CommonSetAspm(True);
end;

function TRtsxPcr.SetL1offSub(Value: Byte): LongInt;
begin
  WriteRegister(L1subConfig3, $FF, Value);
  Result := 0;
end;

procedure TRtsxPcr.StartRun;
begin
  { If pci device removed, don't queue idle work any more. }
  if RemovePci then
    Exit;
  if State <> PdevStatRun then
  begin
    State := PdevStatRun;
    if Assigned(Ops.EnableAutoBlink) then
      Ops.EnableAutoBlink(Self);
    { rtsx_comm_pm_full_on. }
    DisableAspm;
    { Fixes DMA transfer timeout issue after disabling ASPM on RTS5260. }
    Delay(1000);
    if Option.LtrEnabled then
      SetLtrLatency(Option.LtrActiveLatency);
    if CheckDevFlag(LtrL1ssPwrGateEn) and Assigned(Ops.SetL1offCfgSubD0) then
      Ops.SetL1offCfgSubD0(Self, 1);
  end;
end;

function TRtsxPcr.WriteRegister(Address: Word; Mask, Data: Byte): LongInt;
var
  Index: LongInt;
  Value: LongWord;
begin
  Value := HaimrWriteStart;
  Value := Value or (LongWord(Address and $3FFF) shl 16);
  Value := Value or (LongWord(Mask) shl 8);
  Value := Value or Data;
  WriteL(RtsxHaimr, Value);
  for Index := 0 to MaxRwRegCnt - 1 do
  begin
    Value := ReadL(RtsxHaimr);
    if (Value and HaimrTransEnd) = 0 then
    begin
      if Data <> Byte(Value) then
        Exit(-ErrorIo);
      Exit(0);
    end;
  end;
  Result := -ErrorTimedOut;
end;

function TRtsxPcr.ReadRegister(Address: Word; out Data: Byte): LongInt;
var
  Index: LongInt;
  Value: LongWord;
begin
  Data := 0;
  Value := HaimrReadStart;
  Value := Value or (LongWord(Address and $3FFF) shl 16);
  WriteL(RtsxHaimr, Value);
  Index := 0;
  while Index < MaxRwRegCnt do
  begin
    Value := ReadL(RtsxHaimr);
    if (Value and HaimrTransEnd) = 0 then
      Break;
    Inc(Index);
  end;
  if Index >= MaxRwRegCnt then
    Exit(-ErrorTimedOut);
  Data := Byte(Value and $FF);
  Result := 0;
end;

function TRtsxPcr.WritePhyRegisterCommon(Address: Byte; Value: Word): LongInt;
var
  Index: LongInt;
  Status: Byte;
  Err: LongInt;
begin
  WriteRegister(Phydata0, $FF, Byte(Value));
  WriteRegister(Phydata1, $FF, Byte(Value shr 8));
  WriteRegister(Phyaddr, $FF, Address);
  WriteRegister(Phyrwctl, $FF, $81);
  for Index := 0 to 100000 - 1 do
  begin
    Err := ReadRegister(Phyrwctl, Status);
    if Err < 0 then
      Exit(Err);
    if (Status and $80) = 0 then
      Exit(0);
  end;
  Result := -ErrorTimedOut;
end;

function TRtsxPcr.WritePhyRegister(Address: Byte; Value: Word): LongInt;
begin
  if Assigned(Ops.WritePhy) then
    Exit(Ops.WritePhy(Self, Address, Value));
  Result := WritePhyRegisterCommon(Address, Value);
end;

function TRtsxPcr.ReadPhyRegisterCommon(Address: Byte; out Value: Word): LongInt;
var
  Index: LongInt;
  Status, Low, High: Byte;
  Err: LongInt;
  Finished: Boolean;
begin
  Value := 0;
  WriteRegister(Phyaddr, $FF, Address);
  WriteRegister(Phyrwctl, $FF, $80);
  Finished := False;
  for Index := 0 to 100000 - 1 do
  begin
    Err := ReadRegister(Phyrwctl, Status);
    if Err < 0 then
      Exit(Err);
    if (Status and $80) = 0 then
    begin
      Finished := True;
      Break;
    end;
  end;
  if not Finished then
    Exit(-ErrorTimedOut);
  ReadRegister(Phydata0, Low);
  ReadRegister(Phydata1, High);
  Value := Low or (Word(High) shl 8);
  Result := 0;
end;

function TRtsxPcr.ReadPhyRegister(Address: Byte; out Value: Word): LongInt;
begin
  if Assigned(Ops.ReadPhy) then
    Exit(Ops.ReadPhy(Self, Address, Value));
  Result := ReadPhyRegisterCommon(Address, Value);
end;

function TRtsxPcr.UpdatePhy(Address: Byte; Mask, Append: Word): LongInt;
var
  Value: Word;
begin
  Result := ReadPhyRegister(Address, Value);
  if Result < 0 then
    Exit;
  Result := WritePhyRegister(Address, (Value and Mask) or Append);
end;

procedure TRtsxPcr.StopCommand;
begin
  if Assigned(Ops.StopCmd) then
  begin
    Ops.StopCmd(Self);
    Exit;
  end;
  WriteL(RtsxHcbctlr, StopCmd);
  WriteL(RtsxHdbctlr, StopDma);
  WriteRegister(Dmactl, $80, $80);
  WriteRegister(Rbctl, $80, $80);
end;

procedure TRtsxPcr.InitCmd;
begin
  Ci := 0;
end;

procedure TRtsxPcr.AddCmd(CommandType: Byte; RegisterAddress: Word; Mask, Data: Byte);
var
  Value: LongWord;
begin
  Value := LongWord(CommandType and $03) shl 30;
  Value := Value or (LongWord(RegisterAddress and $3FFF) shl 16);
  Value := Value or (LongWord(Mask) shl 8);
  Value := Value or Data;
  if Ci < (HostCmdsBufLen div 4) then
  begin
    { put_unaligned_le32. }
    HostCmdsPtr[Ci * 4] := Byte(Value);
    HostCmdsPtr[Ci * 4 + 1] := Byte(Value shr 8);
    HostCmdsPtr[Ci * 4 + 2] := Byte(Value shr 16);
    HostCmdsPtr[Ci * 4 + 3] := Byte(Value shr 24);
    Inc(Ci);
  end;
end;

procedure TRtsxPcr.WriteBe32(Register: Word; Value: LongWord);
begin
  AddCmd(WriteRegCmd, Register, $FF, Byte(Value shr 24));
  AddCmd(WriteRegCmd, Register + 1, $FF, Byte(Value shr 16));
  AddCmd(WriteRegCmd, Register + 2, $FF, Byte(Value shr 8));
  AddCmd(WriteRegCmd, Register + 3, $FF, Byte(Value));
end;

procedure TRtsxPcr.SendCmdNoWait;
var
  Value: LongWord;
begin
  Value := LongWord(1) shl 31;
  WriteL(RtsxHcbar, LongWord(HostCmdsAddr));
  Value := Value or (LongWord(Ci * 4) and $00FFFFFF);
  { Hardware Auto Response. }
  Value := Value or $40000000;
  WriteL(RtsxHcbctlr, Value);
end;

function TRtsxPcr.SendCmd(TimeoutMilliseconds: LongInt): LongInt;
var
  Value: LongWord;
  Deadline: QWord;
begin
  Result := 0;
  FDoneArmed := True;
  FDone := False;
  TransResult := TransNotReady;
  Value := LongWord(1) shl 31;
  WriteL(RtsxHcbar, LongWord(HostCmdsAddr));
  Value := Value or (LongWord(Ci * 4) and $00FFFFFF);
  { Hardware Auto Response. }
  Value := Value or $40000000;
  WriteL(RtsxHcbctlr, Value);
  { Wait for TRANS_OK_INT. }
  Deadline := GetTickCount64 + QWord(TimeoutMilliseconds);
  repeat
    ServiceInterrupt;
    if FDone then
      Break;
    if GetTickCount64 > Deadline then
    begin
      Result := -ErrorTimedOut;
      Break;
    end;
    if FInterrupt <> nil then
      FInterrupt.WaitFor(1)
    else
      Sleep(0);
  until False;
  if Result = 0 then
  begin
    if TransResult = TransResultFail then
      Result := -ErrorInvalidArgument
    else if TransResult = TransResultOk then
      Result := 0
    else if TransResult = TransNoDevice then
      Result := -ErrorNoDevice;
  end;
  FDoneArmed := False;
  if (Result < 0) and (Result <> -ErrorNoDevice) then
    StopCommand;
end;

function TRtsxPcr.GetCmdData: PByte;
begin
  Result := HostCmdsPtr;
end;

function TRtsxPcr.DmaTransfer(DeviceAddress: QWord; Bytes: LongWord; Read: Boolean;
  TimeoutMilliseconds: LongInt): LongInt;
var
  Value: LongWord;
  Direction: Byte;
  Entry: QWord;
  EntryFlags: Byte;
  Length: LongWord;
  Done: LongWord;
  Deadline: QWord;
begin
  if RemovePci then
    Exit(-ErrorNoDevice);
  if Bytes = 0 then
    Exit(-ErrorInvalidArgument);
  if Read then
    Direction := DeviceToHost
  else
    Direction := HostToDevice;
  Value := (LongWord(Direction and $01) shl 29) or TrigDma or AdmaMode;
  Sgi := 0;
  Done := 0;
  { rtsx_pci_add_sg_tbl for each segment. }
  while Done < Bytes do
  begin
    if Sgi >= RtsxMaximumSgEntries then
      Exit(-ErrorInvalidArgument);
    Length := Bytes - Done;
    if Length > RtsxSgEntryBytes then
      Length := RtsxSgEntryBytes;
    EntryFlags := RtsxSgValid or RtsxSgTransData;
    if Done + Length >= Bytes then
      EntryFlags := EntryFlags or RtsxSgEnd;
    if (DeviceId = RtsxPid5261) or (DeviceId = RtsxPid5228) then
    begin
      if Length > $FFFF then
        Entry := (QWord(DeviceAddress + Done) shl 32) or ((QWord(Length) and $FFFF) shl 16) or
          ((QWord(Length) shr 16) shl 6) or EntryFlags
      else
        Entry := (QWord(DeviceAddress + Done) shl 32) or (QWord(Length) shl 16) or EntryFlags;
    end
    else
      Entry := (QWord(DeviceAddress + Done) shl 32) or (QWord(Length) shl 12) or EntryFlags;
    { put_unaligned_le64. }
    Move(Entry, HostSgTblPtr[Sgi * 8], 8);
    Inc(Sgi);
    Inc(Done, Length);
  end;
  FDoneArmed := True;
  FDone := False;
  TransResult := TransNotReady;
  WriteL(RtsxHdbar, LongWord(HostSgTblAddr));
  WriteL(RtsxHdbctlr, Value);
  Result := 0;
  Deadline := GetTickCount64 + QWord(TimeoutMilliseconds);
  repeat
    ServiceInterrupt;
    if FDone then
      Break;
    if GetTickCount64 > Deadline then
    begin
      Result := -ErrorTimedOut;
      Break;
    end;
    if FInterrupt <> nil then
      FInterrupt.WaitFor(1)
    else
      Sleep(0);
  until False;
  if Result = 0 then
  begin
    if TransResult = TransResultFail then
    begin
      Result := RtsxIllegalSequence;
      if DmaErrorCount < RtsMaxTimesFreqReduction then
        Inc(DmaErrorCount);
    end
    else if TransResult = TransNoDevice then
      Result := -ErrorNoDevice;
  end;
  FDoneArmed := False;
  if (Result < 0) and (Result <> -ErrorNoDevice) then
    StopCommand;
end;

function TRtsxPcr.ReadPpbuf(Buffer: PByte; Length: LongInt): LongInt;
var
  Index, Item: LongInt;
  Register: Word;
  Pointer: PByte;
begin
  if Length > 512 then
    Length := 512;
  Pointer := Buffer;
  Register := PpbufBase2;
  for Index := 0 to Length div 256 - 1 do
  begin
    InitCmd;
    for Item := 0 to 255 do
    begin
      AddCmd(ReadRegCmd, Register, 0, 0);
      Inc(Register);
    end;
    Result := SendCmd(250);
    if Result < 0 then
      Exit;
    Move(GetCmdData^, Pointer^, 256);
    Inc(Pointer, 256);
  end;
  if Length mod 256 <> 0 then
  begin
    InitCmd;
    for Item := 0 to Length mod 256 - 1 do
    begin
      AddCmd(ReadRegCmd, Register, 0, 0);
      Inc(Register);
    end;
    Result := SendCmd(250);
    if Result < 0 then
      Exit;
  end;
  Move(GetCmdData^, Pointer^, Length mod 256);
  Result := 0;
end;

function TRtsxPcr.WritePpbuf(Buffer: PByte; Length: LongInt): LongInt;
var
  Index, Item: LongInt;
  Register: Word;
  Pointer: PByte;
begin
  if Length > 512 then
    Length := 512;
  Pointer := Buffer;
  Register := PpbufBase2;
  for Index := 0 to Length div 256 - 1 do
  begin
    InitCmd;
    for Item := 0 to 255 do
    begin
      AddCmd(WriteRegCmd, Register, $FF, Pointer^);
      Inc(Register);
      Inc(Pointer);
    end;
    Result := SendCmd(250);
    if Result < 0 then
      Exit;
  end;
  if Length mod 256 <> 0 then
  begin
    InitCmd;
    for Item := 0 to Length mod 256 - 1 do
    begin
      AddCmd(WriteRegCmd, Register, $FF, Pointer^);
      Inc(Register);
      Inc(Pointer);
    end;
    Result := SendCmd(250);
    if Result < 0 then
      Exit;
  end;
  Result := 0;
end;

{ rtsx_pci_set_pull_ctl. }
function SetPullCtl(Pcr: TRtsxPcr; Table: PLongWord): LongInt;
begin
  Pcr.InitCmd;
  while (Table^ and $FFFF0000) <> 0 do
  begin
    Pcr.AddCmd(WriteRegCmd, Word(Table^ shr 16), $FF, Byte(Table^));
    Inc(Table);
  end;
  Result := Pcr.SendCmd(100);
end;

function TRtsxPcr.CardPullCtlEnable(Card: LongInt): LongInt;
begin
  if Card = RtsxSdCard then
    Result := SetPullCtl(Self, SdPullCtlEnableTbl)
  else if Card = RtsxMsCard then
    Result := SetPullCtl(Self, MsPullCtlEnableTbl)
  else
    Result := -ErrorInvalidArgument;
end;

function TRtsxPcr.CardPullCtlDisable(Card: LongInt): LongInt;
begin
  if Card = RtsxSdCard then
    Result := SetPullCtl(Self, SdPullCtlDisableTbl)
  else if Card = RtsxMsCard then
    Result := SetPullCtl(Self, MsPullCtlDisableTbl)
  else
    Result := -ErrorInvalidArgument;
end;

{ rtsx_pci_enable_bus_int. }
procedure EnableBusInt(Pcr: TRtsxPcr);
begin
  Pcr.Bier := TransOkIntEn or TransFailIntEn or SdIntEn or Pcr.HwParam.InterruptEn;
  if Pcr.NumSlots > 1 then
    Pcr.Bier := Pcr.Bier or MsIntEn;
  { Enable Bus Interrupt. }
  Pcr.WriteL(RtsxBier, Pcr.Bier);
end;

function DoubleSscDepth(Depth: Byte): Byte;
begin
  if Depth > 1 then
    Result := Depth - 1
  else
    Result := Depth;
end;

function ReviseSscDepth(SscDepth, Divider: Byte): Byte;
begin
  if Divider > ClkDiv1 then
  begin
    if SscDepth > (Divider - 1) then
      SscDepth := SscDepth - (Divider - 1)
    else
      SscDepth := SscDepth4m;
  end;
  Result := SscDepth;
end;

function TRtsxPcr.SwitchClock(CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
  Vpclk: Boolean): LongInt;
const
  Depth: array[RtsxSscDepth4m..RtsxSscDepth250k] of Byte = (SscDepth4m, SscDepth2m, SscDepth1m,
    SscDepth500k, SscDepth250k);
var
  Clock: LongInt;
  N, ClockDivider, McuCount, Divider: Byte;
  DoubledClock: LongInt;
begin
  if Assigned(SwitchClockOfChip) then
    Exit(SwitchClockOfChip(Self, CardClock, SscDepth, InitialMode, DoubleClock, Vpclk));
  if InitialMode then
  begin
    { We use 250k(around) here, in initial stage. }
    ClockDivider := SdClkDivide128;
    CardClock := 30000000;
  end
  else
    ClockDivider := SdClkDivide0;
  Result := WriteRegister(SdCfg1, SdClkDivideMask, ClockDivider);
  if Result < 0 then
    Exit;
  { Reduce card clock by 20MHz each time a DMA transfer error occurs. }
  if (CardClock = UhsSdr104MaxDtr) and (DmaErrorCount <> 0) and (DeviceId = Rts5227DeviceId) then
    CardClock := UhsSdr104MaxDtr - (LongWord(DmaErrorCount) * 20000000);
  CardClock := CardClock div 1000000;
  Clock := CardClock;
  if (not InitialMode) and DoubleClock then
    Clock := CardClock * 2;
  if Clock = LongInt(CurClock) then
    Exit(0);
  if Assigned(Ops.ConvClkAndDivN) then
    N := Byte(Ops.ConvClkAndDivN(Clock, ClkToDivN))
  else
    N := Byte(Clock - 2);
  if (Clock <= 2) or (N > MaxDivNPcr) then
    Exit(-ErrorInvalidArgument);
  McuCount := Byte(125 div Clock + 3);
  if McuCount > 15 then
    McuCount := 15;
  { Make sure that the SSC clock div_n is not less than MIN_DIV_N_PCR. }
  Divider := ClkDiv1;
  while (N < MinDivNPcr) and (Divider < ClkDiv8) do
  begin
    if Assigned(Ops.ConvClkAndDivN) then
    begin
      DoubledClock := Ops.ConvClkAndDivN(N, DivNToClk) * 2;
      N := Byte(Ops.ConvClkAndDivN(DoubledClock, ClkToDivN));
    end
    else
      N := Byte((N + 2) * 2 - 2);
    Inc(Divider);
  end;
  SscDepth := Depth[SscDepth];
  if DoubleClock then
    SscDepth := DoubleSscDepth(SscDepth);
  SscDepth := ReviseSscDepth(SscDepth, Divider);
  InitCmd;
  AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, ClkLowFreq);
  AddCmd(WriteRegCmd, ClkDiv, $FF, (Divider shl 4) or McuCount);
  AddCmd(WriteRegCmd, SscCtl1, SscRstb, 0);
  AddCmd(WriteRegCmd, SscCtl2, SscDepthMask, SscDepth);
  AddCmd(WriteRegCmd, SscDivN0, $FF, N);
  AddCmd(WriteRegCmd, SscCtl1, SscRstb, SscRstb);
  if Vpclk then
  begin
    AddCmd(WriteRegCmd, SdVpclk0Ctl, PhaseNotReset, 0);
    AddCmd(WriteRegCmd, SdVpclk0Ctl, PhaseNotReset, PhaseNotReset);
  end;
  Result := SendCmd(2000);
  if Result < 0 then
    Exit;
  { Wait SSC clock stable. }
  Delay(SscClockStableWait);
  Result := WriteRegister(ClkCtl, ClkLowFreq, 0);
  if Result < 0 then
    Exit;
  CurClock := Clock;
  Result := 0;
end;

function TRtsxPcr.CardPowerOn(Card: LongInt): LongInt;
begin
  if Assigned(Ops.CardPowerOn) then
    Exit(Ops.CardPowerOn(Self, Card));
  Result := 0;
end;

function TRtsxPcr.CardPowerOff(Card: LongInt): LongInt;
begin
  if Assigned(Ops.CardPowerOff) then
    Exit(Ops.CardPowerOff(Self, Card));
  Result := 0;
end;

function TRtsxPcr.CardExclusiveCheck(Card: LongInt): LongInt;
const
  CdMask: array[RtsxSdCard..RtsxMsCard] of LongWord = (SdExist, MsExist);
begin
  if (Flags and PcrMsPmos) = 0 then
  begin
    { When using single PMOS, accessing card is not permitted if the
      existing card is not the designated one. }
    if (CardsPresent and not CdMask[Card]) <> 0 then
      Exit(-ErrorIo);
  end;
  Result := 0;
end;

function TRtsxPcr.SwitchOutputVoltage(Voltage: Byte): LongInt;
begin
  if Assigned(Ops.SwitchOutputVoltage) then
    Exit(Ops.SwitchOutputVoltage(Self, Voltage));
  Result := 0;
end;

function TRtsxPcr.CardExistNow: LongWord;
begin
  Result := ReadL(RtsxBipr);
  if Assigned(Ops.CdDeglitch) then
    Result := Ops.CdDeglitch(Self);
end;

procedure TRtsxPcr.CompleteUnfinishedTransfer;
begin
  if FDoneArmed then
    FDone := True;
  if not RemovePci then
    StopCommand;
end;

procedure TRtsxPcr.RunCardDetect;
var
  IrqStatus: LongWord;
  CardDetect, Inserted, Removed: LongWord;
begin
  FCardDetectDue := 0;
  CardDetect := 0;
  IrqStatus := ReadL(RtsxBipr);
  IrqStatus := IrqStatus and CardExist;
  Inserted := CardInserted and IrqStatus;
  Removed := CardRemoved;
  CardInserted := 0;
  CardRemoved := 0;
  if (Inserted <> 0) or (Removed <> 0) then
  begin
    if Assigned(Ops.CdDeglitch) then
      Inserted := Ops.CdDeglitch(Self);
    CardDetect := Inserted or Removed;
    CardsPresent := CardsPresent or Inserted;
    CardsPresent := CardsPresent and not Removed;
  end;
  if ((CardDetect and SdExist) <> 0) and Assigned(SdCardEvent) then
    SdCardEvent();
  if ((CardDetect and MsExist) <> 0) and Assigned(MsCardEvent) then
    MsCardEvent();
end;

{ rtsx_pci_process_ocp. }
procedure ProcessOcp(Pcr: TRtsxPcr);
begin
  if Assigned(Pcr.Ops.ProcessOcp) then
    Pcr.Ops.ProcessOcp(Pcr)
  else
  begin
    if not Pcr.Option.OcpEn then
      Exit;
    Pcr.GetOcpstat(Pcr.OcpStat);
    if (Pcr.OcpStat and (SdOcNow or SdOcEver)) <> 0 then
    begin
      Pcr.CardPowerOff(RtsxSdCard);
      Pcr.WriteRegister(CardOe, SdOutputEn, 0);
      Pcr.ClearOcpstat;
      Pcr.OcpStat := 0;
    end;
  end;
end;

function TRtsxPcr.Isr: Boolean;
var
  IntReg: LongWord;
begin
  IntReg := ReadL(RtsxBipr);
  { Clear interrupt flag. }
  WriteL(RtsxBipr, IntReg);
  if (IntReg and Bier) = 0 then
    Exit(False);
  if IntReg = $FFFFFFFF then
    Exit(True);
  IntReg := IntReg and (Bier or $7FFFFF);
  if ((IntReg and SdOcInt) <> 0) or (((IntReg and SdOvpInt) <> 0) and (DeviceId = RtsxPid5264)) then
  begin
    { rtsx_pci_process_ocp_interrupt. }
    if Option.OcpEn then
      ProcessOcp(Self);
  end;
  if (IntReg and SdInt) <> 0 then
  begin
    if (IntReg and SdExist) <> 0 then
      CardInserted := CardInserted or SdExist
    else
    begin
      CardRemoved := CardRemoved or SdExist;
      CardInserted := CardInserted and not SdExist;
    end;
    if (DeviceId = RtsxPid5261) or (DeviceId = RtsxPid5264) then
    begin
      WriteRegister(Rts5261FwStatus, Rts5261ExpressLinkFailMask, 0);
      ExtraCaps := ExtraCaps or ExtraCapsSdExpress;
    end;
    DmaErrorCount := 0;
  end;
  if (IntReg and MsInt) <> 0 then
  begin
    if (IntReg and MsExist) <> 0 then
      CardInserted := CardInserted or MsExist
    else
    begin
      CardRemoved := CardRemoved or MsExist;
      CardInserted := CardInserted and not MsExist;
    end;
  end;
  if (IntReg and (NeedCompleteInt or DelinkInt)) <> 0 then
  begin
    if (IntReg and (TransFailInt or DelinkInt)) <> 0 then
    begin
      TransResult := TransResultFail;
      if FDoneArmed then
        FDone := True;
    end
    else if (IntReg and TransOkInt) <> 0 then
    begin
      TransResult := TransResultOk;
      if FDoneArmed then
        FDone := True;
    end;
  end;
  if ((CardInserted <> 0) or (CardRemoved <> 0)) and ((IntReg and SdOcInt) = 0) then
    FCardDetectDue := GetTickCount64 + 200;
  Result := True;
end;

procedure TRtsxPcr.ServiceInterrupt;
var
  Count: QWord;
begin
  if FInterrupt = nil then
    Exit;
  if (FInterrupt.Take(Count) = ErrorNone) and (Count > 0) then
  begin
    Isr;
    if not MsiEn then
      FInterrupt.Acknowledge;
  end;
end;

{ rtsx_base_force_power_down. }
procedure BaseForcePowerDown(Pcr: TRtsxPcr);
begin
  { Set relink_time to 0. }
  Pcr.WriteRegister(AutoloadCfgBase + 1, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 2, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 3, RelinkTimeMask, 0);
  Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, D3DelinkModeEn);
  Pcr.WriteRegister(Fpdctl, AllPowerDown, AllPowerDown);
end;

procedure TRtsxPcr.PowerOff(PmState: Byte; Runtime: Boolean);
begin
  if Assigned(Ops.TurnOffLed) then
    Ops.TurnOffLed(Self);
  WriteL(RtsxBier, 0);
  Bier := 0;
  WriteRegister(Petxcfg, $08, $08);
  WriteRegister(HostSleepState, $03, PmState);
  if Assigned(Ops.ForcePowerDown) then
    Ops.ForcePowerDown(Self, PmState, Runtime)
  else
    BaseForcePowerDown(Self);
end;

procedure TRtsxPcr.EnableOcp;
var
  Value: Byte;
begin
  Value := SdOcpIntEn or SdDetectEn;
  if Assigned(Ops.EnableOcp) then
    Ops.EnableOcp(Self)
  else
  begin
    WriteRegister(Fpdctl, OcPowerDown, 0);
    WriteRegister(RegOcpctl, $FF, Value);
  end;
end;

procedure TRtsxPcr.DisableOcp;
var
  Mask: Byte;
begin
  Mask := SdOcpIntEn or SdDetectEn;
  if Assigned(Ops.DisableOcp) then
    Ops.DisableOcp(Self)
  else
  begin
    WriteRegister(RegOcpctl, Mask, 0);
    WriteRegister(Fpdctl, OcPowerDown, OcPowerDown);
  end;
end;

procedure TRtsxPcr.InitOcp;
var
  Value: Byte;
begin
  if Assigned(Ops.InitOcp) then
    Ops.InitOcp(Self)
  else if Option.OcpEn then
  begin
    Value := Option.Sd800mAOcpThd;
    WriteRegister(Fpdctl, OcPowerDown, 0);
    WriteRegister(RegOcppara1, SdOcpTimeMask, SdOcpTime800);
    WriteRegister(RegOcppara2, SdOcpThdMask, Value);
    WriteRegister(RegOcpglitch, SdOcpGlitchMask, HwParam.OcpGlitch);
    EnableOcp;
  end;
end;

function TRtsxPcr.GetOcpstat(out Value: Byte): LongInt;
begin
  if Assigned(Ops.GetOcpstat) then
    Result := Ops.GetOcpstat(Self, Value)
  else
    Result := ReadRegister(RegOcpstat, Value);
end;

procedure TRtsxPcr.ClearOcpstat;
var
  Mask, Value: Byte;
begin
  if Assigned(Ops.ClearOcpstat) then
    Ops.ClearOcpstat(Self)
  else
  begin
    Mask := SdOcpIntClr or SdOcClr;
    Value := SdOcpIntClr or SdOcClr;
    WriteRegister(RegOcpctl, Mask, Value);
    Delay(100);
    WriteRegister(RegOcpctl, Mask, 0);
  end;
end;

procedure TRtsxPcr.EnableOobsPolling;
var
  Value: Word;
begin
  if (DeviceId <> RtsxPid525A) and (DeviceId <> RtsxPid5260) and (DeviceId <> RtsxPid5264) then
  begin
    ReadPhyRegister($01, Value);
    Value := Value or (1 shl 9);
    WritePhyRegister($01, Value);
  end;
  WriteRegister(RegCfgOobsOffTimer, $FF, $32);
  WriteRegister(RegCfgOobsOnTimer, $FF, $05);
  WriteRegister(RegCfgVcmOnTimer, $FF, $83);
  WriteRegister(RegCfgOobsPolling, $FF, $DE);
end;

procedure TRtsxPcr.DisableOobsPolling;
var
  Value: Word;
begin
  if (DeviceId <> RtsxPid525A) and (DeviceId <> RtsxPid5260) and (DeviceId <> RtsxPid5264) then
  begin
    ReadPhyRegister($01, Value);
    Value := Value and not (1 shl 9);
    WritePhyRegister($01, Value);
  end;
  WriteRegister(RegCfgVcmOnTimer, $FF, $03);
  WriteRegister(RegCfgOobsPolling, $FF, $00);
end;

function TRtsxPcr.InitHw: LongInt;
begin
  if DeviceId = RtsxPid5228 then
    WriteRegister(Rts5228Ldo1Cfg1, Rts5228Ldo1SrTimeMask, Rts5228Ldo1Sr05);
  WriteL(RtsxHcbar, LongWord(HostCmdsAddr));
  EnableBusInt(Self);
  { Power on SSC. }
  if (DeviceId = RtsxPid5261) or (DeviceId = RtsxPid5264) then
  begin
    { Gating real mcu clock. }
    Result := WriteRegister(Rts5261FwCfg1, Rts5261McuClockGating, 0);
    if Result < 0 then
      Exit;
    Result := WriteRegister(Rts5261RegFpdctl, SscPowerDown, 0);
  end
  else
    Result := WriteRegister(Fpdctl, SscPowerDown, 0);
  if Result < 0 then
    Exit;
  { Wait SSC power stable. }
  Delay(200);
  DisableAspm;
  if Assigned(Ops.OptimizePhy) then
  begin
    Result := Ops.OptimizePhy(Self);
    if Result < 0 then
      Exit;
  end;
  InitCmd;
  { Set mcu_cnt to 7 to ensure data can be sampled properly. }
  AddCmd(WriteRegCmd, ClkDiv, $07, $07);
  AddCmd(WriteRegCmd, HostSleepState, $03, $00);
  { Disable card clock. }
  AddCmd(WriteRegCmd, CardClkEn, $1E, 0);
  { Reset delink mode. }
  AddCmd(WriteRegCmd, ChangeLinkState, $0A, 0);
  { Card driving select. }
  AddCmd(WriteRegCmd, CardDriveSel, $FF, CardDriveSelect);
  { Enable SSC Clock. }
  AddCmd(WriteRegCmd, SscCtl1, $FF, Ssc8xEn or SscSel4m);
  if DeviceId = RtsxPid5261 then
    AddCmd(WriteRegCmd, SscCtl2, $FF, Rts5261SscDepth2m)
  else if DeviceId = RtsxPid5228 then
    AddCmd(WriteRegCmd, SscCtl2, $FF, Rts5228SscDepth2m)
  else if (DeviceId = RtsxPid5264) and (IcVersion = Rts5264IcVerA) then
    AddCmd(WriteRegCmd, SscCtl1, SscRstb, 0)
  else if DeviceId = RtsxPid5264 then
    AddCmd(WriteRegCmd, SscCtl2, $FF, Rts5264SscDepth2m)
  else
    AddCmd(WriteRegCmd, SscCtl2, $FF, $12);
  { Disable cd_pwr_save. }
  AddCmd(WriteRegCmd, ChangeLinkState, $16, $10);
  { Clear Link Ready Interrupt. }
  AddCmd(WriteRegCmd, Irqstat0, LinkRdyInt, LinkRdyInt);
  { Enlarge the estimation window of PERST# glitch to reduce the chance
    of invalid card interrupt. }
  AddCmd(WriteRegCmd, PerstGlitchWidth, $FF, $80);
  { Update RC oscillator to 400k (bit 0 F_HIGH: 1 2M, 0 400k). }
  AddCmd(WriteRegCmd, Rcctl, $01, $00);
  { Set interrupt write clear (bit 1 U_elbi_if_rd_clr_en: 0, the ELBI
    interrupt flags only write clear). }
  AddCmd(WriteRegCmd, NftsTxCtrl, $02, 0);
  Result := SendCmd(100);
  if Result < 0 then
    Exit;
  case DeviceId of
    RtsxPid5250, RtsxPid524A, RtsxPid525A, RtsxPid5260, RtsxPid5261, RtsxPid5228, RtsxPid5264:
      WriteRegister(PmClkForceCtl, 1, 1);
  end;
  { init ocp. }
  InitOcp;
  { Enable clk_request_n to enable clock power management. }
  PcieCapabilityClearAndSetWord(PciExpressLinkControl, 0, PciExpressLinkControlClockRequest);
  { Enter L1 when host tx idle. }
  WriteConfigByte($70F, $5B);
  if Assigned(Ops.ExtraInitHw) then
  begin
    Result := Ops.ExtraInitHw(Self);
    if Result < 0 then
      Exit;
  end;
  if AspmMode = AspmModeReg then
    WriteRegister(AspmForceCtl, $30, $30);
  { No CD interrupt if probing driver with card inserted, so
    card_exist is set here. }
  if Assigned(Ops.CdDeglitch) then
    CardsPresent := Ops.CdDeglitch(Self)
  else
    CardsPresent := ReadL(RtsxBipr) and CardExist;
  Result := 0;
end;

function TRtsxPcr.InitChip(InitParams: TRtsxInitParams): LongInt;
var
  L1ss: LongWord;
  LongValue: LongWord;
  ConfigValue: Word;
  Value: Byte;
begin
  InitParams(Self);
  if AspmMode = AspmModeCfg then
  begin
    PcieCapabilityReadWord(PciExpressLinkControl, ConfigValue);
    AspmEnabled := (ConfigValue and PciExpressLinkControlAspmL1) <> 0;
  end
  else if AspmMode = AspmModeReg then
  begin
    ReadRegister(AspmForceCtl, Value);
    AspmEnabled := not (((Value and ForceAspmCtl0) <> 0) and ((Value and ForceAspmCtl1) <> 0));
  end;
  L1ss := FBus.FindExtendedCapability(PciExtendedCapabilityL1ss);
  if L1ss <> 0 then
  begin
    ReadConfigDword(L1ss + PciL1ssControl1, LongValue);
    if (LongValue and PciL1ssControl1AspmL11) <> 0 then
      SetDevFlag(AspmL11En)
    else
      ClearDevFlag(AspmL11En);
    if (LongValue and PciL1ssControl1AspmL12) <> 0 then
      SetDevFlag(AspmL12En)
    else
      ClearDevFlag(AspmL12En);
    if (LongValue and PciL1ssControl1PciPmL11) <> 0 then
      SetDevFlag(PmL11En)
    else
      ClearDevFlag(PmL11En);
    if (LongValue and PciL1ssControl1PciPmL12) <> 0 then
      SetDevFlag(PmL12En)
    else
      ClearDevFlag(PmL12En);
    PcieCapabilityReadWord(PciExpressDeviceControl2, ConfigValue);
    if (ConfigValue and PciExpressDeviceControl2Ltr) <> 0 then
    begin
      Option.LtrEnabled := True;
      Option.LtrActive := True;
    end
    else
      Option.LtrEnabled := False;
    Option.ForceClkreq0 := not CheckDevFlag(AspmL11En or AspmL12En or PmL11En or PmL12En);
  end
  else
  begin
    Option.LtrEnabled := False;
    Option.ForceClkreq0 := True;
  end;
  if Assigned(Ops.FetchVendorSettings) then
    Ops.FetchVendorSettings(Self);
  State := PdevStatIdle;
  Result := InitHw;
end;

function TRtsxPcr.Resume: LongInt;
begin
  Result := WriteRegister(HostSleepState, $03, $00);
  if Result <> 0 then
    Exit;
  Result := InitHw;
end;

procedure TRtsxPcr.MarkBusy;
begin
  FIdleDue := GetTickCount64 + 200;
end;

procedure TRtsxPcr.RunIdle;
begin
  FIdleDue := 0;
  if RemovePci or (State = PdevStatIdle) then
    Exit;
  RuntimeIdle;
end;

procedure TRtsxPcr.RuntimeIdle;
var
  Latency: LongWord;
begin
  State := PdevStatIdle;
  if Assigned(Ops.DisableAutoBlink) then
    Ops.DisableAutoBlink(Self);
  if Assigned(Ops.TurnOffLed) then
    Ops.TurnOffLed(Self);
  { rtsx_comm_pm_power_saving. }
  if Option.LtrEnabled then
  begin
    Latency := Option.LtrL1offLatency;
    if CheckDevFlag(L1SnoozeTestEn) then
      Delay(Option.L1SnoozeDelay * 1000);
    SetLtrLatency(Latency);
  end;
  if CheckDevFlag(LtrL1ssPwrGateEn) and Assigned(Ops.SetL1offCfgSubD0) then
    Ops.SetL1offCfgSubD0(Self, 0);
  EnableAspm;
end;

end.
