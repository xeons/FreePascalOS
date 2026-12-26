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
  The rules of driver.inject= (docs/architecture/driver-framework-
  recovery.md, "Checking mode and fault injection"), read from the
  kernel option's text; pure, so that make recovery-host-test checks
  the reading.

    driver.inject=NAME:RULE[,RULE...][;NAME:RULE...]

  NAME is a driver's name. The rules built (the injection points are in
  the KPI and the frameworks, so drivers carry no test code):

    report=REPORTER    the driver's health reporter of that name fires
    fault-after=N      a deliberate fault in the driver's context, in the
                       device queue's call that gives the driver its
                       Nth request
    fault-in=ROUTINE   a deliberate fault in the driver's context, as the
                       first thing the call does under its recovery
                       point: start, stop, remove (the device manager's
                       calls), request (a device queue's start of a
                       request), thread (a thread the driver made),
                       deferred (a deferred call it queued), health (its
                       health reporters' routines), class (its class
                       devices' describe and store)
    hang-in=ROUTINE    the routine (start, stop, remove) never returns;
                       stop and remove have deadlines, a start has none
                       (as Linux's probe), so a start that hangs holds up
                       what waits for it (the last known good test)
    alloc-fail=N       the driver's Nth kernel heap allocation (one made
                       while its node is the ledger owner) fails
    request-lose=N     the Nth request a device queue gives the driver
                       is never given (it hangs in the driver)
    bus-timeout=N      the Nth USB transfer of the driver's device is
                       never completed (it times out)
    times=T            how often each of the set's rules fires (default
                       1; 0: every time it applies)
    delay=MS           how long after the start (report=) it fires
                       (default 2000)

  Unknown rules and malformed numbers make the set invalid: nothing of
  it is used, and the reader says why.
}
unit Io.FaultInjectionRules;

{$mode objfpc}

interface

const
  MaximumInjectionSets = 8;
  MaximumInjectionRules = 8;
  InjectionNameLength = 32;
  DefaultInjectionDelayMilliseconds = 2000;

type
  TInjectionKind = (
    InjectionNone,
    InjectionReport,
    InjectionFaultAfter,
    InjectionFaultIn,
    InjectionHangIn,
    InjectionRequestLose,
    InjectionBusTimeout,
    InjectionAllocFail);

  { The calls fault-in= and hang-in= name. }
  TInjectionRoutine = (InjectionRoutineNone, InjectionRoutineStart, InjectionRoutineStop,
    InjectionRoutineRemove, InjectionRoutineRequest, InjectionRoutineThread, InjectionRoutineDeferred,
    InjectionRoutineHealth, InjectionRoutineClass);

  TInjectionRule = record
    Kind: TInjectionKind;
    { fault-after, request-lose, bus-timeout. }
    Count: QWord;
    Routine: TInjectionRoutine;
    { report=. }
    Name: array[0..InjectionNameLength - 1] of Char;
  end;

  TInjectionSet = record
    Driver: array[0..InjectionNameLength - 1] of Char;
    RuleCount: LongInt;
    Rules: array[0..MaximumInjectionRules - 1] of TInjectionRule;
    { 0: every time. }
    Times: QWord;
    DelayMilliseconds: QWord;
  end;
  PInjectionSet = ^TInjectionSet;
  PInjectionRule = ^TInjectionRule;

  TInjectionSets = record
    Count: LongInt;
    Sets: array[0..MaximumInjectionSets - 1] of TInjectionSet;
    { Why the text was not all taken (empty: it was). }
    Problem: array[0..63] of Char;
  end;

{ Reads Text into Sets; False if any part was refused (Problem says
  which; the valid sets are kept). }
function ReadInjectionRules(Text: PChar; out Sets: TInjectionSets): Boolean;
function FindInjectionSet(var Sets: TInjectionSets; Driver: PChar): PInjectionSet;
{ The set's rule of Kind (and for fault-in and hang-in of Routine), nil
  if none. }
function FindInjectionRule(InjectionSet: PInjectionSet; Kind: TInjectionKind;
  Routine: TInjectionRoutine): PInjectionRule;
function InjectionKindName(Kind: TInjectionKind): PChar;
{ The routine a recovery point's call names (its first word: "start",
  "deferred call", "health dump"); InjectionRoutineNone if none. }
function InjectionRoutineOfCall(What: PChar): TInjectionRoutine;

implementation

function TextLengthOf(Text: PChar): LongInt;
begin
  Result := 0;
  while Text[Result] <> #0 do
    Inc(Result);
end;

function SameText(First: PChar; FirstLength: LongInt; Second: PChar): Boolean;
var
  Index: LongInt;
