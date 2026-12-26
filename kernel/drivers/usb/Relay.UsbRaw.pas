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
  /dev/usb: raw access for programs (ControlUsbRaw*, Abi.Drivers.inc),
  what libusb's back end and lsusb are built on.

  A program lists the USB devices with their interfaces and what drives
  each (ControlUsbRawList), reads a device's descriptors
  (ControlUsbRawReadDescriptors), and opens an interface no driver has
  (ControlUsbRawOpen). The open makes a relay with no driver host
  (PhaseProgram) bound to the interface, and gives the program the
  relay's grant as a new handle: the program then does what a driver
  host does, through the same grant calls and bus ring, under the same
  USB policy (Relay.UsbPolicy). The interface's node is bound to the
  usb-raw driver meanwhile, so no driver takes it. When the program
  closes the handle or ends (the grant's handle count falls to 0), the
  relay's worker takes the relay down, and the node has no driver again.
  When the device goes, the relay goes as a driver's relay does, the
  program's calls fail with ErrorNoDevice, and the ledger is checked.

  Who may open what: root any interface no driver has; another program
  only an interface the driver service authorized for its process
  (ControlUsbRawAuthorize, by the rules in its settings), and never one
  of a class the system drives itself (hubs, storage, HID keyboards and
  pointers, audio, video, networking, wireless). An authorization names
  the interface's node: a device plugged in again is a new node.
}
unit Relay.UsbRaw;

{$mode objfpc}

interface

procedure CreateUsbRawDevice;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Objects.Manager,
  Processes.Handles,
  Processes.Process,
  Processes.Thread,
  Io.Manager,
  Io.Requester,
  Io.TextBuffers,
  Io.DeviceNodes,
  Io.DeviceMatching,
  Io.DeviceManager,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbBus,
  Drivers.UsbInterfaces,
  Relay.Types,
  Relay.Grants,
  Relay.Worker,
  Relay.UsbDevices,
  Debug.Output,
  Relay.Buses;

const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }
  MaximumAuthorizations = 32;
  RawDriverName = 'usb-raw';
  RequestTypeInterfaceOut = $01;
  RequestSetInterface = 11;

  ClassAudio = $01;
  ClassCommunications = $02;
  ClassHid = $03;
  ClassStorage = $08;
  ClassHub = $09;
  ClassVideo = $0E;
  ClassWireless = $E0;
  { CDC subclasses of network adapters: ECM, EEM, NCM (and MBIM). }
  CommunicationsEthernet = $06;
  CommunicationsEem = $0C;
  CommunicationsNcm = $0D;
  CommunicationsMbim = $0E;
  { HID boot protocols: keyboard, mouse. }
  HidBootKeyboard = 1;
  HidBootMouse = 2;

type
  TAuthorization = record
    InUse: Boolean;
    NodeId: QWord;
    ProcessId: QWord;
  end;

var
  RawDriver: TDriverDescription;
  RawMatches: array[0..0] of TDeviceMatch;
  RawDriverRegistered: Boolean;
  Lock: TMutex;
  Authorizations: array[0..MaximumAuthorizations - 1] of TAuthorization;
  NextAuthorization: LongInt;

{ --- Nodes -------------------------------------------------------------------- }

function IsUsbDeviceNode(Node: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.State <> DeviceStateRemoved) and (UsbDeviceOfNode(Node) <> nil) and
    (UsbInterfaceOfNode(Node) = nil);
end;

{ The device node at Location (tree locked). }
function FindUsbDeviceNodeLocked(Location: PChar): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if IsUsbDeviceNode(Node) and TextIsEqual(@Node^.Location[0], Location) then
      Exit(Node);
  end;
  Result := nil;
end;

