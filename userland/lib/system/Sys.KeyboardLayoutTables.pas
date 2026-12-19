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
  From layout definitions (Sys.KeyboardLayoutFormat) to the table the
  kernel types with (TAbiKeyboardLayoutTable).

  A layout and the layouts it is based on (its own first, then its base,
  then that one's base) are merged: a key comes from the first that
  defines it, compositions from all of them. Then:

  - Caps Lock: a key gets KeyFlagCapsLock when its plain and Shift
    levels are a lower and upper case letter (Unicode's simple case
    pairs, Sys.KeyboardCompositionData) and KeyFlagCapsLockAltGr when
    its AltGr levels are, unless its caps line says otherwise;
  - non-Latin: a layout whose letter keys (the AD, AC and AB rows) type
    mostly Cyrillic or Greek is marked KeyboardLayoutNonLatin, unless
    its file says otherwise;
  - compositions: the layout's own compose lines first, then for each
    dead key on the layout what Unicode composes of its accent and a
    letter; when the table is full the rest is left out (and said).

  Runs on the host too (make keyboard-layout-test).
}
unit Sys.KeyboardLayoutTables;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Sys.KeyboardLayoutFormat;

type
  TKeyboardLayoutChain = array of TKeyboardLayoutDefinition;
  { Gives the text of the layout file of Name; False if there is none. }
  TKeyboardLayoutTextSource = function(const Name: string; out Text: string): Boolean;

const
  { How many layouts deep based-on may go. }
  MaximumKeyboardLayoutBases = 8;

