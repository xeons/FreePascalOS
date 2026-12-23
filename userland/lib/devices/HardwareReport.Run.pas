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
  The hardware report as hwreport has always written it (report.txt and
  the binary files beside it, in a folder of their own), for hwreport
  and for libdevices' report (Devices.Report), which adds the device
  tree to the same folder.
}
unit HardwareReport.Run;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer;

type
  { Told what the report is reading now ("Reading the PCI devices..."). }
  TReportProgress = procedure(const Text: string) of object;

  THardwareReportOptions = record
    ReadRoms: Boolean;
    ReadAmdGpus: Boolean;
    Progress: TReportProgress;
  end;

function DefaultHardwareReportOptions: THardwareReportOptions;
{ Whether the caller is root (most of the report needs it). }
function RunningAsRoot: Boolean;
{ Writes the report into Folder (made already); the writer, finished
  (report.txt written), for the caller to add to and free. ReportPath:
  report.txt's path. False with the writer freed if report.txt could
  not be written. }
function WriteHardwareReport(const Folder: string; const Options: THardwareReportOptions; out Writer: TReportWriter;
  out ReportPath: string): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel,
  HardwareReport.Destination,
  HardwareReport.System,
  HardwareReport.Smbios,
  HardwareReport.Pci,
  HardwareReport.Displays,
  HardwareReport.VideoBios,
  HardwareReport.AmdGpu,
  HardwareReport.Acpi,
  HardwareReport.HardwareErrors;

const
  PreviousBootLogs = 5;

function DefaultHardwareReportOptions: THardwareReportOptions;
begin
  Result.ReadRoms := True;
  Result.ReadAmdGpus := True;
  Result.Progress := nil;
end;

function RunningAsRoot: Boolean;
var
  Credentials: TAbiCredentials;
begin
  Result := (KernelGetCredentials(Credentials) >= 0) and (Credentials.EffectiveUserId = 0);
end;

procedure Tell(const Options: THardwareReportOptions; const Text: string);
begin
  if Assigned(Options.Progress) then
    Options.Progress(Text);
end;

function WriteHardwareReport(const Folder: string; const Options: THardwareReportOptions; out Writer: TReportWriter;
  out ReportPath: string): Boolean;
var
  Functions: TPciFunctionList;
  KernelOptions: string;
  Copied: Integer;
begin
  Writer := TReportWriter.Create(Folder);
  try
    KernelOptions := ReadKernelOptions;
    Tell(Options, 'Reading the system, the processor and the memory map...');
    DescribeSystem(Writer, KernelOptions);
    if not RunningAsRoot then
      Writer.Line('  NOTE: not run as root: the PCI devices, ACPI and SMBIOS tables and video BIOS are missing.');
    DescribeSmbios(Writer);
    DescribeProcessor(Writer);
    DescribeMemoryMap(Writer);
    Tell(Options, 'Reading the PCI devices...');
    Functions := ReadPciFunctions(Writer);
    Tell(Options, 'Reading the display path and the video BIOS...');
    DescribeDisplayPath(Writer, Functions, KernelOptions);
    DescribeVideoBios(Writer, Functions, Options.ReadRoms);
    DescribeAmdGpus(Writer, Functions, Options.ReadAmdGpus);
    Tell(Options, 'Reading the ACPI tables...');
    DescribeAcpiTables(Writer);
    DescribePciFunctions(Writer, Functions);
    DescribeHardwareErrors(Writer);
    Copied := CopyBootLogs(Folder, PreviousBootLogs);
    Writer.Section('Boot logs');
    Writer.Line(Format('  %d earlier boot log(s) from /var/log copied into boot-logs/', [Copied]));
    DescribeKernelLog(Writer);
    Result := Writer.Finish(ReportPath);
  except
    Writer.Free;
    raise;
  end;
  if not Result then
    FreeAndNil(Writer)
  else
    KernelSync;
end;

end.
