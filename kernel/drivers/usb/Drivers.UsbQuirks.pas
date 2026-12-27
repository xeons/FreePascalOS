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
  The USB core's device quirks that runtime power needs (Linux 7.3.7's
  drivers/usb/core/quirks.c: usb_quirk_list and
  usb_amd_resume_quirk_list, the entries with USB_QUIRK_RESET_RESUME,
  USB_QUIRK_IGNORE_REMOTE_WAKEUP or USB_QUIRK_DISCONNECT_SUSPEND; its
  usb_interface_quirk_list, Logitech's UVC cameras), and the hub
  driver's (drivers/usb/core/hub.c: hub_id_table's
  HUB_QUIRK_DISABLE_AUTOSUSPEND and HUB_QUIRK_CHECK_PORT_AUTOSUSPEND). The tables were made from the
  source by a script, not typed.

  - RESET_RESUME: the device loses its state in suspend and must be
    reset on resume; a device that needs it is not autosuspended here
    (Linux does, through each interface driver's reset_resume, which
    this kernel's runtime path has not);
  - IGNORE_REMOTE_WAKEUP: its configuration says it wakes, but it must
    not be trusted to (usb_set_device_state);
  - DISCONNECT_SUSPEND: its port is disabled after a system suspend;
    kept for the record (system sleep resets every device here);
  - the AMD list applies only on AMD's Yangtze chipsets
    (usb_amd_resume_quirk: usb_amd_quirk_pll_check), which the caller
    says.

  Plain Pascal with no kernel dependencies.
}
unit Drivers.UsbQuirks;

{$mode objfpc}

interface

