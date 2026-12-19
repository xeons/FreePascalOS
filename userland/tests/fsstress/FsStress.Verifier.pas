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
  Checks the volume against the model: a file's size, kind, link count
  and every byte (each range against its generation), that its other
  names are the same node, a symbolic link's target, and that the
  folders under the test root hold exactly the names the models have.

  After a write that failed (no space), CheckFailedWrite accepts each
  byte of the range written either as it was or as the write would have
  made it, and every other byte only as it was.
}
unit FsStress.Verifier;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Classes,
  FsStress.Model,
  FsStress.Volumes;

const
  VerifyChunkBytes = 256 * 1024;
  { Holes longer than this are checked by samples. }
  LongHoleBytes = 16 * 1024 * 1024;
  HoleSampleBytes = 64 * 1024;

{ The bytes the model says [Offset, Offset + Count) of ModelFile hold
  (zeros past its end). }
procedure ExpectedBytes(ModelFile: TModelFile; Offset, Count: QWord; Buffer: PByte);
function VerifyFile(constref Target: TStressTarget; ModelFile: TModelFile): Boolean;
function VerifyLink(constref Target: TStressTarget; Link: TModelLink): Boolean;
{ Every file and link of Model. }
function VerifyModel(constref Target: TStressTarget; Model: TStressModel): Boolean;
{ The names under the test root against those of all Models. }
function VerifyListing(constref Target: TStressTarget; Models: TList): Boolean;
{ After a write of Count bytes of generation Generation at Offset that
  failed: the file on Handle holds, at each byte, what the model says or
  (inside the range) what the write would have put there. }
function CheckFailedWrite(constref Target: TStressTarget; Handle: Int64; ModelFile: TModelFile;
  Offset, Count, Generation: QWord): Boolean;
{ Lists the names under Folder (relative, '/'-separated, recursively)
  into Names. }
procedure ListTree(const Root, Folder: string; Names: TStringList);

implementation

uses
  SysUtils,
  StrUtils,
  Abi.SystemCalls,
  Sys.Files,
  FsStress.Content,
  FsStress.Report;

function FullPath(constref Target: TStressTarget; const Name: string): string;
begin
  Result := Target.RootPath + '/' + Name;
end;

procedure ExpectedBytes(ModelFile: TModelFile; Offset, Count: QWord; Buffer: PByte);
var
  Index: LongInt;
  Start, Stop: QWord;
begin
  FillChar(Buffer^, Count, 0);
  for Index := 0 to High(ModelFile.Segments) do
  begin
    Start := ModelFile.Segments[Index].Start;
    Stop := ModelFile.Segments[Index].Stop;
    if (Stop <= Offset) or (Start >= Offset + Count) then
      Continue;
    if Start < Offset then
      Start := Offset;
    if Stop > Offset + Count then
      Stop := Offset + Count;
    FillContent(@Buffer[Start - Offset], ModelFile.Id, ModelFile.Segments[Index].Generation, Start, Stop - Start);
  end;
end;

{ Checks [Offset, Offset + Count) of the file on Handle against the
  model, in chunks. }
function CompareRange(Handle: Int64; ModelFile: TModelFile; const Path: string; Offset, Count: QWord;
  Actual, Expected: PByte): Boolean;
var
  Chunk, Index: QWord;
  Got: Int64;
begin
  while Count > 0 do
  begin
    Chunk := Count;
    if Chunk > VerifyChunkBytes then
      Chunk := VerifyChunkBytes;
    Got := ReadFileAt(Handle, Actual, Chunk, Offset);
    if Got <> Int64(Chunk) then
    begin
      if Got < 0 then
        ReportFailure(Format('%s: reading %d bytes at %d: %s', [Path, Chunk, Offset, ErrorText(-Got)]))
      else
        ReportFailure(Format('%s: read %d of %d bytes at %d (size %d)', [Path, Got, Chunk, Offset, ModelFile.Size]));
      Exit(False);
    end;
    ExpectedBytes(ModelFile, Offset, Chunk, Expected);
    if CompareByte(Actual^, Expected^, Chunk) <> 0 then
    begin
      Index := 0;
      while Actual[Index] = Expected[Index] do
        Inc(Index);
      ReportFailure(MismatchText(Path, Offset + Index, @Expected[Index], @Actual[Index], Chunk - Index));
      Exit(False);
    end;
    Inc(Offset, Chunk);
    Dec(Count, Chunk);
  end;
  Result := True;
end;

function CompareContents(constref Target: TStressTarget; Handle: Int64; ModelFile: TModelFile;
  const Path: string): Boolean;
var
  Actual, Expected: PByte;
  Index: LongInt;
  Start, Length: QWord;
  Got: Int64;
