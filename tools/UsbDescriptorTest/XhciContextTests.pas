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
  What the xHCI driver tells the controller, against what Linux's
  xhci-mem.c and the xHCI 1.2 specification give for the same devices:
  endpoint intervals on every speed (full speed interrupt in frames,
  full speed isochronous as an exponent of frames), SuperSpeed bursts
  and Mult from the companion descriptor, high speed high-bandwidth
  endpoints' extra transactions, payloads per service interval, the
  packet sizes a bulk endpoint is held to, endpoint and slot context
  layouts (route string, speed, root port, transaction translator,
  hubs), the default control endpoint's packet size before and after
  the device descriptor, which setup attempts read the descriptor
  first, each TRB's TD Size, which completions halt an endpoint, and
  what the port watcher does with a root port in each state.
}
unit XhciContextTests;

{$mode objfpc}
{$pointermath on}

interface

procedure TestXhciContexts;

implementation

uses
  SysUtils,
  Drivers.UsbTopology,
  Drivers.XhciTrbs,
  Drivers.XhciTransfers,
  Drivers.XhciContexts,
  Drivers.XhciPortStatus,
  UsbTestChecks;

procedure TestIntervals;
begin
  { Full and low speed interrupt endpoints count milliseconds: 2^n
    microframes rounded down, 8 to 1024 (Linux: fls(8 * bInterval) - 1,
    clamped to 3-10). }
  CheckNumber(XhciIntervalExponent(UsbSpeedFull, XhciEndpointInterruptIn, 1), 3, 'full speed interrupt, 1 ms');
  CheckNumber(XhciIntervalExponent(UsbSpeedFull, XhciEndpointInterruptIn, 10), 6, 'full speed interrupt, 10 ms');
  CheckNumber(XhciIntervalExponent(UsbSpeedFull, XhciEndpointInterruptIn, 255), 10, 'full speed interrupt, 255 ms');
  CheckNumber(XhciIntervalExponent(UsbSpeedFull, XhciEndpointInterruptIn, 0), 3, 'full speed interrupt, 0');
  CheckNumber(XhciIntervalExponent(UsbSpeedLow, XhciEndpointInterruptIn, 8), 6, 'low speed interrupt, 8 ms');
  { High speed and USB 3: an exponent, bInterval 1-16. }
  CheckNumber(XhciIntervalExponent(UsbSpeedHigh, XhciEndpointInterruptIn, 1), 0, 'high speed interrupt, 1');
  CheckNumber(XhciIntervalExponent(UsbSpeedHigh, XhciEndpointInterruptIn, 4), 3, 'high speed interrupt, 4');
  CheckNumber(XhciIntervalExponent(UsbSpeedHigh, XhciEndpointInterruptOut, 20), 15, 'high speed interrupt, 20 clamped');
  CheckNumber(XhciIntervalExponent(UsbSpeedSuperPlus, XhciEndpointIsochronousIn, 1), 0, 'SuperSpeedPlus isochronous');
  { Full speed isochronous: an exponent of frames. }
  CheckNumber(XhciIntervalExponent(UsbSpeedFull, XhciEndpointIsochronousOut, 1), 3, 'full speed isochronous, 1');
  CheckNumber(XhciIntervalExponent(UsbSpeedFull, XhciEndpointIsochronousOut, 4), 6, 'full speed isochronous, 4');
  CheckNumber(XhciIntervalExponent(UsbSpeedFull, XhciEndpointIsochronousOut, 16), 15, 'full speed isochronous, 16');
  CheckNumber(XhciIntervalExponent(UsbSpeedHigh, XhciEndpointBulkIn, 4), 0, 'bulk: no interval');
end;

