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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The Unicode properties a regular expression's \p escape names, and the
  case mappings of its i flag, read from Js.UnicodePropertyData.

  Names are matched exactly as ECMA-262 requires (no loose matching):
  General_Category values, Script and Script_Extensions values (short
  names and aliases), the binary properties and, for the v flag, the
  properties of strings.

  The tables are text: each number a little-endian run of 5-bit digits
  from '0', with 32 added to every digit but the last. A set is pairs
  (the gap after the previous range, the range's length less one).
}
unit Js.UnicodeProperties;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  Js.UnicodeRanges;

type
  TUnicodeStrings = array of UnicodeString;

{ The code points of General_Category Value (gc value, alias or group):
  False when it is no such value. }
function GeneralCategoryRanges(const Value: UnicodeString; out Ranges: TUnicodeRanges): Boolean;
{ Script (Extensions False) or Script_Extensions values. }
function ScriptRanges(const Value: UnicodeString; Extensions: Boolean; out Ranges: TUnicodeRanges): Boolean;
{ A binary property by name or alias. }
function BinaryPropertyRanges(const Name: UnicodeString; out Ranges: TUnicodeRanges): Boolean;
{ A property of strings (v flag): its single code points and its
  longer strings. }
function StringPropertyContents(const Name: UnicodeString; out Ranges: TUnicodeRanges;
  out Strings: TUnicodeStrings): Boolean;

