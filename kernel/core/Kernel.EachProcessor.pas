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
  A routine run on every online processor in turn, with the processor's
  index (Linux's on_each_cpu with wait, for per-processor model specific
  registers: the PMC driver's C1 auto demotion around suspend to idle).
  The calling thread is moved to each processor by its affinity (the
  scheduler moves a running thread at once), runs the routine there at
  passive level, and gets its own affinity back. Passive level; the
  routine may not block for long (it runs in the caller's thread).
}
unit Kernel.EachProcessor;

{$mode objfpc}

interface

type
  TProcessorRoutine = procedure(Processor: LongWord; Context: Pointer);

{ Runs Routine on each online processor; returns how many it ran on (a
  processor it could not reach is skipped). }
function RunOnEachProcessor(Routine: TProcessorRoutine; Context: Pointer): LongWord;

implementation

uses
  Kernel.ProcessorSets,
  Kernel.Processors,
  Kernel.Threads,
  Kernel.Scheduler;

function RunOnEachProcessor(Routine: TProcessorRoutine; Context: Pointer): LongWord;
var
  Online: TProcessorSet;
  Saved: TProcessorSet;
  Index: LongInt;
  Tries: LongInt;
  Thread: PThreadControlBlock;
begin
  Result := 0;
  Thread := CurrentThread;
  Online := OnlineProcessorSet;
  Saved := ExchangeThreadAffinitySet(Thread, ProcessorSetOf(LongWord(NextProcessorInSet(Online, 0))));
  Index := NextProcessorInSet(Online, 0);
  while Index >= 0 do
  begin
    SetThreadAffinitySet(Thread, ProcessorSetOf(LongWord(Index)));
    Tries := 0;
    while (CurrentProcessorIndex <> LongWord(Index)) and (Tries < 100) do
    begin
      YieldExecution;
      Inc(Tries);
    end;
    if CurrentProcessorIndex = LongWord(Index) then
    begin
      Routine(LongWord(Index), Context);
      Inc(Result);
    end;
    Index := NextProcessorInSet(Online, LongWord(Index) + 1);
  end;
  SetThreadAffinitySet(Thread, Saved);
end;

end.
