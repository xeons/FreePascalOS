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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  A HID report descriptor in words (the HID 1.11 specification, section
  6.2.2, and the HID Usage Tables): every item with its bytes, indented
  by collection, as hid-decode lays it out; and a summary of what the
  device is from its top-level application collections ("keyboard
  (report 1), touch pad (report 3, contact count maximum)"), which tells
  a touchpad from a touchscreen, a pen or a vendor's interface. Plain
  text work, checked by the host tests.
}
unit HardwareReport.HidText;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils;

procedure DescribeHidReportDescriptor(const Descriptor: TBytes; Lines: TStrings);
function HidSummary(const Descriptor: TBytes): string;

implementation

const
  PageGenericDesktop = $01;
  PageKeyboard = $07;
  PageLeds = $08;
  PageButton = $09;
  PageConsumer = $0C;
  PageDigitizer = $0D;
  PageSensors = $20;
  PageLighting = $59;
  PageVendorFirst = $FF00;

type
  TItem = record
    Prefix: Byte;
    Kind: Byte;
    Tag: Byte;
    Size: Integer;
    Value: LongWord;
    Start: Integer;
    Total: Integer;
  end;

function ReadItem(const Data: TBytes; Offset: Integer; out Item: TItem): Boolean;
var
  Index: Integer;
begin
  Item := Default(TItem);
  Result := Offset < Length(Data);
  if not Result then
    Exit;
  Item.Start := Offset;
  Item.Prefix := Data[Offset];
  if Item.Prefix = $FE then
  begin
    { A long item: its size, its tag, then its data. }
    if Offset + 2 >= Length(Data) then
      Exit(False);
    Item.Size := Data[Offset + 1];
    Item.Tag := Data[Offset + 2];
    Item.Kind := 3;
    Item.Total := 3 + Item.Size;
    Exit(Offset + Item.Total <= Length(Data));
  end;
  Item.Size := Item.Prefix and 3;
  if Item.Size = 3 then
    Item.Size := 4;
  Item.Kind := (Item.Prefix shr 2) and 3;
  Item.Tag := Item.Prefix shr 4;
  Item.Total := 1 + Item.Size;
  if Offset + Item.Total > Length(Data) then
    Exit(False);
  for Index := Item.Size - 1 downto 0 do
    Item.Value := (Item.Value shl 8) or Data[Offset + 1 + Index];
end;

function SignedValue(constref Item: TItem): Int64;
begin
  case Item.Size of
    1: Result := ShortInt(Item.Value);
    2: Result := SmallInt(Item.Value);
    4: Result := LongInt(Item.Value);
  else
    Result := 0;
  end;
end;

function PageName(Page: LongWord): string;
begin
  case Page of
    PageGenericDesktop: Result := 'Generic Desktop';
    $02: Result := 'Simulation Controls';
    $06: Result := 'Generic Device Controls';
    PageKeyboard: Result := 'Keyboard/Keypad';
    PageLeds: Result := 'LED';
    PageButton: Result := 'Button';
    $0B: Result := 'Telephony';
    PageConsumer: Result := 'Consumer';
    PageDigitizer: Result := 'Digitizer';
    $0F: Result := 'Physical Interface';
    $12: Result := 'Unicode';
    $14: Result := 'Alphanumeric Display';
    PageSensors: Result := 'Sensors';
    $40: Result := 'Medical Instrument';
    PageLighting: Result := 'Lighting And Illumination';
    $84: Result := 'Power Device';
    $85: Result := 'Battery System';
  else
    if Page >= PageVendorFirst then
      Result := 'Vendor Defined ' + LowerCase(IntToHex(Page, 4))
    else
      Result := 'page ' + LowerCase(IntToHex(Page, 2));
  end;
end;

