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
  Block formatting (CSS 2.2 9.4.1, 10.3.3, 10.6.3, 8.3.1).

  A block container's in-flow block-level children are stacked
  vertically. Adjoining vertical margins collapse: a run of them
  becomes the largest positive plus the most negative; the first
  child's top margin collapses through its parent's top (and the last
  child's bottom margin through its bottom) when the parent has no
  border or padding there and does not establish a formatting context;
  an empty block lets its own margins collapse through it. Each box
  reports the margins that collapse through its top and bottom
  (TopPositive ...), so its parent can go on collapsing.

  Floats are placed in the formatting context's float list; clear moves
  a box below them (clearance stops the collapsing above it); a box
  that establishes a formatting context is placed beside the floats.
  A child placed somewhere else than first guessed is laid out again
  when floats could have affected it. A formatting context root's auto
  height includes its floats. List markers outside the content are put
  left of the first line.
}
unit Web.Layout.Block;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context;

{ The contents of a block container (width set here, height too). }
procedure LayoutBlockFlow(Box: TLayoutBox; const Input: TLayoutInput);

implementation

uses
  Css.ComputedStyle, Css.ComputedValues, Css.PropertyIds, Css.Keywords, Web.Layout.Values, Web.Layout.Floats,
  Web.Layout.Inline, Web.Layout.Dispatch, Web.Layout.Sizing, Web.Layout.LineClamp, Web.Layout.Fieldset, Web.Atoms, Web.Dom,
  Web.Layout.FormControls;

type
  TMarginStrut = record
    Positive, Negative: Single;
  end;

procedure AddMargin(var Strut: TMarginStrut; Margin: Single); inline;
begin
  if Margin > Strut.Positive then
    Strut.Positive := Margin;
  if Margin < Strut.Negative then
    Strut.Negative := Margin;
end;

procedure JoinStrut(var Strut: TMarginStrut; Positive, Negative: Single); inline;
begin
  if Positive > Strut.Positive then
    Strut.Positive := Positive;
  if Negative < Strut.Negative then
    Strut.Negative := Negative;
end;

function Resolve(const Strut: TMarginStrut): Single; inline;
begin
  Result := Strut.Positive + Strut.Negative;
end;

function EmptyStrut: TMarginStrut; inline;
begin
  Result.Positive := 0;
  Result.Negative := 0;
end;

procedure SetOwnMargins(Box: TLayoutBox);
begin
  Box.TopPositive := 0;
  Box.TopNegative := 0;
  Box.BottomPositive := 0;
  Box.BottomNegative := 0;
  if Box.Margin[sideTop] > 0 then
    Box.TopPositive := Box.Margin[sideTop]
  else
    Box.TopNegative := Box.Margin[sideTop];
  if Box.Margin[sideBottom] > 0 then
    Box.BottomPositive := Box.Margin[sideBottom]
  else
    Box.BottomNegative := Box.Margin[sideBottom];
  Box.CollapsesThrough := False;
end;

