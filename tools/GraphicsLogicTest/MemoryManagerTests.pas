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
  The memory manager (Graphics.MemoryManager) with a pretend device:
  64 KiB of VRAM (16 KiB of it mappable) and 128 KiB of GTT; the moves
  are recorded, buffers can be marked busy, and a move can be made to
  fail.
}
unit MemoryManagerTests;

{$mode objfpc}

interface

procedure RunMemoryManagerTests;

implementation

uses
  SysUtils,
  GraphicsTestSupport,
  Graphics.MemoryManager;

const
  KiB = 1024;
  VramBytes = 64 * KiB;
  GttBytes = 128 * KiB;

type
  TTestBuffer = record
    Placed: TPlacedBuffer;
    Busy: Boolean;
    Waited: Boolean;
    Moves: Integer;
  end;
  PTestBuffer = ^TTestBuffer;

var
  FailNextMove: Boolean;
  MoveLog: string;

function TestBufferOf(Buffer: PPlacedBuffer): PTestBuffer;
begin
  Result := PTestBuffer(Buffer^.Owner);
end;

function DomainLetter(Domain: TGraphicsDomain): Char;
begin
  case Domain of
    GraphicsDomainSystem: Result := 'S';
    GraphicsDomainGtt: Result := 'G';
  else
    Result := 'V';
  end;
end;

function MoveTestBuffer(Buffer: PPlacedBuffer; Placed: Boolean; From, ToDomain: TGraphicsDomain;
  Context: Pointer): Boolean;
begin
  if FailNextMove then
  begin
    FailNextMove := False;
    Exit(False);
  end;
  Inc(TestBufferOf(Buffer)^.Moves);
  if Placed then
    MoveLog := MoveLog + DomainLetter(From)
  else
    MoveLog := MoveLog + '-';
  MoveLog := MoveLog + DomainLetter(ToDomain) + ' ';
  Result := True;
end;

function TestBufferIsBusy(Buffer: PPlacedBuffer; Context: Pointer): Boolean;
begin
  Result := TestBufferOf(Buffer)^.Busy;
end;

procedure WaitForTestBuffer(Buffer: PPlacedBuffer; Context: Pointer);
begin
  TestBufferOf(Buffer)^.Waited := True;
  TestBufferOf(Buffer)^.Busy := False;
end;

function Placement(Domain: TGraphicsDomain; Flags: LongWord): TGraphicsPlacement;
begin
  Result.Domain := Domain;
  Result.Flags := Flags;
end;

procedure NewManager(out Manager: TGraphicsMemoryManager);
begin
  InitializeMemoryManager(Manager, @MoveTestBuffer, @TestBufferIsBusy, @WaitForTestBuffer, nil);
  AddMemoryDomain(Manager, GraphicsDomainVram, 0, VramBytes, 16 * KiB);
  AddMemoryDomain(Manager, GraphicsDomainGtt, 0, GttBytes, GttBytes);
  MoveLog := '';
  FailNextMove := False;
end;

procedure NewBuffer(out Buffer: TTestBuffer; Size: QWord; const Placements: array of TGraphicsPlacement);
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  InitializePlacedBuffer(Buffer.Placed, @Buffer, Size, 4 * KiB, Placements);
end;

procedure TestPlacementOrder;
var
  Manager: TGraphicsMemoryManager;
  First: TTestBuffer;
  Second: TTestBuffer;
  Mappable: TTestBuffer;
begin
  NewManager(Manager);
  NewBuffer(First, 32 * KiB, [Placement(GraphicsDomainVram, 0), Placement(GraphicsDomainGtt, 0)]);
  Check(ValidatePlacedBuffer(Manager, @First.Placed), 'a buffer placed');
  Check(First.Placed.Domain = GraphicsDomainVram, 'in its first domain');
  Check(ValidatePlacedBuffer(Manager, @First.Placed), 'validating it again');
  CheckNumber(First.Moves, 1, 'moves of a buffer validated twice');
  NewBuffer(Mappable, 8 * KiB, [Placement(GraphicsDomainVram, PlacementMappable)]);
  Check(ValidatePlacedBuffer(Manager, @Mappable.Placed), 'a mappable buffer placed');
  Check(CurrentRange(@Mappable.Placed)^.Start + 8 * KiB <= 16 * KiB, 'inside the mappable part');
  NewBuffer(Second, 8 * KiB, [Placement(GraphicsDomainVram, PlacementTopDown)]);
  Check(ValidatePlacedBuffer(Manager, @Second.Placed), 'a top-down buffer placed');
  CheckNumber(CurrentRange(@Second.Placed)^.Start, VramBytes - 8 * KiB, 'at the top of VRAM');
  ReleasePlacedBuffer(Manager, @First.Placed);
  ReleasePlacedBuffer(Manager, @Mappable.Placed);
  ReleasePlacedBuffer(Manager, @Second.Placed);
  CheckNumber(Manager.Domains[GraphicsDomainVram].Ranges.UsedBytes, 0, 'VRAM empty again');
  CheckNumber(Manager.Domains[GraphicsDomainVram].Lru.Count, 0, 'its LRU list empty again');
end;

