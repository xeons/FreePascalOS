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
  The ranges an address space's bindings cover (Drivers.IntelVmBindings),
  kept sorted by start and never overlapping: where a start is or would
  go, and which bindings a new range overlaps (those are unbound before
  it is bound). Pure: tested on the host.
}
unit Drivers.IntelBindingRanges;

{$mode objfpc}

interface

type
  TBindingRange = record
    Start: QWord;
    PageCount: QWord;
  end;
  PBindingRange = ^TBindingRange;

{ The index of the range starting at Start among Count ranges (sorted),
  or where it would go; Found says which. Stride: bytes from one range's
  record to the next (the ranges may sit inside larger records). }
function SearchBindingRange(First: PBindingRange; Count: LongWord; Stride: QWord; Start: QWord;
  out Found: Boolean): LongWord;
{ The ranges [OverlapFirst, OverlapFirst + OverlapCount) that overlap
  PageCount pages at Start (byte addresses, 4 KiB pages). }
procedure FindOverlappingRanges(First: PBindingRange; Count: LongWord; Stride: QWord; Start, PageCount: QWord;
  out OverlapFirst, OverlapCount: LongWord);

implementation

const
  PageBytes = 4096;

function RangeAt(First: PBindingRange; Stride: QWord; Index: LongWord): PBindingRange;
begin
  Result := PBindingRange(PByte(First) + QWord(Index) * Stride);
end;

function SearchBindingRange(First: PBindingRange; Count: LongWord; Stride: QWord; Start: QWord;
  out Found: Boolean): LongWord;
var
  Low: LongWord;
  High: LongWord;
  Middle: LongWord;
begin
  Low := 0;
  High := Count;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if RangeAt(First, Stride, Middle)^.Start < Start then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Found := (Low < Count) and (RangeAt(First, Stride, Low)^.Start = Start);
  Result := Low;
end;

procedure FindOverlappingRanges(First: PBindingRange; Count: LongWord; Stride: QWord; Start, PageCount: QWord;
  out OverlapFirst, OverlapCount: LongWord);
var
  Index: LongWord;
  Found: Boolean;
  Finish: QWord;
  Range: PBindingRange;
begin
  Finish := Start + PageCount * PageBytes;
  Index := SearchBindingRange(First, Count, Stride, Start, Found);
  { The one before may reach into the new range. }
  if Index > 0 then
  begin
    Range := RangeAt(First, Stride, Index - 1);
    if Range^.Start + Range^.PageCount * PageBytes > Start then
      Dec(Index);
  end;
  OverlapFirst := Index;
  OverlapCount := 0;
  while Index < Count do
  begin
    Range := RangeAt(First, Stride, Index);
    if Range^.Start >= Finish then
      Break;
    Inc(OverlapCount);
    Inc(Index);
  end;
end;

end.
