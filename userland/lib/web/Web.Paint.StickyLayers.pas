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
  Sticky boxes composited on their own. With a display port the browser
  moves the picture of what scrolls itself while the renderer is busy;
  a sticky box in that picture would move with the page. As Gecko gives
  a sticky frame a layer whose offset the compositor works out from its
  constraints, the sticky groups under the viewport that can be drawn
  apart go to layers of their own (drawn at offset 0, Web.Paint.Raster's
  rlSticky), the picture of what scrolls leaves them out, and whoever
  shows the picture puts each layer where its offset for the scroll
  position of the moment puts it.

  A sticky group is drawn apart when that changes nothing:
  - no group holds it (a clip, opacity, transform, filter, mask, fixed
    or sticky group would be drawn around it in another place), and it
    holds no fixed or sticky group (their offsets would be worked out
    from the layer's origin);
  - what it draws is known (Web.Paint.GroupExtents);
  - nothing that scrolls and is drawn after it reaches where it can go
    (the layers are shown over what scrolls, the fixed layer over them):
    as far as its containing block lets it move, with what it draws
    beyond its border box.
}
unit Web.Paint.StickyLayers;

{$mode objfpc}
{$H+}

interface

uses
  Web.Paint.DisplayList;

const
  { Sticky layers at most (more sticky boxes stay in the picture). }
  MaximumStickyLayers = 8;

type
  TStickyLayer = record
    { The diPushSticky item. }
    PushIndex: Integer;
    { What it draws at offset 0, in document CSS px. }
    InkLeft, InkTop, InkRight, InkBottom: Single;
  end;
  TStickyLayerArray = array of TStickyLayer;

{ The sticky groups of List that can be drawn apart, in list order. }
function FindStickyLayers(List: TDisplayList): TStickyLayerArray;
{ The offset of the layer's box for a viewport at ScrollX, ScrollY,
  ViewportWidth x ViewportHeight (CSS px). }
procedure StickyLayerOffset(List: TDisplayList; constref Layer: TStickyLayer; ScrollX, ScrollY, ViewportWidth,
  ViewportHeight: Single; out OffsetX, OffsetY: Single);
{ The push indices of Layers (what the picture of what scrolls leaves
  out). }
function StickyLayerPushes(const Layers: TStickyLayerArray): TItemIndexArray;

implementation

uses
  Math, Web.Paint.GroupExtents, Web.Paint.Sticky;

function IsPushKind(Kind: TDisplayItemKind): Boolean;
begin
  Result := Kind in [diPushClip, diPushOpacity, diPushFixed, diPushSticky, diPushMask, diPushMaskLayer,
    diPushFilter, diPushTransform];
end;

function IsPopKind(Kind: TDisplayItemKind): Boolean;
begin
  Result := Kind in [diPopClip, diPopOpacity, diPopFixed, diPopSticky, diPopMask, diPopMaskLayer, diPopFilter,
    diPopTransform];
end;

{ Whether the group from Push to Pop holds a fixed or sticky group. }
function HoldsMovingGroups(List: TDisplayList; Push, Pop: Integer): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := Push + 1 to Pop - 1 do
    if List.Items[Index].Kind in [diPushFixed, diPushSticky] then
      Exit(True);
end;

{ The index after the group that opens at Index. }
function AfterGroup(List: TDisplayList; Index: Integer): Integer;
begin
  Result := List.GroupExtents[Index].PopIndex;
  if Result < 0 then
    Result := List.Count
  else
    Inc(Result);
end;

{ Whether anything drawn after Pop, outside fixed groups, reaches the
  rectangle. }
function DrawnOverLater(List: TDisplayList; Pop: Integer; Left, Top, Right, Bottom: Single): Boolean;
var
  Index: Integer;
  Item: PDisplayItem;
  Ink: TGroupExtent;
