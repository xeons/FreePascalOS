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
  What the shared views and dialogs tell the program's standard output
  as things happen, a line each ("dialog TITLE", "affinity PID LIST",
  "password-asked TITLE"...), and where their controls are on the
  screen ("place NAME X Y", pixels), in the same form as the Control
  Panel's and the task manager's own lines, so a test follows them the
  same way.
}
unit SystemPanels.Report;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.Base;

procedure Say(const Text: string);
{ "place NAME X Y": the point (X, Y) of Control (its own pixels) on the
  screen; Window is the window it is in. }
procedure SayPlace(const Name: string; Window: TWindow; Control: TControl; X, Y: LongInt);
{ The same for the middle of Control. }
procedure SayControlPlace(const Name: string; Window: TWindow; Control: TControl);

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Sys.Streams,
  Windowing.Connection;

procedure Say(const Text: string);
begin
  PrintStringLine(Text);
  FlushStream(StandardOutput);
end;

procedure SayPlace(const Name: string; Window: TWindow; Control: TControl; X, Y: LongInt);
begin
  Window.PrepareToReceive;
  Say(Format('place %s %d %d', [Name, Scaled(Window.ScreenLeft) + Control.PixelBounds.Left + X,
    Scaled(Window.ScreenTop) + Control.PixelBounds.Top + Y]));
end;

procedure SayControlPlace(const Name: string; Window: TWindow; Control: TControl);
begin
  SayPlace(Name, Window, Control, RectangleWidth(Control.PixelBounds) div 2,
    RectangleHeight(Control.PixelBounds) div 2);
end;

end.
