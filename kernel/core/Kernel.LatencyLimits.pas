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
  The processor latency limit (Linux 7.3.7's kernel/power/qos.c,
  cpu_latency_qos_*): requests that idle processors wake within so many
  microseconds, the smallest of them the system-wide limit (PM_QOS_MIN;
  PM_QOS_CPU_LATENCY_DEFAULT_VALUE, 2000 seconds, without any). The idle
  state choice (Kernel.IdleStates) enters no state whose exit latency is
  past it, as the cpuidle governors do with cpuidle_governor_latency_req
  (menu.c: none past it; state 0, the halt, when the limit is 0 or under
  the first deeper state's exit latency). A change of the limit wakes
  the other processors (wake_up_all_idle_cpus), which choose again.

  Requests are records of their owner's, added, updated and removed by
  it (cpu_latency_qos_add_request, _update_request, _remove_request);
  a negative value other than "default" is refused
  (cpu_latency_qos_value_invalid). Suspend to idle's deepest state
  ignores the limit, as cpuidle_enter_s2idle does.

  Not done: the /dev/cpu_dma_latency interface for programs, the
  per-processor device's resume latency (dev_pm_qos_raw_resume_latency
  of a CPU device: processors are no device nodes here) and the system
  wakeup latency (CONFIG_PM_QOS_CPU_SYSTEM_WAKEUP).
}
unit Kernel.LatencyLimits;

{$mode objfpc}

interface

const
  { PM_QOS_CPU_LATENCY_DEFAULT_VALUE: 2000 * USEC_PER_SEC. }
  ProcessorLatencyDefaultMicroseconds = 2000 * 1000 * 1000;
  { PM_QOS_DEFAULT_VALUE: an update to it gives the default back. }
  LatencyRequestDefault = -1;

type
  PProcessorLatencyRequest = ^TProcessorLatencyRequest;
  TProcessorLatencyRequest = record
    Microseconds: LongInt;
    Active: Boolean;
    Next: PProcessorLatencyRequest;
  end;

{ cpu_latency_qos_add_request: False (nothing done) for an invalid value
  or a request already added. Up to dispatch level. }
function AddProcessorLatencyRequest(var Request: TProcessorLatencyRequest; Microseconds: LongInt): Boolean;
procedure UpdateProcessorLatencyRequest(var Request: TProcessorLatencyRequest; Microseconds: LongInt);
procedure RemoveProcessorLatencyRequest(var Request: TProcessorLatencyRequest);
{ cpu_latency_qos_limit, in microseconds. }
function ProcessorLatencyLimitMicroseconds: LongInt;
{ The same in nanoseconds (cpuidle_governor_latency_req), for the idle
  loop: one atomic read. }
function ProcessorLatencyLimitNanoseconds: QWord;
{ How many requests there are. }
function ProcessorLatencyRequestCount: LongInt;

implementation

uses
  Runtime.Atomic,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Processors,
  Kernel.InterProcessor;

const
  NanosecondsPerMicrosecond = 1000;

var
  { Free when zero (LockIsFree): usable before anything ran. }
  Lock: TSpinLock;
  Requests: PProcessorLatencyRequest = nil;
  RequestCount: LongInt = 0;
  LimitMicroseconds: LongInt = ProcessorLatencyDefaultMicroseconds;
  LimitNanoseconds: PtrUInt = PtrUInt(QWord(ProcessorLatencyDefaultMicroseconds) * NanosecondsPerMicrosecond);

function TakeLock: TPriorityLevel;
begin
  Result := AcquireSpinLock(Lock);
end;

{ pm_qos_update_target's PM_QOS_MIN: the smallest request, the default
  without one. Lock held. True if the limit changed. }
function Recompute: Boolean;
var
  Request: PProcessorLatencyRequest;
  Smallest: LongInt;
begin
  Smallest := ProcessorLatencyDefaultMicroseconds;
  Request := Requests;
  while Request <> nil do
  begin
    if Request^.Microseconds < Smallest then
      Smallest := Request^.Microseconds;
    Request := Request^.Next;
  end;
  Result := Smallest <> LimitMicroseconds;
  LimitMicroseconds := Smallest;
  AtomicStore(LimitNanoseconds, PtrUInt(QWord(Smallest) * NanosecondsPerMicrosecond));
end;

{ wake_up_all_idle_cpus. }
procedure WakeOtherProcessors;
var
  Index: LongWord;
  Processor: PProcessor;
  Here: PProcessor;
begin
  Here := CurrentProcessor;
  Index := 0;
  while Index < ProcessorTotal do
  begin
    Processor := ProcessorByIndex(Index);
    if (Processor <> nil) and (Processor <> Here) then
      RequestDispatchOnProcessor(Processor);
    Inc(Index);
  end;
end;

{ cpu_latency_qos_value_invalid. }
function ValueIsInvalid(Microseconds: LongInt): Boolean;
begin
  Result := (Microseconds < 0) and (Microseconds <> LatencyRequestDefault);
end;

{ PM_QOS_DEFAULT_VALUE stands for the list's default. }
function ValueOf(Microseconds: LongInt): LongInt;
begin
  if Microseconds = LatencyRequestDefault then
    Result := ProcessorLatencyDefaultMicroseconds
  else
    Result := Microseconds;
end;

function AddProcessorLatencyRequest(var Request: TProcessorLatencyRequest; Microseconds: LongInt): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Changed: Boolean;
begin
  if ValueIsInvalid(Microseconds) then
    Exit(False);
  PreviousLevel := TakeLock;
  Result := not Request.Active;
  Changed := False;
  if Result then
  begin
    Request.Microseconds := ValueOf(Microseconds);
    Request.Active := True;
    Request.Next := Requests;
    Requests := @Request;
    Inc(RequestCount);
    Changed := Recompute;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if Changed then
    WakeOtherProcessors;
end;

procedure UpdateProcessorLatencyRequest(var Request: TProcessorLatencyRequest; Microseconds: LongInt);
var
  PreviousLevel: TPriorityLevel;
  Changed: Boolean;
begin
  if ValueIsInvalid(Microseconds) then
    Exit;
  PreviousLevel := TakeLock;
  Changed := False;
  if Request.Active and (Request.Microseconds <> ValueOf(Microseconds)) then
  begin
    Request.Microseconds := ValueOf(Microseconds);
    Changed := Recompute;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if Changed then
    WakeOtherProcessors;
end;

procedure RemoveProcessorLatencyRequest(var Request: TProcessorLatencyRequest);
var
  PreviousLevel: TPriorityLevel;
  Changed: Boolean;
  Link: ^PProcessorLatencyRequest;
begin
  PreviousLevel := TakeLock;
  Changed := False;
  if Request.Active then
  begin
    Link := @Requests;
    while (Link^ <> nil) and (Link^ <> @Request) do
      Link := @Link^^.Next;
    if Link^ <> nil then
    begin
      Link^ := Request.Next;
      Dec(RequestCount);
    end;
    Request.Active := False;
    Request.Next := nil;
    Changed := Recompute;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if Changed then
    WakeOtherProcessors;
end;

function ProcessorLatencyLimitMicroseconds: LongInt;
begin
  Result := LimitMicroseconds;
end;

function ProcessorLatencyLimitNanoseconds: QWord;
begin
  Result := QWord(AtomicLoad(LimitNanoseconds));
end;

function ProcessorLatencyRequestCount: LongInt;
begin
  Result := RequestCount;
end;

end.
