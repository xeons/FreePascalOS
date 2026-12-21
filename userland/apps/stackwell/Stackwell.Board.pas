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
  Stackwell's board: the control the game is played on.

  It keeps the game (Stackwell.Game), draws it (Stackwell.Scene) and
  runs it on a frame timer (Controls.FrameTimer, 60 steps a second)
  while a game is going and not paused. The keys are kept as held or
  pressed (Controls.KeyStates) and read each step, so moving and
  dropping keep the game's own pace rather than the keyboard's repeat:

    Left, Right (A, D)        move
    Down (S)                  drop softly
    Space                     drop hard
    Up, X (W)                 turn clockwise
    Z, Ctrl                   turn counter-clockwise
    C, Shift                  hold the piece
    P, Esc                    pause and go on
    Enter                     start a game (when none is going)

  While the program says it is interrupted (a menu open, the window
  inactive: IsInterrupted) the game stands still; losing the keyboard
  pauses it. The program hears when a game ends (OnGameOver) and when
  pausing changes (OnStateChanged).
}
unit Stackwell.Board;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Controls.KeyStates,
  Controls.FrameTimer,
  Stackwell.Game,
  Stackwell.Scene,
  Stackwell.Sounds;

type
  TStackwellBoard = class;
  TBoardEvent = procedure(Sender: TStackwellBoard) of object;
  TInterruptionQuery = function: Boolean of object;

  TStackwellBoard = class(TControl)
  private
    FGame: TStackwellGame;
    FScene: TStackwellScene;
    FKeys: TKeyStates;
    FTimer: TFrameTimer;
    FSounds: TStackwellSounds;
    FPaused: Boolean;
    FBest: Int64;
    FStartLevel: LongInt;
    FSeed: LongWord;
    FOnGameOver: TBoardEvent;
    FOnStateChanged: TBoardEvent;
    FIsInterrupted: TInterruptionQuery;
    procedure Frame(Sender: TFrameTimer; Steps: LongInt);
    function ReadControls: TStackwellControls;
    procedure ShowEvents(Events: TGameEvents);
    procedure UpdateTimer;
    function GetPlaying: Boolean;
    function GetShowGhost: Boolean;
    procedure SetShowGhost(Value: Boolean);
    function GetSoundEnabled: Boolean;
    procedure SetSoundEnabled(Value: Boolean);
    function GameKey(Code: LongWord): Boolean;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
    procedure KeyUp(Code, Modifiers: LongWord); override;
    procedure FocusChanged; override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    procedure NewGame;
    procedure SetPaused(Value: Boolean);
    procedure TogglePause;
    { The keys forgotten and the game paused (the window lost the
      keyboard). }
    procedure LoseKeys;
    { The look drawn again (the display's scale changed). }
    procedure Refresh;
    property Game: TStackwellGame read FGame;
    { A game going (not over). }
    property Playing: Boolean read GetPlaying;
    property Paused: Boolean read FPaused;
    property Best: Int64 read FBest write FBest;
    property StartLevel: LongInt read FStartLevel write FStartLevel;
    property ShowGhost: Boolean read GetShowGhost write SetShowGhost;
    property SoundEnabled: Boolean read GetSoundEnabled write SetSoundEnabled;
    property OnGameOver: TBoardEvent read FOnGameOver write FOnGameOver;
    property OnStateChanged: TBoardEvent read FOnStateChanged write FOnStateChanged;
    property IsInterrupted: TInterruptionQuery read FIsInterrupted write FIsInterrupted;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Controls.Keys,
  Controls.FramePacing;

const
  LeftKeys: array[0..1] of LongWord = (KeyArrowLeft, KeyA);
  RightKeys: array[0..1] of LongWord = (KeyArrowRight, KeyD);
  SoftDropKeys: array[0..1] of LongWord = (KeyArrowDown, KeyS);
  TurnRightKeys: array[0..2] of LongWord = (KeyArrowUp, KeyX, KeyW);
  TurnLeftKeys: array[0..2] of LongWord = (KeyZ, KeyLeftControl, KeyRightControl);
  HardDropKeys: array[0..0] of LongWord = (KeySpace);
  HoldKeys: array[0..2] of LongWord = (KeyC, KeyLeftShift, KeyRightShift);
  BannerTexts: array[2..4] of string = ('Two rows', 'Three rows', 'Four rows!');

constructor TStackwellBoard.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FScene := TStackwellScene.Create;
  FKeys := TKeyStates.Create;
  FTimer := TFrameTimer.Create(Self, DefaultFramesPerSecond);
  FTimer.OnFrame := @Frame;
  FSounds := TStackwellSounds.Create;
  FStartLevel := 1;
  FSeed := LongWord(FrameClock div 1000) or 1;
end;

destructor TStackwellBoard.Destroy;
begin
  FTimer.Free;
  FSounds.Free;
  FGame.Free;
  FKeys.Free;
  FScene.Free;
  inherited Destroy;
end;

function TStackwellBoard.GetPlaying: Boolean;
begin
  Result := (FGame <> nil) and (FGame.Phase <> PhaseOver);
end;

function TStackwellBoard.GetShowGhost: Boolean;
begin
  Result := FScene.ShowGhost;
end;

procedure TStackwellBoard.SetShowGhost(Value: Boolean);
begin
  FScene.ShowGhost := Value;
  Invalidate;
end;

function TStackwellBoard.GetSoundEnabled: Boolean;
begin
  Result := FSounds.Enabled;
end;

procedure TStackwellBoard.SetSoundEnabled(Value: Boolean);
begin
  FSounds.Enabled := Value;
end;

procedure TStackwellBoard.UpdateTimer;
var
  Run: Boolean;
begin
  Run := Playing and not FPaused;
  if Run and not FTimer.Running then
  begin
    FTimer.Start;
    FSounds.Resume;
  end
  else if not Run and FTimer.Running then
    FTimer.Stop;
end;

procedure TStackwellBoard.NewGame;
begin
  FGame.Free;
  FSeed := LongWord((QWord(FSeed) * 1664525 + 1013904223) and $FFFFFFFF);
  FGame := TStackwellGame.Create(FStartLevel, FSeed or 1);
  FPaused := False;
  FKeys.ForgetPresses;
  FScene.ShowBanner('Level ' + IntToStr(FGame.Level));
  UpdateTimer;
  Invalidate;
  if Assigned(FOnStateChanged) then
    FOnStateChanged(Self);
end;

procedure TStackwellBoard.SetPaused(Value: Boolean);
begin
  if not Playing then
    Value := False;
  if Value = FPaused then
    Exit;
  FPaused := Value;
  FKeys.ForgetPresses;
  if FPaused then
    FSounds.Suspend;
  UpdateTimer;
  Invalidate;
  if Assigned(FOnStateChanged) then
    FOnStateChanged(Self);
end;

procedure TStackwellBoard.TogglePause;
begin
  SetPaused(not FPaused);
end;

procedure TStackwellBoard.LoseKeys;
begin
  FKeys.ReleaseAll;
  if Playing then
    SetPaused(True);
end;

procedure TStackwellBoard.Refresh;
begin
  FScene.Invalidate;
  Invalidate;
end;

procedure TStackwellBoard.FocusChanged;
begin
  inherited FocusChanged;
  if not Focused then
    LoseKeys;
end;

function TStackwellBoard.ReadControls: TStackwellControls;
begin
  Result.LeftHeld := FKeys.AnyHeld(LeftKeys);
  Result.RightHeld := FKeys.AnyHeld(RightKeys);
  Result.SoftDropHeld := FKeys.AnyHeld(SoftDropKeys);
  Result.LeftPressed := FKeys.TakeAnyPress(LeftKeys);
  Result.RightPressed := FKeys.TakeAnyPress(RightKeys);
  Result.TurnRightPressed := FKeys.TakeAnyPress(TurnRightKeys);
  Result.TurnLeftPressed := FKeys.TakeAnyPress(TurnLeftKeys);
  Result.HardDropPressed := FKeys.TakeAnyPress(HardDropKeys);
  Result.HoldPressed := FKeys.TakeAnyPress(HoldKeys);
end;

procedure TStackwellBoard.ShowEvents(Events: TGameEvents);
begin
  if Events = [] then
    Exit;
  FSounds.PlayEvents(Events, FGame.LastClearRows);
  if EventCleanWell in Events then
    FScene.ShowBanner('Clean well!')
  else if EventLevelUp in Events then
    FScene.ShowBanner('Level ' + IntToStr(FGame.Level))
  else if (EventClear in Events) and (FGame.LastClearRows >= 2) then
    FScene.ShowBanner(BannerTexts[FGame.LastClearRows])
  else if (EventChain in Events) and (FGame.Chain >= 3) then
    FScene.ShowBanner(Format('Chain x%d', [FGame.Chain]));
end;

procedure TStackwellBoard.Frame(Sender: TFrameTimer; Steps: LongInt);
var
  Step: LongInt;
  Controls: TStackwellControls;
begin
  if (FGame = nil) or (Assigned(FIsInterrupted) and FIsInterrupted()) then
    Exit;
  for Step := 1 to Steps do
  begin
    Controls := ReadControls;
    FGame.Step(Controls, Sender.StepSeconds);
    FScene.Advance(Sender.StepSeconds);
    ShowEvents(FGame.TakeEvents);
    if FGame.Phase = PhaseOver then
      Break;
  end;
  Invalidate;
  if FGame.Phase = PhaseOver then
  begin
    UpdateTimer;
    if FGame.Score > FBest then
      FBest := FGame.Score;
    if Assigned(FOnStateChanged) then
      FOnStateChanged(Self);
    if Assigned(FOnGameOver) then
      FOnGameOver(Self);
  end;
end;

function Contains(const Codes: array of LongWord; Code: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Codes) do
    if Codes[Index] = Code then
      Exit(True);
  Result := False;
end;

function TStackwellBoard.GameKey(Code: LongWord): Boolean;
begin
  Result := Contains(LeftKeys, Code) or Contains(RightKeys, Code) or Contains(SoftDropKeys, Code) or
    Contains(TurnRightKeys, Code) or Contains(TurnLeftKeys, Code) or Contains(HardDropKeys, Code) or
    Contains(HoldKeys, Code);
end;

function TStackwellBoard.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  if (Code = KeyP) or (Code = KeyEscape) then
  begin
    if Playing then
      TogglePause;
    Exit(Playing);
  end;
  if IsEnterKey(Code) then
  begin
    if not Playing then
      NewGame
    else if FPaused then
      SetPaused(False);
    Exit(True);
  end;
  if not GameKey(Code) then
    Exit(False);
  FKeys.Press(Code);
  Result := True;
end;

procedure TStackwellBoard.KeyUp(Code, Modifiers: LongWord);
begin
  FKeys.Release(Code);
end;

procedure TStackwellBoard.Paint(var Canvas: TCanvas);
var
  Card: TSceneCard;
begin
  if FGame = nil then
    Card := CardWelcome
  else if FGame.Phase = PhaseOver then
    Card := CardOver
  else if FPaused then
    Card := CardPaused
  else
    Card := CardNone;
  FScene.Paint(Canvas, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), FGame, Card, FBest);
end;

end.
