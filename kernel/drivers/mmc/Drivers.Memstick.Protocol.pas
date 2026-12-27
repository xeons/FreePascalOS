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
  The Memory Stick protocol's pure parts (Linux's include/linux/
  memstick.h, drivers/memstick/core/memstick.c and mspro_block.c),
  host tested (tools/RtsxUsbTest):

  - the TPCs (transport protocol commands) and the commands SET_CMD
    carries, the INT register's bits, status0's write protect;
  - the register window: the card's registers are reached through a
    read and a write window (SET_RW_REG_ADRS: read offset and length,
    write offset and length); the status register (4 bytes) at 0, the
    ID register (type, interface mode, category, class) at 4, the
    parameter register at 16 (Memory Stick PRO's: system, BE16 data
    count, BE32 data address, TPC parameter - 8 bytes);
  - a card's identity and the drivers that take it (memstick_dev_match:
    mspro_block takes type PRO, category storage/Duo, class Duo; ms_block
    the legacy sticks, type FFh, category FFh, class FFh or 01h-03h);
  - a Memory Stick PRO's attributes (mspro_block_read_attributes): the
    first page has the signature A5C3h, the entry count (at most 41
    used) and 12-byte entries (BE32 address, BE32 size, id) after a
    16-byte header; an entry outside the page read so far is read with
    its own range of whole pages; the system information (id 10h:
    block size, block count, user block count, page size, unit size,
    serial number...) and the device information (id 30h: cylinders,
    heads, sectors per track) give the disk; its size in 512-byte
    sectors is user blocks x block size x (unit size / 512).
}
unit Drivers.Memstick.Protocol;

{$mode objfpc}
{$pointermath on}

interface

