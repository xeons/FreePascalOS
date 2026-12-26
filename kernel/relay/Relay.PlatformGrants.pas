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
  The grant calls of an I2C device's and a HID collection's grant (U4,
  ControlGrant* 1180-1189, 1194 and 1195) besides the ring and the interrupts: the
  records are copied in and out here and checked for size; what they
  reach is the relay's TRelayPlatformAccess (Relay.I2cDevices,
  Relay.HidCollections), whose routines keep to the grant's policy
  (only the device's own lines and methods). Relay.Grants calls these,
  and traces and logs what they refuse.
}
unit Relay.PlatformGrants;

{$mode objfpc}
{$pointermath on}

interface

uses
  Relay.Types;

{ The call Code of Relay's grant: Information, or minus an Abi error.
  Handled False: Code is none of these calls. }
function ControlPlatformGrant(Relay: PRelay; Code: QWord; Data: Pointer; DataBytes: QWord;
  out Handled: Boolean): Int64;

implementation

uses
  Abi.SystemCalls,
  PendingDriversAbi,
  Runtime.Memory,
  Relay.Trace;

function Traced(Relay: PRelay; Code: QWord; Error: LongInt; Value: Int64): Int64;
begin
  if Error = ErrorNone then
  begin
    AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, LongWord(Code), 0, Value, ErrorNone, 0);
    Result := 0;
  end
  else
  begin
    Inc(Relay^.Refused);
    Result := -Int64(Error);
  end;
end;

function DescribeI2c(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Description: TAbiGrantI2cDescription;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.DescribeI2c) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Description) then
    Exit(-ErrorInvalidArgument);
  FillMemory(@Description, SizeOf(Description), 0);
  Error := Relay^.Platform.DescribeI2c(Relay^.Platform.Context, Description);
  Description.Size := SizeOf(Description);
  if Error = ErrorNone then
    CopyMemory(Data, @Description, SizeOf(Description));
  Result := Traced(Relay, ControlGrantI2cDescribe, Error, Description.Address);
end;

function ClaimI2cAddresses(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Request: TAbiGrantI2cAddresses;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.ClaimI2cAddresses) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Request) then
    Exit(-ErrorInvalidArgument);
  CopyMemory(@Request, Data, SizeOf(Request));
  FillMemory(@Request.Addresses[0], SizeOf(Request.Addresses), 0);
  Error := Relay^.Platform.ClaimI2cAddresses(Relay^.Platform.Context, Request);
  Request.Size := SizeOf(Request);
  if Error = ErrorNone then
    CopyMemory(Data, @Request, SizeOf(Request));
  Result := Traced(Relay, ControlGrantI2cClaimAddresses, Error, Request.Count);
end;

function DescribeGpio(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Description: TAbiGrantGpioDescription;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.DescribeGpio) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Description) then
    Exit(-ErrorInvalidArgument);
  FillMemory(@Description, SizeOf(Description), 0);
  Error := Relay^.Platform.DescribeGpio(Relay^.Platform.Context, Description);
  Description.Size := SizeOf(Description);
  if Error = ErrorNone then
    CopyMemory(Data, @Description, SizeOf(Description));
  Result := Traced(Relay, ControlGrantGpioDescribe, Error, Description.Count);
end;

function AccessGpio(Relay: PRelay; Code: QWord; Data: Pointer; DataBytes: QWord): Int64;
var
  Access: TAbiGrantGpioAccess;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.AccessGpio) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Access) then
    Exit(-ErrorInvalidArgument);
  CopyMemory(@Access, Data, SizeOf(Access));
  Inc(Relay^.GpioCalls);
  Error := Relay^.Platform.AccessGpio(Relay^.Platform.Context, Code, Access);
  Access.Size := SizeOf(Access);
  if Error = ErrorNone then
    CopyMemory(Data, @Access, SizeOf(Access));
  Result := Traced(Relay, Code, Error, Access.Value);
end;

function EvaluateAcpi(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Request: TAbiGrantAcpiEvaluate;
  Argument: array[0..GrantAcpiArgumentMaximum - 1] of Byte;
  Output: PByte;
  Capacity: QWord;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.EvaluateAcpi) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Request) then
    Exit(-ErrorInvalidArgument);
  CopyMemory(@Request, Data, SizeOf(Request));
  if (Request.ArgumentLength > GrantAcpiArgumentMaximum) or
     (SizeOf(Request) + QWord(Request.ArgumentLength) > DataBytes) then
    Exit(-ErrorInvalidArgument);
  if Request.ArgumentLength > 0 then
    CopyMemory(@Argument[0], PByte(Data) + SizeOf(Request), Request.ArgumentLength);
  Capacity := DataBytes - SizeOf(Request);
  if Capacity > GrantAcpiResultMaximum then
    Capacity := GrantAcpiResultMaximum;
  Output := PByte(Data) + SizeOf(Request);
  Error := Relay^.Platform.EvaluateAcpi(Relay^.Platform.Context, Request, @Argument[0], Output, LongWord(Capacity));
  if Error = ErrorAccessDenied then
    Inc(Relay^.AcpiRefused)
  else
    Inc(Relay^.AcpiEvaluations);
  Request.Size := SizeOf(Request);
  if Error = ErrorNone then
    CopyMemory(Data, @Request, SizeOf(Request));
  Result := Traced(Relay, ControlGrantAcpiEvaluate, Error, Request.ResultInteger);
