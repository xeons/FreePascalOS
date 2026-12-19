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
  What the control gallery prints on its standard output: a line for
  each thing that happens, at once (a test reads it while the gallery
  runs), and where its controls are on the screen ("place NAME X Y",
  screen pixels), so a test can click them.
}
unit Gallery.Output;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.Base;

procedure Say(const Text: string);
{ "place NAME X Y": the point (X, Y) of Control's pixels, Control being
  in Window (a dialog's controls are in the dialog). }
procedure TellPlace(Window: TWindow; const Name: string; Control: TControl; X, Y: LongInt);
{ The same for the middle of Control. }
procedure TellMiddle(Window: TWindow; const Name: string; Control: TControl);
{ A name fit for a place line: spaces made dashes. }
function PlaceName(const Text: string): string;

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

procedure TellPlace(Window: TWindow; const Name: string; Control: TControl; X, Y: LongInt);
begin
  Say(Format('place %s %d %d', [Name, Scaled(Window.ScreenLeft) + Control.PixelBounds.Left + X,
    Scaled(Window.ScreenTop) + Control.PixelBounds.Top + Y]));
end;

procedure TellMiddle(Window: TWindow; const Name: string; Control: TControl);
begin
  TellPlace(Window, Name, Control, RectangleWidth(Control.PixelBounds) div 2,
    RectangleHeight(Control.PixelBounds) div 2);
end;

function PlaceName(const Text: string): string;
begin
  Result := StringReplace(Text, ' ', '-', [rfReplaceAll]);
end;

end.
