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
  The AMD driver's record of a GPU (docs/architecture/amd-graphics.md, "The AMD driver"):
  its PCI function and BARs, what IP discovery and the video BIOS said,
  the chip generation the IP versions make it, the options it runs
  with, and the state of each bring-up stage. Linux's struct
  amdgpu_device (amdgpu.h) is the model, kept to what this driver uses.
}
unit AmdGpu.Device;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Io.Pci,
  AmdGpu.ChipFamilies,
  AmdGpu.Discovery,
  AmdGpu.AtomTables,
  AmdGpu.DisplayRegisters;

const
  { The bring-up stages (docs/architecture/amd-graphics.md, "Order of bring-up and
    options"); amdgpu.stage=N stops after stage N. Stage 0 reads only
    configuration space and ACPI: the GPU's registers are not touched. }
  AmdStageIdentify = 0;
  AmdStageProbe = 1;
  AmdStageCommon = 2;
  AmdStageInterrupts = 3;
  AmdStagePsp = 4;
  AmdStageSmu = 5;
  AmdStageMemory = 6;
  AmdStageDisplay = 7;
  AmdStageEngines = 8;
  AmdLastStage = AmdStageEngines;

  MaximumAmdDisplayPipes = MaximumAmdDcnPipes;
  { Bridges between a GPU and its host bridge (root port, switch ports). }
  MaximumAmdUpstreamBridges = 6;
  MaximumAmdSinks = 6;

type
  TAmdOptions = record
    { The last stage to run; whether amdgpu.stage said so (without it
      the driver stops after stage 0). }
    LastStage: LongInt;
    StageGiven: Boolean;
    { amdgpu.rombar=on: read the video BIOS through the expansion ROM BAR
      even of a GPU that does not show the console. }
    ReadRomBar: Boolean;
    DisplayEnabled: Boolean;
    EnginesEnabled: Boolean;
    { Every register write of the bring-up logged. }
    Verbose: Boolean;
    DumpDiscovery: Boolean;
  end;

  { A display pipe as the GOP (or anyone before the driver) left it. }
  TAmdPipeState = record
    Enabled: Boolean;
    HorizontalTotal: LongWord;
    VerticalTotal: LongWord;
    Width: LongWord;
    Height: LongWord;
    { Pixels (DCSURF_SURFACE_PITCH). }
    Pitch: LongWord;
    PixelFormat: LongWord;
    { The MC address scanned out. }
    SurfaceAddress: QWord;
  end;

  { Where the video BIOS came from (AmdGpu.VideoBios). }
  TAmdBiosSource = (AmdBiosNone, AmdBiosFromVfct, AmdBiosFromAtrm, AmdBiosFromRom);

  { What ACPI says about the GPU's power and the methods amdgpu uses on
    laptops with two GPUs (AmdGpu.PlatformPower). }
  TAmdPlatformFacts = record
    { The GPU's and its root port's ACPI device nodes were found. }
    HasNode: Boolean;
    HasRootPortNode: Boolean;
    NodePath: array[0..63] of Char;
    { Power resources for D0 and D3hot (the platform can cut the power,
      "D3cold"), and the methods that change the power state. }
    HasPowerResourcesD0: Boolean;
    HasPowerResourcesD3: Boolean;
    HasPs0: Boolean;
    HasPs3: Boolean;
    RootPortHasPowerResourcesD0: Boolean;
    RootPortHasPowerResourcesD3: Boolean;
    { amdgpu's ACPI methods: ATPX (the switch between two GPUs), ATRM
      (the video BIOS of a GPU with no ROM of its own), ATIF (backlight
      and display events), ATCS (link speed requests). }
    HasAtpx: Boolean;
    HasAtrm: Boolean;
    HasAtif: Boolean;
    HasAtcs: Boolean;
  end;

  PAmdGpu = ^TAmdGpu;
  { A DisplayPort or eDP sink an AUX engine answered for. }
  TAmdSink = record
    AuxEngine: LongInt;
    Caps: array[0..15] of Byte;
    IsEdp: Boolean;
    { eDP registers 700h-703h (the backlight's DPCD control). }
    EdpCaps: array[0..3] of Byte;
    Edid: array[0..127] of Byte;
    HasEdid: Boolean;
  end;

  TAmdGpu = record
    Pci: PPciDevice;
    { Its device node (the runtime power's). }
    Node: Pointer;
    { The function's place in Io.Pci's list (for Io.PciSizes). }
    PciIndex: LongInt;
    { The bridges above it, nearest first; the last is the root port. }
    UpstreamBridges: array[0..MaximumAmdUpstreamBridges - 1] of PPciDevice;
    UpstreamBridgeCount: LongInt;
    { D0 to D3 as the probe found it. }
    PowerState: LongInt;
    Platform: TAmdPlatformFacts;
    { An integrated GPU (Phoenix): memory, PSP and SMU are the
      platform's; only the display is driven. }
    Integrated: Boolean;
    { "amdgpu 0000:03:00.0", the log's tag. }
    Name: array[0..31] of Char;
    Options: TAmdOptions;

    { BAR 5: the registers; BAR 2: doorbells; BAR 0: VRAM. }
    RegistersPhysical: QWord;
    RegistersBytes: QWord;
    Registers: PLongWord;
    { Guards the index/data register pairs (MM_INDEX, PCIE_INDEX2). }
    IndexLock: TSpinLock;
    { The high half last written to MM_INDEX_HI (-1: not yet). }
    MemoryIndexHigh: Int64;
    DoorbellsPhysical: QWord;
    DoorbellsBytes: QWord;
    VramBarPhysical: QWord;
    VramBarBytes: QWord;

    { The video BIOS (kernel memory) and what its tables say. }
    Bios: PByte;
    BiosBytes: LongWord;
    BiosSource: TAmdBiosSource;
    Atom: TAmdAtomBios;
    HasAtom: Boolean;

    { IP discovery (heap: it is large). }
    Discovery: ^TAmdDiscovery;
    DiscoveryRaw: PByte;
    DiscoveryRawBytes: LongWord;
    Generation: TAmdGeneration;
    GcVersion: LongWord;
    DcnVersion: LongWord;
    NbioVersion: LongWord;
    Mp0Version: LongWord;
    Mp1Version: LongWord;
    MmhubVersion: LongWord;
    OsssysVersion: LongWord;
    SdmaVersion: LongWord;
    HdpVersion: LongWord;
    VcnVersion: LongWord;
    { The display registers of the chip's DCN (AmdGpu.DisplayRegisters),
      when it has one the driver knows. }
    Dcn: TAmdDcnRegisters;
    HasDcn: Boolean;

    { RCC_CONFIG_MEMSIZE: VRAM in bytes; 0 means the card is not posted. }
    VramBytes: QWord;
    Posted: Boolean;
    { BIOS_SCRATCH_7 says the firmware ran the video BIOS's ASIC init
      (False also when it cannot be told). }
    AsicInitDone: Boolean;
    { The MC address VRAM starts at (MMHUB's FB_LOCATION_BASE). }
    VramMcBase: QWord;
    VramMcTop: QWord;
    { Where VRAM is for the memory controller's own physical addresses
      (MC_VM_FB_OFFSET; Linux's vm_manager.vram_base_offset). }
    VramBaseOffset: QWord;
    { The processor's view of VRAM, from its start: BAR 0 on a discrete
      card; on an integrated GPU the carve-out itself in system memory
      (MC_VM_FB_OFFSET, as Linux's gmc.aper_base on x86 APUs), so that
      nothing depends on how BAR 0 maps it. Set with VRAM's place. }
    VramCpuPhysical: QWord;
    VramCpuBytes: QWord;

    { Where the firmware's framebuffer (the console) is, physically: in
      this GPU's VRAM BAR, or elsewhere (on a laptop, the integrated
      GPU's); 0 when the firmware gave none. }
    FirmwareFramebufferPhysical: QWord;

    { The processor's window on VRAM (the start of BAR 0, uncached) and
      the early allocator over it (AmdGpu.VramWindow): offsets below
      VramReservedLow hold the firmware's framebuffer. }
    VramWindow: PByte;
    VramWindowBytes: QWord;
    VramReservedLow: QWord;
    VramNextFree: QWord;

    { The PSP's state (AmdGpu.Psp). }
    Psp: Pointer;
    { The KMS device (AmdGpu.Kms) and the display audio's state
      (AmdGpu.AudioPorts), nil without them. }
    Kms: Pointer;
    Audio: Pointer;
    { The bring-up's thread runs (AmdGpu.Probe): the driver cannot stop
      until it is done. }
    BringUpRunning: Boolean;

    Pipes: array[0..MaximumAmdDisplayPipes - 1] of TAmdPipeState;
    PipeCount: LongInt;
    { The sinks the AUX engines found (AmdGpu.Panel), the eDP panel's
      index among them (-1: none). }
    Sinks: array[0..MaximumAmdSinks - 1] of TAmdSink;
    SinkCount: LongInt;
    PanelSink: LongInt;

    { The stage the bring-up reached, and why it stopped. }
    StageReached: LongInt;
    FailedStage: LongInt;
  end;

{ The device's register base for segment Segment of instance Instance of
  Block, in dwords; 0 (and False) when discovery gave none. }
function AmdRegisterBase(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance, Segment: LongWord; out Base: LongWord): Boolean;

function AmdStageName(Stage: LongInt): PChar;

{ Whether the firmware's framebuffer (the console) lies in this GPU's
  VRAM BAR: the GPU shows the console. }
function AmdFirmwareFramebufferIsOurs(Gpu: PAmdGpu): Boolean;

{ Where a processor physical address lies in VRAM (an offset from its
  start), through BAR 0 or, on an integrated GPU, the carve-out; False
  if it is in neither. }
function AmdVramOffsetOf(Gpu: PAmdGpu; Physical: QWord; out Offset: QWord): Boolean;

implementation

function AmdRegisterBase(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance, Segment: LongWord; out Base: LongWord): Boolean;
var
  IpInstance: ^TAmdIpInstance;
begin
  Base := 0;
  Result := False;
  if (Gpu^.Discovery = nil) or (Instance >= MaximumAmdIpInstances) or (Segment >= MaximumAmdIpSegments) then
    Exit;
  IpInstance := @Gpu^.Discovery^.Blocks[Block, Instance];
  if not IpInstance^.Present or (Segment >= IpInstance^.SegmentCount) then
    Exit;
  Base := IpInstance^.Segments[Segment];
  Result := True;
end;

function AmdStageName(Stage: LongInt): PChar;
begin
  case Stage of
    AmdStageIdentify: Result := 'identify';
    AmdStageProbe: Result := 'probe';
    AmdStageCommon: Result := 'common';
    AmdStageInterrupts: Result := 'interrupts';
    AmdStagePsp: Result := 'PSP';
    AmdStageSmu: Result := 'SMU';
    AmdStageMemory: Result := 'memory';
    AmdStageDisplay: Result := 'display';
    AmdStageEngines: Result := 'engines';
  else
    Result := '?';
  end;
end;

function AmdVramOffsetOf(Gpu: PAmdGpu; Physical: QWord; out Offset: QWord): Boolean;
begin
  Offset := 0;
  Result := False;
  if Physical = 0 then
    Exit;
  if (Gpu^.VramBarPhysical <> 0) and (Physical >= Gpu^.VramBarPhysical) and
     (Physical - Gpu^.VramBarPhysical < Gpu^.VramBarBytes) then
  begin
    Offset := Physical - Gpu^.VramBarPhysical;
    Exit(True);
  end;
  if Gpu^.Integrated and (Gpu^.VramBaseOffset <> 0) and (Physical >= Gpu^.VramBaseOffset) and
     (Physical - Gpu^.VramBaseOffset < Gpu^.VramBytes) then
  begin
    Offset := Physical - Gpu^.VramBaseOffset;
    Exit(True);
  end;
end;

function AmdFirmwareFramebufferIsOurs(Gpu: PAmdGpu): Boolean;
var
  Offset: QWord;
begin
  Result := AmdVramOffsetOf(Gpu, Gpu^.FirmwareFramebufferPhysical, Offset);
end;

end.
