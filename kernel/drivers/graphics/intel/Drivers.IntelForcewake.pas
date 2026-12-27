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
  Forcewake (docs/architecture/intel-graphics.md, "GT: memory, engines, submission"): the
  GT's power domains (render, the GT's common part, each media box) sleep
  in RC6 and their registers read as zeros then; the driver holds them
  awake while it uses them. A domain is woken by setting the kernel's bit
  in its masked request register and waiting for the same bit in its
  acknowledgement register (50 ms at most; the old ack is waited away
  first), and let sleep by clearing the request. Holds are counted per
  domain; the first wakes, the last lets sleep. The media boxes' domains
  are only touched when their engines are present (Gpu^.EngineMask).
  Gen9 has the render and GT domains at the same registers and a single
  media domain (FORCEWAKE_MEDIA_GEN9) in place of the media boxes'.
  Passive level.
}
unit Drivers.IntelForcewake;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Wakes Domains (counted); False (logged) if one did not acknowledge in
  time (no hold is taken then). }
function AcquireIntelForcewakeDomains(Gpu: PIntelGpu; Domains: TIntelForcewakeDomains): Boolean;
procedure ReleaseIntelForcewakeDomains(Gpu: PIntelGpu; Domains: TIntelForcewakeDomains);
{ Every domain present (render, GT and the media boxes the GT has). }
function AcquireIntelForcewake(Gpu: PIntelGpu): Boolean;
procedure ReleaseIntelForcewake(Gpu: PIntelGpu);
{ The domains present on this GT. }
function PresentIntelForcewakeDomains(Gpu: PIntelGpu): TIntelForcewakeDomains;
{ The domains held awake now (for the log). }
function HeldIntelForcewakeDomains(Gpu: PIntelGpu): TIntelForcewakeDomains;

implementation

uses
  Kernel.Mutex,
  Debug.Output,
  Drivers.IntelRegisters,
  Drivers.IntelGtIdentity,
  Drivers.IntelMmio;

const
  AcknowledgeTimeoutMicroseconds = 50000;

type
  TForcewakeRegisters = record
    Name: PChar;
    Request: LongWord;
    Acknowledge: LongWord;
  end;

const
  Registers: array[TIntelForcewakeDomain] of TForcewakeRegisters = (
    (Name: 'render'; Request: ForcewakeRenderRequest; Acknowledge: ForcewakeRenderAcknowledge),
    (Name: 'GT'; Request: ForcewakeGtRequest; Acknowledge: ForcewakeGtAcknowledge),
    (Name: 'vdbox0'; Request: ForcewakeVideoRequestBase; Acknowledge: ForcewakeVideoAcknowledgeBase),
    (Name: 'vdbox2'; Request: ForcewakeVideoRequestBase + 2 * 4; Acknowledge: ForcewakeVideoAcknowledgeBase + 2 * 4),
    (Name: 'vebox0'; Request: ForcewakeVideoEnhancementRequestBase;
      Acknowledge: ForcewakeVideoEnhancementAcknowledgeBase),
    (Name: 'media'; Request: Gen9ForcewakeMediaRequest; Acknowledge: Gen9ForcewakeMediaAcknowledge));

procedure LogTimeout(Domain: TIntelForcewakeDomain; What: PChar; Gpu: PIntelGpu);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('forcewake ');
  DebugWrite(Registers[Domain].Name);
  DebugWrite(': ');
  DebugWrite(What);
  DebugWrite(' (ack 0x');
  DebugWriteHex(IntelRead32(Gpu^.Mmio, Registers[Domain].Acknowledge), 8);
  DebugWriteLine(')');
  DebugEndMessage;
end;

function WakeDomain(Gpu: PIntelGpu; Domain: TIntelForcewakeDomain): Boolean;
begin
  if not IntelSpinFor(Gpu^.Mmio, Registers[Domain].Acknowledge, ForcewakeKernel, 0,
     AcknowledgeTimeoutMicroseconds) then
    LogTimeout(Domain, 'the previous acknowledgement did not clear', Gpu);
  IntelWrite32(Gpu^.Mmio, Registers[Domain].Request, MaskedBitEnable(ForcewakeKernel));
  Result := IntelSpinFor(Gpu^.Mmio, Registers[Domain].Acknowledge, ForcewakeKernel, ForcewakeKernel,
    AcknowledgeTimeoutMicroseconds);
  if not Result then
  begin
    LogTimeout(Domain, 'no acknowledgement in 50 ms', Gpu);
    IntelWrite32(Gpu^.Mmio, Registers[Domain].Request, MaskedBitDisable(ForcewakeKernel));
  end;
