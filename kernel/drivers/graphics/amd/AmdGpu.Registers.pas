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
  Reading and writing an AMD GPU's registers (docs/architecture/amd-graphics.md, "The AMD
  driver"): by dword offset in the register BAR, by IP block (the
  block's segment base from IP discovery plus the register's offset,
  Linux's SOC15_REG_OFFSET), VRAM through the MM_INDEX/MM_INDEX_HI/
  MM_DATA window (which works before anything is set up), and waits for
  a register to show a value, each with a timeout and a log line naming
  the register and what it held when the wait gave up.

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_device.c
  (amdgpu_device_rreg, amdgpu_device_wreg, amdgpu_device_mm_access) and
  soc15_common.h (SOC15_REG_OFFSET, the wait loops), which carry this
  notice:

  Copyright 2008 Advanced Micro Devices, Inc.
  Copyright 2008 Red Hat Inc.
  Copyright 2009 Jerome Glisse.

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
unit AmdGpu.Registers;

{$mode objfpc}

interface

uses
  AmdGpu.RegisterTypes,
  AmdGpu.Discovery,
  AmdGpu.Device;

const
  { Registers at the same dword offset on every chip (amdgpu_discovery.c). }
  AmdMmIndex = $0;
  AmdMmData = $1;
  AmdMmIndexHigh = $6;
  AmdDriverScratch0 = $94;
  AmdDriverScratch1 = $95;
  AmdDriverScratch2 = $96;
  AmdRccConfigMemsizeFixed = $DE3;
  AmdMp0C2pMessage33Fixed = $16061;
  AmdIpDiscoveryVersionFixed = $16A00;

  { What a read of a register the BAR does not reach gives. }
  AmdUnreachableValue = $FFFFFFFF;

{ The register at dword Offset of the BAR (an absolute offset). }
function ReadRegisterDword(Gpu: PAmdGpu; Offset: LongWord): LongWord;
procedure WriteRegisterDword(Gpu: PAmdGpu; Offset: LongWord; Value: LongWord);

{ The absolute dword offset of Register of Block's instance, or False
  when discovery gave the block no such segment. }
function AmdRegisterOffset(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance: LongWord; const Register: TAmdRegister;
  out Offset: LongWord): Boolean;

{ Register of instance 0 of Block (AmdUnreachableValue when it has no
  base); writes to a register without a base are dropped and logged. }
function ReadIpRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister): LongWord;
procedure WriteIpRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister; Value: LongWord);
function ReadIpInstanceRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance: LongWord;
  const Register: TAmdRegister): LongWord;
procedure WriteIpInstanceRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance: LongWord;
  const Register: TAmdRegister; Value: LongWord);
{ Read, change Field, write back. }
procedure WriteIpRegisterField(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister;
  const Field: TAmdRegisterField; FieldValue: LongWord);

{ Waits until (Register and Mask) = Expected, polling, at most
  TimeoutMilliseconds; on a timeout logs What with the value seen and
  returns False. }
function WaitForIpRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister; Mask, Expected: LongWord;
  TimeoutMilliseconds: LongWord; What: PChar): Boolean;

{ Copies Bytes (a multiple of 4) of VRAM from Offset through the
  MM_INDEX window into Buffer, or the other way with WriteToVram. }
procedure AccessVramThroughWindow(Gpu: PAmdGpu; Offset: QWord; Buffer: PLongWord; Bytes: LongWord;
  WriteToVram: Boolean);

implementation

uses
  Runtime.Atomic,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Kernel.Scheduler,
  Debug.Output,
  AmdGpu.Log;

{ The register access itself, ordered against the processor's other
  memory accesses (the registers are mapped uncached). }
function RawRead(Gpu: PAmdGpu; Offset: LongWord): LongWord;
begin
  Result := Gpu^.Registers[Offset];
  FullMemoryBarrier;
end;

procedure RawWrite(Gpu: PAmdGpu; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  Gpu^.Registers[Offset] := Value;
end;

function ReachedByBar(Gpu: PAmdGpu; Offset: LongWord): Boolean;
begin
  Result := (Gpu^.Registers <> nil) and (QWord(Offset) * 4 + 4 <= Gpu^.RegistersBytes);
end;

function ReadRegisterDword(Gpu: PAmdGpu; Offset: LongWord): LongWord;
begin
  if not ReachedByBar(Gpu, Offset) then
    Exit(AmdUnreachableValue);
  Result := RawRead(Gpu, Offset);
end;

procedure WriteRegisterDword(Gpu: PAmdGpu; Offset: LongWord; Value: LongWord);
begin
  if not ReachedByBar(Gpu, Offset) then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('write to register 0x');
    DebugWriteHex(Offset, 1);
    DebugWriteLine(' outside the register BAR dropped');
    AmdLogEnd;
    Exit;
  end;
  if Gpu^.Options.Verbose then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('write 0x');
    DebugWriteHex(Value, 8);
    DebugWrite(' to 0x');
    DebugWriteHex(Offset, 5);
    DebugWriteLine('');
    AmdLogEnd;
  end;
  RawWrite(Gpu, Offset, Value);
end;

function AmdRegisterOffset(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance: LongWord; const Register: TAmdRegister;
  out Offset: LongWord): Boolean;
var
  Base: LongWord;
begin
  Result := AmdRegisterBase(Gpu, Block, Instance, Register.Segment, Base);
  if Result then
    Offset := Base + Register.Offset
  else
    Offset := 0;
end;

procedure SayNoBase(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister);
begin
  AmdLogBegin(Gpu);
  DebugWrite('no base for a register of ');
  DebugWrite(AmdIpBlockName(Block));
  DebugWrite(' (segment ');
  DebugWriteDecimal(Register.Segment);
  DebugWrite(', offset 0x');
  DebugWriteHex(Register.Offset, 1);
  DebugWriteLine(')');
  AmdLogEnd;
end;

function ReadIpInstanceRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance: LongWord;
  const Register: TAmdRegister): LongWord;
