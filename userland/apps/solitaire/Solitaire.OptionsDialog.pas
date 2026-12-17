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
  Solitaire's options: draw one or three, standard, Vegas or no
  scoring, and whether the game is timed, Vegas winnings carry over,
  the cards finish by themselves and the status bar shows.
}
unit Solitaire.OptionsDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Solitaire.Settings;

{ Shows the options as Settings has them; True and the new ones if OK
  was pressed. }
function AskForOptions(Owner: TWindow; var Settings: TSolitaireSettings): Boolean;

implementation

uses
  Controls.Base,
  Controls.Panels,
  Controls.Toggles,
  Controls.CommonDialogs,
  Solitaire.Game;

const
  DialogWidth = 372;
  DialogHeight = 268;
  GroupTop = 26;
  RowHeight = 24;
  ToggleHeight = 20;

type
  TOptionsDialog = class(TCommonDialog)
  private
    FDrawOne, FDrawThree: TRadioButton;
    FScoring: array[TScoring] of TRadioButton;
    FTimed, FCumulative, FAutoFinish, FStatusBar: TCheckBox;
    function AddRadio(Parent: TControl; const Caption: string; Top: LongInt; Checked: Boolean): TRadioButton;
    function AddCheck(const Caption: string; Top: LongInt; Checked: Boolean): TCheckBox;
    function AddGroup(const Caption: string; Left, Width, Height: LongInt): TGroupBox;
  protected
    procedure Showing; override;
  public
    constructor CreateOptionsDialog(AOwner: TWindow; const Settings: TSolitaireSettings);
    procedure Read(var Settings: TSolitaireSettings);
  end;

function TOptionsDialog.AddGroup(const Caption: string; Left, Width, Height: LongInt): TGroupBox;
begin
  Result := TGroupBox.Create(Root);
  Result.Text := Caption;
  Result.SetBounds(Left, DialogMargin, Width, Height);
end;

function TOptionsDialog.AddRadio(Parent: TControl; const Caption: string; Top: LongInt;
  Checked: Boolean): TRadioButton;
begin
  Result := TRadioButton.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(12, Top, (DialogWidth - 3 * DialogMargin) div 2 - 20, ToggleHeight);
  Result.Checked := Checked;
end;

function TOptionsDialog.AddCheck(const Caption: string; Top: LongInt; Checked: Boolean): TCheckBox;
begin
  Result := TCheckBox.Create(Root);
  Result.Text := Caption;
  Result.SetBounds(DialogMargin + 4, Top, DialogWidth - 2 * DialogMargin - 8, ToggleHeight);
  Result.Checked := Checked;
end;

constructor TOptionsDialog.CreateOptionsDialog(AOwner: TWindow; const Settings: TSolitaireSettings);
const
  ScoringCaptions: array[TScoring] of string = ('&Standard', '&Vegas', '&None');
var
  Group: TGroupBox;
  Scoring: TScoring;
  Half: LongInt;
  Top: LongInt;
begin
  inherited CreateDialog('Options', DialogWidth, DialogHeight, AOwner);
  Half := (DialogWidth - 3 * DialogMargin) div 2;
  Group := AddGroup('Draw', DialogMargin, Half, GroupTop + 3 * RowHeight);
  FDrawOne := AddRadio(Group, 'Draw &one', GroupTop, Settings.Rules.DrawCount = 1);
  FDrawThree := AddRadio(Group, 'Draw &three', GroupTop + RowHeight, Settings.Rules.DrawCount = 3);
  Group := AddGroup('Scoring', 2 * DialogMargin + Half, Half, GroupTop + 3 * RowHeight);
  for Scoring := Low(TScoring) to High(TScoring) do
    FScoring[Scoring] := AddRadio(Group, ScoringCaptions[Scoring], GroupTop + Ord(Scoring) * RowHeight,
      Settings.Rules.Scoring = Scoring);
  Top := 2 * DialogMargin + GroupTop + 3 * RowHeight;
  FTimed := AddCheck('T&imed game', Top, Settings.Rules.Timed);
  FCumulative := AddCheck('&Cumulative Vegas score', Top + RowHeight, Settings.CumulativeVegas);
  FAutoFinish := AddCheck('&Finish automatically when every card is face up', Top + 2 * RowHeight,
    Settings.AutoFinish);
  FStatusBar := AddCheck('Status &bar', Top + 3 * RowHeight, Settings.StatusBarShown);
  AddOkAndCancel(DialogWidth, DialogHeight);
end;

procedure TOptionsDialog.Showing;
begin
  if FDrawOne.Checked then
    FocusControl(FDrawOne)
  else
    FocusControl(FDrawThree);
  inherited Showing;
end;

procedure TOptionsDialog.Read(var Settings: TSolitaireSettings);
var
  Scoring: TScoring;
begin
  if FDrawThree.Checked then
    Settings.Rules.DrawCount := 3
  else
    Settings.Rules.DrawCount := 1;
  for Scoring := Low(TScoring) to High(TScoring) do
    if FScoring[Scoring].Checked then
      Settings.Rules.Scoring := Scoring;
  Settings.Rules.Timed := FTimed.Checked;
  Settings.CumulativeVegas := FCumulative.Checked;
  Settings.AutoFinish := FAutoFinish.Checked;
  Settings.StatusBarShown := FStatusBar.Checked;
end;

function AskForOptions(Owner: TWindow; var Settings: TSolitaireSettings): Boolean;
var
  Dialog: TOptionsDialog;
begin
  Dialog := TOptionsDialog.CreateOptionsDialog(Owner, Settings);
  try
    Result := Dialog.Execute;
    if Result then
      Dialog.Read(Settings);
  finally
    Dialog.Free;
  end;
end;

end.
