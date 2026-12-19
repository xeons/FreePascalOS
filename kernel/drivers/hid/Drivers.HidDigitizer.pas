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
  Precision touchpads in a HID report descriptor (Drivers.HidFieldTable):
  the digitizer page's (0Dh) Touch Pad application collection, as the
  precision touchpad protocol lays it out (the one every modern laptop
  touchpad speaks; Linux's hid-multitouch reads the same).

  Its input report carries one logical collection per finger (usage
  Finger, 22h): Tip Switch (42h, touching), Confidence (47h: a finger,
  not a palm), Contact Identifier (51h), X and Y (generic desktop 30h,
  31h, with their physical range and unit), and maybe Width (48h),
  Height (49h) and Tip Pressure (30h); and once per report Scan Time
  (56h, 100 microsecond steps), Contact Count (54h) and the buttons
  (button page 1-3: a clickpad's surface is button 1). A report with
  fewer finger collections than the touchpad has contacts sends a frame
  in several reports (hybrid mode: Drivers.TouchpadFrames).

  Feature reports: Contact Count Maximum (55h) and Pad Type (59h: 0 a
  clickpad, 1 a pressure pad, 2 one with buttons of its own), and in the
  Device Configuration application collection (0Eh) Input Mode (52h: 3
  for multi-touch reports; the device starts as a mouse), Surface Switch
  (57h) and Button Switch (58h) (1: report them), Latency Mode (60h).

  The physical size: the X and Y fields' physical maximum minus minimum
  in their unit (centimetres or inches, the unit's low nibbles 11h or
  13h) times ten to the unit exponent, as hundredths of a millimetre.

  Plain Pascal (host tested by tools/TouchpadTest).
}
unit Drivers.HidDigitizer;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidFieldTable;

const
  MaximumReportFingers = 10;
  MaximumTouchpadButtons = 3;

  UsageDigitizerTouchPad = $000D0005;
  UsageDigitizerDeviceConfiguration = $000D000E;
  UsageDigitizerFinger = $000D0022;
  UsageDigitizerTipPressure = $000D0030;
  UsageDigitizerTipSwitch = $000D0042;
  UsageDigitizerConfidence = $000D0047;
  UsageDigitizerWidth = $000D0048;
  UsageDigitizerHeight = $000D0049;
  UsageDigitizerContactId = $000D0051;
  UsageDigitizerInputMode = $000D0052;
  UsageDigitizerContactCount = $000D0054;
  UsageDigitizerContactCountMaximum = $000D0055;
  UsageDigitizerScanTime = $000D0056;
  UsageDigitizerSurfaceSwitch = $000D0057;
  UsageDigitizerButtonSwitch = $000D0058;
  UsageDigitizerPadType = $000D0059;
  UsageDigitizerLatencyMode = $000D0060;
  UsageDesktopX = $00010030;
  UsageDesktopY = $00010031;

  InputModeMouse = 0;
  InputModeMultiTouch = 3;

  PadTypeClickpad = 0;
  PadTypePressure = 1;
  PadTypeDiscreteButtons = 2;
  PadTypeUnknown = -1;

type
  { Where a field is (Present False: the report has none). }
  TTouchField = record
    Present: Boolean;
    Field: THidFieldInfo;
  end;

  TFingerFields = record
    TipSwitch: TTouchField;
    Confidence: TTouchField;
    ContactId: TTouchField;
    X: TTouchField;
    Y: TTouchField;
    Width: TTouchField;
    Height: TTouchField;
    Pressure: TTouchField;
  end;

  TTouchpadInputLayout = record
    ReportId: Byte;
    ReportBytes: LongWord;
    FingerCount: Integer;
    Fingers: array[0..MaximumReportFingers - 1] of TFingerFields;
    ContactCount: TTouchField;
    ScanTime: TTouchField;
    Buttons: array[1..MaximumTouchpadButtons] of TTouchField;
  end;

  { A feature to set: its report and where the value goes. }
  TTouchpadFeature = record
    Present: Boolean;
    ReportId: Byte;
    ReportBytes: LongWord;
    Field: THidFieldInfo;
  end;

  TTouchpadLayout = record
    UsesReportIds: Boolean;
    Input: TTouchpadInputLayout;
    ContactCountMaximum: TTouchpadFeature;
    PadType: TTouchpadFeature;
    InputMode: TTouchpadFeature;
    SurfaceSwitch: TTouchpadFeature;
    ButtonSwitch: TTouchpadFeature;
    LatencyMode: TTouchpadFeature;
    { The surface's logical ranges and physical size (hundredths of a
      millimetre; 0 if the descriptor does not say). }
    LogicalMinimumX: LongInt;
    LogicalMaximumX: LongInt;
    LogicalMinimumY: LongInt;
    LogicalMaximumY: LongInt;
    WidthHundredthsMm: LongWord;
    HeightHundredthsMm: LongWord;
  end;
  PTouchpadLayout = ^TTouchpadLayout;

