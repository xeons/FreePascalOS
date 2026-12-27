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
  What the hardware report (hwreport, CallReadHardwareData) gets from an
  AMD GPU, whether the driver runs or not (the report's boot mode has
  gpu=safe): the IP discovery binary, read out of VRAM through the
  MM_INDEX window, and a text of the registers the driver's first stage
  reads (the memory size, the firmware's mailboxes, where VRAM is, the
  display pipes the GOP lit), so the developer can write the next stages
  for the user's own board (docs/architecture/amd-graphics.md, "Trying the AMD driver on
  the real cards").

  Only reads: the register BAR is mapped for the reading and unmapped
  after, the only writes are to MM_INDEX and MM_INDEX_HI (the window's
  address). The BARs are taken as the firmware assigned them with the
  sizes measured at start (nothing is written to configuration space,
  so the console's GPU keeps decoding), and a GPU the path to which is
  not open, or that is not in D0 (AmdGpu.PciPath), is not read at all:
  its text says so. What was read is kept per function, so reading an
  item in pieces gives one consistent copy.
}
unit AmdGpu.Report;

{$mode objfpc}

interface

{ Copies Count bytes from Offset of PCI function DeviceIndex's discovery
  binary (HardwareDataAmdGpuDiscovery) or register text
  (HardwareDataAmdGpuRegisters) into Buffer. Returns the item's size, or
  minus ErrorNotFound when the function is not an AMD GPU the driver
  knows (or its discovery cannot be read). The signature of
  Processes.HardwareDataCalls' device memory readers. }
function ReadAmdGpuDiscovery(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;
function ReadAmdGpuRegisters(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;
{ Io.BuiltinDrivers: the readers above as the graphics reports
  (Io.HardwareReports). }
procedure RegisterAmdGpuReports;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.SpinLock,
  Io.Pci,
  Io.PciSizes,
  AmdGpu.RegisterTypes,
  AmdGpu.PciPath,
  AmdGpu.Discovery,
  AmdGpu.Device,
  AmdGpu.Registers,
  AmdGpu.DiscoveryRead,
  AmdGpu.Identify,
  AmdGpu.ChipFamilies,
  AmdGpu.Reg.Mp110,
  AmdGpu.Reg.Mp1302,
  AmdGpu.Reg.Mp1402,
  Io.HardwareReports;

const
  PciClassDisplay = $03;
  RegistersBar = 5;
  VramBar = 0;
  TextCapacity = 8192;
  MaximumSnapshots = 4;

type
  PSnapshot = ^TSnapshot;
  TSnapshot = record
    DeviceIndex: Integer;
    Discovery: PByte;
    DiscoveryBytes: LongWord;
    Text: PChar;
    TextBytes: LongWord;
  end;

  TTextBuilder = record
    Text: PChar;
    Length: LongWord;
  end;

var
  Snapshots: array[0..MaximumSnapshots - 1] of TSnapshot;
  SnapshotCount: LongInt;

procedure Append(var Builder: TTextBuilder; Text: PChar);
var
  Index: LongWord;
begin
  Index := 0;
  while (Text[Index] <> #0) and (Builder.Length < TextCapacity - 1) do
  begin
    Builder.Text[Builder.Length] := Text[Index];
    Inc(Builder.Length);
    Inc(Index);
  end;
  Builder.Text[Builder.Length] := #0;
end;

procedure AppendHex(var Builder: TTextBuilder; Value: QWord; Digits: LongWord);
var
  Number: TNumberText;
begin
  Append(Builder, '0x');
  Append(Builder, FormatHexadecimal(Value, Digits, Number));
end;

procedure AppendDecimal(var Builder: TTextBuilder; Value: QWord);
var
  Number: TNumberText;
begin
  Append(Builder, FormatDecimal(Value, Number));
end;

procedure AppendFixedRegister(var Builder: TTextBuilder; Gpu: PAmdGpu; Name: PChar; Offset: LongWord);
var
  Number: TNumberText;
begin
  Append(Builder, Name);
  Append(Builder, ' (dword 0x');
  Append(Builder, FormatHexadecimal(Offset, 1, Number));
  Append(Builder, ') = ');
  AppendHex(Builder, ReadRegisterDword(Gpu, Offset), 8);
  Append(Builder, #10);
end;

procedure AppendIpRegister(var Builder: TTextBuilder; Gpu: PAmdGpu; Name: PChar; Block: TAmdIpBlock;
  const Register: TAmdRegister);
var
  Offset: LongWord;
  Number: TNumberText;
begin
  Append(Builder, Name);
  if not AmdRegisterOffset(Gpu, Block, 0, Register, Offset) then
  begin
    Append(Builder, ': no base in discovery'#10);
    Exit;
  end;
  Append(Builder, ' (dword 0x');
  Append(Builder, FormatHexadecimal(Offset, 1, Number));
  Append(Builder, ') = ');
  AppendHex(Builder, ReadRegisterDword(Gpu, Offset), 8);
  Append(Builder, #10);
end;

procedure DescribePipes(var Builder: TTextBuilder; Gpu: PAmdGpu);
var
  Pipe: LongInt;
  State: ^TAmdPipeState;
begin
  for Pipe := 0 to Gpu^.PipeCount - 1 do
  begin
    State := @Gpu^.Pipes[Pipe];
    Append(Builder, 'display pipe ');
    AppendDecimal(Builder, Pipe);
    if not State^.Enabled then
    begin
      Append(Builder, ': off'#10);
      Continue;
    end;
    Append(Builder, ': on, viewport ');
    AppendDecimal(Builder, State^.Width);
    Append(Builder, 'x');
    AppendDecimal(Builder, State^.Height);
    Append(Builder, ', totals ');
    AppendDecimal(Builder, State^.HorizontalTotal);
    Append(Builder, 'x');
    AppendDecimal(Builder, State^.VerticalTotal);
    Append(Builder, ', pitch ');
    AppendDecimal(Builder, State^.Pitch);
    Append(Builder, ', pixel format ');
    AppendDecimal(Builder, State^.PixelFormat);
    Append(Builder, ', surface MC ');
    AppendHex(Builder, State^.SurfaceAddress, 1);
    Append(Builder, #10);
  end;
end;

procedure Describe(var Builder: TTextBuilder; Gpu: PAmdGpu; DiscoveryRead: Boolean; Parsed: TAmdDiscoveryResult);
begin
  Append(Builder, 'amdgpu registers, read by the kernel for the hardware report'#10);
  Append(Builder, 'PCI ');
  AppendHex(Builder, Gpu^.Pci^.VendorId, 4);
  Append(Builder, ':');
  AppendHex(Builder, Gpu^.Pci^.DeviceId, 4);
  Append(Builder, ' revision ');
  AppendHex(Builder, Gpu^.Pci^.Revision, 2);
  Append(Builder, ', register BAR ');
  AppendHex(Builder, Gpu^.RegistersPhysical, 1);
  Append(Builder, ' (');
  AppendDecimal(Builder, Gpu^.RegistersBytes div 1024);
  Append(Builder, ' KiB), VRAM BAR ');
  AppendDecimal(Builder, Gpu^.VramBarBytes shr 20);
  Append(Builder, ' MiB'#10);
  AppendFixedRegister(Builder, Gpu, 'RCC_CONFIG_MEMSIZE', AmdRccConfigMemsizeFixed);
  AppendFixedRegister(Builder, Gpu, 'MP0_SMN_C2PMSG_33', AmdMp0C2pMessage33Fixed);
  AppendFixedRegister(Builder, Gpu, 'IP_DISCOVERY_VERSION', AmdIpDiscoveryVersionFixed);
  AppendFixedRegister(Builder, Gpu, 'DRIVER_SCRATCH_0', AmdDriverScratch0);
  AppendFixedRegister(Builder, Gpu, 'DRIVER_SCRATCH_1', AmdDriverScratch1);
  AppendFixedRegister(Builder, Gpu, 'DRIVER_SCRATCH_2', AmdDriverScratch2);
  if not DiscoveryRead then
  begin
    Append(Builder, 'IP discovery: could not be read'#10);
    Exit;
  end;
  Append(Builder, 'IP discovery: ');
  Append(Builder, AmdDiscoveryResultText(Parsed));
  Append(Builder, ', ');
  AppendDecimal(Builder, Gpu^.DiscoveryRawBytes);
  Append(Builder, ' bytes read'#10);
  if Parsed <> DiscoveryParsed then
    Exit;
  Append(Builder, 'generation: ');
  Append(Builder, AmdGenerationName(Gpu^.Generation));
  if AmdChipName(Gpu^.GcVersion) <> nil then
  begin
    Append(Builder, ', ');
    Append(Builder, AmdChipName(Gpu^.GcVersion));
  end;
  if Gpu^.Integrated then
    Append(Builder, ' (an integrated GPU: the driver drives its display only)');
  Append(Builder, #10);
  case Gpu^.Generation of
    AmdGenerationNavi2x:
      begin
        AppendIpRegister(Builder, Gpu, 'MP0_SMN_C2PMSG_35 (bootloader)', AmdIpMp0, AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg35);
        AppendIpRegister(Builder, Gpu, 'MP0_SMN_C2PMSG_81 (SOS)', AmdIpMp0, AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg81);
      end;
    AmdGenerationNavi3x:
      begin
        AppendIpRegister(Builder, Gpu, 'MP0_SMN_C2PMSG_35 (bootloader)', AmdIpMp0, AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg35);
        AppendIpRegister(Builder, Gpu, 'MP0_SMN_C2PMSG_81 (SOS)', AmdIpMp0, AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg81);
      end;
    AmdGenerationNavi4x:
      begin
        AppendIpRegister(Builder, Gpu, 'MPASP_SMN_C2PMSG_35 (bootloader)', AmdIpMp0,
          AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg35);
        AppendIpRegister(Builder, Gpu, 'MPASP_SMN_C2PMSG_81 (SOS)', AmdIpMp0, AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg81);
      end;
  end;
  if Gpu^.Generation = AmdGenerationUnknown then
    Exit;
  Append(Builder, 'VRAM at MC ');
  AppendHex(Builder, Gpu^.VramMcBase, 1);
  Append(Builder, ' - ');
  AppendHex(Builder, Gpu^.VramMcTop, 1);
  Append(Builder, #10);
  DescribePipes(Builder, Gpu);
end;

{ Reads function DeviceIndex once; nil when it is not an AMD GPU. }
function TakeSnapshot(DeviceIndex: Integer): PSnapshot;
var
  Index: LongInt;
  Pci: PPciDevice;
  Gpu: PAmdGpu;
  Bar: TPciBar;
  Builder: TTextBuilder;
  DiscoveryRead: Boolean;
  Parsed: TAmdDiscoveryResult;
begin
  Result := nil;
  for Index := 0 to SnapshotCount - 1 do
    if Snapshots[Index].DeviceIndex = DeviceIndex then
      Exit(@Snapshots[Index]);
  if (DeviceIndex < 0) or (DeviceIndex >= PciDeviceCount) or (SnapshotCount = MaximumSnapshots) then
    Exit;
  Pci := PciDeviceAt(DeviceIndex);
  if (Pci^.VendorId <> AmdVendorId) or (Pci^.ClassCode <> PciClassDisplay) then
    Exit;
  if not ReadRecordedPciBar(DeviceIndex, RegistersBar, Bar) or Bar.IsIoPort or
     ((PciRead16(Pci, PciConfigurationCommand) and PciCommandMemorySpace) = 0) then
    Exit;
  Gpu := AllocateZeroedKernelMemory(SizeOf(TAmdGpu));
  if Gpu = nil then
    Exit;
  Gpu^.Pci := Pci;
  Gpu^.PciIndex := DeviceIndex;
  Gpu^.MemoryIndexHigh := -1;
  InitializeSpinLock(Gpu^.IndexLock);
  CopyText(@Gpu^.Name[0], 'amdgpu report', SizeOf(Gpu^.Name));
  Gpu^.RegistersPhysical := Bar.PhysicalAddress;
  Gpu^.RegistersBytes := Bar.SizeInBytes;
  if ReadRecordedPciBar(DeviceIndex, VramBar, Bar) and not Bar.IsIoPort then
    Gpu^.VramBarBytes := Bar.SizeInBytes;
  Builder.Text := AllocateZeroedKernelMemory(TextCapacity);
  if Builder.Text = nil then
  begin
    FreeKernelMemory(Gpu);
    Exit;
  end;
  Builder.Length := 0;
  if CheckAmdPciPath(Gpu, True) <> AmdPathReachable then
  begin
    { Its registers would not answer, and on a laptop reading a GPU the
      platform powered down can stop the machine. }
    Append(Builder, 'amdgpu registers: not read; the GPU is not in D0 or the path to it is not open (a laptop''s ' +
      'second GPU the firmware powered down, a link that is down)'#10);
    Gpu^.Registers := nil;
  end
  else
  begin
    Gpu^.Registers := MapDeviceMemory(Gpu^.RegistersPhysical, Gpu^.RegistersBytes);
    if Gpu^.Registers = nil then
    begin
      FreeKernelMemory(Builder.Text);
      FreeKernelMemory(Gpu);
      Exit;
    end;
    DiscoveryRead := ReadDiscoveryBinary(Gpu, True);
    Parsed := DiscoveryTooSmall;
    if DiscoveryRead then
      ClassifyAmdGpu(Gpu, Parsed);
    Describe(Builder, Gpu, DiscoveryRead, Parsed);
    UnmapDeviceMemory(Gpu^.Registers, Gpu^.RegistersBytes);
  end;
  Result := @Snapshots[SnapshotCount];
  Inc(SnapshotCount);
  Result^.DeviceIndex := DeviceIndex;
  Result^.Discovery := Gpu^.DiscoveryRaw;
  Result^.DiscoveryBytes := Gpu^.DiscoveryRawBytes;
  if (Gpu^.Discovery <> nil) and (Gpu^.Discovery^.BinarySize <> 0) and
     (Gpu^.Discovery^.BinarySize < Gpu^.DiscoveryRawBytes) then
    Result^.DiscoveryBytes := Gpu^.Discovery^.BinarySize;
  Result^.Text := Builder.Text;
  Result^.TextBytes := Builder.Length;
  if Gpu^.Discovery <> nil then
    FreeKernelMemory(Gpu^.Discovery);
  FreeKernelMemory(Gpu);
end;

function CopyPart(Source: PByte; Size: QWord; Offset: QWord; Buffer: Pointer; Count: QWord; out Copied: QWord): Int64;
begin
  Copied := 0;
  if (Offset < Size) and (Count > 0) then
  begin
    Copied := Size - Offset;
    if Copied > Count then
      Copied := Count;
    CopyMemory(Buffer, Source + Offset, Copied);
  end;
  Result := Size;
end;

function ReadAmdGpuDiscovery(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;
var
  Snapshot: PSnapshot;
begin
  Copied := 0;
  Snapshot := TakeSnapshot(DeviceIndex);
  if (Snapshot = nil) or (Snapshot^.Discovery = nil) then
    Exit(-ErrorNotFound);
  Result := CopyPart(Snapshot^.Discovery, Snapshot^.DiscoveryBytes, Offset, Buffer, Count, Copied);
end;

function ReadAmdGpuRegisters(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
  out Copied: QWord): Int64;
var
  Snapshot: PSnapshot;
begin
  Copied := 0;
  Snapshot := TakeSnapshot(DeviceIndex);
  if Snapshot = nil then
    Exit(-ErrorNotFound);
  Result := CopyPart(PByte(Snapshot^.Text), Snapshot^.TextBytes, Offset, Buffer, Count, Copied);
end;

procedure RegisterAmdGpuReports;
var
  Operations: TGraphicsReportOperations;
begin
  Operations.ReadAmdGpuDiscovery := @ReadAmdGpuDiscovery;
  Operations.ReadAmdGpuRegisters := @ReadAmdGpuRegisters;
  RegisterGraphicsReports(Operations);
end;

end.
