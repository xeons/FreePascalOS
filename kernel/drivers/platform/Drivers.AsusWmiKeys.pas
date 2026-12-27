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
  The facts of Linux 7.3.7's asus-wmi and asus-nb-wmi
  (drivers/platform/x86/asus-wmi.c, asus-wmi.h, asus-nb-wmi.c,
  include/linux/platform_data/x86/asus-wmi.h) the Asus WMI driver
  (Drivers.AsusWmi) uses: the GUIDs, the method and device ids, the
  DSTS bits, the event codes, asus_nb_wmi_keymap and what
  asus_wmi_handle_event_code does with a code before the keymap.

  Plain Pascal (the platform driver host test runs it).
}
unit Drivers.AsusWmiKeys;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.SparseKeymaps;

const
  AsusWmiManagementGuid = '97845ED0-4E6D-11DE-8A39-0800200C9A66';
  AsusNotebookEventGuid = '0B3CBB35-E3C2-45ED-91C2-4C5A6D195D1C';
  { The PNP0C14 _UID of models that use DCTS instead of DSTS. }
  AsusUidAsusWmi = 'ASUSWMI';

  AsusMethodSpec = $43455053;
  AsusMethodSfun = $4E554653;
  AsusMethodDevs = $53564544;
  AsusMethodDsts = $53545344;
  AsusMethodDcts = $53544344;
  AsusMethodInit = $54494E49;
  AsusUnsupportedMethod = $FFFFFFFE;

  AsusDeviceCwap = $00010003;
  AsusDeviceWlan = $00010011;
  AsusDeviceWlanLed = $00010012;
  AsusDeviceBluetooth = $00010013;
  AsusDeviceGps = $00010015;
  AsusDeviceWimax = $00010017;
  AsusDeviceWwan3g = $00010019;
  AsusDeviceUwb = $00010021;
  AsusDeviceBacklight = $00050011;
  AsusDeviceKeyboardBacklight = $00050021;
  AsusDeviceFnLock = $00100023;
  AsusDeviceCpuFanControl = $00110013;
  AsusDeviceGpuFanControl = $00110014;
  AsusDeviceFanBoostMode = $00110018;
  AsusDeviceThrottleThermalPolicy = $00120075;
  AsusDeviceThrottleThermalPolicyVivo = $00110019;
  AsusDeviceBatteryChargeLimit = $00120057;

  AsusStatusBit = $00000001;
  AsusUnknownBit = $00000002;
  AsusPresenceBit = $00010000;
  AsusUserBit = $00020000;
  AsusFnLockBiosDisabled = $00000001;

  { WMI_EVENT_MASK. }
  AsusEventMask = $FFFF;
  AsusWmiBrightnessDown = $2E;
  AsusWmiBrightnessUp = $2F;
  AsusWmiKeyArmoury = $FFFF01;
  AsusNotifyBrightnessUpFirst = $11;
  AsusNotifyBrightnessDownLast = $2E;
  AsusNotifyFnLockToggle = $4E;
  AsusNotifyKeyboardBrightnessUp = $C4;
  AsusNotifyKeyboardBrightnessDown = $C5;
  AsusNotifyKeyboardBrightnessToggle = $C7;
  AsusNotifyFanBoostMode = $99;
  AsusNotifyThrottlePolicy = $AE;
  AsusNotifyKeystone = $B4;
  { ASUS_EV_MAX_BRIGHTNESS. }
  AsusKeyboardMaximumLevel = 3;

  AsusNotebookKeymap: array[0..81] of TSparseKey = (
    (Kind: SparseKeyKey; Code: AsusWmiBrightnessDown; LinuxCode: LinuxKeyBrightnessDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: AsusWmiBrightnessUp; LinuxCode: LinuxKeyBrightnessUp; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $2A; LinuxCode: LinuxKeySelectiveScreenshot; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $2B; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $2C; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $2D; LinuxCode: LinuxKeyDisplayToggle; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $30; LinuxCode: LinuxKeyVolumeUp; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $31; LinuxCode: LinuxKeyVolumeDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $32; LinuxCode: LinuxKeyMute; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $33; LinuxCode: LinuxKeyScreenLock; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $35; LinuxCode: LinuxKeyScreenLock; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $38; LinuxCode: LinuxKeyProg3; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $40; LinuxCode: LinuxKeyPreviousSong; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $41; LinuxCode: LinuxKeyNextSong; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $43; LinuxCode: LinuxKeyStopCd; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $45; LinuxCode: LinuxKeyPlayPause; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $4C; LinuxCode: LinuxKeyMedia; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $50; LinuxCode: LinuxKeyEmail; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $51; LinuxCode: LinuxKeyWww; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $55; LinuxCode: LinuxKeyCalc; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $57; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $58; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $5C; LinuxCode: LinuxKeyF15; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $5D; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $5E; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $5F; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $60; LinuxCode: LinuxKeyTouchpadOn; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $61; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $62; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $63; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $64; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $65; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $66; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $67; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $6B; LinuxCode: LinuxKeyTouchpadToggle; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $6E; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $71; LinuxCode: LinuxKeyF13; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $79; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $7A; LinuxCode: LinuxKeyAlsToggle; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $7B; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $7C; LinuxCode: LinuxKeyMicMute; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $7D; LinuxCode: LinuxKeyBluetooth; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $7E; LinuxCode: LinuxKeyBluetooth; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $82; LinuxCode: LinuxKeyCamera; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $85; LinuxCode: LinuxKeyCamera; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $86; LinuxCode: LinuxKeyProg1; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $88; LinuxCode: LinuxKeyRfKill; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $8A; LinuxCode: LinuxKeyProg1; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $8B; LinuxCode: LinuxKeyProg3; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $8C; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $8D; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $8E; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $8F; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $90; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $91; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $92; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $93; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $95; LinuxCode: LinuxKeyMedia; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $99; LinuxCode: LinuxKeyPhone; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $9D; LinuxCode: LinuxKeyFnF; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A0; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A1; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A2; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A3; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A4; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A5; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A6; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $A7; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $AE; LinuxCode: LinuxKeyFnF5; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $B3; LinuxCode: LinuxKeyProg4; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $B5; LinuxCode: LinuxKeyCalc; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $C0; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C4; LinuxCode: LinuxKeyKeyboardLightUp; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $C5; LinuxCode: LinuxKeyKeyboardLightDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $CA; LinuxCode: LinuxKeyF13; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $CB; LinuxCode: LinuxKeyF14; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $C6; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $CF; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $FA; LinuxCode: LinuxKeyProg2; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $BD; LinuxCode: LinuxKeyProg2; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: AsusWmiKeyArmoury; LinuxCode: LinuxKeyProg3; SwitchValue: 0),
    (Kind: SparseKeyEnd; Code: 0; LinuxCode: 0; SwitchValue: 0));

