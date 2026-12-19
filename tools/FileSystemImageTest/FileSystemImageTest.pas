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
  FileSystemImageTest: the kernel's file system drivers against damaged
  disks, on the host.

  A USB stick is mounted as soon as it is plugged in, so whatever is on
  it reaches the drivers. Whatever that is, a driver may refuse to mount,
  mount read-only or report StatusCorrupted - and nothing else: no write
  outside its buffers, no endless loop, no crash, no leaked memory.

    FileSystemImageTest MANIFEST
      Each line of MANIFEST is "IMAGE EXPECTATION DESCRIPTION": the image
      (made by make-images.py, relative to the manifest; IMAGE.journal
      next to it, if there, is a second device: an ext journal device),
      then one of
        clean      mounts writable; walking and writing find no error
        clean-damaged  the same, for an image damaged on purpose (so
                   e2fsck is not asked about it afterwards)
        readonly   mounts, read-only
        refuse     no driver mounts it
        corrupted  StatusCorrupted, at the mount or while walking
        survives   anything but a fault
        backup     mounts writable from the backup boot sector (FAT32,
                   exFAT), cleanly, and mounts again from the main one,
                   which the first mount repaired
        fills      mounts writable, and one file takes the free space the
                   driver reports before a write is refused (NoSpace),
                   leaving almost none
        scenario-NAME  mounts writable and the scenario NAME (ext,
                   NTFS or HFS+) runs without an error
        read-scenario-NAME  mounts read-only and the reading scenario
                   NAME (ApfsScenarios) runs without an error
        remount-EXPECTATION  as EXPECTATION, but every mount is made
                   read-only first, walked, then made writable by the
                   driver's PrepareForWriting (a remount: ext replays
                   its journal and frees its orphans then)
      An ext volume written by a clean, fills or scenario run must then
      pass "e2fsck -fn", an NTFS one "scripts/ntfs-tool.py check" and
      ntfs-3g's "ntfsls -R", an HFS+ one "scripts/hfsplus-tool.py check"
      and fsck_hfs where it is installed (FSCK_HFS or the PATH)
      (FS_IMAGE_KEEP set keeps what was written).
    FileSystemImageTest --hashes HASHES
      Checks the htree name hashes against known answers (from debugfs,
      by make-images.py).
    FileSystemImageTest --fuzz IMAGE ITERATIONS SEED
      Damages copies of IMAGE at random (bytes, words set to extremes,
      runs of zeros) and runs each; any fault fails.

  Prints FAIL lines and a summary; exit status 1 on any failure.
}
program FileSystemImageTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Process,
  Runtime.Checksums,
  FileSystem.Types,
  ImageHarness,
  ImageMutations,
  ExtScenarios,
  ExtEncryptionScenarios,
  NtfsScenarios,
  HfsPlusScenarios,
  ApfsScenarios,
  FileSystem.Ext.DirectoryHash,
  Runtime.CaseFold;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Fail(const Text: string);
begin
  WriteLn('FAIL ', Text);
  Inc(Failures);
end;

function LoadImage(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[0], Stream.Size);
  finally
    Stream.Free;
  end;
end;

function DescribeOutcome(const Outcome: TImageOutcome): string;
begin
  if not Outcome.Mounted then
    Result := Format('not mounted (%s: %s)', [Outcome.DriverName, FileSystemStatusText(Outcome.MountStatus)])
  else
    Result := Format('mounted by %s%s%s%s, %d nodes, first error: %s; filled %d of %d free bytes (%s), %d left',
      [Outcome.DriverName, BoolToStr(Outcome.IsReadOnly, ' read-only', ''),
       BoolToStr(Outcome.UsedBackupBootSector, ' from the backup boot sector', ''),
       BoolToStr(Outcome.UsedBackupBootSectorAgain, ', again from the backup', ''), Outcome.NodesVisited,
       FileSystemStatusText(Outcome.FirstError), Outcome.BytesFilled, Outcome.FreeBeforeFill,
       FileSystemStatusText(Outcome.FillStatus), Outcome.FreeAfterFill]);
end;

