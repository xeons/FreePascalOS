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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  What an installation tells the person watching it: the step it is on
  (one of TInstallationStep, in order), how far that step has got, and
  log lines. A front end gives the reporter its routines (a window's
  progress bar and log view, setup's console); every line also goes to
  the log file the plan names, kept for afterwards (the runner copies
  it into the new system's /var/log/installation.log).

  Progress is a fraction of the whole installation, each step weighted
  by how long it usually takes (copying the system is most of it).
}
unit Installation.Progress;

{$mode objfpc}
{$H+}

interface

uses
  Classes;

type
  TInstallationStep = (StepDisks, StepFormatting, StepCopying, StepBootFiles, StepMountTable, StepSettings,
    StepUser, StepPackages, StepBootEntry, StepFinishing);

  TStepStartedEvent = procedure(Step: TInstallationStep; const Title: string) of object;
  TProgressEvent = procedure(Fraction: Double) of object;
  TLogLineEvent = procedure(const Line: string) of object;

  TInstallationReporter = class
  private
    FLogFile: TFileStream;
    FLines: TStringList;
    FStep: TInstallationStep;
    FStepFraction: Double;
    FOnStepStarted: TStepStartedEvent;
    FOnProgress: TProgressEvent;
    FOnLogLine: TLogLineEvent;
    FFailed: Boolean;
    function OverallFraction: Double;
  public
    constructor Create;
    destructor Destroy; override;
    { Opens (truncates) the log file; False if it cannot be made. }
    function OpenLogFile(const Path: string): Boolean;
    procedure StartStep(Step: TInstallationStep);
    { How far the current step is, 0 to 1. }
    procedure StepProgress(Fraction: Double);
    procedure Log(const Line: string);
    procedure LogFormat(const Pattern: string; const Arguments: array of const);
    { Logs "error: Line" and marks the installation failed. }
    procedure Fail(const Line: string);
    property OnStepStarted: TStepStartedEvent read FOnStepStarted write FOnStepStarted;
    property OnProgress: TProgressEvent read FOnProgress write FOnProgress;
    property OnLogLine: TLogLineEvent read FOnLogLine write FOnLogLine;
    property Failed: Boolean read FFailed;
    property Step: TInstallationStep read FStep;
    { Every line so far. }
    property Lines: TStringList read FLines;
  end;

function StepTitle(Step: TInstallationStep): string;

implementation

uses
  SysUtils;

const
  { Rough shares of the whole time, in percent. }
  StepWeights: array[TInstallationStep] of Integer = (3, 4, 70, 2, 1, 1, 1, 14, 2, 2);

function StepTitle(Step: TInstallationStep): string;
begin
  case Step of
    StepDisks: Result := 'Preparing the disk';
    StepFormatting: Result := 'Making the file systems';
    StepCopying: Result := 'Copying the system';
    StepBootFiles: Result := 'Installing the boot loader';
    StepMountTable: Result := 'Writing the mount table';
    StepSettings: Result := 'Writing the settings';
    StepUser: Result := 'Creating the user account';
    StepPackages: Result := 'Installing packages';
    StepBootEntry: Result := 'Creating the boot entry';
    StepFinishing: Result := 'Finishing';
  end;
end;

constructor TInstallationReporter.Create;
begin
  inherited Create;
  FLines := TStringList.Create;
  FStep := StepDisks;
end;

destructor TInstallationReporter.Destroy;
begin
  FLogFile.Free;
  FLines.Free;
  inherited Destroy;
end;

function TInstallationReporter.OpenLogFile(const Path: string): Boolean;
begin
  FreeAndNil(FLogFile);
  try
    FLogFile := TFileStream.Create(Path, fmCreate);
    Result := True;
  except
    Result := False;
  end;
end;

function TInstallationReporter.OverallFraction: Double;
var
  Each: TInstallationStep;
  Total, Done: Integer;
begin
  Total := 0;
  Done := 0;
  for Each := Low(TInstallationStep) to High(TInstallationStep) do
  begin
    Inc(Total, StepWeights[Each]);
    if Each < FStep then
      Inc(Done, StepWeights[Each]);
  end;
  Result := (Done + StepWeights[FStep] * FStepFraction) / Total;
end;

procedure TInstallationReporter.StartStep(Step: TInstallationStep);
begin
  FStep := Step;
  FStepFraction := 0;
  Log('== ' + StepTitle(Step));
  if Assigned(FOnStepStarted) then
    FOnStepStarted(Step, StepTitle(Step));
  if Assigned(FOnProgress) then
    FOnProgress(OverallFraction);
end;

procedure TInstallationReporter.StepProgress(Fraction: Double);
begin
  if Fraction < 0 then
    Fraction := 0;
  if Fraction > 1 then
    Fraction := 1;
  FStepFraction := Fraction;
  if Assigned(FOnProgress) then
    FOnProgress(OverallFraction);
end;

procedure TInstallationReporter.Log(const Line: string);
var
  Text: string;
begin
  FLines.Add(Line);
  if FLogFile <> nil then
  begin
    Text := Line + #10;
    FLogFile.WriteBuffer(Text[1], Length(Text));
  end;
  if Assigned(FOnLogLine) then
    FOnLogLine(Line);
end;

procedure TInstallationReporter.LogFormat(const Pattern: string; const Arguments: array of const);
begin
  Log(Format(Pattern, Arguments));
end;

procedure TInstallationReporter.Fail(const Line: string);
begin
  FFailed := True;
  Log('error: ' + Line);
end;

end.