begin
  Result := True;
  Actual := GetMem(VerifyChunkBytes);
  Expected := GetMem(VerifyChunkBytes);
  try
    for Index := 0 to High(ModelFile.Segments) do
    begin
      Start := ModelFile.Segments[Index].Start;
      Length := ModelFile.Segments[Index].Stop - Start;
      { A long hole (a sparse file, a file grown to the largest size):
        its ends and its middle. }
      if (ModelFile.Segments[Index].Generation = 0) and (Length > LongHoleBytes) then
        Result := CompareRange(Handle, ModelFile, Path, Start, HoleSampleBytes, Actual, Expected) and
          CompareRange(Handle, ModelFile, Path, Start + (Length div 2) and not QWord(4095), HoleSampleBytes,
            Actual, Expected) and
          CompareRange(Handle, ModelFile, Path, Start + Length - HoleSampleBytes, HoleSampleBytes, Actual, Expected)
      else
        Result := CompareRange(Handle, ModelFile, Path, Start, Length, Actual, Expected);
      if not Result then
        Exit;
    end;
    { Nothing past the end. }
    Got := ReadFileAt(Handle, Actual, 16, ModelFile.Size);
    if Got <> 0 then
    begin
      ReportFailure(Format('%s: reading at its end (%d) gave %d', [Path, ModelFile.Size, Got]));
      Result := False;
    end;
  finally
    FreeMem(Actual);
    FreeMem(Expected);
  end;
end;

function VerifyFile(constref Target: TStressTarget; ModelFile: TModelFile): Boolean;
var
  Path: string;
  Information, Other: TFileInformation;
  Error, NameNumber: LongInt;
  Handle: Int64;
begin
  Path := FullPath(Target, ModelFile.Names[0]);
  Error := GetLinkInformation(PChar(Path), Information);
  if Error <> ErrorNone then
  begin
    ReportFailure(Path + ': ' + ErrorText(Error) + ' (the model has it, ' + IntToStr(ModelFile.Size) + ' bytes)');
    Exit(False);
  end;
  if Information.Kind <> KindFile then
  begin
    ReportFailure(Format('%s: kind %d, not a file', [Path, Information.Kind]));
    Exit(False);
  end;
  if Information.SizeInBytes <> ModelFile.Size then
  begin
    ReportFailure(Format('%s: size %d, expected %d', [Path, Information.SizeInBytes, ModelFile.Size]));
    Exit(False);
  end;
  if Target.HasHardLinks and (Information.LinkCount <> LongWord(Length(ModelFile.Names))) then
  begin
    ReportFailure(Format('%s: %d links, expected %d', [Path, Information.LinkCount, Length(ModelFile.Names)]));
    Exit(False);
  end;
  for NameNumber := 1 to High(ModelFile.Names) do
  begin
    Error := GetLinkInformation(PChar(FullPath(Target, ModelFile.Names[NameNumber])), Other);
    if (Error <> ErrorNone) or (Other.NodeNumber <> Information.NodeNumber) then
    begin
      ReportFailure(Format('%s: the hard link %s is %s', [Path, ModelFile.Names[NameNumber],
        IfThen(Error <> ErrorNone, ErrorText(Error), 'another node')]));
      Exit(False);
    end;
  end;
  Handle := OpenFile(PChar(Path), OpenRead);
  if Handle < 0 then
  begin
    ReportFailure(Path + ': opening it: ' + ErrorText(-Handle));
    Exit(False);
  end;
  try
    Result := CompareContents(Target, Handle, ModelFile, Path);
  finally
    CloseFile(Handle);
  end;
end;

function VerifyLink(constref Target: TStressTarget; Link: TModelLink): Boolean;
var
  Actual: string;
  Error: LongInt;
begin
  Error := ReadLinkTarget(FullPath(Target, Link.Name), Actual);
  Result := (Error = ErrorNone) and (Actual = Link.Target);
  if Error <> ErrorNone then
    ReportFailure(FullPath(Target, Link.Name) + ': reading the symbolic link: ' + ErrorText(Error))
  else if not Result then
    ReportFailure(Format('%s: the symbolic link points to "%s", expected "%s"', [FullPath(Target, Link.Name), Actual,
      Link.Target]));
end;

function VerifyModel(constref Target: TStressTarget; Model: TStressModel): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  { No thread changes the model while it is checked as a whole. }
  for Index := 0 to Model.Files.Count - 1 do
    if not VerifyFile(Target, TModelFile(Model.Files[Index])) then
      Result := False;
  for Index := 0 to Model.Links.Count - 1 do
    if not VerifyLink(Target, TModelLink(Model.Links[Index])) then
      Result := False;
end;