const
  { A configuration: a high speed high-bandwidth interrupt endpoint 81h
    (1024 bytes, two extra transactions), two alternate settings of a
    SuperSpeed isochronous endpoint 02h (192 bytes, then 1024 bytes with
    a companion: burst 3, Mult 2, 12288 bytes an interval), and a
    SuperSpeed bulk endpoint 83h (1024 bytes, burst 15). }
  ShapeConfiguration: array[0..69] of Byte = (
    9, 2, 70, 0, 1, 1, 0, $80, 50,
    9, 4, 0, 0, 1, 3, 0, 0, 0,
    7, 5, $81, 3, $00, $14, 1,
    9, 4, 1, 0, 1, 1, 2, 0, 0,
    7, 5, $02, 1, 192, 0, 1,
    9, 4, 1, 1, 1, 1, 2, 0, 0,
    7, 5, $02, 1, $00, $04, 1,
    6, $30, 3, 2, $00, $30,
    7, 5, $83, 2, $00, $04, 0);

procedure TestShapes;
var
  Shape: TXhciEndpointShape;
  Settings: TXhciEndpointSettings;
  Broken: array[0..17] of Byte;
begin
  Check(FindXhciEndpointShape(@ShapeConfiguration[0], Length(ShapeConfiguration), $81, 1024, Shape),
    'the high-bandwidth endpoint is found');
  CheckNumber(Shape.RawMaximumPacket, $1400, 'its raw packet size keeps the transaction bits');
  XhciEndpointSettings(UsbSpeedHigh, XhciEndpointInterruptIn, Shape, 1, False, Settings);
  CheckNumber(Settings.MaximumPacket, 1024, 'high-bandwidth: 1024-byte packets');
  CheckNumber(Settings.MaximumBurst, 2, 'high-bandwidth: two extra transactions as the burst');
  CheckNumber(Settings.MaximumEsitPayload, 3072, 'high-bandwidth: 3072 bytes a microframe');
  CheckNumber(Settings.ErrorCount, 3, 'interrupt: three tries');

  Check(FindXhciEndpointShape(@ShapeConfiguration[0], Length(ShapeConfiguration), $02, 192, Shape) and
    not Shape.HasCompanion, 'the first alternate setting''s endpoint, without a companion');
  Check(FindXhciEndpointShape(@ShapeConfiguration[0], Length(ShapeConfiguration), $02, 1024, Shape) and
    Shape.HasCompanion, 'the second alternate setting''s endpoint, with its companion');
  XhciEndpointSettings(UsbSpeedSuper, XhciEndpointIsochronousOut, Shape, 1, False, Settings);
  CheckNumber(Settings.MaximumBurst, 3, 'SuperSpeed isochronous burst');
  CheckNumber(Settings.Mult, 2, 'SuperSpeed isochronous Mult (no LEC)');
  CheckNumber(Settings.MaximumEsitPayload, 12288, 'SuperSpeed payload from the companion');
  CheckNumber(Settings.ErrorCount, 0, 'isochronous: no retries');
  XhciEndpointSettings(UsbSpeedSuper, XhciEndpointIsochronousOut, Shape, 1, True, Settings);
  CheckNumber(Settings.Mult, 0, 'Mult stays 0 with LEC');

  Check(FindXhciEndpointShape(@ShapeConfiguration[0], Length(ShapeConfiguration), $83, 1024, Shape),
    'the bulk endpoint is found');
  CheckNumber(Shape.CompanionMaximumBurst, 0, 'no companion after the last endpoint');
  Check(not FindXhciEndpointShape(@ShapeConfiguration[0], Length(ShapeConfiguration), $84, 512, Shape),
    'an endpoint not in the configuration');
  CheckNumber(Shape.RawMaximumPacket, 512, 'falls back to the packet size given');
  Check(not FindXhciEndpointShape(nil, 0, $81, 64, Shape), 'no configuration');

  { A descriptor of length 0 and one running past the end stop the walk. }
  FillChar(Broken, SizeOf(Broken), 0);
  Broken[0] := 9;
  Broken[1] := 2;
  Check(not FindXhciEndpointShape(@Broken[0], SizeOf(Broken), $81, 8, Shape), 'a zero length descriptor');
  Broken[9] := 200;
  Broken[10] := 5;
  Check(not FindXhciEndpointShape(@Broken[0], SizeOf(Broken), $81, 8, Shape), 'a descriptor past the end');
  Broken[9] := 7;
  Broken[11] := $81;
  Broken[13] := 8;
  Broken[16] := 6;
  Broken[17] := $30;
  Check(FindXhciEndpointShape(@Broken[0], SizeOf(Broken), $81, 8, Shape) and not Shape.HasCompanion,
    'a companion cut off by the end is not read');

  { Bulk packet sizes: 512 on high speed, a power of two up to 64 on full
    speed (Linux). }
  FillChar(Shape, SizeOf(Shape), 0);
  Shape.RawMaximumPacket := 64;
  XhciEndpointSettings(UsbSpeedHigh, XhciEndpointBulkIn, Shape, 0, False, Settings);
  CheckNumber(Settings.MaximumPacket, 512, 'high speed bulk: 512');
  Shape.RawMaximumPacket := 63;
  XhciEndpointSettings(UsbSpeedFull, XhciEndpointBulkOut, Shape, 0, False, Settings);
  CheckNumber(Settings.MaximumPacket, 32, 'full speed bulk of 63: 32');
  Shape.RawMaximumPacket := 512;
  XhciEndpointSettings(UsbSpeedFull, XhciEndpointBulkOut, Shape, 0, False, Settings);
  CheckNumber(Settings.MaximumPacket, 64, 'full speed bulk of 512: 64');
  CheckNumber(Settings.AverageTrbLength, 3072, 'bulk average TRB length');
  CheckNumber(Settings.MaximumEsitPayload, 0, 'bulk: no payload per interval');
  Shape.RawMaximumPacket := 8;
  XhciEndpointSettings(UsbSpeedFull, XhciEndpointInterruptIn, Shape, 10, False, Settings);
  CheckNumber(Settings.MaximumEsitPayload, 8, 'full speed interrupt payload');
  CheckNumber(Settings.AverageTrbLength, 8, 'full speed interrupt average');
  CheckNumber(Settings.IntervalExponent, 6, 'full speed interrupt interval');
  CheckNumber(Settings.MaximumBurst, 0, 'full speed: no burst');
