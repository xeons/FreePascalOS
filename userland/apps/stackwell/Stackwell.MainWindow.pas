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
  Stackwell's window: the board (Stackwell.Board) under a menu bar.

    Game   New Game (F2), Pause (P), Starting Level (1 to 15), Show
           Landing Place, Sound, High Scores (F3), Exit
    Help   Keyboard Controls (F1), About Stackwell

  When a game ends with a score that makes the table, the window asks
  for a name (the last one entered offered) and shows the table with
  the new entry marked. The game pauses when the window goes inactive
  and stands still while a menu is open.
}
unit Stackwell.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Menus,
  Stackwell.Board;

type
  TStackwellWindow = class(TControlWindow)
  private
    FBoard: TStackwellBoard;
    FMenuBar: TMenuBar;
    FPauseItem: TMenuItem;
    FGhostItem: TMenuItem;
    FSoundItem: TMenuItem;
    FLevelItems: array of TMenuItem;
    procedure BuildMenus;
    procedure NewGameChosen(Item: TMenuItem);
    procedure PauseChosen(Item: TMenuItem);
    procedure LevelChosen(Item: TMenuItem);
    procedure GhostChosen(Item: TMenuItem);
    procedure SoundChosen(Item: TMenuItem);
    procedure HighScoresChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure ControlsChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
    procedure BoardStateChanged(Sender: TStackwellBoard);
    procedure GameOver(Sender: TStackwellBoard);
    function Interrupted: Boolean;
    procedure ShowLevelChoice;
    procedure PauseForDialog;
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
  Stackwell.Settings;

const
  ProgramName = 'Stackwell';
  WindowWidth = 620;
  WindowHeight = 640;
  DefaultPlayerName = 'Player';
  ControlsText: PChar =
    'Left, Right (or A, D): move the piece'#10 +
    'Down (or S): drop softly'#10 +
    'Space: drop hard'#10 +
    'Up, X (or W): turn clockwise'#10 +
    'Z, Ctrl: turn counter-clockwise'#10 +
    'C, Shift: hold the piece (once per piece)'#10 +
    'P, Esc: pause and go on'#10 +
    'Enter or F2: new game'#10 +
    'F3: high scores'#10#10 +
    'Rows: 100, 250, 450, 800 times the level. Clearing with'#10 +
    'piece after piece makes a chain, 50 more for each link;'#10 +
    'emptying the well scores 1500 more. Ten rows: a level up.';

constructor TStackwellWindow.Create;
var
  Settings: TStackwellSettings;
  Table: TScoreTable;
begin
  inherited Create(ProgramName, 100, 60, WindowWidth, WindowHeight);
  IconName := 'app-stackwell';
  Settings := RememberedSettings;
  FBoard := TStackwellBoard.Create(Root);
  FBoard.Align := AlignClient;
  FBoard.StartLevel := Settings.StartLevel;
  FBoard.ShowGhost := Settings.Ghost;
  FBoard.SoundEnabled := Settings.Sound;
  FBoard.OnStateChanged := @BoardStateChanged;
  FBoard.OnGameOver := @GameOver;
  FBoard.IsInterrupted := @Interrupted;
  Table := ReadHighScores(StackwellSettingsGroup);
  if Length(Table.Entries) > 0 then
    FBoard.Best := Table.Entries[0].Score;
  BuildMenus;
  FocusControl(FBoard);
end;

procedure TStackwellWindow.BuildMenus;
var
  Menu: TMenuItem;
  Levels: TMenuItem;
  Item: TMenuItem;
  Level: LongInt;
begin
  FMenuBar := TMenuBar.Create(Root);
  Menu := FMenuBar.Menu.Add('&Game');
  Item := Menu.Add('&New Game', @NewGameChosen, 'F2');
  AddItemAccelerator(Self, Item, KeyF2, 0);
  FPauseItem := Menu.Add('&Pause', @PauseChosen, 'P');
  Menu.AddSeparator;
  Levels := Menu.Add('&Starting Level');
  SetLength(FLevelItems, HighestStartLevel);
  for Level := 1 to HighestStartLevel do
  begin
    FLevelItems[Level - 1] := Levels.Add(IntToStr(Level), @LevelChosen);
    FLevelItems[Level - 1].Tag := Level;
  end;
  FGhostItem := Menu.Add('Show &Landing Place', @GhostChosen);
  FSoundItem := Menu.Add('S&ound', @SoundChosen);
  Menu.AddSeparator;
  Item := Menu.Add('&High Scores...', @HighScoresChosen, 'F3');
  AddItemAccelerator(Self, Item, KeyF3, 0);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
  Menu := FMenuBar.Menu.Add('&Help');
  Item := Menu.Add('&Keyboard Controls', @ControlsChosen, 'F1');
  AddItemAccelerator(Self, Item, KeyF1, 0);
  Menu.AddSeparator;
  Menu.Add('&About Stackwell', @AboutChosen);
  FGhostItem.Checked := FBoard.ShowGhost;
  FSoundItem.Checked := FBoard.SoundEnabled;
  ShowLevelChoice;
  BoardStateChanged(FBoard);
