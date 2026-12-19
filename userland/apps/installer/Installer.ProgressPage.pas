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
  The installation running: the step, a progress bar for the whole
  installation (Installation.Progress weighs the steps) and the log as
  it grows. Back and Next stay off until it ends; then the window
  moves on to the last page (OnFinished).
}
unit Installer.ProgressPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Labels,
  Controls.ProgressBar,
  Controls.TextView,
  Controls.Timers,
  Installer.Pages,
  Installer.Worker;

type
  TProgressPage = class(TInstallerPage)
  private
    FStep: TLabel;
    FBar: TProgressBar;
    FLog: TTextView;
    FTimer: TTimer;
    FWorker: TInstallerWorker;
    FFinal: TInstallerState;
    FOnFinished: TControlEvent;
    FLastStep: string;
    procedure TimerTicked(Sender: TTimer);
  public
    procedure Build;
    destructor Destroy; override;
    function Title: string; override;
    function Name: string; override;
    procedure Enter; override;
    function AllowsNext: Boolean; override;
    function AllowsBack: Boolean; override;
    function IsRunning: Boolean;
    { What the installation ended with (once OnFinished came). }
    property Final: TInstallerState read FFinal;
    property OnFinished: TControlEvent read FOnFinished write FOnFinished;
  end;

implementation

uses
  SysUtils,
  Installer.Output;

const
  TickMilliseconds = 250;
  BarSteps = 1000;

procedure TProgressPage.Build;
begin
  FStep := TLabel.Create(Self);
  FStep.ShowsMnemonic := False;
  FStep.Text := 'Starting';
  PlaceNext(FStep, 2 * FieldWidth, 20);
  FBar := TProgressBar.Create(Self);
  FBar.Minimum := 0;
  FBar.Maximum := BarSteps;
  PlaceNext(FBar, 2 * FieldWidth, 20);
  FLog := TTextView.Create(Self);
  PlaceNext(FLog, 2 * FieldWidth, 320);
  FTimer := TTimer.Create(FWindow);
  FTimer.Interval := TickMilliseconds;
  FTimer.OnTimer := @TimerTicked;
end;

destructor TProgressPage.Destroy;
begin
  FTimer.Free;
  if FWorker <> nil then
  begin
    FWorker.WaitFor;
    FWorker.Free;
  end;
  inherited Destroy;
end;

function TProgressPage.Title: string;
begin
  Result := 'Installing';
end;

function TProgressPage.Name: string;
begin
  Result := 'progress';
end;

procedure TProgressPage.Enter;
begin
  if FWorker <> nil then
    Exit;
  FLog.Lines.Clear;
  FWorker := TInstallerWorker.Create(FPlan^);
  FTimer.Start;
end;

procedure TProgressPage.TimerTicked(Sender: TTimer);
var
  State: TInstallerState;
  Line: string;
begin
  if FWorker = nil then
    Exit;
  FWorker.TakeState(State);
  if State.StepTitle <> FLastStep then
  begin
    FLastStep := State.StepTitle;
    FStep.Text := State.StepTitle;
    Say('step ' + State.StepTitle);
  end;
  FBar.Position := Round(State.Fraction * BarSteps);
  for Line in State.NewLines do
    FLog.Lines.Add(Line);
  if not State.Finished then
    Exit;
  FTimer.Stop;
  FWorker.WaitFor;
  FreeAndNil(FWorker);
  FFinal := State;
  if State.Succeeded then
    Say('finished ok')
  else
    Say('finished failed');
  if Assigned(FOnFinished) then
    FOnFinished(Self);
end;

function TProgressPage.IsRunning: Boolean;
begin
  Result := FWorker <> nil;
end;

function TProgressPage.AllowsNext: Boolean;
begin
  Result := False;
end;

function TProgressPage.AllowsBack: Boolean;
begin
  Result := False;
end;

end.
