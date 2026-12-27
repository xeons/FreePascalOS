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
  The legacy Memory Stick's facts (Linux 7.3.7's ms_block.h and
  include/linux/memstick.h), host tested (tools/MemstickLegacyTest):

  - the registers: status at 0 (reserved, INT, status0, status1), the
    ID at 4, the parameter register at 16 (system, block address high
    byte, block address big endian, CP, page) and the extra data at 22
    (overwrite flag, management flag, logical address big endian);
  - the commands SET_CMD carries and the extra data's flags;
  - the boot page (512 bytes: header, system entry, attributes) and its
    big-endian fields;
  - zones: 512 blocks each, the first with 494 logical blocks and the
    others 496 (two blocks of every zone are spare);
  - the CHS table for the sizes it knows.
}
unit Drivers.Memstick.LegacyFormat;

{$mode objfpc}
{$pointermath on}

interface

const
  { MS_CMD_*. }
  MsCommandBlockEnd = $33;
  MsCommandReset = $3C;
  MsCommandBlockWrite = $55;
  MsCommandSleep = $5A;
  MsCommandBlockErase = $99;
  MsCommandBlockRead = $AA;
  MsCommandClearBuffer = $C3;
  MsCommandFlashStop = $CC;

  { The INT register's bits ms_block uses (MEMSTICK_INT_*). }
  MsInterruptCommandNak = $01;
  MsInterruptBufferRequest = $20;
  MsInterruptError = $40;
  MsInterruptCommandEnd = $80;

  { Status 1 (MEMSTICK_STATUS1_*): the uncorrectable errors (UCFG,
    UCEX, UCDT) and the corrected ones (FGER, EXER, DTER). }
  MsStatus1Uncorrectable = $01 or $04 or $10;
  MsStatus1Corrected = $02 or $08 or $20;

  { The parameter register: system (MEMSTICK_SYS_PAM, _BAMD) and CP. }
  MsSystemParallel = $08;
  MsSystemBlockAddressMode = $80;
  MsCpBlock = $00;
  MsCpPage = $20;
  MsCpExtra = $40;
  MsCpOverwrite = $80;

  { The extra data's flags (MEMSTICK_OVERWRITE_*, _MANAGEMENT_*). }
  MsOverwriteUpdateStatus = $10;
  MsOverwritePageStatus1 = $20;
  MsOverwritePageStatus0 = $40;
  MsOverwriteBlockStatus = $80;
  MsOverwritePagesNormal = MsOverwritePageStatus1 or MsOverwritePageStatus0;
  MsManagementSystem = $04;
  MsManagementConversionTable = $08;
  MsManagementCopyControl1 = $10;
  MsManagementCopyControl0 = $20;
  MsManagementNormal = MsManagementSystem or MsManagementCopyControl1 or MsManagementCopyControl0;

  { Register offsets and sizes (struct ms_register). }
  MsStatusOffset = 0;
  MsStatusBytes = 4;
  MsIdOffset = 4;
  MsIdBytes = 4;
  MsParameterOffset = 16;
  MsParameterBytes = 6;
  MsExtraOffset = 22;
  MsExtraBytes = 4;

  { ms_block.h. }
  MsBlockMaximumBootAddress = $000C;
  MsBlockBootId = $0001;
  MsBlockInvalid = $FFFF;
  MsMaximumZones = 16;
  MsBlocksInZone = 512;
  MsBootPageBytes = 512;
  MsFirstZoneLogicalBlocks = 494;
  MsZoneLogicalBlocks = 496;
  { The flush timer (cache_flush_timeout) and the INT poll's limit. }
  MsCacheFlushMilliseconds = 1000;
  MsInterruptTimeoutMilliseconds = 500;

type
  { struct ms_status_register. }
  TMsStatus = record
    Reserved: Byte;
    Interrupt: Byte;
    Status0: Byte;
    Status1: Byte;
  end;

  { struct ms_param_register, the block address in host order. }
  TMsParameter = record
    System: Byte;
    BlockAddressHigh: Byte;
    BlockAddress: Word;
    Cp: Byte;
    PageAddress: Byte;
  end;

  { struct ms_extra_data_register, the address in host order. }
  TMsExtra = record
    OverwriteFlag: Byte;
    ManagementFlag: Byte;
    LogicalAddress: Word;
  end;

  { What ms_block uses of struct ms_boot_page (the big-endian fields
    in host order, as msb_fix_boot_page_endianness leaves them). }
  TMsBootPage = record
    BlockId: Word;
    FormatReserved: Word;
    DataEntry: Byte;
    DisabledBlockStart: LongWord;
    DisabledBlockSize: LongWord;
    DisabledBlockType: Byte;
    CisIdiStart: LongWord;
    CisIdiSize: LongWord;
    MemorystickClass: Byte;
    BlockSizeKilobytes: Word;
    NumberOfBlocks: Word;
    NumberOfEffectiveBlocks: Word;
    PageSize: Word;
    ExtraDataSize: Byte;
    MemoryManufacturer: Word;
    MemoryDevice: Word;
    ImplementedCapacity: Word;
    ControllerNumber: Word;
    ControllerFunction: Word;
    TransferSupporting: Byte;
    FormatType: Byte;
    Application: Byte;
    DeviceType: Byte;
  end;

  { struct hd_geometry from chs_table. }
  TMsGeometry = record
    Cylinders: Word;
    Heads: Byte;
    Sectors: Byte;
  end;

const
  { Offsets in the boot page. }
  MsBootBlockIdOffset = 0;
  MsBootDataEntryOffset = 188;
  MsBootSystemEntryOffset = 368;
  MsBootAttributesOffset = 416;

procedure EncodeMsParameter(constref Parameter: TMsParameter; Bytes: PByte);
procedure EncodeMsExtra(constref Extra: TMsExtra; Bytes: PByte);
function DecodeMsExtra(Bytes: PByte): TMsExtra;
function DecodeMsStatus(Bytes: PByte): TMsStatus;
{ The boot page's block id (be16_to_cpu(page->header.block_id)). }
function MsBootBlockId(Page: PByte): Word;
function ParseMsBootPage(Page: PByte): TMsBootPage;
{ msb_get_zone_from_lba and msb_get_zone_from_pba. }
function MsZoneOfLogical(Lba: LongInt): LongInt;
function MsZoneOfPhysical(Pba: LongInt): LongInt;
{ zone_count * 496 - 2. }
function MsLogicalBlockCount(ZoneCount: LongInt): LongInt;
{ chs_table: False for a size it does not list. }
function MsGeometryFor(RawMegabytes: LongInt; out Geometry: TMsGeometry): Boolean;

implementation

function BigEndian16(Data: PByte): Word;
begin
  Result := (Word(Data[0]) shl 8) or Data[1];
end;

function BigEndian32(Data: PByte): LongWord;
begin
  Result := (LongWord(Data[0]) shl 24) or (LongWord(Data[1]) shl 16) or (LongWord(Data[2]) shl 8) or Data[3];
end;

procedure EncodeMsParameter(constref Parameter: TMsParameter; Bytes: PByte);
begin
  Bytes[0] := Parameter.System;
  Bytes[1] := Parameter.BlockAddressHigh;
  Bytes[2] := Byte(Parameter.BlockAddress shr 8);
  Bytes[3] := Byte(Parameter.BlockAddress);
  Bytes[4] := Parameter.Cp;
  Bytes[5] := Parameter.PageAddress;
end;

procedure EncodeMsExtra(constref Extra: TMsExtra; Bytes: PByte);
begin
  Bytes[0] := Extra.OverwriteFlag;
  Bytes[1] := Extra.ManagementFlag;
  Bytes[2] := Byte(Extra.LogicalAddress shr 8);
  Bytes[3] := Byte(Extra.LogicalAddress);
end;

function DecodeMsExtra(Bytes: PByte): TMsExtra;
begin
  Result.OverwriteFlag := Bytes[0];
  Result.ManagementFlag := Bytes[1];
  Result.LogicalAddress := BigEndian16(Bytes + 2);
end;

function DecodeMsStatus(Bytes: PByte): TMsStatus;
begin
  Result.Reserved := Bytes[0];
  Result.Interrupt := Bytes[1];
  Result.Status0 := Bytes[2];
  Result.Status1 := Bytes[3];
end;

function MsBootBlockId(Page: PByte): Word;
begin
  Result := BigEndian16(Page + MsBootBlockIdOffset);
end;

function ParseMsBootPage(Page: PByte): TMsBootPage;
var
  Entry, Attributes: PByte;
begin
  Result.BlockId := BigEndian16(Page);
  Result.FormatReserved := BigEndian16(Page + 2);
  Result.DataEntry := Page[MsBootDataEntryOffset];
  Entry := Page + MsBootSystemEntryOffset;
  Result.DisabledBlockStart := BigEndian32(Entry);
  Result.DisabledBlockSize := BigEndian32(Entry + 4);
  Result.DisabledBlockType := Entry[8];
  Result.CisIdiStart := BigEndian32(Entry + 12);
  Result.CisIdiSize := BigEndian32(Entry + 16);
  Attributes := Page + MsBootAttributesOffset;
  Result.MemorystickClass := Attributes[0];
  Result.BlockSizeKilobytes := BigEndian16(Attributes + 2);
  Result.NumberOfBlocks := BigEndian16(Attributes + 4);
  Result.NumberOfEffectiveBlocks := BigEndian16(Attributes + 6);
  Result.PageSize := BigEndian16(Attributes + 8);
  Result.ExtraDataSize := Attributes[10];
  Result.MemoryManufacturer := BigEndian16(Attributes + 28);
  Result.MemoryDevice := BigEndian16(Attributes + 30);
  Result.ImplementedCapacity := BigEndian16(Attributes + 32);
  Result.ControllerNumber := BigEndian16(Attributes + 38);
  Result.ControllerFunction := BigEndian16(Attributes + 40);
  Result.TransferSupporting := Attributes[51];
  Result.FormatType := Attributes[54];
  Result.Application := Attributes[55];
  Result.DeviceType := Attributes[56];
end;

function MsZoneOfLogical(Lba: LongInt): LongInt;
begin
  if Lba < MsFirstZoneLogicalBlocks then
    Exit(0);
  Result := (Lba - MsFirstZoneLogicalBlocks) div MsZoneLogicalBlocks + 1;
end;

function MsZoneOfPhysical(Pba: LongInt): LongInt;
begin
  Result := Pba div MsBlocksInZone;
end;

function MsLogicalBlockCount(ZoneCount: LongInt): LongInt;
begin
  Result := ZoneCount * MsZoneLogicalBlocks - 2;
end;

type
  TChsEntry = record
    Megabytes: Word;
    Sectors: Byte;
    Cylinders: Word;
    Heads: Byte;
  end;

const
  ChsTable: array[0..5] of TChsEntry = (
    (Megabytes: 4; Sectors: 16; Cylinders: 247; Heads: 2),
    (Megabytes: 8; Sectors: 16; Cylinders: 495; Heads: 2),
    (Megabytes: 16; Sectors: 16; Cylinders: 495; Heads: 4),
    (Megabytes: 32; Sectors: 16; Cylinders: 991; Heads: 4),
    (Megabytes: 64; Sectors: 16; Cylinders: 991; Heads: 8),
    (Megabytes: 128; Sectors: 16; Cylinders: 991; Heads: 16));

function MsGeometryFor(RawMegabytes: LongInt; out Geometry: TMsGeometry): Boolean;
var
  Index: Integer;
begin
  Geometry.Cylinders := 0;
  Geometry.Heads := 0;
  Geometry.Sectors := 0;
  for Index := Low(ChsTable) to High(ChsTable) do
    if ChsTable[Index].Megabytes = RawMegabytes then
    begin
      Geometry.Cylinders := ChsTable[Index].Cylinders;
      Geometry.Heads := ChsTable[Index].Heads;
      Geometry.Sectors := ChsTable[Index].Sectors;
      Exit(True);
    end;
  Result := False;
end;

end.
