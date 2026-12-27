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
  The Raspberry Pi 5's display (BCM2712: Linux 7.3.7's vc4 driver for
  the HVS gen 6, its pixel valves and HDMI ports), a driver of the
  graphics framework: a device /dev/dri/cardN named "vc4", as Linux's,
  so libdrm and Mesa know it (docs/Graphics.md, "vc4").

  It binds the "brcm,bcm2712-vc6" node (vc4_drm_bind) and finds the
  rest by compatible, as vc4's components: the HVS ("brcm,bcm2712-hvs":
  the C stepping, or D when its SCALER6_VERSION says D0, as vc4_hvs_bind
  upgrades), pixel valves 0 and 1 ("brcm,bcm2712-pixelvalve0/1"), HDMI
  ports 0 and 1 ("brcm,bcm2712-hdmi0/1") with their DDC buses (the
  "ddc" phandle: brcm,brcmstb-i2c, polled, Drivers.BrcmstbI2c). Each
  port is a CRTC (pixel valve N on HVS channel N) with a primary and a
  cursor plane; sixteen overlay planes go on either (VC4_NUM_OVERLAY_
  PLANES, zpos 1-16 by default, the cursor 17); an HDMI-A connector
  whose modes come from the EDID read over DDC.

  The hardware is programmed by Drivers.Vc4Program and Drivers.Vc4Planes,
  Linux's functions ported and compared write by write with Linux's own
  compiled on the host (make vc4-test): a commit is vc4_atomic_commit_
  tail's order for gen 6 - the CRTCs that change mode disabled
  (vc4_crtc_disable), channel 1's output mux (vc6_hvs_pv_muxing_commit),
  each CRTC's display list written (vc4_hvs_atomic_flush), the CRTCs
  that light enabled (vc4_crtc_atomic_enable with the HDMI encoder's
  hooks: the firmware's clocks, the PHY, scrambling above 340 MHz, the
  infoframes, the FIFO recentred). The HDMI audio driver of the port
  then sets its link up again (Graphics.DisplayLinks).

  Vblanks are the pixel valves' (PV_INT_VFP_START), acknowledged in the
  interrupt and handed to the framework by a deferred call. A thread
  polls the ports' hotplug state each second (vc5_hdmi_hp_detect) and
  reads the EDID again when it changes, and checks the sink still
  scrambles where it should (vc4_hdmi_scrambling_wq).

  The display's DMA is not coherent: dumb buffers are physically
  contiguous (TKmsDevice.ScanoutContiguous), programs map them
  write-combined, and the console's draws are cleaned from the caches
  (DirtyFramebuffer) before the HVS reads them.

  The firmware's framebuffer (simple-framebuffer, left by the KMS
  overlay vc4-kms-v3d-pi5) is the console until this driver starts: then
  it is held for it (aperture_remove_all_conflicting_devices), the
  firmware is told (RPI_FIRMWARE_NOTIFY_DISPLAY_DONE), a pixel valve the
  firmware left running is stopped (vc4_crtc_disable_at_boot) and the
  console moves onto the driver's own framebuffer.

  Not done: CEC, the TXP writeback, the V3D (its own driver), HDR
  metadata, YUV output and the planar formats (the KMS core takes RGB
  framebuffers only).
}
unit Drivers.Vc4Kms;

{$mode objfpc}

interface

{ The driver of "brcm,bcm2712-vc6". }
procedure RegisterVc4Driver;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Clock,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Kernel.Interrupts,
  Kernel.Arch.TrapFrame,
  Kernel.Threads,
  Memory.Layout,
  Kernel.LedgerOwners,
  Processes.Thread,
  DeviceTree.Blob,
  DeviceTree.Addresses,
  Firmware.DeviceTree,
  Firmware.DeviceTreeInterrupts,
  Io.Dma,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceNodes,
  Io.DeviceTreeDrivers,
  Io.InterruptRouting,
  Io.NodeDma,
  Io.PowerManagement,
  Debug.Output,
  Kernel.Arch.Cpu,
  Drivers.DisplayDevice,
  Drivers.VideoCoreMailbox,
  Drivers.BrcmstbI2c,
  Drivers.Edid,
  Drivers.EdidCta,
  Drivers.CeaModes,
  Drivers.DisplayModes,
  Drivers.HdmiInfoframes,
  Drivers.GraphicsOptions,
  Drivers.FirmwareConsole,
  Drivers.DisplayHolds,
  Drivers.Vc4Registers,
  Drivers.Vc4Program,
  Drivers.Vc4Planes,
  Graphics.Types,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.KmsVblank,
  Graphics.Devices,
  Graphics.DeviceUnplug,
  Graphics.DisplayEmulation,
  Graphics.DisplayLinks;

