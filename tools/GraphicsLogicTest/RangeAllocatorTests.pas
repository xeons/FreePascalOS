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
  The range allocator (Graphics.RangeAllocator): fixed cases, then
  thousands of random insertions and removals compared with a model that
  searches unit by unit.
}
unit RangeAllocatorTests;

{$mode objfpc}

interface

procedure RunRangeAllocatorTests;

implementation

uses
  SysUtils,
  GraphicsTestSupport,
  Graphics.RangeAllocator;

procedure TestFixedCases;
var
  Allocator: TRangeAllocator;
  Nodes: array[0..7] of TRangeNode;
  Request: TRangeRequest;
begin
  FillChar(Nodes, SizeOf(Nodes), 0);
  InitializeRangeAllocator(Allocator, $1000, $10000);
  SetRangeRequest(Request, $1000, 0);
  Check(InsertRange(Allocator, @Nodes[0], Request), 'a first range');
  CheckNumber(Nodes[0].Start, $1000, 'the first range starts at the bottom');
  SetRangeRequest(Request, $100, $4000);
  Check(InsertRange(Allocator, @Nodes[1], Request), 'an aligned range');
  CheckNumber(Nodes[1].Start, $4000, 'aligned to 16 KiB');
  SetRangeRequest(Request, $2000, 0);
  Check(InsertRange(Allocator, @Nodes[2], Request), 'a range in the gap below');
  CheckNumber(Nodes[2].Start, $2000, 'first fit takes the gap between');
  SetRangeRequest(Request, $1000, 0);
  Request.TopDown := True;
  Check(InsertRange(Allocator, @Nodes[3], Request), 'a range from the top');
  CheckNumber(Nodes[3].Start, $10000, 'the highest place');
  SetRangeRequest(Request, $800, 0);
  Request.Lowest := $5000;
  Request.Highest := $6000;
  Check(InsertRange(Allocator, @Nodes[4], Request), 'a range in a window');
  CheckNumber(Nodes[4].Start, $5000, 'the window''s bottom');
  SetRangeRequest(Request, $2000, 0);
  Request.Lowest := $5000;
  Request.Highest := $6000;
  Check(not InsertRange(Allocator, @Nodes[5], Request), 'a range larger than its window');
  Check(not ReserveRange(Allocator, @Nodes[5], $4080, $100), 'reserving over a node');
  Check(ReserveRange(Allocator, @Nodes[5], $8000, $1000), 'reserving a free place');
  CheckNumber(Allocator.NodeCount, 6, 'nodes in the allocator');
  RemoveRange(Allocator, @Nodes[2]);
  CheckNumber(LargestFreeRange(Allocator), $7000, 'the largest gap after a removal');
  SetRangeRequest(Request, $20000, 0);
  Check(not InsertRange(Allocator, @Nodes[6], Request), 'a range larger than the allocator');
  RemoveRange(Allocator, @Nodes[0]);
  RemoveRange(Allocator, @Nodes[1]);
  RemoveRange(Allocator, @Nodes[3]);
  RemoveRange(Allocator, @Nodes[4]);
  RemoveRange(Allocator, @Nodes[5]);
  CheckNumber(Allocator.UsedBytes, 0, 'everything given back');
  CheckNumber(LargestFreeRange(Allocator), $10000, 'one gap again');
end;

const
  ModelUnits = 512;
  ModelNodes = 64;

var
  Used: array[0..ModelUnits - 1] of Boolean;

{ The lowest (or highest) aligned place with Size free units in the
  window, as the allocator should find it; -1 if none. }
function ModelPlace(Size, Alignment, Lowest, Highest: LongInt; TopDown: Boolean): LongInt;
var
  Place: LongInt;
  Offset: LongInt;
  Free: Boolean;
begin
  Result := -1;
  Place := Lowest;
  if TopDown then
    Place := ((Highest - Size) div Alignment) * Alignment;
  while (Place >= Lowest) and (Place + Size <= Highest) do
  begin
    if Place mod Alignment = 0 then
    begin
      Free := True;
      for Offset := 0 to Size - 1 do
        if Used[Place + Offset] then
        begin
          Free := False;
          Break;
        end;
      if Free then
        Exit(Place);
    end;
    if TopDown then
      Dec(Place, Alignment)
    else
      Inc(Place);
  end;
end;

procedure TestAgainstModel;
var
  Allocator: TRangeAllocator;
  Nodes: array[0..ModelNodes - 1] of TRangeNode;
  Request: TRangeRequest;
  Round: Integer;
  Index: Integer;
  Size: LongInt;
  Alignment: LongInt;
  Lowest: LongInt;
  Highest: LongInt;
  Expected: LongInt;
  Inserted: Boolean;
  Offset: LongInt;
  Mismatches: Integer;
begin
  RandSeed := 12345;
  FillChar(Nodes, SizeOf(Nodes), 0);
  FillChar(Used, SizeOf(Used), 0);
  InitializeRangeAllocator(Allocator, 0, ModelUnits);
  Mismatches := 0;
  for Round := 1 to 20000 do
  begin
    Index := Random(ModelNodes);
    if Nodes[Index].Allocated then
    begin
      for Offset := 0 to LongInt(Nodes[Index].Size) - 1 do
        Used[Nodes[Index].Start + Offset] := False;
      RemoveRange(Allocator, @Nodes[Index]);
      Continue;
    end;
    Size := 1 + Random(40);
    Alignment := 1 shl Random(5);
    Lowest := 0;
    Highest := ModelUnits;
    if Random(4) = 0 then
    begin
      Lowest := Random(ModelUnits div 2);
      Highest := Lowest + Random(ModelUnits div 2) + 1;
    end;
    SetRangeRequest(Request, Size, Alignment);
    Request.Lowest := Lowest;
    Request.Highest := Highest;
    Request.TopDown := Random(3) = 0;
    Expected := ModelPlace(Size, Alignment, ((Lowest + Alignment - 1) div Alignment) * Alignment, Highest,
      Request.TopDown);
    Inserted := InsertRange(Allocator, @Nodes[Index], Request);
    if Inserted <> (Expected >= 0) or (Inserted and (LongInt(Nodes[Index].Start) <> Expected)) then
    begin
      Inc(Mismatches);
      if Mismatches <= 5 then
        Check(False, Format('round %d: size %d, alignment %d, window %d-%d, top down %s: allocator %s %d, ' +
          'model %d', [Round, Size, Alignment, Lowest, Highest, BoolToStr(Request.TopDown, True),
          BoolToStr(Inserted, True), Nodes[Index].Start, Expected]));
      if Inserted then
        RemoveRange(Allocator, @Nodes[Index]);
      Continue;
    end;
    if Inserted then
      for Offset := 0 to Size - 1 do
        Used[Nodes[Index].Start + Offset] := True;
  end;
  CheckNumber(Mismatches, 0, 'random requests where the allocator and the model disagree');
end;

procedure RunRangeAllocatorTests;
begin
  TestFixedCases;
  TestAgainstModel;
end;

end.
