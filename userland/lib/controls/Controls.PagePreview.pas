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
  A picture of a printed page, as the Page Setup dialog shows it: the
  sheet in proportion (turned for landscape) with a soft shadow, the
  margins as dotted lines, grey lines of text in the box they leave,
  and a short line in the header's and the footer's place when there is
  one. It follows every change of the setup (ShowPage) at once.

  A sheet is always white with dark text, whatever the theme: it is
  paper.
}
unit Controls.PagePreview;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Configuration.PageSetup,
  Controls.Base;

type
  TPagePreview = class(TControl)
  private
    FGeometry: TPageGeometry;
    FHasHeader: Boolean;
    FHasFooter: Boolean;
    FShowsMargins: Boolean;
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    constructor Create(AParent: TControl); override;
    procedure ShowPage(constref Geometry: TPageGeometry; HasHeader, HasFooter: Boolean);
    property Geometry: TPageGeometry read FGeometry;
    { The margins' dotted lines (True unless set). }
    property ShowsMargins: Boolean read FShowsMargins write FShowsMargins;
  end;

implementation

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.SmoothRoundedRectangles,
  Windowing.Theme,
  Windowing.Connection;

const
  PaperColor = TColor($FFFFFFFF);
  PaperEdge = TColor($FF8C8C8C);
  TextLineColor = TColor($FFB4B4B4);
  MarginColor = TColor($FF7FA7D9);

constructor TPagePreview.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := False;
  FShowsMargins := True;
  FGeometry.Width := 595;
  FGeometry.Height := 842;
end;

procedure TPagePreview.ShowPage(constref Geometry: TPageGeometry; HasHeader, HasFooter: Boolean);
begin
  FGeometry := Geometry;
  FHasHeader := HasHeader;
  FHasFooter := HasFooter;
  Invalidate;
end;

procedure DrawDottedHorizontal(var Canvas: TCanvas; Left, Right, Y: LongInt; Color: TColor);
var
  X: LongInt;
begin
  X := Left;
  while X <= Right do
  begin
    DrawPixel(Canvas, X, Y, Color);
    Inc(X, 2);
  end;
end;

procedure DrawDottedVertical(var Canvas: TCanvas; X, Top, Bottom: LongInt; Color: TColor);
var
  Y: LongInt;
begin
  Y := Top;
  while Y <= Bottom do
  begin
    DrawPixel(Canvas, X, Y, Color);
    Inc(Y, 2);
  end;
end;

procedure TPagePreview.Paint(var Canvas: TCanvas);
var
  BoxWidth, BoxHeight: LongInt;
  Scale: Double;
  Sheet, Shadow, Inner: TRectangle;
  SheetWidth, SheetHeight: LongInt;
  Left, Top, Right, Bottom, Y, LineGap, LineRight, Line: LongInt;
  Room: LongInt;
begin
  BoxWidth := RectangleWidth(PixelBounds);
  BoxHeight := RectangleHeight(PixelBounds);
  Room := Scaled(8);
  if (FGeometry.Width <= 0) or (FGeometry.Height <= 0) or (BoxWidth <= 2 * Room) or (BoxHeight <= 2 * Room) then
    Exit;
  Scale := (BoxWidth - 2 * Room) / FGeometry.Width;
  if (BoxHeight - 2 * Room) / FGeometry.Height < Scale then
    Scale := (BoxHeight - 2 * Room) / FGeometry.Height;
  SheetWidth := Round(FGeometry.Width * Scale);
  SheetHeight := Round(FGeometry.Height * Scale);
  Sheet := MakeRectangle((BoxWidth - SheetWidth) div 2, (BoxHeight - SheetHeight) div 2,
    (BoxWidth - SheetWidth) div 2 + SheetWidth, (BoxHeight - SheetHeight) div 2 + SheetHeight);
  { The shadow below and to the right, then the sheet. }
  Shadow := OffsetRectangle(Sheet, Scaled(3), Scaled(3));
  FillSmoothRoundedRectangle(Canvas, Shadow, Scaled(2), WithAlpha(Theme.ShadowColor, 90));
  FillRectangle(Canvas, Sheet, PaperColor);
  DrawRectangleOutline(Canvas, Sheet, PaperEdge);
  Left := Sheet.Left + Round(FGeometry.Margins.Left * Scale);
  Right := Sheet.Right - 1 - Round(FGeometry.Margins.Right * Scale);
  Top := Sheet.Top + Round(FGeometry.Margins.Top * Scale);
  Bottom := Sheet.Bottom - 1 - Round(FGeometry.Margins.Bottom * Scale);
  if (Right - Left < 4) or (Bottom - Top < 4) then
    Exit;
  Inner := MakeRectangle(Left, Top, Right + 1, Bottom + 1);
  { The text: grey lines in paragraphs of five, the last line of each
    shorter, a blank line between. }
  LineGap := Scaled(4);
  if LineGap < 3 then
    LineGap := 3;
  Line := 0;
  Y := Inner.Top + LineGap;
  while Y < Inner.Bottom - 1 do
  begin
    LineRight := Inner.Right - 2;
    if Line mod 6 = 4 then
      LineRight := Inner.Left + (Inner.Right - Inner.Left) * 3 div 5;
    if Line mod 6 <> 5 then
      DrawHorizontalLine(Canvas, Inner.Left + 1, LineRight, Y, TextLineColor);
    Inc(Line);
    Inc(Y, LineGap);
  end;
  { The header and footer go in the top and bottom margins. }
  if FHasHeader and (Top - Sheet.Top > 4) then
    DrawHorizontalLine(Canvas, (Sheet.Left + Sheet.Right) div 2 - SheetWidth div 6,
      (Sheet.Left + Sheet.Right) div 2 + SheetWidth div 6, (Sheet.Top + Top) div 2, TextLineColor);
  if FHasFooter and (Sheet.Bottom - Bottom > 4) then
    DrawHorizontalLine(Canvas, (Sheet.Left + Sheet.Right) div 2 - SheetWidth div 8,
      (Sheet.Left + Sheet.Right) div 2 + SheetWidth div 8, (Sheet.Bottom + Bottom) div 2, TextLineColor);
  if FShowsMargins then
  begin
    DrawDottedHorizontal(Canvas, Sheet.Left + 1, Sheet.Right - 2, Top, MarginColor);
    DrawDottedHorizontal(Canvas, Sheet.Left + 1, Sheet.Right - 2, Bottom, MarginColor);
    DrawDottedVertical(Canvas, Left, Sheet.Top + 1, Sheet.Bottom - 2, MarginColor);
    DrawDottedVertical(Canvas, Right, Sheet.Top + 1, Sheet.Bottom - 2, MarginColor);
  end;
end;

end.
