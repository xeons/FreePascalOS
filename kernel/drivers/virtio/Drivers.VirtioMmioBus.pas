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
  The virtio-mmio platform driver (Linux 7.3.7's drivers/virtio/
  virtio_mmio.c: virtio_mmio_probe, the of and ACPI match tables and
  the command line devices).

  A transport is found three ways, as Linux finds it:
  - a device tree node compatible with "virtio,mmio" (QEMU's arm64
    virt machine has 32);
  - an ACPI device LNRO0005 (QEMU's microvm, and virt with ACPI);
  - the kernel option virtio_mmio.device=<size>@<baseaddr>:<irq>[:<id>]
    (Drivers.VirtioMmioCommandLine), once per device: each becomes a
    platform device "virtio-mmio.<id>" and a node below the root
    (Linux's "virtio-mmio-cmdline" parent), named in the log as Linux
    says it ("Registering device virtio-mmio.N at 0x...-0x..., IRQ N.").

  The probe maps the first memory range, checks the magic value
  ("virt"; else "Wrong magic value 0x%08lx!", no device), the version
  (1 to 3; else "Version %ld not supported!"), and the device id: 0 is
  a placeholder with no function and ends the probe without an error
  (declined, quietly). A device is then a function sub-node
  "virtio-mmio.<kind>" (Linux's virtio device on the virtio bus; the
  kinds are virtio_ids.h's names: net, block, console, rng, balloon,
  9p, gpu, input, iommu, sound, fs, or "type<N>" for the rest), its
  interface the TVirtioMmioTransport the virtio drivers open
  (Drivers.VirtioPci's OpenVirtioNodeDevice), its properties the
  version, device and vendor ids. The transport's mapping is the
  device driver's own; this driver keeps only the record.

  Built into the kernel (a boot disk may be behind it): the device
  drivers are modules with "sub:virtio-mmio.<kind>" rules.
}
unit Drivers.VirtioMmioBus;

{$mode objfpc}

interface

procedure RegisterVirtioMmioDrivers;

{ The function name for virtio device type DeviceId
  ("virtio-mmio.block"). }
procedure VirtioMmioFunctionName(DeviceId: LongWord; Name: PChar; Capacity: PtrUInt);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Io.TextBuffers,
  Io.Dma,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.DriverStartup,
  Io.PlatformDevices,
  Io.AcpiMatching,
  Io.AcpiPlatformDrivers,
  Io.DeviceTreeBus,
  Io.DeviceTreeMatching,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Debug.Output,
  Drivers.VirtioPci,
  Drivers.VirtioMmioCommandLine;

const
  MagicValueRegister = $000;
  VersionRegister = $004;
  DeviceIdRegister = $008;
  VendorIdRegister = $00C;
  { 'v' | 'i' << 8 | 'r' << 16 | 't' << 24 }
  MmioMagic = $74726976;
  ProbeBytes = $100;

  CommandLineOption = 'virtio_mmio.device';
  CommandLineFunction = 'virtio-mmio-cmdline.device';
  OptionValueCapacity = 96;
  MaximumCommandLineDevices = 16;

type
  PTransportRecord = ^TTransportRecord;
  TTransportRecord = record
    Transport: TVirtioMmioTransport;
    Node: PDeviceNode;
  end;

var
  AcpiMatches: array[0..1] of TDeviceMatch;
  AcpiDescription: TDriverDescription;
  TreeMatches: array[0..1] of TDeviceMatch;
  TreeDescription: TDriverDescription;
  CommandLineMatches: array[0..1] of TDeviceMatch;
  CommandLineDescription: TDriverDescription;

procedure VirtioMmioFunctionName(DeviceId: LongWord; Name: PChar; Capacity: PtrUInt);
begin
  Name[0] := #0;
  AppendText(Name, Capacity, 'virtio-mmio.');
  case DeviceId of
    VirtioDeviceTypeNetwork: AppendText(Name, Capacity, 'net');
    VirtioDeviceTypeBlock: AppendText(Name, Capacity, 'block');
    VirtioDeviceTypeConsole: AppendText(Name, Capacity, 'console');
    VirtioDeviceTypeEntropy: AppendText(Name, Capacity, 'rng');
    VirtioDeviceTypeBalloon: AppendText(Name, Capacity, 'balloon');
    VirtioDeviceType9p: AppendText(Name, Capacity, '9p');
    VirtioDeviceTypeGpu: AppendText(Name, Capacity, 'gpu');
    VirtioDeviceTypeInput: AppendText(Name, Capacity, 'input');
    VirtioDeviceTypeIommu: AppendText(Name, Capacity, 'iommu');
    VirtioDeviceTypeSound: AppendText(Name, Capacity, 'sound');
    VirtioDeviceTypeFs: AppendText(Name, Capacity, 'fs');
  else
    AppendText(Name, Capacity, 'type');
    AppendDecimalText(Name, Capacity, DeviceId);
  end;
end;

procedure SayNode(Node: PDeviceNode; What: PChar; Value: QWord; Hex: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('virtio-mmio');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWrite(What);
  if Hex then
    DebugWriteHex(Value, 8)
  else
    DebugWriteDecimal(Value);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ virtio_mmio_probe for Platform, a device of Node. }
function ProbeTransport(Node: PDeviceNode; Platform: PPlatformDevice): TDeviceStartStatus;
var
  Start: QWord;
  Length: QWord;
  Registers: PByte;
  Magic: LongWord;
  Version: LongWord;
  DeviceId: LongWord;
  VendorId: LongWord;
  Item: PTransportRecord;
  Identity: TSubFunctionIdentity;
  Name: array[0..47] of Char;
begin
  Result := DeviceStartFailed;
  if (Platform = nil) or not PlatformMemoryRange(Platform, 0, Start, Length) or (Length < ProbeBytes) then
  begin
    SetNodeReason(Node, 'no register block');
    Exit;
  end;
  Registers := PByte(MapDeviceMemory(Start, ProbeBytes));
  if Registers = nil then
    Exit;
  Magic := PLongWord(Registers + MagicValueRegister)^;
  Version := PLongWord(Registers + VersionRegister)^;
  DeviceId := PLongWord(Registers + DeviceIdRegister)^;
  VendorId := PLongWord(Registers + VendorIdRegister)^;
  UnmapDeviceMemory(Registers, ProbeBytes);
  if Magic <> MmioMagic then
  begin
    SayNode(Node, 'Wrong magic value 0x', Magic, True);
    SetNodeReason(Node, 'wrong magic value');
    Exit;
  end;
  if (Version < 1) or (Version > 3) then
  begin
    SayNode(Node, 'Version not supported! ', Version, False);
    SetNodeReason(Node, 'version not supported');
    Exit;
  end;
  if DeviceId = 0 then
  begin
    { A placeholder with no function: no error. }
    SetNodeReason(Node, 'a placeholder transport (device id 0)');
    Exit(DeviceStartDeclined);
  end;
  Item := AllocateZeroedKernelMemory(SizeOf(TTransportRecord));
  if Item = nil then
    Exit;
  Item^.Transport.Platform := Platform;
  Item^.Transport.Base := Start;
  Item^.Transport.Length := Length;
  Item^.Transport.Version := Version;
  Item^.Transport.DeviceId := DeviceId;
  Item^.Transport.VendorId := VendorId;
  Node^.DriverContext := Item;
  SetNodeIntegerProperty(Node, 'virtio-mmio.version', Version);
  SetNodeIntegerProperty(Node, 'virtio-mmio.device-id', DeviceId);
  SetNodeIntegerProperty(Node, 'virtio-mmio.vendor-id', VendorId);
  FillMemory(@Identity, SizeOf(Identity), 0);
  VirtioMmioFunctionName(DeviceId, @Name[0], SizeOf(Name));
  CopyText(@Identity.Name[0], @Name[0], SizeOf(Identity.Name));
  Item^.Node := CreateSubFunctionNode(Node, 'virtio', Identity, @Name[0], @Item^.Transport);
  if Item^.Node <> nil then
  begin
    SetNodeIntegerProperty(Item^.Node, 'virtio.device-id', DeviceId);
    SetNodeIntegerProperty(Item^.Node, 'virtio.vendor-id', VendorId);
    SetNodeIntegerProperty(Item^.Node, 'virtio-mmio.version', Version);
  end;
  Result := DeviceStartOk;
end;

function StopTransport(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  { The device's driver stopped first (its node is below). }
  Result := True;
end;

procedure RemoveTransport(Node: PDeviceNode);
begin
  if Node^.DriverContext <> nil then
    FreeKernelMemory(Node^.DriverContext);
  Node^.DriverContext := nil;
end;

function StartAcpiTransport(Node: PDeviceNode): TDeviceStartStatus;
begin
  Result := ProbeTransport(Node, Io.AcpiPlatformDrivers.PlatformDeviceOfNode(Node));
end;

function StartTreeTransport(Node: PDeviceNode): TDeviceStartStatus;
begin
  Result := ProbeTransport(Node, Io.DeviceTreeBus.PlatformDeviceOfNode(Node));
end;

function StartCommandLineTransport(Node: PDeviceNode): TDeviceStartStatus;
begin
  Result := ProbeTransport(Node, PPlatformDevice(SubFunctionInterface(Node)));
end;

{ vm_cmdline_set for each virtio_mmio.device= option. }
procedure RegisterCommandLineDevices;
var
  Occurrence: LongWord;
  Value: array[0..OptionValueCapacity - 1] of Char;
  Parsed: TVirtioMmioCommandLineDevice;
  NextId: LongInt;
  Platform: TPlatformDevice;
  Added: PPlatformDevice;
  Identity: TSubFunctionIdentity;
  Instance: array[0..31] of Char;
  Node: PDeviceNode;
begin
  NextId := 0;
  Occurrence := 0;
  while (Occurrence < MaximumCommandLineDevices) and
        GetKernelOptionValueAt(CommandLineOption, Occurrence, @Value[0], SizeOf(Value)) do
  begin
    Inc(Occurrence);
    if not ParseVirtioMmioDevice(@Value[0], Parsed) then
    begin
      DebugBeginMessage;
      DebugWriteTag('virtio-mmio');
      DebugWrite('refused virtio_mmio.device=');
      DebugWriteLine(@Value[0]);
      DebugEndMessage;
      Continue;
    end;
    if Parsed.HasId then
      NextId := Parsed.Id;
    FillMemory(@Platform, SizeOf(Platform), 0);
    Platform.DeviceTreeNode := NoDeviceTreeNode;
    CopyText(@Platform.HardwareId[0], 'virtio-mmio', SizeOf(Platform.HardwareId));
    Instance[0] := #0;
    AppendText(@Instance[0], SizeOf(Instance), 'virtio-mmio.');
    if NextId < 0 then
    begin
      AppendText(@Instance[0], SizeOf(Instance), '-');
      AppendDecimalText(@Instance[0], SizeOf(Instance), QWord(-Int64(NextId)));
    end
    else
      AppendDecimalText(@Instance[0], SizeOf(Instance), QWord(NextId));
    Platform.Path[0] := #0;
    AppendText(@Platform.Path[0], SizeOf(Platform.Path), 'virtio-mmio-cmdline/');
    AppendText(@Platform.Path[0], SizeOf(Platform.Path), @Instance[0]);
    Platform.Status := DeviceStatusPresent or DeviceStatusFunctioning;
    Platform.Resources.MemoryCount := 1;
    Platform.Resources.Memory[0].Start := Parsed.Base;
    Platform.Resources.Memory[0].Length := Parsed.Size;
    Platform.Resources.Memory[0].BusStart := Parsed.Base;
    Platform.Resources.InterruptCount := 1;
    Platform.Resources.Interrupts[0].Number := Parsed.Interrupt;
    { An IRQ resource with no flags: the default trigger (an ISA IRQ
      below 16 as the overrides say, else edge, high). }
    Platform.Resources.Interrupts[0].IsIsaIrq := Parsed.Interrupt < 16;
    Platform.Resources.Interrupts[0].Shared := True;
    SetDefaultDmaAttributes(Platform.Dma);
    Platform.DriverName := 'virtio-mmio';
    DebugBeginMessage;
    DebugWriteTag('virtio-mmio');
    DebugWrite('Registering device ');
    DebugWrite(@Instance[0]);
    DebugWrite(' at 0x');
    DebugWriteHex(Parsed.Base, 1);
    DebugWrite('-0x');
    DebugWriteHex(Parsed.Base + Parsed.Size - 1, 1);
    DebugWrite(', IRQ ');
    DebugWriteDecimal(Parsed.Interrupt);
    DebugWriteLine('.');
    DebugEndMessage;
    Inc(NextId);
    if not AddPlatformDevice(Platform) then
      Continue;
    Added := PlatformDeviceAt(PlatformDeviceCount - 1);
    FillMemory(@Identity, SizeOf(Identity), 0);
    CopyText(@Identity.Name[0], CommandLineFunction, SizeOf(Identity.Name));
    Node := CreateSubFunctionNode(DeviceTreeRoot, @Instance[0], Identity, @Instance[0], Added);
    if Node <> nil then
      Added^.DeviceNode := Node;
  end;
end;

procedure RegisterVirtioMmioDrivers;
begin
  AcpiMatches[0] := AcpiIdMatch(DeviceBusAcpi, 'LNRO0005', nil);
  AcpiMatches[1] := EndOfMatches;
  RegisterBusDriver(AcpiDescription, DeviceBusAcpi, 'virtio-mmio', @AcpiMatches[0], DeviceServiceIoSystem,
    @StartAcpiTransport);
  AcpiDescription.StopDevice := @StopTransport;
  AcpiDescription.RemoveDevice := @RemoveTransport;

  FillCompatibleMatches(TreeMatches, ['virtio,mmio']);
  RegisterBusDriver(TreeDescription, DeviceBusDeviceTree, 'virtio-mmio-of', @TreeMatches[0],
    DeviceServiceIoSystem, @StartTreeTransport);
  TreeDescription.StopDevice := @StopTransport;
  TreeDescription.RemoveDevice := @RemoveTransport;

  CommandLineMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, CommandLineFunction, 0, nil);
  CommandLineMatches[1] := EndOfMatches;
  RegisterBusDriver(CommandLineDescription, DeviceBusSubFunction, 'virtio-mmio-cmdline', @CommandLineMatches[0],
    DeviceServiceIoSystem, @StartCommandLineTransport);
  CommandLineDescription.StopDevice := @StopTransport;
  CommandLineDescription.RemoveDevice := @RemoveTransport;

  RegisterDriverStartup(DriverStageBuses, @RegisterCommandLineDevices);
end;

end.
