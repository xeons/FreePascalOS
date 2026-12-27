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

  The display power domains' use follows Linux's
  drivers/gpu/drm/i915/display/intel_display_power.c
  (intel_display_power_get/put/put_async, the async put work,
  intel_display_power_init_hw, intel_display_power_enable,
  intel_display_power_sanitize_state) and intel_display_power_well.c
  (bxt_verify_dpio_phy_power_wells):

  Copyright 2019-2022 Intel Corporation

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
  Gen9 LP's display power wells on the hardware
  (docs/architecture/intel-graphics-gen9.md, "Display power wells"):
  Drivers.IntelGen9DisplayCore's sequences bound to the registers, the
  PHYs, CDCLK and the DMC, under the Gen9 power lock. Users take domains
  (a lit pipe its pipe, transcoder, lanes and IO; an AUX transfer its
  channel; GMBUS; display audio; the awake GT) and give them back; an
  AUX channel's and the GT's are given back 100 ms later (put_async),
  by the power thread. Passive level throughout; the lock is a leaf
  (nothing here takes another driver lock).
}
unit Drivers.IntelGen9Power;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelGen9PowerMap;

{ The boot's display power: the map, bxt_display_core_init, every INIT
  well on, the BIOS's requests taken over, the display clock gating
  workarounds; logged. False if power well 1 is not on. }
function StartGen9DisplayPower(Gpu: PIntelGpu): Boolean;
{ The wells are managed (Gen9 LP after StartGen9DisplayPower). }
function Gen9PowerReady(Gpu: PIntelGpu): Boolean;
{ A domain taken and given back (nothing when the wells are not
  managed); ReleaseGen9PowerLater gives it back after 100 ms unless it
  is taken again meanwhile. }
procedure AcquireGen9Power(Gpu: PIntelGpu; Domain: TGen9PowerDomain);
procedure ReleaseGen9Power(Gpu: PIntelGpu; Domain: TGen9PowerDomain);
procedure ReleaseGen9PowerLater(Gpu: PIntelGpu; Domain: TGen9PowerDomain);
{ The domains a lit pipe holds (the new ones taken before the old ones
  are given back), and all given back. }
procedure HoldGen9PipePower(Gpu: PIntelGpu; Pipe: LongInt; const Domains: TGen9PowerDomains);
procedure ReleaseGen9PipePower(Gpu: PIntelGpu; Pipe: LongInt);
{ intel_display_power_enable after the readout and first commit (and
  after a resume): the INIT reference dropped, the wells left on
  without users turned off (intel_display_power_sanitize_state); logged
  with What. }
procedure FinishGen9PowerInit(Gpu: PIntelGpu; What: PChar);
{ The same after a resume, 100 ms later (by the power thread, which
  logs the wells then): the KMS core's recommit, which follows the
  resume, takes what the lit pipes need first. }
procedure ReleaseGen9PowerInitLater(Gpu: PIntelGpu);
{ intel_display_power_disable: every INIT well on again (the suspend's
  start). }
procedure HoldGen9PowerForSuspend(Gpu: PIntelGpu);
{ intel_display_power_suspend_late (the core uninitialized, DC9) and
  intel_display_power_resume_early (DC9 left, the core initialized
  again with INIT held). }