var
  Offset: LongWord;
begin
  if not AmdRegisterOffset(Gpu, Block, Instance, Register, Offset) then
    Exit(AmdUnreachableValue);
  Result := ReadRegisterDword(Gpu, Offset);
end;

procedure WriteIpInstanceRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance: LongWord;
  const Register: TAmdRegister; Value: LongWord);
var
  Offset: LongWord;
begin
  if not AmdRegisterOffset(Gpu, Block, Instance, Register, Offset) then
  begin
    SayNoBase(Gpu, Block, Register);
    Exit;
  end;
  WriteRegisterDword(Gpu, Offset, Value);
end;

function ReadIpRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister): LongWord;
begin
  Result := ReadIpInstanceRegister(Gpu, Block, 0, Register);
end;

procedure WriteIpRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister; Value: LongWord);
begin
  WriteIpInstanceRegister(Gpu, Block, 0, Register, Value);
end;

procedure WriteIpRegisterField(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister;
  const Field: TAmdRegisterField; FieldValue: LongWord);
begin
  WriteIpRegister(Gpu, Block, Register, SetRegisterField(ReadIpRegister(Gpu, Block, Register), Field, FieldValue));
end;

function WaitForIpRegister(Gpu: PAmdGpu; Block: TAmdIpBlock; const Register: TAmdRegister; Mask, Expected: LongWord;
  TimeoutMilliseconds: LongWord; What: PChar): Boolean;
var
  Deadline: QWord;
  Value: LongWord;
  Polls: LongWord;
begin
  Deadline := UptimeMilliseconds + TimeoutMilliseconds;
  Polls := 0;
  repeat
    Value := ReadIpRegister(Gpu, Block, Register);
    if (Value and Mask) = Expected then
      Exit(True);
    Inc(Polls);
    { Spin briefly first (most waits end within microseconds), then
      sleep between polls. }
    if Polls > 1000 then
      SleepMilliseconds(1);
  until UptimeMilliseconds > Deadline;
  AmdLogBegin(Gpu);
  DebugWrite('timed out after ');
  DebugWriteDecimal(TimeoutMilliseconds);
  DebugWrite(' ms waiting for ');
  DebugWrite(What);
  DebugWrite(': ');
  DebugWrite(AmdIpBlockName(Block));
  DebugWrite(' register 0x');
  DebugWriteHex(Register.Offset, 1);
  DebugWrite(' is 0x');
  DebugWriteHex(Value, 8);
  DebugWrite(', wanted 0x');
  DebugWriteHex(Expected, 8);
  DebugWrite(' under mask 0x');
  DebugWriteHex(Mask, 8);
  DebugWriteLine('');
  AmdLogEnd;
  Result := False;
end;

procedure AccessVramThroughWindow(Gpu: PAmdGpu; Offset: QWord; Buffer: PLongWord; Bytes: LongWord;
  WriteToVram: Boolean);
var
  Previous: TPriorityLevel;
  Position: QWord;
  Last: QWord;
  High: Int64;
  Index: LongWord;
begin
  if Gpu^.Registers = nil then
    Exit;
  Previous := AcquireSpinLock(Gpu^.IndexLock);
  Position := Offset;
  Last := Offset + Bytes;
  Index := 0;
  while Position < Last do
  begin
    High := Int64(Position shr 31);
    RawWrite(Gpu, AmdMmIndex, LongWord(Position and $7FFFFFFF) or $80000000);
    if High <> Gpu^.MemoryIndexHigh then
    begin
      RawWrite(Gpu, AmdMmIndexHigh, LongWord(High));
      Gpu^.MemoryIndexHigh := High;
    end;
    if WriteToVram then
      RawWrite(Gpu, AmdMmData, Buffer[Index])
    else
      Buffer[Index] := RawRead(Gpu, AmdMmData);
    Inc(Index);
    Position := Position + 4;
  end;
  ReleaseSpinLock(Gpu^.IndexLock, Previous);
end;

end.
