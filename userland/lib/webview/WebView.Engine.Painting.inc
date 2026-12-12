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

{ WebView.Engine: painting through the backing surface. }

const
  SelectionAlpha = 110;
  InnerBarThickness = 6;

procedure TWebEngineView.InvalidateViewport;
begin
  Invalidate;
end;

{ What changed since the backing was painted goes into its dirty areas
  (WebView.ViewportBacking), and only that part of the view is shown
  again: a spinner or a shimmer of a loading placeholder repaints its
  own corner, a layout what looks different after it (nothing when that
  is out of view), a scroll the strip that came into view. While a
  layout waits for a later frame (LayoutDue) the display list stays as
  it is. }
procedure TWebEngineView.TakeLayoutDamage;
var
  Index: Integer;
  Whole, Part: TRectangle;
begin
  if (FLayout = nil) or (FPainter = nil) or (FBacking.Surface.Pixels = nil) then
    Exit;
  FBacking.Sync(FLayout, FPainter, DeviceScale, not FLayout.NeedsUpdate);
  Whole := MakeRectangle(0, 0, FBacking.Surface.Width, FBacking.Surface.Height);
  if FBacking.Shifted or ((FBacking.Dirty.Count = 1) and RectanglesAreEqual(FBacking.Dirty.Areas[0], Whole)) then
    InvalidateViewport
  else
  begin
    { The fixed and sticky layers are painted whole when anything
      changed. }
    if (FBacking.HasFixedLayer or (Length(FBacking.StickyLayers) > 0)) and (FBacking.Dirty.Count > 0) then
      InvalidateViewport;
    for Index := 0 to FBacking.Dirty.Count - 1 do
      if IntersectRectangles(FBacking.Dirty.Areas[Index], FBacking.ViewportArea, Part) then
        InvalidatePart(OffsetRectangle(Part, 0, -FBacking.Margin));
  end;
end;

{ The backing surface has the viewport's size (and the display port's
  margins); a new one is painted whole. }
procedure TWebEngineView.EnsureBacking;
begin
  FBacking.EnsureSize(ViewportPixelWidth, ViewportPixelHeight, FDisplayPortMargin);
end;

procedure TWebEngineView.PaintDisplayPort;
begin
  PaintBacking;
end;

{ Whether the list painted has fixed or sticky boxes (the list as built:
  what the picture shows). }
function TWebEngineView.PageHasFixedBoxes: Boolean;
var
  Index: Integer;
  List: TDisplayList;
begin
  if (FPainter = nil) or not FPainter.Built then
    Exit(False);
  if FFixedChecked and (FFixedCheckedVersion = FPainter.BuiltVersion) then
    Exit(FListHasFixed);
  List := FPainter.DisplayList;
  FListHasFixed := False;
  for Index := 0 to List.Count - 1 do
    if List.Items[Index].Kind in [diPushFixed, diPushSticky] then
    begin
      FListHasFixed := True;
      Break;
    end;
  FFixedChecked := True;
  FFixedCheckedVersion := FPainter.BuiltVersion;
  Result := FListHasFixed;
end;

{ Paints what is out of date into the backing surface. Painting never
  lays out: the layout is the frame's (as a refresh driver ticks); a
  paint meanwhile (a scroll) shows the last layout, and the frame that
  lays out paints what changed. }
procedure TWebEngineView.PaintBacking;
var
  BackingCanvas: TCanvas;
  Surface: TSurface;
begin
  EnsureBacking;
  Surface := FBacking.Surface;
  if Surface.Pixels = nil then
    Exit;
  if (FLayout = nil) or (FPainter = nil) then
  begin
    BeginCanvas(BackingCanvas, Surface);
    FillRectangle(BackingCanvas, MakeRectangle(0, 0, Surface.Width, Surface.Height), ColorWhite);
    FBacking.Invalidate;
    Exit;
  end;
  { Nothing of a render-blocked document shows yet: the pixels stay. }
  if not FSchedule.HasLaidOut and FSchedule.RenderBlocked(FDocument, GetTickCount64) then
  begin
    RequestFrame;
    Exit;
  end;
  { A layout due, or scroll events to queue (what the wheel, the keys
    or a script scrolled: TDocumentLayout.QueueRenderingEvents). }
  if FLayout.NeedsUpdate or FLayout.ScrollEventsPending then
    RequestFrame;
  { What it finds out of date now is painted now, and shown again (the
    parts outside what is being shown come with the next frame). }
  TakeLayoutDamage;
  { An animated image paused out of sight that this paint draws plays
    on (Web.Paint.AnimatedImages). }
  TakeAnimationResumed;
  FBacking.PaintDirty(FPainter);
  if TakeAnimationResumed then
    RequestFrame;