procedure SuspendGen9DisplayPower(Gpu: PIntelGpu);
procedure ResumeGen9DisplayPower(Gpu: PIntelGpu);
{ Whether a domain's wells are all on now. }
function Gen9PowerEnabled(Gpu: PIntelGpu; Domain: TGen9PowerDomain): Boolean;

implementation

uses
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Clock,
  Processes.Thread,
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelInterrupts,
  Drivers.IntelBroxtonPhy,
  Drivers.IntelGen9Cdclk,
  Drivers.IntelDmc,
  Drivers.IntelGen9DcStates,
  Drivers.IntelGen9DisplayCore;

const
  AsyncPutMilliseconds = 100;
  PowerThreadPriority = 12;
  NanosecondsPerMillisecond = 1000000;
  NoTimeout = High(QWord);

var
  { What the power thread logs after its next flush (nil: nothing). }
  InitReleaseReport: PChar;

{ --- The register access and the hooks ------------------------------------------ }

function AccessRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := IntelRead32(PIntelGpu(Context)^.Mmio, Offset);
end;

procedure AccessWrite(Context: Pointer; Offset, Value: LongWord);
begin
  IntelWrite32(PIntelGpu(Context)^.Mmio, Offset, Value);
end;

function AccessWait(Context: Pointer; Offset, Mask, Value, Microseconds: LongWord): Boolean;
begin
  Result := IntelSpinFor(PIntelGpu(Context)^.Mmio, Offset, Mask, Value, Microseconds);
end;

procedure AccessDelay(Context: Pointer; Microseconds: LongWord);
begin
  IntelDelayMicroseconds(Microseconds);
end;

procedure AccessNote(Context: Pointer; What: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('display power: ');
  DebugWrite(What);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 8);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure LogProblem(What, Why: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('display power: ');
  DebugWrite(What);
  DebugWrite(': ');
  DebugWriteLine(Why);
  DebugEndMessage;
end;

procedure HookInitCdclk(Context: Pointer);
var
  Problem: PChar;
begin
  Problem := InitGen9CdclkHardware(PIntelGpu(Context));
  if Problem <> nil then
    LogProblem('CDCLK not initialized', Problem);
end;

procedure HookUninitCdclk(Context: Pointer);
var
  Problem: PChar;
begin
  Problem := UninitGen9CdclkHardware(PIntelGpu(Context));
  if Problem <> nil then
    LogProblem('CDCLK not set to its bypass', Problem);
end;

procedure HookReloadDmc(Context: Pointer);
begin
  ReloadIntelDmc(PIntelGpu(Context));
end;

function HookDmcLoaded(Context: Pointer): Boolean;
begin
  Result := PIntelGpu(Context)^.DmcLoaded;
end;

procedure HookResetPanelPower(Context: Pointer);
var
  Gpu: PIntelGpu;
begin
  Gpu := PIntelGpu(Context);
  { bxt_pps_reset_all: every eDP encoder's sequencer. }
  if Gpu^.Gen9.Panel.Sequencer >= 0 then
    Gpu^.Gen9.Panel.ResetPending := True;
end;

procedure HookInitPhy(Context: Pointer; Phy: LongInt);
begin
  if not InitBroxtonPhy(PIntelGpu(Context), Phy) then
    AccessNote(Context, 'a DDI PHY''s power-up timed out, PHY', LongWord(Phy));
end;

procedure HookUninitPhy(Context: Pointer; Phy: LongInt);
begin
  UninitBroxtonPhy(PIntelGpu(Context), Phy);
end;

function HookPhyEnabled(Context: Pointer; Phy: LongInt): Boolean;
begin
  Result := BroxtonPhyEnabled(PIntelGpu(Context), Phy);
end;

procedure HookPipeInterruptsOn(Context: Pointer; PipeMask: LongWord);
begin
  RestoreIntelPipeInterrupts(PIntelGpu(Context), PipeMask);
end;

procedure HookPipeInterruptsOff(Context: Pointer; PipeMask: LongWord);
begin
  ResetIntelPipeInterrupts(PIntelGpu(Context), PipeMask);
end;

{ bxt_verify_dpio_phy_power_wells: the PHYs in use came back with the
  DMC. }
procedure HookCheckAfterDcExit(Context: Pointer);
var
  Gpu: PIntelGpu;
  Index: LongInt;
  Map: ^TGen9PowerMap;
begin
  Gpu := PIntelGpu(Context);
  Map := @Gpu^.Gen9.Power.Map;
  for Index := 0 to Map^.WellCount - 1 do
    if (Map^.Wells[Index].Kind = Gen9WellDpioCommon) and (Map^.Counts[Index] > 0) and
       not BroxtonPhyEnabled(Gpu, Map^.Wells[Index].Phy) then
      AccessNote(Context, 'a DDI PHY in use did not come back from DC5, PHY', LongWord(Map^.Wells[Index].Phy));
end;

procedure BindPower(Gpu: PIntelGpu);
var
  Power: ^TGen9DisplayPower;
begin
  Power := @Gpu^.Gen9.Power;
  Power^.GeminiLake := Gpu^.Facts.DisplayVersion >= 10;
  InitGen9PowerMap(Power^.Map, Power^.GeminiLake);
  Power^.Access.Context := Gpu;
  Power^.Access.Read := @AccessRead;
  Power^.Access.Write := @AccessWrite;
  Power^.Access.Wait := @AccessWait;
  Power^.Access.Delay := @AccessDelay;
  Power^.Access.Note := @AccessNote;
  Power^.Hooks.Context := Gpu;
  Power^.Hooks.InitCdclk := @HookInitCdclk;
  Power^.Hooks.UninitCdclk := @HookUninitCdclk;
  Power^.Hooks.ReloadDmc := @HookReloadDmc;
  Power^.Hooks.DmcLoaded := @HookDmcLoaded;
  Power^.Hooks.ResetPanelPower := @HookResetPanelPower;
  Power^.Hooks.InitPhy := @HookInitPhy;
  Power^.Hooks.UninitPhy := @HookUninitPhy;
  Power^.Hooks.PhyEnabled := @HookPhyEnabled;
  Power^.Hooks.PipeInterruptsOn := @HookPipeInterruptsOn;
  Power^.Hooks.PipeInterruptsOff := @HookPipeInterruptsOff;
  Power^.Hooks.CheckAfterDcExit := @HookCheckAfterDcExit;
end;

{ --- The users ----------------------------------------------------------------------- }

function Gen9PowerReady(Gpu: PIntelGpu): Boolean;
begin
  Result := Gpu^.Facts.IsGen9LowPower and Gpu^.Gen9.PowerReady;
end;

procedure AcquireGen9Power(Gpu: PIntelGpu; Domain: TGen9PowerDomain);
begin
  if not Gen9PowerReady(Gpu) then
    Exit;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  GetGen9Domain(Gpu^.Gen9.Power, Domain);
  ReleaseMutex(Gpu^.Gen9.PowerLock);
end;

procedure ReleaseGen9Power(Gpu: PIntelGpu; Domain: TGen9PowerDomain);
begin
  if not Gen9PowerReady(Gpu) then
    Exit;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  PutGen9Domain(Gpu^.Gen9.Power, Domain);
  ReleaseMutex(Gpu^.Gen9.PowerLock);
end;

procedure ReleaseGen9PowerLater(Gpu: PIntelGpu; Domain: TGen9PowerDomain);
var
  Wake: Boolean;
begin
  if not Gen9PowerReady(Gpu) then
    Exit;
  if not Gpu^.Gen9.PowerThreadStarted then
  begin
    ReleaseGen9Power(Gpu, Domain);
    Exit;
  end;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  PutGen9PowerDomainAsync(Gpu^.Gen9.Power.Map, Domain);
  Wake := Gpu^.Gen9.AsyncPutDue = 0;
  if Wake then
    Gpu^.Gen9.AsyncPutDue := ClockNanoseconds + AsyncPutMilliseconds * NanosecondsPerMillisecond;
  ReleaseMutex(Gpu^.Gen9.PowerLock);
  if Wake then
    SignalEvent(Gpu^.Gen9.PowerWakeup);
end;

procedure HoldGen9PipePower(Gpu: PIntelGpu; Pipe: LongInt; const Domains: TGen9PowerDomains);
var
  Domain: TGen9PowerDomain;
  Old: TGen9PowerDomains;
begin
  if not Gen9PowerReady(Gpu) or (Pipe < 0) or (Pipe > High(Gpu^.Gen9.PipeDomains)) then
    Exit;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  Old := Gpu^.Gen9.PipeDomains[Pipe];
  for Domain := Low(TGen9PowerDomain) to High(TGen9PowerDomain) do
    if Domain in Domains then
      GetGen9Domain(Gpu^.Gen9.Power, Domain);
  for Domain := High(TGen9PowerDomain) downto Low(TGen9PowerDomain) do
    if Domain in Old then
      PutGen9Domain(Gpu^.Gen9.Power, Domain);
  Gpu^.Gen9.PipeDomains[Pipe] := Domains;
  ReleaseMutex(Gpu^.Gen9.PowerLock);
end;

procedure ReleaseGen9PipePower(Gpu: PIntelGpu; Pipe: LongInt);
begin
  HoldGen9PipePower(Gpu, Pipe, []);
end;

function Gen9PowerEnabled(Gpu: PIntelGpu; Domain: TGen9PowerDomain): Boolean;
begin
  if not Gen9PowerReady(Gpu) then
    Exit(True);
  AcquireMutex(Gpu^.Gen9.PowerLock);
  Result := Gen9PowerDomainEnabled(Gpu^.Gen9.Power.Map, Domain);
  ReleaseMutex(Gpu^.Gen9.PowerLock);
end;

{ --- Logging --------------------------------------------------------------------------- }

type
  TWellSnapshot = record
    Count: LongInt;
    Names: array[0..Gen9MaximumWells - 1] of PChar;
    Counts: array[0..Gen9MaximumWells - 1] of LongInt;
    On_: array[0..Gen9MaximumWells - 1] of Boolean;
    DcState: LongWord;
    Mismatch: PChar;
    Problem: PChar;
    Sanitized: LongInt;
  end;

{ Taken under the lock, logged after it (no message open around I/O). }
procedure TakeSnapshot(Gpu: PIntelGpu; out Snapshot: TWellSnapshot);
var
  Index: LongInt;
  Map: ^TGen9PowerMap;
begin
  Map := @Gpu^.Gen9.Power.Map;
  Snapshot.Count := Map^.WellCount;
  for Index := 0 to Map^.WellCount - 1 do
  begin
    Snapshot.Names[Index] := Map^.Wells[Index].Name;
    Snapshot.Counts[Index] := Map^.Counts[Index];
    Snapshot.On_[Index] := Gen9WellEnabled(@Gpu^.Gen9.Power, Index);
  end;
  Snapshot.DcState := IntelRead32(Gpu^.Mmio, Gen9DcStateRegister);
  Snapshot.Mismatch := VerifyGen9PowerMap(Map^, @Gen9WellEnabled, @Gpu^.Gen9.Power, Snapshot.Problem);
end;

procedure LogSnapshot(const Snapshot: TWellSnapshot; What: PChar);
var
  Index: LongInt;
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('display power wells (');
  DebugWrite(What);
  DebugWrite('):');
  for Index := 0 to Snapshot.Count - 1 do
  begin
    DebugWrite(' ');
    DebugWrite(Snapshot.Names[Index]);
    if Snapshot.On_[Index] then
      DebugWrite(' on')
    else
      DebugWrite(' off');
    if Snapshot.Counts[Index] > 0 then
    begin
      DebugWrite('/');
      DebugWriteDecimal(Snapshot.Counts[Index]);
    end;
  end;
  DebugWrite('; DC_STATE_EN 0x');
  DebugWriteHex(Snapshot.DcState, 2);
  if Snapshot.Sanitized > 0 then
  begin
    DebugWrite('; ');
    DebugWriteDecimal(Snapshot.Sanitized);
    DebugWrite(' left on unused by the firmware turned off');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  if Snapshot.Mismatch <> nil then
    LogProblem(Snapshot.Mismatch, Snapshot.Problem);
end;

{ --- The delayed puts ------------------------------------------------------------ }

procedure RunPowerThread(Context: Pointer);
var
  Gpu: PIntelGpu;
  Report: PChar;
  Snapshot: TWellSnapshot;
  Due: QWord;
  Now: QWord;
  Timeout: QWord;
begin
  Gpu := PIntelGpu(Context);
  repeat
    AcquireMutex(Gpu^.Gen9.PowerLock);
    Due := Gpu^.Gen9.AsyncPutDue;
    Now := ClockNanoseconds;
    Report := nil;
    if (Due <> 0) and (Now >= Due) then
    begin
      FlushGen9AsyncPuts(Gpu^.Gen9.Power.Map, @SwitchGen9Well, @Gpu^.Gen9.Power);
      Gpu^.Gen9.AsyncPutDue := 0;
      Due := 0;
      if InitReleaseReport <> nil then
      begin
        Report := InitReleaseReport;
        InitReleaseReport := nil;
        TakeSnapshot(Gpu, Snapshot);
        Snapshot.Sanitized := 0;
      end;
    end;
    ReleaseMutex(Gpu^.Gen9.PowerLock);
    if Report <> nil then
      LogSnapshot(Snapshot, Report);
    if Due = 0 then
      Timeout := NoTimeout
    else
      Timeout := (Due - Now) div NanosecondsPerMillisecond + 1;
    WaitForEventWithOptions(Gpu^.Gen9.PowerWakeup, Timeout, False);
  until Gpu^.ThreadsStopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Gpu^.Gen9.PowerEnded);
end;

{ --- Boot, suspend, resume --------------------------------------------------------------- }

function StartGen9DisplayPower(Gpu: PIntelGpu): Boolean;
var
  Snapshot: TWellSnapshot;
begin
  InitializeMutex(Gpu^.Gen9.PowerLock);
  InitializeEvent(Gpu^.Gen9.PowerWakeup, EventKindSynchronization, False);
  InitializeEvent(Gpu^.Gen9.PowerEnded, EventKindNotification, False);
  BindPower(Gpu);
  AcquireMutex(Gpu^.Gen9.PowerLock);
  { The firmware may have left DC states on: tracked as they are (Linux
    starts from 0 and warns). }
  SanitizeGen9DcState(Gpu^.Gen9.Power.Map, Gpu^.Gen9.Power.Access);
  InitGen9DisplayPowerHardware(Gpu^.Gen9.Power, False);
  ApplyGen9DisplayClockGating(Gpu^.Gen9.Power.Access, Gpu^.Gen9.Power.GeminiLake);
  Result := Gen9WellEnabled(@Gpu^.Gen9.Power, Gen9WellIndex(Gpu^.Gen9.Power.Map, Gen9WellIdPw1));
  TakeSnapshot(Gpu, Snapshot);
  Snapshot.Sanitized := 0;
  Gpu^.Gen9.PowerReady := True;
  ReleaseMutex(Gpu^.Gen9.PowerLock);
  Gpu^.Gen9.PowerThreadStarted := CreateSystemThread(@RunPowerThread, Gpu, PowerThreadPriority, 'IntelPower',
    False) <> nil;
  LogSnapshot(Snapshot, 'display core initialized, INIT held');
  if not Result then
    LogProblem('power well 1', 'it did not come on');
end;

procedure FinishGen9PowerInit(Gpu: PIntelGpu; What: PChar);
var
  Snapshot: TWellSnapshot;
  Sanitized: LongInt;
begin
  if not Gen9PowerReady(Gpu) then
    Exit;
  { intel_dmc_init's runtime PM reference: without the DMC (no DC
    states) every well stays on, as Linux keeps INIT for it. }
  if not Gpu^.DmcLoaded then
  begin
    LogProblem(What, 'no DMC, so every display power well stays on');
    Exit;
  end;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  EnableGen9PowerWells(Gpu^.Gen9.Power);
  Sanitized := SanitizeGen9PowerWells(Gpu^.Gen9.Power.Map, @Gen9WellEnabled, @SwitchGen9Well, @Gpu^.Gen9.Power);
  TakeSnapshot(Gpu, Snapshot);
  Snapshot.Sanitized := Sanitized;
  ReleaseMutex(Gpu^.Gen9.PowerLock);
  LogSnapshot(Snapshot, What);
end;

procedure ReleaseGen9PowerInitLater(Gpu: PIntelGpu);
var
  Wake: Boolean;
begin
  if not Gen9PowerReady(Gpu) or not Gpu^.DmcLoaded then
    Exit;
  if not Gpu^.Gen9.PowerThreadStarted then
  begin
    FinishGen9PowerInit(Gpu, 'resume: INIT given back');
    Exit;
  end;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  Wake := False;
  if Gpu^.Gen9.Power.Map.InitHeld then
  begin
    Gpu^.Gen9.Power.Map.InitHeld := False;
    PutGen9PowerDomainAsync(Gpu^.Gen9.Power.Map, Gen9DomainInit);
    InitReleaseReport := 'resume: INIT given back after the recommit';
    Wake := Gpu^.Gen9.AsyncPutDue = 0;
    if Wake then
      Gpu^.Gen9.AsyncPutDue := ClockNanoseconds + AsyncPutMilliseconds * NanosecondsPerMillisecond;
  end;
  ReleaseMutex(Gpu^.Gen9.PowerLock);
  if Wake then
    SignalEvent(Gpu^.Gen9.PowerWakeup);
end;

procedure HoldGen9PowerForSuspend(Gpu: PIntelGpu);
begin
  if not Gen9PowerReady(Gpu) then
    Exit;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  DisableGen9PowerWells(Gpu^.Gen9.Power);
  ReleaseMutex(Gpu^.Gen9.PowerLock);
end;

procedure SuspendGen9DisplayPower(Gpu: PIntelGpu);
var
  Snapshot: TWellSnapshot;
begin
  if not Gen9PowerReady(Gpu) then
    Exit;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  Gpu^.Gen9.AsyncPutDue := 0;
  Drivers.IntelGen9DisplayCore.SuspendGen9DisplayPower(Gpu^.Gen9.Power);
  TakeSnapshot(Gpu, Snapshot);
  Snapshot.Mismatch := nil;
  Snapshot.Sanitized := 0;
  ReleaseMutex(Gpu^.Gen9.PowerLock);
  LogSnapshot(Snapshot, 'suspend: display core uninitialized, DC9');
end;

procedure ResumeGen9DisplayPower(Gpu: PIntelGpu);
var
  Snapshot: TWellSnapshot;
begin
  if not Gen9PowerReady(Gpu) then
    Exit;
  AcquireMutex(Gpu^.Gen9.PowerLock);
  Drivers.IntelGen9DisplayCore.ResumeGen9DisplayPower(Gpu^.Gen9.Power);
  ApplyGen9DisplayClockGating(Gpu^.Gen9.Power.Access, Gpu^.Gen9.Power.GeminiLake);
  TakeSnapshot(Gpu, Snapshot);
  Snapshot.Mismatch := nil;
  Snapshot.Sanitized := 0;
  ReleaseMutex(Gpu^.Gen9.PowerLock);
  LogSnapshot(Snapshot, 'resume: DC9 left, display core initialized, INIT held');
end;

end.
