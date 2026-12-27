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
  I/O system startup.

  Brings up device discovery and storage in dependency order, in two
  steps. The first, InitializePlatformTables, reads what the firmware
  describes:

    1. ACPI tables (needed to find PCI configuration space and the
       processors)
    2. Interrupt routing (the I/O APICs from the MADT)

  Then the other processors are started (Kernel.SecondaryProcessors), so
  device interrupts can be spread over them, and InitializeBuses goes on:

    1. Input devices (keyboard, serial port), attached to the console,
       and a device tree's watchdog (the Pi 5's), armed before any bus
       bring-up can hang the machine
    2. PCI enumeration (the Pi 5's PCIe root complexes bring their links
       up and add their functions; then RP1 presents its peripherals)

  Kernel.Startup then loads the ACPI namespace (Io.AcpiNamespace: the
  AML, and with it PCI interrupt routing), which needs PCI configuration
  space, and InitializeIoSystem finishes:

    1. Serial ports, storage, sound, network and USB drivers; storage
       registers whole-disk block devices, with the statistics filter on
       each disk
    2. Partition tables, which register partition block devices
    3. Device objects for all of them (/dev/disk0, /dev/disk0p1, ...)
    4. File systems, which mount every recognizable volume
    5. Firmware files the drivers asked for (Io.Firmware), now that the
       system volume is there

  Runs in phase 1 because drivers sleep, wait and take mutexes.
}
unit Io.Startup;

{$mode objfpc}

interface

uses
  Boot.Information;

procedure InitializePlatformTables(const BootInformation: TBootInformation);
procedure InitializeBuses;
{ After the IOMMU (Kernel.Startup): the drivers that need only the
  buses start (bridges, a watchdog, RP1). }
procedure StartBusDrivers;
procedure InitializeIoSystem;
{ Which keyboards the keys came from (the input test checks both). }
procedure WriteKeyboardSummary;

implementation

uses
  Io.InputEvents,
  Io.Gamepads,
  Io.PciMessageInterrupts,
  Io.LiveMedium,
  Firmware.Acpi,
  Io.Pci,
  Memory.Layout,
  Firmware.DeviceTree,
  Io.DeviceTreeDevices,
  Io.PciResources,
  Io.PciSizes,
  Io.PciPortWindow,
  Io.BlockDevice,
  Io.Partitions,
  Drivers.RamDisk,
  Wireless.Thread,
  Io.Firmware,
  FileSystem.Volumes,
  Io.DiskArrival,
  Debug.Output,
  Io.InterruptRouting,
  Drivers.SerialDevice,
  Io.ConsoleInput,
  Drivers.DiskDevices,
  Io.PartitionRescan,
  Drivers.DiskStatistics,
  Io.Watchdog,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.DeviceStopping,
  Io.DeviceRecovery,
  Io.HealthReporters,
  Io.RequestWatchdog,
  Modules.BootSet,
  Io.RuntimePower,
  Io.PciPower,
  Io.SubFunctions,
  Io.DeviceComposites,
  Io.ClassDevices,
  Io.EntropySources,
  Io.BuiltinDrivers,
  Io.DevicesDevice,
  Io.HardwareErrorsDevice,
  Io.PciBus,
  Io.DeviceTreeBus,
  Io.PciHotplug,
  Io.DriverStartup,
  Abi.SystemCalls;

procedure ScanAllDisksForPartitions;
var
  DeviceIndex: Integer;
  WholeDiskCount: Integer;
  Device: PBlockDevice;
begin
  { Partition devices are appended while scanning, so only look at the
    devices that existed beforehand. }
  WholeDiskCount := BlockDeviceCount;
  for DeviceIndex := 0 to WholeDiskCount - 1 do
  begin
    Device := BlockDeviceAt(DeviceIndex);
    if not BlockDeviceIsPartition(Device) then
      ScanPartitions(Device);
  end;
end;

procedure InitializeInputDevices;
var
  SerialByInterrupt: Boolean;
begin
  InitializeInputEvents;
  InitializeGamepads;
  SerialByInterrupt := InitializeSerialDevice;
  if SerialByInterrupt then
    AttachConsoleInput('serial0');
  { The virtual game pads' injector, the PS/2 keyboard (attached to the
    console) and mouse. }
  RunDriverStartup(DriverStageInput);
  DebugBeginMessage;
  DebugWriteTag('input');
  if SerialByInterrupt then
    DebugWriteLine('Serial console input from /dev/serial0, interrupt driven')
  else
    DebugWriteLine('Serial console input is polled');
  DebugEndMessage;
