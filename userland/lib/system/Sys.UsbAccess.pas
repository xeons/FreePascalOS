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
  Raw USB access as programs use it (/dev/usb, ControlUsbRaw*;
  docs/architecture/driver-framework-user-mode-u3.md, "Raw access"):
  the devices with their interfaces and what drives each, a device's
  descriptors, and opening an interface no driver has, which gives the
  program a USB interface grant (the calls and bus ring a driver host
  uses: libdriver's TGrantUsbBus, or libusb's back end).

  Root opens any such interface. Another program first asks the driver
  service (port "usbaccess", AskUsbAccess), which authorizes its process
  if the rules in /etc/drivers/usb-access let one of its groups have
  the device; then it opens it.
}
unit Sys.UsbAccess;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

const
  UsbAccessPortName = 'usbaccess';
  UsbDevicePath = '/dev/usb';
  UsbAccessAskTimeout = 5000;

type
  TUsbInterfaceSummary = record
    Number: Byte;
    InterfaceClass: Byte;
    InterfaceSubclass: Byte;
    InterfaceProtocol: Byte;
    EndpointCount: Byte;
    { UsbRaw* (unbound, a kernel driver, a user-mode driver, a program). }
    Bound: Byte;
    { The driver's name, or the program's process id. }
    Driver: string;
  end;

  TUsbDeviceSummary = record
    Vendor: Word;
    Product: Word;
    Release: Word;
    DeviceClass: Byte;
    DeviceSubclass: Byte;
    DeviceProtocol: Byte;
    Speed: Byte;
    ConfigurationValue: Byte;
    NodeId: QWord;
    { "1-2.4". }
    Location: string;
    Interfaces: array of TUsbInterfaceSummary;
  end;
  TUsbDeviceArray = array of TUsbDeviceSummary;

  { The message of port "usbaccess": a program asks for an interface. }
  TUsbAccessRequest = record
    Size: LongWord;
    InterfaceNumber: LongWord;
    Location: array[0..31] of Char;
  end;
  TUsbAccessReply = record
    Size: LongWord;
    Status: LongInt;
  end;

{ Every USB device; an Abi error in Error (no /dev/usb). }
function ListUsbDevices(out Error: LongInt): TUsbDeviceArray;
{ The device descriptor (18 bytes) and the configuration descriptor. }
function ReadUsbDescriptors(const Location: string; out DeviceDescriptor, Configuration: TBytes): LongInt;
{ A grant for the interface (its handle), or minus an Abi error:
  ErrorBusy (a driver has it), ErrorAccessDenied (not authorized, or a
  class the system drives), ErrorNotFound. }
function OpenUsbInterface(const Location: string; InterfaceNumber: Byte): Int64;
{ Asks the driver service to authorize this process for the interface;
  an Abi error (ErrorAccessDenied: no rule lets the user have it). }
function AskUsbAccess(const Location: string; InterfaceNumber: Byte): LongInt;
{ Root (the driver service): process ProcessId may open the interface. }
function AuthorizeUsbInterface(const Location: string; InterfaceNumber: Byte; ProcessId: QWord): LongInt;

{ "low", "full", "high", "super", "super plus". }
function UsbSpeedText(Speed: Byte): string;
{ The class's name (USB-IF's base class codes). }
function UsbClassText(ClassCode: Byte): string;
function UsbBoundText(constref Item: TUsbInterfaceSummary): string;

implementation

uses
  Sys.Errors,
  Sys.Kernel,
  Sys.Objects;

function OpenUsbDevice: Int64;
begin
  Result := KernelOpen(UsbDevicePath, OpenRead);
end;

function Control(Handle: Int64; Code: QWord; Data: Pointer; Size: QWord): Int64;
begin
  Result := KernelControlHandleWithData(Handle, Code, Data, Size, ControlDataIn or ControlDataOut);
end;

function FixedText(Text: PChar; Capacity: Integer): string;
var
  Length: Integer;
