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
  The recovery test driver (make recovery-qemu-test, docs/architecture/
  driver-framework-recovery.md, "Tests"): a module binding QEMU's edu
  device (1234:11e8) when driver.test= has recovery. Told to by
  driver.test=recoveryfault, its first start maps the device's
  registers and writes through a nil pointer, in the module's own code: the device manager's recovery point unwinds it,
  the start fails with "a fault in its driver", recovery switches the
  mapping it left to the fence page, and the ladder starts it again.
  The new start says what the old mapping reads (all ones), reads the
  edu device's identification register and says it runs. Started, it
  makes a thread, which queues a deferred call: with driver.inject=
  recovery-test:fault-in=thread,fault-in=deferred they fault on purpose
  (Kernel.RecoveryPoints), are unwound, and the ladder restarts it.
  Its thread says it is done (what the stop waits for) LateExitMilliseconds
  before its routine returns: the check after each removal waits for
  it, and must find nothing left (a thread that signalled its driver
  and has not yet returned, as NVMe's recovery thread).

  Unloading and swapping (make module-unload-qemu-test, migration phase
  7): with driver.test=recoveryunload the device's starts and stops,
  counted in its node (recovery-test.starts, recovery-test.stops, so
  every copy of the module sees the same count), follow the test's
  script:
  - the 2nd start (a reload's new copy) fails: the reload rolls back;
  - the 2nd stop (an unload) leaves three heap blocks allocated: the
    unload reports them and frees them with the copy's heap;
  - the 4th start leaves the address of one of its routines in the
    kernel's data (the protection key probe word): the next unload keeps
    the copy; the 5th start clears it and the reaper frees the kept one;
  - the 4th and 5th stops sleep in this module's own code for
    HangSeconds, past the stop's deadline: a restart's has the ladder
    start the device on a fresh copy, the old copy kept while the call
    is inside it and freed once it returns; an unload's leaves the
    device disabled and the module loaded.
}
unit Drivers.RecoveryTest;

{$mode objfpc}

interface

procedure RegisterRecoveryTestDriver;

implementation

uses
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.Pci,
  Io.PciBus,
  Kernel.DeferredCalls,
  Kernel.Scheduler,
  Processes.Thread,
  Relay.Index,
  Memory.DeviceMapping,
  Memory.KernelHeap,
  Modules.ProtectionKeys,
  Debug.Output;

const
  EduVendorId = $1234;
  EduDeviceId = $11E8;
  { The edu device's identification register: 0xRRrr00ed. }
  EduIdentification = $00;
  EduRegisterBytes = 4096;
  ThreadPriority = 12;
  { A small block and a large one (its own pages, guard pages around). }
  SmallProbeBytes = 64;
  LargeProbeBytes = 8192;
  HeapBlockHeaderBytes = 16;
  PageBytes = 4096;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;
  Registers: PByte;
  Deferred: TDeferredCall;
  DeferredRan: Boolean;
  ThreadDone: Boolean;
  { The leaking stop's blocks (in this copy's own data: not a reference
    from outside). }
  Leaked: array[0..2] of Pointer;

const
  HangSeconds = 25;
  { Under the ledger's wait for a removed owner's threads. }
  LateExitMilliseconds = 400;
  { recoveryunload's script (the counts at which each happens). }
  FailingStart = 2;
  LeakingStop = 2;
  ReferringStart = 4;
  ClearingStart = 5;
  FirstHangingStop = 4;
  LastHangingStop = 5;

procedure Say(Node: PDeviceNode; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('recovery-test');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ driver.test=recoveryfault: the first start faults in this module's
  own code (the fault-in= rules fault before the driver's code runs):
  it writes past the end of its large heap block, into the guard page
  after it (its separated allocations). }
{ What one start leaves for the next is kept on the node: the ladder
  starts the device on a fresh copy of this module, whose variables
  start again from zero (as a Linux module's after modprobe). }
function NodeValue(Node: PDeviceNode; Name: PChar): Int64;
begin
  if not ReadNodeIntegerProperty(Node, Name, Result) then
    Result := 0;
end;

function FaultWanted(Node: PDeviceNode): Boolean;
begin
  Result := (NodeValue(Node, 'recovery-test.faulted') = 0) and DriverTestOptionHas('recoveryfault');
  SetNodeIntegerProperty(Node, 'recovery-test.faulted', 1);
end;

{ At dispatch level: no logging. }
procedure RunDeferred(Context: Pointer);
begin
  DeferredRan := True;
end;

{ The driver's own thread: queues the deferred call and says what ran
  (driver.inject=recovery-test:fault-in=thread and fault-in=deferred
  fault them instead). }
procedure RunTestThread(Context: Pointer);
var
  Node: PDeviceNode;
  Waited: LongInt;
begin
  Node := PDeviceNode(Context);
  Say(Node, 'its thread runs');
  DeferredRan := False;
  QueueDeferredCall(Deferred);
  Waited := 0;
  while not DeferredRan and (Waited < 50) do
  begin
    SleepMilliseconds(10);
    Inc(Waited);
  end;
  if DeferredRan then
    Say(Node, 'its deferred call ran')
  else
    Say(Node, 'its deferred call did not run');
  ThreadDone := True;
  { Still in this module's code after the stop has heard it is done. }
  SleepMilliseconds(LateExitMilliseconds);
end;

{ recoveryunload's count Name of Node, counted one more. }
function CountOnNode(Node: PDeviceNode; Name: PChar): Int64;
begin
  if not ReadNodeIntegerProperty(Node, Name, Result) then
    Result := 0;
  Inc(Result);
  SetNodeIntegerProperty(Node, Name, Result);
end;

function StartRecoveryTest(Node: PDeviceNode): TDeviceStartStatus;
var
  Starts: Int64;
  Pci: PPciDevice;
  Bar: TPciBar;
  Identification: LongWord;
  Small, Large: PByte;
  Faulting: Boolean;
  StaleRegisters: PByte;
begin
  Result := DeviceStartFailed;
  Pci := PciOfNode(Node);
  if (Pci = nil) or not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  { The instance that faulted left its mapping: recovery switched it to
    the fence page, which reads all ones. }
  StaleRegisters := PByte(PtrUInt(NodeValue(Node, 'recovery-test.stale-registers')));
  if StaleRegisters <> nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('recovery-test');
    DebugWrite(@Node^.Location[0]);
    DebugWrite(': the faulted start''s mapping reads 0x');
    DebugWriteHex(PLongWord(StaleRegisters + EduIdentification)^, 8);
    DebugWriteLine('');
    DebugEndMessage;
    SetNodeIntegerProperty(Node, 'recovery-test.stale-registers', 0);
  end;
  PciEnableDevice(Pci, False);
  Registers := MapDeviceMemory(Bar.PhysicalAddress, EduRegisterBytes);
  if Registers = nil then
    Exit;
  { Separated allocations: this module's blocks come from its own heap
    arena. }
  Small := AllocateKernelMemory(SmallProbeBytes);
  Large := AllocateKernelMemory(LargeProbeBytes);
  if (Small <> nil) and (Large <> nil) and (KernelHeapArenaOf(Small) > 0) and
     (KernelHeapArenaOf(Small) = KernelHeapArenaOf(Large)) then
  begin
    DebugBeginMessage;
    DebugWriteTag('recovery-test');
    DebugWrite(@Node^.Location[0]);
    DebugWrite(': its blocks are in its own heap arena (');
    DebugWriteDecimal(KernelHeapArenaOf(Small));
    DebugWriteLine(')');
    DebugEndMessage;
  end
  else
    Say(Node, 'its blocks are in the kernel''s heap');
  { driver.test=recoverypks (with pks=on): the start that would write
    past its block writes into the kernel's data instead, which its
    protection key keeps it from; the next start sees the value kept. }
  if NodeValue(Node, 'recovery-test.probe-written') <> 0 then
  begin
    SetNodeIntegerProperty(Node, 'recovery-test.probe-written', 0);
    if ProtectionKeyProbeAddress^ = 0 then
    begin
      Say(Node, 'the kernel''s data kept its value: the write faulted on its protection key');
      DebugBeginMessage;
      DebugWriteTag('recovery-test');
      DebugWrite(@Node^.Location[0]);
      DebugWrite(': kernel code given the kernel''s rights by a fault so far: ');
      DebugWriteDecimal(ProtectionKeyFaultsOpenedCount);
      DebugWriteLine('');
      DebugEndMessage;
    end
    else
      Say(Node, 'the kernel''s data was changed: its protection key did not hold');
  end;
  Faulting := FaultWanted(Node);
  if Faulting and DriverTestOptionHas('recoverypks') and ModuleProtectionKeysAreOn then
  begin
    Say(Node, 'driver.test=recoverypks: its start writes into the kernel''s data');
    SetNodeIntegerProperty(Node, 'recovery-test.stale-registers', Int64(PtrUInt(Registers)));
    SetNodeIntegerProperty(Node, 'recovery-test.probe-written', 1);
    ProtectionKeyProbeAddress^ := $DEAD;
  end
  else if Faulting then
  begin
    Say(Node, 'driver.test=recoveryfault: its start writes past its heap block into the guard page');
    { What the next start looks at; the mapping stays the faulted
      start's, left for recovery to fence (the blocks are lost to the
      fault, as a faulted driver's are until its module is unloaded). }
    SetNodeIntegerProperty(Node, 'recovery-test.stale-registers', Int64(PtrUInt(Registers)));
    { The block's pages end PageBytes - 16 bytes after the last whole
      page its data starts in; the next page is the guard. }
    PByte(Large)[((LargeProbeBytes + HeapBlockHeaderBytes + PageBytes - 1) div PageBytes) * PageBytes -
      HeapBlockHeaderBytes] := $DE;
  end;
  FreeKernelMemory(Small);
  FreeKernelMemory(Large);
  Identification := PLongWord(Registers + EduIdentification)^;
  if (Identification and $FF) <> $ED then
  begin
    Say(Node, 'not an edu device');
    UnmapDeviceMemory(Registers, EduRegisterBytes);
    Registers := nil;
    Exit;
  end;
  Starts := 0;
  if DriverTestOptionHas('recoveryunload') then
    Starts := CountOnNode(Node, 'recovery-test.starts');
  if Starts = FailingStart then
  begin
    Say(Node, 'driver.test=recoveryunload: this start fails');
    UnmapDeviceMemory(Registers, EduRegisterBytes);
    Registers := nil;
    Exit;
  end;
  if Starts = ReferringStart then
  begin
    Say(Node, 'driver.test=recoveryunload: it leaves a routine''s address in the kernel''s data');
    ProtectionKeyProbeAddress^ := QWord(@RunDeferred);
  end
  else if Starts = ClearingStart then
  begin
    Say(Node, 'driver.test=recoveryunload: it clears the address it left');
    ProtectionKeyProbeAddress^ := 0;
  end;
  Say(Node, 'running');
  InitializeDeferredCall(Deferred, @RunDeferred, nil);
  ThreadDone := False;
  if CreateSystemThread(@RunTestThread, Node, ThreadPriority, 'recovery-test', False) = nil then
    ThreadDone := True;
  Result := DeviceStartOk;
end;

function StopRecoveryTest(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Waited: LongInt;
  Stops: Int64;
  Index: LongInt;
begin
  Stops := 0;
  if DriverTestOptionHas('recoveryunload') then
    Stops := CountOnNode(Node, 'recovery-test.stops');
  if (Stops >= FirstHangingStop) and (Stops <= LastHangingStop) then
  begin
    Say(Node, 'driver.test=recoveryunload: its stop sleeps in its own code, past its deadline');
    Waited := 0;
    while Waited < HangSeconds * 10 do
    begin
      SleepMilliseconds(100);
      Inc(Waited);
    end;
    Say(Node, 'its hung stop returns');
    Exit(True);
  end;
  if Stops = LeakingStop then
  begin
    for Index := 0 to High(Leaked) do
      Leaked[Index] := AllocateKernelMemory(100);
    Say(Node, 'driver.test=recoveryunload: its stop leaves three blocks allocated');
  end;
  { Its thread ends by itself (or faulted, and ended at its point). }
  Waited := 0;
  while not ThreadDone and (Waited < 200) do
  begin
    SleepMilliseconds(10);
    Inc(Waited);
  end;
  CancelDeferredCall(Deferred);
  if Registers <> nil then
    UnmapDeviceMemory(Registers, EduRegisterBytes);
  Registers := nil;
  Result := True;
end;

procedure RemoveRecoveryTest(Node: PDeviceNode);
begin
end;

procedure RegisterRecoveryTestDriver;
begin
  if not DriverTestOptionHas('recovery') then
    Exit;
  Matches[0] := PciDeviceMatch(EduVendorId, EduDeviceId, nil);
  Matches[1] := EndOfMatches;
  RegisterPciDriver(Description, 'recovery-test', @Matches[0], DeviceServiceIoSystem, @StartRecoveryTest);
  Description.StopDevice := @StopRecoveryTest;
  Description.RemoveDevice := @RemoveRecoveryTest;
end;

end.
