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
  EHCI's rules (Drivers.EhciRules) against values worked out by hand
  from Linux 7.3.7's formulas: qtd_fill's buffer pointers and lengths,
  qh_make's characteristics and interrupt shape, usb_calc_bus_time,
  urb.c's interval rounding, qh_schedule's slots with the TT budget,
  and the root port's hand-off to a companion controller.
}
unit EhciRuleTests;

{$mode objfpc}

interface

procedure TestEhciRules;

implementation

uses
  Drivers.EhciRules,
  Drivers.UsbTopology,
  UsbTestChecks;

procedure TestQtds;
var
  Pages: array[0..15] of QWord;
  Index: Integer;
  Qtd: TEhciQtdFields;
  Count: LongWord;
begin
  for Index := 0 to 15 do
    Pages[Index] := QWord($10000) + QWord(Index) * $1000;
  CheckNumber(EhciQtdToken(PidIn), $D80, 'ehci: an IN qTD token is active, 3 error retries, PID IN');
  CheckNumber(EhciQtdToken(PidSetup), $E80, 'ehci: a SETUP qTD token');
  Count := EhciFillQtd(Qtd, Pages, 0, 65536, EhciQtdToken(PidOut), 512);
  CheckNumber(Count, 20480, 'ehci: an aligned qTD covers 20 KiB (five pages)');
  CheckNumber(Qtd.Buffers[0], $10000, 'ehci: its first buffer pointer');
  CheckNumber(Qtd.Buffers[4], $14000, 'ehci: its fifth buffer pointer');
  CheckNumber(Qtd.Token shr 16, 20480, 'ehci: its token has the length');
  Count := EhciFillQtd(Qtd, Pages, $200, 65536, EhciQtdToken(PidOut), 512);
  CheckNumber(Count, 19968, 'ehci: a qTD starting 512 bytes into a page covers 19968 bytes');
  CheckNumber(Qtd.Buffers[0], $10200, 'ehci: its first buffer pointer has the offset');
  Count := EhciFillQtd(Qtd, Pages, 100, 30000, EhciQtdToken(PidIn), 64);
  CheckNumber(Count, 20352, 'ehci: a qTD that is not the last is a whole number of packets');
  Count := EhciFillQtd(Qtd, Pages, 0, 100, EhciQtdToken(PidIn), 64);
  CheckNumber(Count, 100, 'ehci: a short qTD takes all of its bytes');
  Count := EhciFillQtd(Qtd, Pages, 0, 0, EhciQtdToken(PidIn), 64);
  CheckNumber(Count, 0, 'ehci: a zero length qTD');
  CheckNumber(Qtd.Buffers[0], 0, 'ehci: a zero length qTD has no buffer');
end;

procedure TestQueueHeads;
var
  Info1: LongWord;
  Info2: LongWord;
begin
  Check(EhciQueueHeadInfo(UsbSpeedHigh, 5, 2, EhciBulk, 512, 0, 0, Info1, Info2), 'ehci: a high speed bulk queue head');
  CheckNumber(Info1, $42002205, 'ehci: its characteristics (NAK reload 4, 512 bytes, high speed)');
  CheckNumber(Info2, $40000000, 'ehci: its capabilities (one transaction)');
  Check(EhciQueueHeadInfo(UsbSpeedHigh, 0, 0, EhciControl, 64, 0, 0, Info1, Info2), 'ehci: a high speed control queue head');
  CheckNumber(Info1, $40406000, 'ehci: its characteristics (64 bytes, toggle from the qTD)');
  Check(EhciQueueHeadInfo(UsbSpeedFull, 7, 1, EhciInterrupt, 8, 3, 2, Info1, Info2), 'ehci: a full speed interrupt queue head');
  CheckNumber(Info1, $00080107, 'ehci: its characteristics (no NAK reload, full speed)');
  CheckNumber(Info2, $41030000, 'ehci: its capabilities (the TT: hub 3, port 2)');
  Check(EhciQueueHeadInfo(UsbSpeedLow, 9, 0, EhciControl, 8, 3, 1, Info1, Info2), 'ehci: a low speed control queue head');
  CheckNumber(Info1, $08085009, 'ehci: its characteristics (control endpoint flag, low speed)');
  CheckNumber(Info2, $40830000, 'ehci: its capabilities (hub 3, port 1)');
  Check(EhciQueueHeadInfo(UsbSpeedHigh, 1, 1, EhciInterrupt, $1400, 0, 0, Info1, Info2),
    'ehci: a high bandwidth interrupt queue head');
  CheckNumber(Info1, $04002101, 'ehci: its characteristics (1024 bytes)');
  CheckNumber(Info2, $C0000000, 'ehci: its capabilities (three transactions)');
  Check(not EhciQueueHeadInfo(UsbSpeedHigh, 1, 1, EhciBulk, $7FF, 0, 0, Info1, Info2),
    'ehci: a packet size above 1024 is refused');
  Check(not EhciQueueHeadInfo(UsbSpeedSuper, 1, 1, EhciBulk, 512, 0, 0, Info1, Info2),
    'ehci: a SuperSpeed device is refused');
