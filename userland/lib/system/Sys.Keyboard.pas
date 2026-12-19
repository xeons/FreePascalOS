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
  The keyboards' layouts and key repeat, which the kernel keeps for every
  keyboard (keys become characters there, for the console and the
  display server alike: one set of layout tables for the whole system).

  The layouts are files (Sys.KeyboardLayoutFiles); the kernel holds the
  ones a user switches between in its slots, and one of them is active.
  SetKeyboardSettings reads the files of the layouts named, loads them
  into the slots in that order and makes Layout the active one; the
  switching keys (Alt+Shift, Ctrl+Shift or Super+Space) then move to the
  next one.

  Anyone may read them; changing them is root's. On the screen they are
  the user's (the display server changes them for whoever sits there,
  Windowing.KeyboardSettings), and the system's are given to the kernel
  at start by the system settings service (Configuration.KeyboardSettings
  names the settings).
}
unit Sys.Keyboard;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

type
  TKeyboardSettings = record
    { The active layout's name ("us"); at most KeyboardLayoutNameCapacity - 1
      characters reach the kernel. }
    Layout: string;
    { The layouts to switch between, in order (Layout among them; at most
      MaximumKeyboardLayoutSlots). Empty: Layout alone. }
    Layouts: array of string;
    { KeyboardSwitch*: what moves to the next of Layouts. }
    SwitchKeys: LongWord;
    { Milliseconds before a held key repeats. }
    RepeatDelay: LongWord;
    { Repeats a second. }
    RepeatRate: LongWord;
  end;

  TKeyboardLayoutDescription = record
    Name: string;
    Description: string;
  end;

{ What the kernel has now (Layouts: what its slots hold). }
function GetKeyboardSettings(out Settings: TKeyboardSettings): LongInt;
{ New settings (root only): reads each of Layouts' files and loads them,
  then makes Layout active. ErrorNotFound when Layout's file cannot be
  read (a layout of Layouts that cannot is left out); the repeat is kept
  within its range. Problem says what went wrong, or was left out. }
function SetKeyboardSettings(const Settings: TKeyboardSettings): LongInt;
function SetKeyboardSettings(const Settings: TKeyboardSettings; out Problem: string): LongInt;
{ The layout in the kernel's slot Index (from 0); False past the last
  loaded one. }
function DescribeKeyboardLayout(Index: Integer; out Layout: TKeyboardLayoutDescription): Boolean;
function KeyboardLayoutCount: Integer;
{ The character key Code (scan code set 1) types at Level (KeyLevelPlain,
  KeyLevelShifted, KeyLevelAltGr, KeyLevelShiftedAltGr) in the layout
  the keyboards have now: its code point, with KeyDeadFlag for a dead
  key; 0 for none. }
