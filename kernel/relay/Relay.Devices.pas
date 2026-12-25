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
  Making relays, and the user-mode driver support as a whole.

  InitializeUserModeDrivers registers the object types (grants,
  interrupt objects), the driver index, opens the driver service's port
  and makes /dev/relays. CreateRelay binds a relay to a device: what
  owns the device (the relay test device, a USB interface node bound to
  a user-mode driver: Relay.UsbDevices) passes a TRelaySetup with its
  TRelayedDevice (and for a USB interface its TRelayUsbBackend), the
  driver to run (its name and its package under /lib/drivers), the
  class it publishes and the class device's name; the relay makes the
  class device at once (clients may open it while the driver starts;
  their requests wait) and its worker asks the driver service for a
  host (or first waits for the driver to be installed).

  A relay's record is the kernel's, made once and never freed: a relay
  whose device was removed (PhaseRemoved, its worker ended) is used
  again for the next device, with a new incarnation, so its number and
  record stay good for whoever kept them. What a running relay makes
  for its device (its worker, its rings, its bus thread) is the device
  node's in the resource ledger, and gone when the node is.
}
unit Relay.Devices;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Relay.Types;

type
  TRelaySetup = record
    DriverName: PChar;
    LibraryName: PChar;
    { nil: no named class device (a light, a game controller). }
    DeviceName: PChar;
    Identifier: PChar;
    Device: TRelayedDevice;
    NodeId: QWord;
    BusKind: LongWord;
    Usb: TRelayUsbBackend;
    BusBackend: TRelayBusBackend;
    Platform: TRelayPlatformAccess;
    { A PCI function's grant calls (1.5). }
    PciGrantCall: TRelayPciGrantCall;
    GrantKinds: LongWord;
    ClassKind: LongWord;
    DualMode: Boolean;
    { Waits for the driver service to register the driver. }
    WaitForDriver: Boolean;
    { Not 0: a program's raw access (PhaseProgram), no host started. }
    ProgramProcessId: QWord;
  end;

procedure InitializeUserModeDrivers;
{ The test class device's relay. nil if memory ran out, the name is
  taken or the table is full. }
function CreateRelay(DriverName, LibraryName, DeviceName, Identifier: PChar;
  const Device: TRelayedDevice): PRelay;
function CreateRelayFromSetup(const Setup: TRelaySetup): PRelay;
procedure BlankRelaySetup(out Setup: TRelaySetup);

implementation

uses
  PendingDriversAbi,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Io.Manager,
  Relay.Admin,
  Relay.BusRing,
  Relay.Classes,
  Relay.Grants,
  Relay.Index,
  Relay.Interrupts,
  Relay.Options,
  Relay.Registry,
  Relay.Requests,
  Relay.Service,
  Relay.Trace,
  Relay.Worker,
  Relay.Buses,
  Io.DeviceQueries,
  Debug.Output;

const
  DefaultHostMemoryLimit = 64 * 1024 * 1024;

procedure InitializeUserModeDrivers;
begin
  InitializeDeviceGrants;
  InitializeInterruptObjects;
  InitializeDriverIndex;
  { The USB bus's side (Relay.Buses): the Device Manager's binding
    queries now, /dev/usb with the admin device. }
  if Assigned(RelayUsbBus.InstallBindingQueries) then
    RelayUsbBus.InstallBindingQueries();
  DescribeUserModeBinding := @DescribeRelayBinding;
  StartRelayService;
  CreateRelayAdminDevice;
  if Assigned(RelayUsbBus.CreateRawDevice) then
    RelayUsbBus.CreateRawDevice();
end;

procedure NoDescription(Context: Pointer; var Description: TAbiGrantDescription);
begin
  Description.ResourceCount := 0;
end;

function NoRegister(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Value := 0;
  Result := ErrorInvalidArgument;
end;

function NoRegisterWrite(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  Result := ErrorInvalidArgument;
end;

function NoInterruptSource(Context: Pointer; Index: LongWord): PInterruptSource;
begin
  Result := nil;
end;

procedure NoReset(Context: Pointer);
begin
end;

function NoClassControl(Context: Pointer; Code, Argument: QWord; out Information: Int64): LongInt;
begin
  Information := 0;
  Result := ErrorUnsupported;
end;

procedure BlankRelaySetup(out Setup: TRelaySetup);
begin
  FillMemory(@Setup, SizeOf(Setup), 0);
  Setup.Device.Describe := @NoDescription;
  Setup.Device.ReadRegister := @NoRegister;
  Setup.Device.WriteRegister := @NoRegisterWrite;
  Setup.Device.InterruptSource := @NoInterruptSource;
  Setup.Device.Reset := @NoReset;
  Setup.Device.ClassControl := @NoClassControl;
  Setup.ClassKind := DriverClassTest;
  Setup.BusKind := DriverBusResources;
end;

{ A removed relay's record, claimed (nil if none). }
function ReuseRemovedRelay: PRelay;
var
  Index: LongWord;
  Relay: PRelay;
  PreviousLevel: TPriorityLevel;
begin
  Index := 0;
  while Index < RelayCount do
  begin
    Relay := RelayAt(Index);
    Inc(Index);
    if (Relay = nil) or (Relay^.Phase <> PhaseRemoved) or not Relay^.WorkerEnded then
      Continue;
    PreviousLevel := AcquireSpinLock(Relay^.Lock);
    if Relay^.WorkerEnded then
    begin
      Relay^.WorkerEnded := False;
      ReleaseSpinLock(Relay^.Lock, PreviousLevel);
      Exit(Relay);
    end;
    ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  end;
  Result := nil;
end;

{ Everything of a new relay but what a used record keeps. }
procedure PrepareRecord(Relay: PRelay; const Setup: TRelaySetup);
var
  Id: LongWord;
  Incarnation: LongWord;
  ReceiveBuffer: PByte;
  Bus: Pointer;
  Streams: Pointer;
  ClassState: Pointer;
  ClassPart: Pointer;
  Latency: LongInt;
  LatencyKnown: Boolean;
begin
  Id := Relay^.Id;
  Incarnation := Relay^.Incarnation;
  ReceiveBuffer := Relay^.ReceiveBuffer;
  Bus := Relay^.Bus;
  Streams := Relay^.Streams;
  ClassState := Relay^.ClassState;
  ClassPart := Relay^.ClassPart;
  { A class part is sized for its class: another class's record gets one
    of its own (the old one's registrations were withdrawn with its
    device). }
  if (ClassPart <> nil) and (Relay^.ClassKind <> Setup.ClassKind) then
  begin
    FreeKernelMemory(ClassPart);
    ClassPart := nil;
  end;
  Latency := Relay^.LatencyPath;
  LatencyKnown := Relay^.LatencyPathKnown and TextIsEqual(@Relay^.DriverName[0], Setup.DriverName);
  if Relay^.RestartRecord <> nil then
    FreeKernelMemory(Relay^.RestartRecord);
  FillMemory(Relay, SizeOf(TRelay), 0);
  Relay^.Id := Id;
  Relay^.Incarnation := Incarnation + 1;
  Relay^.ReceiveBuffer := ReceiveBuffer;
  Relay^.Bus := Bus;
  Relay^.Streams := Streams;
  Relay^.ClassState := ClassState;
  Relay^.ClassPart := ClassPart;
  Relay^.LatencyPath := Latency;
  Relay^.LatencyPathKnown := LatencyKnown;
  CopyText(@Relay^.DriverName[0], Setup.DriverName, DriverNameLength);
  CopyText(@Relay^.LibraryName[0], Setup.LibraryName, DriverNameLength);
  if Setup.DeviceName <> nil then
    CopyText(@Relay^.DeviceName[0], Setup.DeviceName, DriverNameLength);
  CopyText(@Relay^.Identifier[0], Setup.Identifier, DriverIdentifierLength);
  Relay^.Device := Setup.Device;
  Relay^.Usb := Setup.Usb;
  Relay^.BusBackend := Setup.BusBackend;
  Relay^.Platform := Setup.Platform;
  Relay^.PciGrantCall := Setup.PciGrantCall;
  Relay^.GrantKinds := Setup.GrantKinds;
  if Relay^.GrantKinds = 0 then
    case Setup.BusKind of
      DriverBusUsbInterface: Relay^.GrantKinds := DriverGrantUsb;
    else
      Relay^.GrantKinds := DriverGrantRegisters or DriverGrantInterrupts;
    end;
  Relay^.NodeId := Setup.NodeId;
  Relay^.BusKind := Setup.BusKind;
  Relay^.ClassKind := Setup.ClassKind;
  Relay^.DualMode := Setup.DualMode;
  Relay^.MemoryLimit := DefaultHostMemoryLimit;
  InitializeSpinLock(Relay^.Lock);
  InitializeEvent(Relay^.Work, EventKindSynchronization, False);
  InitializeEvent(Relay^.RemovalDone, EventKindNotification, False);
  InitializeRequestQueue(Relay^.Replay);
  InitializeRequestQueue(Relay^.Held);
  InitializeTrace(Relay^.Trace);
  Relay^.ProgramProcessId := Setup.ProgramProcessId;
  if Setup.ProgramProcessId <> 0 then
    Relay^.Phase := PhaseProgram
  else if Setup.WaitForDriver then
    Relay^.Phase := PhaseWaitingForDriver
  else
    Relay^.Phase := PhaseIdle;
end;

function CreateRelayFromSetup(const Setup: TRelaySetup): PRelay;
var
  PreviousOwner: TLedgerOwner;
  Ready: Boolean;
  Fresh: Boolean;
begin
  { The record and what it keeps are the kernel's (they outlive the
    device). }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := ReuseRemovedRelay;
  Fresh := Result = nil;
  if Fresh then
  begin
    Result := PRelay(AllocateZeroedKernelMemory(SizeOf(TRelay)));
    if Result <> nil then
    begin
      Result^.ReceiveBuffer := AllocateKernelMemory(MaximumMessageBytes);
      if Result^.ReceiveBuffer = nil then
      begin
        FreeKernelMemory(Result);
        Result := nil;
      end;
    end;
  end;
  Ready := Result <> nil;
  if Ready then
  begin
    PrepareRecord(Result, Setup);
    Ready := (Setup.BusKind = DriverBusResources) or (Setup.BusKind = DriverBusPciFunction) or
      InitializeBusState(Result);
    Ready := Ready and InitializeClass(Result);
    if not Ready and not Fresh then
    begin
      { The record stays a removed one, for later. }
      Result^.Phase := PhaseRemoved;
      Result^.WorkerEnded := True;
    end;
  end;
  LeaveLedgerOwner(PreviousOwner);
  if not Ready then
  begin
    if Fresh and (Result <> nil) then
    begin
      FreeKernelMemory(Result^.ReceiveBuffer);
      FreeKernelMemory(Result);
    end;
    Exit(nil);
  end;
  ApplyDriverOptions(Result);
  if Fresh and not RegisterRelay(Result) then
  begin
    FreeKernelMemory(Result^.ReceiveBuffer);
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  { The class device outlives the device too (clients may hold it). }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result^.ClassDevice := CreateRelayClassDevice(Result, Setup.DeviceName);
  LeaveLedgerOwner(PreviousOwner);
  if Result^.ClassDevice = nil then
  begin
    { Registered relays stay; this one just has no device to serve. }
    Result^.Phase := PhaseFailed;
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('relay');
  if Setup.DeviceName <> nil then
  begin
    DebugWrite('/dev/');
    DebugWrite(Setup.DeviceName);
  end
  else
    DebugWrite(Setup.Identifier);
  if Setup.ProgramProcessId <> 0 then
  begin
    DebugWrite(' is opened by process ');
    DebugWriteDecimal(Setup.ProgramProcessId);
  end
  else
  begin
    DebugWrite(' is driven from user mode by ');
    DebugWrite(Setup.DriverName);
  end;
  if Result^.CheckFlags <> 0 then
    DebugWrite(' (checked)');
  if Result^.Rules[0] <> #0 then
  begin
    DebugWrite(' (injecting ');
    DebugWrite(@Result^.Rules[0]);
    DebugWrite(')');
  end;
  if Setup.WaitForDriver then
    DebugWrite(' once it is installed');
  DebugWriteLine('');
  DebugEndMessage;
  StartRelayWorker(Result);
end;

function CreateRelay(DriverName, LibraryName, DeviceName, Identifier: PChar;
  const Device: TRelayedDevice): PRelay;
var
  Setup: TRelaySetup;
begin
  BlankRelaySetup(Setup);
  Setup.DriverName := DriverName;
  Setup.LibraryName := LibraryName;
  Setup.DeviceName := DeviceName;
  Setup.Identifier := Identifier;
  Setup.Device := Device;
  Device.Reset(Device.Context);
  Result := CreateRelayFromSetup(Setup);
end;

end.
