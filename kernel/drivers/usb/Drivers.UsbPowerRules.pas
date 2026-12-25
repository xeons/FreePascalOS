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
  The USB core's runtime power rules (migration phase 4a;
  docs/architecture/driver-framework-runtime-power.md), from Linux
  7.3.7's drivers/usb/core/driver.c, hub.c and usb.c and
  drivers/usb/host/xhci-pci.c, kept apart from the drivers so the host
  test (tools/RuntimePowerTest) can check them:

  - autosuspend_check: a device may autosuspend only if none of its
    interfaces whose runtime power is on is held, every interface
    driver that needs remote wakeup gets it (the device can wake, and a
    controller that cannot receive wakeups is not directly above it),
    and a device that must be reset on resume (USB_QUIRK_RESET_RESUME)
    has interface drivers that support a reset resume and need no
    remote wakeup. Interfaces whose runtime power is off are left out:
    they are unbound, or their driver does not support autosuspend and
    holds the device up as an active child. Here an open isochronous
    stream holds the device too (Linux's audio and video drivers hold
    their interface while streaming);
  - the device's remote wakeup is armed (do_remote_wakeup) when any of
    its interfaces needs it;
  - usb_enable_remote_wakeup's request: SET_FEATURE(DEVICE_REMOTE_WAKEUP)
    for a device below SuperSpeed, SET_FEATURE(FUNCTION_SUSPEND) on its
    first interface with the remote wake and low power bits for a
    SuperSpeed one; and finish_port_resume's check that disarms it;
  - the defaults: CONFIG_USB_AUTOSUSPEND_DELAY's 2 s (usbcore.autosuspend,
    here usb.autosuspend=SECONDS, negative for never), every device's
    autosuspend forbidden (usb_new_device) but a hub's, which is allowed
    with no delay (hub_probe) unless a quirk keeps it up;
  - which xHCI controllers runtime power is allowed for from the start
    (xhci-pci.c's XHCI_DEFAULT_PM_RUNTIME_ALLOW: AMD's 43f7, Intel's
    Alpine Ridge, Titan Ridge, Ice Lake, Tiger Lake and Maple Ridge
    controllers, and every controller of xHCI 1.2 or later).

  Plain Pascal with no kernel dependencies.
}
unit Drivers.UsbPowerRules;

{$mode objfpc}

interface

