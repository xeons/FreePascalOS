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
  A HID device's collection bound to a relay (U4, DriverBusHidCollection):
  the user-mode build of a collection's driver (the hid-sensor-hub
  package) gets a HID grant on the collection (Io.HidFunctions) while
  the transport (i2c-hid) stays the kernel's.

  The grant: the report descriptor and description (ControlGrantHid*),
  and on the bus ring input reports of the collection's report ids
  (DriverHidInputReport reads, the reports kept while no read waits),
  GET_REPORT and SET_REPORT of those ids only (DriverHidGetReport,
  DriverHidSetReport: an id of another collection is refused, counted).
  Nothing of the transport (its power, reset, other collections) is
  reachable.
}
unit Relay.HidCollections;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceNodes,
  Io.HidFunctions,
  Relay.Types;

function BindHidFunctionToRelay(Node: PDeviceNode; Fn: PHidFunction; DriverName: PChar; ClassKind: LongWord;
  DualMode: Boolean): Boolean;
function StopHidRelayBinding(Node: PDeviceNode): Boolean;
function RelayOfHidNode(NodeId: QWord): PRelay;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Relay.Index,
  Relay.Devices,
  Relay.BusRing,
  Relay.Interrupts,
  Debug.Output;

const
  MaximumBindings = 8;
  RemovalWaitMilliseconds = 5000;

type
  PHidBinding = ^THidBinding;
  THidBinding = record
    InUse: Boolean;
    Gone: Boolean;
    NodeId: QWord;
    Fn: PHidFunction;
    Relay: PRelay;
    Handler: TRelayReportHandler;
    HandlerContext: Pointer;
  end;

var
  BindingsLock: TSpinLock;
  BindingsReady: Boolean = False;
  Bindings: array[0..MaximumBindings - 1] of THidBinding;

function RelayOfHidNode(NodeId: QWord): PRelay;
var
  Index: LongInt;
begin
  Result := nil;
  if not BindingsReady then
    Exit;
  for Index := 0 to MaximumBindings - 1 do
    if Bindings[Index].InUse and not Bindings[Index].Gone and (Bindings[Index].NodeId = NodeId) then
      Exit(Bindings[Index].Relay);
end;

function ClaimBinding: PHidBinding;
var
  Index: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  if not BindingsReady then
  begin
    InitializeSpinLock(BindingsLock);
    BindingsReady := True;
  end;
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

{ --- The bus ring ---------------------------------------------------------------- }

function ReportIdOf(Code: QWord): Byte;
begin
  Result := Byte(Code shr 8);
end;

function CarryOutHid(Context: Pointer; const Entry: TAbiDriverRingEntry; Buffer: PByte;
  out Moved: LongWord): LongInt;
var
  Binding: PHidBinding;
  Kind: Byte;
  Id: Byte;
