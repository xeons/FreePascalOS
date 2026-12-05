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
  System calls describing the processors (Kernel.ProcessorTopology):
  their layout (CallGetProcessorTopology), the memory nodes
  (CallGetNumaNodes) and every processor's times (CallListProcessorUsage,
  where TAbiSystemUsage has room for the first AbiRecordProcessorSlots
  only). Anyone may read them; each returns how many records there are,
  copying as many as fit.
}
unit Processes.TopologyCalls;

{$mode objfpc}

interface

function PerformGetProcessorTopology(Address: QWord; Capacity: QWord): Int64;
function PerformGetNumaNodes(Address: QWord; Capacity: QWord): Int64;
function PerformListProcessorUsage(Address: QWord; Capacity: QWord): Int64;
function PerformSetProcessorOnline(Index, Online: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Processors,
  Kernel.ProcessorTime,
  Kernel.ProcessorTopology,
  Kernel.Scheduler,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess;

function PerformSetProcessorOnline(Index, Online: QWord): Int64;
begin
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(-Int64(ErrorNotPermitted));
  if Index > High(LongWord) then
    Exit(-Int64(ErrorInvalidArgument));
  Result := -Int64(SetProcessorSchedulable(LongWord(Index), Online <> 0));
end;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

{ Capacity limited to what the kernel has, so the buffer stays small. }
function Limited(Capacity: QWord; Most: QWord): LongWord;
begin
  if Capacity > Most then
    Result := LongWord(Most)
  else
    Result := LongWord(Capacity);
end;

function PerformGetProcessorTopology(Address: QWord; Capacity: QWord): Int64;
var
  Records: PAbiProcessorTopology;
  Count: LongWord;
  Total: LongWord;
begin
  Count := Limited(Capacity, AbiMaximumProcessors);
  Records := nil;
  if Count > 0 then
  begin
    Records := PAbiProcessorTopology(AllocateZeroedKernelMemory(Count * SizeOf(TAbiProcessorTopology)));
    if Records = nil then
      Exit(Failure(ErrorOutOfMemory));
  end;
  Total := DescribeTopology(Records, Count);
  if Count > Total then
    Count := Total;
  Result := Total;
  if (Count > 0) and (CopyToUser(Address, Records, Count * SizeOf(TAbiProcessorTopology)) <> ErrorNone) then
    Result := Failure(ErrorBadAddress);
  if Records <> nil then
    FreeKernelMemory(Records);
end;

function PerformGetNumaNodes(Address: QWord; Capacity: QWord): Int64;
var
  Records: PAbiNumaNode;
  Count: LongWord;
  Total: LongWord;
begin
  Count := Limited(Capacity, AbiMaximumNumaNodes);
  Records := nil;
  if Count > 0 then
  begin
    Records := PAbiNumaNode(AllocateZeroedKernelMemory(Count * SizeOf(TAbiNumaNode)));
    if Records = nil then
      Exit(Failure(ErrorOutOfMemory));
  end;
  Total := DescribeNumaNodes(Records, Count);
  if Count > Total then
    Count := Total;
  Result := Total;
  if (Count > 0) and (CopyToUser(Address, Records, Count * SizeOf(TAbiNumaNode)) <> ErrorNone) then
    Result := Failure(ErrorBadAddress);
  if Records <> nil then
    FreeKernelMemory(Records);
end;

function PerformListProcessorUsage(Address: QWord; Capacity: QWord): Int64;
var
  Records: PAbiProcessorUsage;
  Count: LongWord;
  Index: LongWord;
  Processor: PProcessor;
begin
  Count := Limited(Capacity, ProcessorTotal);
  Result := ProcessorTotal;
  if Count = 0 then
    Exit;
  Records := PAbiProcessorUsage(AllocateZeroedKernelMemory(Count * SizeOf(TAbiProcessorUsage)));
  if Records = nil then
    Exit(Failure(ErrorOutOfMemory));
  Index := 0;
  while Index < Count do
  begin
    Processor := ProcessorByIndex(Index);
    if (Processor <> nil) and Processor^.IsOnline then
      Records[Index].Online := 1;
    GetProcessorTimes(Index, Records[Index].BusyNanoseconds, Records[Index].IdleNanoseconds);
    Inc(Index);
  end;
  if CopyToUser(Address, Records, Count * SizeOf(TAbiProcessorUsage)) <> ErrorNone then
    Result := Failure(ErrorBadAddress);
  FreeKernelMemory(Records);
end;

end.
