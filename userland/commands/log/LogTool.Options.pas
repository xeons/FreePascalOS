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
  The log command's arguments: the command word (show by default), the
  filter its options make (Logging.Filters), and the rest of what they
  ask for. See log.pas for the options.
}
unit LogTool.Options;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.LogRecords,
  Logging.Filters,
  Logging.Export;

type
  TLogCommand = (CommandShow, CommandFollow, CommandExport, CommandChannels, CommandSources, CommandClear,
    CommandLimits, CommandWrite, CommandRegister, CommandDebug);

  TLogOptions = record
    Command: TLogCommand;
    Filter: TLogFilter;
    { Show only the last LastCount records (0: all). }
    LastCount: LongInt;
    Format: TLogExportFormat;
    Details: Boolean;
    OutputPath: string;
    { log write: the record. }
    Source: string;
    Severity: TLogSeverity;
    EventId: LongWord;
    Channel: string;
    Fields: array of string;
    { log write: how many times (each with its number in the field
      Copy). }
    RepeatCount: LongInt;
    { log limits. }
    MaximumBytes: Int64;
    RetentionDays: Int64;
    Operands: TStringArray;
  end;

procedure ReadLogOptions(out Options: TLogOptions);

const
  Usage = 'Usage: log [COMMAND] [OPTION]... [OPERAND]...'#10 +
    'Show, follow and export the system''s log, and look after its channels.'#10#10 +
    'Commands:'#10 +
    '  show                   the records that match (the default)'#10 +
    '  follow                 the last ten, then new records as they come (as -f)'#10 +
    '  export                 the records that match, as -F says, into -O FILE'#10 +
    '  channels               the channels: records, size, limits'#10 +
    '  sources                the sources registered and seen'#10 +
    '  clear CHANNEL          remove every record of CHANNEL (administrators)'#10 +
    '  limits CHANNEL         show, or with -m/-d set, how much CHANNEL keeps'#10 +
    '  write MESSAGE...       write a record (-s, -p, -e, -c, -a)'#10 +
    '  register SOURCE [CHANNEL]  make SOURCE yours (CHANNEL: Application or one of its own)'#10 +
    '  debug SOURCE on|off    keep or drop SOURCE''s debug records'#10#10 +
    'Which records:'#10 +
    '  -c, --channel=NAME     of this channel (again for more)'#10 +
    '  -p, --severity=LEVEL   this severity or worse (debug, info, notice, warning,'#10 +
    '                         error, critical); LOW..HIGH for a range'#10 +
    '  -s, --source=NAME      from this source (again for more)'#10 +
    '  -k, --kernel           from the kernel'#10 +
    '  -P, --pid=ID           written by this process'#10 +
    '  -u, --user=NAME        written as this user (a name or a number)'#10 +
    '  -e, --event=ID         with this event id'#10 +
    '  -S, --since=TIME       from TIME on (2026-12-03 10:00, 10:00, today, -2h, @SECONDS)'#10 +
    '  -U, --until=TIME       up to TIME'#10 +
    '  -b, --this-boot        since the machine started'#10 +
    '      --boot=N           of boot N'#10 +
    '  -g, --grep=TEXT        with TEXT in the message, the source, the program or a field'#10 +
    '  -n, --lines=N          the last N only'#10 +
    '      --sort=KEY         by time, severity, source, event, user, process or channel'#10 +
    '  -r, --reverse          the other way round'#10#10 +
    'How:'#10 +
    '  -f, --follow           keep showing new records'#10 +
    '  -x, --details          every part of each record'#10 +
    '  -F, --format=FORMAT    text, json (one object a line) or csv'#10 +
    '  -O, --output=FILE      into FILE (export)'#10 +
    '  -a, --field=NAME=VALUE a field of the record written (again for more)'#10 +
    '      --count=N          write the record N times (the field Copy numbers them)'#10 +
    '  -m, --max-size=SIZE    a channel''s size (bytes; K, M or G)'#10 +
    '  -d, --retention=DAYS   how long a channel keeps records (0: while there is room)'#10;

implementation

