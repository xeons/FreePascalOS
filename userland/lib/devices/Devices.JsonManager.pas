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
  The device manager's part of the JSON form (Devices.Json): in a
  device, "kernelId", "statusCode", "binding" (rule, rank and the
  candidates with their outcomes), "links", "history", "created",
  "stateTime", "hotPlugged" and "remembered"; at the top,
  "deviceManager" (generation, the newest event), "drivers" and
  "timeline" (with "eventsLost"). Each is written only when the device
  manager was read, so a tree from the hardware data alone keeps the
  M1 form.
}
unit Devices.JsonManager;

{$mode objfpc}{$H+}

interface

uses
  Json.Values,
  Devices.Model;

procedure PutNodeManagerFields(Node: TDeviceNode; Item: TJsonObject);
procedure ReadNodeManagerFields(Item: TJsonObject; Node: TDeviceNode);
procedure PutTreeManagerFields(Tree: TDeviceTree; Top: TJsonObject);
procedure ReadTreeManagerFields(Top: TJsonObject; Tree: TDeviceTree);
{ One timeline entry. }
function EventToJson(Event: TDeviceEvent): TJsonObject;
function StatusOfKeyText(const Key: string): TDeviceStatus;

implementation

uses
  Devices.Timeline;

function StatusOfKeyText(const Key: string): TDeviceStatus;
var
  Status: TDeviceStatus;
begin
  for Status := Low(TDeviceStatus) to High(TDeviceStatus) do
    if StatusKey(Status) = Key then
      Exit(Status);
  Result := StatusNotKnown;
end;

procedure PutNodeManagerFields(Node: TDeviceNode; Item: TJsonObject);
var
  Binding: TJsonObject;
  Items: TJsonArray;
  Entry: TJsonObject;
  Index: Integer;
begin
  if Node.KernelId = 0 then
    Exit;
  Item.PutInteger('kernelId', Int64(Node.KernelId));
  if Node.KernelName <> '' then
    Item.PutString('kernelName', Node.KernelName);
  Item.PutString('statusCode', Node.StatusCode);
  Item.PutInteger('created', Int64(Node.CreatedTime));
  Item.PutInteger('stateTime', Int64(Node.StateTime));
  if Node.HotPlugged then
    Item.PutBoolean('hotPlugged', True);
  if Node.Remembered then
    Item.PutBoolean('remembered', True);
  Binding := Item.PutObject('binding');
  Binding.PutString('rule', Node.BindingRule);
  Binding.PutString('rank', Node.BindingRank);
  if Node.DriverMode <> '' then
  begin
    Binding.PutString('mode', Node.DriverMode);
    if Node.DriverMode = 'user' then
    begin
      Binding.PutString('relayState', Node.RelayState);
      Binding.PutInteger('hostProcess', Int64(Node.HostProcessId));
      Binding.PutInteger('restarts', Node.DriverRestarts);
      Binding.PutString('grants', Node.GrantKinds);
    end;
  end;
  Items := Binding.PutArray('candidates');
  for Index := 0 to High(Node.Candidates) do
  begin
    Entry := Items.AddObject;
    Entry.PutString('driver', Node.Candidates[Index].Driver);
    Entry.PutString('rule', Node.Candidates[Index].Rule);
    Entry.PutString('rank', Node.Candidates[Index].Rank);
    Entry.PutString('outcome', Node.Candidates[Index].Outcome);
    Entry.PutString('text', Node.Candidates[Index].Text);
  end;
  Items := Item.PutArray('links');
  for Index := 0 to High(Node.Links) do
  begin
    Entry := Items.AddObject;
    Entry.PutString('kind', Node.Links[Index].Kind);
    if Node.Links[Index].Supplier then
      Entry.PutString('direction', 'supplier')
    else
      Entry.PutString('direction', 'consumer');
    Entry.PutString('other', Node.Links[Index].OtherId);
    Entry.PutString('otherName', Node.Links[Index].OtherName);
    Entry.PutString('otherStatus', StatusKey(Node.Links[Index].OtherStatus));
    Entry.PutString('notes', Node.Links[Index].Notes);
  end;
  Items := Item.PutArray('history');
  for Index := 0 to High(Node.History) do
  begin
    Entry := Items.AddObject;
    Entry.PutInteger('time', Int64(Node.History[Index].Time));
    Entry.PutString('status', StatusKey(Node.History[Index].Status));
    Entry.PutString('statusCode', Node.History[Index].StatusCode);
  end;
