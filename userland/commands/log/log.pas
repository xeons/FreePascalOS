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
  log - show, follow and export the system's log

  log [show] [OPTION]...           the records that match
  log -f | follow [OPTION]...      the last ten, then new ones as they come
  log export -F json -O FILE ...   the records into a file (text, json, csv)
  log channels                     the channels, their records and limits
  log sources                      the sources registered and seen
  log clear CHANNEL                every record of CHANNEL goes (administrators)
  log limits CHANNEL [-m SIZE] [-d DAYS]   how much CHANNEL keeps (setting it:
                                   administrators)
  log write [-s SOURCE] [-p LEVEL] [-e ID] [-c CHANNEL] [-a NAME=VALUE]... MESSAGE
  log register SOURCE [CHANNEL]    the source is the caller's user's
  log debug SOURCE on|off          keep the source's debug records or not

  Talks to the log service (Sys.LogProtocol, through liblogging's
  Logging.Client). Filters: -c channel, -p severity (or worse), -s
  source, -k the kernel, -P process, -u user, -e event, -S/-U a time
  range, -b this boot, -g text, -n the last N; --sort and -r the order;
  -x every part of each record, -F the format. Users read the
  Application channel and their own records of System and Setup; the
  Security channel is for administrators (root, "wheel") and the group
  "logreaders". The exit status is 0, or 1 when the service refused or
  does not run.
}
program LogCommand;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  LogTool.Options,
  LogTool.Reading,
  LogTool.Administration;

var
  Options: TLogOptions;
  Status: LongInt;
begin
  ReadLogOptions(Options);
  case Options.Command of
    CommandFollow: Status := FollowRecords(Options);
    CommandExport: Status := ExportRecords(Options);
    CommandChannels: Status := ListChannels;
    CommandSources: Status := ListSources;
    CommandClear: Status := ClearChannel(Options);
    CommandLimits: Status := ShowOrSetLimits(Options);
    CommandWrite: Status := WriteRecord(Options);
    CommandRegister: Status := RegisterSource(Options);
    CommandDebug: Status := SwitchDebug(Options);
  else
    Status := ShowRecords(Options);
  end;
  Halt(Status);
end.
