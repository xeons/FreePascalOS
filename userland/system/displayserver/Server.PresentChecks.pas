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
  Checking what goes to the screen (displayserver --check-presents).

  Every present pass (Server.Presentation) is counted with the pixels it
  wrote and the time it took; a pass over a whole screen is timed on its
  own, the cost of presenting a full frame on that display. Every
  surface of a pair a program shows (Windowing.SurfacePairs) is copied
  as it is shown, and compared when the program shows the other one: a
  program that drew in the surface the server showed would have shown a
  picture half drawn. ReportPresentChecksNow prints the counts (at most
  once a second, when something was counted since):

    displayserver: presents: PASSES passes, PIXELS pixels; full
    screen: COUNT at FASTEST-SLOWEST us; surfaces shown: SHOWN, drawn
    in while shown: CHANGED
}
unit Server.PresentChecks;

{$mode objfpc}
{$H+}

interface

uses
  Server.Windows;

var
  CheckingPresents: Boolean;

{ A pass over Pixels pixels of display Display that took Nanoseconds. }
procedure NotePresentPass(Display: LongInt; Pixels, Nanoseconds: Int64);
{ The window is about to show another surface of its pair: the one it
  shows must be as it was shown. }
procedure CheckShownSurfaceKept(Window: TServerWindow);
{ The window shows a surface of its pair from now on. }
procedure NoteSurfaceShown(Window: TServerWindow);
procedure ReportPresentChecksNow;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Streams,
  Drawing.Surfaces,
  Server.Screen;

const
  ReportInterval = 1000;

var
  Passes: QWord;
  PixelsPresented: QWord;
  FullScreenPasses: QWord;
  FastestFullScreen: Int64;
  SlowestFullScreen: Int64;
  SurfacesShown: QWord;
  SurfacesChanged: QWord;
  CountedSinceReport: Boolean;
  LastReportAt: Int64;

procedure NotePresentPass(Display: LongInt; Pixels, Nanoseconds: Int64);
var
  Screen: PScreen;
begin
  Inc(Passes);
  Inc(PixelsPresented, Pixels);
  CountedSinceReport := True;
  Screen := ScreenByNumber(Display);
  if (Screen = nil) or (Pixels < Int64(Screen^.Device.Width) * Screen^.Device.Height) then
    Exit;
  if (FullScreenPasses = 0) or (Nanoseconds < FastestFullScreen) then
    FastestFullScreen := Nanoseconds;
  if (FullScreenPasses = 0) or (Nanoseconds > SlowestFullScreen) then
    SlowestFullScreen := Nanoseconds;
  Inc(FullScreenPasses);
end;

function PictureSize(Window: TServerWindow): LongInt;
begin
  Result := Window.Surface.Width * Window.Surface.Height;
end;

procedure CheckShownSurfaceKept(Window: TServerWindow);
var
  Y: LongInt;
  Width: LongInt;
begin
  if not CheckingPresents or (Window.Surface.Pixels = nil) or (Length(Window.ShownPictureCopy) <> PictureSize(Window)) then
    Exit;
  Width := Window.Surface.Width;
  for Y := 0 to Window.Surface.Height - 1 do
    if CompareDWord(SurfaceLine(Window.Surface, Y)^, Window.ShownPictureCopy[Y * Width], Width) <> 0 then
    begin
      Inc(SurfacesChanged);
      WriteString(StandardOutput, Format('displayserver: window %u drew in the surface shown (line %d)'#10,
        [Window.Id, Y]));
      FlushStream(StandardOutput);
      Exit;
    end;
end;

procedure NoteSurfaceShown(Window: TServerWindow);
var
  Y: LongInt;
  Width: LongInt;
begin
  if not CheckingPresents or (Window.Surface.Pixels = nil) then
    Exit;
  Inc(SurfacesShown);
  CountedSinceReport := True;
  SetLength(Window.ShownPictureCopy, PictureSize(Window));
  Width := Window.Surface.Width;
  for Y := 0 to Window.Surface.Height - 1 do
    Move(SurfaceLine(Window.Surface, Y)^, Window.ShownPictureCopy[Y * Width], Width * SizeOf(LongWord));
end;

procedure ReportPresentChecksNow;
var
  Now: Int64;
begin
  if not CheckingPresents or not CountedSinceReport then
    Exit;
  Now := KernelGetTime(TimeUptimeMilliseconds);
  if Now - LastReportAt < ReportInterval then
    Exit;
  LastReportAt := Now;
  CountedSinceReport := False;
  WriteString(StandardOutput, Format('displayserver: presents: %u passes, %u pixels; full screen: %u at %d-%d us; ' +
    'surfaces shown: %u, drawn in while shown: %u'#10, [Passes, PixelsPresented, FullScreenPasses,
    FastestFullScreen div 1000, SlowestFullScreen div 1000, SurfacesShown, SurfacesChanged]));
  FlushStream(StandardOutput);
end;

end.