{ The box's own top (or bottom) margin as what collapses there. }
procedure AddMarginTo(Box: TLayoutBox; Top: Boolean);
var
  Margin: Single;
begin
  if Top then
  begin
    Margin := Box.Margin[sideTop];
    if Margin > 0 then
      Box.TopPositive := Margin
    else
      Box.TopNegative := Margin;
  end
  else
  begin
    Margin := Box.Margin[sideBottom];
    if Margin > 0 then
      Box.BottomPositive := Margin
    else
      Box.BottomNegative := Margin;
  end;
end;

procedure PlaceOutsideMarker(Box, Marker: TLayoutBox; const Input: TLayoutInput);
var
  ChildInput: TLayoutInput;
  Baseline: Single;
  Child: TLayoutBox;
begin
  ChildInput := MakeChildInput(Input, Box.ContentWidth, Indefinite, wmShrinkToFit);
  ChildInput.Floats := nil;
  LayoutBox(Marker, ChildInput);
  Baseline := Box.FirstBaseline;
  if Baseline < 0 then
  begin
    { The first in-flow child's first line. }
    Child := Box.FirstChild;
    while (Child <> nil) and ((Child = Marker) or Child.IsOutOfFlow) do
      Child := Child.NextSibling;
    if (Child <> nil) and (Child.FirstBaseline >= 0) then
      Baseline := Child.Y + Child.FirstBaseline;
  end;
  Marker.X := Box.ContentLeft - Marker.Width - Marker.Margin[sideRight] - Marker.Style.FontSize * 0.3;
  if Baseline >= 0 then
    Marker.Y := Baseline - Marker.FirstBaseline
  else
    Marker.Y := Box.ContentTop;
end;

procedure LayoutFloat(Box, Child: TLayoutBox; const Input: TLayoutInput; ContentWidth, ContentHeight, Y: Single);
var
  ChildInput: TLayoutInput;
  PlacedX, PlacedY, MinimumY: Single;
  Floats: TFloatContext;
  ClearBottom: Single;
  Clear: TCssKeyword;
begin
  ChildInput := MakeChildInput(Input, ContentWidth, ContentHeight, wmShrinkToFit);
  LayoutBox(Child, ChildInput);
  Floats := Input.Floats;
  MinimumY := Input.BfcY + Box.ContentTop + Y;
  Clear := Child.Style.Keyword(cpClear);
  if Clear <> kwNone then
  begin
    ClearBottom := Floats.ClearanceBottom(KeywordIn(Clear, [kwLeft, kwBoth, kwInlineStart]),
      KeywordIn(Clear, [kwRight, kwBoth, kwInlineEnd]));
    if ClearBottom > MinimumY then
      MinimumY := ClearBottom;
  end;
  Floats.Place(bfFloatLeft in Child.Flags, Child.MarginBoxWidth, Child.MarginBoxHeight, MinimumY,
    Input.BfcX + Box.ContentLeft, Input.BfcX + Box.ContentLeft + ContentWidth, PlacedX, PlacedY);
  Child.X := PlacedX - Input.BfcX + Child.Margin[sideLeft];
  Child.Y := PlacedY - Input.BfcY + Child.Margin[sideTop];
end;

{ An auto height without an aspect ratio: the content's. }
function HeightFromContent(Style: TCssComputedStyle): Boolean;
var
  Ratio: Double;
begin
  Result := IsAutoValue(Style, cpHeight) and not PreferredAspectRatio(Style, Ratio);
end;

{ Whether the box's top (bottom) margin collapses with its children's. }
function CanCollapseTop(Box: TLayoutBox): Boolean;
begin
  Result := not (bfNewFormattingContext in Box.Flags) and (Box.Border[sideTop] = 0) and
    (Box.Padding[sideTop] = 0) and (Box.Kind <> bkViewport);
end;

function CanCollapseBottom(Box: TLayoutBox): Boolean;
begin
  Result := not (bfNewFormattingContext in Box.Flags) and (Box.Border[sideBottom] = 0) and
    (Box.Padding[sideBottom] = 0) and HeightFromContent(Box.Style) and (Box.Kind <> bkViewport);
end;

const
  { Tries of a box beside floats before it is left where it is. }
  MostFloatMoves = 64;

{ Whether Child, laid out at ChildY (in Box's content) moved by Shift,
  fits beside the floats over its whole height: its margin box within
  the band they leave, starting where that band starts. }
function BesideFloats(Box, Child: TLayoutBox; const Input: TLayoutInput; ChildY, ContentWidth,
  Shift: Single): Boolean;
var
  Origin, BandLeft, BandRight, MarginWidth: Single;
begin
  Result := True;
  Origin := Input.BfcX + Box.ContentLeft;
  if not Input.Floats.FreeBand(Input.BfcY + Box.ContentTop + ChildY, Child.Height, Origin, Origin + ContentWidth,
    BandLeft, BandRight) then
    Exit;
  { A width of its own, else the width it took in the band. }
  MarginWidth := SpecifiedBorderBoxWidth(Child, ContentWidth);
  if MarginWidth < 0 then
    MarginWidth := Child.Width;
  MarginWidth := MarginWidth + LengthOf(Child.Style, cpMarginLeft, ContentWidth) +
    LengthOf(Child.Style, cpMarginRight, ContentWidth);
  Result := (MarginWidth <= BandRight - BandLeft + 0.01) and (Shift >= BandLeft - Origin - 0.01);
end;

procedure LayoutBlockChildren(Box: TLayoutBox; const Input: TLayoutInput; ContentWidth, ContentHeight: Single;
  out UsedContentHeight: Single);
var
  Child, Marker: TLayoutBox;
  ChildInput: TLayoutInput;
  Y, Estimate, ChildY, ClearY, BandLeft, BandRight, Origin, Shift: Single;
  Pending, ParentTop, Combined, OwnTop: TMarginStrut;
  CollapseTop, CollapseBottom, FirstInFlow, Cleared, NewContext: Boolean;
  Clear: TCssKeyword;
  Attempt, FloatsBefore, Moves: Integer;
  Fits: Boolean;
  Legend: TLayoutBox;
begin
  Legend := RenderedLegendOf(Box);
  CollapseTop := CanCollapseTop(Box);
  CollapseBottom := CanCollapseBottom(Box);
  ParentTop := EmptyStrut;
  AddMargin(ParentTop, Box.Margin[sideTop]);
  Pending := EmptyStrut;
  Y := 0;
  FirstInFlow := True;
  Marker := nil;
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if bfOutsideMarker in Child.Flags then
    begin
      Marker := Child;
      Child := Child.NextSibling;
      Continue;
    end;
    if Child = Legend then
    begin
      Child := Child.NextSibling;
      Continue;
    end;
    if Child.IsAbsolutelyPositioned then
    begin
      Child.StaticX := Box.ContentLeft;
      if FirstInFlow and CollapseTop then
        Child.StaticY := Box.ContentTop + Y
      else
        Child.StaticY := Box.ContentTop + Y + Resolve(Pending);
      if bfFixed in Child.Flags then
      begin
        if Input.FixedBoxes <> nil then
          Input.FixedBoxes.Add(Child);
      end
      else if Input.Positioned <> nil then
        Input.Positioned.Add(Child);
      Child := Child.NextSibling;
      Continue;
    end;
    if Child.IsFloating then
    begin
      if FirstInFlow and CollapseTop then
        LayoutFloat(Box, Child, Input, ContentWidth, ContentHeight, Y)
      else
        LayoutFloat(Box, Child, Input, ContentWidth, ContentHeight, Y + Resolve(Pending));
      Child := Child.NextSibling;
      Continue;
    end;
    { An in-flow block-level box. }
    { The edges are the child's layout's to set (a skipped layout keeps them). }
    Combined := Pending;
    AddMargin(Combined, LengthOf(Child.Style, cpMarginTop, ContentWidth));
    if FirstInFlow and CollapseTop then
      Estimate := Y
    else
      Estimate := Y + Resolve(Combined);
    { Clearance. }
    Cleared := False;
    ClearY := 0;
    Clear := Child.Style.Keyword(cpClear);
    if (Clear <> kwNone) and (Input.Floats.Count > 0) then
    begin
      ClearY := Input.Floats.ClearanceBottom(KeywordIn(Clear, [kwLeft, kwBoth, kwInlineStart]),
        KeywordIn(Clear, [kwRight, kwBoth, kwInlineEnd])) - Input.BfcY - Box.ContentTop;
      if ClearY > Estimate then
      begin
        Cleared := True;
        Estimate := ClearY;
      end;
    end;
    NewContext := (bfNewFormattingContext in Child.Flags) or (Child.Kind = bkReplaced);
    Attempt := 0;
    Moves := 0;
    FloatsBefore := Input.Floats.Count;
    repeat
      Input.Floats.Truncate(FloatsBefore);
      ChildInput := MakeChildInput(Input, ContentWidth, ContentHeight, wmStretch);
      Shift := 0;
      if NewContext and (Input.Floats.Count > 0) then
      begin
        { Beside the floats. }
        Origin := Input.BfcX + Box.ContentLeft;
        if Input.Floats.FreeBand(Input.BfcY + Box.ContentTop + Estimate, 1, Origin, Origin + ContentWidth,
          BandLeft, BandRight) then
        begin
          Include(Box.Flags, bfSawOutsideFloats);
          Shift := BandLeft - Origin;
          ChildInput.AvailableWidth := BandRight - BandLeft;
          if IsAutoValue(Child.Style, cpWidth) and not (Child.Kind in [bkTable, bkReplaced]) then
          begin
            ChildInput.WidthMode := wmFixed;
            ChildInput.FixedWidth := ChildInput.AvailableWidth - LengthOf(Child.Style, cpMarginLeft, ContentWidth) -
              LengthOf(Child.Style, cpMarginRight, ContentWidth);
            if ChildInput.FixedWidth < 0 then
              ChildInput.FixedWidth := 0;
          end;
        end;
      end;
      if Child.Kind = bkTable then
        ChildInput.WidthMode := wmShrinkToFit;
      ChildInput.BfcX := Input.BfcX + Box.ContentLeft + Shift + LengthOf(Child.Style, cpMarginLeft, ContentWidth);
      ChildInput.BfcY := Input.BfcY + Box.ContentTop + Estimate;
      if bfNewFormattingContext in Child.Flags then
      begin
        ChildInput.Floats := nil;
        ChildInput.BfcX := 0;
        ChildInput.BfcY := 0;
      end;
      LayoutBox(Child, ChildInput);
      Combined := Pending;
      JoinStrut(Combined, Child.TopPositive, Child.TopNegative);
      if Cleared then
        ChildY := ClearY
      else if FirstInFlow and CollapseTop then
        ChildY := Y
      else
        ChildY := Y + Resolve(Combined);
      ChildY := ChildY + Child.LeadingOffset;
      Inc(Attempt);
      { A box with a formatting context of its own must not overlap the
        floats anywhere along its height (CSS 2.2 9.5): where its margin
        box does not fit beside them, it moves down past the next float
        bottom and tries again. }
      if NewContext and (Input.Floats.Count > 0) and (Moves < MostFloatMoves) then
      begin
        Fits := BesideFloats(Box, Child, Input, ChildY, ContentWidth, Shift);
        if not Fits then
        begin
          Estimate := Input.Floats.NextBottomWithin(Input.BfcY + Box.ContentTop + ChildY, Child.Height) -
            Input.BfcY - Box.ContentTop;
          if Estimate > ChildY + 0.01 then
          begin
            Inc(Moves);
            Cleared := True;
            ClearY := Estimate;
            Attempt := 0;
            Child.MarkNeedsLayout;
            Continue;
          end;
        end;
      end;
      if (Abs(ChildY - Estimate) < 0.01) or (Input.Floats.Count = 0) or (Attempt >= 2) or
         (bfNewFormattingContext in Child.Flags) and not NewContext then
        Break;
      Estimate := ChildY;
      Child.MarkNeedsLayout;
    until False;
    { A table's width came from shrink-to-fit, a replaced box's from its
      content: their auto margins are set now (a centred banner image). }
    PlaceSizedBlock(Child, Box, ChildInput.AvailableWidth);
    Child.X := Box.ContentLeft + Shift + Child.Margin[sideLeft];
    if FirstInFlow and CollapseTop and not Cleared then
    begin
      JoinStrut(ParentTop, Combined.Positive, Combined.Negative);
      if Child.CollapsesThrough then
      begin
        JoinStrut(ParentTop, Child.BottomPositive, Child.BottomNegative);
        Child.Y := Box.ContentTop + Y;
        Pending := EmptyStrut;
      end
      else
      begin
        Child.Y := Box.ContentTop + Y + Child.LeadingOffset;
        Y := Y + Child.LeadingOffset + Child.Height;
        Pending := EmptyStrut;
        Pending.Positive := Child.BottomPositive;
        Pending.Negative := Child.BottomNegative;
        FirstInFlow := False;
      end;
    end
    else if Child.CollapsesThrough and not Cleared then
    begin
      { Its top border edge is where it would be with a bottom border
        (CSS 2.2 8.3.1): below the margins before it joined with its own
        top margin, its bottom margin not counted. }
      OwnTop := Pending;
      AddMargin(OwnTop, Child.Margin[sideTop]);
      Child.Y := Box.ContentTop + Y + Resolve(OwnTop) + Child.LeadingOffset;
      Pending := Combined;
      JoinStrut(Pending, Child.BottomPositive, Child.BottomNegative);
      FirstInFlow := False;
    end
    else
    begin
      Child.Y := Box.ContentTop + ChildY;
      Y := ChildY + Child.Height;
      Pending := EmptyStrut;
      Pending.Positive := Child.BottomPositive;
      Pending.Negative := Child.BottomNegative;
      FirstInFlow := False;
    end;
    if (Box.FirstBaseline < 0) and (Child.FirstBaseline >= 0) then
      Box.FirstBaseline := Child.Y + Child.FirstBaseline;
    { The last baseline is what an inline-block gives its line; a
      block-level table gives none there (other browsers skip it), so
      an inline-block holding only a table sits on its bottom edge. }
    if (Child.LastBaseline >= 0) and (Child.Kind <> bkTable) then
      Box.LastBaseline := Child.Y + Child.LastBaseline;
    Child := Child.NextSibling;
  end;
  { The bottom. }
  Box.TopPositive := 0;
  Box.TopNegative := 0;
  Box.BottomPositive := 0;
  Box.BottomNegative := 0;
  Box.CollapsesThrough := False;
  if CollapseTop then
  begin
    Box.TopPositive := ParentTop.Positive;
    Box.TopNegative := ParentTop.Negative;
  end
  else
    AddMarginTo(Box, True);
  if CollapseBottom then
  begin
    AddMargin(Pending, Box.Margin[sideBottom]);
    Box.BottomPositive := Pending.Positive;
    Box.BottomNegative := Pending.Negative;
    UsedContentHeight := Y;
    if FirstInFlow and CollapseTop and (Y = 0) and
       (MinBorderBoxHeight(Box, Input.ContainingHeight) <= 0) then
    begin
      Box.CollapsesThrough := True;
      JoinStrut(ParentTop, Pending.Positive, Pending.Negative);
      Box.TopPositive := ParentTop.Positive;
      Box.TopNegative := ParentTop.Negative;
      Box.BottomPositive := ParentTop.Positive;
      Box.BottomNegative := ParentTop.Negative;
    end;
  end
  else
  begin
    UsedContentHeight := Y + Resolve(Pending);
    AddMarginTo(Box, False);
  end;
end;

{ HTML 15.5.4 (button layout): a button's content is centred in the
  block axis of a taller button; select and the button-like inputs are
  drawn the same way in other browsers. }
function CentresContent(Box: TLayoutBox): Boolean;
var
  Element: TElement;
begin
  Result := False;
  if (Box.Node = nil) or not Box.Node.IsElement or (bfAnonymous in Box.Flags) then
    Exit;
  Element := TElement(Box.Node);
  Result := Element.IsHtmlElement(AtomButton) or (Element.IsHtmlElement(AtomSelect) and not IsListBoxSelect(Box)) or
    Element.IsHtmlElement(AtomInput);
end;

procedure LayoutBlockFlow(Box: TLayoutBox; const Input: TLayoutInput);
var
  ContentHeight, ContentWidth, ChildContainingHeight, Lowest: Single;
  OwnFloats: TFloatContext;
  Inner: TLayoutInput;
  Marker, Child, Legend: TLayoutBox;
  EdgeMargins: TInlineEdgeMargins;
begin
  if Box.Kind = bkViewport then
  begin
    Box.Width := Input.AvailableWidth;
    Box.Height := Input.ContainingHeight;
    Box.Margin[sideTop] := 0;
    Box.Margin[sideBottom] := 0;
  end
  else
    ComputeUsedWidth(Box, Input);
  ContentWidth := Box.ContentWidth;
  Box.FirstBaseline := -1;
  Box.LastBaseline := -1;
  ChildContainingHeight := DefiniteContentHeight(Box, Input);
  { An anonymous block wrapper is passed over when percentages resolve
    (CSS 2.2 10.1): its children use what it was given. }
  if (bfAnonymous in Box.Flags) and (Box.Node = nil) and (Box.Kind = bkBlock) then
    ChildContainingHeight := Input.ContainingHeight;
  Inner := Input;
  OwnFloats := nil;
  if (bfNewFormattingContext in Box.Flags) or (Input.Floats = nil) then
  begin
    OwnFloats := TFloatContext.Create;
    Inner.Floats := OwnFloats;
    Inner.BfcX := 0;
    Inner.BfcY := 0;
  end;
  { Percentages of the children (block, atomic inline or float) resolve
    against this box's content height when it is definite. }
  Inner.ContainingHeight := ChildContainingHeight;
  try
    if bfChildrenInline in Box.Flags then
    begin
      LayoutInlineContent(Box, Inner, ContentWidth, CanCollapseTop(Box), CanCollapseBottom(Box), ContentHeight,
        EdgeMargins);
      if LineClampOf(Box.Style) > 0 then
        ClampLines(Box, LineClampOf(Box.Style), ContentHeight);
      ApplyTextOverflow(Box);
      SetOwnMargins(Box);
      { Margins of blocks inside inline boxes that collapse through. }
      if Box.TopPositive < EdgeMargins.TopPositive then
        Box.TopPositive := EdgeMargins.TopPositive;
      if Box.TopNegative > EdgeMargins.TopNegative then
        Box.TopNegative := EdgeMargins.TopNegative;
      if Box.BottomPositive < EdgeMargins.BottomPositive then
        Box.BottomPositive := EdgeMargins.BottomPositive;
      if Box.BottomNegative > EdgeMargins.BottomNegative then
        Box.BottomNegative := EdgeMargins.BottomNegative;
      if (ContentHeight = 0) and (Box.Inline.LineCount = 0) and HeightFromContent(Box.Style) and
         (VerticalBorderPadding(Box) = 0) and not (bfNewFormattingContext in Box.Flags) and
         (MinBorderBoxHeight(Box, Input.ContainingHeight) <= 0) then
      begin
        Box.CollapsesThrough := True;
        if Box.BottomPositive > Box.TopPositive then
          Box.TopPositive := Box.BottomPositive;
        if Box.BottomNegative < Box.TopNegative then
          Box.TopNegative := Box.BottomNegative;
        Box.BottomPositive := Box.TopPositive;
        Box.BottomNegative := Box.TopNegative;
      end;
    end
    else
    begin
      Legend := RenderedLegendOf(Box);
      if Legend <> nil then
        LayOutLegend(Box, Legend, Inner);
      LayoutBlockChildren(Box, Inner, ContentWidth, ChildContainingHeight, ContentHeight);
      if Legend <> nil then
        PlaceLegend(Box, Legend);
    end;
    if OwnFloats <> nil then
    begin
      Lowest := OwnFloats.LowestBottom - Box.ContentTop;
      if (Box.Kind <> bkViewport) and (Lowest > ContentHeight) then
        ContentHeight := Lowest;
    end;
  finally
    OwnFloats.Free;
  end;
  Box.ContentExtent := ContentHeight;
  if IsListBoxSelect(Box) then
    ContentHeight := ListBoxContentHeight(Box, ContentHeight);
  if Box.Kind <> bkViewport then
  begin
    ComputeUsedHeight(Box, Input, ContentHeight);
    if (Box.ContentHeight > ContentHeight) and CentresContent(Box) then
      ShiftLayoutContents(Box, (Box.ContentHeight - ContentHeight) / 2);
  end
  else
  begin
    Box.ScrollHeight := ContentHeight;
  end;
  { An outside list marker. }
  Marker := nil;
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if bfOutsideMarker in Child.Flags then
      Marker := Child;
    Child := Child.NextSibling;
  end;
  if Marker <> nil then
    PlaceOutsideMarker(Box, Marker, Input);
end;

end.
