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
  The graphics devices' video BIOS: what a native driver reads the
  card's tables from.

    - The expansion ROM, where the firmware gave it an address: saved as
      vbios-rom-BUS-DEV.FN.rom, its images listed (each "55 AA" with a
      PCI data structure: the IDs, x86 or EFI code, the length) and an
      AMD ATOMBIOS or Intel VBT signature looked for.
    - Intel's OpRegion (the memory the device's ASLS register names):
      saved as opregion-BUS-DEV.FN.bin, its header described, and its
      video BIOS tables (VBT, from the OpRegion's mailbox 4 or the
      separate block OpRegion 2.0 allows) saved as vbt-BUS-DEV.FN.bin.

  On UEFI machines an AMD card's ROM usually has no address; its video
  BIOS is then the VFCT's (HardwareReport.Acpi).
}
unit HardwareReport.VideoBios;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer,
  HardwareReport.Pci;

procedure DescribeVideoBios(Writer: TReportWriter; const Functions: TPciFunctionList; ReadRoms: Boolean);

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  Util.Messages;

const
  OpRegionBytes = 8192;
  OpRegionMailboxVbt = $400;
  MaximumRomImages = 8;

function FileSuffix(constref PciFunction: TAbiPciFunction): string;
begin
  Result := Format('%s-%s.%d', [Hex(PciFunction.Bus, 2), Hex(PciFunction.Device, 2), PciFunction.FunctionNumber]);
end;

function FindText(const Bytes: TBytes; const Text: string; Start, Finish: Integer): Integer;
var
  Index: Integer;
  Matched: Integer;
begin
  if Finish > Length(Bytes) then
    Finish := Length(Bytes);
  for Index := Start to Finish - Length(Text) do
  begin
    Matched := 0;
    while (Matched < Length(Text)) and (Chr(Bytes[Index + Matched]) = Text[Matched + 1]) do
      Inc(Matched);
    if Matched = Length(Text) then
      Exit(Index);
  end;
  Result := -1;
end;

function CodeTypeText(CodeType: Byte): string;
begin
  case CodeType of
    0: Result := 'x86 (legacy video BIOS)';
    1: Result := 'Open Firmware';
    2: Result := 'PA-RISC';
    3: Result := 'EFI (GOP driver)';
  else
    Result := 'code type ' + IntToStr(CodeType);
  end;
end;

procedure DescribeRomImages(Writer: TReportWriter; const Rom: TBytes);
var
  Start: Integer;
  DataStructure: Integer;
  ImageBytes: Integer;
  Count: Integer;
  Last: Boolean;
begin
  Start := 0;
  Count := 0;
  repeat
    if ReadWord(Rom, Start) <> $AA55 then
      Break;
    DataStructure := Start + ReadWord(Rom, Start + $18);
    if AsciiText(Rom, DataStructure, 4) <> 'PCIR' then
      Break;
    ImageBytes := ReadWord(Rom, DataStructure + $10) * 512;
    Last := (ReadByte(Rom, DataStructure + $15) and $80) <> 0;
    Writer.Line(Format('      image at %sh: %s:%s, %d bytes, %s', [Hex(Start, 5), Hex(ReadWord(Rom, DataStructure + 4), 4),
      Hex(ReadWord(Rom, DataStructure + 6), 4), ImageBytes, CodeTypeText(ReadByte(Rom, DataStructure + $14))]));
    Inc(Count);
    if (ImageBytes = 0) or Last then
      Break;
    Inc(Start, ImageBytes);
  until Count = MaximumRomImages;
  if FindText(Rom, 'ATOMBIOS', 0, 4096) >= 0 then
    Writer.Line('      AMD ATOMBIOS signature found');
  if FindText(Rom, '$VBT', 0, Length(Rom)) >= 0 then
    Writer.Line('      Intel VBT signature found');
end;

procedure ReadExpansionRom(Writer: TReportWriter; Index: Integer; constref PciFunction: TAbiPciFunction);
var
  Rom: TBytes;
  Error: LongInt;
  Saved: string;