procedure ListTree(const Root, Folder: string; Names: TStringList);
var
  Handle: Int64;
  Entry: TDirectoryEntry;
  Name, Relative: string;
  Subfolders: TStringList;
  Index: LongInt;
begin
  Subfolders := TStringList.Create;
  try
    if Folder = '' then
      Handle := OpenFile(PChar(Root), OpenRead)
    else
      Handle := OpenFile(PChar(Root + '/' + Folder), OpenRead);
    if Handle < 0 then
    begin
      ReportFailure('listing ' + Root + '/' + Folder + ': ' + ErrorText(-Handle));
      Exit;
    end;
    while ReadDirectoryEntry(Handle, Entry) do
    begin
      Name := string(PChar(@Entry.Name[0]));
      if (Name = '.') or (Name = '..') then
        Continue;
      Relative := JoinPath(Folder, Name);
      Names.Add(Relative);
      if Entry.Kind = KindDirectory then
        Subfolders.Add(Relative);
    end;
    CloseFile(Handle);
    for Index := 0 to Subfolders.Count - 1 do
      ListTree(Root, Subfolders[Index], Names);
  finally
    Subfolders.Free;
  end;
end;

function VerifyListing(constref Target: TStressTarget; Models: TList): Boolean;
var
  Expected, Actual: TStringList;
  Index: LongInt;
begin
  Result := True;
  Expected := TStringList.Create;
  Actual := TStringList.Create;
  try
    for Index := 0 to Models.Count - 1 do
      TStressModel(Models[Index]).CollectNames(Expected);
    ListTree(Target.RootPath, '', Actual);
    Expected.Sort;
    Actual.Sort;
    Expected.CaseSensitive := True;
    Actual.CaseSensitive := True;
    for Index := 0 to Actual.Count - 1 do
      if Expected.IndexOf(Actual[Index]) < 0 then
      begin
        ReportFailure('listing: ' + FullPath(Target, Actual[Index]) + ' is there but the model does not have it');
        Result := False;
      end;
    for Index := 0 to Expected.Count - 1 do
      if Actual.IndexOf(Expected[Index]) < 0 then
      begin
        ReportFailure('listing: ' + FullPath(Target, Expected[Index]) + ' is missing from its folder''s listing');
        Result := False;
      end;
  finally
    Expected.Free;
    Actual.Free;
  end;
end;

function CheckFailedWrite(constref Target: TStressTarget; Handle: Int64; ModelFile: TModelFile;
  Offset, Count, Generation: QWord): Boolean;
var
  Information: TFileInformation;
  Actual, Expected: PByte;
  Position, Chunk, Index, Size: QWord;
  Got: Int64;
  Path: string;
  Error: LongInt;
begin
  Path := FullPath(Target, ModelFile.Names[0]);
  Error := GetHandleInformation(Handle, Information);
  if Error <> ErrorNone then
  begin
    ReportFailure(Path + ': after a failed write: ' + ErrorText(Error));
    Exit(False);
  end;
  Size := Information.SizeInBytes;
  if (Size <> ModelFile.Size) and ((Size < ModelFile.Size) or (Size > Offset + Count)) then
  begin
    ReportFailure(Format('%s: size %d after a failed write of %d at %d (it was %d)', [Path, Size, Count, Offset,
      ModelFile.Size]));
    Exit(False);
  end;
  Result := True;
  Actual := GetMem(VerifyChunkBytes);
  Expected := GetMem(VerifyChunkBytes);
  try
    Position := 0;
    while Position < Size do
    begin
      Chunk := Size - Position;
      if Chunk > VerifyChunkBytes then
        Chunk := VerifyChunkBytes;
      Got := ReadFileAt(Handle, Actual, Chunk, Position);
      if Got <> Int64(Chunk) then
      begin
        ReportFailure(Format('%s: reading after a failed write: %d of %d bytes at %d', [Path, Got, Chunk, Position]));
        Exit(False);
      end;
      ExpectedBytes(ModelFile, Position, Chunk, Expected);
      Index := 0;
      while Index < Chunk do
      begin
        if (Actual[Index] <> Expected[Index]) and not ((Position + Index >= Offset) and
          (Position + Index < Offset + Count) and
          (Actual[Index] = ContentByte(ModelFile.Id, Generation, Position + Index))) then
        begin
          ReportFailure('after a failed write of ' + IntToStr(Count) + ' bytes at ' + IntToStr(Offset) + ': ' +
            MismatchText(Path, Position + Index, @Expected[Index], @Actual[Index], 1));
          Exit(False);
        end;
        Inc(Index);
      end;
      Inc(Position, Chunk);
    end;
  finally
    FreeMem(Actual);
    FreeMem(Expected);
  end;
end;

end.