{ Merges Chain (the layout first, its bases after) into Table. Notes
  says what was left out (compositions past the table's capacity), ''
  when nothing was. }
procedure BuildKeyboardLayoutTable(const Chain: TKeyboardLayoutChain; out Table: TAbiKeyboardLayoutTable;
  out Notes: string);
{ The upper case of a letter, the letter itself when it has none. }
function UpperCaseLetter(CodePoint: LongWord): LongWord;
function IsLowerCaseLetter(CodePoint: LongWord): Boolean;
{ Reads the layout Name and the ones it is based on through Source.
  False with Problem ("de.layout line 3: ...", "no layout named xx",
  "fr is based on itself") when one cannot be read. }
function ReadKeyboardLayoutChain(const Name: string; Source: TKeyboardLayoutTextSource;
  out Chain: TKeyboardLayoutChain; out Problem: string): Boolean;
{ ReadKeyboardLayoutChain, then BuildKeyboardLayoutTable. }
function ResolveKeyboardLayout(const Name: string; Source: TKeyboardLayoutTextSource;
  out Table: TAbiKeyboardLayoutTable; out Problem: string): Boolean;

implementation

uses
  SysUtils,
  Sys.KeyboardCompositionData;

function UpperCaseLetter(CodePoint: LongWord): LongWord;
var
  First, Last, Middle: Integer;
begin
  First := 0;
  Last := KeyboardCasePairsCount - 1;
  while First <= Last do
  begin
    Middle := (First + Last) div 2;
    if KeyboardCasePairs[Middle][0] = CodePoint then
      Exit(KeyboardCasePairs[Middle][1]);
    if KeyboardCasePairs[Middle][0] < CodePoint then
      First := Middle + 1
    else
      Last := Middle - 1;
  end;
  Result := CodePoint;
end;

function IsLowerCaseLetter(CodePoint: LongWord): Boolean;
begin
  Result := UpperCaseLetter(CodePoint) <> CodePoint;
end;

function IsCasePair(Lower, Upper: LongWord): Boolean;
begin
  Result := (Lower <> 0) and ((Lower and LayoutDeadKeyFlag) = 0) and IsLowerCaseLetter(Lower) and
    (UpperCaseLetter(Lower) = Upper);
end;

procedure CopyField(Destination: PChar; const Text: string; Capacity: Integer);
var
  Count: Integer;
begin
  FillChar(Destination^, Capacity, 0);
  Count := Length(Text);
  if Count > Capacity - 1 then
    Count := Capacity - 1;
  if Count > 0 then
    Move(Text[1], Destination^, Count);
end;

function IsNonLatinLetter(CodePoint: LongWord): Boolean;
begin
  Result := ((CodePoint >= $370) and (CodePoint <= $3FF)) or ((CodePoint >= $400) and (CodePoint <= $52F)) or
    ((CodePoint >= $1F00) and (CodePoint <= $1FFF));
end;

function IsLatinLetter(CodePoint: LongWord): Boolean;
begin
  Result := ((CodePoint >= Ord('a')) and (CodePoint <= Ord('z'))) or ((CodePoint >= $C0) and (CodePoint <= $24F));
end;

function IsLetterRowKey(Code: Integer): Boolean;
begin
  Result := ((Code >= $10) and (Code <= $19)) or ((Code >= $1E) and (Code <= $26)) or
    ((Code >= $2C) and (Code <= $32));
end;

function LooksNonLatin(const Table: TAbiKeyboardLayoutTable): Boolean;
var
  Code: Integer;
  NonLatin, Latin: Integer;
begin
  NonLatin := 0;
  Latin := 0;
  for Code := 0 to KeyboardLayoutKeyCount - 1 do
    if IsLetterRowKey(Code) then
    begin
      if IsNonLatinLetter(Table.Keys[Code].Levels[0]) then
        Inc(NonLatin)
      else if IsLatinLetter(Table.Keys[Code].Levels[0]) then
        Inc(Latin);
    end;
  Result := NonLatin > Latin;
end;

procedure MergeKeys(const Chain: TKeyboardLayoutChain; var Table: TAbiKeyboardLayoutTable);
var
  Code: Integer;
  Link: Integer;
  Choice: TCapsLockChoice;
  Key: ^TAbiKeyboardLayoutKey;
begin
  for Code := 0 to KeyboardLayoutKeyCount - 1 do
  begin
    Key := @Table.Keys[Code];
    Choice := CapsLockAutomatic;
    for Link := 0 to High(Chain) do
      if Chain[Link].Keys[Code].Defined then
      begin
        Key^.Levels := Chain[Link].Keys[Code].Levels;
        Break;
      end;
    for Link := 0 to High(Chain) do
      if Chain[Link].Keys[Code].CapsLock <> CapsLockAutomatic then
      begin
        Choice := Chain[Link].Keys[Code].CapsLock;
        Break;
      end;
    Key^.Flags := 0;
    case Choice of
      CapsLockOn: Key^.Flags := KeyFlagCapsLock;
      CapsLockAltGr: Key^.Flags := KeyFlagCapsLock or KeyFlagCapsLockAltGr;
      CapsLockAutomatic:
        begin
          if IsCasePair(Key^.Levels[0], Key^.Levels[1]) then
            Key^.Flags := Key^.Flags or KeyFlagCapsLock;
          if IsCasePair(Key^.Levels[2], Key^.Levels[3]) then
            Key^.Flags := Key^.Flags or KeyFlagCapsLockAltGr;
        end;
    end;
  end;
end;

function HasComposition(const Table: TAbiKeyboardLayoutTable; Accent, Base: LongWord): Boolean;
var
  Index: LongWord;
begin
  if Table.CompositionCount > 0 then
    for Index := 0 to Table.CompositionCount - 1 do
      if (Table.Compositions[Index].Accent = Accent) and (Table.Compositions[Index].Base = Base) then
        Exit(True);
  Result := False;
end;

{ Adds one; False when the table is full. }
function AddComposition(var Table: TAbiKeyboardLayoutTable; Accent, Base, Composed: LongWord): Boolean;
begin
  if HasComposition(Table, Accent, Base) then
    Exit(True);
  if Table.CompositionCount >= KeyboardLayoutCompositionCapacity then
    Exit(False);
  Table.Compositions[Table.CompositionCount].Accent := Accent;
  Table.Compositions[Table.CompositionCount].Base := Base;
  Table.Compositions[Table.CompositionCount].Composed := Composed;
  Inc(Table.CompositionCount);
  Result := True;
end;

{ The dead keys' accents on the layout, plain levels' first. }
function DeadAccentsOf(const Table: TAbiKeyboardLayoutTable): TLayoutCompositions;
var
  Level, Code, Index: Integer;
  Value: LongWord;
  Known: Boolean;
begin
  Result := nil;
  for Level := 0 to KeyboardLayoutLevelCount - 1 do
    for Code := 0 to KeyboardLayoutKeyCount - 1 do
    begin
      Value := Table.Keys[Code].Levels[Level];
      if (Value and LayoutDeadKeyFlag) = 0 then
        Continue;
      Value := Value and not LayoutDeadKeyFlag;
      Known := False;
      for Index := 0 to High(Result) do
        if Result[Index].Accent = Value then
          Known := True;
      if not Known then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)].Accent := Value;
      end;
    end;
