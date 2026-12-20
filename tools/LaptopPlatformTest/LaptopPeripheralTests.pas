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
  USB-C ports and keyboard lights without hardware:
  - the embedded controller's power delivery commands
    (Drivers.ChromeEcPowerDelivery): the requests as full version 3
    packets (EC_CMD_USB_PD_POWER_INFO for port 1, the question form of
    EC_CMD_USB_PD_CONTROL, GET_CMD_VERSIONS version 1), answers decoded
    (a 100 W PD charger, a sink, version 0, 1 and 2 control answers, a
    DisplayPort mux), short answers refused; the keyboard backlight's
    get and set;
  - QMK's VIA over raw HID (Drivers.QmkVia): the Framework Laptop 16
    keyboard's raw interface descriptor recognized and its keyboard
    and console ones not, the 32-byte requests, answers and the
    unhandled answer, percent to VIA's byte and back.
}
unit LaptopPeripheralTests;

{$mode objfpc}{$H+}

interface

procedure TestPeripherals;

implementation

uses
  SysUtils,
  Drivers.ChromeEcCommands,
  Drivers.ChromeEcPowerDelivery,
  Drivers.QmkVia,
  LaptopTestChecks;

procedure TestPowerDeliveryRequests;
var
  Parameters: array[0..3] of Byte;
  Packet: array[0..EcHostPacketSize - 1] of Byte;
  Length: LongWord;
begin
  EncodePdPort(1, @Parameters[0]);
  Length := BuildHostRequest(EcCommandUsbPdPowerInfo, 0, @Parameters[0], 1, @Packet[0]);
  CheckNumber(Length, 9, 'POWER_INFO request length');
  CheckNumber(Packet[2], $03, 'POWER_INFO command low byte');
  CheckNumber(Packet[3], $01, 'POWER_INFO command high byte');
  CheckNumber(Packet[6], 1, 'one parameter byte');
  CheckNumber(Packet[8], 1, 'port 1');
  CheckNumber(ByteSum(@Packet[0], Length), 0, 'the request sums to zero');
  EncodePdControlQuery(2, @Parameters[0]);
  CheckNumber(Parameters[0], 2, 'control: port');
  CheckNumber(Parameters[1] or Parameters[2] or Parameters[3], 0, 'control: no change to role, mux or swap');
  Length := BuildHostRequest(EcCommandUsbPdControl, 2, @Parameters[0], 4, @Packet[0]);
  CheckNumber(Packet[4], 2, 'control asked in version 2');
  CheckNumber(ByteSum(@Packet[0], Length), 0, 'control request sums to zero');
  EncodeCommandVersionsQuery(EcCommandUsbPdControl, @Parameters[0]);
  CheckNumber(Parameters[0], $01, 'versions query: low byte');
  CheckNumber(Parameters[1], $01, 'versions query: high byte');
  CheckNumber(HighestCommonVersion($7, 2), 2, 'versions 0-2: 2');
  CheckNumber(HighestCommonVersion($3, 2), 1, 'versions 0-1: 1');
  CheckNumber(HighestCommonVersion($8, 2), -1, 'only version 3: none in common');
end;

procedure TestPowerDeliveryAnswers;
const
  { A 100 W charger on a sinking port: 20 V now, 5 A. }
  Charger: array[0..15] of Byte = (2, 1, 1, 0, $20, $4E, $20, $4E, $88, $13, $88, $13, $00, $E1, $F5, $05);
  Short: array[0..9] of Byte = (2, 1, 1, 0, $20, $4E, $20, $4E, $88, $13);
var
  Info: TEcPdPowerInfo;
  Control: TEcPdControl;
  Answer: array[0..40] of Byte;
  Index: Integer;
  Flags: Byte;
  Ports: LongWord;
  Percent: Byte;
  Enabled: Boolean;
  Parameter: Byte;
