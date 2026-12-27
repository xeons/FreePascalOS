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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The at24 package's chips and read plan, as Linux's at24 (drivers/
  nvmem/at24.c) and regmap-i2c have them, pure for the host tests.

  A chip is its size and flags (at24_chip_data: the table by I2C client
  name, by compatible and by ACPI id). The user-mode driver reaches only
  its own address, so chips that take more than one (24c00, 24c04 and
  larger 8-bit chips, 16-bit chips over 64 KiB) are refused (Linux makes
  dummy clients at the next addresses); the serial number and MAC
  chips' offset adjustment is kept.

  A read goes as at24_read: chunks of at most io_limit (128) bytes, cut
  at the address's end for no-read-rollover chips; each chunk is one
  regmap_bulk_read, whose bus is chosen as regmap_get_i2c_bus does for
  8-bit values: plain I2C (write the offset, read the chunk) if the
  controller has it, else SMBus I2C block reads of at most 31 bytes
  (I2C_SMBUS_BLOCK_MAX - 1, with 8-bit addresses, read and write I2C
  block both there), else byte reads (8-bit addresses).
}
unit At24.Chips;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

const
  At24FlagAddress16 = $80;
  At24FlagReadOnly = $40;
  At24FlagWorldReadable = $20;
  At24FlagTakeEight = $10;
  At24FlagSerial = $08;
  At24FlagMac = $04;
  At24FlagNoReadRollover = $02;
  { at24_io_limit's default, and at24_write_timeout (milliseconds: a
    failed read is retried until then). }
  At24IoLimit = 128;
  At24WriteTimeoutMilliseconds = 25;

type
  TAt24Chip = record
    Name: string;
    ByteLength: LongWord;
    Flags: LongWord;
  end;

  TAt24Access = (At24AccessI2c, At24AccessI2cBlock, At24AccessByte, At24AccessNone);

{ The chip of an I2C client name, compatible ("atmel,24c02") or ACPI id;
  False if unknown. }
