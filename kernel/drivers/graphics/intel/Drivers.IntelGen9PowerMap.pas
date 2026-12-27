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

  The power wells, their domains and the reference counting follow
  Linux's drivers/gpu/drm/i915/display/intel_display_power_map.c
  (i9xx_power_wells_always_on, skl_power_wells_pw_1, bxt_power_wells,
  glk_power_wells and their domain lists), intel_display_power.c
  (__intel_display_power_get_domain, __intel_display_power_put_domain,
  __intel_display_power_is_enabled, intel_display_power_sanitize_state,
  intel_power_domains_verify_state, the async put) and
  intel_display_power_well.c (intel_power_well_get/put/enable/disable):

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
  The display power wells of Broxton and Gemini Lake as data, and their
  reference counting (pure, host-tested;
  docs/architecture/intel-graphics-gen9.md, "Display power wells"). A
  user takes a domain (a pipe, a port's lanes, an AUX channel ...);
  every well whose list holds the domain is taken in the list's order,
  and turned on when its count goes from 0 to 1; giving the domain back
  puts the wells in reverse order, the last put turning a well off. The
  switching itself is the caller's (a TGen9WellSwitch): this unit only
  decides what is switched, and when.
}
unit Drivers.IntelGen9PowerMap;

{$mode objfpc}

interface

