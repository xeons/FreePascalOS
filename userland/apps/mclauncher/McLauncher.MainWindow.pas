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
  The launcher's window.

    Account: NAME             Sign In... / Sign Out
    (while signing in: where to go, the code, Copy Code, Open Page)
    Version: [Latest release (ID) | ID | ...]
    what is happening, and a progress bar
                                                   Play   Close

  Sign In asks Microsoft for a code and shows it; the player enters it
  in a browser (Open Page starts the system's browser there). Play signs
  in again with the kept refresh token, gets the version ready and
  starts the game; the window stays open, for the next game. The work is
  done by McLauncher.Worker; the window looks at it five times a second.
}
unit McLauncher.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.FlowPanel,
  Controls.ProgressBar,
  Controls.Timers,
  McLauncher.Settings,
  McLauncher.Worker;

type
  TLauncherWindow = class(TControlWindow)
  private
    FSettings: TLauncherSettings;
    FAccountLabel: TLabel;
    FSignInButton: TButton;
    FSignOutButton: TButton;
    FCodeIntro: TLabel;
    FCodeRow: TFlowLayoutPanel;
    FCodeLabel: TLabel;
    FVersionBox: TComboBox;
    FStatusLabel: TLabel;
    FProgress: TProgressBar;
    FPlayButton: TButton;
    FTimer: TTimer;
    FWorker: TLauncherWorker;
    FTask: TLauncherTask;
    FReleases: array of string;
    FShownCode: string;
    procedure BuildAccountRow;
    procedure BuildCodeRows;
    procedure BuildVersionRow;
    procedure BuildStatus;
    procedure BuildButtons;
    function AddRow: TFlowLayoutPanel;
    function AddButton(Row: TFlowLayoutPanel; const Caption: string; Width: LongInt; Handler: TControlEvent): TButton;
    procedure ShowAccount(const PlayerName: string);
    procedure ShowCode(const UserCode, VerificationUri: string);
    procedure ShowStatus(const Text: string);
    procedure Start(Task: TLauncherTask; const VersionId: string);
    procedure Finish(constref State: TLauncherState);
    procedure FillVersions(constref State: TLauncherState);
    procedure UpdateButtons;
    function ChosenVersion: string;
    procedure TimerTicked(Sender: TTimer);
    procedure SignInClicked(Sender: TControl);
    procedure SignOutClicked(Sender: TControl);
    procedure CopyCodeClicked(Sender: TControl);
    procedure OpenPageClicked(Sender: TControl);
    procedure PlayClicked(Sender: TControl);
    procedure CloseClicked(Sender: TControl);
  protected
    procedure CloseRequested; override;
  public
    constructor Create;
    destructor Destroy; override;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Windowing.Windows,
  Controls.Clipboard,
  Controls.ControlLooks,
  Controls.LayoutRules,
  Controls.FlowArrangement,
  Controls.MessageBoxes,
  Sys.Objects,
  Sys.Processes,
  Util.Commands,
  McLauncher.Output;

const
  ProgramName = 'Minecraft Launcher';
  WindowWidth = 500;
  WindowHeight = 290;
  Padding = 10;
  ButtonHeight = 26;
  PollInterval = 200;
  CodePointTenths = 200;
  TaskWords: array[TLauncherTask] of string = ('list the versions', 'sign in', 'start the game');

constructor TLauncherWindow.Create;
begin
  inherited Create(ProgramName, 160, 120, WindowWidth, WindowHeight);
  IconName := 'app-mclauncher';
  FSettings := RememberedSettings;
  BuildButtons;
  BuildAccountRow;
  BuildCodeRows;
  BuildVersionRow;
  BuildStatus;
  if FSettings.RefreshToken <> '' then
    ShowAccount('')
  else
    ShowAccount('-');
  ShowCode('', '');
  FTimer := TTimer.Create(Self);
  FTimer.Interval := PollInterval;
  FTimer.OnTimer := @TimerTicked;
  FTimer.Start;
  Start(TaskListVersions, '');
end;

destructor TLauncherWindow.Destroy;
begin
  FTimer.Free;
  FWorker.Free;
  inherited Destroy;
