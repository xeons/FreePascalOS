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
  cpulimit - named scheduling groups: their weights and processor caps

  cpulimit list                          the groups: id, parent, weight,
                                         cap, members, use, throttling
  cpulimit create NAME [PARENT]          a group (in group PARENT)
  cpulimit set NAME [-w WEIGHT] [-m CAP] its weight (1-10000, 100 each by
                                         default) and its cap: "50%" (of
                                         one processor), "150%", or
                                         QUOTA/PERIOD in milliseconds
                                         ("20/100"); "-m none" removes it
  cpulimit move PID NAME                 puts process PID in the group
                                         ("-" for none)
  cpulimit run NAME COMMAND [ARG]...     runs COMMAND in the group
  cpulimit delete NAME                   removes an empty group

  Changing groups is for root (Sys.SchedulingGroups).
}
program cpulimit;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Processes,
  Sys.SchedulingGroups,
  Util.CommandLine,
  Util.Commands,
  Util.Messages,
  Util.Numbers,
  Sys.Streams;

const
  Usage = 'Usage: cpulimit list | create NAME [PARENT] | set NAME [-w WEIGHT] [-m CAP] |'#10 +
    '       move PID NAME | run NAME COMMAND [ARG]... | delete NAME'#10 +
    'Named scheduling groups: weights among siblings and processor caps.'#10 +
    'CAP: "50%" of one processor, or QUOTA/PERIOD in milliseconds ("20/100"); "none".'#10;
  Millisecond = QWord(1000000);
  DefaultPeriod = 100 * Millisecond;

var
  Arguments: TStringArray;

function GroupOrFail(const Name: string): LongWord;
begin
  Result := FindSchedulingGroup(Name);
  if Result = 0 then
    Fail(1, Format('no group named ''%s''', [Name]));
end;

procedure Check(Status: Int64; const What: string);
begin
  if Status < 0 then
    FailWithError(1, ErrorCodeOf(Status), What);
end;

{ "50%", "150%", "20/100" (ms) or "none". }
function ParseCap(const Text: string; out Quota, Period: QWord): Boolean;
var
  Slash: Integer;
  Percent, Number: Int64;
begin
  Result := True;
  Period := DefaultPeriod;
  Quota := 0;
  if Text = 'none' then
    Exit;
  if (Length(Text) > 1) and (Text[Length(Text)] = '%') then
  begin
    Result := ParseDecimal(Copy(Text, 1, Length(Text) - 1), Percent) and (Percent > 0);
    Quota := QWord(Percent) * DefaultPeriod div 100;
    Exit;
  end;
  Slash := Pos('/', Text);
  if Slash = 0 then
    Exit(False);
  Result := ParseDecimal(Copy(Text, 1, Slash - 1), Number) and (Number > 0);
  Quota := QWord(Number) * Millisecond;
  Result := Result and ParseDecimal(Copy(Text, Slash + 1, MaxInt), Number) and (Number > 0);
  Period := QWord(Number) * Millisecond;
end;

function CapText(const Group: TAbiSchedulingGroup): string;
begin
  if Group.QuotaNanoseconds = 0 then
    Result := '-'
  else
    Result := Format('%d/%d ms', [Group.QuotaNanoseconds div Millisecond, Group.PeriodNanoseconds div Millisecond]);
end;

procedure ListGroups;
var
  Groups: TSchedulingGroupArray;
  Index: Integer;
begin
  Groups := ListSchedulingGroups;
  PrintStringLine('ID  PARENT WEIGHT CAP           MEMBERS USE    THROTTLED NAME');
  for Index := 0 to High(Groups) do
    PrintStringLine(Format('%-3d %-6d %-6d %-13s %-7d %-6s %-9s %s',
      [Groups[Index].Id, Groups[Index].ParentId, Groups[Index].Weight, CapText(Groups[Index]),
       Groups[Index].Members + Groups[Index].Children,
       Format('%d.%.2d', [Groups[Index].UsedThousandths div 1000, (Groups[Index].UsedThousandths mod 1000) div 10]),
       Format('%d%s', [Groups[Index].ThrottleCount, BoolToStr(Groups[Index].Throttled <> 0, '*', '')]),
       StrPas(@Groups[Index].Name[0])]));
