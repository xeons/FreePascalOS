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
  The fuzzers' loop: damaged copies of a corpus handed to a parser, one
  at a time, with the runtime's checks on (range, overflow, stack).

  A parser may accept damaged input or refuse it with its own error
  class; an access violation, a range or overflow error, a stack
  overflow, running out of memory, an invalid pointer or a division by
  zero is a finding. So is heap memory still in use after the parser
  returned or raised (a leak on that path), and taking longer than the
  time limit (an alarm ends the process; the input is already on disk).

  Every input is written to <work>/current.bin before it runs, and each
  finding is kept as <work>/<kind>-<n>.bin with a line on the output.
}
unit Fuzz.Runner;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils, Classes;

type
  TFuzzTarget = procedure(const Data: TBytes);

  { Raised by a target for what a library reported in its own way but is
    still a finding (an internal error it caught and wrapped). }
  EFuzzFinding = class(Exception);

  TFuzzOptions = record
    Iterations: LongInt;
    Seed: LongWord;
    WorkDirectory: string;
    MaximumFileSize: LongInt;
    SecondsPerInput: LongInt;
    CheckLeaks: Boolean;
  end;

{ Every file under Directory (recursively) whose name ends with one of
  the comma-separated Extensions (all when empty), up to the size limit. }
procedure AddCorpus(var Corpus: TStringList; const Directory, Extensions: string; MaximumSize: LongInt);

{ Options from the command line, from parameter First on:
  <work-directory> [iterations] [seed]. }
function FuzzOptionsFromCommandLine(First: LongInt): TFuzzOptions;

{ Runs the target over damaged corpus files; returns the number of findings. }
function RunFuzz(const Name: string; Target: TFuzzTarget; Corpus: TStringList;
  const Options: TFuzzOptions): LongInt;

{ Whether an exception is a finding rather than a refusal. }
function IsFinding(E: Exception): Boolean;

{ Runs the target over one saved input (to reproduce a finding). }
procedure ReplayInput(Target: TFuzzTarget; const FileName: string);

implementation

uses
  BaseUnix, Fuzz.GuardedHeap, Fuzz.Mutations;

