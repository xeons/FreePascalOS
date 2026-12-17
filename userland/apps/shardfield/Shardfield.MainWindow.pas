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
  Shardfield's window: the field (Shardfield.Field) under a menu bar.

    Game   New Game (F2), Pause (P), Sound, High Scores (F3), Exit
    Help   Keyboard Controls (F1), How to Play, About Shardfield

  When a game ends with a score that makes the table, the window asks
  for a name (the last one entered offered) and shows the table with
  the new entry marked. The game pauses when the window goes inactive
  and stands still while a menu is open.
}
unit Shardfield.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Menus,
  Shardfield.Field;

type
  TShardfieldWindow = class(TControlWindow)
  private
    FField: TShardField;
    FMenuBar: TMenuBar;
    FPauseItem: TMenuItem;
    FSoundItem: TMenuItem;
    procedure BuildMenus;
    procedure NewGameChosen(Item: TMenuItem);
    procedure PauseChosen(Item: TMenuItem);
    procedure SoundChosen(Item: TMenuItem);
    procedure HighScoresChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure ControlsChosen(Item: TMenuItem);
    procedure HowToPlayChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
    procedure FieldStateChanged(Sender: TShardField);
    procedure GameOver(Sender: TShardField);
    function Interrupted: Boolean;
    procedure PauseForDialog;
    procedure ShowTable(Marked: LongInt);
  protected
    procedure ActiveChanged; override;
    procedure ScaleChanged; override;
    procedure CloseRequested; override;
  public
    constructor Create;
  end;

implementation

uses
  SysUtils,
  Windowing.Windows,
  Configuration.ScoreTables,
  Configuration.HighScores,
  Controls.Keys,
  Controls.MessageBoxes,
  Arcade.ScoreDialogs,
  Shardfield.Settings;

const
  ProgramName = 'Shardfield';
  WindowWidth = 900;
  WindowHeight = 700;
  DefaultPlayerName = 'Pilot';
  ControlsText: PChar =
    'Left, Right (or A, D): turn'#10 +
    'Up (or W): thrust'#10 +
    'Space, Ctrl: fire (hold for a stream)'#10 +
    'Down (or S), Shift: shield, while there is energy'#10 +
    'P, Esc: pause and fly on'#10 +
    'Enter or F2: new game'#10 +
    'F3: high scores';
  HowToPlayText: PChar =
    'Rocks drift across a field that wraps round at its edges. Shoot them: big rocks break into smaller ones, '#10 +
    'the smallest break into dust.'#10#10 +
    'Amber stone breaks in two. Magenta crystal shatters into three fast splinters, is worth double and may '#10 +
    'leave a pickup. Blue iron is slow but takes a hit for each size before it breaks.'#10#10 +
    'From the third wave hunter drones come after you, keep their distance and fire. Three hits bring one '#10 +
    'down for 500 points; ramming one with the shield up breaks it.'#10#10 +
    'The shield turns rocks and shots aside but drains energy, and the gun is silent while it is up. Energy '#10 +
    'comes back slowly once the shield is down.'#10#10 +
    'Pickups: S a spread of three shots, R rapid fire (both for 12 seconds), E a full energy cell, + a spare '#10 +
    'ship. Every fifth wave is a storm. A spare ship every 10000 points.';

constructor TShardfieldWindow.Create;
var
  Settings: TShardfieldSettings;
  Table: TScoreTable;
begin
  inherited Create(ProgramName, 80, 50, WindowWidth, WindowHeight);
  IconName := 'app-shardfield';
  Settings := RememberedSettings;
  FField := TShardField.Create(Root);
  FField.Align := AlignClient;
  FField.SoundEnabled := Settings.Sound;
  FField.OnStateChanged := @FieldStateChanged;
  FField.OnGameOver := @GameOver;
  FField.IsInterrupted := @Interrupted;
  Table := ReadHighScores(ShardfieldSettingsGroup);
  if Length(Table.Entries) > 0 then
    FField.Best := Table.Entries[0].Score;
  BuildMenus;
  FocusControl(FField);
end;

procedure TShardfieldWindow.BuildMenus;
var
  Menu: TMenuItem;
  Item: TMenuItem;
