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
  XPath 1.0's core function library (section 4): the node-set functions
  last, position, count, id, local-name, namespace-uri and name; the
  string functions string, concat, starts-with, contains,
  substring-before, substring-after, substring, string-length,
  normalize-space and translate (counting characters, not bytes); the
  boolean functions boolean, not, true, false and lang; and the number
  functions number, sum, floor, ceiling and round.

  Arguments are checked: a wrong number of them, or something other
  than a node-set where one is needed, raises EXPathError.
}
unit Xml.XPath.Functions;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Math,
  Xml.Characters,
  Xml.Dom,
  Xml.XPath.Values,
  Xml.XPath.Context;

{ The core function named Name, nil when there is none. }
function FindCoreFunction(const Name: string): TXPathFunction;

implementation

uses
  Xml.XPath.Axes;

procedure Require(const Arguments: TXPathArguments; Minimum, Maximum: Integer; const Name: string);
begin
  if (Length(Arguments) < Minimum) or ((Maximum >= 0) and (Length(Arguments) > Maximum)) then
    raise EXPathError.CreateXPath(Name + '() does not take ' + IntToStr(Length(Arguments)) + ' arguments');
end;

function NodeSetArgument(const Arguments: TXPathArguments; Index: Integer; const Name: string): TXmlNodeArray;
begin
  if Arguments[Index].Kind <> xvNodeSet then
    raise EXPathError.CreateXPath(Name + '() needs a node-set');
  Result := Arguments[Index].Nodes;
end;

{ The string argument, or the context node's string-value when it is
  left out. }
function StringOrContext(const Context: TXPathContext; const Arguments: TXPathArguments): string;
begin
  if Length(Arguments) = 0 then
    Result := NodeStringValue(Context.Node)
  else
    Result := XPathToString(Arguments[0]);
end;

{ The node a name function looks at: the first of its argument, or the
  context node; nil for an empty node-set. }
function NameSubject(const Context: TXPathContext; const Arguments: TXPathArguments; const Name: string): TXmlNode;
var
  Nodes: TXmlNodeArray;
begin
  Require(Arguments, 0, 1, Name);
  if Length(Arguments) = 0 then
    Exit(Context.Node);
  Nodes := NodeSetArgument(Arguments, 0, Name);
  if Nodes = nil then
    Result := nil
  else
    Result := Nodes[0];
end;

function FunctionLast(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 0, 0, 'last');
  Result := NumberXPathValue(Context.Size);
end;

function FunctionPosition(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 0, 0, 'position');
  Result := NumberXPathValue(Context.Position);
end;

function FunctionCount(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 1, 1, 'count');
  Result := NumberXPathValue(Length(NodeSetArgument(Arguments, 0, 'count')));
end;