function UsageName(Page, Usage: LongWord): string;
begin
  Result := '';
  case Page of
    PageGenericDesktop:
      case Usage of
        $01: Result := 'Pointer';
        $02: Result := 'Mouse';
        $04: Result := 'Joystick';
        $05: Result := 'Gamepad';
        $06: Result := 'Keyboard';
        $07: Result := 'Keypad';
        $08: Result := 'Multi-axis Controller';
        $30: Result := 'X';
        $31: Result := 'Y';
        $32: Result := 'Z';
        $33: Result := 'Rx';
        $34: Result := 'Ry';
        $35: Result := 'Rz';
        $38: Result := 'Wheel';
        $39: Result := 'Hat Switch';
        $80: Result := 'System Control';
        $81: Result := 'System Power Down';
        $82: Result := 'System Sleep';
        $83: Result := 'System Wake Up';
        $C6: Result := 'Wireless Radio Button';
      end;
    PageDigitizer:
      case Usage of
        $01: Result := 'Digitizer';
        $02: Result := 'Pen';
        $04: Result := 'Touch Screen';
        $05: Result := 'Touch Pad';
        $0E: Result := 'Device Configuration';
        $20: Result := 'Stylus';
        $22: Result := 'Finger';
        $23: Result := 'Device Settings';
        $30: Result := 'Tip Pressure';
        $32: Result := 'In Range';
        $42: Result := 'Tip Switch';
        $47: Result := 'Confidence';
        $48: Result := 'Width';
        $49: Result := 'Height';
        $51: Result := 'Contact Identifier';
        $52: Result := 'Device Mode';
        $54: Result := 'Contact Count';
        $55: Result := 'Contact Count Maximum';
        $56: Result := 'Scan Time';
        $57: Result := 'Surface Switch';
        $58: Result := 'Button Switch';
        $59: Result := 'Pad Type';
        $C5: Result := 'Certification Status (blob)';
      end;
    PageConsumer:
      case Usage of
        $01: Result := 'Consumer Control';
        $E2: Result := 'Mute';
        $E9: Result := 'Volume Increment';
        $EA: Result := 'Volume Decrement';
        $6F: Result := 'Display Brightness Increment';
        $70: Result := 'Display Brightness Decrement';
      end;
    PageButton:
      Result := 'Button ' + IntToStr(Usage);
  end;
  if Result = '' then
    Result := LowerCase(IntToHex(Usage, 2));
end;

function ItemText(constref Item: TItem; Page: LongWord): string;
const
  Collections: array[0..6] of string = ('Physical', 'Application', 'Logical', 'Report', 'Named Array',
    'Usage Switch', 'Usage Modifier');
var
  Flags: string;
begin
  case Item.Kind of
    0:
      case Item.Tag of
        8, 9, $B:
          begin
            if (Item.Value and 1) <> 0 then
              Flags := 'Constant'
            else
              Flags := 'Data';
            if (Item.Value and 2) <> 0 then
              Flags := Flags + ',Variable'
            else
              Flags := Flags + ',Array';
            if (Item.Value and 4) <> 0 then
              Flags := Flags + ',Relative'
            else
              Flags := Flags + ',Absolute';
            case Item.Tag of
              8: Result := 'Input (' + Flags + ')';
              9: Result := 'Output (' + Flags + ')';
            else
              Result := 'Feature (' + Flags + ')';
            end;
          end;
        $A:
          if Item.Value <= High(Collections) then
            Result := 'Collection (' + Collections[Item.Value] + ')'
          else
            Result := 'Collection (' + IntToStr(Item.Value) + ')';
        $C: Result := 'End Collection';
      else
        Result := 'Main item ' + IntToStr(Item.Tag);
      end;
    1:
      case Item.Tag of
        0: Result := 'Usage Page (' + PageName(Item.Value) + ')';
        1: Result := 'Logical Minimum (' + IntToStr(SignedValue(Item)) + ')';
        2: Result := 'Logical Maximum (' + IntToStr(SignedValue(Item)) + ')';
        3: Result := 'Physical Minimum (' + IntToStr(SignedValue(Item)) + ')';
        4: Result := 'Physical Maximum (' + IntToStr(SignedValue(Item)) + ')';
        5: Result := 'Unit Exponent (' + IntToStr(SignedValue(Item)) + ')';
        6: Result := 'Unit (' + LowerCase(IntToHex(Item.Value, 2)) + ')';
        7: Result := 'Report Size (' + IntToStr(Item.Value) + ')';
        8: Result := 'Report ID (' + IntToStr(Item.Value) + ')';
        9: Result := 'Report Count (' + IntToStr(Item.Value) + ')';
        $A: Result := 'Push';
        $B: Result := 'Pop';
      else
        Result := 'Global item ' + IntToStr(Item.Tag);
      end;
    2:
      case Item.Tag of
        0:
          if Item.Size = 4 then
            Result := 'Usage (' + PageName(Item.Value shr 16) + ': ' + UsageName(Item.Value shr 16,
              Item.Value and $FFFF) + ')'
          else
            Result := 'Usage (' + UsageName(Page, Item.Value) + ')';
        1: Result := 'Usage Minimum (' + UsageName(Page, Item.Value) + ')';
        2: Result := 'Usage Maximum (' + UsageName(Page, Item.Value) + ')';
        3: Result := 'Designator Index (' + IntToStr(Item.Value) + ')';
        7: Result := 'String Index (' + IntToStr(Item.Value) + ')';
        $A: Result := 'Delimiter (' + IntToStr(Item.Value) + ')';
      else
        Result := 'Local item ' + IntToStr(Item.Tag);
      end;
  else
    Result := Format('Long item (tag %d, %d bytes)', [Item.Tag, Item.Size]);
  end;
