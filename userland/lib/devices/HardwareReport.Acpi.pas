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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The ACPI tables: each listed with its signature, length, revision and
  makers' IDs, and saved whole in the report's acpi/ folder (as
  SIGNATURE.dat, SSDT1.dat, ... - what acpidump -b writes, so iasl -d
  disassembles them).

  What graphics drivers look for there:
    - VFCT, where UEFI firmware leaves an AMD card's video BIOS (amdgpu
      reads it first): its image is saved as vbios-vfct-BUS-DEV.FN.rom;
    - ATRM, the ACPI method some laptops' firmware hands the discrete
      card's video BIOS out by: looked for by name in the DSDT and SSDTs;
    - Intel's OpRegion is not a table but the graphics device's (ASLS),
      read by HardwareReport.VideoBios; its ACPI methods (_DSM, OPRG)
      are in the DSDT and SSDTs saved here.
}
unit HardwareReport.Acpi;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer;

procedure DescribeAcpiTables(Writer: TReportWriter);

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  Util.Messages;

const
  AcpiFolder = 'acpi';
  { The VFCT's video BIOS images: after the table header and its own
    fields, at VBIOSImageOffset, each a header (PCI bus, device and
    function in 32 bits each, vendor, device, subsystem vendor and
    subsystem in 16, revision and image length in 32) and the image. }
  VfctImageOffsetField = 36 + 16;
  VfctImageHeaderBytes = 28;
  { ATRM and _ROM hand out a video BIOS; ATIF, ATPX and ATCS are AMD's
    interfaces, OPRG Intel's OpRegion, GFX0 and PEG0 the usual names of
    the integrated and the discrete graphics devices. }
  GraphicsAmlNames: array[0..8] of string = ('ATRM', '_ROM', 'ATIF', 'ATPX', 'ATCS', 'OPRG', 'IGDS', 'GFX0', 'PEG0');

function SignatureOf(const Table: TBytes): string;
begin
  Result := AsciiText(Table, 0, 4);
end;

function SavedName(const Signature: string; Instance: Integer): string;
begin
  if Instance = 0 then
    Result := Signature + '.dat'
  else
    Result := Signature + IntToStr(Instance) + '.dat';
end;

{ Whether the AML of a DSDT or SSDT names Name (as a method or object:
  its four characters appear). }
function AmlMentions(const Table: TBytes; const Name: string): Boolean;
var
  Index: Integer;
begin
  for Index := 36 to Length(Table) - 4 do
    if (Chr(Table[Index]) = Name[1]) and (Chr(Table[Index + 1]) = Name[2]) and (Chr(Table[Index + 2]) = Name[3]) and
       (Chr(Table[Index + 3]) = Name[4]) then
      Exit(True);
  Result := False;
end;

procedure SaveVfctImages(Writer: TReportWriter; const Table: TBytes);
var
  Offset: LongWord;
  ImageLength: LongWord;
  Name: string;
begin
  Offset := ReadLong(Table, VfctImageOffsetField);
  while (Offset > 0) and (QWord(Offset) + VfctImageHeaderBytes <= QWord(Length(Table))) do
  begin
    ImageLength := ReadLong(Table, Offset + 24);
    if (ImageLength = 0) or (QWord(Offset) + VfctImageHeaderBytes + ImageLength > QWord(Length(Table))) then
      Break;
    Name := Format('vbios-vfct-%s-%s.%d.rom', [Hex(ReadLong(Table, Offset), 2), Hex(ReadLong(Table, Offset + 4), 2),
      ReadLong(Table, Offset + 8)]);
    Writer.Line(Format('    VFCT video BIOS for %s:%s.%d, %s:%s (subsystem %s:%s), revision %sh, %d bytes -> %s', [
      Hex(ReadLong(Table, Offset), 2), Hex(ReadLong(Table, Offset + 4), 2), ReadLong(Table, Offset + 8),
      Hex(ReadWord(Table, Offset + 12), 4), Hex(ReadWord(Table, Offset + 14), 4), Hex(ReadWord(Table, Offset + 16), 4),
      Hex(ReadWord(Table, Offset + 18), 4), Hex(ReadLong(Table, Offset + 20), 2), ImageLength,
      Writer.SaveBinary(Name, Copy(Table, Offset + VfctImageHeaderBytes, ImageLength))]));
    Offset := Offset + VfctImageHeaderBytes + ImageLength;
  end;
end;

procedure DescribeAcpiTables(Writer: TReportWriter);
var
  Index: Integer;
  Table: TBytes;
  Error: LongInt;
  Signature: string;
  Seen: array of string;
  Instance: Integer;
  Saved: string;
  Mentions: string;
  Name: string;
begin
  Writer.Section('ACPI tables');
  Seen := nil;
  if not DirectoryExists(IncludeTrailingPathDelimiter(Writer.Folder) + AcpiFolder) then
    CreateDir(IncludeTrailingPathDelimiter(Writer.Folder) + AcpiFolder);
  Index := 0;
  repeat
    Error := ReadHardwareBytes(HardwareDataAcpiTable, Index, Table);
    if Error <> ErrorNone then
    begin
      if Error <> ErrorNotFound then
        Writer.NoteProblem('ACPI tables: ' + ErrorText(Error) + ' (hwreport must run as root)');
      Break;
    end;
    Signature := SignatureOf(Table);
    Instance := 0;
    for Name in Seen do
      if Name = Signature then
        Inc(Instance);
    SetLength(Seen, Length(Seen) + 1);
    Seen[High(Seen)] := Signature;
    Saved := Writer.SaveBinary(AcpiFolder + '/' + SavedName(Signature, Instance), Table);
    if Signature = 'FACS' then
      Writer.Line(Format('  %s  %7d bytes  -> %s', [Signature, Length(Table), Saved]))
    else
      Writer.Line(Format('  %s  %7d bytes  revision %d  OEM "%s" "%s" revision %sh  creator "%s" %sh  -> %s', [
        Signature, Length(Table), ReadByte(Table, 8), AsciiText(Table, 10, 6), AsciiText(Table, 16, 8),
        Hex(ReadLong(Table, 24), 8), AsciiText(Table, 28, 4), Hex(ReadLong(Table, 32), 8), Saved]));
    if Signature = 'VFCT' then
      SaveVfctImages(Writer, Table);
    if (Signature = 'DSDT') or (Signature = 'SSDT') then
    begin
      Mentions := '';
      for Name in GraphicsAmlNames do
        if AmlMentions(Table, Name) then
          Mentions := Mentions + ' ' + Name;
      if Mentions <> '' then
        Writer.Line('    names graphics drivers look for:' + Mentions);
    end;
    Inc(Index);
  until False;
  if Index = 0 then
    Writer.Line('  (none could be read)');
  Writer.Line('');
  Writer.Line('  VFCT (AMD video BIOS from UEFI): ' + BoolToStr(FileExists(IncludeTrailingPathDelimiter(Writer.Folder) +
    AcpiFolder + '/VFCT.dat'), 'present', 'absent'));
end;

end.