end;

procedure ReadNodeManagerFields(Item: TJsonObject; Node: TDeviceNode);
var
  Binding: TJsonObject;
  Items: TJsonArray;
  Entry: TJsonObject;
  Index: Integer;
begin
  Node.KernelId := QWord(Item.GetInteger('kernelId'));
  if Node.KernelId = 0 then
    Exit;
  Node.KernelName := Item.GetString('kernelName');
  Node.StatusCode := Item.GetString('statusCode');
  Node.CreatedTime := QWord(Item.GetInteger('created'));
  Node.StateTime := QWord(Item.GetInteger('stateTime'));
  Node.HotPlugged := Item.GetBoolean('hotPlugged');
  Node.Remembered := Item.GetBoolean('remembered');
  Binding := Item.GetObject('binding');
  if Binding <> nil then
  begin
    Node.BindingRule := Binding.GetString('rule');
    Node.BindingRank := Binding.GetString('rank');
    Node.DriverMode := Binding.GetString('mode');
    Node.RelayState := Binding.GetString('relayState');
    Node.HostProcessId := QWord(Binding.GetInteger('hostProcess'));
    Node.DriverRestarts := LongWord(Binding.GetInteger('restarts'));
    Node.GrantKinds := Binding.GetString('grants');
    Items := Binding.GetArray('candidates');
    if Items <> nil then
    begin
      SetLength(Node.Candidates, Items.Count);
      for Index := 0 to Items.Count - 1 do
      begin
        Entry := Items[Index].AsObject;
        Node.Candidates[Index].Driver := Entry.GetString('driver');
        Node.Candidates[Index].Rule := Entry.GetString('rule');
        Node.Candidates[Index].Rank := Entry.GetString('rank');
        Node.Candidates[Index].Outcome := Entry.GetString('outcome');
        Node.Candidates[Index].Text := Entry.GetString('text');
      end;
    end;
  end;
  Items := Item.GetArray('links');
  if Items <> nil then
  begin
    SetLength(Node.Links, Items.Count);
    for Index := 0 to Items.Count - 1 do
    begin
      Entry := Items[Index].AsObject;
      Node.Links[Index].Kind := Entry.GetString('kind');
      Node.Links[Index].Supplier := Entry.GetString('direction') = 'supplier';
      Node.Links[Index].OtherId := Entry.GetString('other');
      Node.Links[Index].OtherName := Entry.GetString('otherName');
      Node.Links[Index].OtherStatus := StatusOfKeyText(Entry.GetString('otherStatus'));
      Node.Links[Index].Notes := Entry.GetString('notes');
    end;
  end;
  Items := Item.GetArray('history');
  if Items <> nil then
  begin
    SetLength(Node.History, Items.Count);
    for Index := 0 to Items.Count - 1 do
    begin
      Entry := Items[Index].AsObject;
      Node.History[Index].Time := QWord(Entry.GetInteger('time'));
      Node.History[Index].Status := StatusOfKeyText(Entry.GetString('status'));
      Node.History[Index].StatusCode := Entry.GetString('statusCode');
    end;
  end;
end;

