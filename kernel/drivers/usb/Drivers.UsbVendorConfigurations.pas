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
  Devices whose vendor mode is chosen by the driver that knows them
  (Linux's usb_device_driver choose_configuration, the generic driver's
  generic_subclass): r8152's rtl8152_cfgselector_choose_configuration
  (drivers/net/usb/r8152.c, Linux 7.3.7). An RTL8153 and its kin carry
  a vendor configuration and a CDC (ECM or NCM) one; usb_choose_
  configuration prefers the class one, so the vendor one is taken
  instead, if and only if the chip's version is one r8152 knows
  (__rtl_get_hw_ver: the dword at PLA_TCR0, MCU type PLA, by the vendor
  read request 5, before any configuration is set).

  The r8152 device table and the version numbers live here, for the USB
  core's choice (built in, before the r8152 module is loaded for the
  interface) and for the driver.
}
unit Drivers.UsbVendorConfigurations;

{$mode objfpc}

interface

uses
  Drivers.UsbDescriptors;

const
  { r8152's id table (rtl8152_table): vendor and product. }
  RealtekEthernetDeviceCount = 34;
  RealtekEthernetDevices: array[0..RealtekEthernetDeviceCount - 1] of array[0..1] of Word = (
    { Realtek }
    ($0BDA, $8050), ($0BDA, $8053), ($0BDA, $8152), ($0BDA, $8153), ($0BDA, $8155), ($0BDA, $8156),
    ($0BDA, $8157), ($0BDA, $815A),
    { Microsoft }
    ($045E, $07AB), ($045E, $07C6), ($045E, $0927), ($045E, $0C5E),
    ($04E8, $A101),
    { Lenovo }
    ($17EF, $304F), ($17EF, $3054), ($17EF, $3062), ($17EF, $3069), ($17EF, $3082), ($17EF, $3098),
    ($17EF, $7205), ($17EF, $720C), ($17EF, $7214), ($17EF, $721E), ($17EF, $A359), ($17EF, $A387),
    ($13B1, $0041),
    ($0955, $09FF),
    ($2357, $0601), ($2357, $0602),
    ($2001, $B301),
    ($413C, $B097),
    ($0B05, $1976),
    ($20F4, $E02B), ($20F4, $E02C));


  { The vendor read of PLA_TCR0: request 5, type C0h, value E610h,
    index 0100h (MCU_TYPE_PLA), 4 bytes. }
  RealtekReadRequest = $05;
  RealtekReadRequestType = $C0;
  RealtekTcr0Address = $E610;
  RealtekMcuTypePla = $0100;
  RealtekVersionTries = 3;

{ __rtl_get_hw_ver's switch: RTL_VER_01 (1) to RTL_VER_17 (18), 0 for
  one it does not know. }
function RealtekEthernetVersion(Tcr0: LongWord): Byte;
function RealtekEthernetListed(VendorId, ProductId: Word): Boolean;
{ The vendor mode's configuration: the first with an interface whose
  first one is vendor specific; -1 for none (-ENODEV). }
function ChooseVendorConfiguration(const Choices: array of TUsbConfigurationChoice; Count: Integer): Integer;

implementation

const
  VersionMask = $7CF0;
  UsbClassVendorSpecific = $FF;

function RealtekEthernetVersion(Tcr0: LongWord): Byte;
begin
  case (Tcr0 shr 16) and VersionMask of
    $4C00: Result := 1;
    $4C10: Result := 2;
    $5C00: Result := 3;
    $5C10: Result := 4;
    $5C20: Result := 5;
    $5C30: Result := 6;
    $4800: Result := 7;
    $6000: Result := 8;
    $6010: Result := 9;
    { RTL_TEST_01 }
    $7010: Result := 10;
    $7020: Result := 11;
    $7030: Result := 12;
    $7400: Result := 13;
    $7410: Result := 14;
    $6400: Result := 15;
    $7420: Result := 16;
    $1030: Result := 17;
    $2020: Result := 18;
  else
    Result := 0;
  end;
end;

function RealtekEthernetListed(VendorId, ProductId: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to RealtekEthernetDeviceCount - 1 do
    if (RealtekEthernetDevices[Index][0] = VendorId) and (RealtekEthernetDevices[Index][1] = ProductId) then
      Exit(True);
  Result := False;
end;

function ChooseVendorConfiguration(const Choices: array of TUsbConfigurationChoice; Count: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if Choices[Index].HasInterface and (Choices[Index].InterfaceClass = UsbClassVendorSpecific) then
      Exit(Index);
  Result := -1;
end;

end.
