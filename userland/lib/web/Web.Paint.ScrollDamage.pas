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
  What scrolling the viewport leaves wrong once the painted pixels are
  moved along with the page: the boxes that do not move with it. A
  fixed box stays where it is in the viewport, so its pixels, moved
  away, must be painted over, and it must be painted again where it
  stays; a sticky box under the viewport whose offset changes likewise,
  where it was and where it goes. Everything else moved correctly; the
  strip scrolled in is the caller's.

  The areas come from the extents of the fixed and sticky groups of the
  display list (Web.Paint.GroupExtents). A group whose extent is not
  known (one nested in another, or inside a transform, a filter or a
  mask) makes the answer unknown: the caller paints everything.
}
unit Web.Paint.ScrollDamage;

{$mode objfpc}
{$H+}

interface

uses
  Web.Paint.DisplayList;

type
  { Viewport CSS pixels (after the scroll). }
  TScrollDamageArea = record
    Left, Top, Right, Bottom: Single;
  end;
  TScrollDamageAreas = array of TScrollDamageArea;

{ The areas to paint again after the viewport scrolled from (OldX, OldY)
  to (NewX, NewY) and its pixels were moved by the difference. False
  when they are not known. }
function ScrollDamageAreas(List: TDisplayList; OldX, OldY, NewX, NewY, ViewportWidth, ViewportHeight: Single;
  out Areas: TScrollDamageAreas): Boolean;

implementation

uses
  Web.Paint.GroupExtents, Web.Paint.Sticky;

procedure AddArea(var Areas: TScrollDamageAreas; Left, Top, Right, Bottom: Single);
var
  Count: Integer;
begin
  if (Left >= Right) or (Top >= Bottom) then
    Exit;
  Count := Length(Areas);
  SetLength(Areas, Count + 1);
  Areas[Count].Left := Left;
  Areas[Count].Top := Top;
  Areas[Count].Right := Right;
  Areas[Count].Bottom := Bottom;
end;

function ScrollDamageAreas(List: TDisplayList; OldX, OldY, NewX, NewY, ViewportWidth, ViewportHeight: Single;
  out Areas: TScrollDamageAreas): Boolean;
var
  Index, Depth: Integer;
  Item: PDisplayItem;
  Extent: TGroupExtent;
  { Pushes open around the item that move what is inside them (a
    transform, a filter, a mask, a fixed or sticky group). }
  MovingDepth: Integer;
  OpenMoving: array of Boolean;
  OldOffsetX, OldOffsetY, NewOffsetX, NewOffsetY: Single;
begin
  Areas := nil;
  EnsureGroupExtents(List);
  OpenMoving := nil;
  SetLength(OpenMoving, 16);
  Depth := 0;
  MovingDepth := 0;
  for Index := 0 to List.Count - 1 do
  begin
    Item := @List.Items[Index];
    case Item^.Kind of
      diPushFixed, diPushSticky:
        begin
          if MovingDepth > 0 then
            Exit(False);
          Extent := List.GroupExtents[Index];
          if not Extent.Bounded then
            Exit(False);
          if Extent.Left < Extent.Right then
            if Item^.Kind = diPushFixed then
            begin
              { Where its pixels went, and where it stays. }
              AddArea(Areas, Extent.Left - (NewX - OldX), Extent.Top - (NewY - OldY),
                Extent.Right - (NewX - OldX), Extent.Bottom - (NewY - OldY));
              AddArea(Areas, Extent.Left, Extent.Top, Extent.Right, Extent.Bottom);
            end
            else
            begin
              StickyOffset(List.Stickies[Item^.Index], Item^.X, Item^.Y, Item^.Width, Item^.Height, OldX, OldY,
                ViewportWidth, ViewportHeight, OldOffsetX, OldOffsetY);
              StickyOffset(List.Stickies[Item^.Index], Item^.X, Item^.Y, Item^.Width, Item^.Height, NewX, NewY,
                ViewportWidth, ViewportHeight, NewOffsetX, NewOffsetY);
              if (OldOffsetX <> NewOffsetX) or (OldOffsetY <> NewOffsetY) then
              begin
                AddArea(Areas, Extent.Left + OldOffsetX - NewX, Extent.Top + OldOffsetY - NewY,
                  Extent.Right + OldOffsetX - NewX, Extent.Bottom + OldOffsetY - NewY);
                AddArea(Areas, Extent.Left + NewOffsetX - NewX, Extent.Top + NewOffsetY - NewY,
                  Extent.Right + NewOffsetX - NewX, Extent.Bottom + NewOffsetY - NewY);
              end;
            end;
        end;
    end;
    if Item^.Kind in [diPushClip, diPushOpacity, diPushFixed, diPushSticky, diPushMask, diPushMaskLayer,
      diPushFilter, diPushTransform] then
    begin
      if Depth >= Length(OpenMoving) then
        SetLength(OpenMoving, Depth * 2);
      OpenMoving[Depth] := not (Item^.Kind in [diPushClip, diPushOpacity]);
      if OpenMoving[Depth] then
        Inc(MovingDepth);
      Inc(Depth);
    end
    else if (Item^.Kind in [diPopClip, diPopOpacity, diPopFixed, diPopSticky, diPopMask, diPopMaskLayer,
      diPopFilter, diPopTransform]) and (Depth > 0) then
    begin
      Dec(Depth);
      if OpenMoving[Depth] then
        Dec(MovingDepth);
    end;
  end;
  Result := True;
end;

end.
