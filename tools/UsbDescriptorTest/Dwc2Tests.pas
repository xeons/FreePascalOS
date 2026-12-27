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
  DWC2's parameters (Drivers.Dwc2Params) and periodic scheduler
  (Drivers.Dwc2Schedule) against Linux 7.3.7's params.c and
  hcd_queue.c, with the values worked out by hand from their code: a
  Raspberry Pi's GHWCFG registers through the bcm2835 parameters, the
  FIFO registers and frame interval; then the microframe scheduler for
  high speed endpoints, full speed ones on a full speed root port, and
  split transactions through a TT (interrupt IN and isochronous OUT
  laid out start split by complete split, a second endpoint pushed to
  the next slice and microsecond, a full TT refusing more), the first
  frame picked, the next start and split frames, missed frames, and
  frame number arithmetic across the wrap.
}
unit Dwc2Tests;

{$mode objfpc}

interface

procedure TestDwc2;

implementation

uses
  Drivers.Dwc2Registers,
  Drivers.Dwc2Params,
  Drivers.Dwc2Schedule,
  UsbTestChecks;

procedure TestRaspberryPiParams;
var
  Hardware: TDwc2HardwareParams;
  Params: TDwc2CoreParams;
  Properties: TDwc2Properties;
  Platform: TDwc2Platform;
  RxDepth, NonPeriodic, Periodic, InfoBase, Timer: LongWord;
  Release: ShortString;
