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

  The command, channel and value numbers are QMK's VIA protocol
  (quantum/via.h, QMK Firmware, GPL-2.0-or-later).
}

{
  QMK's VIA protocol over the raw HID interface: how a host reads and
  sets a QMK keyboard's lighting, as the VIA configurator and
  Framework's qmk_hid tool do for the Framework Laptop 16's keyboard and
  macropad modules (32AC:0012, 32AC:0014, ...).

  The raw HID interface is a HID interface whose report descriptor is a
  vendor collection, usage page FF60h, usage 61h, with 32-byte input and
  output reports and no report ids. The host sends 32 bytes on its
  interrupt OUT endpoint; the keyboard answers on its interrupt IN
  endpoint with the same 32 bytes, its answer written over them, or with
  FFh (id_unhandled) in the first byte for a command it does not know.

  Commands used here, and nothing else (never the keymap, EEPROM reset
  or bootloader commands):
  - id_get_protocol_version (01h): answer [01h, high, low];
  - id_custom_get_value (08h, channel, value id): answer [08h, channel,
    value id, value...];
  - id_custom_set_value (07h, channel, value id, value...): applied at
    once, not saved (no id_custom_save: the system settings give it
    again at every start, and the keyboard's EEPROM is not worn).
  Brightness, a byte 0-255, is value 1 of the backlight channel (1), of
  the RGB matrix channel (3) or of the LED matrix channel (5),
  whichever lighting the keyboard's firmware has: the first channel
  that answers a get is used.

  Plain Pascal (host tested by tools/LaptopPlatformTest).
}
unit Drivers.QmkVia;

{$mode objfpc}
{$pointermath on}

interface

const
  QmkRawReportSize = 32;
  QmkRawUsagePage = $FF60;
  QmkRawUsage = $61;

  ViaGetProtocolVersion = $01;
  ViaCustomSetValue = $07;
  ViaCustomGetValue = $08;
  ViaUnhandled = $FF;

  ViaChannelBacklight = 1;
  ViaChannelRgbMatrix = 3;
  ViaChannelLedMatrix = 5;
  ViaValueBrightness = 1;

  ViaBrightnessMaximum = 255;

type
  TQmkRawReport = array[0..QmkRawReportSize - 1] of Byte;

{ Whether a HID report descriptor is QMK's raw HID interface (an
  application collection of usage page FF60h, usage 61h). }
function IsQmkRawHidDescriptor(Data: PByte; Length: LongWord): Boolean;

procedure BuildProtocolVersionQuery(out Report: TQmkRawReport);
{ The protocol version from its answer; False if unhandled or not an
  answer to it. }
function DecodeProtocolVersion(constref Report: TQmkRawReport; out Version: Word): Boolean;
procedure BuildBrightnessQuery(Channel: Byte; out Report: TQmkRawReport);
procedure BuildBrightnessSetting(Channel: Byte; Brightness: Byte; out Report: TQmkRawReport);
{ The brightness (0-255) from a get's answer on Channel; False if the
  keyboard did not handle it. }
