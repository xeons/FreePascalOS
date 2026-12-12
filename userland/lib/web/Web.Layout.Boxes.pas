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
  The box tree.

  Boxes are made from the DOM and the computed styles
  (Web.Layout.TreeBuilder): one per element that generates a box, one
  per text node with something to show (not one per word or line), one
  per ::before, ::after and ::marker, and anonymous ones where CSS needs
  them (block boxes around runs of inline content beside blocks, the
  viewport). A box knows its node (nil when anonymous), its style (a
  reference), its kind and its tree links.

  Geometry is in CSS pixels, as singles: a box's border box position is
  relative to the border box of its nearest ancestor that is not an
  inline box (inline boxes are drawn from line fragments and have no
  position of their own), so moving a subtree moves one number. The
  used margins, borders and padding are kept for painting and hit
  testing.

  A block container whose children are inline keeps its lines as two
  compact arrays (TInlineContent): line boxes, and fragments (a piece
  of text of one text box, an atomic inline, or the part of an inline
  box on one line). Text is not copied into fragments: a fragment is a
  byte range of its text box's text.
}
unit Web.Layout.Boxes;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom, Css.ComputedStyle, Image.Model, Web.Text.FontInstances;

const
  { A box's DescendantRight and DescendantBottom when nothing below it
    reaches out. }
  NoDescendantExtent = -1.0e30;

