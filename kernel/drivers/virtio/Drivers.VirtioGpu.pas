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
  The virtio GPU (virtio 1.x on PCI, 1AF4:1050), a driver of the
  graphics framework (docs/Graphics.md, "virtio-gpu, the first driver"):
  a device /dev/dri/cardN with KMS - each scanout a CRTC with a primary
  and a cursor plane, a virtual encoder and a Virtual-N connector whose
  modes come from the display information and the EDID - and dumb
  buffers, PRIME and sync objects; Linux's driver name (virtio_gpu), so
  libdrm and Mesa know it. Rendering (virgl) is the next step: the
  device has no render node yet.

  Each output is also a display device (/dev/display1...), through the
  framework's display emulation, as the text console and Sys.Display
  programs use it; the display server drives it through KMS instead.

  A device whose memory holds the firmware's framebuffer (virtio-vga
  used through its VGA side) is left alone: the firmware's framebuffer is
  the console's display, as before.

  Suspend to RAM: waking resets the device, so the queues are given
  again and every resource made again on the pages it had; the framework
  then commits the whole state again, which shows everything anew.

  Stopping is virtio_gpu_remove: the queues released (commands dropped
  from then on), the graphics device unplugged and everything turned
  off (drm_dev_unplug, drm_atomic_helper_shutdown; its displays were
  held first by the display layer), then virtio_gpu_deinit: the cursor
  timers cancelled, the device reset and its interrupt disconnected.
  The removal frees the host resources' records and device addresses,
  the queues, the register mappings and the record (kept, as the
  kernel's, while a buffer a program shares outlives it). Started again
  on the same node, its card and displays are the ones it had.
}
unit Drivers.VirtioGpu;

{$mode objfpc}

interface

{ The driver of virtio GPUs (1af4:1050): each but one holding the
  firmware's framebuffer (virtio-vga's, which stays the firmware's
  display) becomes a graphics device with its outputs as display
  devices. }
procedure RegisterVirtioGpuDriver;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Mutex,
  Io.Pci,
  Io.PowerManagement,
  Debug.Output,
  Drivers.Edid,
  Drivers.DisplayModes,
  Drivers.VirtioPci,
  Drivers.VirtioGpuProtocol,
  Drivers.VirtioGpuQueues,
  Drivers.VirtioGpuState,
  Drivers.VirtioGpuResources,
  Drivers.VirtioGpuCursor,
  Drivers.GraphicsOptions,
  Drivers.VirtioGpuKms,
  Graphics.Types,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.Devices,
  Graphics.DeviceUnplug,
  Graphics.DisplayEmulation,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.LedgerOwners,
  Io.Dma,
  Boot.Information,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Drivers.FirmwareConsole;

