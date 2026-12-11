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
  A display list drawn into a PDF page (libpdf's writer), one page slice
  at a time, in vectors where PDF has them:

  - rectangles (rounded with their elliptical corners), borders (solid,
    double, dashed and dotted sides; the others as solid), clips
    (rounded ones as paths), 2D transforms, opacity (multiplied into
    the colours of what the group draws), fixed boxes (on every page);
  - text as the glyphs layout placed, in the faces layout chose: a
    system face embedded from its file (subset), a web font from its
    outlines, so the text can be selected and searched;
  - images (a vector image rendered at twice its size), tiled
    backgrounds;
  - links as link annotations over their text and images.

  What PDF cannot draw the same way (gradients, box shadows, form
  controls and their text, frames, masks, filters) is drawn by the
  page's own raster (Web.Paint.Raster) at 2 device pixels per CSS pixel
  and put in as an image. With backgrounds off, rectangles, gradients,
  shadows and background images are left out (the page is white).
}
unit WebView.PrintPdf;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Web.Dom,
  Web.Paint.DisplayList,
  Pdf.Writer,
  Pdf.WriterCanvas,
  Pdf.WriterFonts,
  Pdf.WriterImages;

type
  { One document's PDF drawing: the faces and images it embedded are
    kept across its pages. }
  TDisplayListPdf = class
  private
    FWriter: TPdfWriter;
    FFaces: TList;
    FFonts: TList;
    FImageSources: TList;
    FImages: TList;
    FBaseUrl: string;

    function ImageFor(Image: TObject; WidthCss, HeightCss: Single): TPdfImage;
  public
    { Backgrounds (rectangles, gradients, shadows, background images). }
    PrintBackgrounds: Boolean;
    { The PDF font of a TFontFaceEntry (embedded once). }
    function FontFor(Face: TObject): TPdfWriterFont;
    constructor Create(Writer: TPdfWriter; const BaseUrl: string);
    destructor Destroy; override;
    { Draws List's slice from SliceTop (document CSS px) SliceHeight high
      on Canvas, whose user space must already map document CSS px of
      the slice's top left to the page (scaled to points and moved to
      the margins: Scale points per CSS px, at OriginX, OriginY points).
      Fixed boxes are drawn where the viewport shows them, on every
      page. }
    procedure DrawSlice(List: TDisplayList; Canvas: TPdfCanvas; SliceTop, SliceWidth, SliceHeight, Scale,
      OriginX, OriginY: Double);
  end;

{ The UTF-8 bytes of a code point. }
function Utf8OfCodePoint(CodePoint: LongWord): string;

implementation

uses
  SysUtils,
  Math,
  Drawing.Colors,
  Drawing.Surfaces,
  Drawing.Rectangles,
  Drawing.Rasterizer,
  Drawing.SmoothRoundedRectangles,
  Css.Keywords,
  Css.TransformMatrices,
  Image.Model,
  Image.Surfaces,
  Image.Scalable,
  Font.Outlines,
  Url.Records,
  Url.Parser,
  Web.Atoms,
  Web.Layout.Boxes,
  Web.Text.Fonts,
  Web.Text.FontInstances,
  Web.Paint.GroupExtents,
  Web.Paint.Raster;

const
  { Device pixels per CSS pixel for what is drawn as an image. }
  RasterScale = 2;
  MaximumRasterSide = 4096;
  MaximumTiles = 400;
  { Bezier circle constant. }
  Kappa = 0.5522847498;

type
  PCssMatrix2D = ^TCssMatrix2D;

  TSliceState = record
    List: TDisplayList;
    Canvas: TPdfCanvas;
    SliceTop, SliceBottom, SliceWidth: Double;
    { Points per CSS px and the page origin, for link annotations. }
    Scale, OriginX, OriginY: Double;
    { The opacity groups' product, 0..255. }
    Opacities: array of Byte;
    OpacityDepth: Integer;
    { Inside a fixed group: no page offset (FixedDepth > 0). }
    FixedDepth: Integer;
    Glyphs: TPlacedGlyphArray;
    LastLinkUrl: string;
    LastLinkLeft, LastLinkTop, LastLinkRight, LastLinkBottom: Double;
  end;

function Utf8OfCodePoint(CodePoint: LongWord): string;
begin
  if (CodePoint > $10FFFF) or ((CodePoint >= $D800) and (CodePoint <= $DFFF)) then
    CodePoint := $FFFD;
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

function ReadFileBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Result, Stream.Size);
      if Length(Result) > 0 then
        Stream.ReadBuffer(Result[0], Length(Result));
    finally
      Stream.Free;
    end;
  except
    on EStreamError do
      Result := nil;
  end;
