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
  Printing a picture, as XP's Paint does: the page setup's paper,
  orientation and margins, the picture scaled (Adjust to a percentage
  of its size, where 100% is its own resolution, 96 pixels an inch if
  it says none; or Fit to one page) and centred on the page across,
  down or both. A picture larger than the page at its scale goes over
  as many pages as it needs, across then down, each showing its part.

  The pages are written as a PDF (the system's printer), the picture
  embedded once.
}
unit Paint.Printing;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Image.Model,
  Configuration.PageSetup,
  Configuration.PageRanges;

type
  TPicturePrintLayout = record
    { Percent of the picture's size; 0: fitted to one page. }
    ScalePercent: LongInt;
    CenterAcross, CenterDown: Boolean;
  end;

  TPicturePrinter = class
  private
    FImage: TImage;
    FSetup: TPageSetup;
    FLayout: TPicturePrintLayout;
    FWidth, FHeight: Double;
    FPagesAcross, FPagesDown: LongInt;
    procedure Measure;
  public
    constructor Create(Image: TImage; constref Setup: TPageSetup; constref Layout: TPicturePrintLayout);
    function PageCount: LongInt;
    { The pages in Order (1-based, across then down) as a PDF. }
    function WritePdf(const Order: TPageNumbers; const Title: string): TBytes;
  end;

function DefaultPicturePrintLayout: TPicturePrintLayout;

implementation

uses
  Math,
  Drawing.Surfaces,
  Pdf.Writer,
  Pdf.WriterCanvas,
  Pdf.WriterImages;

const
  PointsPerPixelAt96 = 72 / 96;

function DefaultPicturePrintLayout: TPicturePrintLayout;
begin
  Result.ScalePercent := 100;
  Result.CenterAcross := False;
  Result.CenterDown := False;
end;

constructor TPicturePrinter.Create(Image: TImage; constref Setup: TPageSetup; constref Layout: TPicturePrintLayout);
begin
  inherited Create;
  FImage := Image;
  FSetup := Setup;
  FLayout := Layout;
  Measure;
end;

procedure TPicturePrinter.Measure;
var
  Geometry: TPageGeometry;
  Room: Double;
begin
  Geometry := PageGeometry(FSetup);
  FWidth := Max(1, FImage.Width) * PointsPerPixelAt96;
  FHeight := Max(1, FImage.Height) * PointsPerPixelAt96;
  if FLayout.ScalePercent <= 0 then
  begin
    { Fit to one page, keeping its shape. }
    Room := Min(PrintableWidth(Geometry) / FWidth, PrintableHeight(Geometry) / FHeight);
    FWidth := FWidth * Room;
    FHeight := FHeight * Room;
  end
  else
  begin
    FWidth := FWidth * FLayout.ScalePercent / 100;
    FHeight := FHeight * FLayout.ScalePercent / 100;
  end;
  FPagesAcross := Max(1, Ceil(FWidth / PrintableWidth(Geometry) - 0.001));
  FPagesDown := Max(1, Ceil(FHeight / PrintableHeight(Geometry) - 0.001));
end;

function TPicturePrinter.PageCount: LongInt;
begin
  Result := FPagesAcross * FPagesDown;
end;

function TPicturePrinter.WritePdf(const Order: TPageNumbers; const Title: string): TBytes;
var
  Writer: TPdfWriter;
  Canvas: TPdfCanvas;
  Picture: TPdfImage;
  Surface: TSurface;
  Geometry: TPageGeometry;
  Printed, Page, Column, Row: LongInt;
  BoxWidth, BoxHeight, Left, Top: Double;
begin
  Geometry := PageGeometry(FSetup);
  BoxWidth := PrintableWidth(Geometry);
  BoxHeight := PrintableHeight(Geometry);
  Surface.Pixels := FImage.Line(0);
  Surface.Width := FImage.Width;
  Surface.Height := FImage.Height;
  Surface.Stride := FImage.Width;
  Surface.OwnsPixels := False;
  Writer := TPdfWriter.Create;
  try
    Writer.Title := Title;
    Writer.Creator := 'Paint';
    Picture := Writer.AddImage(Surface, False);
    for Printed := 0 to High(Order) do
    begin
      Page := Order[Printed];
      if (Page < 1) or (Page > PageCount) then
        Continue;
      Column := (Page - 1) mod FPagesAcross;
      Row := (Page - 1) div FPagesAcross;
      { Where the whole picture lies on this page: centred when it fits
        and is asked to be, else from the page's corner. }
      Left := Geometry.Margins.Left - Column * BoxWidth;
      Top := Geometry.Margins.Top - Row * BoxHeight;
      if FLayout.CenterAcross and (FPagesAcross = 1) then
        Left := Geometry.Margins.Left + (BoxWidth - FWidth) / 2;
      if FLayout.CenterDown and (FPagesDown = 1) then
        Top := Geometry.Margins.Top + (BoxHeight - FHeight) / 2;
      Canvas := Writer.BeginPage(Geometry.Width, Geometry.Height);
      Canvas.SaveState;
      Canvas.ClipRectangle(Geometry.Margins.Left, Geometry.Margins.Top, BoxWidth, BoxHeight);
      Canvas.DrawImage(Picture, Left, Top, FWidth, FHeight);
      Canvas.RestoreState;
      Writer.EndPage;
    end;
    if Writer.PageCount = 0 then
    begin
      Writer.BeginPage(Geometry.Width, Geometry.Height);
      Writer.EndPage;
    end;
    Result := Writer.SaveToBytes;
  finally
    Writer.Free;
  end;
end;

end.
