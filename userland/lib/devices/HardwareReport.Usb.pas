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
  The USB part of the report: the tree of controllers, hubs and ports
  with each device's speed, and for every device its descriptors, as
  text (usb/usb-1-3.2.txt, laid out as lsusb -v: HardwareReport.UsbText)
  and as the device sent them (usb/usb-1-3.2.bin: the device
  descriptor, every configuration, the BOS, a hub's descriptor and the
  strings, one after the other), and each HID interface's report
  descriptor (hid/usb-1-3.2-if0.bin, decoded beside it).

  The device and active configuration descriptors are what the kernel
  kept when it set the device up. The rest is asked of the device now
  (HardwareDataUsbDescriptor: GET_DESCRIPTOR only), as Linux asks at
  enumeration: the strings, the BOS (from USB 2.01), a hub's
  descriptor, the other configurations, the HID report descriptors.
  Storage devices are not asked (the report is being written to one of
  them): their kept descriptors only.
}
unit HardwareReport.Usb;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  HardwareReport.Writer;

{ Writes the USB section and files; the HID interfaces' summaries are
  added to InputLines (for the input section). }
procedure DescribeUsb(Writer: TReportWriter; InputLines: TStrings);

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  HardwareReport.UsbText,
  HardwareReport.HidText;

const
  MaximumDevices = 128;
  DescriptorConfiguration = 2;
  DescriptorString = 3;
  DescriptorBos = 15;
  DescriptorHidReport = $22;
  DescriptorHub = $29;
  DescriptorSuperSpeedHub = $2A;
  ClassHub = 9;
  ClassMassStorage = 8;
  MaximumHidInterfaces = 16;

type
  TUsbItem = record
    Device: TAbiUsbDevice;
    Configuration: TBytes;
  end;

function Text(const Characters: array of Char): string;
begin
  Result := StrPas(@Characters[0]);
end;

function PlaceOf(constref Device: TAbiUsbDevice): string;
begin
  Result := Text(Device.Location);
  if Copy(Result, 1, 5) = 'Port ' then
    Delete(Result, 1, 5);
end;

function SpeedText(Speed: LongWord): string;
begin
  case Speed of
    1: Result := 'full speed (12 Mb/s)';
    2: Result := 'low speed (1.5 Mb/s)';
    3: Result := 'high speed (480 Mb/s)';
    4: Result := 'SuperSpeed (5 Gb/s)';
    5: Result := 'SuperSpeed+ (10 Gb/s or more)';
  else
    Result := 'speed ' + IntToStr(Speed);
  end;
end;

function DescriptorRequest(DeviceIndex: Integer; Kind, Index, Recipient: Byte; WIndex, WLength: Word): QWord;
begin
  Result := QWord(DeviceIndex and $FF) or (QWord(Kind) shl 8) or (QWord(Index) shl 16) or (QWord(Recipient) shl 24) or
    (QWord(WIndex) shl 32) or (QWord(WLength) shl 48);
end;

function AskDescriptor(DeviceIndex: Integer; Kind, Index, Recipient: Byte; WIndex, WLength: Word;
  out Bytes: TBytes): Boolean;
begin
  Result := ReadLiveHardwareBytes(HardwareDataUsbDescriptor, DescriptorRequest(DeviceIndex, Kind, Index, Recipient,
    WIndex, WLength), UsbDescriptorMaximumBytes, Bytes) = ErrorNone;
  if not Result then
    Bytes := nil;
end;

function HasInterfaceClass(const Configuration: TBytes; ClassCode: Byte): Boolean;
var
  Offset: Integer;
begin
  Offset := 0;
  while Offset + 9 <= Length(Configuration) do
  begin
    if Configuration[Offset] < 2 then
      Break;
    if (Configuration[Offset + 1] = 4) and (Configuration[Offset + 5] = ClassCode) then
      Exit(True);
    Inc(Offset, Configuration[Offset]);
  end;
  Result := False;
end;

procedure Append(var Whole: TBytes; const Part: TBytes; Count: Integer = -1);
var
  Start: Integer;
begin
  if (Count < 0) or (Count > Length(Part)) then
    Count := Length(Part);
  if Count = 0 then
    Exit;
  Start := Length(Whole);
  SetLength(Whole, Start + Count);
  Move(Part[0], Whole[Start], Count);
end;

{ The string indexes the descriptors name. }
procedure NoteStringIndexes(const Configuration: TBytes; var Wanted: array of Boolean);
var
  Offset: Integer;
  Size: Integer;
