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
  The Intel driver's stop and removal (docs/architecture/stop-and-start.md),
  after Linux's i915_pci_remove (i915_driver_remove), display 9 to 13:

    i915_driver_remove                here
    ------------------                ----
    i915_driver_unregister:
      intel_display_driver_unregister StopIntelGpu: the backlight
        (backlight, audio component,    withdrawn (Gen9 LP), the display
        drm_atomic_helper_shutdown)     audio's provider withdrawn; the
                                        unplug's commit (Graphics.
                                        DeviceUnplug) puts every pipe's
                                        plane 1 back on the firmware's
                                        framebuffer instead of turning
                                        the pipes off
      intel_gt_driver_unregister      -
    drm_dev_unplug                    Graphics.DeviceUnplug: files husked
                                        (contexts and their jobs go),
                                        mappings redirected
    i915_gem_suspend                  each engine waited for (idle), its
                                        scheduler finished; RC6 and RPS
                                        off (the suspend's GT power path)
    intel_hpd_cancel_work,            the hotplug, power-well and GT
      flush work                        worker threads end
    intel_irq_uninstall               DisconnectIntelInterrupts
    i915_gem_driver_remove,           RemoveIntelGpu: the engines'
      intel_gt_driver_remove,           kernel contexts, status pages,
      i915_driver_hw_remove             indirect batches and default
                                        images; the GGTT's mapping and
                                        scratch page; the registers'
                                        mapping; the record

  The divergence: Linux's shutdown turns every CRTC off and the next
  probe lights them again by a full mode set. This driver keeps the
  firmware's modes (intel.modeset=off, the default), so a dark pipe
  would stay dark: the stop leaves the pipes lit on the firmware's
  framebuffer (its GGTT range was kept for it), the kernel's console
  draws there again, and the next start takes the display over from it
  as at boot. The display engine keeps reading memory, so the stop's
  fence leaves bus mastering and the IOMMU alone
  (DriverFlagScansOutAfterStop).

  While the GT start's thread runs (self tests, the default images) the
  driver refuses to stop.
}
unit Drivers.IntelGpuStop;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

