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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Key states: which keys are held, for programs that poll the keyboard
  each frame (games) rather than react to each key.

  The window's KeyDown and KeyUp are passed on (Press, Release). A key
  held down comes again and again as the keyboard repeats it; Press
  tells a fresh press (the key was up) from a repeat. Each fresh press
  is also counted until taken (TakePress), so a key tapped and let go
  between two frames is still seen once. When the window loses the
  keyboard its key-ups go elsewhere: ReleaseAll then forgets every key,
  so none stays stuck down.

  Codes are those of Controls.Keys (set 1 scan codes, with
  KeyCodeExtended, $100, for the E0 keys). Plain bookkeeping, tried on
  the host (tools/ArcadeTest).
}
unit Controls.KeyStates;

{$mode objfpc}

interface

const
  { Codes from 0 to KeyStateCodes - 1 (scan codes with or without
    KeyCodeExtended). }
  KeyStateCodes = $200;

type
  TKeyStates = class
  private
    FHeld: array[0..KeyStateCodes - 1] of Boolean;
    FPresses: array[0..KeyStateCodes - 1] of Word;
    FHeldCount: LongInt;
  public
    { A key came down (KeyDown); True for a fresh press, False for the
      keyboard repeating a held key (or a code out of range). }
    function Press(Code: LongWord): Boolean;
    { A key went up (KeyUp). }
    procedure Release(Code: LongWord);
    { Every key up and every press forgotten (the window lost the
      keyboard). }
    procedure ReleaseAll;
    { Presses not yet taken forgotten, keys held stay held (a game
      starting, after a pause). }
    procedure ForgetPresses;
    function Held(Code: LongWord): Boolean;
    { True (once for each) if the key had a fresh press not yet taken. }
    function TakePress(Code: LongWord): Boolean;
    { Any of the keys held. }
    function AnyHeld(const Codes: array of LongWord): Boolean;
    { TakePress for each; True if any had one (all are taken). }
    function TakeAnyPress(const Codes: array of LongWord): Boolean;
    property HeldCount: LongInt read FHeldCount;
  end;

implementation

function TKeyStates.Press(Code: LongWord): Boolean;
begin
  if Code >= KeyStateCodes then
    Exit(False);
  Result := not FHeld[Code];
  if Result then
  begin
    FHeld[Code] := True;
    Inc(FHeldCount);
    if FPresses[Code] < High(Word) then
      Inc(FPresses[Code]);
  end;
end;

procedure TKeyStates.Release(Code: LongWord);
begin
  if (Code >= KeyStateCodes) or not FHeld[Code] then
    Exit;
  FHeld[Code] := False;
  Dec(FHeldCount);
end;

procedure TKeyStates.ReleaseAll;
begin
  FillChar(FHeld, SizeOf(FHeld), 0);
  FillChar(FPresses, SizeOf(FPresses), 0);
  FHeldCount := 0;
end;

procedure TKeyStates.ForgetPresses;
begin
  FillChar(FPresses, SizeOf(FPresses), 0);
end;

function TKeyStates.Held(Code: LongWord): Boolean;
begin
  Result := (Code < KeyStateCodes) and FHeld[Code];
end;

function TKeyStates.TakePress(Code: LongWord): Boolean;
begin
  if (Code >= KeyStateCodes) or (FPresses[Code] = 0) then
    Exit(False);
  Dec(FPresses[Code]);
  Result := True;
end;

function TKeyStates.AnyHeld(const Codes: array of LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Codes) do
    if Held(Codes[Index]) then
      Exit(True);
  Result := False;
end;

function TKeyStates.TakeAnyPress(const Codes: array of LongWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to High(Codes) do
    if TakePress(Codes[Index]) then
      Result := True;
end;

end.
