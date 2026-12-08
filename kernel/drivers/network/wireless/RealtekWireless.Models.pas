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
  The Realtek 802.11ax PCIe chips rtw89 drives and what the driver needs
  to know about each (rtw8852ae.c, rtw8852be.c, rtw8852ce.c and the
  chips' rtw89_chip_info): PCI IDs, the firmware's base name and its
  highest format (rtw8852b_fw-2.bin, ...), whether the "CE" normal image
  is preferred, the efuse sizes and where the PCIe MAC address and the
  RFE type sit in the logical map. And the efuse's physical map decoded
  to the logical one (efuse.c: rtw89_dump_logical_efuse_map).

  Pure: the host test checks it.
}
unit RealtekWireless.Models;

{$mode objfpc}
{$pointermath on}

interface

const
  RealtekVendorId = $10EC;
  ChipRtl8852a = 1;
  ChipRtl8852b = 2;
  ChipRtl8852c = 3;
  ChipRtl8922a = 4;

  { Where the logical efuse map keeps them (struct rtw8852*_efuse: the
    RFE type at 0x2CA, the PCIe MAC address in the union at 0x400). }
  EfuseRfeTypeOffset = $2CA;
  EfuseMacAddressOffset = $400;

type
  PRealtekModel = ^TRealtekModel;
  TRealtekModel = record
    DeviceId: Word;
    Chip: Integer;
    Name: PChar;
    FirmwareBase: PChar;
    FirmwareFormatMaximum: Integer;
    PreferCeImage: Boolean;
    PhysicalEfuseBytes: Integer;
    LogicalEfuseBytes: Integer;
    SecureControlEfuseBytes: Integer;
    { Not done yet for this chip: its power-on sequence. }
    PowerOnTranslated: Boolean;
  end;

const
  RealtekModelCount = 7;
  RealtekModels: array[0..RealtekModelCount - 1] of TRealtekModel = (
    (DeviceId: $8852; Chip: ChipRtl8852a; Name: 'Realtek RTL8852AE'; FirmwareBase: 'rtw89/rtw8852a_fw';
      FirmwareFormatMaximum: 1; PreferCeImage: False; PhysicalEfuseBytes: 1216; LogicalEfuseBytes: 1536;
      SecureControlEfuseBytes: 4; PowerOnTranslated: False),
    (DeviceId: $A85A; Chip: ChipRtl8852a; Name: 'Realtek RTL8852AE'; FirmwareBase: 'rtw89/rtw8852a_fw';
      FirmwareFormatMaximum: 1; PreferCeImage: False; PhysicalEfuseBytes: 1216; LogicalEfuseBytes: 1536;
      SecureControlEfuseBytes: 4; PowerOnTranslated: False),
    (DeviceId: $B852; Chip: ChipRtl8852b; Name: 'Realtek RTL8852BE'; FirmwareBase: 'rtw89/rtw8852b_fw';
      FirmwareFormatMaximum: 2; PreferCeImage: True; PhysicalEfuseBytes: 1216; LogicalEfuseBytes: 2048;
      SecureControlEfuseBytes: 4; PowerOnTranslated: True),
    (DeviceId: $B85B; Chip: ChipRtl8852b; Name: 'Realtek RTL8852BE'; FirmwareBase: 'rtw89/rtw8852b_fw';
      FirmwareFormatMaximum: 2; PreferCeImage: True; PhysicalEfuseBytes: 1216; LogicalEfuseBytes: 2048;
      SecureControlEfuseBytes: 4; PowerOnTranslated: True),
    (DeviceId: $C852; Chip: ChipRtl8852c; Name: 'Realtek RTL8852CE'; FirmwareBase: 'rtw89/rtw8852c_fw';
      FirmwareFormatMaximum: 2; PreferCeImage: False; PhysicalEfuseBytes: 1216; LogicalEfuseBytes: 2048;
      SecureControlEfuseBytes: 4; PowerOnTranslated: False),
    (DeviceId: $8922; Chip: ChipRtl8922a; Name: 'Realtek RTL8922AE'; FirmwareBase: 'rtw89/rtw8922a_fw';
      FirmwareFormatMaximum: 4; PreferCeImage: False; PhysicalEfuseBytes: 0; LogicalEfuseBytes: 0;
      SecureControlEfuseBytes: 0; PowerOnTranslated: False),
    (DeviceId: $892B; Chip: ChipRtl8922a; Name: 'Realtek RTL8922AE'; FirmwareBase: 'rtw89/rtw8922a_fw';
      FirmwareFormatMaximum: 4; PreferCeImage: False; PhysicalEfuseBytes: 0; LogicalEfuseBytes: 0;
      SecureControlEfuseBytes: 0; PowerOnTranslated: False));

