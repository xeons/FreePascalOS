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
  The legacy Memory Stick's flash translation (Linux 7.3.7's ms_block.c,
  host tested by tools/MemstickLegacyTest):

  - msb_init_card: reset, the 4-bit interface if the host has it, the
    boot blocks (the first two of blocks 0 to 11 whose page 0 has the
    boot id and no system flag), the geometry from the first, the
    tables built, the disabled-block table read (from the second boot
    block if the first fails), then every block's extra data scanned
    (msb_ftl_scan): boot and bad blocks used, damaged ones erased,
    collisions settled by the update flag;
  - writes through a one-block cache: a page written goes to the cache
    of its block; another block, or the flush time (1000 ms after the
    cache was started), writes the cached block whole (msb_cache_flush:
    pages not written read in first, then msb_update_block to a free
    block picked at random in the zone, the old one erased); a request
    that covers a whole block writes it straight;
  - reads from the cache for the pages it holds, else from the flash
    (unmapped blocks read as FFh).
  The flush timer is a due time here: MsbFlushIfDue runs it from the
  I/O path and the slot's watcher.
}
unit Drivers.Memstick.LegacyBlock;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Memstick.Host,
  Drivers.Memstick.Protocol,
  Drivers.Memstick.Core,
  Drivers.Memstick.LegacyFormat,
  Drivers.Memstick.LegacyState,
  Drivers.Memstick.LegacyCommands;

{ msb_init_card on Msb^.Card (identified, window on the ID register),
  with Clock, Random and Notice set. }
function MsbInitializeCard(Msb: PMsbCard): Integer;
{ The disk's size in 512-byte sectors (msb_init_disk's capacity). }
function MsbCapacitySectors(Msb: PMsbCard): QWord;
{ msb_do_read_request / msb_do_write_request on whole pages: Offset
  and Length in bytes, multiples of the page size. }