begin
  Error := ReadHardwareBytes(HardwareDataPciExpansionRom, Index, Rom);
  if Error = ErrorNotFound then
  begin
    Writer.Line('    expansion ROM: not readable (none, or the firmware gave it no address)');
    Exit;
  end;
  if Error <> ErrorNone then
  begin
    Writer.NoteProblem(PciAddressText(PciFunction) + ' expansion ROM: ' + ErrorText(Error));
    Exit;
  end;
  Saved := Writer.SaveBinary('vbios-rom-' + FileSuffix(PciFunction) + '.rom', Rom);
  Writer.Line(Format('    expansion ROM: %d bytes -> %s', [Length(Rom), Saved]));
  DescribeRomImages(Writer, Rom);
end;

procedure SaveVbt(Writer: TReportWriter; constref PciFunction: TAbiPciFunction; const OpRegion: TBytes; Start: Integer);
var
  VbtBytes: Integer;
begin
  { The VBT header: a 20-byte signature starting "$VBT", the version
    and the header's size, then the whole VBT's size (16 bits at 24). }
  VbtBytes := ReadWord(OpRegion, Start + 24);
  if (VbtBytes = 0) or (Start + VbtBytes > Length(OpRegion)) then
    VbtBytes := Length(OpRegion) - Start;
  Writer.Line(Format('      VBT at %sh: "%s", %d bytes -> %s', [Hex(Start, 4), Trim(AsciiText(OpRegion, Start, 20)),
    VbtBytes, Writer.SaveBinary('vbt-' + FileSuffix(PciFunction) + '.bin', Copy(OpRegion, Start, VbtBytes))]));
end;

procedure ReadOpRegion(Writer: TReportWriter; Index: Integer; constref PciFunction: TAbiPciFunction);
var
  OpRegion: TBytes;
  Error: LongInt;
  VbtStart: Integer;
begin
  Error := ReadHardwareBytes(HardwareDataGraphicsOpRegion, Index, OpRegion);
  if Error = ErrorNotFound then
  begin
    Writer.Line('    OpRegion: none (ASLS names none)');
    Exit;
  end;
  if Error <> ErrorNone then
  begin
    Writer.NoteProblem(PciAddressText(PciFunction) + ' OpRegion: ' + ErrorText(Error));
    Exit;
  end;
  Writer.Line(Format('    OpRegion: %d bytes at %sh -> %s', [Length(OpRegion),
    Hex(PciFunction.Configuration[$FC] or (LongWord(PciFunction.Configuration[$FD]) shl 8) or
    (LongWord(PciFunction.Configuration[$FE]) shl 16) or (LongWord(PciFunction.Configuration[$FF]) shl 24), 8),
    Writer.SaveBinary('opregion-' + FileSuffix(PciFunction) + '.bin', OpRegion)]));
  Writer.Line(Format('      version %d.%d, size %d KiB, mailboxes %sh, "%s", driver "%s"', [ReadByte(OpRegion, $17),
    ReadByte(OpRegion, $16), ReadLong(OpRegion, $10), Hex(ReadLong(OpRegion, $58), 2), Trim(AsciiText(OpRegion, $18, 32)),
    Trim(AsciiText(OpRegion, $48, 16))]));
  VbtStart := -1;
  if (Length(OpRegion) > OpRegionBytes) and (AsciiText(OpRegion, OpRegionBytes, 4) = '$VBT') then
    VbtStart := OpRegionBytes
  else if AsciiText(OpRegion, OpRegionMailboxVbt, 4) = '$VBT' then
    VbtStart := OpRegionMailboxVbt;
  if VbtStart >= 0 then
    SaveVbt(Writer, PciFunction, OpRegion, VbtStart)
  else
    Writer.Line('      no VBT found');
end;

procedure DescribeVideoBios(Writer: TReportWriter; const Functions: TPciFunctionList; ReadRoms: Boolean);
var
  Index: Integer;
  Any: Boolean;
begin
  Writer.Section('Video BIOS');
  Any := False;
  for Index := 0 to High(Functions) do
  begin
    if not PciIsDisplay(Functions[Index]) then
      Continue;
    Any := True;
    Writer.Line(Format('  %s  %s:%s', [PciAddressText(Functions[Index]), Hex(PciVendorId(Functions[Index]), 4),
      Hex(PciDeviceId(Functions[Index]), 4)]));
    if ReadRoms then
      ReadExpansionRom(Writer, Index, Functions[Index])
    else
      Writer.Line('    expansion ROM: not read (--no-rom)');
    if PciVendorId(Functions[Index]) = $8086 then
      ReadOpRegion(Writer, Index, Functions[Index]);
  end;
  if not Any then
    Writer.Line('  (no graphics device among the PCI functions)');
end;

end.
