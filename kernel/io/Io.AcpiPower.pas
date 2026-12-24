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
  What the ACPI namespace says about power: thermal zones and their
  fans, batteries, the processors' idle and performance states, what
  may wake the machine, and processors plugged in.

  Once the namespace is loaded a thread ("AcpiPower", with the large
  stack AML needs) reads:
  - every processor object the processor driver has (Io.AcpiCoreDrivers)
    is told what the kernel can do (_OSC, else
    _PDC: Firmware.AcpiProcessorControl), first;
  - the thermal zones the thermal driver has (Firmware.AcpiThermal), each registered with the
    thermal policy (Power.ThermalZones) with its passive, critical and
    active trip points; their _TMP is read by the policy's thread, which
    has a large stack too, under the interpreter's lock, and so are the
    fans of the active trip points switched (Firmware.AcpiFans; each
    device once in Power.Cooling, running while any trip point that
    lists it is reached);
  - the first processor's _CST (Firmware.AcpiProcessorIdle): MWAIT and
    port states replace the CPUID ones where the processor may use them
    (Kernel.Arch.IdleStates, Kernel.IdleStates);
  - its _PSS, _PCT and _PPC: the performance states
    (Power.PerformanceStates), unless the processor has hardware
    P-states;
  - the wake devices (Io.AcpiWake);
  - the batteries the battery driver has (Firmware.AcpiBatteries), then again every 10
    seconds, kept for the system call that lists them
    (CallListBatteries) so that no AML runs on a caller's small stack.
  Then it waits for work the firmware's notifications bring (noted by
  the Notify handler, which may not run AML itself): a processor
  plugged in (Notify 0 or 1 on a processor object: _STA, _MAT, then
  Kernel.SecondaryProcessors.BringUpPluggedProcessor), its _PPC changed
  (0x80) or its _CST (0x81); thermal zones' notifications go to the
  thermal policy (0x80 read now, 0x81 trip points read again).
  Machines without these (QEMU's) simply have none; everything here
  copes with their absence.

  The battery, thermal and processor drivers can stop and start again
  (docs/architecture/stop-and-start.md): their lists change
  (Io.AcpiCoreDrivers), and this thread, told so, lists the batteries
  again (a stopped battery is not read or listed), detaches a stopped
  zone from the thermal policy and registers a started one again
  (Power.ThermalZones), and tells the processors the capabilities
  again. The thread is the kernel's, for every one of them; it is
  driven per node, not ended.
}
unit Io.AcpiPower;

{$mode objfpc}

interface

uses
  Firmware.AcpiBatteries;

const
  MaximumAcpiBatteries = 4;

{ After the namespace is loaded: starts the thread. }
procedure StartAcpiPower;
function AcpiBatteryCount: Integer;
{ The last reading of battery Index; False past the last. }
function GetAcpiBattery(Index: Integer; out Battery: TAcpiBattery): Boolean;
procedure WriteAcpiPowerSummary;

implementation

uses
  Io.AcpiCoreDrivers,
  Runtime.Text,
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.IdleStateDefinitions,
  Kernel.IdleStates,
  Kernel.BroadcastTimer,
  Kernel.Arch.IdleStates,
  Kernel.Events,
  Kernel.Clock,
  Kernel.SecondaryProcessors,
  Firmware.AmlNamespace,
  Firmware.AcpiThermal,
  Firmware.AcpiFans,
  Firmware.AcpiProcessorIdle,
  Firmware.AcpiProcessorControl,
  Io.AcpiNamespace,
  Io.AcpiEvents,
  Io.AcpiWake,
  Processes.Thread,
  Power.Cooling,
  Power.ThermalZones,
  Power.AcpiSupplies,
  Power.PerformanceStates,
  Power.EveryProcessor,
  Kernel.Arch.Cpu,
  Debug.Output;

