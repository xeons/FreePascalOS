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
  A match rule read back from its text: the inverse of FormatMatchRule
  (Io.DeviceMatching), for the module index (docs/architecture/
  module-loader.md, "The index"). The index holds each module driver's
  rules as FormatMatchRule writes them, with the bus they are for:

    pci:v8086d4DF0            pci:v1002c0300          pci:c0c0330
    usb:v046Dp0825            usb:ic0Eisc01           usb:v0BDApD8D0d0100-0200
    acpi:PNP0C50              acpi:c0C0330            dt:brcm,bcm2712-pcie
    i2c:elan_i2c              hdaudio:v10EC0256       sub:cros-ec-fan
    sdio:v02D0dA9BF
    composite:hdmi-audio      wmi:ABBC0F6D-8EA1-11D1-00A0-C90629100000

  A rule read back is a TDeviceMatch with the fields its text names and
  MatchAny for the rest, so the device manager's own matching code
  (Io.DeviceManager, MatchOf) says whether a device needs the module:
  the index is exact in everything the text says. What the text leaves
  out (a rule's rank, a probe routine's extra conditions) can only make
  a module load for a device its driver then declines, never the other
  way, as Linux's modalias patterns.

  Text fields point into the rule's own text, which the caller keeps.
  Plain Pascal: make module-loader-host-test checks every form against
  FormatMatchRule.
}
unit Io.MatchRuleText;

{$mode objfpc}

interface

uses
  Io.DeviceMatching;

{ Reads Text (NUL ended; a name inside it, after the prefix, is pointed
  at, so Text must stay) as a rule of Bus. False if it is no rule. }
function ParseMatchRule(Bus: LongWord; Text: PChar; out Match: TDeviceMatch): Boolean;
{ The bus a word of the index names (pci, usb, acpi, i2c, dt, sub,
  composite); False if none. }
function ParseBusName(Name: PChar; out Bus: LongWord): Boolean;
function BusNameText(Bus: LongWord): PChar;

implementation

uses
  Abi.SystemCalls,
  Io.AcpiMatching,
  Io.SubFunctionMatching;

function StartsWith(Text, Prefix: PChar): Boolean;
begin
  while Prefix^ <> #0 do
  begin
    if Text^ <> Prefix^ then
      Exit(False);
    Inc(Text);
    Inc(Prefix);
  end;
  Result := True;
end;

