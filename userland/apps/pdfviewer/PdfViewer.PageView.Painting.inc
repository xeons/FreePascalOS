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
}

{
  TPdfPageView's painting (included by PdfViewer.PageView): the
  background, each page in view (its raster, a stretched one at another
  zoom, or a white placeholder), then the find highlights and the
  selection over it.
}

const
  PageBorderColor = $FFB4B8C0;
  PlaceholderBorderColor = $FFD6D9DE;
  ShadowColor = $30000000;
  MatchFill = $66FFD21F;
  CurrentMatchFill = $8CFF8A00;
  CurrentMatchOutline = $FFD05A00;

function RasterSurface(Raster: TPdfRaster): TSurface;
begin
  Result := SurfaceOnPixels(@Raster.Pixels[0], Raster.Width, Raster.Height, Raster.Width * 4);
end;

procedure TPdfPageView.PaintPage(var Canvas: TCanvas; Index: LongInt; const Box: TRectangle);
var
  Entry: TCachedPage;
  Surface: TSurface;
begin
  { A soft shadow below and to the right, then the page. }
  FillRectangle(Canvas, OffsetRectangle(Box, Scaled(2), Scaled(2)), ShadowColor);
  Entry := FCache.Find(RenderRequest(Index, FScale, FRotation, False));
  if (Entry <> nil) and (Entry.Raster <> nil) then
  begin
    FCache.Touch(Entry);
    Surface := RasterSurface(Entry.Raster);
    DrawSurface(Canvas, Surface, SurfaceBounds(Surface), Box.Left, Box.Top, False, 255);
    DrawRectangleOutline(Canvas, InflateRectangle(Box, 1), PageBorderColor);
    Exit;
  end;
  FillRectangle(Canvas, Box, ColorWhite);
  if (Entry = nil) or not Entry.Failed then
  begin
    { Another zoom's raster, stretched, until this one is ready. }
    Entry := FCache.FindNearest(Index, FRotation, FScale);
    if Entry <> nil then
    begin
      FCache.Touch(Entry);
      Surface := RasterSurface(Entry.Raster);
      DrawSurfaceScaled(Canvas, Surface, SurfaceBounds(Surface), Box, False);
      DrawRectangleOutline(Canvas, InflateRectangle(Box, 1), PageBorderColor);
      Exit;
    end;
  end;
  DrawRectangleOutline(Canvas, InflateRectangle(Box, 1), PlaceholderBorderColor);
end;

{ Characters First to Last highlighted, a box per run of characters on
  one line (so overlapping glyph boxes are not filled twice). }
procedure TPdfPageView.PaintCharacterRuns(var Canvas: TCanvas; PageText: TPdfPageText; const Mapping: TPageMapping;
  First, Last: LongInt; Fill, Outline: LongWord);
var
  Index: LongInt;
  Run, Box: TRectangle;
  HaveRun: Boolean;
  Character: TTextCharacter;

  procedure Flush;
  begin
    if not HaveRun then
      Exit;
    FillRectangle(Canvas, Run, Fill);
    if Outline <> 0 then
      DrawRectangleOutline(Canvas, InflateRectangle(Run, 1), Outline);
    HaveRun := False;
  end;

begin
  HaveRun := False;
  Run := MakeRectangle(0, 0, 0, 0);
  First := Max(First, 0);
  Last := Min(Last, PageText.Count - 1);
  for Index := First to Last do
  begin
    Character := PageText[Index];
    if Character.Text = #10 then
    begin
      Flush;
      Continue;
    end;
    Box := TextQuadToView(Mapping, Character.Quad);
    if RectangleIsEmpty(Box) then
      Continue;
    if HaveRun and (Abs(Box.Top - Run.Top) <= Max(2, RectangleHeight(Run) div 3)) and
       (Abs(Box.Bottom - Run.Bottom) <= Max(2, RectangleHeight(Run) div 3)) and
       (Box.Left <= Run.Right + RectangleHeight(Run)) and (Box.Right >= Run.Left) then
    begin
      Run.Left := Min(Run.Left, Box.Left);
      Run.Right := Max(Run.Right, Box.Right);
      Run.Top := Min(Run.Top, Box.Top);
      Run.Bottom := Max(Run.Bottom, Box.Bottom);
    end
    else
    begin
      Flush;
      Run := Box;
      HaveRun := True;
    end;
  end;
  Flush;
end;

procedure TPdfPageView.PaintHighlights(var Canvas: TCanvas; Index: LongInt);
var
  PageText: TPdfPageText;
  Matches: TTextMatches;
  Mapping: TPageMapping;
  Item: LongInt;
  IsCurrent: Boolean;
begin
  if FTexts = nil then
    Exit;
  Mapping := MappingOf(Index);
  if FTexts.Query <> '' then
  begin
    Matches := FTexts.MatchesOf(Index);
    if Length(Matches) > 0 then
    begin
      PageText := FTexts.TextOf(Index);
      for Item := 0 to High(Matches) do
      begin
        IsCurrent := (FTexts.CurrentPage = Index) and (FTexts.CurrentIndex = Item);
        if IsCurrent then
          PaintCharacterRuns(Canvas, PageText, Mapping, Matches[Item].First, Matches[Item].Last, CurrentMatchFill,
            CurrentMatchOutline)
        else
          PaintCharacterRuns(Canvas, PageText, Mapping, Matches[Item].First, Matches[Item].Last, MatchFill, 0);
      end;
    end;
  end;
  if HasSelection and (FSelectionPage = Index) then
  begin
    PageText := FTexts.TextOf(Index);
    if PageText <> nil then
      PaintCharacterRuns(Canvas, PageText, Mapping, Min(FSelectionAnchor, FSelectionEnd),
        Max(FSelectionAnchor, FSelectionEnd), WithAlpha(Theme.Selection, $70), 0);
  end;
end;

procedure TPdfPageView.Paint(var Canvas: TCanvas);
var
  Index: LongInt;
  View, Box, Common: TRectangle;
  Inner: TCanvas;
begin
  View := MakeRectangle(0, 0, FViewWidth, FViewHeight);
  FillRectangle(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)),
    MixColors(Theme.Face, Theme.Shadow, 70));
  if (FDocument = nil) or (FCache = nil) then
    Exit;
  FCache.BeginPaint;
  Inner := Canvas;
  NarrowCanvasClip(Inner, View);
  for Index := 0 to High(FArrangement.Pages) do
  begin
    if RectangleIsEmpty(FArrangement.Pages[Index]) then
      Continue;
    Box := PageBox(Index);
    if not IntersectRectangles(InflateRectangle(Box, Scaled(3)), View, Common) then
      Continue;
    PaintPage(Inner, Index, Box);
    PaintHighlights(Inner, Index);
  end;
end;
