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
  IOMMU page tables: what a translation domain's device addresses map
  to, in the formats the hardware walks. Both are radix trees of 4 KiB
  tables of 512 eight-byte entries, level 1 holding 4 KiB pages, level
  2 2 MiB ones, each level above 9 address bits more:

  - AMD-Vi's "v1" host tables (AMD IOMMU specification 48882, 2.2.3):
    bit 0 present, bits 11:9 the next level (0 in a page entry), bits
    51:12 the address, bit 60 FC (force coherent: the device's no-snoop
    requests snoop anyway), 61 IR and 62 IW (read and write allowed).
    A table entry at level L names a level L-1 table and allows both
    reads and writes, so a page's own bits decide, as Linux does
    (generic_pt/fmt/amdv1.h); a level 2 entry with next level 0 is a
    2 MiB page. The device table entry's mode is the number of levels.
  - VT-d's second-level tables (VT-d specification 9.8): bit 0 read,
    bit 1 write, bit 7 PS (a page at level 2 or above), bits 51:12 the
    address; a table entry allows both. The context entry's address
    width field is the number of levels less 2.

  Writes go through one routine per entry; a unit whose page walks do
  not snoop the processor's caches (VT-d without ECAP.C) gets the
  lines written back after each change (the flush routine). Tables
  emptied by unmapping are kept for the next mapping and freed with
  the domain.

  The pages for the tables come from routines the owner passes (the
  kernel: zeroed physical pages through the physical window; the host
  test: heap memory standing in for physical addresses). Nothing here
  locks: the domain's lock covers it.
}
unit Iommu.PageTables;

{$mode objfpc}
{$pointermath on}

interface

const
  IommuPageShift = 12;
  IommuPageSize = QWord(1) shl IommuPageShift;
  IommuLargePageShift = 21;
  IommuLargePageSize = QWord(1) shl IommuLargePageShift;
  IommuEntriesPerTable = 512;
  IommuMinimumLevels = 3;
  IommuMaximumLevels = 5;

  { Access a mapping allows the device. }
  IommuAccessRead = 1;
  IommuAccessWrite = 2;

