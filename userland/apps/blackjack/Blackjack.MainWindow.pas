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
  Blackjack's window: the table (Blackjack.TableView) above a row of
  buttons, a status bar (the bankroll, the bet, the cards left in the
  shoe) and the menus:

    Game   Deal (Enter), Rules > Decks in the Shoe > 1 2 4 6 8,
           Dealer Hits Soft 17; Card Back, Statistics,
           Reset Bankroll, Exit
    Help   How to Play (F1), About Blackjack

  The buttons are those the moment calls for: chips to make the bet
  ($5, $25, $100, $500; keys 1 to 4), Clear (Backspace) and Deal
  (Enter) between rounds; Insurance (I) or No Insurance (N) when the
  dealer shows an ace; Hit (H), Stand (S), Double (D) and Split (P)
  while the player's hands are played. The dealer's cards follow on
  their own, a moment apart.

  The bankroll starts at $1,000 and is kept in the settings; when it
  runs out the player is offered a fresh $1,000.
}
unit Blackjack.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Menus,
  Controls.Panels,
  Controls.Buttons,
  Controls.StatusBar,
  Controls.Timers,
  Blackjack.Round,
  Blackjack.Settings,
  Blackjack.TableView;

type
  TAction = (ActionChip5, ActionChip25, ActionChip100, ActionChip500, ActionClear, ActionDeal, ActionInsure,
    ActionDecline, ActionHit, ActionStand, ActionDouble, ActionSplit);

  TBlackjackWindow = class(TControlWindow)
  private
    FSettings: TBlackjackSettings;
    FTable: TBlackjackTable;
    FView: TBlackjackView;
    FButtonRow: TPanel;
    FButtons: array[TAction] of TButton;
    FStatusBar: TStatusBar;
    FDealerTimer: TTimer;
    FBet: Int64;
    FRoundCounted: Boolean;
    FDeckItems: array[0..4] of TMenuItem;
    FSoft17Item, FDealItem: TMenuItem;
    procedure BuildMenus;
    procedure BuildButtons;
    procedure ShowChoices;
    procedure ShowButtons;
    procedure ShowStatus;
    procedure PlaceStatusPanels;
    procedure Perform(Action: TAction);
    procedure ActionClicked(Sender: TControl);
    procedure ActionKey(Sender: TControlWindow);
    procedure Played;
    procedure CaughtUp(Sender: TObject);
    procedure DealerTurn(Sender: TTimer);
    procedure RoundOver;
    function CurrentOptions: TBlackjackOptions;
    procedure DealChosen(Item: TMenuItem);
    procedure DecksChosen(Item: TMenuItem);
    procedure Soft17Chosen(Item: TMenuItem);
    procedure CardBackChosen(Item: TMenuItem);
    procedure StatisticsChosen(Item: TMenuItem);
    procedure ResetChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure HowToPlayChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
    procedure GameMenuOpening(Item: TMenuItem);
  protected
    procedure Resized; override;
    procedure CloseRequested; override;
  public
    constructor Create(Seed: QWord);
    destructor Destroy; override;
  end;

implementation

uses
  SysUtils,
  Windowing.Windows,
  Controls.Keys,
  Controls.LayoutRules,
  Controls.MessageBoxes,
  Cards.Deck,
  Cards.BackDialog,
  Blackjack.Hands,
  Blackjack.Output;

const
  ProgramName = 'Blackjack';
  WindowWidth = 820;
  WindowHeight = 620;
  ButtonRowHeight = 46;
  ButtonWidth = 92;
  DealerDelay = 520;
  ActionCaptions: array[TAction] of string = ('+$5', '+$25', '+$100', '+$500', 'Clear', '&Deal',
    '&Insurance', '&No Insurance', '&Hit', '&Stand', '&Double', 'S&plit');
  ActionKeys: array[TAction] of LongWord = (Key1, Key1 + 1, Key1 + 2, Key1 + 3, KeyBackspace, KeyEnter, KeyI,
    KeyN, KeyH, KeyS, KeyD, KeyP);
  ChipAmounts: array[ActionChip5..ActionChip500] of Int64 = (500, 2500, 10000, 50000);
  StatusShoeWidth = 170;
  StatusBetWidth = 150;

