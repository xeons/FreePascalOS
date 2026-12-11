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

{ The thin bars of inner scroll containers (overflow auto or scroll),
  drawn over the page (PaintInnerScrollBars) and worked with the
  pointer: dragging a thumb scrolls its container along, a press on the
  track beside the thumb moves it a page that way. The page sees none
  of it (browsers keep scroll bar presses from the page). }

{ Where the bar of Info along an axis is, and its thumb (view pixels);
  False when it shows none. }
function TWebEngineView.InnerBarGeometry(constref Info: TScrollContainerInfo; Vertical: Boolean;
  out Track, Thumb: TRectangle): Boolean;
var
  Scale: Double;
  ScrollX, ScrollY: Single;
  Thickness, Length_, ThumbLength, ThumbStart: LongInt;
begin
  Track := MakeRectangle(0, 0, 0, 0);
  Thumb := Track;
  Result := False;
  if (FLayout = nil) or (Info.Height <= 0) or (Info.Width <= 0) then
    Exit;
  Scale := DeviceScale;
  FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  Thickness := Scaled(InnerBarThickness);
  if Vertical then
  begin
    if not Info.BarY or (Info.ScrollHeight <= Info.Height + 0.5) or
      not ShowsAt(Info.Node, Info.X + Info.Width - 2 - ScrollX, Info.Y + Info.Height / 2 - ScrollY) then
      Exit;
    Track := MakeRectangle(Round((Info.X + Info.Width - ScrollX) * Scale) - Thickness,
      Round((Info.Y - ScrollY) * Scale), Thickness, Round(Info.Height * Scale));
    Length_ := RectangleHeight(Track);
    ThumbLength := Max(Thickness * 2, Round(Length_ * Info.Height / Info.ScrollHeight));
    ThumbStart := Round((Length_ - ThumbLength) * Info.ScrollY / Max(1, Info.ScrollHeight - Info.Height));
    Thumb := MakeRectangle(Track.Left, Track.Top + ThumbStart, Thickness, ThumbLength);
  end
  else
  begin
    if not Info.BarX or (Info.ScrollWidth <= Info.Width + 0.5) or
      not ShowsAt(Info.Node, Info.X + Info.Width / 2 - ScrollX, Info.Y + Info.Height - 2 - ScrollY) then
      Exit;
    Track := MakeRectangle(Round((Info.X - ScrollX) * Scale), Round((Info.Y + Info.Height - ScrollY) * Scale) -
      Thickness, Round(Info.Width * Scale), Thickness);
    Length_ := RectangleWidth(Track);
    ThumbLength := Max(Thickness * 2, Round(Length_ * Info.Width / Info.ScrollWidth));
    ThumbStart := Round((Length_ - ThumbLength) * Info.ScrollX / Max(1, Info.ScrollWidth - Info.Width));
    Thumb := MakeRectangle(Track.Left + ThumbStart, Track.Top, ThumbLength, Thickness);
  end;
  Result := True;
end;

procedure TWebEngineView.PaintInnerScrollBars(var Canvas: TCanvas);
var
  Containers: TScrollContainerArray;
  Index: Integer;
  Track, Thumb: TRectangle;
  Vertical: Boolean;
begin
  if FLayout = nil then
    Exit;
  Containers := FLayout.ScrollContainers;
  for Index := 1 to High(Containers) do
    for Vertical := False to True do
      if InnerBarGeometry(Containers[Index], Vertical, Track, Thumb) then
      begin
        FillRectangle(Canvas, Track, WithAlpha(Theme.ScrollTrack, 200));
        if (FBarDragNode = Containers[Index].Node) and (FBarDragVertical = Vertical) then
          FillRectangle(Canvas, Thumb, Theme.DarkShadow)
        else
          FillRectangle(Canvas, Thumb, Theme.Shadow);
      end;
end;

