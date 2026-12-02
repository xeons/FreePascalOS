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
  Shaking a window: dragging it quickly from side to side by its title
  bar (Server.ShakeDetector tells) minimizes every other window of the
  programs on the desktop shown, and shaking it again brings those back.

  The windows minimized are the top-level windows of the programs (not
  the shell's, not desktops) shown on the virtual desktop shown; they
  are remembered until the next shake, which restores the ones still
  minimized, unless other windows were shown since: then those are
  minimized as well.
}
unit Server.Shaking;

{$mode objfpc}
{$H+}

interface

uses
  Server.Windows;

{ The title bar drag of Window starts with the pointer at X. }
procedure StartShakeWatch(Window: TServerWindow; X: LongInt);
{ The pointer moved to X during that drag: minimizes or restores the
  other windows if it was shaken. }
procedure NoteDragForShake(Window: TServerWindow; X: LongInt);

implementation

uses
  Windowing.Protocol,
  Sys.Time,
  Server.ShakeDetector,
  Server.Clients,
  Server.Shell,
  Server.WindowStates,
  Server.ScreenLock;

const
  { Logical units a stroke must go. }
  MinimumStroke = 24;

var
  Detector: TShakeDetector;
  { The windows the last shake minimized. }
  Minimized: array of LongWord;

procedure StartShakeWatch(Window: TServerWindow; X: LongInt);
begin
  StartShakeDetector(Detector, X);
end;

{ The other windows a shake of Window minimizes. }
function IsShakenAway(Candidate, Window: TServerWindow): Boolean;
begin
  Result := (Candidate <> Window) and IsTopLevelWindow(Candidate) and Candidate.Visible and
    WindowUsable(Candidate) and not IsShell(TClient(Candidate.Client));
end;

procedure ShakeOthers(Window: TServerWindow);
var
  Index: LongInt;
  Others: array of TServerWindow;
  Restored: TServerWindow;
begin
  Others := nil;
  for Index := 0 to WindowCount - 1 do
    if IsShakenAway(Windows[Index], Window) then
      Insert(Windows[Index], Others, Length(Others));
  if Length(Others) > 0 then
  begin
    Minimized := nil;
    for Index := 0 to High(Others) do
    begin
      MinimizeWindow(Others[Index]);
      Insert(Others[Index].Id, Minimized, Length(Minimized));
    end;
    Exit;
  end;
  { Nothing else is shown: the windows the last shake took away come
    back, below the one shaken. }
  for Index := 0 to High(Minimized) do
  begin
    Restored := FindWindow(Minimized[Index]);
    if (Restored <> nil) and Restored.Minimized then
      ManageWindow(Restored, ManageRestore);
  end;
  Minimized := nil;
  ManageWindow(Window, ManageActivate);
end;

procedure NoteDragForShake(Window: TServerWindow; X: LongInt);
begin
  if NoteShakeMotion(Detector, X, UptimeMilliseconds, WindowMetric(Window, MinimumStroke)) then
    ShakeOthers(Window);
end;

end.