const
  AcpiPowerStackSize = 256 * 1024;
  AcpiPowerPriority = 18;
  BatteryPollMilliseconds = 10000;
  { A battery's Notify reads it again, but not more often than this
    (Linux's battery driver keeps a reading for a second too): a
    controller that notifies several times a second while charging
    costs one reading a second. }
  BatteryNotifiedReadMilliseconds = 1000;
  MaximumZones = 8;
  DecisecondsToMilliseconds = 100;
  MaximumPendingProcessors = 8;
  NotifyBusCheck = 0;
  NotifyDeviceCheck = 1;
  NotifyPerformanceChanged = $80;
  NotifyIdleStatesChanged = $81;
  NotifyBatteryStatusChanged = $80;
  NotifyBatteryInformationChanged = $81;

var
  BatteryLock: TSpinLock;
  BatteryNodes: array[0..MaximumAcpiBatteries - 1] of PAmlNode;
  Batteries: array[0..MaximumAcpiBatteries - 1] of TAcpiBattery;
  BatteryTotal: Integer = 0;
  ThermalZoneTotal: Integer = 0;
  FirmwareIdleStateTotal: Integer = 0;
  AcpiZones: array[0..MaximumZones - 1] of TAcpiThermalZone;
  AcpiZoneTotal: Integer = 0;
  WorkArrived: TEvent;
  { Noted by the Notify handler for the thread. }
  PendingLock: TSpinLock;
  PendingProcessors: array[0..MaximumPendingProcessors - 1] of PAmlNode;
  PendingProcessorCount: Integer = 0;
  PerformanceChanged: Boolean = False;
  IdleStatesChanged: Boolean = False;
  BatteryNotified: Boolean = False;
  FirstProcessor: PAmlNode = nil;
  { A driver's list changed (an administrator's action): noted by the
    drivers' hooks for the thread. }
  BoundDevicesChanged: Boolean = False;
  ProcessorsChanged: Boolean = False;
  { Each change noted and the last one the thread followed: the hook
    waits for its own (a stop and the start after it must not be
    followed as one, which would see nothing change). }
  ChangesNoted: LongWord = 0;
  ChangesFollowed: LongWord = 0;
  ThreadStarted: Boolean = False;

function ReadAcpiZone(Zone: PThermalZone; out MilliCelsius: LongInt): Boolean;
var
  DeciKelvin: LongInt;
begin
  LockAmlInterpreter;
  Result := ReadAcpiZoneTemperature(PAmlNode(Zone^.Context), DeciKelvin);
  UnlockAmlInterpreter;
  if Result then
    MilliCelsius := DeciKelvinToMilliCelsius(DeciKelvin)
  else
    MilliCelsius := NoTripPoint;
end;

function TripMilliCelsius(DeciKelvin: LongInt): LongInt;
begin
  if DeciKelvin = AcpiNoTemperature then
    Result := NoTripPoint
  else
    Result := DeciKelvinToMilliCelsius(DeciKelvin);
end;

procedure SayZone(Index: Integer; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('thermal');
  DebugWrite(@AcpiZones[Index].Path[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- Fans ------------------------------------------------------------------------- }

{ Power.Cooling's routine for an ACPI cooling device (the thermal
  thread, large stack). }
function SetAcpiFanSpeed(Context: Pointer; Percent: LongWord): Boolean;
begin
  LockAmlInterpreter;
  Result := SetAcpiCoolingDevice(PAmlNode(Context), Percent > 0);
  UnlockAmlInterpreter;
end;

{ Interpreter's lock held. }
procedure RegisterZoneFans(constref Zone: TAcpiThermalZone);
var
  Level: Integer;
  Index: Integer;
  Device: PAmlNode;
  Path: array[0..63] of Char;
begin
  for Level := 0 to Zone.ActiveCount - 1 do
    for Index := 0 to Zone.ActiveDeviceCount[Level] - 1 do
    begin
      Device := Zone.ActiveDevices[Level, Index];
      if FindCoolingDevice(Device) >= 0 then
        Continue;
      NodePathText(Device, @Path[0], SizeOf(Path));
      RegisterCoolingDevice(@Path[0], CoolingAcpiFan, @SetAcpiFanSpeed, Device);
    end;
end;

{ Whether some ACPI zone wants Device running now: it is listed at the
  zone's active trip point in force or a cooler one. Zone and Level
  say the first that does. }
function DeviceWanted(Device: PAmlNode; out Zone, Level: LongWord): Boolean;
var
  ZoneIndex: Integer;
  Number: Integer;
  Entry: TThermalZone;
  Trip: Integer;
  Index: Integer;
begin
  Result := False;
  Zone := NoCoolingZone;
  Level := NoCoolingZone;
  for ZoneIndex := 0 to AcpiZoneTotal - 1 do
  begin
    Number := FindThermalZone(AcpiZones[ZoneIndex].Node);
    if not GetThermalZone(Number, Entry) or not Entry.ActiveDriven then
      Continue;
    Trip := Integer(Entry.ActiveLevel);
    while Trip < AcpiZones[ZoneIndex].ActiveCount do
    begin
      for Index := 0 to AcpiZones[ZoneIndex].ActiveDeviceCount[Trip] - 1 do
        if (AcpiZones[ZoneIndex].ActiveDevices[Trip, Index] = Device) and not Result then
        begin
          Zone := LongWord(Number);
          Level := LongWord(Trip);
          Result := True;
        end;
      Inc(Trip);
    end;
  end;
end;

{ Whether some ACPI zone's _ALx lists Device at all. }
function DeviceListed(Device: PAmlNode): Boolean;
var
  ZoneIndex, Trip, Index: Integer;
begin
  Result := False;
  for ZoneIndex := 0 to AcpiZoneTotal - 1 do
    for Trip := 0 to AcpiZones[ZoneIndex].ActiveCount - 1 do
      for Index := 0 to AcpiZones[ZoneIndex].ActiveDeviceCount[Trip] - 1 do
        if AcpiZones[ZoneIndex].ActiveDevices[Trip, Index] = Device then
          Exit(True);
end;

{ Power.ThermalZones' active cooling routine: every ACPI fan set by
  what all the zones ask (a fan two zones list runs while either needs
  it). The zone's new level is already in the policy's table. }
procedure SetAcpiZoneActiveLevel(Zone: PThermalZone; Level: LongWord);
var
  Index: Integer;
  Device: TAbiCoolingDevice;
  ZoneNumber: LongWord;
  TripLevel: LongWord;
  Node: PAmlNode;
begin
  Index := 0;
  while GetCoolingDevice(Index, Device) do
  begin
    Node := PAmlNode(CoolingDeviceContext(Index));
    { A device its driver registered is the zones' only if they list it. }
    if ((Device.Kind = CoolingAcpiFan) or ((Device.Kind = CoolingAcpiDevice) and (Node <> nil) and
        DeviceListed(Node))) and (Node <> nil) then
    begin
      if DeviceWanted(Node, ZoneNumber, TripLevel) then
        SetCoolingDeviceSpeed(Index, 100, ZoneNumber, TripLevel)
      else
        SetCoolingDeviceSpeed(Index, 0, NoCoolingZone, NoCoolingZone);
    end;
    Inc(Index);
  end;
end;

{ Power.ThermalZones' trip point reader for an ACPI zone. }
procedure ReadAcpiZoneTrips(Zone: PThermalZone);
var
  Index: Integer;
  Level: Integer;
begin
  for Index := 0 to AcpiZoneTotal - 1 do
    if AcpiZones[Index].Node = PAmlNode(Zone^.Context) then
    begin
      LockAmlInterpreter;
      ReadAcpiZoneTripPoints(AcpiZones[Index]);
      RegisterZoneFans(AcpiZones[Index]);
      UnlockAmlInterpreter;
      Zone^.PassiveMilliCelsius := TripMilliCelsius(AcpiZones[Index].PassiveDeciKelvin);
      Zone^.CriticalMilliCelsius := TripMilliCelsius(AcpiZones[Index].CriticalDeciKelvin);
      Zone^.ActiveCount := AcpiZones[Index].ActiveCount;
      for Level := 0 to Zone^.ActiveCount - 1 do
        Zone^.ActiveMilliCelsius[Level] := TripMilliCelsius(AcpiZones[Index].ActiveDeciKelvin[Level]);
    end;
end;

{ Zone Index is one the thermal driver has (driver.disable=thermal
  leaves them all out; a stopped driver its zone). }
function ZoneIsBound(Index: Integer): Boolean;
begin
  Result := AcpiDriverHasNode(AcpiDriverThermal, AcpiZones[Index].Node);
end;

{ Registers zone Index with the policy (again after its driver
  started again). }
procedure RegisterOneZone(Index: Integer);
var
  Level: Integer;
  Zone: TThermalZone;
begin
    ZeroMemory(@Zone, SizeOf(Zone));
    CopyText(@Zone.Name[0], @AcpiZones[Index].Path[0], ThermalZoneNameCapacity);
    Zone.Kind := ThermalZoneAcpi;
    Zone.Read := @ReadAcpiZone;
    Zone.Context := AcpiZones[Index].Node;
    Zone.Node := AcpiDriverDeviceNodeOf(AcpiDriverThermal, AcpiZones[Index].Node);
    Zone.PassiveMilliCelsius := TripMilliCelsius(AcpiZones[Index].PassiveDeciKelvin);
    Zone.CriticalMilliCelsius := TripMilliCelsius(AcpiZones[Index].CriticalDeciKelvin);
    Zone.PollMilliseconds := AcpiZones[Index].PollDeciseconds * DecisecondsToMilliseconds;
    Zone.ActiveCount := AcpiZones[Index].ActiveCount;
    for Level := 0 to Zone.ActiveCount - 1 do
      Zone.ActiveMilliCelsius[Level] := TripMilliCelsius(AcpiZones[Index].ActiveDeciKelvin[Level]);
    if Zone.ActiveCount > 0 then
      Zone.SetActive := @SetAcpiZoneActiveLevel;
    Zone.ReadTrips := @ReadAcpiZoneTrips;
    if RegisterThermalZone(Zone) then
      Inc(ThermalZoneTotal);
end;

procedure RegisterZones;
var
  Count: Integer;
  Index: Integer;
  Bound: array[0..MaximumZones - 1] of Boolean;
begin
  { Every zone is kept (a zone whose driver starts later is registered
    then); only the bound ones are registered and their fans known. }
  LockAmlInterpreter;
  Count := ListAcpiThermalZones(AcpiZones);
  for Index := 0 to Count - 1 do
  begin
    Bound[Index] := ZoneIsBound(Index);
    if Bound[Index] then
      RegisterZoneFans(AcpiZones[Index]);
  end;
  UnlockAmlInterpreter;
  AcpiZoneTotal := Count;
  for Index := 0 to Count - 1 do
    if Bound[Index] then
      RegisterOneZone(Index);
end;

{ After the thermal driver's list changed: a zone it no longer has
  leaves the policy, one it has again comes back. }
procedure FollowBoundZones;
var
  Index: Integer;
  Bound: Boolean;
  Registered: Boolean;
begin
  for Index := 0 to AcpiZoneTotal - 1 do
  begin
    LockAmlInterpreter;
    Bound := ZoneIsBound(Index);
    if Bound then
      RegisterZoneFans(AcpiZones[Index]);
    UnlockAmlInterpreter;
    Registered := FindThermalZone(AcpiZones[Index].Node) >= 0;
    if Bound and not Registered then
    begin
      LockAmlInterpreter;
      ReadAcpiZoneTripPoints(AcpiZones[Index]);
      UnlockAmlInterpreter;
      if ThermalZoneTotal > 0 then
        Dec(ThermalZoneTotal);
      RegisterOneZone(Index);
      SayZone(Index, 'its driver started: the thermal policy has it again');
    end
    else if not Bound and Registered then
    begin
      DetachThermalZone(AcpiZones[Index].Node);
      SayZone(Index, 'its driver stopped: left out of the thermal policy');
    end;
  end;
end;

function FirmwareEntryOf(constref State: TAcpiIdleState): TFirmwareIdleEntry;
begin
  Result.CStateType := State.CStateType;
  Result.LatencyMicroseconds := State.LatencyMicroseconds;
  if State.Entry = AcpiIdleEntryPortRead then
  begin
    Result.Entry := FirmwareIdleEntryPortRead;
    Result.Parameter := State.Port;
  end
  else
  begin
    Result.Entry := FirmwareIdleEntryMonitorWait;
    Result.Parameter := State.MonitorWaitHint;
  end;
end;

procedure PrepareIdleOnProcessor(Context: Pointer);
var
  InterruptsWereEnabled: Boolean;
begin
  InterruptsWereEnabled := SaveAndDisableInterrupts;
  PrepareIdleOnThisProcessor;
  RestoreInterrupts(InterruptsWereEnabled);
end;

procedure TakeFirmwareIdleStates;
var
  Listed: array[0..MaximumAcpiIdleStates - 1] of TAcpiIdleState;
  Entries: array[0..MaximumAcpiIdleStates - 1] of TFirmwareIdleEntry;
  States: array[0..MaximumAcpiIdleStates - 1] of TIdleState;
  Count: Integer;
  Index: Integer;
  PrepareProcessorsAgain: Boolean;
begin
  LockAmlInterpreter;
  Count := ReadAcpiIdleStates(Listed);
  UnlockAmlInterpreter;
  for Index := 0 to Count - 1 do
    Entries[Index] := FirmwareEntryOf(Listed[Index]);
  if not ArchIdleStatesFromFirmware(Entries, Count, States, FirmwareIdleStateTotal, PrepareProcessorsAgain) then
    FirmwareIdleStateTotal := 0
  else
  begin
    SetFirmwareIdleStates(States, FirmwareIdleStateTotal);
    WriteIdleStates;
    { A state of the firmware's that stops the timer needs the
      platform's broadcast timer (started now if it was not needed). }
    StartBroadcastDevice;
  end;
  { The model's settings that came with the firmware's states, on the
    processors running already (those starting later make them as they
    start). }
  if PrepareProcessorsAgain then
    RunOnEveryProcessor(@PrepareIdleOnProcessor, nil);
end;

procedure ReadBatteries;
var
  Readings: array[0..MaximumAcpiBatteries - 1] of TAcpiBattery;
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  for Index := 0 to BatteryTotal - 1 do
  begin
    LockAmlInterpreter;
    ReadAcpiBattery(BatteryNodes[Index], Readings[Index]);
    UnlockAmlInterpreter;
    PreviousLevel := AcquireSpinLock(BatteryLock);
    Batteries[Index] := Readings[Index];
    ReleaseSpinLock(BatteryLock, PreviousLevel);
  end;
  { The power supply class's batteries (one per device the driver
    lists; outside the interpreter's lock). }
  SyncAcpiBatterySupplies(@BatteryNodes[0], @Readings[0], BatteryTotal);
end;

{ --- Processors ---------------------------------------------------------------------- }

{ _OSC (or _PDC) on every processor object, before their _CST and _PSS
  are read. }
procedure TellProcessors;
var
  Nodes: array[0..MaximumAcpiProcessors - 1] of PAmlNode;
  Count: Integer;
  Index: Integer;
  Capabilities: LongWord;
  ByOsc: Integer;
  ByPdc: Integer;
begin
  Capabilities := ArchProcessorCapabilities;
  if Capabilities = 0 then
    Exit;
  ByOsc := 0;
  ByPdc := 0;
  LockAmlInterpreter;
  Count := ListAcpiProcessors(Nodes);
  for Index := 0 to Count - 1 do
    if AcpiDriverHasNode(AcpiDriverProcessor, Nodes[Index]) then
    case TellProcessorCapabilities(Nodes[Index], Capabilities) of
      CapabilitiesByOsc: Inc(ByOsc);
      CapabilitiesByPdc: Inc(ByPdc);
    end;
  UnlockAmlInterpreter;
  if ByOsc + ByPdc = 0 then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('acpi');
  DebugWrite('processor capabilities 0x');
  DebugWriteHex(Capabilities, 4);
  DebugWrite(' told by _OSC to ');
  DebugWriteDecimal(ByOsc);
  DebugWrite(', by _PDC to ');
  DebugWriteDecimal(ByPdc);
  DebugWriteLine(' processors');
  DebugEndMessage;
end;

procedure TakePerformanceStates;
var
  Performance: TAcpiPerformance;
  Found: Boolean;
begin
  LockAmlInterpreter;
  FirstProcessor := FirstProcessorWith('_PSS');
  Found := ReadAcpiPerformance(FirstProcessor, Performance);
  UnlockAmlInterpreter;
  if Found then
    UseFirmwarePerformanceStates(Performance);
end;

{ The batteries the battery driver has. }
function ListBoundBatteries: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to AcpiDriverDeviceCount(AcpiDriverBattery) - 1 do
    if Result < MaximumAcpiBatteries then
    begin
      BatteryNodes[Result] := PAmlNode(AcpiDriverDevice(AcpiDriverBattery, Index)^.Node);
      Inc(Result);
    end;
end;

function IsListedBattery(Node: PAmlNode): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to BatteryTotal - 1 do
    if BatteryNodes[Index] = Node then
      Exit(True);
end;

{ The Notify handler (AML running: only notes the work). }
function NoteNotify(Node: Pointer; Value: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  if FindThermalZone(Node) >= 0 then
  begin
    NotifyThermalZone(Node, Value);
    Exit(True);
  end;
  if IsListedBattery(PAmlNode(Node)) then
  begin
    if (Value <> NotifyBatteryStatusChanged) and (Value <> NotifyBatteryInformationChanged) then
      Exit;
    PreviousLevel := AcquireSpinLock(PendingLock);
    BatteryNotified := True;
    ReleaseSpinLock(PendingLock, PreviousLevel);
    SignalEvent(WorkArrived);
    Exit(True);
  end;
  if not IsAcpiProcessor(PAmlNode(Node)) then
    Exit;
  Result := True;
  PreviousLevel := AcquireSpinLock(PendingLock);
  case Value of
    NotifyBusCheck, NotifyDeviceCheck:
      if PendingProcessorCount < MaximumPendingProcessors then
      begin
        PendingProcessors[PendingProcessorCount] := PAmlNode(Node);
        Inc(PendingProcessorCount);
      end;
    NotifyPerformanceChanged:
      PerformanceChanged := True;
    NotifyIdleStatesChanged:
      IdleStatesChanged := True;
  else
    Result := False;
  end;
  ReleaseSpinLock(PendingLock, PreviousLevel);
  if Result then
    SignalEvent(WorkArrived);
end;

{ A processor object notified: plugged in if _STA says present and
  _MAT gives an enabled interrupt controller id. }
procedure CheckPluggedProcessor(Node: PAmlNode);
var
  ApicId: LongWord;
  Enabled: Boolean;
  Present: Boolean;
  Known: Boolean;
  Path: array[0..63] of Char;
begin
  LockAmlInterpreter;
  Present := AcpiProcessorIsPresent(Node);
  Known := ReadProcessorInterruptId(Node, ApicId, Enabled);
  NodePathText(Node, @Path[0], SizeOf(Path));
  if Present and Known and Enabled and (ArchProcessorCapabilities <> 0) then
    TellProcessorCapabilities(Node, ArchProcessorCapabilities);
  UnlockAmlInterpreter;
  DebugBeginMessage;
  DebugWriteTag('acpi');
  DebugWrite('processor ');
  DebugWrite(@Path[0]);
  if not Present then
    DebugWriteLine(' checked: not present')
  else if not Known or not Enabled then
    DebugWriteLine(' present, but without an enabled interrupt controller entry (_MAT)')
  else
  begin
    DebugWrite(' present, APIC id ');
    DebugWriteDecimal(ApicId);
    DebugWriteLine('');
  end;
  DebugEndMessage;
  if Present and Known and Enabled then
    BringUpPluggedProcessor(ApicId);
end;

{ After the battery driver's list changed: listed and read again. }
procedure FollowBoundBatteries;
var
  Count: Integer;
  PreviousLevel: TPriorityLevel;
  Index: Integer;
begin
  LockAmlInterpreter;
  Count := ListBoundBatteries;
  PreviousLevel := AcquireSpinLock(BatteryLock);
  for Index := Count to MaximumAcpiBatteries - 1 do
    ZeroMemory(@Batteries[Index], SizeOf(TAcpiBattery));
  BatteryTotal := Count;
  ReleaseSpinLock(BatteryLock, PreviousLevel);
  UnlockAmlInterpreter;
  ReadBatteries;
  DebugBeginMessage;
  DebugWriteTag('battery');
  DebugWriteDecimal(Count);
  DebugWriteLine(' batteries now (the battery driver''s list changed)');
  DebugEndMessage;
end;

procedure FollowBoundDevices;
var
  PreviousLevel: TPriorityLevel;
  Devices: Boolean;
  Processors: Boolean;
  Noted: LongWord;
begin
  PreviousLevel := AcquireSpinLock(PendingLock);
  Devices := BoundDevicesChanged;
  Processors := ProcessorsChanged;
  BoundDevicesChanged := False;
  ProcessorsChanged := False;
  Noted := ChangesNoted;
  ReleaseSpinLock(PendingLock, PreviousLevel);
  if Devices then
  begin
    FollowBoundBatteries;
    FollowBoundZones;
  end;
  if Processors then
    TellProcessors;
  PreviousLevel := AcquireSpinLock(PendingLock);
  ChangesFollowed := Noted;
  ReleaseSpinLock(PendingLock, PreviousLevel);
end;

{ Until the thread followed change Noted (or a while passed). }
procedure WaitUntilFollowed(Noted: LongWord);
const
  FollowMilliseconds = 3000;
var
  Deadline: QWord;
  PreviousLevel: TPriorityLevel;
  Followed: LongWord;
begin
  if not ThreadStarted then
    Exit;
  Deadline := UptimeMilliseconds + FollowMilliseconds;
  repeat
    PreviousLevel := AcquireSpinLock(PendingLock);
    Followed := ChangesFollowed;
    ReleaseSpinLock(PendingLock, PreviousLevel);
    {$push}{$Q-}{$R-} { the counts wrap; their difference does not }
    if LongInt(Followed - Noted) >= 0 then
      Exit;
    {$pop}
    SleepMilliseconds(10);
  until UptimeMilliseconds >= Deadline;
end;

{ The battery and thermal drivers' hook (Io.AcpiCoreDrivers): their list
  changed. Any thread. }
procedure NoteBoundDevicesChanged;
var
  PreviousLevel: TPriorityLevel;
  Noted: LongWord;
begin
  PreviousLevel := AcquireSpinLock(PendingLock);
  BoundDevicesChanged := True;
  {$push}{$Q-}{$R-} { a count that wraps }
  Inc(ChangesNoted);
  {$pop}
  Noted := ChangesNoted;
  ReleaseSpinLock(PendingLock, PreviousLevel);
  if ThreadStarted then
    SignalEvent(WorkArrived);
  WaitUntilFollowed(Noted);
end;

procedure NoteProcessorsChanged;
var
  PreviousLevel: TPriorityLevel;
  Noted: LongWord;
begin
  PreviousLevel := AcquireSpinLock(PendingLock);
  ProcessorsChanged := True;
  {$push}{$Q-}{$R-} { a count that wraps }
  Inc(ChangesNoted);
  {$pop}
  Noted := ChangesNoted;
  ReleaseSpinLock(PendingLock, PreviousLevel);
  if ThreadStarted then
    SignalEvent(WorkArrived);
  WaitUntilFollowed(Noted);
end;

procedure DoPendingWork;
var
  PreviousLevel: TPriorityLevel;
  Node: PAmlNode;
  Performance: Boolean;
  Idle: Boolean;
begin
  FollowBoundDevices;
  repeat
    Node := nil;
    PreviousLevel := AcquireSpinLock(PendingLock);
    if PendingProcessorCount > 0 then
    begin
      Dec(PendingProcessorCount);
      Node := PendingProcessors[PendingProcessorCount];
    end;
    Performance := PerformanceChanged;
    Idle := IdleStatesChanged;
    PerformanceChanged := False;
    IdleStatesChanged := False;
    ReleaseSpinLock(PendingLock, PreviousLevel);
    if Node <> nil then
      CheckPluggedProcessor(Node);
    if Performance and (FirstProcessor <> nil) then
    begin
      LockAmlInterpreter;
      SetFirmwareFastestAllowed(ReadFastestAllowedState(FirstProcessor));
      UnlockAmlInterpreter;
    end;
    if Idle then
      TakeFirmwareIdleStates;
  until Node = nil;
end;

{ How long the thread waits: until the next poll, or, with a battery
  notified, until a second after the last reading. }
function BatteryWaitMilliseconds(LastReadAt, Now: QWord): QWord;
var
  Notified: Boolean;
  PreviousLevel: TPriorityLevel;
  Since: QWord;
begin
  PreviousLevel := AcquireSpinLock(PendingLock);
  Notified := BatteryNotified;
  ReleaseSpinLock(PendingLock, PreviousLevel);
  Since := Now - LastReadAt;
  if Notified then
  begin
    if Since >= BatteryNotifiedReadMilliseconds then
      Exit(0);
    Exit(BatteryNotifiedReadMilliseconds - Since);
  end;
  if Since >= BatteryPollMilliseconds then
    Exit(0);
  Result := BatteryPollMilliseconds - Since;
end;

procedure RunAcpiPower(Context: Pointer);
var
  LastReadAt: QWord;
  Now: QWord;
  Wait: QWord;
  PreviousLevel: TPriorityLevel;
begin
  TellProcessors;
  RegisterZones;
  TakeFirmwareIdleStates;
  TakePerformanceStates;
  LockAmlInterpreter;
  InitializeAcpiWake;
  BatteryTotal := ListBoundBatteries;
  UnlockAmlInterpreter;
  WriteWakeSources;
  ReadBatteries;
  LastReadAt := UptimeMilliseconds;
  WriteAcpiPowerSummary;
  while True do
  begin
    { Without a battery there is nothing to poll: only work wakes the
      thread. (The time since the last reading, never read again, would
      otherwise be past the poll for ever, and the thread would spin a
      processor on every machine without one.) }
    if BatteryTotal = 0 then
      Wait := InfiniteTimeout
    else
      Wait := BatteryWaitMilliseconds(LastReadAt, UptimeMilliseconds);
    if Wait > 0 then
      WaitForEventWithOptions(WorkArrived, Wait, False);
    DoPendingWork;
    Now := UptimeMilliseconds;
    if (BatteryTotal > 0) and (BatteryWaitMilliseconds(LastReadAt, Now) = 0) then
    begin
      PreviousLevel := AcquireSpinLock(PendingLock);
      BatteryNotified := False;
      ReleaseSpinLock(PendingLock, PreviousLevel);
      ReadBatteries;
      LastReadAt := UptimeMilliseconds;
    end;
  end;
end;

procedure StartAcpiPower;
var
  Hooks: TAcpiCoreHooks;
begin
  if not AcpiNamespaceIsLoaded then
    Exit;
  InitializeEvent(WorkArrived, EventKindSynchronization, False);
  RegisterNotifyHandler(@NoteNotify);
  Hooks.Stop := nil;
  Hooks.Started := nil;
  Hooks.Changed := @NoteBoundDevicesChanged;
  SetAcpiCoreDriverHooks(AcpiDriverBattery, Hooks);
  SetAcpiCoreDriverHooks(AcpiDriverThermal, Hooks);
  Hooks.Changed := @NoteProcessorsChanged;
  SetAcpiCoreDriverHooks(AcpiDriverProcessor, Hooks);
  ThreadStarted := CreateSystemThread(@RunAcpiPower, nil, AcpiPowerPriority, 'AcpiPower', False,
    AcpiPowerStackSize) <> nil;
end;

function AcpiBatteryCount: Integer;
begin
  Result := BatteryTotal;
end;

function GetAcpiBattery(Index: Integer; out Battery: TAcpiBattery): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(BatteryLock);
  Result := (Index >= 0) and (Index < BatteryTotal);
  if Result then
    Battery := Batteries[Index];
  ReleaseSpinLock(BatteryLock, PreviousLevel);
  if not Result then
    ZeroMemory(@Battery, SizeOf(Battery));
end;

procedure WriteBattery(constref Battery: TAcpiBattery);
begin
  DebugBeginMessage;
  DebugWriteTag('battery');
  DebugWrite(@Battery.Path[0]);
  if not Battery.Present then
    DebugWrite(': no battery in the slot')
  else
  begin
    if Battery.Model[0] <> #0 then
    begin
      DebugWrite(' ');
      DebugWrite(@Battery.Model[0]);
    end;
    if Battery.HasStatus and (Battery.RemainingCapacity <> AcpiBatteryUnknown) then
    begin
      DebugWrite(': ');
      DebugWriteDecimal(Battery.RemainingCapacity);
      DebugWrite(' of ');
      DebugWriteDecimal(Battery.LastFullCapacity);
      if Battery.PowerUnit = 0 then
        DebugWrite(' mWh')
      else
        DebugWrite(' mAh');
    end;
    if Battery.HasStatus then
    begin
      if (Battery.State and BatteryCharging) <> 0 then
        DebugWrite(', charging')
      else if (Battery.State and BatteryDischarging) <> 0 then
        DebugWrite(', discharging');
      if (Battery.State and BatteryCritical) <> 0 then
        DebugWrite(', critical');
    end;
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteAcpiPowerSummary;
var
  Index: Integer;
  Battery: TAcpiBattery;
begin
  DebugBeginMessage;
  DebugWriteTag('acpi');
  DebugWriteDecimal(ThermalZoneTotal);
  DebugWrite(' thermal zones, ');
  DebugWriteDecimal(BatteryTotal);
  DebugWrite(' batteries, ');
  DebugWriteDecimal(FirmwareIdleStateTotal);
  DebugWriteLine(' idle states from _CST');
  DebugEndMessage;
  for Index := 0 to BatteryTotal - 1 do
    if GetAcpiBattery(Index, Battery) then
      WriteBattery(Battery);
end;

end.
