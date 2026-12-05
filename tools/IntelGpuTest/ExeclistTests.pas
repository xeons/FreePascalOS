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

{ Execlists on the host: the CSB's decoding and the ports it moves, the
  planner's choices (pairs, lite restores, preemption, timeslices, the
  options), the preemption busy-wait in the breadcrumb, and the check of
  a saved default image. }
unit ExeclistTests;

{$mode objfpc}

interface

procedure RunExeclistTests;

implementation

uses
  SysUtils,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelContextImage,
  Drivers.IntelContextStatus,
  Drivers.IntelExeclistPlanner,
  IntelTestSupport;

{ A Gen12 CSB entry: switched to To (7FFh idle), away from Away. }
function Entry(ToId, AwayId: LongWord; NewQueue: Boolean): QWord;
var
  Low: LongWord;
begin
  Low := (ToId and $7FF) shl 15;
  if NewQueue then
    Low := Low or 1;
  Result := (QWord((AwayId and $7FF) shl 15) shl 32) or Low;
end;

procedure RunCsbTests;
var
  Ports: TExeclistPorts;
begin
  Check(CsbIsPromotion(Entry(5, $7FF, False)), 'idle to a context is a promotion');
  Check(CsbIsPromotion(Entry(6, 5, True)), 'a switch to a new queue (preemption) is a promotion');
  Check(CsbIsPromotion(Entry(5, 5, True)), 'a lite restore is a promotion');
  Check(not CsbIsPromotion(Entry($7FF, 5, False)), 'a context to idle is a completion');
  Check(not CsbIsPromotion(Entry(6, 5, False)), 'port 0 done, port 1 runs: a completion');
  CheckNumber(CsbToContextId(Entry(9, 3, False)), 9, 'the id switched to');
  CheckNumber(CsbAwayContextId(Entry(9, 3, False)), 3, 'the id switched away from');
  ResetExeclistPorts(Ports);
  Check(ExeclistPortsIdle(Ports), 'reset ports are idle');
  Check(ApplyCsbEntry(Ports, Entry(5, $7FF, False)) = CsbUnexpected, 'a promotion with nothing pending does not fit');
  ResetExeclistPorts(Ports);
  NoteExeclistSubmission(Ports, [5, 6], 2);
  Check(not ExeclistPortsIdle(Ports), 'a pending pair is not idle');
  CheckNumber(ActiveExeclistContext(Ports), 0, 'nothing active before the engine takes it');
  Check(ApplyCsbEntry(Ports, Entry(5, $7FF, False)) = CsbPromoted, 'the pair taken');
  CheckNumber(ActiveExeclistContext(Ports), 5, 'port 0 active');
  Check(ExeclistContextInflight(Ports, 6), 'port 1 in flight');
  Check(ApplyCsbEntry(Ports, Entry(6, 5, False)) = CsbCompleted, 'port 0 done');
  CheckNumber(ActiveExeclistContext(Ports), 6, 'port 1 active');
  Check(not ExeclistContextInflight(Ports, 5), 'port 0 no longer in flight');
  { A preemption: 7 over 6. }
  NoteExeclistSubmission(Ports, [7, 6], 2);
  Check(ApplyCsbEntry(Ports, Entry(7, 6, True)) = CsbPromoted, 'the preempting pair taken');
  CheckNumber(ActiveExeclistContext(Ports), 7, 'the preempting context active');
  Check(ApplyCsbEntry(Ports, Entry(6, 7, False)) = CsbCompleted, 'it completes');
  Check(ApplyCsbEntry(Ports, Entry($7FF, 6, False)) = CsbCompleted, 'the preempted one completes');
  Check(ExeclistPortsIdle(Ports), 'idle after both');
  Check(ApplyCsbEntry(Ports, Entry($7FF, 6, False)) = CsbUnexpected, 'a completion with nothing active does not fit');
  CheckNumber(Ports.Promotions, 2, 'promotions counted');
end;

procedure AddContext(var Input: TExeclistPlanInput; Id: LongWord; Priority: LongInt; Order: QWord; Tail: LongWord;
  SubmittedTail: Int64);
