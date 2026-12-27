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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The firmware files of ath10k (core.c), pure:
  - firmware-N.bin (ath10k_core_fetch_firmware_api_n): the magic
    "QCA-ATH10K" and its zero, padded to four bytes, then elements (le32
    id, le32 length, the data padded to four bytes): the version, the
    time stamp, the feature bits, the firmware and OTP images, the WMI
    and HTT interface versions, the code swap image;
  - board-2.bin (ath10k_core_fetch_board_data_api_n,
    ath10k_core_search_bd, ath10k_core_parse_bd_ie_board): the magic
    "QCA-ATH10K-BOARD" and its zero, padded, then board elements, each a
    list of a name (the whole name compared) and the data for it;
  - the board names searched (ath10k_core_create_board_name), first with
    the SMBIOS variant, then without it;
  - the SMBIOS board data variant (ath10k_core_check_bdfext): a type
    0xF8 structure of length 9 whose byte 8 enables it, its first string
    "BDF_" and the variant name, printable ASCII only.
  Checked by the host test against linux-firmware's files.
}
unit AtherosWireless.FirmwareFile;

{$mode objfpc}
{$pointermath on}

interface

const
  FirmwareElementVersion = 0;
  FirmwareElementTimestamp = 1;
  FirmwareElementFeatures = 2;
  FirmwareElementImage = 3;
  FirmwareElementOtpImage = 4;
  FirmwareElementWmiOpVersion = 5;
  FirmwareElementHttOpVersion = 6;
  FirmwareElementCodeSwapImage = 7;

  BoardElementBoard = 0;
  BoardElementBoardExtended = 1;
  BoardElementName = 0;
  BoardElementData = 1;

  { ATH10K_FW_FEATURE_*. }
  FeatureExtendedWmiManagementReceive = 0;
  FeatureWmi10x = 1;
  FeatureHasWmiManagementTransmit = 2;
  FeatureNoP2p = 3;
  FeatureWmi102 = 4;
  FeatureMultipleInterfacePowerSave = 5;
  FeatureWowlan = 6;
  FeatureIgnoreOtpResult = 7;
  FeatureNoNativeWifiFourAddressPadding = 8;
  FeatureSkipClockInit = 9;
  FeatureRawMode = 10;
  FeatureAdaptiveCca = 11;
  FeatureManagementFrameProtection = 12;
  FeaturePeerFlowControl = 13;
  FeatureBtCoexistenceParameter = 14;
  FeatureSkipNullFunctionWorkaround = 15;
  FeatureAllowsMeshBroadcast = 16;
  FeatureNoPowerSave = 17;
  FeatureManagementTransmitByReference = 18;
  FeatureNonBmi = 19;
  FeatureSingleChannelInfo = 20;
  FeaturePeerFixedRate = 21;
  FeatureIramRecovery = 22;
  FeatureCount = 23;

  { ATH10K_FW_WMI_OP_VERSION_* and ATH10K_FW_HTT_OP_VERSION_*. }
  WmiOpVersionUnset = 0;
  WmiOpVersionMain = 1;
  WmiOpVersion101 = 2;
  WmiOpVersion102 = 3;
  WmiOpVersionTlv = 4;
  WmiOpVersion1024 = 5;
  WmiOpVersion104 = 6;
  HttOpVersionUnset = 0;
  HttOpVersionMain = 1;
  HttOpVersion101 = 2;
  HttOpVersionTlv = 3;
  HttOpVersion104 = 4;

  FirmwareApiNewest = 6;
  FirmwareApiOldest = 2;

  BoardNameCapacity = 100;
  BoardVariantCapacity = 32;

  { Results (Linux's error numbers, negated). }
  FirmwareOk = 0;
  FirmwareInvalid = -22;
  FirmwareNoEntry = -2;
  FirmwareNoImage = -123;
  FirmwareNoData = -61;

type
  TAtherosFirmwareFile = record
    Version: array[0..31] of Char;
    Timestamp: LongWord;
    Features: LongWord;
    Image: PByte;
    ImageLength: LongWord;
    Otp: PByte;
    OtpLength: LongWord;
    CodeSwap: PByte;
    CodeSwapLength: LongWord;
    WmiOpVersion: LongWord;
    HttOpVersion: LongWord;
  end;

  TAtherosBoardIdentity = record
    Vendor: Word;
    Device: Word;
    SubsystemVendor: Word;
    SubsystemDevice: Word;
    { From the OTP (ath10k_core_get_board_id_from_otp). }
    BmiIdsValid: Boolean;
    BmiChipId: Byte;
    BmiBoardId: Byte;
    Variant: array[0..BoardVariantCapacity - 1] of Char;
  end;

{ Parses firmware-N.bin (Data stays the file's). FirmwareOk, or
  FirmwareInvalid, or FirmwareNoImage when no image element is there. }
function ParseAtherosFirmware(Data: PByte; Size: LongWord; out Firmware: TAtherosFirmwareFile): Integer;
function HasFeature(const Firmware: TAtherosFirmwareFile; Feature: Integer): Boolean;
{ "firmware-N.bin" in Name (at least 16 bytes). }
procedure AtherosFirmwareName(Api: Integer; Name: PChar);
{ ath10k_core_create_board_name for PCI (Capacity bytes, zero ended). }
procedure BuildAtherosBoardName(const Identity: TAtherosBoardIdentity; WithVariant: Boolean; Name: PChar;
  Capacity: Integer);
{ The data board-2.bin (Data, Size) has for Name; FirmwareOk, or
  FirmwareNoEntry (no such name), FirmwareInvalid (a damaged file). }
function FindAtherosBoardData(Data: PByte; Size: LongWord; Name: PChar; out Board: PByte;
  out BoardLength: LongWord): Integer;
{ ath10k_core_check_bdfext over an SMBIOS structure table: the variant
  (without "BDF_") in Variant, or False. }
function FindAtherosBoardVariant(Table: PByte; Length: LongWord; Variant: PChar; Capacity: Integer): Boolean;

implementation

uses
  AtherosWireless.Bytes;

const
  FirmwareMagic: PChar = 'QCA-ATH10K';
  BoardMagic: PChar = 'QCA-ATH10K-BOARD';
  SmbiosBoardVariantType = $F8;
  SmbiosBoardVariantLength = $9;
  SmbiosBoardVariantOffset = $8;
  SmbiosBoardVariantMagic: PChar = 'BDF_';

function ReadLe32(Data: PByte): LongWord; inline;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function Align4(Value: LongWord): LongWord; inline;
begin
  Result := (Value + 3) and not LongWord(3);
end;

function TextLength(Text: PChar): LongWord;
begin
  Result := 0;
  while Text[Result] <> #0 do
    Inc(Result);
end;

{ The magic and its zero at Data; the bytes after it (padded to four). }
function SkipMagic(var Data: PByte; var Size: LongWord; Magic: PChar): Boolean;
var
  MagicLength, Index: LongWord;
begin
  Result := False;
  MagicLength := TextLength(Magic) + 1;
  if Size < MagicLength then
    Exit;
  for Index := 0 to MagicLength - 1 do { unsigned-loop: MagicLength counts the zero, at least 1 }
    if Data[Index] <> Byte(Magic[Index]) then
      Exit;
  MagicLength := Align4(MagicLength);
  if Size < MagicLength then
    Exit;
  Inc(Data, MagicLength);
  Dec(Size, MagicLength);
  Result := True;
end;

function ParseAtherosFirmware(Data: PByte; Size: LongWord; out Firmware: TAtherosFirmwareFile): Integer;
var
  Identifier, ElementLength, Feature: LongWord;
begin
  FillChar(Firmware, SizeOf(Firmware), 0);
  if (Data = nil) or not SkipMagic(Data, Size, FirmwareMagic) then
    Exit(FirmwareInvalid);
  while Size > 8 do
  begin
    Identifier := ReadLe32(Data);
    ElementLength := ReadLe32(Data + 4);
    Dec(Size, 8);
    Inc(Data, 8);
    if Size < ElementLength then
      Exit(FirmwareInvalid);
    case Identifier of
      FirmwareElementVersion:
        if ElementLength <= SizeOf(Firmware.Version) - 1 then
        begin
          Move(Data^, Firmware.Version[0], ElementLength);
          Firmware.Version[ElementLength] := #0;
        end;
      FirmwareElementTimestamp:
        if ElementLength = 4 then
          Firmware.Timestamp := ReadLe32(Data);
      FirmwareElementFeatures:
        for Feature := 0 to FeatureCount - 1 do
        begin
          if Feature div 8 = ElementLength then
            Break;
          if (Data[Feature div 8] and (1 shl (Feature mod 8))) <> 0 then
            Firmware.Features := Firmware.Features or (LongWord(1) shl Feature);
        end;
      FirmwareElementImage:
        begin
          Firmware.Image := Data;
          Firmware.ImageLength := ElementLength;
        end;
      FirmwareElementOtpImage:
        begin
          Firmware.Otp := Data;
          Firmware.OtpLength := ElementLength;
        end;
      FirmwareElementWmiOpVersion:
        if ElementLength = 4 then
          Firmware.WmiOpVersion := ReadLe32(Data);
      FirmwareElementHttOpVersion:
        if ElementLength = 4 then
          Firmware.HttOpVersion := ReadLe32(Data);
      FirmwareElementCodeSwapImage:
        begin
          Firmware.CodeSwap := Data;
          Firmware.CodeSwapLength := ElementLength;
        end;
    end;
    ElementLength := Align4(ElementLength);
    if ElementLength > Size then
      Break;
    Dec(Size, ElementLength);
    Inc(Data, ElementLength);
  end;
  if not HasFeature(Firmware, FeatureNonBmi) and ((Firmware.Image = nil) or (Firmware.ImageLength = 0)) then
    Exit(FirmwareNoImage);
  Result := FirmwareOk;
end;

function HasFeature(const Firmware: TAtherosFirmwareFile; Feature: Integer): Boolean;
begin
  Result := (Feature >= 0) and (Feature < FeatureCount) and ((Firmware.Features and (LongWord(1) shl Feature)) <> 0);
end;

procedure AppendText(Name: PChar; Capacity: Integer; var Position: Integer; Text: PChar);
begin
  while (Text^ <> #0) and (Position < Capacity - 1) do
  begin
    Name[Position] := Text^;
    Inc(Position);
    Inc(Text);
  end;
  Name[Position] := #0;
end;

procedure AppendHex(Name: PChar; Capacity: Integer; var Position: Integer; Value: LongWord; Digits: Integer);
const
  HexDigits: array[0..15] of Char = '0123456789abcdef';
var
  Text: array[0..8] of Char;
  Index: Integer;
begin
  for Index := Digits - 1 downto 0 do
  begin
    Text[Index] := HexDigits[Value and $F];
    Value := Value shr 4;
  end;
  Text[Digits] := #0;
  AppendText(Name, Capacity, Position, @Text[0]);
end;

procedure AppendDecimal(Name: PChar; Capacity: Integer; var Position: Integer; Value: LongWord);
var
  Text: array[0..11] of Char;
  Index, Count: Integer;
  Reversed: array[0..11] of Char;
begin
  Count := 0;
  repeat
    Reversed[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  for Index := 0 to Count - 1 do
    Text[Index] := Reversed[Count - 1 - Index];
  Text[Count] := #0;
  AppendText(Name, Capacity, Position, @Text[0]);
end;

procedure AtherosFirmwareName(Api: Integer; Name: PChar);
var
  Position: Integer;
begin
  Position := 0;
  Name[0] := #0;
  AppendText(Name, 16, Position, 'firmware-');
  AppendDecimal(Name, 16, Position, LongWord(Api));
  AppendText(Name, 16, Position, '.bin');
end;

procedure BuildAtherosBoardName(const Identity: TAtherosBoardIdentity; WithVariant: Boolean; Name: PChar;
  Capacity: Integer);
var
  Position: Integer;
begin
  Position := 0;
  Name[0] := #0;
  AppendText(Name, Capacity, Position, 'bus=pci');
  if Identity.BmiIdsValid then
  begin
    AppendText(Name, Capacity, Position, ',bmi-chip-id=');
    AppendDecimal(Name, Capacity, Position, Identity.BmiChipId);
    AppendText(Name, Capacity, Position, ',bmi-board-id=');
    AppendDecimal(Name, Capacity, Position, Identity.BmiBoardId);
  end
  else
  begin
    AppendText(Name, Capacity, Position, ',vendor=');
    AppendHex(Name, Capacity, Position, Identity.Vendor, 4);
    AppendText(Name, Capacity, Position, ',device=');
    AppendHex(Name, Capacity, Position, Identity.Device, 4);
    AppendText(Name, Capacity, Position, ',subsystem-vendor=');
    AppendHex(Name, Capacity, Position, Identity.SubsystemVendor, 4);
    AppendText(Name, Capacity, Position, ',subsystem-device=');
    AppendHex(Name, Capacity, Position, Identity.SubsystemDevice, 4);
  end;
  if WithVariant and (Identity.Variant[0] <> #0) then
  begin
    AppendText(Name, Capacity, Position, ',variant=');
    AppendText(Name, Capacity, Position, @Identity.Variant[0]);
  end;
end;

{ ath10k_core_parse_bd_ie_board for the board elements of one board. }
function ParseBoard(Data: PByte; Size: LongWord; Name: PChar; out Board: PByte; out BoardLength: LongWord): Integer;
var
  Identifier, ElementLength, NameLength, Index: LongWord;
  NameMatched, Same: Boolean;
begin
  Board := nil;
  BoardLength := 0;
  NameMatched := False;
  NameLength := TextLength(Name);
  while Size > 8 do
  begin
    Identifier := ReadLe32(Data);
    ElementLength := ReadLe32(Data + 4);
    Dec(Size, 8);
    Inc(Data, 8);
    if Size < Align4(ElementLength) then
      Exit(FirmwareInvalid);
    case Identifier of
      BoardElementName:
        if ElementLength = NameLength then
        begin
          Same := True;
          for Index := 1 to NameLength do
            if Data[Index - 1] <> Byte(Name[Index - 1]) then
            begin
              Same := False;
              Break;
            end;
          if Same then
            NameMatched := True;
        end;
      BoardElementData:
        if NameMatched then
        begin
          Board := Data;
          BoardLength := ElementLength;
          Exit(FirmwareOk);
        end;
    end;
    ElementLength := Align4(ElementLength);
    Dec(Size, ElementLength);
    Inc(Data, ElementLength);
  end;
  Result := FirmwareNoEntry;
end;

function FindAtherosBoardData(Data: PByte; Size: LongWord; Name: PChar; out Board: PByte;
  out BoardLength: LongWord): Integer;
var
  Identifier, ElementLength: LongWord;
begin
  Board := nil;
  BoardLength := 0;
  if (Data = nil) or not SkipMagic(Data, Size, BoardMagic) then
    Exit(FirmwareInvalid);
  Result := FirmwareNoEntry;
  while Size > 8 do
  begin
    Identifier := ReadLe32(Data);
    ElementLength := ReadLe32(Data + 4);
    Dec(Size, 8);
    Inc(Data, 8);
    if Size < Align4(ElementLength) then
      Exit(FirmwareInvalid);
    if Identifier = BoardElementBoard then
    begin
      Result := ParseBoard(Data, ElementLength, Name, Board, BoardLength);
      if Result <> FirmwareNoEntry then
        Exit;
    end;
    ElementLength := Align4(ElementLength);
    Dec(Size, ElementLength);
    Inc(Data, ElementLength);
  end;
end;

function FindAtherosBoardVariant(Table: PByte; Length: LongWord; Variant: PChar; Capacity: Integer): Boolean;
var
  Position, StructureLength, Next: LongWord;
  Text: PByte;
  Index, MagicLength, Copied: Integer;
  Printable: Boolean;
begin
  Result := False;
  Variant[0] := #0;
  Position := 0;
  MagicLength := TextLength(SmbiosBoardVariantMagic);
  while Position + 4 <= Length do
  begin
    StructureLength := Table[Position + 1];
    if (StructureLength < 4) or (Position + StructureLength > Length) then
      Exit;
    { The strings: up to the double zero. }
    Next := Position + StructureLength;
    while (Next + 1 < Length) and ((Table[Next] <> 0) or (Table[Next + 1] <> 0)) do
      Inc(Next);
    if Table[Position] = 127 then
      Break;
    if (Table[Position] = SmbiosBoardVariantType) and (StructureLength = SmbiosBoardVariantLength) and
      (Table[Position + SmbiosBoardVariantOffset] <> 0) then
    begin
      Text := Table + Position + StructureLength;
      Index := 0;
      while (Index < MagicLength) and (Text[Index] = Byte(SmbiosBoardVariantMagic[Index])) do
        Inc(Index);
      if Index = MagicLength then
      begin
        Index := 0;
        Printable := True;
        while (Position + StructureLength + LongWord(Index) < Length) and (Text[Index] <> 0) do
        begin
          if (Text[Index] < $20) or (Text[Index] > $7E) then
            Printable := False;
          Inc(Index);
        end;
        if Printable then
        begin
          { strscpy: what fits, the zero after it. A later structure
            replaces it (dmi_walk calls for each). }
          Copied := 0;
          Index := MagicLength;
          while (Text[Index] <> 0) and (Copied < Capacity - 1) do
          begin
            Variant[Copied] := Char(Text[Index]);
            Inc(Copied);
            Inc(Index);
          end;
          Variant[Copied] := #0;
          Result := Copied > 0;
        end;
      end;
    end;
    Position := Next + 2;
  end;
end;

end.
