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
  Building the display list from the box tree, in the painting order of
  CSS 2.2 Appendix E.

  Each stacking context (the root, positioned boxes with a z-index,
  boxes with opacity, transforms, filters, isolation, fixed and sticky
  boxes; positioned boxes with z-index auto, floats and atomic inlines
  are painted as if they were one) paints: its own background, borders
  and shadows; the stacking contexts below it with negative z-index;
  the backgrounds of its in-flow blocks in tree order; its floats; its
  inline content (inline boxes' backgrounds and borders, text with its
  decorations, atomic inlines, replaced content); positioned
  descendants with z-index auto or 0 in tree order; then those with
  positive z-index; and outlines. Overflow clips become clip pairs (with
  the scroll offset of scroll containers applied to their contents),
  opacity becomes a group.

  The root element's background (or the body's, when the root has
  none) paints the whole canvas, as CSS Backgrounds says.

  Built again, a list copies the items of the boxes that did not change
  from the last one (as Gecko's retained display lists keep the items
  of frames not marked modified): each box remembers where its items
  for each flow phase and as a layer went (TLayoutBox.PaintRanges), and
  while neither it nor anything below it was marked changed since
  (PaintStamp; SubtreePaintStamp of the boxes above: a text decoration)
  and it is at the same place and size, the items are copied, with the
  ranges of the boxes inside them, instead of being made again. A
  change deep in the page rebuilds the boxes on its way up and copies
  their siblings.
}
unit Web.Paint.Builder;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Resources, Web.Paint.DisplayList;

type
  TRangeLogEntry = record
    Box: TLayoutBox;
    RangeIndex: Integer;
    First: Integer;
  end;

  { What a build leaves for the next: its list (Previous once the next
    build has a list of its own), the epoch it ran at and the record of
    the ranges it made, in the order they ended. }
  TBuildHistory = class
  public
    Previous: TDisplayList;
    PreviousEpoch: LongWord;
    PreviousLog: array of TRangeLogEntry;
    PreviousLogCount: Integer;
    Log: array of TRangeLogEntry;
    LogCount: Integer;
    { What the items depend on beyond the boxes. }
    ViewportWidth, ViewportHeight: Single;
    CanvasBox: TLayoutBox;
    { Whether Previous may be copied from (the owner clears it when
      kept items can no longer be trusted). }
    Valid: Boolean;
    { Items copied and made by the last build. }
    CopiedItems, MadeItems: Integer;
  end;

{ Fills List from the laid out tree under Root (the viewport box);
  with History, copying what did not change from its previous list. }
{ Backgrounds False (printing without backgrounds): no background
  colours, images or box shadows, a white canvas. }
procedure BuildDisplayList(Root: TLayoutBox; Resources: TDocumentResources; List: TDisplayList;
  History: TBuildHistory = nil; Backgrounds: Boolean = True);

implementation

uses
  Math, SysUtils, Web.Dom, Web.Atoms, Web.Layout.LineClamp, Web.Layout.Fieldset, Web.Layout.FormControls, Web.Paint.Filters, Drawing.Colors, Drawing.Rasterizer, Drawing.SmoothRoundedRectangles,
  Css.ComputedStyle, Css.ComputedValues, Css.Colors, Css.Values, Css.Keywords, Css.PropertyIds,
  Web.Layout.Values, Web.Layout.TreeBuilder, Web.Text.FontInstances, Web.Paint.Sticky, Image.Model,
  Web.Dom.FormControls, Web.Dom.InputValues, Css.TransformMatrices, Web.Layout.Transforms,
  Web.Layout.TableBorders, Web.Text.Emphasis, Web.Encoding.Utf8, Svg.FilterGraphs,
  Web.Paint.FilterReferences;

