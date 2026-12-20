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
  What an xHCI controller is told about a device and its endpoints: the
  slot context, each endpoint context, and the rules for the default
  control endpoint's packet size while a device is set up (xHCI 1.2
  sections 4.3, 4.8.2, 6.2.2, 6.2.3 and 4.14).

  An endpoint context takes more than the endpoint descriptor's packet
  size (Drivers.UsbDescriptors keeps its low 11 bits):
  - its service interval, as a power of two of 125 us microframes: on
    high speed and USB 3 the descriptor's bInterval is that exponent
    plus one; on full and low speed it counts 1 ms frames (rounded down
    to a power of two, 8 to 1024 microframes), except a full speed
    isochronous endpoint's, which is an exponent of frames;
  - its burst: a SuperSpeed endpoint's companion descriptor (bMaxBurst,
    packets per burst less one); a high speed interrupt or isochronous
    endpoint's extra transactions per microframe (wMaxPacketSize bits 11
    and 12);
  - Mult, a SuperSpeed isochronous endpoint's bursts per interval less
    one (the companion's bmAttributes; 0 when the controller takes large
    ESIT payloads, LEC);
  - the most bytes it moves per service interval (Max ESIT Payload): the
    companion's wBytesPerInterval on USB 3, packet size times
    transactions on high speed, the packet size below;
  - CErr 3 (the controller retries a failed transaction three times
    before the endpoint halts), 0 for isochronous endpoints;
  - the packet size itself: a high speed bulk endpoint's is 512 and a
    full speed one's a power of two from 8 to 64, whatever the device
    says (a controller may refuse a context that breaks that).
  The raw wMaxPacketSize and the companion descriptor are read from the
  configuration descriptor (FindXhciEndpointShape).

  A device being set up (Drivers.Xhci) has its default control
  endpoint's packet size guessed from its speed (512 on USB 3, 64 on
  high and full speed, 8 on low speed), then corrected from the device
  descriptor's bMaxPacketSize0: 8, 16, 32 or 64 on full and high speed
  (high speed should say 64), 8 on low speed, an exponent (9: 512) on
  USB 3. Its first
  attempts read the descriptor before the address is set (the order
  Windows uses, which many devices were only tried with), later ones
  set the address first; USB 3 devices always set it first.

  Plain Pascal with no kernel dependencies past the runtime: the host test
  (tools/UsbDescriptorTest) checks it.
}
unit Drivers.XhciContexts;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.UsbTopology;

const
  { Endpoint context types (xHCI table 6-9). }
  XhciEndpointIsochronousOut = 1;
  XhciEndpointBulkOut = 2;
  XhciEndpointInterruptOut = 3;
  XhciEndpointControl = 4;
  XhciEndpointIsochronousIn = 5;
  XhciEndpointBulkIn = 6;
  XhciEndpointInterruptIn = 7;

  { How many times a device is set up before its port is given up. }
  XhciSetUpAttempts = 4;