end;

function TakeNotifications(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Notifications: TAbiGrantAcpiNotifications;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.TakeNotifications) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Notifications) then
    Exit(-ErrorInvalidArgument);
  FillMemory(@Notifications, SizeOf(Notifications), 0);
  Error := Relay^.Platform.TakeNotifications(Relay^.Platform.Context, Notifications);
  Notifications.Size := SizeOf(Notifications);
  if Error = ErrorNone then
  begin
    Inc(Relay^.Notifications, Notifications.Count);
    CopyMemory(Data, @Notifications, SizeOf(Notifications));
  end;
  Result := Traced(Relay, ControlGrantAcpiTakeNotifications, Error, Notifications.Count);
end;

function SetPower(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Power: TAbiGrantPower;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.SetPower) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Power) then
    Exit(-ErrorInvalidArgument);
  CopyMemory(@Power, Data, SizeOf(Power));
  if not (Power.State in [GrantPowerD0, GrantPowerD3]) then
    Exit(-ErrorInvalidArgument);
  Error := Relay^.Platform.SetPower(Relay^.Platform.Context, Power.State);
  Result := Traced(Relay, ControlGrantSetPower, Error, Power.State);
end;

function DescribeHid(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Description: TAbiGrantHidDescription;
  Error: LongInt;
begin
  if not Assigned(Relay^.Platform.DescribeHid) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Description) then
    Exit(-ErrorInvalidArgument);
  FillMemory(@Description, SizeOf(Description), 0);
  Error := Relay^.Platform.DescribeHid(Relay^.Platform.Context, Description);
  Description.Size := SizeOf(Description);
  if Error = ErrorNone then
    CopyMemory(Data, @Description, SizeOf(Description));
  Result := Traced(Relay, ControlGrantHidDescribe, Error, Description.DescriptorLength);
end;

{ As ControlGrantUsbReadConfiguration: a piece from Offset. }
function ReadHidDescriptor(Relay: PRelay; Data: Pointer; DataBytes: QWord): Int64;
var
  Piece: TAbiGrantUsbConfigurationPiece;
  Descriptor: PByte;
  Length: LongWord;
  Room: QWord;
begin
  if not Assigned(Relay^.Platform.HidDescriptor) then
    Exit(-ErrorUnsupported);
  if DataBytes < SizeOf(Piece) then
    Exit(-ErrorInvalidArgument);
  CopyMemory(@Piece, Data, SizeOf(Piece));
  if not Relay^.Platform.HidDescriptor(Relay^.Platform.Context, Descriptor, Length) then
    Exit(-ErrorNoDevice);
  if Piece.Offset > Length then
    Exit(-ErrorInvalidArgument);
  Room := DataBytes - SizeOf(Piece);
  if Room > GrantUsbConfigurationPieceBytes then
    Room := GrantUsbConfigurationPieceBytes;
  Piece.Length := Length - Piece.Offset;
  if Piece.Length > Room then
    Piece.Length := LongWord(Room);
  Piece.TotalLength := Length;
  Piece.Size := SizeOf(Piece);
  CopyMemory(Data, @Piece, SizeOf(Piece));
  if Piece.Length > 0 then
    CopyMemory(PByte(Data) + SizeOf(Piece), Descriptor + Piece.Offset, Piece.Length);
  Result := Traced(Relay, ControlGrantHidReadDescriptor, ErrorNone, Piece.Length);
end;

function ControlPlatformGrant(Relay: PRelay; Code: QWord; Data: Pointer; DataBytes: QWord;
  out Handled: Boolean): Int64;
begin
  Handled := True;
  case Code of
    ControlGrantI2cDescribe: Result := DescribeI2c(Relay, Data, DataBytes);
    ControlGrantI2cClaimAddresses: Result := ClaimI2cAddresses(Relay, Data, DataBytes);
    ControlGrantGpioDescribe: Result := DescribeGpio(Relay, Data, DataBytes);
    ControlGrantGpioRead, ControlGrantGpioWrite, ControlGrantGpioDirection:
      Result := AccessGpio(Relay, Code, Data, DataBytes);
    ControlGrantAcpiEvaluate: Result := EvaluateAcpi(Relay, Data, DataBytes);
    ControlGrantAcpiTakeNotifications: Result := TakeNotifications(Relay, Data, DataBytes);
    ControlGrantSetPower: Result := SetPower(Relay, Data, DataBytes);
    ControlGrantHidDescribe: Result := DescribeHid(Relay, Data, DataBytes);
    ControlGrantHidReadDescriptor: Result := ReadHidDescriptor(Relay, Data, DataBytes);
  else
    Handled := False;
    Result := -ErrorUnsupported;
  end;
end;

end.
