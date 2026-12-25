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
  The text of each page of a device's detail: Overview (the name and
  where it came from, the class, the location, the status and why, what
  it is connected to and what is connected to it), Identifiers (as the
  driver matcher sees them, most specific first, and the properties),
  Resources (memory, ports, interrupts with their counts and rates,
  buses, GPIO, the DMA domain, and what its driver holds: the resource
  ledger), Driver (which took it and why: the rule
  and its rank, every driver that matched and what came of it; or what
  it waits for, why it failed, who disabled it), Log (the kernel log's
  lines about it) and Details (the decoded raw data: a configuration
  space, descriptors, an EDID). The Overview has the status code, the
  links to the devices it needs and that need it, its history, and the
  hardware errors the kernel recorded for it (PCIe AER/DPC, the
  firmware's error sources: Devices.HardwareErrors), the last few in
  full.
}
unit DeviceManager.DevicePages;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Devices.Model,
  Devices.ManagerReader;

type
  TDevicePage = (PageOverview, PageIdentifiers, PageResources, PageDriver, PagePower, PagePerformance, PageLog,
    PageDetails);

const
  DevicePageCaptions: array[TDevicePage] of string = ('Overview', 'Identifiers', 'Resources', 'Driver', 'Power',
    'Performance', 'Log', 'Details');
  DevicePageKeys: array[TDevicePage] of string = ('overview', 'identifiers', 'resources', 'driver', 'power',
    'performance', 'log', 'details');

var
  { The Performance page reads each device's counters from here when it
    is drawn (nil: a recording or JSON without them), and shows the rates
    since the time before. }
  CountersReader: TDeviceManagerReader = nil;

{ The page's text for Node. LogLines: the whole kernel log (the Log page
  picks its lines); Rates: interrupts a second by resource text since the
  reading before ("NAME=RATE"), nil if not known. }
function DevicePageText(Node: TDeviceNode; Page: TDevicePage; Tree: TDeviceTree; LogLines, Rates: TStrings): string;
{ The key a resource's rate is kept under. }
function RateKey(Node: TDeviceNode; Index: Integer): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.HardwareErrors,
  Devices.KernelLog,
  Devices.ManagerOutput,
  Devices.PowerTexts;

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

procedure AddDriver(Node: TDeviceNode; Lines: TStrings);
var
  Index: Integer;
begin
  if Node.KernelId <> 0 then
  begin
    if Node.Driver <> '' then
      Lines.Add('Driver: ' + Node.Driver)
    else
      Lines.Add('No driver runs it.');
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
    Lines.Add('');
    Lines.Add('Drivers are built into the kernel: disabling, binding another and restarting come with stage M3 ' +
      '(driver.disable= at boot disables one now).');
    Exit;
  end;
  if (Node.Driver <> '') and Node.DriverImplied then
  begin
    Lines.Add('Run by the kernel itself: ' + Node.Driver);
    Lines.Add('  ' + Node.StatusText);
  end
  else if Node.Driver <> '' then
  begin
    Lines.Add('Built-in driver: ' + Node.Driver);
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
  Lines.Add('Drivers are built into the kernel; loading, unloading and choosing another come with the driver ' +
    'framework.');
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
          Lines.Add('Action > Allow Idle Power-Down or Keep Powered Up changes it until the next boot.');
        end;
      PagePerformance: AddPerformance(Node, Lines);
      PageLog: AddLog(Node, LogLines, Lines);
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
