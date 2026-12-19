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
  What the installer prints on its standard output, a line each, at
  once (a test reads it while the installer runs): "page NAME" when a
  page shows, "place NAME X Y" for the controls a test clicks (screen
  pixels), "step TITLE", "finished ok|failed".
}
unit Installer.Output;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.Base;

procedure Say(const Text: string);
{ "place NAME X Y" for the middle of Control, in Window. }
procedure TellMiddle(Window: TWindow; const Name: string; Control: TControl);

implementation

uses
  SysUtils,
  Sys.Streams,
  Drawing.Rectangles,
  Windowing.Connection;

procedure Say(const Text: string);
begin
  PrintStringLine(Text);
  FlushStream(StandardOutput);
end;

procedure TellMiddle(Window: TWindow; const Name: string; Control: TControl);
begin
  Say(Format('place %s %d %d', [Name,
    Scaled(Window.ScreenLeft) + Control.PixelBounds.Left + RectangleWidth(Control.PixelBounds) div 2,
    Scaled(Window.ScreenTop) + Control.PixelBounds.Top + RectangleHeight(Control.PixelBounds) div 2]));
end;

end.