end;

procedure TWebEngineView.Paint(var Canvas: TCanvas);
var
  Overlay: TCanvas;
  Width, Height: LongInt;
  Corner: TRectangle;
  Started: QWord;
begin
  Started := GetTickCount64;
  { The square between the two scroll bars. }
  if FVerticalBar.Visible and FHorizontalBar.Visible then
  begin
    Width := RectangleWidth(PixelBounds);
    Height := RectangleHeight(PixelBounds);
    Corner := MakeRectangle(ViewportPixelWidth, ViewportPixelHeight, Width - ViewportPixelWidth,
      Height - ViewportPixelHeight);
    FillRectangle(Canvas, Corner, Theme.Face);
  end;
  PaintBacking;
  if FBacking.Surface.Pixels <> nil then
  begin
    DrawSurface(Canvas, FBacking.Surface, FBacking.ViewportArea, 0, 0, False, AlphaOpaque);
    FBacking.DrawStickyLayers(Canvas, 0);
    if FBacking.HasFixedLayer then
      DrawSurface(Canvas, FBacking.FixedLayer, MakeRectangle(0, 0, FBacking.FixedLayer.Width,
        FBacking.FixedLayer.Height), 0, 0, True, AlphaOpaque);
  end;
  { The overlays stay within the viewport, on a canvas of their own
    (the one given goes on to the scroll bars). }
  Overlay := Canvas;
  CopyRegion(Canvas.Clip, Overlay.Clip);
  NarrowCanvasClip(Overlay, MakeRectangle(0, 0, ViewportPixelWidth, ViewportPixelHeight));
  PaintSelection(Overlay);
  PaintCaret(Overlay);
  PaintInnerScrollBars(Overlay);
  FPaintCost := GetTickCount64 - Started;
end;

procedure TWebEngineView.PaintSelection(var Canvas: TCanvas);
begin
  if FLayout = nil then
    Exit;
  { The index as the layout is now (the backing was painted from it). }
  FSelection.Refresh;
  PaintFindHighlights(Canvas);
  PaintTextRectangles(Canvas, FSelection.Rectangles(TextViewport), WithAlpha(Theme.Selection, SelectionAlpha));
  PaintFrameSelection(Canvas);
end;

