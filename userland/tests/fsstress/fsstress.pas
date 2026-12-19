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
  fsstress - a file system stress test that proves what it wrote

  Worker threads and child processes run random operations from a seed
  on overlapping folders of a volume (create, write at random offsets,
  append, overwrite, truncate, rename, hard and symbolic links, unlink,
  mkdir, rmdir, writes through shared mappings, fsync), while the
  format's limits are pushed (no space, no inodes or entries, longest
  names and paths, the largest and sparse files, many handles, one file
  written and read by many threads). A file's bytes are a pure function
  of (file id, generation, offset), so everything is checked without a
  copy: live during the run, in full at the end, after unmounting and
  mounting again, and (fsstress verify) after a reboot or a crash.

  Run by scripts/test-fs-stress.py (make fs-stress-test), which labels
  a scratch disk per format and checks the images with the build
  machine's fsck afterwards. See FsStress.Options for the command line.
  Prints "FSSTRESS PASS LABEL ..." or "FSSTRESS FAIL LABEL: the first
  failure" per volume; the exit status is 1 if any failed.

  The units: Content (the bytes, random numbers), Model (what should be
  there), Journal (snapshots and the sync log on another volume),
  Volumes, Context, FileOperations and NameOperations (the workers'
  operations), Workload (the threads), Limits, SharedFile and Fill,
  Verifier, Report, Phases (a run), Children, Options.
}
program fsstress;

{$mode objfpc}{$H+}

uses
  Classes,
  SysUtils,
  FsStress.Options,
  FsStress.Phases,
  FsStress.Children,
  FsStress.Report;

{ Several volumes: one child each, at once unless --serial. }
function RunEach(const Options: TRunOptions): Boolean;
var
  Handles: array of Int64;
  Arguments: TStringList;
  Index, Passed, Status: LongInt;
  Command: string;
begin
  if Options.Command = CommandVerify then
    Command := 'verify'
  else
    Command := 'run';
  Handles := nil;
  SetLength(Handles, Options.Labels.Count);
  Arguments := TStringList.Create;
  Passed := 0;
  try
    for Index := 0 to Options.Labels.Count - 1 do
    begin
      Arguments.Clear;
      Arguments.Add(Command);
      Arguments.Add(Options.Labels[Index]);
      AppendCommonArguments(Options, Arguments);
      Handles[Index] := StartChild(Arguments);
      if Handles[Index] < 0 then
        WriteLn('FSSTRESS FAIL ', Options.Labels[Index], ': could not start: ', ErrorText(-Handles[Index]))
      else if Options.Serial then
      begin
        Status := WaitForChild(Handles[Index]);
        Handles[Index] := -1;
        if Status = 0 then
          Inc(Passed);
      end;
    end;
    for Index := 0 to Options.Labels.Count - 1 do
      if Handles[Index] >= 0 then
        if WaitForChild(Handles[Index]) = 0 then
          Inc(Passed);
  finally
    Arguments.Free;
  end;
  Result := Passed = Options.Labels.Count;
  WriteLn(Format('FSSTRESS SUMMARY: %d of %d volumes passed', [Passed, Options.Labels.Count]));
end;

var
  Options: TRunOptions;
  Passed: Boolean;
begin
  if not ParseOptions(Options) then
  begin
    PrintUsage;
    Halt(2);
  end;
  case Options.Command of
    CommandHelp:
      begin
        PrintUsage;
        Halt(0);
      end;
    CommandWorker:
      Passed := RunWorkerProcess(Options, Options.Labels[0]);
  else
    if Options.Labels.Count > 1 then
      Passed := RunEach(Options)
    else if Options.Command = CommandVerify then
      Passed := VerifyVolume(Options, Options.Labels[0])
    else
      Passed := RunVolume(Options, Options.Labels[0]);
  end;
  Options.Labels.Free;
  if Passed then
    Halt(0)
  else
    Halt(1);
end.
