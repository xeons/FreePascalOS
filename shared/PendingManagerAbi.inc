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
  PENDING ABI (Device Manager M2 to M6, the rest of migration phase 8:
  eject, the wake switch, tracing): these additions belong in
  shared/Abi.Devices.inc, where they change the toolchain's C headers
  and runtime, so they are applied there in the main tree. Until then
  the kernel (through the unit PendingManagerAbi) and userland include
  this file. Once Abi.Devices.inc has them, the commit marked
  "ABI-DEPENDENT" removes this file, the unit and their uses.

  Abi.Devices.inc's own change, not here because it edits what is
  there: DevicesAbiVersion 10, with the version history's line
    10: the Device Manager's actions (migration phase 8, M3 to M6):
    DeviceActionEject with the DEVICE-STOPPED/EJECTED status code,
    the wake switch (DevicePowerPolicyAllowWake, ForbidWake and
    DevicePowerWakeAllowed), and tracing (DeviceActionTrace,
    DevicePartTrace with TAbiDeviceTrace).
}

const
  { DEVICE-STOPPED/EJECTED: safely removed (devices eject, Device
    Manager's Eject): its disks flushed, its driver stopped, its slot
    powered off where it has power control; it can be unplugged, and
    is not bound again until it is plugged in again (or enabled). }
  DeviceStatusEjected = $0B04;

  { TAbiDeviceAction.Action: safely remove a removable device (a USB
    device, a function behind a PCI Express hot plug slot): as unbind,
    with its disks flushed first and its driver told it is shut down;
    refused while a volume on its disks is mounted (the caller unmounts
    them first), and for a device that is not removable. }
  DeviceActionEject = 8;
