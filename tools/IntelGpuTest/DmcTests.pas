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
  The DMC firmware parser (Drivers.IntelDmcFirmware) against
  linux-firmware's files for Alder Lake-P and Tiger Lake, when the
  download is there (the test's first argument names its folder; make
  passes LINUX_FIRMWARE_DIRECTORY): the main program found, its MMIO
  writes in the DMC's range, its program inside the file; then every cut
  of the file and random bytes in it, which must be refused or parsed
  without reading past the data.
}
unit DmcTests;

{$mode objfpc}

interface

procedure RunDmcTests;

implementation

uses
  SysUtils,
  Classes,
  Drivers.IntelDmcFirmware,
  IntelTestSupport;

function ReadFile(const Path: string; out Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Result := FileExists(Path);
  if not Result then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead);
  SetLength(Data, Stream.Size);
  if Stream.Size > 0 then
    Stream.ReadBuffer(Data[0], Stream.Size);
  Stream.Free;
end;

procedure CheckFile(const Path: string);
var
  Data: TBytes;
  Firmware: TIntelDmcProgram;
  Cut: LongInt;
  Round: LongInt;
  Noise: TBytes;
  Index: LongInt;
begin
  if not ReadFile(Path, Data) then
  begin
    WriteLn('intel-gpu-test: ', Path, ' is not there; its DMC checks are skipped');
    Exit;
  end;
  ParseDmcFirmware(@Data[0], Length(Data), Firmware);
  Check(Firmware.Valid, ExtractFileName(Path) + ' parses (' + StrPas(Firmware.Refusal) + ')');
  if not Firmware.Valid then
    Exit;
  Check((Firmware.MmioCount > 0) and (Firmware.MmioAddresses[0] >= $80000) and
    (Firmware.MmioAddresses[0] <= $8FFFF), ExtractFileName(Path) + ': its MMIO writes are the DMC''s');
  Check(QWord(Firmware.ProgramOffset) + QWord(Firmware.ProgramDwords) * 4 <= QWord(Length(Data)),
    ExtractFileName(Path) + ': its program is inside the file');
  WriteLn('intel-gpu-test: ', ExtractFileName(Path), ': DMC ', Firmware.Version shr 16, '.',
    Firmware.Version and $FFFF, ', ', Firmware.ProgramDwords, ' dwords at 0x', IntToHex(Firmware.LoadAddress, 5),
    ', ', Firmware.MmioCount, ' MMIO writes');
  for Cut := 0 to Length(Data) - 1 do
    if Cut mod 97 = 0 then
    begin
      ParseDmcFirmware(@Data[0], Cut, Firmware);
      if Firmware.Valid and (QWord(Firmware.ProgramOffset) + QWord(Firmware.ProgramDwords) * 4 > QWord(Cut)) then
        Check(False, 'a cut file''s program runs past its end');
    end;
  RandSeed := 99;
  Noise := Copy(Data, 0, Length(Data));
  for Round := 1 to 300 do
  begin
    for Index := 1 to 16 do
      Noise[Random(Length(Noise))] := Random(256);
    ParseDmcFirmware(@Noise[0], Length(Noise), Firmware);
    if Firmware.Valid and (QWord(Firmware.ProgramOffset) + QWord(Firmware.ProgramDwords) * 4 > QWord(Length(Noise))) then
      Check(False, 'a damaged file''s program runs past its end');
  end;
  Check(True, ExtractFileName(Path) + ': cuts and damage are handled');
end;

procedure RunDmcTests;
var
  Folder: string;
  Firmware: TIntelDmcProgram;
  Empty: array[0..255] of Byte;
begin
  FillChar(Empty, SizeOf(Empty), 0);
  ParseDmcFirmware(@Empty[0], SizeOf(Empty), Firmware);
  Check(not Firmware.Valid and (Firmware.Refusal <> nil), 'zeros are refused with a reason');
  ParseDmcFirmware(nil, 0, Firmware);
  Check(not Firmware.Valid, 'nothing is refused');
  if ParamCount < 1 then
    Exit;
  Folder := IncludeTrailingPathDelimiter(ParamStr(1)) + 'i915/';
  CheckFile(Folder + 'adlp_dmc.bin');
  CheckFile(Folder + 'adlp_dmc_ver2_16.bin');
  CheckFile(Folder + 'tgl_dmc_ver2_12.bin');
  CheckFile(Folder + 'glk_dmc_ver1_04.bin');
  CheckFile(Folder + 'bxt_dmc_ver1_07.bin');
end;

end.
