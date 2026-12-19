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
  The format's limits, run while the workers go on (in the folder
  "limits", which they leave alone):

  - the longest names (ASCII and multibyte UTF-8: 255 bytes on ext and
    memory volumes, 255 UTF-16 units on FAT, exFAT and NTFS) work and
    are listed whole, one more is refused with "name too long";
  - the deepest path up to the path limit (1023 bytes), one byte more
    refused;
  - many names in one folder until the folder, the inodes or the cap
    run out, all listed, then removed; on FAT12 and FAT16 the fixed
    root folder filled until "no space";
  - many handles open on one file, each reading right;
  - the largest file (FAT: 4 GiB - 1), refused one byte further; a
    sparse file with data 1 TiB out, refused at 1 PiB.

  The files that stay (long names, deep path, sparse) are fixed files
  of the model, checked again after remounting and rebooting.
}
unit FsStress.Limits;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  FsStress.Content,
  FsStress.Context;

procedure TestLongestNames(Context: TStressContext);
procedure TestDeepestPath(Context: TStressContext);
procedure TestManyNames(Context: TStressContext);
procedure TestFixedRootFolder(Context: TStressContext);
procedure TestManyHandles(Context: TStressContext; var Random: TStressRandom);
{ FAT's largest file; returns its model id (0: not made) so the fill
  phase can remove it afterwards. }
function TestLargestFile(Context: TStressContext): QWord;
procedure TestSparseFile(Context: TStressContext);

{ Makes a fixed model file Name holding Count bytes of generation 1;
  nil (with a failure unless out of space) if it could not. }
function MakeFixedFile(Context: TStressContext; const Name: string; Count: QWord): TObject;
{ Removes a fixed file the limits made. }
procedure RemoveFixedFile(Context: TStressContext; FileId: QWord);

implementation

uses
  Classes,
  SysUtils,
  StrUtils,
  Abi.SystemCalls,
  Sys.Files,
  FsStress.Model,
  FsStress.Volumes,
  FsStress.Report,
  FsStress.Verifier,
  FsStress.FileOperations;

const
  MaximumPathLength = 1023;
  ManyNamesCap = 4000;
  ManyNamesCapSlowFolders = 2000;
  HandleCap = 2000;
  SparseOffset = QWord(1) shl 40;
  BeyondAnyFile = QWord(1) shl 50;
  ThreeByteCharacter = #$E6#$97#$A5;
  FourByteCharacter = #$F0#$9F#$93#$81;
  TwoByteCharacter = #$C3#$A9;

function MakeFixedFile(Context: TStressContext; const Name: string; Count: QWord): TObject;
var
  Path: string;
  Handle: Int64;
  ModelFile: TModelFile;
begin
  Result := nil;
  if not Context.Model.ReserveName(Name) then
    Exit;
  Path := FullPathOf(Context, Name);
  Handle := OpenFile(PChar(Path), OpenRead or OpenWrite or OpenCreate or OpenExclusive);
  if Handle < 0 then
  begin
    Context.Model.ReleaseName(Name);
    if Handle <> -ErrorNoSpace then
      ReportFailure(Path + ': creating it: ' + ErrorText(-Handle));
    Exit;
  end;
  ModelFile := TModelFile.Create(Context.Model.NewFileId, Name);
  ModelFile.Fixed := True;
  ModelFile.Busy := True;
  Context.Model.Lock;
  Context.Model.Files.Add(ModelFile);
  Context.Model.Unlock;
  WriteRange(Context, Handle, ModelFile, 0, Count, ModelFile.NewGeneration, False);
  CloseFile(Handle);
  Context.Model.ReleaseFile(ModelFile);
  Result := ModelFile;
end;

procedure RemoveFixedFile(Context: TStressContext; FileId: QWord);
var
  ModelFile: TModelFile;
begin
  ModelFile := Context.Model.AcquireFileById(FileId);
  if ModelFile <> nil then
    RemoveModelFile(Context, ModelFile);
end;

function MakeLimitsFolder(Context: TStressContext; const Name: string): Boolean;
var
  Error: LongInt;
