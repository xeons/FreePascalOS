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
  PENDING ABI (user-mode drivers, stage U5: an input device's lock
  lights, protocol 1.6): these additions belong in shared/Abi.Drivers.inc,
  where they change the toolchain's C headers and runtime, so they are
  applied there in the main tree. Until then the kernel (through the
  unit PendingDriversAbi), the virtio-input driver and the PCI replay
  test include this file. Once Abi.Drivers.inc has them, the commit
  marked "ABI-DEPENDENT" removes this file, the unit and their uses.

  Abi.Drivers.inc's own change, not here because it edits what is
  there: DriverProtocolMinor 6, with the version history's line for 1.6
  (the text of DriverProtocolMinorWithInputLights's comment below), and
  DriverProtocolMinorWithInputLights's uses become DriverProtocolMinor.

  1.6: an input device's lights (U5): an input class device published
  with DriverInputLights is sent its keyboard's lock lights
  (DriverControlInputLights) when they change, when it is published and
  after a restart.
}

const
  { The version a relay and a host speak with input lights. }
  DriverProtocolMinorWithInputLights = 6;

  { TAbiDriverInputReport.Capabilities (1.6): the device has lock lights
    (Linux's EV_LED, LED_NUML, LED_CAPSL or LED_SCROLLL); the relay
    sends their state with DriverControlInputLights. }
  DriverInputLights = $0020;

  { Input (1.6): the keyboard's lock lights now, a control request
    without a buffer (Value: DriverInputLight* bits) to a device
    published with DriverInputLights. Sent when the lights change (a
    lock key pressed on the device's keyboard), once it is published and
    again after a restart; one at a time, the newest state replacing a
    waiting one. The device's other lights are not named. }
  DriverControlInputLights = 1244;

  { DriverControlInputLights' Value: bit N is Linux's LED code N. }
  DriverInputLightNumLock = $0001;
  DriverInputLightCapsLock = $0002;
  DriverInputLightScrollLock = $0004;