end;

procedure TestBusTimes;
begin
  CheckNumber(UsbBusTimeNanoseconds(UsbSpeedHigh, False, False, 8), 1081, 'ehci: 8 bytes at high speed take 1081 ns');
  CheckNumber(HighSpeedMicroseconds(8), 2, 'ehci: HS_USECS(8)');
  CheckNumber(HighSpeedMicroseconds(0), 1, 'ehci: HS_USECS(0)');
  CheckNumber(HighSpeedMicroseconds(1), 1, 'ehci: HS_USECS(1)');
  CheckNumber(UsbBusTimeNanoseconds(UsbSpeedFull, True, False, 8), 16547, 'ehci: 8 bytes in at full speed take 16547 ns');
  CheckNumber(UsbBusTimeNanoseconds(UsbSpeedLow, True, False, 8), 117897, 'ehci: 8 bytes in at low speed take 117897 ns');
  CheckNumber(UsbInterruptUrbInterval(UsbSpeedHigh, 4), 8, 'ehci: bInterval 4 at high speed is 8 microframes');
  CheckNumber(UsbInterruptUrbInterval(UsbSpeedHigh, 16), 8192, 'ehci: bInterval 16 at high speed is at most 8192');
  CheckNumber(UsbInterruptUrbInterval(UsbSpeedFull, 10), 8, 'ehci: bInterval 10 at full speed rounds down to 8');
  CheckNumber(UsbInterruptUrbInterval(UsbSpeedFull, 255), 128, 'ehci: bInterval 255 at full speed is at most 128');
  CheckNumber(UsbInterruptUrbInterval(UsbSpeedFull, 0), 0, 'ehci: bInterval 0 is refused');
end;

procedure TestSchedule;
var
  Shape: TEhciPeriodicShape;
  Bandwidth: TEhciBandwidth;
  Translator: TEhciTranslatorBandwidth;
  Budget: TEhciBudget;
  RandomFrame: LongWord;
  Index: Integer;
