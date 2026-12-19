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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The blocks a new file system has given out, as a sorted list of runs
  (first block, count) that never overlap. A new volume's metadata is a
  few runs per block group, so the list stays small however large the
  disk is (a bitmap of a few terabytes of blocks would not).

  Take marks a run used; FindFree looks for a free run at or after a
  block, wrapping around to the volume's first block.
}
unit Formatting.BlockRuns;

{$mode objfpc}{$H+}
{$modeswitch nestedprocvars}

interface

uses
  SysUtils,
  Formatting.Targets;

type
  TNestedVisitor = procedure(First, Count: QWord) is nested;

  TBlockRun = record
    First: QWord;
    Count: QWord;
  end;

  TBlockRuns = class
  private
    FRuns: array of TBlockRun;
    FRunCount: Integer;
    FFirstBlock: QWord;
    FBlockCount: QWord;
    function RunAt(Index: Integer): TBlockRun;
    { The index of the first run that ends after Block. }
    function FirstRunEndingAfter(Block: QWord): Integer;
  public
    { Blocks FirstBlock .. BlockCount - 1 can be given out. }
    constructor Create(FirstBlock, BlockCount: QWord);
    { Marks First .. First + Count - 1 used; they must be free. }
    procedure Take(First, Count: QWord);
    function IsFree(First, Count: QWord): Boolean;
    { The first free run of exactly Count blocks at or after Start
      (wrapping around); raises EFormatError if there is none. }
    function TakeRun(Start, Count: QWord): QWord;
    { The first free block at or after Start (wrapping around), and how
      many free blocks follow it, at most Wanted. False when full. }
    function FindFree(Start, Wanted: QWord; out First, Count: QWord): Boolean;
    { Used blocks in First .. First + Count - 1. }
    function CountUsed(First, Count: QWord): QWord;
    { Calls Visit for each part of a used run inside First .. First +
      Count - 1, in order. }
    procedure VisitUsed(First, Count: QWord; Visit: TNestedVisitor);
    property RunCount: Integer read FRunCount;
    property Runs[Index: Integer]: TBlockRun read RunAt;
  end;

implementation

constructor TBlockRuns.Create(FirstBlock, BlockCount: QWord);
begin
  inherited Create;
  FFirstBlock := FirstBlock;
  FBlockCount := BlockCount;
end;

function TBlockRuns.RunAt(Index: Integer): TBlockRun;
begin
  Result := FRuns[Index];
end;

function TBlockRuns.FirstRunEndingAfter(Block: QWord): Integer;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := FRunCount;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if FRuns[Middle].First + FRuns[Middle].Count <= Block then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Result := Low;
end;

function TBlockRuns.IsFree(First, Count: QWord): Boolean;
var
  Index: Integer;
begin
  if (First < FFirstBlock) or (First + Count > FBlockCount) then
    Exit(False);
  Index := FirstRunEndingAfter(First);
  Result := (Index >= FRunCount) or (FRuns[Index].First >= First + Count);
end;

procedure TBlockRuns.Take(First, Count: QWord);
var
  Index: Integer;
begin
  if Count = 0 then
    Exit;
  if not IsFree(First, Count) then
    raise EFormatError.CreateFmt('blocks %d to %d are taken twice', [First, First + Count - 1]);
  Index := FirstRunEndingAfter(First);
  { Joined to the run before it? }
  if (Index > 0) and (FRuns[Index - 1].First + FRuns[Index - 1].Count = First) then
  begin
    Inc(FRuns[Index - 1].Count, Count);
    if (Index < FRunCount) and (FRuns[Index].First = First + Count) then
    begin
      Inc(FRuns[Index - 1].Count, FRuns[Index].Count);
      if Index < FRunCount - 1 then
        Move(FRuns[Index + 1], FRuns[Index], (FRunCount - Index - 1) * SizeOf(TBlockRun));
      Dec(FRunCount);
    end;
    Exit;
  end;
  if (Index < FRunCount) and (FRuns[Index].First = First + Count) then
  begin
    FRuns[Index].First := First;
    Inc(FRuns[Index].Count, Count);
    Exit;
  end;
  if FRunCount = Length(FRuns) then
    SetLength(FRuns, 2 * Length(FRuns) + 16);
  if Index < FRunCount then
    Move(FRuns[Index], FRuns[Index + 1], (FRunCount - Index) * SizeOf(TBlockRun));
  FRuns[Index].First := First;
  FRuns[Index].Count := Count;
  Inc(FRunCount);
end;

function TBlockRuns.FindFree(Start, Wanted: QWord; out First, Count: QWord): Boolean;
var
  Pass: Integer;
  Block, Limit: QWord;
  Index: Integer;
begin
  First := 0;
  Count := 0;
  if Start < FFirstBlock then
    Start := FFirstBlock;
  for Pass := 0 to 1 do
  begin
    Block := Start;
    Index := FirstRunEndingAfter(Block);
    while Block < FBlockCount do
    begin
      if (Index < FRunCount) and (FRuns[Index].First <= Block) then
      begin
        Block := FRuns[Index].First + FRuns[Index].Count;
        Inc(Index);
        Continue;
      end;
      if Index < FRunCount then
        Limit := FRuns[Index].First
      else
        Limit := FBlockCount;
      First := Block;
      Count := Limit - Block;
      if Count > Wanted then
        Count := Wanted;
      Exit(True);
    end;
    Start := FFirstBlock;
  end;
  Result := False;
end;

function TBlockRuns.TakeRun(Start, Count: QWord): QWord;
var
  Pass: Integer;
  Block, FreeCount: QWord;
begin
  if Start < FFirstBlock then
    Start := FFirstBlock;
  for Pass := 0 to 1 do
  begin
    Block := Start;
    while FindFree(Block, Count, Result, FreeCount) and (Result >= Block) do
    begin
      if FreeCount >= Count then
      begin
        Take(Result, Count);
        Exit;
      end;
      Block := Result + FreeCount;
    end;
    Start := FFirstBlock;
  end;
  raise EFormatError.CreateFmt('no room for %d blocks in a row', [Count]);
end;

function TBlockRuns.CountUsed(First, Count: QWord): QWord;
var
  Total: QWord;

  procedure Add(RunFirst, RunCount: QWord);
  begin
    Inc(Total, RunCount);
  end;

begin
  Total := 0;
  VisitUsed(First, Count, @Add);
  Result := Total;
end;

procedure TBlockRuns.VisitUsed(First, Count: QWord; Visit: TNestedVisitor);
var
  Index: Integer;
  RunFirst, RunEnd, Finish: QWord;
begin
  Finish := First + Count;
  Index := FirstRunEndingAfter(First);
  while (Index < FRunCount) and (FRuns[Index].First < Finish) do
  begin
    RunFirst := FRuns[Index].First;
    RunEnd := RunFirst + FRuns[Index].Count;
    if RunFirst < First then
      RunFirst := First;
    if RunEnd > Finish then
      RunEnd := Finish;
    Visit(RunFirst, RunEnd - RunFirst);
    Inc(Index);
  end;
end;

end.
