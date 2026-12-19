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
  The installation off the window's thread: the worker runs
  Installation.Runner (Installation.FirstBootSetup for a first boot)
  with a reporter of its own and keeps what it
  hears - the step, the overall fraction, the new log lines - under a
  lock; the progress page takes them a few times a second (TakeState).
  The worker never touches the window.
}
unit Installer.Worker;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Installation.Plan,
  Installation.Progress,
  Installation.Runner,
  Installation.FirstBootSetup;

type
  TInstallerState = record
    StepTitle: string;
    Fraction: Double;
    { The lines since the last TakeState. }
    NewLines: TStringArray;
    Finished: Boolean;
    Succeeded: Boolean;
    Outcome: TInstallationOutcome;
  end;

  TInstallerWorker = class(TThread)
  private
    FPlan: TInstallationPlan;
    FLock: TRTLCriticalSection;
    FState: TInstallerState;
    FReporter: TInstallationReporter;
    procedure StepStarted(Step: TInstallationStep; const Title: string);
    procedure Progressed(Fraction: Double);
    procedure LogLine(const Line: string);
  protected
    procedure Execute; override;
  public
    constructor Create(constref Plan: TInstallationPlan);
    destructor Destroy; override;
    procedure TakeState(out State: TInstallerState);
  end;

implementation

constructor TInstallerWorker.Create(constref Plan: TInstallationPlan);
begin
  FPlan := Plan;
  InitCriticalSection(FLock);
  FState := Default(TInstallerState);
  inherited Create(False);
end;

destructor TInstallerWorker.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TInstallerWorker.StepStarted(Step: TInstallationStep; const Title: string);
begin
  EnterCriticalSection(FLock);
  FState.StepTitle := Title;
  LeaveCriticalSection(FLock);
end;

procedure TInstallerWorker.Progressed(Fraction: Double);
begin
  EnterCriticalSection(FLock);
  FState.Fraction := Fraction;
  LeaveCriticalSection(FLock);
end;

procedure TInstallerWorker.LogLine(const Line: string);
begin
  EnterCriticalSection(FLock);
  SetLength(FState.NewLines, Length(FState.NewLines) + 1);
  FState.NewLines[High(FState.NewLines)] := Line;
  LeaveCriticalSection(FLock);
end;

procedure TInstallerWorker.Execute;
var
  Outcome: TInstallationOutcome;
  Succeeded: Boolean;
begin
  Outcome := Default(TInstallationOutcome);
  Succeeded := False;
  FReporter := TInstallationReporter.Create;
  try
    FReporter.OnStepStarted := @StepStarted;
    FReporter.OnProgress := @Progressed;
    FReporter.OnLogLine := @LogLine;
    if FPlan.LogPath <> '' then
      FReporter.OpenLogFile(FPlan.LogPath);
    try
      if FPlan.IsFirstBoot then
        Succeeded := RunFirstBootSetup(FPlan, FReporter)
      else
        Succeeded := RunInstallation(FPlan, FReporter, Outcome);
    except
      on Error: Exception do
      begin
        LogLine('error: ' + Error.Message);
        Succeeded := False;
      end;
    end;
  finally
    FReporter.Free;
  end;
  EnterCriticalSection(FLock);
  FState.Outcome := Outcome;
  FState.Succeeded := Succeeded;
  FState.Finished := True;
  LeaveCriticalSection(FLock);
end;

procedure TInstallerWorker.TakeState(out State: TInstallerState);
begin
  EnterCriticalSection(FLock);
  State := FState;
  FState.NewLines := nil;
  LeaveCriticalSection(FLock);
end;

end.