function MsbTransfer(Msb: PMsbCard; IsWrite: Boolean; Offset, Length: QWord; Buffer: PByte): Integer;
{ The flush timer's work, when it is due (or Force). }
function MsbFlushIfDue(Msb: PMsbCard; Force: Boolean): Integer;
{ msb_start after memstick_check kept the stick: the register window
  dropped and the cache written back. }
procedure MsbStart(Msb: PMsbCard);
{ msb_ftl_initialize, msb_ftl_scan, msb_cache_flush, msb_update_block
  and msb_get_free_block (the test's). }
function MsbFtlInitialize(Msb: PMsbCard): Integer;
function MsbFtlScan(Msb: PMsbCard): Integer;
function MsbCacheFlush(Msb: PMsbCard): Integer;
function MsbUpdateBlock(Msb: PMsbCard; Lba: Word; Data: PByte): Integer;
function MsbGetFreeBlock(Msb: PMsbCard; Zone: LongInt): Word;
function MsbReadBootBlocks(Msb: PMsbCard): Integer;
function MsbReadBadBlockTable(Msb: PMsbCard; BlockNumber: Integer): Integer;

implementation

uses
  Runtime.Memory;

const
  ErrorIo = -5;
  ErrorInvalid = -22;

procedure Say(Msb: PMsbCard; Text: PChar; Number, Other: LongInt);
begin
  MsbSay(Msb, Text, Number, Other);
end;

function MsbReadBootBlocks(Msb: PMsbCard): Integer;
var
  Pba: LongInt;
  Extra: TMsExtra;
  Page: PByte;
begin
  Msb^.BootBlockLocations[0] := MsBlockInvalid;
  Msb^.BootBlockLocations[1] := MsBlockInvalid;
  Msb^.BootBlockCount := 0;
  Msb^.BlockCount := MsBlockMaximumBootAddress;
  for Pba := 0 to MsBlockMaximumBootAddress - 1 do
  begin
    Page := @Msb^.BootPageBytes[Msb^.BootBlockCount][0];
    if MsbReadPage(Msb, Pba, 0, @Extra, Page) <> MemstickErrorNone then
      Continue;
    if (Extra.ManagementFlag and MsManagementSystem) <> 0 then
      Continue;
    if MsBootBlockId(Page) <> MsBlockBootId then
      Continue;
    Msb^.BootPages[Msb^.BootBlockCount] := ParseMsBootPage(Page);
    Msb^.BootBlockLocations[Msb^.BootBlockCount] := Pba;
    Inc(Msb^.BootBlockCount);
    if Msb^.BootBlockCount = 2 then
      Break;
  end;
  if Msb^.BootBlockCount = 0 then
  begin
    Say(Msb, 'media doesn''t contain master page, aborting', 0, 0);
    Exit(ErrorIo);
  end;
  Result := MemstickErrorNone;
end;

function MsbReadBadBlockTable(Msb: PMsbCard; BlockNumber: Integer): Integer;
var
  Boot: ^TMsBootPage;
  Pba, BadBlock: Word;
  DataSize, DataOffset, Page, PageOffset, SizeToRead, Offset: LongWord;
  Index: LongWord;
  Buffer: PByte;
begin
  Boot := @Msb^.BootPages[BlockNumber];
  Pba := Msb^.BootBlockLocations[BlockNumber];
  if Pba = MsBlockInvalid then
    Exit(ErrorInvalid);
  DataSize := Boot^.DisabledBlockSize;
  DataOffset := MsBootPageBytes + Boot^.DisabledBlockStart;
  if DataSize = 0 then
    Exit(MemstickErrorNone);
  Page := DataOffset div LongWord(Msb^.PageSize);
  PageOffset := DataOffset mod LongWord(Msb^.PageSize);
  SizeToRead := (DataSize + PageOffset + LongWord(Msb^.PageSize) - 1) div LongWord(Msb^.PageSize) *
    LongWord(Msb^.PageSize);
  { kzalloc of size_to_read: one block is what is kept here. }
  if (SizeToRead > SizeOf(Msb^.BlockBuffer)) or (DataSize > SizeToRead) then
    Exit(MsbErrorNoMemory);
  Buffer := @Msb^.BlockBuffer[0];
  ZeroMemory(Buffer, SizeToRead);
  Result := MemstickErrorNone;
  Offset := 0;
  while Offset < SizeToRead do
  begin
    Result := MsbReadPage(Msb, Pba, Page, nil, Buffer + Offset);
    if Result <> MemstickErrorNone then
      Exit;
    Inc(Page);
    Inc(Offset, Msb^.PageSize);
    if Page = LongWord(Msb^.PagesInBlock) then
    begin
      Say(Msb, 'bad block table extends beyond the boot block', 0, 0);
      Break;
    end;
  end;
  { Linux starts its u16 index at the byte offset in the page. }
  Index := PageOffset;
  while Index < DataSize div 2 do
  begin
    BadBlock := (Word(Buffer[Index * 2]) shl 8) or Buffer[Index * 2 + 1];
    Inc(Index);
    if BadBlock >= Msb^.BlockCount then
    begin
      Say(Msb, 'bad block table contains invalid block', BadBlock, 0);
      Continue;
    end;
    if MsbTestBit(Msb^.UsedBlocks, BadBlock) then
    begin
      Say(Msb, 'duplicate bad block in the table', BadBlock, 0);
      Continue;
    end;
    MsbMarkBlockUsed(Msb, BadBlock);
  end;
end;

function MsbFtlInitialize(Msb: PMsbCard): Integer;
var
  Index: LongInt;
begin
  if Msb^.FtlInitialized then
    Exit(MemstickErrorNone);
  Msb^.ZoneCount := Msb^.BlockCount div MsBlocksInZone;
  if Msb^.BlockCount > MsMaximumZones * MsBlocksInZone then
  begin
    Say(Msb, 'Too many blocks', Msb^.BlockCount, 0);
    Exit(ErrorInvalid);
  end;
  Msb^.LogicalBlockCount := MsLogicalBlockCount(Msb^.ZoneCount);
  { Under one zone the count is -2: Linux's kmalloc_array of it fails
    (-ENOMEM) and the stick is not taken. }
  if Msb^.LogicalBlockCount <= 0 then
  begin
    Msb^.LogicalBlockCount := 0;
    Exit(MsbErrorNoMemory);
  end;
  ZeroMemory(@Msb^.UsedBlocks[0], SizeOf(Msb^.UsedBlocks));
  ZeroMemory(@Msb^.ErasedBlocks[0], SizeOf(Msb^.ErasedBlocks));
  for Index := 0 to MsMaximumZones - 1 do
    Msb^.FreeBlockCount[Index] := 0;
  for Index := 0 to Msb^.ZoneCount - 1 do
    Msb^.FreeBlockCount[Index] := MsBlocksInZone;
  FillMemory(@Msb^.LogicalToPhysical[0], SizeOf(Msb^.LogicalToPhysical), $FF);
  Msb^.FtlInitialized := True;
  Result := MemstickErrorNone;
end;

function MsbFtlScan(Msb: PMsbCard): Integer;
var
  Pba, Lba, OtherBlock: Word;
  OverwriteFlag, ManagementFlag, OtherOverwriteFlag: Byte;
  Extra: TMsExtra;
  OverwriteFlags: PByte;
begin
  OverwriteFlags := @Msb^.ScanOverwriteFlags[0];
  ZeroMemory(OverwriteFlags, SizeOf(Msb^.ScanOverwriteFlags));
  Pba := 0;
  while Pba < Msb^.BlockCount do
  begin
    if (Pba = Msb^.BootBlockLocations[0]) or (Pba = Msb^.BootBlockLocations[1]) then
      MsbMarkBlockUsed(Msb, Pba)
    else if not MsbTestBit(Msb^.UsedBlocks, Pba) then
    begin
      Result := MsbReadExtra(Msb, Pba, 0, Extra);
      if Result = MsbErrorBadMessage then
      begin
        Say(Msb, 'oob of pba damaged, will try to erase it', Pba, 0);
        MsbMarkBlockUsed(Msb, Pba);
        MsbEraseBlock(Msb, Pba);
        Inc(Pba);
        Continue;
      end;
      if Result <> MemstickErrorNone then
      begin
        Say(Msb, 'unknown error on read of oob of pba - aborting', Result, Pba);
        Exit;
      end;
      Lba := Extra.LogicalAddress;
      ManagementFlag := Extra.ManagementFlag;
      OverwriteFlag := Extra.OverwriteFlag;
      OverwriteFlags[Pba] := OverwriteFlag;
      if (OverwriteFlag and MsOverwriteBlockStatus) = 0 then
        MsbMarkBlockUsed(Msb, Pba)
      else if (ManagementFlag and MsManagementNormal) <> MsManagementNormal then
        MsbMarkBlockUsed(Msb, Pba)
      else if (ManagementFlag and MsManagementConversionTable) = 0 then
      begin
        MsbMarkBlockUsed(Msb, Pba);
        MsbEraseBlock(Msb, Pba);
      end
      else if Lba <> MsBlockInvalid then
      begin
        MsbMarkBlockUsed(Msb, Pba);
        if (Lba >= Msb^.LogicalBlockCount) or (MsZoneOfLogical(Lba) <> MsZoneOfPhysical(Pba)) then
        begin
          { Linux only checks the zone; an address past the table in
            the last zone is the same mismatch here. }
          Say(Msb, 'pba -> [bad lba] - will erase', Pba, Lba);
          MsbEraseBlock(Msb, Pba);
        end
        else if Msb^.LogicalToPhysical[Lba] = MsBlockInvalid then
          Msb^.LogicalToPhysical[Lba] := Pba
        else
        begin
          OtherBlock := Msb^.LogicalToPhysical[Lba];
          OtherOverwriteFlag := OverwriteFlags[OtherBlock];
          Say(Msb, 'Collision between pba and pba', Pba, OtherBlock);
          if (OverwriteFlag and MsOverwriteUpdateStatus) = 0 then
          begin
            Say(Msb, 'pba is marked as stable, use it', Pba, 0);
            MsbEraseBlock(Msb, OtherBlock);
            Msb^.LogicalToPhysical[Lba] := Pba;
          end
          else if (OtherOverwriteFlag and MsOverwriteUpdateStatus) = 0 then
          begin
            Say(Msb, 'pba is marked as stable, use it', OtherBlock, 0);
            MsbEraseBlock(Msb, Pba);
          end
          else
          begin
            Say(Msb, 'collision without stable flag set on both, erasing pba', OtherBlock, 0);
            MsbEraseBlock(Msb, OtherBlock);
            Msb^.LogicalToPhysical[Lba] := Pba;
          end;
        end;
      end;
    end;
    Inc(Pba);
  end;
  Result := MemstickErrorNone;
end;

{ find_next_zero_bit from Start. }
function NextFreeBlock(Msb: PMsbCard; Start: LongInt): LongInt;
begin
  Result := Start;
  while (Result < Msb^.BlockCount) and MsbTestBit(Msb^.UsedBlocks, Result) do
    Inc(Result);
  if Result > Msb^.BlockCount then
    Result := Msb^.BlockCount;
end;

function MsbGetFreeBlock(Msb: PMsbCard; Zone: LongInt): Word;
var
  Position: Word;
  Pba, Index: LongInt;
begin
  Position := Msb^.Random();
  if Msb^.FreeBlockCount[Zone] = 0 then
  begin
    Say(Msb, 'NO free blocks in the zone, to use for a write, (media is WORN out) switching to RO mode', Zone, 0);
    Msb^.ReadOnly := True;
    Exit(MsBlockInvalid);
  end;
  Position := Position mod Msb^.FreeBlockCount[Zone];
  Pba := NextFreeBlock(Msb, Zone * MsBlocksInZone);
  for Index := 1 to Position do
    Pba := NextFreeBlock(Msb, Pba + 1);
  if (Pba = Msb^.BlockCount) or (MsZoneOfPhysical(Pba) <> Zone) then
  begin
    Say(Msb, 'BUG: can''t get a free block', 0, 0);
    Msb^.ReadOnly := True;
    Exit(MsBlockInvalid);
  end;
  MsbMarkBlockUsed(Msb, Pba);
  Result := Pba;
end;

function MsbUpdateBlock(Msb: PMsbCard; Lba: Word; Data: PByte): Integer;
var
  Pba, NewPba: Word;
  Tries: Integer;
begin
  Pba := Msb^.LogicalToPhysical[Lba];
  if Pba <> MsBlockInvalid then
    MsbSetOverwriteFlag(Msb, Pba, 0, $FF and not MsOverwriteUpdateStatus);
  Result := ErrorIo;
  Tries := 0;
  while Tries < 3 do
  begin
    NewPba := MsbGetFreeBlock(Msb, MsZoneOfLogical(Lba));
    if NewPba = MsBlockInvalid then
    begin
      Result := ErrorIo;
      Break;
    end;
    Result := MsbWriteBlock(Msb, NewPba, Lba, Data);
    if Result = MsbErrorBadMessage then
    begin
      MsbMarkBad(Msb, NewPba);
      Inc(Tries);
      Continue;
    end;
    if Result <> MemstickErrorNone then
      Break;
    { Linux erases the old block even when there was none
      (MS_BLOCK_INVALID); here only a block that exists. }
    if Pba <> MsBlockInvalid then
      MsbEraseBlock(Msb, Pba);
    Msb^.LogicalToPhysical[Lba] := NewPba;
    Exit(MemstickErrorNone);
  end;
  Say(Msb, 'block update error after tries, switching to r/o mode', Tries, 0);
  Msb^.ReadOnly := True;
end;

procedure MsbCacheDiscard(Msb: PMsbCard);
begin
  if Msb^.CacheBlockLba = MsBlockInvalid then
    Exit;
  { timer_delete_sync. }
  Msb^.CacheFlushArmed := False;
  Msb^.CacheBlockLba := MsBlockInvalid;
  Msb^.ValidCachePages := 0;
end;

function PageIsCached(Msb: PMsbCard; Page: LongInt): Boolean;
begin
  Result := (Msb^.ValidCachePages and (QWord(1) shl Page)) <> 0;
end;

function MsbCacheFlush(Msb: PMsbCard): Integer;
var
  Extra: TMsExtra;
  Page: LongInt;
  Pba, Lba: Word;
begin
  if Msb^.ReadOnly then
    Exit(MsbErrorReadOnly);
  if Msb^.CacheBlockLba = MsBlockInvalid then
    Exit(MemstickErrorNone);
  Lba := Msb^.CacheBlockLba;
  Pba := Msb^.LogicalToPhysical[Lba];
  for Page := 0 to Msb^.PagesInBlock - 1 do
  begin
    if PageIsCached(Msb, Page) then
      Continue;
    Result := MsbReadPage(Msb, Pba, Page, @Extra, @Msb^.Cache[Page * Msb^.PageSize]);
    if Result = MsbErrorBadMessage then
    begin
      Say(Msb, 'read error on sector, contents probably damaged', Page, 0);
      Continue;
    end;
    if Result <> MemstickErrorNone then
      Exit;
    if (Extra.OverwriteFlag and MsOverwritePagesNormal) <> MsOverwritePagesNormal then
      Continue;
    Msb^.ValidCachePages := Msb^.ValidCachePages or (QWord(1) shl Page);
  end;
  Result := MsbUpdateBlock(Msb, Lba, @Msb^.Cache[0]);
  Pba := Msb^.LogicalToPhysical[Lba];
  if Result = MemstickErrorNone then
    for Page := 0 to Msb^.PagesInBlock - 1 do
      if not PageIsCached(Msb, Page) then
        MsbSetOverwriteFlag(Msb, Pba, Page, $FF and not MsOverwritePagesNormal);
  MsbCacheDiscard(Msb);
end;

function MsbCacheWrite(Msb: PMsbCard; Lba, Page: LongInt; AddToCacheOnly: Boolean; Data: PByte): Integer;
begin
  if Msb^.ReadOnly then
    Exit(MsbErrorReadOnly);
  if AddToCacheOnly and ((Msb^.CacheBlockLba = MsBlockInvalid) or (Lba <> Msb^.CacheBlockLba)) then
    Exit(MemstickErrorNone);
  if (Msb^.CacheBlockLba <> MsBlockInvalid) and (Lba <> Msb^.CacheBlockLba) then
  begin
    Result := MsbCacheFlush(Msb);
    if Result <> MemstickErrorNone then
      Exit;
  end;
  if Msb^.CacheBlockLba = MsBlockInvalid then
  begin
    Msb^.CacheBlockLba := Lba;
    Msb^.CacheFlushDue := Msb^.Clock() + MsCacheFlushMilliseconds;
    Msb^.CacheFlushArmed := True;
  end;
  CopyMemory(@Msb^.Cache[Page * Msb^.PageSize], Data, Msb^.PageSize);
  Msb^.ValidCachePages := Msb^.ValidCachePages or (QWord(1) shl Page);
  Result := MemstickErrorNone;
end;

function MsbCacheRead(Msb: PMsbCard; Lba, Page: LongInt; Data: PByte): Integer;
var
  Pba: Word;
begin
  Pba := Msb^.LogicalToPhysical[Lba];
  if (Lba = Msb^.CacheBlockLba) and PageIsCached(Msb, Page) then
  begin
    CopyMemory(Data, @Msb^.Cache[Page * Msb^.PageSize], Msb^.PageSize);
    Exit(MemstickErrorNone);
  end;
  Result := MsbReadPage(Msb, Pba, Page, nil, Data);
  if Result <> MemstickErrorNone then
    Exit;
  MsbCacheWrite(Msb, Lba, Page, True, Data);
end;

function MsbFlushIfDue(Msb: PMsbCard; Force: Boolean): Integer;
begin
  Result := MemstickErrorNone;
  if Msb^.CacheBlockLba = MsBlockInvalid then
    Exit;
  if not Force then
  begin
    { The timer fires once (msb_cache_flush_timer): a flush that fails
      leaves the cache for the next block, the next start or a flush
      request, as Linux does. }
    if not Msb^.CacheFlushArmed or (Msb^.Clock() < Msb^.CacheFlushDue) then
      Exit;
    Msb^.CacheFlushArmed := False;
  end;
  Result := MsbCacheFlush(Msb);
end;

procedure MsbStart(Msb: PMsbCard);
begin
  MsbInvalidateWindow(Msb);
  { "Kick cache flush anyway, its harmless". }
  MsbFlushIfDue(Msb, True);
end;

function MsbCapacitySectors(Msb: PMsbCard): QWord;
begin
  Result := QWord(Msb^.PagesInBlock) * QWord(Msb^.LogicalBlockCount) * QWord(Msb^.PageSize div 512);
end;

function MsbTransfer(Msb: PMsbCard; IsWrite: Boolean; Offset, Length: QWord; Buffer: PByte): Integer;
var
  Lba, Page: LongInt;
  Done: QWord;
begin
  Result := MemstickErrorNone;
  if Msb^.PageSize = 0 then
    Exit(ErrorIo);
  Page := LongInt((Offset div QWord(Msb^.PageSize)) mod QWord(Msb^.PagesInBlock));
  Lba := LongInt((Offset div QWord(Msb^.PageSize)) div QWord(Msb^.PagesInBlock));
  Done := 0;
  while Done < Length do
  begin
    if Lba >= Msb^.LogicalBlockCount then
      Exit(ErrorInvalid);
    if IsWrite and (Page = 0) and (Length - Done >= QWord(Msb^.BlockSize)) then
    begin
      if Msb^.CacheBlockLba = Lba then
        MsbCacheDiscard(Msb);
      Result := MsbUpdateBlock(Msb, Lba, Buffer + Done);
      if Result <> MemstickErrorNone then
        Exit;
      Done := Done + QWord(Msb^.BlockSize);
      Inc(Lba);
      Continue;
    end;
    if IsWrite then
      Result := MsbCacheWrite(Msb, Lba, Page, False, Buffer + Done)
    else
      Result := MsbCacheRead(Msb, Lba, Page, Buffer + Done);
    if Result <> MemstickErrorNone then
      Exit;
    Done := Done + QWord(Msb^.PageSize);
    Inc(Page);
    if Page = Msb^.PagesInBlock then
    begin
      Page := 0;
      Inc(Lba);
    end;
  end;
end;

function MsbInitializeCard(Msb: PMsbCard): Integer;
var
  Boot: ^TMsBootPage;
  RawMegabytes: LongInt;
  Host: PMemstickHost;
begin
  Host := Msb^.Card.Host;
  Msb^.Capabilities := 0;
  Msb^.CacheBlockLba := MsBlockInvalid;
  Msb^.ValidCachePages := 0;
  { Linux's ROM-to-ROM range: only the ROM class. }
  if Msb^.Card.Id.CardClass = MemstickClassRom then
    Msb^.ReadOnly := True;
  Result := MsbReset(Msb, False);
  if Result <> MemstickErrorNone then
    Exit;
  if (Host^.Capabilities and MemstickCapParallel4) <> 0 then
    MsbSwitchToParallel(Msb);
  Msb^.PageSize := MsBootPageBytes;
  if MsbReadBootBlocks(Msb) <> MemstickErrorNone then
    Exit(ErrorIo);
  Boot := @Msb^.BootPages[0];
  Msb^.BlockCount := Boot^.NumberOfBlocks;
  Msb^.PageSize := Boot^.PageSize;
  Msb^.PagesInBlock := Boot^.BlockSizeKilobytes * 2;
  Msb^.BlockSize := Msb^.PageSize * Msb^.PagesInBlock;
  { Linux refuses a page above PAGE_SIZE; the cache and its bitmap
    here hold 32 KiB and 64 pages. }
  if (Msb^.PageSize > 4096) or (Msb^.PageSize < 512) or (Msb^.PagesInBlock = 0) or
     (Msb^.PagesInBlock > MsbMostPagesInBlock) or (Msb^.BlockSize > MsbMostBlockBytes) then
    Exit(ErrorInvalid);
  RawMegabytes := (Msb^.BlockSize * Msb^.BlockCount) shr 20;
  MsGeometryFor(RawMegabytes, Msb^.Geometry);
  if Boot^.TransferSupporting = 1 then
    Msb^.Capabilities := Msb^.Capabilities or MemstickCapParallel4;
  if (Boot^.DeviceType and $03) <> 0 then
    Msb^.ReadOnly := True;
  Result := MsbFtlInitialize(Msb);
  if Result <> MemstickErrorNone then
    Exit;
  Result := MsbReadBadBlockTable(Msb, 0);
  if (Result <> MemstickErrorNone) and (Result <> MsbErrorNoMemory) then
    Result := MsbReadBadBlockTable(Msb, 1);
  if Result <> MemstickErrorNone then
    Exit;
  Result := MsbFtlScan(Msb);
  if Result <> MemstickErrorNone then
    Say(Msb, 'Scan of media failed', Result, 0);
end;

end.