end;

constructor TDisplayListPdf.Create(Writer: TPdfWriter; const BaseUrl: string);
begin
  inherited Create;
  FWriter := Writer;
  FBaseUrl := BaseUrl;
  FFaces := TList.Create;
  FFonts := TList.Create;
  FImageSources := TList.Create;
  FImages := TList.Create;
  PrintBackgrounds := True;
end;

destructor TDisplayListPdf.Destroy;
begin
  FFaces.Free;
  FFonts.Free;
  FImageSources.Free;
  FImages.Free;
  inherited Destroy;
end;

function TDisplayListPdf.FontFor(Face: TObject): TPdfWriterFont;
var
  Index: Integer;
  Entry: TFontFaceEntry;
  Data: TBytes;
begin
  Index := FFaces.IndexOf(Face);
  if Index >= 0 then
    Exit(TPdfWriterFont(FFonts[Index]));
  Entry := TFontFaceEntry(Face);
  Result := nil;
  if Entry.Path <> '' then
  begin
    Data := ReadFileBytes(Entry.Path);
    if Length(Data) > 0 then
      Result := FWriter.AddFont(Data, Entry.FaceIndex);
  end;
  if (Result = nil) and (Entry.Font <> nil) then
    Result := FWriter.AddOutlineFont(Entry.Font);
  FFaces.Add(Face);
  FFonts.Add(Result);
end;

function TDisplayListPdf.ImageFor(Image: TObject; WidthCss, HeightCss: Single): TPdfImage;
var
  Index: Integer;
  Source: TImage;
  Rendered: TImage;
  Width, Height: LongInt;
begin
  Source := TImage(Image);
  if not (Source is TScalableImage) then
  begin
    Index := FImageSources.IndexOf(Image);
    if Index >= 0 then
      Exit(TPdfImage(FImages[Index]));
    Result := FWriter.AddImage(ImageSurface(Source));
    FImageSources.Add(Image);
    FImages.Add(Result);
    Exit;
  end;
  { A vector image drawn at the size shown, twice over. }
  Width := Min(MaximumRasterSide, Max(1, Round(WidthCss * RasterScale)));
  Height := Min(MaximumRasterSide, Max(1, Round(HeightCss * RasterScale)));
  Rendered := TScalableImage(Source).RenderedAt(Width, Height);
  if Rendered = nil then
    Exit(nil);
  Result := FWriter.AddImage(ImageSurface(Rendered));
end;

{ ---- state ---- }

function CurrentOpacity(constref State: TSliceState): Byte;
begin
  if State.OpacityDepth = 0 then
    Result := 255
  else
    Result := State.Opacities[State.OpacityDepth - 1];
end;

function Faded(constref State: TSliceState; Color: TColor): TColor;
begin
  if CurrentOpacity(State) = 255 then
    Result := Color
  else
    Result := FadeColor(Color, CurrentOpacity(State));
end;

procedure PushOpacity(var State: TSliceState; Value: Single);
var
  Opacity: Byte;
begin
  Opacity := Round(Max(0, Min(1, Value)) * CurrentOpacity(State));
  if State.OpacityDepth >= Length(State.Opacities) then
    SetLength(State.Opacities, State.OpacityDepth * 2 + 8);
  State.Opacities[State.OpacityDepth] := Opacity;
  Inc(State.OpacityDepth);
end;

procedure PopOpacity(var State: TSliceState);
begin
  if State.OpacityDepth > 0 then
    Dec(State.OpacityDepth);
end;

{ ---- paths ---- }