begin
  Offset := 0;
  while Offset + 2 <= Length(Configuration) do
  begin
    Size := Configuration[Offset];
    if (Size < 2) or (Offset + Size > Length(Configuration)) then
      Break;
    case Configuration[Offset + 1] of
      2: if Size >= 7 then Wanted[Configuration[Offset + 6]] := True;
      4: if Size >= 9 then Wanted[Configuration[Offset + 8]] := True;
      11: if Size >= 8 then Wanted[Configuration[Offset + 7]] := True;
    end;
    Inc(Offset, Size);
  end;
end;

procedure ReadStrings(DeviceIndex: Integer; var Set_: TUsbDescriptorSet; var Raw: TBytes);
var
  Wanted: array[0..255] of Boolean;
  Bytes: TBytes;
  Index: Integer;
begin
  if not AskDescriptor(DeviceIndex, DescriptorString, 0, UsbDescriptorFromDevice, 0, 255, Bytes) or
     (Length(Bytes) < 4) or (Bytes[0] < 4) then
    Exit;
  Append(Raw, Bytes, Bytes[0]);
  Set_.Language := Bytes[2] or (Word(Bytes[3]) shl 8);
  FillChar(Wanted, SizeOf(Wanted), 0);
  for Index := 14 to 16 do
    if Length(Set_.Device) > Index then
      Wanted[Set_.Device[Index]] := True;
  for Index := 0 to High(Set_.Configurations) do
    NoteStringIndexes(Set_.Configurations[Index], Wanted);
  for Index := 1 to 255 do
    if Wanted[Index] and AskDescriptor(DeviceIndex, DescriptorString, Index, UsbDescriptorFromDevice,
       Set_.Language, 255, Bytes) and (Length(Bytes) >= 2) then
    begin
      Set_.Strings[Index] := UsbStringText(Bytes);
      Append(Raw, Bytes, Bytes[0]);
    end;
end;

{ The configurations the kernel did not keep (a device with more than
  one): the first nine bytes, then the whole. }
procedure ReadOtherConfigurations(DeviceIndex: Integer; ActiveValue: LongWord; var Set_: TUsbDescriptorSet;
  var Raw: TBytes);
var
  Count: Integer;
  Index: Integer;
  Bytes: TBytes;
  Total: Word;
begin
  Count := 0;
  if Length(Set_.Device) >= 18 then
    Count := Set_.Device[17];
  if Count <= 1 then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    if not AskDescriptor(DeviceIndex, DescriptorConfiguration, Index, UsbDescriptorFromDevice, 0, 9, Bytes) or
       (Length(Bytes) < 9) then
      Continue;
    if Bytes[5] = ActiveValue then
      Continue;
    Total := Bytes[2] or (Word(Bytes[3]) shl 8);
    if (Total >= 9) and AskDescriptor(DeviceIndex, DescriptorConfiguration, Index, UsbDescriptorFromDevice, 0, Total,
       Bytes) then
    begin
      SetLength(Bytes, Total);
      SetLength(Set_.Configurations, Length(Set_.Configurations) + 1);
      Set_.Configurations[High(Set_.Configurations)] := Bytes;
      Append(Raw, Bytes);
    end;
  end;
end;

procedure ReadBos(DeviceIndex: Integer; var Set_: TUsbDescriptorSet; var Raw: TBytes);
var
  Bytes: TBytes;
  Total: Word;
begin
  if (Length(Set_.Device) < 4) or ((Set_.Device[2] or (Word(Set_.Device[3]) shl 8)) < $0201) then
    Exit;
  if not AskDescriptor(DeviceIndex, DescriptorBos, 0, UsbDescriptorFromDevice, 0, 5, Bytes) or (Length(Bytes) < 5) then
    Exit;
  Total := Bytes[2] or (Word(Bytes[3]) shl 8);
  if (Total < 5) or not AskDescriptor(DeviceIndex, DescriptorBos, 0, UsbDescriptorFromDevice, 0, Total, Bytes) then
    Exit;
  SetLength(Bytes, Total);
  Set_.Bos := Bytes;
  Append(Raw, Bytes);
end;

procedure ReadHub(DeviceIndex: Integer; constref Device: TAbiUsbDevice; var Set_: TUsbDescriptorSet; var Raw: TBytes);
var
  Bytes: TBytes;
  Kind: Byte;
