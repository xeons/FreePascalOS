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
  File names as the file dialogs work with them: what a user types
  turned into a clean absolute path, the folder above one, and whether a
  name fits a filter.

  All of it is text only; nothing here looks at the file system. A
  filter is one or more patterns separated by semicolons ("*.txt;*.md"),
  where "*" stands for any run of characters and "?" for any one, and
  letters match in either case ("*.txt" finds NOTES.TXT too); an empty
  filter lets every name through.

  A list of filters to choose from is written "Description|patterns"
  pairs joined by "|" ("Text files|*.txt;*.md|All files|*"), as
  toolkits write them (ParseFilterList); a list without a "|" is one
  filter, its own description. Several names typed at once are each in
  double quotes ("a.txt" "b.txt": SplitQuotedNames, JoinQuotedNames).
}
unit Controls.FileNames;

{$mode objfpc}
{$H+}

interface

{ Folder and Name joined with one slash; Name alone if it is absolute.
  The result is cleaned up as CleanPath does. }
function CombinePath(const Folder, Name: string): string;
{ An absolute path without empty parts, "." and "..", and without a
  slash at the end (except "/" itself). }
function CleanPath(const Path: string): string;
{ The folder Path is in: "/etc/passwd" -> "/etc", "/etc" -> "/", and
  "/" stays "/". }
