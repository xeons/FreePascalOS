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

  The order follows Linux's drivers/gpu/drm/i915/i915_driver.c
  (i915_drm_suspend, i915_drm_suspend_late, i915_drm_resume_early,
  i915_drm_resume) and display/intel_display_driver.c
  (intel_display_driver_suspend/resume):

  Copyright 2003-2026 Intel Corporation (and others, see i915_driver.c)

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
  The Gen9 LP display through a suspend to RAM
  (docs/architecture/intel-graphics-gen9.md, "Suspend and resume").
  Before the GT: every INIT well on, the hotplug thread held, every lit
  pipe darkened through the mode set (the KMS core's recommit lights
  them again after resuming), the panel's forced VDD off, display
  audio's power given back. After the GT and the interrupts: the
  display core uninitialized and DC9. Resuming, the reverse: DC9 left
  and the core initialized again (the DMC reloaded), GMBUS reset, the
  panel power sequencer programmed again, hotplug detection on and its
  thread resynced, audio's power taken again, and the INIT reference
  given back 100 ms later, after the recommit took what the lit pipes
  need.
}
unit Drivers.IntelGen9Suspend;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ i915_drm_suspend's display part (before the GT is parked). }
procedure PrepareGen9DisplaySuspend(Gpu: PIntelGpu);
{ i915_drm_suspend_late's (after the interrupts were quieted). }
procedure FinishGen9DisplaySuspend(Gpu: PIntelGpu);
{ i915_drm_resume_early's (before anything else touches the display). }
procedure BeginGen9DisplayResume(Gpu: PIntelGpu);
{ i915_drm_resume's (after the interrupts are on again). }
procedure FinishGen9DisplayResume(Gpu: PIntelGpu);

implementation

uses
  Debug.Output,
  Drivers.IntelPanelPower,
  Drivers.IntelGmbus,
  Drivers.IntelGen8Interrupts,
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9Power,
  Drivers.IntelGen9Modeset,
  Drivers.IntelGen9Hotplug;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure PrepareGen9DisplaySuspend(Gpu: PIntelGpu);
var
  Darkened: LongInt;
begin
  Gpu^.Gen9.Suspended := True;
  { intel_power_domains_disable. }
  HoldGen9PowerForSuspend(Gpu);
  BlockGen9Hotplug(Gpu);
  { drm_atomic_helper_suspend. }
  Darkened := DarkenGen9Pipes(Gpu);
  { intel_dp_encoder_suspend: intel_pps_vdd_off_sync. }
  if (Gpu^.Gen9.Panel.Sequencer >= 0) and IntelPanelHasVdd(Gpu) then
    IntelPanelVddOff(Gpu);
  { The audio component gives its power back over a suspend. }
  if Gpu^.Gen9.AudioPowerHeld then
  begin
    ReleaseGen9Power(Gpu, Gen9DomainAudioPlayback);
    ReleaseGen9Power(Gpu, Gen9DomainAudioMmio);
  end;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('suspend: ');
  DebugWriteDecimal(Darkened);
  DebugWriteLine(' pipes darkened through the mode set, hotplug held');
  DebugEndMessage;
end;

procedure FinishGen9DisplaySuspend(Gpu: PIntelGpu);
begin
  SuspendGen9DisplayPower(Gpu);
end;

procedure BeginGen9DisplayResume(Gpu: PIntelGpu);
begin
  ResumeGen9DisplayPower(Gpu);
end;

procedure FinishGen9DisplayResume(Gpu: PIntelGpu);
begin
  { intel_gmbus_reset. }
  ResetIntelGmbus(Gpu);
  { intel_pps_encoder_reset (intel_mode_config_reset). }
  if Gpu^.Gen9.Panel.Sequencer >= 0 then
    ResetIntelPanelPower(Gpu);
  { intel_hpd_init: the detection logic on again. }
  EnableGen9HotplugDetection(Gpu);
  if Gpu^.Gen9.AudioPowerHeld then
  begin
    AcquireGen9Power(Gpu, Gen9DomainAudioMmio);
    AcquireGen9Power(Gpu, Gen9DomainAudioPlayback);
  end;
  UnblockGen9Hotplug(Gpu);
  Gpu^.Gen9.Suspended := False;
  { intel_power_domains_enable, after intel_display_driver_resume's
    commit: here the commit follows (the KMS core's recommit), so the
    INIT reference goes 100 ms later. }
  ReleaseGen9PowerInitLater(Gpu);
  if Gpu^.Gen9.Enabled then
    Log('resume: display core back, hotplug resynced; the pipes are lit by the recommit')
  else
    Log('resume: display core back; intel.modeset=off, so nothing lights the panel again');
end;

end.
