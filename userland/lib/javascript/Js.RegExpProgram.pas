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
  Regular expressions: the compiled program the backtracking matcher
  (Js.RegExpMatcher) runs, its character classes, and the case
  canonicalization of the i flag.

  The program is an array of words: an instruction and its operands.
  The flags that the i, m and s modifiers may change inside a group are
  operands of the instructions they affect, so the matcher reads only
  the u flag from the program.
}
unit Js.RegExpProgram;

{$mode objfpc}{$H+}

interface

uses
  Js.UnicodeRanges;

const
  RxChar = 1;            { direction, code }
  RxAny = 2;             { direction, dot all (the s flag) }
  RxClass = 3;           { direction, class index }
  RxLineStart = 4;       { multiline (the m flag) }
  RxLineEnd = 5;         { multiline }
  { negated, extended (i with u or v: U+017F and U+212A are word
    characters) }
  RxWordBoundary = 6;
  RxSplit = 7;           { first, second }
  RxJump = 8;            { target }
  RxSave = 9;            { slot }
  RxResetCaptures = 10;  { first group, last group }
  RxBackReference = 11;  { direction, group, ignore case }
  RxLook = 12;           { kind (0 ahead, 1 not ahead, 2 behind, 3 not behind), end }
  RxRepeatStart = 13;    { counter }
  RxRepeatLoop = 14;     { counter, minimum, maximum (-1 none), greedy, exit }
  RxRepeatEnd = 15;      { counter, position register, loop head }
  RxMatch = 16;
  RxSavePosition = 17;   { position register }
  RxNamedBackReference = 18; { direction, first group, last group, ignore case }
  { atom (RxChar, RxCharIgnoringCase, RxAny or RxClass), its operand
    (code, canonical code, dot all or class index), minimum, maximum
    (-1 none), greedy; forwards only }
  RxCharRepeat = 19;
  { direction, canonical code: a character whose canonical case is the
    code (the i flag; a character with no other case is an RxChar) }
  RxCharIgnoringCase = 20;

  ForwardDirection = 0;
  BackwardDirection = 1;

type
  TRxRange = TUnicodeRange;

  { 256 bits: the membership of the Latin-1 characters. }
  TRxLatinSet = array[0..7] of LongWord;

  { The code points a class matches (case closure and complement
    already applied). }
  TRxClass = class
  private
    FLatin: TRxLatinSet;
    FPrepared: Boolean;
  public
    Ranges: TUnicodeRanges;
    constructor Create(const Members: TUnicodeRanges);
    { Fills the Latin-1 set (the compiler does it for every class of a
      program). }
    procedure Prepare;
    function Contains(Code: LongWord): Boolean; inline;
    { Whether some character above U+00FF is a member. }
    function HasMembersAboveLatin: Boolean;
    property LatinSet: TRxLatinSet read FLatin;
  end;

  TRxGroupName = record
    Name: UnicodeString;
    Group: Integer;
  end;

  { Where a match can begin, for the search to skip other positions. }
  TRxStartFilter = record
    { Only position 0 can match (^ without the m flag). }
    Anchored: Boolean;
    { Every match starts with a character of StartUnits: the first code
      unit below 256 is in LatinUnits, or is above with HighUnits. }
    HasStartUnits: Boolean;
    LatinUnits: TRxLatinSet;
    HighUnits: Boolean;
    { Every match starts with these code units (empty when not known). }
    Prefix: array of Word;
  end;

  TRxProgram = class
  private
    FReferences: LongInt;
  public
    Code: array of LongInt;
    Classes: array of TRxClass;
    GroupCount: Integer;
    GroupNames: array of TRxGroupName;
    CounterCount: Integer;
    PositionRegisterCount: Integer;
    IgnoreCase: Boolean;
    Multiline: Boolean;
    DotAll: Boolean;
    { u or v. }
    Unicode: Boolean;
    UnicodeSets: Boolean;
    StartFilter: TRxStartFilter;
    { The matcher that runs the program for every regexp sharing it
      (a TRxMatcher, made on first use; freed with the program). }
    Matcher: TObject;
    constructor Create;
    { A program is shared by the regexps compiled from the same pattern
      and flags: it is created with one reference. }
    procedure AddReference;
    procedure Release;
    destructor Destroy; override;
    { The group of a name (several groups may share a name in
      different alternatives): -1 when none. }
    function GroupOf(const Name: UnicodeString): Integer;
    function AddClass(const Members: TUnicodeRanges): Integer;
  end;

{ Case canonicalization for case-insensitive matching: simple case
  folding with the u or v flag, the single-character uppercase without. }
function CanonicalizeCase(Code: LongWord; Unicode: Boolean): LongWord; inline;
{ CanonicalizeCase of a character above ASCII. }
function CanonicalCaseOutsideAscii(Code: LongWord; Unicode: Boolean): LongWord;
{ \w for \b: Extended adds U+017F and U+212A (i with u or v). }
function IsRxWordCharacter(Code: LongWord; Extended: Boolean): Boolean; inline;

