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
  XPath 1.0 location paths (section 2): a step's axis, node test and
  predicates, a path of steps from the root or the context node, and a
  filter expression (a primary expression with predicates) a path may
  start from. A step's predicates count positions along its axis
  (reverse axes count backwards); each step's result is put in document
  order without duplicates.
}
unit Web.Dom.XPath.Steps;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom,
  Web.Dom.XPath.Values;

type
  TXPathAxis = (AxisAncestor, AxisAncestorOrSelf, AxisAttribute, AxisChild, AxisDescendant, AxisDescendantOrSelf,
    AxisFollowing, AxisFollowingSibling, AxisParent, AxisPreceding, AxisPrecedingSibling, AxisSelf);

  TXPathNodeTest = (TestName, TestAnyName, TestPrefixAny, TestNode, TestText, TestComment,
    TestProcessingInstruction);

  TXPathPredicates = array of TXPathExpr;

  TXPathStep = class
  public
    Axis: TXPathAxis;
    Test: TXPathNodeTest;
    { The name tested (TestName), the prefix (TestPrefixAny), the target
      (TestProcessingInstruction with a literal). }
    Name: string;
    Predicates: TXPathPredicates;
    destructor Destroy; override;
    { The nodes the step selects from Node, in document order. }
    function Select(constref Node: TXPathNode): TXPathNodes;
  end;

  TXPathSteps = array of TXPathStep;

  { A location path, or a filter expression followed by steps
    ("(//a)[1]/b", "id('x')//c"). }
  TXPathPathExpr = class(TXPathExpr)
  public
    { nil: the path starts at the root (Absolute) or the context node. }
    Start: TXPathExpr;
    Absolute: Boolean;
    Steps: TXPathSteps;
    destructor Destroy; override;
    function Evaluate(constref Context: TXPathContext): TXPathValue; override;
  end;

  { A primary expression with predicates. }
  TXPathFilterExpr = class(TXPathExpr)
  public
    Primary: TXPathExpr;
    Predicates: TXPathPredicates;
    destructor Destroy; override;
    function Evaluate(constref Context: TXPathContext): TXPathValue; override;
  end;

const
  AxisNames: array[TXPathAxis] of string = ('ancestor', 'ancestor-or-self', 'attribute', 'child', 'descendant',
    'descendant-or-self', 'following', 'following-sibling', 'parent', 'preceding', 'preceding-sibling', 'self');

{ Keeps the nodes each predicate holds for in turn; Reverse: positions
  count from the end (a reverse axis, nodes in document order). }
procedure ApplyPredicates(var Nodes: TXPathNodes; const Predicates: TXPathPredicates; Reverse: Boolean);

implementation

uses
  Web.Atoms;

procedure FreePredicates(var Predicates: TXPathPredicates);
var
  Index: Integer;
begin
  for Index := 0 to High(Predicates) do
    Predicates[Index].Free;
  Predicates := nil;
end;

destructor TXPathStep.Destroy;
begin
  FreePredicates(Predicates);
  inherited Destroy;
end;

function LocalNameOf(constref Node: TXPathNode): string;
begin
  if Node.Attribute >= 0 then
    Result := NameOfAtom(TElement(Node.Node).AttributeAt(Node.Attribute)^.LocalName)
  else if Node.Node.NodeType = NodeTypeElement then
    Result := TElement(Node.Node).LocalName
  else if Node.Node.NodeType = NodeTypeProcessingInstruction then
    Result := TProcessingInstruction(Node.Node).Target
  else
    Result := '';
end;

function Matches(Step: TXPathStep; constref Node: TXPathNode): Boolean;
var
  Principal: Boolean;
  Name: string;
begin
  { The principal node type: attributes on the attribute axis, elements
    elsewhere. }
  if Step.Axis = AxisAttribute then
    Principal := Node.Attribute >= 0
  else
    Principal := (Node.Attribute < 0) and (Node.Node.NodeType = NodeTypeElement);
  case Step.Test of
    TestNode: Result := True;
    TestText: Result := (Node.Attribute < 0) and (Node.Node.NodeType in [NodeTypeText, NodeTypeCDataSection]);
    TestComment: Result := (Node.Attribute < 0) and (Node.Node.NodeType = NodeTypeComment);
    TestProcessingInstruction:
      Result := (Node.Attribute < 0) and (Node.Node.NodeType = NodeTypeProcessingInstruction) and
        ((Step.Name = '') or (TProcessingInstruction(Node.Node).Target = Step.Name));
    TestAnyName, TestPrefixAny: Result := Principal;
  else
    begin
      Result := False;
      if not Principal then
        Exit;
      Name := LocalNameOf(Node);
      { HTML elements and their attributes match in any case. }
      if (Node.Attribute >= 0) or TElement(Node.Node).IsHtml then
        Result := SameText(Name, Step.Name)
      else
        Result := Name = Step.Name;
    end;
  end;
