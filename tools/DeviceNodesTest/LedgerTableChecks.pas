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
  Checks of the resource ledger's table (Io.LedgerTable;
  docs/architecture/resource-ledger.md): entries found by kind and key,
  each owner's list and totals, giving back by the owner, by another
  owner and twice, handing over, a full table, and the verdict on a
  release by another owner.
}
unit LedgerTableChecks;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  DeviceTreeNodeChecks;

procedure TestLedgerTable(Check: TCheckRoutine);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Io.LedgerTable;

procedure TestLedgerTable(Check: TCheckRoutine);
const
  Capacity = 64;
  FirmwareKey = QWord($FFFF800000100000);
var
  Table: TLedgerTable;
  Entries: array[0..Capacity - 1] of TLedgerEntry;
  Trace: array[0..LedgerTraceDepth - 1] of QWord;
  Taken: TLedgerEntry;
  Totals: TLedgerTotals;
  Index: LongInt;
  Count: LongInt;
  Key: QWord;
begin
  InitializeLedgerTable(Table, @Entries[0], Capacity);
  Check(FirstLedgerEntryOf(Table, 7) = LedgerNoEntry, 'ledger: a new table has nothing of owner 7');
  Trace[0] := $1000;
  Trace[1] := $2000;
  Trace[2] := 0;
  Trace[3] := 0;
  Check(AddLedgerEntry(Table, 7, DeviceLedgerDmaBuffer, $100000, 4096, 10, 'ring', @Trace[0]) <> LedgerNoEntry,
    'ledger: a DMA buffer of owner 7 is recorded');
  AddLedgerEntry(Table, 7, DeviceLedgerDmaBuffer, $101000, 8192, 11, nil, nil);
  AddLedgerEntry(Table, 7, DeviceLedgerFirmware, FirmwareKey, 300000, 12, 'intel/iwlwifi-so-a0-gf-a0-89.ucode', nil);
  AddLedgerEntry(Table, 9, DeviceLedgerDmaBuffer, $200000, 4096, 13, nil, nil);
  { The same key of another kind is another thing. }
  AddLedgerEntry(Table, 9, DeviceLedgerDeviceMemory, $100000, 4096, 14, nil, nil);
  Check(LedgerEntryCountOf(Table, 7) = 3, 'ledger: owner 7 holds three things');
  Check(LedgerEntryCountOf(Table, 9) = 2, 'ledger: owner 9 two');
  Index := FindLedgerEntry(Table, DeviceLedgerDmaBuffer, $100000);
  Check((Index <> LedgerNoEntry) and (Table.Entries[Index].Owner = 7) and (Table.Entries[Index].Size = 4096) and
    (Table.Entries[Index].Trace[1] = $2000) and (StrPas(@Table.Entries[Index].Text[0]) = 'ring'),
    'ledger: found by kind and key, with its size, back trace and text');
  Index := FindLedgerEntry(Table, DeviceLedgerDeviceMemory, $100000);
  Check((Index <> LedgerNoEntry) and (Table.Entries[Index].Owner = 9), 'ledger: the same key of another kind is apart');
  Index := FindLedgerEntry(Table, DeviceLedgerFirmware, FirmwareKey);
  Check((Index <> LedgerNoEntry) and (StrLen(@Table.Entries[Index].Text[0]) = LedgerTextLength - 1),
    'ledger: a long text is cut to fit');
  TotalLedgerEntries(Table, 7, Totals);
  Check((Totals[DeviceLedgerDmaBuffer].Count = 2) and (Totals[DeviceLedgerDmaBuffer].Bytes = 12288) and
    (Totals[DeviceLedgerFirmware].Count = 1) and (Totals[DeviceLedgerFirmware].Bytes = 300000),
    'ledger: owner 7''s totals by kind');
  { Given back by its owner, then again: the second is unknown. }
  Check(TakeLedgerEntry(Table, DeviceLedgerDmaBuffer, $101000, 7, Taken) = LedgerReleasedOwn,
    'ledger: given back by its owner');
  Check(Taken.Size = 8192, 'ledger: the entry given back is the one taken');
  Check(TakeLedgerEntry(Table, DeviceLedgerDmaBuffer, $101000, 7, Taken) = LedgerReleaseUnknown,
    'ledger: given back twice, the second is unknown (a double free)');
  Check(LedgerEntryCountOf(Table, 7) = 2, 'ledger: owner 7 holds two things after');
  { Given back by another owner, and by the kernel. }
  Check(TakeLedgerEntry(Table, DeviceLedgerDmaBuffer, $200000, 7, Taken) = LedgerReleasedForeign,
    'ledger: owner 7 giving back owner 9''s is foreign');
  Check(Taken.Owner = 9, 'ledger: and the entry says whose it was');
  Check(TakeLedgerEntry(Table, DeviceLedgerDeviceMemory, $100000, 0, Taken) = LedgerReleasedOwn,
    'ledger: the kernel may give anything back');
  Check(LedgerEntryCountOf(Table, 9) = 0, 'ledger: owner 9 holds nothing after');
  { Handed over. }
  Check(MoveLedgerEntry(Table, DeviceLedgerFirmware, FirmwareKey, 0),
    'ledger: the firmware file is handed to the kernel');
  Check((LedgerEntryCountOf(Table, 7) = 1) and (LedgerEntryCountOf(Table, 0) = 1),
    'ledger: and moves from owner 7''s list to the kernel''s');
  Check(not MoveLedgerEntry(Table, DeviceLedgerFirmware, $1234, 0), 'ledger: handing over nothing fails');
  { A full table drops (and counts) what it cannot record. }
  Count := 0;
  Key := $10000000;
  while AddLedgerEntry(Table, 11, DeviceLedgerHeap, Key, 64, 20, nil, nil) <> LedgerNoEntry do
  begin
    Inc(Count);
    Inc(Key, 64);
  end;
  Check(Count = Capacity - 2, Format('ledger: the table took %d more, expected %d', [Count, Capacity - 2]));
  Check(Table.Dropped = 1, 'ledger: the one it could not take was counted');
  Check(TakeLedgerEntry(Table, DeviceLedgerHeap, $10000000, 11, Taken) = LedgerReleasedOwn,
    'ledger: one given back');
  Check(AddLedgerEntry(Table, 11, DeviceLedgerHeap, $20000000, 64, 21, nil, nil) <> LedgerNoEntry,
    'ledger: its place is used again');
  { An owner's list walks newest first. }
  Index := FirstLedgerEntryOf(Table, 11);
  Check((Index <> LedgerNoEntry) and (Table.Entries[Index].Key = $20000000), 'ledger: the newest comes first');
  Count := 0;
  while Index <> LedgerNoEntry do
  begin
    Inc(Count);
    Index := NextLedgerEntryOf(Table, Index);
  end;
  Check(Count = Capacity - 2, 'ledger: the list has every entry of the owner');
  { What a release by another owner is. }
  Check(ClassifyLedgerRelease(7, 7, False) = LedgerVerdictFine, 'ledger: one''s own release is fine');
  Check(ClassifyLedgerRelease(7, 0, False) = LedgerVerdictFine, 'ledger: the kernel''s release is fine');
  Check(ClassifyLedgerRelease(0, 7, False) = LedgerVerdictFine, 'ledger: giving back the kernel''s is fine');
  Check(ClassifyLedgerRelease(7, 9, True) = LedgerVerdictFine,
    'ledger: a parent or child giving it back is fine (a bus driver for its child)');
  Check(ClassifyLedgerRelease(7, 9, False) = LedgerVerdictForeignOwner, 'ledger: an unrelated owner''s is foreign');
  Check(StrPas(LedgerKindName(DeviceLedgerDmaMapping)) = 'dma-mapping', 'ledger: a kind''s name');
end;

end.
