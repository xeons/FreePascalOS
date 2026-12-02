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
  The show-desktop button: a narrow strip at the very end of the
  taskbar, set off by a line. A click shows the desktop (or brings the
  windows back: Desktop.ShowDesktop, OnClick); the pointer resting on it
  peeks at the desktop (every window an outline: the display server's
  peek) when the taskbar's Peek option is on (OnPeek), until it leaves.
  Its tooltip says what it does.
}
unit Desktop.ShowDesktopButton;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base;

type
  TShowDesktopButton = class;
  TPeekEvent = procedure(Sender: TShowDesktopButton; Peeking: Boolean) of object;

  TShowDesktopButton = class(TControl)
  private
    FHot: Boolean;
    FHeld: Boolean;
    FHorizontal: Boolean;
    FOnHover: TPeekEvent;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerEnter; override;
    procedure PointerLeave; override;
  public
    constructor Create(AParent: TControl); override;
    { Its width across a horizontal taskbar (its height along a vertical
      one), logical units. }
    class function Thickness: LongInt;
    property Horizontal: Boolean read FHorizontal write FHorizontal;
    { The pointer came onto it (True) or left it. }
    property OnHover: TPeekEvent read FOnHover write FOnHover;
  end;

implementation

uses
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection;

constructor TShowDesktopButton.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FHorizontal := True;
  Hint := 'Show desktop';
  ShowHint := True;
end;

class function TShowDesktopButton.Thickness: LongInt;
begin
  Result := 14;
end;

procedure TShowDesktopButton.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Face: TColor;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  Face := Theme.TaskbarFace;
  if FHeld then
    Face := Theme.TaskButtonActiveFace
  else if FHot then
    Face := MixColors(Theme.TaskbarFace, Theme.Highlight, 128);
  FillRectangle(Canvas, Box, Face);
  { The line that sets it off from the rest of the taskbar. }
  if FHorizontal then
  begin
    FillRectangle(Canvas, MakeRectangle(0, Scaled(3), 1, RectangleHeight(Box) - Scaled(6)), Theme.Shadow);
    FillRectangle(Canvas, MakeRectangle(1, Scaled(3), 1, RectangleHeight(Box) - Scaled(6)), Theme.Highlight);
  end
  else
  begin
    FillRectangle(Canvas, MakeRectangle(Scaled(3), 0, RectangleWidth(Box) - Scaled(6), 1), Theme.Shadow);
    FillRectangle(Canvas, MakeRectangle(Scaled(3), 1, RectangleWidth(Box) - Scaled(6), 1), Theme.Highlight);
  end;
  if FHot or FHeld then
    DrawBevel(Canvas, Box, SunkenThemeBevel);
end;

procedure TShowDesktopButton.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  FHeld := True;
  Invalidate;
end;

procedure TShowDesktopButton.PointerUp(X, Y: LongInt; Button: LongWord);
begin
  if (Button <> ButtonLeft) or not FHeld then
    Exit;
  FHeld := False;
  Invalidate;
  if (X >= 0) and (Y >= 0) and (X < RectangleWidth(PixelBounds)) and (Y < RectangleHeight(PixelBounds)) then
    Click;
end;

procedure TShowDesktopButton.PointerEnter;
begin
  FHot := True;
  Invalidate;
  if Assigned(FOnHover) then
    FOnHover(Self, True);
end;

procedure TShowDesktopButton.PointerLeave;
begin
  FHot := False;
  Invalidate;
  if Assigned(FOnHover) then
    FOnHover(Self, False);
end;

end.