function ReadWholeFile(const FileName: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure WriteWholeFile(const FileName: string; const Data: TBytes);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    if Length(Data) > 0 then
      Stream.WriteBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
end;

function HasExtension(const FileName, Extensions: string): Boolean;
var
  Parts: TStringList;
  Index: LongInt;
begin
  if Extensions = '' then
    Exit(True);
  Parts := TStringList.Create;
  try
    Parts.CommaText := Extensions;
    for Index := 0 to Parts.Count - 1 do
      if LowerCase(ExtractFileExt(FileName)) = LowerCase(Parts[Index]) then
        Exit(True);
  finally
    Parts.Free;
  end;
  Result := False;
end;

procedure AddCorpus(var Corpus: TStringList; const Directory, Extensions: string; MaximumSize: LongInt);
var
  Search: TSearchRec;
  Path: string;
begin
  if Corpus = nil then
  begin
    Corpus := TStringList.Create;
    Corpus.Sorted := True;
    Corpus.Duplicates := dupIgnore;
  end;
  if FindFirst(IncludeTrailingPathDelimiter(Directory) + '*', faAnyFile or faDirectory, Search) <> 0 then
    Exit;
  try
    repeat
      if (Search.Name = '.') or (Search.Name = '..') then
        Continue;
      Path := IncludeTrailingPathDelimiter(Directory) + Search.Name;
      if (Search.Attr and faDirectory) <> 0 then
        AddCorpus(Corpus, Path, Extensions, MaximumSize)
      else if (Search.Size > 0) and (Search.Size <= MaximumSize) and HasExtension(Search.Name, Extensions) then
        Corpus.Add(Path);
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function FuzzOptionsFromCommandLine(First: LongInt): TFuzzOptions;
begin
  Result.WorkDirectory := ParamStr(First);
  Result.Iterations := StrToIntDef(ParamStr(First + 1), 2000);
  Result.Seed := StrToIntDef(ParamStr(First + 2), 1);
  Result.MaximumFileSize := 1 shl 20;
  Result.SecondsPerInput := 10;
  Result.CheckLeaks := True;
end;

function IsFinding(E: Exception): Boolean;
begin
  Result := (E is EAccessViolation) or (E is ERangeError) or (E is EIntOverflow) or
    (E is EStackOverflow) or (E is EOutOfMemory) or (E is EInvalidPointer) or
    (E is EDivByZero) or (E is EZeroDivide) or (E is EInvalidCast) or
    (E is EAssertionFailed) or (E is EAbstractError) or (E is EInvalidOp) or
    (E is EHeapMemoryError) or (E is EOverflow) or (E is EFuzzFinding);
end;

function HeapInUse: PtrUInt;
begin
  Result := GetFPCHeapStatus.CurrHeapUsed + GuardedBytesInUse;
end;

var
  FindingCount: LongInt;

procedure SaveFinding(const Options: TFuzzOptions; const Kind, Detail: string; const Data: TBytes);
var
  FileName: string;
begin
  Inc(FindingCount);
  FileName := IncludeTrailingPathDelimiter(Options.WorkDirectory) + Kind + '-' + IntToStr(FindingCount) + '.bin';
  WriteWholeFile(FileName, Data);
  WriteLn('FINDING ', Kind, ': ', Detail, ' -> ', FileName);
  Flush(Output);
end;

function RunFuzz(const Name: string; Target: TFuzzTarget; Corpus: TStringList;
  const Options: TFuzzOptions): LongInt;
var
  Originals: array of TBytes;
  Iteration, Index: LongInt;
  Input: TBytes;
  HeapBefore, HeapAfter: PtrUInt;
  CurrentFile: string;
  LeakReports: LongInt;
  Origin: string;
begin
  FindingCount := 0;
  LeakReports := 0;
  if (Corpus = nil) or (Corpus.Count = 0) then
  begin
    WriteLn(Name, ': no corpus');
    Exit(0);
  end;
  SetLength(Originals, Corpus.Count);
  for Index := 0 to Corpus.Count - 1 do
    Originals[Index] := ReadWholeFile(Corpus[Index]);
  ForceDirectories(Options.WorkDirectory);
  CurrentFile := IncludeTrailingPathDelimiter(Options.WorkDirectory) + 'current.bin';
  SeedMutations(Options.Seed);
  { Each corpus file once as it is, which also fills lazily built tables
    before leaks are measured. }
  for Index := 0 to High(Originals) do
  begin
    try
      Target(Originals[Index]);
    except
      on E: Exception do
        if IsFinding(E) then
          SaveFinding(Options, 'original', Corpus[Index] + ': ' + E.ClassName + ': ' + E.Message, Originals[Index]);
    end;
  end;
  for Iteration := 1 to Options.Iterations do
  begin
    Index := MutationRandom(Length(Originals));
    Origin := ExtractFileName(Corpus[Index]);
    Input := MutateInput(Originals[Index], Originals[MutationRandom(Length(Originals))]);
    WriteWholeFile(CurrentFile, Input);
    HeapBefore := HeapInUse;
    FpAlarm(Options.SecondsPerInput);
    try
      Target(Input);
    except
      on E: Exception do
        if IsFinding(E) then
          SaveFinding(Options, 'crash', Origin + ': ' + E.ClassName + ': ' + E.Message, Input);
    end;
    FpAlarm(0);
    HeapAfter := HeapInUse;
    if Options.CheckLeaks and (HeapAfter > HeapBefore) and (LeakReports < 20) then
    begin
      { Run it again: only memory kept a second time is a leak, not a
        table built on first use. }
      HeapBefore := HeapInUse;
      try
        Target(Input);
      except
        on E: Exception do ;
      end;
      HeapAfter := HeapInUse;
      if HeapAfter > HeapBefore then
      begin
        Inc(LeakReports);
        SaveFinding(Options, 'leak', Origin + ': ' + IntToStr(HeapAfter - HeapBefore) + ' bytes', Input);
      end;
    end;
    if Iteration mod 1000 = 0 then
    begin
      WriteLn(Name, ': ', Iteration, ' inputs');
      Flush(Output);
    end;
  end;
  WriteLn(Name, ': ', Options.Iterations, ' inputs from ', Corpus.Count, ' files, ', FindingCount, ' findings');
  Result := FindingCount;
end;

procedure ReplayInput(Target: TFuzzTarget; const FileName: string);
var
  HeapBefore: PtrUInt;
  Data: TBytes;
  Round: LongInt;
begin
  Data := ReadWholeFile(FileName);
  { The second run's growth is the leak; the first fills caches. }
  for Round := 1 to 2 do
  begin
    HeapBefore := HeapInUse;
    try
      Target(Data);
      WriteLn('accepted');
    except
      on E: Exception do
      begin
        WriteLn(E.ClassName, ': ', E.Message);
        if Round = 1 then
          DumpExceptionBackTrace(Output);
      end;
    end;
    WriteLn('run ', Round, ': heap kept ', PtrInt(HeapInUse) - PtrInt(HeapBefore));
  end;
end;

end.