begin
  Input.Contexts[Input.Count].Id := Id;
  Input.Contexts[Input.Count].Priority := Priority;
  Input.Contexts[Input.Count].Order := Order;
  Input.Contexts[Input.Count].Tail := Tail;
  Input.Contexts[Input.Count].SubmittedTail := SubmittedTail;
  Inc(Input.Count);
end;

procedure StartInput(out Input: TExeclistPlanInput);
begin
  Input.Count := 0;
  Input.PendingSubmission := False;
  Input.ActiveId := 0;
  Input.NextId := 0;
  Input.PairsAllowed := True;
  Input.PreemptionAllowed := True;
end;

function PortId(const Input: TExeclistPlanInput; const Plan: TExeclistPlan; Port: LongInt): LongWord;
begin
  if (Port >= Plan.PortCount) or (Plan.Ports[Port] < 0) then
    Exit(0);
  Result := Input.Contexts[Plan.Ports[Port]].Id;
end;

procedure RunPlannerTests;
var
  Input: TExeclistPlanInput;
  Plan: TExeclistPlan;
begin
  StartInput(Input);
  PlanExeclists(Input, Plan);
  Check(Plan.Action = PlanNothing, 'nothing runnable: nothing to do');
  { An idle engine gets the first two by priority, then age. }
  AddContext(Input, 1, 1, 10, $100, -1);
  AddContext(Input, 2, 2, 11, $200, -1);
  AddContext(Input, 3, 1, 9, $300, -1);
  PlanExeclists(Input, Plan);
  Check(Plan.Action = PlanSubmit, 'an idle engine is given work');
  CheckNumber(PortId(Input, Plan, 0), 2, 'the highest priority first');
  CheckNumber(PortId(Input, Plan, 1), 3, 'then the oldest of the next priority');
  Check(not Plan.Preempts, 'no preemption from idle');
  Check(Plan.WantsTimeslice = False, 'no rival of the first''s priority');
  { Pending: wait. }
  Input.PendingSubmission := True;
  PlanExeclists(Input, Plan);
  Check(Plan.Action = PlanNothing, 'a submission not yet taken: wait');
  Input.PendingSubmission := False;
  { 2 runs with 3 next, nothing changed: nothing to do. }
  Input.ActiveId := 2;
  Input.NextId := 3;
  Input.Contexts[1].SubmittedTail := $200;
  Input.Contexts[2].SubmittedTail := $300;
  PlanExeclists(Input, Plan);
  Check(Plan.Action = PlanNothing, 'the ports hold what is wanted');
  { New work for the active context: a lite restore of the same pair. }
  Input.Contexts[1].Tail := $280;
  PlanExeclists(Input, Plan);
  Check((Plan.Action = PlanSubmit) and not Plan.Preempts, 'a lite restore when the active tail moves');
  CheckNumber(PortId(Input, Plan, 0), 2, 'the active context stays first');
  Input.Contexts[1].SubmittedTail := $280;
  { New work for the second: resubmitted too. }
  Input.Contexts[2].Tail := $380;
  PlanExeclists(Input, Plan);
  Check(Plan.Action = PlanSubmit, 'resubmitted when the second''s tail moves');
  Input.Contexts[2].SubmittedTail := $380;
  { A higher priority arrives: preemption. }
  AddContext(Input, 4, 3, 12, $400, -1);
  PlanExeclists(Input, Plan);
  Check((Plan.Action = PlanSubmit) and Plan.Preempts, 'a higher priority preempts');
  CheckNumber(PortId(Input, Plan, 0), 4, 'the higher priority first');
  CheckNumber(PortId(Input, Plan, 1), 2, 'the preempted context second');
  { Without preemption, the active context keeps the engine. }
  Input.PreemptionAllowed := False;
  PlanExeclists(Input, Plan);
  Check(Plan.Action = PlanSubmit, 'without preemption the second port changes');
  CheckNumber(PortId(Input, Plan, 0), 2, 'the running context stays first without preemption');
  CheckNumber(PortId(Input, Plan, 1), 4, 'the higher priority waits in the second port');
  Check(not Plan.Preempts and not Plan.WantsTimeslice, 'no preemption, no timeslice');
  Input.PreemptionAllowed := True;
  { One port only. }
  Input.PairsAllowed := False;
  Input.ActiveId := 0;
  Input.NextId := 0;
  PlanExeclists(Input, Plan);
  CheckNumber(Plan.PortCount, 1, 'one port only');
  Input.PairsAllowed := True;
  { Timeslices: two of one priority. }
  StartInput(Input);
  AddContext(Input, 1, 1, 1, $100, $100);
  AddContext(Input, 2, 1, 2, $200, $200);
  Input.ActiveId := 1;
  Input.NextId := 2;
  PlanExeclists(Input, Plan);
  Check(Plan.WantsTimeslice, 'equal priorities want a timeslice');
  Check(Plan.Action = PlanNothing, 'until it ends, nothing changes');
  { The timeslice ended: 1 moved behind 2. }
  Input.Contexts[0].Order := 3;
  PlanExeclists(Input, Plan);
  Check((Plan.Action = PlanSubmit) and Plan.Preempts, 'the rotated pair preempts');
  CheckNumber(PortId(Input, Plan, 0), 2, 'the other context of the priority runs');
  CheckNumber(PortId(Input, Plan, 1), 1, 'the rotated one waits second');
  { A lower priority never wants a timeslice over a higher one. }
  StartInput(Input);
  AddContext(Input, 1, 2, 1, $100, $100);
  AddContext(Input, 2, 1, 2, $200, $200);
  Input.ActiveId := 1;
  Input.NextId := 2;
  PlanExeclists(Input, Plan);
  Check(not Plan.WantsTimeslice, 'no timeslice for a lower priority');
  { The active context finished (no longer runnable): the next pair. }
  StartInput(Input);
  AddContext(Input, 2, 1, 2, $200, $200);
  Input.ActiveId := 1;
  Input.NextId := 2;
  PlanExeclists(Input, Plan);
  Check((Plan.Action = PlanSubmit) and not Plan.Preempts, 'a finished active context: the next is given');
  CheckNumber(PortId(Input, Plan, 0), 2, 'the waiting context first');
