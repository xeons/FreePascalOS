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
  Host test of the keyboard layout files and their tables (make
  keyboard-layout-test):

    KeyboardLayoutTest LAYOUT-DIRECTORY

  Every NAME.layout of the directory must parse, name NAME, resolve
  into a table (Sys.KeyboardLayoutTables) with every composition kept,
  and type on its letter keys. Then chosen keys of chosen layouts are
  typed through a model of the kernel's translation
  (Drivers.KeyboardTranslation: the four levels, Caps Lock by the key's
  flags, dead keys by the table's compositions, Space or the dead key
  again for the accent itself), and the parser's refusals are checked.
}
program KeyboardLayoutTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.KeyboardLayoutFormat,
  Sys.KeyboardLayoutTables;

type
  { What the model keyboard holds. }
  TModelKeyboard = record
    Table: TAbiKeyboardLayoutTable;
    Shift: Boolean;
    AltGr: Boolean;
    CapsLock: Boolean;
    PendingAccent: LongWord;
    Typed: string;
  end;

var
  Failures: Integer = 0;
  LayoutDirectory: string;
  { In-memory files for the refusals. }
  MemoryNames: array of string;
  MemoryTexts: array of string;

procedure Expect(Condition: Boolean; const What: string);
begin
  if Condition then
    WriteLn('ok   ', What)
  else
  begin
    WriteLn('FAIL ', What);
    Inc(Failures);
  end;
end;

function ReadTextFile(const Path: string; out Text: string): Boolean;
var
  Stream: File;
  Size: Int64;
begin
  Text := '';
  if not FileExists(Path) then
    Exit(False);
  AssignFile(Stream, Path);
  Reset(Stream, 1);
  Size := FileSize(Stream);
  SetLength(Text, Size);
  if Size > 0 then
    BlockRead(Stream, Text[1], Size);
  CloseFile(Stream);
  Result := True;
end;

function DirectorySource(const Name: string; out Text: string): Boolean;
begin
  Result := ReadTextFile(IncludeTrailingPathDelimiter(LayoutDirectory) + Name + '.layout', Text);
end;

