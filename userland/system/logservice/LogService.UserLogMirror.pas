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

(*
  Every record the system's log service keeps, but the kernel's own
  lines, also goes to the kernel's user log (/dev/userlog, Io.UserLog) as
  a line of text:

    SEVERITY SOURCE[PID] USER: MESSAGE {NAME=VALUE ...}

  The kernel writes those lines beside its own boot log, user-N.log
  with boot-N.log's N, and flushes them every second as it does its own
  (Io.UserLogFile): so what the services and programs logged survives a
  live system (whose journals are in memory), a reset and a power-off,
  and can be read on another machine next to the kernel's log. The
  kernel's lines are in boot-N.log already. Only the system's service
  (the default port) does this, not a second one run for tests.
*)
unit LogService.UserLogMirror;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords;

{ Opens /dev/userlog; without it (not root, an older kernel) nothing is
  mirrored. }
procedure StartUserLogMirror;
procedure MirrorRecord(const LogRecord: TLogRecord);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel;

const
  UserLogPath = '/dev/userlog';
  { The kernel cuts longer lines. }
  MaximumLineBytes = 1000;

var
  UserLog: Int64 = -1;

procedure StartUserLogMirror;
begin
  if UserLog < 0 then
    UserLog := KernelOpen(PChar(UserLogPath), OpenWrite);
end;

function OneLine(const Text: string): string;
begin
  Result := StringReplace(StringReplace(Text, #13, '', [rfReplaceAll]), #10, ' | ', [rfReplaceAll]);
end;

function FormatMirroredLine(const LogRecord: TLogRecord): string;
var
  Index: LongInt;
begin
  Result := SeverityNames[LogRecord.Severity] + ' ' + LogRecord.Source;
  if LogRecord.ProcessId <> 0 then
    Result := Result + '[' + IntToStr(LogRecord.ProcessId) + ']';
  if (LogRecord.UserName <> '') and (LogRecord.UserName <> 'root') then
    Result := Result + ' ' + LogRecord.UserName;
  Result := Result + ': ' + OneLine(LogRecord.Message);
  if Length(LogRecord.Fields) > 0 then
  begin
    Result := Result + ' {';
    for Index := 0 to High(LogRecord.Fields) do
    begin
      if Index > 0 then
        Result := Result + ' ';
      Result := Result + LogRecord.Fields[Index].Name + '=' + OneLine(LogRecord.Fields[Index].Value);
    end;
    Result := Result + '}';
  end;
  if Length(Result) > MaximumLineBytes then
    SetLength(Result, MaximumLineBytes);
end;

procedure MirrorRecord(const LogRecord: TLogRecord);
var
  Line: string;
begin
  if (UserLog < 0) or ((LogRecord.Flags and LogRecordFlagKernel) <> 0) then
    Exit;
  Line := FormatMirroredLine(LogRecord) + #10;
  KernelWrite(UserLog, @Line[1], Length(Line));
end;

end.
