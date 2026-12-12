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
  Reading the options bags of the Intl constructors (ECMA-402 9.2):
  GetOptionsObject, CoerceOptionsToObject, GetOption for strings and
  booleans, GetNumberOption, DefaultNumberOption and
  GetBooleanOrStringNumberFormatOption. Each answers False when it
  threw (a getter's exception, a RangeError for a value not allowed).

  Options is nil for an absent options bag: every option is then
  undefined.
}
unit Js.Intl.Options;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects;

{ GetOptionsObject: undefined gives nil, an object itself, anything else
  a TypeError. }
function GetOptionsObject(R: TJsRealm; Value: TJsValue; out Options: TJsObject): Boolean;
{ CoerceOptionsToObject: undefined gives nil, the rest ToObject. }
function CoerceOptionsToObject(R: TJsRealm; Value: TJsValue; out Options: TJsObject): Boolean;
{ A string option: Default when undefined (Present False), else ToString
  checked against Allowed (when not empty). }
function GetStringOption(R: TJsRealm; Options: TJsObject; const Name: string; const Allowed: array of string;
  const Default: string; var Value: string): Boolean;
function ReadStringOption(R: TJsRealm; Options: TJsObject; const Name: string; const Allowed: array of string;
  out Value: string; out Present: Boolean): Boolean;
{ A boolean option: 'true', 'false', or Default when undefined. }
function GetBooleanOption(R: TJsRealm; Options: TJsObject; const Name: string; const Default: string;
  var Value: string): Boolean;
{ DefaultNumberOption of a value read already; Default when undefined. }
function DefaultNumberOption(R: TJsRealm; Value: TJsValue; const Name: string; Minimum, Maximum, Default: Integer;
  out Number: Integer): Boolean;
{ GetNumberOption. }
function GetNumberOption(R: TJsRealm; Options: TJsObject; const Name: string; Minimum, Maximum, Default: Integer;
  out Number: Integer): Boolean;
{ The value of an option (undefined for nil options). }
function OptionValue(R: TJsRealm; Options: TJsObject; const Name: string): TJsValue;
{ GetBooleanOrStringNumberFormatOption: TrueValue for true, FalseValue
  for falsy values, Fallback for undefined and the strings "true" and
  "false", else one of Allowed. }
function GetBooleanOrStringOption(R: TJsRealm; Options: TJsObject; const Name: string;
  const Allowed: array of string; const TrueValue, FalseValue, Fallback: string; var Value: string): Boolean;
{ The text of a JavaScript string value. }
function ValueText(R: TJsRealm; Value: TJsValue): string;

implementation

uses
  Js.Strings,
  Js.Runtime,
  Js.Conversions,
  Js.Operations;

function ValueText(R: TJsRealm; Value: TJsValue): string;
begin
  Result := StringToUtf8(R.Heap, JsAsString(Value));
end;

function GetOptionsObject(R: TJsRealm; Value: TJsValue; out Options: TJsObject): Boolean;
begin
  Options := nil;
  if Value = JsUndefined then
    Exit(True);
  if not JsIsObject(Value) then
  begin
    R.ThrowTypeError('Options must be an object');
    Exit(False);
  end;
  Options := JsAsObject(Value);
  Result := True;
end;

function CoerceOptionsToObject(R: TJsRealm; Value: TJsValue; out Options: TJsObject): Boolean;
var
  Converted: TJsValue;
begin
  Options := nil;
  if Value = JsUndefined then
    Exit(True);
  Converted := ToObject(R, Value);
  if Converted = JsException then
    Exit(False);
  Options := JsAsObject(Converted);
  Result := True;
end;

function OptionValue(R: TJsRealm; Options: TJsObject; const Name: string): TJsValue;
begin
  if Options = nil then
    Exit(JsUndefined);
  Result := Options.GetValue(R, R.Intern(Name));
end;

function IsAllowed(const Allowed: array of string; const Value: string): Boolean;
var
  Index: Integer;
