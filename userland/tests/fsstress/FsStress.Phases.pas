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
  A run on one volume, phase by phase:

  1. the test root (LABEL's volume, /fss) made afresh, the shared
     folders d0..d3 and the limits folder;
  2. the child processes started (fsstress worker), then this process's
     worker threads; a quarter of the way in, the limits run beside them
     (FsStress.Limits, the shared file, filling the volume);
  3. the workers stopped, the children waited for; every file of every
     process checked, and the listing of every folder (the full check);
  4. the snapshots saved to the results folder, the volume unmounted and
     mounted again, everything checked again.

  verify checks the snapshots a run left (after a reboot) or, for a
  crash run, the files whose fsync the sync log recorded.
}
unit FsStress.Phases;

{$mode objfpc}{$H+}

interface

uses
  FsStress.Options;

{ One volume; True when it passed. }
function RunVolume(const Options: TRunOptions; const Name: string): Boolean;
function RunWorkerProcess(const Options: TRunOptions; const Name: string): Boolean;
function VerifyVolume(const Options: TRunOptions; const Name: string): Boolean;

implementation

uses
  Classes,
  SysUtils,
  Math,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Mounts,
  Sys.Processes,
  Sys.Time,
  FsStress.Content,
  FsStress.Model,
  FsStress.Volumes,
  FsStress.Context,
  FsStress.Journal,
  FsStress.Report,
  FsStress.Verifier,
  FsStress.Workload,
  FsStress.FileOperations,
  FsStress.Limits,
  FsStress.SharedFile,
  FsStress.Fill,
  FsStress.Children;

const
  MemoryVolumeMib = 192;

function ResultsFolderOf(const Options: TRunOptions; const Name: string): string;
begin
  if Options.ResultsFolder = '' then
    Result := ''
  else
    Result := Options.ResultsFolder + '/' + Name;
end;

procedure RemoveTree(const Path: string);
var
  Names: TStringList;
  Index: LongInt;
