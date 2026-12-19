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
  One file, many threads: writers each rewrite stripes of their own
  (concurrent writers to one file at different ranges, through handles
  of their own), readers race them. A writer publishes a stripe's
  generation once its write returned; stripe S's generations are
  S + 1, S + 1 + Stripes, ..., so a reader that saw generation Low
  before its read and High after accepts each 8-byte word only if it
  belongs to a generation from Low to High plus the one in flight: no
  word may be torn, stale from before Low, or from another stripe.

  The file stays (fixed in the model) for the later checks.
}
unit FsStress.SharedFile;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  FsStress.Context;

procedure RunSharedFile(Context: TStressContext; Writers, Readers: LongInt; Milliseconds: QWord);

implementation

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Time,
  FsStress.Content,
  FsStress.Model,
  FsStress.Report,
  FsStress.FileOperations;

const
  StripeBytes = 64 * 1024;
  SharedName = 'limits/shared.bin';

type
  TSharedState = class
  public
    Context: TStressContext;
    FileId: QWord;
    Path: string;
    Stripes: LongInt;
    Writers: LongInt;
    Committed: array of QWord;
    Deadline: QWord;
    Failed: LongInt;
  end;

  TSharedThread = class(TThread)
  private
    FState: TSharedState;
    FNumber: LongInt;
    FWriting: Boolean;
    FRandom: TStressRandom;
    procedure WriteStripes(FileHandle: Int64);
    procedure ReadStripes(FileHandle: Int64);
  protected
    procedure Execute; override;
  public
    constructor Create(State: TSharedState; Number: LongInt; Writing: Boolean);
  end;

function NowMilliseconds: QWord;
begin
  Result := UptimeMilliseconds;
end;

constructor TSharedThread.Create(State: TSharedState; Number: LongInt; Writing: Boolean);
begin
  FState := State;
  FNumber := Number;
  FWriting := Writing;
  SeedRandom(FRandom, MixNumbers(State.Context.Seed, 5000 + QWord(Number)));
  inherited Create(False);
end;

procedure TSharedThread.WriteStripes(FileHandle: Int64);
var
  Buffer: PByte;
  Stripe: LongInt;
  Generation: QWord;
  Written: Int64;
begin
  Buffer := GetMem(StripeBytes);
  try
    while (NowMilliseconds < FState.Deadline) and (FState.Failed = 0) do
    begin
      { The stripes of this writer: Number, Number + Writers, ... }
      Stripe := FNumber + FState.Writers * LongInt(RandomBelow(FRandom, FState.Stripes div FState.Writers));
      Generation := FState.Committed[Stripe] + QWord(FState.Stripes);
      FillContent(Buffer, FState.FileId, Generation, QWord(Stripe) * StripeBytes, StripeBytes);
      Written := WriteFileAt(FileHandle, Buffer, StripeBytes, QWord(Stripe) * StripeBytes);
      if Written <> StripeBytes then
      begin
        { Out of space cannot happen: the stripes are allocated. }
        ReportFailure(Format('%s: writer %d: writing stripe %d: %d', [FState.Path, FNumber, Stripe, Written]));
        InterlockedIncrement(FState.Failed);
        Exit;
      end;
      InterlockedExchange64(Int64(FState.Committed[Stripe]), Int64(Generation));
    end;
  finally
    FreeMem(Buffer);
  end;
end;

procedure TSharedThread.ReadStripes(FileHandle: Int64);
var
  Buffer: PByte;
  Stripe: LongInt;
  Low, High, Generation, Offset, Count, Word, WordIndex, Actual: QWord;
  Got: Int64;
  Matched: Boolean;
begin
  Buffer := GetMem(StripeBytes);
  try
    while (NowMilliseconds < FState.Deadline) and (FState.Failed = 0) do
    begin
      Stripe := LongInt(RandomBelow(FRandom, FState.Stripes));
      Offset := RandomBelow(FRandom, StripeBytes div 8) * 8;
      Count := (1 + RandomBelow(FRandom, (StripeBytes - Offset) div 8)) * 8;
      Low := QWord(InterlockedExchangeAdd64(Int64(FState.Committed[Stripe]), 0));
      Got := ReadFileAt(FileHandle, Buffer, Count, QWord(Stripe) * StripeBytes + Offset);
      High := QWord(InterlockedExchangeAdd64(Int64(FState.Committed[Stripe]), 0)) + QWord(FState.Stripes);
      if Got <> Int64(Count) then
      begin
        ReportFailure(Format('%s: reader %d: reading %d bytes of stripe %d: %d', [FState.Path, FNumber, Count, Stripe, Got]));
        InterlockedIncrement(FState.Failed);
        Exit;
      end;
      WordIndex := 0;
      while WordIndex < Count div 8 do
      begin
        Move(Buffer[WordIndex * 8], Actual, 8);
        Word := (QWord(Stripe) * StripeBytes + Offset) div 8 + WordIndex;
        Matched := False;
        Generation := Low;
        while Generation <= High do
        begin
          if ContentWord(FState.FileId, Generation, Word) = Actual then
          begin
            Matched := True;
            Break;
          end;
          Inc(Generation, QWord(FState.Stripes));
        end;
        if not Matched then
        begin
          ReportFailure(Format('%s: reader %d: the word at %d is %s, from no generation of stripe %d from %d to %d',
            [FState.Path, FNumber, Word * 8, IntToHex(Actual, 16), Stripe, Low, High]));
          InterlockedIncrement(FState.Failed);
          Exit;
        end;
        Inc(WordIndex);
      end;
    end;
  finally
    FreeMem(Buffer);
  end;
