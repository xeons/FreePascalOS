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
  The keys the shell takes for the whole desktop (the display server's
  hotkeys, Windowing.Shell's RegisterHotkey) and what each means
  (checked on the host, tools/ShellTest):

    Ctrl+Shift+Escape          the task manager
    Super (alone), Ctrl+Esc    the Start menu
    Super+R                    the Run dialog
    Super+L, Ctrl+Alt+L        lock the screen
    Super+1 ... Super+9        the Nth taskbar button (Shift: start anew)
    Super+T (Shift+Super+T)    the next (previous) button's thumbnails,
                               activated when Super is let go
    Super+B                    the hidden notification icons
    Super+D                    show the desktop (again: the windows back)
    Super+Home                 minimize all but the active window
    Super+Left, Super+Right    snap the active window to a half
    Super+Up, Super+Down       maximize; restore or minimize
    Shift+Super+Up             the active window the work area's height
    Super+Tab                  the overview of windows and desktops
    Ctrl+Super+Left, Right     the virtual desktop before or after
    Ctrl+Super+D               a new virtual desktop, shown
    Ctrl+Super+F4              the virtual desktop shown taken away
    Shift+Ctrl+Super+Left, Right  the active window to the desktop
                               before or after, which is shown
    Alt+Tab (Shift+Alt+Tab)    the window switcher, held while Alt is

  and a keyboard's system keys (Desktop.SystemKeyActions): Volume Up,
  Volume Down and Mute, Brightness Up and Down, the airplane mode key,
  Sleep, Power, Calculator, Browser Home and My Computer. The
  media keys (Play/Pause, Stop, Previous, Next) are not taken: they go
  to the active window, the media player when it is.

  Super+T and Alt+Tab hold the keyboard (HotkeyHoldsKeyboard): the keys
  after them come to the shell until their modifiers are let go. The
  Super keys alone count when let go with no key pressed between
  (HotkeyAlone), so Super with another key is that key's.
}
unit Desktop.ShellKeys;

{$mode objfpc}

interface

type
  TShellCommand = (ShellCommandNone, ShellCommandTaskManager, ShellCommandLock, ShellCommandButton,
    ShellCommandNewInstance, ShellCommandCycleButtons, ShellCommandCycleButtonsBack, ShellCommandNotificationArea,
    ShellCommandShowDesktop, ShellCommandMinimizeOthers, ShellCommandSnapLeft, ShellCommandSnapRight,
    ShellCommandMaximize, ShellCommandRestoreOrMinimize, ShellCommandMaximizeVertically, ShellCommandTaskView,
    ShellCommandPreviousDesktop, ShellCommandNextDesktop, ShellCommandNewDesktop, ShellCommandRemoveDesktop,
    ShellCommandWindowToPreviousDesktop, ShellCommandWindowToNextDesktop, ShellCommandSwitchWindows,
    ShellCommandSwitchWindowsBack, ShellCommandStartMenu, ShellCommandRun, ShellCommandVolumeUp,
    ShellCommandVolumeDown, ShellCommandMute, ShellCommandBrightnessUp, ShellCommandBrightnessDown,
    ShellCommandAirplaneMode, ShellCommandSleep, ShellCommandPowerKey, ShellCommandCalculator,
    ShellCommandBrowser, ShellCommandFiles);

{ Takes every key of the list from the display server. }
procedure RegisterShellKeys;
{ What key Code with Modifiers (as EventHotkey has them) means; Number:
  the button's (from 0) for ShellCommandButton and
  ShellCommandNewInstance. }
function CommandOfKey(Code, Modifiers: LongWord; out Number: LongInt): TShellCommand;

implementation

uses
  Abi.SystemCalls,
  Windowing.Protocol,
  Windowing.Shell,
  Controls.Keys;

const
  ComparedModifiers = ModifierShift or ModifierControl or ModifierAlt or ModifierAltGr or ModifierSuper;

type
  TShellKey = record
    Code: LongWord;
    Modifiers: LongWord;
    Command: TShellCommand;
    Flags: LongWord;
  end;

