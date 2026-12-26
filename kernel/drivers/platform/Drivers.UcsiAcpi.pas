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
  ucsi_acpi: the UCSI mailbox of an ACPI device with PNP0CA0 among its
  ids (USBC000 on the laptops; Linux's drivers/usb/typec/ucsi/
  ucsi_acpi.c). The mailbox is the device's memory range, mapped
  write-back as Linux's memremap(MEMREMAP_WB) does: it is RAM the
  firmware shares, not registers (the AML's own uncached mapping of the
  same page stays coherent: the processors self-snoop). Its _DSM (UUID
  6f8398c2-7ca4-11e4-ad36-631042b5008f, revision 1) has the firmware
  send CONTROL to the PPM (function 1, after CONTROL is written) and
  bring VERSION, CCI and MESSAGE_IN up to date (function 2: before
  VERSION is read and in PPM_RESET's polling); a failed _DSM fails the
  operation. A Notify of the device is ucsi_acpi_notify: CCI read from
  the mailbox as it is, the connector it names noted, the thread woken
  (a command waiting completes). Linux's DMI quirk table has the LG
  gram only (no Framework, no MSI entry).

  The "ucsi" thread does as ucsi_init: PPM_RESET, the basic
  notifications, GET_CAPABILITY, each connector's capability, status,
  and the port's alternate modes, then every supported notification;
  then, as Linux, it waits for the PPM's notifications only (no
  polling) and handles each connector change as ucsi_handle_connector_
  change: GET_CONNECTOR_STATUS acknowledging the change, and with a
  partner its source PDOs (GET_PDOS) and alternate modes
  (GET_ALTERNATE_MODES, GET_CURRENT_CAM). Each connector is a Type-C
  port (Io.TypecConnectors, portN-1) and a power supply
  "ucsi-source-psy-USBC000:00N" (ucsi/psy.c), under the device's node.
}
unit Drivers.UcsiAcpi;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterUcsiAcpiDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Processes.Thread,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceFunctions,
  Io.TextBuffers,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Io.AcpiNamespace,
  Io.AcpiEvents,
  Io.PowerSupplyProperties,
  Io.PowerSupplies,
  Io.TypecStates,
  Io.TypecConnectors,
  Io.UcsiProtocol,
  Io.TypecAltModes,
  Io.TypecDisplayPort,
  Io.UcsiAltModes,
  Graphics.ConnectorHotplug,
  Debug.Output;

const
  UcsiFunctionsUuid: TAcpiUuid = ($C2, $98, $83, $6F, $A4, $7C, $E4, $11, $AD, $36, $63, $10, $42, $B5, $00, $8F);
  UcsiFunctionWrite = 1;
  UcsiFunctionRead = 2;
  MaximumConnectors = 4;
  MaximumInstances = 2;
  StopMilliseconds = 15000;

