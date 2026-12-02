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

  The handshake follows Linux's drivers/gpu/drm/i915/intel_uncore.c
  (fw_domain_wait_ack_clear, fw_domain_get, fw_domain_wait_ack_set,
  fw_domain_put):

  Copyright 2013 Intel Corporation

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
  Forcewake (docs/Graphics.md, "GT: memory, engines, submission"): the
  GT's power domains (render, the GT's common part; the media boxes
  later) sleep in RC6 and their registers read as zeros then; the driver
  holds them awake while it uses them. A domain is woken by setting the
  kernel's bit in its masked request register and waiting for the same
  bit in its acknowledgement register (50 ms at most; the old ack is
  waited away first), and let sleep by clearing the request. Holds are
  counted; the first wakes, the last lets sleep. Passive level.
}
unit Drivers.IntelForcewake;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Wakes the render and GT domains (counted); False (logged) if one did
  not acknowledge in time (the hold is not taken then). }
function AcquireIntelForcewake(Gpu: PIntelGpu): Boolean;
procedure ReleaseIntelForcewake(Gpu: PIntelGpu);

implementation

uses
  Kernel.Mutex,
  Debug.Output,
  Drivers.IntelRegisters,
  Drivers.IntelMmio;

const
  AcknowledgeTimeoutMicroseconds = 50000;

type
  TForcewakeDomain = record
    Name: PChar;
    Request: LongWord;
    Acknowledge: LongWord;
  end;

const
  Domains: array[0..1] of TForcewakeDomain = (
    (Name: 'render'; Request: ForcewakeRenderRequest; Acknowledge: ForcewakeRenderAcknowledge),
    (Name: 'GT'; Request: ForcewakeGtRequest; Acknowledge: ForcewakeGtAcknowledge));

procedure LogTimeout(const Domain: TForcewakeDomain; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('forcewake ');
  DebugWrite(Domain.Name);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function WakeDomain(Gpu: PIntelGpu; const Domain: TForcewakeDomain): Boolean;
begin
  if not IntelSpinFor(Gpu^.Mmio, Domain.Acknowledge, ForcewakeKernel, 0, AcknowledgeTimeoutMicroseconds) then
    LogTimeout(Domain, 'the previous acknowledgement did not clear');
  IntelWrite32(Gpu^.Mmio, Domain.Request, MaskedBitEnable(ForcewakeKernel));
  Result := IntelSpinFor(Gpu^.Mmio, Domain.Acknowledge, ForcewakeKernel, ForcewakeKernel,
    AcknowledgeTimeoutMicroseconds);
  if not Result then
  begin
    LogTimeout(Domain, 'no acknowledgement in 50 ms');
    IntelWrite32(Gpu^.Mmio, Domain.Request, MaskedBitDisable(ForcewakeKernel));
  end;
end;

function AcquireIntelForcewake(Gpu: PIntelGpu): Boolean;
var
  Index: LongInt;
  Undo: LongInt;
begin
  AcquireMutex(Gpu^.ForcewakeLock);
  Result := True;
  if Gpu^.ForcewakeHolds = 0 then
    for Index := Low(Domains) to High(Domains) do
      if not WakeDomain(Gpu, Domains[Index]) then
      begin
        for Undo := Low(Domains) to Index - 1 do
          IntelWrite32(Gpu^.Mmio, Domains[Undo].Request, MaskedBitDisable(ForcewakeKernel));
        Result := False;
        Break;
      end;
  if Result then
    Inc(Gpu^.ForcewakeHolds);
  ReleaseMutex(Gpu^.ForcewakeLock);
end;

procedure ReleaseIntelForcewake(Gpu: PIntelGpu);
var
  Index: LongInt;
begin
  AcquireMutex(Gpu^.ForcewakeLock);
  if Gpu^.ForcewakeHolds > 0 then
  begin
    Dec(Gpu^.ForcewakeHolds);
    if Gpu^.ForcewakeHolds = 0 then
      for Index := Low(Domains) to High(Domains) do
        IntelWrite32(Gpu^.Mmio, Domains[Index].Request, MaskedBitDisable(ForcewakeKernel));
  end;
  ReleaseMutex(Gpu^.ForcewakeLock);
end;

end.
