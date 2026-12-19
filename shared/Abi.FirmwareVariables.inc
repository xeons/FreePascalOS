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
  UEFI variables (the firmware's runtime variable services,
  Firmware.UefiVariables): the requests of CallFirmwareVariable
  (Processes.FirmwareVariableCalls). Included at the end of
  Abi.SystemCalls.inc.

  (Request): a TAbiFirmwareVariableRequest. Names are UTF-16 with a
  terminating zero, as the firmware keeps them; a variable is known by
  its name and vendor GUID (in the firmware's byte order). Root only
  (ErrorNotPermitted). Without runtime services (a device tree boot, a
  firmware that offers none) every request fails with ErrorUnsupported.
  Other answers: ErrorNotFound (no such variable; FirmwareVariableNext:
  no more names), ErrorOverflow (the buffer is too small: the size
  needed comes back in DataSize or NameSize), ErrorReadOnly (write
  protected), ErrorNoSpace (the firmware's store is full), ErrorIo (the
  firmware's device failed), ErrorInvalidArgument (the firmware refused
  the name, attributes or data), ErrorAccessDenied (refused for
  security: authenticated variables).
}

const
  { Reads a variable: Name, VendorGuid in; Attributes, Data and
    DataSize (in: Data's capacity) out. }
  FirmwareVariableGet = 1;
  { Writes a variable: Name, VendorGuid, Attributes, Data, DataSize in.
    DataSize 0 (or Attributes 0) deletes it. }
  FirmwareVariableSet = 2;
  { The name after Name (an empty Name: the first) and its VendorGuid:
    Name (capacity NameSize bytes) and VendorGuid in and out. }
  FirmwareVariableNext = 3;

  { Variable attributes (UEFI's EFI_VARIABLE_*). }
  FirmwareVariableNonVolatile = $00000001;
  FirmwareVariableBootServiceAccess = $00000002;
  FirmwareVariableRuntimeAccess = $00000004;
  FirmwareVariableHardwareErrorRecord = $00000008;
  FirmwareVariableTimeBasedAuthenticatedWrite = $00000020;
  FirmwareVariableAppendWrite = $00000040;

  { The most the kernel copies in one request. }
  FirmwareVariableMaximumData = 65536;
  FirmwareVariableMaximumName = 1024;

type
  TAbiFirmwareVariableRequest = record
    Operation: LongWord;
    Attributes: LongWord;
    VendorGuid: array[0..15] of Byte;
    { UTF-16 code units with a terminating zero. }
    NameAddress: QWord;
    { Bytes: the name's (Get, Set) or the buffer's (Next). }
    NameSize: QWord;
    DataAddress: QWord;
    DataSize: QWord;
  end;
  PAbiFirmwareVariableRequest = ^TAbiFirmwareVariableRequest;