end;

procedure Add(var Nodes: TXPathNodes; var Count: Integer; constref Node: TXPathNode); inline;
begin
  if Count = Length(Nodes) then
    SetLength(Nodes, Count * 2 + 8);
  Nodes[Count] := Node;
  Inc(Count);
end;

procedure AddIf(Step: TXPathStep; var Nodes: TXPathNodes; var Count: Integer; Node: TNode); inline;
var
  Candidate: TXPathNode;
begin
  Candidate := XPathNodeOf(Node);
  if Matches(Step, Candidate) then
    Add(Nodes, Count, Candidate);
end;

{ The next node in document order within Root's subtree (nil at its end). }
function NextInTree(Node, Root: TNode): TNode;
begin
  if Node.FirstChild <> nil then
    Exit(Node.FirstChild);
  while (Node <> nil) and (Node <> Root) do
  begin
    if Node.NextSibling <> nil then
      Exit(Node.NextSibling);
    Node := Node.ParentNode;
  end;
  Result := nil;
end;

function RootOf(Node: TNode): TNode;
begin
  Result := Node;
  while Result.ParentNode <> nil do
    Result := Result.ParentNode;
end;

{ Collects the axis's matching nodes in document order. }
function TXPathStep.Select(constref Node: TXPathNode): TXPathNodes;
var
  Count, Index: Integer;
  Walk, Root, Owner: TNode;
  Swap: TXPathNode;
begin
  Result := nil;
  Count := 0;
  Owner := Node.Node;
  case Axis of
    AxisSelf:
      if Matches(Self, Node) then
        Add(Result, Count, Node);
    AxisAttribute:
      if (Node.Attribute < 0) and (Owner.NodeType = NodeTypeElement) then
        for Index := 0 to TElement(Owner).AttributeCount - 1 do
          if Matches(Self, XPathNodeOf(Owner, Index)) then
            Add(Result, Count, XPathNodeOf(Owner, Index));
    AxisParent:
      if Node.Attribute >= 0 then
        AddIf(Self, Result, Count, Owner)
      else if Owner.ParentNode <> nil then
        AddIf(Self, Result, Count, Owner.ParentNode);
    AxisAncestor, AxisAncestorOrSelf:
      begin
        if Axis = AxisAncestorOrSelf then
          if Matches(Self, Node) then
            Add(Result, Count, Node);
        if Node.Attribute >= 0 then
          Walk := Owner
        else
          Walk := Owner.ParentNode;
        while Walk <> nil do
        begin
          AddIf(Self, Result, Count, Walk);
          Walk := Walk.ParentNode;
        end;
      end;
    AxisChild:
      if Node.Attribute < 0 then
      begin
        Walk := Owner.FirstChild;
        while Walk <> nil do
        begin
          AddIf(Self, Result, Count, Walk);
          Walk := Walk.NextSibling;
        end;
      end;
    AxisDescendant, AxisDescendantOrSelf:
      begin
        if Axis = AxisDescendantOrSelf then
          if Matches(Self, Node) then
            Add(Result, Count, Node);
        if Node.Attribute < 0 then
        begin
          Walk := NextInTree(Owner, Owner);
          while Walk <> nil do
          begin
            AddIf(Self, Result, Count, Walk);
            Walk := NextInTree(Walk, Owner);
          end;
        end;
      end;
    AxisFollowingSibling, AxisPrecedingSibling:
      if Node.Attribute < 0 then
      begin
        if Axis = AxisFollowingSibling then
          Walk := Owner.NextSibling
        else
          Walk := Owner.PreviousSibling;
        while Walk <> nil do
        begin
          AddIf(Self, Result, Count, Walk);
          if Axis = AxisFollowingSibling then
            Walk := Walk.NextSibling
          else
            Walk := Walk.PreviousSibling;
        end;
      end;
    AxisFollowing:
      begin
        { After the node's subtree (an attribute: its element's children
          come after it too). }
        if Node.Attribute >= 0 then
          Walk := NextInTree(Owner, nil)
        else
        begin
          Walk := Owner;
          while (Walk <> nil) and (Walk.NextSibling = nil) do
            Walk := Walk.ParentNode;
          if Walk <> nil then
            Walk := Walk.NextSibling;
        end;
        while Walk <> nil do
        begin
          AddIf(Self, Result, Count, Walk);
          Walk := NextInTree(Walk, nil);
        end;
      end;
    AxisPreceding:
      begin
        { Before the node, not its ancestors. }
        Root := RootOf(Owner);
        Walk := Root;
        while (Walk <> nil) and (Walk <> Owner) do
        begin
          if (Walk.CompareDocumentPosition(Owner) and DocumentPositionContainedBy) = 0 then
            AddIf(Self, Result, Count, Walk);
          Walk := NextInTree(Walk, Root);
        end;
      end;
  end;
  SetLength(Result, Count);
  { The reverse axes collected backwards. }
  if Axis in [AxisAncestor, AxisAncestorOrSelf, AxisPrecedingSibling] then
    for Index := 0 to Count div 2 - 1 do
    begin
      Swap := Result[Index];
      Result[Index] := Result[Count - 1 - Index];
      Result[Count - 1 - Index] := Swap;
    end;
end;

procedure ApplyPredicates(var Nodes: TXPathNodes; const Predicates: TXPathPredicates; Reverse: Boolean);
var
  Predicate, Index, Count: Integer;
  Context: TXPathContext;
  Value: TXPathValue;
  Keep: Boolean;
begin
  for Predicate := 0 to High(Predicates) do
  begin
    Count := 0;
    for Index := 0 to High(Nodes) do
    begin
      Context.Node := Nodes[Index];
      Context.Size := Length(Nodes);
      if Reverse then
        Context.Position := Length(Nodes) - Index
      else
        Context.Position := Index + 1;
      Value := Predicates[Predicate].Evaluate(Context);
      if Value.Kind = XPathNumber then
        Keep := Value.Number = Context.Position
      else
        Keep := XPathToBoolean(Value);
      if Keep then
      begin
        Nodes[Count] := Nodes[Index];
        Inc(Count);
      end;
    end;
    SetLength(Nodes, Count);
  end;
end;

destructor TXPathPathExpr.Destroy;
var
  Index: Integer;
begin
  Start.Free;
  for Index := 0 to High(Steps) do
    Steps[Index].Free;
  inherited Destroy;
end;

function TXPathPathExpr.Evaluate(constref Context: TXPathContext): TXPathValue;
var
  Current, Next, Selected: TXPathNodes;
  StepIndex, Index, Count, Item: Integer;
  Step: TXPathStep;
begin
  if Start <> nil then
  begin
    Result := Start.Evaluate(Context);
    if Length(Steps) = 0 then
      Exit;
    if Result.Kind <> XPathNodeSet then
      raise EXPathError.Create('XPath: a path step after something that is not a node-set');
    Current := Result.Nodes;
  end
  else if Absolute then
  begin
    SetLength(Current, 1);
    Current[0] := XPathNodeOf(RootOf(Context.Node.Node));
  end
  else
  begin
    SetLength(Current, 1);
    Current[0] := Context.Node;
  end;
  for StepIndex := 0 to High(Steps) do
  begin
    Step := Steps[StepIndex];
    Next := nil;
    Count := 0;
    for Index := 0 to High(Current) do
    begin
      Selected := Step.Select(Current[Index]);
      if Length(Step.Predicates) > 0 then
        ApplyPredicates(Selected, Step.Predicates,
          Step.Axis in [AxisAncestor, AxisAncestorOrSelf, AxisPreceding, AxisPrecedingSibling]);
      for Item := 0 to High(Selected) do
        Add(Next, Count, Selected[Item]);
    end;
    SetLength(Next, Count);
    { One context node gives its nodes in order already. }
    if Length(Current) > 1 then
      SortNodes(Next);
    Current := Next;
  end;
  Result := NodeSetValue(Current);
end;

destructor TXPathFilterExpr.Destroy;
begin
  Primary.Free;
  FreePredicates(Predicates);
  inherited Destroy;
end;

function TXPathFilterExpr.Evaluate(constref Context: TXPathContext): TXPathValue;
begin
  Result := Primary.Evaluate(Context);
  if Length(Predicates) = 0 then
    Exit;
  if Result.Kind <> XPathNodeSet then
    raise EXPathError.Create('XPath: a predicate on something that is not a node-set');
  ApplyPredicates(Result.Nodes, Predicates, False);
end;

end.
