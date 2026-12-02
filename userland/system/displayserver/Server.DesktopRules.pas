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
  The rules of virtual desktops, apart from the windows they apply to
  (so they are checked on the host, tools/ShellTest).

  Desktops are numbered from 0. A window is on one of them, or on every
  one; it is drawn when it is on the desktop shown. When a desktop goes
  its windows join the one before it (the first's join the next, which
  becomes the first), and the desktops after it move down by one; when
  the number of desktops shrinks, the windows of the desktops that went
  join the last one left.
}
unit Server.DesktopRules;

{$mode objfpc}

interface

{ Whether a window on Desktop (or on every desktop) shows while Current
  is shown. }
function ShownOnDesktop(Desktop: LongInt; OnEveryDesktop: Boolean; Current: LongInt): Boolean;
{ The number desktop Desktop has once desktop Removed went. }
function DesktopAfterRemoval(Desktop, Removed: LongInt): LongInt;
{ Where a window on Desktop goes when only Count desktops are left. }
function DesktopAfterShrinking(Desktop, Count: LongInt): LongInt;
{ Count kept to 1..Maximum. }
function ValidDesktopCount(Count, Maximum: LongInt): LongInt;

implementation

function ShownOnDesktop(Desktop: LongInt; OnEveryDesktop: Boolean; Current: LongInt): Boolean;
begin
  Result := OnEveryDesktop or (Desktop = Current);
end;

function DesktopAfterRemoval(Desktop, Removed: LongInt): LongInt;
begin
  if Desktop < Removed then
    Result := Desktop
  else if Desktop > Removed then
    Result := Desktop - 1
  else if Removed > 0 then
    Result := Removed - 1
  else
    Result := 0;
end;

function DesktopAfterShrinking(Desktop, Count: LongInt): LongInt;
begin
  if Desktop >= Count then
    Result := Count - 1
  else
    Result := Desktop;
  if Result < 0 then
    Result := 0;
end;

function ValidDesktopCount(Count, Maximum: LongInt): LongInt;
begin
  Result := Count;
  if Result > Maximum then
    Result := Maximum;
  if Result < 1 then
    Result := 1;
end;

end.
