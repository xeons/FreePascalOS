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
  The wallpaper's plain logic: where a picture goes for each position
  (Desktop.WallpaperPlacement), what the settings keep
  (Configuration.DesktopBackground) and the slideshow's next picture
  (Desktop.Slideshow).
}
unit ShellTest.Wallpaper;

{$mode objfpc}
{$H+}

interface

procedure CheckWallpaperPlacement;
procedure CheckDesktopBackgroundSettings;
procedure CheckSlideshowChoice;

implementation

uses
  SysUtils,
  Classes,
  Drawing.Rectangles,
  Configuration.Scopes,
  Configuration.Settings,
  Configuration.DesktopBackground,
  SettingsTest.MemoryStorage,
  Desktop.WallpaperPlacement,
  Desktop.Slideshow,
  ShellTest.Checks;

function SameRectangle(const Actual: TRectangle; Left, Top, Width, Height: LongInt): Boolean;
begin
  Result := (Actual.Left = Left) and (Actual.Top = Top) and (RectangleWidth(Actual) = Width) and
    (RectangleHeight(Actual) = Height);
end;

procedure CheckWallpaperPlacement;
var
  Across: LongInt;
  Down: LongInt;
begin
  { A 4:3 picture on a 16:9 screen. }
  Check('wallpaper: fill covers the screen, cut top and bottom',
    SameRectangle(PictureDestination(PositionFill, 800, 600, 1600, 900), 0, -150, 1600, 1200));
  Check('wallpaper: fit touches top and bottom, bands beside',
    SameRectangle(PictureDestination(PositionFit, 800, 600, 1600, 900), 200, 0, 1200, 900));
  Check('wallpaper: stretch takes the screen',
    SameRectangle(PictureDestination(PositionStretch, 800, 600, 1600, 900), 0, 0, 1600, 900));
  Check('wallpaper: center keeps the size, in the middle',
    SameRectangle(PictureDestination(PositionCenter, 800, 600, 1600, 900), 400, 150, 800, 600));
  Check('wallpaper: a larger centred picture is cut on every side',
    SameRectangle(PictureDestination(PositionCenter, 2000, 1000, 1600, 900), -200, -50, 2000, 1000));
  Check('wallpaper: tile starts at the top left',
    SameRectangle(PictureDestination(PositionTile, 300, 200, 1600, 900), 0, 0, 300, 200));
  { A wide picture on a 4:3 screen. }
  Check('wallpaper: fill of a wide picture is cut left and right',
    SameRectangle(PictureDestination(PositionFill, 1920, 1080, 1024, 768), -170, 0, 1365, 768));
  Check('wallpaper: fit of a wide picture has bands above and below',
    SameRectangle(PictureDestination(PositionFit, 1920, 1080, 1024, 768), 0, 96, 1024, 576));
  Check('wallpaper: fit shows the background, fill does not',
    LeavesBackground(PositionFit, 800, 600, 1600, 900) and not LeavesBackground(PositionFill, 800, 600, 1600, 900));
  Check('wallpaper: a picture of the screen''s proportions fits without bands',
    not LeavesBackground(PositionFit, 800, 450, 1600, 900));
  Check('wallpaper: tiles and stretch leave none',
    not LeavesBackground(PositionTile, 10, 10, 1600, 900) and not LeavesBackground(PositionStretch, 8, 6, 1600, 900));
  CountTiles(300, 200, 1600, 900, Across, Down);
  Check('wallpaper: tiles to cover 1600x900 with 300x200', (Across = 6) and (Down = 5));
  Check('wallpaper: an empty picture goes nowhere',
    SameRectangle(PictureDestination(PositionFill, 0, 600, 1600, 900), 0, 0, 0, 0));
end;

function MemorySettings(Storage: TMemoryStorage): TSettings;
begin
  Result := TSettings.Create(TSettingsScope.Create(Storage, False), nil);
end;

procedure CheckDesktopBackgroundSettings;
var
  Storage: TMemoryStorage;
  Store: TSettings;
  Background: TDesktopBackground;
  Back: TDesktopBackground;
  Color: LongWord;
begin
  Storage := TMemoryStorage.Create;
  Store := MemorySettings(Storage);
  Background := ReadDesktopBackground(Store);
  Check('background: nothing kept, the drawn design filling',
    (Background.Style = WallpaperDesign) and (Background.Position = PositionFill) and
    (Background.SlideshowSeconds = DefaultSlideshowSeconds));
  Store.WriteString(WallpaperPictureSetting, '/home/a/old.bmp');
  Check('background: a picture kept before there were styles is shown',
    ReadDesktopBackground(Store).Style = WallpaperPicture);
  Background.Style := WallpaperSlideshow;
  Background.PicturePath := '/home/a/sky.png';
  Background.Position := PositionTile;
  Background.Color := $FF336699;
  Background.SlideshowFolder := '/home/a/Pictures';
  Background.SlideshowSeconds := 600;
  Background.SlideshowShuffle := True;
  WriteDesktopBackground(Store, Background);
  Store.Free;
  Store := MemorySettings(Storage);
  Back := ReadDesktopBackground(Store);
  Check('background: the choices read back', (Back.Style = WallpaperSlideshow) and (Back.Position = PositionTile) and
    (Back.Color = $FF336699) and (Back.SlideshowFolder = '/home/a/Pictures') and (Back.SlideshowSeconds = 600) and
    Back.SlideshowShuffle);
  CheckText('background: the colour as kept', Store.ReadString(WallpaperColorSetting, ''), '#336699');
  Store.WriteInteger(SlideshowIntervalSetting, 1);
  CheckNumber('background: a too short interval is kept within bounds', ReadDesktopBackground(Store).SlideshowSeconds,
    LeastSlideshowSeconds);
  Store.WriteString(WallpaperPositionSetting, 'centre');
  Check('background: "centre" is center', ReadDesktopBackground(Store).Position = PositionCenter);
  Store.WriteString(WallpaperStyleSetting, 'nonsense');
  Check('background: an unknown style leaves the picture', ReadDesktopBackground(Store).Style = WallpaperPicture);
  Check('background: colour texts', ParseColorText('#0a0B0c', Color) and (Color = $FF0A0B0C) and
    not ParseColorText('#12345', Color) and not ParseColorText('red', Color));
  Store.Free;
  Storage.Free;
end;

procedure CheckSlideshowChoice;
var
  Names: TStringList;
begin
  Names := TStringList.Create;
  try
    CheckText('slideshow: none in an empty folder', ChooseNextSlide(Names, '', False, 0), '');
    Names.Add('a.png');
    Names.Add('b.jpg');
    Names.Add('c.png');
    CheckText('slideshow: the first when none shown yet', ChooseNextSlide(Names, '', False, 0), 'a.png');
    CheckText('slideshow: the next by name', ChooseNextSlide(Names, 'a.png', False, 0), 'b.jpg');
    CheckText('slideshow: after the last, the first', ChooseNextSlide(Names, 'c.png', False, 0), 'a.png');
    CheckText('slideshow: shuffled, the one picked', ChooseNextSlide(Names, 'a.png', True, 5), 'c.png');
    CheckText('slideshow: shuffled, never the one shown', ChooseNextSlide(Names, 'b.jpg', True, 1), 'c.png');
    Names.Clear;
    Names.Add('only.png');
    CheckText('slideshow: a single picture stays', ChooseNextSlide(Names, 'only.png', True, 3), 'only.png');
  finally
    Names.Free;
  end;
end;

end.
