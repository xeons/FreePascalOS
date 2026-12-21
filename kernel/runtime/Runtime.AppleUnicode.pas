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
  File names as HFS+ and APFS keep and compare them (the tables are in
  Runtime.AppleUnicodeData, written by scripts/apple-unicode-tables.py).

  HFS+ (TN1150, "Unicode Subtleties"): a name is UTF-16, fully
  decomposed by the note's own table (U+2000-U+2FFF and U+F900-U+FAFF
  are left alone, Hangul syllables become jamos) with combining marks in
  canonical order. HFS+ and case-insensitive HFSX compare names with
  FastUnicodeCompare (its lower case table folds case and makes the
  ignorable characters vanish); case-sensitive HFSX compares the UTF-16
  units as numbers.

  APFS (Apple File System Reference, j_drec_hashed_key_t): a name is
  UTF-8 as given; it is compared, and its directory record hashed, in
  canonical decomposition (case-folded on case-insensitive volumes)
  as UTF-32. The hash is the CRC-32C of that, low 22 bits.
}
unit Runtime.AppleUnicode;

{$mode objfpc}
{$pointermath on}

interface

const
  { The most UTF-16 units of an HFS+ name. }
  MaximumHfsNameUnits = 255;
  { Room for the normalized form of any APFS name (255 bytes of UTF-8;
    no character grows to more than three code points per byte). }
  MaximumApfsNormalizedLength = 768;

{ The HFS+ form of the UTF-8 name Name (Length bytes): decomposed
  UTF-16 into Units (MaximumHfsNameUnits room). A ':' becomes '/', as
  the Mac's POSIX layer stores it. False for malformed UTF-8 or a name
  too long. }
function HfsNameFromUtf8(Name: PChar; Length: LongWord; Units: PWord; out UnitCount: LongWord): Boolean;

{ Orders two HFS+ names: case-insensitively by FastUnicodeCompare (HFS+
  and case-insensitive HFSX), or by their units (case-sensitive HFSX).
  Negative, zero or positive. }
function HfsCompareFolded(First: PWord; FirstCount: LongWord; Second: PWord; SecondCount: LongWord): Integer;
function HfsCompareBinary(First: PWord; FirstCount: LongWord; Second: PWord; SecondCount: LongWord): Integer;

{ The comparable form of the UTF-8 name Name (Length bytes, without a
  terminating zero): code points in canonical decomposition, folded
  when CaseFold. Malformed UTF-8 is taken byte by byte, unchanged.
  False when it does not fit Capacity. }
function ApfsNormalizeName(Name: PByte; Length: LongWord; CaseFold: Boolean; Output: PLongWord;
  Capacity: LongWord; out Count: LongWord): Boolean;

{ The 22-bit hash of a directory record's name (Length bytes, without
  its terminating zero). }
function ApfsNameHash(Name: PByte; Length: LongWord; CaseFold: Boolean): LongWord;

{ Whether two APFS names are the same name: equal after normalizing
  (and folding when CaseFold). }
function ApfsNamesMatch(First: PByte; FirstLength: LongWord; Second: PByte; SecondLength: LongWord;
  CaseFold: Boolean): Boolean;

implementation

uses
  Runtime.Checksums,
  Runtime.AppleUnicodeData;

const
  HangulFirst = $AC00;
  HangulLast = $D7A3;
  HangulLeadFirst = $1100;
  HangulVowelFirst = $1161;
  HangulTrailFirst = $11A7;
  HangulVowelCount = 21;
  HangulTrailCount = 28;
  ReplacementCharacter = $FFFD;
  { The deepest a decomposition nests in the HFS+ table. }
  MaximumDecompositionDepth = 4;

type
  TCodeBuffer = record
    Items: PLongWord;
    Count: LongWord;
    Capacity: LongWord;
    Overflowed: Boolean;
  end;

procedure Push(var Buffer: TCodeBuffer; Code: LongWord); inline;
begin
  if Buffer.Count < Buffer.Capacity then
  begin
    Buffer.Items[Buffer.Count] := Code;
    Inc(Buffer.Count);
  end
  else
    Buffer.Overflowed := True;
end;

{ Decodes one code point at Source[Position], advancing Position. False
  for malformed UTF-8 (overlong forms, surrogates, past U+10FFFF). }
