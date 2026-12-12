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
  Anchors (CSS Anchor Positioning 1, section 2): the box an anchor name
  stands for, seen from an absolutely positioned box, and where it is.

  An anchor is the last box in tree order whose anchor-name has the name
  and that is acceptable (2.1): not the positioned box or inside it,
  inside its containing block (anything is, for the initial containing
  block and the viewport), and not in an absolutely positioned subtree
  laid out after it (the outermost absolutely positioned box between
  the anchor and the containing block must come before the positioned
  box in tree order). The default anchor is the one position-anchor
  names.

  Rectangles are the anchor's border box (an inline box's fragments'
  union), moved by relative positioning and by the scroll offsets of
  the scroll containers it is in, relative to the containing block
  rectangle the positioned box is laid out in.
}
unit Web.Layout.Anchors;

{$mode objfpc}
{$H+}

interface

uses
  Css.ComputedStyle, Web.Layout.Boxes;

type
  { The rectangle an absolutely positioned box is laid out in:
    Container's (OriginX, OriginY, Width, Height), relative to
    Container's border box. }
  TContainingRectangle = record
    Container: TLayoutBox;
    OriginX, OriginY, Width, Height: Single;
  end;

  TAnchorRectangle = record
    Left, Top, Width, Height: Double;
  end;

{ The anchor Name stands for, seen from Positioned (nil: none). }
function FindAnchor(Positioned: TLayoutBox; const Containing: TContainingRectangle;
  const Name: string): TLayoutBox;
{ The anchor position-anchor names in Style (nil: auto, or none found). }
function FindDefaultAnchor(Positioned: TLayoutBox; Style: TCssComputedStyle;
  const Containing: TContainingRectangle): TLayoutBox;
{ Where Anchor is, relative to the containing rectangle's origin. }
function AnchorRectangle(Positioned, Anchor: TLayoutBox; const Containing: TContainingRectangle): TAnchorRectangle;
{ Whether the clipping boxes Anchor is in (below what Positioned is in)
  hide all of it (position-visibility: anchors-visible). }
function AnchorClippedOut(Positioned, Anchor: TLayoutBox): Boolean;
{ Whether a style names Name in anchor-name. }
function HasAnchorName(Style: TCssComputedStyle; const Name: string): Boolean;

implementation

uses
  Math, Css.PropertyIds, Css.Values, Css.ComputedValues, Web.Layout.BoxGeometry;

function HasAnchorName(Style: TCssComputedStyle; const Name: string): Boolean;
var
  Value: PCssComputedValue;
  Index: Integer;
begin
  Result := False;
  Value := Style.Value(cpAnchorName);
  if (Value^.Kind <> cvValue) or (Value^.Data = nil) then
    Exit;
  case Value^.Data.Kind of
    vkCustomIdent: Result := Value^.Data.Text = Name;
    vkList:
      for Index := 0 to Value^.Data.Count - 1 do
        if (Value^.Data.Items[Index].Kind = vkCustomIdent) and (Value^.Data.Items[Index].Text = Name) then
          Exit(True);
  end;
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

function Depth(Box: TLayoutBox): Integer;
begin
  Result := 0;
  while Box.Parent <> nil do
  begin
    Inc(Result);
    Box := Box.Parent;
  end;
end;

{ Whether First comes before Second in tree order (an ancestor before
  its descendants). }
function ComesBefore(First, Second: TLayoutBox): Boolean;
var
  FirstDepth, SecondDepth: Integer;
  Sibling: TLayoutBox;
begin
  if First = Second then
    Exit(False);
  FirstDepth := Depth(First);
  SecondDepth := Depth(Second);
  while SecondDepth > FirstDepth do
  begin
    Second := Second.Parent;
    Dec(SecondDepth);
    if Second = First then
      Exit(True);
  end;
  while FirstDepth > SecondDepth do
  begin
    First := First.Parent;
    Dec(FirstDepth);
    if First = Second then
      Exit(False);
  end;
  while First.Parent <> Second.Parent do
  begin
    First := First.Parent;
    Second := Second.Parent;
  end;
  Sibling := First.NextSibling;
  while Sibling <> nil do
  begin
    if Sibling = Second then
      Exit(True);
    Sibling := Sibling.NextSibling;
  end;
  Result := False;
end;

function IsInitialContainingBlock(Box: TLayoutBox): Boolean;
begin
  Result := (Box = nil) or (Box.Kind = bkViewport) or (bfRootElement in Box.Flags);
end;

function Acceptable(Candidate, Positioned, Container: TLayoutBox): Boolean;
var
  Box, Outermost: TLayoutBox;
begin
  Result := False;
  if (Candidate = Positioned) or IsInside(Candidate, Positioned) then
    Exit;
  if not IsInitialContainingBlock(Container) and ((Candidate = Container) or not IsInside(Candidate, Container)) then
    Exit;
  { The outermost absolutely positioned box from the candidate up to the
    containing block is laid out along with the positioned box: it must
    come first. }
  Outermost := nil;
  Box := Candidate;
  while (Box <> nil) and (Box <> Container) do
  begin
    if bfAbsolute in Box.Flags then
      Outermost := Box;
    Box := Box.Parent;
  end;
  if (Outermost <> nil) and not ComesBefore(Outermost, Positioned) then
    Exit;
  Result := True;
end;

function RootOf(Box: TLayoutBox): TLayoutBox;
begin
  Result := Box;
  while Result.Parent <> nil do
    Result := Result.Parent;
end;

function FindAnchor(Positioned: TLayoutBox; const Containing: TContainingRectangle;
  const Name: string): TLayoutBox;
var
  Box: TLayoutBox;
begin
  Result := nil;
  if Name = '' then
    Exit;
  { Every box in tree order; the last acceptable one wins. }
  Box := RootOf(Positioned);
  while Box <> nil do
  begin
    if (Box.Node <> nil) and not (bfAnonymous in Box.Flags) and HasAnchorName(Box.Style, Name) and
      Acceptable(Box, Positioned, Containing.Container) then
      Result := Box;
    if Box.FirstChild <> nil then
      Box := Box.FirstChild
    else
    begin
      while (Box <> nil) and (Box.NextSibling = nil) do
        Box := Box.Parent;
      if Box <> nil then
        Box := Box.NextSibling;
    end;
  end;
end;

function FindDefaultAnchor(Positioned: TLayoutBox; Style: TCssComputedStyle;
  const Containing: TContainingRectangle): TLayoutBox;
var
  Value: PCssComputedValue;
begin
  Result := nil;
  Value := Style.Value(cpPositionAnchor);
  if (Value^.Kind = cvValue) and (Value^.Data <> nil) and (Value^.Data.Kind = vkCustomIdent) then
    Result := FindAnchor(Positioned, Containing, Value^.Data.Text);
end;

{ The offset relative positioning gives a box (and its ancestors). }
procedure RelativeShift(Box: TLayoutBox; out ShiftX, ShiftY: Double);
begin
  ShiftX := 0;
  ShiftY := 0;
  while Box <> nil do
  begin
    if Box.Kind <> bkInline then
    begin
      ShiftX := ShiftX + Box.RelativeX;
      ShiftY := ShiftY + Box.RelativeY;
    end;
    Box := Box.Parent;
  end;
end;

{ How far the scroll containers from Box up have moved what is in them
  (Box's own scroll counted when IncludeSelf). }
procedure ScrollShift(Box: TLayoutBox; IncludeSelf: Boolean; out ShiftX, ShiftY: Double);
begin
  ShiftX := 0;
  ShiftY := 0;
  if (Box <> nil) and not IncludeSelf then
    Box := Box.Parent;
  while Box <> nil do
  begin
    if (bfScrollContainer in Box.Flags) or (Box.Kind = bkViewport) then
    begin
      ShiftX := ShiftX + Box.ScrollX;
      ShiftY := ShiftY + Box.ScrollY;
    end;
    Box := Box.Parent;
  end;
end;

function AnchorRectangle(Positioned, Anchor: TLayoutBox; const Containing: TContainingRectangle): TAnchorRectangle;
var
  X, Y, Width, Height: Single;
  RelativeX, RelativeY, ScrollX, ScrollY, OriginX, OriginY: Double;
begin
  BoxBounds(Anchor, X, Y, Width, Height);
  RelativeShift(Anchor, RelativeX, RelativeY);
  ScrollShift(Anchor, False, ScrollX, ScrollY);
  Result.Left := X + RelativeX - ScrollX;
  Result.Top := Y + RelativeY - ScrollY;
  Result.Width := Width;
  Result.Height := Height;
  { The containing rectangle's origin, seen the same way (a fixed box's
    is the viewport's, which does not scroll). }
  if bfFixed in Positioned.Flags then
  begin
    OriginX := Containing.OriginX;
    OriginY := Containing.OriginY;
  end
  else
  begin
    Containing.Container.AbsolutePosition(X, Y);
    RelativeShift(Containing.Container, RelativeX, RelativeY);
    ScrollShift(Containing.Container, True, ScrollX, ScrollY);
    OriginX := X + RelativeX - ScrollX + Containing.OriginX;
    OriginY := Y + RelativeY - ScrollY + Containing.OriginY;
  end;
  Result.Left := Result.Left - OriginX;
  Result.Top := Result.Top - OriginY;
end;

function AnchorClippedOut(Positioned, Anchor: TLayoutBox): Boolean;
var
  Clip: TLayoutBox;
  X, Y, Width, Height, ClipX, ClipY: Single;
  RelativeX, RelativeY, ScrollX, ScrollY, Left, Top, ClipLeft, ClipTop, ClipRight, ClipBottom: Double;
begin
  Result := False;
  if not BoxBounds(Anchor, X, Y, Width, Height) then
    Exit;
  RelativeShift(Anchor, RelativeX, RelativeY);
  ScrollShift(Anchor, False, ScrollX, ScrollY);
  Left := X + RelativeX - ScrollX;
  Top := Y + RelativeY - ScrollY;
  Clip := Anchor.Parent;
  while (Clip <> nil) and (Clip.Kind <> bkViewport) and not IsInside(Positioned, Clip) do
  begin
    if bfClipsOverflow in Clip.Flags then
    begin
      Clip.AbsolutePosition(ClipX, ClipY);
      RelativeShift(Clip, RelativeX, RelativeY);
      ScrollShift(Clip, False, ScrollX, ScrollY);
      ClipLeft := ClipX + RelativeX - ScrollX + Clip.Border[sideLeft];
      ClipTop := ClipY + RelativeY - ScrollY + Clip.Border[sideTop];
      ClipRight := ClipX + RelativeX - ScrollX + Clip.Width - Clip.Border[sideRight];
      ClipBottom := ClipY + RelativeY - ScrollY + Clip.Height - Clip.Border[sideBottom];
      if (Left >= ClipRight) or (Left + Width <= ClipLeft) or (Top >= ClipBottom) or
        (Top + Height <= ClipTop) then
        Exit(True);
    end;
    Clip := Clip.Parent;
  end;
end;

end.