procedure AddRoundedRectangle(Canvas: TPdfCanvas; X, Y, Width, Height: Double; Radii: TCornerRadii);
var
  Right, Bottom: Double;
begin
  FitCornerRadii(Radii, Width, Height);
  Right := X + Width;
  Bottom := Y + Height;
  { Corners: top left, top right, bottom right, bottom left. }
  Canvas.MoveTo(X + Radii[0].X, Y);
  Canvas.LineTo(Right - Radii[1].X, Y);
  if (Radii[1].X > 0) and (Radii[1].Y > 0) then
    Canvas.CurveTo(Right - Radii[1].X * (1 - Kappa), Y, Right, Y + Radii[1].Y * (1 - Kappa), Right, Y + Radii[1].Y);
  Canvas.LineTo(Right, Bottom - Radii[2].Y);
  if (Radii[2].X > 0) and (Radii[2].Y > 0) then
    Canvas.CurveTo(Right, Bottom - Radii[2].Y * (1 - Kappa), Right - Radii[2].X * (1 - Kappa), Bottom,
      Right - Radii[2].X, Bottom);
  Canvas.LineTo(X + Radii[3].X, Bottom);
  if (Radii[3].X > 0) and (Radii[3].Y > 0) then
    Canvas.CurveTo(X + Radii[3].X * (1 - Kappa), Bottom, X, Bottom - Radii[3].Y * (1 - Kappa), X,
      Bottom - Radii[3].Y);
  Canvas.LineTo(X, Y + Radii[0].Y);
  if (Radii[0].X > 0) and (Radii[0].Y > 0) then
    Canvas.CurveTo(X, Y + Radii[0].Y * (1 - Kappa), X + Radii[0].X * (1 - Kappa), Y, X + Radii[0].X, Y);
  Canvas.ClosePath;
end;

procedure AddBoxPath(constref State: TSliceState; X, Y, Width, Height: Double; RadiiIndex: Integer);
begin
  if (RadiiIndex >= 0) and (RadiiIndex < State.List.RadiusCount) then
    AddRoundedRectangle(State.Canvas, X, Y, Width, Height, State.List.Radii[RadiiIndex])
  else
    State.Canvas.Rectangle(X, Y, Width, Height);
end;

{ ---- what the raster draws ---- }

{ Items First..Last of the list drawn by the raster over transparent
  pixels, for the rectangle given (document CSS px), put in as an image
  there. }
procedure DrawRasterized(Owner: TDisplayListPdf; var State: TSliceState; First, Last: Integer;
  X, Y, Width, Height: Double);
var
  Part: TDisplayList;
  Surface: TSurface;
  View: TRasterView;
  PixelWidth, PixelHeight: LongInt;
  Top, Bottom: Double;
  Image: TPdfImage;
begin
  { Only what the slice shows (fixed items: wherever they are). }
  Top := Y;
  Bottom := Y + Height;
  if State.FixedDepth = 0 then
  begin
    Top := Max(Top, State.SliceTop);
    Bottom := Min(Bottom, State.SliceBottom);
  end;
  if (Width <= 0) or (Bottom <= Top) then
    Exit;
  PixelWidth := Min(MaximumRasterSide, Max(1, Ceil(Width * RasterScale)));
  PixelHeight := Min(MaximumRasterSide, Max(1, Ceil((Bottom - Top) * RasterScale)));
  if not CreateSurface(Surface, PixelWidth, PixelHeight, 0) then
    Exit;
  Part := TDisplayList.Create;
  try
    Part.Clear;
    Part.AppendRange(State.List, First, Last - First + 1);
    Part.CanvasColor := 0;
    View := Default(TRasterView);
    View.ScrollX := X;
    View.ScrollY := Top;
    View.Scale := PixelWidth / Width;
    View.ViewportWidth := Width;
    View.ViewportHeight := Bottom - Top;
    View.Damage := MakeRectangle(0, 0, PixelWidth, PixelHeight);
    View.Layers := rlAll;
    RasterizeDisplayList(Part, Surface, View);
    Image := Owner.FWriter.AddImage(Surface);
    if Image <> nil then
    begin
      State.Canvas.SetFillColor(ArgbColor(CurrentOpacity(State), 0, 0, 0));
      State.Canvas.DrawImage(Image, X, Top, Width, Bottom - Top);
    end;
  finally
    Part.Free;
    FreeSurface(Surface);
  end;
