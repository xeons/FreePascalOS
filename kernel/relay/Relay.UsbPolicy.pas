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
    vendor and class requests to the device.
  - A data stage is at most PolicyMaximumTransfer bytes, and its length
    is the setup packet's wLength.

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

function DecodeUsbSetup(Setup: QWord): TUsbSetupFields;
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
  DirectionIn = $80;
  RequestGetStatus = 0;
  RequestGetDescriptor = 6;
  RequestGetConfiguration = 8;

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
      else
        Result := ErrorAccessDenied;
    RecipientInterface:
      if (Fields.Index and $FF) <> Description.InterfaceNumber then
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
