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
  The text of each page of a device's detail: Overview (the name and
  where it came from, the class, the location, the status and why, what
  it is connected to and what is connected to it), Identifiers (as the
  driver matcher sees them, most specific first, and the properties),
  Resources (memory, ports, interrupts with their counts and rates,
  buses, GPIO, the DMA domain, and what its driver holds: the resource
  ledger), Driver (which took it and why: the rule
  and its rank, every driver that matched and what came of it; or what
  it waits for, why it failed, who disabled it; its module's copy and
  signature, and the developer tools' state: checking mode, fault
  injection, the trace ring), Power, Performance, Health (its driver's
  health reporters), History (its states with their times, failures
  and recovery steps, this boot's and earlier boots', and the count
  toward the recovery limit), Firmware (the files its driver loaded and
  the firmware events of the timeline, the device's own firmware
  version), Dependencies (suppliers, consumers, a composite's parts and
  a sub-node's parent), Log (the kernel log's
  lines about it), Parity (its driver's parity file: the reference it
  follows and the features implemented, partial, missing; Devices.Parity)
  and Details (the decoded raw data: a configuration
  space, descriptors, an EDID). The Overview has the status code, the
  links to the devices it needs and that need it, its history, and the
  hardware errors the kernel recorded for it (PCIe AER/DPC, the
  firmware's error sources: Devices.HardwareErrors), the last few in
  full.

  The Device Manager's window shows these pages; devices show --tab NAME
  and --all print them.
}
unit Devices.DevicePages;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Devices.Model,
  Devices.ManagerReader;

type
  TDevicePage = (PageOverview, PageIdentifiers, PageResources, PageDriver, PagePower, PagePerformance, PageHealth,
    PageHistory, PageFirmware, PageDependencies, PageLog, PageParity, PageDetails);

const
  DevicePageCaptions: array[TDevicePage] of string = ('Overview', 'Identifiers', 'Resources', 'Driver', 'Power',
    'Performance', 'Health', 'History', 'Firmware', 'Dependencies', 'Log', 'Parity', 'Details');
  DevicePageKeys: array[TDevicePage] of string = ('overview', 'identifiers', 'resources', 'driver', 'power',
    'performance', 'health', 'history', 'firmware', 'dependencies', 'log', 'parity', 'details');

