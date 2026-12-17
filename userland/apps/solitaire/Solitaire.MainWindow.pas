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
  Solitaire's window: the table (Solitaire.Board) filling it, a status
  bar with the score, the time and the moves, and the menus:

    Game   New Game (F2), Undo (Ctrl+Z), Hint (H), Draw (D),
           Auto Play (A), Options... (F5), Card Back..., Statistics,
           Exit
    Help   How to Play (F1), About Solitaire

  The clock starts with the first move and stops when the game is won.
  New Game, Options that change the rules, and closing the window add a
  game's Vegas result to the running total when it carries over.
}
unit Solitaire.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Window,
  Controls.Menus,
  Controls.StatusBar,
  Controls.Timers,
  Solitaire.Game,
  Solitaire.Settings,
  Solitaire.Board;

type
  TSolitaireWindow = class(TControlWindow)
  private
    FSettings: TSolitaireSettings;
    FGame: TSolitaireGame;
    FBoard: TSolitaireBoard;
    FStatusBar: TStatusBar;
    FClock: TTimer;
    FSeconds: LongInt;
    FStarted: Boolean;
    FFinished: Boolean;
    FUndoItem: TMenuItem;
    procedure BuildMenus;
    procedure PlaceStatusPanels;
    procedure ShowStatus;
    function MoneyText(Amount: LongInt): string;
    procedure SettleVegas;
    procedure BoardChanged(Sender: TObject);
    procedure BoardWon(Sender: TObject);
    procedure ClockTick(Sender: TTimer);
    procedure NewGameChosen(Item: TMenuItem);
    procedure UndoChosen(Item: TMenuItem);
    procedure HintChosen(Item: TMenuItem);
    procedure DrawChosen(Item: TMenuItem);
    procedure AutoPlayChosen(Item: TMenuItem);
    procedure OptionsChosen(Item: TMenuItem);
    procedure BackChosen(Item: TMenuItem);
    procedure StatisticsChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure RulesChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
    procedure GameMenuOpening(Item: TMenuItem);
  protected
    procedure Resized; override;
    procedure CloseRequested; override;
  public
    constructor Create;
    destructor Destroy; override;
    { Deals a new game from Seed. }
    procedure NewGame(Seed: QWord);
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Windowing.Windows,
  Controls.Base,
  Controls.Keys,
  Controls.MessageBoxes,
  Cards.Random,
  Cards.BackDialog,
  Solitaire.OptionsDialog,
  Solitaire.Output;

const
  ProgramName = 'Solitaire';
  WindowWidth = 780;
  WindowHeight = 580;
  TimePanelWidth = 110;
  MovesPanelWidth = 110;

constructor TSolitaireWindow.Create;
begin
  inherited Create(ProgramName, 100, 60, WindowWidth, WindowHeight);
  IconName := 'app-solitaire';
  FSettings := RememberedSettings;
  BuildMenus;
  FStatusBar := TStatusBar.Create(Root);
  FStatusBar.Visible := FSettings.StatusBarShown;
  PlaceStatusPanels;
  FBoard := TSolitaireBoard.Create(Root);
  FBoard.Align := AlignClient;
  FBoard.Back := FSettings.Back;
  FBoard.AutoFinish := FSettings.AutoFinish;
  FBoard.OnChanged := @BoardChanged;
  FBoard.OnWon := @BoardWon;
  FClock := TTimer.Create(Self);
  FClock.Interval := 1000;
  FClock.OnTimer := @ClockTick;
  FClock.Enabled := False;
  FocusControl(FBoard);
end;

destructor TSolitaireWindow.Destroy;
begin
  FClock.Free;
  inherited Destroy;
  FGame.Free;
end;

procedure TSolitaireWindow.BuildMenus;
var
  Bar: TMenuBar;
  Menu: TMenuItem;
  Item: TMenuItem;
