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
  The keys and switches of platform drivers (WMI hotkeys, the Intel
  virtual buttons, the Acer wireless button) as input events: each
  driver has an input source of its own (as each is an input device on
  Linux), and reports through its sparse keymap (Io.SparseKeymaps) as
  sparse_keymap_report_event does. Each key press is logged:
  "[input] asus-nb-wmi key 0x88 KEY_RFKILL". Passive level (a driver's
  thread or the WMI event thread), never from an interrupt.
}
unit Io.PlatformKeys;

{$mode objfpc}

interface

uses
  Io.SparseKeymaps;

type
  TPlatformKeys = record
    Source: Word;
    { The driver's name, for the log. }
    Name: PChar;
  end;

procedure InitializePlatformKeys(out Keys: TPlatformKeys; Name: PChar);
{ sparse_keymap_report_event: the entry of Map for Code reported with
  Value (1 pressed, 0 released; a switch its own value), a key let go
  at once if AutoRelease; an unknown code as KEY_UNKNOWN pressed and
  released. False if Map had no entry for Code. }
function ReportSparseKeyEvent(var Keys: TPlatformKeys; Map: PSparseKey; Code: LongWord; Value: LongInt;
  AutoRelease: Boolean): Boolean;
{ A Linux key pressed (and released if AutoRelease) or released. }
procedure ReportPlatformKey(var Keys: TPlatformKeys; LinuxKey: Word; Code: LongWord; Value: LongInt;
  AutoRelease: Boolean);
{ A switch (InputSwitch*) set to Value. }
procedure ReportPlatformSwitch(var Keys: TPlatformKeys; Switch: LongWord; Value: LongInt);
{ Its driver stops: the switches it set are no longer told to a new
  reader of /dev/events (Io.InputEvents), as Linux's switch state goes
  with its input device, and one that was on (tablet mode) is told off
  to the reader there is. }
procedure ForgetPlatformKeys(var Keys: TPlatformKeys);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Io.InputEvents,
  Debug.Output;

procedure InitializePlatformKeys(out Keys: TPlatformKeys; Name: PChar);
begin
  Keys.Source := NewInputSource;
  Keys.Name := Name;
end;

procedure SendKey(var Keys: TPlatformKeys; KeyCode: LongWord; Pressed: Boolean);
var
  Event: TAbiInputEvent;
begin
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := InputEventKey;
  Event.Source := Keys.Source;
  Event.Code := KeyCode;
  if Pressed then
    Event.Value := 1;
  AddInputEvent(Event);
end;

procedure LogKey(var Keys: TPlatformKeys; LinuxKey: Word; Code: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('input');
  DebugWrite(Keys.Name);
  DebugWrite(' key 0x');
  DebugWriteHex(Code, 2);
  DebugWrite(' ');
  DebugWriteLine(LinuxKeyName(LinuxKey));
  DebugEndMessage;
end;

procedure ReportPlatformKey(var Keys: TPlatformKeys; LinuxKey: Word; Code: LongWord; Value: LongInt;
  AutoRelease: Boolean);
var
  KeyCode: LongWord;
begin
  KeyCode := LinuxKeyToKeyCode(LinuxKey);
  if Value <> 0 then
    LogKey(Keys, LinuxKey, Code);
  SendKey(Keys, KeyCode, Value <> 0);
  if (Value <> 0) and AutoRelease then
    SendKey(Keys, KeyCode, False);
end;

procedure ReportPlatformSwitch(var Keys: TPlatformKeys; Switch: LongWord; Value: LongInt);
var
  Event: TAbiInputEvent;
begin
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := InputEventSwitch;
  Event.Source := Keys.Source;
  Event.Code := Switch;
  Event.Value := Value;
  AddInputEvent(Event);
end;

function ReportSparseKeyEvent(var Keys: TPlatformKeys; Map: PSparseKey; Code: LongWord; Value: LongInt;
  AutoRelease: Boolean): Boolean;
var
  Entry: PSparseKey;
  Switch: LongWord;
begin
  Entry := FindSparseKey(Map, Code);
  if Entry = nil then
  begin
    { Reported as a debugging aid, as Linux does. }
    ReportPlatformKey(Keys, LinuxKeyUnknown, Code, Value, True);
    Exit(False);
  end;
  case Entry^.Kind of
    SparseKeyKey:
      ReportPlatformKey(Keys, Entry^.LinuxCode, Code, Value, AutoRelease);
    SparseKeySwitch:
      if LinuxSwitchToSwitch(Entry^.LinuxCode, Switch) then
        ReportPlatformSwitch(Keys, Switch, Entry^.SwitchValue);
  end;
  Result := True;
end;

procedure ForgetPlatformKeys(var Keys: TPlatformKeys);
begin
  ForgetInputSource(Keys.Source);
end;

end.