type
  TIommuTableFormat = (IommuTableAmdV1, IommuTableIntelSecondLevel);

  { A zeroed table page: its address for the processor, its physical
    address in Physical; nil if out of memory. }
  TIommuAllocateTablePage = function(Context: Pointer; out Physical: QWord): PQWord;
  TIommuFreeTablePage = procedure(Context: Pointer; Physical: QWord);
  { The processor's address of table page Physical. }
  TIommuTablePageAddress = function(Context: Pointer; Physical: QWord): PQWord;
  { Writes back the cache lines of [Address, Address + Bytes). }
  TIommuFlushTableLines = procedure(Address: Pointer; Bytes: QWord);

  TIommuPageTable = record
    Format: TIommuTableFormat;
    Levels: Integer;
    RootPhysical: QWord;
    Root: PQWord;
    { 2 MiB pages where a mapping's addresses and length allow. }
    AllowLargePages: Boolean;
    { AMD's FC bit in every page entry. }
    ForceCoherent: Boolean;
    Context: Pointer;
    AllocatePage: TIommuAllocateTablePage;
    FreePage: TIommuFreeTablePage;
    PageAddress: TIommuTablePageAddress;
    { nil when the IOMMU's page walks snoop the caches. }
    FlushLines: TIommuFlushTableLines;
    TablePages: QWord;
    MappedPages: QWord;
  end;

{ An empty table of Levels levels (3 to 5) in Format; False if out of
  memory or Levels is out of range. }
function CreateIommuPageTable(out Table: TIommuPageTable; Format: TIommuTableFormat; Levels: Integer;
  Context: Pointer; AllocatePage: TIommuAllocateTablePage; FreePage: TIommuFreeTablePage;
  PageAddress: TIommuTablePageAddress; FlushLines: TIommuFlushTableLines): Boolean;
{ Frees every table page. }
procedure DestroyIommuPageTable(var Table: TIommuPageTable);
{ The first device address past what the table can map. }
function IommuTableSpan(constref Table: TIommuPageTable): QWord;
{ Maps ByteCount bytes (whole pages: Iova, Physical and ByteCount
  multiples of 4 KiB) at device address Iova to Physical with Access.
  False if a page there is mapped already or a table could not be
  made; then nothing stays mapped. }
function MapIommuRange(var Table: TIommuPageTable; Iova, Physical, ByteCount: QWord; Access: Byte): Boolean;
{ Unmaps the pages of [Iova, Iova + ByteCount) (2 MiB pages cut where
  the range covers part of one); returns how many 4 KiB pages were
  mapped there. }
function UnmapIommuRange(var Table: TIommuPageTable; Iova, ByteCount: QWord): QWord;
{ What device address Iova reaches; False if nothing is mapped there. }
function TranslateIommuAddress(constref Table: TIommuPageTable; Iova: QWord; out Physical: QWord;
  out Access: Byte): Boolean;
{ The first run of mappings at or after From: Start its first device
  address, Physical where it goes, Bytes as long as the pages follow
  each other in device and physical addresses with the same Access (at
  most MaximumBytes; 0 no limit). False if nothing is mapped from From
  on. Empty tables are skipped whole (the virtio IOMMU's replay of a
  domain's mappings). }
function NextIommuMapping(constref Table: TIommuPageTable; From, MaximumBytes: QWord; out Start, Physical,
  Bytes: QWord; out Access: Byte): Boolean;

implementation

uses
  Runtime.Memory;

const
  AddressMask = QWord($000FFFFFFFFFF000);
  AmdPresent = QWord(1);
  AmdNextLevelShift = 9;
  AmdNextLevelMask = QWord(7) shl AmdNextLevelShift;
  AmdForceCoherent = QWord(1) shl 60;
  AmdRead = QWord(1) shl 61;
  AmdWrite = QWord(1) shl 62;
  IntelRead = QWord(1);
  IntelWrite = QWord(2);
  IntelPageSize = QWord(1) shl 7;

function LevelShift(Level: Integer): Integer;
begin
  Result := IommuPageShift + 9 * (Level - 1);
end;

function EntryIndex(Iova: QWord; Level: Integer): Integer;
begin
  Result := Integer((Iova shr LevelShift(Level)) and (IommuEntriesPerTable - 1));
end;

function IommuTableSpan(constref Table: TIommuPageTable): QWord;
begin
  Result := QWord(1) shl LevelShift(Table.Levels + 1);
end;

function EntryIsPresent(constref Table: TIommuPageTable; Entry: QWord): Boolean;
begin
  if Table.Format = IommuTableAmdV1 then
    Result := (Entry and AmdPresent) <> 0
  else
    Result := (Entry and (IntelRead or IntelWrite)) <> 0;
end;

{ A present entry at Level (above 1) that is a page, not a table. }
function EntryIsLargePage(constref Table: TIommuPageTable; Entry: QWord; Level: Integer): Boolean;
begin
  if Level = 1 then
    Exit(True);
  if Table.Format = IommuTableAmdV1 then
    Result := (Entry and AmdNextLevelMask) = 0
  else
    Result := (Entry and IntelPageSize) <> 0;
end;

function TableEntry(constref Table: TIommuPageTable; Physical: QWord; Level: Integer): QWord;
begin
  if Table.Format = IommuTableAmdV1 then
    Result := AmdPresent or (QWord(Level - 1) shl AmdNextLevelShift) or (Physical and AddressMask) or AmdRead or
      AmdWrite
  else
    Result := IntelRead or IntelWrite or (Physical and AddressMask);
end;

function PageEntry(constref Table: TIommuPageTable; Physical: QWord; Level: Integer; Access: Byte): QWord;
begin
  if Table.Format = IommuTableAmdV1 then
  begin
    Result := AmdPresent or (Physical and AddressMask);
    if Table.ForceCoherent then
      Result := Result or AmdForceCoherent;
    if (Access and IommuAccessRead) <> 0 then
      Result := Result or AmdRead;
    if (Access and IommuAccessWrite) <> 0 then
      Result := Result or AmdWrite;
  end
  else
  begin
    Result := Physical and AddressMask;
    if (Access and IommuAccessRead) <> 0 then
      Result := Result or IntelRead;
    if (Access and IommuAccessWrite) <> 0 then
      Result := Result or IntelWrite;
    if Level > 1 then
      Result := Result or IntelPageSize;
  end;
end;

function EntryAccess(constref Table: TIommuPageTable; Entry: QWord): Byte;
begin
  Result := 0;
  if Table.Format = IommuTableAmdV1 then
  begin
    if (Entry and AmdRead) <> 0 then
      Result := Result or IommuAccessRead;
    if (Entry and AmdWrite) <> 0 then
      Result := Result or IommuAccessWrite;
  end
  else
  begin
    if (Entry and IntelRead) <> 0 then
      Result := Result or IommuAccessRead;
    if (Entry and IntelWrite) <> 0 then
      Result := Result or IommuAccessWrite;
  end;
end;

procedure WriteEntry(var Table: TIommuPageTable; Slot: PQWord; Value: QWord);
begin
  Slot^ := Value;
  if Assigned(Table.FlushLines) then
    Table.FlushLines(Slot, SizeOf(QWord));
end;

function NewTablePage(var Table: TIommuPageTable; out Physical: QWord): PQWord;
begin
  Result := Table.AllocatePage(Table.Context, Physical);
  if Result = nil then
    Exit;
  Inc(Table.TablePages);
  if Assigned(Table.FlushLines) then
    Table.FlushLines(Result, IommuPageSize);
end;

function CreateIommuPageTable(out Table: TIommuPageTable; Format: TIommuTableFormat; Levels: Integer;
  Context: Pointer; AllocatePage: TIommuAllocateTablePage; FreePage: TIommuFreeTablePage;
  PageAddress: TIommuTablePageAddress; FlushLines: TIommuFlushTableLines): Boolean;
begin
  ZeroMemory(@Table, SizeOf(Table));
  Result := False;
  if (Levels < IommuMinimumLevels) or (Levels > IommuMaximumLevels) then
    Exit;
  Table.Format := Format;
  Table.Levels := Levels;
  Table.Context := Context;
  Table.AllocatePage := AllocatePage;
  Table.FreePage := FreePage;
  Table.PageAddress := PageAddress;
  Table.FlushLines := FlushLines;
  Table.Root := NewTablePage(Table, Table.RootPhysical);
  Result := Table.Root <> nil;
end;

procedure FreeTableTree(var Table: TIommuPageTable; Physical: QWord; Level: Integer);
var
  Entries: PQWord;
  Index: Integer;
begin
  if Level > 1 then
  begin
    Entries := Table.PageAddress(Table.Context, Physical);
    for Index := 0 to IommuEntriesPerTable - 1 do
      if EntryIsPresent(Table, Entries[Index]) and not EntryIsLargePage(Table, Entries[Index], Level) then
        FreeTableTree(Table, Entries[Index] and AddressMask, Level - 1);
  end;
  Table.FreePage(Table.Context, Physical);
  Dec(Table.TablePages);
end;

procedure DestroyIommuPageTable(var Table: TIommuPageTable);
begin
  if Table.Root = nil then
    Exit;
  FreeTableTree(Table, Table.RootPhysical, Table.Levels);
  Table.Root := nil;
  Table.RootPhysical := 0;
  Table.MappedPages := 0;
end;

{ Replaces the 2 MiB page in Slot (at Level 2) with a table of 512
  pages saying the same; False if out of memory. }
function SplitLargePage(var Table: TIommuPageTable; Slot: PQWord; Level: Integer): Boolean;
var
  Physical: QWord;
  Entries: PQWord;
  Index: Integer;
  Base: QWord;
  Access: Byte;
  Step: QWord;
begin
  Entries := NewTablePage(Table, Physical);
  if Entries = nil then
    Exit(False);
  Base := Slot^ and AddressMask;
  Access := EntryAccess(Table, Slot^);
  Step := QWord(1) shl LevelShift(Level - 1);
  for Index := 0 to IommuEntriesPerTable - 1 do
    Entries[Index] := PageEntry(Table, Base + QWord(Index) * Step, Level - 1, Access);
  if Assigned(Table.FlushLines) then
    Table.FlushLines(Entries, IommuPageSize);
  WriteEntry(Table, Slot, TableEntry(Table, Physical, Level));
  Result := True;
end;

{ The slot for Iova in the table at Level, walking down from the root
  and making missing tables when Create is set; nil if a table is
  missing (or could not be made), or if a page of a higher level is in
  the way (BlockedBy says at which level, 0 otherwise). }
function SlotAt(var Table: TIommuPageTable; Iova: QWord; Level: Integer; Create: Boolean;
  out BlockedBy: Integer): PQWord;
var
  Entries: PQWord;
  Current: Integer;
  Slot: PQWord;
  Physical: QWord;
  Below: PQWord;
begin
  BlockedBy := 0;
  Result := nil;
  Entries := Table.Root;
  Current := Table.Levels;
  while Current > Level do
  begin
    Slot := @Entries[EntryIndex(Iova, Current)];
    if not EntryIsPresent(Table, Slot^) then
    begin
      if not Create then
        Exit;
      Below := NewTablePage(Table, Physical);
      if Below = nil then
        Exit;
      WriteEntry(Table, Slot, TableEntry(Table, Physical, Current));
      Entries := Below;
    end
    else if EntryIsLargePage(Table, Slot^, Current) then
    begin
      BlockedBy := Current;
      Exit;
    end
    else
      Entries := Table.PageAddress(Table.Context, Slot^ and AddressMask);
    Dec(Current);
  end;
  Result := @Entries[EntryIndex(Iova, Level)];
end;

function MapIommuRange(var Table: TIommuPageTable; Iova, Physical, ByteCount: QWord; Access: Byte): Boolean;
var
  Done: QWord;
  Slot: PQWord;
  BlockedBy: Integer;
  Step: QWord;
  Level: Integer;
begin
  Result := False;
  if (Table.Root = nil) or (ByteCount = 0) or (((Iova or Physical or ByteCount) and (IommuPageSize - 1)) <> 0) or
     (Iova >= IommuTableSpan(Table)) or (ByteCount > IommuTableSpan(Table) - Iova) then
    Exit;
  Done := 0;
  while Done < ByteCount do
  begin
    Level := 1;
    if Table.AllowLargePages and (((Iova + Done) and (IommuLargePageSize - 1)) = 0) and
       (((Physical + Done) and (IommuLargePageSize - 1)) = 0) and (ByteCount - Done >= IommuLargePageSize) then
    begin
      Slot := SlotAt(Table, Iova + Done, 2, True, BlockedBy);
      if (Slot <> nil) and not EntryIsPresent(Table, Slot^) then
        Level := 2;
    end;
    Slot := SlotAt(Table, Iova + Done, Level, True, BlockedBy);
    if (Slot = nil) or EntryIsPresent(Table, Slot^) then
    begin
      if Done > 0 then
        UnmapIommuRange(Table, Iova, Done);
      Exit;
    end;
    WriteEntry(Table, Slot, PageEntry(Table, Physical + Done, Level, Access));
    Step := QWord(1) shl LevelShift(Level);
    Table.MappedPages := Table.MappedPages + Step div IommuPageSize;
    Done := Done + Step;
  end;
  Result := True;
end;

function UnmapIommuRange(var Table: TIommuPageTable; Iova, ByteCount: QWord): QWord;
var
  Address: QWord;
  Last: QWord;
  Slot: PQWord;
  BlockedBy: Integer;
  Pages: QWord;
begin
  Result := 0;
  if (Table.Root = nil) or (ByteCount = 0) then
    Exit;
  Address := Iova and not (IommuPageSize - 1);
  Last := Iova + ByteCount - 1;
  while Address <= Last do
  begin
    Slot := SlotAt(Table, Address, 1, False, BlockedBy);
    if (Slot = nil) and (BlockedBy = 2) then
    begin
      { A 2 MiB page: cleared whole when the range covers it, else cut. }
      Slot := SlotAt(Table, Address, 2, False, BlockedBy);
      if ((Address and (IommuLargePageSize - 1)) = 0) and (Last - Address >= IommuLargePageSize - 1) then
      begin
        WriteEntry(Table, Slot, 0);
        Pages := IommuLargePageSize div IommuPageSize;
        Table.MappedPages := Table.MappedPages - Pages;
        Result := Result + Pages;
        if Last - Address < IommuLargePageSize then
          Break;
        Address := Address + IommuLargePageSize;
        Continue;
      end;
      if not SplitLargePage(Table, Slot, 2) then
        Break;
      Continue;
    end;
    if (Slot <> nil) and EntryIsPresent(Table, Slot^) then
    begin
      WriteEntry(Table, Slot, 0);
      Dec(Table.MappedPages);
      Inc(Result);
    end;
    if Last - Address < IommuPageSize then
      Break;
    Address := Address + IommuPageSize;
  end;
end;

function TranslateIommuAddress(constref Table: TIommuPageTable; Iova: QWord; out Physical: QWord;
  out Access: Byte): Boolean;
var
  Entries: PQWord;
  Current: Integer;
  Entry: QWord;
begin
  Result := False;
  Physical := 0;
  Access := 0;
  if (Table.Root = nil) or (Iova >= IommuTableSpan(Table)) then
    Exit;
  Entries := Table.Root;
  Current := Table.Levels;
  while Current >= 1 do
  begin
    Entry := Entries[EntryIndex(Iova, Current)];
    if not EntryIsPresent(Table, Entry) then
      Exit;
    if EntryIsLargePage(Table, Entry, Current) then
    begin
      Physical := (Entry and AddressMask) + (Iova and ((QWord(1) shl LevelShift(Current)) - 1));
      Access := EntryAccess(Table, Entry);
      Exit(True);
    end;
    Entries := Table.PageAddress(Table.Context, Entry and AddressMask);
    Dec(Current);
  end;
end;

{ The first mapped page at or after Iova below the table at Entries
  (Level), Base the device address Entries starts at. }
function FindMappedPage(constref Table: TIommuPageTable; Entries: PQWord; Level: Integer; Base, Iova: QWord;
  out Found: QWord): Boolean;
var
  Index: Integer;
  Entry: QWord;
  EntryBase: QWord;
  Step: QWord;
begin
  Result := False;
  Found := 0;
  Step := QWord(1) shl LevelShift(Level);
  if Iova > Base then
    Index := EntryIndex(Iova, Level)
  else
    Index := 0;
  while Index < IommuEntriesPerTable do
  begin
    Entry := Entries[Index];
    EntryBase := Base + QWord(Index) * Step;
    if EntryIsPresent(Table, Entry) then
    begin
      if EntryIsLargePage(Table, Entry, Level) then
      begin
        if Iova > EntryBase then
          Found := Iova and not QWord(IommuPageSize - 1)
        else
          Found := EntryBase;
        Exit(True);
      end;
      if FindMappedPage(Table, Table.PageAddress(Table.Context, Entry and AddressMask), Level - 1, EntryBase,
        Iova, Found) then
        Exit(True);
    end;
    Inc(Index);
  end;
end;

function NextIommuMapping(constref Table: TIommuPageTable; From, MaximumBytes: QWord; out Start, Physical,
  Bytes: QWord; out Access: Byte): Boolean;
var
  Next: QWord;
  NextPhysical: QWord;
  NextAccess: Byte;
  Span: QWord;
begin
  Start := 0;
  Physical := 0;
  Bytes := 0;
  Access := 0;
  Result := False;
  Span := IommuTableSpan(Table);
  if (Table.Root = nil) or (From >= Span) then
    Exit;
  if not FindMappedPage(Table, Table.Root, Table.Levels, 0, From, Start) then
    Exit;
  if not TranslateIommuAddress(Table, Start, Physical, Access) then
    Exit;
  Physical := Physical and not QWord(IommuPageSize - 1);
  Bytes := IommuPageSize;
  Next := Start + IommuPageSize;
  while (Next < Span) and ((MaximumBytes = 0) or (Bytes < MaximumBytes)) and
        TranslateIommuAddress(Table, Next, NextPhysical, NextAccess) and
        (NextPhysical = Physical + Bytes) and (NextAccess = Access) do
  begin
    Inc(Bytes, IommuPageSize);
    Inc(Next, IommuPageSize);
  end;
  Result := True;
end;

end.