begin
  FMenuBar := TMenuBar.Create(Root);
  Menu := FMenuBar.Menu.Add('&Game');
  Item := Menu.Add('&New Game', @NewGameChosen, 'F2');
  AddItemAccelerator(Self, Item, KeyF2, 0);
  FPauseItem := Menu.Add('&Pause', @PauseChosen, 'P');
  Menu.AddSeparator;
  FSoundItem := Menu.Add('S&ound', @SoundChosen);
  Item := Menu.Add('&High Scores...', @HighScoresChosen, 'F3');
  AddItemAccelerator(Self, Item, KeyF3, 0);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
  Menu := FMenuBar.Menu.Add('&Help');
  Item := Menu.Add('&Keyboard Controls', @ControlsChosen, 'F1');
  AddItemAccelerator(Self, Item, KeyF1, 0);
  Menu.Add('&How to Play', @HowToPlayChosen);
  Menu.AddSeparator;
  Menu.Add('&About Shardfield', @AboutChosen);
  FSoundItem.Checked := FField.SoundEnabled;
  FieldStateChanged(FField);
end;

function TShardfieldWindow.Interrupted: Boolean;
begin
  Result := (Popup <> nil) or ((MenuBar <> nil) and MenuBar.InMenuMode) or not Active;
end;

procedure TShardfieldWindow.PauseForDialog;
begin
  if FField.Playing then
    FField.SetPaused(True);
end;

procedure TShardfieldWindow.FieldStateChanged(Sender: TShardField);
begin
  FPauseItem.Enabled := FField.Playing;
  FPauseItem.Checked := FField.Paused;
end;

procedure TShardfieldWindow.ShowTable(Marked: LongInt);
var
  Table: TScoreTable;
begin
  Table := ReadHighScores(ShardfieldSettingsGroup);
  if ShowHighScoreTable(Self, ProgramName, Table, Marked) then
  begin
    ClearHighScores(ShardfieldSettingsGroup);
    FField.Best := 0;
    FField.Invalidate;
  end;
  FocusControl(FField);
end;

procedure TShardfieldWindow.GameOver(Sender: TShardField);
var
  Table: TScoreTable;
  Rank: LongInt;
  Name: string;
  Score: Int64;
begin
  Score := FField.World.Score;
  Table := ReadHighScores(ShardfieldSettingsGroup);
  if ScoreRank(Table, Score) < 0 then
    Exit;
  Name := ReadPlayerName(ShardfieldSettingsGroup, DefaultPlayerName);
  if not AskHighScoreName(Self, ProgramName, Score, ScoreRank(Table, Score), Name) then
    Exit;
  WritePlayerName(ShardfieldSettingsGroup, Name);
  Rank := InsertScore(Table, MakeScoreEntry(Score, FField.World.Wave.Number, Name, ScoreDateToday));
  WriteHighScores(ShardfieldSettingsGroup, Table);
  ShowTable(Rank);
end;

procedure TShardfieldWindow.NewGameChosen(Item: TMenuItem);
begin
  FField.NewGame;
  FocusControl(FField);
end;

procedure TShardfieldWindow.PauseChosen(Item: TMenuItem);
begin
  FField.TogglePause;
end;

procedure TShardfieldWindow.SoundChosen(Item: TMenuItem);
begin
  FField.SoundEnabled := not FField.SoundEnabled;
  FSoundItem.Checked := FField.SoundEnabled;
  RememberSound(FField.SoundEnabled);
end;

procedure TShardfieldWindow.HighScoresChosen(Item: TMenuItem);
begin
  PauseForDialog;
  ShowTable(-1);
end;

procedure TShardfieldWindow.ControlsChosen(Item: TMenuItem);
begin
  PauseForDialog;
  ShowMessageBox('Shardfield - Keyboard Controls', ControlsText, MessageOk, SignInformation, Self);
  FocusControl(FField);
end;

procedure TShardfieldWindow.HowToPlayChosen(Item: TMenuItem);
begin
  PauseForDialog;
  ShowMessageBox('Shardfield - How to Play', HowToPlayText, MessageOk, SignInformation, Self);
  FocusControl(FField);
end;

procedure TShardfieldWindow.AboutChosen(Item: TMenuItem);
begin
  PauseForDialog;
  ShowMessageBox('About Shardfield', 'Shardfield 1.0'#10#10'Fly a dart through a drifting field of stone, ' +
    'crystal and iron, break it all to dust and keep the hunters off your tail.'#10#10'A game for FreePascalOS.',
    MessageOk, SignInformation, Self);
  FocusControl(FField);
end;

procedure TShardfieldWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TShardfieldWindow.ActiveChanged;
begin
  inherited ActiveChanged;
  if not Active then
    FField.LoseKeys;
end;

procedure TShardfieldWindow.ScaleChanged;
begin
  inherited ScaleChanged;
  FField.Refresh;
end;

procedure TShardfieldWindow.CloseRequested;
begin
  QuitMessageLoop(0);
end;

end.
