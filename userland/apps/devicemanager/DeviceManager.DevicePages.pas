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
  buses, GPIO), Driver (which took it, or that none did and what would
  match), Log (the kernel log's lines about it) and Details (the decoded
  raw data: a configuration space, descriptors, an EDID).
}
unit DeviceManager.DevicePages;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Devices.Model;

type
  TDevicePage = (PageOverview, PageIdentifiers, PageResources, PageDriver, PageLog, PageDetails);

const
  DevicePageCaptions: array[TDevicePage] of string = ('Overview', 'Identifiers', 'Resources', 'Driver', 'Log',
    'Details');
  DevicePageKeys: array[TDevicePage] of string = ('overview', 'identifiers', 'resources', 'driver', 'log',
    'details');

{ The page's text for Node. LogLines: the whole kernel log (the Log page
  picks its lines); Rates: interrupts a second by resource text since the
  reading before ("NAME=RATE"), nil if not known. }
function DevicePageText(Node: TDeviceNode; Page: TDevicePage; Tree: TDeviceTree; LogLines, Rates: TStrings): string;
{ The key a resource's rate is kept under. }
function RateKey(Node: TDeviceNode; Index: Integer): string;

implementation

uses
  SysUtils,
  Devices.KernelLog;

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

procedure AddOverview(Node: TDeviceNode; Lines: TStrings);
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
  if Node.Driver <> '' then
    Lines.Add('Driver:       ' + Node.Driver);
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
  begin
    Lines.Add('No resources known for this device.');
    Exit;
  end;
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
  if Rates = nil then
    Lines.Add('')
  else
    Exit;
  Lines.Add('Interrupt rates show after the next reading (View > Refresh, or every few seconds on this page).');
end;

procedure AddDriver(Node: TDeviceNode; Lines: TStrings);
var
  Index: Integer;
begin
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
      PageOverview: AddOverview(Node, Lines);
      PageIdentifiers: AddIdentifiers(Node, Lines);
      PageResources: AddResources(Node, Rates, Lines);
      PageDriver: AddDriver(Node, Lines);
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