const
  LeftSuperKey = $5B or KeyCodeExtended;
  RightSuperKey = $5C or KeyCodeExtended;

  ShellKeys: array[0..36] of TShellKey = (
    (Code: LeftSuperKey; Modifiers: 0; Command: ShellCommandStartMenu; Flags: HotkeyAlone),
    (Code: RightSuperKey; Modifiers: 0; Command: ShellCommandStartMenu; Flags: HotkeyAlone),
    (Code: KeyEscape; Modifiers: ModifierControl; Command: ShellCommandStartMenu; Flags: 0),
    (Code: KeyR; Modifiers: ModifierSuper; Command: ShellCommandRun; Flags: 0),
    (Code: KeyEscape; Modifiers: ModifierControl or ModifierShift; Command: ShellCommandTaskManager; Flags: 0),
    (Code: KeyL; Modifiers: ModifierSuper; Command: ShellCommandLock; Flags: 0),
    (Code: KeyL; Modifiers: ModifierControl or ModifierAlt; Command: ShellCommandLock; Flags: 0),
    (Code: KeyT; Modifiers: ModifierSuper; Command: ShellCommandCycleButtons; Flags: HotkeyHoldsKeyboard),
    (Code: KeyT; Modifiers: ModifierSuper or ModifierShift; Command: ShellCommandCycleButtonsBack;
      Flags: HotkeyHoldsKeyboard),
    (Code: KeyB; Modifiers: ModifierSuper; Command: ShellCommandNotificationArea; Flags: 0),
    (Code: KeyD; Modifiers: ModifierSuper; Command: ShellCommandShowDesktop; Flags: 0),
    (Code: KeyHome; Modifiers: ModifierSuper; Command: ShellCommandMinimizeOthers; Flags: 0),
    (Code: KeyArrowLeft; Modifiers: ModifierSuper; Command: ShellCommandSnapLeft; Flags: 0),
    (Code: KeyArrowRight; Modifiers: ModifierSuper; Command: ShellCommandSnapRight; Flags: 0),
    (Code: KeyArrowUp; Modifiers: ModifierSuper; Command: ShellCommandMaximize; Flags: 0),
    (Code: KeyArrowDown; Modifiers: ModifierSuper; Command: ShellCommandRestoreOrMinimize; Flags: 0),
    (Code: KeyArrowUp; Modifiers: ModifierSuper or ModifierShift; Command: ShellCommandMaximizeVertically; Flags: 0),
    (Code: KeyTab; Modifiers: ModifierSuper; Command: ShellCommandTaskView; Flags: 0),
    (Code: KeyArrowLeft; Modifiers: ModifierSuper or ModifierControl; Command: ShellCommandPreviousDesktop; Flags: 0),
    (Code: KeyArrowRight; Modifiers: ModifierSuper or ModifierControl; Command: ShellCommandNextDesktop; Flags: 0),
    (Code: KeyD; Modifiers: ModifierSuper or ModifierControl; Command: ShellCommandNewDesktop; Flags: 0),
    (Code: KeyF4; Modifiers: ModifierSuper or ModifierControl; Command: ShellCommandRemoveDesktop; Flags: 0),
    (Code: KeyArrowLeft; Modifiers: ModifierSuper or ModifierControl or ModifierShift;
      Command: ShellCommandWindowToPreviousDesktop; Flags: 0),
    (Code: KeyArrowRight; Modifiers: ModifierSuper or ModifierControl or ModifierShift;
      Command: ShellCommandWindowToNextDesktop; Flags: 0),
    (Code: KeyTab; Modifiers: ModifierAlt; Command: ShellCommandSwitchWindows; Flags: HotkeyHoldsKeyboard),
    (Code: KeyTab; Modifiers: ModifierAlt or ModifierShift; Command: ShellCommandSwitchWindowsBack;
      Flags: HotkeyHoldsKeyboard),
    (Code: KeyCodeVolumeUp; Modifiers: 0; Command: ShellCommandVolumeUp; Flags: 0),
    (Code: KeyCodeVolumeDown; Modifiers: 0; Command: ShellCommandVolumeDown; Flags: 0),
    (Code: KeyCodeMute; Modifiers: 0; Command: ShellCommandMute; Flags: 0),
    (Code: KeyCodeBrightnessUp; Modifiers: 0; Command: ShellCommandBrightnessUp; Flags: 0),
    (Code: KeyCodeBrightnessDown; Modifiers: 0; Command: ShellCommandBrightnessDown; Flags: 0),
    (Code: KeyCodeAirplaneMode; Modifiers: 0; Command: ShellCommandAirplaneMode; Flags: 0),
    (Code: KeyCodeSleep; Modifiers: 0; Command: ShellCommandSleep; Flags: 0),
    (Code: KeyCodePower; Modifiers: 0; Command: ShellCommandPowerKey; Flags: 0),
    (Code: KeyCodeCalculator; Modifiers: 0; Command: ShellCommandCalculator; Flags: 0),
    (Code: KeyCodeBrowserHome; Modifiers: 0; Command: ShellCommandBrowser; Flags: 0),
    (Code: KeyCodeMyComputer; Modifiers: 0; Command: ShellCommandFiles; Flags: 0));

procedure RegisterShellKeys;
var
  Index: LongInt;
  Digit: LongWord;
begin
  for Index := 0 to High(ShellKeys) do
    RegisterHotkey(ShellKeys[Index].Code, ShellKeys[Index].Modifiers, True, ShellKeys[Index].Flags);
  { The digits, Super+1 to Super+9 with and without Shift. }
  for Digit := Key1 to Key9 do
  begin
    RegisterHotkey(Digit, ModifierSuper, True, 0);
    RegisterHotkey(Digit, ModifierSuper or ModifierShift, True, 0);
  end;
end;

function CommandOfKey(Code, Modifiers: LongWord; out Number: LongInt): TShellCommand;
var
  Index: LongInt;
begin
  Number := 0;
  Modifiers := Modifiers and ComparedModifiers;
  if (Code >= Key1) and (Code <= Key9) then
  begin
    Number := LongInt(Code - Key1);
    if Modifiers = ModifierSuper then
      Exit(ShellCommandButton);
    if Modifiers = ModifierSuper or ModifierShift then
      Exit(ShellCommandNewInstance);
    Exit(ShellCommandNone);
  end;
  for Index := 0 to High(ShellKeys) do
    if (ShellKeys[Index].Code = Code) and (ShellKeys[Index].Modifiers = Modifiers) then
      Exit(ShellKeys[Index].Command);
  Result := ShellCommandNone;
end;

end.