{ scf: simple case folding (the u and v flags' canonicalization). }
function SimpleCaseFold(Code: LongWord): LongWord;
{ The canonicalization without u or v: the uppercase when it is one code
  point, not ASCII for a code point outside ASCII. }
function SingleUppercase(Code: LongWord): LongWord;
{ Adds to Ranges every code point with the canonical case (simple case
  folding when Unicode, SingleUppercase otherwise) of a member. }
function CaseClosure(const Ranges: TUnicodeRanges; Unicode: Boolean): TUnicodeRanges;
{ Whether another code point has Code's canonical case. }
function HasCaseVariants(Code: LongWord; Unicode: Boolean): Boolean;
{ Simple case folding of each member (the v flag's MaybeSimpleCaseFolding). }
function CaseFoldRanges(const Ranges: TUnicodeRanges): TUnicodeRanges;

implementation

uses
  SysUtils,
  Js.UnicodePropertyData;

type
  TTextReader = record
    Text: PChar;
    Position: Integer;
    Limit: Integer;
    function AtEnd: Boolean; inline;
    function ReadNumber: LongWord;
  end;

function TTextReader.AtEnd: Boolean;
begin
  Result := Position >= Limit;
end;

function TTextReader.ReadNumber: LongWord;
var
  Digit: LongWord;
  Shift: Integer;
begin
  Result := 0;
  Shift := 0;
  repeat
    Digit := LongWord(Ord(Text[Position]) - 48);
    Inc(Position);
    Result := Result or ((Digit and 31) shl Shift);
    Inc(Shift, 5);
  until Digit < 32;
end;

function TextReader(Text: PChar; First, Limit: Integer): TTextReader;
begin
  Result.Text := Text;
  Result.Position := First;
  Result.Limit := Limit;
end;

function FindSetIndex(const Name: string): Integer;
var
  Low, High, Middle, Order: Integer;
begin
  Low := 0;
  High := PropertySetCount - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    Order := CompareStr(PropertySetNames[Middle], Name);
    if Order = 0 then
      Exit(Middle);
    if Order < 0 then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Result := -1;
end;

{ The set of a table entry; empty when the table has none. }
function TableSet(const Name: string): TUnicodeRanges;
var
  Index, Count: Integer;
  Reader: TTextReader;
  Next: LongWord;
begin
  Result := nil;
  Index := FindSetIndex(Name);
  if Index < 0 then
    Exit;
  Reader := TextReader(PropertySetData, PropertySetOffsets[Index], PropertySetOffsets[Index + 1]);
  Count := 0;
  Next := 0;
  while not Reader.AtEnd do
  begin
    if Count >= Length(Result) then
      SetLength(Result, Count * 2 + 16);
    Result[Count].First := Next + Reader.ReadNumber;
    Result[Count].Last := Result[Count].First + Reader.ReadNumber;
    Next := Result[Count].Last + 1;
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function IsAsciiName(const Name: UnicodeString): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Name) do
    if (Ord(Name[Index]) > 127) or (Name[Index] = ' ') or (Name[Index] = ':') then
      Exit(False);
  Result := Name <> '';
end;

{ The entry of Table whose names (before a colon, if any) include Name:
  its index, -1 when none. }
function FindNamedEntry(const Table: array of string; const Name: string): Integer;
var
  Index, Colon: Integer;
  Names: string;
begin
  for Index := 0 to High(Table) do
  begin
    Names := Table[Index];
    Colon := Pos(':', Names);
    if Colon > 0 then
      Names := Copy(Names, 1, Colon - 1);
    if Pos(' ' + Name + ' ', ' ' + Names + ' ') > 0 then
      Exit(Index);
  end;
  Result := -1;
end;

{ The first name of a table entry. }
function FirstName(const Entry: string): string;
begin
  Result := Copy(Entry, 1, Pos(' ', Entry + ' ') - 1);
end;

{ The union of the table's sets whose names start with Prefix. }
function UnionOfTableSets(const Prefix: string): TUnicodeRanges;
var
  Builder: TUnicodeRangeBuilder;
  Index: Integer;
begin
  Builder := Default(TUnicodeRangeBuilder);
  for Index := 0 to PropertySetCount - 1 do
    if Copy(PropertySetNames[Index], 1, Length(Prefix)) = Prefix then
      Builder.AddRanges(TableSet(PropertySetNames[Index]));
  Result := Builder.Finish;
end;

function CategoryRanges(const Category: string): TUnicodeRanges;
begin
  if Category = 'Cn' then
    Result := ComplementOfRanges(UnionOfTableSets('gc:'))
  else
    Result := TableSet('gc:' + Category);
end;

function GeneralCategoryRanges(const Value: UnicodeString; out Ranges: TUnicodeRanges): Boolean;
var
  Index, Colon: Integer;
  Members: TStringArray;
  Member: string;
  Builder: TUnicodeRangeBuilder;
begin
  Ranges := nil;
  Result := False;
  if not IsAsciiName(Value) then
    Exit;
  Index := FindNamedEntry(GeneralCategoryValues, string(Value));
  if Index < 0 then
    Exit;
  Colon := Pos(':', GeneralCategoryValues[Index]);
  Members := Copy(GeneralCategoryValues[Index], Colon + 1, MaxInt).Split([' ']);
  Builder := Default(TUnicodeRangeBuilder);
  for Member in Members do
    Builder.AddRanges(CategoryRanges(Member));
  Ranges := Builder.Finish;
  Result := True;
end;

function ScriptRanges(const Value: UnicodeString; Extensions: Boolean; out Ranges: TUnicodeRanges): Boolean;
var
  Index: Integer;
  ShortName: string;
begin
  Ranges := nil;
  Result := False;
  if not IsAsciiName(Value) then
    Exit;
  Index := FindNamedEntry(ScriptValues, string(Value));
  if Index < 0 then
    Exit;
  ShortName := FirstName(ScriptValues[Index]);
  { Unknown: the code points no script has. }
  if ShortName = 'Zzzz' then
    Ranges := ComplementOfRanges(UnionOfTableSets('sc:'))
  else
    Ranges := TableSet('sc:' + ShortName);
  { Script_Extensions: the script's code points that ScriptExtensions.txt
    does not list, and those it lists with the script. }
  if Extensions then
    Ranges := UnionOfRanges(DifferenceOfRanges(Ranges, TableSet('scx-listed')), TableSet('scx:' + ShortName));
  Result := True;
end;

function BinaryPropertyRanges(const Name: UnicodeString; out Ranges: TUnicodeRanges): Boolean;
var
  Index: Integer;
  CanonicalName: string;
begin
  Ranges := nil;
  Result := False;
  if not IsAsciiName(Name) then
    Exit;
  Index := FindNamedEntry(BinaryPropertyNames, string(Name));
  if Index < 0 then
    Exit;
  CanonicalName := FirstName(BinaryPropertyNames[Index]);
  if CanonicalName = 'Any' then
    Ranges := SingleRange(0, HighestCodePoint)
  else if CanonicalName = 'ASCII' then
    Ranges := SingleRange(0, 127)
  else if CanonicalName = 'Assigned' then
    Ranges := UnionOfTableSets('gc:')
  else
    Ranges := TableSet('bin:' + CanonicalName);
  Result := True;
end;

function CodePointText(Code: LongWord): UnicodeString;
begin
  if Code > $FFFF then
    Result := WideChar($D800 + ((Code - $10000) shr 10)) + WideChar($DC00 + ((Code - $10000) and $3FF))
  else
    Result := WideChar(Code);
end;

procedure AddSequences(Index: Integer; var Strings: TUnicodeStrings; var Count: Integer);
var
  Reader: TTextReader;
  Sequence: array of LongWord;
  Shared, Following, Position: Integer;
  Text: UnicodeString;
begin
  Reader := TextReader(StringPropertySequences, StringPropertySequenceOffsets[Index],
    StringPropertySequenceOffsets[Index + 1]);
  Sequence := nil;
  while not Reader.AtEnd do
  begin
    Shared := Reader.ReadNumber;
    Following := Reader.ReadNumber;
    SetLength(Sequence, Shared + Following);
    for Position := Shared to Shared + Following - 1 do
      Sequence[Position] := Reader.ReadNumber;
    Text := '';
    for Position := 0 to High(Sequence) do
      Text := Text + CodePointText(Sequence[Position]);
    if Count >= Length(Strings) then
      SetLength(Strings, Count * 2 + 16);
    Strings[Count] := Text;
    Inc(Count);
  end;
end;

function StringPropertyContents(const Name: UnicodeString; out Ranges: TUnicodeRanges;
  out Strings: TUnicodeStrings): Boolean;
var
  Index, Count: Integer;
  Builder: TUnicodeRangeBuilder;
  All: Boolean;
begin
  Ranges := nil;
  Strings := nil;
  { RGI_Emoji: every other property of strings together. }
  All := Name = 'RGI_Emoji';
  Result := All;
  Builder := Default(TUnicodeRangeBuilder);
  Count := 0;
  for Index := 0 to High(StringPropertyNames) do
    if All or (UnicodeString(StringPropertyNames[Index]) = Name) then
    begin
      Builder.AddRanges(TableSet('str:' + StringPropertyNames[Index]));
      AddSequences(Index, Strings, Count);
      Result := True;
    end;
  SetLength(Strings, Count);
  Ranges := Builder.Finish;
end;

{ Case tables }

type
  TCaseMapping = record
    Code: LongWord;
    Mapped: LongWord;
  end;
  TCaseMappings = array of TCaseMapping;

  { The code points that share their canonical case with another,
    grouped by canonical case: GroupEnd[N] is the last index of the
    group of Members[N]. }
  TCaseOrbits = record
    Members: array of LongWord;
    GroupEnd: array of Integer;
    { The members by code point. }
    SortedMembers: array of LongWord;
  end;
  PCaseOrbits = ^TCaseOrbits;

  TCaseTables = class
  public
    Folding: TCaseMappings;
    Uppercase: TCaseMappings;
    Orbits: array[Boolean] of TCaseOrbits;
  end;

var
  CaseTables: TCaseTables;

function DecodeMappings(Text: PChar): TCaseMappings;
var
  Reader: TTextReader;
  Count: Integer;
  Code, Difference: LongWord;
begin
  Result := nil;
  Reader := TextReader(Text, 0, StrLen(Text));
  Count := 0;
  Code := 0;
  while not Reader.AtEnd do
  begin
    if Count = 0 then
      Code := Reader.ReadNumber
    else
      Code := Code + 1 + Reader.ReadNumber;
    Difference := Reader.ReadNumber;
    if Count >= Length(Result) then
      SetLength(Result, Count * 2 + 64);
    Result[Count].Code := Code;
    if (Difference and 1) = 0 then
      Result[Count].Mapped := Code + (Difference shr 1)
    else
      Result[Count].Mapped := Code - (Difference shr 1) - 1;
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function LookUpMapping(const Mappings: TCaseMappings; Code: LongWord): LongWord;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := System.High(Mappings);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Code < Mappings[Middle].Code then
      High := Middle - 1
    else if Code > Mappings[Middle].Code then
      Low := Middle + 1
    else
      Exit(Mappings[Middle].Mapped);
  end;
  Result := Code;
end;

{ The groups of code points with one canonical case, from every code
  point a mapping names. }
procedure BuildOrbits(const Mappings: TCaseMappings; out Orbits: TCaseOrbits);
type
  TPair = record
    Canonical: LongWord;
    Code: LongWord;
  end;
var
  Pairs: array of TPair;
  Count, Index, Gap, Position, Unique, GroupFirst, GroupLast: Integer;
  Moving: TPair;

  procedure AddPair(Code: LongWord);
  begin
    Pairs[Count].Code := Code;
    Pairs[Count].Canonical := LookUpMapping(Mappings, Code);
    Inc(Count);
  end;

  function Before(const Left, Right: TPair): Boolean;
  begin
    Result := (Left.Canonical < Right.Canonical) or ((Left.Canonical = Right.Canonical) and (Left.Code < Right.Code));
  end;

begin
  Orbits := Default(TCaseOrbits);
  Pairs := nil;
  SetLength(Pairs, Length(Mappings) * 2);
  Count := 0;
  for Index := 0 to High(Mappings) do
  begin
    AddPair(Mappings[Index].Code);
    AddPair(Mappings[Index].Mapped);
  end;
  { Shell sort by canonical case, then code point. }
  Gap := Count div 2;
  while Gap > 0 do
  begin
    for Index := Gap to Count - 1 do
    begin
      Moving := Pairs[Index];
      Position := Index;
      while (Position >= Gap) and Before(Moving, Pairs[Position - Gap]) do
      begin
        Pairs[Position] := Pairs[Position - Gap];
        Dec(Position, Gap);
      end;
      Pairs[Position] := Moving;
    end;
    Gap := Gap div 2;
  end;
  Unique := 0;
  for Index := 0 to Count - 1 do
    if (Unique = 0) or (Pairs[Index].Code <> Pairs[Unique - 1].Code) or
      (Pairs[Index].Canonical <> Pairs[Unique - 1].Canonical) then
    begin
      Pairs[Unique] := Pairs[Index];
      Inc(Unique);
    end;
  { Only groups of more than one code point are kept. }
  Count := 0;
  GroupFirst := 0;
  while GroupFirst < Unique do
  begin
    GroupLast := GroupFirst;
    while (GroupLast + 1 < Unique) and (Pairs[GroupLast + 1].Canonical = Pairs[GroupFirst].Canonical) do
      Inc(GroupLast);
    if GroupLast > GroupFirst then
      for Index := GroupFirst to GroupLast do
      begin
        Pairs[Count] := Pairs[Index];
        Inc(Count);
      end;
    GroupFirst := GroupLast + 1;
  end;
  Unique := Count;
  SetLength(Orbits.Members, Unique);
  SetLength(Orbits.GroupEnd, Unique);
  GroupFirst := 0;
  while GroupFirst < Unique do
  begin
    GroupLast := GroupFirst;
    while (GroupLast + 1 < Unique) and (Pairs[GroupLast + 1].Canonical = Pairs[GroupFirst].Canonical) do
      Inc(GroupLast);
    for Index := GroupFirst to GroupLast do
    begin
      Orbits.Members[Index] := Pairs[Index].Code;
      Orbits.GroupEnd[Index] := GroupLast;
    end;
    GroupFirst := GroupLast + 1;
  end;
  Orbits.SortedMembers := Copy(Orbits.Members);
  Gap := Unique div 2;
  while Gap > 0 do
  begin
    for Index := Gap to Unique - 1 do
    begin
      Moving.Code := Orbits.SortedMembers[Index];
      Position := Index;
      while (Position >= Gap) and (Moving.Code < Orbits.SortedMembers[Position - Gap]) do
      begin
        Orbits.SortedMembers[Position] := Orbits.SortedMembers[Position - Gap];
        Dec(Position, Gap);
      end;
      Orbits.SortedMembers[Position] := Moving.Code;
    end;
    Gap := Gap div 2;
  end;
end;

function GetCaseTables: TCaseTables;
var
  Tables: TCaseTables;
begin
  Result := CaseTables;
  if Result <> nil then
    Exit;
  Tables := TCaseTables.Create;
  Tables.Folding := DecodeMappings(SimpleCaseFolding);
  Tables.Uppercase := DecodeMappings(Js.UnicodePropertyData.SingleUppercase);
  BuildOrbits(Tables.Folding, Tables.Orbits[True]);
  BuildOrbits(Tables.Uppercase, Tables.Orbits[False]);
  Result := TCaseTables(InterlockedCompareExchange(Pointer(CaseTables), Pointer(Tables), nil));
  if Result = nil then
    Result := Tables
  else
    Tables.Free;
end;

function SimpleCaseFold(Code: LongWord): LongWord;
begin
  Result := LookUpMapping(GetCaseTables.Folding, Code);
end;

function SingleUppercase(Code: LongWord): LongWord;
begin
  Result := LookUpMapping(GetCaseTables.Uppercase, Code);
end;

function CaseClosure(const Ranges: TUnicodeRanges; Unicode: Boolean): TUnicodeRanges;
var
  Orbits: PCaseOrbits;
  Builder: TUnicodeRangeBuilder;
  Index, Member: Integer;
begin
  Orbits := @GetCaseTables.Orbits[Unicode];
  Builder := Default(TUnicodeRangeBuilder);
  Builder.AddRanges(Ranges);
  Index := 0;
  while Index < Length(Orbits^.Members) do
  begin
    if RangesContain(Ranges, Orbits^.Members[Index]) then
    begin
      { The whole group: from its first member (the groups are in
        order, so it starts after the previous group's end). }
      Member := Index;
      while (Member > 0) and (Orbits^.GroupEnd[Member - 1] = Orbits^.GroupEnd[Index]) do
        Dec(Member);
      while Member <= Orbits^.GroupEnd[Index] do
      begin
        Builder.Add(Orbits^.Members[Member], Orbits^.Members[Member]);
        Inc(Member);
      end;
      Index := Orbits^.GroupEnd[Index] + 1;
    end
    else
      Inc(Index);
  end;
  Result := Builder.Finish;
end;

function HasCaseVariants(Code: LongWord; Unicode: Boolean): Boolean;
var
  Orbits: PCaseOrbits;
  Low, High, Middle: Integer;
begin
  Orbits := @GetCaseTables.Orbits[Unicode];
  Low := 0;
  High := System.High(Orbits^.SortedMembers);
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Code < Orbits^.SortedMembers[Middle] then
      High := Middle - 1
    else if Code > Orbits^.SortedMembers[Middle] then
      Low := Middle + 1
    else
      Exit(True);
  end;
  Result := False;
end;

function CaseFoldRanges(const Ranges: TUnicodeRanges): TUnicodeRanges;
var
  Folded, Folding: TUnicodeRangeBuilder;
  Tables: TCaseTables;
  Index: Integer;
begin
  Tables := GetCaseTables;
  Folded := Default(TUnicodeRangeBuilder);
  Folding := Default(TUnicodeRangeBuilder);
  for Index := 0 to High(Tables.Folding) do
  begin
    Folding.Add(Tables.Folding[Index].Code, Tables.Folding[Index].Code);
    if RangesContain(Ranges, Tables.Folding[Index].Code) then
      Folded.Add(Tables.Folding[Index].Mapped, Tables.Folding[Index].Mapped);
  end;
  { The members that fold to themselves stay; the others give their
    foldings. }
  Folded.AddRanges(DifferenceOfRanges(Ranges, Folding.Finish));
  Result := Folded.Finish;
end;

finalization
  CaseTables.Free;
end.
