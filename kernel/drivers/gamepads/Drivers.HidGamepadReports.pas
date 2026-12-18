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
  Generic HID joysticks and gamepads: where their buttons, axes and hat
  switches are, from the report descriptor (HID 1.11, 6.2.2; the usage
  tables' Generic Desktop, Simulation Controls and Button pages).

  A game controller's report descriptor has an application collection
  of the Generic Desktop page's Joystick (04h), Game Pad (05h) or
  Multi-axis Controller (08h). Its input fields are taken from the first
  report (by id) that holds any:

  - buttons: the Button page's usages, as variable fields, in the order
    of their usage numbers (button 1 first), up to 64;
  - axes: Generic Desktop X, Y, Z, Rx, Ry, Rz, Slider, Dial, Wheel and
    Simulation Controls Rudder, Throttle, Accelerator, Brake, Steering,
    each put where Linux's event devices put it (the order SDL's
    mapping database was written for): X to Rz first, then throttle
    (Slider, Throttle), rudder (Dial, Rudder), wheel (Wheel, Steering),
    accelerator and brake; a second axis of one kind takes the next
    place free after it. Scaled from their logical range to -32768 to
    32767;
  - hat switches (Generic Desktop 39h): eight directions from the
    logical minimum, clockwise from up (or four, of a range of four);
    anything outside the range is centred.

  Plain Pascal with no kernel dependencies (tools/GamepadReportTest).
}
unit Drivers.HidGamepadReports;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Drivers.HidReports;

type
  THidGamepadLayout = record
    UsesReportIds: Boolean;
    ReportId: Byte;
    ButtonCount: LongWord;
    Buttons: array[0..GamepadMaximumButtons - 1] of THidField;
    AxisCount: LongWord;
    Axes: array[0..GamepadMaximumAxes - 1] of THidField;
    HatCount: LongWord;
    Hats: array[0..GamepadMaximumHats - 1] of THidField;
  end;

{ Parses a report descriptor; True if it has a joystick, game pad or
  multi-axis controller with at least one button or axis. }