function InterfaceIndexOfNumber(Device: PUsbDevice; Number: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    if Device^.Interfaces.Interfaces[Index].Number = Number then
      Exit(Index);
  Result := -1;
end;

function IsSystemClass(constref Info: TUsbInterfaceInfo): Boolean;
begin
  case Info.InterfaceClass of
    ClassAudio, ClassStorage, ClassHub, ClassVideo, ClassWireless:
      Result := True;
    ClassHid:
      Result := (Info.Subclass = 1) and (Info.Protocol in [HidBootKeyboard, HidBootMouse]);
    ClassCommunications:
      Result := Info.Subclass in [CommunicationsEthernet, CommunicationsEem, CommunicationsNcm, CommunicationsMbim];
  else
    Result := False;
  end;
end;

{ A node no driver has: none matched, or an administrator unbound it. }
function HasNoDriver(Node: PDeviceNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Driver = nil) and
    ((Node^.State = DeviceStateNoDriver) or (Node^.State = DeviceStateUnbound));
end;

{ --- The list ------------------------------------------------------------------- }

procedure DescribeInterfaceNode(Node: PDeviceNode; constref Info: TUsbInterfaceInfo; var Entry: TAbiUsbRawInterface);
var
  Relay: PRelay;
begin
  Entry.Number := Info.Number;
  Entry.InterfaceClass := Info.InterfaceClass;
  Entry.InterfaceSubclass := Info.Subclass;
  Entry.InterfaceProtocol := Info.Protocol;
  Entry.EndpointCount := Byte(Info.EndpointCount);
  Entry.Bound := UsbRawUnbound;
  if (Node = nil) or (Node^.Driver = nil) then
    Exit;
  if Node^.Driver = @RawDriver then
  begin
    Entry.Bound := UsbRawProgram;
    Relay := RelayOfNode(Node^.Id);
    if Relay <> nil then
      AppendDecimalText(@Entry.Driver[0], SizeOf(Entry.Driver), Relay^.ProgramProcessId);
    Exit;
  end;
  CopyText(@Entry.Driver[0], Node^.Driver^.Name, SizeOf(Entry.Driver));
  if RelayOfNode(Node^.Id) <> nil then
    Entry.Bound := UsbRawUserModeDriver
  else
    Entry.Bound := UsbRawKernelDriver;
end;

procedure DescribeDevice(Node: PDeviceNode; Device: PUsbDevice; var Entry: TAbiUsbRawDevice);
var
  Index: LongInt;
  Count: LongInt;
begin
  Entry.Vendor := Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8);
  Entry.Product := Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8);
  Entry.Release := Device^.DeviceDescriptor[12] or (Word(Device^.DeviceDescriptor[13]) shl 8);
  Entry.DeviceClass := Device^.DeviceDescriptor[4];
  Entry.DeviceSubclass := Device^.DeviceDescriptor[5];
  Entry.DeviceProtocol := Device^.DeviceDescriptor[6];
  Entry.Speed := Byte(Device^.Speed);
  if (Device^.Configuration <> nil) and (Device^.ConfigurationLength > 5) then
    Entry.ConfigurationValue := Device^.Configuration[5];
  Entry.NodeId := Node^.Id;
  CopyText(@Entry.Location[0], @Node^.Location[0], SizeOf(Entry.Location));
  Count := Device^.Interfaces.InterfaceCount;
  if Count > UsbRawMaximumInterfaces then
    Count := UsbRawMaximumInterfaces;
  Entry.InterfaceCount := Byte(Count);
  for Index := 0 to Count - 1 do
    DescribeInterfaceNode(Device^.InterfaceNodes[Index], Device^.Interfaces.Interfaces[Index], Entry.Interfaces[Index]);
end;

function ListDevices(var List: TAbiUsbRawList): LongInt;
var
  Index: LongInt;
  Node: PDeviceNode;
  Device: PUsbDevice;
begin
  FillMemory(@List, SizeOf(List), 0);
  LockDeviceTree;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if not IsUsbDeviceNode(Node) or (List.Count >= UsbRawMaximumDevices) then
      Continue;
    Device := UsbDeviceOfNode(Node);
    DescribeDevice(Node, Device, List.Devices[List.Count]);
    Inc(List.Count);
  end;
  UnlockDeviceTree;
  Result := ErrorNone;
