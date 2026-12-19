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

  The file format and its checks follow Linux's
  drivers/gpu/drm/i915/display/intel_dmc.c (struct intel_css_header,
  intel_package_header, intel_fw_info, intel_dmc_header_v1/_v3,
  parse_dmc_fw_css, parse_dmc_fw_package, dmc_set_fw_offset,
  parse_dmc_fw_header, the MMIO and load address ranges):

  Copyright 2014 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The display microcontroller's firmware file (docs/architecture/intel-graphics.md, "Bring-up
  order", step 4): a CSS header (its version), a package header listing
  the programs in it (the main DMC and, from package version 2, the pipe
  DMCs, each for a stepping or any: '*'), and each program's header (where
  its program goes, the MMIO writes that start it) followed by its
  program. This parser finds the main DMC's program for any stepping and
  checks every size and address against the data; a file that does not
  hold together is refused with the reason. Pure: tested on the host
  against linux-firmware's files.
}
unit Drivers.IntelDmcFirmware;

{$mode objfpc}

interface

const
  MaximumDmcMmio = 20;

type
  TIntelDmcProgram = record
    Valid: Boolean;
    { Why it was refused (nil when Valid). }
    Refusal: PChar;
    { The CSS header's version (major in bits 31:16). }
    Version: LongWord;
    { The program: its offset in the file, its dwords, where it goes. }
    ProgramOffset: LongWord;
    ProgramDwords: LongWord;
    LoadAddress: LongWord;
    MmioCount: LongWord;
    MmioAddresses: array[0..MaximumDmcMmio - 1] of LongWord;
    MmioValues: array[0..MaximumDmcMmio - 1] of LongWord;
  end;

{ Parses the file's main DMC program. }
procedure ParseDmcFirmware(Data: PByte; Size: LongWord; out Firmware: TIntelDmcProgram);

implementation

uses
  Runtime.Memory;

const
  CssHeaderBytes = 128;
  CssVersionOffset = 88;
  PackageHeaderBytes = 16;
  FirmwareInfoBytes = 12;
  PackageV1Entries = 20;
  PackageV2Entries = 32;
  DmcSignature = $40403E3E;
  HeaderV1Bytes = 128;
  HeaderV3Bytes = 256;
  V1MmioCount = 8;
  V1LoadAddress = $80000;
  MainDmcId = 0;
  { The main DMC's MMIO writes and its program. }
  MainMmioFirst = $8F000;
  MainMmioLast = $8FFFF;
  V1MmioFirst = $80000;
  V1MmioLast = $8FFFF;
  MainLoadFirst = $80000;
  MainLoadLast = $8FFFF;
  Wildcard = Ord('*');

function ReadLongWord(Data: PByte): LongWord;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

procedure Refuse(var Firmware: TIntelDmcProgram; Reason: PChar);
begin
  Firmware.Valid := False;
  Firmware.Refusal := Reason;
end;

{ The main DMC's offset (dwords after the package) for any stepping;
  False if the package lists none. }
function FindMainProgram(Package: PByte; Version: Byte; Entries: LongWord; out Offset: LongWord): Boolean;
var
  Index: LongWord;
  Entry: PByte;
  DmcId: Byte;
begin
  Result := False;
  Offset := 0;
  for Index := 0 to Entries - 1 do
  begin
    Entry := Package + PackageHeaderBytes + Index * FirmwareInfoBytes;
    if Version <= 1 then
      DmcId := MainDmcId
    else
      DmcId := Entry[1];
    if (DmcId = MainDmcId) and (Entry[2] = Wildcard) and (Entry[3] = Wildcard) then
    begin
      Offset := ReadLongWord(Entry + 4);
      Exit(True);
    end;
  end;
end;

procedure ParseProgram(Data: PByte; Size, Offset: LongWord; var Firmware: TIntelDmcProgram);
var
  Header: PByte;
  Remaining: LongWord;
  HeaderVersion: Byte;
  HeaderBytes: LongWord;
  Count: LongWord;
  Addresses: PByte;
  Values: PByte;
  Index: LongWord;
  ProgramBytes: QWord;
  MmioFirst: LongWord;
  MmioLast: LongWord;
begin
  if (Offset > Size) or (Size - Offset < 20) then
  begin
    Refuse(Firmware, 'its program header is past the end');
    Exit;
  end;
  Header := Data + Offset;
  Remaining := Size - Offset;
  if ReadLongWord(Header) <> DmcSignature then
  begin
    Refuse(Firmware, 'its program header has no signature');
    Exit;
  end;
  HeaderVersion := Header[5];
  if HeaderVersion = 3 then
  begin
    HeaderBytes := LongWord(Header[4]) * 4;
    if (HeaderBytes <> HeaderV3Bytes) or (Remaining < HeaderV3Bytes) then
    begin
      Refuse(Firmware, 'its version 3 program header has the wrong length');
      Exit;
    end;
    Firmware.LoadAddress := ReadLongWord(Header + 20);
    Count := ReadLongWord(Header + 92);
    Addresses := Header + 96;
    Values := Header + 176;
    MmioFirst := MainMmioFirst;
    MmioLast := MainMmioLast;
    if Count > MaximumDmcMmio then
      Count := 0;
  end
  else if HeaderVersion = 1 then
  begin
    HeaderBytes := Header[4];
    if (HeaderBytes <> HeaderV1Bytes) or (Remaining < HeaderV1Bytes) then
    begin
      Refuse(Firmware, 'its version 1 program header has the wrong length');
      Exit;
    end;
    Firmware.LoadAddress := V1LoadAddress;
    Count := ReadLongWord(Header + 20);
    Addresses := Header + 24;
    Values := Header + 56;
    MmioFirst := V1MmioFirst;
    MmioLast := V1MmioLast;
    if Count > V1MmioCount then
      Count := 0;
  end
  else
  begin
    Refuse(Firmware, 'its program header has an unknown version');
    Exit;
  end;
  if Count = 0 then
  begin
    Refuse(Firmware, 'its MMIO count is wrong');
    Exit;
  end;
  Firmware.MmioCount := Count;
  for Index := 0 to Count - 1 do
  begin
    Firmware.MmioAddresses[Index] := ReadLongWord(Addresses + Index * 4);
    Firmware.MmioValues[Index] := ReadLongWord(Values + Index * 4);
    if (Firmware.MmioAddresses[Index] < MmioFirst) or (Firmware.MmioAddresses[Index] > MmioLast) then
    begin
      Refuse(Firmware, 'an MMIO address is outside the DMC''s range');
      Exit;
    end;
  end;
  Firmware.ProgramDwords := ReadLongWord(Header + 12);
  ProgramBytes := QWord(Firmware.ProgramDwords) * 4;
  if (ProgramBytes = 0) or (ProgramBytes > Remaining - HeaderBytes) then
  begin
    Refuse(Firmware, 'its program is empty or past the end');
    Exit;
  end;
  if (Firmware.LoadAddress < MainLoadFirst) or (QWord(Firmware.LoadAddress) + ProgramBytes - 1 > MainLoadLast) then
  begin
    Refuse(Firmware, 'its program would load outside the DMC''s memory');
    Exit;
  end;
  Firmware.ProgramOffset := Offset + HeaderBytes;
  Firmware.Valid := True;
  Firmware.Refusal := nil;
end;

procedure ParseDmcFirmware(Data: PByte; Size: LongWord; out Firmware: TIntelDmcProgram);
var
  Package: PByte;
  PackageVersion: Byte;
  Entries: LongWord;
  PackageBytes: LongWord;
  Count: LongWord;
  Offset: LongWord;
begin
  ZeroMemory(@Firmware, SizeOf(Firmware));
  if (Data = nil) or (Size < CssHeaderBytes) or (ReadLongWord(Data + 4) * 4 <> CssHeaderBytes) then
  begin
    Refuse(Firmware, 'its CSS header is missing or has the wrong length');
    Exit;
  end;
  Firmware.Version := ReadLongWord(Data + CssVersionOffset);
  if Size - CssHeaderBytes < PackageHeaderBytes then
  begin
    Refuse(Firmware, 'its package header is cut off');
    Exit;
  end;
  Package := Data + CssHeaderBytes;
  PackageVersion := Package[1];
  if PackageVersion = 1 then
    Entries := PackageV1Entries
  else if PackageVersion = 2 then
    Entries := PackageV2Entries
  else
  begin
    Refuse(Firmware, 'its package header has an unknown version');
    Exit;
  end;
  PackageBytes := PackageHeaderBytes + Entries * FirmwareInfoBytes;
  if (Size - CssHeaderBytes < PackageBytes) or (LongWord(Package[0]) * 4 <> PackageBytes) then
  begin
    Refuse(Firmware, 'its package header has the wrong length');
    Exit;
  end;
  Count := ReadLongWord(Package + 12);
  if Count > Entries then
    Count := Entries;
  if (Count = 0) or not FindMainProgram(Package, PackageVersion, Count, Offset) then
  begin
    Refuse(Firmware, 'it has no main DMC program for every stepping');
    Exit;
  end;
  if Offset > (Size div 4) then
  begin
    Refuse(Firmware, 'its main program is past the end');
    Exit;
  end;
  ParseProgram(Data, Size, CssHeaderBytes + PackageBytes + Offset * 4, Firmware);
end;

end.