end;

procedure TestContextLayouts;
var
  Context: array[0..7] of LongWord;
  Settings: TXhciEndpointSettings;
  Place: TXhciSlotPlace;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Settings.EndpointType := XhciEndpointIsochronousIn;
  Settings.MaximumPacket := 1024;
  Settings.MaximumBurst := 3;
  Settings.Mult := 2;
  Settings.IntervalExponent := 4;
  Settings.MaximumEsitPayload := $12345;
  Settings.AverageTrbLength := 3072;
  Settings.ErrorCount := 0;
  FillChar(Context, SizeOf(Context), $FF);
  FillXhciEndpointContext(@Context[0], Settings, QWord($123456780) or 1);
  CheckNumber(Context[0], (2 shl 8) or (4 shl 16) or ($01 shl 24), 'endpoint dword 0: Mult, interval, ESIT high');
  CheckNumber(Context[1], (5 shl 3) or (3 shl 8) or (1024 shl 16), 'endpoint dword 1: type, burst, packet');
  CheckNumber(Context[2], $23456781, 'endpoint dword 2: dequeue low and cycle');
  CheckNumber(Context[3], 1, 'endpoint dword 3: dequeue high');
  CheckNumber(Context[4], 3072 or ($2345 shl 16), 'endpoint dword 4: average and ESIT low');
  CheckNumber(Context[5] or Context[6] or Context[7], 0, 'endpoint dwords 5-7 zero');

  { A full speed keyboard behind a high speed hub with a TT per port, on
    root port 4, hub port 2. }
  FillChar(Place, SizeOf(Place), 0);
  Place.Speed := UsbSpeedFull;
  Place.RouteString := 2;
  Place.RootPort := 4;
  Place.Translator.HubSlot := 3;
  Place.Translator.PortNumber := 2;
  Place.Translator.IsMultiple := True;
  FillXhciSlotContext(@Context[0], Place, 3);
  CheckNumber(Context[0], 2 or (1 shl 20) or (1 shl 25) or (3 shl 27), 'slot dword 0: route, speed, MTT, entries');
  CheckNumber(Context[1], 4 shl 16, 'slot dword 1: root port');
  CheckNumber(Context[2], 3 or (2 shl 8), 'slot dword 2: TT hub slot and port');
  { The high speed hub itself: four ports, think time 1, MTT. }
  FillChar(Place, SizeOf(Place), 0);
  Place.Speed := UsbSpeedHigh;
  Place.RootPort := 4;
  Place.HubPortCount := 4;
  Place.HubThinkTime := 1;
  Place.HubIsMultipleTranslator := True;
  FillXhciSlotContext(@Context[0], Place, 3);
  CheckNumber(Context[0], (3 shl 20) or (1 shl 25) or (1 shl 26) or (3 shl 27), 'hub slot dword 0');
  CheckNumber(Context[1], (4 shl 16) or (4 shl 24), 'hub slot dword 1: ports');
  CheckNumber(Context[2], 1 shl 16, 'hub slot dword 2: think time');
  { A SuperSpeedPlus stick two hubs down. }
  FillChar(Place, SizeOf(Place), 0);
  Place.Speed := UsbSpeedSuperPlus;
  Place.RouteString := $21;
  Place.RootPort := 7;
  FillXhciSlotContext(@Context[0], Place, 1);
  CheckNumber(Context[0], $21 or (5 shl 20) or (1 shl 27), 'SuperSpeedPlus slot dword 0');
  CheckNumber(Context[2], 0, 'no translator on USB 3');
