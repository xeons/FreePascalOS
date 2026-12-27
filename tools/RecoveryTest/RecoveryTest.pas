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
  Recovery's policies (migration phase 9, docs/architecture/
  driver-framework-recovery.md):
  - the ladder's budget (kernel/io/Io.RecoveryPolicy.pas): 3 recoveries
    in 10 minutes, 1, 2 and 4 s before each, the function's reset first
    and the bus's after, given up for good past the budget, the window
    sliding;
  - health reporters' counters (kernel/io/Io.HealthPolicy.pas) against
    Linux's net/devlink/health.c: devlink_health_report's abort on an
    unrecovered error or inside the grace period, the burst after a
    recovery, auto dump held until cleared, reporters without a
    recovery routine going to the ladder;
  - driver.inject='s reading (kernel/io/Io.FaultInjectionRules.pas).
}
program RecoveryTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Io.RecoveryPolicy,
  Io.HealthPolicy,
  Io.FaultInjectionRules;

var
  Failures: Integer;
  Passed: Integer;

procedure Check(Condition: Boolean; const What: string);
begin
  if Condition then
    Inc(Passed)
  else
  begin
    Inc(Failures);
    WriteLn('FAIL: ', What);
  end;
end;

procedure TestBudget;
var
  Budget: TRecoveryBudget;
  Decision: TRecoveryDecision;
  Now: QWord;
