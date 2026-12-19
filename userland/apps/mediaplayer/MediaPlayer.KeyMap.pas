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
  Which key does what in the Media Player: a key (its code and the
  modifiers held) for each command, the defaults those of the classic
  players (Space plays and pauses, the arrows jump and change the
  volume, Alt+1/2/3 zoom, Ctrl+G goes to a time, Enter is full screen,
  the full stop steps a frame), changed on the options' Keys page. A
  keyboard's media keys (Play/Pause, Stop, Previous Track, Next Track)
  always do what they say, whatever the bindings.

  Keys are named as menus show them ("Ctrl+Left", "Alt+1", "Space"),
  and the changed ones are kept in the settings as NAME=KEY lines
  (MediaPlayer/Keys). Plain logic, checked on the host (make apps-test).
}
unit MediaPlayer.KeyMap;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  MediaPlayer.Commands;

type
  TKeyBinding = record
    Code: LongWord;
    Modifiers: LongWord;
  end;

  TKeyMap = class
  private
    FKeys: array[TPlayerCommand] of TKeyBinding;
  public
    constructor Create;
    procedure ResetToDefaults;
    { The command Code with Modifiers runs; CommandNone if none. }
    function CommandFor(Code, Modifiers: LongWord): TPlayerCommand;
    { Command's key from now on (0: none); another command with the same
      key loses it. }
    procedure Bind(Command: TPlayerCommand; Code, Modifiers: LongWord);
    function KeyOf(Command: TPlayerCommand): TKeyBinding;
    { "Ctrl+G", or empty without a key. }
    function KeyText(Command: TPlayerCommand): string;
    { The keys that differ from the defaults, as NAME=KEY lines. }
    function Changes: TStringArray;
    { Applies NAME=KEY lines (unknown names and keys are passed over;
      an empty key takes the key away). }
    procedure ApplyChanges(const Lines: TStringArray);
  end;

{ A key's name with its modifiers ("Ctrl+Shift+Right"); empty for no
  key. }
function KeyName(Code, Modifiers: LongWord): string;
{ The key of a name as KeyName gives it (letters in either case); False
  if it names none. }
function ParseKeyName(const Text: string; out Code, Modifiers: LongWord): Boolean;
function DefaultKey(Command: TPlayerCommand): TKeyBinding;

implementation

uses
  Abi.SystemCalls,
  Controls.Keys;

type
  TKeyNameEntry = record
    Code: LongWord;
    Name: string;
  end;

const
  KeyPeriod = $34;
  KeyComma = $33;
  Key2 = $03;
  Key3 = $04;
  Key4 = $05;
  Key6 = $07;
  Key7 = $08;

  KeyNames: array[0..62] of TKeyNameEntry = (
    (Code: KeySpace; Name: 'Space'), (Code: KeyEnter; Name: 'Enter'), (Code: KeyEscape; Name: 'Esc'),
    (Code: KeyTab; Name: 'Tab'), (Code: KeyBackspace; Name: 'Backspace'),
    (Code: KeyArrowLeft; Name: 'Left'), (Code: KeyArrowRight; Name: 'Right'), (Code: KeyArrowUp; Name: 'Up'),
    (Code: KeyArrowDown; Name: 'Down'), (Code: KeyPageUp; Name: 'PgUp'), (Code: KeyPageDown; Name: 'PgDn'),
    (Code: KeyHome; Name: 'Home'), (Code: KeyEnd; Name: 'End'), (Code: KeyInsert; Name: 'Ins'),
    (Code: KeyDelete; Name: 'Del'), (Code: KeyPeriod; Name: '.'), (Code: KeyComma; Name: ','),
    (Code: KeyMinus; Name: '-'), (Code: KeyEquals; Name: '='), (Code: KeyNumpadPlus; Name: 'Num+'),
    (Code: KeyNumpadMinus; Name: 'Num-'),
    (Code: $02; Name: '1'), (Code: $03; Name: '2'), (Code: $04; Name: '3'), (Code: $05; Name: '4'),
    (Code: $06; Name: '5'), (Code: $07; Name: '6'), (Code: $08; Name: '7'), (Code: $09; Name: '8'),
    (Code: $0A; Name: '9'), (Code: $0B; Name: '0'),
    (Code: KeyA; Name: 'A'), (Code: KeyB; Name: 'B'), (Code: KeyC; Name: 'C'), (Code: KeyD; Name: 'D'),
    (Code: KeyE; Name: 'E'), (Code: KeyF; Name: 'F'), (Code: KeyG; Name: 'G'), (Code: KeyH; Name: 'H'),
    (Code: KeyI; Name: 'I'), (Code: KeyJ; Name: 'J'), (Code: KeyK; Name: 'K'), (Code: KeyL; Name: 'L'),
    (Code: KeyM; Name: 'M'), (Code: KeyN; Name: 'N'), (Code: KeyO; Name: 'O'), (Code: KeyP; Name: 'P'),
    (Code: KeyQ; Name: 'Q'), (Code: KeyR; Name: 'R'), (Code: KeyS; Name: 'S'), (Code: KeyT; Name: 'T'),
    (Code: KeyU; Name: 'U'), (Code: KeyV; Name: 'V'), (Code: KeyW; Name: 'W'), (Code: KeyX; Name: 'X'),
    (Code: KeyY; Name: 'Y'), (Code: KeyZ; Name: 'Z'),
    (Code: KeyF1; Name: 'F1'), (Code: KeyF2; Name: 'F2'), (Code: KeyF3; Name: 'F3'), (Code: KeyF4; Name: 'F4'),
    (Code: KeyF11; Name: 'F11'), (Code: KeyF12; Name: 'F12'));

