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
  Gen9 LP's display power wells, DC states and display core
  (Drivers.IntelGen9PowerMap, Drivers.IntelGen9DcStates,
  Drivers.IntelGen9DisplayCore) against Linux 7.3.7's
  intel_display_power_map.c (bxt/glk_power_wells), intel_display_power.c
  (get/put order, async puts, bxt_display_core_init/uninit, the
  suspend_late and resume_early sequences) and intel_display_power_well.c
  (hsw well ops, gen9_write/set_dc_state, DC5/DC9), on a fake register
  file that records what is written.
}
unit Gen9PowerTests;

{$mode objfpc}

interface

procedure RunGen9PowerTests;

implementation

uses
  Classes,
  SysUtils,
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9DcStates,
  Drivers.IntelGen9DisplayCore,
  IntelTestSupport;

const
  RegisterSlots = 64;

type
  TFakeDisplay = record
    Offsets: array[0..RegisterSlots - 1] of LongWord;
    Values: array[0..RegisterSlots - 1] of LongWord;
    Used: LongInt;
    Trace: TStringList;
    Notes: LongInt;
    { DC_STATE_EN reads back its old value this many times after a
      write (the DMC overriding it). }
    DcStuckReads: LongInt;
    DcOld: LongWord;
    PhyOn: array[0..2] of Boolean;
    DmcLoaded: Boolean;
  end;
  PFakeDisplay = ^TFakeDisplay;

var
  Fake: TFakeDisplay;
  Power: TGen9DisplayPower;

