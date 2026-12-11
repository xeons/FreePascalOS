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
  innerText's rendered text collection steps (HTML Standard 3.2.7) over
  an up to date layout: what is not rendered (display: none, a closed
  details' content: no box) gives nothing, text in an element whose
  visibility is not visible gives nothing (its visible descendants
  still count), text has its white space processed as its white-space
  says and its text-transform applied, br gives a line break, table
  cells a tab and rows a line break, a p two required line breaks and
  any other block-level box or caption one. Required line breaks are
  merged and dropped at either end.

  An element that is not rendered itself gives its text content
  (the caller decides: RenderedTextOf answers False).
}
unit Web.Layout.RenderedText;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom,
  Web.Layout.Document;

{ Element's innerText from Layout; False when Element is not being
  rendered (innerText is then its text content). }
function RenderedTextOf(Layout: TDocumentLayout; Element: TElement; out Text: string): Boolean;

implementation

uses
  Css.Keywords,
  Css.PropertyIds,
  Css.ComputedStyle,
  Web.Atoms,
  Web.Style.NodeData,
  Web.Text.Breaking;

type
  TRenderedTextWriter = record
    Output: string;
    { Required line breaks waiting for the next text (the largest wins). }
    PendingBreaks: Integer;
    { A collapsed space waiting for text on the same line. }
    PendingSpace: Boolean;
    AtWordStart: Boolean;
  end;

procedure RequireBreaks(var Writer: TRenderedTextWriter; Count: Integer);
begin
  Writer.PendingSpace := False;
  if Count > Writer.PendingBreaks then
    Writer.PendingBreaks := Count;
end;

procedure FlushBreaks(var Writer: TRenderedTextWriter);
var
  Index: Integer;
begin
  if Writer.PendingBreaks = 0 then
    Exit;
  { Required line breaks at the start are dropped. }
  if Writer.Output <> '' then
    for Index := 1 to Writer.PendingBreaks do
      Writer.Output := Writer.Output + #10;
  Writer.PendingBreaks := 0;
end;