function DecodeNext(Source: PByte; Length: LongWord; var Position: LongWord; out Code: LongWord): Boolean;
var
  Lead: Byte;
  Extra, Index: LongWord;
  Minimum: LongWord;
begin
  Result := False;
  Lead := Source[Position];
  if Lead < $80 then
  begin
    Code := Lead;
    Inc(Position);
    Exit(True);
  end;
  if (Lead and $E0) = $C0 then
  begin
    Code := Lead and $1F;
    Extra := 1;
    Minimum := $80;
  end
  else if (Lead and $F0) = $E0 then
  begin
    Code := Lead and $0F;
    Extra := 2;
    Minimum := $800;
  end
  else if (Lead and $F8) = $F0 then
  begin
    Code := Lead and $07;
    Extra := 3;
    Minimum := $10000;
  end
  else
    Exit;
  if Position + Extra >= Length then
    Exit;
  for Index := 1 to Extra do
  begin
    if (Source[Position + Index] and $C0) <> $80 then
      Exit;
    Code := (Code shl 6) or (Source[Position + Index] and $3F);
  end;
  if (Code < Minimum) or (Code > $10FFFF) or ((Code >= $D800) and (Code <= $DFFF)) then
    Exit;
  Position := Position + Extra + 1;
  Result := True;
end;

{ The mapping of Code in Table (sorted by code point), or -1. }
function FindMapping(const Table: array of TNameMapping; Code: LongWord): Integer;
var
  Lower, Upper, Middle: Integer;
begin
  Lower := 0;
  Upper := High(Table);
  while Lower <= Upper do
  begin
    Middle := (Lower + Upper) div 2;
    if Table[Middle].CodePoint = Code then
      Exit(Middle);
    if Table[Middle].CodePoint < Code then
      Lower := Middle + 1
    else
      Upper := Middle - 1;
  end;
  Result := -1;
end;

function CombiningClass(const Table: array of TClassRange; Code: LongWord): Byte;
var
  Lower, Upper, Middle: Integer;
begin
  Lower := 0;
  Upper := High(Table);
  while Lower <= Upper do
  begin
    Middle := (Lower + Upper) div 2;
    if Code < Table[Middle].First then
      Upper := Middle - 1
    else if Code > Table[Middle].Last then
      Lower := Middle + 1
    else
      Exit(Table[Middle].Value);
  end;
  Result := 0;
end;

procedure PushHangul(var Buffer: TCodeBuffer; Code: LongWord);
var
  Index: LongWord;
begin
  Index := Code - HangulFirst;
  Push(Buffer, HangulLeadFirst + Index div (HangulVowelCount * HangulTrailCount));
  Push(Buffer, HangulVowelFirst + (Index mod (HangulVowelCount * HangulTrailCount)) div HangulTrailCount);
  if Index mod HangulTrailCount <> 0 then
    Push(Buffer, HangulTrailFirst + Index mod HangulTrailCount);
end;

{ Puts each run of combining marks in Buffer in canonical order (a
  stable insertion sort by class; runs are short). }
procedure ReorderMarks(var Buffer: TCodeBuffer; const Classes: array of TClassRange);
var
  Index: Integer;
  Back: LongWord;
  Code: LongWord;
  CodeClass: Byte;
begin
  if Buffer.Count < 2 then
    Exit;
  for Index := 1 to Buffer.Count - 1 do
  begin
    Code := Buffer.Items[Index];
    CodeClass := CombiningClass(Classes, Code);
    if CodeClass = 0 then
      Continue;
    Back := Index;
    while Back > 0 do
    begin
      if CombiningClass(Classes, Buffer.Items[Back - 1]) <= CodeClass then
        Break;
      Buffer.Items[Back] := Buffer.Items[Back - 1];
      Dec(Back);
    end;
    Buffer.Items[Back] := Code;
  end;
end;

{ --- HFS+ -------------------------------------------------------------- }

procedure PushHfsDecomposed(var Buffer: TCodeBuffer; Code: LongWord; Depth: Integer);
var
  Mapping: Integer;
  Index: Integer;
