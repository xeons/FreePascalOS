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
  The display server's rules behind the taskbar: which windows a virtual
  desktop shows and where they go when desktops go (Server.DesktopRules),
  where snapping puts a window (Server.SnapGeometry) and what makes a
  shake (Server.ShakeDetector).
}
unit ShellTest.Server;

{$mode objfpc}
{$H+}

interface

procedure CheckDesktopRules;
procedure CheckSnapGeometry;
procedure CheckShakes;

implementation

uses
  Drawing.Rectangles,
  Server.DesktopRules,
  Server.SnapGeometry,
  Server.ShakeDetector,
  ShellTest.Checks;

procedure CheckDesktopRules;
begin
  Check('desktops: a window on the desktop shown shows', ShownOnDesktop(2, False, 2));
  Check('desktops: a window on another desktop does not', not ShownOnDesktop(1, False, 2));
  Check('desktops: a window on every desktop shows on all', ShownOnDesktop(0, True, 3));
  CheckNumber('desktops: windows before the one removed keep their desktop', DesktopAfterRemoval(1, 2), 1);
  CheckNumber('desktops: the removed desktop''s windows join the one before', DesktopAfterRemoval(2, 2), 1);
  CheckNumber('desktops: the first desktop''s windows join the next', DesktopAfterRemoval(0, 0), 0);
  CheckNumber('desktops: desktops after the removed one move down', DesktopAfterRemoval(3, 1), 2);
  CheckNumber('desktops: fewer desktops: windows join the last left', DesktopAfterShrinking(5, 3), 2);
  CheckNumber('desktops: fewer desktops: others keep theirs', DesktopAfterShrinking(1, 3), 1);
  CheckNumber('desktops: at least one', ValidDesktopCount(0, 16), 1);
  CheckNumber('desktops: at most the maximum', ValidDesktopCount(40, 16), 16);
end;

function SameRectangle(const First, Second: TRectangle): Boolean;
begin
  Result := (First.Left = Second.Left) and (First.Top = Second.Top) and (First.Right = Second.Right) and
    (First.Bottom = Second.Bottom);
end;

procedure CheckSnapGeometry;
var
  Area: TRectangle;
  Frame: TRectangle;
  Desktop: TRectangle;
  Screen: TRectangle;
begin
  Area := MakeRectangle(0, 0, 1280, 770);
  Frame := MakeRectangle(100, 120, 400, 300);
  Check('snap: the left half of the work area',
    SameRectangle(SnappedFrame(SnapLeft, Area, Frame), MakeRectangle(0, 0, 640, 770)));
  Check('snap: the right half of the work area',
    SameRectangle(SnappedFrame(SnapRight, Area, Frame), MakeRectangle(640, 0, 640, 770)));
  Check('snap: maximized fills the work area', SameRectangle(SnappedFrame(SnapMaximize, Area, Frame), Area));
  Check('snap: vertically keeps the width and takes the height',
    SameRectangle(SnappedFrame(SnapVertical, Area, Frame), MakeRectangle(100, 0, 400, 770)));
  Desktop := MakeRectangle(0, 0, 2304, 800);
  Screen := MakeRectangle(1280, 0, 1024, 768);
  Check('snap: the desktop''s left edge snaps left', SnapAtPointer(0, 400, Desktop, Screen, 2) = SnapLeft);
  Check('snap: the desktop''s right edge snaps right', SnapAtPointer(2303, 400, Desktop, Screen, 2) = SnapRight);
  Check('snap: the edge between two displays does not', SnapAtPointer(1280, 400, Desktop, Screen, 2) = SnapNone);
  Check('snap: a display''s top maximizes', SnapAtPointer(1500, 1, Desktop, Screen, 2) = SnapMaximize);
  Check('snap: elsewhere nothing', SnapAtPointer(1500, 300, Desktop, Screen, 2) = SnapNone);
  Check('snap: the client area inside a frame',
    SameRectangle(ClientInsideFrame(MakeRectangle(0, 0, 640, 770), 4, 22), MakeRectangle(4, 26, 632, 740)));
  CheckNumber('snap: dragged away, the pointer stays at the same fraction',
    LeftUnderPointer(320, MakeRectangle(0, 0, 640, 770), 300), 170);
end;

procedure CheckShakes;
var
  Detector: TShakeDetector;
  Shaken: Boolean;
  Time: QWord;
  Index: LongInt;
begin
  StartShakeDetector(Detector, 500);
  Shaken := False;
  Time := 1000;
  { Four quick strokes of 60 pixels. }
  for Index := 1 to 4 do
  begin
    Inc(Time, 80);
    if Odd(Index) then
      Shaken := NoteShakeMotion(Detector, 560, Time, 24) or Shaken
    else
      Shaken := NoteShakeMotion(Detector, 500, Time, 24) or Shaken;
  end;
  Check('shake: quick strokes from side to side shake', Shaken);
  StartShakeDetector(Detector, 500);
  Shaken := False;
  for Index := 1 to 6 do
  begin
    Inc(Time, 80);
    if Odd(Index) then
      Shaken := NoteShakeMotion(Detector, 505, Time, 24) or Shaken
    else
      Shaken := NoteShakeMotion(Detector, 500, Time, 24) or Shaken;
  end;
  Check('shake: small wobbles do not', not Shaken);
  StartShakeDetector(Detector, 500);
  Shaken := False;
  for Index := 1 to 4 do
  begin
    Inc(Time, 600);
    if Odd(Index) then
      Shaken := NoteShakeMotion(Detector, 600, Time, 24) or Shaken
    else
      Shaken := NoteShakeMotion(Detector, 500, Time, 24) or Shaken;
  end;
  Check('shake: slow strokes do not', not Shaken);
end;

end.
