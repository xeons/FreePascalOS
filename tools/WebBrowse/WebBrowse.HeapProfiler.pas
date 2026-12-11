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
  Where the page thread's live memory was allocated (webbrowse
  --heap-profile): a memory manager over the RTL's samples one
  allocation of the page thread per SampleBytes allocated (every large
  one), keeping its stack (the frame pointers, as WebBrowse.Sampler
  walks them) until the block is freed by any thread. At the end the
  live samples are summed by the program's function that asked for the
  memory and by the first function above the shared containers and
  helpers, each weighed by the bytes it stands for.
}
unit WebBrowse.HeapProfiler;

{$mode objfpc}
{$H+}

interface

procedure StartHeapProfiler;
{ Prints the Top places each way and stops sampling. }
procedure StopHeapProfiler(Top: Integer);

implementation

uses
  SysUtils,
  Classes,
  WebBrowse.Sampler;

const
  SampleBytes = 32768;
  SampleDepth = 20;
  TableCapacity = 1 shl 20;

type
  TLiveSample = record
    Block: Pointer;
    Weight: PtrUInt;
    Depth: Integer;
    Addresses: array[0..SampleDepth - 1] of CodePointer;
  end;

var
  Previous: TMemoryManager;
  Table: array of TLiveSample;
  Lock: TRTLCriticalSection;
  PageThread: TThreadID;
  StackLow, StackHigh: PtrUInt;
  Allocated: PtrUInt;
  Active: Boolean;
  InHook: Boolean;

function SlotOf(Block: Pointer): PtrUInt; inline;
begin
  Result := (PtrUInt(Block) shr 4) * 2654435761 and (TableCapacity - 1);
end;

procedure Forget(Block: Pointer);
var
  Slot, Next, Home: PtrUInt;
begin
  if Block = nil then
    Exit;
  EnterCriticalSection(Lock);
  Slot := SlotOf(Block);
  while (Table[Slot].Block <> nil) and (Table[Slot].Block <> Block) do
    Slot := (Slot + 1) and (TableCapacity - 1);
  if Table[Slot].Block = Block then
  begin
    { Backward shift deletion keeps the probe chains whole. }
    Table[Slot].Block := nil;
    Next := (Slot + 1) and (TableCapacity - 1);
    while Table[Next].Block <> nil do
    begin
      Home := SlotOf(Table[Next].Block);
      if ((Next - Home) and (TableCapacity - 1)) >= ((Next - Slot) and (TableCapacity - 1)) then
      begin
        Table[Slot] := Table[Next];
        Table[Next].Block := nil;
        Slot := Next;
      end;
      Next := (Next + 1) and (TableCapacity - 1);
    end;
  end;
  LeaveCriticalSection(Lock);
end;

procedure Note(Block: Pointer; Size: PtrUInt);
var
  Before: PtrUInt;
  Weight, Slot, Frame, Last: PtrUInt;
  Depth: Integer;
begin
  if (Block = nil) or not Active or (GetCurrentThreadId <> PageThread) or InHook then
    Exit;
  Before := Allocated;
  Inc(Allocated, Size);
  Weight := (Allocated div SampleBytes - Before div SampleBytes) * SampleBytes;
  if Size >= SampleBytes then
    Weight := Size;
  if Weight = 0 then
    Exit;
  InHook := True;
  EnterCriticalSection(Lock);
  Slot := SlotOf(Block);
  while Table[Slot].Block <> nil do
    Slot := (Slot + 1) and (TableCapacity - 1);
  Table[Slot].Block := Block;
  Table[Slot].Weight := Weight;
  Depth := 0;
  Frame := PtrUInt(get_frame);
  Last := 0;
  while (Depth < SampleDepth) and (Frame >= StackLow) and (Frame + 16 <= StackHigh) and (Frame > Last) and
    (Frame and 7 = 0) do
  begin
    Table[Slot].Addresses[Depth] := PCodePointer(Frame + 8)^;
    Inc(Depth);
    Last := Frame;
    Frame := PPtrUInt(Frame)^;
  end;
  Table[Slot].Depth := Depth;
  LeaveCriticalSection(Lock);
  InHook := False;
end;

function HookGetMem(Size: PtrUInt): Pointer;
begin
  Result := Previous.GetMem(Size);
  Note(Result, Size);
end;

function HookFreeMem(Block: Pointer): PtrUInt;
begin
  Forget(Block);
  Result := Previous.FreeMem(Block);
end;

function HookFreeMemSize(Block: Pointer; Size: PtrUInt): PtrUInt;
begin
  Forget(Block);
  Result := Previous.FreeMemSize(Block, Size);
end;

