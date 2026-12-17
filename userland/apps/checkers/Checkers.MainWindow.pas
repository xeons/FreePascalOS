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
  Checkers' window: the board (Checkers.BoardView) filling it, a status
  bar (whose move it is, the pieces left, the last move) and the menus:

    Game   New Game (F2), Undo (Ctrl+Z), Hint (H),
           Opponent > Computer, Two Players,
           Difficulty > Beginner ... Expert,
           Play As > Black (moves first), Red,
           Show Legal Moves, Statistics, Exit
    Help   Rules (F1), About Checkers

  Against the computer the person's side is at the bottom; two players
  see Red at the bottom. The computer answers a moment after the
  person's move has been shown. A new opponent or side starts a new
  game; a new difficulty applies at once.
}
unit Checkers.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Window,
  Controls.Menus,
  Controls.StatusBar,
  Controls.Timers,
  Checkers.Rules,
  Checkers.Search,
  Checkers.Game,
  Checkers.Settings,
  Checkers.BoardView;

type
  TCheckersWindow = class(TControlWindow)
  private
    FSettings: TCheckersSettings;
    FGame: TCheckersGame;
    FView: TCheckersBoardView;
    FStatusBar: TStatusBar;
    FComputerTimer: TTimer;
    FUndoItem, FHintItem, FShowMovesItem: TMenuItem;
    FOpponentItems: array[TOpponent] of TMenuItem;
    FDifficultyItems: array[TDifficulty] of TMenuItem;
    FSideItems: array[TSide] of TMenuItem;
    FSeed: QWord;
    procedure BuildMenus;
    procedure ShowChoices;
    procedure PlaceStatusPanels;
    procedure ShowStatus;
    procedure PlayMove(const Move: TCheckersMove);
    procedure GameOver;
    procedure MoveChosen(const Move: TCheckersMove);
    procedure MoveShown(Sender: TObject);
    procedure ComputerTurn(Sender: TTimer);
    procedure NextTurn;
    procedure NewGameChosen(Item: TMenuItem);
    procedure UndoChosen(Item: TMenuItem);
    procedure HintChosen(Item: TMenuItem);
    procedure OpponentChosen(Item: TMenuItem);
    procedure DifficultyChosen(Item: TMenuItem);
    procedure SideChosen(Item: TMenuItem);
    procedure ShowMovesChosen(Item: TMenuItem);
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
  Checkers.Output;

const
  ProgramName = 'Checkers';
  WindowWidth = 560;
  WindowHeight = 620;
  PiecesPanelWidth = 150;
  MovePanelWidth = 120;
  ComputerDelay = 350;

constructor TCheckersWindow.Create;
begin
  inherited Create(ProgramName, 140, 50, WindowWidth, WindowHeight);
  IconName := 'app-checkers';
  FSettings := RememberedSettings;
  BuildMenus;
  FStatusBar := TStatusBar.Create(Root);
  PlaceStatusPanels;
  FView := TCheckersBoardView.Create(Root);
  FView.Align := AlignClient;
  FView.ShowDestinations := FSettings.ShowMoves;
  FView.OnMoveChosen := @MoveChosen;
  FView.OnMoveShown := @MoveShown;
  FComputerTimer := TTimer.Create(Self);
  FComputerTimer.Interval := ComputerDelay;
  FComputerTimer.OnTimer := @ComputerTurn;
  FComputerTimer.Enabled := False;
  ShowChoices;
  FocusControl(FView);
end;

destructor TCheckersWindow.Destroy;
begin
  FComputerTimer.Free;
  inherited Destroy;
  FGame.Free;
end;

procedure TCheckersWindow.BuildMenus;
var
  Bar: TMenuBar;
  Menu, Submenu, Item: TMenuItem;
  Difficulty: TDifficulty;
