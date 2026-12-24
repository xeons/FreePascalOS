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
  USB interfaces driven from user mode (docs/architecture/
  driver-framework-user-mode.md, "Bus grants", U1).

  An interface node is offered to drivers as always (Io.DeviceManager,
  Drivers.UsbInterfaces). Two kinds of driver bind it to a relay here
  (BindUsbInterfaceToRelay), from their probe:

    - a dual-mode driver's built-in twin (qmk-backlight,
      gamepad-vendor) whose mode is user (Relay.Index), after its own
      checks of what the interface is (they decline what they would
      decline in kernel mode);
    - a driver that is user mode only, whose description the driver
      service's registration made (RegisterUserModeDriver): its probe
      checks the property condition of the table entry that matched,
      then binds.

  The binding is the interface's backend (TRelayUsbBackend over
  Drivers.Xhci: control transfers on endpoint 0 as Relay.UsbPolicy
  allows them, the interface's interrupt and bulk endpoints, its
  interrupt IN reports; U2: the other interfaces of its function that
  it claimed (a camera's streaming interface, an audio device's
  streaming interfaces: Drivers.UsbFunctionInterfaces), their alternate
  settings and isochronous streams, for Relay.UsbStreams) and the
  node's: the relay's worker and rings
  are made in the node's name in the ledger. Its removal handler (the
  port watcher's thread) marks the bus gone, asks the worker to end the
  instance and itself, and waits up to RemovalWaitMilliseconds for it,
  so the node's removal finds nothing of the relay's left.

  A driver stop of the node (docs/architecture/stop-and-start.md: a
  restart, a rebind, the controller stopping) is the same as a removal
  (UsbRelayStop; the interface's endpoints were closed already by
  Drivers.UsbInterfaces): the relay ends and is waited for, and the
  next start binds a new one. A dual-mode driver's stop hands a
  binding here (IsUsbRelayBinding).

  Bindings are kept in a table, one per relay record, never freed: an
  interrupt IN pipe hands its reports to a binding until its device is
  gone, and a binding whose device is gone ignores them.
}
unit Relay.UsbDevices;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.DeviceNodes,
  Drivers.Xhci,
  Drivers.UsbDescriptors,
  Relay.Types,
  Relay.Index;

{ Binds the interface being probed to a relay running DriverName
  (publishing ClassKind). False if no relay could be made. }
function BindUsbInterfaceToRelay(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; DriverName: PChar;
  ClassKind: LongWord; DualMode: Boolean): Boolean;
{ The driver service registered a user-mode only driver: its
  description is made and registered with the device manager (devices
  plugged in from now on are offered to it). }
procedure RegisterUserModeDriver(Driver: PIndexedDriver);
{ True if Context (an interface node's driver context) is a relay
  binding: the interface runs in user mode. }
function IsUsbRelayBinding(Context: Pointer): Boolean;
{ The interface's driver stops (Drivers.UsbInterfaces' stop routine,
  Context a binding): the relay ends, waited for. }