begin
  Result := False;
  Index := Pop + 1;
  while Index < List.Count do
  begin
    Item := @List.Items[Index];
    if Item^.Kind = diPushFixed then
    begin
      Index := AfterGroup(List, Index);
      Continue;
    end;
    if not IsPushKind(Item^.Kind) and not IsPopKind(Item^.Kind) and not (Item^.Kind in [diHitArea, diMaskContent])
    then
    begin
      Ink := ItemInkExtent(List, Item^);
      if (Ink.Left < Right) and (Ink.Right > Left) and (Ink.Top < Bottom) and (Ink.Bottom > Top) then
        Exit(True);
    end
    else if (Item^.Kind = diPushTransform) or (Item^.Kind = diPushSticky) then
    begin
      { Drawn somewhere else than its items say: whatever it holds may
        reach the rectangle. }
      Ink := GroupContribution(List, Item^, List.GroupExtents[Index]);
      if not Ink.Bounded or ((Ink.Left < Right) and (Ink.Right > Left) and (Ink.Top < Bottom) and
        (Ink.Bottom > Top)) then
        Exit(True);
      Index := AfterGroup(List, Index);
      Continue;
    end;
    Inc(Index);
  end;
end;

{ Whether the sticky group at Push, drawing Ink, can be drawn apart. }
function CanDrawApart(List: TDisplayList; Push: Integer; const Ink: TGroupExtent): Boolean;
var
  Item: PDisplayItem;
  Run: TStickyRun;
  Pop: Integer;
  Left, Top, Right, Bottom: Single;
begin
  Pop := List.GroupExtents[Push].PopIndex;
  if (Pop < 0) or not Ink.Bounded or (Ink.Left >= Ink.Right) or (Ink.Top >= Ink.Bottom) then
    Exit(False);
  if HoldsMovingGroups(List, Push, Pop) then
    Exit(False);
  Item := @List.Items[Push];
  Run := List.Stickies[Item^.Index];
  { Where it can go: its ink, and as far as the limits let its box move
    with what it draws beyond the box. }
  Left := Ink.Left;
  Top := Ink.Top;
  Right := Ink.Right;
  Bottom := Ink.Bottom;
  if Run.HasLeft or Run.HasRight then
  begin
    Left := Min(Left, Run.LimitLeft - (Item^.X - Ink.Left));
    Right := Max(Right, Run.LimitRight + (Ink.Right - (Item^.X + Item^.Width)));
  end;
  if Run.HasTop or Run.HasBottom then
  begin
    Top := Min(Top, Run.LimitTop - (Item^.Y - Ink.Top));
    Bottom := Max(Bottom, Run.LimitBottom + (Ink.Bottom - (Item^.Y + Item^.Height)));
  end;
  Result := not DrawnOverLater(List, Pop, Left, Top, Right, Bottom);
end;

function FindStickyLayers(List: TDisplayList): TStickyLayerArray;
var
  Index, Depth, Count: Integer;
  Item: PDisplayItem;
  Ink: TGroupExtent;
begin
  Result := nil;
  Count := 0;
  EnsureGroupExtents(List);
  Depth := 0;
  Index := 0;
  while Index < List.Count do
  begin
    Item := @List.Items[Index];
    if (Item^.Kind = diPushSticky) and (Depth = 0) then
    begin
      Ink := List.GroupExtents[Index];
      if (Count < MaximumStickyLayers) and CanDrawApart(List, Index, Ink) then
      begin
        SetLength(Result, Count + 1);
        Result[Count].PushIndex := Index;
        Result[Count].InkLeft := Ink.Left;
        Result[Count].InkTop := Ink.Top;
        Result[Count].InkRight := Ink.Right;
        Result[Count].InkBottom := Ink.Bottom;
        Inc(Count);
      end;
      Index := AfterGroup(List, Index);
      Continue;
    end;
    if IsPushKind(Item^.Kind) then
      Inc(Depth)
    else if IsPopKind(Item^.Kind) and (Depth > 0) then
      Dec(Depth);
    Inc(Index);
  end;
end;

procedure StickyLayerOffset(List: TDisplayList; constref Layer: TStickyLayer; ScrollX, ScrollY, ViewportWidth,
  ViewportHeight: Single; out OffsetX, OffsetY: Single);
var
  Item: PDisplayItem;
begin
  Item := @List.Items[Layer.PushIndex];
  StickyOffset(List.Stickies[Item^.Index], Item^.X, Item^.Y, Item^.Width, Item^.Height, ScrollX, ScrollY,
    ViewportWidth, ViewportHeight, OffsetX, OffsetY);
end;

function StickyLayerPushes(const Layers: TStickyLayerArray): TItemIndexArray;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Layers));
  for Index := 0 to High(Layers) do
    Result[Index] := Layers[Index].PushIndex;
end;

end.
