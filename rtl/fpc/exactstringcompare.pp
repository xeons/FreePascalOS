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
  Exact string comparisons for the Unicode string manager.

  fpwidestring's manager maps case from the Unicode tables; its
  comparisons go through a collation, if one is registered, and
  otherwise through a manager that has none yet when it is installed.
  This unit keeps its case mapping and installs comparisons that never
  collate, as Free Pascal compares on Linux without cwstring:

    CompareStr, StrComp, StrLComp (AnsiStr...)
                        the bytes, so UTF-8 text sorts in code point order
    CompareText, StrIComp, StrLIComp (AnsiStr...)
                        the bytes after upper-casing both strings with the
                        Unicode case mapping: only strings that are the same
                        upper-cased compare equal
    UnicodeString and WideString comparisons
                        the UTF-16 code units; with coIgnoreCase after
                        upper-casing

  Spaces and punctuation count like every other character, so
  'X-Foo' and 'XFoo' differ. Upper-casing is the one fpwidestring gives
  AnsiUpperCase, the simple (one character to one) Unicode mapping:
  'é' and 'É' compare equal ignoring case, but 'ß' has no single
  character upper case and stays 'ß', so 'straße' and 'STRASSE' differ
  (and sort after it: 'ß' is past every ASCII letter).

  SysUtils uses this unit, which uses fpwidestring and UnicodeCaseMapping,
  so the manager is installed, its case mapping mended and its
  comparisons replaced before SysUtils initializes.
}
{$mode objfpc}
{$H+}
unit ExactStringCompare;

interface

{ The comparisons the manager is given, for programs and tests that want
  them directly. Results are below, at or above zero. }
function CompareBytesExact(const S1, S2: AnsiString): PtrInt;
function CompareFoldedExact(const S1, S2: AnsiString): PtrInt;
function CompareUnicodeExact(const S1, S2: UnicodeString; Options: TCompareOptions): PtrInt;

implementation

uses
  { Installed and mended first. }
  fpwidestring, UnicodeCaseMapping;

var
  { The manager with fpwidestring's case mapping as UnicodeCaseMapping
    mended it. }
  CaseMappingManager: TUnicodeStringManager;

{ --- Byte strings ----------------------------------------------------------- }

function CompareByteRanges(First, Second: PAnsiChar; FirstLength, SecondLength: PtrInt): PtrInt;
var
  CommonLength: PtrInt;
  Index: PtrInt;
begin
  CommonLength := FirstLength;
  if SecondLength < CommonLength then
    CommonLength := SecondLength;
  Index := 0;
  while Index < CommonLength do
  begin
    if First[Index] <> Second[Index] then
      Exit(PtrInt(Byte(First[Index])) - PtrInt(Byte(Second[Index])));
    Inc(Index);
  end;
  Result := FirstLength - SecondLength;
end;

function CompareBytesExact(const S1, S2: AnsiString): PtrInt;
begin
  Result := CompareByteRanges(PAnsiChar(S1), PAnsiChar(S2), Length(S1), Length(S2));
end;

function UpperAsciiByte(Value: Byte): Byte; inline;
begin
  if (Value >= Ord('a')) and (Value <= Ord('z')) then
    Result := Value - 32
  else
    Result := Value;
end;

{ ASCII letters are folded here. At the first byte past ASCII in either
  string (a character boundary in both, as everything before it is
  ASCII) the rest of both is upper-cased by the manager and compared:
  the part before upper-cases the same either way, and upper-casing may
  turn a character past ASCII into ASCII letters. (Text that is not
  well formed UTF-8 has only its ASCII letters upper-cased, so
  malformed bytes are compared as they are.) If one string ends first,
  everything before was the same and the other goes on with
  characters, which never upper-case to nothing. }
function CompareFoldedExact(const S1, S2: AnsiString): PtrInt;
var
  CommonLength: PtrInt;
  Index: PtrInt;
  First, Second: Byte;
begin
  CommonLength := Length(S1);
  if Length(S2) < CommonLength then
    CommonLength := Length(S2);
  for Index := 1 to CommonLength do
  begin
    First := Byte(S1[Index]);
    Second := Byte(S2[Index]);
    if (First >= $80) or (Second >= $80) then
      Exit(CompareBytesExact(CaseMappingManager.UpperAnsiStringProc(Copy(S1, Index, MaxInt)),
        CaseMappingManager.UpperAnsiStringProc(Copy(S2, Index, MaxInt))));
    First := UpperAsciiByte(First);
    Second := UpperAsciiByte(Second);
    if First <> Second then
      Exit(PtrInt(First) - PtrInt(Second));
  end;
  Result := Length(S1) - Length(S2);