function FunctionId(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Ids: string;
  Document: TXmlDocument;
  Found: TXmlNodeArray;
  Index, Start: Integer;
  Element: TXmlElement;
  Node: TXmlNode;
begin
  Require(Arguments, 1, 1, 'id');
  if Arguments[0].Kind = xvNodeSet then
  begin
    Ids := '';
    for Index := 0 to High(Arguments[0].Nodes) do
      Ids := Ids + ' ' + NodeStringValue(Arguments[0].Nodes[Index]);
  end
  else
    Ids := XPathToString(Arguments[0]);
  Node := Context.Node;
  while XPathParent(Node) <> nil do
    Node := XPathParent(Node);
  Found := nil;
  if Node is TXmlDocument then
  begin
    Document := TXmlDocument(Node);
    Ids := Ids + ' ';
    Start := 1;
    for Index := 1 to Length(Ids) do
      if IsXmlWhitespace(Ids[Index]) then
      begin
        if Index > Start then
        begin
          Element := Document.GetElementById(Copy(Ids, Start, Index - Start));
          if Element <> nil then
          begin
            SetLength(Found, Length(Found) + 1);
            Found[High(Found)] := Element;
          end;
        end;
        Start := Index + 1;
      end;
    SortDocumentOrder(Found);
  end;
  Result := NodeSetValue(Found);
end;

function FunctionLocalName(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Node: TXmlNode;
begin
  Node := NameSubject(Context, Arguments, 'local-name');
  if Node = nil then
    Exit(StringXPathValue(''));
  case Node.NodeType of
    xntElement, xntAttribute, xntNamespace: Result := StringXPathValue(Node.LocalName);
    xntProcessingInstruction: Result := StringXPathValue(TXmlProcessingInstruction(Node).Target);
  else
    Result := StringXPathValue('');
  end;
end;

function FunctionNamespaceUri(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Node: TXmlNode;
begin
  Node := NameSubject(Context, Arguments, 'namespace-uri');
  if (Node <> nil) and (Node.NodeType in [xntElement, xntAttribute]) then
    Result := StringXPathValue(Node.NamespaceUri)
  else
    Result := StringXPathValue('');
end;

function FunctionName(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Node: TXmlNode;
begin
  Node := NameSubject(Context, Arguments, 'name');
  if Node = nil then
    Exit(StringXPathValue(''));
  case Node.NodeType of
    xntElement, xntAttribute, xntProcessingInstruction: Result := StringXPathValue(Node.NodeName);
    xntNamespace: Result := StringXPathValue(Node.LocalName);
  else
    Result := StringXPathValue('');
  end;
end;

function FunctionString(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 0, 1, 'string');
  Result := StringXPathValue(StringOrContext(Context, Arguments));
end;

function FunctionConcat(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Buffer: TXmlTextBuffer;
  Index: Integer;
begin
  Require(Arguments, 2, -1, 'concat');
  Buffer.Clear;
  for Index := 0 to High(Arguments) do
    Buffer.Append(XPathToString(Arguments[Index]));
  Result := StringXPathValue(Buffer.ToString);
end;

function FunctionStartsWith(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Text, Prefix: string;
begin
  Require(Arguments, 2, 2, 'starts-with');
  Text := XPathToString(Arguments[0]);
  Prefix := XPathToString(Arguments[1]);
  Result := BooleanXPathValue(Copy(Text, 1, Length(Prefix)) = Prefix);
end;

function FunctionContains(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Part: string;
begin
  Require(Arguments, 2, 2, 'contains');
  Part := XPathToString(Arguments[1]);
  Result := BooleanXPathValue((Part = '') or (Pos(Part, XPathToString(Arguments[0])) > 0));
end;

function FunctionSubstringBefore(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Text, Part: string;
  Found: Integer;
begin
  Require(Arguments, 2, 2, 'substring-before');
  Text := XPathToString(Arguments[0]);
  Part := XPathToString(Arguments[1]);
  Found := Pos(Part, Text);
  if Found = 0 then
    Result := StringXPathValue('')
  else
    Result := StringXPathValue(Copy(Text, 1, Found - 1));
end;

function FunctionSubstringAfter(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Text, Part: string;
  Found: Integer;
begin
  Require(Arguments, 2, 2, 'substring-after');
  Text := XPathToString(Arguments[0]);
  Part := XPathToString(Arguments[1]);
  if Part = '' then
    Exit(StringXPathValue(Text));
  Found := Pos(Part, Text);
  if Found = 0 then
    Result := StringXPathValue('')
  else
    Result := StringXPathValue(Copy(Text, Found + Length(Part), MaxInt));
end;

{ Floor and ceiling on doubles of any size (Math's give integers). }
function FloorDouble(Value: Double): Double;
begin
  Result := Int(Value);
  if Result > Value then
    Result := Result - 1;
end;

function CeilingDouble(Value: Double): Double;
begin
  Result := Int(Value);
  if Result < Value then
    Result := Result + 1;
end;

function XPathRound(Value: Double): Double;
begin
  if IsNan(Value) or IsInfinite(Value) or (Value = 0) then
    Exit(Value);
  if (Value < 0) and (Value >= -0.5) then
    Exit(-0.0);
  Result := FloorDouble(Value + 0.5);
end;

function FunctionSubstring(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Text: string;
  Start, Finish: Double;
  Buffer: TXmlTextBuffer;
  Index, Next: Integer;
  Position: Integer;
begin
  Require(Arguments, 2, 3, 'substring');
  Text := XPathToString(Arguments[0]);
  Start := XPathRound(XPathToNumber(Arguments[1]));
  if Length(Arguments) = 3 then
    Finish := Start + XPathRound(XPathToNumber(Arguments[2]))
  else
    Finish := Infinity;
  if IsNan(Start) or IsNan(Finish) then
    Exit(StringXPathValue(''));
  { The characters at positions p with Start <= p < Finish. }
  Buffer.Clear;
  Index := 1;
  Position := 1;
  while Index <= Length(Text) do
  begin
    Next := Index + Utf8SequenceLength(Text[Index]);
    if Next > Length(Text) + 1 then
      Next := Length(Text) + 1;
    if (Position >= Start) and (Position < Finish) then
      Buffer.Append(@Text[Index], Next - Index);
    Index := Next;
    Inc(Position);
  end;
  Result := StringXPathValue(Buffer.ToString);
end;

function FunctionStringLength(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 0, 1, 'string-length');
  Result := NumberXPathValue(Utf8Length(StringOrContext(Context, Arguments)));
end;

function FunctionNormalizeSpace(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Text: string;
  Buffer: TXmlTextBuffer;
  Index: Integer;
  PendingSpace: Boolean;
begin
  Require(Arguments, 0, 1, 'normalize-space');
  Text := StringOrContext(Context, Arguments);
  Buffer.Clear;
  PendingSpace := False;
  for Index := 1 to Length(Text) do
    if IsXmlWhitespace(Text[Index]) then
      PendingSpace := Buffer.Length > 0
    else
    begin
      if PendingSpace then
        Buffer.AppendChar(' ');
      PendingSpace := False;
      Buffer.AppendChar(Text[Index]);
    end;
  Result := StringXPathValue(Buffer.ToString);
end;

function FunctionTranslate(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Text, FromText, ToText: string;
  FromCodes, ToCodes: array of LongWord;
  Index, Position, Found: Integer;
  CodePoint: LongWord;
  Buffer: TXmlTextBuffer;
begin
  Require(Arguments, 3, 3, 'translate');
  Text := XPathToString(Arguments[0]);
  FromText := XPathToString(Arguments[1]);
  ToText := XPathToString(Arguments[2]);
  FromCodes := nil;
  Index := 1;
  while Index <= Length(FromText) do
  begin
    SetLength(FromCodes, Length(FromCodes) + 1);
    FromCodes[High(FromCodes)] := DecodeUtf8(FromText, Index);
  end;
  ToCodes := nil;
  Index := 1;
  while Index <= Length(ToText) do
  begin
    SetLength(ToCodes, Length(ToCodes) + 1);
    ToCodes[High(ToCodes)] := DecodeUtf8(ToText, Index);
  end;
  Buffer.Clear;
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := DecodeUtf8(Text, Index);
    Found := -1;
    for Position := 0 to High(FromCodes) do
      if FromCodes[Position] = CodePoint then
      begin
        Found := Position;
        Break;
      end;
    if Found < 0 then
      Buffer.AppendCodePoint(CodePoint)
    else if Found <= High(ToCodes) then
      Buffer.AppendCodePoint(ToCodes[Found]);
  end;
  Result := StringXPathValue(Buffer.ToString);
end;

function FunctionBoolean(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 1, 1, 'boolean');
  Result := BooleanXPathValue(XPathToBoolean(Arguments[0]));
end;

function FunctionNot(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 1, 1, 'not');
  Result := BooleanXPathValue(not XPathToBoolean(Arguments[0]));
end;

function FunctionTrue(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 0, 0, 'true');
  Result := BooleanXPathValue(True);
end;

function FunctionFalse(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 0, 0, 'false');
  Result := BooleanXPathValue(False);
end;

function FunctionLang(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Wanted, Language: string;
  Node: TXmlNode;
  Found: Boolean;
begin
  Require(Arguments, 1, 1, 'lang');
  Wanted := LowerCase(XPathToString(Arguments[0]));
  Node := Context.Node;
  Found := False;
  Language := '';
  while Node <> nil do
  begin
    if (Node is TXmlElement) and TXmlElement(Node).HasAttributeNS(XmlNamespaceUri, 'lang') then
    begin
      Language := LowerCase(TXmlElement(Node).GetAttributeNS(XmlNamespaceUri, 'lang'));
      Found := True;
      Break;
    end;
    Node := XPathParent(Node);
  end;
  Result := BooleanXPathValue(Found and ((Language = Wanted) or
    ((Copy(Language, 1, Length(Wanted)) = Wanted) and (Copy(Language, Length(Wanted) + 1, 1) = '-'))));
end;

function FunctionNumber(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 0, 1, 'number');
  if Length(Arguments) = 0 then
    Result := NumberXPathValue(XPathStringToNumber(NodeStringValue(Context.Node)))
  else
    Result := NumberXPathValue(XPathToNumber(Arguments[0]));
end;

function FunctionSum(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Nodes: TXmlNodeArray;
  Index: Integer;
  Total: Double;
begin
  Require(Arguments, 1, 1, 'sum');
  Nodes := NodeSetArgument(Arguments, 0, 'sum');
  Total := 0;
  for Index := 0 to High(Nodes) do
    Total := Total + XPathStringToNumber(NodeStringValue(Nodes[Index]));
  Result := NumberXPathValue(Total);
end;

function FunctionFloor(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Value: Double;
begin
  Require(Arguments, 1, 1, 'floor');
  Value := XPathToNumber(Arguments[0]);
  if IsNan(Value) or IsInfinite(Value) then
    Result := NumberXPathValue(Value)
  else
    Result := NumberXPathValue(FloorDouble(Value));
end;

function FunctionCeiling(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
var
  Value: Double;
begin
  Require(Arguments, 1, 1, 'ceiling');
  Value := XPathToNumber(Arguments[0]);
  if IsNan(Value) or IsInfinite(Value) then
    Result := NumberXPathValue(Value)
  else
    Result := NumberXPathValue(CeilingDouble(Value));
end;

function FunctionRound(const Context: TXPathContext; const Arguments: TXPathArguments): TXPathValue;
begin
  Require(Arguments, 1, 1, 'round');
  Result := NumberXPathValue(XPathRound(XPathToNumber(Arguments[0])));
end;

function FindCoreFunction(const Name: string): TXPathFunction;
begin
  case Name of
    'last': Result := @FunctionLast;
    'position': Result := @FunctionPosition;
    'count': Result := @FunctionCount;
    'id': Result := @FunctionId;
    'local-name': Result := @FunctionLocalName;
    'namespace-uri': Result := @FunctionNamespaceUri;
    'name': Result := @FunctionName;
    'string': Result := @FunctionString;
    'concat': Result := @FunctionConcat;
    'starts-with': Result := @FunctionStartsWith;
    'contains': Result := @FunctionContains;
    'substring-before': Result := @FunctionSubstringBefore;
    'substring-after': Result := @FunctionSubstringAfter;
    'substring': Result := @FunctionSubstring;
    'string-length': Result := @FunctionStringLength;
    'normalize-space': Result := @FunctionNormalizeSpace;
    'translate': Result := @FunctionTranslate;
    'boolean': Result := @FunctionBoolean;
    'not': Result := @FunctionNot;
    'true': Result := @FunctionTrue;
    'false': Result := @FunctionFalse;
    'lang': Result := @FunctionLang;
    'number': Result := @FunctionNumber;
    'sum': Result := @FunctionSum;
    'floor': Result := @FunctionFloor;
    'ceiling': Result := @FunctionCeiling;
    'round': Result := @FunctionRound;
  else
    Result := nil;
  end;
end;

end.
