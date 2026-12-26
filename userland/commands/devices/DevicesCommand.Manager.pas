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
  The devices command's device manager subcommands (/dev/devices, M2):
  info, why, timeline, events (watch), drivers, driver and rescan; and
  how a device is named on the command line (its identifier, the
  device manager's number, or an identifier such as 8086:2725 that only
  one device has).
}
unit DevicesCommand.Manager;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model,
  Devices.Source;

const
  { Exit status of an action the system refused (not root). }
  ExitRefused = 3;

{ The device Text names, or nil. }
function ResolveDevice(Tree: TDeviceTree; const Text: string): TDeviceNode;
procedure ShowSnapshotInfo(Tree: TDeviceTree);
procedure ShowWhy(Node: TDeviceNode);
procedure ShowTimeline(Tree: TDeviceTree; const NodeId: string; AsJson: Boolean);
procedure ShowDrivers(Tree: TDeviceTree; AsJson: Boolean);
procedure ShowDriverRules(Source: TDeviceSource; const DriverName: string);
{ Prints the device manager's events as they come for Seconds (0: until
  ended), re-reading Tree when it goes stale or events were lost. }
procedure WatchEvents(Source: TDeviceSource; Tree: TDeviceTree; Seconds: Integer; const NodeId: string);
procedure RescanBuses(Source: TDeviceSource);

implementation

uses
  Classes,
  SysUtils,
  Contnrs,
  Abi.SystemCalls,
  Json.Values,
  Util.Messages,
  Devices.ManagerReader,
  Devices.ManagerTexts,
  Devices.ManagerOutput,
  Devices.EventStream,
  Devices.JsonManager,
  Sys.DriverBootState;

const
  WaitSliceMilliseconds = 500;

function ResolveDevice(Tree: TDeviceTree; const Text: string): TDeviceNode;
var
  Number: QWord;
  Index: Integer;
  Match: TDeviceNode;
  Wanted: string;
begin
  Result := Tree.Find(Text);
  if Result <> nil then
    Exit;
  Wanted := Text;
  if Copy(Wanted, 1, 1) = '#' then
    Delete(Wanted, 1, 1);
  if TryStrToQWord(Wanted, Number) then
    Exit(Tree.FindKernelNode(Number));
  Match := nil;
  Wanted := LowerCase(Text);
  for Index := 0 to Tree.Count - 1 do
    if (Tree[Index].Identifiers.IndexOf(Wanted) >= 0) or (LowerCase(Tree[Index].Name) = Wanted) or
       (Tree[Index].Id = 'dev/' + Text) or (Tree[Index].Id = 'net/' + Text) or
       ((Tree[Index].KernelName <> '') and ((Tree[Index].KernelName = Text) or
       (Copy(Tree[Index].KernelName, Pos('/', Tree[Index].KernelName) + 1, MaxInt) = Text))) then
    begin
      if (Match <> nil) and not Tree[Index].Remembered then
        Exit(nil);
      if (Match = nil) or Match.Remembered then
        Match := Tree[Index];
    end;
  Result := Match;
end;

procedure NeedDeviceManager(Tree: TDeviceTree);
begin
  if not Tree.HasDeviceManager then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
end;

procedure ShowSnapshotInfo(Tree: TDeviceTree);
var
  Index: Integer;
  Nodes: Integer;
begin
  NeedDeviceManager(Tree);
  Nodes := 0;
  for Index := 0 to Tree.Count - 1 do
    if Tree[Index].KernelId <> 0 then
      Inc(Nodes);
  WriteLn(Format('generation %d, %d nodes, %d drivers, last event %d', [Tree.Generation, Nodes,
    Length(Tree.Drivers), Tree.LastEventSequence]));
  Write(DriverBootNotice(ReadDriverBootState));
end;

procedure ShowWhy(Node: TDeviceNode);
var
  Lines: TStringList;
  Line: string;
begin
  Lines := TStringList.Create;
  try
    Lines.Add(Format('%s %s  [%s]', [StatusMark(Node.Status), Node.Name, Node.Id]));
    WriteWhyDriver(Node, Lines, '  ');
    if AssemblyWaitText(Node) <> '' then
      Lines.Add('  ' + AssemblyWaitText(Node));
    if Node.Assembly.Kind = 'subfunction' then
      Lines.Add(Format('  a function of #%d: made by its driver, stopped before it', [Node.Assembly.ParentKernelId]));
    if Length(Node.Links) > 0 then
    begin
      Lines.Add('  Links:');
      WriteLinks(Node, Lines, '    ');
    end;
    for Line in Lines do
      WriteLn(Line);
  finally
    Lines.Free;
  end;
end;

procedure ShowTimeline(Tree: TDeviceTree; const NodeId: string; AsJson: Boolean);
var
  Lines: TStringList;
  Line: string;
  Items: TJsonArray;
  Index: Integer;
begin
  NeedDeviceManager(Tree);
  if AsJson then
  begin
    Items := TJsonArray.Create;
    try
      for Index := 0 to Tree.EventCount - 1 do
        if EventConcerns(Tree, Tree.Event(Index), NodeId) then
          Items.Add(EventToJson(Tree.Event(Index)));
      WriteLn(Items.ToPrettyJson);
    finally
      Items.Free;
    end;
    Exit;
  end;
  Lines := TStringList.Create;
  try
    WriteTimeline(Tree, NodeId, Lines);
    for Line in Lines do
      WriteLn(Line);
  finally
    Lines.Free;
  end;