begin
  Bar := TMenuBar.Create(Root);
  Menu := Bar.Menu.Add('&Game');
  Menu.OnOpening := @GameMenuOpening;
  Item := Menu.Add('&New Game', @NewGameChosen, 'F2');
  AddItemAccelerator(Self, Item, KeyF2, 0);
  Menu.AddSeparator;
  FUndoItem := Menu.Add('&Undo', @UndoChosen, 'Ctrl+Z');
  AddItemAccelerator(Self, FUndoItem, KeyZ, ModifierControl);
  Item := Menu.Add('&Hint', @HintChosen, 'H');
  AddItemAccelerator(Self, Item, KeyH, 0);
  Item := Menu.Add('&Draw', @DrawChosen, 'D');
  AddItemAccelerator(Self, Item, KeyD, 0);
  Item := Menu.Add('&Auto Play', @AutoPlayChosen, 'A');
  AddItemAccelerator(Self, Item, KeyA, 0);
  Menu.AddSeparator;
  Item := Menu.Add('&Options...', @OptionsChosen, 'F5');
  AddItemAccelerator(Self, Item, KeyF5, 0);
  Menu.Add('Card &Back...', @BackChosen);
  Menu.Add('&Statistics', @StatisticsChosen);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
  Menu := Bar.Menu.Add('&Help');
  Item := Menu.Add('&How to Play', @RulesChosen, 'F1');
  AddItemAccelerator(Self, Item, KeyF1, 0);
  Menu.Add('&About Solitaire', @AboutChosen);
end;

procedure TSolitaireWindow.PlaceStatusPanels;
begin
  FStatusBar.SetPanels([ClientWidth - TimePanelWidth - MovesPanelWidth, TimePanelWidth, MovesPanelWidth]);
end;

procedure TSolitaireWindow.Resized;
begin
  inherited Resized;
  if FStatusBar <> nil then
    PlaceStatusPanels;
end;

function TSolitaireWindow.MoneyText(Amount: LongInt): string;
begin
  if Amount < 0 then
    Result := '-$' + IntToStr(-Amount)
  else
    Result := '$' + IntToStr(Amount);
end;

procedure TSolitaireWindow.ShowStatus;
var
  Text: string;
begin
  if FGame = nil then
    Exit;
  case FGame.Rules.Scoring of
    ScoringStandard: Text := ' Score: ' + IntToStr(FGame.Score);
    ScoringVegas:
      begin
        Text := ' Vegas: ' + MoneyText(FGame.Score);
        if FSettings.CumulativeVegas then
          Text := Text + '   Total: ' + MoneyText(FSettings.VegasBank + FGame.Score);
      end;
  else
    Text := '';
  end;
  FStatusBar.PanelText[0] := Text;
  if FGame.Rules.Timed then
    FStatusBar.PanelText[1] := Format(' Time: %d:%.2d', [FSeconds div 60, FSeconds mod 60])
  else
    FStatusBar.PanelText[1] := '';
  FStatusBar.PanelText[2] := ' Moves: ' + IntToStr(FGame.State.Moves);
end;

