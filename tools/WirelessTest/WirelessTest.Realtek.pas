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
  The Realtek rtw89 driver's pure parts: the models and firmware names,
  the efuse's logical map, and linux-firmware's own rtw89 files - the
  container, the image for each chip version, its sections, the
  register tables among the elements and their walk for an RFE type.
}
unit WirelessTest.Realtek;

{$mode objfpc}{$H+}

interface

procedure TestRealtek(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  RealtekWireless.Models,
  RealtekWireless.FirmwareFile,
  RealtekWireless.PhyTables;

var
  WriteCount: Integer;
  LastAddress: LongWord;

procedure CountWrite(Context: Pointer; Address, Data: LongWord);
begin
  Inc(WriteCount);
  LastAddress := Address;
end;

procedure TestModels;
var
  Name: array[0..63] of Char;
begin
  Check((FindRealtekModel($B852) <> nil) and (FindRealtekModel($B852)^.Chip = ChipRtl8852b), '10ec:b852 is an RTL8852BE');
  Check(FindRealtekModel($1234) = nil, 'other Realtek devices are not taken');
  RealtekFirmwareName(FindRealtekModel($C852)^, 2, @Name[0]);
  Check(StrPas(@Name[0]) = 'rtw89/rtw8852c_fw-2.bin', 'the RTL8852CE''s newest firmware name');
  RealtekFirmwareName(FindRealtekModel($8852)^, 0, @Name[0]);
  Check(StrPas(@Name[0]) = 'rtw89/rtw8852a_fw.bin', 'format 0 has no suffix');
end;

procedure TestEfuse;
var
  Physical: array[0..1215] of Byte;
  Logical: array[0..2047] of Byte;
begin
  FillChar(Physical, SizeOf(Physical), $FF);
  { Block 0x80 (logical 0x400: the MAC address), words 0-2 present
    (word 3 absent): headers 0x08, 0x08. }
  Physical[4] := $08;
  Physical[5] := $08;
  Physical[6] := $00;
  Physical[7] := $E0;
  Physical[8] := $4C;
  Physical[9] := $12;
  Physical[10] := $34;
  Physical[11] := $56;
  { Block 0x59 (logical 0x2C8), word 1 only (0x2CA: RFE type 1). }
  Physical[12] := $05;
  Physical[13] := $9D;
  Physical[14] := $01;
  Physical[15] := $00;
  Check(DecodeLogicalEfuse(@Physical[0], 1216, 4, @Logical[0], 2048), 'an efuse map decodes');
  Check((Logical[EfuseMacAddressOffset] = $00) and (Logical[EfuseMacAddressOffset + 1] = $E0) and
    (Logical[EfuseMacAddressOffset + 5] = $56), 'efuse: the MAC address at 0x400');
  Check(Logical[EfuseRfeTypeOffset] = 1, 'efuse: the RFE type at 0x2CA');
  Check(Logical[$406] = $FF, 'efuse: absent words stay 0xFF');
end;

function LoadFile(const Path: string; out Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Result := FileExists(Path);
  if not Result then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
end;

procedure TestFile(const Folder, Name: string; ImageType: Byte; Cv: Byte; WantTables: Boolean);
var
  Data: TBytes;
  Firmware: TRealtekFirmware;
  Image: TRealtekImage;
  Index, Count, Path, Written, Tables: Integer;
  Walked: Boolean;
  Pairs: PByte;
begin
  if not LoadFile(IncludeTrailingPathDelimiter(Folder) + 'rtw89/' + Name, Data) then
  begin
    WriteLn('skip rtw89/', Name, ' (make wifi-firmware)');
    Exit;
  end;
  Check(ParseRealtekContainer(@Data[0], Length(Data), Firmware) and Firmware.Container,
    Name + ': a firmware container');
  Check(SelectRealtekImage(@Data[0], Length(Data), ImageType, Cv, Image),
    Name + ': image ' + IntToStr(ImageType) + ' for CV ' + IntToStr(Cv) + ' parses');
  Check(Image.Valid and (Image.Cv <= Cv) and (Image.SectionCount >= 3) and (Image.HeaderVersion = 0),
    Name + ': its sections fill the image (' + IntToStr(Image.SectionCount) + ')');
  Tables := 0;
  for Index := 0 to Firmware.ElementCount - 1 do
    if RegisterTableOf(Firmware.Elements[Index], Pairs, Count, Path) then
    begin
      Inc(Tables);
      WriteCount := 0;
      Walked := WalkPhyTable(Pairs, Count, 1, Cv, @CountWrite, nil, Written);
      Check(Walked and (Written = WriteCount) and
        (Written > 0) and (Written <= Count), Name + ': register table ' + IntToStr(Firmware.Elements[Index].Identifier)
        + ' walks for RFE 1 (' + IntToStr(Written) + ' of ' + IntToStr(Count) + ')');
    end;
  if WantTables then
    Check(Tables >= 4, Name + ': the BB, gain, radio and NCTL tables come with the file');
end;

procedure TestRealtek(const Folder: string);
begin
  TestModels;
  TestEfuse;
  TestFile(Folder, 'rtw8852a_fw.bin', FirmwareTypeNormal, 1, False);
  TestFile(Folder, 'rtw8852a_fw-1.bin', FirmwareTypeNormal, 2, True);
  TestFile(Folder, 'rtw8852b_fw.bin', FirmwareTypeNormal, 1, False);
  TestFile(Folder, 'rtw8852b_fw-1.bin', FirmwareTypeNormalCe, 2, False);
  TestFile(Folder, 'rtw8852b_fw-2.bin', FirmwareTypeNormalCe, 1, True);
  TestFile(Folder, 'rtw8852c_fw-2.bin', FirmwareTypeNormal, 2, True);
end;

end.
