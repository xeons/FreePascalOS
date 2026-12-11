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
  A document's style sheet objects, shared by styling (Web.Style.Sheets)
  and script (the CSSOM, Web.Bindings.StyleSheets), which see the same
  TCssStyleSheet: a rule script inserts is in the sheet the styler
  indexes.

  - The sheet of each <style> element, parsed from its text when first
    asked for (by script right after the element was inserted, or by
    the styler) and again when the text or media attribute changed; the
    old sheet goes then, as in the CSSOM.
  - The sheets of <link rel=stylesheet> elements, which the loader's
    resources own: they tell this object (SetLinkSheet).
  - Sheets script made (new CSSStyleSheet()), owned here, and the
    document's adoptedStyleSheets, which come after the others.
  - document.styleSheets in tree order (TreeOrderSheets): the <style>
    and <link> elements are found by walking the document once and kept
    until the tree changes, so a script reading styleSheets.length and
    styleSheets[i] in a loop does not walk the document each time.

  Changes script makes are told to the listeners: a rule appended at
  the end of a sheet (which the style engine may index at once), or the
  sheets' contents otherwise changed (indexed again).
}
unit Web.Style.DocumentSheets;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom, Css.Stylesheets;

type
  TSheetChange = (scContentsChanged, scRuleAppended, scSheetsChanged);
  TSheetChangeListener = procedure(Change: TSheetChange; Sheet: TCssStyleSheet; Rule: TCssRule) of object;
  { A sheet made from a <style> element has @import or @font-face rules
    to load. }
  TSheetParsedEvent = procedure(Sheet: TCssStyleSheet; Owner: TElement) of object;
  { A sheet or rule is taken out of use (freed later, see FRetired):
    whoever loads for it lets go now. }
  TSheetObjectRetiringEvent = procedure(Item: TObject) of object;

  TOwnedSheet = record
    Owner: TElement;
    Sheet: TCssStyleSheet;
    { <style>: the text and media it was parsed from; owned here. }
    Source: string;
    Media: string;
    OwnedHere: Boolean;
  end;

  TCssStyleSheetList = array of TCssStyleSheet;

  TDocumentSheets = class(TDocumentObserver)
  private
    FDocument: TDocument;
    FSheets: array of TOwnedSheet;
    FConstructed: TCssStyleSheetList;
    FAdopted: TCssStyleSheetList;
    FListeners: array of TSheetChangeListener;
    { Sheets and rules taken out of use, freed once the style engine no
      longer refers to them (FreeRetired, after it indexed again). }
    FRetired: array of TObject;
    FOnSheetParsed: TSheetParsedEvent;
    FOnRetiring: TSheetObjectRetiringEvent;
    { The document's <style> and <link> elements in tree order (outside
      templates), found again after the tree changed. }
    FTreeOwners: array of TElement;
    FTreeOwnersValid: Boolean;
    function FindOwner(Element: TElement): Integer;
    procedure FindTreeOwners;
    procedure RemoveAt(Index: Integer);
    procedure RetireSheet(Sheet: TCssStyleSheet);
  public
    procedure Notify(Change: TSheetChange; Sheet: TCssStyleSheet; Rule: TCssRule);
    constructor Create(Document: TDocument);
    destructor Destroy; override;
    { The current sheet of a <style> element (parsed now if its text or
      media changed), nil for one not in the document. }
    function StyleElementSheet(Element: TElement): TCssStyleSheet;
    { A <link>'s sheet from the resources (not owned; nil removes it). }
    procedure SetLinkSheet(Element: TElement; Sheet: TCssStyleSheet);
    function LinkSheet(Element: TElement): TCssStyleSheet;
    { The element whose sheet Sheet is, nil if none (constructed, or an
      imported sheet). }
    function OwnerOf(Sheet: TCssStyleSheet): TElement;
    { A <style> element left the document: its sheet goes. }
    procedure ElementRemoved(Element: TElement);
    { new CSSStyleSheet(): a sheet kept until the document goes. }
    function NewConstructedSheet(const BaseUrl: string): TCssStyleSheet;
    function IsConstructed(Sheet: TCssStyleSheet): Boolean;
    procedure SetAdoptedSheets(const Sheets: TCssStyleSheetList);
    property AdoptedSheets: TCssStyleSheetList read FAdopted;
    { Script changed a sheet's rules. }
    procedure RuleAppended(Sheet: TCssStyleSheet; Rule: TCssRule);
    procedure ContentsChanged(Sheet: TCssStyleSheet);
    { A rule script removed: freed later (see FRetired). }
    procedure RetireRule(Rule: TCssRule);
    { Another object the engine may still refer to (a rule's old
      selectors). }
    procedure RetireObject(Item: TObject);
    { The style engine indexed the sheets again: what was retired goes. }
    procedure FreeRetired;
    procedure AddListener(Listener: TSheetChangeListener);
    procedure RemoveListener(Listener: TSheetChangeListener);
    { The sheets of the document's <style> and <link> elements in tree
      order (document.styleSheets, without the adopted ones). }
    function TreeOrderSheets: TCssStyleSheetList;
    { A <style> leaving the document takes its sheet with it. }
    procedure NodeDisconnected(Node: TNode); override;
    procedure NodeConnected(Node: TNode); override;
    procedure TreeMutated(Target: TNode; const Added, Removed: TNodeArray;
      PreviousSibling, NextSibling: TNode); override;
    property Document: TDocument read FDocument;
    property OnSheetParsed: TSheetParsedEvent read FOnSheetParsed write FOnSheetParsed;
    property OnRetiring: TSheetObjectRetiringEvent read FOnRetiring write FOnRetiring;
  end;

{ A shadow root's adoptedStyleSheets (the sheets are the document's
  constructed ones; the list is kept with the shadow root). Setting
  them tells the document's sheet listeners. }
function ShadowRootAdoptedSheets(Shadow: TShadowRoot): TCssStyleSheetList;
procedure SetShadowRootAdoptedSheets(Shadow: TShadowRoot; const Sheets: TCssStyleSheetList);

{ The document's sheets, made when first asked for (the document frees
  them). }
function DocumentSheetsOf(Document: TDocument): TDocumentSheets;
{ The document's sheets if made, nil otherwise. }
function ExistingDocumentSheets(Document: TDocument): TDocumentSheets;

implementation

uses
  SysUtils, Web.Atoms, Web.Profiling, Css.Parser, Css.MediaQueries, Web.Fetch.Requests, Web.Fetch.CspChecks;

type
  TShadowRootSheets = class
  public
    Adopted: TCssStyleSheetList;
  end;

function ShadowRootAdoptedSheets(Shadow: TShadowRoot): TCssStyleSheetList;
begin
  if Shadow.StyleSheets = nil then
    Result := nil
  else
    Result := TShadowRootSheets(Shadow.StyleSheets).Adopted;
end;

procedure SetShadowRootAdoptedSheets(Shadow: TShadowRoot; const Sheets: TCssStyleSheetList);
begin
  if Shadow.StyleSheets = nil then
    Shadow.StyleSheets := TShadowRootSheets.Create;
  TShadowRootSheets(Shadow.StyleSheets).Adopted := Copy(Sheets);
  DocumentSheetsOf(Shadow.NodeDocument).Notify(scSheetsChanged, nil, nil);
end;

function ExistingDocumentSheets(Document: TDocument): TDocumentSheets;
begin
  Result := TDocumentSheets(Document.StyleSheets);
end;

function DocumentSheetsOf(Document: TDocument): TDocumentSheets;
begin
  Result := TDocumentSheets(Document.StyleSheets);
  if Result = nil then
  begin
    Result := TDocumentSheets.Create(Document);
    Document.StyleSheets := Result;
  end;
end;

constructor TDocumentSheets.Create(Document: TDocument);
begin
  inherited Create;
  FDocument := Document;
  Document.AddObserver(Self);
end;

destructor TDocumentSheets.Destroy;
var
  Index: Integer;
begin
  FDocument.RemoveObserver(Self);
  for Index := 0 to High(FSheets) do
    if FSheets[Index].OwnedHere then
      FSheets[Index].Sheet.Free;
  for Index := 0 to High(FConstructed) do
    FConstructed[Index].Free;
  FreeRetired;
  inherited Destroy;
end;

function TDocumentSheets.FindOwner(Element: TElement): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FSheets) do
    if FSheets[Index].Owner = Element then
      Exit(Index);
  Result := -1;
end;

{ An @font-face rule anywhere in Rules (inside @media and the other
  grouping rules too). }
function HasFontFaces(const Rules: TCssRuleArray): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Rules) do
    if (Rules[Index] is TCssFontFaceRule) or
       ((Rules[Index] is TCssGroupingRule) and HasFontFaces(TCssGroupingRule(Rules[Index]).Rules)) then
      Exit(True);
  Result := False;