function TWebEngineView.InnerBarPress(X, Y: LongInt): Boolean;
var
  Containers: TScrollContainerArray;
  Index: Integer;
  Track, Thumb: TRectangle;
  Vertical: Boolean;
  Info: TScrollContainerInfo;
  Range, Room: Double;
  Target: Single;
begin
  Result := False;
  if FLayout = nil then
    Exit;
  if FLayout.NeedsUpdate then
    UpdateLayout;
  Containers := FLayout.ScrollContainers;
  { The innermost (last listed) first. }
  for Index := High(Containers) downto 1 do
    for Vertical := False to True do
    begin
      Info := Containers[Index];
      if (Info.Node = nil) or not InnerBarGeometry(Info, Vertical, Track, Thumb) or
        not RectangleContainsPoint(Track, X, Y) then
        Continue;
      if Vertical then
      begin
        Range := Info.ScrollHeight - Info.Height;
        Room := RectangleHeight(Track) - RectangleHeight(Thumb);
      end
      else
      begin
        Range := Info.ScrollWidth - Info.Width;
        Room := RectangleWidth(Track) - RectangleWidth(Thumb);
      end;
      if RectangleContainsPoint(Thumb, X, Y) then
      begin
        Info.Node.Retain;
        if FBarDragNode <> nil then
          FBarDragNode.Release;
        FBarDragNode := Info.Node;
        FBarDragVertical := Vertical;
        if Vertical then
        begin
          FBarDragStart := Y;
          FBarDragScroll := Info.ScrollY;
        end
        else
        begin
          FBarDragStart := X;
          FBarDragScroll := Info.ScrollX;
        end;
        if Room > 0 then
          FBarDragRatio := Range / Room
        else
          FBarDragRatio := 0;
      end
      else if Vertical then
      begin
        { A page towards the press. }
        if Y < Thumb.Top then
          Target := Info.ScrollY - Info.Height * 0.875
        else
          Target := Info.ScrollY + Info.Height * 0.875;
        FLayout.SetScrollOffset(Info.Node, Info.ScrollX, EnsureRange(Target, 0, Max(0, Range)));
      end
      else
      begin
        if X < Thumb.Left then
          Target := Info.ScrollX - Info.Width * 0.875
        else
          Target := Info.ScrollX + Info.Width * 0.875;
        FLayout.SetScrollOffset(Info.Node, EnsureRange(Target, 0, Max(0, Range)), Info.ScrollY);
      end;
      InvalidateViewport;
      RequestFrame;
      PostWake;
      Exit(True);
    end;
end;

function TWebEngineView.InnerBarDrag(X, Y: LongInt): Boolean;
var
  Containers: TScrollContainerArray;
  Index: Integer;
  Info: TScrollContainerInfo;
  Target: Single;
begin
  Result := FBarDragNode <> nil;
  if not Result or (FLayout = nil) then
    Exit;
  if FLayout.NeedsUpdate then
    UpdateLayout;
  Containers := FLayout.ScrollContainers;
  for Index := 1 to High(Containers) do
  begin
    Info := Containers[Index];
    if Info.Node <> FBarDragNode then
      Continue;
    if FBarDragVertical then
    begin
      Target := FBarDragScroll + (Y - FBarDragStart) * FBarDragRatio;
      FLayout.SetScrollOffset(Info.Node, Info.ScrollX, EnsureRange(Target, 0, Max(0, Info.ScrollHeight -
        Info.Height)));
    end
    else
    begin
      Target := FBarDragScroll + (X - FBarDragStart) * FBarDragRatio;
      FLayout.SetScrollOffset(Info.Node, EnsureRange(Target, 0, Max(0, Info.ScrollWidth - Info.Width)),
        Info.ScrollY);
    end;
    InvalidateViewport;
    RequestFrame;
    PostWake;
    Exit;
  end;
end;

function TWebEngineView.InnerBarRelease: Boolean;
begin
  Result := FBarDragNode <> nil;
  if not Result then
    Exit;
  FBarDragNode.Release;
  FBarDragNode := nil;
  InvalidateViewport;
end;
