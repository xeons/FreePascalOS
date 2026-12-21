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
  The Encoding Standard's multi-byte indexes (tables generated from
  data/multi-byte-indexes.txt): "index code point" for a pointer, and
  "index pointer" for a code point through sorted reverse tables built
  the first time an encoder asks (the decoders never need them).
}
unit Web.Encoding.MultiByteIndexes;

{$mode objfpc}
{$H+}

interface

{$I Web.Encoding.MultiByteTables.inc}

type
  { The reverse tables: which index, and which of its pointers count. }
  TReverseIndexKind = (
    ReverseJis0208,          { EUC-JP and ISO-2022-JP }
    ReverseJis0208ShiftJis,  { index Shift_JIS pointer: 8272 to 8835 left out }
    ReverseEucKr,
    ReverseGb18030,
    ReverseBig5              { index Big5 pointer: pointers below 5024 left out }
  );

const
  NoPointer = High(LongWord);

{ The code point of Pointer in an index, or 0 when it has none. }
function Jis0208CodePoint(Pointer: LongWord): LongWord; inline;
function Jis0212CodePoint(Pointer: LongWord): LongWord; inline;
function EucKrCodePoint(Pointer: LongWord): LongWord; inline;
function Gb18030CodePoint(Pointer: LongWord): LongWord; inline;
function Big5CodePoint(Pointer: LongWord): LongWord; inline;
{ Index gb18030 ranges code point: 0 for a pointer outside the ranges. }
function Gb18030RangesCodePoint(Pointer: LongWord): LongWord;
{ Index gb18030 ranges pointer (code points the index does not have). }
function Gb18030RangesPointer(CodePoint: LongWord): LongWord;
{ The first pointer of CodePoint in the reverse table (the last one when
  Last), or NoPointer. }
function IndexPointer(Kind: TReverseIndexKind; CodePoint: LongWord; Last: Boolean = False): LongWord;

implementation

type
  TReverseTable = array of QWord;  { CodePoint shl 24 or Pointer, sorted }

var
  ReverseTables: array[TReverseIndexKind] of TReverseTable;
  ReverseTablesLock: TRTLCriticalSection;

function Jis0208CodePoint(Pointer: LongWord): LongWord;
begin
  if Pointer < IndexJis0208Length then
    Result := IndexJis0208[Pointer]
  else
    Result := 0;
end;

function Jis0212CodePoint(Pointer: LongWord): LongWord;
begin
  if Pointer < IndexJis0212Length then
    Result := IndexJis0212[Pointer]
  else
    Result := 0;
end;

function EucKrCodePoint(Pointer: LongWord): LongWord;
begin
  if Pointer < IndexEucKrLength then
    Result := IndexEucKr[Pointer]
  else
    Result := 0;
end;

function Gb18030CodePoint(Pointer: LongWord): LongWord;
begin
  if Pointer < IndexGb18030Length then
    Result := IndexGb18030[Pointer]
  else
    Result := 0;
end;

function Big5CodePoint(Pointer: LongWord): LongWord;
begin
  if Pointer < IndexBig5Length then
    Result := IndexBig5[Pointer]
  else
    Result := 0;
end;

function Gb18030RangesCodePoint(Pointer: LongWord): LongWord;
var
  Low, High, Middle: Integer;
begin
  if ((Pointer > 39419) and (Pointer < 189000)) or (Pointer > 1237575) then
    Exit(0);
  if Pointer = 7457 then
    Exit($E7C7);
  { The last range whose pointer is at most Pointer. }
  Low := 0;
  High := IndexGb18030RangeCount - 1;
  while Low < High do
  begin
    Middle := (Low + High + 1) div 2;
    if IndexGb18030RangePointers[Middle] <= Pointer then
      Low := Middle
    else
      High := Middle - 1;
  end;
  Result := IndexGb18030RangeCodePoints[Low] + Pointer - IndexGb18030RangePointers[Low];
end;

function Gb18030RangesPointer(CodePoint: LongWord): LongWord;
var
  Low, High, Middle: Integer;
begin
  if CodePoint = $E7C7 then
    Exit(7457);
  Low := 0;
  High := IndexGb18030RangeCount - 1;
  while Low < High do
  begin
    Middle := (Low + High + 1) div 2;
    if IndexGb18030RangeCodePoints[Middle] <= CodePoint then
      Low := Middle
    else
      High := Middle - 1;
  end;
  Result := IndexGb18030RangePointers[Low] + CodePoint - IndexGb18030RangeCodePoints[Low];
