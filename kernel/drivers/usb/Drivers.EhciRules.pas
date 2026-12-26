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
  EHCI's rules that need no hardware (Linux 7.3.7: include/linux/usb/
  ehci_def.h, drivers/usb/host/ehci.h, ehci-hcd.c's tuning values,
  ehci-q.c's qtd_fill and qh_make, ehci-sched.c's interrupt scheduling
  and transaction translator budget, ehci-hub.c's port hand-off to a
  companion controller, drivers/usb/core/hcd.c's usb_calc_bus_time and
  urb.c's interval rounding):
  - the register map and bits;
  - a qTD's buffer pointers and token for a piece of a transfer whose
    bytes lie in 4 KiB pages (qtd_fill: one buffer pointer a page, the
    first maybe at an offset, 16 to 20 KiB a qTD, a piece that is not
    the last a whole number of packets);
  - a queue head's endpoint characteristics and capabilities (qh_make:
    speed, packet size, NAK reload 4 at high speed and 0 through a
    transaction translator, the control endpoint flag and toggle from
    the qTD for control endpoints below high speed, one transaction a
    microframe, the TT's hub address and port);
  - an interrupt endpoint's periodic shape (qh_make: bus time in
    microseconds at high speed and on the TT's bus, the gap between
    start and complete splits, the period and the period bandwidth is
    reserved over) and its place in the schedule (qh_schedule's search
    with check_intr_schedule, check_period and, as
    CONFIG_USB_EHCI_TT_NEWSCHED has it by default, tt_available over
    compute_tt_budget's carried-over microframes);
  - what a root port's status says to do: hand a low speed device to
    the companion before the reset, a full speed one after it (the port
    did not enable: check_reset_complete), or keep a high speed one.

  Plain Pascal: the host test (tools/UsbDescriptorTest) runs it.
}
unit Drivers.EhciRules;

{$mode objfpc}

interface

