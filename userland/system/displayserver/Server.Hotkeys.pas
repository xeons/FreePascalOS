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
  Keys for the whole desktop: keys the shell takes (RequestRegisterHotkey),
  which reach it whatever window is active - Ctrl+Shift+Escape opens the
  task manager even while a program that has stopped responding is
  active.

  A key is taken with the modifiers that must be held with it; pressed
  with exactly those (Shift, Ctrl, Alt and AltGr compared, the locks
  not), it goes to the shell as EventHotkey and no window hears of it,
  its release neither, so a program never sees half a key. The keys go
  when the shell does. While the screen is locked (Server.ScreenLock)
  they are swallowed: neither the shell nor any window hears them.

  A key taken to hold the keyboard (HotkeyHoldsKeyboard: Alt+Tab, a
  window switcher shown while Alt is held) sends every key after it to
  the shell as well (EventHotkey with HotkeyHeldKey, pressed or let
  go), until the modifiers it was taken with are all let go: then the
  shell hears HotkeyReleased and the keys go to the active window
  again.
}
unit Server.Hotkeys;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{ Takes (Take) or gives back the key Code with Modifiers for the shell;
  Flags: HotkeyHoldsKeyboard. }
procedure SetHotkey(Code, Modifiers: LongWord; Take: Boolean; Flags: LongWord);
{ The shell is gone: so are its keys. }
procedure ForgetHotkeys;
{ True if the key event is the shell's (it has been sent there): it must
  not go to the active window. }
function TakeHotkeyEvent(const Event: TAbiInputEvent): Boolean;

implementation

uses
  Windowing.Protocol,
  Server.Shell,
  Server.ScreenLock;

const
  MaximumHotkeys = 64;
  { The modifiers that tell one key combination from another. }
  ComparedModifiers = ModifierShift or ModifierControl or ModifierAlt or ModifierAltGr or ModifierSuper;
  NoKey = High(LongWord);

type
  THotkey = record
    Code: LongWord;
    Modifiers: LongWord;
    Flags: LongWord;
  end;

var
  Hotkeys: array[0..MaximumHotkeys - 1] of THotkey;
  HotkeyCount: LongInt;
  { A key that was taken when pressed: its release is taken too. }
  HeldHotkeyCode: LongWord = NoKey;
  { While a key that holds the keyboard is held: the modifiers it was
    taken with (0: none is held). }
  HoldingModifiers: LongWord;
  { A key registered alone (HotkeyAlone) that is down with no other key
    pressed since: its release tells the shell. }
  AloneCode: LongWord = NoKey;

function IndexOfAloneHotkey(Code: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to HotkeyCount - 1 do
    if (Hotkeys[Index].Code = Code) and ((Hotkeys[Index].Flags and HotkeyAlone) <> 0) then
      Exit(Index);
  Result := -1;
end;

{ Follows a key registered alone: down, then let go with nothing between
  (True: the release tells the shell, and is not taken). }
function AloneKeyLetGo(const Event: TAbiInputEvent): Boolean;
begin
  Result := False;
  if Event.Value <> 0 then
  begin
    if Event.Code = AloneCode then
      Exit;
    AloneCode := NoKey;
    if (IndexOfAloneHotkey(Event.Code) >= 0) and
       ((Event.Modifiers and (ModifierShift or ModifierControl or ModifierAlt or ModifierAltGr)) = 0) then
      AloneCode := Event.Code;
    Exit;
  end;
  if Event.Code <> AloneCode then
    Exit;
  AloneCode := NoKey;
  Result := True;
end;

function IndexOfHotkey(Code, Modifiers: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to HotkeyCount - 1 do
    if (Hotkeys[Index].Code = Code) and (Hotkeys[Index].Modifiers = Modifiers) and
       ((Hotkeys[Index].Flags and HotkeyAlone) = 0) then
      Exit(Index);
  Result := -1;
end;

procedure SetHotkey(Code, Modifiers: LongWord; Take: Boolean; Flags: LongWord);
var
  Index: LongInt;
begin
  Modifiers := Modifiers and ComparedModifiers;
  if (Flags and HotkeyAlone) <> 0 then
    Index := IndexOfAloneHotkey(Code)
  else
    Index := IndexOfHotkey(Code, Modifiers);
  if Take and (Index >= 0) then
    Hotkeys[Index].Flags := Flags
  else if Take and (HotkeyCount < MaximumHotkeys) then
  begin
    Hotkeys[HotkeyCount].Code := Code;
    Hotkeys[HotkeyCount].Modifiers := Modifiers;
    Hotkeys[HotkeyCount].Flags := Flags;
    Inc(HotkeyCount);
  end
  else if not Take and (Index >= 0) then
  begin
    Hotkeys[Index] := Hotkeys[HotkeyCount - 1];
    Dec(HotkeyCount);
  end;
end;

procedure ForgetHotkeys;
begin
  HotkeyCount := 0;
  HeldHotkeyCode := NoKey;
  HoldingModifiers := 0;
  AloneCode := NoKey;
end;

procedure TellShell(Code, Modifiers, Flags: LongWord; Value: LongInt);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(EventHotkey, 0);
  Message.Code := Code;
  Message.Modifiers := Modifiers;
  Message.Flags := Flags;
  Message.Value := Value;
  if not ScreenLocked then
    SendToShell(Message);
end;

{ A key while a key holding the keyboard is held: the shell's, and the
  hold ends with its modifiers. }
procedure TakeHeldKey(const Event: TAbiInputEvent);
begin
  HeldHotkeyCode := NoKey;
  TellShell(Event.Code, Event.Modifiers, HotkeyHeldKey, Event.Value);
  if (Event.Modifiers and HoldingModifiers) = 0 then
  begin
    HoldingModifiers := 0;
    TellShell(0, Event.Modifiers, HotkeyReleased, 0);
  end;
end;

function TakeHotkeyEvent(const Event: TAbiInputEvent): Boolean;
var
  Index: LongInt;
begin
  if HoldingModifiers <> 0 then
  begin
    TakeHeldKey(Event);
    Exit(True);
  end;
  if AloneKeyLetGo(Event) then
  begin
    TellShell(Event.Code, 0, 0, 1);
    Exit(False);
  end;
  if Event.Value = 0 then
  begin
    Result := Event.Code = HeldHotkeyCode;
    if Result then
      HeldHotkeyCode := NoKey;
    Exit;
  end;
  Index := IndexOfHotkey(Event.Code, Event.Modifiers and ComparedModifiers);
  if Index < 0 then
    Exit(False);
  HeldHotkeyCode := Event.Code;
  TellShell(Event.Code, Event.Modifiers, 0, 1);
  if ((Hotkeys[Index].Flags and HotkeyHoldsKeyboard) <> 0) and (Hotkeys[Index].Modifiers <> 0) and
     not ScreenLocked then
    HoldingModifiers := Hotkeys[Index].Modifiers;
  Result := True;
end;

end.
