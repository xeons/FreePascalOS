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
  The display path: the framebuffer the firmware's graphics output
  (GOP) left when the kernel started (its mode, pitch, pixel format and
  address, and which PCI device's BAR holds it), the displays the kernel
  made of it and of other adapters (which driver drives each), the
  graphics options in effect, and every EDID found (the firmware's, the
  displays'), decoded and saved as edid-NAME.bin.
}
unit HardwareReport.Displays;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer,
  HardwareReport.Pci;

procedure DescribeDisplayPath(Writer: TReportWriter; const Functions: TPciFunctionList; const KernelOptions: string);

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  Util.Messages;

function PixelFormatText(Code: LongWord): string;
begin
  case Code of
    0: Result := 'none';
    1: Result := 'red-green-blue, 8 bits each';
    2: Result := 'blue-green-red, 8 bits each';
    3: Result := 'r5g6b5';
  else
    Result := 'format ' + IntToStr(Code);
  end;
end;

function ManufacturerText(const Edid: TBytes): string;
var
  Code: Word;
begin
  Code := (Word(ReadByte(Edid, 8)) shl 8) or ReadByte(Edid, 9);
  Result := Chr(Ord('A') - 1 + ((Code shr 10) and 31)) + Chr(Ord('A') - 1 + ((Code shr 5) and 31)) +
    Chr(Ord('A') - 1 + (Code and 31));
end;

function DescriptorText(const Edid: TBytes; Start: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := Start + 5 to Start + 17 do
  begin
    if ReadByte(Edid, Index) = 10 then
      Break;
    Result := Result + AsciiText(Edid, Index, 1);
  end;
  Result := Trim(Result);
end;

procedure DescribeEdid(Writer: TReportWriter; const Edid: TBytes; const SaveAs: string);
var
  Descriptor: Integer;
  Start: Integer;
  Clock: Word;
  Sum: Byte;
  Index: Integer;
begin
  Sum := 0;
  for Index := 0 to 127 do
    Sum := Byte(Sum + ReadByte(Edid, Index));
  Writer.Line(Format('    EDID %d.%d: %s, product %sh, serial %d, made week %d of %d, %s input, %dx%d cm, checksum %s, %d extension block(s) (not read) -> %s',
    [ReadByte(Edid, 18), ReadByte(Edid, 19), ManufacturerText(Edid), Hex(ReadWord(Edid, 10), 4), ReadLong(Edid, 12),
     ReadByte(Edid, 16), 1990 + ReadByte(Edid, 17), BoolToStr((ReadByte(Edid, 20) and $80) <> 0, 'digital', 'analog'),
     ReadByte(Edid, 21), ReadByte(Edid, 22), BoolToStr(Sum = 0, 'good', 'BAD'), ReadByte(Edid, 126),
     Writer.SaveBinary(SaveAs, Edid)]));
  for Descriptor := 0 to 3 do
  begin
    Start := 54 + Descriptor * 18;
    Clock := ReadWord(Edid, Start);
    if Clock <> 0 then
      Writer.Line(Format('      timing: %dx%d, pixel clock %d.%.2d MHz', [
        ReadByte(Edid, Start + 2) or ((ReadByte(Edid, Start + 4) and $F0) shl 4),
        ReadByte(Edid, Start + 5) or ((ReadByte(Edid, Start + 7) and $F0) shl 4), Clock div 100, Clock mod 100]))
    else
      case ReadByte(Edid, Start + 3) of
        $FC: Writer.Line('      name: ' + DescriptorText(Edid, Start));
        $FF: Writer.Line('      serial: ' + DescriptorText(Edid, Start));
        $FE: Writer.Line('      text: ' + DescriptorText(Edid, Start));
        $FD: Writer.Line(Format('      range: %d-%d Hz vertical, %d-%d kHz horizontal', [ReadByte(Edid, Start + 5),
          ReadByte(Edid, Start + 6), ReadByte(Edid, Start + 7), ReadByte(Edid, Start + 8)]));
      end;
  end;
  Writer.HexDump(Edid, 128, '      ');
end;

{ The PCI function whose memory BAR holds Physical, as text. }
function HolderOf(const Functions: TPciFunctionList; Physical: QWord): string;
var
  Index: Integer;
  BarIndex: Integer;
  Low: LongWord;
  Address: QWord;
begin
  Result := 'no PCI BAR found holding it';
  for Index := 0 to High(Functions) do
  begin
    if (Functions[Index].Configuration[$0E] and $7F) <> 0 then
      Continue;
    for BarIndex := 0 to 5 do
    begin
      Low := Functions[Index].Configuration[$10 + BarIndex * 4] or
        (LongWord(Functions[Index].Configuration[$11 + BarIndex * 4]) shl 8) or
        (LongWord(Functions[Index].Configuration[$12 + BarIndex * 4]) shl 16) or
        (LongWord(Functions[Index].Configuration[$13 + BarIndex * 4]) shl 24);
      if (Low and 1) <> 0 then
        Continue;
      Address := Low and $FFFFFFF0;
      if (((Low shr 1) and 3) = 2) and (BarIndex < 5) then
        Address := Address or (QWord(Functions[Index].Configuration[$14 + BarIndex * 4] or
          (LongWord(Functions[Index].Configuration[$15 + BarIndex * 4]) shl 8) or
          (LongWord(Functions[Index].Configuration[$16 + BarIndex * 4]) shl 16) or
          (LongWord(Functions[Index].Configuration[$17 + BarIndex * 4]) shl 24)) shl 32);
      if (Functions[Index].BarSizes[BarIndex] > 0) and (Physical >= Address) and
         (Physical - Address < Functions[Index].BarSizes[BarIndex]) then
        Exit(Format('BAR %d of %s (%s:%s), at offset %sh', [BarIndex, PciAddressText(Functions[Index]),
          Hex(PciVendorId(Functions[Index]), 4), Hex(PciDeviceId(Functions[Index]), 4), Hex(Physical - Address, 1)]));
    end;
  end;
end;

procedure DescribeFirmwareFramebuffer(Writer: TReportWriter; const Functions: TPciFunctionList);
var
  Framebuffer: TAbiFirmwareFramebuffer;
  Error: LongInt;
begin
  Writer.Line('  Firmware framebuffer (UEFI GOP, as the loader handed it over):');
  Error := ReadHardwareRecord(HardwareDataFirmwareFramebuffer, 0, Framebuffer, SizeOf(Framebuffer));
  if Error <> ErrorNone then
  begin
    Writer.NoteProblem('firmware framebuffer: ' + ErrorText(Error));
    Exit;
  end;
  if Framebuffer.PhysicalBase = 0 then
  begin
    Writer.Line('    none (the firmware left no graphics output)');
    Exit;
  end;
  Writer.Field('  Mode', Format('%dx%d, %d pixels a line (pitch %d bytes)', [Framebuffer.Width, Framebuffer.Height,
    Framebuffer.PixelsPerScanLine, Framebuffer.PixelsPerScanLine * 4]));
  Writer.Field('  Pixel format', PixelFormatText(Framebuffer.PixelFormat));
  Writer.Field('  Address', Format('%sh, %s', [Hex(Framebuffer.PhysicalBase, 1), SizeText(Framebuffer.SizeInBytes)]));
  Writer.Field('  In', HolderOf(Functions, Framebuffer.PhysicalBase));
  if Framebuffer.HasEdid <> 0 then
    DescribeEdid(Writer, BytesOf(@Framebuffer.Edid[0], HardwareEdidBytes), 'edid-firmware.bin')
  else
    Writer.Line('    EDID: the firmware gave none');
end;

procedure DescribeDisplays(Writer: TReportWriter);
var
  Display: TAbiDisplayDescription;
  Index: Integer;
begin
  Index := 0;
  while ReadHardwareRecord(HardwareDataDisplay, Index, Display, SizeOf(Display)) = ErrorNone do
  begin
    Writer.Line('');
    Writer.Line(Format('  Display %d (/dev/display%s): driven by %s', [Index, BoolToStr(Index = 0, '', IntToStr(Index)),
      PChar(@Display.DriverName[0])]));
    Writer.Field('  Mode', Format('%dx%d, pitch %d bytes, up to %dx%d', [Display.Width, Display.Height, Display.Pitch,
      Display.MaximumWidth, Display.MaximumHeight]));
    Writer.Field('  Framebuffer', Format('%sh, %s', [Hex(Display.FramebufferPhysical, 1),
      SizeText(Display.FramebufferBytes)]));
    Writer.Field('  Size', Format('%dx%d mm, %d DPI', [Display.WidthMillimetres, Display.HeightMillimetres, Display.Dpi]));
    Writer.Field('  Capabilities', Hex(Display.Capabilities, 2) + 'h');
    if Display.HasEdid <> 0 then
      DescribeEdid(Writer, BytesOf(@Display.Edid[0], HardwareEdidBytes), Format('edid-display%d.bin', [Index]));
    Inc(Index);
  end;
  if Index = 0 then
    Writer.Line('  No display device.');
end;

procedure DescribeGraphicsOptions(Writer: TReportWriter; const KernelOptions: string);
var
  Words: TStringArray;
  Word_: string;
  Found: string;
begin
  Found := '';
  Words := KernelOptions.Split([' ']);
  for Word_ in Words do
    if (Copy(Word_, 1, 4) = 'gpu=') or (Copy(Word_, 1, 4) = 'gpu.') or (Copy(Word_, 1, 4) = 'dpi=') then
      Found := Found + ' ' + Word_;
  if Found = '' then
    Found := ' none (every native driver may start)';
  Writer.Field('Graphics options', Trim(Found));
end;

procedure DescribeDisplayPath(Writer: TReportWriter; const Functions: TPciFunctionList; const KernelOptions: string);
begin
  Writer.Section('Display path');
  DescribeGraphicsOptions(Writer, KernelOptions);
  DescribeFirmwareFramebuffer(Writer, Functions);
  DescribeDisplays(Writer);
end;

end.