begin
  if (Length(Set_.Device) < 5) or (Set_.Device[4] <> ClassHub) then
    Exit;
  Kind := DescriptorHub;
  if Device.Speed >= 4 then
    Kind := DescriptorSuperSpeedHub;
  if AskDescriptor(DeviceIndex, Kind, 0, UsbDescriptorFromHubClass, 0, 71, Bytes) and (Length(Bytes) >= 2) and
     (Bytes[0] >= 7) then
  begin
    SetLength(Bytes, Bytes[0]);
    Set_.Hub := Bytes;
    Append(Raw, Bytes);
  end;
end;

procedure ReadHidReports(Writer: TReportWriter; DeviceIndex: Integer; const Place: string; const Configuration: TBytes;
  InputLines: TStrings);
var
  Interfaces: array[0..MaximumHidInterfaces - 1] of Integer;
  Lengths: array[0..MaximumHidInterfaces - 1] of Integer;
  Count: Integer;
  Index: Integer;
  Earlier: Integer;
  Bytes: TBytes;
  Name: string;
  Decoded: TStringList;
  Repeated: Boolean;
begin
  FindHidReportDescriptors(Configuration, Interfaces, Lengths, Count);
  for Index := 0 to Count - 1 do
  begin
    Repeated := False;
    for Earlier := 0 to Index - 1 do
      if Interfaces[Earlier] = Interfaces[Index] then
        Repeated := True;
    if Repeated or (Lengths[Index] <= 0) then
      Continue;
    Name := Format('hid/usb-%s-if%d', [Place, Interfaces[Index]]);
    if not AskDescriptor(DeviceIndex, DescriptorHidReport, 0, UsbDescriptorFromInterface, Interfaces[Index],
       Lengths[Index], Bytes) then
    begin
      InputLines.Add(Format('  USB %s interface %d: the report descriptor (%d bytes) was not read', [Place,
        Interfaces[Index], Lengths[Index]]));
      Continue;
    end;
    SetLength(Bytes, Lengths[Index]);
    Writer.SaveBinary(Name + '.bin', Bytes);
    Decoded := TStringList.Create;
    try
      DescribeHidReportDescriptor(Bytes, Decoded);
      Writer.SaveText(Name + '.txt', Decoded);
    finally
      Decoded.Free;
    end;
    InputLines.Add(Format('  USB %s interface %d: %s (%d bytes) -> %s.bin', [Place, Interfaces[Index],
      HidSummary(Bytes), Lengths[Index], Name]));
  end;
end;

procedure DescribeDevice(Writer: TReportWriter; DeviceIndex: Integer; var Item: TUsbItem; InputLines: TStrings);
var
  Set_: TUsbDescriptorSet;
  Raw: TBytes;
  Lines: TStringList;
  Place: string;
  IsStorage: Boolean;
begin
  Place := PlaceOf(Item.Device);
  Set_ := Default(TUsbDescriptorSet);
  SetLength(Set_.Device, 18);
  Move(Item.Device.DeviceDescriptor[0], Set_.Device[0], 18);
  Raw := nil;
  Append(Raw, Set_.Device);
  if Length(Item.Configuration) > 0 then
  begin
    SetLength(Set_.Configurations, 1);
    Set_.Configurations[0] := Item.Configuration;
    Append(Raw, Item.Configuration);
  end;
  IsStorage := HasInterfaceClass(Item.Configuration, ClassMassStorage);
  if not IsStorage then
  begin
    ReadOtherConfigurations(DeviceIndex, Item.Device.ConfigurationValue, Set_, Raw);
    ReadBos(DeviceIndex, Set_, Raw);
    ReadHub(DeviceIndex, Item.Device, Set_, Raw);
    ReadStrings(DeviceIndex, Set_, Raw);
    ReadHidReports(Writer, DeviceIndex, Place, Item.Configuration, InputLines);
  end;
  Lines := TStringList.Create;
  try
    Lines.Add(Format('Bus %d, %s, %s', [Item.Device.Controller, Text(Item.Device.Location), SpeedText(Item.Device.Speed)]));
    if IsStorage then
      Lines.Add('(a storage device: only the descriptors kept at its setup; nothing more was asked of it)');
    DescribeUsbDescriptors(Set_, Lines);
    Writer.SaveText('usb/usb-' + Place + '.txt', Lines);
  finally
    Lines.Free;
  end;
  Writer.SaveBinary('usb/usb-' + Place + '.bin', Raw);
  if (Set_.Strings[Set_.Device[15]] <> '') then
    Writer.Line(Format('      product "%s"', [Set_.Strings[Set_.Device[15]]]));
end;

