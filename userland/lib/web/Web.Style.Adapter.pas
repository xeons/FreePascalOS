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
  libcss's element adapter over libweb's DOM.

  The element handles are the TElement objects. Names come from the
  atom map (Web.Style.Atoms), the id atom and the parsed style attribute
  and presentational hints from the node's data (the styler keeps them
  up to date before it asks for a style), the dynamic states from the
  node's data too, plus the ones the document's attributes give (links,
  disabled and checked controls, open details).
}
unit Web.Style.Adapter;

{$mode objfpc}
{$H+}

interface

uses
  Web.Atoms, Web.Namespaces, Web.Dom, Css.Atoms, Css.Declarations, Css.ElementAdapter, Css.ComputedStyle;

type
  { The content box size of a principal box (a TLayoutBox) from the last
    layout; False when it has none. }
  TContainerSizeEvent = function(Box: TObject; out Width, Height: Double): Boolean of object;

  TDomElementAdapter = class(TCssElementAdapter)
  private
    FOnContainerSize: TContainerSizeEvent;
    FContainersQueried: Boolean;
    FDocument: TDocument;
    { The classes of the detached element asked about last. }
    FDetachedClasses: TCssAtomArray;
    FDirectionalityAsked: Boolean;
  public
    constructor Create(Document: TDocument);
    function LocalName(Element: TCssElement): TCssAtom; override;
    function NamespaceUri(Element: TCssElement): TCssAtom; override;
    function IsHtmlElementInHtmlDocument(Element: TCssElement): Boolean; override;
    function Id(Element: TCssElement): TCssAtom; override;
    function ClassCount(Element: TCssElement): Integer; override;
    function ClassAt(Element: TCssElement; Index: Integer): TCssAtom; override;
    function Classes(Element: TCssElement; out Count: Integer): PCssAtom; override;
    function FindAttribute(Element: TCssElement; AttributeNamespace, AttributeName: TCssAtom;
      out Value: string): Boolean; override;
    function AttributeCount(Element: TCssElement): Integer; override;
    procedure AttributeAt(Element: TCssElement; Index: Integer; out AttributeNamespace, AttributeName: TCssAtom;
      out Value: string); override;
    function Parent(Element: TCssElement): TCssElement; override;
    function PreviousSibling(Element: TCssElement): TCssElement; override;
    function NextSibling(Element: TCssElement): TCssElement; override;
    function FirstChild(Element: TCssElement): TCssElement; override;
    function LastChild(Element: TCssElement): TCssElement; override;
    function IsEmpty(Element: TCssElement): Boolean; override;
    function IsRoot(Element: TCssElement): Boolean; override;
    function States(Element: TCssElement): TCssElementStates; override;
    function Language(Element: TCssElement): string; override;
    function Direction(Element: TCssElement): TCssDirection; override;
    function QuirksMode: TCssQuirksMode; override;
    function StyleAttribute(Element: TCssElement): TCssDeclarationBlock; override;
    function PresentationalHints(Element: TCssElement): TCssDeclarationBlock; override;
    function TreeScope(Element: TCssElement): TObject; override;
    function ShadowScope(Element: TCssElement): TObject; override;
    function AssignedSlot(Element: TCssElement): TCssElement; override;
    function ParentIsShadowHost(Element: TCssElement): Boolean; override;
    function HasShadowTrees: Boolean; override;
    function HasPart(Element: TCssElement; const Name: string): Boolean; override;
    function HasCustomState(Element: TCssElement; const Name: string): Boolean; override;
    function ComputedStyleOf(Element: TCssElement): TCssComputedStyle; override;
    { The size from OnContainerSize, noted in the element's node data. }
    function ContainerSize(Element: TCssElement; out Width, Height: Double): Boolean; override;
    property OnContainerSize: TContainerSizeEvent read FOnContainerSize write FOnContainerSize;
    { Some element's size was asked (the layout then checks the sizes it
      lays out against what was told). }
    property ContainersQueried: Boolean read FContainersQueried;
    property Document: TDocument read FDocument;
    { Some selector asked for an element's directionality (:dir()): text
      changes may then change styles (Web.Dom.Directionality). }
    property DirectionalityAsked: Boolean read FDirectionalityAsked;
  end;

