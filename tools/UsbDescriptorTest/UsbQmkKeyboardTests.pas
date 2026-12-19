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
  A QMK keyboard as the USB core sees it: the Framework Laptop 16's
  keyboard and numpad modules (RP2040, QMK with VIA, extra keys, the
  console and NKRO, the keyboard on its own endpoint). Their
  configuration has four HID interfaces: 0 the boot keyboard, 1 raw HID
  (vendor page FF60h), 2 the shared endpoint with report ids (system
  control, consumer control, the airplane mode key, the NKRO keyboard),
  3 the console (vendor page FF31h). The descriptors are written here
  from that layout (HID usage tables), byte by byte.

  Checked: every interface is found with its endpoint; the boot
  keyboard is driven in the boot protocol; the shared interface is a
  keyboard (its NKRO report) whose modifiers are the modifier byte's,
  not the bitmap's bits for E0h-E7h; the raw HID and console interfaces
  are neither keyboard nor pointer. Its control keys
  (Drivers.HidControlReports): system control, consumer control and the
  radio button are found by report id; volume, brightness, sleep and
  airplane mode keys read as held and let go; values outside the
  logical range and usages without a key hold nothing; the boot
  keyboard and the vendor interfaces have no control keys; a consumer
  bitmap (variables) and a listed array are read too.
}
unit UsbQmkKeyboardTests;

{$mode objfpc}

interface

procedure TestQmkKeyboard;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drivers.UsbDescriptors,
  Drivers.HidReports,
  Drivers.HidControlReports,
  UsbTestChecks,
  UsbDescriptorFuzzTests;