begin
  if (Code >= HangulFirst) and (Code <= HangulLast) then
  begin
    PushHangul(Buffer, Code);
    Exit;
  end;
  Mapping := -1;
  if (Code <= $FFFF) and (Depth < MaximumDecompositionDepth) then
    Mapping := FindMapping(HfsDecompositions, Code);
  if Mapping < 0 then
  begin
    Push(Buffer, Code);
    Exit;
  end;
  for Index := 0 to HfsDecompositions[Mapping].Count - 1 do
    PushHfsDecomposed(Buffer, HfsDecompositionSequence[HfsDecompositions[Mapping].First + Index], Depth + 1);
end;

function HfsNameFromUtf8(Name: PChar; Length: LongWord; Units: PWord; out UnitCount: LongWord): Boolean;
var
  Codes: array[0..MaximumHfsNameUnits * 4 - 1] of LongWord;
  Buffer: TCodeBuffer;
  Position: LongWord;
  Code: LongWord;
  Index: LongInt;
begin
  UnitCount := 0;
  Buffer.Items := @Codes[0];
  Buffer.Count := 0;
  Buffer.Capacity := System.Length(Codes);
  Buffer.Overflowed := False;
  Position := 0;
  while Position < Length do
  begin
    if not DecodeNext(PByte(Name), Length, Position, Code) then
      Exit(False);
    if Code = Ord(':') then
      Code := Ord('/');
    PushHfsDecomposed(Buffer, Code, 0);
    if Buffer.Overflowed then
      Exit(False);
  end;
  ReorderMarks(Buffer, HfsCombiningClasses);
  for Index := 0 to Buffer.Count - 1 do
  begin
    Code := Codes[Index];
    if Code > $FFFF then
    begin
      if UnitCount + 2 > MaximumHfsNameUnits then
        Exit(False);
      Dec(Code, $10000);
      Units[UnitCount] := Word($D800 + (Code shr 10));
      Units[UnitCount + 1] := Word($DC00 + (Code and $3FF));
      Inc(UnitCount, 2);
    end
    else
    begin
      if UnitCount + 1 > MaximumHfsNameUnits then
        Exit(False);
      Units[UnitCount] := Word(Code);
      Inc(UnitCount);
    end;
  end;
  Result := True;
end;

function FoldUnit(UnitValue: Word): Word; inline;
var
  SubTable: Word;
begin
  SubTable := HfsLowerCaseTable[UnitValue shr 8];
  if SubTable <> 0 then
    Result := HfsLowerCaseTable[SubTable + (UnitValue and $FF)]
  else
    Result := UnitValue;
end;

function HfsCompareFolded(First: PWord; FirstCount: LongWord; Second: PWord; SecondCount: LongWord): Integer;
var
  FirstUnit, SecondUnit: Word;
begin
  while True do
  begin
    FirstUnit := 0;
    SecondUnit := 0;
    while (FirstCount > 0) and (FirstUnit = 0) do
    begin
      FirstUnit := FoldUnit(First^);
      Inc(First);
      Dec(FirstCount);
    end;
    while (SecondCount > 0) and (SecondUnit = 0) do
    begin
      SecondUnit := FoldUnit(Second^);
      Inc(Second);
      Dec(SecondCount);
    end;
    if FirstUnit <> SecondUnit then
      Break;
    if FirstUnit = 0 then
      Exit(0);
  end;
  if FirstUnit < SecondUnit then
    Result := -1
  else
    Result := 1;
end;

function HfsCompareBinary(First: PWord; FirstCount: LongWord; Second: PWord; SecondCount: LongWord): Integer;
var
  Index: LongWord;
begin
  Index := 0;
  while (Index < FirstCount) and (Index < SecondCount) do
  begin
    if First[Index] <> Second[Index] then
    begin
      if First[Index] < Second[Index] then
        Exit(-1);
      Exit(1);
    end;
    Inc(Index);
  end;
  if FirstCount < SecondCount then
    Result := -1
  else if FirstCount > SecondCount then
    Result := 1
  else
    Result := 0;
end;

{ --- APFS -------------------------------------------------------------- }

procedure PushApfsCharacter(var Buffer: TCodeBuffer; Code: LongWord; CaseFold: Boolean);
var
  Decomposed: array[0..31] of LongWord;
  DecomposedCount: LongWord;
  Mapping, Fold: Integer;
  Index, FoldIndex: LongInt;
