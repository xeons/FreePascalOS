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
  keyboard - the keyboards' layouts: list them, show, change and try them

  keyboard                       what the keyboards have now
  keyboard list                  every layout: "de German"
  keyboard set LAYOUT[,LAYOUT...] [--switch KEYS] [--delay MS] [--rate N]
                                 [--remember | --system]
  keyboard key CODE              what a key types in the layout there is now
  keyboard test                  shows each character of lines typed
  keyboard check FILE...         reads layout files and says what is wrong

  set: the first layout is typed with; the switching keys (KEYS:
  alt-shift, the default, ctrl-shift, super-space or none) go on to the
  next of them. --remember keeps them in the user's settings (the
  session manager gives them at login), --system in the system's (the
  console's and the login window's; root only).

  What there is now prints as

    layout de, layouts de,us, switch alt-shift, repeat delay 500, rate 11

  With a display server running, changes go through it (it changes the
  kernel's tables for whoever sits at the screen); otherwise only root
  may change them. Layout files are in /lib/keyboard/layouts
  (docs/architecture/keyboard-layouts.md describes their format).
}
program KeyboardCommand;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Streams,
  Sys.Keyboard,
  Sys.KeyboardLayoutFormat,
  Sys.KeyboardLayoutFiles,
  Util.CommandLine,
  Util.Messages,
  Util.Numbers,
  Windowing.Connection,
  Windowing.KeyboardSettings,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.KeyboardSettings;

const
  Usage = 'Usage: keyboard [list | set LAYOUT[,LAYOUT...] | key CODE | test | check FILE...]'#10 +
    'Show the keyboards'' layouts, or change and try them:'#10 +
    '  list                every layout there is'#10 +
    '  set LAYOUTS         type with the first, switch to the others'#10 +
    '  key CODE            what the key with that scan code types'#10 +
    '  test                show each character of the lines typed'#10 +
    '  check FILE...       read layout files and say what is wrong'#10 +
    'Options for set:'#10 +
    '  -k, --switch KEYS   alt-shift, ctrl-shift, super-space or none'#10 +
    '  -d, --delay MS      250 to 1000 milliseconds before a key repeats'#10 +
    '  -s, --rate N        2 to 30 repeats a second'#10 +
    '  -r, --remember      keep them in the user''s settings'#10 +
    '  -S, --system        keep them in the system''s settings'#10;
  OptionSwitch = 1;
  OptionDelay = 2;
  OptionRate = 3;
  OptionRemember = 4;
  OptionSystem = 5;

var
  CommandLine: TCommandLine;
  SwitchKeysText: string;
  Delay: Int64 = -1;
  Rate: Int64 = -1;
  Remember: Boolean = False;
  KeepForSystem: Boolean = False;
  ThroughServer: Boolean = False;

function SettingsText(const Settings: TKeyboardSettings): string;
begin
  Result := Format('layout %s, layouts %s, switch %s, repeat delay %u, rate %u', [Settings.Layout,
    JoinLayoutNames(SwitchListOf(Settings)), SwitchKeysName(Settings.SwitchKeys), Settings.RepeatDelay,
    Settings.RepeatRate]);
end;

function NumberIn(const Text: string; Lowest, Highest: Int64; const What: string): Int64;
begin
  if not ParseDecimal(Text, Result) or (Result < Lowest) or (Result > Highest) then
    FailWithUsageHint(Format('the %s must be a number from %d to %d', [What, Lowest, Highest]));
end;

{ Through the display server when one runs (it applies the settings
  live), else straight from the settings: keyboard runs in text mode too,
  so it does not wait for a server that may never start. }
function CurrentSettings: TKeyboardSettings;
begin
  ThroughServer := ConnectToDisplay(False) = ErrorNone;
  if ThroughServer then
  begin
    if not AskKeyboardSettings(Result) then
      Fail(1, 'the display server did not say its keyboard settings');
  end
  else
    GetKeyboardSettings(Result);
end;

procedure ShowSettings;
begin
  PrintStringLine(SettingsText(CurrentSettings));
end;

procedure ListLayouts;
var
  Listings: TKeyboardLayoutListings;
  Index: Integer;
