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
  unshare - run a program with mounts of its own

  unshare -m [COMMAND [ARG]...]

  Gives itself a copy of its mount namespace and runs COMMAND in it (or
  "$SHELL -i", else /bin/sh -i): what COMMAND and the programs it starts
  mount and unmount stays theirs, except as shared mounts pass it on
  (mount --make-private / to stop that). Root only. Only mount
  namespaces exist, so -m (--mount) is the one option and may be left
  out.
}
program unshare;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Sys.Environment,
  Sys.Mounts,
  Sys.Processes,
  Util.Commands,
  Util.Messages,
  Sys.Streams;

const
  Usage = 'Usage: unshare [-m] [COMMAND [ARG]...]'#10 +
    'Run COMMAND with a copy of the mount namespace of its own.'#10#10 +
    '  -m, --mount   a new mount namespace (the only kind there is)'#10#10 +
    'If no command is given, run ''"$SHELL" -i'' (default: ''/bin/sh -i'').'#10;

  StatusUnshareFailed = 125;

{ The arguments from First on. }
function ArgumentsFrom(First: Integer): TStringArray;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, ArgumentTotal - First);
  for Index := First to ArgumentTotal - 1 do
    Result[Index - First] := Argument(Index);
end;

function ShellPath: string;
begin
  if not FindVariable('SHELL', Result) then
    Result := '/bin/sh';
end;

var
  Error: LongInt;
  Options: TProcessOptions;
  First: Integer;
begin
  First := 1;
  while First < ArgumentTotal do
  begin
    if Argument(First) = '--help' then
    begin
      PrintString(Usage);
      Halt(0);
    end;
    if (Argument(First) = '-m') or (Argument(First) = '--mount') then
      Inc(First)
    else if Argument(First) = '--' then
    begin
      Inc(First);
      Break;
    end
    else if Copy(Argument(First), 1, 1) = '-' then
    begin
      Report(Format('unknown option %s', [Argument(First)]));
      Halt(StatusUnshareFailed);
    end
    else
      Break;
  end;

  Error := EnterNewMountNamespace;
  if Error <> 0 then
    FailWithError(StatusUnshareFailed, Error, 'cannot make a mount namespace');

  DefaultProcessOptions(Options);
  if First < ArgumentTotal then
    RunCommandAndExit(ArgumentsFrom(First), Options);
  RunCommandAndExit([ShellPath, '-i'], Options);
end.