begin
  Result := Context.Model.ReserveName(Name);
  if not Result then
    Exit;
  Error := CreateDirectory(PChar(FullPathOf(Context, Name)));
  Result := Error = ErrorNone;
  if Result then
    Context.Model.AddFolder(Name, False)
  else
  begin
    Context.Model.ReleaseName(Name);
    if Error <> ErrorNoSpace then
      ReportFailure(FullPathOf(Context, Name) + ': making it: ' + ErrorText(Error));
  end;
end;

function ListedIn(Context: TStressContext; const Folder, Name: string): Boolean;
var
  Names: TStringList;
begin
  Names := TStringList.Create;
  try
    ListTree(Context.Target.RootPath, Folder, Names);
    Names.CaseSensitive := True;
    Result := Names.IndexOf(JoinPath(Folder, Name)) >= 0;
  finally
    Names.Free;
  end;
end;

{ A name of the longest length works and is listed whole; one unit more
  is refused. }
procedure TryNameLength(Context: TStressContext; const Folder, Longest, TooLong, What: string);
var
  Path: string;
  Handle: Int64;
begin
  if MakeFixedFile(Context, JoinPath(Folder, Longest), 100) = nil then
  begin
    ReportFailure('the longest name (' + What + ', ' + IntToStr(Length(Longest)) + ' bytes) could not be made');
    Exit;
  end;
  if not ListedIn(Context, Folder, Longest) then
    ReportFailure('the longest name (' + What + ', ' + IntToStr(Length(Longest)) + ' bytes) is not listed whole');
  Path := FullPathOf(Context, JoinPath(Folder, TooLong));
  Handle := OpenFile(PChar(Path), OpenWrite or OpenCreate or OpenExclusive);
  if Handle >= 0 then
  begin
    CloseFile(Handle);
    RemovePath(PChar(Path));
    ReportFailure('a name one longer than the longest (' + What + ', ' + IntToStr(Length(TooLong)) + ' bytes) was made');
  end
  else if Handle <> -ErrorNameTooLong then
    ReportFailure('a name one longer than the longest (' + What + '): ' + ErrorText(-Handle) + ', not name too long');
  if CreateDirectory(PChar(Path)) <> ErrorNameTooLong then
    ReportFailure('a folder name one longer than the longest (' + What + ') was not refused as too long');
end;

function Repeated(const Piece: string; Count: LongInt): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 1 to Count do
    Result := Result + Piece;
end;

procedure TestLongestNames(Context: TStressContext);
const
  Folder = LimitsFolder + '/names';
var
  Longest: LongInt;
begin
  if not MakeLimitsFolder(Context, Folder) then
    Exit;
  { A name is at most 255 bytes of UTF-8 on every format (the system's
    limit; the UTF-16 formats would take 255 units, up to 765 bytes):
    the longest in plain ASCII and in characters of two, three and four
    bytes, each with one byte more refused. }
  Longest := Context.Target.MaximumNameLength;
  TryNameLength(Context, Folder, 'L' + StringOfChar('a', Longest - 1), 'M' + StringOfChar('a', Longest), 'ASCII');
  TryNameLength(Context, Folder, Repeated(ThreeByteCharacter, Longest div 3),
    Repeated(ThreeByteCharacter, Longest div 3) + 'x', 'three-byte UTF-8');
  TryNameLength(Context, Folder, Repeated(TwoByteCharacter, Longest div 2) + 'b',
    Repeated(TwoByteCharacter, Longest div 2) + 'bb', 'two-byte UTF-8');
  TryNameLength(Context, Folder, Repeated(FourByteCharacter, Longest div 4) + 'ccc',
    Repeated(FourByteCharacter, Longest div 4) + 'cccc', 'four-byte UTF-8 (surrogate pairs in UTF-16)');
  Note('longest names: done');
end;

procedure TestDeepestPath(Context: TStressContext);
const
  Component = 'level-of-a-deep-path-0123456789';
var
  Current, Next, Name, Path: string;
  Depth: LongInt;
  Remaining: LongInt;
  Handle: Int64;