function NamesEqual(First, Second: PChar): Boolean;
begin
  while (First^ <> #0) and (First^ = Second^) do
  begin
    Inc(First);
    Inc(Second);
  end;
  Result := First^ = Second^;
end;

function HexDigit(Character: Char; out Value: LongWord): Boolean;
begin
  Result := True;
  case Character of
    '0'..'9': Value := Ord(Character) - Ord('0');
    { FormatMatchRule writes digits in capitals: a small letter is a
      field's prefix ("dc" after "d" is the device class). }
    'A'..'F': Value := Ord(Character) - Ord('A') + 10;
  else
    Result := False;
  end;
end;

{ Exactly Digits hexadecimal digits at Text. }
function ReadHex(var Text: PChar; Digits: LongWord; out Value: LongWord): Boolean;
var
  Count: LongWord;
  Digit: LongWord;
begin
  Value := 0;
  Count := 0;
  while Count < Digits do
  begin
    if not HexDigit(Text^, Digit) then
      Exit(False);
    Value := (Value shl 4) or Digit;
    Inc(Text);
    Inc(Count);
  end;
  Result := True;
end;

{ A field: Prefix, then Digits digits, when Text starts with Prefix
  and the field after it is not a longer prefix's (for "d" against
  "dc", "dsc", "dp"). }
function ReadField(var Text: PChar; Prefix: PChar; Digits: LongWord; var Value: LongWord): Boolean;
var
  Cursor: PChar;
  Digit: LongWord;
begin
  Result := True;
  if not StartsWith(Text, Prefix) then
    Exit;
  Cursor := Text;
  while Prefix^ <> #0 do
  begin
    Inc(Cursor);
    Inc(Prefix);
  end;
  if not HexDigit(Cursor^, Digit) then
    Exit;
  if not ReadHex(Cursor, Digits, Value) then
    Exit(False);
  Text := Cursor;
end;

function ParsePci(Text: PChar; var Match: TDeviceMatch): Boolean;
var
  ClassValue: LongWord;
  Digits: LongWord;
  Digit: LongWord;
  Cursor: PChar;
begin
  Result := False;
  if not ReadField(Text, 'v', 4, Match.VendorId) then
    Exit;
  if (Text^ = 'd') and ReadField(Text, 'd', 4, Match.DeviceId) and (Text^ = '-') then
  begin
    Inc(Text);
    if not ReadHex(Text, 4, Match.DeviceIdLast) then
      Exit;
  end;
  if not ReadField(Text, 'sv', 4, Match.SubsystemVendorId) or not ReadField(Text, 'sd', 4, Match.SubsystemId) then
    Exit;
  if Text^ = 'c' then
  begin
    Inc(Text);
    Cursor := Text;
    Digits := 0;
    while HexDigit(Cursor^, Digit) do
    begin
      Inc(Cursor);
      Inc(Digits);
    end;
    if (Digits <> 2) and (Digits <> 4) and (Digits <> 6) then
      Exit;
    if not ReadHex(Text, Digits, ClassValue) then
      Exit;
    Match.ClassCode := ClassValue shl (4 * (6 - Digits));
    Match.ClassMask := $FFFFFF and not ((LongWord(1) shl (4 * (6 - Digits))) - 1);
  end;
  Result := Text^ = #0;
end;

function ParseUsb(Text: PChar; var Match: TDeviceMatch): Boolean;
begin
  Result := False;
  if not ReadField(Text, 'v', 4, Match.VendorId) or not ReadField(Text, 'p', 4, Match.DeviceId) then
    Exit;
  { The release range: "dLLLL", "dLLLL-HHHH", "dLLLL-" or "d-HHHH". }
  if (Text^ = 'd') and not StartsWith(Text, 'dc') and not StartsWith(Text, 'dsc') and
     not StartsWith(Text, 'dp') then
  begin
    Inc(Text);
    if Text^ <> '-' then
    begin
      if not ReadHex(Text, 4, Match.BcdDeviceLow) then
        Exit;
      Match.BcdDeviceHigh := Match.BcdDeviceLow;
    end;
    if Text^ = '-' then
    begin
      Inc(Text);
      Match.BcdDeviceHigh := MatchAny;
      if HexDigit(Text^, Match.BcdDeviceHigh) and not ReadHex(Text, 4, Match.BcdDeviceHigh) then
        Exit;
      if not ((Text^ = #0) or (Text^ = 'd') or (Text^ = 'i')) then
        Exit;
    end;
  end;
  if not ReadField(Text, 'dc', 2, Match.DeviceClass) or not ReadField(Text, 'dsc', 2, Match.DeviceSubclass) or
     not ReadField(Text, 'dp', 2, Match.DeviceProtocol) or not ReadField(Text, 'ic', 2, Match.InterfaceClass) or
     not ReadField(Text, 'isc', 2, Match.InterfaceSubclass) or
     not ReadField(Text, 'ip', 2, Match.InterfaceProtocol) or not ReadField(Text, 'in', 2, Match.InterfaceNumber) then
    Exit;
  Result := Text^ = #0;
end;

function ParseCodec(Text: PChar; var Match: TDeviceMatch): Boolean;
begin
  Result := False;
  if Text^ = 'v' then
  begin
    Inc(Text);
    if not ReadHex(Text, 4, Match.VendorId) then
      Exit;
    if HexDigit(Text^, Match.DeviceId) then
    begin
      if not ReadHex(Text, 4, Match.DeviceId) then
        Exit;
    end
    else
      Match.DeviceId := MatchAny;
  end;
  if Text^ = '-' then
  begin
    Inc(Text);
    if not ReadHex(Text, 4, Match.DeviceIdLast) then
      Exit;
  end;
  if Text^ = 'r' then
  begin
    Inc(Text);
    if not ReadHex(Text, 8, Match.BcdDeviceLow) then
      Exit;
    Match.BcdDeviceHigh := Match.BcdDeviceLow;
  end;
  if Text^ = 's' then
  begin
    Inc(Text);
    if StartsWith(Text, '****') then
      Inc(Text, 4)
    else if not ReadHex(Text, 4, Match.SubsystemVendorId) then
      Exit;
    if StartsWith(Text, '****') then
      Inc(Text, 4)
    else if not ReadHex(Text, 4, Match.SubsystemId) then
      Exit;
  end;
  Result := Text^ = #0;
end;

{ An ACPI class: "c" and two, four or six digits (Text is after it). }
function ParseAcpiClass(Text: PChar; var Match: TDeviceMatch): Boolean;
begin
  Result := ParsePci(Text - 1, Match) and (Match.ClassMask <> 0);
  if not Result then
  begin
    Match.ClassCode := 0;
    Match.ClassMask := 0;
  end;
end;

function ParseMatchRule(Bus: LongWord; Text: PChar; out Match: TDeviceMatch): Boolean;
begin
  Match := BlankDeviceMatch;
  Match.Bus := Bus;
  Result := False;
  if Text = nil then
    Exit;
  if StartsWith(Text, 'pci:') then
    Result := (Bus = DeviceBusPci) and ParsePci(Text + 4, Match)
  else if StartsWith(Text, 'usb:') then
    Result := (Bus = DeviceBusUsb) and ParseUsb(Text + 4, Match)
  else if StartsWith(Text, 'hdaudio:') then
  begin
    Match.TextKind := MatchTextSubFunction;
    Match.Text := HdAudioCodecFunction;
    Result := ParseCodec(Text + 8, Match);
  end
  else if StartsWith(Text, 'sdio:') then
  begin
    { An SDIO function: "sdio:v02D0dA9BF" (FormatSubFunctionRule). }
    Match.TextKind := MatchTextSubFunction;
    Match.Text := SdioFunctionName;
    Text := Text + 5;
    if Text^ = 'v' then
    begin
      Inc(Text);
      if not ReadHex(Text, 4, Match.VendorId) then
        Exit;
    end;
    if Text^ = 'd' then
    begin
      Inc(Text);
      if not ReadHex(Text, 4, Match.DeviceId) then
        Exit;
    end;
    Result := (Text^ = #0) and ((Match.VendorId <> MatchAny) or (Match.DeviceId <> MatchAny));
  end
  else if StartsWith(Text, 'sub:') or StartsWith(Text, 'composite:') then
  begin
    Match.TextKind := MatchTextSubFunction;
    if Text[0] = 's' then
      Match.Text := Text + 4
    else
      Match.Text := Text + 10;
    Result := Match.Text^ <> #0;
  end
  else if StartsWith(Text, 'wmi:') then
  begin
    Match.TextKind := MatchTextWmiGuid;
    Match.Text := Text + 4;
    Result := Match.Text^ <> #0;
  end
  else if StartsWith(Text, 'acpi:c') and ParseAcpiClass(Text + 6, Match) then
  begin
    Match.TextKind := MatchTextAcpiClass;
    Result := True;
  end
  else if StartsWith(Text, 'acpi:') then
  begin
    Match.TextKind := MatchTextAcpiId;
    Match.Text := Text + 5;
    Result := Match.Text^ <> #0;
  end
  else if StartsWith(Text, 'i2c:') then
  begin
    Match.TextKind := MatchTextI2cName;
    Match.Text := Text + 4;
    Result := Match.Text^ <> #0;
  end
  else if StartsWith(Text, 'dt:') then
  begin
    if Bus = DeviceBusDeviceTree then
      Match.Compatible := Text + 3
    else
    begin
      Match.TextKind := MatchTextCompatible;
      Match.Text := Text + 3;
    end;
    Result := Text[3] <> #0;
  end;
end;

const
  BusNames: array[0..7] of PChar = ('root', 'pci', 'usb', 'acpi', 'i2c', 'dt', 'sub', 'composite');

function ParseBusName(Name: PChar; out Bus: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 1 to High(BusNames) do
    if NamesEqual(Name, BusNames[Index]) then
    begin
      Bus := LongWord(Index);
      Exit(True);
    end;
  Bus := 0;
  Result := False;
end;

function BusNameText(Bus: LongWord): PChar;
begin
  if Bus <= High(BusNames) then
    Result := BusNames[Bus]
  else
    Result := '?';
end;

end.
