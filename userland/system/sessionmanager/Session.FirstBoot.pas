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
  The first boot of a system not set up yet (Sys.FirstBoot), in
  graphical mode: before the login window, the session manager runs the
  installer's first-boot mode (/app/installer/installer --first-boot)
  when the image has the installer, else a terminal running
  /bin/setup --first-boot, as root, and shows the login window (or logs
  the automatic user in) once it ends. Says "session: first-boot setup
  started (PROGRAM)" and "session: first-boot setup ended (status S)".
}
unit Session.FirstBoot;

{$mode objfpc}
{$H+}

interface

type
  TFirstBootEndedEvent = procedure of object;

{ Starts the setup if the system is not set up; False (and OnEnded is
  never called) when there is nothing to do or it could not start. }
function StartFirstBootSetup(OnEnded: TFirstBootEndedEvent): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.FirstBoot,
  Sys.Objects,
  Sys.Processes,
  Windowing.HandleWatches,
  Session.Report;

const
  TerminalProgram = '/app/terminal/terminal';

var
  SetupProcess: Int64 = NoHandle;
  SetupEnded: TFirstBootEndedEvent = nil;

type
  TSetupWatch = class
    procedure Ended(Handle: Int64);
  end;

var
  Watch: TSetupWatch = nil;

procedure TSetupWatch.Ended(Handle: Int64);
var
  ExitCode: LongInt;
begin
  StopWatchingHandle(SetupProcess);
  if WaitForProgramWithTimeout(SetupProcess, 0, ExitCode) <> ErrorNone then
    ExitCode := -1;
  CloseHandle(SetupProcess);
  SetupProcess := NoHandle;
  Say(Format('first-boot setup ended (status %d)', [ExitCode]));
  if FirstBootPending then
    Say('the system is still not set up: it is asked again at the next start');
  if Assigned(SetupEnded) then
    SetupEnded();
end;

function SetupArguments: TStringArray;
begin
  if IsProgramFile(FirstBootInstaller) then
    Result := TStringArray.Create(FirstBootInstaller, FirstBootModeOption)
  else
    Result := TStringArray.Create(TerminalProgram, '-e', FirstBootProgram, FirstBootModeOption);
end;

function StartFirstBootSetup(OnEnded: TFirstBootEndedEvent): Boolean;
var
  Arguments: TStringArray;
  ArgumentPointers: array of PChar;
  Options: TProcessOptions;
  Index: Integer;
begin
  Result := False;
  if not FirstBootPending then
    Exit;
  Arguments := SetupArguments;
  SetLength(ArgumentPointers, Length(Arguments) + 1);
  for Index := 0 to High(Arguments) do
    ArgumentPointers[Index] := PChar(Arguments[Index]);
  ArgumentPointers[High(ArgumentPointers)] := nil;
  DefaultProcessOptions(Options);
  Options.GroupId := GroupNew;
  SetupProcess := StartProgram(PChar(Arguments[0]), @ArgumentPointers[0], Options);
  if SetupProcess < 0 then
  begin
    Say('cannot start the first-boot setup (' + Arguments[0] + ')');
    SetupProcess := NoHandle;
    Exit;
  end;
  SetupEnded := OnEnded;
  if Watch = nil then
    Watch := TSetupWatch.Create;
  WatchHandle(SetupProcess, @Watch.Ended);
  Say('first-boot setup started (' + Arguments[0] + ')');
  Result := True;
end;

end.
