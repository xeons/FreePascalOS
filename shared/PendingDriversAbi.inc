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
  PENDING ABI (user-mode drivers, stage U4's leftovers: I2C chips that
  take several addresses, protocol 1.7): these additions belong in
  shared/Abi.Drivers.inc, where they change the toolchain's C headers
  and runtime, so they are applied there in the main tree. Until then
  the kernel and the test programs (through the unit
  PendingDriversAbi) and libdriver include this file. Once
  Abi.Drivers.inc has them, the commit marked "ABI-DEPENDENT" removes
  this file, the unit and their uses.

  Abi.Drivers.inc's own change, not here because it edits what is
  there: DriverProtocolMinor 7, with the version history's line for 1.7
  (the text of DriverProtocolMinorWithI2cAddresses's comment below);
  TAbiGrantI2cDescription.Reserved becomes AddressCount (the addresses
  the grant reaches: 1, or what ControlGrantI2cClaimAddresses claimed);
  DriverProtocolMinorWithI2cAddresses's uses become DriverProtocolMinor.

  1.7: I2C chips that take several addresses (U4): an I2C grant claims
  the chip's other addresses (ControlGrantI2cClaimAddresses, checked
  free on the bus as Linux's i2c_new_dummy_device checks them), and its
  ring entries name the address by index in Code
  (DriverI2cAddressIndexMask).
}

const
  { The version a relay and a host speak with several I2C addresses. }
  DriverProtocolMinorWithI2cAddresses = 7;

  { TAbiGrantI2cAddresses in and out: the chip's other addresses (Linux's
    dummy clients of at24 and of other chips that answer at several
    addresses), claimed for the grant until it ends. Each must be a
    7-bit address (1 to 7Fh, as i2c_check_addr_validity) that no other
    device on the bus has (i2c_check_addr_busy): ErrorInvalidArgument
    (a count of 0 or over DriverI2cMaximumAddresses, a shift over 3, an
    address out of range, a ten-bit grant), ErrorBusy (one is taken:
    nothing is claimed). Asked again it replaces the claim. }
  ControlGrantI2cClaimAddresses = 1196;
  DriverI2cMaximumAddresses = 8;
  { DriverI2cTransfer's and DriverI2cSmbus's Code: the index of the
    address (0, the grant's own; 1 to Count - 1, the claimed ones) in
    bits 24-26. }
  DriverI2cAddressIndexShift = 24;
  DriverI2cAddressIndexMask = $07000000;

type
  TAbiGrantI2cAddresses = record
    Size: LongWord;
    { In: the addresses in all, the grant's own the first (1 to
      DriverI2cMaximumAddresses); address N is the grant's own plus
      (N shl Shift) (at24's bank_addr_shift: 0 for most chips, 2 for a
      24c1025). }
    Count: LongWord;
    Shift: LongWord;
    Reserved: LongWord;
    { Out: the addresses, by index. }
    Addresses: array[0..DriverI2cMaximumAddresses - 1] of Word;
  end;
  PAbiGrantI2cAddresses = ^TAbiGrantI2cAddresses;
