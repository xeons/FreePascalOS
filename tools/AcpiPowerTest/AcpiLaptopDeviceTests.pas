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
  The ACPI power test's laptop devices (Firmware.AcpiLaptopDevices),
  over the same table: the lid (LID0, open, then closed through its
  LIDS), the AC adapter (online, then offline), the LCD output's levels
  (_BCL without its defaults), _BQC, _BCM changing what _BQC answers,
  the CRT output left out (no levels), and the Framework controller's
  id noted.
}
unit AcpiLaptopDeviceTests;

{$mode objfpc}

interface

var
  LaptopFailures: Integer = 0;

procedure RunLaptopDeviceTests;

implementation

uses
  SysUtils,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiLaptopDevices,
  BacklightLevels;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(LaptopFailures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Check(Actual = Expected, Format('%s: %d, expected %d', [What, Actual, Expected]));
end;

function PathOf(Node: PAmlNode): string;
var
  Text: array[0..79] of Char;
begin
  NodePathText(Node, @Text[0], SizeOf(Text));
  Result := StrPas(@Text[0]);
end;

procedure SetName(Path: PChar; Value: QWord);
var
  Node: PAmlNode;
begin
  Node := LookupText(NamespaceRoot, Path);
  Check(Node <> nil, Format('%s found', [Path]));
  if Node <> nil then
  begin
    ReleaseValue(Node^.Value);
    Node^.Value := MakeInteger(Value);
  end;
end;

procedure RunLaptopDeviceTests;
var
  Devices: TAcpiLaptopDevices;
  Open: Boolean;
  Online: Boolean;
  Levels: TFirmwareLevels;
  Level: LongWord;
begin
  FindAcpiLaptopDevices(Devices);
  Check(Devices.Lid <> nil, 'the lid found');
  if Devices.Lid <> nil then
    Check(PathOf(Devices.Lid) = '\_SB_.LID0', 'the lid is LID0: ' + PathOf(Devices.Lid));
  CheckNumber(Devices.AdapterCount, 1, 'one AC adapter');
  CheckNumber(Devices.BacklightCount, 1, 'one backlight output (the CRT has no levels)');
  Check(Devices.HasChromeEc, 'the Framework controller''s id noted');
  Check(ReadLidOpen(Devices.Lid, Open) and Open, 'the lid reads open');
  SetName('\_SB_.LID0.LIDS', 0);
  Check(ReadLidOpen(Devices.Lid, Open) and not Open, 'the lid reads closed');
  Check(ReadAdapterOnline(Devices.Adapters[0], Online) and Online, 'the adapter reads online');
  SetName('\_SB_.ADP1.ADPS', 0);
  Check(ReadAdapterOnline(Devices.Adapters[0], Online) and not Online, 'the adapter reads offline');
  if Devices.BacklightCount < 1 then
    Exit;
  Check(PathOf(Devices.Backlights[0]) = '\_SB_.GFX0.LCD0', 'the output is LCD0: ' + PathOf(Devices.Backlights[0]));
  Check(ReadBacklightLevels(Devices.Backlights[0], Levels), '_BCL read');
  CheckNumber(Levels.Count, 11, '_BCL levels (0-100 by tens)');
  Check(ReadBacklightLevel(Devices.Backlights[0], Level) and (Level = 60), '_BQC 60 at first');
  CheckNumber(ScaleLevelOf(Levels, Level), 600, 'which is 60% of the scale');
  Check(WriteBacklightLevel(Devices.Backlights[0], FirmwareLevelOf(Levels, 300)), '_BCM(30)');
  Check(ReadBacklightLevel(Devices.Backlights[0], Level) and (Level = 30), '_BQC answers 30 after _BCM');
  Check(not IsBacklightOutput(Devices.Lid), 'the lid is no backlight');
end;

end.