end;

{ The length of a C string up to its #0, at most Limit; 0 for nil. }
function BoundedLength(Text: PAnsiChar; Limit: PtrUInt): PtrInt;
begin
  Result := 0;
  if Text = nil then
    Exit;
  while (PtrUInt(Result) < Limit) and (Text[Result] <> #0) do
    Inc(Result);
end;

function BoundedString(Text: PAnsiChar; Limit: PtrUInt): AnsiString;
begin
  SetString(Result, Text, BoundedLength(Text, Limit));
end;

function StrCompExact(S1, S2: PChar): PtrInt;
begin
  Result := CompareByteRanges(S1, S2, BoundedLength(S1, High(PtrUInt)), BoundedLength(S2, High(PtrUInt)));
end;

function StrLCompExact(S1, S2: PChar; MaxLen: PtrUInt): PtrInt;
begin
  Result := CompareByteRanges(S1, S2, BoundedLength(S1, MaxLen), BoundedLength(S2, MaxLen));
end;

function StrICompExact(S1, S2: PChar): PtrInt;
begin
  Result := CompareFoldedExact(BoundedString(S1, High(PtrUInt)), BoundedString(S2, High(PtrUInt)));
end;

function StrLICompExact(S1, S2: PChar; MaxLen: PtrUInt): PtrInt;
begin
  Result := CompareFoldedExact(BoundedString(S1, MaxLen), BoundedString(S2, MaxLen));
end;

{ --- UTF-16 strings ---------------------------------------------------------- }

function CompareCodeUnits(First, Second: PUnicodeChar; FirstLength, SecondLength: PtrInt): PtrInt;
var
  CommonLength: PtrInt;
  Index: PtrInt;
begin
  CommonLength := FirstLength;
  if SecondLength < CommonLength then
    CommonLength := SecondLength;
  Index := 0;
  while Index < CommonLength do
  begin
    if First[Index] <> Second[Index] then
      Exit(PtrInt(Ord(First[Index])) - PtrInt(Ord(Second[Index])));
    Inc(Index);
  end;
  Result := FirstLength - SecondLength;
end;

function CompareUnicodeExact(const S1, S2: UnicodeString; Options: TCompareOptions): PtrInt;
var
  First, Second: UnicodeString;
begin
  if coIgnoreCase in Options then
  begin
    First := CaseMappingManager.UpperUnicodeStringProc(S1);
    Second := CaseMappingManager.UpperUnicodeStringProc(S2);
  end
  else
  begin
    First := S1;
    Second := S2;
  end;
  Result := CompareCodeUnits(PUnicodeChar(First), PUnicodeChar(Second), Length(First), Length(Second));
end;

{$ifndef FPC_WIDESTRING_EQUAL_UNICODESTRING}
function CompareWideExact(const S1, S2: WideString; Options: TCompareOptions): PtrInt;
begin
  Result := CompareUnicodeExact(UnicodeString(S1), UnicodeString(S2), Options);
end;
{$endif}

{ --- Installation ------------------------------------------------------------- }

procedure InstallExactComparisons;
var
  Manager: TUnicodeStringManager;
begin
  GetUnicodeStringManager(CaseMappingManager);
  Manager := CaseMappingManager;
  Manager.CompareStrAnsiStringProc := @CompareBytesExact;
  Manager.CompareTextAnsiStringProc := @CompareFoldedExact;
  Manager.StrCompAnsiStringProc := @StrCompExact;
  Manager.StrICompAnsiStringProc := @StrICompExact;
  Manager.StrLCompAnsiStringProc := @StrLCompExact;
  Manager.StrLICompAnsiStringProc := @StrLICompExact;
  Manager.CompareUnicodeStringProc := @CompareUnicodeExact;
{$ifdef FPC_WIDESTRING_EQUAL_UNICODESTRING}
  Manager.CompareWideStringProc := @CompareUnicodeExact;
{$else}
  Manager.CompareWideStringProc := @CompareWideExact;
{$endif}
  SetUnicodeStringManager(Manager);
end;

initialization
  InstallExactComparisons;
end.
