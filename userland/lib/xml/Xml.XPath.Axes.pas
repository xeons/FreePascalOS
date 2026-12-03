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
  XPath's thirteen axes over the DOM, and node tests. Each axis lists
  its nodes in axis order: document order for forward axes, reverse
  document order for ancestor, ancestor-or-self, preceding and
  preceding-sibling (which is how a step's predicates count positions).

  The document type is not part of XPath's tree; xmlns attributes are
  not attributes there but namespace nodes (the environment makes
  them). Attributes and namespace nodes have their element as parent
  but are not its children; they have no siblings, and the following
  axis of one starts with its element's content.
}
unit Xml.XPath.Axes;

{$mode objfpc}
{$H+}

interface

uses
  Xml.Dom,
  Xml.XPath.Context;

type
  TXPathAxis = (axAncestor, axAncestorOrSelf, axAttribute, axChild, axDescendant, axDescendantOrSelf,
    axFollowing, axFollowingSibling, axNamespace, axParent, axPreceding, axPrecedingSibling, axSelf);

  TXPathNodeTestKind = (ntName, ntAnyName, ntNamespaceAnyName, ntNode, ntText, ntComment,
    ntProcessingInstruction);

  TXPathNodeTest = record
    Kind: TXPathNodeTestKind;
    { Name tests: the namespace (resolved) and local name. }
    NamespaceUri, LocalName: string;
    Prefix: string;
    { processing-instruction('target'): the target, '' for any. }
    Target: string;
  end;

{ The nodes on Axis from Node, in axis order, that pass Test. }
procedure CollectAxis(Node: TXmlNode; Axis: TXPathAxis; const Test: TXPathNodeTest;
  Environment: TXPathEnvironment; var Found: TXmlNodeArray; var Count: Integer);
function IsReverseAxis(Axis: TXPathAxis): Boolean;
function AxisFromName(const Name: string; out Axis: TXPathAxis): Boolean;
function XPathParent(Node: TXmlNode): TXmlNode;

implementation

function IsReverseAxis(Axis: TXPathAxis): Boolean;
begin
  Result := Axis in [axAncestor, axAncestorOrSelf, axPreceding, axPrecedingSibling];
end;

function AxisFromName(const Name: string; out Axis: TXPathAxis): Boolean;
const
  Names: array[TXPathAxis] of string = ('ancestor', 'ancestor-or-self', 'attribute', 'child', 'descendant',
    'descendant-or-self', 'following', 'following-sibling', 'namespace', 'parent', 'preceding',
    'preceding-sibling', 'self');
var
  Candidate: TXPathAxis;
begin
  for Candidate := Low(TXPathAxis) to High(TXPathAxis) do
    if Names[Candidate] = Name then
    begin
      Axis := Candidate;
      Exit(True);
    end;
  Axis := axChild;
  Result := False;
end;

function XPathParent(Node: TXmlNode): TXmlNode;
begin
  if Node is TXmlAttribute then
    Result := TXmlAttribute(Node).OwnerElement
  else if Node is TXmlNamespaceNode then
    Result := TXmlNamespaceNode(Node).Element
  else
    Result := Node.ParentNode;
end;