end;

procedure RunBreadcrumbTests;
var
  Buffer: array[0..63] of LongWord;
  Writer: TRingWriter;
begin
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitBreadcrumb(Writer, IntelCopyClass, $00801000, 5, $008000C8);
  CheckNumber(Writer.Count, 8 + 10, 'the copy breadcrumb with the busy-wait');
  CheckNumber(Writer.Count and 1, 0, 'an even number of dwords');
  CheckNumber(Buffer[10], MiArbCheck, 'gen12_emit_preempt_busywait''s MI_ARB_CHECK');
  CheckNumber(Buffer[11], $0E00C003 or $400000, 'MI_SEMAPHORE_WAIT_TOKEN | GLOBAL_GTT | POLL | SAD_EQ_SDD');
  CheckNumber(Buffer[12], 0, 'waiting for 0');
  CheckNumber(Buffer[13], $008000C8, 'on the preemption dword');
  CheckNumber(Buffer[16], MiArbCheck, 'the padding''s arbitration point');
end;

procedure RunDefaultImageTests;
var
  State: TRegisterState;
begin
  LayOutRegisterState(State, IntelRenderClass, RenderEngineBase);
  InitializeRegisterState(State, $1000, 32768, 0, True);
  Check(not SavedImageIsValid(@State[0], RenderEngineBase, $40), 'a laid-out image is not a saved one');
  State[ContextRingHead] := $40 or ($3 shl 21);
  Check(SavedImageIsValid(@State[0], RenderEngineBase, $40), 'RING_HEAD at the ring''s end (wrap count aside)');
  State[1] := 0;
  Check(not SavedImageIsValid(@State[0], RenderEngineBase, $40), 'no LRI header: not saved');
end;

procedure RunExeclistTests;
begin
  RunCsbTests;
  RunPlannerTests;
  RunBreadcrumbTests;
  RunDefaultImageTests;
end;

end.