begin
  Check(Dwc2PlatformOfId('brcm,bcm2835-usb', Platform) and (Platform = Dwc2PlatformBroadcom), 'bcm2835 matches');
  Check(Dwc2PlatformOfId('BCM2848', Platform) and (Platform = Dwc2PlatformBroadcom), 'ACPI BCM2848 matches');
  Check(Dwc2PlatformOfId('snps,dwc2', Platform) and (Platform = Dwc2PlatformGeneric), 'snps,dwc2 matches');
  Check(not Dwc2PlatformOfId('snps,dwc3', Platform), 'dwc3 is not DWC2');
  Check(not Dwc2NeedsByteSwap($4F54280A), 'an OTG core needs no swap');
  Check(Dwc2NeedsByteSwap($0A28544F), 'a swapped OTG id needs one');
  Dwc2ReleaseText($4F54280A, Release);
  Check(Release = '2.80a', 'release 2.80a');
  Dwc2ReadHardwareParams($4F54280A, 0, $228DDD50, $0FF000E8, $1FF00020, $1000, $01001000, $02002000, Hardware);
  CheckNumber(Hardware.OperatingMode, OpModeHnpSrpCapable, 'operating mode');
  CheckNumber(Hardware.Architecture, ArchitectureInternalDma, 'internal DMA');
  CheckNumber(Hardware.HostChannels, 8, 'eight channels');
  CheckNumber(Hardware.HsPhyType, HsPhyUtmi, 'UTMI+ PHY');
  CheckNumber(Hardware.FsPhyType, FsPhyDedicated, 'dedicated FS PHY');
  Check(Hardware.EnableDynamicFifo, 'dynamic FIFO');
  CheckNumber(Hardware.NonPeriodicTxQueueDepth, 4, 'non-periodic queue depth');
  CheckNumber(Hardware.TotalFifoSize, 4080, 'FIFO RAM');
  CheckNumber(Hardware.MaximumTransferSize, 524287, 'transfer counter');
  CheckNumber(Hardware.MaximumPacketCount, 1023, 'packet counter');
  CheckNumber(Hardware.UtmiPhyDataWidth, UtmiPhyDataWidth8, 'UTMI width field');
  CheckNumber(Hardware.RxFifoSize, 4096, 'hardware RX FIFO');
  CheckNumber(Hardware.HostNonPeriodicTxFifoSize, 256, 'hardware NP FIFO');
  CheckNumber(Hardware.HostPeriodicTxFifoSize, 512, 'hardware P FIFO');
  FillChar(Properties, SizeOf(Properties), 0);
  Check(Dwc2InitParams(Hardware, Dwc2PlatformBroadcom, Properties, Params), 'bcm2835 parameters');
  CheckNumber(Params.HostRxFifoSize, 774, 'bcm2835 RX FIFO');
  CheckNumber(Params.HostNonPeriodicTxFifoSize, 256, 'NP FIFO');
  CheckNumber(Params.HostPeriodicTxFifoSize, 512, 'P FIFO');
  CheckNumber(Params.MaximumTransferSize, 65535, 'bcm2835 transfer size');
  CheckNumber(Params.MaximumPacketCount, 511, 'bcm2835 packet count');
  CheckNumber(Params.AhbConfig, $10, 'bcm2835 ahbcfg');
  CheckNumber(Params.PhyType, PhyTypeUtmi, 'UTMI');
  CheckNumber(Params.PhyUtmiWidth, 8, 'UTMI 8 bits');
  CheckNumber(Params.Speed, SpeedParamHigh, 'high speed');
  Check(Params.HnpSupport and Params.SrpSupport, 'HNP and SRP');
  Check(not Params.ReloadControl, 'no reload control before 2.92a');
  Check(not Params.Lpm, 'no LPM');
  Check(Params.HostDma and not Params.DescriptorDma, 'buffer DMA');
  Check(Params.MicroframeScheduler, 'microframe scheduler');
  CheckNumber(Params.HostChannels, 8, 'channels');
  CheckNumber(Params.PowerDown, PowerDownNone, 'no power down');
  Check(Dwc2CalculateDynamicFifo(Hardware, Params), 'FIFOs fit');
  Dwc2FifoRegisterValues(Params, RxDepth, NonPeriodic, Periodic, InfoBase);
  CheckNumber(RxDepth, 774, 'GRXFSIZ');
  CheckNumber(NonPeriodic, $01000306, 'GNPTXFSIZ');
  CheckNumber(Periodic, $02000406, 'HPTXFSIZ');
  CheckNumber(InfoBase, LongWord(1542) shl 16, 'GDFIFOCFG base');
  CheckNumber(Dwc2FrameInterval(0, 0, FsPhyDedicated), 7499, 'HS frame interval at 60 MHz');
  CheckNumber(Dwc2FrameInterval(0, LongWord(PortSpeedFull) shl PortSpeedShift, FsPhyDedicated), 59999,
    'FS frame interval at 60 MHz');
  CheckNumber(Dwc2FrameInterval(UsbConfigPhySelect, LongWord(PortSpeedFull) shl PortSpeedShift, FsPhyDedicated),
    47999, 'FS frame interval at 48 MHz');
  CheckNumber(Dwc2FsLsClockSelect(Hardware, Params), FsLsClock30Or60Mhz, 'HCFG 30/60 MHz');
  Check(not Dwc2ClockSwitchTimer(Hardware, Params, Timer), 'no clock switch timer before 5.00a');
  { The FIFO RAM too small: Linux's fallback. }
  Params.HostPeriodicTxFifoSize := 1200;
  Hardware.TotalFifoSize := 2000;
  Check(Dwc2CalculateDynamicFifo(Hardware, Params), 'the fallback fits');
  CheckNumber(Params.HostRxFifoSize, 524, 'fallback RX 516 + channels');
  CheckNumber(Params.HostNonPeriodicTxFifoSize, 256, 'fallback NP');
  CheckNumber(Params.HostPeriodicTxFifoSize, 768, 'fallback P');
  Params.HostPeriodicTxFifoSize := 1200;
  Hardware.TotalFifoSize := 1500;
  Check(not Dwc2CalculateDynamicFifo(Hardware, Params), 'too small even for the fallback');
  { A slave-only core: no DMA, so none asked survives the checks. }
  Dwc2ReadHardwareParams($4F54280A, 0, $228DDD40 and not Config2ArchitectureMask, $0FF000E8, $1FF00020, $1000,
    $01001000, $02002000, Hardware);
  Dwc2InitParams(Hardware, Dwc2PlatformGeneric, Properties, Params);
  Check(not Params.HostDma, 'slave mode');
  { An STM32 FS core: FS PHY and full speed survive with a dedicated
    FS PHY; the high speed request of HiSilicon falls back without a
    HS PHY. }
  Dwc2ReadHardwareParams($4F54310A, 0, (LongWord(FsPhyDedicated) shl Config2FsPhyTypeShift) or
    (LongWord(ArchitectureInternalDma) shl Config2ArchitectureShift) or (LongWord(7) shl Config2HostChannelsShift) or
    OpModeNoHnpSrpCapable, $0FF000E8, 0, $1000, $01001000, $02002000, Hardware);
  Dwc2InitParams(Hardware, Dwc2PlatformStm32f4x9FullSpeed, Properties, Params);
  CheckNumber(Params.PhyType, PhyTypeFullSpeed, 'STM32 FS PHY');
  CheckNumber(Params.Speed, SpeedParamFull, 'STM32 full speed');
  CheckNumber(Params.MaximumPacketCount, 256, 'STM32 packet count');
  CheckNumber(Dwc2FsLsClockSelect(Hardware, Params), FsLsClock48Mhz, 'FS PHY clock 48 MHz');
  Dwc2InitParams(Hardware, Dwc2PlatformHiSilicon, Properties, Params);
  CheckNumber(Params.PhyType, PhyTypeFullSpeed, 'no UTMI there: FS PHY');
  CheckNumber(Params.Speed, SpeedParamFull, 'and full speed');
  CheckNumber(Params.HostChannels, 8, 'channels capped by the hardware');
  Properties.MaximumSpeed := 1;
  Dwc2ReadHardwareParams($4F54280A, 0, $228DDD50, $0FF000E8, $1FF00020, $1000, $01001000, $02002000, Hardware);
  Check(Dwc2InitParams(Hardware, Dwc2PlatformBroadcom, Properties, Params), 'maximum-speed full-speed is taken');
  CheckNumber(Params.Speed, SpeedParamFull, 'maximum-speed full-speed');
  Properties.MaximumSpeed := 2;
  Check(not Dwc2InitParams(Hardware, Dwc2PlatformBroadcom, Properties, Params), 'maximum-speed low-speed is refused');
end;

procedure TestFrameNumbers;
begin
  CheckNumber(FrameNumberIncrement($3FFF, 1), 0, 'increment wraps');
  CheckNumber(FrameNumberDecrement(0, 1), $3FFF, 'decrement wraps');
  Check(FrameNumberGreater(1, $3FFF), '1 comes after 3FFFh');
  Check(not FrameNumberGreater($3FFF, 1), '3FFFh is before 1');
  Check(not FrameNumberGreater(5, 5), 'equal is not greater');
  Check(FrameNumberLessOrEqual(5, 5), 'equal is less or equal');
  Check(FrameNumberLessOrEqual($3FF0, 4), 'less or equal across the wrap');
  CheckNumber(FullFrameNumber($123F), $247, 'full frame');
  CheckNumber(MicroframeNumber($123F), 7, 'microframe');
  CheckNumber(GreatestCommonDivisor(64, 8), 8, 'gcd');
  CheckNumber(GreatestCommonDivisor(3, 8), 1, 'gcd of 3 and 8');
end;

procedure TestMapSchedule;
var
  Map: THighSpeedBitmap;
begin
  FillChar(Map, SizeOf(Map), 0);
  { 3 us every microframe: bits 0-2 of all eight. }
  CheckNumber(MapSchedule(@Map[0], 100, 8, 3, 1, 0, False), 0, 'every microframe at 0');
  Check(BitIsSet(@Map[0], 702) and not BitIsSet(@Map[0], 703), 'microframe 7 holds 700-702');
  { Interval 8: one microframe; the first free is 3. }
  CheckNumber(MapSchedule(@Map[0], 100, 8, 10, 8, 0, False), 3, 'interval 8 after it');
  { Interval 2 must be free in microframes 0, 2, 4, 6 alike. }
  SetBits(@Map[0], 413, 5);
  CheckNumber(MapSchedule(@Map[0], 100, 8, 5, 2, 0, False), 18, 'interval 2 past a hole taken at 413');
  CheckNumber(MapSchedule(@Map[0], 100, 8, 101, 1, 0, False), -1, 'more than a microframe');
  CheckNumber(MapSchedule(@Map[0], 100, 8, 99, 1, 0, False), -1, 'no microframe has 99 us left');
  MapUnschedule(@Map[0], 100, 8, 3, 1, 0);
  Check(not BitIsSet(@Map[0], 700) and not BitIsSet(@Map[0], 0), 'unscheduled');
  CheckNumber(MapSchedule(@Map[0], 100, 8, 2, 8, 750, True), 750, 'only one period, from 750');
  CheckNumber(MapSchedule(@Map[0], 100, 8, 2, 8, 799, True), -1, 'not past the period''s end');
end;

procedure TestHighSpeedAndRootPort;
var
  HighSpeedMap: THighSpeedBitmap;
  RootMap: TLowSpeedBitmap;
  First, Second: TDwc2PeriodicTiming;
begin
  FillChar(HighSpeedMap, SizeOf(HighSpeedMap), 0);
  InitPeriodicTiming(First, ScheduleEndpointInterrupt, True, ScheduleSpeedHigh, ScheduleSpeedHigh, 64, 1, 1, 0, nil);
  Check(not First.DoSplit, 'high speed device: no split');
  CheckNumber(First.HostMicroseconds, 3, 'HS interrupt 64 bytes: 3 us');
  CheckNumber(First.HighSpeedTransferCount, 1, 'one transfer');
  Check(ScheduleMicroframes(First, @HighSpeedMap), 'HS scheduled');
  CheckNumber(First.HighSpeedTransfers[0].StartMicroseconds, 0, 'at 0');
  InitPeriodicTiming(Second, ScheduleEndpointInterrupt, True, ScheduleSpeedHigh, ScheduleSpeedHigh, 64, 1, 8, 0, nil);
  Check(ScheduleMicroframes(Second, @HighSpeedMap), 'second HS scheduled');
  CheckNumber(Second.HighSpeedTransfers[0].StartMicroseconds, 3, 'after the first');
  PickFirstFrame(Second, $100);
  CheckNumber(Second.NextActiveFrame, $107, 'first frame: the next interval''s microframe 0, minus one');
  UnscheduleMicroframes(First, @HighSpeedMap);
  Check(not BitIsSet(@HighSpeedMap[0], 100), 'unscheduled everywhere');
  { A full speed device on a full speed root port: the root's map. }
  FillChar(RootMap, SizeOf(RootMap), 0);
  InitPeriodicTiming(First, ScheduleEndpointInterrupt, True, ScheduleSpeedFull, ScheduleSpeedFull, 8, 1, 1, 0, @RootMap);
  Check(not First.DoSplit and First.ScheduleLowSpeed, 'root port: low speed schedule, no split');
  CheckNumber(First.DeviceMicroseconds, 17, 'FS interrupt 8 bytes: 17 us');
  CheckNumber(First.HostMicroseconds, 17, 'host time alike');
  Check(ScheduleMicroframes(First, @HighSpeedMap), 'FS scheduled');
  CheckNumber(First.LowSpeedStartSlice, 0, 'slice 0');
  InitPeriodicTiming(Second, ScheduleEndpointInterrupt, True, ScheduleSpeedFull, ScheduleSpeedFull, 8, 1, 1, 0, @RootMap);
  Check(ScheduleMicroframes(Second, @HighSpeedMap), 'second FS scheduled');
  CheckNumber(Second.LowSpeedStartSlice, 1, 'slice 1');
  PickFirstFrame(Second, $20);
  CheckNumber(Second.NextActiveFrame, $21, 'next frame');
  CheckNumber(NextPeriodicStart(Second, $22), 0, 'no frame missed');
  CheckNumber(Second.NextActiveFrame, $22, 'one frame on');
  CheckNumber(NextPeriodicStart(Second, $30), 12, 'twelve frames missed');
  CheckNumber(Second.NextActiveFrame, $2F, 'caught up to the frame before');
  Check(PeriodicBandwidthAvailable(Second, 883) and not PeriodicBandwidthAvailable(Second, 884),
    'FS bandwidth: 900 us a frame');
  Check(PeriodicChannelAvailable(8, 6, 1) and not PeriodicChannelAvailable(8, 7, 0) and
    not PeriodicChannelAvailable(8, 4, 4), 'periodic channels leave one free');
end;

procedure TestSplits;
var
  HighSpeedMap: THighSpeedBitmap;
  TranslatorMap: TLowSpeedBitmap;
  First, Second, Iso, Big: TDwc2PeriodicTiming;
  Index, Placed: Integer;
begin
  FillChar(HighSpeedMap, SizeOf(HighSpeedMap), 0);
  FillChar(TranslatorMap, SizeOf(TranslatorMap), 0);
  { A full speed keyboard behind a high speed hub: interrupt IN of 8
    bytes every 8 frames. }
  InitPeriodicTiming(First, ScheduleEndpointInterrupt, True, ScheduleSpeedFull, ScheduleSpeedHigh, 8, 1, 8, 0,
    @TranslatorMap);
  Check(First.DoSplit and First.ScheduleLowSpeed, 'split through the TT');
  CheckNumber(First.HostInterval, 64, 'host interval in microframes');
  CheckNumber(First.HostMicroseconds, 2, 'HS time of 8 bytes');
  CheckNumber(First.DeviceMicroseconds, 17, 'FS time of 8 bytes');
  CheckNumber(First.HighSpeedTransferCount, -1, 'transfers unknown until scheduled');
  Check(ScheduleMicroframes(First, @HighSpeedMap), 'split scheduled');
  CheckNumber(First.LowSpeedStartSlice, 0, 'TT slice 0');
  CheckNumber(First.HighSpeedTransferCount, 4, 'start split and three complete splits');
  CheckNumber(First.HighSpeedTransfers[0].StartMicroseconds, 700, 'start split in microframe 7');
  CheckNumber(First.HighSpeedTransfers[1].StartMicroseconds, 100, 'complete split in 1');
  CheckNumber(First.HighSpeedTransfers[2].StartMicroseconds, 200, 'complete split in 2');
  CheckNumber(First.HighSpeedTransfers[3].StartMicroseconds, 300, 'complete split in 3');
  for Index := 0 to 3 do
    CheckNumber(First.HighSpeedTransfers[Index].DurationMicroseconds, 1, 'split durations 1 us');
  PickFirstFrame(First, $100);
  CheckNumber(First.NextActiveFrame, $106, 'first split frame: microframe 7 minus one');
  CheckNumber(NextForPeriodicSplit(First, $107), 0, 'the start split');
  CheckNumber(First.NextActiveFrame, $108, 'complete splits two on (the start split''s next microframe skipped)');
  CheckNumber(NextForPeriodicSplit(First, $108), 0, 'next complete split');
  CheckNumber(First.NextActiveFrame, $109, 'one on');
  CheckNumber(NextForPeriodicSplit(First, $120), $15, 'missed microframes');
  CheckNumber(First.NextActiveFrame, $120, 'caught up');
  { A second one: the TT's next slice, and the microsecond after the
    first in each microframe. }
  InitPeriodicTiming(Second, ScheduleEndpointInterrupt, True, ScheduleSpeedFull, ScheduleSpeedHigh, 8, 1, 8, 0,
    @TranslatorMap);
  Check(ScheduleMicroframes(Second, @HighSpeedMap), 'second split scheduled');
  CheckNumber(Second.LowSpeedStartSlice, 1, 'TT slice 1');
  CheckNumber(Second.HighSpeedTransfers[0].StartMicroseconds, 701, 'start split after the first');
  CheckNumber(Second.HighSpeedTransfers[3].StartMicroseconds, 301, 'last complete split after the first');
  { An isochronous OUT of 192 bytes a frame: 188 bytes in the start
    split's microframe, 4 in the next, no complete splits. }
  InitPeriodicTiming(Iso, ScheduleEndpointIsochronous, False, ScheduleSpeedFull, ScheduleSpeedHigh, 192, 1, 1, 0,
    @TranslatorMap);
  CheckNumber(Iso.DeviceMicroseconds, 158, 'FS iso OUT 192 bytes: 158 us');
  Check(ScheduleMicroframes(Iso, @HighSpeedMap), 'iso split scheduled');
  CheckNumber(Iso.LowSpeedStartSlice, 5, 'whole microframe: slice 5, not 2');
  CheckNumber(Iso.HighSpeedTransferCount, 2, 'two start splits');
  CheckNumber(Iso.HighSpeedTransfers[0].DurationMicroseconds, 5, '188 bytes: 5 us');
  CheckNumber(Iso.HighSpeedTransfers[1].DurationMicroseconds, 1, '4 bytes: 1 us');
  CheckNumber(Iso.HighSpeedTransfers[0].StartMicroseconds, 0, 'microframe 0 (start 1 minus one)');
  CheckNumber(Iso.HighSpeedTransfers[1].StartMicroseconds, 102, 'microframe 1, after the interrupt splits');
  PickFirstFrame(Iso, $200);
  CheckNumber(NextForPeriodicSplit(Iso, Iso.NextActiveFrame), 0, 'iso OUT splits');
  CheckNumber(Iso.NextActiveFrame, FrameNumberIncrement(Iso.StartActiveFrame, 1), 'iso OUT goes on by one');
  UnscheduleMicroframes(Iso, @HighSpeedMap);
  Check(not BitIsSet(@TranslatorMap[0], 5) and BitIsSet(@TranslatorMap[0], 1), 'iso taken back, others kept');
  { Fill the TT: 1023 byte isochronous endpoints take 6 slices or
    more each; the frame's 36 hold few. }
  Placed := 0;
  for Index := 1 to 10 do
  begin
    InitPeriodicTiming(Big, ScheduleEndpointIsochronous, True, ScheduleSpeedFull, ScheduleSpeedHigh, 1023, 1, 1, 0,
      @TranslatorMap);
    if ScheduleMicroframes(Big, @HighSpeedMap) then
      Inc(Placed);
  end;
  Check((Placed >= 1) and (Placed < 10), 'the TT fills');
  { No TT record: Linux schedules from slice 0 without a map. }
  InitPeriodicTiming(Big, ScheduleEndpointInterrupt, True, ScheduleSpeedLow, ScheduleSpeedHigh, 8, 1, 8, 0, nil);
  Check(Big.DoSplit and not Big.ScheduleLowSpeed, 'no TT: no low speed map');
end;

procedure TestDwc2;
begin
  TestRaspberryPiParams;
  TestFrameNumbers;
  TestMapSchedule;
  TestHighSpeedAndRootPort;
  TestSplits;
end;

end.
