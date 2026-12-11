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

{ Selecting text in a frame's document (same process). A press in a
  frame starts a selection of its own (FFrameSelection over the frame's
  layout and painter) and clears the top-level one; a press outside
  ends it. Copy, HasSelection and SelectedText take whichever is in use.
  The frame view is looked up by its document each time (a frame that
  navigates or goes away takes its layout with it): the selection
  follows it or ends. }

{ The frame's layout, painter and place in the viewport (CSS px) while
  a frame's selection is in use; the selection is attached to them. }
function TWebEngineView.FrameSelectionPlace(out OriginX, OriginY: Single; out FrameLayout: TDocumentLayout): Boolean;
var
  View: TFrameView;
begin
  OriginX := 0;
  OriginY := 0;
  FrameLayout := nil;
  Result := False;
  if (FSelectionDocument = nil) or (FLayout = nil) then
    Exit;
  View := FrameViewOfDocument(FSelectionDocument);
  if (View = nil) or (View.Layout = nil) or (View.Painter = nil) or
    not DocumentViewportOrigin(FLayout, FSelectionDocument, OriginX, OriginY, FrameLayout) then
  begin
    if FFrameSelectionLayout <> nil then
      FFrameSelection.Attach(nil, nil, nil);
    FFrameSelectionLayout := nil;
    FFrameSelectionPainter := nil;
    Exit;
  end;
  if (FFrameSelectionLayout <> View.Layout) or (FFrameSelectionPainter <> View.Painter) then
  begin
    FFrameSelection.Attach(FSelectionDocument, View.Layout, View.Painter);
    FFrameSelectionLayout := View.Layout;
    FFrameSelectionPainter := View.Painter;
  end;
  FFrameSelection.Refresh;
  Result := True;
end;

procedure TWebEngineView.BeginFrameSelection(Document: TDocument);
begin
  if Document = FSelectionDocument then
    Exit;
  EndFrameSelection;
  ClearSelection;
  Document.Retain;
  FSelectionDocument := Document;
end;

procedure TWebEngineView.EndFrameSelection;
var
  Had: Boolean;
begin
  if FSelectionDocument = nil then
    Exit;
  Had := (FFrameSelectionLayout <> nil) and FFrameSelection.HasSelection;
  FFrameSelection.Attach(nil, nil, nil);
  FFrameSelectionLayout := nil;
  FFrameSelectionPainter := nil;
  FSelectionDocument.Release;
  FSelectionDocument := nil;
  if Had then
  begin
    InvalidateViewport;
    SelectionChanged;
  end;
end;

function TWebEngineView.FrameTextPositionAt(X, Y: LongInt): TTextPosition;
var
  OriginX, OriginY: Single;
  FrameLayout: TDocumentLayout;
  View: TTextViewport;
begin
  Result := TextPosition(-1, 0);
  if (FLayout <> nil) and FLayout.NeedsUpdate then
    UpdateLayout;
  if not FrameSelectionPlace(OriginX, OriginY, FrameLayout) then
    Exit;
  View := ViewportOfLayout(FrameLayout);
  Result := FFrameSelection.PositionAt(X / DeviceScale - OriginX + View.ScrollX,
    Y / DeviceScale - OriginY + View.ScrollY, View);
end;

{ A press in a frame's document at the view point (pixels). }
procedure TWebEngineView.PressInFrameText(Document: TDocument; X, Y: LongInt);
var
  Position: TTextPosition;
  SelectionMoved: Boolean;
begin
  BeginFrameSelection(Document);
  Position := FrameTextPositionAt(X, Y);
  FSelecting := False;
  if Position.Run < 0 then
  begin
    if FFrameSelection.Clear then
      InvalidateViewport;
    Exit;
  end;
  if FClickCount = 2 then
    SelectionMoved := FFrameSelection.SelectWordAt(Position)
  else if FClickCount >= 3 then
    SelectionMoved := FFrameSelection.SelectLineAt(Position)
  else
  begin
    FSelecting := True;
    SelectionMoved := FFrameSelection.Select(Position, Position);
  end;
  if SelectionMoved then
  begin
    InvalidateViewport;
    SelectionChanged;
  end;
end;

function TWebEngineView.ExtendFrameSelectionTo(X, Y: LongInt): Boolean;
var
  Focus: TTextPosition;
begin
  Result := FSelectionDocument <> nil;
  if not Result then
    Exit;
  Focus := FrameTextPositionAt(X, Y);
  if (Focus.Run >= 0) and FFrameSelection.Extend(Focus) then
  begin
    InvalidateViewport;
    SelectionChanged;
  end;
end;

{ The frame's selection, inside the frame's viewport on the screen. }
procedure TWebEngineView.PaintFrameSelection(var Canvas: TCanvas);
var
  OriginX, OriginY: Single;
  FrameLayout: TDocumentLayout;
  View: TTextViewport;
  Rectangles: TTextRectangleArray;
  Index: Integer;
  Scale, OffsetX, OffsetY: Double;
  Area, Clip: TRectangle;
  Color: LongWord;
begin
  if not FrameSelectionPlace(OriginX, OriginY, FrameLayout) or not FFrameSelection.HasSelection then
    Exit;
  View := ViewportOfLayout(FrameLayout);
  Rectangles := FFrameSelection.Rectangles(View);
  Scale := DeviceScale;
  Clip.Left := Floor(OriginX * Scale);
  Clip.Top := Floor(OriginY * Scale);
  Clip.Right := Ceil((OriginX + View.Width) * Scale);
  Clip.Bottom := Ceil((OriginY + View.Height) * Scale);
  Color := WithAlpha(Theme.Selection, SelectionAlpha);
  for Index := 0 to High(Rectangles) do
  begin
    OffsetX := OriginX - View.ScrollX;
    OffsetY := OriginY - View.ScrollY;
    if Rectangles[Index].Fixed then
    begin
      OffsetX := OriginX;
      OffsetY := OriginY;
    end;
    Area.Left := Max(Clip.Left, Floor((Rectangles[Index].X + OffsetX) * Scale));
    Area.Top := Max(Clip.Top, Floor((Rectangles[Index].Y + OffsetY) * Scale));
    Area.Right := Min(Clip.Right, Ceil((Rectangles[Index].X + Rectangles[Index].Width + OffsetX) * Scale));
    Area.Bottom := Min(Clip.Bottom, Ceil((Rectangles[Index].Y + Rectangles[Index].Height + OffsetY) * Scale));
    if (Area.Right > Area.Left) and (Area.Bottom > Area.Top) then
      FillRectangle(Canvas, Area, Color);
  end;
end;
