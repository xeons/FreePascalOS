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
  The Intel GPU driver (docs/architecture/intel-graphics.md, "The Intel driver"): the Iris Xe
  of Alder Lake-P and its relatives, and Tiger Lake. Linux's driver name,
  i915, so libdrm and Mesa know the device.

  Its start (StartIntelGpu, in the console step) brings the GPU up in the order the design
  gives - probe, identity, stolen memory and GGTT, the VBT, the power
  wells, the interrupt, the firmware's display read back - and takes the
  firmware's pipes over: the graphics device /dev/dri/card0 with a CRTC,
  planes and a connector for each, and the display emulation's
  framebuffer moved onto the console's pipe. It returns False, leaving
  the hardware as the firmware left it, whenever anything is not as
  expected before that moment; Drivers.Displays then registers the
  firmware's framebuffer as before.

  The kernel options (besides gpu.disable=intel, gpu.only, gpu=safe):

    intel.display=off   the driver leaves the GPU alone
    intel.cursor=off    no cursor plane (the display server draws the
                        pointer itself)
    intel.dump=on       the display registers in the log, before and
                        after the takeover
    intel.gt=off        no GT: no render node
    intel.engines=off   the GT identified, its engines not started
    intel.selftest=off  no blit and render batch self tests at boot (the
                        store-dword test still gates each engine)
    intel.execlists=single  one context on an engine at a time (no
                        second port, no preemption: the first version's
                        submission)
    intel.preempt=off   no preemption (and so no timeslices): a running
                        context keeps its engine until it is done
    intel.timeslice=off no timeslices between contexts of one priority
    intel.defaultimage=off  no recorded default context image: new
                        contexts start with restore inhibited and carry
                        the context workarounds
    intel.video=off     the video engines (vcs0, vcs1, vecs0) not started
    intel.rc6=off       no render standby (RC6)
    intel.rps=off       no frequency management: the GT stays at the
                        firmware's frequency
    intel.forcewake=hold  every forcewake domain held for good: the GT
                        never parks (the first version's behaviour)
    intel.dmc=on        the display microcontroller's main program
                        loaded (off by default: only the display C
                        states, still off, need it)
}
unit Drivers.IntelGpu;

{$mode objfpc}

interface

{ The driver of Intel GPUs (display class, a platform it knows): it only
  takes over the firmware's display, in Drivers.Displays's console step
  (then the firmware framebuffer is not registered) or, loaded as a
  module after it, from the firmware's display registered then
  (Drivers.DisplayHolds.RemoveConflictingFirmwareDisplay); otherwise it
  declines. }
procedure RegisterIntelGpuDriver;

implementation

uses
  Drivers.IntelTypecDisplay,
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Mutex,
  Kernel.Options,
  Io.Pci,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.GraphicsOpRegion,
  Io.BootLogFile,
  Debug.Output,
  Drivers.GraphicsOptions,
  Graphics.Types,
  Graphics.Devices,
  Drivers.IntelAudioPorts,
  Graphics.DisplayEmulation,
  Drivers.IntelPlatforms,
  Drivers.IntelRegisters,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelMmio,
  Drivers.IntelStolen,
  Drivers.IntelGgtt,
  Drivers.IntelGpuState,
  Drivers.IntelPch,
  Drivers.IntelVbt,
  Drivers.IntelPowerWells,
  Drivers.IntelInterrupts,
  Drivers.IntelDisplayReadout,
  Drivers.IntelKms,
  Drivers.IntelBuffers,
  Drivers.IntelGemDomains,
  Drivers.IntelCacheRules,
  Drivers.IntelTypecPortSetup,
  Drivers.IntelDiagnostics,
  Drivers.IntelForcewake,
  Drivers.IntelGtIdentity,
  Drivers.IntelIoctls,
  Drivers.IntelContextIoctls,
  Drivers.IntelEngines,
  Drivers.IntelExeclists,
  Drivers.IntelGtStart,
  Drivers.IntelVmBindings,
  Drivers.IntelModeset,
  Drivers.IntelSuspend,
  Drivers.IntelDmc,
  Drivers.IntelPipeUnscale,
  Drivers.IntelGen8Interrupts,
  Drivers.IntelBroxtonPhy,
  Drivers.IntelPanelPower,
  Drivers.IntelGen9Backlight,
  Drivers.IntelGen9Modeset,
  Drivers.IntelGen9Outputs,
  Drivers.IntelGen9Hotplug,
  Drivers.IntelGen9Power,
  Boot.Information,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Drivers.DisplayDevice,
  Drivers.DisplayHolds,
  Drivers.IntelGpuStop,
  Drivers.FirmwareConsole;

