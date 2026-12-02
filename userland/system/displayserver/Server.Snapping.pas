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
  Snapping: a window filling half of its display's work area, or the
  work area's height, by a drag or by the shell (Super+Left and
  Super+Right: ManageSnapLeft, ManageSnapRight, ManageMaximizeVertically).

  A title bar dragged until the pointer touches the left or right edge
  of the desktop shows an outline of that half, the top of a display an
  outline of the work area; let go there, the window snaps (or is
  maximized). A top border let go at the top of the display stretches
  the window to the work area's height. A snapped window keeps the size
  it had (RestoreBounds, as a maximized one does): restoring it, or
  dragging it away by its title bar, gives that back, the pointer at
  the same place along the title bar. The shell may also place a
  window anywhere (ManagePlace: cascading, tiling). Where things go is
  Server.SnapGeometry.
}
unit Server.Snapping;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Server.SnapGeometry,
  Server.Windows;

{ Snaps the window Kind (SnapMaximize maximizes it); a window that
  cannot be resized is left as it is. }
procedure SnapWindow(Window: TServerWindow; Kind: TSnapKind);
{ Gives a snapped window the size it had. }
procedure RestoreSnapped(Window: TServerWindow);
{ ManagePlace: the frame at Left, Top, Width x Height, logical units of
  the desktop. }
procedure PlaceWindowFrame(Window: TServerWindow; Left, Top, Width, Height: LongInt);
{ A title bar drag of a maximized or snapped window has started moving
  it: it takes back the size it had, under the pointer at (PointerX,
  PointerY), and its new client area is returned (the drag goes on from
  there). }
function UnsnapForDrag(Window: TServerWindow; PointerX: LongInt): TRectangle;
{ The pointer moved while the window's title bar is dragged: the
  outline of where letting go would snap it, or none. }
procedure ShowSnapPreview(Window: TServerWindow; PointerX, PointerY: LongInt);
{ The title bar drag ended at (PointerX, PointerY): snaps the window if
  the pointer is at an edge. }
