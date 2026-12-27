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
  "Keep these changes?": asked after a change that could leave the
  person unable to answer (a display's mode, the only keyboard
  disabled, the network of a remote session), with a countdown. Unless
  Keep is pressed within the time, the change goes back: Revert,
  Escape, closing the dialog and the time running out all mean no
  (driver-framework-device-manager.md, "Undo"; the display settings).

  The optional reporting hooks say "keep-asked SECONDS" when it
  appears, "keep-countdown N" each second, and where its buttons are
  (keep-yes, keep-revert), for the tests.
}
unit Controls.KeepChangesDialog;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Windowing.Windows;

const
  KeepChangesSeconds = 15;

type
  TKeepChangesSay = procedure(const Text: string);
  TKeepChangesPlace = procedure(const Name: string; Window: TWindow; Control: TControl);

  TKeepChangesOptions = record
    Title: string;
    Question: string;
    { "They go back as they were in %d seconds." }
    CountdownText: string;
    Seconds: LongInt;
    Say: TKeepChangesSay;
    SayPlace: TKeepChangesPlace;
  end;

function DefaultKeepChangesOptions(const Title, Question: string): TKeepChangesOptions;
{ True if the person chose to keep the change in time. }
function AskToKeepChanges(Owner: TWindow; constref Options: TKeepChangesOptions): Boolean;

implementation

uses
  SysUtils,
  Controls.Labels,
  Controls.Buttons,
  Controls.Dialogs,
  Controls.CommonDialogs;

const
  DialogWidth = 380;
  DialogHeight = 104;
  CountdownTimer = 1;
  { The places are said once the dialog is up and every event before it
    (a new scale) is served. }
  PlacesTimer = 2;
  PlacesDelayMilliseconds = 300;

type
  TKeepChangesDialog = class(TDialog)
  private
    FOptions: TKeepChangesOptions;
    FMessage: TLabel;
    FKeepButton: TButton;
    FRevertButton: TButton;
    FSecondsLeft: LongInt;
    procedure ShowSecondsLeft;
    procedure Report(const Text: string);
  protected
    procedure TimerFired(Timer: LongWord); override;
  public
    constructor CreateKeepDialog(AOwner: TWindow; constref Options: TKeepChangesOptions);
    function Ask: Boolean;
  end;

function DefaultKeepChangesOptions(const Title, Question: string): TKeepChangesOptions;
begin
  Result := Default(TKeepChangesOptions);
  Result.Title := Title;
  Result.Question := Question;
  Result.CountdownText := 'It goes back as it was in %d seconds.';
  Result.Seconds := KeepChangesSeconds;
end;

constructor TKeepChangesDialog.CreateKeepDialog(AOwner: TWindow; constref Options: TKeepChangesOptions);
var
  Question: TLabel;
  Top: LongInt;
begin
  inherited CreateDialog(Options.Title, DialogWidth, DialogHeight, AOwner);
  FOptions := Options;
  FSecondsLeft := Options.Seconds;
  Question := TLabel.Create(Root);
  Question.ShowsMnemonic := False;
  Question.Text := Options.Question;
  Question.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin, 18);
  FMessage := TLabel.Create(Root);
  FMessage.ShowsMnemonic := False;
  FMessage.SetBounds(DialogMargin, DialogMargin + 22, DialogWidth - 2 * DialogMargin, 18);
  Top := DialogHeight - DialogMargin - DialogButtonHeight;
  FRevertButton := AddButton('&Revert', ResultCancel, DialogWidth - DialogMargin - DialogButtonWidth, Top,
    DialogButtonWidth, DialogButtonHeight, False, True);
  FKeepButton := AddButton('&Keep', ResultOk, DialogWidth - DialogMargin - 2 * DialogButtonWidth - DialogButtonGap,
    Top, DialogButtonWidth, DialogButtonHeight, True, False);
  ShowSecondsLeft;
end;

procedure TKeepChangesDialog.Report(const Text: string);
begin
  if Assigned(FOptions.Say) then
    FOptions.Say(Text);
end;

procedure TKeepChangesDialog.ShowSecondsLeft;
begin
  FMessage.Text := Format(FOptions.CountdownText, [FSecondsLeft]);
end;

procedure TKeepChangesDialog.TimerFired(Timer: LongWord);
begin
  if Timer = PlacesTimer then
  begin
    StopTimer(PlacesTimer);
    if Assigned(FOptions.SayPlace) then
    begin
      FOptions.SayPlace('keep-yes', Self, FKeepButton);
      FOptions.SayPlace('keep-revert', Self, FRevertButton);
    end;
    Exit;
  end;
  if Timer <> CountdownTimer then
  begin
    inherited TimerFired(Timer);
    Exit;
  end;
  Dec(FSecondsLeft);
  Report('keep-countdown ' + IntToStr(FSecondsLeft));
  ShowSecondsLeft;
  if FSecondsLeft <= 0 then
    EndModal(ResultCancel);
end;

function TKeepChangesDialog.Ask: Boolean;
begin
  FocusControl(FKeepButton);
  Report('keep-asked ' + IntToStr(FSecondsLeft));
  StartTimer(PlacesTimer, PlacesDelayMilliseconds);
  StartTimer(CountdownTimer, 1000);
  Result := ShowModal = ResultOk;
  StopTimer(CountdownTimer);
  StopTimer(PlacesTimer);
end;

function AskToKeepChanges(Owner: TWindow; constref Options: TKeepChangesOptions): Boolean;
var
  Dialog: TKeepChangesDialog;
begin
  Dialog := TKeepChangesDialog.CreateKeepDialog(Owner, Options);
  try
    Result := Dialog.Ask;
  finally
    Dialog.Free;
  end;
end;

end.
