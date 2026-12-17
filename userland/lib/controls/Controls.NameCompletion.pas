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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Completing a file name as it is typed in a file dialog's name box:
  the names in the folder the typing points to that start with what
  was typed after its last slash ("do" in /home/user: Documents/,
  Downloads/, dog.png), letters matched in either case. Folders end in
  a slash, so taking one goes on into it; each suggestion is the whole
  text the box would then hold ("../no" gives "../notes.txt").

  Nothing is suggested for nothing typed, for wildcards (a filter is
  being typed), nor for several quoted names.
}
unit Controls.NameCompletion;

{$mode objfpc}
{$H+}

interface

uses
  Classes;

const
  MostCompletions = 40;

{ Fills Suggestions for Typed, relative to Folder; FoldersOnly leaves
  files out, ShowHidden lets names starting with a dot in (they come
  anyway when the typing starts with one). }
procedure CompleteFileName(const Folder, Typed: string; FoldersOnly, ShowHidden: Boolean; Suggestions: TStrings);

implementation

uses
  SysUtils,
  Controls.FileNames,
  Controls.FolderListing;

procedure CompleteFileName(const Folder, Typed: string; FoldersOnly, ShowHidden: Boolean; Suggestions: TStrings);
var
  Slash: LongInt;
  Lead: string;
  Prefix: string;
  Searched: string;
  Entries: TFolderEntries;
  Index: LongInt;
  Name: string;
begin
  Suggestions.Clear;
  if (Typed = '') or HasWildcards(Typed) or (Pos('"', Typed) > 0) then
    Exit;
  Slash := LastDelimiter('/', Typed);
  Lead := Copy(Typed, 1, Slash);
  Prefix := Copy(Typed, Slash + 1, Length(Typed));
  if Lead = '' then
    Searched := Folder
  else
    Searched := CombinePath(Folder, Lead);
  if not ReadFolder(Searched, Entries) then
    Exit;
  for Index := 0 to High(Entries) do
  begin
    Name := Entries[Index].Name;
    if Entries[Index].IsHidden and not ShowHidden and ((Prefix = '') or (Prefix[1] <> '.')) then
      Continue;
    if FoldersOnly and not Entries[Index].IsFolder then
      Continue;
    if (Prefix <> '') and (CompareText(Copy(Name, 1, Length(Prefix)), Prefix) <> 0) then
      Continue;
    if Entries[Index].IsFolder then
      Name := Name + '/';
    Suggestions.Add(Lead + Name);
    if Suggestions.Count >= MostCompletions then
      Break;
  end;
  { Only what was typed itself suggests nothing new. }
  if (Suggestions.Count = 1) and (Suggestions[0] = Typed) then
    Suggestions.Clear;
end;

end.