type
  TClipEntry = record
    X, Y, Width, Height: Single;
    Radii: Integer;
  end;
  TClipChain = array of TClipEntry;

  TLayer = record
    Box: TLayoutBox;
    X, Y: Single;
    Z: Integer;
    Order: Integer;
    Clips: TClipChain;
    { A positioned box with z-index auto (no stacking context of its
      own): its positioned descendants are layers of the same stacking
      context, collected beside it, not painted by it. }
    Flattened: Boolean;
  end;
  TLayerArray = array of TLayer;

  TPhase = (phBlocks, phFloats, phInline);

  TBuilder = record
    List: TDisplayList;
    Resources: TDocumentResources;
    CanvasBox: TLayoutBox;
    Order: Integer;
    ViewportWidth, ViewportHeight: Single;
    { Drawing the glyphs of a background-clip: text mask: text only, in
      opaque black, no backgrounds, borders or replaced content. }
    TextMask: Boolean;
    { The block container of the inline box fragments being painted, and
      its origin (an inline box's text for its text mask). }
    InlineContainer: TLayoutBox;
    InlineX, InlineY: Single;
    { Copying from the last build (nil: everything made anew). }
    History: TBuildHistory;
    Epoch: LongWord;
    { Printing without backgrounds. }
    SkipBackgrounds: Boolean;
  end;

const
  { TBoxPaintRange.Kind: a flow phase (Ord(TPhase)), or a layer. }
  RangeLayer = 3;
  RangeLayerAlone = 4;

procedure PaintLayer(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single;
  WithDescendantLayers: Boolean = True); forward;
procedure WalkFlow(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; Phase: TPhase); forward;
procedure PaintText(var Builder: TBuilder; const Fragment: TLineFragment; X, Y: Single); forward;

function ToColor(const Color: TCssColor): TColor;
var
  Rgba: TCssRgba8;
begin
  Rgba := ColorToRgba8(Color);
  Result := ArgbColor(Rgba.Alpha, Rgba.Red, Rgba.Green, Rgba.Blue);
end;

function StyleColor(Box: TLayoutBox; Id: TCssPropertyId): TColor;
begin
  Result := ToColor(Box.Style.ColorOf(Id));
end;

function IsVisible(Box: TLayoutBox): Boolean;
begin
  Result := Box.Style.Keyword(cpVisibility) = kwVisible;
end;

function IsLayer(Box: TLayoutBox): Boolean;
begin
  Result := Box.IsPositioned or MakesStackingContext(Box);
end;

{ A corner radius from its computed value (percentages of the box). }
procedure CornerRadius(Box: TLayoutBox; Id: TCssPropertyId; out Radius: TPrecisePoint);
var
  Value: PCssComputedValue;

  function Part(Item: TCssValue; Basis: Single): Single;
  begin
    if Item.Kind = vkPercentage then
      Result := Item.Number * Basis / 100
    else
      Result := Item.Number;
  end;

begin
  Value := Box.Style.Value(Id);
  Radius.X := 0;
  Radius.Y := 0;
  case Value^.Kind of
    cvLength:
      begin
        Radius.X := Value^.Number;
        Radius.Y := Value^.Number;
      end;
    cvPercentage:
      begin
        Radius.X := Value^.Percent * Box.Width / 100;
        Radius.Y := Value^.Percent * Box.Height / 100;
      end;
    cvLengthPercentage, cvCalc:
      begin
        Radius.X := ResolveComputed(Value^, Box.Width);
        Radius.Y := ResolveComputed(Value^, Box.Height);
      end;
    cvValue:
      if (Value^.Data <> nil) and (Value^.Data.Kind = vkList) and (Value^.Data.Count >= 2) then
      begin
        Radius.X := Part(Value^.Data.Items[0], Box.Width);
        Radius.Y := Part(Value^.Data.Items[1], Box.Height);
      end;
  end;
end;

{ The border box radii; False when all are 0. }
function BorderRadii(Box: TLayoutBox; out Radii: TCornerRadii): Boolean;
var
  Corner: Integer;
begin
  CornerRadius(Box, cpBorderTopLeftRadius, Radii[0]);
  CornerRadius(Box, cpBorderTopRightRadius, Radii[1]);
  CornerRadius(Box, cpBorderBottomRightRadius, Radii[2]);
  CornerRadius(Box, cpBorderBottomLeftRadius, Radii[3]);
  Result := False;
  for Corner := 0 to 3 do
    if (Radii[Corner].X > 0) and (Radii[Corner].Y > 0) then
      Result := True;
  if Result then
    FitCornerRadii(Radii, Box.Width, Box.Height);
end;

{ The radii shrunk by insets (for the padding and content boxes). }
function InsetRadii(const Radii: TCornerRadii; Top, Right, Bottom, Left: Single): TCornerRadii;
begin
  Result[0].X := Max(0, Radii[0].X - Left);
  Result[0].Y := Max(0, Radii[0].Y - Top);
  Result[1].X := Max(0, Radii[1].X - Right);
  Result[1].Y := Max(0, Radii[1].Y - Top);
  Result[2].X := Max(0, Radii[2].X - Right);
  Result[2].Y := Max(0, Radii[2].Y - Bottom);
  Result[3].X := Max(0, Radii[3].X - Left);
  Result[3].Y := Max(0, Radii[3].Y - Bottom);
end;

{ ---- backgrounds ---- }

function LayerItem(List: PCssComputedValue; Index: Integer): TCssValue;
begin
  Result := nil;
  if (List^.Kind <> cvValue) or (List^.Data = nil) then
    Exit;
  if List^.Data.Kind = vkList then
  begin
    if List^.Data.Count = 0 then
      Exit;
    Result := List^.Data.Items[Index mod List^.Data.Count];
  end
  else
    Result := List^.Data;
end;

function LayerKeyword(Style: TCssComputedStyle; Id: TCssPropertyId; Index: Integer; Default: TCssKeyword): TCssKeyword;
var
  Item: TCssValue;
  Value: PCssComputedValue;
begin
  Value := Style.Value(Id);
  if Value^.Kind = cvKeyword then
    Exit(TCssKeyword(Value^.Keyword));
  Item := LayerItem(Value, Index);
  if (Item <> nil) and (Item.Kind = vkKeyword) then
    Result := Item.Keyword
  else
    Result := Default;
end;

function PositionPart(Item: TCssValue; Free: Single): Single;
var
  Index: Integer;
  Keyword: TCssKeyword;
  Offset: Single;
begin
  Result := 0;
  if Item = nil then
    Exit;
  case Item.Kind of
    vkPercentage: Result := Item.Number * Free / 100;
    vkDimension, vkNumber: Result := Item.Number;
    vkKeyword:
      case Item.Keyword of
        kwCenter: Result := Free / 2;
        kwRight, kwBottom: Result := Free;
      end;
    vkCalc: Result := 0;
    vkList:
      begin
        { "right 10px" }
        Keyword := kwLeft;
        Offset := 0;
        for Index := 0 to Item.Count - 1 do
          if Item.Items[Index].Kind = vkKeyword then
            Keyword := Item.Items[Index].Keyword
          else if Item.Items[Index].Kind = vkPercentage then
            Offset := Item.Items[Index].Number * Free / 100
          else
            Offset := Item.Items[Index].Number;
        if KeywordIn(Keyword, [kwRight, kwBottom]) then
          Result := Free - Offset
        else if Keyword = kwCenter then
          Result := Free / 2 + Offset
        else
          Result := Offset;
      end;
  end;
end;

type
  { The properties of a list of image layers: backgrounds or masks. }
  TImageLayerIds = record
    Image, PositionX, PositionY, Size, Repeating, Origin: TCssPropertyId;
    DefaultOrigin: TCssKeyword;
  end;

const
  BackgroundLayerIds: TImageLayerIds = (Image: cpBackgroundImage; PositionX: cpBackgroundPositionX;
    PositionY: cpBackgroundPositionY; Size: cpBackgroundSize; Repeating: cpBackgroundRepeat;
    Origin: cpBackgroundOrigin; DefaultOrigin: kwPaddingBox);
  MaskLayerIds: TImageLayerIds = (Image: cpMaskImage; PositionX: cpMaskPositionX; PositionY: cpMaskPositionY;
    Size: cpMaskSize; Repeating: cpMaskRepeat; Origin: cpMaskOrigin; DefaultOrigin: kwBorderBox);

procedure TileSize(Style: TCssComputedStyle; SizeId: TCssPropertyId; Layer: Integer; AreaWidth, AreaHeight,
  ImageWidth, ImageHeight: Single; out Width, Height: Single);
var
  Item, First, Second: TCssValue;
  Ratio: Single;

  function Dimension(Value: TCssValue; Basis: Single; out Size: Single): Boolean;
  begin
    Result := False;
    Size := 0;
    if Value = nil then
      Exit;
    if Value.Kind = vkPercentage then
    begin
      Size := Value.Number * Basis / 100;
      Result := True;
    end
    else if Value.Kind in [vkDimension, vkNumber] then
    begin
      Size := Value.Number;
      Result := True;
    end;
  end;

var
  HasWidth, HasHeight: Boolean;
begin
  Width := ImageWidth;
  Height := ImageHeight;
  if ImageHeight > 0 then
    Ratio := ImageWidth / ImageHeight
  else
    Ratio := 0;
  Item := LayerItem(Style.Value(SizeId), Layer);
  if Item = nil then
    Exit;
  if Item.Kind = vkKeyword then
  begin
    if (KeywordIn(Item.Keyword, [kwCover, kwContain])) and (Ratio > 0) then
    begin
      Width := AreaWidth;
      Height := Width / Ratio;
      if (Item.Keyword = kwCover) and (Height < AreaHeight) or (Item.Keyword = kwContain) and (Height > AreaHeight) then
      begin
        Height := AreaHeight;
        Width := Height * Ratio;
      end;
    end;
    Exit;
  end;
  First := Item;
  Second := nil;
  if (Item.Kind = vkList) and (Item.Count >= 1) then
  begin
    First := Item.Items[0];
    if Item.Count >= 2 then
      Second := Item.Items[1];
  end;
  HasWidth := Dimension(First, AreaWidth, Width);
  HasHeight := Dimension(Second, AreaHeight, Height);
  if HasWidth and not HasHeight then
  begin
    if Ratio > 0 then
      Height := Width / Ratio
    else
      Height := AreaHeight;
  end
  else if HasHeight and not HasWidth then
  begin
    if Ratio > 0 then
      Width := Height * Ratio
    else
      Width := AreaWidth;
  end
  else if not HasWidth and not HasHeight then
  begin
    Width := ImageWidth;
    Height := ImageHeight;
  end;
end;

{ One image layer (a url() image or a gradient) of a box whose border
  box is at (X, Y, Width, Height), clipped to the Clip rectangle. }
procedure PaintImageLayer(var Builder: TBuilder; Box: TLayoutBox; Style: TCssComputedStyle;
  constref Ids: TImageLayerIds; Layer: Integer; Item: TCssValue; X, Y, Width, Height, ClipX, ClipY, ClipWidth,
  ClipHeight: Single);
var
  Origin, Repeating: TCssKeyword;
  AreaX, AreaY, AreaWidth, AreaHeight: Single;
  TileWidth, TileHeight, PositionX, PositionY: Single;
  ImageRun: TImageRun;
  GradientRun: TGradientRun;
  Image: TImage;
  Entry: PDisplayItem;
begin
  Origin := LayerKeyword(Style, Ids.Origin, Layer, Ids.DefaultOrigin);
  AreaX := X;
  AreaY := Y;
  AreaWidth := Width;
  AreaHeight := Height;
  if KeywordIn(Origin, [kwPaddingBox, kwContentBox]) then
  begin
    AreaX := AreaX + Box.Border[sideLeft];
    AreaY := AreaY + Box.Border[sideTop];
    AreaWidth := AreaWidth - Box.Border[sideLeft] - Box.Border[sideRight];
    AreaHeight := AreaHeight - Box.Border[sideTop] - Box.Border[sideBottom];
    if Origin = kwContentBox then
    begin
      AreaX := AreaX + Box.Padding[sideLeft];
      AreaY := AreaY + Box.Padding[sideTop];
      AreaWidth := AreaWidth - Box.Padding[sideLeft] - Box.Padding[sideRight];
      AreaHeight := AreaHeight - Box.Padding[sideTop] - Box.Padding[sideBottom];
    end;
  end;
  Repeating := LayerKeyword(Style, Ids.Repeating, Layer, kwRepeat);
  if Item.Kind = vkUrl then
  begin
    Image := nil;
    if Builder.Resources <> nil then
      Image := Builder.Resources.UrlImage(Item.Text, Item.BaseUrl);
    if Image = nil then
      Exit;
    TileSize(Style, Ids.Size, Layer, AreaWidth, AreaHeight, Image.Width, Image.Height, TileWidth, TileHeight);
    PositionX := PositionPart(LayerItem(Style.Value(Ids.PositionX), Layer), AreaWidth - TileWidth);
    PositionY := PositionPart(LayerItem(Style.Value(Ids.PositionY), Layer), AreaHeight - TileHeight);
    ImageRun.Image := Image;
    ImageRun.TileX := AreaX + PositionX;
    ImageRun.TileY := AreaY + PositionY;
    ImageRun.TileWidth := TileWidth;
    ImageRun.TileHeight := TileHeight;
    ImageRun.RepeatX := KeywordIn(Repeating, [kwRepeat, kwRepeatX, kwSpace, kwRound]);
    ImageRun.RepeatY := KeywordIn(Repeating, [kwRepeat, kwRepeatY, kwSpace, kwRound]);
    ImageRun.Pixelated := KeywordIn(Style.Keyword(cpImageRendering), [kwPixelated, kwCrispEdges]);
    Entry := Builder.List.Add(diImage, ClipX, ClipY, ClipWidth, ClipHeight, Box);
    Entry^.Index := Builder.List.AddImage(ImageRun);
  end
  else if Item.Kind = vkFunction then
  begin
    TileSize(Style, Ids.Size, Layer, AreaWidth, AreaHeight, AreaWidth, AreaHeight, TileWidth, TileHeight);
    PositionX := PositionPart(LayerItem(Style.Value(Ids.PositionX), Layer), AreaWidth - TileWidth);
    PositionY := PositionPart(LayerItem(Style.Value(Ids.PositionY), Layer), AreaHeight - TileHeight);
    GradientRun.Gradient := Item;
    GradientRun.CurrentColor := ToColor(Style.Color);
    GradientRun.BoxX := AreaX + PositionX;
    GradientRun.BoxY := AreaY + PositionY;
    GradientRun.BoxWidth := TileWidth;
    GradientRun.BoxHeight := TileHeight;
    if (TileWidth >= AreaWidth - 0.5) and (TileHeight >= AreaHeight - 0.5) or (Repeating = kwNoRepeat) then
      Entry := Builder.List.Add(diGradient, Max(ClipX, GradientRun.BoxX), Max(ClipY, GradientRun.BoxY),
        Min(ClipX + ClipWidth, GradientRun.BoxX + TileWidth) - Max(ClipX, GradientRun.BoxX),
        Min(ClipY + ClipHeight, GradientRun.BoxY + TileHeight) - Max(ClipY, GradientRun.BoxY), Box)
    else
      Entry := Builder.List.Add(diGradient, ClipX, ClipY, ClipWidth, ClipHeight, Box);
    Entry^.Value := Ord(Repeating <> kwNoRepeat);
    Entry^.Index := Builder.List.AddGradient(GradientRun);
  end;
end;

procedure PaintBackgroundFill(var Builder: TBuilder; Box: TLayoutBox; Style: TCssComputedStyle;
  X, Y, Width, Height: Single; const Outer: TCornerRadii; HasRadii: Boolean);
var
  Images: PCssComputedValue;
  Count, Layer: Integer;
  Item: TCssValue;
  Clip: TCssKeyword;
  ClipX, ClipY, ClipWidth, ClipHeight: Single;
  Entry: PDisplayItem;
  Radii: TCornerRadii;
  Color: TColor;
begin
  { The color, under every image, clipped by the last layer's clip. }
  Clip := LayerKeyword(Style, cpBackgroundClip, 0, kwBorderBox);
  ClipX := X;
  ClipY := Y;
  ClipWidth := Width;
  ClipHeight := Height;
  Radii := Outer;
  if KeywordIn(Clip, [kwPaddingBox, kwContentBox]) then
  begin
    ClipX := X + Box.Border[sideLeft];
    ClipY := Y + Box.Border[sideTop];
    ClipWidth := Width - Box.Border[sideLeft] - Box.Border[sideRight];
    ClipHeight := Height - Box.Border[sideTop] - Box.Border[sideBottom];
    Radii := InsetRadii(Outer, Box.Border[sideTop], Box.Border[sideRight], Box.Border[sideBottom],
      Box.Border[sideLeft]);
    if Clip = kwContentBox then
    begin
      ClipX := ClipX + Box.Padding[sideLeft];
      ClipY := ClipY + Box.Padding[sideTop];
      ClipWidth := ClipWidth - Box.Padding[sideLeft] - Box.Padding[sideRight];
      ClipHeight := ClipHeight - Box.Padding[sideTop] - Box.Padding[sideBottom];
    end;
  end;
  Color := ToColor(Style.ColorOf(cpBackgroundColor));
  if AlphaOf(Color) > 0 then
  begin
    Entry := Builder.List.Add(diRectangle, ClipX, ClipY, ClipWidth, ClipHeight, Box);
    Entry^.Color := Color;
    if HasRadii then
      Entry^.Index := Builder.List.AddRadii(Radii);
  end;
  Images := Style.Value(cpBackgroundImage);
  if (Images^.Kind <> cvValue) or (Images^.Data = nil) then
    Exit;
  if Images^.Data.Kind = vkList then
    Count := Images^.Data.Count
  else
    Count := 1;
  if HasRadii then
  begin
    Entry := Builder.List.Add(diPushClip, ClipX, ClipY, ClipWidth, ClipHeight, Box);
    Entry^.Index := Builder.List.AddRadii(Radii);
  end;
  for Layer := Count - 1 downto 0 do
  begin
    Item := LayerItem(Images, Layer);
    if (Item = nil) or (Item.Kind = vkKeyword) then
      Continue;
    PaintImageLayer(Builder, Box, Style, BackgroundLayerIds, Layer, Item, X, Y, Width, Height, ClipX, ClipY,
      ClipWidth, ClipHeight);
  end;
  if HasRadii then
    Builder.List.Add(diPopClip, 0, 0, 0, 0, Box);
end;

function IsInside(Box, Ancestor: TLayoutBox): Boolean;
begin
  while Box <> nil do
  begin
    if Box = Ancestor then
      Exit(True);
    Box := Box.Parent;
  end;
  Result := False;
end;

{ The glyphs of Box's text, for its background-clip: text mask: an
  inline box's from its container's fragments, a block's from its flow. }
procedure PaintTextMask(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Index: Integer;
  Container: TLayoutBox;
  Fragment: PLineFragment;
begin
  if Box.Kind = bkInline then
  begin
    Container := Builder.InlineContainer;
    if (Container = nil) or (Container.Inline = nil) then
      Exit;
    for Index := 0 to Container.Inline.FragmentCount - 1 do
    begin
      Fragment := @Container.Inline.Fragments[Index];
      if (Fragment^.Kind = fkText) and not Fragment^.Clipped and IsInside(TLayoutBox(Fragment^.Box), Box) then
        PaintText(Builder, Fragment^, Builder.InlineX, Builder.InlineY);
    end;
  end
  else
    WalkFlow(Builder, Box, X, Y, phInline);
end;

{ The background; with background-clip: text, drawn through a mask of
  the box's glyphs (the text itself then usually transparent with
  -webkit-text-fill-color). }
procedure PaintBackgroundLayers(var Builder: TBuilder; Box: TLayoutBox; Style: TCssComputedStyle;
  X, Y, Width, Height: Single; const Outer: TCornerRadii; HasRadii: Boolean);
var
  Entry: PDisplayItem;
begin
  if Builder.TextMask or Builder.SkipBackgrounds then
    Exit;
  if LayerKeyword(Style, cpBackgroundClip, 0, kwBorderBox) <> kwText then
  begin
    PaintBackgroundFill(Builder, Box, Style, X, Y, Width, Height, Outer, HasRadii);
    Exit;
  end;
  Entry := Builder.List.Add(diPushMask, X, Y, Width, Height, Box);
  Entry^.Value := 1;
  Builder.TextMask := True;
  try
    PaintTextMask(Builder, Box, X, Y);
  finally
    Builder.TextMask := False;
  end;
  Builder.List.Add(diMaskContent, X, Y, 0, 0, nil);
  PaintBackgroundFill(Builder, Box, Style, X, Y, Width, Height, Outer, HasRadii);
  Builder.List.Add(diPopMask, 0, 0, 0, 0, Box);
end;

procedure PaintShadows(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; Inset: Boolean; const Radii: TCornerRadii;
  HasRadii: Boolean);
var
  Shadows: PCssComputedValue;
  Index, Part: Integer;
  Shadow, Item: TCssValue;
  Run: TShadowRun;
  Color: TColor;
  Lengths: array[0..3] of Single;
  LengthCount: Integer;
  IsInset: Boolean;
  Entry: PDisplayItem;
  Extent: Single;
begin
  if Builder.SkipBackgrounds then
    Exit;
  Shadows := Box.Style.Value(cpBoxShadow);
  if (Shadows^.Kind <> cvValue) or (Shadows^.Data = nil) then
    Exit;
  { The first shadow is on top: paint from the last. }
  for Index := Shadows^.Data.Count - 1 downto 0 do
  begin
    if Shadows^.Data.Kind = vkList then
      Shadow := Shadows^.Data.Items[Index]
    else
      Shadow := Shadows^.Data;
    Color := ToColor(Box.Style.Color);
    LengthCount := 0;
    IsInset := False;
    FillChar(Lengths, SizeOf(Lengths), 0);
    for Part := 0 to Shadow.Count - 1 do
    begin
      Item := Shadow.Items[Part];
      case Item.Kind of
        vkColor: Color := ToColor(Item.Color);
        vkDimension, vkNumber:
          if LengthCount < 4 then
          begin
            Lengths[LengthCount] := Item.Number;
            Inc(LengthCount);
          end;
        vkKeyword:
          if Item.Keyword = kwInset then
            IsInset := True;
      end;
    end;
    if IsInset <> Inset then
      Continue;
    Run.OffsetX := Lengths[0];
    Run.OffsetY := Lengths[1];
    Run.Blur := Max(0, Lengths[2]);
    Run.Spread := Lengths[3];
    Run.Inset := IsInset;
    Run.BoxX := X;
    Run.BoxY := Y;
    Run.BoxWidth := Box.Width;
    Run.BoxHeight := Box.Height;
    Run.Radii := -1;
    if HasRadii then
      Run.Radii := Builder.List.AddRadii(Radii);
    if IsInset then
      Entry := Builder.List.Add(diShadow, X, Y, Box.Width, Box.Height, Box)
    else
    begin
      Extent := Run.Blur + Abs(Run.Spread);
      Entry := Builder.List.Add(diShadow, X + Run.OffsetX - Extent, Y + Run.OffsetY - Extent,
        Box.Width + 2 * Extent, Box.Height + 2 * Extent, Box);
    end;
    Entry^.Color := Color;
    Entry^.Index := Builder.List.AddShadow(Run);
  end;
end;

function SideStyle(Box: TLayoutBox; Id: TCssPropertyId): TCssKeyword;
begin
  Result := Box.Style.Keyword(Id);
end;

procedure PaintBorders(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; const Radii: TCornerRadii;
  HasRadii: Boolean);
var
  Sides: TBorderSides;
  Entry: PDisplayItem;
  Any: Boolean;
  Side: Integer;
begin
  Sides.Widths[0] := Box.Border[sideTop];
  Sides.Widths[1] := Box.Border[sideRight];
  Sides.Widths[2] := Box.Border[sideBottom];
  Sides.Widths[3] := Box.Border[sideLeft];
  Sides.Colors[0] := StyleColor(Box, cpBorderTopColor);
  Sides.Colors[1] := StyleColor(Box, cpBorderRightColor);
  Sides.Colors[2] := StyleColor(Box, cpBorderBottomColor);
  Sides.Colors[3] := StyleColor(Box, cpBorderLeftColor);
  Sides.Styles[0] := SideStyle(Box, cpBorderTopStyle);
  Sides.Styles[1] := SideStyle(Box, cpBorderRightStyle);
  Sides.Styles[2] := SideStyle(Box, cpBorderBottomStyle);
  Sides.Styles[3] := SideStyle(Box, cpBorderLeftStyle);
  Any := False;
  for Side := 0 to 3 do
    if (Sides.Widths[Side] > 0) and (AlphaOf(Sides.Colors[Side]) > 0) and
       not KeywordIn(Sides.Styles[Side], [kwNone, kwHidden]) then
      Any := True;
  if not Any then
    Exit;
  Sides.Radii := -1;
  if HasRadii then
    Sides.Radii := Builder.List.AddRadii(Radii);
  Entry := Builder.List.Add(diBorder, X, Y, Box.Width, Box.Height, Box);
  Entry^.Index := Builder.List.AddBorder(Sides);
end;

procedure PaintOutline(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Width, Offset: Single;
  Style: TCssKeyword;
  Sides: TBorderSides;
  Side: Integer;
  Entry: PDisplayItem;
begin
  Style := Box.Style.Keyword(cpOutlineStyle);
  Width := Box.Style.Value(cpOutlineWidth)^.Number;
  if (Width <= 0) or KeywordIn(Style, [kwNone, kwHidden]) then
    Exit;
  if Style = kwAuto then
    Style := kwSolid;
  Offset := LengthOf(Box.Style, cpOutlineOffset, 0);
  for Side := 0 to 3 do
  begin
    Sides.Widths[Side] := Width;
    Sides.Colors[Side] := StyleColor(Box, cpOutlineColor);
    Sides.Styles[Side] := Style;
  end;
  Sides.Radii := -1;
  Entry := Builder.List.Add(diBorder, X - Offset - Width, Y - Offset - Width, Box.Width + 2 * (Offset + Width),
    Box.Height + 2 * (Offset + Width), Box);
  Entry^.Index := Builder.List.AddBorder(Sides);
end;

{ A password's characters as bullets (one per character). }
function MaskedText(const Text: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Text) do
    if (Ord(Text[Index]) and $C0) <> $80 then
      Result := Result + #$E2#$80#$A2;
end;

{ A colour input's value fills its content box, a little inside. }
procedure PaintColorSwatch(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Element: TElement;
  Value: string;
  Rgb: LongWord;
  Index: Integer;
  Entry: PDisplayItem;
  Inset: Single;
begin
  if (Box.Node = nil) or not Box.Node.IsElement then
    Exit;
  Element := TElement(Box.Node);
  if not Element.IsHtmlElement(AtomInput) or (InputType(Element) <> 'color') then
    Exit;
  Value := InputValue(Element);
  if (Length(Value) <> 7) or (Value[1] <> '#') then
    Exit;
  Rgb := 0;
  for Index := 2 to 7 do
    case Value[Index] of
      '0'..'9': Rgb := Rgb * 16 + LongWord(Ord(Value[Index]) - Ord('0'));
      'a'..'f': Rgb := Rgb * 16 + LongWord(Ord(Value[Index]) - Ord('a') + 10);
    else
      Exit;
    end;
  Inset := 2;
  if (Box.ContentWidth <= 2 * Inset) or (Box.ContentHeight <= 2 * Inset) then
    Exit;
  Entry := Builder.List.Add(diRectangle, X + Box.ContentLeft + Inset, Y + Box.ContentTop + Inset,
    Box.ContentWidth - 2 * Inset, Box.ContentHeight - 2 * Inset, Box);
  Entry^.Color := TColor($FF000000 or Rgb);
end;

procedure PaintReplacedContent(var Builder: TBuilder; Box: TReplacedBox; X, Y: Single);
var
  ContentX, ContentY, ContentWidth, ContentHeight, DrawWidth, DrawHeight, Ratio: Single;
  Fit: TCssKeyword;
  Run: TImageRun;
  Entry: PDisplayItem;
  NeedsClip: Boolean;
  Text: string;
  Color: TColor;
begin
  ContentX := X + Box.ContentLeft;
  ContentY := Y + Box.ContentTop;
  ContentWidth := Box.ContentWidth;
  ContentHeight := Box.ContentHeight;
  if Box.Content <> nil then
  begin
    { A frame: its document is painted there (Web.Layout.EmbeddedContent). }
    Entry := Builder.List.Add(diFrame, ContentX, ContentY, ContentWidth, ContentHeight, Box);
    Entry^.Index := Builder.List.AddFrame(Box.Content);
    Exit;
  end;
  if Box.ControlKind <> ControlImage then
  begin
    Entry := Builder.List.Add(diControl, ContentX, ContentY, ContentWidth, ContentHeight, Box);
    Entry^.Index := Box.ControlKind;
    Entry^.Color := ToColor(Box.Style.Color);
    if (Box.Node <> nil) and Box.Node.IsElement and TElement(Box.Node).IsHtmlElement(AtomInput) and
      Web.Dom.FormControls.InputChecked(TElement(Box.Node)) then
      Entry^.Value := 1;
    { How far along a range's thumb is, how full a meter or progress bar
      (-1: an indeterminate progress bar). }
    if (Box.ControlKind = ControlRange) and (Box.Node <> nil) and Box.Node.IsElement then
      Entry^.Value := RangeFraction(TElement(Box.Node), InputValue(TElement(Box.Node)))
    else if (Box.ControlKind = ControlMeter) and (Box.Node <> nil) and Box.Node.IsElement then
      Entry^.Value := GaugeFraction(TElement(Box.Node));
    if (Box.ControlKind in [ControlTextField, ControlTextArea]) and (Box.Node <> nil) and Box.Node.IsElement then
    begin
      if Box.ControlKind = ControlTextArea then
        Text := TextAreaValue(TElement(Box.Node))
      else if IsTextControl(TElement(Box.Node)) then
      begin
        { The user's text of a number or date field while it is edited. }
        Text := TextControlValue(TElement(Box.Node));
        if InputType(TElement(Box.Node)) = 'password' then
          Text := MaskedText(Text);
      end
      else if TElement(Box.Node).HasAttributeAtom(AtomValue) then
        Text := TElement(Box.Node).AttributeValueOf(AtomValue)
      else
        Text := '';
      Color := ToColor(Box.Style.Color);
      if (Text = '') and TElement(Box.Node).HasAttributeAtom(AtomPlaceholder) then
      begin
        Text := TElement(Box.Node).AttributeValueOf(AtomPlaceholder);
        { Firefox draws a placeholder in 54% of the text colour. }
        Color := FadeColor(Color, 138);
      end;
      if Text <> '' then
      begin
        Entry := Builder.List.Add(diControlText, ContentX, ContentY, ContentWidth, ContentHeight, Box);
        Entry^.Index := Builder.List.AddString(Text);
        Entry^.Color := Color;
      end;
    end;
    Exit;
  end;
  if (Box.Image = nil) or (Box.Image.Width = 0) or (Box.Image.Height = 0) then
    Exit;
  Fit := Box.Style.Keyword(cpObjectFit);
  DrawWidth := ContentWidth;
  DrawHeight := ContentHeight;
  Ratio := Box.Image.Width / Box.Image.Height;
  case Fit of
    kwContain, kwCover, kwScaleDown:
      begin
        DrawWidth := ContentWidth;
        DrawHeight := DrawWidth / Ratio;
        if ((Fit <> kwCover) and (DrawHeight > ContentHeight)) or ((Fit = kwCover) and (DrawHeight < ContentHeight)) then
        begin
          DrawHeight := ContentHeight;
          DrawWidth := DrawHeight * Ratio;
        end;
        if (Fit = kwScaleDown) and (DrawWidth > Box.Image.Width) then
        begin
          DrawWidth := Box.Image.Width;
          DrawHeight := Box.Image.Height;
        end;
      end;
    kwNone:
      begin
        DrawWidth := Box.Image.Width;
        DrawHeight := Box.Image.Height;
      end;
  end;
  Run.Image := Box.Image;
  Run.TileWidth := DrawWidth;
  Run.TileHeight := DrawHeight;
  Run.TileX := ContentX + PositionPart(LayerItem(Box.Style.Value(cpObjectPosition), 0), ContentWidth - DrawWidth);
  Run.TileY := ContentY + (ContentHeight - DrawHeight) / 2;
  if Box.Style.Value(cpObjectPosition)^.Kind = cvKeyword then
    Run.TileX := ContentX + (ContentWidth - DrawWidth) / 2;
  Run.RepeatX := False;
  Run.RepeatY := False;
  Run.Pixelated := KeywordIn(Box.Style.Keyword(cpImageRendering), [kwPixelated, kwCrispEdges]);
  NeedsClip := (DrawWidth > ContentWidth + 0.5) or (DrawHeight > ContentHeight + 0.5);
  Entry := Builder.List.Add(diImage, Max(ContentX, Run.TileX), Max(ContentY, Run.TileY),
    Min(ContentWidth, DrawWidth), Min(ContentHeight, DrawHeight), Box);
  Entry^.Index := Builder.List.AddImage(Run);
  if NeedsClip then;
end;

{ Background, shadows and borders of a box at (X, Y). }
{ A fieldset with a rendered legend: its background and border from
  the legend's middle (when the legend is taller than the border), the
  border broken across the legend's margin box. }
procedure PaintFieldsetDecorations(var Builder: TBuilder; Box, Legend: TLayoutBox; X, Y: Single);
var
  Radii: TCornerRadii;
  HasRadii: Boolean;
  Shift, SavedHeight, GapLeft, GapRight: Single;

  procedure BordersClippedTo(ClipX, ClipY, ClipWidth, ClipHeight: Single);
  begin
    if (ClipWidth <= 0) or (ClipHeight <= 0) then
      Exit;
    Builder.List.Add(diPushClip, ClipX, ClipY, ClipWidth, ClipHeight, Box);
    PaintBorders(Builder, Box, X, Y + Shift, Radii, HasRadii);
    Builder.List.Add(diPopClip, 0, 0, 0, 0, Box);
  end;

begin
  Shift := LegendBorderShift(Box, Legend);
  SavedHeight := Box.Height;
  Box.Height := Box.Height - Shift;
  if Box.Style.Keyword(cpPointerEvents) <> kwNone then
    Builder.List.Add(diHitArea, X, Y + Shift, Box.Width, Box.Height, Box);
  HasRadii := BorderRadii(Box, Radii);
  PaintShadows(Builder, Box, X, Y + Shift, False, Radii, HasRadii);
  if Box <> Builder.CanvasBox then
    PaintBackgroundLayers(Builder, Box, Box.Style, X, Y + Shift, Box.Width, Box.Height, Radii, HasRadii);
  PaintShadows(Builder, Box, X, Y + Shift, True, Radii, HasRadii);
  GapLeft := Legend.X - Legend.Margin[sideLeft];
  GapRight := Legend.X + Legend.Width + Legend.Margin[sideRight];
  BordersClippedTo(X, Y + Shift, GapLeft, Box.Height);
  BordersClippedTo(X + GapRight, Y + Shift, Box.Width - GapRight, Box.Height);
  BordersClippedTo(X + GapLeft, Y + Shift + Box.Border[sideTop], GapRight - GapLeft,
    Box.Height - Box.Border[sideTop]);
  Box.Height := SavedHeight;
end;

{ backdrop-filter: what is behind the border box, filtered, before the
  background is painted over it. Rounded corners do not clip it yet (a
  rounded clip draws into a group of its own, which holds nothing of
  the backdrop). }
procedure PaintBackdropFilter(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Operations: TFilterOperations;
  Entry: PDisplayItem;
begin
  if (Box.Kind in [bkViewport, bkInline]) or (Box = Builder.CanvasBox) then
    Exit;
  Operations := BackdropFilterOperationsOf(Box.Style);
  if Operations = nil then
    Exit;
  Entry := Builder.List.Add(diBackdropFilter, X, Y, Box.Width, Box.Height, Box);
  Entry^.Index := Builder.List.AddFilter(Operations);
end;

{ A drop-down select's arrow, at the end of its content box. }
procedure PaintSelectArrow(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Entry: PDisplayItem;
  Width: Single;
begin
  Width := Min(SelectArrowWidth, Box.ContentWidth);
  Entry := Builder.List.Add(diControl, X + Box.ContentLeft + Box.ContentWidth - Width, Y + Box.ContentTop, Width,
    Box.ContentHeight, Box);
  Entry^.Index := ControlSelectArrow;
  Entry^.Color := ToColor(Box.Style.Color);
end;

{ The native controls of a video or audio element with the controls
  attribute, over its content box (drawn from the element's state when
  the list is rasterized; Web.Media.Elements damages the box when it
  changes). The accent is the element's accent-color. }
procedure PaintMediaControls(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Element: TElement;
  Entry: PDisplayItem;
begin
  if (Box.Node = nil) or not Box.Node.IsElement then
    Exit;
  Element := TElement(Box.Node);
  if not (Element.IsHtmlElement(Atomize('video')) or Element.IsHtmlElement(Atomize('audio'))) or
     not Element.HasAttributeAtom(Atomize('controls')) then
    Exit;
  if (Box.ContentWidth <= 0) or (Box.ContentHeight <= 0) then
    Exit;
  Entry := Builder.List.Add(diControl, X + Box.ContentLeft, Y + Box.ContentTop, Box.ContentWidth,
    Box.ContentHeight, Box);
  Entry^.Index := ControlMediaControls;
  if Box.Style.Keyword(cpAccentColor) = kwAuto then
    Entry^.Color := RgbColor($00, $75, $FF)
  else
    Entry^.Color := StyleColor(Box, cpAccentColor);
end;

procedure PaintDecorations(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Radii: TCornerRadii;
  HasRadii: Boolean;
  Legend: TLayoutBox;
begin
  if (Box.Kind in [bkViewport, bkText, bkTableColumn, bkTableColumnGroup]) or not IsVisible(Box) then
    Exit;
  Legend := nil;
  if Box.Kind = bkBlock then
    Legend := RenderedLegendOf(Box);
  if Legend <> nil then
  begin
    PaintFieldsetDecorations(Builder, Box, Legend, X, Y);
    Exit;
  end;
  if Box.Style.Keyword(cpPointerEvents) <> kwNone then
    Builder.List.Add(diHitArea, X, Y, Box.Width, Box.Height, Box);
  HasRadii := BorderRadii(Box, Radii);
  PaintShadows(Builder, Box, X, Y, False, Radii, HasRadii);
  PaintBackdropFilter(Builder, Box, X, Y);
  if Box <> Builder.CanvasBox then
    PaintBackgroundLayers(Builder, Box, Box.Style, X, Y, Box.Width, Box.Height, Radii, HasRadii);
  PaintShadows(Builder, Box, X, Y, True, Radii, HasRadii);
  { Collapsing table borders are the table's (PaintCollapsedBorders). }
  if not (bfCollapsedBorders in Box.Flags) then
    PaintBorders(Builder, Box, X, Y, Radii, HasRadii);
  PaintColorSwatch(Builder, Box, X, Y);
  if Box.Kind = bkReplaced then
  begin
    PaintReplacedContent(Builder, TReplacedBox(Box), X, Y);
    PaintMediaControls(Builder, Box, X, Y);
  end
  else if DrawsSelectArrow(Box) then
    PaintSelectArrow(Builder, Box, X, Y);
end;

{ ---- text ---- }

procedure AddDecorationLines(var Builder: TBuilder; Text: TTextBox; const Fragment: TLineFragment; X, Y: Single;
  Font: TTextFont);
var
  Owner: TLayoutBox;
  Lines: PCssComputedValue;
  Thickness, Position: Single;
  Color: TColor;
  Entry: PDisplayItem;

  procedure AddLine(Top: Single);
  begin
    Entry := Builder.List.Add(diRectangle, X + Fragment.X, Top, Fragment.Width, Thickness, Text);
    Entry^.Color := Color;
  end;

  function HasLine(Value: PCssComputedValue; Keyword: TCssKeyword): Boolean;
  var
    Index: Integer;
  begin
    if Value^.Kind = cvKeyword then
      Exit(TCssKeyword(Value^.Keyword) = Keyword);
    Result := False;
    if (Value^.Kind = cvValue) and (Value^.Data <> nil) then
      for Index := 0 to Value^.Data.Count - 1 do
        if Value^.Data.Items[Index].IsKeyword(Keyword) then
          Exit(True);
  end;

begin
  Owner := Text.Parent;
  while Owner <> nil do
  begin
    Lines := Owner.Style.Value(cpTextDecorationLine);
    if not ((Lines^.Kind = cvKeyword) and (TCssKeyword(Lines^.Keyword) = kwNone)) then
    begin
      Color := ToColor(Owner.Style.ColorOf(cpTextDecorationColor));
      Thickness := Max(1, Font.Size / 14);
      if Owner.Style.Value(cpTextDecorationThickness)^.Kind = cvLength then
        Thickness := Owner.Style.Value(cpTextDecorationThickness)^.Number;
      Position := Y + Fragment.Baseline;
      if HasLine(Lines, kwUnderline) then
        AddLine(Position + Max(1, Font.Size * 0.1));
      if HasLine(Lines, kwOverline) then
        AddLine(Position - Font.Ascent);
      if HasLine(Lines, kwLineThrough) then
        AddLine(Position - Font.Size * 0.3);
    end;
    if (Owner.Kind <> bkInline) and ((Owner.IsAtomicInline) or Owner.IsOutOfFlow) then
      Break;
    Owner := Owner.Parent;
  end;
end;

{ Emphasis marks (Web.Text.Emphasis): one centred over (or under) each
  character that takes one. }
procedure AddEmphasisMarks(var Builder: TBuilder; Text: TTextBox; const Fragment: TLineFragment; X, Y: Single;
  Font: TTextFont);
var
  Mark: string;
  MarkFont: TTextFont;
  MarkWidth, Advance, Left, Baseline: Single;
  Index, Next: SizeInt;
  Stop: Integer;
  CodePoint: LongWord;
  Run: TTextRun;
  Entry: PDisplayItem;
  Color: TColor;
  Literal: Integer;
begin
  Mark := EmphasisMarkOf(Text.Style);
  if Mark = '' then
    Exit;
  Color := ToColor(Text.Style.ColorOf(cpTextEmphasisColor));
  if AlphaOf(Color) = 0 then
    Exit;
  MarkFont := EmphasisFontOf(Text.Style);
  MarkWidth := MarkFont.MeasureText(Mark, 1, Length(Mark));
  Baseline := Y + Fragment.Baseline + EmphasisBaselineOffset(Text.Style, Text.Node);
  Literal := Builder.List.AddString(Mark);
  Left := X + Fragment.X;
  Index := Fragment.TextStart;
  Stop := Fragment.TextStart + Fragment.TextLength;
  while Index < Stop do
  begin
    Next := Index;
    CodePoint := NextCodePoint(Text.Text, Next);
    Advance := Font.MeasureText(Text.Text, Index, Next - Index) + Fragment.LetterExtra;
    if CodePoint = 32 then
      Advance := Advance + Fragment.SpaceExtra;
    if TakesEmphasisMark(CodePoint) then
    begin
      Run := Default(TTextRun);
      Run.Font := MarkFont;
      Run.Literal := Literal;
      Run.Baseline := Baseline;
      Entry := Builder.List.Add(diText, Left + (Advance - Fragment.LetterExtra - MarkWidth) / 2,
        Baseline - MarkFont.Ascent, MarkWidth, MarkFont.Ascent + MarkFont.Descent, Text);
      Entry^.Color := Color;
      Entry^.Index := Builder.List.AddText(Run);
    end;
    Left := Left + Advance;
    Index := Next;
  end;
end;

{ -webkit-text-stroke: the glyphs grown by half the width (copies moved
  around a circle) in the stroke color; with a transparent fill only the
  ring outside the glyphs (the copies less the glyphs, as a mask). }
procedure PaintTextStroke(var Builder: TBuilder; Text: TTextBox; const Run: TTextRun; const Fragment: TLineFragment;
  X, Y, Width: Single; Hollow: Boolean);
const
  Directions = 8;
var
  Entry: PDisplayItem;
  Index: Integer;
  Radius, Angle, DeltaX, DeltaY, Left, Top, BoxWidth, BoxHeight: Single;
  Copy: TTextRun;
  Stroke: TColor;
begin
  Stroke := StyleColor(Text, cpWebkitTextStrokeColor);
  if AlphaOf(Stroke) = 0 then
    Exit;
  Radius := Width / 2;
  if Radius < 0.5 then
    Radius := 0.5;
  Left := X + Fragment.X - Radius;
  Top := Y + Fragment.Y - Radius;
  BoxWidth := Fragment.Width + 2 * Radius;
  BoxHeight := Fragment.Height + 2 * Radius;
  if Hollow then
  begin
    Entry := Builder.List.Add(diPushMask, Left, Top, BoxWidth, BoxHeight, Text);
    Entry^.Value := 1;
  end;
  for Index := 0 to Directions - 1 do
  begin
    Angle := 2 * Pi * Index / Directions;
    DeltaX := Radius * Cos(Angle);
    DeltaY := Radius * Sin(Angle);
    Copy := Run;
    Copy.Baseline := Run.Baseline + DeltaY;
    Entry := Builder.List.Add(diText, X + Fragment.X + DeltaX, Y + Fragment.Y + DeltaY, Fragment.Width,
      Fragment.Height, Text);
    if Hollow then
      Entry^.Color := ColorBlack
    else
      Entry^.Color := Stroke;
    Entry^.Index := Builder.List.AddText(Copy);
  end;
  if not Hollow then
    Exit;
  { Less the glyphs themselves. }
  Entry := Builder.List.Add(diPushMaskLayer, Left, Top, BoxWidth, BoxHeight, Text);
  Entry^.Value := 1;
  Entry^.Index := Ord(mcSubtract);
  Entry := Builder.List.Add(diText, X + Fragment.X, Y + Fragment.Y, Fragment.Width, Fragment.Height, Text);
  Entry^.Color := ColorBlack;
  Entry^.Index := Builder.List.AddText(Run);
  Builder.List.Add(diPopMaskLayer, 0, 0, 0, 0, Text);
  Builder.List.Add(diMaskContent, Left, Top, 0, 0, nil);
  Entry := Builder.List.Add(diRectangle, Left, Top, BoxWidth, BoxHeight, Text);
  Entry^.Color := Stroke;
  Entry^.Index := -1;
  Builder.List.Add(diPopMask, 0, 0, 0, 0, Text);
end;

procedure PaintText(var Builder: TBuilder; const Fragment: TLineFragment; X, Y: Single);
var
  Text: TTextBox;
  Run: TTextRun;
  Fill: TColor;
  StrokeWidth: Single;
  Entry: PDisplayItem;
  Shadow: PCssComputedValue;
  Item: TCssValue;
  Part: Integer;
  OffsetX, OffsetY: Single;
  ShadowColor: TColor;
  Count: Integer;
begin
  Text := TTextBox(Fragment.Box);
  if not IsVisible(Text) then
    Exit;
  Run.Box := Text;
  Run.Literal := -1;
  Run.Font := TextFontOf(Text.Style);
  Run.TextStart := Fragment.TextStart;
  Run.TextLength := Fragment.TextLength;
  Run.Baseline := Y + Fragment.Baseline;
  Run.SpaceExtra := Fragment.SpaceExtra;
  Run.LetterExtra := Fragment.LetterExtra;
  if Builder.TextMask then
  begin
    Entry := Builder.List.Add(diText, X + Fragment.X, Y + Fragment.Y, Fragment.Width, Fragment.Height, Text);
    Entry^.Color := ColorBlack;
    Entry^.Index := Builder.List.AddText(Run);
    Exit;
  end;
  { text-shadow: one offset copy each, without blur. }
  Shadow := Text.Style.Value(cpTextShadow);
  if (Shadow^.Kind = cvValue) and (Shadow^.Data <> nil) then
  begin
    Item := Shadow^.Data;
    if (Item.Kind = vkList) and (Item.Separator = lsComma) and (Item.Count > 0) then
      Item := Item.Items[0];
    ShadowColor := ToColor(Text.Style.Color);
    OffsetX := 0;
    OffsetY := 0;
    Count := 0;
    for Part := 0 to Item.Count - 1 do
      if Item.Items[Part].Kind = vkColor then
        ShadowColor := ToColor(Item.Items[Part].Color)
      else if Item.Items[Part].Kind in [vkDimension, vkNumber] then
      begin
        if Count = 0 then
          OffsetX := Item.Items[Part].Number
        else if Count = 1 then
          OffsetY := Item.Items[Part].Number;
        Inc(Count);
      end;
    Run.Baseline := Y + Fragment.Baseline + OffsetY;
    Entry := Builder.List.Add(diText, X + Fragment.X + OffsetX, Y + Fragment.Y + OffsetY, Fragment.Width,
      Fragment.Height, Text);
    Entry^.Color := ShadowColor;
    Entry^.Index := Builder.List.AddText(Run);
    Run.Baseline := Y + Fragment.Baseline;
  end;
  Fill := StyleColor(Text, cpWebkitTextFillColor);
  StrokeWidth := Text.Style.Value(cpWebkitTextStrokeWidth)^.Number;
  if StrokeWidth > 0 then
    PaintTextStroke(Builder, Text, Run, Fragment, X, Y, StrokeWidth, AlphaOf(Fill) = 0);
  if AlphaOf(Fill) > 0 then
  begin
    Entry := Builder.List.Add(diText, X + Fragment.X, Y + Fragment.Y, Fragment.Width, Fragment.Height, Text);
    Entry^.Color := Fill;
    Entry^.Index := Builder.List.AddText(Run);
  end;
  AddEmphasisMarks(Builder, Text, Fragment, X, Y, Run.Font);
  AddDecorationLines(Builder, Text, Fragment, X, Y, Run.Font);
end;

function HasCurrentColorShadow(const Filters: TFilterOperations; Before: Integer): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to Before - 1 do
    if (Filters[Index].Kind = foDropShadow) and Filters[Index].CurrentColor then
      Exit(True);
end;

{ The url() filters' graphs for the box; a reference to no filter
  element drops the whole list (Filter Effects 1, 13.1). }
procedure ResolveFilterReferences(Box: TLayoutBox; var Filters: TFilterOperations);
var
  Index: Integer;
  Graph: TFilterGraph;
begin
  for Index := 0 to High(Filters) do
  begin
    if Filters[Index].Kind <> foReference then
      Continue;
    if ContainsForeignFrame(Box) or not FilterGraphFor(Box, Filters[Index].Reference, Graph) then
    begin
      Filters := nil;
      Exit;
    end;
    { An earlier currentcolor drop-shadow taints the source graphic. }
    Graph.SourceTainted := HasCurrentColorShadow(Filters, Index);
    Filters[Index].Graph := Graph;
    Filters[Index].Amount := Max(0, Max(Max(-Graph.X, -Graph.Y),
      Max(Graph.X + Graph.Width - Box.Width, Graph.Y + Graph.Height - Box.Height)));
  end;
end;

procedure ResolveBoxEdgesForPaint(Box: TLayoutBox);
begin
  ResolveBoxEdges(Box, 0);
end;

procedure PaintInlineBoxFragment(var Builder: TBuilder; const Fragment: TLineFragment; X, Y: Single);
var
  Box: TLayoutBox;
  Saved: TBoxEdges;
  SavedWidth, SavedHeight: Single;
  Radii: TCornerRadii;
  HasRadii: Boolean;
begin
  Box := TLayoutBox(Fragment.Box);
  if not IsVisible(Box) or Builder.TextMask then
    Exit;
  { Paint as a box of the fragment's size, without the edges that are on
    other lines. }
  ResolveBoxEdgesForPaint(Box);
  Saved := Box.Border;
  SavedWidth := Box.Width;
  SavedHeight := Box.Height;
  if not Fragment.HasStart then
    Box.Border[sideLeft] := 0;
  if not Fragment.HasEnd then
    Box.Border[sideRight] := 0;
  Box.Width := Fragment.Width;
  Box.Height := Fragment.Height;
  Builder.List.Add(diHitArea, X + Fragment.X, Y + Fragment.Y, Fragment.Width, Fragment.Height, Box);
  HasRadii := BorderRadii(Box, Radii);
  PaintShadows(Builder, Box, X + Fragment.X, Y + Fragment.Y, False, Radii, HasRadii);
  PaintBackgroundLayers(Builder, Box, Box.Style, X + Fragment.X, Y + Fragment.Y, Fragment.Width, Fragment.Height,
    Radii, HasRadii);
  PaintBorders(Builder, Box, X + Fragment.X, Y + Fragment.Y, Radii, HasRadii);
  Box.Border := Saved;
  Box.Width := SavedWidth;
  Box.Height := SavedHeight;
end;

{ The ellipses of text-overflow and line clamping, in the container's
  font and colour. }
procedure PaintEllipses(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Index: Integer;
  Run: TTextRun;
  Entry: PDisplayItem;
  Ellipsis: TLineEllipsis;
begin
  if not IsVisible(Box) then
    Exit;
  for Index := 0 to Box.Inline.EllipsisCount - 1 do
  begin
    Ellipsis := Box.Inline.Ellipses[Index];
    Run := Default(TTextRun);
    Run.Font := TextFontOf(Box.Style);
    Run.Literal := Builder.List.AddString(EllipsisText);
    Run.Baseline := Y + Ellipsis.Baseline;
    Entry := Builder.List.Add(diText, X + Ellipsis.X, Y + Ellipsis.Baseline - Run.Font.Ascent,
      Run.Font.MeasureText(EllipsisText, 1, Length(EllipsisText)), Run.Font.Ascent + Run.Font.Descent, Box);
    Entry^.Color := ToColor(Box.Style.Color);
    Entry^.Index := Builder.List.AddText(Run);
  end;
end;

{ A positioned (relative, sticky) or stacking inline box: painted as a
  layer with its fragments. }
function IsInlineLayer(Box: TLayoutBox): Boolean;
begin
  Result := (Box.Kind = bkInline) and IsLayer(Box);
end;

{ The positioned (or stacking) inline box that Box is in, itself
  included, below Container; nil when none: its fragments paint with
  that layer, moved by its relative offset, not in the normal flow. }
function InlineLayerOf(Box, Container: TLayoutBox): TLayoutBox;
begin
  Result := nil;
  while (Box <> nil) and (Box <> Container) do
  begin
    if (Result = nil) and IsInlineLayer(Box) then
      Result := Box;
    Box := Box.Parent;
  end;
end;

{ The block whose line fragments hold an inline box's. }
function InlineContainerOf(Box: TLayoutBox): TLayoutBox;
begin
  Result := Box.Parent;
  while (Result <> nil) and (Result.Kind = bkInline) do
    Result := Result.Parent;
end;

{ Box's line fragments: those in the normal flow (Layer nil) or those of
  the inline layer Layer. }
procedure PaintFragments(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; Layer: TLayoutBox = nil);
var
  Index: Integer;
  Fragment: PLineFragment;
  Child, SavedContainer: TLayoutBox;
  SavedX, SavedY: Single;
begin
  if Box.Inline = nil then
    Exit;
  SavedContainer := Builder.InlineContainer;
  SavedX := Builder.InlineX;
  SavedY := Builder.InlineY;
  Builder.InlineContainer := Box;
  Builder.InlineX := X;
  Builder.InlineY := Y;
  if Box.Inline.EllipsisCount > 0 then
    PaintEllipses(Builder, Box, X, Y);
  for Index := 0 to Box.Inline.FragmentCount - 1 do
  begin
    Fragment := @Box.Inline.Fragments[Index];
    if Fragment^.Clipped then
      Continue;
    if InlineLayerOf(TLayoutBox(Fragment^.Box), Box) <> Layer then
      Continue;
    case Fragment^.Kind of
      fkText:
        PaintText(Builder, Fragment^, X, Y);
      fkInlineBox:
        PaintInlineBoxFragment(Builder, Fragment^, X, Y);
      fkAtomic:
        begin
          Child := TLayoutBox(Fragment^.Box);
          if not IsLayer(Child) and not Builder.TextMask then
            PaintLayer(Builder, Child, X + Child.X + Child.RelativeX, Y + Child.Y + Child.RelativeY);
        end;
    end;
  end;
  Builder.InlineContainer := SavedContainer;
  Builder.InlineX := SavedX;
  Builder.InlineY := SavedY;
end;

{ ---- normal flow ---- }

{ Where a box's overflow clip starts below its border box's top: its
  top border, but a fieldset's legend is not clipped (the whole top). }
function OverflowClipTop(Box: TLayoutBox): Single;
begin
  if RenderedLegendOf(Box) <> nil then
    Result := 0
  else
    Result := Box.Border[sideTop];
end;

procedure PushOverflowClip(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Entry: PDisplayItem;
  Radii: TCornerRadii;
begin
  Entry := Builder.List.Add(diPushClip, X + Box.Border[sideLeft], Y + OverflowClipTop(Box),
    Box.Width - Box.Border[sideLeft] - Box.Border[sideRight], Box.Height - OverflowClipTop(Box) -
    Box.Border[sideBottom], Box);
  if BorderRadii(Box, Radii) then
    Entry^.Index := Builder.List.AddRadii(InsetRadii(Radii, Box.Border[sideTop], Box.Border[sideRight],
      Box.Border[sideBottom], Box.Border[sideLeft]));
end;

function ScrollShiftX(Box: TLayoutBox): Single; inline;
begin
  if (bfScrollContainer in Box.Flags) and (Box.Kind <> bkViewport) then
    Result := -Box.ScrollX
  else
    Result := 0;
end;

function ScrollShiftY(Box: TLayoutBox): Single; inline;
begin
  if (bfScrollContainer in Box.Flags) and (Box.Kind <> bkViewport) then
    Result := -Box.ScrollY
  else
    Result := 0;
end;

{ One collapsed edge as a rectangle (two for double), in its owner's
  color for its side; dashed, dotted and the 3D styles as a border of
  one side filling the rectangle (inset drawn as ridge and outset as
  groove, CSS 2.2 17.6.2.1). }
procedure AddCollapsedEdge(var Builder: TBuilder; Table: TLayoutBox; constref Edge: TCollapsedEdge;
  Left, Top, Width, Height: Single; Horizontal: Boolean);
const
  ColorIds: array[TBoxSide] of TCssPropertyId = (cpBorderTopColor, cpBorderRightColor, cpBorderBottomColor,
    cpBorderLeftColor);
var
  Entry: PDisplayItem;
  Color: TColor;
  Third: Single;
  Sides: TBorderSides;
  SideIndex: Integer;
begin
  if (Edge.Owner = nil) or (Edge.Width <= 0) or KeywordIn(Edge.Style, [kwNone, kwHidden]) or (Width <= 0) or
    (Height <= 0) then
    Exit;
  Color := StyleColor(Edge.Owner, ColorIds[Edge.Side]);
  if AlphaOf(Color) = 0 then
    Exit;
  if (Edge.Style = kwDouble) and (Edge.Width >= 3) then
  begin
    Third := Floor(Edge.Width / 3 + 0.5);
    if Horizontal then
    begin
      Entry := Builder.List.Add(diRectangle, Left, Top, Width, Third, Table);
      Entry^.Color := Color;
      Entry := Builder.List.Add(diRectangle, Left, Top + Height - Third, Width, Third, Table);
    end
    else
    begin
      Entry := Builder.List.Add(diRectangle, Left, Top, Third, Height, Table);
      Entry^.Color := Color;
      Entry := Builder.List.Add(diRectangle, Left + Width - Third, Top, Third, Height, Table);
    end;
    Entry^.Color := Color;
    Exit;
  end;
  if KeywordIn(Edge.Style, [kwDashed, kwDotted, kwGroove, kwRidge, kwInset, kwOutset]) then
  begin
    Sides := Default(TBorderSides);
    Sides.Radii := -1;
    SideIndex := Ord(Edge.Side);
    if Horizontal and not (Edge.Side in [sideTop, sideBottom]) then
      SideIndex := Ord(sideTop)
    else if not Horizontal and not (Edge.Side in [sideLeft, sideRight]) then
      SideIndex := Ord(sideLeft);
    if Horizontal then
      Sides.Widths[SideIndex] := Height
    else
      Sides.Widths[SideIndex] := Width;
    Sides.Colors[SideIndex] := Color;
    case Edge.Style of
      kwInset: Sides.Styles[SideIndex] := kwRidge;
      kwOutset: Sides.Styles[SideIndex] := kwGroove;
    else
      Sides.Styles[SideIndex] := Edge.Style;
    end;
    Entry := Builder.List.Add(diBorder, Left, Top, Width, Height, Table);
    Entry^.Index := Builder.List.AddBorder(Sides);
    Exit;
  end;
  Entry := Builder.List.Add(diRectangle, Left, Top, Width, Height, Table);
  Entry^.Color := Color;
end;

{ The collapsed borders of a table at (X, Y) over its cells' backgrounds:
  each segment centred on its grid line (the larger half above or left),
  vertical ones first, horizontal ones reaching over the crossings. }
procedure PaintCollapsedBorders(var Builder: TBuilder; Table: TLayoutBox; X, Y: Single);
var
  Borders: TCollapsedBorders;
  Row, Column: Integer;
  Edge: TCollapsedEdge;
  Line, Start, Stop, Before, After: Single;

  function CrossingWidth(LineRow, LineColumn: Integer): Single;
  begin
    Result := 0;
    if LineRow > 0 then
      Result := Max(Result, Borders.VerticalAt(LineRow - 1, LineColumn).Width);
    if LineRow < Borders.RowCount then
      Result := Max(Result, Borders.VerticalAt(LineRow, LineColumn).Width);
  end;

begin
  if not IsVisible(Table) or not (Table is TTableBox) then
    Exit;
  Borders := TCollapsedBorders(TTableBox(Table).CollapsedEdges);
  if (Borders = nil) or (Length(Borders.RowLines) <> Borders.RowCount + 1) or
    (Length(Borders.ColumnLines) <> Borders.ColumnCount + 1) then
    Exit;
  for Row := 0 to Borders.RowCount - 1 do
    for Column := 0 to Borders.ColumnCount do
    begin
      Edge := Borders.VerticalAt(Row, Column);
      Line := X + Borders.ColumnLines[Column];
      Start := Y + Borders.RowLines[Row];
      Stop := Y + Borders.RowLines[Row + 1];
      AddCollapsedEdge(Builder, Table, Edge, Line - LeadingHalf(Edge.Width), Start, Edge.Width, Stop - Start, False);
    end;
  for Row := 0 to Borders.RowCount do
    for Column := 0 to Borders.ColumnCount - 1 do
    begin
      Edge := Borders.HorizontalAt(Row, Column);
      Line := Y + Borders.RowLines[Row];
      Before := CrossingWidth(Row, Column);
      After := CrossingWidth(Row, Column + 1);
      Start := X + Borders.ColumnLines[Column] - LeadingHalf(Before);
      Stop := X + Borders.ColumnLines[Column + 1] + TrailingHalf(After);
      AddCollapsedEdge(Builder, Table, Edge, Start, Line - LeadingHalf(Edge.Width), Stop - Start, Edge.Width, True);
    end;
end;

{ ---- copying what did not change ---- }

{ The box's range of Kind, or -1. }
function FindRange(Box: TLayoutBox; Kind: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Box.PaintRanges) do
    if Box.PaintRanges[Index].Kind = Kind then
      Exit(Index);
  Result := -1;
end;

{ Neither the box nor anything below it changed since Epoch, nor did a
  box above it change what its whole subtree draws. }
function UnchangedSince(Box: TLayoutBox; Epoch: LongWord): Boolean;
var
  Above: TLayoutBox;
begin
  if Box.PaintStamp >= Epoch then
    Exit(False);
  Above := Box;
  while Above <> nil do
  begin
    if Above.SubtreePaintStamp >= Epoch then
      Exit(False);
    Above := Above.Parent;
  end;
  Result := True;
end;

procedure LogRange(var Builder: TBuilder; Box: TLayoutBox; RangeIndex: Integer);
var
  History: TBuildHistory;
begin
  History := Builder.History;
  if History.LogCount >= Length(History.Log) then
    SetLength(History.Log, History.LogCount * 2 + 256);
  History.Log[History.LogCount].Box := Box;
  History.Log[History.LogCount].RangeIndex := RangeIndex;
  History.Log[History.LogCount].First := Box.PaintRanges[RangeIndex].First;
  Box.PaintRanges[RangeIndex].LogIndex := History.LogCount;
  Inc(History.LogCount);
end;

{ The items Box made for Kind at X, Y in the last build, copied when
  nothing changed since; True then. }
function CopyRange(var Builder: TBuilder; Box: TLayoutBox; Kind: Byte; X, Y: Single): Boolean;
var
  History: TBuildHistory;
  RangeIndex, Delta, OldFirst, OldCount, LogIndex, Inner: Integer;
  Range: ^TBoxPaintRange;
  Entry: ^TRangeLogEntry;
  InnerRange: ^TBoxPaintRange;
begin
  Result := False;
  History := Builder.History;
  if (History = nil) or not History.Valid or Builder.TextMask then
    Exit;
  RangeIndex := FindRange(Box, Kind);
  if RangeIndex < 0 then
    Exit;
  Range := @Box.PaintRanges[RangeIndex];
  if (Range^.Epoch <> History.PreviousEpoch) or (Range^.X <> X) or (Range^.Y <> Y) or
     (Range^.Width <> Box.Width) or (Range^.Height <> Box.Height) or
     not UnchangedSince(Box, History.PreviousEpoch) then
    Exit;
  OldFirst := Range^.First;
  OldCount := Range^.Count;
  LogIndex := Range^.LogIndex;
  Delta := Builder.List.Count - OldFirst;
  Builder.List.AppendRange(History.Previous, OldFirst, OldCount);
  Inc(History.CopiedItems, OldCount);
  { The ranges inside it ended just before it, after it began. }
  if LogIndex >= 0 then
  begin
    Inner := LogIndex;
    while (Inner > 0) and (History.PreviousLog[Inner - 1].First >= OldFirst) do
      Dec(Inner);
    while Inner < LogIndex do
    begin
      Entry := @History.PreviousLog[Inner];
      InnerRange := @Entry^.Box.PaintRanges[Entry^.RangeIndex];
      InnerRange^.First := InnerRange^.First + Delta;
      InnerRange^.Epoch := Builder.Epoch;
      LogRange(Builder, Entry^.Box, Entry^.RangeIndex);
      Inc(Inner);
    end;
  end;
  Range := @Box.PaintRanges[RangeIndex];
  Range^.First := OldFirst + Delta;
  Range^.Epoch := Builder.Epoch;
  if OldCount > 0 then
    LogRange(Builder, Box, RangeIndex)
  else
    Range^.LogIndex := -1;
  Result := True;
end;

{ Box made the items from First for Kind at X, Y: kept for the next
  build. }
procedure KeepRange(var Builder: TBuilder; Box: TLayoutBox; Kind: Byte; X, Y: Single; First: Integer);
var
  RangeIndex: Integer;
  Range: ^TBoxPaintRange;
begin
  if (Builder.History = nil) or Builder.TextMask then
    Exit;
  RangeIndex := FindRange(Box, Kind);
  if RangeIndex < 0 then
  begin
    RangeIndex := Length(Box.PaintRanges);
    SetLength(Box.PaintRanges, RangeIndex + 1);
  end;
  Range := @Box.PaintRanges[RangeIndex];
  Range^.Kind := Kind;
  Range^.Epoch := Builder.Epoch;
  Range^.First := First;
  Range^.Count := Builder.List.Count - First;
  Range^.X := X;
  Range^.Y := Y;
  Range^.Width := Box.Width;
  Range^.Height := Box.Height;
  if Range^.Count > 0 then
    LogRange(Builder, Box, RangeIndex)
  else
    Range^.LogIndex := -1;
end;

{ One in-flow child's items for a phase: its decorations (blocks), its
  clip and what is inside. }
procedure PaintFlowChild(var Builder: TBuilder; Child: TLayoutBox; ChildX, ChildY: Single; Phase: TPhase);
var
  Clips: Boolean;
  First: Integer;
begin
  if CopyRange(Builder, Child, Ord(Phase), ChildX, ChildY) then
    Exit;
  First := Builder.List.Count;
  if Phase = phBlocks then
    PaintDecorations(Builder, Child, ChildX, ChildY);
  Clips := bfClipsOverflow in Child.Flags;
  if Clips then
    PushOverflowClip(Builder, Child, ChildX, ChildY);
  WalkFlow(Builder, Child, ChildX, ChildY, Phase);
  if (Phase = phBlocks) and (Child.Kind = bkTable) and (bfCollapsedBorders in Child.Flags) then
    PaintCollapsedBorders(Builder, Child, ChildX, ChildY);
  if Clips then
    Builder.List.Add(diPopClip, 0, 0, 0, 0, Child);
  KeepRange(Builder, Child, Ord(Phase), ChildX, ChildY, First);
end;

procedure WalkFlow(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; Phase: TPhase);
var
  Child: TLayoutBox;
  ChildX, ChildY, InnerX, InnerY: Single;
begin
  InnerX := X + ScrollShiftX(Box);
  InnerY := Y + ScrollShiftY(Box);
  if (Phase = phInline) and (bfChildrenInline in Box.Flags) then
    PaintFragments(Builder, Box, InnerX, InnerY);
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if Child.Kind = bkInline then
    begin
      { Floats and blocks inside inline boxes (a positioned one paints
        its own as a layer). }
      if not IsInlineLayer(Child) then
        WalkFlow(Builder, Child, X, Y, Phase);
      Child := Child.NextSibling;
      Continue;
    end;
    if (Child.Kind = bkText) or IsLayer(Child) or Child.IsAtomicInline then
    begin
      Child := Child.NextSibling;
      Continue;
    end;
    ChildX := InnerX + Child.X + Child.RelativeX;
    ChildY := InnerY + Child.Y + Child.RelativeY;
    if Child.IsFloating then
    begin
      if Phase = phFloats then
        PaintLayer(Builder, Child, ChildX, ChildY);
      Child := Child.NextSibling;
      Continue;
    end;
    PaintFlowChild(Builder, Child, ChildX, ChildY, Phase);
    Child := Child.NextSibling;
  end;
end;

procedure CollectLayers(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; var Clips: TClipChain;
  var Layers: TLayerArray; var Count: Integer);
var
  Child: TLayoutBox;
  ChildX, ChildY, InnerX, InnerY: Single;
  Pushed: Boolean;

  { The clip of a box that clips its overflow, for the layers inside it. }
  procedure PushClipOf(Clipper: TLayoutBox; ClipperX, ClipperY: Single);
  var
    Radii: TCornerRadii;
  begin
    SetLength(Clips, Length(Clips) + 1);
    Clips[High(Clips)].X := ClipperX + Clipper.Border[sideLeft];
    Clips[High(Clips)].Y := ClipperY + OverflowClipTop(Clipper);
    Clips[High(Clips)].Width := Clipper.Width - Clipper.Border[sideLeft] - Clipper.Border[sideRight];
    Clips[High(Clips)].Height := Clipper.Height - OverflowClipTop(Clipper) - Clipper.Border[sideBottom];
    Clips[High(Clips)].Radii := -1;
    if BorderRadii(Clipper, Radii) then
      Clips[High(Clips)].Radii := Builder.List.AddRadii(InsetRadii(Radii, Clipper.Border[sideTop],
        Clipper.Border[sideRight], Clipper.Border[sideBottom], Clipper.Border[sideLeft]));
  end;

begin
  InnerX := X + ScrollShiftX(Box);
  InnerY := Y + ScrollShiftY(Box);
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if (Child.Kind = bkInline) and not IsInlineLayer(Child) then
    begin
      CollectLayers(Builder, Child, InnerX, InnerY, Clips, Layers, Count);
      Child := Child.NextSibling;
      Continue;
    end;
    if Child.Kind = bkText then
    begin
      Child := Child.NextSibling;
      Continue;
    end;
    ChildX := InnerX + Child.X + Child.RelativeX;
    ChildY := InnerY + Child.Y + Child.RelativeY;
    if Child.Kind = bkInline then
    begin
      { An inline layer is placed by its container's origin moved by
        its relative offset; its fragments carry their own positions. }
      ChildX := InnerX + Child.RelativeX;
      ChildY := InnerY + Child.RelativeY;
    end;
    if IsLayer(Child) then
    begin
      if Count >= Length(Layers) then
        SetLength(Layers, Count * 2 + 4);
      Layers[Count].Box := Child;
      Layers[Count].X := ChildX;
      Layers[Count].Y := ChildY;
      Layers[Count].Flattened := not MakesStackingContext(Child);
      if Layers[Count].Flattened then
        Layers[Count].Z := 0
      else
        Layers[Count].Z := ZIndexOf(Child.Style);
      Layers[Count].Order := Count;
      { Absolutely positioned boxes escape the clips of boxes between them
        and their containing block only approximately: all clips apply. }
      Layers[Count].Clips := Copy(Clips);
      Inc(Count);
      { CSS 2 Appendix E: the positioned descendants of a positioned box
        with z-index auto take part in the enclosing stacking context
        (a z-index: 100 menu inside position: relative goes above a later
        z-index: 1 sibling). }
      if Layers[Count - 1].Flattened then
      begin
        Pushed := bfClipsOverflow in Child.Flags;
        if Pushed then
          PushClipOf(Child, ChildX, ChildY);
        CollectLayers(Builder, Child, ChildX, ChildY, Clips, Layers, Count);
        if Pushed then
          SetLength(Clips, Length(Clips) - 1);
      end;
    end
    else if not Child.IsFloating and not Child.IsAtomicInline then
    begin
      Pushed := bfClipsOverflow in Child.Flags;
      if Pushed then
        PushClipOf(Child, ChildX, ChildY);
      CollectLayers(Builder, Child, ChildX, ChildY, Clips, Layers, Count);
      if Pushed then
        SetLength(Clips, Length(Clips) - 1);
    end
    else
    begin
      { Floats and atomic inlines paint their own positioned children. }
    end;
    Child := Child.NextSibling;
  end;
end;

procedure SortLayers(var Layers: TLayerArray; Count: Integer);
var
  Index, Other: Integer;
  Item: TLayer;
begin
  for Index := 1 to Count - 1 do
  begin
    Item := Layers[Index];
    Other := Index - 1;
    while (Other >= 0) and ((Layers[Other].Z > Item.Z) or
      ((Layers[Other].Z = Item.Z) and (Layers[Other].Order > Item.Order))) do
    begin
      Layers[Other + 1] := Layers[Other];
      Dec(Other);
    end;
    Layers[Other + 1] := Item;
  end;
end;

{ Where a box's border box is drawn (scroll offsets of the scroll
  containers it is in applied, sticky offsets not). }
procedure DrawnOrigin(Box: TLayoutBox; out X, Y: Single);
var
  Parent: TLayoutBox;
begin
  X := 0;
  Y := 0;
  while (Box <> nil) and (Box.Kind <> bkViewport) do
  begin
    X := X + Box.X + Box.RelativeX;
    Y := Y + Box.Y + Box.RelativeY;
    Parent := Box.Parent;
    if (Parent <> nil) and (Parent.Kind <> bkInline) then
    begin
      X := X + ScrollShiftX(Parent);
      Y := Y + ScrollShiftY(Parent);
    end;
    while (Parent <> nil) and (Parent.Kind = bkInline) do
      Parent := Parent.Parent;
    Box := Parent;
  end;
end;

function NearestScrollContainer(Box: TLayoutBox): TLayoutBox;
begin
  Result := Box.Parent;
  while (Result <> nil) and not (bfScrollContainer in Result.Flags) do
    Result := Result.Parent;
end;

{ A sticky box's run: the limits from its containing block (the nearest
  block ancestor's content box, all of its scrollable overflow when it
  scrolls) less its margins, and its insets (percentages of the
  scrollport). Box is drawn at (X, Y). }
function StickyRunOf(Box: TLayoutBox; X, Y, PortWidth, PortHeight: Single): TStickyRun;
var
  Block: TLayoutBox;
  InnerX, InnerY, Left, Top, Width, Height: Single;
begin
  Result := Default(TStickyRun);
  Block := Box.Parent;
  while (Block <> nil) and (Block.Kind = bkInline) do
    Block := Block.Parent;
  { The block's children are placed from (InnerX, InnerY). }
  InnerX := X - Box.X - Box.RelativeX;
  InnerY := Y - Box.Y - Box.RelativeY;
  { An anonymous block (around inline content beside blocks) is not the
    containing block, as in browsers: its parent is. }
  while (Block <> nil) and (bfAnonymous in Block.Flags) and (Block.Kind = bkBlock) and (Block.Parent <> nil) do
  begin
    InnerX := InnerX - Block.X - Block.RelativeX;
    InnerY := InnerY - Block.Y - Block.RelativeY;
    Block := Block.Parent;
    while (Block <> nil) and (Block.Kind = bkInline) do
      Block := Block.Parent;
  end;
  if (Block = nil) or (Block.Kind = bkViewport) then
  begin
    Left := InnerX;
    Top := InnerY;
    Width := PortWidth;
    Height := PortHeight;
    if Block <> nil then
    begin
      Width := Max(Block.Width, Block.ScrollWidth);
      Height := Max(Block.Height, Block.ScrollHeight);
    end;
  end
  else
  begin
    { A scroll container's content box scrolls with its children. }
    Left :=InnerX + Block.Border[sideLeft] + Block.Padding[sideLeft];
    Top := InnerY + Block.Border[sideTop] + Block.Padding[sideTop];
    Width := Block.Width - HorizontalBorderPadding(Block);
    Height := Block.Height - VerticalBorderPadding(Block);
    if bfScrollContainer in Block.Flags then
    begin
      Width := Max(Width, Block.ScrollWidth - Block.Padding[sideLeft] - Block.Padding[sideRight]);
      Height := Max(Height, Block.ScrollHeight - Block.Padding[sideTop] - Block.Padding[sideBottom]);
    end;
  end;
  Result.LimitLeft := Left + Box.Margin[sideLeft];
  Result.LimitTop := Top + Box.Margin[sideTop];
  Result.LimitRight := Left + Width - Box.Margin[sideRight];
  Result.LimitBottom := Top + Height - Box.Margin[sideBottom];
  Result.HasLeft := TryLength(Box.Style, cpLeft, PortWidth, Result.InsetLeft);
  Result.HasTop := TryLength(Box.Style, cpTop, PortHeight, Result.InsetTop);
  Result.HasRight := TryLength(Box.Style, cpRight, PortWidth, Result.InsetRight);
  Result.HasBottom := TryLength(Box.Style, cpBottom, PortHeight, Result.InsetBottom);
end;

{ Paints a sticky layer: under the viewport inside a push/pop whose
  offset painting works out; inside an inner scroll container (whose
  scroll offset is known now) at its offset already. }
{ The rectangle around an inline box's fragments, relative to its
  container's origin. }
procedure InlineBoxBounds(Box: TLayoutBox; out Left, Top, Width, Height: Single);
var
  Container: TLayoutBox;
  Index: Integer;
  Fragment: PLineFragment;
  Right, Bottom: Single;
begin
  Left := 0;
  Top := 0;
  Right := 0;
  Bottom := 0;
  Container := InlineContainerOf(Box);
  if (Container <> nil) and (Container.Inline <> nil) then
    for Index := 0 to Container.Inline.FragmentCount - 1 do
    begin
      Fragment := @Container.Inline.Fragments[Index];
      if (Fragment^.Kind <> fkInlineBox) or (Fragment^.Box <> Box) then
        Continue;
      if Right <= Left then
      begin
        Left := Fragment^.X;
        Top := Fragment^.Y;
        Right := Fragment^.X + Fragment^.Width;
        Bottom := Fragment^.Y + Fragment^.Height;
      end
      else
      begin
        Left := Min(Left, Fragment^.X);
        Top := Min(Top, Fragment^.Y);
        Right := Max(Right, Fragment^.X + Fragment^.Width);
        Bottom := Max(Bottom, Fragment^.Y + Fragment^.Height);
      end;
    end;
  Width := Right - Left;
  Height := Bottom - Top;
end;

{ A sticky box's layer; a sticky inline box sticks by the rectangle
  around its fragments (X, Y is then its container's origin). }
procedure PaintStickyLayer(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Container: TLayoutBox;
  Run: TStickyRun;
  Entry: PDisplayItem;
  PortX, PortY, PortWidth, PortHeight, OffsetX, OffsetY: Single;
  Left, Top, Width, Height: Single;
begin
  Left := 0;
  Top := 0;
  Width := Box.Width;
  Height := Box.Height;
  if Box.Kind = bkInline then
    InlineBoxBounds(Box, Left, Top, Width, Height);
  Container := NearestScrollContainer(Box);
  if (Container = nil) or (Container.Kind = bkViewport) then
  begin
    Run := StickyRunOf(Box, X, Y, Builder.ViewportWidth, Builder.ViewportHeight);
    Entry := Builder.List.Add(diPushSticky, X + Left, Y + Top, Width, Height, Box);
    Entry^.Index := Builder.List.AddSticky(Run);
    PaintLayer(Builder, Box, X, Y);
    Builder.List.Add(diPopSticky, 0, 0, 0, 0, Box);
    Exit;
  end;
  DrawnOrigin(Container, PortX, PortY);
  PortX := PortX + Container.Border[sideLeft];
  PortY := PortY + Container.Border[sideTop];
  PortWidth := Container.Width - Container.Border[sideLeft] - Container.Border[sideRight];
  PortHeight := Container.Height - Container.Border[sideTop] - Container.Border[sideBottom];
  Run := StickyRunOf(Box, X, Y, PortWidth, PortHeight);
  StickyOffset(Run, X + Left, Y + Top, Width, Height, PortX, PortY, PortWidth, PortHeight, OffsetX, OffsetY);
  PaintLayer(Builder, Box, X + OffsetX, Y + OffsetY);
end;

procedure PaintLayerWithClips(var Builder: TBuilder; const Layer: TLayer);
var
  Index: Integer;
  Entry: PDisplayItem;
begin
  for Index := 0 to High(Layer.Clips) do
  begin
    Entry := Builder.List.Add(diPushClip, Layer.Clips[Index].X, Layer.Clips[Index].Y, Layer.Clips[Index].Width,
      Layer.Clips[Index].Height, Layer.Box);
    Entry^.Index := Layer.Clips[Index].Radii;
  end;
  if bfFixed in Layer.Box.Flags then
    Builder.List.Add(diPushFixed, 0, 0, 0, 0, Layer.Box);
  if bfSticky in Layer.Box.Flags then
    PaintStickyLayer(Builder, Layer.Box, Layer.X, Layer.Y)
  else
    PaintLayer(Builder, Layer.Box, Layer.X, Layer.Y, not Layer.Flattened);
  if bfFixed in Layer.Box.Flags then
    Builder.List.Add(diPopFixed, 0, 0, 0, 0, Layer.Box);
  for Index := 0 to High(Layer.Clips) do
    Builder.List.Add(diPopClip, 0, 0, 0, 0, Layer.Box);
end;

{ A mask layer's painting area (its mask-clip box) in document
  coordinates; False for no-clip. }
function MaskLayerClip(Box: TLayoutBox; X, Y: Single; Clip: TCssKeyword; out ClipX, ClipY, ClipWidth,
  ClipHeight: Single): Boolean;
begin
  Result := Clip <> kwNoClip;
  ClipX := X;
  ClipY := Y;
  ClipWidth := Box.Width;
  ClipHeight := Box.Height;
  if KeywordIn(Clip, [kwPaddingBox, kwContentBox]) then
  begin
    ClipX := ClipX + Box.Border[sideLeft];
    ClipY := ClipY + Box.Border[sideTop];
    ClipWidth := ClipWidth - Box.Border[sideLeft] - Box.Border[sideRight];
    ClipHeight := ClipHeight - Box.Border[sideTop] - Box.Border[sideBottom];
    if Clip = kwContentBox then
    begin
      ClipX := ClipX + Box.Padding[sideLeft];
      ClipY := ClipY + Box.Padding[sideTop];
      ClipWidth := ClipWidth - Box.Padding[sideLeft] - Box.Padding[sideRight];
      ClipHeight := ClipHeight - Box.Padding[sideTop] - Box.Padding[sideBottom];
    end;
  end;
end;

{ The widest of the layers' mask-clip boxes (border, padding, content
  box in that order), or no-clip when a layer has it. }
function WidestMaskClip(Style: TCssComputedStyle; Count: Integer): TCssKeyword;
var
  Layer: Integer;
  Clip: TCssKeyword;
begin
  Result := kwContentBox;
  for Layer := 0 to Count - 1 do
  begin
    Clip := LayerKeyword(Style, cpMaskClip, Layer, kwBorderBox);
    if (Clip = kwNoClip) or ((Clip = kwBorderBox) and (Result <> kwNoClip)) or
      ((Clip = kwPaddingBox) and (Result = kwContentBox)) then
      Result := Clip;
  end;
end;

function MaskCompositeOf(Keyword: TCssKeyword): TMaskComposite;
begin
  case Keyword of
    kwSubtract: Result := mcSubtract;
    kwIntersect: Result := mcIntersect;
    kwExclude: Result := mcExclude;
  else
    Result := mcAdd;
  end;
end;

{ The start of a masked box: the mask's clip (the widest of the layers'
  mask-clip boxes; no-clip: none), the mask group and its layers, each
  in its own mask-clip box and, above the bottom one, composited with
  the ones below as mask-composite says (an image not loaded yet, or
  not decodable, masks everything out as the spec says); the content
  follows. False when there is no mask. }
function BeginMask(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; out Clipped: Boolean): Boolean;
var
  Style: TCssComputedStyle;
  Images: PCssComputedValue;
  Count, Layer: Integer;
  Item: TCssValue;
  Clip, LayerClip: TCssKeyword;
  Composite: TMaskComposite;
  ClipX, ClipY, ClipWidth, ClipHeight, LayerX, LayerY, LayerWidth, LayerHeight: Single;
  Entry: PDisplayItem;
  OwnClip: Boolean;
begin
  Clipped := False;
  Style := Box.Style;
  Result := HasMaskImage(Style);
  if not Result then
    Exit;
  Images := Style.Value(cpMaskImage);
  if Images^.Data.Kind = vkList then
    Count := Images^.Data.Count
  else
    Count := 1;
  Clip := WidestMaskClip(Style, Count);
  if MaskLayerClip(Box, X, Y, Clip, ClipX, ClipY, ClipWidth, ClipHeight) then
  begin
    Builder.List.Add(diPushClip, ClipX, ClipY, ClipWidth, ClipHeight, Box);
    Clipped := True;
  end;
  Entry := Builder.List.Add(diPushMask, ClipX, ClipY, ClipWidth, ClipHeight, Box);
  Entry^.Value := 1;
  for Layer := Count - 1 downto 0 do
  begin
    Item := LayerItem(Images, Layer);
    LayerClip := LayerKeyword(Style, cpMaskClip, Layer, kwBorderBox);
    Composite := mcAdd;
    if Layer < Count - 1 then
      Composite := MaskCompositeOf(LayerKeyword(Style, cpMaskComposite, Layer, kwAdd));
    if ((Item = nil) or (Item.Kind = vkKeyword)) and (Composite <> mcIntersect) then
      Continue;
    OwnClip := (LayerClip <> Clip) and MaskLayerClip(Box, X, Y, LayerClip, LayerX, LayerY, LayerWidth, LayerHeight);
    if OwnClip then
      Builder.List.Add(diPushClip, LayerX, LayerY, LayerWidth, LayerHeight, Box);
    if Composite <> mcAdd then
    begin
      Entry := Builder.List.Add(diPushMaskLayer, ClipX, ClipY, ClipWidth, ClipHeight, Box);
      Entry^.Value := 1;
      Entry^.Index := Ord(Composite);
    end;
    if (Item <> nil) and (Item.Kind <> vkKeyword) then
      PaintImageLayer(Builder, Box, Style, MaskLayerIds, Layer, Item, X, Y, Box.Width, Box.Height, ClipX, ClipY,
        ClipWidth, ClipHeight);
    if Composite <> mcAdd then
      Builder.List.Add(diPopMaskLayer, 0, 0, 0, 0, Box);
    if OwnClip then
      Builder.List.Add(diPopClip, 0, 0, 0, 0, Box);
  end;
  Builder.List.Add(diMaskContent, ClipX, ClipY, 0, 0, nil);
end;

procedure EndMask(var Builder: TBuilder; Box: TLayoutBox; Clipped: Boolean);
begin
  Builder.List.Add(diPopMask, 0, 0, 0, 0, Box);
  if Clipped then
    Builder.List.Add(diPopClip, 0, 0, 0, 0, Box);
end;

{ A transform group's bounds: what its items draw (a nested group by its
  transformed bounds). }
procedure SetTransformBounds(List: TDisplayList; PushIndex: Integer);
var
  Index, Depth: Integer;
  Item: PDisplayItem;
  Left, Top, Right, Bottom: Single;
  Matrix: TCssMatrix2D;
  Corner: Integer;
  CornerX, CornerY, PointX, PointY: Double;

  procedure Include(X1, Y1, X2, Y2: Single);
  begin
    Left := Min(Left, X1);
    Top := Min(Top, Y1);
    Right := Max(Right, X2);
    Bottom := Max(Bottom, Y2);
  end;

begin
  Left := Infinity;
  Top := Infinity;
  Right := -Infinity;
  Bottom := -Infinity;
  Depth := 0;
  for Index := PushIndex + 1 to List.Count - 1 do
  begin
    Item := @List.Items[Index];
    case Item^.Kind of
      diPushTransform:
        begin
          if Depth = 0 then
          begin
            Matrix := List.Transforms[Item^.Index];
            for Corner := 0 to 3 do
            begin
              CornerX := Item^.X + (Corner mod 2) * Item^.Width;
              CornerY := Item^.Y + (Corner div 2) * Item^.Height;
              PointX := Matrix.A * CornerX + Matrix.C * CornerY + Matrix.E;
              PointY := Matrix.B * CornerX + Matrix.D * CornerY + Matrix.F;
              Include(PointX, PointY, PointX, PointY);
            end;
          end;
          Inc(Depth);
        end;
      diPopTransform:
        Dec(Depth);
      diPopClip, diPopOpacity, diPopFixed, diPopSticky, diPopMask, diMaskContent, diPushFixed, diPushSticky,
      diPushMaskLayer, diPopMaskLayer, diPopFilter:
        ;
    else
      if (Depth = 0) and (Item^.Width > 0) and (Item^.Height > 0) then
        Include(Item^.X, Item^.Y, Item^.X + Item^.Width, Item^.Y + Item^.Height);
    end;
  end;
  Item := @List.Items[PushIndex];
  if Left > Right then
  begin
    Item^.Width := 0;
    Item^.Height := 0;
    Exit;
  end;
  Item^.X := Left;
  Item^.Y := Top;
  Item^.Width := Right - Left;
  Item^.Height := Bottom - Top;
end;

{ A positioned inline box's fragments (its own, its text's, those of
  inline boxes in it that are not layers) and its atomic inlines, from
  its container's lines; X, Y is the container's origin moved by the
  box's relative offset. }
procedure PaintInlineLayerFragments(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single);
var
  Container: TLayoutBox;
begin
  Container := InlineContainerOf(Box);
  if (Container = nil) or (Container.Inline = nil) then
    Exit;
  PaintFragments(Builder, Container, X, Y, Box);
end;

procedure PaintLayerItems(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; WithDescendantLayers: Boolean);
var
  TransformIndex: Integer;
  Transformed: Boolean;
  Masked, MaskClipped: Boolean;
  Layers: TLayerArray;
  Count, Index: Integer;
  Clips: TClipChain;
  Opacity: Single;
  Entry: PDisplayItem;
  ClipsOverflow: Boolean;
  Filters: TFilterOperations;
begin
  Opacity := 1;
  if Box.Style <> nil then
    Opacity := Box.Style.Value(cpOpacity)^.Number;
  if (Opacity <= 0) and (Box.Kind <> bkViewport) then
    Exit;
  Transformed := (Box.Kind <> bkViewport) and not (Box.Kind in [bkInline, bkText, bkLineBreak]) and
    not Box.IsRubyPart and HasPaintTransform(Box.Style);
  TransformIndex := -1;
  if Transformed then
  begin
    TransformIndex := Builder.List.Count;
    Entry := Builder.List.Add(diPushTransform, X, Y, Box.Width, Box.Height, Box);
    Entry^.Index := Builder.List.AddTransform(BoxTransformMatrix(Box.Style, X, Y, Box.Width, Box.Height));
  end;
  if Opacity < 1 then
  begin
    Entry := Builder.List.Add(diPushOpacity, X, Y, Box.Width, Box.Height, Box);
    Entry^.Value := Opacity;
  end;
  Masked := (Box.Kind <> bkViewport) and BeginMask(Builder, Box, X, Y, MaskClipped);
  Filters := nil;
  if (Box.Kind <> bkViewport) and (Box.Style <> nil) then
    Filters := FilterOperationsOf(Box.Style);
  ResolveFilterReferences(Box, Filters);
  if Filters <> nil then
  begin
    Entry := Builder.List.Add(diPushFilter, X, Y, Box.Width, Box.Height, Box);
    Entry^.Value := 1;
    Entry^.Index := Builder.List.AddFilter(Filters);
  end;
  if Box.Kind <> bkInline then
    PaintDecorations(Builder, Box, X, Y);
  Layers := nil;
  Count := 0;
  Clips := nil;
  ClipsOverflow := (bfClipsOverflow in Box.Flags) and (Box.Kind <> bkViewport);
  if ClipsOverflow then
  begin
    SetLength(Clips, 1);
    Clips[0].X := X + Box.Border[sideLeft];
    Clips[0].Y := Y + OverflowClipTop(Box);
    Clips[0].Width := Box.Width - Box.Border[sideLeft] - Box.Border[sideRight];
    Clips[0].Height := Box.Height - OverflowClipTop(Box) - Box.Border[sideBottom];
    Clips[0].Radii := -1;
  end;
  if WithDescendantLayers then
    CollectLayers(Builder, Box, X, Y, Clips, Layers, Count);
  SortLayers(Layers, Count);
  { Negative z-index. }
  Index := 0;
  while (Index < Count) and (Layers[Index].Z < 0) do
  begin
    PaintLayerWithClips(Builder, Layers[Index]);
    Inc(Index);
  end;
  if ClipsOverflow then
    PushOverflowClip(Builder, Box, X, Y);
  WalkFlow(Builder, Box, X, Y, phBlocks);
  if (Box.Kind = bkTable) and (bfCollapsedBorders in Box.Flags) then
    PaintCollapsedBorders(Builder, Box, X, Y);
  WalkFlow(Builder, Box, X, Y, phFloats);
  WalkFlow(Builder, Box, X, Y, phInline);
  if Box.Kind = bkInline then
    PaintInlineLayerFragments(Builder, Box, X, Y);
  if ClipsOverflow then
    Builder.List.Add(diPopClip, 0, 0, 0, 0, Box);
  { z-index auto and 0, then positive. }
  while Index < Count do
  begin
    PaintLayerWithClips(Builder, Layers[Index]);
    Inc(Index);
  end;
  if Filters <> nil then
    Builder.List.Add(diPopFilter, 0, 0, 0, 0, Box);
  if Masked then
    EndMask(Builder, Box, MaskClipped);
  if Box.Kind <> bkViewport then
    PaintOutline(Builder, Box, X, Y);
  if Opacity < 1 then
    Builder.List.Add(diPopOpacity, 0, 0, 0, 0, Box);
  if Transformed then
  begin
    Builder.List.Add(diPopTransform, 0, 0, 0, 0, Box);
    SetTransformBounds(Builder.List, TransformIndex);
  end;
end;

procedure PaintLayer(var Builder: TBuilder; Box: TLayoutBox; X, Y: Single; WithDescendantLayers: Boolean);
var
  Kind: Byte;
  First: Integer;
begin
  { position-visibility hid it. }
  if bfAnchorHidden in Box.Flags then
    Exit;
  if WithDescendantLayers then
    Kind := RangeLayer
  else
    Kind := RangeLayerAlone;
  if CopyRange(Builder, Box, Kind, X, Y) then
    Exit;
  First := Builder.List.Count;
  PaintLayerItems(Builder, Box, X, Y, WithDescendantLayers);
  KeepRange(Builder, Box, Kind, X, Y, First);
end;

{ The box whose background paints the canvas: the root element's, or the
  body's when the root has neither color nor image. }
function FindCanvasBox(Root: TLayoutBox): TLayoutBox;
var
  RootBox, Child: TLayoutBox;

  function HasBackground(Box: TLayoutBox): Boolean;
  var
    Images: PCssComputedValue;
  begin
    Images := Box.Style.Value(cpBackgroundImage);
    Result := (AlphaOf(ToColor(Box.Style.ColorOf(cpBackgroundColor))) > 0) or
      ((Images^.Kind = cvValue) and (Images^.Data <> nil) and not
       ((Images^.Data.Kind = vkList) and (Images^.Data.Count = 1) and (Images^.Data.Items[0].Kind = vkKeyword)));
  end;

begin
  Result := nil;
  RootBox := Root.FirstChild;
  if RootBox = nil then
    Exit;
  if HasBackground(RootBox) then
    Exit(RootBox);
  Child := RootBox.FirstChild;
  while Child <> nil do
  begin
    if (Child.Node <> nil) and Child.Node.IsElement and TElement(Child.Node).IsHtmlElement(AtomBody) then
    begin
      if HasBackground(Child) then
        Exit(Child);
      Exit(nil);
    end;
    Child := Child.NextSibling;
  end;
end;

procedure BuildDisplayList(Root: TLayoutBox; Resources: TDocumentResources; List: TDisplayList;
  History: TBuildHistory; Backgrounds: Boolean);
var
  Builder: TBuilder;
  Canvas: TLayoutBox;
  Width, Height, CanvasX, CanvasY: Single;
  NoRadii: TCornerRadii;
  SwapLog: array of TRangeLogEntry;
begin
  List.Clear;
  Inc(PaintEpoch);
  if Root = nil then
  begin
    if History <> nil then
      History.Valid := False;
    Exit;
  end;
  Builder := Default(TBuilder);
  Builder.List := List;
  Builder.Resources := Resources;
  Builder.Order := 0;
  Builder.ViewportWidth := Root.Width;
  Builder.ViewportHeight := Root.Height;
  Builder.Epoch := PaintEpoch;
  Builder.SkipBackgrounds := not Backgrounds;
  Canvas := FindCanvasBox(Root);
  Builder.CanvasBox := Canvas;
  if History <> nil then
  begin
    { The last build's record becomes the one copied from. }
    SwapLog := History.PreviousLog;
    History.PreviousLog := History.Log;
    History.PreviousLogCount := History.LogCount;
    History.Log := SwapLog;
    History.LogCount := 0;
    History.CopiedItems := 0;
    History.MadeItems := 0;
    { Items that read the viewport's size (sticky boxes) or the canvas
      box (its background is the canvas's) cannot be copied when those
      changed. }
    if (History.ViewportWidth <> Root.Width) or (History.ViewportHeight <> Root.Height) or
       (History.CanvasBox <> Canvas) or (History.Previous = nil) then
      History.Valid := False;
    History.ViewportWidth := Root.Width;
    History.ViewportHeight := Root.Height;
    History.CanvasBox := Canvas;
    Builder.History := History;
  end;
  Width := Max(Root.Width, Root.ScrollWidth);
  Height := Max(Root.Height, Root.ScrollHeight);
  if Canvas <> nil then
  begin
    List.CanvasColor := ToColor(Canvas.Style.ColorOf(cpBackgroundColor));
    if AlphaOf(List.CanvasColor) = 0 then
      List.CanvasColor := ColorWhite
    else
      List.CanvasColor := BlendColors(ColorWhite, List.CanvasColor);
    if not Backgrounds then
      List.CanvasColor := ColorWhite;
    FillChar(NoRadii, SizeOf(NoRadii), 0);
    Canvas.AbsolutePosition(CanvasX, CanvasY);
    { Images are positioned against the root element's box but cover the
      canvas (here: the document's area). }
    PaintBackgroundLayers(Builder, Canvas, Canvas.Style, 0, 0, Width, Height, NoRadii, False);
    if (List.Count > 0) and (List.Items[0].Kind = diRectangle) then
      List.Items[0].Kind := diRectangle;
  end;
  PaintLayer(Builder, Root, Root.X, Root.Y);
  if History <> nil then
  begin
    History.MadeItems := List.Count - History.CopiedItems;
    History.PreviousEpoch := Builder.Epoch;
    History.Valid := True;
  end;
end;

end.
