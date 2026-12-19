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
  What fsstress keeps on another volume (the results folder), so that
  a later run verifies after a remount, a reboot or a crash:

  - a snapshot of each process's model at the end of a run
    (model-<process>.txt): folders, files with their names, sizes and
    generation ranges, links;
  - in crash runs, a log of what fsync acknowledged (synced-<process>.log):
    a "sync" line with a file's whole state once its fsync and its
    folder's returned, a "dirty" line (on the disk before the change
    starts) when a synced file is about to change, "gone" when it is
    removed. Every line ends with a checksum, so the line a crash tore
    is ignored.

  Names are written with bytes outside '!'..'~', '%' and '"' as %XX.
}
unit FsStress.Journal;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  FsStress.Model;

procedure SaveSnapshot(Model: TStressModel; const FileName: string);
{ Reads a snapshot into a new model; nil (and a failure) if it cannot. }
function LoadSnapshot(const FileName: string): TStressModel;

type
  TSyncLog = class
  private
    FHandle: Int64;
    FLock: TRTLCriticalSection;
    procedure AppendLine(const Text: string);
  public
    constructor Create(const FileName: string);
    destructor Destroy; override;
    { The file's state, after its fsync and its folder's returned. }
    procedure RecordSynced(ModelFile: TModelFile);
    { Before a synced file changes; on the disk when this returns. }
    procedure RecordDirty(ModelFile: TModelFile);
    procedure RecordGone(ModelFile: TModelFile);
  end;

{ The files whose last record in the log is "sync", as a model (their
  last synced state). }
function LoadSyncedFiles(const FileName: string): TStressModel;

function EncodeName(const Name: string): string;
function DecodeName(const Text: string): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  FsStress.Content,
  FsStress.Report;

function EncodeName(const Name: string): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 1 to Length(Name) do
    if (Name[Index] > ' ') and (Name[Index] <= '~') and (Name[Index] <> '%') and (Name[Index] <> '"') then
      Result := Result + Name[Index]
    else
      Result := Result + '%' + IntToHex(Ord(Name[Index]), 2);
  if Result = '' then
    Result := '%';
end;

function DecodeName(const Text: string): string;
var
  Index: LongInt;
begin
  Result := '';
  if Text = '%' then
    Exit;
  Index := 1;
  while Index <= Length(Text) do
  begin
    if (Text[Index] = '%') and (Index + 2 <= Length(Text)) then
    begin
      Result := Result + Chr(StrToInt('$' + Copy(Text, Index + 1, 2)));
      Inc(Index, 3);
    end
    else
    begin
      Result := Result + Text[Index];
      Inc(Index);
    end;
  end;
end;

{ "id size last-generation fixed count names... segments s e g ..." }
function DescribeFile(ModelFile: TModelFile): string;
var
  Index: LongInt;
begin
  Result := Format('%d %d %d %d %d', [ModelFile.Id, ModelFile.Size, ModelFile.LastGeneration,
    Ord(ModelFile.Fixed), Length(ModelFile.Names)]);
  for Index := 0 to High(ModelFile.Names) do
    Result := Result + ' ' + EncodeName(ModelFile.Names[Index]);
  Result := Result + ' ' + IntToStr(Length(ModelFile.Segments));
  for Index := 0 to High(ModelFile.Segments) do
    Result := Result + Format(' %d %d %d', [ModelFile.Segments[Index].Start, ModelFile.Segments[Index].Stop,
      ModelFile.Segments[Index].Generation]);
end;

{ The reverse of DescribeFile, from Words[First]; nil if malformed. }
function ParseFile(Words: TStringList; First: LongInt): TModelFile;
var
  NameCount, SegmentCount, Index, Position: LongInt;
