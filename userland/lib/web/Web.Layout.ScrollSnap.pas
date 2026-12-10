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
  Scroll snapping (CSS Scroll Snap 1): where a scroll that a user started
  comes to rest in a snap container (scroll-snap-type other than none).

  The snap areas are the boxes in the container's scrolling area (not in
  a nested scroll container) with a scroll-snap-align, each its border
  box grown by its scroll-margin. The snapport is the container's padding
  box shrunk by its scroll-padding. A snap position aligns an area's
  start, end or center with the snapport's. A directional scroll (a wheel
  step, a key) rests at the snap position past where it started that is
  nearest where it was going; with proximity strictness only when that
  is close. Where an area is larger than the snapport, any offset that
  keeps the snapport inside it is a rest position too.
}
unit Web.Layout.ScrollSnap;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Css.ComputedStyle;

const
  { How near (CSS pixels) a snap position must be to where a scroll was
    going for proximity snapping to take it. }
  ProximityThreshold = 200;

{ Snaps the scroll of Container (style SnapStyle: the root element's for
  the viewport) from OldX, OldY towards TargetX, TargetY; PortWidth and
  PortHeight are its padding box's size, MaxX and MaxY the largest
  offsets. True when the target changed. }
function SnapScrollTarget(Container: TLayoutBox; SnapStyle: TCssComputedStyle; PortWidth, PortHeight, MaxX, MaxY,
  OldX, OldY: Single; var TargetX, TargetY: Single): Boolean;
{ The style that makes the viewport (box Root) a snap container: the root
  element's. }
function ViewportSnapStyle(Root: TLayoutBox): TCssComputedStyle;

implementation

uses
  Math, Css.Values, Css.ComputedValues, Css.Keywords, Css.PropertyIds;

type
  TSnapAxis = (saX, saY);

  TAxisSnap = record
    Enabled, Mandatory: Boolean;
    { Snapport edges along the axis, from the padding box's start. }
    PortStart, PortEnd: Single;
    Positions: array of Single;
    { Areas larger than the snapport: their extents. }
    LargeStarts, LargeEnds: array of Single;
  end;

function ValueKeyword(Value: TCssValue; Index: Integer): TCssKeyword;
begin
  Result := kwInvalid;
  if Value = nil then
    Exit;
  if Value.Kind = vkKeyword then
  begin
    if Index = 0 then
      Result := Value.Keyword;
  end
  else if (Value.Kind = vkList) and (Index < Value.Count) and (Value.Items[Index].Kind = vkKeyword) then
    Result := Value.Items[Index].Keyword;
end;

{ The keyword at Index of a keyword or a list of keywords. }
function StyleKeyword(Style: TCssComputedStyle; Id: TCssPropertyId; Index: Integer): TCssKeyword;
var
  Value: PCssComputedValue;
begin
  Value := Style.Value(Id);
  if Value^.Kind = cvKeyword then
  begin
    if Index = 0 then
      Result := KeywordOfComputed(Value^)
    else
      Result := kwInvalid;
  end
  else if Value^.Kind = cvValue then
    Result := ValueKeyword(Value^.Data, Index)
  else
    Result := kwInvalid;
end;

procedure AddPosition(var Snap: TAxisSnap; Position, Limit: Single);
begin
  SetLength(Snap.Positions, Length(Snap.Positions) + 1);
  Snap.Positions[High(Snap.Positions)] := EnsureRange(Position, 0, Limit);
end;

procedure AddArea(var Snap: TAxisSnap; Align: TCssKeyword; AreaStart, AreaEnd, Limit: Single);
begin
  if not Snap.Enabled then
    Exit;
  case Align of
    kwStart: AddPosition(Snap, AreaStart - Snap.PortStart, Limit);
    kwEnd: AddPosition(Snap, AreaEnd - Snap.PortEnd, Limit);
    kwCenter: AddPosition(Snap, (AreaStart + AreaEnd) / 2 - (Snap.PortStart + Snap.PortEnd) / 2, Limit);
  else
    Exit;
  end;
  if AreaEnd - AreaStart > Snap.PortEnd - Snap.PortStart then
  begin
    SetLength(Snap.LargeStarts, Length(Snap.LargeStarts) + 1);
    SetLength(Snap.LargeEnds, Length(Snap.LargeEnds) + 1);
    Snap.LargeStarts[High(Snap.LargeStarts)] := AreaStart;
    Snap.LargeEnds[High(Snap.LargeEnds)] := AreaEnd;
  end;
end;

procedure CollectAreas(Container, Box: TLayoutBox; var SnapX, SnapY: TAxisSnap; MaxX, MaxY: Single);
var
  Child: TLayoutBox;
  Left, Top, Right, Bottom: Single;
  BlockAlign, InlineAlign: TCssKeyword;
begin
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if (Child.Kind <> bkInline) and (Child.Kind <> bkText) and (Child.Style <> nil) then
    begin
      BlockAlign := StyleKeyword(Child.Style, cpScrollSnapAlign, 0);
      if BlockAlign <> kwNone then
      begin
        InlineAlign := StyleKeyword(Child.Style, cpScrollSnapAlign, 1);
        if InlineAlign = kwInvalid then
          InlineAlign := BlockAlign;
        Child.OffsetFrom(Container, Left, Top);
        Left := Left - Container.Border[sideLeft] - Child.Style.Length(cpScrollMarginLeft);
        Top := Top - Container.Border[sideTop] - Child.Style.Length(cpScrollMarginTop);
        Right := Left + Child.Style.Length(cpScrollMarginLeft) + Child.Width + Child.Style.Length(cpScrollMarginRight);
        Bottom := Top + Child.Style.Length(cpScrollMarginTop) + Child.Height +
          Child.Style.Length(cpScrollMarginBottom);
        AddArea(SnapX, InlineAlign, Left, Right, MaxX);
        AddArea(SnapY, BlockAlign, Top, Bottom, MaxY);
      end;
    end;
    { A nested scroll container's areas snap it, not this one. }
    if not (bfScrollContainer in Child.Flags) then
      CollectAreas(Container, Child, SnapX, SnapY, MaxX, MaxY);
    Child := Child.NextSibling;
  end;
end;

procedure SetUpAxis(var Snap: TAxisSnap; Style: TCssComputedStyle; Enabled: Boolean;
  PaddingStart, PaddingEnd: TCssPropertyId; Port: Single);
var
  Padding: Single;
begin
  Snap.Enabled := Enabled;
  Snap.Mandatory := StyleKeyword(Style, cpScrollSnapType, 1) = kwMandatory;
  Padding := 0;
  if Style.Value(PaddingStart)^.Kind <> cvKeyword then
    Padding := Style.Length(PaddingStart, Port);
  Snap.PortStart := Padding;
  Padding := 0;
  if Style.Value(PaddingEnd)^.Kind <> cvKeyword then
    Padding := Style.Length(PaddingEnd, Port);
  Snap.PortEnd := Port - Padding;
end;

{ The rest position along one axis. }
function SnapAxis(const Snap: TAxisSnap; Old, Target: Single): Single;
var
  Index: Integer;
  Port, Best, Distance, BestDistance: Single;
  Delta: Single;
begin
  Result := Target;
  if not Snap.Enabled or (Length(Snap.Positions) = 0) then
    Exit;
  { Inside an area larger than the snapport: free to rest there. }
  Port := Snap.PortEnd - Snap.PortStart;
  for Index := 0 to High(Snap.LargeStarts) do
    if (Target + Snap.PortStart >= Snap.LargeStarts[Index]) and
       (Target + Snap.PortStart + Port <= Snap.LargeEnds[Index]) then
      Exit;
  Delta := Target - Old;
  if Delta = 0 then
    Exit;
  Best := Target;
  BestDistance := Infinity;
  for Index := 0 to High(Snap.Positions) do
  begin
    { Only positions past the start, in the scroll's direction. }
    if (Delta > 0) and (Snap.Positions[Index] <= Old + 0.5) then
      Continue;
    if (Delta < 0) and (Snap.Positions[Index] >= Old - 0.5) then
      Continue;
    Distance := Abs(Snap.Positions[Index] - Target);
    if Distance < BestDistance then
    begin
      BestDistance := Distance;
      Best := Snap.Positions[Index];
    end;
  end;
  if BestDistance = Infinity then
  begin
    { Nothing further that way: a mandatory container stays snapped. }
    if Snap.Mandatory then
      Result := Old;
    Exit;
  end;
  if Snap.Mandatory or (BestDistance <= ProximityThreshold) then
    Result := Best;
end;

function SnapScrollTarget(Container: TLayoutBox; SnapStyle: TCssComputedStyle; PortWidth, PortHeight, MaxX, MaxY,
  OldX, OldY: Single; var TargetX, TargetY: Single): Boolean;
var
  Axis: TCssKeyword;
  SnapX, SnapY: TAxisSnap;
  NewX, NewY: Single;
begin
  Result := False;
  if (Container = nil) or (SnapStyle = nil) then
    Exit;
  Axis := StyleKeyword(SnapStyle, cpScrollSnapType, 0);
  if (Axis = kwNone) or (Axis = kwInvalid) then
    Exit;
  SnapX := Default(TAxisSnap);
  SnapY := Default(TAxisSnap);
  SetUpAxis(SnapX, SnapStyle, KeywordIn(Axis, [kwX, kwInline, kwBoth]), cpScrollPaddingLeft, cpScrollPaddingRight,
    PortWidth);
  SetUpAxis(SnapY, SnapStyle, KeywordIn(Axis, [kwY, kwBlock, kwBoth]), cpScrollPaddingTop, cpScrollPaddingBottom,
    PortHeight);
  CollectAreas(Container, Container, SnapX, SnapY, Max(0, MaxX), Max(0, MaxY));
  NewX := SnapAxis(SnapX, OldX, TargetX);
  NewY := SnapAxis(SnapY, OldY, TargetY);
  Result := (NewX <> TargetX) or (NewY <> TargetY);
  TargetX := NewX;
  TargetY := NewY;
end;

function ViewportSnapStyle(Root: TLayoutBox): TCssComputedStyle;
var
  Child: TLayoutBox;
begin
  Result := nil;
  if Root = nil then
    Exit;
  Child := Root.FirstChild;
  while (Child <> nil) and (Child.Style = nil) do
    Child := Child.NextSibling;
  if Child <> nil then
    Result := Child.Style;
end;

end.
