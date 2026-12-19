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
  What to give the execlist ports next (docs/architecture/intel-graphics.md, "Submission"),
  decided from the contexts with unfinished work on an engine and what
  the ports hold - the policy of i915's execlists_dequeue, written for
  this driver's model, in which a context's ring always holds all its
  queued requests in order, so a port is "this context up to its tail"
  and nothing is ever unwound:

  - the wanted pair is the two runnable contexts first in (priority,
    order): higher priority first, then the one waiting longest;
  - an idle engine gets the wanted pair;
  - with a context active: if it is still first, it is resubmitted (a
    lite restore) only when its tail or the second's moved or the second
    port can be filled or changed; if another context comes first, the pair is
    submitted as a preemption (preemption on) - a higher priority, or
    the active one's timeslice ended and it was moved behind the others
    of its priority (Rotate);
  - a timeslice is wanted while another runnable context has the active
    one's priority.

  Options narrow it: one port only (pairs off), no preemption (a running
  context keeps the engine until it completes; only an idle or finishing
  engine gets new contexts). Pure: tested on the host.
}
unit Drivers.IntelExeclistPlanner;

{$mode objfpc}

interface

const
  MaximumPlannedContexts = 32;

type
  TPlannedContext = record
    Id: LongWord;
    { Higher runs first. }
    Priority: LongInt;
    { Lower waited longer (Rotate gives a new, highest order). }
    Order: QWord;
    { The ring's tail with all its queued requests, and the tail last
      given to the engine (-1: never). }
    Tail: LongWord;
    SubmittedTail: Int64;
  end;

  TExeclistPlanInput = record
    Contexts: array[0..MaximumPlannedContexts - 1] of TPlannedContext;
    Count: LongInt;
    { What the engine holds: a submission not yet taken, the active
      context (0: none) and the one in the port after it (0: none). }
    PendingSubmission: Boolean;
    ActiveId: LongWord;
    NextId: LongWord;
    { The options. }
    PairsAllowed: Boolean;
    PreemptionAllowed: Boolean;
  end;

  TExeclistPlanAction = (PlanNothing, PlanSubmit);

  TExeclistPlan = record
    Action: TExeclistPlanAction;
    { Indices into the input's Contexts. }
    Ports: array[0..1] of LongInt;
    PortCount: LongInt;
    { The submission takes the engine from a context still running. }
    Preempts: Boolean;
    { A timeslice should run (another runnable context has the first
      port's priority). }
    WantsTimeslice: Boolean;
  end;

{ Decides the next submission. }
procedure PlanExeclists(const Input: TExeclistPlanInput; out Plan: TExeclistPlan);
{ The index of the context with Id in the input, -1 if none. }
function FindPlannedContext(const Input: TExeclistPlanInput; Id: LongWord): LongInt;

implementation

function FindPlannedContext(const Input: TExeclistPlanInput; Id: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Input.Count - 1 do
    if Input.Contexts[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

{ Whether context A comes before B. }
function Before(const A, B: TPlannedContext): Boolean;
begin
  if A.Priority <> B.Priority then
    Result := A.Priority > B.Priority
  else
    Result := A.Order < B.Order;
end;

{ The first context in (priority, order) other than Excluded (-1: none). }
function FirstExcept(const Input: TExeclistPlanInput; Excluded: LongInt): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  for Index := 0 to Input.Count - 1 do
    if (Index <> Excluded) and ((Result < 0) or Before(Input.Contexts[Index], Input.Contexts[Result])) then
      Result := Index;
end;

function HasEqualRival(const Input: TExeclistPlanInput; First: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Input.Count - 1 do
    if (Index <> First) and (Input.Contexts[Index].Priority >= Input.Contexts[First].Priority) then
      Exit(True);
  Result := False;
end;

procedure SetPorts(var Plan: TExeclistPlan; First, Second: LongInt);
begin
  Plan.Action := PlanSubmit;
  Plan.Ports[0] := First;
  Plan.Ports[1] := Second;
  if Second >= 0 then
    Plan.PortCount := 2
  else
    Plan.PortCount := 1;
end;

procedure PlanExeclists(const Input: TExeclistPlanInput; out Plan: TExeclistPlan);
var
  First: LongInt;
  Second: LongInt;
  Active: LongInt;
  NextIndex: LongInt;
begin
  Plan.Action := PlanNothing;
  Plan.Ports[0] := -1;
  Plan.Ports[1] := -1;
  Plan.PortCount := 0;
  Plan.Preempts := False;
  Plan.WantsTimeslice := False;
  if Input.Count = 0 then
    Exit;
  Active := -1;
  if Input.ActiveId <> 0 then
    Active := FindPlannedContext(Input, Input.ActiveId);
  First := FirstExcept(Input, -1);
  { Without preemption a running context keeps the first port. }
  if not Input.PreemptionAllowed and (Active >= 0) then
    First := Active;
  Second := -1;
  if Input.PairsAllowed then
    Second := FirstExcept(Input, First);
  Plan.WantsTimeslice := Input.PreemptionAllowed and HasEqualRival(Input, First);
  { The engine has not taken the last submission: wait for it. }
  if Input.PendingSubmission then
    Exit;
  if Active < 0 then
  begin
    { Idle, or finishing a context that has nothing left. A port still
      holding a context with work (ELSP[1] after a finished ELSP[0]) is
      the active one in the CSB's view only once it switched; until
      then, resubmitting the pair is harmless. }
    SetPorts(Plan, First, Second);
    Exit;
  end;
  if First <> Active then
  begin
    SetPorts(Plan, First, Second);
    Plan.Preempts := True;
    Exit;
  end;
  { The active context is still first. }
  NextIndex := -1;
  if Input.NextId <> 0 then
    NextIndex := FindPlannedContext(Input, Input.NextId);
  if (Input.Contexts[Active].SubmittedTail <> Input.Contexts[Active].Tail) or (Second <> NextIndex) or
     ((Second >= 0) and (Input.Contexts[Second].SubmittedTail <> Input.Contexts[Second].Tail)) then
    SetPorts(Plan, First, Second);
end;

end.