begin
  Length := 0;
  while (Length < Capacity) and (Text[Length] <> #0) do
    Inc(Length);
  SetString(Result, Text, Length);
end;

procedure PutText(const Text: string; Destination: PChar; Capacity: Integer);
var
  Length: Integer;
begin
  FillChar(Destination^, Capacity, 0);
  Length := System.Length(Text);
  if Length > Capacity - 1 then
    Length := Capacity - 1;
  if Length > 0 then
    Move(Text[1], Destination^, Length);
end;

function ListUsbDevices(out Error: LongInt): TUsbDeviceArray;
var
  Handle: Int64;
  List: ^TAbiUsbRawList;
  Answer: Int64;
  Index: Integer;
  Item: Integer;
  Raw: ^TAbiUsbRawDevice;
begin
  Result := nil;
  Handle := OpenUsbDevice;
  if Handle < 0 then
  begin
    Error := ErrorCodeOf(Handle);
    Exit;
  end;
  New(List);
  try
    FillChar(List^, SizeOf(List^), 0);
    Answer := Control(Handle, ControlUsbRawList, List, SizeOf(List^));
    if Answer < 0 then
    begin
      Error := ErrorCodeOf(Answer);
      Exit;
    end;
    Error := ErrorNone;
    SetLength(Result, List^.Count);
    for Index := 0 to Integer(List^.Count) - 1 do
    begin
      Raw := @List^.Devices[Index];
      Result[Index].Vendor := Raw^.Vendor;
      Result[Index].Product := Raw^.Product;
      Result[Index].Release := Raw^.Release;
      Result[Index].DeviceClass := Raw^.DeviceClass;
      Result[Index].DeviceSubclass := Raw^.DeviceSubclass;
      Result[Index].DeviceProtocol := Raw^.DeviceProtocol;
      Result[Index].Speed := Raw^.Speed;
      Result[Index].ConfigurationValue := Raw^.ConfigurationValue;
      Result[Index].NodeId := Raw^.NodeId;
      Result[Index].Location := FixedText(@Raw^.Location[0], SizeOf(Raw^.Location));
      SetLength(Result[Index].Interfaces, Raw^.InterfaceCount);
      for Item := 0 to Integer(Raw^.InterfaceCount) - 1 do
      begin
        Result[Index].Interfaces[Item].Number := Raw^.Interfaces[Item].Number;
        Result[Index].Interfaces[Item].InterfaceClass := Raw^.Interfaces[Item].InterfaceClass;
        Result[Index].Interfaces[Item].InterfaceSubclass := Raw^.Interfaces[Item].InterfaceSubclass;
        Result[Index].Interfaces[Item].InterfaceProtocol := Raw^.Interfaces[Item].InterfaceProtocol;
        Result[Index].Interfaces[Item].EndpointCount := Raw^.Interfaces[Item].EndpointCount;
        Result[Index].Interfaces[Item].Bound := Raw^.Interfaces[Item].Bound;
        Result[Index].Interfaces[Item].Driver := FixedText(@Raw^.Interfaces[Item].Driver[0],
          SizeOf(Raw^.Interfaces[Item].Driver));
      end;
    end;
  finally
    Dispose(List);
    CloseHandle(Handle);
  end;
end;

function ReadUsbDescriptors(const Location: string; out DeviceDescriptor, Configuration: TBytes): LongInt;
var
  Handle: Int64;
  Buffer: TBytes;
  Piece: PAbiUsbRawDescriptorPiece;
  Answer: Int64;
  Offset: LongWord;
begin
  DeviceDescriptor := nil;
  Configuration := nil;
  Handle := OpenUsbDevice;
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  try
    SetLength(Buffer, SizeOf(TAbiUsbRawDescriptorPiece) + GrantUsbConfigurationPieceBytes);
    Piece := @Buffer[0];
    Offset := 0;
    repeat
      FillChar(Buffer[0], Length(Buffer), 0);
      Piece^.Size := SizeOf(TAbiUsbRawDescriptorPiece);
      Piece^.Offset := Offset;
      PutText(Location, @Piece^.Location[0], SizeOf(Piece^.Location));
      Answer := Control(Handle, ControlUsbRawReadDescriptors, Piece, Length(Buffer));
      if Answer < 0 then
        Exit(ErrorCodeOf(Answer));
      if DeviceDescriptor = nil then
      begin
        SetLength(DeviceDescriptor, SizeOf(Piece^.DeviceDescriptor));
        Move(Piece^.DeviceDescriptor[0], DeviceDescriptor[0], SizeOf(Piece^.DeviceDescriptor));
        SetLength(Configuration, Piece^.TotalLength);
      end;
      if (Piece^.TotalLength <> LongWord(Length(Configuration))) or (Piece^.Length > Piece^.TotalLength - Offset) then
        Exit(ErrorInvalidArgument);
      if Piece^.Length > 0 then
        Move(Buffer[SizeOf(TAbiUsbRawDescriptorPiece)], Configuration[Offset], Piece^.Length);
      Inc(Offset, Piece^.Length);
    until (Piece^.Length = 0) or (Offset >= Piece^.TotalLength);
    if Offset <> LongWord(Length(Configuration)) then
      Exit(ErrorIo);
    Result := ErrorNone;
  finally
    CloseHandle(Handle);
  end;
end;

function RawOpen(Code: QWord; const Location: string; InterfaceNumber: Byte; ProcessId: QWord): Int64;
var
  Handle: Int64;
  Request: TAbiUsbRawOpen;
begin
  Handle := OpenUsbDevice;
  if Handle < 0 then
    Exit(Handle);
  Request := Default(TAbiUsbRawOpen);
  Request.Size := SizeOf(Request);
  Request.InterfaceNumber := InterfaceNumber;
  Request.ProcessId := ProcessId;
  PutText(Location, @Request.Location[0], SizeOf(Request.Location));
  Result := Control(Handle, Code, @Request, SizeOf(Request));
  CloseHandle(Handle);
end;

function OpenUsbInterface(const Location: string; InterfaceNumber: Byte): Int64;
begin
  Result := RawOpen(ControlUsbRawOpen, Location, InterfaceNumber, 0);
end;

function AuthorizeUsbInterface(const Location: string; InterfaceNumber: Byte; ProcessId: QWord): LongInt;
var
  Answer: Int64;
begin
  Answer := RawOpen(ControlUsbRawAuthorize, Location, InterfaceNumber, ProcessId);
  if Answer < 0 then
    Result := ErrorCodeOf(Answer)
  else
    Result := ErrorNone;
end;

function AskUsbAccess(const Location: string; InterfaceNumber: Byte): LongInt;
var
  Channel: Int64;
  Request: TUsbAccessRequest;
  Reply: TUsbAccessReply;
  Length: QWord;
begin
  Channel := ConnectPort(UsbAccessPortName);
  if Channel < 0 then
    Exit(ErrorCodeOf(Channel));
  Request := Default(TUsbAccessRequest);
  Request.Size := SizeOf(Request);
  Request.InterfaceNumber := InterfaceNumber;
  PutText(Location, @Request.Location[0], SizeOf(Request.Location));
  Reply := Default(TUsbAccessReply);
  Result := CallChannel(Channel, @Request, SizeOf(Request), @Reply, SizeOf(Reply), Length, UsbAccessAskTimeout);
  CloseHandle(Channel);
  if Result <> ErrorNone then
    Exit;
  if Length < SizeOf(Reply) then
    Exit(ErrorIo);
  Result := Reply.Status;
end;

function UsbSpeedText(Speed: Byte): string;
begin
  case Speed of
    1: Result := 'full';
    2: Result := 'low';
    3: Result := 'high';
    4: Result := 'super';
    5: Result := 'super plus';
  else
    Result := 'unknown';
  end;
end;

function UsbClassText(ClassCode: Byte): string;
begin
  case ClassCode of
    $00: Result := 'per interface';
    $01: Result := 'audio';
    $02: Result := 'communications';
    $03: Result := 'HID';
    $05: Result := 'physical';
    $06: Result := 'image';
    $07: Result := 'printer';
    $08: Result := 'mass storage';
    $09: Result := 'hub';
    $0A: Result := 'CDC data';
    $0B: Result := 'smart card';
    $0D: Result := 'content security';
    $0E: Result := 'video';
    $0F: Result := 'personal healthcare';
    $10: Result := 'audio/video';
    $11: Result := 'billboard';
    $12: Result := 'USB Type-C bridge';
    $DC: Result := 'diagnostic';
    $E0: Result := 'wireless controller';
    $EF: Result := 'miscellaneous';
    $FE: Result := 'application specific';
    $FF: Result := 'vendor specific';
  else
    Result := 'unknown';
  end;
end;

function UsbBoundText(constref Item: TUsbInterfaceSummary): string;
begin
  case Item.Bound of
    UsbRawKernelDriver: Result := Item.Driver;
    UsbRawUserModeDriver: Result := Item.Driver + ' (user mode)';
    UsbRawProgram: Result := 'opened by process ' + Item.Driver;
  else
    Result := '-';
  end;
end;

end.
