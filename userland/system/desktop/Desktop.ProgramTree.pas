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
  The Start menu's All Programs as rows: a folder for each category
  with programs, and under an open folder its programs, one step in.
  Sorted by name, the folders and the programs in each are in
  alphabetical order; otherwise the folders are in the categories'
  order and the programs as given. A folder holding a new program is
  highlighted as the program is.

  Plain values, checked on the host (tools/ShellTest).
}
unit Desktop.ProgramTree;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TTreeProgram = record
    Command: string;
    Caption: string;
    { The folder it is in (its category's name) and that folder's place
      in the categories' order. }
    Folder: string;
    FolderOrder: LongInt;
    IsNew: Boolean;
  end;
  TTreePrograms = array of TTreeProgram;

  TTreeRowKind = (TreeFolder, TreeProgram);

  TTreeRow = record
    Kind: TTreeRowKind;
    Caption: string;
    Folder: string;
    { The program's command (TreeProgram), '' for a folder. }
    Command: string;
    Depth: LongInt;
    Expanded: Boolean;
    Highlighted: Boolean;
  end;
  TTreeRows = array of TTreeRow;

{ The rows of Programs with the folders named in Expanded open. }
function BuildProgramTree(const Programs: TTreePrograms; const Expanded: TStringArray; SortByName: Boolean): TTreeRows;
{ Whether any of Programs is new (All Programs is highlighted then). }
function AnyNewProgram(const Programs: TTreePrograms): Boolean;
{ Expanded with Folder opened, or closed if it was open. }
procedure ToggleFolder(var Expanded: TStringArray; const Folder: string);

implementation

function IndexOfText(const Items: TStringArray; const Text: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Items) do
    if Items[Index] = Text then
      Exit(Index);
  Result := -1;
end;

procedure ToggleFolder(var Expanded: TStringArray; const Folder: string);
var
  Index: LongInt;
begin
  Index := IndexOfText(Expanded, Folder);
  if Index >= 0 then
    Delete(Expanded, Index, 1)
  else
    Insert(Folder, Expanded, Length(Expanded));
end;

function AnyNewProgram(const Programs: TTreePrograms): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Programs) do
    if Programs[Index].IsNew then
      Exit(True);
  Result := False;
end;

{ Whether First goes before Second: by folder (by name or by order),
  then by caption when sorted by name. }
function GoesBefore(const First, Second: TTreeProgram; SortByName: Boolean): Boolean;
var
  Compared: LongInt;
begin
  if SortByName then
  begin
    Compared := CompareText(First.Folder, Second.Folder);
    if Compared <> 0 then
      Exit(Compared < 0);
    Exit(CompareText(First.Caption, Second.Caption) < 0);
  end;
  Result := First.FolderOrder < Second.FolderOrder;
end;

{ Insertion sort: stable, so programs keep their order among equals. }
function SortedPrograms(const Programs: TTreePrograms; SortByName: Boolean): TTreePrograms;
var
  Index: LongInt;
  Place: LongInt;
  Moved: TTreeProgram;
begin
  Result := Copy(Programs);
  for Index := 1 to High(Result) do
  begin
    Moved := Result[Index];
    Place := Index;
    while (Place > 0) and GoesBefore(Moved, Result[Place - 1], SortByName) do
    begin
      Result[Place] := Result[Place - 1];
      Dec(Place);
    end;
    Result[Place] := Moved;
  end;
end;

function FolderHasNew(const Programs: TTreePrograms; const Folder: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Programs) do
    if (Programs[Index].Folder = Folder) and Programs[Index].IsNew then
      Exit(True);
  Result := False;
end;

function BuildProgramTree(const Programs: TTreePrograms; const Expanded: TStringArray; SortByName: Boolean): TTreeRows;
var
  Sorted: TTreePrograms;
  Index: LongInt;
  Row: TTreeRow;
  Folder: string;
  Open: Boolean;
begin
  Result := nil;
  Sorted := SortedPrograms(Programs, SortByName);
  Folder := #0;
  Open := False;
  for Index := 0 to High(Sorted) do
  begin
    if Sorted[Index].Folder <> Folder then
    begin
      Folder := Sorted[Index].Folder;
      Open := IndexOfText(Expanded, Folder) >= 0;
      Row := Default(TTreeRow);
      Row.Kind := TreeFolder;
      Row.Caption := Folder;
      Row.Folder := Folder;
      Row.Expanded := Open;
      Row.Highlighted := FolderHasNew(Sorted, Folder);
      Insert(Row, Result, Length(Result));
    end;
    if not Open then
      Continue;
    Row := Default(TTreeRow);
    Row.Kind := TreeProgram;
    Row.Caption := Sorted[Index].Caption;
    Row.Folder := Folder;
    Row.Command := Sorted[Index].Command;
    Row.Depth := 1;
    Row.Highlighted := Sorted[Index].IsNew;
    Insert(Row, Result, Length(Result));
  end;
end;

end.
