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
  The _ADR of a device on a PCI bus: the device (slot) number in the
  high word, the function in the low word (0xFFFF: every function of
  the device). A PCI function's ACPI companion is the device under its
  bridge whose _ADR names exactly that device and function (as Linux's
  acpi_pci_find_companion matches it).

  Plain Pascal, host tested (tools/IntelTouchpadTest).
}
unit Firmware.AcpiPciAddress;

{$mode objfpc}

interface

const
  AcpiPciAllFunctions = $FFFF;

{ Device and function of an _ADR; False if it names no PCI function
  (a device over 31, a function over 7 and not all of them). }
function DecodeAcpiPciAddress(Address: QWord; out Device: Byte; out FunctionNumber: Word): Boolean;
{ The _ADR names exactly this function. }
function AcpiPciAddressNames(Address: QWord; Device, FunctionNumber: Byte): Boolean;
{ The _ADR a function's companion has. }
function AcpiPciAddressOf(Device, FunctionNumber: Byte): QWord;

implementation

function DecodeAcpiPciAddress(Address: QWord; out Device: Byte; out FunctionNumber: Word): Boolean;
begin
  Device := 0;
  FunctionNumber := 0;
  if (Address shr 32) <> 0 then
    Exit(False);
  if ((Address shr 16) and $FFFF) > 31 then
    Exit(False);
  if ((Address and $FFFF) > 7) and ((Address and $FFFF) <> AcpiPciAllFunctions) then
    Exit(False);
  Device := Byte(Address shr 16);
  FunctionNumber := Word(Address and $FFFF);
  Result := True;
end;

function AcpiPciAddressNames(Address: QWord; Device, FunctionNumber: Byte): Boolean;
begin
  Result := Address = AcpiPciAddressOf(Device, FunctionNumber);
end;

function AcpiPciAddressOf(Device, FunctionNumber: Byte): QWord;
begin
  Result := (QWord(Device) shl 16) or FunctionNumber;
end;

end.