begin
  Names := TStringList.Create;
  try
    ListTree(Path, '', Names);
    { Deepest first: a folder's names come after it. }
    for Index := Names.Count - 1 downto 0 do
      RemovePath(PChar(Path + '/' + Names[Index]));
    RemovePath(PChar(Path));
  finally
    Names.Free;
  end;
end;

function PrepareResults(const Folder: string): Boolean;
var
  Names: TStringList;
  Index, Error: LongInt;
begin
  Result := True;
  if Folder = '' then
    Exit;
  Error := CreateDirectory(PChar(ExtractFileDir(Folder)));
  if (Error = ErrorNone) or (Error = ErrorExists) then
    Error := CreateDirectory(PChar(Folder));
  if (Error <> ErrorNone) and (Error <> ErrorExists) then
  begin
    ReportFailure('the results folder ' + Folder + ': ' + ErrorText(Error));
    Exit(False);
  end;
  Names := TStringList.Create;
  try
    ListTree(Folder, '', Names);
    for Index := 0 to Names.Count - 1 do
      RemovePath(PChar(Folder + '/' + Names[Index]));
  finally
    Names.Free;
  end;
end;

function OpenTarget(const Options: TRunOptions; const Name: string; out Target: TStressTarget): Boolean;
begin
  if Name = 'tmpfs' then
  begin
    if Options.MemoryPath <> '' then
    begin
      { A worker of a run: the volume is mounted already. }
      DescribeMemoryTarget(Options.MemoryPath, MemoryVolumeMib, Target);
      Exit(True);
    end;
    Result := MakeMemoryTarget(Format('/tmp/fsstress-memory-%d', [CurrentProcessId]), MemoryVolumeMib, Target);
    Exit;
  end;
  Result := FindTarget(Name, Target);
  if not Result then
    ReportFailure('no volume is labelled ' + Name);
end;

procedure SleepUntil(Deadline: QWord);
begin
  while UptimeMilliseconds < Deadline do
    SleepMilliseconds(Min(QWord(200), Deadline - UptimeMilliseconds));
end;

procedure RunLimits(Context: TStressContext; Seconds: QWord);
var
  Random: TStressRandom;
  LargestFile: QWord;
begin
  SeedRandom(Random, MixNumbers(Context.Seed, 777));
  Note('limits: start');
  TestLongestNames(Context);
  TestDeepestPath(Context);
  TestManyNames(Context);
  TestFixedRootFolder(Context);
  TestManyHandles(Context, Random);
  TestSparseFile(Context);
  LargestFile := TestLargestFile(Context);
  RunSharedFile(Context, 3, 3, Min(QWord(10000), Seconds * 1000 div 6));
  FillVolume(Context, LargestFile);
  Note('limits: done');
end;

function StartWorkerProcesses(const Options: TRunOptions; const Name: string; constref Target: TStressTarget): TList;
var
  Arguments: TStringList;
  Index: LongInt;
  Handle: Int64;
begin
  Result := TList.Create;
  Arguments := TStringList.Create;
  try
    for Index := 1 to Options.Processes do
    begin
      Arguments.Clear;
      Arguments.Add('worker');
      Arguments.Add(Name);
      AppendCommonArguments(Options, Arguments);
      Arguments.Add('--index');
      Arguments.Add(IntToStr(Index));
      if Target.IsMemory then
      begin
        Arguments.Add('--memory');
        Arguments.Add(Target.MountPath);
      end;
      Handle := StartChild(Arguments);
      if Handle < 0 then
        ReportFailure('starting worker process ' + IntToStr(Index) + ': ' + ErrorText(-Handle))
      else
        Result.Add(Pointer(PtrInt(Handle)));
    end;
  finally
    Arguments.Free;
  end;
end;

procedure WaitForWorkerProcesses(Processes: TList);
var
  Index, Status: LongInt;
begin
  for Index := 0 to Processes.Count - 1 do
  begin
    Status := WaitForChild(Int64(PtrInt(Processes[Index])));
    if Status <> 0 then
      ReportFailure(Format('worker process %d ended with %d', [Index + 1, Status]));
  end;
  Processes.Free;
end;

{ The models of every process: this one's and the children's
  snapshots. }
function LoadModels(const Folder: string; Own: TStressModel): TList;
var
  Names: TStringList;
  Index: LongInt;
  Model: TStressModel;
begin
  Result := TList.Create;
  if Own <> nil then
    Result.Add(Own);
  if Folder = '' then
    Exit;
  Names := TStringList.Create;
  try
    ListTree(Folder, '', Names);
    Names.Sort;
    for Index := 0 to Names.Count - 1 do
    begin
      if (Copy(Names[Index], 1, 6) <> 'model-') or (ExtractFileExt(Names[Index]) <> '.txt') then
        Continue;
      if (Own <> nil) and (Names[Index] = 'model-0.txt') then
        Continue;
      Model := LoadSnapshot(Folder + '/' + Names[Index]);
      if Model <> nil then
        Result.Add(Model);
    end;
  finally
    Names.Free;
  end;
end;

procedure FreeModels(Models: TList; Own: TStressModel);
var
  Index: LongInt;
begin
  for Index := 0 to Models.Count - 1 do
    if TStressModel(Models[Index]) <> Own then
      TStressModel(Models[Index]).Free;
  Models.Free;
end;

procedure VerifyEverything(constref Target: TStressTarget; Models: TList; const Phase: string);
var
  Index, Files, Before: LongInt;
begin
  Before := FailureCount;
  Files := 0;
  for Index := 0 to Models.Count - 1 do
  begin
    VerifyModel(Target, TStressModel(Models[Index]));
    Inc(Files, TStressModel(Models[Index]).Files.Count);
  end;
  VerifyListing(Target, Models);
  if FailureCount = Before then
    Note(Format('%s: %d files of %d processes verified, listings match', [Phase, Files, Models.Count]))
  else
    Note(Phase + ': FAILED');
end;

function Prepare(const Options: TRunOptions; const Name: string; out Target: TStressTarget;
  out Context: TStressContext; ProcessIndex: LongInt): Boolean;
var
  Model: TStressModel;
begin
  Context := nil;
  if not OpenTarget(Options, Name, Target) then
    Exit(False);
  Model := TStressModel.Create(ProcessIndex);
  Context := TStressContext.Create(Target, Model, Options.Seed, Options.Processes + 1);
  Result := True;
end;

procedure FreeContext(Context: TStressContext);
begin
  if Context = nil then
    Exit;
  Context.SyncLog.Free;
  Context.Model.Free;
  Context.Free;
end;

function RunVolume(const Options: TRunOptions; const Name: string): Boolean;
var
  Target: TStressTarget;
  Context: TStressContext;
  Workers, Processes, Models: TList;
  Start: QWord;
  Results: string;
  Error: LongInt;
begin
  SetReportName(Name);
  Result := False;
  if not Prepare(Options, Name, Target, Context, 0) then
    Exit(PrintVerdict('no volume'));
  try
    Note(Format('%s on %s (%s, %d MiB): seed %d, %d s, %d threads, %d processes', [Target.RootPath,
      Target.DeviceName, Target.FileSystemType, Target.TotalBytes shr 20, Options.Seed, Options.Seconds,
      Options.Threads, Options.Processes]));
    Results := ResultsFolderOf(Options, Name);
    if not PrepareResults(Results) then
      Exit(PrintVerdict('no results folder'));
    if PathExists(PChar(Target.RootPath)) then
      RemoveTree(Target.RootPath);
    Error := CreateDirectory(PChar(Target.RootPath));
    if Error <> ErrorNone then
    begin
      ReportFailure(Target.RootPath + ': making it: ' + ErrorText(Error));
      Exit(PrintVerdict('no test root'));
    end;
    MakeFixedFolders(Context);
    Context.Model.ReserveName(LimitsFolder);
    CreateDirectory(PChar(FullPathOf(Context, LimitsFolder)));
    Context.Model.AddFolder(LimitsFolder, False);

    if Options.CrashRun then
    begin
      Context.SyncLog := TSyncLog.Create(Results + '/synced-0.log');
      Workers := StartWorkers(Context, Options.Threads);
      Note('crash workload running');
      SleepUntil(UptimeMilliseconds + Options.Seconds * 1000);
      StopWorkers(Context, Workers);
      Note(Context.OperationSummary);
      Exit(PrintVerdict('crash run not crashed'));
    end;

    Processes := StartWorkerProcesses(Options, Name, Target);
    Workers := StartWorkers(Context, Options.Threads);
    Start := UptimeMilliseconds;
    if Options.WithLimits then
    begin
      SleepUntil(Start + Options.Seconds * 250);
      RunLimits(Context, Options.Seconds);
    end;
    SleepUntil(Start + Options.Seconds * 1000);
    StopWorkers(Context, Workers);
    Note('workers stopped: ' + Context.OperationSummary);
    WaitForWorkerProcesses(Processes);

    Models := LoadModels(Results, Context.Model);
    try
      VerifyEverything(Target, Models, 'full check');
    finally
      FreeModels(Models, Context.Model);
    end;
    if Results <> '' then
      SaveSnapshot(Context.Model, Results + '/model-0.txt');

    if Target.IsMemory then
    begin
      Error := UnmountVolume(Target.MountPath, False);
      if Error <> ErrorNone then
        ReportFailure('unmounting the memory volume: ' + ErrorText(Error));
    end
    else
    begin
      Error := RemountTarget(Target);
      if Error <> ErrorNone then
        ReportFailure('unmounting and mounting again: ' + ErrorText(Error))
      else
      begin
        Context.Target := Target;
        Models := LoadModels(Results, Context.Model);
        try
          VerifyEverything(Target, Models, 'after remount');
        finally
          FreeModels(Models, Context.Model);
        end;
      end;
    end;
    Result := PrintVerdict(Format('%s, seed %d', [Target.FileSystemType, Options.Seed]));
  finally
    FreeContext(Context);
  end;
end;

function RunWorkerProcess(const Options: TRunOptions; const Name: string): Boolean;
var
  Target: TStressTarget;
  Context: TStressContext;
  Workers: TList;
begin
  SetReportName(Name + '/' + IntToStr(Options.WorkerIndex));
  if not Prepare(Options, Name, Target, Context, Options.WorkerIndex) then
    Exit(PrintVerdict('no volume'));
  try
    MakeFixedFolders(Context);
    Workers := StartWorkers(Context, Max(1, Options.Threads div 2));
    SleepUntil(UptimeMilliseconds + Options.Seconds * 1000);
    StopWorkers(Context, Workers);
    Note('workers stopped: ' + Context.OperationSummary);
    VerifyModel(Target, Context.Model);
    if Options.ResultsFolder <> '' then
      SaveSnapshot(Context.Model, Format('%s/model-%d.txt', [ResultsFolderOf(Options, Name), Options.WorkerIndex]));
    Result := PrintVerdict('worker process');
  finally
    FreeContext(Context);
  end;
end;

function VerifyCrash(constref Target: TStressTarget; const Folder: string): Boolean;
var
  Names: TStringList;
  Index, FileNumber, Files: LongInt;
  Model: TStressModel;
begin
  Files := 0;
  Names := TStringList.Create;
  try
    ListTree(Folder, '', Names);
    for Index := 0 to Names.Count - 1 do
    begin
      if Copy(Names[Index], 1, 7) <> 'synced-' then
        Continue;
      Model := LoadSyncedFiles(Folder + '/' + Names[Index]);
      try
        for FileNumber := 0 to Model.Files.Count - 1 do
          VerifyFile(Target, TModelFile(Model.Files[FileNumber]));
        Inc(Files, Model.Files.Count);
      finally
        Model.Free;
      end;
    end;
  finally
    Names.Free;
  end;
  if Files = 0 then
    ReportFailure('the sync log has no file synced and left alone before the crash');
  Note(Format('after the crash: %d files synced before it checked', [Files]));
  Result := FailureCount = 0;
end;

function VerifyVolume(const Options: TRunOptions; const Name: string): Boolean;
var
  Target: TStressTarget;
  Models: TList;
begin
  SetReportName(Name);
  if not FindTarget(Name, Target) then
  begin
    ReportFailure('no volume is labelled ' + Name);
    Exit(PrintVerdict('verify'));
  end;
  if Options.CrashRun then
    VerifyCrash(Target, ResultsFolderOf(Options, Name))
  else
  begin
    Models := LoadModels(ResultsFolderOf(Options, Name), nil);
    try
      if Models.Count = 0 then
        ReportFailure('no snapshots in ' + ResultsFolderOf(Options, Name));
      VerifyEverything(Target, Models, 'after reboot');
    finally
      FreeModels(Models, nil);
    end;
  end;
  Result := PrintVerdict(Target.FileSystemType + ', verify');
end;

end.
