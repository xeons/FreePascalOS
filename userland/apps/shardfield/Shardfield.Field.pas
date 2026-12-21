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
  Shardfield's playing field: the control the game is played on.

  It keeps the game (Shardfield.World), draws it (Shardfield.Scene and
  Shardfield.Overlay) and runs it on a frame timer (Controls.FrameTimer,
  60 steps a second) while a game is going and not paused; after the
  last ship is lost the wreckage settles for a few seconds before the
  timer stops. Keys are kept as held (Controls.KeyStates) and read each
  step:

    Left, Right (A, D)        turn
    Up (W)                    thrust
    Space, Ctrl               fire (hold for a stream)
    Down (S), Shift           shield, while there is energy
    P, Esc                    pause and go on
    Enter                     launch a game (when none is going)

  While the program says it is interrupted (a menu open, the window
  inactive) the game stands still; losing the keyboard pauses it.
}
unit Shardfield.Field;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Controls.KeyStates,
  Controls.FrameTimer,
  Shardfield.World,
  Shardfield.Scene,
  Shardfield.Overlay,
  Shardfield.Sounds;

type
  TShardField = class;
  TFieldEvent = procedure(Sender: TShardField) of object;
  TInterruptionQuery = function: Boolean of object;

  TShardField = class(TControl)
  private
    FWorld: TShardWorld;
    FScene: TShardScene;
    FKeys: TKeyStates;
    FTimer: TFrameTimer;
    FSounds: TShardSounds;
    FPaused: Boolean;
    FSettling: Double;
    FOverTold: Boolean;
    FBest: Int64;
    FSeed: LongWord;
    FOnGameOver: TFieldEvent;
    FOnStateChanged: TFieldEvent;
    FIsInterrupted: TInterruptionQuery;
    procedure Frame(Sender: TFrameTimer; Steps: LongInt);
    function ReadControls: TShardControls;
    procedure UpdateTimer;
    procedure StateChanged;
    function GetPlaying: Boolean;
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
    procedure LoseKeys;
    procedure Refresh;
    property World: TShardWorld read FWorld;
    property Playing: Boolean read GetPlaying;
    property Paused: Boolean read FPaused;
    property Best: Int64 read FBest write FBest;
    property SoundEnabled: Boolean read GetSoundEnabled write SetSoundEnabled;
    property OnGameOver: TFieldEvent read FOnGameOver write FOnGameOver;
    property OnStateChanged: TFieldEvent read FOnStateChanged write FOnStateChanged;
    property IsInterrupted: TInterruptionQuery read FIsInterrupted write FIsInterrupted;
  end;

implementation

uses
  Drawing.Rectangles,
  Controls.Keys,
  Controls.FramePacing;

const
  { Seconds the wreckage drifts after the last ship before all stops. }
  SettleSeconds = 3.0;
  TurnLeftKeys: array[0..1] of LongWord = (KeyArrowLeft, KeyA);
  TurnRightKeys: array[0..1] of LongWord = (KeyArrowRight, KeyD);
  ThrustKeys: array[0..1] of LongWord = (KeyArrowUp, KeyW);
  FireKeys: array[0..2] of LongWord = (KeySpace, KeyLeftControl, KeyRightControl);
  ShieldKeys: array[0..3] of LongWord = (KeyArrowDown, KeyS, KeyLeftShift, KeyRightShift);

constructor TShardField.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := True;
  FScene := TShardScene.Create;
  FKeys := TKeyStates.Create;
  FTimer := TFrameTimer.Create(Self, DefaultFramesPerSecond);
  FTimer.OnFrame := @Frame;
  FSounds := TShardSounds.Create;
  FSeed := LongWord(FrameClock div 1000) or 1;
end;

destructor TShardField.Destroy;
begin
  FTimer.Free;
  FSounds.Free;
  FWorld.Free;
  FKeys.Free;
  FScene.Free;
  inherited Destroy;
end;

function TShardField.GetPlaying: Boolean;
begin
  Result := (FWorld <> nil) and not FWorld.Over;
end;

function TShardField.GetSoundEnabled: Boolean;
begin
  Result := FSounds.Enabled;
end;

procedure TShardField.SetSoundEnabled(Value: Boolean);
begin
  FSounds.Enabled := Value;
end;

