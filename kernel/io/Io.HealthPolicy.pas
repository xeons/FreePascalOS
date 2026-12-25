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
  What a health reporter does with a report (docs/architecture/driver-
  framework-recovery.md, "Health reporters"), as Linux's devlink health
  (net/devlink/health.c: devlink_health_report,
  devlink_health_recover_abort, devlink_health_reporter_recovery_done,
  devlink_health_do_dump), pure so that make recovery-host-test checks
  it:

  - every report counts an error and puts the reporter in the error
    state;
  - with auto-recover, the recovery is aborted when the error before was
    never recovered, or when the last recovery is less than the grace
    period (plus the burst period) ago, unless still inside the burst
    period that began with the first recovery of a burst;
  - with auto-dump, a dump is taken unless one is held already (the
    first failure's is the one kept, as Linux keeps dump_fmsg until it
    is cleared), before any recovery;
  - a recovery that worked counts, puts the reporter back to healthy and
    stamps the time (not inside a burst: the burst's first stamp stays).

  Where this differs from devlink, by the design: a report that devlink
  would abort, a reporter without a recovery routine, and a recovery
  that failed all go on to the device's recovery ladder (Linux leaves
  the device as it is). Auto-recover off (a person's choice) only dumps.
  Defaults as devlink's: auto-recover when there is a recovery routine,
  auto-dump when there is a dump routine.
}
unit Io.HealthPolicy;

{$mode objfpc}

interface

