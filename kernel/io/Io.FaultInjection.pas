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
  Fault injection (migration phase 9; docs/architecture/driver-
  framework-recovery.md, "Checking mode and fault injection"): the
  kernel option driver.inject= read at start (Io.FaultInjectionRules
  reads it) and the questions the injection points ask, by driver
  name. The points are in the KPI and the frameworks, so a driver
  carries no test code:

    report=        Io.HealthReporters, when the reporter registers
    request-lose=  Io.DeviceQueues, when the queue gives the driver a
                   request
    fault-after=   the same, a deliberate fault in the driver's context
    fault-in=      every recovery point's call (Kernel.RecoveryPoints:
                   start, stop, remove, request, thread, deferred,
                   health, class), through its injection query
    hang-in=       StopDevice and RemoveDevice (Io.DriverCalls), and
                   StartDevice (Io.DeviceManager: the last known
                   good test's hang while a module starts)
    alloc-fail=    the kernel heap (Memory.KernelHeap's hook)
    bus-timeout=   USB's transfers (Drivers.Xhci)

  Each rule of a set fires Times times (0: every time); each injection is logged
  ("inject: nvme: request-lose: ..."), so a test can tell an injected
  failure from a real one. Counting is lock free: the points are on
  request paths, some at dispatch level.
}
unit Io.FaultInjection;

{$mode objfpc}

interface

uses
  Io.FaultInjectionRules;

{ Reads driver.inject= (at start, before the drivers). }
procedure InitializeFaultInjection;
{ Some set is given (the points' quick test). }
function FaultInjectionIsActive: Boolean;
{ The rule of Kind (and Routine) for Driver, nil if none. }
function FindDriverInjection(Driver: PChar; Kind: TInjectionKind; Routine: TInjectionRoutine): PInjectionRule;
{ The set of Driver (its delay, its times). }
function FindDriverInjectionSet(Driver: PChar): PInjectionSet;
{ Counts one event against a counting rule (fault-after, request-lose,
  bus-timeout): True when this is the Nth since the last firing and the
  set may still fire. Lock free; any level. }
function CountInjectionEvent(Driver: PChar; Kind: TInjectionKind): Boolean;
{ Takes one of the rule's firings (each rule fires the set's times):
  False when they are used up. Lock free; any level. }
function TakeInjectionFiring(InjectionSet: PInjectionSet; Rule: PInjectionRule): Boolean;
{ The log line of a firing. Passive or dispatch level. }
procedure SayInjection(Driver: PChar; Kind: TInjectionKind; Text: PChar);
{ hang-in=ROUTINE for Node's driver, taking a firing (passive level). }
function HangWanted(Node: Pointer; Routine: TInjectionRoutine): Boolean;
{ fault-after=N: True at the Nth request a device queue gives Node's
  driver (lock free; any level). }
function FaultAfterWanted(Node: Pointer): Boolean;
{ Never returns: hang-in='s hang (sleeps). }
procedure HangOnPurpose;
{ Driver Name's rules replaced at run time (drivers inject NAME RULES,
  /dev/modules "inject NAME RULES"; RULES as driver.inject= takes them
  after NAME:, "clear" or empty takes them away): ErrorInvalidArgument
  with Problem saying why, ErrorNoSpace when every set is taken.
  Counting starts again for the set. Passive level. }
function SetDriverInjection(Name, Rules: PChar; Problem: PChar; ProblemCapacity: PtrUInt): LongInt;
{ "inject NAME: RULES" a line for each set with rules (/dev/modules). }
procedure WriteInjectionList(Text: PChar; Capacity: PtrUInt);

implementation

uses
  Runtime.Atomic,
  Kernel.Options,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.RecoveryPoints,
  Memory.KernelHeap,
  Io.DeviceNodes,
  Abi.SystemCalls,
  Io.TextBuffers,
  Kernel.Mutex,
  Runtime.Text,
  Debug.Output;

const
  OptionTextLength = 512;
  InjectionTextLength = 200;

var
  Sets: TInjectionSets;
  Active: Boolean;
  Fired: array[0..MaximumInjectionSets - 1, 0..MaximumInjectionRules - 1] of PtrUInt;
  Counted: array[0..MaximumInjectionSets - 1, 0..MaximumInjectionRules - 1] of Int64;
  { Each set's rules as given ('' for driver.inject='s), and what a
    change reads them into. }
  Texts: array[0..MaximumInjectionSets - 1, 0..InjectionTextLength - 1] of Char;
  Scratch: TInjectionSets;
  ChangeLock: TMutex;

function DriverNameOfOwner(Owner: LongWord): PChar;
var
  Node: PDeviceNode;
begin
  Result := nil;
  if Owner = 0 then
    Exit;
  Node := FindDeviceNode(Owner);
  if (Node <> nil) and (Node^.Driver <> nil) then
    Result := Node^.Driver^.Name;
end;

{ Kernel.RecoveryPoints' question: fault-in= for the call. }
function InjectedFaultWanted(Owner: LongWord; What: PChar): Boolean;
var
  Driver: PChar;
  Routine: TInjectionRoutine;
begin
  Result := False;
  Driver := DriverNameOfOwner(Owner);
  if Driver = nil then
    Exit;
  Routine := InjectionRoutineOfCall(What);
  if Routine = InjectionRoutineNone then
    Exit;
  Result := TakeInjectionFiring(FindDriverInjectionSet(Driver), FindDriverInjection(Driver, InjectionFaultIn, Routine));
  if Result and (CurrentPriorityLevel = PassiveLevel) then
    SayInjection(Driver, InjectionFaultIn, What);
end;

{ Memory.KernelHeap's question: alloc-fail= for the owner's driver. }
function AllocationShouldFail(Owner: LongWord): Boolean;
var
  Driver: PChar;
begin
  Driver := DriverNameOfOwner(Owner);
  Result := (Driver <> nil) and CountInjectionEvent(Driver, InjectionAllocFail);
  if Result and (CurrentPriorityLevel = PassiveLevel) then
    SayInjection(Driver, InjectionAllocFail, 'a kernel heap allocation fails');
end;

procedure InitializeFaultInjection;
var
  Text: array[0..OptionTextLength - 1] of Char;
  Index: LongInt;
begin
  Active := False;
  Sets.Count := 0;
  InitializeMutex(ChangeLock);
  if not GetKernelOptionValue('driver.inject', @Text[0], SizeOf(Text)) then
    Exit;
  if not ReadInjectionRules(@Text[0], Sets) then
  begin
    DebugBeginMessage;
    DebugWriteTag('inject');
    DebugWrite('driver.inject: ');
    DebugWrite(@Sets.Problem[0]);
    DebugWriteLine(' (that part is ignored)');
    DebugEndMessage;
  end;
  Active := Sets.Count > 0;
  if Active then
  begin
    SetInjectedFaultQuery(@InjectedFaultWanted);
    SetKernelHeapInjection(@AllocationShouldFail);
  end;
  for Index := 0 to Sets.Count - 1 do
  begin
    DebugBeginMessage;
    DebugWriteTag('inject');
    DebugWrite('armed for ');
    DebugWrite(@Sets.Sets[Index].Driver[0]);
    DebugWrite(': ');
    DebugWriteDecimal(Sets.Sets[Index].RuleCount);
    DebugWrite(' rules, ');
    if Sets.Sets[Index].Times = 0 then
      DebugWriteLine('every time')
    else
    begin
      DebugWriteDecimal(Sets.Sets[Index].Times);
      DebugWriteLine(' times');
    end;
    DebugEndMessage;
  end;
end;

function FaultInjectionIsActive: Boolean;
begin
  Result := Active;
end;

function FindDriverInjectionSet(Driver: PChar): PInjectionSet;
begin
  Result := nil;
  if Active then
    Result := FindInjectionSet(Sets, Driver);
end;

function FindDriverInjection(Driver: PChar; Kind: TInjectionKind; Routine: TInjectionRoutine): PInjectionRule;
var
  InjectionSet: PInjectionSet;
begin
  Result := nil;
  InjectionSet := FindDriverInjectionSet(Driver);
  if InjectionSet <> nil then
    Result := FindInjectionRule(InjectionSet, Kind, Routine);
end;

function SetIndex(InjectionSet: PInjectionSet): LongInt;
begin
  Result := (PtrUInt(InjectionSet) - PtrUInt(@Sets.Sets[0])) div SizeOf(TInjectionSet);
end;

function RuleIndexOf(InjectionSet: PInjectionSet; Rule: PInjectionRule): LongInt;
begin
  Result := (PtrUInt(Rule) - PtrUInt(@InjectionSet^.Rules[0])) div SizeOf(TInjectionRule);
end;

function TakeInjectionFiring(InjectionSet: PInjectionSet; Rule: PInjectionRule): Boolean;
var
  Index: LongInt;
  RuleIndex: LongInt;
  Seen: PtrUInt;
begin
  if (InjectionSet = nil) or (Rule = nil) then
    Exit(False);
  Index := SetIndex(InjectionSet);
  RuleIndex := RuleIndexOf(InjectionSet, Rule);
  if InjectionSet^.Times = 0 then
    Exit(True);
  repeat
    Seen := AtomicLoad(Fired[Index, RuleIndex]);
    if Seen >= InjectionSet^.Times then
      Exit(False);
  until AtomicCompareExchange(Fired[Index, RuleIndex], Seen + 1, Seen) = Seen;
  Result := True;
end;

function CountInjectionEvent(Driver: PChar; Kind: TInjectionKind): Boolean;
var
  InjectionSet: PInjectionSet;
  Rule: PInjectionRule;
  RuleIndex: LongInt;
  Count: Int64;
begin
  Result := False;
  if not Active then
    Exit;
  InjectionSet := FindInjectionSet(Sets, Driver);
  if InjectionSet = nil then
    Exit;
  Rule := FindInjectionRule(InjectionSet, Kind, InjectionRoutineNone);
  if (Rule = nil) or (Rule^.Count = 0) then
    Exit;
  RuleIndex := RuleIndexOf(InjectionSet, Rule);
  Count := AtomicIncrement(Counted[SetIndex(InjectionSet), RuleIndex]);
  if (QWord(Count) mod Rule^.Count) <> 0 then
    Exit;
  Result := TakeInjectionFiring(InjectionSet, Rule);
end;

procedure SayInjection(Driver: PChar; Kind: TInjectionKind; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('inject');
  DebugWrite(Driver);
  DebugWrite(': ');
  DebugWrite(InjectionKindName(Kind));
  if Text <> nil then
  begin
    DebugWrite(': ');
    DebugWrite(Text);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function HangWanted(Node: Pointer; Routine: TInjectionRoutine): Boolean;
var
  Driver: PChar;
begin
  Result := False;
  if not Active or (Node = nil) or (PDeviceNode(Node)^.Driver = nil) then
    Exit;
  Driver := PDeviceNode(Node)^.Driver^.Name;
  Result := TakeInjectionFiring(FindDriverInjectionSet(Driver), FindDriverInjection(Driver, InjectionHangIn, Routine));
  if Result then
    SayInjection(Driver, InjectionHangIn, 'the call never returns');
end;

function FaultAfterWanted(Node: Pointer): Boolean;
begin
  Result := Active and (Node <> nil) and (PDeviceNode(Node)^.Driver <> nil) and
    CountInjectionEvent(PDeviceNode(Node)^.Driver^.Name, InjectionFaultAfter);
end;

procedure HangOnPurpose;
begin
  repeat
    SleepMilliseconds(60000);
  until False;
end;

function SetDriverInjection(Name, Rules: PChar; Problem: PChar; ProblemCapacity: PtrUInt): LongInt;
var
  Line: array[0..InjectionNameLength + InjectionTextLength + 1] of Char;
  Existing: PInjectionSet;
  Slot, Rule, RuleCount: LongInt;
begin
  if Problem <> nil then
    Problem[0] := #0;
  if (Name = nil) or (Name^ = #0) or (TextLength(Name) >= InjectionNameLength) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
  AcquireMutex(ChangeLock);
  Existing := FindInjectionSet(Sets, Name);
  if (Rules = nil) or (Rules^ = #0) or TextIsEqual(Rules, 'clear') then
  begin
    if Existing <> nil then
    begin
      Existing^.RuleCount := 0;
      Texts[SetIndex(Existing), 0] := #0;
    end;
    ReleaseMutex(ChangeLock);
    Exit;
  end;
  if TextLength(Rules) >= InjectionTextLength then
  begin
    ReleaseMutex(ChangeLock);
    Exit(ErrorInvalidArgument);
  end;
  CopyText(@Line[0], Name, SizeOf(Line));
  AppendText(@Line[0], SizeOf(Line), ':');
  AppendText(@Line[0], SizeOf(Line), Rules);
  if not ReadInjectionRules(@Line[0], Scratch) or (Scratch.Count <> 1) then
  begin
    if Problem <> nil then
      CopyText(Problem, @Scratch.Problem[0], ProblemCapacity);
    ReleaseMutex(ChangeLock);
    Exit(ErrorInvalidArgument);
  end;
  if Existing <> nil then
    Slot := SetIndex(Existing)
  else if Sets.Count < MaximumInjectionSets then
    Slot := Sets.Count
  else
  begin
    ReleaseMutex(ChangeLock);
    Exit(ErrorNoSpace);
  end;
  { The points see no rules while the set changes, then all of them. }
  RuleCount := Scratch.Sets[0].RuleCount;
  Sets.Sets[Slot].RuleCount := 0;
  FullMemoryBarrier;
  for Rule := 0 to MaximumInjectionRules - 1 do
  begin
    Fired[Slot, Rule] := 0;
    Counted[Slot, Rule] := 0;
  end;
  Scratch.Sets[0].RuleCount := 0;
  Sets.Sets[Slot] := Scratch.Sets[0];
  FullMemoryBarrier;
  Sets.Sets[Slot].RuleCount := RuleCount;
  if Slot = Sets.Count then
  begin
    FullMemoryBarrier;
    Inc(Sets.Count);
  end;
  CopyText(@Texts[Slot, 0], Rules, InjectionTextLength);
  if not Active then
  begin
    SetInjectedFaultQuery(@InjectedFaultWanted);
    SetKernelHeapInjection(@AllocationShouldFail);
    Active := True;
  end;
  ReleaseMutex(ChangeLock);
  DebugBeginMessage;
  DebugWriteTag('inject');
  DebugWrite('armed for ');
  DebugWrite(Name);
  DebugWrite(' at run time: ');
  DebugWriteLine(Rules);
  DebugEndMessage;
end;

procedure WriteInjectionList(Text: PChar; Capacity: PtrUInt);
var
  Index: LongInt;
begin
  for Index := 0 to Sets.Count - 1 do
    if Sets.Sets[Index].RuleCount > 0 then
    begin
      AppendText(Text, Capacity, 'inject ');
      AppendText(Text, Capacity, @Sets.Sets[Index].Driver[0]);
      AppendText(Text, Capacity, ': ');
      if Texts[Index, 0] <> #0 then
        AppendText(Text, Capacity, @Texts[Index, 0])
      else
        AppendText(Text, Capacity, '(driver.inject= at boot)');
      AppendText(Text, Capacity, #10);
    end;
end;

end.