{ A finished or abandoned Vegas game's result joins the running total. }
procedure TSolitaireWindow.SettleVegas;
begin
  if (FGame = nil) or FFinished or not FStarted then
    Exit;
  FFinished := True;
  if (FGame.Rules.Scoring = ScoringVegas) and FSettings.CumulativeVegas then
  begin
    Inc(FSettings.VegasBank, FGame.Score);
    RememberSettings(FSettings);
  end;
end;

procedure TSolitaireWindow.NewGame(Seed: QWord);
begin
  SettleVegas;
  FreeAndNil(FGame);
  FGame := TSolitaireGame.Create(FSettings.Rules);
  FGame.Deal(Seed);
  FSeconds := 0;
  FStarted := False;
  FFinished := False;
  FClock.Stop;
  FBoard.Restart(FGame);
  ShowStatus;
  Say(Format('dealt seed %d draw %d scoring %s stock %d', [Seed, FGame.Rules.DrawCount,
    ScoringKeys[FGame.Rules.Scoring], FGame.CardCount(StockPile)]));
end;

procedure TSolitaireWindow.BoardChanged(Sender: TObject);
begin
  if not FStarted and (FGame.State.Moves > 0) then
  begin
    FStarted := True;
    Inc(FSettings.GamesPlayed);
    RememberSettings(FSettings);
    if FGame.Rules.Timed then
      FClock.Start;
  end;
  ShowStatus;
end;

procedure TSolitaireWindow.BoardWon(Sender: TObject);
var
  Bonus: LongInt;
  Text: string;
begin
  FClock.Stop;
  Bonus := FGame.WinBonus(FSeconds);
  if Bonus > 0 then
    FGame.AwardBonus(Bonus);
  Inc(FSettings.GamesWon);
  SettleVegas;
  RememberSettings(FSettings);
  ShowStatus;
  case FGame.Rules.Scoring of
    ScoringStandard: Text := Format('You won!  Score %d', [FGame.Score]);
    ScoringVegas: Text := 'You won!  ' + MoneyText(FGame.Score);
  else
    Text := 'You won!';
  end;
  Say(Format('won score %d bonus %d', [FGame.Score, Bonus]));
  FBoard.Celebrate(Text + '   F2 deals again');
end;

procedure TSolitaireWindow.ClockTick(Sender: TTimer);
begin
  if FBoard.Celebrating or FGame.IsWon then
    Exit;
  Inc(FSeconds);
  FGame.TimePassed(FSeconds - 1, FSeconds);
  ShowStatus;
end;

procedure TSolitaireWindow.GameMenuOpening(Item: TMenuItem);
begin
  FUndoItem.Enabled := (FGame <> nil) and FGame.CanUndo and not FGame.IsWon;
end;

procedure TSolitaireWindow.NewGameChosen(Item: TMenuItem);
begin
  NewGame(ClockSeed);
end;

procedure TSolitaireWindow.UndoChosen(Item: TMenuItem);
begin
  if not FGame.IsWon then
    FBoard.UndoMove;
end;

procedure TSolitaireWindow.HintChosen(Item: TMenuItem);
begin
  FBoard.ShowHint;
end;

procedure TSolitaireWindow.DrawChosen(Item: TMenuItem);
begin
  FBoard.DrawFromStock;
end;

procedure TSolitaireWindow.AutoPlayChosen(Item: TMenuItem);
begin
  FBoard.AutoPlay;
end;

procedure TSolitaireWindow.OptionsChosen(Item: TMenuItem);
var
  Chosen: TSolitaireSettings;
  RulesChanged: Boolean;
begin
  Chosen := FSettings;
  if not AskForOptions(Self, Chosen) then
    Exit;
  RulesChanged := (Chosen.Rules.DrawCount <> FSettings.Rules.DrawCount) or
    (Chosen.Rules.Scoring <> FSettings.Rules.Scoring) or (Chosen.Rules.Timed <> FSettings.Rules.Timed);
  { The game being played is settled under the rules it was dealt with. }
  if RulesChanged then
    SettleVegas;
  Chosen.VegasBank := FSettings.VegasBank;
  if not Chosen.CumulativeVegas then
    Chosen.VegasBank := 0;
  FSettings := Chosen;
  RememberSettings(FSettings);
  FBoard.AutoFinish := FSettings.AutoFinish;
  FStatusBar.Visible := FSettings.StatusBarShown;
  Say(Format('options draw %d scoring %s', [FSettings.Rules.DrawCount, ScoringKeys[FSettings.Rules.Scoring]]));
  if RulesChanged then
    NewGame(ClockSeed)
  else
    ShowStatus;
end;

procedure TSolitaireWindow.BackChosen(Item: TMenuItem);
begin
  if not ChooseCardBack(Self, FSettings.Back) then
    Exit;
  FBoard.Back := FSettings.Back;
  RememberSettings(FSettings);
end;

procedure TSolitaireWindow.StatisticsChosen(Item: TMenuItem);
var
  Share: LongInt;
begin
  Share := 0;
  if FSettings.GamesPlayed > 0 then
    Share := FSettings.GamesWon * 100 div FSettings.GamesPlayed;
  ShowMessageBox('Statistics', Format('Games played: %d'#10'Games won: %d (%d%%)', [FSettings.GamesPlayed,
    FSettings.GamesWon, Share]), MessageOk, SignInformation, Self);
end;

procedure TSolitaireWindow.RulesChosen(Item: TMenuItem);
begin
  ShowMessageBox('How to Play',
    'Build each of the four foundations at the top right up by suit, from the ace to the king.'#10#10 +
    'In the seven columns build down in alternating colours (a red six on a black seven). A run of ' +
    'cards moves together; a space takes only a king. Click the stock to turn cards onto the waste.'#10#10 +
    'Drag cards with the mouse, double-click a card to send it to its foundation, or right-click to ' +
    'send every card that can go. With the keyboard, the arrows move between piles, Space picks up and ' +
    'puts down, F sends a card home. H shows a hint and Ctrl+Z takes a move back.',
    MessageOk, SignInformation, Self);
end;

procedure TSolitaireWindow.AboutChosen(Item: TMenuItem);
begin
  ShowMessageBox('About Solitaire', 'Solitaire'#10'Klondike patience for FreePascalOS: draw one or three, ' +
    'standard or Vegas scoring. Cards and card backs drawn by the system.', MessageOk, SignInformation, Self);
end;

procedure TSolitaireWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TSolitaireWindow.CloseRequested;
begin
  SettleVegas;
  Say('exit');
  QuitMessageLoop(0);
end;

end.
