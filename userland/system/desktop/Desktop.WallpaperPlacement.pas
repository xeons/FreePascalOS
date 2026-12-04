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
  Where a wallpaper picture goes on a screen (checked on the host,
  tools/ShellTest), in pixels from the screen's top left:

    fill     scaled, proportions kept, until it covers the screen; the
             middle shown, what sticks out cut off
    fit      scaled, proportions kept, until it touches two edges; the
             rest of the screen in the background colour
    stretch  scaled to the screen, proportions lost
    tile     its own size, repeated from the top left
    center   its own size in the middle (cut when larger)
}
unit Desktop.WallpaperPlacement;

{$mode objfpc}

interface

uses
  Drawing.Rectangles,
  Configuration.DesktopBackground;

{ The rectangle the whole picture (PictureWidth x PictureHeight) takes on
  a ScreenWidth x ScreenHeight screen; for tile the first tile. }
function PictureDestination(Position: TWallpaperPosition; PictureWidth, PictureHeight, ScreenWidth,
  ScreenHeight: LongInt): TRectangle;
{ Whether the screen shows the background colour around the picture. }
function LeavesBackground(Position: TWallpaperPosition; PictureWidth, PictureHeight, ScreenWidth,
  ScreenHeight: LongInt): Boolean;
{ How many tiles across and down cover the screen. }
procedure CountTiles(PictureWidth, PictureHeight, ScreenWidth, ScreenHeight: LongInt; out Across, Down: LongInt);

implementation

function Centred(Width, Height, ScreenWidth, ScreenHeight: LongInt): TRectangle;
begin
  Result := MakeRectangle((ScreenWidth - Width) div 2, (ScreenHeight - Height) div 2, Width, Height);
end;

{ Width x Height scaled to touch the screen's edges (Cover: to cover it). }
function ScaledToScreen(Width, Height, ScreenWidth, ScreenHeight: LongInt; Cover: Boolean): TRectangle;
var
  WiderThanScreen: Boolean;
  NewWidth: Int64;
  NewHeight: Int64;
begin
  { The picture's proportion against the screen's, without division. }
  WiderThanScreen := Int64(Width) * ScreenHeight > Int64(Height) * ScreenWidth;
  if WiderThanScreen <> Cover then
  begin
    NewWidth := ScreenWidth;
    NewHeight := (Int64(Height) * ScreenWidth + Width div 2) div Width;
  end
  else
  begin
    NewHeight := ScreenHeight;
    NewWidth := (Int64(Width) * ScreenHeight + Height div 2) div Height;
  end;
  if NewWidth < 1 then
    NewWidth := 1;
  if NewHeight < 1 then
    NewHeight := 1;
  Result := Centred(NewWidth, NewHeight, ScreenWidth, ScreenHeight);
end;

function PictureDestination(Position: TWallpaperPosition; PictureWidth, PictureHeight, ScreenWidth,
  ScreenHeight: LongInt): TRectangle;
begin
  if (PictureWidth < 1) or (PictureHeight < 1) or (ScreenWidth < 1) or (ScreenHeight < 1) then
    Exit(MakeRectangle(0, 0, 0, 0));
  case Position of
    PositionFill:
      Result := ScaledToScreen(PictureWidth, PictureHeight, ScreenWidth, ScreenHeight, True);
    PositionFit:
      Result := ScaledToScreen(PictureWidth, PictureHeight, ScreenWidth, ScreenHeight, False);
    PositionStretch:
      Result := MakeRectangle(0, 0, ScreenWidth, ScreenHeight);
    PositionTile:
      Result := MakeRectangle(0, 0, PictureWidth, PictureHeight);
  else
    Result := Centred(PictureWidth, PictureHeight, ScreenWidth, ScreenHeight);
  end;
end;

function LeavesBackground(Position: TWallpaperPosition; PictureWidth, PictureHeight, ScreenWidth,
  ScreenHeight: LongInt): Boolean;
var
  Destination: TRectangle;
begin
  if (PictureWidth < 1) or (PictureHeight < 1) then
    Exit(True);
  if Position = PositionTile then
    Exit(False);
  Destination := PictureDestination(Position, PictureWidth, PictureHeight, ScreenWidth, ScreenHeight);
  Result := (Destination.Left > 0) or (Destination.Top > 0) or (Destination.Right < ScreenWidth) or
    (Destination.Bottom < ScreenHeight);
end;

procedure CountTiles(PictureWidth, PictureHeight, ScreenWidth, ScreenHeight: LongInt; out Across, Down: LongInt);
begin
  Across := 0;
  Down := 0;
  if (PictureWidth < 1) or (PictureHeight < 1) then
    Exit;
  Across := (ScreenWidth + PictureWidth - 1) div PictureWidth;
  Down := (ScreenHeight + PictureHeight - 1) div PictureHeight;
end;

end.
