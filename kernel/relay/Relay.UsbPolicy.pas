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
  What a USB interface grant allows (docs/architecture/
  driver-framework-user-mode.md, "Bus grants"): every transfer a driver
  host submits on its bus ring is checked here before the kernel's host
  controller driver sees it.

  - Interrupt and bulk transfers go only to the interface's own
    endpoints, of the right type and direction.
  - Control transfers go to the interface (wIndex its number: class and
    vendor requests, and the standard ones that read: GET_STATUS,
    GET_DESCRIPTOR of its HID and report descriptors), to one of its
    endpoints (GET_STATUS only; a halt is cleared with
    DriverUsbClearHalt, so the kernel's side of the endpoint is reset
    too), or to the device for the standard requests that read
    (GET_STATUS, GET_DESCRIPTOR, GET_CONFIGURATION). Everything that
    changes state shared with other interfaces or with the kernel is
    refused: SET_ADDRESS, SET_CONFIGURATION, SET_FEATURE and
    CLEAR_FEATURE on the device, SET_INTERFACE (the kernel would not
    know the endpoints changed), SET_DESCRIPTOR, requests to "other",
    vendor and class requests to the device - but vendor requests to
    the device when every interface of its configuration is the
    grant's or vendor-specific (GrantUsbVendorDeviceRequests: a serial
    adapter's chip takes its commands at the device, wIndex naming the
    port).
  - A data stage is at most PolicyMaximumTransfer bytes, and its length
    is the setup packet's wLength.

  Streams (U2, docs/architecture/driver-framework-user-mode-u2.md): a
  grant may cover the interfaces of a whole function (a camera's video
  control and streaming interfaces: TUsbGrantedInterfaces). Control
  transfers to any of them are allowed as to the grant's own, class
  requests to the endpoints of any of their settings too (an audio
  endpoint's sampling rate); alternate settings are selected only for
  them (CheckUsbSetInterface; the setting must exist), never by a
  SET_INTERFACE control transfer, which the kernel would not see; and
  isochronous packets must lie in the stream pool, an IN one within one
  page, none longer than the endpoint moves a service interval
  (CheckUsbIsochronousPacket).

  Plain Pascal (the driver ring host test checks it).
}
unit Relay.UsbPolicy;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

const
  { The most one transfer moves at protocol 1.1 (one pool page). }
  PolicyMaximumTransfer = 4096;

type
  TUsbSetupFields = record
    RequestType: Byte;
    Request: Byte;
    Value: Word;
    Index: Word;
    Length: Word;
  end;

type
  { The interfaces a grant covers: its own first, then those it claimed
    (each with how many settings it has), and every endpoint of any of
    their settings (bit N: OUT endpoint N, bit 16 + N: IN endpoint N). }
  TUsbGrantedInterfaces = record
    Count: Integer;
    Numbers: array[0..7] of Byte;
    SettingCounts: array[0..7] of Byte;
    Endpoints: LongWord;
  end;

