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
  The processor's window on an AMD GPU's VRAM before the memory manager
  runs (docs/architecture/amd-graphics.md, "Memory: VRAM, the GART, GPU addresses"): the
  start of BAR 0 (an integrated GPU's carve-out where it is in system
  memory: VramCpuPhysical) mapped uncached, and an allocator that hands out pieces
  of it for what the bring-up needs before the GART exists (the PSP's
  buffers, ring and trusted memory region; the firmware copies). It
  never gives out the firmware's framebuffer (the pipes the GOP lit,
  as the probe read them, and at least the first 16 MiB) nor the top of
  VRAM (the discovery table and what the firmware keeps there). What it
  gives out stays allocated: the memory manager's VRAM domain (stage 6)
  starts above it.
}
unit AmdGpu.VramWindow;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

type
  TAmdVramPiece = record
    { From the start of VRAM; the GPU's MC address; the processor's
      address (nil when it lies beyond the window). }
    Offset: QWord;
    Bytes: QWord;
    McAddress: QWord;
    Cpu: PByte;
  end;

{ Maps the window (at most 256 MiB of BAR 0). False, logged, if VRAM is
  not visible enough to hold the bring-up's buffers. }
function OpenVramWindow(Gpu: PAmdGpu): Boolean;

{ Bytes (a multiple of 4 KiB after rounding) aligned to Alignment (a
  power of two); zeroed. False, logged, when the window is full. }
function AllocateVramPiece(Gpu: PAmdGpu; Bytes, Alignment: QWord; What: PChar; out Piece: TAmdVramPiece): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.DeviceMapping,
  Debug.Output,
  AmdGpu.Log;

const
  MaximumWindowBytes = 256 * 1024 * 1024;
  MinimumReservedLow = 16 * 1024 * 1024;
  { What the allocator keeps below the top of VRAM: the discovery
    table's 64 KiB and the firmware's reservations there. }
  ReservedTopBytes = 64 * 1024 * 1024;
  MegaByte = 1024 * 1024;

function RoundUp(Value, Alignment: QWord): QWord;
begin
  Result := (Value + Alignment - 1) and not (Alignment - 1);
end;

{ The end of the framebuffers the GOP's pipes scan out (VRAM offsets). }
function FirmwareFramebufferEnd(Gpu: PAmdGpu): QWord;
var
  Pipe: LongInt;
  State: ^TAmdPipeState;
  Last: QWord;
begin
  Result := MinimumReservedLow;
  for Pipe := 0 to Gpu^.PipeCount - 1 do
  begin
    State := @Gpu^.Pipes[Pipe];
    if not State^.Enabled or (State^.SurfaceAddress < Gpu^.VramMcBase) or
       (State^.SurfaceAddress > Gpu^.VramMcTop) then
      Continue;
    { Four bytes a pixel at most, for the lines the viewport shows. }
    Last := State^.SurfaceAddress - Gpu^.VramMcBase + QWord(State^.Pitch) * State^.Height * 4;
    if Last > Result then
      Result := Last;
  end;
  Result := RoundUp(Result, MegaByte);
end;

function OpenVramWindow(Gpu: PAmdGpu): Boolean;
var
  Bytes: QWord;
begin
  Result := False;
  Bytes := Gpu^.VramCpuBytes;
  if Bytes > MaximumWindowBytes then
    Bytes := MaximumWindowBytes;
  if Bytes > Gpu^.VramBytes then
    Bytes := Gpu^.VramBytes;
  Gpu^.VramReservedLow := FirmwareFramebufferEnd(Gpu);
  if (Gpu^.VramCpuPhysical = 0) or (Bytes < Gpu^.VramReservedLow + 64 * MegaByte) then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('VRAM visible to the processor (');
    DebugWriteDecimal(Gpu^.VramCpuBytes shr 20);
    DebugWrite(' MiB)');
    DebugWrite(' MiB leaves no room above the firmware''s framebuffer (');
    DebugWriteDecimal(Gpu^.VramReservedLow shr 20);
    DebugWriteLine(' MiB)');
    AmdLogEnd;
    Exit;
  end;
  Gpu^.VramWindow := MapDeviceMemory(Gpu^.VramCpuPhysical, Bytes);
  if Gpu^.VramWindow = nil then
  begin
    AmdLog(Gpu, 'the VRAM window could not be mapped');
    Exit;
  end;
  Gpu^.VramWindowBytes := Bytes;
  Gpu^.VramNextFree := Gpu^.VramReservedLow;
  AmdLogBegin(Gpu);
  DebugWrite('VRAM window: ');
  DebugWriteDecimal(Bytes shr 20);
  DebugWrite(' MiB mapped, the first ');
  DebugWriteDecimal(Gpu^.VramReservedLow shr 20);
  DebugWriteLine(' MiB kept for the firmware''s framebuffer');
  AmdLogEnd;
  Result := True;
end;

function AllocateVramPiece(Gpu: PAmdGpu; Bytes, Alignment: QWord; What: PChar; out Piece: TAmdVramPiece): Boolean;
var
  Start: QWord;
begin
  Result := False;
  ZeroMemory(@Piece, SizeOf(Piece));
  if Alignment < 4096 then
    Alignment := 4096;
  Bytes := RoundUp(Bytes, 4096);
  Start := RoundUp(Gpu^.VramNextFree, Alignment);
  if (Gpu^.VramWindow = nil) or (Start + Bytes > Gpu^.VramWindowBytes) or
     (Start + Bytes > Gpu^.VramBytes - ReservedTopBytes) then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('no room in the VRAM window for ');
    DebugWrite(What);
    DebugWrite(' (');
    DebugWriteDecimal(Bytes div 1024);
    DebugWriteLine(' KiB)');
    AmdLogEnd;
    Exit;
  end;
  Gpu^.VramNextFree := Start + Bytes;
  Piece.Offset := Start;
  Piece.Bytes := Bytes;
  Piece.McAddress := Gpu^.VramMcBase + Start;
  Piece.Cpu := Gpu^.VramWindow + Start;
  ZeroMemory(Piece.Cpu, Bytes);
  if Gpu^.Options.Verbose then
  begin
    AmdLogBegin(Gpu);
    DebugWrite(What);
    DebugWrite(': VRAM 0x');
    DebugWriteHex(Start, 1);
    DebugWrite(', ');
    DebugWriteDecimal(Bytes div 1024);
    DebugWriteLine(' KiB');
    AmdLogEnd;
  end;
  Result := True;
end;

end.