end;

procedure TDocumentSheets.RetireSheet(Sheet: TCssStyleSheet);
begin
  if Sheet = nil then
    Exit;
  if Assigned(FOnRetiring) then
    FOnRetiring(Sheet);
  if (Sheet.HostData <> nil) and Assigned(CssHostDataFreed) then
    CssHostDataFreed(Sheet.HostData);
  Sheet.HostData := nil;
  SetLength(FRetired, Length(FRetired) + 1);
  FRetired[High(FRetired)] := Sheet;
end;

procedure TDocumentSheets.RetireRule(Rule: TCssRule);
begin
  if Assigned(FOnRetiring) then
    FOnRetiring(Rule);
  { Its CSSOM object keeps answering until the rule is freed. }
  Rule.Parent := nil;
  SetRuleSheet(Rule, nil);
  SetLength(FRetired, Length(FRetired) + 1);
  FRetired[High(FRetired)] := Rule;
end;

procedure TDocumentSheets.RetireObject(Item: TObject);
begin
  SetLength(FRetired, Length(FRetired) + 1);
  FRetired[High(FRetired)] := Item;
end;

procedure TDocumentSheets.FreeRetired;
var
  Index: Integer;
begin
  for Index := 0 to High(FRetired) do
    FRetired[Index].Free;
  FRetired := nil;