constructor TBlackjackWindow.Create(Seed: QWord);
var
  Action: TAction;
begin
  inherited Create(ProgramName, 120, 40, WindowWidth, WindowHeight);
  IconName := 'app-blackjack';
  FSettings := RememberedSettings;
  if FSettings.Bankroll <= 0 then
    FSettings.Bankroll := StartingBankroll;
  FTable := TBlackjackTable.Create(CurrentOptions, FSettings.Bankroll, Seed);
  FBet := FSettings.Bet;
  BuildMenus;
  FStatusBar := TStatusBar.Create(Root);
  PlaceStatusPanels;
  BuildButtons;
  FView := TBlackjackView.Create(Root);
  FView.Align := AlignClient;
  FView.Back := FSettings.Back;
  FView.OnCaughtUp := @CaughtUp;
  FView.ShowTable(FTable);
  FDealerTimer := TTimer.Create(Self);
  FDealerTimer.Interval := DealerDelay;
  FDealerTimer.OnTimer := @DealerTurn;
  FDealerTimer.Enabled := False;
  for Action := Low(TAction) to High(TAction) do
    AddAccelerator(ActionKeys[Action], 0, @ActionKey);
  ShowChoices;
  ShowButtons;
  ShowStatus;
  Say(Format('table decks %d soft17 %s bankroll %d', [FSettings.Decks,
    BoolToStr(FSettings.DealerHitsSoft17, 'hit', 'stand'), FSettings.Bankroll]));
end;

destructor TBlackjackWindow.Destroy;
begin
  FDealerTimer.Free;
  inherited Destroy;
  FTable.Free;
end;

function TBlackjackWindow.CurrentOptions: TBlackjackOptions;
begin
  Result.Decks := FSettings.Decks;
  Result.DealerHitsSoft17 := FSettings.DealerHitsSoft17;
end;

procedure TBlackjackWindow.BuildMenus;
var
  Bar: TMenuBar;
  Menu, Submenu, Item: TMenuItem;
  Index: LongInt;
begin
  Bar := TMenuBar.Create(Root);
  Menu := Bar.Menu.Add('&Game');
  Menu.OnOpening := @GameMenuOpening;
  FDealItem := Menu.Add('&Deal', @DealChosen, 'Enter');
  Menu.AddSeparator;
  Submenu := Menu.Add('Decks in the &Shoe');
  for Index := 0 to High(DeckChoices) do
  begin
    FDeckItems[Index] := Submenu.Add('&' + IntToStr(DeckChoices[Index]), @DecksChosen);
    FDeckItems[Index].Tag := DeckChoices[Index];
  end;
  FSoft17Item := Menu.Add('Dealer &Hits Soft 17', @Soft17Chosen);
  FSoft17Item.CheckMark := MenuCheckTick;
  Menu.Add('Card &Back...', @CardBackChosen);
  Menu.AddSeparator;
  Menu.Add('S&tatistics', @StatisticsChosen);
  Menu.Add('&Reset Bankroll', @ResetChosen);
  Menu.AddSeparator;
  Menu.Add('E&xit', @ExitChosen);
  Menu := Bar.Menu.Add('&Help');
  Item := Menu.Add('&How to Play', @HowToPlayChosen, 'F1');
  AddItemAccelerator(Self, Item, KeyF1, 0);
  Menu.Add('&About Blackjack', @AboutChosen);
end;

procedure TBlackjackWindow.BuildButtons;
var
  Action: TAction;
