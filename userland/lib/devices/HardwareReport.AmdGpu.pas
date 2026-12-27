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
  AMD GPUs, for the AMD driver's developer (docs/architecture/amd-graphics.md, "Trying the
  AMD driver on the real cards"): each AMD graphics function's IP
  discovery binary (amdgpu-discovery-BUS-DEV.FN.bin: the chip's blocks,
  their versions and register bases, which the kernel reads out of VRAM
  through the register window) and the registers the driver's first
  stage reads (amdgpu-registers-BUS-DEV.FN.txt, also in the report).
  --no-amdgpu leaves the GPUs' registers alone.
}
unit HardwareReport.AmdGpu;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer,
  HardwareReport.Pci;

procedure DescribeAmdGpus(Writer: TReportWriter; const Functions: TPciFunctionList; ReadRegisters: Boolean);

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  Util.Messages;

const
  AmdVendorId = $1002;

function FileSuffix(constref PciFunction: TAbiPciFunction): string;
begin
  Result := Format('%s-%s.%d', [Hex(PciFunction.Bus, 2), Hex(PciFunction.Device, 2), PciFunction.FunctionNumber]);
end;

procedure DescribeOne(Writer: TReportWriter; Index: Integer; constref PciFunction: TAbiPciFunction);
var
  Bytes: TBytes;
  Text: string;
  Error: LongInt;
  Lines: TStringArray;
  LineText: string;
begin
  Writer.Line(Format('  %s  %s:%s', [PciAddressText(PciFunction), Hex(PciVendorId(PciFunction), 4),
    Hex(PciDeviceId(PciFunction), 4)]));
  Error := ReadHardwareBytes(HardwareDataAmdGpuDiscovery, Index, Bytes);
  if Error = ErrorNone then
    Writer.Line(Format('    IP discovery: %d bytes -> %s', [Length(Bytes),
      Writer.SaveBinary('amdgpu-discovery-' + FileSuffix(PciFunction) + '.bin', Bytes)]))
  else if Error = ErrorNotFound then
    Writer.Line('    IP discovery: not readable (see the registers below)')
  else
    Writer.NoteProblem(PciAddressText(PciFunction) + ' IP discovery: ' + ErrorText(Error));
  Error := ReadHardwareBytes(HardwareDataAmdGpuRegisters, Index, Bytes);
  if Error <> ErrorNone then
  begin
    if Error <> ErrorNotFound then
      Writer.NoteProblem(PciAddressText(PciFunction) + ' registers: ' + ErrorText(Error));
    Writer.Line('    registers: not readable (the register BAR has no address, or memory decoding is off)');
    Exit;
  end;
  Writer.Line(Format('    registers -> %s', [Writer.SaveBinary('amdgpu-registers-' + FileSuffix(PciFunction) + '.txt',
    Bytes)]));
  SetString(Text, PChar(@Bytes[0]), Length(Bytes));
  Lines := Text.Split([#10]);
  for LineText in Lines do
    if LineText <> '' then
      Writer.Line('      ' + LineText);
end;

procedure DescribeAmdGpus(Writer: TReportWriter; const Functions: TPciFunctionList; ReadRegisters: Boolean);
var
  Index: Integer;
  Any: Boolean;
begin
  Any := False;
  for Index := 0 to High(Functions) do
  begin
    if not PciIsDisplay(Functions[Index]) or (PciVendorId(Functions[Index]) <> AmdVendorId) then
      Continue;
    if not Any then
      Writer.Section('AMD GPUs');
    Any := True;
    if ReadRegisters then
      DescribeOne(Writer, Index, Functions[Index])
    else
      Writer.Line(Format('  %s  not read (--no-amdgpu)', [PciAddressText(Functions[Index])]));
  end;
end;

end.
