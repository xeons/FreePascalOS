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

  The sequences follow Linux's drivers/gpu/drm/i915/display/intel_pps.c
  (pps_initial_setup, bxt_initial_pps_idx, intel_pps_init_late,
  wait_panel_status, wait_panel_power_cycle, intel_pps_vdd_on_unlocked,
  intel_pps_vdd_off_sync_unlocked, intel_pps_on_unlocked,
  intel_pps_off_unlocked, intel_pps_backlight_on/off):

  Copyright 2020 Intel Corporation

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
  Sequencing the eDP panel's power on Broxton and Gemini Lake
  (docs/architecture/intel-graphics-gen9.md, "Panel power and
  backlight"; the delays are Drivers.IntelPanelPowerTimings'). The
  sequencer is the VBT's backlight controller, else the one with the
  panel on, else the one with VDD forced, else 0; its delay registers
  are written once at the start. The panel's power goes on and off
  through PP_CONTROL with PP_STATUS waited for (10 ms steps, 5 s at
  most), the power cycle delay counted from when it went off, VDD
  forced on around AUX transfers to a dark panel, the backlight enable
  bit set after the backlight-on delay and cleared before the
  backlight-off delay. Passive level (the waits sleep); the caller holds
  the Gen9 lock.
}
unit Drivers.IntelPanelPower;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Chooses the sequencer, plans the delays and programs them (logged). }
procedure InitIntelPanelPower(Gpu: PIntelGpu);
function IntelPanelHasPower(Gpu: PIntelGpu): Boolean;
function IntelPanelHasVdd(Gpu: PIntelGpu): Boolean;
{ VDD forced on; True if it was off (the caller turns it off again). }
function IntelPanelVddOn(Gpu: PIntelGpu): Boolean;
procedure IntelPanelVddOff(Gpu: PIntelGpu);
{ The panel's power on and off; False (logged) if PP_STATUS never said
  so. }
function IntelPanelPowerOn(Gpu: PIntelGpu): Boolean;
function IntelPanelPowerOff(Gpu: PIntelGpu): Boolean;
procedure IntelPanelBacklightOn(Gpu: PIntelGpu);
procedure IntelPanelBacklightOff(Gpu: PIntelGpu);
{ intel_pps_encoder_reset after a resume (and the bxt_pps_reset that DC9
  asked for): the delays and the power cycle field programmed again;
  VDD left as it is. }
procedure ResetIntelPanelPower(Gpu: PIntelGpu);

implementation

uses
  Debug.Output,
  Kernel.Clock,
  Kernel.Scheduler,
  Drivers.IntelMmio,
  Drivers.IntelPanelPowerTimings,
  Drivers.IntelGen9State;

const
  StatusPollMilliseconds = 10;
  StatusTimeoutMilliseconds = 5000;

function ControlRegister(Gpu: PIntelGpu): LongWord;
begin
  Result := PanelPowerRegister(PanelPowerControlBase, Gpu^.Gen9.Panel.Sequencer);
end;

function StatusRegister(Gpu: PIntelGpu): LongWord;
begin
  Result := PanelPowerRegister(PanelPowerStatusBase, Gpu^.Gen9.Panel.Sequencer);
end;

function IntelPanelHasPower(Gpu: PIntelGpu): Boolean;
begin
  Result := (IntelRead32(Gpu^.Mmio, StatusRegister(Gpu)) and PanelPowerStatusOn) <> 0;
end;

function IntelPanelHasVdd(Gpu: PIntelGpu): Boolean;
begin
  Result := (IntelRead32(Gpu^.Mmio, ControlRegister(Gpu)) and PanelForceVdd) <> 0;
end;

{ bxt_initial_pps_idx with pps_has_pp_on, then pps_has_vdd_on, then any. }
function FindSequencer(Gpu: PIntelGpu): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to BroxtonPanelPowerSequencers - 1 do
    if (IntelRead32(Gpu^.Mmio, PanelPowerRegister(PanelPowerStatusBase, Index)) and PanelPowerStatusOn) <> 0 then
      Exit(Index);
  for Index := 0 to BroxtonPanelPowerSequencers - 1 do
    if (IntelRead32(Gpu^.Mmio, PanelPowerRegister(PanelPowerControlBase, Index)) and PanelForceVdd) <> 0 then
      Exit(Index);
  Result := 0;
end;

{ pps_init_registers (VDD left as it is). }
procedure WriteRegisters(Gpu: PIntelGpu);
var
  Panel: ^TIntelPanelPower;
