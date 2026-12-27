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
  The SteelSeries SRW-S1 wheel (1038:1410), as Linux 7.3.7's
  drivers/hid/hid-steelseries.c has it: its report descriptor hides the
  sensitivity and assists dials in a vendor usage page, so a descriptor
  that is the wheel's (115 bytes or more, bytes 11, 13, 29 and 40 being
  02h, C8h, BBh and C5h) is replaced by Linux's fixed one, which has
  them as Generic Desktop RX and RZ (steelseries_srws1_report_fixup);
  and its 15 rev lights plus "all" are set by its 16-byte output report
  (40h, the lights' low byte, high byte, zeros: steelseries_srws1_set_leds).

  Used by the game pad driver (Drivers.UsbGamepads), which drives the
  wheel as a HID game controller. Plain Pascal (host tested by make
  usb-descriptor-test).
}
unit Drivers.SteelSeriesWheel;

{$mode objfpc}
{$pointermath on}

interface

const
  Srws1VendorId = $1038;
  Srws1ProductId = $1410;
  { SRWS1_NUMBER_LEDS; the light after them is "all". }
  Srws1LightCount = 15;
  Srws1OutputReportLength = 16;
  Srws1FixedDescriptorLength = 139;

type
  TSrws1OutputReport = array[0..Srws1OutputReportLength - 1] of Byte;

