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
  The keyboard layout file format (NAME.layout in /lib/keyboard/layouts;
  docs/architecture/keyboard-layouts.md has the whole description):

    # a comment
    layout      de
    description German
    based-on    us
    key AE01    1  !  ¹  ¡
    key TLDE    dead-circumflex  °  U+2032  U+2033
    key AD01    q  Q  @  Ω
    compose     dead-acute  c  ć
    caps        AE11  off

  A key line names the key (as xkeyboard-config does: TLDE, AE01-AE13,
  AD01-AD12, AC01-AC12, BKSL, AB01-AB11, LSGT, SPCE, KPPT) and up to four
  levels: plain, Shift, AltGr, Shift with AltGr. A level is one
  character (UTF-8), U+XXXX, "space", a dead key (dead-acute, ...) or
  "-" for nothing; levels left out are nothing. A layout based on
  another starts from that one's keys (and compositions); its own key
  lines replace whole keys. compose adds what a dead key makes of a
  character beyond the usual accented letters, which every dead key
  gets by itself (Sys.KeyboardLayoutTables). caps says whether Caps Lock
  works on a key (on, off, or altgr: on its AltGr levels too); without
  it a key whose plain and Shift levels are a lower and upper case
  letter has it. non-latin marks a layout whose letters are not Latin
  (Ctrl then uses the US letters); without it, a layout whose letter
  keys type Cyrillic or Greek is marked by itself.

  This unit only reads the text; it runs on the host too (make
  keyboard-layout-test).
}
unit Sys.KeyboardLayoutFormat;

{$mode objfpc}{$H+}

interface