const
  { Capability registers (EHCI 2.2). }
  EhciCapabilityLength = $00;
  EhciInterfaceVersion = $02;
  EhciStructuralParameters = $04;
  EhciCapabilityParameters = $08;

  { Operational registers (EHCI 2.3). }
  EhciCommand = $00;
  EhciStatus = $04;
  EhciInterruptEnable = $08;
  EhciFrameIndex = $0C;
  EhciSegment = $10;
  EhciFrameList = $14;
  EhciAsyncNext = $18;
  EhciConfiguredFlag = $40;
  EhciPortStatusBase = $44;

  { HCSPARAMS. }
  HcsPortPowerControl = LongWord(1) shl 4;
  HcsPortRouting = LongWord(1) shl 7;

  { HCCPARAMS. }
  Hcc64BitAddress = LongWord(1);
  HccProgrammableFrameList = LongWord(1) shl 1;
  HccCanPark = LongWord(1) shl 2;
  HccIsochronousCache = LongWord(1) shl 7;
  HccPerPortChangeEvent = LongWord(1) shl 18;

  { USBCMD. }
  CmdRun = LongWord(1) shl 0;
  CmdReset = LongWord(1) shl 1;
  CmdPeriodicEnable = LongWord(1) shl 4;
  CmdAsyncEnable = LongWord(1) shl 5;
  CmdAsyncAdvanceDoorbell = LongWord(1) shl 6;
  CmdLightReset = LongWord(1) shl 7;
  CmdPark = LongWord(1) shl 11;
  CmdPerPortChangeEnable = LongWord(1) shl 15;

  { USBSTS. }
  StsInterrupt = LongWord(1) shl 0;
  StsError = LongWord(1) shl 1;
  StsPortChange = LongWord(1) shl 2;
  StsFrameListRollover = LongWord(1) shl 3;
  StsFatal = LongWord(1) shl 4;
  StsAsyncAdvance = LongWord(1) shl 5;
  StsHalted = LongWord(1) shl 12;
  StsReclamation = LongWord(1) shl 13;
  StsPeriodicStatus = LongWord(1) shl 14;
  StsAsyncStatus = LongWord(1) shl 15;
  { ehci-hcd.c's INTR_MASK. }
  EhciInterruptMask = StsAsyncAdvance or StsFatal or StsPortChange or StsError or StsInterrupt;

  FlagConfigured = LongWord(1);

  { PORTSC. }
  PortConnect = LongWord(1) shl 0;
  PortConnectChange = LongWord(1) shl 1;
  PortEnable = LongWord(1) shl 2;
  PortEnableChange = LongWord(1) shl 3;
  PortOverCurrent = LongWord(1) shl 4;
  PortOverCurrentChange = LongWord(1) shl 5;
  PortResume = LongWord(1) shl 6;
  PortSuspend = LongWord(1) shl 7;
  PortReset = LongWord(1) shl 8;
  PortLineStatusMask = LongWord(3) shl 10;
  PortPower = LongWord(1) shl 12;
  PortOwner = LongWord(1) shl 13;
  PortWakeConnect = LongWord(1) shl 20;
  PortWakeDisconnect = LongWord(1) shl 21;
  PortWakeOverCurrent = LongWord(1) shl 22;
  { Written 1 to clear (PORT_RWC_BITS). }
  PortWriteClearBits = PortConnectChange or PortEnableChange or PortOverCurrentChange;

  { The legacy support extended capability (EHCI 2.1.7, pci-quirks.c). }
  LegacySupportCapability = 1;
  LegacyBiosOwned = LongWord(1) shl 16;
  LegacyOsOwned = LongWord(1) shl 24;
  LegacyControlStatus = 4;

  { Link pointers (EHCI 3.1). }
  EhciListEnd = LongWord(1);
  EhciTypeItd = LongWord(0) shl 1;
  EhciTypeQh = LongWord(1) shl 1;
  EhciTypeSitd = LongWord(2) shl 1;

  { qTD tokens (EHCI 3.5.3). }
  QtdToggle = LongWord(1) shl 31;
  QtdInterruptOnComplete = LongWord(1) shl 15;
  QtdActive = LongWord(1) shl 7;
  QtdHalted = LongWord(1) shl 6;
  QtdDataBufferError = LongWord(1) shl 5;
  QtdBabble = LongWord(1) shl 4;
  QtdTransactionError = LongWord(1) shl 3;
  QtdMissedMicroframe = LongWord(1) shl 2;
  QtdSplitState = LongWord(1) shl 1;
  QtdPing = LongWord(1) shl 0;
  PidOut = 0;
  PidIn = 1;
  PidSetup = 2;

  { Queue head characteristics (EHCI 3.6.2). }
  QhControlEndpoint = LongWord(1) shl 27;
  QhHead = LongWord(1) shl 15;
  QhToggleControl = LongWord(1) shl 14;
  QhHighSpeed = LongWord(2) shl 12;
  QhLowSpeed = LongWord(1) shl 12;
  QhSMask = LongWord($FF);
  QhCMask = LongWord($FF00);

  { ehci-hcd.c's tuning. }
  TuneErrorCount = 3;
  TuneNakReloadHighSpeed = 4;
  TuneNakReloadTranslator = 0;
  TuneMultiplierHighSpeed = 1;
  TuneMultiplierTranslator = 1;
  { A 512-frame schedule where the size can be chosen. }
  TuneFrameListSize = 1;
  DefaultFrameListSize = 1024;
  { 80% of a microframe for periodic transfers (USB 2.0). }
  MicroframePeriodicMaximum = 100;
  { ehci.h's bandwidth tables: 64 microframes, 8 frames. }
  BandwidthSize = 64;
  BandwidthFrames = BandwidthSize shr 3;
  NoFrame = 29999;

  { Transfer kinds (usb_pipetype). }
  EhciControl = 0;
  EhciBulk = 1;
  EhciInterrupt = 2;

type
  { The hardware part of a qTD (EHCI 3.5), as qtd_fill fills it. }
  TEhciQtdFields = record
    Token: LongWord;
    Buffers: array[0..4] of LongWord;
    BuffersHigh: array[0..4] of LongWord;
  end;

  { The bus addresses of the 4 KiB pages a transfer's bytes lie in, in
    order (its bounce pages). }
  TEhciPageList = array of QWord;

  { An interrupt endpoint's periodic schedule (ehci_per_sched). }
  TEhciPeriodicShape = record
    { High speed bus time (start split, or the whole transaction) and
      complete split time, microseconds; the TT's bus time. }
    Usecs: LongWord;
    CompleteUsecs: LongWord;
    TranslatorUsecs: LongWord;
    { Microframes between start and complete splits (gap_uf). }
    GapMicroframes: LongWord;
    { Its period in frames (0: every microframe), and the period its
      bandwidth is reserved over, in frames and microframes. }
    Period: LongWord;
    BandwidthPeriod: LongWord;
    BandwidthMicroperiod: LongWord;
    { Where it went: its phase (frame), the phase in the bandwidth
      table, the microframe, its S-mask and C-mask (cs_mask). }
    Phase: LongWord;
    BandwidthPhase: LongWord;
    PhaseMicroframe: LongWord;
    Masks: LongWord;
  end;

  TEhciBandwidth = array[0..BandwidthSize - 1] of LongWord;
  TEhciTranslatorBandwidth = array[0..BandwidthFrames - 1] of LongWord;
  TEhciBudget = array[0..BandwidthSize - 1] of LongWord;

  { What to do with a root port's device. }
  TEhciPortDecision = (EhciPortKeep, EhciPortToCompanion, EhciPortEmpty);

{ qtd_fill: the qTD's buffers for Length bytes from byte Offset of the
  pages, Token (its other fields; the length goes in bits 16-30) and
  the endpoint's packet size. Returns the bytes it covers (all of
  Length, or less: a whole number of packets). }
function EhciFillQtd(out Qtd: TEhciQtdFields; const Pages: array of QWord; Offset, Length, Token,
  MaximumPacket: LongWord): LongWord;
{ The token a transfer's qTDs start from (qh_urb_transaction): active,
  three error retries, PID. }
function EhciQtdToken(Pid: LongWord): LongWord;
{ qh_make's characteristics (Info1) and capabilities (Info2) for the
  endpoint Endpoint of the device at Address of speed Speed (Drivers.
  UsbTopology's), of kind Kind, with wMaxPacketSize RawMaximumPacket
  (bits 11-12 the extra transactions of a high speed interrupt
  endpoint); TranslatorHub and TranslatorPort name the TT of a low or
  full speed device (0: none, a root port's integrated TT). False for a
  packet size above 1024 or an unknown speed. }
function EhciQueueHeadInfo(Speed, Address, Endpoint, Kind, RawMaximumPacket, TranslatorHub,
  TranslatorPort: LongWord; out Info1, Info2: LongWord): Boolean;
{ usb_calc_bus_time, nanoseconds; NS_TO_US; HS_USECS. }
function UsbBusTimeNanoseconds(Speed: LongWord; IsInput, IsIsochronous: Boolean; Bytes: LongWord): LongWord;
function NanosecondsToMicroseconds(Nanoseconds: LongWord): LongWord;
function HighSpeedMicroseconds(Bytes: LongWord): LongWord;
{ The interval usb_submit_urb gives an interrupt endpoint of bInterval
  Interval: microframes at high speed (2^(Interval-1), at most 8192),
  frames below (at most 255, rounded down to a power of two, at most
  128). 0 for a bInterval the core refuses. }
function UsbInterruptUrbInterval(Speed: LongWord; Interval: Byte): LongWord;
{ qh_make's interrupt part: the shape of an interrupt endpoint of speed
  Speed, direction IsInput, wMaxPacketSize RawMaximumPacket, bInterval
  Interval, URB interval UrbInterval (UsbInterruptUrbInterval's) and
  TT think time ThinkTime (nanoseconds), on a schedule of FrameListSize
  frames. }
procedure EhciInterruptShape(Speed: LongWord; IsInput: Boolean; RawMaximumPacket: Word; Interval: Byte;
  UrbInterval, ThinkTime, FrameListSize: LongWord; out Shape: TEhciPeriodicShape);
{ compute_tt_budget's contribution of one endpoint on the TT. }
procedure AddToTranslatorBudget(var Budget: TEhciBudget; const Shape: TEhciPeriodicShape);
{ qh_schedule's search for an interrupt endpoint (Shape filled by
  EhciInterruptShape) over the controller's microframe bandwidth, and
  for one behind a TT that TT's frame bandwidth and budget (Budget,
  from AddToTranslatorBudget of the TT's other endpoints). RandomFrame
  is the controller's counter (random_frame). Sets Shape's phase and
  masks; False if no slot has room (-ENOSPC). }
function EhciScheduleInterrupt(var Shape: TEhciPeriodicShape; const Bandwidth: TEhciBandwidth;
  const TranslatorBandwidth: TEhciTranslatorBandwidth; const Budget: TEhciBudget; HasTranslator: Boolean;
  var RandomFrame: LongWord): Boolean;
{ tt_available (CONFIG_USB_EHCI_TT_NEWSCHED): whether the TT's frames
  of Shape's bandwidth period from Frame have room for its TT time
  starting in Microframe, over the TT's frame bandwidth and budget.
  Interrupt and isochronous endpoints share it. }
function EhciTranslatorAvailable(const Shape: TEhciPeriodicShape; const TranslatorBandwidth: TEhciTranslatorBandwidth;
  const Budget: TEhciBudget; Frame, Microframe: LongWord): Boolean;
{ check_period: room in every Microperiod'th microframe from Microframe
  of Frame for Usecs more (80% of a microframe for periodic transfers). }
function EhciCheckPeriod(const Bandwidth: TEhciBandwidth; Frame, Microframe, Microperiod, Usecs: LongWord): Boolean;
{ reserve_release_intr_bandwidth: Sign 1 reserves, -1 gives back. }
procedure EhciReserveInterrupt(const Shape: TEhciPeriodicShape; var Bandwidth: TEhciBandwidth;
  var TranslatorBandwidth: TEhciTranslatorBandwidth; Sign: Integer);
{ qtd_copy_status: a halted qTD's token that means a stall (-EPIPE: the
  error counter not run out, no babble, no missed microframe of an IN),
  not an error. }
function EhciHaltIsStall(Token: LongWord): Boolean;
{ usb_hub_clear_tt_buffer's wValue for the endpoint (devinfo): its
  number, the device's address, control or bulk, IN. }
function EhciClearTranslatorInfo(DeviceAddress, EndpointNumber: LongWord; IsControl, IsInput: Boolean): Word;
{ The root port's status before its reset (ehci_hub_control's
  SetPortFeature RESET): a low speed device (line status K, not enabled)
  goes to the companion; and after it (check_reset_complete): not
  enabled means a full speed device, for the companion. }
function EhciPortBeforeReset(Status: LongWord): TEhciPortDecision;
function EhciPortAfterReset(Status: LongWord): TEhciPortDecision;

implementation

uses
  Runtime.Memory;

function EhciFillQtd(out Qtd: TEhciQtdFields; const Pages: array of QWord; Offset, Length, Token,
  MaximumPacket: LongWord): LongWord;
var
  Count: LongWord;
  Page: LongWord;
  Address: QWord;
  Index: Integer;
begin
  ZeroMemory(@Qtd, SizeOf(Qtd));
  Count := 0;
  if Length > 0 then
  begin
    Page := Offset shr 12;
    Address := Pages[Page] + (Offset and $FFF);
    Qtd.Buffers[0] := LongWord(Address);
    Qtd.BuffersHigh[0] := LongWord(Address shr 32);
    { The rest of that page. }
    Count := $1000 - (Offset and $FFF);
    if Length < Count then
      Count := Length
    else
    begin
      { From 16 KiB to 20 KiB a qTD (best alignment). }
      Index := 1;
      while (Count < Length) and (Index < 5) do
      begin
        Inc(Page);
        Address := Pages[Page];
        Qtd.Buffers[Index] := LongWord(Address);
        Qtd.BuffersHigh[Index] := LongWord(Address shr 32);
        if Count + $1000 < Length then
          Count := Count + $1000
        else
          Count := Length;
        Inc(Index);
      end;
      { Short packets may only end transfers. }
      if (Count <> Length) and (MaximumPacket > 0) then
        Count := Count - (Count mod MaximumPacket);
    end;
  end;
  Qtd.Token := (Count shl 16) or Token;
  Result := Count;
end;

function EhciQtdToken(Pid: LongWord): LongWord;
begin
  Result := QtdActive or (LongWord(TuneErrorCount) shl 10) or (Pid shl 8);
end;

const
  SpeedFull = 1;
  SpeedLow = 2;
  SpeedHigh = 3;

function EhciQueueHeadInfo(Speed, Address, Endpoint, Kind, RawMaximumPacket, TranslatorHub,
  TranslatorPort: LongWord; out Info1, Info2: LongWord): Boolean;
var
  MaximumPacket: LongWord;
  Multiplier: LongWord;
begin
  Info1 := (Endpoint shl 8) or Address;
  Info2 := 0;
  MaximumPacket := RawMaximumPacket and $7FF;
  Multiplier := ((RawMaximumPacket shr 11) and 3) + 1;
  { 1024 is the hardware's ceiling. }
  if MaximumPacket > 1024 then
    Exit(False);
  Result := True;
  case Speed of
    SpeedLow, SpeedFull:
      begin
        if Speed = SpeedLow then
          Info1 := Info1 or QhLowSpeed;
        if Kind <> EhciInterrupt then
          Info1 := Info1 or (LongWord(TuneNakReloadTranslator) shl 28);
        if Kind = EhciControl then
          Info1 := Info1 or QhControlEndpoint or QhToggleControl;
        Info1 := Info1 or (MaximumPacket shl 16);
        Info2 := Info2 or (LongWord(TuneMultiplierTranslator) shl 30);
        Info2 := Info2 or (TranslatorPort shl 23);
        Info2 := Info2 or (TranslatorHub shl 16);
      end;
    SpeedHigh:
      begin
        Info1 := Info1 or QhHighSpeed;
        case Kind of
          EhciControl:
            begin
              Info1 := Info1 or (LongWord(TuneNakReloadHighSpeed) shl 28) or (LongWord(64) shl 16) or
                QhToggleControl;
              Info2 := Info2 or (LongWord(TuneMultiplierHighSpeed) shl 30);
            end;
          EhciBulk:
            begin
              Info1 := Info1 or (LongWord(TuneNakReloadHighSpeed) shl 28) or (MaximumPacket shl 16);
              Info2 := Info2 or (LongWord(TuneMultiplierHighSpeed) shl 30);
            end;
        else
          begin
            Info1 := Info1 or (MaximumPacket shl 16);
            Info2 := Info2 or (Multiplier shl 30);
          end;
        end;
      end;
  else
    Result := False;
  end;
end;

function BitTime(Bytes: LongWord): QWord;
begin
  Result := QWord(7) * 8 * Bytes div 6;
end;

function UsbBusTimeNanoseconds(Speed: LongWord; IsInput, IsIsochronous: Boolean; Bytes: LongWord): LongWord;
const
  HostDelay = 1000;
  HubLowSpeedSetup = 333;
  Usb2HostDelay = 5;
var
  Time: QWord;
begin
  case Speed of
    SpeedLow:
      if IsInput then
      begin
        Time := (67667 * (31 + 10 * BitTime(Bytes))) div 1000;
        Result := 64060 + 2 * HubLowSpeedSetup + HostDelay + Time;
      end
      else
      begin
        Time := (66700 * (31 + 10 * BitTime(Bytes))) div 1000;
        Result := 64107 + 2 * HubLowSpeedSetup + HostDelay + Time;
      end;
    SpeedFull:
      begin
        Time := (8354 * (31 + 10 * BitTime(Bytes))) div 1000;
        if IsIsochronous then
        begin
          if IsInput then
            Result := 7268 + HostDelay + Time
          else
            Result := 6265 + HostDelay + Time;
        end
        else
          Result := 9107 + HostDelay + Time;
      end;
    SpeedHigh:
      if IsIsochronous then
        Result := ((38 * 8 * 2083) + (2083 * (3 + BitTime(Bytes)))) div 1000 + Usb2HostDelay
      else
        Result := ((55 * 8 * 2083) + (2083 * (3 + BitTime(Bytes)))) div 1000 + Usb2HostDelay;
  else
    Result := 0;
  end;
end;

function NanosecondsToMicroseconds(Nanoseconds: LongWord): LongWord;
begin
  Result := (Nanoseconds + 999) div 1000;
end;

function HighSpeedMicroseconds(Bytes: LongWord): LongWord;
begin
  Result := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(SpeedHigh, False, False, Bytes));
end;

{ 1 shl ilog2(Value), for Value above 0. }
function RoundDownToPowerOfTwo(Value: LongWord): LongWord;
begin
  Result := 1;
  while Result * 2 <= Value do
    Result := Result * 2;
end;

function UsbInterruptUrbInterval(Speed: LongWord; Interval: Byte): LongWord;
var
  Maximum: LongWord;
begin
  if Speed = SpeedHigh then
  begin
    { usb_parse_endpoint clamps bInterval to 1..16; the URB's interval is
      2^(bInterval-1) microframes. }
    if (Interval < 1) or (Interval > 16) then
      Exit(0);
    Result := LongWord(1) shl (Interval - 1);
    Maximum := 1024 * 8;
    if Result > Maximum then
      Result := Maximum;
  end
  else
  begin
    if Interval < 1 then
      Exit(0);
    Result := Interval;
    Maximum := 128;
  end;
  Result := RoundDownToPowerOfTwo(Result);
  if Result > Maximum then
    Result := Maximum;
end;

procedure EhciInterruptShape(Speed: LongWord; IsInput: Boolean; RawMaximumPacket: Word; Interval: Byte;
  UrbInterval, ThinkTime, FrameListSize: LongWord; out Shape: TEhciPeriodicShape);
var
  MaximumPacket: LongWord;
  Multiplier: LongWord;
  Limit: LongWord;
begin
  ZeroMemory(@Shape, SizeOf(Shape));
  MaximumPacket := RawMaximumPacket and $7FF;
  Multiplier := ((RawMaximumPacket shr 11) and 3) + 1;
  Shape.Usecs := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(SpeedHigh, IsInput, False,
    Multiplier * MaximumPacket));
  Shape.Phase := NoFrame;
  if Speed = SpeedHigh then
  begin
    Shape.CompleteUsecs := 0;
    Shape.GapMicroframes := 0;
    if (UrbInterval > 1) and (UrbInterval < 8) then
      UrbInterval := 1
    else if UrbInterval > FrameListSize shl 3 then
      UrbInterval := FrameListSize shl 3;
    Shape.Period := UrbInterval shr 3;
    Limit := BandwidthSize;
    if (Interval >= 1) and (LongWord(1) shl (Interval - 1) < Limit) then
      Limit := LongWord(1) shl (Interval - 1);
    if UrbInterval < Limit then
      Limit := UrbInterval;
    Shape.BandwidthMicroperiod := Limit;
    Shape.BandwidthPeriod := Limit shr 3;
  end
  else
  begin
    Shape.GapMicroframes := 1 + UsbBusTimeNanoseconds(Speed, IsInput, False, MaximumPacket) div (125 * 1000);
    if IsInput then
    begin
      Shape.CompleteUsecs := Shape.Usecs + HighSpeedMicroseconds(0);
      Shape.Usecs := HighSpeedMicroseconds(1);
    end
    else
    begin
      Shape.Usecs := Shape.Usecs + HighSpeedMicroseconds(1);
      Shape.CompleteUsecs := HighSpeedMicroseconds(0);
    end;
    Shape.TranslatorUsecs := NanosecondsToMicroseconds(ThinkTime +
      UsbBusTimeNanoseconds(Speed, IsInput, False, MaximumPacket));
    if UrbInterval > FrameListSize then
      UrbInterval := FrameListSize;
    Shape.Period := UrbInterval;
    Limit := BandwidthFrames;
    if Interval < Limit then
      Limit := Interval;
    if Limit < 1 then
      Limit := 1;
    Limit := RoundDownToPowerOfTwo(Limit);
    if UrbInterval < Limit then
      Limit := UrbInterval;
    Shape.BandwidthPeriod := Limit;
    Shape.BandwidthMicroperiod := Limit shl 3;
  end;
end;

procedure AddToTranslatorBudget(var Budget: TEhciBudget; const Shape: TEhciPeriodicShape);
var
  Microframe: LongWord;
  Index: LongWord;
  Time: LongWord;
begin
  if (Shape.Phase = NoFrame) or (Shape.BandwidthMicroperiod = 0) then
    Exit;
  Microframe := Shape.BandwidthPhase shl 3;
  while Microframe < BandwidthSize do
  begin
    Time := Shape.TranslatorUsecs;
    { The time carried forward. }
    Index := Shape.PhaseMicroframe;
    while Index < 8 do
    begin
      Time := Time + Budget[Microframe + Index];
      if Time <= 125 then
      begin
        Budget[Microframe + Index] := Time;
        Break;
      end;
      Budget[Microframe + Index] := 125;
      Time := Time - 125;
      Inc(Index);
    end;
    Microframe := Microframe + Shape.BandwidthMicroperiod;
  end;
end;

const
  MaximumTranslatorUsecs: array[0..7] of LongWord = (125, 125, 125, 125, 125, 125, 30, 0);

function CheckPeriod(const Bandwidth: TEhciBandwidth; Frame, Microframe, Microperiod, Usecs: LongWord): Boolean;
var
  Index: LongWord;
  Claimed: LongWord;
begin
  { A complete split running into the next frame. }
  if Microframe >= 8 then
    Exit(False);
  if Usecs > MicroframePeriodicMaximum then
    Exit(False);
  Claimed := MicroframePeriodicMaximum - Usecs;
  Index := Microframe + (Frame shl 3);
  while Index < BandwidthSize do
  begin
    if Bandwidth[Index] > Claimed then
      Exit(False);
    if Microperiod = 0 then
      Index := Index + 1
    else
      Index := Index + Microperiod;
  end;
  Result := True;
end;

procedure CarryOverTranslatorBandwidth(var Times: array of LongWord);
var
  Index: Integer;
begin
  for Index := 0 to 6 do
    if MaximumTranslatorUsecs[Index] < Times[Index] then
    begin
      Times[Index + 1] := Times[Index + 1] + Times[Index] - MaximumTranslatorUsecs[Index];
      Times[Index] := MaximumTranslatorUsecs[Index];
    end;
end;

function TranslatorAvailable(const Shape: TEhciPeriodicShape; const TranslatorBandwidth: TEhciTranslatorBandwidth;
  const Budget: TEhciBudget; Frame, Microframe: LongWord): Boolean;
var
  Period: LongWord;
  Usecs: LongWord;
  Index: LongWord;
  Times: array[0..7] of LongWord;
  Count: LongWord;
begin
  Period := Shape.BandwidthPeriod;
  Usecs := Shape.TranslatorUsecs;
  if (Period = 0) or (Microframe >= 7) then
    Exit(False);
  Frame := Frame and (Period - 1);
  while Frame < BandwidthFrames do
  begin
    if TranslatorBandwidth[Frame] + Usecs > 900 then
      Exit(False);
    for Index := 0 to 7 do
      Times[Index] := Budget[(Frame shl 3) + Index];
    if MaximumTranslatorUsecs[Microframe] <= Times[Microframe] then
      Exit(False);
    { A transfer longer than a microframe needs the ones it fills empty. }
    if Usecs > 125 then
    begin
      Count := Usecs div 125;
      Index := Microframe;
      while (Index < Microframe + Count) and (Index < 8) do
      begin
        if Times[Index] > 0 then
          Exit(False);
        Inc(Index);
      end;
    end;
    Times[Microframe] := Times[Microframe] + Usecs;
    CarryOverTranslatorBandwidth(Times);
    if MaximumTranslatorUsecs[7] < Times[7] then
      Exit(False);
    Frame := Frame + Period;
  end;
  Result := True;
end;

function EhciTranslatorAvailable(const Shape: TEhciPeriodicShape; const TranslatorBandwidth: TEhciTranslatorBandwidth;
  const Budget: TEhciBudget; Frame, Microframe: LongWord): Boolean;
begin
  Result := TranslatorAvailable(Shape, TranslatorBandwidth, Budget, Frame, Microframe);
end;

function EhciCheckPeriod(const Bandwidth: TEhciBandwidth; Frame, Microframe, Microperiod, Usecs: LongWord): Boolean;
begin
  Result := CheckPeriod(Bandwidth, Frame, Microframe, Microperiod, Usecs);
end;

function CheckInterruptSchedule(const Shape: TEhciPeriodicShape; const Bandwidth: TEhciBandwidth;
  const TranslatorBandwidth: TEhciTranslatorBandwidth; const Budget: TEhciBudget; HasTranslator: Boolean;
  Frame, Microframe: LongWord; out CompleteMask: LongWord): Boolean;
var
  Index: LongWord;
begin
  CompleteMask := 0;
  { FSTN territory. }
  if (Shape.CompleteUsecs <> 0) and (Microframe >= 6) then
    Exit(False);
  if not CheckPeriod(Bandwidth, Frame, Microframe, Shape.BandwidthMicroperiod, Shape.Usecs) then
    Exit(False);
  if Shape.CompleteUsecs = 0 then
    Exit(True);
  Result := False;
  if not HasTranslator or TranslatorAvailable(Shape, TranslatorBandwidth, Budget, Frame, Microframe) then
  begin
    Index := Microframe + 2;
    while (Index < 8) and (Index <= Microframe + 4) do
    begin
      if not CheckPeriod(Bandwidth, Frame, Index, Shape.BandwidthMicroperiod, Shape.CompleteUsecs) then
        Exit(False);
      CompleteMask := CompleteMask or (LongWord(1) shl Index);
      Inc(Index);
    end;
    Result := True;
  end;
end;

function EhciScheduleInterrupt(var Shape: TEhciPeriodicShape; const Bandwidth: TEhciBandwidth;
  const TranslatorBandwidth: TEhciTranslatorBandwidth; const Budget: TEhciBudget; HasTranslator: Boolean;
  var RandomFrame: LongWord): Boolean;
var
  Remaining: LongWord;
  Frame: LongWord;
  Microframe: LongWord;
  CompleteMask: LongWord;
begin
  Result := False;
  Microframe := 0;
  CompleteMask := 0;
  if Shape.BandwidthPeriod > 0 then
  begin
    Remaining := Shape.BandwidthPeriod;
    while (Remaining > 0) and not Result do
    begin
      Inc(RandomFrame);
      Frame := RandomFrame and (Shape.BandwidthPeriod - 1);
      Microframe := 0;
      while (Microframe < 8) and not Result do
      begin
        Result := CheckInterruptSchedule(Shape, Bandwidth, TranslatorBandwidth, Budget, HasTranslator, Frame,
          Microframe, CompleteMask);
        if not Result then
          Inc(Microframe);
      end;
      Dec(Remaining);
    end;
  end
  else
  begin
    { Every microframe. }
    Result := CheckInterruptSchedule(Shape, Bandwidth, TranslatorBandwidth, Budget, HasTranslator, 0, 0,
      CompleteMask);
  end;
  if not Result then
    Exit;
  if Shape.Period > 0 then
    Shape.Phase := RandomFrame and (Shape.Period - 1)
  else
    Shape.Phase := 0;
  if Shape.BandwidthPeriod > 0 then
    Shape.BandwidthPhase := Shape.Phase and (Shape.BandwidthPeriod - 1)
  else
    Shape.BandwidthPhase := 0;
  Shape.PhaseMicroframe := Microframe;
  if Shape.Period > 0 then
    Shape.Masks := (CompleteMask shl 8) or (LongWord(1) shl Microframe)
  else
    Shape.Masks := QhSMask;
end;

procedure EhciReserveInterrupt(const Shape: TEhciPeriodicShape; var Bandwidth: TEhciBandwidth;
  var TranslatorBandwidth: TEhciTranslatorBandwidth; Sign: Integer);
var
  Start: LongWord;
  Index: LongWord;
  Microframe: LongWord;
  Step: LongWord;
begin
  if Shape.Phase = NoFrame then
    Exit;
  Start := Shape.BandwidthPhase shl 3;
  Step := Shape.BandwidthMicroperiod;
  if Step = 0 then
    Step := 1;
  { The whole transaction (high speed) or the start split. }
  Index := Start + Shape.PhaseMicroframe;
  while Index < BandwidthSize do
  begin
    Bandwidth[Index] := LongWord(LongInt(Bandwidth[Index]) + Sign * LongInt(Shape.Usecs));
    Index := Index + Step;
  end;
  { The complete splits. }
  if Shape.CompleteUsecs <> 0 then
  begin
    Index := Start;
    while Index < BandwidthSize do
    begin
      for Microframe := 2 to 7 do
        if (Shape.Masks and (LongWord(1) shl (Microframe + 8))) <> 0 then
          Bandwidth[Index + Microframe] := LongWord(LongInt(Bandwidth[Index + Microframe]) +
            Sign * LongInt(Shape.CompleteUsecs));
      Index := Index + Step;
    end;
  end;
  { The TT's bus. }
  if (Shape.TranslatorUsecs <> 0) and (Shape.BandwidthPeriod > 0) then
  begin
    Index := Start shr 3;
    while Index < BandwidthFrames do
    begin
      TranslatorBandwidth[Index] := LongWord(LongInt(TranslatorBandwidth[Index]) +
        Sign * LongInt(Shape.TranslatorUsecs));
      Index := Index + Shape.BandwidthPeriod;
    end;
  end;
end;

function EhciHaltIsStall(Token: LongWord): Boolean;
begin
  Result := False;
  if (Token and QtdHalted) = 0 then
    Exit;
  if (Token and QtdBabble) <> 0 then
    Exit;
  if ((Token and QtdMissedMicroframe) <> 0) and (((Token shr 8) and 3) = PidIn) then
    Exit;
  Result := ((Token shr 10) and 3) <> 0;
end;

function EhciClearTranslatorInfo(DeviceAddress, EndpointNumber: LongWord; IsControl, IsInput: Boolean): Word;
const
  TransferControl = 0;
  TransferBulk = 2;
begin
  Result := (EndpointNumber and $0F) or ((DeviceAddress and $7F) shl 4);
  if IsControl then
    Result := Result or (TransferControl shl 11)
  else
    Result := Result or (TransferBulk shl 11);
  if IsInput then
    Result := Result or $8000;
end;

function EhciPortBeforeReset(Status: LongWord): TEhciPortDecision;
begin
  if (Status and PortConnect) = 0 then
    Exit(EhciPortEmpty);
  { PORT_USB11: line status K, a low speed device. }
  if ((Status and (PortEnable or PortConnect)) = PortConnect) and
     ((Status and PortLineStatusMask) = (LongWord(1) shl 10)) then
    Exit(EhciPortToCompanion);
  Result := EhciPortKeep;
end;

function EhciPortAfterReset(Status: LongWord): TEhciPortDecision;
begin
  if (Status and PortConnect) = 0 then
    Exit(EhciPortEmpty);
  if (Status and PortEnable) = 0 then
    Exit(EhciPortToCompanion);
  Result := EhciPortKeep;
end;

end.
