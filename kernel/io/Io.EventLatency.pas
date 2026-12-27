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
  Interrupt to event latency (docs/architecture/driver-framework-user-mode-u1.md,
  "Measuring"): for each path an input report takes, from the moment
  the report reached the kernel (the host controller driver handing it
  to its class driver, the same point in both modes) to the moment its
  event is where programs read it (a game controller's state in
  /dev/gamepads, a key in the input queue, a relayed read completed).

  A path is named once (FindLatencyPath: "gamepad-vendor", user mode)
  and takes samples in microseconds from any level up to dispatch
  (RecordLatency). Each keeps the last SamplesKept samples for the
  percentiles, and counts, the minimum and maximum and the mean over
  all. /dev/relays reads them (ControlRelayLatency) for drivers
  latency; ControlRelayLatencyClear starts again.
}
unit Io.EventLatency;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

const
  NoLatencyPath = -1;

{ The path of that name and mode (EventLatency*Mode), made the first
  time; NoLatencyPath when all are taken. Passive or dispatch level. }
function FindLatencyPath(Name: PChar; Mode: LongWord): LongInt;
{ One sample of Path (NoLatencyPath: none). Up to dispatch level. }
procedure RecordLatency(Path: LongInt; Microseconds: QWord);
{ Microseconds from Stamp (ClockNanoseconds div 1000 when the report
  came) to now. }
function MicrosecondsSince(Stamp: QWord): QWord;
{ Every path's figures. PassiveLevel (it sorts a copy). }
procedure ReadLatencies(out List: TAbiEventLatencyList);
procedure ClearLatencies;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Clock,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Memory.KernelHeap;

const
  SamplesKept = 1024;

type
  TLatencyPath = record
    Name: array[0..EventLatencyNameLength - 1] of Char;
    Mode: LongWord;
    Count: QWord;
    Total: QWord;
    Minimum: QWord;
    Maximum: QWord;
    Next: LongWord;
    Samples: array[0..SamplesKept - 1] of LongWord;
  end;

var
  Lock: TSpinLock;
  LockReady: LongWord = 0;
  Paths: array[0..EventLatencyMaximumPaths - 1] of TLatencyPath;
  PathCount: LongInt = 0;

procedure MakeLockReady;
begin
  { The first caller is the boot thread, before anything runs at once. }
  if LockReady = 0 then
  begin
    InitializeSpinLock(Lock);
    LockReady := 1;
  end;
end;

function MicrosecondsSince(Stamp: QWord): QWord;
var
  Now: QWord;
begin
  Now := ClockNanoseconds div 1000;
  if (Stamp = 0) or (Now < Stamp) then
    Exit(0);
  Result := Now - Stamp;
end;

function FindLatencyPath(Name: PChar; Mode: LongWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  MakeLockReady;
  Result := NoLatencyPath;
  PreviousLevel := AcquireSpinLock(Lock);
  for Index := 0 to PathCount - 1 do
    if (Paths[Index].Mode = Mode) and TextIsEqual(@Paths[Index].Name[0], Name) then
    begin
      Result := Index;
      Break;
    end;
  if (Result = NoLatencyPath) and (PathCount < EventLatencyMaximumPaths) then
  begin
    Result := PathCount;
    FillMemory(@Paths[Result], SizeOf(TLatencyPath), 0);
    CopyText(@Paths[Result].Name[0], Name, EventLatencyNameLength);
    Paths[Result].Mode := Mode;
    Inc(PathCount);
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure RecordLatency(Path: LongInt; Microseconds: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  if (Path < 0) or (Path >= EventLatencyMaximumPaths) or (LockReady = 0) then
    Exit;
  if Microseconds > High(LongWord) then
    Microseconds := High(LongWord);
  PreviousLevel := AcquireSpinLock(Lock);
  with Paths[Path] do
  begin
    if (Count = 0) or (Microseconds < Minimum) then
      Minimum := Microseconds;
    if Microseconds > Maximum then
      Maximum := Microseconds;
    Inc(Count);
    Inc(Total, Microseconds);
    Samples[Next] := LongWord(Microseconds);
    Next := (Next + 1) mod SamplesKept;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure SortSamples(Samples: PLongWord; Count: LongInt);
var
  Gap: LongInt;
  Index: LongInt;
  Other: LongInt;
  Value: LongWord;
begin
  Gap := Count div 2;
  while Gap > 0 do
  begin
    for Index := Gap to Count - 1 do
    begin
      Value := Samples[Index];
      Other := Index;
      while (Other >= Gap) and (Samples[Other - Gap] > Value) do
      begin
        Samples[Other] := Samples[Other - Gap];
        Dec(Other, Gap);
      end;
      Samples[Other] := Value;
    end;
    Gap := Gap div 2;
  end;
end;

{ The sample below which Permille of the sorted ones lie. }
function SampleAt(Samples: PLongWord; Count: LongInt; Permille: LongInt): LongWord;
var
  Index: LongInt;
begin
  Index := (Count * Permille) div 1000;
  if Index >= Count then
    Index := Count - 1;
  Result := Samples[Index];
end;

procedure ReadLatencies(out List: TAbiEventLatencyList);
var
  Copy: PLongWord;
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Kept: LongInt;
  Figures: ^TAbiEventLatency;
begin
  FillMemory(@List, SizeOf(List), 0);
  MakeLockReady;
  Copy := AllocateKernelMemory(SamplesKept * SizeOf(LongWord));
  if Copy = nil then
    Exit;
  for Index := 0 to EventLatencyMaximumPaths - 1 do
  begin
    PreviousLevel := AcquireSpinLock(Lock);
    if Index >= PathCount then
    begin
      ReleaseSpinLock(Lock, PreviousLevel);
      Break;
    end;
    Figures := @List.Paths[Index];
    CopyText(@Figures^.Name[0], @Paths[Index].Name[0], EventLatencyNameLength);
    Figures^.Mode := Paths[Index].Mode;
    Figures^.Count := Paths[Index].Count;
    Figures^.Minimum := LongWord(Paths[Index].Minimum);
    Figures^.Maximum := LongWord(Paths[Index].Maximum);
    if Paths[Index].Count > 0 then
      Figures^.Mean := LongWord(Paths[Index].Total div Paths[Index].Count);
    if Paths[Index].Count < SamplesKept then
      Kept := LongInt(Paths[Index].Count)
    else
      Kept := SamplesKept;
    CopyMemory(Copy, @Paths[Index].Samples[0], LongWord(Kept) * SizeOf(LongWord));
    ReleaseSpinLock(Lock, PreviousLevel);
    Figures^.Kept := LongWord(Kept);
    List.Count := LongWord(Index + 1);
    if Kept = 0 then
      Continue;
    SortSamples(Copy, Kept);
    Figures^.Median := SampleAt(Copy, Kept, 500);
    Figures^.Percentile99 := SampleAt(Copy, Kept, 990);
    Figures^.Percentile999 := SampleAt(Copy, Kept, 999);
  end;
  FreeKernelMemory(Copy);
end;

procedure ClearLatencies;
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  MakeLockReady;
  PreviousLevel := AcquireSpinLock(Lock);
  for Index := 0 to PathCount - 1 do
  begin
    Paths[Index].Count := 0;
    Paths[Index].Total := 0;
    Paths[Index].Minimum := 0;
    Paths[Index].Maximum := 0;
    Paths[Index].Next := 0;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

end.
