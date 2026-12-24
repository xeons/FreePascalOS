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
  lsusb - the USB devices, their interfaces and what drives each

  lsusb                  every device: its place, vendor:product, speed
                         and class, then each interface with its class
                         and its driver (a kernel driver, a user-mode
                         driver, a program that has it open, or none)
  lsusb -v               with the descriptors: the device's, then the
                         configuration's interfaces and endpoints
  lsusb -d VID:PID       only that device (VID: alone, any product)
  lsusb -s PLACE         only the device at PLACE ("1-2.4")
  lsusb access PLACE N   asks the driver service for interface N of the
                         device at PLACE for this process, and opens it
                         (what a libusb program's open does), then
                         closes it: says whether this user may have it

  Reads /dev/usb (ControlUsbRawList, ControlUsbRawReadDescriptors;
  Sys.UsbAccess). Exit status 0, 1 on an error.
}
program lsusb;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.UsbAccess;

const
  DescriptorInterface = 4;
  DescriptorEndpoint = 5;
  DescriptorConfiguration = 2;

var
  Verbose: Boolean = False;
  WantVendor: LongInt = -1;
  WantProduct: LongInt = -1;
  WantPlace: string = '';

function Hex2(Value: Byte): string;
begin
  Result := LowerCase(IntToHex(Value, 2));
end;

function Hex4(Value: Word): string;
begin
  Result := LowerCase(IntToHex(Value, 4));
end;

function WordAt(const Data: TBytes; Offset: Integer): Word;
begin
  Result := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
end;

function EndpointKind(Attributes: Byte): string;
begin
  case Attributes and 3 of
    0: Result := 'control';
    1: Result := 'isochronous';
    2: Result := 'bulk';
  else
    Result := 'interrupt';
  end;
end;

procedure ShowDescriptors(const Device: TUsbDeviceSummary);
var
  DeviceDescriptor: TBytes;
  Configuration: TBytes;
  Status: LongInt;
  Offset: Integer;
  Length: Integer;
  Kind: Byte;
begin
  Status := ReadUsbDescriptors(Device.Location, DeviceDescriptor, Configuration);
  if Status <> ErrorNone then
  begin
    WriteLn('    (descriptors not read: error ', Status, ')');
    Exit;
  end;
  WriteLn('    device descriptor: USB ', Hex2(DeviceDescriptor[3]), '.', Hex2(DeviceDescriptor[2]),
    ', class ', Hex2(DeviceDescriptor[4]), '/', Hex2(DeviceDescriptor[5]), '/', Hex2(DeviceDescriptor[6]),
    ', control packets of ', DeviceDescriptor[7], ' bytes, release ', Hex4(WordAt(DeviceDescriptor, 12)),
    ', strings ', DeviceDescriptor[14], '/', DeviceDescriptor[15], '/', DeviceDescriptor[16],
    ', configurations ', DeviceDescriptor[17]);
  Offset := 0;
  while Offset + 2 <= System.Length(Configuration) do
  begin
    Length := Configuration[Offset];
    Kind := Configuration[Offset + 1];
    if (Length < 2) or (Offset + Length > System.Length(Configuration)) then
      Break;
    if (Kind = DescriptorConfiguration) and (Length >= 9) then
      WriteLn('    configuration ', Configuration[Offset + 5], ': ', WordAt(Configuration, Offset + 2),
        ' bytes, ', Configuration[Offset + 4], ' interfaces, attributes ', Hex2(Configuration[Offset + 7]),
        ', at most ', Configuration[Offset + 8] * 2, ' mA')
    else if (Kind = DescriptorInterface) and (Length >= 9) then
      WriteLn('      interface ', Configuration[Offset + 2], ' setting ', Configuration[Offset + 3], ': class ',
        Hex2(Configuration[Offset + 5]), '/', Hex2(Configuration[Offset + 6]), '/', Hex2(Configuration[Offset + 7]),
        ' (', UsbClassText(Configuration[Offset + 5]), '), ', Configuration[Offset + 4], ' endpoints')
    else if (Kind = DescriptorEndpoint) and (Length >= 7) then
      WriteLn('        endpoint ', Hex2(Configuration[Offset + 2]), ' ', EndpointKind(Configuration[Offset + 3]),
        ' ', BoolToStr((Configuration[Offset + 2] and $80) <> 0, 'in', 'out'), ', packets of ',
        WordAt(Configuration, Offset + 4) and $7FF, ' bytes, interval ', Configuration[Offset + 6]);
    Inc(Offset, Length);
  end;
end;

procedure ShowDevice(const Device: TUsbDeviceSummary);
var
  Index: Integer;
  Item: TUsbInterfaceSummary;