begin
  if (Code >= HangulFirst) and (Code <= HangulLast) then
  begin
    PushHangul(Buffer, Code);
    Exit;
  end;
  Mapping := FindMapping(ApfsDecompositions, Code);
  if Mapping < 0 then
  begin
    Decomposed[0] := Code;
    DecomposedCount := 1;
  end
  else
  begin
    DecomposedCount := ApfsDecompositions[Mapping].Count;
    if DecomposedCount > System.Length(Decomposed) then
      DecomposedCount := System.Length(Decomposed);
    for Index := 0 to LongInt(DecomposedCount) - 1 do
      Decomposed[Index] := ApfsDecompositionSequence[ApfsDecompositions[Mapping].First + Index];
  end;
  for Index := 0 to LongInt(DecomposedCount) - 1 do
  begin
    Fold := -1;
    if CaseFold then
      Fold := FindMapping(ApfsCaseFolds, Decomposed[Index]);
    if Fold < 0 then
      Push(Buffer, Decomposed[Index])
    else
      for FoldIndex := 0 to LongInt(ApfsCaseFolds[Fold].Count) - 1 do
        Push(Buffer, ApfsCaseFoldSequence[ApfsCaseFolds[Fold].First + FoldIndex]);
  end;
end;

function ApfsNormalizeName(Name: PByte; Length: LongWord; CaseFold: Boolean; Output: PLongWord;
  Capacity: LongWord; out Count: LongWord): Boolean;
var
  Buffer: TCodeBuffer;
  Position, Probe: LongWord;
  Code: LongWord;
  Valid: Boolean;
begin
  Buffer.Items := Output;
  Buffer.Count := 0;
  Buffer.Capacity := Capacity;
  Buffer.Overflowed := False;
  { A name that is not well formed is compared as its bytes. }
  Valid := True;
  Probe := 0;
  while Valid and (Probe < Length) do
    Valid := DecodeNext(Name, Length, Probe, Code);
  Position := 0;
  while Position < Length do
  begin
    if Valid then
    begin
      DecodeNext(Name, Length, Position, Code);
      PushApfsCharacter(Buffer, Code, CaseFold);
    end
    else
    begin
      Push(Buffer, Name[Position]);
      Inc(Position);
    end;
    if Buffer.Overflowed then
      Break;
  end;
  if Valid then
    ReorderMarks(Buffer, ApfsCombiningClasses);
  Count := Buffer.Count;
  Result := not Buffer.Overflowed;
end;

function ApfsNameHash(Name: PByte; Length: LongWord; CaseFold: Boolean): LongWord;
var
  Codes: array[0..MaximumApfsNormalizedLength - 1] of LongWord;
  Count: LongWord;
  Index: LongInt;
  Bytes: array[0..3] of Byte;
  Crc: LongWord;
begin
  ApfsNormalizeName(Name, Length, CaseFold, @Codes[0], MaximumApfsNormalizedLength, Count);
  Crc := Crc32InitialValue;
  for Index := 0 to LongInt(Count) - 1 do
  begin
    Bytes[0] := Byte(Codes[Index]);
    Bytes[1] := Byte(Codes[Index] shr 8);
    Bytes[2] := Byte(Codes[Index] shr 16);
    Bytes[3] := Byte(Codes[Index] shr 24);
    Crc := Crc32cUpdate(Crc, @Bytes[0], 4);
  end;
  Result := Crc and $3FFFFF;
end;

function ApfsNamesMatch(First: PByte; FirstLength: LongWord; Second: PByte; SecondLength: LongWord;
  CaseFold: Boolean): Boolean;
var
  FirstCodes, SecondCodes: array[0..MaximumApfsNormalizedLength - 1] of LongWord;
  FirstCount, SecondCount: LongWord;
  Index: LongWord;
begin
  if not ApfsNormalizeName(First, FirstLength, CaseFold, @FirstCodes[0], MaximumApfsNormalizedLength, FirstCount) or
     not ApfsNormalizeName(Second, SecondLength, CaseFold, @SecondCodes[0], MaximumApfsNormalizedLength,
       SecondCount) or (FirstCount <> SecondCount) then
    Exit(False);
  for Index := 1 to FirstCount do
    if FirstCodes[Index - 1] <> SecondCodes[Index - 1] then
      Exit(False);
  Result := True;
end;

end.
