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
  hwreport - write down what the machine is made of, for a driver
  developer

  hwreport [-o DIRECTORY] [--no-rom] [--no-amdgpu] [--power-off]

  Writes a folder (on the boot volume, FreePascalOS/reports/report-...,
  so it comes back on the USB stick the machine started from) with
  report.txt and the binary files it names:

    - the system, the kernel options, the machine (SMBIOS), the
      processor and the firmware's memory map;
    - the display path: the firmware's framebuffer (GOP mode), the
      displays and their drivers, the EDIDs (edid-*.bin);
    - each graphics device's video BIOS: its expansion ROM where the
      firmware gave it an address (vbios-rom-*.rom), Intel's OpRegion
      and VBT (opregion-*.bin, vbt-*.bin);
    - each AMD GPU's IP discovery binary (amdgpu-discovery-*.bin) and
      the registers the AMD driver reads first (amdgpu-registers-*.txt;
      --no-amdgpu leaves them alone);
    - every ACPI table (acpi/*.dat, with the VFCT's AMD video BIOS as
      vbios-vfct-*.rom and the graphics names the DSDT and SSDTs hold);
    - every PCI function: IDs, class, subsystem, revision, BARs (size,
      64-bit, prefetchable), capabilities (MSI, MSI-X, PCIe link speed
      and width, power management, resizable BAR) and the configuration
      space;
    - this boot's kernel log (kernel.log too), and the boot logs of the
      boots before (boot-logs/).

  Everything is only read; reading an expansion ROM switches its
  decoding on for the copy, as Linux does (--no-rom leaves ROMs alone).
  Most of it only root may read: run it as root (su -c hwreport).

  --power-off powers the machine off once the report is written: the
  boot menu's "hardware report" choice (mode=report) runs it so.
  The units are in userland/commands/hwreport (HardwareReport.*).
}
program hwreport;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Util.CommandLine,
  Util.Messages,
  HardwareReport.Writer,
  HardwareReport.Destination,
  HardwareReport.System,
  HardwareReport.Smbios,
  HardwareReport.Pci,
  HardwareReport.Displays,
  HardwareReport.VideoBios,
  HardwareReport.AmdGpu,
  HardwareReport.Acpi;

const
  Usage = 'Usage: hwreport [OPTION]...'#10 +
    'Write what the machine is made of (PCI devices, ACPI tables, video BIOS, EDID,'#10 +
    'memory map, processor, kernel log) into a folder on the boot volume.'#10#10 +
    '  -o, --output=DIRECTORY  put the report''s folder in DIRECTORY instead'#10 +
    '      --no-rom            do not read the graphics devices'' expansion ROMs'#10 +
    '      --no-amdgpu         do not read the AMD GPUs'' discovery tables and registers'#10 +
    '      --power-off         power the machine off once the report is written'#10;

  OptionOutput = 1;
  OptionNoRom = 2;
  OptionPowerOff = 3;
  OptionNoAmdGpu = 4;

  PreviousBootLogs = 5;
  PowerOffDelaySeconds = 20;

var
  OutputBase: string;
  ReadRoms: Boolean;
  ReadAmdGpus: Boolean;
  PowerOffAfter: Boolean;

procedure Say(const Text: string);
begin
  WriteLn(Text);
end;

function RunningAsRoot: Boolean;
var
  Credentials: TAbiCredentials;
begin
  Result := (KernelGetCredentials(Credentials) >= 0) and (Credentials.EffectiveUserId = 0);
end;

procedure ReadArguments;
var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
begin
  OutputBase := '';
  ReadRoms := True;
  ReadAmdGpus := True;
  PowerOffAfter := False;
  CommandLine := TCommandLine.Create([
    CommandOption('o', 'output', True, OptionOutput),
    CommandOption(#0, 'no-rom', False, OptionNoRom),
    CommandOption(#0, 'no-amdgpu', False, OptionNoAmdGpu),
    CommandOption(#0, 'power-off', False, OptionPowerOff)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionOutput: OutputBase := Value;
      OptionNoRom: ReadRoms := False;
      OptionNoAmdGpu: ReadAmdGpus := False;
      OptionPowerOff: PowerOffAfter := True;
    end;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint(Format('extra operand ''%s''', [CommandLine.Operands[0]]));
  CommandLine.Free;
end;

procedure WriteReport(const Folder: string);
var
  Writer: TReportWriter;
  Functions: TPciFunctionList;
  KernelOptions: string;
  ReportPath: string;
  Copied: Integer;
begin
  Writer := TReportWriter.Create(Folder);
  try
    KernelOptions := ReadKernelOptions;
    Say('Reading the system, the processor and the memory map...');
    DescribeSystem(Writer, KernelOptions);
    if not RunningAsRoot then
      Writer.Line('  NOTE: not run as root: the PCI devices, ACPI and SMBIOS tables and video BIOS are missing.');
    DescribeSmbios(Writer);
    DescribeProcessor(Writer);
    DescribeMemoryMap(Writer);
    Say('Reading the PCI devices...');
    Functions := ReadPciFunctions(Writer);
    Say('Reading the display path and the video BIOS...');
    DescribeDisplayPath(Writer, Functions, KernelOptions);
    DescribeVideoBios(Writer, Functions, ReadRoms);
    DescribeAmdGpus(Writer, Functions, ReadAmdGpus);
    Say('Reading the ACPI tables...');
    DescribeAcpiTables(Writer);
    DescribePciFunctions(Writer, Functions);
    Copied := CopyBootLogs(Folder, PreviousBootLogs);
    Writer.Section('Boot logs');
    Writer.Line(Format('  %d earlier boot log(s) from /var/log copied into boot-logs/', [Copied]));
    DescribeKernelLog(Writer);
    if not Writer.Finish(ReportPath) then
      Fail(1, 'could not write ' + ReportPath);
    KernelSync;
    Say('');
    Say('Report written: ' + ReportPath);
    Say(Format('With %d more file(s) in %s', [Writer.SavedFiles.Count, Folder]));
  finally
    Writer.Free;
  end;
end;

var
  Folder: string;
begin
  ReadArguments;
  if not RunningAsRoot then
    Report('not running as root: the PCI devices, ACPI tables and video BIOS will be missing (su -c hwreport)');
  Folder := MakeReportFolder(OutputBase);
  if Folder = '' then
    Fail(1, 'could not make a folder for the report');
  WriteReport(Folder);
  if PowerOffAfter then
  begin
    Say(Format('The report is on the disk. The machine powers off in %d seconds.', [PowerOffDelaySeconds]));
    Sleep(PowerOffDelaySeconds * 1000);
    KernelShutdown(ShutdownPowerOff);
  end;
end.
