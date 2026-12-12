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
  A window's user activation state (HTML Standard "Tracking user
  activation"): its last activation timestamp and last history-action
  activation timestamp, kept as GetTickCount64 milliseconds with two
  stand-ins for the standard's infinities: ActivationNever (positive
  infinity: the window was never activated) and ActivationConsumed
  (negative infinity: activated once, the activation since used up).

  - Sticky activation: activated at some point (not never).
  - Transient activation: activated less than the transient activation
    duration ago and not consumed since. Firefox and Chromium both use
    five seconds; TransientActivationMilliseconds may be changed (tests).
  - History-action activation: activated since the last history action
    that used it up.

  Web.Script.UserActivation walks the frame tree for the activation
  notification and consumption steps.
}
unit Web.UserActivation;

{$mode objfpc}
{$H+}

interface

const
  ActivationNever = High(Int64);
  ActivationConsumed = Low(Int64);

var
  TransientActivationMilliseconds: Int64 = 5000;

type
  TUserActivationState = record
    LastActivation: Int64;
    LastHistoryActionActivation: Int64;
  end;

{ A new window's state: never activated. }
procedure ResetUserActivation(out State: TUserActivationState);
{ The current time on the activation clock. }
function ActivationClock: Int64;
function HasStickyActivation(constref State: TUserActivationState): Boolean;
function HasTransientActivation(constref State: TUserActivationState): Boolean;
function HasHistoryActionActivation(constref State: TUserActivationState): Boolean;
{ The activation notification steps' part for one window: activated now. }
procedure ActivateWindowState(var State: TUserActivationState);
{ Consumption's part for one window (a window never activated stays so). }
procedure ConsumeWindowActivation(var State: TUserActivationState);
procedure ConsumeWindowHistoryActionActivation(var State: TUserActivationState);

implementation

uses
  SysUtils;

procedure ResetUserActivation(out State: TUserActivationState);
begin
  State.LastActivation := ActivationNever;
  State.LastHistoryActionActivation := ActivationNever;
end;

function ActivationClock: Int64;
begin
  Result := Int64(GetTickCount64);
end;

function HasStickyActivation(constref State: TUserActivationState): Boolean;
begin
  Result := State.LastActivation <> ActivationNever;
end;

function HasTransientActivation(constref State: TUserActivationState): Boolean;
var
  Now: Int64;
begin
  if (State.LastActivation = ActivationNever) or (State.LastActivation = ActivationConsumed) then
    Exit(False);
  Now := ActivationClock;
  Result := (Now >= State.LastActivation) and (Now - State.LastActivation < TransientActivationMilliseconds);
end;

function HasHistoryActionActivation(constref State: TUserActivationState): Boolean;
begin
  Result := State.LastHistoryActionActivation <> State.LastActivation;
end;

procedure ActivateWindowState(var State: TUserActivationState);
begin
  State.LastActivation := ActivationClock;
end;

procedure ConsumeWindowActivation(var State: TUserActivationState);
begin
  if State.LastActivation <> ActivationNever then
    State.LastActivation := ActivationConsumed;
end;

procedure ConsumeWindowHistoryActionActivation(var State: TUserActivationState);
begin
  State.LastHistoryActionActivation := State.LastActivation;
end;

end.
