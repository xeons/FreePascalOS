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
  The resource ledger (docs/architecture/resource-ledger.md): what each
  device's driver took from the kernel, recorded against the device's
  node, so that what is left after the node is removed is found and
  reported as a leak with what it is and where it was taken.

  The routines drivers already call record and give back what they hand
  out (LedgerTake, LedgerGive): Io.Dma's buffers and mappings,
  Memory.DeviceMapping's mappings, Io.Firmware's files, the class
  registrations (device files, network adapters, block devices, audio,
  input, displays, the other classes) and the frameworks' handlers. The
  owner is the current thread's (Kernel.LedgerOwners): the node being
  started while its driver's start runs, and later the node a thread or
  deferred call works for. Kernel threads, timers, deferred calls,
  interrupt vectors and heap blocks carry their owner themselves and
  are found by Io.LedgerScans.

  After a node is removed (Io.DeviceManager.RemoveDeviceNode) the
  ledger's thread checks it once things have settled
  (RemovalSettleMilliseconds: a driver's thread may still be on its
  way out, a deferred call draining): anything still owned is a leak,
  logged with the code that took it (Io.LedgerReports) and posted as a
  DeviceEventLedgerLeak. Nothing is freed for the driver: until
  drivers have stop paths (migration phase 3), something left may
  still be in use.

  Checking mode (driver.check=NAME[,NAME...], or all) makes the named
  drivers' nodes checked owners: every heap block they take is an
  entry with its back trace, and the strict checks run: giving back
  what an unrelated owner holds, giving back what the ledger never had
  (a double free), and taking or using anything (queueing a deferred
  call, setting a timer) after the node's removal. A failed check is
  logged and posted as DeviceEventLedgerCheckFailed; driver.check.panic
  panics instead.

  LedgerTake and LedgerGive may be called at or below DispatchLevel,
  never from an interrupt handler. Reports are written by the ledger's
  thread, at passive level.
}
unit Io.ResourceLedger;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.LedgerTable;

const
  OptionDriverCheck = 'driver.check';
  OptionDriverCheckPanic = 'driver.check.panic';
  { How long after a removal the check runs. }
  RemovalSettleMilliseconds = 1000;

type
  TLedgerViolationKind = (
    { Given back by an owner that is neither the holder nor related to
      it in the device tree. }
    LedgerViolationForeign,
    { Given back, but the ledger never had it: a double free. }
    LedgerViolationUnknown,
    { Taken for a node already removed. }
    LedgerViolationAfterRemoval,
    { A removed node's deferred call queued or timer set
      (Kernel.LedgerOwners.NoteLateLedgerUse). }
    LedgerViolationLateUse);

  TLedgerViolation = record
    What: TLedgerViolationKind;
    { The checked owner the violation is reported for, and the other
      side (the holder for a foreign release). }
    Owner: LongWord;
    Other: LongWord;
    Kind: LongWord;
    Key: QWord;
    Count: LongInt;
    Trace: array[0..LedgerTraceDepth - 1] of QWord;
  end;