var
  { The Performance page reads each device's counters from here when it
    is drawn (nil: a recording or JSON without them), and shows the rates
    since the time before. }
  CountersReader: TDeviceManagerReader = nil;
  { /dev/modules' text as last read ('' when not known): the Driver
    page's checking and fault injection lines. }
  ModulesText: string = '';
  { Where the Parity page finds the drivers' parity files. }
  ParityFilesFolder: string = '/lib/drivers';

{ The page's text for Node. LogLines: the whole kernel log (the Log page
  picks its lines); Rates: interrupts a second by resource text since the
  reading before ("NAME=RATE"), nil if not known. }
function DevicePageText(Node: TDeviceNode; Page: TDevicePage; Tree: TDeviceTree; LogLines, Rates: TStrings): string;
{ The key a resource's rate is kept under. }
function RateKey(Node: TDeviceNode; Index: Integer): string;
{ The page of Key ("health"), False if none. }
function DevicePageOfKey(const Key: string; out Page: TDevicePage): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.HardwareErrors,
  Devices.KernelLog,
  Devices.ManagerOutput,
  Devices.PowerTexts,
  Devices.DriverTexts,
  Devices.Timeline,
  Devices.Parity;

function DevicePageOfKey(const Key: string; out Page: TDevicePage): Boolean;
var
  Candidate: TDevicePage;
begin
  for Candidate := Low(TDevicePage) to High(TDevicePage) do
    if DevicePageKeys[Candidate] = Key then
    begin
      Page := Candidate;
      Exit(True);
    end;
  Page := PageOverview;
  Result := False;
end;

var
  { The counters read last, by kernel node. }
  LastCounters: array of TDeviceCounters;

procedure AddPerformance(Node: TDeviceNode; Lines: TStrings);
var
  Now: TDeviceCounters;
  Previous: TDeviceCounters;
  Index: Integer;
  Slot: Integer;
begin
  if (CountersReader = nil) or (Node.KernelId = 0) then
  begin
    Lines.Add('The counters are the running device manager''s; there are none for this device here.');
    Exit;
  end;
  Now := ReadDeviceCounters(CountersReader, Node.KernelId);
  Previous := Default(TDeviceCounters);
  Slot := -1;
  for Index := 0 to High(LastCounters) do
    if LastCounters[Index].Raw.Header.NodeId = Node.KernelId then
    begin
      Previous := LastCounters[Index];
      Slot := Index;
      Break;
    end;
  if Now.Known then
  begin
    if Slot < 0 then
    begin
      Slot := Length(LastCounters);
      SetLength(LastCounters, Slot + 1);
    end;
    LastCounters[Slot] := Now;
  end;
  AddCounterLines(Now, Previous, Lines);
  Lines.Add('');
  Lines.Add('Sampled while this tab is open; the rates are since the sample before.');
end;

function Join(Lines: TStrings): string;
begin
  Result := Lines.Text;
end;

function GroupsText(Node: TDeviceNode): string;
var
  Group: TDeviceClassGroup;
begin
  Result := '';
  for Group in Node.Groups do
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + GroupName(Group);
  end;
end;

const
  HardwareErrorsShown = 3;

{ A short section: how many errors of each severity, whether corrected
  ones came often enough to warn of failing hardware, the last few. }
procedure AddHardwareErrors(Node: TDeviceNode; Lines: TStrings);
var
  Counts: TAbiHardwareErrorNodeCounts;
  Records: THardwareErrorRecords;
  Index: Integer;
  First: Integer;
begin
  if (Node.KernelId = 0) or not ReadNodeHardwareErrorCounts(Node.KernelId, Counts) then
    Exit;
  if SeverityCountsText(Counts.Counts) = '' then
    Exit;
  Lines.Add('');
  Lines.Add('Hardware errors: ' + SeverityCountsText(Counts.Counts));
  if Counts.Warning <> 0 then
    Lines.Add('  Corrected errors come often: the device (or its slot, cable, link) may be failing.');
  Records := ReadHardwareErrorRecords(Node.KernelId);
  First := Length(Records) - HardwareErrorsShown;
  if First < 0 then
    First := 0;
  for Index := First to High(Records) do
    DescribeHardwareErrorRecord(Records[Index], Lines, '  ');
end;

procedure AddOverview(Node: TDeviceNode; Tree: TDeviceTree; Lines: TStrings);
var
  Index: Integer;
  Parts: Integer;
  Devices: Integer;
begin
  Lines.Add(Node.Name);
  if Node.NameSource <> '' then
    Lines.Add('  Name: ' + Node.NameSource);
  Lines.Add('');
  Lines.Add('Class:        ' + GroupsText(Node));
  Lines.Add('Bus:          ' + BusName(Node.Bus));
  if Node.Location <> '' then
    Lines.Add('Location:     ' + Node.Location);
  Lines.Add('Identifier:   ' + Node.Id);
  Lines.Add('');
  Lines.Add(Format('Status:       %s %s', [StatusMark(Node.Status), StatusName(Node.Status)]));
  if Node.StatusText <> '' then
    Lines.Add('              ' + Node.StatusText);
  if Node.StatusCode <> '' then
    Lines.Add('Code:         ' + Node.StatusCode);
  if Node.Driver <> '' then
    Lines.Add('Driver:       ' + Node.Driver);
  if Node.KernelId <> 0 then
    if Node.KernelName <> '' then
      Lines.Add(Format('Node:         %d (the device manager''s %s)', [Node.KernelId, Node.KernelName]))
    else
      Lines.Add(Format('Node:         %d (the device manager''s)', [Node.KernelId]));
  if Node.HotPlugged then
    Lines.Add('Arrived:      ' + MillisecondsText(Node.CreatedTime) + ' after start (hot plugged)');
  if Node.Remembered then
  begin
    Lines.Add('Not connected: last seen ' + MillisecondsText(Node.StateTime) + ' after start.');
    Lines.Add('  Kept as a record of this boot; devices of earlier boots come with the driver service.');
  end;
  if Node.Assembly.Known and ((Node.Assembly.Kind <> '') or (Node.Assembly.SubFunctionCount > 0) or
     (Node.Assembly.CompositeCount > 0)) then
  begin
    Lines.Add('');
    if Node.Assembly.Kind = 'composite' then
      Lines.Add('Composite (made of the parts below):')
    else if Node.Assembly.Kind = 'subfunction' then
      Lines.Add('Function of another device (a sub-node):')
    else
      Lines.Add('Assembly:');
    WriteAssembly(Tree, Node, Lines, '  ');
  end;
  if Length(Node.Links) > 0 then
  begin
    Lines.Add('');
    Lines.Add('Links:');
    WriteLinks(Node, Lines, '  ');
  end;
  if Length(Node.History) > 0 then
  begin
    Lines.Add('');
    Lines.Add('History:');
    WriteHistory(Node, Lines, '  ');
  end;
  AddHardwareErrors(Node, Lines);
  Lines.Add('');
  if Node.Parent <> nil then
    Lines.Add('Connected to: ' + Node.Parent.Name + '  [' + Node.Parent.Id + ']');
  Parts := 0;
  Devices := 0;
  for Index := 0 to Node.ChildCount - 1 do
    if Node.Children[Index].IsPart then
      Inc(Parts)
    else
      Inc(Devices);
  if Parts > 0 then
  begin
    Lines.Add('Parts:');
    for Index := 0 to Node.ChildCount - 1 do
      if Node.Children[Index].IsPart then
        Lines.Add(Format('  %s %s  driver %s', [StatusMark(Node.Children[Index].Status), Node.Children[Index].Name,
          BoolToStr(Node.Children[Index].Driver <> '', Node.Children[Index].Driver, 'none')]));
  end;
  if Devices > 0 then
  begin
    Lines.Add(Format('Connected here: %d', [Devices]));
    for Index := 0 to Node.ChildCount - 1 do
      if not Node.Children[Index].IsPart then
        Lines.Add(Format('  %s %s', [StatusMark(Node.Children[Index].Status), Node.Children[Index].Name]));
  end;
end;

procedure AddIdentifiers(Node: TDeviceNode; Lines: TStrings);
var
  Index: Integer;
begin
  if Node.Identifiers.Count = 0 then
    Lines.Add('No identifiers: this is a group of the views.')
  else
  begin
    Lines.Add('Identifiers, most specific first (what a driver would match):');
    for Index := 0 to Node.Identifiers.Count - 1 do
      Lines.Add('  ' + Node.Identifiers[Index]);
  end;
  if Length(Node.Properties) > 0 then
  begin
    Lines.Add('');
    Lines.Add('Properties:');
    for Index := 0 to High(Node.Properties) do
      if Node.Properties[Index].Value <> '' then
        Lines.Add(Format('  %s: %s', [Node.Properties[Index].Name, Node.Properties[Index].Value]));
  end;
end;

function RateKey(Node: TDeviceNode; Index: Integer): string;
begin
  Result := Node.Id + '#' + IntToStr(Index);
end;

procedure AddResources(Node: TDeviceNode; Rates: TStrings; Lines: TStrings);
var
  Index: Integer;
  Rate: string;
begin
  if Node.ResourceCount = 0 then
    Lines.Add('No resources known for this device.');
  for Index := 0 to Node.ResourceCount - 1 do
  begin
    Rate := '';
    if (Rates <> nil) and (Node.Resources[Index].Count >= 0) then
      Rate := Rates.Values[RateKey(Node, Index)];
    if Rate <> '' then
      Rate := ', ' + Rate + ' a second now';
    Lines.Add(Format('%-12s %s%s', [ResourceKindName(Node.Resources[Index].Kind) + ':', Node.Resources[Index].Text,
      Rate]));
  end;
  if Node.Ledger.Known then
  begin
    Lines.Add('');
    Lines.Add('Held by its driver (the resource ledger):');
    WriteLedger(Node, Lines, '  ');
  end;
  if (Rates = nil) and (Node.ResourceCount > 0) then
    Lines.Add('')
  else
    Exit;
  Lines.Add('Interrupt rates show after the next reading (View > Refresh, or every few seconds on this page).');
end;

{ The developer tools' state for Node's driver: checking mode, fault
  injection, the trace ring. }
procedure AddDeveloperTools(Node: TDeviceNode; Lines: TStrings);
var
  Rules: string;
  Enabled: Boolean;
  Written: QWord;
begin
  if (Node.Driver = '') or Node.DriverImplied then
    Exit;
  Lines.Add('');
  Lines.Add('Developer tools (Action > Developer Tools; an administrator''s):');
  if ModulesText = '' then
    Lines.Add('  Checking mode: not known here')
  else if DriverIsCheckedIn(ModulesText, Node.Driver) then
    Lines.Add('  Checking mode: on for ' + Node.Driver + ' (its devices from their next start)')
  else
    Lines.Add('  Checking mode: off');
  Rules := InjectionRulesOf(ModulesText, Node.Driver);
  if Rules <> '' then
    Lines.Add('  Fault injection: ' + Rules)
  else
    Lines.Add('  Fault injection: none');
  if (CountersReader <> nil) and (Node.KernelId <> 0) and (Node.DriverMode <> 'user') then
  begin
    ReadDeviceTrace(CountersReader, Node.KernelId, High(QWord) - 1, Enabled, Written);
    if Enabled then
      Lines.Add(Format('  Trace ring: on, %d entries written (devices drivers trace %s show)', [Written, Node.Id]))
    else
      Lines.Add('  Trace ring: off');
  end
  else if Node.DriverMode = 'user' then
    Lines.Add('  Trace ring: its relay''s (drivers trace ' + Node.Driver + ' on|off|show)');
end;

procedure AddDriver(Node: TDeviceNode; Lines: TStrings);
var
  Index: Integer;
begin
  if Node.KernelId <> 0 then
  begin
    if Node.Driver <> '' then
      Lines.Add('Driver:     ' + Node.Driver)
    else
      Lines.Add('No driver runs it.');
    if Node.DriverMode = 'user' then
      Lines.Add(Format('Mode:       user (relay %s, host process %d, restarted %d times)', [Node.RelayState,
        Node.HostProcessId, Node.DriverRestarts]))
    else if Node.Driver <> '' then
      Lines.Add('Mode:       kernel');
    WriteModuleLines(CountersReader, Node, Lines);
    Lines.Add('');
    Lines.Add('Why this driver:');
    WriteWhyDriver(Node, Lines, '  ');
    if Node.Identifiers.Count > 0 then
    begin
      Lines.Add('');
      Lines.Add('Its identifiers, as the rules see them:');
      for Index := 0 to Node.Identifiers.Count - 1 do
        Lines.Add('  ' + Node.Identifiers[Index]);
    end;
    AddDeveloperTools(Node, Lines);
    Lines.Add('');
    Lines.Add('Action: Disable, Enable, Restart, Rebind, Reset; Load, Restart, Swap, Roll Back and Unload ' +
      'Driver Module; Edit > Undo for what is kept.');
    Exit;
  end;
  if (Node.Driver <> '') and Node.DriverImplied then
  begin
    Lines.Add('Run by the kernel itself: ' + Node.Driver);
    Lines.Add('  ' + Node.StatusText);
  end
  else if Node.Driver <> '' then
  begin
    Lines.Add('Driver: ' + Node.Driver);
    Lines.Add('  ' + Node.StatusText);
  end
  else if Node.Status = StatusNoDriver then
  begin
    Lines.Add('No driver took this device.');
    Lines.Add('');
    Lines.Add('A driver for it would match one of:');
    for Index := 0 to Node.Identifiers.Count - 1 do
      Lines.Add('  ' + Node.Identifiers[Index]);
  end
  else
    Lines.Add('The kernel does not say which driver runs this device (' + Node.StatusText + ').');
  Lines.Add('');
  Lines.Add('This device is the hardware data''s only (not the device manager''s): its driver''s actions are not ' +
    'offered.');
end;

{ The node's states with their times, its failures and recovery steps
  (this boot's and earlier boots'), and the count toward the limit. }
procedure AddHistory(Node: TDeviceNode; Tree: TDeviceTree; Lines: TStrings);
var
  Index, Shown: Integer;
  Event: TDeviceEvent;
  Count, Recovered, InWindow: string;
begin
  Lines.Add('Status: ' + StatusName(Node.Status) + ': ' + Node.StatusText);
  Count := Node.PropertyValue('recovery.count');
  Recovered := Node.PropertyValue('recovery.recovered');
  InWindow := Node.PropertyValue('recovery.in-window');
  if Count <> '' then
  begin
    Lines.Add(Format('Recoveries: %s this boot, %s of them recovered; %s in the recovery window (at the limit ' +
      'the device is disabled until the next boot)', [Count, Recovered, InWindow]));
    if Node.PropertyValue('recovery.state') <> '' then
      Lines.Add('Recovery:   ' + Node.PropertyValue('recovery.state'));
    if Node.PropertyValue('recovery.last-failure') <> '' then
      Lines.Add('Last failure: ' + Node.PropertyValue('recovery.last-failure') + ' ' +
        Node.PropertyValue('recovery.last-detail'));
  end
  else
    Lines.Add('Recoveries: none this boot');
  if Node.DriverMode = 'user' then
    Lines.Add(Format('Its driver''s host was restarted %d times', [Node.DriverRestarts]));
  Lines.Add('');
  Lines.Add('States:');
  if Length(Node.History) = 0 then
    Lines.Add('  (none kept)');
  for Index := 0 to High(Node.History) do
  begin
    if Node.History[Index].StatusCode <> '' then
      Lines.Add(Format('  %10s  %s (%s)', [MillisecondsText(Node.History[Index].Time),
        LowerCase(StatusName(Node.History[Index].Status)), Node.History[Index].StatusCode]))
    else
      Lines.Add(Format('  %10s  %s', [MillisecondsText(Node.History[Index].Time),
        LowerCase(StatusName(Node.History[Index].Status))]));
  end;
  Lines.Add('');
  Lines.Add('Failures, recoveries and restarts (newest last):');
  Shown := 0;
  if Tree <> nil then
    for Index := 0 to Tree.EventCount - 1 do
    begin
      Event := Tree.Event(Index);
      if ((Event.NodeId <> Node.Id) and ((Event.KernelNodeId = 0) or (Event.KernelNodeId <> Node.KernelId))) then
        Continue;
      if (Event.Kind <> 'failure') and (Event.Kind <> 'recovery') and (Event.Kind <> 'start-failed') and
         (Event.Kind <> 'stopped') and (Event.Kind <> 'action') and (Event.Status <> StatusRestarting) then
        Continue;
      if Event.Boot > 0 then
        Lines.Add(Format('  boot %d  %10s  %s', [Event.Boot, MillisecondsText(Event.Time),
          Event.Sentence]))
      else
        Lines.Add(Format('  %10s  %s', [MillisecondsText(Event.Time), Event.Sentence]));
      Inc(Shown);
    end;
  if Shown = 0 then
    Lines.Add('  (none)');
end;

{ The files its driver loaded, the firmware events of this boot and the
  earlier ones kept, and the versions the device or its driver report. }
procedure AddFirmware(Node: TDeviceNode; Tree: TDeviceTree; Lines: TStrings);
var
  Index, Count: Integer;
  Event: TDeviceEvent;
  Name: string;
begin
  Name := Node.PropertyValue('Firmware path');
  if Name <> '' then
    Lines.Add('Loaded:     ' + Name)
  else
    Lines.Add('Loaded:     no firmware file (its driver asked for none, or the device has its own)');
  Count := 0;
  for Index := 0 to High(Node.Properties) do
    if (Pos('firmware', LowerCase(Node.Properties[Index].Name)) > 0) and
       (Node.Properties[Index].Name <> 'Firmware path') then
    begin
      if Count = 0 then
        Lines.Add('Reported:');
      Lines.Add('  ' + Node.Properties[Index].Name + ': ' + Node.Properties[Index].Value);
      Inc(Count);
    end;
  Lines.Add('');
  Lines.Add('Requests (the timeline''s firmware events, newest last):');
  Count := 0;
  if Tree <> nil then
    for Index := 0 to Tree.EventCount - 1 do
    begin
      Event := Tree.Event(Index);
      if (Event.NodeId <> Node.Id) or (EventKindGroupOf(Event.Kind) <> KindFirmware) then
        Continue;
      if Event.Boot <> 0 then
        Lines.Add(Format('  boot %d, %s  %s', [Event.Boot, MillisecondsText(Event.Time), Event.Sentence]))
      else
        Lines.Add(Format('  %s  %s', [MillisecondsText(Event.Time), Event.Sentence]));
      Inc(Count);
    end;
  if Count = 0 then
    Lines.Add('  none');
  Lines.Add('');
  Lines.Add('Updates: the Firmware Update page of the Control Panel lists what the firmware of the machine can take.');
end;

{ What the device needs and what needs it, a composite's parts, a
  sub-node's parent. }
procedure AddDependencies(Node: TDeviceNode; Tree: TDeviceTree; Lines: TStrings);
var
  Index, Count: Integer;
  Other: TDeviceNode;
begin
  Count := 0;
  Lines.Add('Needs (suppliers):');
  for Index := 0 to High(Node.Links) do
    if Node.Links[Index].Supplier then
    begin
      Lines.Add(Format('  %-10s %s [%s] %s', [Node.Links[Index].Kind, Node.Links[Index].OtherName,
        Node.Links[Index].OtherId, LowerCase(StatusName(Node.Links[Index].OtherStatus))]));
      if Node.Links[Index].Notes <> '' then
        Lines.Add('             ' + Node.Links[Index].Notes);
      Inc(Count);
    end;
  if (Count = 0) and (Node.ParentId <> '') and (Tree <> nil) then
  begin
    Other := Tree.Find(Node.ParentId);
    if Other <> nil then
      Lines.Add(Format('  parent     %s [%s]', [Other.Name, Other.Id]));
  end
  else if Count = 0 then
    Lines.Add('  nothing');
  Count := 0;
  Lines.Add('Needed by (consumers):');
  for Index := 0 to High(Node.Links) do
    if not Node.Links[Index].Supplier then
    begin
      Lines.Add(Format('  %-10s %s [%s] %s', [Node.Links[Index].Kind, Node.Links[Index].OtherName,
        Node.Links[Index].OtherId, LowerCase(StatusName(Node.Links[Index].OtherStatus))]));
      Inc(Count);
    end;
  if Count = 0 then
    Lines.Add('  nothing');
  if Node.Assembly.Known and ((Node.Assembly.Kind <> '') or (Node.Assembly.SubFunctionCount > 0) or
     (Node.Assembly.CompositeCount > 0)) then
  begin
    Lines.Add('Assembly:');
    WriteAssembly(Tree, Node, Lines, '  ');
  end;
end;

procedure AddLog(Node: TDeviceNode; LogLines: TStrings; Lines: TStrings);
var
  Found: TStringList;
  Tags: string;
begin
  if LogLines = nil then
  begin
    Lines.Add('The kernel log could not be read.');
    Exit;
  end;
  Found := LogLinesFor(Node, LogLines);
  try
    Tags := StringReplace(Node.LogTags.CommaText, ',', ', ', [rfReplaceAll]);
    if Found.Count = 0 then
      Lines.Add(Format('No kernel log lines about this device (tags: %s).', [Tags]))
    else
    begin
      Lines.Add(Format('%d kernel log lines about this device (tags: %s):', [Found.Count, Tags]));
      Lines.Add('');
      Lines.AddStrings(Found);
    end;
  finally
    Found.Free;
  end;
end;

function DevicePageText(Node: TDeviceNode; Page: TDevicePage; Tree: TDeviceTree; LogLines, Rates: TStrings): string;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    case Page of
      PageOverview: AddOverview(Node, Tree, Lines);
      PageIdentifiers: AddIdentifiers(Node, Lines);
      PageResources: AddResources(Node, Rates, Lines);
      PageDriver: AddDriver(Node, Lines);
      PagePower:
        begin
          AddPowerLines(Node, Lines);
          Lines.Add('');
          Lines.Add('Action > Allow Idle Power-Down or Keep Powered Up changes it, kept for the next boots ' +
            '(Edit > Undo takes it back).');
        end;
      PagePerformance: AddPerformance(Node, Lines);
      PageHealth: WriteHealthLines(CountersReader, Node, Lines);
      PageHistory: AddHistory(Node, Tree, Lines);
      PageFirmware: AddFirmware(Node, Tree, Lines);
      PageDependencies: AddDependencies(Node, Tree, Lines);
      PageLog: AddLog(Node, LogLines, Lines);
      PageParity: WriteParityLines(Node, ParityFilesFolder, Lines);
      PageDetails:
        if Node.Details.Count > 0 then
          Lines.AddStrings(Node.Details)
        else if not Tree.ReadAsRoot then
          Lines.Add('Nothing more to show; root sees the raw data (configuration spaces, tables).')
        else
          Lines.Add('Nothing more to show.');
    end;
    Result := Join(Lines);
  finally
    Lines.Free;
  end;
end;

end.
