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
  exFAT's up-case table: for every UTF-16 code unit its upper case
  (Unicode's simple mapping, from the runtime's Unicode data; code
  units whose upper case is outside the Basic Multilingual Plane, and
  surrogates, map to themselves). Stored compressed, as exFAT allows:
  a run of code units that map to themselves is $FFFF and the run's
  length. The table's checksum goes in its directory entry.
}
unit Formatting.ExFatUpcase;

{$mode objfpc}{$H+}

interface

type
  TUpcaseTable = array of Word;

{ The compressed table, as stored. }
function BuildCompressedUpcaseTable: TUpcaseTable;
{ exFAT's checksum over the table's bytes. }
function UpcaseTableChecksum(const Table: TUpcaseTable): LongWord;

implementation

uses
  unicodedata;

const
  IdentityRunMarker = $FFFF;
  { Shorter runs of unchanged code units are stored as they are. }
  ShortestIdentityRun = 3;

function UpperOf(CodeUnit: LongWord): Word;
var
  Upper: LongWord;
begin
  Result := Word(CodeUnit);
  if (CodeUnit >= $D800) and (CodeUnit <= $DFFF) then
    Exit;
  Upper := Cardinal(GetProps(Word(CodeUnit))^.SimpleUpperCase);
  if (Upper <> 0) and (Upper <= $FFFF) and (Upper <> IdentityRunMarker) then
    Result := Word(Upper);
end;

function BuildCompressedUpcaseTable: TUpcaseTable;
var
  Count: Integer;
  CodeUnit, RunEnd: LongWord;

  procedure Add(Value: Word);
  begin
    if Count = Length(Result) then
      SetLength(Result, Length(Result) * 2 + 1024);
    Result[Count] := Value;
    Inc(Count);
  end;

begin
  Result := nil;
  Count := 0;
  CodeUnit := 0;
  while CodeUnit <= $FFFF do
  begin
    RunEnd := CodeUnit;
    while (RunEnd <= $FFFF) and (RunEnd - CodeUnit < $FFFF) and (UpperOf(RunEnd) = RunEnd) do
      Inc(RunEnd);
    if RunEnd - CodeUnit >= ShortestIdentityRun then
    begin
      Add(IdentityRunMarker);
      Add(Word(RunEnd - CodeUnit));
      CodeUnit := RunEnd;
    end
    else
    begin
      Add(UpperOf(CodeUnit));
      Inc(CodeUnit);
    end;
  end;
  SetLength(Result, Count);
end;

function UpcaseTableChecksum(const Table: TUpcaseTable): LongWord;
var
  Index: Integer;

  procedure AddByte(Value: Byte);
  begin
    Result := ((Result and 1) shl 31) + (Result shr 1) + Value;
  end;

begin
  Result := 0;
  for Index := 0 to High(Table) do
  begin
    AddByte(Byte(Table[Index]));
    AddByte(Byte(Table[Index] shr 8));
  end;
end;

end.
