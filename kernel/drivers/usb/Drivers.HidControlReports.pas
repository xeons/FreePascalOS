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
  A HID interface's control keys: the consumer page's (0Ch: volume,
  mute, play/pause, next and previous track, brightness, calculator,
  browser keys) and the generic desktop page's system controls (01h:
  power down 81h, sleep 82h, wake 83h) and wireless radio button (C6h,
  the airplane mode key). Keyboards send them in reports of their own,
  beside the keyboard's: the Framework Laptop 16's QMK modules on their
  shared interface as report 3 (system control, an array of one 16-bit
  usage), 4 (consumer control, the same) and 5 (the radio button, one
  bit).

  ParseHidControls walks the report descriptor on its own (the keyboard
  and pointer parser, Drivers.HidReports, is left alone) and notes every
  Input field that can hold such a key: an array whose usages are on
  those pages (each entry's value V is usage UsageMinimum + V - the
  logical minimum, or the V-th usage listed; outside the logical range
  nothing is held), or a variable whose usage is one (a bit set: held).
  ReadHeldControls gives the keys held in one report; the driver
  compares them with the report's last ones for presses and releases.
  ControlKeyCode turns a usage into the key code input events carry
  (Abi KeyCode*).

  Plain Pascal with no kernel dependencies (the host test
  tools/UsbDescriptorTest uses it too).
}
unit Drivers.HidControlReports;

{$mode objfpc}
{$pointermath on}

interface

const
  { Fields noted (a bitmap of controls is a field per bit). }
  MaximumControlFields = 32;
  { Usages listed for one array (beyond: the array is not used). }
  MaximumControlListedUsages = 16;
  { Keys held at once in one report. }
  MaximumControlsHeld = 8;

  HidPageGenericDesktop = $01;
  HidPageConsumer = $0C;

type
  THidControlField = record
    ReportId: Byte;
    IsArray: Boolean;
    BitSize: Byte;
    BitOffset: LongWord;
    { Array entries (1 for a variable). }
    Count: LongWord;
    LogicalMinimum: LongInt;
    LogicalMaximum: LongInt;
    { Usages as page shl 16 or usage. A variable: UsageMinimum. An
      array: a range, or ListedUsages[0..ListedCount - 1]. }
    UsageMinimum: LongWord;
    UsageMaximum: LongWord;
    ListedCount: Integer;
    ListedUsages: array[0..MaximumControlListedUsages - 1] of LongWord;
  end;

  THidControlLayout = record
    UsesReportIds: Boolean;
    FieldCount: Integer;
    Fields: array[0..MaximumControlFields - 1] of THidControlField;
  end;

  THidHeldControls = record
    Count: Integer;
    Usages: array[0..MaximumControlsHeld - 1] of LongWord;
  end;

{ The control fields of a report descriptor; True if there is one. }
function ParseHidControls(Data: PByte; Length: LongWord; out Layout: THidControlLayout): Boolean;
{ True if Report (its id first when ids are used) is one with control
  fields; Held: the keys it holds (usages with a key code only). }
