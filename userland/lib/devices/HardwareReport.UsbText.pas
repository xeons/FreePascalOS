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
  A USB device's descriptors as text, laid out as lsusb -v does (the
  USB 2.0 specification, chapter 9, and 3.2's BOS and SuperSpeed
  descriptors): the device descriptor, each configuration with its
  interfaces, alternate settings, endpoints and class descriptors (HID,
  interface associations, SuperSpeed companions; other class
  descriptors as hex), the BOS with its capabilities and a hub's
  descriptor, string indexes with their strings. Nothing is asked of
  the device here: the reader (HardwareReport.Usb) hands the bytes in.
  Plain text work, checked by the host tests.
}
unit HardwareReport.UsbText;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils;

type
  TUsbDescriptorSet = record
    Device: TBytes;
    Configurations: array of TBytes;
    Bos: TBytes;
    Hub: TBytes;
    { The strings by index (the language's), '' where none was read. }
    Strings: array[0..255] of string;
    { The first language of string descriptor 0, 0 if none. }
    Language: Word;
  end;

{ The text of Descriptors, a line each, indented by two. }
procedure DescribeUsbDescriptors(constref Descriptors: TUsbDescriptorSet; Lines: TStrings);
{ A string descriptor's text (UTF-16LE to UTF-8, others as '?'). }
function UsbStringText(const Descriptor: TBytes): string;
{ The class code's name ("Human Interface Device"). }
function UsbClassName(ClassCode: Byte): string;
{ The HID report descriptors a configuration names: each HID
  descriptor's interface number and its report descriptor's length. }
procedure FindHidReportDescriptors(const Configuration: TBytes; out Interfaces, Lengths: array of Integer;
  out Count: Integer);

implementation

const
  DescriptorDevice = 1;
  DescriptorConfiguration = 2;
  DescriptorInterface = 4;
  DescriptorEndpoint = 5;
  DescriptorInterfaceAssociation = 11;
  DescriptorBosCapability = $10;
  DescriptorHid = $21;
  DescriptorHidReport = $22;
  DescriptorSuperSpeedCompanion = $30;
  DescriptorSuperSpeedPlusCompanion = $31;
  ClassHid = 3;

function ByteAt(const Data: TBytes; Offset: Integer): Byte;
begin
  if (Offset >= 0) and (Offset < Length(Data)) then
    Result := Data[Offset]
  else
    Result := 0;
end;

function WordAt(const Data: TBytes; Offset: Integer): Word;
begin
  Result := ByteAt(Data, Offset) or (Word(ByteAt(Data, Offset + 1)) shl 8);
end;

function LongAt(const Data: TBytes; Offset: Integer): LongWord;
begin
  Result := WordAt(Data, Offset) or (LongWord(WordAt(Data, Offset + 2)) shl 16);
end;

function H2(Value: LongWord): string;
begin
  Result := '0x' + LowerCase(IntToHex(Value, 2));
end;

function H4(Value: LongWord): string;
begin
  Result := '0x' + LowerCase(IntToHex(Value, 4));
end;

function Bcd(Value: Word): string;
begin
  Result := Format('%x.%.2x', [Value shr 8, Value and $FF]);
end;

function UsbClassName(ClassCode: Byte): string;
begin
  case ClassCode of
    $00: Result := '(Defined at Interface level)';
    $01: Result := 'Audio';
    $02: Result := 'Communications';
    $03: Result := 'Human Interface Device';
    $05: Result := 'Physical Interface Device';
    $06: Result := 'Imaging';
    $07: Result := 'Printer';
    $08: Result := 'Mass Storage';
    $09: Result := 'Hub';
    $0A: Result := 'CDC Data';
    $0B: Result := 'Chip/SmartCard';
    $0D: Result := 'Content Security';
    $0E: Result := 'Video';
    $0F: Result := 'Personal Healthcare';
    $10: Result := 'Audio/Video';
    $11: Result := 'Billboard';
    $12: Result := 'USB Type-C Bridge';
    $DC: Result := 'Diagnostic';
    $E0: Result := 'Wireless';
    $EF: Result := 'Miscellaneous Device';
    $FE: Result := 'Application Specific Interface';
    $FF: Result := 'Vendor Specific Class';
  else
    Result := '';
  end;
end;

function UsbStringText(const Descriptor: TBytes): string;
var
  Index: Integer;
  Unit16: Word;
  Count: Integer;
begin
  Result := '';
  Count := ByteAt(Descriptor, 0);
  if Count > Length(Descriptor) then
    Count := Length(Descriptor);
  Index := 2;
  while Index + 1 < Count do
  begin
    Unit16 := WordAt(Descriptor, Index);
    if (Unit16 >= 32) and (Unit16 < 127) then
      Result := Result + Chr(Unit16)
    else if Unit16 >= $80 then
      Result := Result + UTF8Encode(WideChar(Unit16))
    else
      Result := Result + '?';
    Inc(Index, 2);
  end;
end;

function StringOf(constref Descriptors: TUsbDescriptorSet; Index: Byte): string;
begin
  Result := IntToStr(Index);
  if (Index <> 0) and (Descriptors.Strings[Index] <> '') then
    Result := Result + ' ' + Descriptors.Strings[Index];
end;

procedure Field(Lines: TStrings; Indent: Integer; const Name, Value: string);
begin
  Lines.Add(Format('%s%-20s %s', [StringOfChar(' ', Indent), Name, Value]));
end;

procedure HexLines(Lines: TStrings; Indent: Integer; const Data: TBytes; Start, Count: Integer);
var
  Index: Integer;
  Text: string;
begin
  Text := '';
  for Index := 0 to Count - 1 do
  begin
    Text := Text + LowerCase(IntToHex(ByteAt(Data, Start + Index), 2)) + ' ';
    if (Index mod 16 = 15) or (Index = Count - 1) then
    begin
      Lines.Add(StringOfChar(' ', Indent) + TrimRight(Text));
      Text := '';
    end;
  end;
end;

procedure DescribeDevice(constref Descriptors: TUsbDescriptorSet; Lines: TStrings);
var
  Data: TBytes;
begin
  Data := Descriptors.Device;
  Lines.Add('Device Descriptor:');
  if Length(Data) < 18 then
  begin
    Lines.Add('  (not read)');
    Exit;
  end;
  Field(Lines, 2, 'bLength', IntToStr(ByteAt(Data, 0)));
  Field(Lines, 2, 'bDescriptorType', IntToStr(ByteAt(Data, 1)));
  Field(Lines, 2, 'bcdUSB', Bcd(WordAt(Data, 2)));
  Field(Lines, 2, 'bDeviceClass', IntToStr(ByteAt(Data, 4)) + ' ' + UsbClassName(ByteAt(Data, 4)));
  Field(Lines, 2, 'bDeviceSubClass', IntToStr(ByteAt(Data, 5)));
  Field(Lines, 2, 'bDeviceProtocol', IntToStr(ByteAt(Data, 6)));
  Field(Lines, 2, 'bMaxPacketSize0', IntToStr(ByteAt(Data, 7)));
  Field(Lines, 2, 'idVendor', H4(WordAt(Data, 8)));
  Field(Lines, 2, 'idProduct', H4(WordAt(Data, 10)));
  Field(Lines, 2, 'bcdDevice', Bcd(WordAt(Data, 12)));
  Field(Lines, 2, 'iManufacturer', StringOf(Descriptors, ByteAt(Data, 14)));
  Field(Lines, 2, 'iProduct', StringOf(Descriptors, ByteAt(Data, 15)));
  Field(Lines, 2, 'iSerial', StringOf(Descriptors, ByteAt(Data, 16)));
  Field(Lines, 2, 'bNumConfigurations', IntToStr(ByteAt(Data, 17)));
end;

function TransferTypeText(Attributes: Byte): string;
const
  Kinds: array[0..3] of string = ('Control', 'Isochronous', 'Bulk', 'Interrupt');
  Syncs: array[0..3] of string = ('None', 'Asynchronous', 'Adaptive', 'Synchronous');
  Usages: array[0..3] of string = ('Data', 'Feedback', 'Implicit feedback Data', '(reserved)');
begin
  Result := Kinds[Attributes and 3];
  if (Attributes and 3) = 1 then
    Result := Result + ', Synch Type ' + Syncs[(Attributes shr 2) and 3] + ', Usage Type ' +
      Usages[(Attributes shr 4) and 3];
end;

procedure DescribeEndpoint(const Data: TBytes; Start: Integer; Lines: TStrings);
var
  Address: Byte;
  Packet: Word;
  Direction: string;
begin
  Address := ByteAt(Data, Start + 2);
  Packet := WordAt(Data, Start + 4);
  if (Address and $80) <> 0 then
    Direction := 'IN'
  else
    Direction := 'OUT';
  Lines.Add('      Endpoint Descriptor:');
  Field(Lines, 8, 'bEndpointAddress', Format('%s  EP %d %s', [H2(Address), Address and $F, Direction]));
  Field(Lines, 8, 'bmAttributes', Format('%d  Transfer Type %s', [ByteAt(Data, Start + 3),
    TransferTypeText(ByteAt(Data, Start + 3))]));
  Field(Lines, 8, 'wMaxPacketSize', Format('%s  %dx %d bytes', [H4(Packet), ((Packet shr 11) and 3) + 1,
    Packet and $7FF]));
  Field(Lines, 8, 'bInterval', IntToStr(ByteAt(Data, Start + 6)));
end;

procedure DescribeHid(const Data: TBytes; Start, Size: Integer; Lines: TStrings);
var
  Count: Integer;
  Index: Integer;
begin
  Lines.Add('        HID Device Descriptor:');
  Field(Lines, 10, 'bcdHID', Bcd(WordAt(Data, Start + 2)));
  Field(Lines, 10, 'bCountryCode', IntToStr(ByteAt(Data, Start + 4)));
  Count := ByteAt(Data, Start + 5);
  Field(Lines, 10, 'bNumDescriptors', IntToStr(Count));
  for Index := 0 to Count - 1 do
  begin
    if 6 + Index * 3 + 3 > Size then
      Break;
    Field(Lines, 10, 'bDescriptorType', IntToStr(ByteAt(Data, Start + 6 + Index * 3)));
    Field(Lines, 10, 'wDescriptorLength', IntToStr(WordAt(Data, Start + 7 + Index * 3)));
  end;
end;

procedure DescribeConfiguration(constref Descriptors: TUsbDescriptorSet; const Data: TBytes; Lines: TStrings);
var
  Offset: Integer;
  Size: Integer;
  Kind: Byte;
  Total: Integer;
  Attributes: Byte;
  Text: string;
begin
  if Length(Data) < 9 then
  begin
    Lines.Add('  Configuration Descriptor: (not read)');
    Exit;
  end;
  Attributes := ByteAt(Data, 7);
  Lines.Add('  Configuration Descriptor:');
  Field(Lines, 4, 'bLength', IntToStr(ByteAt(Data, 0)));
  Field(Lines, 4, 'bDescriptorType', IntToStr(ByteAt(Data, 1)));
  Field(Lines, 4, 'wTotalLength', H4(WordAt(Data, 2)));
  Field(Lines, 4, 'bNumInterfaces', IntToStr(ByteAt(Data, 4)));
  Field(Lines, 4, 'bConfigurationValue', IntToStr(ByteAt(Data, 5)));
  Field(Lines, 4, 'iConfiguration', StringOf(Descriptors, ByteAt(Data, 6)));
  Text := H2(Attributes);
  if (Attributes and $40) <> 0 then
    Text := Text + ' Self Powered'
  else
    Text := Text + ' (Bus Powered)';
  if (Attributes and $20) <> 0 then
    Text := Text + ' Remote Wakeup';
  Field(Lines, 4, 'bmAttributes', Text);
  Field(Lines, 4, 'MaxPower', Format('%d mA (%d mA at SuperSpeed: 2 mA units, 8 mA there)', [ByteAt(Data, 8) * 2,
    ByteAt(Data, 8) * 8]));
  Total := WordAt(Data, 2);
  if Total > Length(Data) then
    Total := Length(Data);
  Offset := ByteAt(Data, 0);
  while Offset + 2 <= Total do
  begin
    Size := ByteAt(Data, Offset);
    Kind := ByteAt(Data, Offset + 1);
    if (Size < 2) or (Offset + Size > Total) then
    begin
      Lines.Add(Format('    (a descriptor of %d bytes at %d runs past the end: the rest is left out)', [Size, Offset]));
      Break;
    end;
    case Kind of
      DescriptorInterface:
        begin
          Lines.Add('    Interface Descriptor:');
          Field(Lines, 6, 'bInterfaceNumber', IntToStr(ByteAt(Data, Offset + 2)));
          Field(Lines, 6, 'bAlternateSetting', IntToStr(ByteAt(Data, Offset + 3)));
          Field(Lines, 6, 'bNumEndpoints', IntToStr(ByteAt(Data, Offset + 4)));
          Field(Lines, 6, 'bInterfaceClass', IntToStr(ByteAt(Data, Offset + 5)) + ' ' +
            UsbClassName(ByteAt(Data, Offset + 5)));
          Field(Lines, 6, 'bInterfaceSubClass', IntToStr(ByteAt(Data, Offset + 6)));
          Field(Lines, 6, 'bInterfaceProtocol', IntToStr(ByteAt(Data, Offset + 7)));
          Field(Lines, 6, 'iInterface', StringOf(Descriptors, ByteAt(Data, Offset + 8)));
        end;
      DescriptorEndpoint:
        DescribeEndpoint(Data, Offset, Lines);
      DescriptorInterfaceAssociation:
        begin
          Lines.Add('    Interface Association:');
          Field(Lines, 6, 'bFirstInterface', IntToStr(ByteAt(Data, Offset + 2)));
          Field(Lines, 6, 'bInterfaceCount', IntToStr(ByteAt(Data, Offset + 3)));
          Field(Lines, 6, 'bFunctionClass', IntToStr(ByteAt(Data, Offset + 4)) + ' ' +
            UsbClassName(ByteAt(Data, Offset + 4)));
          Field(Lines, 6, 'bFunctionSubClass', IntToStr(ByteAt(Data, Offset + 5)));
          Field(Lines, 6, 'bFunctionProtocol', IntToStr(ByteAt(Data, Offset + 6)));
          Field(Lines, 6, 'iFunction', StringOf(Descriptors, ByteAt(Data, Offset + 7)));
        end;
      DescriptorHid:
        DescribeHid(Data, Offset, Size, Lines);
      DescriptorSuperSpeedCompanion:
        begin
          Lines.Add('        SuperSpeed Endpoint Companion:');
          Field(Lines, 10, 'bMaxBurst', IntToStr(ByteAt(Data, Offset + 2)));
          Field(Lines, 10, 'bmAttributes', H2(ByteAt(Data, Offset + 3)));
          Field(Lines, 10, 'wBytesPerInterval', IntToStr(WordAt(Data, Offset + 4)));
        end;
      DescriptorSuperSpeedPlusCompanion:
        begin
          Lines.Add('        SuperSpeedPlus Isochronous Endpoint Companion:');
          Field(Lines, 10, 'dwBytesPerInterval', IntToStr(LongAt(Data, Offset + 4)));
        end;
    else
      begin
        Lines.Add(Format('      Class or vendor descriptor: type %s, %d bytes:', [H2(Kind), Size]));
        HexLines(Lines, 8, Data, Offset, Size);
      end;
    end;
    Inc(Offset, Size);
  end;
end;

procedure DescribeBos(const Data: TBytes; Lines: TStrings);
var
  Offset: Integer;
  Size: Integer;
  Total: Integer;
  Capability: Byte;
  Attributes: LongWord;
begin
  if Length(Data) < 5 then
    Exit;
  Lines.Add('Binary Object Store Descriptor:');
  Field(Lines, 2, 'wTotalLength', H4(WordAt(Data, 2)));
  Field(Lines, 2, 'bNumDeviceCaps', IntToStr(ByteAt(Data, 4)));
  Total := WordAt(Data, 2);
  if Total > Length(Data) then
    Total := Length(Data);
  Offset := ByteAt(Data, 0);
  while Offset + 3 <= Total do
  begin
    Size := ByteAt(Data, Offset);
    if (Size < 3) or (Offset + Size > Total) then
      Break;
    Capability := ByteAt(Data, Offset + 2);
    if ByteAt(Data, Offset + 1) <> DescriptorBosCapability then
    begin
      Lines.Add(Format('  (descriptor type %s in the BOS)', [H2(ByteAt(Data, Offset + 1))]));
      HexLines(Lines, 4, Data, Offset, Size);
    end
    else
      case Capability of
        2:
          begin
            Attributes := LongAt(Data, Offset + 3);
            Lines.Add('  USB 2.0 Extension Device Capability:');
            Field(Lines, 4, 'bmAttributes', H4(Attributes));
            if (Attributes and 2) <> 0 then
              Lines.Add('      Link Power Management (LPM) Supported');
          end;
        3:
          begin
            Lines.Add('  SuperSpeed USB Device Capability:');
            Field(Lines, 4, 'bmAttributes', H2(ByteAt(Data, Offset + 3)));
            Field(Lines, 4, 'wSpeedsSupported', H4(WordAt(Data, Offset + 4)));
            Field(Lines, 4, 'bFunctionalitySupport', IntToStr(ByteAt(Data, Offset + 6)));
            Field(Lines, 4, 'bU1DevExitLat', Format('%d microseconds', [ByteAt(Data, Offset + 7)]));
            Field(Lines, 4, 'bU2DevExitLat', Format('%d microseconds', [WordAt(Data, Offset + 8)]));
          end;
        4:
          begin
            Lines.Add('  Container ID Device Capability:');
            HexLines(Lines, 4, Data, Offset + 4, Size - 4);
          end;
        5:
          begin
            Lines.Add('  Platform Device Capability (UUID, then its data):');
            HexLines(Lines, 4, Data, Offset + 4, Size - 4);
          end;
        $0A:
          begin
            Lines.Add('  SuperSpeedPlus USB Device Capability:');
            Field(Lines, 4, 'bmAttributes', H4(LongAt(Data, Offset + 4)));
            HexLines(Lines, 4, Data, Offset, Size);
          end;
      else
        begin
          Lines.Add(Format('  Device Capability %s:', [H2(Capability)]));
          HexLines(Lines, 4, Data, Offset, Size);
        end;
      end;
    Inc(Offset, Size);
  end;
end;

procedure DescribeHub(const Data: TBytes; Lines: TStrings);
begin
  if Length(Data) < 7 then
    Exit;
  Lines.Add('Hub Descriptor:');
  Field(Lines, 2, 'bDescriptorType', H2(ByteAt(Data, 1)));
  Field(Lines, 2, 'nNbrPorts', IntToStr(ByteAt(Data, 2)));
  Field(Lines, 2, 'wHubCharacteristic', H4(WordAt(Data, 3)));
  Field(Lines, 2, 'bPwrOn2PwrGood', Format('%d * 2 milliseconds', [ByteAt(Data, 5)]));
  Field(Lines, 2, 'bHubContrCurrent', Format('%d milliamperes', [ByteAt(Data, 6)]));
  Lines.Add('  Raw:');
  HexLines(Lines, 4, Data, 0, ByteAt(Data, 0));
end;

procedure DescribeUsbDescriptors(constref Descriptors: TUsbDescriptorSet; Lines: TStrings);
var
  Index: Integer;
begin
  DescribeDevice(Descriptors, Lines);
  for Index := 0 to High(Descriptors.Configurations) do
    DescribeConfiguration(Descriptors, Descriptors.Configurations[Index], Lines);
  DescribeBos(Descriptors.Bos, Lines);
  DescribeHub(Descriptors.Hub, Lines);
  if Descriptors.Language <> 0 then
  begin
    Lines.Add(Format('Strings (language %s):', [H4(Descriptors.Language)]));
    for Index := 1 to 255 do
      if Descriptors.Strings[Index] <> '' then
        Lines.Add(Format('  %3d: %s', [Index, Descriptors.Strings[Index]]));
  end;
end;

procedure FindHidReportDescriptors(const Configuration: TBytes; out Interfaces, Lengths: array of Integer;
  out Count: Integer);
var
  Offset: Integer;
  Size: Integer;
  Kind: Byte;
  CurrentInterface: Integer;
  CurrentClass: Byte;
  Index: Integer;
begin
  Count := 0;
  CurrentInterface := -1;
  CurrentClass := 0;
  Offset := 0;
  while Offset + 2 <= Length(Configuration) do
  begin
    Size := Configuration[Offset];
    Kind := Configuration[Offset + 1];
    if (Size < 2) or (Offset + Size > Length(Configuration)) then
      Break;
    if (Kind = DescriptorInterface) and (Size >= 9) then
    begin
      CurrentInterface := Configuration[Offset + 2];
      CurrentClass := Configuration[Offset + 5];
    end
    else if (Kind = DescriptorHid) and (CurrentClass = ClassHid) and (CurrentInterface >= 0) and (Size >= 9) then
      for Index := 0 to ByteAt(Configuration, Offset + 5) - 1 do
        if (6 + Index * 3 + 3 <= Size) and (ByteAt(Configuration, Offset + 6 + Index * 3) = DescriptorHidReport) and
           (Count <= High(Interfaces)) and (Count <= High(Lengths)) then
        begin
          Interfaces[Count] := CurrentInterface;
          Lengths[Count] := WordAt(Configuration, Offset + 7 + Index * 3);
          Inc(Count);
        end;
    Inc(Offset, Size);
  end;
end;

end.
