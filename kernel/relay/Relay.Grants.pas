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
  Device grants: the handle (HandleKindDeviceGrant) through which a
  driver host reaches one device and nothing else.

  The relay makes a grant for the process the driver service said it
  started, and sends it in AddDevice; the grant binds to the process
  that receives it, and only to that one (a grant received by any other
  process is dropped on arrival). It cannot be passed on: sending it in
  a message, passing it to a new process, or a fork's copy are refused
  (Processes.ObjectCalls, Processes.HandlePassing, Processes.Fork).
  Every call checks that the caller is the bound process and that the
  grant was not revoked (the relay revokes it when it fences the
  device): then every call fails with ErrorNoDevice.

  The calls (CallControlHandleWithData, ControlGrant*): Describe, a
  register read or write within a memory resource, and connecting an
  interrupt resource (a new interrupt object in the caller's handle
  table, which the relay keeps a reference to so it can disconnect it).
  A USB interface's grant (DriverBusUsbInterface) describes the
  interface (ControlGrantUsbDescribe) and opens its bus ring
  (ControlGrantUsbOpenRing, Relay.BusRing), through which its transfers
  go. Each is traced; one refused is logged in checking mode.

  An I2C device's or a HID collection's grant (U4) opens its bus ring
  with ControlGrantOpenBusRing; its other calls (ControlGrantI2cDescribe,
  GPIO lines, ACPI methods and power, the HID description and report
  descriptor) are Relay.PlatformGrants'. Its ACPI notifications are an
  interrupt resource of its description, connected like any other
  (ControlGrantAcpiConnectNotify names it without its index).
}
unit Relay.Grants;

{$mode objfpc}

interface

uses
  Relay.Types;

type
  PDeviceGrant = ^TDeviceGrant;
  TDeviceGrant = record
    Relay: PRelay;
    ExpectedProcessId: QWord;
    BoundProcessId: QWord;
    Revoked: Boolean;
  end;