begin
  FButtonRow := TPanel.Create(Root);
  FButtonRow.Align := AlignBottom;
  FButtonRow.SetBounds(0, 0, WindowWidth, ButtonRowHeight);
  FButtonRow.ContentPadding := MakeSpacing(8, 8, 8, 8);
  for Action := Low(TAction) to High(TAction) do
  begin
    FButtons[Action] := TButton.Create(FButtonRow);
    FButtons[Action].Text := ActionCaptions[Action];
    FButtons[Action].Tag := Ord(Action);
    FButtons[Action].SetBounds(0, 0, ButtonWidth, ButtonRowHeight - 16);
    FButtons[Action].Margins := MakeSpacing(0, 0, 6, 0);
    if Action = ActionDeal then
      FButtons[Action].Align := AlignRight
    else
      FButtons[Action].Align := AlignLeft;
    FButtons[Action].OnClick := @ActionClicked;
  end;
  FButtons[ActionDeal].IsDefault := True;
end;

procedure TBlackjackWindow.ShowChoices;
var
  Index: LongInt;
begin
  for Index := 0 to High(DeckChoices) do
    FDeckItems[Index].Checked := FSettings.Decks = DeckChoices[Index];
  FSoft17Item.Checked := FSettings.DealerHitsSoft17;
end;

procedure TBlackjackWindow.ShowButtons;
var
  Action: TAction;
  Betting, Waiting: Boolean;
begin
  Waiting := FView.Busy or FDealerTimer.Enabled;
  Betting := FTable.Phase in [PhaseBetting, PhaseSettled];
  for Action := ActionChip5 to ActionDeal do
    FButtons[Action].Visible := Betting;
  for Action := ActionChip5 to ActionChip500 do
    FButtons[Action].Enabled := not Waiting and (FBet + ChipAmounts[Action] <= FTable.Bankroll);
  FButtons[ActionClear].Enabled := not Waiting and (FBet > 0);
  FButtons[ActionDeal].Enabled := not Waiting and FTable.CanDeal(FBet);
  FButtons[ActionInsure].Visible := FTable.Phase = PhaseInsurance;
  FButtons[ActionDecline].Visible := FTable.Phase = PhaseInsurance;
  FButtons[ActionInsure].Enabled := not Waiting;
  FButtons[ActionDecline].Enabled := not Waiting;
  for Action := ActionHit to ActionSplit do
    FButtons[Action].Visible := FTable.Phase in [PhasePlayer, PhaseDealer];
  FButtons[ActionHit].Enabled := not Waiting and FTable.CanHit;
  FButtons[ActionStand].Enabled := not Waiting and FTable.CanStand;
  FButtons[ActionDouble].Enabled := not Waiting and FTable.CanDouble;
  FButtons[ActionSplit].Enabled := not Waiting and FTable.CanSplit;
  if Betting then
    DefaultControl := FButtons[ActionDeal]
  else
    DefaultControl := nil;
  if Betting and (FTable.HandCount = 0) then
    FView.PendingBet := FBet;
end;

procedure TBlackjackWindow.PlaceStatusPanels;
begin
  FStatusBar.SetPanels([ClientWidth - StatusShoeWidth - StatusBetWidth, StatusBetWidth, StatusShoeWidth]);
end;

procedure TBlackjackWindow.Resized;
begin
  inherited Resized;
  if FStatusBar <> nil then
    PlaceStatusPanels;
end;

procedure TBlackjackWindow.ShowStatus;
begin
  FStatusBar.PanelText[0] := ' Bankroll: ' + MoneyText(FTable.Bankroll);
  FStatusBar.PanelText[1] := ' Bet: ' + MoneyText(FBet);
  FStatusBar.PanelText[2] := Format(' Shoe: %d of %d cards', [FTable.Shoe.CardsLeft, FTable.Shoe.CardCount]);
end;

{ --- Playing ------------------------------------------------------------------------------ }

procedure TBlackjackWindow.Perform(Action: TAction);
var
  Before: LongInt;
