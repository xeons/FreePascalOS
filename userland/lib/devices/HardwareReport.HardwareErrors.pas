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
  The report's "Hardware errors" section: how the kernel watches for
  them (machine check banks and their interrupts, PCIe error reporting
  ports, the firmware's error tables and sources) and every record it
  kept, the previous boot's (boot error region, error record store)
  among them (Devices.HardwareErrors).
}
unit HardwareReport.HardwareErrors;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  HardwareReport.Writer;

procedure DescribeHardwareErrors(Writer: TReportWriter);
{ The same lines, for hwreport --errors. }
procedure ListHardwareErrors(Lines: TStrings);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.HardwareErrors;

function VendorText(Vendor: LongWord): string;
begin
  case Vendor of
    MachineCheckVendorIntel: Result := 'Intel';
    MachineCheckVendorAmd: Result := 'AMD';
    MachineCheckVendorArm: Result := 'ARM';
  else
    Result := 'none';
  end;
end;

procedure ListHardwareErrors(Lines: TStrings);
var
  Summary: TAbiHardwareErrorSummary;
  Records: THardwareErrorRecords;
  Index: Integer;
  Source: Integer;
  Counts: string;
begin
  if not ReadHardwareErrorSummary(Summary) then
  begin
    Lines.Add('  /dev/hardwareerrors could not be read');
    Exit;
  end;
  if Summary.MachineCheckVendor <> MachineCheckVendorNone then
  begin
    Lines.Add(Format('  Machine checks:       %s, %d banks, poll every %d s', [VendorText(Summary.MachineCheckVendor),
      Summary.MachineCheckBanks, Summary.MachineCheckPollMilliseconds div 1000]));
    Lines.Add('                        ' + MachineCheckFeaturesText(Summary.MachineCheckFeatures));
  end
  else
    Lines.Add('  Machine checks:       not available');
  Lines.Add(Format('  PCIe error reporting: %d ports (AER), %d with containment (DPC)',
    [Summary.ErrorReportingPorts, Summary.ContainmentPorts]));
  Lines.Add(Format('  Firmware:             %s; %d generic error sources, %d connected',
    [FirmwareTablesText(Summary.FirmwareTables), Summary.FirmwareSources, Summary.FirmwareSourcesActive]));
  for Source := 1 to HardwareErrorSourceCount - 1 do
  begin
    Counts := SeverityCountsText(Summary.Counts[Source]);
    if Counts <> '' then
      Lines.Add(Format('  %-21s %s', [HardwareErrorSourceText(Source) + ':', Counts]));
  end;
  if Summary.PreviousBootCount > 0 then
    Lines.Add(Format('  From the previous boot: %d records', [Summary.PreviousBootCount]));
  if Summary.Lost > 0 then
    Lines.Add(Format('  %d older records no longer kept (the kernel keeps %d)', [Summary.Lost, HardwareErrorRingSize]));
  if Summary.Dropped > 0 then
    Lines.Add(Format('  %d errors lost before they became records', [Summary.Dropped]));
  Records := ReadHardwareErrorRecords(0);
  if Length(Records) = 0 then
  begin
    Lines.Add('  No hardware errors recorded.');
    Exit;
  end;
  Lines.Add('');
  for Index := 0 to High(Records) do
    DescribeHardwareErrorRecord(Records[Index], Lines, '  ');
end;

procedure DescribeHardwareErrors(Writer: TReportWriter);
var
  Lines: TStringList;
  Index: Integer;
begin
  Writer.Section('Hardware errors');
  Lines := TStringList.Create;
  try
    ListHardwareErrors(Lines);
    for Index := 0 to Lines.Count - 1 do
      Writer.Line(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

end.
