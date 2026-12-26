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
  The laptop platform drivers' pure parts on the host: LPAT conversion
  (acpi_lpat.c's interpolation over pairs in either order, a reading
  outside the table refused, a malformed LPAT rejected), asus-nb-wmi's
  key filter (the brightness keys left to ACPI video, the volume keys
  to the PS/2 keyboard once it sent them), the acer_wmi_keymap entries
  the event handler depends on, the dock switch mapping, and msi-wmi's
  keymap, event codes, 50 ms press filter and backlight levels.
}
unit AcpiPlatformDriverTests;

{$mode objfpc}

interface

var
  PlatformDriverFailures: Integer = 0;

procedure RunPlatformDriverTests;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Firmware.AmlValues,
  Firmware.AcpiLpat,
  Io.SparseKeymaps,
  Drivers.AsusWmiKeys,
  Drivers.AcerWmiKeys,
  Drivers.MsiWmiKeys;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(PlatformDriverFailures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Check(Actual = Expected, Format('%s: %d, expected %d', [What, Actual, Expected]));
end;

function MakeLpat(const Numbers: array of Int64): TAmlValue;
var
  Index: Integer;
begin
  Result := MakePackage(Length(Numbers));
  for Index := 0 to High(Numbers) do
    Result.Package^.Elements[Index] := MakeInteger(QWord(Numbers[Index]));
end;

procedure CheckLpat;
var
  Value: TAmlValue;
  Table: TAcpiLpatTable;
  Temperature, Raw: LongInt;
begin
  { A thermistor table: the raw value falls as the temperature rises. }
  Value := MakeLpat([-400, 4000, 0, 3000, 250, 2000, 1000, 500]);
  Check(ParseAcpiLpat(Value, Table), 'LPAT of four pairs parses');
  ReleaseValue(Value);
  CheckNumber(Table.Count, 4, 'LPAT pairs');
  CheckNumber(Table.Pairs[0].Temperature, -400, 'LPAT first temperature (signed)');
  Check(AcpiLpatRawToTemperature(Table, 3000, Temperature), 'raw 3000 converts');
  CheckNumber(Temperature, 0, 'raw 3000 is 0');
  Check(AcpiLpatRawToTemperature(Table, 2500, Temperature), 'raw 2500 converts');
  CheckNumber(Temperature, 125, 'raw 2500 halfway between 0 and 250');
  Check(AcpiLpatRawToTemperature(Table, 1250, Temperature), 'raw 1250 converts');
  { 250 + (1250 - 2000) * 750 / -1500 = 250 + 375. }
  CheckNumber(Temperature, 625, 'raw 1250 between 250 and 1000');
  Check(AcpiLpatRawToTemperature(Table, 3999, Temperature), 'raw 3999 converts');
  { -400 + (3999 - 4000) * 400 / -1000: C truncates 0.4 to 0. }
  CheckNumber(Temperature, -400, 'integer division truncates toward zero');
  Check(not AcpiLpatRawToTemperature(Table, 4001, Temperature), 'raw past the table is refused');
  Check(not AcpiLpatRawToTemperature(Table, 499, Temperature), 'raw below the table is refused');
  Check(AcpiLpatTemperatureToRaw(Table, 125, Raw), 'temperature 125 converts back');
  CheckNumber(Raw, 2500, 'temperature 125 is raw 2500');
  Value := MakeLpat([0, 1, 2]);
  Check(not ParseAcpiLpat(Value, Table), 'an odd LPAT is rejected');
  ReleaseValue(Value);
  Value := MakeLpat([0, 1]);
  Check(not ParseAcpiLpat(Value, Table), 'an LPAT of one pair is rejected');
  ReleaseValue(Value);
  Value := MakeLpat([0, 1, 2, 3]);
  ReleaseValue(Value.Package^.Elements[1]);
  Value.Package^.Elements[1] := MakeStringFromText('x');
  Check(not ParseAcpiLpat(Value, Table), 'an LPAT with a string is rejected');
  ReleaseValue(Value);
end;

procedure CheckAsusFilter;
begin
  CheckNumber(FilterAsusEventCode(AsusWmiBrightnessUp, True, False), -1,
    'brightness up left to ACPI video when it reports the keys');
  CheckNumber(FilterAsusEventCode(AsusWmiBrightnessDown, False, False), AsusWmiBrightnessDown,
    'brightness down kept without ACPI video keys');
  CheckNumber(FilterAsusEventCode($30, False, True), -1, 'volume up left to the keyboard');
  CheckNumber(FilterAsusEventCode($32, False, True), -1, 'mute left to the keyboard');
  CheckNumber(FilterAsusEventCode($31, False, False), $31, 'volume down kept before the keyboard sent one');
  CheckNumber(FilterAsusEventCode($6B, True, True), $6B, 'the touchpad key untouched');
end;

procedure CheckAcerKeys;
var
  Key: PSparseKey;
  Switch: LongWord;
begin
  Key := FindSparseKey(@AcerWmiKeymap[0], $86);
  Check((Key <> nil) and (Key^.LinuxCode = LinuxKeyWlan), 'acer 86h is KEY_WLAN');
  Key := FindSparseKey(@AcerWmiKeymap[0], $82);
  Check((Key <> nil) and (Key^.LinuxCode = LinuxKeyTouchpadToggle), 'acer 82h is KEY_TOUCHPAD_TOGGLE');
  Key := FindSparseKey(@AcerWmiKeymap[0], LinuxKeyTouchpadOn);
  Check((Key <> nil) and (Key^.Kind = SparseKeyKey), 'acer keymap has KEY_TOUCHPAD_ON as its own code');
  Key := FindSparseKey(@AcerWmiKeymap[0], $62);
  Check((Key <> nil) and (Key^.Kind = SparseKeyIgnore), 'acer brightness up is ignored (acpi-video)');
  Check(FindSparseKey(@AcerWmiKeymap[0], $FE) = nil, 'acer FEh is unknown');
  Check(LinuxSwitchToSwitch(LinuxSwitchDock, Switch) and (Switch = InputSwitchDock), 'SW_DOCK maps');
  Check(LinuxSwitchToSwitch(LinuxSwitchTabletMode, Switch) and (Switch = InputSwitchTabletMode),
    'SW_TABLET_MODE maps');
  Check(not LinuxSwitchToSwitch(3, Switch), 'SW_RFKILL_ALL has no switch here');
end;

{ msi-wmi.c's msi_wmi_keymap and msi_wmi_notify. }
procedure CheckMsiWmiKeys;
var
  Key: PSparseKey;
  Code: LongWord;
  Last: QWord;
  Count: Integer;
begin
  Count := 0;
  while MsiWmiKeymap[Count].Kind <> SparseKeyEnd do
    Inc(Count);
  CheckNumber(Count, 19, 'msi-wmi: 19 keymap entries');
  Key := FindSparseKey(@MsiWmiKeymap[0], $D0);
  Check((Key <> nil) and (Key^.Kind = SparseKeyKey) and (Key^.LinuxCode = LinuxKeyBrightnessUp), 'msi-wmi: D0h brightness up');
  Key := FindSparseKey(@MsiWmiKeymap[0], $D4);
  Check((Key <> nil) and (Key^.Kind = SparseKeyKey) and (Key^.LinuxCode = LinuxKeyMute), 'msi-wmi: D4h mute');
  Key := FindSparseKey(@MsiWmiKeymap[0], $D3);
  Check((Key <> nil) and (Key^.LinuxCode = LinuxKeyVolumeDown), 'msi-wmi: D3h volume down');
  Key := FindSparseKey(@MsiWmiKeymap[0], $57);
  Check((Key <> nil) and (Key^.Kind = SparseKeyIgnore) and (Key^.LinuxCode = LinuxKeyCamera), 'msi-wmi: 57h camera ignored');
  Key := FindSparseKey(@MsiWmiKeymap[0], $60);
  Check((Key <> nil) and (Key^.Kind = SparseKeyKey) and (Key^.LinuxCode = LinuxKeyProg1), 'msi-wmi: 60h turbo PROG1');
  Key := FindSparseKey(@MsiWmiKeymap[0], $69);
  Check((Key <> nil) and (Key^.LinuxCode = LinuxKeyProg2), 'msi-wmi: 69h eco PROG2');
  Key := FindSparseKey(@MsiWmiKeymap[0], $29);
  Check((Key <> nil) and (Key^.Kind = SparseKeyKey) and (Key^.LinuxCode = LinuxKeyF15), 'msi-wmi: 29h M-Center F15');
  Key := FindSparseKey(@MsiWmiKeymap[0], $00);
  Check((Key <> nil) and (Key^.Kind = SparseKeyIgnore), 'msi-wmi: 00h ignored');
  Check(FindSparseKey(@MsiWmiKeymap[0], $D5) = nil, 'msi-wmi: D5h unknown');
  Check(MsiWmiEventCode(MsiWmiEventInteger, $D2, 0, 0, Code) and (Code = $D2), 'msi-wmi: an integer event');
  Check(MsiWmiEventCode(MsiWmiEventBuffer, 0, 2, $29, Code) and (Code = $29), 'msi-wmi: a buffer''s first byte');
  Check(MsiWmiEventCode(MsiWmiEventBuffer, 0, 4, $60, Code) and (Code = $60), 'msi-wmi: an oversized buffer');
  Check(not MsiWmiEventCode(MsiWmiEventBuffer, 0, 1, $60, Code), 'msi-wmi: a 1-byte buffer dropped');
  Check(not MsiWmiEventCode(MsiWmiEventOther, 0, 0, 0, Code), 'msi-wmi: a string dropped');
  Last := 0;
  Check(MsiWmiTakePress(Last, 1000000), 'msi-wmi: the first press taken');
  Check(not MsiWmiTakePress(Last, 1049999), 'msi-wmi: within 50 ms dropped');
  Check(MsiWmiTakePress(Last, 1050000), 'msi-wmi: at 50 ms taken');
  CheckNumber(Last, 1050000, 'msi-wmi: last_pressed moved');
  Key := FindSparseKey(@MsiWmiKeymap[0], $D1);
  Check(not MsiWmiReportsKey(Key, $D1, False), 'msi-wmi: brightness left to ACPI video');
  Check(MsiWmiReportsKey(Key, $D1, True), 'msi-wmi: brightness reported with its backlight');
  Key := FindSparseKey(@MsiWmiKeymap[0], $D2);
  Check(MsiWmiReportsKey(Key, $D2, False), 'msi-wmi: volume reported');
  CheckNumber(MsiWmiBacklightLevel($99), 3, 'msi-wmi: 99h level 3');
  CheckNumber(MsiWmiBacklightLevel($FF), 5, 'msi-wmi: FFh level 5');
  CheckNumber(MsiWmiBacklightLevel($98), -1, 'msi-wmi: 98h no level');
end;

procedure RunPlatformDriverTests;
begin
  CheckMsiWmiKeys;
  CheckLpat;
  CheckAsusFilter;
  CheckAcerKeys;
end;

end.
