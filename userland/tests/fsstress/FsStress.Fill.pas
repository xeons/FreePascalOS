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
  Filling the volume while the workers go on: files of 16 MiB in the
  limits folder until a write runs out of space (which must fail
  cleanly: each byte of that write old or new, nothing else touched;
  the workers run into it too), then every file of the model is checked
  with the volume full, the fill files are removed and the run goes on
  in the space they gave back.
}
unit FsStress.Fill;

{$mode objfpc}{$H+}

interface

uses
  FsStress.Context;

procedure FillVolume(Context: TStressContext; LargestFileId: QWord);
{ Checks every file of the model, waiting for each while a worker has
  it. }
procedure VerifyEveryFile(Context: TStressContext);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  FsStress.Model,
  FsStress.Report,
  FsStress.Verifier,
  FsStress.Volumes,
  FsStress.FileOperations,
  FsStress.Limits;

const
  FillFileBytes = 16 * 1024 * 1024;
  { A file can run out before the volume does (NTFS: a run list that
    outgrows its record): another file is started then, this many times. }
  MaximumShortFiles = 32;

procedure VerifyEveryFile(Context: TStressContext);
var
  Ids: TQWordArray;
  Index: LongInt;
  ModelFile: TModelFile;
begin
  Ids := Context.Model.FileIds;
  for Index := 0 to High(Ids) do
  begin
    ModelFile := Context.Model.AcquireFileById(Ids[Index]);
    if ModelFile = nil then
      Continue;
    VerifyFile(Context.Target, ModelFile);
    Context.Model.ReleaseFile(ModelFile);
  end;
end;

procedure FillVolume(Context: TStressContext; LargestFileId: QWord);
var
  FillIds: array of QWord;
  ModelFile: TModelFile;
  Filled, Limit: QWord;
  Number, Index, ShortFiles: LongInt;
  Full: Boolean;
begin
  ShortFiles := 0;
  FillIds := nil;
  Filled := 0;
  Full := False;
  Number := 0;
  { Never more than the volume holds twice over (a volume that never
    says "no space" fails below). }
  Limit := Context.Target.TotalBytes * 2;
  while (Filled < Limit) and not Full and (FailureCount = 0) do
  begin
    ModelFile := TModelFile(MakeFixedFile(Context, Format('%s/fill-%d.bin', [LimitsFolder, Number]),
      FillFileBytes));
    Inc(Number);
    if ModelFile = nil then
    begin
      { Not even a name left. }
      Full := True;
      Break;
    end;
    SetLength(FillIds, Length(FillIds) + 1);
    FillIds[High(FillIds)] := ModelFile.Id;
    Inc(Filled, ModelFile.Size);
    if ModelFile.Size < FillFileBytes then
    begin
      Inc(ShortFiles);
      Full := (FreeBytesOf(Context.Target) < FillFileBytes) or (ShortFiles >= MaximumShortFiles);
    end;
  end;
  if not Full and (FailureCount = 0) then
    ReportFailure(Format('filling: %d bytes written and the volume never ran out of space', [Filled]));
  Note(Format('filled: %d bytes in %d files (%d cut short), then no space (%d bytes free said)', [Filled,
    Length(FillIds), ShortFiles, FreeBytesOf(Context.Target)]));
  { Nothing written before was hurt. }
  VerifyEveryFile(Context);
  Note('verified with the volume full');
  for Index := 0 to High(FillIds) do
    RemoveFixedFile(Context, FillIds[Index]);
  if LargestFileId <> 0 then
    RemoveFixedFile(Context, LargestFileId);
  Note(Format('fill files removed (%d bytes free said)', [FreeBytesOf(Context.Target)]));
end;

end.
