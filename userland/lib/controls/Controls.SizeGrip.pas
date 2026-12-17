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
  A size grip: the ridged corner at the bottom right of a resizable
  dialog. Dragging it gives the window a new client size (never below
  MinimumWidth x MinimumHeight, logical units), as dragging the frame's
  corner would; the pointer shows the diagonal resize arrow over it.
  Put it in the corner with Anchors [akRight, akBottom], so it follows.
}
unit Controls.SizeGrip;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Windowing.Windows,
  Controls.Base;

const
  { Logical units: how large the grip is. }
  SizeGripSize = 14;

type
  TSizeGrip = class(TControl)
  private
    FDragging: Boolean;
    FStartPoint: TPoint;
    FStartWidth: LongInt;
    FStartHeight: LongInt;
    FMinimumWidth: LongInt;
    FMinimumHeight: LongInt;
    function GripWindow: TWindow;
    function ScreenPoint(X, Y: LongInt): TPoint;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
  public
    constructor Create(AParent: TControl); override;
    { Puts it in the bottom right corner of a client area Width x Height
      (logical units), anchored there. }
    procedure PlaceInCorner(Width, Height: LongInt);
    property MinimumWidth: LongInt read FMinimumWidth write FMinimumWidth;
    property MinimumHeight: LongInt read FMinimumHeight write FMinimumHeight;
  end;

implementation

uses
  Abi.SystemCalls,
  Windowing.Protocol,
  Controls.Painting;

constructor TSizeGrip.Create(AParent: TControl);
begin
  inherited Create(AParent);
  CanFocus := False;
  PointerShape := PointerResizeDiagonalDown;
  FMinimumWidth := 200;
  FMinimumHeight := 150;
end;

procedure TSizeGrip.PlaceInCorner(Width, Height: LongInt);
begin
  SetBounds(Width - SizeGripSize, Height - SizeGripSize, SizeGripSize, SizeGripSize);
  Anchors := [akRight, akBottom];
end;

function TSizeGrip.GripWindow: TWindow;
begin
  Result := nil;
  if (Host <> nil) and (Host.OwnerWindow is TWindow) then
    Result := TWindow(Host.OwnerWindow);
end;

{ Where (X, Y) of the grip is on the screen, logical units: the
  window moves under the pointer as it grows, the screen does not. }
function TSizeGrip.ScreenPoint(X, Y: LongInt): TPoint;
begin
  Result := GripWindow.SurfaceToScreen(MakePoint(PixelBounds.Left + X, PixelBounds.Top + Y));
end;

procedure TSizeGrip.Paint(var Canvas: TCanvas);
begin
  DrawSizeGrip(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)));
end;

procedure TSizeGrip.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if (Button <> ButtonLeft) or (GripWindow = nil) then
    Exit;
  FDragging := True;
  FStartPoint := ScreenPoint(X, Y);
  FStartWidth := GripWindow.ClientWidth;
  FStartHeight := GripWindow.ClientHeight;
  SetCapture(True);
end;

procedure TSizeGrip.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Point: TPoint;
  Width: LongInt;
  Height: LongInt;
begin
  if not FDragging then
    Exit;
  Point := ScreenPoint(X, Y);
  Width := FStartWidth + Point.X - FStartPoint.X;
  Height := FStartHeight + Point.Y - FStartPoint.Y;
  if Width < FMinimumWidth then
    Width := FMinimumWidth;
  if Height < FMinimumHeight then
    Height := FMinimumHeight;
  if (Width <> GripWindow.ClientWidth) or (Height <> GripWindow.ClientHeight) then
    GripWindow.SetClientSize(Width, Height);
end;

procedure TSizeGrip.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if not FDragging then
    Exit;
  FDragging := False;
  SetCapture(False);
end;

end.
