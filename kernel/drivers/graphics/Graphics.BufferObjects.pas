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
  Buffer objects (docs/Graphics.md, "Buffer objects"; GEM objects in
  Linux): memory a GPU uses, reference counted, named by handles in
  files, placed by the memory manager, mapped by programs at a fake
  offset of the node.

  A buffer starts in system memory: zeroed pages (or, for the kernel's
  own framebuffers, one physically contiguous run the console can draw
  in), then the driver's CreateBuffer does its part (a virtio-gpu
  resource on those pages, a GTT binding...). Every handle, framebuffer,
  shared buffer handle, job and mapping keeps a reference; the last one
  going calls the driver's DestroyBuffer and gives the pages back (a
  program's mapping keeps its own references to them, so a mapping
  outlives the buffer safely).
}
unit Graphics.BufferObjects;

{$mode objfpc}
{$pointermath on}

interface

uses
  Memory.Layout,
  Graphics.MemoryManager,
  Graphics.BufferFences,
  Graphics.Types;

const
  { The largest buffer, and all buffers of a device together. }
  MaximumBufferBytes = QWord(512) * 1024 * 1024;
  MaximumDeviceBufferBytes = QWord(4) * 1024 * 1024 * 1024;
  { The fake offsets buffers are mapped at: 2^40 bytes from 1 MiB (an
    offset below that is never a buffer's), in pages. }
  MapOffsetFirstPage = QWord(256);
  MapOffsetPages = (QWord(1) shl 40) shr 12;

{ Sets up a device's memory manager (system memory only until the
  driver adds a GTT or VRAM) and its mapping offsets. }
procedure InitializeDeviceBuffers(Device: PGraphicsDevice);
{ A new buffer of Size bytes (rounded up to pages) with one reference;
  Flags are Buffer*. ErrorNone, ErrorOutOfMemory, ErrorInvalidArgument,
  or the driver's error. }
function CreateBufferObject(Device: PGraphicsDevice; Size: QWord; Flags: LongWord;
  out Buffer: PGraphicsBufferObject): LongInt;
procedure ReferenceBufferObject(Buffer: PGraphicsBufferObject);
procedure DereferenceBufferObject(Buffer: PGraphicsBufferObject);

{ A handle of File for Buffer (the handle takes a reference of its own);
  an existing handle of File's for it is given again. 0: none left. }
function CreateBufferHandle(File_: PGraphicsFile; Buffer: PGraphicsBufferObject): LongWord;
{ The buffer File's Handle names, referenced; nil if none. }
function LookupBufferHandle(File_: PGraphicsFile; Handle: LongWord): PGraphicsBufferObject;
{ Drops the handle (GEM_CLOSE); False if File has no such handle. }
function CloseBufferHandle(File_: PGraphicsFile; Handle: LongWord): Boolean;
{ Drops every handle of a file that is closing. }
procedure CloseAllBufferHandles(File_: PGraphicsFile);

{ The buffer's fake offset for mmap on the node (made when first asked
  for); 0 if there is no room. }
function BufferMapOffset(Buffer: PGraphicsBufferObject): QWord;
{ The fake offset of kind Kind (TGraphicsDevice.MapOffsetKinds; kind 0
  is BufferMapOffset's); 0 if there is no room or no such kind. }
function BufferMapOffsetOfKind(Buffer: PGraphicsBufferObject; Kind: LongWord): QWord;
{ The buffer mapped at Offset for Length bytes (inside it), referenced;
  nil if none. }
function FindBufferAtOffset(Device: PGraphicsDevice; Offset, Length: QWord; out Inside: QWord): PGraphicsBufferObject;
{ Where the kernel reaches byte Offset of the buffer (through the
  physical memory window; contiguous for a contiguous buffer). }
function BufferKernelAddress(Buffer: PGraphicsBufferObject; Offset: QWord): Pointer;
{ Copies between kernel memory and the buffer, page by page. }
procedure CopyToBuffer(Buffer: PGraphicsBufferObject; Offset: QWord; Source: Pointer; Length: QWord);
procedure CopyFromBuffer(Buffer: PGraphicsBufferObject; Offset: QWord; Destination: Pointer; Length: QWord);

{ Keeps it where it is (a framebuffer being shown) and lets it go. }
procedure PinBufferObject(Buffer: PGraphicsBufferObject);
procedure UnpinBufferObject(Buffer: PGraphicsBufferObject);

implementation

uses
  Runtime.Atomic,
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap,
  Memory.PhysicalPages,
  Io.Dma,
  Graphics.RangeAllocator,
  Graphics.HandleTables,
  Graphics.Fences;

{ System memory needs no move; a driver with other domains moves. }
function MoveBuffer(Buffer: PPlacedBuffer; Placed: Boolean; From, ToDomain: TGraphicsDomain;
  Context: Pointer): Boolean;
var
  Device: PGraphicsDevice;
begin
  Device := PGraphicsDevice(Context);
  if Assigned(Device^.Operations^.MoveBuffer) then
    Result := Device^.Operations^.MoveBuffer(Buffer, Placed, From, ToDomain, Device)
  else
    Result := ToDomain = GraphicsDomainSystem;
end;

{ The memory manager asks with the BufferLock held: the writer and the
  readers are read as they stand. }
function BufferIsBusy(Buffer: PPlacedBuffer; Context: Pointer): Boolean;
var
  Fences: array[0..MaximumBufferFences - 1] of Pointer;
  Count: LongWord;
  Index: LongWord;
begin
  Count := ReferenceBufferFences(PGraphicsBufferObject(Buffer^.Owner), True, @Fences[0], Length(Fences));
  Result := Count > 0;
  for Index := 1 to Count do
    DereferenceFence(PGraphicsFence(Fences[Index - 1]));
end;

procedure WaitForBuffer(Buffer: PPlacedBuffer; Context: Pointer);
var
  Fences: array[0..MaximumBufferFences - 1] of Pointer;
  Count: LongWord;
  Index: LongWord;
  First: LongWord;
begin
  Count := ReferenceBufferFences(PGraphicsBufferObject(Buffer^.Owner), True, @Fences[0], Length(Fences));
  if Count > 0 then
    WaitForFences(@Fences[0], Count, True, FenceDeadlineNever, False, First);
  for Index := 1 to Count do
    DereferenceFence(PGraphicsFence(Fences[Index - 1]));
end;

procedure InitializeDeviceBuffers(Device: PGraphicsDevice);
begin
  InitializeMutex(Device^.BufferLock);
  InitializeMemoryManager(Device^.Memory, @MoveBuffer, @BufferIsBusy, @WaitForBuffer, Device);
  InitializeRangeAllocator(Device^.MapOffsets, MapOffsetFirstPage, MapOffsetPages);
end;

{ --- Memory ------------------------------------------------------------------- }

procedure FreeBufferMemory(Buffer: PGraphicsBufferObject);
var
  Index: QWord;
begin
  if (Buffer^.Flags and BufferDeviceMemory) <> 0 then
  begin
    if (Buffer^.DeviceMemory.Kernel <> nil) and Assigned(Buffer^.Device^.Operations^.FreeDeviceMemory) then
      Buffer^.Device^.Operations^.FreeDeviceMemory(Buffer^.Device, Buffer);
    Buffer^.DeviceMemory.Kernel := nil;
    Exit;
  end;
  if Buffer^.Pages = nil then
    Exit;
  if (Buffer^.Flags and BufferContiguous) <> 0 then
    FreeDmaBuffer(Buffer^.ContiguousMemory)
  else if Buffer^.PageCount > 0 then
    for Index := 0 to Buffer^.PageCount - 1 do
      if Buffer^.Pages[Index] <> 0 then
        FreePhysicalPage(Buffer^.Pages[Index]);
  FreeKernelMemory(Buffer^.Pages);
  Buffer^.Pages := nil;
end;

function AllocateBufferMemory(Buffer: PGraphicsBufferObject): Boolean;
var
  Index: QWord;
begin
  Result := False;
  if (Buffer^.Flags and BufferDeviceMemory) <> 0 then
  begin
    if not Assigned(Buffer^.Device^.Operations^.AllocateDeviceMemory) or
       (Buffer^.Device^.Operations^.AllocateDeviceMemory(Buffer^.Device, Buffer) <> ErrorNone) or
       (Buffer^.DeviceMemory.Kernel = nil) then
      Exit;
    ZeroMemory(Buffer^.DeviceMemory.Kernel, Buffer^.Size);
    Exit(True);
  end;
  Buffer^.Pages := PPhysicalAddress(AllocateZeroedKernelMemory(Buffer^.PageCount * SizeOf(TPhysicalAddress)));
  if Buffer^.Pages = nil then
    Exit;
  if (Buffer^.Flags and BufferContiguous) <> 0 then
  begin
    if not AllocateDmaBuffer(Buffer^.Device^.Dma, Buffer^.Size, DmaStreaming, Buffer^.ContiguousMemory) then
    begin
      FreeKernelMemory(Buffer^.Pages);
      Buffer^.Pages := nil;
      Exit;
    end;
    ZeroMemory(Buffer^.ContiguousMemory.Address, Buffer^.Size);
    if Buffer^.PageCount > 0 then
      for Index := 0 to Buffer^.PageCount - 1 do
        Buffer^.Pages[Index] := Buffer^.ContiguousMemory.Physical + Index * PageSize;
    Exit(True);
  end;
  if Buffer^.PageCount > 0 then
    for Index := 0 to Buffer^.PageCount - 1 do
    begin
      Buffer^.Pages[Index] := AllocateZeroedPhysicalPage(PageUsageGeneral);
      if Buffer^.Pages[Index] = 0 then
      begin
        FreeBufferMemory(Buffer);
        Exit;
      end;
    end;
  Result := True;
end;

{ --- Creating and destroying ----------------------------------------------------- }

function CreateBufferObject(Device: PGraphicsDevice; Size: QWord; Flags: LongWord;
  out Buffer: PGraphicsBufferObject): LongInt;
var
  Placement: TGraphicsPlacement;
  Accepted: Boolean;
begin
  Buffer := nil;
  if (Size = 0) or (Size > MaximumBufferBytes) then
    Exit(ErrorInvalidArgument);
  Size := RoundUpToPage(Size);
  AcquireMutex(Device^.BufferLock);
  Accepted := Device^.BufferBytes + Size <= MaximumDeviceBufferBytes;
  if Accepted then
    Inc(Device^.BufferBytes, Size);
  ReleaseMutex(Device^.BufferLock);
  if not Accepted then
    Exit(ErrorOutOfMemory);
  Buffer := PGraphicsBufferObject(AllocateZeroedKernelMemory(SizeOf(TGraphicsBufferObject)));
  if Buffer = nil then
  begin
    AcquireMutex(Device^.BufferLock);
    Dec(Device^.BufferBytes, Size);
    ReleaseMutex(Device^.BufferLock);
    Exit(ErrorOutOfMemory);
  end;
  Buffer^.References := 1;
  Buffer^.Device := Device;
  Buffer^.Flags := Flags;
  Buffer^.Size := Size;
  Buffer^.PageCount := Size shr PageShift;
  if not AllocateBufferMemory(Buffer) then
  begin
    FreeKernelMemory(Buffer);
    Buffer := nil;
    AcquireMutex(Device^.BufferLock);
    Dec(Device^.BufferBytes, Size);
    ReleaseMutex(Device^.BufferLock);
    Exit(ErrorOutOfMemory);
  end;
  Placement.Domain := GraphicsDomainSystem;
  Placement.Flags := 0;
  if (Flags and BufferContiguous) <> 0 then
    Placement.Flags := PlacementContiguous;
  { Device memory is the driver's to place (it stays where it was
    given until the memory manager runs the device's VRAM domain). }
  if (Flags and BufferDeviceMemory) <> 0 then
  begin
    Placement.Domain := GraphicsDomainVram;
    Placement.Flags := PlacementContiguous or PlacementMappable;
  end;
  InitializePlacedBuffer(Buffer^.Placed, Buffer, Size, PageSize, [Placement]);
  AcquireMutex(Device^.BufferLock);
  if (Flags and BufferDeviceMemory) = 0 then
    ValidatePlacedBuffer(Device^.Memory, @Buffer^.Placed);
  Inc(Device^.BufferCount);
  ReleaseMutex(Device^.BufferLock);
  Result := ErrorNone;
  if Assigned(Device^.Operations^.CreateBuffer) then
    Result := Device^.Operations^.CreateBuffer(Device, Buffer);
  if Result <> ErrorNone then
  begin
    { Not the driver's: freed without its DestroyBuffer. }
    AcquireMutex(Device^.BufferLock);
    ReleasePlacedBuffer(Device^.Memory, @Buffer^.Placed);
    Dec(Device^.BufferCount);
    Dec(Device^.BufferBytes, Size);
    ReleaseMutex(Device^.BufferLock);
    FreeBufferMemory(Buffer);
    FreeKernelMemory(Buffer);
    Buffer := nil;
  end;
end;

procedure ReferenceBufferObject(Buffer: PGraphicsBufferObject);
begin
  if Buffer <> nil then
    AtomicIncrement(Buffer^.References);
end;

procedure DereferenceBufferObject(Buffer: PGraphicsBufferObject);
var
  Device: PGraphicsDevice;
begin
  if (Buffer = nil) or (AtomicDecrement(Buffer^.References) <> 0) then
    Exit;
  Device := Buffer^.Device;
  if Assigned(Device^.Operations^.DestroyBuffer) then
    Device^.Operations^.DestroyBuffer(Device, Buffer);
  AcquireMutex(Device^.BufferLock);
  ReleasePlacedBuffer(Device^.Memory, @Buffer^.Placed);
  RemoveRange(Device^.MapOffsets, @Buffer^.MapOffset);
  Dec(Device^.BufferCount);
  Dec(Device^.BufferBytes, Buffer^.Size);
  ReleaseMutex(Device^.BufferLock);
  ReleaseBufferFences(Buffer);
  FreeBufferMemory(Buffer);
  FreeKernelMemory(Buffer);
end;

{ --- Handles ------------------------------------------------------------------- }

function CreateBufferHandle(File_: PGraphicsFile; Buffer: PGraphicsBufferObject): LongWord;
begin
  AcquireMutex(File_^.Lock);
  Result := FindGraphicsHandle(File_^.Buffers, Buffer);
  if Result = 0 then
  begin
    Result := InsertGraphicsHandle(File_^.Buffers, Buffer);
    if Result <> 0 then
      ReferenceBufferObject(Buffer);
  end;
  ReleaseMutex(File_^.Lock);
end;

function LookupBufferHandle(File_: PGraphicsFile; Handle: LongWord): PGraphicsBufferObject;
begin
  AcquireMutex(File_^.Lock);
  Result := PGraphicsBufferObject(LookupGraphicsHandle(File_^.Buffers, Handle));
  ReferenceBufferObject(Result);
  ReleaseMutex(File_^.Lock);
end;

function CloseBufferHandle(File_: PGraphicsFile; Handle: LongWord): Boolean;
var
  Buffer: PGraphicsBufferObject;
begin
  AcquireMutex(File_^.Lock);
  Buffer := PGraphicsBufferObject(RemoveGraphicsHandle(File_^.Buffers, Handle));
  ReleaseMutex(File_^.Lock);
  Result := Buffer <> nil;
  DereferenceBufferObject(Buffer);
end;

procedure DropHandleReference(Handle: LongWord; Value: Pointer; Context: Pointer);
begin
  DereferenceBufferObject(PGraphicsBufferObject(Value));
end;

procedure CloseAllBufferHandles(File_: PGraphicsFile);
begin
  AcquireMutex(File_^.Lock);
  EmptyHandleTable(File_^.Buffers, @DropHandleReference, nil);
  ReleaseMutex(File_^.Lock);
end;

{ --- Mapping ------------------------------------------------------------------- }

function MapOffsetKindsOf(Device: PGraphicsDevice): LongWord;
begin
  Result := Device^.MapOffsetKinds;
  if Result = 0 then
    Result := 1;
end;

function BufferMapOffsetOfKind(Buffer: PGraphicsBufferObject; Kind: LongWord): QWord;
var
  Device: PGraphicsDevice;
  Request: TRangeRequest;
begin
  Device := Buffer^.Device;
  if Kind >= MapOffsetKindsOf(Device) then
    Exit(0);
  AcquireMutex(Device^.BufferLock);
  if not Buffer^.MapOffset.Allocated then
  begin
    SetRangeRequest(Request, Buffer^.PageCount * MapOffsetKindsOf(Device), 1);
    InsertRange(Device^.MapOffsets, @Buffer^.MapOffset, Request);
  end;
  if Buffer^.MapOffset.Allocated then
    Result := (Buffer^.MapOffset.Start + QWord(Kind) * Buffer^.PageCount) shl PageShift
  else
    Result := 0;
  ReleaseMutex(Device^.BufferLock);
end;

function BufferMapOffset(Buffer: PGraphicsBufferObject): QWord;
begin
  Result := BufferMapOffsetOfKind(Buffer, 0);
end;

function FindBufferAtOffset(Device: PGraphicsDevice; Offset, Length: QWord; out Inside: QWord): PGraphicsBufferObject;
var
  Node: PRangeNode;
  Page: QWord;
  Pages: QWord;
begin
  Result := nil;
  Inside := 0;
  Page := Offset shr PageShift;
  Pages := (Length + PageSize - 1) shr PageShift;
  AcquireMutex(Device^.BufferLock);
  Node := Device^.MapOffsets.First;
  while (Node <> nil) and (Node^.Start <= Page) do
  begin
    if (Page < Node^.Start + Node^.Size) and (Pages <= Node^.Start + Node^.Size - Page) then
    begin
      Result := PGraphicsBufferObject(PByte(Node) - PtrUInt(@PGraphicsBufferObject(nil)^.MapOffset));
      Inside := (Page - Node^.Start) shl PageShift;
      ReferenceBufferObject(Result);
      Break;
    end;
    Node := Node^.Next;
  end;
  ReleaseMutex(Device^.BufferLock);
end;

function BufferKernelAddress(Buffer: PGraphicsBufferObject; Offset: QWord): Pointer;
begin
  if (Buffer^.Flags and BufferDeviceMemory) <> 0 then
    Exit(Buffer^.DeviceMemory.Kernel + Offset);
  if (Buffer^.Flags and BufferContiguous) <> 0 then
    Exit(Buffer^.ContiguousMemory.Address + Offset);
  Result := PByte(PhysicalToVirtual(Buffer^.Pages[Offset shr PageShift])) + (Offset and PageOffsetMask);
end;

procedure CopyToBuffer(Buffer: PGraphicsBufferObject; Offset: QWord; Source: Pointer; Length: QWord);
var
  Piece: QWord;
begin
  while (Length > 0) and (Offset < Buffer^.Size) do
  begin
    Piece := PageSize - (Offset and PageOffsetMask);
    if Piece > Length then
      Piece := Length;
    CopyMemory(BufferKernelAddress(Buffer, Offset), Source, Piece);
    Inc(Offset, Piece);
    Inc(PByte(Source), Piece);
    Dec(Length, Piece);
  end;
end;

procedure CopyFromBuffer(Buffer: PGraphicsBufferObject; Offset: QWord; Destination: Pointer; Length: QWord);
var
  Piece: QWord;
begin
  while (Length > 0) and (Offset < Buffer^.Size) do
  begin
    Piece := PageSize - (Offset and PageOffsetMask);
    if Piece > Length then
      Piece := Length;
    CopyMemory(Destination, BufferKernelAddress(Buffer, Offset), Piece);
    Inc(Offset, Piece);
    Inc(PByte(Destination), Piece);
    Dec(Length, Piece);
  end;
end;

procedure PinBufferObject(Buffer: PGraphicsBufferObject);
begin
  AcquireMutex(Buffer^.Device^.BufferLock);
  PinPlacedBuffer(@Buffer^.Placed);
  ReleaseMutex(Buffer^.Device^.BufferLock);
end;

procedure UnpinBufferObject(Buffer: PGraphicsBufferObject);
begin
  AcquireMutex(Buffer^.Device^.BufferLock);
  UnpinPlacedBuffer(@Buffer^.Placed);
  ReleaseMutex(Buffer^.Device^.BufferLock);
end;

end.
