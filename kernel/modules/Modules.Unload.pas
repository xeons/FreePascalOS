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
  Unloading and swapping driver modules (migration phase 7,
  docs/architecture/driver-framework-recovery.md, "As built (phase 7)").

  Unload, in Linux's delete_module order (kernel/module/main.c): the
  copy must be live and used by no other module (a library others link
  against: EWOULDBLOCK) and hold no references (try_stop_module), then
  the design's refusals: the system volume's driver is never unloaded
  (a reload holds its requests instead), nor one whose devices' drivers
  cannot stop. Then its drivers retire (they take no new device), each
  device they drive is unbound (device_release_driver: its dependents
  stop first, its class devices fail) and left without a driver until a
  module with a driver for it is loaded again, the drivers leave the
  list, the copy goes (MODULE_STATE_GOING), its units' finalization
  runs (mod->exit), and before its memory is freed:
  - the grace period (Modules.GracePeriod: synchronize_rcu in
    free_module): every processor ran this thread once, so no interrupt
    handler, deferred call, timer or lock-free reader still runs in it;
  - no thread's stack holds an address inside it (a thread asleep or
    preempted in its code would return into freed memory);
  - nothing outside it points into it (Modules.References: a routine
    pointer it left registered, an object of its heap still linked).
  A copy that fails one is kept: its memory stays, never reused, the
  reason reported, and the reaper looks at it again later. Otherwise
  its heap arena is given back (the blocks it left allocated reported
  as leaks, and freed), then its block, thunks and tables, after
  another grace period for the back trace readers.

  Reload (the design's hot swap): a new copy of the module (its file
  read again, or the bytes the old copy was loaded from, or for a
  rollback the copy it replaced) is loaded beside the old one, whose
  drivers retire (the new copy's drivers of the same names take their
  place in the list). Each device moves: it stops with its class
  devices held (disk requests wait at their gate, network frames stay
  queued, sound streams wait), its new driver starts, and what was held
  goes on. If one device does not start on the new copy, it starts on
  the old one again, every device moved goes back, and the new copy is
  unloaded: rolled back. Once every device moved, the old copy is
  unloaded and its bytes kept as the previous copy (drivers rollback
  brings it back).

  Recovery (Io.DeviceRecovery): a failure that may have damaged a
  driver's data reloads its module from the bytes it was loaded from
  (a fresh copy), the failed device moving with the ladder's reset. A
  call into a driver that never returned does the same without calling
  that device's driver again: the old copy is then kept loaded (hung)
  while the call can still return, and freed by the reaper once no
  thread is inside it any more.

  One change at a time (ChangeLock), and never while the system's
  devices sleep: a change waits for their resume (Io.DeviceSleep's
  lock_system_sleep).
}
unit Modules.Unload;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{ After the module loader and the device manager: the recovery ladder's
  fresh copies. }
