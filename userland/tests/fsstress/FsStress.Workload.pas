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
  The worker threads: each draws operations from its own generator
  (seeded from the run's seed and its number) until the context says
  stop, on the process's shared files and folders. One in about twenty
  operations verifies a random file against the model while the others
  go on (the live check). In crash runs the mix leans to fsync.
}
unit FsStress.Workload;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  FsStress.Content,
  FsStress.Context;

type
  TWorkerThread = class(TThread)
  private
    FContext: TStressContext;
    FRandom: TStressRandom;
    FNumber: LongInt;
    procedure RunOperation(Kind: TOperationKind);
  protected
    procedure Execute; override;
  public
    constructor Create(Context: TStressContext; Number: LongInt);
  end;

{ Starts Count workers; they run until Context.Stop. }
function StartWorkers(Context: TStressContext; Count: LongInt): TList;
procedure StopWorkers(Context: TStressContext; Workers: TList);
{ Makes the fixed folders d0..d3 under the test root (shared by every
  process). }
function MakeFixedFolders(Context: TStressContext): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  FsStress.Model,
  FsStress.Report,
  FsStress.Verifier,
  FsStress.FileOperations,
  FsStress.NameOperations;

const
  FixedFolderCount = 4;
  { How often each operation is drawn (out of their sum). }
  OperationWeights: array[TOperationKind] of LongInt = (
    12, { create }
    18, { write }
    8,  { append }
    4,  { overwrite }
    6,  { truncate }
    4,  { mapped write }
    4,  { fsync }
    5,  { verify }
    8,  { rename }
    3,  { hard link }
    3,  { unlink one name }
    3,  { symbolic link }
    2,  { remove a link }
    2,  { mkdir }
    2,  { rmdir }
    6); { delete }

function MakeFixedFolders(Context: TStressContext): Boolean;
var
  Index, Error: LongInt;
  Name: string;
begin
  Result := True;
  for Index := 0 to FixedFolderCount - 1 do
  begin
    Name := 'd' + IntToStr(Index);
    Error := CreateDirectory(PChar(FullPathOf(Context, Name)));
    if (Error <> ErrorNone) and (Error <> ErrorExists) then
    begin
      ReportFailure(FullPathOf(Context, Name) + ': making it: ' + ErrorText(Error));
      Result := False;
    end;
    Context.Model.AddFolder(Name, False);
    { Its name in the test root. }
    Context.Model.ReserveName(Name);
  end;
end;

constructor TWorkerThread.Create(Context: TStressContext; Number: LongInt);
begin
  FContext := Context;
  FNumber := Number;
  SeedRandom(FRandom, MixNumbers(Context.Seed, QWord(Context.Model.ProcessIndex) * 1000 + QWord(Number)));
  inherited Create(False);
end;

function DrawOperation(var Random: TStressRandom; CrashRun: Boolean): TOperationKind;
var
  Total, Pick: LongInt;
  Kind: TOperationKind;
begin
  Total := 0;
  for Kind := Low(TOperationKind) to High(TOperationKind) do
    Inc(Total, OperationWeights[Kind]);
  if CrashRun and RandomChance(Random, 25) then
    Exit(OperationSync);
  Pick := LongInt(RandomBelow(Random, Total));
  for Kind := Low(TOperationKind) to High(TOperationKind) do
  begin
    if Pick < OperationWeights[Kind] then
      Exit(Kind);
    Dec(Pick, OperationWeights[Kind]);
  end;
  Result := OperationVerify;
end;

procedure TWorkerThread.RunOperation(Kind: TOperationKind);
var
  ModelFile: TModelFile;
begin
  case Kind of
    OperationCreate: CreateModelFile(FContext, FRandom);
    OperationSymbolicLink: MakeSymbolicLink(FContext, FRandom);
    OperationRemoveLink: RemoveSymbolicLink(FContext, FRandom);
    OperationMakeFolder: MakeFolder(FContext, FRandom);
    OperationRemoveFolder: RemoveFolder(FContext, FRandom);
  else
    begin
      ModelFile := FContext.Model.AcquireRandomFile(FRandom);
      if ModelFile = nil then
      begin
        CreateModelFile(FContext, FRandom);
        Exit;
      end;
      case Kind of
        OperationWrite: WriteAtRandomOffset(FContext, FRandom, ModelFile);
        OperationAppend: AppendToFile(FContext, FRandom, ModelFile);
        OperationOverwrite: OverwriteFile(FContext, FRandom, ModelFile);
        OperationTruncate: TruncateFile(FContext, FRandom, ModelFile);
        OperationMappedWrite: WriteThroughMapping(FContext, FRandom, ModelFile);
        OperationSync: SyncModelFile(FContext, ModelFile);
        OperationVerify:
          begin
            VerifyFile(FContext.Target, ModelFile);
            FContext.Count(OperationVerify);
          end;
        OperationRename: RenameModelFile(FContext, FRandom, ModelFile);
        OperationHardLink: AddHardLink(FContext, FRandom, ModelFile);
        OperationUnlinkName: RemoveOneName(FContext, FRandom, ModelFile);
        OperationDelete:
          begin
            { Removing frees the file (it is not released). }
            RemoveModelFile(FContext, ModelFile);
            Exit;
          end;
      end;
      FContext.Model.ReleaseFile(ModelFile);
    end;
  end;
end;

procedure TWorkerThread.Execute;
begin
  try
    while not FContext.ShouldStop do
      RunOperation(DrawOperation(FRandom, FContext.SyncLog <> nil));
  except
    on Error: Exception do
      ReportFailure(Format('worker %d: %s: %s', [FNumber, Error.ClassName, Error.Message]));
  end;
end;

function StartWorkers(Context: TStressContext; Count: LongInt): TList;
var
  Index: LongInt;
begin
  Result := TList.Create;
  for Index := 1 to Count do
    Result.Add(TWorkerThread.Create(Context, Index));
end;

procedure StopWorkers(Context: TStressContext; Workers: TList);
var
  Index: LongInt;
begin
  Context.Stop;
  for Index := 0 to Workers.Count - 1 do
  begin
    TWorkerThread(Workers[Index]).WaitFor;
    TWorkerThread(Workers[Index]).Free;
  end;
  Workers.Free;
end;

end.