{ Finds a precision touchpad in the table; False if there is none (or
  its input report has no finger with X and Y). }
function FindTouchpadLayout(constref Table: THidFieldTable; out Layout: TTouchpadLayout): Boolean;
{ A field's physical extent in hundredths of a millimetre, 0 if its unit
  is not a length the descriptor gives. }
function PhysicalHundredthsMm(constref Field: THidFieldInfo): LongWord;
{ The feature report setting Feature to Value (other fields zero, the id
  byte first when ids are used); its length, 0 if it does not fit. }
function BuildFeatureReport(constref Layout: TTouchpadLayout; constref Feature: TTouchpadFeature; Value: LongInt;
  Buffer: PByte; Capacity: LongWord): LongWord;
{ Feature's value in a report read back (its id byte first when ids are
  used); Default if it is not there. }
function ReadFeatureValue(constref Layout: TTouchpadLayout; constref Feature: TTouchpadFeature; Report: PByte;
  Length: LongWord; Default: LongInt): LongInt;

implementation

const
  UnitSystemMask = $F;
  UnitLengthMask = $F0;
  UnitSiLinear = $1;
  UnitEnglishLinear = $3;
  UnitLengthFirstPower = $10;
  HundredthsMmPerCentimetre = 1000;
  HundredthsMmPerInch = 2540;

procedure ZeroBytes(Target: Pointer; Count: PtrUInt);
var
  Bytes: PByte;
begin
  Bytes := PByte(Target);
  while Count > 0 do
  begin
    Bytes^ := 0;
    Inc(Bytes);
    Dec(Count);
  end;
end;

function PhysicalHundredthsMm(constref Field: THidFieldInfo): LongWord;
var
  Extent: Int64;
  PerUnit: Int64;
  Exponent: Integer;
begin
  Result := 0;
  Extent := Int64(Field.PhysicalMaximum) - Field.PhysicalMinimum;
  if (Extent <= 0) or ((Field.UnitCode and UnitLengthMask) <> UnitLengthFirstPower) then
    Exit;
  case Field.UnitCode and UnitSystemMask of
    UnitSiLinear: PerUnit := HundredthsMmPerCentimetre;
    UnitEnglishLinear: PerUnit := HundredthsMmPerInch;
  else
    Exit;
  end;
  Extent := Extent * PerUnit;
  Exponent := Field.UnitExponent;
  while (Exponent > 0) and (Extent < High(LongInt)) do
  begin
    Extent := Extent * 10;
    Dec(Exponent);
  end;
  while Exponent < 0 do
  begin
    Extent := Extent div 10;
    Inc(Exponent);
  end;
  if (Extent > 0) and (Extent < High(LongInt)) then
    Result := LongWord(Extent);
end;

{ The finger index of a field's collection in this report (one per
  Finger collection, in the order they come), -1 if it is not in one. }
function FingerIndexOf(constref Table: THidFieldTable; constref Field: THidFieldInfo;
  var FingerCollections: array of Integer; var FingerCount: Integer): Integer;
var
  Collection: Integer;
  Index: Integer;