begin
  Check(DecodePdPowerInfo(@Charger[0], SizeOf(Charger), Info), 'power info decodes');
  CheckNumber(Info.Role, PdPowerSink, 'sink');
  CheckNumber(Info.ChargerType, PdChargerPd, 'a PD charger');
  CheckNumber(Info.DualRole, PdDualRoleCharger, 'a dedicated charger');
  CheckNumber(Info.VoltageNow, 20000, '20 V now');
  CheckNumber(Info.VoltageMaximum, 20000, '20 V at most');
  CheckNumber(Info.CurrentMaximum, 5000, '5 A at most');
  CheckNumber(Info.CurrentLimit, 5000, '5 A taken');
  CheckNumber(Info.MaximumPower, 100000000, '100 W offered (in uW)');
  CheckNumber(PdPortMilliwatts(Info), 100000, '100 W taken');
  Check(not DecodePdPowerInfo(@Short[0], SizeOf(Short), Info), 'a short power info is refused');
  Info.Role := PdPowerDisconnected;
  CheckNumber(PdPortMilliwatts(Info), 0, 'nothing connected: no power');
  Check(DecodePdPorts(@Charger[0], 1, Ports) and (Ports = 2), 'port count');
  for Index := 0 to High(Answer) do
    Answer[Index] := 0;
  Answer[0] := PdControlCommsEnabled or PdControlConnected or PdControlPdCapable;
  Answer[1] := PdControlRoleDataHost or PdControlRoleDualPower;
  Answer[2] := 1;
  Answer[3] := Ord('S');
  Answer[4] := Ord('N');
  Answer[5] := Ord('K');
  Answer[35] := PdCcSourceAttached;
  Answer[36] := $0C;
  Answer[38] := 1;
  Check(DecodePdControl(@Answer[0], 41, 2, Control), 'control version 2 decodes');
  Check((Control.Enabled and PdControlConnected) <> 0, 'connected');
  Check((Control.Role and PdControlRolePowerSource) = 0, 'not sourcing');
  Check(StrPas(PChar(@Control.StateName[0])) = 'SNK', 'state name');
  CheckNumber(Control.CcState, PdCcSourceAttached, 'a source attached');
  CheckNumber(Control.DisplayPortMode, $0C, 'pin assignment');
  CheckNumber(Control.ControlFlags, 1, 'an active cable');
  Check(not DecodePdControl(@Answer[0], 35, 2, Control), 'a short version 2 answer is refused');
  Check(DecodePdControl(@Answer[0], 35, 1, Control) and not Control.HasVersion2, 'version 1 decodes');
  Answer[3] := 9;
  Check(DecodePdControl(@Answer[0], 4, 0, Control), 'version 0 decodes');
  CheckNumber(Control.StateNumber, 9, 'version 0 state number');
  Answer[0] := PdMuxUsbEnabled or PdMuxDisplayPortEnabled or PdMuxHotPlugLevel;
  Check(DecodePdMuxInfo(@Answer[0], 1, Flags), 'mux info decodes');
  Check((Flags and PdMuxDisplayPortEnabled) <> 0, 'DisplayPort on the port');
  Check(not DecodePdMuxInfo(@Answer[0], 0, Flags), 'an empty mux answer is refused');
  Answer[0] := 70;
  Answer[1] := 1;
  Check(DecodeKeyboardBacklight(@Answer[0], 2, Percent, Enabled), 'keyboard backlight decodes');
  CheckNumber(Percent, 70, '70%');
  Check(Enabled, 'enabled');
  Answer[1] := 0;
  DecodeKeyboardBacklight(@Answer[0], 2, Percent, Enabled);
  Check(not Enabled, 'a controller without a keyboard backlight says so');
  EncodeKeyboardBacklight(150, @Parameter);
  CheckNumber(Parameter, 100, 'the setter is capped at 100%');
end;

procedure TestVia;
const
  { The Framework Laptop 16 keyboard's raw HID interface (interface 1). }
  RawInterface: array[0..33] of Byte = ($06, $60, $FF, $09, $61, $A1, $01, $09, $62, $15, $00, $26, $FF, $00,
    $95, $20, $75, $08, $81, $02, $09, $63, $15, $00, $26, $FF, $00, $95, $20, $75, $08, $91, $02, $C0);
  BootKeyboard: array[0..13] of Byte = ($05, $01, $09, $06, $A1, $01, $05, $07, $19, $E0, $29, $E7, $C0, $00);
  { QMK's console: usage page FF31h, usage 74h. }
  Console: array[0..9] of Byte = ($06, $31, $FF, $09, $74, $A1, $01, $09, $75, $C0);
var
  Report: TQmkRawReport;
  Brightness: Byte;
  Version: Word;
begin
  Check(IsQmkRawHidDescriptor(@RawInterface[0], SizeOf(RawInterface)), 'the raw HID interface is recognized');
  Check(not IsQmkRawHidDescriptor(@BootKeyboard[0], SizeOf(BootKeyboard)), 'a keyboard is not raw HID');
  Check(not IsQmkRawHidDescriptor(@Console[0], SizeOf(Console)), 'the console is not raw HID');
  Check(not IsQmkRawHidDescriptor(@RawInterface[0], 5), 'a cut descriptor is not');
  BuildProtocolVersionQuery(Report);
  CheckNumber(Report[0], 1, 'protocol version query');
  Report[1] := 0;
  Report[2] := $0C;
  Check(DecodeProtocolVersion(Report, Version) and (Version = $0C), 'protocol version 12');
  BuildBrightnessQuery(ViaChannelRgbMatrix, Report);
  CheckNumber(Report[0], ViaCustomGetValue, 'get: command');
  CheckNumber(Report[1], 3, 'get: RGB matrix channel');
  CheckNumber(Report[2], 1, 'get: brightness value');
  Report[3] := 128;
  Check(DecodeBrightness(Report, ViaChannelRgbMatrix, Brightness) and (Brightness = 128), 'the answer''s brightness');
  Check(not DecodeBrightness(Report, ViaChannelBacklight, Brightness), 'an answer for another channel is not taken');
  Report[0] := ViaUnhandled;
  Check(IsUnhandledAnswer(Report), 'id_unhandled');
  Check(not DecodeBrightness(Report, ViaChannelRgbMatrix, Brightness), 'an unhandled answer has no brightness');
  BuildBrightnessSetting(ViaChannelBacklight, 200, Report);
  Check((Report[0] = ViaCustomSetValue) and (Report[1] = 1) and (Report[2] = 1) and (Report[3] = 200),
    'set: command, backlight channel, brightness, value');
  CheckNumber(Report[4], 0, 'the rest is zero');
  CheckNumber(PercentToViaBrightness(100), 255, '100% is 255');
  CheckNumber(PercentToViaBrightness(50), 128, '50% is 128');
  CheckNumber(PercentToViaBrightness(0), 0, '0% is 0');
  CheckNumber(ViaBrightnessToPercent(128), 50, '128 is 50%');
  CheckNumber(ViaBrightnessToPercent(255), 100, '255 is 100%');
end;

procedure TestPeripherals;
begin
  TestPowerDeliveryRequests;
  TestPowerDeliveryAnswers;
  TestVia;
end;

end.
