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
  The keyboards' settings on the screen: the layouts, the switching keys
  and the key repeat, asked of the display server and changed there; the
  settings that keep them are Configuration.KeyboardSettings'.

  Keys become characters in the kernel (one set of layout tables for the
  console and the display server, Sys.Keyboard), and changing them is
  root's; the display server, which runs as root, changes them for any
  program at the screen, as it does the mouse's settings. The session
  manager gives the server a user's settings when they log in and the
  system's when they log off; a program that changes them for the user
  (keyboard --remember, the Control Panel) keeps them in the user's
  settings.

  The messages carry the settings as text, "LAYOUT;LAYOUTS;SWITCH-KEYS"
  ("de;de,us;alt-shift"; a text of the layout alone means it alone), the
  repeat in Code and Value.

  The calls that talk to the server wait for its answer (other events
  are kept, Windowing.Connection); the program must be connected.
}
unit Windowing.KeyboardSettings;

{$mode objfpc}
{$H+}

interface

uses
  Sys.Keyboard,
  Windowing.Protocol;

{ What the server (the kernel) has now; False if it did not answer. }
function AskKeyboardSettings(out Settings: TKeyboardSettings): Boolean;
{ Gives the server new settings; Applied is what it has then (the old
  layout if there is no such one). }
function ChangeKeyboardSettings(const Settings: TKeyboardSettings; out Applied: TKeyboardSettings): Boolean;
{ The settings as a message's text and repeat, and back. }
procedure PutKeyboardSettings(var Message: TWindowMessage; const Settings: TKeyboardSettings);
function KeyboardSettingsOfMessage(const Message: TWindowMessage): TKeyboardSettings;

implementation

uses
  SysUtils,
  Windowing.Connection,
  Configuration.KeyboardSettings;

const
  ReplyTimeout = 5000;

procedure PutKeyboardSettings(var Message: TWindowMessage; const Settings: TKeyboardSettings);
begin
  SetMessageText(Message, Settings.Layout + ';' + JoinLayoutNames(SwitchListOf(Settings)) + ';' +
    SwitchKeysName(Settings.SwitchKeys));
  Message.Code := Settings.RepeatDelay;
  Message.Value := LongInt(Settings.RepeatRate);
end;

function KeyboardSettingsOfMessage(const Message: TWindowMessage): TKeyboardSettings;
var
  Parts: TStringArray;
  SwitchKeys: LongWord;
begin
  Parts := MessageText(Message).Split([';']);
  if Length(Parts) = 0 then
    Result := NewKeyboardSettings(DefaultKeyboardLayout)
  else
    Result := NewKeyboardSettings(Trim(Parts[0]));
  if Length(Parts) > 1 then
  begin
    Result.Layouts := SplitLayoutNames(Parts[1]);
    Result.Layouts := SwitchListOf(Result);
  end;
  if (Length(Parts) > 2) and ParseSwitchKeys(Parts[2], SwitchKeys) then
    Result.SwitchKeys := SwitchKeys;
  Result.RepeatDelay := Message.Code;
  Result.RepeatRate := LongWord(Message.Value);
end;

function AskKeyboardSettings(out Settings: TKeyboardSettings): Boolean;
var
  Request: TWindowMessage;
  Reply: TWindowMessage;
begin
  Settings := DefaultKeyboardSettings;
  Request := NewMessage(RequestGetKeyboardSettings, 0);
  SendRequest(Request, -1);
  Result := WaitForEvent(EventKeyboardSettings, ReplyTimeout, Reply);
  if Result then
    Settings := KeyboardSettingsOfMessage(Reply);
end;

function ChangeKeyboardSettings(const Settings: TKeyboardSettings; out Applied: TKeyboardSettings): Boolean;
var
  Request: TWindowMessage;
  Reply: TWindowMessage;
begin
  Applied := Settings;
  Request := NewMessage(RequestSetKeyboardSettings, 0);
  PutKeyboardSettings(Request, Settings);
  SendRequest(Request, -1);
  Result := WaitForEvent(EventKeyboardSettings, ReplyTimeout, Reply);
  if Result then
    Applied := KeyboardSettingsOfMessage(Reply);
end;

end.
