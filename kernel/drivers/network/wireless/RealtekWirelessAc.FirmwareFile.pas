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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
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
  The rtw88 firmware file (rtw8821c_fw.bin) without the hardware (the
  host test runs it): struct rtw_fw_hdr's fields as __update_firmware_
  info reads them (the features only when FW_FEATURE_SIG is set), and
  check_firmware_size (the 64-byte header, DMEM, IMEM and, when
  mem_usage bit 4 says so, EMEM, each with its 8-byte checksum).
}
unit RealtekWirelessAc.FirmwareFile;

{$mode objfpc}
{$pointermath on}

interface

const
  FirmwareHeaderSize = 64;
  FirmwareChecksumSize = 8;
  { enum rtw_fw_feature. }
  FeatureSignature = 1 shl 0;
  FeatureLpsC2h = 1 shl 1;
  FeatureLclk = 1 shl 2;
  FeaturePg = 1 shl 3;
  FeatureTransmitWake = 1 shl 4;
  FeatureBeaconFilter = 1 shl 5;
  FeatureNotifyScan = 1 shl 6;
  FeatureAdaptivity = 1 shl 7;
  FeatureScanOffload = 1 shl 8;

type
  TAcFirmwareHeader = record
    Signature: Word;
    Category, FunctionId: Byte;
    Version: Word;
    SubVersion, SubIndex: Byte;
    Features: LongWord;
    Month, Day, Hour, Minute: Byte;
    Year: Word;
    MemoryUsage: Byte;
    H2cVersion: Word;
    DmemAddress, DmemSize: LongWord;
    ImemSize, EmemSize: LongWord;
    EmemAddress, ImemAddress: LongWord;
    { The sizes with their checksums (as start_download_firmware adds
      them), EMEM 0 when the file has none. }
    DmemBytes, ImemBytes, EmemBytes: LongWord;
  end;

{ False when Size is below the header. }
function ParseFirmwareHeader(Data: PByte; Size: LongWord; out Header: TAcFirmwareHeader): Boolean;
{ check_firmware_size. }
function FirmwareSizeValid(constref Header: TAcFirmwareHeader; Size: LongWord): Boolean;

implementation

uses
  IntelWireless.Bytes;

function Le16(Data: PByte; Offset: Integer): Word;
begin
  Result := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
end;

function Le32(Data: PByte; Offset: Integer): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function ParseFirmwareHeader(Data: PByte; Size: LongWord; out Header: TAcFirmwareHeader): Boolean;
begin
  FillChar(Header, SizeOf(Header), 0);
  if Size < FirmwareHeaderSize then
    Exit(False);
  Header.Signature := Le16(Data, $00);
  Header.Category := Data[$02];
  Header.FunctionId := Data[$03];
  Header.Version := Le16(Data, $04);
  Header.SubVersion := Data[$06];
  Header.SubIndex := Data[$07];
  Header.Features := Le32(Data, $0C);
  if (Header.Features and FeatureSignature) = 0 then
    Header.Features := 0;
  Header.Month := Data[$10];
  Header.Day := Data[$11];
  Header.Hour := Data[$12];
  Header.Minute := Data[$13];
  Header.Year := Le16(Data, $14);
  Header.MemoryUsage := Data[$18];
  Header.H2cVersion := Le16(Data, $1C);
  Header.DmemAddress := Le32(Data, $20);
  Header.DmemSize := Le32(Data, $24);
  Header.ImemSize := Le32(Data, $30);
  Header.EmemSize := Le32(Data, $34);
  Header.EmemAddress := Le32(Data, $38);
  Header.ImemAddress := Le32(Data, $3C);
  Header.DmemBytes := Header.DmemSize + FirmwareChecksumSize;
  Header.ImemBytes := Header.ImemSize + FirmwareChecksumSize;
  if (Header.MemoryUsage and $10) <> 0 then
    Header.EmemBytes := Header.EmemSize
  else
    Header.EmemBytes := 0;
  if Header.EmemBytes <> 0 then
    Inc(Header.EmemBytes, FirmwareChecksumSize);
  Result := True;
end;

function FirmwareSizeValid(constref Header: TAcFirmwareHeader; Size: LongWord): Boolean;
begin
  Result := QWord(FirmwareHeaderSize) + Header.DmemBytes + Header.ImemBytes + Header.EmemBytes = Size;
end;

end.
