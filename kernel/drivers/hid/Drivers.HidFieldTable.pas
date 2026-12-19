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
  Every field a HID report descriptor lays out, with where it sits: its
  report (input, output or feature, by id), its bit offset and size, its
  usage, logical and physical ranges and unit, and the collection it is
  in (and that collection's parents).

  Drivers.HidReports picks a mouse's and a keyboard's fields out as it
  parses; a digitizer needs more of the descriptor than that: the
  collections (one logical collection per finger a report carries), the
  physical ranges and units (how big the touchpad is), and the feature
  reports (the touchpad's mode is set through one). This table keeps it
  all, transport-neutral (USB and HID over I2C alike), for
  Drivers.HidDigitizer to interpret.

  Items as in the HID specification (6.2.2): global items (usage page,
  logical and physical minimum and maximum, unit exponent, unit, report
  size, id and count, push and pop) stay until changed; local items
  (usages, usage ranges) go with the next main item; main items are
  Input, Output, Feature, Collection and End Collection. Each Report
  Count field of a variable item takes the next usage (the last one
  repeating); an array item's fields are recorded with the first usage
  of its range and the Array flag.

  Plain Pascal with no kernel dependencies (host tested by
  tools/TouchpadTest). The table is large (MaximumHidFields fields):
  the kernel keeps it in its heap, not on a stack.
}
unit Drivers.HidFieldTable;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumHidFields = 192;
  MaximumHidCollections = 48;
  MaximumHidReportsKept = 24;
  { A report longer than this is a broken descriptor: its fields are
    dropped. }
  MaximumReportBits = 4096 * 8;
  NoCollection = -1;

  HidCollectionPhysical = 0;
  HidCollectionApplication = 1;
  HidCollectionLogical = 2;

  { THidFieldInfo.Flags, as the main item has them. }
  HidFieldConstant = $01;
  HidFieldVariable = $02;
  HidFieldRelative = $04;
  HidFieldNullState = $40;

  { Usage pages. }
  HidPageGenericDesktop = $01;
  HidPageButton = $09;
  HidPageDigitizer = $0D;

type
  THidReportKind = (HidInputReport, HidOutputReport, HidFeatureReport);

  THidFieldInfo = record
    Kind: THidReportKind;
    ReportId: Byte;
    BitOffset: LongWord;
    BitSize: Byte;
    { Page in the high 16 bits. }
    Usage: LongWord;
    Flags: Word;
    LogicalMinimum: LongInt;
    LogicalMaximum: LongInt;
    PhysicalMinimum: LongInt;
    PhysicalMaximum: LongInt;
    UnitExponent: ShortInt;
    UnitCode: LongWord;
    { The innermost collection it is in (NoCollection: none). }
    Collection: SmallInt;
  end;
  PHidFieldInfo = ^THidFieldInfo;

  THidCollectionInfo = record
    Usage: LongWord;
    Kind: Byte;
    Parent: SmallInt;
  end;

  THidReportInfo = record
    Kind: THidReportKind;
    Id: Byte;
    Bits: LongWord;
    TooLong: Boolean;
  end;

  THidFieldTable = record
    UsesReportIds: Boolean;
    FieldCount: Integer;
    Fields: array[0..MaximumHidFields - 1] of THidFieldInfo;
    CollectionCount: Integer;
    Collections: array[0..MaximumHidCollections - 1] of THidCollectionInfo;
    ReportCount: Integer;
    Reports: array[0..MaximumHidReportsKept - 1] of THidReportInfo;
    { Fields beyond the table's room were dropped. }
    Truncated: Boolean;
  end;
  PHidFieldTable = ^THidFieldTable;

{ Parses Data into Table; False if it describes no field at all. }
function BuildHidFieldTable(Data: PByte; Length: LongWord; out Table: THidFieldTable): Boolean;
{ The bytes of report Id of Kind, without its id byte (0: none). }
function HidReportBytes(constref Table: THidFieldTable; Kind: THidReportKind; Id: Byte): LongWord;
{ Whether Collection is Ancestor or inside it. }
function CollectionIsWithin(constref Table: THidFieldTable; Collection, Ancestor: Integer): Boolean;
{ The nearest collection from Collection outwards (itself included)
  whose usage is Usage, or NoCollection. }
function EnclosingCollection(constref Table: THidFieldTable; Collection: Integer; Usage: LongWord): Integer;
{ A field's value in a report (Report: its data after the id byte),
  sign extended when its logical minimum is negative; 0 if the report
  is too short. }
function ReadFieldValue(constref Field: THidFieldInfo; Report: PByte; ReportLength: LongWord): LongInt;
{ Writes Value into a report being built (Report: its data after the id
  byte, Length bytes); nothing if it does not fit. }
procedure WriteFieldValue(constref Field: THidFieldInfo; Report: PByte; ReportLength: LongWord; Value: LongInt);

implementation

const
  ItemTypeMain = 0;
  ItemTypeGlobal = 1;
  ItemTypeLocal = 2;
  LongItemPrefix = $FE;

  MainInput = $8;
  MainOutput = $9;
  MainCollection = $A;
  MainFeature = $B;
  MainEndCollection = $C;

  GlobalUsagePage = $0;
  GlobalLogicalMinimum = $1;
  GlobalLogicalMaximum = $2;
  GlobalPhysicalMinimum = $3;
  GlobalPhysicalMaximum = $4;
  GlobalUnitExponent = $5;
  GlobalUnit = $6;
  GlobalReportSize = $7;
  GlobalReportId = $8;
  GlobalReportCount = $9;
  GlobalPush = $A;
  GlobalPop = $B;

  LocalUsage = $0;
  LocalUsageMinimum = $1;
  LocalUsageMaximum = $2;

  MaximumUsages = 32;
  MaximumStackDepth = 4;
  MaximumCollectionDepth = 16;

type
  TGlobals = record
    UsagePage: LongWord;
    LogicalMinimum: LongInt;
    LogicalMaximum: LongInt;
    PhysicalMinimum: LongInt;
    PhysicalMaximum: LongInt;
    UnitExponent: ShortInt;
    UnitCode: LongWord;
    ReportSize: LongWord;
    ReportId: Byte;
    ReportCount: LongWord;
  end;

  TLocals = record
    Usages: array[0..MaximumUsages - 1] of LongWord;
    UsageCount: Integer;
    UsageMinimum: LongWord;
    UsageMaximum: LongWord;
    HasUsageRange: Boolean;
  end;

  TParser = record
    Globals: TGlobals;
    Stack: array[0..MaximumStackDepth - 1] of TGlobals;
    StackDepth: Integer;
    Locals: TLocals;
    Open: array[0..MaximumCollectionDepth - 1] of SmallInt;
    OpenDepth: Integer;
  end;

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

function FullUsage(Unsigned: LongWord; Size: Integer; constref Globals: TGlobals): LongWord;
begin
  Result := Unsigned;
  if Size <= 2 then
    Result := Result or (Globals.UsagePage shl 16);
end;

function UsageAt(constref Locals: TLocals; Index: LongWord): LongWord;
begin
  if Index < LongWord(Locals.UsageCount) then
    Result := Locals.Usages[Index]
  else if Locals.HasUsageRange and (QWord(Locals.UsageMinimum) + Index <= Locals.UsageMaximum) then
    Result := Locals.UsageMinimum + Index
  else if Locals.UsageCount > 0 then
    Result := Locals.Usages[Locals.UsageCount - 1]
  else if Locals.HasUsageRange then
    Result := Locals.UsageMaximum
  else
    Result := 0;
end;

function ReportIndex(var Table: THidFieldTable; Kind: THidReportKind; Id: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Table.ReportCount - 1 do
    if (Table.Reports[Index].Kind = Kind) and (Table.Reports[Index].Id = Id) then
      Exit(Index);
  if Table.ReportCount = MaximumHidReportsKept then
    Exit(-1);
  Result := Table.ReportCount;
  Table.Reports[Result].Kind := Kind;
  Table.Reports[Result].Id := Id;
  Table.Reports[Result].Bits := 0;
  Table.Reports[Result].TooLong := False;
  Inc(Table.ReportCount);
end;

function CurrentCollection(constref Parser: TParser): SmallInt;
begin
  if Parser.OpenDepth = 0 then
    Result := NoCollection
  else
    Result := Parser.Open[Parser.OpenDepth - 1];
end;

procedure AddField(var Table: THidFieldTable; constref Parser: TParser; Kind: THidReportKind; Offset: LongWord;
  Usage: LongWord; Flags: Word);
var
  Field: PHidFieldInfo;
begin
  if Table.FieldCount = MaximumHidFields then
  begin
    Table.Truncated := True;
    Exit;
  end;
  Field := @Table.Fields[Table.FieldCount];
  Field^.Kind := Kind;
  Field^.ReportId := Parser.Globals.ReportId;
  Field^.BitOffset := Offset;
  Field^.BitSize := Byte(Parser.Globals.ReportSize);
  Field^.Usage := Usage;
  Field^.Flags := Flags;
  Field^.LogicalMinimum := Parser.Globals.LogicalMinimum;
  Field^.LogicalMaximum := Parser.Globals.LogicalMaximum;
  Field^.PhysicalMinimum := Parser.Globals.PhysicalMinimum;
  Field^.PhysicalMaximum := Parser.Globals.PhysicalMaximum;
  Field^.UnitExponent := Parser.Globals.UnitExponent;
  Field^.UnitCode := Parser.Globals.UnitCode;
  Field^.Collection := CurrentCollection(Parser);
  Inc(Table.FieldCount);
end;

{ An Input, Output or Feature item: its fields in their report. Offsets
  are worked out in 64 bits so a hostile count and size cannot wrap. }
procedure AddMainItem(var Table: THidFieldTable; var Parser: TParser; Kind: THidReportKind; Flags: LongWord);
var
  Report: Integer;
  Start: LongWord;
  ItemEnd: QWord;
  Index: LongWord;
  Distinct: LongWord;
  Named: QWord;
begin
  Report := ReportIndex(Table, Kind, Parser.Globals.ReportId);
  if (Report < 0) or Table.Reports[Report].TooLong then
    Exit;
  Start := Table.Reports[Report].Bits;
  ItemEnd := QWord(Start) + QWord(Parser.Globals.ReportCount) * Parser.Globals.ReportSize;
  if ItemEnd > MaximumReportBits then
  begin
    Table.Reports[Report].TooLong := True;
    Exit;
  end;
  Table.Reports[Report].Bits := LongWord(ItemEnd);
  if ((Flags and HidFieldConstant) <> 0) or (Parser.Globals.ReportSize = 0) or (Parser.Globals.ReportSize > 32) then
    Exit;
  if (Flags and HidFieldVariable) = 0 then
  begin
    { An array: one entry recorded, with the range's first usage. }
    AddField(Table, Parser, Kind, Start, UsageAt(Parser.Locals, 0), Word(Flags));
    Exit;
  end;
  { Elements past the usages given repeat the last one (a buffer, like
    the 256-byte blob precision touchpads carry): only the first of them
    is recorded. }
  Distinct := Parser.Globals.ReportCount;
  if Parser.Locals.HasUsageRange then
    Named := QWord(Parser.Locals.UsageMaximum) - Parser.Locals.UsageMinimum + 1 + LongWord(Parser.Locals.UsageCount)
  else
    Named := LongWord(Parser.Locals.UsageCount) + 1;
  if Distinct > Named then
    Distinct := LongWord(Named);
  Index := 0;
  while Index < Distinct do
  begin
    AddField(Table, Parser, Kind, Start + Index * Parser.Globals.ReportSize, UsageAt(Parser.Locals, Index),
      Word(Flags));
    Inc(Index);
  end;
end;

procedure OpenCollection(var Table: THidFieldTable; var Parser: TParser; Kind: Byte);
var
  Index: SmallInt;
begin
  Index := NoCollection;
  if Table.CollectionCount < MaximumHidCollections then
  begin
    Index := Table.CollectionCount;
    Table.Collections[Index].Usage := UsageAt(Parser.Locals, 0);
    Table.Collections[Index].Kind := Kind;
    Table.Collections[Index].Parent := CurrentCollection(Parser);
    Inc(Table.CollectionCount);
  end;
  if Parser.OpenDepth < MaximumCollectionDepth then
  begin
    { A collection the table had no room for is its parent's. }
    if Index = NoCollection then
      Index := CurrentCollection(Parser);
    Parser.Open[Parser.OpenDepth] := Index;
    Inc(Parser.OpenDepth);
  end;
end;

procedure HandleGlobal(var Parser: TParser; var Table: THidFieldTable; Tag: Integer; Unsigned: LongWord;
  Signed: LongInt);
begin
  with Parser do
    case Tag of
      GlobalUsagePage: Globals.UsagePage := Unsigned and $FFFF;
      GlobalLogicalMinimum: Globals.LogicalMinimum := Signed;
      GlobalLogicalMaximum:
        if (Signed < 0) and (Globals.LogicalMinimum >= 0) then
          Globals.LogicalMaximum := LongInt(Unsigned)
        else
          Globals.LogicalMaximum := Signed;
      GlobalPhysicalMinimum: Globals.PhysicalMinimum := Signed;
      GlobalPhysicalMaximum:
        if (Signed < 0) and (Globals.PhysicalMinimum >= 0) then
          Globals.PhysicalMaximum := LongInt(Unsigned)
        else
          Globals.PhysicalMaximum := Signed;
      { A nibble, two's complement (0Eh: -2). }
      GlobalUnitExponent:
        if (Unsigned and $F) >= 8 then
          Globals.UnitExponent := ShortInt(LongInt(Unsigned and $F) - 16)
        else
          Globals.UnitExponent := ShortInt(Unsigned and $F);
      GlobalUnit: Globals.UnitCode := Unsigned;
      GlobalReportSize: Globals.ReportSize := Unsigned;
      GlobalReportId:
        begin
          Globals.ReportId := Byte(Unsigned);
          Table.UsesReportIds := True;
        end;
      GlobalReportCount: Globals.ReportCount := Unsigned;
      GlobalPush:
        if StackDepth < MaximumStackDepth then
        begin
          Stack[StackDepth] := Globals;
          Inc(StackDepth);
        end;
      GlobalPop:
        if StackDepth > 0 then
        begin
          Dec(StackDepth);
          Globals := Stack[StackDepth];
        end;
    end;
end;

procedure HandleLocal(var Parser: TParser; Tag: Integer; Unsigned: LongWord; Size: Integer);
begin
  with Parser do
    case Tag of
      LocalUsage:
        if Locals.UsageCount < MaximumUsages then
        begin
          Locals.Usages[Locals.UsageCount] := FullUsage(Unsigned, Size, Globals);
          Inc(Locals.UsageCount);
        end;
      LocalUsageMinimum:
        begin
          Locals.UsageMinimum := FullUsage(Unsigned, Size, Globals);
          Locals.HasUsageRange := True;
        end;
      LocalUsageMaximum:
        Locals.UsageMaximum := FullUsage(Unsigned, Size, Globals);
    end;
end;

procedure HandleMain(var Parser: TParser; var Table: THidFieldTable; Tag: Integer; Unsigned: LongWord);
begin
  case Tag of
    MainInput: AddMainItem(Table, Parser, HidInputReport, Unsigned);
    MainOutput: AddMainItem(Table, Parser, HidOutputReport, Unsigned);
    MainFeature: AddMainItem(Table, Parser, HidFeatureReport, Unsigned);
    MainCollection: OpenCollection(Table, Parser, Byte(Unsigned));
    MainEndCollection:
      if Parser.OpenDepth > 0 then
        Dec(Parser.OpenDepth);
  end;
  ZeroBytes(@Parser.Locals, SizeOf(Parser.Locals));
end;

function BuildHidFieldTable(Data: PByte; Length: LongWord; out Table: THidFieldTable): Boolean;
var
  Parser: TParser;
  Position: LongWord;
  Prefix: Byte;
  Size: Integer;
  Unsigned: LongWord;
  Signed: LongInt;
begin
  ZeroBytes(@Table, SizeOf(Table));
  ZeroBytes(@Parser, SizeOf(Parser));
  Position := 0;
  while Position < Length do
  begin
    Prefix := Data[Position];
    if Prefix = LongItemPrefix then
    begin
      if (Position + 1 >= Length) or (QWord(Position) + 3 + Data[Position + 1] > Length) then
        Break;
      Position := Position + 3 + Data[Position + 1];
      Continue;
    end;
    Size := Prefix and 3;
    if Size = 3 then
      Size := 4;
    if QWord(Position) + 1 + LongWord(Size) > Length then
      Break;
    ItemData(Data + Position + 1, Size, Unsigned, Signed);
    case (Prefix shr 2) and 3 of
      ItemTypeMain: HandleMain(Parser, Table, Prefix shr 4, Unsigned);
      ItemTypeGlobal: HandleGlobal(Parser, Table, Prefix shr 4, Unsigned, Signed);
      ItemTypeLocal: HandleLocal(Parser, Prefix shr 4, Unsigned, Size);
    end;
    Position := Position + 1 + LongWord(Size);
  end;
  Result := Table.FieldCount > 0;
end;

function HidReportBytes(constref Table: THidFieldTable; Kind: THidReportKind; Id: Byte): LongWord;
var
  Index: Integer;
begin
  for Index := 0 to Table.ReportCount - 1 do
    if (Table.Reports[Index].Kind = Kind) and (Table.Reports[Index].Id = Id) then
    begin
      if Table.Reports[Index].TooLong then
        Exit(0);
      Exit((Table.Reports[Index].Bits + 7) div 8);
    end;
  Result := 0;
end;

function CollectionIsWithin(constref Table: THidFieldTable; Collection, Ancestor: Integer): Boolean;
var
  Steps: Integer;
begin
  Steps := 0;
  while (Collection <> NoCollection) and (Collection >= 0) and (Collection < Table.CollectionCount) and
    (Steps < MaximumHidCollections) do
  begin
    if Collection = Ancestor then
      Exit(True);
    Collection := Table.Collections[Collection].Parent;
    Inc(Steps);
  end;
  Result := False;
end;

function EnclosingCollection(constref Table: THidFieldTable; Collection: Integer; Usage: LongWord): Integer;
var
  Steps: Integer;
begin
  Steps := 0;
  while (Collection <> NoCollection) and (Collection >= 0) and (Collection < Table.CollectionCount) and
    (Steps < MaximumHidCollections) do
  begin
    if Table.Collections[Collection].Usage = Usage then
      Exit(Collection);
    Collection := Table.Collections[Collection].Parent;
    Inc(Steps);
  end;
  Result := NoCollection;
end;

function ReadFieldValue(constref Field: THidFieldInfo; Report: PByte; ReportLength: LongWord): LongInt;
var
  Bit: LongWord;
  Value: QWord;
  Index: LongWord;
begin
  Result := 0;
  if (Field.BitSize = 0) or (Field.BitSize > 32) or
     (QWord(Field.BitOffset) + Field.BitSize > QWord(ReportLength) * 8) then
    Exit;
  Value := 0;
  for Index := 0 to Field.BitSize - 1 do
  begin
    Bit := Field.BitOffset + Index;
    if (Report[Bit shr 3] and (1 shl (Bit and 7))) <> 0 then
      Value := Value or (QWord(1) shl Index);
  end;
  if (Field.LogicalMinimum < 0) and (Field.BitSize < 32) and ((Value and (QWord(1) shl (Field.BitSize - 1))) <> 0) then
    Value := Value or not ((QWord(1) shl Field.BitSize) - 1);
  Result := LongInt(Value);
end;

procedure WriteFieldValue(constref Field: THidFieldInfo; Report: PByte; ReportLength: LongWord; Value: LongInt);
var
  Bit: LongWord;
  Index: LongWord;
begin
  if (Field.BitSize = 0) or (Field.BitSize > 32) or
     (QWord(Field.BitOffset) + Field.BitSize > QWord(ReportLength) * 8) then
    Exit;
  for Index := 0 to Field.BitSize - 1 do
  begin
    Bit := Field.BitOffset + Index;
    if (LongWord(Value) and (LongWord(1) shl Index)) <> 0 then
      Report[Bit shr 3] := Report[Bit shr 3] or (1 shl (Bit and 7))
    else
      Report[Bit shr 3] := Report[Bit shr 3] and not (1 shl (Bit and 7));
  end;
end;

end.