const
  { Interface 0: the boot keyboard (QMK's key array takes usages 00h-FFh). }
  QmkKeyboardReportDescriptor: array[0..63] of Byte = (
    $05, $01, $09, $06, $A1, $01, $05, $07, $19, $E0, $29, $E7, $15, $00, $25, $01,
    $95, $08, $75, $01, $81, $02, $95, $01, $75, $08, $81, $01, $05, $07, $19, $00,
    $29, $FF, $15, $00, $26, $FF, $00, $95, $06, $75, $08, $81, $00, $05, $08, $19,
    $01, $29, $05, $95, $05, $75, $01, $91, $02, $95, $01, $75, $03, $91, $01, $C0);

  { Interface 1: raw HID (VIA), vendor page FF60h, 32 bytes each way. }
  QmkRawReportDescriptor: array[0..33] of Byte = (
    $06, $60, $FF, $09, $61, $A1, $01, $09, $62, $15, $00, $26, $FF, $00, $95, $20,
    $75, $08, $81, $02, $09, $63, $15, $00, $26, $FF, $00, $95, $20, $75, $08, $91,
    $02, $C0);

  { Interface 2, the shared endpoint: system control (id 3), consumer control
    (4), the airplane mode key (5: Wireless Radio Button) and the NKRO keyboard
    (6: modifier bits, then a bitmap of usages 00h-EFh, and the lights). }
  QmkSharedReportDescriptor: array[0..133] of Byte = (
    $05, $01, $09, $80, $A1, $01, $85, $03, $19, $01, $2A, $B7, $00, $15, $01, $26,
    $B7, $00, $95, $01, $75, $10, $81, $00, $C0, $05, $0C, $09, $01, $A1, $01, $85,
    $04, $19, $01, $2A, $A0, $02, $15, $01, $26, $A0, $02, $95, $01, $75, $10, $81,
    $00, $C0, $05, $01, $09, $0C, $A1, $01, $85, $05, $15, $00, $25, $01, $09, $C6,
    $95, $01, $75, $01, $81, $06, $75, $07, $81, $03, $C0, $05, $01, $09, $06, $A1,
    $01, $85, $06, $05, $07, $19, $E0, $29, $E7, $15, $00, $25, $01, $95, $08, $75,
    $01, $81, $02, $05, $07, $19, $00, $29, $EF, $15, $00, $25, $01, $95, $F0, $75,
    $01, $81, $02, $05, $08, $19, $01, $29, $05, $95, $05, $75, $01, $91, $02, $95,
    $01, $75, $03, $91, $01, $C0);

  { Interface 3: the console, vendor page FF31h. }
  QmkConsoleReportDescriptor: array[0..33] of Byte = (
    $06, $31, $FF, $09, $74, $A1, $01, $09, $75, $15, $00, $26, $FF, $00, $95, $20,
    $75, $08, $81, $02, $09, $76, $15, $00, $26, $FF, $00, $95, $20, $75, $08, $91,
    $02, $C0);

  { The configuration: four HID interfaces, 1-ms interrupt endpoints. }
  QmkConfiguration: array[0..122] of Byte = (
    $09, $02, $7B, $00, $04, $01, $00, $A0, $FA, $09, $04, $00, $00, $01, $03, $01,
    $01, $00, $09, $21, $11, $01, $00, $01, $22, $40, $00, $07, $05, $81, $03, $08,
    $00, $01, $09, $04, $01, $00, $02, $03, $00, $00, $00, $09, $21, $11, $01, $00,
    $01, $22, $22, $00, $07, $05, $82, $03, $20, $00, $01, $07, $05, $03, $03, $20,
    $00, $01, $09, $04, $02, $00, $01, $03, $00, $00, $00, $09, $21, $11, $01, $00,
    $01, $22, $86, $00, $07, $05, $84, $03, $20, $00, $01, $09, $04, $03, $00, $02,
    $03, $00, $00, $00, $09, $21, $11, $01, $00, $01, $22, $22, $00, $07, $05, $85,
    $03, $20, $00, $01, $07, $05, $06, $03, $20, $00, $01);

procedure TestQmkConfiguration;
var
  Configuration: TUsbConfigurationInfo;
  UsbInterface: PUsbInterfaceInfo;
  Endpoint: TUsbEndpointInfo;
begin
  Check(ParseUsbConfiguration(@QmkConfiguration[0], Length(QmkConfiguration), Configuration),
    'the QMK keyboard''s configuration parses');
  CheckNumber(Configuration.InterfaceCount, 4, 'the QMK keyboard''s interfaces');
  UsbInterface := FindUsbInterface(Configuration, 0);
  Check((UsbInterface <> nil) and (UsbInterface^.InterfaceClass = UsbClassHid) and
    (UsbInterface^.Subclass = UsbSubclassHidBoot) and (UsbInterface^.Protocol = UsbProtocolHidKeyboard),
    'QMK interface 0 is a boot keyboard');
  if UsbInterface <> nil then
  begin
    CheckNumber(UsbInterface^.HidReportLength, Length(QmkKeyboardReportDescriptor), 'QMK interface 0''s report length');
    Check(FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, Endpoint) and (Endpoint.Address = $81) and
      (Endpoint.MaximumPacket = 8), 'QMK interface 0''s endpoint 81h');
  end;
  UsbInterface := FindUsbInterface(Configuration, 1);
  Check((UsbInterface <> nil) and (UsbInterface^.EndpointCount = 2) and
    (UsbInterface^.HidReportLength = Length(QmkRawReportDescriptor)), 'QMK interface 1 (raw HID)');
  UsbInterface := FindUsbInterface(Configuration, 2);
  Check((UsbInterface <> nil) and (UsbInterface^.Subclass = 0) and
    (UsbInterface^.HidReportLength = Length(QmkSharedReportDescriptor)) and
    FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, Endpoint) and (Endpoint.Address = $84),
    'QMK interface 2 (the shared endpoint 84h)');
  UsbInterface := FindUsbInterface(Configuration, 3);
  Check((UsbInterface <> nil) and (UsbInterface^.EndpointCount = 2), 'QMK interface 3 (the console)');
end;

procedure TestQmkBootKeyboard;
const
  { Left Shift, A. }
  Report: array[0..7] of Byte = ($02, $00, $04, $00, $00, $00, $00, $00);
var
  Description: THidDescription;
  Boot: TBootKeyboardReport;
  Index: Integer;