const
  VgaFramebufferBar = 0;
  FallbackWidth = 1024;
  FallbackHeight = 768;
  ModeLimitWidth = 2560;
  ModeLimitHeight = 1600;
  { Where a PCI function's subsystem ids are in its configuration space. }
  PciSubsystemVendorOffset = $2C;
  PciSubsystemOffset = $2E;

  Formats: array[0..3] of LongWord = (DrmFormatXrgb8888, DrmFormatArgb8888, DrmFormatXbgr8888, DrmFormatAbgr8888);
  CursorFormats: array[0..0] of LongWord = (DrmFormatArgb8888);

var
  Operations: TGraphicsDriverOperations;

{ --- Finding the scanouts ---------------------------------------------------- }

{ virtio-vga keeps its VGA framebuffer in BAR 0. }
function HoldsFramebuffer(Pci: PPciDevice; Physical: QWord): Boolean;
var
  Bar: TPciBar;
begin
  Result := (Physical <> 0) and PciReadBar(Pci, VgaFramebufferBar, Bar) and not Bar.IsIoPort and
    (Bar.PhysicalAddress <> 0) and (Bar.SizeInBytes > 0) and (Physical >= Bar.PhysicalAddress) and
    (Physical < Bar.PhysicalAddress + Bar.SizeInBytes);
end;

function ReadDisplayInfo(Device: PGpuDevice; out Info: TGpuDisplayInfo): Boolean;
begin
  ZeroMemory(@Info, SizeOf(Info));
  Result := (BeginGpuCommand(Device, GpuCommandGetDisplayInfo, SizeOf(TGpuHeader)) <> nil) and
    RunGpuCommands(Device);
  if Result then
    Info := PGpuDisplayInfo(GpuAnswer(Device, 0))^;
end;

{ The scanout's EDID base block; False if the device has none. }
function ReadEdid(Device: PGpuDevice; Scanout: LongWord; Edid: PByte): Boolean;
var
  Command: ^TGpuGetEdid;
  Answer: PGpuEdid;
begin
  Result := False;
  if not Device^.HasEdid then
    Exit;
  Command := BeginGpuCommand(Device, GpuCommandGetEdid, SizeOf(TGpuGetEdid));
  if Command = nil then
    Exit;
  Command^.Scanout := Scanout;
  if not RunGpuCommands(Device) then
    Exit;
  Answer := PGpuEdid(GpuAnswer(Device, 0));
  if Answer^.Size < EdidBlockSize then
    Exit;
  CopyMemory(Edid, @Answer^.Edid[0], EdidBlockSize);
  Result := True;
end;

procedure LogFailure(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('virtio-gpu');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure LogScanout(Gpu: PVirtioGpu; Index: LongWord; Width, Height: LongWord; HasEdid: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('virtio-gpu');
  DebugWrite('scanout ');
  DebugWriteDecimal(Index);
  DebugWrite(': ');
  DebugWriteDecimal(Width);
  DebugWrite('x');
  DebugWriteDecimal(Height);
  DebugWrite(', up to ');
  DebugWriteDecimal(ModeLimitWidth);
  DebugWrite('x');
  DebugWriteDecimal(ModeLimitHeight);
  if HasEdid then
    DebugWrite(', EDID');
  DebugWrite(', hardware cursor');
  if Gpu^.Gpu.Virtio.UsesInterrupts then
    DebugWriteLine(', interrupts by MSI-X')
  else
    DebugWriteLine(', polled');
  DebugEndMessage;
end;

{ The connector's modes: the preferred one first (the display
  information's, else the EDID's), then the EDID's and the common
  sizes. }
procedure GiveConnectorModes(Gpu: PVirtioGpu; Connector: LongInt; Width, Height: LongWord; HasEdid: Boolean;
  Edid: PByte);
var
  List: TDisplayModeList;
  Limits: TDisplayModeLimits;
  Modes: array[0..MaximumConnectorModes - 1] of TDrmModeModeinfo;
  Count: LongInt;
  Index: LongInt;
  Size: TEdidSize;
  WidthMillimetres: LongWord;
  HeightMillimetres: LongWord;
begin
  Limits.MaximumWidth := ModeLimitWidth;
  Limits.MaximumHeight := ModeLimitHeight;
  Limits.FramebufferBytes := QWord(ModeLimitWidth) * ModeLimitHeight * 4;
  BeginModeList(List, Limits);
  if HasEdid then
    AddEdidModes(Edid, List);
  AddCommonDisplayModes(List);
  SortDisplayModes(List);
  Count := 0;
  Modes[Count] := MakeKmsMode(Width, Height, 60, True);
  Inc(Count);
  for Index := List.Count - 1 downto 0 do
  begin
    if Count = MaximumConnectorModes then
      Break;
    if (List.Modes[Index].Width = Width) and (List.Modes[Index].Height = Height) then
      Continue;
    Modes[Count] := MakeKmsMode(List.Modes[Index].Width, List.Modes[Index].Height, 60, False);
    Inc(Count);
  end;
  WidthMillimetres := 0;
  HeightMillimetres := 0;
  if HasEdid and ParseEdid(Edid, Size) then
  begin
    WidthMillimetres := Size.WidthMillimetres;
    HeightMillimetres := Size.HeightMillimetres;
  end;
  if HasEdid then
    SetKmsConnectorModes(@Gpu^.Graphics, Connector, DrmConnectionConnected, Modes[0..Count - 1], WidthMillimetres,
      HeightMillimetres, Edid, EdidBlockSize)
  else
    SetKmsConnectorModes(@Gpu^.Graphics, Connector, DrmConnectionConnected, Modes[0..Count - 1], 0, 0, nil, 0);
end;

{ Adds a scanout's CRTC, planes, encoder and connector. }
procedure AddScanout(Gpu: PVirtioGpu; Index: LongWord; const Mode: TGpuDisplayMode);
var
  Scanout: PGpuScanoutState;
  Graphics: PGraphicsDevice;
  Edid: array[0..EdidBlockSize - 1] of Byte;
  HasEdid: Boolean;
  Size: TEdidSize;
  Width: LongWord;
  Height: LongWord;
  Crtc: LongInt;
  Encoder: LongInt;
  Connector: LongInt;
begin
  if Gpu^.ScanoutCount = MaximumGpuScanouts then
    Exit;
  Graphics := @Gpu^.Graphics;
  Crtc := AddKmsCrtc(Graphics);
  if Crtc < 0 then
    Exit;
  Scanout := @Gpu^.Scanouts[Gpu^.ScanoutCount];
  Scanout^.Index := Index;
  Scanout^.Crtc := Crtc;
  Scanout^.PrimaryPlane := AddKmsPlane(Graphics, KmsPlanePrimary, LongWord(1) shl Crtc, Formats, False);
  Scanout^.CursorPlane := AddKmsPlane(Graphics, KmsPlaneCursor, LongWord(1) shl Crtc, CursorFormats, False);
  Encoder := AddKmsEncoder(Graphics, DrmModeEncoderVirtual, LongWord(1) shl Crtc);
  Connector := AddKmsConnector(Graphics, DrmModeConnectorVirtual, Encoder);
  InitializeGpuCursor(Scanout);
  HasEdid := ReadEdid(@Gpu^.Gpu, Index, @Edid[0]);
  Width := Mode.Rectangle.Width;
  Height := Mode.Rectangle.Height;
  if ((Width = 0) or (Height = 0)) and HasEdid and ParseEdid(@Edid[0], Size) then
  begin
    Width := Size.PreferredWidth;
    Height := Size.PreferredHeight;
  end;
  if (Width = 0) or (Height = 0) then
  begin
    Width := FallbackWidth;
    Height := FallbackHeight;
  end;
  GiveConnectorModes(Gpu, Connector, Width, Height, HasEdid, @Edid[0]);
  Inc(Gpu^.ScanoutCount);
  LogScanout(Gpu, Index, Width, Height, HasEdid);
end;

{ --- Suspend to RAM ------------------------------------------------------------ }

procedure SuspendGpu(Context: Pointer);
begin
  { Nothing in flight: every command is waited for under the lock. }
end;

procedure ResumeGpu(Context: Pointer);
var
  Gpu: PVirtioGpu;
  Index: LongInt;
begin
  Gpu := PVirtioGpu(Context);
  AcquireMutex(Gpu^.Gpu.Lock);
  Gpu^.Gpu.PollOnly := True;
  if RestartGpuQueues(@Gpu^.Gpu) then
    RecreateGpuResources(Gpu);
  Gpu^.Gpu.PollOnly := False;
  { The host shows nothing now: the framework's commit after waking
    (Graphics.Devices) shows everything again. }
  for Index := 0 to Gpu^.ScanoutCount - 1 do
  begin
    Gpu^.Scanouts[Index].ShownResource := 0;
    Gpu^.Scanouts[Index].CursorShown := False;
    Gpu^.Scanouts[Index].CursorFramebuffer := nil;
  end;
  ReleaseMutex(Gpu^.Gpu.Lock);
end;

{ --- The device ----------------------------------------------------------------- }

procedure DescribeDevice(Gpu: PVirtioGpu; Pci: PPciDevice);
var
  Graphics: PGraphicsDevice;
begin
  Graphics := @Gpu^.Graphics;
  CopyText(@Graphics^.Name[0], 'virtio_gpu', GraphicsNameLength);
  Graphics^.DriverOptionName := GraphicsDriverVirtioGpu;
  CopyText(@Graphics^.Date[0], '0', GraphicsNameLength);
  CopyText(@Graphics^.Description[0], 'virtio GPU', GraphicsDescriptionLength);
  Graphics^.VersionMajor := 0;
  Graphics^.VersionMinor := 1;
  Graphics^.VersionPatchlevel := 0;
  Graphics^.Features := GraphicsFeatureModeset or GraphicsFeaturePrime or GraphicsFeatureSyncObjects or
    GraphicsFeatureTimelineSyncObjects or GraphicsFeatureAtomic;
  Graphics^.BusIdentity.Bus := DrmNodeBusPci;
  Graphics^.BusIdentity.PciDomain := Pci^.Segment;
  Graphics^.BusIdentity.PciBus := Pci^.Bus;
  Graphics^.BusIdentity.PciDevice := Pci^.Device;
  Graphics^.BusIdentity.PciFunction := Pci^.FunctionNumber;
  Graphics^.BusIdentity.PciRevision := Pci^.Revision;
  Graphics^.BusIdentity.VendorId := Pci^.VendorId;
  Graphics^.BusIdentity.DeviceId := Pci^.DeviceId;
  Graphics^.BusIdentity.SubvendorId := PciRead16(Pci, PciSubsystemVendorOffset);
  Graphics^.BusIdentity.SubdeviceId := PciRead16(Pci, PciSubsystemOffset);
  Graphics^.Dma := Gpu^.Gpu.Virtio.Dma;
  Graphics^.Operations := @Operations;
  Graphics^.Context := Gpu;
end;

function StartDevice(Node: PDeviceNode; Pci: PPciDevice): LongInt;
var
  Gpu: PVirtioGpu;
  Accepted: QWord;
  Info: TGpuDisplayInfo;
  Index: LongWord;
  ScanoutsOffered: LongWord;
begin
  Result := 0;
  Gpu := AllocateZeroedKernelMemory(SizeOf(TVirtioGpu));
  if Gpu = nil then
    Exit;
  if not OpenVirtioDevice(Pci, Gpu^.Gpu.Virtio) then
  begin
    LogFailure('not a virtio 1.x device');
    Exit;
  end;
  if not NegotiateVirtioFeatures(Gpu^.Gpu.Virtio, QWord(1) shl GpuFeatureEdid, Accepted) or
     not SetUpGpuQueues(@Gpu^.Gpu) then
  begin
    LogFailure('the features or the queues were refused');
    FailVirtioDevice(Gpu^.Gpu.Virtio);
    Exit;
  end;
  Gpu^.Gpu.HasEdid := (Accepted and (QWord(1) shl GpuFeatureEdid)) <> 0;
  if not ReadDisplayInfo(@Gpu^.Gpu, Info) then
  begin
    LogFailure('no answer to the display information');
    FailVirtioDevice(Gpu^.Gpu.Virtio);
    Exit;
  end;
  DescribeDevice(Gpu, Pci);
  PrepareGraphicsDevice(@Gpu^.Graphics);
  Gpu^.Graphics.Kms.MaximumWidth := ModeLimitWidth * 2;
  Gpu^.Graphics.Kms.MaximumHeight := ModeLimitHeight * 2;
  { The host copies lines of the resource's width. }
  Gpu^.Graphics.Kms.DumbPitchAlignment := 4;
  ScanoutsOffered := PLongWord(Gpu^.Gpu.Virtio.DeviceConfiguration + GpuConfigurationScanoutCount)^;
  if ScanoutsOffered > GpuMaximumScanouts then
    ScanoutsOffered := GpuMaximumScanouts;
  for Index := 0 to GpuMaximumScanouts - 1 do
    if (Index < ScanoutsOffered) and (Info.Modes[Index].Enabled <> 0) then
      AddScanout(Gpu, Index, Info.Modes[Index]);
  { None enabled (no monitor said so): the first anyway. }
  if (Gpu^.ScanoutCount = 0) and (ScanoutsOffered > 0) then
    AddScanout(Gpu, 0, Info.Modes[0]);
  if Gpu^.ScanoutCount = 0 then
    Exit;
  if RegisterGraphicsDevice(@Gpu^.Graphics) <> ErrorNone then
  begin
    LogFailure('the graphics device could not be registered');
    Exit;
  end;
  RegisterPowerHandler('virtio GPU', PowerStageDevices, @SuspendGpu, @ResumeGpu, Gpu);
  Node^.DriverContext := Gpu;
  Result := StartDisplayEmulation(@Gpu^.Graphics);
end;

procedure SetOperations;
begin
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.DestroyBuffer := @GpuDestroyBuffer;
  Operations.AtomicCheck := @GpuAtomicCheck;
  Operations.AtomicCommit := @GpuAtomicCommit;
  Operations.DirtyFramebuffer := @GpuDirtyFramebuffer;
end;

var
  VirtioGpuMatches: array[0..1] of TDeviceMatch;
  VirtioGpuDescription: TDriverDescription;

function StartVirtioGpu(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if HoldsFramebuffer(Pci, FirmwareFramebuffer.PhysicalBase) then
  begin
    SetNodeReason(Node, 'holds the firmware''s framebuffer, which stays the firmware''s display');
    Exit(DeviceStartDeclined);
  end;
  if not GraphicsDriverMayStart(GraphicsDriverVirtioGpu, Pci) then
  begin
    SetNodeReason(Node, 'left alone by the graphics options');
    Exit(DeviceStartDeclined);
  end;
  if StartDevice(Node, Pci) > 0 then
    Exit(DeviceStartOk);
  SetNodeReason(Node, 'not set up, or no output');
  Result := DeviceStartFailed;
end;

const
  UnplugMilliseconds = 5000;

function StopVirtioGpu(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Gpu: PVirtioGpu;
  Index: LongInt;
begin
  Result := True;
  Gpu := PVirtioGpu(Node^.DriverContext);
  if Gpu = nil then
    Exit;
  ReleaseGpuQueues(@Gpu^.Gpu);
  Result := UnplugGraphicsDevice(@Gpu^.Graphics, UnplugMilliseconds);
  { virtio_gpu_deinit. }
  UnregisterPowerHandlersWith(Gpu);
  for Index := 0 to Gpu^.ScanoutCount - 1 do
  begin
    CancelTimer(Gpu^.Scanouts[Index].RestTimer);
    CancelDeferredCall(Gpu^.Scanouts[Index].RestCall);
    CancelTimer(Gpu^.Scanouts[Index].RestTimer);
  end;
  StopGpuQueues(@Gpu^.Gpu);
end;

procedure RemoveVirtioGpu(Node: PDeviceNode);
var
  Gpu: PVirtioGpu;
  Resource: PGpuResource;
begin
  Gpu := PVirtioGpu(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Gpu = nil then
    Exit;
  { The host forgot its resources with the reset: what is left of them
    here goes (a buffer still shared keeps no driver data). }
  while Gpu^.Resources <> nil do
  begin
    Resource := Gpu^.Resources;
    Gpu^.Resources := Resource^.Next;
    if Resource^.Buffer <> nil then
      Resource^.Buffer^.DriverData := nil;
    if Resource^.MappedBytes <> 0 then
      UnmapDmaPhysical(Gpu^.Gpu.Virtio.Dma, Resource^.MappedAddress, Resource^.MappedBytes);
    FreeKernelMemory(Resource);
  end;
  FreeGpuQueues(@Gpu^.Gpu);
  CloseVirtioDevice(Gpu^.Gpu.Virtio);
  if GraphicsDeviceIsIdle(@Gpu^.Graphics) then
    FreeKernelMemory(Gpu)
  else
  begin
    { drm_dev_put leaves the device to its last user: a buffer a program
      shares still names it. }
    SetKernelMemoryOwner(Gpu, LedgerOwnerKernel);
    DebugBeginMessage;
    DebugWriteTag('virtio-gpu');
    DebugWriteLine('a shared buffer outlives the device: its record is kept as the kernel''s');
    DebugEndMessage;
  end;
end;

procedure RegisterVirtioGpuDriver;
begin
  SetOperations;
  VirtioGpuMatches[0] := PciDeviceMatch(VirtioVendorId, VirtioModernDeviceIdBase + VirtioDeviceTypeGpu, nil);
  VirtioGpuMatches[1] := EndOfMatches;
  RegisterPciDriver(VirtioGpuDescription, 'virtio-gpu', @VirtioGpuMatches[0], DeviceServiceDisplays, @StartVirtioGpu);
  VirtioGpuDescription.StopDevice := @StopVirtioGpu;
  VirtioGpuDescription.RemoveDevice := @RemoveVirtioGpu;
end;

end.