end;

{ ---- items ---- }

procedure DrawRectangle(var State: TSliceState; const Item: TDisplayItem);
begin
  if (Item.Color shr 24) = 0 then
    Exit;
  State.Canvas.SetFillColor(Faded(State, Item.Color));
  AddBoxPath(State, Item.X, Item.Y, Item.Width, Item.Height, Item.Index);
  State.Canvas.Fill;
end;

{ One side of a border as the trapezoid between its outer and inner
  edges, at a fraction (From..Upto, 0 outer, 1 inner) of its width. }
procedure FillBorderSide(Canvas: TPdfCanvas; Side: Integer; X, Y, Width, Height: Double;
  const Widths: array of Single; From, Upto: Double);
var
  OuterLeft, OuterTop, OuterRight, OuterBottom, InnerLeft, InnerTop, InnerRight, InnerBottom: Double;

  procedure Edges(Fraction: Double; out Left, Top, Right, Bottom: Double);
  begin
    Left := X + Widths[3] * Fraction;
    Top := Y + Widths[0] * Fraction;
    Right := X + Width - Widths[1] * Fraction;
    Bottom := Y + Height - Widths[2] * Fraction;
  end;

begin
  Edges(From, OuterLeft, OuterTop, OuterRight, OuterBottom);
  Edges(Upto, InnerLeft, InnerTop, InnerRight, InnerBottom);
  case Side of
    0:
      begin
        Canvas.MoveTo(OuterLeft, OuterTop);
        Canvas.LineTo(OuterRight, OuterTop);
        Canvas.LineTo(InnerRight, InnerTop);
        Canvas.LineTo(InnerLeft, InnerTop);
      end;
    1:
      begin
        Canvas.MoveTo(OuterRight, OuterTop);
        Canvas.LineTo(OuterRight, OuterBottom);
        Canvas.LineTo(InnerRight, InnerBottom);
        Canvas.LineTo(InnerRight, InnerTop);
      end;
    2:
      begin
        Canvas.MoveTo(OuterRight, OuterBottom);
        Canvas.LineTo(OuterLeft, OuterBottom);
        Canvas.LineTo(InnerLeft, InnerBottom);
        Canvas.LineTo(InnerRight, InnerBottom);
      end;
    3:
      begin
        Canvas.MoveTo(OuterLeft, OuterBottom);
        Canvas.LineTo(OuterLeft, OuterTop);
        Canvas.LineTo(InnerLeft, InnerTop);
        Canvas.LineTo(InnerLeft, InnerBottom);
      end;
  end;
  Canvas.ClosePath;
  Canvas.Fill;
end;

{ A dashed or dotted side: a line along its middle. }
procedure StrokeBorderSide(Canvas: TPdfCanvas; Side: Integer; X, Y, Width, Height, LineWidth: Double;
  Dotted: Boolean);
var
  Half: Double;
begin
  Half := LineWidth / 2;
  Canvas.SetLineWidth(LineWidth);
  if Dotted then
  begin
    Canvas.SetLineCap(LineCapRound);
    Canvas.SetDash([0, LineWidth * 2], 0);
  end
  else
  begin
    Canvas.SetLineCap(LineCapButt);
    Canvas.SetDash([LineWidth * 3, LineWidth * 3], 0);
  end;
  case Side of
    0:
      begin
        Canvas.MoveTo(X, Y + Half);
        Canvas.LineTo(X + Width, Y + Half);
      end;
    1:
      begin
        Canvas.MoveTo(X + Width - Half, Y);
        Canvas.LineTo(X + Width - Half, Y + Height);
      end;
    2:
      begin
        Canvas.MoveTo(X + Width, Y + Height - Half);
        Canvas.LineTo(X, Y + Height - Half);
      end;
    3:
      begin
        Canvas.MoveTo(X + Half, Y + Height);
        Canvas.LineTo(X + Half, Y);
      end;
  end;
  Canvas.Stroke;
  Canvas.SetDash([], 0);