type
  { What an endpoint's descriptors say past its packet size. }
  TXhciEndpointShape = record
    { The descriptor's wMaxPacketSize as it is (bits 11-12: high speed
      transactions per microframe). }
    RawMaximumPacket: Word;
    HasCompanion: Boolean;
    { The SuperSpeed endpoint companion: packets per burst less one,
      its attributes, bytes per service interval. }
    CompanionMaximumBurst: Byte;
    CompanionAttributes: Byte;
    CompanionBytesPerInterval: Word;
  end;

  TXhciEndpointSettings = record
    EndpointType: LongWord;
    MaximumPacket: LongWord;
    MaximumBurst: LongWord;
    Mult: LongWord;
    IntervalExponent: LongWord;
    MaximumEsitPayload: LongWord;
    AverageTrbLength: LongWord;
    ErrorCount: LongWord;
  end;

  { What a slot context says of a device. }
  TXhciSlotPlace = record
    Speed: LongWord;
    RouteString: LongWord;
    RootPort: LongWord;
    Translator: TUsbTranslator;
    { A hub's (HubPortCount 0: no hub). }
    HubPortCount: LongWord;
    HubThinkTime: LongWord;
    HubIsMultipleTranslator: Boolean;
  end;

{ True for isochronous and interrupt endpoint types. }
function XhciEndpointIsPeriodic(EndpointType: LongWord): Boolean;
{ The interval exponent (2^n microframes) of an endpoint of EndpointType
  with bInterval Interval on a device of Speed. }
function XhciIntervalExponent(Speed, EndpointType: LongWord; Interval: Byte): LongWord;
{ Finds the endpoint descriptor of Address whose wMaxPacketSize is
  MaximumPacket (all 13 bits; failing that, one with the same low 11
  bits) in the configuration descriptor, and the companion descriptor
  right after it. False (Shape from MaximumPacket alone) if there is
  none. }
function FindXhciEndpointShape(Configuration: PByte; Length: LongWord; Address: Byte; MaximumPacket: Word;
  out Shape: TXhciEndpointShape): Boolean;
{ The endpoint context's fields for an endpoint of EndpointType on a
  device of Speed. LargeEsit: the controller takes large ESIT payloads
  (HCCPARAMS2 LEC), so Mult stays 0. }
procedure XhciEndpointSettings(Speed, EndpointType: LongWord; const Shape: TXhciEndpointShape; Interval: Byte;
  LargeEsit: Boolean; out Settings: TXhciEndpointSettings);
{ Writes an endpoint context (8 dwords) from Settings, its transfer ring
  at Dequeue (bit 0: the ring's cycle state). }
procedure FillXhciEndpointContext(Context: PLongWord; const Settings: TXhciEndpointSettings; Dequeue: QWord);
{ Writes a slot context (8 dwords), ContextEntries endpoint contexts in
  use. }
procedure FillXhciSlotContext(Context: PLongWord; const Place: TXhciSlotPlace; ContextEntries: LongWord);

{ The default control endpoint's packet size before the device
  descriptor is read. }
function XhciInitialControlPacketSize(Speed: LongWord): Word;
{ The packet size bMaxPacketSize0 Value means on Speed; False if it is
  not one that speed may have. }
function XhciControlPacketSizeFromDescriptor(Speed: LongWord; Value: Byte; out Size: Word): Boolean;
{ Whether setup attempt Attempt (from 0) reads the device descriptor
  before setting the address. }
function XhciReadsDescriptorFirst(Speed, Attempt: LongWord): Boolean;

implementation

uses
  Runtime.Memory;

const
  DescriptorTypeEndpoint = 5;
  DescriptorTypeSuperSpeedCompanion = $30;

function XhciEndpointIsPeriodic(EndpointType: LongWord): Boolean;
begin
  Result := EndpointType in [XhciEndpointIsochronousOut, XhciEndpointInterruptOut, XhciEndpointIsochronousIn,
    XhciEndpointInterruptIn];
end;

function IsIsochronous(EndpointType: LongWord): Boolean;
begin
  Result := (EndpointType = XhciEndpointIsochronousOut) or (EndpointType = XhciEndpointIsochronousIn);
end;

{ bInterval as an exponent: 1-16 means 2^0 to 2^15. }
function ExponentInterval(Interval: Byte): LongWord;
begin
  if Interval < 1 then
    Interval := 1;
  if Interval > 16 then
    Interval := 16;
  Result := Interval - 1;
end;

{ A count of microframes as an exponent, rounded down, within the
  bounds. }
function MicroframeExponent(Microframes, Lowest, Highest: LongWord): LongWord;
begin
  Result := 0;
  while (Microframes shr (Result + 1)) <> 0 do
    Inc(Result);
  if Result < Lowest then
    Result := Lowest;
  if Result > Highest then
    Result := Highest;
end;

function XhciIntervalExponent(Speed, EndpointType: LongWord; Interval: Byte): LongWord;
begin
  Result := 0;
  if not XhciEndpointIsPeriodic(EndpointType) then
    Exit;
  if (Speed = UsbSpeedHigh) or UsbSpeedIsSuper(Speed) then
    Result := ExponentInterval(Interval)
  else if (Speed = UsbSpeedFull) and IsIsochronous(EndpointType) then
  begin
    { Frames, as an exponent: 8 microframes each. }
    Result := ExponentInterval(Interval) + 3;
    if Result > 15 then
      Result := 15;
  end
  else
    { Milliseconds: 8 to 1024 microframes. }
    Result := MicroframeExponent(LongWord(Interval) * 8, 3, 10);
end;

{ Looks for the endpoint descriptor of Address whose wMaxPacketSize is
  Wanted (13 bits, Exact) or has Wanted's low 11 bits. }
function SearchEndpointShape(Configuration: PByte; Length: LongWord; Address: Byte; Wanted: Word; Exact: Boolean;
  var Shape: TXhciEndpointShape): Boolean;
var
  Offset: LongWord;
  DescriptorLength: LongWord;
  Raw: Word;
  Next: LongWord;
  Matches: Boolean;
begin
  Result := False;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    DescriptorLength := Configuration[Offset];
    if (DescriptorLength < 2) or (Offset + DescriptorLength > Length) then
      Exit;
    if (Configuration[Offset + 1] = DescriptorTypeEndpoint) and (DescriptorLength >= 7) and
       (Configuration[Offset + 2] = Address) then
    begin
      Raw := Configuration[Offset + 4] or (Word(Configuration[Offset + 5]) shl 8);
      if Exact then
        Matches := (Raw and $1FFF) = (Wanted and $1FFF)
      else
        Matches := (Raw and $7FF) = (Wanted and $7FF);
      if Matches then
      begin
        Shape.RawMaximumPacket := Raw and $1FFF;
        Next := Offset + DescriptorLength;
        if (Next + 6 <= Length) and (Configuration[Next] >= 6) and (Next + Configuration[Next] <= Length) and
           (Configuration[Next + 1] = DescriptorTypeSuperSpeedCompanion) then
        begin
          Shape.HasCompanion := True;
          Shape.CompanionMaximumBurst := Configuration[Next + 2];
          if Shape.CompanionMaximumBurst > 15 then
            Shape.CompanionMaximumBurst := 15;
          Shape.CompanionAttributes := Configuration[Next + 3];
          Shape.CompanionBytesPerInterval := Configuration[Next + 4] or (Word(Configuration[Next + 5]) shl 8);
        end;
        Exit(True);
      end;
    end;
    Offset := Offset + DescriptorLength;
  end;
end;

function FindXhciEndpointShape(Configuration: PByte; Length: LongWord; Address: Byte; MaximumPacket: Word;
  out Shape: TXhciEndpointShape): Boolean;
begin
  ZeroMemory(@Shape, SizeOf(Shape));
  Shape.RawMaximumPacket := MaximumPacket and $1FFF;
  if Configuration = nil then
    Exit(False);
  { The alternate settings of a camera's streaming interface share an
    endpoint whose sizes may differ only in bits 11-12 (1024, 2 x 1024,
    3 x 1024): a caller giving all 13 bits gets that setting's. }
  Result := SearchEndpointShape(Configuration, Length, Address, MaximumPacket, True, Shape) or
    SearchEndpointShape(Configuration, Length, Address, MaximumPacket, False, Shape);
end;

{ The largest power of two not above Value (Value > 0). }
function PowerOfTwoBelow(Value: LongWord): LongWord;
begin
  Result := 1;
  while (Result shl 1) <= Value do
    Result := Result shl 1;
end;

procedure XhciEndpointSettings(Speed, EndpointType: LongWord; const Shape: TXhciEndpointShape; Interval: Byte;
  LargeEsit: Boolean; out Settings: TXhciEndpointSettings);
var
  Transactions: LongWord;
begin
  ZeroMemory(@Settings, SizeOf(Settings));
  Settings.EndpointType := EndpointType;
  Settings.MaximumPacket := Shape.RawMaximumPacket and $7FF;
  Settings.IntervalExponent := XhciIntervalExponent(Speed, EndpointType, Interval);
  Settings.ErrorCount := 3;
  if IsIsochronous(EndpointType) then
    Settings.ErrorCount := 0;

  if UsbSpeedIsSuper(Speed) then
  begin
    if Shape.HasCompanion then
    begin
      Settings.MaximumBurst := Shape.CompanionMaximumBurst;
      if IsIsochronous(EndpointType) and not LargeEsit then
        Settings.Mult := Shape.CompanionAttributes and 3;
    end;
  end
  else if (Speed = UsbSpeedHigh) and XhciEndpointIsPeriodic(EndpointType) then
  begin
    Settings.MaximumBurst := (Shape.RawMaximumPacket shr 11) and 3;
    { 3 is reserved: no more than three transactions a microframe. }
    if Settings.MaximumBurst > 2 then
      Settings.MaximumBurst := 2;
  end;

  if (EndpointType = XhciEndpointBulkIn) or (EndpointType = XhciEndpointBulkOut) then
  begin
    if Speed = UsbSpeedHigh then
      Settings.MaximumPacket := 512
    else if Speed = UsbSpeedFull then
    begin
      if Settings.MaximumPacket < 8 then
        Settings.MaximumPacket := 8;
      Settings.MaximumPacket := PowerOfTwoBelow(Settings.MaximumPacket);
      if Settings.MaximumPacket > 64 then
        Settings.MaximumPacket := 64;
    end;
  end;

  if XhciEndpointIsPeriodic(EndpointType) then
  begin
    Transactions := (Settings.MaximumBurst + 1) * (Settings.Mult + 1);
    if UsbSpeedIsSuper(Speed) and Shape.HasCompanion and (Shape.CompanionBytesPerInterval <> 0) then
      Settings.MaximumEsitPayload := Shape.CompanionBytesPerInterval
    else
      Settings.MaximumEsitPayload := Settings.MaximumPacket * Transactions;
    Settings.AverageTrbLength := Settings.MaximumEsitPayload;
  end
  else if EndpointType = XhciEndpointControl then
    Settings.AverageTrbLength := 8
  else
    { Bulk: a page per TRB at most, often less. }
    Settings.AverageTrbLength := 3072;
  if Settings.AverageTrbLength = 0 then
    Settings.AverageTrbLength := 1;
end;

procedure FillXhciEndpointContext(Context: PLongWord; const Settings: TXhciEndpointSettings; Dequeue: QWord);
var
  Index: Integer;
begin
  for Index := 0 to 7 do
    Context[Index] := 0;
  Context[0] := ((Settings.Mult and 3) shl 8) or ((Settings.IntervalExponent and $FF) shl 16) or
    (((Settings.MaximumEsitPayload shr 16) and $FF) shl 24);
  Context[1] := ((Settings.ErrorCount and 3) shl 1) or ((Settings.EndpointType and 7) shl 3) or
    ((Settings.MaximumBurst and $FF) shl 8) or ((Settings.MaximumPacket and $FFFF) shl 16);
  { The ring's address (16-byte aligned) and its cycle state in bit 0. }
  Context[2] := LongWord(Dequeue and $FFFFFFF1);
  Context[3] := LongWord(Dequeue shr 32);
  Context[4] := (Settings.AverageTrbLength and $FFFF) or ((Settings.MaximumEsitPayload and $FFFF) shl 16);
end;

procedure FillXhciSlotContext(Context: PLongWord; const Place: TXhciSlotPlace; ContextEntries: LongWord);
const
  SlotMultipleTranslator = LongWord(1) shl 25;
  SlotHub = LongWord(1) shl 26;
var
  Index: Integer;
  IsHub: Boolean;
begin
  for Index := 0 to 7 do
    Context[Index] := 0;
  IsHub := Place.HubPortCount > 0;
  Context[0] := (Place.RouteString and $FFFFF) or ((Place.Speed and $F) shl 20) or ((ContextEntries and $1F) shl 27);
  { A device behind a hub with a TT per port, and a high speed hub using
    them. }
  if Place.Translator.IsMultiple or (IsHub and Place.HubIsMultipleTranslator and (Place.Speed = UsbSpeedHigh)) then
    Context[0] := Context[0] or SlotMultipleTranslator;
  Context[1] := (Place.RootPort and $FF) shl 16;
  Context[2] := (Place.Translator.HubSlot and $FF) or ((Place.Translator.PortNumber and $FF) shl 8);
  if IsHub then
  begin
    Context[0] := Context[0] or SlotHub;
    Context[1] := Context[1] or ((Place.HubPortCount and $FF) shl 24);
    if Place.Speed = UsbSpeedHigh then
      Context[2] := Context[2] or ((Place.HubThinkTime and 3) shl 16);
  end;
end;

function XhciInitialControlPacketSize(Speed: LongWord): Word;
begin
  if UsbSpeedIsSuper(Speed) then
    Result := 512
  else if Speed = UsbSpeedLow then
    Result := 8
  else
    Result := 64;
end;

function XhciControlPacketSizeFromDescriptor(Speed: LongWord; Value: Byte; out Size: Word): Boolean;
begin
  Size := 0;
  if UsbSpeedIsSuper(Speed) then
  begin
    Result := (Value >= 1) and (Value <= 15);
    if Result then
      Size := Word(1) shl Value;
    Exit;
  end;
  case Speed of
    { High speed should be 64, but a device saying less is taken at its
      word. }
    UsbSpeedFull, UsbSpeedHigh:
      Result := Value in [8, 16, 32, 64];
    UsbSpeedLow:
      Result := Value = 8;
  else
    Result := False;
  end;
  if Result then
    Size := Value;
end;

function XhciReadsDescriptorFirst(Speed, Attempt: LongWord): Boolean;
begin
  Result := not UsbSpeedIsSuper(Speed) and (Attempt < (XhciSetUpAttempts + 1) div 2);
end;

end.
