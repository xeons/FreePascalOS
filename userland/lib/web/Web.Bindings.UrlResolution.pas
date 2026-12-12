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
  URLs of a document (HTML Standard): its URL (about:blank when it has
  none), its base URL (the first base element with an href, resolved
  against the document's URL) and "encoding-parsing a URL" against it,
  with libhttp's URL parser.
}
unit Web.Bindings.UrlResolution;

{$mode objfpc}
{$H+}

interface

uses
  Url.Records,
  Url.Parser,
  Web.Atoms,
  Web.Namespaces,
  Web.Dom;

{ The document's URL, about:blank when it has none. }
function DocumentUrlText(Document: TDocument): string;
function DocumentBaseUrl(Document: TDocument; out Base: TUrlRecord): Boolean;
{ Text parsed against the document's base URL, a query in the document's
  encoding ("encoding-parsing a URL"). }
function ResolveUrl(Document: TDocument; const Text: string; out Url: TUrlRecord): Boolean;
{ The serialization of Text resolved, or '' when it is not a URL. }
function ResolveUrlText(Document: TDocument; const Text: string; out Resolved: string): Boolean;

implementation

uses
  Web.Encoding.Encoders;

function DocumentUrlText(Document: TDocument): string;
begin
  { No document attached yet (a realm read at its start): a window's
    first document is about:blank. }
  if Document = nil then
    Exit('about:blank');
  Result := Document.Url;
  if Result = '' then
    Result := 'about:blank';
end;

{ The walk is kept until a base element comes, goes or changes its
  href (TDocument.BaseGeneration): a page resolving many URLs walked its
  whole document for each. The generation counts from 1 once moved, so
  a cache generation of 0 means none. }
function FirstBaseHref(Document: TDocument): TElement;
var
  Node: TNode;
begin
  if (Document.CachedBaseGeneration <> 0) and (Document.CachedBaseGeneration = Document.BaseGeneration + 1) then
    Exit(Document.CachedBaseElement);
  Result := nil;
  Node := Document.FirstChild;
  while Node <> nil do
  begin
    if (Node.NodeType = NodeTypeElement) and TElement(Node).IsHtmlElement(AtomBase) and
      TElement(Node).HasAttributeAtom(AtomHref) then
    begin
      Result := TElement(Node);
      Break;
    end;
    Node := Node.NextInTree(Document);
  end;
  Document.CachedBaseElement := Result;
  {$push}{$R-}{$Q-}
  Document.CachedBaseGeneration := Document.BaseGeneration + 1;
  {$pop}
end;

function DocumentBaseUrl(Document: TDocument; out Base: TUrlRecord): Boolean;
var
  BaseElement: TElement;
  DocumentUrl: TUrlRecord;
begin
  if not ParseUrl(DocumentUrlText(Document), DocumentUrl) then
    DocumentUrl := EmptyUrl;
  BaseElement := FirstBaseHref(Document);
  if (BaseElement <> nil) and ParseUrl(BaseElement.AttributeValueOf(AtomHref), @DocumentUrl, Base) then
    Exit(True);
  Base := DocumentUrl;
  Result := DocumentUrl.Scheme <> '';
end;

function ResolveUrl(Document: TDocument; const Text: string; out Url: TUrlRecord): Boolean;
var
  Base: TUrlRecord;
begin
  if DocumentBaseUrl(Document, Base) then
    Result := ParseUrl(Text, @Base, Url, QueryEncoderFor(Document.CharacterSet))
  else
    Result := ParseUrl(Text, nil, Url, QueryEncoderFor(Document.CharacterSet));
end;

function ResolveUrlText(Document: TDocument; const Text: string; out Resolved: string): Boolean;
var
  Url: TUrlRecord;
begin
  Result := ResolveUrl(Document, Text, Url);
  if Result then
    Resolved := SerializeUrl(Url)
  else
    Resolved := '';
end;

end.