function Binding(Code, Modifiers: LongWord): TKeyBinding;
begin
  Result.Code := Code;
  Result.Modifiers := Modifiers;
end;

function DefaultKey(Command: TPlayerCommand): TKeyBinding;
begin
  case Command of
    CommandOpenFile: Result := Binding(KeyO, ModifierControl);
    CommandOpenFolder: Result := Binding(KeyD, ModifierControl);
    CommandSavePlaylist: Result := Binding(KeyS, ModifierControl);
    CommandClose: Result := Binding(KeyC, ModifierControl);
    CommandProperties: Result := Binding(KeyF10, ModifierShift);
    CommandExit: Result := Binding(KeyX, ModifierAlt);
    CommandPlayPause: Result := Binding(KeySpace, 0);
    CommandStop: Result := Binding(KeyPeriod, ModifierControl);
    CommandFrameStep: Result := Binding(KeyPeriod, 0);
    CommandPrevious: Result := Binding(KeyPageUp, 0);
    CommandNext: Result := Binding(KeyPageDown, 0);
    CommandSeekBackSmall: Result := Binding(KeyArrowLeft, ModifierShift);
    CommandSeekForwardSmall: Result := Binding(KeyArrowRight, ModifierShift);
    CommandSeekBack: Result := Binding(KeyArrowLeft, 0);
    CommandSeekForward: Result := Binding(KeyArrowRight, 0);
    CommandSeekBackLarge: Result := Binding(KeyArrowLeft, ModifierControl);
    CommandSeekForwardLarge: Result := Binding(KeyArrowRight, ModifierControl);
    CommandGoTo: Result := Binding(KeyG, ModifierControl);
    CommandRateFaster: Result := Binding(KeyArrowUp, ModifierControl);
    CommandRateSlower: Result := Binding(KeyArrowDown, ModifierControl);
    CommandRateNormal: Result := Binding(KeyR, ModifierControl);
    CommandVolumeUp: Result := Binding(KeyArrowUp, 0);
    CommandVolumeDown: Result := Binding(KeyArrowDown, 0);
    CommandMute: Result := Binding(KeyM, ModifierControl);
    CommandFullScreen: Result := Binding(KeyEnter, 0);
    CommandLeaveFullScreen: Result := Binding(KeyEscape, 0);
    CommandZoom50: Result := Binding($02, ModifierAlt);
    CommandZoom100: Result := Binding(Key2, ModifierAlt);
    CommandZoom200: Result := Binding(Key3, ModifierAlt);
    CommandAlwaysOnTop: Result := Binding(KeyT, ModifierControl);
    CommandPlaylist: Result := Binding(Key7, ModifierControl);
    CommandInformation: Result := Binding(Key6, ModifierControl);
    CommandOptions: Result := Binding(KeyO, 0);
    CommandAddFavorite: Result := Binding(KeyB, ModifierControl);
    CommandAbout: Result := Binding(KeyF1, 0);
  else
    Result := Binding(0, 0);
  end;
end;

constructor TKeyMap.Create;
begin
  inherited Create;
  ResetToDefaults;
end;

procedure TKeyMap.ResetToDefaults;
var
  Command: TPlayerCommand;
begin
  for Command := Low(TPlayerCommand) to High(TPlayerCommand) do
    FKeys[Command] := DefaultKey(Command);
end;

function TKeyMap.CommandFor(Code, Modifiers: LongWord): TPlayerCommand;
var
  Command: TPlayerCommand;