end;

procedure TestControlPackets;
var
  Size: Word;
begin
  CheckNumber(XhciInitialControlPacketSize(UsbSpeedSuperPlus), 512, 'first guess, SuperSpeedPlus');
  CheckNumber(XhciInitialControlPacketSize(UsbSpeedHigh), 64, 'first guess, high speed');
  CheckNumber(XhciInitialControlPacketSize(UsbSpeedFull), 64, 'first guess, full speed (as Linux)');
  CheckNumber(XhciInitialControlPacketSize(UsbSpeedLow), 8, 'first guess, low speed');
  Check(XhciControlPacketSizeFromDescriptor(UsbSpeedFull, 16, Size) and (Size = 16), 'full speed 16');
  Check(not XhciControlPacketSizeFromDescriptor(UsbSpeedFull, 9, Size), 'full speed 9 refused');
  Check(not XhciControlPacketSizeFromDescriptor(UsbSpeedFull, 0, Size), 'full speed 0 refused');
  Check(XhciControlPacketSizeFromDescriptor(UsbSpeedHigh, 64, Size) and (Size = 64), 'high speed 64');
  Check(XhciControlPacketSizeFromDescriptor(UsbSpeedLow, 8, Size) and (Size = 8), 'low speed 8');
  Check(not XhciControlPacketSizeFromDescriptor(UsbSpeedLow, 64, Size), 'low speed 64 refused');
  Check(XhciControlPacketSizeFromDescriptor(UsbSpeedSuperPlus, 9, Size) and (Size = 512), 'USB 3: 9 is 512');
  Check(not XhciControlPacketSizeFromDescriptor(UsbSpeedSuper, 64, Size), 'USB 3: 64 refused');
  Check(XhciReadsDescriptorFirst(UsbSpeedFull, 0) and XhciReadsDescriptorFirst(UsbSpeedHigh, 1),
    'the first two attempts read the descriptor first');
  Check(not XhciReadsDescriptorFirst(UsbSpeedFull, 2) and not XhciReadsDescriptorFirst(UsbSpeedLow, 3),
    'the last two set the address first');
  Check(not XhciReadsDescriptorFirst(UsbSpeedSuper, 0) and not XhciReadsDescriptorFirst(UsbSpeedSuperPlus, 1),
    'USB 3 devices always set the address first');
