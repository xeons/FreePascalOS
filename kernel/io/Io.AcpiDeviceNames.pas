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
  What an ACPI device is, in words, from its ids (the device manager's
  node names): the ids the ACPI specification and the platforms we run
  on define, the first of the device's ids that is known naming it.
}
unit Io.AcpiDeviceNames;

{$mode objfpc}

interface

uses
  Io.AcpiMatching;

{ The name of the first known id, or "ACPI device". }
function AcpiDeviceName(constref Identity: TAcpiIdentity): PChar;

implementation

uses
  Runtime.Text;

type
  TKnownId = record
    Id: PChar;
    Name: PChar;
  end;

const
  KnownIds: array[0..45] of TKnownId = (
    (Id: 'PNP0C09'; Name: 'Embedded controller'),
    (Id: 'PNP0C0A'; Name: 'Battery'),
    (Id: 'ACPI0003'; Name: 'AC adapter'),
    (Id: 'PNP0C0C'; Name: 'Power button'),
    (Id: 'LNXPWRBN'; Name: 'Power button (fixed)'),
    (Id: 'PNP0C0E'; Name: 'Sleep button'),
    (Id: 'LNXSLPBN'; Name: 'Sleep button (fixed)'),
    (Id: 'PNP0C0D'; Name: 'Lid switch'),
    (Id: 'LNXTHERM'; Name: 'Thermal zone'),
    (Id: 'LNXCPU'; Name: 'Processor'),
    (Id: 'ACPI0007'; Name: 'Processor'),
    (Id: 'ACPI0010'; Name: 'Processor container'),
    (Id: 'PNP0D80'; Name: 'System power management controller'),
    (Id: 'PNP0C14'; Name: 'WMI bridge'),
    (Id: 'PNP0C0B'; Name: 'Fan'),
    (Id: 'PNP0C0F'; Name: 'PCI interrupt link'),
    (Id: 'PNP0C01'; Name: 'System board'),
    (Id: 'PNP0C02'; Name: 'Motherboard resources'),
    (Id: 'PNP0A05'; Name: 'Generic container'),
    (Id: 'PNP0A06'; Name: 'Generic container'),
    (Id: 'ACPI0004'; Name: 'Module device'),
    (Id: 'ACPI0008'; Name: 'Ambient light sensor'),
    (Id: 'ACPI000E'; Name: 'Time and alarm device'),
    (Id: 'PNP0303'; Name: 'PS/2 keyboard'),
    (Id: 'PNP030B'; Name: 'PS/2 keyboard'),
    (Id: 'PNP0F13'; Name: 'PS/2 mouse'),
    (Id: 'PNP0F03'; Name: 'PS/2 mouse'),
    (Id: 'PNP0B00'; Name: 'Real-time clock'),
    (Id: 'PNP0B01'; Name: 'Real-time clock'),
    (Id: 'PNP0B02'; Name: 'Real-time clock'),
    (Id: 'PNP0103'; Name: 'High precision event timer'),
    (Id: 'PNP0100'; Name: 'System timer'),
    (Id: 'PNP0200'; Name: 'DMA controller'),
    (Id: 'PNP0000'; Name: 'Interrupt controller'),
    (Id: 'PNP0501'; Name: 'Serial port'),
    (Id: 'PNP0500'; Name: 'Serial port'),
    (Id: 'PNP0400'; Name: 'Parallel port'),
    (Id: 'PNP0C50'; Name: 'HID over I2C device'),
    (Id: 'ACPI0C50'; Name: 'HID over I2C device'),
    (Id: 'MSFT0101'; Name: 'TPM 2.0'),
    (Id: 'PNP0D10'; Name: 'xHCI controller'),
    (Id: 'AMDI0030'; Name: 'AMD GPIO controller'),
    (Id: 'AMDI0010'; Name: 'DesignWare I2C controller'),
    (Id: 'AMDI0019'; Name: 'DesignWare I2C controller (shared)'),
    (Id: 'FRMWC004'; Name: 'Framework embedded controller'),
    (Id: 'GOOG0004'; Name: 'ChromeOS embedded controller'));

function AcpiDeviceName(constref Identity: TAcpiIdentity): PChar;
var
  IdIndex: LongInt;
  Index: Integer;
begin
  for IdIndex := 0 to Identity.IdCount - 1 do
    for Index := 0 to High(KnownIds) do
      if TextIsEqual(@Identity.Ids[IdIndex][0], KnownIds[Index].Id) then
        Exit(KnownIds[Index].Name);
  if AcpiIdentityHasDeviceTreeId(Identity) and (Identity.CompatibleCount > 0) then
    Exit('Device (by compatible string)');
  Result := 'ACPI device';
end;

end.