end;

procedure ShowDrivers(Tree: TDeviceTree; AsJson: Boolean);
var
  Lines: TStringList;
  Line: string;
  Items: TJsonArray;
  Item: TJsonObject;
  Index: Integer;
begin
  NeedDeviceManager(Tree);
  if AsJson then
  begin
    Items := TJsonArray.Create;
    try
      for Index := 0 to High(Tree.Drivers) do
      begin
        Item := Items.AddObject;
        Item.PutString('name', Tree.Drivers[Index].Name);
        Item.PutString('bus', Tree.Drivers[Index].Bus);
        Item.PutBoolean('disabled', Tree.Drivers[Index].Disabled);
        Item.PutInteger('devices', Tree.Drivers[Index].BoundCount);
        Item.PutInteger('rules', Tree.Drivers[Index].RuleCount);
      end;
      WriteLn(Items.ToPrettyJson);
    finally
      Items.Free;
    end;
    Exit;
  end;
  Lines := TStringList.Create;
  try
    WriteDriverList(Tree, Lines);
    for Line in Lines do
      WriteLn(Line);
  finally
    Lines.Free;
  end;
end;

procedure ShowDriverRules(Source: TDeviceSource; const DriverName: string);
var
  Matches: TAbiDeviceDriverMatches;
  Index: Integer;
begin
  if Source.DeviceManager = nil then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
  Matches := Default(TAbiDeviceDriverMatches);
  SetFieldText(Matches.Name, DriverName);
  if Source.DeviceManager.Control(ControlDevicesDescribeDriver, Matches, SizeOf(Matches)) <> ErrorNone then
    Fail(1, Format('no driver ''%s'' (devices drivers lists them)', [DriverName]));
  if (Matches.Flags and DeviceDriverDisabled) <> 0 then
    WriteLn(DriverName + ': disabled (driver.disable=)')
  else
    WriteLn(DriverName + ':');
  for Index := 0 to Integer(Matches.Count) - 1 do
    if Index <= High(Matches.Matches) then
      WriteLn(Format('  %s (%s)', [FieldText(Matches.Matches[Index].Rule), DeviceRankText(Matches.Matches[Index].Rank)]));
end;

procedure Print(const Text: string);
begin
  WriteLn(Text);
  Flush(Output);
end;

procedure WatchEvents(Source: TDeviceSource; Tree: TDeviceTree; Seconds: Integer; const NodeId: string);
var
  Follower: TDeviceEventFollower;
  Events: TObjectList;
  Outcome: TDeviceFollowResult;
  Deadline: QWord;
  Now: QWord;
  Slice: Int64;
  Index: Integer;
  Event: TDeviceEvent;
  Node: TDeviceNode;
begin
  if Source.DeviceManager = nil then
    Fail(1, 'the kernel has no device manager (/dev/devices) to follow');
  Follower := TDeviceEventFollower.Create(Source.DeviceManager);
  Events := TObjectList.Create(True);
  try
    Print(Format('watching device events (generation %d)', [Tree.Generation]));
    Deadline := GetTickCount64 + QWord(Seconds) * 1000;
    repeat
      Events.Clear;
      Outcome := Follower.Poll(Tree, Events);
      if Outcome.Stale then
        Source.ReadTree(Tree);
      for Index := 0 to Events.Count - 1 do
      begin
        Event := TDeviceEvent(Events[Index]);
        if Event.Kind = 'events-lost' then
        begin
          Print('events lost: the queue was full; reading the devices again');
          Continue;
        end;
        Node := Tree.FindKernelNode(Event.KernelNodeId);
        if Node <> nil then
          Event.NodeId := Node.Id;
        if (NodeId = '') or EventConcerns(Tree, Event, NodeId) then
          Print(EventLine(Event));
      end;
      if Outcome.Lost then
        Print(Format('read again at generation %d', [Tree.Generation]));
      if Outcome.Count > 0 then
        Continue;
      Now := GetTickCount64;
      if (Seconds > 0) and (Now >= Deadline) then
        Break;
      Slice := WaitSliceMilliseconds;
      if (Seconds > 0) and (Int64(Deadline - Now) < Slice) then
        Slice := Deadline - Now;
      Source.DeviceManager.WaitForEvents(Slice);
    until False;
  finally
    Events.Free;
    Follower.Free;
  end;
end;

procedure RescanBuses(Source: TDeviceSource);
var
  Arrived: Int64;
  Error: LongInt;
begin
  if Source.DeviceManager = nil then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
  Error := Source.DeviceManager.Rescan(0, Arrived);
  if Error = ErrorNotPermitted then
    Fail(ExitRefused, 'rescanning is root''s (su -c "devices rescan")');
  if Error <> ErrorNone then
    FailWithError(1, Error, 'cannot rescan');
  WriteLn(Format('rescanned: %d functions arrived', [Arrived]));
end;

end.
