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
  The resource ledger's table (docs/architecture/resource-ledger.md):
  what each owner holds, without the kernel's locks, so make
  device-nodes-test can check it on the build machine.

  An entry is one thing an owner took from the kernel: its kind
  (DeviceLedger*: a DMA buffer, a device memory mapping, a firmware
  file, a class registration...), its key (what the kind is found by
  when it is given back: the buffer's physical address, the mapping's
  virtual address, the registration's record), its size, a short text
  (a firmware file's name, a network adapter's), when it was taken and
  the return addresses of whoever took it. Owners are numbers
  (Kernel.LedgerOwners: a device node's identifier, 0 the kernel).

  Entries live in an array the caller gives (the table never
  allocates: it is used where the heap may not be), found by kind and
  key through a hash, and linked per owner, newest first, so an
  owner's entries are walked without looking at the rest. A table that
  is full drops what it is asked to record and counts it.

  Giving something back says who gave it (TakeLedgerEntry): the entry
  goes whoever it belonged to, and the outcome says whether it was the
  owner's own, another owner's (ClassifyLedgerRelease decides whether
  that is a bug: a parent freeing what its child's driver took for it
  is not), or something the table never had (a double free, or a
  resource taken before the ledger started or dropped when it was
  full).
}
unit Io.LedgerTable;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  { The highest owner number (a device node's identifier: the node
    list's size, Io.DeviceNodes.MaximumDeviceNodes). }
  LedgerOwnerLimit = 4096;
  LedgerBucketCount = 4096;
  LedgerTraceDepth = 4;
  LedgerTextLength = 32;
  LedgerNoEntry = -1;
  LedgerKindLimit = DeviceLedgerKindCount;

type
  TLedgerEntry = record
    Key: QWord;
    Size: QWord;
    { Milliseconds since start. }
    Time: QWord;
    Owner: LongWord;
    { DeviceLedger*; 0 for a free entry. }
    Kind: Word;
    Flags: Word;
    { Return addresses, the taker's first (0 past the last). }
    Trace: array[0..LedgerTraceDepth - 1] of QWord;
    Text: array[0..LedgerTextLength - 1] of Char;
    NextInBucket: LongInt;
    NextOfOwner: LongInt;
    PreviousOfOwner: LongInt;
  end;
  PLedgerEntry = ^TLedgerEntry;

  TLedgerKindTotals = record
    Count: LongInt;
    Bytes: QWord;
  end;
  TLedgerTotals = array[0..LedgerKindLimit - 1] of TLedgerKindTotals;

  TLedgerTable = record
    Entries: PLedgerEntry;
    Capacity: LongInt;
    FreeHead: LongInt;
    Used: LongInt;
    HighestUsed: LongInt;
    { What could not be recorded (the table was full). }
    Dropped: QWord;
    Buckets: array[0..LedgerBucketCount - 1] of LongInt;
    OwnerHeads: array[0..LedgerOwnerLimit] of LongInt;
  end;
  PLedgerTable = ^TLedgerTable;

  TLedgerRelease = (
    { The releaser's own (or the kernel releasing it). }
    LedgerReleasedOwn,
    { Another owner's: the entry is gone; whether that is a bug is
      ClassifyLedgerRelease's. }
    LedgerReleasedForeign,
    { Not in the table. }
    LedgerReleaseUnknown);

  { What a release by another owner is, given how the two are related
    (the caller knows the tree). }
  TLedgerReleaseVerdict = (LedgerVerdictFine, LedgerVerdictForeignOwner);

procedure InitializeLedgerTable(var Table: TLedgerTable; Entries: PLedgerEntry; Capacity: LongInt);
{ Records what Owner took; the entry's index, or LedgerNoEntry when the
  table is full (Dropped counts it). Text may be nil; Trace may be nil
  or hold LedgerTraceDepth addresses. }
function AddLedgerEntry(var Table: TLedgerTable; Owner: LongWord; Kind: Word; Key, Size, Time: QWord;
  Text: PChar; Trace: PQWord): LongInt;
function FindLedgerEntry(constref Table: TLedgerTable; Kind: Word; Key: QWord): LongInt;
{ Removes the entry of Kind and Key, copied to Taken; Releaser is the
  owner giving it back (0: the kernel, which may give anything back). }
function TakeLedgerEntry(var Table: TLedgerTable; Kind: Word; Key: QWord; Releaser: LongWord;
  out Taken: TLedgerEntry): TLedgerRelease;
{ Hands the entry of Kind and Key to NewOwner (a framework keeping
  what a removed device's driver registered until its last user goes).
  False if there is no such entry. }
function MoveLedgerEntry(var Table: TLedgerTable; Kind: Word; Key: QWord; NewOwner: LongWord): Boolean;
{ Owner's entries, newest first: the first (LedgerNoEntry if none) and
  the one after Index. }
function FirstLedgerEntryOf(constref Table: TLedgerTable; Owner: LongWord): LongInt;
function NextLedgerEntryOf(constref Table: TLedgerTable; Index: LongInt): LongInt;
{ Counts and bytes per kind of Owner's entries. }
procedure TotalLedgerEntries(constref Table: TLedgerTable; Owner: LongWord; out Totals: TLedgerTotals);
function LedgerEntryCountOf(constref Table: TLedgerTable; Owner: LongWord): LongInt;

{ Releaser gave back what Holder took. Fine when they are the same, the
  kernel gave it back, or one is the other's ancestor in the device
  tree (a bus driver freeing what it set up for a child, a child's
  driver giving back what its parent handed it). }
function ClassifyLedgerRelease(Holder, Releaser: LongWord; Related: Boolean): TLedgerReleaseVerdict;

{ The kind's word ("dma-buffer"), for reports and devices. }
function LedgerKindName(Kind: LongWord): PChar;

implementation

uses
  Runtime.Memory;

function BucketOf(Kind: Word; Key: QWord): LongInt;
var
  Mixed: QWord;
begin
  {$push}{$Q-}{$R-} { a hash: the multiplication wraps on purpose }
  Mixed := (Key xor (QWord(Kind) shl 56)) * QWord($9E3779B97F4A7C15);
  {$pop}
  Result := LongInt((Mixed shr 40) and (LedgerBucketCount - 1));
end;

procedure InitializeLedgerTable(var Table: TLedgerTable; Entries: PLedgerEntry; Capacity: LongInt);
var
  Index: LongInt;
begin
  Table.Entries := Entries;
  Table.Capacity := Capacity;
  Table.Used := 0;
  Table.HighestUsed := 0;
  Table.Dropped := 0;
  for Index := 0 to LedgerBucketCount - 1 do
    Table.Buckets[Index] := LedgerNoEntry;
  for Index := 0 to LedgerOwnerLimit do
    Table.OwnerHeads[Index] := LedgerNoEntry;
  Table.FreeHead := LedgerNoEntry;
  for Index := Capacity - 1 downto 0 do
  begin
    Entries[Index].Kind := 0;
    Entries[Index].NextInBucket := Table.FreeHead;
    Table.FreeHead := Index;
  end;
end;

function OwnerSlot(Owner: LongWord): LongWord;
begin
  if Owner > LedgerOwnerLimit then
    Result := 0
  else
    Result := Owner;
end;

procedure LinkToOwner(var Table: TLedgerTable; Index: LongInt; Owner: LongWord);
var
  Slot: LongWord;
  Head: LongInt;
begin
  Slot := OwnerSlot(Owner);
  Head := Table.OwnerHeads[Slot];
  Table.Entries[Index].Owner := Slot;
  Table.Entries[Index].PreviousOfOwner := LedgerNoEntry;
  Table.Entries[Index].NextOfOwner := Head;
  if Head <> LedgerNoEntry then
    Table.Entries[Head].PreviousOfOwner := Index;
  Table.OwnerHeads[Slot] := Index;
end;

procedure UnlinkFromOwner(var Table: TLedgerTable; Index: LongInt);
var
  Entry: PLedgerEntry;
begin
  Entry := @Table.Entries[Index];
  if Entry^.PreviousOfOwner <> LedgerNoEntry then
    Table.Entries[Entry^.PreviousOfOwner].NextOfOwner := Entry^.NextOfOwner
  else
    Table.OwnerHeads[Entry^.Owner] := Entry^.NextOfOwner;
  if Entry^.NextOfOwner <> LedgerNoEntry then
    Table.Entries[Entry^.NextOfOwner].PreviousOfOwner := Entry^.PreviousOfOwner;
  Entry^.NextOfOwner := LedgerNoEntry;
  Entry^.PreviousOfOwner := LedgerNoEntry;
end;

function AddLedgerEntry(var Table: TLedgerTable; Owner: LongWord; Kind: Word; Key, Size, Time: QWord;
  Text: PChar; Trace: PQWord): LongInt;
var
  Entry: PLedgerEntry;
  Bucket: LongInt;
  Index: LongInt;
begin
  Result := Table.FreeHead;
  if (Result = LedgerNoEntry) or (Kind = 0) then
  begin
    Inc(Table.Dropped);
    Exit(LedgerNoEntry);
  end;
  Entry := @Table.Entries[Result];
  Table.FreeHead := Entry^.NextInBucket;
  Entry^.Key := Key;
  Entry^.Size := Size;
  Entry^.Time := Time;
  Entry^.Kind := Kind;
  Entry^.Flags := 0;
  for Index := 0 to LedgerTraceDepth - 1 do
    if Trace = nil then
      Entry^.Trace[Index] := 0
    else
      Entry^.Trace[Index] := Trace[Index];
  Index := 0;
  if Text <> nil then
    while (Text[Index] <> #0) and (Index < LedgerTextLength - 1) do
    begin
      Entry^.Text[Index] := Text[Index];
      Inc(Index);
    end;
  Entry^.Text[Index] := #0;
  Bucket := BucketOf(Kind, Key);
  Entry^.NextInBucket := Table.Buckets[Bucket];
  Table.Buckets[Bucket] := Result;
  LinkToOwner(Table, Result, Owner);
  Inc(Table.Used);
  if Table.Used > Table.HighestUsed then
    Table.HighestUsed := Table.Used;
end;

function FindLedgerEntry(constref Table: TLedgerTable; Kind: Word; Key: QWord): LongInt;
begin
  Result := Table.Buckets[BucketOf(Kind, Key)];
  while Result <> LedgerNoEntry do
  begin
    if (Table.Entries[Result].Kind = Kind) and (Table.Entries[Result].Key = Key) then
      Exit;
    Result := Table.Entries[Result].NextInBucket;
  end;
end;

function TakeLedgerEntry(var Table: TLedgerTable; Kind: Word; Key: QWord; Releaser: LongWord;
  out Taken: TLedgerEntry): TLedgerRelease;
var
  Bucket: LongInt;
  Index: LongInt;
  Previous: LongInt;
begin
  Bucket := BucketOf(Kind, Key);
  Previous := LedgerNoEntry;
  Index := Table.Buckets[Bucket];
  while (Index <> LedgerNoEntry) and
        not ((Table.Entries[Index].Kind = Kind) and (Table.Entries[Index].Key = Key)) do
  begin
    Previous := Index;
    Index := Table.Entries[Index].NextInBucket;
  end;
  if Index = LedgerNoEntry then
  begin
    ZeroMemory(@Taken, SizeOf(Taken));
    Exit(LedgerReleaseUnknown);
  end;
  if Previous = LedgerNoEntry then
    Table.Buckets[Bucket] := Table.Entries[Index].NextInBucket
  else
    Table.Entries[Previous].NextInBucket := Table.Entries[Index].NextInBucket;
  UnlinkFromOwner(Table, Index);
  Taken := Table.Entries[Index];
  Table.Entries[Index].Kind := 0;
  Table.Entries[Index].NextInBucket := Table.FreeHead;
  Table.FreeHead := Index;
  Dec(Table.Used);
  if (Releaser = 0) or (Releaser = Taken.Owner) then
    Result := LedgerReleasedOwn
  else
    Result := LedgerReleasedForeign;
end;

function MoveLedgerEntry(var Table: TLedgerTable; Kind: Word; Key: QWord; NewOwner: LongWord): Boolean;
var
  Index: LongInt;
begin
  Index := FindLedgerEntry(Table, Kind, Key);
  Result := Index <> LedgerNoEntry;
  if not Result then
    Exit;
  UnlinkFromOwner(Table, Index);
  LinkToOwner(Table, Index, NewOwner);
end;

function FirstLedgerEntryOf(constref Table: TLedgerTable; Owner: LongWord): LongInt;
begin
  Result := Table.OwnerHeads[OwnerSlot(Owner)];
end;

function NextLedgerEntryOf(constref Table: TLedgerTable; Index: LongInt): LongInt;
begin
  if Index = LedgerNoEntry then
    Exit(LedgerNoEntry);
  Result := Table.Entries[Index].NextOfOwner;
end;

procedure TotalLedgerEntries(constref Table: TLedgerTable; Owner: LongWord; out Totals: TLedgerTotals);
var
  Index: LongInt;
  Kind: LongWord;
begin
  ZeroMemory(@Totals, SizeOf(Totals));
  Index := FirstLedgerEntryOf(Table, Owner);
  while Index <> LedgerNoEntry do
  begin
    Kind := Table.Entries[Index].Kind;
    if Kind < LedgerKindLimit then
    begin
      Inc(Totals[Kind].Count);
      Inc(Totals[Kind].Bytes, Table.Entries[Index].Size);
    end;
    Index := Table.Entries[Index].NextOfOwner;
  end;
end;

function LedgerEntryCountOf(constref Table: TLedgerTable; Owner: LongWord): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  Index := FirstLedgerEntryOf(Table, Owner);
  while Index <> LedgerNoEntry do
  begin
    Inc(Result);
    Index := Table.Entries[Index].NextOfOwner;
  end;
end;

function ClassifyLedgerRelease(Holder, Releaser: LongWord; Related: Boolean): TLedgerReleaseVerdict;
begin
  if (Holder = Releaser) or (Releaser = 0) or (Holder = 0) or Related then
    Result := LedgerVerdictFine
  else
    Result := LedgerVerdictForeignOwner;
end;

function LedgerKindName(Kind: LongWord): PChar;
begin
  case Kind of
    DeviceLedgerHeap: Result := 'memory';
    DeviceLedgerDmaBuffer: Result := 'dma-buffer';
    DeviceLedgerDmaMapping: Result := 'dma-mapping';
    DeviceLedgerDeviceMemory: Result := 'device-memory';
    DeviceLedgerIoPorts: Result := 'io-ports';
    DeviceLedgerFirmware: Result := 'firmware';
    DeviceLedgerInterrupt: Result := 'interrupt';
    DeviceLedgerTimer: Result := 'timer';
    DeviceLedgerThread: Result := 'thread';
    DeviceLedgerDeferredCall: Result := 'deferred-call';
    DeviceLedgerDeviceFile: Result := 'device-file';
    DeviceLedgerNetworkAdapter: Result := 'network-adapter';
    DeviceLedgerBlockDevice: Result := 'block-device';
    DeviceLedgerAudio: Result := 'audio';
    DeviceLedgerInput: Result := 'input';
    DeviceLedgerDisplay: Result := 'display';
    DeviceLedgerClass: Result := 'class';
    DeviceLedgerEvent: Result := 'event';
    DeviceLedgerHandler: Result := 'handler';
  else
    Result := 'unknown';
  end;
end;

end.
