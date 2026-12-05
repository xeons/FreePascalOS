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
  How the task manager changes the way processes are scheduled: their
  priority class (CallSetPriorityClass: a user's own processes up to
  Normal, or up to the task manager's own class; root any), the quality
  of service of all their threads or one thread
  (CallSetProcessThreadQos), and - through the shared dialogs of
  libsystempanels - their affinity, a real-time policy and their
  scheduling group. The kernel decides who may; what it refuses is said
  in one message box naming each process and why.
}
unit TaskManager.SchedulingActions;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Windowing.Windows,
  TaskManager.Targets;

const
  PriorityClassCaptions: array[PriorityClassIdle..PriorityClassSystem] of string = ('&Idle', '&Background',
    '&Normal', 'I&nteractive', '&System');
  QosCaptions: array[ThreadQosInteractive..ThreadQosMaintenance] of string = ('&Interactive', '&Responsive',
    '&Default', '&Utility', '&Background', '&Maintenance');

procedure SetTargetsPriorityClass(Owner: TWindow; const Targets: TProcessTargets; PriorityClass: LongWord);
{ ThreadId: AllThreadsOfProcess for every thread of each target. }
procedure SetTargetsQos(Owner: TWindow; const Targets: TProcessTargets; ThreadId: QWord; Qos: LongWord);
procedure SetTargetAffinity(Owner: TWindow; const Target: TProcessTarget);
procedure SetTargetRealTime(Owner: TWindow; const Target: TProcessTarget; ThreadId: QWord);
procedure MoveTargetToGroup(Owner: TWindow; const Target: TProcessTarget; CurrentGroup: LongWord);

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Threads,
  Sys.Errors,
  Controls.MessageBoxes,
  SystemPanels.SchedulingText,
  SystemPanels.AffinityDialog,
  SystemPanels.RealTimeDialog,
  SystemPanels.GroupDialog,
  TaskManager.Output;

const
  ProgramName = 'Task Manager';

procedure NoteFailure(var Failures: string; const Target: TProcessTarget; Error: LongInt);
var
  Line: string;
begin
  Line := Describe(Target) + ': ' + SchedulingErrorText(Error);
  Say('error ' + Line);
  if Failures <> '' then
    Failures := Failures + #10;
  Failures := Failures + Line;
end;

procedure ReportFailures(Owner: TWindow; const What, Failures: string);
begin
  if Failures <> '' then
    ShowMessageBox(ProgramName, What + #10#10 + Failures, MessageOk, SignError, Owner);
end;

procedure SetTargetsPriorityClass(Owner: TWindow; const Targets: TProcessTargets; PriorityClass: LongWord);
var
  Index: LongInt;
  Status: Int64;
  Failures: string;
begin
  Failures := '';
  for Index := 0 to High(Targets) do
  begin
    Status := SystemCall(CallSetPriorityClass, Targets[Index].ProcessId, PriorityClass, 0, 0, 0, 0);
    if Status >= 0 then
      Say('priority-class ' + IntToStr(Targets[Index].ProcessId) + ' ' + PriorityClassName(PriorityClass))
    else
      NoteFailure(Failures, Targets[Index], LongInt(-Status));
  end;
  ReportFailures(Owner, 'Could not change the priority class of these'#10 +
    '(above Normal: only an administrator, or up to the task manager''s own class):', Failures);
end;

procedure SetTargetsQos(Owner: TWindow; const Targets: TProcessTargets; ThreadId: QWord; Qos: LongWord);
var
  Index: LongInt;
  Status: Int64;
  Failures: string;
begin
  Failures := '';
  for Index := 0 to High(Targets) do
  begin
    Status := SetProcessThreadQos(Targets[Index].ProcessId, ThreadId, Qos);
    if Status >= 0 then
      Say('qos ' + IntToStr(Targets[Index].ProcessId) + ' ' + IntToStr(ThreadId) + ' ' + QosName(Qos))
    else
      NoteFailure(Failures, Targets[Index], LongInt(-Status));
  end;
  ReportFailures(Owner, 'Could not change the quality of service of these:', Failures);
end;

procedure SetTargetAffinity(Owner: TWindow; const Target: TProcessTarget);
begin
  SetAffinityWithDialog(Owner, Target.ProcessId, Target.Name);
end;

procedure SetTargetRealTime(Owner: TWindow; const Target: TProcessTarget; ThreadId: QWord);
var
  Threads: TThreadSchedulingList;
  Current: TAbiThreadSchedulingDetails;
  Index: LongInt;
begin
  Current := Default(TAbiThreadSchedulingDetails);
  if ListThreadScheduling(Target.ProcessId, Threads) = 0 then
  begin
    if Length(Threads) > 0 then
      Current := Threads[0];
    for Index := 0 to High(Threads) do
      if Threads[Index].ThreadId = ThreadId then
        Current := Threads[Index];
  end;
  SetRealTimeWithDialog(Owner, Target.ProcessId, ThreadId, Target.Name, Current);
end;

procedure MoveTargetToGroup(Owner: TWindow; const Target: TProcessTarget; CurrentGroup: LongWord);
begin
  MoveProcessWithDialog(Owner, Target.ProcessId, Target.Name, CurrentGroup);
end;

end.
