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
  The PCI functions: for each, its address, IDs (vendor, device,
  subsystem, revision), class, command and interrupt registers, BARs
  (address, size, 32 or 64 bits, prefetchable), expansion ROM, a
  bridge's bus numbers and windows, the capabilities
  (HardwareReport.PciCapabilities) and the whole configuration space as
  a hex dump. A graphics device also gets its chip family and whether
  the firmware files its driver needs are in /lib/firmware.
}
unit HardwareReport.Pci;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  HardwareReport.Writer;

type
  TPciFunctionList = array of TAbiPciFunction;

{ Reads every function (empty, with the reason noted, if they cannot be
  read). }
function ReadPciFunctions(Writer: TReportWriter): TPciFunctionList;

procedure DescribePciFunctions(Writer: TReportWriter; const Functions: TPciFunctionList);
{ One function: its registers decoded, its capabilities and its
  configuration space as hex. }
procedure DescribePciFunction(Writer: TReportWriter; constref PciFunction: TAbiPciFunction);

function PciAddressText(constref PciFunction: TAbiPciFunction): string;
function PciVendorId(constref PciFunction: TAbiPciFunction): Word;
function PciDeviceId(constref PciFunction: TAbiPciFunction): Word;
function PciIsDisplay(constref PciFunction: TAbiPciFunction): Boolean;

implementation

uses
  Sys.HardwareData,
  Util.Messages,
  HardwareReport.Names,
  HardwareReport.PciCapabilities;

const
  FirmwareDirectory = '/lib/firmware/';

function ConfigurationOf(constref PciFunction: TAbiPciFunction): TBytes;
begin
  Result := BytesOf(@PciFunction.Configuration[0], PciFunction.ConfigurationBytes);
end;

function PciAddressText(constref PciFunction: TAbiPciFunction): string;
begin
  Result := Format('%s:%s:%s.%d', [Hex(PciFunction.Segment, 4), Hex(PciFunction.Bus, 2), Hex(PciFunction.Device, 2),
    PciFunction.FunctionNumber]);
end;

function PciVendorId(constref PciFunction: TAbiPciFunction): Word;
begin
  Result := PciFunction.Configuration[0] or (Word(PciFunction.Configuration[1]) shl 8);
end;

function PciDeviceId(constref PciFunction: TAbiPciFunction): Word;
begin
  Result := PciFunction.Configuration[2] or (Word(PciFunction.Configuration[3]) shl 8);
end;

function PciIsDisplay(constref PciFunction: TAbiPciFunction): Boolean;
begin
  Result := PciFunction.Configuration[$0B] = $03;
end;

function ReadPciFunctions(Writer: TReportWriter): TPciFunctionList;
var
  Index: Integer;
  Error: LongInt;
begin
  Result := nil;
  Index := 0;
  repeat
    SetLength(Result, Index + 1);
    Error := ReadHardwareRecord(HardwareDataPciFunction, Index, Result[Index], SizeOf(TAbiPciFunction));
    if Error <> ErrorNone then
    begin
      SetLength(Result, Index);
      if Error <> ErrorNotFound then
        Writer.NoteProblem('PCI functions: ' + ErrorText(Error) + ' (hwreport must run as root)');
      Exit;
    end;
    Inc(Index);
  until False;
end;

procedure DescribeCommand(Writer: TReportWriter; const Configuration: TBytes);
var
  Command: Word;
  Parts: string;
begin
  Command := ReadWord(Configuration, $04);
  Parts := '';
  if (Command and 1) <> 0 then
    Parts := Parts + ' I/O';
  if (Command and 2) <> 0 then
    Parts := Parts + ' memory';
  if (Command and 4) <> 0 then
    Parts := Parts + ' bus-master';
  if (Command and $400) <> 0 then
    Parts := Parts + ' INTx-disabled';
  if Parts = '' then
    Parts := ' (nothing enabled)';
  Writer.Field('Command', Hex(Command, 4) + 'h:' + Parts);
  Writer.Field('Status', Hex(ReadWord(Configuration, $06), 4) + 'h');
  if ReadByte(Configuration, $3D) <> 0 then
    Writer.Field('Interrupt', Format('pin INT%s, line %d', [Chr(Ord('A') + ReadByte(Configuration, $3D) - 1),
      ReadByte(Configuration, $3C)]))
  else
    Writer.Field('Interrupt', 'no INTx pin');
