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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Realtek rtw89 firmware files (rtw89's fw.c: rtw89_mfw_recognize,
  rtw89_fw_hdr_parser_v0, __parse_security_section,
  rtw89_fw_recognize_elements, rtw89_build_phy_tbl_from_elm):

    - the MFW container: signature 0xFF, the number of firmware images,
      and per image its chip version (CV), type (1 normal, 3 WoWLAN, 5
      normal "CE", 255 log format), whether it is for manufacturing, and
      its place; the driver takes the image of the type with the highest
      CV not above the chip's;
    - an image's header (version 0, the AX chips): the version, the
      sections (download address, length, checksum, redownload, type)
      and their security parts (signatures, or a formatted MSS key
      pool), an optional dynamic header;
    - the elements after the images (from firmware format 1): BB and RF
      register tables, power tables, ... aligned to 16 bytes; the PHY
      register tables (BB_REG, BB_GAIN, RADIO_A/B, RF_NCTL) are pairs of
      address and data the driver writes (RealtekWireless.PhyTables),
      so the tables come with linux-firmware's file instead of the
      driver.

  Pure: the host test parses linux-firmware's own files.
}
unit RealtekWireless.FirmwareFile;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumFirmwareSections = 10;
  MaximumFirmwareElements = 48;
  FirmwareTypeNormal = 1;
  FirmwareTypeWowlan = 3;
  FirmwareTypeNormalCe = 5;
  FirmwareTypeLogFormat = 255;

  ElementBbRegisters = 2;
  ElementBbGain = 3;
  ElementRadioA = 4;
  ElementRadioB = 5;
  ElementRadioC = 6;
  ElementRadioD = 7;
  ElementRfNctl = 8;

  SecuritySectionType = 9;
  SectionPartBytes = 2020;
  SectionChecksumBytes = 8;
  SecuritySignatureBytes = 512;

type
  TRealtekSection = record
    SectionType: Byte;
    Length: LongWord;
    DownloadAddress: LongWord;
    Redownload: Boolean;
    { Security sections after the first (and those the chip's keys do
      not match) are not sent. }
    Ignore: Boolean;
    Offset: LongWord;
  end;

  TRealtekImage = record
    Valid: Boolean;
    Problem: PChar;
    Data: PByte;
    Size: LongWord;
    Cv: Byte;
    ImageType: Byte;
    Major, Minor, SubVersion, SubIndex: Byte;
    HeaderVersion: Byte;
    HeaderLength: LongWord;
    DynamicHeader: Boolean;
    SectionCount: Integer;
    Sections: array[0..MaximumFirmwareSections - 1] of TRealtekSection;
  end;

  TRealtekElement = record
    Identifier: LongWord;
    { The element's body after the 24-byte header (for register tables:
      index byte, 7 reserved, then address/data pairs). }
    Body: PByte;
    Size: LongWord;
    Version: array[0..3] of Byte;
    ApplicationId: Word;
  end;

  TRealtekFirmware = record
    Container: Boolean;
    ImageCount: Integer;
    ElementCount: Integer;
    Elements: array[0..MaximumFirmwareElements - 1] of TRealtekElement;
    ContainerEnd: LongWord;
  end;

{ The container and its elements. }
function ParseRealtekContainer(Data: PByte; Size: LongWord; out Firmware: TRealtekFirmware): Boolean;
{ The image of ImageType for chip version Cv (the highest CV not above
  it, not a manufacturing one), its header parsed. }
function SelectRealtekImage(Data: PByte; Size: LongWord; ImageType, Cv: Byte; out Image: TRealtekImage): Boolean;
{ A register table element: its pairs (Pairs points at the first
  address); False if Element is no such table. RadioPath: the RF path
  of a RADIO element. }
function RegisterTableOf(const Element: TRealtekElement; out Pairs: PByte; out Count: Integer;
  out RadioPath: Integer): Boolean;
{ What the firmware-header H2C carries (__rtw89_fw_download_hdr for a
  version-0 header): the header without its dynamic part, the part size
  in word 7 set to the 2020 bytes each section piece has. The bytes
  written to Buffer, 0 if Capacity is too small. }