begin
  Listings := ListKeyboardLayoutFiles;
  for Index := 0 to High(Listings) do
    PrintStringLine(Listings[Index].Name + ' ' + Listings[Index].Description);
end;

procedure KeepSettings(const Settings: TKeyboardSettings);
var
  Store: TSettings;
  Scope: TSettingsScopeKind;
  Error: LongInt;
begin
  if KeepForSystem then
  begin
    Store := OpenSystemSettings;
    Scope := ScopeSystem;
  end
  else
  begin
    Store := OpenSettings;
    Scope := ScopeUser;
    if not Store.HasScope(ScopeUser) then
      Fail(1, 'there are no user settings to keep them in (HOME is not set)');
  end;
  RememberKeyboardSettings(Store, Settings, Scope);
  Error := Store.Flush;
  if Error <> ErrorNone then
    FailWithError(1, Error, Store.Scopes[Scope].Storage.Location);
  Store.Free;
end;

procedure SetLayouts(const LayoutText: string);
var
  Settings: TKeyboardSettings;
  Applied: TKeyboardSettings;
  Names: TStringArray;
  Index: Integer;
  SwitchKeys: LongWord;
  Problem: string;
  Error: LongInt;
begin
  Names := SplitLayoutNames(LayoutText);
  if Length(Names) = 0 then
    FailWithUsageHint('which layouts? (keyboard list lists them)');
  if Length(Names) > MaximumKeyboardLayoutSlots then
    Fail(1, Format('at most %d layouts can be switched between', [MaximumKeyboardLayoutSlots]));
  for Index := 0 to High(Names) do
    if not IsKnownLayout(Names[Index]) then
      Fail(1, Format('there is no keyboard layout ''%s'' (keyboard list lists them)', [Names[Index]]));
  Settings := CurrentSettings;
  Settings.Layout := Names[0];
  Settings.Layouts := Names;
  if SwitchKeysText <> '' then
  begin
    if not ParseSwitchKeys(SwitchKeysText, SwitchKeys) then
      FailWithUsageHint('the switching keys are alt-shift, ctrl-shift, super-space or none');
    Settings.SwitchKeys := SwitchKeys;
  end;
  if Delay >= 0 then
    Settings.RepeatDelay := LongWord(Delay);
  if Rate >= 0 then
    Settings.RepeatRate := LongWord(Rate);
  if ThroughServer then
  begin
    if not ChangeKeyboardSettings(Settings, Applied) then
      Fail(1, 'the display server did not change its keyboard settings');
  end
  else
  begin
    Error := SetKeyboardSettings(Settings, Problem);
    if Error <> ErrorNone then
      FailWithError(1, Error, 'cannot change the keyboard settings');
    if Problem <> '' then
      Report(Problem);
    GetKeyboardSettings(Applied);
  end;
  if Remember or KeepForSystem then
    KeepSettings(Applied);
  PrintStringLine(SettingsText(Applied));
end;

function KeyLevelText(Code, Level: LongWord): string;
begin
  Result := LevelText(KeyCharacter(Code, Level));
end;

procedure DescribeKey(const CodeText: string);
var
  Code: LongWord;
begin
  Code := LongWord(NumberIn(CodeText, 0, KeyCodeExtended - 1, 'key code'));
  PrintStringLine(Format('key %u (%s) plain %s shifted %s altgr %s shifted-altgr %s', [Code, KeyNameOfCode(Code),
    KeyLevelText(Code, KeyLevelPlain), KeyLevelText(Code, KeyLevelShifted), KeyLevelText(Code, KeyLevelAltGr),
    KeyLevelText(Code, KeyLevelShiftedAltGr)]));
end;

{ How many bytes the UTF-8 character at Line[Position] takes (1 for a
  byte that starts none). }
function CharacterBytes(const Line: string; Position: Integer): Integer;
var
  Lead: Byte;
begin
  Lead := Ord(Line[Position]);
  if (Lead and $E0) = $C0 then
    Result := 2
  else if (Lead and $F0) = $E0 then
    Result := 3
  else if (Lead and $F8) = $F0 then
    Result := 4
  else
    Result := 1;
  if Position + Result - 1 > Length(Line) then
    Result := 1;
