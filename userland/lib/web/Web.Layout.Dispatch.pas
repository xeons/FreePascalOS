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
  Laying out one box, whatever its kind.

  LayoutBox resolves the box's margins, borders and padding, its used
  width (filling the containing block with auto margins per CSS 2.2
  10.3.3, shrink-to-fit, or given), lays out its contents with the
  formatting context its kind has (block flow, inline content, flex,
  table, replaced), its height (auto from the contents, or specified,
  min/max clamped), and, when it is positioned, its absolutely
  positioned descendants. The box's own position is the caller's to
  set.

  Incremental layout: a box that is not dirty, was laid out for the
  same input and does not depend on floats or containing blocks outside
  it keeps its previous layout and is skipped. MeasureBox does the same
  for the layouts flex and grid containers make only to measure their
  items. A box laid out is marked for its scrollable overflow to be
  found again (Web.Layout.Overflow).

  The final layout of a measured item: a flex or grid container
  measures an item without a height, then lays it out with the height
  it settled on. When that height is the one the measuring layout came
  to, the width and containing block are the same, and nothing below
  the item depends on its height being definite (bfChildrenUseHeight),
  the measuring layout is the final one and is kept (as Gecko's flex
  items skip their final reflow). Without this, every level of nested
  flex containers lays its subtree out twice, and a chain of twenty
  costs a million layouts.
}
unit Web.Layout.Dispatch;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context;

