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
  How the title buttons look: hot while the pointer is over one, pressed
  while the button that was pressed on it is held and the pointer is
  over it (moving off it lets it up: letting go there does nothing).

  One button at most is hot or pressed. Server.Input says which as the
  pointer moves; Server.Frames draws it so; a change damages the buttons
  concerned.

  A button's glow (TitleButtonGlow, 0 to 255) follows its hotness
  smoothly: it brightens quickly when the pointer comes and fades back
  when it leaves (the levels of libcontrols' fades, Controls.FadeLevels),
  for the glass buttons (TTheme.GlassTitleButtons). While a glow moves
  the server's loop wakes every frame (TitleButtonFadeWaitTime) and
  StepTitleButtonFades damages the buttons that moved; with none moving
  it sleeps as before.
}
unit Server.TitleButtons;

{$mode objfpc}
{$H+}

interface

uses
  Server.Windows,
  Server.Frames;

{ The button under the pointer (Window nil or Button not a title button:
  none), drawn pressed if Pressed. }
procedure TrackTitleButton(Window: TServerWindow; Button: THitArea; Pressed: Boolean);
{ How Window's Button looks now. }
function TitleButtonIsHot(Window: TServerWindow; Button: THitArea): Boolean;
function TitleButtonIsPressed(Window: TServerWindow; Button: THitArea): Boolean;
{ How far Window's Button has brightened towards its hot look (0 to
  255). }
function TitleButtonGlow(Window: TServerWindow; Button: THitArea): Byte;
{ Milliseconds until the next frame of a glow that is moving
  (InfiniteWait: none is). }
function TitleButtonFadeWaitTime: Int64;
{ Damages the buttons whose glow moved since the last time. }
procedure StepTitleButtonFades;
{ The window is going: no button of it is hot or glowing. }
procedure ForgetWindowInTitleButtons(Window: TServerWindow);

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel,
  Windowing.Theme,
  Controls.FadeLevels,
  Server.Composer;

type
  TButtonGlow = record
    Window: TServerWindow;
    Button: THitArea;
    StartLevel: Byte;
    Target: Byte;
    Started: QWord;
    Duration: LongWord;
    { Over, and its last frame damaged. }
    Settled: Boolean;
  end;

var
  HotWindow: TServerWindow;
  HotButton: THitArea;
  HotPressed: Boolean;
  Glows: array of TButtonGlow;
  GlowCount: LongInt;

function Clock: QWord;
begin
  Result := QWord(KernelGetTime(TimeUptimeMilliseconds));
end;

function IsTitleButton(Button: THitArea): Boolean;
begin
  Result := Button in [HitClose, HitMaximize, HitMinimize];
end;

procedure DamageButton(Window: TServerWindow; Button: THitArea);
begin
  if (Window <> nil) and Window.Visible and IsTitleButton(Button) then
    AddDamage(TitleButtonRectangle(Window, Button));
end;

function GlowIndex(Window: TServerWindow; Button: THitArea): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to GlowCount - 1 do
    if (Glows[Index].Window = Window) and (Glows[Index].Button = Button) then
      Exit(Index);
  Result := -1;
end;

procedure RemoveGlow(Index: LongInt);
begin
  if Index < GlowCount - 1 then
    Glows[Index] := Glows[GlowCount - 1];
  Dec(GlowCount);
end;

function TitleButtonGlow(Window: TServerWindow; Button: THitArea): Byte;
var
  Index: LongInt;
begin
  Index := GlowIndex(Window, Button);
  if Index < 0 then
    Exit(0);
  Result := FadeLevelAt(Glows[Index].StartLevel, Glows[Index].Target, Glows[Index].Started, Clock,
    Glows[Index].Duration);
end;

{ Window's Button glows towards Target. }
procedure FadeButton(Window: TServerWindow; Button: THitArea; Target: Byte; FullDuration: LongWord);
var
  Index: LongInt;
  Current: Byte;
begin
  if (Window = nil) or not IsTitleButton(Button) or not Theme.GlassTitleButtons then
    Exit;
  Current := TitleButtonGlow(Window, Button);
  Index := GlowIndex(Window, Button);
  if Index < 0 then
  begin
    if Target = 0 then
      Exit;
    if GlowCount = Length(Glows) then
      SetLength(Glows, 2 * GlowCount + 4);
    Index := GlowCount;
    Inc(GlowCount);
    Glows[Index].Window := Window;
    Glows[Index].Button := Button;
  end
  else if Glows[Index].Target = Target then
    Exit;
  Glows[Index].StartLevel := Current;
  Glows[Index].Target := Target;
  Glows[Index].Started := Clock;
  Glows[Index].Duration := FadeDurationFor(Current, Target, FullDuration);
  Glows[Index].Settled := False;
end;

function TitleButtonFadeWaitTime: Int64;
var
  Index: LongInt;
begin
  for Index := 0 to GlowCount - 1 do
    if not Glows[Index].Settled then
      Exit(FadeFrameInterval);
  Result := InfiniteWait;
end;

procedure StepTitleButtonFades;
var
  Index: LongInt;
  Now: QWord;
  Window: TServerWindow;
  Button: THitArea;
begin
  Now := Clock;
  Index := 0;
  while Index < GlowCount do
  begin
    if Glows[Index].Settled then
    begin
      Inc(Index);
      Continue;
    end;
    Window := Glows[Index].Window;
    Button := Glows[Index].Button;
    if not FadeIsOver(Glows[Index].Started, Now, Glows[Index].Duration) then
      Inc(Index)
    else if Glows[Index].Target = 0 then
      { Back to its plain look: forgotten. }
      RemoveGlow(Index)
    else
    begin
      Glows[Index].Settled := True;
      Inc(Index);
    end;
    DamageButton(Window, Button);
  end;
end;

procedure TrackTitleButton(Window: TServerWindow; Button: THitArea; Pressed: Boolean);
begin
  if (Window = nil) or not IsTitleButton(Button) then
  begin
    Window := nil;
    Button := HitNothing;
    Pressed := False;
  end;
  if (Window = HotWindow) and (Button = HotButton) and (Pressed = HotPressed) then
    Exit;
  DamageButton(HotWindow, HotButton);
  if (Window <> HotWindow) or (Button <> HotButton) then
  begin
    FadeButton(HotWindow, HotButton, 0, HoverFadeOutTime);
    FadeButton(Window, Button, 255, HoverFadeInTime);
  end;
  HotWindow := Window;
  HotButton := Button;
  HotPressed := Pressed;
  DamageButton(HotWindow, HotButton);
end;

function TitleButtonIsHot(Window: TServerWindow; Button: THitArea): Boolean;
begin
  Result := (Window = HotWindow) and (Button = HotButton) and not HotPressed;
end;

function TitleButtonIsPressed(Window: TServerWindow; Button: THitArea): Boolean;
begin
  Result := (Window = HotWindow) and (Button = HotButton) and HotPressed;
end;

procedure ForgetWindowInTitleButtons(Window: TServerWindow);
var
  Index: LongInt;
begin
  if HotWindow = Window then
  begin
    HotWindow := nil;
    HotButton := HitNothing;
    HotPressed := False;
  end;
  Index := 0;
  while Index < GlowCount do
    if Glows[Index].Window = Window then
      RemoveGlow(Index)
    else
      Inc(Index);
end;

end.