begin
  if FView.Busy or FDealerTimer.Enabled or not FButtons[Action].Visible or not FButtons[Action].Enabled then
    Exit;
  case Action of
    ActionChip5..ActionChip500:
      begin
        if FTable.Phase = PhaseSettled then
          FView.Message := '';
        Inc(FBet, ChipAmounts[Action]);
      end;
    ActionClear: FBet := 0;
    ActionDeal:
      begin
        FView.Message := '';
        FSettings.Bet := FBet;
        FTable.Deal(FBet);
        FRoundCounted := False;
        FView.DealAfresh;
        Say(Format('deal bet %d player %s dealer shows %s', [FBet, HandText(FTable.Hands[0].Cards, 2, False),
          CardCode(FTable.DealerCards[0])]));
        if FTable.ShuffledThisRound then
          Say('shuffled');
      end;
    ActionInsure, ActionDecline:
      begin
        FTable.DecideInsurance(Action = ActionInsure);
        Say('insurance ' + BoolToStr(Action = ActionInsure, 'taken', 'declined'));
      end;
    ActionHit:
      begin
        FTable.Hit;
        Say('hit');
      end;
    ActionStand:
      begin
        FTable.Stand;
        Say('stand');
      end;
    ActionDouble:
      begin
        FTable.DoubleDown;
        Say('double');
      end;
    ActionSplit:
      begin
        Before := FTable.Active;
        FTable.Split;
        FView.HandSplit(Before);
        Say('split');
      end;
  end;
  Played;
end;

{ Something changed: the view deals what is new, then CaughtUp. }
procedure TBlackjackWindow.Played;
begin
  ShowButtons;
  ShowStatus;
  FView.CatchUp;
  ShowButtons;
end;

procedure TBlackjackWindow.CaughtUp(Sender: TObject);
begin
  if FTable.Phase = PhaseDealer then
  begin
    if not FDealerTimer.Enabled then
      FDealerTimer.Start;
  end
  else if (FTable.Phase = PhaseSettled) and (FTable.HandCount > 0) and not FRoundCounted then
    RoundOver;
  ShowButtons;
  ShowStatus;
end;

procedure TBlackjackWindow.DealerTurn(Sender: TTimer);
begin
  FDealerTimer.Stop;
  if FTable.Phase <> PhaseDealer then
    Exit;
  if FTable.DealerMustDraw then
    FTable.DealerDraw
  else
    FTable.Settle;
  Played;
end;

procedure TBlackjackWindow.RoundOver;
var
  Won: Int64;
begin
  FRoundCounted := True;
  Won := FTable.RoundResult;
  if Won > 0 then
    FView.Message := 'You win ' + MoneyText(Won)
  else if Won < 0 then
    FView.Message := 'You lose ' + MoneyText(-Won)
  else
    FView.Message := 'Push';
  Say(Format('round over dealer %s result %d bankroll %d', [HandText(FTable.DealerCards,
    Length(FTable.DealerCards), False), Won, FTable.Bankroll]));
  FSettings.Bankroll := FTable.Bankroll;
  Inc(FSettings.RoundsPlayed);
  if FTable.Bankroll > FSettings.BestBankroll then
    FSettings.BestBankroll := FTable.Bankroll;
  if FBet > FTable.Bankroll then
    FBet := FTable.Bankroll - FTable.Bankroll mod 500;
  RememberSettings(FSettings);
  FView.Invalidate;
  if FTable.Bankroll < 500 then
  begin
    ShowMessageBox('Out of Money', 'Your bankroll has run out. Here is a fresh ' + MoneyText(StartingBankroll) +
      ' to play with.', MessageOk, SignInformation, Self);
    FTable.Bankroll := StartingBankroll;
    FSettings.Bankroll := StartingBankroll;
    FBet := FSettings.Bet;
    if FBet > StartingBankroll then
      FBet := 1000;
    RememberSettings(FSettings);
  end;
end;

procedure TBlackjackWindow.ActionClicked(Sender: TControl);
begin
  Perform(TAction(Sender.Tag));
end;

procedure TBlackjackWindow.ActionKey(Sender: TControlWindow);
var
  Action: TAction;
begin
  for Action := Low(TAction) to High(TAction) do
    if ActionKeys[Action] = LastAcceleratorCode then
      if FButtons[Action].Visible then
      begin
        Perform(Action);
        Exit;
      end;
