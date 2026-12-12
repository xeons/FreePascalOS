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
  The global declarations of a script or of eval code whose vars go to
  the global object (GlobalDeclarationInstantiation and the global case
  of EvalDeclarationInstantiation).

  Every name is checked before any binding is made, so a script that
  fails makes none: a lexical name may not be a global lexical already
  or a global object property that cannot be configured, a var or
  function name may not be a global lexical, a function must be
  definable (CanDeclareGlobalFunction) and a var too, on a global
  object that is not extensible (CanDeclareGlobalVar). Then the
  bindings are made: an eval's are deletable. A sloppy block function's
  var (Annex B.3.2.2) is made only when the name is not a global
  lexical and the var can be declared; otherwise it is left out
  quietly.
}
unit Js.GlobalDeclarations;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects;

{ Checks the declaration of Key of a kind (GlobalDeclarationLexical...,
  Js.Bytecode) against the global object and the global lexicals;
  False with an exception thrown when it may not be made. }
function CheckGlobalDeclaration(R: TJsRealm; GlobalLexicals: TJsObject; Key: TJsValue; Kind: Integer): Boolean;

{ CreateGlobalVarBinding, or CreateGlobalFunctionBinding when HasValue
  (Value: the function); Flags: GlobalVarDeletable,
  GlobalVarLegacyFunction. False with an exception thrown. }
function DeclareGlobalVarBinding(R: TJsRealm; GlobalLexicals: TJsObject; Key, Value: TJsValue; HasValue: Boolean;
  Flags: Integer): Boolean;

implementation

uses
  Js.Shapes,
  Js.Conversions,
  Js.Bytecode;

function IsGlobalLexical(GlobalLexicals: TJsObject; Key: TJsValue): Boolean;
var
  Flags: Byte;
begin
  Result := GlobalLexicals.Shape.Find(Key, Flags) >= 0;
end;

function FailRedeclared(R: TJsRealm; Key: TJsValue): Boolean;
begin
  ThrowNamingKey(R, ekSyntax, 'Identifier ''', Key, ''' has already been declared');
  Result := False;
end;

{ CanDeclareGlobalVar: 1 yes, 0 no, -1 an exception. }
function CanDeclareVar(R: TJsRealm; Key: TJsValue): Integer;
var
  Desc: TJsPropertyDescriptor;
  Found: Integer;
begin
  Found := R.GlobalObject.GetOwnProperty(R, Key, Desc);
  if Found <> 0 then
    Exit(Found);
  Result := R.GlobalObject.IsExtensible(R);
end;

{ CanDeclareGlobalFunction: 1 yes, 0 no, -1 an exception. }
function CanDeclareFunction(R: TJsRealm; Key: TJsValue): Integer;
var
  Desc: TJsPropertyDescriptor;
  Found: Integer;
begin
  Found := R.GlobalObject.GetOwnProperty(R, Key, Desc);
  if Found < 0 then
    Exit(-1);
  if Found = 0 then
    Exit(R.GlobalObject.IsExtensible(R));
  if (Desc.Flags and PropertyConfigurable) <> 0 then
    Exit(1);
  if (Desc.Flags and (PropertyAccessor or PropertyWritable or PropertyEnumerable)) =
    (PropertyWritable or PropertyEnumerable) then
    Exit(1);
  Result := 0;
end;

function CheckGlobalDeclaration(R: TJsRealm; GlobalLexicals: TJsObject; Key: TJsValue; Kind: Integer): Boolean;
var
  Desc: TJsPropertyDescriptor;
  Found, Allowed: Integer;
begin
  if IsGlobalLexical(GlobalLexicals, Key) then
    Exit(FailRedeclared(R, Key));
  case Kind of
    GlobalDeclarationLexical:
      begin
        Found := R.GlobalObject.GetOwnProperty(R, Key, Desc);
        if Found < 0 then
          Exit(False);
        if (Found > 0) and ((Desc.Flags and PropertyConfigurable) = 0) then
          Exit(FailRedeclared(R, Key));
        Exit(True);
      end;
    GlobalDeclarationFunction:
      Allowed := CanDeclareFunction(R, Key);
  else
    Allowed := CanDeclareVar(R, Key);
  end;
  if Allowed < 0 then
    Exit(False);
  if Allowed = 0 then
  begin
    ThrowNamingKey(R, ekType, 'Cannot declare global ''', Key, '''');
    Exit(False);
  end;
  Result := True;
end;

function DeclareGlobalVarBinding(R: TJsRealm; GlobalLexicals: TJsObject; Key, Value: TJsValue; HasValue: Boolean;
  Flags: Integer): Boolean;
var
  Desc: TJsPropertyDescriptor;
  Found: Integer;
  PropertyFlags: Byte;
begin
  if (Flags and GlobalVarLegacyFunction) <> 0 then
  begin
    { Left out when it cannot be made. }
    if IsGlobalLexical(GlobalLexicals, Key) then
      Exit(True);
    Found := CanDeclareVar(R, Key);
    if Found <= 0 then
      Exit(Found = 0);
  end
  else if IsGlobalLexical(GlobalLexicals, Key) then
    Exit(FailRedeclared(R, Key));
  Found := R.GlobalObject.GetOwnProperty(R, Key, Desc);
  if Found < 0 then
    Exit(False);
  PropertyFlags := PropertyWritable or PropertyEnumerable;
  if (Flags and GlobalVarDeletable) <> 0 then
    PropertyFlags := PropertyFlags or PropertyConfigurable;
  if Found = 0 then
  begin
    if not HasValue then
      Value := JsUndefined;
    Result := R.GlobalObject.DefineOwnProperty(R, Key, DataDescriptor(Value, PropertyFlags), True) >= 0;
    Exit;
  end;
  if not HasValue then
    Exit(True);
  if (Desc.Flags and PropertyConfigurable) <> 0 then
    Result := R.GlobalObject.DefineOwnProperty(R, Key, DataDescriptor(Value, PropertyFlags), True) >= 0
  else
    Result := R.GlobalObject.Put(R, Key, Value);
end;

end.