procedure DescribeTree(Writer: TReportWriter; const Items: array of TUsbItem; Count: Integer);

  function DriversOf(constref Device: TAbiUsbDevice): string;
  var
    Index: Integer;
  begin
    Result := '';
    for Index := 0 to Integer(Device.InterfaceCount) - 1 do
    begin
      if Index >= UsbReportInterfaces then
        Break;
      if Result <> '' then
        Result := Result + ', ';
      Result := Result + Format('if%d: ', [Device.InterfaceNumbers[Index]]);
      if Device.InterfaceDrivers[Index][0] = #0 then
        Result := Result + 'no driver'
      else
        Result := Result + Text(Device.InterfaceDrivers[Index]);
    end;
  end;

  procedure Show(Index: Integer; Depth: Integer);
  var
    Child: Integer;
    Device: TAbiUsbDevice;
  begin
    Device := Items[Index].Device;
    Writer.Line(Format('%s%s  %.4x:%.4x  class %.2x  %s  hub ports %d  [%s]', [StringOfChar(' ', 4 + Depth * 2),
      Text(Device.Location), Device.DeviceDescriptor[8] or (Word(Device.DeviceDescriptor[9]) shl 8),
      Device.DeviceDescriptor[10] or (Word(Device.DeviceDescriptor[11]) shl 8), Device.DeviceDescriptor[4],
      SpeedText(Device.Speed), Device.HubPortCount, DriversOf(Device)]));
    if Depth > 8 then
      Exit;
    for Child := 0 to Count - 1 do
      if (Items[Child].Device.Controller = Device.Controller) and (Items[Child].Device.ParentSlot = Device.SlotId) and
         (Items[Child].Device.Depth > 0) then
        Show(Child, Depth + 1);
  end;

var
  Index: Integer;
  Controller: LongWord;
  Seen: array of LongWord;
  Known: Boolean;
  Earlier: Integer;
begin
  Writer.Line('  Tree (controller, root ports, hubs and their ports; each device''s ids, class, speed, drivers):');
  Seen := nil;
  for Index := 0 to Count - 1 do
  begin
    Controller := Items[Index].Device.Controller;
    Known := False;
    for Earlier := 0 to High(Seen) do
      if Seen[Earlier] = Controller then
        Known := True;
    if Known then
      Continue;
    SetLength(Seen, Length(Seen) + 1);
    Seen[High(Seen)] := Controller;
    if Items[Index].Device.ControllerSegment = $FFFF then
      Writer.Line(Format('  Controller %d (not on PCI)', [Controller]))
    else
      Writer.Line(Format('  Controller %d (PCI %.4x:%.2x:%.2x.%d)', [Controller, Items[Index].Device.ControllerSegment,
        Items[Index].Device.ControllerBus, Items[Index].Device.ControllerDevice,
        Items[Index].Device.ControllerFunction]));
    for Earlier := 0 to Count - 1 do
      if (Items[Earlier].Device.Controller = Controller) and (Items[Earlier].Device.Depth = 0) then
        Show(Earlier, 0);
  end;
end;

procedure DescribeUsb(Writer: TReportWriter; InputLines: TStrings);
var
  Items: array of TUsbItem;
  Count: Integer;
  Index: Integer;
  Error: LongInt;
begin
  Writer.Section('USB devices');
  Items := nil;
  SetLength(Items, MaximumDevices);
  Count := 0;
  while Count < MaximumDevices do
  begin
    Error := ReadHardwareRecord(HardwareDataUsbDevice, Count, Items[Count].Device, SizeOf(TAbiUsbDevice));
    if Error <> ErrorNone then
    begin
      if Error <> ErrorNotFound then
        Writer.NoteProblem('USB devices: error ' + IntToStr(Error));
      Break;
    end;
    if ReadHardwareBytes(HardwareDataUsbConfiguration, Count, Items[Count].Configuration) <> ErrorNone then
      Items[Count].Configuration := nil;
    Inc(Count);
  end;
  if Count = 0 then
  begin
    Writer.Line('  (none: no USB device was set up)');
    Exit;
  end;
  DescribeTree(Writer, Items, Count);
  Writer.Line('');
  Writer.Line('  Descriptors (usb/usb-PLACE.txt as lsusb -v, usb/usb-PLACE.bin as sent):');
  for Index := 0 to Count - 1 do
  begin
    Writer.Line(Format('    %s -> usb/usb-%s.txt', [Text(Items[Index].Device.Location), PlaceOf(Items[Index].Device)]));
    try
      DescribeDevice(Writer, Index, Items[Index], InputLines);
    except
      on Failure: Exception do
        Writer.NoteProblem(Format('USB %s: %s', [Text(Items[Index].Device.Location), Failure.Message]));
    end;
  end;
end;

end.
