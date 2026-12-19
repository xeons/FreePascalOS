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
  Showing the desktop: every window of the virtual desktop shown is
  minimized (the show-desktop button at the end of the taskbar,
  Super+D), and doing it again with nothing shown since brings back the
  ones it minimized. Minimizing all but the active window (Super+Home)
  is remembered the same way.
}
unit Desktop.ShowDesktop;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.WindowList;

{ Minimizes the shown windows of desktop Current, or brings back the
  ones minimized so when none is shown. }
procedure ToggleShowDesktop(WindowList: TWindowList; Current: LongInt);
{ Minimizes the shown windows of desktop Current but the active one, or
  brings them back. }
procedure ToggleMinimizeOthers(WindowList: TWindowList; Current: LongInt);

implementation

uses
  SysUtils,
  Windowing.Protocol,
  Windowing.Shell,
  Desktop.Report;

var
  Remembered: TLongWordArray;

{ A window of desktop Current on the screen now. }
function IsShownOn(const Entry: TTaskWindow; Current: LongInt): Boolean;
begin
  Result := ((Entry.Flags and ShellWindowVisible) <> 0) and (((Entry.Flags and ShellWindowAllDesktops) <> 0) or
    (Entry.Desktop = Current));
end;

procedure MinimizeOrBringBack(WindowList: TWindowList; Current: LongInt; KeepActive: Boolean);
var
  Index: LongInt;
  Entry: TTaskWindow;
  Order, Minimized: TLongWordArray;
begin
  { Taken in the order they were active, the last first, so that
    bringing them back stacks them as they were. }
  Order := WindowList.WindowsByActivation;
  Minimized := nil;
  for Index := 0 to High(Order) do
  begin
    Entry := WindowList[WindowList.IndexOf(Order[Index])];
    if not IsShownOn(Entry, Current) then
      Continue;
    if KeepActive and ((Entry.Flags and ShellWindowActive) <> 0) then
      Continue;
    ManageWindow(Entry.Id, ManageMinimize);
    Insert(Entry.Id, Minimized, Length(Minimized));
  end;
  if Length(Minimized) > 0 then
  begin
    Remembered := Minimized;
    Say('show-desktop minimized ' + IntToStr(Length(Minimized)));
    Exit;
  end;
  { Nothing was shown: back come the windows minimized last time, the
    one active last on top and active again, the others below it in the
    order they had. }
  for Index := High(Remembered) downto 0 do
    if WindowList.IndexOf(Remembered[Index]) >= 0 then
      ManageWindow(Remembered[Index], ManageActivate);
  Say('show-desktop restored ' + IntToStr(Length(Remembered)));
  Remembered := nil;
end;

procedure ToggleShowDesktop(WindowList: TWindowList; Current: LongInt);
begin
  MinimizeOrBringBack(WindowList, Current, False);
end;

procedure ToggleMinimizeOthers(WindowList: TWindowList; Current: LongInt);
begin
  MinimizeOrBringBack(WindowList, Current, True);
end;

end.
