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
  Images scaled to the size they are shown at, kept for the next paint.

  Smooth scaling weighs many source pixels for each one drawn; doing it
  once and copying the result on later paints (scrolling, animations
  elsewhere on the page) is what makes them cheap. A copy is kept by
  the image, its pixels' address and size, the part of it shown and the
  size shown at, in a cache of a few tens of megabytes, least recently
  used copies dropped first.

  A copy is kept by the image's serial (a new image at a freed one's
  address is another image) and made again when the image's pixel
  generation moved (a canvas copied into its image in place says so:
  TImage.PixelsChanged), rather than checking a checksum of the source
  on every rebuild of the list (9% of a shop page's time).
}
unit Web.Paint.ImageCache;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Drawing.Rectangles, Drawing.Surfaces, Image.Model;

{ Whether a Width x Height copy is small enough to keep. }
function ScaledImageFits(Width, Height: LongInt): Boolean;
{ SourceRectangle of Source (the pixels of Image) smoothly scaled to
  Width x Height (Drawing.Scaling), from the cache or made now; the
  surface is the cache's, good until the next call. False when it does
  not fit (ScaledImageFits) or there is no memory. Revision: the
  display list's. }
function ScaledImage(Image: TImage; const Source: TSurface; const SourceRectangle: TRectangle; Width,
  Height: LongInt; out Scaled: TSurface): Boolean;

implementation

uses
  Drawing.Canvas, Drawing.Scaling, Web.Paint.PaintCaches;

const
  ImageCacheBytes = 64 * 1024 * 1024;
  { The largest copy kept (pixels). }
  MaximumCopyPixels = 4 * 1024 * 1024;

type
  TScaledImageKey = packed record
    Serial: Int64;
    Pixels: PtrUInt;
    SourceWidth, SourceHeight, SourceStride: LongInt;
    SourceLeft, SourceTop, SourceRight, SourceBottom: LongInt;
    Width, Height: LongInt;
  end;

var
  Cache: TPaintCache = nil;

function ScaledImageFits(Width, Height: LongInt): Boolean;
begin
  Result := (Width > 0) and (Height > 0) and (Int64(Width) * Height <= MaximumCopyPixels);
end;

procedure ScaleInto(Pixels: PLongWord; const Source: TSurface; const SourceRectangle: TRectangle;
  Width, Height: LongInt);
var
  Canvas: TCanvas;
begin
  BeginCanvas(Canvas, SurfaceOnPixels(Pixels, Width, Height, Width * SizeOf(LongWord)));
  DrawSurfaceScaled(Canvas, Source, SourceRectangle, MakeRectangle(0, 0, Width, Height), False);
end;

function ScaledImage(Image: TImage; const Source: TSurface; const SourceRectangle: TRectangle; Width,
  Height: LongInt; out Scaled: TSurface): Boolean;
var
  Key: TScaledImageKey;
  Entry: PPaintCacheEntry;
  Shown: TRectangle;
  Pixels: PLongWord;
begin
  Scaled := Default(TSurface);
  Result := False;
  if not ScaledImageFits(Width, Height) or
     not IntersectRectangles(SourceRectangle, SurfaceBounds(Source), Shown) then
    Exit;
  if Cache = nil then
    Cache := TPaintCache.Create(ImageCacheBytes);
  Key := Default(TScaledImageKey);
  Key.Serial := Image.Serial;
  Key.Pixels := PtrUInt(Source.Pixels);
  Key.SourceWidth := Source.Width;
  Key.SourceHeight := Source.Height;
  Key.SourceStride := Source.Stride;
  Key.SourceLeft := SourceRectangle.Left;
  Key.SourceTop := SourceRectangle.Top;
  Key.SourceRight := SourceRectangle.Right;
  Key.SourceBottom := SourceRectangle.Bottom;
  Key.Width := Width;
  Key.Height := Height;
  Entry := Cache.Find(Key, SizeOf(Key));
  if Entry = nil then
  begin
    Pixels := GetMem(PtrUInt(Width) * PtrUInt(Height) * SizeOf(LongWord));
    if Pixels = nil then
      Exit;
    ScaleInto(Pixels, Source, SourceRectangle, Width, Height);
    Entry := Cache.Add(Key, SizeOf(Key), Pixels, PtrUInt(Width) * PtrUInt(Height) * SizeOf(LongWord), Width, Height);
    if Entry = nil then
      Exit;
    Entry^.Revision := Image.PixelGeneration;
  end
  else if Entry^.Revision <> Image.PixelGeneration then
  begin
    { The pixels changed in place since the copy was made. }
    ScaleInto(PLongWord(Entry^.Data), Source, SourceRectangle, Width, Height);
    Entry^.Revision := Image.PixelGeneration;
  end;
  Scaled := SurfaceOnPixels(Entry^.Data, Width, Height, Width * SizeOf(LongWord));
  Result := True;
end;

finalization
  Cache.Free;
end.
