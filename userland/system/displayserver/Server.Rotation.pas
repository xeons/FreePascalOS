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
  A screen's rotation: how its picture is turned on its panel, as the
  user holds the device (iio-sensor-proxy's orientations, chosen by
  Server.AutoRotation). The picture is composed at its turned size
  (a 1366 x 768 panel held upright is 768 x 1366); these map between
  its pixels and the panel's, and turn an absolute pointer's position
  given across the panel (a touchscreen on it). No system calls: the
  host tests use it (tools/LaptopPlatformTest).
}
unit Server.Rotation;

{$mode objfpc}{$H+}

interface

uses
  Drawing.Rectangles;

type
  { Normal: as built. LeftUp: the device's left side up, the picture
    turned a quarter anticlockwise on the panel (xrandr's "left");
    RightUp: its right side up, a quarter clockwise ("right");
    BottomUp: upside down ("inverted"). }
  TScreenRotation = (RotationNormal, RotationLeftUp, RotationRightUp, RotationBottomUp);

{ Whether Rotation turns a screen a quarter (width and height swap). }
function RotationIsQuarter(Rotation: TScreenRotation): Boolean;
{ The panel's pixels (it being PanelWidth x PanelHeight) a rectangle of
  the turned picture (from its top left) shows on. }
function TurnedRectangle(Rotation: TScreenRotation; PanelWidth, PanelHeight: LongInt;
  const Rectangle: TRectangle): TRectangle;
{ The picture's pixel a panel pixel shows. }
procedure PicturePointOfPanel(Rotation: TScreenRotation; PanelWidth, PanelHeight, PanelX, PanelY: LongInt;
  out X, Y: LongInt);
{ A point given across a panel (0 to Maximum each way, as an absolute
  pointer device reports) across the turned picture. }
procedure TurnPanelPosition(Rotation: TScreenRotation; Maximum: LongInt; var X, Y: LongInt);
{ "normal", "left-up", "right-up", "bottom-up"; ParseRotation the
  reverse (False if Text is none of them). }
function RotationName(Rotation: TScreenRotation): string;
function ParseRotation(const Text: string; out Rotation: TScreenRotation): Boolean;

implementation

function RotationIsQuarter(Rotation: TScreenRotation): Boolean;
begin
  Result := Rotation in [RotationLeftUp, RotationRightUp];
end;

function TurnedRectangle(Rotation: TScreenRotation; PanelWidth, PanelHeight: LongInt;
  const Rectangle: TRectangle): TRectangle;
begin
  case Rotation of
    RotationLeftUp:
      { Panel x is the picture's y; panel y runs up the picture's x. }
      Result := MakeRectangle(Rectangle.Top, PanelHeight - Rectangle.Right, RectangleHeight(Rectangle),
        RectangleWidth(Rectangle));
    RotationRightUp:
      Result := MakeRectangle(PanelWidth - Rectangle.Bottom, Rectangle.Left, RectangleHeight(Rectangle),
        RectangleWidth(Rectangle));
    RotationBottomUp:
      Result := MakeRectangle(PanelWidth - Rectangle.Right, PanelHeight - Rectangle.Bottom, RectangleWidth(Rectangle),
        RectangleHeight(Rectangle));
  else
    Result := Rectangle;
  end;
end;

procedure PicturePointOfPanel(Rotation: TScreenRotation; PanelWidth, PanelHeight, PanelX, PanelY: LongInt;
  out X, Y: LongInt);
begin
  case Rotation of
    RotationLeftUp:
      begin
        X := PanelHeight - 1 - PanelY;
        Y := PanelX;
      end;
    RotationRightUp:
      begin
        X := PanelY;
        Y := PanelWidth - 1 - PanelX;
      end;
    RotationBottomUp:
      begin
        X := PanelWidth - 1 - PanelX;
        Y := PanelHeight - 1 - PanelY;
      end;
  else
    begin
      X := PanelX;
      Y := PanelY;
    end;
  end;
end;

procedure TurnPanelPosition(Rotation: TScreenRotation; Maximum: LongInt; var X, Y: LongInt);
var
  PanelX: LongInt;
  PanelY: LongInt;
begin
  PanelX := X;
  PanelY := Y;
  case Rotation of
    RotationLeftUp:
      begin
        X := Maximum - PanelY;
        Y := PanelX;
      end;
    RotationRightUp:
      begin
        X := PanelY;
        Y := Maximum - PanelX;
      end;
    RotationBottomUp:
      begin
        X := Maximum - PanelX;
        Y := Maximum - PanelY;
      end;
  end;
end;

function RotationName(Rotation: TScreenRotation): string;
begin
  case Rotation of
    RotationLeftUp: Result := 'left-up';
    RotationRightUp: Result := 'right-up';
    RotationBottomUp: Result := 'bottom-up';
  else
    Result := 'normal';
  end;
end;

function ParseRotation(const Text: string; out Rotation: TScreenRotation): Boolean;
var
  Each: TScreenRotation;
begin
  for Each := Low(TScreenRotation) to High(TScreenRotation) do
    if Text = RotationName(Each) then
    begin
      Rotation := Each;
      Exit(True);
    end;
  Rotation := RotationNormal;
  Result := False;
end;

end.
