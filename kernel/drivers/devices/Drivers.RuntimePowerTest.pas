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
      _PR3): the port goes to D3cold with the resource off, and back to
      D0 with it on;
    - a hold that the driver's resume fails is reported, and the driver
      is restarted (the failed resume's recovery).
  The last line is "[rtpm-test] done: N passed, M failed".
}
unit Drivers.RuntimePowerTest;

{$mode objfpc}

interface

procedure RegisterRuntimePowerTestDriver;

implementation

uses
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
      Check(AcpiDevicePowerState(PortCompanion) = AcpiStateD3Cold, 'root port companion in D3cold');
      CountAcpiPowerResources(Known, TurnedOn);
      Check((Known >= 1) and (TurnedOn = 0), 'root port power resource off');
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