begin
  FillChar(Bandwidth, SizeOf(Bandwidth), 0);
  FillChar(Translator, SizeOf(Translator), 0);
  FillChar(Budget, SizeOf(Budget), 0);
  { A full speed keyboard behind a high speed hub's TT. }
  EhciInterruptShape(UsbSpeedFull, True, 8, 10, UsbInterruptUrbInterval(UsbSpeedFull, 10), 666, 512, Shape);
  CheckNumber(Shape.Usecs, 1, 'ehci: a full speed IN endpoint: its start split takes 1 us');
  CheckNumber(Shape.CompleteUsecs, 3, 'ehci: its complete split with the data 3 us');
  CheckNumber(Shape.TranslatorUsecs, 18, 'ehci: 18 us on the TT''s bus (think time included)');
  CheckNumber(Shape.GapMicroframes, 1, 'ehci: one microframe between the splits');
  CheckNumber(Shape.Period, 8, 'ehci: its period 8 frames');
  CheckNumber(Shape.BandwidthPeriod, 8, 'ehci: its bandwidth over 8 frames');
  CheckNumber(Shape.BandwidthMicroperiod, 64, 'ehci: and 64 microframes');
  RandomFrame := 0;
  Check(EhciScheduleInterrupt(Shape, Bandwidth, Translator, Budget, True, RandomFrame), 'ehci: it fits the schedule');
  CheckNumber(Shape.Phase, 1, 'ehci: in frame 1 (the controller''s counter)');
  CheckNumber(Shape.PhaseMicroframe, 0, 'ehci: start split in microframe 0');
  CheckNumber(Shape.Masks, $1C01, 'ehci: S-mask 01h, C-mask 1Ch (microframes 2 to 4)');
  EhciReserveInterrupt(Shape, Bandwidth, Translator, 1);
  CheckNumber(Bandwidth[8], 1, 'ehci: the start split reserved');
  CheckNumber(Bandwidth[10], 3, 'ehci: the complete splits reserved');
  CheckNumber(Bandwidth[12], 3, 'ehci: up to microframe 4');
  CheckNumber(Bandwidth[13], 0, 'ehci: not past it');
  CheckNumber(Translator[1], 18, 'ehci: the TT''s frame reserved');
  AddToTranslatorBudget(Budget, Shape);
  CheckNumber(Budget[8], 18, 'ehci: the TT''s budget has it');
  EhciReserveInterrupt(Shape, Bandwidth, Translator, -1);
  CheckNumber(Bandwidth[10], 0, 'ehci: given back');
  CheckNumber(Translator[1], 0, 'ehci: the TT''s frame given back');

  { A high speed endpoint every 8 microframes. }
  EhciInterruptShape(UsbSpeedHigh, True, 64, 4, UsbInterruptUrbInterval(UsbSpeedHigh, 4), 0, 512, Shape);
  CheckNumber(Shape.Usecs, 3, 'ehci: 64 bytes at high speed take 3 us');
  CheckNumber(Shape.Period, 1, 'ehci: every frame');
  CheckNumber(Shape.BandwidthMicroperiod, 8, 'ehci: every 8 microframes');
  RandomFrame := 0;
  Check(EhciScheduleInterrupt(Shape, Bandwidth, Translator, Budget, False, RandomFrame), 'ehci: it fits');
  CheckNumber(Shape.Masks, 1, 'ehci: S-mask 01h, no C-mask');
  EhciReserveInterrupt(Shape, Bandwidth, Translator, 1);
  CheckNumber(Bandwidth[56], 3, 'ehci: reserved in every frame');

  { No room: every microframe has 98 us of its 100. }
  for Index := 0 to BandwidthSize - 1 do
    Bandwidth[Index] := 98;
  RandomFrame := 0;
  Check(not EhciScheduleInterrupt(Shape, Bandwidth, Translator, Budget, False, RandomFrame),
    'ehci: no room is no room (-ENOSPC)');
  { A TT whose frames are full. }
  FillChar(Bandwidth, SizeOf(Bandwidth), 0);
  for Index := 0 to BandwidthFrames - 1 do
    Translator[Index] := 890;
  EhciInterruptShape(UsbSpeedFull, True, 8, 10, 8, 666, 512, Shape);
  RandomFrame := 0;
  Check(not EhciScheduleInterrupt(Shape, Bandwidth, Translator, Budget, True, RandomFrame),
    'ehci: a TT with 890 of its 900 us taken has no room for 18');
end;

procedure TestPorts;
begin
  Check(EhciPortBeforeReset(PortConnect or (LongWord(1) shl 10)) = EhciPortToCompanion,
    'ehci: a low speed device (line status K) goes to the companion before the reset');
  Check(EhciPortBeforeReset(PortConnect) = EhciPortKeep, 'ehci: another device is reset');
  Check(EhciPortBeforeReset(0) = EhciPortEmpty, 'ehci: nothing connected');
  Check(EhciPortAfterReset(PortConnect) = EhciPortToCompanion,
    'ehci: a port that did not enable has a full speed device, for the companion');
  Check(EhciPortAfterReset(PortConnect or PortEnable) = EhciPortKeep, 'ehci: an enabled port has a high speed device');
end;

procedure TestEhciRules;
begin
  TestQtds;
  TestQueueHeads;
  TestBusTimes;
  TestSchedule;
  TestPorts;
end;

end.