function DecodeUsbSetup(Setup: QWord): TUsbSetupFields;
{ The bit of endpoint Address in TUsbGrantedInterfaces.Endpoints. }
function GrantedEndpointBit(Address: Byte): LongWord;
{ CheckUsbControl for a grant covering Granted's interfaces. }
function CheckUsbControlOfFunction(constref Description: TAbiGrantUsbDescription;
  constref Granted: TUsbGrantedInterfaces; Setup: QWord; BufferLength: LongWord): LongInt;
{ ErrorNone, or why selecting Setting of InterfaceNumber is refused. }
function CheckUsbSetInterface(constref Granted: TUsbGrantedInterfaces; InterfaceNumber, Setting: Byte): LongInt;
{ An isochronous packet at Offset (Length bytes) of a stream pool of
  PoolBytes, for an endpoint moving at most IntervalBytes a service
  interval. }
function CheckUsbIsochronousPacket(Offset, Length, PoolBytes, IntervalBytes: LongWord; IsIn: Boolean): LongInt;
{ The bytes an endpoint moves a service interval from its raw
  wMaxPacketSize (high speed: times the transactions in bits 11-12). }
function UsbIntervalBytes(RawMaximumPacket: Word): LongWord;
function EncodeUsbSetup(RequestType, Request: Byte; Value, Index, Length: Word): QWord;
{ ErrorNone, or why the grant of Description's interface refuses the
  control transfer Setup with BufferLength bytes of data. }
function CheckUsbControl(constref Description: TAbiGrantUsbDescription; Setup: QWord;
  BufferLength: LongWord): LongInt;
{ ErrorNone, or why it refuses the transfer Operation (DriverUsb*, not
  control) on Endpoint with Length bytes. }
function CheckUsbTransfer(constref Description: TAbiGrantUsbDescription; Operation: Word; Endpoint: Byte;
  Length: LongWord): LongInt;
{ The interface's endpoint of that address, or -1. }
function FindGrantEndpoint(constref Description: TAbiGrantUsbDescription; Address: Byte): LongInt;

implementation

const
  RecipientMask = $1F;
  RecipientDevice = 0;
  RecipientInterface = 1;
  RecipientEndpoint = 2;
  TypeMask = $60;
  TypeStandard = $00;
  TypeClass = $20;
  TypeVendor = $40;
  DirectionIn = $80;
  RequestGetStatus = 0;
  RequestGetDescriptor = 6;
  RequestGetConfiguration = 8;

function UsbEndpointBitIsValid(Address: Byte): Boolean;
begin
  Result := ((Address and $0F) <> 0) and ((Address and $70) = 0);
end;

function DecodeUsbSetup(Setup: QWord): TUsbSetupFields;
begin
  Result.RequestType := Byte(Setup and $FF);
  Result.Request := Byte((Setup shr 8) and $FF);
  Result.Value := Word((Setup shr 16) and $FFFF);
  Result.Index := Word((Setup shr 32) and $FFFF);
  Result.Length := Word((Setup shr 48) and $FFFF);
end;

function EncodeUsbSetup(RequestType, Request: Byte; Value, Index, Length: Word): QWord;
begin
  Result := QWord(RequestType) or (QWord(Request) shl 8) or (QWord(Value) shl 16) or (QWord(Index) shl 32) or
    (QWord(Length) shl 48);
end;

function FindGrantEndpoint(constref Description: TAbiGrantUsbDescription; Address: Byte): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to LongInt(Description.EndpointCount) - 1 do
    if (Index < GrantUsbMaximumEndpoints) and (Description.Endpoints[Index].Address = Address) then
      Exit(Index);
  Result := -1;
end;

{ A standard request that only reads, with an IN data stage. }
function IsReadingStandard(const Fields: TUsbSetupFields; AllowConfiguration: Boolean): Boolean;
begin
  Result := ((Fields.RequestType and DirectionIn) <> 0) and
    ((Fields.Request = RequestGetStatus) or (Fields.Request = RequestGetDescriptor) or
     (AllowConfiguration and (Fields.Request = RequestGetConfiguration)));
end;

{ Interface Number is the grant's own or one it claimed. }
function InterfaceIsGranted(constref Description: TAbiGrantUsbDescription; Number: Byte): Boolean;
var
  Index: LongInt;
begin
  Result := Number = Description.InterfaceNumber;
  for Index := 0 to LongInt(Description.ClaimedCount) - 1 do
    if (Index <= High(Description.Claimed)) and (Description.Claimed[Index] = Number) then
      Result := True;
end;

{ The printer class's GET_DEVICE_ID names the interface in wIndex's high
  byte and the alternate setting in its low one (USB printer class 1.1,
  4.2.1). }
function IsPrinterDeviceIdRequest(constref Description: TAbiGrantUsbDescription;
  constref Fields: TUsbSetupFields): Boolean;
begin
  Result := (Description.InterfaceClass = $07) and ((Fields.RequestType and TypeMask) = TypeClass) and
    ((Fields.RequestType and DirectionIn) <> 0) and (Fields.Request = 0) and
    InterfaceIsGranted(Description, Byte(Fields.Index shr 8));
end;

function CheckUsbControl(constref Description: TAbiGrantUsbDescription; Setup: QWord;
  BufferLength: LongWord): LongInt;
var
  Fields: TUsbSetupFields;
  IsStandard: Boolean;
begin
  Fields := DecodeUsbSetup(Setup);
  if (Fields.Length <> BufferLength) or (BufferLength > PolicyMaximumTransfer) then
    Exit(ErrorInvalidArgument);
  IsStandard := (Fields.RequestType and TypeMask) = TypeStandard;
  case Fields.RequestType and RecipientMask of
    RecipientDevice:
      if IsStandard and IsReadingStandard(Fields, True) then
        Result := ErrorNone
      else if ((Fields.RequestType and TypeMask) = TypeVendor) and
              ((Description.GrantFlags and GrantUsbVendorDeviceRequests) <> 0) then
        Result := ErrorNone
      else
        Result := ErrorAccessDenied;
    RecipientInterface:
      if IsPrinterDeviceIdRequest(Description, Fields) then
        Result := ErrorNone
      else if not InterfaceIsGranted(Description, Byte(Fields.Index and $FF)) then
        Result := ErrorAccessDenied
      else if IsStandard and not IsReadingStandard(Fields, False) then
        Result := ErrorAccessDenied
      else
        Result := ErrorNone;
    RecipientEndpoint:
      if FindGrantEndpoint(Description, Byte(Fields.Index and $FF)) < 0 then
        Result := ErrorAccessDenied
      else if not IsStandard or ((Fields.RequestType and DirectionIn) = 0) or
         (Fields.Request <> RequestGetStatus) then
        Result := ErrorAccessDenied
      else
        Result := ErrorNone;
  else
    Result := ErrorAccessDenied;
  end;
end;

function GrantedEndpointBit(Address: Byte): LongWord;
begin
  Result := LongWord(1) shl (Address and $F);
  if (Address and $80) <> 0 then
    Result := Result shl 16;
end;

function GrantedIndex(constref Granted: TUsbGrantedInterfaces; InterfaceNumber: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Granted.Count - 1 do
    if (Index <= High(Granted.Numbers)) and (Granted.Numbers[Index] = InterfaceNumber) then
      Exit(Index);
  Result := -1;
end;

function CheckUsbControlOfFunction(constref Description: TAbiGrantUsbDescription;
  constref Granted: TUsbGrantedInterfaces; Setup: QWord; BufferLength: LongWord): LongInt;
var
  Fields: TUsbSetupFields;
  IsStandard: Boolean;
  Address: Byte;
begin
  Result := CheckUsbControl(Description, Setup, BufferLength);
  if Result <> ErrorAccessDenied then
    Exit;
  Fields := DecodeUsbSetup(Setup);
  IsStandard := (Fields.RequestType and TypeMask) = TypeStandard;
  case Fields.RequestType and RecipientMask of
    RecipientInterface:
      { A claimed interface, as the grant's own. }
      if (GrantedIndex(Granted, Byte(Fields.Index and $FF)) >= 0) and
         (not IsStandard or IsReadingStandard(Fields, False)) then
        Result := ErrorNone;
    RecipientEndpoint:
      begin
        Address := Byte(Fields.Index and $FF);
        if UsbEndpointBitIsValid(Address) and ((Granted.Endpoints and GrantedEndpointBit(Address)) <> 0) and
           (((Fields.RequestType and TypeMask) = TypeClass) or
            (IsStandard and ((Fields.RequestType and DirectionIn) <> 0) and (Fields.Request = RequestGetStatus))) then
          Result := ErrorNone;
      end;
  end;
end;

function CheckUsbSetInterface(constref Granted: TUsbGrantedInterfaces; InterfaceNumber, Setting: Byte): LongInt;
var
  Index: Integer;
begin
  Index := GrantedIndex(Granted, InterfaceNumber);
  if Index < 0 then
    Exit(ErrorAccessDenied);
  if Setting >= Granted.SettingCounts[Index] then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
end;

function UsbIntervalBytes(RawMaximumPacket: Word): LongWord;
begin
  Result := LongWord(RawMaximumPacket and $7FF) * (((RawMaximumPacket shr 11) and 3) + 1);
end;

function CheckUsbIsochronousPacket(Offset, Length, PoolBytes, IntervalBytes: LongWord; IsIn: Boolean): LongInt;
begin
  if (Length = 0) or (Length > IntervalBytes) or (Offset >= PoolBytes) or (Length > PoolBytes - Offset) then
    Exit(ErrorInvalidArgument);
  { An IN packet is one piece of memory; an OUT one may cross a page. }
  if IsIn and ((Offset mod 4096) + Length > 4096) then
    Exit(ErrorInvalidArgument);
  if (Offset mod 4096) + Length > 2 * 4096 then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
end;

function CheckUsbTransfer(constref Description: TAbiGrantUsbDescription; Operation: Word; Endpoint: Byte;
  Length: LongWord): LongInt;
var
  Index: LongInt;
  Kind: Byte;
  IsIn: Boolean;
begin
  Index := FindGrantEndpoint(Description, Endpoint);
  if Index < 0 then
    Exit(ErrorAccessDenied);
  if Length > PolicyMaximumTransfer then
    Exit(ErrorInvalidArgument);
  Kind := Description.Endpoints[Index].Attributes and 3;
  IsIn := (Endpoint and $80) <> 0;
  case Operation of
    DriverUsbInterruptIn:
      if (Kind = GrantUsbEndpointInterrupt) and IsIn then
        Result := ErrorNone
      else
        Result := ErrorInvalidArgument;
    DriverUsbInterruptOut:
      if (Kind = GrantUsbEndpointInterrupt) and not IsIn then
        Result := ErrorNone
      else
        Result := ErrorInvalidArgument;
    DriverUsbBulkIn:
      if (Kind = GrantUsbEndpointBulk) and IsIn then
        Result := ErrorNone
      else
        Result := ErrorInvalidArgument;
    DriverUsbBulkOut:
      if (Kind = GrantUsbEndpointBulk) and not IsIn then
        Result := ErrorNone
      else
        Result := ErrorInvalidArgument;
    DriverUsbClearHalt:
      Result := ErrorNone;
  else
    Result := ErrorUnsupported;
  end;
end;

end.
