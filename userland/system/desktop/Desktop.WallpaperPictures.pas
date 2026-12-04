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
  A wallpaper picture: read from its file with libimage (any format it
  knows, turned as its EXIF orientation says) and kept, so drawing it
  again at another size, or on another display, does not read it again;
  drawn placed as the position says (Desktop.WallpaperPlacement),
  scaled with the Mitchell filter (Image.Resampling), over the
  background colour.
}
unit Desktop.WallpaperPictures;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Configuration.DesktopBackground;

{ Draws the picture at Path over Width x Height pixels of Canvas (already
  filled with the background colour); False if it cannot be read. }
function DrawWallpaperPicture(const Canvas: TCanvas; const Path: string; Position: TWallpaperPosition;
  Width, Height: LongInt): Boolean;
{ Lets the picture kept go (a new one was chosen). }
procedure ForgetWallpaperPicture;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Image.Model,
  Image.Errors,
  Image.Files,
  Image.Surfaces,
  Image.Resampling,
  Desktop.WallpaperPlacement;

var
  KeptPath: string;
  KeptPicture: TImage;
  { The path that could not be read, not tried again until another is. }
  FailedPath: string;

procedure ForgetWallpaperPicture;
begin
  FreeAndNil(KeptPicture);
  KeptPath := '';
  FailedPath := '';
end;

function PictureAt(const Path: string): TImage;
var
  Loaded: TImage;
  Reason: TImageErrorReason;
begin
  if (Path = KeptPath) and (KeptPicture <> nil) then
    Exit(KeptPicture);
  Result := nil;
  if (Path = '') or (Path = FailedPath) then
    Exit;
  FreeAndNil(KeptPicture);
  KeptPath := '';
  try
    if not TryLoadImage(Path, Loaded, Reason, [ImageLoadApplyOrientation]) then
      Loaded := nil;
  except
    Loaded := nil;
  end;
  if (Loaded = nil) or (Loaded.Width < 1) or (Loaded.Height < 1) then
  begin
    Loaded.Free;
    FailedPath := Path;
    Exit;
  end;
  KeptPicture := Loaded;
  KeptPath := Path;
  Result := Loaded;
end;

procedure DrawTiles(const Canvas: TCanvas; Picture: TImage; Width, Height: LongInt);
var
  Source: TSurface;
  Across: LongInt;
  Down: LongInt;
  Column: LongInt;
  Row: LongInt;
begin
  Source := ImageSurface(Picture);
  CountTiles(Picture.Width, Picture.Height, Width, Height, Across, Down);
  for Row := 0 to Down - 1 do
    for Column := 0 to Across - 1 do
      DrawSurface(Canvas, Source, SurfaceBounds(Source), Column * Picture.Width, Row * Picture.Height, True, 255);
end;

function DrawWallpaperPicture(const Canvas: TCanvas; const Path: string; Position: TWallpaperPosition;
  Width, Height: LongInt): Boolean;
var
  Picture: TImage;
  Sized: TImage;
  Destination: TRectangle;
  Source: TSurface;
begin
  Picture := PictureAt(Path);
  Result := Picture <> nil;
  if not Result then
    Exit;
  if Position = PositionTile then
  begin
    DrawTiles(Canvas, Picture, Width, Height);
    Exit;
  end;
  Destination := PictureDestination(Position, Picture.Width, Picture.Height, Width, Height);
  if (RectangleWidth(Destination) = Picture.Width) and (RectangleHeight(Destination) = Picture.Height) then
    Sized := Picture
  else
    Sized := ResampleImage(Picture, RectangleWidth(Destination), RectangleHeight(Destination), ResamplingMitchell);
  try
    Source := ImageSurface(Sized);
    DrawSurface(Canvas, Source, SurfaceBounds(Source), Destination.Left, Destination.Top, True, 255);
  finally
    if Sized <> Picture then
      Sized.Free;
  end;
end;

finalization
  FreeAndNil(KeptPicture);
end.
