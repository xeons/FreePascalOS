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
  I2C devices driven from user mode (docs/architecture/
  driver-framework-user-mode-u4.md): a node on an I2C bus (Io.I2cBusNodes:
  a device the ACPI namespace places on a controller) bound to a relay.

  The driver service's registration of a user-mode only driver whose
  matches name I2C nodes (an ACPI id, a compatible string, an I2C name:
  Relay.Index) makes a driver description of bus I2C
  (RegisterUserModeI2cDriver); its start binds the node to a relay
  (BindI2cNodeToRelay), as a USB interface's does (Relay.UsbDevices).

  The grant (DriverBusI2cDevice) reaches:

    - the device's address on its bus, through the bus ring: I2C
      transfers (write, read, write then read) and SMBus transactions,
      at the speed the firmware gave (the bus is prepared for it at the
      first one), as Relay.I2cPolicy allows them; and the chip's other
      addresses once claimed (ControlGrantI2cClaimAddresses, protocol
      1.7: an at24 24c04 answers at two, a 24c00 at eight), each checked
      free on the bus as Linux's i2c_new_dummy_device checks a dummy
      client's (no other I2C device of the bus at it, no other grant
      claimed it), a ring entry naming one by its index;
    - its GPIO lines (its GpioIo and GpioInt resources, in their order):
      reading, writing and the direction of GpioIo lines within their
      IoRestriction, GpioInt lines as interrupt resources of its
      description (connected to their controller while the binding
      lasts, masked until the driver connects an interrupt object);
    - its ACPI methods and _DSM functions that the manifest lists, its
      power state (_PS0, _PS3) and its notifications (an interrupt
      resource after the GPIO ones): Relay.AcpiGrant.

  A stop of the node (its controller stopping, a restart, a rebind) is
  its removal for the relay: the bus is marked gone, the worker ends
  the instance and itself, waited for up to RemovalWaitMilliseconds; the
  GPIO lines are disconnected and the notifications no longer watched.
  Bindings are kept in a table, one per relay record, never freed.
}
unit Relay.I2cDevices;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceNodes,
  Relay.Types,
  Relay.Index;

{ Binds Node (an I2C node) to a relay running DriverName (publishing
  ClassKind). False if the node is no I2C device of a registered bus,
  or no relay could be made. }
function BindI2cNodeToRelay(Node: PDeviceNode; DriverName: PChar; ClassKind: LongWord; DualMode: Boolean): Boolean;
{ The driver service registered a user-mode only driver of I2C nodes:
  its description is registered with the device manager. }
procedure RegisterUserModeI2cDriver(Driver: PIndexedDriver);
{ The node's relay binding stops (its driver's stop). }
function StopI2cRelayBinding(Node: PDeviceNode): Boolean;

implementation

uses
  Abi.SystemCalls,
  PendingDriversAbi,
  Runtime.Memory,
  Memory.KernelHeap,
  Runtime.Text,
  Io.TextBuffers,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Firmware.AcpiConnections,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Io.AcpiMatching,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.I2cBuses,
  Io.I2cSmbus,
  Io.GpioControllers,
  Relay.Devices,
  Relay.BusRing,
  Relay.Interrupts,
  Relay.I2cPolicy,
  Relay.AcpiGrant,
  Relay.Buses,
  Relay.HidCollections,
  Debug.Output;

const
  MaximumBindings = RelayMaximumRelays;
  RemovalWaitMilliseconds = 5000;
  MaximumLines = GrantMaximumGpioLines;