function RefuseIntelGpuStop(Node: PDeviceNode): PChar;
function StopIntelGpu(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
procedure RemoveIntelGpu(Node: PDeviceNode);

implementation

uses
  Drivers.IntelTypecDisplay,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.LedgerOwners,
  Io.Dma,
  Debug.Output,
  Debug.FramebufferConsole,
  Graphics.Types,
  Graphics.Scheduler,
  Graphics.DeviceUnplug,
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes,
  Drivers.IntelExeclists,
  Drivers.IntelGtPower,
  Drivers.IntelHardwareContexts,
  Drivers.IntelGgttObjects,
  Drivers.IntelInterrupts,
  Drivers.IntelAudioPorts,
  Drivers.IntelGen9Backlight;

const
  StopWaitMilliseconds = 2000;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function RefuseIntelGpuStop(Node: PDeviceNode): PChar;
var
  Gpu: PIntelGpu;
begin
  Result := nil;
  Gpu := PIntelGpu(Node^.DriverContext);
  FullMemoryBarrier;
  if (Gpu <> nil) and Gpu^.GtStartRunning then
    Result := 'the GT is still starting (its self tests run); try again when it is done';
end;

{ i915_gem_suspend: the files' work is gone with their contexts; what
  the engines still run is waited for, then the schedulers end. }
procedure StopEngines(Gpu: PIntelGpu);
var
  Index: LongInt;
  Engine: PIntelEngine;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    if not WaitForIntelEngineIdle(Engine, StopWaitMilliseconds) then
      Log('stop: an engine was still busy (its work is lost)');
    if Engine^.SchedulerStarted and not FinishGraphicsScheduler(@Engine^.Scheduler, StopWaitMilliseconds) then
      Log('stop: an engine''s scheduler did not finish');
    CancelTimer(Engine^.TimesliceTimer);
    CancelTimer(Engine^.PreemptTimer);
    CancelDeferredCall(Engine^.TimesliceCall);
    CancelDeferredCall(Engine^.PreemptCall);
  end;
  if Gpu^.GtStarted then
    SuspendIntelGtPower(Gpu);
end;

procedure WaitForThread(var Ended: TEvent; Started: Boolean; What: PChar);
begin
  if Started and (WaitForEventWithOptions(Ended, StopWaitMilliseconds, False) <> WaitSignaled) then
    Log(What);
end;

{ intel_hpd_cancel_work and the flushes: the driver's threads end. }
procedure StopThreads(Gpu: PIntelGpu);
begin
  Gpu^.ThreadsStopping := True;
  FullMemoryBarrier;
  if Gpu^.Gen9.HotplugThreadStarted then
    SignalEvent(Gpu^.Gen9.HotplugWakeup);
  if Gpu^.Gen9.PowerThreadStarted then
    SignalEvent(Gpu^.Gen9.PowerWakeup);
  if Gpu^.WorkerRunning then
    SignalEvent(Gpu^.WorkerWakeup);
  StopIntelTypec(Gpu);
  WaitForThread(Gpu^.Gen9.HotplugEnded, Gpu^.Gen9.HotplugThreadStarted, 'stop: the hotplug thread did not end');
  WaitForThread(Gpu^.Gen9.PowerEnded, Gpu^.Gen9.PowerThreadStarted, 'stop: the power-well thread did not end');
  WaitForThread(Gpu^.WorkerEnded, Gpu^.WorkerRunning, 'stop: the GT worker did not end');
end;

function StopIntelGpu(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Gpu: PIntelGpu;
begin
  Result := True;
  Gpu := PIntelGpu(Node^.DriverContext);
  if Gpu = nil then
    Exit;
  FullMemoryBarrier;
  if Gpu^.GtStartRunning then
    Exit(False);
  if Gpu^.Facts.IsGen9LowPower then
    UnregisterIntelGen9Backlight(Gpu);
  StopIntelDisplayAudio(Gpu);
  Gpu^.ShowFirmwarePlanes := True;
  if not UnplugGraphicsDevice(@Gpu^.Graphics, StopWaitMilliseconds) then
    Log('stop: calls through the device did not end in time; unplugged anyway');
  StopEngines(Gpu);
  StopThreads(Gpu);
  DisconnectIntelInterrupts(Gpu);
  { The console's framebuffer is on the screen again. }
  SetConsoleDisplayLost(False);
  Log('stopped: the pipes show the firmware''s framebuffer (the console) again');
end;

procedure FreeEngines(Gpu: PIntelGpu);
var
  Index: LongInt;
  Engine: PIntelEngine;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if Engine^.KernelContext <> nil then
      DereferenceHardwareContext(Gpu, Engine^.KernelContext);
    Engine^.KernelContext := nil;
    FreeGgttObject(Gpu, Engine^.StatusPage);
    FreeGgttObject(Gpu, Engine^.IndirectContextBatch);
    if Engine^.DefaultImage <> nil then
      FreeKernelMemory(Engine^.DefaultImage);
    Engine^.DefaultImage := nil;
  end;
end;

procedure RemoveIntelGpu(Node: PDeviceNode);
var
  Gpu: PIntelGpu;
begin
  Gpu := PIntelGpu(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Gpu = nil then
    Exit;
  FreeEngines(Gpu);
  { The firmware's framebuffer range keeps its entries (a plane shows
    it): only the processor's view of the GGTT goes. }
  if Gpu^.Ggtt.Entries <> nil then
    UnmapDeviceMemory(Gpu^.Ggtt.Entries, Gpu^.Stolen.GgttEntryBytes);
  Gpu^.Ggtt.Entries := nil;
  FreeDmaBuffer(Gpu^.Ggtt.Scratch);
  if Gpu^.Mmio.Registers <> nil then
    UnmapDeviceMemory(Gpu^.Mmio.Registers, Gpu^.Mmio.Size);
  Gpu^.Mmio.Registers := nil;
  if GraphicsDeviceIsIdle(@Gpu^.Graphics) then
    FreeKernelMemory(Gpu)
  else
  begin
    { drm_dev_put leaves the device to its last user. }
    SetKernelMemoryOwner(Gpu, LedgerOwnerKernel);
    Log('a shared buffer outlives the device: its record is kept as the kernel''s');
  end;
end;

end.
