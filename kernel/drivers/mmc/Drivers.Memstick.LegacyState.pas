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
  The legacy Memory Stick driver's state (Linux 7.3.7's struct
  msb_data in ms_block.h): the registers as last sent, the register
  window, the boot pages, the used and erased block bitmaps with each
  zone's free count (msb_mark_block_used and _unused: a block marked
  twice is a bug that makes the stick read-only), the logical to
  physical table and the one-block write cache.
}
unit Drivers.Memstick.LegacyState;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Memstick.Core,
  Drivers.Memstick.LegacyFormat;

const
  { ms_block's own errors (Linux errno). }
  MsbErrorBadMessage = -74;
  MsbErrorCorrected = -117;
  MsbErrorReadOnly = -30;
  MsbErrorNoMemory = -12;
  MsbErrorTooBig = -27;
  { The biggest block kept (valid_cache_bitmap is one long: 64 pages). }
  MsbMostBlockBytes = 32768;
  MsbMostPagesInBlock = 64;
  MsbMostBlocks = MsMaximumZones * MsBlocksInZone;
  MsbMostLogicalBlocks = MsMaximumZones * MsZoneLogicalBlocks;

type
  TMsbClock = function: QWord;
  TMsbRandom = function: Word;
  TMsbNotice = procedure(Context: Pointer; Text: PChar; Number, Other: LongInt);

  PMsbCard = ^TMsbCard;
  { struct msb_data. }
  TMsbCard = record
    Card: TMemstickCard;
    Clock: TMsbClock;
    Random: TMsbRandom;
    Notice: TMsbNotice;
    NoticeContext: Pointer;
    Capabilities: LongWord;
    ReadOnly: Boolean;
    { The registers as last written or read (msb->regs). }
    Status: TMsStatus;
    Parameter: TMsParameter;
    Extra: TMsExtra;
    { The window (msb->reg_addr, addr_valid). }
    WindowValid: Boolean;
    { The INT poll's deadline (int_polling, int_timeout). }
    InterruptPolling: Boolean;
    InterruptDeadline: QWord;
    CommandValue: Byte;
    CommandNeedsExtra: Boolean;
    { Media. }
    BootPages: array[0..1] of TMsBootPage;
    BootPageBytes: array[0..1, 0..MsBootPageBytes - 1] of Byte;
    BootBlockLocations: array[0..1] of Word;
    BootBlockCount: LongInt;
    PageSize: LongInt;
    BlockSize: LongInt;
    PagesInBlock: LongInt;
    ZoneCount: LongInt;
    BlockCount: LongInt;
    LogicalBlockCount: LongInt;
    Geometry: TMsGeometry;
    { The FTL. }
    UsedBlocks: array[0..MsbMostBlocks div 8 - 1] of Byte;
    ErasedBlocks: array[0..MsbMostBlocks div 8 - 1] of Byte;
    LogicalToPhysical: array[0..MsbMostLogicalBlocks - 1] of Word;
    FreeBlockCount: array[0..MsMaximumZones - 1] of LongInt;
    FtlInitialized: Boolean;
    { The cache: one block. }
    Cache: array[0..MsbMostBlockBytes - 1] of Byte;
    ValidCachePages: QWord;
    CacheBlockLba: LongInt;
    { cache_flush_timer: armed when the cache gets its block (mod_timer),
      disarmed when it fires or the cache is discarded; it fires once. }
    CacheFlushDue: QWord;
    CacheFlushArmed: Boolean;
    BlockBuffer: array[0..MsbMostBlockBytes - 1] of Byte;
    { msb_ftl_scan's overwrite flags. }
    ScanOverwriteFlags: array[0..MsbMostBlocks - 1] of Byte;
    { verify_writes. }
    VerifyWrites: Boolean;
  end;

function MsbTestBit(constref Bits: array of Byte; Index: LongInt): Boolean;
procedure MsbSetBit(var Bits: array of Byte; Index: LongInt);
procedure MsbClearBit(var Bits: array of Byte; Index: LongInt);
{ msb_mark_block_used and msb_mark_block_unused. }
procedure MsbMarkBlockUsed(Msb: PMsbCard; Pba: LongInt);
procedure MsbMarkBlockUnused(Msb: PMsbCard; Pba: LongInt);
{ msb_invalidate_reg_window. }
procedure MsbInvalidateWindow(Msb: PMsbCard);

{ The driver's notice (pr_err, pr_notice) when Notice is set. }
procedure MsbSay(Msb: PMsbCard; Text: PChar; Number, Other: LongInt);

implementation

procedure MsbSay(Msb: PMsbCard; Text: PChar; Number, Other: LongInt);
begin
  if Msb^.Notice <> nil then
    Msb^.Notice(Msb^.NoticeContext, Text, Number, Other);
end;

function MsbTestBit(constref Bits: array of Byte; Index: LongInt): Boolean;
begin
  Result := (Bits[Index shr 3] and (1 shl (Index and 7))) <> 0;
end;

procedure MsbSetBit(var Bits: array of Byte; Index: LongInt);
begin
  Bits[Index shr 3] := Bits[Index shr 3] or (1 shl (Index and 7));
end;

procedure MsbClearBit(var Bits: array of Byte; Index: LongInt);
begin
  Bits[Index shr 3] := Bits[Index shr 3] and not (1 shl (Index and 7));
end;

procedure MsbMarkBlockUsed(Msb: PMsbCard; Pba: LongInt);
begin
  if MsbTestBit(Msb^.UsedBlocks, Pba) then
  begin
    MsbSay(Msb, 'BUG: attempt to mark already used pba as used', Pba, 0);
    Msb^.ReadOnly := True;
    Exit;
  end;
  MsbSetBit(Msb^.UsedBlocks, Pba);
  Dec(Msb^.FreeBlockCount[MsZoneOfPhysical(Pba)]);
end;

procedure MsbMarkBlockUnused(Msb: PMsbCard; Pba: LongInt);
begin
  if not MsbTestBit(Msb^.UsedBlocks, Pba) then
  begin
    MsbSay(Msb, 'BUG: attempt to mark already unused pba as unused', Pba, 0);
    Msb^.ReadOnly := True;
    Exit;
  end;
  MsbClearBit(Msb^.UsedBlocks, Pba);
  Inc(Msb^.FreeBlockCount[MsZoneOfPhysical(Pba)]);
end;

procedure MsbInvalidateWindow(Msb: PMsbCard);
begin
  Msb^.Card.ReadOffset := MsIdOffset;
  Msb^.Card.ReadLength := MsIdBytes;
  Msb^.Card.WriteOffset := MsIdOffset;
  Msb^.Card.WriteLength := MsIdBytes;
  Msb^.WindowValid := False;
end;

end.
