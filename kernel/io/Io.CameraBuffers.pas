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
  A camera's frame buffers: pages shared with the program that streams
  (mapped from the camera's device file), filled by the driver and
  handed over whole.

  Each buffer is in one of four states: free, being filled by the
  driver, ready (filled, waiting for the program, oldest first) or held
  by the program until it gives it back. The driver takes a free
  buffer for each frame; with none free it takes the oldest ready one
  (that frame dropped, so the program always gets the latest), never
  one the program holds. A spin lock guards the states: the driver
  works at dispatch level.

  The pages are ordinary pages (not DMA memory: the driver copies each
  payload in); a program's mapping takes references of its own, so
  freeing them here (a new mode, the stream's owner gone) leaves what
  the program still maps alive until it unmaps.
}
unit Io.CameraBuffers;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.SpinLock;

type
  TCameraBufferState = (CameraBufferFree, CameraBufferFilling, CameraBufferReady, CameraBufferHeld);

  TCameraFrameRecord = record
    BytesUsed: LongWord;
    Flags: LongWord;
    PresentationTime: LongWord;
    Sequence: QWord;
    Time: QWord;
  end;

  TCameraBufferPool = record
    Lock: TSpinLock;
    Count: Integer;
    BufferBytes: LongWord;
    PagesPerBuffer: LongWord;
    { Count * PagesPerBuffer physical pages, buffer by buffer. }
    Pages: PQWord;
    States: array[0..CameraMaximumBuffers - 1] of TCameraBufferState;
    Frames: array[0..CameraMaximumBuffers - 1] of TCameraFrameRecord;
    { The ready buffers, oldest first. }
    Ready: array[0..CameraMaximumBuffers - 1] of Integer;
    ReadyHead: Integer;
    ReadyCount: Integer;
    Filling: Integer;
    Accepting: Boolean;
    Sequence: QWord;
    Dropped: QWord;
  end;

procedure InitializeCameraBufferPool(out Pool: TCameraBufferPool);
{ Count buffers of at least FrameBytes each; False if memory is short
  (nothing kept then). }
function AllocateCameraBuffers(var Pool: TCameraBufferPool; Count: Integer; FrameBytes: LongWord): Boolean;
procedure FreeCameraBuffers(var Pool: TCameraBufferPool);
{ Every buffer free again; Accepting says whether the driver may fill
  them. }
procedure ResetCameraBuffers(var Pool: TCameraBufferPool; Accepting: Boolean);
{ For the driver (dispatch level). }
function TakeCameraBufferToFill(var Pool: TCameraBufferPool; out Capacity: LongWord): Boolean;
procedure WriteCameraBuffer(var Pool: TCameraBufferPool; Offset: LongWord; Data: PByte; Length: LongWord);
{ The buffer being filled is ready; True if there was one. }
function FinishCameraBuffer(var Pool: TCameraBufferPool; BytesUsed, Flags, PresentationTime: LongWord;
  Time: QWord): Boolean;
{ For a driver that fills several buffers at once (a user-mode
  driver's fills, through the relay: Io.Cameras' CameraTakeFillBuffer):
  a buffer taken as TakeCameraBufferToFill would, without making it the
  one WriteCameraBuffer writes; finished or dropped by its index. }
function TakeCameraBufferAt(var Pool: TCameraBufferPool; out Index: Integer; out Capacity: LongWord): Boolean;
{ Buffer Index (being filled) is ready; False if it was not being filled
  (the stream was reset since). }
function FinishCameraBufferAt(var Pool: TCameraBufferPool; Index: Integer; BytesUsed, Flags, PresentationTime: LongWord;
  Time: QWord): Boolean;
{ Buffer Index, being filled, is free again (its frame was lost). }
procedure DropCameraBufferAt(var Pool: TCameraBufferPool; Index: Integer);
{ For the program: the oldest ready buffer, now held; False if none. }
function TakeReadyCameraBuffer(var Pool: TCameraBufferPool; out Index: Integer;
  out Frame: TCameraFrameRecord): Boolean;
{ A held buffer given back; False if Index is not held. }
function ReturnCameraBuffer(var Pool: TCameraBufferPool; Index: Integer): Boolean;
{ The pages of the mapping at byte Offset (Length bytes); nil if out of
  range. }
function CameraBufferPages(var Pool: TCameraBufferPool; Offset, Length: QWord): PQWord;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Kernel.PriorityLevel;

const
  CameraPageBytes = 4096;

procedure InitializeCameraBufferPool(out Pool: TCameraBufferPool);
begin
  ZeroMemory(@Pool, SizeOf(Pool));
  InitializeSpinLock(Pool.Lock);
  Pool.Filling := -1;
end;

procedure FreeCameraBuffers(var Pool: TCameraBufferPool);
var
  Index: LongWord;
  Total: LongWord;
begin
  if Pool.Pages = nil then
    Exit;
  Total := LongWord(Pool.Count) * Pool.PagesPerBuffer;
  for Index := 1 to Total do
    if Pool.Pages[Index - 1] <> 0 then
      FreePhysicalPage(Pool.Pages[Index - 1]);
  FreeKernelMemory(Pool.Pages);
  Pool.Pages := nil;
  Pool.Count := 0;
  Pool.BufferBytes := 0;
  Pool.PagesPerBuffer := 0;
end;

function AllocateCameraBuffers(var Pool: TCameraBufferPool; Count: Integer; FrameBytes: LongWord): Boolean;
var
  Pages: LongWord;
  Total: LongWord;
  Index: LongWord;
begin
  Result := False;
  FreeCameraBuffers(Pool);
  if (Count < 1) or (Count > CameraMaximumBuffers) or (FrameBytes = 0) then
    Exit;
  Pages := (FrameBytes + CameraPageBytes - 1) div CameraPageBytes;
  Total := Pages * LongWord(Count);
  Pool.Pages := PQWord(AllocateZeroedKernelMemory(Total * SizeOf(QWord)));
  if Pool.Pages = nil then
    Exit;
  Pool.Count := Count;
  Pool.PagesPerBuffer := Pages;
  Pool.BufferBytes := Pages * CameraPageBytes;
  for Index := 1 to Total do
  begin
    Pool.Pages[Index - 1] := AllocateZeroedPhysicalPage(PageUsageGeneral);
    if Pool.Pages[Index - 1] = 0 then
    begin
      FreeCameraBuffers(Pool);
      Exit;
    end;
  end;
  ResetCameraBuffers(Pool, False);
  Result := True;
end;

procedure ResetCameraBuffers(var Pool: TCameraBufferPool; Accepting: Boolean);
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
begin
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  for Index := 0 to CameraMaximumBuffers - 1 do
    Pool.States[Index] := CameraBufferFree;
  Pool.ReadyHead := 0;
  Pool.ReadyCount := 0;
  Pool.Filling := -1;
  Pool.Accepting := Accepting;
  if Accepting then
  begin
    Pool.Sequence := 0;
    Pool.Dropped := 0;
  end;
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
end;

function ChooseBufferLocked(var Pool: TCameraBufferPool): Integer; forward;

function TakeCameraBufferToFill(var Pool: TCameraBufferPool; out Capacity: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Chosen: Integer;
begin
  Capacity := 0;
  Chosen := -1;
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  if Pool.Accepting and (Pool.Filling < 0) then
  begin
    { None free: the oldest frame the program has not taken yet goes. }
    Chosen := ChooseBufferLocked(Pool);
    if Chosen >= 0 then
    begin
      Pool.States[Chosen] := CameraBufferFilling;
      Pool.Filling := Chosen;
      Capacity := Pool.BufferBytes;
    end;
  end;
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
  Result := Chosen >= 0;
end;

{ A buffer to fill: a free one, else the oldest ready one (dropped).
  Lock held. }
function ChooseBufferLocked(var Pool: TCameraBufferPool): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to Pool.Count - 1 do
    if Pool.States[Index] = CameraBufferFree then
      Exit(Index);
  if Pool.ReadyCount > 0 then
  begin
    Result := Pool.Ready[Pool.ReadyHead];
    Pool.ReadyHead := (Pool.ReadyHead + 1) mod CameraMaximumBuffers;
    Dec(Pool.ReadyCount);
    Inc(Pool.Dropped);
  end;
end;

function TakeCameraBufferAt(var Pool: TCameraBufferPool; out Index: Integer; out Capacity: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  Capacity := 0;
  Index := -1;
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  if Pool.Accepting then
    Index := ChooseBufferLocked(Pool);
  if Index >= 0 then
  begin
    Pool.States[Index] := CameraBufferFilling;
    Capacity := Pool.BufferBytes;
  end;
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
  Result := Index >= 0;
end;

{ Lock held: Buffer becomes ready (or free when not accepting). }
procedure MakeReadyLocked(var Pool: TCameraBufferPool; Buffer: Integer; BytesUsed, Flags, PresentationTime: LongWord;
  Time: QWord);
begin
  Pool.Frames[Buffer].BytesUsed := BytesUsed;
  Pool.Frames[Buffer].Flags := Flags;
  Pool.Frames[Buffer].PresentationTime := PresentationTime;
  Pool.Frames[Buffer].Sequence := Pool.Sequence;
  Pool.Frames[Buffer].Time := Time;
  Inc(Pool.Sequence);
  if Pool.Accepting then
  begin
    Pool.States[Buffer] := CameraBufferReady;
    Pool.Ready[(Pool.ReadyHead + Pool.ReadyCount) mod CameraMaximumBuffers] := Buffer;
    Inc(Pool.ReadyCount);
  end
  else
    Pool.States[Buffer] := CameraBufferFree;
end;

function FinishCameraBufferAt(var Pool: TCameraBufferPool; Index: Integer; BytesUsed, Flags, PresentationTime: LongWord;
  Time: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  if (Index < 0) or (Index >= CameraMaximumBuffers) then
    Exit(False);
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  Result := (Index < Pool.Count) and (Pool.States[Index] = CameraBufferFilling) and (Pool.Filling <> Index);
  if Result then
    MakeReadyLocked(Pool, Index, BytesUsed, Flags, PresentationTime, Time);
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
end;

procedure DropCameraBufferAt(var Pool: TCameraBufferPool; Index: Integer);
var
  PreviousLevel: TPriorityLevel;
begin
  if (Index < 0) or (Index >= CameraMaximumBuffers) then
    Exit;
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  if (Index < Pool.Count) and (Pool.States[Index] = CameraBufferFilling) and (Pool.Filling <> Index) then
    Pool.States[Index] := CameraBufferFree;
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
end;

procedure WriteCameraBuffer(var Pool: TCameraBufferPool; Offset: LongWord; Data: PByte; Length: LongWord);
var
  Buffer: Integer;
  Page: LongWord;
  Within: LongWord;
  Piece: LongWord;
begin
  Buffer := Pool.Filling;
  if (Buffer < 0) or (Offset >= Pool.BufferBytes) then
    Exit;
  if Length > Pool.BufferBytes - Offset then
    Length := Pool.BufferBytes - Offset;
  while Length > 0 do
  begin
    Page := Offset div CameraPageBytes;
    Within := Offset mod CameraPageBytes;
    Piece := CameraPageBytes - Within;
    if Piece > Length then
      Piece := Length;
    CopyMemory(PByte(PhysicalToVirtual(Pool.Pages[LongWord(Buffer) * Pool.PagesPerBuffer + Page])) + Within, Data,
      Piece);
    Data := Data + Piece;
    Offset := Offset + Piece;
    Length := Length - Piece;
  end;
end;

function FinishCameraBuffer(var Pool: TCameraBufferPool; BytesUsed, Flags, PresentationTime: LongWord;
  Time: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Buffer: Integer;
begin
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  Buffer := Pool.Filling;
  Result := Buffer >= 0;
  if Result then
  begin
    Pool.Filling := -1;
    MakeReadyLocked(Pool, Buffer, BytesUsed, Flags, PresentationTime, Time);
  end;
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
end;

function TakeReadyCameraBuffer(var Pool: TCameraBufferPool; out Index: Integer;
  out Frame: TCameraFrameRecord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  Index := -1;
  ZeroMemory(@Frame, SizeOf(Frame));
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  Result := Pool.ReadyCount > 0;
  if Result then
  begin
    Index := Pool.Ready[Pool.ReadyHead];
    Pool.ReadyHead := (Pool.ReadyHead + 1) mod CameraMaximumBuffers;
    Dec(Pool.ReadyCount);
    Pool.States[Index] := CameraBufferHeld;
    Frame := Pool.Frames[Index];
  end;
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
end;

function ReturnCameraBuffer(var Pool: TCameraBufferPool; Index: Integer): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  if (Index < 0) or (Index >= Pool.Count) then
    Exit(False);
  PreviousLevel := AcquireSpinLock(Pool.Lock);
  Result := Pool.States[Index] = CameraBufferHeld;
  if Result then
    Pool.States[Index] := CameraBufferFree;
  ReleaseSpinLock(Pool.Lock, PreviousLevel);
end;

function CameraBufferPages(var Pool: TCameraBufferPool; Offset, Length: QWord): PQWord;
var
  Total: QWord;
begin
  Total := QWord(Pool.Count) * Pool.BufferBytes;
  if (Pool.Pages = nil) or (Length = 0) or (Offset >= Total) or (Length > Total - Offset) or
     ((Offset mod CameraPageBytes) <> 0) then
    Exit(nil);
  Result := @Pool.Pages[Offset div CameraPageBytes];
end;

end.