begin
  if Length(Allowed) = 0 then
    Exit(True);
  for Index := 0 to High(Allowed) do
    if Allowed[Index] = Value then
      Exit(True);
  Result := False;
end;

function ReadStringOption(R: TJsRealm; Options: TJsObject; const Name: string; const Allowed: array of string;
  out Value: string; out Present: Boolean): Boolean;
var
  Raw: TJsValue;
begin
  Value := '';
  Present := False;
  Raw := OptionValue(R, Options, Name);
  if Raw = JsException then
    Exit(False);
  if Raw = JsUndefined then
    Exit(True);
  Raw := ToStringValue(R, Raw);
  if Raw = JsException then
    Exit(False);
  Value := ValueText(R, Raw);
  Present := True;
  if not IsAllowed(Allowed, Value) then
  begin
    R.ThrowRangeError('Value ' + Value + ' out of range for ' + Name + ' option');
    Exit(False);
  end;
  Result := True;
end;

function GetStringOption(R: TJsRealm; Options: TJsObject; const Name: string; const Allowed: array of string;
  const Default: string; var Value: string): Boolean;
var
  Present: Boolean;
  Fallback, Text: string;
begin
  { Default may be Value itself. }
  Fallback := Default;
  Result := ReadStringOption(R, Options, Name, Allowed, Text, Present);
  if not Present then
    Text := Fallback;
  Value := Text;
end;

function GetBooleanOption(R: TJsRealm; Options: TJsObject; const Name: string; const Default: string;
  var Value: string): Boolean;
var
  Raw: TJsValue;
begin
  Value := Default;
  Raw := OptionValue(R, Options, Name);
  if Raw = JsException then
    Exit(False);
  if Raw <> JsUndefined then
  begin
    if ToBoolean(Raw) then
      Value := 'true'
    else
      Value := 'false';
  end;
  Result := True;
end;

function DefaultNumberOption(R: TJsRealm; Value: TJsValue; const Name: string; Minimum, Maximum, Default: Integer;
  out Number: Integer): Boolean;
var
  Converted: Double;
begin
  Number := Default;
  if Value = JsUndefined then
    Exit(True);
  if not ToDouble(R, Value, Converted) then
    Exit(False);
  if IsNaNDouble(Converted) or (Converted < Minimum) or (Converted > Maximum) then
  begin
    R.ThrowRangeError(Name + ' value is out of range.');
    Exit(False);
  end;
  Number := Trunc(Converted);
  if Number > Converted then
    Dec(Number);
  Result := True;
end;

function GetNumberOption(R: TJsRealm; Options: TJsObject; const Name: string; Minimum, Maximum, Default: Integer;
  out Number: Integer): Boolean;
var
  Raw: TJsValue;
begin
  Number := Default;
  Raw := OptionValue(R, Options, Name);
  if Raw = JsException then
    Exit(False);
  Result := DefaultNumberOption(R, Raw, Name, Minimum, Maximum, Default, Number);
end;

function GetBooleanOrStringOption(R: TJsRealm; Options: TJsObject; const Name: string;
  const Allowed: array of string; const TrueValue, FalseValue, Fallback: string; var Value: string): Boolean;
var
  Raw: TJsValue;
  Default: string;
begin
  Default := Fallback;
  Value := Default;
  Raw := OptionValue(R, Options, Name);
  if Raw = JsException then
    Exit(False);
  if Raw = JsUndefined then
    Exit(True);
  if Raw = JsTrue then
  begin
    Value := TrueValue;
    Exit(True);
  end;
  if not ToBoolean(Raw) then
  begin
    Value := FalseValue;
    Exit(True);
  end;
  Raw := ToStringValue(R, Raw);
  if Raw = JsException then
    Exit(False);
  Value := ValueText(R, Raw);
  if (Value = 'true') or (Value = 'false') then
  begin
    Value := Default;
    Exit(True);
  end;
  if not IsAllowed(Allowed, Value) then
  begin
    R.ThrowRangeError('Value ' + Value + ' out of range for ' + Name + ' option');
    Exit(False);
  end;
  Result := True;
end;

end.
