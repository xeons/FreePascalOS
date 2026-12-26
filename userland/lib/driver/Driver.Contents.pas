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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  libdriver: what a user-mode driver is built on (docs/architecture/
  driver-framework-user-mode.md): the device bus (Driver.Bus) over a
  device grant (Driver.GrantBus), recorded (Driver.Recording) or
  replayed (Driver.Replay); the driver object layer (Driver.Objects);
  the request stream over the shared rings (Driver.Stream) and the
  host's dispatcher for the relay's control channel (Driver.Host); a USB
  interface's bus (Driver.UsbBus) over its grant and bus ring
  (Driver.GrantUsbBus), modelled, recorded and replayed for tests
  (Driver.UsbReplay), and the USB class drivers' base (Driver.UsbClass);
  an I2C device's bus (Driver.I2cBus: its address, GPIO lines, ACPI
  methods) over its grant (Driver.GrantI2cBus) and modelled for tests
  (Driver.I2cReplay); a HID collection's bus (Driver.HidBus, modelled
  there too) over its grant (Driver.GrantHidBus); a PCI function's bus
  (Driver.PciBus: configuration space, BARs, interrupts, DMA) over its
  grant (Driver.GrantPciBus; modelled for tests and test drivers by
  Driver.PciModel, with the kernel's policy unit) and the virtio
  PCI transport on it (Driver.VirtioPci); the kernel's MMC/SD card core
  (kernel/drivers/mmc's Drivers.Mmc.*, built with DRIVER_LIBRARY over
  Driver.MmcPlatform) and a card on it as a disk of the block class
  (Driver.MmcCard); a driver package's manifest (Driver.Manifest).
  /bin/driverhost runs one driver package from /lib/drivers with it.
}
unit Driver.Contents;

{$mode objfpc}{$H+}

interface

uses
  Driver.Bus,
  Driver.Objects,
  Driver.Recording,
  Driver.Replay,
  Driver.GrantBus,
  Driver.Stream,
  Driver.Host,
  Driver.UsbBus,
  Driver.GrantUsbBus,
  Driver.UsbReplay,
  Driver.UsbClass,
  Driver.I2cBus,
  Driver.GrantI2cBus,
  Driver.I2cReplay,
  Driver.HidBus,
  Driver.GrantHidBus,
  Driver.Manifest,
  Driver.UsbAccessRules,
  Driver.PciBus,
  Driver.GrantPciBus,
  Driver.PciModel,
  Driver.VirtioPci,
  Driver.MmcPlatform,
  Driver.MmcCard;

implementation

end.
