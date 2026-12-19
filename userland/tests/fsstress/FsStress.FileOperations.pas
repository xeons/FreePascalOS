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
  The workers' operations on a file's contents: create, write at a
  random offset, append, overwrite, truncate up and down, write through
  a shared mapping, fsync (the file and its folder), verify, delete.

  Each runs on a file the caller acquired (TStressModel.AcquireFile) and
  brings the model along with what the volume acknowledged. Running out
  of space is no failure: the bytes of the failed write must each be as
  they were or as written (CheckFailedWrite), then the file is cut back
  to where the write started, so the model is exact again. Any other
  error, or a wrong byte, is a failure.
}
unit FsStress.FileOperations;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  FsStress.Content,
  FsStress.Model,
  FsStress.Context;

const
  { The most one write call moves. }
  WriteChunkBytes = 256 * 1024;

function FullPathOf(Context: TStressContext; const Name: string): string;
{ A new name for file FileId in Folder. }
function NewFileName(var Random: TStressRandom; const Folder: string; FileId: QWord; Prefix: Char): string;

{ Writes Count bytes of generation Generation at Offset through Handle
  (Appending: at the end, through the handle's position), the model
  following each piece written. False when it stopped early (no space,
  handled) or failed. }
function WriteRange(Context: TStressContext; Handle: Int64; ModelFile: TModelFile;
  Offset, Count, Generation: QWord; Appending: Boolean): Boolean;

{ Marks a synced file dirty in the sync log before it changes. }
procedure BeforeChange(Context: TStressContext; ModelFile: TModelFile);

procedure CreateModelFile(Context: TStressContext; var Random: TStressRandom);
procedure WriteAtRandomOffset(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure AppendToFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure OverwriteFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure TruncateFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure WriteThroughMapping(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure SyncModelFile(Context: TStressContext; ModelFile: TModelFile);
procedure RemoveModelFile(Context: TStressContext; ModelFile: TModelFile);
{ Fsyncs the folder Folder (relative to the test root). }
function SyncFolder(Context: TStressContext; const Folder: string): LongInt;

implementation

uses
  SysUtils,
  StrUtils,
  Math,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Memory,
  FsStress.Report,
  FsStress.Verifier;

const
  NameCharacters = 'abcdefghijklmnopqrstuvwxyz0123456789_-';
  { Pieces of names in more than one byte of UTF-8: Latin, Greek, CJK, an
    emoji (two UTF-16 units). }
  WideNamePieces: array[0..4] of string = (#$C3#$A9, #$CE#$A9, #$E6#$97#$A5#$E6#$9C#$AC, #$F0#$9F#$93#$81,
    #$C3#$BC#$C3#$9F);
  PageBytes = 4096;

function FullPathOf(Context: TStressContext; const Name: string): string;
begin
  Result := Context.Target.RootPath + '/' + Name;
end;

function NewFileName(var Random: TStressRandom; const Folder: string; FileId: QWord; Prefix: Char): string;
var
  Length, Index: LongInt;
begin
  Result := Prefix + IntToHex(FileId, 1) + '-';
  Length := 2 + LongInt(RandomBelow(Random, 24));
  for Index := 1 to Length do
    Result := Result + NameCharacters[1 + RandomBelow(Random, System.Length(NameCharacters))];
  if RandomChance(Random, 20) then
    Result := Result + WideNamePieces[RandomBelow(Random, System.Length(WideNamePieces))];
  if RandomChance(Random, 30) then
    Result := Result + '.dat';
  Result := JoinPath(Folder, Result);
end;

procedure BeforeChange(Context: TStressContext; ModelFile: TModelFile);
begin
  if (Context.SyncLog <> nil) and ModelFile.Synced then
  begin
    Context.SyncLog.RecordDirty(ModelFile);
    ModelFile.Synced := False;
  end;
end;

{ After running out of space at Offset: the bytes are each old or new,
  then the file is cut back to Offset (or its old size). }
function RecoverFromNoSpace(Context: TStressContext; Handle: Int64; ModelFile: TModelFile;
  Offset, Count, Generation: QWord): Boolean;
var
  Kept: QWord;
  Error: LongInt;
begin
  Context.CountNoSpace;
  Result := CheckFailedWrite(Context.Target, Handle, ModelFile, Offset, Count, Generation);
  if not Result then
    Exit;
  Kept := Min(ModelFile.Size, Offset);
  Error := SetFileSize(Handle, Kept);
  if Error <> ErrorNone then
  begin
    ReportFailure(Format('%s: cutting it back to %d after running out of space: %s',
      [FullPathOf(Context, ModelFile.Names[0]), Kept, ErrorText(Error)]));
    Exit(False);
  end;
  ModelFile.ApplyResize(Kept);
end;

function WriteRange(Context: TStressContext; Handle: Int64; ModelFile: TModelFile;
  Offset, Count, Generation: QWord; Appending: Boolean): Boolean;
var
  Buffer: PByte;
  Done, Piece: QWord;
  Written: Int64;
begin
  Result := False;
  if Count = 0 then
    Exit(True);
  Buffer := GetMem(Min(Count, QWord(WriteChunkBytes)));
  try
    Done := 0;
    while Done < Count do
    begin
      Piece := Min(Count - Done, QWord(WriteChunkBytes));
      FillContent(Buffer, ModelFile.Id, Generation, Offset + Done, Piece);
      if Appending then
        Written := WriteFile(Handle, Buffer, Piece)
      else
        Written := WriteFileAt(Handle, Buffer, Piece, Offset + Done);
      if Written = -ErrorNoSpace then
      begin
        RecoverFromNoSpace(Context, Handle, ModelFile, Offset + Done, Piece, Generation);
        Exit;
      end;
      if Written <= 0 then
      begin
        ReportFailure(Format('%s: writing %d bytes at %d: %s', [FullPathOf(Context, ModelFile.Names[0]), Piece,
          Offset + Done, IfThen(Written < 0, ErrorText(-Written), 'nothing written')]));
        Exit;
      end;
      ModelFile.ApplyWrite(Offset + Done, QWord(Written), Generation);
      Inc(Done, QWord(Written));
    end;
    Result := True;
  finally
    FreeMem(Buffer);
  end;
end;

function OpenModelFile(Context: TStressContext; ModelFile: TModelFile; Flags: LongWord): Int64;
begin
  Result := OpenFile(PChar(FullPathOf(Context, ModelFile.Names[0])), Flags);
  if Result < 0 then
    ReportFailure(FullPathOf(Context, ModelFile.Names[0]) + ': opening it: ' + ErrorText(-Result));
end;

function RandomLength(Context: TStressContext; var Random: TStressRandom): QWord;
begin
  { Mostly small, sometimes up to the largest. }
  if RandomChance(Random, 70) then
    Result := RandomBelow(Random, Min(QWord(16384), Context.MaximumFileBytes) + 1)
  else
    Result := RandomBelow(Random, Context.MaximumFileBytes + 1);
end;

procedure CreateModelFile(Context: TStressContext; var Random: TStressRandom);
var
  Folder, Name, Path: string;
  FileId: QWord;
  Handle: Int64;
  ModelFile: TModelFile;
begin
  if Context.Model.FileCount >= Context.MaximumFiles then
    Exit;
  Folder := Context.Model.RandomFolder(Random);
  FileId := Context.Model.NewFileId;
  Name := NewFileName(Random, Folder, FileId, 'f');
  if not Context.Model.ReserveName(Name) then
    Exit;
  Path := FullPathOf(Context, Name);
  Handle := OpenFile(PChar(Path), OpenRead or OpenWrite or OpenCreate or OpenExclusive);
  if Handle < 0 then
  begin
    Context.Model.ReleaseName(Name);
    if Handle = -ErrorNoSpace then
    begin
      Context.CountNoSpace;
      if PathExists(PChar(Path)) then
        ReportFailure(Path + ': creating it ran out of space but left the name');
    end
    else
      ReportFailure(Path + ': creating it: ' + ErrorText(-Handle));
    Exit;
  end;
  Context.Count(OperationCreate);
  ModelFile := TModelFile.Create(FileId, Name);
  ModelFile.Busy := True;
  Context.Model.Lock;
  Context.Model.Files.Add(ModelFile);
  Context.Model.Unlock;
  WriteRange(Context, Handle, ModelFile, 0, RandomLength(Context, Random), ModelFile.NewGeneration, False);
  CloseFile(Handle);
  Context.Model.ReleaseFile(ModelFile);
end;

procedure WriteAtRandomOffset(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  Handle: Int64;
  Offset, Count: QWord;
begin
  BeforeChange(Context, ModelFile);
  Handle := OpenModelFile(Context, ModelFile, OpenRead or OpenWrite);
  if Handle < 0 then
    Exit;
  { Inside the file, or a little past its end (a gap of zeros). }
  Offset := RandomBelow(Random, Min(Context.MaximumFileBytes, ModelFile.Size + 65536) + 1);
  Count := RandomLength(Context, Random);
  if Offset + Count > Context.MaximumFileBytes then
    Count := Context.MaximumFileBytes - Min(Offset, Context.MaximumFileBytes);
  Context.Count(OperationWrite);
  WriteRange(Context, Handle, ModelFile, Offset, Count, ModelFile.NewGeneration, False);
  CloseFile(Handle);
end;

procedure AppendToFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  Handle: Int64;
  Count: QWord;
begin
  if ModelFile.Size >= Context.MaximumFileBytes then
    Exit;
  BeforeChange(Context, ModelFile);
  Handle := OpenModelFile(Context, ModelFile, OpenRead or OpenWrite or OpenAppend);
  if Handle < 0 then
    Exit;
  Count := Min(RandomLength(Context, Random), Context.MaximumFileBytes - ModelFile.Size);
  Context.Count(OperationAppend);
  WriteRange(Context, Handle, ModelFile, ModelFile.Size, Count, ModelFile.NewGeneration, True);
  CloseFile(Handle);
end;

procedure OverwriteFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  Handle: Int64;
begin
  BeforeChange(Context, ModelFile);
  Handle := OpenModelFile(Context, ModelFile, OpenRead or OpenWrite or OpenTruncate);
  if Handle < 0 then
    Exit;
  ModelFile.ApplyResize(0);
  Context.Count(OperationOverwrite);
  WriteRange(Context, Handle, ModelFile, 0, RandomLength(Context, Random), ModelFile.NewGeneration, False);
  CloseFile(Handle);
end;

procedure TruncateFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  Handle: Int64;
  NewSize: QWord;
  Error: LongInt;
  Information: TFileInformation;
begin
  BeforeChange(Context, ModelFile);
  Handle := OpenModelFile(Context, ModelFile, OpenRead or OpenWrite);
  if Handle < 0 then
    Exit;
  if RandomChance(Random, 50) or (ModelFile.Size = 0) then
    NewSize := Min(Context.MaximumFileBytes, ModelFile.Size + RandomBelow(Random, 128 * 1024))
  else
    NewSize := RandomBelow(Random, ModelFile.Size);
  Context.Count(OperationTruncate);
  Error := SetFileSize(Handle, NewSize);
  if Error = ErrorNone then
    ModelFile.ApplyResize(NewSize)
  else if Error = ErrorNoSpace then
  begin
    Context.CountNoSpace;
    { Either it did not grow, or it grew all the way (with zeros). }
    if GetHandleInformation(Handle, Information) = ErrorNone then
    begin
      if Information.SizeInBytes = NewSize then
        ModelFile.ApplyResize(NewSize)
      else if Information.SizeInBytes <> ModelFile.Size then
        ReportFailure(Format('%s: growing it to %d ran out of space and left it at %d (it was %d)',
          [FullPathOf(Context, ModelFile.Names[0]), NewSize, Information.SizeInBytes, ModelFile.Size]));
    end;
  end
  else
    ReportFailure(Format('%s: setting its size to %d: %s', [FullPathOf(Context, ModelFile.Names[0]), NewSize,
      ErrorText(Error)]));
  CloseFile(Handle);
end;

procedure WriteThroughMapping(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  Handle: Int64;
  Offset, Count, Generation: QWord;
  Mapping: Pointer;
  Error: LongInt;
begin
  if (InterlockedExchangeAdd(Context.MappedWritesWork, 0) = 0) or (ModelFile.Size < 16) then
    Exit;
  { Only over written data: writing back over a hole would need space
    that a mapping cannot report missing. }
  Offset := RandomBelow(Random, ModelFile.Size);
  Count := 1 + RandomBelow(Random, Min(QWord(65536), ModelFile.Size - Offset));
  if ModelFile.HasZerosIn(Offset, Count) then
    Exit;
  BeforeChange(Context, ModelFile);
  Handle := OpenModelFile(Context, ModelFile, OpenRead or OpenWrite);
  if Handle < 0 then
    Exit;
  try
    Error := MapFile(Handle, 0, 0, MapFileWritable, Mapping);
    if Error <> ErrorNone then
    begin
      if (Error = ErrorUnsupported) or (Error = ErrorNotImplemented) then
        InterlockedExchange(Context.MappedWritesWork, 0)
      else
        ReportFailure(FullPathOf(Context, ModelFile.Names[0]) + ': mapping it: ' + ErrorText(Error));
      Exit;
    end;
    Generation := ModelFile.NewGeneration;
    FillContent(PByte(Mapping) + Offset, ModelFile.Id, Generation, Offset, Count);
    ModelFile.ApplyWrite(Offset, Count, Generation);
    Context.Count(OperationMappedWrite);
    if RandomChance(Random, 50) then
    begin
      Error := SyncMemory(PByte(Mapping) + (Offset and not QWord(PageBytes - 1)),
        Count + (Offset and (PageBytes - 1)), SyncMemoryWait);
      if Error <> ErrorNone then
        ReportFailure(FullPathOf(Context, ModelFile.Names[0]) + ': syncing the mapping: ' + ErrorText(Error));
    end;
    ReleaseMemory(Mapping);
  finally
    CloseFile(Handle);
  end;
end;

function SyncFolder(Context: TStressContext; const Folder: string): LongInt;
var
  Handle: Int64;
begin
  if Folder = '' then
    Handle := OpenFile(PChar(Context.Target.RootPath), OpenRead)
  else
    Handle := OpenFile(PChar(FullPathOf(Context, Folder)), OpenRead);
  if Handle < 0 then
    Exit(-Handle);
  Result := SyncFile(Handle);
  CloseFile(Handle);
end;

procedure SyncModelFile(Context: TStressContext; ModelFile: TModelFile);
var
  Handle: Int64;
  Error, NameNumber: LongInt;
begin
  Handle := OpenModelFile(Context, ModelFile, OpenRead);
  if Handle < 0 then
    Exit;
  Error := SyncFile(Handle);
  CloseFile(Handle);
  if Error <> ErrorNone then
  begin
    ReportFailure(FullPathOf(Context, ModelFile.Names[0]) + ': fsync: ' + ErrorText(Error));
    Exit;
  end;
  for NameNumber := 0 to High(ModelFile.Names) do
  begin
    Error := SyncFolder(Context, ParentOf(ModelFile.Names[NameNumber]));
    if Error <> ErrorNone then
    begin
      ReportFailure(FullPathOf(Context, ParentOf(ModelFile.Names[NameNumber])) + ': fsync of the folder: ' +
        ErrorText(Error));
      Exit;
    end;
  end;
  Context.Count(OperationSync);
  if Context.SyncLog <> nil then
  begin
    Context.SyncLog.RecordSynced(ModelFile);
    ModelFile.Synced := True;
  end;
end;

procedure RemoveModelFile(Context: TStressContext; ModelFile: TModelFile);
var
  Error: LongInt;
begin
  BeforeChange(Context, ModelFile);
  while Length(ModelFile.Names) > 0 do
  begin
    Error := RemovePath(PChar(FullPathOf(Context, ModelFile.Names[High(ModelFile.Names)])));
    if Error <> ErrorNone then
    begin
      ReportFailure(FullPathOf(Context, ModelFile.Names[High(ModelFile.Names)]) + ': removing it: ' + ErrorText(Error));
      Context.Model.ReleaseFile(ModelFile);
      Exit;
    end;
    Context.Model.ReleaseName(ModelFile.Names[High(ModelFile.Names)]);
    SetLength(ModelFile.Names, Length(ModelFile.Names) - 1);
  end;
  Context.Count(OperationDelete);
  Context.Model.DropFile(ModelFile);
end;

end.
