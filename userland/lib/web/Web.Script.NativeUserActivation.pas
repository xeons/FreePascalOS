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
  The natives of platform/31-user-activation.js (navigator.userActivation
  and the platform scripts' activation-gated APIs: fullscreen, the
  pointer lock, the clipboard, storage access) over the window's state
  (Web.Script.UserActivation):

    userActivationState()     1 sticky activation, 2 transient activation
                              (bits); 4 history-action activation
    consumeUserActivation()   True when the window had transient
                              activation, which is now used up across its
                              frame tree; False without (nothing changes)
    audibleAutoplayAllowed()  the environment's autoplay policy: whether
                              media with sound may play before the user
                              activated the window
}
unit Web.Script.NativeUserActivation;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineUserActivationNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions,
  Web.ScriptEnvironment,
  Web.Script.UserActivation;

const
  StateSticky = 1;
  StateTransient = 2;
  StateHistoryAction = 4;

function NativeUserActivationState(Context: TBindingContext): TJsValue;
var
  State: Integer;
begin
  State := 0;
  if WindowHasStickyActivation(Context) then
    State := State or StateSticky;
  if WindowHasTransientActivation(Context) then
    State := State or StateTransient;
  if WindowHasHistoryActionActivation(Context) then
    State := State or StateHistoryAction;
  Result := JsInteger(State);
end;

function NativeConsumeUserActivation(Context: TBindingContext): TJsValue;
begin
  if not WindowHasTransientActivation(Context) then
    Exit(JsFalse);
  ConsumeUserActivation(Context);
  Result := JsTrue;
end;

function UserActivationNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  try
    case Callee.Magic of
      0: Result := NativeUserActivationState(Context);
      1: Result := NativeConsumeUserActivation(Context);
    else
      Result := JsBoolean(Context.Environment.AudibleAutoplayAllowed(Context));
    end;
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineUserActivationNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'userActivationState', @UserActivationNativeEntry, 0, 0);
  Context.Engine.DefineFunction(Natives, 'consumeUserActivation', @UserActivationNativeEntry, 0, 1);
  Context.Engine.DefineFunction(Natives, 'audibleAutoplayAllowed', @UserActivationNativeEntry, 0, 2);
end;

end.