begin
  Bar := TMenuBar.Create(Root);
  Menu := Bar.Menu.Add('&Game');
  Menu.OnOpening := @GameMenuOpening;
  Item := Menu.Add('&New Game', @NewGameChosen, 'F2');
  AddItemAccelerator(Self, Item, KeyF2, 0);
  Menu.AddSeparator;
  FUndoItem := Menu.Add('&Undo', @UndoChosen, 'Ctrl+Z');
  AddItemAccelerator(Self, FUndoItem, KeyZ, ModifierControl);
  FHintItem := Menu.Add('&Hint', @HintChosen, 'H');
  AddItemAccelerator(Self, FHintItem, KeyH, 0);
  Menu.AddSeparator;
  Submenu := Menu.Add('&Opponent');
  FOpponentItems[OpponentComputer] := Submenu.Add('&Computer', @OpponentChosen);
  FOpponentItems[OpponentPerson] := Submenu.Add('&Two Players', @OpponentChosen);
  FOpponentItems[OpponentPerson].Tag := Ord(OpponentPerson);
  Submenu := Menu.Add('&Difficulty');
  for Difficulty := Low(TDifficulty) to High(TDifficulty) do
  begin
    FDifficultyItems[Difficulty] := Submenu.Add('&' + DifficultyNames[Difficulty], @DifficultyChosen);
    FDifficultyItems[Difficulty].Tag := Ord(Difficulty);
  end;
  Submenu := Menu.Add('&Play As');
  FSideItems[SideBlack] := Submenu.Add('&Black (moves first)', @SideChosen);
  FSideItems[SideRed] := Submenu.Add('&Red', @SideChosen);
  FSideItems[SideRed].Tag := Ord(SideRed);
  Menu.AddSeparator;
  FShowMovesItem := Menu.Add('Show &Legal Moves', @ShowMovesChosen);
  FShowMovesItem.CheckMark := MenuCheckTick;
  Menu.Add('&Statistics', @StatisticsChosen);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
  Menu := Bar.Menu.Add('&Help');
  Item := Menu.Add('&Rules', @RulesChosen, 'F1');
  AddItemAccelerator(Self, Item, KeyF1, 0);
  Menu.Add('&About Checkers', @AboutChosen);
end;

procedure TCheckersWindow.ShowChoices;
var
  Opponent: TOpponent;
  Difficulty: TDifficulty;
  Side: TSide;
begin
  for Opponent := Low(TOpponent) to High(TOpponent) do
    FOpponentItems[Opponent].Checked := FSettings.Opponent = Opponent;
  for Difficulty := Low(TDifficulty) to High(TDifficulty) do
  begin
    FDifficultyItems[Difficulty].Checked := FSettings.Difficulty = Difficulty;
    FDifficultyItems[Difficulty].Enabled := FSettings.Opponent = OpponentComputer;
  end;
  for Side := Low(TSide) to High(TSide) do
  begin
    FSideItems[Side].Checked := FSettings.PersonSide = Side;
    FSideItems[Side].Enabled := FSettings.Opponent = OpponentComputer;
  end;
  FShowMovesItem.Checked := FSettings.ShowMoves;
end;

procedure TCheckersWindow.PlaceStatusPanels;
begin
  FStatusBar.SetPanels([ClientWidth - PiecesPanelWidth - MovePanelWidth, PiecesPanelWidth, MovePanelWidth]);
end;

procedure TCheckersWindow.Resized;
begin
  inherited Resized;
  if FStatusBar <> nil then
    PlaceStatusPanels;
end;

procedure TCheckersWindow.ShowStatus;
var
  Text: string;
  Side: TSide;
