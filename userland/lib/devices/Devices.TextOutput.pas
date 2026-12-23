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
  The device tree as text, for the devices command and the report's
  devices.txt: the list by type, the tree by connection, the resources,
  and one device in full (with the device manager's part:
  Devices.ManagerOutput).
}
unit Devices.TextOutput;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model,
  Devices.Views,
  Devices.Placeholders;

{ The view as lines: groups as headings, devices indented under them
  with their status mark and driver. }
procedure WriteView(Root: TDeviceViewItem; View: TDeviceView; Lines: TStrings);
{ Everything about Node. Placeholders nil: identifiers kept. }
procedure WriteNode(Node: TDeviceNode; Lines: TStrings; Placeholders: TPlaceholders; WithDetails: Boolean);
{ "12 devices: 10 with a driver, 2 without" and the problems. }
procedure WriteSummary(Tree: TDeviceTree; Lines: TStrings);

implementation

uses
  SysUtils,
  Devices.ManagerOutput;

function ItemLine(Item: TDeviceViewItem; View: TDeviceView): string;
begin
  if Item.IsGroup then
    Exit(Format('%s (%s)', [Item.Text, Item.Detail]));
  if (View = ViewByResource) or (Item.Node = nil) then
  begin
    Result := Item.Text;
    if Item.Detail <> '' then
      Result := Result + '  -- ' + Item.Detail;
    Exit;
  end;
  Result := Format('%-6s %s  [%s]', [StatusMark(Item.Node.Status), Item.Text, Item.Node.Id]);
  if Item.Node.KernelId <> 0 then
    Result := Result + Format(' #%d', [Item.Node.KernelId]);
  if Item.Node.Driver <> '' then
    Result := Result + '  driver ' + Item.Node.Driver;
  if (Item.Node.Status in ProblemStatuses) and (Item.Node.StatusCode <> '') then
    Result := Result + '  ' + Item.Node.StatusCode + ': ' + Item.Node.StatusText;
end;

procedure WriteItems(Item: TDeviceViewItem; View: TDeviceView; Depth: Integer; Lines: TStrings);
var
  Index: Integer;
begin
  for Index := 0 to Item.Count - 1 do
  begin
    Lines.Add(StringOfChar(' ', Depth * 2) + ItemLine(Item[Index], View));
    WriteItems(Item[Index], View, Depth + 1, Lines);
  end;
end;

procedure WriteView(Root: TDeviceViewItem; View: TDeviceView; Lines: TStrings);
begin
  WriteItems(Root, View, 0, Lines);
end;

procedure WriteNode(Node: TDeviceNode; Lines: TStrings; Placeholders: TPlaceholders; WithDetails: Boolean);
var
  Index: Integer;
  Value: string;
  Group: TDeviceClassGroup;
  Groups: string;