end;

procedure WriteDeviceTreeSummary(DeviceCount: Integer);
var
  Model: PChar;
begin
  DebugBeginMessage;
  DebugWriteTag('dt');
  DebugWrite('Device tree');
  Model := DeviceTreeModel;
  if Model <> nil then
  begin
    DebugWrite(' of ');
    DebugWrite(Model);
  end;
  DebugWrite(': ');
  DebugWriteDecimal(DeviceCount);
  DebugWriteLine(' platform devices');
  DebugEndMessage;
end;

procedure InitializePlatformTables(const BootInformation: TBootInformation);
begin
  InitializeAcpi(BootInformation.AcpiRootPointer);
  WriteAcpiSummary;
  { A native boot's device tree (the HAL took it already on AArch64). }
  if (BootInformation.DeviceTreePhysicalBase <> 0) and
     UseDeviceTree(PhysicalToVirtual(BootInformation.DeviceTreePhysicalBase)) then
    WriteDeviceTreeSummary(EnumerateDeviceTreeDevices);
  InitializeInterruptRouting;
end;

var
  { A device tree's watchdog policy runs from InitializeBuses on. }
  WatchdogPolicyStarted: Boolean;

procedure InitializeBuses;
begin
  { The drivers' routines for the start-up's stages, the input devices'
    first. }
  RegisterBuiltinDriverStartups;
  { The boot set (storage, USB, PS/2 when they are modules): linked
    before the first stage, their entries wait for their stages, the
    input devices' (PS/2) next. }
  LinkBootSet;
  InitializeInputDevices;
  { The device manager and its drivers before the buses make nodes;
    /dev/devices with them. }
  InitializeDeviceManager;
  InitializeDeviceStopping;
  { The recovery ladder (migration phase 9) and its thread. }
  InitializeDeviceRecovery;
  StartDeviceRecovery;
  { Health reporters, and driver.inject='s rules. }
  InitializeHealthReporters;
  InitializeRequestWatchdog;
  { Runtime power's thread, before the buses' nodes take part
    (migration phase 4a). }
  InitializeRuntimePower;
  InitializePciPower;
  { Function sub-nodes and composite nodes (migration phase 3a). }
  InitializeSubFunctions;
  InitializeDeviceComposites;
  { The newer classes' devices (migration phase 3b). }
  InitializeClassDevices;
  RegisterBuiltinDrivers;
  { The boot set's drivers, after the built-in ones (disk names keep
    their order: Io.BuiltinDrivers). }
  RunDriverStartup(DriverStageRegistration);
  InitializeDevicesDevice;
  InitializeHardwareErrorsDevice;
  InitializePciHotplug;
  InitializePci;
  { A device tree's devices: nodes, their links, and their drivers
    started. The watchdog (the Pi 5's) first, armed before any bus is
    brought up, so a bring-up that hangs the machine resets it; root
    complexes that are not ECAM (the Raspberry Pi 5's) add their
    functions as their nodes start. }
  CreateDeviceTreeNodes;
  MarkDeviceServiceReady(DeviceServicePlatform);
  WatchdogPolicyStarted := WatchdogIsPresent;
  { After a native boot nobody gave the devices addresses yet. }
  AssignPciResources;
  { The BARs' sizes for the hardware report, before any driver uses
    a device (measuring switches its decoding off for a moment). }
  RecordPciSizes;
  WritePciSummary;
  { A node for every function; drivers bind to them as the services
    they need start. }
  CreatePciDeviceNodes(False);
  { Suspend to RAM: configuration space first, then the MSI-X tables. }
  RegisterPciPowerHandler;
  RegisterMessageInterruptPowerHandler;
end;

procedure StartBusDrivers;
begin
  { The Pi 5's south bridge (Drivers.Rp1): its peripherals become
    platform devices with working memory and interrupts before any
    driver binds them. }
  MarkDeviceServiceReady(DeviceServiceBuses);
  { RP1 reported when missing, the processor's own sensor where no
    driver binds one (Intel's), the IOMMU self test's device reported
    when it did not start. }
  RunDriverStartup(DriverStageBuses);
  { The processor's random number generator as an entropy source. }
  RegisterProcessorEntropySource;
end;

procedure InitializeIoSystem;
begin
  { The Raspberry Pi's firmware first: the drivers ask it for clocks and
    addresses (Drivers.RaspberryPiBoard: the board's information, the
    ARM clock's scaling, its thermal limit and the fan). }
  RunDriverStartup(DriverStageBoardFirmware);
  { The hardware watchdog as early as it can be found (the Pi 3/4's
    needs the mailbox), armed if the options or its driver say so;
    a device tree's is armed already (InitializeBuses), a PCI one
    (Drivers.I6300EsbWatchdog) started with the buses. }
  if not WatchdogPolicyStarted then
  begin
    if not WatchdogIsPresent then
      RunDriverStartup(DriverStageWatchdog)
    else
      PassDriverStartup(DriverStageWatchdog);
    StartWatchdogPolicy;
  end
  else
    PassDriverStartup(DriverStageWatchdog);
  { The PCI I/O space window (AArch64: from the root bridge's _CRS). }
  InitializePciPortWindow;
  { Serial ports for programs (the console's stays the kernel's): the
    ACPI namespace and device tree describe them, PCs' COM ports are
    probed. }
  RunDriverStartup(DriverStageSerialPorts);
  InitializeBlockDevices;
  RegisterBlockIoPowerHandler;
  { The image a network boot brought (ramdisk0), the system volume. }
  InitializeRamDisk;
  { What the drivers below the PCI ones need: the 802.11 layer's thread,
    the USB hub and class drivers (before xHCI enumerates). }
  StartWirelessLayer;
  { The USB drivers (with the device manager, which matches the nodes
    of the devices xHCI finds against them; among equal ranks the
    earlier registered is tried first). }
  RunDriverStartup(DriverStageUsbDrivers);
  { The drivers of the I/O system (Io.BuiltinDrivers, in that order):
    the ACPI GPIO controllers laptop touch devices' attention lines go
    through, the ACPI I2C controllers (AMD's DesignWare ones), then the
    PCI ones: disks (the boot volume's first), sound, network and
    wireless cards, LPSS I2C, xHCI, USB4, SD hosts; then HID over I2C
    (the devices on the controllers, nodes the controllers made, their
    GPIO controllers waited for by their links), the Pi 4's ACPI GENET,
    the ACPI xHCI and SD hosts. }
  MarkDeviceServiceReady(DeviceServiceIoSystem);
  { (A device tree's HDMI audio, GEM, DesignWare USB3 and SD hosts
    started with them, after the PCI ones of their kinds; the Pi 4's
    ACPI GENET, xHCI and SD hosts likewise, as ACPI nodes.) What a
    TPlatformDriver binds the old way (a platform device with no node)
    is left to the stage below: GENET adapters, the simulated radio,
    platform xHCI controllers, USB4 and platform SD hosts with no node,
    in that order (Io.BuiltinDrivers). }
  RunDriverStartup(DriverStageIoSystemStarted);
  AttachDiskStatistics;
  ScanAllDisksForPartitions;
  InitializeDiskDevices;
  InitializePartitionRescan;

  InitializeFileSystems;
  { A live system's volume writes to memory from the start. }
  PrepareLiveMedium;
  MountAllVolumes;
  { Firmware drivers asked for comes from /lib/firmware on the system
    volume, now mounted. }
  DeliverRequestedFirmware;
  { Disks found from now on (USB disks plugged in) are brought up one by
    one as they come. }
  EnableDiskArrival;
end;

procedure WriteKeyboardSummary;
begin
  DebugBeginMessage;
  DebugWriteTag('input');
  DebugWrite('keys pressed: PS/2 ');
  DebugWriteDecimal(ReadKeyboardCounter(KeyboardCounterPs2Keys));
  DebugWrite(', USB ');
  DebugWriteDecimal(ReadKeyboardCounter(KeyboardCounterUsbKeys));
  DebugWrite(' (repeated ');
  DebugWriteDecimal(ReadKeyboardCounter(KeyboardCounterUsbRepeats));
  DebugWrite(', lights reports ');
  DebugWriteDecimal(ReadKeyboardCounter(KeyboardCounterLightsReports));
  DebugWriteLine(')');
  DebugEndMessage;
end;

end.
