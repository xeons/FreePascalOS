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
  Memory the Intel driver gives the hardware through the GGTT
  (docs/architecture/intel-graphics.md, "GT: memory, engines, submission"): status pages,
  context images, rings. Each is a zeroed, physically contiguous run
  (Io.Dma's shared memory: cached, which these LLC chips keep coherent
  with the GPU) bound at a GGTT address the engines use. Passive level.
}
unit Drivers.IntelGgttObjects;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

{ Makes Bytes (rounded to pages) bound into the GGTT; False if memory or
  the GGTT ran out (nothing is kept then). }
function CreateGgttObject(Gpu: PIntelGpu; Bytes: QWord; out GgttObject: TIntelGgttObject): Boolean;
procedure FreeGgttObject(Gpu: PIntelGpu; var GgttObject: TIntelGgttObject);
{ Where the kernel reaches the object. }
function GgttObjectAddress(const GgttObject: TIntelGgttObject): PLongWord;

implementation

uses
  Runtime.Memory,
  Memory.Layout,
  Memory.KernelHeap,
  Io.Dma,
  Drivers.IntelGgtt,
  Drivers.IntelGttEntries;

function CreateGgttObject(Gpu: PIntelGpu; Bytes: QWord; out GgttObject: TIntelGgttObject): Boolean;
var
  Index: QWord;
begin
  ZeroMemory(@GgttObject, SizeOf(GgttObject));
  Result := False;
  GgttObject.PageCount := (Bytes + GttPageSize - 1) div GttPageSize;
  if not AllocateDmaBuffer(Gpu^.Dma, GgttObject.PageCount * GttPageSize, DmaShared, GgttObject.Memory) then
    Exit;
  GgttObject.Pages := AllocateKernelMemory(GgttObject.PageCount * SizeOf(TPhysicalAddress));
  if GgttObject.Pages = nil then
  begin
    FreeDmaBuffer(GgttObject.Memory);
    Exit;
  end;
  if GgttObject.PageCount > 0 then
    for Index := 0 to GgttObject.PageCount - 1 do
      GgttObject.Pages[Index] := GgttObject.Memory.Physical + Index * GttPageSize;
  if not BindIntelGgttPages(Gpu, GgttObject.Pages, GgttObject.PageCount, GttPageSize, GgttObject.Node) then
  begin
    FreeKernelMemory(GgttObject.Pages);
    FreeDmaBuffer(GgttObject.Memory);
    ZeroMemory(@GgttObject, SizeOf(GgttObject));
    Exit;
  end;
  GgttObject.Address := LongWord(GgttObject.Node.Start);
  Result := True;
end;

procedure FreeGgttObject(Gpu: PIntelGpu; var GgttObject: TIntelGgttObject);
begin
  if not GgttObject.Node.Allocated then
    Exit;
  UnbindIntelGgtt(Gpu, GgttObject.Node);
  FreeKernelMemory(GgttObject.Pages);
  FreeDmaBuffer(GgttObject.Memory);
  ZeroMemory(@GgttObject, SizeOf(GgttObject));
end;

function GgttObjectAddress(const GgttObject: TIntelGgttObject): PLongWord;
begin
  Result := PLongWord(GgttObject.Memory.Address);
end;

end.