begin
  Current := LimitsFolder + '/deep';
  if not MakeLimitsFolder(Context, Current) then
    Exit;
  Depth := 1;
  repeat
    Next := Current + '/' + Component;
    { Room for the folder and a file of a few bytes in it. }
    if Length(FullPathOf(Context, Next)) + 8 > MaximumPathLength then
      Break;
    if not MakeLimitsFolder(Context, Next) then
      Exit;
    Current := Next;
    Inc(Depth);
  until False;
  { A file whose path is exactly the longest. }
  Remaining := MaximumPathLength - Length(FullPathOf(Context, Current)) - 1;
  if Remaining > Context.Target.MaximumNameLength then
    Remaining := Context.Target.MaximumNameLength;
  Name := Current + '/' + StringOfChar('z', Remaining);
  if Length(FullPathOf(Context, Name)) = MaximumPathLength then
  begin
    if MakeFixedFile(Context, Name, 4096) = nil then
      ReportFailure('a file at the longest path (' + IntToStr(MaximumPathLength) + ' bytes) could not be made');
    Path := FullPathOf(Context, Name) + 'z';
    Handle := OpenFile(PChar(Path), OpenWrite or OpenCreate);
    if Handle >= 0 then
    begin
      CloseFile(Handle);
      ReportFailure('a path of ' + IntToStr(Length(Path)) + ' bytes was taken');
    end
    else if Handle <> -ErrorNameTooLong then
      ReportFailure('a path one byte too long: ' + ErrorText(-Handle) + ', not name too long');
  end;
  Note(Format('deepest path: %d folders, %d bytes', [Depth, Length(FullPathOf(Context, Name))]));
end;

{ Makes names in Folder (an absolute path) until something runs out or
  Cap; the names made go into Made. The error that stopped it (0 at
  the cap). }
function FillFolder(const Folder, Prefix: string; Cap: LongInt; Made: TStringList; LongNames: Boolean): LongInt;
var
  Name: string;
  Handle: Int64;
begin
  Result := ErrorNone;
  while Made.Count < Cap do
  begin
    if LongNames then
      Name := Format('%s long name of an entry %d', [Prefix, Made.Count])
    else
      Name := Format('%s%d', [Prefix, Made.Count]);
    Handle := OpenFile(PChar(Folder + '/' + Name), OpenWrite or OpenCreate or OpenExclusive);
    if Handle < 0 then
      Exit(-Handle);
    CloseFile(Handle);
    Made.Add(Name);
  end;
end;

procedure CheckAndRemoveNames(const Folder: string; Made: TStringList; const What: string);
var
  Listed: TStringList;
  Index, Error: LongInt;
begin
  Listed := TStringList.Create;
  try
    ListTree(Folder, '', Listed);
    Listed.Sorted := True;
    Listed.CaseSensitive := True;
    for Index := 0 to Made.Count - 1 do
      if Listed.IndexOf(Made[Index]) < 0 then
      begin
        ReportFailure(What + ': ' + Folder + '/' + Made[Index] + ' was made but is not listed');
        Break;
      end;
    for Index := 0 to Made.Count - 1 do
    begin
      Error := RemovePath(PChar(Folder + '/' + Made[Index]));
      if Error <> ErrorNone then
      begin
        ReportFailure(What + ': removing ' + Folder + '/' + Made[Index] + ': ' + ErrorText(Error));
        Break;
      end;
    end;
  finally
    Listed.Free;
  end;
end;

procedure TestManyNames(Context: TStressContext);
const
  Folder = LimitsFolder + '/many';
var
  Made: TStringList;
  Error, Cap: LongInt;
begin
  if not MakeLimitsFolder(Context, Folder) then
    Exit;
  if Context.Target.HasInodeLimit then
    Cap := ManyNamesCap
  else
    Cap := ManyNamesCapSlowFolders;
  Made := TStringList.Create;
  try
    Error := FillFolder(FullPathOf(Context, Folder), 'm', Cap, Made, False);
    if (Error <> ErrorNone) and (Error <> ErrorNoSpace) then
      ReportFailure(Format('many names: the %dth name: %s', [Made.Count + 1, ErrorText(Error)]))
    else
      Note(Format('many names: %d made, then %s', [Made.Count,
        IfThen(Error = ErrorNone, 'the cap', 'no space (' + IntToStr(Error) + ')')]));
    CheckAndRemoveNames(FullPathOf(Context, Folder), Made, 'many names');
  finally
    Made.Free;
  end;
