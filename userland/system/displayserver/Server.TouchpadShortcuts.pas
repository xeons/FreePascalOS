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
  Swipes as the shell's keys (Desktop.ShellKeys), so a swipe does just
  what its keys do, whatever shell runs:

    up                  Super+Tab: the overview of windows and desktops
    down                Super+D: show the desktop (again: windows back)
    sideways, "apps"    Alt+Tab (Shift+Alt+Tab going left), Alt held
                        while the fingers stay: each further step is
                        another Tab, lifting them lets Alt go and picks
                        the window
    sideways, "desktops" Ctrl+Super+Right (Left): the next (previous)
                        virtual desktop

  Only the key events are made here; Server.Input feeds them through
  its keyboard path (the hotkeys first).
}
unit Server.TouchpadShortcuts;

{$mode objfpc}

interface

uses
  Server.TouchpadTypes;

const
  MaximumSyntheticKeys = 8;

type
  TSyntheticKey = record
    Code: LongWord;
    Pressed: Boolean;
    Modifiers: LongWord;
  end;

  TSyntheticKeys = record
    Count: Integer;
    Items: array[0..MaximumSyntheticKeys - 1] of TSyntheticKey;
  end;

  { Alt held for the window switcher between swipe steps. }
  TSwipeKeysState = record
    HoldingAlt: Boolean;
  end;

{ The keys for a swipe action (ActionSwipeBegin, Step, End) under the
  setting for its finger count (TouchpadSwipe*). }
procedure KeysForSwipe(constref Action: TTouchpadAction; Setting: LongInt; var State: TSwipeKeysState;
  out Keys: TSyntheticKeys);

implementation

uses
  Abi.SystemCalls,
  Windowing.TouchpadOptions;

const
  KeyTab = $0F;
  KeyD = $20;
  KeyAlt = $38;
  KeyArrowLeft = $4B or KeyCodeExtended;
  KeyArrowRight = $4D or KeyCodeExtended;

procedure Add(var Keys: TSyntheticKeys; Code: LongWord; Pressed: Boolean; Modifiers: LongWord);
begin
  if Keys.Count >= MaximumSyntheticKeys then
    Exit;
  Keys.Items[Keys.Count].Code := Code;
  Keys.Items[Keys.Count].Pressed := Pressed;
  Keys.Items[Keys.Count].Modifiers := Modifiers;
  Inc(Keys.Count);
end;

{ A key pressed and let go with Modifiers held. }
procedure Stroke(var Keys: TSyntheticKeys; Code: LongWord; Modifiers: LongWord);
begin
  Add(Keys, Code, True, Modifiers);
  Add(Keys, Code, False, Modifiers);
end;

procedure SwitcherStep(var Keys: TSyntheticKeys; Direction: TSwipeDirection);
begin
  if Direction = SwipeLeft then
    Stroke(Keys, KeyTab, ModifierAlt or ModifierShift)
  else
    Stroke(Keys, KeyTab, ModifierAlt);
end;

procedure KeysForSwipe(constref Action: TTouchpadAction; Setting: LongInt; var State: TSwipeKeysState;
  out Keys: TSyntheticKeys);
begin
  Keys.Count := 0;
  case Action.Kind of
    ActionSwipeBegin:
      begin
        if Setting = TouchpadSwipeNothing then
          Exit;
        case Action.Direction of
          SwipeUp: Stroke(Keys, KeyTab, ModifierSuper);
          SwipeDown: Stroke(Keys, KeyD, ModifierSuper);
          SwipeLeft, SwipeRight:
            if Setting = TouchpadSwipeApps then
            begin
              SwitcherStep(Keys, Action.Direction);
              State.HoldingAlt := True;
            end
            else if Action.Direction = SwipeLeft then
              Stroke(Keys, KeyArrowLeft, ModifierSuper or ModifierControl)
            else
              Stroke(Keys, KeyArrowRight, ModifierSuper or ModifierControl);
        end;
      end;
    ActionSwipeStep:
      if State.HoldingAlt then
        SwitcherStep(Keys, Action.Direction);
    ActionSwipeEnd:
      if State.HoldingAlt then
      begin
        { Alt let go: the switcher picks the window. }
        Add(Keys, KeyAlt, False, 0);
        State.HoldingAlt := False;
      end;
  end;
end;

end.
