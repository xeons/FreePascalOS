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
  Where the loader looks for a library named without a folder (a
  DT_NEEDED entry, or a bare name given to CallLoadLibrary).

  First in the folders of the needing module's own run path - its
  DT_RUNPATH, or DT_RPATH if it has none, colon-separated - which a
  port may link in for libraries of its own (absolute folders of the
  system volume, or $ORIGIN for the module's own folder; anything else
  is skipped). Then in the system's library folders, in this order:

    /lib            the system's libraries (libsystem.so, ...)
    /usr/local/lib  ported software's (ports/README.md, "Prefix")
    /usr/lib        the C runtime's: mlibc's libc.so and ld.so,
                    libgcc_s.so.1, libstdc++.so.6

  /usr/lib comes last so that a C library's own needs (libc.so,
  libgcc_s.so.1) are found when a Pascal program loads it, and nothing
  of the C runtime stands in for a system library of the same name.
  C programs never come here: mlibc's ld.so loads their libraries.
}
unit Processes.LibrarySearch;

{$mode objfpc}

interface

type
  { A search in progress: the candidates are the run path's folders,
    then the system's. }
  TLibrarySearch = record
    { The run path's text (nil if none) and how far it was read. }
    RunPath: PChar;
    RunPathPosition: PtrUInt;
    { The kernel path of the needing module, for $ORIGIN (nil if none). }
    ModulePath: PChar;
    { The next system folder to try. }
    FolderIndex: Integer;
  end;

{ Starts a search for the needs of the module at ModulePath (a kernel
  path, or nil) whose run path is RunPath (or nil). Both must outlive
  the search. }
procedure BeginLibrarySearch(out Search: TLibrarySearch; RunPath, ModulePath: PChar);

{ The kernel path of the next place library Name may be; False when
  every place was tried. }
function NextLibraryCandidate(var Search: TLibrarySearch; Name: PChar; Path: PChar;
  Capacity: PtrUInt): Boolean;

{ The kernel path of library Name in system folder FolderIndex (0: /lib,
  1: /usr/local/lib, 2: /usr/lib); False past the last folder. }
function LibraryFolderPath(FolderIndex: Integer; Name: PChar; Path: PChar; Capacity: PtrUInt): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Processes.Paths;

const
  LibraryFolderCount = 3;
  LibraryFolders: array[0..LibraryFolderCount - 1] of PChar = ('/lib/', '/usr/local/lib/', '/usr/lib/');
  OriginToken = '$ORIGIN';
  OriginTokenLength = 7;
  MaximumFolderLength = 255;

procedure AppendTo(Destination: PChar; Capacity: PtrUInt; Text: PChar);
var
  Used: PtrUInt;
begin
  Used := TextLength(Destination);
  if Used < Capacity then
    CopyText(@Destination[Used], Text, Capacity - Used);
end;

function LibraryFolderPath(FolderIndex: Integer; Name: PChar; Path: PChar; Capacity: PtrUInt): Boolean;
begin
  if (FolderIndex < 0) or (FolderIndex >= LibraryFolderCount) then
    Exit(False);
  SystemVolumePath(LibraryFolders[FolderIndex], Path, Capacity);
  AppendTo(Path, Capacity, Name);
  Result := True;
end;

procedure BeginLibrarySearch(out Search: TLibrarySearch; RunPath, ModulePath: PChar);
begin
  Search.RunPath := RunPath;
  Search.RunPathPosition := 0;
  Search.ModulePath := ModulePath;
  Search.FolderIndex := 0;
end;

{ The folder ModulePath lies in, with its slash (a kernel path). }
procedure CopyModuleFolder(ModulePath: PChar; Folder: PChar; Capacity: PtrUInt);
var
  Index: PtrUInt;
  SlashAt: PtrUInt;
begin
  Folder[0] := #0;
  SlashAt := 0;
  Index := 0;
  while ModulePath[Index] <> #0 do
  begin
    if ModulePath[Index] = '/' then
      SlashAt := Index + 1;
    Inc(Index);
  end;
  if (SlashAt = 0) or (SlashAt >= Capacity) then
    Exit;
  CopyMemory(Folder, ModulePath, SlashAt);
  Folder[SlashAt] := #0;
end;

{ Turns one run path entry (Entry, Length characters) into a kernel
  folder path ending in a slash; False for an entry that is skipped. }
function RunPathFolder(const Search: TLibrarySearch; Entry: PChar; Length: PtrUInt; Folder: PChar;
  Capacity: PtrUInt): Boolean;
var
  Text: array[0..MaximumFolderLength] of Char;
  Rest: PChar;
begin
  Result := False;
  if (Length = 0) or (Length > MaximumFolderLength) then
    Exit;
  CopyMemory(@Text[0], Entry, Length);
  Text[Length] := #0;
  if (Length >= OriginTokenLength) and MemoryIsEqual(@Text[0], PChar(OriginToken), OriginTokenLength) and
     ((Length = OriginTokenLength) or (Text[OriginTokenLength] = '/')) then
  begin
    if Search.ModulePath = nil then
      Exit;
    CopyModuleFolder(Search.ModulePath, Folder, Capacity);
    if Folder[0] = #0 then
      Exit;
    Rest := @Text[OriginTokenLength];
    if Rest^ = '/' then
      Inc(Rest);
    AppendTo(Folder, Capacity, Rest);
  end
  else if Text[0] = '/' then
    SystemVolumePath(@Text[0], Folder, Capacity)
  else
    Exit; { relative to whatever the current folder is: never }
  if Folder[TextLength(Folder) - 1] <> '/' then
    AppendTo(Folder, Capacity, '/');
  Result := True;
end;

function NextLibraryCandidate(var Search: TLibrarySearch; Name: PChar; Path: PChar;
  Capacity: PtrUInt): Boolean;
var
  Start: PtrUInt;
  Finish: PtrUInt;
begin
  { The run path's entries, one at a time. }
  while (Search.RunPath <> nil) and (Search.RunPath[Search.RunPathPosition] <> #0) do
  begin
    Start := Search.RunPathPosition;
    Finish := Start;
    while (Search.RunPath[Finish] <> #0) and (Search.RunPath[Finish] <> ':') do
      Inc(Finish);
    Search.RunPathPosition := Finish;
    if Search.RunPath[Finish] = ':' then
      Inc(Search.RunPathPosition);
    if RunPathFolder(Search, @Search.RunPath[Start], Finish - Start, Path, Capacity) then
    begin
      AppendTo(Path, Capacity, Name);
      Exit(True);
    end;
  end;
  { Then the system's folders. }
  Result := LibraryFolderPath(Search.FolderIndex, Name, Path, Capacity);
  if Result then
    Inc(Search.FolderIndex);
end;

end.