end;

function ReadDescriptors(Piece: PAbiUsbRawDescriptorPiece; Capacity: QWord): LongInt;
var
  Location: array[0..31] of Char;
  Node: PDeviceNode;
  Device: PUsbDevice;
  Offset: LongWord;
  Bytes: LongWord;
  Room: QWord;
begin
  CopyText(@Location[0], @Piece^.Location[0], SizeOf(Location));
  Offset := Piece^.Offset;
  Room := Capacity - SizeOf(TAbiUsbRawDescriptorPiece);
  if Room > GrantUsbConfigurationPieceBytes then
    Room := GrantUsbConfigurationPieceBytes;
  LockDeviceTree;
  Node := FindUsbDeviceNodeLocked(@Location[0]);
  if Node = nil then
  begin
    UnlockDeviceTree;
    Exit(ErrorNotFound);
  end;
  Device := UsbDeviceOfNode(Node);
  CopyMemory(@Piece^.DeviceDescriptor[0], @Device^.DeviceDescriptor[0], SizeOf(Piece^.DeviceDescriptor));
  Piece^.TotalLength := Device^.ConfigurationLength;
  Bytes := 0;
  if (Device^.Configuration <> nil) and (Offset < Device^.ConfigurationLength) then
  begin
    Bytes := Device^.ConfigurationLength - Offset;
    if Bytes > Room then
      Bytes := LongWord(Room);
    CopyMemory(PByte(Piece) + SizeOf(TAbiUsbRawDescriptorPiece), Device^.Configuration + Offset, Bytes);
  end;
  Piece^.Length := Bytes;
  UnlockDeviceTree;
  Result := ErrorNone;
end;

{ --- Authorizations ---------------------------------------------------------- }

{ The interface node Location names (tree locked), nil if none. }
function FindInterfaceNodeLocked(Location: PChar; Number: LongWord; out Device: PUsbDevice;
  out InterfaceIndex: LongInt): PDeviceNode;
var
  DeviceNode: PDeviceNode;
begin
  Result := nil;
  Device := nil;
  InterfaceIndex := -1;
  DeviceNode := FindUsbDeviceNodeLocked(Location);
  if DeviceNode = nil then
    Exit;
  Device := UsbDeviceOfNode(DeviceNode);
  InterfaceIndex := InterfaceIndexOfNumber(Device, Number);
  if InterfaceIndex < 0 then
    Exit;
  Result := Device^.InterfaceNodes[InterfaceIndex];
end;

function Authorize(constref Request: TAbiUsbRawOpen): LongInt;
var
  Location: array[0..31] of Char;
  Node: PDeviceNode;
  Device: PUsbDevice;
  InterfaceIndex: LongInt;
  NodeId: QWord;
begin
  if not RequesterIsAdministrator then
    Exit(ErrorNotPermitted);
  if Request.ProcessId = 0 then
    Exit(ErrorInvalidArgument);
  CopyText(@Location[0], @Request.Location[0], SizeOf(Location));
  LockDeviceTree;
  Node := FindInterfaceNodeLocked(@Location[0], Request.InterfaceNumber, Device, InterfaceIndex);
  NodeId := 0;
  if Node <> nil then
    NodeId := Node^.Id;
  UnlockDeviceTree;
  if NodeId = 0 then
    Exit(ErrorNotFound);
  AcquireMutex(Lock);
  Authorizations[NextAuthorization].InUse := True;
  Authorizations[NextAuthorization].NodeId := NodeId;
  Authorizations[NextAuthorization].ProcessId := Request.ProcessId;
  NextAuthorization := (NextAuthorization + 1) mod MaximumAuthorizations;
  ReleaseMutex(Lock);
  Result := ErrorNone;
