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
  The device tree as JSON (devices --json, the report's devices.json),
  and back (devices diff reads two of them). Format 1, an object with:
  "format" (1), "machine", "source", "root" (read as root),
  "identifiers" ("included" or "placeholders"), "problems" (texts),
  "devices" (objects with "id", "parent", "bus", "groups", "name",
  "nameSource", "location", "status", "statusText", "driver",
  "driverImplied", "identifiers", "properties" (name and value),
  "resources" (kind, start, length, known, text, count) and "details"),
  and "interrupts" (vector, kind, number, processor, level, count and
  owners, each a device's id or a text). With the device manager read
  (M2) the devices and the top carry its fields too (Devices.JsonManager).

  Without identifiers (the default for reports) sensitive properties and
  the details lines that hold serial numbers get placeholders
  (Devices.Placeholders), and details marked sensitive are left out.
}
unit Devices.Json;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Json.Values,
  Devices.Model,
  Devices.Placeholders;

const
  DeviceJsonFormat = 1;

type
  TDeviceJsonOptions = record
    IncludeIdentifiers: Boolean;
    { The details lines (decoded configuration spaces, descriptors). }
    IncludeDetails: Boolean;
  end;

function TreeToJson(Tree: TDeviceTree; constref Options: TDeviceJsonOptions): TJsonObject;
function NodeToJson(Node: TDeviceNode; constref Options: TDeviceJsonOptions; Placeholders: TPlaceholders): TJsonObject;
{ Fills Tree from Value (made by TreeToJson); False if it is not one. }
function TreeFromJson(Value: TJsonValue; Tree: TDeviceTree): Boolean;
function DefaultJsonOptions: TDeviceJsonOptions;

implementation

uses
  Devices.JsonManager;

function DefaultJsonOptions: TDeviceJsonOptions;
begin
  Result.IncludeIdentifiers := True;
  Result.IncludeDetails := True;
end;

function BusKey(Bus: TDeviceBus): string;
begin
  case Bus of
    BusSystem: Result := 'system';
    BusPci: Result := 'pci';
    BusUsb: Result := 'usb';
    BusPlatform: Result := 'acpi';
    BusDeviceTree: Result := 'devicetree';
    BusI2c: Result := 'i2c';
    BusUsb4: Result := 'usb4';
    BusDisplay: Result := 'display';
    BusDeviceFile: Result := 'class';
  else
    Result := 'group';
  end;
end;

function NodeToJson(Node: TDeviceNode; constref Options: TDeviceJsonOptions; Placeholders: TPlaceholders): TJsonObject;
var
  Groups: TJsonArray;
  Items: TJsonArray;
  Item: TJsonObject;
  Group: TDeviceClassGroup;
  Index: Integer;
  Value: string;
  Resource: TDeviceResource;
begin
  Result := TJsonObject.Create;
  Result.PutString('id', Node.Id);
  if Node.Parent <> nil then
    Result.PutString('parent', Node.Parent.Id)
  else
    Result.PutString('parent', Node.ParentId);
  Result.PutString('bus', BusKey(Node.Bus));
  Groups := Result.PutArray('groups');
  for Group in Node.Groups do
    Groups.AddString(GroupKey(Group));
  Result.PutString('name', Node.Name);
  Result.PutString('nameSource', Node.NameSource);
  Result.PutString('location', Node.Location);
  Result.PutString('status', StatusKey(Node.Status));
  Result.PutString('statusText', Node.StatusText);
  Result.PutString('driver', Node.Driver);
  Result.PutBoolean('driverImplied', Node.DriverImplied);
  if Node.IsBus then
    Result.PutBoolean('isBus', True);
  if Node.IsPart then
    Result.PutBoolean('isPart', True);
  if Node.IsHidden then
    Result.PutBoolean('isHidden', True);
  PutNodeManagerFields(Node, Result);
  Items := Result.PutArray('identifiers');
  for Index := 0 to Node.Identifiers.Count - 1 do
    Items.AddString(Node.Identifiers[Index]);
  Items := Result.PutArray('properties');
  for Index := 0 to High(Node.Properties) do
  begin
    Value := Node.Properties[Index].Value;
    if Value = '' then
      Continue;
    if Node.Properties[Index].Sensitive and not Options.IncludeIdentifiers then
    begin
      if Node.Properties[Index].Name = 'Hardware address' then
        Value := Placeholders.Replace('address', LowerCase(Value))
      else
        Value := Placeholders.Replace('serial', Value);
    end;
    Item := Items.AddObject;
    Item.PutString('name', Node.Properties[Index].Name);
    Item.PutString('value', Value);
    if Node.Properties[Index].Sensitive then
      Item.PutBoolean('sensitive', True);
  end;
  Items := Result.PutArray('resources');
  for Index := 0 to Node.ResourceCount - 1 do
  begin
    Resource := Node.Resources[Index];
    Item := Items.AddObject;
    Item.PutString('kind', ResourceKindKey(Resource.Kind));
    Item.PutInteger('start', Int64(Resource.Start));
    Item.PutInteger('length', Int64(Resource.Length));
    Item.PutBoolean('known', Resource.HasAddress);
    Item.PutString('text', Resource.Text);
    if Resource.Count >= 0 then
      Item.PutInteger('count', Resource.Count);
  end;
  if Options.IncludeDetails then
  begin
    Items := Result.PutArray('details');
    if Node.DetailsSensitive and not Options.IncludeIdentifiers then
      Items.AddString('(left out: it holds identifiers of this machine; --include-identifiers keeps it)')
    else
      for Index := 0 to Node.Details.Count - 1 do
        if Options.IncludeIdentifiers then
          Items.AddString(Node.Details[Index])
        else
          Items.AddString(Placeholders.ScrubLine(Node.Details[Index]));
  end;
end;

function TreeToJson(Tree: TDeviceTree; constref Options: TDeviceJsonOptions): TJsonObject;
var
  Placeholders: TPlaceholders;
  Devices: TJsonArray;
  Items: TJsonArray;
  Item: TJsonObject;
  Owner: TJsonObject;
  Index: Integer;
  OwnerIndex: Integer;
  Source: TInterruptSource;
begin
  Placeholders := TPlaceholders.Create;
  try
    Result := TJsonObject.Create;
    Result.PutInteger('format', DeviceJsonFormat);
    Result.PutString('machine', Tree.MachineName);
    Result.PutString('source', Placeholders.ScrubLine(Tree.SourceName));
    Result.PutBoolean('root', Tree.ReadAsRoot);
    if Options.IncludeIdentifiers then
      Result.PutString('identifiers', 'included')
    else
      Result.PutString('identifiers', 'placeholders');
    Items := Result.PutArray('problems');
    for Index := 0 to Tree.Problems.Count - 1 do
      Items.AddString(Tree.Problems[Index]);
    Devices := Result.PutArray('devices');
    for Index := 0 to Tree.Count - 1 do
      Devices.Add(NodeToJson(Tree[Index], Options, Placeholders));
    Items := Result.PutArray('interrupts');
    for Index := 0 to Tree.InterruptCount - 1 do
    begin
      Source := Tree.Interrupts[Index];
      Item := Items.AddObject;
      Item.PutInteger('vector', Source.Vector);
      Item.PutString('kind', Source.KindText);
      Item.PutInteger('number', Source.Number);
      Item.PutInteger('processor', Source.TargetProcessor);
      Item.PutBoolean('level', Source.LevelTriggered);
      Item.PutInteger('count', Int64(Source.Count));
      with Item.PutArray('owners') do
        for OwnerIndex := 0 to High(Source.Owners) do
        begin
          Owner := AddObject;
          if Source.Owners[OwnerIndex].Node <> nil then
            Owner.PutString('device', Source.Owners[OwnerIndex].Node.Id);
          Owner.PutString('text', Source.Owners[OwnerIndex].Text);
        end;
    end;
    PutTreeManagerFields(Tree, Result);
  finally
    Placeholders.Free;
  end;
end;

function BusOfKey(const Key: string): TDeviceBus;
var
  Bus: TDeviceBus;
begin
  for Bus := Low(TDeviceBus) to High(TDeviceBus) do
    if BusKey(Bus) = Key then
      Exit(Bus);
  Result := BusGroup;
end;

function StatusOfKey(const Key: string): TDeviceStatus;
begin
  Result := StatusOfKeyText(Key);
end;

function ResourceOfKey(const Key: string): TDeviceResourceKind;
var
  Kind: TDeviceResourceKind;
begin
  for Kind := Low(TDeviceResourceKind) to High(TDeviceResourceKind) do
    if ResourceKindKey(Kind) = Key then
      Exit(Kind);
  Result := ResourceMemory;
end;

procedure ReadNode(Item: TJsonObject; Tree: TDeviceTree);
var
  Node: TDeviceNode;
  Items: TJsonArray;
  Index: Integer;
  Group: TDeviceClassGroup;
  Entry: TJsonObject;
  Resource: TDeviceResource;
begin
  if Item.GetString('id') = RootNodeId then
    Node := Tree.Root
  else
  begin
    Node := TDeviceNode.Create(Item.GetString('id'), BusOfKey(Item.GetString('bus')));
    Node.ParentId := Item.GetString('parent');
  end;
  Node.Name := Item.GetString('name');
  Node.NameSource := Item.GetString('nameSource');
  Node.Location := Item.GetString('location');
  Node.Status := StatusOfKey(Item.GetString('status'));
  Node.StatusText := Item.GetString('statusText');
  Node.Driver := Item.GetString('driver');
  Node.DriverImplied := Item.GetBoolean('driverImplied');
  Node.IsBus := Item.GetBoolean('isBus');
  Node.IsPart := Item.GetBoolean('isPart');
  Node.IsHidden := Item.GetBoolean('isHidden');
  ReadNodeManagerFields(Item, Node);
  Items := Item.GetArray('groups');
  if Items <> nil then
  begin
    Node.Groups := [];
    for Index := 0 to Items.Count - 1 do
      for Group := Low(TDeviceClassGroup) to High(TDeviceClassGroup) do
        if GroupKey(Group) = Items[Index].AsString then
          Include(Node.Groups, Group);
  end;
  Items := Item.GetArray('identifiers');
  if Items <> nil then
    for Index := 0 to Items.Count - 1 do
      Node.Identifiers.Add(Items[Index].AsString);
  Items := Item.GetArray('properties');
  if Items <> nil then
    for Index := 0 to Items.Count - 1 do
    begin
      Entry := Items[Index].AsObject;
      Node.AddProperty(Entry.GetString('name'), Entry.GetString('value'), Entry.GetBoolean('sensitive'));
    end;
  Items := Item.GetArray('resources');
  if Items <> nil then
    for Index := 0 to Items.Count - 1 do
    begin
      Entry := Items[Index].AsObject;
      Resource := Node.AddResource(ResourceOfKey(Entry.GetString('kind')), QWord(Entry.GetInteger('start')),
        QWord(Entry.GetInteger('length')), Entry.GetBoolean('known'), '');
      Resource.FixedText := Entry.GetString('text');
      Resource.Count := Entry.GetInteger('count', -1);
    end;
  Items := Item.GetArray('details');
  if Items <> nil then
    for Index := 0 to Items.Count - 1 do
      Node.Details.Add(Items[Index].AsString);
  if Node <> Tree.Root then
    Tree.Add(Node);
end;

function TreeFromJson(Value: TJsonValue; Tree: TDeviceTree): Boolean;
var
  Top: TJsonObject;
  Devices: TJsonArray;
  Items: TJsonArray;
  Index: Integer;
begin
  Result := False;
  if (Value = nil) or not Value.IsObject then
    Exit;
  Top := Value.AsObject;
  if Top.GetInteger('format') <> DeviceJsonFormat then
    Exit;
  Devices := Top.GetArray('devices');
  if Devices = nil then
    Exit;
  Tree.Clear;
  Tree.MachineName := Top.GetString('machine');
  Tree.SourceName := Top.GetString('source');
  Tree.ReadAsRoot := Top.GetBoolean('root');
  Items := Top.GetArray('problems');
  if Items <> nil then
    for Index := 0 to Items.Count - 1 do
      Tree.Problems.Add(Items[Index].AsString);
  for Index := 0 to Devices.Count - 1 do
    if Devices[Index].IsObject then
      ReadNode(Devices[Index].AsObject, Tree);
  ReadTreeManagerFields(Top, Tree);
  Tree.Link;
  Result := True;
end;

end.
