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
  The drivers built into the kernel, registered with the device manager
  before the buses make their nodes (migration phase 1: the PCI ones and
  the device tree's).

  Among the nodes that may start at once the device manager starts the
  earliest registered driver's first, so this list is the start order
  the old Io.Startup calls had, and with it the device names: the boot
  volume's disk first (an AHCI port on x86-64 PCs and QEMU's q35, a
  virtio disk on QEMU's AArch64 virt machine, whose firmware cannot
  boot from AHCI), built-in sound before the rest, the network cards in
  their old order (eth0, eth1, ...), SD host controllers last among the
  disks.

  A device tree's platform devices start first (DeviceServicePlatform,
  before the PCI buses are brought up): the watchdog before anything,
  so a bring-up that hangs the machine resets it, the kernel's own
  parts, the firmware's mailbox and the serial ports, then the PCIe
  hosts that are not ECAM (the Pi 5's). Their drivers that need the I/O
  system come after the PCI ones of their kind, in the old order: HDMI
  audio and the GEM after the PCI cards, the DesignWare USB3 blocks
  after PCI xHCI, the SD hosts last.

  The drivers that also run at points of the start-up (input devices,
  the board's firmware, serial ports, the USB class drivers before xHCI
  enumerates, devices with no node, their own threads) have their
  routines registered here by stage (Io.DriverStartup), in the order
  the old direct calls of Io.Startup and Kernel.Startup had; the core
  names no driver.

  A driver that is a module (kernel/modules.list) is named here only
  under its define, BUILTIN_NAME: built into the kernel (BUILTIN=) it
  is registered here as before, otherwise the module loader calls the
  same routines when it links the module (docs/architecture/
  module-loader.md). builtin-modules.inc, which scripts/build-modules.py
  writes, says which are built in; interface-units.inc names the KPI
  and library units, which the kernel carries for its modules whether
  its own code uses them or not.
}
unit Io.BuiltinDrivers;

{$mode objfpc}
{$i builtin-modules.inc}

interface

{ The drivers' start routines by stage (Io.DriverStartup), before the
  first stage (the input devices) runs. }
procedure RegisterBuiltinDriverStartups;
procedure RegisterBuiltinDrivers;

implementation

uses
  { First, so that the drivers' own names below win over a KPI unit's
    of the same name. }
{$i interface-units.inc}
  Drivers.K10Temp,
  Drivers.VirtioRng,
  Drivers.IprocRng200,
  Io.AcpiCoreDrivers,
  Drivers.Ps2Nodes,
  Drivers.Bcm2835Watchdog,
  Drivers.DeviceTreePlatform,
  Drivers.VideoCoreMailbox,
  Drivers.SerialPortDiscovery,
  Drivers.BrcmPcie,
  Drivers.Bcm2712Dma,
  Drivers.Rp1Fan,
  Drivers.Rp1Pwm,
  Drivers.HdmiAudio,
  Drivers.CadenceGem,
  Drivers.AmdGpio,
  Drivers.GpioSimulator,
  Drivers.UcsiAcpi,
  Drivers.AcpiWmi,
  Drivers.AsusWmi,
  Drivers.WmiBinaryMof,
  Drivers.AcerWireless,
  Drivers.TpmCrbAcpi,
  Drivers.TpmTisAcpi,
  Drivers.MeiPci,
  Drivers.IntelVirtualButtons,
  Drivers.SocButtons,
  Drivers.AcpiFan,
  Drivers.Int3403,
  Drivers.Int3400,
  Drivers.ProcessorThermal,
  Drivers.AcerWmi,
  Drivers.IntelGpio,
  Drivers.DesignWareI2c,
  Drivers.I2cHid,
  Drivers.HidSensorHub,
  Drivers.Genet,
  Drivers.PciBridge,
  Drivers.I6300EsbWatchdog,
  Drivers.RuntimePowerTest,
  Drivers.Rp1,
{$ifdef CPUX86_64}
  Iommu.EduSelfTest,
  Drivers.IntelGpu,
{$endif}
  Drivers.Ahci,
  Drivers.VirtioBlock,
  Drivers.Nvme,
  Drivers.VirtioNet,
  Drivers.HdAudio,
  Drivers.ChromeEcCellDrivers,
  Drivers.Ac97,
  Drivers.AcpPdm,
  Drivers.E1000,
  Drivers.Rtl8139,
  Drivers.Rtl8168,
  Drivers.Rtl8125,
  Drivers.IntelWireless,
  Drivers.RealtekWireless,
  Drivers.RealtekWirelessAc,
  Drivers.MediatekWireless,
  Drivers.AtherosWireless,
  Drivers.SimulatedRadioNode,
  Drivers.IntelLpssI2c,
  Drivers.I801Smbus,
  Drivers.Xhci,
  Drivers.Usb4HostInterface,
  Drivers.Sdhci,
  Drivers.BochsDisplay,
  Drivers.VirtioGpu,
  AmdGpu.Probe,
  Drivers.VirtualGamepads,
  Drivers.Ps2Keyboard,
  Drivers.Ps2Mouse,
  Drivers.CoreTemp,
  Drivers.RaspberryPiBoard,
  Drivers.SerialPorts,
  Drivers.UsbBus,
  Drivers.UsbHubs,
  Drivers.UsbStorage,
  Drivers.UsbGamepads,
  Drivers.QmkKeyboardBacklight,
  Drivers.UsbHid,
{$ifdef BUILTIN_USB_AUDIO}
  Drivers.UsbAudio,
{$endif}
  Drivers.BluetoothUsb,
{$ifdef BUILTIN_USB_VIDEO}
  Drivers.UsbVideo,
{$endif}
  Drivers.RtsxUsb,
  Drivers.UsbIsoTestBinding,
  Drivers.SimulatedRadio,
  Usb4.ConnectionManager,
  Drivers.NetworkCards,
  Drivers.FrameworkPlatform,
  Drivers.AmdPmc,
  Usb4.Domains,
  Drivers.UsbReport,
  Usb4.Report,
  Drivers.HdAudio.CodecReport,
  AmdGpu.Report,
  Bluetooth.HidHost,
  Relay.UsbDevices,
  Relay.VirtualUsb,
  Io.DriverStartup;

