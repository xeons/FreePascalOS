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
  The runtime power test driver (make runtime-power-test,
  scripts/test-runtime-power.py; docs/architecture/
  driver-framework-runtime-power.md). Registered only with
  driver.test=runtimepower; it binds QEMU's virtio balloon (1af4:1045,
  which has no other driver), behind a PCI Express root port without
  hotplug so that the port may go to D3 too.

  Its start takes part in runtime power (200 ms idle delay, allowed) and
  the first start runs the checks in a thread of their own, each logged
  as [rtpm-test] PASS or FAIL:
    - with nothing holding it the device is suspended after the delay,
      in D3hot (its PMCSR), and the root port above it goes down too
      (its parent kept up only while a child is);
    - a hold brings both up again, the device in D0 with its command
      register and BARs as they were (the configuration restored);
    - released, it stays up for the delay and goes down after;
    - with the test SSDT (tools/RuntimePowerTest/runtime-power.asl) the
      port's companion has a power resource for D0 and D3hot (_PR0,
      _PR3): the port goes to D3hot through it with the resource kept
      on (QEMU's port has no power management capability, so Linux's
      d3cold_allowed is off; a port with one goes to D3cold with the
      resource off), and back to D0 with it on;
    - a hold that the driver's resume fails is reported, and the driver
      is restarted (the failed resume's recovery);
    - USB selective suspend, with QEMU's usb-tablet on a qemu-xhci
      (power.runtime.auto=usb,xhci, the xHCI given an ACPI companion so
      it may leave D0): the tablet autosuspends after usb.autosuspend's
      2 s, its root port in U3 with remote wakeup armed; the controller
      suspends once it has nothing up below it; a control transfer
      resumes both; the tablet's remote wakeup (the test script moves
      it through QEMU's monitor once the line "usb: waiting for a
      remote wakeup" shows) resumes it with its controller held up.
  The last line is "[rtpm-test] done: N passed, M failed".
}
unit Drivers.RuntimePowerTest;

{$mode objfpc}

interface

procedure RegisterRuntimePowerTestDriver;

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.Scheduler,
  Processes.Thread,
  Io.Pci,
  Io.PciBus,
  Io.PciPower,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Io.AcpiDevicePower,
  Drivers.UsbCore,
  Io.I2cBuses,
  Kernel.LatencyLimits,
  Runtime.Memory,
  Runtime.Text,
  Relay.Index,
  Debug.Output;

const
  VirtioVendorId = $1AF4;
  ModernBalloonDeviceId = $1045;
  IdleDelayMilliseconds = 200;
  WaitLimitMilliseconds = 10000;
  PciCapabilityPowerManagement = $01;
  PciPmControl = 4;
  PciPmControlStateMask = 3;
  PciCommand = 4;
  PciFirstBar = $10;
  PciBarCount = 6;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;
  TestStarted: Boolean = False;
  TestNode: PDeviceNode = nil;
  FailNextResume: Boolean = False;
  StartCount: LongInt = 0;
  SuspendCalls: LongInt = 0;
  ResumeCalls: LongInt = 0;
  Passed: LongInt = 0;
  Failed: LongInt = 0;
  SavedCommand: Word;
  SavedBars: array[0..PciBarCount - 1] of LongWord;

