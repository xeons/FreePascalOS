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
  Where snapping puts a window, apart from the windows (checked on the
  host, tools/ShellTest).

  A window dragged by its title bar until the pointer touches the left
  or right edge of the desktop fills that half of its display's work
  area; touching the top of a display maximizes it. Its top border
  dragged to the top of the display stretches it to the work area's
  height at its width. Everything is in desktop pixels.
}
unit Server.SnapGeometry;

{$mode objfpc}

interface

uses
  Drawing.Rectangles;

type
  TSnapKind = (SnapNone, SnapLeft, SnapRight, SnapMaximize, SnapVertical);

{ The frame a window with Frame gets snapped Kind in WorkArea. }
function SnappedFrame(Kind: TSnapKind; const WorkArea, Frame: TRectangle): TRectangle;
{ What a title bar drag with the pointer at (X, Y) would snap to: Reach
  pixels from the desktop's left or right edge (Desktop: every display
  together) or from the top of the display it is on (Screen). }
function SnapAtPointer(X, Y: LongInt; const Desktop, Screen: TRectangle; Reach: LongInt): TSnapKind;
{ The client area inside Frame, given the border and title bar sizes. }
function ClientInsideFrame(const Frame: TRectangle; Border, Title: LongInt): TRectangle;
{ The left edge of the frame Width wide that a maximized or snapped
  frame OldFrame turns into when its title bar is dragged at PointerX:
  the pointer stays at the same fraction of the width. }
function LeftUnderPointer(PointerX: LongInt; const OldFrame: TRectangle; Width: LongInt): LongInt;

implementation

function SnappedFrame(Kind: TSnapKind; const WorkArea, Frame: TRectangle): TRectangle;
var
  Middle: LongInt;
begin
  Result := WorkArea;
  Middle := WorkArea.Left + RectangleWidth(WorkArea) div 2;
  case Kind of
    SnapLeft:
      Result.Right := Middle;
    SnapRight:
      Result.Left := Middle;
    SnapVertical:
      begin
        Result.Left := Frame.Left;
        Result.Right := Frame.Right;
      end;
    SnapNone:
      Result := Frame;
  end;
end;

function SnapAtPointer(X, Y: LongInt; const Desktop, Screen: TRectangle; Reach: LongInt): TSnapKind;
begin
  if X < Desktop.Left + Reach then
    Result := SnapLeft
  else if X >= Desktop.Right - Reach then
    Result := SnapRight
  else if Y < Screen.Top + Reach then
    Result := SnapMaximize
  else
    Result := SnapNone;
end;

function ClientInsideFrame(const Frame: TRectangle; Border, Title: LongInt): TRectangle;
begin
  Result.Left := Frame.Left + Border;
  Result.Right := Frame.Right - Border;
  Result.Top := Frame.Top + Border + Title;
  Result.Bottom := Frame.Bottom - Border;
  if Result.Right <= Result.Left then
    Result.Right := Result.Left + 1;
  if Result.Bottom <= Result.Top then
    Result.Bottom := Result.Top + 1;
end;

function LeftUnderPointer(PointerX: LongInt; const OldFrame: TRectangle; Width: LongInt): LongInt;
var
  OldWidth: LongInt;
begin
  OldWidth := RectangleWidth(OldFrame);
  if OldWidth <= 0 then
    Exit(PointerX - Width div 2);
  Result := PointerX - Int64(PointerX - OldFrame.Left) * Width div OldWidth;
end;

end.
