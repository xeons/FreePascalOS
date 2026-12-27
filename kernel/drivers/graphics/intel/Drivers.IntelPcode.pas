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

  The mailbox protocol follows Linux's drivers/gpu/drm/i915/intel_pcode.c
  (__snb_pcode_rw, gen7_check_mailbox_status) and
  include/drm/intel/intel_pcode_regs.h:

  Copyright 2013-2021 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}
{
  The power controller's mailbox (pcode, docs/architecture/intel-graphics-gen9.md,
  "Watermarks"): a command in GEN6_PCODE_MAILBOX with the ready bit,
  its data in GEN6_PCODE_DATA and DATA1; the controller clears the ready
  bit when done and leaves an error code in the low byte. Waits up to
  500 microseconds spinning, then up to 20 ms asleep (snb_pcode_read's
  timeouts): passive level, callers serialize (the bring-up thread).
}
unit Drivers.IntelPcode;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

const
  { GEN9_PCODE_READ_MEM_LATENCY: data 0 asks levels 0-3, 1 levels 4-7,
    a byte each (microseconds). }
  PcodeReadMemoryLatency = $6;

{ snb_pcode_read: Command with Data (and Data1) in, the replies out;
  False when the mailbox was busy, timed out or reported an error. }
function ReadIntelPcode(Gpu: PIntelGpu; Command: LongWord; var Data, Data1: LongWord): Boolean;
{ snb_pcode_write_timeout: the same with a 250 microsecond spin and a
  slow wait of TimeoutMilliseconds; the replies are not needed. }
function WriteIntelPcode(Gpu: PIntelGpu; Command: LongWord; var Data, Data1: LongWord;
  TimeoutMilliseconds: QWord): Boolean;

implementation

uses
  Drivers.IntelMmio;

const
  PcodeMailbox = $138124;
  PcodeData = $138128;
  PcodeData1 = $13812C;
  PcodeReady = LongWord($80000000);
  PcodeErrorMask = $FF;
  PcodeSuccess = 0;
  FastTimeoutMicroseconds = 500;
  SlowTimeoutMilliseconds = 20;
  WriteFastTimeoutMicroseconds = 250;

function Exchange(Gpu: PIntelGpu; Command: LongWord; var Data, Data1: LongWord;
  FastMicroseconds, SlowMilliseconds: QWord): Boolean;
begin
  if (IntelRead32(Gpu^.Mmio, PcodeMailbox) and PcodeReady) <> 0 then
    Exit(False);
  IntelWrite32(Gpu^.Mmio, PcodeData, Data);
  IntelWrite32(Gpu^.Mmio, PcodeData1, Data1);
  IntelWrite32(Gpu^.Mmio, PcodeMailbox, PcodeReady or Command);
  if not IntelSpinFor(Gpu^.Mmio, PcodeMailbox, PcodeReady, 0, FastMicroseconds) and
     not IntelSleepFor(Gpu^.Mmio, PcodeMailbox, PcodeReady, 0, SlowMilliseconds) then
    Exit(False);
  Data := IntelRead32(Gpu^.Mmio, PcodeData);
  Data1 := IntelRead32(Gpu^.Mmio, PcodeData1);
  Result := (IntelRead32(Gpu^.Mmio, PcodeMailbox) and PcodeErrorMask) = PcodeSuccess;
end;

function ReadIntelPcode(Gpu: PIntelGpu; Command: LongWord; var Data, Data1: LongWord): Boolean;
begin
  Result := Exchange(Gpu, Command, Data, Data1, FastTimeoutMicroseconds, SlowTimeoutMilliseconds);
end;

function WriteIntelPcode(Gpu: PIntelGpu; Command: LongWord; var Data, Data1: LongWord;
  TimeoutMilliseconds: QWord): Boolean;
begin
  Result := Exchange(Gpu, Command, Data, Data1, WriteFastTimeoutMicroseconds, TimeoutMilliseconds);
end;

end.