type
  { enum intel_display_power_domain, the ones Gen9 LP's lists name. }
  TGen9PowerDomain = (
    Gen9DomainDisplayCore,
    Gen9DomainPipeA, Gen9DomainPipeB, Gen9DomainPipeC,
    Gen9DomainPanelFitterA, Gen9DomainPanelFitterB, Gen9DomainPanelFitterC,
    Gen9DomainTranscoderA, Gen9DomainTranscoderB, Gen9DomainTranscoderC, Gen9DomainTranscoderEdp,
    Gen9DomainDdiLanesA, Gen9DomainDdiLanesB, Gen9DomainDdiLanesC,
    Gen9DomainDdiIoA, Gen9DomainDdiIoB, Gen9DomainDdiIoC,
    Gen9DomainVga, Gen9DomainAudioMmio, Gen9DomainAudioPlayback,
    Gen9DomainAuxIoA, Gen9DomainAuxIoB, Gen9DomainAuxIoC,
    Gen9DomainAuxA, Gen9DomainAuxB, Gen9DomainAuxC,
    Gen9DomainGmbus, Gen9DomainGtInterrupts, Gen9DomainDcOff, Gen9DomainInit);
  TGen9PowerDomains = set of TGen9PowerDomain;

  { The well's operations (struct i915_power_well_ops): i9xx always-on,
    hsw (a request/state bit pair in HSW_PWR_WELL_CTL1-4), gen9 DC off,
    bxt DPIO common lanes (a PHY). }
  TGen9WellKind = (Gen9WellAlwaysOn, Gen9WellControlled, Gen9WellDcOff, Gen9WellDpioCommon);

  { enum i915_power_well_id where one is given, else a name of ours. }
  TGen9WellId = (Gen9WellIdAlwaysOn, Gen9WellIdPw1, Gen9WellIdDcOff, Gen9WellIdPw2, Gen9WellIdDpioCommonA,
    Gen9WellIdDpioCommonBc, Gen9WellIdDpioCommonC, Gen9WellIdAuxA, Gen9WellIdAuxB, Gen9WellIdAuxC,
    Gen9WellIdDdiIoA, Gen9WellIdDdiIoB, Gen9WellIdDdiIoC);

  TGen9WellDescription = record
    Name: PChar;
    Id: TGen9WellId;
    Kind: TGen9WellKind;
    Domains: TGen9PowerDomains;
    { hsw.idx: the well's bit pair in HSW_PWR_WELL_CTL (-1: none). }
    ControlIndex: LongInt;
    { bxt.phy: DPIO_PHY0-2 (-1: none). }
    Phy: LongInt;
    { irq_pipe_mask: the pipes (bit = pipe) whose interrupt registers
      live in the well. }
    PipeInterruptMask: LongWord;
    HasFuses: Boolean;
    AlwaysOn: Boolean;
  end;

const
  Gen9MaximumWells = 13;
  Gen9AllDomains = [Low(TGen9PowerDomain)..High(TGen9PowerDomain)];
  { DC_STATE_EN's fields (intel_display_regs.h). }
  Gen9DcStateDisable = 0;
  Gen9DcStateUpToDc5 = 1;
  Gen9DcStateUpToDc6 = 2;
  Gen9DcStateDc9 = 8;
  { PIPE_B and PIPE_C. }
  Gen9PipesBAndC = (1 shl 1) or (1 shl 2);

type
  TGen9PowerMap = record
    WellCount: LongInt;
    Wells: array[0..Gen9MaximumWells - 1] of TGen9WellDescription;
    { power_well->count and ->hw_enabled. }
    Counts: array[0..Gen9MaximumWells - 1] of LongInt;
    HardwareEnabled: array[0..Gen9MaximumWells - 1] of Boolean;
    { domain_use_count. }
    DomainUse: array[TGen9PowerDomain] of LongInt;
    { References given back asynchronously and not yet put (a get of
      the domain takes one over again). }
    AsyncPending: array[TGen9PowerDomain] of LongInt;
    { allowed_dc_mask, target_dc_state and dc_state (DC_STATE_EN's
      bits the driver last wrote). }
    AllowedDcMask: LongWord;
    TargetDcState: LongWord;
    DcState: LongWord;
    Initializing: Boolean;
    { power_domains->display_core_suspended. }
    DisplayCoreSuspended: Boolean;
    { The INIT reference (init_wakeref) is held. }
    InitHeld: Boolean;
  end;

  { Turns well Index of the map on (Enable) or off. }
  TGen9WellSwitch = procedure(Context: Pointer; Index: LongInt; Enable: Boolean);
  { The well's hardware state (ops->is_enabled). }
  TGen9WellQuery = function(Context: Pointer; Index: LongInt): Boolean;

{ intel_display_power_map_init (bxt_power_wells or glk_power_wells) and
  intel_display_power_init's DC masks (get_allowed_dc_mask with
  enable_dc -1: DC5 and DC9; target DC5). }
procedure InitGen9PowerMap(out Map: TGen9PowerMap; GeminiLake: Boolean);
{ lookup_power_well: the well's index (-1 when the platform has none). }
function Gen9WellIndex(const Map: TGen9PowerMap; Id: TGen9WellId): LongInt;
{ intel_power_well_enable / _disable: the well switched whatever its
  count, its cached state updated. }
procedure EnableGen9Well(var Map: TGen9PowerMap; Index: LongInt; Switch: TGen9WellSwitch; Context: Pointer);
procedure DisableGen9Well(var Map: TGen9PowerMap; Index: LongInt; Switch: TGen9WellSwitch; Context: Pointer);
{ intel_power_well_sync_hw's cached state: what the hardware says. }
procedure SyncGen9Well(var Map: TGen9PowerMap; Index: LongInt; Query: TGen9WellQuery; Context: Pointer);
{ __intel_display_power_get_domain / __intel_display_power_put_domain. }
procedure GetGen9PowerDomain(var Map: TGen9PowerMap; Domain: TGen9PowerDomain; Switch: TGen9WellSwitch;
  Context: Pointer);
procedure PutGen9PowerDomain(var Map: TGen9PowerMap; Domain: TGen9PowerDomain; Switch: TGen9WellSwitch;
  Context: Pointer);
{ intel_display_power_put_async: the reference kept for a while; a get
  meanwhile takes it over. FlushGen9AsyncPuts puts them all
  (intel_display_power_put_async_work); True if any was put. }
procedure PutGen9PowerDomainAsync(var Map: TGen9PowerMap; Domain: TGen9PowerDomain);
function FlushGen9AsyncPuts(var Map: TGen9PowerMap; Switch: TGen9WellSwitch; Context: Pointer): Boolean;
{ __intel_display_power_is_enabled: every well of the domain but the
  always-on ones on (as last switched). }
function Gen9PowerDomainEnabled(const Map: TGen9PowerMap; Domain: TGen9PowerDomain): Boolean;
{ intel_display_power_sanitize_state: wells on without a user (and not
  always on) turned off, in reverse order; how many. }
function SanitizeGen9PowerWells(var Map: TGen9PowerMap; Query: TGen9WellQuery; Switch: TGen9WellSwitch;
  Context: Pointer): LongInt;
{ intel_power_domains_verify_state: nil when every well's count matches
  its state and its domains' use, else the first well that does not
  (Problem says which way). }
function VerifyGen9PowerMap(const Map: TGen9PowerMap; Query: TGen9WellQuery; Context: Pointer;
  out Problem: PChar): PChar;
{ The domains of a lit pipe (get_crtc_power_domains,
  intel_ddi_get_power_domains on Gen9 LP): the pipe, its transcoder,
  the port's lanes and IO, for DP the AUX channel's domain (the main
  link's, intel_ddi_main_link_aux_domain), the panel fitter when it
  scales, audio's MMIO when the pipe carries audio. }
function Gen9PipePowerDomains(Pipe, Transcoder, Port: LongInt; DisplayPort, Scaled, Audio: Boolean): TGen9PowerDomains;
{ intel_aux_power_domain for AUX channel A-C (0-2). }
function Gen9AuxPowerDomain(Channel: LongInt): TGen9PowerDomain;

implementation

const
  { BXT_PW_2_POWER_DOMAINS (the same as GLK_PW_2_POWER_DOMAINS). }
  PowerWell2Domains = [Gen9DomainPipeB, Gen9DomainPipeC, Gen9DomainPanelFitterB, Gen9DomainPanelFitterC,
    Gen9DomainTranscoderA, Gen9DomainTranscoderB, Gen9DomainTranscoderC, Gen9DomainDdiLanesB, Gen9DomainDdiLanesC,
    Gen9DomainVga, Gen9DomainAudioMmio, Gen9DomainAudioPlayback, Gen9DomainAuxIoB, Gen9DomainAuxIoC,
    Gen9DomainAuxB, Gen9DomainAuxC];
  DcOffDomains = PowerWell2Domains + [Gen9DomainAuxA, Gen9DomainGmbus, Gen9DomainGtInterrupts, Gen9DomainDcOff,
    Gen9DomainInit];
  DpioCommonADomains = [Gen9DomainDdiLanesA, Gen9DomainAuxIoA, Gen9DomainAuxA, Gen9DomainInit];
  BroxtonDpioCommonBcDomains = [Gen9DomainDdiLanesB, Gen9DomainDdiLanesC, Gen9DomainAuxIoB, Gen9DomainAuxIoC,
    Gen9DomainAuxB, Gen9DomainAuxC, Gen9DomainInit];
  GeminiLakeDpioCommonBDomains = [Gen9DomainDdiLanesB, Gen9DomainAuxIoB, Gen9DomainAuxB, Gen9DomainInit];
  GeminiLakeDpioCommonCDomains = [Gen9DomainDdiLanesC, Gen9DomainAuxIoC, Gen9DomainAuxC, Gen9DomainInit];
  { SKL_PW_CTL_IDX_PW_1/2, GLK_PW_CTL_IDX_AUX_A-C, GLK_PW_CTL_IDX_DDI_A,
    SKL_PW_CTL_IDX_DDI_B/C. }
  Pw1Index = 14;
  Pw2Index = 15;
  AuxIndexA = 8;
  DdiIndexA = 1;
  { DPIO_PHY0-2: port A's PHY is PHY1 on both. }
  Phy0 = 0;
  Phy1 = 1;
  Phy2 = 2;

procedure AddWell(var Map: TGen9PowerMap; Name: PChar; Id: TGen9WellId; Kind: TGen9WellKind;
  const Domains: TGen9PowerDomains; ControlIndex, Phy: LongInt; PipeInterruptMask: LongWord;
  HasFuses, AlwaysOn: Boolean);
var
  Well: ^TGen9WellDescription;
begin
  Well := @Map.Wells[Map.WellCount];
  Well^.Name := Name;
  Well^.Id := Id;
  Well^.Kind := Kind;
  Well^.Domains := Domains;
  Well^.ControlIndex := ControlIndex;
  Well^.Phy := Phy;
  Well^.PipeInterruptMask := PipeInterruptMask;
  Well^.HasFuses := HasFuses;
  Well^.AlwaysOn := AlwaysOn;
  Inc(Map.WellCount);
end;

procedure InitGen9PowerMap(out Map: TGen9PowerMap; GeminiLake: Boolean);
var
  Bytes: PByte;
  Index: SizeUInt;
begin
  { Zeroed by hand: the unit builds for the kernel and the host tests. }
  Bytes := PByte(@Map);
  for Index := 1 to SizeOf(Map) do
    Bytes[Index - 1] := 0;
  { i9xx_power_wells_always_on (every domain) and skl_power_wells_pw_1
    (none: the DMC handles it). }
  AddWell(Map, 'always-on', Gen9WellIdAlwaysOn, Gen9WellAlwaysOn, Gen9AllDomains, -1, -1, 0, False, True);
  AddWell(Map, 'PW_1', Gen9WellIdPw1, Gen9WellControlled, [], Pw1Index, -1, 0, True, True);
  AddWell(Map, 'DC_off', Gen9WellIdDcOff, Gen9WellDcOff, DcOffDomains, -1, -1, 0, False, False);
  AddWell(Map, 'PW_2', Gen9WellIdPw2, Gen9WellControlled, PowerWell2Domains + [Gen9DomainInit], Pw2Index, -1,
    Gen9PipesBAndC, True, False);
  AddWell(Map, 'dpio-common-a', Gen9WellIdDpioCommonA, Gen9WellDpioCommon, DpioCommonADomains, -1, Phy1, 0, False,
    False);
  if not GeminiLake then
    AddWell(Map, 'dpio-common-bc', Gen9WellIdDpioCommonBc, Gen9WellDpioCommon, BroxtonDpioCommonBcDomains, -1,
      Phy0, 0, False, False)
  else
  begin
    AddWell(Map, 'dpio-common-b', Gen9WellIdDpioCommonBc, Gen9WellDpioCommon, GeminiLakeDpioCommonBDomains, -1,
      Phy0, 0, False, False);
    AddWell(Map, 'dpio-common-c', Gen9WellIdDpioCommonC, Gen9WellDpioCommon, GeminiLakeDpioCommonCDomains, -1,
      Phy2, 0, False, False);
    AddWell(Map, 'AUX_A', Gen9WellIdAuxA, Gen9WellControlled, [Gen9DomainAuxIoA, Gen9DomainAuxA, Gen9DomainInit],
      AuxIndexA, -1, 0, False, False);
    AddWell(Map, 'AUX_B', Gen9WellIdAuxB, Gen9WellControlled, [Gen9DomainAuxIoB, Gen9DomainAuxB, Gen9DomainInit],
      AuxIndexA + 1, -1, 0, False, False);
    AddWell(Map, 'AUX_C', Gen9WellIdAuxC, Gen9WellControlled, [Gen9DomainAuxIoC, Gen9DomainAuxC, Gen9DomainInit],
      AuxIndexA + 2, -1, 0, False, False);
    AddWell(Map, 'DDI_IO_A', Gen9WellIdDdiIoA, Gen9WellControlled, [Gen9DomainDdiIoA], DdiIndexA, -1, 0, False,
      False);
    AddWell(Map, 'DDI_IO_B', Gen9WellIdDdiIoB, Gen9WellControlled, [Gen9DomainDdiIoB], DdiIndexA + 1, -1, 0, False,
      False);
    AddWell(Map, 'DDI_IO_C', Gen9WellIdDdiIoC, Gen9WellControlled, [Gen9DomainDdiIoC], DdiIndexA + 2, -1, 0, False,
      False);
  end;
  { get_allowed_dc_mask: max_dc 1 on GLK/BXT, DC9 always. }
  Map.AllowedDcMask := Gen9DcStateUpToDc5 or Gen9DcStateDc9;
  { sanitize_target_dc_state(DC6): DC6 is not allowed, DC5 is. }
  Map.TargetDcState := Gen9DcStateUpToDc5;
end;

function Gen9WellIndex(const Map: TGen9PowerMap; Id: TGen9WellId): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Map.WellCount - 1 do
    if Map.Wells[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

procedure EnableGen9Well(var Map: TGen9PowerMap; Index: LongInt; Switch: TGen9WellSwitch; Context: Pointer);
begin
  Switch(Context, Index, True);
  Map.HardwareEnabled[Index] := True;
end;

procedure DisableGen9Well(var Map: TGen9PowerMap; Index: LongInt; Switch: TGen9WellSwitch; Context: Pointer);
begin
  Map.HardwareEnabled[Index] := False;
  Switch(Context, Index, False);
end;

procedure SyncGen9Well(var Map: TGen9PowerMap; Index: LongInt; Query: TGen9WellQuery; Context: Pointer);
begin
  Map.HardwareEnabled[Index] := Query(Context, Index);
end;

{ intel_power_well_get / _put. }
procedure GetWell(var Map: TGen9PowerMap; Index: LongInt; Switch: TGen9WellSwitch; Context: Pointer);
begin
  Inc(Map.Counts[Index]);
  if Map.Counts[Index] = 1 then
    EnableGen9Well(Map, Index, Switch, Context);
end;

procedure PutWell(var Map: TGen9PowerMap; Index: LongInt; Switch: TGen9WellSwitch; Context: Pointer);
begin
  { Linux warns on a put at zero; here it is ignored. }
  if Map.Counts[Index] = 0 then
    Exit;
  Dec(Map.Counts[Index]);
  if Map.Counts[Index] = 0 then
    DisableGen9Well(Map, Index, Switch, Context);
end;

procedure GetGen9PowerDomain(var Map: TGen9PowerMap; Domain: TGen9PowerDomain; Switch: TGen9WellSwitch;
  Context: Pointer);
var
  Index: LongInt;
begin
  { intel_display_power_grab_async_put_ref. }
  if Map.AsyncPending[Domain] > 0 then
  begin
    Dec(Map.AsyncPending[Domain]);
    Exit;
  end;
  for Index := 0 to Map.WellCount - 1 do
    if Domain in Map.Wells[Index].Domains then
      GetWell(Map, Index, Switch, Context);
  Inc(Map.DomainUse[Domain]);
end;

procedure PutGen9PowerDomain(var Map: TGen9PowerMap; Domain: TGen9PowerDomain; Switch: TGen9WellSwitch;
  Context: Pointer);
var
  Index: LongInt;
begin
  if Map.DomainUse[Domain] = 0 then
    Exit;
  Dec(Map.DomainUse[Domain]);
  for Index := Map.WellCount - 1 downto 0 do
    if Domain in Map.Wells[Index].Domains then
      PutWell(Map, Index, Switch, Context);
end;

procedure PutGen9PowerDomainAsync(var Map: TGen9PowerMap; Domain: TGen9PowerDomain);
begin
  if Map.DomainUse[Domain] > Map.AsyncPending[Domain] then
    Inc(Map.AsyncPending[Domain]);
end;

function FlushGen9AsyncPuts(var Map: TGen9PowerMap; Switch: TGen9WellSwitch; Context: Pointer): Boolean;
var
  Domain: TGen9PowerDomain;
begin
  Result := False;
  for Domain := Low(TGen9PowerDomain) to High(TGen9PowerDomain) do
    while Map.AsyncPending[Domain] > 0 do
    begin
      Dec(Map.AsyncPending[Domain]);
      PutGen9PowerDomain(Map, Domain, Switch, Context);
      Result := True;
    end;
end;

function Gen9PowerDomainEnabled(const Map: TGen9PowerMap; Domain: TGen9PowerDomain): Boolean;
var
  Index: LongInt;
begin
  for Index := Map.WellCount - 1 downto 0 do
    if (Domain in Map.Wells[Index].Domains) and not Map.Wells[Index].AlwaysOn and not Map.HardwareEnabled[Index] then
      Exit(False);
  Result := True;
end;

function SanitizeGen9PowerWells(var Map: TGen9PowerMap; Query: TGen9WellQuery; Switch: TGen9WellSwitch;
  Context: Pointer): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := Map.WellCount - 1 downto 0 do
  begin
    if Map.Wells[Index].AlwaysOn or (Map.Counts[Index] <> 0) or not Query(Context, Index) then
      Continue;
    DisableGen9Well(Map, Index, Switch, Context);
    Inc(Result);
  end;
end;

function VerifyGen9PowerMap(const Map: TGen9PowerMap; Query: TGen9WellQuery; Context: Pointer;
  out Problem: PChar): PChar;
var
  Index: LongInt;
  Domain: TGen9PowerDomain;
  DomainsCount: LongInt;
  Enabled: Boolean;
begin
  Problem := nil;
  for Index := 0 to Map.WellCount - 1 do
  begin
    Enabled := Query(Context, Index);
    if ((Map.Counts[Index] <> 0) or Map.Wells[Index].AlwaysOn) <> Enabled then
    begin
      if Enabled then
        Problem := 'on without a reference'
      else
        Problem := 'off with a reference';
      Exit(Map.Wells[Index].Name);
    end;
    DomainsCount := 0;
    for Domain := Low(TGen9PowerDomain) to High(TGen9PowerDomain) do
      if Domain in Map.Wells[Index].Domains then
        Inc(DomainsCount, Map.DomainUse[Domain]);
    if Map.Counts[Index] <> DomainsCount then
    begin
      Problem := 'its count is not its domains'' use';
      Exit(Map.Wells[Index].Name);
    end;
  end;
  Result := nil;
end;

function Gen9AuxPowerDomain(Channel: LongInt): TGen9PowerDomain;
begin
  case Channel of
    1: Result := Gen9DomainAuxB;
    2: Result := Gen9DomainAuxC;
  else
    Result := Gen9DomainAuxA;
  end;
end;

function Gen9PipePowerDomains(Pipe, Transcoder, Port: LongInt; DisplayPort, Scaled, Audio: Boolean): TGen9PowerDomains;
const
  Pipes: array[0..2] of TGen9PowerDomain = (Gen9DomainPipeA, Gen9DomainPipeB, Gen9DomainPipeC);
  Fitters: array[0..2] of TGen9PowerDomain = (Gen9DomainPanelFitterA, Gen9DomainPanelFitterB,
    Gen9DomainPanelFitterC);
  Transcoders: array[0..2] of TGen9PowerDomain = (Gen9DomainTranscoderA, Gen9DomainTranscoderB,
    Gen9DomainTranscoderC);
  Lanes: array[0..2] of TGen9PowerDomain = (Gen9DomainDdiLanesA, Gen9DomainDdiLanesB, Gen9DomainDdiLanesC);
  Ios: array[0..2] of TGen9PowerDomain = (Gen9DomainDdiIoA, Gen9DomainDdiIoB, Gen9DomainDdiIoC);
begin
  Result := [];
  if (Pipe < 0) or (Pipe > 2) or (Port < 0) or (Port > 2) then
    Exit;
  Result := [Pipes[Pipe], Lanes[Port], Ios[Port]];
  { Any other transcoder is the eDP one (IntelTranscoderEdp). }
  if (Transcoder >= 0) and (Transcoder <= 2) then
    Include(Result, Transcoders[Transcoder])
  else
    Include(Result, Gen9DomainTranscoderEdp);
  if Scaled then
    Include(Result, Fitters[Pipe]);
  if DisplayPort then
    Include(Result, Gen9AuxPowerDomain(Port));
  if Audio then
    Include(Result, Gen9DomainAudioMmio);
end;

end.
