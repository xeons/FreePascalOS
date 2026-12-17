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
  Shaping an embedder's built-ins written in JavaScript like the ones
  WebIDL describes (Web.Script.Natives gives these to the platform
  scripts):

  - ExistingOwnKeys: the own keys an object has now, without making its
    lazy members (an interface prototype of the engine's keeps most of
    its members unmade until a script looks; listing them all would
    make every one).
  - MakeOperation: a function written as a plain function expression
    becomes what WebIDL's operations and accessors are, a built-in
    function that is not a constructor and has no prototype property.
}
unit Js.BuiltinShapes;

{$mode objfpc}
{$H+}

interface

uses
  Js.Values,
  Js.Objects;

{ Target's own string and symbol keys made so far, in property order. }
function ExistingOwnKeys(R: TJsRealm; Target: TJsObject): TJsValueList;
{ Function, a script function (a closure), made a non-constructor
  without a prototype property (a class constructor stays as it is);
  False for anything else (a native function). }
function MakeOperation(R: TJsRealm; Function_: TJsObject): Boolean;

implementation

uses
  Js.Shapes,
  Js.Atoms,
  Js.Symbols,
  Js.Functions;

function ExistingOwnKeys(R: TJsRealm; Target: TJsObject): TJsValueList;
var
  Entries: TJsShapeEntryList;
  Index, Count: Integer;
  Key: TJsValue;
begin
  Entries := Target.Shape.Entries;
  Result := nil;
  SetLength(Result, Length(Entries));
  Count := 0;
  for Index := 0 to High(Entries) do
  begin
    Key := Entries[Index].Key;
    if JsIsString(Key) or (JsIsSymbol(Key) and not JsAsSymbol(Key).IsPrivate) then
    begin
      Result[Count] := Key;
      Inc(Count);
    end;
  end;
  SetLength(Result, Count);
end;

function MakeOperation(R: TJsRealm; Function_: TJsObject): Boolean;
var
  Closure: TJsClosure;
begin
  Result := Function_ is TJsClosure;
  if not Result then
    Exit;
  Closure := TJsClosure(Function_);
  if (Closure.Code.Flags and CodeClassConstructor) <> 0 then
    Exit;
  { A plain function is a constructor with a prototype; a generator
    (an iterable's entries written as one) has a prototype too. }
  if (Closure.ObjectFlags and (ObjectConstructor or ObjectLazyPrototype)) = 0 then
    if (Closure.Code.Flags and CodeGenerator) = 0 then
      Exit;
  Closure.ObjectFlags := Closure.ObjectFlags and not ObjectConstructor;
  if (Closure.ObjectFlags and ObjectLazyPrototype) <> 0 then
    Closure.ObjectFlags := Closure.ObjectFlags and not ObjectLazyPrototype
  else
    Closure.ForgetNamedProperty(R, R.Atom(anPrototype));
end;

end.