type
  PI2cBinding = ^TI2cBinding;

  TGpioInterrupt = record
    Binding: PI2cBinding;
    Source: TInterruptSource;
    Line: TGpioLine;
    Connected: Boolean;
  end;
  PGpioInterrupt = ^TGpioInterrupt;

  { A line of the device's resources, in their order. }
  TBindingLine = record
    Connection: PAcpiGpioConnection;
    { Its place among the GpioIo or among the GpioInt resources. }
    KindIndex: LongInt;
    { GpioIo: found (its controller has a driver); an output now. }
    Io: TGpioLine;
    IoFound: Boolean;
    IsOutput: Boolean;
  end;
  PBindingLine = ^TBindingLine;

  TI2cBinding = record
    InUse: Boolean;
    Gone: Boolean;
    NodeId: QWord;
    Node: PDeviceNode;
    Device: PPlatformDevice;
    Bus: PI2cBus;
    Address: Word;
    { Addresses[0] is Address; the rest claimed (Policy.AddressCount). }
    Addresses: array[0..DriverI2cMaximumAddresses - 1] of Word;
    Speed: LongWord;
    TenBit: Boolean;
    Relay: PRelay;
    Policy: TI2cGrantPolicy;
    LineCount: LongInt;
    Lines: array[0..MaximumLines - 1] of TBindingLine;
    InterruptCount: LongInt;
    Interrupts: array[0..GrantMaximumResources - 2] of TGpioInterrupt;
    Watch: TAcpiWatch;
    Watching: Boolean;
    { One ring operation at a time (the bus thread), the grant's calls
      meanwhile: the line table is read only. }
    Prepared: Boolean;
  end;

var
  BindingsLock: TSpinLock;
  BindingsReady: Boolean = False;
  Bindings: array[0..MaximumBindings - 1] of TI2cBinding;
  DescriptionLock: TMutex;

procedure MakeBindingsReady; forward;

function RelayOfI2cNode(NodeId: QWord): PRelay;
var
  Index: LongInt;
begin
  Result := nil;
  if not BindingsReady then
    Exit;
  for Index := 0 to MaximumBindings - 1 do
    if Bindings[Index].InUse and (Bindings[Index].NodeId = NodeId) and not Bindings[Index].Gone and
       (Bindings[Index].Relay <> nil) then
      Exit(Bindings[Index].Relay);
  Result := RelayOfHidNode(NodeId);
end;

procedure MakeBindingsReady;
begin
  if BindingsReady then
    Exit;
  InitializeSpinLock(BindingsLock);
  InitializeMutex(DescriptionLock);
  AddRelayNodeLookup(@RelayOfI2cNode);
  BindingsReady := True;
end;

function ClaimBinding: PI2cBinding;
var
  Index: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  MakeBindingsReady;
  Result := nil;
  PreviousLevel := AcquireSpinLock(BindingsLock);
  for Index := 0 to MaximumBindings - 1 do
    if not Bindings[Index].InUse or (Bindings[Index].Gone and (Bindings[Index].Relay <> nil) and
       Bindings[Index].Relay^.WorkerEnded) then
    begin
      Bindings[Index].InUse := True;
      Result := @Bindings[Index];
      Break;
    end;
  ReleaseSpinLock(BindingsLock, PreviousLevel);
end;

{ --- The device as the relay sees it ---------------------------------------------- }

procedure DescribeDevice(Context: Pointer; var Description: TAbiGrantDescription);
var
  Binding: PI2cBinding;
  Index: LongInt;
begin
  Binding := PI2cBinding(Context);
  Description.ResourceCount := 0;
  for Index := 0 to Binding^.InterruptCount - 1 do
  begin
    Description.Resources[Description.ResourceCount].Kind := GrantResourceInterrupt;
    if Binding^.Interrupts[Index].Source.LevelTriggered then
      Description.Resources[Description.ResourceCount].Flags := GrantResourceLevelTriggered;
    Inc(Description.ResourceCount);
  end;
  if Binding^.Watching and (Description.ResourceCount < GrantMaximumResources) then
  begin
    Description.Resources[Description.ResourceCount].Kind := GrantResourceInterrupt;
    Inc(Description.ResourceCount);
  end;
end;

function InterruptSourceOf(Context: Pointer; Index: LongWord): PInterruptSource;
var
  Binding: PI2cBinding;
begin
  Binding := PI2cBinding(Context);
  Result := nil;
  if Index < LongWord(Binding^.InterruptCount) then
  begin
    if Binding^.Interrupts[Index].Connected then
      Result := @Binding^.Interrupts[Index].Source;
  end
  else if (Index = LongWord(Binding^.InterruptCount)) and Binding^.Watching then
    Result := @Binding^.Watch.Source;
end;

{ --- GPIO interrupt lines ---------------------------------------------------------- }

procedure MaskLine(Context: Pointer);
begin
  MaskGpioLine(PGpioInterrupt(Context)^.Line);
end;

procedure UnmaskLine(Context: Pointer);
begin
  UnmaskGpioLine(PGpioInterrupt(Context)^.Line);
end;

function LineAsserting(Context: Pointer): Boolean;
begin
  Result := GpioLineIsAsserted(PGpioInterrupt(Context)^.Line);
end;

const
  LineOperations: TInterruptSourceOperations = (Mask: @MaskLine; Unmask: @UnmaskLine; IsAsserting: @LineAsserting);

{ The controller's handler (interrupt level): to the interrupt object. }
procedure LineFired(Context: Pointer);
begin
  InterruptSourceFired(@PGpioInterrupt(Context)^.Source);
end;

procedure ConnectLines(Binding: PI2cBinding);
var
  Index: LongInt;
  IoIndex: LongInt;
  InterruptIndex: LongInt;
  Connection: PAcpiGpioConnection;
  Line: PBindingLine;
  Interrupt: PGpioInterrupt;
begin
  Binding^.LineCount := 0;
  Binding^.InterruptCount := 0;
  IoIndex := 0;
  InterruptIndex := 0;
  for Index := 0 to Binding^.Device^.Resources.GpioCount - 1 do
  begin
    if Binding^.LineCount >= MaximumLines then
      Break;
    Connection := @Binding^.Device^.Resources.Gpios[Index];
    Line := @Binding^.Lines[Binding^.LineCount];
    FillMemory(Line, SizeOf(TBindingLine), 0);
    Line^.Connection := Connection;
    Inc(Binding^.LineCount);
    if not Connection^.IsInterrupt then
    begin
      Line^.KindIndex := IoIndex;
      Line^.IoFound := FindGpioIoLine(Binding^.Device, IoIndex, Line^.Io);
      Inc(IoIndex);
      Continue;
    end;
    Line^.KindIndex := InterruptIndex;
    Inc(InterruptIndex);
    if Binding^.InterruptCount >= GrantMaximumResources - 1 then
      Continue;
    Interrupt := @Binding^.Interrupts[Binding^.InterruptCount];
    FillMemory(Interrupt, SizeOf(TGpioInterrupt), 0);
    Interrupt^.Binding := Binding;
    Interrupt^.Source.Operations := @LineOperations;
    Interrupt^.Source.Context := Interrupt;
    Interrupt^.Source.LevelTriggered := Connection^.LevelTriggered;
    Interrupt^.Connected := ConnectGpioInterrupt(Binding^.Device, Line^.KindIndex, @LineFired, Interrupt,
      Interrupt^.Line);
    { Quiet until the driver connects an interrupt object. }
    if Interrupt^.Connected then
      MaskGpioLine(Interrupt^.Line);
    Inc(Binding^.InterruptCount);
  end;
end;

procedure DisconnectLines(Binding: PI2cBinding);
var
  Index: LongInt;
begin
  for Index := 0 to Binding^.InterruptCount - 1 do
    if Binding^.Interrupts[Index].Connected then
    begin
      DisconnectGpioInterrupt(Binding^.Interrupts[Index].Line);
      Binding^.Interrupts[Index].Connected := False;
    end;
end;

{ --- The bus ring ----------------------------------------------------------------- }

function EnsurePrepared(Binding: PI2cBinding): Boolean;
begin
  if not Binding^.Prepared then
    Binding^.Prepared := PrepareI2cBus(Binding^.Bus, Binding^.Speed);
  Result := Binding^.Prepared;
end;

function CarryOutI2c(Context: Pointer; const Entry: TAbiDriverRingEntry; Buffer: PByte;
  out Moved: LongWord): LongInt;
var
  Binding: PI2cBinding;
  Outcome: TI2cResult;
  WriteLength: LongWord;
  ReadLength: LongWord;
  Data: array[0..SmbusDataCapacity] of Byte;
  DataLength: LongWord;
  Protocol: LongWord;
  Address: Word;
begin
  Binding := PI2cBinding(Context);
  Moved := 0;
  Result := CheckI2cEntry(Binding^.Policy, Entry.Operation, Entry.Code, Entry.Value, Entry.BufferLength);
  if Result <> ErrorNone then
    Exit;
  if not EnsurePrepared(Binding) then
    Exit(ErrorIo);
  { Checked: the grant's own (0) or one it claimed. }
  Address := Binding^.Addresses[I2cAddressIndexOf(Entry.Code)];
  if Entry.Operation = DriverI2cTransfer then
  begin
    WriteLength := LongWord(Entry.Value);
    ReadLength := Entry.BufferLength - WriteLength;
    if WriteLength = 0 then
      Outcome := I2cTransfer(Binding^.Bus, Address, nil, 0, Buffer, ReadLength)
    else if ReadLength = 0 then
      Outcome := I2cTransfer(Binding^.Bus, Address, Buffer, WriteLength, nil, 0)
    else
      { The read comes back at the buffer's start, over what was written. }
      Outcome := I2cTransfer(Binding^.Bus, Address, Buffer, WriteLength, Buffer, ReadLength);
    Result := I2cResultError(Outcome);
    if Result = ErrorNone then
      Moved := ReadLength;
    Exit;
  end;
  Protocol := SmbusProtocolOf(Entry.Code);
  DataLength := Entry.BufferLength;
  if DataLength > SmbusDataCapacity then
    DataLength := SmbusDataCapacity;
  if DataLength > 0 then
    CopyMemory(@Data[0], Buffer, DataLength);
  if SmbusIsRead(Entry.Code) and (Protocol <> DriverSmbusI2cBlockData) and
     (Protocol <> DriverSmbusProcessCall) and (Protocol <> DriverSmbusBlockProcessCall) then
    DataLength := 0;
  Outcome := I2cSmbusTransfer(Binding^.Bus, Address, Protocol, SmbusIsRead(Entry.Code),
    SmbusCommandOf(Entry.Code), @Data[0], DataLength);
  Result := I2cResultError(Outcome);
  if (Result = ErrorNone) and (DataLength > 0) then
  begin
    if DataLength > Entry.BufferLength then
      DataLength := Entry.BufferLength;
    CopyMemory(Buffer, @Data[0], DataLength);
    Moved := DataLength;
  end;
end;

function NoReadCheck(Context: Pointer; const Entry: TAbiDriverRingEntry): LongInt;
begin
  Result := ErrorUnsupported;
end;

function NoReports(Context: Pointer; Handler: TRelayReportHandler; HandlerContext: Pointer): LongInt;
begin
  Result := ErrorUnsupported;
end;

function BindingIsGone(Context: Pointer): Boolean;
begin
  Result := PI2cBinding(Context)^.Gone;
end;

{ --- The grant's calls -------------------------------------------------------------- }

function DescribeI2cOf(Context: Pointer; out Description: TAbiGrantI2cDescription): LongInt;
var
  Binding: PI2cBinding;
begin
  Binding := PI2cBinding(Context);
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Address := Binding^.Address;
  { The addresses it reaches (AddressCount once Abi.Drivers.inc has
    protocol 1.7). }
  Description.Reserved := Word(Binding^.Policy.AddressCount);
  if Binding^.TenBit then
    Description.Flags := DriverI2cTenBitAddress;
  Description.Speed := Binding^.Speed;
  Description.Functionality := Binding^.Policy.Functionality;
  Description.MaximumTransfer := Binding^.Policy.MaximumTransfer;
  if Binding^.Bus^.Kind <> nil then
    CopyText(@Description.BusName[0], Binding^.Bus^.Kind, SizeOf(Description.BusName))
  else
    CopyText(@Description.BusName[0], Binding^.Bus^.Name, SizeOf(Description.BusName));
  CopyText(@Description.ClientName[0], @Binding^.Node^.Acpi.I2cName[0], SizeOf(Description.ClientName));
  CopyText(@Description.AcpiPath[0], @Binding^.Device^.Path[0], SizeOf(Description.AcpiPath));
  Description.GpioLineCount := LongWord(Binding^.LineCount);
  Description.InterruptCount := LongWord(Binding^.InterruptCount);
  Result := ErrorNone;
end;

function DescribeGpioOf(Context: Pointer; out Description: TAbiGrantGpioDescription): LongInt;
var
  Binding: PI2cBinding;
  Index: LongInt;
  Line: PBindingLine;
  Entry: ^TAbiGrantGpioLine;
  InterruptIndex: LongInt;
begin
  Binding := PI2cBinding(Context);
  FillMemory(@Description, SizeOf(Description), 0);
  InterruptIndex := 0;
  for Index := 0 to Binding^.LineCount - 1 do
  begin
    Line := @Binding^.Lines[Index];
    Entry := @Description.Lines[Index];
    Entry^.Pin := Line^.Connection^.Pins[0];
    Entry^.Debounce := Line^.Connection^.DebounceTimeout;
    CopyText(@Entry^.Controller[0], @Line^.Connection^.Source[0], SizeOf(Entry^.Controller));
    if Line^.Connection^.Polarity = GpioActiveLow then
      Entry^.Flags := Entry^.Flags or GrantGpioActiveLow;
    case Line^.Connection^.PinConfiguration of
      GpioPullUp: Entry^.Flags := Entry^.Flags or GrantGpioPullUp;
      GpioPullDown: Entry^.Flags := Entry^.Flags or GrantGpioPullDown;
    end;
    if Line^.Connection^.Shared then
      Entry^.Flags := Entry^.Flags or GrantGpioShared;
    if Line^.Connection^.IsInterrupt then
    begin
      Entry^.Kind := GrantGpioInterrupt;
      Entry^.Resource := LongWord(InterruptIndex);
      Inc(InterruptIndex);
      if Line^.Connection^.LevelTriggered then
        Entry^.Flags := Entry^.Flags or GrantGpioLevelTriggered;
      if Line^.Connection^.WakeCapable then
        Entry^.Flags := Entry^.Flags or GrantGpioWakeCapable;
    end
    else
    begin
      Entry^.Kind := GrantGpioIo;
      case Line^.Connection^.IoRestriction of
        AcpiGpioIoInputOnly: Entry^.Flags := Entry^.Flags or GrantGpioInputOnly;
        AcpiGpioIoOutputOnly: Entry^.Flags := Entry^.Flags or GrantGpioOutputOnly;
      end;
    end;
  end;
  Description.Count := LongWord(Binding^.LineCount);
  Result := ErrorNone;
end;

function AccessGpioOf(Context: Pointer; Code: QWord; var Access: TAbiGrantGpioAccess): LongInt;
var
  Binding: PI2cBinding;
  Line: PBindingLine;
begin
  Binding := PI2cBinding(Context);
  if Binding^.Gone then
    Exit(ErrorNoDevice);
  { Only the device's own lines, and only its I/O lines (an interrupt
    line is the interrupt object's). }
  if Access.Index >= LongWord(Binding^.LineCount) then
    Exit(ErrorAccessDenied);
  Line := @Binding^.Lines[Access.Index];
  if Line^.Connection^.IsInterrupt then
    Exit(ErrorAccessDenied);
  if not Line^.IoFound then
    Exit(ErrorNoDevice);
  case Code of
    ControlGrantGpioRead:
      begin
        Access.Value := Ord(ReadGpioIoLine(Line^.Io));
        Access.Output := Ord(Line^.IsOutput);
        Result := ErrorNone;
      end;
    ControlGrantGpioWrite:
      begin
        if not Line^.IsOutput then
          Exit(ErrorAccessDenied);
        if WriteGpioIoLine(Line^.Io, Access.Value <> 0) then
          Result := ErrorNone
        else
          Result := ErrorUnsupported;
      end;
    ControlGrantGpioDirection:
      begin
        if not GpioDirectionAllowed(Line^.Connection^.IoRestriction, Access.Output <> 0) then
          Exit(ErrorAccessDenied);
        if not SetGpioIoDirection(Line^.Io, Access.Output <> 0, Access.Value <> 0) then
          Exit(ErrorUnsupported);
        Line^.IsOutput := Access.Output <> 0;
        Result := ErrorNone;
      end;
  else
    Result := ErrorUnsupported;
  end;
end;

function EvaluateAcpiOf(Context: Pointer; var Request: TAbiGrantAcpiEvaluate; Argument: PByte; Output: PByte;
  ResultCapacity: LongWord): LongInt;
var
  Binding: PI2cBinding;
begin
  Binding := PI2cBinding(Context);
  if Binding^.Gone then
    Exit(ErrorNoDevice);
  Result := EvaluateGrantMethod(Binding^.Device^.Node, Binding^.Policy, Request, Argument, Output, ResultCapacity);
end;

function NotifyResourceOf(Context: Pointer): LongInt;
var
  Binding: PI2cBinding;
begin
  Binding := PI2cBinding(Context);
  if Binding^.Watching then
    Result := Binding^.InterruptCount
  else
    Result := -1;
end;

function TakeNotificationsOf(Context: Pointer; out Notifications: TAbiGrantAcpiNotifications): LongInt;
begin
  TakeAcpiNotifications(@PI2cBinding(Context)^.Watch, Notifications);
  Result := ErrorNone;
end;

function SetPowerOf(Context: Pointer; State: LongWord): LongInt;
var
  Binding: PI2cBinding;
begin
  Binding := PI2cBinding(Context);
  if Binding^.Gone then
    Exit(ErrorNoDevice);
  Result := SetGrantPower(Binding^.Device^.Node, State);
  { The controller may need setting up again after the device's power
    went (not the bus's: only this device's). }
end;

{ --- Binding ------------------------------------------------------------------------- }

function SerialBusOf(Device: PPlatformDevice): PAcpiSerialBusConnection;
var
  Index: Integer;
begin
  for Index := 0 to Device^.Resources.SerialBusCount - 1 do
    if Device^.Resources.SerialBuses[Index].BusType = SerialBusI2c then
      Exit(@Device^.Resources.SerialBuses[Index]);
  Result := nil;
end;

{ --- The chip's other addresses (protocol 1.7) ------------------------------------- }

{ Address is another device's on Binding's bus: an I2C node there at it
  (Linux's i2c_check_addr_busy over the adapter's clients) or another
  binding's claimed address. }
function AddressIsBusy(Binding: PI2cBinding; Address: Word): Boolean;
var
  Ids: PQWord;
  Count, Index, Other: LongInt;
  Node: PDeviceNode;
  Device: PPlatformDevice;
  Connection: PAcpiSerialBusConnection;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  PreviousLevel := AcquireSpinLock(BindingsLock);
  for Index := 0 to MaximumBindings - 1 do
    if Bindings[Index].InUse and not Bindings[Index].Gone and (@Bindings[Index] <> Binding) and
       (Bindings[Index].Bus = Binding^.Bus) then
      for Other := 0 to LongInt(Bindings[Index].Policy.AddressCount) - 1 do
        if Bindings[Index].Addresses[Other] = Address then
          Result := True;
  ReleaseSpinLock(BindingsLock, PreviousLevel);
  if Result then
    Exit;
  Ids := AllocateKernelMemory(SizeOf(QWord) * MaximumDeviceNodes);
  if Ids = nil then
    Exit(True);
  LockDeviceTree;
  Count := DeviceNodeCount;
  if Count > MaximumDeviceNodes then
    Count := MaximumDeviceNodes;
  Other := 0;
  for Index := 0 to Count - 1 do
    if (DeviceNodeAt(Index) <> nil) and (DeviceNodeAt(Index)^.Bus = DeviceBusI2c) then
    begin
      Ids[Other] := QWord(DeviceNodeAt(Index)^.Id);
      Inc(Other);
    end;
  UnlockDeviceTree;
  for Index := 0 to Other - 1 do
  begin
    if Ids[Index] = Binding^.NodeId then
      Continue;
    Node := FindDeviceNode(Ids[Index]);
    if Node = nil then
      Continue;
    Device := PlatformDeviceOfNode(Node);
    if Device = nil then
      Continue;
    Connection := SerialBusOf(Device);
    if (Connection <> nil) and not Connection^.TenBitAddressing and (Connection^.Address = Address) and
       (FindI2cBus(Device, @Connection^.Source[0]) = Binding^.Bus) then
    begin
      Result := True;
      Break;
    end;
  end;
  FreeKernelMemory(Ids);
end;

function ClaimI2cAddressesOf(Context: Pointer; var Request: TAbiGrantI2cAddresses): LongInt;
var
  Binding: PI2cBinding;
  Wanted: array[0..DriverI2cMaximumAddresses - 1] of Word;
  Index: LongInt;
  Address: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  Binding := PI2cBinding(Context);
  if Binding^.TenBit or (Request.Count = 0) or (Request.Count > DriverI2cMaximumAddresses) or
     (Request.Shift > 3) then
    Exit(ErrorInvalidArgument);
  Wanted[0] := Binding^.Address;
  for Index := 1 to LongInt(Request.Count) - 1 do
  begin
    { i2c_check_addr_validity: 7 bits, not the general call. }
    Address := LongWord(Binding^.Address) + (LongWord(Index) shl Request.Shift);
    if (Address = 0) or (Address > $7F) then
      Exit(ErrorInvalidArgument);
    if AddressIsBusy(Binding, Word(Address)) then
    begin
      DebugBeginMessage;
      DebugWriteTag('relay');
      DebugWrite(@Binding^.Node^.Location[0]);
      DebugWrite(': address 0x');
      DebugWriteHex(Address, 2);
      DebugWriteLine(' of the chip is another device''s on its bus: refused');
      DebugEndMessage;
      Exit(ErrorBusy);
    end;
    Wanted[Index] := Word(Address);
  end;
  PreviousLevel := AcquireSpinLock(BindingsLock);
  for Index := 0 to LongInt(Request.Count) - 1 do
    Binding^.Addresses[Index] := Wanted[Index];
  Binding^.Policy.AddressCount := Request.Count;
  ReleaseSpinLock(BindingsLock, PreviousLevel);
  for Index := 0 to LongInt(Request.Count) - 1 do
    Request.Addresses[Index] := Wanted[Index];
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Binding^.Node^.Location[0]);
  DebugWrite(': the chip''s ');
  DebugWriteDecimal(Request.Count);
  DebugWrite(' addresses claimed, 0x');
  DebugWriteHex(Wanted[0], 2);
  DebugWrite(' to 0x');
  DebugWriteHex(Wanted[Request.Count - 1], 2);
  DebugWriteLine('');
  DebugEndMessage;
  Result := ErrorNone;
end;

procedure ReportBound(Binding: PI2cBinding; DriverName: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Binding^.Node^.Location[0]);
  DebugWrite(' (address 0x');
  DebugWriteHex(Binding^.Address, 2);
  DebugWrite(' on ');
  DebugWrite(Binding^.Bus^.Name);
  DebugWrite(', ');
  DebugWriteDecimal(Binding^.InterruptCount);
  DebugWrite(' GPIO interrupt lines, ');
  DebugWriteDecimal(Binding^.LineCount - Binding^.InterruptCount);
  DebugWrite(' GPIO I/O lines, ');
  DebugWriteDecimal(Binding^.Policy.MethodCount);
  DebugWrite(' ACPI methods, ');
  DebugWriteDecimal(Binding^.Policy.FunctionCount);
  DebugWrite(' _DSM UUIDs granted) bound to ');
  DebugWriteLine(DriverName);
  DebugEndMessage;
end;

function BindI2cNodeToRelay(Node: PDeviceNode; DriverName: PChar; ClassKind: LongWord; DualMode: Boolean): Boolean;
var
  Binding: PI2cBinding;
  Device: PPlatformDevice;
  Connection: PAcpiSerialBusConnection;
  Bus: PI2cBus;
  Setup: TRelaySetup;
  Identifier: array[0..DriverIdentifierLength - 1] of Char;
  DeviceName: array[0..DriverNameLength - 1] of Char;
  Indexed: PIndexedDriver;
  Relay: PRelay;
begin
  Result := False;
  if (Node = nil) or (Node^.Bus <> DeviceBusI2c) then
    Exit;
  Device := PlatformDeviceOfNode(Node);
  if Device = nil then
    Exit;
  Connection := SerialBusOf(Device);
  if Connection = nil then
    Exit;
  Bus := FindI2cBus(Device, @Connection^.Source[0]);
  if Bus = nil then
  begin
    SetNodeReason(Node, 'its I2C controller has no driver');
    Exit;
  end;
  Binding := ClaimBinding;
  if Binding = nil then
    Exit;
  Binding^.Gone := False;
  Binding^.Relay := nil;
  Binding^.NodeId := Node^.Id;
  Binding^.Node := Node;
  Binding^.Device := Device;
  Binding^.Bus := Bus;
  Binding^.Address := Connection^.Address;
  Binding^.Speed := Connection^.Speed;
  Binding^.TenBit := Connection^.TenBitAddressing;
  Binding^.Prepared := False;
  FillMemory(@Binding^.Policy, SizeOf(Binding^.Policy), 0);
  Binding^.Policy.Functionality := I2cBusFunctionality(Bus);
  if Binding^.TenBit then
    Binding^.Policy.Functionality := 0;
  Binding^.Policy.MaximumTransfer := DriverI2cTransferMaximum;
  Binding^.Policy.AddressCount := 1;
  FillMemory(@Binding^.Addresses[0], SizeOf(Binding^.Addresses), 0);
  Binding^.Addresses[0] := Binding^.Address;
  Indexed := FindIndexedDriver(DriverName);
  if Indexed <> nil then
    LoadAcpiPolicy(Binding^.Policy, Indexed^.AcpiMethods, Indexed^.AcpiFunctions);
  ConnectLines(Binding);
  WatchAcpiNode(@Binding^.Watch, Device^.Node);
  Binding^.Watching := Device^.Node <> nil;
  BlankRelaySetup(Setup);
  Setup.DriverName := DriverName;
  Setup.LibraryName := DriverName;
  CopyText(@Identifier[0], 'i2c:', DriverIdentifierLength);
  AppendText(@Identifier[0], DriverIdentifierLength, @Node^.Location[0]);
  Setup.Identifier := @Identifier[0];
  Setup.NodeId := Node^.Id;
  Setup.BusKind := DriverBusI2cDevice;
  Setup.ClassKind := ClassKind;
  Setup.DualMode := DualMode;
  Setup.WaitForDriver := not DriverIsInstalled(DriverName);
  Setup.GrantKinds := DriverGrantI2c or DriverGrantAcpi;
  if Binding^.LineCount > 0 then
    Setup.GrantKinds := Setup.GrantKinds or DriverGrantGpio;
  if Binding^.InterruptCount > 0 then
    Setup.GrantKinds := Setup.GrantKinds or DriverGrantInterrupts;
  Setup.Device.Context := Binding;
  Setup.Device.Describe := @DescribeDevice;
  Setup.Device.InterruptSource := @InterruptSourceOf;
  Setup.BusBackend.Context := Binding;
  Setup.BusBackend.CarryOut := @CarryOutI2c;
  Setup.BusBackend.CheckRead := @NoReadCheck;
  Setup.BusBackend.StartReports := @NoReports;
  Setup.BusBackend.IsGone := @BindingIsGone;
  Setup.BusBackend.MaximumTransfer := DriverI2cTransferMaximum;
  Setup.Platform.Context := Binding;
  Setup.Platform.DescribeI2c := @DescribeI2cOf;
  Setup.Platform.ClaimI2cAddresses := @ClaimI2cAddressesOf;
  Setup.Platform.DescribeGpio := @DescribeGpioOf;
  Setup.Platform.AccessGpio := @AccessGpioOf;
  Setup.Platform.EvaluateAcpi := @EvaluateAcpiOf;
  Setup.Platform.NotifyResource := @NotifyResourceOf;
  Setup.Platform.TakeNotifications := @TakeNotificationsOf;
  Setup.Platform.SetPower := @SetPowerOf;
  if ClassKind in [DriverClassTest, DriverClassNvmem] then
  begin
    { Programs read these: a device of their own (relaytestN's like,
      nvmemN). }
    if ClassKind = DriverClassNvmem then
      CopyText(@DeviceName[0], 'nvmem', DriverNameLength)
    else
      CopyText(@DeviceName[0], DriverName, DriverNameLength - 4);
    AppendDecimalText(@DeviceName[0], DriverNameLength, LongWord((PtrUInt(Binding) - PtrUInt(@Bindings[0])) div
      SizeOf(TI2cBinding)));
    Setup.DeviceName := @DeviceName[0];
  end;
  Relay := CreateRelayFromSetup(Setup);
  if Relay = nil then
  begin
    UnwatchAcpiNode(@Binding^.Watch);
    DisconnectLines(Binding);
    Binding^.InUse := False;
    Exit;
  end;
  if (Indexed <> nil) and (Indexed^.MemoryLimit <> 0) then
    Relay^.MemoryLimit := Indexed^.MemoryLimit;
  if Indexed <> nil then
    Inc(Indexed^.BoundCount);
  Binding^.Relay := Relay;
  Node^.DriverContext := Binding;
  ReportBound(Binding, DriverName);
  Result := True;
end;

function StopI2cRelayBinding(Node: PDeviceNode): Boolean;
var
  Binding: PI2cBinding;
  Relay: PRelay;
  Events: array[0..0] of PEvent;
  Index: LongInt;
begin
  Result := True;
  Binding := PI2cBinding(Node^.DriverContext);
  if (Binding = nil) or Binding^.Gone then
    Exit;
  Binding^.Gone := True;
  Relay := Binding^.Relay;
  if Relay <> nil then
  begin
    MarkBusGone(Relay);
    Relay^.RemovalAsked := True;
    SignalEvent(Relay^.Work);
    Events[0] := @Relay^.RemovalDone;
    WaitForAnyEvent(@Events[0], 1, RemovalWaitMilliseconds, False, Index);
  end;
  UnwatchAcpiNode(@Binding^.Watch);
  DisconnectLines(Binding);
  Node^.DriverContext := nil;
end;

{ --- User-mode only drivers ------------------------------------------------------------ }

function StartUserModeI2cNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Driver: PIndexedDriver;
  Index: LongWord;
begin
  if (Node^.Driver = nil) or (Node^.Match = nil) then
    Exit(DeviceStartDeclined);
  Driver := FindIndexedDriver(Node^.Driver^.Name);
  if Driver = nil then
    Exit(DeviceStartDeclined);
  Index := LongWord(PtrUInt(Node^.Match^.Data));
  if not IndexedConditionHolds(Driver, Index, Node) then
  begin
    SetNodeReason(Node, 'the driver''s property condition does not hold');
    Exit(DeviceStartDeclined);
  end;
  if BindI2cNodeToRelay(Node, @Driver^.Name[0], Driver^.ClassKind, False) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

function StopUserModeI2cNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := StopI2cRelayBinding(Node);
end;

{ The stop gave the binding, its lines and its watch back already. }
procedure RemoveUserModeI2cNode(Node: PDeviceNode);
begin
  Node^.DriverContext := nil;
end;

procedure RegisterUserModeI2cDriver(Driver: PIndexedDriver);
begin
  MakeBindingsReady;
  if Driver^.DescriptionRegistered or ((Driver^.Flags and DriverIndexDualMode) <> 0) or (Driver^.MatchCount = 0) then
    Exit;
  AcquireMutex(DescriptionLock);
  if not Driver^.DescriptionRegistered then
  begin
    FillMemory(@Driver^.Description, SizeOf(Driver^.Description), 0);
    Driver^.Description.Name := @Driver^.Name[0];
    Driver^.Description.Bus := DeviceBusI2c;
    Driver^.Description.Matches := @Driver^.Matches[0];
    Driver^.Description.Service := DeviceServiceIoSystem;
    Driver^.Description.StartDevice := @StartUserModeI2cNode;
    Driver^.Description.StopDevice := @StopUserModeI2cNode;
    Driver^.Description.RemoveDevice := @RemoveUserModeI2cNode;
    Driver^.DescriptionRegistered := RegisterLateDeviceDriver(@Driver^.Description);
    if Driver^.DescriptionRegistered then
    begin
      DebugBeginMessage;
      DebugWriteTag('relay');
      DebugWrite(@Driver^.Name[0]);
      DebugWriteLine(' (user mode) takes I2C devices from now on');
      DebugEndMessage;
    end;
  end;
  ReleaseMutex(DescriptionLock);
end;

end.
