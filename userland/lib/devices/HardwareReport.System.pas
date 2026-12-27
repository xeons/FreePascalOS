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
  The report's first sections: when and on what it was made (the
  system's release, the kernel options, the machine's model), the
  processor, the firmware's memory map, and at the end the kernel log
  of this boot, line by line with each line's uptime.
}
unit HardwareReport.System;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  HardwareReport.Writer;

function ReadKernelOptions: string;

procedure DescribeSystem(Writer: TReportWriter; const KernelOptions: string);
procedure DescribeProcessor(Writer: TReportWriter);
procedure DescribeMemoryMap(Writer: TReportWriter);
procedure DescribeKernelLog(Writer: TReportWriter);
{ This boot's kernel log, a line each ("[    1.234567] [usb] ..."), with
  a note where lines are no longer kept. }
function ReadKernelLogLines: TStringList;

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  Sys.Information,
  Sys.Processor,
  Util.Messages;

const
  KernelOptionsCapacity = 1024;
  PageBytes = 4096;

function ReadKernelOptions: string;
var
  Buffer: array[0..KernelOptionsCapacity - 1] of Char;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  if SystemCall(CallGetKernelOptions, QWord(@Buffer[0]), KernelOptionsCapacity, 0, 0, 0, 0) < 0 then
    Exit('');
  Buffer[KernelOptionsCapacity - 1] := #0;
  Result := string(PChar(@Buffer[0]));
end;

procedure DescribeSystem(Writer: TReportWriter; const KernelOptions: string);
var
  Information: TSystemInformation;
begin
  Writer.Section('FreePascalOS hardware report');
  Writer.Field('Made', FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + ' (the machine''s clock)');
  if GetSystemInformation(Information) = ErrorNone then
  begin
    Writer.Field('System', Format('%s %s (%s), %s', [PChar(@Information.SystemName[0]), PChar(@Information.Release[0]),
      PChar(@Information.Version[0]), PChar(@Information.Machine[0])]));
    Writer.Field('Memory', Format('%s total, %s free', [SizeText(Information.TotalMemory),
      SizeText(Information.FreeMemory)]));
    Writer.Field('Processors', IntToStr(Information.ProcessorCount));
    Writer.Field('Uptime', Format('%d s', [Information.UptimeMilliseconds div 1000]));
  end;
  if MachineModel <> '' then
    Writer.Field('Machine model', MachineModel);
  Writer.Field('Kernel options', KernelOptions);
end;

procedure DescribeProcessor(Writer: TReportWriter);
var
  Description: TAbiProcessorDescription;
  Signature: QWord;
  Family: QWord;
  Model: QWord;
begin
  Writer.Section('Processor');
  Writer.Field('Vendor', ProcessorVendor);
  Writer.Field('Model', ProcessorModel);
  FillChar(Description, SizeOf(Description), 0);
  if SystemCall(CallGetProcessorDescription, QWord(@Description), 0, 0, 0, 0, 0) < 0 then
    Exit;
  Signature := Description.Identification;
  {$ifdef CPUX86_64}
  { CPUID leaf 1: the family and model, extended where they overflow. }
  Family := (Signature shr 8) and $F;
  Model := (Signature shr 4) and $F;
  if Family = $F then
    Family := Family + ((Signature shr 20) and $FF);
  if (Family = 6) or (Family >= $F) then
    Model := Model + (((Signature shr 16) and $F) shl 4);
  Writer.Field('CPUID signature', Format('%sh: family %sh, model %sh, stepping %d', [Hex(Signature, 8), Hex(Family, 2),
    Hex(Model, 2), Signature and $F]));
  {$else}
  Family := 0;
  Model := 0;
  Writer.Field('MIDR_EL1', Format('%sh: implementer %sh, part %sh, variant %d, revision %d', [Hex(Signature, 8),
    Hex((Signature shr 24) and $FF, 2), Hex((Signature shr 4) and $FFF, 3), (Signature shr 20) and $F, Signature and $F]));
  {$endif}
end;

function MemoryKindText(Kind: LongWord): string;
begin
  case Kind of
    1: Result := 'usable';
    2: Result := 'reserved';
    3: Result := 'ACPI reclaimable';
    4: Result := 'ACPI non-volatile';
    5: Result := 'firmware runtime';
    6: Result := 'kernel image';
    7: Result := 'boot data';
    8: Result := 'boot page tables';
    9: Result := 'unusable';
    10: Result := 'RAM disk';
  else
    Result := 'kind ' + IntToStr(Kind);
  end;
end;

procedure DescribeMemoryMap(Writer: TReportWriter);
var
  Region: TAbiMemoryRegion;
  Index: Integer;
  Usable: QWord;
begin
  Writer.Section('Memory map (from the firmware, as the loader handed it over)');
  Index := 0;
  Usable := 0;
  while ReadHardwareRecord(HardwareDataMemoryRegion, Index, Region, SizeOf(Region)) = ErrorNone do
  begin
    Writer.Line(Format('  %s-%s  %10s  %s', [Hex(Region.PhysicalStart, 12),
      Hex(Region.PhysicalStart + Region.PageCount * PageBytes - 1, 12), SizeText(Region.PageCount * PageBytes),
      MemoryKindText(Region.Kind)]));
    if Region.Kind in [1, 6, 7, 8, 10] then
      Inc(Usable, Region.PageCount * PageBytes);
    Inc(Index);
  end;
  Writer.Field('RAM the system may use', IntToStr(Usable shr 20) + ' MiB');
end;

function ReadKernelLogLines: TStringList;
var
  Line: TAbiKernelLogLine;
  Sequence: QWord;
  Text: string;
  Pending: string;
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  Sequence := 1;
  Pending := '';
  while ReadHardwareRecord(HardwareDataKernelLogLine, Sequence, Line, SizeOf(Line)) = ErrorNone do
  begin
    if Line.Sequence > Sequence then
    begin
      if Pending <> '' then
        Lines.Add(Pending);
      Pending := '';
      Lines.Add(Format('[ lines %d to %d are no longer kept ]', [Sequence, Line.Sequence - 1]));
    end;
    SetString(Text, PChar(@Line.Text[0]), Line.Length);
    if Line.Continued <> 0 then
      Pending := Pending + Text
    else
    begin
      if Pending <> '' then
        Lines.Add(Pending);
      Pending := Format('[%5d.%.6d] ', [Line.UptimeNanoseconds div 1000000000,
        (Line.UptimeNanoseconds mod 1000000000) div 1000]) + Text;
    end;
    Sequence := Line.Sequence + 1;
  end;
  if Pending <> '' then
    Lines.Add(Pending);
  Result := Lines;
end;

procedure DescribeKernelLog(Writer: TReportWriter);
var
  Text: string;
  Lines: TStringList;
  Whole: string;
begin
  Writer.Section('Kernel log of this boot (also saved as kernel.log)');
  Lines := ReadKernelLogLines;
  try
    for Text in Lines do
      Writer.Line(Text);
    Whole := Lines.Text;
    Writer.SaveBinary('kernel.log', BytesOf(PChar(Whole), Length(Whole)));
  finally
    Lines.Free;
  end;
end;

end.