function FindAt24Chip(const Name: string; out Chip: TAt24Chip): Boolean;
{ What reads go through on a controller of Functionality. }
function At24AccessOf(Functionality: LongWord; Address16: Boolean): TAt24Access;
{ How many addresses the chip takes (at24_probe's num_addresses). }
function At24AddressCount(constref Chip: TAt24Chip): LongWord;
{ Its dummy clients' spacing (AT24_CHIP_DATA_BS's bank_addr_shift):
  address N is the chip's plus (N shl the shift); 2 for a 24c1025. }
function At24BankShift(constref Chip: TAt24Chip): LongWord;
{ at24_translate_offset: the address index (bank) of Offset, and the
  offset within it. }
procedure At24TranslateOffset(constref Chip: TAt24Chip; Offset: LongWord; out Bank, Within: LongWord);
{ The offset adjustment of the serial and MAC chips (at24_get_offset_adj). }
function At24OffsetAdjust(constref Chip: TAt24Chip): LongWord;
{ The first chunk of a read at Offset of Count bytes (at24_adjust_read_count). }
function At24ChunkLength(constref Chip: TAt24Chip; Offset, Count: LongWord): LongWord;
{ The most one bus read takes (the regmap bus's max_raw_read; 0: none). }
function At24RawReadLimit(Access: TAt24Access): LongWord;
function At24AccessName(Access: TAt24Access): string;

implementation

type
  TChipEntry = record
    Name: string;
    Bits: LongWord;
    Flags: LongWord;
  end;

const
  { at24_ids, at24_of_match and at24_acpi_ids of Linux 7.3: sizes in
    bits (AT24_CHIP_DATA's bytes times 8, as its "2048 / 8"). }
  ChipEntries: array[0..38] of TChipEntry = (
    (Name: '24c00'; Bits: 128; Flags: At24FlagTakeEight),
    (Name: '24c01'; Bits: 1024; Flags: 0),
    (Name: '24cs01'; Bits: 128; Flags: At24FlagSerial or At24FlagReadOnly),
    (Name: '24c02'; Bits: 2048; Flags: 0),
    (Name: '24cs02'; Bits: 128; Flags: At24FlagSerial or At24FlagReadOnly),
    (Name: '24mac402'; Bits: 48; Flags: At24FlagMac or At24FlagReadOnly),
    (Name: '24mac602'; Bits: 64; Flags: At24FlagMac or At24FlagReadOnly),
    (Name: '24aa025e48'; Bits: 48; Flags: At24FlagMac or At24FlagReadOnly),
    (Name: '24aa025e64'; Bits: 64; Flags: At24FlagMac or At24FlagReadOnly),
    (Name: 'spd'; Bits: 2048; Flags: At24FlagReadOnly or At24FlagWorldReadable),
    (Name: '24c04'; Bits: 4096; Flags: 0),
    (Name: '24cs04'; Bits: 128; Flags: At24FlagSerial or At24FlagReadOnly),
    (Name: '24c08'; Bits: 8192; Flags: 0),
    (Name: '24cs08'; Bits: 128; Flags: At24FlagSerial or At24FlagReadOnly),
    (Name: '24c16'; Bits: 16384; Flags: 0),
    (Name: '24cs16'; Bits: 128; Flags: At24FlagSerial or At24FlagReadOnly),
    (Name: '24c32'; Bits: 32768; Flags: At24FlagAddress16),
    (Name: '24c32d-wl'; Bits: 256; Flags: At24FlagAddress16),
    (Name: '24cs32'; Bits: 128; Flags: At24FlagAddress16 or At24FlagSerial or At24FlagReadOnly),
    (Name: '24c64'; Bits: 65536; Flags: At24FlagAddress16),
    (Name: '24c64-wl'; Bits: 256; Flags: At24FlagAddress16),
    (Name: '24c64d-wl'; Bits: 256; Flags: At24FlagAddress16),
    (Name: '24cs64'; Bits: 128; Flags: At24FlagAddress16 or At24FlagSerial or At24FlagReadOnly),
    (Name: '24c128'; Bits: 131072; Flags: At24FlagAddress16),
    (Name: '24c256'; Bits: 262144; Flags: At24FlagAddress16),
    (Name: '24256e-wl'; Bits: 512; Flags: At24FlagAddress16),
    (Name: '24c512'; Bits: 524288; Flags: At24FlagAddress16),
    (Name: '24c1024'; Bits: 1048576; Flags: At24FlagAddress16),
    (Name: '24c1025'; Bits: 1048576; Flags: At24FlagAddress16),
    (Name: '24c2048'; Bits: 2097152; Flags: At24FlagAddress16),
    (Name: 'INT3499'; Bits: 8192; Flags: 0),
    (Name: 'TPF0001'; Bits: 1048576; Flags: At24FlagAddress16),
    { Of the device tree's names, those that differ from the client's. }
    (Name: 'atmel,spd'; Bits: 2048; Flags: At24FlagReadOnly or At24FlagWorldReadable),
    (Name: 'microchip,24aa025e48'; Bits: 48; Flags: At24FlagMac or At24FlagReadOnly),
    (Name: 'microchip,24aa025e64'; Bits: 64; Flags: At24FlagMac or At24FlagReadOnly),
    (Name: 'st,24256e-wl'; Bits: 512; Flags: At24FlagAddress16),
    (Name: 'atmel,24c64d-wl'; Bits: 256; Flags: At24FlagAddress16),
    (Name: 'atmel,24c32d-wl'; Bits: 256; Flags: At24FlagAddress16),
    (Name: 'at24'; Bits: 0; Flags: 0));

function FindAt24Chip(const Name: string; out Chip: TAt24Chip): Boolean;
var
  Index: LongInt;
  Wanted: string;
begin
  Chip := Default(TAt24Chip);
  Wanted := Name;
  for Index := Low(ChipEntries) to High(ChipEntries) do
    if (ChipEntries[Index].Name = Wanted) and (ChipEntries[Index].Bits <> 0) then
    begin
      Chip.Name := ChipEntries[Index].Name;
      Chip.ByteLength := ChipEntries[Index].Bits div 8;
      Chip.Flags := ChipEntries[Index].Flags;
      Exit(True);
    end;
  { "atmel,24c02": the part after the vendor. }
  if (Pos(',', Name) > 0) and (Copy(Name, 1, 6) = 'atmel,') then
    Exit(FindAt24Chip(Copy(Name, 7, MaxInt), Chip));
  Result := False;
end;

function At24AccessOf(Functionality: LongWord; Address16: Boolean): TAt24Access;
const
  BothBlocks = DriverI2cFunctionSmbusReadI2cBlock or DriverI2cFunctionSmbusWriteI2cBlock;
begin
  if (Functionality and DriverI2cFunctionI2c) <> 0 then
    Result := At24AccessI2c
  else if not Address16 and ((Functionality and BothBlocks) = BothBlocks) then
    Result := At24AccessI2cBlock
  else if not Address16 and ((Functionality and DriverI2cFunctionSmbusByteData) <> 0) then
    Result := At24AccessByte
  else
    { 16-bit chips over SMBus (regmap's reg16 buses) are not done. }
    Result := At24AccessNone;
end;

function At24AddressCount(constref Chip: TAt24Chip): LongWord;
var
  Span: LongWord;
begin
  if (Chip.Flags and At24FlagTakeEight) <> 0 then
    Exit(8);
  if (Chip.Flags and At24FlagAddress16) <> 0 then
    Span := 65536
  else
    Span := 256;
  Result := (Chip.ByteLength + Span - 1) div Span;
  if Result = 0 then
    Result := 1;
end;

function At24BankShift(constref Chip: TAt24Chip): LongWord;
begin
  { Only at24_data_24c1025 in Linux 7.3 (i2c id "24c1025", compatible
    "atmel,24c1025"). }
  if (Chip.Name = '24c1025') or (Chip.Name = 'atmel,24c1025') then
    Result := 2
  else
    Result := 0;
end;

procedure At24TranslateOffset(constref Chip: TAt24Chip; Offset: LongWord; out Bank, Within: LongWord);
begin
  if (Chip.Flags and At24FlagAddress16) <> 0 then
  begin
    Bank := Offset shr 16;
    Within := Offset and $FFFF;
  end
  else
  begin
    Bank := Offset shr 8;
    Within := Offset and $FF;
  end;
end;

function At24OffsetAdjust(constref Chip: TAt24Chip): LongWord;
begin
  Result := 0;
  if (Chip.Flags and At24FlagMac) <> 0 then
    { EUI-48 from $9A, EUI-64 from $98. }
    Result := $A0 - Chip.ByteLength
  else if (Chip.Flags and At24FlagSerial) <> 0 then
  begin
    if (Chip.Flags and At24FlagAddress16) <> 0 then
      Result := $0800
    else
      Result := $0080;
  end;
end;

function At24ChunkLength(constref Chip: TAt24Chip; Offset, Count: LongWord): LongWord;
var
  Remainder: LongWord;
begin
  Result := Count;
  if (Chip.Flags and At24FlagNoReadRollover) <> 0 then
  begin
    if (Chip.Flags and At24FlagAddress16) <> 0 then
      Remainder := 65536 - (Offset and $FFFF)
    else
      Remainder := 256 - (Offset and $FF);
    if Result > Remainder then
      Result := Remainder;
  end;
  if Result > At24IoLimit then
    Result := At24IoLimit;
end;

function At24RawReadLimit(Access: TAt24Access): LongWord;
begin
  case Access of
    At24AccessI2cBlock: Result := DriverSmbusBlockMaximum - 1;
    At24AccessByte: Result := 1;
  else
    Result := 0;
  end;
end;

function At24AccessName(Access: TAt24Access): string;
begin
  case Access of
    At24AccessI2c: Result := 'i2c';
    At24AccessI2cBlock: Result := 'smbus-i2c-block';
    At24AccessByte: Result := 'smbus-byte';
  else
    Result := 'none';
  end;
end;

end.