end;

procedure TestFixedRootFolder(Context: TStressContext);
var
  Made: TStringList;
  Error: LongInt;
  ShortCount: LongInt;
begin
  if not Context.Target.HasFixedRoot then
    Exit;
  Made := TStringList.Create;
  try
    { Short names (one entry each), then long ones (several) into what
      the short ones left when some are removed again. }
    Error := FillFolder(Context.Target.MountPath, 'r', 4096, Made, False);
    ShortCount := Made.Count;
    if Error <> ErrorNoSpace then
      ReportFailure('the fixed root folder: ' + IntToStr(ShortCount) + ' names, then ' + ErrorText(Error) +
        ', not no space');
    CheckAndRemoveNames(Context.Target.MountPath, Made, 'the fixed root folder');
    Made.Clear;
    Error := FillFolder(Context.Target.MountPath, 'R', 4096, Made, True);
    if Error <> ErrorNoSpace then
      ReportFailure('the fixed root folder (long names): ' + IntToStr(Made.Count) + ' names, then ' + ErrorText(Error));
    Note(Format('fixed root folder: full at %d short names, %d long ones', [ShortCount, Made.Count]));
    CheckAndRemoveNames(Context.Target.MountPath, Made, 'the fixed root folder');
  finally
    Made.Free;
  end;
end;

procedure TestManyHandles(Context: TStressContext; var Random: TStressRandom);
const
  FileBytes = 65536;
var
  ModelFile: TModelFile;
  Handles: array of Int64;
  Count, Index: LongInt;
  Handle, Got: Int64;
  Offset, Actual: QWord;
  Stopped: LongInt;
begin
  ModelFile := TModelFile(MakeFixedFile(Context, LimitsFolder + '/handles.bin', FileBytes));
  if (ModelFile = nil) or (ModelFile.Size <> FileBytes) then
    Exit;
  Handles := nil;
  SetLength(Handles, HandleCap);
  Count := 0;
  Stopped := ErrorNone;
  while Count < HandleCap do
  begin
    Handle := OpenFile(PChar(FullPathOf(Context, ModelFile.Names[0])), OpenRead);
    if Handle < 0 then
    begin
      Stopped := -Handle;
      Break;
    end;
    Handles[Count] := Handle;
    Inc(Count);
  end;
  if (Stopped <> ErrorNone) and (Stopped <> ErrorTooManyHandles) then
    ReportFailure(Format('many handles: the %dth open: %s', [Count + 1, ErrorText(Stopped)]));
  for Index := 0 to Count - 1 do
  begin
    Offset := RandomBelow(Random, FileBytes div 8) * 8;
    Got := ReadFileAt(Handles[Index], @Actual, 8, Offset);
    if (Got <> 8) or (Actual <> ContentWord(ModelFile.Id, 1, Offset div 8)) then
    begin
      ReportFailure(Format('many handles: handle %d of %d read wrong at %d', [Index, Count, Offset]));
      Break;
    end;
  end;
  for Index := 0 to Count - 1 do
    CloseFile(Handles[Index]);
  Note(Format('many handles: %d open on one file%s', [Count,
    IfThen(Stopped = ErrorTooManyHandles, ' (the most a program may have)', '')]));
end;

{ A write or resize past the largest size must fail and leave the size. }
procedure ExpectRefusedBeyond(Context: TStressContext; ModelFile: TModelFile; Offset: QWord; const What: string);
var
  Handle, Written: Int64;
  Information: TFileInformation;
  Value: Char;
  Error: LongInt;