end;

procedure DescribeBars(Writer: TReportWriter; constref PciFunction: TAbiPciFunction; const Configuration: TBytes;
  BarCount: Integer);
var
  BarIndex: Integer;
  Low: LongWord;
  Address: QWord;
  Kind: string;
  Is64Bit: Boolean;
begin
  BarIndex := 0;
  while BarIndex < BarCount do
  begin
    Low := ReadLong(Configuration, $10 + BarIndex * 4);
    Is64Bit := False;
    if (Low and 1) <> 0 then
    begin
      Address := Low and $FFFFFFFC;
      Kind := 'I/O';
    end
    else
    begin
      Is64Bit := ((Low shr 1) and 3) = 2;
      Address := Low and $FFFFFFF0;
      if Is64Bit then
        Address := Address or (QWord(ReadLong(Configuration, $14 + BarIndex * 4)) shl 32);
      Kind := 'memory ' + BoolToStr(Is64Bit, '64-bit', '32-bit') + BoolToStr((Low and 8) <> 0, ', prefetchable', '');
    end;
    if (Low <> 0) or (PciFunction.BarSizes[BarIndex] <> 0) then
      Writer.Field('BAR ' + IntToStr(BarIndex), Format('%sh, size %s, %s', [Hex(Address, 1),
        SizeText(PciFunction.BarSizes[BarIndex]), Kind]));
    if Is64Bit then
      Inc(BarIndex);
    Inc(BarIndex);
  end;
end;

procedure DescribeRom(Writer: TReportWriter; constref PciFunction: TAbiPciFunction; const Configuration: TBytes;
  RomOffset: Integer);
var
  Rom: LongWord;
  State: string;
begin
  Rom := ReadLong(Configuration, RomOffset);
  if PciFunction.ExpansionRomSize = 0 then
    Exit;
  { An unassigned ROM BAR reads 0, or the size mask firmware wrote to
    measure it. }
  if ((Rom and $FFFFF800) = 0) or
     ((Rom and $FFFFF800) = (LongWord(not (PciFunction.ExpansionRomSize - 1)) and $FFFFF800)) then
    State := 'no address given'
  else if (Rom and 1) <> 0 then
    State := 'decoding on'
  else
    State := 'decoding off';
  Writer.Field('Expansion ROM', Format('%sh, size %s, %s', [Hex(Rom and $FFFFF800, 1),
    SizeText(PciFunction.ExpansionRomSize), State]));
end;

procedure DescribeBridge(Writer: TReportWriter; const Configuration: TBytes);
var
  MemoryBase: QWord;
  MemoryLimit: QWord;
  PrefetchBase: QWord;
  PrefetchLimit: QWord;
begin
  Writer.Field('Buses', Format('primary %s, secondary %s, subordinate %s', [Hex(ReadByte(Configuration, $18), 2),
    Hex(ReadByte(Configuration, $19), 2), Hex(ReadByte(Configuration, $1A), 2)]));
  MemoryBase := QWord(ReadWord(Configuration, $20) and $FFF0) shl 16;
  MemoryLimit := (QWord(ReadWord(Configuration, $22) and $FFF0) shl 16) or $FFFFF;
  if MemoryLimit > MemoryBase then
    Writer.Field('Memory window', Format('%sh-%sh (%s)', [Hex(MemoryBase, 8), Hex(MemoryLimit, 8),
      SizeText(MemoryLimit - MemoryBase + 1)]));
  PrefetchBase := (QWord(ReadWord(Configuration, $24) and $FFF0) shl 16) or (QWord(ReadLong(Configuration, $28)) shl 32);
  PrefetchLimit := (QWord(ReadWord(Configuration, $26) and $FFF0) shl 16) or $FFFFF or
    (QWord(ReadLong(Configuration, $2C)) shl 32);
  if PrefetchLimit > PrefetchBase then
    Writer.Field('Prefetch window', Format('%sh-%sh (%s)', [Hex(PrefetchBase, 1), Hex(PrefetchLimit, 1),
      SizeText(PrefetchLimit - PrefetchBase + 1)]));
end;

{ For a graphics chip the native drivers are written for: its family
  and the firmware files present for it. }