end;

procedure TDocumentSheets.RemoveAt(Index: Integer);
begin
  if FSheets[Index].OwnedHere then
    RetireSheet(FSheets[Index].Sheet);
  FSheets[Index] := FSheets[High(FSheets)];
  SetLength(FSheets, Length(FSheets) - 1);
end;

procedure TDocumentSheets.Notify(Change: TSheetChange; Sheet: TCssStyleSheet; Rule: TCssRule);
var
  Index: Integer;
begin
  for Index := 0 to High(FListeners) do
    FListeners[Index](Change, Sheet, Rule);
end;

function TDocumentSheets.StyleElementSheet(Element: TElement): TCssStyleSheet;
var
  Index, Rule: Integer;
  Source, Media: string;
  HasImports: Boolean;
begin
  Result := nil;
  if not Element.IsConnected then
    Exit;
  Source := DescendantTextContent(Element);
  Media := Element.AttributeValueOf(AtomMedia);
  Index := FindOwner(Element);
  if Index >= 0 then
  begin
    if (FSheets[Index].Source = Source) and (FSheets[Index].Media = Media) then
      Exit(FSheets[Index].Sheet);
    RetireSheet(FSheets[Index].Sheet);
    FSheets[Index].Sheet := nil;
  end;
  { CSP: a style block its document's policies refuse has no sheet
    (asked once per text: the record keeps the nil). }
  if CspBlocksInline(TFetchClient(FDocument.SecurityPolicy), CspInlineStyle, Source, Element.AttributeValueOf(AtomNonce),
    Element) then
  begin
    if Index < 0 then
    begin
      SetLength(FSheets, Length(FSheets) + 1);
      Index := High(FSheets);
      FSheets[Index].Owner := Element;
    end;
    FSheets[Index].Source := Source;
    FSheets[Index].Media := Media;
    FSheets[Index].Sheet := nil;
    Exit(nil);
  end;
  EnterPhase(PhaseStyleSheetParse);
  try
    { No address of its own: its url() values and imports are relative
      to the document's base URL (which <base> may change), found when
      they are fetched. }
    Result := ParseStyleSheet(Source, coAuthor, '');
  finally
    LeavePhase;
  end;
  if Trim(Media) <> '' then
    Result.Media := ParseMediaQueryText(Media);
  if Index < 0 then
  begin
    SetLength(FSheets, Length(FSheets) + 1);
    Index := High(FSheets);
    FSheets[Index].Owner := Element;
  end;
  FSheets[Index].Source := Source;
  FSheets[Index].Media := Media;
  FSheets[Index].Sheet := Result;
  FSheets[Index].OwnedHere := True;
  HasImports := False;
  for Rule := 0 to High(Result.Rules) do
    if Result.Rules[Rule].Kind = rkImport then
      HasImports := True;
  if (HasImports or HasFontFaces(Result.Rules)) and Assigned(FOnSheetParsed) then
    FOnSheetParsed(Result, Element);
end;

procedure TDocumentSheets.SetLinkSheet(Element: TElement; Sheet: TCssStyleSheet);
var
  Index: Integer;
begin
  Index := FindOwner(Element);
  if Index >= 0 then
  begin
    if Sheet = nil then
    begin
      RemoveAt(Index);
      Exit;
    end;
    if FSheets[Index].OwnedHere then
      RetireSheet(FSheets[Index].Sheet);
    FSheets[Index].Sheet := Sheet;
    FSheets[Index].OwnedHere := False;
    Exit;
  end;
  if Sheet = nil then
    Exit;
  SetLength(FSheets, Length(FSheets) + 1);
  FSheets[High(FSheets)].Owner := Element;
  FSheets[High(FSheets)].Sheet := Sheet;
  FSheets[High(FSheets)].OwnedHere := False;
end;

function TDocumentSheets.LinkSheet(Element: TElement): TCssStyleSheet;
var
  Index: Integer;
