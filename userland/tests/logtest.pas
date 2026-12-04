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
  logtest - checks the log service, its writers and readers

  logtest

  Run by coretest (as root; there is no service manager, so it starts a
  log service of its own: port "logtest", journals in /tmp/logtest,
  settings group LogTest, and points its writers and readers there with
  LOG_SERVICE_PORT and LOG_SPOOL_DIRECTORY):

    * a record written by this program is kept with the process, program,
      user and session the kernel says, and its fields;
    * the kernel's log is there, from the boot's first lines;
    * a program running as the ordinary user writes a record (kept as
      the user's, with its process id), may not write to Security nor
      as a source registered to root (both redirected, saying what was
      asked), may not read Security nor clear a channel nor change its
      limits; it reads the Application channel; it registers a source
      with a channel of its own and writes there;
    * a follower hears a new record;
    * queries by severity, source, event, text and time, in both orders;
    * export as JSON and CSV through the log command;
    * the service ended and started again keeps every record and goes
      on with its sequence; ended at once with a torn record at a
      journal's end, it starts past it; records written while it did
      not run are taken from the spool;
    * an administrator clears a channel and changes its limits.

  Each check prints a line; the exit status is 1 if any failed.
}
program LogTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Environment,
  Sys.Errors,
  Sys.Files,
  Sys.LogProtocol,
  Sys.LogRecords,
  Sys.Logging,
  Sys.Notifications,
  Sys.Objects,
  Sys.Processes,
  Sys.Streams,
  Sys.Time,
  Util.Logins,
  Configuration.Settings,
  Configuration.Locations,
  Logging.Client,
  Logging.Filters,
  Logging.JournalFormat;

