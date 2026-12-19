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
  What one fsstress process believes is on the volume: its files (each
  with its names, its size and the generation of every byte range),
  its symbolic links and its folders, with the number of names in each.

  A file is changed by one thread at a time: AcquireFile marks it busy,
  ReleaseFile frees it. A name is reserved in its folder (ReserveName)
  before the call that makes it, so a folder the model counts empty is
  empty on the volume too, and RemoveFolder may expect rmdir to work.
  Paths are relative to the test root and use '/'.
}
unit FsStress.Model;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Math,
  FsStress.Content;

type
  { [Start, Stop) holds generation Generation (0: zeros). }
  TSegment = record
    Start: QWord;
    Stop: QWord;
    Generation: QWord;
  end;
  TSegmentArray = array of TSegment;

  TQWordArray = array of QWord;

  TModelFile = class
  public
    Id: QWord;
    Names: array of string;
    Size: QWord;
    Segments: TSegmentArray;
    LastGeneration: QWord;
    { Changed by a thread now. }
    Busy: Boolean;
    { Made by the limits phase: the workers leave it alone. }
    Fixed: Boolean;
    { Nothing changed it since its last fsync (crash runs). }
    Synced: Boolean;
    constructor Create(FileId: QWord; const FirstName: string);
    function NewGeneration: QWord;
    procedure ApplyWrite(Offset, Count, Generation: QWord);
    procedure ApplyResize(NewSize: QWord);
    { Whether any byte of [Offset, Offset + Count) is a hole (generation
      0). }
    function HasZerosIn(Offset, Count: QWord): Boolean;
    function NameIndex(const Name: string): Integer;
  end;

  TModelLink = class
  public
    Name: string;
    Target: string;
  end;

  TModelFolder = class
  public
    Path: string;
    { Names in it: files' names, links, folders, and reservations. }
    EntryCount: LongInt;
    { Made by the workers (may be removed); otherwise a fixed one. }
    Dynamic: Boolean;
    Removing: Boolean;
  end;

  TStressModel = class
  private
    FLock: TRTLCriticalSection;
    FNextFileNumber: QWord;
    function FolderOf(const Path: string): TModelFolder;
  public
    ProcessIndex: LongInt;
    Files: TList;
    Links: TList;
    { Sorted by path; objects are TModelFolder. }
    Folders: TStringList;
    constructor Create(Index: LongInt);
    destructor Destroy; override;
    procedure Lock;
    procedure Unlock;
    { A new file id (unique across the run's processes). }
    function NewFileId: QWord;
    function AddFile(FileId: QWord; const Name: string): TModelFile;
    { Takes a file out of the tables (its names are gone). }
    procedure DropFile(ModelFile: TModelFile);
    function FindFile(FileId: QWord): TModelFile;
    { A random file nobody is changing, marked busy; nil if none. }
    function AcquireRandomFile(var Random: TStressRandom; WantFixed: Boolean = False): TModelFile;
    procedure ReleaseFile(ModelFile: TModelFile);
    { The file with id FileId, marked busy once nobody changes it; nil
      if it is gone. }
    function AcquireFileById(FileId: QWord): TModelFile;
    { The ids of every file now. }
    function FileIds: TQWordArray;
    procedure AddFolder(const Path: string; IsDynamic: Boolean);
    function FindFolder(const Path: string): TModelFolder;
    { A random folder that can take a new name (not being removed). }
    function RandomFolder(var Random: TStressRandom; DynamicOnly: Boolean = False): string;
    { Counts a name in the folder of Path before it is made; False if
      the folder is going away. }
    function ReserveName(const Path: string): Boolean;
    { Takes back a reservation or a name that is gone. }
    procedure ReleaseName(const Path: string);
    { Marks an empty dynamic folder as being removed; False if it has
      names or is not dynamic. }
    function BeginFolderRemoval(const Path: string): Boolean;
    procedure EndFolderRemoval(const Path: string; Removed: Boolean);
    function AddLink(const Name, Target: string): TModelLink;
    { Takes a random link out of the table (the caller removes it). }
    function TakeRandomLink(var Random: TStressRandom): TModelLink;
    function FileCount: LongInt;
    { Every name the model has (files, links, folders), sorted. }
    procedure CollectNames(Names: TStringList);
  end;

const
  { The limits phase's folder: the workers keep out of it. }
  LimitsFolder = 'limits';

{ Whether Path is the limits folder or in it. }
function IsLimitsPath(const Path: string): Boolean;
{ The folder part of a relative path ('' for the root). }
function ParentOf(const Path: string): string;
function JoinPath(const Folder, Name: string): string;

implementation

function IsLimitsPath(const Path: string): Boolean;
begin
  Result := (Path = LimitsFolder) or (Copy(Path, 1, Length(LimitsFolder) + 1) = LimitsFolder + '/');
end;

function ParentOf(const Path: string): string;
var
  Index: LongInt;
begin
  Index := Length(Path);
  while (Index > 0) and (Path[Index] <> '/') do
    Dec(Index);
  if Index = 0 then
    Result := ''
  else
    Result := Copy(Path, 1, Index - 1);
end;

function JoinPath(const Folder, Name: string): string;
begin
  if Folder = '' then
    Result := Name
  else
    Result := Folder + '/' + Name;
end;

constructor TModelFile.Create(FileId: QWord; const FirstName: string);
begin
  inherited Create;
  Id := FileId;
  SetLength(Names, 1);
  Names[0] := FirstName;
  Segments := nil;
end;

function TModelFile.NewGeneration: QWord;
begin
  Inc(LastGeneration);
  Result := LastGeneration;
end;

function TModelFile.NameIndex(const Name: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Names) do
    if Names[Index] = Name then
      Exit(Index);
  Result := -1;
end;

procedure AppendSegment(var Segments: TSegmentArray; var Count: LongInt; Start, Stop, Generation: QWord);
begin
  if Start >= Stop then
    Exit;
  { Neighbours of one generation become one segment. }
  if (Count > 0) and (Segments[Count - 1].Generation = Generation) and (Segments[Count - 1].Stop = Start) then
  begin
    Segments[Count - 1].Stop := Stop;
    Exit;
  end;
  if Count >= Length(Segments) then
    SetLength(Segments, Count * 2 + 4);
  Segments[Count].Start := Start;
  Segments[Count].Stop := Stop;
  Segments[Count].Generation := Generation;
  Inc(Count);
end;

procedure TModelFile.ApplyWrite(Offset, Count, Generation: QWord);
var
  NewSegments: TSegmentArray;
  NewSegmentsCount, Index: LongInt;
  Stop: QWord;
  Inserted: Boolean;
begin
  if Count = 0 then
    Exit;
  Stop := Offset + Count;
  NewSegments := nil;
  NewSegmentsCount := 0;
  Inserted := False;
  for Index := 0 to High(Segments) do
  begin
    if (not Inserted) and (Segments[Index].Start >= Offset) then
    begin
      AppendSegment(NewSegments, NewSegmentsCount, Offset, Stop, Generation);
      Inserted := True;
    end;
    { What lies before and after the new range. }
    if Segments[Index].Start < Offset then
      AppendSegment(NewSegments, NewSegmentsCount, Segments[Index].Start, Min(Segments[Index].Stop, Offset),
        Segments[Index].Generation);
    if (not Inserted) and (Segments[Index].Stop > Offset) then
    begin
      AppendSegment(NewSegments, NewSegmentsCount, Offset, Stop, Generation);
      Inserted := True;
    end;
    if Segments[Index].Stop > Stop then
      AppendSegment(NewSegments, NewSegmentsCount, Max(Segments[Index].Start, Stop), Segments[Index].Stop,
        Segments[Index].Generation);
  end;
  if not Inserted then
  begin
    { Past the end: what lies between is zeros. }
    AppendSegment(NewSegments, NewSegmentsCount, Size, Offset, 0);
    AppendSegment(NewSegments, NewSegmentsCount, Offset, Stop, Generation);
  end;
  SetLength(NewSegments, NewSegmentsCount);
  Segments := NewSegments;
  if Stop > Size then
    Size := Stop;
end;

procedure TModelFile.ApplyResize(NewSize: QWord);
var
  Index, Kept: LongInt;
begin
  if NewSize > Size then
  begin
    Index := Length(Segments);
    AppendSegment(Segments, Index, Size, NewSize, 0);
    SetLength(Segments, Index);
  end
  else
  begin
    Kept := 0;
    for Index := 0 to High(Segments) do
      if Segments[Index].Start < NewSize then
      begin
        Segments[Kept] := Segments[Index];
        if Segments[Kept].Stop > NewSize then
          Segments[Kept].Stop := NewSize;
        Inc(Kept);
      end;
    SetLength(Segments, Kept);
  end;
  Size := NewSize;
end;

function TModelFile.HasZerosIn(Offset, Count: QWord): Boolean;
var
  Index: LongInt;
begin
  if Offset + Count > Size then
    Exit(True);
  for Index := 0 to High(Segments) do
    if (Segments[Index].Generation = 0) and (Segments[Index].Start < Offset + Count) and
      (Segments[Index].Stop > Offset) then
      Exit(True);
  Result := False;
end;

constructor TStressModel.Create(Index: LongInt);
begin
  inherited Create;
  InitCriticalSection(FLock);
  ProcessIndex := Index;
  Files := TList.Create;
  Links := TList.Create;
  Folders := TStringList.Create;
  Folders.Sorted := True;
  Folders.CaseSensitive := True;
  Folders.Duplicates := dupIgnore;
  { The test root itself. }
  AddFolder('', False);
end;

destructor TStressModel.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to Files.Count - 1 do
    TModelFile(Files[Index]).Free;
  for Index := 0 to Links.Count - 1 do
    TModelLink(Links[Index]).Free;
  for Index := 0 to Folders.Count - 1 do
    Folders.Objects[Index].Free;
  Files.Free;
  Links.Free;
  Folders.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TStressModel.Lock;
begin
  EnterCriticalSection(FLock);
end;

procedure TStressModel.Unlock;
begin
  LeaveCriticalSection(FLock);
end;

function TStressModel.NewFileId: QWord;
begin
  Lock;
  Inc(FNextFileNumber);
  Result := (QWord(ProcessIndex + 1) shl 40) or FNextFileNumber;
  Unlock;
end;

function TStressModel.AddFile(FileId: QWord; const Name: string): TModelFile;
begin
  Result := TModelFile.Create(FileId, Name);
  Lock;
  Files.Add(Result);
  Unlock;
end;

procedure TStressModel.DropFile(ModelFile: TModelFile);
begin
  Lock;
  Files.Remove(ModelFile);
  Unlock;
  ModelFile.Free;
end;

function TStressModel.FindFile(FileId: QWord): TModelFile;
var
  Index: LongInt;
begin
  Result := nil;
  Lock;
  for Index := 0 to Files.Count - 1 do
    if TModelFile(Files[Index]).Id = FileId then
    begin
      Result := TModelFile(Files[Index]);
      Break;
    end;
  Unlock;
end;

function TStressModel.AcquireRandomFile(var Random: TStressRandom; WantFixed: Boolean): TModelFile;
var
  Tries, Index: LongInt;
  Candidate: TModelFile;
begin
  Result := nil;
  Lock;
  try
    if Files.Count = 0 then
      Exit;
    for Tries := 1 to 8 do
    begin
      Index := LongInt(RandomBelow(Random, Files.Count));
      Candidate := TModelFile(Files[Index]);
      if (not Candidate.Busy) and (Candidate.Fixed = WantFixed) then
      begin
        Candidate.Busy := True;
        Exit(Candidate);
      end;
    end;
  finally
    Unlock;
  end;
end;

procedure TStressModel.ReleaseFile(ModelFile: TModelFile);
begin
  Lock;
  ModelFile.Busy := False;
  Unlock;
end;

function TStressModel.AcquireFileById(FileId: QWord): TModelFile;
var
  Index: LongInt;
begin
  repeat
    Result := nil;
    Lock;
    try
      for Index := 0 to Files.Count - 1 do
        if TModelFile(Files[Index]).Id = FileId then
        begin
          Result := TModelFile(Files[Index]);
          Break;
        end;
      if Result = nil then
        Exit;
      if not Result.Busy then
      begin
        Result.Busy := True;
        Exit;
      end;
    finally
      Unlock;
    end;
    Sleep(1);
  until False;
end;

function TStressModel.FileIds: TQWordArray;
var
  Index: LongInt;
begin
  Result := nil;
  Lock;
  SetLength(Result, Files.Count);
  for Index := 0 to Files.Count - 1 do
    Result[Index] := TModelFile(Files[Index]).Id;
  Unlock;
end;

procedure TStressModel.AddFolder(const Path: string; IsDynamic: Boolean);
var
  Folder: TModelFolder;
begin
  Folder := TModelFolder.Create;
  Folder.Path := Path;
  Folder.Dynamic := IsDynamic;
  Lock;
  if Folders.IndexOf(Path) >= 0 then
    Folder.Free
  else
    Folders.AddObject(Path, Folder);
  Unlock;
end;

function TStressModel.FolderOf(const Path: string): TModelFolder;
var
  Index: LongInt;
begin
  Index := Folders.IndexOf(ParentOf(Path));
  if Index < 0 then
    Result := nil
  else
    Result := TModelFolder(Folders.Objects[Index]);
end;

function TStressModel.FindFolder(const Path: string): TModelFolder;
var
  Index: LongInt;
begin
  Lock;
  Index := Folders.IndexOf(Path);
  if Index < 0 then
    Result := nil
  else
    Result := TModelFolder(Folders.Objects[Index]);
  Unlock;
end;

function TStressModel.RandomFolder(var Random: TStressRandom; DynamicOnly: Boolean): string;
var
  Tries: LongInt;
  Folder: TModelFolder;
begin
  Result := '';
  Lock;
  try
    for Tries := 1 to 16 do
    begin
      Folder := TModelFolder(Folders.Objects[LongInt(RandomBelow(Random, Folders.Count))]);
      { The root holds the fixed folders only. }
      if (Folder.Path = '') or Folder.Removing or (DynamicOnly and not Folder.Dynamic) or
        IsLimitsPath(Folder.Path) then
        Continue;
      Exit(Folder.Path);
    end;
    { A fixed folder always does. }
    for Tries := 0 to Folders.Count - 1 do
    begin
      Folder := TModelFolder(Folders.Objects[Tries]);
      if (Folder.Path <> '') and not Folder.Dynamic and not DynamicOnly and not IsLimitsPath(Folder.Path) then
        Exit(Folder.Path);
    end;
  finally
    Unlock;
  end;
end;

function TStressModel.ReserveName(const Path: string): Boolean;
var
  Folder: TModelFolder;
begin
  Lock;
  try
    Folder := FolderOf(Path);
    Result := (Folder <> nil) and not Folder.Removing;
    if Result then
      Inc(Folder.EntryCount);
  finally
    Unlock;
  end;
end;

procedure TStressModel.ReleaseName(const Path: string);
var
  Folder: TModelFolder;
begin
  Lock;
  Folder := FolderOf(Path);
  if Folder <> nil then
    Dec(Folder.EntryCount);
  Unlock;
end;

function TStressModel.BeginFolderRemoval(const Path: string): Boolean;
var
  Index: LongInt;
  Folder: TModelFolder;
begin
  Lock;
  try
    Index := Folders.IndexOf(Path);
    if Index < 0 then
      Exit(False);
    Folder := TModelFolder(Folders.Objects[Index]);
    Result := Folder.Dynamic and not Folder.Removing and (Folder.EntryCount = 0);
    if Result then
      Folder.Removing := True;
  finally
    Unlock;
  end;
end;

procedure TStressModel.EndFolderRemoval(const Path: string; Removed: Boolean);
var
  Index: LongInt;
  Folder: TModelFolder;
begin
  Lock;
  try
    Index := Folders.IndexOf(Path);
    if Index < 0 then
      Exit;
    Folder := TModelFolder(Folders.Objects[Index]);
    if Removed then
    begin
      Folders.Delete(Index);
      Folder.Free;
      { Its name in the parent is gone. }
      Folder := FolderOf(Path);
      if Folder <> nil then
        Dec(Folder.EntryCount);
    end
    else
      Folder.Removing := False;
  finally
    Unlock;
  end;
end;

function TStressModel.AddLink(const Name, Target: string): TModelLink;
begin
  Result := TModelLink.Create;
  Result.Name := Name;
  Result.Target := Target;
  Lock;
  Links.Add(Result);
  Unlock;
end;

function TStressModel.TakeRandomLink(var Random: TStressRandom): TModelLink;
var
  Index: LongInt;
begin
  Result := nil;
  Lock;
  if Links.Count > 0 then
  begin
    Index := LongInt(RandomBelow(Random, Links.Count));
    Result := TModelLink(Links[Index]);
    Links.Delete(Index);
  end;
  Unlock;
end;

function TStressModel.FileCount: LongInt;
begin
  Lock;
  Result := Files.Count;
  Unlock;
end;

procedure TStressModel.CollectNames(Names: TStringList);
var
  Index, NameNumber: LongInt;
  ModelFile: TModelFile;
begin
  Lock;
  try
    for Index := 0 to Files.Count - 1 do
    begin
      ModelFile := TModelFile(Files[Index]);
      for NameNumber := 0 to High(ModelFile.Names) do
        Names.Add(ModelFile.Names[NameNumber]);
    end;
    for Index := 0 to Links.Count - 1 do
      Names.Add(TModelLink(Links[Index]).Name);
    for Index := 0 to Folders.Count - 1 do
      if Folders[Index] <> '' then
        Names.Add(Folders[Index]);
  finally
    Unlock;
  end;
end;

end.
