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
  The video BIOS's display paths (docs/architecture/sound.md, "AMD"):
  the display object table (display_object_info_table v1.4 or v1.5)
  gives each connector its first encoder and its records, the I2C
  record its DDC pin by id, and the GPIO pin table that pin's data
  register, from which the DCN's DDC line is known
  (hw_translate_dcn30's offset_to_id). An internal UNIPHY encoder is a
  transmitter, and in DCN the transmitter is the DIG back end of the
  same number (link_factory's translate_encoder_to_transmitter, the
  resources' link_enc_regs[transmitter]). The display controller
  information gives the DCE reference clock (the crystal) the I2C
  engine falls back on. Pure, for the host tests.

  Translated from Linux's drivers/gpu/drm/amd/display/dc/bios/
  bios_parser2.c (bios_parser_get_src_obj, bios_parser_get_i2c_info,
  get_gpio_i2c_info, get_firmware_info_v3_x) and bios_parser_common.c,
  with atomfirmware.h's and ObjectID.h's layouts and values, which carry
  this notice:

  Copyright 2012-15 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.DisplayObjects;

{$mode objfpc}

interface

const
  MaximumAmdDisplayPaths = 16;

  { ObjectID.h. }
  AmdObjectTypeEncoder = 2;
  AmdObjectTypeConnector = 3;
  AmdEncoderUniphy = $1E;
  AmdEncoderUniphy1 = $20;
  AmdEncoderUniphy2 = $21;
  AmdEncoderUniphy3 = $25;
  AmdConnectorSingleLinkDviD = $03;
  AmdConnectorDualLinkDviD = $04;
  AmdConnectorHdmiTypeA = $0C;
  AmdConnectorHdmiTypeB = $0D;
  AmdConnectorDisplayPort = $13;
  AmdConnectorEdp = $14;
  AmdConnectorUsbC = $17;
  { atomfirmware.h's encoder caps. }
  AtomEncoderCapRecordUsbCType = $100;

type
  TAmdDisplayPath = record
    { The BIOS object ids: type << 12, enum << 8, id. }
    ConnectorObject: Word;
    EncoderObject: Word;
    { UNIPHY A..G as 0..6 (the DIG back end); -1 for another encoder. }
    Transmitter: LongInt;
    { The connector's I2C record and its pin's data register (the low
      16 bits of data_a_reg_index, as Linux takes them). }
    HasDdc: Boolean;
    I2cId: Byte;
    DdcRegister: Word;
    { The encoder's ATOM_ENCODER_CAP_RECORD (object table v1.4 only:
      Linux's bios_parser_get_encoder_cap_info has none in v1.5). }
    HasEncoderCaps: Boolean;
    EncoderCaps: LongWord;
    { ATOM_ENCODER_CAP_RECORD_USB_C_TYPE: DP_IS_USB_C. }
    IsUsbC: Boolean;
  end;

  TAmdDisplayPaths = record
    Count: LongInt;
    Paths: array[0..MaximumAmdDisplayPaths - 1] of TAmdDisplayPath;
    { dce_refclk_10khz x 10 (fw_info.pll_info.crystal_frequency, the
      same place in display controller information v4.1 to v4.5); 0
      without the table (the I2C engine then has only
      MICROSECOND_TIME_BASE_DIV, which the video BIOS sets). }
    CrystalKhz: LongWord;
  end;

{ The connectors' paths (those with an encoder) from the image's display
  object table at ObjectTable, the GPIO pin table at PinTable and the
  display controller information at DceTable (offsets from the image's
  start; 0 when the master table has none). False without a v1.4 or
  v1.5 object table. }
function ParseAmdDisplayPaths(Bios: PByte; Size: LongWord; ObjectTable, PinTable, DceTable: Word;
  out Paths: TAmdDisplayPaths): Boolean;
{ translate_encoder_to_transmitter. }
function AmdTransmitterOfEncoder(EncoderObject: Word): LongInt;
function AmdObjectType(ObjectId: Word): Byte;
function AmdObjectEnum(ObjectId: Word): Byte;
function AmdObjectNumber(ObjectId: Word): Byte;
{ The path whose encoder is Transmitter's, -1 if none. }
function FindAmdPathOfTransmitter(constref Paths: TAmdDisplayPaths; Transmitter: LongInt): LongInt;

implementation

uses
  Runtime.Memory;

const
  ObjectTableHeaderBytes = 8;
  PathBytes = 16;
  RecordTypeI2c = 1;
  RecordTypeEncoderCaps = 20;
  EncoderCapsRecordBytes = 6;
  LastRecordType = $FF;
  MaximumRecords = 256;
  I2cRecordBytes = 4;
  PinBytes = 8;
  CommonHeaderBytes = 4;
  I2cHardwareCapable = $80;
  I2cEngineIdMask = $70;
  I2cLaneMask = $0F;
  DceReferenceClockOffset = 12;

function ReadWord(Bios: PByte; Offset: LongWord): Word;
begin
  Result := Word(Bios[Offset]) or (Word(Bios[Offset + 1]) shl 8);
end;

function AmdObjectType(ObjectId: Word): Byte;
begin
  Result := (ObjectId and $F000) shr 12;
end;

function AmdObjectEnum(ObjectId: Word): Byte;
begin
  Result := (ObjectId and $0F00) shr 8;
end;

function AmdObjectNumber(ObjectId: Word): Byte;
begin
  Result := ObjectId and $00FF;
end;

function AmdTransmitterOfEncoder(EncoderObject: Word): LongInt;
var
  Enum: Byte;
begin
  Result := -1;
  if AmdObjectType(EncoderObject) <> AmdObjectTypeEncoder then
    Exit;
  Enum := AmdObjectEnum(EncoderObject);
  case AmdObjectNumber(EncoderObject) of
    AmdEncoderUniphy:
      if Enum = 1 then Result := 0 else if Enum = 2 then Result := 1;
    AmdEncoderUniphy1:
      if Enum = 1 then Result := 2 else if Enum = 2 then Result := 3;
    AmdEncoderUniphy2:
      if Enum = 1 then Result := 4 else if Enum = 2 then Result := 5;
    AmdEncoderUniphy3:
      if Enum = 1 then Result := 6;
  end;
end;

{ get_gpio_i2c_info: the pin whose id matches the record's capability,
  engine and lane bits. }
function FindPin(Bios: PByte; Size: LongWord; PinTable: Word; I2cId: Byte; out Register: Word): Boolean;
var
  TableBytes: LongWord;
  Count: LongWord;
  Index: LongInt;
  Entry: LongWord;
  PinId: Byte;
begin
  Result := False;
  Register := 0;
  if (PinTable = 0) or (LongWord(PinTable) + CommonHeaderBytes > Size) then
    Exit;
  TableBytes := ReadWord(Bios, PinTable);
  if (CommonHeaderBytes + PinBytes > TableBytes) or (LongWord(PinTable) + TableBytes > Size) then
    Exit;
  if Bios[PinTable + 3] <> 1 then
    Exit;
  Count := (TableBytes - CommonHeaderBytes) div PinBytes;
  for Index := 0 to LongInt(Count) - 1 do
  begin
    Entry := PinTable + CommonHeaderBytes + Index * PinBytes;
    PinId := Bios[Entry + 6];
    if ((I2cId and I2cHardwareCapable) = (PinId and I2cHardwareCapable)) and
       ((I2cId and I2cEngineIdMask) = (PinId and I2cEngineIdMask)) and
       ((I2cId and I2cLaneMask) = (PinId and I2cLaneMask)) then
    begin
      Register := ReadWord(Bios, Entry);
      Exit(True);
    end;
  end;
end;

{ bios_parser_get_i2c_info over the connector's records. }
procedure FindDdc(Bios: PByte; Size: LongWord; ObjectTable, PinTable: Word; RecordOffset: Word;
  var Path: TAmdDisplayPath);
var
  Offset: LongWord;
  Count: LongInt;
  RecordType: Byte;
  RecordBytes: Byte;
  Register: Word;
begin
  Offset := LongWord(RecordOffset) + ObjectTable;
  for Count := 1 to MaximumRecords do
  begin
    if Offset + 2 > Size then
      Exit;
    RecordType := Bios[Offset];
    RecordBytes := Bios[Offset + 1];
    if (RecordType = LastRecordType) or (RecordBytes = 0) then
      Exit;
    if (RecordType = RecordTypeI2c) and (RecordBytes >= I2cRecordBytes) and (Offset + I2cRecordBytes <= Size) and
       FindPin(Bios, Size, PinTable, Bios[Offset + 2], Register) then
    begin
      Path.HasDdc := True;
      Path.I2cId := Bios[Offset + 2];
      Path.DdcRegister := Register;
      Exit;
    end;
    Inc(Offset, RecordBytes);
  end;
end;

{ get_encoder_cap_record. }
procedure FindEncoderCaps(Bios: PByte; Size: LongWord; ObjectTable: Word; RecordOffset: Word;
  var Path: TAmdDisplayPath);
var
  Offset: LongWord;
  Count: LongInt;
  RecordType: Byte;
  RecordBytes: Byte;
begin
  Offset := LongWord(RecordOffset) + ObjectTable;
  for Count := 1 to MaximumRecords do
  begin
    if Offset + 2 > Size then
      Exit;
    RecordType := Bios[Offset];
    RecordBytes := Bios[Offset + 1];
    if (RecordType = LastRecordType) or (RecordBytes = 0) then
      Exit;
    if (RecordType = RecordTypeEncoderCaps) and (RecordBytes >= EncoderCapsRecordBytes) and
       (Offset + EncoderCapsRecordBytes <= Size) then
    begin
      Path.HasEncoderCaps := True;
      Path.EncoderCaps := LongWord(ReadWord(Bios, Offset + 2)) or (LongWord(ReadWord(Bios, Offset + 4)) shl 16);
      Path.IsUsbC := (Path.EncoderCaps and AtomEncoderCapRecordUsbCType) <> 0;
      Exit;
    end;
    Inc(Offset, RecordBytes);
  end;
end;

function ParseAmdDisplayPaths(Bios: PByte; Size: LongWord; ObjectTable, PinTable, DceTable: Word;
  out Paths: TAmdDisplayPaths): Boolean;
var
  Minor: Byte;
  Count: LongInt;
  Index: LongInt;
  Entry: LongWord;
  Path: ^TAmdDisplayPath;
  Encoder: Word;
begin
  ZeroMemory(@Paths, SizeOf(Paths));
  if (DceTable <> 0) and (LongWord(DceTable) + DceReferenceClockOffset + 2 <= Size) then
    Paths.CrystalKhz := LongWord(ReadWord(Bios, DceTable + DceReferenceClockOffset)) * 10;
  if (ObjectTable = 0) or (LongWord(ObjectTable) + ObjectTableHeaderBytes > Size) then
    Exit(False);
  Minor := Bios[ObjectTable + 3] and $3F;
  if ((Bios[ObjectTable + 2] and $3F) <> 1) or ((Minor <> 4) and (Minor <> 5)) then
    Exit(False);
  Count := Bios[ObjectTable + 6];
  for Index := 0 to Count - 1 do
  begin
    Entry := LongWord(ObjectTable) + ObjectTableHeaderBytes + LongWord(Index) * PathBytes;
    if Entry + PathBytes > Size then
      Break;
    { v1.4's atom_display_object_path_v2 and v1.5's _v3 share the first
      three words: the connector, its records, the encoder. }
    Encoder := ReadWord(Bios, Entry + 4);
    if (Encoder = 0) or (Paths.Count >= MaximumAmdDisplayPaths) then
      Continue;
    Path := @Paths.Paths[Paths.Count];
    Path^.ConnectorObject := ReadWord(Bios, Entry);
    Path^.EncoderObject := Encoder;
    Path^.Transmitter := AmdTransmitterOfEncoder(Encoder);
    FindDdc(Bios, Size, ObjectTable, PinTable, ReadWord(Bios, Entry + 2), Path^);
    { v1.4's encoder_recordoffset. }
    if Minor = 4 then
      FindEncoderCaps(Bios, Size, ObjectTable, ReadWord(Bios, Entry + 8), Path^);
    Inc(Paths.Count);
  end;
  Result := True;
end;

function FindAmdPathOfTransmitter(constref Paths: TAmdDisplayPaths; Transmitter: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Paths.Count - 1 do
    if Paths.Paths[Index].Transmitter = Transmitter then
      Exit(Index);
  Result := -1;
end;

end.
