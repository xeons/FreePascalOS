{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The FreePascalOS part of TCustomDaemonApplication (fcl-extra). A
    daemon here is a service the service manager starts and keeps
    running in the foreground (/etc/services: its output goes to
    /var/log/NAME.log); installing one is adding it there, which the
    application does not do itself. --background (-b) starts the program
    again, without the option, in a session and group of its own with
    its standard handles on /dev/null, and ends the first copy. Asked to
    end (kill, the service manager stopping it, the shutdown, Ctrl-C:
    Sys.Termination), the application stops its daemons and ends. Part
    of the FreePascalOS patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

uses
  Abi.SystemCalls, Sys.Processes, Sys.Termination;

Resourcestring
  SErrFailedToStartBackground = 'Failed to start the daemon in the background (error %d).';

{ Starts this program again without --background/-b, detached from the
  terminal, and ends this copy. }
procedure DaemonizeProgram;
var
  Arguments : array of AnsiString;
  ArgumentList : array of PChar;
  Options : TProcessOptions;
  NullHandle : THandle;
  Started : Int64;
  Index, Count : Integer;
begin
  Arguments := nil;
  for Index := 1 to ParamCount do
    if (ParamStr(Index) <> '-b') and (ParamStr(Index) <> '--background') then
      begin
      Count := Length(Arguments);
      SetLength(Arguments, Count + 1);
      Arguments[Count] := ParamStr(Index);
      end;
  ArgumentList := nil;
  SetLength(ArgumentList, Length(Arguments) + 2);
  ArgumentList[0] := PChar(ParamStr(0));
  for Index := 0 to High(Arguments) do
    ArgumentList[Index + 1] := PChar(Arguments[Index]);
  ArgumentList[Length(Arguments) + 1] := nil;
  NullHandle := FileOpen('/dev/null', fmOpenReadWrite);
  DefaultProcessOptions(Options);
  Options.WorkingDirectory := '/';
  Options.InputHandle := NullHandle;
  Options.OutputHandle := NullHandle;
  Options.ErrorHandle := NullHandle;
  Options.GroupId := GroupNew;
  Options.NewSession := True;
  Started := StartProgram(PChar(ParamStr(0)), @ArgumentList[0], Options);
  if NullHandle <> THandle(-1) then
    FileClose(NullHandle);
  if Started < 0 then
    raise Exception.CreateFmt(SErrFailedToStartBackground, [-Started]);
  FileClose(THandle(Started));
  Halt(0);
end;

{ ---------------------------------------------------------------------
  TCustomDaemonApplication
  ---------------------------------------------------------------------}

Const
  SERVICE_CONTROL_STOP                  = $00000001;
  SERVICE_CONTROL_PAUSE                 = $00000002;
  SERVICE_CONTROL_CONTINUE              = $00000003;
  SERVICE_CONTROL_INTERROGATE           = $00000004;
  SERVICE_CONTROL_SHUTDOWN              = $00000005;

function TCustomDaemonApplication.RunGUIloop(P: Pointer): integer;
begin
  Result := 0;
end;

procedure TCustomDaemonApplication.SysInstallDaemon(Daemon: TCustomDaemon);
begin
end;

procedure TCustomDaemonApplication.SysUnInstallDaemon(Daemon: TCustomDaemon);
begin
end;

procedure TCustomDaemonApplication.SysStartUnInstallDaemons;
begin
end;

procedure TCustomDaemonApplication.SysEndUnInstallDaemons;
begin
end;

procedure TCustomDaemonApplication.SysStartInstallDaemons;
begin
end;

procedure TCustomDaemonApplication.SysEndInstallDaemons;
begin
end;

procedure TCustomDaemonApplication.SysStartRunDaemons;
begin
  if Application.HasOption('b','background') then
    DaemonizeProgram;
end;

procedure TCustomDaemonApplication.SysEndRunDaemons;
var
  Index : Integer;
  Controller : TDaemonController;
begin
  for Index := ComponentCount - 1 downto 0 do
    if Components[Index] is TDaemonController then
      begin
      Controller := Components[Index] as TDaemonController;
      Controller.Main(0, Nil); // Returns after starting the thread.
      end;
  if Assigned(GUIMainLoop) then
    GUIMainLoop
  else
    // Wait until everything has ended.
    while not Terminated do
      begin
      CheckSynchronize(100);
      end;
end;

procedure TCustomDaemonApplication.RemoveController(AController: TDaemonController);
begin
  FreeAndNil(AController.FDaemon);
  AController.Free;
end;

{ ---------------------------------------------------------------------
  TDaemonThread
  ---------------------------------------------------------------------}

procedure TDaemonThread.StartServiceExecute;
begin
end;

procedure TDaemonThread.CheckControlMessage(WaitForMessage : Boolean);
begin
  if WaitForMessage then // Don't hog the processor.
    Sleep(50);
end;

{ ---------------------------------------------------------------------
  TDaemonController
  ---------------------------------------------------------------------}

procedure TDaemonController.StartService;
begin
  Main(0, Nil);
end;

procedure TDaemonController.Main(Argc: DWord; Args: PPChar);
var
  DaemonThread : TThread;
begin
  FDaemon.Status := csStartPending;
  try
    DaemonThread := TDaemonThread.Create(FDaemon);
    DaemonThread.FreeOnTerminate := True;
    DaemonThread.OnTerminate := @FDaemon.DoThreadTerminate;
    DaemonThread.Start;
  except
    on E : Exception do
      FDaemon.LogMessage(Format(SErrDaemonStartFailed, [FDaemon.Definition.Name, E.Message]));
  end;
end;

procedure TDaemonController.Controller(ControlCode, EventType: DWord; EventData: Pointer);
begin
  // Send the control code to the daemon thread.
  TDaemonThread(Daemon.DaemonThread).HandleControlCode(ControlCode, 0, Nil);
end;

function TDaemonController.ReportStatus: Boolean;
var
  StatusText : String;
  DoLog : Boolean;
begin
  Result := True;
  StatusText := '';
  DoLog := True;
  if Assigned(FDaemon) then
    begin
    StatusText := Format(SDaemonStatus, [FDaemon.Definition.DisplayName,
      CurrentStatusNames[FDaemon.Status]]);
    if Assigned(FDaemon.Definition) then
      DoLog := FDaemon.Definition.LogStatusReport;
    end;
  if DoLog then
    Application.Log(etInfo, StatusText);
end;

{ ---------------------------------------------------------------------
  Global initialization/Finalization
  ---------------------------------------------------------------------}

{ An end request (kill, the service manager, the shutdown, Ctrl-C):
  the daemons stop and the application ends its loop. }
function DaemonEndRequested(const Request: TTerminationRequest): Boolean;
begin
  Application.StopDaemons(True);
  Application.Terminate;
  Result := True;
end;

Procedure SysInitDaemonApp;
begin
  AddTerminationHandler(@DaemonEndRequested);
end;

Procedure SysDoneDaemonApp;
begin
  RemoveTerminationHandler(@DaemonEndRequested);
end;