procedure Check(Ok: Boolean; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('rtpm-test');
  if Ok then
  begin
    Inc(Passed);
    DebugWrite('PASS ');
  end
  else
  begin
    Inc(Failed);
    DebugWrite('FAIL ');
  end;
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure Say(What: PChar; Number: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('rtpm-test');
  DebugWrite(What);
  DebugWriteDecimal(QWord(Number));
  DebugWriteLine('');
  DebugEndMessage;
end;

function StateOf(Node: PDeviceNode): Byte;
var
  Pci: PPciDevice;
  Capability: Word;
begin
  Result := PciStateUnknown;
  Pci := PciOfNode(Node);
  if Pci = nil then
    Exit;
  Capability := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if Capability = 0 then
    Exit;
  Result := PciRead16(Pci, Capability + PciPmControl) and PciPmControlStateMask;
end;

{ The record's status, under the runtime power lock. }
function StatusOf(Node: PDeviceNode): TRuntimePowerStatus;
var
  Rec: TRuntimePowerRecord;
begin
  ReadRuntimePowerRecord(Node, Rec);
  Result := Rec.Status;
end;

{ Waits for Node to reach Status; how long it took, or -1. }
function WaitForStatus(Node: PDeviceNode; Status: TRuntimePowerStatus): Int64;
var
  Started: QWord;
begin
  Started := UptimeMilliseconds;
  while StatusOf(Node) <> Status do
  begin
    if UptimeMilliseconds - Started > WaitLimitMilliseconds then
      Exit(-1);
    SleepMilliseconds(5);
  end;
  Result := Int64(UptimeMilliseconds - Started);
end;

procedure SaveConfiguration(Pci: PPciDevice);
var
  Index: LongInt;
begin
  SavedCommand := PciRead16(Pci, PciCommand);
  for Index := 0 to PciBarCount - 1 do
    SavedBars[Index] := PciRead32(Pci, PciFirstBar + Index * 4);
end;

function ConfigurationKept(Pci: PPciDevice): Boolean;
var
  Index: LongInt;
begin
  Result := PciRead16(Pci, PciCommand) = SavedCommand;
  for Index := 0 to PciBarCount - 1 do
    if PciRead32(Pci, PciFirstBar + Index * 4) <> SavedBars[Index] then
      Result := False;
end;

{ --- USB selective suspend ------------------------------------------------------ }

const
  { QEMU's usb-tablet. }
  QemuUsbVendor = $0627;
  QemuTabletProduct = $0001;
  UsbAutosuspendMilliseconds = 2000;
  UsbWaitMilliseconds = 30000;
  RootPortU0 = 0;
  RootPortU3 = 3;

var
  FoundTablet: PUsbDevice = nil;

function FindTablet(Device: PUsbDevice; ControllerNumber: LongWord; ControllerPci: PPciDevice;
  Context: Pointer): Boolean;
begin
  Result := True;
  if (Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8) = QemuUsbVendor) and
     (Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8) = QemuTabletProduct) and
     (Device^.Node <> nil) and (Device^.Node^.State = DeviceStateStarted) then
  begin
    FoundTablet := Device;
    Result := False;
  end;
end;

function WaitForStatusLimit(Node: PDeviceNode; Status: TRuntimePowerStatus; Limit: QWord): Int64;
var
  Started: QWord;
begin
  Started := UptimeMilliseconds;
  while StatusOf(Node) <> Status do
  begin
    if UptimeMilliseconds - Started > Limit then
      Exit(-1);
    SleepMilliseconds(5);
  end;
  Result := Int64(UptimeMilliseconds - Started);
end;

procedure RunUsbChecks;
var
  Tablet: PUsbDevice;
  DeviceNode: PDeviceNode;
  ControllerNode: PDeviceNode;
  Started: QWord;
  Waited: Int64;
  Status: array[0..1] of Byte;
  Released: QWord;
begin
  Started := UptimeMilliseconds;
  repeat
    FoundTablet := nil;
    VisitUsbDevices(@FindTablet, nil);
    if FoundTablet <> nil then
      Break;
    SleepMilliseconds(100);
  until UptimeMilliseconds - Started > UsbWaitMilliseconds;
  Tablet := FoundTablet;
  Check(Tablet <> nil, 'usb: the QEMU tablet found');
  if Tablet = nil then
    Exit;
  DeviceNode := Tablet^.Node;
  ControllerNode := DeviceNode^.Parent;

  { 1. Idle: autosuspended (its hold given back, 2 s), U3, wake armed;
    the controller after it. }
  Waited := WaitForStatusLimit(DeviceNode, RuntimePowerSuspended, UsbWaitMilliseconds);
  Check(Waited >= 0, 'usb: idle tablet autosuspended');
  Check(Tablet^.PortSuspended and Tablet^.DoRemoteWakeup, 'usb: its port suspended with remote wakeup armed');
  Check(WaitForStatusLimit(ControllerNode, RuntimePowerSuspended, UsbWaitMilliseconds) >= 0,
    'usb: the xHCI suspended with every device below it down');
  Check(UsbControllerSuspendedAtRuntime(Tablet), 'usb: the xHCI saved its state (Controller Save State)');

  { 2. Use: a control transfer resumes the controller and the tablet. }
  Check(UsbControlTransfer(Tablet, $80, 0, 0, 0, @Status[0], 2), 'usb: a transfer to the suspended tablet');
  Released := UptimeMilliseconds;
  Check(StatusOf(ControllerNode) = RuntimePowerActive, 'usb: the transfer resumed the xHCI');
  Check(StatusOf(DeviceNode) = RuntimePowerActive, 'usb: the transfer resumed the tablet');
  Check(not Tablet^.PortSuspended and (UsbRootPortLinkState(Tablet) = RootPortU0), 'usb: its root port back in U0');
  Waited := WaitForStatusLimit(DeviceNode, RuntimePowerSuspended, UsbWaitMilliseconds);
  Say('usb: tablet suspended again after (ms): ', Int64(UptimeMilliseconds - Released));
  Check((Waited >= 0) and (UptimeMilliseconds - Released + 5 >= UsbAutosuspendMilliseconds),
    'usb: suspended again after its 2 s delay');

  { 3. Remote wakeup, the controller held up. }
  Check(HoldDevicePower(ControllerNode), 'usb: the xHCI held up');
  { QEMU's xHCI answers Controller Restore State with a restore error,
    so each resume sets it up afresh, and the tablet resumes with it
    (as Linux's hub_activate resumes a suspended device whose hub lost
    power): it suspends again after its delay. }
  if UsbControllerLostStateCount > 0 then
    Say('usb: xHCI resumes that set it up afresh: ', UsbControllerLostStateCount);
  Check((WaitForStatusLimit(DeviceNode, RuntimePowerSuspended, UsbWaitMilliseconds) >= 0) and
    (UsbRootPortLinkState(Tablet) = RootPortU3), 'usb: the tablet suspended in U3 under a held xHCI');
  DebugBeginMessage;
  DebugWriteTag('rtpm-test');
  DebugWriteLine('usb: waiting for a remote wakeup');
  DebugEndMessage;
  Waited := WaitForStatusLimit(DeviceNode, RuntimePowerActive, UsbWaitMilliseconds);
  Check(Waited >= 0, 'usb: the tablet''s remote wakeup resumed it');
  Check(not Tablet^.PortSuspended, 'usb: its port resumed after the wakeup');
  ReleaseDevicePowerIdle(ControllerNode);
  Check(WaitForStatusLimit(ControllerNode, RuntimePowerSuspended, UsbWaitMilliseconds) >= 0,
    'usb: tablet and xHCI down again after the wakeup');
end;

{ A class's hold (an interface up, a display lit...) and the latency
  constraints, on the test device (suspended, 200 ms delay). }
procedure RunClassAndLatencyChecks;
var
  Node: PDeviceNode;
  Request: TDeviceLatencyRequest;
  ProcessorRequest: TProcessorLatencyRequest;
  Waited: Int64;
begin
  Node := TestNode;
  Check(WaitForStatus(Node, RuntimePowerSuspended) >= 0, 'class: the test device suspended first');
  HoldDeviceForClass(LongWord(Node^.Id));
  Check(WaitForStatus(Node, RuntimePowerActive) >= 0, 'class: a class hold resumes the device');
  SleepMilliseconds(IdleDelayMilliseconds * 3);
  Check(StatusOf(Node) = RuntimePowerActive, 'class: held by its class past the delay');
  ReleaseDeviceForClass(LongWord(Node^.Id));
  Waited := WaitForStatus(Node, RuntimePowerSuspended);
  Check(Waited >= 0, 'class: suspended once the class let go');
  ReleaseDeviceForClass(LongWord(Node^.Id));
  Check(Node^.PowerClassHolds = 0, 'class: a release without a hold is ignored');

  { dev_pm_qos: 0 keeps it up, any other value lets it suspend. }
  ZeroMemory(@Request, SizeOf(Request));
  Check(DeviceResumeLatency(Node) = ResumeLatencyNoConstraint, 'latency: no constraint at first');
  Check(HoldDevicePower(Node), 'latency: the device held up');
  Check(AddDeviceLatencyRequest(Node, Request, 0), 'latency: a 0 us resume latency request added');
  Check(not AddDeviceLatencyRequest(Node, Request, 0), 'latency: the same request not added twice');
  Check(DeviceResumeLatency(Node) = 0, 'latency: the constraint is 0 us');
  ReleaseDevicePower(Node);
  SleepMilliseconds(IdleDelayMilliseconds * 3);
  Check(StatusOf(Node) = RuntimePowerActive, 'latency: a 0 us constraint keeps it from suspending');
  UpdateDeviceLatencyRequest(Request, 500);
  Check(DeviceResumeLatency(Node) = 500, 'latency: the request updated to 500 us');
  RequestDevicePowerIdle(Node);
  Check(WaitForStatus(Node, RuntimePowerSuspended) >= 0, 'latency: suspended under a 500 us constraint');
  RemoveDeviceLatencyRequest(Request);
  Check(DeviceResumeLatency(Node) = ResumeLatencyNoConstraint, 'latency: no constraint after the removal');

  { cpu_latency_qos. }
  ZeroMemory(@ProcessorRequest, SizeOf(ProcessorRequest));
  Check(ProcessorLatencyLimitMicroseconds = ProcessorLatencyDefaultMicroseconds,
    'latency: the processor limit at its default (2000 s)');
  Check(AddProcessorLatencyRequest(ProcessorRequest, 0), 'latency: a 0 us processor request added');
  Check(ProcessorLatencyLimitNanoseconds = 0, 'latency: the processor limit is 0');
  SleepMilliseconds(50);
  UpdateProcessorLatencyRequest(ProcessorRequest, 20);
  Check(ProcessorLatencyLimitNanoseconds = 20000, 'latency: the processor limit follows the update (20 us)');
  RemoveProcessorLatencyRequest(ProcessorRequest);
  Check((ProcessorLatencyLimitMicroseconds = ProcessorLatencyDefaultMicroseconds) and
    (ProcessorLatencyRequestCount = 0), 'latency: the processor limit back at its default');
end;

{ The i801 SMBus host of q35 (8086:2930): suspended between
  transactions (i801_probe's 1000 ms, each transaction held). }
procedure RunI2cChecks;
const
  I2cDelayMilliseconds = 1000;
  I2cWaitMilliseconds = 5000;
  ProbeAddress = $50;
var
  Bus: PI2cBus;
  Index: Integer;
  Node: PDeviceNode;
  Data: array[0..DriverSmbusBlockMaximum + 2] of Byte;
  DataLength: LongWord;
  Outcome: TI2cResult;
  Transfers: QWord;
  Released: QWord;
  Waited: Int64;
begin
  Bus := nil;
  for Index := 0 to I2cBusCount - 1 do
    if (I2cBusAt(Index)^.Kind <> nil) and TextIsEqual(I2cBusAt(Index)^.Kind, 'i801') then
      Bus := I2cBusAt(Index);
  Check((Bus <> nil) and (Bus^.PowerNode <> nil), 'i2c: the i801 SMBus host found');
  if (Bus = nil) or (Bus^.PowerNode = nil) then
    Exit;
  Node := PDeviceNode(Bus^.PowerNode);
  Check(PrepareI2cBus(Bus, I2cStandardSpeed), 'i2c: the bus set up');
  Check(WaitForStatusLimit(Node, RuntimePowerSuspended, I2cWaitMilliseconds) >= 0,
    'i2c: the idle SMBus host suspended');
  Transfers := Bus^.Transfers;
  DataLength := 0;
  Outcome := I2cSmbusTransfer(Bus, ProbeAddress, DriverSmbusQuick, False, 0, @Data[0], DataLength);
  Check((Bus^.Transfers = Transfers + 1) and (Outcome in [I2cDone, I2cNoAnswer]),
    'i2c: a transaction on the suspended host');
  Check(StatusOf(Node) = RuntimePowerActive, 'i2c: the transaction resumed the host');
  SleepMilliseconds(I2cDelayMilliseconds div 2);
  DataLength := 0;
  I2cSmbusTransfer(Bus, ProbeAddress, DriverSmbusQuick, False, 0, @Data[0], DataLength);
  Released := UptimeMilliseconds;
  Check(StatusOf(Node) = RuntimePowerActive, 'i2c: still up between transactions within the delay');
  Waited := WaitForStatusLimit(Node, RuntimePowerSuspended, I2cWaitMilliseconds);
  Say('i2c: suspended again after (ms): ', Int64(UptimeMilliseconds - Released));
  Check((Waited >= 0) and (UptimeMilliseconds - Released + 5 >= I2cDelayMilliseconds),
    'i2c: suspended again once the 1000 ms delay passed');
end;

procedure RunChecks(Context: Pointer);
var
  Node: PDeviceNode;
  Port: PDeviceNode;
  Pci: PPciDevice;
  Waited: Int64;
  PortCanSuspend: Boolean;
  PortCompanion: Pointer;
  Known: LongInt;
  TurnedOn: LongInt;
  Released: QWord;
  Starts: LongInt;
begin
  Node := TestNode;
  Port := Node^.Parent;
  Pci := PciOfNode(Node);
  PortCanSuspend := (Port <> nil) and PciBridgeD3Possible(Port);
  Say('root port may go to D3: ', Ord(PortCanSuspend));
  PortCompanion := nil;
  if Port <> nil then
    PortCompanion := Port^.FirmwareCompanion;
  Say('root port has an ACPI companion with power resources: ',
    Ord((PortCompanion <> nil) and AcpiDeviceUsesPowerResources(PortCompanion)));

  { 1. Idle: suspended after the delay, in D3hot; the port down too. }
  Waited := WaitForStatus(Node, RuntimePowerSuspended);
  Check(Waited >= 0, 'idle device suspended');
  Check(StateOf(Node) = PciStateD3Hot, 'idle device in D3hot (PMCSR)');
  Check(SuspendCalls = 1, 'driver suspend routine ran once');
  if PortCanSuspend then
  begin
    Check(WaitForStatus(Port, RuntimePowerSuspended) >= 0, 'root port suspended after its only child');
    { QEMU's pcie-root-port has no power management capability: its
      D3 is its companion's alone. }
    if StateOf(Port) <> PciStateUnknown then
      Check(StateOf(Port) = PciStateD3Hot, 'root port in D3hot (PMCSR)');
    if (PortCompanion <> nil) and AcpiDeviceUsesPowerResources(PortCompanion) then
    begin
      if StateOf(Port) <> PciStateUnknown then
      begin
        { A port with the capability: D3cold, the resource off. }
        Check(AcpiDevicePowerState(PortCompanion) = AcpiStateD3Cold, 'root port companion in D3cold');
        CountAcpiPowerResources(Known, TurnedOn);
        Check((Known >= 1) and (TurnedOn = 0), 'root port power resource off');
      end
      else
      begin
        { Without it Linux's pci_pm_init leaves d3cold_allowed off:
          D3hot through the companion (_PS3), _PR3's resource kept on. }
        Check(AcpiDevicePowerState(PortCompanion) = AcpiStateD3Hot, 'root port companion in D3hot (no d3cold_allowed)');
        CountAcpiPowerResources(Known, TurnedOn);
        Check((Known >= 1) and (TurnedOn >= 1), 'root port power resource kept on for D3hot (_PR3)');
      end;
    end;
  end;

  { 2. A hold: up, D0, configuration as it was; the port up first. }
  Check(HoldDevicePower(Node), 'hold resumes the device');
  Check(StatusOf(Node) = RuntimePowerActive, 'held device active');
  Check(StateOf(Node) = PciStateD0, 'held device in D0 (PMCSR)');
  Check(ConfigurationKept(Pci), 'command register and BARs restored');
  Check(ResumeCalls = 1, 'driver resume routine ran once');
  if PortCanSuspend then
  begin
    Check(StatusOf(Port) = RuntimePowerActive, 'root port up while its child is held');
    if StateOf(Port) <> PciStateUnknown then
      Check(StateOf(Port) = PciStateD0, 'root port in D0 (PMCSR)');
    if (PortCompanion <> nil) and AcpiDeviceUsesPowerResources(PortCompanion) then
    begin
      Check(AcpiDevicePowerState(PortCompanion) = AcpiStateD0, 'root port companion in D0');
      CountAcpiPowerResources(Known, TurnedOn);
      Check(TurnedOn >= 1, 'root port power resource on');
    end;
  end;
  SleepMilliseconds(IdleDelayMilliseconds * 2);
  Check(StatusOf(Node) = RuntimePowerActive, 'held device stays up past the delay');

  { 3. Released: up for the delay, then down. }
  ReleaseDevicePower(Node);
  Released := UptimeMilliseconds;
  Check(StatusOf(Node) = RuntimePowerActive, 'released device still up at once');
  Waited := WaitForStatus(Node, RuntimePowerSuspended);
  Check((Waited >= 0) and (UptimeMilliseconds - Released + 5 >= IdleDelayMilliseconds),
    'released device suspended after its idle delay');
  Say('released device suspended after (ms): ', Int64(UptimeMilliseconds - Released));
  Check(StateOf(Node) = PciStateD3Hot, 'released device back in D3hot');
  if PortCanSuspend then
    Check(WaitForStatus(Port, RuntimePowerSuspended) >= 0, 'root port down again');

  { 4. A failed resume: the hold says so, the driver is restarted. }
  Starts := StartCount;
  FailNextResume := True;
  Check(not HoldDevicePower(Node), 'failed resume reported to the holder');
  ReleaseDevicePowerNoIdle(Node);
  Waited := 0;
  while (StartCount = Starts) and (Waited < WaitLimitMilliseconds) do
  begin
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  Check(StartCount > Starts, 'driver restarted after the failed resume');
  Check(WaitForStatus(TestNode, RuntimePowerSuspended) >= 0, 'restarted device suspended again');

  RunClassAndLatencyChecks;
  RunUsbChecks;
  RunI2cChecks;

  DebugBeginMessage;
  DebugWriteTag('rtpm-test');
  DebugWrite('done: ');
  DebugWriteDecimal(QWord(Passed));
  DebugWrite(' passed, ');
  DebugWriteDecimal(QWord(Failed));
  DebugWriteLine(' failed');
  DebugEndMessage;
end;

function TestSuspend(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  Inc(SuspendCalls);
  Result := RuntimePowerDone;
end;

function TestResume(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  Inc(ResumeCalls);
  if FailNextResume then
  begin
    FailNextResume := False;
    Exit(RuntimePowerFailed);
  end;
  Result := RuntimePowerDone;
end;

function StartTest(Node: PDeviceNode): TDeviceStartStatus;
begin
  Inc(StartCount);
  TestNode := Node;
  SaveConfiguration(PciOfNode(Node));
  SetDevicePowerDelay(Node, IdleDelayMilliseconds);
  AllowDevicePowerDown(Node);
  DeviceSupportsRuntimePower(Node);
  if not TestStarted then
  begin
    TestStarted := True;
    CreateSystemThread(@RunChecks, nil, 16, 'RuntimePowerTest', False);
  end;
  Result := DeviceStartOk;
end;

function StopTest(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

procedure RemoveTest(Node: PDeviceNode);
begin
end;

procedure RegisterRuntimePowerTestDriver;
begin
  if not DriverTestOptionHas('runtimepower') then
    Exit;
  Matches[0] := PciDeviceMatch(VirtioVendorId, ModernBalloonDeviceId, nil);
  Matches[1] := EndOfMatches;
  RegisterPciDriver(Description, 'runtime-power-test', @Matches[0], DeviceServiceIoSystem, @StartTest);
  Description.StopDevice := @StopTest;
  Description.RemoveDevice := @RemoveTest;
  Description.RuntimeSuspend := @TestSuspend;
  Description.RuntimeResume := @TestResume;
end;

end.
