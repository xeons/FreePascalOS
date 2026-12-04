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
  The desktop's background as the user chose it (group Desktop, the
  user's settings over the system's):

    WallpaperStyle = "design"       design: the theme's drawn design;
                                    picture; color: a solid colour;
                                    slideshow: a folder's pictures in turn
    Wallpaper = "/home/a/sky.png"   the picture (style picture)
    WallpaperPosition = "fill"      fill (covers the screen, cut to it),
                                    fit (all of it, bands of the colour
                                    beside), stretch, tile, center
    WallpaperColor = "#204060"      the solid colour, and the bands
                                    beside a fitted or centred picture
    SlideshowFolder = "/home/a/Pictures"
    SlideshowInterval = 1800        seconds between pictures
    SlideshowShuffle = false        a random order, else by name
    SlideshowPicture = "..."        the picture the slideshow shows now
                                    (so it goes on after a restart)

  A picture named before there were styles (Wallpaper alone) is shown.
  The desktop draws it (Desktop.Wallpaper) and follows changes at once;
  the Control Panel's Desktop background page writes it. No files or
  windows here, so the host checks it (tools/ShellTest).
}
unit Configuration.DesktopBackground;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Settings;

type
  TWallpaperStyle = (WallpaperDesign, WallpaperPicture, WallpaperColor, WallpaperSlideshow);
  TWallpaperPosition = (PositionFill, PositionFit, PositionStretch, PositionTile, PositionCenter);

  TDesktopBackground = record
    Style: TWallpaperStyle;
    PicturePath: string;
    Position: TWallpaperPosition;
    { $AARRGGBB, opaque. }
    Color: LongWord;
    SlideshowFolder: string;
    SlideshowSeconds: LongInt;
    SlideshowShuffle: Boolean;
    SlideshowPicture: string;
  end;

const
  DesktopBackgroundGroup = 'Desktop';
  WallpaperStyleSetting = 'Desktop/WallpaperStyle';
  WallpaperPictureSetting = 'Desktop/Wallpaper';
  WallpaperPositionSetting = 'Desktop/WallpaperPosition';
  WallpaperColorSetting = 'Desktop/WallpaperColor';
  SlideshowFolderSetting = 'Desktop/SlideshowFolder';
  SlideshowIntervalSetting = 'Desktop/SlideshowInterval';
  SlideshowShuffleSetting = 'Desktop/SlideshowShuffle';
  SlideshowPictureSetting = 'Desktop/SlideshowPicture';
  DefaultSlideshowSeconds = 1800;
  LeastSlideshowSeconds = 5;
  MostSlideshowSeconds = 7 * 24 * 3600;
  DefaultWallpaperColor = $FF204060;

  WallpaperStyleNames: array[TWallpaperStyle] of string = ('design', 'picture', 'color', 'slideshow');
  WallpaperPositionNames: array[TWallpaperPosition] of string = ('fill', 'fit', 'stretch', 'tile', 'center');

function DefaultDesktopBackground: TDesktopBackground;
function WallpaperStyleFromName(const Name: string; Default: TWallpaperStyle): TWallpaperStyle;
{ Takes "centre" for center too. }
function WallpaperPositionFromName(const Name: string; Default: TWallpaperPosition): TWallpaperPosition;
{ "#RRGGBB" of an opaque colour; ParseColorText takes that (or
  "RRGGBB"), False for anything else. }
function ColorText(Color: LongWord): string;
function ParseColorText(const Text: string; out Color: LongWord): Boolean;
function ReadDesktopBackground(Store: TSettings): TDesktopBackground;
{ Writes every key (the user's scope); SlideshowPicture only when not
  empty. }
procedure WriteDesktopBackground(Store: TSettings; const Background: TDesktopBackground);

implementation

uses
  SysUtils;

function DefaultDesktopBackground: TDesktopBackground;
begin
  Result.Style := WallpaperDesign;
  Result.PicturePath := '';
  Result.Position := PositionFill;
  Result.Color := DefaultWallpaperColor;
  Result.SlideshowFolder := '';
  Result.SlideshowSeconds := DefaultSlideshowSeconds;
  Result.SlideshowShuffle := False;
  Result.SlideshowPicture := '';
end;

function WallpaperStyleFromName(const Name: string; Default: TWallpaperStyle): TWallpaperStyle;
var
  Style: TWallpaperStyle;
begin
  for Style := Low(TWallpaperStyle) to High(TWallpaperStyle) do
    if SameText(Name, WallpaperStyleNames[Style]) then
      Exit(Style);
  Result := Default;
end;

function WallpaperPositionFromName(const Name: string; Default: TWallpaperPosition): TWallpaperPosition;
var
  Position: TWallpaperPosition;
begin
  for Position := Low(TWallpaperPosition) to High(TWallpaperPosition) do
    if SameText(Name, WallpaperPositionNames[Position]) then
      Exit(Position);
  if SameText(Name, 'centre') then
    Exit(PositionCenter);
  Result := Default;
end;

function ColorText(Color: LongWord): string;
begin
  Result := '#' + IntToHex(Color and $FFFFFF, 6);
end;

function ParseColorText(const Text: string; out Color: LongWord): Boolean;
var
  Digits: string;
  Value: LongInt;
begin
  Color := 0;
  Digits := Trim(Text);
  if (Digits <> '') and (Digits[1] = '#') then
    Delete(Digits, 1, 1);
  Result := (Length(Digits) = 6) and TryStrToInt('$' + Digits, Value);
  if Result then
    Color := $FF000000 or LongWord(Value);
end;

function ReadDesktopBackground(Store: TSettings): TDesktopBackground;
var
  Color: LongWord;
begin
  Result := DefaultDesktopBackground;
  Result.PicturePath := Store.ReadString(WallpaperPictureSetting, '');
  if Result.PicturePath <> '' then
    Result.Style := WallpaperPicture;
  Result.Style := WallpaperStyleFromName(Store.ReadString(WallpaperStyleSetting, ''), Result.Style);
  Result.Position := WallpaperPositionFromName(Store.ReadString(WallpaperPositionSetting, ''), PositionFill);
  if ParseColorText(Store.ReadString(WallpaperColorSetting, ''), Color) then
    Result.Color := Color;
  Result.SlideshowFolder := Store.ReadString(SlideshowFolderSetting, '');
  Result.SlideshowSeconds := Store.ReadIntegerWithin(SlideshowIntervalSetting, DefaultSlideshowSeconds,
    LeastSlideshowSeconds, MostSlideshowSeconds);
  Result.SlideshowShuffle := Store.ReadBoolean(SlideshowShuffleSetting, False);
  Result.SlideshowPicture := Store.ReadString(SlideshowPictureSetting, '');
end;

procedure WriteDesktopBackground(Store: TSettings; const Background: TDesktopBackground);
begin
  Store.WriteString(WallpaperStyleSetting, WallpaperStyleNames[Background.Style]);
  Store.WriteString(WallpaperPictureSetting, Background.PicturePath);
  Store.WriteString(WallpaperPositionSetting, WallpaperPositionNames[Background.Position]);
  Store.WriteString(WallpaperColorSetting, ColorText(Background.Color));
  Store.WriteString(SlideshowFolderSetting, Background.SlideshowFolder);
  Store.WriteInteger(SlideshowIntervalSetting, Background.SlideshowSeconds);
  Store.WriteBoolean(SlideshowShuffleSetting, Background.SlideshowShuffle);
  if Background.SlideshowPicture <> '' then
    Store.WriteString(SlideshowPictureSetting, Background.SlideshowPicture);
end;

end.