begin
  Check(ParseHidDescription(@QmkKeyboardReportDescriptor[0], Length(QmkKeyboardReportDescriptor), Description),
    'the QMK boot keyboard descriptor parses');
  Check(Description.HasKeyboard and not Description.HasPointer and not Description.UsesReportIds,
    'the QMK boot keyboard: a keyboard, no ids');
  Check(Description.HasLights, 'the QMK boot keyboard has lights');
  Check(ChooseHidMode(UsbSubclassHidBoot, UsbProtocolHidKeyboard, True, Description) = HidModeBootKeyboard,
    'the QMK boot keyboard is driven in the boot protocol');
  Check(ReadKeyboardAsBoot(Description.KeyboardLayout, @Report[0], Length(Report), Boot), 'its report reads');
  for Index := 0 to BootKeyboardReportSize - 1 do
    CheckNumber(Boot[Index], Report[Index], 'the QMK report as a boot report, byte ' + IntToStr(Index));
end;

procedure TestQmkSharedInterface;
var
  Description: THidDescription;
  Report: array[0..31] of Byte;
  Boot: TBootKeyboardReport;
begin
  Check(ParseHidDescription(@QmkSharedReportDescriptor[0], Length(QmkSharedReportDescriptor), Description),
    'the QMK shared descriptor parses');
  Check(Description.UsesReportIds and Description.HasKeyboard and not Description.HasPointer,
    'the QMK shared interface: a keyboard by id, no pointer');
  CheckNumber(Description.ReportCount, 4, 'the shared interface''s input reports');
  CheckNumber(Description.KeyboardLayout.ReportId, 6, 'the NKRO report''s id');
  CheckNumber(Description.KeyboardLayout.ReportBytes, 31, 'the NKRO report''s length without its id');
  CheckNumber(Description.KeyboardLayout.KeyBitmapOffset, 8, 'the NKRO bitmap starts after the modifiers');
  CheckNumber(Description.KeyboardLayout.KeyBitmapUsageMinimum, 0, 'the NKRO bitmap''s first usage');
  CheckNumber(Description.KeyboardLayout.KeyBitmapCount, $E0, 'the NKRO bitmap''s keys before the modifiers');
  CheckNumber(Description.KeyboardLayout.Modifiers[1].BitOffset, 1, 'Left Shift is the modifier byte''s');
  CheckNumber(Description.KeyboardLayout.Modifiers[7].BitOffset, 7, 'Right GUI is the modifier byte''s');
  Check(Description.HasLights and (Description.LightsLayout.ReportId = 6), 'the NKRO report''s lights');
  Check(ChooseHidMode(0, 0, True, Description) = HidModeReports, 'the shared interface is driven by its reports');

  { Left Control and B, C, Enter as bits. }
  FillChar(Report, SizeOf(Report), 0);
  Report[0] := 6;
  Report[1] := $01;
  Report[2 + $05 div 8] := Report[2 + $05 div 8] or (1 shl ($05 mod 8));
  Report[2 + $06 div 8] := Report[2 + $06 div 8] or (1 shl ($06 mod 8));
  Report[2 + $28 div 8] := Report[2 + $28 div 8] or (1 shl ($28 mod 8));
  Check(HidReportTargets(Description, @Report[0], SizeOf(Report)) = [HidTargetKeyboard],
    'report 6 goes to the keyboard');
  Check(ReadKeyboardAsBoot(Description.KeyboardLayout, @Report[0], SizeOf(Report), Boot), 'the NKRO report reads');
  Check((Boot[0] = $01) and (Boot[2] = $05) and (Boot[3] = $06) and (Boot[4] = $28) and (Boot[5] = 0),
    'the NKRO report as a boot report');
  { A bit of the bitmap at E1h (Left Shift) is no Shift: the modifier
    byte says which are held. }
  FillChar(Report, SizeOf(Report), 0);
  Report[0] := 6;
  Report[2 + $E1 div 8] := 1 shl ($E1 mod 8);
  Check(ReadKeyboardAsBoot(Description.KeyboardLayout, @Report[0], SizeOf(Report), Boot) and (Boot[0] = 0),
    'the bitmap''s bit for E1h is not taken for Left Shift');
  { Consumer control (Volume Up, E9h) and system control: no target. }
  FillChar(Report, SizeOf(Report), 0);
  Report[0] := 4;
  Report[1] := $E9;
  Check(HidReportTargets(Description, @Report[0], 3) = [], 'consumer control reports go nowhere');
  Report[0] := 3;
  Report[1] := $82;
  Check(HidReportTargets(Description, @Report[0], 3) = [], 'system control reports go nowhere');