procedure DescribeGraphicsChip(Writer: TReportWriter; VendorId, DeviceId: Word);
var
  Chip: TGraphicsChip;
  Pattern: string;
  Search: TSearchRec;
  Found: Integer;
begin
  Chip := IdentifyGraphicsChip(VendorId, DeviceId);
  if not Chip.Known then
    Exit;
  Writer.Field('Graphics chip', Chip.Family + ' (by its device ID)');
  Writer.Field('Native driver', Chip.Driver);
  for Pattern in Chip.FirmwarePatterns do
  begin
    Found := 0;
    if FindFirst(FirmwareDirectory + Pattern, faAnyFile, Search) = 0 then
    begin
      repeat
        Inc(Found);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    Writer.Field('Firmware', Format('%s%s: %d file(s)', [FirmwareDirectory, Pattern, Found]));
  end;
end;

procedure DescribePciFunction(Writer: TReportWriter; constref PciFunction: TAbiPciFunction);
var
  Configuration: TBytes;
  HeaderType: Byte;
  ClassCode: Byte;
  Subclass: Byte;
  Interface_: Byte;
  Title: string;
begin
  Configuration := ConfigurationOf(PciFunction);
  HeaderType := ReadByte(Configuration, $0E) and $7F;
  ClassCode := ReadByte(Configuration, $0B);
  Subclass := ReadByte(Configuration, $0A);
  Interface_ := ReadByte(Configuration, $09);
  Title := Format('%s  %s:%s  %s', [PciAddressText(PciFunction), Hex(PciVendorId(PciFunction), 4),
    Hex(PciDeviceId(PciFunction), 4), PciClassName(ClassCode, Subclass, Interface_)]);
  Writer.Line('');
  Writer.Line(Title);
  Writer.Field('Vendor', Hex(PciVendorId(PciFunction), 4) + 'h ' + VendorName(PciVendorId(PciFunction)));
  Writer.Field('Device', Hex(PciDeviceId(PciFunction), 4) + 'h');
  Writer.Field('Revision', Hex(ReadByte(Configuration, $08), 2) + 'h');
  Writer.Field('Class', Format('%s.%s.%sh', [Hex(ClassCode, 2), Hex(Subclass, 2), Hex(Interface_, 2)]));
  Writer.Field('Header type', Format('%d%s', [HeaderType,
    BoolToStr((ReadByte(Configuration, $0E) and $80) <> 0, ' (multi-function)', '')]));
  DescribeCommand(Writer, Configuration);
  case HeaderType of
    0:
      begin
        Writer.Field('Subsystem', Hex(ReadWord(Configuration, $2C), 4) + ':' + Hex(ReadWord(Configuration, $2E), 4) +
          ' ' + VendorName(ReadWord(Configuration, $2C)));
        DescribeBars(Writer, PciFunction, Configuration, 6);
        DescribeRom(Writer, PciFunction, Configuration, $30);
      end;
    1:
      begin
        DescribeBars(Writer, PciFunction, Configuration, 2);
        DescribeBridge(Writer, Configuration);
        DescribeRom(Writer, PciFunction, Configuration, $38);
      end;
  end;
  if ClassCode = $03 then
    DescribeGraphicsChip(Writer, PciVendorId(PciFunction), PciDeviceId(PciFunction));
  DescribePciCapabilities(Writer, Configuration, PciFunction.ConfigurationBytes);
  Writer.Line(Format('  Configuration space (%d bytes):', [PciFunction.ConfigurationBytes]));
  Writer.HexDump(Configuration);
end;

procedure DescribePciFunctions(Writer: TReportWriter; const Functions: TPciFunctionList);
var
  Index: Integer;
begin
  Writer.Section(Format('PCI functions (%d)', [Length(Functions)]));
  { A list first, the details after. }
  for Index := 0 to High(Functions) do
    Writer.Line(Format('  %s  %s:%s  rev %s  %s', [PciAddressText(Functions[Index]),
      Hex(PciVendorId(Functions[Index]), 4), Hex(PciDeviceId(Functions[Index]), 4),
      Hex(Functions[Index].Configuration[8], 2), PciClassName(Functions[Index].Configuration[$0B],
      Functions[Index].Configuration[$0A], Functions[Index].Configuration[9])]));
  for Index := 0 to High(Functions) do
    DescribePciFunction(Writer, Functions[Index]);
end;

end.