begin
  if FGame = nil then
    Exit;
  Side := FGame.Board.ToMove;
  case FGame.Outcome of
    ResultBlackWins: Text := 'Black wins';
    ResultRedWins: Text := 'Red wins';
    ResultDraw: Text := 'A draw: forty moves each without a capture';
  else
    if FGame.Opponent = OpponentPerson then
      Text := SideName(Side) + ' to move'
    else if FGame.ComputerToMove then
      Text := 'The computer is thinking...'
    else
      Text := 'Your move (' + SideName(Side) + ')';
  end;
  FStatusBar.PanelText[0] := ' ' + Text;
  FStatusBar.PanelText[1] := Format(' Black %d   Red %d', [PieceCount(FGame.Board, SideBlack),
    PieceCount(FGame.Board, SideRed)]);
  if FGame.MoveCount > 0 then
    FStatusBar.PanelText[2] := ' ' + MoveText(FGame.Moves[FGame.MoveCount - 1])
  else
    FStatusBar.PanelText[2] := '';
end;

procedure TCheckersWindow.NewGame(Seed: QWord);
begin
  FSeed := Seed;
  FComputerTimer.Stop;
  FreeAndNil(FGame);
  FGame := TCheckersGame.Create(FSettings.Opponent, FSettings.PersonSide, FSettings.Difficulty, Seed);
  if FSettings.Opponent = OpponentComputer then
    FView.BottomSide := FSettings.PersonSide
  else
    FView.BottomSide := SideRed;
  FView.ShowGame(FGame);
  Say(Format('new game against %s, %s, moves %d', [OpponentKeys[FSettings.Opponent],
    DifficultyKeys[FSettings.Difficulty], FGame.LegalMoves.Count]));
  NextTurn;
end;

{ Whoever is to move: the computer after a moment, or a person. }
procedure TCheckersWindow.NextTurn;
begin
  ShowStatus;
  if FGame.Outcome <> ResultPlaying then
  begin
    FView.InputEnabled := False;
    GameOver;
  end
  else if FGame.ComputerToMove then
  begin
    FView.InputEnabled := False;
    FComputerTimer.Start;
  end
  else
    FView.InputEnabled := True;
end;

procedure TCheckersWindow.PlayMove(const Move: TCheckersMove);
var
  Before: TCheckersBoard;
begin
  Before := FGame.Board;
  if not FGame.Play(Move) then
    Exit;
  Say('move ' + MoveText(Move));
  FView.InputEnabled := False;
  FView.AnimateMove(Before, Move);
  ShowStatus;
end;

procedure TCheckersWindow.MoveChosen(const Move: TCheckersMove);
begin
  PlayMove(Move);
end;

procedure TCheckersWindow.MoveShown(Sender: TObject);
begin
  NextTurn;
end;

procedure TCheckersWindow.ComputerTurn(Sender: TTimer);
var
  Move: TCheckersMove;
begin
  FComputerTimer.Stop;
  if (FGame = nil) or not FGame.ComputerToMove then
    Exit;
  if FGame.ChooseComputerMove(Move) then
    PlayMove(Move);
end;

procedure TCheckersWindow.GameOver;
var
  Text: string;
  Outcome: TGameResult;
  PersonWon: Boolean;
