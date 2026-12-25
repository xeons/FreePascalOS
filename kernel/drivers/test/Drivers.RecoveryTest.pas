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
  driver.inject=recovery-test:fault-in=start (its times), its start
  maps the device's registers and writes through a nil pointer, in the
  module's own code: the device manager's recovery point unwinds it,
  the start fails with "a fault in its driver", recovery switches the
  mapping it left to the fence page, and the ladder starts it again.
  The new start says what the old mapping reads (all ones), reads the
  edu device's identification register and says it runs.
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
  Io.FaultInjectionRules,
  Io.FaultInjection,
  Relay.Index,
  Memory.DeviceMapping,
  Debug.Output;

const
  EduVendorId = $1234;
  EduDeviceId = $11E8;
  { The edu device's identification register: 0xRRrr00ed. }
  EduIdentification = $00;
  EduRegisterBytes = 4096;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;
  { Written through by the deliberate fault (never set). }
  Nowhere: PLongWord = nil;
  Registers: PByte;
  StaleRegisters: PByte;

procedure Say(Node: PDeviceNode; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('recovery-test');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ fault-in=start of driver.inject=, as many times as its set says. }
function FaultWanted: Boolean;
var
  InjectionSet: PInjectionSet;
begin
  Result := False;
  if FindDriverInjection('recovery-test', InjectionFaultIn, InjectionRoutineStart) = nil then
    Exit;
  InjectionSet := FindDriverInjectionSet('recovery-test');
  Result := TakeInjectionFiring(InjectionSet);
end;

function StartRecoveryTest(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Bar: TPciBar;
  Identification: LongWord;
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
  if FaultWanted then
  begin
    SayInjection('recovery-test', InjectionFaultIn, 'start: a write through nil');
    { What the next start looks at; the mapping stays the faulted
      start's, left for recovery to fence. }
    StaleRegisters := Registers;
    Nowhere^ := $DEAD;
  end;
  Identification := PLongWord(Registers + EduIdentification)^;
  if (Identification and $FF) <> $ED then
  begin
    Say(Node, 'not an edu device');
    UnmapDeviceMemory(Registers, EduRegisterBytes);
    Registers := nil;
    Exit;
  end;
  Say(Node, 'running');
  Result := DeviceStartOk;
end;

function StopRecoveryTest(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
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
