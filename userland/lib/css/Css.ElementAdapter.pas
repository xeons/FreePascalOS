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
  How the style engine sees a document: the element adapter.

  libcss knows nothing of the DOM. A host (libweb) implements one
  TCssElementAdapter for its document model; the engine then refers to
  elements by opaque handles (TCssElement, a pointer the host chooses,
  usually its node object) and asks the adapter about them. Nothing is
  allocated per element on the engine's side for this.

  Names are atoms of Css.Atoms. The cheapest arrangement, the one
  libweb uses, is for the DOM to intern its element names, attribute
  names, ids and classes in that same table, so the adapter returns
  stored integers. A host with its own atoms keeps one mapping per
  distinct name.

  Navigation is over elements only: Parent returns the parent element
  (nil at the root, or above it), the sibling and child functions skip
  text and comments.
}
unit Css.ElementAdapter;

{$mode objfpc}
{$H+}

interface

uses
  Css.Atoms, Css.Declarations, Css.ComputedStyle;

type
  TCssElement = Pointer;

  { The element states the dynamic pseudo-classes test. }
  TCssElementState = (
    esHover, esActive, esFocus, esFocusVisible, esFocusWithin, esLink, esVisited, esTarget,
    esTargetWithin, esChecked, esIndeterminate, esDisabled, esEnabled, esRequired, esOptional,
    esReadOnly, esReadWrite, esPlaceholderShown, esDefault, esValid, esInvalid, esInRange,
    esOutOfRange, esAutofill, esUserValid, esUserInvalid, esOpen, esModal, esPopoverOpen,
    esFullscreen, esPlaying, esPaused, esDefined);
  TCssElementStates = set of TCssElementState;

  TCssQuirksMode = (qmNoQuirks, qmLimitedQuirks, qmQuirks);

  TCssDirection = (dirLeftToRight, dirRightToLeft);

  PCssAtom = ^TCssAtom;

  TCssElementAdapter = class
  private
    FClassBuffer: array of TCssAtom;
  public
    { The element's local name as an atom; for HTML elements the
      lowercase name the HTML parser stores. }
    function LocalName(Element: TCssElement): TCssAtom; virtual; abstract;
    { The namespace URI's atom (NoAtom for none). }
    function NamespaceUri(Element: TCssElement): TCssAtom; virtual; abstract;
    { An HTML element in an HTML document: type and attribute names
      match without regard to ASCII case, and some attribute values too. }
    function IsHtmlElementInHtmlDocument(Element: TCssElement): Boolean; virtual; abstract;
    { The id attribute's atom, NoAtom if there is none. }
    function Id(Element: TCssElement): TCssAtom; virtual; abstract;
    function ClassCount(Element: TCssElement): Integer; virtual; abstract;
    function ClassAt(Element: TCssElement; Index: Integer): TCssAtom; virtual; abstract;
    { The element's classes as Count consecutive atoms, for the loops of
      matching and the rule index: no copy and no reference counting.
      A host that keeps them in an array returns it (valid until the
      class attribute changes); the default copies ClassAt's answers into
      a buffer the next call reuses. }
    function Classes(Element: TCssElement; out Count: Integer): PCssAtom; virtual;
    { The attribute in namespace NamespaceUri (NoAtom: none) with local
      name LocalName (lowercase for HTML elements in HTML documents). }
    function FindAttribute(Element: TCssElement; AttributeNamespace, AttributeName: TCssAtom;
      out Value: string): Boolean; virtual; abstract;
    { All attributes, for [*|name]. }
    function AttributeCount(Element: TCssElement): Integer; virtual; abstract;
    procedure AttributeAt(Element: TCssElement; Index: Integer; out AttributeNamespace, AttributeName: TCssAtom;
      out Value: string); virtual; abstract;

    function Parent(Element: TCssElement): TCssElement; virtual; abstract;
    function PreviousSibling(Element: TCssElement): TCssElement; virtual; abstract;
    function NextSibling(Element: TCssElement): TCssElement; virtual; abstract;
    function FirstChild(Element: TCssElement): TCssElement; virtual; abstract;
    function LastChild(Element: TCssElement): TCssElement; virtual; abstract;
    { No element children and no text (comments and processing
      instructions do not count), for :empty. }
    function IsEmpty(Element: TCssElement): Boolean; virtual; abstract;
    { The document element. }
    function IsRoot(Element: TCssElement): Boolean; virtual;

    function States(Element: TCssElement): TCssElementStates; virtual; abstract;
    { The element's language (its own lang attribute or the nearest
      ancestor's, or the document's), '' when unknown. }
    function Language(Element: TCssElement): string; virtual; abstract;
    { The directionality :dir() tests. }
    function Direction(Element: TCssElement): TCssDirection; virtual;
    function QuirksMode: TCssQuirksMode; virtual;
    { The parsed style attribute (the host keeps it; Css.Parser's
      ParseStyleAttribute makes one), nil when there is none. }
    function StyleAttribute(Element: TCssElement): TCssDeclarationBlock; virtual;
    { Shadow trees (CSS Scoping). The element's tree scope (a
      TCssTreeScope, Css.TreeScopes) when it is in a shadow tree, nil in
      the document; the scope of its own shadow root when it is a host;
      the slot it is assigned to; whether its parent in its tree is a
      shadow root (the adapter's Parent answers the host then, which
      only the host's own scope may see). }
    function TreeScope(Element: TCssElement): TObject; virtual;
    function ShadowScope(Element: TCssElement): TObject; virtual;
    function AssignedSlot(Element: TCssElement): TCssElement; virtual;
    function ParentIsShadowHost(Element: TCssElement): Boolean; virtual;
    { Whether the document has shadow trees at all (else the matcher
      skips the shadow checks). }
    function HasShadowTrees: Boolean; virtual;
    { Whether the element's part attribute has Name (::part()). }
    function HasPart(Element: TCssElement; const Name: string): Boolean; virtual;
    { Whether a custom element's states have Name (:state()). }
    function HasCustomState(Element: TCssElement; const Name: string): Boolean; virtual;
    { Presentational hints (HTML's mapped attributes such as width,
      bgcolor, align): author origin declarations with specificity 0,
      before every author rule. nil when there are none. }
    function PresentationalHints(Element: TCssElement): TCssDeclarationBlock; virtual;
    { Container queries (Css.ContainerQueries). The element's computed
      style when it has one (ancestors are styled before their
      descendants), nil otherwise; and its content box size from the
      last layout, False when it has not been laid out (a size query
      on it is false until it is: the host styles again after layout). }
    function ComputedStyleOf(Element: TCssElement): TCssComputedStyle; virtual;
    function ContainerSize(Element: TCssElement; out Width, Height: Double): Boolean; virtual;
  end;

implementation

function TCssElementAdapter.Classes(Element: TCssElement; out Count: Integer): PCssAtom;
var
  Index: Integer;
begin
  Count := ClassCount(Element);
  if Count = 0 then
    Exit(nil);
  if Length(FClassBuffer) < Count then
    SetLength(FClassBuffer, Count);
  for Index := 0 to Count - 1 do
    FClassBuffer[Index] := ClassAt(Element, Index);
  Result := @FClassBuffer[0];
end;

function TCssElementAdapter.TreeScope(Element: TCssElement): TObject;
begin
  Result := nil;
end;

function TCssElementAdapter.ShadowScope(Element: TCssElement): TObject;
begin
  Result := nil;
end;

function TCssElementAdapter.AssignedSlot(Element: TCssElement): TCssElement;
begin
  Result := nil;
end;

function TCssElementAdapter.ParentIsShadowHost(Element: TCssElement): Boolean;
begin
  Result := False;
end;

function TCssElementAdapter.HasShadowTrees: Boolean;
begin
  Result := False;
end;

function TCssElementAdapter.HasPart(Element: TCssElement; const Name: string): Boolean;
begin
  Result := False;
end;

function TCssElementAdapter.HasCustomState(Element: TCssElement; const Name: string): Boolean;
begin
  Result := False;
end;

function TCssElementAdapter.IsRoot(Element: TCssElement): Boolean;
begin
  Result := Parent(Element) = nil;
end;

function TCssElementAdapter.Direction(Element: TCssElement): TCssDirection;
begin
  Result := dirLeftToRight;
end;

function TCssElementAdapter.QuirksMode: TCssQuirksMode;
begin
  Result := qmNoQuirks;
end;

function TCssElementAdapter.StyleAttribute(Element: TCssElement): TCssDeclarationBlock;
begin
  Result := nil;
end;

function TCssElementAdapter.PresentationalHints(Element: TCssElement): TCssDeclarationBlock;
begin
  Result := nil;
end;

function TCssElementAdapter.ComputedStyleOf(Element: TCssElement): TCssComputedStyle;
begin
  Result := nil;
end;

function TCssElementAdapter.ContainerSize(Element: TCssElement; out Width, Height: Double): Boolean;
begin
  Width := 0;
  Height := 0;
  Result := False;
end;

end.
