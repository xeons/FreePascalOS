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
  Case mapping of UTF-8 strings for the Unicode string manager.

  fpwidestring (release 3.2.2) upper- and lower-cases a UTF-8 string by
  way of UTF-16 but sizes the result by UnicodeToUtf8's count, which
  includes the terminating #0: AnsiUpperCase('abc') came back as
  'ABC'#0, and AnsiStrUpper and AnsiStrLower, which write the result
  over the C string, failed with a range error on every string. This
  unit gives the manager mappings that keep the length right:

    UpperAnsiString, LowerAnsiString   (AnsiUpperCase, AnsiLowerCase, ...)
        well formed UTF-8 through fpwidestring's UTF-16 case mapping (the
        simple one character to one Unicode mapping); text that is not
        well formed UTF-8 has its ASCII letters mapped and every other
        byte kept, instead of turning malformed sequences into '?'
    StrUpperAnsiString, StrLowerAnsiString   (AnsiStrUpper, AnsiStrLower)
        the same, written over the C string; a mapping that would not
        fit (a few characters take more bytes in the other case) maps
        the string's ASCII letters only

  With another single byte code page than UTF-8, fpwidestring's mappings
  are kept. SysUtils uses this unit, which uses fpwidestring, so the
  manager is installed and mended before SysUtils initializes.
}
{$mode objfpc}
{$H+}
unit UnicodeCaseMapping;

interface

{ True if Text from the byte at Start on is well formed UTF-8: no stray
  continuation bytes, no sequences cut short, overlong or past
  U+10FFFF, no surrogates. }
function IsWellFormedUtf8(const Text: RawByteString; Start: SizeInt = 1): Boolean;

implementation

uses
  fpwidestring;

var
  { fpwidestring's manager as it installed itself. }
  WideStringManagerBefore: TUnicodeStringManager;

function IsWellFormedUtf8(const Text: RawByteString; Start: SizeInt): Boolean;
var
  Index, Count, Extra: SizeInt;
  Lead, Next: Byte;
  CodePoint: LongWord;
begin
  Result := False;
  Index := Start;
  Count := Length(Text);
  while Index <= Count do
  begin
    Lead := Byte(Text[Index]);
    if Lead < $80 then
    begin
      Inc(Index);
      Continue;
    end;
    case Lead of
      $C2..$DF: begin Extra := 1; CodePoint := Lead and $1F; end;
      $E0..$EF: begin Extra := 2; CodePoint := Lead and $0F; end;
      $F0..$F4: begin Extra := 3; CodePoint := Lead and $07; end;
    else
      Exit;
    end;
    if Index + Extra > Count then
      Exit;
    while Extra > 0 do
    begin
      Inc(Index);
      Next := Byte(Text[Index]);
      if (Next and $C0) <> $80 then
        Exit;
      CodePoint := (CodePoint shl 6) or (Next and $3F);
      Dec(Extra);
    end;
    Inc(Index);
    if ((Lead >= $E0) and (CodePoint < $800)) or ((Lead >= $F0) and (CodePoint < $10000)) or
      (CodePoint > $10FFFF) or ((CodePoint >= $D800) and (CodePoint <= $DFFF)) then
      Exit;
  end;
  Result := True;
end;

{ --- Strings -------------------------------------------------------------------- }

function MapAsciiLetters(const Text: AnsiString; ToUpper: Boolean): AnsiString;
var
  Index: SizeInt;
begin
  Result := Text;
  UniqueString(Result);
  for Index := 1 to Length(Result) do
    if ToUpper and (Result[Index] in ['a'..'z']) then
      Result[Index] := Chr(Ord(Result[Index]) - 32)
    else if not ToUpper and (Result[Index] in ['A'..'Z']) then
      Result[Index] := Chr(Ord(Result[Index]) + 32);
end;

function MapCase(const Text: AnsiString; ToUpper: Boolean): AnsiString;
var
  Wide: UnicodeString;
begin
  if Text = '' then
    Exit('');
  if not IsWellFormedUtf8(Text) then
    Exit(MapAsciiLetters(Text, ToUpper));
  Wide := UTF8Decode(Text);
  if ToUpper then
    Wide := WideStringManagerBefore.UpperUnicodeStringProc(Wide)
  else
    Wide := WideStringManagerBefore.LowerUnicodeStringProc(Wide);
  Result := UTF8Encode(Wide);
end;

function UpperUtf8String(const S: AnsiString): AnsiString;
begin
  if DefaultSystemCodePage <> CP_UTF8 then
    Exit(WideStringManagerBefore.UpperAnsiStringProc(S));
  Result := MapCase(S, True);
end;

function LowerUtf8String(const S: AnsiString): AnsiString;
begin
  if DefaultSystemCodePage <> CP_UTF8 then
    Exit(WideStringManagerBefore.LowerAnsiStringProc(S));
  Result := MapCase(S, False);
end;

{ --- C strings, in place --------------------------------------------------------- }

procedure MapCStringInPlace(Text: PChar; ToUpper: Boolean);
var
  Original, Mapped: AnsiString;
begin
  if Text = nil then
    Exit;
  Original := AnsiString(Text);
  Mapped := MapCase(Original, ToUpper);
  if Length(Mapped) > Length(Original) then
    Mapped := MapAsciiLetters(Original, ToUpper);
  if Mapped <> '' then
    Move(Mapped[1], Text^, Length(Mapped));
  Text[Length(Mapped)] := #0;
end;

function StrUpperUtf8(Str: PChar): PChar;
begin
  if DefaultSystemCodePage <> CP_UTF8 then
    Exit(WideStringManagerBefore.StrUpperAnsiStringProc(Str));
  MapCStringInPlace(Str, True);
  Result := Str;
end;

function StrLowerUtf8(Str: PChar): PChar;
begin
  if DefaultSystemCodePage <> CP_UTF8 then
    Exit(WideStringManagerBefore.StrLowerAnsiStringProc(Str));
  MapCStringInPlace(Str, False);
  Result := Str;
end;

{ --- Installation ------------------------------------------------------------------ }

procedure InstallUtf8CaseMapping;
var
  Manager: TUnicodeStringManager;
begin
  GetUnicodeStringManager(WideStringManagerBefore);
  Manager := WideStringManagerBefore;
  Manager.UpperAnsiStringProc := @UpperUtf8String;
  Manager.LowerAnsiStringProc := @LowerUtf8String;
  Manager.StrUpperAnsiStringProc := @StrUpperUtf8;
  Manager.StrLowerAnsiStringProc := @StrLowerUtf8;
  SetUnicodeStringManager(Manager);
end;

initialization
  InstallUtf8CaseMapping;
end.