begin
  ResetRecoveryBudget(Budget);
  Now := 5000;
  Decision := DecideRecovery(Budget, Now);
  Check(Decision.Proceed and (Decision.Attempt = 1) and (Decision.DelayMilliseconds = 1000) and
    (Decision.Reset = RecoveryResetFunction), 'budget: the first recovery, 1 s, the function''s reset');
  NoteRecoveryOutcome(Budget, True);
  Decision := DecideRecovery(Budget, Now + 60000);
  Check(Decision.Proceed and (Decision.Attempt = 2) and (Decision.DelayMilliseconds = 2000) and
    (Decision.Reset = RecoveryResetBus), 'budget: the second, 2 s, the bus''s reset');
  Decision := DecideRecovery(Budget, Now + 120000);
  Check(Decision.Proceed and (Decision.Attempt = 3) and (Decision.DelayMilliseconds = 4000),
    'budget: the third, 4 s');
  Check(RecoveriesInWindow(Budget, Now + 120000) = 3, 'budget: three in the window');
  Decision := DecideRecovery(Budget, Now + 180000);
  Check(not Decision.Proceed and Budget.GaveUp, 'budget: the fourth in 10 minutes gives up');
  { Given up stays given up, however long after. }
  Decision := DecideRecovery(Budget, Now + 3600000);
  Check(not Decision.Proceed, 'budget: given up until reboot');
  Check((Budget.Total = 3) and (Budget.Succeeded = 1), 'budget: totals');
  { The system volume's node past its budget (migration phase 7): not
    given up, the longest delay and the bus's reset, each time. }
  Decision := DecideBeyondBudget(Budget);
  Check(Decision.Proceed and not Budget.GaveUp and (Decision.DelayMilliseconds = 4000) and
    (Decision.Reset = RecoveryResetBus) and (Decision.Attempt = RecoveryLimit) and (Budget.Total = 4),
    'budget: the system volume''s node is recovered past its budget');
  Decision := DecideRecovery(Budget, Now + 3600001);
  Check(Decision.Proceed, 'budget: and its next failure is recovered again (the old ones left the window)');

  { The window slides: a recovery 10 minutes old no longer counts. }
  ResetRecoveryBudget(Budget);
  DecideRecovery(Budget, 1000);
  DecideRecovery(Budget, 2000);
  DecideRecovery(Budget, 3000);
  Check(RecoveriesInWindow(Budget, 1000 + RecoveryWindowMilliseconds - 1) = 3, 'window: still three just before');
  Check(RecoveriesInWindow(Budget, 1000 + RecoveryWindowMilliseconds) = 2, 'window: the oldest leaves at 10 min');
  Decision := DecideRecovery(Budget, 1000 + RecoveryWindowMilliseconds);
  Check(Decision.Proceed and (Decision.Attempt = 3) and (Decision.DelayMilliseconds = 4000),
    'window: a recovery after the oldest left is the third');
  Check(not Budget.GaveUp, 'window: not given up');

  Check(not FailureAllowsStop(DeviceFailureCallHang), 'kinds: a call that did not return is not stopped');
  Check(FailureAllowsStop(DeviceFailureDriverFault), 'kinds: a fault unwound at its point is stopped');
  Check(FailureAllowsStop(DeviceFailureRequestHang), 'kinds: a hung request''s driver is stopped');
  Check(FailureWantsFreshModule(DeviceFailureDriverFault) and not FailureWantsFreshModule(DeviceFailureDeviceError),
    'kinds: a fault wants a fresh module, a device error not');
  Check(StrComp(DeviceFailureKindName(DeviceFailureRequestHang), 'a request did not complete in time') = 0, 'kinds: names');
end;

procedure TestHealth;
var
  Counters: THealthCounters;
  Action: THealthAction;
begin
  { A reporter with recover and dump, grace 1 s, no burst. }
  InitializeHealthCounters(Counters, True, True, 1000, 0);
  Action := DecideHealthReport(Counters, 10000);
  Check(Action.Recover and Action.Dump and not Action.Escalate and not Action.Aborted,
    'health: the first report dumps and recovers');
  NoteDumpTaken(Counters);
  Check(Counters.State = HealthStateError, 'health: error until recovered');
  Check(NoteHealthRecovery(Counters, True, 10010), 'health: the recovery worked');
  Check((Counters.State = HealthStateHealthy) and (Counters.RecoveryCount = 1) and (Counters.LastRecovery = 10010),
    'health: healthy, counted, stamped');
  { Inside the grace period: aborted, to the ladder; no second dump
    while one is held. }
  Action := DecideHealthReport(Counters, 10500);
  Check(Action.Aborted and Action.Escalate and not Action.Recover and not Action.Dump,
    'health: inside the grace period, aborted to the ladder');
  Check(Counters.ErrorCount = 2, 'health: errors counted');
  { An error not recovered: the next report aborts too (previous state
    error). }
  Action := DecideHealthReport(Counters, 50000);
  Check(Action.Aborted and Action.Escalate, 'health: still in error, aborted');
  NoteDeviceRecovered(Counters);
  ClearHealthDump(Counters);
  Action := DecideHealthReport(Counters, 60000);
  Check(Action.Recover and Action.Dump and not Action.Aborted, 'health: after the grace period, recovered again');
  Check(not NoteHealthRecovery(Counters, False, 60010), 'health: a recovery that failed goes to the ladder');
  Check(Counters.Escalations = 3, 'health: escalations counted');
  Check(MayRecoverByHand(Counters), 'health: recover by hand in error');

  { With a burst of 500 ms after the grace's start: a second error in
    the burst is recovered, its stamp kept. }
  InitializeHealthCounters(Counters, True, False, 1000, 500);
  DecideHealthReport(Counters, 20000);
  NoteHealthRecovery(Counters, True, 20000);
  Action := DecideHealthReport(Counters, 20300);
  Check(Action.Recover and not Action.Aborted and not Action.Dump, 'burst: a report in the burst is recovered');
  NoteHealthRecovery(Counters, True, 20310);
  Check(Counters.LastRecovery = 20000, 'burst: the burst''s first recovery stays the stamp');
  Action := DecideHealthReport(Counters, 20800);
  Check(Action.Aborted, 'burst: after the burst, inside the grace, aborted');
  Action := DecideHealthReport(Counters, 22000);
  Check(Action.Aborted, 'burst: the error not recovered aborts');

  { The first recovery soon after boot (before the burst period has
    gone by since 0) is stamped: the grace period counts from it. }
  InitializeHealthCounters(Counters, True, False, 1000, 500);
  DecideHealthReport(Counters, 200);
  NoteHealthRecovery(Counters, True, 300);
  Check(Counters.LastRecovery = 300, 'burst: the first recovery after boot is stamped');
  Action := DecideHealthReport(Counters, 1600);
  Check(Action.Aborted, 'burst: inside the burst and grace after the first recovery, aborted');

  { Without a recover routine: the grace is dropped (devlink refuses
    it), every report goes to the ladder. }
  InitializeHealthCounters(Counters, False, True, 1000, 500);
  Check((Counters.GraceMilliseconds = 0) and (Counters.BurstMilliseconds = 0), 'no recover: no grace, no burst');
  Action := DecideHealthReport(Counters, 1);
  Check(Action.Escalate and Action.Dump and not Action.Recover, 'no recover: to the ladder, dumped');
  Check(not MayRecoverByHand(Counters), 'no recover: nothing by hand');

  { Auto recover switched off by a person: dumped, nothing else. }
  InitializeHealthCounters(Counters, True, True, 0, 0);
  Counters.AutoRecover := False;
  Action := DecideHealthReport(Counters, 5);
  Check(Action.Dump and not Action.Recover and not Action.Escalate, 'auto recover off: dump only');
  Check(StrComp(HealthStateName(Counters.State), 'error') = 0, 'health: state name');
end;

procedure TestInjection;
var
  Sets: TInjectionSets;
  Found: PInjectionSet;
  Rule: PInjectionRule;
begin
  Check(ReadInjectionRules('nvme:request-lose=3,times=2;iwlwifi:report=firmware,delay=500', Sets),
    'inject: two drivers read');
  Check(Sets.Count = 2, 'inject: two sets');
  Found := FindInjectionSet(Sets, 'nvme');
  Check((Found <> nil) and (Found^.Times = 2) and (Found^.DelayMilliseconds = DefaultInjectionDelayMilliseconds),
    'inject: nvme''s times and default delay');
  Rule := FindInjectionRule(Found, InjectionRequestLose, InjectionRoutineNone);
  Check((Rule <> nil) and (Rule^.Count = 3), 'inject: request-lose=3');
  Found := FindInjectionSet(Sets, 'iwlwifi');
  Rule := FindInjectionRule(Found, InjectionReport, InjectionRoutineNone);
  Check((Rule <> nil) and (StrComp(@Rule^.Name[0], 'firmware') = 0) and (Found^.Times = 1) and
    (Found^.DelayMilliseconds = 500), 'inject: report=firmware, delay=500, once');
  Check(FindInjectionSet(Sets, 'nvm') = nil, 'inject: names match whole');

  Check(ReadInjectionRules('recovery-test:fault-in=start,hang-in=stop,fault-after=5,times=0', Sets),
    'inject: routines read');
  Found := FindInjectionSet(Sets, 'recovery-test');
  Check((FindInjectionRule(Found, InjectionFaultIn, InjectionRoutineStart) <> nil) and
    (FindInjectionRule(Found, InjectionHangIn, InjectionRoutineStop) <> nil) and
    (FindInjectionRule(Found, InjectionHangIn, InjectionRoutineStart) = nil) and (Found^.Times = 0),
    'inject: fault-in=start, hang-in=stop, every time');

  Check(ReadInjectionRules('virtio-rng:fault-in=thread,fault-in=deferred,fault-in=request,fault-in=health,' +
    'fault-in=class,alloc-fail=3,hang-in=remove', Sets), 'inject: every routine and alloc-fail read');
  Found := FindInjectionSet(Sets, 'virtio-rng');
  Check((Found^.RuleCount = 7) and (FindInjectionRule(Found, InjectionFaultIn, InjectionRoutineDeferred) <> nil) and
    (FindInjectionRule(Found, InjectionFaultIn, InjectionRoutineClass) <> nil) and
    (FindInjectionRule(Found, InjectionAllocFail, InjectionRoutineNone)^.Count = 3) and
    (FindInjectionRule(Found, InjectionHangIn, InjectionRoutineRemove) <> nil), 'inject: their rules');
  Check(ReadInjectionRules('e1000:hang-in=start', Sets) and
    (FindInjectionRule(FindInjectionSet(Sets, 'e1000'), InjectionHangIn, InjectionRoutineStart) <> nil),
    'inject: hang-in=start read (the last known good test hangs a start)');
  Check(not ReadInjectionRules('e1000:alloc-fail=0', Sets), 'inject: alloc-fail=0 refused');
  Check((InjectionRoutineOfCall('deferred call') = InjectionRoutineDeferred) and
    (InjectionRoutineOfCall('health dump') = InjectionRoutineHealth) and
    (InjectionRoutineOfCall('start') = InjectionRoutineStart) and
    (InjectionRoutineOfCall('remover') = InjectionRoutineNone), 'inject: calls named by their first word');

  Check(not ReadInjectionRules('xhci:bus-timeout=0;e1000e:bogus=1;virtio-net:fault-after=1000', Sets),
    'inject: refused parts reported');
  Check((Sets.Count = 1) and (FindInjectionSet(Sets, 'virtio-net') <> nil) and (Sets.Problem[0] <> #0),
    'inject: the valid part kept');
  Check(not ReadInjectionRules('nocolon', Sets) and (Sets.Count = 0), 'inject: NAME:RULES needed');
  Check(not ReadInjectionRules('a:fault-in=open', Sets), 'inject: unknown routine');
  Check(ReadInjectionRules('', Sets) and (Sets.Count = 0), 'inject: empty');
end;

begin
  Failures := 0;
  Passed := 0;
  TestBudget;
  TestHealth;
  TestInjection;
  WriteLn('recovery-host-test: ', Passed, ' passed, ', Failures, ' failed');
  if Failures > 0 then
    Halt(1);
end.