function UsbRelayStop(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
{ Its removal: bindings stay in their table (nothing to free). }
procedure UsbRelayForget(Device: PUsbDevice; Context: Pointer);
{ The relay bound to node NodeId, nil if none. }
function RelayOfNode(NodeId: QWord): PRelay;
{ A program's raw access (Relay.UsbRaw): a relay with no driver host for
  the interface, in PhaseProgram, for process ProcessId; nil if none
  could be made. }
function BindUsbInterfaceForProgram(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; DriverName: PChar;
  ProcessId: QWord): PRelay;
{ After a program's relay ended because the program let go: its binding
  is let go (the device's removal no longer calls it); the interface's
  node id, 0 if none. }
function ReleaseProgramBinding(Relay: PRelay): QWord;
{ Device queries show the user-mode part of the nodes' bindings. }
procedure InstallUserModeBindingQueries;

var
  { The relays of other buses' nodes (Relay.I2cDevices, Relay.HidCollections
    install it), asked by RelayOfNode after the USB bindings. }
  OtherRelayOfNode: function(NodeId: QWord): PRelay = nil;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Io.DeviceMatching,
  Io.UsbMatching,
  Io.DeviceQueries,
  Io.TextBuffers,
  Drivers.UsbInterfaces,
  Drivers.UsbFunctionInterfaces,
  Drivers.XhciIsochronous,
  Drivers.XhciIsochronousTracking,
  Io.Dma,
  Relay.Devices,
  Relay.Registry,
  Relay.BusRing,
  Debug.Output;

const
  MaximumBindings = RelayMaximumRelays;
  RemovalWaitMilliseconds = 5000;
  { Each read of a bulk IN endpoint read over and over (StartBulkReads):
    what the bus ring keeps of one transfer. }
  BulkReadBytes = 1024;

type
  PUsbBinding = ^TUsbBinding;

  TEndpointHook = record
    Binding: PUsbBinding;
    Endpoint: Byte;
    Handler: TRelayReportHandler;
    HandlerContext: Pointer;
  end;

  TIsochronousHook = record
    Open: Boolean;
    Endpoint: Byte;
    Routines: TRelayIsochronousRoutines;
    Context: Pointer;
  end;
  PIsochronousHook = ^TIsochronousHook;

  TUsbBinding = record
    InUse: Boolean;
    Gone: Boolean;
    Device: PUsbDevice;
    Info: TUsbInterfaceInfo;
    NodeId: QWord;
    Location: array[0..31] of Char;
    Relay: PRelay;
    OutOpened: LongWord;
    { Bulk endpoints made usable (bit N: OUT N, 16 + N: IN N). }
    BulkOpened: LongWord;
    Hooks: array[0..15] of TEndpointHook;
    { The function's other interfaces, claimed with this one. }
    ClaimedCount: Integer;
    Claimed: array[0..6] of Byte;
    { A stream an endpoint (Drivers.Xhci keeps as many a device). }
    Isochronous: array[0..MaximumIsochronousStreams - 1] of TIsochronousHook;
  end;

var
  BindingsLock: TSpinLock;
  BindingsReady: Boolean = False;
  Bindings: array[0..MaximumBindings - 1] of TUsbBinding;
  DescriptionLock: TMutex;

procedure MakeBindingsReady;
begin
  if BindingsReady then
    Exit;
  InitializeSpinLock(BindingsLock);
  InitializeMutex(DescriptionLock);
  BindingsReady := True;
end;

function DescriptorWord(Device: PUsbDevice; Offset: Integer): Word;
begin
  Result := Device^.DeviceDescriptor[Offset] or (Word(Device^.DeviceDescriptor[Offset + 1]) shl 8);
end;

{ --- The backend ---------------------------------------------------------- }

function BindingIsGone(Binding: PUsbBinding): Boolean;
begin
  Result := Binding^.Gone or Binding^.Device^.IsGone or Binding^.Device^.IsTakenAway;
end;

{ The setting 0 endpoints of claimed interface Number join the grant's
  (a bulk camera's streaming endpoint). }
procedure AddClaimedEndpoints(Binding: PUsbBinding; Number: Byte; var Description: TAbiGrantUsbDescription);
var
  Index: LongInt;
  Interfaces: ^TUsbConfigurationInfo;
  Endpoint: LongInt;
begin
  Interfaces := @Binding^.Device^.Interfaces;
  for Index := 0 to Interfaces^.InterfaceCount - 1 do
    if Interfaces^.Interfaces[Index].Number = Number then
      for Endpoint := 0 to Interfaces^.Interfaces[Index].EndpointCount - 1 do
        if Description.EndpointCount < GrantUsbMaximumEndpoints then
        begin
          Description.Endpoints[Description.EndpointCount].Address :=
            Interfaces^.Interfaces[Index].Endpoints[Endpoint].Address;
          Description.Endpoints[Description.EndpointCount].Attributes :=
            Interfaces^.Interfaces[Index].Endpoints[Endpoint].Attributes;
          Description.Endpoints[Description.EndpointCount].MaximumPacket :=
            Interfaces^.Interfaces[Index].Endpoints[Endpoint].MaximumPacket;
          Description.Endpoints[Description.EndpointCount].Interval :=
            Interfaces^.Interfaces[Index].Endpoints[Endpoint].Interval;
          Inc(Description.EndpointCount);
        end;
end;

{ True if interface Number is the grant's own or a claimed one. }
function IsGrantedInterface(Binding: PUsbBinding; Number: Byte): Boolean;
var
  Claimed: LongInt;
begin
  Result := Number = Binding^.Info.Number;
  for Claimed := 0 to Binding^.ClaimedCount - 1 do
    if Binding^.Claimed[Claimed] = Number then
      Result := True;
end;

{ An endpoint of an alternate setting of one of the grant's interfaces,
  from the configuration descriptor (IPP over USB's 7/1/4 setting
  beside a printer's 7/1/2 one). }
function FindSettingEndpoint(Binding: PUsbBinding; Address: Byte; out Info: TUsbEndpointInfo): Boolean;
var
  Data: PByte;
  Length, Offset: LongWord;
  InterfaceNumber: LongInt;
begin
  Result := False;
  Data := Binding^.Device^.Configuration;
  Length := Binding^.Device^.ConfigurationLength;
  if Data = nil then
    Exit;
  Offset := 0;
  InterfaceNumber := -1;
  while (Offset + 2 <= Length) and (Data[Offset] >= 2) and (Offset + Data[Offset] <= Length) do
  begin
    if (Data[Offset + 1] = 4) and (Data[Offset] >= 9) then
      InterfaceNumber := Data[Offset + 2]
    else if (Data[Offset + 1] = 5) and (Data[Offset] >= 7) and (InterfaceNumber >= 0) and
            (Data[Offset + 2] = Address) and IsGrantedInterface(Binding, Byte(InterfaceNumber)) then
    begin
      Info.Address := Address;
      Info.Attributes := Data[Offset + 3];
      Info.MaximumPacket := Data[Offset + 4] or (Word(Data[Offset + 5]) shl 8);
      Info.Interval := Data[Offset + 6];
      Exit(True);
    end;
    Inc(Offset, Data[Offset]);
  end;
end;

{ The interface's or a claimed one's endpoint of that address (setting
  0's, else an alternate setting's). }
function FindAnyEndpoint(Binding: PUsbBinding; Address: Byte; out Info: TUsbEndpointInfo): Boolean;
var
  Index: LongInt;
  Endpoint: LongInt;
  Claimed: LongInt;
  Interfaces: ^TUsbConfigurationInfo;
begin
  Result := False;
  for Index := 0 to Binding^.Info.EndpointCount - 1 do
    if Binding^.Info.Endpoints[Index].Address = Address then
    begin
      Info := Binding^.Info.Endpoints[Index];
      Exit(True);
    end;
  Interfaces := @Binding^.Device^.Interfaces;
  for Claimed := 0 to Binding^.ClaimedCount - 1 do
    for Index := 0 to Interfaces^.InterfaceCount - 1 do
      if Interfaces^.Interfaces[Index].Number = Binding^.Claimed[Claimed] then
        for Endpoint := 0 to Interfaces^.Interfaces[Index].EndpointCount - 1 do
          if Interfaces^.Interfaces[Index].Endpoints[Endpoint].Address = Address then
          begin
            Info := Interfaces^.Interfaces[Index].Endpoints[Endpoint];
            Exit(True);
          end;
  Result := FindSettingEndpoint(Binding, Address, Info);
end;

{ Every interface of the device's configuration is the grant's (its
  own or claimed) or vendor-specific: vendor requests to the device
  concern only what the grant drives (a serial adapter's chip). }
function VendorRequestsAreTheGrants(Binding: PUsbBinding): Boolean;
var
  Index: LongInt;
  Claimed: LongInt;
  Number: Byte;
  IsGrants: Boolean;
begin
  Result := True;
  for Index := 0 to Binding^.Device^.Interfaces.InterfaceCount - 1 do
  begin
    Number := Binding^.Device^.Interfaces.Interfaces[Index].Number;
    IsGrants := Number = Binding^.Info.Number;
    for Claimed := 0 to Binding^.ClaimedCount - 1 do
      if Binding^.Claimed[Claimed] = Number then
        IsGrants := True;
    if not IsGrants and (Binding^.Device^.Interfaces.Interfaces[Index].InterfaceClass <> $FF) then
      Exit(False);
  end;
end;

{ The bulk endpoints of the grant's interfaces' alternate settings join
  the description (IPP over USB's 7/1/4 setting); isochronous ones are
  the streams' (Relay.UsbStreams). }
procedure AddSettingEndpoints(Binding: PUsbBinding; var Description: TAbiGrantUsbDescription);
var
  Data: PByte;
  Length, Offset: LongWord;
  InterfaceNumber, Index: LongInt;
  Known: Boolean;
begin
  Data := Binding^.Device^.Configuration;
  Length := Binding^.Device^.ConfigurationLength;
  if Data = nil then
    Exit;
  Offset := 0;
  InterfaceNumber := -1;
  while (Offset + 2 <= Length) and (Data[Offset] >= 2) and (Offset + Data[Offset] <= Length) do
  begin
    if (Data[Offset + 1] = 4) and (Data[Offset] >= 9) then
      InterfaceNumber := Data[Offset + 2]
    else if (Data[Offset + 1] = 5) and (Data[Offset] >= 7) and (InterfaceNumber >= 0) and
            ((Data[Offset + 3] and 3) = 2) and IsGrantedInterface(Binding, Byte(InterfaceNumber)) then
    begin
      Known := False;
      for Index := 0 to LongInt(Description.EndpointCount) - 1 do
        if Description.Endpoints[Index].Address = Data[Offset + 2] then
          Known := True;
      if not Known and (Description.EndpointCount < GrantUsbMaximumEndpoints) then
      begin
        Description.Endpoints[Description.EndpointCount].Address := Data[Offset + 2];
        Description.Endpoints[Description.EndpointCount].Attributes := Data[Offset + 3];
        Description.Endpoints[Description.EndpointCount].MaximumPacket := Data[Offset + 4] or
          (Word(Data[Offset + 5]) shl 8);
        Description.Endpoints[Description.EndpointCount].Interval := Data[Offset + 6];
        Inc(Description.EndpointCount);
      end;
    end;
    Inc(Offset, Data[Offset]);
  end;
end;

procedure DescribeInterface(Context: Pointer; var Description: TAbiGrantUsbDescription);
var
  Binding: PUsbBinding;
  Index: LongInt;
  Count: LongInt;
begin
  Binding := PUsbBinding(Context);
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Size := SizeOf(Description);
  Description.Speed := Binding^.Device^.Speed;
  Description.Vendor := DescriptorWord(Binding^.Device, 8);
  Description.Product := DescriptorWord(Binding^.Device, 10);
  Description.Release := DescriptorWord(Binding^.Device, 12);
  Description.DeviceClass := Binding^.Device^.DeviceDescriptor[4];
  Description.DeviceSubclass := Binding^.Device^.DeviceDescriptor[5];
  Description.DeviceProtocol := Binding^.Device^.DeviceDescriptor[6];
  Description.InterfaceNumber := Binding^.Info.Number;
  Description.InterfaceClass := Binding^.Info.InterfaceClass;
  Description.InterfaceSubclass := Binding^.Info.Subclass;
  Description.InterfaceProtocol := Binding^.Info.Protocol;
  Description.HidReportLength := Binding^.Info.HidReportLength;
  Count := Binding^.Info.EndpointCount;
  if Count > GrantUsbMaximumEndpoints then
    Count := GrantUsbMaximumEndpoints;
  Description.EndpointCount := Count;
  for Index := 0 to Count - 1 do
  begin
    Description.Endpoints[Index].Address := Binding^.Info.Endpoints[Index].Address;
    Description.Endpoints[Index].Attributes := Binding^.Info.Endpoints[Index].Attributes;
    Description.Endpoints[Index].MaximumPacket := Binding^.Info.Endpoints[Index].MaximumPacket;
    Description.Endpoints[Index].Interval := Binding^.Info.Endpoints[Index].Interval;
  end;
  CopyText(@Description.Location[0], @Binding^.Location[0], SizeOf(Description.Location));
  if (Binding^.Relay <> nil) and (Binding^.Relay^.ProgramProcessId <> 0) then
    Description.GrantFlags := Description.GrantFlags or GrantUsbRawAccess;
  Description.ClaimedCount := Binding^.ClaimedCount;
  for Index := 0 to Binding^.ClaimedCount - 1 do
  begin
    Description.Claimed[Index] := Binding^.Claimed[Index];
    AddClaimedEndpoints(Binding, Binding^.Claimed[Index], Description);
  end;
  AddSettingEndpoints(Binding, Description);
  Description.ConfigurationLength := Binding^.Device^.ConfigurationLength;
  if VendorRequestsAreTheGrants(Binding) then
    Description.GrantFlags := Description.GrantFlags or GrantUsbVendorDeviceRequests;
end;

function TransferError(Binding: PUsbBinding; Status: TUsbTransferStatus): LongInt;
begin
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  case Status of
    UsbTransferDone: Result := ErrorNone;
    UsbTransferStalled: Result := ErrorBusy;
    UsbTransferTimedOut: Result := ErrorTimedOut;
  else
    Result := ErrorIo;
  end;
end;

function FindEndpoint(Binding: PUsbBinding; Address: Byte): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Binding^.Info.EndpointCount - 1 do
    if Binding^.Info.Endpoints[Index].Address = Address then
      Exit(Index);
  Result := -1;
end;

function ControlTransfer(Context: Pointer; Setup: QWord; Buffer: Pointer; out Moved: LongWord): LongInt;
var
  Binding: PUsbBinding;
  Length: Word;
begin
  Binding := PUsbBinding(Context);
  Moved := 0;
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  Length := Word(Setup shr 48);
  if not UsbControlTransfer(Binding^.Device, Byte(Setup), Byte(Setup shr 8), Word(Setup shr 16), Word(Setup shr 32),
     Buffer, Length) then
  begin
    if BindingIsGone(Binding) then
      Exit(ErrorNoDevice);
    Exit(ErrorIo);
  end;
  Moved := Length;
  Result := ErrorNone;
end;

function InterruptOut(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord): LongInt;
var
  Binding: PUsbBinding;
  Index: LongInt;
  Bit: LongWord;
begin
  Binding := PUsbBinding(Context);
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  Index := FindEndpoint(Binding, Endpoint);
  if Index < 0 then
    Exit(ErrorInvalidArgument);
  Bit := LongWord(1) shl (Endpoint and $F);
  if (Binding^.OutOpened and Bit) = 0 then
  begin
    if not UsbOpenInterruptOut(Binding^.Device, Endpoint, Binding^.Info.Endpoints[Index].MaximumPacket,
       Binding^.Info.Endpoints[Index].Interval) then
      Exit(ErrorIo);
    Binding^.OutOpened := Binding^.OutOpened or Bit;
  end;
  Result := TransferError(Binding, UsbInterruptOutTransfer(Binding^.Device, Endpoint, Buffer, Length));
end;

function EndpointBit(Address: Byte): LongWord;
begin
  Result := LongWord(1) shl (Address and $F);
  if (Address and $80) <> 0 then
    Result := Result shl 16;
end;

{ Makes bulk endpoint Address (the interface's or a claimed one's)
  usable, once. }
function OpenBulk(Binding: PUsbBinding; Address: Byte): Boolean;
var
  Info: TUsbEndpointInfo;
begin
  if (Binding^.BulkOpened and EndpointBit(Address)) <> 0 then
    Exit(True);
  if not FindAnyEndpoint(Binding, Address, Info) or ((Info.Attributes and 3) <> 2) then
    Exit(False);
  if (Address and $80) <> 0 then
    Result := UsbOpenBulkIn(Binding^.Device, Address, Info.MaximumPacket)
  else
    Result := UsbOpenBulkOut(Binding^.Device, Address, Info.MaximumPacket);
  if Result then
    Binding^.BulkOpened := Binding^.BulkOpened or EndpointBit(Address);
end;

function BulkTransfer(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord; out Moved: LongWord): LongInt;
var
  Binding: PUsbBinding;
begin
  Binding := PUsbBinding(Context);
  Moved := 0;
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  if not OpenBulk(Binding, Endpoint) then
    Exit(ErrorUnsupported);
  Result := TransferError(Binding, UsbBulkTransfer(Binding^.Device, Endpoint, Buffer, Length, Moved));
end;

function ClearHalt(Context: Pointer; Endpoint: Byte): LongInt;
var
  Binding: PUsbBinding;
begin
  Binding := PUsbBinding(Context);
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  if UsbClearEndpointHalt(Binding^.Device, Endpoint) then
    Result := ErrorNone
  else
    Result := ErrorIo;
end;

{ Every report of a pipe the binding started (dispatch level). }
procedure TakeUsbReport(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Hook: ^TEndpointHook;
begin
  Hook := Context;
  if (Hook^.Binding^.Device <> Device) or Hook^.Binding^.Gone or not Assigned(Hook^.Handler) then
    Exit;
  Hook^.Handler(Hook^.HandlerContext, Hook^.Endpoint, Data, Length);
end;

function StartReports(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler; HandlerContext: Pointer): LongInt;
var
  Binding: PUsbBinding;
  Index: LongInt;
  Hook: ^TEndpointHook;
begin
  Binding := PUsbBinding(Context);
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  Index := FindEndpoint(Binding, Endpoint);
  if (Index < 0) or ((Endpoint and $80) = 0) then
    Exit(ErrorInvalidArgument);
  Hook := @Binding^.Hooks[Endpoint and $F];
  Hook^.Binding := Binding;
  Hook^.Endpoint := Endpoint;
  Hook^.HandlerContext := HandlerContext;
  Hook^.Handler := Handler;
  if not UsbStartInterruptIn(Binding^.Device, Endpoint, Binding^.Info.Endpoints[Index].MaximumPacket,
     Binding^.Info.Endpoints[Index].Interval, @TakeUsbReport, Hook) then
  begin
    Hook^.Handler := nil;
    Exit(ErrorIo);
  end;
  Result := ErrorNone;
end;

function StartBulkReads(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler;
  HandlerContext: Pointer): LongInt;
var
  Binding: PUsbBinding;
  Info: TUsbEndpointInfo;
  Hook: ^TEndpointHook;
begin
  Binding := PUsbBinding(Context);
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  if not FindAnyEndpoint(Binding, Endpoint, Info) or ((Endpoint and $80) = 0) then
    Exit(ErrorInvalidArgument);
  Hook := @Binding^.Hooks[Endpoint and $F];
  Hook^.Binding := Binding;
  Hook^.Endpoint := Endpoint;
  Hook^.HandlerContext := HandlerContext;
  Hook^.Handler := Handler;
  if not UsbStartBulkIn(Binding^.Device, Endpoint, Info.MaximumPacket, BulkReadBytes, @TakeUsbReport, Hook) then
  begin
    Hook^.Handler := nil;
    Exit(ErrorIo);
  end;
  Result := ErrorNone;
end;

procedure HoldReportsOf(Context: Pointer; Endpoint: Byte);
begin
  UsbHoldReports(PUsbBinding(Context)^.Device, Endpoint);
end;

procedure ReleaseReportsOf(Context: Pointer; Endpoint: Byte);
begin
  if not BindingIsGone(PUsbBinding(Context)) then
    UsbReleaseReports(PUsbBinding(Context)^.Device, Endpoint);
end;

function InterfaceIsGone(Context: Pointer): Boolean;
begin
  Result := BindingIsGone(PUsbBinding(Context));
end;

{ --- Streams (Relay.UsbStreams) ---------------------------------------------- }

function ConfigurationOf(Context: Pointer; out Data: PByte; out Length: LongWord): Boolean;
var
  Binding: PUsbBinding;
begin
  Binding := PUsbBinding(Context);
  Data := Binding^.Device^.Configuration;
  Length := Binding^.Device^.ConfigurationLength;
  Result := (Data <> nil) and (Length >= 9);
end;

function SetInterfaceOf(Context: Pointer; InterfaceNumber, Setting: Byte): LongInt;
const
  StandardToInterface = $01;
  RequestSetInterface = 11;
var
  Binding: PUsbBinding;
begin
  Binding := PUsbBinding(Context);
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  if UsbControlTransfer(Binding^.Device, StandardToInterface, RequestSetInterface, Setting, InterfaceNumber, nil, 0) then
    Result := ErrorNone
  else if BindingIsGone(Binding) then
    Result := ErrorNoDevice
  else
    Result := ErrorIo;
end;

function HookNextPacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Hook: PIsochronousHook;
  Given: TRelayIsochronousPacket;
  Piece: Integer;
begin
  Hook := PIsochronousHook(Context);
  FillMemory(@Packet, SizeOf(Packet), 0);
  Result := Hook^.Open and Hook^.Routines.NextPacket(Hook^.Context, Given);
  if not Result then
    Exit;
  Packet.PieceCount := Given.PieceCount;
  for Piece := 0 to Given.PieceCount - 1 do
  begin
    Packet.Physical[Piece] := Given.Physical[Piece];
    Packet.DeviceAddress[Piece] := Given.DeviceAddress[Piece];
    Packet.Length[Piece] := Given.Length[Piece];
  end;
  Packet.Tag := Given.Tag;
end;

procedure HookPacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Hook: PIsochronousHook;
begin
  Hook := PIsochronousHook(Context);
  case Status of
    IsochronousPacketDone: Hook^.Routines.PacketDone(Hook^.Context, Tag, RelayPacketDone, Length);
    IsochronousPacketMissed: Hook^.Routines.PacketDone(Hook^.Context, Tag, RelayPacketMissed, Length);
    IsochronousPacketFailed: Hook^.Routines.PacketDone(Hook^.Context, Tag, RelayPacketFailed, Length);
  else
    Hook^.Routines.PacketDone(Hook^.Context, Tag, RelayPacketStopped, Length);
  end;
end;

const
  HookRoutines: TIsochronousRoutines = (
    NextPacket: @HookNextPacket;
    PacketDone: @HookPacketDone);
  InInterruptEvery = 8;

function OpenIsochronousOf(Context: Pointer; Endpoint: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit: Integer; const Routines: TRelayIsochronousRoutines; RoutinesContext: Pointer): LongInt;
var
  Binding: PUsbBinding;
  Hook: PIsochronousHook;
  Opened: Boolean;
  Index: Integer;
begin
  Binding := PUsbBinding(Context);
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  { A stream an endpoint (Drivers.Xhci). }
  Hook := nil;
  for Index := High(Binding^.Isochronous) downto 0 do
    if not Binding^.Isochronous[Index].Open then
      Hook := @Binding^.Isochronous[Index]
    else if Binding^.Isochronous[Index].Endpoint = Endpoint then
      Exit(ErrorBusy);
  if Hook = nil then
    Exit(ErrorBusy);
  Hook^.Endpoint := Endpoint;
  Hook^.Routines := Routines;
  Hook^.Context := RoutinesContext;
  Hook^.Open := True;
  if (Endpoint and $80) <> 0 then
  begin
    if Limit > MaximumIsochronousPackets then
      Limit := MaximumIsochronousPackets;
    Opened := UsbOpenIsochronousIn(Binding^.Device, Endpoint, RawMaximumPacket, Interval, Limit, InInterruptEvery,
      HookRoutines, Hook);
  end
  else
    Opened := UsbOpenIsochronousOut(Binding^.Device, Endpoint, RawMaximumPacket, Interval, HookRoutines, Hook);
  if Opened then
    Exit(ErrorNone);
  Hook^.Open := False;
  if BindingIsGone(Binding) then
    Exit(ErrorNoDevice);
  { The controller could not fit it (its bandwidth, as Configure
    Endpoint answers), as Linux's -ENOSPC. }
  Result := ErrorNoSpace;
end;

procedure StartIsochronousOf(Context: Pointer);
var
  Binding: PUsbBinding;
begin
  Binding := PUsbBinding(Context);
  if not BindingIsGone(Binding) then
    UsbStartIsochronous(Binding^.Device);
end;

procedure CloseIsochronousOf(Context: Pointer; Endpoint: Byte);
var
  Binding: PUsbBinding;
  Index: Integer;
begin
  Binding := PUsbBinding(Context);
  UsbCloseIsochronousEndpoint(Binding^.Device, Endpoint);
  for Index := 0 to High(Binding^.Isochronous) do
    if Binding^.Isochronous[Index].Open and (Binding^.Isochronous[Index].Endpoint = Endpoint) then
      Binding^.Isochronous[Index].Open := False;
end;

function CurrentFrameOf(Context: Pointer): LongWord;
begin
  Result := UsbCurrentFrame(PUsbBinding(Context)^.Device);
end;

function DmaOf(Context: Pointer): PDmaAttributes;
begin
  Result := UsbDeviceDma(PUsbBinding(Context)^.Device);
end;

{ Claims the other interfaces of the function whose control interface
  is the one being bound (a video or audio control interface). }
procedure ClaimFunction(Binding: PUsbBinding; Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
var
  Interfaces: TUsbFunctionInterfaces;
  Index: Integer;
begin
  Binding^.ClaimedCount := 0;
  if UsbInterface^.InterfaceClass = $07 then
  begin
    { A printer: every printer interface of the device goes with the
      first bound (IPP over USB wants at least two, beside a legacy
      7/1/2 one), so one driver decides how to print. }
    for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
      if (Device^.Interfaces.Interfaces[Index].InterfaceClass = $07) and
         (Device^.Interfaces.Interfaces[Index].Number <> UsbInterface^.Number) and
         (Binding^.ClaimedCount <= High(Binding^.Claimed)) and
         UsbClaimInterface(Device, Device^.Interfaces.Interfaces[Index].Number) then
      begin
        Binding^.Claimed[Binding^.ClaimedCount] := Device^.Interfaces.Interfaces[Index].Number;
        Inc(Binding^.ClaimedCount);
      end;
    Exit;
  end;
  if not (((UsbInterface^.InterfaceClass in [$01, $0E]) and (UsbInterface^.Subclass = $01)) or
          ((UsbInterface^.InterfaceClass = $02) and (UsbInterface^.Subclass = $02))) then
    Exit;
  FindUsbFunctionInterfaces(Device^.Configuration, Device^.ConfigurationLength, UsbInterface^.Number, Interfaces);
  for Index := 1 to Interfaces.Count - 1 do
    if (Binding^.ClaimedCount <= High(Binding^.Claimed)) and UsbClaimInterface(Device, Interfaces.Numbers[Index]) then
    begin
      Binding^.Claimed[Binding^.ClaimedCount] := Interfaces.Numbers[Index];
      Inc(Binding^.ClaimedCount);
    end;
end;

{ --- Removal ---------------------------------------------------------------- }

procedure InterfaceRemoved(Device: PUsbDevice; Context: Pointer);
var
  Binding: PUsbBinding;
  Relay: PRelay;
  Events: array[0..0] of PEvent;
  Index: LongInt;
begin
  Binding := PUsbBinding(Context);
  if (Device = nil) or (Binding^.Device <> Device) or Binding^.Gone then
    Exit;
  Binding^.Gone := True;
  Relay := Binding^.Relay;
  if Relay = nil then
    Exit;
  MarkBusGone(Relay);
  Relay^.RemovalAsked := True;
  SignalEvent(Relay^.Work);
  Events[0] := @Relay^.RemovalDone;
  WaitForAnyEvent(@Events[0], 1, RemovalWaitMilliseconds, False, Index);
end;

function IsUsbRelayBinding(Context: Pointer): Boolean;
begin
  Result := (PtrUInt(Context) >= PtrUInt(@Bindings[0])) and (PtrUInt(Context) <= PtrUInt(@Bindings[MaximumBindings - 1]));
end;

function UsbRelayStop(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
begin
  InterfaceRemoved(Device, Context);
  Result := True;
end;

procedure UsbRelayForget(Device: PUsbDevice; Context: Pointer);
begin
end;

{ --- Binding ---------------------------------------------------------------- }

function ClaimBinding: PUsbBinding;
var
  Index: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  MakeBindingsReady;
  Result := nil;
  PreviousLevel := AcquireSpinLock(BindingsLock);
  for Index := 0 to MaximumBindings - 1 do
    { A binding is free once its device is gone and its relay ended. }
    if not Bindings[Index].InUse or (Bindings[Index].Gone and (Bindings[Index].Relay <> nil) and
       Bindings[Index].Relay^.WorkerEnded) then
    begin
      Bindings[Index].InUse := True;
      Result := @Bindings[Index];
      Break;
    end;
  ReleaseSpinLock(BindingsLock, PreviousLevel);
end;

function BindingNumber(Binding: PUsbBinding): LongInt;
begin
  Result := (PtrUInt(Binding) - PtrUInt(@Bindings[0])) div SizeOf(TUsbBinding);
end;

function BindInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; DriverName: PChar;
  ClassKind: LongWord; DualMode: Boolean; ProgramProcessId: QWord): PRelay;
var
  Binding: PUsbBinding;
  Setup: TRelaySetup;
  InterfaceIndex: LongInt;
  Node: PDeviceNode;
  DeviceName: array[0..DriverNameLength - 1] of Char;
  Identifier: array[0..DriverIdentifierLength - 1] of Char;
  Indexed: PIndexedDriver;
  Relay: PRelay;
begin
  Result := nil;
  InterfaceIndex := (PtrUInt(UsbInterface) - PtrUInt(@Device^.Interfaces.Interfaces[0])) div SizeOf(TUsbInterfaceInfo);
  if (InterfaceIndex < 0) or (InterfaceIndex >= Device^.Interfaces.InterfaceCount) then
    Exit;
  Node := Device^.InterfaceNodes[InterfaceIndex];
  if Node = nil then
    Exit;
  Binding := ClaimBinding;
  if Binding = nil then
    Exit;
  { The binding's last device (gone) may still report: pointers are
    compared, never followed. }
  Binding^.Gone := False;
  Binding^.Relay := nil;
  Binding^.Device := Device;
  Binding^.Info := UsbInterface^;
  Binding^.NodeId := Node^.Id;
  Binding^.OutOpened := 0;
  Binding^.BulkOpened := 0;
  FillMemory(@Binding^.Hooks[0], SizeOf(Binding^.Hooks), 0);
  FillMemory(@Binding^.Isochronous[0], SizeOf(Binding^.Isochronous), 0);
  ClaimFunction(Binding, Device, UsbInterface);
  CopyText(@Binding^.Location[0], @Node^.Location[0], SizeOf(Binding^.Location));
  BlankRelaySetup(Setup);
  Setup.DriverName := DriverName;
  Setup.LibraryName := DriverName;
  Setup.Identifier := @Identifier[0];
  CopyText(@Identifier[0], 'usb:', DriverIdentifierLength);
  AppendText(@Identifier[0], DriverIdentifierLength, @Node^.Location[0]);
  Setup.NodeId := Node^.Id;
  Setup.BusKind := DriverBusUsbInterface;
  Setup.ClassKind := ClassKind;
  Setup.DualMode := DualMode;
  Setup.ProgramProcessId := ProgramProcessId;
  Setup.WaitForDriver := (ProgramProcessId = 0) and not DriverIsInstalled(DriverName);
  Setup.Usb.Context := Binding;
  Setup.Usb.Describe := @DescribeInterface;
  Setup.Usb.Control := @ControlTransfer;
  Setup.Usb.InterruptOut := @InterruptOut;
  Setup.Usb.Bulk := @BulkTransfer;
  Setup.Usb.ClearHalt := @ClearHalt;
  Setup.Usb.StartReports := @StartReports;
  Setup.Usb.IsGone := @InterfaceIsGone;
  Setup.Usb.Configuration := @ConfigurationOf;
  Setup.Usb.SetInterface := @SetInterfaceOf;
  Setup.Usb.OpenIsochronous := @OpenIsochronousOf;
  Setup.Usb.StartIsochronous := @StartIsochronousOf;
  Setup.Usb.CloseIsochronous := @CloseIsochronousOf;
  Setup.Usb.CurrentFrame := @CurrentFrameOf;
  Setup.Usb.Dma := @DmaOf;
  Setup.Usb.StartBulkReads := @StartBulkReads;
  Setup.Usb.HoldReports := @HoldReportsOf;
  Setup.Usb.ReleaseReports := @ReleaseReportsOf;
  if ClassKind = DriverClassTest then
  begin
    { Programs read the test class: a device of its own. }
    CopyText(@DeviceName[0], DriverName, DriverNameLength - 4);
    AppendDecimalText(@DeviceName[0], DriverNameLength, BindingNumber(Binding));
    Setup.DeviceName := @DeviceName[0];
  end;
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
  UsbAddRemovalHandler(Device, @InterfaceRemoved, Binding);
  if ProgramProcessId = 0 then
    UsbSetInterfaceContext(Device, Binding)
  else
    Node^.DriverContext := Binding;
  Result := Relay;
end;

function BindUsbInterfaceToRelay(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; DriverName: PChar;
  ClassKind: LongWord; DualMode: Boolean): Boolean;
begin
  Result := BindInterface(Device, UsbInterface, DriverName, ClassKind, DualMode, 0) <> nil;
end;

function BindUsbInterfaceForProgram(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; DriverName: PChar;
  ProcessId: QWord): PRelay;
begin
  Result := BindInterface(Device, UsbInterface, DriverName, DriverClassService, False, ProcessId);
end;

function ReleaseProgramBinding(Relay: PRelay): QWord;
var
  Index: LongInt;
  Binding: PUsbBinding;
  PreviousLevel: TPriorityLevel;
  Device: PUsbDevice;
  Gone: Boolean;
begin
  Result := 0;
  MakeBindingsReady;
  Binding := nil;
  for Index := 0 to MaximumBindings - 1 do
    if Bindings[Index].InUse and (Bindings[Index].Relay = Relay) then
    begin
      Binding := @Bindings[Index];
      Break;
    end;
  if Binding = nil then
    Exit;
  Result := Binding^.NodeId;
  PreviousLevel := AcquireSpinLock(BindingsLock);
  Gone := Binding^.Gone;
  Binding^.Gone := True;
  Device := Binding^.Device;
  ReleaseSpinLock(BindingsLock, PreviousLevel);
  { Still plugged in: its removal no longer concerns the binding. }
  if not Gone then
    UsbRemoveHandlers(Device, Binding);
end;

function RelayOfNode(NodeId: QWord): PRelay;
var
  Index: LongInt;
begin
  MakeBindingsReady;
  for Index := 0 to MaximumBindings - 1 do
    if Bindings[Index].InUse and (Bindings[Index].NodeId = NodeId) and not Bindings[Index].Gone and
       (Bindings[Index].Relay <> nil) then
      Exit(Bindings[Index].Relay);
  Result := nil;
  if Assigned(OtherRelayOfNode) then
    Result := OtherRelayOfNode(NodeId);
end;

procedure DescribeBinding(NodeId: QWord; var Binding: TAbiDeviceBinding);
var
  Relay: PRelay;
begin
  Relay := RelayOfNode(NodeId);
  if Relay = nil then
    Exit;
  Binding.DriverMode := DeviceDriverModeUser;
  Binding.RelayId := Relay^.Id;
  case Relay^.Phase of
    PhaseRunning, PhaseProgram: Binding.RelayState := RelayStateRunning;
    PhaseRestartDelay: Binding.RelayState := RelayStateRecovering;
    PhaseFailed: Binding.RelayState := RelayStateFailed;
    PhaseRemoved: Binding.RelayState := RelayStateRemoved;
    PhaseWaitingForDriver: Binding.RelayState := RelayStateWaitingForDriver;
    PhaseWaitingForService: Binding.RelayState := RelayStateWaitingForService;
  else
    Binding.RelayState := RelayStateStarting;
  end;
  Binding.Restarts := Relay^.Restarts;
  Binding.HostProcessId := Relay^.HostProcessId;
  Binding.GrantKinds := Relay^.GrantKinds;
  if Relay^.Phase = PhaseProgram then
    Binding.HostProcessId := Relay^.ProgramProcessId;
end;

procedure InstallUserModeBindingQueries;
begin
  MakeBindingsReady;
  DescribeUserModeBinding := @DescribeBinding;
end;

{ --- User-mode only drivers ----------------------------------------------------- }

{ The probe of every user-mode only driver: the index entry of the
  driver being offered the interface (Device^.ProbingDriver), its
  matching entry's property condition, then the relay. }
function ProbeUserModeInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Driver: PIndexedDriver;
  InterfaceIndex: LongInt;
  Node: PDeviceNode;
  Match: PDeviceMatch;
  Index: LongWord;
begin
  Result := False;
  if Device^.ProbingDriver = nil then
    Exit;
  Driver := FindIndexedDriver(Device^.ProbingDriver);
  if Driver = nil then
    Exit;
  InterfaceIndex := (PtrUInt(UsbInterface) - PtrUInt(@Device^.Interfaces.Interfaces[0])) div SizeOf(TUsbInterfaceInfo);
  Node := Device^.InterfaceNodes[InterfaceIndex];
  if Node = nil then
    Exit;
  Match := FirstUsbMatch(@Driver^.Matches[0], Node^.Usb);
  if Match = nil then
    Exit;
  Index := LongWord(PtrUInt(Match^.Data));
  if not IndexedConditionHolds(Driver, Index, Node) then
    Exit;
  Result := BindUsbInterfaceToRelay(Device, UsbInterface, Device^.ProbingDriver, Driver^.ClassKind, False);
end;

procedure RegisterUserModeDriver(Driver: PIndexedDriver);
begin
  MakeBindingsReady;
  if Driver^.DescriptionRegistered or ((Driver^.Flags and DriverIndexDualMode) <> 0) or (Driver^.MatchCount = 0) then
    Exit;
  AcquireMutex(DescriptionLock);
  if not Driver^.DescriptionRegistered then
  begin
    FillMemory(@Driver^.Description, SizeOf(Driver^.Description), 0);
    Driver^.Description.Name := @Driver^.Name[0];
    Driver^.Description.Bus := DeviceBusUsb;
    Driver^.Description.Matches := @Driver^.Matches[0];
    Driver^.Description.Service := DeviceServiceIoSystem;
    Driver^.Description.BusRoutine := Pointer(@ProbeUserModeInterface);
    SetUsbInterfaceDriverStop(Driver^.Description, @UsbRelayStop, @UsbRelayForget);
    Driver^.DescriptionRegistered := RegisterLateUsbInterfaceDriver(@Driver^.Description);
    if Driver^.DescriptionRegistered then
    begin
      DebugBeginMessage;
      DebugWriteTag('relay');
      DebugWrite(@Driver^.Name[0]);
      DebugWriteLine(' (user mode) takes USB interfaces from now on');
      DebugEndMessage;
    end;
  end;
  ReleaseMutex(DescriptionLock);
end;

end.