type
  { What asus_wmi_handle_event_code does with a code (after the key
    filter) before it reaches the keymap. }
  TAsusEventAction = (AsusEventIgnore, AsusEventKeyboardUp, AsusEventKeyboardDown, AsusEventKeyboardToggle,
    AsusEventFnLockToggle, AsusEventFanMode, AsusEventKeystone, AsusEventKey);

{ asus_nb_wmi_key_filter with no quirk (key_wlan_event 0): the
  brightness keys are ignored when the ACPI video driver reports them
  (VideoHandlesBrightness), the volume keys (30h up, 31h down, 32h mute)
  when the keyboard sent them itself (KeyboardReportsVolume). -1:
  ignored. }
function FilterAsusEventCode(Code: LongWord; VideoHandlesBrightness, KeyboardReportsVolume: Boolean): LongInt;
function AsusEventActionOf(Code: LongWord): TAsusEventAction;
{ kbd_led_update_all and do_kbd_led_set: a level below 0 sets nothing
  (-1), one above AsusKeyboardMaximumLevel is clamped to it. }
function ClampAsusKeyboardLevel(Level: LongInt): LongInt;
{ asus_wmi_get_devstate_bits with ASUS_WMI_DSTS_STATUS_BIT (the
  "simple" state): -1 when not present or unknown, else 0 or 1. }
function AsusSimpleState(Value: LongWord): LongInt;

implementation

const
  AsusWmiVolumeUp = $30;
  AsusWmiVolumeMute = $32;

function FilterAsusEventCode(Code: LongWord; VideoHandlesBrightness, KeyboardReportsVolume: Boolean): LongInt;
begin
  Result := LongInt(Code);
  if ((Code = AsusWmiBrightnessDown) or (Code = AsusWmiBrightnessUp)) and VideoHandlesBrightness then
    Result := -1;
  if (Code >= AsusWmiVolumeUp) and (Code <= AsusWmiVolumeMute) and KeyboardReportsVolume then
    Result := -1;
end;

function AsusEventActionOf(Code: LongWord): TAsusEventAction;
begin
  case Code of
    AsusNotifyKeyboardBrightnessUp: Result := AsusEventKeyboardUp;
    AsusNotifyKeyboardBrightnessDown: Result := AsusEventKeyboardDown;
    AsusNotifyKeyboardBrightnessToggle: Result := AsusEventKeyboardToggle;
    AsusNotifyFnLockToggle: Result := AsusEventFnLockToggle;
    AsusNotifyKeystone: Result := AsusEventKeystone;
    AsusNotifyFanBoostMode, AsusNotifyThrottlePolicy: Result := AsusEventFanMode;
  else
    Result := AsusEventKey;
  end;
end;

function ClampAsusKeyboardLevel(Level: LongInt): LongInt;
begin
  Result := Level;
  if Result < 0 then
    Exit(-1);
  if Result > AsusKeyboardMaximumLevel then
    Result := AsusKeyboardMaximumLevel;
end;

function AsusSimpleState(Value: LongWord): LongInt;
begin
  if (Value = $FFFFFFFF) or ((Value and AsusPresenceBit) = 0) or ((Value and AsusUnknownBit) <> 0) then
    Exit(-1);
  Result := LongInt(Value and AsusStatusBit);
end;

end.
