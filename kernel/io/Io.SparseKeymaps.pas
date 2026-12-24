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
  Sparse keymaps, as Linux's drivers/input/sparse-keymap.c has them for
  the platform drivers (WMI hotkeys, the Intel virtual buttons): a table
  of entries, each a firmware event code with what it is:
    SparseKeyKey     a key (its Linux input code, KEY_*);
    SparseKeyIgnore  nothing is reported (but the code is known);
    SparseKeySwitch  a switch set to the entry's value (SW_*);
  ended by SparseKeyEnd. The first entry with the code is the one
  (sparse_keymap_entry_from_scancode); a code no entry has is reported
  as KEY_UNKNOWN, pressed and released (sparse_keymap_report_event).

  Linux's key codes become this system's (LinuxKeyToKeyCode): the set 1
  codes the system has for the media, volume, power and browser keys,
  brightness and the radio button its own (Abi), any other key
  KeyCodeLinuxInput plus its Linux code. The codes below are those of
  include/uapi/linux/input-event-codes.h.

  Plain Pascal (the ACPI device host test runs the keymaps).
}
unit Io.SparseKeymaps;

{$mode objfpc}
{$pointermath on}

interface

const
  LinuxKeyLeftShift = 42;
  LinuxKeyMute = 113;
  LinuxKeyVolumeDown = 114;
  LinuxKeyVolumeUp = 115;
  LinuxKeyPower = 116;
  LinuxKeyLeftMeta = 125;
  LinuxKeyStop = 128;
  LinuxKeyHelp = 138;
  LinuxKeyCalc = 140;
  LinuxKeySleep = 142;
  LinuxKeyWakeUp = 143;
  LinuxKeyProg1 = 148;
  LinuxKeyProg2 = 149;
  LinuxKeyWww = 150;
  LinuxKeyScreenLock = 152;
  LinuxKeyMail = 155;
  LinuxKeyComputer = 157;
  LinuxKeyNextSong = 163;
  LinuxKeyPlayPause = 164;
  LinuxKeyPreviousSong = 165;
  LinuxKeyStopCd = 166;
  LinuxKeyPhone = 169;
  LinuxKeyHomePage = 172;
  LinuxKeyF13 = 183;
  LinuxKeyF14 = 184;
  LinuxKeyF15 = 185;
  LinuxKeyProg3 = 202;
  LinuxKeyProg4 = 203;
  LinuxKeyCamera = 212;
  LinuxKeyEmail = 215;
  LinuxKeyBrightnessDown = 224;
  LinuxKeyBrightnessUp = 225;
  LinuxKeyMedia = 226;
  LinuxKeySwitchVideoMode = 227;
  LinuxKeyKeyboardLightToggle = 228;
  LinuxKeyKeyboardLightDown = 229;
  LinuxKeyKeyboardLightUp = 230;
  LinuxKeyBattery = 236;
  LinuxKeyBluetooth = 237;
  LinuxKeyWlan = 238;
  LinuxKeyUnknown = 240;
  LinuxKeyBrightnessCycle = 243;
  { KEY_BRIGHTNESS_ZERO is KEY_BRIGHTNESS_AUTO. }
  LinuxKeyBrightnessZero = 244;
  LinuxKeyDisplayOff = 245;
  LinuxKeyRfKill = 247;
  LinuxKeyMicMute = 248;
  LinuxKeyDisplayToggle = $1AF;
  LinuxKeyFnF5 = $1D6;
  LinuxKeyFnF = $1E2;
  LinuxKeyTouchpadToggle = $212;
  LinuxKeyTouchpadOn = $213;
  LinuxKeyTouchpadOff = $214;
  LinuxKeyAlsToggle = $230;
  LinuxKeyRotateLockToggle = $231;
  LinuxKeySelectiveScreenshot = $27A;

  LinuxSwitchTabletMode = $01;
  LinuxSwitchDock = $05;

type
  TSparseKeyKind = (SparseKeyEnd, SparseKeyKey, SparseKeyIgnore, SparseKeySwitch);

  TSparseKey = record
    Kind: TSparseKeyKind;
    Code: LongWord;
    { SparseKeyKey: the Linux key; SparseKeySwitch: the Linux switch. }
    LinuxCode: Word;
    { SparseKeySwitch: the value it reports. }
    SwitchValue: Byte;
  end;
  PSparseKey = ^TSparseKey;