{ The element's id as a libcss atom (kept in its node data). }
function ElementIdAtom(Element: TElement): TCssAtom;

implementation

uses
  Web.Style.Atoms, Web.Style.NodeData,
  Web.Dom.FormControls, Web.Dom.Directionality;

var
  AtomLangAttribute, AtomOpenAttribute: TAtom;

function ElementIdAtom(Element: TElement): TCssAtom;
var
  Data: PNodeData;
  Value: string;
begin
  if (Element.Flags and NodeFlagHasId) = 0 then
    Exit(NoAtom);
  { Only nodes a styler keeps data for (it frees that data again) cache
    the atom; script may match detached ones (querySelector on a
    fragment) and the nodes of documents nobody styles (DOMParser's,
    XHR's), which are read each time: data made here would outlive them. }
  Data := nil;
  if Element.IsConnected then
    Data := ExistingNodeData(Element);
  if Data = nil then
  begin
    Value := Element.AttributeValueOf(AtomId);
    if Value = '' then
      Exit(NoAtom);
    Exit(InternAtom(Value));
  end;
  if not (ndIdKnown in Data^.Flags) then
  begin
    Value := Element.AttributeValueOf(AtomId);
    if Value = '' then
      Data^.IdAtom := NoAtom
    else
      Data^.IdAtom := InternAtom(Value);
    Include(Data^.Flags, ndIdKnown);
  end;
  Result := Data^.IdAtom;
end;

constructor TDomElementAdapter.Create(Document: TDocument);
begin
  inherited Create;
  FDocument := Document;
end;

function TDomElementAdapter.LocalName(Element: TCssElement): TCssAtom;
begin
  Result := CssAtomOf(TElement(Element).LocalNameAtom);
end;

function TDomElementAdapter.NamespaceUri(Element: TCssElement): TCssAtom;
begin
  Result := CssAtomOf(TElement(Element).NamespaceAtom);
end;

function TDomElementAdapter.IsHtmlElementInHtmlDocument(Element: TCssElement): Boolean;
begin
  Result := TElement(Element).IsHtml and FDocument.IsHtmlDocument;
end;

function TDomElementAdapter.Id(Element: TCssElement): TCssAtom;
begin
  Result := ElementIdAtom(TElement(Element));
end;

{ Puts the element's classes as libcss atoms in List (grown, never
  shrunk: it is reused for every element matched); returns how many. }
function ReadClassAtoms(Element: TElement; var List: TCssAtomArray): Integer;
var
  Atoms: PLongWord;
  Index: Integer;
begin
  Atoms := Element.ClassAtomList(Result);
  if Length(List) < Result then
    SetLength(List, Result);
  for Index := 0 to Result - 1 do
    List[Index] := CssAtomOf(Atoms[Index]);
end;

function TDomElementAdapter.Classes(Element: TCssElement; out Count: Integer): PCssAtom;
var
  Data: PNodeData;
begin
  Count := 0;
  Result := nil;
  if (TElement(Element).Flags and NodeFlagHasClass) = 0 then
    Exit;
  { Styled (connected) elements keep them in their node data, which the
    styler marks stale when the class attribute changes; script may
    match detached ones and those of documents nobody styles, read each
    time (see ElementIdAtom). }
  Data := nil;
  if TElement(Element).IsConnected then
    Data := ExistingNodeData(TElement(Element));
  if Data <> nil then
  begin
    if not (ndClassesKnown in Data^.Flags) then
    begin
      SetLength(Data^.Classes, ReadClassAtoms(TElement(Element), Data^.Classes));
      Include(Data^.Flags, ndClassesKnown);
    end;
    Count := Length(Data^.Classes);
    if Count > 0 then
      Result := @Data^.Classes[0];
    Exit;
  end;
  Count := ReadClassAtoms(TElement(Element), FDetachedClasses);
  if Count > 0 then
    Result := @FDetachedClasses[0];
end;

function TDomElementAdapter.ClassCount(Element: TCssElement): Integer;
begin
  Classes(Element, Result);
end;

function TDomElementAdapter.ClassAt(Element: TCssElement; Index: Integer): TCssAtom;
var
  Count: Integer;
  List: PCssAtom;
begin
  List := Classes(Element, Count);
  if (Index < 0) or (Index >= Count) then
    Exit(NoAtom);
  Result := List[Index];
end;

function TDomElementAdapter.FindAttribute(Element: TCssElement; AttributeNamespace, AttributeName: TCssAtom;
  out Value: string): Boolean;
var
  Index: Integer;
  RecordPointer: PAttributeRecord;
begin
  Value := '';
  for Index := 0 to TElement(Element).AttributeCount - 1 do
  begin
    RecordPointer := TElement(Element).AttributeAt(Index);
    if (CssAtomOf(RecordPointer^.LocalName) = AttributeName) and
       (CssAtomOf(Web.Namespaces.NamespaceUri(RecordPointer^.NamespaceId)) = AttributeNamespace) then
    begin
      Value := RecordPointer^.Value;
      Exit(True);
    end;
  end;
  Result := False;
end;

function TDomElementAdapter.AttributeCount(Element: TCssElement): Integer;
begin
  Result := TElement(Element).AttributeCount;
end;

procedure TDomElementAdapter.AttributeAt(Element: TCssElement; Index: Integer; out AttributeNamespace,
  AttributeName: TCssAtom; out Value: string);
var
  RecordPointer: PAttributeRecord;
begin
  RecordPointer := TElement(Element).AttributeAt(Index);
  AttributeNamespace := CssAtomOf(Web.Namespaces.NamespaceUri(RecordPointer^.NamespaceId));
  AttributeName := CssAtomOf(RecordPointer^.LocalName);
  Value := RecordPointer^.Value;
end;

{ A shadow tree's top elements answer their host (which the matcher
  shows only to the host's own scope). }
function TDomElementAdapter.Parent(Element: TCssElement): TCssElement;
var
  ParentNode: TNode;
begin
  ParentNode := TElement(Element).ParentNode;
  if ParentNode = nil then
    Exit(nil);
  if ParentNode.IsElement then
    Exit(ParentNode);
  if ParentNode is TShadowRoot then
    Result := TShadowRoot(ParentNode).Host
  else
    Result := nil;
end;

function TDomElementAdapter.HasShadowTrees: Boolean;
begin
  Result := FDocument.HasShadowRoots;
end;

function TDomElementAdapter.ParentIsShadowHost(Element: TCssElement): Boolean;
begin
  Result := TElement(Element).ParentNode is TShadowRoot;
end;

function TDomElementAdapter.TreeScope(Element: TCssElement): TObject;
var
  Shadow: TShadowRoot;
begin
  if not FDocument.HasShadowRoots then
    Exit(nil);
  Shadow := TElement(Element).ContainingShadowRoot;
  if Shadow = nil then
    Result := nil
  else
    Result := Shadow.StyleScope;
end;

function TDomElementAdapter.ShadowScope(Element: TCssElement): TObject;
var
  Shadow: TShadowRoot;
begin
  Shadow := TElement(Element).ShadowRoot;
  if Shadow = nil then
    Result := nil
  else
    Result := Shadow.StyleScope;
end;

function TDomElementAdapter.AssignedSlot(Element: TCssElement): TCssElement;
begin
  Result := TElement(Element).AssignedSlot;
end;

function TDomElementAdapter.HasPart(Element: TCssElement; const Name: string): Boolean;
begin
  Result := TElement(Element).HasAttributeAtom(AtomPart) and TElement(Element).PartList.Contains(Name);
end;

function TDomElementAdapter.HasCustomState(Element: TCssElement; const Name: string): Boolean;
begin
  Result := TElement(Element).HasCustomState(Name);
end;

function TDomElementAdapter.PreviousSibling(Element: TCssElement): TCssElement;
begin
  Result := TElement(Element).PreviousElementSibling;
end;

function TDomElementAdapter.NextSibling(Element: TCssElement): TCssElement;
begin
  Result := TElement(Element).NextElementSibling;
end;

function TDomElementAdapter.FirstChild(Element: TCssElement): TCssElement;
begin
  Result := TElement(Element).FirstElementChild;
end;

function TDomElementAdapter.LastChild(Element: TCssElement): TCssElement;
begin
  Result := TElement(Element).LastElementChild;
end;

function TDomElementAdapter.IsEmpty(Element: TCssElement): Boolean;
var
  Child: TNode;
begin
  Child := TElement(Element).FirstChild;
  while Child <> nil do
  begin
    if Child.IsElement then
      Exit(False);
    if Child.IsText and (TCharacterData(Child).Data <> '') then
      Exit(False);
    Child := Child.NextSibling;
  end;
  Result := True;
end;

function TDomElementAdapter.IsRoot(Element: TCssElement): Boolean;
begin
  Result := TElement(Element) = FDocument.DocumentElement;
end;

function IsFormControl(Element: TElement): Boolean;
var
  Name: TAtom;
begin
  if not Element.IsHtml then
    Exit(False);
  Name := Element.LocalNameAtom;
  Result := (Name = AtomInput) or (Name = AtomButton) or (Name = AtomSelect) or (Name = AtomTextarea) or
    (Name = AtomFieldset) or (Name = AtomOptgroup) or (Name = AtomOption);
end;

function TDomElementAdapter.States(Element: TCssElement): TCssElementStates;
var
  Node: TElement;
  Data: PNodeData;
  Name: TAtom;
  InputType: string;
begin
  Node := TElement(Element);
  Data := ExistingNodeData(Node);
  if Data <> nil then
    Result := Data^.States
  else
    Result := [];
  if Node.IsDefinedElement then
    Include(Result, esDefined);
  if (Node = FDocument.FullscreenElement) and (Node.NodeDocument = FDocument) then
    Include(Result, esFullscreen);
  if not Node.IsHtml then
    Exit;
  Name := Node.LocalNameAtom;
  if ((Name = AtomA) or (Name = AtomArea) or (Name = AtomLink)) and Node.HasAttributeAtom(AtomHref) then
    Include(Result, esLink);
  if IsFormControl(Node) then
  begin
    if Node.HasAttributeAtom(AtomDisabled) then
      Include(Result, esDisabled)
    else
      Include(Result, esEnabled);
    if Node.HasAttributeAtom(AtomRequired) then
      Include(Result, esRequired)
    else
      Include(Result, esOptional);
    if Node.HasAttributeAtom(AtomReadonly) then
      Include(Result, esReadOnly)
    else if (Name = AtomInput) or (Name = AtomTextarea) then
      Include(Result, esReadWrite);
  end;
  if Name = AtomInput then
  begin
    InputType := AsciiLowerCase(Node.AttributeValueOf(AtomType));
    if ((InputType = 'checkbox') or (InputType = 'radio')) and Web.Dom.FormControls.InputChecked(Node) then
      Include(Result, esChecked);
    if Node.HasAttributeAtom(AtomPlaceholder) and IsTextControl(Node) and (TextControlValue(Node) = '') then
      Include(Result, esPlaceholderShown);
  end
  else if (Name = AtomTextarea) and Node.HasAttributeAtom(AtomPlaceholder) and (TextAreaValue(Node) = '') then
    Include(Result, esPlaceholderShown)
  else if (Name = AtomOption) and OptionSelected(Node) then
    Include(Result, esChecked)
  else if ((Name = AtomDetails) or (Name = AtomDialog)) and Node.HasAttributeAtom(AtomOpenAttribute) then
    Include(Result, esOpen);
end;

function TDomElementAdapter.Language(Element: TCssElement): string;
var
  Node: TElement;
begin
  Node := TElement(Element);
  while Node <> nil do
  begin
    if Node.HasAttributeAtom(AtomLangAttribute, NamespaceXml) then
      Exit(Node.AttributeValueOf(AtomLangAttribute, NamespaceXml));
    if Node.HasAttributeAtom(AtomLangAttribute) then
      Exit(Node.AttributeValueOf(AtomLangAttribute));
    Node := Node.ParentElement;
  end;
  Result := '';
end;

function TDomElementAdapter.Direction(Element: TCssElement): TCssDirection;
begin
  FDirectionalityAsked := True;
  if ElementDirectionality(TElement(Element)) = tdRightToLeft then
    Result := dirRightToLeft
  else
    Result := dirLeftToRight;
end;

function TDomElementAdapter.QuirksMode: TCssQuirksMode;
begin
  case FDocument.Mode of
    DocumentModeQuirks: Result := qmQuirks;
    DocumentModeLimitedQuirks: Result := qmLimitedQuirks;
  else
    Result := qmNoQuirks;
  end;
end;

function TDomElementAdapter.StyleAttribute(Element: TCssElement): TCssDeclarationBlock;
var
  Data: PNodeData;
begin
  Data := ExistingNodeData(TElement(Element));
  if Data = nil then
    Result := nil
  else
    Result := Data^.StyleAttribute;
end;

function TDomElementAdapter.ComputedStyleOf(Element: TCssElement): TCssComputedStyle;
begin
  Result := StyleOf(TElement(Element));
end;

function TDomElementAdapter.ContainerSize(Element: TCssElement; out Width, Height: Double): Boolean;
var
  Data: PNodeData;
begin
  Width := 0;
  Height := 0;
  Result := False;
  Data := ExistingNodeData(TElement(Element));
  if Data = nil then
    Exit;
  if (Data^.Box <> nil) and Assigned(FOnContainerSize) then
    Result := FOnContainerSize(Data^.Box, Width, Height);
  Data^.ContainerQueried := True;
  Data^.QueriedKnown := Result;
  Data^.QueriedWidth := Width;
  Data^.QueriedHeight := Height;
  FContainersQueried := True;
end;

function TDomElementAdapter.PresentationalHints(Element: TCssElement): TCssDeclarationBlock;
var
  Data: PNodeData;
begin
  Data := ExistingNodeData(TElement(Element));
  if Data = nil then
    Result := nil
  else
    Result := Data^.Hints;
end;

initialization
  AtomLangAttribute := Atomize('lang');
  AtomOpenAttribute := Atomize('open');
end.