begin
  Outcome := FGame.Outcome;
  case Outcome of
    ResultBlackWins: Text := 'Black wins.';
    ResultRedWins: Text := 'Red wins.';
  else
    Text := 'The game is a draw: forty moves each without a capture or a man moving.';
  end;
  Say('game over ' + Text);
  if FGame.Opponent = OpponentComputer then
  begin
    PersonWon := ((Outcome = ResultBlackWins) and (FGame.PersonSide = SideBlack)) or
      ((Outcome = ResultRedWins) and (FGame.PersonSide = SideRed));
    if Outcome = ResultDraw then
      Inc(FSettings.Draws)
    else if PersonWon then
    begin
      Inc(FSettings.Wins);
      Text := 'You win! ' + Text;
    end
    else
    begin
      Inc(FSettings.Losses);
      Text := 'The computer wins. ' + Text;
    end;
    RememberSettings(FSettings);
  end;
  ShowMessageBox('Game Over', Text + #10'Press F2 to play again.', MessageOk, SignInformation, Self);
end;

procedure TCheckersWindow.GameMenuOpening(Item: TMenuItem);
var
  Busy: Boolean;
begin
  Busy := FView.Animating or FComputerTimer.Enabled;
  FUndoItem.Enabled := not Busy and FGame.CanUndo;
  FHintItem.Enabled := not Busy and not FGame.ComputerToMove and (FGame.Outcome = ResultPlaying);
end;

procedure TCheckersWindow.NewGameChosen(Item: TMenuItem);
begin
  NewGame(ClockSeed);
end;

procedure TCheckersWindow.UndoChosen(Item: TMenuItem);
begin
  if FView.Animating or FComputerTimer.Enabled or not FGame.CanUndo then
    Exit;
  FGame.Undo;
  FView.ShowGame(FGame);
  Say('undo');
  NextTurn;
end;

procedure TCheckersWindow.HintChosen(Item: TMenuItem);
var
  Move: TCheckersMove;
begin
  if FView.Animating or FGame.ComputerToMove or not FGame.Hint(Move) then
    Exit;
  Say('hint ' + MoveText(Move));
  FView.ShowHint(Move);
end;

procedure TCheckersWindow.OpponentChosen(Item: TMenuItem);
begin
  FSettings.Opponent := TOpponent(Item.Tag);
  RememberSettings(FSettings);
  ShowChoices;
  NewGame(ClockSeed);
end;

procedure TCheckersWindow.DifficultyChosen(Item: TMenuItem);
begin
  FSettings.Difficulty := TDifficulty(Item.Tag);
  FGame.Difficulty := FSettings.Difficulty;
  RememberSettings(FSettings);
  ShowChoices;
  Say('difficulty ' + DifficultyKeys[FSettings.Difficulty]);
end;

procedure TCheckersWindow.SideChosen(Item: TMenuItem);
begin
  FSettings.PersonSide := TSide(Item.Tag);
  RememberSettings(FSettings);
  ShowChoices;
  NewGame(ClockSeed);
end;

procedure TCheckersWindow.ShowMovesChosen(Item: TMenuItem);
begin
  FSettings.ShowMoves := not FSettings.ShowMoves;
  FView.ShowDestinations := FSettings.ShowMoves;
  RememberSettings(FSettings);
  ShowChoices;
  FView.Invalidate;
end;

procedure TCheckersWindow.StatisticsChosen(Item: TMenuItem);
begin
  ShowMessageBox('Statistics', Format('Against the computer:'#10'Won: %d'#10'Lost: %d'#10'Drawn: %d',
    [FSettings.Wins, FSettings.Losses, FSettings.Draws]), MessageOk, SignInformation, Self);
end;

procedure TCheckersWindow.RulesChosen(Item: TMenuItem);
begin
  ShowMessageBox('Rules',
    'Black moves first. Men move one square diagonally forward; kings move forward or back.'#10#10 +
    'Jump an opposing piece onto the empty square beyond to take it. Taking is compulsory, and a piece ' +
    'that has jumped must go on jumping while it can. Men jump forward only.'#10#10 +
    'A man reaching the far side is crowned king, which ends its move. You win when your opponent ' +
    'cannot move. Forty moves each without a capture or a man moving is a draw.'#10#10 +
    'Click a piece, then where it goes (or drag it). The arrow keys and Space work too.',
    MessageOk, SignInformation, Self);
end;

procedure TCheckersWindow.AboutChosen(Item: TMenuItem);
begin
  ShowMessageBox('About Checkers', 'Checkers'#10'American checkers for FreePascalOS, against the computer at ' +
    'five levels or for two players at one machine.', MessageOk, SignInformation, Self);
end;

procedure TCheckersWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TCheckersWindow.CloseRequested;
begin
  FComputerTimer.Stop;
  Say('exit');
  QuitMessageLoop(0);
end;

end.