const
  { TPCs (enum memstick_tpc). }
  MsTpcReadLongData = $02;
  MsTpcReadRegister = $04;
  MsTpcGetInterrupt = $07;
  MsTpcSetReadWriteRegisterAddress = $08;
  MsTpcExSetCommand = $09;
  MsTpcWriteRegister = $0B;
  MsTpcWriteLongData = $0D;
  MsTpcSetCommand = $0E;

  { Memory Stick PRO commands (MSPRO_CMD_*). }
  MsproCommandReadData = $20;
  MsproCommandWriteData = $21;
  MsproCommandReadAttributes = $24;
  MsproCommandStop = $25;

  { The INT register (MEMSTICK_INT_*). }
  MemstickInterruptCommandNak = $01;
  MemstickInterruptBufferRequest = $20;
  MemstickInterruptError = $40;
  MemstickInterruptCommandEnd = $80;
  { Status register 0's write protect (MEMSTICK_STATUS0_WP). }
  MemstickStatus0WriteProtect = $01;

  { The parameter register's system byte (MEMSTICK_SYS_*). }
  MemstickSystemParallel4 = $00;
  MemstickSystemParallel8 = $40;
  MemstickSystemSerial = $80;

  { Register offsets and sizes (struct ms_register, mspro_register). }
  MemstickStatusOffset = 0;
  MemstickStatusBytes = 4;
  MemstickIdOffset = 4;
  MemstickIdBytes = 4;
  MemstickParameterOffset = 16;
  MsproParameterBytes = 8;
  { Byte 2 of the status register: status0. }
  MemstickStatus0Index = 2;

  { The card's identity (MEMSTICK_TYPE_*, _CATEGORY_*, _CLASS_*). }
  MemstickTypeLegacy = $FF;
  MemstickTypeDuo = $00;
  MemstickTypePro = $01;
  MemstickCategoryStorage = $FF;
  MemstickCategoryStorageDuo = $00;
  MemstickClassFlash = $FF;
  MemstickClassDuo = $00;
  MemstickClassRom = $01;
  MemstickClassReadOnly = $02;
  MemstickClassWriteProtected = $03;

  { Attributes (mspro_block.c). }
  MsproAttributeSignature = $A5C3;
  MsproMaximumAttributes = 41;
  MsproAttributeHeaderBytes = 16;
  MsproAttributeEntryBytes = 12;
  MsproAttributeSystemInfo = $10;
  MsproAttributeModelName = $15;
  MsproAttributeDeviceInfo = $30;
  MsproSystemInfoBytes = 96;
  MsproDeviceInfoBytes = 16;
  MsproPageBytes = 512;

type
  TMemstickId = record
    CardType: Byte;
    InterfaceMode: Byte;
    Category: Byte;
    CardClass: Byte;
  end;

  TMemstickCardKind = (MemstickCardUnknown, MemstickCardPro, MemstickCardLegacy);

  TMsproAttributeEntry = record
    Address: LongWord;
    Size: LongWord;
    Id: Byte;
  end;

  TMsproSystemInfo = record
    CardClass: Byte;
    BlockSize: Word;
    BlockCount: Word;
    UserBlockCount: Word;
    PageSize: Word;
    SerialNumber: LongWord;
    UnitSize: Word;
    InterfaceType: Byte;
    DeviceType: Byte;
  end;

  TMsproDeviceInfo = record
    Cylinders: Word;
    Heads: Word;
    BytesPerTrack: Word;
    BytesPerSector: Word;
    SectorsPerTrack: Word;
  end;

  { A range of whole pages to read for an attribute. }
  TMsproAttributeRange = record
    Offset: LongWord;
    Length: LongWord;
  end;

{ SET_RW_REG_ADRS's four bytes (struct ms_register_addr). }
procedure EncodeRegisterAddress(ReadOffset, ReadLength, WriteOffset, WriteLength: Byte; Bytes: PByte);
{ The ID register's four bytes. }
function DecodeMemstickId(Bytes: PByte): TMemstickId;
{ Which driver takes the card (memstick_dev_match over mspro_block's
  and ms_block's tables). }
function MemstickCardKind(constref Id: TMemstickId): TMemstickCardKind;
{ The parameter register for a transfer (h_mspro_block_setup_cmd) or an
  interface switch (Count and Address 0). }
procedure EncodeMsproParameter(System: Byte; PageCount: Word; PageAddress: LongWord; Bytes: PByte);
{ True for a TPC that writes (memstick_init_req: tpc & 8). }
function TpcWrites(Tpc: Byte): Boolean;
{ True for SET_CMD and EX_SET_CMD (need_card_int). }
function TpcNeedsInterrupt(Tpc: Byte): Boolean;
{ The attribute page's header: False without the signature; Count the
  entries to use (at most 41). }
function ParseAttributeHeader(Page: PByte; out Count: Integer): Boolean;
function ParseAttributeEntry(Page: PByte; Index: Integer): TMsproAttributeEntry;
{ The entry within the pages read [LoadedOffset, +PageSize) (the first
  page's test in mspro_block_read_attributes)? }
function AttributeInPage(constref Entry: TMsproAttributeEntry; LoadedOffset, PageSize: LongWord): Boolean;
{ The pages to read for Entry. }
function AttributeRange(constref Entry: TMsproAttributeEntry; PageSize: LongWord): TMsproAttributeRange;
function ParseSystemInfo(Data: PByte): TMsproSystemInfo;
function ParseDeviceInfo(Data: PByte): TMsproDeviceInfo;
{ mspro_block_init_disk's capacity in 512-byte sectors. }
function MsproCapacitySectors(constref Info: TMsproSystemInfo): QWord;

implementation

function BigEndian16(Data: PByte): Word;
begin
  Result := (Word(Data[0]) shl 8) or Data[1];
end;

function BigEndian32(Data: PByte): LongWord;
begin
  Result := (LongWord(Data[0]) shl 24) or (LongWord(Data[1]) shl 16) or (LongWord(Data[2]) shl 8) or Data[3];
end;

procedure EncodeRegisterAddress(ReadOffset, ReadLength, WriteOffset, WriteLength: Byte; Bytes: PByte);
begin
  Bytes[0] := ReadOffset;
  Bytes[1] := ReadLength;
  Bytes[2] := WriteOffset;
  Bytes[3] := WriteLength;
end;

function DecodeMemstickId(Bytes: PByte): TMemstickId;
begin
  Result.CardType := Bytes[0];
  Result.InterfaceMode := Bytes[1];
  Result.Category := Bytes[2];
  Result.CardClass := Bytes[3];
end;

function MemstickCardKind(constref Id: TMemstickId): TMemstickCardKind;
begin
  Result := MemstickCardUnknown;
  if (Id.CardType = MemstickTypePro) and (Id.Category = MemstickCategoryStorageDuo) and
     (Id.CardClass = MemstickClassDuo) then
    Exit(MemstickCardPro);
  if (Id.CardType = MemstickTypeLegacy) and (Id.Category = MemstickCategoryStorage) and
     ((Id.CardClass = MemstickClassFlash) or (Id.CardClass = MemstickClassRom) or
      (Id.CardClass = MemstickClassReadOnly) or (Id.CardClass = MemstickClassWriteProtected)) then
    Result := MemstickCardLegacy;
  { msb_id_tbl's last entry: the Duo (type, category and class 00h). }
  if (Id.CardType = MemstickTypeDuo) and (Id.Category = MemstickCategoryStorageDuo) and
     (Id.CardClass = MemstickClassDuo) then
    Result := MemstickCardLegacy;
end;

procedure EncodeMsproParameter(System: Byte; PageCount: Word; PageAddress: LongWord; Bytes: PByte);
begin
  Bytes[0] := System;
  Bytes[1] := Byte(PageCount shr 8);
  Bytes[2] := Byte(PageCount);
  Bytes[3] := Byte(PageAddress shr 24);
  Bytes[4] := Byte(PageAddress shr 16);
  Bytes[5] := Byte(PageAddress shr 8);
  Bytes[6] := Byte(PageAddress);
  Bytes[7] := 0;
end;

function TpcWrites(Tpc: Byte): Boolean;
begin
  Result := (Tpc and 8) <> 0;
end;

function TpcNeedsInterrupt(Tpc: Byte): Boolean;
begin
  Result := (Tpc = MsTpcSetCommand) or (Tpc = MsTpcExSetCommand);
end;

function ParseAttributeHeader(Page: PByte; out Count: Integer): Boolean;
begin
  Count := 0;
  if BigEndian16(Page) <> MsproAttributeSignature then
    Exit(False);
  Count := Page[4];
  if Count > MsproMaximumAttributes then
    Count := MsproMaximumAttributes;
  Result := True;
end;

function ParseAttributeEntry(Page: PByte; Index: Integer): TMsproAttributeEntry;
var
  Entry: PByte;
begin
  Entry := Page + MsproAttributeHeaderBytes + Index * MsproAttributeEntryBytes;
  Result.Address := BigEndian32(Entry);
  Result.Size := BigEndian32(Entry + 4);
  Result.Id := Entry[8];
end;

function AttributeInPage(constref Entry: TMsproAttributeEntry; LoadedOffset, PageSize: LongWord): Boolean;
begin
  Result := (Entry.Size <> 0) and (Entry.Address div PageSize = LoadedOffset div PageSize) and
    ((Entry.Address + Entry.Size - 1) div PageSize = LoadedOffset div PageSize);
end;

function AttributeRange(constref Entry: TMsproAttributeEntry; PageSize: LongWord): TMsproAttributeRange;
begin
  Result.Offset := (Entry.Address div PageSize) * PageSize;
  Result.Length := ((Entry.Address + Entry.Size) div PageSize + 1) * PageSize - Result.Offset;
end;

function ParseSystemInfo(Data: PByte): TMsproSystemInfo;
begin
  Result.CardClass := Data[0];
  Result.BlockSize := BigEndian16(Data + 2);
  Result.BlockCount := BigEndian16(Data + 4);
  Result.UserBlockCount := BigEndian16(Data + 6);
  Result.PageSize := BigEndian16(Data + 8);
  Result.SerialNumber := BigEndian32(Data + 20);
  Result.UnitSize := BigEndian16(Data + 44);
  Result.InterfaceType := Data[51];
  Result.DeviceType := Data[56];
end;

function ParseDeviceInfo(Data: PByte): TMsproDeviceInfo;
begin
  Result.Cylinders := BigEndian16(Data);
  Result.Heads := BigEndian16(Data + 2);
  Result.BytesPerTrack := BigEndian16(Data + 4);
  Result.BytesPerSector := BigEndian16(Data + 6);
  Result.SectorsPerTrack := BigEndian16(Data + 8);
end;

function MsproCapacitySectors(constref Info: TMsproSystemInfo): QWord;
begin
  Result := QWord(Info.UserBlockCount) * Info.BlockSize * (Info.UnitSize shr 9);
end;

end.