function FindRealtekModel(DeviceId: Word): PRealtekModel;
{ "rtw89/rtw8852b_fw-2.bin" for Format 2, "rtw89/rtw8852b_fw.bin" for 0. }
procedure RealtekFirmwareName(const Model: TRealtekModel; Format: Integer; Name: PChar);
{ The logical efuse map from the physical one (Logical filled with 0xFF
  first); False if a block runs out of either map. }
function DecodeLogicalEfuse(Physical: PByte; PhysicalBytes, SecureControlBytes: Integer; Logical: PByte;
  LogicalBytes: Integer): Boolean;

implementation

uses
  IntelWireless.Bytes;

function FindRealtekModel(DeviceId: Word): PRealtekModel;
var
  Index: Integer;
begin
  for Index := 0 to RealtekModelCount - 1 do
    if RealtekModels[Index].DeviceId = DeviceId then
      Exit(@RealtekModels[Index]);
  Result := nil;
end;

procedure RealtekFirmwareName(const Model: TRealtekModel; Format: Integer; Name: PChar);
var
  Position, Index: Integer;
  Suffix: array[0..7] of Char;
begin
  Position := 0;
  Index := 0;
  while Model.FirmwareBase[Index] <> #0 do
  begin
    Name[Position] := Model.FirmwareBase[Index];
    Inc(Position);
    Inc(Index);
  end;
  if Format > 0 then
  begin
    Name[Position] := '-';
    Inc(Position);
    if Format >= 10 then
    begin
      Name[Position] := Char(Ord('0') + Format div 10);
      Inc(Position);
    end;
    Name[Position] := Char(Ord('0') + Format mod 10);
    Inc(Position);
  end;
  Suffix := '.bin';
  for Index := 0 to 3 do
    Name[Position + Index] := Suffix[Index];
  Name[Position + 4] := #0;
end;

function DecodeLogicalEfuse(Physical: PByte; PhysicalBytes, SecureControlBytes: Integer; Logical: PByte;
  LogicalBytes: Integer): Boolean;
var
  Position, LogicalIndex, Word: Integer;
  Header1, Header2, Block, WordEnable: Byte;
begin
  Result := False;
  FillChar(Logical^, LogicalBytes, $FF);
  Position := SecureControlBytes;
  { Blocks: two header bytes (block index split over them, a mask of
    the words absent), then the present words. }
  while Position < PhysicalBytes - SecureControlBytes do
  begin
    Header1 := Physical[Position];
    Header2 := Physical[Position + 1];
    if (Header1 = $FF) or (Header2 = $FF) then
      Break;
    Block := ((Header2 and $F0) shr 4) or ((Header1 and $0F) shl 4);
    WordEnable := Header2 and $0F;
    Inc(Position, 2);
    for Word := 0 to 3 do
    begin
      if (WordEnable and (1 shl Word)) <> 0 then
        Continue;
      LogicalIndex := (Integer(Block) shl 3) + (Word shl 1);
      if (Position + 1 > PhysicalBytes - SecureControlBytes - 1) or (LogicalIndex + 1 > LogicalBytes) then
        Exit;
      Logical[LogicalIndex] := Physical[Position];
      Logical[LogicalIndex + 1] := Physical[Position + 1];
      Inc(Position, 2);
    end;
  end;
  Result := True;
end;

end.