var
  { The last take over found intel.display=off. }
  DisplayLeftAlone: Boolean;

const
  IntelVendorId = $8086;
  PciClassDisplay = $03;
  PciSubsystemVendorOffset = $2C;
  PciSubsystemOffset = $2E;
  { The largest framebuffer the planes take (Linux's limits for display
    12 and 13). }
  MaximumFramebufferWidth = 5120;
  MaximumFramebufferHeight = 4096;
  LinearPitchAlignment = 64;
  BootLogFlushMilliseconds = 3000;
  OptionValueCapacity = 16;

var
  Operations: TGraphicsDriverOperations;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ Whether kernel option Name is "off" (Default when it is not given). }
function OptionIsOn(Name: PChar; Default: Boolean): Boolean;
var
  Value: array[0..OptionValueCapacity - 1] of Char;
begin
  Result := Default;
  if not GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) then
    Exit;
  if TextIsEqual(@Value[0], 'off') or TextIsEqual(@Value[0], '0') or TextIsEqual(@Value[0], 'no') then
    Result := False
  else if TextIsEqual(@Value[0], 'on') or TextIsEqual(@Value[0], '1') or TextIsEqual(@Value[0], 'yes') then
    Result := True;
end;

{ Whether kernel option Name is given as Value. }
function OptionIs(Name, Value: PChar): Boolean;
var
  Given: array[0..OptionValueCapacity - 1] of Char;
begin
  Result := GetKernelOptionValue(Name, @Given[0], SizeOf(Given)) and TextIsEqual(@Given[0], Value);
end;

procedure ReadOptions(Gpu: PIntelGpu);
begin
  Gpu^.DisplayAllowed := OptionIsOn('intel.display', True);
  Gpu^.CursorAllowed := OptionIsOn('intel.cursor', True);
  Gpu^.ModesetAllowed := OptionIsOn('intel.modeset', False);
  Gpu^.DmcAllowed := OptionIsOn('intel.dmc', False);
  Gpu^.GtAllowed := OptionIsOn('intel.gt', True);
  Gpu^.EnginesAllowed := OptionIsOn('intel.engines', True);
  Gpu^.SelfTestsAllowed := OptionIsOn('intel.selftest', True);
  Gpu^.ExeclistPairsAllowed := not OptionIs('intel.execlists', 'single');
  Gpu^.PreemptionAllowed := OptionIsOn('intel.preempt', True);
  Gpu^.TimeslicingAllowed := OptionIsOn('intel.timeslice', True);
  Gpu^.DefaultImageAllowed := OptionIsOn('intel.defaultimage', True);
  Gpu^.VideoEnginesAllowed := OptionIsOn('intel.video', True);
  Gpu^.Rc6Allowed := OptionIsOn('intel.rc6', True);
  Gpu^.RpsAllowed := OptionIsOn('intel.rps', True);
  Gpu^.ForcewakeHeldForGood := OptionIs('intel.forcewake', 'hold');
  Gpu^.DumpRegisters := OptionIsOn('intel.dump', False);
  Gpu^.BacklightAllowed := OptionIsOn('intel.backlight', True);
  { intel.modeset=on: display 12/13's mode changes are
    Drivers.IntelModeset's, Gen9 LP's (DPIO PHYs, port PLLs, any pipe)
    Drivers.IntelGen9Modeset's (docs/architecture/intel-graphics-gen9.md).
    intel.modeset=off (the default) keeps the firmware's modes;
    intel.display=off leaves the display to the firmware altogether. }
