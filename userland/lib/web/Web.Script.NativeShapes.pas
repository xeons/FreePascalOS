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
  The natives of platform/99-operation-shapes.js, which gives the
  members the platform scripts wrote the shape WebIDL gives (Js.BuiltinShapes):

    existingKeys(object)   the own keys made so far (an engine interface's
                           lazy members stay unmade)
    makeOperation(fn)      a script function fn made a non-constructor
                           without a prototype property; false (nothing
                           done) for a native function
    isScriptFunction(fn)   whether fn is a script function (a closure)
}
unit Web.Script.NativeShapes;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineShapeNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions,
  Js.Operations,
  Js.BuiltinShapes;

function ShapeNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Target: TJsValue;
  Keys: TJsValueList;
begin
  Target := Arg(Args, ArgCount, 0);
  if not JsIsObject(Target) then
    Exit(JsUndefined);
  if Callee.Magic = 0 then
  begin
    Keys := ExistingOwnKeys(R, JsAsObject(Target));
    if Length(Keys) = 0 then
      Result := JsObjectValue(R.NewArray(0))
    else
      Result := JsObjectValue(R.NewArrayFrom(@Keys[0], Length(Keys)));
  end
  else if Callee.Magic = 1 then
    Result := JsBoolean(MakeOperation(R, JsAsObject(Target)))
  else
    Result := JsBoolean(JsAsObject(Target) is TJsClosure);
end;

procedure DefineShapeNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'existingKeys', @ShapeNativeEntry, 1, 0);
  Context.Engine.DefineFunction(Natives, 'makeOperation', @ShapeNativeEntry, 1, 1);
  Context.Engine.DefineFunction(Natives, 'isScriptFunction', @ShapeNativeEntry, 1, 2);
end;

end.