end;

procedure DrawBorder(var State: TSliceState; const Item: TDisplayItem);
var
  Sides: TBorderSides;
  Side: Integer;
  Uniform: Boolean;
  Width: Double;
  Radii: TCornerRadii;
  Index: Integer;
begin
  Sides := State.List.Borders[Item.Index];
  Uniform := True;
  for Side := 1 to 3 do
    if (Sides.Widths[Side] <> Sides.Widths[0]) or (Sides.Colors[Side] <> Sides.Colors[0]) or
      (Sides.Styles[Side] <> Sides.Styles[0]) then
      Uniform := False;
  { A rounded border of one width, colour and solid style: a ring. }
  if (Sides.Radii >= 0) and Uniform and (Sides.Widths[0] > 0) and (Sides.Styles[0] <> kwDashed) and (Sides.Styles[0] <> kwDotted) then
  begin
    Width := Sides.Widths[0];
    State.Canvas.SetFillColor(Faded(State, Sides.Colors[0]));
    AddBoxPath(State, Item.X, Item.Y, Item.Width, Item.Height, Sides.Radii);
    Radii := State.List.Radii[Sides.Radii];
    for Index := 0 to 3 do
    begin
      Radii[Index].X := Max(0, Radii[Index].X - Width);
      Radii[Index].Y := Max(0, Radii[Index].Y - Width);
    end;
    AddRoundedRectangle(State.Canvas, Item.X + Width, Item.Y + Width, Max(0, Item.Width - 2 * Width),
      Max(0, Item.Height - 2 * Width), Radii);
    State.Canvas.Fill(True);
    Exit;
  end;
  for Side := 0 to 3 do
  begin
    if (Sides.Widths[Side] <= 0) or ((Sides.Colors[Side] shr 24) = 0) or
      (Sides.Styles[Side] = kwNone) or (Sides.Styles[Side] = kwHidden) then
      Continue;
    State.Canvas.SetFillColor(Faded(State, Sides.Colors[Side]));
    State.Canvas.SetStrokeColor(Faded(State, Sides.Colors[Side]));
    case Sides.Styles[Side] of
      kwDashed, kwDotted:
        StrokeBorderSide(State.Canvas, Side, Item.X, Item.Y, Item.Width, Item.Height, Sides.Widths[Side],
          Sides.Styles[Side] = kwDotted);
      kwDouble:
        begin
          FillBorderSide(State.Canvas, Side, Item.X, Item.Y, Item.Width, Item.Height, Sides.Widths, 0, 1 / 3);
          FillBorderSide(State.Canvas, Side, Item.X, Item.Y, Item.Width, Item.Height, Sides.Widths, 2 / 3, 1);
        end;
    else
      FillBorderSide(State.Canvas, Side, Item.X, Item.Y, Item.Width, Item.Height, Sides.Widths, 0, 1);
    end;
  end;
end;

procedure DrawText(Owner: TDisplayListPdf; var State: TSliceState; const Item: TDisplayItem);
var
  Run: TTextRun;
  Count, Index, Start, Spaces, Characters, Used: Integer;
  Positions: array of Double;
  Face: TObject;
  Font: TPdfWriterFont;
  Glyphs: array of TPdfGlyph;