begin
  Result := nil;
  try
    NameCount := StrToInt(Words[First + 4]);
    Result := TModelFile.Create(StrToQWord(Words[First]), DecodeName(Words[First + 5]));
    Result.Size := StrToQWord(Words[First + 1]);
    Result.LastGeneration := StrToQWord(Words[First + 2]);
    Result.Fixed := Words[First + 3] = '1';
    SetLength(Result.Names, NameCount);
    for Index := 0 to NameCount - 1 do
      Result.Names[Index] := DecodeName(Words[First + 5 + Index]);
    Position := First + 5 + NameCount;
    SegmentCount := StrToInt(Words[Position]);
    SetLength(Result.Segments, SegmentCount);
    for Index := 0 to SegmentCount - 1 do
    begin
      Result.Segments[Index].Start := StrToQWord(Words[Position + 1 + Index * 3]);
      Result.Segments[Index].Stop := StrToQWord(Words[Position + 2 + Index * 3]);
      Result.Segments[Index].Generation := StrToQWord(Words[Position + 3 + Index * 3]);
    end;
  except
    on EConvertError do
      FreeAndNil(Result);
    on EStringListError do
      FreeAndNil(Result);
  end;
end;

procedure SplitWords(const Line: string; Words: TStringList);
begin
  Words.Clear;
  Words.Delimiter := ' ';
  Words.StrictDelimiter := True;
  Words.DelimitedText := Line;
end;

function WriteTextDurably(const FileName: string; const Text: string): LongInt;
var
  Handle: Int64;
begin
  Handle := OpenFile(PChar(FileName + '.new'), OpenWrite or OpenCreate or OpenTruncate);
  if Handle < 0 then
    Exit(-Handle);
  Result := ErrorNone;
  if Length(Text) > 0 then
    Result := WriteAll(Handle, @Text[1], Length(Text));
  if Result = ErrorNone then
    Result := SyncFile(Handle);
  CloseFile(Handle);
  if Result = ErrorNone then
    Result := RenamePath(PChar(FileName + '.new'), PChar(FileName));
  if Result = ErrorNone then
  begin
    Handle := OpenFile(PChar(ExtractFileDir(FileName)), OpenRead);
    if Handle >= 0 then
    begin
      SyncFile(Handle);
      CloseFile(Handle);
    end;
  end;
end;

procedure SaveSnapshot(Model: TStressModel; const FileName: string);
var
  Text: TStringList;
  Index: LongInt;
  Error: LongInt;
begin
  Text := TStringList.Create;
  try
    Text.Add('fsstress-snapshot 1 ' + IntToStr(Model.ProcessIndex));
    for Index := 0 to Model.Folders.Count - 1 do
      if Model.Folders[Index] <> '' then
        Text.Add('folder ' + EncodeName(Model.Folders[Index]) + ' ' +
          IntToStr(Ord(TModelFolder(Model.Folders.Objects[Index]).Dynamic)));
    for Index := 0 to Model.Files.Count - 1 do
      Text.Add('file ' + DescribeFile(TModelFile(Model.Files[Index])));
    for Index := 0 to Model.Links.Count - 1 do
      Text.Add('link ' + EncodeName(TModelLink(Model.Links[Index]).Name) + ' ' +
        EncodeName(TModelLink(Model.Links[Index]).Target));
    Text.Add('end');
    Error := WriteTextDurably(FileName, Text.Text);
    if Error <> ErrorNone then
      ReportFailure('writing the snapshot ' + FileName + ': ' + ErrorText(Error));
  finally
    Text.Free;
  end;
end;

function LoadSnapshot(const FileName: string): TStressModel;
var
  Lines, Words: TStringList;
  Index: LongInt;
  ModelFile: TModelFile;
  Complete: Boolean;