begin
  Lines.Add(Node.Name);
  Lines.Add('  Id:          ' + Node.Id);
  if Node.KernelId <> 0 then
    if Node.KernelName <> '' then
      Lines.Add(Format('  Node:        %d (the device manager''s %s)', [Node.KernelId, Node.KernelName]))
    else
      Lines.Add(Format('  Node:        %d (the device manager''s)', [Node.KernelId]));
  if Node.Parent <> nil then
    Lines.Add('  Connected to: ' + Node.Parent.Name + ' [' + Node.Parent.Id + ']');
  Lines.Add('  Bus:         ' + BusName(Node.Bus));
  Groups := '';
  for Group in Node.Groups do
  begin
    if Groups <> '' then
      Groups := Groups + ', ';
    Groups := Groups + GroupName(Group);
  end;
  Lines.Add('  Class:       ' + Groups);
  if Node.NameSource <> '' then
    Lines.Add('  Name:        ' + Node.NameSource);
  if Node.Location <> '' then
    Lines.Add('  Location:    ' + Node.Location);
  Lines.Add(Format('  Status:      %s %s: %s', [StatusMark(Node.Status), StatusName(Node.Status), Node.StatusText]));
  if Node.StatusCode <> '' then
    Lines.Add('  Code:        ' + Node.StatusCode);
  if Node.Remembered then
    Lines.Add('  Last seen:   ' + MillisecondsText(Node.StateTime) + ' after start');
  if Node.HotPlugged then
    Lines.Add('  Arrived:     ' + MillisecondsText(Node.CreatedTime) + ' after start (hot plugged)');
  if Node.Driver <> '' then
  begin
    if Node.DriverImplied then
      Lines.Add('  Driver:      ' + Node.Driver + ' (the kernel''s own)')
    else
      Lines.Add('  Driver:      ' + Node.Driver);
  end;
  if Node.KernelId <> 0 then
  begin
    Lines.Add('  Why this driver:');
    WriteWhyDriver(Node, Lines, '    ');
    if Length(Node.Links) > 0 then
    begin
      Lines.Add('  Links:');
      WriteLinks(Node, Lines, '    ');
    end;
    if Node.Assembly.Known and ((Node.Assembly.Kind <> '') or (Node.Assembly.SubFunctionCount > 0) or
       (Node.Assembly.CompositeCount > 0)) then
    begin
      Lines.Add('  Assembly:');
      WriteAssembly(nil, Node, Lines, '    ');
    end;
    if Length(Node.History) > 0 then
    begin
      Lines.Add('  History:');
      WriteHistory(Node, Lines, '    ');
    end;
    if Node.Ledger.Known then
    begin
      Lines.Add('  Resources held:');
      WriteLedger(Node, Lines, '    ');
    end;
  end;
  if Node.Identifiers.Count > 0 then
  begin
    Lines.Add('  Identifiers:');
    for Index := 0 to Node.Identifiers.Count - 1 do
      Lines.Add('    ' + Node.Identifiers[Index]);
  end;
  if Length(Node.Properties) > 0 then
  begin
    Lines.Add('  Properties:');
    for Index := 0 to High(Node.Properties) do
    begin
      Value := Node.Properties[Index].Value;
      if Value = '' then
        Continue;
      if Node.Properties[Index].Sensitive and (Placeholders <> nil) then
      begin
        if Node.Properties[Index].Name = 'Hardware address' then
          Value := Placeholders.Replace('address', LowerCase(Value))
        else
          Value := Placeholders.Replace('serial', Value);
      end;
      Lines.Add(Format('    %s: %s', [Node.Properties[Index].Name, Value]));
    end;
  end;
  if Node.ResourceCount > 0 then
  begin
    Lines.Add('  Resources:');
    for Index := 0 to Node.ResourceCount - 1 do
      Lines.Add(Format('    %s: %s', [ResourceKindName(Node.Resources[Index].Kind), Node.Resources[Index].Text]));
  end;
  if Node.ChildCount > 0 then
  begin
    Lines.Add('  Connected here:');
    for Index := 0 to Node.ChildCount - 1 do
      Lines.Add(Format('    %s [%s]', [Node.Children[Index].Name, Node.Children[Index].Id]));
  end;
  if WithDetails and (Node.Details.Count > 0) then
  begin
    Lines.Add('  Details:');
    if Node.DetailsSensitive and (Placeholders <> nil) then
      Lines.Add('    (left out: it holds identifiers of this machine; --include-identifiers keeps it)')
    else
      for Index := 0 to Node.Details.Count - 1 do
        if Placeholders <> nil then
          Lines.Add('    ' + Placeholders.ScrubLine(Node.Details[Index]))
        else
          Lines.Add('    ' + Node.Details[Index]);
  end;
end;

procedure WriteSummary(Tree: TDeviceTree; Lines: TStrings);
var
  Index: Integer;
  Devices, WithDriver, Without, NotKnown: Integer;
  Counts: array[TDeviceStatus] of Integer;
  Status: TDeviceStatus;
  Node: TDeviceNode;
  Text: string;
begin
  Devices := 0;
  WithDriver := 0;
  Without := 0;
  NotKnown := 0;
  for Status := Low(TDeviceStatus) to High(TDeviceStatus) do
    Counts[Status] := 0;
  for Index := 0 to Tree.Count - 1 do
  begin
    Node := Tree[Index];
    if (Node = Tree.Root) or (Node.Bus = BusGroup) or Node.IsPart then
      Continue;
    if Node.Remembered then
    begin
      Inc(Counts[StatusGone]);
      Continue;
    end;
    Inc(Devices);
    Inc(Counts[Node.Status]);
    case Node.Status of
      StatusStarted: Inc(WithDriver);
      StatusNotKnown: Inc(NotKnown);
    else
      Inc(Without);
    end;
  end;
  if Tree.MachineName <> '' then
    Lines.Add('Machine: ' + Tree.MachineName);
  Lines.Add(Format('%d devices: %d with a driver, %d without, %d not known (read from %s%s)', [Devices, WithDriver,
    Without, NotKnown, Tree.SourceName, BoolToStr(Tree.ReadAsRoot, ', as root', '')]));
  if Tree.HasDeviceManager then
  begin
    Text := '';
    for Status := StatusNoDriver to High(TDeviceStatus) do
      if Counts[Status] > 0 then
        Text := Text + Format(', %d %s', [Counts[Status], LowerCase(StatusName(Status))]);
    if Text = '' then
      Text := ', all devices working';
    Lines.Add(Format('Device manager: generation %d, %d events%s', [Tree.Generation, Tree.EventCount, Text]));
  end;
  for Index := 0 to Tree.Problems.Count - 1 do
    Lines.Add('Note: ' + Tree.Problems[Index]);
end;

end.
