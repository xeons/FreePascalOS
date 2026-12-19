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
  Small file chores the installation's steps share: folders made with
  their parents, a text file written whole, files and folders copied
  with their attributes.
}
unit Installation.Files;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Progress;

{ Makes Path and the folders above it that are missing. }
function MakeFolders(const Path: string): Boolean;
{ Writes Text as the whole of Path; False (Problem: why) on failure. }
function WriteTextFile(const Path, Text: string; out Problem: string): Boolean;
{ Adds Text at the end of Path (made if missing). }
function AppendTextFile(const Path, Text: string; out Problem: string): Boolean;
{ Copies the file Source to Target (its folder made, a file there
  replaced, modes and times kept); a failure is told to Reporter. }
function CopyFileInto(const Source, Target: string; Reporter: TInstallationReporter): Boolean;
{ Copies the folder Source into Target, files and folders, but the
  names at its top that LeftOutAtTop holds (compared ignoring case). }
function CopyFolderInto(const Source, Target: string; const LeftOutAtTop: array of string;
  Reporter: TInstallationReporter): Boolean;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.FileCopies,
  Util.Directories;

function MakeFolders(const Path: string): Boolean;
var
  Parent: string;
  Error: LongInt;
begin
  if (Path = '') or IsDirectory(PChar(Path)) then
    Exit(True);
  Parent := ExcludeTrailingPathDelimiter(ExtractFilePath(Path));
  if (Parent <> '') and (Parent <> Path) and not MakeFolders(Parent) then
    Exit(False);
  Error := CreateDirectory(PChar(Path));
  Result := (Error = ErrorNone) or (Error = ErrorExists);
end;

function SaveText(const Path, Text: string; Append: Boolean; out Problem: string): Boolean;
var
  Stream: TFileStream;
begin
  Problem := '';
  try
    if Append and FileExists(Path) then
    begin
      Stream := TFileStream.Create(Path, fmOpenReadWrite);
      Stream.Seek(0, soEnd);
    end
    else
      Stream := TFileStream.Create(Path, fmCreate);
    try
      if Text <> '' then
        Stream.WriteBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on Error: Exception do
    begin
      Problem := Error.Message;
      Result := False;
    end;
  end;
end;

function WriteTextFile(const Path, Text: string; out Problem: string): Boolean;
begin
  Result := SaveText(Path, Text, False, Problem);
end;

function AppendTextFile(const Path, Text: string; out Problem: string): Boolean;
begin
  Result := SaveText(Path, Text, True, Problem);
end;

function CopyFileInto(const Source, Target: string; Reporter: TInstallationReporter): Boolean;
var
  Failure: TCopyFailure;
begin
  Result := MakeFolders(ExcludeTrailingPathDelimiter(ExtractFilePath(Target)));
  if Result then
  begin
    Failure := CopyFileData(PChar(Source), PChar(Target), CopyKeepAttributes or CopyReplace, nil, nil);
    Result := Failure.Error = ErrorNone;
    if not Result then
      Reporter.Fail('cannot copy ' + Source + ' to ' + Target + ': ' + string(ErrorMessage(Failure.Error)));
  end
  else
    Reporter.Fail('cannot make the folder for ' + Target);
end;

function IsLeftOut(const Name: string; const LeftOut: array of string): Boolean;
var
  Each: string;
begin
  for Each in LeftOut do
    if SameText(Each, Name) then
      Exit(True);
  Result := False;
end;

function CopyFolderInto(const Source, Target: string; const LeftOutAtTop: array of string;
  Reporter: TInstallationReporter): Boolean;
var
  Names: TStringList;
  Name: string;
begin
  Result := MakeFolders(Target);
  if not Result then
  begin
    Reporter.Fail('cannot make ' + Target);
    Exit;
  end;
  Names := TStringList.Create;
  try
    if ListDirectory(Source, Names) <> ErrorNone then
    begin
      Reporter.Fail('cannot list ' + Source);
      Exit(False);
    end;
    for Name in Names do
    begin
      if (Name = '.') or (Name = '..') or IsLeftOut(Name, LeftOutAtTop) then
        Continue;
      if IsDirectory(PChar(Source + '/' + Name)) then
        Result := CopyFolderInto(Source + '/' + Name, Target + '/' + Name, [], Reporter)
      else
        Result := CopyFileInto(Source + '/' + Name, Target + '/' + Name, Reporter);
      if not Result then
        Exit;
    end;
  finally
    Names.Free;
  end;
end;

end.