end;

function IsAuthorized(NodeId, ProcessId: QWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  AcquireMutex(Lock);
  for Index := 0 to MaximumAuthorizations - 1 do
    if Authorizations[Index].InUse and (Authorizations[Index].NodeId = NodeId) and
       (Authorizations[Index].ProcessId = ProcessId) then
      Result := True;
  ReleaseMutex(Lock);
end;

{ --- Opening ---------------------------------------------------------------- }

function RegisterRawDriver: Boolean;
begin
  AcquireMutex(Lock);
  if not RawDriverRegistered then
  begin
    FillMemory(@RawDriver, SizeOf(RawDriver), 0);
    FillMemory(@RawMatches[0], SizeOf(RawMatches), 0);
    RawDriver.Name := RawDriverName;
    RawDriver.Bus := DeviceBusUsb;
    RawDriver.Matches := @RawMatches[0];
    RawDriver.Service := DeviceServiceIoSystem;
    SetUsbInterfaceDriverStop(RawDriver, @UsbRelayStop, @UsbRelayForget);
    RawDriverRegistered := RegisterLateUsbInterfaceDriver(@RawDriver);
  end;
  Result := RawDriverRegistered;
  ReleaseMutex(Lock);
end;

function OpenInterface(constref Request: TAbiUsbRawOpen; out Handle: Int64): LongInt;
var
  Location: array[0..31] of Char;
  Node: PDeviceNode;
  Device: PUsbDevice;
  InterfaceIndex: LongInt;
  ProcessId: QWord;
  Relay: PRelay;
  Grant: PDeviceGrant;
  Process: PProcess;
  PreviousOwner: TLedgerOwner;
begin
  Handle := -1;
  if not RegisterRawDriver then
    Exit(ErrorUnsupported);
  ProcessId := CurrentProcess^.ProcessId;
  CopyText(@Location[0], @Request.Location[0], SizeOf(Location));
  LockDeviceTree;
  Node := FindInterfaceNodeLocked(@Location[0], Request.InterfaceNumber, Device, InterfaceIndex);
  if Node = nil then
  begin
    UnlockDeviceTree;
    Exit(ErrorNotFound);
  end;
  if not HasNoDriver(Node) then
  begin
    UnlockDeviceTree;
    Exit(ErrorBusy);
  end;
  if not RequesterIsAdministrator and
     (IsSystemClass(Device^.Interfaces.Interfaces[InterfaceIndex]) or not IsAuthorized(Node^.Id, ProcessId)) then
  begin
    UnlockDeviceTree;
    Exit(ErrorAccessDenied);
  end;
  UnlockDeviceTree;
  { The node's resources are the device's: its id is the owner. }
  PreviousOwner := EnterLedgerOwner(TLedgerOwner(Node^.Id));
  Relay := BindUsbInterfaceForProgram(Device, @Device^.Interfaces.Interfaces[InterfaceIndex], RawDriverName,
    ProcessId);
  LeaveLedgerOwner(PreviousOwner);
  if Relay = nil then
    Exit(ErrorOutOfMemory);
  Device^.InterfaceDrivers[InterfaceIndex] := RawDriverName;
  BindClaimedDeviceNode(Node, @RawDriver, 'a program opened it');
  Grant := CreateDeviceGrant(Relay, ProcessId);
  if Grant = nil then
  begin
    Relay^.ProgramClosed := True;
    Relay^.RemovalAsked := True;
    Exit(ErrorOutOfMemory);
  end;
  Grant^.BoundProcessId := ProcessId;
  Process := CurrentProcess;
  AcquireMutex(Process^.Lock);
  Handle := InsertHandle(Process^.Handles, HandleKindDeviceGrant, Grant, 0);
  ReleaseMutex(Process^.Lock);
  if Handle < 0 then
  begin
    DereferenceObject(Grant);
    Relay^.ProgramClosed := True;
    Relay^.RemovalAsked := True;
    Exit(ErrorTooManyHandles);
  end;
  { The relay keeps the creation reference; the worker watches the
    handle count from now on. }
  Relay^.Grant := Grant;
  Result := ErrorNone;
end;

{ The relay's worker, after the program let go. }
procedure ProgramLetGo(Relay: PRelay);
var
  NodeId: QWord;
  Node: PDeviceNode;
  Device: PUsbDevice;
  Index: LongInt;
begin
  NodeId := ReleaseProgramBinding(Relay);
  if NodeId = 0 then
    Exit;
  LockDeviceTree;
  Node := FindDeviceNode(NodeId);
  Device := nil;
  if (Node <> nil) and (Node^.Driver = @RawDriver) then
    Device := UsbDeviceOfNode(Node);
  UnlockDeviceTree;
  if Device = nil then
    Exit;
  { As an interface driver's stop (Drivers.UsbInterfaces): the
    interface's endpoints closed, its pipes stopped (the next program or
    driver opens them afresh), setting 0 put back. }
  UsbAcquirePortLock(Device);
  if not Device^.IsTakenAway then
    for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
      if Device^.InterfaceNodes[Index] = Node then
      begin
        UsbDisableInterface(Device, @Device^.Interfaces.Interfaces[Index]);
        if not Device^.IsGone and (Device^.Interfaces.Interfaces[Index].SettingCount >= 2) then
          UsbControlTransfer(Device, RequestTypeInterfaceOut, RequestSetInterface, 0,
            Device^.Interfaces.Interfaces[Index].Number, nil, 0);
        Device^.InterfaceDrivers[Index] := nil;
      end;
  UsbReleasePortLock(Device);
  ForgetNodeDriver(Node, DeviceStateNoDriver, DeviceStatusNoDriverMatch, 'no driver (a program had it)');
end;

{ --- The device ------------------------------------------------------------- }

function ControlUsb(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Handle: Int64;
begin
  Request.Information := 0;
  case Request.ControlCode of
    ControlUsbRawList:
      if (Request.Buffer <> nil) and (Request.Length = SizeOf(TAbiUsbRawList)) then
        Result := ListDevices(PAbiUsbRawList(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlUsbRawReadDescriptors:
      if (Request.Buffer <> nil) and (Request.Length >= SizeOf(TAbiUsbRawDescriptorPiece)) then
        Result := ReadDescriptors(PAbiUsbRawDescriptorPiece(Request.Buffer), Request.Length)
      else
        Result := ErrorInvalidArgument;
    ControlUsbRawOpen:
      if (Request.Buffer <> nil) and (Request.Length = SizeOf(TAbiUsbRawOpen)) then
      begin
        Result := OpenInterface(PAbiUsbRawOpen(Request.Buffer)^, Handle);
        if Result = ErrorNone then
          Request.Information := Handle;
      end
      else
        Result := ErrorInvalidArgument;
    ControlUsbRawAuthorize:
      if (Request.Buffer <> nil) and (Request.Length = SizeOf(TAbiUsbRawOpen)) then
        Result := Authorize(PAbiUsbRawOpen(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
  else
    Result := ErrorUnsupported;
  end;
end;

function OpenOrClose(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Result := ErrorNone;
end;

procedure CreateUsbRawDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  InitializeMutex(Lock);
  ProgramRelayEnded := @ProgramLetGo;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenOrClose;
  Dispatch[IoFunctionClose] := @OpenOrClose;
  Dispatch[IoFunctionControl] := @ControlUsb;
  Driver := CreateDriver('usbraw', Dispatch);
  if (Driver = nil) or (CreateDevice(Driver, 'usb', DeviceKindCharacter, EveryoneReadWrite, 0) = nil) then
  begin
    DebugBeginMessage;
    DebugWriteTag('relay');
    DebugWriteLine('could not create /dev/usb');
    DebugEndMessage;
  end;
end;

end.