function KeyCharacter(Code: LongWord; Level: LongWord): LongWord;
{ Settings with Layout as its only layout, Alt+Shift to switch, the
  repeat at the kernel's defaults. }
function NewKeyboardSettings(const Layout: string): TKeyboardSettings;
{ Settings.Layouts as it is used: no repeats, Layout among them, at most
  MaximumKeyboardLayoutSlots. }
function SwitchListOf(const Settings: TKeyboardSettings): TStringArray;
{ "us,de": the switch list as text, and back (empty names left out). }
function JoinLayoutNames(const Names: array of string): string;
function SplitLayoutNames(const Text: string): TStringArray;
{ alt-shift, ctrl-shift, super-space, none. }
function SwitchKeysName(Keys: LongWord): string;
function ParseSwitchKeys(const Text: string; out Keys: LongWord): Boolean;

const
  DefaultKeyboardLayout = 'us';
  DefaultKeyRepeatDelay = 500;
  DefaultKeyRepeatRate = 11;
  DefaultSwitchKeys = KeyboardSwitchAltShift;

implementation

uses
  Sys.Kernel,
  Sys.Errors,
  Sys.KeyboardLayoutFiles;

const
  SwitchKeyNames: array[KeyboardSwitchNone..KeyboardSwitchLast] of string = (
    'none', 'alt-shift', 'ctrl-shift', 'super-space');

{ The text the kernel wrote into a fixed field: up to its terminating
  zero, and at most one character short of the field. }
function FieldText(const Field: array of Char): string;
var
  Count: Integer;
begin
  Count := 0;
  while (Count < High(Field)) and (Field[Count] <> #0) do
    Inc(Count);
  SetString(Result, PChar(@Field[0]), Count);
end;

function SwitchKeysName(Keys: LongWord): string;
begin
  if Keys > KeyboardSwitchLast then
    Exit('none');
  Result := SwitchKeyNames[Keys];
end;

function ParseSwitchKeys(const Text: string; out Keys: LongWord): Boolean;
var
  Index: LongWord;
begin
  Keys := KeyboardSwitchNone;
  for Index := KeyboardSwitchNone to KeyboardSwitchLast do
    if SwitchKeyNames[Index] = LowerCase(Trim(Text)) then
    begin
      Keys := Index;
      Exit(True);
    end;
  Result := False;
end;

function JoinLayoutNames(const Names: array of string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Names) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + Names[Index];
  end;
end;

function SplitLayoutNames(const Text: string): TStringArray;
var
  Parts: TStringArray;
  Index: Integer;
  Name: string;
begin
  Result := nil;
  Parts := Text.Split([',', ' ']);
  for Index := 0 to High(Parts) do
  begin
    Name := Trim(Parts[Index]);
    if Name = '' then
      Continue;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Name;
  end;
end;

function SwitchListOf(const Settings: TKeyboardSettings): TStringArray;

  function Holds(const Names: TStringArray; const Name: string): Boolean;
  var
    Index: Integer;
  begin
    for Index := 0 to High(Names) do
      if Names[Index] = Name then
        Exit(True);
    Result := False;
  end;

  procedure Add(var Names: TStringArray; const Name: string);
  begin
    if (Name = '') or Holds(Names, Name) or (Length(Names) >= MaximumKeyboardLayoutSlots) then
      Exit;
    SetLength(Names, Length(Names) + 1);
    Names[High(Names)] := Name;
  end;

var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to High(Settings.Layouts) do
    Add(Result, Settings.Layouts[Index]);
  if not Holds(Result, Settings.Layout) then
  begin
    if Length(Result) >= MaximumKeyboardLayoutSlots then
      SetLength(Result, MaximumKeyboardLayoutSlots - 1);
    Insert(Settings.Layout, Result, 0);
  end;
end;

function GetKeyboardSettings(out Settings: TKeyboardSettings): LongInt;
var
  Kernel: TAbiKeyboardSettings;
  Index: Integer;
  Layout: TKeyboardLayoutDescription;
begin
  Settings := NewKeyboardSettings(DefaultKeyboardLayout);
  Result := ErrorCodeOf(KernelGetKeyboardSettings(Kernel));
  if Result <> ErrorNone then
    Exit;
  Settings.Layout := FieldText(Kernel.Layout);
  Settings.RepeatDelay := Kernel.RepeatDelay;
  Settings.RepeatRate := Kernel.RepeatRate;
  Settings.SwitchKeys := Kernel.SwitchKeys;
  Settings.Layouts := nil;
  Index := 0;
  while DescribeKeyboardLayout(Index, Layout) do
  begin
    SetLength(Settings.Layouts, Index + 1);
    Settings.Layouts[Index] := Layout.Name;
    Inc(Index);
  end;
end;

function SetKeyboardSettings(const Settings: TKeyboardSettings): LongInt;
var
  Problem: string;
begin
  Result := SetKeyboardSettings(Settings, Problem);
end;

function SetKeyboardSettings(const Settings: TKeyboardSettings; out Problem: string): LongInt;
var
  Kernel: TAbiKeyboardSettings;
  Names: TStringArray;
  Index: Integer;
  Slot: LongWord;
  Table: TAbiKeyboardLayoutTable;
  TableProblem: string;
  ActiveRead: Boolean;
  FirstLoaded: string;
begin
  Result := ErrorNone;
  Problem := '';
  FirstLoaded := '';
  Names := SwitchListOf(Settings);
  Slot := 0;
  ActiveRead := False;
  for Index := 0 to High(Names) do
  begin
    if not ReadKeyboardLayoutTable(Names[Index], Table, TableProblem) then
    begin
      Problem := TableProblem;
      Continue;
    end;
    if TableProblem <> '' then
      Problem := Names[Index] + ': ' + TableProblem;
    Result := LoadKeyboardLayoutSlot(Slot, Table);
    if Result <> ErrorNone then
      Exit;
    if Names[Index] = Settings.Layout then
      ActiveRead := True;
    if FirstLoaded = '' then
      FirstLoaded := Names[Index];
    Inc(Slot);
  end;
  if not ActiveRead then
  begin
    if Problem = '' then
      Problem := 'no layout named ' + Settings.Layout;
    { Whatever loaded stays; the active layout is the kernel's choice. }
    if Slot = 0 then
      Exit(ErrorNotFound);
  end;
  while Slot < MaximumKeyboardLayoutSlots do
  begin
    EmptyKeyboardLayoutSlot(Slot);
    Inc(Slot);
  end;
  Kernel := Default(TAbiKeyboardSettings);
  if ActiveRead then
    StrPLCopy(@Kernel.Layout[0], Settings.Layout, KeyboardLayoutNameCapacity - 1)
  else
    StrPLCopy(@Kernel.Layout[0], FirstLoaded, KeyboardLayoutNameCapacity - 1);
  Kernel.RepeatDelay := Settings.RepeatDelay;
  Kernel.RepeatRate := Settings.RepeatRate;
  Kernel.SwitchKeys := Settings.SwitchKeys;
  if Kernel.SwitchKeys > KeyboardSwitchLast then
    Kernel.SwitchKeys := DefaultSwitchKeys;
  Result := ErrorCodeOf(KernelSetKeyboardSettings(Kernel));
  if (Result = ErrorNone) and not ActiveRead then
    Result := ErrorNotFound;
end;

function DescribeKeyboardLayout(Index: Integer; out Layout: TKeyboardLayoutDescription): Boolean;
var
  Kernel: TAbiKeyboardLayout;
begin
  Layout := Default(TKeyboardLayoutDescription);
  if Index < 0 then
    Exit(False);
  Result := KernelDescribeKeyboardLayout(QWord(Index), Kernel) >= 0;
  if not Result then
    Exit;
  Layout.Name := FieldText(Kernel.Name);
  Layout.Description := FieldText(Kernel.Description);
end;

function KeyboardLayoutCount: Integer;
var
  Layout: TKeyboardLayoutDescription;
begin
  Result := 0;
  while DescribeKeyboardLayout(Result, Layout) do
    Inc(Result);
end;

function KeyCharacter(Code: LongWord; Level: LongWord): LongWord;
var
  Answer: Int64;
begin
  Answer := KernelDescribeKeyCharacter(Code, Level);
  if Answer < 0 then
    Exit(0);
  Result := LongWord(Answer);
end;

function NewKeyboardSettings(const Layout: string): TKeyboardSettings;
begin
  Result := Default(TKeyboardSettings);
  Result.Layout := Copy(Layout, 1, KeyboardLayoutNameCapacity - 1);
  SetLength(Result.Layouts, 1);
  Result.Layouts[0] := Result.Layout;
  Result.SwitchKeys := DefaultSwitchKeys;
  Result.RepeatDelay := DefaultKeyRepeatDelay;
  Result.RepeatRate := DefaultKeyRepeatRate;
end;

end.