procedure TestEviction;
var
  Manager: TGraphicsMemoryManager;
  Buffers: array[0..3] of TTestBuffer;
  Pinned: TTestBuffer;
  Large: TTestBuffer;
  Extra: TTestBuffer;
  Index: Integer;
begin
  NewManager(Manager);
  for Index := 0 to 3 do
  begin
    NewBuffer(Buffers[Index], 16 * KiB, [Placement(GraphicsDomainVram, 0), Placement(GraphicsDomainGtt, 0)]);
    Check(ValidatePlacedBuffer(Manager, @Buffers[Index].Placed), 'buffer ' + IntToStr(Index) + ' in VRAM');
  end;
  CheckNumber(Manager.Domains[GraphicsDomainVram].Ranges.UsedBytes, VramBytes, 'VRAM full');
  { Used: 0 is now the most recent, 1 the least. }
  TouchPlacedBuffer(Manager, @Buffers[0].Placed);
  Buffers[2].Busy := True;
  NewBuffer(Large, 16 * KiB, [Placement(GraphicsDomainVram, 0)]);
  MoveLog := '';
  Check(ValidatePlacedBuffer(Manager, @Large.Placed), 'room made in full VRAM');
  Check(Buffers[1].Placed.Domain = GraphicsDomainGtt, 'the least recently used went to the GTT');
  Check(Buffers[0].Placed.Domain = GraphicsDomainVram, 'the one used last stayed');
  Check(MoveLog = 'VG -V ', 'moves: ' + MoveLog);
  { Everything busy or pinned but one busy buffer: it is waited for. }
  NewBuffer(Pinned, 16 * KiB, [Placement(GraphicsDomainVram, 0)]);
  PinPlacedBuffer(@Large.Placed);
  Buffers[0].Busy := True;
  Buffers[3].Busy := True;
  Check(ValidatePlacedBuffer(Manager, @Pinned.Placed), 'room made by waiting for a busy buffer');
  Check(Buffers[2].Waited or Buffers[0].Waited or Buffers[3].Waited, 'a busy buffer was waited for');
  Check(Large.Placed.Domain = GraphicsDomainVram, 'the pinned buffer stayed');
  CheckNumber(Manager.Domains[GraphicsDomainVram].Evictions, 2, 'evictions from VRAM');
  { Nothing can go: all pinned. }
  for Index := 0 to 3 do
    if Buffers[Index].Placed.Domain = GraphicsDomainVram then
      PinPlacedBuffer(@Buffers[Index].Placed);
  PinPlacedBuffer(@Pinned.Placed);
  NewBuffer(Extra, 4 * KiB, [Placement(GraphicsDomainVram, 0)]);
  Check(not ValidatePlacedBuffer(Manager, @Extra.Placed), 'no room when everything is pinned');
end;

procedure TestFallbackAndFailure;
var
  Manager: TGraphicsMemoryManager;
  Filler: TTestBuffer;
  Buffer: TTestBuffer;
  Victim: TTestBuffer;
begin
  NewManager(Manager);
  NewBuffer(Filler, VramBytes, [Placement(GraphicsDomainVram, 0)]);
  Check(ValidatePlacedBuffer(Manager, @Filler.Placed), 'VRAM filled');
  PinPlacedBuffer(@Filler.Placed);
  NewBuffer(Buffer, 8 * KiB, [Placement(GraphicsDomainVram, 0), Placement(GraphicsDomainGtt, 0)]);
  Check(ValidatePlacedBuffer(Manager, @Buffer.Placed), 'placed in its second domain');
  Check(Buffer.Placed.Domain = GraphicsDomainGtt, 'the GTT when VRAM is pinned full');
  { A move that fails leaves the buffer where it was. }
  Buffer.Placed.Placements[0] := Placement(GraphicsDomainSystem, 0);
  Buffer.Placed.PlacementCount := 1;
  FailNextMove := True;
  Check(not ValidatePlacedBuffer(Manager, @Buffer.Placed), 'a move that fails');
  Check(Buffer.Placed.Domain = GraphicsDomainGtt, 'still in the GTT after a failed move');
  CheckNumber(Manager.Domains[GraphicsDomainGtt].Ranges.UsedBytes, 8 * KiB, 'its GTT range kept');
  Check(ValidatePlacedBuffer(Manager, @Buffer.Placed), 'the move to system memory');
  CheckNumber(Manager.Domains[GraphicsDomainGtt].Ranges.UsedBytes, 0, 'the GTT range given back');
  { Eviction of a buffer with no other placement goes to system memory. }
  UnpinPlacedBuffer(@Filler.Placed);
  NewBuffer(Victim, 8 * KiB, [Placement(GraphicsDomainVram, 0)]);
  Check(ValidatePlacedBuffer(Manager, @Victim.Placed), 'VRAM-only buffer placed after the filler');
  Check(Filler.Placed.Domain = GraphicsDomainSystem, 'a VRAM-only buffer evicted to system memory');
  Check(EvictMemoryDomain(Manager, GraphicsDomainVram), 'VRAM emptied for suspending');
  CheckNumber(Manager.Domains[GraphicsDomainVram].Ranges.UsedBytes, 0, 'VRAM empty after evicting it');
end;

procedure RunMemoryManagerTests;
begin
  TestPlacementOrder;
  TestEviction;
  TestFallbackAndFailure;
end;

end.
