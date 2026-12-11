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
  XPath 1.0's data model and values over libweb's DOM (Web.Dom.XPath): a
  node of the model (an attribute is its element and its index), the
  four types of value, the conversions between them, document order.
}
unit Web.Dom.XPath.Values;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom;

type
  EXPathError = class(Exception);

  { A node of the data model: Node itself, or (Attribute >= 0) the
    attribute of that index of the element Node. }
  TXPathNode = record
    Node: TNode;
    Attribute: Integer;
  end;
  TXPathNodes = array of TXPathNode;

  TXPathValueKind = (XPathNodeSet, XPathNumber, XPathString, XPathBoolean);

  TXPathValue = record
    Kind: TXPathValueKind;
    Nodes: TXPathNodes;
    Number: Double;
    Text: string;
    Truth: Boolean;
  end;

  TXPathContext = record
    Node: TXPathNode;
    Position, Size: Integer;
  end;

  { A node of a compiled expression. }
  TXPathExpr = class
  public
    function Evaluate(constref Context: TXPathContext): TXPathValue; virtual; abstract;
  end;

function XPathNodeOf(Node: TNode; Attribute: Integer = -1): TXPathNode; inline;
function NumberValue(Number: Double): TXPathValue;
function StringValue(const Text: string): TXPathValue;
function BooleanValue(Truth: Boolean): TXPathValue;
function NodeSetValue(const Nodes: TXPathNodes): TXPathValue;

function XPathNodeString(constref Node: TXPathNode): string;
function XPathToString(constref Value: TXPathValue): string;
function XPathToNumber(constref Value: TXPathValue): Double;
function XPathToBoolean(constref Value: TXPathValue): Boolean;
function XPathNumberToString(Number: Double): string;
function XPathStringToNumber(const Text: string): Double;

{ Negative, zero or positive as A comes before, is, or comes after B in
  document order (attributes after their element, in their order). }
function CompareDocumentOrder(constref A, B: TXPathNode): Integer;
{ Nodes in document order without duplicates. }
procedure SortNodes(var Nodes: TXPathNodes);

implementation

uses
  Math;

function XPathNodeOf(Node: TNode; Attribute: Integer): TXPathNode;
begin
  Result.Node := Node;
  Result.Attribute := Attribute;
end;

function NumberValue(Number: Double): TXPathValue;
begin
  Result := Default(TXPathValue);
  Result.Kind := XPathNumber;
  Result.Number := Number;
end;

function StringValue(const Text: string): TXPathValue;
begin
  Result := Default(TXPathValue);
  Result.Kind := XPathString;
  Result.Text := Text;
end;

function BooleanValue(Truth: Boolean): TXPathValue;
begin
  Result := Default(TXPathValue);
  Result.Kind := XPathBoolean;
  Result.Truth := Truth;
end;

function NodeSetValue(const Nodes: TXPathNodes): TXPathValue;
begin
  Result := Default(TXPathValue);
  Result.Kind := XPathNodeSet;
  Result.Nodes := Nodes;
end;

function DescendantText(Node: TNode): string;
var
  Child: TNode;
begin
  Result := '';
  Child := Node.FirstChild;
  while Child <> nil do
  begin
    if Child.NodeType in [NodeTypeText, NodeTypeCDataSection] then
      Result := Result + TCharacterData(Child).Data
    else if Child.NodeType in [NodeTypeElement, NodeTypeDocumentFragment] then
      Result := Result + DescendantText(Child);
    Child := Child.NextSibling;
  end;
end;

function XPathNodeString(constref Node: TXPathNode): string;
begin
  if Node.Node = nil then
    Exit('');
  if Node.Attribute >= 0 then
    Exit(TElement(Node.Node).AttributeAt(Node.Attribute)^.Value);
  case Node.Node.NodeType of
    NodeTypeText, NodeTypeCDataSection, NodeTypeComment, NodeTypeProcessingInstruction:
      Result := TCharacterData(Node.Node).Data;
    NodeTypeElement, NodeTypeDocument, NodeTypeDocumentFragment:
      Result := DescendantText(Node.Node);
  else
    Result := '';
  end;
end;

function XPathNumberToString(Number: Double): string;
var
  Settings: TFormatSettings;