end;

procedure AddCompositions(const Chain: TKeyboardLayoutChain; var Table: TAbiKeyboardLayoutTable;
  out Notes: string);
var
  Link, Index, Entry: Integer;
  Accents: TLayoutCompositions;
  LeftOut: Integer;
begin
  LeftOut := 0;
  for Link := 0 to High(Chain) do
    for Index := 0 to High(Chain[Link].Compositions) do
      if not AddComposition(Table, Chain[Link].Compositions[Index].Accent, Chain[Link].Compositions[Index].Base,
        Chain[Link].Compositions[Index].Composed) then
        Inc(LeftOut);
  Accents := DeadAccentsOf(Table);
  for Index := 0 to High(Accents) do
    for Entry := 0 to KeyboardCompositionsCount - 1 do
      if KeyboardCompositions[Entry][0] = Accents[Index].Accent then
        if not AddComposition(Table, KeyboardCompositions[Entry][0], KeyboardCompositions[Entry][1],
          KeyboardCompositions[Entry][2]) then
          Inc(LeftOut);
  Notes := '';
  if LeftOut > 0 then
    Notes := Format('%d compositions left out (at most %d)', [LeftOut, KeyboardLayoutCompositionCapacity]);
end;

procedure BuildKeyboardLayoutTable(const Chain: TKeyboardLayoutChain; out Table: TAbiKeyboardLayoutTable;
  out Notes: string);
var
  Link: Integer;
  NonLatin: TNonLatinChoice;
begin
  Table := Default(TAbiKeyboardLayoutTable);
  Notes := '';
  if Length(Chain) = 0 then
    Exit;
  CopyField(@Table.Name[0], Chain[0].Name, KeyboardLayoutNameCapacity);
  CopyField(@Table.Description[0], Chain[0].Description, KeyboardLayoutDescriptionCapacity);
  MergeKeys(Chain, Table);
  NonLatin := NonLatinAutomatic;
  for Link := 0 to High(Chain) do
    if Chain[Link].NonLatin <> NonLatinAutomatic then
    begin
      NonLatin := Chain[Link].NonLatin;
      Break;
    end;
  if (NonLatin = NonLatinYes) or ((NonLatin = NonLatinAutomatic) and LooksNonLatin(Table)) then
    Table.Flags := Table.Flags or KeyboardLayoutNonLatin;
  AddCompositions(Chain, Table, Notes);
end;

function ReadKeyboardLayoutChain(const Name: string; Source: TKeyboardLayoutTextSource;
  out Chain: TKeyboardLayoutChain; out Problem: string): Boolean;
var
  Next: string;
  Text: string;
  Definition: TKeyboardLayoutDefinition;
  LineProblem: string;
  Link: Integer;
begin
  Chain := nil;
  Problem := '';
  Next := Name;
  while Next <> '' do
  begin
    if Length(Chain) >= MaximumKeyboardLayoutBases then
    begin
      Problem := Name + ': based on more than ' + IntToStr(MaximumKeyboardLayoutBases) + ' layouts';
      Exit(False);
    end;
    for Link := 0 to High(Chain) do
      if Chain[Link].Name = Next then
      begin
        Problem := Next + ' is based on itself';
        Exit(False);
      end;
    if not IsLayoutName(Next) or not Source(Next, Text) then
    begin
      Problem := 'no layout named ' + Next;
      Exit(False);
    end;
    if not ParseKeyboardLayout(Text, Definition, LineProblem) then
    begin
      Problem := Next + '.layout ' + LineProblem;
      Exit(False);
    end;
    if Definition.Name <> Next then
    begin
      Problem := Next + '.layout names the layout ' + Definition.Name;
      Exit(False);
    end;
    SetLength(Chain, Length(Chain) + 1);
    Chain[High(Chain)] := Definition;
    Next := Definition.BasedOn;
  end;
  Result := True;
end;

function ResolveKeyboardLayout(const Name: string; Source: TKeyboardLayoutTextSource;
  out Table: TAbiKeyboardLayoutTable; out Problem: string): Boolean;
var
  Chain: TKeyboardLayoutChain;
  Notes: string;
begin
  Table := Default(TAbiKeyboardLayoutTable);
  Result := ReadKeyboardLayoutChain(Name, Source, Chain, Problem);
  if Result then
  begin
    BuildKeyboardLayoutTable(Chain, Table, Notes);
    Problem := Notes;
  end;
end;

end.
