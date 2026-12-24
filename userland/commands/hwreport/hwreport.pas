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

  hwreport [-o DIRECTORY] [--no-rom] [--no-amdgpu] [--time-limit=SECONDS]
           [--power-off]

  Writes a folder (on the boot volume,
  FreePascalOS/reports/report-DATE-TIME-MACHINE, so it comes back on the
  USB stick the machine started from, beside other machines' reports)
  with report.txt and the files it names. report.txt starts with the
  driver coverage summary (every device and interface with its ids and
  whether a driver took it; then the devices without a driver and the
  ones whose driver failed) and the index of the folder's files, then:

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
    - the platform (ACPI) devices with their resources;
    - every USB device's descriptors as lsusb -v shows them
      (usb/*.txt) and as sent (usb/*.bin), and the hub tree;
    - every HD Audio codec dumped as Linux's codec proc file
      (hdaudio/*.txt, the raw answers in hdaudio/*.bin);
    - the HID report descriptors of USB and I2C HID devices (hid/),
      decoded, with what each device is (touchpad, keyboard...);
    - NVMe, SATA and SD identify data (storage/), the firmware files
      the drivers asked for, Wi-Fi and Bluetooth chips, Thunderbolt and
      USB4, the TPM, batteries and the embedded controller, sensors;
    - every PCI function: IDs, class, subsystem, revision, BARs (size,
      64-bit, prefetchable), capabilities (MSI, MSI-X, PCIe link speed
      and width, power management, resizable BAR) and the configuration
      space;
    - the hardware errors the kernel recorded (machine checks, PCIe
      AER/DPC, the firmware's error sources) and the previous boot's
      (the firmware's boot error region, the error record store);
    - the device tree (devices.txt, devices.json);
    - this boot's kernel log (kernel.log too), and the boot logs of the
      boots before (boot-logs/).

  Everything is only read; reading an expansion ROM switches its
  decoding on for the copy, as Linux does (--no-rom leaves ROMs alone).
  Most of it only root may read: run it as root (su -c hwreport).

  The report keeps to a budget of the volume's free space
  (HardwareReport.Destination): what does not fit is left out, and
  report.txt and the screen say so. --time-limit (300 seconds with
  --power-off, else none) writes what there is when the report takes
  longer, so a device that hangs a query never keeps the machine on.

  --errors writes only the hardware errors, to the terminal.

  --power-off powers the machine off once the report is written: the
  boot menu's "hardware report" choice (mode=report) runs it so.
  The units are in libdevices (userland/lib/devices, HardwareReport.*),
  which the Device Manager's report (devices report) writes with too.
}
program hwreport;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Kernel,
  Util.CommandLine,
  Util.Messages,
  Devices.Model,
  Devices.Source,
  Devices.Contents,
  Devices.Report,
  HardwareReport.Writer,
  HardwareReport.Destination,
  HardwareReport.Run,
  HardwareReport.HardwareErrors;

const
  Usage = 'Usage: hwreport [OPTION]...'#10 +
    'Write what the machine is made of (driver coverage, PCI and USB devices, ACPI tables,'#10 +
    'codec dumps, HID descriptors, video BIOS, EDID, memory map, kernel log) into a folder'#10 +
    'on the boot volume.'#10#10 +
    '  -o, --output=DIRECTORY  put the report''s folder in DIRECTORY instead'#10 +
    '      --no-rom            do not read the graphics devices'' expansion ROMs'#10 +
    '      --no-amdgpu         do not read the AMD GPUs'' discovery tables and registers'#10 +
    '      --errors            only list the hardware errors (this boot''s and the previous one''s)'#10 +
    '      --time-limit=SECONDS  write what there is after SECONDS (300 with --power-off)'#10 +
    '      --power-off         power the machine off once the report is written'#10;

  OptionOutput = 1;
  OptionNoRom = 2;
  OptionPowerOff = 3;
  OptionNoAmdGpu = 4;
  OptionErrors = 5;
  OptionTimeLimit = 6;

  PowerOffDelaySeconds = 20;
  PowerOffTimeLimitSeconds = 300;

type
  { Tells the screen what is being read, keeps the writer for the time
    limit, and puts the device tree's files in the folder as soon as
    the writer is made. }
  TReportRunner = class
  public
    Writer: TReportWriter;
    Tree: TDeviceTree;
    Step: string;
    Done: Boolean;
    procedure Say(const Text: string);
    procedure Started(NewWriter: TReportWriter);
  end;

  { The time limit: when the report is not done by then, what there is
    goes into report.txt and the machine powers off (with --power-off). }
  TTimeLimit = class(TThread)
  private
    FRunner: TReportRunner;
    FSeconds: Integer;
    FPowerOff: Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(Runner: TReportRunner; Seconds: Integer; PowerOff: Boolean);
  end;

var
  OutputBase: string;
  ReadRoms: Boolean;
  ReadAmdGpus: Boolean;
  PowerOffAfter: Boolean;
  ErrorsOnly: Boolean;
  TimeLimitSeconds: Integer;

procedure TReportRunner.Say(const Text: string);
begin
  Step := Text;
  WriteLn(Text);
end;

procedure TReportRunner.Started(NewWriter: TReportWriter);
var
  Lines: TStringList;
  Json: string;
begin
  Writer := NewWriter;
  if Tree = nil then
    Exit;
  try
    Lines := DeviceTreeLines(Tree, nil);
    try
      Writer.SaveText('devices.txt', Lines);
    finally
      Lines.Free;
    end;
    Json := DeviceTreeJson(Tree, True);
    Writer.SaveBinary('devices.json', BytesOf(PChar(Json), Length(Json)));
  except
    on Failure: Exception do
      Writer.NoteProblem('the device tree''s files: ' + Failure.Message);
  end;
end;

constructor TTimeLimit.Create(Runner: TReportRunner; Seconds: Integer; PowerOff: Boolean);
begin
  FRunner := Runner;
  FSeconds := Seconds;
  FPowerOff := PowerOff;
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TTimeLimit.Execute;
var
  Waited: Integer;
  Whole: TStringList;
begin
  Waited := 0;
  while (Waited < FSeconds * 10) and not FRunner.Done and not Terminated do
  begin
    Sleep(100);
    Inc(Waited);
  end;
  if FRunner.Done or Terminated then
    Exit;
  WriteLn('');
  WriteLn(Format('The report took more than %d seconds (it was at: %s); writing what there is.', [FSeconds,
    FRunner.Step]));
  if FRunner.Writer <> nil then
    try
      Whole := FRunner.Writer.WholeText;
      try
        Whole.Insert(0, Format('NOTE: the report was cut short after %d seconds, while: %s', [FSeconds, FRunner.Step]));
        Whole.Insert(1, '');
        Whole.SaveToFile(IncludeTrailingPathDelimiter(FRunner.Writer.Folder) + 'report.txt');
        WriteLn('Report written (cut short): ' + IncludeTrailingPathDelimiter(FRunner.Writer.Folder) + 'report.txt');
      finally
        Whole.Free;
      end;
    except
      on Failure: Exception do
        WriteLn('report.txt could not be written: ' + Failure.Message);
    end;
  KernelSync;
  if FPowerOff then
  begin
    WriteLn(Format('The machine powers off in %d seconds.', [PowerOffDelaySeconds]));
    Sleep(PowerOffDelaySeconds * 1000);
    KernelShutdown(ShutdownPowerOff);
  end;
  Halt(1);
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
  ErrorsOnly := False;
  TimeLimitSeconds := -1;
  CommandLine := TCommandLine.Create([
    CommandOption('o', 'output', True, OptionOutput),
    CommandOption(#0, 'no-rom', False, OptionNoRom),
    CommandOption(#0, 'no-amdgpu', False, OptionNoAmdGpu),
    CommandOption(#0, 'power-off', False, OptionPowerOff),
    CommandOption(#0, 'time-limit', True, OptionTimeLimit),
    CommandOption(#0, 'errors', False, OptionErrors)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionOutput: OutputBase := Value;
      OptionNoRom: ReadRoms := False;
      OptionNoAmdGpu: ReadAmdGpus := False;
      OptionPowerOff: PowerOffAfter := True;
      OptionErrors: ErrorsOnly := True;
      OptionTimeLimit:
        if not TryStrToInt(Value, TimeLimitSeconds) or (TimeLimitSeconds < 0) then
          FailWithUsageHint(Format('not a number of seconds: ''%s''', [Value]));
    end;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint(Format('extra operand ''%s''', [CommandLine.Operands[0]]));
  CommandLine.Free;
  if TimeLimitSeconds < 0 then
    if PowerOffAfter then
      TimeLimitSeconds := PowerOffTimeLimitSeconds
    else
      TimeLimitSeconds := 0;
end;

function ReadDeviceTree(Runner: TReportRunner): TDeviceTree;
var
  Source: TDeviceSource;
begin
  Runner.Say('Reading the device tree...');
  Result := TDeviceTree.Create;
  try
    Source := OpenDeviceSource;
    try
      Source.ReadTree(Result);
    finally
      Source.Free;
    end;
  except
    on Failure: Exception do
    begin
      WriteLn('The device tree could not be read: ' + Failure.Message);
      Result.Problems.Add('the device tree could not be read whole: ' + Failure.Message);
    end;
  end;
end;

procedure TellWhereItWent(Writer: TReportWriter; const ReportPath: string);
var
  FreeBytes: QWord;
begin
  WriteLn('');
  WriteLn('Report written: ' + ReportPath);
  WriteLn(Format('With %d more file(s), %s in all, in %s', [Writer.SavedFiles.Count, SizeText(Writer.TotalBytes),
    Writer.Folder]));
  if Writer.OutOfSpace then
  begin
    WriteLn('WARNING: the volume ran out of room: some files were left out (report.txt lists them).');
    WriteLn('Copy the reports off the stick to make room for the next ones.');
  end;
  if VolumeFreeBytes(Writer.Folder, FreeBytes) then
    WriteLn(Format('Left on the volume for more reports: %s (a report takes about %s)', [SizeText(FreeBytes),
      SizeText(Writer.TotalBytes)]));
end;

procedure WriteReport(const Folder: string; Runner: TReportRunner);
var
  Writer: TReportWriter;
  Options: THardwareReportOptions;
  ReportPath: string;
begin
  Options := DefaultHardwareReportOptions;
  Options.ReadRoms := ReadRoms;
  Options.ReadAmdGpus := ReadAmdGpus;
  Options.Tree := Runner.Tree;
  Options.Progress := @Runner.Say;
  Options.Started := @Runner.Started;
  if not WriteHardwareReport(Folder, Options, Writer, ReportPath) then
  begin
    Runner.Done := True;
    Report('could not write the report in ' + Folder);
    ExitCode := 1;
    Exit;
  end;
  Runner.Done := True;
  try
    TellWhereItWent(Writer, ReportPath);
  finally
    Writer.Free;
  end;
end;

procedure WriteErrors;
var
  Lines: TStringList;
  Index: Integer;
begin
  Lines := TStringList.Create;
  try
    WriteLn('Hardware errors');
    ListHardwareErrors(Lines);
    for Index := 0 to Lines.Count - 1 do
      WriteLn(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

var
  Folder: string;
  Runner: TReportRunner;
  Limit: TTimeLimit;
begin
  ReadArguments;
  if ErrorsOnly then
  begin
    WriteErrors;
    Exit;
  end;
  if not RunningAsRoot then
    Report('not running as root: the PCI devices, ACPI tables and video BIOS will be missing (su -c hwreport)');
  Runner := TReportRunner.Create;
  Limit := nil;
  if TimeLimitSeconds > 0 then
    Limit := TTimeLimit.Create(Runner, TimeLimitSeconds, PowerOffAfter);
  Folder := MakeReportFolder(OutputBase);
  if Folder = '' then
  begin
    Report('could not make a folder for the report');
    ExitCode := 1;
  end
  else
  begin
    WriteLn('Writing the hardware report into ' + Folder);
    Runner.Tree := ReadDeviceTree(Runner);
    try
      WriteReport(Folder, Runner);
    except
      on Failure: Exception do
      begin
        Runner.Done := True;
        Report('the report stopped: ' + Failure.Message);
        ExitCode := 1;
      end;
    end;
  end;
  Runner.Done := True;
  if Limit <> nil then
  begin
    Limit.Terminate;
    Limit.WaitFor;
    Limit.Free;
  end;
  KernelSync;
  if PowerOffAfter then
  begin
    WriteLn(Format('The report is on the disk. The machine powers off in %d seconds.', [PowerOffDelaySeconds]));
    Sleep(PowerOffDelaySeconds * 1000);
    KernelShutdown(ShutdownPowerOff);
  end;
end.
