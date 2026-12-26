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
  Health reporters' dumps as files (driver-framework-recovery.md,
  "Health reporters", step 2: "a file under /var/log/devices/NODE/, a
  few kept per reporter"). The kernel holds one dump per reporter
  (devlink's held dump, Io.HealthReporters); the driver service saves
  each new one here and then clears it, so the next failure is dumped
  too (devlink keeps one until "devlink health dump clear"; here the
  file is the kept copy).

    /var/log/devices/DEVICE/REPORTER-NNNNNN.dump

  DEVICE is the device manager's name of the device (HealthDumpDeviceId:
  TDeviceNode.KernelName, else its Id; "acpi/FPOS0003:00", whatever the
  hardware data calls it) with every character but letters, digits,
  '.', '-' and '_' made '_'. NNNNNN
  counts up per reporter. A file is a few header lines ("device",
  "driver", "reporter", "boot", "taken", "errors", "recoveries"), an
  empty line, then the dump's text, at most MaxDumpFileBytes in all.

  Limits (devlink holds one dump per reporter in memory; Linux's
  devcoredump keeps at most one per device for 5 minutes): the newest
  KeptDumpsPerReporter files of a reporter are kept, and the whole
  folder at most MaxDumpFolderBytes, the oldest files (by time, then by
  number) removed first.
}
unit Devices.HealthDumps;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

const
  DefaultHealthDumpFolder = '/var/log/devices';
  KeptDumpsPerReporter = 4;
  MaxDumpFileBytes = 64 * 1024;
  MaxDumpFolderBytes = 4 * 1024 * 1024;
  HealthDumpExtension = '.dump';

type
  THealthDumpHeader = record
    DeviceId: string;
    Driver: string;
    Reporter: string;
    { The boot's number in the boot records (0: not known). }
    Boot: Integer;
    { "12.345 s after start", and the wall clock's time when set. }
    Taken: string;
    Errors: QWord;
    Recoveries: QWord;
  end;

  THealthDumpFile = record
    Path: string;
    Reporter: string;
    Number: Integer;
    Size: Int64;
    { The file's time (FindFirst's). }
    Time: Int64;
  end;
  THealthDumpFiles = array of THealthDumpFile;

{ Node's name for its dumps: the device manager's (the same whoever
  reads the tree, with the hardware data or without). }
function HealthDumpDeviceId(Node: TDeviceNode): string;
{ DeviceId as a folder name. }
function HealthDumpFolderName(const DeviceId: string): string;
{ Writes a new dump file for Header's device and reporter, removes the
  reporter's files beyond KeptDumpsPerReporter and then the folder's
  oldest beyond MaxDumpFolderBytes. The file's path, '' if Root cannot
  be written. }
function SaveHealthDump(const Root: string; constref Header: THealthDumpHeader; const Text: string): string;
{ DeviceId's dump files (Reporter '' for every reporter's), newest
  first. }