type
  THealthState = (HealthStateHealthy, HealthStateError);

  THealthCounters = record
    State: THealthState;
    ErrorCount: QWord;
    RecoveryCount: QWord;
    { When the last recovery (the burst's first) was done; 0: never. }
    LastRecovery: QWord;
    GraceMilliseconds: QWord;
    BurstMilliseconds: QWord;
    AutoRecover: Boolean;
    AutoDump: Boolean;
    HasRecover: Boolean;
    HasDump: Boolean;
    { A dump is held (cleared by a person, or when the reporter goes). }
    DumpHeld: Boolean;
    { Reports that went on to the recovery ladder. }
    Escalations: QWord;
  end;

  THealthAction = record
    { Run Dump now and keep it. }
    Dump: Boolean;
    { Run Recover now. }
    Recover: Boolean;
    { Go to the device's recovery ladder (now, or if Recover fails). }
    Escalate: Boolean;
    { Linux's -ECANCELED: inside the grace period, or the last error not
      recovered. }
    Aborted: Boolean;
  end;

procedure InitializeHealthCounters(out Counters: THealthCounters; HasRecover, HasDump: Boolean;
  GraceMilliseconds, BurstMilliseconds: QWord);
{ A report at Now: the counts changed and what to do. }
function DecideHealthReport(var Counters: THealthCounters; Now: QWord): THealthAction;
{ Recover ran at Now: Worked says whether it did. False: go on to the
  ladder. }
function NoteHealthRecovery(var Counters: THealthCounters; Worked: Boolean; Now: QWord): Boolean;
{ A recovery a person asked for (drivers health NODE recover): runs
  only in the error state, as devlink_health_reporter_recover. }
function MayRecoverByHand(var Counters: THealthCounters): Boolean;
procedure NoteDumpTaken(var Counters: THealthCounters);
procedure ClearHealthDump(var Counters: THealthCounters);
{ The device's ladder brought it back: the reporter is healthy again
  (its counts kept). }
procedure NoteDeviceRecovered(var Counters: THealthCounters);
function HealthStateName(State: THealthState): PChar;

implementation

procedure InitializeHealthCounters(out Counters: THealthCounters; HasRecover, HasDump: Boolean;
  GraceMilliseconds, BurstMilliseconds: QWord);
begin
  Counters.State := HealthStateHealthy;
  Counters.ErrorCount := 0;
  Counters.RecoveryCount := 0;
  Counters.LastRecovery := 0;
  { devlink refuses a grace period without a recovery routine, and a
    burst without a grace period. }
  if not HasRecover then
    GraceMilliseconds := 0;
  if GraceMilliseconds = 0 then
    BurstMilliseconds := 0;
  Counters.GraceMilliseconds := GraceMilliseconds;
  Counters.BurstMilliseconds := BurstMilliseconds;
  Counters.AutoRecover := HasRecover;
  Counters.AutoDump := HasDump;
  Counters.HasRecover := HasRecover;
  Counters.HasDump := HasDump;
  Counters.DumpHeld := False;
  Counters.Escalations := 0;
end;

{ devlink_health_reporter_in_burst: Now before LastRecovery + burst.
  Never before the first recovery (devlink's last_recovery_ts of 0 is
  long before jiffies; here a clock in milliseconds since boot would
  put the first burst-period after boot inside a burst, and the first
  recovery would go unstamped). }
function InBurst(const Counters: THealthCounters; Now: QWord): Boolean;
begin
  Result := (Counters.BurstMilliseconds > 0) and (Counters.LastRecovery <> 0) and
    (Now < Counters.LastRecovery + Counters.BurstMilliseconds);
end;

{ devlink_health_recover_abort. }
function RecoverAbort(const Counters: THealthCounters; PreviousState: THealthState; Now: QWord): Boolean;
begin
  Result := False;
  if not Counters.AutoRecover then
    Exit;
  if PreviousState <> HealthStateHealthy then
    Exit(True);
  if InBurst(Counters, Now) then
    Exit;
  if (Counters.LastRecovery <> 0) and (Counters.RecoveryCount > 0) and
     (Now < Counters.LastRecovery + Counters.BurstMilliseconds + Counters.GraceMilliseconds) then
    Result := True;
end;

function DecideHealthReport(var Counters: THealthCounters; Now: QWord): THealthAction;
var
  PreviousState: THealthState;
begin
  Result.Dump := False;
  Result.Recover := False;
  Result.Escalate := False;
  Result.Aborted := False;
  Inc(Counters.ErrorCount);
  PreviousState := Counters.State;
  Counters.State := HealthStateError;
  if RecoverAbort(Counters, PreviousState, Now) then
  begin
    Result.Aborted := True;
    { The dump of what may be a new failure is still wanted. }
    Result.Dump := Counters.AutoDump and Counters.HasDump and not Counters.DumpHeld;
    Result.Escalate := True;
    Inc(Counters.Escalations);
    Exit;
  end;
  Result.Dump := Counters.AutoDump and Counters.HasDump and not Counters.DumpHeld;
  if not Counters.AutoRecover then
  begin
    { Without a routine of its own the device's ladder is the recovery;
      with one switched off by a person, nothing is done. }
    if not Counters.HasRecover then
    begin
      Result.Escalate := True;
      Inc(Counters.Escalations);
    end;
    Exit;
  end;
  Result.Recover := True;
end;

function NoteHealthRecovery(var Counters: THealthCounters; Worked: Boolean; Now: QWord): Boolean;
begin
  Result := Worked;
  if not Worked then
  begin
    Inc(Counters.Escalations);
    Exit;
  end;
  Inc(Counters.RecoveryCount);
  if not InBurst(Counters, Now) then
    Counters.LastRecovery := Now;
  { A clock that starts at 0 still marks a recovery. }
  if Counters.LastRecovery = 0 then
    Counters.LastRecovery := 1;
  Counters.State := HealthStateHealthy;
end;

function MayRecoverByHand(var Counters: THealthCounters): Boolean;
begin
  Result := Counters.HasRecover and (Counters.State = HealthStateError);
end;

procedure NoteDumpTaken(var Counters: THealthCounters);
begin
  Counters.DumpHeld := True;
end;

procedure ClearHealthDump(var Counters: THealthCounters);
begin
  Counters.DumpHeld := False;
end;

procedure NoteDeviceRecovered(var Counters: THealthCounters);
begin
  Counters.State := HealthStateHealthy;
end;

function HealthStateName(State: THealthState): PChar;
begin
  if State = HealthStateHealthy then
    Result := 'healthy'
  else
    Result := 'error';
end;

end.
