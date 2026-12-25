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
  Reclaiming what a driver left (docs/architecture/resource-ledger.md,
  "Reclaiming"; the design's "Hot swap", 1): after a driver's stop and
  remove both returned in time, what the ledger still finds of the node
  is a leak, logged by the check after removal, and freed here where
  freeing it cannot hurt: the driver no longer runs for the node (its
  interrupts are disconnected, its timers cancelled, its calls
  returned), so nothing of the driver's can touch it any more.

  Freed: kernel memory blocks (the entries checking mode keeps; without
  it the heap only counts them), firmware buffers, device memory
  mappings, and interrupt vectors still connected for the node. Kept,
  and said so: DMA buffers and mappings (the device's IOMMU domain or
  its uncached mapping is the driver's record, not the ledger's),
  threads (a running thread cannot be taken away), class registrations
  (the class frameworks' own records). A node whose stop or remove
  missed its deadline is never reclaimed.
}
unit Io.LedgerReclaim;

{$mode objfpc}

interface

{ Frees what can be freed of Owner's; how many things were freed. }
function ReclaimLedgerOwner(Owner: LongWord): LongWord;
{ Recovery's fence for a driver that may still be running (it faulted,
  or its stop did not return): Owner's device memory mappings are
  switched to the fence page (Memory.DeviceMapping.FenceDeviceMemory)
  rather than unmapped, so its stale pointers neither fault nor reach
  the device; how many were. Passive level. }
function FenceLedgerDeviceMemory(Owner: LongWord): LongWord;

implementation

uses
  Abi.SystemCalls,
  Kernel.Interrupts,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Io.LedgerTable,
  Io.ResourceLedger,
  Io.DeviceNodes,
  Debug.Output;

const
  Batch = 16;

function ReclaimEntry(constref Entry: TLedgerEntry): Boolean;
begin
  Result := True;
  case Entry.Kind of
    DeviceLedgerHeap, DeviceLedgerFirmware:
      FreeKernelMemory(Pointer(PtrUInt(Entry.Key)));
    DeviceLedgerDeviceMemory:
      UnmapDeviceMemory(Pointer(PtrUInt(Entry.Key)), Entry.Size);
  else
    Result := False;
  end;
end;

function ReclaimVectors(Owner: LongWord): LongWord;
var
  First: LongInt;
begin
  Result := 0;
  while CountInterruptVectorsOf(Owner, First) > 0 do
  begin
    UnregisterInterruptHandler(Byte(First));
    WaitForInterruptHandler(Byte(First));
    Inc(Result);
  end;
end;

function ReclaimLedgerOwner(Owner: LongWord): LongWord;
var
  Entries: array[0..Batch - 1] of TLedgerEntry;
  Count: LongInt;
  Index: LongInt;
  Skip: LongInt;
  More: Boolean;
  Freed: Boolean;
  Previous: TLedgerOwner;
  Node: PDeviceNode;
begin
  Result := 0;
  if Owner = LedgerOwnerKernel then
    Exit;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Skip := 0;
  repeat
    Count := CopyLedgerEntries(Owner, Skip, @Entries[0], Batch, More);
    Freed := False;
    for Index := 0 to Count - 1 do
      if ReclaimEntry(Entries[Index]) then
      begin
        Inc(Result);
        Freed := True;
      end
      else
        Inc(Skip);
    { Freeing changes the list: read it again from where the kept ones
      end. }
  until (Count = 0) or (not More and not Freed);
  Inc(Result, ReclaimVectors(Owner));
  LeaveLedgerOwner(Previous);
  if Result = 0 then
    Exit;
  Node := FindDeviceNode(Owner);
  DebugBeginMessage;
  DebugWriteTag('ledger');
  if Node <> nil then
    DebugWrite(@Node^.Location[0])
  else
    DebugWriteDecimal(Owner);
  DebugWrite(': reclaimed ');
  DebugWriteDecimal(Result);
  DebugWriteLine(' of what its driver left');
  DebugEndMessage;
end;

function FenceLedgerDeviceMemory(Owner: LongWord): LongWord;
var
  Entries: array[0..Batch - 1] of TLedgerEntry;
  Count: LongInt;
  Index: LongInt;
  Skip: LongInt;
  More: Boolean;
  Fenced: Boolean;
  Previous: TLedgerOwner;
  Node: PDeviceNode;
begin
  Result := 0;
  if Owner = LedgerOwnerKernel then
    Exit;
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  Skip := 0;
  repeat
    Count := CopyLedgerEntries(Owner, Skip, @Entries[0], Batch, More);
    Fenced := False;
    for Index := 0 to Count - 1 do
      if (Entries[Index].Kind = DeviceLedgerDeviceMemory) and
         FenceDeviceMemory(Pointer(PtrUInt(Entries[Index].Key)), Entries[Index].Size) then
      begin
        Inc(Result);
        Fenced := True;
      end
      else
        Inc(Skip);
  until (Count = 0) or (not More and not Fenced);
  LeaveLedgerOwner(Previous);
  if Result = 0 then
    Exit;
  Node := FindDeviceNode(Owner);
  DebugBeginMessage;
  DebugWriteTag('ledger');
  if Node <> nil then
    DebugWrite(@Node^.Location[0])
  else
    DebugWriteDecimal(Owner);
  DebugWrite(': ');
  DebugWriteDecimal(Result);
  DebugWriteLine(' register mappings switched to the fence page');
  DebugEndMessage;
end;

end.
