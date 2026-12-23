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
  PCI Express Advanced Error Reporting and Downstream Port Containment,
  native (where the firmware granted them: Io.PciHostControl), as
  Linux's aer.c and dpc.c do it (behaviour only).

  At start, on every PCI Express function of a native segment (Linux's
  pci_aer_init): the AER status cleared, advisory non-fatal errors
  unmasked where the function reports errors by role, error reporting
  on in Device Control (correctable, non-fatal, fatal, unsupported
  request: Linux's PCI_EXP_AER_FLAGS); ECRC left as the firmware set it
  (Linux's default policy). Then each root port and event collector
  with AER (aer_enable_rootport): system errors on messages off in Root
  Control, its status cleared, its interrupt connected (MSI, else its
  line; a port with neither is polled each second), and the root error
  command set to interrupt on correctable, non-fatal and fatal
  messages. Ports with DPC (root and downstream ports, when DPC is
  native too): containment on ERR_FATAL with its interrupt (dpc_probe).

  The interrupt (no locks: configuration space is memory mapped) takes
  the root error status and source id and clears them, or a DPC
  trigger's status, into Io.HardwareErrorPending, and wakes the hardware
  errors thread by a deferred call. There (aer_isr_one_error): the
  reporting function is found by its requester id (or every function
  below the port with an error, when several reported), its status
  decoded (Io.PciErrorDecode) into a record and cleared; an
  uncorrectable error starts recovery (Io.PciErrorRecovery) of what is
  below the port above the function; a containment releases the port
  only through recovery.
}
unit Io.PciErrorReporting;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Pci;

{ After the ACPI namespace (for _OSC) and the hardware errors thread. }
procedure StartPciErrorReporting;
{ For a function found after start (hot plug): error reporting on as at
  start. }
procedure EnablePciFunctionErrorReporting(Device: PPciDevice);
function PciErrorReportingPortCount: LongWord;
function PciContainmentPortCount: LongWord;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Arch.TrapFrame,
  Kernel.DeferredCalls,
  Debug.Output,
  Io.DeviceNodes,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Io.PciHostControl,
  Io.PciErrorDecode,
  Io.PciErrorRecovery,
  Io.HardwareErrorPending,
  Io.HardwareErrorRecords,
  Io.HardwareErrorService,
  Io.HardwareErrorText;

const
  MaximumPorts = 32;
  PciExtendedCapabilityErrors = $0001;
  PciExtendedCapabilityContainment = $001D;
  ExpressCapabilities = $02;
  PortTypeEndpoint = 0;
  PortTypeLegacyEndpoint = 1;
  PortTypeRootPort = 4;
  PortTypeUpstream = 5;
  PortTypeDownstream = 6;
  PortTypeIntegratedEndpoint = 9;
  PortTypeEventCollector = 10;
  SecondaryBusRegister = $19;
  SubordinateBusRegister = $1A;
  PollMilliseconds = 1000;
  NanosecondsPerMillisecond = QWord(1000000);

  { Pending words. }
  WordPort = 0;
  WordEvent = 1;
  WordRootStatus = 2;
  WordSourceId = 3;
  WordContainmentStatus = 4;
  WordContainmentSource = 5;
  EventErrorMessage = 1;
  EventContainment = 2;

type
  TErrorPort = record
    Device: PPciDevice;
    Express: Word;
    Errors: Word;
    Containment: Word;
    Interrupt: TPciInterruptKind;
    LineConnected: Boolean;
  end;
  PErrorPort = ^TErrorPort;

var
  Ports: array[0..MaximumPorts - 1] of TErrorPort;
  PortCount: LongWord;
  ContainmentCount: LongWord;
  PolledPorts: LongWord;
  WakeCall: TDeferredCall;

function PciErrorReportingPortCount: LongWord;
begin
  Result := PortCount;
end;

function PciContainmentPortCount: LongWord;
begin
  Result := ContainmentCount;
end;

function PortTypeOf(Device: PPciDevice; Express: Word): LongWord;
begin
  Result := (PciRead16(Device, Express + ExpressCapabilities) shr 4) and $F;
end;

procedure EnablePciFunctionErrorReporting(Device: PPciDevice);
var
  Express, Errors: Word;
begin
  if (Device = nil) or Device^.Removed or not PciErrorReportingIsNative(Device^.Segment) then
    Exit;
  Express := FindPciCapability(Device, PciCapabilityExpress);
  Errors := FindPciExtendedCapability(Device, PciExtendedCapabilityErrors);
  if (Express = 0) or (Errors = 0) then
    Exit;
  if (PciRead32(Device, Express + ExpressDeviceCapability) and ExpressDeviceCapabilityRoleBased) <> 0 then
    PciWrite32(Device, Errors + AerCorrectableMask,
      PciRead32(Device, Errors + AerCorrectableMask) and not AerCorrectableAdvisoryNonFatal);
  ClearPciErrorStatus(Device);
  PciWrite16(Device, Express + ExpressDeviceControl,
    PciRead16(Device, Express + ExpressDeviceControl) or ExpressDeviceControlErrorReporting);
end;

{ Linux's pci_configure_serr, done at enumeration whoever drives AER:
  bridges forward error messages from below only with SERR# enabled. }
procedure EnableBridgeErrorForwarding(Device: PPciDevice);
var
  Control: Word;
begin
  if (Device = nil) or Device^.Removed or (Device^.HeaderType <> PciHeaderTypeBridge) then
    Exit;
  Control := PciRead16(Device, PciBridgeControl);
  if (Control and PciBridgeControlSystemError) = 0 then
    PciWrite16(Device, PciBridgeControl, Control or PciBridgeControlSystemError);
end;

{ --- The interrupt (no locks, no logging) --- }

function TakePortEvents(Index: LongWord): Boolean;
var
  Port: PErrorPort;
  Status, Source: LongWord;
  Containment: Word;
  Pending: TPendingHardwareError;
begin
  Result := False;
  Port := @Ports[Index];
  if Port^.Errors <> 0 then
  begin
    Status := PciRead32(Port^.Device, Port^.Errors + AerRootStatus);
    if (Status <> $FFFFFFFF) and ((Status and AerRootStatusMask) <> 0) then
    begin
      Source := PciRead32(Port^.Device, Port^.Errors + AerErrorSourceId);
      PciWrite32(Port^.Device, Port^.Errors + AerRootStatus, Status);
      ZeroMemory(@Pending, SizeOf(Pending));
      Pending.Kind := PendingKindPciExpress;
      Pending.Words[WordPort] := Index;
      Pending.Words[WordEvent] := EventErrorMessage;
      Pending.Words[WordRootStatus] := Status;
      Pending.Words[WordSourceId] := Source;
      PutPendingHardwareError(Pending);
      Result := True;
    end;
  end;
  if Port^.Containment <> 0 then
  begin
    Containment := PciRead16(Port^.Device, Port^.Containment + DpcStatus);
    if (Containment <> $FFFF) and ((Containment and DpcStatusTrigger) <> 0) and
       ((Containment and DpcStatusInterrupt) <> 0) then
    begin
      { The trigger stays (the link stays down) until recovery. }
      PciWrite16(Port^.Device, Port^.Containment + DpcStatus, DpcStatusInterrupt);
      ZeroMemory(@Pending, SizeOf(Pending));
      Pending.Kind := PendingKindPciExpress;
      Pending.Words[WordPort] := Index;
      Pending.Words[WordEvent] := EventContainment;
      Pending.Words[WordContainmentStatus] := Containment;
      Pending.Words[WordContainmentSource] := PciRead16(Port^.Device, Port^.Containment + DpcSourceId);
      PutPendingHardwareError(Pending);
      Result := True;
    end;
  end;
end;

procedure HandlePortInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  if TakePortEvents(LongWord(PtrUInt(Context))) then
    QueueDeferredCall(WakeCall);
end;

procedure WakeService(Context: Pointer);
begin
  WakeHardwareErrorService;
end;

{ Ports without an interrupt. }
function PollPorts(Now: QWord): QWord;
var
  Index: LongWord;
begin
  for Index := 1 to PortCount do
    if (Ports[Index - 1].Interrupt = PciInterruptNone) and not Ports[Index - 1].LineConnected then
      TakePortEvents(Index - 1);
  Result := Now + PollMilliseconds * NanosecondsPerMillisecond;
end;

{ --- The thread --- }

function FunctionOfId(Port: PPciDevice; Id: Word): PPciDevice;
begin
  Result := FindPciFunction(Port^.Segment, Id shr 8, (Id shr 3) and $1F, Id and 7);
end;

{ The port above Device whose functions are recovered: Device itself
  when it is a port or integrated endpoint (Linux's pcie_do_recovery). }
function RecoveryPortOf(Device: PPciDevice): PPciDevice;
var
  Express: Word;
  Kind: LongWord;
  Node: PDeviceNode;
begin
  Result := Device;
  Express := FindPciCapability(Device, PciCapabilityExpress);
  if Express = 0 then
    Exit;
  Kind := PortTypeOf(Device, Express);
  if Kind in [PortTypeRootPort, PortTypeDownstream, PortTypeIntegratedEndpoint, PortTypeEventCollector] then
    Exit;
  Node := FindDeviceNodeOfBusDevice(DeviceBusPci, Device);
  if (Node <> nil) and (Node^.Parent <> nil) and (Node^.Parent^.Bus = DeviceBusPci) and
     (Node^.Parent^.BusDevice <> nil) then
    Result := PPciDevice(Node^.Parent^.BusDevice);
end;

procedure AddRecovery(var Entry: TAbiHardwareErrorRecord; Port: PPciDevice; Frozen, Contained: Boolean);
var
  Outcome: TPciRecoveryOutcome;
  Reason: PChar;
begin
  Outcome := RecoverFromPciError(Port, Frozen, Contained, Reason);
  BeginDetail(Entry, 'Recovery');
  case Outcome of
    PciRecoveredWithoutAction: AppendDetail(Entry, 'nothing to do');
    PciRecovered: AppendDetail(Entry, 'recovered');
    PciRecoveryFailed: AppendDetail(Entry, 'failed');
    PciRecoveryNeedsRestart: AppendDetail(Entry, 'needs the drivers restarted');
  end;
  if Reason <> nil then
  begin
    AppendDetail(Entry, ': ');
    AppendDetail(Entry, Reason);
  end;
  EndDetail(Entry);
  if Outcome in [PciRecoveredWithoutAction, PciRecovered] then
    Entry.Flags := Entry.Flags or HardwareErrorFlagDeviceRecovered;
end;

{ One function's error: its record, status cleared, recovery. True if it
  had one of the kind. }
function ReportFunction(Device: PPciDevice; Correctable, Fatal: Boolean; Port: PErrorPort): Boolean;
var
  Errors: Word;
  Uncorrectable, UncorrectableMask, Severity, CorrectableStatus, CorrectableMask, Control: LongWord;
  HeaderLog: array[0..3] of LongWord;
  Index: Integer;
  Entry: TAbiHardwareErrorRecord;
  RecordSeverity: LongWord;
begin
  Result := False;
  Errors := FindPciExtendedCapability(Device, PciExtendedCapabilityErrors);
  if Errors = 0 then
    Exit;
  Uncorrectable := PciRead32(Device, Errors + AerUncorrectableStatus);
  UncorrectableMask := PciRead32(Device, Errors + AerUncorrectableMask);
  Severity := PciRead32(Device, Errors + AerUncorrectableSeverity);
  CorrectableStatus := PciRead32(Device, Errors + AerCorrectableStatus);
  CorrectableMask := PciRead32(Device, Errors + AerCorrectableMask);
  Control := PciRead32(Device, Errors + AerCapabilityControl);
  if Uncorrectable = $FFFFFFFF then
    Exit;
  if Correctable then
  begin
    if (CorrectableStatus and not CorrectableMask) = 0 then
      Exit;
    Uncorrectable := 0;
    RecordSeverity := HardwareErrorSeverityCorrected;
  end
  else
  begin
    if (Uncorrectable and not UncorrectableMask) = 0 then
      Exit;
    CorrectableStatus := 0;
    if Fatal then
      RecordSeverity := HardwareErrorSeverityFatal
    else
      RecordSeverity := HardwareErrorSeverityRecoverable;
  end;
  for Index := 0 to 3 do
    HeaderLog[Index] := PciRead32(Device, Errors + AerHeaderLog + 4 * Index);

  StartHardwareErrorRecord(Entry, HardwareErrorSourcePciExpress, RecordSeverity, HardwareErrorComponentPciDevice);
  SetPciFunction(Entry, Device^.Segment, Device^.Bus, Device^.Device, Device^.FunctionNumber);
  if Correctable then
    AddSummary(Entry, 'PCIe correctable error')
  else if Fatal then
    AddSummary(Entry, 'PCIe uncorrectable error (fatal)')
  else
    AddSummary(Entry, 'PCIe uncorrectable error (non-fatal)');
  AddSummary(Entry, ', ');
  AddSummaryHex(Entry, Device^.VendorId, 4);
  AddSummary(Entry, ':');
  AddSummaryHex(Entry, Device^.DeviceId, 4);
  DescribeAerStatus(Entry, Uncorrectable, UncorrectableMask, Severity, CorrectableStatus, CorrectableMask, Control,
    @HeaderLog[0]);
  BeginDetail(Entry, 'Reported to');
  AppendPciAddress(@Entry.Details[0], SizeOf(Entry.Details), Port^.Device^.Segment, Port^.Device^.Bus,
    Port^.Device^.Device, Port^.Device^.FunctionNumber);
  EndDetail(Entry);

  { Linux clears correctable and non-fatal status at once; fatal status
    after the reset, which recovery does. }
  if Correctable then
    PciWrite32(Device, Errors + AerCorrectableStatus, CorrectableStatus)
  else
  begin
    PciWrite32(Device, Errors + AerUncorrectableStatus, Uncorrectable and not Severity);
    AddRecovery(Entry, RecoveryPortOf(Device), Fatal, False);
  end;
  SubmitHardwareErrorRecord(Entry);
  Result := True;
end;

{ Every function below Port (and Port) with an error of the kind
  (Linux's find_source_device when several reported, or the id is 0). }
procedure ReportBelow(Port: PErrorPort; Correctable, Fatal: Boolean);
var
  Index: Integer;
  Device: PPciDevice;
  Secondary, Subordinate: Byte;
  Found: Boolean;
begin
  Secondary := PciRead8(Port^.Device, SecondaryBusRegister);
  Subordinate := PciRead8(Port^.Device, SubordinateBusRegister);
  Found := ReportFunction(Port^.Device, Correctable, Fatal, Port);
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Device := PciDeviceAt(Index);
    if (Device = nil) or Device^.Removed or (Device = Port^.Device) or (Device^.Segment <> Port^.Device^.Segment) or
       (Device^.Bus < Secondary) or (Device^.Bus > Subordinate) then
      Continue;
    if ReportFunction(Device, Correctable, Fatal, Port) then
      Found := True;
  end;
  if not Found then
  begin
    DebugBeginMessage;
    DebugWriteTag('hardware');
    DebugWriteLine('PCIe error message without a function that has the error (AER)');
    DebugEndMessage;
  end;
end;

procedure HandleErrorMessage(Port: PErrorPort; Status, Source: LongWord);
var
  Device: PPciDevice;
  Fatal: Boolean;
begin
  if (Status and AerRootStatusCorrectable) <> 0 then
  begin
    Device := nil;
    if (Status and AerRootStatusMultipleCorrectable) = 0 then
      Device := FunctionOfId(Port^.Device, Word(Source));
    if (Device = nil) or not ReportFunction(Device, True, False, Port) then
      ReportBelow(Port, True, False);
  end;
  if (Status and AerRootStatusUncorrectable) <> 0 then
  begin
    Fatal := (Status and AerRootStatusFatalReceived) <> 0;
    Device := nil;
    if (Status and AerRootStatusMultipleUncorrectable) = 0 then
      Device := FunctionOfId(Port^.Device, Word(Source shr 16));
    if (Device = nil) or not ReportFunction(Device, False, Fatal, Port) then
      ReportBelow(Port, False, Fatal);
  end;
end;

procedure HandleContainment(Port: PErrorPort; Status, Source: Word);
var
  Entry: TAbiHardwareErrorRecord;
  Device: PPciDevice;
  Errors: Word;
  HeaderLog: array[0..3] of LongWord;
  Index: Integer;
begin
  Device := Port^.Device;
  StartHardwareErrorRecord(Entry, HardwareErrorSourcePortContainment, HardwareErrorSeverityRecoverable,
    HardwareErrorComponentPciDevice);
  SetPciFunction(Entry, Device^.Segment, Device^.Bus, Device^.Device, Device^.FunctionNumber);
  AddSummary(Entry, 'PCIe link contained (DPC) after an uncorrectable error below the port');
  DescribeDpcStatus(Entry, Status, Source);
  { An unmasked uncorrectable error of the port itself: its AER status
    (Linux's dpc_process_error). }
  Errors := Port^.Errors;
  if (((Status shr DpcStatusReasonShift) and 3) = 0) and (Errors <> 0) then
  begin
    for Index := 0 to 3 do
      HeaderLog[Index] := PciRead32(Device, Errors + AerHeaderLog + 4 * Index);
    DescribeAerStatus(Entry, PciRead32(Device, Errors + AerUncorrectableStatus),
      PciRead32(Device, Errors + AerUncorrectableMask), PciRead32(Device, Errors + AerUncorrectableSeverity), 0, 0,
      PciRead32(Device, Errors + AerCapabilityControl), @HeaderLog[0]);
  end;
  AddRecovery(Entry, Device, True, True);
  SubmitHardwareErrorRecord(Entry);
end;

function DecodePending(constref Pending: TPendingHardwareError; out Entry: TAbiHardwareErrorRecord): Boolean;
var
  Index: QWord;
begin
  ZeroMemory(@Entry, SizeOf(Entry));
  Result := False;
  Index := Pending.Words[WordPort];
  if Index >= PortCount then
    Exit;
  case Pending.Words[WordEvent] of
    EventErrorMessage:
      HandleErrorMessage(@Ports[Index], LongWord(Pending.Words[WordRootStatus]),
        LongWord(Pending.Words[WordSourceId]));
    EventContainment:
      HandleContainment(@Ports[Index], Word(Pending.Words[WordContainmentStatus]),
        Word(Pending.Words[WordContainmentSource]));
  end;
end;

procedure ContributeSummary(var Summary: TAbiHardwareErrorSummary);
begin
  Summary.ErrorReportingPorts := PortCount;
  Summary.ContainmentPorts := ContainmentCount;
end;

{ --- Start --- }

procedure EnableContainment(Port: PErrorPort);
var
  Control: Word;
begin
  if not PciPortContainmentIsNative(Port^.Device^.Segment) then
    Exit;
  Port^.Containment := FindPciExtendedCapability(Port^.Device, PciExtendedCapabilityContainment);
  if Port^.Containment = 0 then
    Exit;
  { dpc_probe: status cleared, trigger on ERR_FATAL, its interrupt. }
  PciWrite16(Port^.Device, Port^.Containment + DpcStatus, DpcStatusTrigger or DpcStatusInterrupt);
  Control := PciRead16(Port^.Device, Port^.Containment + DpcControl);
  Control := (Control and $FFF4) or DpcControlTriggerFatal or DpcControlInterruptEnable;
  PciWrite16(Port^.Device, Port^.Containment + DpcControl, Control);
  Inc(ContainmentCount);
end;

procedure EnableRootPort(Port: PErrorPort);
begin
  { aer_enable_rootport. }
  PciWrite16(Port^.Device, Port^.Express + ExpressDeviceStatus,
    PciRead16(Port^.Device, Port^.Express + ExpressDeviceStatus));
  PciWrite16(Port^.Device, Port^.Express + ExpressRootControl,
    PciRead16(Port^.Device, Port^.Express + ExpressRootControl) and not ExpressRootControlSystemErrorMask);
  PciWrite32(Port^.Device, Port^.Errors + AerRootStatus, PciRead32(Port^.Device, Port^.Errors + AerRootStatus));
  ClearPciErrorStatus(Port^.Device);
  PciWrite32(Port^.Device, Port^.Errors + AerRootCommand,
    AerRootCommandCorrectable or AerRootCommandNonFatal or AerRootCommandFatal);
end;

procedure ConnectPort(Index: LongWord);
var
  Port: PErrorPort;
begin
  Port := @Ports[Index];
  Port^.Interrupt := ConnectPciInterrupt(Port^.Device, @HandlePortInterrupt, Pointer(PtrUInt(Index)));
  if Port^.Interrupt = PciInterruptNone then
    Port^.LineConnected := ConnectPciLineInterrupt(Port^.Device, @HandlePortInterrupt, Pointer(PtrUInt(Index)));
  if (Port^.Interrupt = PciInterruptNone) and not Port^.LineConnected then
    Inc(PolledPorts);
end;

procedure WritePortLine(constref Port: TErrorPort);
begin
  DebugBeginMessage;
  DebugWriteTag('pci');
  DebugWriteHex(Port.Device^.Segment, 4);
  DebugWrite(':');
  DebugWriteHex(Port.Device^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Port.Device^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Port.Device^.FunctionNumber);
  DebugWrite(' error reporting (AER)');
  if Port.Containment <> 0 then
    DebugWrite(' and containment (DPC)');
  case Port.Interrupt of
    PciInterruptMessage: DebugWrite(', MSI');
    PciInterruptExtendedMessage: DebugWrite(', MSI-X');
  else
    if Port.LineConnected then
      DebugWrite(', INTx')
    else
      DebugWrite(', polled');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure StartPciErrorReporting;
var
  Index: Integer;
  Device: PPciDevice;
  Express: Word;
  Kind: LongWord;
  Port: PErrorPort;
begin
  RegisterSummaryContributor(@ContributeSummary);
  NegotiatePciHostControl;
  InitializeDeferredCall(WakeCall, @WakeService, nil);
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Device := PciDeviceAt(Index);
    EnableBridgeErrorForwarding(Device);
    if (Device = nil) or Device^.Removed or not PciErrorReportingIsNative(Device^.Segment) then
      Continue;
    EnablePciFunctionErrorReporting(Device);
    Express := FindPciCapability(Device, PciCapabilityExpress);
    if Express = 0 then
      Continue;
    Kind := PortTypeOf(Device, Express);
    if not (Kind in [PortTypeRootPort, PortTypeEventCollector, PortTypeDownstream]) or (PortCount >= MaximumPorts) then
      Continue;
    Port := @Ports[PortCount];
    ZeroMemory(Port, SizeOf(TErrorPort));
    Port^.Device := Device;
    Port^.Express := Express;
    { Error messages go to root ports and event collectors; downstream
      ports are here for DPC only. }
    if Kind <> PortTypeDownstream then
      Port^.Errors := FindPciExtendedCapability(Device, PciExtendedCapabilityErrors);
    EnableContainment(Port);
    if (Port^.Errors = 0) and (Port^.Containment = 0) then
      Continue;
    Inc(PortCount);
    if Port^.Errors <> 0 then
      EnableRootPort(Port);
    ConnectPort(PortCount - 1);
    WritePortLine(Port^);
  end;
  if PortCount = 0 then
    Exit;
  RegisterPendingDecoder(PendingKindPciExpress, @DecodePending, nil);
  if PolledPorts > 0 then
    RegisterHardwareErrorPoller(@PollPorts);
end;

end.