begin
  Index := FindOwner(Element);
  if (Index < 0) or FSheets[Index].OwnedHere then
    Exit(nil);
  Result := FSheets[Index].Sheet;
end;

function TDocumentSheets.OwnerOf(Sheet: TCssStyleSheet): TElement;
var
  Index: Integer;
begin
  for Index := 0 to High(FSheets) do
    if FSheets[Index].Sheet = Sheet then
      Exit(FSheets[Index].Owner);
  Result := nil;
end;

procedure TDocumentSheets.ElementRemoved(Element: TElement);
var
  Index: Integer;
begin
  Index := FindOwner(Element);
  if (Index >= 0) and FSheets[Index].OwnedHere then
    RemoveAt(Index);
end;

function TDocumentSheets.NewConstructedSheet(const BaseUrl: string): TCssStyleSheet;
begin
  Result := TCssStyleSheet.Create(coAuthor);
  Result.Href := BaseUrl;
  SetLength(FConstructed, Length(FConstructed) + 1);
  FConstructed[High(FConstructed)] := Result;
end;

function TDocumentSheets.IsConstructed(Sheet: TCssStyleSheet): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FConstructed) do
    if FConstructed[Index] = Sheet then
      Exit(True);
  Result := False;
end;

procedure TDocumentSheets.SetAdoptedSheets(const Sheets: TCssStyleSheetList);
begin
  FAdopted := Copy(Sheets);
  Notify(scSheetsChanged, nil, nil);
end;

procedure TDocumentSheets.RuleAppended(Sheet: TCssStyleSheet; Rule: TCssRule);
begin
  Notify(scRuleAppended, Sheet, Rule);
end;

procedure TDocumentSheets.ContentsChanged(Sheet: TCssStyleSheet);
begin
  Notify(scContentsChanged, Sheet, nil);
end;

procedure TDocumentSheets.FindTreeOwners;
var
  Node: TNode;
  Element: TElement;
  Count: Integer;
begin
  Count := 0;
  Node := FDocument.FirstChild;
  while Node <> nil do
  begin
    if Node.IsElement then
    begin
      Element := TElement(Node);
      if Element.IsHtmlElement(AtomTemplate) then
      begin
        Node := Node.NextInTreeSkippingChildren(FDocument);
        Continue;
      end;
      if Element.IsHtmlElement(AtomStyle) or Element.IsHtmlElement(AtomLink) then
      begin
        if Count >= Length(FTreeOwners) then
          SetLength(FTreeOwners, Count * 2 + 8);
        FTreeOwners[Count] := Element;
        Inc(Count);
      end;
    end;
    Node := Node.NextInTree(FDocument);
  end;
  SetLength(FTreeOwners, Count);
  FTreeOwnersValid := True;
end;

function TDocumentSheets.TreeOrderSheets: TCssStyleSheetList;
var
  Index, Count: Integer;
  Element: TElement;
  Sheet: TCssStyleSheet;
begin
  if not FTreeOwnersValid then
    FindTreeOwners;
  Result := nil;
  SetLength(Result, Length(FTreeOwners));
  Count := 0;
  for Index := 0 to High(FTreeOwners) do
  begin
    Element := FTreeOwners[Index];
    if Element.IsHtmlElement(AtomStyle) then
      Sheet := StyleElementSheet(Element)
    else
      Sheet := LinkSheet(Element);
    if Sheet <> nil then
    begin
      Result[Count] := Sheet;
      Inc(Count);
    end;
  end;
  SetLength(Result, Count);
end;

procedure TDocumentSheets.TreeMutated(Target: TNode; const Added, Removed: TNodeArray;
  PreviousSibling, NextSibling: TNode);
begin
  FTreeOwnersValid := False;
end;

procedure TDocumentSheets.NodeConnected(Node: TNode);
begin
  FTreeOwnersValid := False;
end;

procedure TDocumentSheets.NodeDisconnected(Node: TNode);
begin
  FTreeOwnersValid := False;
  if Node.IsElement and TElement(Node).IsHtmlElement(AtomStyle) then
    ElementRemoved(TElement(Node));
end;

procedure TDocumentSheets.AddListener(Listener: TSheetChangeListener);
begin
  SetLength(FListeners, Length(FListeners) + 1);
  FListeners[High(FListeners)] := Listener;
end;

procedure TDocumentSheets.RemoveListener(Listener: TSheetChangeListener);
var
  Index: Integer;
begin
  for Index := 0 to High(FListeners) do
    if (TMethod(FListeners[Index]).Code = TMethod(Listener).Code) and
      (TMethod(FListeners[Index]).Data = TMethod(Listener).Data) then
    begin
      FListeners[Index] := FListeners[High(FListeners)];
      SetLength(FListeners, Length(FListeners) - 1);
      Exit;
    end;
end;

end.
