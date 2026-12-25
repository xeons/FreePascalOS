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
  StaleRegisters: PByte;
  FaultedOnce: Boolean;
  { driver.test=recoverypks wrote into the kernel's data. }
  ProbeWritten: Boolean;
  Deferred: TDeferredCall;
  DeferredRan: Boolean;
  ThreadDone: Boolean;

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
function FaultWanted: Boolean;
begin
  Result := not FaultedOnce and DriverTestOptionHas('recoveryfault');
  FaultedOnce := True;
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
end;

function StartRecoveryTest(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Bar: TPciBar;
  Identification: LongWord;
  Small, Large: PByte;
  Faulting: Boolean;
begin
  Result := DeviceStartFailed;
  Pci := PciOfNode(Node);
  if (Pci = nil) or not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  { The instance that faulted left its mapping: recovery switched it to
    the fence page, which reads all ones. }
  if StaleRegisters <> nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('recovery-test');
    DebugWrite(@Node^.Location[0]);
    DebugWrite(': the faulted start''s mapping reads 0x');
    DebugWriteHex(PLongWord(StaleRegisters + EduIdentification)^, 8);
    DebugWriteLine('');
    DebugEndMessage;
    StaleRegisters := nil;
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
  if ProbeWritten then
  begin
    ProbeWritten := False;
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
  Faulting := FaultWanted;
  if Faulting and DriverTestOptionHas('recoverypks') and ModuleProtectionKeysAreOn then
  begin
    Say(Node, 'driver.test=recoverypks: its start writes into the kernel''s data');
    StaleRegisters := Registers;
    ProbeWritten := True;
    ProtectionKeyProbeAddress^ := $DEAD;
  end
  else if Faulting then
  begin
    Say(Node, 'driver.test=recoveryfault: its start writes past its heap block into the guard page');
    { What the next start looks at; the mapping stays the faulted
      start's, left for recovery to fence (the blocks are lost to the
      fault, as a faulted driver's are until its module is unloaded). }
    StaleRegisters := Registers;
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
begin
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