const
  PortCount = 2;
  OverlayPlaneCount = 16;
  { vc4_kms_load for gen 6, and the cursor's size (vc4_plane's). }
  MaximumSize = 8192;
  CursorSize = 64;
  { vc4_hdmi's max_pixel_clock for both BCM2712 ports, and the core
    clock rates vc4_hvs_bind compares the firmware's maximum with. }
  MaximumPixelHertz = 600000000;
  Hdmi20CoreHertz = 550000000;
  Hdmi4kCoreHertz = 600000000;
  Hdmi14MaximumTmdsHertz = 340000000;
  { SCALER6_CXM_SIZE: the list memory's size in words. }
  HvsCxmSize = $0004;
  { SCALER6_CONTROL_DSP1_TARGET: what HVS channel 1 feeds (0: HDMI1). }
  HvsControlDsp1TargetMask = $00003000;
  { The 2712's IOMMU (bcm2712-iommu.c): MMMU_CTRL and its bits. }
  IommuControl = $00;
  IommuPageTable = $04;
  IommuBypassStart = $1C;
  IommuBypassEnd = $20;
  IommuDebugInfo = $38;
  IommuControlEnable = $00000001;
  IommuControlBypass = $00000100;
  { The DVP block: its audio clock gates (MISC_CONFIG bit 3 + port, set:
    stopped). }
  DvpSoftwareInit = $04;
  DvpMiscConfig = $08;
  DvpAudioGateFirstBit = 3;
  DvpBlockBytes = $10;
  HotplugPollMilliseconds = 1000;
  HotplugThreadPriority = 12;
  StopWaitMilliseconds = 5000;
  ConnectorTypeHdmiA = 11;
  EncoderTypeTmds = 2;
  { The firmware clocks of the HVS (its "core" and "disp" clocks). }
  CoreClockFallback = FirmwareClockCore;
  DisplayClockFallback = FirmwareClockDisplay;

  Formats: array[0..4] of LongWord = (DrmFormatXrgb8888, DrmFormatArgb8888, DrmFormatXbgr8888, DrmFormatAbgr8888,
    DrmFormatRgb565);
  BlockNames: array[HdmiBlockCore..HdmiBlockRm] of PChar = ('hdmi', 'hd', 'cec', 'csc', 'dvp', 'phy', 'packet', 'rm');
  PortCompatibles: array[0..PortCount - 1] of PChar = ('brcm,bcm2712-hdmi0', 'brcm,bcm2712-hdmi1');
  PixelValveCompatibles: array[0..PortCount - 1] of PChar = ('brcm,bcm2712-pixelvalve0', 'brcm,bcm2712-pixelvalve1');

type
  PVc4Device = ^TVc4Device;

  TVc4Block = record
    Address: PByte;
    Physical: QWord;
    Size: QWord;
  end;

  PVc4Port = ^TVc4Port;
  TVc4Port = record
    Device: PVc4Device;
    Index: LongWord;
    HdmiNode: LongInt;
    PixelValveNode: LongInt;
    DdcNode: LongInt;
    Blocks: array[HdmiBlockCore..HdmiBlockRm] of TVc4Block;
    PixelValve: TVc4Block;
    Ddc: TVc4Block;
    Dvp: TVc4Block;
    AudioGate: LongInt;
    Bus: TBscBus;
    HasBus: Boolean;
    Hdmi: TRegisterAccess;
    PixelValveAccess: TRegisterAccess;
    Services: TVc4HdmiServices;
    HsmClock: LongWord;
    BvbClock: LongWord;
    { KMS objects. }
    Crtc: LongInt;
    PrimaryPlane: LongInt;
    CursorPlane: LongInt;
    Encoder: LongInt;
    Connector: LongInt;
    { The pixel valve's interrupt and the vblank handed on from it. }
    Interrupt: TGicInterrupt;
    InterruptConnected: Boolean;
    VblankCall: TDeferredCall;
    { The port is resumed (vc4_hdmi_runtime_resume) and lit by us. }
    Resumed: Boolean;
    Lit: Boolean;
    Scrambling: Boolean;
    Mode: TVc4HdmiMode;
    { The CRTC's display list (0: none). }
    ListNode: LongInt;
    ListStart: LongWord;
    { The sink. }
    Connected: Boolean;
    Edid: array[0..MaximumEdidBytes - 1] of Byte;
    EdidBlocks: LongInt;
    HasEdid: Boolean;
    Sink: TCtaSinkInfo;
  end;

  TVc4Device = record
    Graphics: TGraphicsDevice;
    Node: PDeviceNode;
    GpuNode: LongInt;
    HvsNode: LongInt;
    Hvs: TVc4Block;
    HvsAccess: TRegisterAccess;
    ListAccess: TRegisterAccess;
    SteppingD: Boolean;
    CoreClock: LongWord;
    DisplayClock: LongWord;
    MaximumCoreHertz: LongWord;
    EnableHdmi20: Boolean;
    Enable4096: Boolean;
    Allocators: TVc4Hvs;
    Ports: array[0..PortCount - 1] of TVc4Port;
    PortsFound: LongWord;
    Planes: array[0..MaximumKmsPlanes - 1] of TVc4PlaneState;
    PlaneDefaultZpos: array[0..MaximumKmsPlanes - 1] of LongWord;
    PlaneCount: LongInt;
    Registered: Boolean;
    { The hotplug and scrambling thread. }
    ThreadStarted: Boolean;
    Stopping: Boolean;
    Wakeup: TEvent;
    ThreadEnded: TEvent;
  end;

var
  Operations: TGraphicsDriverOperations;

{ --- Logging ------------------------------------------------------------------- }

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('vc4');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure BeginPortLine(Port: PVc4Port);
begin
  DebugBeginMessage;
  DebugWriteTag('vc4');
  DebugWrite('hdmi');
  DebugWriteDecimal(Port^.Index);
  DebugWrite(': ');
end;

procedure SayPort(Port: PVc4Port; Text: PChar);
begin
  BeginPortLine(Port);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure WriteHexWord(Name: PChar; Value: LongWord);
begin
  DebugWrite(Name);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 8);
end;

{ --- Register access --------------------------------------------------------- }

function ReadBlock(Address: PByte; Offset: LongWord): LongWord; inline;
begin
  Result := PLongWord(Address + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteBlock(Address: PByte; Offset, Value: LongWord); inline;
begin
  FullMemoryBarrier;
  PLongWord(Address + Offset)^ := Value;
end;

function ReadHdmiRegister(Context: Pointer; Register: LongWord): LongWord;
var
  Port: PVc4Port;
  Block: LongWord;
begin
  Port := PVc4Port(Context);
  Block := Register shr HdmiBlockShift;
  if (Block < HdmiBlockCore) or (Block > HdmiBlockRm) or (Port^.Blocks[Block].Address = nil) then
    Exit(0);
  Result := ReadBlock(Port^.Blocks[Block].Address, Register and $FFFF);
end;

procedure WriteHdmiRegister(Context: Pointer; Register, Value: LongWord);
var
  Port: PVc4Port;
  Block: LongWord;
begin
  Port := PVc4Port(Context);
  Block := Register shr HdmiBlockShift;
  if (Block < HdmiBlockCore) or (Block > HdmiBlockRm) or (Port^.Blocks[Block].Address = nil) then
    Exit;
  WriteBlock(Port^.Blocks[Block].Address, Register and $FFFF, Value);
end;

function ReadPlainRegister(Context: Pointer; Register: LongWord): LongWord;
begin
  Result := ReadBlock(PByte(Context), Register);
end;

procedure WritePlainRegister(Context: Pointer; Register, Value: LongWord);
begin
  WriteBlock(PByte(Context), Register, Value);
end;

function PlainAccess(Address: PByte): TRegisterAccess;
begin
  Result.Context := Address;
  Result.Read := @ReadPlainRegister;
  Result.Write := @WritePlainRegister;
end;

function BscRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := ReadBlock(PByte(Context), Offset);
end;

procedure BscWrite(Context: Pointer; Offset, Value: LongWord);
begin
  WriteBlock(PByte(Context), Offset, Value);
end;

function BscMilliseconds(Context: Pointer): QWord;
begin
  Result := ClockNanoseconds div 1000000;
end;

{ --- The device tree ---------------------------------------------------------- }

function StringIndex(Node: LongInt; PropertyName, Name: PChar): LongInt;
var
  Prop: TDeviceTreeProperty;
  Index: LongWord;
  Text: PChar;
begin
  Result := -1;
  if not FindProperty(SystemDeviceTree^, Node, PropertyName, Prop) then
    Exit;
  Index := 0;
  repeat
    Text := PropertyString(Prop, Index);
    if (Text <> nil) and DeviceTreeTextIsEqual(Text, Name) then
      Exit(LongInt(Index));
    Inc(Index);
  until Text = nil;
end;

function MapRegisters(Node: LongInt; Index: LongWord; out Block: TVc4Block): Boolean;
begin
  Block.Address := nil;
  Result := NodeRegisterPhysical(SystemDeviceTree^, Node, Index, Block.Physical, Block.Size) and (Block.Size > 0);
  if Result then
  begin
    Block.Address := PByte(MapDeviceMemory(Block.Physical, Block.Size));
    Result := Block.Address <> nil;
  end;
end;

procedure UnmapBlock(var Block: TVc4Block);
begin
  if Block.Address <> nil then
    UnmapDeviceMemory(Block.Address, Block.Size);
  Block.Address := nil;
end;

{ Entry Index of a phandle list (ListName, its providers' #CellsName). }
function PhandleEntry(Node: LongInt; ListName, CellsName: PChar; Index: LongWord; out Provider: LongInt;
  out Cell: LongWord): Boolean;
var
  Prop: TDeviceTreeProperty;
  Position: LongWord;
  Count: LongWord;
  Entry: LongWord;
  Cells: LongWord;
begin
  Result := False;
  Provider := NoNode;
  Cell := 0;
  if not FindProperty(SystemDeviceTree^, Node, ListName, Prop) then
    Exit;
  Count := PropertyCellCount(Prop);
  Position := 0;
  Entry := 0;
  while Position < Count do
  begin
    Provider := FindNodeByPhandle(SystemDeviceTree^, PropertyCell(Prop, Position));
    if Provider = NoNode then
      Exit;
    if (CellsName = nil) or not ReadCellProperty(SystemDeviceTree^, Provider, CellsName, Cells) then
      Cells := 0;
    if Entry = Index then
    begin
      if Cells > 0 then
        Cell := PropertyCell(Prop, Position + 1);
      Exit(True);
    end;
    Position := Position + 1 + Cells;
    Inc(Entry);
  end;
  Provider := NoNode;
end;

{ The firmware clock id of a node's clock Name (Fallback if the tree
  does not give one through raspberrypi,firmware-clocks). }
function FirmwareClockOf(Node: LongInt; Name: PChar; Fallback: LongWord): LongWord;
var
  Index: LongInt;
  Provider: LongInt;
  Cell: LongWord;
begin
  Result := Fallback;
  Index := StringIndex(Node, 'clock-names', Name);
  if (Index >= 0) and PhandleEntry(Node, 'clocks', '#clock-cells', LongWord(Index), Provider, Cell) and
     NodeIsCompatible(SystemDeviceTree^, Provider, 'raspberrypi,firmware-clocks') then
    Result := Cell;
end;

{ --- The firmware's clocks (the HDMI services) ----------------------------- }

{ clk_set_min_rate on a firmware clock: the rate raised to Hertz when
  below it, or set to it for a clock clk-raspberrypi minimizes. }
function SetMinimumRate(ClockId: LongWord; Hertz: QWord; Minimize: Boolean): Boolean;
var
  Current: LongWord;
  Actual: LongWord;
begin
  if Hertz > High(LongWord) then
    Hertz := High(LongWord);
  if not Minimize and QueryClockRate(ClockId, Current) and (Current >= Hertz) then
    Exit(True);
  Result := SetClockRate(ClockId, LongWord(Hertz), Actual);
end;

function PortClock(Context: Pointer; Clock: TVc4HdmiClock; Operation: TVc4ClockOperation; Hertz: QWord): Boolean;
var
  Port: PVc4Port;
  Config: LongWord;
  Gate: LongWord;
begin
  Port := PVc4Port(Context);
  Result := True;
  case Clock of
    { vc5_hdmi_init_resources leaves the pixel clock NULL: the common
      clock framework does nothing with it. }
    Vc4ClockPixel:
      Exit;
    Vc4ClockHsm:
      case Operation of
        Vc4ClockSetMinimum, Vc4ClockSetRate:
          Result := SetMinimumRate(Port^.HsmClock, Hertz, False);
        Vc4ClockEnable:
          Result := PrepareFirmwareClock(Port^.HsmClock, False);
        Vc4ClockDisable:
          UnprepareFirmwareClock(Port^.HsmClock);
      end;
    Vc4ClockPixelBvb:
      case Operation of
        Vc4ClockSetMinimum, Vc4ClockSetRate:
          Result := SetMinimumRate(Port^.BvbClock, Hertz, True);
        Vc4ClockEnable:
          Result := PrepareFirmwareClock(Port^.BvbClock, False);
        Vc4ClockDisable:
          UnprepareFirmwareClock(Port^.BvbClock);
      end;
    Vc4ClockAudio:
      { The DVP's gate of the port's audio clock (clk-bcm2711-dvp). }
      if (Port^.Dvp.Address <> nil) and (Port^.AudioGate >= 0) and
         ((Operation = Vc4ClockEnable) or (Operation = Vc4ClockDisable)) then
      begin
        Gate := LongWord(1) shl (DvpAudioGateFirstBit + LongWord(Port^.AudioGate));
        Config := ReadBlock(Port^.Dvp.Address, DvpMiscConfig);
        if Operation = Vc4ClockEnable then
          WriteBlock(Port^.Dvp.Address, DvpMiscConfig, Config and not Gate)
        else
          WriteBlock(Port^.Dvp.Address, DvpMiscConfig, Config or Gate);
      end;
  end;
  if not Result then
  begin
    BeginPortLine(Port);
    DebugWrite('the firmware refused a clock request (clock ');
    case Clock of
      Vc4ClockHsm: DebugWriteDecimal(Port^.HsmClock);
      Vc4ClockPixelBvb: DebugWriteDecimal(Port^.BvbClock);
    else
      DebugWrite('?');
    end;
    DebugWrite(', ');
    DebugWriteDecimal(Hertz);
    DebugWriteLine(' Hz)');
    DebugEndMessage;
  end;
end;

procedure PortScdc(Context: Pointer; Ratio, Enable: Boolean);
var
  Port: PVc4Port;
  Done: Boolean;
begin
  Port := PVc4Port(Context);
  if not Port^.HasBus then
    Exit;
  if Ratio then
  begin
    Done := SetScdcHighClockRatio(Port^.Bus, Enable);
    { drm_scdc_set_high_tmds_clock_ratio's 1-2 ms for the sink. }
    SleepMilliseconds(2);
  end
  else
    Done := SetScdcScrambling(Port^.Bus, Enable);
  if not Done then
  begin
    BeginPortLine(Port);
    if Ratio then
      DebugWrite('SCDC: the sink did not take the TMDS clock ratio')
    else
      DebugWrite('SCDC: the sink did not take the scrambling');
    DebugWriteLine(' (no answer at 0x54 over DDC)');
    DebugEndMessage;
  end;
end;

procedure PortDelay(Context: Pointer; Microseconds: LongWord);
var
  Deadline: QWord;
begin
  if Microseconds >= 1000 then
    SleepMilliseconds((Microseconds + 999) div 1000)
  else
  begin
    Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
    while ClockNanoseconds < Deadline do
      CpuRelax;
  end;
end;

{ reset_control_reset on the DVP's line: clk-bcm2711-dvp registers its
  reset_simple controller with no reset_us, so Linux's reset returns
  -ENOTSUPP and the line is not touched; nor is it here. }
procedure PortReset(Context: Pointer);
begin
end;

{ --- Vblank ------------------------------------------------------------------- }

procedure DeliverVblank(Context: Pointer);
var
  Port: PVc4Port;
begin
  Port := PVc4Port(Context);
  HandleVblank(@Port^.Device^.Graphics, Port^.Crtc);
end;

{ vc4_crtc_irq_handler: the status acknowledged, the vblank handed on. }
procedure PixelValveInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Port: PVc4Port;
  Status: LongWord;
begin
  Port := PVc4Port(Context);
  Status := ReadBlock(Port^.PixelValve.Address, PixelValveInterruptStatus);
  if (Status and PixelValveInterruptFrontPorchStart) = 0 then
    Exit;
  WriteBlock(Port^.PixelValve.Address, PixelValveInterruptStatus, PixelValveInterruptFrontPorchStart);
  QueueDeferredCall(Port^.VblankCall);
end;

function EnableVblank(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
var
  Vc4: PVc4Device;
  Index: LongInt;
begin
  Vc4 := PVc4Device(Device^.Context);
  for Index := 0 to PortCount - 1 do
    if (Vc4^.Ports[Index].Crtc = Crtc) and Vc4^.Ports[Index].InterruptConnected then
    begin
      WriteBlock(Vc4^.Ports[Index].PixelValve.Address, PixelValveInterruptEnable, PixelValveInterruptFrontPorchStart);
      Exit(True);
    end;
  Result := False;
end;

procedure DisableVblank(Device: PGraphicsDevice; Crtc: LongInt);
var
  Vc4: PVc4Device;
  Index: LongInt;
begin
  Vc4 := PVc4Device(Device^.Context);
  for Index := 0 to PortCount - 1 do
    if Vc4^.Ports[Index].Crtc = Crtc then
      WriteBlock(Vc4^.Ports[Index].PixelValve.Address, PixelValveInterruptEnable, 0);
end;

{ The channel's active list is the one the commit wrote. }
function CommitLatched(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
var
  Vc4: PVc4Device;
  Index: LongInt;
  Active: LongWord;
begin
  Vc4 := PVc4Device(Device^.Context);
  Result := True;
  for Index := 0 to PortCount - 1 do
    if (Vc4^.Ports[Index].Crtc = Crtc) and Vc4^.Ports[Index].Lit then
    begin
      Active := ReadPlainRegister(Vc4^.Hvs.Address, HvsChannelRegister(Vc4^.SteppingD, LongWord(Index),
        HvsDisplayList(Vc4^.SteppingD))) and HvsDisplayListActiveMask;
      Result := Active = Vc4^.Ports[Index].ListStart;
    end;
end;

{ --- Modes ----------------------------------------------------------------------- }

function ModeOfTiming(const Timing: TEdidDetailedTiming; Preferred: Boolean): TDrmModeModeinfo;
var
  Total: QWord;
begin
  Total := QWord(Timing.HorizontalActive + Timing.HorizontalBlank) * (Timing.VerticalActive + Timing.VerticalBlank);
  Result := MakeKmsMode(Timing.HorizontalActive, Timing.VerticalActive, 60, Preferred);
  Result.Clock := Timing.ClockKilohertz;
  Result.Hdisplay := Timing.HorizontalActive;
  Result.HsyncStart := Timing.HorizontalActive + Timing.HorizontalSyncOffset;
  Result.HsyncEnd := Result.HsyncStart + Timing.HorizontalSyncWidth;
  Result.Htotal := Timing.HorizontalActive + Timing.HorizontalBlank;
  Result.Vdisplay := Timing.VerticalActive;
  Result.VsyncStart := Timing.VerticalActive + Timing.VerticalSyncOffset;
  Result.VsyncEnd := Result.VsyncStart + Timing.VerticalSyncWidth;
  Result.Vtotal := Timing.VerticalActive + Timing.VerticalBlank;
  Result.Flags := 0;
  if Timing.PositiveHorizontalSync then
    Result.Flags := Result.Flags or DrmModeFlagPhsync
  else
    Result.Flags := Result.Flags or DrmModeFlagNhsync;
  if Timing.PositiveVerticalSync then
    Result.Flags := Result.Flags or DrmModeFlagPvsync
  else
    Result.Flags := Result.Flags or DrmModeFlagNvsync;
  if Total <> 0 then
    Result.Vrefresh := LongWord((QWord(Timing.ClockKilohertz) * 1000 + Total div 2) div Total);
end;

{ drm_hdmi_compute_mode_clock at 8 bits per component, RGB. }
function TmdsHertzOf(const Mode: TDrmModeModeinfo): QWord;
begin
  Result := QWord(Mode.Clock) * 1000;
  if (Mode.Flags and ModeFlagDoubleClock) <> 0 then
    Result := Result * 2;
end;

{ vc4_hdmi_encoder_clock_valid and vc4_crtc_mode_valid: nil, or why the
  mode is not offered. }
function ModeProblem(Port: PVc4Port; const Mode: TDrmModeModeinfo): PChar;
var
  Tmds: QWord;
begin
  Result := nil;
  if (Mode.Flags and DrmModeFlagDblscan) <> 0 then
    Exit('double scan');
  Tmds := TmdsHertzOf(Mode);
  if Tmds > MaximumPixelHertz then
    Exit('above the port''s 600 MHz');
  if (Tmds > Hdmi14MaximumTmdsHertz) and not Port^.Device^.EnableHdmi20 then
    Exit('above 340 MHz and the core clock cannot reach 550 MHz');
  if (Port^.Sink.MaximumTmdsClock <> 0) and (Tmds > QWord(Port^.Sink.MaximumTmdsClock) * 1000) then
    Exit('above the sink''s TMDS rate');
  if (Mode.Hdisplay > 3840) and not Port^.Device^.Enable4096 then
    Exit('wider than 3840 and the core clock cannot reach 600 MHz');
end;

procedure AddMode(Port: PVc4Port; const Mode: TDrmModeModeinfo; var Modes: array of TDrmModeModeinfo;
  var Count: LongInt);
var
  Index: LongInt;
begin
  if (Count > High(Modes)) or (Mode.Clock = 0) or (ModeProblem(Port, Mode) <> nil) then
    Exit;
  for Index := 0 to Count - 1 do
    if (Modes[Index].Hdisplay = Mode.Hdisplay) and (Modes[Index].Vdisplay = Mode.Vdisplay) and
       (Modes[Index].Clock = Mode.Clock) and (Modes[Index].Flags = Mode.Flags) then
      Exit;
  Modes[Count] := Mode;
  Inc(Count);
end;

{ The EDID's modes: its detailed timings (the first preferred), the CTA
  extension's video codes, then its established and standard sizes;
  1024x768 when it lists nothing usable. }
function PortModes(Port: PVc4Port; out Modes: array of TDrmModeModeinfo): LongInt;
var
  Descriptor: LongInt;
  Timing: TEdidDetailedTiming;
  Entry: TCeaModeEntry;
  List: TDisplayModeList;
  Limits: TDisplayModeLimits;
  Index: LongInt;
begin
  Result := 0;
  if Port^.HasEdid then
  begin
    for Descriptor := 0 to 3 do
      if ReadEdidDetailedTiming(@Port^.Edid[0], Descriptor, Timing) and not Timing.Interlaced then
        AddMode(Port, ModeOfTiming(Timing, Result = 0), Modes, Result);
    for Index := 0 to Port^.Sink.VicCount - 1 do
      if CeaModeOfVic(Port^.Sink.Vics[Index], Entry) then
        AddMode(Port, ModeOfCeaEntry(Entry), Modes, Result);
    ZeroMemory(@Limits, SizeOf(Limits));
    Limits.MaximumWidth := MaximumSize;
    Limits.MaximumHeight := MaximumSize;
    Limits.FramebufferBytes := QWord(MaximumSize) * MaximumSize * 4;
    BeginModeList(List, Limits);
    AddEdidModes(@Port^.Edid[0], List);
    for Index := 0 to List.Count - 1 do
      AddMode(Port, MakeKmsMode(List.Modes[Index].Width, List.Modes[Index].Height, 60, False), Modes, Result);
  end;
  if Result = 0 then
    AddMode(Port, MakeKmsMode(1024, 768, 60, True), Modes, Result);
end;

{ --- The sink --------------------------------------------------------------- }

function ReadEdidBlock(Context: Pointer; Block: LongWord; Data: PByte): Boolean;
begin
  Result := ReadDdcEdidBlock(PVc4Port(Context)^.Bus, Block, Data, EdidBlockBytes) = 0;
end;

{ vc4_hdmi_connector_detect_ctx and get_modes: the hotplug state, then
  the EDID over DDC. }
procedure ProbeSink(Port: PVc4Port);
begin
  Port^.Connected := HdmiSinkPresent(Port^.Hdmi);
  Port^.HasEdid := False;
  Port^.EdidBlocks := 0;
  ZeroMemory(@Port^.Sink, SizeOf(Port^.Sink));
  if not Port^.Connected or not Port^.HasBus then
    Exit;
  if not ReadEdidBlock(Port, 0, @Port^.Edid[0]) or not EdidBlockValid(@Port^.Edid[0], True) then
  begin
    SayPort(Port, 'a sink is there but its EDID did not read over DDC: 1024x768 offered');
    Exit;
  end;
  Port^.HasEdid := True;
  Port^.EdidBlocks := 1;
  if not ReadEdidExtensions(@ReadEdidBlock, Port, @Port^.Edid[0], Port^.EdidBlocks) then
    Port^.EdidBlocks := 1;
  if Port^.EdidBlocks * EdidBlockBytes > MaximumEdidBytes then
    Port^.EdidBlocks := MaximumEdidBytes div EdidBlockBytes;
  ParseCtaExtensions(@Port^.Edid[0], Port^.EdidBlocks, Port^.Sink);
end;

procedure SaySink(Port: PVc4Port; Modes: LongInt; const First: TDrmModeModeinfo);
begin
  BeginPortLine(Port);
  if not Port^.Connected then
  begin
    DebugWriteLine('no sink (HOTPLUG says none)');
    DebugEndMessage;
    Exit;
  end;
  DebugWrite('sink connected, ');
  if Port^.HasEdid then
  begin
    DebugWriteDecimal(Port^.EdidBlocks);
    DebugWrite(' EDID block(s), ');
    if Port^.Sink.IsHdmi then
      DebugWrite('HDMI')
    else
      DebugWrite('DVI');
    if Port^.Sink.ScdcSupported and Port^.Sink.ScramblingSupported then
      DebugWrite(' with SCDC scrambling');
    if Port^.Sink.HasAudio then
      DebugWrite(', audio');
  end
  else
    DebugWrite('no EDID');
  DebugWrite('; ');
  DebugWriteDecimal(Modes);
  DebugWrite(' modes, first ');
  DebugWriteDecimal(First.Hdisplay);
  DebugWrite('x');
  DebugWriteDecimal(First.Vdisplay);
  DebugWrite(' at ');
  DebugWriteDecimal(First.Clock);
  DebugWriteLine(' kHz');
  DebugEndMessage;
end;

{ The connector's status and modes (the device's Lock held). }
procedure PublishSink(Port: PVc4Port);
var
  Modes: array[0..MaximumConnectorModes - 1] of TDrmModeModeinfo;
  Count: LongInt;
  Size: TEdidSize;
  Width: LongWord;
  Height: LongWord;
  Edid: PByte;
  Status: LongWord;
begin
  Count := PortModes(Port, Modes);
  Width := 0;
  Height := 0;
  Edid := nil;
  if Port^.HasEdid then
  begin
    Edid := @Port^.Edid[0];
    if ParseEdid(Edid, Size) then
    begin
      Width := Size.WidthMillimetres;
      Height := Size.HeightMillimetres;
    end;
  end;
  if Port^.Connected then
    Status := DrmConnectionConnected
  else
    Status := DrmConnectionDisconnected;
  SetKmsConnectorModes(@Port^.Device^.Graphics, Port^.Connector, Status, Modes[0..Count - 1], Width, Height, Edid,
    LongWord(Port^.EdidBlocks) * EdidBlockBytes);
  if not Port^.Connected then
    Port^.Device^.Graphics.Kms.Connectors[Port^.Connector].ModeCount := 0;
  SaySink(Port, Count, Modes[0]);
end;

{ --- The HDMI mode of a commit ------------------------------------------------- }

procedure ModeOfCrtc(Port: PVc4Port; const Mode: TDrmModeModeinfo; out HdmiMode: TVc4HdmiMode);
var
  Info: TDrmModeModeinfo;
begin
  Info := Mode;
  TimingsOfMode(Info, HdmiMode.Timings);
  HdmiMode.TmdsHertz := TmdsHertzOf(Mode);
  HdmiMode.BitsPerComponent := 8;
  HdmiMode.IsHdmi := Port^.HasEdid and Port^.Sink.IsHdmi;
  { hdmi_is_limited_range with Broadcast RGB "Automatic". }
  HdmiMode.LimitedRange := HdmiMode.IsHdmi and (HdmiDefaultRgbQuantization(Mode) = HdmiQuantizationLimited);
  HdmiMode.SupportsScrambling := Port^.Sink.ScdcSupported and Port^.Sink.ScramblingSupported;
end;

{ drm_atomic_helper_connector_hdmi_update_infoframes: AVI, SPD
  ("Broadcom", "Videocore", as vc4_hdmi_connector_init names it), and
  the HDMI vendor infoframe when the sink has one. }
function BuildPackets(Port: PVc4Port; const Mode: TDrmModeModeinfo; const HdmiMode: TVc4HdmiMode;
  out Packets: array of THdmiPacket): LongInt;
var
  Avi: THdmiAviInfoframe;
  Vendor: THdmiVendorInfoframe;
  Bytes: THdmiFrameBytes;
  Length: LongInt;

  procedure Add(Kind: Byte);
  begin
    if (Length <= 0) or (Result > High(Packets)) or (Length > HdmiPacketStride) then
      Exit;
    Packets[Result].Kind := Kind;
    Packets[Result].Length := LongWord(Length);
    ZeroMemory(@Packets[Result].Bytes, SizeOf(Packets[Result].Bytes));
    CopyMemory(@Packets[Result].Bytes[0], @Bytes[0], Length);
    Inc(Result);
  end;

begin
  Result := 0;
  if not HdmiMode.IsHdmi then
    Exit;
  if BuildHdmiAviInfoframe(Mode, Port^.Sink, HdmiMode.LimitedRange, Avi) then
  begin
    Length := PackHdmiAviInfoframe(Avi, Bytes);
    Add(HdmiInfoframeAvi);
  end;
  Length := PackHdmiSpdInfoframe('Broadcom', 'Videocore', HdmiSpdSourcePc, Bytes);
  Add(HdmiInfoframeSpd);
  if Port^.Sink.HasHdmiInfoframe and BuildHdmiVendorInfoframe(Mode, Port^.Sink, Vendor) then
  begin
    Length := PackHdmiVendorInfoframe(Vendor, Bytes);
    Add(HdmiInfoframeVendor);
  end;
end;

{ --- Planes and lists ------------------------------------------------------------- }

function PortOfCrtc(Vc4: PVc4Device; Crtc: LongInt): PVc4Port;
var
  Index: LongInt;
begin
  for Index := 0 to PortCount - 1 do
    if (Vc4^.Ports[Index].Crtc >= 0) and (Vc4^.Ports[Index].Crtc = Crtc) then
      Exit(@Vc4^.Ports[Index]);
  Result := nil;
end;

{ The plane's setting from the KMS state (Linux's defaults for alpha
  and blending: opaque, premultiplied). nil, or why it cannot be shown. }
function SettingOf(const Plane: TKmsPlaneState; out Setting: TVc4PlaneSetting): PChar;
var
  Framebuffer: PKmsFramebuffer;
  Buffer: PGraphicsBufferObject;
begin
  Result := nil;
  ZeroMemory(@Setting, SizeOf(Setting));
  Setting.Alpha := AlphaOpaque;
  Setting.BlendMode := BlendPremultiplied;
  Setting.Rotation := Plane.Rotation;
  if (Plane.Framebuffer.Id = 0) or (Plane.Crtc < 0) or (Plane.Framebuffer.Framebuffer = nil) then
    Exit;
  Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
  Buffer := Framebuffer^.Buffers[0];
  if Buffer = nil then
    Exit('the framebuffer has no buffer');
  if (Buffer^.Flags and BufferContiguous) = 0 then
    Exit('the framebuffer''s buffer is not physically contiguous (the HVS reads one run)');
  Setting.Enabled := True;
  Setting.Format := Framebuffer^.PixelFormat;
  Setting.FramebufferWidth := Framebuffer^.Width;
  Setting.FramebufferHeight := Framebuffer^.Height;
  Setting.Pitch := Framebuffer^.Pitches[0];
  Setting.Offset := Framebuffer^.Offsets[0];
  Setting.Address := Buffer^.ContiguousMemory.DeviceAddress;
  Setting.SourceX := Plane.SourceX;
  Setting.SourceY := Plane.SourceY;
  Setting.SourceWidth := Plane.SourceWidth;
  Setting.SourceHeight := Plane.SourceHeight;
  Setting.CrtcX := Plane.CrtcX;
  Setting.CrtcY := Plane.CrtcY;
  Setting.CrtcWidth := Plane.CrtcWidth;
  Setting.CrtcHeight := Plane.CrtcHeight;
end;

function CrtcOf(const Crtc: TKmsCrtcState): TVc4PlaneCrtc;
begin
  Result.Enabled := Crtc.Enable and Crtc.Active;
  Result.Width := Crtc.Mode.Hdisplay;
  Result.Height := Crtc.Mode.Vdisplay;
  Result.Refresh := ModeRefresh(Crtc.Mode.Clock, Crtc.Mode.Htotal, Crtc.Mode.Vtotal, Crtc.Mode.Flags,
    Crtc.Mode.Vscan);
end;

type
  TCommitWork = record
    States: array[0..MaximumKmsPlanes - 1] of TVc4PlaneState;
    ListNodes: array[0..PortCount - 1] of LongInt;
    { Planes and CRTCs the commit does not touch keep their states and
      lists (the hardware reads them until a commit of theirs shows). }
    KeptPlanes: array[0..MaximumKmsPlanes - 1] of Boolean;
    KeptLists: array[0..PortCount - 1] of Boolean;
    Refusal: PChar;
    RefusedPlane: LongInt;
  end;
  PCommitWork = ^TCommitWork;

procedure DropWork(Vc4: PVc4Device; var Work: TCommitWork);
var
  Index: LongInt;
begin
  for Index := 0 to Vc4^.PlaneCount - 1 do
    if not Work.KeptPlanes[Index] then
      DestroyPlaneState(Vc4^.Allocators, Work.States[Index]);
  for Index := 0 to PortCount - 1 do
    if not Work.KeptLists[Index] and (Work.ListNodes[Index] <> 0) then
      RemoveHvsArea(Vc4^.Allocators.ListArea, Work.ListNodes[Index]);
end;

{ The planes in the CRTC's list, by zpos (ties by the plane's default,
  as drm_atomic_normalize_zpos breaks them by plane id). }
function OrderedPlanes(Vc4: PVc4Device; var Work: TCommitWork; const State: TKmsState; Crtc: LongInt;
  out Planes: array of PVc4PlaneState): LongInt;
var
  Index: LongInt;
  Inner: LongInt;
  Keys: array[0..MaximumKmsPlanes - 1] of QWord;
  Key: QWord;
  Plane: PVc4PlaneState;
begin
  Result := 0;
  ZeroMemory(@Keys, SizeOf(Keys));
  for Index := 0 to High(Planes) do
    Planes[Index] := nil;
  for Index := 0 to Vc4^.PlaneCount - 1 do
    if Work.States[Index].Setting.Enabled and (State.Planes[Index].Crtc = Crtc) then
    begin
      Key := (QWord(State.Planes[Index].Zpos) shl 16) or Vc4^.PlaneDefaultZpos[Index];
      Inner := Result;
      while (Inner > 0) and (Keys[Inner - 1] > Key) do
      begin
        Keys[Inner] := Keys[Inner - 1];
        Planes[Inner] := Planes[Inner - 1];
        Dec(Inner);
      end;
      Plane := @Work.States[Index];
      Keys[Inner] := Key;
      Planes[Inner] := Plane;
      Inc(Result);
    end;
end;

{ vc4_hvs_atomic_check's count: the words of the CRTC's planes. }
function ListWordsOnCrtc(Vc4: PVc4Device; const Work: TCommitWork; const State: TKmsState; Crtc: LongInt): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Vc4^.PlaneCount - 1 do
    if Work.States[Index].Setting.Enabled and (State.Planes[Index].Crtc = Crtc) then
      Inc(Result, Work.States[Index].Count);
end;

{ vc4_plane_atomic_check for every plane and vc4_hvs_atomic_check for
  every CRTC: 0, or an error with Work.Refusal saying why. }
function CheckCommit(Vc4: PVc4Device; const Previous, State: TKmsState; Crtcs: LongWord;
  var Work: TCommitWork): LongInt;
var
  Index: LongInt;
  Port: PVc4Port;
  Crtc: TVc4PlaneCrtc;
  Words: LongWord;
  Refusal: PChar;

  function Touched(CrtcIndex: LongInt): Boolean;
  begin
    Result := (CrtcIndex >= 0) and (CrtcIndex < 32) and ((Crtcs and (LongWord(1) shl CrtcIndex)) <> 0);
  end;

begin
  Result := ErrorNone;
  Work.Refusal := nil;
  Work.RefusedPlane := -1;
  for Index := 0 to PortCount - 1 do
  begin
    Work.ListNodes[Index] := Vc4^.Ports[Index].ListNode;
    Work.KeptLists[Index] := not Touched(Vc4^.Ports[Index].Crtc);
  end;
  for Index := 0 to Vc4^.PlaneCount - 1 do
  begin
    Work.KeptPlanes[Index] := not State.Planes[Index].Changed and not Touched(State.Planes[Index].Crtc) and
      not Touched(Previous.Planes[Index].Crtc);
    if Work.KeptPlanes[Index] then
      Work.States[Index] := Vc4^.Planes[Index]
    else
      DuplicatePlaneState(Vc4^.Allocators, Vc4^.Planes[Index], Work.States[Index]);
  end;
  for Index := 0 to PortCount - 1 do
    if not Work.KeptLists[Index] then
      Work.ListNodes[Index] := 0;
  for Index := 0 to Vc4^.PlaneCount - 1 do
  begin
    if Work.KeptPlanes[Index] then
      Continue;
    Refusal := SettingOf(State.Planes[Index], Work.States[Index].Setting);
    Port := PortOfCrtc(Vc4, State.Planes[Index].Crtc);
    if (Refusal = nil) and Work.States[Index].Setting.Enabled and (Port = nil) then
      Refusal := 'on no CRTC of this device';
    if Refusal <> nil then
    begin
      Work.Refusal := Refusal;
      Work.RefusedPlane := Index;
      Exit(ErrorInvalidArgument);
    end;
    if Port <> nil then
      Crtc := CrtcOf(State.Crtcs[Port^.Crtc])
    else
      ZeroMemory(@Crtc, SizeOf(Crtc));
    if CheckPlane(Vc4^.Allocators, Work.States[Index], Vc4^.Planes[Index].Setting.Enabled, Crtc) <> 0 then
    begin
      Work.Refusal := Work.States[Index].Refusal;
      if Work.Refusal = nil then
        Work.Refusal := 'refused by vc4_plane_atomic_check';
      Work.RefusedPlane := Index;
      Exit(ErrorInvalidArgument);
    end;
  end;
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if Work.KeptLists[Index] or (Port^.Crtc < 0) or
       not (State.Crtcs[Port^.Crtc].Enable and State.Crtcs[Port^.Crtc].Active) then
      Continue;
    if ModeProblem(Port, State.Crtcs[Port^.Crtc].Mode) <> nil then
    begin
      Work.Refusal := ModeProblem(Port, State.Crtcs[Port^.Crtc].Mode);
      Exit(ErrorInvalidArgument);
    end;
    Words := 1 + ListWordsOnCrtc(Vc4, Work, State, Port^.Crtc);
    if AllocateCrtcList(Vc4^.Allocators, Words, Work.ListNodes[Index]) <> 0 then
    begin
      Work.ListNodes[Index] := 0;
      Work.Refusal := 'no room for the CRTC''s display list in the HVS''s list memory';
      Exit(ErrorOutOfMemory);
    end;
  end;
end;

procedure SayRefusal(Vc4: PVc4Device; const Work: TCommitWork);
begin
  DebugBeginMessage;
  DebugWriteTag('vc4');
  DebugWrite('commit refused');
  if Work.RefusedPlane >= 0 then
  begin
    DebugWrite(' (plane ');
    DebugWriteDecimal(Work.RefusedPlane);
    DebugWrite(')');
  end;
  DebugWrite(': ');
  if Work.Refusal <> nil then
    DebugWriteLine(Work.Refusal)
  else
    DebugWriteLine('no reason given');
  DebugEndMessage;
end;

function AtomicCheck(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Vc4: PVc4Device;
  Work: PCommitWork;
begin
  Vc4 := PVc4Device(Device^.Context);
  Work := AllocateZeroedKernelMemory(SizeOf(TCommitWork));
  if Work = nil then
    Exit(ErrorOutOfMemory);
  Result := CheckCommit(Vc4, Commit^.Previous, Commit^.State, Commit^.Crtcs, Work^);
  if Result <> ErrorNone then
    SayRefusal(Vc4, Work^);
  DropWork(Vc4, Work^);
  FreeKernelMemory(Work);
end;

{ --- Lighting and darkening a port ------------------------------------------------ }

procedure SayModeset(Port: PVc4Port; const Mode: TDrmModeModeinfo; Done: Boolean);
begin
  BeginPortLine(Port);
  DebugWrite('mode set ');
  DebugWriteDecimal(Mode.Hdisplay);
  DebugWrite('x');
  DebugWriteDecimal(Mode.Vdisplay);
  DebugWrite(' at ');
  DebugWriteDecimal(Mode.Clock);
  DebugWrite(' kHz, ');
  if Port^.Mode.IsHdmi then
    DebugWrite('HDMI')
  else
    DebugWrite('DVI');
  if Port^.Mode.LimitedRange then
    DebugWrite(' limited range');
  if Port^.Scrambling then
    DebugWrite(', scrambled');
  DebugWrite(' (list at word ');
  DebugWriteDecimal(Port^.ListStart);
  DebugWrite(')');
  if not Done then
  begin
    DebugWrite('; FAILED: a clock refused or the scheduler did not follow,');
    WriteHexWord(' SCHEDULER_CONTROL', ReadHdmiRegister(Port, HdmiSchedulerControl));
    WriteHexWord(' VID_CTL', ReadHdmiRegister(Port, HdmiVideoControl(Port^.Index)));
    WriteHexWord(' PV_CONTROL', ReadBlock(Port^.PixelValve.Address, PixelValveControl));
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function ResumePort(Port: PVc4Port): Boolean;
begin
  Result := True;
  if Port^.Resumed then
    Exit;
  Result := ResumeHdmi(Port^.Hdmi, Port^.Services);
  Port^.Resumed := Result;
  if not Result then
    SayPort(Port, 'the HDMI state machine clock did not come on (vc4_hdmi_runtime_resume failed)');
end;

procedure SuspendPort(Port: PVc4Port);
begin
  if not Port^.Resumed then
    Exit;
  SuspendHdmi(Port^.Hdmi, Port^.Services);
  Port^.Resumed := False;
end;

{ vc4_crtc_disable and the port's runtime suspend. }
procedure DarkenPort(Port: PVc4Port);
var
  Vc4: PVc4Device;
begin
  Vc4 := Port^.Device;
  NotifyDisplayLinkChanged(Port^.HdmiNode, False);
  DisableCrtcOutput(Vc4^.HvsAccess, Port^.PixelValveAccess, Port^.Hdmi, Vc4^.SteppingD, Port^.Index, Port^.Index,
    Port^.Scrambling, Port^.Services);
  Port^.Lit := False;
  SuspendPort(Port);
  SayPort(Port, 'dark');
end;

{ vc4_crtc_atomic_enable with the list at ListStart. }
procedure LightPort(Port: PVc4Port; const Mode: TDrmModeModeinfo);
var
  Vc4: PVc4Device;
  Packets: array[0..3] of THdmiPacket;
  Count: LongInt;
  Done: Boolean;
begin
  Vc4 := Port^.Device;
  if not ResumePort(Port) then
    Exit;
  ModeOfCrtc(Port, Mode, Port^.Mode);
  Count := BuildPackets(Port, Mode, Port^.Mode, Packets);
  Done := EnableCrtcOutput(Vc4^.HvsAccess, Port^.PixelValveAccess, Port^.Hdmi, Vc4^.SteppingD, Port^.Index,
    Port^.ListStart, Port^.Index, Port^.Mode, Packets[0..Count - 1], Port^.Services, Port^.Scrambling);
  Port^.Lit := True;
  SayModeset(Port, Mode, Done);
  NotifyDisplayLinkChanged(Port^.HdmiNode, True);
end;

{ vc6_hvs_pv_muxing_commit: HVS channel 1 feeds HDMI1. }
procedure MuxChannelOne(Vc4: PVc4Device);
begin
  WritePlainRegister(Vc4^.Hvs.Address, HvsControl, ReadPlainRegister(Vc4^.Hvs.Address, HvsControl) and
    not HvsControlDsp1TargetMask);
end;

{ vc4_atomic_commit_tail for gen 6. }
function AtomicCommit(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Vc4: PVc4Device;
  Work: PCommitWork;
  Index: LongInt;
  Port: PVc4Port;
  Active: Boolean;
  Modeset: array[0..PortCount - 1] of Boolean;
  Planes: array[0..MaximumKmsPlanes - 1] of PVc4PlaneState;
  Count: LongInt;
begin
  Vc4 := PVc4Device(Device^.Context);
  Work := AllocateZeroedKernelMemory(SizeOf(TCommitWork));
  if Work = nil then
    Exit(ErrorOutOfMemory);
  Result := CheckCommit(Vc4, Commit^.Previous, Commit^.State, Commit^.Crtcs, Work^);
  if Result <> ErrorNone then
  begin
    SayRefusal(Vc4, Work^);
    DropWork(Vc4, Work^);
    FreeKernelMemory(Work);
    Exit;
  end;
  { The modeset disables. }
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    Modeset[Index] := False;
    if Port^.Crtc < 0 then
      Continue;
    Active := Commit^.State.Crtcs[Port^.Crtc].Enable and Commit^.State.Crtcs[Port^.Crtc].Active;
    Modeset[Index] := CrtcNeedsModeset(Device^.Kms.Description, Commit^.Previous, Commit^.State, Port^.Crtc) or
      (Active <> Port^.Lit);
    if Port^.Lit and (Modeset[Index] or not Active) then
      DarkenPort(Port);
  end;
  { The muxing, then each CRTC's list (vc4_hvs_atomic_flush), then the
    enables. }
  if (Vc4^.Ports[1].Crtc >= 0) and Modeset[1] and Commit^.State.Crtcs[Vc4^.Ports[1].Crtc].Active then
    MuxChannelOne(Vc4);
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if Work^.KeptLists[Index] or (Work^.ListNodes[Index] = 0) then
      Continue;
    Count := OrderedPlanes(Vc4, Work^, Commit^.State, Port^.Crtc, Planes);
    Port^.ListStart := LongWord(HvsAreaStart(Vc4^.Allocators.ListArea, Work^.ListNodes[Index]));
    { vc4_hvs_atomic_flush installs it when the CRTC was and is active. }
    FlushCrtcList(Vc4^.HvsAccess, Vc4^.ListAccess, Vc4^.SteppingD, Port^.Index, Port^.ListStart, Planes[0..Count - 1],
      Commit^.Previous.Crtcs[Port^.Crtc].Enable and Commit^.Previous.Crtcs[Port^.Crtc].Active);
  end;
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if not Work^.KeptLists[Index] and (Work^.ListNodes[Index] <> 0) and not Port^.Lit then
      LightPort(Port, Commit^.State.Crtcs[Port^.Crtc].Mode);
  end;
  { The new states are the device's; the old ones and their lists go. }
  for Index := 0 to Vc4^.PlaneCount - 1 do
    if not Work^.KeptPlanes[Index] then
    begin
      DestroyPlaneState(Vc4^.Allocators, Vc4^.Planes[Index]);
      Vc4^.Planes[Index] := Work^.States[Index];
    end;
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if Work^.KeptLists[Index] then
      Continue;
    if Port^.ListNode <> 0 then
      RemoveHvsArea(Vc4^.Allocators.ListArea, Port^.ListNode);
    Port^.ListNode := Work^.ListNodes[Index];
  end;
  FreeKernelMemory(Work);
end;

{ --- Buffers ------------------------------------------------------------------------- }

{ A contiguous buffer was zeroed through the caches: cleaned before the
  HVS reads it. }
function CreateBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject): LongInt;
begin
  if (Buffer^.Flags and BufferContiguous) <> 0 then
    PrepareDmaToDevice(Device^.Dma, Buffer^.ContiguousMemory.Address, Buffer^.Size);
  Result := ErrorNone;
end;

{ Programs map scanout buffers write-combined: nothing of theirs stays
  in the caches where the HVS cannot see it. }
function MapBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject; Kind: LongWord; Inside, Length: QWord;
  out Physical: QWord; out Pages: Pointer; out WriteCombining, Uncached: Boolean): LongInt;
begin
  Physical := 0;
  Pages := nil;
  WriteCombining := False;
  Uncached := False;
  if (Buffer^.Flags and BufferContiguous) <> 0 then
  begin
    Physical := Buffer^.ContiguousMemory.Physical + Inside;
    WriteCombining := True;
  end
  else
    Pages := @Buffer^.Pages[Inside shr PageShift];
  Result := ErrorNone;
end;

{ The kernel's draws (the console's) cleaned from the caches, the
  damaged lines only. }
function DirtyFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer; Clips: PDrmModeRect;
  ClipCount: LongWord): LongInt;
var
  Buffer: PGraphicsBufferObject;
  Index: LongInt;
  First: QWord;
  Last: QWord;
  Start: QWord;
  Finish: QWord;
begin
  Result := ErrorNone;
  Buffer := Framebuffer^.Buffers[0];
  if (Buffer = nil) or ((Buffer^.Flags and BufferContiguous) = 0) then
    Exit;
  if (Clips = nil) or (ClipCount = 0) then
  begin
    PrepareDmaToDevice(Device^.Dma, Buffer^.ContiguousMemory.Address, Buffer^.Size);
    Exit;
  end;
  for Index := 0 to LongInt(ClipCount) - 1 do
  begin
    if Clips[Index].Y2 <= Clips[Index].Y1 then
      Continue;
    First := QWord(Clips[Index].Y1);
    Last := QWord(Clips[Index].Y2);
    Start := Framebuffer^.Offsets[0] + First * Framebuffer^.Pitches[0];
    Finish := Framebuffer^.Offsets[0] + Last * Framebuffer^.Pitches[0];
    if Start >= Buffer^.Size then
      Continue;
    if Finish > Buffer^.Size then
      Finish := Buffer^.Size;
    PrepareDmaToDevice(Device^.Dma, Buffer^.ContiguousMemory.Address + Start, Finish - Start);
  end;
end;

{ --- The hotplug and scrambling thread -------------------------------------------- }

{ vc4_hdmi_scrambling_wq: the sink lost its scrambling (it was unplugged
  and plugged, or reset): turned on again. }
procedure KeepScrambling(Port: PVc4Port);
begin
  if not Port^.Lit or not Port^.Scrambling or not Port^.HasBus then
    Exit;
  if ScdcScramblingActive(Port^.Bus) then
    Exit;
  PortScdc(Port, True, True);
  PortScdc(Port, False, True);
  WriteHdmiRegister(Port, HdmiScramblerControl, ReadHdmiRegister(Port, HdmiScramblerControl) or HdmiScramblerEnable);
  SayPort(Port, 'the sink had stopped scrambling: SCDC told again');
end;

procedure RunHotplugThread(Context: Pointer);
var
  Vc4: PVc4Device;
  Index: LongInt;
  Port: PVc4Port;
begin
  Vc4 := PVc4Device(Context);
  repeat
    WaitForEventWithOptions(Vc4^.Wakeup, HotplugPollMilliseconds, False);
    if Vc4^.Stopping then
      Break;
    for Index := 0 to PortCount - 1 do
    begin
      Port := @Vc4^.Ports[Index];
      if Port^.Crtc < 0 then
        Continue;
      AcquireMutex(Vc4^.Graphics.Lock);
      if HdmiSinkPresent(Port^.Hdmi) <> Port^.Connected then
      begin
        ProbeSink(Port);
        PublishSink(Port);
      end;
      KeepScrambling(Port);
      ReleaseMutex(Vc4^.Graphics.Lock);
    end;
  until Vc4^.Stopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Vc4^.ThreadEnded);
end;

{ --- Finding the hardware ------------------------------------------------------------- }

function FindPort(Vc4: PVc4Device; Index: LongWord): Boolean;
var
  Port: PVc4Port;
  Block: LongWord;
  Position: LongInt;
  Provider: LongInt;
  Cell: LongWord;
  Hertz: LongWord;
  Access: TBscAccess;
begin
  Result := False;
  Port := @Vc4^.Ports[Index];
  Port^.Device := Vc4;
  Port^.Index := Index;
  Port^.Crtc := -1;
  Port^.AudioGate := -1;
  Port^.DdcNode := NoNode;
  Port^.HdmiNode := FindCompatibleNode(SystemDeviceTree^, NoNode, PortCompatibles[Index]);
  Port^.PixelValveNode := FindCompatibleNode(SystemDeviceTree^, NoNode, PixelValveCompatibles[Index]);
  if (Port^.HdmiNode = NoNode) or (Port^.PixelValveNode = NoNode) then
  begin
    SayPort(Port, 'no enabled HDMI or pixel valve node in the tree: the port is not used');
    Exit;
  end;
  for Block := HdmiBlockCore to HdmiBlockRm do
  begin
    Position := StringIndex(Port^.HdmiNode, 'reg-names', BlockNames[Block]);
    if (Position < 0) or not MapRegisters(Port^.HdmiNode, LongWord(Position), Port^.Blocks[Block]) then
    begin
      BeginPortLine(Port);
      DebugWrite('no register block "');
      DebugWrite(BlockNames[Block]);
      DebugWriteLine('" in the node (reg-names), or it could not be mapped: the port is not used');
      DebugEndMessage;
      Exit;
    end;
  end;
  if not MapRegisters(Port^.PixelValveNode, 0, Port^.PixelValve) then
  begin
    SayPort(Port, 'the pixel valve''s registers could not be mapped: the port is not used');
    Exit;
  end;
  Port^.Hdmi.Context := Port;
  Port^.Hdmi.Read := @ReadHdmiRegister;
  Port^.Hdmi.Write := @WriteHdmiRegister;
  Port^.PixelValveAccess := PlainAccess(Port^.PixelValve.Address);
  Port^.Services.Context := Port;
  Port^.Services.Clock := @PortClock;
  Port^.Services.Scdc := @PortScdc;
  Port^.Services.Delay := @PortDelay;
  Port^.Services.Reset := @PortReset;
  Port^.HsmClock := FirmwareClockOf(Port^.HdmiNode, 'hdmi', FirmwareClockHdmiStateMachine);
  Port^.BvbClock := FirmwareClockOf(Port^.HdmiNode, 'bvb', FirmwareClockPixelBvb);
  { The DVP: the reset line's and the audio clock gate's provider. }
  if PhandleEntry(Port^.HdmiNode, 'resets', '#reset-cells', 0, Provider, Cell) and
     NodeIsCompatible(SystemDeviceTree^, Provider, 'brcm,brcm2711-dvp') and
     NodeRegisterPhysical(SystemDeviceTree^, Provider, 0, Port^.Dvp.Physical, Port^.Dvp.Size) then
  begin
    Port^.Dvp.Size := DvpBlockBytes;
    Port^.Dvp.Address := PByte(MapDeviceMemory(Port^.Dvp.Physical, Port^.Dvp.Size));
    { reset-simple with no reset_us: Linux's reset_control_reset does
      nothing, so a line the firmware holds stays held; told, as the port
      then shows nothing. }
    if (Port^.Dvp.Address <> nil) and (Cell < 32) and
       ((ReadBlock(Port^.Dvp.Address, DvpSoftwareInit) and (LongWord(1) shl Cell)) <> 0) then
    begin
      BeginPortLine(Port);
      WriteHexWord('its DVP reset line is held (SW_INIT', ReadBlock(Port^.Dvp.Address, DvpSoftwareInit));
      DebugWriteLine('): Linux leaves it so too, the port may stay dark');
      DebugEndMessage;
    end;
    Position := StringIndex(Port^.HdmiNode, 'clock-names', 'audio');
    if (Position >= 0) and PhandleEntry(Port^.HdmiNode, 'clocks', '#clock-cells', LongWord(Position), Provider,
       Cell) and NodeIsCompatible(SystemDeviceTree^, Provider, 'brcm,brcm2711-dvp') then
      Port^.AudioGate := LongInt(Cell);
  end;
  { The DDC bus. }
  if PhandleEntry(Port^.HdmiNode, 'ddc', nil, 0, Provider, Cell) and
     NodeIsCompatible(SystemDeviceTree^, Provider, 'brcm,brcmstb-i2c') and MapRegisters(Provider, 0, Port^.Ddc) then
  begin
    Port^.DdcNode := Provider;
    if not ReadCellProperty(SystemDeviceTree^, Provider, 'clock-frequency', Hertz) then
      Hertz := BscDefaultHertz;
    Access.Context := Port^.Ddc.Address;
    Access.Read := @BscRead;
    Access.Write := @BscWrite;
    Access.Milliseconds := @BscMilliseconds;
    InitializeBscBus(Port^.Bus, Access, Hertz, 4);
    Port^.HasBus := True;
    if not Port^.Bus.SpeedSet then
    begin
      BeginPortLine(Port);
      DebugWrite('DDC: ');
      DebugWriteDecimal(Hertz);
      DebugWrite(' Hz is not one of the controller''s speeds: left at ');
      DebugWriteDecimal(Port^.Bus.LeftHertz);
      DebugWriteLine(' Hz');
      DebugEndMessage;
    end;
  end
  else
    SayPort(Port, 'no brcm,brcmstb-i2c "ddc" bus: no EDID, 1024x768 offered when a sink is there');
  { vc4_hdmi_bind: a port above HDMI 1.4's rate starts as scrambling, so
    the first power-down turns the sink's scrambling off. }
  Port^.Scrambling := True;
  Result := True;
end;

{ The firmware's display lists and the IOMMU in front of the HVS
  ("iommus" in the tree): logged; translation the firmware left on with
  no bypass is bypassed, so the HVS reads physical addresses. }
procedure CheckIommu(Vc4: PVc4Device);
var
  Provider: LongInt;
  Cell: LongWord;
  Block: TVc4Block;
  Control: LongWord;
  Channel: LongWord;
begin
  DebugBeginMessage;
  DebugWriteTag('vc4');
  DebugWrite('firmware''s lists:');
  for Channel := 0 to 2 do
  begin
    DebugWrite(' ch');
    DebugWriteDecimal(Channel);
    WriteHexWord(' LPTRS', ReadPlainRegister(Vc4^.Hvs.Address, HvsChannelRegister(Vc4^.SteppingD, Channel,
      HvsListPointers(Vc4^.SteppingD))));
    WriteHexWord(' DL', ReadPlainRegister(Vc4^.Hvs.Address, HvsChannelRegister(Vc4^.SteppingD, Channel,
      HvsDisplayList(Vc4^.SteppingD))));
  end;
  DebugWriteLine('');
  DebugEndMessage;
  if not PhandleEntry(Vc4^.HvsNode, 'iommus', '#iommu-cells', 0, Provider, Cell) then
  begin
    Say('the HVS has no "iommus": it reads physical addresses');
    Exit;
  end;
  if not MapRegisters(Provider, 0, Block) then
  begin
    Say('the HVS''s IOMMU registers could not be mapped: left as the firmware set it');
    Exit;
  end;
  Control := ReadBlock(Block.Address, IommuControl);
  DebugBeginMessage;
  DebugWriteTag('vc4');
  DebugWrite('HVS IOMMU');
  WriteHexWord(' at', LongWord(Block.Physical));
  WriteHexWord(': CTRL', Control);
  WriteHexWord(' PT_PA_BASE', ReadBlock(Block.Address, IommuPageTable));
  WriteHexWord(' BYPASS_START', ReadBlock(Block.Address, IommuBypassStart));
  WriteHexWord(' BYPASS_END', ReadBlock(Block.Address, IommuBypassEnd));
  WriteHexWord(' DEBUG_INFO', ReadBlock(Block.Address, IommuDebugInfo));
  if (Control and IommuControlEnable) = 0 then
    DebugWriteLine(': off, physical addresses pass')
  else if (Control and IommuControlBypass) <> 0 then
    DebugWriteLine(': on, bypassed, physical addresses pass')
  else
    DebugWriteLine(': TRANSLATING (left on by the firmware): bypass turned on');
  DebugEndMessage;
  if ((Control and IommuControlEnable) <> 0) and ((Control and IommuControlBypass) = 0) then
    WriteBlock(Block.Address, IommuControl, Control or IommuControlBypass);
  UnmapBlock(Block);
end;

{ vc4_crtc_disable_at_boot: a pixel valve the firmware left running on
  its HDMI port is stopped as vc4_crtc_disable does it. }
procedure DisableAtBoot(Port: PVc4Port);
var
  Control: LongWord;
begin
  Control := ReadBlock(Port^.PixelValve.Address, PixelValveControl);
  if ((Control and PixelValveControlEnable) = 0) or
     ((ReadBlock(Port^.PixelValve.Address, PixelValveVerticalControl) and PixelValveVerticalVideoEnable) = 0) then
    Exit;
  if (Control and PixelValveControlClockSelectMask) shr PixelValveControlClockSelectShift <> 0 then
  begin
    BeginPortLine(Port);
    WriteHexWord('the firmware''s pixel valve runs with an encoder other than HDMI (PV_CONTROL', Control);
    DebugWriteLine('): left running');
    DebugEndMessage;
    Exit;
  end;
  { vc4_hdmi_bind: the firmware's clocks of a running port are taken. }
  PrepareFirmwareClock(Port^.HsmClock, False);
  PrepareFirmwareClock(Port^.BvbClock, False);
  if not ResumePort(Port) then
    Exit;
  Port^.Lit := True;
  DisableCrtcOutput(Port^.Device^.HvsAccess, Port^.PixelValveAccess, Port^.Hdmi, Port^.Device^.SteppingD,
    Port^.Index, Port^.Index, Port^.Scrambling, Port^.Services);
  Port^.Lit := False;
  SuspendPort(Port);
  BeginPortLine(Port);
  WriteHexWord('the firmware''s output stopped (PV_CONTROL was', Control);
  DebugWriteLine(')');
  DebugEndMessage;
end;

function FindHvs(Vc4: PVc4Device): Boolean;
var
  Version: LongWord;
  Words: LongWord;
begin
  Result := False;
  Vc4^.HvsNode := FindCompatibleNode(SystemDeviceTree^, NoNode, 'brcm,bcm2712-hvs');
  if Vc4^.HvsNode = NoNode then
  begin
    Say('not started: no enabled brcm,bcm2712-hvs node (the vc4-kms-v3d-pi5 overlay enables it)');
    Exit;
  end;
  if not MapRegisters(Vc4^.HvsNode, 0, Vc4^.Hvs) or (Vc4^.Hvs.Size <= HvsDisplayListStart) then
  begin
    Say('not started: the HVS''s registers could not be mapped');
    Exit;
  end;
  Vc4^.HvsAccess := PlainAccess(Vc4^.Hvs.Address);
  Vc4^.ListAccess := PlainAccess(Vc4^.Hvs.Address + HvsDisplayListStart);
  Vc4^.SteppingD := NodeIsCompatible(SystemDeviceTree^, Vc4^.GpuNode, 'brcm,bcm2712d0-vc6');
  Version := ReadPlainRegister(Vc4^.Hvs.Address, HvsVersion) and HvsVersionMask;
  if Version = HvsVersionD0 then
    Vc4^.SteppingD := True;
  Vc4^.CoreClock := FirmwareClockOf(Vc4^.HvsNode, 'core', CoreClockFallback);
  Vc4^.DisplayClock := FirmwareClockOf(Vc4^.HvsNode, 'disp', DisplayClockFallback);
  { SCALER6_CXM_SIZE, no more than is mapped. }
  Words := ReadPlainRegister(Vc4^.Hvs.Address, HvsCxmSize);
  if (Words = 0) or (QWord(Words) * 4 > Vc4^.Hvs.Size - HvsDisplayListStart) then
    Words := LongWord((Vc4^.Hvs.Size - HvsDisplayListStart) div 4);
  if not InitializeVc4Hvs(Vc4^.Allocators, Vc4^.SteppingD, Words) then
  begin
    Say('not started: the HVS''s list memory is too small for the filter kernel');
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('vc4');
  DebugWrite('HVS');
  WriteHexWord(' at', LongWord(Vc4^.Hvs.Physical shr 8));
  DebugWrite('00, SCALER6_VERSION 0x');
  DebugWriteHex(Version, 2);
  if Vc4^.SteppingD then
    DebugWrite(' (D stepping)')
  else
    DebugWrite(' (C stepping)');
  DebugWrite(', list memory ');
  DebugWriteDecimal(Words);
  DebugWriteLine(' words');
  DebugEndMessage;
  Result := True;
end;

{ vc4_hvs_bind's clocks: core and disp prepared, the core's maximum
  telling whether HDMI 2.0 rates and 4096-wide modes can be offered. }
procedure TakeHvsClocks(Vc4: PVc4Device);
var
  Maximum: LongWord;
begin
  if not QueryMaximumClockRate(Vc4^.CoreClock, Maximum) then
    Maximum := 0;
  Vc4^.MaximumCoreHertz := Maximum;
  Vc4^.EnableHdmi20 := Maximum >= Hdmi20CoreHertz;
  Vc4^.Enable4096 := Maximum >= Hdmi4kCoreHertz;
  if not PrepareFirmwareClock(Vc4^.CoreClock, False) then
    Say('the firmware did not turn the core clock on (going on: it is critical, so it runs)');
  if not PrepareFirmwareClock(Vc4^.DisplayClock, False) then
    Say('the firmware did not turn the display clock on (going on)');
  DebugBeginMessage;
  DebugWriteTag('vc4');
  DebugWrite('core clock up to ');
  DebugWriteDecimal(Maximum div 1000000);
  DebugWrite(' MHz:');
  if Vc4^.EnableHdmi20 then
    DebugWrite(' HDMI 2.0 rates')
  else
    DebugWrite(' no HDMI 2.0 rates (needs 550 MHz)');
  if Vc4^.Enable4096 then
    DebugWriteLine(', 4096-wide modes')
  else
    DebugWriteLine(', no 4096-wide modes (needs 600 MHz)');
  DebugEndMessage;
end;

{ --- The device ------------------------------------------------------------------------ }

procedure AddPlane(Vc4: PVc4Device; Kind: TKmsPlaneKind; Crtcs: LongWord; DefaultZpos: LongWord; out Plane: LongInt);
begin
  Plane := AddKmsPlane(@Vc4^.Graphics, Kind, Crtcs, Formats, True);
  if Plane < 0 then
    Exit;
  ResetPlaneState(Vc4^.Planes[Plane]);
  Vc4^.PlaneDefaultZpos[Plane] := DefaultZpos;
  if Plane + 1 > Vc4^.PlaneCount then
    Vc4^.PlaneCount := Plane + 1;
end;

procedure DescribeDevice(Vc4: PVc4Device);
var
  Graphics: PGraphicsDevice;
begin
  Graphics := @Vc4^.Graphics;
  CopyText(@Graphics^.Name[0], 'vc4', GraphicsNameLength);
  Graphics^.DriverOptionName := GraphicsDriverVc4;
  CopyText(@Graphics^.Date[0], '20140616', GraphicsNameLength);
  CopyText(@Graphics^.Description[0], 'Broadcom VC4 graphics', GraphicsDescriptionLength);
  Graphics^.VersionMajor := 0;
  Graphics^.VersionMinor := 0;
  Graphics^.VersionPatchlevel := 0;
  Graphics^.Features := GraphicsFeatureModeset or GraphicsFeaturePrime or GraphicsFeatureAtomic;
  Graphics^.BusIdentity.Bus := DrmNodeBusPlatform;
  GetNodeDmaAttributes(Vc4^.Node, Graphics^.Dma);
  { vc4_hvs_bind: dma_set_mask_and_coherent(36 bits) for gen 6. }
  LimitDmaBusAddresses(Graphics^.Dma, QWord(1) shl 36);
  Graphics^.Operations := @Operations;
  Graphics^.Context := Vc4;
end;

procedure AddObjects(Vc4: PVc4Device);
var
  Index: LongInt;
  Port: PVc4Port;
  Crtcs: LongWord;
  Plane: LongInt;
begin
  Crtcs := 0;
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if Port^.HdmiNode = NoNode then
      Continue;
    if Port^.Blocks[HdmiBlockRm].Address = nil then
      Continue;
    Port^.Crtc := AddKmsCrtc(@Vc4^.Graphics);
    if Port^.Crtc < 0 then
      Continue;
    Crtcs := Crtcs or (LongWord(1) shl Port^.Crtc);
    AddPlane(Vc4, KmsPlanePrimary, LongWord(1) shl Port^.Crtc, 0, Port^.PrimaryPlane);
    Port^.Encoder := AddKmsEncoder(@Vc4^.Graphics, EncoderTypeTmds, LongWord(1) shl Port^.Crtc);
    Port^.Connector := AddKmsConnector(@Vc4^.Graphics, ConnectorTypeHdmiA, Port^.Encoder);
  end;
  for Index := 1 to OverlayPlaneCount do
    AddPlane(Vc4, KmsPlaneOverlay, Crtcs, LongWord(Index), Plane);
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if Port^.Crtc >= 0 then
      AddPlane(Vc4, KmsPlaneCursor, LongWord(1) shl Port^.Crtc, OverlayPlaneCount + 1, Port^.CursorPlane);
  end;
end;

procedure ConnectInterrupts(Vc4: PVc4Device);
var
  Index: LongInt;
  Port: PVc4Port;
begin
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if Port^.Crtc < 0 then
      Continue;
    InitializeDeferredCall(Port^.VblankCall, @DeliverVblank, Port);
    WriteBlock(Port^.PixelValve.Address, PixelValveInterruptEnable, 0);
    if NodeGicInterrupt(SystemDeviceTree^, Port^.PixelValveNode, 0, Port^.Interrupt) and
       ConnectGlobalInterrupt(Port^.Interrupt.Intid, Port^.Interrupt.LevelTriggered, Port^.Interrupt.ActiveLow,
         @PixelValveInterrupt, Port) then
      Port^.InterruptConnected := True
    else
      SayPort(Port, 'the pixel valve''s interrupt could not be connected: vblanks are timed instead');
  end;
end;

procedure ReleaseHardware(Vc4: PVc4Device);
var
  Index: LongInt;
  Block: LongWord;
  Port: PVc4Port;
begin
  for Index := 0 to PortCount - 1 do
  begin
    Port := @Vc4^.Ports[Index];
    if Port^.InterruptConnected then
    begin
      WriteBlock(Port^.PixelValve.Address, PixelValveInterruptEnable, 0);
      DisconnectGlobalInterrupt(Port^.Interrupt.Intid, @PixelValveInterrupt, Port);
      Port^.InterruptConnected := False;
      CancelDeferredCall(Port^.VblankCall);
    end;
    for Block := HdmiBlockCore to HdmiBlockRm do
      UnmapBlock(Port^.Blocks[Block]);
    UnmapBlock(Port^.PixelValve);
    UnmapBlock(Port^.Ddc);
    UnmapBlock(Port^.Dvp);
  end;
  UnmapBlock(Vc4^.Hvs);
end;

function BringUp(Vc4: PVc4Device): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if not FindHvs(Vc4) then
    Exit;
  for Index := 0 to PortCount - 1 do
    if FindPort(Vc4, LongWord(Index)) then
      Inc(Vc4^.PortsFound);
  if Vc4^.PortsFound = 0 then
  begin
    Say('not started: neither HDMI port is usable');
    Exit;
  end;
  CheckIommu(Vc4);
  TakeHvsClocks(Vc4);
  for Index := 0 to PortCount - 1 do
    if Vc4^.Ports[Index].PixelValve.Address <> nil then
      DisableAtBoot(@Vc4^.Ports[Index]);
  { vc6_hvs_hw_init and the filter kernel (vc4_hvs_upload_linear_kernel). }
  InitializeHvs(Vc4^.HvsAccess, Vc4^.SteppingD);
  UploadHvsKernel(Vc4^.ListAccess, Vc4^.Allocators.KernelStart);
  DescribeDevice(Vc4);
  PrepareGraphicsDevice(@Vc4^.Graphics);
  Vc4^.Graphics.Kms.MinimumWidth := 1;
  Vc4^.Graphics.Kms.MinimumHeight := 1;
  Vc4^.Graphics.Kms.MaximumWidth := MaximumSize;
  Vc4^.Graphics.Kms.MaximumHeight := MaximumSize;
  Vc4^.Graphics.Kms.CursorWidth := CursorSize;
  Vc4^.Graphics.Kms.CursorHeight := CursorSize;
  Vc4^.Graphics.Kms.PreferredDepth := 24;
  Vc4^.Graphics.Kms.AsyncPageFlip := True;
  Vc4^.Graphics.Kms.ScanoutContiguous := True;
  AddObjects(Vc4);
  for Index := 0 to PortCount - 1 do
    if Vc4^.Ports[Index].Crtc >= 0 then
    begin
      ProbeSink(@Vc4^.Ports[Index]);
      PublishSink(@Vc4^.Ports[Index]);
    end;
  ConnectInterrupts(Vc4);
  if RegisterGraphicsDevice(@Vc4^.Graphics) <> ErrorNone then
  begin
    Say('not started: the graphics device could not be registered');
    Exit;
  end;
  Vc4^.Registered := True;
  InitializeEvent(Vc4^.Wakeup, EventKindSynchronization, False);
  InitializeEvent(Vc4^.ThreadEnded, EventKindNotification, False);
  Vc4^.ThreadStarted := CreateSystemThread(@RunHotplugThread, Vc4, HotplugThreadPriority, 'Vc4Hotplug', False) <> nil;
  if not Vc4^.ThreadStarted then
    Say('the hotplug thread did not start: monitors plugged in later are not seen');
  Result := StartDisplayEmulation(@Vc4^.Graphics) > 0;
  if not Result then
    Say('no display came up on either port (no sink, or its mode was refused: see the lines above)');
end;

procedure StopThread(Vc4: PVc4Device);
begin
  Vc4^.Stopping := True;
  FullMemoryBarrier;
  if not Vc4^.ThreadStarted then
    Exit;
  SignalEvent(Vc4^.Wakeup);
  if WaitForEventWithOptions(Vc4^.ThreadEnded, StopWaitMilliseconds, False) <> WaitSignaled then
    Say('stop: the hotplug thread did not end');
  Vc4^.ThreadStarted := False;
end;

var
  Vc4Matches: array[0..1] of TDeviceMatch;
  Vc4Description: TDriverDescription;
  Vc4Ids: array[0..0] of PChar = ('brcm,bcm2712-vc6');

function StartVc4(Node: PDeviceNode): TDeviceStartStatus;
var
  Vc4: PVc4Device;
  Again: Boolean;
  Late: Boolean;
begin
  Again := ConsoleDisplayAwaitsDriver;
  Late := not Again and not ConsoleTakeoverIsOpen and FirmwareDisplayIsUntaken;
  if not Again and not Late and (not ConsoleTakeoverIsOpen or ConsoleIsTaken) then
  begin
    SetNodeReason(Node, 'only takes the firmware''s console over');
    Exit(DeviceStartDeclined);
  end;
  if not GraphicsDriverMayStart(GraphicsDriverVc4, nil) then
  begin
    SetNodeReason(Node, 'left alone by the graphics options');
    Exit(DeviceStartDeclined);
  end;
  if not VideoCoreMailboxIsAvailable then
  begin
    SetNodeReason(Node, 'no VideoCore mailbox (the firmware''s clocks are set through it)');
    Exit(DeviceStartDeclined);
  end;
  Vc4 := AllocateZeroedKernelMemory(SizeOf(TVc4Device));
  if Vc4 = nil then
  begin
    SetNodeReason(Node, 'out of memory');
    Exit(DeviceStartFailed);
  end;
  Vc4^.Node := Node;
  Vc4^.GpuNode := Node^.BusIndex;
  { vc4_drm_bind: aperture_remove_all_conflicting_devices, then the
    firmware is told the display is the driver's. }
  if Late and not RemoveAnyFirmwareDisplay(Node) then
  begin
    FreeKernelMemory(Vc4);
    SetNodeReason(Node, 'the firmware''s display could not be held for the driver: left to the firmware');
    Exit(DeviceStartDeclined);
  end;
  if not NotifyFirmwareDisplayDone then
    Say('the firmware did not answer NOTIFY_DISPLAY_DONE (going on)');
  if BringUp(Vc4) then
  begin
    Node^.DriverContext := Vc4;
    NoteDeviceTaken(Node);
    MarkConsoleTaken;
    Exit(DeviceStartOk);
  end;
  StopThread(Vc4);
  if Vc4^.Registered then
    UnplugGraphicsDevice(@Vc4^.Graphics, StopWaitMilliseconds);
  ReleaseHardware(Vc4);
  if Late then
    GiveFirmwareDisplayBack(Node);
  { A registered device may still be named by a file: kept. }
  SetNodeReason(Node, 'not set up (see the vc4 lines); the firmware''s framebuffer stays');
  Result := DeviceStartFailed;
end;

function StopVc4(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Vc4: PVc4Device;
  Index: LongInt;
begin
  Result := True;
  Vc4 := PVc4Device(Node^.DriverContext);
  if Vc4 = nil then
    Exit;
  StopThread(Vc4);
  Result := UnplugGraphicsDevice(@Vc4^.Graphics, StopWaitMilliseconds);
  AcquireMutex(Vc4^.Graphics.Lock);
  for Index := 0 to PortCount - 1 do
    if Vc4^.Ports[Index].Lit then
      DarkenPort(@Vc4^.Ports[Index]);
  ReleaseMutex(Vc4^.Graphics.Lock);
  ReleaseHardware(Vc4);
end;

procedure RemoveVc4(Node: PDeviceNode);
var
  Vc4: PVc4Device;
begin
  Vc4 := PVc4Device(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Vc4 = nil then
    Exit;
  NoteDeviceLetGo(Node);
  if GraphicsDeviceIsIdle(@Vc4^.Graphics) then
    FreeKernelMemory(Vc4)
  else
  begin
    SetKernelMemoryOwner(Vc4, LedgerOwnerKernel);
    Say('a shared buffer outlives the device: its record is kept as the kernel''s');
  end;
end;

procedure SetOperations;
begin
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.CreateBuffer := @CreateBuffer;
  Operations.MapBuffer := @MapBuffer;
  Operations.AtomicCheck := @AtomicCheck;
  Operations.AtomicCommit := @AtomicCommit;
  Operations.DirtyFramebuffer := @DirtyFramebuffer;
  Operations.EnableVblank := @EnableVblank;
  Operations.DisableVblank := @DisableVblank;
  Operations.CommitLatched := @CommitLatched;
end;

procedure RegisterVc4Driver;
begin
  SetOperations;
  FillCompatibleMatches(Vc4Matches, Vc4Ids);
  RegisterDeviceTreeDriver(Vc4Description, 'vc4', @Vc4Matches[0], DeviceServiceDisplays, @StartVc4);
  Vc4Description.StopDevice := @StopVc4;
  Vc4Description.RemoveDevice := @RemoveVc4;
  Vc4Description.Flags := DriverFlagConsoleOnly or DriverFlagScansOutAfterStop;
end;

end.
