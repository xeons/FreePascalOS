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
  Where a GPU's buffers live, and moving them (what TTM does in Linux;
  docs/Graphics.md, "Backing and placements").

  A device has up to three memory domains: system memory (ordinary
  pages the GPU cannot reach until they are bound; never full), the GTT
  (system pages the GPU reaches through its translation table: an
  aperture of addresses, a range allocator) and VRAM (the card's own
  memory, a range allocator over it). A buffer has a placement list:
  the domains it may live in, best first. Placing it tries them in turn,
  first without evicting anything, then making room: a domain's least
  recently used buffers are evicted - never a pinned one, and a busy one
  (its GPU work not done) only when nothing idle is left, after waiting
  for it - each moved on to the next domain of its own placement list
  that has room, else to system memory.

  A buffer has two range nodes: the one it has and a spare that a move
  takes in the new domain, so the old range stays valid while the
  driver copies (the Move routine: copy the contents, change the GPU's
  tables); the manager decides where. The caller holds the device's
  buffer lock around every routine here. Pure logic, tested on the host
  (tools/GraphicsLogicTest).
}
unit Graphics.MemoryManager;

{$mode objfpc}

interface

uses
  Graphics.RangeAllocator;

const
  MaximumPlacements = 4;

  { Placement flags. }
  { One contiguous range of pages (scanout on hardware that cannot scan
    out of scattered pages; VRAM ranges always are). }
  PlacementContiguous = 1;
  { The part of VRAM the processor can reach through the BAR. }
  PlacementMappable = 2;
  { From the top of the domain (keeps the bottom for what must be
    mappable). }
  PlacementTopDown = 4;