type
  PUcsiConnector = ^TUcsiConnector;
  TUcsiConnector = record
    Number: LongWord;
    Reading: TUcsiConnectorReading;
    PortModeCount: LongInt;
    PortModes: array[0..UcsiMaximumModes - 1] of TUcsiAltMode;
    Port: PTypecPort;
    Supply: PPowerSupply;
    { The connector's alternate modes (Io.UcsiAltModes) on the bus. }
    Alt: TUcsiAltConnector;
  end;

  PUcsi = ^TUcsi;
  TUcsi = record
    Device: PPlatformDevice;
    Node: PDeviceNode;
    Mailbox: PByte;
    MailboxBytes: QWord;
    Box: TUcsiMailbox;
    Capability: TUcsiCapability;
    ConnectorCount: LongInt;
    Connectors: array[0..MaximumConnectors - 1] of TUcsiConnector;
    Wake: TEvent;
    Ended: TEvent;
    Stopping: PtrUInt;
    { Connectors a notification's CCI named (bit N: connector N). }
    NotifiedConnectors: PtrUInt;
    Thread: Pointer;
  end;

var
  Instances: array[0..MaximumInstances - 1] of PtrUInt;
  NotifyRegistered: Boolean;

{ --- The transport (ucsi_acpi's operations) ----------------------------- }

{ ucsi_acpi_dsm: False if the _DSM could not be evaluated. }
function CallFunction(Ucsi: PUcsi; FunctionIndex: LongWord): Boolean;
begin
  LockAmlInterpreter;
  Result := EvaluateDeviceFunctionStatus(PAmlNode(Ucsi^.Device^.Node), UcsiFunctionsUuid, 1, FunctionIndex);
  UnlockAmlInterpreter;
  if not Result then
  begin
    DebugBeginMessage;
    DebugWriteTag('ucsi');
    DebugWrite('failed to evaluate _DSM ');
    DebugWriteDecimal(FunctionIndex);
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

function MailboxControl(Context: Pointer; Command: QWord): Boolean;
var
  Ucsi: PUcsi;
begin
  Ucsi := PUcsi(Context);
  if AtomicLoad(Ucsi^.Stopping) <> 0 then
    Exit(False);
  PQWord(Ucsi^.Mailbox + UcsiOffsetControl)^ := Command;
  { reinit_completion: what completes is this command's notification. }
  ResetEvent(Ucsi^.Wake);
  Result := CallFunction(Ucsi, UcsiFunctionWrite);
end;

function MailboxReadCci(Context: Pointer; Poll: Boolean; out Cci: LongWord): Boolean;
var
  Ucsi: PUcsi;
begin
  Ucsi := PUcsi(Context);
  Cci := 0;
  if AtomicLoad(Ucsi^.Stopping) <> 0 then
    Exit(False);
  if Poll and not CallFunction(Ucsi, UcsiFunctionRead) then
    Exit(False);
  Cci := PLongWord(Ucsi^.Mailbox + UcsiOffsetCci)^;
  Result := True;
end;

procedure MailboxReadMessage(Context: Pointer; Data: PByte; Size: LongWord);
var
  Ucsi: PUcsi;
  Index: LongInt;
begin
  Ucsi := PUcsi(Context);
  if Size > UcsiMailboxBytes - UcsiOffsetMessageIn then
    Size := UcsiMailboxBytes - UcsiOffsetMessageIn;
  for Index := 0 to LongInt(Size) - 1 do
    Data[Index] := PByte(Ucsi^.Mailbox + UcsiOffsetMessageIn)[Index];
end;

function MailboxWait(Context: Pointer; Milliseconds: LongWord): Boolean;
begin
  Result := WaitForEventWithOptions(PUcsi(Context)^.Wake, Milliseconds, False) = WaitSignaled;
end;

{ A Notify while AML runs (ucsi_acpi_notify and ucsi_notify_common):
  CCI as the mailbox has it, its connector noted, the thread woken. }
function NoteUcsiNotify(Node: Pointer; Value: QWord): Boolean;
var
  Index: LongInt;
  Ucsi: PUcsi;
  Cci: LongWord;
  Connector: LongWord;
begin
  Result := False;
  for Index := 0 to MaximumInstances - 1 do
  begin
    Ucsi := PUcsi(AtomicLoad(Instances[Index]));
    if (Ucsi <> nil) and (Ucsi^.Device^.Node = Node) then
    begin
      Cci := PLongWord(Ucsi^.Mailbox + UcsiOffsetCci)^;
      Connector := (Cci shr 1) and $7F;
      if ((Cci and UcsiCciBusy) = 0) and (Connector > 0) and (Connector < 32) then
        AtomicOr(Ucsi^.NotifiedConnectors, PtrUInt(1) shl Connector);
      SignalEvent(Ucsi^.Wake);
      Exit(True);
    end;
  end;
end;

{ --- Connectors ----------------------------------------------------------- }

{ ucsi_send_command for the alternate modes: the answer's length, or
  Linux's errno (busy, timed out, not supported, I/O). }
function AltModeCommand(Context: Pointer; Command: QWord; Data: PByte; Size: LongWord): LongInt;
begin
  Result := UcsiRunCommand(PUcsi(Context)^.Box, Command, Data, Size, False);
  case Result of
    UcsiBusy: Result := TypecErrorBusy;
    UcsiTimedOut: Result := TypecErrorTimedOut;
    UcsiNotSupported: Result := TypecErrorNotSupported;
    UcsiFailed, UcsiTransportFailed: Result := -5;
  end;
end;

{ ucsi_find_fwnode: the connector's child node of the UCSI device (no
  "reg" property is read: the Number-th child device, in the
  namespace's order). }
function ConnectorFirmwareNode(Ucsi: PUcsi; Number: LongWord): Pointer;
var
  Children: array[0..15] of PAmlNode;
  Count: LongInt;
  Child: PAmlNode;
begin
  Result := nil;
  if Ucsi^.Device^.Node = nil then
    Exit;
  Count := 0;
  Child := PAmlNode(Ucsi^.Device^.Node)^.FirstChild;
  while (Child <> nil) and (Count <= High(Children)) do
  begin
    if Child^.Kind = NodeDevice then
    begin
      Children[Count] := Child;
      Inc(Count);
    end;
    Child := Child^.NextSibling;
  end;
  { The namespace keeps the newest child first. }
  if (Number >= 1) and (LongInt(Number) <= Count) then
    Result := Children[Count - LongInt(Number)];
end;

{ The connector's alternate modes after a status: the partner's modes
  registered on a connection or a CAM change (ucsi_check_altmodes), taken
  away on a disconnection, and the drivers' work run. }
procedure SyncAltModes(Ucsi: PUcsi; Connector: PUcsiConnector; WasConnected: Boolean);
var
  State: TTypecPortState;
begin
  if not Connector^.Reading.Status.Connected then
  begin
    if UcsiPartnerModeCount(@Connector^.Alt) > 0 then
      UcsiUnregisterPartnerModes(@Connector^.Alt);
    Exit;
  end;
  UcsiPortState(Ucsi^.Capability, Connector^.Reading, State);
  Connector^.Alt.Port.DataHost := State.DataHost;
  if not WasConnected or ((Connector^.Reading.Status.Change and (UcsiChangeConnect or UcsiChangeCam)) <> 0) then
  begin
    if ((Connector^.Reading.Status.Change and UcsiChangeConnect) <> 0) and WasConnected then
      UcsiUnregisterPartnerModes(@Connector^.Alt);
    UcsiCheckAltModes(@Connector^.Alt);
  end;
  RunTypecPortWork(@Connector^.Alt.Port);
end;

function StatusSize(Ucsi: PUcsi): LongWord;
begin
  if Ucsi^.Box.Version >= UcsiVersion2_0 then
    Result := 19
  else
    Result := 16;
end;

procedure ReadPortModes(Ucsi: PUcsi; Connector: PUcsiConnector);
var
  Data: array[0..11] of Byte;
  Length: LongInt;
  Offset: LongInt;
  Entry: LongInt;
  Maximum: LongInt;
begin
  Connector^.PortModeCount := 0;
  if (Ucsi^.Capability.Features and UcsiFeatureAltModeDetails) = 0 then
    Exit;
  Maximum := Ucsi^.Capability.AltModes;
  if Maximum > UcsiMaximumModes then
    Maximum := UcsiMaximumModes;
  Offset := 0;
  while Offset < Maximum do
  begin
    FillMemory(@Data[0], SizeOf(Data), 0);
    Length := UcsiRunCommand(Ucsi^.Box, QWord(UcsiGetAlternateModes) or
      (QWord(UcsiRecipientConnector) shl 16) or (QWord(Connector^.Number) shl 24) or (QWord(Offset) shl 32),
      @Data[0], SizeOf(Data), False);
    if Length <= 0 then
      Exit;
    for Entry := 0 to Length div 6 - 1 do
    begin
      if (Entry > 1) or (Connector^.PortModeCount >= UcsiMaximumModes) then
        Break;
      Connector^.PortModes[Connector^.PortModeCount].Svid := Data[Entry * 6] or (Word(Data[Entry * 6 + 1]) shl 8);
      if Connector^.PortModes[Connector^.PortModeCount].Svid = 0 then
        Exit;
      Connector^.PortModes[Connector^.PortModeCount].ModeVdo := PLongWord(@Data[Entry * 6 + 2])^;
      Inc(Connector^.PortModeCount);
    end;
    Inc(Offset, Length div 6);
    if Length div 6 = 0 then
      Exit;
  end;
end;

procedure ReadPartnerModes(Ucsi: PUcsi; Connector: PUcsiConnector);
var
  Data: array[0..11] of Byte;
  Length: LongInt;
  Offset: LongInt;
  Entry: LongInt;
  Current: Byte;
  Index: LongInt;
  Svid: Word;
begin
  Connector^.Reading.PartnerModeCount := 0;
  Connector^.Reading.ActiveMode := -1;
  if (Ucsi^.Capability.Features and UcsiFeatureAltModeDetails) = 0 then
    Exit;
  Offset := 0;
  while Offset < UcsiMaximumModes do
  begin
    FillMemory(@Data[0], SizeOf(Data), 0);
    Length := UcsiRunCommand(Ucsi^.Box, QWord(UcsiGetAlternateModes) or (QWord(UcsiRecipientSop) shl 16) or
      (QWord(Connector^.Number) shl 24) or (QWord(Offset) shl 32), @Data[0], SizeOf(Data), False);
    if Length < 6 then
      Break;
    for Entry := 0 to Length div 6 - 1 do
    begin
      Svid := Data[Entry * 6] or (Word(Data[Entry * 6 + 1]) shl 8);
      if (Entry > 1) or (Svid = 0) or (Connector^.Reading.PartnerModeCount >= UcsiMaximumModes) then
        Break;
      Connector^.Reading.PartnerModes[Connector^.Reading.PartnerModeCount].Svid := Svid;
      Connector^.Reading.PartnerModes[Connector^.Reading.PartnerModeCount].ModeVdo := PLongWord(@Data[Entry * 6 + 2])^;
      Inc(Connector^.Reading.PartnerModeCount);
    end;
    if (Svid = 0) or (Length div 6 = 0) then
      Break;
    Inc(Offset, Length div 6);
  end;
  { ucsi_altmode_update_active: the port's mode it is in, by its SVID. }
  Current := $FF;
  if UcsiRunCommand(Ucsi^.Box, UcsiConnectorCommand(UcsiGetCurrentCam, Connector^.Number), @Current, 1,
    False) < 0 then
    Exit;
  if Current >= Connector^.PortModeCount then
    Exit;
  for Index := 0 to Connector^.Reading.PartnerModeCount - 1 do
    if Connector^.Reading.PartnerModes[Index].Svid = Connector^.PortModes[Current].Svid then
    begin
      Connector^.Reading.ActiveMode := Index;
      Exit;
    end;
end;

{ The partner's source capabilities (GET_PDOS, four at a time). }
procedure ReadPartnerPdos(Ucsi: PUcsi; Connector: PUcsiConnector);
var
  Data: array[0..15] of Byte;
  Length: LongInt;
  Offset: LongInt;
  Count: LongInt;
  Index: LongInt;
begin
  Connector^.Reading.PdoCount := 0;
  Offset := 0;
  while Offset < UcsiMaximumPdos do
  begin
    Count := UcsiMaximumPdos - Offset;
    if Count > 4 then
      Count := 4;
    FillMemory(@Data[0], SizeOf(Data), 0);
    Length := UcsiRunCommand(Ucsi^.Box, UcsiConnectorCommand(UcsiGetPdos, Connector^.Number) or
      (QWord(1) shl 23) or (QWord(Offset) shl 24) or (QWord(Count - 1) shl 32) or (QWord(1) shl 34),
      @Data[0], Count * 4, False);
    if Length < 4 then
      Exit;
    for Index := 0 to Length div 4 - 1 do
      if Connector^.Reading.PdoCount < UcsiMaximumPdos then
      begin
        Connector^.Reading.SourcePdos[Connector^.Reading.PdoCount] := PLongWord(@Data[Index * 4])^;
        Inc(Connector^.Reading.PdoCount);
      end;
    if Length div 4 < Count then
      Exit;
    Inc(Offset, Count);
  end;
end;

procedure Publish(Ucsi: PUcsi; Connector: PUcsiConnector);
var
  State: TTypecPortState;
  Values: TPowerSupplyValues;
begin
  UcsiPortState(Ucsi^.Capability, Connector^.Reading, State);
  UpdateTypecPort(Connector^.Port, State);
  UcsiSupplyValues(Ucsi^.Capability, Connector^.Reading, Values);
  if Connector^.Supply <> nil then
    UpdatePowerSupply(Connector^.Supply, Values);
end;

{ GET_CONNECTOR_STATUS (Acknowledge: the change it reports), then what
  a partner has. }
procedure ReadConnector(Ucsi: PUcsi; Connector: PUcsiConnector; Acknowledge: Boolean);
var
  Data: array[0..23] of Byte;
  WasConnected: Boolean;
begin
  FillMemory(@Data[0], SizeOf(Data), 0);
  WasConnected := Connector^.Reading.Status.Connected;
  if UcsiRunCommand(Ucsi^.Box, UcsiConnectorCommand(UcsiGetConnectorStatus, Connector^.Number), @Data[0],
    StatusSize(Ucsi), Acknowledge) < 0 then
    Exit;
  DecodeUcsiConnectorStatus(@Data[0], Ucsi^.Box.Version, Connector^.Reading.Status);
  if not Connector^.Reading.Status.Connected then
  begin
    Connector^.Reading.PdoCount := 0;
    Connector^.Reading.PartnerModeCount := 0;
    Connector^.Reading.ActiveMode := -1;
  end
  else
  begin
    if Connector^.Reading.Status.PowerOperationMode = UcsiOpModePd then
    begin
      if not WasConnected or ((Connector^.Reading.Status.Change and
        (UcsiChangeConnect or UcsiChangePdos or UcsiChangeOpMode or UcsiChangePowerLevel)) <> 0) or
        (Connector^.Reading.PdoCount = 0) then
        ReadPartnerPdos(Ucsi, Connector);
    end
    else
      Connector^.Reading.PdoCount := 0;
    if not WasConnected or ((Connector^.Reading.Status.Change and (UcsiChangeConnect or UcsiChangeCam)) <> 0) then
      ReadPartnerModes(Ucsi, Connector);
  end;
  SyncAltModes(Ucsi, Connector, WasConnected);
  Publish(Ucsi, Connector);
end;

procedure RegisterConnector(Ucsi: PUcsi; Connector: PUcsiConnector);
var
  Data: array[0..15] of Byte;
  Name: array[0..47] of Char;
  Description: TPowerSupplyDescription;
begin
  FillMemory(@Data[0], SizeOf(Data), 0);
  if UcsiRunCommand(Ucsi^.Box, UcsiConnectorCommand(UcsiGetConnectorCapability, Connector^.Number), @Data[0],
    SizeOf(Data), False) >= 0 then
    DecodeUcsiConnectorCapability(@Data[0], Ucsi^.Box.Version, Connector^.Reading.Capability);
  ReadPortModes(Ucsi, Connector);
  InitializeUcsiAltConnector(Connector^.Alt, Ucsi, @AltModeCommand, Connector^.Number, Ucsi^.Box.Version,
    Ucsi^.Capability.Features, Ucsi^.Capability.AltModes);
  Connector^.Alt.Port.FirmwareNode := ConnectorFirmwareNode(Ucsi, Connector^.Number);
  UcsiRegisterPortModes(@Connector^.Alt);
  Connector^.Port := RegisterTypecPort(Ucsi^.Node, Connector^.Number - 1);
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'ucsi-source-psy-');
  AppendText(@Name[0], SizeOf(Name), @Ucsi^.Device^.HardwareId[0]);
  AppendText(@Name[0], SizeOf(Name), ':00');
  AppendDecimalText(@Name[0], SizeOf(Name), Connector^.Number);
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Name := @Name[0];
  Description.SupplyType := PowerSupplyTypeUsb;
  Connector^.Supply := RegisterPowerSupply(Ucsi^.Node, Description);
  ReadConnector(Ucsi, Connector, False);
end;

function Initialize(Ucsi: PUcsi): Boolean;
var
  Data: array[0..15] of Byte;
  Index: LongInt;
  Version: Word;
begin
  Result := False;
  if not CallFunction(Ucsi, UcsiFunctionRead) then
    Exit;
  Version := PWord(Ucsi^.Mailbox + UcsiOffsetVersion)^;
  if Version = 0 then
    Version := $0100;
  Ucsi^.Box.Version := Version;
  if not UcsiResetPpm(Ucsi^.Box) then
  begin
    DebugWriteLine('[ucsi] the PPM did not reset');
    Exit;
  end;
  if UcsiRunCommand(Ucsi^.Box, UcsiSetNotificationEnable or UcsiNotifyCommandComplete or UcsiNotifyError, nil, 0,
    False) < 0 then
    Exit;
  FillMemory(@Data[0], SizeOf(Data), 0);
  if UcsiRunCommand(Ucsi^.Box, UcsiGetCapability, @Data[0], SizeOf(Data), False) < 0 then
    Exit;
  DecodeUcsiCapability(@Data[0], Ucsi^.Capability);
  if Ucsi^.Capability.Connectors = 0 then
  begin
    DebugWriteLine('[ucsi] the PPM has no connectors');
    Exit;
  end;
  Ucsi^.ConnectorCount := Ucsi^.Capability.Connectors;
  if Ucsi^.ConnectorCount > MaximumConnectors then
    Ucsi^.ConnectorCount := MaximumConnectors;
  for Index := 0 to Ucsi^.ConnectorCount - 1 do
  begin
    Ucsi^.Connectors[Index].Number := Index + 1;
    Ucsi^.Connectors[Index].Reading.ActiveMode := -1;
    RegisterConnector(Ucsi, @Ucsi^.Connectors[Index]);
  end;
  UcsiRunCommand(Ucsi^.Box, UcsiSetNotificationEnable or
    UcsiSupportedNotifications(Ucsi^.Capability, Ucsi^.Box.Version), nil, 0, False);
  DebugBeginMessage;
  DebugWriteTag('ucsi');
  DebugWrite('UCSI ');
  DebugWriteDecimal((Version shr 8) and $FF);
  DebugWrite('.');
  DebugWriteDecimal((Version shr 4) and $0F);
  DebugWrite(', ');
  DebugWriteDecimal(Ucsi^.ConnectorCount);
  DebugWriteLine(' connectors');
  DebugEndMessage;
  Result := True;
end;

{ The connectors that changed: those notifications and commands' CCIs
  named, until none is left (a change during a read comes round again). }
procedure HandleChanges(Ucsi: PUcsi);
var
  Pending: LongWord;
  Index: LongInt;
begin
  while AtomicLoad(Ucsi^.Stopping) = 0 do
  begin
    Pending := Ucsi^.Box.PendingConnectors or LongWord(AtomicExchange(Ucsi^.NotifiedConnectors, 0));
    Ucsi^.Box.PendingConnectors := 0;
    if Pending = 0 then
      Exit;
    for Index := 0 to Ucsi^.ConnectorCount - 1 do
      if (Pending and (LongWord(1) shl Ucsi^.Connectors[Index].Number)) <> 0 then
        ReadConnector(Ucsi, @Ucsi^.Connectors[Index], True);
  end;
end;

{ ucsi_init's end: a connector CCI already names (read_cci, as it is). }
procedure NoteStartingCci(Ucsi: PUcsi);
var
  Cci: LongWord;
  Connector: LongWord;
begin
  Cci := PLongWord(Ucsi^.Mailbox + UcsiOffsetCci)^;
  Connector := (Cci shr 1) and $7F;
  if ((Cci and UcsiCciBusy) = 0) and (Connector > 0) and (Connector < 32) then
    Ucsi^.Box.PendingConnectors := Ucsi^.Box.PendingConnectors or (LongWord(1) shl Connector);
end;

procedure RunUcsi(Context: Pointer);
var
  Ucsi: PUcsi;
begin
  Ucsi := PUcsi(Context);
  if Initialize(Ucsi) then
  begin
    NoteStartingCci(Ucsi);
    while AtomicLoad(Ucsi^.Stopping) = 0 do
    begin
      HandleChanges(Ucsi);
      { Notifications only, as Linux: no polling. }
      WaitForEventWithOptions(Ucsi^.Wake, InfiniteTimeout, False);
    end;
  end;
  SignalEvent(Ucsi^.Ended);
end;

{ --- The driver ---------------------------------------------------------------- }

function ProbeUcsi(Device: PPlatformDevice): Boolean;
var
  Ucsi: PUcsi;
  Index: LongInt;
  Slot: LongInt;
begin
  Result := False;
  if (Device^.Node = nil) or (FindChild(PAmlNode(Device^.Node), SegmentOf('_DSM')) = nil) then
    Exit;
  Slot := -1;
  for Index := MaximumInstances - 1 downto 0 do
    if AtomicLoad(Instances[Index]) = 0 then
      Slot := Index;
  if Slot < 0 then
    Exit;
  Ucsi := AllocateZeroedKernelMemory(SizeOf(TUcsi));
  if Ucsi = nil then
    Exit;
  Ucsi^.Device := Device;
  Ucsi^.Node := PDeviceNode(Device^.DeviceNode);
  Ucsi^.Mailbox := PByte(MapPlatformMemoryWriteBack(Device, 0, Ucsi^.MailboxBytes));
  if (Ucsi^.Mailbox = nil) or (Ucsi^.MailboxBytes < UcsiMailboxBytes) then
  begin
    DebugWriteLine('[ucsi] no mailbox (the device''s memory range)');
    if Ucsi^.Mailbox <> nil then
      UnmapDeviceMemory(Ucsi^.Mailbox, Ucsi^.MailboxBytes);
    FreeKernelMemory(Ucsi);
    Exit;
  end;
  InitializeEvent(Ucsi^.Wake, EventKindSynchronization, False);
  InitializeEvent(Ucsi^.Ended, EventKindNotification, False);
  Ucsi^.Box.Transport.Context := Ucsi;
  Ucsi^.Box.Transport.Control := @MailboxControl;
  Ucsi^.Box.Transport.ReadCci := @MailboxReadCci;
  Ucsi^.Box.Transport.ReadMessage := @MailboxReadMessage;
  Ucsi^.Box.Transport.Wait := @MailboxWait;
  Ucsi^.Box.Notifications := True;
  AtomicStore(Instances[Slot], PtrUInt(Ucsi));
  Ucsi^.Thread := CreateSystemThread(@RunUcsi, Ucsi, DefaultThreadPriority, 'ucsi', False);
  if Ucsi^.Thread = nil then
  begin
    AtomicStore(Instances[Slot], 0);
    UnmapDeviceMemory(Ucsi^.Mailbox, Ucsi^.MailboxBytes);
    FreeKernelMemory(Ucsi);
    Exit;
  end;
  if Ucsi^.Node <> nil then
    Ucsi^.Node^.DriverContext := Ucsi;
  Result := True;
end;

function StopUcsi(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Ucsi: PUcsi;
  Index: LongInt;
begin
  Result := True;
  if Node = nil then
    Exit;
  Ucsi := PUcsi(Node^.DriverContext);
  if Ucsi = nil then
    Exit;
  AtomicStore(Ucsi^.Stopping, 1);
  SignalEvent(Ucsi^.Wake);
  if WaitForEventWithOptions(Ucsi^.Ended, StopMilliseconds, False) <> WaitSignaled then
    Exit(False);
  for Index := 0 to MaximumInstances - 1 do
    if AtomicLoad(Instances[Index]) = PtrUInt(Ucsi) then
      AtomicStore(Instances[Index], 0);
  for Index := 0 to Ucsi^.ConnectorCount - 1 do
  begin
    { The thread has ended: the modes are this thread's now. }
    UcsiUnregisterPortModes(@Ucsi^.Connectors[Index].Alt);
    UnregisterTypecPort(Ucsi^.Connectors[Index].Port);
    Ucsi^.Connectors[Index].Port := nil;
    UnregisterPowerSupply(Ucsi^.Connectors[Index].Supply);
    Ucsi^.Connectors[Index].Supply := nil;
  end;
end;

procedure RemoveUcsi(Device: PPlatformDevice; Node: PDeviceNode);
var
  Ucsi: PUcsi;
begin
  if Node = nil then
    Exit;
  Ucsi := PUcsi(Node^.DriverContext);
  if Ucsi = nil then
    Exit;
  Node^.DriverContext := nil;
  UnmapDeviceMemory(Ucsi^.Mailbox, Ucsi^.MailboxBytes);
  FreeKernelMemory(Ucsi);
end;

const
  UcsiIds: array[0..1] of PChar = ('PNP0CA0', nil);
  UcsiDriver: TPlatformDriver = (Name: 'ucsi_acpi'; Ids: @UcsiIds[0]; Probe: @ProbeUcsi);

procedure RegisterUcsiAcpiDriver;
begin
  if not NotifyRegistered then
  begin
    RegisterNotifyHandler(@NoteUcsiNotify);
    NotifyRegistered := True;
  end;
  { The DisplayPort alternate mode driver, its HPD to the connectors. }
  TypecDisplayPortHotplugSink := @ReportConnectorHotplug;
  RegisterTypecDisplayPortDriver;
  RegisterAcpiPlatformDriver(UcsiDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(UcsiDriver, @StopUcsi, @RemoveUcsi, nil, nil);
end;

end.
