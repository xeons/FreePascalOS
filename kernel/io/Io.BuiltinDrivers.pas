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
  before the buses make their nodes (migration phase 1: the PCI ones).

  Among the nodes that may start at once the device manager starts the
  earliest registered driver's first, so this list is the start order
  the old Io.Startup calls had, and with it the device names: the boot
  volume's disk first (an AHCI port on x86-64 PCs and QEMU's q35, a
  virtio disk on QEMU's AArch64 virt machine, whose firmware cannot
  boot from AHCI), built-in sound before the rest, the network cards in
  their old order (eth0, eth1, ...), SD host controllers last among the
  disks.
}
unit Io.BuiltinDrivers;

{$mode objfpc}

interface

procedure RegisterBuiltinDrivers;

implementation

uses
  Io.AcpiCoreDrivers,
  Drivers.SerialPortDiscovery,
  Drivers.VideoCoreMailbox,
  Drivers.AmdGpio,
  Drivers.IntelGpio,
  Drivers.DesignWareI2c,
  Drivers.I2cHid,
  Drivers.Genet,
  Drivers.PciBridge,
  Drivers.I6300EsbWatchdog,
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
  Drivers.Ac97,
  Drivers.AcpPdm,
  Drivers.E1000,
  Drivers.Rtl8139,
  Drivers.Rtl8168,
  Drivers.Rtl8125,
  Drivers.IntelWireless,
  Drivers.RealtekWireless,
  Drivers.MediatekWireless,
  Drivers.IntelLpssI2c,
  Drivers.Xhci,
  Drivers.Usb4HostInterface,
  Drivers.Sdhci,
  Drivers.BochsDisplay,
  Drivers.VirtioGpu,
  AmdGpu.Probe;

procedure RegisterBuiltinDrivers;
begin
  { With the buses (Io.Startup.InitializeBuses, after the IOMMU). }
  RegisterPciBridgeDriver;
  { ACPI devices, bound as their nodes are made (Io.AcpiBus), after the
    namespace is loaded. }
  RegisterAcpiCoreDrivers;
  RegisterSerialPortDrivers;
  RegisterVideoCoreMailboxDriver;
  RegisterI6300EsbWatchdogDriver;
  RegisterRp1Driver;
{$ifdef CPUX86_64}
  RegisterIommuSelfTestDriver;
{$endif}
  { With the I/O system: the ACPI GPIO and I2C controllers first (the
    touch devices' lines and buses), then the PCI drivers. }
  RegisterAmdGpioDriver;
  RegisterIntelGpioDriver;
  RegisterDesignWareI2cDriver;
{$ifdef CPUAARCH64}
  RegisterVirtioBlockDriver;
  RegisterAhciDriver;
{$else}
  RegisterAhciDriver;
  RegisterVirtioBlockDriver;
{$endif}
  RegisterNvmeDriver;
  RegisterVirtioNetDriver;
  RegisterHdAudioDriver;
  RegisterAc97Driver;
  { After HD Audio, so the codec's input stays /dev/audioin. }
  RegisterAcpMicrophoneDriver;
  RegisterE1000Driver;
  RegisterRtl8139Driver;
  RegisterRtl8168Driver;
  RegisterRtl8125Driver;
  RegisterIntelWirelessDriver;
  RegisterRealtekWirelessDriver;
  RegisterMediatekWirelessDriver;
  RegisterIntelLpssI2cDriver;
  RegisterXhciDriver;
  RegisterUsb4HostInterfaceDriver;
  { After the other disks, so their names stay as they were (the ACPI
    SD hosts' driver with the PCI one). }
  RegisterSdhciDriver;
  { Devices on I2C controllers (nodes the controllers make as they
    start); the Pi 4's ACPI GENET after the PCI network cards. }
  RegisterI2cHidDriver;
  RegisterGenetDriver;
  { With the displays (Drivers.Displays). }
  RegisterBochsDisplayDriver;
{$ifdef CPUX86_64}
  RegisterIntelGpuDriver;
{$endif}
  RegisterVirtioGpuDriver;
  RegisterAmdGpuDriver;
end;

end.
