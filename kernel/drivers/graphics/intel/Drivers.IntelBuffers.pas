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
  The Intel driver's side of buffer objects (docs/architecture/intel-graphics.md, "Display"):
  a buffer a plane shows is bound into the GGTT (at the alignment the
  plane needs) the first time it is shown and stays bound until the
  buffer goes, so flipping between a program's buffers binds nothing.
  The framework destroys a buffer only when nothing references it - no
  framebuffer, so no plane - and then its GGTT range is unbound.
}
unit Drivers.IntelBuffers;

{$mode objfpc}

interface

uses
  Graphics.Types,
  Drivers.IntelGpuState;

{ The buffer's Intel record, made when first asked for; nil if memory is
  short. }
function IntelBufferData(Buffer: PGraphicsBufferObject): PIntelBuffer;
{ The GPU address of the buffer's first page in the GGTT, binding it if
  it is not bound (Alignment: IntelScanoutAlignment or
  IntelCursorAlignment); 0 if the GGTT has no room or memory is short. }
function BindBufferForScanout(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Alignment: QWord): QWord;
{ The driver operation: a buffer going. }
procedure DestroyIntelBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject);

implementation

uses
  Abi.Graphics,
  Runtime.Memory,
  Memory.KernelHeap,
  Debug.Output,
  Drivers.IntelVmBindings,
  Drivers.IntelGemDomains,
  Drivers.IntelGgtt;

function IntelBufferData(Buffer: PGraphicsBufferObject): PIntelBuffer;
begin
  Result := PIntelBuffer(Buffer^.DriverData);
  if Result <> nil then
    Exit;
  Result := AllocateZeroedKernelMemory(SizeOf(TIntelBuffer));
  if Result = nil then
    Exit;
  { Cached through the LLC where there is one, else uncached and
    flushed now (Drivers.IntelGemDomains). }
  InitializeIntelBufferCaching(IntelGpuOf(Buffer^.Device), Buffer, Result);
  Buffer^.DriverData := Result;
end;

function BindBufferForScanout(Gpu: PIntelGpu; Buffer: PGraphicsBufferObject; Alignment: QWord): QWord;
var
  Intel: PIntelBuffer;
begin
  Result := 0;
  if (Buffer = nil) or (Buffer^.Pages = nil) then
    Exit;
  Intel := IntelBufferData(Buffer);
  if Intel = nil then
    Exit;
  { The pin for display: uncached without an LLC, processor writes
    flushed. }
  PrepareIntelBufferForDisplay(Gpu, Buffer, Intel);
  if Intel^.GgttBound and ((Intel^.GgttNode.Start and (Alignment - 1)) = 0) then
    Exit(Intel^.GgttNode.Start);
  { Bound before at a smaller alignment (a cursor buffer now wanted on a
    primary plane): another plane may still show it there, so it is not
    moved; the commit fails. }
  if Intel^.GgttBound then
    Exit;
  if not BindIntelGgttPages(Gpu, Buffer^.Pages, Buffer^.PageCount, Alignment, Intel^.GgttNode) then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWriteLine('the GGTT has no room for a scanout buffer');
    DebugEndMessage;
    Exit;
  end;
  Intel^.GgttBound := True;
  Result := Intel^.GgttNode.Start;
end;

procedure DestroyIntelBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject);
var
  Intel: PIntelBuffer;
begin
  Intel := PIntelBuffer(Buffer^.DriverData);
  if Intel = nil then
    Exit;
  if Intel^.GgttBound then
    UnbindIntelGgtt(IntelGpuOf(Device), Intel^.GgttNode);
  { Out of every address space before its pages go. }
  UnbindIntelBuffer(@Intel^.VmBindings);
  Buffer^.DriverData := nil;
  FreeKernelMemory(Intel);
end;

end.