{ Where the text before Offset (UTF-16 code units) of a field's value
  ends: its line (a text area's lines; 0 in a field) and how far along
  that line it is (CSS px). }
procedure FieldTextPlace(const Value: string; Offset: Integer; Kind: TFormControlKind; Font: TTextFont;
  out LineIndex: Integer; out X: Single);
var
  Before: string;
  Index: Integer;
begin
  Before := Copy(Value, 1, ByteIndexOfUtf16(Value, Offset) - 1);
  LineIndex := 0;
  if Kind = FormControlTextArea then
  begin
    for Index := 1 to Length(Before) do
      if Before[Index] = #10 then
        Inc(LineIndex);
    if LastDelimiter(#10, Before) > 0 then
      Before := Copy(Before, LastDelimiter(#10, Before) + 1, MaxInt);
  end
  else if Kind = FormControlPassword then
    Before := StringOfChar('*', Utf16CountOf(Before));
  X := 0;
  if Before <> '' then
    X := Font.MeasureText(Before, 1, Length(Before));
end;

{ A text field with the focus shows its selection, or its caret where
  the selection is collapsed (on its line in a text area). }
procedure TWebEngineView.PaintCaret(var Canvas: TCanvas);
var
  Box: TLayoutBox;
  BoxX, BoxY, LineHeight, StartX, EndX, CaretX, Left, Right: Single;
  ScrollX, ScrollY: Single;
  Scale: Double;
  Value, Direction: string;
  Font: TTextFont;
  Kind: TFormControlKind;
  Start, Finish, Caret, StartLine, EndLine, CaretLine, Line: Integer;
  ComposedStart, ComposedEnd: Integer;
  TargetLayout: TDocumentLayout;
  OriginX, OriginY: Single;

  { The top of a line of the text (CSS px, the box's content): where the
    painter puts it (Web.Paint.Raster's DrawControlText): a field's line
    centred in its content box, a text area's lines from its top. }
  function LineTop(Index: Integer): Single;
  begin
    if Kind = FormControlTextArea then
      Result := Index * LineHeight
    else
      Result := Max(0, (Box.ContentHeight - LineHeight) / 2);
  end;

  function DeviceRectangle(LeftX, Top, RightX, Bottom: Single): TRectangle;
  begin
    Result.Left := Round((BoxX + Box.ContentLeft + LeftX - ScrollX) * Scale);
    Result.Top := Round((BoxY + Box.ContentTop + Top - ScrollY) * Scale);
    Result.Right := Round((BoxX + Box.ContentLeft + RightX - ScrollX) * Scale);
    Result.Bottom := Round((BoxY + Box.ContentTop + Bottom - ScrollY) * Scale);
  end;

var
  Bar: TRectangle;
begin
  if (FLayout = nil) or (FFocusedElement = nil) or not Focused then
    Exit;
  Kind := FormControlKindOf(FFocusedElement);
  if not (Kind in [FormControlText, FormControlPassword, FormControlTextArea]) then
    Exit;
  { A field in a frame: its document's layout, at its frame's place. }
  if not DocumentViewportOrigin(FLayout, FFocusedElement.NodeDocument, OriginX, OriginY, TargetLayout) then
    Exit;
  Box := TargetLayout.BoxOf(FFocusedElement);
  if Box = nil then
    Exit;
  Box.AbsolutePosition(BoxX, BoxY);
  Value := ControlValue(FFocusedElement);
  GetTextSelection(FFocusedElement, Start, Finish, Direction);
  Font := TextFontOf(Box.Style);
  LineHeight := Font.Ascent + Font.Descent;
  TargetLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  ScrollX := ScrollX - OriginX;
  ScrollY := ScrollY - OriginY;
  Scale := DeviceScale;
  { Text being composed (WebView.Composition): underlined. }
  if FComposition.Range(FFocusedElement, ComposedStart, ComposedEnd) then
  begin
    FieldTextPlace(Value, ComposedStart, Kind, Font, StartLine, StartX);
    FieldTextPlace(Value, ComposedEnd, Kind, Font, EndLine, EndX);
    for Line := StartLine to EndLine do
    begin
      if Line = StartLine then
        Left := StartX
      else
        Left := 0;
      if Line = EndLine then
        Right := EndX
      else
        Right := Box.ContentWidth;
      Left := Min(Left, Box.ContentWidth);
      Right := Min(Right, Box.ContentWidth);
      Bar := DeviceRectangle(Left, LineTop(Line), Right, LineTop(Line) + Min(Box.ContentHeight, LineHeight));
      FillRectangle(Canvas, MakeRectangle(Bar.Left, Bar.Bottom - Max(1, Round(Scale)), Max(1, Bar.Right - Bar.Left),
        Max(1, Round(Scale))), ColorBlack);
    end;
  end;
  if Start <> Finish then
  begin
    FieldTextPlace(Value, Start, Kind, Font, StartLine, StartX);
    FieldTextPlace(Value, Finish, Kind, Font, EndLine, EndX);
    for Line := StartLine to EndLine do
    begin
      if Line = StartLine then
        Left := StartX
      else
        Left := 0;
      if Line = EndLine then
        Right := EndX
      else
        { A whole line between: to the box's edge. }
        Right := Box.ContentWidth;
      Left := Min(Left, Box.ContentWidth);
      Right := Min(Right, Box.ContentWidth);
      if Right <= Left then
        Right := Left + 1 / Scale;
      FillRectangle(Canvas, DeviceRectangle(Left, LineTop(Line), Right, LineTop(Line) +
        Min(Box.ContentHeight, LineHeight)), WithAlpha(Theme.Selection, SelectionAlpha));
    end;
    Exit;
  end;
  if Direction = 'backward' then
    Caret := Start
  else
    Caret := Finish;
  FieldTextPlace(Value, Caret, Kind, Font, CaretLine, CaretX);
  Bar := DeviceRectangle(Min(CaretX, Box.ContentWidth), LineTop(CaretLine), Min(CaretX, Box.ContentWidth),
    LineTop(CaretLine) + Min(Box.ContentHeight, LineHeight));
  FillRectangle(Canvas, MakeRectangle(Bar.Left, Bar.Top, Max(1, Round(Scale)), Max(1, Bar.Bottom - Bar.Top)),
    ColorBlack);
end;

{ Whether what is at the viewport point (CSS px) is Container or inside
  it: a bar under something painted over its container (a pop-up, a
  menu) is not drawn over that. }
function TWebEngineView.ShowsAt(Container: TNode; X, Y: Single): Boolean;
var
  Node: TNode;
begin
  Result := False;
  if (FPainter = nil) or (Container = nil) then
    Exit;
  Node := FPainter.HitTest(X, Y).Element;
  while Node <> nil do
  begin
    if Node = Container then
      Exit(True);
    Node := Node.ParentNode;
  end;
end;

{ Scroll containers inside the page show a thin bar of the theme's
  colours along their right (and bottom) edge. }