const
  UsbQuirkResetResume = $1;
  UsbQuirkIgnoreRemoteWakeup = $2;
  UsbQuirkDisconnectSuspend = $4;
  { The hub driver's: no autosuspend (it holds its interface). }
  UsbQuirkHubDisableAutosuspend = $100;
  { The hub driver's: its ports' changes are looked at before it
    suspends (Genesys Logic's hubs). }
  UsbQuirkHubCheckPortAutosuspend = $200;

  UsbClassVideo = $0E;

{ The quirks of a device by its vendor and product (and, for the
  interface list, an interface's class, subclass and protocol: a
  Logitech UVC camera's video control interface). AmdResumeQuirk: the
  host is one of AMD's whose list applies. }
function UsbDeviceQuirks(Vendor, Product: Word; AmdResumeQuirk: Boolean): LongWord;
function UsbInterfaceQuirks(Vendor: Word; InterfaceClass, InterfaceSubclass, InterfaceProtocol: Byte): LongWord;
{ hub_id_table's quirks: HUB_QUIRK_DISABLE_AUTOSUSPEND hubs by vendor
  and product (SMSC's 5534B also by its hub interface, which every hub
  has), HUB_QUIRK_CHECK_PORT_AUTOSUSPEND for every Genesys Logic hub. }
function UsbHubQuirks(Vendor, Product: Word): LongWord;

implementation

type
  TUsbQuirkEntry = record
    Vendor: Word;
    Product: Word;
    Quirks: LongWord;
  end;

const
  DeviceQuirks: array[0..50] of TUsbQuirkEntry = (
    (Vendor: $0204; Product: $6025; Quirks: UsbQuirkResetResume),
    (Vendor: $03F0; Product: $A31D; Quirks: UsbQuirkDisconnectSuspend),
    (Vendor: $041E; Product: $3020; Quirks: UsbQuirkResetResume),
    (Vendor: $0424; Product: $3503; Quirks: UsbQuirkResetResume),
    (Vendor: $045E; Product: $00E1; Quirks: UsbQuirkResetResume),
    (Vendor: $045E; Product: $0770; Quirks: UsbQuirkResetResume),
    (Vendor: $046A; Product: $0023; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $0825; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $08C1; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $08C2; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $08C3; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $08C5; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $08C6; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $08C7; Quirks: UsbQuirkResetResume),
    (Vendor: $0471; Product: $0155; Quirks: UsbQuirkResetResume),
    (Vendor: $047F; Product: $C008; Quirks: UsbQuirkResetResume),
    (Vendor: $047F; Product: $C013; Quirks: UsbQuirkResetResume),
    (Vendor: $04E7; Product: $0009; Quirks: UsbQuirkResetResume),
    (Vendor: $04E7; Product: $0030; Quirks: UsbQuirkResetResume),
    (Vendor: $0582; Product: $0007; Quirks: UsbQuirkResetResume),
    (Vendor: $0582; Product: $0027; Quirks: UsbQuirkResetResume),
    (Vendor: $058F; Product: $9254; Quirks: UsbQuirkResetResume),
    (Vendor: $05AC; Product: $021A; Quirks: UsbQuirkResetResume),
    (Vendor: $05CC; Product: $2267; Quirks: UsbQuirkResetResume),
    (Vendor: $06BD; Product: $0001; Quirks: UsbQuirkResetResume),
    (Vendor: $06F8; Product: $0804; Quirks: UsbQuirkResetResume),
    (Vendor: $06F8; Product: $3005; Quirks: UsbQuirkResetResume),
    (Vendor: $0763; Product: $0192; Quirks: UsbQuirkResetResume),
    (Vendor: $08EC; Product: $1000; Quirks: UsbQuirkResetResume),
    (Vendor: $0955; Product: $7018; Quirks: UsbQuirkResetResume),
    (Vendor: $0955; Product: $7019; Quirks: UsbQuirkResetResume),
    (Vendor: $0955; Product: $7418; Quirks: UsbQuirkResetResume),
    (Vendor: $0955; Product: $7721; Quirks: UsbQuirkResetResume),
    (Vendor: $0955; Product: $7C18; Quirks: UsbQuirkResetResume),
    (Vendor: $0955; Product: $7E19; Quirks: UsbQuirkResetResume),
    (Vendor: $0955; Product: $7F21; Quirks: UsbQuirkResetResume),
    (Vendor: $0A5C; Product: $2021; Quirks: UsbQuirkResetResume),
    (Vendor: $0A92; Product: $0091; Quirks: UsbQuirkResetResume),
    (Vendor: $0B05; Product: $17E0; Quirks: UsbQuirkIgnoreRemoteWakeup),
    (Vendor: $0C45; Product: $7056; Quirks: UsbQuirkIgnoreRemoteWakeup),
    (Vendor: $1235; Product: $0061; Quirks: UsbQuirkResetResume),
    (Vendor: $1235; Product: $8211; Quirks: UsbQuirkDisconnectSuspend),
    (Vendor: $12D1; Product: $15BB; Quirks: UsbQuirkDisconnectSuspend),
    (Vendor: $12D1; Product: $15C1; Quirks: UsbQuirkDisconnectSuspend),
    (Vendor: $12D1; Product: $15C3; Quirks: UsbQuirkDisconnectSuspend),
    (Vendor: $1516; Product: $8628; Quirks: UsbQuirkResetResume),
    (Vendor: $17EF; Product: $1018; Quirks: UsbQuirkResetResume),
    (Vendor: $17EF; Product: $1019; Quirks: UsbQuirkResetResume),
    (Vendor: $17EF; Product: $A012; Quirks: UsbQuirkDisconnectSuspend),
    (Vendor: $413C; Product: $B062; Quirks: UsbQuirkResetResume),
    (Vendor: $8086; Product: $F1A5; Quirks: UsbQuirkResetResume));

  { Only with AMD's resume quirk. }
  AmdResumeQuirks: array[0..5] of TUsbQuirkEntry = (
    (Vendor: $17EF; Product: $602E; Quirks: UsbQuirkResetResume),
    (Vendor: $093A; Product: $2500; Quirks: UsbQuirkResetResume),
    (Vendor: $093A; Product: $2510; Quirks: UsbQuirkResetResume),
    (Vendor: $093A; Product: $2521; Quirks: UsbQuirkResetResume),
    (Vendor: $03F0; Product: $2B4A; Quirks: UsbQuirkResetResume),
    (Vendor: $046D; Product: $C05A; Quirks: UsbQuirkResetResume));

  { hub.c's USB_VENDOR_SMSC/USB_PRODUCT_USB5534B,
    USB_VENDOR_CYPRESS/USB_PRODUCT_CY7C65632 and
    USB_VENDOR_TEXAS_INSTRUMENTS/USB_PRODUCT_TUSB8041_USB2 and _USB3. }
  HubQuirks: array[0..3] of TUsbQuirkEntry = (
    (Vendor: $0424; Product: $5534; Quirks: UsbQuirkHubDisableAutosuspend),
    (Vendor: $04B4; Product: $6570; Quirks: UsbQuirkHubDisableAutosuspend),
    (Vendor: $0451; Product: $8142; Quirks: UsbQuirkHubDisableAutosuspend),
    (Vendor: $0451; Product: $8140; Quirks: UsbQuirkHubDisableAutosuspend));
  { usb_interface_quirk_list: USB_VENDOR_AND_INTERFACE_INFO(0x046d,
    USB_CLASS_VIDEO, 1, 0). }
  LogitechVendor = $046D;
  { USB_VENDOR_GENESYS_LOGIC. }
  GenesysLogicVendor = $05E3;

function Lookup(const Table: array of TUsbQuirkEntry; Vendor, Product: Word): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Table) do
    if (Table[Index].Vendor = Vendor) and (Table[Index].Product = Product) then
      Result := Result or Table[Index].Quirks;
end;

function UsbDeviceQuirks(Vendor, Product: Word; AmdResumeQuirk: Boolean): LongWord;
begin
  Result := Lookup(DeviceQuirks, Vendor, Product);
  if AmdResumeQuirk then
    Result := Result or Lookup(AmdResumeQuirks, Vendor, Product);
end;

function UsbInterfaceQuirks(Vendor: Word; InterfaceClass, InterfaceSubclass, InterfaceProtocol: Byte): LongWord;
begin
  Result := 0;
  if (Vendor = LogitechVendor) and (InterfaceClass = UsbClassVideo) and (InterfaceSubclass = 1) and
     (InterfaceProtocol = 0) then
    Result := UsbQuirkResetResume;
end;

function UsbHubQuirks(Vendor, Product: Word): LongWord;
begin
  Result := Lookup(HubQuirks, Vendor, Product);
  if Vendor = GenesysLogicVendor then
    Result := Result or UsbQuirkHubCheckPortAutosuspend;
end;

end.
