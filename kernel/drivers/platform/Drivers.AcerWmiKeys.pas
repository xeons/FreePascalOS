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
  acer_wmi_keymap of Linux 7.3.7's acer-wmi.c (the WMID hotkey event's
  key numbers), as it is there, in its order.
}
unit Drivers.AcerWmiKeys;

{$mode objfpc}

interface

uses
  Io.SparseKeymaps;

const
  AcerWmiKeymap: array[0..35] of TSparseKey = (
    (Kind: SparseKeyKey; Code: $01; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $03; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $04; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $12; LinuxCode: LinuxKeyBluetooth; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $21; LinuxCode: LinuxKeyProg1; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $22; LinuxCode: LinuxKeyProg2; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $23; LinuxCode: LinuxKeyProg3; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $24; LinuxCode: LinuxKeyProg4; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $27; LinuxCode: LinuxKeyHelp; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $29; LinuxCode: LinuxKeyProg3; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $41; LinuxCode: LinuxKeyMute; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $42; LinuxCode: LinuxKeyPreviousSong; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $4D; LinuxCode: LinuxKeyPreviousSong; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $43; LinuxCode: LinuxKeyNextSong; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $4E; LinuxCode: LinuxKeyNextSong; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $44; LinuxCode: LinuxKeyPlayPause; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $4F; LinuxCode: LinuxKeyPlayPause; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $45; LinuxCode: LinuxKeyStop; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $50; LinuxCode: LinuxKeyStop; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $48; LinuxCode: LinuxKeyVolumeUp; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $49; LinuxCode: LinuxKeyVolumeDown; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $4A; LinuxCode: LinuxKeyVolumeDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $61; LinuxCode: LinuxKeyUnknown; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $62; LinuxCode: LinuxKeyBrightnessUp; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $63; LinuxCode: LinuxKeyBrightnessDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $64; LinuxCode: LinuxKeySwitchVideoMode; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $81; LinuxCode: LinuxKeySleep; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $82; LinuxCode: LinuxKeyTouchpadToggle; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $84; LinuxCode: LinuxKeyKeyboardLightToggle; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: LinuxKeyTouchpadOn; LinuxCode: LinuxKeyTouchpadOn; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: LinuxKeyTouchpadOff; LinuxCode: LinuxKeyTouchpadOff; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $83; LinuxCode: LinuxKeyTouchpadToggle; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $85; LinuxCode: LinuxKeyTouchpadToggle; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $86; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: $87; LinuxCode: LinuxKeyPower; SwitchValue: 0),
    (Kind: SparseKeyEnd; Code: 0; LinuxCode: 0; SwitchValue: 0));

implementation

end.
