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
  A range allocator: pieces of an address space (a GPU's translation
  table aperture, its video memory, its virtual addresses, the fake
  offsets buffers are mapped at) handed out first fit, aligned, inside
  a window, from the bottom or from the top. It plays the part of
  Linux's drm_mm.

  The allocator owns no memory: each allocation is a node the caller
  keeps (inside its buffer object, its mapping), linked into the
  allocator's list in address order; the gaps between them are the free
  space. A search walks the list (allocators here hold hundreds to a
  few thousand nodes).

  No locking: the caller holds its own lock. Pure logic, tested on the
  host (tools/GraphicsLogicTest).
}
unit Graphics.RangeAllocator;

{$mode objfpc}

interface

type
  PRangeNode = ^TRangeNode;
  TRangeNode = record
    Start: QWord;
    Size: QWord;
    Previous: PRangeNode;
    Next: PRangeNode;
    Allocated: Boolean;
  end;

  TRangeAllocator = record
    Start: QWord;
    Size: QWord;
    { The nodes, lowest address first. }
    First: PRangeNode;
    Last: PRangeNode;
    UsedBytes: QWord;
    NodeCount: QWord;
  end;

  TRangeRequest = record
    Size: QWord;
    { A power of two (0 or 1: any address). }
    Alignment: QWord;
    { The window the range must lie in: from Lowest up to (not including)
      Highest; Highest 0 means the allocator's end. }
    Lowest: QWord;
    Highest: QWord;
    { The highest address that fits, instead of the lowest. }
    TopDown: Boolean;
  end;

procedure InitializeRangeAllocator(out Allocator: TRangeAllocator; Start, Size: QWord);
{ A request for Size bytes aligned to Alignment anywhere. }
procedure SetRangeRequest(out Request: TRangeRequest; Size, Alignment: QWord);
{ Finds room for Request and links Node there (Start and Size set);
  False if there is none. Node must not be allocated. }
function InsertRange(var Allocator: TRangeAllocator; Node: PRangeNode; const Request: TRangeRequest): Boolean;
{ Links Node at exactly Start (a range taken over, like the firmware's
  framebuffer); False if that overlaps another node or leaves the
  allocator. }
function ReserveRange(var Allocator: TRangeAllocator; Node: PRangeNode; Start, Size: QWord): Boolean;
procedure RemoveRange(var Allocator: TRangeAllocator; Node: PRangeNode);
{ The largest gap, in bytes. }
function LargestFreeRange(const Allocator: TRangeAllocator): QWord;
function FreeRangeBytes(const Allocator: TRangeAllocator): QWord;

implementation

procedure InitializeRangeAllocator(out Allocator: TRangeAllocator; Start, Size: QWord);
begin
  Allocator.Start := Start;
  Allocator.Size := Size;
  Allocator.First := nil;
  Allocator.Last := nil;
  Allocator.UsedBytes := 0;
  Allocator.NodeCount := 0;
end;

procedure SetRangeRequest(out Request: TRangeRequest; Size, Alignment: QWord);
begin
  Request.Size := Size;
  Request.Alignment := Alignment;
  Request.Lowest := 0;
  Request.Highest := 0;
  Request.TopDown := False;
end;

function AllocatorEnd(const Allocator: TRangeAllocator): QWord;
begin
  Result := Allocator.Start + Allocator.Size;
end;

function AlignUp(Value, Alignment: QWord): QWord;
begin
  if Alignment <= 1 then
    Exit(Value);
  Result := (Value + Alignment - 1) and not (Alignment - 1);
end;

function AlignDown(Value, Alignment: QWord): QWord;
begin
  if Alignment <= 1 then
    Exit(Value);
  Result := Value and not (Alignment - 1);
end;

{ Where in the gap from GapStart to GapEnd the request fits (the lowest,
  or the highest place for TopDown); False if it does not. }
function FitInGap(GapStart, GapEnd: QWord; const Request: TRangeRequest; WindowEnd: QWord;
  out Place: QWord): Boolean;
var
  Low: QWord;
  High: QWord;
begin
  Result := False;
  Low := GapStart;
  if Low < Request.Lowest then
    Low := Request.Lowest;
  High := GapEnd;
  if High > WindowEnd then
    High := WindowEnd;
  if (High <= Low) or (High - Low < Request.Size) then
    Exit;
  if Request.TopDown then
  begin
    Place := AlignDown(High - Request.Size, Request.Alignment);
    Result := Place >= Low;
  end
  else
  begin
    Place := AlignUp(Low, Request.Alignment);
    Result := (Place >= Low) and (Place <= High) and (High - Place >= Request.Size);
  end;
end;

{ Links Node into the list after Previous (nil: first). }
procedure LinkAfter(var Allocator: TRangeAllocator; Node, Previous: PRangeNode);
begin
  Node^.Previous := Previous;
  if Previous = nil then
  begin
    Node^.Next := Allocator.First;
    Allocator.First := Node;
  end
  else
  begin
    Node^.Next := Previous^.Next;
    Previous^.Next := Node;
  end;
  if Node^.Next = nil then
    Allocator.Last := Node
  else
    Node^.Next^.Previous := Node;
  Node^.Allocated := True;
  Inc(Allocator.UsedBytes, Node^.Size);
  Inc(Allocator.NodeCount);
end;

function InsertRange(var Allocator: TRangeAllocator; Node: PRangeNode; const Request: TRangeRequest): Boolean;
var
  WindowEnd: QWord;
  Before: PRangeNode;
  GapStart: QWord;
  GapEnd: QWord;
  Place: QWord;
begin
  Result := False;
  if (Node^.Allocated) or (Request.Size = 0) or (Request.Size > Allocator.Size) then
    Exit;
  WindowEnd := AllocatorEnd(Allocator);
  if (Request.Highest <> 0) and (Request.Highest < WindowEnd) then
    WindowEnd := Request.Highest;
  if Request.TopDown then
  begin
    { The gaps from the top: after Before, up to the node after it. }
    Before := Allocator.Last;
    GapEnd := AllocatorEnd(Allocator);
    while True do
    begin
      if Before = nil then
        GapStart := Allocator.Start
      else
        GapStart := Before^.Start + Before^.Size;
      if FitInGap(GapStart, GapEnd, Request, WindowEnd, Place) then
        Break;
      if Before = nil then
        Exit;
      GapEnd := Before^.Start;
      Before := Before^.Previous;
    end;
  end
  else
  begin
    Before := nil;
    GapStart := Allocator.Start;
    while True do
    begin
      if Before = nil then
      begin
        if Allocator.First = nil then
          GapEnd := AllocatorEnd(Allocator)
        else
          GapEnd := Allocator.First^.Start;
      end
      else if Before^.Next = nil then
        GapEnd := AllocatorEnd(Allocator)
      else
        GapEnd := Before^.Next^.Start;
      if FitInGap(GapStart, GapEnd, Request, WindowEnd, Place) then
        Break;
      if Before = nil then
        Before := Allocator.First
      else
        Before := Before^.Next;
      if (Before = nil) or (Before^.Start >= WindowEnd) then
        Exit;
      GapStart := Before^.Start + Before^.Size;
    end;
  end;
  Node^.Start := Place;
  Node^.Size := Request.Size;
  LinkAfter(Allocator, Node, Before);
  Result := True;
end;

function ReserveRange(var Allocator: TRangeAllocator; Node: PRangeNode; Start, Size: QWord): Boolean;
var
  Before: PRangeNode;
  After: PRangeNode;
begin
  Result := False;
  if Node^.Allocated or (Size = 0) or (Start < Allocator.Start) or (Start + Size < Start) or
     (Start + Size > AllocatorEnd(Allocator)) then
    Exit;
  Before := nil;
  After := Allocator.First;
  while (After <> nil) and (After^.Start < Start) do
  begin
    Before := After;
    After := After^.Next;
  end;
  if ((Before <> nil) and (Before^.Start + Before^.Size > Start)) or
     ((After <> nil) and (Start + Size > After^.Start)) then
    Exit;
  Node^.Start := Start;
  Node^.Size := Size;
  LinkAfter(Allocator, Node, Before);
  Result := True;
end;

procedure RemoveRange(var Allocator: TRangeAllocator; Node: PRangeNode);
begin
  if not Node^.Allocated then
    Exit;
  if Node^.Previous = nil then
    Allocator.First := Node^.Next
  else
    Node^.Previous^.Next := Node^.Next;
  if Node^.Next = nil then
    Allocator.Last := Node^.Previous
  else
    Node^.Next^.Previous := Node^.Previous;
  Node^.Previous := nil;
  Node^.Next := nil;
  Node^.Allocated := False;
  Dec(Allocator.UsedBytes, Node^.Size);
  Dec(Allocator.NodeCount);
end;

function LargestFreeRange(const Allocator: TRangeAllocator): QWord;
var
  Node: PRangeNode;
  GapStart: QWord;
begin
  Result := 0;
  GapStart := Allocator.Start;
  Node := Allocator.First;
  while Node <> nil do
  begin
    if Node^.Start - GapStart > Result then
      Result := Node^.Start - GapStart;
    GapStart := Node^.Start + Node^.Size;
    Node := Node^.Next;
  end;
  if AllocatorEnd(Allocator) - GapStart > Result then
    Result := AllocatorEnd(Allocator) - GapStart;
end;

function FreeRangeBytes(const Allocator: TRangeAllocator): QWord;
begin
  Result := Allocator.Size - Allocator.UsedBytes;
end;

end.