const
  { CONFIG_USB_AUTOSUSPEND_DELAY's default, seconds. }
  UsbAutosuspendDelaySeconds = 2;
  { USB_RESUME_TIMEOUT (include/linux/usb.h): resume signaling. }
  UsbResumeTimeoutMilliseconds = 40;
  { TRSMRCY: after resume signaling, before the device is spoken to
    (usb_port_resume's msleep(10)). }
  UsbResumeRecoveryMilliseconds = 10;
  { usb_port_suspend: a device has up to 10 ms to suspend fully. }
  UsbSuspendSettleMilliseconds = 10;

  UsbRequestGetStatus = 0;
  UsbRequestClearFeature = 1;
  UsbRequestSetFeature = 3;
  UsbRecipientDevice = 0;
  UsbRecipientInterface = 1;
  UsbFeatureDeviceRemoteWakeup = 1;
  UsbFeatureFunctionSuspend = 0;
  { USB_INTRF_FUNC_SUSPEND_LP and _RW (wIndex's high byte). }
  UsbFunctionSuspendLowPower = 1 shl (8 + 0);
  UsbFunctionSuspendRemoteWake = 1 shl (8 + 1);
  { GET_STATUS answers: a device's remote wakeup bit; an interface's
    function remote wake capable and armed bits. }
  UsbDeviceStatusRemoteWakeup = 1 shl 1;
  UsbInterfaceStatusRemoteWakeCapable = 1 shl 0;
  UsbInterfaceStatusRemoteWake = 1 shl 1;
  { The configuration descriptor's bmAttributes remote wakeup bit. }
  UsbConfigurationRemoteWakeup = $20;

  UsbAutosuspendQuirkResetResume = $1;

type
  { An interface as autosuspend_check looks at it. }
  TUsbInterfacePowerState = record
    { Its runtime power is on (disable_depth 0): bound to a driver that
      supports autosuspend. }
    RuntimeEnabled: Boolean;
    UsageCount: LongInt;
    NeedsRemoteWakeup: Boolean;
    { Its driver has a reset_resume routine. }
    DriverHasResetResume: Boolean;
  end;

  TUsbAutosuspendAnswer = (
    UsbAutosuspendAllowed,
    { -EBUSY: an interface is in use (or a stream open). }
    UsbAutosuspendBusy,
    { -EOPNOTSUPP: remote wakeup needed but not there, or a reset
      resume its drivers cannot take. }
    UsbAutosuspendNotSupported,
    { -ENODEV: the device is gone. }
    UsbAutosuspendGone);

  TUsbAutosuspendDevice = record
    Gone: Boolean;
    Quirks: LongWord;
    { device_can_wakeup: its configuration says so and no quirk says
      otherwise. }
    CanWake: Boolean;
    { Directly below a root hub whose controller cannot receive wakeups
      (cant_recv_wakeups; never for xHCI). }
    OnRootPortWithoutWakeups: Boolean;
    StreamsOpen: Boolean;
  end;

  TUsbRemoteWakeRequest = record
    RequestType: Byte;
    Request: Byte;
    Value: Word;
    Index: Word;
  end;

{ autosuspend_check over Count interfaces; DoRemoteWakeup is set when
  the answer is allowed. }
function CheckUsbAutosuspend(constref Device: TUsbAutosuspendDevice;
  const Interfaces: array of TUsbInterfacePowerState; Count: Integer;
  out DoRemoteWakeup: Boolean): TUsbAutosuspendAnswer;
{ usb_enable_remote_wakeup and usb_disable_remote_wakeup's requests. }
procedure UsbRemoteWakeRequest(SuperSpeed, Enable: Boolean; out Request: TUsbRemoteWakeRequest);
{ Whether the device can wake (usb_set_device_state's wakeup). }
function UsbDeviceCanWake(ConfigurationAttributes: Byte; Quirks: LongWord; IgnoreRemoteWakeupQuirk: LongWord): Boolean;
{ finish_port_resume: whether the status it read says remote wakeup is
  still armed and is to be disarmed. }
function UsbRemoteWakeStillArmed(SuperSpeed: Boolean; Status: Word): Boolean;
{ The delay a device gets, milliseconds (negative: never), from
  usb.autosuspend's seconds; and a hub's (0 unless the delay is
  negative). }
function UsbDeviceAutosuspendDelay(Seconds: LongInt): LongInt;
function UsbHubAutosuspendDelay(DeviceDelay: LongInt): LongInt;
{ XHCI_DEFAULT_PM_RUNTIME_ALLOW. }
function XhciRuntimePowerAllowedByDefault(Vendor, DeviceId, InterfaceVersion: Word): Boolean;

const
  { xhci_pci_quirks's suspend and resume quirks. }
  XhciQuirkResetOnResume = $1;
  XhciQuirkSuspendDelay = $2;
  XhciQuirkSnpsBrokenSuspend = $4;
  XhciQuirkSlowSuspend = $8;
  { XHCI_MAX_HALT_USEC; xhci_suspend waits twice that for the halt. }
  XhciMaximumHaltMicroseconds = 32 * 1000;

{ Those of a controller by its PCI ids. }
function XhciSuspendQuirks(Vendor, DeviceId: Word; Revision: Byte): LongWord;

implementation

const
  PciVendorIntel = $8086;
  PciVendorAmd = $1022;
  { xhci-pci.c's ids. }
  XhciAllowedIntel: array[0..10] of Word = (
    $15B5, { ALPINE_RIDGE_2C }
    $15B6, { ALPINE_RIDGE_4C }
    $15C1, { ALPINE_RIDGE_LP }
    $15DB, { ALPINE_RIDGE_C_2C }
    $15D4, { ALPINE_RIDGE_C_4C }
    $15E9, { TITAN_RIDGE_2C }
    $15EC, { TITAN_RIDGE_4C }
    $15F0, { TITAN_RIDGE_DD }
    $8A13, { ICE_LAKE }
    $9A13, { TIGER_LAKE }
    $1138); { MAPLE_RIDGE }
  XhciAllowedAmd = $43F7;
  PciVendorFrescoLogic = $1B73;
  FrescoLogicPdk = $1000;
  PciVendorEtron = $1B6F;
  EtronEj168 = $7023;
  EtronEj188 = $7052;
  PciVendorRenesas = $1912;
  PciVendorVia = $1106;
  PciVendorPhytium = $1DB7;
  PhytiumXhci = $DC27;
  PciVendorAsmedia = $1B21;
  Asmedia3042 = $3042;
  PciVendorZhaoxin = $1D17;
  { "xHC spec requires PCI devices to support D3hot and D3cold". }
  XhciVersionRequiringD3 = $0120;

function CheckUsbAutosuspend(constref Device: TUsbAutosuspendDevice;
  const Interfaces: array of TUsbInterfacePowerState; Count: Integer;
  out DoRemoteWakeup: Boolean): TUsbAutosuspendAnswer;
var
  Index: Integer;
  Wake: Boolean;
begin
  DoRemoteWakeup := False;
  if Device.Gone then
    Exit(UsbAutosuspendGone);
  Wake := False;
  for Index := 0 to Count - 1 do
  begin
    if not Interfaces[Index].RuntimeEnabled then
      Continue;
    if Interfaces[Index].UsageCount > 0 then
      Exit(UsbAutosuspendBusy);
    Wake := Wake or Interfaces[Index].NeedsRemoteWakeup;
    if ((Device.Quirks and UsbAutosuspendQuirkResetResume) <> 0) and
       (not Interfaces[Index].DriverHasResetResume or Interfaces[Index].NeedsRemoteWakeup) then
      Exit(UsbAutosuspendNotSupported);
  end;
  if Wake and not Device.CanWake then
    Exit(UsbAutosuspendNotSupported);
  if Wake and Device.OnRootPortWithoutWakeups then
    Exit(UsbAutosuspendNotSupported);
  if Device.StreamsOpen then
    Exit(UsbAutosuspendBusy);
  DoRemoteWakeup := Wake;
  Result := UsbAutosuspendAllowed;
end;

procedure UsbRemoteWakeRequest(SuperSpeed, Enable: Boolean; out Request: TUsbRemoteWakeRequest);
begin
  if not SuperSpeed then
  begin
    Request.RequestType := UsbRecipientDevice;
    if Enable then
      Request.Request := UsbRequestSetFeature
    else
      Request.Request := UsbRequestClearFeature;
    Request.Value := UsbFeatureDeviceRemoteWakeup;
    Request.Index := 0;
  end
  else
  begin
    { Both ways a SET_FEATURE(FUNCTION_SUSPEND) on interface 0, its
      options in wIndex's high byte. }
    Request.RequestType := UsbRecipientInterface;
    Request.Request := UsbRequestSetFeature;
    Request.Value := UsbFeatureFunctionSuspend;
    if Enable then
      Request.Index := UsbFunctionSuspendRemoteWake or UsbFunctionSuspendLowPower
    else
      Request.Index := 0;
  end;
end;

function UsbDeviceCanWake(ConfigurationAttributes: Byte; Quirks: LongWord; IgnoreRemoteWakeupQuirk: LongWord): Boolean;
begin
  Result := ((Quirks and IgnoreRemoteWakeupQuirk) = 0) and
    ((ConfigurationAttributes and UsbConfigurationRemoteWakeup) <> 0);
end;

function UsbRemoteWakeStillArmed(SuperSpeed: Boolean; Status: Word): Boolean;
begin
  if not SuperSpeed then
    Result := (Status and UsbDeviceStatusRemoteWakeup) <> 0
  else
    Result := (Status and (UsbInterfaceStatusRemoteWakeCapable or UsbInterfaceStatusRemoteWake)) <> 0;
end;

function UsbDeviceAutosuspendDelay(Seconds: LongInt): LongInt;
begin
  if Seconds < 0 then
    Result := -1
  else
    Result := Seconds * 1000;
end;

function UsbHubAutosuspendDelay(DeviceDelay: LongInt): LongInt;
begin
  if DeviceDelay >= 0 then
    Result := 0
  else
    Result := DeviceDelay;
end;

function XhciRuntimePowerAllowedByDefault(Vendor, DeviceId, InterfaceVersion: Word): Boolean;
var
  Index: Integer;
begin
  if InterfaceVersion >= XhciVersionRequiringD3 then
    Exit(True);
  if (Vendor = PciVendorAmd) and (DeviceId = XhciAllowedAmd) then
    Exit(True);
  if Vendor = PciVendorIntel then
    for Index := 0 to High(XhciAllowedIntel) do
      if XhciAllowedIntel[Index] = DeviceId then
        Exit(True);
  Result := False;
end;

function XhciSuspendQuirks(Vendor, DeviceId: Word; Revision: Byte): LongWord;
begin
  Result := 0;
  if (Vendor = PciVendorFrescoLogic) and (DeviceId = FrescoLogicPdk) and (Revision = $4) then
    Result := Result or XhciQuirkSlowSuspend;
  if (Vendor = PciVendorAmd) and ((DeviceId = $145C) or (DeviceId = $15E0) or (DeviceId = $15E1) or
     (DeviceId = $43BB)) then
    Result := Result or XhciQuirkSuspendDelay;
  if (Vendor = PciVendorAmd) and ((DeviceId = $15E0) or (DeviceId = $15E1)) then
    Result := Result or XhciQuirkSnpsBrokenSuspend;
  if ((Vendor = PciVendorAmd) and (DeviceId = $15E5)) or
     ((Vendor = PciVendorEtron) and ((DeviceId = EtronEj168) or (DeviceId = EtronEj188))) or
     ((Vendor = PciVendorRenesas) and (DeviceId = $0015)) or
     (Vendor = PciVendorVia) or
     ((Vendor = PciVendorPhytium) and (DeviceId = PhytiumXhci)) or
     ((Vendor = PciVendorAsmedia) and (DeviceId = Asmedia3042)) or
     ((Vendor = PciVendorZhaoxin) and (DeviceId = $9202)) then
    Result := Result or XhciQuirkResetOnResume;
end;

end.
