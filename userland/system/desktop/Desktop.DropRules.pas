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
  What dropping files on the desktop does, by where they land and the
  keys held:

    the recycle bin    they go to it (moved)
    a program's icon   the program opens them (they stay: a link)
    the desktop or     Ctrl+Shift or Alt makes shortcuts to them (link),
    a folder's icon    Ctrl copies, Shift moves; with no key they move
                       within a volume and are copied onto another

  The desktop's own icons dragged onto the desktop move to where they
  are let go (Ctrl copies them instead). Dropping files on the folder
  they are in, or a folder into itself, does nothing (CanDropInto).

  Plain logic, checked on the host (make shell-test).
}
unit Desktop.DropRules;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Controls.DragData;

type
  TDesktopDropTarget = (DropOnDesktop, DropOnFolder, DropOnTrash, DropOnProgram);

function DesktopDropEffect(Target: TDesktopDropTarget; SameVolume, ControlHeld, ShiftHeld,
  AltHeld: Boolean): TDropEffect;
{ Whether Paths may go into Folder (not into themselves, nor all of them
  where they already are). }
function CanDropInto(Paths: TStrings; const Folder: string): Boolean;

implementation

uses
  Controls.FileNames;

function DesktopDropEffect(Target: TDesktopDropTarget; SameVolume, ControlHeld, ShiftHeld,
  AltHeld: Boolean): TDropEffect;
begin
  case Target of
    DropOnTrash:
      Exit(DropMove);
    DropOnProgram:
      Exit(DropLink);
  end;
  if AltHeld or (ControlHeld and ShiftHeld) then
    Result := DropLink
  else if ControlHeld then
    Result := DropCopy
  else if ShiftHeld then
    Result := DropMove
  else if SameVolume then
    Result := DropMove
  else
    Result := DropCopy;
end;

{ Path is Folder or inside it. }
function IsSameOrInside(const Path, Folder: string): Boolean;
begin
  Result := (Path = Folder) or ((Length(Path) > Length(Folder)) and (Copy(Path, 1, Length(Folder)) = Folder) and
    ((Folder = '/') or (Path[Length(Folder) + 1] = '/')));
end;

function CanDropInto(Paths: TStrings; const Folder: string): Boolean;
var
  Index: LongInt;
  AllThere: Boolean;
begin
  if Paths.Count = 0 then
    Exit(False);
  AllThere := True;
  for Index := 0 to Paths.Count - 1 do
  begin
    if IsSameOrInside(Folder, Paths[Index]) then
      Exit(False);
    if ParentFolderOf(Paths[Index]) <> Folder then
      AllThere := False;
  end;
  Result := not AllThere;
end;

end.
