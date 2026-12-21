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
  heaptrc for FreePascalOS: what -gh (and Lazarus's "Use heaptrc") puts
  first in a program, with Free Pascal's heaptrc interface, reporting the
  memory a program leaves unfreed when it ends.

  Free Pascal's own heaptrc gives every block a header and must be the
  first memory manager the program has. Here the runtime library lives
  in libsystem.so, whose heap is in use before any unit of the program
  starts, so blocks cannot get headers: this memory manager sits in
  front of the one there was and keeps a table of the blocks allocated
  since it started (address, size and where it was allocated). Blocks
  it never saw are freed and resized as they always were. When the
  program ends, it writes heaptrc's summary (blocks allocated, freed,
  unfreed) and the call trace of each unfreed block, to standard error
  or the file SetHeapTraceOutput named.

  Damaged and doubly freed memory are the system's heap checks' job
  (HEAP_CHECKS, rtl/fpc/sysheapcheck.inc), which see every block from
  the start.
}
unit heaptrc;

{$mode objfpc}
{$inline on}

interface

procedure DumpHeap;
procedure DumpHeap(SkipIfNoLeaks: Boolean);

type
  tFillExtraInfoProc = procedure(p: pointer);
  tdisplayextrainfoProc = procedure(var ptext: text; p: pointer);

{ Kept for programs that call it; there is no room for extra
  information in the blocks here. }
procedure SetHeapExtraInfo(size: ptruint; fillproc: tfillextrainfoproc; displayproc: tdisplayextrainfoproc);
{ The report goes to file Name (or ATextOutput) instead of standard
  error. }
procedure SetHeapTraceOutput(const name: string); overload;
procedure SetHeapTraceOutput(var ATextOutput: Text); overload;
{ Whether p is a block allocated since heaptrc started (an error report
  if not, when HaltOnError). }
procedure CheckPointer(p: pointer);

const
  tracesize = 8;
  useheaptrace: boolean = true;
  quicktrace: boolean = true;
  HaltOnError: boolean = true;
  { Ends the program with exit code 203 when it left blocks unfreed. }
  HaltOnNotReleased: boolean = false;
  keepreleased: boolean = false;
  add_tail: boolean = true;
  tail_size: longint = sizeof(ptruint);
  usecrc: boolean = true;
  printleakedblock: boolean = false;
  printfaultyblock: boolean = false;
  maxprintedblocklength: integer = 128;
  GlobalSkipIfNoLeaks: Boolean = False;

implementation

type
  { A block of the table: its address (nil: an empty slot; Removed: one
    that was freed), size and where it was allocated. }
  TTracedBlock = record
    Address: Pointer;
    Size: PtrUInt;
    Calls: array[1..tracesize] of CodePointer;
  end;
  PTracedBlock = ^TTracedBlock;

const
  Removed = Pointer(1);
  InitialCapacity = 4096;

var
  PreviousManager: TMemoryManager;
  Installed: Boolean = False;
  Blocks: PTracedBlock = nil;
  Capacity: PtrUInt = 0;
  Used: PtrUInt = 0;
  Occupied: PtrUInt = 0;
  AllocatedCount, FreedCount: PtrUInt;
  AllocatedBytes, FreedBytes: QWord;
  Lock: LongInt = 0;
  OutputName: ShortString = '';
  OutputText: ^Text = nil;

procedure Acquire; inline;
begin
  while InterlockedCompareExchange(Lock, 1, 0) <> 0 do
    ThreadSwitch;
end;

procedure Release; inline;
begin
  InterlockedExchange(Lock, 0);
end;

function SlotOf(Address: Pointer): PtrUInt; inline;
begin
  Result := (PtrUInt(Address) shr 4) * 2654435761 mod Capacity;
end;