function ReadHeldControls(const Layout: THidControlLayout; Report: PByte; ReportLength: LongWord;
  out Held: THidHeldControls): Boolean;
{ The report id of Report (0 without ids, or an empty report). }
function ControlReportId(const Layout: THidControlLayout; Report: PByte; ReportLength: LongWord): Byte;
function HeldControlsHold(const Held: THidHeldControls; Usage: LongWord): Boolean;
{ The key code (KeyCode*) of a control usage; 0 if it has none. }
function ControlKeyCode(Usage: LongWord): LongWord;
{ The usage's name for the log ('' if it has no key code). }
function ControlUsageName(Usage: LongWord): PChar;

implementation

uses
  Runtime.Memory;

const
  ItemTypeMain = 0;
  ItemTypeGlobal = 1;
  ItemTypeLocal = 2;
  LongItemPrefix = $FE;

  MainInput = $8;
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

  { The longest report a field may reach into (as Drivers.HidReports). }
  MaximumReportBits = 1024 * 8;
  MaximumReports = 16;
  MaximumStackDepth = 4;

  { Key codes (Abi.SystemCalls: KeyCode*). }
  Extended = $100;
  NoScanCode = $200;

type
  TGlobals = record
    UsagePage: LongWord;
    LogicalMinimum: LongInt;
    LogicalMaximum: LongInt;
    ReportSize: LongWord;
    ReportId: Byte;
    ReportCount: LongWord;
  end;

  TLocals = record
    Usages: array[0..MaximumControlListedUsages - 1] of LongWord;
    UsageCount: Integer;
    { More usages were listed than kept. }
    TooManyUsages: Boolean;
    UsageMinimum: LongWord;
    UsageMaximum: LongWord;
    HasUsageRange: Boolean;
  end;

  { Where each report's next field goes. }
  TReportOffsets = record
    Ids: array[0..MaximumReports - 1] of Byte;
    Bits: array[0..MaximumReports - 1] of LongWord;
    Count: Integer;
  end;

  TControlKey = record
    Usage: LongWord;
    Code: LongWord;
    Name: PChar;
  end;

const
  ControlKeys: array[0..26] of TControlKey = (
    (Usage: $0C00E2; Code: Extended or $20; Name: 'Mute'),
    (Usage: $0C00EA; Code: Extended or $2E; Name: 'Volume Down'),
    (Usage: $0C00E9; Code: Extended or $30; Name: 'Volume Up'),
    (Usage: $0C00CD; Code: Extended or $22; Name: 'Play/Pause'),
    (Usage: $0C00B0; Code: Extended or $22; Name: 'Play'),
    (Usage: $0C00B1; Code: Extended or $22; Name: 'Pause'),
    (Usage: $0C00B7; Code: Extended or $24; Name: 'Stop'),
    (Usage: $0C00B6; Code: Extended or $10; Name: 'Previous Track'),
    (Usage: $0C00B5; Code: Extended or $19; Name: 'Next Track'),
    (Usage: $0C0192; Code: Extended or $21; Name: 'Calculator'),
    (Usage: $0C018A; Code: Extended or $6C; Name: 'Mail'),
    (Usage: $0C0183; Code: Extended or $6D; Name: 'Media Select'),
    (Usage: $0C0194; Code: Extended or $6B; Name: 'My Computer'),
    (Usage: $0C0221; Code: Extended or $65; Name: 'Search'),
    (Usage: $0C0223; Code: Extended or $32; Name: 'Browser Home'),
    (Usage: $0C0224; Code: Extended or $6A; Name: 'Browser Back'),
    (Usage: $0C0225; Code: Extended or $69; Name: 'Browser Forward'),
    (Usage: $0C0226; Code: Extended or $68; Name: 'Browser Stop'),
    (Usage: $0C0227; Code: Extended or $67; Name: 'Browser Refresh'),
    (Usage: $0C022A; Code: Extended or $66; Name: 'Favorites'),
    (Usage: $0C006F; Code: NoScanCode + 2; Name: 'Brightness Up'),
    (Usage: $0C0070; Code: NoScanCode + 1; Name: 'Brightness Down'),
    (Usage: $0C0032; Code: Extended or $5F; Name: 'Sleep'),
    (Usage: $010081; Code: Extended or $5E; Name: 'System Power Down'),
    (Usage: $010082; Code: Extended or $5F; Name: 'System Sleep'),
    (Usage: $010083; Code: Extended or $63; Name: 'System Wake Up'),
    (Usage: $0100C6; Code: NoScanCode + 3; Name: 'Wireless Radio Button'));

function ControlKeyIndex(Usage: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(ControlKeys) do
    if ControlKeys[Index].Usage = Usage then
      Exit(Index);
  Result := -1;
end;

function ControlKeyCode(Usage: LongWord): LongWord;
var
  Index: Integer;
begin
  Index := ControlKeyIndex(Usage);
  if Index < 0 then
    Result := 0
  else
    Result := ControlKeys[Index].Code;
end;

function ControlUsageName(Usage: LongWord): PChar;
var
  Index: Integer;
begin
  Index := ControlKeyIndex(Usage);
  if Index < 0 then
    Result := ''
  else
    Result := ControlKeys[Index].Name;
end;

{ --- Parsing ------------------------------------------------------------------- }

procedure ItemData(Data: PByte; Size: Integer; out Unsigned: LongWord; out Signed: LongInt);
begin
  Unsigned := 0;
  Signed := 0;
  case Size of
    1:
      begin
        Unsigned := Data[0];
        Signed := ShortInt(Data[0]);
      end;
    2:
      begin
        Unsigned := Data[0] or (LongWord(Data[1]) shl 8);
        Signed := SmallInt(Unsigned);
      end;
    4:
      begin
        Unsigned := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
        Signed := LongInt(Unsigned);
      end;
  end;
end;

function FullUsage(Unsigned: LongWord; Size: Integer; const Globals: TGlobals): LongWord;
begin
  Result := Unsigned;
  if Size <= 2 then
    Result := Result or (Globals.UsagePage shl 16);
end;

{ The bit offset of the next field of report Id, the report added if
  new; nil if there are too many reports. }
function OffsetOf(var Offsets: TReportOffsets; Id: Byte): PLongWord;
var
  Index: Integer;
begin
  for Index := 0 to Offsets.Count - 1 do
    if Offsets.Ids[Index] = Id then
      Exit(@Offsets.Bits[Index]);
  if Offsets.Count = MaximumReports then
    Exit(nil);
  Offsets.Ids[Offsets.Count] := Id;
  Offsets.Bits[Offsets.Count] := 0;
  Result := @Offsets.Bits[Offsets.Count];
  Inc(Offsets.Count);
end;

{ True if some usage of the range or list has a key code. }
function ArrayHasKeys(const Locals: TLocals): Boolean;
var
  Index: Integer;
  Usage: LongWord;
begin
  if Locals.HasUsageRange then
  begin
    for Index := 0 to High(ControlKeys) do
    begin
      Usage := ControlKeys[Index].Usage;
      if (Usage >= Locals.UsageMinimum) and (Usage <= Locals.UsageMaximum) then
        Exit(True);
    end;
    Exit(False);
  end;
  for Index := 0 to Locals.UsageCount - 1 do
    if ControlKeyCode(Locals.Usages[Index]) <> 0 then
      Exit(True);
  Result := False;
end;

function AddField(var Layout: THidControlLayout): Pointer;
begin
  if Layout.FieldCount = MaximumControlFields then
    Exit(nil);
  Result := @Layout.Fields[Layout.FieldCount];
  ZeroMemory(Result, SizeOf(THidControlField));
  Inc(Layout.FieldCount);
end;

procedure NoteArray(var Layout: THidControlLayout; const Globals: TGlobals; const Locals: TLocals;
  BitOffset: LongWord);
var
  Field: ^THidControlField;
  Index: Integer;
begin
  if Locals.TooManyUsages or (Globals.ReportSize > 32) or not ArrayHasKeys(Locals) then
    Exit;
  Field := AddField(Layout);
  if Field = nil then
    Exit;
  Field^.ReportId := Globals.ReportId;
  Field^.IsArray := True;
  Field^.BitSize := Byte(Globals.ReportSize);
  Field^.BitOffset := BitOffset;
  Field^.Count := Globals.ReportCount;
  if Field^.Count > MaximumControlsHeld then
    Field^.Count := MaximumControlsHeld;
  Field^.LogicalMinimum := Globals.LogicalMinimum;
  Field^.LogicalMaximum := Globals.LogicalMaximum;
  if Locals.HasUsageRange then
  begin
    Field^.UsageMinimum := Locals.UsageMinimum;
    Field^.UsageMaximum := Locals.UsageMaximum;
  end
  else
  begin
    Field^.ListedCount := Locals.UsageCount;
    for Index := 0 to Locals.UsageCount - 1 do
      Field^.ListedUsages[Index] := Locals.Usages[Index];
  end;
end;

{ The usage of a variable field Index (the usages listed, then the
  range, the last listed repeating). }
function VariableUsage(const Locals: TLocals; Index: LongWord): LongWord;
begin
  if Index < LongWord(Locals.UsageCount) then
    Result := Locals.Usages[Index]
  else if Locals.HasUsageRange and (QWord(Locals.UsageMinimum) + Index <= Locals.UsageMaximum) then
    Result := Locals.UsageMinimum + Index
  else if Locals.UsageCount > 0 then
    Result := Locals.Usages[Locals.UsageCount - 1]
  else
    Result := 0;
end;

procedure NoteVariables(var Layout: THidControlLayout; const Globals: TGlobals; const Locals: TLocals;
  BitOffset: LongWord);
var
  Index: LongWord;
  Usage: LongWord;
  Field: ^THidControlField;
begin
  if (Globals.ReportSize > 32) or (Globals.ReportCount > MaximumReportBits) then
    Exit;
  for Index := 0 to Globals.ReportCount - 1 do
  begin
    Usage := VariableUsage(Locals, Index);
    if ControlKeyCode(Usage) = 0 then
      Continue;
    Field := AddField(Layout);
    if Field = nil then
      Exit;
    Field^.ReportId := Globals.ReportId;
    Field^.BitSize := Byte(Globals.ReportSize);
    Field^.BitOffset := BitOffset + Index * Globals.ReportSize;
    Field^.Count := 1;
    Field^.LogicalMinimum := Globals.LogicalMinimum;
    Field^.LogicalMaximum := Globals.LogicalMaximum;
    Field^.UsageMinimum := Usage;
    Field^.UsageMaximum := Usage;
  end;
end;

procedure AddInput(var Layout: THidControlLayout; var Offsets: TReportOffsets; const Globals: TGlobals;
  const Locals: TLocals; Flags: LongWord; var TooLong: Boolean);
var
  Offset: PLongWord;
  ItemEnd: QWord;
begin
  Offset := OffsetOf(Offsets, Globals.ReportId);
  if (Offset = nil) or (Globals.ReportCount = 0) or (Globals.ReportSize = 0) then
    Exit;
  ItemEnd := QWord(Offset^) + QWord(Globals.ReportCount) * Globals.ReportSize;
  if ItemEnd > MaximumReportBits then
  begin
    { A broken or hostile descriptor: nothing of it is used. }
    TooLong := True;
    Exit;
  end;
  if (Flags and InputConstant) = 0 then
  begin
    if (Flags and InputVariable) = 0 then
      NoteArray(Layout, Globals, Locals, Offset^)
    else
      NoteVariables(Layout, Globals, Locals, Offset^);
  end;
  Offset^ := LongWord(ItemEnd);
end;

procedure HandleGlobal(Tag: Integer; Unsigned: LongWord; Signed: LongInt; var Globals: TGlobals;
  var Stack: array of TGlobals; var Depth: Integer; var UsesIds: Boolean);
begin
  case Tag of
    GlobalUsagePage: Globals.UsagePage := Unsigned;
    GlobalLogicalMinimum: Globals.LogicalMinimum := Signed;
    GlobalLogicalMaximum:
      if (Signed < 0) and (Globals.LogicalMinimum >= 0) then
        Globals.LogicalMaximum := LongInt(Unsigned)
      else
        Globals.LogicalMaximum := Signed;
    GlobalReportSize: Globals.ReportSize := Unsigned;
    GlobalReportId:
      begin
        Globals.ReportId := Byte(Unsigned);
        UsesIds := True;
      end;
    GlobalReportCount: Globals.ReportCount := Unsigned;
    GlobalPush:
      if Depth <= High(Stack) then
      begin
        Stack[Depth] := Globals;
        Inc(Depth);
      end;
    GlobalPop:
      if Depth > 0 then
      begin
        Dec(Depth);
        Globals := Stack[Depth];
      end;
  end;
end;

procedure HandleLocal(Tag: Integer; Unsigned: LongWord; Size: Integer; const Globals: TGlobals; var Locals: TLocals);
begin
  case Tag of
    LocalUsage:
      if Locals.UsageCount < MaximumControlListedUsages then
      begin
        Locals.Usages[Locals.UsageCount] := FullUsage(Unsigned, Size, Globals);
        Inc(Locals.UsageCount);
      end
      else
        Locals.TooManyUsages := True;
    LocalUsageMinimum:
      begin
        Locals.UsageMinimum := FullUsage(Unsigned, Size, Globals);
        Locals.HasUsageRange := True;
      end;
    LocalUsageMaximum:
      Locals.UsageMaximum := FullUsage(Unsigned, Size, Globals);
  end;
end;

function ParseHidControls(Data: PByte; Length: LongWord; out Layout: THidControlLayout): Boolean;
var
  Globals: TGlobals;
  Stack: array[0..MaximumStackDepth - 1] of TGlobals;
  Depth: Integer;
  Locals: TLocals;
  Offsets: TReportOffsets;
  Position: LongWord;
  Prefix: Byte;
  Size: Integer;
  Tag: Integer;
  Unsigned: LongWord;
  Signed: LongInt;
  UsesIds: Boolean;
  TooLong: Boolean;
begin
  ZeroMemory(@Layout, SizeOf(Layout));
  ZeroMemory(@Globals, SizeOf(Globals));
  ZeroMemory(@Locals, SizeOf(Locals));
  Offsets.Count := 0;
  Depth := 0;
  UsesIds := False;
  TooLong := False;
  Position := 0;
  while (Data <> nil) and (Position < Length) do
  begin
    Prefix := Data[Position];
    if Prefix = LongItemPrefix then
    begin
      if (Position + 1 >= Length) or (QWord(Position) + 3 + Data[Position + 1] >= Length) then
        Break;
      Position := Position + 3 + Data[Position + 1];
      Continue;
    end;
    Size := Prefix and 3;
    if Size = 3 then
      Size := 4;
    if QWord(Position) + 1 + LongWord(Size) > Length then
      Break;
    Tag := Prefix shr 4;
    ItemData(Data + Position + 1, Size, Unsigned, Signed);
    case (Prefix shr 2) and 3 of
      ItemTypeGlobal: HandleGlobal(Tag, Unsigned, Signed, Globals, Stack, Depth, UsesIds);
      ItemTypeLocal: HandleLocal(Tag, Unsigned, Size, Globals, Locals);
      ItemTypeMain:
        begin
          if Tag = MainInput then
            AddInput(Layout, Offsets, Globals, Locals, Unsigned, TooLong);
          ZeroMemory(@Locals, SizeOf(Locals));
        end;
    end;
    Position := Position + 1 + LongWord(Size);
  end;
  if TooLong then
    Layout.FieldCount := 0;
  Layout.UsesReportIds := UsesIds;
  Result := Layout.FieldCount > 0;
end;

{ --- Reading reports ----------------------------------------------------------------- }

{ Bits [Start, Start + Size) of Report, unsigned; False if the report
  is too short. }
function ReadBits(Report: PByte; ReportLength: LongWord; Start: QWord; Size: Byte; out Value: LongWord): Boolean;
var
  Index: LongWord;
  Bit: QWord;
begin
  Value := 0;
  if (Size = 0) or (Size > 32) or ((Start + Size + 7) div 8 > ReportLength) then
    Exit(False);
  for Index := 0 to Size - 1 do
  begin
    Bit := Start + Index;
    if (Report[Bit div 8] and (1 shl (Bit mod 8))) <> 0 then
      Value := Value or (LongWord(1) shl Index);
  end;
  Result := True;
end;

{ The value as the field's logical range reads it (sign extended when
  the minimum is negative). }
function SignedValue(const Field: THidControlField; Value: LongWord): Int64;
begin
  if (Field.LogicalMinimum < 0) and (Field.BitSize < 32) and ((Value and (LongWord(1) shl (Field.BitSize - 1))) <> 0) then
    Result := Int64(Value) - (Int64(1) shl Field.BitSize)
  else if Field.LogicalMinimum < 0 then
    Result := LongInt(Value)
  else
    Result := Value;
end;

procedure AddHeld(var Held: THidHeldControls; Usage: LongWord);
begin
  if (ControlKeyCode(Usage) = 0) or HeldControlsHold(Held, Usage) or (Held.Count = MaximumControlsHeld) then
    Exit;
  Held.Usages[Held.Count] := Usage;
  Inc(Held.Count);
end;

procedure ReadArrayEntry(const Field: THidControlField; Value: Int64; var Held: THidHeldControls);
var
  Index: Int64;
begin
  if (Value < Field.LogicalMinimum) or (Value > Field.LogicalMaximum) then
    Exit;
  Index := Value - Field.LogicalMinimum;
  if Field.ListedCount > 0 then
  begin
    if Index < Field.ListedCount then
      AddHeld(Held, Field.ListedUsages[Index]);
  end
  else if QWord(Field.UsageMinimum) + QWord(Index) <= Field.UsageMaximum then
    AddHeld(Held, Field.UsageMinimum + LongWord(Index));
end;

function ControlReportId(const Layout: THidControlLayout; Report: PByte; ReportLength: LongWord): Byte;
begin
  Result := 0;
  if Layout.UsesReportIds and (ReportLength > 0) then
    Result := Report[0];
end;

function ReadHeldControls(const Layout: THidControlLayout; Report: PByte; ReportLength: LongWord;
  out Held: THidHeldControls): Boolean;
var
  Id: Byte;
  FieldIndex: Integer;
  Entry: LongWord;
  Start: QWord;
  Value: LongWord;
  Field: ^THidControlField;
begin
  ZeroMemory(@Held, SizeOf(Held));
  Result := False;
  if (Report = nil) or (ReportLength = 0) then
    Exit;
  Id := ControlReportId(Layout, Report, ReportLength);
  for FieldIndex := 0 to Layout.FieldCount - 1 do
  begin
    Field := @Layout.Fields[FieldIndex];
    if Field^.ReportId <> Id then
      Continue;
    Result := True;
    for Entry := 0 to Field^.Count - 1 do
    begin
      Start := QWord(Field^.BitOffset) + QWord(Entry) * Field^.BitSize;
      if Layout.UsesReportIds then
        Start := Start + 8;
      if not ReadBits(Report, ReportLength, Start, Field^.BitSize, Value) then
        Break;
      if Field^.IsArray then
        ReadArrayEntry(Field^, SignedValue(Field^, Value), Held)
      else if SignedValue(Field^, Value) > 0 then
        AddHeld(Held, Field^.UsageMinimum);
    end;
  end;
end;

function HeldControlsHold(const Held: THidHeldControls; Usage: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Held.Count - 1 do
    if Held.Usages[Index] = Usage then
      Exit(True);
  Result := False;
end;

end.
