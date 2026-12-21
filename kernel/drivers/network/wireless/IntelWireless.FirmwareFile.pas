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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The firmware files of Intel's Wi-Fi adapters (iwlwifi-*.ucode,
  linux-firmware): a TLV header (zero, the magic "IWL\n", a version
  text, version and build) and type-length-value records (fw/file.h,
  iwl-drv.c's iwl_parse_tlv_firmware). This unit reads what the AX210
  family needs: the runtime image's sections (IWL_UCODE_TLV_SEC_RT, each
  an offset and the data, CPU1/CPU2 and paging separated by marker
  offsets), the IML (the loader the context-info boot runs first), the
  API and capability bits, the command and notification versions, the
  version (FW_VERSION: "89.a67023b2.0"), the number of CPUs and the PHY
  SKU. Also the .pnvm files: the per-SKU section whose SKU id matches
  the one the firmware reports at alive (fw/pnvm.c).

  Pure: it points into the file's bytes and copies nothing; the host
  test runs it on linux-firmware's own files.
}
unit IntelWireless.FirmwareFile;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumSections = 64;
  MaximumCommandVersions = 512;
  MaximumPnvmChunks = 64;
  SeparatorCpu1Cpu2 = $FFFFCCCC;
  SeparatorPaging = $AAAABBBB;

  CapabilityLarSupport = 1;
  CapabilityUmacScan = 2;
  CapabilityDqaSupport = 12;
  CapabilityLarMultiMcc = 29;
  CapabilityFragmentedPnvm = 32;
  CapabilityMultiQueueRx = 68;
  CapabilityMccUpdate11ax = 89;
  CapabilityPassive6GhzScan = 58;
  CapabilityHidden6GhzScan = 59;
  CapabilityScanDontToggleAntenna = 111;
  CapabilitySocLatency = 37;
  CapabilityBindingCdb = 39;
  CapabilitySessionProtection = 54;
  CapabilityMldApi = 110;
  CapabilityChecksumSupport = 21;
  CapabilityProtectedTwt = 56;
  CapabilityCoexHighPriority = 61;
  CapabilityBtMplut = 67;
  CapabilityExpectManagementProtection = 114;
  CapabilitySetLtrGen2 = 50;
  CapabilityCdbSupport = 40;
  CapabilityCtKillByFirmware = 74;
  CapabilityTemperatureThresholds = 75;
  CapabilityExtendSharedMemory = 80;
  CapabilityLedCommand = 88;
  { IWL_UCODE_TLV_FLAGS (the ucode's flags word). }
  UcodeFlagEbsSupport = $02000000;
  ApiAdaptiveDwell = 32;
  ApiBandInReceive = 59;
  ApiAdaptiveDwellV2 = 42;

type
  TFirmwareSection = record
    Offset: LongWord;
    Data: PByte;
    Length: LongWord;
  end;

  TCommandVersion = record
    Command: Byte;
    Group: Byte;
    CommandVersion: Byte;
    NotificationVersion: Byte;
  end;

  TFirmwareImage = record
    Valid: Boolean;
    Problem: PChar;
    VersionText: array[0..63] of Char;
    Major, Minor, LocalComponent: LongWord;
    SectionCount: Integer;
    Sections: array[0..MaximumSections - 1] of TFirmwareSection;
    { The counts the context info wants: sections before the first
      separator (LMAC), between it and the second (UMAC), and after it
      (paging). }
    LmacCount, UmacCount, PagingCount: Integer;
    Iml: PByte;
    ImlLength: LongWord;
    Api: array[0..7] of LongWord;
    Capabilities: array[0..7] of LongWord;
    CommandVersionCount: Integer;
    CommandVersions: array[0..MaximumCommandVersions - 1] of TCommandVersion;
    NumberOfCpus: LongWord;
    PhySku: LongWord;
    UcodeFlags: LongWord;
  end;
  PFirmwareImage = ^TFirmwareImage;

  TPnvmChunk = record
    Data: PByte;
    Length: LongWord;
  end;

  TPnvmImage = record
    ChunkCount: Integer;
    Chunks: array[0..MaximumPnvmChunks - 1] of TPnvmChunk;
    Version: LongWord;
  end;

{ Parses a .ucode file; Image.Valid False with Image.Problem otherwise. }
procedure ParseFirmwareFile(Data: PByte; Size: QWord; out Image: TFirmwareImage);
function HasCapability(const Image: TFirmwareImage; Bit: Integer): Boolean;
function HasApi(const Image: TFirmwareImage; Bit: Integer): Boolean;
{ The version of command Command in Group, Default when not listed. }
function CommandVersion(const Image: TFirmwareImage; Group, Command: Byte; Default: Integer): Integer;
function NotificationVersion(const Image: TFirmwareImage; Group, Command: Byte; Default: Integer): Integer;
{ The PNVM section for the SKU id (three words) and the hardware (MAC
  type, radio type); False if none matches. }
function ParsePnvmFile(Data: PByte; Size: QWord; const SkuId: array of LongWord; MacType, RadioType: LongWord;
  out Image: TPnvmImage): Boolean;

implementation

uses
  IntelWireless.Bytes;

const
  TlvMagic = $0A4C5749;
  HeaderBytes = 88;
  TlvSectionRuntime = 19;
  TlvUcodeFlags = 18;
  TlvPhySku = 23;
  TlvNumberOfCpus = 27;
  TlvApiChangesSet = 29;
  TlvEnabledCapabilities = 30;
  TlvFirmwareVersion = 36;
  TlvCommandVersions = 48;
  TlvIml = 52;
  TlvHardwareType = 58;
  TlvPnvmVersion = 62;
  TlvPnvmSku = 64;

function ReadLong(Bytes: PByte): LongWord;
begin
  Result := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

function ReadWord(Bytes: PByte): Word;
begin
  Result := Bytes[0] or (Word(Bytes[1]) shl 8);
end;

procedure PutHex(Value: LongWord; Digits: Integer; Text: PChar; var Position: Integer);
const
  HexDigits: array[0..15] of Char = '0123456789abcdef';
var
  Index: Integer;
begin
  for Index := Digits - 1 downto 0 do
  begin
    Text[Position] := HexDigits[(Value shr (4 * Index)) and $F];
    Inc(Position);
  end;
end;

procedure PutDecimal(Value: LongWord; Text: PChar; var Position: Integer);
var
  Digits: array[0..11] of Char;
  Count: Integer;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while Count > 0 do
  begin
    Dec(Count);
    Text[Position] := Digits[Count];
    Inc(Position);
  end;
end;

procedure CountSections(var Image: TFirmwareImage);
var
  Index: Integer;
begin
  Index := 0;
  while (Index < Image.SectionCount) and (Image.Sections[Index].Offset <> SeparatorCpu1Cpu2) and
    (Image.Sections[Index].Offset <> SeparatorPaging) do
    Inc(Index);
  Image.LmacCount := Index;
  Index := Image.LmacCount + 1;
  while (Index < Image.SectionCount) and (Image.Sections[Index].Offset <> SeparatorCpu1Cpu2) and
    (Image.Sections[Index].Offset <> SeparatorPaging) do
    Inc(Index);
  Image.UmacCount := Index - Image.LmacCount - 1;
  if Image.UmacCount < 0 then
    Image.UmacCount := 0;
  Index := Image.LmacCount + Image.UmacCount + 2;
  Image.PagingCount := 0;
  while (Index < Image.SectionCount) and (Image.Sections[Index].Offset <> SeparatorCpu1Cpu2) and
    (Image.Sections[Index].Offset <> SeparatorPaging) do
  begin
    Inc(Index);
    Inc(Image.PagingCount);
  end;
end;

procedure ParseFirmwareFile(Data: PByte; Size: QWord; out Image: TFirmwareImage);
var
  Position: QWord;
  TlvType, TlvLength, Index, Count: LongWord;
  Body: PByte;
  Text: Integer;
begin
  FillChar(Image, SizeOf(Image), 0);
  Image.Problem := 'too short';
  if (Data = nil) or (Size < HeaderBytes) then
    Exit;
  if (ReadLong(Data) <> 0) or (ReadLong(Data + 4) <> TlvMagic) then
  begin
    Image.Problem := 'not a TLV firmware file';
    Exit;
  end;
  Position := HeaderBytes;
  while Position + 8 <= Size do
  begin
    TlvType := ReadLong(Data + Position);
    TlvLength := ReadLong(Data + Position + 4);
    if Position + 8 + TlvLength > Size then
    begin
      Image.Problem := 'a record runs past the end';
      Exit;
    end;
    Body := Data + Position + 8;
    case TlvType of
      TlvSectionRuntime:
        if (TlvLength >= 4) and (Image.SectionCount < MaximumSections) then
        begin
          Image.Sections[Image.SectionCount].Offset := ReadLong(Body);
          Image.Sections[Image.SectionCount].Data := Body + 4;
          Image.Sections[Image.SectionCount].Length := TlvLength - 4;
          Inc(Image.SectionCount);
        end;
      TlvIml:
        begin
          Image.Iml := Body;
          Image.ImlLength := TlvLength;
        end;
      TlvApiChangesSet:
        if TlvLength = 8 then
        begin
          Index := ReadLong(Body);
          if Index < 8 then
            Image.Api[Index] := ReadLong(Body + 4);
        end;
      TlvEnabledCapabilities:
        if TlvLength = 8 then
        begin
          Index := ReadLong(Body);
          if Index < 8 then
            Image.Capabilities[Index] := ReadLong(Body + 4);
        end;
      TlvCommandVersions:
        begin
          Count := TlvLength div 4;
          { A TLV shorter than one entry has none (Count - 1 would wrap). }
          if Count > 0 then
            for Index := 0 to Count - 1 do
            if Image.CommandVersionCount < MaximumCommandVersions then
            begin
              Image.CommandVersions[Image.CommandVersionCount].Command := Body[Index * 4];
              Image.CommandVersions[Image.CommandVersionCount].Group := Body[Index * 4 + 1];
              Image.CommandVersions[Image.CommandVersionCount].CommandVersion := Body[Index * 4 + 2];
              Image.CommandVersions[Image.CommandVersionCount].NotificationVersion := Body[Index * 4 + 3];
              Inc(Image.CommandVersionCount);
            end;
        end;
      TlvFirmwareVersion:
        if TlvLength = 12 then
        begin
          Image.Major := ReadLong(Body);
          Image.Minor := ReadLong(Body + 4);
          Image.LocalComponent := ReadLong(Body + 8) and $FF;
          Text := 0;
          PutDecimal(Image.Major, @Image.VersionText[0], Text);
          Image.VersionText[Text] := '.';
          Inc(Text);
          PutHex(Image.Minor, 8, @Image.VersionText[0], Text);
          Image.VersionText[Text] := '.';
          Inc(Text);
          PutDecimal(Image.LocalComponent, @Image.VersionText[0], Text);
          Image.VersionText[Text] := #0;
        end;
      TlvNumberOfCpus:
        if TlvLength = 4 then
          Image.NumberOfCpus := ReadLong(Body);
      TlvPhySku:
        if TlvLength = 4 then
          Image.PhySku := ReadLong(Body);
      TlvUcodeFlags:
        if TlvLength >= 4 then
          Image.UcodeFlags := ReadLong(Body);
    end;
    Inc(Position, 8 + ((QWord(TlvLength) + 3) and not QWord(3)));
  end;
  CountSections(Image);
  if Image.SectionCount = 0 then
  begin
    Image.Problem := 'no runtime image';
    Exit;
  end;
  if Image.Iml = nil then
  begin
    Image.Problem := 'no IML (not an AX210-family firmware)';
    Exit;
  end;
  if Image.VersionText[0] = #0 then
  begin
    Text := 0;
    PutDecimal(Image.Major, @Image.VersionText[0], Text);
    Image.VersionText[Text] := #0;
  end;
  Image.Problem := nil;
  Image.Valid := True;
end;

function HasCapability(const Image: TFirmwareImage; Bit: Integer): Boolean;
begin
  Result := (Bit >= 0) and (Bit < 256) and ((Image.Capabilities[Bit div 32] and (LongWord(1) shl (Bit mod 32))) <> 0);
end;

function HasApi(const Image: TFirmwareImage; Bit: Integer): Boolean;
begin
  Result := (Bit >= 0) and (Bit < 256) and ((Image.Api[Bit div 32] and (LongWord(1) shl (Bit mod 32))) <> 0);
end;

function FindVersion(const Image: TFirmwareImage; Group, Command: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Image.CommandVersionCount - 1 do
    if (Image.CommandVersions[Index].Command = Command) and ((Image.CommandVersions[Index].Group = Group) or
      ((Group <= 1) and (Image.CommandVersions[Index].Group <= 1))) then
      Exit(Index);
  Result := -1;
end;

function CommandVersion(const Image: TFirmwareImage; Group, Command: Byte; Default: Integer): Integer;
var
  Index: Integer;
begin
  Index := FindVersion(Image, Group, Command);
  if (Index < 0) or (Image.CommandVersions[Index].CommandVersion = 99) then
    Result := Default
  else
    Result := Image.CommandVersions[Index].CommandVersion;
end;

function NotificationVersion(const Image: TFirmwareImage; Group, Command: Byte; Default: Integer): Integer;
var
  Index: Integer;
begin
  Index := FindVersion(Image, Group, Command);
  if Index < 0 then
    Result := Default
  else
    Result := Image.CommandVersions[Index].NotificationVersion;
end;

{ One SKU's records (from after its SKU record to the next). }
function ParsePnvmSection(Data: PByte; Size: QWord; MacType, RadioType: LongWord; out Image: TPnvmImage): Boolean;
var
  Position: QWord;
  TlvType, TlvLength: LongWord;
  Body: PByte;
  HardwareMatches: Boolean;
begin
  FillChar(Image, SizeOf(Image), 0);
  HardwareMatches := False;
  Position := 0;
  while Position + 8 <= Size do
  begin
    TlvType := ReadLong(Data + Position);
    TlvLength := ReadLong(Data + Position + 4);
    if Position + 8 + TlvLength > Size then
      Exit(False);
    Body := Data + Position + 8;
    case TlvType of
      TlvPnvmVersion:
        if TlvLength >= 4 then
          Image.Version := ReadLong(Body);
      TlvHardwareType:
        if (TlvLength >= 4) and not HardwareMatches then
          HardwareMatches := (ReadWord(Body) = MacType) and (ReadWord(Body + 2) = RadioType);
      TlvSectionRuntime:
        if (TlvLength > 4) and (ReadLong(Body) <> $DDDDEEEE) and (Image.ChunkCount < MaximumPnvmChunks) then
        begin
          Image.Chunks[Image.ChunkCount].Data := Body + 4;
          Image.Chunks[Image.ChunkCount].Length := TlvLength - 4;
          Inc(Image.ChunkCount);
        end;
      TlvPnvmSku:
        Break;
    end;
    Inc(Position, 8 + ((QWord(TlvLength) + 3) and not QWord(3)));
  end;
  Result := HardwareMatches and (Image.ChunkCount > 0);
end;

function ParsePnvmFile(Data: PByte; Size: QWord; const SkuId: array of LongWord; MacType, RadioType: LongWord;
  out Image: TPnvmImage): Boolean;
var
  Position: QWord;
  TlvType, TlvLength: LongWord;
  Body: PByte;
  Next: QWord;
begin
  FillChar(Image, SizeOf(Image), 0);
  Result := False;
  if (Data = nil) or (Length(SkuId) < 3) then
    Exit;
  Position := 0;
  while Position + 8 <= Size do
  begin
    TlvType := ReadLong(Data + Position);
    TlvLength := ReadLong(Data + Position + 4);
    if Position + 8 + TlvLength > Size then
      Exit;
    Body := Data + Position + 8;
    Next := Position + 8 + ((QWord(TlvLength) + 3) and not QWord(3));
    if (TlvType = TlvPnvmSku) and (TlvLength >= 12) then
      if (ReadLong(Body) = SkuId[0]) and (ReadLong(Body + 4) = SkuId[1]) and (ReadLong(Body + 8) = SkuId[2]) then
        if ParsePnvmSection(Data + Next, Size - Next, MacType, RadioType, Image) then
          Exit(True);
    Position := Next;
  end;
end;

end.