begin
  WriteLn(Device.Location, '  ID ', Hex4(Device.Vendor), ':', Hex4(Device.Product), '  ',
    UsbSpeedText(Device.Speed), ' speed  class ', Hex2(Device.DeviceClass), ' (', UsbClassText(Device.DeviceClass),
    ')  configuration ', Device.ConfigurationValue);
  for Index := 0 to High(Device.Interfaces) do
  begin
    Item := Device.Interfaces[Index];
    WriteLn('  ', Device.Location, ':', Device.ConfigurationValue, '.', Item.Number, '  ',
      Hex2(Item.InterfaceClass), '/', Hex2(Item.InterfaceSubclass), '/', Hex2(Item.InterfaceProtocol), ' ',
      UsbClassText(Item.InterfaceClass), ', ', Item.EndpointCount, ' endpoints  ', UsbBoundText(Item));
  end;
  if Verbose then
    ShowDescriptors(Device);
end;

function Wanted(const Device: TUsbDeviceSummary): Boolean;
begin
  Result := ((WantVendor < 0) or (Device.Vendor = WantVendor)) and
    ((WantProduct < 0) or (Device.Product = WantProduct)) and
    ((WantPlace = '') or (Device.Location = WantPlace));
end;

function ParseFilter(const Text: string): Boolean;
var
  Colon: Integer;
  Value: LongInt;
begin
  Colon := Pos(':', Text);
  if Colon = 0 then
    Exit(False);
  if not TryStrToInt('$' + Copy(Text, 1, Colon - 1), Value) then
    Exit(False);
  WantVendor := Value;
  if Colon < System.Length(Text) then
  begin
    if not TryStrToInt('$' + Copy(Text, Colon + 1, MaxInt), Value) then
      Exit(False);
    WantProduct := Value;
  end;
  Result := True;
end;

function TryAccess(const Place, NumberText: string): Integer;
var
  Number: LongInt;
  Status: LongInt;
  Handle: Int64;
begin
  if not TryStrToInt(NumberText, Number) or (Number < 0) or (Number > 255) then
  begin
    WriteLn(StdErr, 'lsusb: not an interface number: ', NumberText);
    Exit(1);
  end;
  Handle := OpenUsbInterface(Place, Number);
  if Handle = -ErrorAccessDenied then
  begin
    Status := AskUsbAccess(Place, Number);
    if Status <> ErrorNone then
    begin
      WriteLn('lsusb: the driver service did not authorize ', Place, ' interface ', Number, ': error ', Status);
      Exit(1);
    end;
    WriteLn('authorized by the driver service');
    Handle := OpenUsbInterface(Place, Number);
  end;
  if Handle < 0 then
  begin
    WriteLn('lsusb: ', Place, ' interface ', Number, ' not opened: error ', -Handle);
    Exit(1);
  end;
  WriteLn('opened ', Place, ' interface ', Number, ' (grant handle ', Handle, ')');
  CloseHandle(Handle);
  Result := 0;
end;

var
  Devices: TUsbDeviceArray;
  Error: LongInt;
  Index: Integer;
  Argument: Integer;
begin
  if (ParamCount >= 1) and (ParamStr(1) = 'access') then
  begin
    if ParamCount <> 3 then
    begin
      WriteLn(StdErr, 'usage: lsusb access PLACE INTERFACE');
      Halt(1);
    end;
    Halt(TryAccess(ParamStr(2), ParamStr(3)));
  end;
  Argument := 1;
  while Argument <= ParamCount do
  begin
    if ParamStr(Argument) = '-v' then
      Verbose := True
    else if (ParamStr(Argument) = '-d') and (Argument < ParamCount) then
    begin
      Inc(Argument);
      if not ParseFilter(ParamStr(Argument)) then
      begin
        WriteLn(StdErr, 'lsusb: -d takes VID:PID in hexadecimal');
        Halt(1);
      end;
    end
    else if (ParamStr(Argument) = '-s') and (Argument < ParamCount) then
    begin
      Inc(Argument);
      WantPlace := ParamStr(Argument);
    end
    else
    begin
      WriteLn(StdErr, 'usage: lsusb [-v] [-d VID:[PID]] [-s PLACE] | lsusb access PLACE INTERFACE');
      Halt(1);
    end;
    Inc(Argument);
  end;
  Devices := ListUsbDevices(Error);
  if Error <> ErrorNone then
  begin
    WriteLn(StdErr, 'lsusb: cannot read /dev/usb: error ', Error);
    Halt(1);
  end;
  if Length(Devices) = 0 then
    WriteLn('no USB devices');
  for Index := 0 to High(Devices) do
    if Wanted(Devices[Index]) then
      ShowDevice(Devices[Index]);
end.
