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
  What the file manager does for other programs, asked of it as a
  command (its shell verbs: files --open PATH, --properties PATH,
  --trash PATH..., --copy-to FOLDER PATH..., --move-to FOLDER PATH...),
  so a file dialog opens, deletes, copies and moves files exactly as
  the file manager would: with its programs for each type, its progress
  dialog, its questions when a name is taken, and its recycle bin.

  Each starts the file manager without waiting for it (in a process
  group of its own, so it finishes even if the asking program ends);
  False if it could not be started.
}
unit Controls.ShellCommands;

{$mode objfpc}
{$H+}

interface

{ Opens Path as a double click in the file manager would. }
function OpenWithShell(const Path: string): Boolean;
{ The properties dialog of Path. }
function ShowShellProperties(const Path: string): Boolean;
{ Moves Paths to the recycle bin (Permanently: deletes them for good). }
function DeleteWithShell(const Paths: array of string; Permanently: Boolean): Boolean;
{ Copies or moves Paths into Folder. }
function CopyWithShell(const Paths: array of string; const Folder: string; Move: Boolean): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Processes;

const
  FileManagerCommand = 'files';

function RunFileManager(const Arguments: array of string): Boolean;
var
  ProgramPath: string;
  Words: array of string;
  Vector: array of PChar;
  Options: TProcessOptions;
  Process: Int64;
  Index: LongInt;
begin
  if not FindProgramPath(FileManagerCommand, ProgramPath) then
    Exit(False);
  Words := nil;
  SetLength(Words, Length(Arguments) + 1);
  Words[0] := FileManagerCommand;
  for Index := 0 to High(Arguments) do
    Words[Index + 1] := Arguments[Index];
  Vector := nil;
  SetLength(Vector, Length(Words) + 1);
  for Index := 0 to High(Words) do
    Vector[Index] := PChar(Words[Index]);
  Vector[High(Vector)] := nil;
  DefaultProcessOptions(Options);
  Options.GroupId := GroupNew;
  Process := StartProgram(PChar(ProgramPath), @Vector[0], Options);
  Result := Process >= 0;
  if Result then
    CloseHandle(Process);
end;

function VerbWithPaths(const Verb: string; const Paths: array of string; const First: string): Boolean;
var
  Arguments: array of string;
  Index: LongInt;
  Count: LongInt;
begin
  Arguments := nil;
  SetLength(Arguments, Length(Paths) + 2);
  Arguments[0] := Verb;
  Count := 1;
  if First <> '' then
  begin
    Arguments[1] := First;
    Count := 2;
  end;
  for Index := 0 to High(Paths) do
  begin
    Arguments[Count] := Paths[Index];
    Inc(Count);
  end;
  SetLength(Arguments, Count);
  Result := RunFileManager(Arguments);
end;

function OpenWithShell(const Path: string): Boolean;
begin
  Result := RunFileManager(['--open', Path]);
end;

function ShowShellProperties(const Path: string): Boolean;
begin
  Result := RunFileManager(['--properties', Path]);
end;

function DeleteWithShell(const Paths: array of string; Permanently: Boolean): Boolean;
begin
  if Length(Paths) = 0 then
    Exit(True);
  if Permanently then
    Result := VerbWithPaths('--delete', Paths, '')
  else
    Result := VerbWithPaths('--trash', Paths, '');
end;

function CopyWithShell(const Paths: array of string; const Folder: string; Move: Boolean): Boolean;
begin
  if Length(Paths) = 0 then
    Exit(True);
  if Move then
    Result := VerbWithPaths('--move-to', Paths, Folder)
  else
    Result := VerbWithPaths('--copy-to', Paths, Folder);
end;

end.
