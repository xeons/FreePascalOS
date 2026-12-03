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
  The arithmetic of windows' frames, apart from any window, so the
  display server and programs agree on it and it can be checked on the
  host.

  A framed window's frame is the border round its client area and the
  title bar above it (FrameExtentsFor); a program that places a window
  by its outer edges (a toolkit whose forms count the frame) adds them.

  Which title buttons a window has follows its flags (TitleButtonShown):
  close unless WindowNoCloseButton; maximize when it is resizable,
  unless WindowNoMaximizeButton; minimize when it is resizable or
  WindowMinimizable, unless WindowNoMinimizeButton. They sit at the
  right of the title bar, close outermost (TitleButtonSlot).

  A window's border style (WindowFlagsForBorder) names the usual kinds
  of frame - none, a fixed one, a sizable one, a dialog's, a tool
  window's - as the flags that make them.

  Size limits: a border dragged keeps the client area within a minimum
  and a maximum (ConstrainSpan), moving the edge that was dragged.

  Displays: which of several displays (their rectangles on the desktop)
  a point or a rectangle is on - the one holding the point, else the
  nearest; the one a rectangle overlaps most, else the nearest to its
  middle.
}
unit Windowing.WindowGeometry;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Windowing.Protocol;

type
  { Logical units round a client area. }
  TFrameExtents = record
    Left: LongInt;
    Top: LongInt;
    Right: LongInt;
    Bottom: LongInt;
  end;

  TTitleButton = (TitleButtonClose, TitleButtonMaximize, TitleButtonMinimize);

  { The kinds of frame a window may have: none (a splash screen, a
    pop-up); fixed (framed, the borders do not drag); sizable; a
    dialog's (fixed, no minimize or maximize button); a tool window's
    (a palette: fixed, only a close button, not on the taskbar); a
    sizable tool window's. }
  TWindowBorderStyle = (BorderNone, BorderFixed, BorderSizable, BorderDialog, BorderTool, BorderSizableTool);

  TDisplayRectangles = array of TRectangle;

{ The frame round a window with Flags: BorderWidth on every side and
  TitleHeight more on top if WindowFramed, nothing otherwise (logical
  units, the theme's). }
function FrameExtentsFor(Flags: LongWord; BorderWidth, TitleHeight: LongInt): TFrameExtents;
{ The outer rectangle of a client area Client with Frame round it, and
  back. }
function OuterRectangle(const Client: TRectangle; const Frame: TFrameExtents): TRectangle;
function InnerRectangle(const Outer: TRectangle; const Frame: TFrameExtents): TRectangle;
{ Whether a framed window with Flags shows Button. }
function TitleButtonShown(Flags: LongWord; Button: TTitleButton): Boolean;
{ Button's place among those shown, 0 the rightmost; -1 if not shown. }
function TitleButtonSlot(Flags: LongWord; Button: TTitleButton): LongInt;
{ How many title buttons a framed window with Flags shows. }
function TitleButtonCount(Flags: LongWord): LongInt;
{ The flags a frame of Style makes, with the title buttons asked for
  (a style that has no such button ignores the wish: a dialog never
  minimizes, a window without a frame has no buttons at all). }
function WindowFlagsForBorder(Style: TWindowBorderStyle; Minimize, Maximize, Close: Boolean): LongWord;
{ Keeps the span Start..Finish (a client area's edges along one axis,
  pixels) at least Minimum and, if Maximum > 0, at most Maximum long,
  moving Start if StartMoves (its edge was dragged), else Finish. }
procedure ConstrainSpan(var Start, Finish: LongInt; StartMoves: Boolean; Minimum, Maximum: LongInt);
{ The display (an index of Displays) holding (X, Y), else the nearest;
  -1 if there are none. }
function DisplayIndexAtPoint(const Displays: TDisplayRectangles; X, Y: LongInt): LongInt;
{ The display Area overlaps most, else the one nearest its middle; -1
  if there are none. }
function DisplayIndexForArea(const Displays: TDisplayRectangles; const Area: TRectangle): LongInt;

implementation

function FrameExtentsFor(Flags: LongWord; BorderWidth, TitleHeight: LongInt): TFrameExtents;
begin
  FillChar(Result, SizeOf(Result), 0);
  if (Flags and WindowFramed) = 0 then
    Exit;
  Result.Left := BorderWidth;
  Result.Right := BorderWidth;
  Result.Bottom := BorderWidth;
  Result.Top := BorderWidth + TitleHeight;
end;

function OuterRectangle(const Client: TRectangle; const Frame: TFrameExtents): TRectangle;
begin
  Result.Left := Client.Left - Frame.Left;
  Result.Top := Client.Top - Frame.Top;
  Result.Right := Client.Right + Frame.Right;
  Result.Bottom := Client.Bottom + Frame.Bottom;
end;

function InnerRectangle(const Outer: TRectangle; const Frame: TFrameExtents): TRectangle;
begin
  Result.Left := Outer.Left + Frame.Left;
  Result.Top := Outer.Top + Frame.Top;
  Result.Right := Outer.Right - Frame.Right;
  Result.Bottom := Outer.Bottom - Frame.Bottom;
  if Result.Right < Result.Left then
    Result.Right := Result.Left;
  if Result.Bottom < Result.Top then
    Result.Bottom := Result.Top;
end;

function TitleButtonShown(Flags: LongWord; Button: TTitleButton): Boolean;
var
  Resizable: Boolean;
begin
  Resizable := (Flags and WindowResizable) <> 0;
  case Button of
    TitleButtonClose:
      Result := (Flags and WindowNoCloseButton) = 0;
    TitleButtonMaximize:
      Result := Resizable and ((Flags and WindowNoMaximizeButton) = 0);
  else
    Result := (Resizable or ((Flags and WindowMinimizable) <> 0)) and ((Flags and WindowNoMinimizeButton) = 0);
  end;
end;

function TitleButtonSlot(Flags: LongWord; Button: TTitleButton): LongInt;
var
  Other: TTitleButton;
begin
  if not TitleButtonShown(Flags, Button) then
    Exit(-1);
  Result := 0;
  Other := Low(TTitleButton);
  while Other < Button do
  begin
    if TitleButtonShown(Flags, Other) then
      Inc(Result);
    Other := Succ(Other);
  end;
end;

function TitleButtonCount(Flags: LongWord): LongInt;
var
  Button: TTitleButton;
begin
  Result := 0;
  for Button := Low(TTitleButton) to High(TTitleButton) do
    if TitleButtonShown(Flags, Button) then
      Inc(Result);
end;

function WindowFlagsForBorder(Style: TWindowBorderStyle; Minimize, Maximize, Close: Boolean): LongWord;
begin
  case Style of
    BorderNone:
      Exit(0);
    BorderFixed:
      begin
        Result := WindowFramed;
        if Minimize then
          Result := Result or WindowMinimizable;
      end;
    BorderSizable:
      begin
        Result := WindowFramed or WindowResizable;
        if not Minimize then
          Result := Result or WindowNoMinimizeButton;
        if not Maximize then
          Result := Result or WindowNoMaximizeButton;
      end;
    BorderDialog:
      Result := WindowFramed;
    BorderTool:
      Result := WindowFramed or WindowNoTaskbar;
  else
    Result := WindowFramed or WindowResizable or WindowNoTaskbar or WindowNoMinimizeButton or WindowNoMaximizeButton;
  end;
  if not Close then
    Result := Result or WindowNoCloseButton;
end;

procedure ConstrainSpan(var Start, Finish: LongInt; StartMoves: Boolean; Minimum, Maximum: LongInt);
var
  Length: LongInt;
begin
  Length := Finish - Start;
  if (Maximum > 0) and (Maximum < Minimum) then
    Maximum := Minimum;
  if Length < Minimum then
    Length := Minimum
  else if (Maximum > 0) and (Length > Maximum) then
    Length := Maximum
  else
    Exit;
  if StartMoves then
    Start := Finish - Length
  else
    Finish := Start + Length;
end;

{ How far (X, Y) is from Rectangle, squared (0 inside). }
function DistanceSquared(const Rectangle: TRectangle; X, Y: LongInt): Int64;
var
  DeltaX: Int64;
  DeltaY: Int64;
begin
  DeltaX := 0;
  DeltaY := 0;
  if X < Rectangle.Left then
    DeltaX := Rectangle.Left - X
  else if X >= Rectangle.Right then
    DeltaX := X - Rectangle.Right + 1;
  if Y < Rectangle.Top then
    DeltaY := Rectangle.Top - Y
  else if Y >= Rectangle.Bottom then
    DeltaY := Y - Rectangle.Bottom + 1;
  Result := DeltaX * DeltaX + DeltaY * DeltaY;
end;

function DisplayIndexAtPoint(const Displays: TDisplayRectangles; X, Y: LongInt): LongInt;
var
  Index: LongInt;
  Best: Int64;
  Distance: Int64;
begin
  Result := -1;
  Best := High(Int64);
  for Index := 0 to High(Displays) do
  begin
    Distance := DistanceSquared(Displays[Index], X, Y);
    if Distance < Best then
    begin
      Best := Distance;
      Result := Index;
    end;
  end;
end;

function DisplayIndexForArea(const Displays: TDisplayRectangles; const Area: TRectangle): LongInt;
var
  Index: LongInt;
  Common: TRectangle;
  Overlap: Int64;
  Best: Int64;
begin
  Result := -1;
  Best := 0;
  for Index := 0 to High(Displays) do
    if IntersectRectangles(Displays[Index], Area, Common) then
    begin
      Overlap := Int64(RectangleWidth(Common)) * RectangleHeight(Common);
      if Overlap > Best then
      begin
        Best := Overlap;
        Result := Index;
      end;
    end;
  if Result < 0 then
    Result := DisplayIndexAtPoint(Displays, (Area.Left + Area.Right) div 2, (Area.Top + Area.Bottom) div 2);
end;

end.
