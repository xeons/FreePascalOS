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
  A document's rendering: style, boxes and layout kept up to date.

  TDocumentLayout is what a web view holds per document. It owns the
  styler (Web.Style.Resolver) and the box tree, listens to the styler's
  change reports and to the document's resources, and Update brings
  everything up to date for the current viewport: restyle what is
  dirty, rebuild the box children of the elements whose boxes changed
  (boxes of untouched subtrees are kept and moved over), resolve
  counters and generated text, lay out what is dirty (clean subtrees
  laid out for the same input are skipped), the fixed boxes, and the
  scrollable overflow of every scroll container.

  The viewport is in CSS pixels; Scale is the device pixels per CSS
  pixel (the system's DPI scale), which media queries see as resolution
  and painting uses.
}
unit Web.Layout.Document;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom, Css.ElementAdapter, Css.ComputedStyle, Web.Style.Resolver, Web.Layout.Resources, Web.Layout.Boxes,
  Web.Layout.EmbeddedContent,
  Web.Layout.TreeBuilder, Web.Layout.Context, Web.Layout.Damage, Web.Style.Animations, Web.EventLoop,
  Web.Layout.ScrollEvents;

type
  TScrollContainerInfo = record
    Box: TLayoutBox;
    { The element (nil for the viewport). }
    Node: TNode;
    { The padding box in document coordinates (CSS px). }
    X, Y, Width, Height: Single;
    ScrollWidth, ScrollHeight: Single;
    ScrollX, ScrollY: Single;
    { Whether it shows a scroll bar along that axis: overflow auto or
      scroll there, and the box is visible (visibility, no transparent
      ancestor). overflow: hidden scrolls only from script. }
    BarX, BarY: Boolean;
  end;
  TScrollContainerArray = array of TScrollContainerInfo;

  TDocumentLayout = class
  private
    FDocument: TDocument;
    FResources: TDocumentResources;
    FStyler: TDocumentStyler;
    FBuilder: TBoxTreeBuilder;
    FRoot: TLayoutBox;
    FViewportWidth, FViewportHeight, FScale: Single;
    FFullRebuild: Boolean;
    FBoxesChanged: Boolean;
    FLayoutDirty: Boolean;
    FPaintVersion: LongWord;
    { How many of the paint version's steps were the viewport scrolling
      (which leaves the display list as it was). }
    FViewportScrolls: LongWord;
    { What scrolled since the scroll events were last queued. }
    FScrollTargets: TPendingScrollTargets;
    { What changed since the owner last painted (AcknowledgePaint): the
      rectangles paint-only style changes touched, boxes built or laid
      out again (the owner compares the display lists), or anything. }
    FDamage: TDamageRectangleArray;
    FDamageCount: Integer;
    FDamageWhole: Boolean;
    FDamageLayout: Boolean;
    { The viewport scrolled (an owner that keeps the offset it painted
      at moves its pixels itself). }
    FViewportScrolled: Boolean;
    { Moves whenever an update built boxes again (freeing old ones) or
      laid them out: a display list built before reads boxes that may
      be gone. }
    FTreeGeneration: LongWord;
    { What made the layout due since the last update: the parser's
      insertions, anything else (NoteChange). }
    FParserChanges, FOtherChanges: Boolean;
    { Element images' pixels near the viewport decoded, far ones dropped
      (Web.Layout.ImageMemory): a sweep is due, some far image waits for
      its turn, when the next timed sweep is and where the viewport was
      at the last. }
    FImageSweepDue, FImagesWaiting: Boolean;
    FNextImageSweep: QWord;
    FLastSweepScrollY: Single;
    { Moves when display list items kept from an earlier build may no
      longer be copied (Web.Paint.Builder): everything damaged, the
      viewport resized, fonts or url() images changed. }
    FPaintReuseGeneration: LongWord;
    { The paint version (with the frames', and the document's own) when
      the owner last painted. }
    FAcknowledgedVersion, FAcknowledgedOwnVersion: LongWord;
    { Each frame's content and paint version then. }
    FAcknowledgedFrames: array of TObject;
    FAcknowledgedFrameVersions: array of LongWord;
    FFixedBoxes: TPositionedList;
    FDarkScheme: Boolean;
    FReducedMotion: Boolean;
    FPrintMedia: Boolean;
    FTextZoom: Double;
    procedure NoteChange;
    { Marks what the node draws (the nearest box at or above it) for its
      display list items to be made again. }
    procedure MarkNodePaintChanged(Node: TNode);
    procedure ForgetPaintedItems;
    procedure StyleChanged(Element: TElement; Change: TStyleChangeKind);
    procedure TextChanged(Node: TNode);
    procedure NodeRemoved(Node: TNode);
    procedure ChildrenChanged(Node: TNode);
    procedure AttributeChanged(Node: TNode);
    procedure ResourcesChanged(Change: TResourceChange);
    procedure MarkBoxesOf(Node: TNode);
    procedure TakeElementImage(Box: TReplacedBox; Element: TElement);
    procedure TakePaintStyles(Box: TLayoutBox; Element: TElement; Style: TCssComputedStyle);
    procedure RebuildDirtyBoxes(Node: TNode);
    procedure UpdateBoxes;
    procedure ApplyEnvironment;
    procedure ComputeScrollExtents;
    procedure ClearMarksAboveFixedBoxes;
    function FrameShown(Box: TLayoutBox): Boolean;
    function ImageSweepWanted: Boolean;
    procedure SweepImages;
    procedure UpdateFrames;
    procedure TakeFrames;
    function FramesNeedUpdate: Boolean;
    function BoxContentSize(Box: TObject; out Width, Height: Double): Boolean;
    function PositionTryStyleFor(Box: TLayoutBox; const Name: string): TCssComputedStyle;
    function RestyleChangedContainers: Boolean;
    procedure LayOut;
    function GetPaintVersion: LongWord;
    { A change: anything may look different; what the boxes draw (the
      display list tells); or only Rectangle. }
    procedure DamageAll;
    procedure DamageLayout;
    { DamageLayout, or DamageAll for a node in inline SVG (which draws
      its subtree into an image the display list does not see into). }
    procedure DamageNode(Node: TNode);
    procedure AddDamage(const Rectangle: TDamageRectangle);
  public
    constructor Create(Document: TDocument; Resources: TDocumentResources = nil);
    destructor Destroy; override;
    { The viewport in CSS pixels and the device scale. }
    procedure SetViewport(Width, Height, Scale: Single);
    procedure SetDarkColorScheme(Dark: Boolean);
    { The user asks for less motion (prefers-reduced-motion: reduce). }
    procedure SetReducedMotion(Reduced: Boolean);
    { Styles for print media (@media print; no hover) instead of the
      screen, as a print job lays the document out (Web view printing). }
    procedure SetPrintMedia(Print: Boolean);
    property PrintMedia: Boolean read FPrintMedia;
    { Text zoom ("zoom text only"): absolute font sizes are multiplied by
      Zoom (1: none); the page is styled again. }
    procedure SetTextZoom(Zoom: Double);
    { Author style sheets and style attributes (False: the user agent's
      sheet only, a browser's "No Style"); the page is styled again. }
    procedure SetAuthorStylesEnabled(Enabled: Boolean);
    { Brings style, boxes and layout up to date. }
    procedure Update;
    { Element images near the viewport are decoded again, far ones
      dropped, at the next update (a frame that did not show shows). }
    procedure RequestImageSweep;
    { Whether Update has work to do. }
    function NeedsUpdate: Boolean;
    { Brings only the styles up to date (what script reading a computed
      value that does not depend on layout needs). }
    procedure UpdateStyles;
    { The document's size (the viewport's scrollable overflow). }
    function DocumentWidth: Single;
    function DocumentHeight: Single;
    { Every scroll container (the viewport first). }
    function ScrollContainers: TScrollContainerArray;
    { Scrolls a container (Node nil: the viewport); clamped. }
    procedure SetScrollOffset(Node: TNode; X, Y: Single);
    procedure GetScrollOffset(Node: TNode; out X, Y: Single);
    { The element's principal box (nil if it has none). }
    function BoxOf(Node: TNode): TLayoutBox;
    { The border box of a node's box in document coordinates (an inline
      box: the union of its line fragments). }
    function NodeBounds(Node: TNode; out X, Y, Width, Height: Single): Boolean;
    { Sets dynamic states (hover, focus ...) for :hover and friends. }
    procedure SetElementStates(Element: TElement; States: TCssElementStates);
    { CSS animations and transitions: whether any runs (the owner wants
      a frame), time moved on (each frame, before Update), the events
      to fire since the last call (the owner queues them as tasks). }
    { The document's own animations and those of its frames (which the
      top-level document's frames move on). }
    function AnimationsRunning: Boolean;
    procedure AdvanceAnimations;
    { Animated images here and in the frames show the frame due at Now
      (milliseconds); NextDue is lowered to when the next one is due
      (Web.Paint.AnimatedImages). }
    procedure AdvanceImageAnimations(Now: QWord; ReducedMotion: Boolean; var NextDue: Int64);
    { The document's own animation events. }
    function TakeAnimationEvents: TPendingAnimationEventArray;
    { The events a frame fires after its layout, queued on Loop as tasks:
      the animation and transition events, then the scroll events of
      what scrolled since (Web.Layout.ScrollEvents), here and in the
      frames' documents. }
    procedure QueueRenderingEvents(Loop: TEventLoop);
    procedure FramesQueueRenderingEvents(Loop: TEventLoop);
    { Something scrolled whose scroll event is not queued yet (the owner
      wants a frame). }
    function ScrollEventsPending: Boolean;
    procedure SetAnimationClock(Clock: TAnimationClock);
    property Document: TDocument read FDocument;
    property Styler: TDocumentStyler read FStyler;
    property Resources: TDocumentResources read FResources;
    property Root: TLayoutBox read FRoot;
    property ViewportWidth: Single read FViewportWidth;
    property ViewportHeight: Single read FViewportHeight;
    property Scale: Single read FScale;
    { Changes whenever what painting would draw changed (in the frames'
      documents too). }
    property PaintVersion: LongWord read GetPaintVersion;
    { Changes whenever the display list would change: the paint version
      without the viewport's own scrolling (painted at an offset). }
    function DisplayListVersion: LongWord;
    { Moves with every update that built or laid out boxes: a display
      list built at another generation must not be painted (its boxes
      may be freed); one built at this one may, though the document
      changed since. }
    property TreeGeneration: LongWord read FTreeGeneration;
    { Whether what is due comes only from nodes the parser inserted (a
      renderer may lay them out with the next batch: Firefox's content
      sink notifies layout about every 120 ms while it parses). }
    function DueOnlyToParser: Boolean;
    property PaintReuseGeneration: LongWord read FPaintReuseGeneration;
    { What may look different since AcknowledgePaint, the viewport's
      scrolling aside (the owner knows the offset it painted at): False
      when it may be anything; else the rectangles (document CSS px;
      none when nothing changed) and, with ListChanged, whatever differs
      between the display list the owner painted and the one now
      (Web.Paint.ListSignatures). For an owner repainting only those
      parts. }
    function PaintDamage(out Rectangles: TDamageRectangleArray; out ListChanged: Boolean): Boolean; overload;
    { The same for an owner that neither compares lists nor follows the
      viewport's scrolling: False also when either changed. }
    function PaintDamage(out Rectangles: TDamageRectangleArray): Boolean; overload;
    { The owner painted what the layout shows now. }
    procedure AcknowledgePaint;
  end;

implementation

uses
  Web.Profiling,
  Math, SysUtils, Web.Atoms, Web.Namespaces, Css.MediaQueries, Css.Keywords, Css.PropertyIds, Css.ComputedValues,
  Web.Style.NodeData, Web.Layout.ImageMemory, Web.Layout.AnimationEvents,
  Web.Layout.Counters, Web.Layout.Dispatch,
  Web.Layout.Positioned, Web.Layout.AnchoredBoxes, Web.Layout.BoxGeometry, Web.Text.FontInstances, Web.Svg.InlineImages,
  Web.Layout.ViewportOverflow, Web.Layout.Overflow, Web.Layout.Transforms;

constructor TDocumentLayout.Create(Document: TDocument; Resources: TDocumentResources);
begin
  inherited Create;
  FDocument := Document;
  FScrollTargets := TPendingScrollTargets.Create;
  if Resources = nil then
    Resources := DocumentResourcesOf(Document);
  FResources := Resources;
  FStyler := TDocumentStyler.Create(Document, Resources);
  FStyler.OnStyleChanged := @StyleChanged;
  FStyler.OnTextChanged := @TextChanged;
  FStyler.OnNodeRemoved := @NodeRemoved;
  FStyler.OnChildrenChanged := @ChildrenChanged;
  FStyler.OnElementAttributeChanged := @AttributeChanged;
  FStyler.Adapter.OnContainerSize := @BoxContentSize;
  FResources.AddListener(@ResourcesChanged);
  FBuilder := TBoxTreeBuilder.Create(FStyler, Resources);
  FFixedBoxes := TPositionedList.Create;
  FViewportWidth := 800;
  FViewportHeight := 600;
  FScale := 1;
  FTextZoom := 1;
  FFullRebuild := True;
  FLayoutDirty := True;
  FDamageWhole := True;
  ApplyEnvironment;
end;

destructor TDocumentLayout.Destroy;
begin
  FResources.RemoveListener(@ResourcesChanged);
  FreeBoxTree(FRoot);
  FRoot := nil;
  FBuilder.Free;
  FStyler.Free;
  FFixedBoxes.Free;
  FScrollTargets.Free;
  inherited Destroy;
end;

procedure TDocumentLayout.ApplyEnvironment;
var
  Environment: TCssMediaEnvironment;
begin
  Environment := DefaultMediaEnvironment;
  Environment.Width := FViewportWidth;
  Environment.Height := FViewportHeight;
  Environment.DeviceWidth := FViewportWidth;
  Environment.DeviceHeight := FViewportHeight;
  Environment.Resolution := FScale;
  Environment.DarkColorScheme := FDarkScheme;
  Environment.ReducedMotion := FReducedMotion;
  if FPrintMedia then
  begin
    Environment.MediaType := kwPrint;
    Environment.Hover := kwNone;
    Environment.AnyHover := kwNone;
    Environment.Pointer := kwNone;
    Environment.AnyPointer := kwNone;
  end;
  Environment.TextZoom := FTextZoom;
  FStyler.SetEnvironment(Environment);
end;

procedure TDocumentLayout.SetViewport(Width, Height, Scale: Single);
begin
  if (Width = FViewportWidth) and (Height = FViewportHeight) and (Scale = FScale) then
    Exit;
  FViewportWidth := Width;
  FViewportHeight := Height;
  FScale := Scale;
  ForgetPaintedItems;
  ApplyEnvironment;
  FLayoutDirty := True;
  if FRoot <> nil then
    FRoot.MarkNeedsLayout;
end;

procedure TDocumentLayout.SetDarkColorScheme(Dark: Boolean);
begin
  if Dark = FDarkScheme then
    Exit;
  FDarkScheme := Dark;
  ApplyEnvironment;
end;

procedure TDocumentLayout.SetReducedMotion(Reduced: Boolean);
begin
  if Reduced = FReducedMotion then
    Exit;
  FReducedMotion := Reduced;
  ApplyEnvironment;
end;

procedure TDocumentLayout.SetPrintMedia(Print: Boolean);
begin
  if Print = FPrintMedia then
    Exit;
  FPrintMedia := Print;
  ForgetPaintedItems;
  ApplyEnvironment;
  FLayoutDirty := True;
  if FRoot <> nil then
    FRoot.MarkNeedsLayout;
end;

procedure TDocumentLayout.SetTextZoom(Zoom: Double);
begin
  if Zoom <= 0 then
    Zoom := 1;
  if Zoom = FTextZoom then
    Exit;
  FTextZoom := Zoom;
  ApplyEnvironment;
  FLayoutDirty := True;
  if FRoot <> nil then
    FRoot.MarkNeedsLayout;
end;

procedure TDocumentLayout.SetAuthorStylesEnabled(Enabled: Boolean);
begin
  if Enabled = FStyler.AuthorStylesEnabled then
    Exit;
  FStyler.AuthorStylesEnabled := Enabled;
  FLayoutDirty := True;
  if FRoot <> nil then
    FRoot.MarkNeedsLayout;
end;

procedure TDocumentLayout.SetElementStates(Element: TElement; States: TCssElementStates);
begin
  FStyler.SetElementStates(Element, States);
end;

function TDocumentLayout.BoxOf(Node: TNode): TLayoutBox;
var
  Data: PNodeData;
begin
  Data := ExistingNodeData(Node);
  if Data = nil then
    Result := nil
  else
    Result := TLayoutBox(Data^.Box);
end;

{ Marks for rebuilding the children of the nearest box at or above Node. }
procedure TDocumentLayout.MarkBoxesOf(Node: TNode);
var
  Current: TNode;
  Box: TLayoutBox;
begin
  Current := Node;
  while Current <> nil do
  begin
    if Current = FDocument then
    begin
      FFullRebuild := True;
      Exit;
    end;
    Box := BoxOf(Current);
    if (Box <> nil) and (Box.Kind <> bkReplaced) then
    begin
      MarkBoxesDirty(Current);
      FBoxesChanged := True;
      Exit;
    end;
    if (Box <> nil) and (Box.Kind = bkReplaced) then
    begin
      { Inline SVG draws its subtree into its image: building its
        children again makes the image again (TBoxTreeBuilder). }
      if IsOutermostSvgElement(TElement(Current)) then
      begin
        MarkBoxesDirty(Current);
        FBoxesChanged := True;
      end;
      Box.MarkNeedsLayout;
      FLayoutDirty := True;
      Exit;
    end;
    Current := StyleParentOf(Current);
  end;
end;

{ Whether a style differs from the one before only in what painting
  reads and in sizes, offsets, margins, padding, borders and flex or
  grid properties, which the box tree is built without (its children's
  boxes stay; the box is laid out again). }
function ChangesOnlyGeometry(Old, New: TCssComputedStyle): Boolean;
const
  BuildGroups = [pgFont, pgInheritedText, pgInheritedTable, pgList, pgBox, pgTable, pgColumn, pgContent];
var
  Group: TCssStructGroup;
begin
  if (Old = nil) or (New = nil) then
    Exit(False);
  for Group := Low(TCssStructGroup) to High(TCssStructGroup) do
    if (Group in BuildGroups) and (Old.Structs[Group] <> New.Structs[Group]) then
      Exit(False);
  Result := True;
end;

{ Whether a style change alters how the element's own box is made: a
  scroll container or not, a formatting context of its own (overflow,
  columns), legacy line clamping (a block instead of a flex box). Those
  are read when the box is built, so the box is built again. }
function ChangesOwnBox(Old, New: TCssComputedStyle): Boolean;
const
  OwnBoxProperties: array[0..4] of TCssPropertyId = (cpOverflowX, cpOverflowY, cpColumnCount, cpWebkitLineClamp,
    cpWebkitBoxOrient);
var
  Index: Integer;
begin
  if (Old = nil) or (New = nil) then
    Exit(False);
  for Index := Low(OwnBoxProperties) to High(OwnBoxProperties) do
    if not SameComputed(Old.Value(OwnBoxProperties[Index])^, New.Value(OwnBoxProperties[Index])^) then
      Exit(True);
  Result := False;
end;

{ Whether Node is an element with display: none or inside one, below
  its nearest box: what changes in there is not rendered (building the
  box's children again would build nothing for it). Not below a
  replaced box, which may draw its subtree its own way (a select shows
  its selected option). }
function InHiddenSubtree(Node: TNode): Boolean;
var
  Current: TNode;
  Data: PNodeData;
  Hidden: Boolean;
begin
  Hidden := False;
  Current := Node;
  while Current <> nil do
  begin
    Data := ExistingNodeData(Current);
    if Data = nil then
      Exit(False);
    if Data^.Box <> nil then
      Exit(Hidden and (TLayoutBox(Data^.Box).Kind <> bkReplaced));
    if (Data^.Style <> nil) and Data^.Style.IsDisplayNone then
      Hidden := True;
    Current := StyleParentOf(Current);
  end;
  Result := False;
end;

{ Whether layout keeps the same offset for Box under both styles (the
  translation of a transform that only translates, Web.Layout.Dispatch). }
function SameLayoutTranslation(Box: TLayoutBox; Old, New: TCssComputedStyle): Boolean;
var
  OldX, OldY, NewX, NewY: Single;
begin
  TransformTranslation(Old, Box.Width, Box.Height, OldX, OldY);
  TransformTranslation(New, Box.Width, Box.Height, NewX, NewY);
  Result := (OldX = NewX) and (OldY = NewY);
end;

{ Whether the text decoration a box gives its subtree's text differs. }
function DecorationsDiffer(Old, New: TCssComputedStyle): Boolean;
begin
  Result := not SameComputed(Old.Value(cpTextDecorationLine)^, New.Value(cpTextDecorationLine)^) or
    not SameComputed(Old.Value(cpTextDecorationColor)^, New.Value(cpTextDecorationColor)^) or
    not SameComputed(Old.Value(cpTextDecorationThickness)^, New.Value(cpTextDecorationThickness)^) or
    { currentcolor: the box's own colour. }
    ((not ((Old.Value(cpTextDecorationLine)^.Kind = cvKeyword) and
      (TCssKeyword(Old.Value(cpTextDecorationLine)^.Keyword) = kwNone))) and
     not SameComputed(Old.Value(cpColor)^, New.Value(cpColor)^));
end;

procedure TDocumentLayout.StyleChanged(Element: TElement; Change: TStyleChangeKind);
var
  Box: TLayoutBox;
  Data: PNodeData;
  SameBoxes, HadInk: Boolean;
  OldInk, NewInk: TDamageRectangle;
begin
  if FFullRebuild or (FRoot = nil) then
    Exit;
  Box := BoxOf(Element);
  Data := ExistingNodeData(Element);
  MarkNodePaintChanged(Element);
  { Text decorations reach the text of the whole subtree without being
    inherited: its kept items go too. }
  if (Box <> nil) and (Data <> nil) and (Box.Style <> nil) and (Data^.Style <> nil) and
     DecorationsDiffer(Box.Style, Data^.Style) then
    MarkSubtreePaintChanged(Box);
  { The box may have been made from an older style than the one this
    change starts from (styles brought up to date by getComputedStyle
    with no layout between): what counts is how the box's own style
    differs from the new one. jQuery measures a hidden slide shown
    absolutely, hides it, floats it and fades it in; the fade alone
    looked like a paint change, and the slide kept its absolute box
    (python.org's slideshow over the page). }
  if (Box <> nil) and (Data <> nil) and (Box.Style <> Data^.Style) then
    Change := TStyleChangeKind(Max(Ord(Change), Ord(CompareStyles(Box.Style, Data^.Style))));
  { An element that is not displayed draws nothing either way (a change
    of display itself is a change of boxes), nor does one inside a
    subtree that is not. }
  if (Box = nil) and (Change <> scBoxes) and (Data <> nil) and (Data^.Style <> nil) and
    Data^.Style.IsDisplayNone then
    Exit;
  if (Box = nil) and (StyleParentOf(Element) <> nil) and InHiddenSubtree(StyleParentOf(Element)) then
    Exit;
  { A new transform that gives the box the offset layout keeps for it
    (none for one drawn rather than laid out: a turning spinner) changes
    only the painting. }
  if (Change = scMove) and (Box <> nil) and (Data <> nil) and SameLayoutTranslation(Box, Box.Style, Data^.Style) then
    Change := scPaint;
  if (Change = scBoxes) or (Box = nil) or ((Data <> nil) and ChangesOwnBox(Box.Style, Data^.Style)) then
  begin
    DamageNode(Element);
    if StyleParentOf(Element) <> nil then
      MarkBoxesOf(StyleParentOf(Element));
    Exit;
  end;
  SameBoxes := (Data <> nil) and ((Change in [scPaint, scMove]) or
    ((Change = scLayout) and (Box.Kind <> bkReplaced) and ChangesOnlyGeometry(Box.Style, Data^.Style)));
  { Where it drew before (a paint-only change repaints there and where
    it draws now). }
  HadInk := SameBoxes and (Change = scPaint) and BoxInkBounds(Box, OldInk);
  { Same boxes, new style. }
  if (Data <> nil) and (Box.Style <> Data^.Style) then
  begin
    Box.Style.Release;
    Box.Style := Data^.Style.AddRef;
  end;
  if SameBoxes then
  begin
    { The boxes take the new styles; only painting changed, or what a
      layout of the box reads: a new translation lays it out again (its
      offset), as does a new size, margin, padding or border. }
    TakePaintStyles(Box, Element, Data^.Style);
    { The outermost svg's own style is drawn into its image too. }
    if (Box.Kind = bkReplaced) and IsOutermostSvgElement(Element) then
    begin
      MarkBoxesDirty(Element);
      FBoxesChanged := True;
    end;
    if Change <> scPaint then
    begin
      DamageNode(Element);
      Box.MarkNeedsLayout;
      FLayoutDirty := True;
    end
    else if HadInk and BoxInkBounds(Box, NewInk) then
      AddDamage(UniteDamage(OldInk, NewInk))
    else
      DamageNode(Element);
    Exit;
  end;
  DamageNode(Element);
  if Box.Kind = bkReplaced then
    Box.MarkNeedsLayout
  else
    MarkBoxesOf(Element);
  FLayoutDirty := True;
end;

{ The text boxes of Element's own text and the anonymous boxes between
  take the element's new style. }
procedure TDocumentLayout.TakePaintStyles(Box: TLayoutBox; Element: TElement; Style: TCssComputedStyle);
var
  Child: TLayoutBox;
  NewStyle: TCssComputedStyle;
begin
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if (Child.Kind = bkText) and (Child.Node <> nil) and (StyleParentOf(Child.Node) = Element) then
      NewStyle := Style
    else if (bfAnonymous in Child.Flags) and (Child.Node = nil) and not (Child is TTextBox) then
      NewStyle := FBuilder.AnonymousStyleFor(Box.Style)
    else
      NewStyle := nil;
    if (NewStyle <> nil) and (Child.Style <> NewStyle) then
    begin
      Child.Style.Release;
      Child.Style := NewStyle.AddRef;
    end;
    if (bfAnonymous in Child.Flags) and (Child.Node = nil) then
      TakePaintStyles(Child, Element, Style);
    Child := Child.NextSibling;
  end;
end;

procedure TDocumentLayout.TextChanged(Node: TNode);
var
  Box: TLayoutBox;
begin
  NoteChange;
  MarkNodePaintChanged(Node);
  Box := BoxOf(Node);
  if Box <> nil then
  begin
    DamageNode(Node);
    Box.MarkNeedsLayout;
    FLayoutDirty := True;
  end
  else if (StyleParentOf(Node) <> nil) and not InHiddenSubtree(StyleParentOf(Node)) then
  begin
    DamageNode(Node);
    MarkBoxesOf(StyleParentOf(Node));
  end;
  { Text in a subtree that is not displayed changes nothing drawn. }
end;

procedure TDocumentLayout.NodeRemoved(Node: TNode);
var
  Box, Next: TLayoutBox;
begin
  NoteChange;
  MarkNodePaintChanged(Node);
  { The boxes stay until their parent's children are built again; they
    must not reach the node, which may be freed before that, nor what
    the document's resources kept for it (a frame's document, an image),
    which go with it: a display list built from them meanwhile (a layout
    put off) draws nothing there. }
  Box := BoxOf(Node);
  { A node without boxes took nothing drawn with it. }
  if Box <> nil then
    DamageNode(Node);
  while Box <> nil do
  begin
    Next := Box.NextForNode;
    Box.Node := nil;
    Box.NextForNode := nil;
    if Box is TReplacedBox then
    begin
      TReplacedBox(Box).Content := nil;
      TReplacedBox(Box).Image := nil;
    end;
    Box := Next;
  end;
end;

procedure TDocumentLayout.ChildrenChanged(Node: TNode);
begin
  NoteChange;
  MarkNodePaintChanged(Node);
  { Children of a subtree that is not displayed change nothing drawn. }
  if InHiddenSubtree(Node) then
    Exit;
  DamageNode(Node);
  MarkBoxesOf(Node);
end;

{ Elements whose attributes painting reads itself (a text area's
  placeholder, a meter's value, a media element's controls). }
var
  DrawnAttributeElements: array[0..7] of TAtom;

function AttributesDrawn(Element: TElement): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(DrawnAttributeElements) do
    if Element.LocalNameAtom = DrawnAttributeElements[Index] then
      Exit(True);
  Result := False;
end;

procedure AtomizeDrawnAttributeElements;
const
  Names: array[0..7] of string = ('textarea', 'button', 'meter', 'progress', 'audio', 'video', 'canvas', 'option');
var
  Index: Integer;
begin
  for Index := 0 to High(Names) do
    DrawnAttributeElements[Index] := Atomize(Names[Index]);
end;

procedure TDocumentLayout.AttributeChanged(Node: TNode);
var
  Box: TLayoutBox;
begin
  NoteChange;
  MarkNodePaintChanged(Node);
  Box := BoxOf(Node);
  if (Box <> nil) and (Box.Kind = bkReplaced) then
  begin
    TakeElementImage(TReplacedBox(Box), TElement(Node));
    Box.MarkNeedsLayout;
    FLayoutDirty := True;
  end
  else if (Box <> nil) and (Box.Kind = bkTableCell) then
  begin
    Box.MarkNeedsLayout;
    FLayoutDirty := True;
  end
  else if TElement(Node).IsHtmlElement(AtomInput) or TElement(Node).IsHtmlElement(AtomSelect) or
    TElement(Node).IsHtmlElement(AtomDetails) then
    { A control's content, or a details element opened or closed. }
    MarkBoxesOf(Node)
  else if (TElement(Node).NamespaceId = NamespaceHtml) and not AttributesDrawn(TElement(Node)) then
    { An attribute of an HTML element is drawn only through the style
      it gives (told apart as a style change), the elements above, and
      the controls painting reads (AttributesDrawn). Inline SVG draws
      its elements' attributes. }
    Exit
  else if (Box = nil) and TElement(Node).IsSvg then
    { An attribute no style shows (a filter primitive's): the outermost
      svg makes its image again. }
    MarkBoxesOf(Node);
  { What painting reads changes the display list (a control's item
    never compares equal; an image's pointer is in its item), so the
    lists compared find it; inline SVG draws attributes into an image
    the list cannot see. }
  DamageNode(Node);
end;

procedure TDocumentLayout.ResourcesChanged(Change: TResourceChange);
var
  Element: TElement;
  Box: TLayoutBox;
  OldWidth, OldHeight: Single;
  Ink: TDamageRectangle;
begin
  NoteChange;
  case Change of
    rcFonts:
      begin
        { Faces changed under the fonts: everything is measured again. }
        DamageAll;
        FFullRebuild := True;
        FLayoutDirty := True;
        Exit;
      end;
    rcFrames:
      begin
        DamageLayout;
        ForgetPaintedItems;
        TakeFrames;
        Exit;
      end;
    rcImagePixels:
      begin
        { Pixels changed in place in images the list draws (a canvas):
          their pixel generation moved, which the lists compared see
          (where those images are drawn is what is painted). }
        DamageLayout;
        Exit;
      end;
    rcStyleSheets:
      begin
        DamageLayout;
        Exit;
      end;
  end;
  { An element's image arrived: its replaced box takes it and is laid
    out again only when the image's natural size is another (as Gecko
    reflows an image frame only then); else its ink is painted again.
    A url() image changes no replaced box: the display lists tell what
    it changed. }
  Element := FResources.ChangedImageElement;
  if (FRoot <> nil) and (Element <> nil) and FResources.ChangedImagePixelsOnly then
  begin
    { Pixels dropped far from view or decoded again: the same image of
      the same size, only its item is made again. }
    Box := BoxOf(Element);
    if Box <> nil then
    begin
      if BoxInkBounds(Box, Ink) then
        AddDamage(Ink)
      else
        DamageAll;
      MarkPaintChanged(Box);
    end;
    Exit;
  end;
  { A new image may be far from view. }
  FImageSweepDue := True;
  if (FRoot = nil) or (Element = nil) then
  begin
    { Which boxes draw a url() image is not known here. }
    ForgetPaintedItems;
    DamageLayout;
    Exit;
  end;
  Box := BoxOf(Element);
  if (Box is TReplacedBox) and (TReplacedBox(Box).Image <> FResources.ElementImage(Element)) and
     not IsOutermostSvgElement(Element) then
  begin
    OldWidth := TReplacedBox(Box).NaturalWidth;
    OldHeight := TReplacedBox(Box).NaturalHeight;
    if BoxInkBounds(Box, Ink) then
      AddDamage(Ink)
    else
      DamageAll;
    TakeElementImage(TReplacedBox(Box), Element);
    if (TReplacedBox(Box).NaturalWidth <> OldWidth) or (TReplacedBox(Box).NaturalHeight <> OldHeight) then
    begin
      DamageLayout;
      Box.MarkNeedsLayout;
      FLayoutDirty := True;
    end;
  end
  else
    DamageLayout;
end;

{ Frames came or went: their boxes show the new content. }
procedure TDocumentLayout.TakeFrames;
var
  Node: TNode;
  Box: TLayoutBox;
begin
  if FRoot = nil then
    Exit;
  Node := FDocument;
  while Node <> nil do
  begin
    Box := BoxOf(Node);
    if (Box <> nil) and (Box is TReplacedBox) and Node.IsElement then
      TReplacedBox(Box).Content := FResources.ElementFrame(TElement(Node));
    Node := Node.NextInShadowIncludingTree(FDocument);
  end;
end;

{ A frame shows nothing without a box, at a zero size or when its
  element is hidden: like a display: none frame in other engines, its
  document keeps running scripts but is not styled, laid out or painted
  until it shows (script asking for its geometry lays it out). }
function TDocumentLayout.FrameShown(Box: TLayoutBox): Boolean;
begin
  Result := (Box <> nil) and (Box is TReplacedBox) and (Box.ContentWidth > 0) and (Box.ContentHeight > 0) and
    (Box.Style <> nil) and (Box.Style.Keyword(cpVisibility) = kwVisible);
end;

{ Each shown frame's document laid out at its box's content size. }
procedure TDocumentLayout.UpdateFrames;
var
  Index: Integer;
  Content: TEmbeddedContent;
  Box: TLayoutBox;
  Shown: Boolean;
begin
  Index := 0;
  while Index < FResources.FrameCount do
  begin
    Content := FResources.FrameContentAt(Index);
    Box := BoxOf(FResources.FrameElementAt(Index));
    Shown := FrameShown(Box);
    { Far from the viewport it waits until it comes near. }
    if Shown and (BoxDistanceFromViewport(Self, Box) > FViewportHeight * NearViewports) then
      Shown := Content.Shown and (BoxDistanceFromViewport(Self, Box) <= FViewportHeight * FarViewports);
    if (Box <> nil) and (Box is TReplacedBox) then
      Content.SetViewport(Box.ContentWidth, Box.ContentHeight, FScale)
    else
      Content.SetViewport(0, 0, FScale);
    Content.SetShown(Shown);
    if Shown and Content.NeedsUpdate then
      Content.Update;
    Inc(Index);
  end;
end;

function TDocumentLayout.FramesNeedUpdate: Boolean;
var
  Index: Integer;
  Content: TEmbeddedContent;
begin
  for Index := 0 to FResources.FrameCount - 1 do
  begin
    Content := FResources.FrameContentAt(Index);
    if Content.Shown and Content.NeedsUpdate then
      Exit(True);
  end;
  Result := False;
end;

function TDocumentLayout.GetPaintVersion: LongWord;
var
  Index: Integer;
  Sum: QWord;
begin
  Sum := FPaintVersion;
  for Index := 0 to FResources.FrameCount - 1 do
    Sum := (Sum + FResources.FrameContentAt(Index).PaintVersion) and $FFFFFFFF;
  Result := LongWord(Sum);
end;

procedure TDocumentLayout.TakeElementImage(Box: TReplacedBox; Element: TElement);
begin
  MarkPaintChanged(Box);
  Box.Image := FResources.ElementImage(Element);
  { Inline SVG has no loaded image: it draws its own subtree. }
  if Box.Image = nil then
    Box.Image := FBuilder.OwnImageOf(Element);
  if not FResources.ElementImageNaturalSize(Element, Box.NaturalWidth, Box.NaturalHeight) then
  begin
    Box.NaturalWidth := 0;
    Box.NaturalHeight := 0;
  end;
end;

procedure TDocumentLayout.RebuildDirtyBoxes(Node: TNode);
var
  Data: PNodeData;
  Child: TNode;
  Box: TLayoutBox;
  Cursor: TFlatTreeCursor;
begin
  Data := ExistingNodeData(Node);
  if Data = nil then
    Exit;
  if ndBoxesDirty in Data^.Flags then
  begin
    Box := TLayoutBox(Data^.Box);
    if Box <> nil then
      FBuilder.BuildChildren(Box);
    Data^.Flags := Data^.Flags - [ndBoxesDirty, ndDescendantBoxesDirty];
    Exit;
  end;
  if not (ndDescendantBoxesDirty in Data^.Flags) then
    Exit;
  Exclude(Data^.Flags, ndDescendantBoxesDirty);
  Child := FlatTreeFirstChild(Node, Cursor);
  while Child <> nil do
  begin
    RebuildDirtyBoxes(Child);
    Child := FlatTreeNextChild(Cursor);
  end;
end;

function TDocumentLayout.NeedsUpdate: Boolean;
var
  Data: PNodeData;
begin
  Data := ExistingNodeData(FDocument);
  Result := FFullRebuild or FBoxesChanged or FLayoutDirty or (FRoot = nil) or FStyler.StylesDirty or
    ((Data <> nil) and (ndDescendantBoxesDirty in Data^.Flags));
  if (FRoot <> nil) and ([bfNeedsLayout, bfChildNeedsLayout] * FRoot.Flags <> []) then
    Result := True;
  if not Result and (FResources.FrameCount > 0) then
    Result := FramesNeedUpdate;
  if not Result then
    Result := FResources.ImageProvidersPending;
  if not Result then
    Result := ImageSweepWanted;
end;

procedure TDocumentLayout.UpdateStyles;
begin
  if not FStyler.StylesDirty then
    Exit;
  EnterPhase(PhaseStyle);
  try
    FStyler.UpdateStyles;
  finally
    LeavePhase;
  end;
end;

function TDocumentLayout.AnimationsRunning: Boolean;
var
  Index: Integer;
begin
  if FStyler.Animations.Running then
    Exit(True);
  for Index := 0 to FResources.FrameCount - 1 do
    if FResources.FrameContentAt(Index).AnimationsRunning then
      Exit(True);
  Result := False;
end;

procedure TDocumentLayout.AdvanceAnimations;
var
  Index: Integer;
begin
  if FStyler.Animations.Running then
    FStyler.Animations.MarkDue;
  for Index := 0 to FResources.FrameCount - 1 do
    FResources.FrameContentAt(Index).AdvanceAnimations;
end;

procedure TDocumentLayout.AdvanceImageAnimations(Now: QWord; ReducedMotion: Boolean; var NextDue: Int64);
var
  Index: Integer;
begin
  FResources.AdvanceImageAnimations(Now, ReducedMotion, NextDue);
  for Index := 0 to FResources.FrameCount - 1 do
    FResources.FrameContentAt(Index).AdvanceImageAnimations(Now, ReducedMotion, NextDue);
end;

procedure TDocumentLayout.QueueRenderingEvents(Loop: TEventLoop);
begin
  QueueAnimationEvents(Loop, FDocument, TakeAnimationEvents);
  FScrollTargets.Queue(Loop, FDocument);
  FramesQueueRenderingEvents(Loop);
end;

procedure TDocumentLayout.FramesQueueRenderingEvents(Loop: TEventLoop);
var
  Index: Integer;
begin
  for Index := 0 to FResources.FrameCount - 1 do
    FResources.FrameContentAt(Index).QueueRenderingEvents(Loop);
end;

function TDocumentLayout.ScrollEventsPending: Boolean;
begin
  Result := FScrollTargets.Pending;
end;

function TDocumentLayout.TakeAnimationEvents: TPendingAnimationEventArray;
begin
  Result := FStyler.Animations.TakeEvents;
end;

procedure TDocumentLayout.SetAnimationClock(Clock: TAnimationClock);
begin
  FStyler.Animations.Clock := Clock;
end;

function TDocumentLayout.BoxContentSize(Box: TObject; out Width, Height: Double): Boolean;
begin
  Width := TLayoutBox(Box).ContentWidth;
  Height := TLayoutBox(Box).ContentHeight;
  Result := True;
end;

{ After a layout: the elements whose size container queries (or
  container units) were told and now have another have their subtrees
  styled again; True if there were any. }
function TDocumentLayout.RestyleChangedContainers: Boolean;
var
  Node, Next: TNode;
  Data: PNodeData;
  Known: Boolean;
  Width, Height: Double;
begin
  Result := False;
  Node := FDocument;
  while Node <> nil do
  begin
    Next := Node.NextInShadowIncludingTree(FDocument);
    Data := ExistingNodeData(Node);
    if (Data <> nil) and Data^.ContainerQueried then
    begin
      Known := (Data^.Box <> nil) and BoxContentSize(Data^.Box, Width, Height);
      if (Known <> Data^.QueriedKnown) or
        (Known and ((Abs(Width - Data^.QueriedWidth) > 0.01) or (Abs(Height - Data^.QueriedHeight) > 0.01))) then
      begin
        Data^.ContainerQueried := False;
        MarkSubtreeStyleDirty(Node);
        Result := True;
      end;
    end;
    Node := Next;
  end;
end;

procedure TDocumentLayout.Update;
const
  { Styles that depend on container sizes change the sizes: a few
    rounds of style and layout, not a loop. }
  ContainerRounds = 3;
var
  Round: Integer;
begin
  { Elements drawing their own images (canvases) give their new pixels. }
  FResources.TakeProvidedImages;
  Round := 0;
  repeat
    EnterPhase(PhaseStyle);
    try
      FStyler.UpdateStyles;
    finally
      LeavePhase;
    end;
    if FFullRebuild or FBoxesChanged or (FRoot = nil) then
    begin
      { A tree made again keeps none of the items painted from it. }
      if FFullRebuild or (FRoot = nil) then
        ForgetPaintedItems;
      Inc(FTreeGeneration);
      EnterPhase(PhaseBoxes);
      try
        UpdateBoxes;
      finally
        LeavePhase;
      end;
    end;
    if not (FLayoutDirty or ([bfNeedsLayout, bfChildNeedsLayout] * FRoot.Flags <> [])) then
      Break;
    Inc(FTreeGeneration);
    FImageSweepDue := True;
    LayOut;
    Inc(Round);
  until (Round >= ContainerRounds) or not FStyler.Adapter.ContainersQueried or not RestyleChangedContainers;
  if FResources.FrameCount > 0 then
    UpdateFrames;
  if ImageSweepWanted then
    SweepImages;
  FParserChanges := False;
  FOtherChanges := False;
end;

const
  ImageSweepInterval = 1000;

procedure TDocumentLayout.RequestImageSweep;
begin
  FImageSweepDue := True;
end;

function TDocumentLayout.ImageSweepWanted: Boolean;
begin
  Result := FImageSweepDue or (FImagesWaiting and (GetTickCount64 >= FNextImageSweep));
end;

procedure TDocumentLayout.SweepImages;
var
  ScrollX: Single;
begin
  FImageSweepDue := False;
  FNextImageSweep := GetTickCount64 + ImageSweepInterval;
  GetScrollOffset(nil, ScrollX, FLastSweepScrollY);
  FImagesWaiting := SweepElementImages(Self, FResources);
end;

{ The @position-try style of an anchored box's element. }
function TDocumentLayout.PositionTryStyleFor(Box: TLayoutBox; const Name: string): TCssComputedStyle;
begin
  Result := nil;
  if (Box.Node <> nil) and Box.Node.IsElement and not (bfBefore in Box.Flags) and not (bfAfter in Box.Flags) then
    Result := FStyler.PositionTryStyle(TElement(Box.Node), Name);
end;

procedure TDocumentLayout.NoteChange;
begin
  if (FDocument <> nil) and (FDocument.ParserMutating > 0) then
    FParserChanges := True
  else
    FOtherChanges := True;
end;

procedure TDocumentLayout.MarkNodePaintChanged(Node: TNode);
var
  Box: TLayoutBox;
begin
  while Node <> nil do
  begin
    Box := BoxOf(Node);
    if Box <> nil then
    begin
      MarkPaintChanged(Box);
      Exit;
    end;
    Node := Node.ParentNode;
  end;
  { Nothing drawn above it has a box: the root's items go. }
  MarkPaintChanged(FRoot);
end;

procedure TDocumentLayout.ForgetPaintedItems;
begin
  Inc(FPaintReuseGeneration);
end;

function TDocumentLayout.DueOnlyToParser: Boolean;
begin
  Result := FParserChanges and not FOtherChanges and (FRoot <> nil) and not FFullRebuild;
end;

{ Lays out the box tree in the viewport. }
procedure TDocumentLayout.LayOut;
var
  Input: TLayoutInput;
  Viewport: TLayoutBox;
  SavedTryQuery: TPositionTryStyleQuery;
begin
  Viewport := FRoot;
  EnterPhase(PhaseLayout);
  SavedTryQuery := PositionTryStyleQuery;
  PositionTryStyleQuery := @PositionTryStyleFor;
  try
    FillChar(Input, SizeOf(Input), 0);
    Input.AvailableWidth := FViewportWidth;
    Input.ContainingHeight := FViewportHeight;
    Input.WidthMode := wmStretch;
    Input.FixedWidth := -1;
    Input.FixedHeight := -1;
    Input.ViewportWidth := FViewportWidth;
    Input.ViewportHeight := FViewportHeight;
    FFixedBoxes.Clear;
    Input.FixedBoxes := FFixedBoxes;
    LayoutBox(Viewport, Input);
    LayoutPositionedBoxes(Viewport, FFixedBoxes, Input);
    ClearMarksAboveFixedBoxes;
    ComputeScrollExtents;
    FLayoutDirty := False;
    DamageLayout;
  finally
    PositionTryStyleQuery := SavedTryQuery;
    LeavePhase;
  end;
end;

{ A layout inside a fixed box may mark the way up for layout (a block
  laid out again beside floats, a cell grown to its row), then lay the
  box out at once. Fixed boxes are laid out after the viewport, so the
  marks stay on boxes laid out already: the tree would look dirty after
  every layout, and every question script asks about geometry would lay
  the page out again. }
procedure TDocumentLayout.ClearMarksAboveFixedBoxes;
var
  Index: Integer;
  Ancestor: TLayoutBox;
begin
  for Index := 0 to FFixedBoxes.Count - 1 do
  begin
    Ancestor := FFixedBoxes.Boxes[Index].Parent;
    while (Ancestor <> nil) and (bfChildNeedsLayout in Ancestor.Flags) do
    begin
      Exclude(Ancestor.Flags, bfChildNeedsLayout);
      Ancestor := Ancestor.Parent;
    end;
  end;
end;

{ The box tree brought up to date with the styles: built whole the first
  time (and after a full rebuild), else the dirty subtrees again. }
procedure TDocumentLayout.UpdateBoxes;
var
  Data: PNodeData;
begin
  if FFullRebuild or (FRoot = nil) then
  begin
    FreeBoxTree(FRoot);
    FBuilder.ClearCaches;
    FRoot := FBuilder.BuildTree(FDocument);
    FFullRebuild := False;
    FBoxesChanged := True;
    Data := NodeDataOf(FDocument);
    Data^.Flags := Data^.Flags - [ndBoxesDirty, ndDescendantBoxesDirty];
  end
  else if FBoxesChanged then
    RebuildDirtyBoxes(FDocument);
  if FBoxesChanged then
  begin
    ResolveGeneratedContent(FRoot, @FStyler.Engine.Rules.FindCounterStyle);
    FBoxesChanged := False;
    DamageLayout;
  end;
end;

{ The scrollable overflow of each scroll container (and the viewport),
  found again only where the layout changed something. }
procedure TDocumentLayout.ComputeScrollExtents;
begin
  UpdateScrollableOverflow(FRoot);
  FRoot.ScrollWidth := Max(Max(0, FRoot.DescendantRight), FViewportWidth);
  FRoot.ScrollHeight := Max(Max(0, FRoot.DescendantBottom), FViewportHeight);
  SetScrollOffset(nil, FRoot.ScrollX, FRoot.ScrollY);
end;

function TDocumentLayout.DocumentWidth: Single;
begin
  if FRoot = nil then
    Result := 0
  else
    Result := FRoot.ScrollWidth;
end;

function TDocumentLayout.DocumentHeight: Single;
begin
  if FRoot = nil then
    Result := 0
  else
    Result := FRoot.ScrollHeight;
end;

{ A scroll container shows a bar unless its overflow is hidden or clipped
  or it asks for none (scrollbar-width: none: the page scrolls it its own
  way). }
function ShowsBar(Style: TCssComputedStyle; Id: TCssPropertyId): Boolean;
begin
  Result := (Style <> nil) and KeywordIn(Style.Keyword(Id), [kwAuto, kwScroll]) and
    (Style.Keyword(cpScrollbarWidth) <> kwNone);
end;

procedure CollectScrollers(Box: TLayoutBox; var List: TScrollContainerArray; var Count: Integer;
  Transparent: Boolean);
var
  Child: TLayoutBox;
  X, Y: Single;
  Hidden, Shown: Boolean;
begin
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    Hidden := Transparent or ((Child.Style <> nil) and (Child.Style.Value(cpOpacity)^.Number <= 0));
    if bfScrollContainer in Child.Flags then
    begin
      if Count >= Length(List) then
        SetLength(List, Count * 2 + 4);
      Child.AbsolutePosition(X, Y);
      List[Count].Box := Child;
      List[Count].Node := Child.Node;
      List[Count].X := X + Child.Border[sideLeft];
      List[Count].Y := Y + Child.Border[sideTop];
      List[Count].Width := Child.Width - Child.Border[sideLeft] - Child.Border[sideRight];
      List[Count].Height := Child.Height - Child.Border[sideTop] - Child.Border[sideBottom];
      List[Count].ScrollWidth := Child.ScrollWidth;
      List[Count].ScrollHeight := Child.ScrollHeight;
      List[Count].ScrollX := Child.ScrollX;
      List[Count].ScrollY := Child.ScrollY;
      Shown := not Hidden and (Child.Style <> nil) and (Child.Style.Keyword(cpVisibility) = kwVisible);
      List[Count].BarX := Shown and ShowsBar(Child.Style, cpOverflowX);
      List[Count].BarY := Shown and ShowsBar(Child.Style, cpOverflowY);
      Inc(Count);
    end;
    CollectScrollers(Child, List, Count, Hidden);
    Child := Child.NextSibling;
  end;
end;

function TDocumentLayout.ScrollContainers: TScrollContainerArray;
var
  Count: Integer;
begin
  Result := nil;
  if FRoot = nil then
    Exit;
  SetLength(Result, 4);
  Result[0].Box := FRoot;
  Result[0].Node := nil;
  Result[0].X := 0;
  Result[0].Y := 0;
  Result[0].Width := FViewportWidth;
  Result[0].Height := FViewportHeight;
  Result[0].ScrollWidth := FRoot.ScrollWidth;
  Result[0].ScrollHeight := FRoot.ScrollHeight;
  Result[0].ScrollX := FRoot.ScrollX;
  Result[0].ScrollY := FRoot.ScrollY;
  Result[0].BarX := ViewportShowsBar(FDocument, cpOverflowX);
  Result[0].BarY := ViewportShowsBar(FDocument, cpOverflowY);
  Count := 1;
  CollectScrollers(FRoot, Result, Count, False);
  SetLength(Result, Count);
end;

procedure TDocumentLayout.SetScrollOffset(Node: TNode; X, Y: Single);
var
  Box: TLayoutBox;
  Width, Height: Single;
begin
  if Node = nil then
  begin
    Box := FRoot;
    Width := FViewportWidth;
    Height := FViewportHeight;
  end
  else
  begin
    Box := BoxOf(Node);
    if (Box = nil) or not (bfScrollContainer in Box.Flags) then
      Exit;
    Width := Box.Width - Box.Border[sideLeft] - Box.Border[sideRight];
    Height := Box.Height - Box.Border[sideTop] - Box.Border[sideBottom];
  end;
  if Box = nil then
    Exit;
  X := Min(X, Box.ScrollWidth - Width);
  Y := Min(Y, Box.ScrollHeight - Height);
  if X < 0 then
    X := 0;
  if Y < 0 then
    Y := 0;
  if (X <> Box.ScrollX) or (Y <> Box.ScrollY) then
  begin
    Box.ScrollX := X;
    Box.ScrollY := Y;
    FScrollTargets.Add(Node);
    if Node = nil then
    begin
      Inc(FPaintVersion);
      FViewportScrolled := True;
      Inc(FViewportScrolls);
      if Abs(Y - FLastSweepScrollY) > FViewportHeight / 4 then
        FImageSweepDue := True;
    end
    else
    begin
      { Its content moves within it. }
      MarkPaintChanged(Box);
      DamageLayout;
      FImageSweepDue := True;
    end;
  end;
end;

procedure TDocumentLayout.DamageAll;
begin
  Inc(FPaintVersion);
  FDamageWhole := True;
  ForgetPaintedItems;
end;

procedure TDocumentLayout.DamageLayout;
begin
  Inc(FPaintVersion);
  FDamageLayout := True;
end;

function InForeignContent(Node: TNode): Boolean;
begin
  while Node <> nil do
  begin
    if Node.IsElement and (TElement(Node).NamespaceId <> NamespaceHtml) then
      Exit(True);
    Node := Node.ParentNode;
  end;
  Result := False;
end;

procedure TDocumentLayout.DamageNode(Node: TNode);
begin
  if InForeignContent(Node) then
    DamageAll
  else
    DamageLayout;
end;

const
  { More rectangles than this are joined into one. }
  MaximumDamageRectangles = 16;

procedure TDocumentLayout.AddDamage(const Rectangle: TDamageRectangle);
var
  Index: Integer;
begin
  Inc(FPaintVersion);
  if FDamageWhole then
    Exit;
  if FDamageCount >= MaximumDamageRectangles then
  begin
    for Index := 1 to FDamageCount - 1 do
      FDamage[0] := UniteDamage(FDamage[0], FDamage[Index]);
    FDamageCount := 1;
  end;
  if FDamageCount >= Length(FDamage) then
    SetLength(FDamage, MaximumDamageRectangles + 1);
  FDamage[FDamageCount] := Rectangle;
  Inc(FDamageCount);
end;

function TDocumentLayout.PaintDamage(out Rectangles: TDamageRectangleArray): Boolean;
var
  ListChanged: Boolean;
begin
  Result := PaintDamage(Rectangles, ListChanged) and not ListChanged and not FViewportScrolled;
end;

function TDocumentLayout.PaintDamage(out Rectangles: TDamageRectangleArray; out ListChanged: Boolean): Boolean;
var
  Index, Count: Integer;
  Content: TEmbeddedContent;
  Box: TLayoutBox;
  Bounds: TDamageRectangle;
begin
  Rectangles := nil;
  ListChanged := False;
  if PaintVersion = FAcknowledgedVersion then
    Exit(True);
  ListChanged := FDamageLayout;
  if FDamageWhole or (FResources.FrameCount <> Length(FAcknowledgedFrames)) then
    Exit(False);
  Rectangles := Copy(FDamage, 0, FDamageCount);
  Count := FDamageCount;
  { A frame whose document changed repaints its box (an advertisement
    turning in its corner). }
  for Index := 0 to FResources.FrameCount - 1 do
  begin
    Content := FResources.FrameContentAt(Index);
    if Content <> FAcknowledgedFrames[Index] then
      Exit(False);
    if Content.PaintVersion = FAcknowledgedFrameVersions[Index] then
      Continue;
    Box := BoxOf(FResources.FrameElementAt(Index));
    if Box = nil then
      Continue;
    if not BoxInkBounds(Box, Bounds) then
      Exit(False);
    SetLength(Rectangles, Count + 1);
    Rectangles[Count] := Bounds;
    Inc(Count);
  end;
  Result := True;
end;

procedure TDocumentLayout.AcknowledgePaint;
var
  Index: Integer;
begin
  FAcknowledgedVersion := PaintVersion;
  FAcknowledgedOwnVersion := FPaintVersion;
  SetLength(FAcknowledgedFrames, FResources.FrameCount);
  SetLength(FAcknowledgedFrameVersions, FResources.FrameCount);
  for Index := 0 to FResources.FrameCount - 1 do
  begin
    FAcknowledgedFrames[Index] := FResources.FrameContentAt(Index);
    FAcknowledgedFrameVersions[Index] := FResources.FrameContentAt(Index).PaintVersion;
  end;
  FDamageWhole := False;
  FDamageLayout := False;
  FViewportScrolled := False;
  FDamageCount := 0;
end;

function TDocumentLayout.DisplayListVersion: LongWord;
begin
  Result := FPaintVersion - FViewportScrolls;
end;

procedure TDocumentLayout.GetScrollOffset(Node: TNode; out X, Y: Single);
var
  Box: TLayoutBox;
begin
  X := 0;
  Y := 0;
  if Node = nil then
    Box := FRoot
  else
    Box := BoxOf(Node);
  if Box = nil then
    Exit;
  X := Box.ScrollX;
  Y := Box.ScrollY;
end;

function TDocumentLayout.NodeBounds(Node: TNode; out X, Y, Width, Height: Single): Boolean;
var
  Box: TLayoutBox;
begin
  Box := BoxOf(Node);
  X := 0;
  Y := 0;
  Width := 0;
  Height := 0;
  Result := (Box <> nil) and BoxBounds(Box, X, Y, Width, Height);
end;

initialization
  AtomizeDrawnAttributeElements;
end.
