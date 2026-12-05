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
  A buffer's implicit synchronization (docs/Graphics.md, "Buffer
  objects"; Linux's dma-resv as the model, written for this kernel): the
  last writer's fence and the fences of the jobs reading it since. A job
  that writes waits for both; a job that only reads waits for the writer.
  A write replaces the readers (it waited for them). Readers on one
  timeline (fence context) keep only the latest; signalled ones are
  dropped as new ones come, so the list stays as long as the number of
  timelines reading at once.

  AddBufferReadFence, SetBufferWriteFence and ReferenceBufferFences want
  the device's BufferLock held; the waits take it themselves. Passive
  level.
}
unit Graphics.BufferFences;

{$mode objfpc}
{$pointermath on}

interface

uses
  Graphics.Types,
  Graphics.Fences;

const
  { The most fences ReferenceBufferFences hands out (more readers than
    this are waited for by WaitForBufferFences in rounds). }
  MaximumBufferFences = 64;

{ Fence (referenced again) as a reader of Buffer; False if memory was
  short (the caller then treats the job as the writer). }
function AddBufferReadFence(Buffer: PGraphicsBufferObject; Fence: PGraphicsFence): Boolean;
{ Fence (referenced again) as Buffer's writer; the readers dropped. }
procedure SetBufferWriteFence(Buffer: PGraphicsBufferObject; Fence: PGraphicsFence);
{ Up to Capacity unsignalled fences a job must wait for (the writer; the
  readers too when Writing), each referenced for the caller. }
function ReferenceBufferFences(Buffer: PGraphicsBufferObject; Writing: Boolean; Fences: PPointer;
  Capacity: LongWord): LongWord;
{ Waits for the writer (and the readers when Writing); an Abi error (or
  ErrorTimedOut by Deadline). }
function WaitForBufferFences(Buffer: PGraphicsBufferObject; Writing: Boolean; Deadline: QWord;
  Alertable: Boolean): LongInt;
{ Whether the writer (Writing: or a reader) has not signalled. Readers
  says whether a reader has not. }
function BufferHasPendingWriter(Buffer: PGraphicsBufferObject): Boolean;
function BufferHasPendingReaders(Buffer: PGraphicsBufferObject): Boolean;
{ Calls Visit for each unsignalled reader (BufferLock held). }
type
  TBufferFenceVisitor = procedure(Fence: PGraphicsFence; Context: Pointer);
procedure VisitBufferReaders(Buffer: PGraphicsBufferObject; Visit: TBufferFenceVisitor; Context: Pointer);
{ Drops every fence (the buffer is going). }
procedure ReleaseBufferFences(Buffer: PGraphicsBufferObject);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap;

const
  InitialCapacity = 4;

{ Drops the signalled readers (BufferLock held). }
procedure PruneReaders(Buffer: PGraphicsBufferObject);
var
  Index: LongInt;
  Kept: LongWord;
  Fence: PGraphicsFence;
begin
  Kept := 0;
  for Index := 0 to LongInt(Buffer^.ReadFenceCount) - 1 do
  begin
    Fence := PGraphicsFence(Buffer^.ReadFences[Index]);
    if FenceIsSignaled(Fence) then
      DereferenceFence(Fence)
    else
    begin
      Buffer^.ReadFences[Kept] := Fence;
      Inc(Kept);
    end;
  end;
  Buffer^.ReadFenceCount := Kept;
end;

function Grow(Buffer: PGraphicsBufferObject): Boolean;
var
  Capacity: LongWord;
  Fences: PPointer;
begin
  Capacity := Buffer^.ReadFenceCapacity * 2;
  if Capacity = 0 then
    Capacity := InitialCapacity;
  Fences := AllocateKernelMemory(QWord(Capacity) * SizeOf(Pointer));
  if Fences = nil then
    Exit(False);
  if Buffer^.ReadFenceCount > 0 then
    CopyMemory(Fences, Buffer^.ReadFences, QWord(Buffer^.ReadFenceCount) * SizeOf(Pointer));
  if Buffer^.ReadFences <> nil then
    FreeKernelMemory(Buffer^.ReadFences);
  Buffer^.ReadFences := Fences;
  Buffer^.ReadFenceCapacity := Capacity;
  Result := True;
end;

function AddBufferReadFence(Buffer: PGraphicsBufferObject; Fence: PGraphicsFence): Boolean;
var
  Index: LongInt;
  Old: PGraphicsFence;
begin
  Result := True;
  if (Fence = nil) or FenceIsSignaled(Fence) then
    Exit;
  { A later fence of the same timeline stands for the earlier. }
  for Index := 0 to LongInt(Buffer^.ReadFenceCount) - 1 do
  begin
    Old := PGraphicsFence(Buffer^.ReadFences[Index]);
    if Old^.Context = Fence^.Context then
    begin
      ReferenceFence(Fence);
      Buffer^.ReadFences[Index] := Fence;
      DereferenceFence(Old);
      Exit;
    end;
  end;
  if Buffer^.ReadFenceCount = Buffer^.ReadFenceCapacity then
    PruneReaders(Buffer);
  if (Buffer^.ReadFenceCount = Buffer^.ReadFenceCapacity) and not Grow(Buffer) then
    Exit(False);
  ReferenceFence(Fence);
  Buffer^.ReadFences[Buffer^.ReadFenceCount] := Fence;
  Inc(Buffer^.ReadFenceCount);
end;

procedure DropReaders(Buffer: PGraphicsBufferObject);
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(Buffer^.ReadFenceCount) - 1 do
    DereferenceFence(PGraphicsFence(Buffer^.ReadFences[Index]));
  Buffer^.ReadFenceCount := 0;
end;

procedure SetBufferWriteFence(Buffer: PGraphicsBufferObject; Fence: PGraphicsFence);
var
  Old: PGraphicsFence;
begin
  Old := Buffer^.WriteFence;
  if Fence <> nil then
    ReferenceFence(Fence);
  Buffer^.WriteFence := Fence;
  DereferenceFence(Old);
  DropReaders(Buffer);
end;

function ReferenceBufferFences(Buffer: PGraphicsBufferObject; Writing: Boolean; Fences: PPointer;
  Capacity: LongWord): LongWord;
var
  Index: LongInt;
  Fence: PGraphicsFence;
begin
  Result := 0;
  if (Buffer^.WriteFence <> nil) and not FenceIsSignaled(Buffer^.WriteFence) and (Result < Capacity) then
  begin
    ReferenceFence(Buffer^.WriteFence);
    Fences[Result] := Buffer^.WriteFence;
    Inc(Result);
  end;
  if not Writing then
    Exit;
  for Index := 0 to LongInt(Buffer^.ReadFenceCount) - 1 do
  begin
    Fence := PGraphicsFence(Buffer^.ReadFences[Index]);
    if FenceIsSignaled(Fence) or (Result >= Capacity) then
      Continue;
    ReferenceFence(Fence);
    Fences[Result] := Fence;
    Inc(Result);
  end;
end;

function WaitForBufferFences(Buffer: PGraphicsBufferObject; Writing: Boolean; Deadline: QWord;
  Alertable: Boolean): LongInt;
var
  Fences: array[0..MaximumBufferFences - 1] of Pointer;
  Count: LongWord;
  Index: LongInt;
  First: LongWord;
begin
  repeat
    AcquireMutex(Buffer^.Device^.BufferLock);
    Count := ReferenceBufferFences(Buffer, Writing, @Fences[0], Length(Fences));
    ReleaseMutex(Buffer^.Device^.BufferLock);
    if Count = 0 then
      Exit(ErrorNone);
    Result := WaitForFences(@Fences[0], Count, True, Deadline, Alertable, First);
    for Index := 0 to LongInt(Count) - 1 do
      DereferenceFence(PGraphicsFence(Fences[Index]));
    { A full list may have left readers out: look again. }
  until (Result <> ErrorNone) or (Count < Length(Fences));
end;

function BufferHasPendingWriter(Buffer: PGraphicsBufferObject): Boolean;
begin
  Result := not FenceIsSignaled(Buffer^.WriteFence);
end;

function BufferHasPendingReaders(Buffer: PGraphicsBufferObject): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  AcquireMutex(Buffer^.Device^.BufferLock);
  for Index := 0 to LongInt(Buffer^.ReadFenceCount) - 1 do
    if not FenceIsSignaled(PGraphicsFence(Buffer^.ReadFences[Index])) then
    begin
      Result := True;
      Break;
    end;
  ReleaseMutex(Buffer^.Device^.BufferLock);
end;

procedure VisitBufferReaders(Buffer: PGraphicsBufferObject; Visit: TBufferFenceVisitor; Context: Pointer);
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(Buffer^.ReadFenceCount) - 1 do
    if not FenceIsSignaled(PGraphicsFence(Buffer^.ReadFences[Index])) then
      Visit(PGraphicsFence(Buffer^.ReadFences[Index]), Context);
end;

procedure ReleaseBufferFences(Buffer: PGraphicsBufferObject);
begin
  DropReaders(Buffer);
  if Buffer^.ReadFences <> nil then
    FreeKernelMemory(Buffer^.ReadFences);
  Buffer^.ReadFences := nil;
  Buffer^.ReadFenceCapacity := 0;
  DereferenceFence(Buffer^.WriteFence);
  Buffer^.WriteFence := nil;
end;

end.
