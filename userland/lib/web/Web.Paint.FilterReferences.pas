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
  filter: url(#id) (Filter Effects 1, 13.1): the filter element the
  fragment names in the box's own document, turned into a graph by
  Svg.FilterBuilder for the box's border box (the box's user space has
  its origin at the border box's top left, in CSS pixels, and the
  border box is its bounding box). A reference to something that is not
  a filter element in the document makes the whole filter list do
  nothing (Web.Paint.Builder).
}
unit Web.Paint.FilterReferences;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Svg.FilterGraphs;

{ The graph of the filter Url names for Box; False when it names no
  filter element. }
function FilterGraphFor(Box: TLayoutBox; const Url: string; out Graph: TFilterGraph): Boolean;
{ A frame of another origin (or a sandboxed one) in the box's subtree:
  an SVG filter must not read its pixels, so the box's url() filters are
  not drawn (as Chrome does; WPT's tentative svg-filter-render tests).
  Frames' own frames are not looked into. }
function ContainsForeignFrame(Box: TLayoutBox): Boolean;

implementation

uses
  SysUtils, Url.Records, Url.Parser, Url.Origins, Web.Origins, Web.Atoms, Web.Dom, Web.Style.NodeData,
  Css.ComputedStyle, Svg.FilterBuilder;

type
  { The DOM's elements for the builder. }
  TDomFilterSource = class(TFilterElementSource)
  public
    function IsSvg(Element: TObject): Boolean; override;
    function LocalName(Element: TObject): string; override;
    function HasAttribute(Element: TObject; const Name: string): Boolean; override;
    function Attribute(Element: TObject; const Name: string): string; override;
    function Parent(Element: TObject): TObject; override;
    function FirstChild(Element: TObject): TObject; override;
    function NextSibling(Element: TObject): TObject; override;
    function Style(Element: TObject): TCssComputedStyle; override;
  end;

function TDomFilterSource.IsSvg(Element: TObject): Boolean;
begin
  Result := TElement(Element).IsSvg;
end;

function TDomFilterSource.LocalName(Element: TObject): string;
begin
  Result := TElement(Element).LocalName;
end;

function TDomFilterSource.HasAttribute(Element: TObject; const Name: string): Boolean;
begin
  Result := TElement(Element).HasAttribute(Name);
end;

function TDomFilterSource.Attribute(Element: TObject; const Name: string): string;
begin
  Result := TElement(Element).GetAttribute(Name);
end;

function TDomFilterSource.Parent(Element: TObject): TObject;
begin
  Result := TElement(Element).ParentElement;
end;

function TDomFilterSource.FirstChild(Element: TObject): TObject;
begin
  Result := TElement(Element).FirstElementChild;
end;

function TDomFilterSource.NextSibling(Element: TObject): TObject;
begin
  Result := TElement(Element).NextElementSibling;
end;

function TDomFilterSource.Style(Element: TObject): TCssComputedStyle;
begin
  Result := StyleOf(TElement(Element));
end;

function FindFilterElement(Box: TLayoutBox; const Url: string): TElement;
var
  Node: TNode;
  Document: TDocument;
  Hash: Integer;
  Id, Address: string;
begin
  Result := nil;
  Hash := Pos('#', Url);
  if Hash = 0 then
    Exit;
  Id := Copy(Url, Hash + 1, MaxInt);
  Address := Copy(Url, 1, Hash - 1);
  while (Box <> nil) and (Box.Node = nil) do
    Box := Box.Parent;
  if Box = nil then
    Exit;
  Node := Box.Node;
  Document := Node.NodeDocument;
  if Document = nil then
    Exit;
  { Only the box's own document (a URL that is the document's). }
  if (Address <> '') and (Address <> Document.Url) then
  begin
    Hash := Pos('#', Document.Url);
    if (Hash = 0) or (Address <> Copy(Document.Url, 1, Hash - 1)) then
      Exit;
  end;
  Result := Document.GetElementById(Id);
  if (Result <> nil) and not (Result.IsSvg and (Result.LocalName = 'filter')) then
    Result := nil;
end;

function FilterGraphFor(Box: TLayoutBox; const Url: string; out Graph: TFilterGraph): Boolean;
var
  Filter: TElement;
  Source: TDomFilterSource;
begin
  Graph := Default(TFilterGraph);
  Filter := FindFilterElement(Box, Url);
  if Filter = nil then
    Exit(False);
  Source := TDomFilterSource.Create;
  try
    BuildFilterGraph(Source, Filter, 0, 0, Box.Width, Box.Height, Box.Width, Box.Height, Graph);
  finally
    Source.Free;
  end;
  Result := True;
end;

function IsForeignFrame(Element: TElement): Boolean;
var
  Sandbox, Source: string;
  Document: TDocument;
  Base, Target: TUrlRecord;
begin
  if Element.HasAttribute('sandbox') then
  begin
    Sandbox := ' ' + LowerCase(Element.GetAttribute('sandbox')) + ' ';
    if Pos(' allow-same-origin ', Sandbox) = 0 then
      Exit(True);
  end;
  if Element.HasAttribute('srcdoc') then
    Exit(False);
  Source := Trim(Element.GetAttribute('src'));
  if (Source = '') or (LowerCase(Source) = 'about:blank') then
    Exit(False);
  Document := Element.NodeDocument;
  if (Document = nil) or not ParseUrl(Document.Url, Base) or not ParseUrl(Source, Base, Target) then
    Exit(True);
  Result := not SameOrigin(DocumentOrigin(Document), OriginOfUrl(Target));
end;

function ContainsForeignFrame(Box: TLayoutBox): Boolean;
var
  Child: TLayoutBox;
begin
  if (Box.Node <> nil) and Box.Node.IsElement and TElement(Box.Node).IsHtmlElement(AtomIframe) and
     IsForeignFrame(TElement(Box.Node)) then
    Exit(True);
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if ContainsForeignFrame(Child) then
      Exit(True);
    Child := Child.NextSibling;
  end;
  Result := False;
end;

end.