end;

procedure DescribeHidReportDescriptor(const Descriptor: TBytes; Lines: TStrings);
var
  Offset: Integer;
  Item: TItem;
  Depth: Integer;
  Page: LongWord;
  Bytes: string;
  Index: Integer;
begin
  Lines.Add(Format('HID report descriptor, %d bytes: %s', [Length(Descriptor), HidSummary(Descriptor)]));
  Offset := 0;
  Depth := 0;
  Page := 0;
  while ReadItem(Descriptor, Offset, Item) do
  begin
    if (Item.Kind = 0) and (Item.Tag = $C) and (Depth > 0) then
      Dec(Depth);
    if (Item.Kind = 1) and (Item.Tag = 0) then
      Page := Item.Value;
    Bytes := '';
    for Index := 0 to Item.Total - 1 do
      if Index < 5 then
        Bytes := Bytes + LowerCase(IntToHex(Descriptor[Offset + Index], 2)) + ' ';
    Lines.Add(Format('%-16s%s%s', [Bytes, StringOfChar(' ', Depth * 2), ItemText(Item, Page)]));
    if (Item.Kind = 0) and (Item.Tag = $A) then
      Inc(Depth);
    Inc(Offset, Item.Total);
  end;
  if Offset < Length(Descriptor) then
    Lines.Add(Format('(an item at byte %d runs past the end: %d bytes left undecoded)', [Offset,
      Length(Descriptor) - Offset]));
end;

function CollectionName(Page, Usage: LongWord): string;
begin
  if Page >= PageVendorFirst then
    Exit('vendor-defined interface');
  case Page of
    PageGenericDesktop:
      case Usage of
        $01, $02: Exit('mouse or pointer');
        $04: Exit('joystick');
        $05: Exit('gamepad');
        $06: Exit('keyboard');
        $07: Exit('keypad');
        $80: Exit('system control (power, sleep keys)');
        $0C: Exit('wireless radio controls');
      end;
    PageConsumer:
      if Usage = 1 then
        Exit('consumer control (media keys)');
    PageDigitizer:
      case Usage of
        $01: Exit('digitizer');
        $02: Exit('pen');
        $04: Exit('touchscreen');
        $05: Exit('touchpad');
        $0E: Exit('touch device configuration');
      end;
    PageSensors:
      Exit('sensor');
    PageLighting:
      Exit('lighting');
  end;
  Result := PageName(Page) + ' ' + UsageName(Page, Usage);
end;

function HidSummary(const Descriptor: TBytes): string;
var
  Offset: Integer;
  Item: TItem;
  Depth: Integer;
  Page: LongWord;
  Usage: LongWord;
  UsagePage: LongWord;
  Current: string;
  ReportIds: string;
  HasMaximum: Boolean;

  procedure Close;
  begin
    if Current = '' then
      Exit;
    if ReportIds <> '' then
      Current := Current + ' (report ' + ReportIds + ')';
    if HasMaximum then
      Current := Current + ' with contact count maximum';
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + Current;
    Current := '';
    ReportIds := '';
    HasMaximum := False;
  end;

begin
  Result := '';
  Current := '';
  ReportIds := '';
  HasMaximum := False;
  Offset := 0;
  Depth := 0;
  Page := 0;
  Usage := 0;
  UsagePage := 0;
  while ReadItem(Descriptor, Offset, Item) do
  begin
    case Item.Kind of
      0:
        if Item.Tag = $A then
        begin
          if (Depth = 0) then
          begin
            Close;
            Current := CollectionName(UsagePage, Usage);
          end;
          Inc(Depth);
        end
        else if Item.Tag = $C then
        begin
          if Depth > 0 then
            Dec(Depth);
          if Depth = 0 then
            Close;
        end;
      1:
        if Item.Tag = 0 then
          Page := Item.Value
        else if (Item.Tag = 8) and (Depth > 0) then
        begin
          if ReportIds <> '' then
            ReportIds := ReportIds + ' ';
          ReportIds := ReportIds + IntToStr(Item.Value);
        end;
      2:
        if Item.Tag = 0 then
        begin
          if Item.Size = 4 then
          begin
            UsagePage := Item.Value shr 16;
            Usage := Item.Value and $FFFF;
          end
          else
          begin
            UsagePage := Page;
            Usage := Item.Value;
          end;
          if (UsagePage = PageDigitizer) and (Usage = $55) then
            HasMaximum := True;
        end;
    end;
    Inc(Offset, Item.Total);
  end;
  Close;
  if Result = '' then
    Result := 'no top-level collection';
end;

end.
