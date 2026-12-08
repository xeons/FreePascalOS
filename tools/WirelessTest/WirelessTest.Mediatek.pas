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
  The MediaTek mt76 driver's pure parts: the models, the MT7921
  family's address map, and linux-firmware's ROM patches and RAM codes
  for the MT7921, MT7922 and MT7925.
}
unit WirelessTest.Mediatek;

{$mode objfpc}{$H+}

interface

procedure TestMediatek(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  MediatekWireless.FirmwareFile;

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

procedure TestFiles(const Folder: string; Model: PMediatekModel);
var
  Data: TBytes;
  Firmware: TMediatekFirmware;
  Name: string;
  Index: Integer;
  Inside, Parsed: Boolean;
begin
  Name := StrPas(Model^.PatchFile);
  if LoadFile(IncludeTrailingPathDelimiter(Folder) + Name, Data) then
  begin
    Parsed := ParseMediatekPatch(@Data[0], Length(Data), Firmware);
    Check(Parsed and (Firmware.RegionCount > 0),
      Name + ': the patch''s ' + IntToStr(Firmware.RegionCount) + ' regions parse');
    Check(Firmware.BuildDate[0] in ['0'..'9'], Name + ': a build date (' + StrPas(@Firmware.BuildDate[0]) + ')');
    Check((Firmware.Regions[0].Mode and DownloadModeNeedResponse) <> 0, Name + ': each region asks for an answer');
  end
  else
    WriteLn('skip ', Name, ' (make wifi-firmware)');
  Name := StrPas(Model^.RamFile);
  if LoadFile(IncludeTrailingPathDelimiter(Folder) + Name, Data) then
  begin
    Parsed := ParseMediatekRam(@Data[0], Length(Data), Firmware);
    Check(Parsed and (Firmware.RegionCount > 0),
      Name + ': the RAM code''s ' + IntToStr(Firmware.RegionCount) + ' regions parse (version ' +
      StrPas(@Firmware.Version[0]) + ')');
    Inside := True;
    for Index := 0 to Firmware.RegionCount - 1 do
      if Firmware.Regions[Index].Offset + Firmware.Regions[Index].Length > LongWord(Length(Data)) then
        Inside := False;
    Check(Inside and (Firmware.BuildDate[0] in ['0'..'9']), Name + ': the regions lie inside the file, built ' +
      StrPas(@Firmware.BuildDate[0]));
  end
  else
    WriteLn('skip ', Name, ' (make wifi-firmware)');
end;

procedure TestMediatek(const Folder: string);
var
  Offset: LongWord;
  UsesRemap: Boolean;
  Remap: Word;
begin
  Check((FindMediatekModel($7922) <> nil) and (FindMediatekModel($7922)^.Chip = ChipMt7922), '14c3:7922 is an MT7922');
  Check(FindMediatekModel($1234) = nil, 'other MediaTek devices are not taken');
  Check(Mt7921BarOffset($7C060010, Offset, UsesRemap, Remap) and not UsesRemap and (Offset = $E0010),
    'MT_CONN_ON_LPCTL is in the host CSR window (0xE0010)');
  Check(Mt7921BarOffset($70010200, Offset, UsesRemap, Remap) and UsesRemap and (Remap = $7001) and
    (Offset = $40200), 'MT_HW_CHIPID goes through the L1 remap');
  Check(Mt7921BarOffset($54000010, Offset, UsesRemap, Remap) and (Offset = $02010), 'the WFDMA window');
  Check(Mt7921BarOffset($0000D000, Offset, UsesRemap, Remap) and (Offset = $D000), 'low addresses as they are');
  TestFiles(Folder, FindMediatekModel($7961));
  TestFiles(Folder, FindMediatekModel($7922));
  TestFiles(Folder, FindMediatekModel($7925));
end;

end.
