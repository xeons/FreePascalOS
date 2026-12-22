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
  Starting a service's program.

  Each service runs in a session of its own (ProcessNewSession), so
  stopping it ends whatever it started too. It runs as its user (the
  user's ids and groups, through the kernel), in "/", with a small
  environment: PATH, HOME, USER, LOGNAME, SHELL, TERM, LANG (C.UTF-8,
  the locale C programs read), and SERVICE_NAME
  and SERVICE_PORT for telling the manager it is ready
  (Sys.ServiceControl). A service on the console gets the console as
  its three standard handles and its foreground (it may read it: login);
  any other reads nothing (/dev/null) and writes into pipes whose text
  the manager adds to its log file and the system's log
  (Services.OutputRelays).
}
unit Services.Launch;

{$mode objfpc}
{$H+}

interface

uses
  Services.Catalog;

var
  { The port the manager serves, told to every service. }
  ControlPortName: string;

{ Starts Service's program: ErrorNone with its process handle and id
  (and its log handle) set in Service, or an error code with Reason set. }
function LaunchService(Service: TService): LongInt;

implementation

uses
  Sys.SchedulingGroups,
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Objects,
  Sys.Processes,
  Sys.OutputLevels,
  Sys.ServiceControl,
  Util.Commands,
  Util.Logins,
  Services.Logs,
  Services.OutputRelays;

type
  TLaunchEnvironment = record
    Texts: array of string;
    Values: TTextVector;
  end;

procedure AddVariable(var Environment: TLaunchEnvironment; const Name, Value: string);
begin
  SetLength(Environment.Texts, Length(Environment.Texts) + 1);
  Environment.Texts[High(Environment.Texts)] := Name + '=' + Value;
end;

procedure BuildEnvironment(Service: TService; const Account: TLoginAccount; var Environment: TLaunchEnvironment);
var
  Index: LongInt;
begin
  Environment.Texts := nil;
  AddVariable(Environment, 'PATH', '/bin:/usr/local/bin');
  AddVariable(Environment, 'HOME', Account.Home);
  AddVariable(Environment, 'USER', Account.Name);
  AddVariable(Environment, 'LOGNAME', Account.Name);
  AddVariable(Environment, 'SHELL', Account.Shell);
  AddVariable(Environment, 'TERM', 'console');
  AddVariable(Environment, 'LANG', 'C.UTF-8');
  AddVariable(Environment, ServiceNameVariable, Service.Definition.Name);
  AddVariable(Environment, ServicePortVariable, ControlPortName);
  Environment.Values := TextVector(Environment.Texts);
end;

{ The program's path, its arguments and a closing nil, pointing into
  Service's strings. }
function BuildArguments(Service: TService): TTextVector;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Service.Definition.Arguments) + 2);
  Result[0] := PChar(Service.Definition.ProgramPath);
  for Index := 0 to High(Service.Definition.Arguments) do
    Result[Index + 1] := PChar(Service.Definition.Arguments[Index]);
  Result[High(Result)] := nil;
end;

{ A service with cpu-weight or cpu-max: into its group "service.NAME",
  made (or found) and given the limits; what the service starts follows
  it. }
procedure PlaceInServiceGroup(Service: TService);
var
  Name: string;
  Id: Int64;
begin
  if Service.Definition.CpuWeight = 0 then
    Exit;
  Name := 'service.' + Service.Definition.Name;
  Id := FindSchedulingGroup(Name);
  if Id = 0 then
    Id := CreateSchedulingGroup(Name);
  if Id <= 0 then
    Exit;
  SetSchedulingGroupLimits(LongWord(Id), Service.Definition.CpuWeight, Service.Definition.CpuQuotaNanoseconds,
    Service.Definition.CpuPeriodNanoseconds);
  MoveToSchedulingGroup(Service.ProcessId, LongWord(Id));
end;

function LaunchService(Service: TService): LongInt;
var
  Account: TLoginAccount;
  Environment: TLaunchEnvironment;
  Arguments: TTextVector;
  Options: TProcessOptions;
  NullInput: Int64;
  OutputPipe: Int64;
  ErrorPipe: Int64;
  Process: Int64;
begin
  OutputPipe := NoHandle;
  ErrorPipe := NoHandle;
  if not FindLoginAccount(Service.Definition.UserName, Account) then
  begin
    Service.Reason := 'its user ' + Service.Definition.UserName + ' does not exist';
    Exit(ErrorNotFound);
  end;
  BuildEnvironment(Service, Account, Environment);
  Arguments := BuildArguments(Service);
  DefaultProcessOptions(Options);
  Options.Environment := @Environment.Values[0];
  Options.WorkingDirectory := '/';
  Options.Identity := @Account.Identity;
  Options.NewSession := True;
  NullInput := NoHandle;
  if Service.Definition.OnConsole then
    Options.GroupId := GroupNewInForeground
  else
  begin
    Options.GroupId := GroupNew;
    NullInput := OpenFile('/dev/null', OpenRead or OpenWrite);
    Options.InputHandle := NullInput;
    Service.LogHandle := OpenServiceLog(Service.Definition.Name, 'starting ' + Service.Definition.ProgramPath);
    if CreateRelays(Service.Definition.Name, Service.Definition.ProgramPath, Account.Name, Account.Identity.UserId,
      Service.LogHandle, OutputPipe, ErrorPipe) then
    begin
      { The relays add to the log file now; they read level markers. }
      Service.LogHandle := NoHandle;
      Options.OutputHandle := OutputPipe;
      Options.ErrorHandle := ErrorPipe;
      AddVariable(Environment, OutputLevelsVariable, '1');
      Environment.Values := TextVector(Environment.Texts);
      Options.Environment := @Environment.Values[0];
    end
    else if Service.LogHandle <> NoHandle then
    begin
      Options.OutputHandle := Service.LogHandle;
      Options.ErrorHandle := Service.LogHandle;
    end
    else
    begin
      Options.OutputHandle := NullInput;
      Options.ErrorHandle := NullInput;
    end;
  end;
  Process := StartProgram(PChar(Service.Definition.ProgramPath), @Arguments[0], Options);
  if NullInput >= 0 then
    CloseFile(NullInput);
  { The service holds the pipes' ends now: once it and what it starts
    have closed them, the relays hear the end. }
  if OutputPipe <> NoHandle then
    CloseHandle(OutputPipe);
  if ErrorPipe <> NoHandle then
    CloseHandle(ErrorPipe);
  if Process >= 0 then
    SetRelayProcess(Service.Definition.Name, QWord(ProcessIdOf(Process)));
  if Process < 0 then
  begin
    if Service.LogHandle <> NoHandle then
      CloseFile(Service.LogHandle);
    Service.LogHandle := NoHandle;
    Service.Reason := 'could not start ' + Service.Definition.ProgramPath;
    Exit(LongInt(-Process));
  end;
  Service.ProcessHandle := Process;
  Service.ProcessId := QWord(ProcessIdOf(Process));
  PlaceInServiceGroup(Service);
  Result := ErrorNone;
end;

end.
