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
    fault-in=,     the device manager's calls of StartDevice,
    hang-in=       StopDevice and RemoveDevice
    bus-timeout=   USB's transfers (Drivers.Xhci)

  Each set fires Times times (0: every time); each injection is logged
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
{ Takes one of the set's firings: False when its times are used up.
  Lock free; any level. }
function TakeInjectionFiring(InjectionSet: PInjectionSet): Boolean;
{ The log line of a firing. Passive or dispatch level. }
procedure SayInjection(Driver: PChar; Kind: TInjectionKind; Text: PChar);

implementation

uses
  Runtime.Atomic,
  Kernel.Options,
  Debug.Output;

const
  OptionTextLength = 512;

var
  Sets: TInjectionSets;
  Active: Boolean;
  Fired: array[0..MaximumInjectionSets - 1] of PtrUInt;
  Counted: array[0..MaximumInjectionSets - 1, 0..MaximumInjectionRules - 1] of Int64;

procedure InitializeFaultInjection;
var
  Text: array[0..OptionTextLength - 1] of Char;
  Index: LongInt;
begin
  Active := False;
  Sets.Count := 0;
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

function TakeInjectionFiring(InjectionSet: PInjectionSet): Boolean;
var
  Index: LongInt;
  Seen: PtrUInt;
begin
  if InjectionSet = nil then
    Exit(False);
  Index := SetIndex(InjectionSet);
  if InjectionSet^.Times = 0 then
    Exit(True);
  repeat
    Seen := AtomicLoad(Fired[Index]);
    if Seen >= InjectionSet^.Times then
      Exit(False);
  until AtomicCompareExchange(Fired[Index], Seen + 1, Seen) = Seen;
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
  RuleIndex := (PtrUInt(Rule) - PtrUInt(@InjectionSet^.Rules[0])) div SizeOf(TInjectionRule);
  Count := AtomicIncrement(Counted[SetIndex(InjectionSet), RuleIndex]);
  if (QWord(Count) mod Rule^.Count) <> 0 then
    Exit;
  Result := TakeInjectionFiring(InjectionSet);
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

end.