procedure InitializeModuleUnload;
{ ControlDevicesModuleAction and /dev/modules' unload, reload, rollback
  and cycle. Administrator: whether anything may be done (a dry run is
  anyone's). An Error* code; the outcome and why in Action. Passive
  level, from a thread that holds no device manager lock. }
function RunModuleAction(var Action: TAbiModuleAction; Administrator: Boolean): LongInt;
{ ControlDevicesListModules. }
procedure ListModuleCopies(var List: TAbiModuleList);
{ Whether a previous copy of Name is kept (for a rollback). }
function HasPreviousModuleCopy(Name: PChar): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Memory.PhysicalPages,
  Memory.CommitCharge,
  Kernel.Mutex,
  Kernel.Scheduler,
  Io.TextBuffers,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.DeviceStopping,
  Io.DeviceEvents,
  Io.DeviceSleep,
  Io.DeviceRecovery,
  Io.RecoveryPolicy,
  Processes.Thread,
  Modules.Lifetime,
  Modules.Loader,
  Modules.GracePeriod,
  Modules.References,
  Modules.Requests,
  Debug.KernelSymbols,
  Debug.Output;

const
  MaximumModuleNodes = 64;
  MaximumPrevious = 32;
  LargeRangeCapacity = 256;
  ReaperIntervalMilliseconds = 5000;
  ReaperPriority = 8;
  KeptLookLimit = 12;

type
  TPreviousCopy = record
    Name: array[0..ModuleNameLength - 1] of Char;
    Image: PByte;
    Size: QWord;
    Copy: LongWord;
  end;

  { What one change found and did (a TAbiModuleAction's results). }
  PNodeList = ^TNodeList;
  TNodeList = record
    Nodes: array[0..MaximumModuleNodes - 1] of PDeviceNode;
    Old: array[0..MaximumModuleNodes - 1] of PDriverDescription;
    New: array[0..MaximumModuleNodes - 1] of PDriverDescription;
    Moved: array[0..MaximumModuleNodes - 1] of Boolean;
    Count: LongInt;
  end;

var
  ChangeLock: TMutex;
  { The reaper is looking at kept copies (under the change lock). }
  Reaping: Boolean;
  Ready: Boolean;
  Previous: array[0..MaximumPrevious - 1] of TPreviousCopy;
  UnloadedCount: LongWord;
  ReaperStarted: Boolean;
  KeptLooks: array[0..MaximumLoadedModules - 1] of LongInt;

procedure Say(Name: PChar; Text: PChar; More: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite(Name);
  DebugWrite(': ');
  DebugWrite(Text);
  if More <> nil then
    DebugWrite(More);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SetReason(var Action: TAbiModuleAction; Text: PChar);
begin
  CopyText(@Action.Reason[0], Text, SizeOf(Action.Reason));
end;

procedure AppendReason(var Action: TAbiModuleAction; Text: PChar);
begin
  AppendText(@Action.Reason[0], SizeOf(Action.Reason), Text);
end;

{ The pages the kernel holds: its own (heap, tables) and the module
  area's (general pages). }
function HeldPages: QWord;
var
  Counts: TPageUsageCounts;
begin
  GetPageUsageCounts(Counts);
  Result := KernelHeldPages + Counts[PageUsageGeneral];
end;

{ --- Previous copies (rollback) ---------------------------------------- }

function FindPrevious(Name: PChar): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumPrevious - 1 do
    if (Previous[Index].Image <> nil) and TextIsEqual(@Previous[Index].Name[0], Name) then
      Exit(Index);
  Result := -1;
end;

function HasPreviousModuleCopy(Name: PChar): Boolean;
begin
  Result := FindPrevious(Name) >= 0;
end;

{ The bytes of the copy in Slot become Name's previous copy (the one it
  replaced before is let go). }
procedure KeepPrevious(Slot: LongInt; Name: PChar; Copy: LongWord);
var
  Index: LongInt;
  Image: PByte;
  Size: QWord;
  Saved: PByte;
begin
  Image := ModuleImageOf(Slot, Size);
  if Image = nil then
    Exit;
  Saved := PByte(AllocateKernelMemory(Size));
  if Saved = nil then
    Exit;
  CopyMemory(Saved, Image, Size);
  Index := FindPrevious(Name);
  if Index < 0 then
    for Index := 0 to MaximumPrevious - 1 do
      if Previous[Index].Image = nil then
        Break;
  if (Index < 0) or (Index >= MaximumPrevious) then
  begin
    FreeKernelMemory(Saved);
    Exit;
  end;
  if Previous[Index].Image <> nil then
    FreeKernelMemory(Previous[Index].Image);
  CopyText(@Previous[Index].Name[0], Name, SizeOf(Previous[Index].Name));
  Previous[Index].Image := Saved;
  Previous[Index].Size := Size;
  Previous[Index].Copy := Copy;
end;

{ A copy of Name's previous bytes (the caller frees it), nil if none. }
function TakePreviousImage(Name: PChar; out Size: QWord): PByte;
var
  Index: LongInt;
begin
  Result := nil;
  Size := 0;
  Index := FindPrevious(Name);
  if Index < 0 then
    Exit;
  Result := PByte(AllocateKernelMemory(Previous[Index].Size));
  if Result = nil then
    Exit;
  CopyMemory(Result, Previous[Index].Image, Previous[Index].Size);
  Size := Previous[Index].Size;
end;

{ A copy of the bytes the copy in Slot was loaded from (the caller frees
  it), nil if none. }
function CopyOfImage(Slot: LongInt; out Size: QWord): PByte;
var
  Image: PByte;
begin
  Result := nil;
  Image := ModuleImageOf(Slot, Size);
  if Image = nil then
    Exit;
  Result := PByte(AllocateKernelMemory(Size));
  if Result <> nil then
    CopyMemory(Result, Image, Size);
end;

{ --- Freeing a copy ------------------------------------------------------ }

procedure StartReaper; forward;

procedure WaitForGrace;
begin
  WaitForModuleGracePeriod;
end;

{ Kept (memory never reused): why, said and noted. }
procedure KeepCopy(Slot: LongInt; Name: PChar; Note: PChar; var Action: TAbiModuleAction);
begin
  SetModuleCopyState(Slot, ModuleCopyKept, Note);
  { The reaper's looks again say nothing until the copy goes. }
  if not Reaping then
  begin
    if (Slot >= 0) and (Slot < MaximumLoadedModules) then
      KeptLooks[Slot] := 0;
    Say(Name, 'unloaded, but its memory is kept: ', Note);
  end;
  Action.Outcome := ModuleOutcomeKept;
  SetReason(Action, 'its memory is kept: ');
  AppendReason(Action, Note);
  StartReaper;
end;

{ Says what the scans found into Note. }
procedure DescribeStackHit(constref Scan: TStackScan; Note: PChar; Capacity: PtrUInt);
begin
  if Scan.Found then
  begin
    CopyText(Note, 'thread ', Capacity);
    AppendDecimalText(Note, Capacity, Scan.ThreadId);
    if Scan.ThreadName[0] <> #0 then
    begin
      AppendText(Note, Capacity, ' (');
      AppendText(Note, Capacity, @Scan.ThreadName[0]);
      AppendText(Note, Capacity, ')');
    end;
    AppendText(Note, Capacity, ' is inside it (');
    AppendText(Note, Capacity, ModuleReferenceKindName(Scan.Kind));
    AppendText(Note, Capacity, ' at 0x');
    AppendHexText(Note, Capacity, Scan.Value, 16);
    AppendText(Note, Capacity, ')');
  end
  else
  begin
    CopyText(Note, 'thread ', Capacity);
    AppendDecimalText(Note, Capacity, Scan.RunningThreadId);
    AppendText(Note, Capacity, ' kept running: its stack could not be read');
  end;
end;

procedure DescribeReference(constref Scan: TReferenceScan; Note: PChar; Capacity: PtrUInt);
begin
  CopyText(Note, ModuleReferenceKindName(Scan.Kind), Capacity);
  case Scan.Where of
    ReferenceInKernelData: AppendText(Note, Capacity, ' named in the kernel''s data at ');
    ReferenceInKernelHeap:
      begin
        AppendText(Note, Capacity, ' named in a heap block of ');
        AppendDecimalText(Note, Capacity, Scan.Bytes);
        AppendText(Note, Capacity, ' bytes at ');
        AppendHexText(Note, Capacity, Scan.BlockStart, 16);
        AppendText(Note, Capacity, '+');
        AppendDecimalText(Note, Capacity, Scan.At - Scan.BlockStart);
        AppendText(Note, Capacity, ': 0x');
        AppendHexText(Note, Capacity, Scan.Value, 16);
        Exit;
      end;
  else
    AppendText(Note, Capacity, ' named by another module at ');
  end;
  AppendHexText(Note, Capacity, Scan.At, 16);
  AppendText(Note, Capacity, ': 0x');
  AppendHexText(Note, Capacity, Scan.Value, 16);
end;

{ Where on the thread's stack the value the stack scan found is, and
  in which routine's frame (the log's). }
procedure ReportStackHit(Name: PChar; constref Scan: TStackScan);
begin
  if not Scan.Found then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite(Name);
  DebugWrite(': the value is ');
  DebugWriteKernelSymbol(Scan.Value);
  if Scan.At = 0 then
    DebugWriteLine(', a return of its calls through the protection key thunks')
  else
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Scan.BelowTop);
    DebugWrite(' bytes below its stack''s top, in the frame of ');
    DebugWriteKernelSymbol(Scan.FrameOwner);
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

{ Every value the scan found, in the log (what kept the copy). }
procedure ReportReferences(Name: PChar; constref Scan: TReferenceScan);
var
  Index: LongInt;
  Info: TLoadedModuleInfo;
  Known: Boolean;
begin
  for Index := 0 to Scan.HitCount - 1 do
  begin
    { The owner's name read first: no lock is taken with the message open. }
    if Scan.Hits[Index].Where = ReferenceInKernelHeap then
      Known := (Scan.Hits[Index].Arena > 0) and GetLoadedModule(Scan.Hits[Index].Arena - 1, Info)
    else
      Known := (Scan.Hits[Index].Where = ReferenceInModule) and GetLoadedModule(Scan.Hits[Index].Arena, Info);
    DebugBeginMessage;
    DebugWriteTag('modules');
    DebugWrite(Name);
    DebugWrite(': kept by 0x');
    DebugWriteHex(Scan.Hits[Index].Value, 16);
    DebugWrite(' (');
    DebugWrite(ModuleReferenceKindName(Scan.Hits[Index].Kind));
    DebugWrite(') at 0x');
    DebugWriteHex(Scan.Hits[Index].At, 16);
    case Scan.Hits[Index].Where of
      ReferenceInKernelData: DebugWrite(' in the kernel''s data');
      ReferenceInKernelHeap:
        begin
          DebugWrite(', +');
          DebugWriteDecimal(Scan.Hits[Index].At - Scan.Hits[Index].BlockStart);
          DebugWrite(' in a heap block of ');
          DebugWriteDecimal(Scan.Hits[Index].Bytes);
          DebugWrite(' bytes');
          if Known then
          begin
            DebugWrite(' (');
            DebugWrite(@Info.Name[0]);
            DebugWrite('''s heap)');
          end;
        end;
    else
      begin
        DebugWrite(' in the data of ');
        if Known then
          DebugWrite(@Info.Name[0])
        else
          DebugWrite('another module');
      end;
    end;
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

{ The copy in Slot is going (its drivers gone, its finalization run):
  freed if nothing is inside it or points into it, else kept. True if
  freed. }
function TryFreeCopy(Slot: LongInt; Name: PChar; var Action: TAbiModuleAction): Boolean;
var
  Ranges: TModuleRanges;
  LargeFirst: PQWord;
  LargeLimit: PQWord;
  Stacks: TStackScan;
  References: TReferenceScan;
  Release: TKernelHeapArenaRelease;
  Note: array[0..159] of Char;
  Number: array[0..31] of Char;
begin
  Result := False;
  LargeFirst := PQWord(AllocateKernelMemory(SizeOf(QWord) * LargeRangeCapacity));
  LargeLimit := PQWord(AllocateKernelMemory(SizeOf(QWord) * LargeRangeCapacity));
  if (LargeFirst = nil) or (LargeLimit = nil) or
     not GetModuleRanges(Slot, Ranges, LargeFirst, LargeLimit, LargeRangeCapacity) then
  begin
    if LargeFirst <> nil then
      FreeKernelMemory(LargeFirst);
    if LargeLimit <> nil then
      FreeKernelMemory(LargeLimit);
    KeepCopy(Slot, Name, 'out of memory for its checks', Action);
    Exit;
  end;
  WaitForModuleGracePeriod;
  if not ScanStacksForModule(Ranges, Stacks) then
  begin
    DescribeStackHit(Stacks, @Note[0], SizeOf(Note));
    if not Reaping then
      ReportStackHit(Name, Stacks);
    FreeKernelMemory(LargeFirst);
    FreeKernelMemory(LargeLimit);
    KeepCopy(Slot, Name, @Note[0], Action);
    Exit;
  end;
  if not ScanReferencesToModule(Slot, Ranges, References) then
  begin
    DescribeReference(References, @Note[0], SizeOf(Note));
    if not Reaping then
      ReportReferences(Name, References);
    FreeKernelMemory(LargeFirst);
    FreeKernelMemory(LargeLimit);
    KeepCopy(Slot, Name, @Note[0], Action);
    Exit;
  end;
  FreeKernelMemory(LargeFirst);
  FreeKernelMemory(LargeLimit);
  { Nothing points into it: its heap goes, what it left allocated
    reported. }
  if Slot + 1 <= KernelHeapArenaLimit then
  begin
    ReleaseKernelHeapArena(Slot + 1, Release);
    if Release.Blocks > 0 then
    begin
      Inc(Action.LeakedBlocks, LongWord(Release.Blocks));
      Inc(Action.LeakedBytes, Release.Bytes);
      Note[0] := #0;
      AppendDecimalText(@Note[0], SizeOf(Note), Release.Blocks);
      AppendText(@Note[0], SizeOf(Note), ' heap blocks (');
      AppendDecimalText(@Note[0], SizeOf(Note), Release.Bytes);
      AppendText(@Note[0], SizeOf(Note), ' bytes) it did not free: freed with its heap');
      Say(Name, 'leaked ', @Note[0]);
      if Release.NodeBlocks > 0 then
      begin
        Number[0] := #0;
        AppendDecimalText(@Number[0], SizeOf(Number), Release.NodeBlocks);
        Say(Name, 'of them taken for a device and not given back by its driver: ', @Number[0]);
      end;
    end;
    if Release.Untracked > 0 then
      Say(Name, 'some large blocks of its heap were not tracked: left allocated', nil);
  end;
  FreeModuleCopy(Slot, @WaitForGrace);
  Inc(UnloadedCount);
  Result := True;
end;

{ The copy in Slot, its drivers gone: going, its finalization run (not
  for a copy a call may still run in: then only once it is clean), then
  freed or kept. }
function FinishUnload(Slot: LongInt; Name: PChar; Finalize: Boolean; var Action: TAbiModuleAction): Boolean;
var
  Copy: LongWord;
  Info: TLoadedModuleInfo;
  Text: array[0..63] of Char;
begin
  Copy := 0;
  if GetLoadedModule(Slot, Info) then
    Copy := Info.Copy;
  if not SetModuleCopyState(Slot, ModuleCopyGoing, nil) then
  begin
    SetReason(Action, 'it could not go (its state)');
    Action.Outcome := ModuleOutcomeFailed;
    Exit(False);
  end;
  if Finalize then
    RunModuleFinalization(Slot);
  Result := TryFreeCopy(Slot, Name, Action);
  CopyText(@Text[0], 'copy ', SizeOf(Text));
  AppendDecimalText(@Text[0], SizeOf(Text), Copy);
  if Result then
  begin
    AppendText(@Text[0], SizeOf(Text), ' unloaded');
    Say(Name, @Text[0], nil);
  end
  else
    AppendText(@Text[0], SizeOf(Text), ' unloaded, its memory kept');
  NoteModuleUnloaded(Name);
  PostDeviceEvent(nil, DeviceEventDriverUnloaded, Name, @Text[0]);
end;

{ --- The decision --------------------------------------------------------- }

{ A heap block is not cleared when freed: the list's driver pointers go
  first, or the reference scan would find them in the next block's
  owner. }
procedure FreeNodeList(List: PNodeList);
begin
  ZeroMemory(List, SizeOf(TNodeList));
  FreeKernelMemory(List);
end;

procedure GatherNodes(Slot: LongInt; out List: TNodeList);
var
  Index: LongInt;
begin
  ZeroMemory(@List, SizeOf(List));
  List.Count := FindModuleNodes(Slot + 1, @List.Nodes[0], MaximumModuleNodes);
  if List.Count > MaximumModuleNodes then
    List.Count := MaximumModuleNodes;
  for Index := 0 to List.Count - 1 do
    List.Old[Index] := List.Nodes[Index]^.Driver;
end;

{ Whether Change may run on the copy in Slot (-1: none). }
function Decide(Change: TModuleChange; Name: PChar; Slot: LongInt; constref List: TNodeList;
  var Action: TAbiModuleAction): TModuleChangeDecision;
var
  Facts: TModuleChangeFacts;
  Info: TLoadedModuleInfo;
  FirstUser: array[0..ModuleNameLength - 1] of Char;
  Disk: array[0..63] of Char;
  Index: LongInt;
  Node: PDeviceNode;
begin
  ZeroMemory(@Facts, SizeOf(Facts));
  Facts.Change := Change;
  Facts.Name := Name;
  Facts.Loaded := (Slot >= 0) and GetLoadedModule(Slot, Info);
  if Facts.Loaded then
  begin
    Facts.State := Info.State;
    Facts.References := Info.References;
    Facts.Users := ModuleUserCount(Slot, @FirstUser[0], SizeOf(FirstUser));
    Facts.FirstUser := @FirstUser[0];
    Facts.SwapRunning := FindModuleCopyInState(Name, ModuleCopyReplacing) >= 0;
    { Linux's init without exit: entries that registered no driver of
      the device manager's (hooks, handlers, threads) have no undo. }
    Facts.NoExit := (Info.DriverCount = 0) and ModuleHasEntries(Slot);
  end;
  Facts.Sleeping := SystemSleepRunning;
  Facts.HasPrevious := HasPreviousModuleCopy(Name);
  Disk[0] := #0;
  Facts.SystemVolumeDisk := @Disk[0];
  for Index := 0 to List.Count - 1 do
  begin
    Node := List.Nodes[Index];
    if not Facts.SystemVolume and NodePlanHoldsSystemVolume(Node, @Disk[0], SizeOf(Disk)) then
      Facts.SystemVolume := True;
    if (Node^.State = DeviceStateStarted) and not NodeCanStop(Node) then
    begin
      if Facts.Unstoppable = 0 then
      begin
        Facts.FirstUnstoppable := @Node^.Location[0];
        Facts.UnstoppableReason := NodeStopRefusal(Node);
      end;
      Inc(Facts.Unstoppable);
    end;
  end;
  Result := DecideModuleChange(Facts, @Action.Reason[0], SizeOf(Action.Reason));
  if Result = ModuleChangeNotLoaded then
    Action.Outcome := ModuleOutcomeNotLoaded
  else if Result = ModuleChangeRefused then
    Action.Outcome := ModuleOutcomeRefused;
end;

{ --- Unload ------------------------------------------------------------------ }

{ The copy in Slot still drives a device (or a call into it may still
  return): it is not finalized or freed now. Hung, which the reaper frees
  once no device is bound to it and no thread is inside it. }
procedure LeaveCopyToReaper(Slot: LongInt; Name: PChar; Note: PChar);
begin
  SetModuleCopyState(Slot, ModuleCopyHung, Note);
  Say(Name, 'the copy is kept: ', Note);
  StartReaper;
end;

{ A call into Node's driver may still run: a stop that did not return in
  time (the node failed with it, before its recovery), or one the
  recovery gave up on (held, DEVICE-DISABLED/DRIVER-HUNG). The copy's
  finalization must not run under that call, nor its memory go. }
function CallMayStillRun(Node: PDeviceNode): Boolean;
begin
  Result := (Node^.HeldStatus = DeviceStatusDriverHung) or
    ((Node^.State = DeviceStateFailed) and (Node^.StatusCode = DeviceStatusStopTimedOut));
end;

function AnyCallMayStillRun(constref List: TNodeList; Skip: PDeviceNode): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to List.Count - 1 do
    if (List.Nodes[Index] <> Skip) and CallMayStillRun(List.Nodes[Index]) then
      Exit(True);
  Result := False;
end;

{ Nodes released before a failure get their driver back. }
procedure RebindReleased(constref List: TNodeList; Count: LongInt);
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if List.Nodes[Index]^.State = DeviceStateNoDriver then
      OfferNodeToNewDrivers(List.Nodes[Index]);
  BindDevices;
end;

function UnloadLocked(Name: PChar; var Action: TAbiModuleAction; DryRun: Boolean): LongInt;
var
  Slot: LongInt;
  List: PNodeList;
  Index: LongInt;
  Info: TLoadedModuleInfo;
  Why: array[0..DeviceStatusTextLength - 1] of Char;
  HungCall: Boolean;
begin
  Result := ErrorNone;
  Slot := FindModuleCopyInState(Name, ModuleCopyLive);
  List := PNodeList(AllocateKernelMemory(SizeOf(TNodeList)));
  if List = nil then
    Exit(ErrorOutOfMemory);
  GatherNodes(Slot, List^);
  if Decide(ModuleChangeUnload, Name, Slot, List^, Action) <> ModuleChangeAllowed then
  begin
    FreeNodeList(List);
    Exit;
  end;
  if DryRun then
  begin
    Action.Outcome := ModuleOutcomeDone;
    SetReason(Action, 'it may be unloaded');
    FreeNodeList(List);
    Exit;
  end;
  if GetLoadedModule(Slot, Info) then
    Action.OldCopy := Info.Copy;
  HungCall := AnyCallMayStillRun(List^, nil);
  Say(Name, 'unloading', nil);
  SetModuleDriversRetiring(Slot + 1, True);
  for Index := 0 to List^.Count - 1 do
  begin
    if ReleaseNodeForUnload(List^.Nodes[Index], @Why[0], SizeOf(Why)) then
    begin
      Inc(Action.Nodes);
      Continue;
    end;
    { A device could not be let go: the ones let go get their driver
      back, nothing is unloaded. }
    SetModuleDriversRetiring(Slot + 1, False);
    RebindReleased(List^, Index);
    Action.Outcome := ModuleOutcomeFailed;
    SetReason(Action, @List^.Nodes[Index]^.Location[0]);
    AppendReason(Action, ': ');
    AppendReason(Action, @Why[0]);
    Say(Name, 'not unloaded: ', @Action.Reason[0]);
    FreeNodeList(List);
    Exit;
  end;
  if UnregisterModuleDrivers(Slot + 1) > 0 then
  begin
    { A device bound meanwhile (its driver was chosen for it): the ones
      let go get their driver back, as when one cannot be let go. }
    SetModuleDriversRetiring(Slot + 1, False);
    RebindReleased(List^, List^.Count);
    FreeNodeList(List);
    Action.Outcome := ModuleOutcomeFailed;
    SetReason(Action, 'a device took one of its drivers meanwhile: unload it again');
    Exit;
  end;
  FreeNodeList(List);
  if HungCall then
  begin
    { Its devices and drivers are gone, but a call into it never
      returned: not finalized or freed under that call (the reaper does
      both once no thread is inside it). }
    LeaveCopyToReaper(Slot, Name, 'a call into it never returned');
    NoteModuleUnloaded(Name);
    PostDeviceEvent(nil, DeviceEventDriverUnloaded, Name, 'unloaded, its memory kept');
    Action.Outcome := ModuleOutcomeKept;
    SetReason(Action, 'its memory is kept: a call into it never returned');
    Exit;
  end;
  Action.Outcome := ModuleOutcomeDone;
  if FinishUnload(Slot, Name, True, Action) then
    SetReason(Action, 'unloaded');
end;

{ --- Reload ------------------------------------------------------------------ }

{ Every node moved to the new copy goes back to the old one. }
procedure MoveBack(var List: TNodeList; Name: PChar);
var
  Index: LongInt;
  Why: array[0..DeviceStatusTextLength - 1] of Char;
begin
  for Index := 0 to List.Count - 1 do
    if List.Moved[Index] then
    begin
      { Moved back with its supplier (bound again by its driver: a
        claimed USB interface). }
      if List.Nodes[Index]^.Driver = List.Old[Index] then
      begin
        List.Moved[Index] := False;
        Continue;
      end;
      if SwapNodeDriver(List.Nodes[Index], List.Old[Index], List.New[Index], nil, nil, @Why[0], SizeOf(Why)) <>
         NodeSwapped then
        Say(Name, 'a device did not go back to the old copy: ', @Why[0]);
      List.Moved[Index] := False;
    end;
end;

{ The new copy in Slot (no device on it) goes. }
procedure DropNewCopy(Slot: LongInt; Name: PChar; var Action: TAbiModuleAction);
var
  Kept: TAbiModuleAction;
  List: TNodeList;
  Index: LongInt;
  Why: array[0..DeviceStatusTextLength - 1] of Char;
begin
  Kept := Action;
  SetModuleDriversRetiring(Slot + 1, True);
  { A device that took one of its drivers by itself (offered while it
    registered). }
  GatherNodes(Slot, List);
  for Index := 0 to List.Count - 1 do
    ReleaseNodeForUnload(List.Nodes[Index], @Why[0], SizeOf(Why));
  ZeroMemory(@List, SizeOf(List));
  if UnregisterModuleDrivers(Slot + 1) > 0 then
  begin
    { A device it could not let go still runs on it: its finalization
      may not run under it. Kept, freed by the reaper once nothing is
      bound to it. }
    LeaveCopyToReaper(Slot, Name, 'a device of it could not be let go');
    Exit;
  end;
  FinishUnload(Slot, Name, True, Kept);
  Action.LeakedBlocks := Kept.LeakedBlocks;
  Action.LeakedBytes := Kept.LeakedBytes;
end;

{ The live copy in Old is replaced by one loaded from Image (Size bytes,
  freed here). Reset (with Context) runs for Target's move, Hung: Target's
  driver is not called (a call into it never returned). }
function ReplaceCopy(Old: LongInt; Name: PChar; Image: PByte; Size: QWord; Target: PDeviceNode; Hung: Boolean;
  Reset: TRecoveryResetRoutine; Context: Pointer; KeepAsPrevious: Boolean; var Action: TAbiModuleAction): LongInt;
var
  New: LongInt;
  Status: TModuleLoadStatus;
  List: PNodeList;
  Index: LongInt;
  Outcome: TNodeSwapOutcome;
  Why: array[0..DeviceStatusTextLength - 1] of Char;
  Info: TLoadedModuleInfo;
  Failed: LongInt;
  OldCopy: LongWord;
  TargetFailed: Boolean;
  StillBound: Boolean;
  OldHungCall: Boolean;
begin
  Result := ErrorNone;
  List := PNodeList(AllocateKernelMemory(SizeOf(TNodeList)));
  if List = nil then
  begin
    FreeKernelMemory(Image);
    Exit(ErrorOutOfMemory);
  end;
  GetLoadedModule(Old, Info);
  OldCopy := Info.Copy;
  Action.OldCopy := OldCopy;
  { Its drivers retire: the new copy's take their names. }
  SetModuleDriversRetiring(Old + 1, True);
  SetModuleCopyState(Old, ModuleCopyReplacing, nil);
  Status := LoadModuleCopy(Name, Image, Size, [ModuleLoadBesideReplacing], New);
  FreeKernelMemory(Image);
  if Status <> ModuleLoaded then
  begin
    SetModuleCopyState(Old, ModuleCopyLive, nil);
    SetModuleDriversRetiring(Old + 1, False);
    Action.Outcome := ModuleOutcomeRefused;
    SetReason(Action, 'the new copy did not load: ');
    AppendReason(Action, ModuleLoadStatusText(Status));
    FreeNodeList(List);
    Exit;
  end;
  GetLoadedModule(New, Info);
  Action.NewCopy := Info.Copy;
  GatherNodes(Old, List^);
  { A device of the old copy whose call never returned (not the one a
    recovery moves, Hung says that): the old copy is kept as a hung one. }
  OldHungCall := AnyCallMayStillRun(List^, Target);
  Failed := -1;
  TargetFailed := False;
  for Index := 0 to List^.Count - 1 do
  begin
    List^.New[Index] := FindModuleDriver(New + 1, List^.Old[Index]^.Name);
    if List^.New[Index] = nil then
    begin
      CopyText(@Why[0], 'the new copy has no driver ', SizeOf(Why));
      AppendText(@Why[0], SizeOf(Why), List^.Old[Index]^.Name);
      Failed := Index;
      { A recovery's other devices go on moving (no rollback): this one
        stays on the old copy, which is kept for it. }
      if Target <> nil then
        Continue;
      Break;
    end;
    if List^.Nodes[Index] = Target then
    begin
      { The failed device (its recovery): its reset between, and for a
        driver that did not return no call into the old copy. }
      if Hung and (Target^.State = DeviceStateStarted) then
        MarkDeviceNodeFailed(Target, 'a call into its driver never returned');
      Outcome := SwapNodeDriver(Target, List^.New[Index], List^.Old[Index], Reset, Context, @Why[0], SizeOf(Why));
      if Outcome = NodeSwapped then
      begin
        List^.Moved[Index] := True;
        Inc(Action.Nodes);
      end
      else
      begin
        { A recovery goes on: the device stays failed on no copy (the
          ladder's next attempt), the others move. }
        TargetFailed := True;
        CopyText(@Action.Reason[0], @Why[0], SizeOf(Action.Reason));
      end;
      Continue;
    end;
    { Moved already with its supplier, whose new driver bound it again
      (a USB interface the driver of another claims). }
    if (List^.Nodes[Index]^.Driver = List^.New[Index]) and (List^.Nodes[Index]^.State = DeviceStateStarted) then
    begin
      List^.Moved[Index] := True;
      Inc(Action.Nodes);
      Continue;
    end;
    Outcome := SwapNodeDriver(List^.Nodes[Index], List^.New[Index], List^.Old[Index], nil, nil, @Why[0], SizeOf(Why));
    if Outcome = NodeSwapped then
    begin
      List^.Moved[Index] := True;
      Inc(Action.Nodes);
      Continue;
    end;
    if (Outcome = NodeSwapRefused) and (List^.Nodes[Index]^.State <> DeviceStateStarted) and
       (List^.Nodes[Index]^.State <> DeviceStateFailed) then
      { Not running (held, disabled): it stays without the old driver. }
      Continue;
    Failed := Index;
    if Target <> nil then
    begin
      Say(Name, 'a device did not move to the fresh copy: ', @Why[0]);
      Continue;
    end;
    Break;
  end;
  if (Failed >= 0) and (Target = nil) then
  begin
    { Rolled back: every device on the old copy again, the new one goes. }
    Say(Name, 'the new copy did not take every device: rolled back (', @Why[0]);
    MoveBack(List^, Name);
    SetModuleCopyState(Old, ModuleCopyLive, nil);
    SetModuleDriversRetiring(Old + 1, False);
    Action.Outcome := ModuleOutcomeRolledBack;
    SetReason(Action, @List^.Nodes[Failed]^.Location[0]);
    { The list names the new copy's drivers: gone before its scan. }
    FreeNodeList(List);
    DropNewCopy(New, Name, Action);
    { The device that failed went back by itself (SwapNodeDriver), or is
      failed for its recovery. }
    BindDevices;
    AppendReason(Action, ': ');
    AppendReason(Action, @Why[0]);
    Exit;
  end;
  FreeNodeList(List);
  { Every device moved (a recovery's failed one may not have): the old
    copy goes. }
  if KeepAsPrevious then
    KeepPrevious(Old, Name, OldCopy);
  { A device a recovery's swap did not move is still bound to the old
    copy (its drivers stay registered): finalizing or freeing the copy
    would pull it from under that device. }
  StillBound := UnregisterModuleDrivers(Old + 1) > 0;
  CopyText(@Why[0], 'copy ', SizeOf(Why));
  AppendDecimalText(@Why[0], SizeOf(Why), Action.NewCopy);
  AppendText(@Why[0], SizeOf(Why), ' replaces copy ');
  AppendDecimalText(@Why[0], SizeOf(Why), OldCopy);
  Say(Name, @Why[0], nil);
  PostDeviceEvent(nil, DeviceEventDriverLoaded, Name, @Why[0]);
  if Hung or OldHungCall then
  begin
    { A call may still run in it: kept, freed by the reaper once no
      thread is inside it. }
    SetModuleCopyState(Old, ModuleCopyHung, 'a call into it never returned');
    Say(Name, 'the old copy is kept while a call into it can still return', nil);
    StartReaper;
    Action.Outcome := ModuleOutcomeDone;
  end
  else if StillBound then
  begin
    LeaveCopyToReaper(Old, Name, 'a device of it did not move to the new copy');
    Action.Outcome := ModuleOutcomeDone;
  end
  else
  begin
    Action.Outcome := ModuleOutcomeDone;
    FinishUnload(Old, Name, True, Action);
    if Action.Outcome = ModuleOutcomeKept then
      Action.Outcome := ModuleOutcomeDone;
  end;
  if TargetFailed then
    Action.Outcome := ModuleOutcomeFailed;
end;

function ReloadLocked(Name: PChar; Rollback: Boolean; FromImage: Boolean; var Action: TAbiModuleAction;
  DryRun: Boolean): LongInt;
var
  Slot: LongInt;
  List: PNodeList;
  Image: PByte;
  Size: QWord;
  Change: TModuleChange;
begin
  Result := ErrorNone;
  Slot := FindModuleCopyInState(Name, ModuleCopyLive);
  List := PNodeList(AllocateKernelMemory(SizeOf(TNodeList)));
  if List = nil then
    Exit(ErrorOutOfMemory);
  GatherNodes(Slot, List^);
  if Rollback then
    Change := ModuleChangeRollback
  else
    Change := ModuleChangeReload;
  if Decide(Change, Name, Slot, List^, Action) <> ModuleChangeAllowed then
  begin
    FreeNodeList(List);
    Exit;
  end;
  FreeNodeList(List);
  if DryRun then
  begin
    Action.Outcome := ModuleOutcomeDone;
    SetReason(Action, 'it may be replaced');
    Exit;
  end;
  if Rollback then
    Image := TakePreviousImage(Name, Size)
  else if FromImage then
    Image := CopyOfImage(Slot, Size)
  else
  begin
    Image := ReadIndexModuleImage(Name, Size);
    if Image = nil then
    begin
      Say(Name, 'its file cannot be read: reloaded from the bytes it was loaded from', nil);
      Image := CopyOfImage(Slot, Size);
    end;
  end;
  if Image = nil then
  begin
    Action.Outcome := ModuleOutcomeRefused;
    SetReason(Action, 'no copy of it to load');
    Exit;
  end;
  if Rollback then
    Say(Name, 'rolling back to the copy it replaced', nil)
  else
    Say(Name, 'reloading', nil);
  Result := ReplaceCopy(Slot, Name, Image, Size, nil, False, nil, nil, True, Action);
end;

{ --- Cycle ------------------------------------------------------------------- }

function CycleLocked(Name: PChar; var Action: TAbiModuleAction): LongInt;
var
  Turn: LongWord;
  Turns: LongWord;
  Step: TAbiModuleAction;
begin
  Result := ErrorNone;
  Turns := Action.Count;
  if Turns = 0 then
    Turns := 1;
  Action.MemoryBefore := HeldPages;
  Action.Outcome := ModuleOutcomeDone;
  Turn := 0;
  while Turn < Turns do
  begin
    Step := Action;
    Step.Reason[0] := #0;
    Step.Outcome := 0;
    Result := UnloadLocked(Name, Step, False);
    Inc(Action.LeakedBlocks, Step.LeakedBlocks);
    Inc(Action.LeakedBytes, Step.LeakedBytes);
    if (Result <> ErrorNone) or (Step.Outcome <> ModuleOutcomeDone) then
    begin
      Action.Outcome := Step.Outcome;
      Action.Reason := Step.Reason;
      Break;
    end;
    if not LoadModuleByName(Name) then
    begin
      Action.Outcome := ModuleOutcomeFailed;
      SetReason(Action, 'it did not load again');
      Break;
    end;
    Inc(Action.Cycles);
    Inc(Turn);
  end;
  Action.MemoryAfter := HeldPages;
end;

{ --- The reaper ------------------------------------------------------------- }

{ Kept and hung copies looked at again: freed once clean. The change lock
  held. }
procedure ReapCopies;
var
  Slot: LongInt;
  Info: TLoadedModuleInfo;
  Action: TAbiModuleAction;
  Count: LongInt;
  Bound: LongInt;
  Ranges: TModuleRanges;
  Stacks: TStackScan;
begin
  for Slot := 0 to LoadedModuleCount - 1 do
  begin
    if not GetLoadedModule(Slot, Info) then
      Continue;
    ZeroMemory(@Action, SizeOf(Action));
    if Info.State = ModuleCopyHung then
    begin
      CountModuleDrivers(Slot + 1, Count, Bound);
      if Bound > 0 then
        Continue;
      if not GetModuleRanges(Slot, Ranges, nil, nil, 0) then
        Continue;
      WaitForModuleGracePeriod;
      { The call that never returned may be a program's thread, running
        in the copy on a processor of its own: no running thread is
        taken as clean here. }
      if not ScanStacksForModule(Ranges, Stacks, True) then
        Continue;
      Say(@Info.Name[0], 'the call left in its old copy returned: the copy goes', nil);
      UnregisterModuleDrivers(Slot + 1);
      FinishUnload(Slot, @Info.Name[0], True, Action);
    end
    else if (Info.State = ModuleCopyKept) and (KeptLooks[Slot] < KeptLookLimit) then
    begin
      { Looked at again a few times (what pointed into it may have
        gone), then left kept. }
      Inc(KeptLooks[Slot]);
      if SetModuleCopyState(Slot, ModuleCopyGoing, nil) and TryFreeCopy(Slot, @Info.Name[0], Action) then
      begin
        KeptLooks[Slot] := 0;
        Say(@Info.Name[0], 'its kept copy is freed: nothing points into it any more', nil);
      end;
    end;
  end;
end;

procedure RunReaper(Context: Pointer);
begin
  repeat
    SleepMilliseconds(ReaperIntervalMilliseconds);
    AcquireMutex(ChangeLock);
    Reaping := True;
    ReapCopies;
    Reaping := False;
    ReleaseMutex(ChangeLock);
  until False;
end;

procedure StartReaper;
begin
  if ReaperStarted then
    Exit;
  ReaperStarted := CreateSystemThread(@RunReaper, nil, ReaperPriority, 'ModuleReaper', False) <> nil;
end;

{ --- The recovery ladder's fresh copies ---------------------------------- }

function RecoverOnFreshCopy(Node: PDeviceNode; Hung: Boolean; Reset: TRecoveryResetRoutine; Context: Pointer;
  Reason: PChar; Capacity: PtrUInt; out Outcome: TRecoveryRestartOutcome): Boolean;
var
  Slot: LongInt;
  Info: TLoadedModuleInfo;
  Image: PByte;
  Size: QWord;
  Action: TAbiModuleAction;
  Name: array[0..ModuleNameLength - 1] of Char;
begin
  Result := False;
  Outcome := RecoveryRestartRefused;
  if (Node = nil) or (Node^.Driver = nil) or (Node^.Driver^.Module = 0) then
    Exit;
  { A stop that hung while the device was being let go (an unbind, its
    module's unload): it stays let go, disabled, its copy loaded. }
  if Hung and (Node^.StopReason = DeviceStopUnbind) then
    Exit;
  Slot := Node^.Driver^.Module - 1;
  if not GetLoadedModule(Slot, Info) or (Info.State <> ModuleCopyLive) or
     (ModuleUserCount(Slot, nil, 0) > 0) then
    Exit;
  CopyText(@Name[0], @Info.Name[0], SizeOf(Name));
  AcquireMutex(ChangeLock);
  LockSystemSleep;
  { Again under the lock: a change may have run meanwhile. The bytes are
    copied only now: an unload running meanwhile frees the copy's
    image with the copy. }
  Image := nil;
  if GetLoadedModule(Slot, Info) and (Info.State = ModuleCopyLive) and (Node^.Driver <> nil) and
     (Node^.Driver^.Module = Slot + 1) then
    Image := CopyOfImage(Slot, Size);
  if Image = nil then
  begin
    UnlockSystemSleep;
    ReleaseMutex(ChangeLock);
    Exit;
  end;
  Say(@Name[0], 'a fresh copy for the recovery of ', @Node^.Location[0]);
  ZeroMemory(@Action, SizeOf(Action));
  ReplaceCopy(Slot, @Name[0], Image, Size, Node, Hung, Reset, Context, False, Action);
  UnlockSystemSleep;
  ReleaseMutex(ChangeLock);
  Result := True;
  if Node^.State = DeviceStateStarted then
    Outcome := RecoveryRestartRecovered
  else
  begin
    Outcome := RecoveryRestartNotStarted;
    if Action.Reason[0] <> #0 then
      CopyText(Reason, @Action.Reason[0], Capacity)
    else
      CopyText(Reason, @Node^.StatusText[0], Capacity);
  end;
end;

{ --- Requests ------------------------------------------------------------------ }

{ The module whose copy registered the driver of node Id. }
function ModuleOfNode(Id: QWord; Name: PChar; Capacity: PtrUInt): Boolean;
var
  Node: PDeviceNode;
  Info: TLoadedModuleInfo;
  Module: LongInt;
begin
  Result := False;
  Node := FindDeviceNode(Id);
  if Node = nil then
    Exit;
  LockDeviceTree;
  Module := 0;
  if Node^.Driver <> nil then
    Module := Node^.Driver^.Module;
  UnlockDeviceTree;
  if (Module = 0) or not GetLoadedModule(Module - 1, Info) then
    Exit;
  CopyText(Name, @Info.Name[0], Capacity);
  Result := True;
end;

function RunModuleAction(var Action: TAbiModuleAction; Administrator: Boolean): LongInt;
var
  Name: array[0..ModuleNameLength - 1] of Char;
  DryRun: Boolean;
begin
  Action.Outcome := 0;
  Action.Cycles := 0;
  Action.Nodes := 0;
  Action.LeakedBlocks := 0;
  Action.LeakedBytes := 0;
  Action.OldCopy := 0;
  Action.NewCopy := 0;
  Action.MemoryBefore := 0;
  Action.MemoryAfter := 0;
  Action.Reason[0] := #0;
  if not Ready then
    Exit(ErrorUnsupported);
  DryRun := (Action.Flags and ModuleActionDryRun) <> 0;
  if not DryRun and not Administrator then
    Exit(ErrorNotPermitted);
  { The module of a device's driver (Device Manager's actions): its name
    is said back. }
  if (Action.Flags and ModuleActionOfNode) <> 0 then
  begin
    if not ModuleOfNode(Action.Count, @Action.Name[0], SizeOf(Action.Name)) then
    begin
      Action.Outcome := ModuleOutcomeNotLoaded;
      SetReason(Action, 'its driver is not one of a module''s');
      Exit(ErrorNone);
    end;
    Action.Count := 0;
  end;
  CopyText(@Name[0], @Action.Name[0], SizeOf(Name));
  if Name[0] = #0 then
    Exit(ErrorInvalidArgument);
  if Action.Action = ModuleActionLoad then
  begin
    if DryRun then
      Exit(ErrorNone);
    if LoadModuleByName(@Name[0]) then
      Action.Outcome := ModuleOutcomeDone
    else
    begin
      Action.Outcome := ModuleOutcomeFailed;
      SetReason(Action, 'it did not load: the kernel log says why');
    end;
    Exit(ErrorNone);
  end;
  if (Action.Action < ModuleActionUnload) or (Action.Action > ModuleActionCycle) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(ChangeLock);
  if not DryRun then
  begin
    if SystemSleepRunning then
      Say(@Name[0], 'the system is asleep: the change waits for the resume', nil);
    LockSystemSleep;
  end;
  case Action.Action of
    ModuleActionUnload: Result := UnloadLocked(@Name[0], Action, DryRun);
    ModuleActionReload: Result := ReloadLocked(@Name[0], False, (Action.Flags and ModuleActionFromImage) <> 0,
      Action, DryRun);
    ModuleActionRollback: Result := ReloadLocked(@Name[0], True, False, Action, DryRun);
  else
    if DryRun then
      Result := UnloadLocked(@Name[0], Action, True)
    else
      Result := CycleLocked(@Name[0], Action);
  end;
  if not DryRun then
    UnlockSystemSleep;
  ReleaseMutex(ChangeLock);
end;

procedure ListModuleCopies(var List: TAbiModuleList);
var
  Slot: LongInt;
  Info: TLoadedModuleInfo;
  Entry: PAbiModuleSummary;
  Count: LongInt;
  Bound: LongInt;
begin
  ZeroMemory(@List, SizeOf(List));
  List.Unloaded := UnloadedCount;
  for Slot := 0 to LoadedModuleCount - 1 do
  begin
    if not GetLoadedModule(Slot, Info) then
      Continue;
    Inc(List.Total);
    if Info.State = ModuleCopyKept then
      Inc(List.Kept);
    if List.Count >= AbiModuleListCapacity then
      Continue;
    Entry := @List.Modules[List.Count];
    CopyText(@Entry^.Name[0], @Info.Name[0], SizeOf(Entry^.Name));
    case Info.State of
      ModuleCopyLive: Entry^.State := ModuleCopyStateLive;
      ModuleCopyReplacing: Entry^.State := ModuleCopyStateReplacing;
      ModuleCopyGoing: Entry^.State := ModuleCopyStateGoing;
      ModuleCopyKept: Entry^.State := ModuleCopyStateKept;
    else
      Entry^.State := ModuleCopyStateHung;
    end;
    if Info.IsLibrary then
      Entry^.Flags := Entry^.Flags or ModuleCopyFlagLibrary;
    if Info.FromBootSet then
      Entry^.Flags := Entry^.Flags or ModuleCopyFlagBootSet;
    if Info.Signed then
      Entry^.Flags := Entry^.Flags or ModuleCopyFlagSigned;
    if ModuleCopyIsListedByName(Info.State) and HasPreviousModuleCopy(@Info.Name[0]) then
      Entry^.Flags := Entry^.Flags or ModuleCopyFlagPrevious;
    Entry^.Copy := Info.Copy;
    CountModuleDrivers(Slot + 1, Count, Bound);
    Entry^.Drivers := LongWord(Count);
    Entry^.Nodes := LongWord(Bound);
    Entry^.References := LongWord(Info.References);
    Entry^.Users := LongWord(Info.Users);
    Entry^.ImageHash := Info.ImageHash;
    Entry^.Base := Info.Base;
    Entry^.Size := Info.Size;
    Entry^.LoadedAt := Info.LoadedAt;
    CopyText(@Entry^.Note[0], @Info.Note[0], SizeOf(Entry^.Note));
    Inc(List.Count);
  end;
end;

procedure InitializeModuleUnload;
begin
  InitializeMutex(ChangeLock);
  ZeroMemory(@Previous, SizeOf(Previous));
  UnloadedCount := 0;
  ZeroMemory(@KeptLooks, SizeOf(KeptLooks));
  ReaperStarted := False;
  SetFreshModuleRecovery(@RecoverOnFreshCopy);
  Ready := True;
end;

end.