{ steelseries_srws1_report_fixup's test: Descriptor (Length bytes) is
  the wheel's own, to be replaced. }
function Srws1DescriptorNeedsFixup(Descriptor: PByte; Length: LongWord): Boolean;
{ The fixed descriptor (Srws1FixedDescriptorLength bytes). }
function Srws1FixedDescriptor: PByte;
{ steelseries_srws1_set_leds: the output report for the lights' state. }
procedure BuildSrws1LightsReport(Lights: Word; out Report: TSrws1OutputReport);
{ The light's new state set (brightness_set): Light 0 to 14 one light,
  Srws1LightCount "all"; True if the report is to be sent (a light's
  own bit changed, or "all" was set). }
function SetSrws1Light(var State: Word; Light: LongInt; IsOn: Boolean): Boolean;
{ brightness_get: 1 on, 0 off. }
function Srws1LightIsOn(State: Word; Light: LongInt): Boolean;
{ The light's name: SRWS1::SERIAL::RPMALL, SRWS1::SERIAL::RPM1 ... 15. }
procedure Srws1LightName(Serial: PChar; Light: LongInt; Name: PChar; Capacity: LongWord);

implementation

uses
  Runtime.Memory;

const
  FixedDescriptor: array[0..Srws1FixedDescriptorLength - 1] of Byte = (
    $05, $01,         { Usage Page (Desktop) }
    $09, $08,         { Usage (MultiAxis), Changed }
    $A1, $01,         { Collection (Application) }
    $A1, $02,         { Collection (Logical) }
    $95, $01,         { Report Count (1) }
    $05, $01,         { Changed Usage Page (Desktop) }
    $09, $30,         { Changed Usage (X) }
    $16, $F8, $F8,    { Logical Minimum (-1800) }
    $26, $08, $07,    { Logical Maximum (1800) }
    $65, $14,         { Unit (Degrees) }
    $55, $0F,         { Unit Exponent (15) }
    $75, $10,         { Report Size (16) }
    $81, $02,         { Input (Variable) }
    $09, $31,         { Changed Usage (Y) }
    $15, $00,         { Logical Minimum (0) }
    $26, $FF, $03,    { Logical Maximum (1023) }
    $75, $0C,         { Report Size (12) }
    $81, $02,         { Input (Variable) }
    $09, $32,         { Changed Usage (Z) }
    $15, $00,         { Logical Minimum (0) }
    $26, $FF, $03,    { Logical Maximum (1023) }
    $75, $0C,         { Report Size (12) }
    $81, $02,         { Input (Variable) }
    $05, $01,         { Usage Page (Desktop) }
    $09, $39,         { Usage (Hat Switch) }
    $25, $07,         { Logical Maximum (7) }
    $35, $00,         { Physical Minimum (0) }
    $46, $3B, $01,    { Physical Maximum (315) }
    $65, $14,         { Unit (Degrees) }
    $75, $04,         { Report Size (4) }
    $95, $01,         { Report Count (1) }
    $81, $02,         { Input (Variable) }
    $25, $01,         { Logical Maximum (1) }
    $45, $01,         { Physical Maximum (1) }
    $65, $00,         { Unit }
    $75, $01,         { Report Size (1) }
    $95, $03,         { Report Count (3) }
    $81, $01,         { Input (Constant) }
    $05, $09,         { Usage Page (Button) }
    $19, $01,         { Usage Minimum (01h) }
    $29, $11,         { Usage Maximum (11h) }
    $95, $11,         { Report Count (17) }
    $81, $02,         { Input (Variable) }
                      { The dial patch: }
    $05, $01,         { Usage Page (Desktop) }
    $09, $33,         { Usage (RX) }
    $75, $04,         { Report Size (4) }
    $95, $02,         { Report Count (2) }
    $15, $00,         { Logical Minimum (0) }
    $25, $0B,         { Logical Maximum (b) }
    $81, $02,         { Input (Variable) }
    $09, $35,         { Usage (RZ) }
    $75, $04,         { Report Size (4) }
    $95, $01,         { Report Count (1) }
    $25, $03,         { Logical Maximum (3) }
    $81, $02,         { Input (Variable) }
                      { The patch ends. }
    $06, $00, $FF,    { Usage Page (FF00h) }
    $09, $01,         { Usage (01h) }
    $75, $04,         { Changed Report Size (4) }
    $95, $0D,         { Changed Report Count (13) }
    $81, $02,         { Input (Variable) }
    $C0,              { End Collection }
    $A1, $02,         { Collection (Logical) }
    $09, $02,         { Usage (02h) }
    $75, $08,         { Report Size (8) }
    $95, $10,         { Report Count (16) }
    $91, $02,         { Output (Variable) }
    $C0,              { End Collection }
    $C0);             { End Collection }

function Srws1DescriptorNeedsFixup(Descriptor: PByte; Length: LongWord): Boolean;
begin
  Result := (Descriptor <> nil) and (Length >= 115) and (Descriptor[11] = $02) and (Descriptor[13] = $C8) and
    (Descriptor[29] = $BB) and (Descriptor[40] = $C5);
end;

function Srws1FixedDescriptor: PByte;
begin
  Result := @FixedDescriptor[0];
end;

procedure BuildSrws1LightsReport(Lights: Word; out Report: TSrws1OutputReport);
begin
  ZeroMemory(@Report, SizeOf(Report));
  Report[0] := $40;
  Report[1] := Lights and $FF;
  Report[2] := Lights shr 8;
end;

function SetSrws1Light(var State: Word; Light: LongInt; IsOn: Boolean): Boolean;
var
  Bit: Word;
begin
  Result := False;
  if Light = Srws1LightCount then
  begin
    { steelseries_srws1_led_all_set_brightness: every bit, or none. }
    if IsOn then
      State := Word((1 shl (Srws1LightCount + 1)) - 1)
    else
      State := 0;
    Exit(True);
  end;
  if (Light < 0) or (Light >= Srws1LightCount) then
    Exit;
  Bit := Word(1 shl Light);
  if not IsOn and ((State and Bit) <> 0) then
  begin
    State := State and not Bit;
    Result := True;
  end
  else if IsOn and ((State and Bit) = 0) then
  begin
    State := State or Bit;
    Result := True;
  end;
end;

function Srws1LightIsOn(State: Word; Light: LongInt): Boolean;
begin
  if Light = Srws1LightCount then
    Result := (State shr Srws1LightCount) <> 0
  else if (Light >= 0) and (Light < Srws1LightCount) then
    Result := ((State shr Light) and 1) <> 0
  else
    Result := False;
end;

procedure Append(Name: PChar; Capacity: LongWord; var Length: LongWord; Text: PChar);
begin
  while (Text <> nil) and (Text^ <> #0) and (Length + 1 < Capacity) do
  begin
    Name[Length] := Text^;
    Inc(Length);
    Inc(Text);
  end;
  Name[Length] := #0;
end;

procedure Srws1LightName(Serial: PChar; Light: LongInt; Name: PChar; Capacity: LongWord);
var
  Length: LongWord;
  Digits: array[0..3] of Char;
  Number: LongInt;
begin
  if Capacity = 0 then
    Exit;
  Length := 0;
  Name[0] := #0;
  Append(Name, Capacity, Length, 'SRWS1::');
  Append(Name, Capacity, Length, Serial);
  if Light = Srws1LightCount then
  begin
    Append(Name, Capacity, Length, '::RPMALL');
    Exit;
  end;
  Append(Name, Capacity, Length, '::RPM');
  Number := Light + 1;
  if Number >= 10 then
  begin
    Digits[0] := Char(Ord('0') + Number div 10);
    Digits[1] := Char(Ord('0') + Number mod 10);
    Digits[2] := #0;
  end
  else
  begin
    Digits[0] := Char(Ord('0') + Number);
    Digits[1] := #0;
  end;
  Append(Name, Capacity, Length, @Digits[0]);
end;

end.