begin
  Index := 0;
  while (Index < FirstLength) and (Second[Index] <> #0) do
  begin
    if First[Index] <> Second[Index] then
      Exit(False);
    Inc(Index);
  end;
  Result := (Index = FirstLength) and (Second[Index] = #0);
end;

procedure CopyPart(Destination: PChar; Capacity: LongInt; Source: PChar; Length: LongInt);
var
  Index: LongInt;
begin
  if Length > Capacity - 1 then
    Length := Capacity - 1;
  for Index := 0 to Length - 1 do
    Destination[Index] := Source[Index];
  Destination[Length] := #0;
end;

procedure SetProblem(var Sets: TInjectionSets; Text: PChar);
begin
  if Sets.Problem[0] = #0 then
    CopyPart(@Sets.Problem[0], SizeOf(Sets.Problem), Text, TextLengthOf(Text));
end;

function ReadNumber(Text: PChar; Length: LongInt; out Value: QWord): Boolean;
var
  Index: LongInt;
begin
  Value := 0;
  if (Length <= 0) or (Length > 18) then
    Exit(False);
  for Index := 0 to Length - 1 do
  begin
    if (Text[Index] < '0') or (Text[Index] > '9') then
      Exit(False);
    Value := Value * 10 + QWord(Ord(Text[Index]) - Ord('0'));
  end;
  Result := True;
end;

const
  RoutineNames: array[TInjectionRoutine] of PChar = ('', 'start', 'stop', 'remove', 'request', 'thread',
    'deferred', 'health', 'class');

function ReadRoutine(Text: PChar; Length: LongInt; out Routine: TInjectionRoutine): Boolean;
var
  Candidate: TInjectionRoutine;
begin
  Routine := InjectionRoutineNone;
  for Candidate := InjectionRoutineStart to High(TInjectionRoutine) do
    if SameText(Text, Length, RoutineNames[Candidate]) then
    begin
      Routine := Candidate;
      Exit(True);
    end;
  Result := False;
end;

function InjectionRoutineOfCall(What: PChar): TInjectionRoutine;
var
  Length: LongInt;
begin
  Result := InjectionRoutineNone;
  if What = nil then
    Exit;
  Length := 0;
  while (What[Length] <> #0) and (What[Length] <> ' ') do
    Inc(Length);
  if not ReadRoutine(What, Length, Result) then
    Result := InjectionRoutineNone;
end;

{ One RULE (Text, Length bytes) into Target. }
function ReadRule(var Target: TInjectionSet; Text: PChar; Length: LongInt): Boolean;
var
  Equals: LongInt;
  Value: PChar;
  ValueLength: LongInt;
  Rule: TInjectionRule;
begin
  Result := False;
  Equals := 0;
  while (Equals < Length) and (Text[Equals] <> '=') do
    Inc(Equals);
  if Equals >= Length then
    Exit;
  Value := Text + Equals + 1;
  ValueLength := Length - Equals - 1;
  if ValueLength <= 0 then
    Exit;
  Rule.Kind := InjectionNone;
  Rule.Count := 0;
  Rule.Routine := InjectionRoutineNone;
  Rule.Name[0] := #0;
  if SameText(Text, Equals, 'times') then
    Exit(ReadNumber(Value, ValueLength, Target.Times));
  if SameText(Text, Equals, 'delay') then
    Exit(ReadNumber(Value, ValueLength, Target.DelayMilliseconds));
  if SameText(Text, Equals, 'report') then
  begin
    Rule.Kind := InjectionReport;
    CopyPart(@Rule.Name[0], SizeOf(Rule.Name), Value, ValueLength);
  end
  else if SameText(Text, Equals, 'fault-after') then
  begin
    Rule.Kind := InjectionFaultAfter;
    if not ReadNumber(Value, ValueLength, Rule.Count) or (Rule.Count = 0) then
      Exit;
  end
  else if SameText(Text, Equals, 'request-lose') then
  begin
    Rule.Kind := InjectionRequestLose;
    if not ReadNumber(Value, ValueLength, Rule.Count) or (Rule.Count = 0) then
      Exit;
  end
  else if SameText(Text, Equals, 'bus-timeout') then
  begin
    Rule.Kind := InjectionBusTimeout;
    if not ReadNumber(Value, ValueLength, Rule.Count) or (Rule.Count = 0) then
      Exit;
  end
  else if SameText(Text, Equals, 'fault-in') then
  begin
    Rule.Kind := InjectionFaultIn;
    if not ReadRoutine(Value, ValueLength, Rule.Routine) then
      Exit;
  end
  else if SameText(Text, Equals, 'hang-in') then
  begin
    Rule.Kind := InjectionHangIn;
    if not ReadRoutine(Value, ValueLength, Rule.Routine) or
       not (Rule.Routine in [InjectionRoutineStart, InjectionRoutineStop, InjectionRoutineRemove]) then
      Exit;
  end
  else if SameText(Text, Equals, 'alloc-fail') then
  begin
    Rule.Kind := InjectionAllocFail;
    if not ReadNumber(Value, ValueLength, Rule.Count) or (Rule.Count = 0) then
      Exit;
  end
  else
    Exit;
  if Target.RuleCount >= MaximumInjectionRules then
    Exit;
  Target.Rules[Target.RuleCount] := Rule;
  Inc(Target.RuleCount);
  Result := True;
end;

{ One NAME:RULES (Text, Length bytes). }
function ReadSet(var Sets: TInjectionSets; Text: PChar; Length: LongInt): Boolean;
var
  Colon: LongInt;
  Start: LongInt;
  Finish: LongInt;
  Target: TInjectionSet;
begin
  Result := False;
  Colon := 0;
  while (Colon < Length) and (Text[Colon] <> ':') do
    Inc(Colon);
  if (Colon = 0) or (Colon >= Length - 1) or (Colon >= InjectionNameLength) then
  begin
    SetProblem(Sets, 'a part is not NAME:RULES');
    Exit;
  end;
  CopyPart(@Target.Driver[0], SizeOf(Target.Driver), Text, Colon);
  Target.RuleCount := 0;
  Target.Times := 1;
  Target.DelayMilliseconds := DefaultInjectionDelayMilliseconds;
  Start := Colon + 1;
  while Start < Length do
  begin
    Finish := Start;
    while (Finish < Length) and (Text[Finish] <> ',') do
      Inc(Finish);
    if not ReadRule(Target, Text + Start, Finish - Start) then
    begin
      SetProblem(Sets, 'a rule is unknown or its value is not valid');
      Exit;
    end;
    Start := Finish + 1;
  end;
  if Target.RuleCount = 0 then
  begin
    SetProblem(Sets, 'a part has no rule');
    Exit;
  end;
  if Sets.Count >= MaximumInjectionSets then
  begin
    SetProblem(Sets, 'too many drivers');
    Exit;
  end;
  Sets.Sets[Sets.Count] := Target;
  Inc(Sets.Count);
  Result := True;
end;

function ReadInjectionRules(Text: PChar; out Sets: TInjectionSets): Boolean;
var
  Start: LongInt;
  Finish: LongInt;
begin
  Sets.Count := 0;
  Sets.Problem[0] := #0;
  Result := True;
  if Text = nil then
    Exit;
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Finish := Start;
    while (Text[Finish] <> #0) and (Text[Finish] <> ';') do
      Inc(Finish);
    if (Finish > Start) and not ReadSet(Sets, Text + Start, Finish - Start) then
      Result := False;
    if Text[Finish] = #0 then
      Break;
    Start := Finish + 1;
  end;
end;

function FindInjectionSet(var Sets: TInjectionSets; Driver: PChar): PInjectionSet;
var
  Index: LongInt;
begin
  Result := nil;
  if Driver = nil then
    Exit;
  for Index := 0 to Sets.Count - 1 do
    if SameText(@Sets.Sets[Index].Driver[0], TextLengthOf(@Sets.Sets[Index].Driver[0]), Driver) then
      Exit(@Sets.Sets[Index]);
end;

function FindInjectionRule(InjectionSet: PInjectionSet; Kind: TInjectionKind;
  Routine: TInjectionRoutine): PInjectionRule;
var
  Index: LongInt;
begin
  Result := nil;
  if InjectionSet = nil then
    Exit;
  for Index := 0 to InjectionSet^.RuleCount - 1 do
    if (InjectionSet^.Rules[Index].Kind = Kind) and
       ((Routine = InjectionRoutineNone) or (InjectionSet^.Rules[Index].Routine = Routine)) then
      Exit(@InjectionSet^.Rules[Index]);
end;

function InjectionKindName(Kind: TInjectionKind): PChar;
begin
  case Kind of
    InjectionReport: Result := 'report';
    InjectionFaultAfter: Result := 'fault-after';
    InjectionFaultIn: Result := 'fault-in';
    InjectionHangIn: Result := 'hang-in';
    InjectionRequestLose: Result := 'request-lose';
    InjectionBusTimeout: Result := 'bus-timeout';
    InjectionAllocFail: Result := 'alloc-fail';
  else
    Result := 'none';
  end;
end;

end.
