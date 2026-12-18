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
  getrusage (CallGetResourceUsage): what a process, one of its threads
  or the children it waited for used - processor time in user mode and
  in the kernel, the most memory resident at once, and the switches away
  from its threads.

  A process's times are its threads', the ended ones included
  (Processes.ProcessorClocks: the user part is estimated from the clock
  ticks and kept from going back). The children's are added to their
  parent when it waits for them (AddReapedChildUsage), with what their
  own waited-for children used, as POSIX's RUSAGE_CHILDREN and times()'
  tms_cutime want; the largest child's peak is kept.
}
unit Processes.ResourceUsage;

{$mode objfpc}

interface

uses
  Processes.Process;

function PerformGetResourceUsage(Who: Int64; UsageAddress: QWord): Int64;

{ Parent waited for Child, which has ended: Child's usage and its
  children's join Parent's children's. Caller holds Parent's Lock. }
procedure AddReapedChildUsage(Parent, Child: PProcess);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.Layout,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.ProcessorTime,
  Processes.Thread,
  Processes.AddressSpace,
  Processes.ProcessorClocks,
  Processes.UserAccess;

type
  TSwitchCount = record
    Voluntary: QWord;
    Involuntary: QWord;
  end;
  PSwitchCount = ^TSwitchCount;

procedure AddSwitchesOfThread(Thread: PThread; Context: Pointer);
var
  Count: PSwitchCount;
begin
  Count := PSwitchCount(Context);
  Inc(Count^.Voluntary, Thread^.ControlBlock.VoluntarySwitches);
  Inc(Count^.Involuntary, Thread^.ControlBlock.InvoluntarySwitches);
end;

procedure DescribeProcess(Process: PProcess; out Usage: TAbiResourceUsage);
var
  RunNanoseconds: QWord;
  Count: TSwitchCount;
  PreviousLevel: TPriorityLevel;
  SpaceUsage: TAddressSpaceUsage;
begin
  FillMemory(@Usage, SizeOf(Usage), 0);
  ReadProcessTimes(Process, RunNanoseconds, Usage.UserNanoseconds);
  if RunNanoseconds > Usage.UserNanoseconds then
    Usage.KernelNanoseconds := RunNanoseconds - Usage.UserNanoseconds;
  PreviousLevel := AcquireSpinLock(Process^.ThreadListLock);
  Count.Voluntary := Process^.EndedThreadVoluntarySwitches;
  Count.Involuntary := Process^.EndedThreadInvoluntarySwitches;
  ReleaseSpinLock(Process^.ThreadListLock, PreviousLevel);
  VisitProcessThreads(Process, @AddSwitchesOfThread, @Count);
  Usage.VoluntarySwitches := Count.Voluntary;
  Usage.InvoluntarySwitches := Count.Involuntary;
  if ReadPublishedSpaceUsage(Process^.AddressSpace, SpaceUsage) then
    Usage.PeakResidentBytes := SpaceUsage.PeakResidentPages * PageSize
  else
    Usage.PeakResidentBytes := Process^.FinalPeakResidentBytes;
end;

procedure DescribeCurrentThread(out Usage: TAbiResourceUsage);
var
  Thread: PThread;
  Times: TThreadTimes;
  SpaceUsage: TAddressSpaceUsage;
begin
  FillMemory(@Usage, SizeOf(Usage), 0);
  Thread := CurrentThreadObject;
  GetThreadTimes(@Thread^.ControlBlock, Times);
  SplitRunTime(Times, Usage.UserNanoseconds, Usage.KernelNanoseconds);
  Usage.VoluntarySwitches := Thread^.ControlBlock.VoluntarySwitches;
  Usage.InvoluntarySwitches := Thread^.ControlBlock.InvoluntarySwitches;
  { Memory is the process's: Linux gives the process's peak here too. }
  if ReadPublishedSpaceUsage(CurrentProcess^.AddressSpace, SpaceUsage) then
    Usage.PeakResidentBytes := SpaceUsage.PeakResidentPages * PageSize;
end;

procedure AddReapedChildUsage(Parent, Child: PProcess);
var
  Usage: TAbiResourceUsage;
  Total: ^TAbiResourceUsage;
begin
  DescribeProcess(Child, Usage);
  Total := @Parent^.Posix.ChildrenUsage;
  Inc(Total^.UserNanoseconds, Usage.UserNanoseconds + Child^.Posix.ChildrenUsage.UserNanoseconds);
  Inc(Total^.KernelNanoseconds, Usage.KernelNanoseconds + Child^.Posix.ChildrenUsage.KernelNanoseconds);
  Inc(Total^.VoluntarySwitches, Usage.VoluntarySwitches + Child^.Posix.ChildrenUsage.VoluntarySwitches);
  Inc(Total^.InvoluntarySwitches, Usage.InvoluntarySwitches + Child^.Posix.ChildrenUsage.InvoluntarySwitches);
  if Usage.PeakResidentBytes > Total^.PeakResidentBytes then
    Total^.PeakResidentBytes := Usage.PeakResidentBytes;
  if Child^.Posix.ChildrenUsage.PeakResidentBytes > Total^.PeakResidentBytes then
    Total^.PeakResidentBytes := Child^.Posix.ChildrenUsage.PeakResidentBytes;
end;

function PerformGetResourceUsage(Who: Int64; UsageAddress: QWord): Int64;
var
  Usage: TAbiResourceUsage;
  Process: PProcess;
begin
  Process := CurrentProcess;
  case Who of
    ResourceUsageSelf: DescribeProcess(Process, Usage);
    ResourceUsageThread: DescribeCurrentThread(Usage);
    ResourceUsageChildren:
      begin
        AcquireMutex(Process^.Lock);
        Usage := Process^.Posix.ChildrenUsage;
        ReleaseMutex(Process^.Lock);
      end;
  else
    Exit(-Int64(ErrorInvalidArgument));
  end;
  Result := -Int64(CopyToUser(UsageAddress, @Usage, SizeOf(Usage)));
end;

end.