{ Start routines whose results the start-up never looked at. }

procedure StartPs2Mouse;
begin
  InitializePs2Mouse;
end;

procedure StartBcm2835Watchdog;
begin
  InitializeBcm2835Watchdog;
end;

procedure StartSerialPorts;
begin
  InitializeSerialPorts;
end;

procedure StartGenetAdapters;
begin
  InitializeGenetAdapters;
end;

procedure StartSimulatedRadio;
begin
  InitializeSimulatedRadio;
end;

procedure StartXhciPlatformControllers;
begin
  StartPlatformXhciControllers;
end;

procedure StartSdhciPlatformControllers;
begin
  StartPlatformSdhciControllers;
end;

procedure RegisterBuiltinDriverStartups;
begin
  { Input devices, after the serial console's input. }
  RegisterDriverStartup(DriverStageInput, @InitializeVirtualGamepads);
  RegisterDriverStartup(DriverStageInput, @StartPs2Keyboard);
  RegisterDriverStartup(DriverStageInput, @StartPs2Mouse);
  { With the buses: RP1 reported when missing, the processor's own
    sensor where no driver binds one (Intel's). }
  RegisterDriverStartup(DriverStageBuses, @ReportMissingRp1);
  RegisterDriverStartup(DriverStageBuses, @StartCoreTemperatureSensor);
{$ifdef CPUX86_64}
  RegisterDriverStartup(DriverStageBuses, @ReportIommuSelfTestNotStarted);
{$endif}
  { The Raspberry Pi's firmware, its board and clocks. }
  RegisterDriverStartup(DriverStageBoardFirmware, @StartRaspberryPiBoard);
  { The Pi 3/4's watchdog (it needs the mailbox), when no other is. }
  RegisterDriverStartup(DriverStageWatchdog, @StartBcm2835Watchdog);
  { Serial ports for programs: the ACPI namespace and device tree
    describe them, PCs' COM ports are probed. }
  RegisterDriverStartup(DriverStageSerialPorts, @StartSerialPorts);
  { The USB drivers, with the device manager, which matches the nodes
    of the devices xHCI finds against them (among equal ranks the
    earlier registered is tried first). }
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbDeviceDriver);
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbHubDriver);
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbStorageDriver);
  { Before the HID driver: a game pad's X and Y are no pointer, a
    Framework module's raw HID interface is its backlight. }
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbGamepadDriver);
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterQmkBacklightDriver);
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbHidDriver);
{$ifdef BUILTIN_USB_AUDIO}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbAudioDriver);
{$endif}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbBluetoothDriver);
{$ifdef BUILTIN_USB_VIDEO}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbVideoDriver);
{$endif}
  { Realtek's USB card readers (rtsx_usb). }
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterRtsxUsbDriver);
  { A test driver's built-in half (driver.test=usb): QEMU's USB audio
    device bound at boot as a dual-mode driver's device. }
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbIsoTestDriver);
  { Devices with no node (the old way), after the I/O system's drivers:
    GENET adapters; with the simradio option the simulated radio (after
    the cards: wlan0 stays the first card's); platform xHCI controllers;
    USB4 after NVMe and xHCI, whose drivers take what a PCIe tunnel
    brings (in a thread of its own); platform SD hosts after the other
    disks. }
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartGenetAdapters);
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartSimulatedRadio);
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartXhciPlatformControllers);
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartUsb4);
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartSdhciPlatformControllers);
  { A thread per xHCI controller (each ends with its driver's stop). }
  RegisterDriverStartup(DriverStageThreads, @StartUsbPortWatchers);
  { The virtual USB devices of the user-mode USB drivers' tests
    (driver.test=usb-virtual). }
  RegisterDriverStartup(DriverStageTestDevices, @StartVirtualUsbDevicesIfAsked);
end;

procedure RegisterBuiltinDrivers;
begin
  { The ethernet library's debug shell command. }
  RegisterNetworkCardCommands;
  { The platform thread's providers (Power.PlatformProviders): the
    Framework laptops' embedded controller, AMD's PMC as the low-power
    idle device, the USB4 controls. }
  RegisterFrameworkPlatform;
  RegisterAmdPmcIdle;
  RegisterUsb4PlatformControls;
  { The drivers' readers for the hardware report (Io.HardwareReports). }
  RegisterUsbReports;
  RegisterUsb4Reports;
  RegisterCodecReports;
  RegisterAmdGpuReports;
  { The Bluetooth stack's HID profile (Bluetooth.ProfileDrivers). }
  RegisterBluetoothHidProfile;
  { The USB bus's side of the user-mode driver relay (Relay.Buses). }
  RegisterRelayUsbBackend;
  { With the platform's devices (a device tree's). The mailbox's
    registers its ACPI driver too (with the ACPI drivers below). }
  RegisterBcm2835WatchdogDriver;
  RegisterDeviceTreePlatformDrivers;
  RegisterVideoCoreMailboxDriver;
  RegisterDeviceTreeSerialDrivers;
  RegisterBrcmPcieDriver;
  RegisterBcm2712DmaDriver;
  RegisterRp1FanDriver;
  RegisterRp1PwmDrivers;
  { With the buses (Io.Startup.InitializeBuses, after the IOMMU). }
  RegisterPciBridgeDriver;
  { ACPI devices, bound as their nodes are made (Io.AcpiBus), after the
    namespace is loaded. }
  RegisterAcpiCoreDrivers;
  RegisterPs2NodeHooks;
  RegisterSerialPortDrivers;
  RegisterI6300EsbWatchdogDriver;
  RegisterRuntimePowerTestDriver;
  RegisterK10TempDriver;
  RegisterRp1Driver;
{$ifdef CPUX86_64}
  RegisterIommuSelfTestDriver;
{$endif}
  { With the I/O system: the ACPI GPIO and I2C controllers first (the
    touch devices' lines and buses), then the PCI drivers. }
  RegisterAmdGpioDriver;
  RegisterGpioSimulatorDriver;
  RegisterIntelGpioDriver;
  RegisterDesignWareI2cDriver;
  RegisterUcsiAcpiDriver;
  RegisterAcpiWmiDriver;
  RegisterAsusWmiDriver;
  RegisterWmiBinaryMofDriver;
  RegisterAcerWirelessDriver;
  RegisterTpmCrbDriver;
  RegisterTpmTisDriver;
  RegisterMeiPciDriver;
  RegisterIntelVirtualButtonsDriver;
  RegisterSocButtonsDriver;
  RegisterAcpiFanDriver;
  RegisterInt3403Driver;
  RegisterInt3400Driver;
  RegisterProcessorThermalDriver;
  RegisterAcerWmiDriver;
{$ifdef CPUAARCH64}
  RegisterVirtioBlockDriver;
  RegisterAhciDriver;
{$else}
  RegisterAhciDriver;
  RegisterVirtioBlockDriver;
{$endif}
  RegisterNvmeDriver;
  RegisterVirtioNetDriver;
  RegisterVirtioRngDriver;
  RegisterIprocRng200Driver;
  RegisterHdAudioDriver;
  RegisterChromeEcCellDrivers;
  RegisterAc97Driver;
  { After HD Audio, so the codec's input stays /dev/audioin. }
  RegisterAcpMicrophoneDriver;
  RegisterE1000Driver;
  RegisterRtl8139Driver;
  RegisterRtl8168Driver;
  RegisterRtl8125Driver;
  RegisterIntelWirelessDriver;
  RegisterRealtekWirelessDriver;
  RegisterRealtekWirelessAcDriver;
  RegisterMediatekWirelessDriver;
  RegisterAtherosWirelessDriver;
  { The tests' simulated radio node (FPOS0003), after the real cards. }
  RegisterSimulatedRadioNodeDriver;
  RegisterIntelLpssI2cDriver;
  RegisterI801SmbusDriver;
  RegisterXhciDriver;
  RegisterUsb4HostInterfaceDriver;
  { After the other disks, so their names stay as they were (the ACPI
    SD hosts' driver with the PCI one). }
  RegisterSdhciDriver;
  { Devices on I2C controllers (nodes the controllers make as they
    start); the Pi 4's ACPI GENET after the PCI network cards. }
  RegisterI2cHidDriver;
  RegisterHidSensorHubDriver;
  RegisterGenetDriver;
  { A device tree's, after the PCI ones of their kinds. }
  RegisterHdmiAudioDriver;
  RegisterCadenceGemDriver;
  RegisterDwc3Driver;
  RegisterDeviceTreeSdhciDriver;
  { With the displays (Drivers.Displays). }
  RegisterBochsDisplayDriver;
{$ifdef CPUX86_64}
  RegisterIntelGpuDriver;
{$endif}
  RegisterVirtioGpuDriver;
  RegisterAmdGpuDriver;
end;

end.