function OutcomeMeets(const Outcome: TImageOutcome; const Expectation: string): Boolean;
begin
  if (Expectation = 'clean') or (Expectation = 'clean-damaged') then
    Result := Outcome.Mounted and not Outcome.IsReadOnly and (Outcome.FirstError = StatusSuccess)
  else if Expectation = 'readonly' then
    Result := Outcome.Mounted and Outcome.IsReadOnly
  else if Expectation = 'refuse' then
    Result := not Outcome.Mounted
  else if Expectation = 'corrupted' then
    Result := (not Outcome.Mounted and (Outcome.MountStatus = StatusCorrupted)) or Outcome.SawCorrupted
  else if Expectation = 'backup' then
    Result := Outcome.Mounted and not Outcome.IsReadOnly and (Outcome.FirstError = StatusSuccess) and
      Outcome.UsedBackupBootSector and not Outcome.UsedBackupBootSectorAgain
  else if Copy(Expectation, 1, 9) = 'scenario-' then
    Result := Outcome.Mounted and not Outcome.IsReadOnly and (Outcome.FirstError = StatusSuccess)
  else if Copy(Expectation, 1, 14) = 'read-scenario-' then
    Result := Outcome.Mounted and Outcome.IsReadOnly and (Outcome.FirstError = StatusSuccess)
  else if Expectation = 'survives' then
    Result := True
  else if Expectation = 'fills' then
    { Writing goes on until the free space reported is used up (all but
      the file's block map: 4% here), and stops with NoSpace then. }
    Result := Outcome.Mounted and not Outcome.IsReadOnly and (Outcome.FirstError = StatusSuccess) and
      (Outcome.FillStatus = StatusNoSpace) and (Outcome.FreeBeforeFill > 0) and
      (Outcome.BytesFilled >= Outcome.FreeBeforeFill - Outcome.FreeBeforeFill div 25) and
      (Outcome.FreeAfterFill < 64 * 1024)
  else
    raise Exception.Create('unknown expectation ' + Expectation);
end;

procedure SaveImage(const Path: string; const Data: TBytes);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    if Length(Data) > 0 then
      Stream.WriteBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
end;

{ e2fsck must find nothing to fix in what the driver wrote. The image is
  kept (as after-NAME) when it does. }
procedure CheckWithE2fsck(const ManifestPath, ImageName: string; const Final: TBytes);
var
  Path, JournalPath: string;
  Output: string;
  ExitStatus: Integer;
begin
  Path := ExtractFilePath(ManifestPath) + 'after-' + ImageName;
  SaveImage(Path, Final);
  Output := '';
  ExitStatus := -1;
  if Length(CompanionFinal) > 0 then
  begin
    JournalPath := Path + '.journal';
    SaveImage(JournalPath, CompanionFinal);
    RunCommandInDir('', 'e2fsck', ['-fn', '-j', JournalPath, Path], Output, ExitStatus, [poStderrToOutPut]);
    if (ExitStatus = 0) and (GetEnvironmentVariable('FS_IMAGE_KEEP') = '') then
      DeleteFile(JournalPath);
  end
  else
    RunCommandInDir('', 'e2fsck', ['-fn', Path], Output, ExitStatus, [poStderrToOutPut]);
  if ExitStatus <> 0 then
    Fail(Format('%s: e2fsck -fn exits with %d on what the driver wrote (kept as %s):%s%s',
      [ImageName, ExitStatus, Path, LineEnding, Output]))
  else if GetEnvironmentVariable('FS_IMAGE_KEEP') = '' then
    DeleteFile(Path);
end;

{ What the NTFS driver wrote must pass ntfs-tool.py's check and be
  listed whole by ntfs-3g's ntfsls (kept as after-NAME when not). }
procedure CheckWithNtfsTools(const ManifestPath, ImageName: string; const Final: TBytes);
var
  Path: string;
  Output: string;
  ExitStatus: Integer;
begin
  Path := ExtractFilePath(ManifestPath) + 'after-' + ImageName;
  SaveImage(Path, Final);
  Output := '';
  ExitStatus := -1;
  RunCommandInDir('', 'python3', ['-I', 'scripts/ntfs-tool.py', 'check', Path], Output, ExitStatus,
    [poStderrToOutPut]);
  if ExitStatus <> 0 then
  begin
    Fail(Format('%s: ntfs-tool.py check exits with %d on what the driver wrote (kept as %s):%s%s',
      [ImageName, ExitStatus, Path, LineEnding, Output]));
    Exit;
  end;
  RunCommandInDir('', 'ntfsls', ['-R', '-a', Path], Output, ExitStatus, [poStderrToOutPut]);
  if (ExitStatus <> 0) or (Pos('rror', Output) > 0) then
    Fail(Format('%s: ntfsls exits with %d on what the driver wrote (kept as %s):%s%s',
      [ImageName, ExitStatus, Path, LineEnding, Output]))
  else if GetEnvironmentVariable('FS_IMAGE_KEEP') = '' then
    DeleteFile(Path);
end;

{ What the HFS+ driver wrote must pass hfsplus-tool.py's check and,
  where it is installed (FSCK_HFS names it, else the PATH), Apple's
  fsck_hfs (kept as after-NAME when not). }
procedure CheckWithHfsPlusTools(const ManifestPath, ImageName: string; const Final: TBytes);
var
  Path: string;
  Output: string;
  ExitStatus: Integer;
  Checker: string;
begin
  Path := ExtractFilePath(ManifestPath) + 'after-' + ImageName;
  SaveImage(Path, Final);
  Output := '';
  ExitStatus := -1;
  RunCommandInDir('', 'python3', ['-I', 'scripts/hfsplus-tool.py', 'check', Path], Output, ExitStatus,
    [poStderrToOutPut]);
  if ExitStatus <> 0 then
  begin
    Fail(Format('%s: hfsplus-tool.py check exits with %d on what the driver wrote (kept as %s):%s%s',
      [ImageName, ExitStatus, Path, LineEnding, Output]));
    Exit;
  end;
  Checker := GetEnvironmentVariable('FSCK_HFS');
  if Checker = '' then
    Checker := ExeSearch('fsck_hfs', GetEnvironmentVariable('PATH'));
  if Checker <> '' then
  begin
    RunCommandInDir('', Checker, ['-fn', Path], Output, ExitStatus, [poStderrToOutPut]);
    if (ExitStatus <> 0) or (Pos('appears to be OK', Output) = 0) then
    begin
      Fail(Format('%s: fsck_hfs exits with %d on what the driver wrote (kept as %s):%s%s',
        [ImageName, ExitStatus, Path, LineEnding, Output]));
      Exit;
    end;
  end;
  if GetEnvironmentVariable('FS_IMAGE_KEEP') = '' then
    DeleteFile(Path);
end;

function ExpectationWrites(const Expectation: string): Boolean;
begin
  Result := (Expectation = 'clean') or (Expectation = 'fills') or (Copy(Expectation, 1, 9) = 'scenario-');
end;

procedure RunManifest(const ManifestPath: string);
var
  Lines: TStringList;
  Fields: TStringList;
  Index: Integer;
  Outcome: TImageOutcome;
  ImagePath: string;
  Expectation: string;
  Description: string;
  Final: TBytes;
begin
  Lines := TStringList.Create;
  Fields := TStringList.Create;
  try
    Lines.LoadFromFile(ManifestPath);
    for Index := 0 to Lines.Count - 1 do
    begin
      if (Trim(Lines[Index]) = '') or (Lines[Index][1] = '#') then
        Continue;
      Fields.Clear;
      ExtractStrings([' '], [], PChar(Lines[Index]), Fields);
      if Fields.Count < 2 then
        Continue;
      ImagePath := ExtractFilePath(ManifestPath) + Fields[0];
      Expectation := Fields[1];
      Description := Copy(Lines[Index], Length(Fields[0]) + Length(Fields[1]) + 3, MaxInt);
      Inc(Checks);
      RemountWritable := Copy(Expectation, 1, 8) = 'remount-';
      if RemountWritable then
        Delete(Expectation, 1, 8);
      FillVolume := Expectation = 'fills';
      Scenario := nil;
      if Copy(Expectation, 1, 14) = 'read-scenario-' then
      begin
        Scenario := FindApfsScenario(Copy(Expectation, 15, MaxInt));
        if not Assigned(Scenario) then
        begin
          Fail(Format('%s: no scenario %s', [Fields[0], Expectation]));
          Continue;
        end;
      end;
      if Copy(Expectation, 1, 9) = 'scenario-' then
      begin
        Scenario := FindExtScenario(Copy(Expectation, 10, MaxInt));
        if not Assigned(Scenario) then
          Scenario := FindNtfsScenario(Copy(Expectation, 10, MaxInt));
        if not Assigned(Scenario) then
          Scenario := FindHfsPlusScenario(Copy(Expectation, 10, MaxInt));
        if not Assigned(Scenario) then
        begin
          Fail(Format('%s: no scenario %s', [Fields[0], Expectation]));
          Continue;
        end;
      end;
      if FileExists(ImagePath + '.journal') then
        CompanionImage := LoadImage(ImagePath + '.journal')
      else
        CompanionImage := nil;
      if not RunImageKeeping(LoadImage(ImagePath), True, Outcome, Final) then
        Fail(Format('%s (%s): %s', [Fields[0], Description, Outcome.Fault]))
      else if not OutcomeMeets(Outcome, Expectation) then
        Fail(Format('%s (%s): expected %s, got %s', [Fields[0], Description, Expectation,
          DescribeOutcome(Outcome)]))
      else if ExpectationWrites(Expectation) and (Outcome.DriverName = 'ext2/3/4') then
        CheckWithE2fsck(ManifestPath, Fields[0], Final)
      else if ExpectationWrites(Expectation) and (Outcome.DriverName = 'NTFS') then
        CheckWithNtfsTools(ManifestPath, Fields[0], Final)
      else if ExpectationWrites(Expectation) and (Outcome.DriverName = 'HFSPlus') then
        CheckWithHfsPlusTools(ManifestPath, Fields[0], Final);
    end;
  finally
    Fields.Free;
    Lines.Free;
  end;
end;

procedure CheckHashes(const Path: string);
var
  Lines: TStringList;
  Fields: TStringList;
  Index: Integer;
  Seed: TDirectoryHashSeed;
  Word: Integer;
  Name: TBytes;
  Hash, Minor: LongWord;
  Folded: TBytes;
  FoldedLength: LongWord;
begin
  SetLength(Folded, MaximumFoldedLength);
  Lines := TStringList.Create;
  Fields := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    for Index := 0 to Lines.Count - 1 do
    begin
      Fields.Clear;
      ExtractStrings([' '], [], PChar(Lines[Index]), Fields);
      if (Fields.Count <> 8) and ((Fields.Count <> 9) or (Fields[8] <> 'casefold')) then
        Continue;
      for Word := 0 to 3 do
        Seed[Word] := LongWord(StrToInt64('$' + Fields[1 + Word]));
      SetLength(Name, Length(Fields[7]) div 2);
      HexToBin(PChar(Fields[7]), PChar(Name), Length(Name));
      { A name that cannot be folded is hashed as it is. }
      if (Fields.Count = 9) and FoldUtf8(@Name[0], Length(Name), @Folded[0], MaximumFoldedLength, FoldedLength) then
        Name := Copy(Folded, 0, FoldedLength);
      Inc(Checks);
      if not ComputeDirectoryHash(StrToInt(Fields[0]), Seed, nil, @Name[0], Length(Name), Hash, Minor) or
         (Hash <> LongWord(StrToInt64('$' + Fields[5]))) or (Minor <> LongWord(StrToInt64('$' + Fields[6]))) then
        Fail(Format('hash version %s of %s: %.8x %.8x, debugfs says %s %s',
          [Fields[0], Fields[7], Hash, Minor, Fields[5], Fields[6]]));
    end;
  finally
    Fields.Free;
    Lines.Free;
  end;
end;

procedure RunFuzz(const ImagePath: string; Iterations: Integer; Seed: LongWord);
var
  Original: TBytes;
  Damaged: TBytes;
  Iteration: Integer;
  Outcome: TImageOutcome;
  Generator: TMutationGenerator;
  Mounted: Integer;
begin
  Original := LoadImage(ImagePath);
  if not RunImage(Original, True, Outcome) or not Outcome.Mounted then
  begin
    Fail(Format('%s: the undamaged image does not mount cleanly: %s %s',
      [ImagePath, Outcome.Fault, DescribeOutcome(Outcome)]));
    Exit;
  end;
  Mounted := 0;
  Generator := Default(TMutationGenerator);
  ChooseTargets(Generator, Original);
  for Iteration := 1 to Iterations do
  begin
    StartMutations(Generator, Seed, Iteration);
    Damaged := Copy(Original);
    DamageImage(Generator, Damaged);
    Inc(Checks);
    if not RunImage(Damaged, True, Outcome) then
      Fail(Format('%s, seed %d, iteration %d: %s', [ExtractFileName(ImagePath), Seed, Iteration, Outcome.Fault]));
    if Outcome.Mounted then
      Inc(Mounted);
  end;
  WriteLn(Format('%s: %d damaged copies, %d of them mounted', [ExtractFileName(ImagePath), Iterations, Mounted]));
end;

begin
  { The ext driver checks and writes CRC32C checksums; the kernel builds
    their tables at startup. }
  InitializeChecksums;
  { The encrypted volumes are read with their key (make-images.py). }
  AddTestEncryptionKey;
  if (ParamCount = 4) and (ParamStr(1) = '--fuzz') then
    RunFuzz(ParamStr(2), StrToInt(ParamStr(3)), LongWord(StrToInt64(ParamStr(4))))
  else if (ParamCount = 2) and (ParamStr(1) = '--hashes') then
    CheckHashes(ParamStr(2))
  else if ParamCount = 1 then
    RunManifest(ParamStr(1))
  else
  begin
    WriteLn('usage: FileSystemImageTest MANIFEST | --fuzz IMAGE ITERATIONS SEED');
    Halt(2);
  end;
  if Failures > 0 then
  begin
    WriteLn(Format('FILE SYSTEM IMAGE TEST FAILED: %d of %d', [Failures, Checks]));
    Halt(1);
  end;
  WriteLn(Format('FILE SYSTEM IMAGE TEST PASSED: %d', [Checks]));
end.
