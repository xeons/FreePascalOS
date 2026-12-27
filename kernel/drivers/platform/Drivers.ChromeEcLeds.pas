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
  cros-ec-led (Linux's drivers/leds/leds-cros_ec.c): the embedded
  controller's lights through EC_CMD_LED_CONTROL (0x29, version 1:
  (led_id, flags, brightness[6]) answered by (brightness_range[6])).
  Each of the seven LED ids (battery, power, adapter, left, right,
  recovery-hw-reinit, sysrq-debug) is asked for its ranges (flags
  QUERY): an invalid parameter is no such light, an invalid command
  ends the list. The colours with a range are the light's parts (red,
  green, blue, yellow, white, amber), all with the same range, its
  max_brightness; the first part's intensity is 100. The light is a
  multicolor light of the lights class "chromeos:<colour or
  multicolor>:<function>" whose default trigger is its hardware trigger
  "chromeos-auto" (flags AUTO: the controller drives it again).
}
unit Drivers.ChromeEcLeds;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

procedure AttachChromeEcLeds(Node: PDeviceNode);
procedure DetachChromeEcLeds;

implementation

uses
  Runtime.Memory,
  Io.TextBuffers,
  Io.LightColors,
  Io.Lights,
  Drivers.ChromeEcCommands,
  Drivers.FrameworkEc,
  Debug.Output;

const
  EcCommandLedControl = $0029;
  EcLedFlagQuery = 1;
  EcLedFlagAuto = 2;
  EcLedIdCount = 7;
  EcLedColorCount = 6;
  AutoTrigger = 'chromeos-auto';
  LedFunctions: array[0..EcLedIdCount - 1] of PChar = ('charging', 'power', 'adapter', 'left', 'right',
    'recovery-hw-reinit', 'sysrq-debug');
  { cros_ec_led_to_linux_id. }
  EcColorToLight: array[0..EcLedColorCount - 1] of Byte = (LightColorRed, LightColorGreen, LightColorBlue,
    LightColorYellow, LightColorWhite, LightColorAmber);

type
  TLedControl = packed record
    LedId: Byte;
    Flags: Byte;
    Brightness: array[0..EcLedColorCount - 1] of Byte;
  end;

  PEcLed = ^TEcLed;
  TEcLed = record
    Id: Byte;
    Light: PLight;
    PartCount: LongInt;
    { Each part's colour as the controller numbers them. }
    EcColors: array[0..MaximumLightColors - 1] of Byte;
  end;

var
  Leds: array[0..EcLedIdCount - 1] of TEcLed;
  LedCount: LongInt;

function SendLedControl(constref Control: TLedControl; out Ranges: array of Byte): LongInt;
var
  Answer: array[0..EcLedColorCount - 1] of Byte;
  Length: LongWord;
  Index: LongInt;
begin
  ZeroMemory(@Answer[0], SizeOf(Answer));
  Result := SendFrameworkEcCommand(EcCommandLedControl, 1, @Control, SizeOf(Control), @Answer[0], SizeOf(Answer),
    Length);
  for Index := 0 to EcLedColorCount - 1 do
    Ranges[Index] := Answer[Index];
end;

function SetLedColors(Context: Pointer; constref Components: TLightComponents): Boolean;
var
  Led: PEcLed;
  Control: TLedControl;
  Ranges: array[0..EcLedColorCount - 1] of Byte;
  Index: LongInt;
begin
  Led := PEcLed(Context);
  ZeroMemory(@Control, SizeOf(Control));
  Control.LedId := Led^.Id;
  for Index := 0 to Led^.PartCount - 1 do
    if Components[Index] > 255 then
      Control.Brightness[Led^.EcColors[Index]] := 255
    else
      Control.Brightness[Led^.EcColors[Index]] := Byte(Components[Index]);
  Result := SendLedControl(Control, Ranges) = EcResultSuccess;
end;

function ActivateAuto(Context: Pointer): Boolean;
var
  Control: TLedControl;
  Ranges: array[0..EcLedColorCount - 1] of Byte;
begin
  ZeroMemory(@Control, SizeOf(Control));
  Control.LedId := PEcLed(Context)^.Id;
  Control.Flags := EcLedFlagAuto;
  Result := SendLedControl(Control, Ranges) = EcResultSuccess;
end;

{ cros_ec_led_probe_one: False ends the list. }
function ProbeLed(Node: PDeviceNode; Id: Byte): Boolean;
var
  Control: TLedControl;
  Ranges: array[0..EcLedColorCount - 1] of Byte;
  Status: LongInt;
  Index: LongInt;
  Range: LongWord;
  Led: PEcLed;
  Description: TLightDescription;
  Name: array[0..63] of Char;
begin
  ZeroMemory(@Control, SizeOf(Control));
  Control.LedId := Id;
  Control.Flags := EcLedFlagQuery;
  Status := SendLedControl(Control, Ranges);
  if Status = EcResultInvalidParameter then
    Exit(True);
  if Status <> EcResultSuccess then
    Exit(False);
  Led := @Leds[LedCount];
  ZeroMemory(Led, SizeOf(TEcLed));
  Led^.Id := Id;
  ZeroMemory(@Description, SizeOf(Description));
  Range := 0;
  for Index := 0 to EcLedColorCount - 1 do
  begin
    if Ranges[Index] = 0 then
      Continue;
    if Range = 0 then
      Range := Ranges[Index];
    if Range <> Ranges[Index] then
    begin
      DebugWriteLine('[cros-ec-led] Inconsistent LED brightness values');
      Exit(False);
    end;
    Led^.EcColors[Led^.PartCount] := Index;
    Description.Colors[Led^.PartCount] := EcColorToLight[Index];
    Inc(Led^.PartCount);
  end;
  { A light without colours: skipped. }
  if Led^.PartCount = 0 then
    Exit(True);
  Description.Intensities[0] := 100;
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'chromeos:');
  if Led^.PartCount = 1 then
    AppendText(@Name[0], SizeOf(Name), LightColorName(Description.Colors[0]))
  else
    AppendText(@Name[0], SizeOf(Name), LightColorName(LightColorMulti));
  AppendText(@Name[0], SizeOf(Name), ':');
  AppendText(@Name[0], SizeOf(Name), LedFunctions[Id]);
  Description.Name := @Name[0];
  Description.MaxBrightness := Range;
  Description.DefaultTrigger := AutoTrigger;
  Description.HardwareTrigger := AutoTrigger;
  Description.Activate := @ActivateAuto;
  Description.ColorCount := Led^.PartCount;
  Description.ColorSetter := @SetLedColors;
  Description.Context := Led;
  Led^.Light := RegisterLightWith(Node, Description);
  if Led^.Light <> nil then
    Inc(LedCount);
  Result := True;
end;

procedure AttachChromeEcLeds(Node: PDeviceNode);
var
  Id: LongInt;
begin
  if LedCount > 0 then
    Exit;
  for Id := 0 to EcLedIdCount - 1 do
    if not ProbeLed(Node, Id) then
      Break;
end;

procedure DetachChromeEcLeds;
var
  Index: LongInt;
begin
  for Index := 0 to LedCount - 1 do
  begin
    UnregisterLight(Leds[Index].Light);
    Leds[Index].Light := nil;
  end;
  LedCount := 0;
end;

end.