function ParseHidGamepadLayout(Data: PByte; Length: LongWord; out Layout: THidGamepadLayout): Boolean;
{ True if Report (its id byte first when ids are used) is the layout's. }
function IsHidGamepadReport(const Layout: THidGamepadLayout; Report: PByte; ReportLength: LongWord): Boolean;
{ Reads the buttons, axes and hats of a report of the layout into State
  (the rest of State is left alone). }
procedure ReadHidGamepadReport(const Layout: THidGamepadLayout; Report: PByte; ReportLength: LongWord;
  var State: TAbiGamepadState);
{ An axis value of Field's logical range as -32768 to 32767. }
function ScaleHidAxis(const Field: THidField; Value: LongInt): LongInt;
{ A hat switch value as GamepadHat* bits. }
function HatBitsFromHid(const Field: THidField; Value: LongInt): LongWord;

implementation

uses
  Runtime.Memory,
  Drivers.GamepadMessages;

const
  ItemTypeMain = 0;
  ItemTypeGlobal = 1;
  ItemTypeLocal = 2;
  LongItemPrefix = $FE;

  MainInput = $8;
  MainCollection = $A;
  MainEndCollection = $C;

  GlobalUsagePage = $0;
  GlobalLogicalMinimum = $1;
  GlobalLogicalMaximum = $2;
  GlobalReportSize = $7;
  GlobalReportId = $8;
  GlobalReportCount = $9;
  GlobalPush = $A;
  GlobalPop = $B;

  LocalUsage = $0;
  LocalUsageMinimum = $1;
  LocalUsageMaximum = $2;

  InputConstant = $01;
  InputVariable = $02;
  InputRelative = $04;

  CollectionApplication = 1;

  PageGenericDesktop = $01;
  PageSimulation = $02;
  PageButton = $09;

  UsageJoystick = $04;
  UsageGamePad = $05;
  UsageMultiAxis = $08;
  UsageHatSwitch = $39;

  MaximumUsages = 64;
  MaximumGlobalStack = 4;
  { The places of Linux's absolute axes this parser fills (ABS_X 0 to
    ABS_BRAKE 10), and how many there are before the hats (16). }
  AxisPlaces = 16;
  NoPlace = -1;
  MaximumReportIds = 16;

type
  TGlobals = record
    UsagePage: LongWord;
    LogicalMinimum: LongInt;
    LogicalMaximum: LongInt;
    LogicalMinimumSize: LongWord;
    LogicalMaximumSize: LongWord;
    ReportSize: LongWord;
    ReportId: LongWord;
    ReportCount: LongWord;
  end;

  TLocals = record
    Usages: array[0..MaximumUsages - 1] of LongWord;
    UsageCount: LongWord;
    UsageMinimum: LongWord;
    UsageMaximum: LongWord;
    HasMinimum: Boolean;
    HasMaximum: Boolean;
  end;

  TReportOffsets = record
    Ids: array[0..MaximumReportIds - 1] of Byte;
    Bits: array[0..MaximumReportIds - 1] of LongWord;
    Count: LongWord;
  end;

  TAxisCandidate = record
    Field: THidField;
    Place: LongInt;
  end;

  TButtonCandidate = record
    Field: THidField;
    Usage: LongWord;
  end;

  TParser = record
    Globals: TGlobals;
    Stack: array[0..MaximumGlobalStack - 1] of TGlobals;
    StackDepth: LongWord;
    Locals: TLocals;
    Offsets: TReportOffsets;
    CollectionDepth: LongWord;
    { The depth of the game controller's application collection (0:
      not inside one). }
    ControllerDepth: LongWord;
    UsesReportIds: Boolean;
    HasChosenReport: Boolean;
    ChosenReportId: Byte;
    Buttons: array[0..GamepadMaximumButtons - 1] of TButtonCandidate;
    ButtonCount: LongWord;
    Axes: array[0..GamepadMaximumAxes - 1] of TAxisCandidate;
    AxisCount: LongWord;
    PlaceTaken: array[0..AxisPlaces - 1] of Boolean;
    Hats: array[0..GamepadMaximumHats - 1] of THidField;
    HatCount: LongWord;
  end;