end;

procedure TestQmkVendorInterfaces;
var
  Description: THidDescription;
begin
  Check(not ParseHidDescription(@QmkRawReportDescriptor[0], Length(QmkRawReportDescriptor), Description),
    'raw HID is neither keyboard nor pointer');
  Check(ChooseHidMode(0, 0, True, Description) = HidModeNone, 'raw HID is not driven');
  Check(not ParseHidDescription(@QmkConsoleReportDescriptor[0], Length(QmkConsoleReportDescriptor), Description),
    'the console is neither keyboard nor pointer');
end;

function HeldOf(const Layout: THidControlLayout; Id: Byte; Low, High: Byte; Length: LongWord;
  out Held: THidHeldControls): Boolean;
var
  Report: array[0..3] of Byte;
begin
  Report[0] := Id;
  Report[1] := Low;
  Report[2] := High;
  Report[3] := 0;
  Result := ReadHeldControls(Layout, @Report[0], Length, Held);
end;

procedure TestQmkControls;
var
  Layout: THidControlLayout;
  Held: THidHeldControls;
begin
  Check(ParseHidControls(@QmkSharedReportDescriptor[0], Length(QmkSharedReportDescriptor), Layout),
    'the QMK shared interface has control keys');
  Check(Layout.UsesReportIds, 'its control reports have ids');
  CheckNumber(Layout.FieldCount, 3, 'control fields: system, consumer, radio');
  CheckNumber(Layout.Fields[0].ReportId, 3, 'system control is report 3');
  CheckNumber(Layout.Fields[1].ReportId, 4, 'consumer control is report 4');
  CheckNumber(Layout.Fields[2].ReportId, 5, 'the radio button is report 5');
  Check(Layout.Fields[1].IsArray and (Layout.Fields[1].BitSize = 16), 'consumer control: a 16-bit array');
  { Volume Up (E9h), then let go. }
  Check(HeldOf(Layout, 4, $E9, $00, 3, Held) and (Held.Count = 1) and (Held.Usages[0] = $0C00E9),
    'report 4 holds Volume Up');
  CheckNumber(ControlKeyCode(Held.Usages[0]), KeyCodeVolumeUp, 'Volume Up''s key code');
  Check(HeldOf(Layout, 4, $00, $00, 3, Held) and (Held.Count = 0), 'report 4 with 0: let go');
  { Brightness Up (6Fh) and Down (70h). }
  Check(HeldOf(Layout, 4, $6F, $00, 3, Held) and (Held.Count = 1) and
    (ControlKeyCode(Held.Usages[0]) = KeyCodeBrightnessUp), 'Brightness Up');
  Check(HeldOf(Layout, 4, $70, $00, 3, Held) and (Held.Count = 1) and
    (ControlKeyCode(Held.Usages[0]) = KeyCodeBrightnessDown), 'Brightness Down');
  { Play/Pause, Mute, Calculator (192h: two bytes). }
  Check(HeldOf(Layout, 4, $CD, $00, 3, Held) and (ControlKeyCode(Held.Usages[0]) = KeyCodePlayPause), 'Play/Pause');
  Check(HeldOf(Layout, 4, $E2, $00, 3, Held) and (ControlKeyCode(Held.Usages[0]) = KeyCodeMute), 'Mute');
  Check(HeldOf(Layout, 4, $92, $01, 3, Held) and (ControlKeyCode(Held.Usages[0]) = KeyCodeCalculator), 'Calculator');
  { Past the logical maximum (2A0h): nothing. A usage with no key: nothing. }
  Check(HeldOf(Layout, 4, $A1, $02, 3, Held) and (Held.Count = 0), 'a value past the logical maximum holds nothing');
  Check(HeldOf(Layout, 4, $01, $00, 3, Held) and (Held.Count = 0), 'a usage without a key holds nothing');
  { A short report: nothing read. }
  Check(HeldOf(Layout, 4, $E9, $00, 2, Held) and (Held.Count = 0), 'a report too short holds nothing');
  { System control: Sleep (82h), Power Down (81h). }
  Check(HeldOf(Layout, 3, $82, $00, 3, Held) and (Held.Count = 1) and
    (ControlKeyCode(Held.Usages[0]) = KeyCodeSleep), 'System Sleep');
  Check(HeldOf(Layout, 3, $81, $00, 3, Held) and (ControlKeyCode(Held.Usages[0]) = KeyCodePower), 'System Power Down');
  { The airplane mode key: one bit. }
  Check(HeldOf(Layout, 5, $01, $00, 2, Held) and (Held.Count = 1) and
    (ControlKeyCode(Held.Usages[0]) = KeyCodeAirplaneMode), 'the radio button pressed');
  Check(HeldOf(Layout, 5, $00, $00, 2, Held) and (Held.Count = 0), 'the radio button let go');
  { The NKRO report (6) has no control fields. }
  Check(not HeldOf(Layout, 6, $00, $00, 3, Held), 'report 6 is not a control report');
  Check(not ParseHidControls(@QmkKeyboardReportDescriptor[0], Length(QmkKeyboardReportDescriptor), Layout),
    'the boot keyboard has no control keys');
  Check(not ParseHidControls(@QmkRawReportDescriptor[0], Length(QmkRawReportDescriptor), Layout),
    'raw HID has no control keys');
  Check(not ParseHidControls(@QmkConsoleReportDescriptor[0], Length(QmkConsoleReportDescriptor), Layout),
    'the console has no control keys');