function AtLineStart(const Writer: TRenderedTextWriter): Boolean;
begin
  Result := (Writer.PendingBreaks > 0) or (Writer.Output = '') or
    (Writer.Output[Length(Writer.Output)] = #10);
end;

{ Text as written (preserved white space, a br's line break, a tab). }
procedure WriteText(var Writer: TRenderedTextWriter; const Text: string);
begin
  if Text = '' then
    Exit;
  FlushBreaks(Writer);
  if Writer.PendingSpace then
    Writer.Output := Writer.Output + ' ';
  Writer.PendingSpace := False;
  Writer.Output := Writer.Output + Text;
end;

function IsCollapsibleSpace(Character: Char): Boolean; inline;
begin
  Result := Character in [' ', #9, #10, #12, #13];
end;

{ Text whose white space collapses: each run is one space, none at the
  start of a line, and a run at the end waits (dropped before a line
  break). PreserveBreaks keeps segment breaks (pre-line). }
procedure WriteCollapsedText(var Writer: TRenderedTextWriter; const Text: string; PreserveBreaks: Boolean);
var
  Index, RunStart: Integer;
  SawBreak: Boolean;
begin
  Index := 1;
  while Index <= Length(Text) do
  begin
    if IsCollapsibleSpace(Text[Index]) then
    begin
      SawBreak := False;
      while (Index <= Length(Text)) and IsCollapsibleSpace(Text[Index]) do
      begin
        if Text[Index] = #10 then
          SawBreak := True;
        Inc(Index);
      end;
      if PreserveBreaks and SawBreak then
      begin
        Writer.PendingSpace := False;
        WriteText(Writer, #10);
      end
      else if not AtLineStart(Writer) then
        Writer.PendingSpace := True;
      Continue;
    end;
    RunStart := Index;
    while (Index <= Length(Text)) and not IsCollapsibleSpace(Text[Index]) do
      Inc(Index);
    WriteText(Writer, Copy(Text, RunStart, Index - RunStart));
  end;
end;

function DisplayOf(Style: TCssComputedStyle): TCssKeyword;
begin
  Result := Style.Keyword(cpDisplay);
end;

function IsBlockLevel(Display: TCssKeyword): Boolean;
begin
  Result := Display in [kwBlock, kwFlowRoot, kwTable, kwFlex, kwGrid, kwListItem, kwWebkitBox, kwRunIn,
    kwFlow, kwMath];
end;

{ Whether a later sibling of Node (an element) is rendered with Display. }
function HasLaterSibling(Layout: TDocumentLayout; Node: TNode; Display: TCssKeyword): Boolean;
var
  Sibling: TNode;
  Style: TCssComputedStyle;
begin
  Sibling := Node.NextSibling;
  while Sibling <> nil do
  begin
    if Sibling.NodeType = NodeTypeElement then
    begin
      Style := StyleOf(Sibling);
      if (Style <> nil) and (DisplayOf(Style) = Display) and (Layout.BoxOf(Sibling) <> nil) then
        Exit(True);
    end;
    Sibling := Sibling.NextSibling;
  end;
  Result := False;
end;

{ Whether Row is the last row of its table: no later row beside it, nor
  in a later row group. }
function IsLastRow(Layout: TDocumentLayout; Row: TNode): Boolean;
var
  Group, Sibling, Child: TNode;
  Style: TCssComputedStyle;
begin
  if HasLaterSibling(Layout, Row, kwTableRow) then
    Exit(False);
  Group := Row.ParentNode;
  if (Group = nil) or (StyleOf(Group) = nil) or
    not (DisplayOf(StyleOf(Group)) in [kwTableRowGroup, kwTableHeaderGroup, kwTableFooterGroup]) then
    Exit(True);
  Sibling := Group.NextSibling;
  while Sibling <> nil do
  begin
    Style := StyleOf(Sibling);
    if (Style <> nil) and (DisplayOf(Style) in [kwTableRowGroup, kwTableHeaderGroup, kwTableFooterGroup]) then
    begin
      Child := Sibling.FirstChild;
      while Child <> nil do
      begin
        if (StyleOf(Child) <> nil) and (DisplayOf(StyleOf(Child)) = kwTableRow) and (Layout.BoxOf(Child) <> nil) then
          Exit(False);
        Child := Child.NextSibling;
      end;
    end;
    Sibling := Sibling.NextSibling;
  end;
  Result := True;
end;

procedure CollectChildren(Layout: TDocumentLayout; Parent: TNode; var Writer: TRenderedTextWriter); forward;

procedure CollectText(Layout: TDocumentLayout; Node: TCharacterData; var Writer: TRenderedTextWriter);
var
  Parent: TNode;
  Style: TCssComputedStyle;
  Collapse: TCssKeyword;
  Text: string;
begin
  Parent := Node.ParentNode;
  if (Parent = nil) or (Parent.NodeType <> NodeTypeElement) then
    Exit;
  Style := StyleOf(Parent);
  if (Style = nil) or (Style.Keyword(cpVisibility) <> kwVisible) then
    Exit;
  Text := TransformText(Node.Data, Style.Keyword(cpTextTransform), Writer.AtWordStart);
  Collapse := Style.Keyword(cpWhiteSpaceCollapse);
  if Collapse in [kwCollapse, kwPreserveBreaks] then
  begin
    { Collapsible text that made no box is white space between blocks. }
    if Layout.BoxOf(Node) = nil then
      Exit;
    WriteCollapsedText(Writer, Text, Collapse = kwPreserveBreaks);
  end
  else
    WriteText(Writer, Text);
end;

procedure CollectElement(Layout: TDocumentLayout; Element: TElement; var Writer: TRenderedTextWriter);
var
  Style: TCssComputedStyle;
  Display: TCssKeyword;
  Visible, IsParagraph: Boolean;
begin
  Style := StyleOf(Element);
  if (Style = nil) or Style.IsDisplayNone then
    Exit;
  Display := DisplayOf(Style);
  { Not being rendered (no box, as a closed details' content): nothing. }
  if (Display <> kwContents) and (Layout.BoxOf(Element) = nil) then
    Exit;
  Visible := Style.Keyword(cpVisibility) = kwVisible;
  IsParagraph := Visible and Element.IsHtmlElement(AtomP);
  if Visible and (IsParagraph or IsBlockLevel(Display) or (Display = kwTableCaption)) then
    if IsParagraph then
      RequireBreaks(Writer, 2)
    else
      RequireBreaks(Writer, 1);
  if Visible and Element.IsHtmlElement(AtomBr) then
  begin
    Writer.PendingSpace := False;
    WriteText(Writer, #10);
  end;
  CollectChildren(Layout, Element, Writer);
  if not Visible then
    Exit;
  if (Display = kwTableCell) and HasLaterSibling(Layout, Element, kwTableCell) then
  begin
    Writer.PendingSpace := False;
    WriteText(Writer, #9);
  end
  else if (Display = kwTableRow) and not IsLastRow(Layout, Element) then
  begin
    Writer.PendingSpace := False;
    WriteText(Writer, #10);
  end;
  if IsParagraph then
    RequireBreaks(Writer, 2)
  else if IsBlockLevel(Display) or (Display = kwTableCaption) then
    RequireBreaks(Writer, 1);
end;

procedure CollectChildren(Layout: TDocumentLayout; Parent: TNode; var Writer: TRenderedTextWriter);
var
  Child: TNode;
begin
  Child := Parent.FirstChild;
  while Child <> nil do
  begin
    if Child.IsText then
      CollectText(Layout, TCharacterData(Child), Writer)
    else if Child.NodeType = NodeTypeElement then
      CollectElement(Layout, TElement(Child), Writer);
    Child := Child.NextSibling;
  end;
end;

function RenderedTextOf(Layout: TDocumentLayout; Element: TElement; out Text: string): Boolean;
var
  Style: TCssComputedStyle;
  Writer: TRenderedTextWriter;
begin
  Text := '';
  Style := StyleOf(Element);
  if (Style = nil) or Style.IsDisplayNone then
    Exit(False);
  if (Style.Keyword(cpDisplay) <> kwContents) and (Layout.BoxOf(Element) = nil) then
    Exit(False);
  Writer.Output := '';
  Writer.PendingBreaks := 0;
  Writer.PendingSpace := False;
  Writer.AtWordStart := True;
  CollectChildren(Layout, Element, Writer);
  { Required line breaks and a collapsed space at the end are dropped. }
  Text := Writer.Output;
  Result := True;
end;

end.