procedure InitializeDeviceGrants;
{ A new grant for the device of Relay, for process ProcessId (one
  reference, the caller's). }
function CreateDeviceGrant(Relay: PRelay; ProcessId: QWord): PDeviceGrant;
procedure RevokeDeviceGrant(Grant: PDeviceGrant);

{ A grant or interrupt object arriving in process ProcessId (a received
  message): binds it, or says False if it belongs to another. Any other
  kind of object: True. }
function BindReceivedHandle(IsGrant, IsInterrupt: Boolean; ObjectBody: Pointer; ProcessId: QWord): Boolean;

{ The calls (ControlGrant*) of the current process: Information out, or
  minus an Abi error. }
function ControlDeviceGrant(Grant: PDeviceGrant; Code: QWord; Data: Pointer; DataBytes: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Objects.Manager,
  Processes.Handles,
  Processes.Process,
  Processes.Thread,
  Kernel.Mutex,
  Relay.Interrupts,
  Relay.BusRing,
  Relay.UsbStreams,
  Relay.CameraClass,
  Relay.PlatformGrants,
  Relay.Trace,
  Debug.Output;

var
  DeviceGrantObjectType: TObjectType;

procedure InitializeDeviceGrants;
begin
  RegisterObjectType(DeviceGrantObjectType, 'DeviceGrant', SizeOf(TDeviceGrant), nil);
end;

function CreateDeviceGrant(Relay: PRelay; ProcessId: QWord): PDeviceGrant;
begin
  Result := PDeviceGrant(CreateObject(DeviceGrantObjectType, nil));
  if Result = nil then
    Exit;
  Result^.Relay := Relay;
  Result^.ExpectedProcessId := ProcessId;
end;

procedure RevokeDeviceGrant(Grant: PDeviceGrant);
begin
  Grant^.Revoked := True;
end;

function BindReceivedHandle(IsGrant, IsInterrupt: Boolean; ObjectBody: Pointer; ProcessId: QWord): Boolean;
var
  Grant: PDeviceGrant;
begin
  if IsInterrupt then
    Exit(PInterruptObject(ObjectBody)^.BoundProcessId = ProcessId);
  if not IsGrant then
    Exit(True);
  Grant := PDeviceGrant(ObjectBody);
  if Grant^.ExpectedProcessId <> ProcessId then
    Exit(False);
  if Grant^.BoundProcessId = 0 then
    Grant^.BoundProcessId := ProcessId;
  Result := Grant^.BoundProcessId = ProcessId;
end;

procedure NoteRefused(Grant: PDeviceGrant; Code: QWord; Error: LongInt);
begin
  { A revoked grant's relay may drive another device by now. }
  if Grant^.Revoked then
    Exit;
  AddTraceEntry(Grant^.Relay^.Trace, RelayTraceGrantCall, LongWord(Code), 0, 0, Error, 0);
  if (Grant^.Relay^.CheckFlags and DriverCheckStrictProtocol) = 0 then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Grant^.Relay^.DriverName[0]);
  DebugWrite(': grant call ');
  DebugWriteDecimal(Code);
  DebugWrite(' refused (error ');
  DebugWriteDecimal(QWord(Error));
  DebugWriteLine(')');
  DebugEndMessage;
end;

function Refuse(Grant: PDeviceGrant; Code: QWord; Error: LongInt): Int64;
begin
  NoteRefused(Grant, Code, Error);
  Result := -Int64(Error);
end;

function Describe(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Description: TAbiGrantDescription;
  Relay: PRelay;
begin
  if DataBytes < SizeOf(Description) then
    Exit(Refuse(Grant, ControlGrantDescribe, ErrorInvalidArgument));
  Relay := Grant^.Relay;
  FillMemory(@Description, SizeOf(Description), 0);
  Relay^.Device.Describe(Relay^.Device.Context, Description);
  Description.Size := SizeOf(Description);
  CopyMemory(Data, @Description, SizeOf(Description));
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantDescribe, 0, 0, ErrorNone, 0);
  Result := 0;
end;

function AccessMemory(Grant: PDeviceGrant; Code: QWord; Data: Pointer; DataBytes: QWord): Int64;
var
  Access: TAbiGrantMemoryAccess;
  Relay: PRelay;
  Error: LongInt;
begin
  if DataBytes < SizeOf(Access) then
    Exit(Refuse(Grant, Code, ErrorInvalidArgument));
  CopyMemory(@Access, Data, SizeOf(Access));
  if not (Access.Width in [1, 2, 4]) or ((Access.Offset mod Access.Width) <> 0) then
    Exit(Refuse(Grant, Code, ErrorInvalidArgument));
  Relay := Grant^.Relay;
  if Code = ControlGrantReadMemory then
    Error := Relay^.Device.ReadRegister(Relay^.Device.Context, Access.Index, Access.Offset, Access.Width,
      Access.Value)
  else
    Error := Relay^.Device.WriteRegister(Relay^.Device.Context, Access.Index, Access.Offset, Access.Width,
      Access.Value);
  if Error <> ErrorNone then
    Exit(Refuse(Grant, Code, Error));
  CopyMemory(Data, @Access, SizeOf(Access));
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, LongWord(Code), Access.Offset, Int64(Access.Value),
    ErrorNone, Access.Width);
  Result := 0;
end;

{ Told by the interrupt objects of deliveries and acknowledges. }
procedure NoteInterrupt(Owner: Pointer; Resource: LongWord; Delivered: Boolean; Count: QWord);
var
  Relay: PRelay;
begin
  Relay := PRelay(Owner);
  if Delivered then
  begin
    Inc(Relay^.Counters.Interrupts, Count);
    AddTraceEntry(Relay^.Trace, RelayTraceInterruptDelivered, Resource, 0, Int64(Count), ErrorNone, 0);
  end
  else
    AddTraceEntry(Relay^.Trace, RelayTraceInterruptAcknowledged, Resource, 0, 0, ErrorNone, 0);
end;

function ConnectResource(Grant: PDeviceGrant; const Request: TAbiGrantInterrupt): Int64; forward;

function ConnectInterrupt(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Request: TAbiGrantInterrupt;
begin
  if DataBytes < SizeOf(Request) then
    Exit(Refuse(Grant, ControlGrantConnectInterrupt, ErrorInvalidArgument));
  CopyMemory(@Request, Data, SizeOf(Request));
  if Request.Flags <> 0 then
    Exit(Refuse(Grant, ControlGrantConnectInterrupt, ErrorInvalidArgument));
  Result := ConnectResource(Grant, Request);
end;

{ The device's ACPI notifications: the resource the platform names. }
function ConnectAcpiNotify(Grant: PDeviceGrant): Int64;
var
  Request: TAbiGrantInterrupt;
  Relay: PRelay;
  Index: LongInt;
begin
  Relay := Grant^.Relay;
  if not Assigned(Relay^.Platform.NotifyResource) then
    Exit(Refuse(Grant, ControlGrantAcpiConnectNotify, ErrorUnsupported));
  Index := Relay^.Platform.NotifyResource(Relay^.Platform.Context);
  if Index < 0 then
    Exit(Refuse(Grant, ControlGrantAcpiConnectNotify, ErrorUnsupported));
  FillMemory(@Request, SizeOf(Request), 0);
  Request.Size := SizeOf(Request);
  Request.Index := LongWord(Index);
  Result := ConnectResource(Grant, Request);
end;

function ConnectResource(Grant: PDeviceGrant; const Request: TAbiGrantInterrupt): Int64;
var
  Relay: PRelay;
  Source: PInterruptSource;
  InterruptObject: PInterruptObject;
  Process: PProcess;
begin
  Relay := Grant^.Relay;
  Source := nil;
  if Request.Index < GrantMaximumResources then
    Source := Relay^.Device.InterruptSource(Relay^.Device.Context, Request.Index);
  if Source = nil then
    Exit(Refuse(Grant, ControlGrantConnectInterrupt, ErrorInvalidArgument));
  if Relay^.Interrupts[Request.Index] <> nil then
    Exit(Refuse(Grant, ControlGrantConnectInterrupt, ErrorBusy));
  InterruptObject := ConnectInterruptObject(Source, Request.Index, Grant^.BoundProcessId, Relay, @NoteInterrupt);
  if InterruptObject = nil then
    Exit(Refuse(Grant, ControlGrantConnectInterrupt, ErrorOutOfMemory));
  InterruptObject^.LoseAt := Relay^.Injection.InterruptLoseAt;
  InterruptObject^.SpuriousAt := Relay^.Injection.InterruptSpuriousAt;
  { The handle takes a reference of its own; the relay keeps the
    creation reference until it disconnects the object. }
  Process := CurrentProcess;
  AcquireMutex(Process^.Lock);
  Result := InsertHandle(Process^.Handles, Processes.Handles.HandleKindInterrupt, InterruptObject, 0);
  ReleaseMutex(Process^.Lock);
  if Result < 0 then
  begin
    DisconnectInterruptObject(InterruptObject);
    DereferenceObject(InterruptObject);
    Exit(Refuse(Grant, ControlGrantConnectInterrupt, ErrorTooManyHandles));
  end;
  Relay^.Interrupts[Request.Index] := InterruptObject;
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantConnectInterrupt, Request.Index, Result,
    ErrorNone, 0);
end;

function DescribeUsb(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Description: TAbiGrantUsbDescription;
  Relay: PRelay;
begin
  Relay := Grant^.Relay;
  if Relay^.BusKind <> DriverBusUsbInterface then
    Exit(Refuse(Grant, ControlGrantUsbDescribe, ErrorUnsupported));
  if DataBytes < SizeOf(Description) then
    Exit(Refuse(Grant, ControlGrantUsbDescribe, ErrorInvalidArgument));
  FillMemory(@Description, SizeOf(Description), 0);
  Relay^.Usb.Describe(Relay^.Usb.Context, Description);
  Description.Size := SizeOf(Description);
  CopyMemory(Data, @Description, SizeOf(Description));
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantUsbDescribe, 0, 0, ErrorNone, 0);
  Result := 0;
end;

{ An I2C or HID grant's bus ring. }
function OpenOtherRing(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Ring: TAbiGrantUsbRing;
  Error: LongInt;
  Relay: PRelay;
begin
  Relay := Grant^.Relay;
  if not (Relay^.BusKind in [DriverBusI2cDevice, DriverBusHidCollection]) then
    Exit(Refuse(Grant, ControlGrantOpenBusRing, ErrorUnsupported));
  if DataBytes < SizeOf(Ring) then
    Exit(Refuse(Grant, ControlGrantOpenBusRing, ErrorInvalidArgument));
  Error := OpenBusRing(Relay, Ring);
  if Error <> ErrorNone then
    Exit(Refuse(Grant, ControlGrantOpenBusRing, Error));
  CopyMemory(Data, @Ring, SizeOf(Ring));
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantOpenBusRing, 0, 0, ErrorNone, 0);
  Result := 0;
end;

function OpenUsbRing(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Ring: TAbiGrantUsbRing;
  Error: LongInt;
  Relay: PRelay;
begin
  Relay := Grant^.Relay;
  if Relay^.BusKind <> DriverBusUsbInterface then
    Exit(Refuse(Grant, ControlGrantUsbOpenRing, ErrorUnsupported));
  if DataBytes < SizeOf(Ring) then
    Exit(Refuse(Grant, ControlGrantUsbOpenRing, ErrorInvalidArgument));
  Error := OpenBusRing(Relay, Ring);
  if Error <> ErrorNone then
    Exit(Refuse(Grant, ControlGrantUsbOpenRing, Error));
  CopyMemory(Data, @Ring, SizeOf(Ring));
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantUsbOpenRing, 0, 0, ErrorNone, 0);
  Result := 0;
end;

function OpenUsbStream(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Request: TAbiGrantUsbStream;
  Error: LongInt;
  Relay: PRelay;
begin
  Relay := Grant^.Relay;
  if Relay^.BusKind <> DriverBusUsbInterface then
    Exit(Refuse(Grant, ControlGrantUsbOpenStream, ErrorUnsupported));
  if DataBytes < SizeOf(Request) then
    Exit(Refuse(Grant, ControlGrantUsbOpenStream, ErrorInvalidArgument));
  CopyMemory(@Request, Data, SizeOf(Request));
  Error := OpenUsbStreamPool(Relay, Request);
  if Error <> ErrorNone then
    Exit(Refuse(Grant, ControlGrantUsbOpenStream, Error));
  Request.Size := SizeOf(Request);
  CopyMemory(Data, @Request, SizeOf(Request));
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantUsbOpenStream, 0, Request.Bytes, ErrorNone, 0);
  Result := 0;
end;

function MapClassPool(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Request: TAbiGrantClassPool;
  Error: LongInt;
  Relay: PRelay;
begin
  Relay := Grant^.Relay;
  if DataBytes < SizeOf(Request) then
    Exit(Refuse(Grant, ControlGrantMapClassPool, ErrorInvalidArgument));
  CopyMemory(@Request, Data, SizeOf(Request));
  Error := MapCameraPool(Relay, Request);
  if Error <> ErrorNone then
    Exit(Refuse(Grant, ControlGrantMapClassPool, Error));
  Request.Size := SizeOf(Request);
  CopyMemory(Data, @Request, SizeOf(Request));
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantMapClassPool, 0, Request.Serial, ErrorNone, 0);
  Result := 0;
end;

{ A piece of the device's configuration descriptor, whole as the bus
  driver read it at enumeration (wTotalLength). }
function ReadUsbConfiguration(Grant: PDeviceGrant; Data: Pointer; DataBytes: QWord): Int64;
var
  Piece: TAbiGrantUsbConfigurationPiece;
  Relay: PRelay;
  Configuration: PByte;
  Length: LongWord;
  Room: QWord;
begin
  Relay := Grant^.Relay;
  if (Relay^.BusKind <> DriverBusUsbInterface) or not Assigned(Relay^.Usb.Configuration) then
    Exit(Refuse(Grant, ControlGrantUsbReadConfiguration, ErrorUnsupported));
  if DataBytes < SizeOf(Piece) then
    Exit(Refuse(Grant, ControlGrantUsbReadConfiguration, ErrorInvalidArgument));
  CopyMemory(@Piece, Data, SizeOf(Piece));
  if not Relay^.Usb.Configuration(Relay^.Usb.Context, Configuration, Length) then
    Exit(Refuse(Grant, ControlGrantUsbReadConfiguration, ErrorNoDevice));
  if Piece.Offset > Length then
    Exit(Refuse(Grant, ControlGrantUsbReadConfiguration, ErrorInvalidArgument));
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
    CopyMemory(PByte(Data) + SizeOf(Piece), Configuration + Piece.Offset, Piece.Length);
  AddTraceEntry(Relay^.Trace, RelayTraceGrantCall, ControlGrantUsbReadConfiguration, Piece.Offset, Piece.Length,
    ErrorNone, 0);
  Result := 0;
end;

function ControlDeviceGrant(Grant: PDeviceGrant; Code: QWord; Data: Pointer; DataBytes: QWord): Int64;
var
  Handled: Boolean;
begin
  if Grant^.BoundProcessId <> CurrentProcess^.ProcessId then
    Exit(Refuse(Grant, Code, ErrorAccessDenied));
  if Grant^.Revoked then
    Exit(Refuse(Grant, Code, ErrorNoDevice));
  case Code of
    ControlGrantDescribe: Result := Describe(Grant, Data, DataBytes);
    ControlGrantConnectInterrupt: Result := ConnectInterrupt(Grant, Data, DataBytes);
    ControlGrantReadMemory, ControlGrantWriteMemory: Result := AccessMemory(Grant, Code, Data, DataBytes);
    ControlGrantUsbDescribe: Result := DescribeUsb(Grant, Data, DataBytes);
    ControlGrantUsbOpenRing: Result := OpenUsbRing(Grant, Data, DataBytes);
    ControlGrantUsbOpenStream: Result := OpenUsbStream(Grant, Data, DataBytes);
    ControlGrantMapClassPool: Result := MapClassPool(Grant, Data, DataBytes);
    ControlGrantUsbReadConfiguration: Result := ReadUsbConfiguration(Grant, Data, DataBytes);
    ControlGrantOpenBusRing: Result := OpenOtherRing(Grant, Data, DataBytes);
    ControlGrantAcpiConnectNotify: Result := ConnectAcpiNotify(Grant);
  else
    begin
      Handled := False;
      if Assigned(Grant^.Relay^.PciGrantCall) then
        Result := Grant^.Relay^.PciGrantCall(Grant^.Relay^.Device.Context, Code, Data, DataBytes,
          Grant^.BoundProcessId, Handled);
      if not Handled then
        Result := ControlPlatformGrant(Grant^.Relay, Code, Data, DataBytes, Handled);
      if Result < 0 then
        NoteRefused(Grant, Code, LongInt(-Result));
    end;
  end;
end;

end.
