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
  A virtio GPU's 2D resources: pictures the host keeps (a width, a
  height, a pixel format), backed by guest memory it copies from - here
  a buffer object's pages, given to the host as a list of memory entries
  (one per run of contiguous pages) that follows the attach command.
  Drawing goes to the pages (cleaned from the caches before each copy
  for a device that does not snoop); copying a rectangle to the host
  (transfer to host) and then flushing it shows it on the scanouts the
  resource is set to.

  A buffer object gets its resource when it is first shown, with the
  framebuffer's size and format (a resource of another size replaces
  it); the resource goes with the buffer. Every resource is listed, so
  waking from suspend makes them again.

  The device's lock is held around everything here.
}
unit Drivers.VirtioGpuResources;

{$mode objfpc}
{$pointermath on}

interface

uses
  Graphics.Types,
  Drivers.VirtioGpuQueues,
  Drivers.VirtioGpuState;

function NewGpuResourceId(Device: PGpuDevice): LongWord;
{ The virtio format of a DRM format (0: none). }
function GpuFormatOf(DrmFormat: LongWord): LongWord;
{ The buffer's resource of Width x Height in Format, made (or made
  again) if it has none like it; nil if the host refused. The batch is
  empty and stays so. }
function EnsureBufferResource(Gpu: PVirtioGpu; Buffer: PGraphicsBufferObject; Width, Height,
  Format: LongWord): PGpuResource;
{ The buffer's resource goes (the buffer is destroyed). }
procedure ReleaseBufferResource(Gpu: PVirtioGpu; Buffer: PGraphicsBufferObject);
{ After waking: every resource made again with its id and backing. }
procedure RecreateGpuResources(Gpu: PVirtioGpu);
{ What was drawn in Height lines of Pitch bytes from line Y of the buffer
  reaches memory before the device copies it. }
procedure CleanBufferRows(Gpu: PVirtioGpu; Buffer: PGraphicsBufferObject; Pitch, Y, Height: LongWord);

function BeginUnreferenceResource(Device: PGpuDevice; ResourceId: LongWord): Boolean;
function BeginSetScanout(Device: PGpuDevice; Scanout, ResourceId, X, Y, Width, Height: LongWord): Boolean;
{ Copies the rectangle from the backing (lines of ResourceWidth * 4
  bytes) to the host's copy. }
function BeginTransferToHost(Device: PGpuDevice; ResourceId, ResourceWidth, X, Y, Width, Height: LongWord): Boolean;
function BeginFlushResource(Device: PGpuDevice; ResourceId, X, Y, Width, Height: LongWord): Boolean;

implementation

uses
  Abi.Graphics,
  Runtime.Memory,
  Memory.Layout,
  Memory.KernelHeap,
  Io.Dma,
  Graphics.BufferObjects,
  Drivers.VirtioGpuProtocol;

const
  BytesPerPixel = 4;

function NewGpuResourceId(Device: PGpuDevice): LongWord;
begin
  Result := Device^.NextResourceId;
  Inc(Device^.NextResourceId);
  if Device^.NextResourceId = 0 then
    Device^.NextResourceId := 1;
end;

function GpuFormatOf(DrmFormat: LongWord): LongWord;
begin
  case DrmFormat of
    DrmFormatXrgb8888: Result := GpuFormatBlueGreenRedUnused;
    DrmFormatArgb8888: Result := GpuFormatBlueGreenRedAlpha;
    DrmFormatXbgr8888: Result := GpuFormatRedGreenBlueUnused;
    DrmFormatAbgr8888: Result := GpuFormatRedGreenBlueAlpha;
  else
    Result := 0;
  end;
end;

procedure SetRectangle(out Rectangle: TGpuRectangle; X, Y, Width, Height: LongWord);
begin
  Rectangle.X := X;
  Rectangle.Y := Y;
  Rectangle.Width := Width;
  Rectangle.Height := Height;
end;

function BeginCreateResource(Device: PGpuDevice; ResourceId, Format, Width, Height: LongWord): Boolean;
var
  Command: ^TGpuResourceCreate2d;
begin
  Command := BeginGpuCommand(Device, GpuCommandResourceCreate2d, SizeOf(TGpuResourceCreate2d));
  Result := Command <> nil;
  if not Result then
    Exit;
  Command^.ResourceId := ResourceId;
  Command^.Format := Format;
  Command^.Width := Width;
  Command^.Height := Height;
end;

function BeginUnreferenceResource(Device: PGpuDevice; ResourceId: LongWord): Boolean;
var
  Command: ^TGpuResourceUnreference;
begin
  Command := BeginGpuCommand(Device, GpuCommandResourceUnreference, SizeOf(TGpuResourceUnreference));
  Result := Command <> nil;
  if Result then
    Command^.ResourceId := ResourceId;
end;

function BeginSetScanout(Device: PGpuDevice; Scanout, ResourceId, X, Y, Width, Height: LongWord): Boolean;
var
  Command: ^TGpuSetScanout;
begin
  Command := BeginGpuCommand(Device, GpuCommandSetScanout, SizeOf(TGpuSetScanout));
  Result := Command <> nil;
  if not Result then
    Exit;
  SetRectangle(Command^.Rectangle, X, Y, Width, Height);
  Command^.ScanoutId := Scanout;
  Command^.ResourceId := ResourceId;
end;

function BeginTransferToHost(Device: PGpuDevice; ResourceId, ResourceWidth, X, Y, Width, Height: LongWord): Boolean;
var
  Command: ^TGpuTransferToHost2d;
begin
  Command := BeginGpuCommand(Device, GpuCommandTransferToHost2d, SizeOf(TGpuTransferToHost2d));
  Result := Command <> nil;
  if not Result then
    Exit;
  SetRectangle(Command^.Rectangle, X, Y, Width, Height);
  Command^.Offset := (QWord(Y) * ResourceWidth + X) * BytesPerPixel;
  Command^.ResourceId := ResourceId;
end;

function BeginFlushResource(Device: PGpuDevice; ResourceId, X, Y, Width, Height: LongWord): Boolean;
var
  Command: ^TGpuResourceFlush;
begin
  Command := BeginGpuCommand(Device, GpuCommandResourceFlush, SizeOf(TGpuResourceFlush));
  Result := Command <> nil;
  if not Result then
    Exit;
  SetRectangle(Command^.Rectangle, X, Y, Width, Height);
  Command^.ResourceId := ResourceId;
end;

{ --- Backing ------------------------------------------------------------------- }

{ The buffer's pages as memory entries (a run of contiguous pages each),
  in shared DMA memory; False if memory is short or a page cannot be
  reached by the device. }
function MakeMemoryEntries(Gpu: PVirtioGpu; Resource: PGpuResource; out Memory: TDmaBuffer;
  out Count: LongWord): Boolean;
var
  Entries: ^TGpuMemoryEntry;
  Index: QWord;
  Start: QWord;
  Pages: QWord;
  Address: QWord;
  Buffer: PGraphicsBufferObject;
begin
  Count := 0;
  Buffer := Resource^.Buffer;
  { Translated: the pages as one run of device addresses, one entry. }
  if DmaIsTranslated(Gpu^.Gpu.Virtio.Dma) then
  begin
    if (Resource^.MappedBytes = 0) and MapDmaPageRun(Gpu^.Gpu.Virtio.Dma, Buffer^.Pages, Buffer^.PageCount,
      DmaMapToDevice, Resource^.MappedAddress) then
      Resource^.MappedBytes := Buffer^.PageCount * PageSize;
    if Resource^.MappedBytes = 0 then
      Exit(False);
    Result := AllocateDmaBuffer(Gpu^.Gpu.Virtio.Dma, PageSize, DmaShared, Memory);
    if not Result then
      Exit;
    Entries := Pointer(Memory.Address);
    Entries[0].Address := Resource^.MappedAddress;
    Entries[0].Length := LongWord(Resource^.MappedBytes);
    Entries[0].Padding := 0;
    Count := 1;
    Exit;
  end;
  Result := AllocateDmaBuffer(Gpu^.Gpu.Virtio.Dma, RoundUpToPage(Buffer^.PageCount * SizeOf(TGpuMemoryEntry)),
    DmaShared, Memory);
  if not Result then
    Exit;
  Entries := Pointer(Memory.Address);
  Index := 0;
  while Index < Buffer^.PageCount do
  begin
    Start := Buffer^.Pages[Index];
    Pages := 1;
    while (Index + Pages < Buffer^.PageCount) and (Buffer^.Pages[Index + Pages] = Start + Pages * PageSize) do
      Inc(Pages);
    if not TranslateDmaAddress(Gpu^.Gpu.Virtio.Dma, Start, Pages * PageSize, Address) then
    begin
      FreeDmaBuffer(Memory);
      Exit(False);
    end;
    Entries[Count].Address := Address;
    Entries[Count].Length := LongWord(Pages * PageSize);
    Entries[Count].Padding := 0;
    Inc(Count);
    Inc(Index, Pages);
  end;
end;

{ Creates Resource on the host and attaches the buffer's pages. }
function MakeHostResource(Gpu: PVirtioGpu; Resource: PGpuResource): Boolean;
var
  Device: PGpuDevice;
  Memory: TDmaBuffer;
  Count: LongWord;
  Command: ^TGpuAttachBackingHeader;
begin
  Device := @Gpu^.Gpu;
  if not MakeMemoryEntries(Gpu, Resource, Memory, Count) then
    Exit(False);
  Result := BeginCreateResource(Device, Resource^.Id, Resource^.Format, Resource^.Width, Resource^.Height);
  if Result then
  begin
    Command := BeginGpuCommandWithData(Device, GpuCommandResourceAttachBacking, SizeOf(TGpuAttachBackingHeader),
      Memory.DeviceAddress, Count * SizeOf(TGpuMemoryEntry));
    Result := Command <> nil;
    if Result then
    begin
      Command^.ResourceId := Resource^.Id;
      Command^.EntryCount := Count;
    end;
  end;
  Result := RunGpuCommands(Device) and Result;
  FreeDmaBuffer(Memory);
end;

procedure Unlist(Gpu: PVirtioGpu; Resource: PGpuResource);
var
  Link: ^PGpuResource;
begin
  Link := @Gpu^.Resources;
  while (Link^ <> nil) and (Link^ <> Resource) do
    Link := @Link^^.Next;
  if Link^ = Resource then
    Link^ := Resource^.Next;
end;

procedure ReleaseBufferResource(Gpu: PVirtioGpu; Buffer: PGraphicsBufferObject);
var
  Resource: PGpuResource;
begin
  Resource := PGpuResource(Buffer^.DriverData);
  if Resource = nil then
    Exit;
  Buffer^.DriverData := nil;
  Unlist(Gpu, Resource);
  if BeginUnreferenceResource(@Gpu^.Gpu, Resource^.Id) then
    RunGpuCommands(@Gpu^.Gpu);
  { The host let go of the backing: the device addresses go too. }
  if Resource^.MappedBytes <> 0 then
    UnmapDmaPhysical(Gpu^.Gpu.Virtio.Dma, Resource^.MappedAddress, Resource^.MappedBytes);
  FreeKernelMemory(Resource);
end;

function EnsureBufferResource(Gpu: PVirtioGpu; Buffer: PGraphicsBufferObject; Width, Height,
  Format: LongWord): PGpuResource;
begin
  Result := PGpuResource(Buffer^.DriverData);
  if (Result <> nil) and (Result^.Width = Width) and (Result^.Height = Height) and (Result^.Format = Format) then
    Exit;
  ReleaseBufferResource(Gpu, Buffer);
  Result := AllocateZeroedKernelMemory(SizeOf(TGpuResource));
  if Result = nil then
    Exit;
  Result^.Id := NewGpuResourceId(@Gpu^.Gpu);
  Result^.Width := Width;
  Result^.Height := Height;
  Result^.Format := Format;
  Result^.Buffer := Buffer;
  if not MakeHostResource(Gpu, Result) then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Buffer^.DriverData := Result;
  Result^.Next := Gpu^.Resources;
  Gpu^.Resources := Result;
end;

procedure RecreateGpuResources(Gpu: PVirtioGpu);
var
  Resource: PGpuResource;
begin
  Resource := Gpu^.Resources;
  while Resource <> nil do
  begin
    MakeHostResource(Gpu, Resource);
    Resource := Resource^.Next;
  end;
end;

procedure CleanBufferRows(Gpu: PVirtioGpu; Buffer: PGraphicsBufferObject; Pitch, Y, Height: LongWord);
var
  Offset: QWord;
  Last: QWord;
  Piece: QWord;
begin
  if Gpu^.Gpu.Virtio.Dma.Coherent or (Height = 0) then
    Exit;
  Offset := QWord(Y) * Pitch;
  Last := Offset + QWord(Height) * Pitch;
  if Last > Buffer^.Size then
    Last := Buffer^.Size;
  while Offset < Last do
  begin
    Piece := PageSize - (Offset and PageOffsetMask);
    if Piece > Last - Offset then
      Piece := Last - Offset;
    PrepareDmaToDevice(Gpu^.Gpu.Virtio.Dma, BufferKernelAddress(Buffer, Offset), Piece);
    Inc(Offset, Piece);
  end;
end;

end.