function ParentFolderOf(const Path: string): string;
{ The last part of Path: "/etc/passwd" -> "passwd" ("" for "/"). }
function LastPartOf(const Path: string): string;
{ True if Name fits one of Filter's patterns (or Filter is empty). }
function NameMatchesFilter(const Name, Filter: string): Boolean;
{ True if Text has "*" or "?" in it: typed as a file name, it is a new
  filter rather than a file. }
function HasWildcards(const Text: string): Boolean;

type
  TFilterEntry = record
    Description: string;
    Patterns: string;
  end;
  TFilterEntries = array of TFilterEntry;
  TNameList = array of string;

function ParseFilterList(const Spec: string): TFilterEntries;
{ The names of Text: each quoted one, or Text itself (trimmed) if it has
  no quotes; empty for nothing typed. }
function SplitQuotedNames(const Text: string): TNameList;
function JoinQuotedNames(const Names: TNameList): string;
{ Name with Extension (no dot) added if it has none of its own. }
function NameWithDefaultExtension(const Name, Extension: string): string;

implementation

uses
  SysUtils,
  Classes;

{ Splits Path at its slashes, keeping the non-empty parts. }
procedure SplitPath(const Path: string; Parts: TStringList);
var
  Start: LongInt;
  Index: LongInt;
begin
  Start := 1;
  for Index := 1 to Length(Path) + 1 do
    if (Index > Length(Path)) or (Path[Index] = '/') then
    begin
      if Index > Start then
        Parts.Add(Copy(Path, Start, Index - Start));
      Start := Index + 1;
    end;
end;

function CleanPath(const Path: string): string;
var
  Parts: TStringList;
  Kept: TStringList;
  Index: LongInt;
begin
  Parts := TStringList.Create;
  Kept := TStringList.Create;
  try
    SplitPath(Path, Parts);
    for Index := 0 to Parts.Count - 1 do
    begin
      if Parts[Index] = '.' then
        Continue;
      if Parts[Index] = '..' then
      begin
        { Above the root is still the root. }
        if Kept.Count > 0 then
          Kept.Delete(Kept.Count - 1);
        Continue;
      end;
      Kept.Add(Parts[Index]);
    end;
    Result := '';
    for Index := 0 to Kept.Count - 1 do
      Result := Result + '/' + Kept[Index];
    if Result = '' then
      Result := '/';
  finally
    Kept.Free;
    Parts.Free;
  end;
end;

function CombinePath(const Folder, Name: string): string;
begin
  if (Name <> '') and (Name[1] = '/') then
    Result := CleanPath(Name)
  else
    Result := CleanPath(Folder + '/' + Name);
end;

function ParentFolderOf(const Path: string): string;
begin
  Result := CleanPath(Path + '/..');
end;

function LastPartOf(const Path: string): string;
var
  Cleaned: string;
  Index: LongInt;
begin
  Cleaned := CleanPath(Path);
  Index := Length(Cleaned);
  while (Index > 0) and (Cleaned[Index] <> '/') do
    Dec(Index);
  Result := Copy(Cleaned, Index + 1, Length(Cleaned) - Index);
end;

function HasWildcards(const Text: string): Boolean;
begin
  Result := (Pos('*', Text) > 0) or (Pos('?', Text) > 0);
end;

{ Name from NameIndex on against Pattern from PatternIndex on: "*" tries
  every length it could stand for, shortest first. }
function MatchFrom(const Name: string; NameIndex: LongInt; const Pattern: string; PatternIndex: LongInt): Boolean;
var
  Skip: LongInt;
begin
  while PatternIndex <= Length(Pattern) do
  begin
    if Pattern[PatternIndex] = '*' then
    begin
      for Skip := 0 to Length(Name) - NameIndex + 1 do
        if MatchFrom(Name, NameIndex + Skip, Pattern, PatternIndex + 1) then
          Exit(True);
      Exit(False);
    end;
    if NameIndex > Length(Name) then
      Exit(False);
    if (Pattern[PatternIndex] <> '?') and (LowerCase(Pattern[PatternIndex]) <> LowerCase(Name[NameIndex])) then
      Exit(False);
    Inc(PatternIndex);
    Inc(NameIndex);
  end;
  Result := NameIndex > Length(Name);
end;

function NameMatchesFilter(const Name, Filter: string): Boolean;
var
  Patterns: TStringList;
  Index: LongInt;
  Pattern: string;
begin
  if Trim(Filter) = '' then
    Exit(True);
  Patterns := TStringList.Create;
  try
    Patterns.Delimiter := ';';
    Patterns.StrictDelimiter := True;
    Patterns.DelimitedText := Filter;
    for Index := 0 to Patterns.Count - 1 do
    begin
      Pattern := Trim(Patterns[Index]);
      if (Pattern <> '') and MatchFrom(Name, 1, Pattern, 1) then
        Exit(True);
    end;
    Result := False;
  finally
    Patterns.Free;
  end;
end;

function ParseFilterList(const Spec: string): TFilterEntries;
var
  Parts: array of string;
  Start: LongInt;
  Index: LongInt;
  Count: LongInt;
begin
  Result := nil;
  if Pos('|', Spec) = 0 then
  begin
    if Spec = '' then
      Exit;
    SetLength(Result, 1);
    Result[0].Description := Spec;
    Result[0].Patterns := Spec;
    Exit;
  end;
  Parts := nil;
  Start := 1;
  for Index := 1 to Length(Spec) + 1 do
    if (Index > Length(Spec)) or (Spec[Index] = '|') then
    begin
      SetLength(Parts, Length(Parts) + 1);
      Parts[High(Parts)] := Copy(Spec, Start, Index - Start);
      Start := Index + 1;
    end;
  Count := 0;
  SetLength(Result, (Length(Parts) + 1) div 2);
  Index := 0;
  while Index < Length(Parts) do
  begin
    Result[Count].Description := Parts[Index];
    if Index + 1 < Length(Parts) then
      Result[Count].Patterns := Parts[Index + 1]
    else
      Result[Count].Patterns := Parts[Index];
    if Result[Count].Description = '' then
      Result[Count].Description := Result[Count].Patterns;
    Inc(Count);
    Inc(Index, 2);
  end;
  SetLength(Result, Count);
end;

function SplitQuotedNames(const Text: string): TNameList;
var
  Index: LongInt;
  Start: LongInt;
  Inside: Boolean;
begin
  Result := nil;
  if Pos('"', Text) = 0 then
  begin
    if Trim(Text) <> '' then
    begin
      SetLength(Result, 1);
      Result[0] := Trim(Text);
    end;
    Exit;
  end;
  Inside := False;
  Start := 0;
  for Index := 1 to Length(Text) do
    if Text[Index] = '"' then
    begin
      if Inside then
      begin
        if Index > Start then
        begin
          SetLength(Result, Length(Result) + 1);
          Result[High(Result)] := Copy(Text, Start, Index - Start);
        end;
        Inside := False;
      end
      else
      begin
        Inside := True;
        Start := Index + 1;
      end;
    end;
end;

function JoinQuotedNames(const Names: TNameList): string;
var
  Index: LongInt;
begin
  if Length(Names) = 1 then
    Exit(Names[0]);
  Result := '';
  for Index := 0 to High(Names) do
  begin
    if Index > 0 then
      Result := Result + ' ';
    Result := Result + '"' + Names[Index] + '"';
  end;
end;

function NameWithDefaultExtension(const Name, Extension: string): string;
var
  Index: LongInt;
begin
  Result := Name;
  if (Extension = '') or (Name = '') then
    Exit;
  for Index := Length(Name) downto 1 do
  begin
    if Name[Index] = '.' then
      Exit;
    if Name[Index] = '/' then
      Break;
  end;
  if Extension[1] = '.' then
    Result := Name + Extension
  else
    Result := Name + '.' + Extension;
end;

end.