function EventToJson(Event: TDeviceEvent): TJsonObject;
begin
  Result := TJsonObject.Create;
  Result.PutInteger('sequence', Int64(Event.Sequence));
  Result.PutInteger('time', Int64(Event.Time));
  Result.PutString('device', Event.NodeId);
  if Event.Boot <> 0 then
    Result.PutInteger('boot', Event.Boot);
  Result.PutString('group', EventKindGroupKey(EventKindGroupOf(Event.Kind)));
  Result.PutString('severity', EventSeverityKey(EventSeverityOf(Event)));
  Result.PutInteger('kernelId', Int64(Event.KernelNodeId));
  Result.PutString('kind', Event.Kind);
  Result.PutString('status', StatusKey(Event.Status));
  Result.PutString('statusCode', Event.StatusCode);
  Result.PutString('driver', Event.Driver);
  Result.PutString('text', Event.Text);
end;

procedure PutTreeManagerFields(Tree: TDeviceTree; Top: TJsonObject);
var
  Manager: TJsonObject;
  Items: TJsonArray;
  Entry: TJsonObject;
  Index: Integer;
begin
  if not Tree.HasDeviceManager then
    Exit;
  Manager := Top.PutObject('deviceManager');
  Manager.PutInteger('generation', Int64(Tree.Generation));
  Manager.PutInteger('lastEvent', Int64(Tree.LastEventSequence));
  Items := Top.PutArray('drivers');
  for Index := 0 to High(Tree.Drivers) do
  begin
    Entry := Items.AddObject;
    Entry.PutString('name', Tree.Drivers[Index].Name);
    Entry.PutString('bus', Tree.Drivers[Index].Bus);
    Entry.PutBoolean('disabled', Tree.Drivers[Index].Disabled);
    Entry.PutBoolean('builtIn', Tree.Drivers[Index].BuiltIn);
    Entry.PutInteger('devices', Tree.Drivers[Index].BoundCount);
    Entry.PutInteger('rules', Tree.Drivers[Index].RuleCount);
  end;
  Top.PutInteger('eventsLost', Int64(Tree.EventsLost));
  Items := Top.PutArray('timeline');
  for Index := 0 to Tree.EventCount - 1 do
    Items.Add(EventToJson(Tree.Event(Index)));
end;

procedure ReadTreeManagerFields(Top: TJsonObject; Tree: TDeviceTree);
var
  Manager: TJsonObject;
  Items: TJsonArray;
  Entry: TJsonObject;
  Index: Integer;
  Event: TDeviceEvent;
begin
  Manager := Top.GetObject('deviceManager');
  if Manager = nil then
    Exit;
  Tree.HasDeviceManager := True;
  Tree.Generation := QWord(Manager.GetInteger('generation'));
  Tree.LastEventSequence := QWord(Manager.GetInteger('lastEvent'));
  Items := Top.GetArray('drivers');
  if Items <> nil then
  begin
    SetLength(Tree.Drivers, Items.Count);
    for Index := 0 to Items.Count - 1 do
    begin
      Entry := Items[Index].AsObject;
      Tree.Drivers[Index].Name := Entry.GetString('name');
      Tree.Drivers[Index].Bus := Entry.GetString('bus');
      Tree.Drivers[Index].Disabled := Entry.GetBoolean('disabled');
      Tree.Drivers[Index].BuiltIn := Entry.GetBoolean('builtIn');
      Tree.Drivers[Index].BoundCount := Entry.GetInteger('devices');
      Tree.Drivers[Index].RuleCount := Entry.GetInteger('rules');
    end;
  end;
  Tree.EventsLost := QWord(Top.GetInteger('eventsLost'));
  Items := Top.GetArray('timeline');
  if Items <> nil then
    for Index := 0 to Items.Count - 1 do
    begin
      Entry := Items[Index].AsObject;
      Event := Tree.AddEvent;
      Event.Sequence := QWord(Entry.GetInteger('sequence'));
      Event.Time := QWord(Entry.GetInteger('time'));
      Event.NodeId := Entry.GetString('device');
      Event.KernelNodeId := QWord(Entry.GetInteger('kernelId'));
      Event.Kind := Entry.GetString('kind');
      Event.Status := StatusOfKeyText(Entry.GetString('status'));
      Event.StatusCode := Entry.GetString('statusCode');
      Event.Driver := Entry.GetString('driver');
      Event.Text := Entry.GetString('text');
    end;
end;

end.