end;

procedure SortKeys(var Keys: TReverseTable);
var
  Start, Finish, Root, Child: SizeInt;
  Swap: QWord;
begin
  { Heap sort: the tables have up to 24000 entries, sorted once. }
  Start := Length(Keys) div 2 - 1;
  Finish := Length(Keys) - 1;
  while Finish > 0 do
  begin
    if Start >= 0 then
    begin
      Root := Start;
      Dec(Start);
    end
    else
    begin
      Swap := Keys[0];
      Keys[0] := Keys[Finish];
      Keys[Finish] := Swap;
      Dec(Finish);
      Root := 0;
    end;
    while True do
    begin
      Child := Root * 2 + 1;
      if Child > Finish then
        Break;
      if (Child < Finish) and (Keys[Child + 1] > Keys[Child]) then
        Inc(Child);
      if Keys[Root] >= Keys[Child] then
        Break;
      Swap := Keys[Root];
      Keys[Root] := Keys[Child];
      Keys[Child] := Swap;
      Root := Child;
    end;
  end;
end;

function ReverseCodePoint(Kind: TReverseIndexKind; Pointer: LongWord): LongWord;
begin
  case Kind of
    ReverseJis0208:
      Result := IndexJis0208[Pointer];
    ReverseJis0208ShiftJis:
      if (Pointer >= 8272) and (Pointer <= 8835) then
        Result := 0
      else
        Result := IndexJis0208[Pointer];
    ReverseEucKr:
      Result := IndexEucKr[Pointer];
    ReverseGb18030:
      Result := IndexGb18030[Pointer];
  else
    if Pointer < (($A1 - $81) * 157) then
      Result := 0
    else
      Result := IndexBig5[Pointer];
  end;
end;

function BuildReverseTable(Kind: TReverseIndexKind): TReverseTable;
var
  Pointer: Integer;
  IndexLength, Count, CodePoint: LongWord;
begin
  case Kind of
    ReverseJis0208, ReverseJis0208ShiftJis: IndexLength := IndexJis0208Length;
    ReverseEucKr: IndexLength := IndexEucKrLength;
    ReverseGb18030: IndexLength := IndexGb18030Length;
  else
    IndexLength := IndexBig5Length;
  end;
  Result := nil;
  SetLength(Result, IndexLength);
  Count := 0;
  for Pointer := 0 to IndexLength - 1 do
  begin
    CodePoint := ReverseCodePoint(Kind, Pointer);
    if CodePoint <> 0 then
    begin
      Result[Count] := (QWord(CodePoint) shl 24) or Pointer;
      Inc(Count);
    end;
  end;
  SetLength(Result, Count);
  SortKeys(Result);
end;

function ReverseTable(Kind: TReverseIndexKind): TReverseTable;
begin
  EnterCriticalSection(ReverseTablesLock);
  try
    if ReverseTables[Kind] = nil then
      ReverseTables[Kind] := BuildReverseTable(Kind);
    Result := ReverseTables[Kind];
  finally
    LeaveCriticalSection(ReverseTablesLock);
  end;
end;

function IndexPointer(Kind: TReverseIndexKind; CodePoint: LongWord; Last: Boolean): LongWord;
var
  Table: TReverseTable;
  Low, High, Middle: SizeInt;
  Key: QWord;
begin
  Table := ReverseTable(Kind);
  Key := QWord(CodePoint) shl 24;
  { The first entry not below Key. }
  Low := 0;
  High := Length(Table);
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if Table[Middle] < Key then
      Low := Middle + 1
    else
      High := Middle;
  end;
  if (Low >= Length(Table)) or ((Table[Low] shr 24) <> CodePoint) then
    Exit(NoPointer);
  if Last then
    while (Low + 1 < Length(Table)) and ((Table[Low + 1] shr 24) = CodePoint) do
      Inc(Low);
  Result := LongWord(Table[Low] and $FFFFFF);
end;

initialization
  InitCriticalSection(ReverseTablesLock);

finalization
  DoneCriticalSection(ReverseTablesLock);

end.