end;

procedure TStackwellWindow.ShowLevelChoice;
var
  Index: LongInt;
begin
  for Index := 0 to High(FLevelItems) do
    FLevelItems[Index].Checked := FLevelItems[Index].Tag = FBoard.StartLevel;
end;

function TStackwellWindow.Interrupted: Boolean;
begin
  Result := (Popup <> nil) or ((MenuBar <> nil) and MenuBar.InMenuMode) or not Active;
end;

procedure TStackwellWindow.PauseForDialog;
begin
  if FBoard.Playing then
    FBoard.SetPaused(True);
end;

procedure TStackwellWindow.BoardStateChanged(Sender: TStackwellBoard);
begin
  FPauseItem.Enabled := FBoard.Playing;
  FPauseItem.Checked := FBoard.Paused;
end;

procedure TStackwellWindow.GameOver(Sender: TStackwellBoard);
var
  Table: TScoreTable;
  Rank: LongInt;
  Name: string;
  Score: Int64;
begin
  Score := FBoard.Game.Score;
  Table := ReadHighScores(StackwellSettingsGroup);
  Rank := ScoreRank(Table, Score);
  if Rank < 0 then
    Exit;
  Name := ReadPlayerName(StackwellSettingsGroup, DefaultPlayerName);
  if not AskHighScoreName(Self, ProgramName, Score, Rank, Name) then
    Exit;
  WritePlayerName(StackwellSettingsGroup, Name);
  Rank := InsertScore(Table, MakeScoreEntry(Score, FBoard.Game.Level, Name, ScoreDateToday));
  WriteHighScores(StackwellSettingsGroup, Table);
  if ShowHighScoreTable(Self, ProgramName, Table, Rank) then
  begin
    ClearHighScores(StackwellSettingsGroup);
    FBoard.Best := 0;
    FBoard.Invalidate;
  end;
  FocusControl(FBoard);
end;

procedure TStackwellWindow.NewGameChosen(Item: TMenuItem);
begin
  FBoard.NewGame;
  FocusControl(FBoard);
end;

procedure TStackwellWindow.PauseChosen(Item: TMenuItem);
begin
  FBoard.TogglePause;
end;

procedure TStackwellWindow.LevelChosen(Item: TMenuItem);
begin
  FBoard.StartLevel := Item.Tag;
  RememberStartLevel(Item.Tag);
  ShowLevelChoice;
end;

procedure TStackwellWindow.GhostChosen(Item: TMenuItem);
begin
  FBoard.ShowGhost := not FBoard.ShowGhost;
  FGhostItem.Checked := FBoard.ShowGhost;
  RememberGhost(FBoard.ShowGhost);
end;

procedure TStackwellWindow.SoundChosen(Item: TMenuItem);
begin
  FBoard.SoundEnabled := not FBoard.SoundEnabled;
  FSoundItem.Checked := FBoard.SoundEnabled;
  RememberSound(FBoard.SoundEnabled);
end;

procedure TStackwellWindow.HighScoresChosen(Item: TMenuItem);
begin
  PauseForDialog;
  if ShowHighScoreTable(Self, ProgramName, ReadHighScores(StackwellSettingsGroup), -1) then
  begin
    ClearHighScores(StackwellSettingsGroup);
    FBoard.Best := 0;
    FBoard.Invalidate;
  end;
  FocusControl(FBoard);
end;

procedure TStackwellWindow.ControlsChosen(Item: TMenuItem);
begin
  PauseForDialog;
  ShowMessageBox('Stackwell - Keyboard Controls', ControlsText, MessageOk, SignInformation, Self);
  FocusControl(FBoard);
end;

procedure TStackwellWindow.AboutChosen(Item: TMenuItem);
begin
  PauseForDialog;
  ShowMessageBox('About Stackwell', 'Stackwell 1.0'#10#10'Pieces of four fall into the well: fill a row from ' +
    'wall to wall and it clears. Keep the stack low, chain your clears and see how deep you can go.'#10#10 +
    'A game for FreePascalOS.', MessageOk, SignInformation, Self);
  FocusControl(FBoard);
end;

procedure TStackwellWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TStackwellWindow.ActiveChanged;
begin
  inherited ActiveChanged;
  if not Active then
    FBoard.LoseKeys;
end;

procedure TStackwellWindow.ScaleChanged;
begin
  inherited ScaleChanged;
  FBoard.Refresh;
end;

procedure TStackwellWindow.CloseRequested;
begin
  QuitMessageLoop(0);
end;

end.
