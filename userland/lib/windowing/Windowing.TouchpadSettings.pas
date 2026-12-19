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
  The touchpad's settings (Windowing.TouchpadOptions lists them): asking
  the display server for them, changing them there, and keeping them in
  the settings (libconfiguration), as the mouse's are
  (Windowing.MouseSettings): the user's group Touchpad over the
  system's over the defaults; the session manager hands the server a
  user's when they log in.

  The calls that talk to the server wait for its answer (other events
  are kept, Windowing.Connection); the program must be connected.
}
unit Windowing.TouchpadSettings;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Settings,
  Windowing.TouchpadOptions;

type
  { What the server says besides the settings. }
  TTouchpadState = record
    Touchpads: LongInt;
    ExternalPointers: LongInt;
  end;

{ What the server has now; False if it did not answer. }
function AskTouchpadSettings(out Settings: TTouchpadSettings; out State: TTouchpadState): Boolean;
{ Gives the server new settings; Applied is what it has then. }
function ChangeTouchpadSettings(const Settings: TTouchpadSettings; out Applied: TTouchpadSettings): Boolean;

{ The settings Store holds (each missing or out of range one is the
  default). }
function RememberedTouchpadSettings(Store: TSettings): TTouchpadSettings;
{ Keeps Settings in one of Store's scopes (flushed by the caller). }
procedure RememberTouchpadSettings(Store: TSettings; const Settings: TTouchpadSettings;
  Scope: TSettingsScopeKind = ScopeUser);

implementation

uses
  Windowing.Protocol,
  Windowing.Connection;

const
  ReplyTimeout = 5000;

function AskTouchpadSettings(out Settings: TTouchpadSettings; out State: TTouchpadState): Boolean;
var
  Request: TWindowMessage;
  Reply: TWindowMessage;
begin
  Settings := DefaultTouchpadSettings;
  State.Touchpads := 0;
  State.ExternalPointers := 0;
  Request := NewMessage(RequestGetTouchpadSettings, 0);
  SendRequest(Request, -1);
  Result := WaitForEvent(EventTouchpadSettings, ReplyTimeout, Reply);
  if not Result then
    Exit;
  Settings := UnpackTouchpadSettings(@Reply.Text[0]);
  State.Touchpads := Reply.Value;
  State.ExternalPointers := LongInt(Reply.Code);
end;

function ChangeTouchpadSettings(const Settings: TTouchpadSettings; out Applied: TTouchpadSettings): Boolean;
var
  Request: TWindowMessage;
  Reply: TWindowMessage;
begin
  Applied := Settings;
  Request := NewMessage(RequestSetTouchpadSettings, 0);
  PackTouchpadSettings(Settings, @Request.Text[0]);
  SendRequest(Request, -1);
  Result := WaitForEvent(EventTouchpadSettings, ReplyTimeout, Reply);
  if Result then
    Applied := UnpackTouchpadSettings(@Reply.Text[0]);
end;

function RememberedTouchpadSettings(Store: TSettings): TTouchpadSettings;
var
  Setting: TTouchpadSetting;
  Value: Int64;
begin
  Result := DefaultTouchpadSettings;
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
  begin
    Value := Store.ReadInteger(TouchpadSettingPath(Setting), TouchpadSettingInfos[Setting].Default);
    if (Value >= TouchpadSettingInfos[Setting].Minimum) and (Value <= TouchpadSettingInfos[Setting].Maximum) then
      Result[Setting] := LongInt(Value);
  end;
end;

procedure RememberTouchpadSettings(Store: TSettings; const Settings: TTouchpadSettings; Scope: TSettingsScopeKind);
var
  Setting: TTouchpadSetting;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    Store.WriteInteger(TouchpadSettingPath(Setting), ClampTouchpadSetting(Setting, Settings[Setting]), Scope);
end;

end.
