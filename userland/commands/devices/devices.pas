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
  devices - the machine's devices: what there is, how it is connected,
  which driver took it, and what it uses

  devices [list]           by type: the class groups and their devices
  devices tree             by connection: the buses and what is on each
  devices resources        by resource: memory, ports, interrupts, buses
  devices by-driver        by driver: each driver and the devices it holds
  devices by-dependency    by dependency: each supplier and what needs it
  devices by-power         by power: active, powered down, kept up, and
                           what holds each up
  devices show DEVICE      one device in full (an identifier from the list,
                           such as pci/0000:00:1f.3 or usb/1-3.2, the device
                           manager's number, or 8086:2725 if one device has
                           it), with why its driver and its links
  devices show DEVICE --tab power|performance  one tab of it: its power
                           (holds, wake, the standby constraint) or its
                           counters (rates over a second)
  devices power DEVICE [idle on|off] [wake on|off]  its power; idle on
                           allows idle power-down, off keeps it up; wake
                           lets it wake the machine from sleep or not;
                           kept for the next boots (root)
  devices disable DEVICE   leave it without a driver, now and at every
                           boot; enable DEVICE gives it one again (root)
  devices bind DEVICE DRIVER --always  this driver for it at every boot
                           (an override); bind DEVICE --always goes back
                           to the matcher's choice
  devices allow|block DEVICE  an external (USB4) device's PCIe tunnel
                           allowed when it is connected, or not (root)
  devices drivers disable|enable NAME  a driver disabled or enabled, now
                           and at every boot (driver.disable=) (root)
  devices undo [N]         undo the newest action that can be undone, or
                           action N: an action of its own (root)
  devices actions          the actions kept (/var/lib/drivers/actions.txt)
                           with who made them and their undo
                           The kept actions that could cost control of
                           the machine (the keyboard the console reads,
                           the display in use, this SSH session's
                           network) wait for Enter within 15 s and are
                           undone without it; --keep keeps them at once
  devices top              every device's interrupts and requests per
                           second over -t SECONDS (default 2), busiest first
  devices problems         only what is not working, with the reasons
  devices why DEVICE       why this driver; the candidates that lost; or
                           what it waits for
  devices info             the device manager's generation and counts, and
                           safe mode, last known good, drivers disabled
  devices timeline [DEVICE] the device manager's events, newest first:
                           this boot's, or with --boot=N|previous|all the
                           earlier boots' the driver service kept; --kind=
                           (hotplug, binding, waits, power, failures,
                           firmware, drivers, configuration, classes,
                           other), --severity= (info, notice, warning,
                           error: that and worse) and --since=TIME (this
                           boot, after TIME since start) filter
  devices boots            the boots the driver service kept
                           (/var/lib/drivers/boots, the last 10)
  devices forget DEVICE    leave a device that is not connected now out
                           of the earlier boots (root)
  devices events [DEVICE]  the events as they come, for -t SECONDS
                           (default 10; 0 until ended); "watch" is the same
                           without an end
  devices drivers          the kernel's drivers: rules, devices, disabled
  devices driver NAME      one driver's match rules
  devices rescan           look behind the hot plug ports again (root)
  devices unbind DEVICE    stop its driver and leave it without one (root)
  devices bind DEVICE [DRIVER]  give it a driver again (DRIVER, or the
                           device manager's choice)
  devices rebind DEVICE [DRIVER]  stop its driver and bind DRIVER (or the
                           same) in its place; its disks and network
                           interfaces wait meanwhile
  devices restart DEVICE   stop and start its driver again
  devices eject DEVICE     safely remove a USB device or a card behind a
                           hot plug slot: the volumes of its disks
                           unmounted (asked first), the disks' caches
                           written out, its driver stopped with a
                           shutdown, the slot powered off; it says
                           DEVICE-STOPPED/EJECTED until it is plugged in
                           again (root)
  devices cycle DEVICE [N] restart it N times (checking mode's cycling)
  devices check DRIVER cycle=N  cycle every device DRIVER drives
                           Each action shows first what it affects (what
                           stops with it, who uses its disks, volumes and
                           interfaces); --dry-run only shows it, --yes
                           does not ask, --force acts on the system
                           volume's disk too
  devices find TEXT        the devices whose name, identifier, driver or
                           location holds TEXT
  devices report [-o DIR]  the hardware report with the devices, for a bug
  devices diff A B         what changed between two reports or recordings
                           (now for the running system)
  devices record DIR       keep the hardware data as it is now, to read back
                           with --from (a test's fixture, another machine)

  --json prints the tree (or the device) as JSON; --problems keeps only
  the devices without a driver; --all shows hidden ones too; --from
  reads a recording folder or a devices.json instead of the running
  system. Reports replace serial numbers, hardware addresses and user
  names with placeholders unless --include-identifiers is given.

  On the screen --json keeps every identifier: it is this machine's own
  terminal.

  The device manager's part (states, reasons, timeline, events, drivers)
  comes from /dev/devices; the buses it has no nodes for yet come from
  the hardware data, as before.

  Exit status: 0 done, 1 a device or file not found or not written, 2
  wrong usage, 3 refused (rescan or an action as a user, an action the
  impact refuses).
}
program devices;

{$mode objfpc}{$H+}

uses
  Classes,
  SysUtils,
  Util.CommandLine,
  Util.Messages,
  Json.Values,
  Json.Parsing,
  HardwareReport.Destination,
  HardwareReport.Run,
  Devices.Model,
  Devices.Source,
  Devices.HardwareReader,
  Devices.KernelReader,
  Devices.Views,
  Devices.Json,
  Devices.TextOutput,
  Devices.Placeholders,
  Devices.Diff,
  Devices.Report,
  Devices.ManagerReader,
  Devices.ManagerKernel,
  Devices.Contents,
  DevicesCommand.Manager,
  DevicesCommand.Actions,
  DevicesCommand.Health,
  DevicesCommand.Power,
  DevicesCommand.Persistent,
  DevicesCommand.Drivers,
  Devices.Timeline,
  Devices.BootHistory,
  Devices.DeviceSettings,
  Sys.BootStart;

const
  Usage = 'Usage: devices [COMMAND] [OPTION]...'#10 +
    'Show the machine''s devices, how they are connected and which driver took each.'#10#10 +
    'Commands:'#10 +
    '  list                 by type (the default)'#10 +
    '  tree                 by connection'#10 +
    '  resources            by resource (memory, I/O ports, interrupts, bus numbers)'#10 +
    '  by-driver            by driver'#10 +
    '  by-dependency        by dependency: suppliers and what needs them'#10 +
    '  by-power             by power state, with what holds each up'#10 +
    '  show DEVICE          one device in full (--tab power|performance: one tab)'#10 +
    '  power DEVICE [idle on|off] [wake on|off]  its power; allow or forbid idle'#10 +
    '                       power-down, wake from sleep; kept for the next boots (root)'#10 +
    '  disable DEVICE       leave it without a driver, now and at every boot (root)'#10 +
    '  enable DEVICE        give it a driver again (root)'#10 +
    '  bind DEVICE DRIVER --always  this driver at every boot (no DRIVER: the matcher''s)'#10 +
    '  allow|block DEVICE   an external (USB4) device''s PCIe tunnel allowed or not (root)'#10 +
    '  drivers disable|enable NAME  a driver off or on, now and at every boot (root)'#10 +
    '  undo [N]             undo the newest action, or action N (root)'#10 +
    '  actions              the actions kept, with who made them and their undo'#10 +
    '  top                  interrupts and requests per second (-t SECONDS, default 2)'#10 +
    '  problems             only what is not working, with the reasons'#10 +
    '  why DEVICE           why this driver, or what it waits for'#10 +
    '  info                 the device manager''s generation and counts'#10 +
    '  timeline [DEVICE]    the device manager''s events, newest first (--boot=N|previous|all:'#10 +
    '                       earlier boots; --kind, --severity, --since to filter)'#10 +
    '  boots                the boots the driver service kept (the last 10)'#10 +
    '  forget DEVICE        leave a device that is not connected out of the earlier boots'#10 +
    '  events [DEVICE]      the events as they come (-t SECONDS, default 10)'#10 +
    '  watch [DEVICE]       the events as they come, until ended'#10 +
    '  drivers              the kernel''s drivers'#10 +
    '  driver NAME          one driver''s match rules'#10 +
    '  rescan               look behind the hot plug ports again (root)'#10 +
    '  unbind DEVICE        stop its driver, leave it without one (root)'#10 +
    '  bind DEVICE [DRIVER] give it a driver again'#10 +
    '  rebind DEVICE [DRIVER]  stop its driver and bind DRIVER (or the same)'#10 +
    '  restart DEVICE       stop and start its driver again'#10 +
    '  cycle DEVICE [N]     restart it N times (default 10)'#10 +
    '  eject DEVICE         safely remove it: its volumes unmounted, its disks flushed, its'#10 +
    '                       driver stopped, a hot plug slot powered off (root)'#10 +
    '  reset DEVICE         restart its driver around a reset of the device'#10 +
    '                       (--kind=flr, port, bus or none; root)'#10 +
    '  drivers health [DEVICE] [diagnose|dump|recover|clear|dumps REPORTER]'#10 +
    '                       the drivers'' health reporters (dump, recover, clear: root);'#10 +
    '                       dumps: the dumps saved in /var/log/devices'#10 +
    '  drivers boot-set [machine|generic]'#10 +
    '                       the boot volume''s boot set; machine: this machine''s written'#10 +
    '                       now, generic: the generic one again (root)'#10 +
    '  check DRIVER cycle=N cycle every device DRIVER drives'#10 +
    '  find TEXT            the devices that mention TEXT'#10 +
    '  report               write the hardware report with the devices'#10 +
    '  diff A B             compare two reports (devices.json or a report folder),'#10 +
    '                       recordings, or now'#10 +
    '  record DIRECTORY     record the hardware data, to read back with --from'#10#10 +
    'Options:'#10 +
    '      --json                 print JSON'#10 +
    '      --problems             only the devices that need attention'#10 +
    '      --all                  the hidden devices too (and those of earlier boots)'#10 +
    '      --details              show: the decoded raw data too'#10 +
    '      --from=PATH            read a recording or a devices.json instead of the system'#10 +
    '  -t, --seconds=SECONDS      events: how long to watch'#10 +
    '  -o, --output=DIRECTORY     report: put the report''s folder in DIRECTORY'#10 +
    '      --include-identifiers  report, --json: keep serial numbers and addresses'#10 +
    '      --dry-run              actions: only show what the action affects'#10 +
    '  -y, --yes                  actions: do not ask'#10 +
    '      --force                actions: the system volume''s disk too'#10 +
    '      --always               bind: keep it as an override for every boot'#10 +
    '      --keep                 keep a provisional action without waiting for Enter'#10 +
    '      --kind=KIND            reset: flr (the default), port, bus or none'#10 +
    '      --tab=TAB              show: a page of the device''s pane (overview, identifiers,'#10 +
    '                             resources, driver, power, performance, health, history, log,'#10 +
    '                             firmware, dependencies, parity, details; all: every one,'#10 +
    '                             as show --all)'#10 +
    '      --installed            drivers list: every module and driver package, loaded or not'#10 +
    '      --kind=KINDS           timeline: hotplug, binding, waits, power, failures, firmware,'#10 +
    '                             drivers, configuration, classes, other (commas between)'#10 +
    '      --severity=LEVEL       timeline: info, notice, warning or error and worse'#10 +
    '      --since=TIME           timeline: this boot''s events after TIME since start (5m)'#10 +
    '      --boot=N               timeline: boot N, previous, or all kept boots'#10;

  OptionJson = 1;
  OptionProblems = 2;
  OptionAll = 3;
  OptionFrom = 4;
  OptionOutput = 5;
  OptionIdentifiers = 6;
  OptionDetails = 7;
  OptionSeconds = 8;
  OptionDryRun = 9;
  OptionYes = 10;
  OptionForce = 11;
  OptionKind = 12;
  OptionTab = 13;
  OptionSeverity = 14;
  OptionSince = 15;
  OptionBoot = 16;
  OptionAlways = 17;
  OptionKeep = 18;
  OptionInstalled = 19;

type
  PDeviceSource = ^TDeviceSource;

var
  Command: string;
  Operands: TStringList;
  AsJson: Boolean;
  ProblemsOnly: Boolean;
  ShowAll: Boolean;
  WithDetails: Boolean;
  FromPath: string;
  OutputBase: string;
  IncludeIdentifiers: Boolean;
  Seconds: Integer;
  SecondsGiven: Boolean;
  Tab: string;
  ActionOptions: TDeviceActionOptions;
  KindText: string;
  SeverityText: string;
  SinceText: string;
  BootText: string;
  Installed: Boolean;

procedure ReadArguments;
var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Index: Integer;
begin
  Operands := TStringList.Create;
  CommandLine := TCommandLine.Create([
    CommandOption(#0, 'json', False, OptionJson),
    CommandOption(#0, 'problems', False, OptionProblems),
    CommandOption(#0, 'all', False, OptionAll),
    CommandOption(#0, 'details', False, OptionDetails),
    CommandOption(#0, 'from', True, OptionFrom),
    CommandOption('o', 'output', True, OptionOutput),
    CommandOption(#0, 'include-identifiers', False, OptionIdentifiers),
    CommandOption('t', 'seconds', True, OptionSeconds),
    CommandOption(#0, 'dry-run', False, OptionDryRun),
    CommandOption('y', 'yes', False, OptionYes),
    CommandOption(#0, 'force', False, OptionForce),
    CommandOption(#0, 'kind', True, OptionKind),
    CommandOption(#0, 'tab', True, OptionTab),
    CommandOption(#0, 'severity', True, OptionSeverity),
    CommandOption(#0, 'since', True, OptionSince),
    CommandOption(#0, 'boot', True, OptionBoot),
    CommandOption(#0, 'always', False, OptionAlways),
    CommandOption(#0, 'keep', False, OptionKeep),
    CommandOption(#0, 'installed', False, OptionInstalled)], Usage);
  Seconds := 10;
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionJson: AsJson := True;
      OptionInstalled: Installed := True;
      OptionProblems: ProblemsOnly := True;
      OptionAll: ShowAll := True;
      OptionDetails: WithDetails := True;
      OptionFrom: FromPath := Value;
      OptionOutput: OutputBase := Value;
      OptionIdentifiers: IncludeIdentifiers := True;
      OptionSeconds:
        begin
          if not TryStrToInt(Value, Seconds) or (Seconds < 0) then
            FailWithUsageHint(Format('''%s'' is not a number of seconds', [Value]));
          SecondsGiven := True;
        end;
      OptionTab: Tab := LowerCase(Value);
      OptionDryRun: ActionOptions.DryRun := True;
      OptionYes: ActionOptions.Yes := True;
      OptionForce: ActionOptions.Force := True;
      OptionKind:
        begin
          ActionOptions.ResetKind := Value;
          KindText := Value;
        end;
      OptionSeverity: SeverityText := Value;
      OptionSince: SinceText := Value;
      OptionBoot: BootText := Value;
      OptionAlways: ActionOptions.Always := True;
      OptionKeep: ActionOptions.Keep := True;
    end;
  Command := 'list';
  for Index := 0 to CommandLine.OperandCount - 1 do
    if Index = 0 then
      Command := CommandLine.Operands[0]
    else
      Operands.Add(CommandLine.Operands[Index]);
  CommandLine.Free;
end;

{ Reads the tree from Path: a devices.json, a report folder holding
  one, a recording folder, or the running system for '' and 'now'. The
  source stays open in KeptSource when asked for (nil for a JSON file). }
function ReadTreeFrom(const Path: string; Tree: TDeviceTree; KeptSource: PDeviceSource = nil): Boolean;
var
  Source: TDeviceSource;
  JsonPath: string;
  Value: TJsonValue;
begin
  if KeptSource <> nil then
    KeptSource^ := nil;
  if (Path = '') or (Path = 'now') then
    Source := OpenDeviceSource
  else
  begin
    JsonPath := '';
    if FileExists(Path) and not DirectoryExists(Path) then
      JsonPath := Path
    else if FileExists(IncludeTrailingPathDelimiter(Path) + 'devices.json') then
      JsonPath := IncludeTrailingPathDelimiter(Path) + 'devices.json';
    if JsonPath <> '' then
    begin
      try
        Value := LoadJsonFile(JsonPath);
      except
        on E: Exception do
          Fail(1, JsonPath + ': ' + E.Message);
      end;
      try
        Result := TreeFromJson(Value, Tree);
        if not Result then
          Fail(1, JsonPath + ': not a devices.json');
        Tree.SourceName := JsonPath;
      finally
        Value.Free;
      end;
      Exit;
    end;
    if not DirectoryExists(Path) then
      Fail(1, Path + ': no such recording or report');
    Source := OpenRecordedSource(Path);
  end;
  try
    Result := Source.ReadTree(Tree);
    { The running system's tree with the boots the driver service kept:
      remembered devices and the earlier timelines. }
    if Path = '' then
    begin
      AddEarlierBoots(Tree, DefaultBootHistoryFolder, BootStartNanoseconds);
      AddJournalEvents(Tree, DefaultDriverStateFolder, BootStartNanoseconds);
    end;
  finally
    if KeptSource <> nil then
      KeptSource^ := Source
    else
      Source.Free;
  end;
end;

function CurrentFilter: TDeviceFilter;
begin
  Result := NoFilter;
  Result.ProblemsOnly := ProblemsOnly;
  Result.ShowHidden := ShowAll;
end;

{ On the screen of the machine itself identifiers stay; reports (and
  what is meant to leave the machine) get placeholders. }
function JsonOptions: TDeviceJsonOptions;
begin
  Result.IncludeIdentifiers := True;
  Result.IncludeDetails := WithDetails;
end;

procedure PrintLines(Lines: TStrings);
var
  Line: string;
begin
  for Line in Lines do
    WriteLn(Line);
end;

procedure PrintJson(Value: TJsonValue);
begin
  try
    WriteLn(Value.ToPrettyJson);
  finally
    Value.Free;
  end;
end;

{ The tree as JSON, the devices the filter keeps. }
procedure PrintTreeJson(Tree: TDeviceTree; constref Filter: TDeviceFilter);
var
  Top: TJsonObject;
  Devices: TJsonArray;
  Index: Integer;
begin
  Top := TreeToJson(Tree, JsonOptions);
  if Filter.ProblemsOnly or (Filter.Text <> '') then
  begin
    Devices := Top.GetArray('devices');
    for Index := Tree.Count - 1 downto 0 do
      if not NodeMatches(Tree[Index], Filter) then
        Devices.Delete(Index);
  end;
  PrintJson(Top);
end;

procedure ShowView(Tree: TDeviceTree; View: TDeviceView; constref Filter: TDeviceFilter);
var
  Root: TDeviceViewItem;
  Lines: TStringList;
begin
  if AsJson then
  begin
    PrintTreeJson(Tree, Filter);
    Exit;
  end;
  Lines := TStringList.Create;
  Root := BuildView(Tree, View, Filter);
  try
    WriteSummary(Tree, Lines);
    Lines.Add('');
    WriteView(Root, View, Lines);
    if Root.Count = 0 then
      Lines.Add('(no devices match)');
    PrintLines(Lines);
  finally
    Root.Free;
    Lines.Free;
  end;
end;

procedure ShowDevice(Tree: TDeviceTree; const Id: string);
var
  Node: TDeviceNode;
  Lines: TStringList;
  Placeholders: TPlaceholders;
  Options: TDeviceJsonOptions;
begin
  Node := ResolveDevice(Tree, Id);
  if Node = nil then
    Fail(1, Format('no device ''%s'' (devices list shows the identifiers)', [Id]));
  if AsJson then
  begin
    Options := JsonOptions;
    Options.IncludeDetails := True;
    Placeholders := TPlaceholders.Create;
    try
      PrintJson(NodeToJson(Node, Options, Placeholders));
    finally
      Placeholders.Free;
    end;
    Exit;
  end;
  Lines := TStringList.Create;
  try
    WriteNode(Node, Lines, nil, True);
    PrintLines(Lines);
  finally
    Lines.Free;
  end;
end;

procedure WriteReport(Tree: TDeviceTree);
var
  Folder: string;
  Options: TDeviceReportOptions;
  ReportPath: string;
begin
  if not RunningAsRoot then
    Report('not running as root: the PCI configuration spaces, ACPI tables and video BIOS will be missing ' +
      '(su -c "devices report")');
  Folder := MakeReportFolder(OutputBase);
  if Folder = '' then
    Fail(1, 'could not make a folder for the report');
  Options := DefaultDeviceReportOptions;
  Options.IncludeIdentifiers := IncludeIdentifiers;
  if not WriteDeviceReport(Folder, Tree, Options, ReportPath) then
    Fail(1, 'could not write the report in ' + Folder);
  WriteLn('Report written: ' + Folder);
  if not IncludeIdentifiers then
    WriteLn('Serial numbers, hardware addresses and user names are replaced by placeholders ' +
      '(--include-identifiers keeps them).');
end;

procedure RecordNow(const Folder: string);
var
  Reader: THardwareReader;
  Manager: TKernelDeviceManagerReader;
  Count: Integer;
begin
  Reader := TKernelHardwareReader.Create;
  try
    Count := RecordHardwareData(Reader, Folder);
  finally
    Reader.Free;
  end;
  Manager := TKernelDeviceManagerReader.Create(DeviceManagerFile);
  try
    if Manager.Opened then
      Inc(Count, RecordDeviceManager(Manager, Folder));
  finally
    Manager.Free;
  end;
  WriteLn(Format('Recorded %d items in %s', [Count, Folder]));
end;

procedure DiffNow(const First, Second: string);
var
  Before, After: TDeviceTree;
  Lines: TStringList;
begin
  Before := TDeviceTree.Create;
  After := TDeviceTree.Create;
  Lines := TStringList.Create;
  try
    ReadTreeFrom(First, Before);
    ReadTreeFrom(Second, After);
    if DiffTrees(Before, After, Lines) = 0 then
      WriteLn('No differences.')
    else
      PrintLines(Lines);
  finally
    Lines.Free;
    After.Free;
    Before.Free;
  end;
end;

{ The device named by the operand, or a failure. }
function OperandDevice(Tree: TDeviceTree): TDeviceNode;
begin
  Result := ResolveDevice(Tree, Operands[0]);
  if Result = nil then
    Fail(1, Format('no device ''%s'' (devices list shows the identifiers)', [Operands[0]]));
end;

{ The identifier of the device an optional operand names, '' for all. }
function OptionalDeviceId(Tree: TDeviceTree): string;
begin
  if Operands.Count > 1 then
    FailWithUsageHint(Format('extra operand ''%s''', [Operands[1]]));
  if Operands.Count = 0 then
    Exit('');
  Result := OperandDevice(Tree).Id;
end;

procedure NeedOperands(Count: Integer); forward;

procedure NeedOperandsBetween(Least, Most: Integer);
begin
  if Operands.Count < Least then
    FailWithUsageHint(Format('%s needs %d operand(s)', [Command, Least]));
  if Operands.Count > Most then
    FailWithUsageHint(Format('extra operand ''%s''', [Operands[Most]]));
end;

{ unbind, bind, rebind, restart, cycle; check DRIVER cycle=N. }
procedure RunAction(Source: TDeviceSource; Tree: TDeviceTree);
var
  Value: string;
  Cycles: Integer;
begin
  ActionOptions.AsJson := AsJson;
  ActionOptions.Cycles := 0;
  if Source = nil then
    Fail(1, Command + ' acts on the running system');
  if Command = 'check' then
  begin
    NeedOperands(2);
    Value := Operands[1];
    if (Copy(Value, 1, 6) <> 'cycle=') or not TryStrToInt(Copy(Value, 7, MaxInt), Cycles) or (Cycles < 1) then
      FailWithUsageHint(Format('''%s'': check takes cycle=N', [Value]));
    ActionOptions.Cycles := LongWord(Cycles);
    CycleDriverDevices(Source, Tree, Operands[0], ActionOptions);
    Exit;
  end;
  if (Command = 'unbind') or (Command = 'restart') or (Command = 'reset') or (Command = 'eject') then
    NeedOperands(1)
  else
    NeedOperandsBetween(1, 2);
  if Command = 'cycle' then
  begin
    ActionOptions.Cycles := 10;
    if Operands.Count = 2 then
    begin
      if not TryStrToInt(Operands[1], Cycles) or (Cycles < 1) then
        FailWithUsageHint(Format('''%s'' is not a number of cycles', [Operands[1]]));
      ActionOptions.Cycles := LongWord(Cycles);
    end;
  end
  else if Operands.Count = 2 then
    ActionOptions.Driver := Operands[1];
  RunDeviceActionCommand(Source, OperandDevice(Tree), Command, ActionOptions);
end;

procedure NeedOperands(Count: Integer);
begin
  if Operands.Count < Count then
    FailWithUsageHint(Format('%s needs %d operand(s)', [Command, Count]));
  if Operands.Count > Count then
    FailWithUsageHint(Format('extra operand ''%s''', [Operands[Count]]));
end;

{ --kind, --severity, --since and --boot for the timeline. }
function TimelineFilter(Tree: TDeviceTree): TTimelineFilter;
var
  Words: TStringArray;
  Word: string;
  Group: TEventKindGroup;
  Number: Integer;
  Multiplier: QWord;
  Text: string;
begin
  Result := DefaultTimelineFilter;
  Result.NodeId := OptionalDeviceId(Tree);
  if KindText <> '' then
  begin
    Words := KindText.Split([',']);
    for Word in Words do
      if ReadEventKindGroup(Trim(Word), Group) then
        Include(Result.Kinds, Group)
      else
        FailWithUsageHint(Format('''%s'': --kind takes hotplug, binding, waits, power, failures, firmware, ' +
          'drivers, configuration, classes or other (commas between several)', [Word]));
  end;
  if (SeverityText <> '') and not ReadEventSeverity(SeverityText, Result.MinimumSeverity) then
    FailWithUsageHint(Format('''%s'': --severity takes info, notice, warning or error', [SeverityText]));
  if SinceText <> '' then
  begin
    Text := SinceText;
    Multiplier := 1000;
    case LowerCase(Copy(Text, Length(Text), 1)) of
      's': Delete(Text, Length(Text), 1);
      'm':
        begin
          Delete(Text, Length(Text), 1);
          Multiplier := 60000;
        end;
      'h':
        begin
          Delete(Text, Length(Text), 1);
          Multiplier := 3600000;
        end;
    end;
    if not TryStrToInt(Text, Number) or (Number < 0) then
      FailWithUsageHint(Format('''%s'': --since takes the time since start (120, 120s, 5m, 1h)', [SinceText]));
    Result.SinceMilliseconds := QWord(Number) * Multiplier;
  end;
  if BootText = 'all' then
    Result.EarlierBoots := True
  else if BootText = 'previous' then
  begin
    if Length(Tree.EarlierBoots) = 0 then
      Fail(1, 'no earlier boot is kept (devices boots)');
    Result.OnlyBoot := Tree.EarlierBoots[0].Number;
  end
  else if BootText <> '' then
  begin
    if not TryStrToInt(BootText, Number) or (Number <= 0) then
      FailWithUsageHint(Format('''%s'': --boot takes a boot''s number, previous or all', [BootText]));
    if Number <> Tree.BootNumber then
      Result.OnlyBoot := Number;
  end;
end;

var
  Tree: TDeviceTree;
  Filter: TDeviceFilter;
  Source: TDeviceSource;
begin
  ReadArguments;
  if Command = 'record' then
  begin
    NeedOperands(1);
    RecordNow(Operands[0]);
    Exit;
  end;
  if Command = 'diff' then
  begin
    NeedOperands(2);
    DiffNow(Operands[0], Operands[1]);
    Exit;
  end;
  Tree := TDeviceTree.Create;
  Source := nil;
  try
    { The source stays open for what follows the event queue (which
      fills from its opening) or asks the kernel again. }
    if not ReadTreeFrom(FromPath, Tree, @Source) then
      Report('few devices could be read: ' + Tree.Problems.Text);
    Filter := CurrentFilter;
    if Command = 'list' then
    begin
      NeedOperands(0);
      ShowView(Tree, ViewByType, Filter);
    end
    else if Command = 'tree' then
    begin
      NeedOperands(0);
      ShowView(Tree, ViewByConnection, Filter);
    end
    else if (Command = 'resources') or (Command = 'by-resource') then
    begin
      NeedOperands(0);
      ShowView(Tree, ViewByResource, Filter);
    end
    else if Command = 'by-driver' then
    begin
      NeedOperands(0);
      ShowView(Tree, ViewByDriver, Filter);
    end
    else if Command = 'by-dependency' then
    begin
      NeedOperands(0);
      ShowView(Tree, ViewByDependency, Filter);
    end
    else if Command = 'by-power' then
    begin
      NeedOperands(0);
      ShowView(Tree, ViewByPower, Filter);
    end
    else if (Command = 'show') and (Tab = 'power') and AsJson then
    begin
      NeedOperands(1);
      ShowDevicePowerJson(OperandDevice(Tree));
    end
    else if (Command = 'show') and (Tab = 'performance') then
    begin
      NeedOperands(1);
      ShowDevicePerformance(Source, OperandDevice(Tree));
    end
    else if (Command = 'show') and ((Tab <> '') or ShowAll) then
    begin
      NeedOperands(1);
      { --all: every page. }
      if Tab = '' then
        Tab := 'all';
      ShowDevicePages(Source, Tree, OperandDevice(Tree), Tab, AsJson);
    end
    else if Command = 'show' then
    begin
      NeedOperands(1);
      ShowDevice(Tree, Operands[0]);
    end
    else if Command = 'power' then
    begin
      if (Operands.Count = 1) and AsJson then
        ShowDevicePowerJson(OperandDevice(Tree))
      else if Operands.Count = 1 then
        ShowDevicePower(OperandDevice(Tree))
      else
      begin
        NeedOperands(3);
        ActionOptions.AsJson := AsJson;
        SetPowerSwitch(Source, Tree, OperandDevice(Tree), Operands[1], Operands[2], ActionOptions);
      end;
    end
    else if (Command = 'disable') or (Command = 'enable') or (Command = 'allow') or (Command = 'block') or
            ((Command = 'bind') and ActionOptions.Always) then
    begin
      ActionOptions.AsJson := AsJson;
      if Command = 'bind' then
      begin
        NeedOperandsBetween(1, 2);
        if Operands.Count = 2 then
          ActionOptions.Driver := Operands[1];
      end
      else
        NeedOperands(1);
      RunPersistentDeviceCommand(Source, Tree, OperandDevice(Tree), Command, ActionOptions);
    end
    else if Command = 'undo' then
    begin
      NeedOperandsBetween(0, 1);
      ActionOptions.AsJson := AsJson;
      if Operands.Count = 0 then
        UndoAction(Source, Tree, 0, ActionOptions)
      else
        UndoAction(Source, Tree, StrToIntDef(StringReplace(Operands[0], '#', '', []), -1), ActionOptions);
    end
    else if Command = 'actions' then
    begin
      NeedOperands(0);
      ShowActions(AsJson);
    end
    else if (Command = 'drivers') and (Operands.Count = 2) and ((Operands[0] = 'disable') or
            (Operands[0] = 'enable')) then
    begin
      ActionOptions.AsJson := AsJson;
      RunDriverSwitch(Source, Tree, Operands[1], Operands[0] = 'disable', ActionOptions);
    end
    else if Command = 'top' then
    begin
      NeedOperands(0);
      if not SecondsGiven then
        Seconds := 2;
      ShowTop(Source, Tree, Seconds);
    end
    else if Command = 'find' then
    begin
      if Operands.Count = 0 then
        FailWithUsageHint('find needs the text to look for');
      Filter.Text := StringReplace(Operands.Text, LineEnding, ' ', [rfReplaceAll]);
      ShowView(Tree, ViewByType, Filter);
    end
    else if Command = 'report' then
    begin
      NeedOperands(0);
      WriteReport(Tree);
    end
    else if Command = 'problems' then
    begin
      NeedOperands(0);
      Filter.ProblemsOnly := True;
      ShowView(Tree, ViewByConnection, Filter);
    end
    else if Command = 'why' then
    begin
      NeedOperands(1);
      ShowWhy(OperandDevice(Tree));
    end
    else if Command = 'info' then
    begin
      NeedOperands(0);
      ShowSnapshotInfo(Tree);
    end
    else if Command = 'timeline' then
      ShowTimeline(Tree, TimelineFilter(Tree), AsJson)
    else if Command = 'boots' then
    begin
      NeedOperands(0);
      ShowBoots(Tree, AsJson);
    end
    else if Command = 'forget' then
    begin
      NeedOperands(1);
      ForgetDevice(OperandDevice(Tree));
    end
    else if (Command = 'events') or (Command = 'watch') then
    begin
      if Source = nil then
        Fail(1, 'events come from the running system, not a file');
      if Command = 'watch' then
        Seconds := 0;
      WatchEvents(Source, Tree, Seconds, OptionalDeviceId(Tree));
    end
    else if (Command = 'drivers') and (Operands.Count > 0) and (Operands[0] = 'health') then
    begin
      if Source = nil then
        Fail(1, 'health reporters are the running system''s');
      Operands.Delete(0);
      if Operands.Count > 3 then
        FailWithUsageHint(Format('extra operand ''%s''', [Operands[3]]));
      if Operands.Count = 2 then
        FailWithUsageHint('drivers health DEVICE diagnose|dump|recover|clear|dumps needs the REPORTER');
      if Operands.Count = 0 then
        ShowHealthReporters(Source, Tree, nil, AsJson)
      else if Operands.Count = 1 then
        ShowHealthReporters(Source, Tree, OperandDevice(Tree), AsJson)
      else
        RunHealthAction(Source, OperandDevice(Tree), Operands[1], Operands[2], AsJson);
    end
    else if (Command = 'drivers') and RunDriversSubcommand(Source, Tree, Operands, AsJson, Installed,
            ActionOptions.Yes) then
    else if (Command = 'drivers') and (Operands.Count > 0) then
      { The drivers program's own (index, latency, copies, a relay's
        restart, mode). }
      HandToDriversProgram(Operands)
    else if Command = 'drivers' then
    begin
      NeedOperands(0);
      ShowDrivers(Tree, AsJson);
    end
    else if Command = 'driver' then
    begin
      NeedOperands(1);
      if Source = nil then
        Fail(1, 'a driver''s rules come from the running system or a recording');
      ShowDriverRules(Source, Operands[0]);
    end
    else if (Command = 'unbind') or (Command = 'bind') or (Command = 'rebind') or (Command = 'restart') or
            (Command = 'cycle') or (Command = 'check') or (Command = 'reset') or (Command = 'eject') then
      RunAction(Source, Tree)
    else if Command = 'rescan' then
    begin
      NeedOperands(0);
      if Source = nil then
        Fail(1, 'rescan asks the running system');
      RescanBuses(Source);
    end
    else
      FailWithUsageHint(Format('unknown command ''%s''', [Command]));
  finally
    Source.Free;
    Tree.Free;
    Operands.Free;
  end;
end.
