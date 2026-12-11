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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (contentscript-extra.js: PSelector and its tasks).
}

{
  Procedural selectors run against a DOM (uBO's PSelector): the nodes of
  the starting CSS, then each task turns the nodes so far into the next
  ones. What the DOM alone cannot tell (computed styles, media queries,
  the page's path, script properties) the environment answers; without
  a page (HTML filters, before parsing is done) its defaults answer
  "no". ":xpath()" runs libweb's XPath 1.0 (Web.Dom.XPath) anywhere.
}
unit WebView.ProceduralSelectors;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom,
  Web.Bindings.Selectors,
  WebView.ProceduralCompiler;

type
  TProceduralEnvironment = class
  public
    { The computed value of Prop on Element ('' when unknown); Pseudo
      '' or '::before'/'::after'. }
    function ComputedValue(Element: TElement; const Prop, Pseudo: string): string; virtual;
    function MediaMatches(const Query: string): Boolean; virtual;
    { The page's path and query (matches-path). }
    function PathAndQuery: string; virtual;
    { The nodes of an XPath expression from Context. }
    function EvaluateXPath(const Expression: string; Context: TNode): TNodeArray; virtual;
    { matches-prop: the page's script value at Path (names joined by
      dots) from Element, as text; False when the walk meets undefined
      or null before its end, or ends on undefined. }
    function PropertyValue(Element: TElement; const Path: string; out Value: string): Boolean; virtual;
  end;

{ The nodes Selector picks under Root (a document or element). }
function ExecProceduralSelector(Selector: TProceduralSelector; Root: TNode;
  Environment: TProceduralEnvironment): TNodeArray;
{ Whether Selector picks anything under Root (uBO's PSelector.test). }
function TestProceduralSelector(Selector: TProceduralSelector; Root: TNode;
  Environment: TProceduralEnvironment): Boolean;
{ :remove(), :remove-attr(), :remove-class() on Nodes. }
procedure ApplyRemovalAction(Selector: TProceduralSelector; const Nodes: TNodeArray);
{ The path and query of a URL (for PathAndQuery). }
function PathAndQueryOfUrl(const Url: string): string;

implementation

uses
  Web.Dom.XPath;

function TProceduralEnvironment.ComputedValue(Element: TElement; const Prop, Pseudo: string): string;
begin
  Result := '';
end;

function TProceduralEnvironment.MediaMatches(const Query: string): Boolean;
begin
  Result := False;
end;

function TProceduralEnvironment.PathAndQuery: string;
begin
  Result := '';
end;

function TProceduralEnvironment.PropertyValue(Element: TElement; const Path: string; out Value: string): Boolean;
begin
  Value := '';
  Result := False;
end;

function TProceduralEnvironment.EvaluateXPath(const Expression: string; Context: TNode): TNodeArray;
begin
  Result := XPathNodes(Expression, Context);
end;

function PathAndQueryOfUrl(const Url: string): string;
var
  Start, Index: Integer;
begin
  Result := '';
  Start := Pos('://', Url);
  if Start = 0 then
    Exit;
  Index := Start + 3;
  while (Index <= Length(Url)) and not (Url[Index] in ['/', '?', '#']) do
    Inc(Index);
  Result := Copy(Url, Index, MaxInt);
  Start := Pos('#', Result);
  if Start > 0 then
    SetLength(Result, Start - 1);
  if (Result = '') or (Result[1] <> '/') then
    Result := '/' + Result;
end;

procedure Push(var Output: TNodeArray; var Count: Integer; Node: TNode);
begin
  if Count = Length(Output) then
    SetLength(Output, Count * 2 + 8);
  Output[Count] := Node;
  Inc(Count);
end;

procedure PushAll(var Output: TNodeArray; var Count: Integer; const Nodes: TNodeArray);
var
  Index: Integer;
begin
  for Index := 0 to High(Nodes) do
    Push(Output, Count, Nodes[Index]);
end;

function SafeQuery(Root: TNode; const Selectors: string): TNodeArray;
begin
  try
    Result := QuerySelectorAll(Root, Selectors);
  except
    Result := nil;
  end;
end;

{ uBO's PSelectorSpathTask.qsa: "+ x", "~ x" or ":x" relative to Node,
  through its parent and its position. }
function SiblingQuery(Node: TNode; const Selector: string): TNodeArray;
var
  Parent: TElement;
  Position: Integer;
  Sibling: TElement;
begin
  Result := nil;
  Parent := Node.ParentElement;
  if (Parent = nil) or not (Node is TElement) then
    Exit;
  Position := 1;
  Sibling := TElement(Node).PreviousElementSibling;
  while Sibling <> nil do
  begin
    Inc(Position);
    Sibling := Sibling.PreviousElementSibling;
  end;
  Result := SafeQuery(Parent, ':scope > :nth-child(' + IntToStr(Position) + ')' + Selector);
end;

function SpathQuery(Node: TNode; const Spath: string): TNodeArray;
var
  Trimmed: string;
begin
  Trimmed := TrimLeft(Spath);
  if Trimmed = '' then
    Exit(nil);
  if Trimmed[1] in ['+', '~', ':'] then
    Exit(SiblingQuery(Node, Trimmed));
  if Trimmed[1] = '>' then
    Exit(SafeQuery(Node, ':scope ' + Trimmed));
  Result := SafeQuery(Node, Trimmed);
end;

function Prime(Selector: TProceduralSelector; Input: TNode): TNodeArray;
var
  Text: string;
begin
  Result := nil;
  Text := Selector.Selector;
  if Text = '' then
  begin
    SetLength(Result, 1);
    Result[0] := Input;
    Exit;
  end;
  if not (Input is TDocument) then
  begin
    Text := TrimLeft(Text);
    if Text[1] in ['+', '~'] then
      Exit(SiblingQuery(Input, Text));
    if Text[1] = '>' then
      Exit(SafeQuery(Input, ':scope ' + Text));
  end;
  Result := SafeQuery(Input, Text);
end;

function TextLength(const Text: string): Integer;
var
  Index: Integer;
begin
  { Characters, as script counts them (UTF-16 units, near enough). }
  Result := 0;
  for Index := 1 to Length(Text) do
    if (Ord(Text[Index]) and $C0) <> $80 then
      Inc(Result);
end;

procedure TransposeAttributes(constref Task: TProceduralTask; Element: TElement; var Output: TNodeArray;
  var Count: Integer);
var
  Names: TStringArray;
  Index: Integer;
begin
  Names := Element.GetAttributeNames;
  for Index := 0 to High(Names) do
    if Task.Pattern.Matches(Names[Index]) and Task.ValuePattern.Matches(Element.GetAttribute(Names[Index])) then
    begin
      Push(Output, Count, Element);
      Exit;
    end;
end;

procedure TransposeUpward(constref Task: TProceduralTask; Node: TNode; var Output: TNodeArray; var Count: Integer);
var
  Parent: TElement;
  Steps: Integer;
begin
  if Task.Text <> '' then
  begin
    Parent := Node.ParentElement;
    if Parent = nil then
      Exit;
    try
      Parent := ElementClosest(Parent, Task.Text);
    except
      Parent := nil;
    end;
    if Parent <> nil then
      Push(Output, Count, Parent);
    Exit;
  end;
  Steps := Task.Number;
  while Steps > 0 do
  begin
    Node := Node.ParentElement;
    if Node = nil then
      Exit;
    Dec(Steps);
  end;
  Push(Output, Count, Node);
end;

procedure Transpose(constref Task: TProceduralTask; Node: TNode; Environment: TProceduralEnvironment;
  var Output: TNodeArray; var Count: Integer);
var
  Shadow: TShadowRoot;
  Text: string;
  Found: TNodeArray;
  Index: Integer;
begin
  case Task.Kind of
    TaskHasText:
      if Task.Pattern.Matches(Node.TextContent) then
        Push(Output, Count, Node);
    TaskIf:
      if TestProceduralSelector(Task.Nested, Node, Environment) then
        Push(Output, Count, Node);
    TaskIfNot:
      if not TestProceduralSelector(Task.Nested, Node, Environment) then
        Push(Output, Count, Node);
    TaskMatchesAttr:
      if Node is TElement then
        TransposeAttributes(Task, TElement(Node), Output, Count);
    TaskMatchesCss:
      if (Node is TElement) and Task.Pattern.Matches(Environment.ComputedValue(TElement(Node), Task.Text,
        Task.Pseudo)) then
        Push(Output, Count, Node);
    TaskMatchesMedia:
      if Environment.MediaMatches(Task.Text) then
        Push(Output, Count, Node);
    TaskMatchesPath:
      if Task.Pattern.Matches(Environment.PathAndQuery) then
        Push(Output, Count, Node);
    TaskMinTextLength:
      if TextLength(Node.TextContent) >= Task.Number then
        Push(Output, Count, Node);
    TaskShadow:
      if Node is TElement then
      begin
        Shadow := TElement(Node).ShadowRoot;
        if Shadow <> nil then
          PushAll(Output, Count, SafeQuery(Shadow, Task.Text));
      end;
    TaskSpath:
      PushAll(Output, Count, SpathQuery(Node, Task.Text));
    TaskUpward:
      TransposeUpward(Task, Node, Output, Count);
    TaskWatchAttr:
      Push(Output, Count, Node);
    TaskXpath:
      begin
        Found := Environment.EvaluateXPath(Task.Text, Node);
        for Index := High(Found) downto 0 do
          if Found[Index] is TElement then
            Push(Output, Count, Found[Index]);
      end;
    TaskMatchesProp:
      { uBO: without a value the property has to be defined; with one,
        its text has to match. }
      if (Node is TElement) and Environment.PropertyValue(TElement(Node), Task.Text, Text) then
        if (Task.ValuePattern.Literal = '') and (Task.ValuePattern.Regex = nil) and
           not Task.ValuePattern.MatchesAll or Task.ValuePattern.Matches(Text) then
          Push(Output, Count, Node);
  else
    { TaskVoid: nothing. }
  end;
end;

function IsNonVisual(Element: TElement): Boolean;
var
  Name: string;
begin
  Name := Element.LocalName;
  Result := (Name = 'head') or (Name = 'link') or (Name = 'meta') or (Name = 'script') or (Name = 'style');
end;

function IndexOfNode(const Nodes: TNodeArray; Count: Integer; Node: TNode): Integer;
begin
  for Result := 0 to Count - 1 do
    if Nodes[Result] = Node then
      Exit;
  Result := -1;
end;

{ uBO's PSelectorOthersTask: every visual element but the targets, their
  ancestors and their descendants. }
function OthersOf(const Nodes: TNodeArray): TNodeArray;
var
  Targets, Keep, Discard: TNodeArray;
  TargetCount, KeepCount, DiscardCount, Index, Other: Integer;
  Node, Body, Head: TNode;
  Sibling: TElement;
  Contained: Boolean;
begin
  Targets := nil;
  TargetCount := 0;
  for Index := 0 to High(Nodes) do
  begin
    Contained := False;
    Other := 0;
    while Other < TargetCount do
    begin
      if Targets[Other].Contains(Nodes[Index]) then
      begin
        Contained := True;
        Break;
      end;
      if Nodes[Index].Contains(Targets[Other]) then
      begin
        Targets[Other] := Targets[TargetCount - 1];
        Dec(TargetCount);
        Continue;
      end;
      Inc(Other);
    end;
    if not Contained then
      Push(Targets, TargetCount, Nodes[Index]);
  end;
  Result := nil;
  if TargetCount = 0 then
    Exit;
  Body := Targets[0].NodeDocument.Body;
  Head := Targets[0].NodeDocument.Head;
  Keep := nil;
  KeepCount := 0;
  Discard := nil;
  DiscardCount := 0;
  for Index := 0 to TargetCount - 1 do
    Push(Keep, KeepCount, Targets[Index]);
  for Index := 0 to TargetCount - 1 do
  begin
    Node := Targets[Index];
    while (Node <> nil) and (Node <> Body) and (Node <> Head) and (Node is TElement) do
    begin
      if IndexOfNode(Keep, KeepCount, Node) < 0 then
        Push(Keep, KeepCount, Node);
      Other := IndexOfNode(Discard, DiscardCount, Node);
      if Other >= 0 then
      begin
        Discard[Other] := Discard[DiscardCount - 1];
        Dec(DiscardCount);
      end;
      Sibling := TElement(Node).PreviousElementSibling;
      while Sibling <> nil do
      begin
        if not IsNonVisual(Sibling) and (IndexOfNode(Keep, KeepCount, Sibling) < 0) and
          (IndexOfNode(Discard, DiscardCount, Sibling) < 0) then
          Push(Discard, DiscardCount, Sibling);
        Sibling := Sibling.PreviousElementSibling;
      end;
      Sibling := TElement(Node).NextElementSibling;
      while Sibling <> nil do
      begin
        if not IsNonVisual(Sibling) and (IndexOfNode(Keep, KeepCount, Sibling) < 0) and
          (IndexOfNode(Discard, DiscardCount, Sibling) < 0) then
          Push(Discard, DiscardCount, Sibling);
        Sibling := Sibling.NextElementSibling;
      end;
      Node := Node.ParentElement;
    end;
  end;
  Result := Copy(Discard, 0, DiscardCount);
end;

function RunTask(constref Task: TProceduralTask; const Nodes: TNodeArray; Environment: TProceduralEnvironment):
  TNodeArray;
var
  Count, Index: Integer;
begin
  if Task.Kind = TaskOthers then
    Exit(OthersOf(Nodes));
  Result := nil;
  Count := 0;
  for Index := 0 to High(Nodes) do
    Transpose(Task, Nodes[Index], Environment, Result, Count);
  SetLength(Result, Count);
end;

function ExecProceduralSelector(Selector: TProceduralSelector; Root: TNode;
  Environment: TProceduralEnvironment): TNodeArray;
var
  Index: Integer;
begin
  Result := Prime(Selector, Root);
  for Index := 0 to High(Selector.Tasks) do
  begin
    if Length(Result) = 0 then
      Break;
    Result := RunTask(Selector.Tasks[Index], Result, Environment);
  end;
end;

function TestProceduralSelector(Selector: TProceduralSelector; Root: TNode;
  Environment: TProceduralEnvironment): Boolean;
var
  Nodes, Output: TNodeArray;
  Index, TaskIndex: Integer;
begin
  Nodes := Prime(Selector, Root);
  for Index := 0 to High(Nodes) do
  begin
    SetLength(Output, 1);
    Output[0] := Nodes[Index];
    for TaskIndex := 0 to High(Selector.Tasks) do
    begin
      Output := RunTask(Selector.Tasks[TaskIndex], Output, Environment);
      if Length(Output) = 0 then
        Break;
    end;
    if Length(Output) <> 0 then
      Exit(True);
  end;
  Result := False;
end;

procedure ApplyRemovalAction(Selector: TProceduralSelector; const Nodes: TNodeArray);
var
  Index, NameIndex: Integer;
  Element: TElement;
  Names: TStringArray;
  Classes: TStringArray;
  Kept: string;
begin
  for Index := 0 to High(Nodes) do
  begin
    if not (Nodes[Index] is TElement) then
      Continue;
    Element := TElement(Nodes[Index]);
    case Selector.Action of
      ActionRemove:
        begin
          Element.Remove;
          Element.TextContent := '';
        end;
      ActionRemoveAttr:
        begin
          Names := Element.GetAttributeNames;
          for NameIndex := 0 to High(Names) do
            if Selector.ActionPattern.Matches(Names[NameIndex]) then
              Element.RemoveAttribute(Names[NameIndex]);
        end;
      ActionRemoveClass:
        begin
          Classes := Element.GetAttribute('class').Split([' ', #9, #10, #12, #13], TStringSplitOptions.ExcludeEmpty);
          Kept := '';
          for NameIndex := 0 to High(Classes) do
            if not Selector.ActionPattern.Matches(Classes[NameIndex]) then
            begin
              if Kept <> '' then
                Kept := Kept + ' ';
              Kept := Kept + Classes[NameIndex];
            end;
          if Kept <> Element.GetAttribute('class') then
            Element.SetAttribute('class', Kept);
        end;
    end;
  end;
end;

end.
