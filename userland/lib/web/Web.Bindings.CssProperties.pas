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
  The CSS property attributes of CSSStyleProperties (CSSOM "The
  CSSStyleProperties interface"): for every supported CSS property
  (libcss's properties and their aliases, Css.Properties.
  SupportedPropertyName) an accessor pair on CSSStyleProperties.prototype
  under each of its spellings:

    camel-cased    backgroundColor, float, WebkitTransform, MozTransform
    dashed         background-color, -webkit-transform (names with "-")
    webkit-cased   webkitTransform (-webkit- names, first letter lower)

  The getter is getPropertyValue(property), the setter setProperty(
  property, value) ([CEReactions], [LegacyNullToEmptyString]). There are
  some 1800 of them, so one member table for the process lists them and
  a prototype makes each the first time a script looks it up
  (Js.LazyMembers), as the interfaces' own members are made.
}
unit Web.Bindings.CssProperties;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

{ Gives CSSStyleProperties.prototype (in Context's realm) the attributes. }
procedure AddCssPropertyMembers(Context: TBindingContext; Prototype: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Strings,
  Js.Runtime,
  Js.Shapes,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.LazyMembers,
  Css.Properties,
  Web.Bindings.Types,
  Web.Bindings.Strings,
  Web.Bindings.Style,
  Web.Bindings.CustomElementRegistry;

type
  TCssPropertyMemberTable = class(TJsMemberTable)
  public
    { Per entry: the CSS property it reads and writes. }
    PropertyNames: array of string;
    procedure AddAttribute(const AttributeName, PropertyName: string);
    procedure Make(R: TJsRealm; Target: TJsObject; Index: Integer; const Members: TJsLazyMemberSet); override;
  end;

var
  { Built once for the process. }
  PropertyTable: TCssPropertyMemberTable;

{ CSSOM's "CSS property to IDL attribute": each "-" and the letter after
  it become that letter in upper case ("-webkit-transform" is
  "WebkitTransform"); LowercaseFirst lower-cases the first letter
  ("webkitTransform"). }
function PropertyToAttribute(const PropertyName: string; LowercaseFirst: Boolean): string;
var
  Index: Integer;
  Upper: Boolean;
begin
  Result := '';
  Upper := False;
  for Index := 1 to Length(PropertyName) do
  begin
    if PropertyName[Index] = '-' then
      Upper := True
    else if Upper then
    begin
      Result := Result + UpCase(PropertyName[Index]);
      Upper := False;
    end
    else
      Result := Result + PropertyName[Index];
  end;
  if LowercaseFirst and (Result <> '') and (Result[1] in ['A'..'Z']) then
    Result[1] := Chr(Ord(Result[1]) + 32);
end;

procedure TCssPropertyMemberTable.AddAttribute(const AttributeName, PropertyName: string);
var
  Index: Integer;
begin
  if IndexOfName(AttributeName) >= 0 then
    Exit;
  Index := AddName(AttributeName);
  SetLength(PropertyNames, Index + 1);
  PropertyNames[Index] := PropertyName;
end;

procedure BuildPropertyTable;
var
  Index: Integer;
  Name: string;
begin
  PropertyTable := TCssPropertyMemberTable.Create;
  for Index := 0 to SupportedPropertyNameCount - 1 do
  begin
    Name := SupportedPropertyName(Index);
    PropertyTable.AddAttribute(PropertyToAttribute(Name, False), Name);
    if Pos('-', Name) > 0 then
      PropertyTable.AddAttribute(Name, Name);
    if Copy(Name, 1, 8) = '-webkit-' then
      PropertyTable.AddAttribute(PropertyToAttribute(Name, True), Name);
  end;
end;

{ The declaration This is, or nil (the caller throws). }
function ThisDeclaration(R: TJsRealm; const This: TJsValue): TObject;
var
  Wrapper: TBindingWrapper;
begin
  Result := nil;
  Wrapper := ContextOfRealm(R).WrapperOf(This);
  if Wrapper = nil then
    Exit;
  Result := Wrapper.Binding.Context.Unwrap(This, InterfaceCSSStyleProperties);
  if not IsStyleDeclaration(Result) then
    Result := nil;
end;

function PropertyGetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Declaration: TObject;
begin
  Declaration := ThisDeclaration(R, This);
  if Declaration = nil then
    Exit(R.ThrowTypeError('Illegal invocation'));
  Result := ContextOfRealm(R).TextValue(StyleDeclarationValue(Declaration,
    PropertyTable.PropertyNames[Callee.Magic]));
end;

function PropertySetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Declaration: TObject;
  Value: TJsValue;
  Text: TJsString;
begin
  Context := ContextOfRealm(R);
  Declaration := ThisDeclaration(R, This);
  if Declaration = nil then
    Exit(R.ThrowTypeError('Illegal invocation'));
  if ArgCount < 1 then
    Exit(R.ThrowTypeError('Failed to set a CSS property: 1 argument required.'));
  Value := Args^[0];
  if Value = JsNull then
    Text := JsAsString(Context.TextValue(''))
  else
    Text := ToJsString(R, Value);
  if Text = nil then
    Exit(JsUndefined);
  Result := JsUndefined;
  { [CEReactions]: the style attribute's attributeChangedCallback runs
    before the assignment returns. }
  EnterReactionsScope;
  try
    try
      SetStyleDeclarationValue(Declaration, PropertyTable.PropertyNames[Callee.Magic],
        JsStringToText(R.Heap, Text));
    except
      on Error: Exception do
        Result := Context.ThrowFromException(Error);
    end;
  finally
    LeaveReactionsScope(Context);
  end;
end;

procedure TCssPropertyMemberTable.Make(R: TJsRealm; Target: TJsObject; Index: Integer;
  const Members: TJsLazyMemberSet);
var
  Name: string;
  Getter, Setter: TJsNativeFunction;
begin
  Name := string(NameOf(Index));
  Getter := NewNativeFunction(R, 'get ' + Name, @PropertyGetter, 0, Index);
  Setter := NewNativeFunction(R, 'set ' + Name, @PropertySetter, 1, Index);
  Target.DefineAccessor(R, R.Intern(Name), JsObjectValue(Getter), JsObjectValue(Setter),
    PropertyEnumerable or PropertyConfigurable);
end;

procedure AddCssPropertyMembers(Context: TBindingContext; Prototype: TJsObject);
begin
  TJsLazyMembersObject(Prototype).AddMemberTable(PropertyTable);
end;

initialization
  BuildPropertyTable;
finalization
  FreeAndNil(PropertyTable);
end.