procedure LayoutBox(Box: TLayoutBox; const Input: TLayoutInput);
{ Lays a box out only to learn its border box size and baseline (the
  first, else the bottom of its border box): a flex or grid container
  sizing its lines or tracks, which then lays the box out for the input
  it settles on. A box measured for the same input and unchanged since
  is not laid out again; its size from then is the answer (as Gecko
  keeps a flex item's block axis measurement). The box's layout is the
  caller's to make afterwards: it is either this one or an earlier. }
procedure MeasureBox(Box: TLayoutBox; const Input: TLayoutInput; out Width, Height, Baseline: Single);
{ An input for the children of a box: the content width and height
  (Indefinite when unknown) and the width mode, the rest inherited. }
function MakeChildInput(const Parent: TLayoutInput; ContentWidth, ContentHeight: Single;
  Mode: TWidthMode): TLayoutInput;
{ Sets Box.Width (and auto margins) for the input. }
procedure ComputeUsedWidth(Box: TLayoutBox; const Input: TLayoutInput);
{ The auto margins of a block-level table or replaced box, whose width
  came from its content, in Available (its containing block's width)
  under Parent: they share what is left (CSS 2.2 10.3.4); in <center>
  (text-align: -webkit-center) the box is centred too. }
procedure PlaceSizedBlock(Child, Parent: TLayoutBox; Available: Single);
{ Box.Height from the content height (content box) and the style. }
procedure ComputeUsedHeight(Box: TLayoutBox; const Input: TLayoutInput; ContentHeight: Single);
{ The definite content height of a laid out box for its children's
  percentages, or Indefinite. }
function DefiniteContentHeight(Box: TLayoutBox; const Input: TLayoutInput): Single;
{ relative position offsets. }
procedure ComputeRelativeOffset(Box: TLayoutBox; ContainingWidth, ContainingHeight: Single);

var
  BoxesLaidOut: Int64 = 0;
  BoxesSkipped: Int64 = 0;

implementation

uses
  Math, Css.ComputedStyle, Css.ComputedValues, Css.PropertyIds, Css.Keywords, Web.Layout.Values, Web.Layout.Sizing, Web.Layout.Block,
  Web.Layout.Replaced, Web.Layout.Flex, Web.Layout.Grid, Web.Layout.Table, Web.Layout.Positioned,
  Web.Layout.Transforms, Web.Layout.Ruby;

function MakeChildInput(const Parent: TLayoutInput; ContentWidth, ContentHeight: Single;
  Mode: TWidthMode): TLayoutInput;
begin
  Result := Parent;
  Result.AvailableWidth := ContentWidth;
  Result.ContainingHeight := ContentHeight;
  Result.WidthMode := Mode;
  Result.FixedWidth := -1;
  Result.FixedHeight := -1;
end;

procedure ComputeUsedWidth(Box: TLayoutBox; const Input: TLayoutInput);
var
  Available, Specified, Remaining: Single;
  Ratio: Double;
  LeftAuto, RightAuto: Boolean;
begin
  Available := Input.AvailableWidth;
  if Available < 0 then
    Available := 0;
  LeftAuto := IsAutoValue(Box.Style, cpMarginLeft);
  RightAuto := IsAutoValue(Box.Style, cpMarginRight);
  case Input.WidthMode of
    wmFixed:
      begin
        Box.Width := Input.FixedWidth;
        Exit;
      end;
    wmShrinkToFit:
      begin
        Specified := SpecifiedBorderBoxWidth(Box, Input.AvailableWidth);
        if Specified < 0 then
          Specified := ContentKeywordWidth(Box, Available - Box.Margin[sideLeft] - Box.Margin[sideRight]);
        if Specified < 0 then
          Specified := ShrinkToFitWidth(Box, Available - Box.Margin[sideLeft] - Box.Margin[sideRight]);
        Box.Width := ClampWidth(Box, Specified, Input.AvailableWidth);
        Exit;
      end;
  end;
  Specified := SpecifiedBorderBoxWidth(Box, Input.AvailableWidth);
  if Specified < 0 then
    Specified := ContentKeywordWidth(Box, Available - Box.Margin[sideLeft] - Box.Margin[sideRight]);
  { An auto width with a definite height and an aspect ratio. }
  if (Specified < 0) and PreferredAspectRatio(Box.Style, Ratio) and
    (SpecifiedBorderBoxHeight(Box, Input.ContainingHeight) >= 0) then
    Specified := WidthFromRatio(Box, SpecifiedBorderBoxHeight(Box, Input.ContainingHeight), Ratio);
  if Specified < 0 then
  begin
    Box.Width := ClampWidth(Box, Available - Box.Margin[sideLeft] - Box.Margin[sideRight], Input.AvailableWidth);
    if Box.Width >= Available - Box.Margin[sideLeft] - Box.Margin[sideRight] - 0.01 then
      Exit;
  end
  else
    Box.Width := ClampWidth(Box, Specified, Input.AvailableWidth);
  { Auto margins share what is left (CSS 2.2 10.3.3). }
  Remaining := Available - Box.Width - Box.Margin[sideLeft] - Box.Margin[sideRight];
  if LeftAuto and RightAuto then
  begin
    if Remaining < 0 then
    begin
      Box.Margin[sideLeft] := 0;
      Box.Margin[sideRight] := Available - Box.Width;
    end
    else
    begin
      Box.Margin[sideLeft] := Remaining / 2;
      Box.Margin[sideRight] := Remaining / 2;
    end;
  end
  else if LeftAuto then
    Box.Margin[sideLeft] := Box.Margin[sideLeft] + Remaining
  else if RightAuto then
    Box.Margin[sideRight] := Box.Margin[sideRight] + Remaining
  else if Box.Style.Keyword(cpDirection) = kwRtl then
    Box.Margin[sideLeft] := Box.Margin[sideLeft] + Remaining
  else
    Box.Margin[sideRight] := Box.Margin[sideRight] + Remaining;
  { text-align: -webkit-center on the parent centers blocks too (HTML's align). }
  if not LeftAuto and not RightAuto and (Box.Parent <> nil) and (Remaining > 0) and
     (Box.Parent.Style <> nil) and (Box.Parent.Style.Keyword(cpTextAlign) = kwWebkitCenter) and
     not (bfAnonymous in Box.Flags) then
  begin
    Box.Margin[sideLeft] := Box.Margin[sideLeft] + Remaining / 2;
    Box.Margin[sideRight] := Box.Margin[sideRight] - Remaining / 2;
  end;
end;

procedure PlaceSizedBlock(Child, Parent: TLayoutBox; Available: Single);
var
  LeftAuto, RightAuto: Boolean;
  Remaining: Single;
begin
  if not (Child.Kind in [bkTable, bkReplaced]) then
    Exit;
  LeftAuto := IsAutoValue(Child.Style, cpMarginLeft);
  RightAuto := IsAutoValue(Child.Style, cpMarginRight);
  if LeftAuto and RightAuto then
  begin
    Child.Margin[sideLeft] := (Available - Child.Width) / 2;
    if Child.Margin[sideLeft] < 0 then
      Child.Margin[sideLeft] := 0;
  end
  else if LeftAuto then
    Child.Margin[sideLeft] := Available - Child.Width - Child.Margin[sideRight]
  else if not RightAuto and (Parent.Style <> nil) and (Parent.Style.Keyword(cpTextAlign) = kwWebkitCenter) then
  begin
    Remaining := Available - Child.Width - Child.Margin[sideLeft] - Child.Margin[sideRight];
    if Remaining > 0 then
      Child.Margin[sideLeft] := Child.Margin[sideLeft] + Remaining / 2;
  end;
end;

function DefiniteContentHeight(Box: TLayoutBox; const Input: TLayoutInput): Single;
var
  Specified: Single;
  Ratio: Double;
begin
  if Input.FixedHeight >= 0 then
    Exit(Input.FixedHeight - VerticalBorderPadding(Box));
  if Box.Kind = bkViewport then
    Exit(Box.Height);
  if bfAbsolute in Box.Flags then
  begin
    if not IsAutoValue(Box.Style, cpTop) and not IsAutoValue(Box.Style, cpBottom) and
       IsAutoValue(Box.Style, cpHeight) and (Box.Height > 0) then
      Exit(Box.ContentHeight);
  end;
  Specified := SpecifiedBorderBoxHeight(Box, Input.ContainingHeight);
  { An auto height from the width and an aspect ratio is definite. }
  if (Specified < 0) and PreferredAspectRatio(Box.Style, Ratio) then
    Specified := HeightFromRatio(Box, Box.Width, Ratio);
  if Specified < 0 then
    Exit(Indefinite);
  Result := ClampHeight(Box, Specified, Input.ContainingHeight) - VerticalBorderPadding(Box);
  if Result < 0 then
    Result := 0;
end;

procedure ComputeUsedHeight(Box: TLayoutBox; const Input: TLayoutInput; ContentHeight: Single);
var
  Specified: Single;
  Ratio: Double;
begin
  if Input.FixedHeight >= 0 then
  begin
    Box.Height := Input.FixedHeight;
    Exit;
  end;
  Specified := SpecifiedBorderBoxHeight(Box, Input.ContainingHeight);
  if (Specified < 0) and PreferredAspectRatio(Box.Style, Ratio) then
  begin
    { From the width (CSS Sizing 4); with min-height auto and visible
      overflow the content still fits (the automatic minimum). }
    Specified := HeightFromRatio(Box, Box.Width, Ratio);
    if IsAutoValue(Box.Style, cpMinHeight) and not OverflowClips(Box.Style) then
      Specified := Max(Specified, ContentHeight + VerticalBorderPadding(Box));
  end;
  if Specified < 0 then
    Specified := ContentHeight + VerticalBorderPadding(Box);
  Box.Height := ClampHeight(Box, Specified, Input.ContainingHeight);
end;

procedure ComputeRelativeOffset(Box: TLayoutBox; ContainingWidth, ContainingHeight: Single);
var
  Value, TranslateX, TranslateY: Single;
begin
  Box.RelativeX := 0;
  Box.RelativeY := 0;
  if (bfRelative in Box.Flags) and not (bfSticky in Box.Flags) then
  begin
    if TryLength(Box.Style, cpLeft, ContainingWidth, Value) then
      Box.RelativeX := Value
    else if TryLength(Box.Style, cpRight, ContainingWidth, Value) then
      Box.RelativeX := -Value;
    if TryLength(Box.Style, cpTop, ContainingHeight, Value) then
      Box.RelativeY := Value
    else if TryLength(Box.Style, cpBottom, ContainingHeight, Value) then
      Box.RelativeY := -Value;
  end;
  { A transform's translation moves the box the same way (transforms do
    not apply to non-atomic inline boxes). }
  if not (Box.Kind in [bkInline, bkText, bkLineBreak]) and not Box.IsRubyPart and
    TransformTranslation(Box.Style, Box.Width, Box.Height, TranslateX, TranslateY) then
  begin
    Box.RelativeX := Box.RelativeX + TranslateX;
    Box.RelativeY := Box.RelativeY + TranslateY;
  end;
end;

procedure SetOwnCollapsingMargins(Box: TLayoutBox);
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

const
  { A box with one of these is laid out whatever its input. }
  AlwaysLaidOutFlags = [bfNeedsLayout, bfChildNeedsLayout, bfSawOutsideFloats, bfHasEscapingFloats];

function CanSkip(Box: TLayoutBox; const Input: TLayoutInput): Boolean;
begin
  Result := (AlwaysLaidOutFlags * Box.Flags = []) and SameLayoutInput(Box, Input) and (Box.Kind <> bkViewport);
end;

{ A child whose height is a length lets nothing below it see its
  parent's height; a flex or grid item's may still be changed by its
  container. }
function HasFixedHeightBasis(Child, Parent: TLayoutBox): Boolean;
begin
  Result := (Child.Style <> nil) and (Child.Style.Value(cpHeight)^.Kind = cvLength) and
    not (Parent.Kind in [bkFlex, bkGrid]);
end;

{ Whether something below Box depends on Box's content height: a child
  (or an inline box's child) that uses its containing block's height,
  or contains boxes that do and does not shield them with a fixed
  height. }
function ChildrenUseHeight(Box: TLayoutBox): Boolean;
var
  Child: TLayoutBox;
begin
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if OwnSizeUsesContainingHeight(Child) then
      Exit(True);
    if (bfChildrenUseHeight in Child.Flags) and not HasFixedHeightBasis(Child, Box) then
      Exit(True);
    if (Child.Kind = bkInline) and ChildrenUseHeight(Child) then
      Exit(True);
    Child := Child.NextSibling;
  end;
  Result := False;
end;

{ A flex or grid container with a min or max height distributes its
  items differently once its height is given; a grid's rows may be
  percentages of it. }
function OwnLayoutUsesGivenHeight(Box: TLayoutBox): Boolean;
begin
  if Box.Kind = bkGrid then
    Exit(True);
  if Box.Kind <> bkFlex then
    Exit(False);
  Result := not IsAutoValue(Box.Style, cpMinHeight) or (Box.Style.Value(cpMaxHeight)^.Kind <> cvKeyword);
end;

{ The final layout of a flex or grid item may be the measuring one (see
  the unit comment): it was measured without a height, is now given the
  height it came to, with the same width and containing block. }
function MeasuringLayoutStands(Box: TLayoutBox; const Input: TLayoutInput): Boolean;
begin
  Result := (bfLaidOutToMeasure in Box.Flags) and (AlwaysLaidOutFlags * Box.Flags = []) and
    (Input.FixedHeight >= 0) and (Abs(Input.FixedHeight - Box.Height) < 0.001) and
    (Box.LastAvailableWidth = InputKey(Input)) and
    ((Box.MeasuredContainingHeight = Input.ContainingHeight) or not OwnSizeUsesContainingHeight(Box)) and
    not (bfChildrenUseHeight in Box.Flags) and not OwnLayoutUsesGivenHeight(Box) and (Box.Kind <> bkViewport);
end;

function ListSince(List: TPositionedList; First: Integer): TLayoutBoxList;
var
  Index: Integer;
begin
  Result := nil;
  if (List = nil) or (List.Count <= First) then
    Exit;
  SetLength(Result, List.Count - First);
  for Index := First to List.Count - 1 do
    Result[Index - First] := List.Boxes[Index];
end;

{ The positioned boxes the layout just made added to lists above the
  box: kept for a skipped layout to add again. }
procedure KeepEscapingBoxes(Box: TLayoutBox; const Input: TLayoutInput; PositionedBefore, FixedBefore: Integer);
begin
  Box.EscapingPositioned := ListSince(Input.Positioned, PositionedBefore);
  Box.EscapingFixed := ListSince(Input.FixedBoxes, FixedBefore);
  if (Box.EscapingPositioned <> nil) or (Box.EscapingFixed <> nil) then
    Include(Box.Flags, bfHasEscapingAbsolute);
end;

{ A skipped layout gives the containing blocks above the box the
  positioned boxes its last layout gave them. }
procedure HandOnEscapingBoxes(Box: TLayoutBox; const Input: TLayoutInput);
var
  Index: Integer;
begin
  if Input.Positioned <> nil then
    for Index := 0 to High(Box.EscapingPositioned) do
      Input.Positioned.Add(Box.EscapingPositioned[Index]);
  if Input.FixedBoxes <> nil then
    for Index := 0 to High(Box.EscapingFixed) do
      Input.FixedBoxes.Add(Box.EscapingFixed[Index]);
end;

procedure LayoutBox(Box: TLayoutBox; const Input: TLayoutInput);
var
  OwnList: TPositionedList;
  ContentInput: TLayoutInput;
  PositionedBefore, FixedBefore, FloatsBefore: Integer;
  IsContainingBlock: Boolean;
begin
  if CanSkip(Box, Input) then
  begin
    Inc(BoxesSkipped);
    Box.Margin := Box.LaidOutMargin;
    Box.Border := Box.LaidOutBorder;
    Box.Padding := Box.LaidOutPadding;
    if bfHasEscapingAbsolute in Box.Flags then
      HandOnEscapingBoxes(Box, Input);
    Exit;
  end;
  if MeasuringLayoutStands(Box, Input) then
  begin
    Inc(BoxesSkipped);
    Box.Margin := Box.LaidOutMargin;
    Box.Border := Box.LaidOutBorder;
    Box.Padding := Box.LaidOutPadding;
    Box.Height := Input.FixedHeight;
    RememberLayoutInput(Box, Input);
    MarkPaintChanged(Box);
    Exit;
  end;
  Inc(BoxesLaidOut);
  { What it draws may move or change: its display list items (and its
    ancestors') are made again. }
  MarkPaintChanged(Box);
  Exclude(Box.Flags, bfLaidOutToMeasure);
  Box.MarkOverflowDirty;
  Box.ContentShift := 0;
  Box.Flags := Box.Flags - [bfSawOutsideFloats, bfHasEscapingAbsolute, bfHasEscapingFloats];
  FloatsBefore := 0;
  if Input.Floats <> nil then
    FloatsBefore := Input.Floats.Count;
  ResolveBoxEdges(Box, Input.AvailableWidth);
  { Without a positioned ancestor the containing block is the initial
    one (CSS 2.2 10.1): the viewport's size at the canvas origin, not the
    root element's box (its margins and borders do not move it). }
  IsContainingBlock := Box.IsPositioned or (Box.Kind = bkViewport) or
    ((Box.Style.Value(cpTransform)^.Kind <> cvKeyword) and not Box.IsRubyPart);
  ContentInput := Input;
  OwnList := nil;
  if IsContainingBlock then
  begin
    OwnList := TPositionedList.Create;
    ContentInput.Positioned := OwnList;
  end;
  PositionedBefore := 0;
  FixedBefore := 0;
  if Input.Positioned <> nil then
    PositionedBefore := Input.Positioned.Count;
  if Input.FixedBoxes <> nil then
    FixedBefore := Input.FixedBoxes.Count;
  try
    case Box.Kind of
      bkReplaced:
        LayoutReplaced(TReplacedBox(Box), ContentInput);
      bkFlex:
        LayoutFlexContainer(Box, ContentInput);
      bkGrid:
        LayoutGridContainer(Box, ContentInput);
      bkTable:
        LayoutTable(Box, ContentInput);
      bkText, bkLineBreak, bkInline, bkTableColumn, bkTableColumnGroup:
        begin
          Box.Width := 0;
          Box.Height := 0;
        end;
    else
      if bfRuby in Box.Flags then
        LayoutRubyContainer(Box, ContentInput)
      else
        LayoutBlockFlow(Box, ContentInput);
    end;
    if Box.Kind = bkReplaced then
      SetOwnCollapsingMargins(Box);
    ComputeRelativeOffset(Box, Input.AvailableWidth, Input.ContainingHeight);
    if OwnList <> nil then
      LayoutPositionedBoxes(Box, OwnList, ContentInput);
  finally
    OwnList.Free;
  end;
  KeepEscapingBoxes(Box, Input, PositionedBefore, FixedBefore);
  if (Input.Floats <> nil) and (Input.Floats.Count > FloatsBefore) then
    Include(Box.Flags, bfHasEscapingFloats);
  Box.Flags := Box.Flags - [bfNeedsLayout, bfChildNeedsLayout];
  if ChildrenUseHeight(Box) then
    Include(Box.Flags, bfChildrenUseHeight)
  else
    Exclude(Box.Flags, bfChildrenUseHeight);
  RememberLayoutInput(Box, Input);
  Box.LaidOutMargin := Box.Margin;
  Box.LaidOutBorder := Box.Border;
  Box.LaidOutPadding := Box.Padding;
end;

procedure MeasureBox(Box: TLayoutBox; const Input: TLayoutInput; out Width, Height, Baseline: Single);
begin
  if (bfMeasured in Box.Flags) and (AlwaysLaidOutFlags * Box.Flags = []) and SameMeasureInput(Box, Input) then
  begin
    { The edges as the measuring layout left them (the caller may have
      resolved them for another width since). }
    Box.Margin := Box.MeasuredMargin;
    Box.Border := Box.MeasuredBorder;
    Box.Padding := Box.MeasuredPadding;
    Width := Box.MeasuredWidth;
    Height := Box.MeasuredHeight;
    Baseline := Box.MeasuredBaseline;
    Exit;
  end;
  LayoutBox(Box, Input);
  Width := Box.Width;
  Height := Box.Height;
  if Box.FirstBaseline >= 0 then
    Baseline := Box.FirstBaseline
  else
    Baseline := Box.Height;
  RememberMeasureInput(Box, Input);
  if Input.FixedHeight < 0 then
    Include(Box.Flags, bfLaidOutToMeasure)
  else
    Exclude(Box.Flags, bfLaidOutToMeasure);
  Box.MeasuredWidth := Width;
  Box.MeasuredHeight := Height;
  Box.MeasuredBaseline := Baseline;
  Box.MeasuredMargin := Box.Margin;
  Box.MeasuredBorder := Box.Border;
  Box.MeasuredPadding := Box.Padding;
  Include(Box.Flags, bfMeasured);
end;

end.