{ The first entry of Map (ended by SparseKeyEnd) with Code, nil if none. }
function FindSparseKey(Map: PSparseKey; Code: LongWord): PSparseKey;
{ This system's key code for a Linux key (KeyCode*). }
function LinuxKeyToKeyCode(LinuxKey: Word): LongWord;
{ This system's switch (InputSwitch*) for a Linux switch; False if it
  has none. }
function LinuxSwitchToSwitch(LinuxSwitch: Word; out Switch: LongWord): Boolean;
{ The KEY_ name of the keys the maps use (for the log); 'KEY_?' else. }
function LinuxKeyName(LinuxKey: Word): PChar;

implementation

uses
  Abi.SystemCalls;

function FindSparseKey(Map: PSparseKey; Code: LongWord): PSparseKey;
begin
  Result := nil;
  if Map = nil then
    Exit;
  while Map^.Kind <> SparseKeyEnd do
  begin
    if Map^.Code = Code then
      Exit(Map);
    Inc(Map);
  end;
end;

function LinuxKeyToKeyCode(LinuxKey: Word): LongWord;
begin
  case LinuxKey of
    LinuxKeyMute: Result := KeyCodeMute;
    LinuxKeyVolumeDown: Result := KeyCodeVolumeDown;
    LinuxKeyVolumeUp: Result := KeyCodeVolumeUp;
    LinuxKeyPower: Result := KeyCodePower;
    { Set 1's left Windows key: E0 5B. }
    LinuxKeyLeftMeta: Result := $5B or KeyCodeExtended;
    LinuxKeyCalc: Result := KeyCodeCalculator;
    LinuxKeySleep: Result := KeyCodeSleep;
    LinuxKeyWakeUp: Result := KeyCodeWake;
    LinuxKeyWww, LinuxKeyHomePage: Result := KeyCodeBrowserHome;
    LinuxKeyMail, LinuxKeyEmail: Result := KeyCodeMail;
    LinuxKeyComputer: Result := KeyCodeMyComputer;
    LinuxKeyNextSong: Result := KeyCodeNextTrack;
    LinuxKeyPlayPause: Result := KeyCodePlayPause;
    LinuxKeyPreviousSong: Result := KeyCodePreviousTrack;
    LinuxKeyStopCd: Result := KeyCodeStopMedia;
    LinuxKeyMedia: Result := KeyCodeMediaSelect;
    LinuxKeyBrightnessDown: Result := KeyCodeBrightnessDown;
    LinuxKeyBrightnessUp: Result := KeyCodeBrightnessUp;
    LinuxKeyRfKill: Result := KeyCodeAirplaneMode;
  else
    Result := KeyCodeLinuxInput + LinuxKey;
  end;
end;

function LinuxSwitchToSwitch(LinuxSwitch: Word; out Switch: LongWord): Boolean;
begin
  Result := True;
  case LinuxSwitch of
    LinuxSwitchTabletMode: Switch := InputSwitchTabletMode;
    LinuxSwitchDock: Switch := InputSwitchDock;
  else
    Switch := InputSwitchTabletMode;
    Result := False;
  end;
end;

function LinuxKeyName(LinuxKey: Word): PChar;
begin
  case LinuxKey of
    LinuxKeyMute: Result := 'KEY_MUTE';
    LinuxKeyVolumeDown: Result := 'KEY_VOLUMEDOWN';
    LinuxKeyVolumeUp: Result := 'KEY_VOLUMEUP';
    LinuxKeyPower: Result := 'KEY_POWER';
    LinuxKeyLeftMeta: Result := 'KEY_LEFTMETA';
    LinuxKeyHelp: Result := 'KEY_HELP';
    LinuxKeyCalc: Result := 'KEY_CALC';
    LinuxKeySleep: Result := 'KEY_SLEEP';
    LinuxKeyProg1: Result := 'KEY_PROG1';
    LinuxKeyProg2: Result := 'KEY_PROG2';
    LinuxKeyProg3: Result := 'KEY_PROG3';
    LinuxKeyProg4: Result := 'KEY_PROG4';
    LinuxKeyWww: Result := 'KEY_WWW';
    LinuxKeyScreenLock: Result := 'KEY_SCREENLOCK';
    LinuxKeyEmail: Result := 'KEY_EMAIL';
    LinuxKeyNextSong: Result := 'KEY_NEXTSONG';
    LinuxKeyPlayPause: Result := 'KEY_PLAYPAUSE';
    LinuxKeyPreviousSong: Result := 'KEY_PREVIOUSSONG';
    LinuxKeyStopCd: Result := 'KEY_STOPCD';
    LinuxKeyCamera: Result := 'KEY_CAMERA';
    LinuxKeyBrightnessDown: Result := 'KEY_BRIGHTNESSDOWN';
    LinuxKeyBrightnessUp: Result := 'KEY_BRIGHTNESSUP';
    LinuxKeyMedia: Result := 'KEY_MEDIA';
    LinuxKeySwitchVideoMode: Result := 'KEY_SWITCHVIDEOMODE';
    LinuxKeyKeyboardLightToggle: Result := 'KEY_KBDILLUMTOGGLE';
    LinuxKeyKeyboardLightDown: Result := 'KEY_KBDILLUMDOWN';
    LinuxKeyKeyboardLightUp: Result := 'KEY_KBDILLUMUP';
    LinuxKeyBluetooth: Result := 'KEY_BLUETOOTH';
    LinuxKeyWlan: Result := 'KEY_WLAN';
    LinuxKeyUnknown: Result := 'KEY_UNKNOWN';
    LinuxKeyRfKill: Result := 'KEY_RFKILL';
    LinuxKeyBrightnessCycle: Result := 'KEY_BRIGHTNESS_CYCLE';
    LinuxKeyBrightnessZero: Result := 'KEY_BRIGHTNESS_ZERO';
    LinuxKeyDisplayOff: Result := 'KEY_DISPLAY_OFF';
    LinuxKeyMicMute: Result := 'KEY_MICMUTE';
    LinuxKeyDisplayToggle: Result := 'KEY_DISPLAYTOGGLE';
    LinuxKeyTouchpadToggle: Result := 'KEY_TOUCHPAD_TOGGLE';
    LinuxKeyTouchpadOn: Result := 'KEY_TOUCHPAD_ON';
    LinuxKeyTouchpadOff: Result := 'KEY_TOUCHPAD_OFF';
    LinuxKeyRotateLockToggle: Result := 'KEY_ROTATE_LOCK_TOGGLE';
    LinuxKeySelectiveScreenshot: Result := 'KEY_SELECTIVE_SCREENSHOT';
  else
    Result := 'KEY_?';
  end;
end;

end.
