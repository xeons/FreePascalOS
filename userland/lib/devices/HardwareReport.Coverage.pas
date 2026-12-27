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
  The driver coverage summary at the top of report.txt: every device of
  the tree (libdevices: the device manager's nodes over the hardware
  data) on one line with its identifiers, whether a driver took it,
  which, and its state and status code; then the short lists a driver
  developer starts from: the devices no driver took, and the ones whose
  driver failed or waits.

  And the report's sections drawn from the same tree: the platform
  (ACPI) devices with their resources (memory, ports, interrupts, GPIO
  lines, I2C connections), and the sensors, batteries and other class
  devices with their properties.
}
unit HardwareReport.Coverage;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Devices.Model,
  HardwareReport.Writer;

{ The summary's lines, at the head of report.txt. }
procedure DescribeDriverCoverage(Writer: TReportWriter; Tree: TDeviceTree);
{ The lines of the summary alone (for the host tests). }
procedure ListDriverCoverage(Tree: TDeviceTree; Lines: TStrings);
{ The platform devices and their resources. }
procedure DescribePlatformResources(Writer: TReportWriter; Tree: TDeviceTree);
{ Sensors, power supplies, batteries, thermal zones... and their values. }
procedure DescribeClassDevices(Writer: TReportWriter; Tree: TDeviceTree);

implementation

const
  MaximumIdentifiers = 3;

function Counted(Node: TDeviceNode; Tree: TDeviceTree): Boolean;
begin
  Result := (Node <> Tree.Root) and (Node.Bus <> BusGroup) and not Node.Remembered;
end;

function IdentifierText(Node: TDeviceNode): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Node.Identifiers.Count - 1 do
  begin
    if Index = MaximumIdentifiers then
      Break;
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + Node.Identifiers[Index];
  end;
end;

function DriverText(Node: TDeviceNode): string;
begin
  if Node.Driver = '' then
    Result := '-'
  else
  begin
    Result := Node.Driver;
    if Node.DriverMode = 'user' then
      Result := Result + ' (user mode)';
  end;
end;

function StateText(Node: TDeviceNode): string;
begin
  Result := StatusName(Node.Status);
  if Node.StatusCode <> '' then
    Result := Result + ' ' + Node.StatusCode;
  if (Node.StatusText <> '') and (Node.Status <> StatusStarted) then
    Result := Result + ': ' + Node.StatusText;
end;

function NodeLine(Node: TDeviceNode): string;
var
  Indent: string;
begin
  Indent := '';
  if Node.IsPart then
    Indent := '  ';
  Result := Format('  %-8s %s%s  %s', [StatusMark(Node.Status), Indent, Node.Id, Node.Name]);
  if IdentifierText(Node) <> '' then
    Result := Result + '  [' + IdentifierText(Node) + ']';
  Result := Result + '  driver: ' + DriverText(Node) + '  state: ' + StateText(Node);
end;

function ById(List: TStringList; Index1, Index2: Integer): Integer;
begin
  Result := CompareStr(List[Index1], List[Index2]);
end;

procedure ListDriverCoverage(Tree: TDeviceTree; Lines: TStrings);
var
  Index: Integer;
  Node: TDeviceNode;
  Sorted: TStringList;
  Missing: TStringList;
  Failing: TStringList;
  Total: Integer;
  Started: Integer;
begin
  Sorted := TStringList.Create;
  Missing := TStringList.Create;
  Failing := TStringList.Create;
  try
    Total := 0;
    Started := 0;
    for Index := 0 to Tree.Count - 1 do
    begin
      Node := Tree[Index];
      if not Counted(Node, Tree) then
        Continue;
      Inc(Total);
      if Node.Status = StatusStarted then
        Inc(Started);
      Sorted.AddObject(Node.Id, Node);
      case Node.Status of
        StatusNoDriver: Missing.AddObject(Node.Id, Node);
        StatusFailed, StatusWaiting, StatusDisabled: Failing.AddObject(Node.Id, Node);
      end;
    end;
    Sorted.CustomSort(@ById);
    Missing.CustomSort(@ById);
    Failing.CustomSort(@ById);
    Lines.Add('Driver coverage');
    Lines.Add('===============');
    if Tree.MachineName <> '' then
      Lines.Add('  Machine: ' + Tree.MachineName);
    Lines.Add(Format('  %d devices and interfaces: %d with a driver, %d without, %d failed or waiting, %d not known',
      [Total, Started, Missing.Count, Failing.Count, Total - Started - Missing.Count - Failing.Count]));
    Lines.Add('  (read from ' + Tree.SourceName + ')');
    for Index := 0 to Tree.Problems.Count - 1 do
      Lines.Add('  Note: ' + Tree.Problems[Index]);
    Lines.Add('');
    Lines.Add('  No driver:');
    if Missing.Count = 0 then
      Lines.Add('    (none)');
    for Index := 0 to Missing.Count - 1 do
      Lines.Add('  ' + NodeLine(TDeviceNode(Missing.Objects[Index])));
    Lines.Add('');
    Lines.Add('  Driver failed, waiting or disabled:');
    if Failing.Count = 0 then
      Lines.Add('    (none)');
    for Index := 0 to Failing.Count - 1 do
      Lines.Add('  ' + NodeLine(TDeviceNode(Failing.Objects[Index])));
    Lines.Add('');
    Lines.Add('  Every device ([ok] driver started, [none] no driver, [FAIL] failed, [wait] waiting, [-] not known):');
    for Index := 0 to Sorted.Count - 1 do
      Lines.Add(NodeLine(TDeviceNode(Sorted.Objects[Index])));
  finally
    Failing.Free;
    Missing.Free;
    Sorted.Free;
  end;
end;

procedure DescribeDriverCoverage(Writer: TReportWriter; Tree: TDeviceTree);
var
  Lines: TStringList;
  Index: Integer;
begin
  Lines := TStringList.Create;
  try
    ListDriverCoverage(Tree, Lines);
    for Index := 0 to Lines.Count - 1 do
      Writer.Head(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

procedure WriteProperties(Writer: TReportWriter; Node: TDeviceNode);
var
  Index: Integer;
begin
  for Index := 0 to High(Node.Properties) do
    Writer.Line(Format('    %s: %s', [Node.Properties[Index].Name, Node.Properties[Index].Value]));
end;

procedure WriteResources(Writer: TReportWriter; Node: TDeviceNode);
var
  Index: Integer;
begin
  for Index := 0 to Node.ResourceCount - 1 do
    Writer.Line(Format('    %s: %s', [ResourceKindName(Node.Resources[Index].Kind), Node.Resources[Index].Text]));
end;

procedure DescribePlatformResources(Writer: TReportWriter; Tree: TDeviceTree);
var
  Index: Integer;
  Node: TDeviceNode;
  Count: Integer;
begin
  Writer.Section('Platform devices (ACPI or device tree) and their resources');
  Count := 0;
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if not (Node.Bus in [BusPlatform, BusDeviceTree, BusI2c]) or Node.Remembered then
      Continue;
    Inc(Count);
    Writer.Line(Format('  %s  %s  driver: %s  state: %s', [Node.Id, Node.Name, DriverText(Node), StateText(Node)]));
    if IdentifierText(Node) <> '' then
      Writer.Line('    Identifiers: ' + IdentifierText(Node));
    WriteProperties(Writer, Node);
    WriteResources(Writer, Node);
  end;
  if Count = 0 then
    Writer.Line('  (none: the kernel listed no platform devices)');
end;

procedure DescribeClassDevices(Writer: TReportWriter; Tree: TDeviceTree);
var
  Index: Integer;
  Node: TDeviceNode;
  Count: Integer;
begin
  Writer.Section('Sensors, power supplies, thermal zones and other class devices');
  Count := 0;
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if (Node.Bus <> BusDeviceFile) or Node.Remembered then
      Continue;
    if ((Node.Groups * [GroupSensors, GroupPower, GroupFirmwareSecurity]) = []) and (Copy(Node.Id, 1, 6) <> 'class/') then
      Continue;
    Inc(Count);
    Writer.Line(Format('  %s  %s  driver: %s', [Node.Id, Node.Name, DriverText(Node)]));
    WriteProperties(Writer, Node);
  end;
  if Count = 0 then
    Writer.Line('  (none)');
end;

end.