uses
  Util.CommandLine,
  Util.Messages,
  Util.Accounts,
  Sys.Time,
  Logging.TimeRanges;

const
  OptionChannel = 1;
  OptionSeverity = 2;
  OptionSource = 3;
  OptionKernel = 4;
  OptionPid = 5;
  OptionUser = 6;
  OptionEvent = 7;
  OptionSince = 8;
  OptionUntil = 9;
  OptionThisBoot = 10;
  OptionBoot = 11;
  OptionGrep = 12;
  OptionLines = 13;
  OptionSort = 14;
  OptionReverse = 15;
  OptionFollow = 16;
  OptionDetails = 17;
  OptionFormat = 18;
  OptionOutput = 19;
  OptionField = 20;
  OptionMaximumSize = 21;
  OptionRetention = 22;
  OptionCount = 23;

  CommandNames: array[TLogCommand] of string = ('show', 'follow', 'export', 'channels', 'sources', 'clear', 'limits',
    'write', 'register', 'debug');

function ParseCount(const Text, What: string): Int64;
begin
  if not TryStrToInt64(Text, Result) or (Result < 0) then
    FailWithUsageHint('not a number for ' + What + ': ' + Text);
end;

function ParseSize(const Text: string): Int64;
var
  Body: string;
  Scale: Int64;
begin
  Body := Trim(Text);
  Scale := 1;
  if Body <> '' then
    case UpCase(Body[Length(Body)]) of
      'K': Scale := 1024;
      'M': Scale := 1024 * 1024;
      'G': Scale := 1024 * 1024 * 1024;
    end;
  if Scale > 1 then
    Delete(Body, Length(Body), 1);
  Result := ParseCount(Body, 'the size') * Scale;
end;

procedure ReadSeverities(const Text: string; var Filter: TLogFilter);
var
  Separator: LongInt;
  Low: TLogSeverity;
  High: TLogSeverity;
  Severity: TLogSeverity;
begin
  Separator := Pos('..', Text);
  if Separator > 0 then
  begin
    if not ParseSeverity(Copy(Text, 1, Separator - 1), Low) or
       not ParseSeverity(Copy(Text, Separator + 2, MaxInt), High) then
      FailWithUsageHint('not a severity range: ' + Text);
  end
  else
  begin
    if not ParseSeverity(Text, Low) then
      FailWithUsageHint('not a severity: ' + Text);
    High := SeverityCritical;
  end;
  Filter.Severities := [];
  for Severity := Low to High do
    Include(Filter.Severities, Severity);
end;

function ParseTime(const Text: string): Int64;
begin
  if not ParseLogTime(Text, Result) then
    FailWithUsageHint('not a time: ' + Text);
end;

procedure ReadUser(const Text: string; var Filter: TLogFilter);
var
  UserId: LongWord;
begin
  if not FindUserId(Text, UserId) then
    Fail(1, 'no such user: ' + Text);
  Filter.HasUserId := True;
  Filter.UserId := UserId;
end;

procedure TakeCommandWord(var Options: TLogOptions);
var
  Command: TLogCommand;
begin
  if Length(Options.Operands) = 0 then
    Exit;
  for Command := Low(TLogCommand) to High(TLogCommand) do
    if Options.Operands[0] = CommandNames[Command] then
    begin
      Options.Command := Command;
      Options.Operands := Copy(Options.Operands, 1, Length(Options.Operands) - 1);
      Exit;
    end;
  FailWithUsageHint('unknown command: ' + Options.Operands[0]);
end;

