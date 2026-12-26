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
  msi-wmi's keys (Linux 7.3.7's msi-wmi.c): msi_wmi_keymap, the event
  code an event's data gives (an integer, or a buffer's first byte: its
  key, the second its state, ignored, as no release comes), and the
  MSI event GUID's quirk_last_pressed (an event within 50 ms of the
  last one taken is dropped: one press can raise 10 to 20 GPEs).
}
unit Drivers.MsiWmiKeys;

{$mode objfpc}

interface

uses
  Io.SparseKeymaps;

const
  MsiWmiBiosGuid = '551A1F84-FBDD-4125-91DB-3EA8F44F1D45';
  MsiWmiMsiEventGuid = 'B6F3EEF2-3D2F-49DC-9DE3-85BCE18C62F2';
  MsiWmiWindEventGuid = '5B3CC38A-40D9-7245-8AE6-1145B751BE3F';

  MsiKeyBrightnessUp = $D0;
  MsiKeyBrightnessDown = $D1;
  MsiKeyVolumeUp = $D2;
  MsiKeyVolumeDown = $D3;
  MsiKeyMute = $D4;
  WindKeyTouchpad = $08;
  WindKeyBluetooth = $56;
  WindKeyCamera = $57;
  WindKeyWlan = $5F;
  WindKeyTurbo = $60;
  WindKeyEco = $69;
  ClawKeyVolumeDown = $21;
  ClawKeyCenter = $29;
  ClawKeyQuickLong = $2A;
  ClawKeyVolumeUp = $32;
  ClawKeyQuickShort = $58;

  { backlight_map: the levels of the BIOS block's instances 1 (get)
    and 0 (set). }
  MsiWmiBacklightMap: array[0..5] of Byte = ($00, $33, $66, $99, $CC, $FF);

  MsiWmiKeymap: array[0..19] of TSparseKey = (
    (Kind: SparseKeyKey; Code: MsiKeyBrightnessUp; LinuxCode: LinuxKeyBrightnessUp; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: MsiKeyBrightnessDown; LinuxCode: LinuxKeyBrightnessDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: MsiKeyVolumeUp; LinuxCode: LinuxKeyVolumeUp; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: MsiKeyVolumeDown; LinuxCode: LinuxKeyVolumeDown; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: MsiKeyMute; LinuxCode: LinuxKeyMute; SwitchValue: 0),
    { These work without WMI: ignored, not to come twice. }
    (Kind: SparseKeyIgnore; Code: WindKeyTouchpad; LinuxCode: LinuxKeyTouchpadToggle; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: WindKeyBluetooth; LinuxCode: LinuxKeyBluetooth; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: WindKeyCamera; LinuxCode: LinuxKeyCamera; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: WindKeyWlan; LinuxCode: LinuxKeyWlan; SwitchValue: 0),
    { Unknown events of the MSI Wind. }
    (Kind: SparseKeyIgnore; Code: $00; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $62; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: $63; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: WindKeyTurbo; LinuxCode: LinuxKeyProg1; SwitchValue: 0),
    (Kind: SparseKeyKey; Code: WindKeyEco; LinuxCode: LinuxKeyProg2; SwitchValue: 0),
    { The MSI Claw's M-Center key; its others work without WMI. }
    (Kind: SparseKeyKey; Code: ClawKeyCenter; LinuxCode: LinuxKeyF15; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: ClawKeyQuickShort; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: ClawKeyQuickLong; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: ClawKeyVolumeUp; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyIgnore; Code: ClawKeyVolumeDown; LinuxCode: 0; SwitchValue: 0),
    (Kind: SparseKeyEnd; Code: 0; LinuxCode: 0; SwitchValue: 0));

  MsiWmiPressMicroseconds = 50000;

type
  TMsiWmiEventKind = (MsiWmiEventNone, MsiWmiEventInteger, MsiWmiEventBuffer, MsiWmiEventOther);

{ msi_wmi_notify's event code: an integer's value, a buffer's first
  byte (at least 2 bytes); False for a short buffer, nothing or another
  type ("Unknown event received"). }
function MsiWmiEventCode(Kind: TMsiWmiEventKind; Value: QWord; Length: LongWord; FirstByte: Byte;
  out Code: LongWord): Boolean;
{ quirk_last_pressed: whether an event at Now (microseconds) is taken
  after the last taken at LastPressed (updated when it is). }
function MsiWmiTakePress(var LastPressed: QWord; Now: QWord): Boolean;
{ Whether a known key is reported: the brightness keys only when the
  driver has its own backlight (else ACPI video serves them). }
function MsiWmiReportsKey(Key: PSparseKey; Code: LongWord; HasBacklight: Boolean): Boolean;
{ bl_get: the level index of the BIOS block's value, -1 for another. }
function MsiWmiBacklightLevel(Value: LongInt): LongInt;

implementation

function MsiWmiEventCode(Kind: TMsiWmiEventKind; Value: QWord; Length: LongWord; FirstByte: Byte;
  out Code: LongWord): Boolean;
begin
  Code := 0;
  case Kind of
    MsiWmiEventInteger:
      begin
        { int eventcode = obj->integer.value. }
        Code := LongWord(Value);
        Result := True;
      end;
    MsiWmiEventBuffer:
      begin
        Result := Length >= 2;
        if Result then
          Code := FirstByte;
      end;
  else
    Result := False;
  end;
end;

function MsiWmiTakePress(var LastPressed: QWord; Now: QWord): Boolean;
begin
  if (Now >= LastPressed) and (Now - LastPressed < MsiWmiPressMicroseconds) then
    Exit(False);
  LastPressed := Now;
  Result := True;
end;

function MsiWmiReportsKey(Key: PSparseKey; Code: LongWord; HasBacklight: Boolean): Boolean;
begin
  Result := Key <> nil;
  if Result and (Key^.Kind = SparseKeyKey) and not HasBacklight and
     ((Code = MsiKeyBrightnessUp) or (Code = MsiKeyBrightnessDown)) then
    Result := False;
end;

function MsiWmiBacklightLevel(Value: LongInt): LongInt;
var
  Level: LongInt;
begin
  for Level := 0 to High(MsiWmiBacklightMap) do
    if MsiWmiBacklightMap[Level] = Value then
      Exit(Level);
  Result := -1;
end;

end.