begin
  if IsNan(Number) then
    Exit('NaN');
  if IsInfinite(Number) then
  begin
    if Number > 0 then
      Exit('Infinity');
    Exit('-Infinity');
  end;
  if (Frac(Number) = 0) and (Abs(Number) < 1E15) then
    Exit(IntToStr(Trunc(Number)));
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Result := FloatToStrF(Number, ffGeneral, 15, 0, Settings);
end;

function XPathStringToNumber(const Text: string): Double;
var
  Trimmed: string;
  Index: Integer;
  Settings: TFormatSettings;
begin
  Trimmed := Trim(Text);
  if Trimmed = '' then
    Exit(NaN);
  { XPath's Number: an optional minus, digits with an optional point. }
  for Index := 1 to Length(Trimmed) do
    if not ((Trimmed[Index] in ['0'..'9', '.']) or ((Index = 1) and (Trimmed[Index] = '-'))) then
      Exit(NaN);
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  if not TryStrToFloat(Trimmed, Result, Settings) then
    Result := NaN;
end;

function XPathToString(constref Value: TXPathValue): string;
begin
  case Value.Kind of
    XPathNodeSet:
      if Length(Value.Nodes) = 0 then
        Result := ''
      else
        Result := XPathNodeString(Value.Nodes[0]);
    XPathNumber: Result := XPathNumberToString(Value.Number);
    XPathString: Result := Value.Text;
  else
    if Value.Truth then
      Result := 'true'
    else
      Result := 'false';
  end;
end;

function XPathToNumber(constref Value: TXPathValue): Double;
begin
  case Value.Kind of
    XPathNumber: Result := Value.Number;
    XPathBoolean:
      if Value.Truth then
        Result := 1
      else
        Result := 0;
  else
    Result := XPathStringToNumber(XPathToString(Value));
  end;
end;

function XPathToBoolean(constref Value: TXPathValue): Boolean;
begin
  case Value.Kind of
    XPathNodeSet: Result := Length(Value.Nodes) > 0;
    XPathNumber: Result := not IsNan(Value.Number) and (Value.Number <> 0);
    XPathString: Result := Value.Text <> '';
  else
    Result := Value.Truth;
  end;
end;

function CompareDocumentOrder(constref A, B: TXPathNode): Integer;
var
  Position: Word;
begin
  if A.Node = B.Node then
    Exit(A.Attribute - B.Attribute);
  Position := A.Node.CompareDocumentPosition(B.Node);
  { B contains A: B first. A contains B: A (and its attributes) first. }
  if (Position and DocumentPositionContains) <> 0 then
    Exit(1);
  if (Position and DocumentPositionContainedBy) <> 0 then
    Exit(-1);
  if (Position and DocumentPositionFollowing) <> 0 then
    Result := -1
  else
    Result := 1;
end;

procedure SortNodes(var Nodes: TXPathNodes);

  procedure Sort(Low, High: Integer);
  var
    Left, Right: Integer;
    Pivot, Swap: TXPathNode;
  begin
    while Low < High do
    begin
      Left := Low;
      Right := High;
      Pivot := Nodes[(Low + High) div 2];
      repeat
        while CompareDocumentOrder(Nodes[Left], Pivot) < 0 do
          Inc(Left);
        while CompareDocumentOrder(Nodes[Right], Pivot) > 0 do
          Dec(Right);
        if Left <= Right then
        begin
          Swap := Nodes[Left];
          Nodes[Left] := Nodes[Right];
          Nodes[Right] := Swap;
          Inc(Left);
          Dec(Right);
        end;
      until Left > Right;
      if Right - Low < High - Left then
      begin
        Sort(Low, Right);
        Low := Left;
      end
      else
      begin
        Sort(Left, High);
        High := Right;
      end;
    end;
  end;

var
  Index, Count: Integer;
begin
  if Length(Nodes) < 2 then
    Exit;
  Sort(0, High(Nodes));
  Count := 1;
  for Index := 1 to High(Nodes) do
    if (Nodes[Index].Node <> Nodes[Count - 1].Node) or (Nodes[Index].Attribute <> Nodes[Count - 1].Attribute) then
    begin
      Nodes[Count] := Nodes[Index];
      Inc(Count);
    end;
  SetLength(Nodes, Count);
end;

end.