function MemorySource(const Name: string; out Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(MemoryNames) do
    if MemoryNames[Index] = Name then
    begin
      Text := MemoryTexts[Index];
      Exit(True);
    end;
  Text := '';
  Result := DirectorySource(Name, Text);
end;

procedure AddMemoryFile(const Name, Text: string);
begin
  SetLength(MemoryNames, Length(MemoryNames) + 1);
  SetLength(MemoryTexts, Length(MemoryTexts) + 1);
  MemoryNames[High(MemoryNames)] := Name;
  MemoryTexts[High(MemoryTexts)] := Text;
end;

{ --- The model of the kernel's translation --------------------------------- }

function Compose(const Table: TAbiKeyboardLayoutTable; Accent, Base: LongWord): LongWord;
var
  Index: LongWord;
begin
  if Table.CompositionCount > 0 then
    for Index := 0 to Table.CompositionCount - 1 do
      if (Table.Compositions[Index].Accent = Accent) and (Table.Compositions[Index].Base = Base) then
        Exit(Table.Compositions[Index].Composed);
  Result := 0;
end;

procedure Deliver(var Keyboard: TModelKeyboard; CodePoint: LongWord);
begin
  Keyboard.Typed := Keyboard.Typed + Utf8OfCodePoint(CodePoint);
end;

procedure PressKey(var Keyboard: TModelKeyboard; Code: Integer);
var
  Key: TAbiKeyboardLayoutKey;
  Shifted: Boolean;
  CodePoint: LongWord;
  Composed: LongWord;
  Previous: LongWord;
begin
  Key := Keyboard.Table.Keys[Code];
  CodePoint := 0;
  if Keyboard.AltGr then
  begin
    Shifted := Keyboard.Shift;
    if Keyboard.CapsLock and ((Key.Flags and KeyFlagCapsLockAltGr) <> 0) then
      Shifted := not Shifted;
    if Shifted then
      CodePoint := Key.Levels[3];
    if CodePoint = 0 then
      CodePoint := Key.Levels[2];
  end;
  if CodePoint = 0 then
  begin
    Shifted := Keyboard.Shift;
    if Keyboard.CapsLock and ((Key.Flags and KeyFlagCapsLock) <> 0) then
      Shifted := not Shifted;
    if Shifted then
      CodePoint := Key.Levels[1]
    else
      CodePoint := Key.Levels[0];
  end;
  if CodePoint = 0 then
    Exit;
  if (CodePoint and KeyDeadFlag) <> 0 then
  begin
    CodePoint := CodePoint and not KeyDeadFlag;
    if Keyboard.PendingAccent <> 0 then
    begin
      Previous := Keyboard.PendingAccent;
      Deliver(Keyboard, Previous);
      Keyboard.PendingAccent := 0;
      if Previous = CodePoint then
        Exit;
    end;
    Keyboard.PendingAccent := CodePoint;
    Exit;
  end;
  if Keyboard.PendingAccent <> 0 then
  begin
    Composed := Compose(Keyboard.Table, Keyboard.PendingAccent, CodePoint);
    if (Composed = 0) and (CodePoint = $20) then
      Composed := Keyboard.PendingAccent;
    if Composed <> 0 then
    begin
      Keyboard.PendingAccent := 0;
      Deliver(Keyboard, Composed);
      Exit;
    end;
    Deliver(Keyboard, Keyboard.PendingAccent);
    Keyboard.PendingAccent := 0;
  end;
  Deliver(Keyboard, CodePoint);
end;

{ Types Keys, a list of key names; "+NAME" with Shift, "^NAME" with
  AltGr, "*NAME" with both, "CAPS" toggles Caps Lock. }
function TypeKeys(const LayoutName, Keys: string): string;
var
  Keyboard: TModelKeyboard;
  Problem: string;
  Words: TStringArray;
  Index: Integer;
  Word: string;
begin
  Keyboard := Default(TModelKeyboard);
  if not ResolveKeyboardLayout(LayoutName, @DirectorySource, Keyboard.Table, Problem) then
    Exit('(' + Problem + ')');
  Words := Keys.Split([' ']);
  for Index := 0 to High(Words) do
  begin
    Word := Words[Index];
    if Word = '' then
      Continue;
    if Word = 'CAPS' then
    begin
      Keyboard.CapsLock := not Keyboard.CapsLock;
      Continue;
    end;
    Keyboard.Shift := Word[1] in ['+', '*'];
    Keyboard.AltGr := Word[1] in ['^', '*'];
    if Word[1] in ['+', '^', '*'] then
      Delete(Word, 1, 1);
    if KeyCodeOfName(Word) < 0 then
      Exit('(no key ' + Word + ')');
    PressKey(Keyboard, KeyCodeOfName(Word));
  end;
  Result := Keyboard.Typed;
end;

procedure ExpectTyped(const LayoutName, Keys, Expected: string);
var
  Typed: string;
begin
  Typed := TypeKeys(LayoutName, Keys);
  Expect(Typed = Expected, Format('%s: %s types "%s" (got "%s")', [LayoutName, Keys, Expected, Typed]));
end;

{ --- Every file -------------------------------------------------------------- }

procedure CheckEveryFile;
var
  Search: TSearchRec;
  Name: string;
  Table: TAbiKeyboardLayoutTable;
  Problem: string;
  Text: string;
  Definition: TKeyboardLayoutDefinition;
  Count: Integer;
  Letters: Integer;
  Code: Integer;
  Minus: Boolean;
begin
  Count := 0;
  if FindFirst(IncludeTrailingPathDelimiter(LayoutDirectory) + '*.layout', faAnyFile, Search) = 0 then
  begin
    repeat
      Name := ChangeFileExt(Search.Name, '');
      Inc(Count);
      Expect(IsLayoutName(Name), Name + ': a layout name');
      Expect(DirectorySource(Name, Text) and ParseKeyboardLayout(Text, Definition, Problem),
        Name + ': parses ' + Problem);
      Expect(Definition.Name = Name, Name + ': names itself');
      Expect(Pos('LICENSE.xkeyboard-config', Text) > 0, Name + ': carries its licence notice');
      Expect(ResolveKeyboardLayout(Name, @DirectorySource, Table, Problem) and (Problem = ''),
        Name + ': resolves with every composition kept ' + Problem);
      Letters := 0;
      for Code := $10 to $32 do
        if (Table.Keys[Code].Flags and KeyFlagCapsLock) <> 0 then
          Inc(Letters);
      Expect(Letters >= 20, Format('%s: %d letter keys with Caps Lock', [Name, Letters]));
      Expect(Table.Keys[$39].Levels[0] = $20, Name + ': the space bar types a space');
      Minus := False;
      for Code := 0 to High(Table.Keys) do
        if (Table.Keys[Code].Levels[0] = $2D) or (Table.Keys[Code].Levels[1] = $2D) then
          Minus := True;
      Expect(Minus, Name + ': a key types the hyphen-minus');
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  Expect(Count >= 30, Format('%d layout files', [Count]));
end;

{ --- Chosen keys ------------------------------------------------------------- }

procedure CheckTyping;
var
  Table: TAbiKeyboardLayoutTable;
  Problem: string;
begin
  ExpectTyped('us', 'AD01 +AD01 AE01 +AE02 SPCE', 'qQ1@ ');
  ExpectTyped('us', 'CAPS AD01 +AD01 AE01', 'Qq1');
  ExpectTyped('us', 'AE11 +AE11 AE12', '-_=');
  ExpectTyped('de', 'AB10 +AB10', '-_');
  ExpectTyped('de', 'AD06 AB01 AE11 +AE11', 'zyß?');
  ExpectTyped('de', '^AD01 *AD01 ^AE08 ^AD03', '@Ω[€');
  ExpectTyped('de', 'AE12 AD03 +AE12 +AD03 TLDE AD07', 'éÈû');
  ExpectTyped('de', 'AE12 SPCE AE12 AE12 AE12 AB02', '´´´x');
  ExpectTyped('de', 'CAPS AC10 +AC10', 'Öö');
  ExpectTyped('fr', 'AE01 +AE01 AE02 AD01 AC10', '&1éam');
  ExpectTyped('fr', 'AD11 AD03 +AD11 AD07', 'êü');
  ExpectTyped('uk', '+AE02 +AE03 BKSL', '"£#');
  ExpectTyped('us-intl', 'AC11 AD03 AC11 AB03 +AC11 AD07 TLDE AC01', 'éçüà');
  ExpectTyped('es', 'AC10 +AC10 AD11 AD03', 'ñÑè');
  ExpectTyped('it', 'AD11 +AD11 AC10', 'èéò');
  ExpectTyped('pt', 'AC10 AD12 AC01', 'çá');
  ExpectTyped('br', 'AC10 AB11 +AB11 AD11 AD03', 'ç/?é');
  ExpectTyped('se', 'AD11 AC10 AC11', 'åöä');
  ExpectTyped('no', 'AD11 AC10 AC11', 'åøæ');
  ExpectTyped('dk', 'AD11 AC10 AC11', 'åæø');
  ExpectTyped('de-ch', 'AD06 AD11 AC10 AC11', 'züöä');
  ExpectTyped('fr-ch', 'AD11 AC10 AC11', 'èéà');
  ExpectTyped('dvorak', 'AD01 AD02 AD03 AC01 AC02', ''',.ao');
  ExpectTyped('colemak', 'AD03 AD04 AD05 AC02 AC04', 'fpgrt');
  ExpectTyped('ru', 'AD01 +AD01 AC04 CAPS AC04', 'йЙаА');
  ExpectTyped('gr', 'AC01 AC10 AC01 AC10 AD03', 'αάέ');
  ExpectTyped('jp', '+AE02 AE13 AB11 +AB11', '"\\_');
  ExpectTyped('pl', '^AC01 ^AD03', 'ąę');
  ExpectTyped('tr', 'AD08 AC11', 'ıi');

  Expect(ResolveKeyboardLayout('ru', @DirectorySource, Table, Problem) and
    ((Table.Flags and KeyboardLayoutNonLatin) <> 0), 'ru: marked non-Latin (Ctrl takes the US letters)');
  Expect(ResolveKeyboardLayout('de', @DirectorySource, Table, Problem) and
    ((Table.Flags and KeyboardLayoutNonLatin) = 0), 'de: Latin');
  Expect(ResolveKeyboardLayout('jp', @DirectorySource, Table, Problem) and (Table.Keys[$7D].Levels[0] = Ord('\')) and
    (Table.Keys[$73].Levels[1] = Ord('_')), 'jp: the Yen and Ro keys (7Dh, 73h)');
  Expect(ResolveKeyboardLayout('de', @DirectorySource, Table, Problem) and (Table.Name = 'de') and
    (Table.Description = 'German'), 'de: its name and description in the table');
end;

{ --- The parser's refusals and based-on --------------------------------------- }

procedure ExpectRefused(const Text, ProblemPart, What: string);
var
  Definition: TKeyboardLayoutDefinition;
  Problem: string;
begin
  Expect(not ParseKeyboardLayout(Text, Definition, Problem) and (Pos(ProblemPart, Problem) > 0),
    What + ' (' + Problem + ')');
end;

procedure CheckParser;
var
  Definition: TKeyboardLayoutDefinition;
  Problem: string;
  Table: TAbiKeyboardLayoutTable;
  Value: LongWord;
begin
  ExpectRefused('description x', 'no "layout NAME"', 'a file without a layout line is refused');
  ExpectRefused('layout x'#10'key ZZ01 a', 'line 2: there is no key named ZZ01', 'an unknown key is refused');
  ExpectRefused('layout x'#10'key AD01 ab', 'line 2: not a character', 'two characters in a level are refused');
  ExpectRefused('layout x'#10'key AD01 dead-bogus', 'not a character', 'an unknown dead key is refused');
  ExpectRefused('layout x'#10'key AD01 a b c d e', 'one to four levels', 'five levels are refused');
  ExpectRefused('layout X', 'lower case', 'an upper case name is refused');
  ExpectRefused('layout x'#10'frobnicate', 'unknown line', 'an unknown line is refused');
  ExpectRefused('layout x'#10'compose dead-acute q', 'compose dead-ACCENT', 'a short compose line is refused');
  ExpectRefused('layout x'#10'caps AD01 maybe', 'on, off or altgr', 'a wrong caps choice is refused');

  Expect(ParseKeyboardLayout('# comment'#13#10'layout x'#13#10'key AD01  U+0101  -  space  dead-caron'#13#10,
    Definition, Problem), 'CRLF lines, U+, -, space and dead keys parse');
  Expect((Definition.Keys[$10].Levels[0] = $101) and (Definition.Keys[$10].Levels[1] = 0) and
    (Definition.Keys[$10].Levels[2] = $20) and (Definition.Keys[$10].Levels[3] = ($2C7 or KeyDeadFlag)),
    'the levels are what they say');
  Expect(Definition.Description = 'x', 'the description defaults to the name');
  Expect(ParseLevelText('ÿ', Value) and (Value = $FF) and (LevelText($FF) = 'ÿ') and
    (LevelText($2C7 or KeyDeadFlag) = 'dead-caron') and (LevelText($A0) = 'U+00A0') and
    (LevelText($2D) = 'U+002D') and ParseLevelText('U+002D', Value) and (Value = $2D), 'levels as text and back');

  AddMemoryFile('based', 'layout based'#10'based-on de'#10'key AD06 y Y'#10'compose dead-acute x U+1E8B'#10 +
    'caps AE11 on');
  Expect(ResolveKeyboardLayout('based', @MemorySource, Table, Problem), 'a layout based on another resolves');
  Expect((Table.Keys[$15].Levels[0] = Ord('y')) and (Table.Keys[$10].Levels[2] = Ord('@')),
    'its own keys replace the base''s, the rest is the base''s');
  Expect(Table.Compositions[0].Base = Ord('x'), 'its own compositions come first');
  Expect((Table.Keys[$0C].Flags and KeyFlagCapsLock) <> 0, 'a caps line gives a key Caps Lock');
  AddMemoryFile('loop1', 'layout loop1'#10'based-on loop2');
  AddMemoryFile('loop2', 'layout loop2'#10'based-on loop1');
  Expect(not ResolveKeyboardLayout('loop1', @MemorySource, Table, Problem) and (Pos('based on itself', Problem) > 0),
    'a loop of based-on is refused (' + Problem + ')');
  AddMemoryFile('misnamed', 'layout other');
  Expect(not ResolveKeyboardLayout('misnamed', @MemorySource, Table, Problem) and
    (Pos('names the layout other', Problem) > 0), 'a file naming another layout is refused');
  Expect(not ResolveKeyboardLayout('nosuch', @MemorySource, Table, Problem) and (Pos('no layout named', Problem) > 0),
    'a missing layout is refused');
end;

begin
  if ParamCount < 1 then
  begin
    WriteLn('usage: KeyboardLayoutTest LAYOUT-DIRECTORY');
    Halt(2);
  end;
  LayoutDirectory := ParamStr(1);
  CheckEveryFile;
  CheckTyping;
  CheckParser;
  if Failures > 0 then
  begin
    WriteLn(Failures, ' FAILED');
    Halt(1);
  end;
  WriteLn('all passed');
end.