end;

{ A consumer control bitmap (one bit per key, no ids) and an array of
  listed usages (index 1: Mute, 2: Volume Up, 3: Volume Down). }
procedure TestOtherControlLayouts;
const
  BitmapDescriptor: array[0..30] of Byte = (
    $05, $0C, $09, $01, $A1, $01, $15, $00, $25, $01, $09, $E9, $09, $EA, $09, $E2,
    $09, $CD, $75, $01, $95, $04, $81, $02, $75, $04, $95, $01, $81, $03, $C0);
  ListedDescriptor: array[0..23] of Byte = (
    $05, $0C, $09, $01, $A1, $01, $15, $01, $25, $03, $09, $E2, $09, $E9, $09, $EA,
    $75, $08, $95, $01, $81, $00, $C0, $00);
var
  Layout: THidControlLayout;
  Held: THidHeldControls;
  Report: array[0..0] of Byte;
begin
  Check(ParseHidControls(@BitmapDescriptor[0], Length(BitmapDescriptor), Layout) and not Layout.UsesReportIds,
    'a consumer bitmap parses');
  CheckNumber(Layout.FieldCount, 4, 'one field per bit');
  Report[0] := $05;
  Check(ReadHeldControls(Layout, @Report[0], 1, Held) and (Held.Count = 2) and
    HeldControlsHold(Held, $0C00E9) and HeldControlsHold(Held, $0C00E2), 'bits 0 and 2: Volume Up and Mute');
  Check(ParseHidControls(@ListedDescriptor[0], Length(ListedDescriptor) - 1, Layout), 'a listed array parses');
  Report[0] := 3;
  Check(ReadHeldControls(Layout, @Report[0], 1, Held) and (Held.Count = 1) and (Held.Usages[0] = $0C00EA),
    'entry 3 of the list: Volume Down');
  Report[0] := 0;
  Check(ReadHeldControls(Layout, @Report[0], 1, Held) and (Held.Count = 0), 'entry 0 (below the minimum): nothing');
end;

procedure TestQmkKeyboard;
begin
  TestQmkControls;
  TestOtherControlLayouts;
  TestQmkConfiguration;
  TestQmkBootKeyboard;
  TestQmkSharedInterface;
  TestQmkVendorInterfaces;
  FuzzConfiguration(@QmkConfiguration[0], Length(QmkConfiguration));
  FuzzReportDescriptor(@QmkSharedReportDescriptor[0], Length(QmkSharedReportDescriptor));
end;

end.