function Slot(var Display: TFakeDisplay; Offset: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Display.Used - 1 do
    if Display.Offsets[Index] = Offset then
      Exit(Index);
  Result := Display.Used;
  Display.Offsets[Result] := Offset;
  Display.Values[Result] := 0;
  Inc(Display.Used);
end;

function Peek(Offset: LongWord): LongWord;
begin
  Result := Fake.Values[Slot(Fake, Offset)];
end;

procedure Poke(Offset, Value: LongWord);
begin
  Fake.Values[Slot(Fake, Offset)] := Value;
end;

function FakeRead(Context: Pointer; Offset: LongWord): LongWord;
var
  Display: PFakeDisplay;
begin
  Display := PFakeDisplay(Context);
  if Offset = Gen9FuseStatus then
    Exit($FFFFFFFF);
  if (Offset = Gen9DcStateRegister) and (Display^.DcStuckReads > 0) then
  begin
    Dec(Display^.DcStuckReads);
    Exit(Display^.DcOld);
  end;
  Result := Display^.Values[Slot(Display^, Offset)];
end;

procedure FakeWrite(Context: Pointer; Offset, Value: LongWord);
var
  Display: PFakeDisplay;
begin
  Display := PFakeDisplay(Context);
  Display^.Trace.Add(Format('W %x=%x', [QWord(Offset), QWord(Value)]));
  { A request's state follows it; DBUF's power state its request. }
  if Offset = Gen9PowerWellDriver then
    Value := (Value and $AAAAAAAA) or ((Value and $AAAAAAAA) shr 1)
  else if Offset = Gen9DbufControl then
  begin
    if (Value and Gen9DbufPowerRequest) <> 0 then
      Value := Value or Gen9DbufPowerState
    else
      Value := Value and not Gen9DbufPowerState;
  end;
  Display^.Values[Slot(Display^, Offset)] := Value;
end;

function FakeWait(Context: Pointer; Offset, Mask, Value, Microseconds: LongWord): Boolean;
begin
  Result := (FakeRead(Context, Offset) and Mask) = Value;
end;

procedure FakeDelay(Context: Pointer; Microseconds: LongWord);
begin
  PFakeDisplay(Context)^.Trace.Add(Format('delay %d', [Microseconds]));
end;

procedure FakeNote(Context: Pointer; What: PChar; Value: LongWord);
begin
  Inc(PFakeDisplay(Context)^.Notes);
  PFakeDisplay(Context)^.Trace.Add('note ' + string(What));
end;

procedure HookCdclkInit(Context: Pointer);
begin
  PFakeDisplay(Context)^.Trace.Add('cdclk-init');
end;

procedure HookCdclkUninit(Context: Pointer);
begin
  PFakeDisplay(Context)^.Trace.Add('cdclk-uninit');
end;

procedure HookReloadDmc(Context: Pointer);
begin
  PFakeDisplay(Context)^.Trace.Add('dmc-reload');
end;

function HookDmcLoaded(Context: Pointer): Boolean;
begin
  Result := PFakeDisplay(Context)^.DmcLoaded;
end;

procedure HookResetPps(Context: Pointer);
begin
  PFakeDisplay(Context)^.Trace.Add('pps-reset');
end;

procedure HookPhyInit(Context: Pointer; Phy: LongInt);
begin
  PFakeDisplay(Context)^.PhyOn[Phy] := True;
  PFakeDisplay(Context)^.Trace.Add(Format('phy-init %d', [Phy]));
end;

procedure HookPhyUninit(Context: Pointer; Phy: LongInt);
begin
  PFakeDisplay(Context)^.PhyOn[Phy] := False;
  PFakeDisplay(Context)^.Trace.Add(Format('phy-uninit %d', [Phy]));
end;

function HookPhyEnabled(Context: Pointer; Phy: LongInt): Boolean;
begin
  Result := PFakeDisplay(Context)^.PhyOn[Phy];
end;

procedure HookIrqOn(Context: Pointer; PipeMask: LongWord);
begin
  PFakeDisplay(Context)^.Trace.Add(Format('irq-on %d', [PipeMask]));
end;

procedure HookIrqOff(Context: Pointer; PipeMask: LongWord);
begin
  PFakeDisplay(Context)^.Trace.Add(Format('irq-off %d', [PipeMask]));
end;

procedure HookCheck(Context: Pointer);
begin
end;

procedure Reset(GeminiLake, DmcLoaded: Boolean);
begin
  if Fake.Trace = nil then
    Fake.Trace := TStringList.Create;
  Fake.Trace.Clear;
  Fake.Used := 0;
  Fake.Notes := 0;
  Fake.DcStuckReads := 0;
  Fake.PhyOn[0] := False;
  Fake.PhyOn[1] := False;
  Fake.PhyOn[2] := False;
  Fake.DmcLoaded := DmcLoaded;
  InitGen9PowerMap(Power.Map, GeminiLake);
  Power.GeminiLake := GeminiLake;
  Power.DbufSlices := 0;
  Power.Access.Context := @Fake;
  Power.Access.Read := @FakeRead;
  Power.Access.Write := @FakeWrite;
  Power.Access.Wait := @FakeWait;
  Power.Access.Delay := @FakeDelay;
  Power.Access.Note := @FakeNote;
  Power.Hooks.Context := @Fake;
  Power.Hooks.InitCdclk := @HookCdclkInit;
  Power.Hooks.UninitCdclk := @HookCdclkUninit;
  Power.Hooks.ReloadDmc := @HookReloadDmc;
  Power.Hooks.DmcLoaded := @HookDmcLoaded;
  Power.Hooks.ResetPanelPower := @HookResetPps;
  Power.Hooks.InitPhy := @HookPhyInit;
  Power.Hooks.UninitPhy := @HookPhyUninit;
  Power.Hooks.PhyEnabled := @HookPhyEnabled;
  Power.Hooks.PipeInterruptsOn := @HookIrqOn;
  Power.Hooks.PipeInterruptsOff := @HookIrqOff;
  Power.Hooks.CheckAfterDcExit := @HookCheck;
end;

{ The first trace line at or after From that starts with Prefix; -1. }
function Find(const Prefix: string; From: LongInt = 0): LongInt;
var
  Index: LongInt;
begin
  if From < 0 then
    From := 0;
  for Index := From to Fake.Trace.Count - 1 do
    if Copy(Fake.Trace[Index], 1, Length(Prefix)) = Prefix then
      Exit(Index);
  Result := -1;
end;

function WellOn(Id: TGen9WellId): Boolean;
begin
  Result := Gen9WellEnabled(@Power, Gen9WellIndex(Power.Map, Id));
end;

function DriverWrite(Index: LongInt; On_: Boolean): string;
var
  Value: LongWord;
begin
  { What was written for the change, from what the driver register holds
    after it: the write keeps the old state bits (the fake sets the new
    ones after it). }
  Value := Peek(Gen9PowerWellDriver);
  if On_ then
    Value := Value and not HswWellState(Index)
  else
    Value := Value or HswWellState(Index);
  Result := Format('W %x=%x', [QWord(Gen9PowerWellDriver), QWord(Value)]);
end;

procedure RunMapChecks;
const
  GeminiLakeNames: array[0..12] of string = ('always-on', 'PW_1', 'DC_off', 'PW_2', 'dpio-common-a',
    'dpio-common-b', 'dpio-common-c', 'AUX_A', 'AUX_B', 'AUX_C', 'DDI_IO_A', 'DDI_IO_B', 'DDI_IO_C');
  BroxtonNames: array[0..5] of string = ('always-on', 'PW_1', 'DC_off', 'PW_2', 'dpio-common-a',
    'dpio-common-bc');
var
  Index: LongInt;
  Domains: TGen9PowerDomains;
begin
  Reset(True, True);
  CheckNumber(Power.Map.WellCount, 13, 'GLK: glk_power_wells has 13 wells');
  for Index := 0 to High(GeminiLakeNames) do
    Check(string(Power.Map.Wells[Index].Name) = GeminiLakeNames[Index], 'GLK well order: ' + GeminiLakeNames[Index]);
  CheckNumber(Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdAuxB)].ControlIndex, 9, 'GLK AUX_B is index 9');
  CheckNumber(Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdDdiIoC)].ControlIndex, 3, 'GLK DDI_IO_C is index 3');
  CheckNumber(Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdPw2)].ControlIndex, 15, 'PW_2 is index 15');
  CheckNumber(Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdPw2)].PipeInterruptMask, 6, 'PW_2 holds pipes B, C');
  CheckNumber(Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdDpioCommonA)].Phy, 1, 'port A is DPIO PHY1');
  CheckNumber(Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdDpioCommonC)].Phy, 2, 'GLK port C is DPIO PHY2');
  Check(not (Gen9DomainInit in Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdDdiIoA)].Domains),
    'GLK DDI IO wells are not INIT''s');
  Check(Gen9DomainGmbus in Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdDcOff)].Domains, 'GMBUS needs DC off');
  Check(not (Gen9DomainGmbus in Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdPw2)].Domains),
    'GMBUS does not need PW_2');
  CheckNumber(Power.Map.AllowedDcMask, 9, 'allowed DC states: DC5 and DC9');
  CheckNumber(Power.Map.TargetDcState, 1, 'target DC state: DC5');
  Reset(False, True);
  CheckNumber(Power.Map.WellCount, 6, 'BXT: bxt_power_wells has 6 wells');
  for Index := 0 to High(BroxtonNames) do
    Check(string(Power.Map.Wells[Index].Name) = BroxtonNames[Index], 'BXT well order: ' + BroxtonNames[Index]);
  CheckNumber(Power.Map.Wells[Gen9WellIndex(Power.Map, Gen9WellIdDpioCommonBc)].Phy, 0, 'BXT ports B, C are PHY0');
  { The crtc domains. }
  Domains := Gen9PipePowerDomains(0, $F, 0, True, False, False);
  Check(Domains = [Gen9DomainPipeA, Gen9DomainTranscoderEdp, Gen9DomainDdiLanesA, Gen9DomainDdiIoA, Gen9DomainAuxA],
    'eDP on pipe A: pipe, eDP transcoder, lanes, IO, AUX A');
  Domains := Gen9PipePowerDomains(1, 1, 1, False, True, True);
  Check(Domains = [Gen9DomainPipeB, Gen9DomainTranscoderB, Gen9DomainDdiLanesB, Gen9DomainDdiIoB,
    Gen9DomainPanelFitterB, Gen9DomainAudioMmio], 'HDMI on pipe B, scaled, audio: no AUX');