end;

{ --- Menus -------------------------------------------------------------------------------- }

procedure TBlackjackWindow.GameMenuOpening(Item: TMenuItem);
begin
  FDealItem.Enabled := FButtons[ActionDeal].Visible and FButtons[ActionDeal].Enabled;
end;

procedure TBlackjackWindow.DealChosen(Item: TMenuItem);
begin
  Perform(ActionDeal);
end;

procedure TBlackjackWindow.DecksChosen(Item: TMenuItem);
begin
  FSettings.Decks := Item.Tag;
  FTable.ChangeOptions(CurrentOptions);
  RememberSettings(FSettings);
  ShowChoices;
  ShowStatus;
  FView.Invalidate;
  Say(Format('decks %d', [FSettings.Decks]));
end;

procedure TBlackjackWindow.Soft17Chosen(Item: TMenuItem);
begin
  FSettings.DealerHitsSoft17 := not FSettings.DealerHitsSoft17;
  FTable.ChangeOptions(CurrentOptions);
  RememberSettings(FSettings);
  ShowChoices;
  FView.Invalidate;
end;

procedure TBlackjackWindow.CardBackChosen(Item: TMenuItem);
begin
  if ChooseCardBack(Self, FSettings.Back) then
  begin
    FView.Back := FSettings.Back;
    RememberSettings(FSettings);
  end;
end;

procedure TBlackjackWindow.StatisticsChosen(Item: TMenuItem);
begin
  ShowMessageBox('Statistics', Format('Rounds played: %d'#10'Bankroll: %s'#10'Highest bankroll: %s',
    [FSettings.RoundsPlayed, MoneyText(FTable.Bankroll), MoneyText(FSettings.BestBankroll)]), MessageOk,
    SignInformation, Self);
end;

procedure TBlackjackWindow.ResetChosen(Item: TMenuItem);
begin
  if not (FTable.Phase in [PhaseBetting, PhaseSettled]) then
  begin
    ShowMessageBox('Reset Bankroll', 'Finish the round first.', MessageOk, SignInformation, Self);
    Exit;
  end;
  FTable.Bankroll := StartingBankroll;
  FSettings.Bankroll := StartingBankroll;
  FSettings.BestBankroll := StartingBankroll;
  FSettings.RoundsPlayed := 0;
  if FBet > StartingBankroll then
    FBet := 1000;
  RememberSettings(FSettings);
  ShowButtons;
  ShowStatus;
  Say('bankroll reset');
end;

procedure TBlackjackWindow.HowToPlayChosen(Item: TMenuItem);
begin
  ShowMessageBox('How to Play',
    'Get closer to 21 than the dealer without going over. Number cards count their number, face cards 10, ' +
    'an ace 1 or 11.'#10#10 +
    'Make a bet with the chips (keys 1 to 4) and Deal (Enter). Then Hit (H) for another card, Stand (S) to ' +
    'stop, Double (D) to double the bet for one more card, or Split (P) a pair into two hands.'#10#10 +
    'An ace and a ten-card as the first two cards is blackjack and pays 3 to 2; other wins pay 1 to 1. When ' +
    'the dealer shows an ace you may insure (I) for half the bet, paid 2 to 1 if the dealer has blackjack.'#10#10 +
    'The dealer draws to 17. Your bankroll is kept between games.',
    MessageOk, SignInformation, Self);
end;

procedure TBlackjackWindow.AboutChosen(Item: TMenuItem);
begin
  ShowMessageBox('About Blackjack', 'Blackjack'#10'One player against the dealer, from a shuffled shoe of one ' +
    'to eight decks, for FreePascalOS.', MessageOk, SignInformation, Self);
end;

procedure TBlackjackWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TBlackjackWindow.CloseRequested;
begin
  FDealerTimer.Stop;
  FSettings.Bankroll := FTable.Bankroll;
  RememberSettings(FSettings);
  Say('exit');
  QuitMessageLoop(0);
end;

end.