begin
  Binding := PHidBinding(Context);
  Moved := 0;
  Kind := Byte(Entry.Code);
  Id := ReportIdOf(Entry.Code);
  if (Entry.Operation <> DriverHidGetReport) and (Entry.Operation <> DriverHidSetReport) then
    Exit(ErrorInvalidArgument);
  if (Entry.Code and not QWord($FFFF)) <> 0 then
    Exit(ErrorAccessDenied);
  if not (Kind in [DriverHidReportInput, DriverHidReportOutput, DriverHidReportFeature]) then
    Exit(ErrorInvalidArgument);
  { Only the collection's own reports. }
  if not HidFunctionHasReportId(Binding^.Fn^, Id) then
    Exit(ErrorAccessDenied);
  if (Entry.BufferLength = 0) or (Entry.BufferLength > DriverHidMaximumReport) then
    Exit(ErrorInvalidArgument);
  if Binding^.Fn^.NumberedReports and (Entry.Operation = DriverHidSetReport) and (Buffer[0] <> Id) then
    Exit(ErrorInvalidArgument);
  if Entry.Operation = DriverHidGetReport then
  begin
    Moved := Binding^.Fn^.GetReport(Binding^.Fn^.Context, Kind, Id, Buffer, Entry.BufferLength);
    if Moved = 0 then
      Exit(ErrorIo);
    Result := ErrorNone;
  end
  else if Binding^.Fn^.SetReport(Binding^.Fn^.Context, Kind, Id, Buffer, Entry.BufferLength) then
    Result := ErrorNone
  else
    Result := ErrorIo;
end;

function CheckHidRead(Context: Pointer; const Entry: TAbiDriverRingEntry): LongInt;
begin
  if Entry.Code <> DriverHidAnyReport then
    Exit(ErrorInvalidArgument);
  if Entry.BufferLength = 0 then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
end;

procedure TakeInput(Context: Pointer; Report: PByte; Length: LongWord);
var
  Binding: PHidBinding;
begin
  Binding := PHidBinding(Context);
  if Binding^.Gone or not Assigned(Binding^.Handler) then
    Exit;
  if not HidFunctionTakesReport(Binding^.Fn^, Report, Length) then
    Exit;
  Binding^.Handler(Binding^.HandlerContext, 0, Report, Length);
end;

function StartHidReports(Context: Pointer; Handler: TRelayReportHandler; HandlerContext: Pointer): LongInt;
var
  Binding: PHidBinding;
begin
  Binding := PHidBinding(Context);
  if Binding^.Gone then
    Exit(ErrorNoDevice);
  Binding^.Handler := Handler;
  Binding^.HandlerContext := HandlerContext;
  SetHidInputSink(Binding^.Fn, @TakeInput, Binding);
  Result := ErrorNone;
end;

function BindingIsGone(Context: Pointer): Boolean;
begin
  Result := PHidBinding(Context)^.Gone;
end;

{ --- The grant's calls ---------------------------------------------------------- }

function DescribeHidOf(Context: Pointer; out Description: TAbiGrantHidDescription): LongInt;
var
  Fn: PHidFunction;
begin
  Fn := PHidBinding(Context)^.Fn;
  FillMemory(@Description, SizeOf(Description), 0);
  Description.BusType := Fn^.BusType;
  Description.Vendor := Fn^.Vendor;
  Description.Product := Fn^.Product;
  Description.Version := Fn^.Version;
  Description.DescriptorLength := Fn^.DescriptorLength;
  Description.Application := Fn^.Application;
  Description.MaximumInput := Fn^.MaximumInput;
  Description.NumberedReports := Ord(Fn^.NumberedReports);
  CopyMemory(@Description.ReportIds[0], @Fn^.ReportIds[0], SizeOf(Description.ReportIds));
  CopyText(@Description.Location[0], @Fn^.Location[0], SizeOf(Description.Location));
  Result := ErrorNone;
end;

function HidDescriptorOf(Context: Pointer; out Data: PByte; out Length: LongWord): Boolean;
var
  Fn: PHidFunction;
begin
  Fn := PHidBinding(Context)^.Fn;
  Data := Fn^.Descriptor;
  Length := Fn^.DescriptorLength;
  Result := (Data <> nil) and (Length > 0);
end;

procedure DescribeDevice(Context: Pointer; var Description: TAbiGrantDescription);
begin
  Description.ResourceCount := 0;
end;

function NoInterruptSource(Context: Pointer; Index: LongWord): PInterruptSource;
begin
  Result := nil;
end;

{ --- Binding ------------------------------------------------------------------- }

function BindHidFunctionToRelay(Node: PDeviceNode; Fn: PHidFunction; DriverName: PChar; ClassKind: LongWord;
  DualMode: Boolean): Boolean;
var
  Binding: PHidBinding;
  Setup: TRelaySetup;
  Identifier: array[0..DriverIdentifierLength - 1] of Char;
  Indexed: PIndexedDriver;
  Relay: PRelay;
begin
  Result := False;
  if (Node = nil) or (Fn = nil) then
    Exit;
  Binding := ClaimBinding;
  if Binding = nil then
    Exit;
  Binding^.Gone := False;
  Binding^.NodeId := Node^.Id;
  Binding^.Fn := Fn;
  Binding^.Relay := nil;
  Binding^.Handler := nil;
  Binding^.HandlerContext := nil;
  BlankRelaySetup(Setup);
  Setup.DriverName := DriverName;
  Setup.LibraryName := DriverName;
  CopyText(@Identifier[0], 'hid:', DriverIdentifierLength);
  AppendText(@Identifier[0], DriverIdentifierLength, @Node^.Location[0]);
  Setup.Identifier := @Identifier[0];
  Setup.NodeId := Node^.Id;
  Setup.BusKind := DriverBusHidCollection;
  Setup.ClassKind := ClassKind;
  Setup.DualMode := DualMode;
  Setup.WaitForDriver := not DriverIsInstalled(DriverName);
  Setup.GrantKinds := DriverGrantHid;
  Setup.Device.Context := Binding;
  Setup.Device.Describe := @DescribeDevice;
  Setup.Device.InterruptSource := @NoInterruptSource;
  Setup.BusBackend.Context := Binding;
  Setup.BusBackend.CarryOut := @CarryOutHid;
  Setup.BusBackend.ReportOperation := DriverHidInputReport;
  Setup.BusBackend.CheckRead := @CheckHidRead;
  Setup.BusBackend.StartReports := @StartHidReports;
  Setup.BusBackend.IsGone := @BindingIsGone;
  Setup.BusBackend.MaximumTransfer := DriverHidMaximumReport;
  Setup.Platform.Context := Binding;
  Setup.Platform.DescribeHid := @DescribeHidOf;
  Setup.Platform.HidDescriptor := @HidDescriptorOf;
  Relay := CreateRelayFromSetup(Setup);
  if Relay = nil then
  begin
    Binding^.InUse := False;
    Exit;
  end;
  Indexed := FindIndexedDriver(DriverName);
  if (Indexed <> nil) and (Indexed^.MemoryLimit <> 0) then
    Relay^.MemoryLimit := Indexed^.MemoryLimit;
  if Indexed <> nil then
    Inc(Indexed^.BoundCount);
  Binding^.Relay := Relay;
  Node^.DriverContext := Binding;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(' (HID collection, ');
  DebugWriteDecimal(Fn^.DescriptorLength);
  DebugWrite(' byte report descriptor) bound to ');
  DebugWriteLine(DriverName);
  DebugEndMessage;
  Result := True;
end;

function StopHidRelayBinding(Node: PDeviceNode): Boolean;
var
  Binding: PHidBinding;
  Relay: PRelay;
  Events: array[0..0] of PEvent;
  Index: LongInt;
begin
  Result := True;
  Binding := PHidBinding(Node^.DriverContext);
  if (Binding = nil) or Binding^.Gone then
    Exit;
  Binding^.Gone := True;
  { No more reports into the ring before it goes. }
  SetHidInputSink(Binding^.Fn, nil, nil);
  Relay := Binding^.Relay;
  if Relay <> nil then
  begin
    MarkBusGone(Relay);
    Relay^.RemovalAsked := True;
    SignalEvent(Relay^.Work);
    Events[0] := @Relay^.RemovalDone;
    WaitForAnyEvent(@Events[0], 1, RemovalWaitMilliseconds, False, Index);
  end;
  Node^.DriverContext := nil;
end;

end.
