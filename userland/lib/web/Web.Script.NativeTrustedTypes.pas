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
  The natives of platform/87-trusted-types.js, over the document's CSP
  list (Web.Fetch.CspTrustedTypes):

    trustedTypesRequired()                 require-trusted-types-for 'script'
                                           in a policy (report-only too)
    trustedTypesSinkBlocked(sink, text)    reports the string given to a
                                           sink; true when a policy enforces
    trustedTypesPolicyBlocked(name, names) the trusted-types directive's
                                           check of a new policy (names: those
                                           made so far)
}
unit Web.Script.NativeTrustedTypes;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineTrustedTypesNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions,
  Web.Fetch.Requests,
  Web.Fetch.CspTrustedTypes;

function Arg(Args: PJsValueArray; Count, Index: Integer): TJsValue; inline;
begin
  if Index < Count then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

function ClientOf(Context: TBindingContext): TFetchClient;
begin
  if Context.Document = nil then
    Result := nil
  else
    Result := TFetchClient(Context.Document.SecurityPolicy);
end;

{ The strings of an array (names of policies). }
function TextList(R: TJsRealm; Value: TJsValue): TStringArray;
var
  Index, Count: Integer;
  Item: TJsValue;
begin
  Result := nil;
  if not JsIsObject(Value) then
    Exit;
  Count := Trunc(ContextOfRealm(R).Engine.ToNumber(ContextOfRealm(R).Engine.GetProperty(Value, 'length')));
  SetLength(Result, Count);
  for Index := 0 to Count - 1 do
  begin
    Item := ContextOfRealm(R).Engine.GetProperty(Value, IntToStr(Index));
    Result[Index] := ValueToText(R, Item);
  end;
end;

function TrustedTypesNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  try
    case Callee.Magic of
      0: Result := JsBoolean(CspRequiresTrustedTypes(ClientOf(Context)));
      1: Result := JsBoolean(CspBlocksTrustedTypesSink(ClientOf(Context), ValueToText(R, Arg(Args, ArgCount, 0)),
        ValueToText(R, Arg(Args, ArgCount, 1))));
    else
      Result := JsBoolean(CspBlocksTrustedTypePolicy(ClientOf(Context), ValueToText(R, Arg(Args, ArgCount, 0)),
        TextList(R, Arg(Args, ArgCount, 1))));
    end;
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineTrustedTypesNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'trustedTypesRequired', @TrustedTypesNativeEntry, 0, 0);
  Context.Engine.DefineFunction(Natives, 'trustedTypesSinkBlocked', @TrustedTypesNativeEntry, 2, 1);
  Context.Engine.DefineFunction(Natives, 'trustedTypesPolicyBlocked', @TrustedTypesNativeEntry, 2, 2);
end;

end.
