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
  System calls for a laptop's platform (Power.Platform): its state
  (CallGetPlatformState, anyone), the backlight's level
  (CallSetBacklight, anyone, as the brightness keys), and its controls
  (CallSetPlatformControl: the charge limit, the fans, the lid's
  action; root only). Nothing here runs AML or waits on the embedded
  controller but the controls, which are root's and rare.
}
unit Processes.PlatformCalls;

{$mode objfpc}

interface

function PerformGetPlatformState(InformationAddress: QWord): Int64;
function PerformSetBacklight(Level: QWord): Int64;
function PerformSetPlatformControl(Control, Value: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Io.Backlight,
  Power.Platform,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess;

function PerformGetPlatformState(InformationAddress: QWord): Int64;
var
  State: TAbiPlatformState;
begin
  GetPlatformState(State);
  Result := -Int64(CopyToUser(InformationAddress, @State, SizeOf(State)));
end;

function PerformSetBacklight(Level: QWord): Int64;
begin
  if Level > BacklightLevelScale then
    Exit(-Int64(ErrorInvalidArgument));
  if not SetBacklightLevel(LongWord(Level)) then
    Exit(-Int64(ErrorNotFound));
  Result := 0;
end;

function PerformSetPlatformControl(Control, Value: QWord): Int64;
begin
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(-Int64(ErrorNotPermitted));
  if Control > High(LongWord) then
    Exit(-Int64(ErrorInvalidArgument));
  Result := -Int64(SetPlatformControl(LongWord(Control), Value));
end;

end.
