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
  A graphics device whose driver stops (docs/architecture/stop-and-start.md):
  Linux's drm_dev_unplug followed by drm_atomic_helper_shutdown, called
  from the driver's StopDevice while the driver can still carry out a
  commit.

  - The nodes close (drm_dev_unplug's drm_dev_synchronize_unplug): no
    new call, and the calls inside are waited for.
  - Every open file is let go of as if closed - its framebuffers off the
    screen, its master given back, its handles, buffers and sync objects
    dropped - and stays a husk answering ErrorNoDevice until its program
    closes it (Linux keeps the drm_file of an unplugged device the same
    way).
  - The display emulation's outputs go (drm_client_dev_unregister); the
    display devices were held first (Drivers.DisplayHolds).
  - Everything is turned off in one commit (drm_atomic_helper_shutdown:
    every CRTC inactive, every plane and connector let go), so what the
    screen still showed is released.
  - Vblank timers and the commit thread end; the power handler goes.
  - What programs mapped of the device's own memory by address (its
    aperture) shows a stand-in page instead (unmap_mapping_range).

  What is left is the device record: the driver frees it in its removal
  once no buffer remains (GraphicsDeviceIsIdle); a buffer still held
  elsewhere (shared with another device) keeps it, as the kernel's.
  The minor and its nodes wait for the next driver of the same node
  (Graphics.Devices).
}
unit Graphics.DeviceUnplug;

{$mode objfpc}

interface

uses
  Graphics.Types;