type
  TGraphicsDomain = (GraphicsDomainSystem, GraphicsDomainGtt, GraphicsDomainVram);

  TGraphicsPlacement = record
    Domain: TGraphicsDomain;
    Flags: LongWord;
  end;

  PPlacedBuffer = ^TPlacedBuffer;

  { A domain's least recently used order. }
  TEvictionList = record
    First: PPlacedBuffer;
    Last: PPlacedBuffer;
    Count: QWord;
  end;

  PGraphicsMemoryDomain = ^TGraphicsMemoryDomain;
  TGraphicsMemoryDomain = record
    Present: Boolean;
    Ranges: TRangeAllocator;
    { VRAM: the end of the processor-visible part. }
    MappableEnd: QWord;
    Lru: TEvictionList;
    Evictions: QWord;
  end;

  { The manager's part of a buffer object (kept inside it). }
  TPlacedBuffer = record
    Size: QWord;
    Alignment: QWord;
    Placements: array[0..MaximumPlacements - 1] of TGraphicsPlacement;
    PlacementCount: LongInt;
    { Where it is (valid while Placed). }
    Domain: TGraphicsDomain;
    Placed: Boolean;
    RangeNodes: array[0..1] of TRangeNode;
    RangeIndex: LongInt;
    PinCount: LongWord;
    LruPrevious: PPlacedBuffer;
    LruNext: PPlacedBuffer;
    OnLru: Boolean;
    { The buffer object this is part of. }
    Owner: Pointer;
  end;

  { Moves Buffer's contents from From (nothing to move when Placed is
    False) to ToDomain, whose range is already CurrentRange for GTT and
    VRAM (the old one PreviousRange). False if it could not. }
  TMoveBufferRoutine = function(Buffer: PPlacedBuffer; Placed: Boolean; From, ToDomain: TGraphicsDomain;
    Context: Pointer): Boolean;
  { Whether the GPU still uses Buffer; WaitIdle waits until it does not. }
  TBufferBusyRoutine = function(Buffer: PPlacedBuffer; Context: Pointer): Boolean;
  TBufferWaitRoutine = procedure(Buffer: PPlacedBuffer; Context: Pointer);

  TGraphicsMemoryManager = record
    Domains: array[TGraphicsDomain] of TGraphicsMemoryDomain;
    Move: TMoveBufferRoutine;
    IsBusy: TBufferBusyRoutine;
    WaitIdle: TBufferWaitRoutine;
    Context: Pointer;
  end;

procedure InitializeMemoryManager(out Manager: TGraphicsMemoryManager; Move: TMoveBufferRoutine;
  IsBusy: TBufferBusyRoutine; WaitIdle: TBufferWaitRoutine; Context: Pointer);
{ Gives the manager a GTT aperture or VRAM of Size bytes from Start
  (MappableBytes of VRAM reachable by the processor). }
procedure AddMemoryDomain(var Manager: TGraphicsMemoryManager; Domain: TGraphicsDomain; Start, Size,
  MappableBytes: QWord);

{ A buffer of Size bytes with the placements given (best first). }
procedure InitializePlacedBuffer(out Buffer: TPlacedBuffer; Owner: Pointer; Size, Alignment: QWord;
  const Placements: array of TGraphicsPlacement);
{ The range a buffer has in its GTT or VRAM domain; during a move the
  range it moves to, and PreviousRange the one it leaves. }
function CurrentRange(Buffer: PPlacedBuffer): PRangeNode;
function PreviousRange(Buffer: PPlacedBuffer): PRangeNode;
{ Puts the buffer in the best domain of its list that has, or can be
  given, room; a buffer already in one of its domains stays. False if
  none can (the buffer stays where it was). }
function ValidatePlacedBuffer(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer): Boolean;
{ Takes it out of its domain (when it is destroyed). }
procedure ReleasePlacedBuffer(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer);
{ The GPU used it: it becomes the most recently used of its domain. }
procedure TouchPlacedBuffer(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer);
procedure PinPlacedBuffer(Buffer: PPlacedBuffer);
procedure UnpinPlacedBuffer(Buffer: PPlacedBuffer);
{ Moves every unpinned buffer of Domain to system memory, waiting for
  busy ones (VRAM before suspending); False if some could not go. }
function EvictMemoryDomain(var Manager: TGraphicsMemoryManager; Domain: TGraphicsDomain): Boolean;

implementation

uses
  Runtime.Memory;

procedure InitializeMemoryManager(out Manager: TGraphicsMemoryManager; Move: TMoveBufferRoutine;
  IsBusy: TBufferBusyRoutine; WaitIdle: TBufferWaitRoutine; Context: Pointer);
var
  Domain: TGraphicsDomain;
begin
  for Domain := Low(TGraphicsDomain) to High(TGraphicsDomain) do
  begin
    ZeroMemory(@Manager.Domains[Domain], SizeOf(TGraphicsMemoryDomain));
    InitializeRangeAllocator(Manager.Domains[Domain].Ranges, 0, 0);
  end;
  Manager.Domains[GraphicsDomainSystem].Present := True;
  Manager.Move := Move;
  Manager.IsBusy := IsBusy;
  Manager.WaitIdle := WaitIdle;
  Manager.Context := Context;
end;

procedure AddMemoryDomain(var Manager: TGraphicsMemoryManager; Domain: TGraphicsDomain; Start, Size,
  MappableBytes: QWord);
begin
  if Domain = GraphicsDomainSystem then
    Exit;
  InitializeRangeAllocator(Manager.Domains[Domain].Ranges, Start, Size);
  Manager.Domains[Domain].MappableEnd := Start + MappableBytes;
  Manager.Domains[Domain].Present := Size > 0;
end;

procedure InitializePlacedBuffer(out Buffer: TPlacedBuffer; Owner: Pointer; Size, Alignment: QWord;
  const Placements: array of TGraphicsPlacement);
var
  Index: LongInt;
begin
  ZeroMemory(@Buffer, SizeOf(Buffer));
  Buffer.Owner := Owner;
  Buffer.Size := Size;
  Buffer.Alignment := Alignment;
  for Index := 0 to High(Placements) do
    if Index < MaximumPlacements then
    begin
      Buffer.Placements[Index] := Placements[Index];
      Inc(Buffer.PlacementCount);
    end;
end;

function CurrentRange(Buffer: PPlacedBuffer): PRangeNode;
begin
  Result := @Buffer^.RangeNodes[Buffer^.RangeIndex];
end;

function PreviousRange(Buffer: PPlacedBuffer): PRangeNode;
begin
  Result := @Buffer^.RangeNodes[1 - Buffer^.RangeIndex];
end;

{ --- The least recently used order -------------------------------------- }

procedure AddToLru(var List: TEvictionList; Buffer: PPlacedBuffer);
begin
  Buffer^.LruNext := nil;
  Buffer^.LruPrevious := List.Last;
  if List.Last = nil then
    List.First := Buffer
  else
    List.Last^.LruNext := Buffer;
  List.Last := Buffer;
  Buffer^.OnLru := True;
  Inc(List.Count);
end;

procedure RemoveFromLru(var List: TEvictionList; Buffer: PPlacedBuffer);
begin
  if not Buffer^.OnLru then
    Exit;
  if Buffer^.LruPrevious = nil then
    List.First := Buffer^.LruNext
  else
    Buffer^.LruPrevious^.LruNext := Buffer^.LruNext;
  if Buffer^.LruNext = nil then
    List.Last := Buffer^.LruPrevious
  else
    Buffer^.LruNext^.LruPrevious := Buffer^.LruPrevious;
  Buffer^.LruPrevious := nil;
  Buffer^.LruNext := nil;
  Buffer^.OnLru := False;
  Dec(List.Count);
end;

procedure TouchPlacedBuffer(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer);
begin
  if not Buffer^.Placed then
    Exit;
  RemoveFromLru(Manager.Domains[Buffer^.Domain].Lru, Buffer);
  AddToLru(Manager.Domains[Buffer^.Domain].Lru, Buffer);
end;

procedure PinPlacedBuffer(Buffer: PPlacedBuffer);
begin
  Inc(Buffer^.PinCount);
end;

procedure UnpinPlacedBuffer(Buffer: PPlacedBuffer);
begin
  if Buffer^.PinCount > 0 then
    Dec(Buffer^.PinCount);
end;

{ --- Ranges and moves ----------------------------------------------------------- }

function PlacementRequest(const Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer;
  const Placement: TGraphicsPlacement): TRangeRequest;
begin
  SetRangeRequest(Result, Buffer^.Size, Buffer^.Alignment);
  Result.TopDown := (Placement.Flags and PlacementTopDown) <> 0;
  if (Placement.Flags and PlacementMappable) <> 0 then
    Result.Highest := Manager.Domains[Placement.Domain].MappableEnd;
end;

{ A range of Placement's domain for Buffer, in its spare node; no
  eviction. }
function TakeRange(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer;
  const Placement: TGraphicsPlacement): Boolean;
begin
  if Placement.Domain = GraphicsDomainSystem then
    Exit(True);
  Result := InsertRange(Manager.Domains[Placement.Domain].Ranges, PreviousRange(Buffer),
    PlacementRequest(Manager, Buffer, Placement));
end;

{ Moves Buffer to Domain, whose range its spare node holds (GTT, VRAM);
  then the old range goes. On failure the new range goes and the buffer
  stays as it was. }
function MoveTo(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer; Domain: TGraphicsDomain): Boolean;
var
  OldDomain: TGraphicsDomain;
  WasPlaced: Boolean;
begin
  OldDomain := Buffer^.Domain;
  WasPlaced := Buffer^.Placed;
  if WasPlaced then
    RemoveFromLru(Manager.Domains[OldDomain].Lru, Buffer);
  Buffer^.RangeIndex := 1 - Buffer^.RangeIndex;
  Result := Manager.Move(Buffer, WasPlaced, OldDomain, Domain, Manager.Context);
  if not Result then
  begin
    if Domain <> GraphicsDomainSystem then
      RemoveRange(Manager.Domains[Domain].Ranges, CurrentRange(Buffer));
    Buffer^.RangeIndex := 1 - Buffer^.RangeIndex;
    if WasPlaced then
      AddToLru(Manager.Domains[OldDomain].Lru, Buffer);
    Exit;
  end;
  if WasPlaced and (OldDomain <> GraphicsDomainSystem) then
    RemoveRange(Manager.Domains[OldDomain].Ranges, PreviousRange(Buffer));
  Buffer^.Domain := Domain;
  Buffer^.Placed := True;
  AddToLru(Manager.Domains[Domain].Lru, Buffer);
end;

{ --- Eviction ------------------------------------------------------------------ }

{ The least recently used buffer of Domain that may go: unpinned, not
  Keep, and idle unless AllowBusy. }
function ChooseVictim(var Manager: TGraphicsMemoryManager; Domain: TGraphicsDomain; Keep: PPlacedBuffer;
  AllowBusy: Boolean): PPlacedBuffer;
begin
  Result := Manager.Domains[Domain].Lru.First;
  while Result <> nil do
  begin
    if (Result <> Keep) and (Result^.PinCount = 0) and
       (AllowBusy or not Manager.IsBusy(Result, Manager.Context)) then
      Exit;
    Result := Result^.LruNext;
  end;
end;

{ Moves Victim out of Domain: to the next domain of its own list that
  has room without evicting, else to system memory. }
function Evict(var Manager: TGraphicsMemoryManager; Victim: PPlacedBuffer; Domain: TGraphicsDomain): Boolean;
var
  Index: LongInt;
  Seen: Boolean;
  Target: TGraphicsPlacement;
begin
  Seen := False;
  for Index := 0 to Victim^.PlacementCount - 1 do
  begin
    Target := Victim^.Placements[Index];
    if Target.Domain = Domain then
    begin
      Seen := True;
      Continue;
    end;
    if Seen and Manager.Domains[Target.Domain].Present and TakeRange(Manager, Victim, Target) and
       MoveTo(Manager, Victim, Target.Domain) then
    begin
      Inc(Manager.Domains[Domain].Evictions);
      Exit(True);
    end;
  end;
  Result := MoveTo(Manager, Victim, GraphicsDomainSystem);
  if Result then
    Inc(Manager.Domains[Domain].Evictions);
end;

{ A range for Buffer in Placement's domain, evicting until it fits. }
function MakeRoom(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer;
  const Placement: TGraphicsPlacement): Boolean;
var
  Victim: PPlacedBuffer;
begin
  while True do
  begin
    if TakeRange(Manager, Buffer, Placement) then
      Exit(True);
    Victim := ChooseVictim(Manager, Placement.Domain, Buffer, False);
    if Victim = nil then
    begin
      Victim := ChooseVictim(Manager, Placement.Domain, Buffer, True);
      if Victim = nil then
        Exit(False);
      Manager.WaitIdle(Victim, Manager.Context);
    end;
    if not Evict(Manager, Victim, Placement.Domain) then
      Exit(False);
  end;
end;

function IsInPlacement(const Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer): Boolean;
var
  Index: LongInt;
  Placement: TGraphicsPlacement;
begin
  if not Buffer^.Placed then
    Exit(False);
  for Index := 0 to Buffer^.PlacementCount - 1 do
  begin
    Placement := Buffer^.Placements[Index];
    if Placement.Domain <> Buffer^.Domain then
      Continue;
    if ((Placement.Flags and PlacementMappable) <> 0) and
       (CurrentRange(Buffer)^.Start + Buffer^.Size > Manager.Domains[Placement.Domain].MappableEnd) then
      Continue;
    Exit(True);
  end;
  Result := False;
end;

function ValidatePlacedBuffer(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer): Boolean;
var
  Index: LongInt;
  Pass: LongInt;
  Placement: TGraphicsPlacement;
  HaveRange: Boolean;
  HadRoom: array[0..MaximumPlacements - 1] of Boolean;
begin
  if IsInPlacement(Manager, Buffer) then
    Exit(True);
  if Buffer^.PinCount > 0 then
    Exit(False);
  { First every placement without evicting anything, then with (where
    there was no room: a domain that had room failed for another
    reason). }
  for Pass := 0 to 1 do
    for Index := 0 to Buffer^.PlacementCount - 1 do
    begin
      Placement := Buffer^.Placements[Index];
      if not Manager.Domains[Placement.Domain].Present then
        Continue;
      if Pass = 0 then
      begin
        HaveRange := TakeRange(Manager, Buffer, Placement);
        HadRoom[Index] := HaveRange;
      end
      else if HadRoom[Index] then
        Continue
      else
        HaveRange := MakeRoom(Manager, Buffer, Placement);
      if HaveRange and MoveTo(Manager, Buffer, Placement.Domain) then
        Exit(True);
    end;
  Result := False;
end;

procedure ReleasePlacedBuffer(var Manager: TGraphicsMemoryManager; Buffer: PPlacedBuffer);
begin
  if not Buffer^.Placed then
    Exit;
  RemoveFromLru(Manager.Domains[Buffer^.Domain].Lru, Buffer);
  if Buffer^.Domain <> GraphicsDomainSystem then
    RemoveRange(Manager.Domains[Buffer^.Domain].Ranges, CurrentRange(Buffer));
  Buffer^.Placed := False;
end;

function EvictMemoryDomain(var Manager: TGraphicsMemoryManager; Domain: TGraphicsDomain): Boolean;
var
  Victim: PPlacedBuffer;
begin
  Result := True;
  if Domain = GraphicsDomainSystem then
    Exit;
  while True do
  begin
    Victim := ChooseVictim(Manager, Domain, nil, True);
    if Victim = nil then
      Break;
    Manager.WaitIdle(Victim, Manager.Context);
    if not MoveTo(Manager, Victim, GraphicsDomainSystem) then
      Exit(False);
  end;
end;

end.
