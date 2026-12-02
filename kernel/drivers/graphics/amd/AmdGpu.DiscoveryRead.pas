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
  Reading the IP discovery binary out of an AMD GPU's VRAM (docs/
  Graphics.md, "Chip facts come from IP discovery"): wait for the
  firmware to have put it there (MP0's C2PMSG_33 bit 31, at most two
  seconds), take VRAM's size from RCC_CONFIG_MEMSIZE, look 64 KiB below
  the top for the signature (else where DRIVER_SCRATCH_0..2 say), copy
  it through the MM_INDEX window and parse it (AmdGpu.Discovery). Only
  registers at the same place on every chip are used, before anything
  else is known. Also used by the hardware report (AmdGpu.Report).

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_discovery.c
  (amdgpu_discovery_get_tmr_info, amdgpu_discovery_read_binary_from_mem),
  which carries this notice:

  Copyright 2018 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.DiscoveryRead;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

const
  { The most bytes a discovery binary may take (DRIVER_SCRATCH_2 can say
    more than the default 10 KiB). }
  MaximumDiscoveryReadBytes = 64 * 1024;

{ Reads the binary into Gpu^.DiscoveryRaw (kernel memory) and sets
  Gpu^.VramBytes; False, logged, when it is not there. Logs nothing on
  success: AmdGpu.Identify does. Quiet: no log lines (the report). }
function ReadDiscoveryBinary(Gpu: PAmdGpu; Quiet: Boolean): Boolean;

implementation

uses
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Scheduler,
  Debug.Output,
  AmdGpu.Discovery,
  AmdGpu.Registers,
  AmdGpu.Log;

const
  FirmwareReadyBit = $80000000;
  FirmwareReadyWaitMilliseconds = 2000;

procedure Say(Gpu: PAmdGpu; Quiet: Boolean; Text: PChar);
begin
  if not Quiet then
    AmdLog(Gpu, Text);
end;

{ IFWI (the firmware's start) has finished once bit 31 of C2PMSG_33 is
  set: within 60-100 ms of power on, long before an operating system
  starts, so this waits only on a hot-plugged card. }
procedure WaitForFirmwareStart(Gpu: PAmdGpu; Quiet: Boolean);
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + FirmwareReadyWaitMilliseconds;
  while (ReadRegisterDword(Gpu, AmdMp0C2pMessage33Fixed) and FirmwareReadyBit) = 0 do
  begin
    if UptimeMilliseconds > Deadline then
    begin
      Say(Gpu, Quiet, 'the firmware has not said it finished starting (C2PMSG_33); reading discovery anyway');
      Exit;
    end;
    SleepMilliseconds(1);
  end;
end;

function ReadSignature(Gpu: PAmdGpu; Offset: QWord): LongWord;
begin
  Result := 0;
  AccessVramThroughWindow(Gpu, Offset, @Result, 4, False);
end;

function ReadDiscoveryBinary(Gpu: PAmdGpu; Quiet: Boolean): Boolean;
var
  MemorySizeMib: LongWord;
  Offset: QWord;
  Bytes: LongWord;
  ScratchBytes: LongWord;
begin
  Result := False;
  WaitForFirmwareStart(Gpu, Quiet);
  MemorySizeMib := ReadRegisterDword(Gpu, AmdRccConfigMemsizeFixed);
  if MemorySizeMib = AmdUnreachableValue then
  begin
    Say(Gpu, Quiet, 'RCC_CONFIG_MEMSIZE reads all ones: the card does not answer');
    Exit;
  end;
  Gpu^.VramBytes := QWord(MemorySizeMib) shl 20;
  Gpu^.Posted := MemorySizeMib <> 0;
  if MemorySizeMib = 0 then
  begin
    Say(Gpu, Quiet, 'RCC_CONFIG_MEMSIZE is 0: the card is not posted (or its discovery table is in system memory)');
    Exit;
  end;
  Bytes := AmdDiscoveryBytes;
  Offset := Gpu^.VramBytes - AmdDiscoveryOffsetFromTop;
  if ReadSignature(Gpu, Offset) <> AmdDiscoveryBinarySignature then
  begin
    { The firmware says where it put it. }
    ScratchBytes := ReadRegisterDword(Gpu, AmdDriverScratch2);
    if (ScratchBytes = 0) or (ScratchBytes = AmdUnreachableValue) then
    begin
      Say(Gpu, Quiet, 'no discovery signature 64 KiB below the top of VRAM, and DRIVER_SCRATCH_2 names no other place');
      Exit;
    end;
    Offset := (QWord(ReadRegisterDword(Gpu, AmdDriverScratch1)) shl 32) or ReadRegisterDword(Gpu, AmdDriverScratch0);
    Bytes := ScratchBytes;
    if (Bytes > MaximumDiscoveryReadBytes) or (Offset + Bytes > Gpu^.VramBytes) then
    begin
      Say(Gpu, Quiet, 'DRIVER_SCRATCH names a discovery table outside VRAM or too large');
      Exit;
    end;
  end;
  Bytes := (Bytes + 3) and not LongWord(3);
  if Gpu^.DiscoveryRaw <> nil then
    FreeKernelMemory(Gpu^.DiscoveryRaw);
  Gpu^.DiscoveryRaw := AllocateZeroedKernelMemory(Bytes);
  if Gpu^.DiscoveryRaw = nil then
    Exit;
  AccessVramThroughWindow(Gpu, Offset, PLongWord(Gpu^.DiscoveryRaw), Bytes, False);
  Gpu^.DiscoveryRawBytes := Bytes;
  Result := True;
end;

end.