const
  WorkDirectory = '/tmp/logtest';
  JournalDirectory = '/tmp/logtest/journal';
  SpoolFolder = '/tmp/logtest/spool';
  TestPort = 'logtest';
  SettingsGroup = 'LogTest';
  ServiceProgram = '/bin/logservice';

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  Service: Int64 = -1;
  ServiceId: QWord = 0;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteString(StandardOutput, Format('logtest: pass: %s'#10, [Name]))
  else
  begin
    WriteString(StandardOutput, Format('logtest: FAIL: %s'#10, [Name]));
    Inc(Failures);
  end;
  FlushStream(StandardOutput);
end;

procedure Note(const Text: string);
begin
  WriteString(StandardOutput, 'logtest: ' + Text + #10);
  FlushStream(StandardOutput);
end;

{ --- The service ------------------------------------------------------------------ }

function PortAnswers: Boolean;
var
  Channel: Int64;
begin
  Channel := ConnectPort(TestPort);
  Result := Channel >= 0;
  if Result then
    CloseHandle(Channel);
end;

function StartService: Boolean;
var
  Arguments: array[0..9] of PChar;
  Options: TProcessOptions;
  Waited: LongInt;
begin
  Arguments[0] := ServiceProgram;
  Arguments[1] := '--port=' + TestPort;
  Arguments[2] := '--directory=' + JournalDirectory;
  Arguments[3] := '--settings=' + SettingsGroup;
  Arguments[4] := '--spool=' + SpoolFolder;
  Arguments[5] := nil;
  DefaultProcessOptions(Options);
  Options.OutputHandle := OpenFile(PChar(WorkDirectory + '/service.out'), OpenWrite or OpenCreate or OpenAppend);
  Options.ErrorHandle := Options.OutputHandle;
  Service := StartProgram(ServiceProgram, @Arguments[0], Options);
  CloseFile(Options.OutputHandle);
  if Service < 0 then
    Exit(False);
  ServiceId := ProcessIdOf(Service);
  Waited := 0;
  while not PortAnswers and (Waited < 100) do
  begin
    SleepMilliseconds(100);
    Inc(Waited);
  end;
  Result := PortAnswers;
end;

procedure StopService(AtOnce: Boolean);
var
  ExitCode: LongInt;
begin
  if Service < 0 then
    Exit;
  if AtOnce then
    TerminateProgram(ServiceId, 137)
  else
    AskProcessToEnd(ServiceId, EndReasonServiceStop);
  if WaitForProgramWithTimeout(Service, 10000, ExitCode) <> ErrorNone then
    TerminateProgram(ServiceId, 137);
  WaitForProgram(Service);
  Service := -1;
end;

{ --- Reading ------------------------------------------------------------------- }

function Query(const Filter: TLogFilter; out Records: TLogRecords): LongInt;
var
  Client: TLogClient;
  Count: LongWord;
begin
  Records := nil;
  Client := TLogClient.Create(TestPort);
  try
    Result := Client.Query(Filter, Count);
    if (Result = ErrorNone) and (Count > 0) then
      Result := Client.Fetch(0, Count, Records);
  finally
    Client.Free;
  end;
end;

function RecordsWithText(const Text: string): TLogRecords;
var
  Filter: TLogFilter;
begin
  Filter := EmptyFilter;
  Filter.Text := Text;
  Query(Filter, Result);
end;

function FirstWithText(const Text: string; out LogRecord: TLogRecord): Boolean;
var
  Records: TLogRecords;
begin
  Records := RecordsWithText(Text);
  Result := Length(Records) > 0;
  if Result then
    LogRecord := Records[0]
  else
    LogRecord := Default(TLogRecord);
end;

function CountOf(const Filter: TLogFilter): LongInt;
var
  Client: TLogClient;
  Count: LongWord;
begin
  Client := TLogClient.Create(TestPort);
  try
    if Client.Query(Filter, Count) = ErrorNone then
      Result := Count
    else
      Result := -1;
  finally
    Client.Free;
  end;
end;

{ --- The ordinary user's part (logtest --as-user): its checks' results
  are its exit status's bits. --------------------------------------------- }

const
  UserWroteFailed = $01;
  UserReadSecurity = $02;
  UserCannotReadApplication = $04;
  UserCleared = $08;
  UserChangedLimits = $10;
  UserRegisterFailed = $20;

function RunAsUser: LongInt;
var
  Client: TLogClient;
  Filter: TLogFilter;
  Count: LongWord;
  LogRecord: TLogRecord;
begin
  Result := 0;
  LogInfo('logtest-user', 'written by the user', ['Who', 'user']);
  LogToChannel(ChannelSecurity, 'logtest-user', SeverityWarning, 7, 'the user asks for Security', []);
  LogRecord := NewLogRecord('su', 'the user pretends to be su', SeverityNotice);
  LogRecord.Flags := LogRecordFlagForwarded;
  LogRecord.ProcessId := 1;
  LogRecord.UserId := 0;
  SubmitLogRecord(LogRecord);
  if not FlushLog(5000) then
    Result := Result or UserWroteFailed;
  Client := TLogClient.Create(TestPort);
  try
    Filter := EmptyFilter;
    AddFilterChannel(Filter, ChannelSecurity);
    if Client.Query(Filter, Count) <> ErrorNotPermitted then
      Result := Result or UserReadSecurity;
    Filter := EmptyFilter;
    AddFilterChannel(Filter, ChannelApplication);
    Filter.Text := 'written by the user';
    if (Client.Query(Filter, Count) <> ErrorNone) or (Count <> 1) then
      Result := Result or UserCannotReadApplication;
    if Client.ClearChannel(ChannelApplication) <> ErrorNotPermitted then
      Result := Result or UserCleared;
    if Client.SetChannelLimits(ChannelApplication, 1024 * 1024, 3) <> ErrorNotPermitted then
      Result := Result or UserChangedLimits;
    if (Client.RegisterSource('usertool', 'UserTool') <> ErrorNone) or
       (Client.RegisterSource('su', ChannelApplication) <> ErrorExists) then
      Result := Result or UserRegisterFailed;
  finally
    Client.Free;
  end;
  LogToChannel('UserTool', 'usertool', SeverityInfo, 3, 'in the user''s own channel', []);
  if not FlushLog(5000) then
    Result := Result or UserWroteFailed;
end;

function StartAsUser(const Mode: string; out ProcessId: QWord): LongInt;
var
  Account: TLoginAccount;
  Arguments: array[0..2] of PChar;
  Options: TProcessOptions;
  Process: Int64;
begin
  ProcessId := 0;
  if not FindLoginAccount('user', Account) then
    Exit(-1);
  Arguments[0] := '/bin/logtest';
  Arguments[1] := PChar(Mode);
  Arguments[2] := nil;
  DefaultProcessOptions(Options);
  Options.Environment := EnvironmentBlock;
  Options.Identity := @Account.Identity;
  Process := StartProgram('/bin/logtest', @Arguments[0], Options);
  if Process < 0 then
    Exit(-1);
  ProcessId := ProcessIdOf(Process);
  Result := WaitForProgram(Process);
end;

{ --- The checks -------------------------------------------------------------------- }

procedure CheckOwnRecord;
var
  LogRecord: TLogRecord;
  Peer: string;
begin
  LogInfo('logtest', 'hello from the test', ['Key', 'Value', 'Number', '42']);
  Check('a record reaches the service', FlushLog(5000));
  Check('it is kept', FirstWithText('hello from the test', LogRecord));
  Check('with the process the kernel says', LogRecord.ProcessId = QWord(CurrentProcessId));
  Check('its program', LogRecord.Executable = 'logtest');
  Check('its user', (LogRecord.UserId = 0) and (LogRecord.UserName = 'root'));
  Check('attested', (LogRecord.Flags and LogRecordFlagAttested) <> 0);
  Check('its fields', (LogFieldValue(LogRecord, 'Key') = 'Value') and (LogFieldValue(LogRecord, 'Number') = '42'));
  Check('in the Application channel', LogRecord.Channel = ChannelApplication);
  Check('with a sequence number and a time', (LogRecord.Sequence > 0) and
    (Abs(LogRecord.WallClockNanoseconds - WallClockNanoseconds) < Int64(60) * 1000000000));
  Peer := LogFieldValue(LogRecord, 'ForwardedBy');
  Check('not forwarded', Peer = '');
end;

procedure CheckKernelLog;
var
  Filter: TLogFilter;
  Records: TLogRecords;
  Index: LongInt;
  Early: Boolean;
begin
  Filter := EmptyFilter;
  AddFilterSource(Filter, 'kernel');
  Query(Filter, Records);
  Check(Format('the kernel''s log is there (%d records)', [Length(Records)]), Length(Records) > 20);
  Early := False;
  for Index := 0 to High(Records) do
    if (Records[Index].MonotonicNanoseconds < QWord(10) * 1000000000) and
       ((Records[Index].Flags and LogRecordFlagKernel) <> 0) and (Records[Index].Channel = ChannelSystem) then
      Early := True;
  Check('with the boot''s first lines, in System', Early);
  Check('without what programs wrote to the console', Length(RecordsWithText('logtest: pass')) = 0);
end;

procedure CheckOrdinaryUser;
var
  Status: LongInt;
  UserProcess: QWord;
  LogRecord: TLogRecord;
  Filter: TLogFilter;
  Records: TLogRecords;
begin
  Status := StartAsUser('--as-user', UserProcess);
  Note(Format('the user''s part ended with %d', [Status]));
  Check('the user writes records', (Status >= 0) and ((Status and UserWroteFailed) = 0));
  Check('the user may not read Security', (Status >= 0) and ((Status and UserReadSecurity) = 0));
  Check('the user reads Application', (Status >= 0) and ((Status and UserCannotReadApplication) = 0));
  Check('the user may not clear a channel', (Status >= 0) and ((Status and UserCleared) = 0));
  Check('the user may not change limits', (Status >= 0) and ((Status and UserChangedLimits) = 0));
  Check('the user registers a source of its own, not root''s', (Status >= 0) and ((Status and UserRegisterFailed) = 0));
  Check('the user''s record is kept', FirstWithText('written by the user', LogRecord));
  Check('as the user', (LogRecord.UserId = 1000) and (LogRecord.UserName = 'user'));
  Check('with its process', (LogRecord.ProcessId = UserProcess) and (UserProcess <> 0));
  Check('a user''s Security record goes to Application', FirstWithText('the user asks for Security', LogRecord) and
    (LogRecord.Channel = ChannelApplication) and (LogFieldValue(LogRecord, 'RequestedChannel') = ChannelSecurity) and
    ((LogRecord.Flags and LogRecordFlagRedirected) <> 0));
  Check('a user cannot write as su nor for another process', FirstWithText('pretends to be su', LogRecord) and
    (LogRecord.Source <> 'su') and (LogFieldValue(LogRecord, 'ClaimedSource') = 'su') and
    (LogRecord.ProcessId = UserProcess) and (LogRecord.UserId = 1000) and
    ((LogRecord.Flags and LogRecordFlagForwarded) = 0));
  Filter := EmptyFilter;
  AddFilterChannel(Filter, 'UserTool');
  Query(Filter, Records);
  Check('the user''s own channel has its record', (Length(Records) = 1) and (Records[0].Source = 'usertool') and
    (Records[0].EventId = 3));
  Filter := EmptyFilter;
  AddFilterChannel(Filter, ChannelSecurity);
  Filter.Text := 'refused to user';
  Check('the refusals are in Security', CountOf(Filter) >= 3);
end;

procedure CheckFollowing;
var
  Follower: TLogFollower;
  Filter: TLogFilter;
  Records: TLogRecords;
  Deadline: QWord;
  Heard: Boolean;
  Index: LongInt;
begin
  Follower := TLogFollower.Create;
  try
    Filter := EmptyFilter;
    AddFilterSource(Filter, 'logtest-follow');
    Check('a follower starts', Follower.Start(Filter, TestPort) = ErrorNone);
    LogNotice('logtest-follow', 'heard as it happens');
    LogInfo('logtest-other', 'not for the follower');
    FlushLog(5000);
    Heard := False;
    Deadline := UptimeMilliseconds + 5000;
    while not Heard and (UptimeMilliseconds < Deadline) do
    begin
      if Follower.Receive(500, Records) <> ErrorNone then
        Break;
      for Index := 0 to High(Records) do
      begin
        if Records[Index].Message = 'heard as it happens' then
          Heard := True;
        if Records[Index].Source = 'logtest-other' then
          Heard := False;
      end;
    end;
    Check('the follower hears the new record, only that', Heard);
  finally
    Follower.Free;
  end;
end;

procedure CheckQueries;
var
  Error: LongInt;
  Waited: LongInt;
  First: LongInt;
  Filter: TLogFilter;
  Records: TLogRecords;
  Index: LongInt;
  Ordered: Boolean;
  Before: Int64;
begin
  Before := WallClockNanoseconds;
  for Index := 1 to 30 do
    LogEvent('logtest-query', TLogSeverity(Index mod 6), Index mod 3, Format('query record %d', [Index]), []);
  Check('the records reach the service', FlushLog(20000));
  Filter := EmptyFilter;
  AddFilterSource(Filter, 'logtest-query');
  Error := Query(Filter, Records);
  Waited := 0;
  First := Length(Records);
  while (Length(Records) <> 25) and (Waited < 50) do
  begin
    SleepMilliseconds(100);
    Inc(Waited);
    Query(Filter, Records);
  end;
  { Debug records are dropped unless asked for. }
  Check(Format('records of a source (%d; first %d, error %d, after %d ms)', [Length(Records), First, Error,
    Waited * 100]), (Length(Records) = 25) and (Waited = 0));
  Ordered := True;
  for Index := 1 to High(Records) do
    if Records[Index].Sequence < Records[Index - 1].Sequence then
      Ordered := False;
  Check('oldest first', Ordered);
  Filter.Descending := True;
  Query(Filter, Records);
  Check('newest first', (Length(Records) = 25) and (Records[0].Message = 'query record 29'));
  Filter := EmptyFilter;
  AddFilterSource(Filter, 'logtest-query');
  Filter.Severities := [SeverityError, SeverityCritical];
  Check('by severity', CountOf(Filter) = 10);
  Filter.Severities := AllSeverities;
  Filter.HasEventId := True;
  Filter.EventId := 2;
  Check('by event', CountOf(Filter) = 10);
  Filter.HasEventId := False;
  Filter.Text := 'RECORD 1';
  Check('by text', CountOf(Filter) = 9);
  Filter.Text := '';
  Filter.SinceNanoseconds := Before;
  Filter.UntilNanoseconds := WallClockNanoseconds;
  Check('by time', CountOf(Filter) = 25);
  Filter.UntilNanoseconds := Before - 1;
  Check('none before', CountOf(Filter) = 0);
  Filter := EmptyFilter;
  AddFilterSource(Filter, 'logtest-query');
  Filter.SortKey := SortBySeverity;
  Query(Filter, Records);
  Check('by severity, in order', (Length(Records) = 25) and (Records[0].Severity = SeverityInfo) and
    (Records[24].Severity = SeverityCritical));
end;

function ReadTextFile(const Path: string): string;
var
  Lines: TStringList;
begin
  Result := '';
  if not FileExists(Path) then
    Exit;
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function RunCommand(const Line: string): LongInt;
var
  Arguments: array[0..3] of PChar;
  Options: TProcessOptions;
  Process: Int64;
begin
  Arguments[0] := '/bin/sh';
  Arguments[1] := '-c';
  Arguments[2] := PChar(Line);
  Arguments[3] := nil;
  DefaultProcessOptions(Options);
  Options.Environment := EnvironmentBlock;
  Process := StartProgram('/bin/sh', @Arguments[0], Options);
  if Process < 0 then
    Exit(-1);
  Result := WaitForProgram(Process);
end;

procedure CheckCommand;
var
  Text: string;
begin
  Check('log export as JSON', RunCommand('log export -s logtest-query -p error -F json -O ' + WorkDirectory +
    '/export.json') = 0);
  Text := ReadTextFile(WorkDirectory + '/export.json');
  Check('the JSON has the records', (Pos('"source":"logtest-query"', Text) > 0) and (Pos('"severity":"error"', Text) > 0)
    and (Pos('"severity":"info"', Text) = 0));
  Check('log export as CSV', RunCommand('log export -s logtest-query -n 3 -F csv -O ' + WorkDirectory + '/export.csv') = 0);
  Text := ReadTextFile(WorkDirectory + '/export.csv');
  Check('the CSV has a header and three lines', (Pos('Time,Severity,Channel', Text) = 1) and
    (Length(Text) - Length(StringReplace(Text, #10, '', [rfReplaceAll])) = 4));
  Check('log write and show', RunCommand('log write -s logtest-cli -p warning -a Disk=sda "from the command"; ' +
    'log show -s logtest-cli -x > ' + WorkDirectory + '/show.txt') = 0);
  Text := ReadTextFile(WorkDirectory + '/show.txt');
  Check('shows the record''s parts', (Pos('Message: from the command', Text) > 0) and (Pos('Disk = sda', Text) > 0) and
    (Pos('Severity: Warning', Text) > 0));
  Check('log channels', RunCommand('log channels > ' + WorkDirectory + '/channels.txt') = 0);
  Text := ReadTextFile(WorkDirectory + '/channels.txt');
  Check('lists the channels', (Pos('System', Text) > 0) and (Pos('Security', Text) > 0) and (Pos('Setup', Text) > 0)
    and (Pos('UserTool', Text) > 0));
end;

procedure CheckAdministration;
var
  Client: TLogClient;
  Infos: TLogChannelInfos;
  Filter: TLogFilter;
  Index: LongInt;
  Found: Boolean;
begin
  Client := TLogClient.Create(TestPort);
  try
    Check('root changes a channel''s limits', Client.SetChannelLimits('UserTool', 512 * 1024, 2) = ErrorNone);
    Client.Channels(Infos);
    Found := False;
    for Index := 0 to High(Infos) do
      if (Infos[Index].Name = 'UserTool') and (Infos[Index].MaximumBytes = 512 * 1024) and
         (Infos[Index].RetentionDays = 2) then
        Found := True;
    Check('and the channel says so', Found);
    Check('too small a limit is refused', Client.SetChannelLimits('UserTool', 1000, 2) = ErrorInvalidArgument);
    Check('root clears a channel', Client.ClearChannel('UserTool') = ErrorNone);
    Filter := EmptyFilter;
    AddFilterChannel(Filter, 'UserTool');
    Check('the cleared channel has only the notice', CountOf(Filter) = 1);
    Filter := EmptyFilter;
    AddFilterChannel(Filter, ChannelSecurity);
    Filter.Text := 'UserTool channel was cleared by root';
    Check('the clearing is in Security', CountOf(Filter) = 1);
  finally
    Client.Free;
  end;
end;

function NewestSegment(const Channel: string): string;
var
  Search: TSearchRec;
begin
  Result := '';
  if FindFirst(JournalDirectory + '/' + Channel + '/*' + JournalSegmentExtension, faAnyFile, Search) = 0 then
  begin
    repeat
      if Search.Name > Result then
        Result := Search.Name;
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  if Result <> '' then
    Result := JournalDirectory + '/' + Channel + '/' + Result;
end;

procedure AppendGarbage(const Path: string);
var
  Handle: Int64;
  Garbage: array[0..10] of Byte;
begin
  FillChar(Garbage, SizeOf(Garbage), $A5);
  Handle := OpenFile(PChar(Path), OpenWrite or OpenAppend);
  if Handle < 0 then
    Exit;
  WriteAll(Handle, @Garbage[0], SizeOf(Garbage));
  CloseFile(Handle);
end;

function NewestSpoolFile: string;
var
  Search: TSearchRec;
begin
  Result := '';
  if FindFirst(SpoolFolder + '/*.records', faAnyFile, Search) = 0 then
  begin
    repeat
      if Search.Name > Result then
        Result := Search.Name;
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
end;

function RunSpoolWriter: LongInt;
begin
  LogWarning('logtest-spool', 'written while the service was away');
  Result := 0;
end;

procedure CheckRestarts;
var
  Before: TLogRecord;
  After: TLogRecord;
  Filter: TLogFilter;
  Total: LongInt;
  Arguments: array[0..2] of PChar;
  Options: TProcessOptions;
  Process: Int64;
  Spooled: TLogRecord;
begin
  FirstWithText('hello from the test', Before);
  Filter := EmptyFilter;
  Total := CountOf(Filter);
  StopService(False);
  Check('the service ends when asked', not PortAnswers);
  { A root program writing while there is no service: its records go to
    the spool when it ends. }
  Arguments[0] := '/bin/logtest';
  Arguments[1] := '--spool-writer';
  Arguments[2] := nil;
  DefaultProcessOptions(Options);
  Options.Environment := EnvironmentBlock;
  Process := StartProgram('/bin/logtest', @Arguments[0], Options);
  Check('a program writes while the service is away', (Process >= 0) and (WaitForProgram(Process) = 0));
  Check('into the spool', NewestSpoolFile <> '');
  Check('the service starts again', StartService);
  Check('the records are still there', FirstWithText('hello from the test', After) and
    (After.Sequence = Before.Sequence) and (After.ProcessId = Before.ProcessId));
  Check('the spooled record was taken', FirstWithText('written while the service was away', Spooled) and
    ((Spooled.Flags and LogRecordFlagForwarded) <> 0) and (Spooled.Executable = 'logtest') and
    (Spooled.UserId = 0) and (NewestSpoolFile = ''));
  Check('nothing went', CountOf(Filter) >= Total);
  LogInfo('logtest', 'after the restart');
  FlushLog(5000);
  FirstWithText('after the restart', After);
  Check('the sequence goes on', After.Sequence > Before.Sequence);
  Check('the same boot', After.BootNumber = Before.BootNumber);

  { Ended at once, with a frame torn at a journal's end. }
  StopService(True);
  AppendGarbage(NewestSegment(ChannelApplication));
  Check('the service starts past a torn record', StartService);
  Check('and keeps what was whole', FirstWithText('after the restart', After));
  LogInfo('logtest', 'after the torn record');
  FlushLog(5000);
  Check('and takes records again', FirstWithText('after the torn record', After));
  Check('it said the channel was repaired', Pos('not closed cleanly', ReadTextFile(WorkDirectory + '/service.out')) > 0);
end;

procedure RemoveTree(const Path: string);
var
  Search: TSearchRec;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Path) + '*', faAnyFile or faDirectory, Search) = 0 then
  begin
    repeat
      if (Search.Name = '.') or (Search.Name = '..') then
        Continue;
      if (Search.Attr and faDirectory) <> 0 then
        RemoveTree(IncludeTrailingPathDelimiter(Path) + Search.Name)
      else
        DeleteFile(IncludeTrailingPathDelimiter(Path) + Search.Name);
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  RemoveDir(Path);
end;

procedure ForgetSettings;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.Delete(SettingsGroup, ScopeSystem);
  Store.Flush;
  Store.Free;
end;

begin
  if ParamStr(1) = '--as-user' then
    Halt(RunAsUser);
  if ParamStr(1) = '--spool-writer' then
    Halt(RunSpoolWriter);
  if GetVariable('PATH') = '' then
    SetVariable('PATH', '/bin:/usr/local/bin');
  RemoveTree(WorkDirectory);
  ForceDirectories(SpoolFolder);
  ForgetSettings;
  SetVariable(LogServicePortVariable, TestPort);
  SetVariable(LogSpoolVariable, SpoolFolder);
  Check('a log service starts', StartService);
  if Service >= 0 then
  begin
    CheckOwnRecord;
    CheckKernelLog;
    CheckOrdinaryUser;
    CheckFollowing;
    CheckQueries;
    CheckCommand;
    CheckAdministration;
    CheckRestarts;
    StopService(False);
  end;
  ForgetSettings;
  RemoveTree(WorkDirectory);
  WriteString(StandardOutput, Format('logtest: %d checks, %d failed'#10, [Checks, Failures]));
  FlushStream(StandardOutput);
  if Failures > 0 then
    Halt(1);
end.