const
  LayoutKeyCount = 128;
  LayoutLevelCount = 4;
  { Added to a dead key's accent, as in the kernel's tables
    (Abi.SystemCalls' KeyDeadFlag). }
  LayoutDeadKeyFlag = LongWord($80000000);
  LayoutNameMaximumLength = 15;
  LayoutDescriptionMaximumLength = 47;

type
  TLayoutKeyLevels = array[0..LayoutLevelCount - 1] of LongWord;

  TCapsLockChoice = (CapsLockAutomatic, CapsLockOn, CapsLockOff, CapsLockAltGr);
  TNonLatinChoice = (NonLatinAutomatic, NonLatinYes, NonLatinNo);

  TLayoutKey = record
    Defined: Boolean;
    Levels: TLayoutKeyLevels;
    CapsLock: TCapsLockChoice;
  end;

  TLayoutComposition = record
    Accent: LongWord;
    Base: LongWord;
    Composed: LongWord;
  end;
  TLayoutCompositions = array of TLayoutComposition;

  TKeyboardLayoutDefinition = record
    Name: string;
    Description: string;
    BasedOn: string;
    NonLatin: TNonLatinChoice;
    Keys: array[0..LayoutKeyCount - 1] of TLayoutKey;
    Compositions: TLayoutCompositions;
  end;

{ Reads a layout file's text. False with Problem ("line 4: ...") when a
  line is wrong or the name is missing. }
function ParseKeyboardLayout(const Text: string; out Definition: TKeyboardLayoutDefinition;
  out Problem: string): Boolean;
{ The scan code (set 1) of the key named Name (AE01), -1 if none. }
function KeyCodeOfName(const Name: string): Integer;
{ The name of the key with scan code Code, '' if it has none. }
function KeyNameOfCode(Code: Integer): string;
{ The spacing accent of dead key Name (acute, without "dead-"), 0 if
  there is no such dead key. }
function DeadKeyAccentOf(const Name: string): LongWord;
{ The dead key's name of a spacing accent, '' for none. }
function DeadKeyNameOf(Accent: LongWord): string;
{ Reads one level as written in a file; False if it is not one. }
function ParseLevelText(const Text: string; out CodePoint: LongWord): Boolean;
{ A level as a file would write it. }
function LevelText(CodePoint: LongWord): string;
{ UTF-8 of a code point, and the code point of a whole UTF-8 text of one
  character (False when it is not exactly one). }
function Utf8OfCodePoint(CodePoint: LongWord): string;
function SingleCodePointOf(const Text: string; out CodePoint: LongWord): Boolean;
{ True if Name may name a layout: 1 to 15 lower case letters, digits, '-'
  and '_', starting with a letter. }
function IsLayoutName(const Name: string): Boolean;

implementation

uses
  SysUtils;

type
  TKeyName = record
    Name: string[4];
    Code: Byte;
  end;
  TDeadKey = record
    Name: string[12];
    Accent: LongWord;
  end;

const
  KeyNames: array[0..53] of TKeyName = (
    (Name: 'TLDE'; Code: $29),
    (Name: 'AE01'; Code: $02), (Name: 'AE02'; Code: $03), (Name: 'AE03'; Code: $04), (Name: 'AE04'; Code: $05),
    (Name: 'AE05'; Code: $06), (Name: 'AE06'; Code: $07), (Name: 'AE07'; Code: $08), (Name: 'AE08'; Code: $09),
    (Name: 'AE09'; Code: $0A), (Name: 'AE10'; Code: $0B), (Name: 'AE11'; Code: $0C), (Name: 'AE12'; Code: $0D),
    (Name: 'AE13'; Code: $7D),
    (Name: 'AD01'; Code: $10), (Name: 'AD02'; Code: $11), (Name: 'AD03'; Code: $12), (Name: 'AD04'; Code: $13),
    (Name: 'AD05'; Code: $14), (Name: 'AD06'; Code: $15), (Name: 'AD07'; Code: $16), (Name: 'AD08'; Code: $17),
    (Name: 'AD09'; Code: $18), (Name: 'AD10'; Code: $19), (Name: 'AD11'; Code: $1A), (Name: 'AD12'; Code: $1B),
    (Name: 'AC01'; Code: $1E), (Name: 'AC02'; Code: $1F), (Name: 'AC03'; Code: $20), (Name: 'AC04'; Code: $21),
    (Name: 'AC05'; Code: $22), (Name: 'AC06'; Code: $23), (Name: 'AC07'; Code: $24), (Name: 'AC08'; Code: $25),
    (Name: 'AC09'; Code: $26), (Name: 'AC10'; Code: $27), (Name: 'AC11'; Code: $28),
    (Name: 'BKSL'; Code: $2B),
    (Name: 'AB01'; Code: $2C), (Name: 'AB02'; Code: $2D), (Name: 'AB03'; Code: $2E), (Name: 'AB04'; Code: $2F),
    (Name: 'AB05'; Code: $30), (Name: 'AB06'; Code: $31), (Name: 'AB07'; Code: $32), (Name: 'AB08'; Code: $33),
    (Name: 'AB09'; Code: $34), (Name: 'AB10'; Code: $35), (Name: 'AB11'; Code: $73),
    (Name: 'LSGT'; Code: $56), (Name: 'SPCE'; Code: $39), (Name: 'KPPT'; Code: $7E),
    { Another name of BKSL on some layouts. }
    (Name: 'AC12'; Code: $2B),
    (Name: 'KPDL'; Code: $53));

  DeadKeys: array[0..12] of TDeadKey = (
    (Name: 'grave'; Accent: $0060), (Name: 'acute'; Accent: $00B4), (Name: 'circumflex'; Accent: $005E),
    (Name: 'tilde'; Accent: $007E), (Name: 'macron'; Accent: $00AF), (Name: 'breve'; Accent: $02D8),
    (Name: 'abovedot'; Accent: $02D9), (Name: 'diaeresis'; Accent: $00A8), (Name: 'abovering'; Accent: $02DA),
    (Name: 'doubleacute'; Accent: $02DD), (Name: 'caron'; Accent: $02C7), (Name: 'cedilla'; Accent: $00B8),
    (Name: 'ogonek'; Accent: $02DB));

  DeadPrefix = 'dead-';

function KeyCodeOfName(const Name: string): Integer;
var
  Index: Integer;
  Upper: string;
begin
  Upper := UpperCase(Name);
  for Index := Low(KeyNames) to High(KeyNames) do
    if KeyNames[Index].Name = Upper then
      Exit(KeyNames[Index].Code);
  Result := -1;
end;

function KeyNameOfCode(Code: Integer): string;
var
  Index: Integer;
begin
  for Index := Low(KeyNames) to High(KeyNames) do
    if KeyNames[Index].Code = Code then
      Exit(KeyNames[Index].Name);
  Result := '';
end;

function DeadKeyAccentOf(const Name: string): LongWord;
var
  Index: Integer;
begin
  for Index := Low(DeadKeys) to High(DeadKeys) do
    if DeadKeys[Index].Name = LowerCase(Name) then
      Exit(DeadKeys[Index].Accent);
  Result := 0;
end;

function DeadKeyNameOf(Accent: LongWord): string;
var
  Index: Integer;
begin
  for Index := Low(DeadKeys) to High(DeadKeys) do
    if DeadKeys[Index].Accent = Accent then
      Exit(DeadKeys[Index].Name);
  Result := '';
end;

function Utf8OfCodePoint(CodePoint: LongWord): string;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

function SingleCodePointOf(const Text: string; out CodePoint: LongWord): Boolean;
var
  Lead: Byte;
  Count: Integer;
  Index: Integer;
begin
  CodePoint := 0;
  if Text = '' then
    Exit(False);
  Lead := Ord(Text[1]);
  if Lead < $80 then
  begin
    CodePoint := Lead;
    Count := 0;
  end
  else if (Lead and $E0) = $C0 then
  begin
    CodePoint := Lead and $1F;
    Count := 1;
  end
  else if (Lead and $F0) = $E0 then
  begin
    CodePoint := Lead and $0F;
    Count := 2;
  end
  else if (Lead and $F8) = $F0 then
  begin
    CodePoint := Lead and $07;
    Count := 3;
  end
  else
    Exit(False);
  if Length(Text) <> Count + 1 then
    Exit(False);
  for Index := 2 to Count + 1 do
  begin
    if (Ord(Text[Index]) and $C0) <> $80 then
      Exit(False);
    CodePoint := (CodePoint shl 6) or (Ord(Text[Index]) and $3F);
  end;
  Result := (CodePoint <> 0) and (CodePoint <= $10FFFF);
end;

function ParseLevelText(const Text: string; out CodePoint: LongWord): Boolean;
var
  Value: LongInt;
  Accent: LongWord;
begin
  CodePoint := 0;
  if (Text = '-') or (LowerCase(Text) = 'none') then
    Exit(True);
  if LowerCase(Text) = 'space' then
  begin
    CodePoint := $20;
    Exit(True);
  end;
  if (Length(Text) > 2) and ((Copy(Text, 1, 2) = 'U+') or (Copy(Text, 1, 2) = 'u+')) then
  begin
    Result := TryStrToInt('$' + Copy(Text, 3, Length(Text)), Value) and (Value > 0) and (Value <= $10FFFF);
    if Result then
      CodePoint := LongWord(Value);
    Exit;
  end;
  if (Length(Text) > Length(DeadPrefix)) and (LowerCase(Copy(Text, 1, Length(DeadPrefix))) = DeadPrefix) then
  begin
    Accent := DeadKeyAccentOf(Copy(Text, Length(DeadPrefix) + 1, Length(Text)));
    if Accent = 0 then
      Exit(False);
    CodePoint := Accent or LayoutDeadKeyFlag;
    Exit(True);
  end;
  Result := SingleCodePointOf(Text, CodePoint);
end;

function LevelText(CodePoint: LongWord): string;
begin
  if CodePoint = 0 then
    Result := '-'
  else if (CodePoint and LayoutDeadKeyFlag) <> 0 then
    Result := DeadPrefix + DeadKeyNameOf(CodePoint and not LayoutDeadKeyFlag)
  else if CodePoint = $20 then
    Result := 'space'
  { A bare '-' is a level with nothing on it, so the hyphen-minus itself is
    written by its code point. }
  else if (CodePoint = $2D) or (CodePoint < $20) or ((CodePoint >= $7F) and (CodePoint <= $A0)) or (CodePoint = $AD) or
          (CodePoint = $202F) or
          ((CodePoint >= $300) and (CodePoint < $370)) or ((CodePoint >= $2000) and (CodePoint <= $200F)) then
    Result := 'U+' + IntToHex(CodePoint, 4)
  else
    Result := Utf8OfCodePoint(CodePoint);
end;

function IsLayoutName(const Name: string): Boolean;
var
  Index: Integer;
begin
  Result := (Length(Name) >= 1) and (Length(Name) <= LayoutNameMaximumLength) and (Name[1] in ['a'..'z']);
  if Result then
    for Index := 1 to Length(Name) do
      if not (Name[Index] in ['a'..'z', '0'..'9', '-', '_']) then
        Exit(False);
end;

{ The words of a line, split at spaces and tabs. }
function WordsOf(const Line: string): TStringArray;
var
  Index: Integer;
  Start: Integer;
begin
  Result := nil;
  Index := 1;
  while Index <= Length(Line) do
  begin
    while (Index <= Length(Line)) and (Line[Index] in [' ', #9]) do
      Inc(Index);
    if Index > Length(Line) then
      Break;
    Start := Index;
    while (Index <= Length(Line)) and not (Line[Index] in [' ', #9]) do
      Inc(Index);
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Copy(Line, Start, Index - Start);
  end;
end;

{ What follows the first word of a line, trimmed. }
function RestOfLine(const Line, FirstWord: string): string;
begin
  Result := Trim(Copy(TrimLeft(Line), Length(FirstWord) + 1, Length(Line)));
end;

function ParseKeyLine(const Words: TStringArray; var Definition: TKeyboardLayoutDefinition;
  out Problem: string): Boolean;
var
  Code: Integer;
  Level: Integer;
  CodePoint: LongWord;
begin
  Result := False;
  if (Length(Words) < 3) or (Length(Words) > 2 + LayoutLevelCount) then
  begin
    Problem := 'a key line is "key NAME" and one to four levels';
    Exit;
  end;
  Code := KeyCodeOfName(Words[1]);
  if Code < 0 then
  begin
    Problem := 'there is no key named ' + Words[1];
    Exit;
  end;
  Definition.Keys[Code].Defined := True;
  FillChar(Definition.Keys[Code].Levels, SizeOf(TLayoutKeyLevels), 0);
  for Level := 0 to Length(Words) - 3 do
  begin
    if not ParseLevelText(Words[Level + 2], CodePoint) then
    begin
      Problem := 'not a character, U+XXXX, space, dead-ACCENT or -: ' + Words[Level + 2];
      Exit;
    end;
    Definition.Keys[Code].Levels[Level] := CodePoint;
  end;
  Result := True;
end;

function ParseComposeLine(const Words: TStringArray; var Definition: TKeyboardLayoutDefinition;
  out Problem: string): Boolean;
var
  Accent: LongWord;
  Base: LongWord;
  Composed: LongWord;
begin
  Result := False;
  if Length(Words) <> 4 then
  begin
    Problem := 'a compose line is "compose dead-ACCENT CHARACTER RESULT"';
    Exit;
  end;
  if not ParseLevelText(Words[1], Accent) or ((Accent and LayoutDeadKeyFlag) = 0) then
  begin
    Problem := 'not a dead key: ' + Words[1];
    Exit;
  end;
  if not ParseLevelText(Words[2], Base) or (Base = 0) or ((Base and LayoutDeadKeyFlag) <> 0) or
     not ParseLevelText(Words[3], Composed) or (Composed = 0) or ((Composed and LayoutDeadKeyFlag) <> 0) then
  begin
    Problem := 'a composition takes two characters';
    Exit;
  end;
  SetLength(Definition.Compositions, Length(Definition.Compositions) + 1);
  Definition.Compositions[High(Definition.Compositions)].Accent := Accent and not LayoutDeadKeyFlag;
  Definition.Compositions[High(Definition.Compositions)].Base := Base;
  Definition.Compositions[High(Definition.Compositions)].Composed := Composed;
  Result := True;
end;

function ParseCapsLine(const Words: TStringArray; var Definition: TKeyboardLayoutDefinition;
  out Problem: string): Boolean;
var
  Code: Integer;
  Choice: string;
begin
  Result := False;
  if Length(Words) <> 3 then
  begin
    Problem := 'a caps line is "caps KEY on|off|altgr"';
    Exit;
  end;
  Code := KeyCodeOfName(Words[1]);
  if Code < 0 then
  begin
    Problem := 'there is no key named ' + Words[1];
    Exit;
  end;
  Choice := LowerCase(Words[2]);
  if Choice = 'on' then
    Definition.Keys[Code].CapsLock := CapsLockOn
  else if Choice = 'off' then
    Definition.Keys[Code].CapsLock := CapsLockOff
  else if Choice = 'altgr' then
    Definition.Keys[Code].CapsLock := CapsLockAltGr
  else
  begin
    Problem := 'caps takes on, off or altgr';
    Exit;
  end;
  Result := True;
end;

function ParseLine(const Line: string; var Definition: TKeyboardLayoutDefinition; out Problem: string): Boolean;
var
  Words: TStringArray;
  Keyword: string;
begin
  Problem := '';
  Words := WordsOf(Line);
  if (Length(Words) = 0) or (Words[0][1] = '#') then
    Exit(True);
  Keyword := LowerCase(Words[0]);
  Result := True;
  if Keyword = 'layout' then
  begin
    if (Length(Words) <> 2) or not IsLayoutName(Words[1]) then
    begin
      Problem := 'a layout''s name is 1 to 15 lower case letters, digits, - and _';
      Exit(False);
    end;
    Definition.Name := Words[1];
  end
  else if Keyword = 'description' then
  begin
    Definition.Description := RestOfLine(Line, Words[0]);
    if Length(Definition.Description) > LayoutDescriptionMaximumLength then
    begin
      Problem := Format('a description is at most %d bytes', [LayoutDescriptionMaximumLength]);
      Exit(False);
    end;
  end
  else if Keyword = 'based-on' then
  begin
    if (Length(Words) <> 2) or not IsLayoutName(Words[1]) then
    begin
      Problem := 'based-on names one layout';
      Exit(False);
    end;
    Definition.BasedOn := Words[1];
  end
  else if Keyword = 'non-latin' then
    Definition.NonLatin := NonLatinYes
  else if Keyword = 'latin' then
    Definition.NonLatin := NonLatinNo
  else if Keyword = 'key' then
    Result := ParseKeyLine(Words, Definition, Problem)
  else if Keyword = 'compose' then
    Result := ParseComposeLine(Words, Definition, Problem)
  else if Keyword = 'caps' then
    Result := ParseCapsLine(Words, Definition, Problem)
  else
  begin
    Problem := 'unknown line: ' + Words[0];
    Result := False;
  end;
end;

function ParseKeyboardLayout(const Text: string; out Definition: TKeyboardLayoutDefinition;
  out Problem: string): Boolean;
var
  Lines: TStringArray;
  Index: Integer;
  LineProblem: string;
begin
  Definition := Default(TKeyboardLayoutDefinition);
  Problem := '';
  Lines := Text.Split([#10]);
  for Index := 0 to High(Lines) do
    if not ParseLine(TrimRight(Lines[Index]), Definition, LineProblem) then
    begin
      Problem := Format('line %d: %s', [Index + 1, LineProblem]);
      Exit(False);
    end;
  if Definition.Name = '' then
  begin
    Problem := 'there is no "layout NAME" line';
    Exit(False);
  end;
  if Definition.Description = '' then
    Definition.Description := Definition.Name;
  Result := True;
end;

end.