procedure ReadLogOptions(out Options: TLogOptions);
var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Follow: Boolean;
begin
  Options := Default(TLogOptions);
  Options.Filter := EmptyFilter;
  Options.Severity := SeverityInfo;
  Options.MaximumBytes := -1;
  Options.RetentionDays := -1;
  Options.Format := ExportText;
  Follow := False;
  CommandLine := TCommandLine.Create([
    CommandOption('c', 'channel', True, OptionChannel),
    CommandOption('p', 'severity', True, OptionSeverity),
    CommandOption('s', 'source', True, OptionSource),
    CommandOption('k', 'kernel', False, OptionKernel),
    CommandOption('P', 'pid', True, OptionPid),
    CommandOption('u', 'user', True, OptionUser),
    CommandOption('e', 'event', True, OptionEvent),
    CommandOption('S', 'since', True, OptionSince),
    CommandOption('U', 'until', True, OptionUntil),
    CommandOption('b', 'this-boot', False, OptionThisBoot),
    CommandOption(#0, 'boot', True, OptionBoot),
    CommandOption('g', 'grep', True, OptionGrep),
    CommandOption('n', 'lines', True, OptionLines),
    CommandOption(#0, 'sort', True, OptionSort),
    CommandOption('r', 'reverse', False, OptionReverse),
    CommandOption('f', 'follow', False, OptionFollow),
    CommandOption('x', 'details', False, OptionDetails),
    CommandOption('F', 'format', True, OptionFormat),
    CommandOption('O', 'output', True, OptionOutput),
    CommandOption('a', 'field', True, OptionField),
    CommandOption('m', 'max-size', True, OptionMaximumSize),
    CommandOption('d', 'retention', True, OptionRetention),
    CommandOption(#0, 'count', True, OptionCount)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionChannel:
        begin
          AddFilterChannel(Options.Filter, Value);
          Options.Channel := Value;
        end;
      OptionSeverity:
        begin
          ReadSeverities(Value, Options.Filter);
          ParseSeverity(Copy(Value, 1, Pos('..', Value + '..') - 1), Options.Severity);
        end;
      OptionSource:
        begin
          AddFilterSource(Options.Filter, Value);
          Options.Source := Value;
        end;
      OptionKernel: AddFilterSource(Options.Filter, 'kernel');
      OptionPid:
        begin
          Options.Filter.HasProcessId := True;
          Options.Filter.ProcessId := ParseCount(Value, 'the process');
        end;
      OptionUser: ReadUser(Value, Options.Filter);
      OptionEvent:
        begin
          Options.Filter.HasEventId := True;
          Options.Filter.EventId := ParseCount(Value, 'the event');
          Options.EventId := Options.Filter.EventId;
        end;
      OptionSince: Options.Filter.SinceNanoseconds := ParseTime(Value);
      OptionUntil: Options.Filter.UntilNanoseconds := ParseTime(Value);
      OptionThisBoot: Options.Filter.SinceNanoseconds := WallClockNanoseconds - Int64(MonotonicNanoseconds);
      OptionBoot:
        begin
          Options.Filter.HasBootNumber := True;
          Options.Filter.BootNumber := ParseCount(Value, 'the boot');
        end;
      OptionGrep: Options.Filter.Text := Value;
      OptionLines: Options.LastCount := ParseCount(Value, 'the lines');
      OptionSort:
        if not ParseSortKey(Value, Options.Filter.SortKey) then
          FailWithUsageHint('not a sort key: ' + Value);
      OptionReverse: Options.Filter.Descending := True;
      OptionFollow: Follow := True;
      OptionDetails: Options.Details := True;
      OptionFormat:
        if not ParseExportFormat(Value, Options.Format) then
          FailWithUsageHint('not a format: ' + Value);
      OptionOutput: Options.OutputPath := Value;
      OptionField:
        begin
          if Pos('=', Value) < 2 then
            FailWithUsageHint('a field is NAME=VALUE: ' + Value);
          SetLength(Options.Fields, Length(Options.Fields) + 2);
          Options.Fields[High(Options.Fields) - 1] := Copy(Value, 1, Pos('=', Value) - 1);
          Options.Fields[High(Options.Fields)] := Copy(Value, Pos('=', Value) + 1, MaxInt);
        end;
      OptionMaximumSize: Options.MaximumBytes := ParseSize(Value);
      OptionRetention: Options.RetentionDays := ParseCount(Value, 'the retention');
      OptionCount: Options.RepeatCount := ParseCount(Value, 'the count');
    end;
  Options.Operands := CommandLine.Operands;
  CommandLine.Free;
  TakeCommandWord(Options);
  if Follow and (Options.Command = CommandShow) then
    Options.Command := CommandFollow;
end;

end.