begin
  Run := State.List.Texts[Item.Index];
  if (Item.Color shr 24) = 0 then
    Exit;
  if Run.Literal >= 0 then
    Run.Font.PlaceGlyphs(State.List.Strings[Run.Literal], 1, Length(State.List.Strings[Run.Literal]), State.Glyphs,
      Count)
  else
    Run.Font.PlaceGlyphs(Run.Box.Text, Run.TextStart, Run.TextLength, State.Glyphs, Count);
  if Count = 0 then
    Exit;
  Positions := nil;
  SetLength(Positions, Count);
  Spaces := 0;
  Characters := 0;
  for Index := 0 to Count - 1 do
  begin
    Positions[Index] := State.Glyphs[Index].X + Spaces * Run.SpaceExtra + Characters * Run.LetterExtra;
    if State.Glyphs[Index].CodePoint = 32 then
      Inc(Spaces);
    Inc(Characters);
  end;
  { One call per run of glyphs of one face. }
  Start := 0;
  while Start < Count do
  begin
    Face := State.Glyphs[Start].Face;
    Index := Start;
    while (Index < Count) and (State.Glyphs[Index].Face = Face) do
      Inc(Index);
    Font := nil;
    if Face <> nil then
      Font := Owner.FontFor(Face);
    if Font <> nil then
    begin
      Glyphs := nil;
      SetLength(Glyphs, Index - Start);
      for Used := 0 to Index - Start - 1 do
      begin
        Glyphs[Used].Glyph := State.Glyphs[Start + Used].Glyph;
        Glyphs[Used].X := Positions[Start + Used] - Positions[Start];
        Glyphs[Used].Text := Utf8OfCodePoint(State.Glyphs[Start + Used].CodePoint);
      end;
      State.Canvas.ShowGlyphs(Font, Run.Font.Size, Item.X + Positions[Start], Run.Baseline, Glyphs,
        Faded(State, Item.Color));
    end;
    Start := Index;
  end;
end;

procedure DrawImage(Owner: TDisplayListPdf; var State: TSliceState; const Item: TDisplayItem; ItemIndex: Integer);
var
  Run: TImageRun;
  Image: TPdfImage;
  StartX, StartY, EndX, EndY, TileX, TileY: Double;
  Columns, Rows: Int64;
begin
  Run := State.List.Images[Item.Index];
  if (Run.Image = nil) or (Run.TileWidth <= 0) or (Run.TileHeight <= 0) then
    Exit;
  StartX := Run.TileX;
  StartY := Run.TileY;
  EndX := Run.TileX + Run.TileWidth;
  EndY := Run.TileY + Run.TileHeight;
  if Run.RepeatX then
  begin
    StartX := Run.TileX - Ceil((Run.TileX - Item.X) / Run.TileWidth) * Run.TileWidth;
    EndX := Item.X + Item.Width;
  end;
  if Run.RepeatY then
  begin
    StartY := Run.TileY - Ceil((Run.TileY - Item.Y) / Run.TileHeight) * Run.TileHeight;
    EndY := Item.Y + Item.Height;
  end;
  Columns := Ceil((EndX - StartX) / Run.TileWidth);
  Rows := Ceil((EndY - StartY) / Run.TileHeight);
  if Columns * Rows > MaximumTiles then
  begin
    DrawRasterized(Owner, State, ItemIndex, ItemIndex, Item.X, Item.Y, Item.Width, Item.Height);
    Exit;
  end;
  Image := Owner.ImageFor(Run.Image, Run.TileWidth, Run.TileHeight);
  if Image = nil then
    Exit;
  State.Canvas.SaveState;
  State.Canvas.ClipRectangle(Item.X, Item.Y, Item.Width, Item.Height);
  State.Canvas.SetFillColor(ArgbColor(CurrentOpacity(State), 0, 0, 0));
  TileY := StartY;
  while TileY < EndY - 0.01 do
  begin
    TileX := StartX;
    while TileX < EndX - 0.01 do
    begin
      if (TileY + Run.TileHeight > State.SliceTop) or (State.FixedDepth > 0) then
        State.Canvas.DrawImage(Image, TileX, TileY, Run.TileWidth, Run.TileHeight);
      TileX := TileX + Run.TileWidth;
    end;
    TileY := TileY + Run.TileHeight;
  end;
  State.Canvas.RestoreState;
end;

{ ---- links ---- }

function LinkOf(Owner: TDisplayListPdf; Box: TLayoutBox): string;
var
  Node: TNode;
  Href: string;
  Base, Url: TUrlRecord;
