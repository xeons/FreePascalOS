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
  The decisions of btusb's Qualcomm ROME setup (Linux 7.3.7's
  btusb_main.c: btusb_setup_qca and its helpers), without the transfers
  (QualcommBluetooth.Setup): which USB ids are ROME controllers
  (BTUSB_QCA_ROME in quirks_table), the target version answer (struct
  qca_version), qca_devices_table, the board id, the rampatch and NVM
  file names, and whether a rampatch file fits the controller.
}
unit QualcommBluetooth.Rules;

{$mode objfpc}

interface

const
  { btusb's vendor requests (on endpoint 0, USB_TYPE_VENDOR). }
  QcaRequestDfuDownload = $01;
  QcaRequestCheckStatus = $05;
  QcaRequestGetTargetVersion = $09;
  { QCA_CHECK_STATUS's bits. }
  QcaSyscfgUpdated = $40;
  QcaPatchUpdated = $80;
  { The download: the file's header by a control transfer, the rest in
    packets of QCA_DFU_PACKET_LEN on bulk OUT endpoint 02h, each given
    QCA_DFU_TIMEOUT; 20 ms between (endpoint 2 switching from ACL to
    DFU). }
  QcaDfuPacketBytes = 4096;
  QcaDfuTimeoutMilliseconds = 3000;
  QcaDfuBulkEndpoint = $02;
  QcaHeaderToBodyPause = 20;
  { WCN6855 2.1 and later reset to apply the NVM: QCA_BT_RESET_WAIT_MS. }
  QcaResetWaitMilliseconds = 100;
  QcaResetAfterNvmFromRom = $00130201;
  { sizeof(struct qca_version). }
  QcaVersionBytes = 20;
  QcaFileNameBytes = 80;

type
  { struct qca_version, decoded. }
  TQcaVersion = record
    RomVersion: LongWord;
    PatchVersion: LongWord;
    RamVersion: LongWord;
    ChipId: Byte;
    PlatformId: Byte;
    Flag: Word;
  end;

  { struct qca_device_info. }
  TQcaDeviceInfo = record
    RomVersion: LongWord;
    { The header's length in the rampatch and in the NVM file. }
    RampatchHeader: Byte;
    NvmHeader: Byte;
    { Where struct qca_rampatch_version is in the rampatch. }
    VersionOffset: Byte;
  end;

  TQcaRampatchCheck = (QcaRampatchFits, QcaRampatchTooShort, QcaRampatchMismatch);

{ True if Vendor:Product is one of btusb's BTUSB_QCA_ROME ids. }
function IsQcaRomeDevice(Vendor, Product: Word): Boolean;
{ struct qca_version from QCA_GET_TARGET_VERSION's answer (little
  endian); False if it is shorter than QcaVersionBytes. }
function DecodeQcaVersion(Answer: PByte; Length: LongWord; out Version: TQcaVersion): Boolean;
{ qca_devices_table's entry for the ROM version; False if none. }
function FindQcaDeviceInfo(RomVersion: LongWord; out Info: TQcaDeviceInfo): Boolean;
{ True if the ROM version is not in the table but needs nothing: its
  high half is not zero (btusb_setup_qca returns 0 for it). }
function QcaNeedsNoPatch(RomVersion: LongWord): Boolean;
{ qca_extract_board_id: chip id and platform id when the flag's high
  byte is QCA_FLAG_MULTI_NVM; 0 otherwise or for FFFFh. }
function QcaBoardId(constref Version: TQcaVersion): Word;
{ qca_get_fw_subdirectory: qca_custom_btfws' subdirectory, or nil. }
function QcaFirmwareSubdirectory(constref Version: TQcaVersion): PChar;
{ "qca/[sub/]rampatch_usb_%08x.bin" into Name (QcaFileNameBytes). }
procedure QcaRampatchName(constref Version: TQcaVersion; Name: PChar);
{ btusb_generate_qca_nvm_name: "qca/[sub/]nvm_usb_%08x[_gf][_%04x].bin". }
procedure QcaNvmName(constref Version: TQcaVersion; Name: PChar);
{ btusb_setup_qca_load_rampatch's check of the file's struct
  qca_rampatch_version against the controller's: the ROM versions equal
  and the file's patch version not older. The file's versions are given
  back for the log. }
function CheckQcaRampatch(Data: PByte; Size: QWord; constref Info: TQcaDeviceInfo;
  constref Version: TQcaVersion; out FileRom, FilePatch: LongWord): TQcaRampatchCheck;

implementation

uses
  Runtime.Memory;

const
  QcaFlagMultiNvm = $80;
  Wcn6855RamVersionGf20 = $400C1200;
  Wcn6855RamVersionGf21 = $400C1211;

  { quirks_table's "QCA ROME chipset" entries. }
  RomeIds: array[0..19] of array[0..1] of Word = (
    ($0CF3, $535B), ($0CF3, $E007), ($0CF3, $E009), ($0CF3, $E010), ($0CF3, $E300), ($0CF3, $E301),
    ($0CF3, $E360), ($0CF3, $E500), ($0489, $E092), ($0489, $E09F), ($0489, $E0A2), ($04CA, $3011),
    ($04CA, $3015), ($04CA, $3016), ($04CA, $301A), ($04CA, $3021), ($13D3, $3491), ($13D3, $3496),
    ($13D3, $3501), ($13D3, $3503));

  DeviceTable: array[0..9] of TQcaDeviceInfo = (
    (RomVersion: $00000100; RampatchHeader: 20; NvmHeader: 4; VersionOffset: 8),   { Rome 1.0 }
    (RomVersion: $00000101; RampatchHeader: 20; NvmHeader: 4; VersionOffset: 8),   { Rome 1.1 }
    (RomVersion: $00000200; RampatchHeader: 28; NvmHeader: 4; VersionOffset: 16),  { Rome 2.0 }
    (RomVersion: $00000201; RampatchHeader: 28; NvmHeader: 4; VersionOffset: 16),  { Rome 2.1 }
    (RomVersion: $00000300; RampatchHeader: 28; NvmHeader: 4; VersionOffset: 16),  { Rome 3.0 }
    (RomVersion: $00000302; RampatchHeader: 28; NvmHeader: 4; VersionOffset: 16),  { Rome 3.2 }
    (RomVersion: $00130100; RampatchHeader: 40; NvmHeader: 4; VersionOffset: 16),  { WCN6855 1.0 }
    (RomVersion: $00130200; RampatchHeader: 40; NvmHeader: 4; VersionOffset: 16),  { WCN6855 2.0 }
    (RomVersion: $00130201; RampatchHeader: 40; NvmHeader: 4; VersionOffset: 16),  { WCN6855 2.1 }
    (RomVersion: $00190200; RampatchHeader: 40; NvmHeader: 4; VersionOffset: 16)); { WCN785x 2.0 }

  { qca_custom_btfws. }
  CustomRom: array[0..1] of LongWord = ($00130201, $00130201);
  CustomBoard: array[0..1] of Word = ($030A, $030B);
  CustomSubdirectory: array[0..1] of PChar = ('QCA2066', 'QCA2066');

  HexDigits: array[0..15] of Char = '0123456789abcdef';

function IsQcaRomeDevice(Vendor, Product: Word): Boolean;
var
  Index: Integer;
begin
  for Index := Low(RomeIds) to High(RomeIds) do
    if (RomeIds[Index][0] = Vendor) and (RomeIds[Index][1] = Product) then
      Exit(True);
  Result := False;
end;

function Le16(Data: PByte): Word;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function Le32(Data: PByte): LongWord;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function DecodeQcaVersion(Answer: PByte; Length: LongWord; out Version: TQcaVersion): Boolean;
begin
  ZeroMemory(@Version, SizeOf(Version));
  if (Answer = nil) or (Length < QcaVersionBytes) then
    Exit(False);
  Version.RomVersion := Le32(@Answer[0]);
  Version.PatchVersion := Le32(@Answer[4]);
  Version.RamVersion := Le32(@Answer[8]);
  Version.ChipId := Answer[12];
  Version.PlatformId := Answer[13];
  Version.Flag := Le16(@Answer[14]);
  Result := True;
end;

function FindQcaDeviceInfo(RomVersion: LongWord; out Info: TQcaDeviceInfo): Boolean;
var
  Index: Integer;
begin
  ZeroMemory(@Info, SizeOf(Info));
  Result := False;
  { btusb keeps the last match; the table has each version once. }
  for Index := Low(DeviceTable) to High(DeviceTable) do
    if DeviceTable[Index].RomVersion = RomVersion then
    begin
      Info := DeviceTable[Index];
      Result := True;
    end;
end;

function QcaNeedsNoPatch(RomVersion: LongWord): Boolean;
begin
  Result := (RomVersion and not LongWord($FFFF)) <> 0;
end;

function QcaBoardId(constref Version: TQcaVersion): Word;
begin
  Result := 0;
  if ((Version.Flag shr 8) and $FF) = QcaFlagMultiNvm then
    Result := (Word(Version.ChipId) shl 8) + Version.PlatformId;
  if Result = $FFFF then
    Result := 0;
end;

function QcaFirmwareSubdirectory(constref Version: TQcaVersion): PChar;
var
  Board: Word;
  Index: Integer;
begin
  Result := nil;
  Board := QcaBoardId(Version);
  if Board = 0 then
    Exit;
  for Index := Low(CustomRom) to High(CustomRom) do
    if (CustomRom[Index] = Version.RomVersion) and (CustomBoard[Index] = Board) then
      Exit(CustomSubdirectory[Index]);
end;

{ Appends Text to Name at Position (the name stays terminated). }
procedure Append(Name: PChar; var Position: Integer; Text: PChar);
begin
  while (Text^ <> #0) and (Position < QcaFileNameBytes - 1) do
  begin
    Name[Position] := Text^;
    Inc(Position);
    Inc(Text);
  end;
  Name[Position] := #0;
end;

procedure AppendHex(Name: PChar; var Position: Integer; Value: LongWord; Digits: Integer);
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
  Append(Name, Position, @Text[0]);
end;

procedure AppendDirectory(constref Version: TQcaVersion; Name: PChar; var Position: Integer);
var
  Subdirectory: PChar;
begin
  Append(Name, Position, 'qca/');
  Subdirectory := QcaFirmwareSubdirectory(Version);
  if Subdirectory <> nil then
  begin
    Append(Name, Position, Subdirectory);
    Append(Name, Position, '/');
  end;
end;

procedure QcaRampatchName(constref Version: TQcaVersion; Name: PChar);
var
  Position: Integer;
begin
  Position := 0;
  Name[0] := #0;
  AppendDirectory(Version, Name, Position);
  Append(Name, Position, 'rampatch_usb_');
  AppendHex(Name, Position, Version.RomVersion, 8);
  Append(Name, Position, '.bin');
end;

procedure QcaNvmName(constref Version: TQcaVersion; Name: PChar);
var
  Position: Integer;
  Board: Word;
begin
  Position := 0;
  Name[0] := #0;
  Board := QcaBoardId(Version);
  AppendDirectory(Version, Name, Position);
  Append(Name, Position, 'nvm_usb_');
  AppendHex(Name, Position, Version.RomVersion, 8);
  if (Version.RamVersion = Wcn6855RamVersionGf20) or (Version.RamVersion = Wcn6855RamVersionGf21) then
    Append(Name, Position, '_gf');
  if Board <> 0 then
  begin
    Append(Name, Position, '_');
    AppendHex(Name, Position, Board, 4);
  end;
  Append(Name, Position, '.bin');
end;

function CheckQcaRampatch(Data: PByte; Size: QWord; constref Info: TQcaDeviceInfo;
  constref Version: TQcaVersion; out FileRom, FilePatch: LongWord): TQcaRampatchCheck;
var
  Field: PByte;
begin
  FileRom := 0;
  FilePatch := 0;
  { struct qca_rampatch_version: rom_version_high, rom_version_low and
    patch_version, little-endian 16-bit words. Linux reads it without
    looking at the file's size. }
  if (Data = nil) or (Size < QWord(Info.VersionOffset) + 6) or (Size < Info.RampatchHeader) then
    Exit(QcaRampatchTooShort);
  Field := @Data[Info.VersionOffset];
  FilePatch := Le16(@Field[4]);
  if QcaNeedsNoPatch(Version.RomVersion) then
    FileRom := (LongWord(Le16(@Field[0])) shl 16) or Le16(@Field[2])
  else
    FileRom := Le16(@Field[2]);
  { Equal patch versions are allowed: a download cut short after the
    controller took the version may be done again. }
  if (FileRom <> Version.RomVersion) or (FilePatch < Version.PatchVersion) then
    Exit(QcaRampatchMismatch);
  Result := QcaRampatchFits;
end;

end.