{ An item's data: unsigned, or sign-extended from its size. }
function ItemUnsigned(Data: PByte; Size: LongWord): LongWord;
var
  Index: LongWord;
begin
  Result := 0;
  Index := 0;
  while Index < Size do
  begin
    Result := Result or (LongWord(Data[Index]) shl (Index * 8));
    Inc(Index);
  end;
end;

function ItemSigned(Data: PByte; Size: LongWord): LongInt;
begin
  case Size of
    1: Result := ShortInt(Data[0]);
    2: Result := SmallInt(ItemUnsigned(Data, 2));
    4: Result := LongInt(ItemUnsigned(Data, 4));
  else
    Result := 0;
  end;
end;

{ Where report Id's next field starts (a new id starts at bit 0). }
function OffsetSlot(var Offsets: TReportOffsets; Id: Byte): Integer;
var
  Index: LongWord;
begin
  Index := 0;
  while Index < Offsets.Count do
  begin
    if Offsets.Ids[Index] = Id then
      Exit(Integer(Index));
    Inc(Index);
  end;
  if Offsets.Count = MaximumReportIds then
    Exit(-1);
  Offsets.Ids[Offsets.Count] := Id;
  Offsets.Bits[Offsets.Count] := 0;
  Inc(Offsets.Count);
  Result := Integer(Offsets.Count - 1);
end;

{ The usage of field Index of the main item: from the list, or the
  range; the last one repeats. 0 if none. Page in the high half. }
function UsageOfField(const Parser: TParser; Index: LongWord): LongWord;
var
  Usage: LongWord;
begin
  if Parser.Locals.UsageCount > 0 then
  begin
    if Index >= Parser.Locals.UsageCount then
      Index := Parser.Locals.UsageCount - 1;
    Usage := Parser.Locals.Usages[Index];
  end
  else if Parser.Locals.HasMinimum then
  begin
    Usage := Parser.Locals.UsageMinimum + Index;
    if Parser.Locals.HasMaximum and (Usage > Parser.Locals.UsageMaximum) then
      Usage := Parser.Locals.UsageMaximum;
  end
  else
    Exit(0);
  if (Usage shr 16) = 0 then
    Usage := Usage or (Parser.Globals.UsagePage shl 16);
  Result := Usage;
end;

{ Linux's place for an axis usage (ABS_*), NoPlace if it is no axis. }
function AxisPlaceOf(Usage: LongWord): LongInt;
var
  Page: LongWord;
  Id: LongWord;
begin
  Page := Usage shr 16;
  Id := Usage and $FFFF;
  Result := NoPlace;
  if Page = PageGenericDesktop then
    case Id of
      $30..$35: Result := LongInt(Id - $30);   { X, Y, Z, Rx, Ry, Rz }
      $36: Result := 6;                        { Slider: throttle }
      $37: Result := 7;                        { Dial: rudder }
      $38: Result := 8;                        { Wheel }
    end
  else if Page = PageSimulation then
    case Id of
      $BA: Result := 7;                        { Rudder }
      $BB: Result := 6;                        { Throttle }
      $C4: Result := 9;                        { Accelerator: gas }
      $C5: Result := 10;                       { Brake }
      $C8: Result := 8;                        { Steering: wheel }
    end;
end;

function FreePlaceFrom(var Parser: TParser; Place: LongInt): LongInt;
begin
  while (Place < AxisPlaces) and Parser.PlaceTaken[Place] do
    Inc(Place);
  if Place >= AxisPlaces then
    Exit(NoPlace);
  Result := Place;
end;

procedure AddAxis(var Parser: TParser; const Field: THidField; Usage: LongWord);
var
  Place: LongInt;
begin
  Place := AxisPlaceOf(Usage);
  if Place = NoPlace then
    Exit;
  Place := FreePlaceFrom(Parser, Place);
  if (Place = NoPlace) or (Parser.AxisCount = GamepadMaximumAxes) then
    Exit;
  Parser.PlaceTaken[Place] := True;
  Parser.Axes[Parser.AxisCount].Field := Field;
  Parser.Axes[Parser.AxisCount].Place := Place;
  Inc(Parser.AxisCount);
end;

procedure AddButton(var Parser: TParser; const Field: THidField; Usage: LongWord);
begin
  if Parser.ButtonCount = GamepadMaximumButtons then
    Exit;
  Parser.Buttons[Parser.ButtonCount].Field := Field;
  Parser.Buttons[Parser.ButtonCount].Usage := Usage and $FFFF;
  Inc(Parser.ButtonCount);
end;

procedure AddHat(var Parser: TParser; const Field: THidField);
begin
  if Parser.HatCount = GamepadMaximumHats then
    Exit;
  Parser.Hats[Parser.HatCount] := Field;
  Inc(Parser.HatCount);
end;

{ The logical range as the descriptor meant it: a maximum written in
  fewer bytes than its value needs (255 as FFh) is unsigned when the
  minimum is not negative. }
procedure LogicalRange(const Globals: TGlobals; out Minimum, Maximum: LongInt);
begin
  Minimum := Globals.LogicalMinimum;
  Maximum := Globals.LogicalMaximum;
  if (Minimum >= 0) and (Maximum < Minimum) then
    case Globals.LogicalMaximumSize of
      1: Maximum := Maximum and $FF;
      2: Maximum := Maximum and $FFFF;
    end;
end;

{ An Input main item: its fields, if inside the controller's collection
  and in the chosen report. }
procedure TakeInput(var Parser: TParser; Flags: LongWord);
var
  Slot: Integer;
  StartBit: LongWord;
  TotalBits: QWord;
  Index: LongWord;
  Field: THidField;
  Usage: LongWord;
  Minimum: LongInt;
  Maximum: LongInt;
  ReportId: Byte;
begin
  ReportId := Byte(Parser.Globals.ReportId);
  Slot := OffsetSlot(Parser.Offsets, ReportId);
  if Slot < 0 then
    Exit;
  StartBit := Parser.Offsets.Bits[Slot];
  TotalBits := QWord(Parser.Globals.ReportSize) * Parser.Globals.ReportCount;
  if QWord(StartBit) + TotalBits > MaximumHidReportBits then
  begin
    { A report longer than any packet: nothing of it is used. }
    Parser.Offsets.Bits[Slot] := MaximumHidReportBits + 1;
    Exit;
  end;
  Parser.Offsets.Bits[Slot] := StartBit + LongWord(TotalBits);
  if (Parser.ControllerDepth = 0) or ((Flags and InputConstant) <> 0) or
     ((Flags and InputVariable) = 0) or (Parser.Globals.ReportSize = 0) or
     (Parser.Globals.ReportSize > 32) then
    Exit;
  if Parser.HasChosenReport and (Parser.ChosenReportId <> ReportId) then
    Exit;
  LogicalRange(Parser.Globals, Minimum, Maximum);
  Index := 0;
  while Index < Parser.Globals.ReportCount do
  begin
    Usage := UsageOfField(Parser, Index);
    ZeroMemory(@Field, SizeOf(Field));
    Field.Present := True;
    Field.Relative := (Flags and InputRelative) <> 0;
    Field.BitSize := Byte(Parser.Globals.ReportSize);
    Field.BitOffset := StartBit + Index * Parser.Globals.ReportSize;
    Field.LogicalMinimum := Minimum;
    Field.LogicalMaximum := Maximum;
    if (Usage shr 16) = PageButton then
    begin
      AddButton(Parser, Field, Usage);
      Parser.HasChosenReport := True;
    end
    else if Usage = (PageGenericDesktop shl 16) or UsageHatSwitch then
    begin
      AddHat(Parser, Field);
      Parser.HasChosenReport := True;
    end
    else if AxisPlaceOf(Usage) <> NoPlace then
    begin
      AddAxis(Parser, Field, Usage);
      Parser.HasChosenReport := True;
    end;
    if Parser.HasChosenReport then
      Parser.ChosenReportId := ReportId;
    Inc(Index);
  end;
end;

procedure TakeCollection(var Parser: TParser; Kind: LongWord);
var
  Usage: LongWord;
begin
  Inc(Parser.CollectionDepth);
  if (Kind <> CollectionApplication) or (Parser.ControllerDepth <> 0) then
    Exit;
  Usage := UsageOfField(Parser, 0);
  if (Usage = (PageGenericDesktop shl 16) or UsageJoystick) or
     (Usage = (PageGenericDesktop shl 16) or UsageGamePad) or
     (Usage = (PageGenericDesktop shl 16) or UsageMultiAxis) then
    Parser.ControllerDepth := Parser.CollectionDepth;
end;

procedure TakeEndCollection(var Parser: TParser);
begin
  if Parser.CollectionDepth = 0 then
    Exit;
  if Parser.ControllerDepth = Parser.CollectionDepth then
    Parser.ControllerDepth := 0;
  Dec(Parser.CollectionDepth);
end;

procedure TakeGlobal(var Parser: TParser; Tag: LongWord; Data: PByte; Size: LongWord);
begin
  case Tag of
    GlobalUsagePage: Parser.Globals.UsagePage := ItemUnsigned(Data, Size) and $FFFF;
    GlobalLogicalMinimum:
      begin
        Parser.Globals.LogicalMinimum := ItemSigned(Data, Size);
        Parser.Globals.LogicalMinimumSize := Size;
      end;
    GlobalLogicalMaximum:
      begin
        Parser.Globals.LogicalMaximum := ItemSigned(Data, Size);
        Parser.Globals.LogicalMaximumSize := Size;
      end;
    GlobalReportSize: Parser.Globals.ReportSize := ItemUnsigned(Data, Size);
    GlobalReportId:
      begin
        Parser.Globals.ReportId := ItemUnsigned(Data, Size) and $FF;
        Parser.UsesReportIds := True;
      end;
    GlobalReportCount: Parser.Globals.ReportCount := ItemUnsigned(Data, Size);
    GlobalPush:
      if Parser.StackDepth < MaximumGlobalStack then
      begin
        Parser.Stack[Parser.StackDepth] := Parser.Globals;
        Inc(Parser.StackDepth);
      end;
    GlobalPop:
      if Parser.StackDepth > 0 then
      begin
        Dec(Parser.StackDepth);
        Parser.Globals := Parser.Stack[Parser.StackDepth];
      end;
  end;
end;

procedure TakeLocal(var Parser: TParser; Tag: LongWord; Data: PByte; Size: LongWord);
var
  Value: LongWord;
begin
  Value := ItemUnsigned(Data, Size);
  case Tag of
    LocalUsage:
      if Parser.Locals.UsageCount < MaximumUsages then
      begin
        Parser.Locals.Usages[Parser.Locals.UsageCount] := Value;
        Inc(Parser.Locals.UsageCount);
      end;
    LocalUsageMinimum:
      begin
        Parser.Locals.UsageMinimum := Value;
        Parser.Locals.HasMinimum := True;
      end;
    LocalUsageMaximum:
      begin
        Parser.Locals.UsageMaximum := Value;
        Parser.Locals.HasMaximum := True;
      end;
  end;
end;

{ Buttons by usage number (insertion sort: at most 64). }
procedure SortButtons(var Parser: TParser);
var
  Index: LongWord;
  Inner: LongWord;
  Moving: TButtonCandidate;
begin
  Index := 1;
  while Index < Parser.ButtonCount do
  begin
    Moving := Parser.Buttons[Index];
    Inner := Index;
    while (Inner > 0) and (Parser.Buttons[Inner - 1].Usage > Moving.Usage) do
    begin
      Parser.Buttons[Inner] := Parser.Buttons[Inner - 1];
      Dec(Inner);
    end;
    Parser.Buttons[Inner] := Moving;
    Inc(Index);
  end;
end;

procedure SortAxes(var Parser: TParser);
var
  Index: LongWord;
  Inner: LongWord;
  Moving: TAxisCandidate;
begin
  Index := 1;
  while Index < Parser.AxisCount do
  begin
    Moving := Parser.Axes[Index];
    Inner := Index;
    while (Inner > 0) and (Parser.Axes[Inner - 1].Place > Moving.Place) do
    begin
      Parser.Axes[Inner] := Parser.Axes[Inner - 1];
      Dec(Inner);
    end;
    Parser.Axes[Inner] := Moving;
    Inc(Index);
  end;
end;

function ParseHidGamepadLayout(Data: PByte; Length: LongWord; out Layout: THidGamepadLayout): Boolean;
var
  Parser: TParser;
  Position: LongWord;
  Prefix: Byte;
  Size: LongWord;
  ItemType: LongWord;
  Tag: LongWord;
  Index: LongWord;
begin
  ZeroMemory(@Layout, SizeOf(Layout));
  ZeroMemory(@Parser, SizeOf(Parser));
  Position := 0;
  while Position < Length do
  begin
    Prefix := Data[Position];
    if Prefix = LongItemPrefix then
    begin
      if Position + 1 >= Length then
        Break;
      Position := Position + 3 + Data[Position + 1];
      Continue;
    end;
    Size := Prefix and 3;
    if Size = 3 then
      Size := 4;
    if Position + 1 + Size > Length then
      Break;
    ItemType := (Prefix shr 2) and 3;
    Tag := Prefix shr 4;
    case ItemType of
      ItemTypeMain:
        begin
          case Tag of
            MainInput: TakeInput(Parser, ItemUnsigned(@Data[Position + 1], Size));
            MainCollection: TakeCollection(Parser, ItemUnsigned(@Data[Position + 1], Size));
            MainEndCollection: TakeEndCollection(Parser);
          end;
          ZeroMemory(@Parser.Locals, SizeOf(Parser.Locals));
        end;
      ItemTypeGlobal: TakeGlobal(Parser, Tag, @Data[Position + 1], Size);
      ItemTypeLocal: TakeLocal(Parser, Tag, @Data[Position + 1], Size);
    end;
    Position := Position + 1 + Size;
  end;
  SortButtons(Parser);
  SortAxes(Parser);
  Layout.UsesReportIds := Parser.UsesReportIds;
  Layout.ReportId := Parser.ChosenReportId;
  Layout.ButtonCount := Parser.ButtonCount;
  Index := 0;
  while Index < Parser.ButtonCount do
  begin
    Layout.Buttons[Index] := Parser.Buttons[Index].Field;
    Inc(Index);
  end;
  Layout.AxisCount := Parser.AxisCount;
  Index := 0;
  while Index < Parser.AxisCount do
  begin
    Layout.Axes[Index] := Parser.Axes[Index].Field;
    Inc(Index);
  end;
  Layout.HatCount := Parser.HatCount;
  Index := 0;
  while Index < Parser.HatCount do
  begin
    Layout.Hats[Index] := Parser.Hats[Index];
    Inc(Index);
  end;
  Result := (Layout.ButtonCount > 0) or (Layout.AxisCount > 0);
end;

function IsHidGamepadReport(const Layout: THidGamepadLayout; Report: PByte; ReportLength: LongWord): Boolean;
begin
  if not Layout.UsesReportIds then
    Exit(ReportLength > 0);
  Result := (ReportLength > 1) and (Report[0] = Layout.ReportId);
end;

function ScaleHidAxis(const Field: THidField; Value: LongInt): LongInt;
var
  Span: Int64;
begin
  Span := Int64(Field.LogicalMaximum) - Field.LogicalMinimum;
  if Span <= 0 then
    Exit(0);
  if Value < Field.LogicalMinimum then
    Value := Field.LogicalMinimum;
  if Value > Field.LogicalMaximum then
    Value := Field.LogicalMaximum;
  Result := LongInt((Int64(Value) - Field.LogicalMinimum) * 65535 div Span + GamepadAxisMinimum);
end;

function HatBitsFromHid(const Field: THidField; Value: LongInt): LongWord;
var
  Span: Int64;
  Direction: Int64;
begin
  Span := Int64(Field.LogicalMaximum) - Field.LogicalMinimum + 1;
  Direction := Int64(Value) - Field.LogicalMinimum;
  if (Direction < 0) or (Direction >= Span) then
    Exit(0);
  if Span = 4 then
    Direction := Direction * 2
  else if Span <> 8 then
    Exit(0);
  Result := HatBitsFromDirection(LongWord(Direction));
end;

procedure ReadHidGamepadReport(const Layout: THidGamepadLayout; Report: PByte; ReportLength: LongWord;
  var State: TAbiGamepadState);
var
  Index: LongWord;
  Value: LongInt;
begin
  Index := 0;
  while Index < Layout.ButtonCount do
  begin
    Value := ReadHidField(Layout.UsesReportIds, Layout.Buttons[Index], Report, ReportLength);
    if Value <> 0 then
      State.Buttons := State.Buttons or (QWord(1) shl Index)
    else
      State.Buttons := State.Buttons and not (QWord(1) shl Index);
    Inc(Index);
  end;
  Index := 0;
  while Index < Layout.AxisCount do
  begin
    Value := ReadHidField(Layout.UsesReportIds, Layout.Axes[Index], Report, ReportLength);
    State.Axes[Index] := ScaleHidAxis(Layout.Axes[Index], Value);
    Inc(Index);
  end;
  Index := 0;
  while Index < Layout.HatCount do
  begin
    Value := ReadHidField(Layout.UsesReportIds, Layout.Hats[Index], Report, ReportLength);
    State.Hats[Index] := HatBitsFromHid(Layout.Hats[Index], Value);
    Inc(Index);
  end;
end;

end.