begin
  Panel := @Gpu^.Gen9.Panel;
  IntelWrite32(Gpu^.Mmio, PanelPowerRegister(PanelPowerOnDelaysBase, Panel^.Sequencer),
    PanelPowerOnDelaysValue(Panel^.Plan));
  IntelWrite32(Gpu^.Mmio, PanelPowerRegister(PanelPowerOffDelaysBase, Panel^.Sequencer),
    PanelPowerOffDelaysValue(Panel^.Plan));
  IntelModify32(Gpu^.Mmio, ControlRegister(Gpu), PanelPowerCycleDelayMask, PanelPowerCycleField(Panel^.Plan));
  Panel^.ResetPending := False;
end;

procedure ResetIntelPanelPower(Gpu: PIntelGpu);
begin
  if Gpu^.Gen9.Panel.Sequencer < 0 then
    Exit;
  WriteRegisters(Gpu);
end;

{ bxt_power_sequencer_idx: a sequencer reset by DC9 is programmed again
  before it is used. }
procedure CheckReset(Gpu: PIntelGpu);
begin
  if Gpu^.Gen9.Panel.ResetPending then
    WriteRegisters(Gpu);
end;

procedure InitIntelPanelPower(Gpu: PIntelGpu);
var
  Panel: ^TIntelPanelPower;
  Hardware: TPanelPowerDelays;
  FromVbt: Boolean;
  Now: QWord;
begin
  Panel := @Gpu^.Gen9.Panel;
  Panel^.Sequencer := PanelPowerSequencerFromVbt(Gpu^.Vbt);
  FromVbt := Panel^.Sequencer >= 0;
  if not FromVbt then
    Panel^.Sequencer := FindSequencer(Gpu);
  DecodePanelPowerRegisters(IntelRead32(Gpu^.Mmio, PanelPowerRegister(PanelPowerOnDelaysBase, Panel^.Sequencer)),
    IntelRead32(Gpu^.Mmio, PanelPowerRegister(PanelPowerOffDelaysBase, Panel^.Sequencer)),
    IntelRead32(Gpu^.Mmio, ControlRegister(Gpu)), Hardware);
  PlanPanelPower(Hardware, Gpu^.Vbt.PowerSequence, Panel^.Plan);
  WriteRegisters(Gpu);
  { pps_init_timestamps. }
  Now := UptimeMilliseconds;
  Panel^.PowerOffTime := Now;
  Panel^.LastPowerOnTime := Now;
  Panel^.LastBacklightOffTime := Now;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('eDP panel power: sequencer ');
  DebugWriteDecimal(Panel^.Sequencer);
  if FromVbt then
    DebugWrite(' (the VBT''s)')
  else
    DebugWrite(' (found)');
  DebugWrite(', power up ');
  DebugWriteDecimal(Panel^.Plan.PowerUpMilliseconds);
  DebugWrite(' ms, backlight on ');
  DebugWriteDecimal(Panel^.Plan.BacklightOnMilliseconds);
  DebugWrite(' / off ');
  DebugWriteDecimal(Panel^.Plan.BacklightOffMilliseconds);
  DebugWrite(' ms, power down ');
  DebugWriteDecimal(Panel^.Plan.PowerDownMilliseconds);
  DebugWrite(' ms, power cycle ');
  DebugWriteDecimal(Panel^.Plan.PowerCycleMilliseconds);
  DebugWrite(' ms (PP_ON 0x');
  DebugWriteHex(PanelPowerOnDelaysValue(Panel^.Plan), 8);
  DebugWrite(', PP_OFF 0x');
  DebugWriteHex(PanelPowerOffDelaysValue(Panel^.Plan), 8);
  DebugWriteLine(')');
  DebugEndMessage;
end;