function DownloadHeader(const Image: TRealtekImage; Buffer: PByte; Capacity: Integer): Integer;
{ How many pieces of SectionPartBytes the sections not ignored make. }
function DownloadPieceCount(const Image: TRealtekImage): Integer;

implementation

uses
  IntelWireless.Bytes;

const
  ContainerSignature = $FF;
  ContainerHeaderBytes = 16;
  ContainerEntryBytes = 16;
  HeaderBytes = 32;
  SectionHeaderBytes = 16;
  { sizeof(struct rtw89_fw_element_hdr): 24 bytes and the union's
    8-byte prefix (a register table's index part); size counts what
    follows. }
  ElementHeaderBytes = 32;
  ElementPrefixOffset = 24;
  ElementAlignment = 16;
  FormattedMssc = $FF;
  MssPoolHeaderBytes = 32;
  MssDefaultKeySets = 8;
  MssSignature: array[0..7] of Byte = ($4D, $53, $53, $4B, $50, $4F, $4F, $4C);

function ReadLong(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function ReadWord(Data: PByte; Offset: LongWord): Word;
begin
  Result := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
end;

function SameBytes(First, Second: PByte; Count: Integer): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

function AlignUp(Value, Alignment: LongWord): LongWord;
begin
  Result := (Value + Alignment - 1) and not (Alignment - 1);
end;

function ParseRealtekContainer(Data: PByte; Size: LongWord; out Firmware: TRealtekFirmware): Boolean;
var
  Index: Integer;
  Entry, EndOfImage, Offset, ElementSize: LongWord;
begin
  FillChar(Firmware, SizeOf(Firmware), 0);
  Result := False;
  if (Size < ContainerHeaderBytes) or (Data[0] <> ContainerSignature) then
  begin
    { A legacy file: one normal image, no elements. }
    Firmware.ImageCount := 1;
    Firmware.ContainerEnd := Size;
    Exit(Size > HeaderBytes);
  end;
  Firmware.Container := True;
  Firmware.ImageCount := Data[1];
  if (Firmware.ImageCount = 0) or (ContainerHeaderBytes + LongWord(Firmware.ImageCount) * ContainerEntryBytes > Size) then
    Exit;
  { rtw89_mfw_get_size: the last image's end. }
  Entry := ContainerHeaderBytes + LongWord(Firmware.ImageCount - 1) * ContainerEntryBytes;
  EndOfImage := ReadLong(Data, Entry + 4) + ReadLong(Data, Entry + 8);
  if EndOfImage > Size then
    Exit;
  Firmware.ContainerEnd := EndOfImage;
  Offset := AlignUp(EndOfImage, ElementAlignment);
  while (Offset + ElementHeaderBytes < Size) and (Firmware.ElementCount < MaximumFirmwareElements) do
  begin
    ElementSize := ReadLong(Data, Offset + 4);
    if Offset + ElementSize >= Size then
      Break;
    Index := Firmware.ElementCount;
    Firmware.Elements[Index].Identifier := ReadLong(Data, Offset);
    Firmware.Elements[Index].Size := ElementSize;
    Move(Data[Offset + 8], Firmware.Elements[Index].Version[0], 4);
    Firmware.Elements[Index].ApplicationId := ReadWord(Data, Offset + 12);
    Firmware.Elements[Index].Body := Data + Offset + ElementPrefixOffset;
    Inc(Firmware.ElementCount);
    Offset := AlignUp(Offset + ElementHeaderBytes + ElementSize, ElementAlignment);
  end;
  Result := True;
end;

{ __parse_security_section for a device without secure boot: how long
  the section's security part is, and whether it is to be left out. }
function SecurityLength(Data: PByte; Size: LongWord; const Section: TRealtekSection; Mssc: LongWord;
  out Length: LongWord; var SecureSectionSeen: Boolean; out Ignore: Boolean): Boolean;
var
  Pool, RemapBytes, KeySignature: LongWord;
begin
  Result := False;
  Ignore := False;
  if (Mssc and $FF) = FormattedMssc then
  begin
    Pool := Section.Offset + Section.Length;
    if Pool + MssPoolHeaderBytes > Size then
      Exit;
    if not SameBytes(Data + Pool, @MssSignature[0], 8) then
      Exit;
    { rmpfmt must be the bitmask format (0). }
    if Data[Pool + 20] <> 0 then
      Exit;
    RemapBytes := (LongWord(ReadWord(Data, Pool + 26)) * ReadWord(Data, Pool + 24) * Data[Pool + 21]) shr 3;
    if Data[Pool + 16] <> 0 then
      Inc(RemapBytes, MssDefaultKeySets);
    if RemapBytes + MssPoolHeaderBytes <> ReadLong(Data, Pool + 12) then
      Exit;
    KeySignature := ReadWord(Data, Section.Offset + 60) shr 2;
    if KeySignature = 0 then
      KeySignature := 512;
    Length := MssPoolHeaderBytes + RemapBytes + LongWord(ReadWord(Data, Pool + 22)) * KeySignature;
  end
  else
    Length := Mssc * SecuritySignatureBytes;
  { Only the first security section is sent without secure boot. }
  if SecureSectionSeen then
    Ignore := True;
  SecureSectionSeen := True;
  Result := True;
end;

function ParseImageHeader(var Image: TRealtekImage): Boolean;
var
  Data: PByte;
  Size, Word1, Word3, Word6, Word7, BaseLength, Position, Mssc, Extra: LongWord;
  Index: Integer;
  Section: ^TRealtekSection;
  Seen, Ignore: Boolean;
begin
  Result := False;
  Data := Image.Data;
  Size := Image.Size;
  if Size < HeaderBytes then
  begin
    Image.Problem := 'the header is truncated';
    Exit;
  end;
  Word1 := ReadLong(Data, 4);
  Word3 := ReadLong(Data, 12);
  Word6 := ReadLong(Data, 24);
  Word7 := ReadLong(Data, 28);
  Image.Major := Word1 and $FF;
  Image.Minor := (Word1 shr 8) and $FF;
  Image.SubVersion := (Word1 shr 16) and $FF;
  Image.SubIndex := Word1 shr 24;
  Image.HeaderVersion := Word3 shr 24;
  if Image.HeaderVersion <> 0 then
  begin
    Image.Problem := 'header version 1 (the 802.11be chips) is not supported';
    Exit;
  end;
  Image.SectionCount := (Word6 shr 8) and $FF;
  if (Image.SectionCount = 0) or (Image.SectionCount > MaximumFirmwareSections) then
  begin
    Image.Problem := 'the section count is out of range';
    Exit;
  end;
  BaseLength := HeaderBytes + LongWord(Image.SectionCount) * SectionHeaderBytes;
  if BaseLength > Size then
  begin
    Image.Problem := 'the section headers are truncated';
    Exit;
  end;
  Image.DynamicHeader := (Word7 and $10000) <> 0;
  if Image.DynamicHeader then
  begin
    Image.HeaderLength := (Word3 shr 16) and $FF;
    if (Image.HeaderLength < BaseLength) or (ReadLong(Data, BaseLength) <> Image.HeaderLength - BaseLength) then
    begin
      Image.Problem := 'the dynamic header''s length is wrong';
      Exit;
    end;
  end
  else
    Image.HeaderLength := BaseLength;
  Position := Image.HeaderLength;
  Seen := False;
  for Index := 0 to Image.SectionCount - 1 do
  begin
    Section := @Image.Sections[Index];
    Word1 := ReadLong(Data, HeaderBytes + LongWord(Index) * SectionHeaderBytes + 4);
    Section^.SectionType := (Word1 shr 24) and $0F;
    Section^.Length := Word1 and $FFFFFF;
    if (Word1 and $10000000) <> 0 then
      Inc(Section^.Length, SectionChecksumBytes);
    Section^.Redownload := (Word1 and $20000000) <> 0;
    Section^.DownloadAddress := ReadLong(Data, HeaderBytes + LongWord(Index) * SectionHeaderBytes) and $1FFFFFFF;
    Section^.Offset := Position;
    Extra := 0;
    if Section^.SectionType = SecuritySectionType then
    begin
      Mssc := ReadLong(Data, HeaderBytes + LongWord(Index) * SectionHeaderBytes + 8);
      if not SecurityLength(Data, Size, Section^, Mssc, Extra, Seen, Ignore) then
      begin
        Image.Problem := 'a security section is malformed';
        Exit;
      end;
      Section^.Ignore := Ignore;
    end;
    Inc(Position, Section^.Length + Extra);
    if Position > Size then
    begin
      Image.Problem := 'a section runs past the image';
      Exit;
    end;
  end;
  if Position <> Size then
  begin
    Image.Problem := 'the sections do not fill the image';
    Exit;
  end;
  Result := True;
end;

function SelectRealtekImage(Data: PByte; Size: LongWord; ImageType, Cv: Byte; out Image: TRealtekImage): Boolean;
var
  Index, Best: Integer;
  Entry: LongWord;
  EntryCv: Byte;
begin
  FillChar(Image, SizeOf(Image), 0);
  Result := False;
  if (Size >= ContainerHeaderBytes) and (Data[0] = ContainerSignature) then
  begin
    Best := -1;
    for Index := 0 to Data[1] - 1 do
    begin
      Entry := ContainerHeaderBytes + LongWord(Index) * ContainerEntryBytes;
      if Entry + ContainerEntryBytes > Size then
        Break;
      if (Data[Entry + 1] <> ImageType) or (Data[Entry + 2] <> 0) then
        Continue;
      EntryCv := Data[Entry];
      if (EntryCv <= Cv) and ((Best < 0) or (EntryCv > Image.Cv)) then
      begin
        Best := Index;
        Image.Cv := EntryCv;
        Image.Data := Data + ReadLong(Data, Entry + 4);
        Image.Size := ReadLong(Data, Entry + 8);
        if ReadLong(Data, Entry + 4) + Image.Size > Size then
        begin
          Image.Problem := 'an image runs past the file';
          Exit;
        end;
      end;
    end;
    if Best < 0 then
    begin
      Image.Problem := 'no image of that type for this chip version';
      Exit;
    end;
  end
  else
  begin
    if ImageType <> FirmwareTypeNormal then
    begin
      Image.Problem := 'a legacy file has only the normal image';
      Exit;
    end;
    Image.Data := Data;
    Image.Size := Size;
  end;
  Image.ImageType := ImageType;
  Image.Valid := ParseImageHeader(Image);
  Result := Image.Valid;
end;

function RegisterTableOf(const Element: TRealtekElement; out Pairs: PByte; out Count: Integer;
  out RadioPath: Integer): Boolean;
begin
  Result := False;
  Pairs := nil;
  Count := 0;
  RadioPath := -1;
  case Element.Identifier of
    ElementBbRegisters, ElementBbGain, ElementRfNctl: ;
    ElementRadioA..ElementRadioD: RadioPath := Element.Body[0];
  else
    Exit;
  end;
  if Element.Size < 8 then
    Exit;
  { rtw89_build_phy_tbl_from_elm: the pairs follow the 8-byte index
    part. }
  Pairs := Element.Body + 8;
  Count := Element.Size div 8;
  Result := True;
end;

function DownloadHeader(const Image: TRealtekImage; Buffer: PByte; Capacity: Integer): Integer;
var
  Length: LongWord;
  Word7: LongWord;
begin
  Result := 0;
  Length := HeaderBytes + LongWord(Image.SectionCount) * SectionHeaderBytes;
  if (not Image.Valid) or (Length > LongWord(Capacity)) or (Length > Image.Size) then
    Exit;
  Move(Image.Data^, Buffer^, Length);
  Word7 := (ReadLong(Buffer, 28) and not LongWord($FFFF)) or SectionPartBytes;
  Buffer[28] := Word7 and $FF;
  Buffer[29] := (Word7 shr 8) and $FF;
  Buffer[30] := (Word7 shr 16) and $FF;
  Buffer[31] := Word7 shr 24;
  Result := Length;
end;

function DownloadPieceCount(const Image: TRealtekImage): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Image.SectionCount - 1 do
    if not Image.Sections[Index].Ignore then
      Inc(Result, (Image.Sections[Index].Length + SectionPartBytes - 1) div SectionPartBytes);
end;

end.