end;

{ Each line typed, character by character ("é U+00E9"), until the end
  of the input or an empty line. }
procedure TestTyping;
var
  Line: string;
  Position: Integer;
  Bytes: Integer;
  CodePoint: LongWord;
  Parts: string;
begin
  PrintStringLine('Type a line (an empty line ends):');
  FlushStream(StandardOutput);
  while not EOF(Input) do
  begin
    ReadLn(Line);
    if Line = '' then
      Break;
    Parts := '';
    Position := 1;
    while Position <= Length(Line) do
    begin
      Bytes := CharacterBytes(Line, Position);
      if not SingleCodePointOf(Copy(Line, Position, Bytes), CodePoint) then
        CodePoint := Ord(Line[Position]);
      if Parts <> '' then
        Parts := Parts + ' ';
      Parts := Parts + Copy(Line, Position, Bytes) + ' ' + Format('U+%.4X', [CodePoint]);
      Inc(Position, Bytes);
    end;
    PrintStringLine('typed ' + Parts);
    FlushStream(StandardOutput);
  end;
end;

procedure CheckFiles;
var
  Index: Integer;
  Name: string;
  Description: string;
  Problem: string;
  Failed: Boolean;
begin
  if CommandLine.OperandCount < 2 then
    FailWithUsageHint('which files?');
  Failed := False;
  for Index := 1 to CommandLine.OperandCount - 1 do
    if not CheckKeyboardLayoutFile(CommandLine.Operands[Index], Name, Description, Problem) then
    begin
      Report(CommandLine.Operands[Index] + ': ' + Problem);
      Failed := True;
    end
    else if Problem <> '' then
      PrintStringLine(CommandLine.Operands[Index] + ': ' + Name + ' ' + Description + ' (' + Problem + ')')
    else
      PrintStringLine(CommandLine.Operands[Index] + ': ' + Name + ' ' + Description);
  if Failed then
    Halt(1);
end;

var
  Code: Integer;
  OptionValue: string;
  Verb: string;
begin
  CommandLine := TCommandLine.Create([CommandOption('k', 'switch', True, OptionSwitch),
    CommandOption('d', 'delay', True, OptionDelay),
    CommandOption('s', 'rate', True, OptionRate),
    CommandOption('r', 'remember', False, OptionRemember),
    CommandOption('S', 'system', False, OptionSystem)], Usage);
  while CommandLine.NextOption(Code, OptionValue) do
    case Code of
      OptionSwitch:
        SwitchKeysText := OptionValue;
      OptionDelay:
        Delay := NumberIn(OptionValue, MinimumKeyRepeatDelay, MaximumKeyRepeatDelay, 'delay');
      OptionRate:
        Rate := NumberIn(OptionValue, MinimumKeyRepeatRate, MaximumKeyRepeatRate, 'rate');
      OptionRemember:
        Remember := True;
      OptionSystem:
        KeepForSystem := True;
    end;
  if CommandLine.OperandCount = 0 then
    Verb := 'show'
  else
    Verb := CommandLine.Operands[0];
  if (Verb <> 'set') and (Verb <> 'check') and (CommandLine.OperandCount > 2) then
    FailWithUsageHint(Format('extra operand ''%s''', [CommandLine.Operands[2]]));
  if Verb = 'show' then
    ShowSettings
  else if Verb = 'list' then
    ListLayouts
  else if Verb = 'set' then
  begin
    if CommandLine.OperandCount <> 2 then
      FailWithUsageHint('keyboard set LAYOUT[,LAYOUT...]');
    SetLayouts(CommandLine.Operands[1]);
  end
  else if Verb = 'key' then
  begin
    if CommandLine.OperandCount <> 2 then
      FailWithUsageHint('keyboard key CODE');
    DescribeKey(CommandLine.Operands[1]);
  end
  else if Verb = 'test' then
    TestTyping
  else if Verb = 'check' then
    CheckFiles
  else
    FailWithUsageHint(Format('unknown command ''%s''', [Verb]));
  FlushStream(StandardOutput);
  if ThroughServer then
    DisconnectFromDisplay;
end.
