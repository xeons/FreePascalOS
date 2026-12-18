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
  System calls for processor affinity. A process's affinity mask (in its
  credentials, so children inherit it) says which processors its
  threads may run on; setting it moves every thread of the process
  (Kernel.Scheduler.SetThreadAffinitySet).

  Two tiers: CallGetAffinity and CallSetAffinity pass a QWord of the
  first 64 processors (what programs built before machines with more
  had used; every bit set means every processor), CallGetAffinitySet
  and CallSetAffinitySet a byte array of as many processors as the
  kernel runs (bit N of byte N div 8: processor N).
}
unit Processes.AffinityCalls;

{$mode objfpc}

interface

{ The mask of ProcessId (0: the caller), limited to the processors that
  run and to the first 63 (so it is never negative). }
function PerformGetAffinity(ProcessId: QWord): Int64;
function PerformSetAffinity(ProcessId: QWord; Mask: QWord): Int64;
{ The whole mask into or from the ByteCount bytes at Address (fewer
  bytes than the kernel's sets: the rest is given as zero / read as
  zero; more: the extra is zeroed / ignored). Both return the size of
  the kernel's sets in bytes. }
function PerformGetAffinitySet(ProcessId: QWord; Address: QWord; ByteCount: QWord): Int64;
function PerformSetAffinitySet(ProcessId: QWord; Address: QWord; ByteCount: QWord): Int64;
{ The same for one thread of the calling process (0: the caller). }
function PerformGetThreadAffinitySet(ThreadId: QWord; Address: QWord; ByteCount: QWord): Int64;
function PerformSetThreadAffinitySet(ThreadId: QWord; Address: QWord; ByteCount: QWord): Int64;
function PerformGetCurrentProcessor: Int64;

implementation

uses
  Abi.SystemCalls,
  Kernel.Mutex,
  Kernel.ProcessorSets,
  Kernel.Processors,
  Kernel.Scheduler,
  Processes.Process,
  Processes.Thread,
  Processes.Security,
  Processes.SecurityCalls,
  Processes.UserAccess,
  Objects.Manager;

const
  { Far more than any set the kernel will have. }
  MaximumAffinityBytes = 4096;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function GetMaskOf(ProcessId: QWord; out Mask: TProcessorSet): LongInt;
var
  Target: PProcess;
begin
  Target := ReferenceProcess(ProcessId);
  if Target = nil then
    Exit(ErrorNoSuchProcess);
  Mask := ProcessorSetAnd(Target^.Credentials.AffinityMask, OnlineProcessorSet);
  DereferenceObject(Target);
  Result := ErrorNone;
end;

function SetMaskOf(ProcessId: QWord; const Mask: TProcessorSet): LongInt;
var
  Target: PProcess;
begin
  if not ProcessorSetsIntersect(Mask, OnlineProcessorSet) then
    Exit(ErrorInvalidArgument);
  Target := ReferenceProcess(ProcessId);
  if Target = nil then
    Exit(ErrorNoSuchProcess);
  if not MayControlProcess(CurrentProcess, Target) then
  begin
    DereferenceObject(Target);
    Exit(ErrorNotPermitted);
  end;
  AcquireMutex(Target^.Lock);
  Target^.Credentials.AffinityMask := Mask;
  ReleaseMutex(Target^.Lock);
  SetProcessThreadAffinity(Target, Mask);
  DereferenceObject(Target);
  Result := ErrorNone;
end;

function PerformGetAffinity(ProcessId: QWord): Int64;
var
  Mask: TProcessorSet;
  Error: LongInt;
begin
  Error := GetMaskOf(ProcessId, Mask);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := Int64(ProcessorSetLowBits(Mask) and not (QWord(1) shl 63));
end;

function PerformSetAffinity(ProcessId: QWord; Mask: QWord): Int64;
begin
  Result := -Int64(SetMaskOf(ProcessId, ProcessorSetFromBits(Mask)));
end;

type
  TThreadSearch = record
    ThreadId: QWord;
    Found: PThread;
  end;
  PThreadSearch = ^TThreadSearch;

procedure FindThread(Thread: PThread; Context: Pointer);
var
  Search: PThreadSearch;
begin
  Search := PThreadSearch(Context);
  if (Search^.Found = nil) and Thread^.IsUserThread and (Thread^.ControlBlock.ThreadId = Search^.ThreadId) then
  begin
    ReferenceObject(Thread);
    Search^.Found := Thread;
  end;
end;

{ The thread of the calling process with that id (0: the caller),
  referenced; nil if there is none. }
function ReferenceOwnThread(ThreadId: QWord): PThread;
var
  Search: TThreadSearch;
begin
  if ThreadId = 0 then
  begin
    Result := CurrentThreadObject;
    ReferenceObject(Result);
    Exit;
  end;
  Search.ThreadId := ThreadId;
  Search.Found := nil;
  VisitProcessThreads(CurrentProcess, @FindThread, @Search);
  Result := Search.Found;
end;

{ Copies Mask into ByteCount bytes at Address (zeros past the kernel's
  set); returns the kernel's set size or minus an error. }
function CopyMaskOut(const Mask: TProcessorSet; Address: QWord; ByteCount: QWord): Int64;
var
  Copied: QWord;
  Zero: Byte;
  Offset: QWord;
begin
  if ByteCount > MaximumAffinityBytes then
    Exit(Failure(ErrorInvalidArgument));
  Copied := ByteCount;
  if Copied > SizeOf(Mask) then
    Copied := SizeOf(Mask);
  if (Copied > 0) and (CopyToUser(Address, @Mask, Copied) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  Zero := 0;
  Offset := Copied;
  while Offset < ByteCount do
  begin
    if CopyToUser(Address + Offset, @Zero, 1) <> ErrorNone then
      Exit(Failure(ErrorBadAddress));
    Inc(Offset);
  end;
  Result := SizeOf(Mask);
end;

function PerformGetThreadAffinitySet(ThreadId: QWord; Address: QWord; ByteCount: QWord): Int64;
var
  Thread: PThread;
  Mask: TProcessorSet;
begin
  Thread := ReferenceOwnThread(ThreadId);
  if Thread = nil then
    Exit(Failure(ErrorNoSuchProcess));
  Mask := ProcessorSetAnd(Thread^.ControlBlock.AffinityMask, OnlineProcessorSet);
  DereferenceObject(Thread);
  Result := CopyMaskOut(Mask, Address, ByteCount);
end;

function PerformSetThreadAffinitySet(ThreadId: QWord; Address: QWord; ByteCount: QWord): Int64;
var
  Thread: PThread;
  Mask: TProcessorSet;
  Copied: QWord;
begin
  Mask := EmptyProcessorSet;
  Copied := ByteCount;
  if Copied > SizeOf(Mask) then
    Copied := SizeOf(Mask);
  if (Copied > 0) and (CopyFromUser(@Mask, Address, Copied) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  if not ProcessorSetsIntersect(Mask, OnlineProcessorSet) then
    Exit(Failure(ErrorInvalidArgument));
  Thread := ReferenceOwnThread(ThreadId);
  if Thread = nil then
    Exit(Failure(ErrorNoSuchProcess));
  SetThreadAffinitySet(@Thread^.ControlBlock, Mask);
  DereferenceObject(Thread);
  Result := SizeOf(Mask);
end;

function PerformGetCurrentProcessor: Int64;
begin
  Result := CurrentProcessorIndexOrZero;
end;

function PerformGetAffinitySet(ProcessId: QWord; Address: QWord; ByteCount: QWord): Int64;
var
  Mask: TProcessorSet;
  Error: LongInt;
  Copied: QWord;
  Zero: Byte;
  Offset: QWord;
begin
  if ByteCount > MaximumAffinityBytes then
    Exit(Failure(ErrorInvalidArgument));
  Error := GetMaskOf(ProcessId, Mask);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Copied := ByteCount;
  if Copied > SizeOf(Mask) then
    Copied := SizeOf(Mask);
  if (Copied > 0) and (CopyToUser(Address, @Mask, Copied) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  Zero := 0;
  Offset := Copied;
  while Offset < ByteCount do
  begin
    if CopyToUser(Address + Offset, @Zero, 1) <> ErrorNone then
      Exit(Failure(ErrorBadAddress));
    Inc(Offset);
  end;
  Result := SizeOf(Mask);
end;

function PerformSetAffinitySet(ProcessId: QWord; Address: QWord; ByteCount: QWord): Int64;
var
  Mask: TProcessorSet;
  Copied: QWord;
  Error: LongInt;
begin
  Mask := EmptyProcessorSet;
  Copied := ByteCount;
  if Copied > SizeOf(Mask) then
    Copied := SizeOf(Mask);
  if (Copied > 0) and (CopyFromUser(@Mask, Address, Copied) <> ErrorNone) then
    Exit(Failure(ErrorBadAddress));
  Error := SetMaskOf(ProcessId, Mask);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := SizeOf(Mask);
end;

end.