end;

procedure TestTdSizes;
begin
  CheckNumber(XhciTdSizeField($100, 8192, 0, 4096, 512, False), 8 shl 17, 'first of two pages: 8 packets left');
  CheckNumber(XhciTdSizeField($100, 8192, 4096, 4096, 512, True), 0, 'the last TRB: 0');
  CheckNumber(XhciTdSizeField($100, 65536, 0, 4096, 64, False), 31 shl 17, 'many packets left: 31 at most');
  CheckNumber(XhciTdSizeField($100, 4000, 0, 4000, 512, True), 0, 'a single TRB: 0');
  CheckNumber(XhciTdSizeField($110, 5000, 0, 4096, 1024, False), 1 shl 17, 'a partial last packet counts');
  CheckNumber(XhciTdSizeField($96, 8192, 4096, 4096, 512, True), 4 shl 17, 'before 1.0: KiB from this TRB on');
  CheckNumber(XhciTdSizeField($100, 8192, 0, 4096, 0, False), 0, 'no packet size: 0');
end;

procedure TestCompletions;
begin
  Check(IsHaltingCompletion(CompletionSplitTransactionError), 'a split transaction error halts');
  Check(IsHaltingCompletion(CompletionTransactionError) and IsHaltingCompletion(CompletionStall) and
    IsHaltingCompletion(CompletionBabble), 'stall, babble and transaction errors halt');
  Check(not IsHaltingCompletion(CompletionMissedService) and not IsHaltingCompletion(CompletionShortPacket),
    'a missed service interval and a short packet do not');
end;

procedure TestPortDecisions;
const
  Connected = PortConnected or PortEnabled or PortPower;
  Inactive = PortConnected or PortPower or (LinkStateInactive shl PortLinkStateShift);
begin
  Check(DecideRootPortAction(PortPower, False, False, False, False) = RootPortLeaveAlone, 'nothing there');
  Check(DecideRootPortAction(PortPower or PortConnectChange, False, True, False, False) = RootPortTakeAway,
    'unplugged');
  Check(DecideRootPortAction(Connected or PortConnectChange, True, True, False, False) = RootPortReplace,
    'unplugged and plugged in again while the watcher was busy');
  Check(DecideRootPortAction(Connected, True, True, False, False) = RootPortLeaveAlone, 'a device working');
  Check(DecideRootPortAction(Connected, False, True, True, False) = RootPortTakeFailedAway, 'a device that failed');
  Check(DecideRootPortAction(PortConnected or PortPower, False, True, False, False) = RootPortReplace,
    'a port disabled by an error');
  Check(DecideRootPortAction(Inactive or PortEnabled, True, True, False, False) = RootPortReplace,
    'a USB 3 link in SS.Inactive');
  Check(DecideRootPortAction(Connected or PortConnectChange, False, False, False, False) = RootPortSetUp,
    'plugged in');
  Check(DecideRootPortAction(Connected, False, False, False, True) = RootPortLeaveAlone,
    'a failed device is left alone');
  Check(DecideRootPortAction(Connected or PortConnectChange, False, False, False, True) = RootPortSetUp,
    'a failed device plugged in again is tried again');
  Check(RootPortNeedsWarmReset(Inactive) and
    RootPortNeedsWarmReset(PortPower or (LinkStateCompliance shl PortLinkStateShift)) and
    not RootPortNeedsWarmReset(Connected), 'warm resets for SS.Inactive and compliance mode only');
  CheckNumber(PortStatusNeutral(Connected or PortReset or PortChangeBits or PortWarmReset or PortLinkWriteStrobe),
    PortConnected or PortPower, 'a write keeps the power and acts on nothing');
end;

procedure TestXhciContexts;
begin
  TestIntervals;
  TestShapes;
  TestContextLayouts;
  TestControlPackets;
  TestTdSizes;
  TestCompletions;
  TestPortDecisions;
end;

end.
