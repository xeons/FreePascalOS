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

{ The address space's binding ranges: searching and the overlaps a new
  binding unbinds. }
unit BindingTests;

{$mode objfpc}

interface

procedure RunBindingTests;

implementation

uses
  Drivers.IntelBindingRanges,
  IntelTestSupport;

type
  { As TIntelBinding: the range first, then more. }
  TRecord = record
    Range: TBindingRange;
    Extra: array[0..1] of Pointer;
  end;

procedure RunBindingTests;
var
  Records: array[0..3] of TRecord;
  Found: Boolean;
  First: LongWord;
  Count: LongWord;
begin
  { [0x10000, +2 pages) [0x20000, +1) [0x30000, +16) [0x50000, +1) }
  Records[0].Range.Start := $10000;
  Records[0].Range.PageCount := 2;
  Records[1].Range.Start := $20000;
  Records[1].Range.PageCount := 1;
  Records[2].Range.Start := $30000;
  Records[2].Range.PageCount := 16;
  Records[3].Range.Start := $50000;
  Records[3].Range.PageCount := 1;
  CheckNumber(SearchBindingRange(@Records[0].Range, 4, SizeOf(TRecord), $30000, Found), 2, 'a start found');
  Check(Found, 'found');
  CheckNumber(SearchBindingRange(@Records[0].Range, 4, SizeOf(TRecord), $40000, Found), 3, 'where a start would go');
  Check(not Found, 'not found');
  CheckNumber(SearchBindingRange(@Records[0].Range, 0, SizeOf(TRecord), $40000, Found), 0, 'an empty space');
  FindOverlappingRanges(@Records[0].Range, 4, SizeOf(TRecord), $11000, 1, First, Count);
  Check((First = 0) and (Count = 1), 'a range inside the first binding overlaps it');
  FindOverlappingRanges(@Records[0].Range, 4, SizeOf(TRecord), $12000, 14, First, Count);
  Check((First = 1) and (Count = 0), 'a range in a hole overlaps nothing');
  FindOverlappingRanges(@Records[0].Range, 4, SizeOf(TRecord), $1F000, $12, First, Count);
  Check((First = 1) and (Count = 2), 'a range across two bindings');
  FindOverlappingRanges(@Records[0].Range, 4, SizeOf(TRecord), $3F000, 1, First, Count);
  Check((First = 2) and (Count = 1), 'the last page of a long binding');
  FindOverlappingRanges(@Records[0].Range, 4, SizeOf(TRecord), $40000, 16, First, Count);
  Check((First = 3) and (Count = 0), 'just after a binding''s end, before the next');
  FindOverlappingRanges(@Records[0].Range, 4, SizeOf(TRecord), $0, $100, First, Count);
  Check((First = 0) and (Count = 4), 'a range over all of them');
end;

end.