end;

procedure TSharedThread.Execute;
var
  FileHandle: Int64;
begin
  if FWriting then
    FileHandle := OpenFile(PChar(FState.Path), OpenRead or OpenWrite)
  else
    FileHandle := OpenFile(PChar(FState.Path), OpenRead);
  if FileHandle < 0 then
  begin
    ReportFailure(FState.Path + ': opening it: ' + ErrorText(-FileHandle));
    InterlockedIncrement(FState.Failed);
    Exit;
  end;
  try
    if FWriting then
      WriteStripes(FileHandle)
    else
      ReadStripes(FileHandle);
  except
    on Error: Exception do
      ReportFailure('shared file thread: ' + Error.Message);
  end;
  CloseFile(FileHandle);
end;

procedure RunSharedFile(Context: TStressContext; Writers, Readers: LongInt; Milliseconds: QWord);
var
  State: TSharedState;
  Threads: TList;
  Index: LongInt;
  Handle: Int64;
  ModelFile: TModelFile;
  Stripe: LongInt;
begin
  State := TSharedState.Create;
  Threads := TList.Create;
  try
    State.Context := Context;
    State.FileId := Context.Model.NewFileId;
    State.Path := FullPathOf(Context, SharedName);
    State.Writers := Writers;
    State.Stripes := Writers * 4;
    SetLength(State.Committed, State.Stripes);
    if not Context.Model.ReserveName(SharedName) then
      Exit;
    Handle := OpenFile(PChar(State.Path), OpenRead or OpenWrite or OpenCreate or OpenExclusive);
    if Handle < 0 then
    begin
      Context.Model.ReleaseName(SharedName);
      if Handle <> -ErrorNoSpace then
        ReportFailure(State.Path + ': creating it: ' + ErrorText(-Handle));
      Exit;
    end;
    ModelFile := TModelFile.Create(State.FileId, SharedName);
    ModelFile.Fixed := True;
    ModelFile.Busy := True;
    Context.Model.Lock;
    Context.Model.Files.Add(ModelFile);
    Context.Model.Unlock;
    { Every stripe written once (allocated), generation Stripe + 1. }
    for Stripe := 0 to State.Stripes - 1 do
    begin
      if not WriteRange(Context, Handle, ModelFile, QWord(Stripe) * StripeBytes, StripeBytes, QWord(Stripe) + 1,
        False) then
      begin
        CloseFile(Handle);
        Note('the shared file test needs room for ' + IntToStr(State.Stripes) + ' stripes: skipped');
        Context.Model.ReleaseFile(ModelFile);
        Exit;
      end;
      State.Committed[Stripe] := QWord(Stripe) + 1;
    end;
    CloseFile(Handle);
    State.Deadline := NowMilliseconds + Milliseconds;
    for Index := 0 to Writers - 1 do
      Threads.Add(TSharedThread.Create(State, Index, True));
    for Index := 0 to Readers - 1 do
      Threads.Add(TSharedThread.Create(State, 100 + Index, False));
    for Index := 0 to Threads.Count - 1 do
    begin
      TSharedThread(Threads[Index]).WaitFor;
      TSharedThread(Threads[Index]).Free;
    end;
    { The model takes the last generation of each stripe. }
    for Stripe := 0 to State.Stripes - 1 do
      ModelFile.ApplyWrite(QWord(Stripe) * StripeBytes, StripeBytes, State.Committed[Stripe]);
    ModelFile.LastGeneration := 0;
    Context.Model.ReleaseFile(ModelFile);
    Note(Format('shared file: %d writers, %d readers on %d stripes', [Writers, Readers, State.Stripes]));
  finally
    Threads.Free;
    State.Free;
  end;
end;

end.
