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
  The AMD driver's stop and removal (docs/architecture/stop-and-start.md),
  after Linux's amdgpu_pci_remove as far as this driver goes:

    amdgpu_pci_remove                 here
    -----------------                 ----
    drm_dev_unplug                    StopAmdKms: the backlight withdrawn,
      (backlight unregistered with      the display audio's provider, then
      the connectors, audio fini)       Graphics.DeviceUnplug
    amdgpu_device_fini_hw:
      irq disable                     no interrupt yet (stage 3 is not
                                        written)
      drm_atomic_helper_shutdown      the unplug's commit: every pipe
                                        shows the GOP's framebuffer again
      ip_fini_early: psp_hw_fini      StopAmdPsp: the ring destroyed
      (DM: dm_dmub_hw_fini)           DMCUB is the firmware's: its ring's
                                        mapping only is let go of
    amdgpu_device_fini_sw             RemoveAmdGpu: the KMS record, the
                                        PSP's state, the VRAM window and
                                        the registers' mappings, the video
                                        BIOS's copy, IP discovery, the
                                        record
    pci_disable_device                the stop path's own (bus mastering
                                        off, Io.DeviceStopping)

  The bring-up is a thread of its own, which waits for the boot log
  file and for firmware files (30 s each): while it runs the driver
  refuses to stop (RefuseAmdGpuStop) rather than miss the stop's
  deadline. The card is left as the firmware and the PSP have it (the
  secure OS keeps running, as Linux leaves it for the next probe).
}
unit AmdGpu.Removal;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

function RefuseAmdGpuStop(Node: PDeviceNode): PChar;
function StopAmdGpu(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
procedure RemoveAmdGpu(Node: PDeviceNode);

implementation

uses
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  AmdGpu.Device,
  AmdGpu.Log,
  AmdGpu.Backlight,
  AmdGpu.Dmcub,
  AmdGpu.Psp,
  AmdGpu.Kms;

function RefuseAmdGpuStop(Node: PDeviceNode): PChar;
var
  Gpu: PAmdGpu;
begin
  Result := nil;
  Gpu := PAmdGpu(Node^.DriverContext);
  FullMemoryBarrier;
  if (Gpu <> nil) and Gpu^.BringUpRunning then
    Result := 'its bring-up is still running (it waits for the boot log and firmware files); try again when it is done';
end;

function StopAmdGpu(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Gpu: PAmdGpu;
begin
  Result := True;
  Gpu := PAmdGpu(Node^.DriverContext);
  if Gpu = nil then
    Exit;
  FullMemoryBarrier;
  if Gpu^.BringUpRunning then
    Exit(False);
  { drm_dev_unplug: the connectors' backlight first, then the device. }
  UnregisterAmdBacklight(Gpu);
  StopAmdKms(Gpu);
  StopAmdPsp(Gpu);
  AmdLog(Gpu, 'stopped: the pipes show the firmware''s framebuffer, the PSP''s ring is destroyed');
end;

procedure RemoveAmdGpu(Node: PDeviceNode);
var
  Gpu: PAmdGpu;
begin
  Gpu := PAmdGpu(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Gpu = nil then
    Exit;
  RemoveAmdKms(Gpu);
  CloseAmdDmcub(Gpu);
  FreeAmdPsp(Gpu);
  if Gpu^.VramWindow <> nil then
    UnmapDeviceMemory(Gpu^.VramWindow, Gpu^.VramWindowBytes);
  if Gpu^.Registers <> nil then
    UnmapDeviceMemory(Gpu^.Registers, Gpu^.RegistersBytes);
  if Gpu^.Bios <> nil then
    FreeKernelMemory(Gpu^.Bios);
  if Gpu^.Discovery <> nil then
    FreeKernelMemory(Gpu^.Discovery);
  if Gpu^.DiscoveryRaw <> nil then
    FreeKernelMemory(Gpu^.DiscoveryRaw);
  FreeKernelMemory(Gpu);
end;

end.