begin
  Result := nil;
  if not FileExists(FileName) then
  begin
    ReportFailure('no snapshot ' + FileName);
    Exit;
  end;
  Lines := TStringList.Create;
  Words := TStringList.Create;
  try
    Lines.LoadFromFile(FileName);
    if (Lines.Count = 0) or (Copy(Lines[0], 1, 19) <> 'fsstress-snapshot 1') then
    begin
      ReportFailure('the snapshot ' + FileName + ' is not one');
      Exit;
    end;
    SplitWords(Lines[0], Words);
    Result := TStressModel.Create(StrToInt(Words[2]));
    Complete := False;
    for Index := 1 to Lines.Count - 1 do
    begin
      SplitWords(Lines[Index], Words);
      if Words.Count = 0 then
        Continue;
      if Words[0] = 'folder' then
        Result.AddFolder(DecodeName(Words[1]), Words[2] = '1')
      else if Words[0] = 'file' then
      begin
        ModelFile := ParseFile(Words, 1);
        if ModelFile = nil then
          ReportFailure('the snapshot ' + FileName + ' has a bad line ' + IntToStr(Index + 1))
        else
          Result.Files.Add(ModelFile);
      end
      else if Words[0] = 'link' then
        Result.AddLink(DecodeName(Words[1]), DecodeName(Words[2]))
      else if Words[0] = 'end' then
        Complete := True;
    end;
    if not Complete then
      ReportFailure('the snapshot ' + FileName + ' ends early');
  finally
    Lines.Free;
    Words.Free;
  end;
end;

function LineChecksum(const Text: string): string;
var
  Index: LongInt;
  Hash: QWord;
begin
  Hash := Length(Text);
  for Index := 1 to Length(Text) do
    Hash := MixNumbers(Hash, Ord(Text[Index]));
  Result := IntToHex(Hash, 16);
end;

constructor TSyncLog.Create(const FileName: string);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FHandle := OpenFile(PChar(FileName), OpenWrite or OpenCreate or OpenTruncate);
  if FHandle < 0 then
    ReportFailure('creating the sync log ' + FileName + ': ' + ErrorText(-FHandle));
end;

destructor TSyncLog.Destroy;
begin
  if FHandle >= 0 then
    CloseFile(FHandle);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TSyncLog.AppendLine(const Text: string);
var
  Line: string;
  Error: LongInt;
begin
  if FHandle < 0 then
    Exit;
  Line := Text + ' #' + LineChecksum(Text) + #10;
  EnterCriticalSection(FLock);
  try
    Error := WriteAll(FHandle, @Line[1], Length(Line));
    if Error = ErrorNone then
      Error := SyncFile(FHandle);
    if Error <> ErrorNone then
      ReportFailure('writing the sync log: ' + ErrorText(Error));
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TSyncLog.RecordSynced(ModelFile: TModelFile);
begin
  AppendLine('sync ' + DescribeFile(ModelFile));
end;

procedure TSyncLog.RecordDirty(ModelFile: TModelFile);
begin
  AppendLine('dirty ' + IntToStr(ModelFile.Id));
end;

procedure TSyncLog.RecordGone(ModelFile: TModelFile);
begin
  AppendLine('gone ' + IntToStr(ModelFile.Id));
end;

function LoadSyncedFiles(const FileName: string): TStressModel;
var
  Lines, Words: TStringList;
  Index, Mark, Position: LongInt;
  Text: string;
  Latest: TStringList;
  ModelFile: TModelFile;
begin
  Result := TStressModel.Create(0);
  if not FileExists(FileName) then
    Exit;
  Lines := TStringList.Create;
  Words := TStringList.Create;
  { File id -> its last "sync" line, or nothing once dirty or gone. }
  Latest := TStringList.Create;
  Latest.Sorted := True;
  try
    Lines.LoadFromFile(FileName);
    for Index := 0 to Lines.Count - 1 do
    begin
      Mark := Pos(' #', Lines[Index]);
      if Mark = 0 then
        Continue;
      Text := Copy(Lines[Index], 1, Mark - 1);
      if Copy(Lines[Index], Mark + 2, MaxInt) <> LineChecksum(Text) then
        Continue;
      SplitWords(Text, Words);
      if Words.Count < 2 then
        Continue;
      Position := Latest.IndexOfName(Words[1]);
      if Position >= 0 then
        Latest.Delete(Position);
      if Words[0] = 'sync' then
        Latest.Add(Words[1] + '=' + Text);
    end;
    for Index := 0 to Latest.Count - 1 do
    begin
      SplitWords(Latest.ValueFromIndex[Index], Words);
      ModelFile := ParseFile(Words, 1);
      if ModelFile <> nil then
        Result.Files.Add(ModelFile);
    end;
  finally
    Lines.Free;
    Words.Free;
    Latest.Free;
  end;
end;

end.
