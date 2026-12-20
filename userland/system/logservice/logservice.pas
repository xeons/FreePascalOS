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
  logservice - the system's log

  logservice [--directory DIRECTORY] [--port NAME] [--settings GROUP]
             [--spool DIRECTORY] [--no-kernel]

  Started by the service manager first of all (the logservice service,
  root). Keeps the records programs write (Sys.Logging), the kernel's
  log and the services' output (which the service manager hands over)
  in channels - System, Security, Application, Setup and those sources
  register - as journals on the disk (/var/log/journal, liblogging),
  and answers the log command and the Log Viewer (Sys.LogProtocol,
  Logging.Client).

    --directory DIRECTORY  where the journals are (/var/log/journal)
    --port NAME            the port served ("log")
    --settings GROUP       the settings group of its limits and sources
                           (Logging)
    --spool DIRECTORY      records programs left while it did not run
                           (/var/log/spool)
    --no-kernel            leave the kernel's log out (a second service
                           in a test)

  Tells the service manager it is ready once its port takes requests;
  a request to end (the service stopped, a shutdown) syncs the journals
  and ends it.
}
program LogServiceProgram;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.LogRecords,
  Sys.LogProtocol,
  Sys.Logging,
  Sys.ServiceControl,
  Sys.Threads,
  Sys.Streams,
  Util.CommandLine,
  Util.Messages,
  LogService.Settings,
  LogService.Store,
  LogService.Server,
  LogService.UserLogMirror;

const
  Usage = 'Usage: logservice [OPTION]...'#10 +
    'Keep the system''s log and answer its readers.'#10#10 +
    '      --directory=DIRECTORY  where the journals are (/var/log/journal)'#10 +
    '      --port=NAME            the port served (log)'#10 +
    '      --settings=GROUP       the settings group of its limits and sources (Logging)'#10 +
    '      --spool=DIRECTORY      records left while it did not run (/var/log/spool)'#10 +
    '      --no-kernel            leave the kernel''s log out'#10;

  OptionDirectory = 1;
  OptionPort = 2;
  OptionSettings = 3;
  OptionSpool = 4;
  OptionNoKernel = 5;

var
  JournalDirectory: string;
  PortName: string;
  SettingsGroup: string;
  SpoolFolder: string;
  ReadsKernel: Boolean;

procedure ReadOptions;
var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
begin
  JournalDirectory := DefaultJournalDirectory;
  PortName := LogServicePortName;
  SettingsGroup := DefaultSettingsGroup;
  SpoolFolder := SpoolDirectory;
  ReadsKernel := True;
  CommandLine := TCommandLine.Create([
    CommandOption(#0, 'directory', True, OptionDirectory),
    CommandOption(#0, 'port', True, OptionPort),
    CommandOption(#0, 'settings', True, OptionSettings),
    CommandOption(#0, 'spool', True, OptionSpool),
    CommandOption(#0, 'no-kernel', False, OptionNoKernel)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionDirectory: JournalDirectory := Value;
      OptionPort: PortName := Value;
      OptionSettings: SettingsGroup := Value;
      OptionSpool: SpoolFolder := Value;
      OptionNoKernel: ReadsKernel := False;
    end;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint('no operands are taken');
  CommandLine.Free;
end;

procedure Say(const Text: string);
begin
  PrintStringLine('logservice: ' + Text);
  FlushStream(StandardOutput);
end;

var
  Settings: TLogServiceSettings;
  Store: TLogStore;
  Server: TLogServer;
  Problems: TStringArray;
  Problem: string;
begin
  { Taking records in and keeping them: nobody waits on it
    (Kernel.ThreadQos). }
  SetThreadQos(ThreadQosUtility);
  ReadOptions;
  Settings := TLogServiceSettings.Create(SettingsGroup);
  Store := TLogStore.Create(JournalDirectory, Settings);
  if not Store.Open(Problems) then
  begin
    for Problem in Problems do
      Say(Problem);
    Say('no channel could be opened');
    Halt(1);
  end;
  Server := TLogServer.Create(Store, Settings, ReadsKernel);
  if not Server.OpenPort(PortName) then
  begin
    Say('the port ' + PortName + ' cannot be made (another log service runs)');
    Halt(1);
  end;
  for Problem in Problems do
  begin
    Say(Problem);
    Server.Say(SeverityWarning, ChannelSystem, LogEventStarted, Problem, []);
  end;
  { The system's service: what it keeps goes beside the kernel's boot
    log too (LogService.UserLogMirror). }
  if PortName = LogServicePortName then
    StartUserLogMirror;
  Server.TakeSpool(SpoolFolder);
  Server.Say(SeverityInfo, ChannelSystem, LogEventStarted, Format('the log service started (boot %d, journals in %s)',
    [Store.BootNumber, Store.Directory]), ['Boot', IntToStr(Store.BootNumber), 'Directory', Store.Directory]);
  Say(Format('serving %s, boot %d, journals in %s', [PortName, Store.BootNumber, Store.Directory]));
  NotifyServiceReady;
  Server.Run;
  Server.Free;
  Store.Free;
  Settings.Free;
end.
