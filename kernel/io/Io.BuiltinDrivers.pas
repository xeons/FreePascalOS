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
{$ifdef BUILTIN_K10TEMP}
  Drivers.K10Temp,
{$endif}
{$ifdef BUILTIN_VIRTIO_RNG}
  Drivers.VirtioRng,
{$endif}
{$ifdef BUILTIN_IPROC_RNG200}
  Drivers.IprocRng200,
{$endif}
  Io.AcpiCoreDrivers,
  Drivers.VirtioMmioBus,
{$ifdef BUILTIN_I8042}
  Drivers.Ps2Nodes,
{$endif}
  Drivers.Bcm2835Watchdog,
  Drivers.DeviceTreePlatform,
  Drivers.VideoCoreMailbox,
  Drivers.SerialPortDiscovery,
  Drivers.BrcmPcie,
  Drivers.Bcm2712Dma,
  Drivers.Rp1Fan,
  Drivers.BrcmstbGpio,
  Drivers.FixedRegulator,
  Drivers.Rp1Pwm,
{$ifdef BUILTIN_HDMI_AUDIO}
  Drivers.HdmiAudio,
{$endif}
{$ifdef BUILTIN_VC4}
  Drivers.Vc4Kms,
{$endif}
{$ifdef BUILTIN_CADENCE_GEM}
  Drivers.CadenceGem,
{$endif}
{$ifdef BUILTIN_AMD_GPIO}
  Drivers.AmdGpio,
{$endif}
  Drivers.GpioSimulator,
{$ifdef BUILTIN_UCSI_ACPI}
  Drivers.UcsiAcpi,
{$endif}
{$ifdef BUILTIN_ACPI_WMI}
  Drivers.AcpiWmi,
{$endif}
{$ifdef BUILTIN_ASUS_WMI}
  Drivers.AsusWmi,
{$endif}
{$ifdef BUILTIN_WMI_BMOF}
  Drivers.WmiBinaryMof,
{$endif}
{$ifdef BUILTIN_ACER_WIRELESS}
  Drivers.AcerWireless,
{$endif}
{$ifdef BUILTIN_TPM_CRB}
  Drivers.TpmCrbAcpi,
{$endif}
{$ifdef BUILTIN_TPM_TIS}
  Drivers.TpmTisAcpi,
{$endif}
{$ifdef BUILTIN_MEI}
  Drivers.MeiPci,
{$endif}
{$ifdef BUILTIN_INTEL_VBTN}
  Drivers.IntelVirtualButtons,
{$endif}
{$ifdef BUILTIN_SOC_BUTTON_ARRAY}
  Drivers.SocButtons,
{$endif}
{$ifdef BUILTIN_ACPI_FAN}
  Drivers.AcpiFan,
{$endif}
{$ifdef BUILTIN_INT3403}
  Drivers.Int3403,
{$endif}
{$ifdef BUILTIN_INT3400}
  Drivers.Int3400,
{$endif}
{$ifdef BUILTIN_PROC_THERMAL}
  Drivers.ProcessorThermal,
{$endif}
{$ifdef BUILTIN_ACER_WMI}
  Drivers.AcerWmi,
{$endif}
{$ifdef BUILTIN_INTEL_GPIO}
  Drivers.IntelGpio,
{$endif}
{$ifdef BUILTIN_DESIGNWARE_I2C}
  Drivers.DesignWareI2c,
{$endif}
{$ifdef BUILTIN_I2C_HID}
  Drivers.I2cHid,
{$endif}
{$ifdef BUILTIN_HID_SENSOR_HUB}
  Drivers.HidSensorHub,
{$endif}
  Drivers.Genet,
  Drivers.PciBridge,
  Drivers.I6300EsbWatchdog,
{$ifdef BUILTIN_RUNTIME_POWER_TEST}
  Drivers.RuntimePowerTest,
{$endif}
  Drivers.Rp1,
{$ifdef CPUX86_64}
  Iommu.EduSelfTest,
  Iommu.VirtioDomains,
{$endif}
{$ifdef BUILTIN_INTEL_GPU}
  Drivers.IntelGpu,
{$endif}
{$ifdef BUILTIN_AHCI}
  Drivers.Ahci,
{$endif}
{$ifdef BUILTIN_VIRTIO_BLK}
  Drivers.VirtioBlock,
{$endif}
{$ifdef BUILTIN_NVME}
  Drivers.Nvme,
{$endif}
{$ifdef BUILTIN_VIRTIO_NET}
  Drivers.VirtioNet,
{$endif}
{$ifdef BUILTIN_HD_AUDIO}
  Drivers.HdAudio,
{$endif}
{$ifdef BUILTIN_FRAMEWORK_PLATFORM}
  Drivers.ChromeEcCellDrivers,
{$endif}
{$ifdef BUILTIN_AC97}
  Drivers.Ac97,
{$endif}
{$ifdef BUILTIN_ACP_PDM}
  Drivers.AcpPdm,
{$endif}
{$ifdef BUILTIN_E1000}
  Drivers.E1000,
{$endif}
{$ifdef BUILTIN_RTL8139}
  Drivers.Rtl8139,
{$endif}
{$ifdef BUILTIN_RTL8168}
  Drivers.Rtl8168,
{$endif}
{$ifdef BUILTIN_RTL8125}
  Drivers.Rtl8125,
{$endif}
{$ifdef BUILTIN_IGC}
  Drivers.Igc,
{$endif}
{$ifdef BUILTIN_IWLWIFI}
  Drivers.IntelWireless,
{$endif}
{$ifdef BUILTIN_RTW89}
  Drivers.RealtekWireless,
{$endif}
{$ifdef BUILTIN_RTW88}
  Drivers.RealtekWirelessAc,
{$endif}
{$ifdef BUILTIN_MT76}
  Drivers.MediatekWireless,
{$endif}
{$ifdef BUILTIN_ATH10K}
  Drivers.AtherosWireless,
{$endif}
{$ifdef BUILTIN_ATH11K}
  Drivers.QualcommWireless,
{$endif}
{$ifdef BUILTIN_BRCMFMAC}
  Drivers.BroadcomWireless,
{$endif}
{$ifdef BUILTIN_HCI_BCM}
  Drivers.BroadcomBluetooth,
{$endif}
  Drivers.SimulatedRadioNode,
{$ifdef BUILTIN_INTEL_LPSS_I2C}
  Drivers.IntelLpssI2c,
{$endif}
{$ifdef BUILTIN_I801}
  Drivers.I801Smbus,
{$endif}
{$ifdef BUILTIN_USB_CORE}
  Drivers.Xhci,
  Drivers.Ehci,
  Drivers.Dwc2,
  Drivers.UsbCore,
{$endif}
{$ifdef BUILTIN_USB4}
  Drivers.Usb4HostInterface,
{$endif}
{$ifdef BUILTIN_SDHCI}
  Drivers.Sdhci,
{$endif}
{$ifdef BUILTIN_BOCHS}
  Drivers.BochsDisplay,
{$endif}
{$ifdef BUILTIN_VIRTIO_GPU}
  Drivers.VirtioGpu,
{$endif}
{$ifdef BUILTIN_AMDGPU}
  AmdGpu.Probe,
{$endif}
  Drivers.VirtualGamepads,
{$ifdef BUILTIN_I8042}
  Drivers.Ps2Keyboard,
  Drivers.Ps2Mouse,
{$endif}
  Drivers.CoreTemp,
  Drivers.RaspberryPiBoard,
  Drivers.SerialPorts,
{$ifdef BUILTIN_USB_CORE}
  Drivers.UsbBus,
  Drivers.UsbHubs,
{$endif}
{$ifdef BUILTIN_USB_STORAGE}
  Drivers.UsbStorage,
{$endif}
{$ifdef BUILTIN_USB_GAMEPADS}
  Drivers.UsbGamepads,
{$endif}
{$ifdef BUILTIN_QMK_BACKLIGHT}
  Drivers.QmkKeyboardBacklight,
{$endif}
{$ifdef BUILTIN_USB_HID}
  Drivers.UsbHid,
{$endif}
{$ifdef BUILTIN_USB_AUDIO}
  Drivers.UsbAudio,
{$endif}
{$ifdef BUILTIN_BLUETOOTH_USB}
  Drivers.BluetoothUsb,
{$endif}
{$ifdef BUILTIN_USB_VIDEO}
  Drivers.UsbVideo,
{$endif}
{$ifdef BUILTIN_RTSX_USB}
  Drivers.RtsxUsb,
{$endif}
{$ifdef BUILTIN_USB_ISO_TEST}
  Drivers.UsbIsoTestBinding,
{$endif}
  Drivers.SimulatedRadio,
{$ifdef BUILTIN_USB4}
  Usb4.ConnectionManager,
{$endif}
  Drivers.NetworkCards,
{$ifdef BUILTIN_FRAMEWORK_PLATFORM}
  Drivers.FrameworkPlatform,
{$endif}
{$ifdef BUILTIN_AMD_PMC}
  Drivers.AmdPmc,
{$endif}
{$ifdef BUILTIN_INTEL_PMC_CORE}
  Drivers.IntelPmc,
{$endif}
{$ifdef BUILTIN_USB4}
  Usb4.Domains,
{$endif}
{$ifdef BUILTIN_USB_CORE}
  Drivers.UsbReport,
{$endif}
{$ifdef BUILTIN_USB4}
  Usb4.Report,
{$endif}
{$ifdef BUILTIN_HD_AUDIO}
  Drivers.HdAudio.CodecReport,
{$endif}
{$ifdef BUILTIN_AMDGPU}
  AmdGpu.Report,
{$endif}
  Bluetooth.HidHost,
  Drivers.UserHid,
{$ifdef BUILTIN_USB_CORE}
  Relay.UsbDevices,
{$endif}
  Relay.VirtualUsb,
  Relay.VirtualCamera,
  Io.DriverStartup;