implementation

uses
  Js.UnicodeProperties;

type
  TCaseBlock = array[0..255] of LongWord;
  PCaseBlock = ^TCaseBlock;

var
  { The canonical case of the BMP by blocks of 256, filled as they are
    first needed (per u flag). Shared by every thread: a block is
    published whole, and a thread that loses the race frees its copy. }
  CaseBlocks: array[Boolean, 0..255] of PCaseBlock;

function ComputeCanonicalCase(Code: LongWord; Unicode: Boolean): LongWord;
begin
  if Unicode then
    Result := SimpleCaseFold(Code)
  else
    Result := SingleUppercase(Code);
end;

function FillCaseBlock(Block: Integer; Unicode: Boolean): PCaseBlock;
var
  Index: Integer;
  Filled: PCaseBlock;
begin
  New(Filled);
  for Index := 0 to 255 do
    Filled^[Index] := ComputeCanonicalCase(LongWord(Block shl 8 + Index), Unicode);
  Result := InterlockedCompareExchange(Pointer(CaseBlocks[Unicode, Block]), Filled, nil);
  if Result = nil then
    Result := Filled
  else
    Dispose(Filled);
end;

function CanonicalCaseOutsideAscii(Code: LongWord; Unicode: Boolean): LongWord;
var
  Block: PCaseBlock;
begin
  if Code > $FFFF then
  begin
    if Unicode then
      Exit(SimpleCaseFold(Code));
    Exit(Code);
  end;
  Block := CaseBlocks[Unicode, Code shr 8];
  if Block = nil then
    Block := FillCaseBlock(Code shr 8, Unicode);
  Result := Block^[Code and 255];
end;

function CanonicalizeCase(Code: LongWord; Unicode: Boolean): LongWord;
begin
  if Code >= 128 then
    Exit(CanonicalCaseOutsideAscii(Code, Unicode));
  if Unicode then
  begin
    if (Code >= Ord('A')) and (Code <= Ord('Z')) then
      Exit(Code + 32);
  end
  else if (Code >= Ord('a')) and (Code <= Ord('z')) then
    Exit(Code - 32);
  Result := Code;
end;

procedure FreeCaseBlocks;
var
  Unicode: Boolean;
  Block: Integer;
begin
  for Unicode := False to True do
    for Block := 0 to 255 do
      if CaseBlocks[Unicode, Block] <> nil then
        Dispose(CaseBlocks[Unicode, Block]);
end;

function IsRxWordCharacter(Code: LongWord; Extended: Boolean): Boolean;
begin
  Result := ((Code >= Ord('a')) and (Code <= Ord('z'))) or ((Code >= Ord('A')) and (Code <= Ord('Z'))) or
    ((Code >= Ord('0')) and (Code <= Ord('9'))) or (Code = Ord('_'));
  if not Result and Extended then
    Result := (Code = $017F) or (Code = $212A);
end;

{ TRxClass }

constructor TRxClass.Create(const Members: TUnicodeRanges);
begin
  inherited Create;
  Ranges := Members;
end;

procedure TRxClass.Prepare;
var
  Code: LongWord;
begin
  FillChar(FLatin, SizeOf(FLatin), 0);
  for Code := 0 to 255 do
    if RangesContain(Ranges, Code) then
      FLatin[Code shr 5] := FLatin[Code shr 5] or (LongWord(1) shl (Code and 31));
  FPrepared := True;
end;

function TRxClass.Contains(Code: LongWord): Boolean;
begin
  if (Code < 256) and FPrepared then
    Result := (FLatin[Code shr 5] and (LongWord(1) shl (Code and 31))) <> 0
  else
    Result := RangesContain(Ranges, Code);
end;

function TRxClass.HasMembersAboveLatin: Boolean;
begin
  Result := (Length(Ranges) > 0) and (Ranges[High(Ranges)].Last > 255);
end;

{ TRxProgram }

constructor TRxProgram.Create;
begin
  inherited Create;
  FReferences := 1;
end;

procedure TRxProgram.AddReference;
begin
  InterlockedIncrement(FReferences);
end;

procedure TRxProgram.Release;
begin
  if (Self <> nil) and (InterlockedDecrement(FReferences) = 0) then
    Free;
end;

destructor TRxProgram.Destroy;
var
  Index: Integer;
begin
  Matcher.Free;
  for Index := 0 to High(Classes) do
    Classes[Index].Free;
  inherited Destroy;
end;

function TRxProgram.GroupOf(const Name: UnicodeString): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(GroupNames) do
    if GroupNames[Index].Name = Name then
      Exit(GroupNames[Index].Group);
  Result := -1;
end;

function TRxProgram.AddClass(const Members: TUnicodeRanges): Integer;
begin
  Result := Length(Classes);
  SetLength(Classes, Result + 1);
  Classes[Result] := TRxClass.Create(Members);
end;

finalization
  FreeCaseBlocks;
end.
