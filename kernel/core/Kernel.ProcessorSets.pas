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
  Sets of processors: one bit per processor index, for as many
  processors as the kernel runs (MaximumProcessors). Affinity masks of
  threads and processes, the online processors, the processors a steal
  already tried. Plain values with no locks; pure, so checked on the
  host too (tools/SchedulerPolicyTest).

  A QWord mask of the first 64 processors, as the older system calls
  and the kernel's own tests give, converts with ProcessorSetFromBits:
  High(QWord) (every bit) stands for every processor, not just the
  first 64.
}
unit Kernel.ProcessorSets;

{$mode objfpc}

interface

const
  MaximumProcessors = 256;
  ProcessorSetWords = MaximumProcessors div 64;

type
  TProcessorSet = record
    Words: array[0..ProcessorSetWords - 1] of QWord;
  end;
  PProcessorSet = ^TProcessorSet;

function EmptyProcessorSet: TProcessorSet;
function FullProcessorSet: TProcessorSet;
function ProcessorSetOf(Index: LongWord): TProcessorSet;
function ProcessorSetFromBits(Bits: QWord): TProcessorSet;
{ The first 64 processors' bits. }
function ProcessorSetLowBits(const Processors: TProcessorSet): QWord;

function ProcessorSetHas(const Processors: TProcessorSet; Index: LongWord): Boolean;
procedure IncludeProcessor(var Processors: TProcessorSet; Index: LongWord);
procedure ExcludeProcessor(var Processors: TProcessorSet; Index: LongWord);
function ProcessorSetIsEmpty(const Processors: TProcessorSet): Boolean;
function ProcessorSetIsFull(const Processors: TProcessorSet): Boolean;
function ProcessorSetsEqual(const First, Second: TProcessorSet): Boolean;
function ProcessorSetsIntersect(const First, Second: TProcessorSet): Boolean;
function ProcessorSetAnd(const First, Second: TProcessorSet): TProcessorSet;
function ProcessorSetOr(const First, Second: TProcessorSet): TProcessorSet;
function ProcessorSetAndNot(const First, Second: TProcessorSet): TProcessorSet;
function ProcessorSetCount(const Processors: TProcessorSet): LongWord;
{ The lowest index in the set at or above From, or -1. }
function NextProcessorInSet(const Processors: TProcessorSet; From: LongWord): LongInt;
{ A list such as "2-3,6" (as kernel options and taskset -c give) into
  Processors; False for anything else. }
function ParseProcessorList(Text: PChar; out Processors: TProcessorSet): Boolean;

implementation

function EmptyProcessorSet: TProcessorSet;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    Result.Words[Index] := 0;
end;

function FullProcessorSet: TProcessorSet;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    Result.Words[Index] := High(QWord);
end;

function ProcessorSetOf(Index: LongWord): TProcessorSet;
begin
  Result := EmptyProcessorSet;
  IncludeProcessor(Result, Index);
end;

function ProcessorSetFromBits(Bits: QWord): TProcessorSet;
begin
  if Bits = High(QWord) then
    Exit(FullProcessorSet);
  Result := EmptyProcessorSet;
  Result.Words[0] := Bits;
end;

function ProcessorSetLowBits(const Processors: TProcessorSet): QWord;
begin
  Result := Processors.Words[0];
end;

function ProcessorSetHas(const Processors: TProcessorSet; Index: LongWord): Boolean;
begin
  if Index >= MaximumProcessors then
    Exit(False);
  Result := (Processors.Words[Index shr 6] and (QWord(1) shl (Index and 63))) <> 0;
end;

procedure IncludeProcessor(var Processors: TProcessorSet; Index: LongWord);
begin
  if Index < MaximumProcessors then
    Processors.Words[Index shr 6] := Processors.Words[Index shr 6] or (QWord(1) shl (Index and 63));
end;

procedure ExcludeProcessor(var Processors: TProcessorSet; Index: LongWord);
begin
  if Index < MaximumProcessors then
    Processors.Words[Index shr 6] := Processors.Words[Index shr 6] and not (QWord(1) shl (Index and 63));
end;

function ProcessorSetIsEmpty(const Processors: TProcessorSet): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    if Processors.Words[Index] <> 0 then
      Exit(False);
  Result := True;
end;

function ProcessorSetIsFull(const Processors: TProcessorSet): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    if Processors.Words[Index] <> High(QWord) then
      Exit(False);
  Result := True;
end;

function ProcessorSetsEqual(const First, Second: TProcessorSet): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    if First.Words[Index] <> Second.Words[Index] then
      Exit(False);
  Result := True;
end;

function ProcessorSetsIntersect(const First, Second: TProcessorSet): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    if (First.Words[Index] and Second.Words[Index]) <> 0 then
      Exit(True);
  Result := False;
end;

function ProcessorSetAnd(const First, Second: TProcessorSet): TProcessorSet;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    Result.Words[Index] := First.Words[Index] and Second.Words[Index];
end;

function ProcessorSetOr(const First, Second: TProcessorSet): TProcessorSet;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    Result.Words[Index] := First.Words[Index] or Second.Words[Index];
end;

function ProcessorSetAndNot(const First, Second: TProcessorSet): TProcessorSet;
var
  Index: Integer;
begin
  for Index := 0 to ProcessorSetWords - 1 do
    Result.Words[Index] := First.Words[Index] and not Second.Words[Index];
end;

function ProcessorSetCount(const Processors: TProcessorSet): LongWord;
var
  Index: Integer;
  Word: QWord;
begin
  Result := 0;
  for Index := 0 to ProcessorSetWords - 1 do
  begin
    Word := Processors.Words[Index];
    while Word <> 0 do
    begin
      Word := Word and (Word - 1);
      Inc(Result);
    end;
  end;
end;

function NextProcessorInSet(const Processors: TProcessorSet; From: LongWord): LongInt;
var
  Index: LongWord;
begin
  Index := From;
  while Index < MaximumProcessors do
  begin
    if Processors.Words[Index shr 6] = 0 then
      Index := (Index or 63) + 1
    else
    begin
      if ProcessorSetHas(Processors, Index) then
        Exit(LongInt(Index));
      Inc(Index);
    end;
  end;
  Result := -1;
end;

function ParseProcessorList(Text: PChar; out Processors: TProcessorSet): Boolean;
var
  Position: Integer;
  Low, High, Index: LongWord;

  function ReadNumber(out Number: LongWord): Boolean;
  begin
    Number := 0;
    Result := Text[Position] in ['0'..'9'];
    while Text[Position] in ['0'..'9'] do
    begin
      Number := Number * 10 + LongWord(Ord(Text[Position]) - Ord('0'));
      if Number >= MaximumProcessors then
        Exit(False);
      Inc(Position);
    end;
  end;

begin
  Processors := EmptyProcessorSet;
  Result := False;
  if (Text = nil) or (Text[0] = #0) then
    Exit;
  Position := 0;
  repeat
    if not ReadNumber(Low) then
      Exit;
    High := Low;
    if Text[Position] = '-' then
    begin
      Inc(Position);
      if not ReadNumber(High) or (High < Low) then
        Exit;
    end;
    for Index := Low to High do
      IncludeProcessor(Processors, Index);
    if Text[Position] = #0 then
      Break;
    if Text[Position] <> ',' then
      Exit;
    Inc(Position);
  until False;
  Result := True;
end;

end.
