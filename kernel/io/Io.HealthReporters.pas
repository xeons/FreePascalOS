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
  Health reporters (migration phase 9; docs/architecture/driver-
  framework-recovery.md, "Health reporters"), as Linux's devlink health
  (net/devlink/health.c) for every driver: a driver registers named
  reporters for a node, each with a diagnose, a dump and a recover
  routine and a grace period; when it finds trouble it calls
  ReportHealth, which queues the report (passive or dispatch level: an
  interrupt handler queues a deferred call first). The health thread
  then, as devlink_health_report does (the decisions are
  Io.HealthPolicy's):

  1. counts the error and logs it against the node;
  2. with auto dump, runs Dump once per failure, before anything is
     reset, and keeps it (the last dump of each reporter, in memory;
     its text goes to the log);
  3. with auto recover, outside the grace period, runs Recover;
  4. without Recover, when it fails, or for a report inside the grace
     period (or of an error never recovered), reports the device's
     failure to the recovery ladder (Io.DeviceRecovery).

  The ladder takes the node's reporters' dumps before it restarts a
  failure the framework found, and marks the reporters healthy when the
  node was recovered. Each reporter's state is the node's property
  health.NAME ("healthy, 2 errors, 1 recovered").

  The routines run on the health thread at passive level, as the node's
  ledger owner, one at a time, never after the node's driver was told to
  stop: Io.DeviceStopping forgets the node's reporters before StopDevice
  (ForgetNodeHealthReporters), and the driver's start registers them
  again, its counts kept (Linux's counts go with the reporter: kept
  here, so that a grace period spans the ladder's restart).

  fault injection's report=NAME fires a reporter when it registers,
  after the set's delay (Io.FaultInjection).
}
unit Io.HealthReporters;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.HealthPolicy,
  PendingDevicesAbi;

const
  HealthReporterNameLength = 32;
  HealthDumpLength = 2048;

type
  { Describes the current state; changes nothing. }
  THealthDiagnoseRoutine = procedure(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
  { Collects what a bug report needs: registers, a firmware crash log. }
  THealthDumpRoutine = procedure(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
  { Tries to fix it (Why: the report's text); says whether it worked. }
  THealthRecoverRoutine = function(Node: PDeviceNode; Context: Pointer; Why: PChar): Boolean;

  THealthReporterDescription = record
    Name: PChar;
    Diagnose: THealthDiagnoseRoutine;
    Dump: THealthDumpRoutine;
    Recover: THealthRecoverRoutine;
    { The least time between automatic recoveries; a burst after a
      recovery whose reports are recovered too (devlink's
      graceful_period and burst_period). }
    GraceMilliseconds: QWord;
    BurstMilliseconds: QWord;
  end;

  PHealthReporter = ^THealthReporter;
  THealthReporter = record
    Node: PDeviceNode;
    NodeId: QWord;
    Name: array[0..HealthReporterNameLength - 1] of Char;
    Description: THealthReporterDescription;
    Context: Pointer;
    { Its driver runs (registered, not forgotten). }
    Active: Boolean;
    Counters: THealthCounters;
    LastDump: array[0..HealthDumpLength - 1] of Char;
    LastDumpTime: QWord;
  end;

{ At start, before the drivers. }
procedure InitializeHealthReporters;
{ Registers (or takes back, its counts kept) Node's reporter of
  Description's name. Passive level. nil without memory. }
function RegisterHealthReporter(Node: PDeviceNode; constref Description: THealthReporterDescription;
  Context: Pointer): PHealthReporter;
{ No routine of Reporter runs after this returns. Passive level. }
procedure UnregisterHealthReporter(Reporter: PHealthReporter);
{ Reporter found trouble (Text: what). Passive or dispatch level. }
procedure ReportHealth(Reporter: PHealthReporter; Text: PChar);
{ Io.DeviceStopping: Node's driver is told to stop. }
procedure ForgetNodeHealthReporters(Node: PDeviceNode);
{ A person's: runs the reporter's diagnose (Text), dump or recover.
  Passive level. }
function DiagnoseHealthReporter(Reporter: PHealthReporter; Text: PChar; Capacity: PtrUInt): Boolean;
function RecoverHealthReporterByHand(Reporter: PHealthReporter): Boolean;
{ Node's reporter of Name, nil if none. }
function FindHealthReporter(Node: PDeviceNode; Name: PChar): PHealthReporter;
{ ControlDevicesListHealthReporters and ControlDevicesHealthAction
  (devices drivers health): a page of the reporters (one node's, or
  every node's), and a person's diagnose, dump, recovery or clearing of
  one reporter (all but the diagnose root's). Passive level. }
procedure ListHealthReportersForUser(var List: TAbiHealthReporterList);
function RunHealthActionForUser(var Action: TAbiHealthAction; Administrator: Boolean): LongInt;
{ Node's reporters (for Device Manager's health tab, the tests). }
function HealthReporterCount(Node: PDeviceNode): LongInt;
function HealthReporterAt(Node: PDeviceNode; Index: LongInt): PHealthReporter;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Processes.Thread,
  Debug.Output,
  Io.TextBuffers,
  Io.DeviceEvents,
  Io.RecoveryPolicy,
  Io.DeviceRecovery,
  Io.FaultInjectionRules,
  Io.FaultInjection,
  Kernel.RecoveryPoints;

const
  MaximumReporters = 64;
  PendingCapacity = 32;
  ReportTextLength = 96;
  ThreadPriority = 18;
  ThreadStackBytes = 64 * 1024;

type
  TPendingReport = record
    Reporter: PHealthReporter;
    Due: QWord;
    Text: array[0..ReportTextLength - 1] of Char;
  end;

var
  Reporters: array[0..MaximumReporters - 1] of PHealthReporter;
  ReporterCount: LongInt;
  { Registration, and every call of a reporter's routines. }
  RoutinesLock: TMutex;
  QueueLock: TSpinLock;
  Pending: array[0..PendingCapacity - 1] of TPendingReport;
  PendingCount: LongInt;
  Dropped: LongWord;
  Wake: TEvent;
  Started: Boolean;

{ --- Saying it ------------------------------------------------------------- }

procedure BeginReporterLine(Reporter: PHealthReporter);
begin
  DebugBeginMessage;
  DebugWriteTag('health');
  if Reporter^.Node <> nil then
    DebugWrite(@Reporter^.Node^.Location[0]);
  DebugWrite(' ');
  DebugWrite(@Reporter^.Name[0]);
  DebugWrite(': ');
end;

procedure SayReporter(Reporter: PHealthReporter; Text: PChar; More: PChar);
begin
  BeginReporterLine(Reporter);
  DebugWrite(Text);
  if More <> nil then
    DebugWrite(More);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ health.NAME: "healthy, 2 errors, 1 recovered". }
procedure PublishState(Reporter: PHealthReporter);
var
  Name: array[0..HealthReporterNameLength + 8] of Char;
  Text: array[0..95] of Char;
  Number: TNumberText;
begin
  if (Reporter^.Node = nil) or (Reporter^.Node^.State = DeviceStateRemoved) then
    Exit;
  CopyText(@Name[0], 'health.', SizeOf(Name));
  AppendText(@Name[0], SizeOf(Name), @Reporter^.Name[0]);
  CopyText(@Text[0], HealthStateName(Reporter^.Counters.State), SizeOf(Text));
  AppendText(@Text[0], SizeOf(Text), ', ');
  AppendText(@Text[0], SizeOf(Text), FormatDecimal(Reporter^.Counters.ErrorCount, Number));
  AppendText(@Text[0], SizeOf(Text), ' errors, ');
  AppendText(@Text[0], SizeOf(Text), FormatDecimal(Reporter^.Counters.RecoveryCount, Number));
  AppendText(@Text[0], SizeOf(Text), ' recovered');
  if Reporter^.Counters.DumpHeld then
    AppendText(@Text[0], SizeOf(Text), ', dump held');
  LockDeviceTree;
  SetNodeTextProperty(Reporter^.Node, @Name[0], @Text[0]);
  NoteDeviceTreeChange;
  UnlockDeviceTree;
end;

{ --- Registry ----------------------------------------------------------------- }

function FindLocked(NodeId: QWord; Name: PChar): PHealthReporter;
var
  Index: LongInt;
begin
  for Index := 0 to ReporterCount - 1 do
    if (Reporters[Index]^.NodeId = NodeId) and TextIsEqual(@Reporters[Index]^.Name[0], Name) then
      Exit(Reporters[Index]);
  Result := nil;
end;

function FindHealthReporter(Node: PDeviceNode; Name: PChar): PHealthReporter;
begin
  if Node = nil then
    Exit(nil);
  AcquireMutex(RoutinesLock);
  Result := FindLocked(Node^.Id, Name);
  ReleaseMutex(RoutinesLock);
end;

function HealthReporterCount(Node: PDeviceNode): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to ReporterCount - 1 do
    if Reporters[Index]^.NodeId = Node^.Id then
      Inc(Result);
end;

function HealthReporterAt(Node: PDeviceNode; Index: LongInt): PHealthReporter;
var
  Position: LongInt;
begin
  for Position := 0 to ReporterCount - 1 do
    if Reporters[Position]^.NodeId = Node^.Id then
    begin
      if Index = 0 then
        Exit(Reporters[Position]);
      Dec(Index);
    end;
  Result := nil;
end;

procedure QueueReport(Reporter: PHealthReporter; Text: PChar; Due: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  if PendingCount >= PendingCapacity then
  begin
    Inc(Dropped);
    ReleaseSpinLock(QueueLock, PreviousLevel);
    Exit;
  end;
  Pending[PendingCount].Reporter := Reporter;
  Pending[PendingCount].Due := Due;
  if Text = nil then
    Pending[PendingCount].Text[0] := #0
  else
    CopyText(@Pending[PendingCount].Text[0], Text, SizeOf(Pending[PendingCount].Text));
  Inc(PendingCount);
  ReleaseSpinLock(QueueLock, PreviousLevel);
  if Started then
    SignalEvent(Wake);
end;

{ report= of driver.inject: the reporter fires after the set's delay. }
procedure ArmInjection(Reporter: PHealthReporter);
var
  InjectionSet: PInjectionSet;
  Rule: PInjectionRule;
  Index: LongInt;
begin
  if not FaultInjectionIsActive or (Reporter^.Node^.Driver = nil) then
    Exit;
  InjectionSet := FindDriverInjectionSet(Reporter^.Node^.Driver^.Name);
  if InjectionSet = nil then
    Exit;
  for Index := 0 to InjectionSet^.RuleCount - 1 do
  begin
    Rule := @InjectionSet^.Rules[Index];
    if (Rule^.Kind = InjectionReport) and TextIsEqual(@Rule^.Name[0], @Reporter^.Name[0]) and
       TakeInjectionFiring(InjectionSet, Rule) then
    begin
      SayInjection(Reporter^.Node^.Driver^.Name, InjectionReport, @Reporter^.Name[0]);
      QueueReport(Reporter, 'injected by driver.inject', UptimeMilliseconds + InjectionSet^.DelayMilliseconds);
    end;
  end;
end;

function RegisterHealthReporter(Node: PDeviceNode; constref Description: THealthReporterDescription;
  Context: Pointer): PHealthReporter;
var
  Previous: TLedgerOwner;
begin
  Result := nil;
  if (Node = nil) or (Description.Name = nil) then
    Exit;
  AcquireMutex(RoutinesLock);
  Result := FindLocked(Node^.Id, Description.Name);
  if Result = nil then
  begin
    if ReporterCount >= MaximumReporters then
    begin
      ReleaseMutex(RoutinesLock);
      Exit;
    end;
    { The core's: it outlives its driver's stop. }
    Previous := EnterLedgerOwner(LedgerOwnerKernel);
    Result := PHealthReporter(AllocateZeroedKernelMemory(SizeOf(THealthReporter)));
    LeaveLedgerOwner(Previous);
    if Result = nil then
    begin
      ReleaseMutex(RoutinesLock);
      Exit;
    end;
    Result^.NodeId := Node^.Id;
    CopyText(@Result^.Name[0], Description.Name, SizeOf(Result^.Name));
    InitializeHealthCounters(Result^.Counters, Assigned(Description.Recover), Assigned(Description.Dump),
      Description.GraceMilliseconds, Description.BurstMilliseconds);
    Reporters[ReporterCount] := Result;
    Inc(ReporterCount);
  end;
  Result^.Node := Node;
  Result^.Description := Description;
  Result^.Description.Name := @Result^.Name[0];
  Result^.Context := Context;
  Result^.Counters.HasRecover := Assigned(Description.Recover);
  Result^.Counters.HasDump := Assigned(Description.Dump);
  Result^.Active := True;
  ReleaseMutex(RoutinesLock);
  PublishState(Result);
  ArmInjection(Result);
end;

procedure UnregisterHealthReporter(Reporter: PHealthReporter);
begin
  if Reporter = nil then
    Exit;
  AcquireMutex(RoutinesLock);
  Reporter^.Active := False;
  ReleaseMutex(RoutinesLock);
end;

procedure ForgetNodeHealthReporters(Node: PDeviceNode);
var
  Index: LongInt;
begin
  if Node = nil then
    Exit;
  AcquireMutex(RoutinesLock);
  for Index := 0 to ReporterCount - 1 do
    if Reporters[Index]^.NodeId = Node^.Id then
      Reporters[Index]^.Active := False;
  ReleaseMutex(RoutinesLock);
end;

procedure ReportHealth(Reporter: PHealthReporter; Text: PChar);
begin
  if (Reporter = nil) or not Reporter^.Active then
    Exit;
  QueueReport(Reporter, Text, 0);
end;

{ --- Running the routines (under RoutinesLock) ------------------------------ }

{ The driver's routines run under a recovery point (Kernel.
  RecoveryPoints): a fault in one is unwound, counts as the routine
  failing, and the node goes to the recovery ladder. RoutinesLock is
  held at the point, so it is no more than the point's depth. }
type
  THealthCall = record
    Reporter: PHealthReporter;
    Text: PChar;
    Capacity: PtrUInt;
    Why: PChar;
    Answer: Boolean;
  end;
  PHealthCall = ^THealthCall;

procedure CallDump(Argument: Pointer);
begin
  with PHealthCall(Argument)^ do
    Reporter^.Description.Dump(Reporter^.Node, Reporter^.Context, Text, Capacity);
end;

procedure CallRecover(Argument: Pointer);
begin
  with PHealthCall(Argument)^ do
    Answer := Reporter^.Description.Recover(Reporter^.Node, Reporter^.Context, Why);
end;

procedure CallDiagnose(Argument: Pointer);
begin
  with PHealthCall(Argument)^ do
    Reporter^.Description.Diagnose(Reporter^.Node, Reporter^.Context, Text, Capacity);
end;

procedure TakeDumpLocked(Reporter: PHealthReporter; Why: PChar);
var
  Previous: TLedgerOwner;
  Call: THealthCall;
begin
  if not Reporter^.Active or not Assigned(Reporter^.Description.Dump) then
    Exit;
  Reporter^.LastDump[0] := #0;
  Previous := EnterLedgerOwner(LongWord(Reporter^.NodeId));
  Call.Reporter := Reporter;
  Call.Text := @Reporter^.LastDump[0];
  Call.Capacity := SizeOf(Reporter^.LastDump);
  if not CallRecoverable(@CallDump, @Call, LongWord(Reporter^.NodeId), 'health dump') then
    Reporter^.LastDump[0] := #0;
  LeaveLedgerOwner(Previous);
  Reporter^.LastDump[High(Reporter^.LastDump)] := #0;
  Reporter^.LastDumpTime := UptimeMilliseconds;
  NoteDumpTaken(Reporter^.Counters);
  BeginReporterLine(Reporter);
  DebugWrite('dump (');
  DebugWrite(Why);
  DebugWriteLine('):');
  if Reporter^.LastDump[0] <> #0 then
    DebugWriteLine(@Reporter^.LastDump[0]);
  DebugEndMessage;
end;

function RecoverLocked(Reporter: PHealthReporter; Why: PChar): Boolean;
var
  Previous: TLedgerOwner;
  Call: THealthCall;
begin
  Result := False;
  if not Reporter^.Active or not Assigned(Reporter^.Description.Recover) then
    Exit;
  Previous := EnterLedgerOwner(LongWord(Reporter^.NodeId));
  Call.Reporter := Reporter;
  Call.Why := Why;
  Call.Answer := False;
  Result := CallRecoverable(@CallRecover, @Call, LongWord(Reporter^.NodeId), 'health recovery') and Call.Answer;
  LeaveLedgerOwner(Previous);
end;

procedure Escalate(Reporter: PHealthReporter; Why: PChar);
var
  Text: array[0..DeviceEventTextLength - 1] of Char;
begin
  CopyText(@Text[0], @Reporter^.Name[0], SizeOf(Text));
  AppendText(@Text[0], SizeOf(Text), ': ');
  AppendText(@Text[0], SizeOf(Text), Why);
  ReportDeviceFailure(Reporter^.Node, DeviceFailureHealthEscalation, @Text[0]);
end;

{ devlink_health_report. }
procedure HandleReport(var Report: TPendingReport);
var
  Reporter: PHealthReporter;
  Action: THealthAction;
  Worked: Boolean;
  Number: TNumberText;
begin
  Reporter := Report.Reporter;
  AcquireMutex(RoutinesLock);
  if not Reporter^.Active then
  begin
    ReleaseMutex(RoutinesLock);
    Exit;
  end;
  Action := DecideHealthReport(Reporter^.Counters, UptimeMilliseconds);
  BeginReporterLine(Reporter);
  DebugWrite('error ');
  DebugWrite(FormatDecimal(Reporter^.Counters.ErrorCount, Number));
  if Report.Text[0] <> #0 then
  begin
    DebugWrite(': ');
    DebugWrite(@Report.Text[0]);
  end;
  if Action.Aborted then
    DebugWrite(' (inside its grace period, or its last error not recovered)');
  DebugWriteLine('');
  DebugEndMessage;
  PostDeviceEvent(Reporter^.Node, DeviceEventFailureDetected, @Reporter^.Name[0], @Report.Text[0]);
  if Action.Dump then
    TakeDumpLocked(Reporter, @Report.Text[0]);
  Worked := False;
  if Action.Recover then
  begin
    Worked := RecoverLocked(Reporter, @Report.Text[0]);
    if not NoteHealthRecovery(Reporter^.Counters, Worked, UptimeMilliseconds) then
      Action.Escalate := True;
  end;
  ReleaseMutex(RoutinesLock);
  if Action.Recover then
  begin
    if Worked then
      SayReporter(Reporter, 'recovered', nil)
    else
      SayReporter(Reporter, 'its recovery failed', nil);
  end;
  PublishState(Reporter);
  if Action.Escalate then
  begin
    SayReporter(Reporter, 'the device''s recovery takes over', nil);
    Escalate(Reporter, @Report.Text[0]);
  end;
end;

{ The ladder's (Io.DeviceRecovery): Node's reporters' dumps, before its
  restart. }
procedure DumpNodeReporters(Node: PDeviceNode; Why: PChar);
var
  Index: LongInt;
  Reporter: PHealthReporter;
begin
  AcquireMutex(RoutinesLock);
  for Index := 0 to ReporterCount - 1 do
  begin
    Reporter := Reporters[Index];
    if (Reporter^.NodeId = Node^.Id) and Reporter^.Active and not Reporter^.Counters.DumpHeld then
      TakeDumpLocked(Reporter, Why);
  end;
  ReleaseMutex(RoutinesLock);
end;

{ The ladder's outcome: a recovered node's reporters are healthy, their
  dumps let go. }
procedure NoteNodeOutcome(Node: PDeviceNode; Recovered: Boolean);
var
  Index: LongInt;
  Reporter: PHealthReporter;
begin
  if not Recovered then
    Exit;
  AcquireMutex(RoutinesLock);
  for Index := 0 to ReporterCount - 1 do
  begin
    Reporter := Reporters[Index];
    if Reporter^.NodeId = Node^.Id then
    begin
      NoteDeviceRecovered(Reporter^.Counters);
      ClearHealthDump(Reporter^.Counters);
    end;
  end;
  ReleaseMutex(RoutinesLock);
  for Index := 0 to ReporterCount - 1 do
    if Reporters[Index]^.NodeId = Node^.Id then
      PublishState(Reporters[Index]);
end;

function DiagnoseHealthReporter(Reporter: PHealthReporter; Text: PChar; Capacity: PtrUInt): Boolean;
var
  Previous: TLedgerOwner;
  Call: THealthCall;
begin
  Result := False;
  if (Reporter = nil) or (Capacity = 0) then
    Exit;
  Text[0] := #0;
  AcquireMutex(RoutinesLock);
  if Reporter^.Active and Assigned(Reporter^.Description.Diagnose) then
  begin
    Previous := EnterLedgerOwner(LongWord(Reporter^.NodeId));
    Call.Reporter := Reporter;
    Call.Text := Text;
    Call.Capacity := Capacity;
    Result := CallRecoverable(@CallDiagnose, @Call, LongWord(Reporter^.NodeId), 'health diagnose');
    LeaveLedgerOwner(Previous);
    Text[Capacity - 1] := #0;
  end;
  ReleaseMutex(RoutinesLock);
end;

function RecoverHealthReporterByHand(Reporter: PHealthReporter): Boolean;
begin
  Result := False;
  if Reporter = nil then
    Exit;
  AcquireMutex(RoutinesLock);
  { devlink_health_reporter_recover: only in the error state. }
  if MayRecoverByHand(Reporter^.Counters) then
  begin
    Result := RecoverLocked(Reporter, 'asked for by hand');
    NoteHealthRecovery(Reporter^.Counters, Result, UptimeMilliseconds);
  end;
  ReleaseMutex(RoutinesLock);
  PublishState(Reporter);
end;

procedure DescribeForUser(Reporter: PHealthReporter; out Summary: TAbiHealthReporterSummary);
begin
  FillMemory(@Summary, SizeOf(Summary), 0);
  Summary.NodeId := Reporter^.NodeId;
  CopyText(@Summary.Name[0], @Reporter^.Name[0], SizeOf(Summary.Name));
  if Reporter^.Counters.State = HealthStateError then
    Summary.Flags := Summary.Flags or DeviceHealthInError;
  if Reporter^.Counters.DumpHeld then
    Summary.Flags := Summary.Flags or DeviceHealthDumpHeld;
  if Assigned(Reporter^.Description.Diagnose) then
    Summary.Flags := Summary.Flags or DeviceHealthCanDiagnose;
  if Reporter^.Counters.HasDump then
    Summary.Flags := Summary.Flags or DeviceHealthCanDump;
  if Reporter^.Counters.HasRecover then
    Summary.Flags := Summary.Flags or DeviceHealthCanRecover;
  if Reporter^.Counters.AutoRecover then
    Summary.Flags := Summary.Flags or DeviceHealthAutoRecover;
  if Reporter^.Active then
    Summary.Flags := Summary.Flags or DeviceHealthActive;
  Summary.Errors := Reporter^.Counters.ErrorCount;
  Summary.Recoveries := Reporter^.Counters.RecoveryCount;
  Summary.Escalations := Reporter^.Counters.Escalations;
  Summary.LastRecoveryTime := Reporter^.Counters.LastRecovery;
  if Reporter^.Counters.DumpHeld then
    Summary.DumpTime := Reporter^.LastDumpTime;
  Summary.GraceMilliseconds := Reporter^.Counters.GraceMilliseconds;
end;

procedure ListHealthReportersForUser(var List: TAbiHealthReporterList);
var
  Index: LongInt;
begin
  List.Count := 0;
  List.More := 0;
  List.Next := List.AfterIndex;
  AcquireMutex(RoutinesLock);
  Index := LongInt(List.AfterIndex);
  while Index < ReporterCount do
  begin
    if (List.NodeId = 0) or (Reporters[Index]^.NodeId = List.NodeId) then
    begin
      if List.Count = DeviceHealthPageSize then
      begin
        List.More := 1;
        Break;
      end;
      DescribeForUser(Reporters[Index], List.Reporters[List.Count]);
      Inc(List.Count);
    end;
    Inc(Index);
  end;
  List.Next := LongWord(Index);
  ReleaseMutex(RoutinesLock);
  List.Generation := DeviceTreeGeneration;
end;

function RunHealthActionForUser(var Action: TAbiHealthAction; Administrator: Boolean): LongInt;
var
  Node: PDeviceNode;
  Reporter: PHealthReporter;
  Name: array[0..DeviceHealthNameLength] of Char;
begin
  Action.Done := 0;
  Action.Text[0] := #0;
  if (Action.Action < DeviceHealthDiagnose) or (Action.Action > DeviceHealthClearDump) then
    Exit(ErrorInvalidArgument);
  if (Action.Action <> DeviceHealthDiagnose) and not Administrator then
    Exit(ErrorNotPermitted);
  Node := FindDeviceNode(Action.NodeId);
  if Node = nil then
    Exit(ErrorNotFound);
  CopyText(@Name[0], @Action.Name[0], SizeOf(Name));
  Reporter := FindHealthReporter(Node, @Name[0]);
  if Reporter = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  case Action.Action of
    DeviceHealthDiagnose:
      if DiagnoseHealthReporter(Reporter, @Action.Text[0], SizeOf(Action.Text)) then
        Action.Done := 1
      else
        CopyText(@Action.Text[0], 'no diagnose (or its driver does not run)', SizeOf(Action.Text));
    DeviceHealthDump:
      begin
        AcquireMutex(RoutinesLock);
        if not Reporter^.Counters.DumpHeld then
          TakeDumpLocked(Reporter, 'asked for by hand');
        if Reporter^.Counters.DumpHeld then
        begin
          CopyText(@Action.Text[0], @Reporter^.LastDump[0], SizeOf(Action.Text));
          Action.Done := 1;
        end
        else
          CopyText(@Action.Text[0], 'no dump (or its driver does not run)', SizeOf(Action.Text));
        ReleaseMutex(RoutinesLock);
        PublishState(Reporter);
      end;
    DeviceHealthRecover:
      if RecoverHealthReporterByHand(Reporter) then
        Action.Done := 1
      else
        CopyText(@Action.Text[0], 'not recovered (it is not in error, it has no recovery, or it failed)',
          SizeOf(Action.Text));
    DeviceHealthClearDump:
      begin
        AcquireMutex(RoutinesLock);
        ClearHealthDump(Reporter^.Counters);
        Reporter^.LastDump[0] := #0;
        ReleaseMutex(RoutinesLock);
        PublishState(Reporter);
        Action.Done := 1;
      end;
  end;
  Action.Text[High(Action.Text)] := #0;
end;

{ --- The thread ---------------------------------------------------------------- }

{ The first report due at Now, out of the queue; else the time until
  the next one (InfiniteTimeout: none). }
function TakeDue(Now: QWord; out Report: TPendingReport; out Wait: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Rest: LongInt;
begin
  Result := False;
  Wait := InfiniteTimeout;
  PreviousLevel := AcquireSpinLock(QueueLock);
  for Index := 0 to PendingCount - 1 do
    if Pending[Index].Due <= Now then
    begin
      Report := Pending[Index];
      for Rest := Index to PendingCount - 2 do
        Pending[Rest] := Pending[Rest + 1];
      Dec(PendingCount);
      Result := True;
      Break;
    end
    else if Pending[Index].Due - Now < Wait then
      Wait := Pending[Index].Due - Now;
  ReleaseSpinLock(QueueLock, PreviousLevel);
end;

procedure RunHealth(Context: Pointer);
var
  Report: TPendingReport;
  Wait: QWord;
begin
  repeat
    while TakeDue(UptimeMilliseconds, Report, Wait) do
      HandleReport(Report);
    WaitForEventWithOptions(Wake, Wait, False);
  until False;
end;

procedure InitializeHealthReporters;
var
  Previous: TLedgerOwner;
begin
  InitializeMutex(RoutinesLock);
  InitializeSpinLock(QueueLock);
  InitializeEvent(Wake, EventKindSynchronization, False);
  ReporterCount := 0;
  PendingCount := 0;
  InitializeFaultInjection;
  SetRecoveryHealthRoutines(@DumpNodeReporters, @NoteNodeOutcome);
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Started := CreateSystemThread(@RunHealth, nil, ThreadPriority, 'Health', False, ThreadStackBytes) <> nil;
  LeaveLedgerOwner(Previous);
end;

end.