{ Start routines whose results the start-up never looked at. }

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


procedure RegisterBuiltinDriverStartups;
begin
  { Input devices, after the serial console's input. }
  RegisterDriverStartup(DriverStageInput, @InitializeVirtualGamepads);
{$ifdef BUILTIN_I8042}
  RegisterDriverStartup(DriverStageInput, @StartPs2Keyboard);
  RegisterDriverStartup(DriverStageInput, @StartPs2Mouse);
{$endif}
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
    of the devices xHCI finds against them by their rules' ranks. }
{$ifdef BUILTIN_USB_CORE}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbDeviceDriver);
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbHubDriver);
{$endif}
{$ifdef BUILTIN_USB_STORAGE}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbStorageDriver);
{$endif}
  { The game pads' and a Framework module's backlight win over the HID
    driver by their rules (the HID driver's is the generic fallback),
    in whatever order they register. }
{$ifdef BUILTIN_USB_GAMEPADS}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbGamepadDriver);
{$endif}
{$ifdef BUILTIN_QMK_BACKLIGHT}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterQmkBacklightDriver);
{$endif}
{$ifdef BUILTIN_USB_HID}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbHidDriver);
{$endif}
{$ifdef BUILTIN_USB_AUDIO}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbAudioDriver);
{$endif}
{$ifdef BUILTIN_BLUETOOTH_USB}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbBluetoothDriver);
{$endif}
{$ifdef BUILTIN_USB_VIDEO}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbVideoDriver);
{$endif}
  { Realtek's USB card readers (rtsx_usb). }
{$ifdef BUILTIN_RTSX_USB}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterRtsxUsbDriver);
{$endif}
  { A test driver's built-in half (driver.test=usb): QEMU's USB audio
    device bound at boot as a dual-mode driver's device. }
{$ifdef BUILTIN_USB_ISO_TEST}
  RegisterDriverStartup(DriverStageUsbDrivers, @RegisterUsbIsoTestDriver);
{$endif}
  { Devices with no node (the old way), after the I/O system's drivers:
    GENET adapters; with the simradio option the simulated radio (after
    the cards: wlan0 stays the first card's); platform xHCI controllers;
    USB4 after NVMe and xHCI, whose drivers take what a PCIe tunnel
    brings (in a thread of its own); platform SD hosts after the other
    disks. }
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartGenetAdapters);
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartSimulatedRadio);
{$ifdef BUILTIN_USB_CORE}
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartXhciPlatformControllers);
{$endif}
{$ifdef BUILTIN_USB4}
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartUsb4);
{$endif}
{$ifdef BUILTIN_SDHCI}
  RegisterDriverStartup(DriverStageIoSystemStarted, @StartSdhciPlatformControllers);
{$endif}
  { A thread per xHCI controller (each ends with its driver's stop). }
{$ifdef BUILTIN_USB_CORE}
  RegisterDriverStartup(DriverStageThreads, @StartUsbPortWatchers);
{$endif}
  { The virtual USB devices of the user-mode USB drivers' tests
    (driver.test=usb-virtual). }
  RegisterDriverStartup(DriverStageTestDevices, @StartVirtualUsbDevicesIfAsked);
  { The virtual camera (driver.test=usb-virtual) once the modules are
    there: it is driven by usb-video, which it asks for by name. }
  RegisterDriverStartup(DriverStageModulesLoaded, @StartVirtualCameraIfAsked);
end;

procedure RegisterBuiltinDrivers;
begin
  { The ethernet library's debug shell command. }
  RegisterNetworkCardCommands;
  { The platform thread's providers (Power.PlatformProviders): the
    Framework laptops' embedded controller, AMD's PMC as the low-power
    idle device, the USB4 controls. }
{$ifdef BUILTIN_FRAMEWORK_PLATFORM}
  RegisterFrameworkPlatform;
{$endif}
{$ifdef BUILTIN_AMD_PMC}
  RegisterAmdPmcIdle;
{$endif}
{$ifdef BUILTIN_INTEL_PMC_CORE}
  RegisterIntelPmcIdle;
{$endif}
{$ifdef BUILTIN_USB4}
  RegisterUsb4PlatformControls;
{$endif}
  { The drivers' readers for the hardware report (Io.HardwareReports). }
{$ifdef BUILTIN_USB_CORE}
  RegisterUsbReports;
{$endif}
{$ifdef BUILTIN_USB4}
  RegisterUsb4Reports;
{$endif}
{$ifdef BUILTIN_HD_AUDIO}
  RegisterCodecReports;
{$endif}
{$ifdef BUILTIN_AMDGPU}
  RegisterAmdGpuReports;
{$endif}
  { The Bluetooth stack's HID profile (Bluetooth.ProfileDrivers), and
    /dev/uhid for HID devices a process carries (HID over GATT). }
  RegisterBluetoothHidProfile;
  CreateUserHidDevice;
  { The USB bus's side of the user-mode driver relay (Relay.Buses). }
{$ifdef BUILTIN_USB_CORE}
  RegisterRelayUsbBackend;
{$endif}
  { With the platform's devices (a device tree's). The mailbox's
    registers its ACPI driver too (with the ACPI drivers below). }
  RegisterBcm2835WatchdogDriver;
  RegisterDeviceTreePlatformDrivers;
  { The BCM2712's GPIO banks and the fixed regulators on their lines
    (the Pi 5's WL_ON), before the SDIO slot that waits for them. }
  RegisterBrcmstbGpioDriver;
  RegisterFixedRegulatorDriver;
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
  { virtio-mmio transports (ACPI, the device tree, the command line):
    their devices are sub-nodes the virtio modules drive. }
  RegisterVirtioMmioDrivers;
{$ifdef BUILTIN_I8042}
  RegisterPs2NodeHooks;
{$endif}
  RegisterSerialPortDrivers;
  RegisterI6300EsbWatchdogDriver;
{$ifdef BUILTIN_RUNTIME_POWER_TEST}
  RegisterRuntimePowerTestDriver;
{$endif}
{$ifdef BUILTIN_K10TEMP}
  RegisterK10TempDriver;
{$endif}
  RegisterRp1Driver;
{$ifdef CPUX86_64}
  RegisterIommuSelfTestDriver;
  RegisterVirtioIommuDriver;
{$endif}
  { With the I/O system: the ACPI GPIO and I2C controllers first (the
    touch devices' lines and buses), then the PCI drivers. }
{$ifdef BUILTIN_AMD_GPIO}
  RegisterAmdGpioDriver;
{$endif}
  RegisterGpioSimulatorDriver;
{$ifdef BUILTIN_INTEL_GPIO}
  RegisterIntelGpioDriver;
{$endif}
{$ifdef BUILTIN_DESIGNWARE_I2C}
  RegisterDesignWareI2cDriver;
{$endif}
{$ifdef BUILTIN_UCSI_ACPI}
  RegisterUcsiAcpiDriver;
{$endif}
{$ifdef BUILTIN_ACPI_WMI}
  RegisterAcpiWmiDriver;
{$endif}
{$ifdef BUILTIN_ASUS_WMI}
  RegisterAsusWmiDriver;
{$endif}
{$ifdef BUILTIN_WMI_BMOF}
  RegisterWmiBinaryMofDriver;
{$endif}
{$ifdef BUILTIN_ACER_WIRELESS}
  RegisterAcerWirelessDriver;
{$endif}
{$ifdef BUILTIN_TPM_CRB}
  RegisterTpmCrbDriver;
{$endif}
{$ifdef BUILTIN_TPM_TIS}
  RegisterTpmTisDriver;
{$endif}
{$ifdef BUILTIN_MEI}
  RegisterMeiPciDriver;
{$endif}
{$ifdef BUILTIN_INTEL_VBTN}
  RegisterIntelVirtualButtonsDriver;
{$endif}
{$ifdef BUILTIN_SOC_BUTTON_ARRAY}
  RegisterSocButtonsDriver;
{$endif}
{$ifdef BUILTIN_ACPI_FAN}
  RegisterAcpiFanDriver;
{$endif}
{$ifdef BUILTIN_INT3403}
  RegisterInt3403Driver;
{$endif}
{$ifdef BUILTIN_INT3400}
  RegisterInt3400Driver;
{$endif}
{$ifdef BUILTIN_PROC_THERMAL}
  RegisterProcessorThermalDriver;
{$endif}
{$ifdef BUILTIN_ACER_WMI}
  RegisterAcerWmiDriver;
{$endif}
{$ifdef CPUAARCH64}
{$ifdef BUILTIN_VIRTIO_BLK}
  RegisterVirtioBlockDriver;
{$endif}
{$ifdef BUILTIN_AHCI}
  RegisterAhciDriver;
{$endif}
{$else}
{$ifdef BUILTIN_AHCI}
  RegisterAhciDriver;
{$endif}
{$ifdef BUILTIN_VIRTIO_BLK}
  RegisterVirtioBlockDriver;
{$endif}
{$endif}
{$ifdef BUILTIN_NVME}
  RegisterNvmeDriver;
{$endif}
{$ifdef BUILTIN_VIRTIO_NET}
  RegisterVirtioNetDriver;
{$endif}
{$ifdef BUILTIN_VIRTIO_RNG}
  RegisterVirtioRngDriver;
{$endif}
{$ifdef BUILTIN_IPROC_RNG200}
  RegisterIprocRng200Driver;
{$endif}
{$ifdef BUILTIN_HD_AUDIO}
  RegisterHdAudioDriver;
{$endif}
{$ifdef BUILTIN_FRAMEWORK_PLATFORM}
  RegisterChromeEcCellDrivers;
{$endif}
{$ifdef BUILTIN_AC97}
  RegisterAc97Driver;
{$endif}
  { /dev/audioin stays the codec's input by Io.AudioInput's rule,
    whichever registers first. }
{$ifdef BUILTIN_ACP_PDM}
  RegisterAcpMicrophoneDriver;
{$endif}
{$ifdef BUILTIN_E1000}
  RegisterE1000Driver;
{$endif}
{$ifdef BUILTIN_RTL8139}
  RegisterRtl8139Driver;
{$endif}
{$ifdef BUILTIN_RTL8168}
  RegisterRtl8168Driver;
{$endif}
{$ifdef BUILTIN_RTL8125}
  RegisterRtl8125Driver;
{$endif}
{$ifdef BUILTIN_IGC}
  RegisterIgcDriver;
{$endif}
{$ifdef BUILTIN_IWLWIFI}
  RegisterIntelWirelessDriver;
{$endif}
{$ifdef BUILTIN_RTW89}
  RegisterRealtekWirelessDriver;
{$endif}
{$ifdef BUILTIN_RTW88}
  RegisterRealtekWirelessAcDriver;
{$endif}
{$ifdef BUILTIN_MT76}
  RegisterMediatekWirelessDriver;
{$endif}
{$ifdef BUILTIN_ATH10K}
  RegisterAtherosWirelessDriver;
{$endif}
{$ifdef BUILTIN_ATH11K}
  RegisterQualcommWirelessDriver;
{$endif}
  { An SDIO driver: before the SD hosts find their cards. }
{$ifdef BUILTIN_BRCMFMAC}
  RegisterBroadcomWirelessDriver;
{$endif}
{$ifdef BUILTIN_HCI_BCM}
  RegisterBroadcomBluetoothDriver;
{$endif}
  { The tests' simulated radio node (FPOS0003), after the real cards. }
  RegisterSimulatedRadioNodeDriver;
{$ifdef BUILTIN_INTEL_LPSS_I2C}
  RegisterIntelLpssI2cDriver;
{$endif}
{$ifdef BUILTIN_I801}
  RegisterI801SmbusDriver;
{$endif}
{$ifdef BUILTIN_USB_CORE}
  RegisterXhciDriver;
  RegisterEhciDriver;
{$endif}
{$ifdef BUILTIN_USB4}
  RegisterUsb4HostInterfaceDriver;
{$endif}
  { After the other disks, so their names stay as they were (the ACPI
    SD hosts' driver with the PCI one). }
{$ifdef BUILTIN_SDHCI}
  RegisterSdhciDriver;
{$endif}
  { Devices on I2C controllers (nodes the controllers make as they
    start); the Pi 4's ACPI GENET after the PCI network cards. }
{$ifdef BUILTIN_I2C_HID}
  RegisterI2cHidDriver;
{$endif}
{$ifdef BUILTIN_HID_SENSOR_HUB}
  RegisterHidSensorHubDriver;
{$endif}
  RegisterGenetDriver;
  { A device tree's, after the PCI ones of their kinds. }
{$ifdef BUILTIN_HDMI_AUDIO}
  RegisterHdmiAudioDriver;
{$endif}
{$ifdef BUILTIN_VC4}
  RegisterVc4Driver;
{$endif}
{$ifdef BUILTIN_CADENCE_GEM}
  RegisterCadenceGemDriver;
{$endif}
{$ifdef BUILTIN_USB_CORE}
  RegisterDwc3Driver;
  RegisterDwc2Driver;
{$endif}
{$ifdef BUILTIN_SDHCI}
  RegisterDeviceTreeSdhciDriver;
{$endif}
  { With the displays (Drivers.Displays). }
{$ifdef BUILTIN_BOCHS}
  RegisterBochsDisplayDriver;
{$endif}
{$ifdef BUILTIN_INTEL_GPU}
  RegisterIntelGpuDriver;
{$endif}
{$ifdef BUILTIN_VIRTIO_GPU}
  RegisterVirtioGpuDriver;
{$endif}
{$ifdef BUILTIN_AMDGPU}
  RegisterAmdGpuDriver;
{$endif}
end;

end.