end;

procedure RunReferenceChecks;
var
  DcOff, Pw2, PhyBc: LongInt;
  First, Second: LongInt;
  Problem: PChar;
begin
  Reset(False, True);
  { The core's state at boot: PW1 on, DC5 allowed by the DMC. }
  Poke(Gen9PowerWellDriver, HswWellRequest(14) or HswWellState(14));
  Poke(Gen9DcStateRegister, Gen9DcStateUpToDc5);
  SanitizeGen9DcState(Power.Map, Power.Access);
  CheckNumber(Power.Map.DcState, 1, 'sanitize: DC5 tracked as the register says');
  DcOff := Gen9WellIndex(Power.Map, Gen9WellIdDcOff);
  Pw2 := Gen9WellIndex(Power.Map, Gen9WellIdPw2);
  PhyBc := Gen9WellIndex(Power.Map, Gen9WellIdDpioCommonBc);
  Check(not WellOn(Gen9WellIdDcOff), 'DC off reads off while DC5 is allowed');
  { A pipe B HDMI output: DC off, then PW_2, then PHY0 (list order). }
  GetGen9Domain(Power, Gen9DomainPipeB);
  GetGen9Domain(Power, Gen9DomainDdiLanesB);
  First := Find(Format('W %x=0', [Gen9DcStateRegister]));
  Second := Find(DriverWrite(15, True));
  Check((First >= 0) and (Second > First), 'get: DC states off before PW_2''s request');
  Check(Find('irq-on 6', Second) > Second, 'get: pipe B/C interrupts restored after PW_2 came on');
  Check(Find('phy-init 0', Second) > Second, 'get: PHY0 initialized after PW_2');
  CheckNumber(Power.Map.Counts[DcOff], 2, 'DC off counted by both domains');
  CheckNumber(Power.Map.Counts[Pw2], 2, 'PW_2 counted by both domains');
  CheckNumber(Power.Map.Counts[PhyBc], 1, 'PHY0 counted by the lanes only');
  Check(VerifyGen9PowerMap(Power.Map, @Gen9WellEnabled, @Power, Problem) = nil, 'verify: consistent while held');
  { Refcounting: a second get changes nothing, its put neither. }
  Fake.Trace.Clear;
  GetGen9Domain(Power, Gen9DomainPipeB);
  PutGen9Domain(Power, Gen9DomainPipeB);
  CheckNumber(Fake.Trace.Count, 0, 'a nested get and put touch no register');
  { Put in reverse: PHY0, then PW_2, then DC off (DC5 again). }
  PutGen9Domain(Power, Gen9DomainDdiLanesB);
  Check(Find('phy-uninit 0') >= 0, 'put: PHY0 uninitialized with its last user');
  Check(WellOn(Gen9WellIdPw2), 'PW_2 stays for pipe B');
  Fake.Trace.Clear;
  PutGen9Domain(Power, Gen9DomainPipeB);
  First := Find('irq-off 6');
  Second := Find(DriverWrite(15, False));
  Check((First >= 0) and (Second > First), 'put: pipe B/C interrupts reset before PW_2 goes off');
  Check(Find(Format('W %x=1', [Gen9DcStateRegister]), Second) > Second, 'put: DC5 after PW_2 is off');
  CheckNumber(Fake.Notes, 0, 'no warnings on the way');
  Check(VerifyGen9PowerMap(Power.Map, @Gen9WellEnabled, @Power, Problem) = nil, 'verify: consistent when all put');
  { Without the DMC the DC off well's disable leaves DC states off. }
  Reset(False, False);
  Poke(Gen9PowerWellDriver, HswWellRequest(14) or HswWellState(14));
  GetGen9Domain(Power, Gen9DomainGmbus);
  PutGen9Domain(Power, Gen9DomainGmbus);
  CheckNumber(Peek(Gen9DcStateRegister), 0, 'no DMC: no DC5 when DC off is put');
end;

procedure RunAsyncChecks;
var
  PhyA: LongInt;
begin
  Reset(True, True);
  Poke(Gen9PowerWellDriver, HswWellRequest(14) or HswWellState(14));
  PhyA := Gen9WellIndex(Power.Map, Gen9WellIdDpioCommonA);
  GetGen9Domain(Power, Gen9DomainAuxA);
  Check(Fake.PhyOn[1] and WellOn(Gen9WellIdAuxA), 'AUX A: PHY1 and the AUX_A well on');
  { put_async, then a get before the delay: the reference is taken over. }
  PutGen9PowerDomainAsync(Power.Map, Gen9DomainAuxA);
  Fake.Trace.Clear;
  GetGen9Domain(Power, Gen9DomainAuxA);
  CheckNumber(Fake.Trace.Count, 0, 'a get takes the pending async put over (no off and on)');
  CheckNumber(Power.Map.Counts[PhyA], 1, 'still one reference');
  PutGen9PowerDomainAsync(Power.Map, Gen9DomainAuxA);
  Check(WellOn(Gen9WellIdAuxA), 'an async put leaves the well on until the delay');
  Check(FlushGen9AsyncPuts(Power.Map, @SwitchGen9Well, @Power), 'the delayed put runs');
  Check(not WellOn(Gen9WellIdAuxA) and not Fake.PhyOn[1], 'after it AUX_A and PHY1 are off');
  CheckNumber(Power.Map.Counts[PhyA], 0, 'no reference left');
  Check(not FlushGen9AsyncPuts(Power.Map, @SwitchGen9Well, @Power), 'nothing left to flush');
end;

procedure RunDcStateChecks;
var
  Rewrites: LongInt;
  Index: LongInt;
begin
  Reset(False, True);
  { gen9_write_dc_state: rewritten while it reads back wrong. }
  Fake.DcOld := Gen9DcStateUpToDc5;
  Fake.DcStuckReads := 3;
  WriteGen9DcState(Power.Access, Gen9DcStateDisable);
  Rewrites := 0;
  for Index := 0 to Fake.Trace.Count - 1 do
    if Fake.Trace[Index] = Format('W %x=0', [Gen9DcStateRegister]) then
      Inc(Rewrites);
  CheckNumber(Rewrites, 4, 'DC state written once and rewritten for each of 3 stale reads');
  CheckNumber(Fake.Notes, 0, 'it stuck in the end: no warning');
  { It never sticks: 100 rewrites, then a warning. }
  Reset(False, True);
  Fake.DcOld := Gen9DcStateUpToDc5;
  Fake.DcStuckReads := 1000;
  WriteGen9DcState(Power.Access, Gen9DcStateDisable);
  CheckNumber(Fake.Trace.Count, 102, '1 write, 100 rewrites, 1 warning');
  CheckNumber(Fake.Notes, 1, 'a DC state that does not stick is warned about');
  { gen9_set_dc_state keeps the other bits and masks what is not allowed. }
  Reset(False, True);
  Poke(Gen9DcStateRegister, $100);
  SetGen9DcState(Power.Map, Power.Access, Gen9DcStateUpToDc6);
  CheckNumber(Peek(Gen9DcStateRegister), $100, 'DC6 is not allowed on GLK/BXT: masked out');
  CheckNumber(Fake.Notes, 1, 'and warned about');
  SetGen9DcState(Power.Map, Power.Access, Gen9DcStateDc9);
  CheckNumber(Peek(Gen9DcStateRegister), $108, 'DC9 set, the other bits kept');
  CheckNumber(Power.Map.DcState, 8, 'DC9 tracked');
  { A DMC that changed the state behind the driver is noted. }
  Fake.Notes := 0;
  Poke(Gen9DcStateRegister, $101);
  SetGen9DcState(Power.Map, Power.Access, Gen9DcStateDisable);
  CheckNumber(Fake.Notes, 1, 'a DC state mismatch is noted');
  CheckNumber(Peek(Gen9DcStateRegister), $100, 'DC states disabled');
  { DC5 with PW_2 on is warned about (assert_can_enable_dc5). }
  Reset(False, True);
  Poke(Gen9PowerWellDriver, HswWellRequest(15) or HswWellState(15));
  EnableGen9Dc5(Power.Map, Power.Access, True);
  CheckNumber(Fake.Notes, 1, 'DC5 with PW_2 on is warned about');
  { DBUF and the PCH handshake. }
  Reset(False, True);
  EnableGen9Dbuf(Power.Access, Power.DbufSlices);
  CheckNumber(Peek(Gen9DbufControl), Gen9DbufPowerRequest or Gen9DbufPowerState, 'DBUF S1 requested and on');
  CheckNumber(Power.DbufSlices, 1, 'one slice enabled');
  Check(Find('delay 10') >= 0, 'DBUF settles 10 us');
  DisableGen9Dbuf(Power.Access, Power.DbufSlices);
  CheckNumber(Peek(Gen9DbufControl), 0, 'DBUF off');
  Poke(Gen9ResetWarningOptions, $13);
  SetGen9PchResetHandshake(Power.Access, False);
  CheckNumber(Peek(Gen9ResetWarningOptions), 3, 'RESET_PCH_HANDSHAKE_ENABLE cleared (bit 4)');
  { The display clock gating. }
  Reset(True, True);
  ApplyGen9DisplayClockGating(Power.Access, True);
  CheckNumber(Peek($42080), 8, 'GLK: SKL_EDP_PSR_FIX_RDWRAP');
  CheckNumber(Peek($46430), $2000, 'GLK: MASK_WAKEMEM');
  CheckNumber(Peek($45000), $80000000, 'GLK: DISP_FBC_MEMORY_WAKE');
  CheckNumber(Peek($46530), $6000, 'GLK: PWM1/PWM2 clock gating off');
  CheckNumber(Peek($42060), 0, 'GLK: RM_TIMEOUT untouched');
  Reset(False, True);
  ApplyGen9DisplayClockGating(Power.Access, False);
  CheckNumber(Peek($42060), 950, 'BXT: RM_TIMEOUT 950');
  CheckNumber(Peek($45000), $80008000, 'BXT: DISP_FBC_WM_DIS too');
end;

procedure RunSuspendResumeChecks;
var
  DcOff, DbufOff, CdclkOff, Pw1Off, Dc9: LongInt;
  Dc9Off, DcDisable, Handshake, Pw1On, CdclkOn, DbufOn, Reload, Pw2On: LongInt;
  Problem: PChar;
begin
  Reset(True, True);
  { Boot: every INIT well on, the BIOS's requests taken over. }
  Poke(Gen9PowerWellBios, HswWellRequest(15));
  Poke(Gen9ResetWarningOptions, Gen9ResetPchHandshakeEnable);
  InitGen9DisplayPowerHardware(Power, False);
  Check(Power.Map.InitHeld, 'boot: INIT held');
  Check(not WellOn(Gen9WellIdDdiIoA), 'boot: the DDI IO wells are not INIT''s (DDI_IO_A off)');
  Check(WellOn(Gen9WellIdPw2) and WellOn(Gen9WellIdAuxC) and Fake.PhyOn[0] and Fake.PhyOn[1] and Fake.PhyOn[2],
    'boot: PW_2, the AUX wells and every PHY on');
  CheckNumber(Peek(Gen9PowerWellBios), 0, 'sync_hw: the BIOS request moved to the driver');
  CheckNumber(Peek(Gen9ResetWarningOptions), 0, 'core init: the PCH reset handshake off');
  Check(Find('dmc-reload') < 0, 'boot: the DMC is not reloaded by the core init');
  Check(VerifyGen9PowerMap(Power.Map, @Gen9WellEnabled, @Power, Problem) = nil, 'boot: consistent');
  { A lit eDP pipe A and the driver's first commit. }
  GetGen9Domain(Power, Gen9DomainPipeA);
  GetGen9Domain(Power, Gen9DomainDdiIoA);
  GetGen9Domain(Power, Gen9DomainAuxA);
  EnableGen9PowerWells(Power);
  Check(not WellOn(Gen9WellIdPw2), 'INIT given back: PW_2 off (pipe A needs only PW_1)');
  Check(WellOn(Gen9WellIdDcOff), 'eDP''s AUX A keeps DC off: no DC5 while lit');
  Check(Fake.PhyOn[1] and not Fake.PhyOn[0] and not Fake.PhyOn[2], 'only port A''s PHY1 stays');
  CheckNumber(Fake.Notes, 0, 'boot: no warnings');
  { Suspend: the pipe darkened, the INIT reference taken
    (intel_power_domains_disable), then suspend_late. }
  PutGen9Domain(Power, Gen9DomainAuxA);
  PutGen9Domain(Power, Gen9DomainDdiIoA);
  PutGen9Domain(Power, Gen9DomainPipeA);
  CheckNumber(Peek(Gen9DcStateRegister), 1, 'dark: DC5 entered (runtime, the DMC loaded)');
  DisableGen9PowerWells(Power);
  CheckNumber(Peek(Gen9DcStateRegister), 0, 'intel_power_domains_disable: DC states off again');
  Fake.Trace.Clear;
  SuspendGen9DisplayPower(Power);
  { DC off's put enables DC5 again; bxt_display_core_uninit's
    gen9_disable_dc_states takes it away. }
  DcOff := Find(Format('W %x=1', [Gen9DcStateRegister]));
  DcOff := Find(Format('W %x=0', [Gen9DcStateRegister]), DcOff + 1);
  { intel_de_rmw keeps the read-only state bit in the write. }
  DbufOff := Find(Format('W %x=%x', [Gen9DbufControl, QWord(Gen9DbufPowerState)]));
  CdclkOff := Find('cdclk-uninit');
  Pw1Off := Find(Format('W %x=%x', [Gen9PowerWellDriver, QWord(HswWellState(14))]));
  Dc9 := Find(Format('W %x=8', [Gen9DcStateRegister]));
  Check((DcOff >= 0) and (DbufOff > DcOff), 'suspend: DC states off, then DBUF off');
  Check(CdclkOff > DbufOff, 'suspend: then CDCLK to its bypass');
  Check(Pw1Off > CdclkOff, 'suspend: then PW_1''s request removed');
  Check(Find('delay 10', Pw1Off) > Pw1Off, 'suspend: 10 us after PW_1');
  Check(Find('pps-reset', Pw1Off) > Pw1Off, 'suspend: the panel sequencer reset (bxt_pps_reset_all)');
  Check(Dc9 > Find('pps-reset'), 'suspend: DC9 last');
  Check(Power.Map.DisplayCoreSuspended, 'suspend: core suspended');
  Check(not WellOn(Gen9WellIdPw1) and not WellOn(Gen9WellIdPw2), 'suspend: PW_1 and PW_2 off');
  CheckNumber(Fake.Notes, 0, 'suspend: no warnings');
  { The hardware loses its state; the DMC's program too. }
  Poke(Gen9PowerWellDriver, 0);
  Poke(Gen9ResetWarningOptions, Gen9ResetPchHandshakeEnable);
  Fake.PhyOn[1] := False;
  Fake.Trace.Clear;
  ResumeGen9DisplayPower(Power);
  Dc9Off := Find(Format('W %x=0', [Gen9DcStateRegister]));
  DcDisable := Find(Format('W %x=0', [Gen9DcStateRegister]), Dc9Off + 1);
  Handshake := Find(Format('W %x=0', [Gen9ResetWarningOptions]));
  Pw1On := Find(Format('W %x=%x', [Gen9PowerWellDriver, QWord(HswWellRequest(14))]));
  CdclkOn := Find('cdclk-init');
  DbufOn := Find(Format('W %x=%x', [Gen9DbufControl, QWord(Gen9DbufPowerRequest)]));
  Reload := Find('dmc-reload');
  Pw2On := Find(Format('W %x=', [Gen9PowerWellDriver]), Reload);
  Check(Dc9Off = 0, 'resume: DC9 left first (bxt_disable_dc9)');
  Check(DcDisable > Dc9Off, 'resume: core init''s DC_STATE_DISABLE');
  Check(Handshake > DcDisable, 'resume: then the PCH handshake off');
  Check(Pw1On > Handshake, 'resume: then PW_1');
  Check(CdclkOn > Pw1On, 'resume: then CDCLK');
  Check(DbufOn > CdclkOn, 'resume: then DBUF');
  Check(Reload > DbufOn, 'resume: then the DMC program reloaded');
  CheckNumber(Power.Map.DcState, 0, 'resume: DC state tracking cleared by the reload');
  Check(Pw2On > Reload, 'resume: the INIT wells after the core');
  Check(Power.Map.InitHeld and WellOn(Gen9WellIdPw2) and Fake.PhyOn[1], 'resume: INIT held, wells and PHYs on');
  Check(not Power.Map.DisplayCoreSuspended, 'resume: core no longer suspended');
  Check(VerifyGen9PowerMap(Power.Map, @Gen9WellEnabled, @Power, Problem) = nil, 'resume: consistent');
  CheckNumber(Fake.Notes, 0, 'resume: no warnings');
  { Unused wells left on are turned off (sanitize_state). }
  EnableGen9PowerWells(Power);
  Poke(Gen9PowerWellDriver, Peek(Gen9PowerWellDriver) or HswWellRequest(15) or HswWellState(15));
  CheckNumber(SanitizeGen9PowerWells(Power.Map, @Gen9WellEnabled, @SwitchGen9Well, @Power), 1,
    'sanitize: one well on without a user');
  Check(not WellOn(Gen9WellIdPw2), 'sanitize: PW_2 turned off');
end;

procedure RunGen9PowerTests;
begin
  RunMapChecks;
  RunReferenceChecks;
  RunAsyncChecks;
  RunDcStateChecks;
  RunSuspendResumeChecks;
  FreeAndNil(Fake.Trace);
end;

end.
