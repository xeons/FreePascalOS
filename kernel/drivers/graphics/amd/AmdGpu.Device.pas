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
  The AMD driver's record of a GPU (docs/Graphics.md, "The AMD driver"):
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
  { The bring-up stages (docs/Graphics.md, "Order of bring-up and
    options"); amdgpu.stage=N stops after stage N. }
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

type
  TAmdOptions = record
    { The last stage to run. }
    LastStage: LongInt;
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

  PAmdGpu = ^TAmdGpu;
  TAmdGpu = record
    Pci: PPciDevice;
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
    BiosFromVfct: Boolean;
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
    { The MC address VRAM starts at (MMHUB's FB_LOCATION_BASE). }
    VramMcBase: QWord;
    VramMcTop: QWord;
    { Where VRAM is for the memory controller's own physical addresses
      (MC_VM_FB_OFFSET; Linux's vm_manager.vram_base_offset). }
    VramBaseOffset: QWord;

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

    Pipes: array[0..MaximumAmdDisplayPipes - 1] of TAmdPipeState;
    PipeCount: LongInt;

    { The stage the bring-up reached, and why it stopped. }
    StageReached: LongInt;
    FailedStage: LongInt;
  end;

{ The device's register base for segment Segment of instance Instance of
  Block, in dwords; 0 (and False) when discovery gave none. }
function AmdRegisterBase(Gpu: PAmdGpu; Block: TAmdIpBlock; Instance, Segment: LongWord; out Base: LongWord): Boolean;

function AmdStageName(Stage: LongInt): PChar;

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

end.