function ListHealthDumps(const Root, DeviceId, Reporter: string): THealthDumpFiles;
{ A dump file's text, header included ('' if unreadable). }
function ReadHealthDump(const Path: string): string;
{ Every dump file under Root's bytes. }
function HealthDumpFolderBytes(const Root: string): Int64;

implementation

uses
  SysUtils;

function HealthDumpDeviceId(Node: TDeviceNode): string;
begin
  Result := '';
  if Node = nil then
    Exit;
  Result := Node.KernelName;
  if Result = '' then
    Result := Node.Id;
end;

function HealthDumpFolderName(const DeviceId: string): string;
var
  Index: Integer;
begin
  Result := DeviceId;
  for Index := 1 to Length(Result) do
    if not (Result[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '.', '-', '_']) then
      Result[Index] := '_';
  if (Result = '') or (Result = '.') or (Result = '..') then
    Result := '_' + Result;
end;

{ REPORTER-NNNNNN.dump: the reporter and the number; False if Name is
  no dump file's. }
function ParseDumpName(const Name: string; out Reporter: string; out Number: Integer): Boolean;
var
  Base: string;
  Dash: Integer;
begin
  Result := False;
  Reporter := '';
  Number := 0;
  if (Length(Name) <= Length(HealthDumpExtension)) or
     (Copy(Name, Length(Name) - Length(HealthDumpExtension) + 1, MaxInt) <> HealthDumpExtension) then
    Exit;
  Base := Copy(Name, 1, Length(Name) - Length(HealthDumpExtension));
  Dash := Length(Base);
  while (Dash > 0) and (Base[Dash] <> '-') do
    Dec(Dash);
  if Dash <= 1 then
    Exit;
  Reporter := Copy(Base, 1, Dash - 1);
  Number := StrToIntDef(Copy(Base, Dash + 1, MaxInt), -1);
  Result := Number >= 0;
end;

function FilesIn(const Folder, Reporter: string): THealthDumpFiles;
var
  Search: TSearchRec;
  Entry: THealthDumpFile;
  Index, Place: Integer;
  Path: string;
begin
  Result := nil;
  Path := IncludeTrailingPathDelimiter(Folder);
  if FindFirst(Path + '*' + HealthDumpExtension, faAnyFile, Search) = 0 then
  begin
    repeat
      if (Search.Attr and faDirectory) <> 0 then
        Continue;
      if not ParseDumpName(Search.Name, Entry.Reporter, Entry.Number) then
        Continue;
      if (Reporter <> '') and (Entry.Reporter <> Reporter) then
        Continue;
      Entry.Path := Path + Search.Name;
      Entry.Size := Search.Size;
      Entry.Time := Search.Time;
      { Newest (highest number) first. }
      Place := Length(Result);
      for Index := 0 to High(Result) do
        if Result[Index].Number < Entry.Number then
        begin
          Place := Index;
          Break;
        end;
      SetLength(Result, Length(Result) + 1);
      for Index := High(Result) downto Place + 1 do
        Result[Index] := Result[Index - 1];
      Result[Place] := Entry;
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
end;

function ListHealthDumps(const Root, DeviceId, Reporter: string): THealthDumpFiles;
begin
  Result := FilesIn(IncludeTrailingPathDelimiter(Root) + HealthDumpFolderName(DeviceId), Reporter);
end;

function ReadHealthDump(const Path: string): string;
var
  Stream: TFileStream;
begin
  Result := '';
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Result, Stream.Size);
      if Length(Result) > 0 then
        Stream.ReadBuffer(Result[1], Length(Result));
    finally
      Stream.Free;
    end;
  except
    on EStreamError do
      Result := '';
  end;
end;

{ Every dump file under Root, oldest first (by time, then by number). }
function AllFiles(const Root: string): THealthDumpFiles;
var
  Search: TSearchRec;
  Folder: THealthDumpFiles;
  Index, Place, Item: Integer;
  Path: string;
begin
  Result := nil;
  Path := IncludeTrailingPathDelimiter(Root);
  if FindFirst(Path + '*', faDirectory, Search) = 0 then
  begin
    repeat
      if (Search.Name = '.') or (Search.Name = '..') or ((Search.Attr and faDirectory) = 0) then
        Continue;
      Folder := FilesIn(Path + Search.Name, '');
      for Item := 0 to High(Folder) do
      begin
        Place := Length(Result);
        for Index := 0 to High(Result) do
          if (Result[Index].Time > Folder[Item].Time) or
             ((Result[Index].Time = Folder[Item].Time) and (Result[Index].Number > Folder[Item].Number)) then
          begin
            Place := Index;
            Break;
          end;
        SetLength(Result, Length(Result) + 1);
        for Index := High(Result) downto Place + 1 do
          Result[Index] := Result[Index - 1];
        Result[Place] := Folder[Item];
      end;
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
end;

function HealthDumpFolderBytes(const Root: string): Int64;
var
  Files: THealthDumpFiles;
  Index: Integer;
begin
  Result := 0;
  Files := AllFiles(Root);
  for Index := 0 to High(Files) do
    Inc(Result, Files[Index].Size);
end;

function HeaderText(constref Header: THealthDumpHeader): string;
begin
  Result := 'device ' + Header.DeviceId + LineEnding;
  if Header.Driver <> '' then
    Result := Result + 'driver ' + Header.Driver + LineEnding;
  Result := Result + 'reporter ' + Header.Reporter + LineEnding;
  if Header.Boot > 0 then
    Result := Result + 'boot ' + IntToStr(Header.Boot) + LineEnding;
  if Header.Taken <> '' then
    Result := Result + 'taken ' + Header.Taken + LineEnding;
  Result := Result + 'errors ' + IntToStr(Header.Errors) + LineEnding;
  Result := Result + 'recoveries ' + IntToStr(Header.Recoveries) + LineEnding;
  Result := Result + LineEnding;
end;

function SaveHealthDump(const Root: string; constref Header: THealthDumpHeader; const Text: string): string;
var
  Folder, Content, Reporter: string;
  Existing, All: THealthDumpFiles;
  Number, Index: Integer;
  Total: Int64;
  Stream: TFileStream;
begin
  Result := '';
  Reporter := HealthDumpFolderName(Header.Reporter);
  Folder := IncludeTrailingPathDelimiter(Root) + HealthDumpFolderName(Header.DeviceId);
  if not ForceDirectories(Folder) then
    Exit;
  Existing := FilesIn(Folder, Reporter);
  Number := 1;
  if Length(Existing) > 0 then
    Number := Existing[0].Number + 1;
  Content := HeaderText(Header) + Text;
  if (Content <> '') and (Content[Length(Content)] <> #10) then
    Content := Content + LineEnding;
  if Length(Content) > MaxDumpFileBytes then
    Content := Copy(Content, 1, MaxDumpFileBytes - 32) + LineEnding + '(cut at ' + IntToStr(MaxDumpFileBytes) +
      ' bytes)' + LineEnding;
  Result := IncludeTrailingPathDelimiter(Folder) + Format('%s-%.6d%s', [Reporter, Number, HealthDumpExtension]);
  try
    Stream := TFileStream.Create(Result + '.new', fmCreate);
    try
      if Content <> '' then
        Stream.WriteBuffer(Content[1], Length(Content));
    finally
      Stream.Free;
    end;
    if not RenameFile(Result + '.new', Result) then
    begin
      DeleteFile(Result + '.new');
      Exit('');
    end;
  except
    on EStreamError do
      Exit('');
  end;
  { The reporter's oldest beyond the few kept. }
  Existing := FilesIn(Folder, Reporter);
  for Index := KeptDumpsPerReporter to High(Existing) do
    DeleteFile(Existing[Index].Path);
  { The folder's oldest beyond its size, never the one just written. }
  All := AllFiles(Root);
  Total := 0;
  for Index := 0 to High(All) do
    Inc(Total, All[Index].Size);
  Index := 0;
  while (Total > MaxDumpFolderBytes) and (Index <= High(All)) do
  begin
    if All[Index].Path <> Result then
    begin
      DeleteFile(All[Index].Path);
      Dec(Total, All[Index].Size);
    end;
    Inc(Index);
  end;
end;

end.