end;

{ --- Building ------------------------------------------------------------------------------- }

function TLauncherWindow.AddRow: TFlowLayoutPanel;
begin
  Result := TFlowLayoutPanel.Create(Root);
  Result.Align := AlignTop;
  Result.AutoSize := True;
  Result.ContentPadding := MakeSpacing(Padding, Padding, Padding, 0);
end;

function TLauncherWindow.AddButton(Row: TFlowLayoutPanel; const Caption: string; Width: LongInt;
  Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(Row);
  Result.Text := Caption;
  Result.SetBounds(0, 0, Width, ButtonHeight);
  Result.Margins := MakeSpacing(6, 0, 0, 0);
  Result.OnClick := Handler;
end;

procedure TLauncherWindow.BuildAccountRow;
var
  Row: TFlowLayoutPanel;
  Caption: TLabel;
begin
  Row := AddRow;
  Caption := TLabel.Create(Row);
  Caption.Text := 'Account:';
  Caption.ShowsMnemonic := False;
  Caption.AutoSize := True;
  Caption.Margins := MakeSpacing(0, 5, 8, 0);
  FAccountLabel := TLabel.Create(Row);
  FAccountLabel.ShowsMnemonic := False;
  FAccountLabel.SetBounds(0, 0, 210, ButtonHeight);
  FAccountLabel.Margins := MakeSpacing(0, 5, 0, 0);
  FSignInButton := AddButton(Row, '&Sign In...', 90, @SignInClicked);
  FSignOutButton := AddButton(Row, 'Sign &Out', 80, @SignOutClicked);
end;

procedure TLauncherWindow.BuildCodeRows;
var
  Font: TControlFont;
begin
  FCodeIntro := TLabel.Create(Root);
  FCodeIntro.Align := AlignTop;
  FCodeIntro.ShowsMnemonic := False;
  FCodeIntro.WordWrap := True;
  FCodeIntro.SetBounds(0, 0, WindowWidth - 2 * Padding, 36);
  FCodeIntro.Margins := MakeSpacing(Padding, Padding, Padding, 0);
  FCodeRow := AddRow;
  FCodeLabel := TLabel.Create(FCodeRow);
  FCodeLabel.ShowsMnemonic := False;
  Font := FCodeLabel.OwnFont;
  Font.PointTenths := CodePointTenths;
  Font.Bold := True;
  FCodeLabel.OwnFont := Font;
  FCodeLabel.SetBounds(0, 0, 200, 34);
  AddButton(FCodeRow, '&Copy Code', 90, @CopyCodeClicked);
  AddButton(FCodeRow, 'Open &Page', 90, @OpenPageClicked);
end;

procedure TLauncherWindow.BuildVersionRow;
var
  Row: TFlowLayoutPanel;
  Caption: TLabel;
begin
  Row := AddRow;
  Caption := TLabel.Create(Row);
  Caption.Text := '&Version:';
  Caption.AutoSize := True;
  Caption.Margins := MakeSpacing(0, 5, 8, 0);
  FVersionBox := TComboBox.Create(Row);
  FVersionBox.SetBounds(0, 0, 240, 24);
end;

procedure TLauncherWindow.BuildStatus;
begin
  FStatusLabel := TLabel.Create(Root);
  FStatusLabel.Align := AlignTop;
  FStatusLabel.ShowsMnemonic := False;
  FStatusLabel.WordWrap := True;
  FStatusLabel.SetBounds(0, 0, WindowWidth - 2 * Padding, 36);
  FStatusLabel.Margins := MakeSpacing(Padding, Padding, Padding, 0);
  FProgress := TProgressBar.Create(Root);
  FProgress.Align := AlignTop;
  FProgress.SetBounds(0, 0, WindowWidth - 2 * Padding, 16);
  FProgress.Margins := MakeSpacing(Padding, 6, Padding, 0);
  FProgress.Maximum := 1000;
end;

procedure TLauncherWindow.BuildButtons;
var
  Row: TFlowLayoutPanel;
  Button: TButton;
begin
  Row := TFlowLayoutPanel.Create(Root);
  Row.Align := AlignBottom;
  Row.AutoSize := True;
  Row.FlowDirection := FlowRightToLeft;
  Row.ContentPadding := MakeSpacing(Padding, 0, Padding, Padding);
  Button := AddButton(Row, 'Close', 80, @CloseClicked);
  CancelControl := Button;
  FPlayButton := AddButton(Row, '&Play', 100, @PlayClicked);
  DefaultControl := FPlayButton;
end;

{ --- Showing -------------------------------------------------------------------------------- }

{ PlayerName '' signed in (the name known after the next sign-in), '-'
  signed out. }
procedure TLauncherWindow.ShowAccount(const PlayerName: string);
begin
  if PlayerName = '-' then
    FAccountLabel.Text := 'not signed in'
  else if PlayerName = '' then
    FAccountLabel.Text := 'signed in'
  else
    FAccountLabel.Text := PlayerName;
  UpdateButtons;
end;

procedure TLauncherWindow.ShowCode(const UserCode, VerificationUri: string);
begin
  FShownCode := UserCode;
  FCodeIntro.Visible := UserCode <> '';
  FCodeRow.Visible := UserCode <> '';
  if UserCode = '' then
    Exit;
  FCodeIntro.Text := 'Open ' + VerificationUri + ' in a browser (on any computer or phone), enter this code ' +
    'and sign in with the Microsoft account that owns Minecraft:';
  FCodeLabel.Text := UserCode;
  Say('code ' + UserCode + ' at ' + VerificationUri);
end;

procedure TLauncherWindow.ShowStatus(const Text: string);
begin
  if FStatusLabel.Text <> Text then
    FStatusLabel.Text := Text;
end;

procedure TLauncherWindow.UpdateButtons;
var
  Busy: Boolean;
begin
  Busy := (FWorker <> nil) and (FTask <> TaskListVersions);
  FSignInButton.Text := '&Sign In...';
  if Busy and (FTask = TaskSignIn) then
    FSignInButton.Text := 'Cancel';
  FSignInButton.Enabled := not Busy or (FTask = TaskSignIn);
  FSignOutButton.Enabled := not Busy and (FSettings.RefreshToken <> '');
  FPlayButton.Enabled := not Busy and (FSettings.RefreshToken <> '');
  FVersionBox.Enabled := not Busy;
end;

function TLauncherWindow.ChosenVersion: string;
var
  Index: LongInt;
begin
  Index := FVersionBox.ItemIndex;
  if (Index >= 1) and (Index <= Length(FReleases)) then
    Result := FReleases[Index - 1]
  else
    Result := '';
end;

procedure TLauncherWindow.FillVersions(constref State: TLauncherState);
var
  Index: Integer;
  Chosen: LongInt;
begin
  FReleases := State.Releases;
  FVersionBox.Items.Clear;
  FVersionBox.Items.Add('Latest release (' + State.LatestRelease + ')');
  Chosen := 0;
  for Index := 0 to High(FReleases) do
  begin
    FVersionBox.Items.Add(FReleases[Index]);
    if FReleases[Index] = FSettings.VersionId then
      Chosen := Index + 1;
  end;
  FVersionBox.ItemIndex := Chosen;
  Say(Format('versions %d, latest release %s', [Length(FReleases), State.LatestRelease]));
end;

{ --- The worker ----------------------------------------------------------------------------- }

procedure TLauncherWindow.Start(Task: TLauncherTask; const VersionId: string);
begin
  FTask := Task;
  FWorker := TLauncherWorker.Create(Task, FSettings, VersionId);
  FProgress.Position := 0;
  UpdateButtons;
end;

procedure TLauncherWindow.Finish(constref State: TLauncherState);
begin
  FreeAndNil(FWorker);
  ShowCode('', '');
  FProgress.Position := 0;
  if State.NewRefreshToken <> '' then
  begin
    FSettings.RefreshToken := State.NewRefreshToken;
    RememberRefreshToken(State.NewRefreshToken);
  end;
  if State.PlayerName <> '' then
    ShowAccount(State.PlayerName);
  if not State.Succeeded then
  begin
    { A refresh token Microsoft no longer takes is of no more use. }
    if Pos('must be signed in again', State.Problem) > 0 then
    begin
      FSettings.RefreshToken := '';
      RememberRefreshToken('');
      ShowAccount('-');
    end;
    ShowStatus('Could not ' + TaskWords[FTask] + ': ' + State.Problem);
    Say('failed: ' + State.Problem);
    UpdateButtons;
    Exit;
  end;
  case FTask of
    TaskListVersions:
      begin
        FillVersions(State);
        ShowStatus('');
      end;
    TaskSignIn:
      begin
        ShowStatus('Signed in as ' + State.PlayerName + '.');
        Say('signed in as ' + State.PlayerName);
      end;
    TaskPlay:
      begin
        RememberVersion(ChosenVersion);
        ShowStatus('Minecraft ' + State.StartedVersion + ' started. What it prints is in ' +
          FSettings.GameFolder + '/launcher.log.');
        Say('java ' + State.StartedJava);
        Say('lwjgl ' + State.StartedNatives);
        Say('started ' + State.StartedVersion);
      end;
  end;
  UpdateButtons;
end;

procedure TLauncherWindow.TimerTicked(Sender: TTimer);
var
  State: TLauncherState;
begin
  if FWorker = nil then
    Exit;
  State := FWorker.State;
  if State.Finished then
  begin
    Finish(State);
    Exit;
  end;
  if State.UserCode <> FShownCode then
    ShowCode(State.UserCode, State.VerificationUri);
  ShowStatus(State.Status);
  if State.Total > 0 then
    FProgress.Position := LongInt(State.Done * 1000 div State.Total);
end;

{ --- Commands ------------------------------------------------------------------------------- }

procedure TLauncherWindow.SignInClicked(Sender: TControl);
begin
  if (FWorker <> nil) and (FTask = TaskSignIn) then
  begin
    FWorker.Stop;
    Exit;
  end;
  if FWorker <> nil then
    FreeAndNil(FWorker);
  FSettings := RememberedSettings;
  if FSettings.ClientId = '' then
  begin
    ShowMessageBox(ProgramName, 'Signing in needs the client id of an Azure application that may use ' +
      'Minecraft''s services. Set it with:'#10#10'settings set -t string MinecraftLauncher/ClientId ID', MessageOk,
      SignInformation, Self);
    Exit;
  end;
  Start(TaskSignIn, '');
end;

procedure TLauncherWindow.SignOutClicked(Sender: TControl);
begin
  FSettings.RefreshToken := '';
  RememberRefreshToken('');
  ShowAccount('-');
  ShowStatus('Signed out: the account''s token is no longer kept on this computer.');
  Say('signed out');
end;

procedure TLauncherWindow.CopyCodeClicked(Sender: TControl);
begin
  SetClipboardText(FShownCode);
end;

procedure TLauncherWindow.OpenPageClicked(Sender: TControl);
var
  Browser: string;
  Arguments: TTextVector;
  Options: TProcessOptions;
  Process: Int64;
  Uri: string;
begin
  if FWorker = nil then
    Exit;
  Uri := FWorker.State.VerificationUri;
  if (Uri = '') or not FindProgramPath('browser', Browser) then
    Exit;
  Arguments := TextVector(['browser', Uri]);
  DefaultProcessOptions(Options);
  Options.GroupId := GroupNew;
  Process := StartProgram(PChar(Browser), @Arguments[0], Options);
  if Process >= 0 then
    CloseHandle(Process);
end;

procedure TLauncherWindow.PlayClicked(Sender: TControl);
var
  Settings: TLauncherSettings;
begin
  if FWorker <> nil then
    FreeAndNil(FWorker);
  Settings := RememberedSettings;
  Settings.RefreshToken := FSettings.RefreshToken;
  FSettings := Settings;
  Start(TaskPlay, ChosenVersion);
end;

procedure TLauncherWindow.CloseClicked(Sender: TControl);
begin
  CloseRequested;
end;

procedure TLauncherWindow.CloseRequested;
begin
  if FWorker <> nil then
    FWorker.Stop;
  Say('exit');
  QuitMessageLoop(0);
end;

end.
