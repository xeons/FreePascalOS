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
  Isochronous streams over EHCI, as Linux 7.3.7's drivers/usb/host/
  ehci-sched.c: high speed endpoints through iTDs, full speed ones
  behind a high speed hub's transaction translator through siTDs.

  - The stream's shape (iso_stream_init): bus time at high speed (and,
    split, the start and complete splits' and the TT's), the periods
    its bandwidth is reserved over, an iTD's endpoint words (buf0 to
    buf2: device, endpoint, direction, packet size, transactions a
    microframe) or a siTD's (the TT's hub and port), a siTD's S-mask and
    C-mask (smask_out for OUT, USB 2.0 11.18.4 3.c for IN).
  - Its slot in the schedule (iso_stream_schedule's search with
    itd_slot_ok, or sitd_slot_ok with tt_available over the TT's budget
    from compute_tt_budget), its bandwidth reserved and given back
    (reserve_release_iso_bandwidth).
  - Where each batch of packets starts (iso_stream_schedule with
    URB_ISO_ASAP, which every class driver here asks for: the first slot
    of the stream's phase after the isochronous scheduling threshold
    when it starts or fell behind, else right after the last one), and
    the descriptors it fills (itd_sched_init, itd_patch: a transaction
    a microframe with its page select, the pages shared while packets
    stay on one; sitd_sched_init, sitd_patch: the start split count and
    position of an OUT, the second page), linked in their frames as
    itd_link (after the frame's other iTDs and siTDs, before its queue
    heads) and sitd_link (first) do.
  - The scan (scan_isoc): from the last frame scanned to the current
    one, every descriptor no longer active (or whose frame went by: a
    packet too late) taken out of its frame and finished as itd_complete
    and sitd_complete say, the packets told to the class driver oldest
    first; a descriptor is not used again in the frame it finished in.

  The stream is fed as the xHCI one is (Drivers.UsbIsochronous): the
  class driver's NextPacket gives each packet, PacketDone tells how it
  ended. A packet's bytes are one piece, or two where the first ends on
  a 4 KiB page and the second starts one (what a packet over two
  scattered pages is). Every InterruptEvery'th packet, and the last one
  of a batch, interrupts on completion.

  Plain Pascal, under the controller's lock at dispatch level in the
  kernel; the host tests (tools/UsbDescriptorTest) run it against a
  model controller.
}
unit Drivers.EhciIsochronous;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.EhciRules,
  Drivers.UsbIsochronous;