function HookAllocMem(Size: PtrUInt): Pointer;
begin
  Result := Previous.AllocMem(Size);
  Note(Result, Size);
end;

function HookReAllocMem(var Block: Pointer; Size: PtrUInt): Pointer;
begin
  Forget(Block);
  Result := Previous.ReAllocMem(Block, Size);
  Note(Result, Size);
end;

procedure StartHeapProfiler;
var
  Hooks: TMemoryManager;
begin
  InitCriticalSection(Lock);
  SetLength(Table, TableCapacity);
  PageThread := GetCurrentThreadId;
  StackLow := PtrUInt(StackBottom);
  StackHigh := PtrUInt(StackBottom) + PtrUInt(StackLength);
  GetMemoryManager(Previous);
  Hooks := Previous;
  Hooks.GetMem := @HookGetMem;
  Hooks.FreeMem := @HookFreeMem;
  Hooks.FreeMemSize := @HookFreeMemSize;
  Hooks.AllocMem := @HookAllocMem;
  Hooks.ReAllocMem := @HookReAllocMem;
  SetMemoryManager(Hooks);
  Active := True;
end;

{ Memory helpers whose callers are the interesting place. }
function IsHelper(const Name: string): Boolean;
begin
  Result := (Pos('.pas: ', Name) = 0) or (Pos('Classes', Name) = 1) or (Pos('heap.inc', Name) > 0) or
    (Pos('Contnrs', Name) = 1) or (Pos('fgl.pp', Name) > 0);
end;

procedure Add(List: TStringList; const Name: string; Weight: PtrUInt);
var
  Index: Integer;
begin
  Index := List.IndexOf(Name);
  if Index < 0 then
    Index := List.AddObject(Name, nil);
  List.Objects[Index] := TObject(PtrUInt(List.Objects[Index]) + Weight);
end;

procedure Print(const Title: string; List: TStringList; Total: PtrUInt; Top: Integer);
var
  Index: Integer;
  Pairs: TStringList;
begin
  Pairs := TStringList.Create;
  try
    for Index := 0 to List.Count - 1 do
      Pairs.Add(Format('%.12d', [PtrUInt(List.Objects[Index])]) + #9 + List[Index]);
    Pairs.Sort;
    WriteLn(Title);
    for Index := Pairs.Count - 1 downto Pairs.Count - Top do
    begin
      if Index < 0 then
        Break;
      WriteLn(Format('  %8d kB  %s', [StrToInt64(Copy(Pairs[Index], 1, 12)) div 1024,
        Copy(Pairs[Index], 14, MaxInt)]));
    end;
  finally
    Pairs.Free;
  end;
end;

procedure StopHeapProfiler(Top: Integer);
var
  Owners, Callers: TStringList;
  Index, Frame, First: Integer;
  Total: PtrUInt;
  Name, Chain: string;
  Samples: array of TLiveSample;
begin
  if not Active then
    Exit;
  Active := False;
  SetMemoryManager(Previous);
  Samples := nil;
  for Index := 0 to TableCapacity - 1 do
    if Table[Index].Block <> nil then
    begin
      SetLength(Samples, Length(Samples) + 1);
      Samples[High(Samples)] := Table[Index];
    end;
  Table := nil;
  Owners := TStringList.Create;
  Callers := TStringList.Create;
  Owners.Sorted := True;
  Callers.Sorted := True;
  Total := 0;
  try
    for Index := 0 to High(Samples) do
    begin
      Inc(Total, Samples[Index].Weight);
      First := -1;
      for Frame := 0 to Samples[Index].Depth - 1 do
        if not IsHelper(FunctionNameAt(Samples[Index].Addresses[Frame])) then
        begin
          First := Frame;
          Break;
        end;
      if First < 0 then
      begin
        Add(Owners, '(no program frame)', Samples[Index].Weight);
        Continue;
      end;
      Name := FunctionNameAt(Samples[Index].Addresses[First]);
      Add(Owners, Name, Samples[Index].Weight);
      Chain := Name;
      for Frame := First + 1 to First + 2 do
        if Frame < Samples[Index].Depth then
          Chain := Chain + ' < ' + FunctionNameAt(Samples[Index].Addresses[Frame]);
      Add(Callers, Chain, Samples[Index].Weight);
    end;
    WriteLn(Format('heap profile: %d kB live in %d samples (one per %d bytes allocated on the page thread)',
      [Total div 1024, Length(Samples), SampleBytes]));
    Print('allocated by:', Owners, Total, Top);
    Print('allocated by, with callers:', Callers, Total, Top);
  finally
    Owners.Free;
    Callers.Free;
  end;
end;

end.
