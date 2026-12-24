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

  The power well operations and the display core's sequences follow
  Linux's drivers/gpu/drm/i915/display/intel_display_power_well.c
  (hsw_power_well_enable/disable/enabled/sync_hw,
  gen9_wait_for_power_well_fuses, hsw_wait_for_power_well_enable/disable,
  hsw_power_well_requesters, hsw_power_well_post_enable/pre_disable,
  gen9_disable_dc_states, gen9_dc_off_power_well_enable/disable/enabled,
  bxt_dpio_cmn_power_well_ops) and intel_display_power.c
  (bxt_display_core_init/uninit, __intel_display_power_init_hw,
  intel_power_domains_sync_hw, intel_display_power_enable/disable,
  intel_power_domains_suspend/resume, intel_display_power_suspend_late,
  intel_display_power_resume_early):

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
  The display core of Broxton and Gemini Lake: its power wells switched
  (the hsw request/state pairs with their fuses, DC off, the DPIO common
  lanes), its initialization and uninitialization, and the system
  suspend and resume of its power (pure over a register access record
  and hooks for what lives elsewhere: CDCLK, the DMC, the PHYs, the pipe
  interrupts; host-tested with a recorded trace;
  docs/architecture/intel-graphics-gen9.md, "Display power wells").
  The caller serializes (power_domains->lock).
}
unit Drivers.IntelGen9DisplayCore;

{$mode objfpc}

interface

uses
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9DcStates;

type
  TGen9DisplayHooks = record
    Context: Pointer;
    { intel_cdclk_init_hw / intel_cdclk_uninit_hw. }
    InitCdclk: procedure(Context: Pointer);
    UninitCdclk: procedure(Context: Pointer);
    { intel_dmc_load_program (when the DMC has a payload). }
    ReloadDmc: procedure(Context: Pointer);
    { intel_dmc_has_payload. }
    DmcLoaded: function(Context: Pointer): Boolean;
    { bxt_pps_reset_all. }
    ResetPanelPower: procedure(Context: Pointer);
    { bxt_dpio_phy_init / _uninit / _is_enabled. }
    InitPhy: procedure(Context: Pointer; Phy: LongInt);
    UninitPhy: procedure(Context: Pointer; Phy: LongInt);
    PhyEnabled: function(Context: Pointer; Phy: LongInt): Boolean;
    { gen8_irq_power_well_post_enable / _pre_disable for the pipes. }
    PipeInterruptsOn: procedure(Context: Pointer; PipeMask: LongWord);
    PipeInterruptsOff: procedure(Context: Pointer; PipeMask: LongWord);
    { gen9_disable_dc_states' checks after leaving DC5: CDCLK unchanged,
      the PHYs in use as programmed. }
    CheckAfterDcExit: procedure(Context: Pointer);
  end;

  TGen9DisplayPower = record
    Map: TGen9PowerMap;
    Access: TGen9RegisterAccess;
    Hooks: TGen9DisplayHooks;
    GeminiLake: Boolean;
    { display->dbuf.enabled_slices. }
    DbufSlices: LongWord;
  end;
  PGen9DisplayPower = ^TGen9DisplayPower;