procedure LogTimeout(What: PChar; Status, Control: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('eDP panel ');
  DebugWrite(What);
  DebugWrite(': PP_STATUS timeout (PP_STATUS 0x');
  DebugWriteHex(Status, 8);
  DebugWrite(', PP_CONTROL 0x');
  DebugWriteHex(Control, 8);
  DebugWriteLine(')');
  DebugEndMessage;
end;

function WaitPanelStatus(Gpu: PIntelGpu; Mask, Value: LongWord; What: PChar): Boolean;
var
  Waited: LongWord;
  Status: LongWord;
begin
  Waited := 0;
  repeat
    Status := IntelRead32(Gpu^.Mmio, StatusRegister(Gpu));
    if (Status and Mask) = Value then
      Exit(True);
    SleepMilliseconds(StatusPollMilliseconds);
    Inc(Waited, StatusPollMilliseconds);
  until Waited >= StatusTimeoutMilliseconds;
  LogTimeout(What, Status, IntelRead32(Gpu^.Mmio, ControlRegister(Gpu)));
  Result := False;
end;

{ wait_remaining_ms_from_jiffies. }
procedure WaitRemaining(Since, Milliseconds: QWord);
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  if Now < Since + Milliseconds then
    SleepMilliseconds(Since + Milliseconds - Now);
end;

function WaitPowerCycle(Gpu: PIntelGpu): Boolean;
begin
  WaitRemaining(Gpu^.Gen9.Panel.PowerOffTime, Gpu^.Gen9.Panel.Plan.PowerCycleMilliseconds);
  Result := WaitPanelStatus(Gpu, PanelIdleCycleMask, PanelIdleCycleValue, 'power cycle');
end;

function IntelPanelVddOn(Gpu: PIntelGpu): Boolean;
begin
  CheckReset(Gpu);
  if IntelPanelHasVdd(Gpu) then
    Exit(False);
  if not IntelPanelHasPower(Gpu) then
    WaitPowerCycle(Gpu);
  IntelModify32(Gpu^.Mmio, ControlRegister(Gpu), PanelForceVdd, PanelForceVdd);
  IntelRead32(Gpu^.Mmio, ControlRegister(Gpu));
  { A dark panel needs its power-up delay before AUX answers. }
  if not IntelPanelHasPower(Gpu) then
    SleepMilliseconds(Gpu^.Gen9.Panel.Plan.PowerUpMilliseconds);
  Result := True;
end;

procedure IntelPanelVddOff(Gpu: PIntelGpu);
var
  Control: LongWord;
begin
  if not IntelPanelHasVdd(Gpu) then
    Exit;
  Control := IntelRead32(Gpu^.Mmio, ControlRegister(Gpu)) and not PanelForceVdd;
  IntelWrite32(Gpu^.Mmio, ControlRegister(Gpu), Control);
  IntelRead32(Gpu^.Mmio, ControlRegister(Gpu));
  if (Control and PanelPowerOn) = 0 then
    Gpu^.Gen9.Panel.PowerOffTime := UptimeMilliseconds;
end;

function IntelPanelPowerOn(Gpu: PIntelGpu): Boolean;
begin
  CheckReset(Gpu);
  if IntelPanelHasPower(Gpu) then
    Exit(True);
  WaitPowerCycle(Gpu);
  IntelModify32(Gpu^.Mmio, ControlRegister(Gpu), PanelPowerOn or PanelPowerReset, PanelPowerOn or PanelPowerReset);
  IntelRead32(Gpu^.Mmio, ControlRegister(Gpu));
  Result := WaitPanelStatus(Gpu, PanelIdleOnMask, PanelIdleOnValue, 'power on');
  Gpu^.Gen9.Panel.LastPowerOnTime := UptimeMilliseconds;
end;

function IntelPanelPowerOff(Gpu: PIntelGpu): Boolean;
begin
  { Panel power and forced VDD off together (some panels need both). }
  IntelModify32(Gpu^.Mmio, ControlRegister(Gpu), PanelPowerOn or PanelPowerReset or PanelForceVdd or
    PanelBacklightEnable, 0);
  IntelRead32(Gpu^.Mmio, ControlRegister(Gpu));
  Result := WaitPanelStatus(Gpu, PanelIdleOffMask, PanelIdleOffValue, 'power off');
  Gpu^.Gen9.Panel.PowerOffTime := UptimeMilliseconds;
end;

procedure IntelPanelBacklightOn(Gpu: PIntelGpu);
begin
  WaitRemaining(Gpu^.Gen9.Panel.LastPowerOnTime, Gpu^.Gen9.Panel.Plan.BacklightOnMilliseconds);
  IntelModify32(Gpu^.Mmio, ControlRegister(Gpu), PanelBacklightEnable, PanelBacklightEnable);
  IntelRead32(Gpu^.Mmio, ControlRegister(Gpu));
end;

procedure IntelPanelBacklightOff(Gpu: PIntelGpu);
begin
  IntelModify32(Gpu^.Mmio, ControlRegister(Gpu), PanelBacklightEnable, 0);
  IntelRead32(Gpu^.Mmio, ControlRegister(Gpu));
  Gpu^.Gen9.Panel.LastBacklightOffTime := UptimeMilliseconds;
  WaitRemaining(Gpu^.Gen9.Panel.LastBacklightOffTime, Gpu^.Gen9.Panel.Plan.BacklightOffMilliseconds);
end;

end.