end;

{ The Intel display controller the driver knows, and its index. }
function MapRegisters(Gpu: PIntelGpu; out GgttPhysical: QWord): Boolean;
var
  Bar: TPciBar;
begin
  Result := False;
  GgttPhysical := 0;
  if not PciReadBar(Gpu^.Pci, IntelRegistersBar, Bar) or Bar.IsIoPort or (Bar.PhysicalAddress = 0) or
     (Bar.SizeInBytes < IntelGgttOffsetInBar + Gpu^.Stolen.GgttEntryBytes) then
  begin
    Log('BAR 0 is missing or too small');
    Exit;
  end;
  Gpu^.Mmio.Size := IntelRegistersSize;
  Gpu^.Mmio.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, IntelRegistersSize));
  if Gpu^.Mmio.Registers = nil then
  begin
    Log('the registers could not be mapped');
    Exit;
  end;
  GgttPhysical := Bar.PhysicalAddress + IntelGgttOffsetInBar;
  if PciReadBar(Gpu^.Pci, IntelApertureBar, Bar) and not Bar.IsIoPort then
    Gpu^.ApertureBase := Bar.PhysicalAddress;
  Result := True;
end;

procedure ReadStolenMemory(Gpu: PIntelGpu);
begin
  if Gpu^.Facts.GraphicsVersion < 11 then
    DecodeIntelStolenMemory(PciRead16(Gpu^.Pci, IntelConfigGraphicsControl),
      PciRead32(Gpu^.Pci, IntelConfigGen9StolenBase), 0, Gpu^.Stolen)
  else
    DecodeIntelStolenMemory(PciRead16(Gpu^.Pci, IntelConfigGraphicsControl),
      PciRead32(Gpu^.Pci, IntelConfigStolenBaseLow), PciRead32(Gpu^.Pci, IntelConfigStolenBaseHigh), Gpu^.Stolen);
end;

procedure ReadVbt(Gpu: PIntelGpu);
var
  Total: Int64;
  Copied: QWord;
  Data: PByte;
  Start: LongInt;
begin
  Total := ReadGraphicsOpRegion(Gpu^.PciIndex, 0, nil, 0, Copied);
  if Total <= 0 then
  begin
    Log('no OpRegion (ASLS) for the VBT');
    Exit;
  end;
  Data := AllocateKernelMemory(Total);
  if Data = nil then
    Exit;
  ReadGraphicsOpRegion(Gpu^.PciIndex, 0, Data, Total, Copied);
  Start := FindVbtInOpRegion(Data, Copied);
  if Start >= 0 then
    ParseIntelVbt(Data + Start, Copied - LongWord(Start), Gpu^.Facts.DisplayVersion, Gpu^.Vbt);
  FreeKernelMemory(Data);
end;