type
  TBoxKind = (
    { A block container (block, list-item, flow-root, inline-block's
      inside, table cells and captions). }
    bkBlock,
    { A non-atomic inline box (span, a, em ...). }
    bkInline,
    bkText,
    { <br>. }
    bkLineBreak,
    { An element whose content is outside CSS (img, video, canvas ...). }
    bkReplaced,
    bkFlex,
    bkGrid,
    bkTable,
    bkTableRowGroup,
    bkTableRow,
    bkTableCell,
    bkTableColumn,
    bkTableColumnGroup,
    bkTableCaption,
    { The initial containing block, root of the tree. }
    bkViewport);

  TBoxFlag = (
    bfAnonymous,
    { Its outer display is inline (an atomic inline unless bkInline). }
    bfInlineLevel,
    bfFloatLeft,
    bfFloatRight,
    { position: absolute or fixed. }
    bfAbsolute,
    bfFixed,
    { position: relative or sticky. }
    bfRelative,
    bfSticky,
    { It establishes a block formatting context. }
    bfNewFormattingContext,
    { Its children are inline-level (it has an inline formatting context). }
    bfChildrenInline,
    bfNeedsLayout,
    bfChildNeedsLayout,
    bfStackingContext,
    bfClipsOverflow,
    bfScrollContainer,
    bfBefore,
    bfAfter,
    bfMarker,
    bfOutsideMarker,
    bfListItem,
    bfRootElement,
    { A block-level box inside an inline formatting context. }
    bfBlockInInline,
    { Its layout used floats from outside it. }
    bfSawOutsideFloats,
    { Absolutely positioned boxes below it have a containing block
      above it (EscapingPositioned, EscapingFixed: a skipped layout
      hands them to that containing block again). }
    bfHasEscapingAbsolute,
    { Its layout placed floats in a formatting context outside it: a
      skipped layout would leave them out of that context, and the boxes
      after it would not flow around them. }
    bfHasEscapingFloats,
    { A table with collapsing borders, or one of its cells: its used
      borders are its CollapsedBorder (halves of the collapsed edges). }
    bfCollapsedBorders,
    { Its Measured* fields hold a measuring layout's result that is still
      good (nothing in it changed since). }
    bfMeasured,
    { Its layout now is the one MeasureBox made with no height given
      from outside (FixedHeight -1): a flex or grid container that then
      gives it the height that layout came to may keep it
      (Web.Layout.Dispatch). }
    bfLaidOutToMeasure,
    { A box below it resolves a height, a min or max height, a vertical
      offset or a flex basis against its content height (or one of those
      boxes' own heights depend on it in turn): whether its height is
      definite matters to its children, so a measuring layout without a
      height does not stand for one with it. }
    bfChildrenUseHeight,
    { It was laid out (its DescendantRight and DescendantBottom are to be
      found again), or a box below it was. }
    bfOverflowDirty,
    bfChildOverflowDirty,
    { Neither it nor a box below it has generated text or touches a
      counter (Web.Layout.Counters passes it by); forgotten when the box
      or something below it changes. }
    bfCounterFree,
    { position-visibility hides it (CSS Anchor Positioning 1, 4.5): it
      and its subtree are neither painted nor hit. }
    bfAnchorHidden,
    { A ruby container (CSS Ruby 1): an atomic inline whose children are
      its bases and annotations (Web.Layout.Ruby). }
    bfRuby,
    { A ruby annotation (rt, rtc) inside a ruby container. }
    bfRubyText);
  TBoxFlags = set of TBoxFlag;

  TLayoutBox = class;
  TLayoutBoxList = array of TLayoutBox;

  TBoxSide = (sideTop, sideRight, sideBottom, sideLeft);
  TBoxEdges = array[TBoxSide] of Single;

  TFragmentKind = (fkText, fkAtomic, fkInlineBox, fkLineBreak);

  TLineFragment = record
    Box: TObject;
    Kind: TFragmentKind;
    { fkInlineBox: whether its start (left) and end (right) edges are on
      this line. }
    HasStart, HasEnd: Boolean;
    { Bytes of the text box's text. }
    TextStart, TextLength: Integer;
    { The fragment's box relative to the container's border box: for
      text the font's ascent to descent; for an inline box its border
      box; for an atomic inline its margin box. }
    X, Y, Width, Height: Single;
    { The baseline, relative to the container's border box. }
    Baseline: Single;
    { Extra space added after each space (text-align: justify,
      word-spacing) and after each character (letter-spacing). }
    SpaceExtra: Single;
    LetterExtra: Single;
    { Hidden behind a line's ellipsis (text-overflow): not painted. }
    Clipped: Boolean;
  end;
  PLineFragment = ^TLineFragment;

  TLineBoxRecord = record
    Top, Height, Baseline: Single;
    FirstFragment, FragmentCount: Integer;
  end;

  { An ellipsis drawn at the end of a line (text-overflow, line clamping):
    where its pen starts and its baseline, relative to the container's
    border box, in the container's font and colour. }
  TLineEllipsis = record
    X, Baseline: Single;
  end;

  TInlineContent = class
  public
    Lines: array of TLineBoxRecord;
    LineCount: Integer;
    Fragments: array of TLineFragment;
    FragmentCount: Integer;
    Ellipses: array of TLineEllipsis;
    EllipsisCount: Integer;
    { The inline items (Web.Layout.InlineItems), owned; ItemsValid until
      the content changes. }
    Items: TObject;
    ItemsValid: Boolean;
    destructor Destroy; override;
    procedure Clear;
    function AddFragment: PLineFragment;
    procedure AddLine(const Line: TLineBoxRecord);
  end;

  { Items a display list build made for a box (Web.Paint.Builder), kept
    for the next build to copy instead of making them again while the
    box and what is below it did not change (PaintStamp). Kind: what
    was painted (a flow phase, a layer); Epoch: the build whose list
    holds the items, First and Count where; the box's place and size
    then; LogIndex: its entry in that build's record of ranges. }
  TBoxPaintRange = record
    Kind: Byte;
    Epoch: LongWord;
    LogIndex, First, Count: Integer;
    X, Y, Width, Height: Single;
  end;

  TLayoutBox = class
  public
    Node: TNode;
    Style: TCssComputedStyle;
    Kind: TBoxKind;
    Flags: TBoxFlags;
    Parent, FirstChild, LastChild, PreviousSibling, NextSibling: TLayoutBox;
    { The next box made for the same node (pseudo-element boxes, the
      marker), for detaching them when the node goes. }
    NextForNode: TLayoutBox;
    X, Y, Width, Height: Single;
    Margin, Border, Padding: TBoxEdges;
    { position: relative's offset (painting and hit testing add it). }
    RelativeX, RelativeY: Single;
    { Where an absolutely positioned box would have been (relative to
      its layout parent's border box). }
    StaticX, StaticY: Single;
    { The available width it was last laid out for (incremental layout). }
    LastAvailableWidth: Single;
    { The height given from outside (-1 none) and the containing block
      height it was laid out with. }
    LastFixedHeight, LastContainingHeight: Single;
    { The edges that layout left (a skipped layout gives them back: its
      parent may have resolved them for another width meanwhile). }
    LaidOutMargin, LaidOutBorder, LaidOutPadding: TBoxEdges;
    { The absolutely positioned (and fixed) boxes below it whose
      containing block is above it, as its last layout met them. }
    EscapingPositioned, EscapingFixed: TLayoutBoxList;
    { The last layout made only to measure the box (flex lines and grid
      tracks are sized from it): its input, kept like LastAvailableWidth,
      LastFixedHeight and LastContainingHeight, and the border box size and baseline it
      gave, with the edges it resolved. Valid while bfMeasured. }
    MeasuredInputWidth, MeasuredFixedHeight, MeasuredContainingHeight: Single;
    MeasuredWidth, MeasuredHeight, MeasuredBaseline: Single;
    MeasuredMargin, MeasuredBorder, MeasuredPadding: TBoxEdges;
    { The scrollable overflow its descendants make: the furthest right
      and bottom edges they reach, relative to its border box (very
      negative when nothing reaches out); kept from layout to layout and
      found again only below boxes that were laid out. }
    DescendantRight, DescendantBottom: Single;
    { The furthest right and bottom edges of its in-flow content (its
      children's margin boxes and its line fragments), relative to its
      border box: what its end padding is added to in its scrolling
      area. Kept and found again like DescendantRight. }
    ContentRight, ContentBottom: Single;
    { Inline content (bfChildrenInline). }
    Inline: TInlineContent;
    { Scrolling (bfScrollContainer): the size of the scrollable
      overflow (from the padding box's origin) and the scroll offset. }
    ScrollWidth, ScrollHeight: Single;
    ScrollX, ScrollY: Single;
    { Baseline of the first and last line (relative to the border box;
      -1: none), for inline-block, flex and table baselines. }
    FirstBaseline, LastBaseline: Single;
    { Margin collapsing seen from outside (block boxes): the positive and
      negative margins that collapse through its top and bottom, and
      whether its own top and bottom margins collapse together. }
    TopPositive, TopNegative, BottomPositive, BottomNegative: Single;
    CollapsesThrough: Boolean;
    { The min-content and max-content border box widths, -1 when not
      known (forgotten when the box or something below it changes). }
    MinContentWidth, MaxContentWidth: Single;
    { The height its contents took (content box), whatever its own
      height says: table cells align their contents with it. }
    ContentExtent: Single;
    { Space above the border box that belongs to the box (a table's
      captions), after its collapsed top margin. }
    LeadingOffset: Single;
    { How far ShiftLayoutContents moved its contents since its layout (a
      skipped layout keeps them where they were moved). }
    ContentShift: Single;
    { The PaintEpoch when something drawn of it or below it last changed
      (MarkPaintChanged), and when something changed that its whole
      subtree draws (MarkSubtreePaintChanged: a text decoration its text
      takes from it). }
    PaintStamp, SubtreePaintStamp: LongWord;
    PaintRanges: array of TBoxPaintRange;
    { An anchored box (CSS Anchor Positioning): while Style is one the
      layout derived from the element's (its anchor functions resolved,
      a position-try fallback applied), the element's style and the
      derived one's serial; AnchorState keeps what the layout found
      about it from layout to layout (Web.Layout.AnchoredBoxes). }
    AnchorBase: TCssComputedStyle;
    AnchorDerivedSerial: LongWord;
    AnchorState: TObject;
    constructor Create(AKind: TBoxKind; ANode: TNode; AStyle: TCssComputedStyle);
    destructor Destroy; override;
    procedure AppendChild(Child: TLayoutBox);
    procedure InsertBefore(Child, Before: TLayoutBox);
    procedure RemoveChild(Child: TLayoutBox);
    { Frees the children (and theirs). }
    procedure FreeChildren;
    function IsInlineLevel: Boolean; inline;
    function IsFloating: Boolean; inline;
    function IsAbsolutelyPositioned: Boolean; inline;
    function IsOutOfFlow: Boolean; inline;
    function IsPositioned: Boolean; inline;
    function IsBlockContainer: Boolean; inline;
    function IsAtomicInline: Boolean; inline;
    { A ruby container or one of its bases and annotations: inline boxes
      to CSS, so transforms do not apply. }
    function IsRubyPart: Boolean;
    { Content box geometry. }
    function ContentLeft: Single; inline;
    function ContentTop: Single; inline;
    function ContentWidth: Single; inline;
    function ContentHeight: Single; inline;
    function MarginBoxWidth: Single; inline;
    function MarginBoxHeight: Single; inline;
    { Marks this box and the way up for layout. }
    procedure MarkNeedsLayout;
    { Marks this box for its scrollable overflow to be found again after
      layout (Web.Layout.Overflow), and the way up. }
    procedure MarkOverflowDirty;
    { The nearest ancestor whose border box this box's X, Y are relative to. }
    function LayoutParent: TLayoutBox;
    { This box's border box origin relative to Ancestor's (an ancestor). }
    procedure OffsetFrom(Ancestor: TLayoutBox; out OffsetX, OffsetY: Single);
    { Relative to the viewport's origin (the document, unscrolled). }
    procedure AbsolutePosition(out PositionX, PositionY: Single);
  end;

  TTextBox = class(TLayoutBox)
  public
    { The text after white space processing and text-transform (set by
      inline layout). }
    Text: string;
    { The text as the DOM had it when Text was made. }
    SourceText: string;
    { Generated text (content, markers) instead of a text node's. }
    GeneratedText: string;
    IsGenerated: Boolean;
  end;

  TReplacedBox = class(TLayoutBox)
  public
    Image: TImage;
    { The image's natural size in CSS pixels when it is not its pixel
      size (scaled down when loaded, a srcset density); 0 otherwise. }
    NaturalWidth, NaturalHeight: Single;
    { From the image, else the element's attributes; 0 when none. }
    IntrinsicWidth, IntrinsicHeight: Single;
    HasIntrinsicWidth, HasIntrinsicHeight: Boolean;
    { width / height, 0 when none. }
    IntrinsicRatio: Single;
    { Form controls drawn by the painter. }
    ControlKind: Integer;
    { A frame's document (a TEmbeddedContent of the document's
      resources), nil for other replaced elements. }
    Content: TObject;
  end;

  TTableCellBox = class(TLayoutBox)
  public
    ColumnSpan, RowSpan: Integer;
    Column, Row: Integer;
    CollapsedBorder: TBoxEdges;
  end;

  TTableBox = class(TLayoutBox)
  public
    CollapsedBorder: TBoxEdges;
    { The collapsed edges to paint (Web.Layout.TableBorders'
      TCollapsedBorders), nil with separate borders. }
    CollapsedEdges: TObject;
    destructor Destroy; override;
  end;

function SideValue(const Edges: TBoxEdges; Side: TBoxSide): Single; inline;
{ Frees a box tree (without recursion). }
procedure FreeBoxTree(Root: TLayoutBox);
{ Moves a laid out box's contents (children, lines, fragments and
  baselines) down by Delta (a table cell's vertical-align, a button's
  centred content). }
procedure ShiftLayoutContents(Box: TLayoutBox; Delta: Single);
{ Something drawn of Box changed: its display list items (and its
  ancestors', which hold them) are made again at the next build. }
procedure MarkPaintChanged(Box: TLayoutBox);
{ Something its whole subtree draws changed (not inherited through
  styles): every box below is painted anew. }
procedure MarkSubtreePaintChanged(Box: TLayoutBox);

var
  LiveBoxCount: Int64 = 0;
  { Moves at each display list build (Web.Paint.Builder): changes since
    a build carry its epoch. }
  PaintEpoch: LongWord = 1;

implementation

uses
  Web.Style.NodeData;

function SideValue(const Edges: TBoxEdges; Side: TBoxSide): Single;
begin
  Result := Edges[Side];
end;

destructor TInlineContent.Destroy;
begin
  Items.Free;
  inherited Destroy;
end;

procedure TInlineContent.Clear;
begin
  LineCount := 0;
  FragmentCount := 0;
  EllipsisCount := 0;
  ItemsValid := False;
end;

function TInlineContent.AddFragment: PLineFragment;
begin
  if FragmentCount >= Length(Fragments) then
    SetLength(Fragments, FragmentCount * 2 + 8);
  Result := @Fragments[FragmentCount];
  FillChar(Result^, SizeOf(TLineFragment), 0);
  Inc(FragmentCount);
end;

procedure TInlineContent.AddLine(const Line: TLineBoxRecord);
begin
  if LineCount >= Length(Lines) then
    SetLength(Lines, LineCount * 2 + 4);
  Lines[LineCount] := Line;
  Inc(LineCount);
end;

constructor TLayoutBox.Create(AKind: TBoxKind; ANode: TNode; AStyle: TCssComputedStyle);
begin
  inherited Create;
  Kind := AKind;
  Node := ANode;
  Style := AStyle.AddRef;
  Flags := [bfNeedsLayout];
  FirstBaseline := -1;
  LastBaseline := -1;
  LastAvailableWidth := -1;
  DescendantRight := NoDescendantExtent;
  DescendantBottom := NoDescendantExtent;
  ContentRight := NoDescendantExtent;
  ContentBottom := NoDescendantExtent;
  MinContentWidth := -1;
  MaxContentWidth := -1;
  Inc(LiveBoxCount);
end;

destructor TLayoutBox.Destroy;
var
  Data: PNodeData;
begin
  if Node <> nil then
  begin
    Data := ExistingNodeData(Node);
    if (Data <> nil) and (Data^.Box = Self) then
      Data^.Box := nil;
  end;
  Inline.Free;
  Style.Release;
  AnchorBase.Release;
  AnchorState.Free;
  Dec(LiveBoxCount);
  inherited Destroy;
end;

procedure TLayoutBox.AppendChild(Child: TLayoutBox);
begin
  Child.Parent := Self;
  Child.PreviousSibling := LastChild;
  Child.NextSibling := nil;
  if LastChild <> nil then
    LastChild.NextSibling := Child
  else
    FirstChild := Child;
  LastChild := Child;
end;

procedure TLayoutBox.InsertBefore(Child, Before: TLayoutBox);
begin
  if Before = nil then
  begin
    AppendChild(Child);
    Exit;
  end;
  Child.Parent := Self;
  Child.NextSibling := Before;
  Child.PreviousSibling := Before.PreviousSibling;
  if Before.PreviousSibling <> nil then
    Before.PreviousSibling.NextSibling := Child
  else
    FirstChild := Child;
  Before.PreviousSibling := Child;
end;

procedure TLayoutBox.RemoveChild(Child: TLayoutBox);
begin
  if Child.PreviousSibling <> nil then
    Child.PreviousSibling.NextSibling := Child.NextSibling
  else
    FirstChild := Child.NextSibling;
  if Child.NextSibling <> nil then
    Child.NextSibling.PreviousSibling := Child.PreviousSibling
  else
    LastChild := Child.PreviousSibling;
  Child.Parent := nil;
  Child.PreviousSibling := nil;
  Child.NextSibling := nil;
end;

{ Moves the boxes positioned relative to Box (its children, and those
  inside its inline boxes). }
procedure ShiftChildren(Box: TLayoutBox; Delta: Single);
var
  Child: TLayoutBox;
begin
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if Child.Kind = bkInline then
      ShiftChildren(Child, Delta)
    else
      Child.Y := Child.Y + Delta;
    Child := Child.NextSibling;
  end;
end;

procedure MarkPaintChanged(Box: TLayoutBox);
begin
  { The way up stops at a box already marked in this epoch: its
    ancestors were then too. }
  while (Box <> nil) and (Box.PaintStamp <> PaintEpoch) do
  begin
    Box.PaintStamp := PaintEpoch;
    Box := Box.Parent;
  end;
end;

procedure MarkSubtreePaintChanged(Box: TLayoutBox);
begin
  if Box = nil then
    Exit;
  Box.SubtreePaintStamp := PaintEpoch;
  MarkPaintChanged(Box);
end;

procedure ShiftLayoutContents(Box: TLayoutBox; Delta: Single);
var
  Index: Integer;
begin
  if Delta = 0 then
    Exit;
  MarkPaintChanged(Box);
  Box.MarkOverflowDirty;
  Box.ContentShift := Box.ContentShift + Delta;
  ShiftChildren(Box, Delta);
  if Box.Inline <> nil then
  begin
    for Index := 0 to Box.Inline.FragmentCount - 1 do
    begin
      Box.Inline.Fragments[Index].Y := Box.Inline.Fragments[Index].Y + Delta;
      Box.Inline.Fragments[Index].Baseline := Box.Inline.Fragments[Index].Baseline + Delta;
    end;
    for Index := 0 to Box.Inline.LineCount - 1 do
    begin
      Box.Inline.Lines[Index].Top := Box.Inline.Lines[Index].Top + Delta;
      Box.Inline.Lines[Index].Baseline := Box.Inline.Lines[Index].Baseline + Delta;
    end;
    for Index := 0 to Box.Inline.EllipsisCount - 1 do
      Box.Inline.Ellipses[Index].Baseline := Box.Inline.Ellipses[Index].Baseline + Delta;
    { Inline atomic boxes were moved with the children. }
  end;
  if Box.FirstBaseline >= 0 then
    Box.FirstBaseline := Box.FirstBaseline + Delta;
  if Box.LastBaseline >= 0 then
    Box.LastBaseline := Box.LastBaseline + Delta;
end;

destructor TTableBox.Destroy;
begin
  CollapsedEdges.Free;
  inherited Destroy;
end;

procedure FreeBoxTree(Root: TLayoutBox);
var
  Box, Next: TLayoutBox;
begin
  if Root = nil then
    Exit;
  Box := Root;
  { Descend to leaves, freeing each box once its children are gone. }
  while True do
  begin
    while Box.FirstChild <> nil do
      Box := Box.FirstChild;
    if Box = Root then
    begin
      Root.Free;
      Exit;
    end;
    Next := Box.Parent;
    Next.FirstChild := Box.NextSibling;
    if Box.NextSibling = nil then
      Next.LastChild := nil
    else
      Box.NextSibling.PreviousSibling := nil;
    Box.Free;
    if Next.FirstChild <> nil then
      Box := Next.FirstChild
    else
      Box := Next;
  end;
end;

procedure TLayoutBox.FreeChildren;
var
  Child, Next: TLayoutBox;
begin
  Child := FirstChild;
  FirstChild := nil;
  LastChild := nil;
  while Child <> nil do
  begin
    Next := Child.NextSibling;
    Child.Parent := nil;
    Child.NextSibling := nil;
    Child.PreviousSibling := nil;
    FreeBoxTree(Child);
    Child := Next;
  end;
  if Inline <> nil then
    Inline.Clear;
end;

function TLayoutBox.IsInlineLevel: Boolean;
begin
  Result := bfInlineLevel in Flags;
end;

function TLayoutBox.IsFloating: Boolean;
begin
  Result := (bfFloatLeft in Flags) or (bfFloatRight in Flags);
end;

function TLayoutBox.IsAbsolutelyPositioned: Boolean;
begin
  Result := bfAbsolute in Flags;
end;

function TLayoutBox.IsOutOfFlow: Boolean;
begin
  Result := IsFloating or IsAbsolutelyPositioned;
end;

function TLayoutBox.IsPositioned: Boolean;
begin
  Result := (bfAbsolute in Flags) or (bfRelative in Flags);
end;

function TLayoutBox.IsBlockContainer: Boolean;
begin
  Result := Kind in [bkBlock, bkTableCell, bkTableCaption, bkViewport];
end;

function TLayoutBox.IsAtomicInline: Boolean;
begin
  Result := (bfInlineLevel in Flags) and not (Kind in [bkInline, bkText, bkLineBreak]);
end;

function TLayoutBox.IsRubyPart: Boolean;
begin
  Result := ([bfRuby, bfRubyText] * Flags <> []) or ((Parent <> nil) and (bfRuby in Parent.Flags));
end;

function TLayoutBox.ContentLeft: Single;
begin
  Result := Border[sideLeft] + Padding[sideLeft];
end;

function TLayoutBox.ContentTop: Single;
begin
  Result := Border[sideTop] + Padding[sideTop];
end;

function TLayoutBox.ContentWidth: Single;
begin
  Result := Width - Border[sideLeft] - Border[sideRight] - Padding[sideLeft] - Padding[sideRight];
  if Result < 0 then
    Result := 0;
end;

function TLayoutBox.ContentHeight: Single;
begin
  Result := Height - Border[sideTop] - Border[sideBottom] - Padding[sideTop] - Padding[sideBottom];
  if Result < 0 then
    Result := 0;
end;

function TLayoutBox.MarginBoxWidth: Single;
begin
  Result := Width + Margin[sideLeft] + Margin[sideRight];
end;

function TLayoutBox.MarginBoxHeight: Single;
begin
  Result := Height + Margin[sideTop] + Margin[sideBottom];
end;

procedure TLayoutBox.MarkNeedsLayout;
var
  Ancestor: TLayoutBox;
begin
  Flags := Flags + [bfNeedsLayout] - [bfMeasured, bfCounterFree];
  MarkPaintChanged(Self);
  MinContentWidth := -1;
  MaxContentWidth := -1;
  Ancestor := Parent;
  while Ancestor <> nil do
  begin
    Ancestor.MinContentWidth := -1;
    Ancestor.MaxContentWidth := -1;
    Ancestor.Flags := Ancestor.Flags - [bfMeasured, bfCounterFree];
    { Its inline items hold this box's measurements. }
    if Ancestor.Inline <> nil then
      Ancestor.Inline.ItemsValid := False;
    { All the way up: an ancestor may still carry the flag from a layout
      that did not reach it (stopping there left the root unaware, and
      lines kept pointing at boxes that were freed). }
    Include(Ancestor.Flags, bfChildNeedsLayout);
    Ancestor := Ancestor.Parent;
  end;
end;

procedure TLayoutBox.MarkOverflowDirty;
var
  Ancestor: TLayoutBox;
begin
  Include(Flags, bfOverflowDirty);
  { An ancestor marked has its ancestors marked too: the marks all go
    when the overflow is found again. }
  Ancestor := Parent;
  while (Ancestor <> nil) and not (bfChildOverflowDirty in Ancestor.Flags) do
  begin
    Include(Ancestor.Flags, bfChildOverflowDirty);
    Ancestor := Ancestor.Parent;
  end;
end;

function TLayoutBox.LayoutParent: TLayoutBox;
begin
  Result := Parent;
  while (Result <> nil) and (Result.Kind = bkInline) do
    Result := Result.Parent;
end;

procedure TLayoutBox.OffsetFrom(Ancestor: TLayoutBox; out OffsetX, OffsetY: Single);
var
  Box: TLayoutBox;
begin
  OffsetX := 0;
  OffsetY := 0;
  Box := Self;
  while (Box <> nil) and (Box <> Ancestor) do
  begin
    if Box.Kind <> bkInline then
    begin
      OffsetX := OffsetX + Box.X;
      OffsetY := OffsetY + Box.Y;
    end;
    Box := Box.Parent;
  end;
end;

procedure TLayoutBox.AbsolutePosition(out PositionX, PositionY: Single);
begin
  OffsetFrom(nil, PositionX, PositionY);
end;

end.