begin
  Collection := EnclosingCollection(Table, Field.Collection, UsageDigitizerFinger);
  if Collection = NoCollection then
    Exit(-1);
  for Index := 0 to FingerCount - 1 do
    if FingerCollections[Index] = Collection then
      Exit(Index);
  if FingerCount > High(FingerCollections) then
    Exit(-1);
  FingerCollections[FingerCount] := Collection;
  Result := FingerCount;
  Inc(FingerCount);
end;

procedure Take(var Target: TTouchField; constref Field: THidFieldInfo);
begin
  if Target.Present then
    Exit;
  Target.Present := True;
  Target.Field := Field;
end;

procedure NoteFingerField(var Finger: TFingerFields; constref Field: THidFieldInfo);
begin
  case Field.Usage of
    UsageDigitizerTipSwitch: Take(Finger.TipSwitch, Field);
    UsageDigitizerConfidence: Take(Finger.Confidence, Field);
    UsageDigitizerContactId: Take(Finger.ContactId, Field);
    UsageDesktopX: Take(Finger.X, Field);
    UsageDesktopY: Take(Finger.Y, Field);
    UsageDigitizerWidth: Take(Finger.Width, Field);
    UsageDigitizerHeight: Take(Finger.Height, Field);
    UsageDigitizerTipPressure: Take(Finger.Pressure, Field);
  end;
end;

procedure NoteReportField(var Input: TTouchpadInputLayout; constref Field: THidFieldInfo);
var
  Button: LongWord;
begin
  if Field.Usage = UsageDigitizerContactCount then
    Take(Input.ContactCount, Field)
  else if Field.Usage = UsageDigitizerScanTime then
    Take(Input.ScanTime, Field)
  else if (Field.Usage shr 16) = HidPageButton then
  begin
    Button := Field.Usage and $FFFF;
    if (Button >= 1) and (Button <= MaximumTouchpadButtons) then
      Take(Input.Buttons[Button], Field);
  end;
end;

{ The input report of the touch pad collection with the most fingers
  (a device may describe more than one; the first wins a tie). }
function FindInputReport(constref Table: THidFieldTable; TouchPad: Integer; out Input: TTouchpadInputLayout): Boolean;
var
  Candidate: TTouchpadInputLayout;
  FingerCollections: array[0..MaximumReportFingers - 1] of Integer;
  Report: Integer;
  Index: Integer;
  Finger: Integer;
  Field: PHidFieldInfo;
begin
  ZeroBytes(@Input, SizeOf(Input));
  Result := False;
  for Report := 0 to Table.ReportCount - 1 do
  begin
    if Table.Reports[Report].Kind <> HidInputReport then
      Continue;
    ZeroBytes(@Candidate, SizeOf(Candidate));
    Candidate.ReportId := Table.Reports[Report].Id;
    Candidate.ReportBytes := HidReportBytes(Table, HidInputReport, Candidate.ReportId);
    for Index := 0 to Table.FieldCount - 1 do
    begin
      Field := @Table.Fields[Index];
      if (Field^.Kind <> HidInputReport) or (Field^.ReportId <> Candidate.ReportId) or
         not CollectionIsWithin(Table, Field^.Collection, TouchPad) then
        Continue;
      Finger := FingerIndexOf(Table, Field^, FingerCollections, Candidate.FingerCount);
      if Finger >= 0 then
        NoteFingerField(Candidate.Fingers[Finger], Field^)
      else
        NoteReportField(Candidate, Field^);
    end;
    if (Candidate.FingerCount > Input.FingerCount) and Candidate.Fingers[0].X.Present and
       Candidate.Fingers[0].Y.Present then
    begin
      Input := Candidate;
      Result := True;
    end;
  end;
end;

procedure TakeFeature(constref Table: THidFieldTable; var Feature: TTouchpadFeature; constref Field: THidFieldInfo);
begin
  if Feature.Present then
    Exit;
  Feature.Present := True;
  Feature.ReportId := Field.ReportId;
  Feature.ReportBytes := HidReportBytes(Table, HidFeatureReport, Field.ReportId);
  Feature.Field := Field;
