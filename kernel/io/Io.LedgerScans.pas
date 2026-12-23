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
  The resource ledger's scans (docs/architecture/resource-ledger.md):
  what an owner holds among the kernel objects that have lists of
  their own, so they need no ledger entries: its kernel threads still
  running, its timers set, its deferred calls queued, its interrupt
  vectors and handlers on shared lines, and its heap blocks (counted
  by the heap per owner, Memory.KernelHeap).

  Passive level (the thread list's and the queues' spin locks are
  taken).
}
unit Io.LedgerScans;

{$mode objfpc}

interface

const
  MaximumScannedThreads = 8;
  ScannedThreadNameLength = 32;

type
  TLedgerScan = record
    HeapBlocks: LongInt;
    HeapBytes: QWord;
    ThreadCount: LongInt;
    { The first ones' names and identifiers. }
    ThreadNames: array[0..MaximumScannedThreads - 1] of array[0..ScannedThreadNameLength - 1] of Char;
    ThreadIds: array[0..MaximumScannedThreads - 1] of QWord;
    TimerCount: LongInt;
    FirstTimerRoutine: Pointer;
    DeferredCallCount: LongInt;
    FirstDeferredRoutine: Pointer;
    VectorCount: LongInt;
    FirstVector: LongInt;
    SharedHandlerCount: LongInt;
    FirstSharedGsi: LongInt;
  end;

procedure ScanLedgerOwner(Owner: LongWord; out Scan: TLedgerScan);
{ Everything but the heap: what is left after a removal that may still
  run the driver's code. }
function ScannedRunningCount(constref Scan: TLedgerScan): LongInt;

implementation

uses
  Runtime.Memory,
  Kernel.Threads,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.Interrupts,
  Memory.KernelHeap,
  Processes.Process,
  Processes.Thread,
  Io.InterruptRouting;

type
  PLedgerScan = ^TLedgerScan;
  TThreadSearch = record
    Owner: LongWord;
    Scan: PLedgerScan;
  end;
  PThreadSearch = ^TThreadSearch;

procedure VisitThread(Thread: PThread; Context: Pointer);
var
  Search: PThreadSearch;
  Slot: LongInt;
  Index: Integer;
begin
  Search := PThreadSearch(Context);
  if (Thread^.ControlBlock.LedgerOwner <> Search^.Owner) or
     (Thread^.ControlBlock.State = ThreadStateTerminated) then
    Exit;
  Slot := Search^.Scan^.ThreadCount;
  Inc(Search^.Scan^.ThreadCount);
  if Slot >= MaximumScannedThreads then
    Exit;
  Search^.Scan^.ThreadIds[Slot] := Thread^.ControlBlock.ThreadId;
  Index := 0;
  while (Index < ScannedThreadNameLength - 1) and (Index < ThreadNameLength) and
        (Thread^.ControlBlock.Name[Index] <> #0) do
  begin
    Search^.Scan^.ThreadNames[Slot][Index] := Thread^.ControlBlock.Name[Index];
    Inc(Index);
  end;
  Search^.Scan^.ThreadNames[Slot][Index] := #0;
end;

procedure ScanLedgerOwner(Owner: LongWord; out Scan: TLedgerScan);
var
  Search: TThreadSearch;
begin
  ZeroMemory(@Scan, SizeOf(Scan));
  KernelHeapUseOf(Owner, Scan.HeapBlocks, Scan.HeapBytes);
  if Owner = 0 then
    Exit;
  Search.Owner := Owner;
  Search.Scan := @Scan;
  VisitProcessThreads(SystemProcess, @VisitThread, @Search);
  Scan.TimerCount := CountSetTimersOf(Owner, Scan.FirstTimerRoutine);
  Scan.DeferredCallCount := CountQueuedDeferredCallsOf(Owner, Scan.FirstDeferredRoutine);
  Scan.VectorCount := CountInterruptVectorsOf(Owner, Scan.FirstVector);
  Scan.SharedHandlerCount := CountSharedLineHandlersOf(Owner, Scan.FirstSharedGsi);
end;

function ScannedRunningCount(constref Scan: TLedgerScan): LongInt;
begin
  Result := Scan.ThreadCount + Scan.TimerCount + Scan.DeferredCallCount + Scan.VectorCount +
    Scan.SharedHandlerCount;
end;

end.
