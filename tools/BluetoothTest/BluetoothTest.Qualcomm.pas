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

{ The Qualcomm ROME setup's decisions (QualcommBluetooth.Rules) against
  Linux 7.3.7's btusb_main.c: the ROME ids, struct qca_version,
  qca_devices_table, the board id, the file names and the rampatch's
  version check, with synthetic answers and files; the rampatch of
  linux-firmware for ROM 0302h when the firmware directory has it. And
  enhanced_sync_conn_capable with the quirk ROME sets. }
unit BluetoothTest.Qualcomm;

{$mode objfpc}
{$H+}

interface

procedure TestQualcommSetup(const FirmwareDirectory: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Bluetooth.Controller,
  Bluetooth.ScoRules,
  QualcommBluetooth.Rules;

{ A QCA_GET_TARGET_VERSION answer. }
function VersionAnswer(Rom, Patch, Ram: LongWord; Chip, Platform: Byte; Flag: Word): TBytes;
begin
  Result := nil;
  SetLength(Result, QcaVersionBytes);
  FillChar(Result[0], QcaVersionBytes, 0);
  Move(Rom, Result[0], 4);
  Move(Patch, Result[4], 4);
  Move(Ram, Result[8], 4);
  Result[12] := Chip;
  Result[13] := Platform;
  Move(Flag, Result[14], 2);
end;

{ A rampatch of HeaderBytes and a body, its qca_rampatch_version at
  Offset. }
function Rampatch(HeaderBytes, Offset: Integer; High, Low, Patch: Word): TBytes;
begin
  Result := nil;
  SetLength(Result, HeaderBytes + 64);
  FillChar(Result[0], Length(Result), $5A);
  Move(High, Result[Offset], 2);
  Move(Low, Result[Offset + 2], 2);
  Move(Patch, Result[Offset + 4], 2);
end;

procedure TestQualcommSetup(const FirmwareDirectory: string);
var
  Answer, FileBytes: TBytes;
  Version: TQcaVersion;
  Info: TQcaDeviceInfo;
  Name: array[0..QcaFileNameBytes - 1] of Char;
  FileRom, FilePatch: LongWord;
  Stream: TMemoryStream;
  Path: string;
begin
  Check(IsQcaRomeDevice($04CA, $3015), 'qca: 04CA:3015 (the Acer Spin''s QCA9377) is ROME');
  Check(IsQcaRomeDevice($0CF3, $E300) and IsQcaRomeDevice($13D3, $3503), 'qca: the table''s first and last vendors');
  Check(not IsQcaRomeDevice($0489, $E036), 'qca: 0489:E036 is ATH3012, not ROME');
  Check(not IsQcaRomeDevice($8087, $0032), 'qca: an Intel controller is not ROME');

  Answer := VersionAnswer($00000302, $00000111, $00000000, $00, $00, $0000);
  Check(DecodeQcaVersion(@Answer[0], Length(Answer), Version), 'qca: a 20-byte version answer');
  Check((Version.RomVersion = $302) and (Version.PatchVersion = $111), 'qca: rom_version and patch_version');
  Check(not DecodeQcaVersion(@Answer[0], 19, Version), 'qca: a 19-byte answer is refused');
  DecodeQcaVersion(@Answer[0], Length(Answer), Version);
  Check(FindQcaDeviceInfo($302, Info) and (Info.RampatchHeader = 28) and (Info.NvmHeader = 4) and
    (Info.VersionOffset = 16), 'qca: Rome 3.2 is 28, 4, 16');
  Check(FindQcaDeviceInfo($101, Info) and (Info.RampatchHeader = 20) and (Info.VersionOffset = 8),
    'qca: Rome 1.1 is 20, 4, 8');
  Check(FindQcaDeviceInfo($00190200, Info) and (Info.RampatchHeader = 40), 'qca: WCN785x 2.0 is 40, 4, 16');
  Check(not FindQcaDeviceInfo($303, Info) and not QcaNeedsNoPatch($303), 'qca: ROM 0303h is not supported');
  Check(not FindQcaDeviceInfo($00140100, Info) and QcaNeedsNoPatch($00140100),
    'qca: an unknown high ROM version needs nothing');

  Check(QcaBoardId(Version) = 0, 'qca: no multi-NVM flag, no board id');
  QcaRampatchName(Version, @Name[0]);
  Check(StrPas(@Name[0]) = 'qca/rampatch_usb_00000302.bin', 'qca: the rampatch name');
  QcaNvmName(Version, @Name[0]);
  Check(StrPas(@Name[0]) = 'qca/nvm_usb_00000302.bin', 'qca: the NVM name');

  Answer := VersionAnswer($00130201, $0, $400C1211, $03, $0A, $8000);
  DecodeQcaVersion(@Answer[0], Length(Answer), Version);
  Check(QcaBoardId(Version) = $030A, 'qca: board id from chip and platform with QCA_FLAG_MULTI_NVM');
  QcaRampatchName(Version, @Name[0]);
  Check(StrPas(@Name[0]) = 'qca/QCA2066/rampatch_usb_00130201.bin', 'qca: QCA2066''s subdirectory');
  QcaNvmName(Version, @Name[0]);
  Check(StrPas(@Name[0]) = 'qca/QCA2066/nvm_usb_00130201_gf_030a.bin', 'qca: the NVM name with _gf and the board');
  Answer := VersionAnswer($00130201, $0, $0, $FF, $FF, $8000);
  DecodeQcaVersion(@Answer[0], Length(Answer), Version);
  Check(QcaBoardId(Version) = 0, 'qca: board id FFFFh is none');
  Answer := VersionAnswer($00130200, $0, $0, $01, $07, $8000);
  DecodeQcaVersion(@Answer[0], Length(Answer), Version);
  QcaNvmName(Version, @Name[0]);
  Check(StrPas(@Name[0]) = 'qca/nvm_usb_00130200_0107.bin', 'qca: a board without a subdirectory');

  { The rampatch check. }
  Answer := VersionAnswer($00000302, $00000111, 0, 0, 0, 0);
  DecodeQcaVersion(@Answer[0], Length(Answer), Version);
  FindQcaDeviceInfo($302, Info);
  FileBytes := Rampatch(28, 16, $0000, $0302, $0111);
  Check(CheckQcaRampatch(@FileBytes[0], Length(FileBytes), Info, Version, FileRom, FilePatch) = QcaRampatchFits,
    'qca: an equal patch version fits');
  Check((FileRom = $302) and (FilePatch = $111), 'qca: the file''s versions');
  FileBytes := Rampatch(28, 16, $0000, $0302, $0110);
  Check(CheckQcaRampatch(@FileBytes[0], Length(FileBytes), Info, Version, FileRom, FilePatch) =
    QcaRampatchMismatch, 'qca: an older patch is refused');
  FileBytes := Rampatch(28, 16, $0000, $0300, $0200);
  Check(CheckQcaRampatch(@FileBytes[0], Length(FileBytes), Info, Version, FileRom, FilePatch) =
    QcaRampatchMismatch, 'qca: another ROM''s patch is refused');
  Check(CheckQcaRampatch(@FileBytes[0], 20, Info, Version, FileRom, FilePatch) = QcaRampatchTooShort,
    'qca: a file shorter than its header is refused');
  { A high ROM version takes rom_version_high too. }
  Answer := VersionAnswer($00130201, $00000005, 0, 0, 0, 0);
  DecodeQcaVersion(@Answer[0], Length(Answer), Version);
  FindQcaDeviceInfo($00130201, Info);
  FileBytes := Rampatch(40, 16, $0013, $0201, $0006);
  Check((CheckQcaRampatch(@FileBytes[0], Length(FileBytes), Info, Version, FileRom, FilePatch) = QcaRampatchFits)
    and (FileRom = $00130201), 'qca: a WCN6855 rampatch''s 32-bit ROM version');

  { linux-firmware's rampatch for the QCA9377's Bluetooth, if there. }
  Path := IncludeTrailingPathDelimiter(FirmwareDirectory) + 'qca/rampatch_usb_00000302.bin';
  if (FirmwareDirectory <> '') and FileExists(Path) then
  begin
    Stream := TMemoryStream.Create;
    try
      Stream.LoadFromFile(Path);
      Answer := VersionAnswer($00000302, $00000000, 0, 0, 0, 0);
      DecodeQcaVersion(@Answer[0], Length(Answer), Version);
      FindQcaDeviceInfo($302, Info);
      Check(CheckQcaRampatch(Stream.Memory, Stream.Size, Info, Version, FileRom, FilePatch) = QcaRampatchFits,
        'qca: linux-firmware''s rampatch_usb_00000302.bin fits ROM 0302h');
      Check(FileRom = $302, 'qca: its ROM version is 0302h');
    finally
      Stream.Free;
    end;
  end;

  Check(EnhancedSetupUsable($08, 0, BluetoothQuirkBrokenEnhancedSetupSync), 'sco: the enhanced setup when listed');
  Check(not EnhancedSetupUsable($08, BluetoothQuirkBrokenEnhancedSetupSync, BluetoothQuirkBrokenEnhancedSetupSync),
    'sco: not with HCI_QUIRK_BROKEN_ENHANCED_SETUP_SYNC_CONN');
  Check(not EnhancedSetupUsable($F7, 0, BluetoothQuirkBrokenEnhancedSetupSync), 'sco: not when unlisted');
end;

end.