end;

procedure FindFeatures(constref Table: THidFieldTable; var Layout: TTouchpadLayout);
var
  Index: Integer;
  Field: PHidFieldInfo;
begin
  for Index := 0 to Table.FieldCount - 1 do
  begin
    Field := @Table.Fields[Index];
    if Field^.Kind <> HidFeatureReport then
      Continue;
    case Field^.Usage of
      UsageDigitizerContactCountMaximum: TakeFeature(Table, Layout.ContactCountMaximum, Field^);
      UsageDigitizerPadType: TakeFeature(Table, Layout.PadType, Field^);
      UsageDigitizerInputMode: TakeFeature(Table, Layout.InputMode, Field^);
      UsageDigitizerSurfaceSwitch: TakeFeature(Table, Layout.SurfaceSwitch, Field^);
      UsageDigitizerButtonSwitch: TakeFeature(Table, Layout.ButtonSwitch, Field^);
      UsageDigitizerLatencyMode: TakeFeature(Table, Layout.LatencyMode, Field^);
    end;
  end;
end;

function FindTouchpadLayout(constref Table: THidFieldTable; out Layout: TTouchpadLayout): Boolean;
var
  Index: Integer;
  TouchPad: Integer;
begin
  ZeroBytes(@Layout, SizeOf(Layout));
  Result := False;
  for Index := 0 to Table.CollectionCount - 1 do
  begin
    if (Table.Collections[Index].Usage <> UsageDigitizerTouchPad) or
       (Table.Collections[Index].Kind <> HidCollectionApplication) then
      Continue;
    TouchPad := Index;
    if FindInputReport(Table, TouchPad, Layout.Input) then
    begin
      Result := True;
      Break;
    end;
  end;
  if not Result then
    Exit;
  Layout.UsesReportIds := Table.UsesReportIds;
  FindFeatures(Table, Layout);
  with Layout.Input.Fingers[0] do
  begin
    Layout.LogicalMinimumX := X.Field.LogicalMinimum;
    Layout.LogicalMaximumX := X.Field.LogicalMaximum;
    Layout.LogicalMinimumY := Y.Field.LogicalMinimum;
    Layout.LogicalMaximumY := Y.Field.LogicalMaximum;
    Layout.WidthHundredthsMm := PhysicalHundredthsMm(X.Field);
    Layout.HeightHundredthsMm := PhysicalHundredthsMm(Y.Field);
  end;
end;

function BuildFeatureReport(constref Layout: TTouchpadLayout; constref Feature: TTouchpadFeature; Value: LongInt;
  Buffer: PByte; Capacity: LongWord): LongWord;
var
  Start: LongWord;
begin
  Result := 0;
  if not Feature.Present then
    Exit;
  Start := 0;
  if Layout.UsesReportIds then
    Start := 1;
  if (Feature.ReportBytes = 0) or (Start + Feature.ReportBytes > Capacity) then
    Exit;
  ZeroBytes(Buffer, Start + Feature.ReportBytes);
  if Start = 1 then
    Buffer[0] := Feature.ReportId;
  WriteFieldValue(Feature.Field, Buffer + Start, Feature.ReportBytes, Value);
  Result := Start + Feature.ReportBytes;
end;

function ReadFeatureValue(constref Layout: TTouchpadLayout; constref Feature: TTouchpadFeature; Report: PByte;
  Length: LongWord; Default: LongInt): LongInt;
var
  Start: LongWord;
begin
  Result := Default;
  if not Feature.Present then
    Exit;
  Start := 0;
  if Layout.UsesReportIds then
  begin
    if (Length < 1) or (Report[0] <> Feature.ReportId) then
      Exit;
    Start := 1;
  end;
  if QWord(Feature.Field.BitOffset) + Feature.Field.BitSize > QWord(Length - Start) * 8 then
    Exit;
  Result := ReadFieldValue(Feature.Field, Report + Start, Length - Start);
end;

end.