begin
  Result := '';
  if Box = nil then
    Exit;
  Node := Box.Node;
  while Node <> nil do
  begin
    if Node.IsElement and ((TElement(Node).LocalName = 'a') or (TElement(Node).LocalName = 'area')) and
      TElement(Node).HasAttribute('href') then
    begin
      Href := Trim(TElement(Node).GetAttribute('href'));
      if not ParseUrl(Owner.FBaseUrl, Base) or not ParseUrl(Href, Base, Url) then
        Exit;
      if (Url.Scheme = 'http') or (Url.Scheme = 'https') or (Url.Scheme = 'mailto') or (Url.Scheme = 'ftp') then
        Result := SerializeUrl(Url);
      Exit;
    end;
    Node := Node.ParentNode;
  end;
end;

procedure FlushLink(var State: TSliceState);
begin
  if State.LastLinkUrl <> '' then
    State.Canvas.AddLink(State.LastLinkLeft, State.LastLinkTop, State.LastLinkRight - State.LastLinkLeft,
      State.LastLinkBottom - State.LastLinkTop, State.LastLinkUrl);
  State.LastLinkUrl := '';
end;

{ The item's rectangle as a link annotation (page points; next to the
  last one of the same link, they are one). Not inside transforms. }
procedure NoteLink(Owner: TDisplayListPdf; var State: TSliceState; const Item: TDisplayItem);
var
  Url: string;
  Left, Top, Right, Bottom, Offset: Double;
begin
  Url := LinkOf(Owner, Item.Box);
  if Url = '' then
    Exit;
  Offset := State.SliceTop;
  if State.FixedDepth > 0 then
    Offset := 0;
  Left := State.OriginX + Item.X * State.Scale;
  Right := State.OriginX + (Item.X + Item.Width) * State.Scale;
  Top := State.OriginY + Max(0, Item.Y - Offset) * State.Scale;
  Bottom := State.OriginY + Min(State.SliceBottom - State.SliceTop, Item.Y + Item.Height - Offset) * State.Scale;
  if Bottom <= Top then
    Exit;
  if (Url = State.LastLinkUrl) and (Abs(Top - State.LastLinkTop) < 2) and (Left <= State.LastLinkRight + 4) then
  begin
    State.LastLinkRight := Max(State.LastLinkRight, Right);
    State.LastLinkBottom := Max(State.LastLinkBottom, Bottom);
    Exit;
  end;
  FlushLink(State);
  State.LastLinkUrl := Url;
  State.LastLinkLeft := Left;
  State.LastLinkTop := Top;
  State.LastLinkRight := Right;
  State.LastLinkBottom := Bottom;
end;

{ ---- the walk ---- }

function MatchingPop(List: TDisplayList; Index: Integer): Integer;
var
  Depth: Integer;
  Kind: TDisplayItemKind;
begin
  Kind := List.Items[Index].Kind;
  Depth := 0;
  Result := Index;
  while Result < List.Count do
  begin
    if List.Items[Result].Kind = Kind then
      Inc(Depth)
    else if (Kind = diPushMask) and (List.Items[Result].Kind = diPopMask) or
      (Kind = diPushFilter) and (List.Items[Result].Kind = diPopFilter) then
    begin
      Dec(Depth);
      if Depth = 0 then
        Exit;
    end;
    Inc(Result);
  end;
  Result := List.Count - 1;
end;

procedure DrawGroupRasterized(Owner: TDisplayListPdf; var State: TSliceState; First: Integer; out Last: Integer);
var
  Extent: TGroupExtent;
  Item: TDisplayItem;
begin
  Last := MatchingPop(State.List, First);
  Item := State.List.Items[First];
  EnsureGroupExtents(State.List);
  Extent := State.List.GroupExtents[First];
  if Extent.Bounded and (Extent.Right > Extent.Left) and (Extent.Bottom > Extent.Top) then
    DrawRasterized(Owner, State, First, Last, Extent.Left, Extent.Top, Extent.Right - Extent.Left,
      Extent.Bottom - Extent.Top)
  else
    DrawRasterized(Owner, State, First, Last, Item.X, Item.Y, Item.Width, Item.Height);
end;