begin
  Modifiers := Modifiers and (ModifierShift or ModifierControl or ModifierAlt);
  if Code = 0 then
    Exit(CommandNone);
  for Command := FirstCommand to LastCommand do
    if (FKeys[Command].Code = Code) and (FKeys[Command].Modifiers = Modifiers) then
      Exit(Command);
  case Code of
    KeyCodePlayPause: Result := CommandPlayPause;
    KeyCodeStopMedia: Result := CommandStop;
    KeyCodePreviousTrack: Result := CommandPrevious;
    KeyCodeNextTrack: Result := CommandNext;
  else
    Result := CommandNone;
  end;
end;

procedure TKeyMap.Bind(Command: TPlayerCommand; Code, Modifiers: LongWord);
var
  Other: TPlayerCommand;
begin
  if Command = CommandNone then
    Exit;
  Modifiers := Modifiers and (ModifierShift or ModifierControl or ModifierAlt);
  if Code <> 0 then
    for Other := FirstCommand to LastCommand do
      if (Other <> Command) and (FKeys[Other].Code = Code) and (FKeys[Other].Modifiers = Modifiers) then
        FKeys[Other] := Binding(0, 0);
  if Code = 0 then
    Modifiers := 0;
  FKeys[Command] := Binding(Code, Modifiers);
end;

function TKeyMap.KeyOf(Command: TPlayerCommand): TKeyBinding;
begin
  Result := FKeys[Command];
end;

function TKeyMap.KeyText(Command: TPlayerCommand): string;
begin
  Result := KeyName(FKeys[Command].Code, FKeys[Command].Modifiers);
end;

function TKeyMap.Changes: TStringArray;
var
  Command: TPlayerCommand;
  Default: TKeyBinding;
begin
  Result := nil;
  for Command := FirstCommand to LastCommand do
  begin
    Default := DefaultKey(Command);
    if (Default.Code <> FKeys[Command].Code) or (Default.Modifiers <> FKeys[Command].Modifiers) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := CommandName(Command) + '=' + KeyText(Command);
    end;
  end;
end;

procedure TKeyMap.ApplyChanges(const Lines: TStringArray);
var
  Line: string;
  EqualsAt: Integer;
  Command: TPlayerCommand;
  Code, Modifiers: LongWord;
begin
  for Line in Lines do
  begin
    EqualsAt := Pos('=', Line);
    if EqualsAt = 0 then
      Continue;
    Command := CommandOfName(Trim(Copy(Line, 1, EqualsAt - 1)));
    if Command = CommandNone then
      Continue;
    if Trim(Copy(Line, EqualsAt + 1, MaxInt)) = '' then
      Bind(Command, 0, 0)
    else if ParseKeyName(Copy(Line, EqualsAt + 1, MaxInt), Code, Modifiers) then
      Bind(Command, Code, Modifiers);
  end;
end;

function KeyName(Code, Modifiers: LongWord): string;
var
  Index: Integer;
begin
  Result := '';
  if Code = 0 then
    Exit;
  for Index := Low(KeyNames) to High(KeyNames) do
    if KeyNames[Index].Code = Code then
    begin
      Result := KeyNames[Index].Name;
      Break;
    end;
  if Result = '' then
    Result := 'Key' + IntToHex(Code, 3);
  if (Modifiers and ModifierShift) <> 0 then
    Result := 'Shift+' + Result;
  if (Modifiers and ModifierAlt) <> 0 then
    Result := 'Alt+' + Result;
  if (Modifiers and ModifierControl) <> 0 then
    Result := 'Ctrl+' + Result;
end;

function ParseKeyName(const Text: string; out Code, Modifiers: LongWord): Boolean;
var
  Rest, Part: string;
  Plus, Index: Integer;
begin
  Code := 0;
  Modifiers := 0;
  Result := False;
  Rest := Trim(Text);
  { Modifiers first; the key may itself be "+"-free names only, so the
    last part is the key (Num+ ends with its plus). }
  repeat
    Plus := Pos('+', Rest);
    if (Plus <= 1) or (Plus = Length(Rest)) then
      Break;
    Part := LowerCase(Copy(Rest, 1, Plus - 1));
    if Part = 'ctrl' then
      Modifiers := Modifiers or ModifierControl
    else if Part = 'alt' then
      Modifiers := Modifiers or ModifierAlt
    else if Part = 'shift' then
      Modifiers := Modifiers or ModifierShift
    else
      Break;
    Rest := Copy(Rest, Plus + 1, MaxInt);
  until False;
  for Index := Low(KeyNames) to High(KeyNames) do
    if SameText(KeyNames[Index].Name, Rest) then
    begin
      Code := KeyNames[Index].Code;
      Exit(True);
    end;
end;

end.
