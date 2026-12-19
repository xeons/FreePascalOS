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
  System calls for the keyboards' settings (CallGetKeyboardSettings,
  CallSetKeyboardSettings, CallDescribeKeyboardLayout,
  CallDescribeKeyCharacter, CallLoadKeyboardLayout).

  Keys become characters in the kernel, for the console and the display
  server's input alike (Drivers.KeyboardTranslation), through the tables
  user mode loads (Drivers.KeyboardLayouts; the layout files and their
  reading are user mode's, Sys.KeyboardLayoutFiles): one set for every
  keyboard and every program. Changing them is root's: the display
  server (root) changes them for whoever sits at the screen, as it does
  the mouse's settings, and the system settings service sets the
  system's at start.
}
unit Processes.KeyboardCalls;

{$mode objfpc}

interface

function PerformGetKeyboardSettings(SettingsAddress: QWord): Int64;
function PerformSetKeyboardSettings(SettingsAddress: QWord): Int64;
function PerformDescribeKeyboardLayout(Index: QWord; LayoutAddress: QWord): Int64;
function PerformDescribeKeyCharacter(Code: QWord; Level: QWord): Int64;
function PerformLoadKeyboardLayout(Slot: QWord; TableAddress: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess,
  Memory.KernelHeap,
  Drivers.KeyboardLayouts,
  Drivers.KeyboardTranslation,
  Drivers.KeyboardRepeat;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function PerformGetKeyboardSettings(SettingsAddress: QWord): Int64;
var
  Settings: TAbiKeyboardSettings;
begin
  FillMemory(@Settings, SizeOf(Settings), 0);
  CopyText(@Settings.Layout[0], CurrentKeyboardLayoutName, KeyboardLayoutNameCapacity);
  Settings.RepeatDelay := KeyRepeatDelay;
  Settings.RepeatRate := KeyRepeatRate;
  Settings.SwitchKeys := KeyboardSwitchKeys;
  Settings.ActiveSlot := CurrentKeyboardLayoutSlot;
  Result := -Int64(CopyToUser(SettingsAddress, @Settings, SizeOf(Settings)));
end;

function PerformSetKeyboardSettings(SettingsAddress: QWord): Int64;
var
  Settings: TAbiKeyboardSettings;
  Error: LongInt;
begin
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(Failure(ErrorNotPermitted));
  Error := CopyFromUser(@Settings, SettingsAddress, SizeOf(Settings));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Settings.Layout[KeyboardLayoutNameCapacity - 1] := #0;
  if Settings.SwitchKeys > KeyboardSwitchLast then
    Exit(Failure(ErrorInvalidArgument));
  if not SelectKeyboardLayout(@Settings.Layout[0]) then
    Exit(Failure(ErrorNotFound));
  SetKeyboardSwitchKeys(Settings.SwitchKeys);
  SetKeyRepeat(Settings.RepeatDelay, Settings.RepeatRate);
  Result := 0;
end;

function PerformDescribeKeyboardLayout(Index: QWord; LayoutAddress: QWord): Int64;
var
  Layout: TAbiKeyboardLayout;
begin
  if (Index > High(Integer)) or (KeyboardLayoutName(Integer(Index)) = nil) then
    Exit(Failure(ErrorNotFound));
  FillMemory(@Layout, SizeOf(Layout), 0);
  CopyText(@Layout.Name[0], KeyboardLayoutName(Integer(Index)), KeyboardLayoutNameCapacity);
  CopyText(@Layout.Description[0], KeyboardLayoutDescription(Integer(Index)), KeyboardLayoutDescriptionCapacity);
  Result := -Int64(CopyToUser(LayoutAddress, @Layout, SizeOf(Layout)));
end;

function PerformDescribeKeyCharacter(Code: QWord; Level: QWord): Int64;
var
  KeyLevel: TKeyLevel;
begin
  case Level of
    KeyLevelPlain: KeyLevel := LevelPlain;
    KeyLevelShifted: KeyLevel := LevelShifted;
    KeyLevelAltGr: KeyLevel := LevelAltGr;
    KeyLevelShiftedAltGr: KeyLevel := LevelShiftedAltGr;
  else
    Exit(Failure(ErrorInvalidArgument));
  end;
  { Extended keys (after an E0 prefix) and codes past the table type
    nothing through the layout. }
  if Code > LastLayoutKey then
    Exit(0);
  Result := LayoutCharacter(Byte(Code), KeyLevel);
end;

function PerformLoadKeyboardLayout(Slot: QWord; TableAddress: QWord): Int64;
var
  Table: PAbiKeyboardLayoutTable;
  Error: LongInt;
begin
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(Failure(ErrorNotPermitted));
  if Slot >= MaximumKeyboardLayoutSlots then
    Exit(Failure(ErrorInvalidArgument));
  if TableAddress = 0 then
  begin
    LoadKeyboardLayout(LongWord(Slot), nil);
    Exit(0);
  end;
  { Too large for the stack: a copy on the heap, checked, then taken. }
  Table := PAbiKeyboardLayoutTable(AllocateKernelMemory(SizeOf(TAbiKeyboardLayoutTable)));
  if Table = nil then
    Exit(Failure(ErrorOutOfMemory));
  Error := CopyFromUser(Table, TableAddress, SizeOf(TAbiKeyboardLayoutTable));
  if (Error = ErrorNone) and not KeyboardLayoutTableIsValid(Table^) then
    Error := ErrorInvalidArgument;
  if Error = ErrorNone then
    LoadKeyboardLayout(LongWord(Slot), Table);
  FreeKernelMemory(Table);
  Result := Failure(Error);
end;

end.