begin
  Handle := OpenFile(PChar(FullPathOf(Context, ModelFile.Names[0])), OpenRead or OpenWrite);
  if Handle < 0 then
  begin
    ReportFailure(What + ': opening it: ' + ErrorText(-Handle));
    Exit;
  end;
  Value := 'x';
  Written := WriteFileAt(Handle, @Value, 1, Offset);
  if Written >= 0 then
    ReportFailure(Format('%s: a byte at %d was written (%d)', [What, Offset, Written]))
  else
    Note(Format('%s: a byte at %d refused: %s', [What, Offset, ErrorText(-Written)]));
  Error := SetFileSize(Handle, Offset + 1);
  if Error = ErrorNone then
    ReportFailure(Format('%s: its size was set to %d', [What, Offset + 1]));
  if (GetHandleInformation(Handle, Information) = ErrorNone) and (Information.SizeInBytes <> ModelFile.Size) then
    ReportFailure(Format('%s: the refused write left the size at %d (it was %d)', [What, Information.SizeInBytes,
      ModelFile.Size]));
  CloseFile(Handle);
end;

function TestLargestFile(Context: TStressContext): QWord;
const
  Name = LimitsFolder + '/largest.bin';
  EndBytes = 65536;
var
  ModelFile: TModelFile;
  Handle: Int64;
  Largest: QWord;
  Error: LongInt;
begin
  Result := 0;
  Largest := Context.Target.MaximumFileSize;
  if (Largest = 0) or (Context.Target.TotalBytes < Largest + QWord(64) * 1024 * 1024) then
    Exit;
  ModelFile := TModelFile(MakeFixedFile(Context, Name, EndBytes));
  if ModelFile = nil then
    Exit;
  Result := ModelFile.Id;
  ModelFile := Context.Model.AcquireFileById(Result);
  Handle := OpenFile(PChar(FullPathOf(Context, Name)), OpenRead or OpenWrite);
  if Handle < 0 then
  begin
    ReportFailure(Name + ': opening it: ' + ErrorText(-Handle));
    Context.Model.ReleaseFile(ModelFile);
    Exit;
  end;
  Error := SetFileSize(Handle, Largest);
  if Error = ErrorNone then
  begin
    ModelFile.ApplyResize(Largest);
    WriteRange(Context, Handle, ModelFile, Largest - EndBytes, EndBytes, ModelFile.NewGeneration, False);
  end
  else if Error = ErrorNoSpace then
    Note('largest file: no room left for ' + IntToStr(Largest) + ' bytes')
  else
    ReportFailure(Format('%s: growing it to %d bytes: %s', [Name, Largest, ErrorText(Error)]));
  CloseFile(Handle);
  if ModelFile.Size = Largest then
  begin
    ExpectRefusedBeyond(Context, ModelFile, Largest, 'largest file');
    VerifyFile(Context.Target, ModelFile);
    Note(Format('largest file: %d bytes', [Largest]));
  end;
  Context.Model.ReleaseFile(ModelFile);
end;

procedure TestSparseFile(Context: TStressContext);
const
  Name = LimitsFolder + '/sparse.bin';
  DataBytes = 65536;
var
  ModelFile: TModelFile;
  Handle: Int64;
  Before: QWord;
begin
  if not Context.Target.HasSparseFiles then
    Exit;
  ModelFile := TModelFile(MakeFixedFile(Context, Name, DataBytes));
  if ModelFile = nil then
    Exit;
  ModelFile := Context.Model.AcquireFileById(ModelFile.Id);
  Handle := OpenFile(PChar(FullPathOf(Context, Name)), OpenRead or OpenWrite);
  if Handle >= 0 then
  begin
    Before := ModelFile.Size;
    if WriteRange(Context, Handle, ModelFile, SparseOffset - DataBytes, DataBytes, ModelFile.NewGeneration, False) then
      Note(Format('sparse file: data at 0 and at %d', [SparseOffset - DataBytes]))
    else if ModelFile.Size = Before then
      Note('sparse file: no room for the far data');
    CloseFile(Handle);
    VerifyFile(Context.Target, ModelFile);
    ExpectRefusedBeyond(Context, ModelFile, BeyondAnyFile, 'sparse file');
  end
  else
    ReportFailure(Name + ': opening it: ' + ErrorText(-Handle));
  Context.Model.ReleaseFile(ModelFile);
end;

end.