{ The table twice as large, with only the blocks that are allocated
  (the previous manager's memory: the table is never traced). }
procedure Grow;
var
  Old: PTracedBlock;
  OldCapacity, Index, Slot: PtrUInt;
begin
  Old := Blocks;
  OldCapacity := Capacity;
  if Capacity = 0 then
    Capacity := InitialCapacity
  else
    Capacity := Capacity * 2;
  Blocks := PreviousManager.AllocMem(Capacity * SizeOf(TTracedBlock));
  Used := 0;
  Occupied := 0;
  if Old = nil then
    Exit;
  for Index := 0 to OldCapacity - 1 do { unsigned-loop: OldCapacity > 0 when Old <> nil }
    if (Old[Index].Address <> nil) and (Old[Index].Address <> Removed) then
    begin
      Slot := SlotOf(Old[Index].Address);
      while Blocks[Slot].Address <> nil do
        Slot := (Slot + 1) mod Capacity;
      Blocks[Slot] := Old[Index];
      Inc(Used);
      Inc(Occupied);
    end;
  PreviousManager.FreeMem(Old);
end;

function FindBlock(Address: Pointer): PTracedBlock;
var
  Slot: PtrUInt;
begin
  Result := nil;
  if Capacity = 0 then
    Exit;
  Slot := SlotOf(Address);
  while Blocks[Slot].Address <> nil do
  begin
    if Blocks[Slot].Address = Address then
      Exit(@Blocks[Slot]);
    Slot := (Slot + 1) mod Capacity;
  end;
end;

{ Records a new block, with the frames of the code that allocated it
  (Frame: the caller of the memory manager's entry). }
procedure AddBlock(Address: Pointer; Size: PtrUInt; Frame: Pointer);
var
  Slot, Index: PtrUInt;
  Caller: CodePointer;
begin
  if Address = nil then
    Exit;
  if (Occupied + 1) * 2 > Capacity then
    Grow;
  Slot := SlotOf(Address);
  while (Blocks[Slot].Address <> nil) and (Blocks[Slot].Address <> Removed) do
    Slot := (Slot + 1) mod Capacity;
  if Blocks[Slot].Address = nil then
    Inc(Occupied);
  Blocks[Slot].Address := Address;
  Blocks[Slot].Size := Size;
  FillChar(Blocks[Slot].Calls, SizeOf(Blocks[Slot].Calls), 0);
  for Index := 1 to tracesize do
  begin
    if Frame = nil then
      Break;
    Caller := get_caller_addr(Frame);
    if Caller = nil then
      Break;
    Blocks[Slot].Calls[Index] := Caller;
    Frame := get_caller_frame(Frame);
  end;
  Inc(Used);
  Inc(AllocatedCount);
  Inc(AllocatedBytes, Size);
end;

{ Forgets a block (True if it was one allocated since heaptrc began). }
function RemoveBlock(Address: Pointer): Boolean;
var
  Block: PTracedBlock;
begin
  Block := FindBlock(Address);
  Result := Block <> nil;
  if not Result then
    Exit;
  Inc(FreedCount);
  Inc(FreedBytes, Block^.Size);
  Block^.Address := Removed;
  Dec(Used);
end;

function TraceGetMem(Size: PtrUInt): Pointer;
begin
  Result := PreviousManager.GetMem(Size);
  Acquire;
  AddBlock(Result, Size, get_frame);
  Release;
end;

function TraceAllocMem(Size: PtrUInt): Pointer;
begin
  Result := PreviousManager.AllocMem(Size);
  Acquire;
  AddBlock(Result, Size, get_frame);
  Release;
end;

function TraceFreeMem(P: Pointer): PtrUInt;
begin
  Acquire;
  RemoveBlock(P);
  Release;
  Result := PreviousManager.FreeMem(P);
end;

function TraceFreeMemSize(P: Pointer; Size: PtrUInt): PtrUInt;
begin
  Acquire;
  RemoveBlock(P);
  Release;
  Result := PreviousManager.FreeMemSize(P, Size);
end;

function TraceReAllocMem(var P: Pointer; Size: PtrUInt): Pointer;
var
  Known: Boolean;
  Old: Pointer;
begin
  Old := P;
  Acquire;
  Known := (Old <> nil) and (FindBlock(Old) <> nil);
  Release;
  Result := PreviousManager.ReAllocMem(P, Size);
  { A block heaptrc never saw stays one it does not trace. }
  if (Old <> nil) and not Known then
    Exit;
  Acquire;
  if Old <> nil then
    RemoveBlock(Old);
  if (Result <> nil) and (Size > 0) then
    AddBlock(Result, Size, get_frame);
  Release;
end;

function TraceMemSize(P: Pointer): PtrUInt;
begin
  Result := PreviousManager.MemSize(P);
end;

const
  TracingManager: TMemoryManager = (
    NeedLock: False;
    GetMem: @TraceGetMem;
    FreeMem: @TraceFreeMem;
    FreeMemSize: @TraceFreeMemSize;
    AllocMem: @TraceAllocMem;
    ReAllocMem: @TraceReAllocMem;
    MemSize: @TraceMemSize;
    InitThread: nil;
    DoneThread: nil;
    RelocateHeap: nil;
    GetHeapStatus: nil;
    GetFPCHeapStatus: nil);

procedure SetHeapExtraInfo(size: ptruint; fillproc: tfillextrainfoproc; displayproc: tdisplayextrainfoproc);
begin
end;

procedure SetHeapTraceOutput(const name: string);
begin
  OutputName := name;
  OutputText := nil;
end;

procedure SetHeapTraceOutput(var ATextOutput: Text);
begin
  OutputText := @ATextOutput;
  OutputName := '';
end;

procedure CheckPointer(p: pointer);
var
  Known: Boolean;
begin
  if (p = nil) or not Installed then
    Exit;
  Acquire;
  Known := FindBlock(p) <> nil;
  Release;
  if not Known and HaltOnError then
  begin
    WriteLn(StdErr, 'heaptrc: pointer $', HexStr(p), ' is not a block allocated since heaptrc started');
    RunError(204);
  end;
end;

procedure WriteReport(var Output: Text; SkipIfNoLeaks: Boolean);
var
  Index, Call: PtrUInt;
  Unfreed: PtrUInt;
  UnfreedBytes: QWord;
begin
  Unfreed := 0;
  UnfreedBytes := 0;
  if Capacity > 0 then
    for Index := 0 to Capacity - 1 do
      if (Blocks[Index].Address <> nil) and (Blocks[Index].Address <> Removed) then
      begin
        Inc(Unfreed);
      Inc(UnfreedBytes, Blocks[Index].Size);
    end;
  if SkipIfNoLeaks and (Unfreed = 0) then
    Exit;
  WriteLn(Output, 'Heap dump by heaptrc unit of "', ParamStr(0), '"');
  WriteLn(Output, AllocatedCount, ' memory blocks allocated : ', AllocatedBytes);
  WriteLn(Output, FreedCount, ' memory blocks freed     : ', FreedBytes);
  WriteLn(Output, Unfreed, ' unfreed memory blocks : ', UnfreedBytes);
  WriteLn(Output, '(blocks allocated before heaptrc started, in libraries'' initialization, are not counted)');
  if Capacity > 0 then
    for Index := 0 to Capacity - 1 do
      if (Blocks[Index].Address <> nil) and (Blocks[Index].Address <> Removed) then
      begin
        WriteLn(Output, 'Call trace for block $', HexStr(Blocks[Index].Address), ' size ', Blocks[Index].Size);
      for Call := 1 to tracesize do
        if Blocks[Index].Calls[Call] <> nil then
          WriteLn(Output, BackTraceStrFunc(Blocks[Index].Calls[Call]));
    end;
end;

procedure DumpHeap(SkipIfNoLeaks: Boolean);
var
  ReportFile: Text;
begin
  if not Installed or (Capacity = 0) then
    Exit;
  { Writing allocates: the report is made with the previous manager. }
  SetMemoryManager(PreviousManager);
  try
    if OutputText <> nil then
      WriteReport(OutputText^, SkipIfNoLeaks)
    else if OutputName <> '' then
    begin
      Assign(ReportFile, OutputName);
      {$I-}
      Rewrite(ReportFile);
      {$I+}
      if IOResult = 0 then
      begin
        WriteReport(ReportFile, SkipIfNoLeaks);
        Close(ReportFile);
      end;
    end
    else
      WriteReport(StdErr, SkipIfNoLeaks);
  finally
    if Installed then
      SetMemoryManager(TracingManager);
  end;
end;

procedure DumpHeap;
begin
  DumpHeap(GlobalSkipIfNoLeaks);
end;

procedure Install;
begin
  GetMemoryManager(PreviousManager);
  TracingManager.InitThread := PreviousManager.InitThread;
  TracingManager.DoneThread := PreviousManager.DoneThread;
  TracingManager.RelocateHeap := PreviousManager.RelocateHeap;
  TracingManager.GetHeapStatus := PreviousManager.GetHeapStatus;
  TracingManager.GetFPCHeapStatus := PreviousManager.GetFPCHeapStatus;
  Acquire;
  Grow;
  Release;
  SetMemoryManager(TracingManager);
  Installed := True;
end;

procedure Uninstall;
var
  Unfreed: Boolean;
  Index: PtrUInt;
begin
  if not Installed then
    Exit;
  Unfreed := False;
  if Capacity > 0 then
    for Index := 0 to Capacity - 1 do
      if (Blocks[Index].Address <> nil) and (Blocks[Index].Address <> Removed) then
        Unfreed := True;
  DumpHeap(GlobalSkipIfNoLeaks);
  Installed := False;
  SetMemoryManager(PreviousManager);
  if Unfreed and HaltOnNotReleased then
    ExitCode := 203;
end;

initialization
  if useheaptrace then
    Install;

finalization
  Uninstall;

end.
