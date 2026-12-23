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
  The ledger part of /dev/devices (DevicePartLedger, Abi.Devices.inc):
  what a node's driver holds, by kind, with the checking mode's flags
  and what the check after its removal found; for root the entries as
  well, each with where it was taken (the first routine of its back
  trace outside the allocators, by name). The threads, timers, deferred
  calls and interrupt handlers found by the scans come first, as
  entries of their own; the table's after them
  (docs/architecture/resource-ledger.md).
}
unit Io.LedgerQueries;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.DeviceNodes;

procedure DescribeNodeLedger(Node: PDeviceNode; var Ledger: TAbiDeviceLedger; ShowAddresses: Boolean);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.LedgerTable,
  Io.LedgerScans,
  Io.LedgerReports,
  Io.ResourceLedger;

const
  { Scanned things listed as entries: the threads, a timer, a deferred
    call, an interrupt vector and a shared line. }
  MaximumScanEntries = MaximumScannedThreads + 4;

type
  TScanEntries = record
    Count: LongInt;
    Entries: array[0..MaximumScanEntries - 1] of TAbiDeviceLedgerEntry;
  end;

procedure AddKind(var Ledger: TAbiDeviceLedger; Kind: LongWord; Count: LongInt; Bytes: QWord);
begin
  if (Kind >= DeviceLedgerKindCount) or (Count <= 0) then
    Exit;
  Inc(Ledger.Kinds[Kind].Count, LongWord(Count));
  Inc(Ledger.Kinds[Kind].Bytes, Bytes);
end;

function TextStartsWith(Text, Start: PChar): Boolean;
var
  Index: PtrUInt;
begin
  Index := 0;
  while Start[Index] <> #0 do
  begin
    if Text[Index] <> Start[Index] then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

{ The routine that took an entry: the first frame of Trace outside the
  heap and the DMA service (which every allocation goes through). }
procedure DescribeTaker(constref Trace: array of QWord; out Where: QWord; Text: PChar; Capacity: PtrUInt);
var
  Index: Integer;
begin
  Where := 0;
  Text[0] := #0;
  for Index := 0 to High(Trace) do
  begin
    if Trace[Index] = 0 then
      Break;
    Where := Trace[Index];
    DescribeCodeAddress(Where, Text, Capacity);
    if not TextStartsWith(Text, 'Memory.KernelHeap.') and not TextStartsWith(Text, 'Io.Dma.') and
       not TextStartsWith(Text, 'Io.ResourceLedger.') then
      Exit;
  end;
end;

procedure AddScanEntry(var Scan: TScanEntries; Kind: LongWord; Key: QWord; Text: PChar; Where: QWord);
var
  Entry: ^TAbiDeviceLedgerEntry;
begin
  if Scan.Count >= MaximumScanEntries then
    Exit;
  Entry := @Scan.Entries[Scan.Count];
  ZeroMemory(Entry, SizeOf(Entry^));
  Entry^.Kind := Kind;
  Entry^.Key := Key;
  if Text <> nil then
    CopyText(@Entry^.Text[0], Text, SizeOf(Entry^.Text));
  if Where <> 0 then
  begin
    Entry^.Where := Where;
    DescribeCodeAddress(Where, @Entry^.WhereText[0], SizeOf(Entry^.WhereText));
  end;
  Inc(Scan.Count);
end;

procedure ListScanned(constref Found: TLedgerScan; out Scan: TScanEntries);
var
  Index: LongInt;
begin
  Scan.Count := 0;
  for Index := 0 to Found.ThreadCount - 1 do
    if Index < MaximumScannedThreads then
      AddScanEntry(Scan, DeviceLedgerThread, Found.ThreadIds[Index], @Found.ThreadNames[Index][0], 0);
  if Found.TimerCount > 0 then
    AddScanEntry(Scan, DeviceLedgerTimer, 0, 'timer', PtrUInt(Found.FirstTimerRoutine));
  if Found.DeferredCallCount > 0 then
    AddScanEntry(Scan, DeviceLedgerDeferredCall, 0, 'queued', PtrUInt(Found.FirstDeferredRoutine));
  if Found.VectorCount > 0 then
    AddScanEntry(Scan, DeviceLedgerInterrupt, QWord(Found.FirstVector), 'vector', 0);
  if Found.SharedHandlerCount > 0 then
    AddScanEntry(Scan, DeviceLedgerInterrupt, QWord(Found.FirstSharedGsi), 'shared line', 0);
