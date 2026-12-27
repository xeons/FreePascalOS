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
  Following the displays' drivers: a display's driver may stop and
  start again (the device manager's restart or rebind) while the server
  has the display open (docs/architecture/stop-and-start.md, "The
  display hold").

  Twice a second each screen's display is asked whether it is still
  there (Sys.Display.DisplayIsPresent). A screen whose display went
  keeps its place on the desktop and its back buffer - windows go on
  being composed - but shows nowhere ("displayserver: display N lost its
  driver"). Once the display answers again it is mapped anew
  (ReconnectDisplay), set back to the screen's size if the new driver
  came up at another, its pointer given again, and the whole screen
  presented ("displayserver: display N back, WxH").
}
unit Server.ScreenPresence;

{$mode objfpc}{$H+}

interface

{ How long the server may wait before the next look (milliseconds). }
function ScreenPresenceWaitTime: Int64;
{ Looks, when it is time. }
procedure FollowScreenPresence;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Display,
  Sys.Streams,
  Sys.Time,
  Server.Rotation,
  Server.Screen,
  Server.Composer;

const
  ProbeIntervalMilliseconds = 500;

var
  NextProbe: QWord;
  Lost: array[0..MaximumScreens - 1] of Boolean;

function ScreenPresenceWaitTime: Int64;
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  if NextProbe = 0 then
    NextProbe := Now + ProbeIntervalMilliseconds;
  if NextProbe <= Now then
    Exit(0);
  Result := Int64(NextProbe - Now);
end;

procedure Say(const Text: string);
begin
  WriteString(StandardOutput, 'displayserver: ' + Text + #10);
end;

procedure BringBack(Index: LongInt);
var
  Screen: PScreen;
  PanelWidth: LongInt;
  PanelHeight: LongInt;
begin
  Screen := @Screens[Index];
  if ReconnectDisplay(Screen^.Device) <> ErrorNone then
    Exit;
  { The new driver at another size: the screen's is set again (the
    panel's: a turned screen's back buffer is turned). }
  PanelWidth := Screen^.BackBuffer.Width;
  PanelHeight := Screen^.BackBuffer.Height;
  if RotationIsQuarter(Screen^.Rotation) then
  begin
    PanelWidth := Screen^.BackBuffer.Height;
    PanelHeight := Screen^.BackBuffer.Width;
  end;
  if ((Screen^.Device.Width <> LongWord(PanelWidth)) or (Screen^.Device.Height <> LongWord(PanelHeight))) and
     (SetDisplayMode(Screen^.Device, PanelWidth, PanelHeight) <> ErrorNone) then
    Say(Format('display %d came back at %ux%u, not its %dx%d', [Index, Screen^.Device.Width,
      Screen^.Device.Height, PanelWidth, PanelHeight]));
  { The device's cursor is the new driver's: given again. }
  Screen^.HardwareCursorShown := False;
  Screen^.HardwareCursorKey := 0;
  Screen^.HardwareCursorX := Low(LongInt);
  AddDamage(Screen^.Bounds);
  Lost[Index] := False;
  Say(Format('display %d back, %ux%u', [Index, Screen^.Device.Width, Screen^.Device.Height]));
end;

procedure FollowScreenPresence;
var
  Index: LongInt;
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  if Now < NextProbe then
    Exit;
  NextProbe := Now + ProbeIntervalMilliseconds;
  for Index := 0 to ScreenCount - 1 do
    if Lost[Index] then
      BringBack(Index)
    else if not DisplayIsPresent(Screens[Index].Device) then
    begin
      Lost[Index] := True;
      Say(Format('display %d lost its driver', [Index]));
      { Back already (a quick restart): mapped again at once. }
      BringBack(Index);
    end;
end;

end.
