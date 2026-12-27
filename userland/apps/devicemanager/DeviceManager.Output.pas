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
  What the Device Manager tells its standard output, a line each (the
  program's header lists them), with where things are on the screen
  ("place NAME X Y", screen pixels) for a test or a screenshot plan to
  click what it needs.
}
unit DeviceManager.Output;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Windowing.Windows;

procedure Say(const Text: string);
{ "place NAME X Y": the middle of Control, a control of Window. }
procedure SayControlPlace(const Name: string; Window: TWindow; Control: TControl);


var
  { --say-page: each page shown is said a line at a time ("page-line
    TEXT", then "page-end KEY"), for the tests. }
  SayPageLines: Boolean = False;

implementation

uses
  SysUtils,
  Sys.Streams,
  Drawing.Rectangles,
  Windowing.Connection;

procedure Say(const Text: string);
begin
  PrintStringLine('devicemanager: ' + Text);
  FlushStream(StandardOutput);
end;

procedure SayControlPlace(const Name: string; Window: TWindow; Control: TControl);
var
  Bounds: TRectangle;
begin
  Window.PrepareToReceive;
  Bounds := Control.PixelBounds;
  Say(Format('place %s %d %d', [Name, Scaled(Window.ScreenLeft) + (Bounds.Left + Bounds.Right) div 2,
    Scaled(Window.ScreenTop) + (Bounds.Top + Bounds.Bottom) div 2]));
end;

end.