{ Unplugs Device (see above); False if calls or the commit thread did
  not end within Milliseconds (what could be let go of was). Passive
  level, the device's Lock not held. }
function UnplugGraphicsDevice(Device: PGraphicsDevice; Milliseconds: QWord): Boolean;
{ No buffer of the unplugged Device is left: its record may be freed. }
function GraphicsDeviceIsIdle(Device: PGraphicsDevice): Boolean;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.PowerManagement,
  Processes.DeviceMappings,
  Debug.Output,
  Graphics.Devices,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.KmsProperties,
  Graphics.KmsAtomic,
  Graphics.DisplayEmulation;

var
  { What a husk's later buffer frees call: nothing of the driver's. }
  UnpluggedOperations: TGraphicsDriverOperations;
  { One page per minor, kept for good: what aperture mappings show. }
  StandInPages: array[0..MaximumGraphicsDevices - 1] of TPhysicalAddress;

procedure Say(Device: PGraphicsDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('graphics');
  DebugWrite(@Device^.Name[0]);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function SetRole(Device: PGraphicsDevice; Commit: PKmsCommit; Item: PKmsObject; Role: TKmsPropertyRole;
  Value: QWord): LongInt;
begin
  Result := SetPropertyValue(Device, nil, Commit^.State, Item, Device^.Kms.Properties[Role], Value);
end;

{ drm_atomic_helper_shutdown: every CRTC off, every plane and connector
  let go of. }
procedure ShutDownKms(Device: PGraphicsDevice);
var
  Commit: PKmsCommit;
  Index: LongInt;
begin
  if (Device^.Features and GraphicsFeatureModeset) = 0 then
    Exit;
  AcquireMutex(Device^.Lock);
  Commit := BeginKmsCommit(Device, nil);
  if Commit <> nil then
  begin
    for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
      SetRole(Device, Commit, @Device^.Kms.Connectors[Index].Header, KmsRoleConnectorCrtcId, 0);
    for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    begin
      SetRole(Device, Commit, @Device^.Kms.Planes[Index].Header, KmsRoleFbId, 0);
      SetRole(Device, Commit, @Device^.Kms.Planes[Index].Header, KmsRoleCrtcId, 0);
    end;
    for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
    begin
      SetRole(Device, Commit, @Device^.Kms.Crtcs[Index].Header, KmsRoleActive, 0);
      SetRole(Device, Commit, @Device^.Kms.Crtcs[Index].Header, KmsRoleModeId, 0);
    end;
    if CommitKms(Device, Commit, DrmModeAtomicAllowModeset, 0) <> ErrorNone then
      Say(Device, ': the shutdown commit failed (the driver no longer reaches the device)');
  end;
  ReleaseMutex(Device^.Lock);
end;

{ drm_crtc_vblank_off: nothing waits for vblanks now; the timers are
  stopped and an enabled interrupt turned off. }
function StopVblanks(Device: PGraphicsDevice; Milliseconds: QWord): Boolean;
var
  Index: LongInt;
  Vblank: ^TKmsVblank;
  GiveUpAt: QWord;
  PreviousLevel: TPriorityLevel;
begin
  Result := True;
  if (Device^.Features and GraphicsFeatureModeset) = 0 then
    Exit;
  GiveUpAt := UptimeMilliseconds + Milliseconds;
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
  begin
    Vblank := @Device^.Kms.Crtcs[Index].Vblank;
    { A commit still to show is let through by the timer's next tick. }
    while Vblank^.TimerRunning and (UptimeMilliseconds <= GiveUpAt) do
      SleepMilliseconds(1);
    PreviousLevel := AcquireSpinLock(Device^.VblankLock);
    if Vblank^.TimerRunning then
      Result := False;
    Vblank^.TimerRunning := False;
    if Vblank^.Enabled then
    begin
      Vblank^.Enabled := False;
      Device^.Operations^.DisableVblank(Device, Index);
    end;
    ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
    if Vblank^.UsesTimer then
    begin
      CancelTimer(Vblank^.Timer);
      CancelDeferredCall(Vblank^.TimerCall);
      CancelTimer(Vblank^.Timer);
    end;
  end;
end;

{ What FinishKmsSetup and the standard properties made: the blobs it
  published, the object ids, the properties. }
procedure DiscardKmsSetup(Device: PGraphicsDevice);
var
  Index: LongInt;
  Role: TKmsPropertyRole;
begin
  if (Device^.Features and GraphicsFeatureModeset) = 0 then
    Exit;
  AcquireMutex(Device^.Lock);
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if Device^.Kms.Planes[Index].FormatsBlob <> nil then
    begin
      DereferenceKmsBlob(Device, Device^.Kms.Planes[Index].FormatsBlob);
      Device^.Kms.Planes[Index].FormatsBlob := nil;
    end;
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    if Device^.Kms.Connectors[Index].EdidBlob <> nil then
    begin
      DereferenceKmsBlob(Device, Device^.Kms.Connectors[Index].EdidBlob);
      Device^.Kms.Connectors[Index].EdidBlob := nil;
    end;
  ReleaseMutex(Device^.Lock);
  { The ids go, then the properties (each its own record). }
  DiscardKmsObjects(Device);
  for Role := Low(TKmsPropertyRole) to High(TKmsPropertyRole) do
    if Device^.Kms.Properties[Role] <> nil then
    begin
      FreeKernelMemory(Device^.Kms.Properties[Role]);
      Device^.Kms.Properties[Role] := nil;
    end;
end;

procedure RedirectAperture(Device: PGraphicsDevice);
begin
  if (Device^.ApertureBytes = 0) or (Device^.Minor < 0) or (Device^.Minor >= MaximumGraphicsDevices) then
    Exit;
  if StandInPages[Device^.Minor] = 0 then
    StandInPages[Device^.Minor] := AllocateZeroedPhysicalPage(PageUsageGeneral);
  if StandInPages[Device^.Minor] <> 0 then
    RedirectDeviceMappings(Device^.ApertureBase, Device^.ApertureBytes, StandInPages[Device^.Minor]);
end;

function UnplugGraphicsDevice(Device: PGraphicsDevice; Milliseconds: QWord): Boolean;
begin
  Result := CloseGraphicsNodes(Device, Milliseconds);
  if not Result then
    Say(Device, ': calls were still inside after the deadline');
  { A mapping asked for before the doors closed is in place now (and is
    let go of, or pointed elsewhere, below). }
  WaitForDeviceMappings;
  HuskGraphicsFiles(Device);
  StopDisplayEmulation(Device);
  ShutDownKms(Device);
  Result := StopVblanks(Device, Milliseconds) and Result;
  if not StopKmsCommits(Device, Milliseconds) then
  begin
    Say(Device, ': its commit thread did not end');
    Result := False;
  end;
  UnregisterPowerHandlersWith(Device);
  RedirectAperture(Device);
  DiscardKmsSetup(Device);
  { From now on nothing calls the driver: a buffer freed later (one a
    program still shares) is the core's alone. }
  Device^.Operations := @UnpluggedOperations;
  Say(Device, ': unplugged; its files answer ErrorNoDevice until closed');
end;

function GraphicsDeviceIsIdle(Device: PGraphicsDevice): Boolean;
begin
  Result := Device^.BufferCount = 0;
end;

end.