function DecodeBrightness(constref Report: TQmkRawReport; Channel: Byte; out Brightness: Byte): Boolean;
{ Whether an answer is the keyboard saying it does not know the command. }
function IsUnhandledAnswer(constref Report: TQmkRawReport): Boolean;
{ Percent (0-100) to VIA's byte and back, rounded. }
function PercentToViaBrightness(Percent: LongWord): Byte;
function ViaBrightnessToPercent(Brightness: Byte): LongWord;
function ViaChannelName(Channel: Byte): PChar;

implementation

const
  ItemSizeMask = $03;
  ItemTagMask = $FC;
  TagUsagePage = $04;
  TagUsage = $08;
  TagCollection = $A0;
  TagEndCollection = $C0;
  TagPush = $A4;
  TagPop = $B4;
  LongItem = $FE;
  CollectionApplication = $01;

function IsQmkRawHidDescriptor(Data: PByte; Length: LongWord): Boolean;
var
  Position: LongWord;
  Prefix: Byte;
  Size: LongWord;
  Value: LongWord;
  Page: LongWord;
  SavedPage: LongWord;
  Usage: LongWord;
  HasUsage: Boolean;
  Index: LongWord;
begin
  Result := False;
  Position := 0;
  Page := 0;
  SavedPage := 0;
  Usage := 0;
  HasUsage := False;
  while Position < Length do
  begin
    Prefix := Data[Position];
    if Prefix = LongItem then
    begin
      if Position + 1 >= Length then
        Exit;
      Position := Position + 3 + Data[Position + 1];
      Continue;
    end;
    Size := Prefix and ItemSizeMask;
    if Size = 3 then
      Size := 4;
    if Position + 1 + Size > Length then
      Exit;
    Value := 0;
    for Index := Size downto 1 do
      Value := (Value shl 8) or Data[Position + Index];
    case Prefix and ItemTagMask of
      TagUsagePage: Page := Value and $FFFF;
      TagPush: SavedPage := Page;
      TagPop: Page := SavedPage;
      TagUsage:
        if not HasUsage then
        begin
          if Size = 4 then
            Usage := Value
          else
            Usage := (Page shl 16) or Value;
          HasUsage := True;
        end;
      TagCollection:
        begin
          if (Value = CollectionApplication) and HasUsage and
             (Usage = (LongWord(QmkRawUsagePage) shl 16) or QmkRawUsage) then
            Exit(True);
          HasUsage := False;
        end;
      $80, $90, $B0, TagEndCollection:
        HasUsage := False;
    end;
    Position := Position + 1 + Size;
  end;
end;

procedure ClearReport(out Report: TQmkRawReport);
var
  Index: Integer;
begin
  for Index := 0 to QmkRawReportSize - 1 do
    Report[Index] := 0;
end;

procedure BuildProtocolVersionQuery(out Report: TQmkRawReport);
begin
  ClearReport(Report);
  Report[0] := ViaGetProtocolVersion;
end;

function DecodeProtocolVersion(constref Report: TQmkRawReport; out Version: Word): Boolean;
begin
  Version := 0;
  Result := Report[0] = ViaGetProtocolVersion;
  if Result then
    Version := (Word(Report[1]) shl 8) or Report[2];
end;

procedure BuildBrightnessQuery(Channel: Byte; out Report: TQmkRawReport);
begin
  ClearReport(Report);
  Report[0] := ViaCustomGetValue;
  Report[1] := Channel;
  Report[2] := ViaValueBrightness;
end;

procedure BuildBrightnessSetting(Channel: Byte; Brightness: Byte; out Report: TQmkRawReport);
begin
  ClearReport(Report);
  Report[0] := ViaCustomSetValue;
  Report[1] := Channel;
  Report[2] := ViaValueBrightness;
  Report[3] := Brightness;
end;

function DecodeBrightness(constref Report: TQmkRawReport; Channel: Byte; out Brightness: Byte): Boolean;
begin
  Brightness := 0;
  Result := (Report[0] = ViaCustomGetValue) and (Report[1] = Channel) and (Report[2] = ViaValueBrightness);
  if Result then
    Brightness := Report[3];
end;

function IsUnhandledAnswer(constref Report: TQmkRawReport): Boolean;
begin
  Result := Report[0] = ViaUnhandled;
end;

function PercentToViaBrightness(Percent: LongWord): Byte;
begin
  if Percent > 100 then
    Percent := 100;
  Result := Byte((Percent * ViaBrightnessMaximum + 50) div 100);
end;

function ViaBrightnessToPercent(Brightness: Byte): LongWord;
begin
  Result := (LongWord(Brightness) * 100 + ViaBrightnessMaximum div 2) div ViaBrightnessMaximum;
end;

function ViaChannelName(Channel: Byte): PChar;
begin
  case Channel of
    ViaChannelBacklight: Result := 'backlight';
    ViaChannelRgbMatrix: Result := 'RGB matrix';
    ViaChannelLedMatrix: Result := 'LED matrix';
  else
    Result := 'unknown';
  end;
end;

end.