{ The map's well operations: Context is a PGen9DisplayPower. }
procedure SwitchGen9Well(Context: Pointer; Index: LongInt; Enable: Boolean);
function Gen9WellEnabled(Context: Pointer; Index: LongInt): Boolean;
{ Domain references with the hardware behind them. }
procedure GetGen9Domain(var Power: TGen9DisplayPower; Domain: TGen9PowerDomain);
procedure PutGen9Domain(var Power: TGen9DisplayPower; Domain: TGen9PowerDomain);
{ gen9_disable_dc_states. }
procedure DisableGen9DcStates(var Power: TGen9DisplayPower);
{ bxt_display_core_init (Resume: the DMC program reloaded) and
  bxt_display_core_uninit. }
procedure InitGen9DisplayCore(var Power: TGen9DisplayPower; Resume: Boolean);
procedure UninitGen9DisplayCore(var Power: TGen9DisplayPower);
{ __intel_display_power_init_hw: the core initialized, every well of
  the INIT domain on (held until EnableGen9PowerWells), the BIOS's
  requests taken over (intel_power_domains_sync_hw). }
procedure InitGen9DisplayPowerHardware(var Power: TGen9DisplayPower; Resume: Boolean);
{ intel_display_power_enable: the INIT reference dropped, so wells
  without users go off; intel_display_power_disable takes it again. }
procedure EnableGen9PowerWells(var Power: TGen9DisplayPower);
procedure DisableGen9PowerWells(var Power: TGen9DisplayPower);
{ intel_display_power_suspend_late (S3: not suspend to idle): the INIT
  reference put, the core uninitialized, DC9. }
procedure SuspendGen9DisplayPower(var Power: TGen9DisplayPower);
{ intel_display_power_resume_early: the DC state tracking sanitized, DC9
  left, the core initialized again with INIT held. }
procedure ResumeGen9DisplayPower(var Power: TGen9DisplayPower);

implementation

const
  { Timeout for PW1 10 us, AUX not specified, other PWs 20 us: Linux
    waits 1 ms (enable_timeout 0). }
  WellEnableMicroseconds = 1000;
  WellDisableMicroseconds = 1000;
  FuseMicroseconds = 1000;
  UninitDelayMicroseconds = 10;
  Pw1Index = 14;

function FusePowerGate(Index: LongInt): LongInt;
begin
  { pw_idx_to_pg: SKL_PG1 for SKL_PW_CTL_IDX_PW_1. }
  Result := Index - Pw1Index + 1;
end;

procedure WaitForFuses(const Access: TGen9RegisterAccess; Gate: LongInt);
var
  Bit: LongWord;
begin
  { SKL_FUSE_PG_DIST_STATUS(pg). }
  Bit := LongWord(1) shl (27 - Gate);
  if not Access.Wait(Access.Context, Gen9FuseStatus, Bit, Bit, FuseMicroseconds) then
    Access.Note(Access.Context, 'a power gate''s fuses did not load, gate', LongWord(Gate));
end;

function Requesters(const Access: TGen9RegisterAccess; Index: LongInt): LongWord;
var
  Request: LongWord;
begin
  Request := HswWellRequest(Index);
  Result := 0;
  if (Access.Read(Access.Context, Gen9PowerWellBios) and Request) <> 0 then
    Result := Result or 1;
  if (Access.Read(Access.Context, Gen9PowerWellDriver) and Request) <> 0 then
    Result := Result or 2;
  if (Access.Read(Access.Context, Gen9PowerWellKvmr) and Request) <> 0 then
    Result := Result or 4;
  if (Access.Read(Access.Context, Gen9PowerWellDebug) and Request) <> 0 then
    Result := Result or 8;
end;

procedure EnableControlledWell(var Power: TGen9DisplayPower; const Well: TGen9WellDescription);
begin
  { For PW1 the PG0 fuses first; for every well with fuses its own
    after. }
  if Well.HasFuses and (FusePowerGate(Well.ControlIndex) = 1) then
    WaitForFuses(Power.Access, 0);
  ModifyGen9Register(Power.Access, Gen9PowerWellDriver, 0, HswWellRequest(Well.ControlIndex));
  if not Power.Access.Wait(Power.Access.Context, Gen9PowerWellDriver, HswWellState(Well.ControlIndex),
     HswWellState(Well.ControlIndex), WellEnableMicroseconds) then
    Power.Access.Note(Power.Access.Context, 'a power well did not come on, well index', LongWord(Well.ControlIndex));
  if Well.HasFuses then
    WaitForFuses(Power.Access, FusePowerGate(Well.ControlIndex));
  if Well.PipeInterruptMask <> 0 then
    Power.Hooks.PipeInterruptsOn(Power.Hooks.Context, Well.PipeInterruptMask);
end;

procedure DisableControlledWell(var Power: TGen9DisplayPower; const Well: TGen9WellDescription);
var
  Who: LongWord;
  Timeout: LongWord;
begin
  if Well.PipeInterruptMask <> 0 then
    Power.Hooks.PipeInterruptsOff(Power.Hooks.Context, Well.PipeInterruptMask);
  ModifyGen9Register(Power.Access, Gen9PowerWellDriver, HswWellRequest(Well.ControlIndex), 0);
  { hsw_wait_for_power_well_disable: no wait when another requester
    holds it (the DMC holds PW1 through the BIOS and debug registers). }
  Who := Requesters(Power.Access, Well.ControlIndex);
  Timeout := WellDisableMicroseconds;
  if Who <> 0 then
    Timeout := 0;
  if Power.Access.Wait(Power.Access.Context, Gen9PowerWellDriver, HswWellState(Well.ControlIndex), 0, Timeout) then
    Exit;
  if Who = 0 then
    Who := Requesters(Power.Access, Well.ControlIndex);
  { drm_dbg_kms: forced on (bios 1, driver 2, kvmr 4, debug 8). }
  Power.Access.Note(Power.Access.Context, 'a power well stays forced on, requesters', Who);
end;

function ControlledWellEnabled(const Power: TGen9DisplayPower; const Well: TGen9WellDescription): Boolean;
var
  Mask: LongWord;
begin
  Mask := HswWellRequest(Well.ControlIndex) or HswWellState(Well.ControlIndex);
  Result := (Power.Access.Read(Power.Access.Context, Gen9PowerWellDriver) and Mask) = Mask;
end;

{ hsw_power_well_sync_hw: a request the BIOS set becomes the driver's. }
procedure TakeOverBiosRequest(var Power: TGen9DisplayPower; const Well: TGen9WellDescription);
var
  Request: LongWord;
  Bios: LongWord;
  Driver: LongWord;
begin
  Request := HswWellRequest(Well.ControlIndex);
  Bios := Power.Access.Read(Power.Access.Context, Gen9PowerWellBios);
  if (Bios and Request) = 0 then
    Exit;
  Driver := Power.Access.Read(Power.Access.Context, Gen9PowerWellDriver);
  if (Driver and Request) = 0 then
    Power.Access.Write(Power.Access.Context, Gen9PowerWellDriver, Driver or Request);
  Power.Access.Write(Power.Access.Context, Gen9PowerWellBios, Bios and not Request);
end;

procedure DisableGen9DcStates(var Power: TGen9DisplayPower);
begin
  SetGen9DcState(Power.Map, Power.Access, Gen9DcStateDisable);
  { The DMC restored the display: CDCLK, DBUF and the PHYs checked
    (intel_cdclk_clock_changed, gen9_assert_dbuf_enabled,
    bxt_verify_dpio_phy_power_wells). }
  if ((Power.Access.Read(Power.Access.Context, Gen9DbufControl) and Gen9DbufPowerState) <> 0) <>
     ((Power.DbufSlices and 1) <> 0) then
    Power.Access.Note(Power.Access.Context, 'unexpected DBUF power state, slices expected', Power.DbufSlices);
  Power.Hooks.CheckAfterDcExit(Power.Hooks.Context);
end;

procedure DisableDcOffWell(var Power: TGen9DisplayPower);
begin
  { gen9_dc_off_power_well_disable: the target DC state when the DMC is
    there (DC5 on GLK/BXT). }
  if not Power.Hooks.DmcLoaded(Power.Hooks.Context) then
    Exit;
  if Power.Map.TargetDcState = Gen9DcStateUpToDc5 then
    EnableGen9Dc5(Power.Map, Power.Access, True);
end;

procedure SwitchGen9Well(Context: Pointer; Index: LongInt; Enable: Boolean);
var
  Power: PGen9DisplayPower;
  Well: ^TGen9WellDescription;
begin
  Power := PGen9DisplayPower(Context);
  Well := @Power^.Map.Wells[Index];
  case Well^.Kind of
    Gen9WellAlwaysOn: ;
    Gen9WellControlled:
      if Enable then
        EnableControlledWell(Power^, Well^)
      else
        DisableControlledWell(Power^, Well^);
    Gen9WellDcOff:
      if Enable then
        DisableGen9DcStates(Power^)
      else
        DisableDcOffWell(Power^);
    Gen9WellDpioCommon:
      if Enable then
        Power^.Hooks.InitPhy(Power^.Hooks.Context, Well^.Phy)
      else
        Power^.Hooks.UninitPhy(Power^.Hooks.Context, Well^.Phy);
  end;
end;

function Gen9WellEnabled(Context: Pointer; Index: LongInt): Boolean;
var
  Power: PGen9DisplayPower;
  Well: ^TGen9WellDescription;
begin
  Power := PGen9DisplayPower(Context);
  Well := @Power^.Map.Wells[Index];
  case Well^.Kind of
    Gen9WellControlled:
      Result := ControlledWellEnabled(Power^, Well^);
    { gen9_dc_off_power_well_enabled: no DC3CO, DC5 or DC6 allowed. }
    Gen9WellDcOff:
      Result := (Power^.Access.Read(Power^.Access.Context, Gen9DcStateRegister) and Gen9DcUpToMask) = 0;
    Gen9WellDpioCommon:
      Result := Power^.Hooks.PhyEnabled(Power^.Hooks.Context, Well^.Phy);
  else
    Result := True;
  end;
end;

procedure GetGen9Domain(var Power: TGen9DisplayPower; Domain: TGen9PowerDomain);
begin
  GetGen9PowerDomain(Power.Map, Domain, @SwitchGen9Well, @Power);
end;

procedure PutGen9Domain(var Power: TGen9DisplayPower; Domain: TGen9PowerDomain);
begin
  PutGen9PowerDomain(Power.Map, Domain, @SwitchGen9Well, @Power);
end;

procedure InitGen9DisplayCore(var Power: TGen9DisplayPower; Resume: Boolean);
begin
  SetGen9DcState(Power.Map, Power.Access, Gen9DcStateDisable);
  { NDE_RSTWRN_OPT's PCH handshake must be 0 on BXT, or a reset hangs
    waiting for a PCH that is not there. }
  SetGen9PchResetHandshake(Power.Access, False);
  { PG1, not counted (always on for the domains). }
  EnableGen9Well(Power.Map, Gen9WellIndex(Power.Map, Gen9WellIdPw1), @SwitchGen9Well, @Power);
  Power.Hooks.InitCdclk(Power.Hooks.Context);
  EnableGen9Dbuf(Power.Access, Power.DbufSlices);
  if Resume and Power.Hooks.DmcLoaded(Power.Hooks.Context) then
  begin
    Power.Hooks.ReloadDmc(Power.Hooks.Context);
    { intel_dmc_load_program: the DC state tracking starts over. }
    Power.Map.DcState := Gen9DcStateDisable;
  end;
end;

procedure UninitGen9DisplayCore(var Power: TGen9DisplayPower);
begin
  DisableGen9DcStates(Power);
  DisableGen9Dbuf(Power.Access, Power.DbufSlices);
  Power.Hooks.UninitCdclk(Power.Hooks.Context);
  { PG1's request removed (the DMC's own may keep it on). }
  DisableGen9Well(Power.Map, Gen9WellIndex(Power.Map, Gen9WellIdPw1), @SwitchGen9Well, @Power);
  Power.Access.Delay(Power.Access.Context, UninitDelayMicroseconds);
end;

procedure InitGen9DisplayPowerHardware(var Power: TGen9DisplayPower; Resume: Boolean);
var
  Index: LongInt;
begin
  Power.Map.Initializing := True;
  InitGen9DisplayCore(Power, Resume);
  { Every well enabled for the readout, dropped in
    intel_display_power_enable. }
  if not Power.Map.InitHeld then
  begin
    GetGen9Domain(Power, Gen9DomainInit);
    Power.Map.InitHeld := True;
  end;
  for Index := 0 to Power.Map.WellCount - 1 do
  begin
    if Power.Map.Wells[Index].Kind = Gen9WellControlled then
      TakeOverBiosRequest(Power, Power.Map.Wells[Index]);
    SyncGen9Well(Power.Map, Index, @Gen9WellEnabled, @Power);
  end;
  Power.Map.Initializing := False;
end;

procedure EnableGen9PowerWells(var Power: TGen9DisplayPower);
begin
  if not Power.Map.InitHeld then
    Exit;
  Power.Map.InitHeld := False;
  PutGen9Domain(Power, Gen9DomainInit);
end;

procedure DisableGen9PowerWells(var Power: TGen9DisplayPower);
begin
  if Power.Map.InitHeld then
    Exit;
  GetGen9Domain(Power, Gen9DomainInit);
  Power.Map.InitHeld := True;
end;

procedure SuspendGen9DisplayPower(var Power: TGen9DisplayPower);
begin
  { intel_power_domains_suspend: the INIT reference put, the delayed
    puts done, then (DC9 exists, so not kept for suspend to idle) the
    core uninitialized. }
  EnableGen9PowerWells(Power);
  FlushGen9AsyncPuts(Power.Map, @SwitchGen9Well, @Power);
  UninitGen9DisplayCore(Power);
  Power.Map.DisplayCoreSuspended := True;
  { The panel power sequencers' registers are lost in DC9. }
  Power.Hooks.ResetPanelPower(Power.Hooks.Context);
  EnableGen9Dc9(Power.Map, Power.Access);
end;

procedure ResumeGen9DisplayPower(var Power: TGen9DisplayPower);
begin
  SanitizeGen9DcState(Power.Map, Power.Access);
  DisableGen9Dc9(Power.Map, Power.Access);
  { intel_power_domains_resume. }
  if Power.Map.DisplayCoreSuspended then
  begin
    InitGen9DisplayPowerHardware(Power, True);
    Power.Map.DisplayCoreSuspended := False;
  end
  else
    DisableGen9PowerWells(Power);
end;

end.