end;

procedure SleepDomain(Gpu: PIntelGpu; Domain: TIntelForcewakeDomain);
begin
  IntelWrite32(Gpu^.Mmio, Registers[Domain].Request, MaskedBitDisable(ForcewakeKernel));
end;

function PresentIntelForcewakeDomains(Gpu: PIntelGpu): TIntelForcewakeDomains;
begin
  Result := [ForcewakeRender, ForcewakeGt];
  { intel_uncore_fw_domains_init: Gen9 and Gen10 have render, GT and one
    media domain whatever engines the fuses leave. }
  if Gpu^.Facts.GraphicsVersion < 11 then
    Exit(Result + [ForcewakeMedia]);
  if (Gpu^.EngineMask and IntelEngineVideo0) <> 0 then
    Include(Result, ForcewakeVideo0);
  if (Gpu^.EngineMask and IntelEngineVideo2) <> 0 then
    Include(Result, ForcewakeVideo2);
  if (Gpu^.EngineMask and IntelEngineVideoEnhancement0) <> 0 then
    Include(Result, ForcewakeVideoEnhancement0);
end;

function HeldIntelForcewakeDomains(Gpu: PIntelGpu): TIntelForcewakeDomains;
var
  Domain: TIntelForcewakeDomain;
begin
  Result := [];
  for Domain := Low(TIntelForcewakeDomain) to High(TIntelForcewakeDomain) do
    if Gpu^.ForcewakeHolds[Domain] > 0 then
      Include(Result, Domain);
end;

function AcquireIntelForcewakeDomains(Gpu: PIntelGpu; Domains: TIntelForcewakeDomains): Boolean;
var
  Domain: TIntelForcewakeDomain;
  Undo: TIntelForcewakeDomain;
begin
  Result := True;
  AcquireMutex(Gpu^.ForcewakeLock);
  for Domain := Low(TIntelForcewakeDomain) to High(TIntelForcewakeDomain) do
  begin
    if not (Domain in Domains) then
      Continue;
    if (Gpu^.ForcewakeHolds[Domain] = 0) and not WakeDomain(Gpu, Domain) then
    begin
      { Undo the holds taken so far. }
      for Undo := Low(TIntelForcewakeDomain) to High(TIntelForcewakeDomain) do
      begin
        if Undo = Domain then
          Break;
        if not (Undo in Domains) then
          Continue;
        Dec(Gpu^.ForcewakeHolds[Undo]);
        if Gpu^.ForcewakeHolds[Undo] = 0 then
          SleepDomain(Gpu, Undo);
      end;
      Result := False;
      Break;
    end;
    Inc(Gpu^.ForcewakeHolds[Domain]);
  end;
  ReleaseMutex(Gpu^.ForcewakeLock);
end;

procedure ReleaseIntelForcewakeDomains(Gpu: PIntelGpu; Domains: TIntelForcewakeDomains);
var
  Domain: TIntelForcewakeDomain;
begin
  AcquireMutex(Gpu^.ForcewakeLock);
  for Domain := Low(TIntelForcewakeDomain) to High(TIntelForcewakeDomain) do
    if (Domain in Domains) and (Gpu^.ForcewakeHolds[Domain] > 0) then
    begin
      Dec(Gpu^.ForcewakeHolds[Domain]);
      if Gpu^.ForcewakeHolds[Domain] = 0 then
        SleepDomain(Gpu, Domain);
    end;
  ReleaseMutex(Gpu^.ForcewakeLock);
end;

function AcquireIntelForcewake(Gpu: PIntelGpu): Boolean;
begin
  Result := AcquireIntelForcewakeDomains(Gpu, PresentIntelForcewakeDomains(Gpu));
end;

procedure ReleaseIntelForcewake(Gpu: PIntelGpu);
begin
  ReleaseIntelForcewakeDomains(Gpu, PresentIntelForcewakeDomains(Gpu));
end;

end.