const
  { iTD transaction status and control (EHCI 3.3.2). }
  ItdActive = LongWord(1) shl 31;
  ItdBufferError = LongWord(1) shl 30;
  ItdBabble = LongWord(1) shl 29;
  ItdTransactionError = LongWord(1) shl 28;
  ItdInterruptOnComplete = LongWord(1) shl 15;
  ItdErrors = ItdBufferError or ItdBabble or ItdTransactionError;

  { siTD transfer state (EHCI 3.4.3). }
  SitdInterruptOnComplete = LongWord(1) shl 31;
  SitdPageSelect = LongWord(1) shl 30;
  SitdActive = LongWord(1) shl 7;
  SitdError = LongWord(1) shl 6;
  SitdDataBufferError = LongWord(1) shl 5;
  SitdBabble = LongWord(1) shl 4;
  SitdTransactionError = LongWord(1) shl 3;
  SitdMissedMicroframe = LongWord(1) shl 2;
  SitdSplitState = LongWord(1) shl 1;
  SitdErrors = SitdError or SitdDataBufferError or SitdBabble or SitdTransactionError or SitdMissedMicroframe;
  { An OUT's transaction position: all in one start split, or the
    beginning of several. }
  SitdPositionBegin = LongWord(1) shl 3;

  { Their words (EHCI 3.3, 3.4, with appendix B's high halves). }
  ItdNextWord = 0;
  ItdTransactionWord = 1;
  ItdBufferWord = 9;
  ItdBufferHighWord = 16;
  ItdWords = 23;
  SitdNextWord = 0;
  SitdEndpointWord = 1;
  SitdMicroframesWord = 2;
  SitdResultsWord = 3;
  SitdBufferWord = 4;
  SitdBackPointerWord = 6;
  SitdBufferHighWord = 7;
  SitdWords = 9;

  { A descriptor's room in the stream's DMA memory (32-byte aligned). }
  EhciIsoDescriptorBytes = 128;
  { A stream's descriptors: a packet each at worst, twice (one set
    finishing while the next is queued), and some to spare. }
  MaximumEhciIsoDescriptors = 2 * MaximumIsochronousPackets + 16;

  { ehci->uframe_periodic_max's default (80% of 125 us). }
  EhciPeriodicMaximum = 100;

type
  PEhciIsoStream = ^TEhciIsoStream;
  PEhciIsoDescriptor = ^TEhciIsoDescriptor;
  PPEhciIsoDescriptor = ^PEhciIsoDescriptor;

  { An isochronous stream's shape (ehci_iso_stream with its
    ehci_per_sched): Periodic's Usecs, CompleteUsecs, TranslatorUsecs,
    Period (frames), BandwidthPeriod, BandwidthMicroperiod, Phase,
    BandwidthPhase, PhaseMicroframe as for an interrupt endpoint, its
    Masks the S-mask and C-mask (cs_mask). }
  TEhciIsoShape = record
    Periodic: TEhciPeriodicShape;
    IsHighSpeed: Boolean;
    IsInput: Boolean;
    { uperiod, maxp (times the transactions a microframe at high
      speed), the average bus time a frame (bandwidth). }
    Microperiod: LongWord;
    MaximumPacket: LongWord;
    Bandwidth: LongWord;
    { An iTD's buf0, buf1 and buf2. }
    Buffer0: LongWord;
    Buffer1: LongWord;
    Buffer2: LongWord;
    { A siTD's endpoint capabilities (address) and microframe masks
      (splits). }
    Address: LongWord;
    Splits: LongWord;
  end;

  { An iTD's transactions and buffer pointers as they are filled. }
  TEhciItdFields = record
    Transactions: array[0..7] of LongWord;
    Buffers: array[0..6] of LongWord;
    BuffersHigh: array[0..6] of LongWord;
    Pages: array[0..6] of QWord;
    PagesUsed: Integer;
  end;

  TEhciSitdFields = record
    Endpoint: LongWord;
    Microframes: LongWord;
    Results: LongWord;
    Buffers: array[0..1] of LongWord;
    BuffersHigh: array[0..1] of LongWord;
  end;

  { An iTD or siTD: its hardware words (in the stream's DMA memory), the
    frame it is linked in, and the packets it carries (each microframe's
    ring slot for an iTD, -1 for none; a siTD's in Slots[0]). }
  TEhciIsoDescriptor = record
    Hardware: PLongWord;
    Bus: LongWord;
    Stream: PEhciIsoStream;
    IsSplit: Boolean;
    Linked: Boolean;
    Frame: LongWord;
    NextInFrame: PEhciIsoDescriptor;
    NextFree: PEhciIsoDescriptor;
    IsFree: Boolean;
    Slots: array[0..7] of SmallInt;
  end;

  TEhciIsoPacketState = (EhciIsoPacketEmpty, EhciIsoPacketPending, EhciIsoPacketLinked, EhciIsoPacketFinished);

  TEhciIsoPacketSlot = record
    Packet: TIsochronousPacket;
    Total: LongWord;
    State: TEhciIsoPacketState;
    Status: TIsochronousPacketStatus;
    Moved: LongWord;
  end;

  { Cleans an OUT piece's bytes out of the processor's caches (nil: no
    need). }
  TEhciPrepareOut = procedure(Context: Pointer; Physical: QWord; Length: LongWord);

  TEhciIsoStream = record
    Shape: TEhciIsoShape;
    Routines: TIsochronousRoutines;
    Context: Pointer;
    Limit: Integer;
    InterruptEvery: Integer;
    Streaming: Boolean;
    { The packets, oldest at Head. }
    Packets: array[0..MaximumIsochronousPackets - 1] of TEhciIsoPacketSlot;
    Head: Integer;
    Count: Integer;
    { Packets queued since the stream was set up (for the interrupts). }
    Queued: QWord;
    { next_uframe, and the descriptors linked (td_list). }
    NextMicroframe: LongWord;
    LinkedCount: Integer;
    Descriptors: array[0..MaximumEhciIsoDescriptors - 1] of TEhciIsoDescriptor;
    DescriptorCount: Integer;
    FreeFirst: PEhciIsoDescriptor;
    FreeLast: PEhciIsoDescriptor;
    PrepareOut: TEhciPrepareOut;
    PrepareContext: Pointer;
  end;

  { The isochronous transfers' periodic busy changed (the first linked,
    the last finished): the AMD PLL quirk's (usb_amd_quirk_pll_disable
    and _enable, as bandwidth_isoc_reqs goes from and to 0). }
  TEhciIsoBusyChanged = procedure(Context: Pointer; Busy: Boolean);
  TEhciBarrier = procedure;

  { The controller's part: its periodic frame list, the iTDs and siTDs
    at the front of each frame (pshadow's isochronous part; the queue
    heads follow), the frame scanned last (last_iso_frame) and the one
    the scan stopped at (now_frame), the scheduling threshold
    (i_thresh). }
  TEhciIsoSchedule = record
    FrameList: PLongWord;
    FrameListSize: LongWord;
    Shadow: PPEhciIsoDescriptor;
    LinkedCount: LongWord;
    LastFrame: LongWord;
    NowFrame: LongWord;
    Threshold: LongWord;
    { The AMD dummy queue head where a frame would end (use_dummy_qh). }
    UsesDummy: Boolean;
    DummyEntry: LongWord;
    Barrier: TEhciBarrier;
    BusyChanged: TEhciIsoBusyChanged;
    BusyContext: Pointer;
  end;

{ --- Rules ------------------------------------------------------------------------- }

{ The interval of an isochronous endpoint of bInterval Interval: 2^(bInterval-1)
  microframes at high speed (at most 8192), frames at full speed (at
  most 1024); 0 for a bInterval out of 1..16. }
function EhciIsoUrbInterval(Speed: LongWord; Interval: Byte): LongWord;
{ The isochronous scheduling threshold (i_thresh) of HCCPARAMS: 0 if the
  controller caches a whole frame, else 2 + the microframes it caches. }
function EhciIsoThreshold(CapabilityParameters: LongWord): LongWord;
{ iso_stream_init: Speed (Drivers.UsbTopology's), the endpoint's
  number, direction, wMaxPacketSize as it is, bInterval, the device's
  address, its TT's hub address, port and think time (nanoseconds); the
  interval is limited to the frame list (FrameListSize frames). False
  for a packet size the hardware cannot carry or a bad interval. }
function EhciIsoStreamShape(Speed: LongWord; IsInput: Boolean; EndpointNumber, DeviceAddress: LongWord;
  RawMaximumPacket: Word; Interval: Byte; TranslatorHub, TranslatorPort, ThinkTime, FrameListSize: LongWord;
  out Shape: TEhciIsoShape): Boolean;
{ itd_slot_ok and sitd_slot_ok at Microframe (sitd_slot_ok shifts the
  masks into place when the slot is good). }
function EhciItdSlotOk(const Shape: TEhciIsoShape; const Bandwidth: TEhciBandwidth; Microframe: LongWord): Boolean;
function EhciSitdSlotOk(var Shape: TEhciIsoShape; const Bandwidth: TEhciBandwidth;
  const TranslatorBandwidth: TEhciTranslatorBandwidth; const Budget: TEhciBudget; Microframe: LongWord): Boolean;
{ iso_stream_schedule's search for a new stream's slot: its phase and
  microframe set; False if no slot has room (-ENOSPC). RandomFrame is
  the controller's counter. }
function EhciScheduleIsoStream(var Shape: TEhciIsoShape; const Bandwidth: TEhciBandwidth;
  const TranslatorBandwidth: TEhciTranslatorBandwidth; const Budget: TEhciBudget;
  var RandomFrame: LongWord): Boolean;
{ reserve_release_iso_bandwidth: Sign 1 reserves, -1 gives back. }
procedure EhciReserveIso(const Shape: TEhciIsoShape; var Bandwidth: TEhciBandwidth;
  var TranslatorBandwidth: TEhciTranslatorBandwidth; Sign: Integer);
{ iso_stream_schedule's start of Span microframes of packets Period
  apart (URB_ISO_ASAP): IsNewStream for a stream whose descriptors all
  finished (NextMicroframe its phase's slot then), IsEmpty if none is
  linked; Now the frame index, Threshold i_thresh, LastFrame
  last_iso_frame, Modulus the schedule's microframes. False if it would
  reach past the schedule (-EFBIG). }
function EhciIsoStart(IsNewStream, IsEmpty: Boolean; NextMicroframe, Period, Span, Now, Threshold, LastFrame,
  Modulus: LongWord; out Start: LongWord): Boolean;
{ itd_init and itd_patch: an iTD's endpoint words, then a packet in
  Microframe (False if it has no buffer pointer left for it, or the
  packet cannot be carried: then nothing changed). }
procedure EhciInitializeItd(const Shape: TEhciIsoShape; out Fields: TEhciItdFields);
function EhciItdAddPacket(var Fields: TEhciItdFields; Microframe: LongWord; const Packet: TIsochronousPacket;
  InterruptOnComplete: Boolean): Boolean;
{ sitd_sched_init and sitd_patch for a packet. False if it cannot be
  carried. }
function EhciFillSitd(const Shape: TEhciIsoShape; const Packet: TIsochronousPacket; InterruptOnComplete: Boolean;
  out Fields: TEhciSitdFields): Boolean;
{ itd_complete's and sitd_complete's verdict on a microframe's
  transaction or a siTD's results: Length the bytes moved. }
function EhciItdPacketStatus(Transaction: LongWord; out Length: LongWord): TIsochronousPacketStatus;
function EhciSitdPacketStatus(Results, Requested: LongWord; out Length: LongWord): TIsochronousPacketStatus;

{ --- The frame list ---------------------------------------------------------------- }

procedure InitializeEhciIsoSchedule(out Schedule: TEhciIsoSchedule; FrameList: PLongWord; FrameListSize: LongWord;
  Shadow: PPEhciIsoDescriptor; Threshold: LongWord; UsesDummy: Boolean; DummyEntry: LongWord);
{ The link at the end of the frame's iTDs and siTDs (the frame list
  entry if it has none): where its first queue head is. }
function EhciFrameTree(const Schedule: TEhciIsoSchedule; Frame: LongWord): LongWord;
procedure EhciSetFrameTree(var Schedule: TEhciIsoSchedule; Frame, Value: LongWord);

{ --- Streams ----------------------------------------------------------------------- }

{ Memory: DescriptorCount descriptors of EhciIsoDescriptorBytes at
  Descriptors (bus address DescriptorBus), at most
  MaximumEhciIsoDescriptors. }
procedure InitializeEhciIsoStream(out Stream: TEhciIsoStream; const Shape: TEhciIsoShape; Limit,
  InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer; Descriptors: PByte;
  DescriptorBus: LongWord; DescriptorCount: Integer);
{ Packets queued up to the stream's limit (if streaming), scheduled
  from Now (the frame index); True if it queued any. }
function FillEhciIsoStream(var Schedule: TEhciIsoSchedule; var Stream: TEhciIsoStream; Now: LongWord): Boolean;
{ scan_isoc: Live while the controller runs (else everything left is
  finished). }
procedure ScanEhciIsochronous(var Schedule: TEhciIsoSchedule; Now: LongWord; Live: Boolean);
{ Every descriptor of the stream taken out of its frame and its packets
  finished as stopped (closing it; the caller waits a frame or two
  before the memory goes). }
procedure FinishStoppedEhciIsoStream(var Schedule: TEhciIsoSchedule; var Stream: TEhciIsoStream);
{ The stream let go of its owner's routines. }
procedure ReleaseEhciIsoStream(var Stream: TEhciIsoStream);
{ Packets queued and not yet finished. }
function EhciIsoPacketsInFlight(const Stream: TEhciIsoStream): Integer;

implementation

uses
  Runtime.Memory;

const
  SpeedFull = 1;
  SpeedLow = 2;
  SpeedHigh = 3;
  PageMask = QWord($FFF);

{ --- Rules ------------------------------------------------------------------------- }

function EhciIsoUrbInterval(Speed: LongWord; Interval: Byte): LongWord;
begin
  if (Interval < 1) or (Interval > 16) then
    Exit(0);
  Result := LongWord(1) shl (Interval - 1);
  if Speed = SpeedHigh then
  begin
    if Result > 1024 * 8 then
      Result := 1024 * 8;
  end
  else if Result > 1024 then
    Result := 1024;
end;

function EhciIsoThreshold(CapabilityParameters: LongWord): LongWord;
begin
  if (CapabilityParameters and HccIsochronousCache) <> 0 then
    Result := 0
  else
    Result := 2 + ((CapabilityParameters shr 4) and 7);
end;

function MinimumOf(A, B: LongWord): LongWord;
begin
  if A < B then
    Result := A
  else
    Result := B;
end;

function EhciIsoStreamShape(Speed: LongWord; IsInput: Boolean; EndpointNumber, DeviceAddress: LongWord;
  RawMaximumPacket: Word; Interval: Byte; TranslatorHub, TranslatorPort, ThinkTime, FrameListSize: LongWord;
  out Shape: TEhciIsoShape): Boolean;
const
  OutStartMasks: array[1..6] of LongWord = ($01, $03, $07, $0F, $1F, $3F);
var
  MaximumPacket: LongWord;
  Multiplier: LongWord;
  UrbInterval: LongWord;
  Transfers: LongWord;
begin
  ZeroMemory(@Shape, SizeOf(Shape));
  Shape.Periodic.Phase := NoFrame;
  Shape.IsInput := IsInput;
  Result := False;
  MaximumPacket := RawMaximumPacket and $7FF;
  UrbInterval := EhciIsoUrbInterval(Speed, Interval);
  if (MaximumPacket = 0) or (UrbInterval = 0) then
    Exit;
  if Speed = SpeedHigh then
  begin
    if MaximumPacket > 1024 then
      Exit;
    Multiplier := ((RawMaximumPacket shr 11) and 3) + 1;
    if Multiplier > 3 then
      Exit;
    if UrbInterval > FrameListSize shl 3 then
      UrbInterval := FrameListSize shl 3;
    Shape.IsHighSpeed := True;
    Shape.Buffer1 := MaximumPacket;
    if IsInput then
      Shape.Buffer1 := Shape.Buffer1 or (LongWord(1) shl 11);
    MaximumPacket := MaximumPacket * Multiplier;
    Shape.Buffer0 := (EndpointNumber shl 8) or DeviceAddress;
    Shape.Buffer2 := Multiplier;
    Shape.Periodic.Usecs := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(SpeedHigh, False, True, MaximumPacket));
    { The period bandwidth is reserved over (bInterval's, at most the
      table's), which the URB's interval may shorten. }
    Shape.Periodic.BandwidthMicroperiod := MinimumOf(MinimumOf(BandwidthSize, LongWord(1) shl (Interval - 1)),
      UrbInterval);
    Shape.Microperiod := UrbInterval;
    Shape.Periodic.Period := UrbInterval shr 3;
    Shape.Bandwidth := Shape.Periodic.Usecs * 8 div Shape.Periodic.BandwidthMicroperiod;
  end
  else if (Speed = SpeedFull) or (Speed = SpeedLow) then
  begin
    if MaximumPacket > 1023 then
      Exit;
    if UrbInterval > FrameListSize then
      UrbInterval := FrameListSize;
    Shape.Address := (TranslatorPort shl 24) or (TranslatorHub shl 16) or (EndpointNumber shl 8) or DeviceAddress;
    Shape.Periodic.Usecs := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(SpeedHigh, False, True, MaximumPacket));
    Shape.Periodic.TranslatorUsecs := NanosecondsToMicroseconds(ThinkTime +
      UsbBusTimeNanoseconds(Speed, IsInput, True, MaximumPacket));
    Transfers := (MaximumPacket + 187) div 188;
    if Transfers < 1 then
      Transfers := 1;
    if IsInput then
    begin
      Shape.Address := Shape.Address or (LongWord(1) shl 31);
      Shape.Periodic.CompleteUsecs := Shape.Periodic.Usecs;
      Shape.Periodic.Usecs := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(SpeedHigh, False, True, 1));
      Shape.Periodic.Masks := 1 or (((LongWord(1) shl (Transfers + 2)) - 1) shl (8 + 2));
    end
    else
      Shape.Periodic.Masks := OutStartMasks[Transfers];
    Shape.Periodic.BandwidthPeriod := MinimumOf(MinimumOf(BandwidthFrames, LongWord(1) shl (Interval - 1)),
      UrbInterval);
    Shape.Periodic.BandwidthMicroperiod := Shape.Periodic.BandwidthPeriod shl 3;
    Shape.Periodic.Period := UrbInterval;
    Shape.Microperiod := UrbInterval shl 3;
    Shape.Bandwidth := (Shape.Periodic.Usecs + Shape.Periodic.CompleteUsecs) div Shape.Periodic.BandwidthPeriod;
  end
  else
    Exit;
  Shape.MaximumPacket := MaximumPacket;
  Result := True;
end;

function EhciItdSlotOk(const Shape: TEhciIsoShape; const Bandwidth: TEhciBandwidth; Microframe: LongWord): Boolean;
var
  Claimed: LongWord;
begin
  { "usecs we need" as "the most already claimed". }
  Claimed := EhciPeriodicMaximum - Shape.Periodic.Usecs;
  Microframe := Microframe and (Shape.Periodic.BandwidthMicroperiod - 1);
  while Microframe < BandwidthSize do
  begin
    if Bandwidth[Microframe] > Claimed then
      Exit(False);
    Microframe := Microframe + Shape.Periodic.BandwidthMicroperiod;
  end;
  Result := True;
end;

function EhciSitdSlotOk(var Shape: TEhciIsoShape; const Bandwidth: TEhciBandwidth;
  const TranslatorBandwidth: TEhciTranslatorBandwidth; const Budget: TEhciBudget; Microframe: LongWord): Boolean;
var
  Mask: LongWord;
  Bits: LongWord;
  Frame: LongWord;
  Here: LongWord;
  Claimed: LongWord;
  Index: LongInt;
  Bit: LongWord;
begin
  Result := False;
  Mask := Shape.Periodic.Masks shl (Microframe and 7);
  { An OUT's start splits must not reach microframe 7, an IN's complete
    splits not the next frame. }
  if ((Shape.Periodic.Masks and $FF) shl (Microframe and 7)) >= (LongWord(1) shl 7) then
    Exit;
  if (Mask and not LongWord($FFFF)) <> 0 then
    Exit;
  Microframe := Microframe and (Shape.Periodic.BandwidthMicroperiod - 1);
  Frame := Microframe shr 3;
  { The TT's full speed bus must have the time (tt_available leaves 10%
    and more for control and bulk). }
  if not EhciTranslatorAvailable(Shape.Periodic, TranslatorBandwidth, Budget, Frame, Microframe and 7) then
    Exit;
  repeat
    { The start splits (an OUT has several). }
    Here := Microframe;
    Claimed := EhciPeriodicMaximum - Shape.Periodic.Usecs;
    Bits := Shape.Periodic.Masks and $FF;
    while Bits <> 0 do
    begin
      if Bandwidth[Here] > Claimed then
        Exit;
      Bits := Bits shr 1;
      Inc(Here);
    end;
    { An IN's complete splits. }
    if Shape.Periodic.CompleteUsecs <> 0 then
    begin
      Claimed := EhciPeriodicMaximum - Shape.Periodic.CompleteUsecs;
      Here := Microframe and not LongWord(7);
      Bit := LongWord(1) shl (2 + 8);
      Index := LongInt(Microframe and 7) + 2;
      while Index < 8 do
      begin
        if ((Shape.Periodic.Masks and Bit) <> 0) and (Bandwidth[Here + LongWord(Index)] > Claimed) then
          Exit;
        Inc(Index);
        Bit := Bit shl 1;
      end;
    end;
    Microframe := Microframe + Shape.Periodic.BandwidthMicroperiod;
  until Microframe >= BandwidthSize;
  Shape.Periodic.Masks := Shape.Periodic.Masks shl (Microframe and 7);
  Shape.Splits := Shape.Periodic.Masks;
  Result := True;
end;

function EhciScheduleIsoStream(var Shape: TEhciIsoShape; const Bandwidth: TEhciBandwidth;
  const TranslatorBandwidth: TEhciTranslatorBandwidth; const Budget: TEhciBudget;
  var RandomFrame: LongWord): Boolean;
var
  Period: LongWord;
  Start: LongWord;
  Next: LongWord;
begin
  Result := False;
  Period := Shape.Microperiod;
  if Period = 0 then
    Exit;
  Inc(RandomFrame);
  Start := (LongWord(0 - RandomFrame) shl 3) and (Period - 1);
  { Early microframes are worth more (a full speed IN cannot use late
    ones): the search goes down from the end of the period. }
  Next := Start;
  Start := Start + Period;
  repeat
    Dec(Start);
    if Shape.IsHighSpeed then
      Result := EhciItdSlotOk(Shape, Bandwidth, Start)
    else if (Start mod 8) < 6 then
      Result := EhciSitdSlotOk(Shape, Bandwidth, TranslatorBandwidth, Budget, Start);
  until (Start <= Next) or Result;
  if not Result then
    Exit;
  Shape.Periodic.Phase := (Start shr 3) and (Shape.Periodic.Period - 1);
  Shape.Periodic.BandwidthPhase := Shape.Periodic.Phase and (Shape.Periodic.BandwidthPeriod - 1);
  Shape.Periodic.PhaseMicroframe := Start and 7;
end;

procedure AddBandwidth(var Value: LongWord; Amount: LongInt);
begin
  Value := LongWord(LongInt(Value) + Amount);
end;

procedure EhciReserveIso(const Shape: TEhciIsoShape; var Bandwidth: TEhciBandwidth;
  var TranslatorBandwidth: TEhciTranslatorBandwidth; Sign: Integer);
var
  Microframe: LongWord;
  Index: LongWord;
  Slot: LongWord;
  StartMask: LongWord;
  CompleteMask: LongWord;
  Bit: LongWord;
begin
  if Shape.Periodic.Phase = NoFrame then
    Exit;
  Microframe := Shape.Periodic.BandwidthPhase shl 3;
  if Shape.IsHighSpeed then
  begin
    Index := Microframe + Shape.Periodic.PhaseMicroframe;
    while Index < BandwidthSize do
    begin
      AddBandwidth(Bandwidth[Index], Sign * LongInt(Shape.Periodic.Usecs));
      Index := Index + Shape.Periodic.BandwidthMicroperiod;
    end;
  end
  else
  begin
    StartMask := Shape.Periodic.Masks;
    CompleteMask := StartMask shr 8;
    Index := Microframe;
    while Index < BandwidthSize do
    begin
      Slot := Shape.Periodic.PhaseMicroframe;
      while Slot < 8 do
      begin
        Bit := LongWord(1) shl Slot;
        if (StartMask and Bit) <> 0 then
          AddBandwidth(Bandwidth[Index + Slot], Sign * LongInt(Shape.Periodic.Usecs))
        else if (CompleteMask and Bit) <> 0 then
          AddBandwidth(Bandwidth[Index + Slot], Sign * LongInt(Shape.Periodic.CompleteUsecs));
        Inc(Slot);
      end;
      Index := Index + Shape.Periodic.BandwidthMicroperiod;
    end;
    Index := Microframe shr 3;
    while Index < BandwidthFrames do
    begin
      AddBandwidth(TranslatorBandwidth[Index], Sign * LongInt(Shape.Periodic.TranslatorUsecs));
      Index := Index + Shape.Periodic.BandwidthPeriod;
    end;
  end;
end;

function EhciIsoStart(IsNewStream, IsEmpty: Boolean; NextMicroframe, Period, Span, Now, Threshold, LastFrame,
  Modulus: LongWord; out Start: LongWord): Boolean;
var
  Next: LongWord;
  Base: LongWord;
  Here: LongWord;
  NowFromBase: LongWord;
  AsSoonAsPossible: Boolean;
begin
  Start := 0;
  Now := Now and (Modulus - 1);
  { The scheduling threshold: the microframes the controller may have
    cached, or a whole frame. }
  if Threshold <> 0 then
    Next := Now + Threshold
  else
    Next := (Now + 2 + 7) and not LongWord(7);
  { last_iso_frame is the base: nothing is scheduled before it. }
  Base := LastFrame shl 3;
  Next := (Next - Base) and (Modulus - 1);
  Here := (NextMicroframe - Base) and (Modulus - 1);
  AsSoonAsPossible := True;
  if not IsNewStream then
  begin
    NowFromBase := (Now - Base) and (Modulus - 1);
    { The schedule would wrap around. }
    if not IsEmpty and (Here < Period) then
      Exit(False);
    { Right after the last packet, if that is not in the past. }
    if (not IsEmpty or (Here <= NowFromBase + Period)) and (Here >= Next) then
      AsSoonAsPossible := False;
  end;
  if AsSoonAsPossible then
    Here := Next + ((Here - Next) and (Period - 1));
  { Too far into the future. }
  if Here + Span - Period >= Modulus then
    Exit(False);
  Start := (Here + Base) and (Modulus - 1);
  Result := True;
end;

procedure EhciInitializeItd(const Shape: TEhciIsoShape; out Fields: TEhciItdFields);
begin
  ZeroMemory(@Fields, SizeOf(Fields));
  Fields.Buffers[0] := Shape.Buffer0;
  Fields.Buffers[1] := Shape.Buffer1;
  Fields.Buffers[2] := Shape.Buffer2;
end;

function PacketTotal(const Packet: TIsochronousPacket): LongWord;
var
  Piece: Integer;
begin
  Result := 0;
  for Piece := 0 to Packet.PieceCount - 1 do
    Result := Result + Packet.Length[Piece];
end;

{ Where a packet's bytes are: its start, and the page its bytes run into
  (the next page, or the second piece's). False for two pieces that do
  not meet at a page boundary. }
function PacketPages(const Packet: TIsochronousPacket; Total: LongWord; out Start, EndPage: QWord;
  out Crosses: Boolean): Boolean;
begin
  Start := Packet.DeviceAddress[0];
  Result := False;
  if (Packet.PieceCount < 1) or (Packet.PieceCount > 2) then
    Exit;
  if Packet.PieceCount = 2 then
  begin
    if (((Start + Packet.Length[0]) and PageMask) <> 0) or ((Packet.DeviceAddress[1] and PageMask) <> 0) then
      Exit;
    EndPage := Packet.DeviceAddress[1];
    Crosses := True;
  end
  else
  begin
    { As itd_sched_init: a packet ending on a page boundary "crosses"
      (the next packet starts in the next page). }
    EndPage := (Start + Total) and not PageMask;
    Crosses := EndPage <> (Start and not PageMask);
  end;
  Result := True;
end;

procedure SetItdPage(var Fields: TEhciItdFields; Index: Integer; Page: QWord);
begin
  Fields.Pages[Index] := Page;
  Fields.Buffers[Index] := Fields.Buffers[Index] or LongWord(Page and $FFFFF000);
  Fields.BuffersHigh[Index] := Fields.BuffersHigh[Index] or LongWord(Page shr 32);
end;

function EhciItdAddPacket(var Fields: TEhciItdFields; Microframe: LongWord; const Packet: TIsochronousPacket;
  InterruptOnComplete: Boolean): Boolean;
var
  Total: LongWord;
  Start: QWord;
  Page: QWord;
  EndPage: QWord;
  Crosses: Boolean;
  Reuse: Boolean;
  Needed: Integer;
  PageIndex: Integer;
  Transaction: LongWord;
begin
  Result := False;
  Total := PacketTotal(Packet);
  if (Total > $FFF) or (Microframe > 7) or not PacketPages(Packet, Total, Start, EndPage, Crosses) then
    Exit;
  Page := Start and not PageMask;
  Reuse := (Fields.PagesUsed > 0) and (Fields.Pages[Fields.PagesUsed - 1] = Page);
  Needed := 0;
  if not Reuse then
    Inc(Needed);
  if Crosses then
    Inc(Needed);
  if Fields.PagesUsed + Needed > 7 then
    Exit;
  if Reuse then
    PageIndex := Fields.PagesUsed - 1
  else
  begin
    PageIndex := Fields.PagesUsed;
    SetItdPage(Fields, PageIndex, Page);
    Inc(Fields.PagesUsed);
  end;
  if Crosses then
  begin
    SetItdPage(Fields, Fields.PagesUsed, EndPage);
    Inc(Fields.PagesUsed);
  end;
  Transaction := ItdActive or LongWord(Start and PageMask) or (Total shl 16) or (LongWord(PageIndex) shl 12);
  if InterruptOnComplete then
    Transaction := Transaction or ItdInterruptOnComplete;
  Fields.Transactions[Microframe] := Transaction;
  Result := True;
end;

function EhciFillSitd(const Shape: TEhciIsoShape; const Packet: TIsochronousPacket; InterruptOnComplete: Boolean;
  out Fields: TEhciSitdFields): Boolean;
var
  Total: LongWord;
  Start: QWord;
  EndPage: QWord;
  Crosses: Boolean;
  Count: LongWord;
begin
  ZeroMemory(@Fields, SizeOf(Fields));
  Result := False;
  Total := PacketTotal(Packet);
  if (Total > $3FF) or not PacketPages(Packet, Total, Start, EndPage, Crosses) then
    Exit;
  Fields.Endpoint := Shape.Address;
  Fields.Microframes := Shape.Splits;
  Fields.Results := SitdActive or (Total shl 16);
  if InterruptOnComplete then
    Fields.Results := Fields.Results or SitdInterruptOnComplete;
  Fields.Buffers[0] := LongWord(Start);
  Fields.BuffersHigh[0] := LongWord(Start shr 32);
  Fields.Buffers[1] := LongWord(EndPage and $FFFFF000);
  { An OUT's start splits: how many, and all or the beginning. }
  if not Shape.IsInput then
  begin
    Count := (Total + 187) div 188;
    if Count > 1 then
      Count := Count or SitdPositionBegin;
    Fields.Buffers[1] := Fields.Buffers[1] or Count;
  end;
  Fields.BuffersHigh[1] := LongWord(EndPage shr 32);
  Result := True;
end;

function EhciItdPacketStatus(Transaction: LongWord; out Length: LongWord): TIsochronousPacketStatus;
begin
  Length := 0;
  if (Transaction and ItdErrors) <> 0 then
  begin
    Result := IsochronousPacketFailed;
    { The controller need not update the length after babble. }
    if (Transaction and ItdBabble) = 0 then
      Length := (Transaction shr 16) and $FFF;
  end
  else if (Transaction and ItdActive) = 0 then
  begin
    Result := IsochronousPacketDone;
    Length := (Transaction shr 16) and $FFF;
  end
  else
    { Too late: its microframe went by. }
    Result := IsochronousPacketMissed;
end;

function EhciSitdPacketStatus(Results, Requested: LongWord; out Length: LongWord): TIsochronousPacketStatus;
var
  Left: LongWord;
begin
  Length := 0;
  if (Results and SitdErrors) <> 0 then
  begin
    { A split transaction that missed its microframe (MMF) alone moved
      nothing on time; the rest are errors (-EPROTO, -ENOSR, ...). }
    if (Results and SitdErrors) = SitdMissedMicroframe then
      Result := IsochronousPacketMissed
    else
      Result := IsochronousPacketFailed;
  end
  else if (Results and SitdActive) <> 0 then
    Result := IsochronousPacketMissed
  else
  begin
    Result := IsochronousPacketDone;
    Left := (Results shr 16) and $3FF;
    if Left <= Requested then
      Length := Requested - Left;
  end;
end;

{ --- The frame list ---------------------------------------------------------------- }

procedure InitializeEhciIsoSchedule(out Schedule: TEhciIsoSchedule; FrameList: PLongWord; FrameListSize: LongWord;
  Shadow: PPEhciIsoDescriptor; Threshold: LongWord; UsesDummy: Boolean; DummyEntry: LongWord);
begin
  ZeroMemory(@Schedule, SizeOf(Schedule));
  Schedule.FrameList := FrameList;
  Schedule.FrameListSize := FrameListSize;
  Schedule.Shadow := Shadow;
  Schedule.Threshold := Threshold;
  Schedule.UsesDummy := UsesDummy;
  Schedule.DummyEntry := DummyEntry;
end;

function LastInFrame(const Schedule: TEhciIsoSchedule; Frame: LongWord): PEhciIsoDescriptor;
begin
  Result := Schedule.Shadow[Frame];
  if Result <> nil then
    while Result^.NextInFrame <> nil do
      Result := Result^.NextInFrame;
end;

function EhciFrameTree(const Schedule: TEhciIsoSchedule; Frame: LongWord): LongWord;
var
  Last: PEhciIsoDescriptor;
begin
  Last := LastInFrame(Schedule, Frame);
  if Last = nil then
    Result := Schedule.FrameList[Frame]
  else
    Result := Last^.Hardware[0];
end;

procedure EhciSetFrameTree(var Schedule: TEhciIsoSchedule; Frame, Value: LongWord);
var
  Last: PEhciIsoDescriptor;
begin
  Last := LastInFrame(Schedule, Frame);
  if Last = nil then
    Schedule.FrameList[Frame] := Value
  else
    Last^.Hardware[0] := Value;
end;

procedure Barrier(const Schedule: TEhciIsoSchedule);
begin
  if Schedule.Barrier <> nil then
    Schedule.Barrier();
end;

procedure NoteLinked(var Schedule: TEhciIsoSchedule);
begin
  Inc(Schedule.LinkedCount);
  if (Schedule.LinkedCount = 1) and (Schedule.BusyChanged <> nil) then
    Schedule.BusyChanged(Schedule.BusyContext, True);
end;

procedure NoteUnlinked(var Schedule: TEhciIsoSchedule);
begin
  if Schedule.LinkedCount > 0 then
    Dec(Schedule.LinkedCount);
  if (Schedule.LinkedCount = 0) and (Schedule.BusyChanged <> nil) then
    Schedule.BusyChanged(Schedule.BusyContext, False);
end;

{ itd_link: after the frame's other iTDs and siTDs, before its queue
  heads. }
procedure LinkItd(var Schedule: TEhciIsoSchedule; Frame: LongWord; Descriptor: PEhciIsoDescriptor);
var
  Last: PEhciIsoDescriptor;
begin
  Last := LastInFrame(Schedule, Frame);
  Descriptor^.NextInFrame := nil;
  if Last = nil then
    Descriptor^.Hardware[ItdNextWord] := Schedule.FrameList[Frame]
  else
    Descriptor^.Hardware[ItdNextWord] := Last^.Hardware[0];
  Descriptor^.Frame := Frame;
  Descriptor^.Linked := True;
  Barrier(Schedule);
  if Last = nil then
  begin
    Schedule.Shadow[Frame] := Descriptor;
    Schedule.FrameList[Frame] := Descriptor^.Bus or EhciTypeItd;
  end
  else
  begin
    Last^.NextInFrame := Descriptor;
    Last^.Hardware[0] := Descriptor^.Bus or EhciTypeItd;
  end;
  NoteLinked(Schedule);
end;

{ sitd_link: first in the frame. }
procedure LinkSitd(var Schedule: TEhciIsoSchedule; Frame: LongWord; Descriptor: PEhciIsoDescriptor);
begin
  Descriptor^.NextInFrame := Schedule.Shadow[Frame];
  Descriptor^.Hardware[SitdNextWord] := Schedule.FrameList[Frame];
  Descriptor^.Frame := Frame;
  Descriptor^.Linked := True;
  Schedule.Shadow[Frame] := Descriptor;
  Barrier(Schedule);
  Schedule.FrameList[Frame] := Descriptor^.Bus or EhciTypeSitd;
  NoteLinked(Schedule);
end;

{ What the link before a descriptor taken out of its frame now holds:
  its next, or the dummy queue head where the frame would end. }
function LinkAfterRemoval(const Schedule: TEhciIsoSchedule; Descriptor: PEhciIsoDescriptor): LongWord;
begin
  Result := Descriptor^.Hardware[0];
  if Schedule.UsesDummy and (Result = EhciListEnd) then
    Result := Schedule.DummyEntry;
end;

procedure UnlinkFromFrame(var Schedule: TEhciIsoSchedule; Descriptor: PEhciIsoDescriptor);
var
  Previous: PEhciIsoDescriptor;
  Here: PEhciIsoDescriptor;
begin
  if not Descriptor^.Linked then
    Exit;
  Previous := nil;
  Here := Schedule.Shadow[Descriptor^.Frame];
  while (Here <> nil) and (Here <> Descriptor) do
  begin
    Previous := Here;
    Here := Here^.NextInFrame;
  end;
  if Here = Descriptor then
  begin
    if Previous = nil then
    begin
      Schedule.Shadow[Descriptor^.Frame] := Descriptor^.NextInFrame;
      Schedule.FrameList[Descriptor^.Frame] := LinkAfterRemoval(Schedule, Descriptor);
    end
    else
    begin
      Previous^.NextInFrame := Descriptor^.NextInFrame;
      Previous^.Hardware[0] := LinkAfterRemoval(Schedule, Descriptor);
    end;
    Barrier(Schedule);
  end;
  Descriptor^.NextInFrame := nil;
  Descriptor^.Linked := False;
  NoteUnlinked(Schedule);
end;

{ --- Streams ----------------------------------------------------------------------- }

procedure PutFree(var Stream: TEhciIsoStream; Descriptor: PEhciIsoDescriptor);
begin
  if Descriptor^.IsFree then
    Exit;
  Descriptor^.IsFree := True;
  Descriptor^.NextFree := nil;
  if Stream.FreeLast = nil then
    Stream.FreeFirst := Descriptor
  else
    Stream.FreeLast^.NextFree := Descriptor;
  Stream.FreeLast := Descriptor;
end;

{ The oldest free descriptor not finished in frame NowFrame or
  ThisFrame (the controller may still hold one finished there). }
function TakeFree(var Stream: TEhciIsoStream; NowFrame, ThisFrame: LongWord): PEhciIsoDescriptor;
var
  Previous: PEhciIsoDescriptor;
begin
  Previous := nil;
  Result := Stream.FreeFirst;
  while (Result <> nil) and ((Result^.Frame = NowFrame) or (Result^.Frame = ThisFrame)) do
  begin
    Previous := Result;
    Result := Result^.NextFree;
  end;
  if Result = nil then
    Exit;
  if Previous = nil then
    Stream.FreeFirst := Result^.NextFree
  else
    Previous^.NextFree := Result^.NextFree;
  if Stream.FreeLast = Result then
    Stream.FreeLast := Previous;
  Result^.NextFree := nil;
  Result^.IsFree := False;
end;

procedure InitializeEhciIsoStream(out Stream: TEhciIsoStream; const Shape: TEhciIsoShape; Limit,
  InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer; Descriptors: PByte;
  DescriptorBus: LongWord; DescriptorCount: Integer);
var
  Index: Integer;
begin
  ZeroMemory(@Stream, SizeOf(Stream));
  Stream.Shape := Shape;
  Stream.Routines := Routines;
  Stream.Context := Context;
  if Limit < 1 then
    Limit := 1;
  if Limit > MaximumIsochronousPackets then
    Limit := MaximumIsochronousPackets;
  Stream.Limit := Limit;
  if InterruptEvery < 1 then
    InterruptEvery := 1;
  Stream.InterruptEvery := InterruptEvery;
  Stream.NextMicroframe := NoFrame;
  if DescriptorCount > MaximumEhciIsoDescriptors then
    DescriptorCount := MaximumEhciIsoDescriptors;
  Stream.DescriptorCount := DescriptorCount;
  for Index := 0 to DescriptorCount - 1 do
  begin
    Stream.Descriptors[Index].Hardware := PLongWord(Descriptors + Index * EhciIsoDescriptorBytes);
    Stream.Descriptors[Index].Bus := DescriptorBus + LongWord(Index * EhciIsoDescriptorBytes);
    Stream.Descriptors[Index].Stream := @Stream;
    Stream.Descriptors[Index].IsSplit := not Shape.IsHighSpeed;
    Stream.Descriptors[Index].Frame := NoFrame;
    PutFree(Stream, @Stream.Descriptors[Index]);
  end;
end;

function SlotAt(const Stream: TEhciIsoStream; Position: Integer): Integer;
begin
  Result := (Stream.Head + Position) mod MaximumIsochronousPackets;
end;

{ The finished packets at the head told to the class driver, oldest
  first. }
procedure DeliverFinished(var Stream: TEhciIsoStream);
var
  Slot: Integer;
  Tag: QWord;
  Status: TIsochronousPacketStatus;
  Moved: LongWord;
begin
  while Stream.Count > 0 do
  begin
    Slot := Stream.Head;
    if Stream.Packets[Slot].State <> EhciIsoPacketFinished then
      Break;
    Tag := Stream.Packets[Slot].Packet.Tag;
    Status := Stream.Packets[Slot].Status;
    Moved := Stream.Packets[Slot].Moved;
    Stream.Packets[Slot].State := EhciIsoPacketEmpty;
    Stream.Head := (Stream.Head + 1) mod MaximumIsochronousPackets;
    Dec(Stream.Count);
    if Stream.Routines.PacketDone <> nil then
      Stream.Routines.PacketDone(Stream.Context, Tag, Status, Moved);
  end;
end;

procedure FinishSlot(var Stream: TEhciIsoStream; Slot: Integer; Status: TIsochronousPacketStatus; Moved: LongWord);
begin
  Stream.Packets[Slot].State := EhciIsoPacketFinished;
  Stream.Packets[Slot].Status := Status;
  Stream.Packets[Slot].Moved := Moved;
end;

procedure PrepareOutPieces(var Stream: TEhciIsoStream; const Packet: TIsochronousPacket);
var
  Piece: Integer;
begin
  if Stream.Shape.IsInput or (Stream.PrepareOut = nil) then
    Exit;
  for Piece := 0 to Packet.PieceCount - 1 do
    if Packet.Physical[Piece] <> 0 then
      Stream.PrepareOut(Stream.PrepareContext, Packet.Physical[Piece], Packet.Length[Piece]);
end;

procedure WriteItd(Descriptor: PEhciIsoDescriptor; const Fields: TEhciItdFields);
var
  Index: Integer;
begin
  for Index := 0 to 7 do
    Descriptor^.Hardware[ItdTransactionWord + Index] := Fields.Transactions[Index];
  for Index := 0 to 6 do
  begin
    Descriptor^.Hardware[ItdBufferWord + Index] := Fields.Buffers[Index];
    Descriptor^.Hardware[ItdBufferHighWord + Index] := Fields.BuffersHigh[Index];
  end;
end;

procedure WriteSitd(Descriptor: PEhciIsoDescriptor; const Fields: TEhciSitdFields);
begin
  Descriptor^.Hardware[SitdEndpointWord] := Fields.Endpoint;
  Descriptor^.Hardware[SitdMicroframesWord] := Fields.Microframes;
  Descriptor^.Hardware[SitdResultsWord] := Fields.Results;
  Descriptor^.Hardware[SitdBufferWord] := Fields.Buffers[0];
  Descriptor^.Hardware[SitdBufferWord + 1] := Fields.Buffers[1];
  Descriptor^.Hardware[SitdBackPointerWord] := EhciListEnd;
  Descriptor^.Hardware[SitdBufferHighWord] := Fields.BuffersHigh[0];
  Descriptor^.Hardware[SitdBufferHighWord + 1] := Fields.BuffersHigh[1];
end;

procedure ClearSlots(Descriptor: PEhciIsoDescriptor);
var
  Index: Integer;
begin
  for Index := 0 to 7 do
    Descriptor^.Slots[Index] := -1;
end;

function FillEhciIsoStream(var Schedule: TEhciIsoSchedule; var Stream: TEhciIsoStream; Now: LongWord): Boolean;
var
  Modulus: LongWord;
  First: Integer;
  Pulled: Integer;
  Slot: Integer;
  Index: Integer;
  Packet: TIsochronousPacket;
  IsEmpty: Boolean;
  IsNew: Boolean;
  Start: LongWord;
  Next: LongWord;
  Frame: LongWord;
  Microframe: LongWord;
  ThisFrame: LongWord;
  Descriptor: PEhciIsoDescriptor;
  ItdFields: TEhciItdFields;
  SitdFields: TEhciSitdFields;
  Interrupt: Boolean;
  Ran: Boolean;
begin
  Result := False;
  if not Stream.Streaming or (Stream.Shape.Periodic.Phase = NoFrame) then
    Exit;
  Modulus := Schedule.FrameListSize shl 3;
  Now := Now and (Modulus - 1);
  ThisFrame := (Now shr 3) and (Schedule.FrameListSize - 1);
  { The class driver's packets, up to the limit. }
  First := Stream.Count;
  Pulled := 0;
  Ran := False;
  while Stream.Count < Stream.Limit do
  begin
    if not Stream.Routines.NextPacket(Stream.Context, Packet) then
    begin
      Ran := True;
      Break;
    end;
    Slot := SlotAt(Stream, Stream.Count);
    Stream.Packets[Slot].Packet := Packet;
    Stream.Packets[Slot].Total := PacketTotal(Packet);
    Stream.Packets[Slot].State := EhciIsoPacketPending;
    Inc(Stream.Count);
    Inc(Pulled);
  end;
  if Pulled = 0 then
    Exit;
  { iso_stream_schedule: a stream with nothing linked starts afresh at
    its phase; the scan's base is now if nothing at all is linked. }
  IsEmpty := Stream.LinkedCount = 0;
  IsNew := IsEmpty;
  if IsNew then
    Stream.NextMicroframe := (Stream.Shape.Periodic.Phase shl 3) + Stream.Shape.Periodic.PhaseMicroframe;
  if Schedule.LinkedCount = 0 then
    Schedule.LastFrame := Now shr 3;
  if not EhciIsoStart(IsNew, IsEmpty, Stream.NextMicroframe, Stream.Shape.Microperiod,
     LongWord(Pulled) * Stream.Shape.Microperiod, Now, Schedule.Threshold, Schedule.LastFrame, Modulus, Start) then
  begin
    for Index := First to First + Pulled - 1 do
      FinishSlot(Stream, SlotAt(Stream, Index), IsochronousPacketFailed, 0);
    DeliverFinished(Stream);
    Exit;
  end;
  { itd_link_urb and sitd_link_urb. }
  Next := Start;
  Descriptor := nil;
  EhciInitializeItd(Stream.Shape, ItdFields);
  for Index := First to First + Pulled - 1 do
  begin
    Slot := SlotAt(Stream, Index);
    Microframe := Next and 7;
    Frame := (Next shr 3) and (Schedule.FrameListSize - 1);
    Interrupt := ((Stream.Queued + 1) mod QWord(Stream.InterruptEvery) = 0) or
      ((Index = First + Pulled - 1) and Ran);
    PrepareOutPieces(Stream, Stream.Packets[Slot].Packet);
    if Stream.Shape.IsHighSpeed then
    begin
      { A filled iTD goes in when the next packet is in another frame
        or it has no buffer pointer left. }
      if (Descriptor <> nil) and ((Descriptor^.Frame <> Frame) or
         not EhciItdAddPacket(ItdFields, Microframe, Stream.Packets[Slot].Packet, Interrupt)) then
      begin
        WriteItd(Descriptor, ItdFields);
        LinkItd(Schedule, Descriptor^.Frame, Descriptor);
        Inc(Stream.LinkedCount);
        Descriptor := nil;
      end;
      if Descriptor = nil then
      begin
        Descriptor := TakeFree(Stream, Schedule.NowFrame, ThisFrame);
        if Descriptor <> nil then
        begin
          ClearSlots(Descriptor);
          Descriptor^.Frame := Frame;
          ZeroMemory(Descriptor^.Hardware, ItdWords * SizeOf(LongWord));
          Descriptor^.Hardware[ItdNextWord] := EhciListEnd;
          EhciInitializeItd(Stream.Shape, ItdFields);
          if not EhciItdAddPacket(ItdFields, Microframe, Stream.Packets[Slot].Packet, Interrupt) then
          begin
            { A packet no iTD can carry. }
            Descriptor^.Frame := NoFrame;
            PutFree(Stream, Descriptor);
            Descriptor := nil;
            FinishSlot(Stream, Slot, IsochronousPacketFailed, 0);
          end;
        end
        else
          FinishSlot(Stream, Slot, IsochronousPacketFailed, 0);
      end;
      if (Descriptor <> nil) and (Stream.Packets[Slot].State = EhciIsoPacketPending) then
      begin
        Descriptor^.Slots[Microframe] := Slot;
        Stream.Packets[Slot].State := EhciIsoPacketLinked;
      end;
    end
    else
    begin
      Descriptor := TakeFree(Stream, Schedule.NowFrame, ThisFrame);
      if (Descriptor <> nil) and EhciFillSitd(Stream.Shape, Stream.Packets[Slot].Packet, Interrupt, SitdFields) then
      begin
        ClearSlots(Descriptor);
        ZeroMemory(Descriptor^.Hardware, SitdWords * SizeOf(LongWord));
        WriteSitd(Descriptor, SitdFields);
        Descriptor^.Slots[0] := Slot;
        Stream.Packets[Slot].State := EhciIsoPacketLinked;
        LinkSitd(Schedule, Frame, Descriptor);
        Inc(Stream.LinkedCount);
      end
      else
      begin
        if Descriptor <> nil then
          PutFree(Stream, Descriptor);
        FinishSlot(Stream, Slot, IsochronousPacketFailed, 0);
      end;
      Descriptor := nil;
    end;
    Inc(Stream.Queued);
    Next := (Next + Stream.Shape.Microperiod) and (Modulus - 1);
  end;
  if Descriptor <> nil then
  begin
    WriteItd(Descriptor, ItdFields);
    LinkItd(Schedule, Descriptor^.Frame, Descriptor);
    Inc(Stream.LinkedCount);
  end;
  Stream.NextMicroframe := Next;
  DeliverFinished(Stream);
  Result := True;
end;

{ itd_complete and sitd_complete: the descriptor's packets finished, it
  goes to the end of the free list. }
procedure CompleteDescriptor(Descriptor: PEhciIsoDescriptor);
var
  Stream: PEhciIsoStream;
  Microframe: Integer;
  Slot: Integer;
  Moved: LongWord;
  Status: TIsochronousPacketStatus;
begin
  Stream := Descriptor^.Stream;
  if Descriptor^.IsSplit then
  begin
    Slot := Descriptor^.Slots[0];
    if Slot >= 0 then
    begin
      Status := EhciSitdPacketStatus(Descriptor^.Hardware[SitdResultsWord], Stream^.Packets[Slot].Total, Moved);
      FinishSlot(Stream^, Slot, Status, Moved);
    end;
  end
  else
    for Microframe := 0 to 7 do
    begin
      Slot := Descriptor^.Slots[Microframe];
      if Slot < 0 then
        Continue;
      Status := EhciItdPacketStatus(Descriptor^.Hardware[ItdTransactionWord + Microframe], Moved);
      Descriptor^.Hardware[ItdTransactionWord + Microframe] := 0;
      FinishSlot(Stream^, Slot, Status, Moved);
    end;
  ClearSlots(Descriptor);
  if Stream^.LinkedCount > 0 then
    Dec(Stream^.LinkedCount);
  PutFree(Stream^, Descriptor);
  DeliverFinished(Stream^);
end;

function IsStillActive(Descriptor: PEhciIsoDescriptor): Boolean;
var
  Microframe: Integer;
begin
  if Descriptor^.IsSplit then
    Exit((Descriptor^.Hardware[SitdResultsWord] and SitdActive) <> 0);
  for Microframe := 0 to 7 do
    if (Descriptor^.Hardware[ItdTransactionWord + Microframe] and ItdActive) <> 0 then
      Exit(True);
  Result := False;
end;

procedure ScanEhciIsochronous(var Schedule: TEhciIsoSchedule; Now: LongWord; Live: Boolean);
var
  Mask: LongWord;
  NowFrame: LongWord;
  Frame: LongWord;
  Previous: PEhciIsoDescriptor;
  Here: PEhciIsoDescriptor;
  Next: PEhciIsoDescriptor;
  Skip: Boolean;
  Scanned: LongWord;
begin
  if Schedule.LinkedCount = 0 then
    Exit;
  Mask := Schedule.FrameListSize - 1;
  if Live then
    NowFrame := (Now shr 3) and Mask
  else
    NowFrame := (Schedule.LastFrame - 1) and Mask;
  Schedule.NowFrame := NowFrame;
  Frame := Schedule.LastFrame and Mask;
  Scanned := 0;
  repeat
    Previous := nil;
    Here := Schedule.Shadow[Frame];
    while Here <> nil do
    begin
      Next := Here^.NextInFrame;
      { Still active in the frame now (a siTD's complete splits may run
        into the next frame): left for later. }
      if Here^.IsSplit then
        Skip := Live and ((Frame = NowFrame) or (((Frame + 1) and Mask) = NowFrame)) and IsStillActive(Here)
      else
        Skip := Live and (Frame = NowFrame) and IsStillActive(Here);
      if Skip then
        Previous := Here
      else
      begin
        { Out of the schedule, then finished. }
        if Previous = nil then
        begin
          Schedule.Shadow[Frame] := Next;
          Schedule.FrameList[Frame] := LinkAfterRemoval(Schedule, Here);
        end
        else
        begin
          Previous^.NextInFrame := Next;
          Previous^.Hardware[0] := LinkAfterRemoval(Schedule, Here);
        end;
        Barrier(Schedule);
        Here^.NextInFrame := nil;
        Here^.Linked := False;
        NoteUnlinked(Schedule);
        CompleteDescriptor(Here);
      end;
      Here := Next;
    end;
    if Frame = NowFrame then
      Break;
    { The last frame may still have active siTDs. }
    Schedule.LastFrame := Frame;
    Frame := (Frame + 1) and Mask;
    Inc(Scanned);
  until Scanned > Schedule.FrameListSize;
end;

procedure FinishStoppedEhciIsoStream(var Schedule: TEhciIsoSchedule; var Stream: TEhciIsoStream);
var
  Index: Integer;
  Microframe: Integer;
  Slot: Integer;
  Descriptor: PEhciIsoDescriptor;
begin
  Stream.Streaming := False;
  for Index := 0 to Stream.DescriptorCount - 1 do
  begin
    Descriptor := @Stream.Descriptors[Index];
    if not Descriptor^.Linked then
      Continue;
    UnlinkFromFrame(Schedule, Descriptor);
    for Microframe := 0 to 7 do
    begin
      Slot := Descriptor^.Slots[Microframe];
      if Slot >= 0 then
        FinishSlot(Stream, Slot, IsochronousPacketStopped, 0);
    end;
    ClearSlots(Descriptor);
    PutFree(Stream, Descriptor);
  end;
  Stream.LinkedCount := 0;
  { Anything else still counted (none should be) goes too. }
  for Index := 0 to Stream.Count - 1 do
  begin
    Slot := SlotAt(Stream, Index);
    if Stream.Packets[Slot].State <> EhciIsoPacketFinished then
      FinishSlot(Stream, Slot, IsochronousPacketStopped, 0);
  end;
  DeliverFinished(Stream);
end;

procedure ReleaseEhciIsoStream(var Stream: TEhciIsoStream);
begin
  Stream.Streaming := False;
  ZeroMemory(@Stream.Routines, SizeOf(Stream.Routines));
  Stream.Context := nil;
end;

function EhciIsoPacketsInFlight(const Stream: TEhciIsoStream): Integer;
begin
  Result := Stream.Count;
end;

end.