procedure FinishSnapDrag(Window: TServerWindow; PointerX, PointerY: LongInt);
{ A top border drag ended at PointerY: True (and the window stretched to
  the work area's height) if that is the top of the display. }
function FinishBorderSnap(Window: TServerWindow; PointerY: LongInt): Boolean;

implementation

uses
  Windowing.Protocol,
  Windowing.Theme,
  Server.Theme,
  Server.Screen,
  Server.Desktop,
  Server.Composer,
  Server.WorkAreas,
  Server.Scale,
  Server.Actions;

const
  { Logical units from an edge that count as touching it. }
  EdgeReach = 2;

var
  { The snap the outline shows (SnapNone: no outline of ours). }
  PreviewKind: TSnapKind;

function CanResize(Window: TServerWindow): Boolean;
begin
  Result := IsFramed(Window) and ((Window.Flags and WindowResizable) <> 0);
end;

function ClientForFrame(Window: TServerWindow; const Frame: TRectangle): TRectangle;
begin
  Result := ClientInsideFrame(Frame, WindowMetric(Window, Theme.BorderWidth), WindowMetric(Window, Theme.TitleHeight));
end;

function OtherSide(Kind: TSnapKind): TSnapKind;
begin
  if Kind = SnapLeft then
    Result := SnapRight
  else
    Result := SnapLeft;
end;

function RectanglesEqual(const First, Second: TRectangle): Boolean;
begin
  Result := (First.Left = Second.Left) and (First.Top = Second.Top) and (First.Right = Second.Right) and
    (First.Bottom = Second.Bottom);
end;

procedure SnapWindow(Window: TServerWindow; Kind: TSnapKind);
var
  Frame: TRectangle;
begin
  if not CanResize(Window) or (Kind = SnapNone) then
    Exit;
  if Kind = SnapMaximize then
  begin
    if Window.Maximized then
      Exit;
    if Window.Snapped then
    begin
      { The size before snapping stays the one to go back to. }
      Window.Snapped := False;
      MaximizeAgain(Window);
    end
    else
      ToggleMaximized(Window);
    Exit;
  end;
  Frame := SnappedFrame(Kind, WorkArea(WindowScreen(Window)), FrameRectangle(Window));
  if Window.Snapped and (Kind in [SnapLeft, SnapRight]) then
  begin
    { Snapped to this side already: nothing; to the other side: the
      size it had comes back (Super+Left, then Super+Right). }
    if RectanglesEqual(ClientRectangle(Window), ClientForFrame(Window, Frame)) then
      Exit;
    if RectanglesEqual(ClientRectangle(Window), ClientForFrame(Window, SnappedFrame(OtherSide(Kind),
       WorkArea(WindowScreen(Window)), FrameRectangle(Window)))) then
    begin
      RestoreSnapped(Window);
      Exit;
    end;
  end;
  if not Window.Maximized and not Window.Snapped then
    Window.RestoreBounds := ClientRectangle(Window);
  Window.Maximized := False;
  Window.Snapped := True;
  RequestResize(Window, ClientForFrame(Window, Frame));
end;

procedure RestoreSnapped(Window: TServerWindow);
begin
  if not Window.Snapped then
    Exit;
  Window.Snapped := False;
  RequestResize(Window, Window.RestoreBounds);
end;

procedure PlaceWindowFrame(Window: TServerWindow; Left, Top, Width, Height: LongInt);
var
  Frame: TRectangle;
  Scale: LongWord;
begin
  if not IsFramed(Window) or (Width <= 0) or (Height <= 0) then
    Exit;
  LogicalToDesktop(Left, Top, Frame.Left, Frame.Top);
  Scale := NearestScreen(Frame.Left, Frame.Top)^.ScalePercent;
  Frame.Right := Frame.Left + LogicalToPixels(Width, Scale);
  Frame.Bottom := Frame.Top + LogicalToPixels(Height, Scale);
  Window.Maximized := False;
  Window.Snapped := False;
  if CanResize(Window) then
    RequestResize(Window, ClientForFrame(Window, Frame))
  else
    MoveWindowTo(Window, Frame.Left + WindowMetric(Window, Theme.BorderWidth),
      Frame.Top + WindowMetric(Window, Theme.BorderWidth) + WindowMetric(Window, Theme.TitleHeight));
  SettleWindowOnScreen(Window);
end;

function UnsnapForDrag(Window: TServerWindow; PointerX: LongInt): TRectangle;
var
  OldFrame: TRectangle;
  Width: LongInt;
  Left: LongInt;
begin
  OldFrame := FrameRectangle(Window);
  Result := Window.RestoreBounds;
  Width := RectangleWidth(Result) + 2 * WindowMetric(Window, Theme.BorderWidth);
  Left := LeftUnderPointer(PointerX, OldFrame, Width) + WindowMetric(Window, Theme.BorderWidth);
  { The title bar stays where it was: the client area's top too. }
  Result := MakeRectangle(Left, Window.ClientTop, RectangleWidth(Result), RectangleHeight(Result));
  Window.Maximized := False;
  Window.Snapped := False;
  RequestResize(Window, Result);
end;

function ReachOf(Window: TServerWindow): LongInt;
begin
  Result := WindowMetric(Window, EdgeReach);
  if Result < 1 then
    Result := 1;
end;

function KindAt(Window: TServerWindow; PointerX, PointerY: LongInt): TSnapKind;
begin
  if not CanResize(Window) then
    Exit(SnapNone);
  Result := SnapAtPointer(PointerX, PointerY, DesktopBounds, NearestScreen(PointerX, PointerY)^.Bounds,
    ReachOf(Window));
end;

procedure HidePreview;
begin
  if PreviewKind = SnapNone then
    Exit;
  if OutlineVisible then
    AddDamage(Outline);
  OutlineVisible := False;
  PreviewKind := SnapNone;
end;

procedure ShowSnapPreview(Window: TServerWindow; PointerX, PointerY: LongInt);
var
  Kind: TSnapKind;
  Area: TRectangle;
begin
  Kind := KindAt(Window, PointerX, PointerY);
  if Kind = PreviewKind then
    Exit;
  HidePreview;
  if Kind = SnapNone then
    Exit;
  Area := WorkArea(NearestScreen(PointerX, PointerY));
  Outline := SnappedFrame(Kind, Area, FrameRectangle(Window));
  OutlineVisible := True;
  PreviewKind := Kind;
  AddDamage(Outline);
end;

procedure FinishSnapDrag(Window: TServerWindow; PointerX, PointerY: LongInt);
var
  Kind: TSnapKind;
begin
  HidePreview;
  Kind := KindAt(Window, PointerX, PointerY);
  if Kind <> SnapNone then
    SnapWindow(Window, Kind);
end;

function FinishBorderSnap(Window: TServerWindow; PointerY: LongInt): Boolean;
begin
  Result := CanResize(Window) and (PointerY < WindowScreen(Window)^.Bounds.Top + ReachOf(Window));
  if Result then
    SnapWindow(Window, SnapVertical);
end;

end.
