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
  The launcher's network work, off the window's thread: listing the
  versions, signing in (waiting for the code to be entered), and getting
  a version ready and starting it. The window looks at the worker's
  state a few times a second (State) and may stop it (Stop); the worker
  never touches the window or the settings - what is to be kept (a new
  refresh token) is in its state when it ends.
}
unit McLauncher.Worker;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  McLauncher.Settings,
  McLauncher.Web;

type
  TLauncherTask = (TaskListVersions, TaskSignIn, TaskPlay);

  TLauncherState = record
    Finished: Boolean;
    Succeeded: Boolean;
    Status: string;
    Problem: string;
    Done: Int64;
    Total: Int64;
    { While the player is to enter a code. }
    UserCode: string;
    VerificationUri: string;
    PlayerName: string;
    { A refresh token to keep in place of the old one ('' none new). }
    NewRefreshToken: string;
    { TaskListVersions: the releases, newest first, and the latest. }
    Releases: TStringArray;
    LatestRelease: string;
    { TaskPlay: the version started. }
    StartedVersion: string;
    { The Java and LWJGL natives it was started with. }
    StartedJava: string;
    StartedNatives: string;
  end;

  TLauncherWorker = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FState: TLauncherState;
    FTask: TLauncherTask;
    FSettings: TLauncherSettings;
    FVersionId: string;
    FStopWanted: Boolean;
    FWeb: TWebClient;
    function StopWanted: Boolean;
    procedure Report(Done, Total: Int64; const What: string);
    procedure SetStatus(const Text: string);
    procedure Fail(const Problem: string);
    procedure ListVersions;
    procedure SignIn;
    procedure Play;
  protected
    procedure Execute; override;
  public
    { VersionId: TaskPlay's version ('' the latest release). }
    constructor Create(Task: TLauncherTask; constref Settings: TLauncherSettings; const VersionId: string);
    destructor Destroy; override;
    function State: TLauncherState;
    procedure Stop;
  end;

implementation

uses
  McLauncher.Accounts,
  McLauncher.Arguments,
  McLauncher.GameFiles,
  McLauncher.Paths,
  McLauncher.SignIn,
  McLauncher.Versions,
  McLauncher.Launching,
  McLauncher.Runtimes,
  Sys.Objects;

constructor TLauncherWorker.Create(Task: TLauncherTask; constref Settings: TLauncherSettings;
  const VersionId: string);
begin
  InitCriticalSection(FLock);
  FTask := Task;
  FSettings := Settings;
  FVersionId := VersionId;
  FState := Default(TLauncherState);
  FWeb := TWebClient.Create;
  FreeOnTerminate := False;
  inherited Create(False);
end;

destructor TLauncherWorker.Destroy;
begin
  Stop;
  WaitFor;
  FWeb.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function TLauncherWorker.State: TLauncherState;
begin
  EnterCriticalSection(FLock);
  try
    Result := FState;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLauncherWorker.Stop;
begin
  EnterCriticalSection(FLock);
  FStopWanted := True;
  LeaveCriticalSection(FLock);
  FWeb.Cancel;
end;

function TLauncherWorker.StopWanted: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FStopWanted;
  LeaveCriticalSection(FLock);
end;

procedure TLauncherWorker.Report(Done, Total: Int64; const What: string);
begin
  EnterCriticalSection(FLock);
  FState.Done := Done;
  FState.Total := Total;
  FState.Status := What;
  LeaveCriticalSection(FLock);
end;

procedure TLauncherWorker.SetStatus(const Text: string);
begin
  Report(0, 0, Text);
end;

procedure TLauncherWorker.Fail(const Problem: string);
begin
  EnterCriticalSection(FLock);
  FState.Problem := Problem;
  LeaveCriticalSection(FLock);
end;

procedure TLauncherWorker.ListVersions;
var
  Fetcher: TGameFileFetcher;
  List: TVersionList;
  Releases: TStringArray;
  Index: Integer;
begin
  Fetcher := TGameFileFetcher.Create(FWeb, GameFoldersAt(FSettings.GameFolder), @Report, @StopWanted);
  try
    if not Fetcher.FetchVersionList(List) then
    begin
      Fail(Fetcher.Problem);
      Exit;
    end;
  finally
    Fetcher.Free;
  end;
  Releases := nil;
  for Index := 0 to High(List.Versions) do
    if List.Versions[Index].Kind = 'release' then
    begin
      SetLength(Releases, Length(Releases) + 1);
      Releases[High(Releases)] := List.Versions[Index].Id;
    end;
  EnterCriticalSection(FLock);
  FState.Releases := Releases;
  FState.LatestRelease := List.LatestRelease;
  FState.Succeeded := True;
  LeaveCriticalSection(FLock);
end;

procedure TLauncherWorker.SignIn;
var
  Code: TDeviceCode;
  Tokens: TMicrosoftTokens;
  Account: TMinecraftAccount;
  Problem: string;
begin
  SetStatus('Asking Microsoft for a code...');
  if not RequestDeviceCode(FWeb, FSettings.ClientId, Code, Problem) then
  begin
    Fail(Problem);
    Exit;
  end;
  EnterCriticalSection(FLock);
  FState.UserCode := Code.UserCode;
  FState.VerificationUri := Code.VerificationUri;
  FState.Status := 'Waiting for the code to be entered...';
  LeaveCriticalSection(FLock);
  if not WaitForSignIn(FWeb, FSettings.ClientId, Code, @StopWanted, Tokens, Problem) then
  begin
    Fail(Problem);
    Exit;
  end;
  EnterCriticalSection(FLock);
  FState.UserCode := '';
  FState.NewRefreshToken := Tokens.RefreshToken;
  FState.Status := 'Signing in to Xbox Live and Minecraft...';
  LeaveCriticalSection(FLock);
  if not SignInToMinecraft(FWeb, Tokens.AccessToken, Account, Problem) then
  begin
    Fail(Problem);
    Exit;
  end;
  EnterCriticalSection(FLock);
  FState.PlayerName := Account.PlayerName;
  FState.Succeeded := True;
  LeaveCriticalSection(FLock);
end;

procedure TLauncherWorker.Play;
var
  Tokens: TMicrosoftTokens;
  Account: TMinecraftAccount;
  Fetcher: TGameFileFetcher;
  Folders: TGameFolders;
  List: TVersionList;
  Details: TVersionDetails;
  Choices: TLaunchChoices;
  Arguments: TStringArray;
  VersionId: string;
  Problem: string;
  Process: Int64;
  Java: TJavaChoice;
  Natives: string;
begin
  if FSettings.RefreshToken = '' then
  begin
    Fail('sign in first');
    Exit;
  end;
  SetStatus('Signing in...');
  if not RefreshSignIn(FWeb, FSettings.ClientId, FSettings.RefreshToken, Tokens, Problem) then
  begin
    Fail(Problem);
    Exit;
  end;
  EnterCriticalSection(FLock);
  FState.NewRefreshToken := Tokens.RefreshToken;
  LeaveCriticalSection(FLock);
  if not SignInToMinecraft(FWeb, Tokens.AccessToken, Account, Problem) then
  begin
    Fail(Problem);
    Exit;
  end;
  EnterCriticalSection(FLock);
  FState.PlayerName := Account.PlayerName;
  LeaveCriticalSection(FLock);
  Folders := GameFoldersAt(FSettings.GameFolder);
  Fetcher := TGameFileFetcher.Create(FWeb, Folders, @Report, @StopWanted);
  try
    VersionId := FVersionId;
    if VersionId = '' then
    begin
      if not Fetcher.FetchVersionList(List) then
      begin
        Fail(Fetcher.Problem);
        Exit;
      end;
      VersionId := List.LatestRelease;
    end;
    if not Fetcher.PrepareVersion(VersionId, Details) then
    begin
      Fail(Fetcher.Problem);
      Exit;
    end;
  finally
    Fetcher.Free;
  end;
  Choices := Default(TLaunchChoices);
  Choices.GameFolder := Folders.Root;
  Choices.LibrariesFolder := LibrariesFolder(Folders);
  Choices.AssetsFolder := AssetsFolder(Folders);
  Choices.NativesFolder := NativesFolder(Folders, Details.Id);
  Choices.ClientJar := ClientJarPath(Folders, Details.Id);
  if Details.LoggingArgument <> '' then
    Choices.LoggingConfigPath := LogConfigPath(Folders, Details.LoggingFile.Path);
  Choices.PlayerName := Account.PlayerName;
  Choices.PlayerId := Account.PlayerId;
  Choices.AccessToken := Account.AccessToken;
  Choices.Xuid := Account.Xuid;
  Choices.ClientId := FSettings.ClientId;
  Choices.MemoryMegabytes := FSettings.MemoryMegabytes;
  if not ChooseRuntime(WantedJavaMajor(Details.JavaMajor), FindRuntimes(SystemJvmRoot), FSettings.JavaOverrides,
     FSettings.JavaPath, Java, Problem) then
  begin
    Fail('Minecraft ' + Details.Id + ': ' + Problem);
    Exit;
  end;
  Natives := Format('LWJGL %s on the natives in %s', [Details.LwjglVersion, SystemLwjglFolder(Details)]);
  Arguments := GameCommandLine(Details, Choices);
  SetStatus('Starting Minecraft ' + Details.Id + '...');
  Process := StartGame(Java.JavaPath, Arguments, Folders.Root, GameLogPath(Folders),
    'java: ' + Java.Reason + LineEnding + 'lwjgl: ' + Natives + LineEnding + Java.JavaPath + ' ' +
    ShownCommandLine(Arguments, Account.AccessToken), Problem);
  if Process < 0 then
  begin
    Fail(Problem);
    Exit;
  end;
  CloseHandle(Process);
  EnterCriticalSection(FLock);
  FState.StartedVersion := Details.Id;
  FState.StartedJava := Java.Reason;
  FState.StartedNatives := Natives;
  FState.Succeeded := True;
  LeaveCriticalSection(FLock);
end;

procedure TLauncherWorker.Execute;
begin
  try
    case FTask of
      TaskListVersions:
        ListVersions;
      TaskSignIn:
        SignIn;
      TaskPlay:
        Play;
    end;
  except
    on Error: Exception do
      Fail(Error.ClassName + ': ' + Error.Message);
  end;
  EnterCriticalSection(FLock);
  FState.Finished := True;
  LeaveCriticalSection(FLock);
end;

end.