end;

procedure SetLimits;
var
  Id: LongWord;
  Groups: TSchedulingGroupArray;
  Index, Position: Integer;
  Weight: Int64;
  Quota, Period: QWord;
begin
  if Length(Arguments) < 2 then
    FailWithUsageHint('set needs a group');
  Id := GroupOrFail(Arguments[1]);
  Groups := ListSchedulingGroups;
  Weight := 100;
  Quota := 0;
  Period := DefaultPeriod;
  for Index := 0 to High(Groups) do
    if Groups[Index].Id = Id then
    begin
      Weight := Groups[Index].Weight;
      Quota := Groups[Index].QuotaNanoseconds;
      Period := Groups[Index].PeriodNanoseconds;
    end;
  Position := 2;
  while Position < Length(Arguments) do
  begin
    if (Arguments[Position] = '-w') and (Position + 1 < Length(Arguments)) then
    begin
      if not ParseDecimal(Arguments[Position + 1], Weight) then
        Fail(1, 'the weight is a number');
    end
    else if (Arguments[Position] = '-m') and (Position + 1 < Length(Arguments)) then
    begin
      if not ParseCap(Arguments[Position + 1], Quota, Period) then
        Fail(1, Format('not a cap: ''%s''', [Arguments[Position + 1]]));
    end
    else
      FailWithUsageHint('set takes -w WEIGHT and -m CAP');
    Inc(Position, 2);
  end;
  Check(SetSchedulingGroupLimits(Id, LongWord(Weight), Quota, Period), 'could not set the limits');
end;

procedure RunInGroup;
var
  Options: TProcessOptions;
begin
  if Length(Arguments) < 3 then
    FailWithUsageHint('run needs a group and a command');
  { This process goes in; the command, started by it, follows. }
  Check(MoveToSchedulingGroup(0, GroupOrFail(Arguments[1])), 'could not join the group');
  DefaultProcessOptions(Options);
  RunCommandAndExit(Copy(Arguments, 2, MaxInt), Options);
end;

var
  ProcessId: Int64;
  ParentId: LongWord;
begin
  Arguments := ProgramArguments;
  if (Length(Arguments) = 0) or (Arguments[0] = '--help') then
  begin
    PrintString(Usage);
    Halt(Ord(Length(Arguments) = 0));
  end;
  if Arguments[0] = 'list' then
    ListGroups
  else if Arguments[0] = 'create' then
  begin
    if Length(Arguments) < 2 then
      FailWithUsageHint('create needs a name');
    ParentId := 0;
    if Length(Arguments) > 2 then
      ParentId := GroupOrFail(Arguments[2]);
    Check(CreateSchedulingGroup(Arguments[1], ParentId), 'could not create the group');
  end
  else if Arguments[0] = 'set' then
    SetLimits
  else if Arguments[0] = 'move' then
  begin
    if (Length(Arguments) < 3) or not ParseDecimal(Arguments[1], ProcessId) then
      FailWithUsageHint('move needs a process id and a group');
    if Arguments[2] = '-' then
      Check(MoveToSchedulingGroup(QWord(ProcessId), 0), 'could not move the process')
    else
      Check(MoveToSchedulingGroup(QWord(ProcessId), GroupOrFail(Arguments[2])), 'could not move the process');
  end
  else if Arguments[0] = 'run' then
    RunInGroup
  else if Arguments[0] = 'delete' then
  begin
    if Length(Arguments) < 2 then
      FailWithUsageHint('delete needs a name');
    Check(DeleteSchedulingGroup(GroupOrFail(Arguments[1])), 'could not remove the group');
  end
  else
    FailWithUsageHint('unknown command ''' + Arguments[0] + '''');
end.