{ A node of XPath's tree (no document types). }
function InTree(Node: TXmlNode): Boolean; inline;
begin
  Result := not (Node is TXmlDocumentType);
end;

function Passes(Node: TXmlNode; Axis: TXPathAxis; const Test: TXPathNodeTest): Boolean;
var
  Principal: TXmlNodeType;
begin
  case Axis of
    axAttribute: Principal := xntAttribute;
    axNamespace: Principal := xntNamespace;
  else
    Principal := xntElement;
  end;
  case Test.Kind of
    ntNode:
      Result := True;
    ntText:
      Result := Node.NodeType in [xntText, xntCData];
    ntComment:
      Result := Node.NodeType = xntComment;
    ntProcessingInstruction:
      Result := (Node.NodeType = xntProcessingInstruction) and
        ((Test.Target = '') or (TXmlProcessingInstruction(Node).Target = Test.Target));
    ntAnyName:
      Result := Node.NodeType = Principal;
    ntNamespaceAnyName:
      Result := (Node.NodeType = Principal) and (Principal <> xntNamespace) and
        (Node.NamespaceUri = Test.NamespaceUri);
    ntName:
      if Node.NodeType <> Principal then
        Result := False
      else if Principal = xntNamespace then
        Result := (Test.NamespaceUri = '') and (TXmlNamespaceNode(Node).NamespacePrefix = Test.LocalName)
      else
        Result := (Node.LocalName = Test.LocalName) and (Node.NamespaceUri = Test.NamespaceUri);
  else
    Result := False;
  end;
end;

procedure Add(Node: TXmlNode; var Found: TXmlNodeArray; var Count: Integer); inline;
begin
  if Count = Length(Found) then
    SetLength(Found, Count * 2 + 16);
  Found[Count] := Node;
  Inc(Count);
end;

procedure CollectDescendants(Node: TXmlNode; Axis: TXPathAxis; const Test: TXPathNodeTest;
  var Found: TXmlNodeArray; var Count: Integer);
var
  Child: TXmlNode;
begin
  { Iterative pre-order walk below Node. }
  Child := Node.FirstChild;
  while Child <> nil do
  begin
    if InTree(Child) and Passes(Child, Axis, Test) then
      Add(Child, Found, Count);
    if Child.FirstChild <> nil then
      Child := Child.FirstChild
    else
    begin
      while (Child <> Node) and (Child.NextSibling = nil) do
        Child := Child.ParentNode;
      if Child = Node then
        Break;
      Child := Child.NextSibling;
    end;
  end;
end;

{ The node after Node in document order, skipping Node's content when
  SkipContent; nil at the end. }
function NextInDocument(Node: TXmlNode; SkipContent: Boolean): TXmlNode;
begin
  if (not SkipContent) and (Node.FirstChild <> nil) then
    Exit(Node.FirstChild);
  while Node <> nil do
  begin
    if Node.NextSibling <> nil then
      Exit(Node.NextSibling);
    Node := Node.ParentNode;
  end;
  Result := nil;
end;

{ The node before Node in document order; nil at the start. }
function PreviousInDocument(Node: TXmlNode): TXmlNode;
begin
  if Node.PreviousSibling <> nil then
  begin
    Result := Node.PreviousSibling;
    while Result.LastChild <> nil do
      Result := Result.LastChild;
  end
  else
    Result := Node.ParentNode;
end;

procedure CollectAxis(Node: TXmlNode; Axis: TXPathAxis; const Test: TXPathNodeTest;
  Environment: TXPathEnvironment; var Found: TXmlNodeArray; var Count: Integer);
var
  Current, Start: TXmlNode;
  Index: Integer;
  Element: TXmlElement;
  Namespaces: TXmlNodeArray;
  Ancestors: array of TXmlNode;
  IsAncestor: Boolean;
begin
  case Axis of
    axSelf:
      if Passes(Node, Axis, Test) then
        Add(Node, Found, Count);
    axChild:
      if not (Node is TXmlAttribute) and not (Node is TXmlNamespaceNode) then
      begin
        Current := Node.FirstChild;
        while Current <> nil do
        begin
          if InTree(Current) and Passes(Current, Axis, Test) then
            Add(Current, Found, Count);
          Current := Current.NextSibling;
        end;
      end;
    axDescendant, axDescendantOrSelf:
      begin
        if (Axis = axDescendantOrSelf) and Passes(Node, Axis, Test) then
          Add(Node, Found, Count);
        if not (Node is TXmlAttribute) and not (Node is TXmlNamespaceNode) then
          CollectDescendants(Node, Axis, Test, Found, Count);
      end;
    axParent:
      begin
        Current := XPathParent(Node);
        if (Current <> nil) and Passes(Current, Axis, Test) then
          Add(Current, Found, Count);
      end;
    axAncestor, axAncestorOrSelf:
      begin
        if Axis = axAncestorOrSelf then
          Current := Node
        else
          Current := XPathParent(Node);
        while Current <> nil do
        begin
          if Passes(Current, Axis, Test) then
            Add(Current, Found, Count);
          Current := XPathParent(Current);
        end;
      end;
    axFollowingSibling:
      if not (Node is TXmlAttribute) and not (Node is TXmlNamespaceNode) then
      begin
        Current := Node.NextSibling;
        while Current <> nil do
        begin
          if InTree(Current) and Passes(Current, Axis, Test) then
            Add(Current, Found, Count);
          Current := Current.NextSibling;
        end;
      end;
    axPrecedingSibling:
      if not (Node is TXmlAttribute) and not (Node is TXmlNamespaceNode) then
      begin
        Current := Node.PreviousSibling;
        while Current <> nil do
        begin
          if InTree(Current) and Passes(Current, Axis, Test) then
            Add(Current, Found, Count);
          Current := Current.PreviousSibling;
        end;
      end;
    axFollowing:
      begin
        if (Node is TXmlAttribute) or (Node is TXmlNamespaceNode) then
        begin
          Start := XPathParent(Node);
          if Start = nil then
            Exit;
          Current := NextInDocument(Start, False);
        end
        else
          Current := NextInDocument(Node, True);
        while Current <> nil do
        begin
          if InTree(Current) and Passes(Current, Axis, Test) then
            Add(Current, Found, Count);
          Current := NextInDocument(Current, False);
        end;
      end;
    axPreceding:
      begin
        Start := Node;
        if (Node is TXmlAttribute) or (Node is TXmlNamespaceNode) then
          Start := XPathParent(Node);
        if Start = nil then
          Exit;
        Ancestors := nil;
        Current := Start.ParentNode;
        while Current <> nil do
        begin
          SetLength(Ancestors, Length(Ancestors) + 1);
          Ancestors[High(Ancestors)] := Current;
          Current := Current.ParentNode;
        end;
        Current := PreviousInDocument(Start);
        while Current <> nil do
        begin
          IsAncestor := False;
          for Index := 0 to High(Ancestors) do
            if Ancestors[Index] = Current then
            begin
              IsAncestor := True;
              Break;
            end;
          if not IsAncestor and InTree(Current) and Passes(Current, Axis, Test) then
            Add(Current, Found, Count);
          Current := PreviousInDocument(Current);
        end;
      end;
    axAttribute:
      if Node is TXmlElement then
      begin
        Element := TXmlElement(Node);
        for Index := 0 to Element.AttributeCount - 1 do
          if not Element.Attributes[Index].IsNamespaceDeclaration and
            Passes(Element.Attributes[Index], Axis, Test) then
            Add(Element.Attributes[Index], Found, Count);
      end;
    axNamespace:
      if (Node is TXmlElement) and (Environment <> nil) then
      begin
        Namespaces := Environment.NamespaceNodes(TXmlElement(Node));
        for Index := 0 to High(Namespaces) do
          if Passes(Namespaces[Index], Axis, Test) then
            Add(Namespaces[Index], Found, Count);
      end;
  end;
end;

end.