end;

procedure CopyTableEntry(constref Taken: TLedgerEntry; out Entry: TAbiDeviceLedgerEntry);
begin
  ZeroMemory(@Entry, SizeOf(Entry));
  Entry.Kind := Taken.Kind;
  Entry.Key := Taken.Key;
  Entry.Size := Taken.Size;
  Entry.Time := Taken.Time;
  CopyText(@Entry.Text[0], @Taken.Text[0], SizeOf(Entry.Text));
  DescribeTaker(Taken.Trace, Entry.Where, @Entry.WhereText[0], SizeOf(Entry.WhereText));
end;

{ The page of entries after Ledger.AfterEntry: the scanned ones, then
  the table's. }
procedure ListEntries(Owner: LongWord; constref Scan: TScanEntries; var Ledger: TAbiDeviceLedger);
var
  Index: LongInt;
  Skip: LongInt;
  Taken: PLedgerEntry;
  Copied: LongInt;
  More: Boolean;
begin
  Ledger.Count := 0;
  Index := LongInt(Ledger.AfterEntry);
  while (Index < Scan.Count) and (Ledger.Count < DeviceLedgerPageSize) do
  begin
    Ledger.Entries[Ledger.Count] := Scan.Entries[Index];
    Inc(Ledger.Count);
    Inc(Index);
  end;
  Skip := LongInt(Ledger.AfterEntry) - Scan.Count;
  if Skip < 0 then
    Skip := 0;
  Taken := PLedgerEntry(AllocateKernelMemory(SizeOf(TLedgerEntry) * DeviceLedgerPageSize));
  if Taken = nil then
    Exit;
  Copied := CopyLedgerEntries(Owner, Skip, Taken, LongInt(DeviceLedgerPageSize - Ledger.Count), More);
  for Index := 0 to Copied - 1 do
  begin
    CopyTableEntry(Taken[Index], Ledger.Entries[Ledger.Count]);
    Inc(Ledger.Count);
  end;
  if More then
    Ledger.More := 1;
  FreeKernelMemory(Taken);
end;

procedure DescribeNodeLedger(Node: PDeviceNode; var Ledger: TAbiDeviceLedger; ShowAddresses: Boolean);
var
  Owner: LongWord;
  Totals: TLedgerTotals;
  Found: TLedgerScan;
  Scan: TScanEntries;
  Kind: LongWord;
begin
  Owner := Node^.Id;
  if LedgerOwnerIsChecked(Owner) then
    Ledger.Flags := Ledger.Flags or DeviceLedgerChecked;
  if LedgerRemovalWasChecked(Owner) then
    Ledger.Flags := Ledger.Flags or DeviceLedgerRemovalChecked;
  Ledger.LeakCount := LedgerLeakCountOf(Owner);
  Ledger.ViolationCount := LedgerViolationCountOf(Owner);
  CopyLedgerTotals(Owner, Totals);
  { Heap blocks are counted by the heap (the table has them only in
    checking mode): from the scan. }
  for Kind := 1 to DeviceLedgerKindCount - 1 do
    if Kind <> DeviceLedgerHeap then
      AddKind(Ledger, Kind, Totals[Kind].Count, Totals[Kind].Bytes);
  ScanLedgerOwner(Owner, Found);
  AddKind(Ledger, DeviceLedgerHeap, Found.HeapBlocks, Found.HeapBytes);
  AddKind(Ledger, DeviceLedgerThread, Found.ThreadCount, 0);
  AddKind(Ledger, DeviceLedgerTimer, Found.TimerCount, 0);
  AddKind(Ledger, DeviceLedgerDeferredCall, Found.DeferredCallCount, 0);
  AddKind(Ledger, DeviceLedgerInterrupt, Found.VectorCount + Found.SharedHandlerCount, 0);
  if not ShowAddresses then
    Exit;
  ListScanned(Found, Scan);
  ListEntries(Owner, Scan, Ledger);
end;

end.
