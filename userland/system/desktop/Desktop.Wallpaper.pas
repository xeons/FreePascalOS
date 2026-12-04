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
  The wallpaper behind the desktop's icons, as the user chose it
  (Configuration.DesktopBackground, group Desktop):

    design     the theme's drawn design (Desktop.WallpaperDesign)
    picture    a picture placed as WallpaperPosition says - fill, fit,
               stretch, tile or center (Desktop.WallpaperPlacement) -
               over the solid colour (Desktop.WallpaperPictures)
    color      the solid colour alone
    slideshow  the pictures of a folder in turn, every interval, in name
               order or shuffled (Desktop.Slideshow); the one shown is
               kept (Desktop/SlideshowPicture) so a new session goes on
               from it

  A picture that cannot be read leaves the drawn design. It is drawn once
  for a size into a surface of its own, which the desktop window copies
  from whenever it paints. The settings are read when first needed and
  again when they change (WallpaperChangesMatter).
}
unit Desktop.Wallpaper;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Surfaces,
  Configuration.Changes;

var
  { The picture named on the command line (-w) or in Desktop/Wallpaper,
    for the desktop's reports; what is drawn follows the settings. }
  WallpaperImagePath: string;

{ Surface becomes the wallpaper at Width x Height pixels (the old one is
  freed); False if out of memory. }
function RenderWallpaper(var Surface: TSurface; Width, Height: LongInt): Boolean;
{ Whether Changes (to group Desktop) change the wallpaper; the settings
  are read again. }
function WallpaperChangesMatter(const Changes: TSettingChanges): Boolean;
{ How long a slideshow's picture stays; 0 when the wallpaper is not a
  slideshow. }
function SlideshowIntervalMilliseconds: QWord;
{ The slideshow's next picture (kept in the settings); the desktop then
  draws the wallpaper again. }
procedure AdvanceSlideshow;
{ What the wallpaper is now, for tests: "design", "color #RRGGBB",
  "picture POSITION PATH" or "slideshow POSITION PATH". }
function DescribeWallpaper: string;

implementation

uses
  SysUtils,
  Drawing.Canvas,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.DesktopBackground,
  Desktop.WallpaperDesign,
  Desktop.WallpaperPictures,
  Desktop.Slideshow;

var
  Background: TDesktopBackground;
  BackgroundRead: Boolean;

procedure ReadBackground;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Background := ReadDesktopBackground(Store);
  finally
    Store.Free;
  end;
  BackgroundRead := True;
end;

procedure EnsureBackground;
begin
  if not BackgroundRead then
    ReadBackground;
end;

{ The picture the style shows; '' for none. }
function ShownPicturePath: string;
begin
  case Background.Style of
    WallpaperPicture:
      Result := Background.PicturePath;
    WallpaperSlideshow:
      begin
        Result := Background.SlideshowPicture;
        if (Result = '') or not FileExists(Result) then
        begin
          Result := NextSlidePath(Background.SlideshowFolder, '', Background.SlideshowShuffle);
          Background.SlideshowPicture := Result;
        end;
      end;
  else
    Result := '';
  end;
end;

function RenderWallpaper(var Surface: TSurface; Width, Height: LongInt): Boolean;
var
  Canvas: TCanvas;
  Path: string;
begin
  EnsureBackground;
  FreeSurface(Surface);
  Result := CreateSurface(Surface, Width, Height, Background.Color);
  if not Result then
    Exit;
  if Background.Style = WallpaperColor then
    Exit;
  BeginCanvas(Canvas, Surface);
  Path := ShownPicturePath;
  if (Path <> '') and DrawWallpaperPicture(Canvas, Path, Background.Position, Width, Height) then
    Exit;
  DrawWallpaperDesign(Canvas, Width, Height);
end;

function SameBackground(const First, Second: TDesktopBackground): Boolean;
begin
  Result := (First.Style = Second.Style) and (First.PicturePath = Second.PicturePath) and
    (First.Position = Second.Position) and (First.Color = Second.Color) and
    (First.SlideshowFolder = Second.SlideshowFolder) and (First.SlideshowSeconds = Second.SlideshowSeconds) and
    (First.SlideshowShuffle = Second.SlideshowShuffle) and (First.SlideshowPicture = Second.SlideshowPicture);
end;

function TouchesBackground(const Changes: TSettingChanges): Boolean;
begin
  Result := ChangesInclude(Changes, WallpaperStyleSetting) or ChangesInclude(Changes, WallpaperPictureSetting) or
    ChangesInclude(Changes, WallpaperPositionSetting) or ChangesInclude(Changes, WallpaperColorSetting) or
    ChangesInclude(Changes, SlideshowFolderSetting) or ChangesInclude(Changes, SlideshowIntervalSetting) or
    ChangesInclude(Changes, SlideshowShuffleSetting) or ChangesInclude(Changes, SlideshowPictureSetting);
end;

function WallpaperChangesMatter(const Changes: TSettingChanges): Boolean;
var
  Before: TDesktopBackground;
begin
  if not TouchesBackground(Changes) then
    Exit(False);
  EnsureBackground;
  Before := Background;
  ReadBackground;
  { Another slideshow folder starts from its first picture. }
  if (Background.SlideshowFolder <> Before.SlideshowFolder) and
     (Background.SlideshowPicture = Before.SlideshowPicture) then
    Background.SlideshowPicture := '';
  Result := not SameBackground(Before, Background);
  if Result then
  begin
    WallpaperImagePath := Background.PicturePath;
    ForgetWallpaperPicture;
  end;
end;

function SlideshowIntervalMilliseconds: QWord;
begin
  EnsureBackground;
  if Background.Style <> WallpaperSlideshow then
    Exit(0);
  Result := QWord(Background.SlideshowSeconds) * 1000;
end;

procedure AdvanceSlideshow;
var
  Next: string;
  Store: TSettings;
begin
  EnsureBackground;
  if Background.Style <> WallpaperSlideshow then
    Exit;
  Next := NextSlidePath(Background.SlideshowFolder, ShownPicturePath, Background.SlideshowShuffle);
  if (Next = '') or (Next = Background.SlideshowPicture) then
    Exit;
  Background.SlideshowPicture := Next;
  Store := OpenSettings;
  try
    Store.WriteString(SlideshowPictureSetting, Next);
  finally
    { Freeing the settings flushes them. }
    Store.Free;
  end;
end;

function DescribeWallpaper: string;
begin
  EnsureBackground;
  case Background.Style of
    WallpaperColor:
      Result := 'color ' + ColorText(Background.Color);
    WallpaperPicture:
      Result := 'picture ' + WallpaperPositionNames[Background.Position] + ' ' + Background.PicturePath;
    WallpaperSlideshow:
      Result := 'slideshow ' + WallpaperPositionNames[Background.Position] + ' ' + ShownPicturePath;
  else
    Result := 'design';
  end;
end;

end.
