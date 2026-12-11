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
  The native of platform/71-xpath.js (document.evaluate): Web.Dom.XPath
  runs the expression from the context node and gives back [kind, value]
  with kind 0 for a node-set, 1 a number, 2 a string, 3 a boolean, and
  -1 with the message for a bad expression. A node-set is an array in
  document order whose attributes come as [element, qualified name]
  pairs (the script asks the element for its Attr).
}
unit Web.Script.NativeXPath;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineXPathNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions,
  Web.Dom,
  Web.Bindings.Types,
  Web.Dom.XPath.Values,
  Web.Dom.XPath;

function Arg(Args: PJsValueArray; Count, Index: Integer): TJsValue; inline;
begin
  if Index < Count then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

function NodeItem(Context: TBindingContext; constref Node: TXPathNode): TJsValue;
begin
  if Node.Attribute < 0 then
    Exit(Context.WrapNode(Node.Node));
  Result := Context.NewArray([Context.WrapNode(Node.Node),
    Context.TextValue(TElement(Node.Node).GetAttributeNames[Node.Attribute])]);
end;

{ xpathEvaluate(expression, contextNode) -> [kind, value] }
function NativeXPathEvaluate(Context: TBindingContext; Args: PJsValueArray; ArgCount: Integer): TJsValue;
var
  Native: TObject;
  Value: TXPathValue;
  Items: array of TJsValue;
  Index: Integer;
begin
  Native := Context.Unwrap(Arg(Args, ArgCount, 1), InterfaceNode);
  if not (Native is TNode) then
    raise Exception.Create('The context is not a node.');
  try
    Value := EvaluateXPath(ValueToText(Context.Engine.Realm, Arg(Args, ArgCount, 0)), TNode(Native));
  except
    on Error: EXPathError do
      Exit(Context.NewArray([JsNumber(-1), Context.TextValue(Error.Message)]));
  end;
  case Value.Kind of
    XPathNumber: Result := Context.NewArray([JsNumber(1), JsNumber(Value.Number)]);
    XPathString: Result := Context.NewArray([JsNumber(2), Context.TextValue(Value.Text)]);
    XPathBoolean: Result := Context.NewArray([JsNumber(3), JsBoolean(Value.Truth)]);
  else
    begin
      Items := nil;
      SetLength(Items, Length(Value.Nodes));
      for Index := 0 to High(Value.Nodes) do
        Items[Index] := NodeItem(Context, Value.Nodes[Index]);
      Result := Context.NewArray([JsNumber(0), Context.NewArray(Items)]);
    end;
  end;
end;

function XPathNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  try
    Result := NativeXPathEvaluate(Context, Args, ArgCount);
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineXPathNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'xpathEvaluate', @XPathNativeEntry, 2, 0);
end;

end.