procedure TShardField.StateChanged;
begin
  if Assigned(FOnStateChanged) then
    FOnStateChanged(Self);
end;

procedure TShardField.UpdateTimer;
var
  Run: Boolean;
begin
  Run := (FWorld <> nil) and not FPaused and (Playing or (FSettling > 0));
  if Run and not FTimer.Running then
  begin
    FTimer.Start;
    FSounds.Resume;
  end
  else if not Run and FTimer.Running then
    FTimer.Stop;
end;

procedure TShardField.NewGame;
begin
  FWorld.Free;
  FSeed := LongWord((QWord(FSeed) * 1664525 + 1013904223) and $FFFFFFFF);
  FWorld := TShardWorld.Create(FSeed or 1);
  FPaused := False;
  FOverTold := False;
  FSettling := 0;
  FKeys.ForgetPresses;
  UpdateTimer;
  Invalidate;
  StateChanged;
end;

procedure TShardField.SetPaused(Value: Boolean);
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
  StateChanged;
end;

procedure TShardField.TogglePause;
begin
  SetPaused(not FPaused);
end;

procedure TShardField.LoseKeys;
begin
  FKeys.ReleaseAll;
  if Playing then
    SetPaused(True);
end;

procedure TShardField.Refresh;
begin
  FScene.Invalidate;
  Invalidate;
end;

procedure TShardField.FocusChanged;
begin
  inherited FocusChanged;
  if not Focused then
    LoseKeys;
end;

function TShardField.ReadControls: TShardControls;
begin
  Result.TurnLeft := FKeys.AnyHeld(TurnLeftKeys);
  Result.TurnRight := FKeys.AnyHeld(TurnRightKeys);
  Result.Thrust := FKeys.AnyHeld(ThrustKeys);
  { A tap between two frames still fires once. }
  Result.Fire := FKeys.TakeAnyPress(FireKeys) or FKeys.AnyHeld(FireKeys);
  Result.Shield := FKeys.AnyHeld(ShieldKeys);
end;

procedure TShardField.Frame(Sender: TFrameTimer; Steps: LongInt);
var
  Step: LongInt;
  Controls: TShardControls;
  Events: TShardEvents;
begin
  if (FWorld = nil) or (Assigned(FIsInterrupted) and FIsInterrupted()) then
    Exit;
  for Step := 1 to Steps do
  begin
    Controls := ReadControls;
    if FWorld.Over then
      Controls := NoShardControls;
    FWorld.Step(Controls, Sender.StepSeconds);
    Events := FWorld.TakeEvents;
    FSounds.PlayStep(FWorld, Events, Sender.StepSeconds);
    if FWorld.Over then
      FSettling := FSettling - Sender.StepSeconds;
    if (ShardGameOver in Events) then
      FSettling := SettleSeconds;
  end;
  Invalidate;
  if FWorld.Over and not FOverTold then
  begin
    FOverTold := True;
    if FWorld.Score > FBest then
      FBest := FWorld.Score;
    StateChanged;
  end;
  if FWorld.Over and (FSettling <= 0) then
  begin
    UpdateTimer;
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

function TShardField.GameKey(Code: LongWord): Boolean;
begin
  Result := Contains(TurnLeftKeys, Code) or Contains(TurnRightKeys, Code) or Contains(ThrustKeys, Code) or
    Contains(FireKeys, Code) or Contains(ShieldKeys, Code);
end;

function TShardField.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  if (Code = KeyP) or (Code = KeyEscape) then
  begin
    if Playing then
      TogglePause;
    Exit(Playing);
  end;
  if IsEnterKey(Code) then
  begin
    if not Playing and (FSettling <= 0) then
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

procedure TShardField.KeyUp(Code, Modifiers: LongWord);
begin
  FKeys.Release(Code);
end;

procedure TShardField.Paint(var Canvas: TCanvas);
var
  Card: TOverlayCard;
begin
  FScene.Paint(Canvas, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds), FWorld);
  if FWorld = nil then
    Card := OverlayWelcome
  else if FWorld.Over and (FSettling <= 0) then
    Card := OverlayOver
  else if FPaused then
    Card := OverlayPaused
  else
    Card := OverlayNone;
  PaintOverlay(Canvas, FScene.View, FWorld, Card, FBest);
end;

end.