function IsBackgroundItem(const Item: TDisplayItem): Boolean;
begin
  case Item.Kind of
    { Text decorations are rectangles of the text's box. }
    diRectangle: Result := not (Item.Box is TTextBox);
    diGradient, diShadow: Result := True;
    diImage: Result := not (Item.Box is TReplacedBox);
  else
    Result := False;
  end;
end;

procedure TDisplayListPdf.DrawSlice(List: TDisplayList; Canvas: TPdfCanvas; SliceTop, SliceWidth, SliceHeight,
  Scale, OriginX, OriginY: Double);
var
  State: TSliceState;
  Index, Last, TransformDepth: Integer;
  Item: TDisplayItem;
  Matrix: PCssMatrix2D;
begin
  State := Default(TSliceState);
  State.List := List;
  State.Canvas := Canvas;
  State.SliceTop := SliceTop;
  State.SliceBottom := SliceTop + SliceHeight;
  State.SliceWidth := SliceWidth;
  State.Scale := Scale;
  State.OriginX := OriginX;
  State.OriginY := OriginY;
  TransformDepth := 0;
  Canvas.SaveState;
  Canvas.ClipRectangle(0, 0, SliceWidth, SliceHeight);
  if PrintBackgrounds and ((List.CanvasColor shr 24) <> 0) and (List.CanvasColor and $FFFFFF <> $FFFFFF) then
    Canvas.FillRectangle(0, 0, SliceWidth, SliceHeight, List.CanvasColor);
  Canvas.Transform(1, 0, 0, 1, 0, -SliceTop);
  Index := 0;
  while Index < List.Count do
  begin
    Item := List.Items[Index];
    case Item.Kind of
      diPushClip:
        begin
          Canvas.SaveState;
          AddBoxPath(State, Item.X, Item.Y, Item.Width, Item.Height, Item.Index);
          Canvas.Clip;
        end;
      diPushOpacity:
        begin
          Canvas.SaveState;
          PushOpacity(State, Item.Value);
        end;
      diPopOpacity:
        begin
          PopOpacity(State);
          Canvas.RestoreState;
        end;
      diPushFixed:
        begin
          Canvas.SaveState;
          Canvas.Transform(1, 0, 0, 1, 0, SliceTop);
          Inc(State.FixedDepth);
        end;
      diPopFixed:
        begin
          Dec(State.FixedDepth);
          Canvas.RestoreState;
        end;
      diPushSticky:
        Canvas.SaveState;
      diPushTransform:
        begin
          Canvas.SaveState;
          Matrix := @List.Transforms[Item.Index];
          Canvas.Transform(Matrix^.A, Matrix^.B, Matrix^.C, Matrix^.D, Matrix^.E, Matrix^.F);
          Inc(TransformDepth);
        end;
      diPopTransform:
        begin
          Dec(TransformDepth);
          Canvas.RestoreState;
        end;
      diPopClip, diPopSticky:
        Canvas.RestoreState;
      diPushMask, diPushFilter:
        begin
          if PrintBackgrounds or (Item.Kind = diPushFilter) then
            DrawGroupRasterized(Self, State, Index, Last)
          else
            Last := MatchingPop(List, Index);
          Index := Last;
        end;
      diHitArea, diMaskContent, diPopMask, diPushMaskLayer, diPopMaskLayer, diPopFilter: ;
    else
      if PrintBackgrounds or not IsBackgroundItem(Item) then
      begin
        { Skip what is wholly above or below the slice. }
        if (State.FixedDepth > 0) or (TransformDepth > 0) or
          ((Item.Y < State.SliceBottom) and (Item.Y + Item.Height > State.SliceTop)) then
        begin
          case Item.Kind of
            diRectangle: DrawRectangle(State, Item);
            diBorder: DrawBorder(State, Item);
            diText: DrawText(Self, State, Item);
            diImage: DrawImage(Self, State, Item, Index);
          else
            DrawRasterized(Self, State, Index, Index, Item.X, Item.Y, Item.Width, Item.Height);
          end;
          if (TransformDepth = 0) and (Item.Kind in [diText, diImage]) then
            NoteLink(Self, State, Item);
        end;
      end;
    end;
    Inc(Index);
  end;
  FlushLink(State);
  Canvas.RestoreState;
end;

end.