{ Keeps the GGTT range the console's plane scans out of the allocator. }
procedure KeepFirmwareFramebuffer(Gpu: PIntelGpu);
var
  Pipe: LongInt;
  Readout: ^TIntelPipeReadout;
  Size: QWord;
begin
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    Readout := @Gpu^.Pipes[Pipe].Readout;
    if not Readout^.Lit or ((Readout^.PlaneControl and PlaneEnable) = 0) then
      Continue;
    Size := (QWord(Readout^.PlaneStrideBytes) * Readout^.PlaneHeight + 4095) and not QWord(4095);
    if not KeepFirmwareGgttRange(Gpu, Readout^.PlaneSurface, Size) then
      Log('the firmware''s framebuffer range in the GGTT overlaps another; it is not kept');
  end;
end;

procedure DescribeDevice(Gpu: PIntelGpu);
var
  Graphics: PGraphicsDevice;
begin
  Graphics := @Gpu^.Graphics;
  CopyText(@Graphics^.Name[0], 'i915', GraphicsNameLength);
  Graphics^.DriverOptionName := GraphicsDriverIntel;
  CopyText(@Graphics^.Date[0], '20230929', GraphicsNameLength);
  CopyText(@Graphics^.Description[0], 'Intel Graphics', GraphicsDescriptionLength);
  Graphics^.VersionMajor := 1;
  Graphics^.VersionMinor := 6;
  Graphics^.VersionPatchlevel := 0;
  Graphics^.Features := GraphicsFeatureModeset or GraphicsFeaturePrime or GraphicsFeatureSyncObjects or
    GraphicsFeatureTimelineSyncObjects or GraphicsFeatureAtomic;
  { The render node once the GT is known (its engines come later). }
  if Gpu^.GtIdentified then
    Graphics^.Features := Graphics^.Features or GraphicsFeatureRender;
  Graphics^.BusIdentity.Bus := DrmNodeBusPci;
  Graphics^.BusIdentity.PciDomain := Gpu^.Pci^.Segment;
  Graphics^.BusIdentity.PciBus := Gpu^.Pci^.Bus;
  Graphics^.BusIdentity.PciDevice := Gpu^.Pci^.Device;
  Graphics^.BusIdentity.PciFunction := Gpu^.Pci^.FunctionNumber;
  Graphics^.BusIdentity.PciRevision := Gpu^.Pci^.Revision;
  Graphics^.BusIdentity.VendorId := Gpu^.Pci^.VendorId;
  Graphics^.BusIdentity.DeviceId := Gpu^.Pci^.DeviceId;
  Graphics^.BusIdentity.SubvendorId := PciRead16(Gpu^.Pci, PciSubsystemVendorOffset);
  Graphics^.BusIdentity.SubdeviceId := PciRead16(Gpu^.Pci, PciSubsystemOffset);
  Graphics^.Dma := Gpu^.Dma;
  Graphics^.MapOffsetKinds := IntelMapOffsetKinds;
  Graphics^.Operations := @Operations;
  Graphics^.Context := Gpu;
end;

procedure SetOperations(InterruptsConnected: Boolean);
begin
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.DestroyBuffer := @DestroyIntelBuffer;
  Operations.MapBuffer := @MapIntelBuffer;
  Operations.AtomicCheck := @IntelAtomicCheck;
  Operations.AtomicCommit := @IntelAtomicCommit;
  Operations.DirtyFramebuffer := @IntelDirtyFramebuffer;
  Operations.CommitLatched := @IntelCommitLatched;
  Operations.OpenFile := @OpenIntelFile;
  Operations.Suspend := @SuspendIntelGpu;
  Operations.Resume := @ResumeIntelGpu;
  Operations.CloseFile := @CloseIntelFile;
  PrepareIntelIoctls;
  Operations.Ioctls := @IntelIoctlTable[0];
  Operations.IoctlCount := Length(IntelIoctlTable);
  { Without the interrupt the KMS core's timer stands in for vblanks. }
  if InterruptsConnected then
  begin
    Operations.EnableVblank := @IntelEnableVblank;
    Operations.DisableVblank := @IntelDisableVblank;
  end;
end;

function HasEdpChild(Gpu: PIntelGpu): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to Gpu^.Vbt.ChildCount - 1 do
    if Gpu^.Vbt.Children[Index].IsEdp and (Gpu^.Vbt.Children[Index].Port = 0) then
      Exit(True);
end;

{ Gen9 LP's eDP panel: its power sequencer's delays (intel_pps_init) and
  its PWM backlight (intel_backlight_setup), whatever drives the
  modes. }
procedure StartGen9Panel(Gpu: PIntelGpu);
begin
  InitializeMutex(Gpu^.Gen9.Lock);
  Gpu^.Gen9.Panel.Sequencer := -1;
  Gpu^.Gen9.Backlight.Pipe := -1;
  if not HasEdpChild(Gpu) then
    Exit;
  InitIntelPanelPower(Gpu);
  if Gpu^.BacklightAllowed then
    SetupIntelGen9Backlight(Gpu)
  else
    Log('intel.backlight=off: the firmware''s (ACPI) backlight control stays');
end;

{ Up to the readout; False (logged) if the GPU is not as expected. }
function BringUp(Gpu: PIntelGpu): Boolean;
var
  GgttPhysical: QWord;
  Pipe: LongInt;
begin
  Result := False;
  GetPciFunctionDmaAttributes(Gpu^.Pci, Gpu^.Dma);
  InitializeMutex(Gpu^.ForcewakeLock);
  InitializeMutex(Gpu^.GmbusLock);
  InitializeMutex(Gpu^.AuxLock);
  InitializeIntelVmBindings;
  ReadStolenMemory(Gpu);
  DetectIntelSouthBridge(Gpu);
  if not MapRegisters(Gpu, GgttPhysical) then
    Exit;
  PciEnableDevice(Gpu^.Pci, True);
  LogIntelIdentity(Gpu);
  if not InitializeIntelGgtt(Gpu, GgttPhysical) then
    Exit;
  ReadVbt(Gpu);
  LogIntelVbt(Gpu);
  LogIntelTypecPorts(Gpu);
  DumpIntelDisplayRegisters(Gpu, 'as the firmware left them');
  { Gen9 LP's wells are managed by reference (Drivers.IntelGen9Power):
    every INIT well on until the first commit; the others' requests the
    firmware made are kept. }
  if Gpu^.Facts.IsGen9LowPower then
  begin
    if not StartGen9DisplayPower(Gpu) then
      Exit;
  end
  else if not KeepFirmwarePowerWells(Gpu) then
    Exit;
  if Gpu^.DmcAllowed then
    LoadIntelDmc(Gpu);
  if Gpu^.Facts.IsGen9LowPower then
  begin
    EnableGen9HotplugDetection(Gpu);
    StartGen9Panel(Gpu);
  end;
  if ReadFirmwareDisplay(Gpu) = 0 then
  begin
    Log('the firmware lit no pipe: the display is left to it');
    Exit;
  end;
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    { What the stop shows the firmware's framebuffer at again. }
    Gpu^.Pipes[Pipe].FirmwarePlaneWidth := Gpu^.Pipes[Pipe].Readout.PlaneWidth;
    Gpu^.Pipes[Pipe].FirmwarePlaneHeight := Gpu^.Pipes[Pipe].Readout.PlaneHeight;
    LogPipeReadout(Gpu, Pipe);
    if Gpu^.Facts.IsGen9LowPower and Gpu^.Pipes[Pipe].Readout.Lit and (Gpu^.Pipes[Pipe].Readout.Port >= 0) then
      LogBroxtonPort(Gpu, Gpu^.Pipes[Pipe].Readout.Port);
    PrepareIntelPipeUnscale(Gpu, Pipe);
  end;
  if Gpu^.Facts.IsGen9LowPower then
    StartGen9Modeset(Gpu);
  KeepFirmwareFramebuffer(Gpu);
  Result := True;
end;

function TakeConsole(Node: PDeviceNode; Pci: PPciDevice; const Facts: TIntelPlatformFacts;
  const Framebuffer: TFramebufferInformation): Boolean;
var
  Gpu: PIntelGpu;
  Taken: LongInt;
begin
  Result := False;
  Gpu := AllocateZeroedKernelMemory(SizeOf(TIntelGpu));
  if Gpu = nil then
    Exit;
  Gpu^.Pci := Pci;
  Gpu^.PciIndex := PciDeviceIndexOf(Pci);
  Gpu^.Facts := Facts;
  Gpu^.CachePlatform := IntelCachePlatformOf(Facts.GraphicsVersion, Facts.HasLlc);
  ReadOptions(Gpu);
  if not Gpu^.DisplayAllowed then
  begin
    Log('intel.display=off: the display is left to the firmware');
    DisplayLeftAlone := True;
    Exit;
  end;
  Gpu^.FirmwareFramebufferPhysical := Framebuffer.PhysicalBase;
  if Framebuffer.HasEdid <> 0 then
  begin
    CopyMemory(@Gpu^.FirmwareEdid[0], @Framebuffer.Edid[0], EdidBlockSize);
    Gpu^.HasFirmwareEdid := True;
  end;
  if not BringUp(Gpu) then
  begin
    Log('not taking the display over; the firmware''s framebuffer stays');
    Exit;
  end;
  ConnectIntelInterrupts(Gpu, @HandleIntelPipeEvents, @HandleIntelEngineEvents);
  if Gpu^.GtAllowed then
    IdentifyIntelGt(Gpu)
  else
    Log('intel.gt=off: no render node');
  SetOperations(Gpu^.InterruptsConnected);
  { Drivers.IntelSuspend replays display 12/13's PLLs and combo PHYs;
    Gen9 LP goes through its power wells, DC9 and the mode set
    (Drivers.IntelGen9Suspend), which needs intel.modeset=on to light
    the panel again. }
  if (Gpu^.Facts.DisplayVersion < 11) and not (Gpu^.Facts.IsGen9LowPower and Gpu^.ModesetAllowed) then
  begin
    Operations.Suspend := nil;
    Operations.Resume := nil;
    if Gpu^.Facts.IsGen9LowPower then
      Log('intel.modeset=off: no driver suspend (nothing could light the panel after it)');
  end;
  DescribeDevice(Gpu);
  PrepareGraphicsDevice(@Gpu^.Graphics);
  Gpu^.Graphics.Kms.MaximumWidth := MaximumFramebufferWidth;
  Gpu^.Graphics.Kms.MaximumHeight := MaximumFramebufferHeight;
  Gpu^.Graphics.Kms.DumbPitchAlignment := LinearPitchAlignment;
  { Display 11-13's Type-C ports: read, sanitized against the lit
    pipes, their connectors after the pipes'. }
  if not Gpu^.Gen9.Enabled then
    StartIntelTypecPorts(Gpu);
  Taken := AddIntelKmsObjects(Gpu);
  if (Taken > 0) and not Gpu^.Gen9.Enabled then
    AddIntelTypecKmsObjects(Gpu);
  if Taken = 0 then
  begin
    QuietIntelInterrupts(Gpu);
    Log('no pipe can be taken over; the firmware''s framebuffer stays');
    Exit;
  end;
  if RegisterGraphicsDevice(@Gpu^.Graphics) <> ErrorNone then
  begin
    QuietIntelInterrupts(Gpu);
    Log('the graphics device could not be registered; the firmware''s framebuffer stays');
    Exit;
  end;
  { From here the stop (Drivers.IntelGpuStop) undoes it. }
  Node^.DriverContext := Gpu;
  { The display codec's audio ports (its composite,
    Drivers.HdAudio.HdmiCodec): monitors' ELDs, the AUD_* sequence. }
  StartIntelDisplayAudio(Gpu);
  if Gpu^.Facts.IsGen9LowPower then
    RegisterIntelGen9Backlight(Gpu);
  { The first commit moves the plane: the log on the disk first. }
  FlushBootLogFile(BootLogFlushMilliseconds);
  Result := StartDisplayEmulation(@Gpu^.Graphics) > 0;
  DumpIntelDisplayRegisters(Gpu, 'after the first commit');
  if Gpu^.Gen9.Enabled then
    StartGen9Hotplug(Gpu)
  else
  begin
    ProbeIntelOutputs(Gpu);
    StartIntelTypecHotplug(Gpu);
  end;
  if Gpu^.GtIdentified and Gpu^.EnginesAllowed then
    StartIntelGt(Gpu)
  else if Gpu^.GtIdentified then
    Log('intel.engines=off: the engines are not started');
  { intel_display_power_enable: the lit pipes hold their wells now; the
    rest go off. Without mode setting the firmware's pipes hold none,
    so every well stays on. }
  if Gpu^.Gen9.Enabled then
    FinishGen9PowerInit(Gpu, 'boot: INIT given back, unused wells off');
  DebugBeginMessage;
  DebugWriteTag('intel');
  if Result then
  begin
    DebugWriteDecimal(Taken);
    DebugWrite(' pipe(s) taken over, ');
    if Gpu^.InterruptsConnected then
      DebugWriteLine('vblanks by MSI')
    else
      DebugWriteLine('vblanks by timer');
  end
  else
    DebugWriteLine('the display emulation did not start; the firmware''s framebuffer is the console');
  DebugEndMessage;
end;

var
  IntelGpuMatches: array[0..1] of TDeviceMatch;
  IntelGpuDescription: TDriverDescription;

function StartIntelGpu(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Facts: TIntelPlatformFacts;
  Again: Boolean;
  Late: Boolean;
begin
  Pci := PciOfNode(Node);
  if not FindIntelPlatform(Pci^.DeviceId, Facts) then
  begin
    SetNodeReason(Node, 'not a platform this driver knows');
    Exit(DeviceStartDeclined);
  end;
  { Started again after its stop: the console's display waits for it,
    and the pipes show the firmware's framebuffer as at boot. }
  Again := ConsoleDisplayAwaitsDriver;
  { Loaded after the console step (a module): the firmware's display is
    still the console's, on the pipes as the firmware set them. }
  Late := not Again and not ConsoleTakeoverIsOpen and FirmwareDisplayIsUntaken;
  if not Again and not Late and (not ConsoleTakeoverIsOpen or ConsoleIsTaken) then
  begin
    SetNodeReason(Node, 'only takes the firmware''s console over');
    Exit(DeviceStartDeclined);
  end;
  if not GraphicsDriverMayStart(GraphicsDriverIntel, Pci) then
  begin
    SetNodeReason(Node, 'left alone by the graphics options');
    Exit(DeviceStartDeclined);
  end;
  { i915_driver_probe's aperture_remove_conflicting_pci_devices: the
    firmware's display is held for this node, so the display emulation's
    registration takes /dev/display over (ConsoleDisplayAwaitsDriver),
    as after a restart. Then the takeover reads the pipes back as the
    firmware left them (intel_modeset_setup_hw_state) and moves the
    console onto them (the initial plane's framebuffer). }
  if Late and not RemoveConflictingFirmwareDisplay(Node) then
  begin
    SetNodeReason(Node, 'the firmware''s framebuffer is not in this GPU''s memory: left to the firmware');
    Exit(DeviceStartDeclined);
  end;
  DisplayLeftAlone := False;
  if TakeConsole(Node, Pci, Facts, FirmwareFramebuffer) then
  begin
    MarkConsoleTaken;
    Exit(DeviceStartOk);
  end;
  { What did not take the pipes left them as the firmware set them: its
    framebuffer is the console's display again. }
  if Late then
    GiveFirmwareDisplayBack(Node);
  if DisplayLeftAlone then
  begin
    SetNodeReason(Node, 'left alone (intel.display=off)');
    Exit(DeviceStartDeclined);
  end;
  SetNodeReason(Node, 'the display was not taken over; the firmware''s framebuffer stays');
  Result := DeviceStartFailed;
end;

procedure RegisterIntelGpuDriver;
begin
  IntelGpuMatches[0] := PciClassMatch(IntelVendorId, LongWord(PciClassDisplay) shl 16, $FF0000, nil);
  IntelGpuMatches[1] := EndOfMatches;
  RegisterPciDriver(IntelGpuDescription, 'intel-gpu', @IntelGpuMatches[0], DeviceServiceDisplays, @StartIntelGpu);
  { i915_pci_remove (Drivers.IntelGpuStop). }
  IntelGpuDescription.NodeStopRefusal := @RefuseIntelGpuStop;
  IntelGpuDescription.StopDevice := @StopIntelGpu;
  IntelGpuDescription.RemoveDevice := @RemoveIntelGpu;
  IntelGpuDescription.Flags := DriverFlagConsoleOnly or DriverFlagScansOutAfterStop;
end;

end.
