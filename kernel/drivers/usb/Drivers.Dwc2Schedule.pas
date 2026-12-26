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
  DWC2's periodic scheduler, as Linux 7.3.7's drivers/usb/dwc2/
  hcd_queue.c with params.uframe_sched (always on): the high speed
  bitmap of 8 microframes of 100 us, the low speed bitmaps of one
  frame of 36 slices of 25 us (the root port's, and one per TT or per
  TT port of a multi-TT hub), pmap_schedule and pmap_unschedule,
  dwc2_uframe_schedule (high speed, low/full speed on the root port,
  and split transactions through a TT with their start and complete
  splits laid out by dwc2_uframe_schedule_split), dwc2_qh_init's
  timing, dwc2_pick_first_frame, dwc2_next_periodic_start,
  dwc2_next_for_periodic_split, and hcd.h's frame number arithmetic.

  Plain Pascal with no kernel dependencies: the host test
  (tools/UsbDescriptorTest) checks it; Drivers.Dwc2 keeps one
  TDwc2PeriodicTiming per periodic endpoint.
}
unit Drivers.Dwc2Schedule;

{$mode objfpc}

interface

const
  { core.h's DWC2_HS_PERIODIC_US_PER_UFRAME, DWC2_HS_SCHEDULE_UFRAMES,
    DWC2_US_PER_SLICE, DWC2_SLICES_PER_UFRAME,
    DWC2_LS_PERIODIC_SLICES_PER_FRAME, DWC2_LS_SCHEDULE_FRAMES. }
  HighSpeedMicrosecondsPerMicroframe = 100;
  HighSpeedScheduleMicroframes = 8;
  HighSpeedScheduleBits = HighSpeedMicrosecondsPerMicroframe * HighSpeedScheduleMicroframes;
  MicrosecondsPerSlice = 25;
  SlicesPerMicroframe = 5;
  LowSpeedSlicesPerFrame = 36;
  LowSpeedScheduleFrames = 1;
  LowSpeedScheduleSlices = LowSpeedScheduleFrames * LowSpeedSlicesPerFrame;
  { The bytes a full speed microframe carries through a TT. }
  SplitBytesPerMicroframe = 188;
  { hcd.h's HFNUM_MAX_FRNUM. }
  FrameNumberMask = $3FFF;

  { USB_ENDPOINT_XFER_* (Drivers.Dwc2Registers' Endpoint*). }
  ScheduleEndpointIsochronous = 1;
  ScheduleEndpointInterrupt = 3;
  { Drivers.UsbTopology's speeds. }
  ScheduleSpeedFull = 1;
  ScheduleSpeedLow = 2;
  ScheduleSpeedHigh = 3;

type
  THighSpeedBitmap = array[0..(HighSpeedScheduleBits + 31) div 32 - 1] of LongWord;
  PHighSpeedBitmap = ^THighSpeedBitmap;
  TLowSpeedBitmap = array[0..(LowSpeedScheduleSlices + 31) div 32 - 1] of LongWord;
  PLowSpeedBitmap = ^TLowSpeedBitmap;

  { struct dwc2_hs_transfer_time. }
  THighSpeedTransferTime = record
    StartMicroseconds: LongInt;
    DurationMicroseconds: LongInt;
  end;

  { The scheduling part of struct dwc2_qh. }
  TDwc2PeriodicTiming = record
    EndpointType: LongWord;
    IsInput: Boolean;
    DeviceSpeed: LongWord;
    DoSplit: Boolean;
    MaximumPacket: LongWord;
    Multiplier: LongWord;
    HostMicroseconds: LongInt;
    DeviceMicroseconds: LongInt;
    DeviceInterval: LongWord;
    HostInterval: LongWord;
    ScheduleLowSpeed: Boolean;
    HighSpeedTransferCount: LongInt;
    HighSpeedTransfers: array[0..HighSpeedScheduleMicroframes - 1] of THighSpeedTransferTime;
    LowSpeedStartSlice: LongInt;
    { The low speed bitmap: the TT's (of its port for a multi-TT hub)
      or the root port's; nil without one. }
    LowSpeedMap: PLowSpeedBitmap;
    NextActiveFrame: Word;
    StartActiveFrame: Word;
  end;

{ Frame numbers (hcd.h's dwc2_frame_num_le, _gt, _inc, _dec,
  dwc2_full_frame_num, dwc2_micro_frame_num). }
function FrameNumberLessOrEqual(First, Second: Word): Boolean;
function FrameNumberGreater(First, Second: Word): Boolean;
function FrameNumberIncrement(Frame, Increment: Word): Word;
function FrameNumberDecrement(Frame, Decrement: Word): Word;
function FullFrameNumber(Frame: Word): Word;
function MicroframeNumber(Frame: Word): Word;
function GreatestCommonDivisor(First, Second: LongWord): LongWord;

{ Bitmaps of Bits bits. }
procedure SetBits(Map: PLongWord; Start, Count: LongInt);
procedure ClearBits(Map: PLongWord; Start, Count: LongInt);
function BitIsSet(Map: PLongWord; Index: LongInt): Boolean;
{ bitmap_find_next_zero_area with no alignment: the first Count clear
  bits from Start that end before Size, or a value of Size or more. }
function FindNextZeroArea(Map: PLongWord; Size, Start, Count: LongInt): LongInt;
{ pmap_schedule: the first bit, or -1 (ENOSPC). }
function MapSchedule(Map: PLongWord; BitsPerPeriod, PeriodsInMap, BitCount, Interval, Start: LongInt;
  OnlyOnePeriod: Boolean): LongInt;
procedure MapUnschedule(Map: PLongWord; BitsPerPeriod, PeriodsInMap, BitCount, Interval, Start: LongInt);

{ dwc2_qh_init's periodic part: the endpoint of type EndpointType,
  speed DeviceSpeed, behind a root port of speed PortSpeed (both
  Drivers.UsbTopology's), packets MaximumPacket times Multiplier, URB
  interval Interval (frames below high speed, microframes at it), the
  TT's think time ThinkTime (ns) and map; LowSpeedMap nil means none
  (Linux's missing dwc_tt). }
procedure InitPeriodicTiming(out Timing: TDwc2PeriodicTiming; EndpointType: LongWord; IsInput: Boolean;
  DeviceSpeed, PortSpeed, MaximumPacket, Multiplier, Interval, ThinkTime: LongWord; LowSpeedMap: PLowSpeedBitmap);
{ dwc2_uframe_schedule: True when it found room (HighSpeedMap is the
  controller's). }
function ScheduleMicroframes(var Timing: TDwc2PeriodicTiming; HighSpeedMap: PHighSpeedBitmap): Boolean;
{ dwc2_uframe_unschedule. }
procedure UnscheduleMicroframes(var Timing: TDwc2PeriodicTiming; HighSpeedMap: PHighSpeedBitmap);
{ dwc2_pick_first_frame for the (micro)frame number FrameNumber. }
procedure PickFirstFrame(var Timing: TDwc2PeriodicTiming; FrameNumber: Word);
{ dwc2_next_periodic_start and dwc2_next_for_periodic_split: the frames
  missed. }
function NextPeriodicStart(var Timing: TDwc2PeriodicTiming; FrameNumber: Word): LongInt;
function NextForPeriodicSplit(var Timing: TDwc2PeriodicTiming; FrameNumber: Word): LongInt;
{ dwc2_check_periodic_bandwidth: the microseconds already claimed
  PeriodicMicroseconds leave room. }
function PeriodicBandwidthAvailable(const Timing: TDwc2PeriodicTiming; PeriodicMicroseconds: LongInt): Boolean;
{ dwc2_periodic_channel_available. }
function PeriodicChannelAvailable(HostChannels, PeriodicChannels, NonPeriodicChannels: LongInt): Boolean;
{ HS_USECS_ISO. }
function HighSpeedIsochronousMicroseconds(Bytes: LongWord): LongInt;

implementation

uses
  Drivers.EhciRules;

{ Zeroes Count bytes at Start (the kernel has no FillChar; host tests
  use these units too). }
procedure ZeroBytes(Start: Pointer; Count: PtrUInt);
var
  Cursor: PByte;
begin
  Cursor := PByte(Start);
  while Count > 0 do
  begin
    Cursor^ := 0;
    Inc(Cursor);
    Dec(Count);
  end;
end;

function FrameNumberLessOrEqual(First, Second: Word): Boolean;
begin
  Result := ((LongInt(Second) - LongInt(First)) and FrameNumberMask) <= (FrameNumberMask shr 1);
end;

function FrameNumberGreater(First, Second: Word): Boolean;
begin
  Result := (First <> Second) and (((LongInt(First) - LongInt(Second)) and FrameNumberMask) < (FrameNumberMask shr 1));
end;

function FrameNumberIncrement(Frame, Increment: Word): Word;
begin
  Result := (LongWord(Frame) + Increment) and FrameNumberMask;
end;

function FrameNumberDecrement(Frame, Decrement: Word): Word;
begin
  Result := (LongWord(Frame) + FrameNumberMask + 1 - Decrement) and FrameNumberMask;
end;

function FullFrameNumber(Frame: Word): Word;
begin
  Result := (Frame and FrameNumberMask) shr 3;
end;

function MicroframeNumber(Frame: Word): Word;
begin
  Result := Frame and 7;
end;

function GreatestCommonDivisor(First, Second: LongWord): LongWord;
var
  Remainder: LongWord;
begin
  while Second <> 0 do
  begin
    Remainder := First mod Second;
    First := Second;
    Second := Remainder;
  end;
  Result := First;
end;

function DivideRoundUp(Value, Divisor: LongInt): LongInt;
begin
  Result := (Value + Divisor - 1) div Divisor;
end;

procedure SetBits(Map: PLongWord; Start, Count: LongInt);
var
  Index: LongInt;
begin
  Index := Start;
  while Index < Start + Count do
  begin
    Map[Index shr 5] := Map[Index shr 5] or (LongWord(1) shl (Index and 31));
    Inc(Index);
  end;
end;

procedure ClearBits(Map: PLongWord; Start, Count: LongInt);
var
  Index: LongInt;
begin
  Index := Start;
  while Index < Start + Count do
  begin
    Map[Index shr 5] := Map[Index shr 5] and not (LongWord(1) shl (Index and 31));
    Inc(Index);
  end;
end;

function BitIsSet(Map: PLongWord; Index: LongInt): Boolean;
begin
  Result := (Map[Index shr 5] and (LongWord(1) shl (Index and 31))) <> 0;
end;

function FindNextZeroArea(Map: PLongWord; Size, Start, Count: LongInt): LongInt;
var
  Index, Ending: LongInt;
begin
  { find_next_zero_bit, then the end of the area must fit, then
    find_next_bit inside it: the next clear bit after a set one. }
  Index := Start;
  while True do
  begin
    while (Index < Size) and BitIsSet(Map, Index) do
      Inc(Index);
    Ending := Index + Count;
    if Ending > Size then
      Exit(Ending);
    Result := Index;
    while (Result < Ending) and not BitIsSet(Map, Result) do
      Inc(Result);
    if Result >= Ending then
      Exit(Index);
    Index := Result + 1;
  end;
end;

function MapSchedule(Map: PLongWord; BitsPerPeriod, PeriodsInMap, BitCount, Interval, Start: LongInt;
  OnlyOnePeriod: Boolean): LongInt;
var
  IntervalBits, ToReserve, FirstEnd, Ending, Index, IthStart, IthEnd, Found: LongInt;
begin
  if BitCount > BitsPerPeriod then
    Exit(-1);
  Interval := GreatestCommonDivisor(Interval, PeriodsInMap);
  IntervalBits := BitsPerPeriod * Interval;
  ToReserve := PeriodsInMap div Interval;
  if Start >= IntervalBits then
    Exit(-1);
  if OnlyOnePeriod then
    FirstEnd := (Start div BitsPerPeriod + 1) * BitsPerPeriod
  else
    FirstEnd := IntervalBits;
  while Start + BitCount <= FirstEnd do
  begin
    Ending := (Start div BitsPerPeriod + 1) * BitsPerPeriod;
    Start := FindNextZeroArea(Map, Ending, Start, BitCount);
    if Start >= Ending then
    begin
      Start := Ending;
      Continue;
    end;
    Index := 1;
    while Index < ToReserve do
    begin
      IthStart := Start + IntervalBits * Index;
      IthEnd := Ending + IntervalBits * Index;
      Found := FindNextZeroArea(Map, IthStart + BitCount, IthStart, BitCount);
      if Found = IthStart then
      begin
        Inc(Index);
        Continue;
      end;
      IthStart := FindNextZeroArea(Map, IthEnd, IthStart, BitCount);
      if IthStart >= IthEnd then
        Start := Ending
      else
        Start := IthStart - IntervalBits * Index;
      Break;
    end;
    if Index = ToReserve then
      Break;
  end;
  if Start + BitCount > FirstEnd then
    Exit(-1);
  for Index := 0 to ToReserve - 1 do
    SetBits(Map, Start + IntervalBits * Index, BitCount);
  Result := Start;
end;

procedure MapUnschedule(Map: PLongWord; BitsPerPeriod, PeriodsInMap, BitCount, Interval, Start: LongInt);
var
  IntervalBits, ToRelease, Index: LongInt;
begin
  Interval := GreatestCommonDivisor(Interval, PeriodsInMap);
  IntervalBits := BitsPerPeriod * Interval;
  ToRelease := PeriodsInMap div Interval;
  for Index := 0 to ToRelease - 1 do
    ClearBits(Map, Start + IntervalBits * Index, BitCount);
end;

function HighSpeedIsochronousMicroseconds(Bytes: LongWord): LongInt;
begin
  Result := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(ScheduleSpeedHigh, False, True, Bytes));
end;

procedure InitPeriodicTiming(out Timing: TDwc2PeriodicTiming; EndpointType: LongWord; IsInput: Boolean;
  DeviceSpeed, PortSpeed, MaximumPacket, Multiplier, Interval, ThinkTime: LongWord; LowSpeedMap: PLowSpeedBitmap);
var
  HostSpeed, DeviceNanoseconds, Bytes: LongWord;
  IsIsochronous: Boolean;
begin
  ZeroBytes(@Timing, SizeOf(Timing));
  Timing.EndpointType := EndpointType;
  Timing.IsInput := IsInput;
  Timing.DeviceSpeed := DeviceSpeed;
  Timing.DoSplit := (PortSpeed = ScheduleSpeedHigh) and (DeviceSpeed <> ScheduleSpeedHigh);
  Timing.MaximumPacket := MaximumPacket;
  Timing.Multiplier := Multiplier;
  Timing.LowSpeedMap := LowSpeedMap;
  Bytes := MaximumPacket * Multiplier;
  IsIsochronous := EndpointType = ScheduleEndpointIsochronous;
  if Timing.DoSplit then
    HostSpeed := ScheduleSpeedHigh
  else
    HostSpeed := DeviceSpeed;
  Timing.HostMicroseconds := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(HostSpeed, IsInput, IsIsochronous, Bytes));
  DeviceNanoseconds := UsbBusTimeNanoseconds(DeviceSpeed, IsInput, IsIsochronous, Bytes);
  if Timing.DoSplit and (LowSpeedMap <> nil) then
    Inc(DeviceNanoseconds, ThinkTime);
  Timing.DeviceMicroseconds := NanosecondsToMicroseconds(DeviceNanoseconds);
  Timing.DeviceInterval := Interval;
  if Timing.DoSplit then
    Timing.HostInterval := Interval * 8
  else
    Timing.HostInterval := Interval;
  Timing.ScheduleLowSpeed := (PortSpeed <> ScheduleSpeedHigh) or (LowSpeedMap <> nil);
  if Timing.DoSplit then
    Timing.HighSpeedTransferCount := -1
  else if DeviceSpeed = ScheduleSpeedHigh then
    Timing.HighSpeedTransferCount := 1
  else
    Timing.HighSpeedTransferCount := 0;
end;

function LowSpeedSchedule(var Timing: TDwc2PeriodicTiming; SearchSlice: LongInt): Boolean;
var
  Slice: LongInt;
begin
  if Timing.LowSpeedMap = nil then
    Exit(False);
  Slice := MapSchedule(PLongWord(Timing.LowSpeedMap), LowSpeedSlicesPerFrame, LowSpeedScheduleFrames,
    DivideRoundUp(Timing.DeviceMicroseconds, MicrosecondsPerSlice), Timing.DeviceInterval, SearchSlice, False);
  if Slice < 0 then
    Exit(False);
  Timing.LowSpeedStartSlice := Slice;
  Result := True;
end;

procedure LowSpeedUnschedule(var Timing: TDwc2PeriodicTiming);
begin
  if Timing.LowSpeedMap = nil then
    Exit;
  MapUnschedule(PLongWord(Timing.LowSpeedMap), LowSpeedSlicesPerFrame, LowSpeedScheduleFrames,
    DivideRoundUp(Timing.DeviceMicroseconds, MicrosecondsPerSlice), Timing.DeviceInterval, Timing.LowSpeedStartSlice);
end;

function HighSpeedSchedule(var Timing: TDwc2PeriodicTiming; HighSpeedMap: PHighSpeedBitmap; OnlyOnePeriod: Boolean;
  Index: LongInt): Boolean;
var
  Start: LongInt;
begin
  Start := MapSchedule(PLongWord(HighSpeedMap), HighSpeedMicrosecondsPerMicroframe, HighSpeedScheduleMicroframes,
    Timing.HighSpeedTransfers[Index].DurationMicroseconds, Timing.HostInterval,
    Timing.HighSpeedTransfers[Index].StartMicroseconds, OnlyOnePeriod);
  if Start < 0 then
    Exit(False);
  Timing.HighSpeedTransfers[Index].StartMicroseconds := Start;
  Result := True;
end;

procedure HighSpeedUnschedule(var Timing: TDwc2PeriodicTiming; HighSpeedMap: PHighSpeedBitmap; Index: LongInt);
begin
  MapUnschedule(PLongWord(HighSpeedMap), HighSpeedMicrosecondsPerMicroframe, HighSpeedScheduleMicroframes,
    Timing.HighSpeedTransfers[Index].DurationMicroseconds, Timing.HostInterval,
    Timing.HighSpeedTransfers[Index].StartMicroseconds);
end;

function Minimum(First, Second: LongInt): LongInt;
begin
  if First < Second then
    Result := First
  else
    Result := Second;
end;

function Maximum(First, Second: LongInt): LongInt;
begin
  if First > Second then
    Result := First
  else
    Result := Second;
end;

{ dwc2_uframe_schedule_split. }
function ScheduleSplit(var Timing: TDwc2PeriodicTiming; HighSpeedMap: PHighSpeedBitmap): Boolean;
var
  ByteCount, SearchSlice, IntervalInSchedule, StartMicroframe, StartSplitMicroframe, SecondMicroframe,
    RelativeMicroframe, FirstCount, MiddleCount, EndCount, FirstDataBytes, OtherDataBytes, Index, Last: LongInt;
  Scheduled: Boolean;
begin
  ByteCount := Timing.Multiplier * Timing.MaximumPacket;
  IntervalInSchedule := GreatestCommonDivisor(Timing.HostInterval, HighSpeedScheduleMicroframes);
  SearchSlice := 0;
  while SearchSlice < LowSpeedScheduleSlices do
  begin
    { Without a TT there is no low speed map (Linux warns and goes on
      with slice 0). }
    if Timing.ScheduleLowSpeed then
    begin
      if not LowSpeedSchedule(Timing, SearchSlice) then
        Exit(False);
    end;
    StartMicroframe := Timing.LowSpeedStartSlice div SlicesPerMicroframe;
    RelativeMicroframe := StartMicroframe mod 8;
    if RelativeMicroframe = 7 then
    begin
      if Timing.ScheduleLowSpeed then
        LowSpeedUnschedule(Timing);
      SearchSlice := (Timing.LowSpeedStartSlice div LowSpeedSlicesPerFrame + 1) * LowSpeedSlicesPerFrame;
      Continue;
    end;
    StartSplitMicroframe := (StartMicroframe + IntervalInSchedule - 1) mod IntervalInSchedule;
    if (Timing.EndpointType = ScheduleEndpointIsochronous) and not Timing.IsInput then
      SecondMicroframe := StartMicroframe
    else
      SecondMicroframe := StartMicroframe + 1;
    FirstDataBytes := SplitBytesPerMicroframe -
      DivideRoundUp(SplitBytesPerMicroframe * (Timing.LowSpeedStartSlice mod SlicesPerMicroframe), SlicesPerMicroframe);
    if FirstDataBytes > ByteCount then
      FirstDataBytes := ByteCount;
    OtherDataBytes := ByteCount - FirstDataBytes;
    { An OUT's first transfer must be whole ("avoiding broken 1st
      xfer"). }
    if not Timing.IsInput and (FirstDataBytes <> Minimum(SplitBytesPerMicroframe, ByteCount)) then
    begin
      if Timing.ScheduleLowSpeed then
        LowSpeedUnschedule(Timing);
      SearchSlice := (StartMicroframe + 1) * SlicesPerMicroframe;
      Continue;
    end;
    Timing.HighSpeedTransferCount := 1 + DivideRoundUp(OtherDataBytes, SplitBytesPerMicroframe);
    if Timing.EndpointType = ScheduleEndpointInterrupt then
    begin
      if RelativeMicroframe = 6 then
        Inc(Timing.HighSpeedTransferCount, 2)
      else
        Inc(Timing.HighSpeedTransferCount, 3);
      if Timing.IsInput then
      begin
        FirstCount := 4;
        MiddleCount := ByteCount;
        EndCount := ByteCount;
      end
      else
      begin
        FirstCount := FirstDataBytes;
        MiddleCount := Maximum(4, OtherDataBytes);
        EndCount := 4;
      end;
    end
    else if Timing.IsInput then
    begin
      Inc(Timing.HighSpeedTransferCount);
      Last := RelativeMicroframe + Timing.HighSpeedTransferCount + 1;
      if Last <= 6 then
        Inc(Timing.HighSpeedTransferCount, 2)
      else
        Inc(Timing.HighSpeedTransferCount, 1);
      if (Last >= 6) and (RelativeMicroframe = 0) then
        Dec(Timing.HighSpeedTransferCount);
      FirstCount := 4;
      MiddleCount := Minimum(SplitBytesPerMicroframe, ByteCount);
      EndCount := MiddleCount;
    end
    else
    begin
      FirstCount := FirstDataBytes;
      MiddleCount := Minimum(SplitBytesPerMicroframe, OtherDataBytes);
      EndCount := OtherDataBytes mod SplitBytesPerMicroframe;
    end;
    { Linux's hs_transfers has 8 entries; more would overrun it. }
    if Timing.HighSpeedTransferCount > HighSpeedScheduleMicroframes then
      Timing.HighSpeedTransferCount := HighSpeedScheduleMicroframes;
    Timing.HighSpeedTransfers[0].DurationMicroseconds := HighSpeedIsochronousMicroseconds(FirstCount);
    for Index := 1 to Timing.HighSpeedTransferCount - 2 do
      Timing.HighSpeedTransfers[Index].DurationMicroseconds := HighSpeedIsochronousMicroseconds(MiddleCount);
    if Timing.HighSpeedTransferCount > 1 then
      Timing.HighSpeedTransfers[Timing.HighSpeedTransferCount - 1].DurationMicroseconds :=
        HighSpeedIsochronousMicroseconds(EndCount);
    Timing.HighSpeedTransfers[0].StartMicroseconds := StartSplitMicroframe * HighSpeedMicrosecondsPerMicroframe;
    for Index := 1 to Timing.HighSpeedTransferCount - 1 do
      Timing.HighSpeedTransfers[Index].StartMicroseconds :=
        ((SecondMicroframe + Index - 1) mod HighSpeedScheduleMicroframes) * HighSpeedMicrosecondsPerMicroframe;
    Index := 0;
    Scheduled := True;
    while Index < Timing.HighSpeedTransferCount do
    begin
      if not HighSpeedSchedule(Timing, HighSpeedMap, True, Index) then
      begin
        Scheduled := False;
        Break;
      end;
      Inc(Index);
    end;
    if Scheduled then
      Break;
    { Linux unschedules from the failed index down, the failed one
      included, though pmap_schedule set none of its bits: that clears
      the bits other endpoints hold at its first guess. Only the
      transfers that were placed are taken back here. }
    while Index > 0 do
    begin
      Dec(Index);
      HighSpeedUnschedule(Timing, HighSpeedMap, Index);
    end;
    if Timing.ScheduleLowSpeed then
      LowSpeedUnschedule(Timing);
    SearchSlice := (StartMicroframe + 1) * SlicesPerMicroframe;
  end;
  Result := SearchSlice < LowSpeedScheduleSlices;
end;

function ScheduleMicroframes(var Timing: TDwc2PeriodicTiming; HighSpeedMap: PHighSpeedBitmap): Boolean;
begin
  if Timing.DeviceSpeed = ScheduleSpeedHigh then
  begin
    Timing.HighSpeedTransfers[0].StartMicroseconds := 0;
    Timing.HighSpeedTransfers[0].DurationMicroseconds := Timing.HostMicroseconds;
    Result := HighSpeedSchedule(Timing, HighSpeedMap, False, 0);
  end
  else if not Timing.DoSplit then
    Result := LowSpeedSchedule(Timing, 0)
  else
    Result := ScheduleSplit(Timing, HighSpeedMap);
end;

procedure UnscheduleMicroframes(var Timing: TDwc2PeriodicTiming; HighSpeedMap: PHighSpeedBitmap);
var
  Index: LongInt;
begin
  for Index := 0 to Timing.HighSpeedTransferCount - 1 do
    HighSpeedUnschedule(Timing, HighSpeedMap, Index);
  if Timing.ScheduleLowSpeed then
    LowSpeedUnschedule(Timing);
end;

procedure PickFirstFrame(var Timing: TDwc2PeriodicTiming; FrameNumber: Word);
var
  EarliestFrame, NextActiveFrame, RelativeFrame, Interval: Word;
begin
  EarliestFrame := FrameNumberIncrement(FrameNumber, 1);
  NextActiveFrame := EarliestFrame;
  if (Timing.DeviceSpeed = ScheduleSpeedHigh) or Timing.DoSplit then
  begin
    RelativeFrame := Timing.HighSpeedTransfers[0].StartMicroseconds div HighSpeedMicrosecondsPerMicroframe;
    Interval := GreatestCommonDivisor(Timing.HostInterval, HighSpeedScheduleMicroframes);
  end
  else
  begin
    RelativeFrame := Timing.LowSpeedStartSlice div LowSpeedSlicesPerFrame;
    Interval := GreatestCommonDivisor(Timing.HostInterval, LowSpeedScheduleFrames);
  end;
  NextActiveFrame := (NextActiveFrame div Interval) * Interval;
  NextActiveFrame := FrameNumberIncrement(NextActiveFrame, RelativeFrame);
  NextActiveFrame := FrameNumberDecrement(NextActiveFrame, 1);
  while FrameNumberGreater(EarliestFrame, NextActiveFrame) do
    NextActiveFrame := FrameNumberIncrement(NextActiveFrame, Interval);
  Timing.NextActiveFrame := NextActiveFrame;
  Timing.StartActiveFrame := NextActiveFrame;
end;

function NextPeriodicStart(var Timing: TDwc2PeriodicTiming; FrameNumber: Word): LongInt;
var
  Interval, PreviousFrame, IdealStart: Word;
  PeriodsInMap: LongWord;
begin
  Result := 0;
  Interval := Timing.HostInterval;
  PreviousFrame := FrameNumberDecrement(FrameNumber, 1);
  Timing.StartActiveFrame := FrameNumberIncrement(Timing.StartActiveFrame, Interval);
  if Interval < $1000 then
    if (Timing.StartActiveFrame = Timing.NextActiveFrame) or
       FrameNumberGreater(PreviousFrame, Timing.StartActiveFrame) then
    begin
      IdealStart := Timing.StartActiveFrame;
      if Timing.DoSplit or (Timing.DeviceSpeed = ScheduleSpeedHigh) then
        PeriodsInMap := HighSpeedScheduleMicroframes
      else
        PeriodsInMap := LowSpeedScheduleFrames;
      Interval := GreatestCommonDivisor(Interval, PeriodsInMap);
      repeat
        Timing.StartActiveFrame := FrameNumberIncrement(Timing.StartActiveFrame, Interval);
      until not FrameNumberGreater(PreviousFrame, Timing.StartActiveFrame);
      Result := FrameNumberDecrement(Timing.StartActiveFrame, IdealStart);
    end;
  Timing.NextActiveFrame := Timing.StartActiveFrame;
end;

function NextForPeriodicSplit(var Timing: TDwc2PeriodicTiming; FrameNumber: Word): LongInt;
var
  OldFrame, PreviousFrame, Increment: Word;
begin
  Result := 0;
  OldFrame := Timing.NextActiveFrame;
  PreviousFrame := FrameNumberDecrement(FrameNumber, 1);
  if (OldFrame = Timing.StartActiveFrame) and
     not ((Timing.EndpointType = ScheduleEndpointIsochronous) and not Timing.IsInput) then
    Increment := 2
  else
    Increment := 1;
  Timing.NextActiveFrame := FrameNumberIncrement(OldFrame, Increment);
  if FrameNumberGreater(PreviousFrame, Timing.NextActiveFrame) then
  begin
    Result := FrameNumberDecrement(PreviousFrame, Timing.NextActiveFrame);
    Timing.NextActiveFrame := FrameNumber;
  end;
end;

function PeriodicBandwidthAvailable(const Timing: TDwc2PeriodicTiming; PeriodicMicroseconds: LongInt): Boolean;
var
  MaximumClaimed: LongInt;
begin
  if (Timing.DeviceSpeed = ScheduleSpeedHigh) or Timing.DoSplit then
    MaximumClaimed := 100 - Timing.HostMicroseconds
  else
    MaximumClaimed := 900 - Timing.HostMicroseconds;
  Result := PeriodicMicroseconds <= MaximumClaimed;
end;

function PeriodicChannelAvailable(HostChannels, PeriodicChannels, NonPeriodicChannels: LongInt): Boolean;
begin
  Result := (PeriodicChannels + NonPeriodicChannels < HostChannels) and (PeriodicChannels < HostChannels - 1);
end;

end.