{ Io.Startup, before any driver registers (the heap, the scheduler and
  the kernel's options are up). }
procedure InitializeResourceLedger;
{ The ledger's thread (when threads may be created). }
procedure StartResourceLedgerThread;
function ResourceLedgerIsRunning: Boolean;
{ Whether driver.check= names Name (or says all). }
function DriverIsChecked(Name: PChar): Boolean;
function CheckingModeIsOn: Boolean;
{ Checking mode for driver Name turned on or off at run time (drivers
  check NAME on|off, /dev/modules "check NAME on|off"): its devices are
  checked from their next start. With "all" in the list, off is only for
  all. False if the list is full. Passive level. }
function SetDriverChecking(Name: PChar; On: Boolean): Boolean;
{ The drivers checked ("all" or names with commas; empty: none). }
function CheckedDriverList: PChar;

{ The current owner took Kind Key (Size bytes; Text a name, may be
  nil). }
procedure LedgerTake(Kind: LongWord; Key, Size: QWord; Text: PChar);
procedure LedgerTakeFor(Owner: LongWord; Kind: LongWord; Key, Size: QWord; Text: PChar);
{ The current owner gave Kind Key back. }
procedure LedgerGive(Kind: LongWord; Key: QWord);
{ Kind Key belongs to NewOwner from now on (0: the kernel, a framework
  keeping it past its device). }
procedure LedgerHandOver(Kind: LongWord; Key: QWord; NewOwner: LongWord);
{ Owner's node is bound to a driver in checking mode. }
procedure MarkLedgerNodeChecked(Owner: LongWord);
{ Owner's node was removed: its check runs after the settle time. }
procedure ScheduleRemovalCheck(Owner: LongWord);

{ For /dev/devices and the reports: copies under the ledger's lock. }
procedure CopyLedgerTotals(Owner: LongWord; out Totals: TLedgerTotals);
{ Owner's entries after the first Skip, at most Capacity; More says
  whether there are others. }
function CopyLedgerEntries(Owner: LongWord; Skip: LongInt; Entries: PLedgerEntry; Capacity: LongInt;
  out More: Boolean): LongInt;
function LedgerLeakCountOf(Owner: LongWord): LongWord;
function LedgerViolationCountOf(Owner: LongWord): LongWord;
function LedgerRemovalWasChecked(Owner: LongWord): Boolean;
{ What could not be recorded (the table was full). }
function LedgerDroppedCount: QWord;
procedure NoteLedgerLeaks(Owner: LongWord; Count: LongWord);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Arch.Cpu,
  Kernel.LedgerOwners,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Kernel.Clock,
  Kernel.Options,
  Memory.KernelHeap,
  Processes.Thread,
  Io.DeviceNodes,
  Io.TextBuffers,
  Io.LedgerReports,
  Debug.StackTrace;

const
  NormalEntryCount = 8192;
  CheckingEntryCount = 65536;
  CheckListCapacity = 256;
  MaximumPendingChecks = 64;
  MaximumPendingViolations = 64;
  LedgerThreadPriority = 20;
  { The ledger's thread looks for late uses this often while checking
    mode is on. }
  LateUsePollMilliseconds = 2000;

type
  TPendingCheck = record
    Owner: LongWord;
    Due: QWord;
  end;

var
  Running: Boolean = False;
  Checking: Boolean = False;
  PanicOnViolation: Boolean = False;
  CheckList: array[0..CheckListCapacity - 1] of Char;
  LedgerLock: TSpinLock;
  Table: TLedgerTable;
  Pending: array[0..MaximumPendingChecks - 1] of TPendingCheck;
  PendingCount: LongInt;
  PendingDropped: LongInt;
  Violations: array[0..MaximumPendingViolations - 1] of TLedgerViolation;
  ViolationCount: LongInt;
  ViolationsDropped: LongInt;
  LeakCounts: array[0..LedgerOwnerLimit] of LongWord;
  ViolationCounts: array[0..LedgerOwnerLimit] of LongWord;
  RemovalChecked: array[0..LedgerOwnerLimit] of Boolean;
  WakeEvent: TEvent;
  WakeCall: TDeferredCall;
  ThreadStarted: Boolean = False;

{ --- Options ------------------------------------------------------------------ }

function NameIsInList(List: PChar; Name: PChar): Boolean;
var
  Start: LongInt;
  Index: LongInt;
  Length: LongInt;
begin
  Length := TextLength(Name);
  Start := 0;
  while List[Start] <> #0 do
  begin
    Index := 0;
    while (Index < Length) and (List[Start + Index] = Name[Index]) do
      Inc(Index);
    if (Index = Length) and ((List[Start + Index] = ',') or (List[Start + Index] = #0)) then
      Exit(True);
    while (List[Start] <> ',') and (List[Start] <> #0) do
      Inc(Start);
    if List[Start] = ',' then
      Inc(Start);
  end;
  Result := False;
end;

function DriverIsChecked(Name: PChar): Boolean;
begin
  Result := Checking and (Name <> nil) and (NameIsInList(@CheckList[0], 'all') or NameIsInList(@CheckList[0], Name));
end;

function CheckingModeIsOn: Boolean;
begin
  Result := Checking;
end;

function CheckedDriverList: PChar;
begin
  Result := @CheckList[0];
end;

function SetDriverChecking(Name: PChar; On: Boolean): Boolean;
var
  Updated: array[0..CheckListCapacity - 1] of Char;
  Entry: array[0..63] of Char;
  Start, Index, Length: LongInt;
begin
  Result := False;
  if (Name = nil) or (Name^ = #0) then
    Exit;
  Updated[0] := #0;
  Start := 0;
  Index := 0;
  while Index < CheckListCapacity do
  begin
    if (CheckList[Index] = ',') or (CheckList[Index] = #0) then
    begin
      Length := Index - Start;
      if (Length > 0) and (Length < SizeOf(Entry)) then
      begin
        CopyMemory(@Entry[0], @CheckList[Start], Length);
        Entry[Length] := #0;
        if not TextIsEqual(@Entry[0], Name) then
        begin
          if Updated[0] <> #0 then
            AppendText(@Updated[0], SizeOf(Updated), ',');
          AppendText(@Updated[0], SizeOf(Updated), @Entry[0]);
        end;
      end;
      Start := Index + 1;
      if CheckList[Index] = #0 then
        Break;
    end;
    Inc(Index);
  end;
  if On then
  begin
    if TextLength(@Updated[0]) + TextLength(Name) + 2 > CheckListCapacity then
      Exit;
    if Updated[0] <> #0 then
      AppendText(@Updated[0], SizeOf(Updated), ',');
    AppendText(@Updated[0], SizeOf(Updated), Name);
  end;
  CopyMemory(@CheckList[0], @Updated[0], SizeOf(CheckList));
  Checking := CheckList[0] <> #0;
  Result := True;
end;

{ --- The heap's checked blocks -------------------------------------------------- }

procedure CaptureTrace(Frame: QWord; out Trace: array of QWord);
var
  Bounds: TStackTraceBounds;
  Index: Integer;
  ReturnAddress: QWord;
begin
  for Index := 0 to High(Trace) do
    Trace[Index] := 0;
  if Frame = 0 then
    Exit;
  FindStackBounds(Frame, Bounds);
  for Index := 0 to High(Trace) do
  begin
    if not StepToCallerFrame(Frame, Bounds, ReturnAddress) then
      Break;
    Trace[Index] := ReturnAddress;
  end;
end;

procedure WakeLedgerThread(Context: Pointer);
begin
  SignalEvent(WakeEvent);
end;

{ Ledger lock held. }
procedure AddViolationLocked(What: TLedgerViolationKind; Owner, Other, Kind: LongWord; Key: QWord;
  constref Trace: array of QWord);
var
  Index: Integer;
begin
  if Owner <= LedgerOwnerLimit then
    Inc(ViolationCounts[Owner]);
  if ViolationCount >= MaximumPendingViolations then
  begin
    Inc(ViolationsDropped);
    Exit;
  end;
  Violations[ViolationCount].What := What;
  Violations[ViolationCount].Owner := Owner;
  Violations[ViolationCount].Other := Other;
  Violations[ViolationCount].Kind := Kind;
  Violations[ViolationCount].Key := Key;
  Violations[ViolationCount].Count := 1;
  for Index := 0 to LedgerTraceDepth - 1 do
    if Index <= High(Trace) then
      Violations[ViolationCount].Trace[Index] := Trace[Index]
    else
      Violations[ViolationCount].Trace[Index] := 0;
  Inc(ViolationCount);
end;

procedure TakeWithTrace(Owner: LongWord; Kind: LongWord; Key, Size: QWord; Text: PChar;
  constref Trace: array of QWord);
var
  PreviousLevel: TPriorityLevel;
  Violated: Boolean;
begin
  Violated := LedgerOwnerIsRemoved(Owner) and LedgerOwnerIsChecked(Owner);
  PreviousLevel := AcquireSpinLock(LedgerLock);
  AddLedgerEntry(Table, Owner, Word(Kind), Key, Size, UptimeMilliseconds, Text, @Trace[0]);
  if Violated then
    AddViolationLocked(LedgerViolationAfterRemoval, Owner, 0, Kind, Key, Trace);
  ReleaseSpinLock(LedgerLock, PreviousLevel);
  if Violated then
    QueueDeferredCall(WakeCall);
end;

procedure GiveWithTrace(Releaser: LongWord; Kind: LongWord; Key: QWord; constref Trace: array of QWord);
var
  PreviousLevel: TPriorityLevel;
  Taken: TLedgerEntry;
  Outcome: TLedgerRelease;
  Violated: Boolean;
  Related: Boolean;
  HolderNode: PDeviceNode;
  ReleaserNode: PDeviceNode;
begin
  Violated := False;
  PreviousLevel := AcquireSpinLock(LedgerLock);
  Outcome := TakeLedgerEntry(Table, Word(Kind), Key, Releaser, Taken);
  case Outcome of
    LedgerReleasedForeign:
      if LedgerOwnerIsChecked(Releaser) or LedgerOwnerIsChecked(Taken.Owner) then
      begin
        { Nodes are never freed and their parents never change: the
          tree is walked without its lock. }
        HolderNode := FindDeviceNode(Taken.Owner);
        ReleaserNode := FindDeviceNode(Releaser);
        Related := (HolderNode <> nil) and (ReleaserNode <> nil) and
          (NodeIsBelow(HolderNode, ReleaserNode) or NodeIsBelow(ReleaserNode, HolderNode));
        if ClassifyLedgerRelease(Taken.Owner, Releaser, Related) = LedgerVerdictForeignOwner then
        begin
          if LedgerOwnerIsChecked(Releaser) then
            AddViolationLocked(LedgerViolationForeign, Releaser, Taken.Owner, Kind, Key, Trace)
          else
            AddViolationLocked(LedgerViolationForeign, Taken.Owner, Releaser, Kind, Key, Trace);
          Violated := True;
        end;
      end;
    LedgerReleaseUnknown:
      if LedgerOwnerIsChecked(Releaser) and (Table.Dropped = 0) then
      begin
        AddViolationLocked(LedgerViolationUnknown, Releaser, 0, Kind, Key, Trace);
        Violated := True;
      end;
  end;
  ReleaseSpinLock(LedgerLock, PreviousLevel);
  if Violated then
    QueueDeferredCall(WakeCall);
end;

procedure HeapBlockTaken(Block: Pointer; ByteCount: QWord; Owner: LongWord; Frame: QWord);
var
  Trace: array[0..LedgerTraceDepth - 1] of QWord;
begin
  if not Running then
    Exit;
  CaptureTrace(Frame, Trace);
  TakeWithTrace(Owner, DeviceLedgerHeap, QWord(Block), ByteCount, nil, Trace);
end;

procedure HeapBlockGiven(Block: Pointer; Owner: LongWord; Kind: LongWord; Caller: QWord);
var
  Trace: array[0..LedgerTraceDepth - 1] of QWord;
  Index: Integer;
  PreviousLevel: TPriorityLevel;
  Taken: TLedgerEntry;
  Releaser: LongWord;
begin
  if not Running then
    Exit;
  Releaser := CurrentLedgerOwner;
  Trace[0] := Caller;
  for Index := 1 to LedgerTraceDepth - 1 do
    Trace[Index] := 0;
  { The block is an entry of its own kind too (a firmware file): that
    entry goes with it. }
  if Kind <> 0 then
    GiveWithTrace(Releaser, Kind, QWord(Block), Trace);
  if not LedgerOwnerIsChecked(Owner) then
    Exit;
  { The block's owner is checked; a release by another owner is judged
    as any other. }
  if (Releaser = Owner) or (Releaser = LedgerOwnerKernel) then
  begin
    PreviousLevel := AcquireSpinLock(LedgerLock);
    TakeLedgerEntry(Table, DeviceLedgerHeap, QWord(Block), Releaser, Taken);
    ReleaseSpinLock(LedgerLock, PreviousLevel);
    Exit;
  end;
  GiveWithTrace(Releaser, DeviceLedgerHeap, QWord(Block), Trace);
end;

{ Handed to another owner (SetKernelMemoryOwner): the checked heap
  entry moves with it, or is made for a checked new owner. }
procedure HeapBlockMoved(Block: Pointer; ByteCount: QWord; Owner, NewOwner: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Trace: array[0..LedgerTraceDepth - 1] of QWord;
  Index: Integer;
begin
  if not Running then
    Exit;
  for Index := 0 to LedgerTraceDepth - 1 do
    Trace[Index] := 0;
  PreviousLevel := AcquireSpinLock(LedgerLock);
  if not MoveLedgerEntry(Table, DeviceLedgerHeap, QWord(Block), NewOwner) and LedgerOwnerIsChecked(NewOwner) then
    AddLedgerEntry(Table, NewOwner, DeviceLedgerHeap, QWord(Block), ByteCount, UptimeMilliseconds, nil, @Trace[0]);
  ReleaseSpinLock(LedgerLock, PreviousLevel);
end;

{ --- Recording --------------------------------------------------------------- }

procedure InitializeResourceLedger;
var
  Capacity: LongInt;
  Entries: PLedgerEntry;
  Value: QWord;
begin
  InitializeSpinLock(LedgerLock);
  InitializeEvent(WakeEvent, EventKindSynchronization, False);
  InitializeDeferredCall(WakeCall, @WakeLedgerThread, nil);
  ZeroMemory(@CheckList[0], SizeOf(CheckList));
  Checking := GetKernelOptionValue(OptionDriverCheck, @CheckList[0], SizeOf(CheckList)) and (CheckList[0] <> #0);
  PanicOnViolation := KernelOptionIsSet(OptionDriverCheckPanic) or
    (GetKernelOptionNumber(OptionDriverCheckPanic, Value) and (Value <> 0));
  if Checking then
    Capacity := CheckingEntryCount
  else
    Capacity := NormalEntryCount;
  Entries := PLedgerEntry(AllocateZeroedKernelMemory(QWord(Capacity) * SizeOf(TLedgerEntry)));
  if Entries = nil then
    Exit;
  InitializeLedgerTable(Table, Entries, Capacity);
  StartLedgerOwners;
  SetKernelHeapLedgerRoutines(@HeapBlockTaken, @HeapBlockGiven, @HeapBlockMoved);
  Running := True;
end;

function ResourceLedgerIsRunning: Boolean;
begin
  Result := Running;
end;

{ Built with frames (rbp chain): the back trace starts at the caller. }
{$push}
{$stackframes on}
procedure LedgerTake(Kind: LongWord; Key, Size: QWord; Text: PChar);
var
  Trace: array[0..LedgerTraceDepth - 1] of QWord;
begin
  if not Running then
    Exit;
  CaptureTrace(ReadFramePointer, Trace);
  TakeWithTrace(CurrentLedgerOwner, Kind, Key, Size, Text, Trace);
end;

procedure LedgerTakeFor(Owner: LongWord; Kind: LongWord; Key, Size: QWord; Text: PChar);
var
  Trace: array[0..LedgerTraceDepth - 1] of QWord;
begin
  if not Running then
    Exit;
  CaptureTrace(ReadFramePointer, Trace);
  TakeWithTrace(Owner, Kind, Key, Size, Text, Trace);
end;

procedure LedgerGive(Kind: LongWord; Key: QWord);
var
  Trace: array[0..LedgerTraceDepth - 1] of QWord;
begin
  if not Running then
    Exit;
  CaptureTrace(ReadFramePointer, Trace);
  GiveWithTrace(CurrentLedgerOwner, Kind, Key, Trace);
end;
{$pop}

procedure LedgerHandOver(Kind: LongWord; Key: QWord; NewOwner: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  if not Running then
    Exit;
  PreviousLevel := AcquireSpinLock(LedgerLock);
  MoveLedgerEntry(Table, Word(Kind), Key, NewOwner);
  ReleaseSpinLock(LedgerLock, PreviousLevel);
end;

procedure MarkLedgerNodeChecked(Owner: LongWord);
begin
  MarkLedgerOwnerChecked(Owner);
end;

procedure ScheduleRemovalCheck(Owner: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  MarkLedgerOwnerRemoved(Owner);
  if not Running then
    Exit;
  PreviousLevel := AcquireSpinLock(LedgerLock);
  if PendingCount < MaximumPendingChecks then
  begin
    Pending[PendingCount].Owner := Owner;
    Pending[PendingCount].Due := UptimeMilliseconds + RemovalSettleMilliseconds;
    Inc(PendingCount);
  end
  else
    Inc(PendingDropped);
  ReleaseSpinLock(LedgerLock, PreviousLevel);
  SignalEvent(WakeEvent);
end;

procedure CopyLedgerTotals(Owner: LongWord; out Totals: TLedgerTotals);
var
  PreviousLevel: TPriorityLevel;
begin
  if not Running then
  begin
    ZeroMemory(@Totals, SizeOf(Totals));
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(LedgerLock);
  TotalLedgerEntries(Table, Owner, Totals);
  ReleaseSpinLock(LedgerLock, PreviousLevel);
end;

function CopyLedgerEntries(Owner: LongWord; Skip: LongInt; Entries: PLedgerEntry; Capacity: LongInt;
  out More: Boolean): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  Result := 0;
  More := False;
  if not Running then
    Exit;
  PreviousLevel := AcquireSpinLock(LedgerLock);
  Index := FirstLedgerEntryOf(Table, Owner);
  while (Index <> LedgerNoEntry) and (Skip > 0) do
  begin
    Index := NextLedgerEntryOf(Table, Index);
    Dec(Skip);
  end;
  while (Index <> LedgerNoEntry) and (Result < Capacity) do
  begin
    Entries[Result] := Table.Entries[Index];
    Inc(Result);
    Index := NextLedgerEntryOf(Table, Index);
  end;
  More := Index <> LedgerNoEntry;
  ReleaseSpinLock(LedgerLock, PreviousLevel);
end;

function LedgerLeakCountOf(Owner: LongWord): LongWord;
begin
  if Owner > LedgerOwnerLimit then
    Exit(0);
  Result := LeakCounts[Owner];
end;

function LedgerViolationCountOf(Owner: LongWord): LongWord;
begin
  if Owner > LedgerOwnerLimit then
    Exit(0);
  Result := ViolationCounts[Owner];
end;

function LedgerRemovalWasChecked(Owner: LongWord): Boolean;
begin
  Result := (Owner <= LedgerOwnerLimit) and RemovalChecked[Owner];
end;

function LedgerDroppedCount: QWord;
begin
  Result := Table.Dropped;
end;

procedure NoteLedgerLeaks(Owner: LongWord; Count: LongWord);
begin
  if Owner > LedgerOwnerLimit then
    Exit;
  LeakCounts[Owner] := Count;
  RemovalChecked[Owner] := True;
end;

{ --- The ledger's thread ----------------------------------------------------- }

{ The first due check's owner (0 if none is due) and, in Wait, how long
  until the next. }
function TakeDueCheck(out Wait: QWord): LongWord;
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Now: QWord;
begin
  Result := 0;
  Wait := InfiniteTimeout;
  Now := UptimeMilliseconds;
  PreviousLevel := AcquireSpinLock(LedgerLock);
  for Index := 0 to PendingCount - 1 do
    if Pending[Index].Due <= Now then
    begin
      Result := Pending[Index].Owner;
      Pending[Index] := Pending[PendingCount - 1];
      Dec(PendingCount);
      Break;
    end
    else if Pending[Index].Due - Now < Wait then
      Wait := Pending[Index].Due - Now;
  ReleaseSpinLock(LedgerLock, PreviousLevel);
end;

function TakeViolation(out Violation: TLedgerViolation): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  PreviousLevel := AcquireSpinLock(LedgerLock);
  Result := ViolationCount > 0;
  if Result then
  begin
    Violation := Violations[0];
    for Index := 1 to ViolationCount - 1 do
      Violations[Index - 1] := Violations[Index];
    Dec(ViolationCount);
  end;
  ReleaseSpinLock(LedgerLock, PreviousLevel);
end;

procedure ReportLateUses;
var
  Owner: LongInt;
  Where: QWord;
  Count: LongInt;
  Violation: TLedgerViolation;
begin
  for Owner := 1 to DeviceNodeCount do
  begin
    if not LedgerOwnerIsRemoved(LongWord(Owner)) then
      Continue;
    Count := TakeLateLedgerUses(LongWord(Owner), Where);
    if Count = 0 then
      Continue;
    ZeroMemory(@Violation, SizeOf(Violation));
    Violation.What := LedgerViolationLateUse;
    Violation.Owner := LongWord(Owner);
    Violation.Count := Count;
    Violation.Trace[0] := Where;
    Inc(ViolationCounts[Owner], LongWord(Count));
    ReportLedgerViolation(Violation, PanicOnViolation);
  end;
end;

procedure RunLedgerThread(Context: Pointer);
var
  Wait: QWord;
  Owner: LongWord;
  Violation: TLedgerViolation;
  LastLateGeneration: Int64;
begin
  LastLateGeneration := 0;
  repeat
    repeat
      Owner := TakeDueCheck(Wait);
      if Owner <> 0 then
        CheckRemovedOwner(Owner);
    until Owner = 0;
    while TakeViolation(Violation) do
      ReportLedgerViolation(Violation, PanicOnViolation);
    if LateLedgerUseGeneration <> LastLateGeneration then
    begin
      LastLateGeneration := LateLedgerUseGeneration;
      ReportLateUses;
    end;
    if Checking and (Wait > LateUsePollMilliseconds) then
      Wait := LateUsePollMilliseconds;
    WaitForEventWithOptions(WakeEvent, Wait, False);
  until False;
end;

procedure StartResourceLedgerThread;
var
  Previous: LongWord;
begin
  if not Running or ThreadStarted then
    Exit;
  ThreadStarted := True;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  CreateSystemThread(@RunLedgerThread, nil, LedgerThreadPriority, 'Ledger', False);
  LeaveLedgerOwner(Previous);
end;

end.
