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
  devices drivers health (driver-framework-device-manager.md, the
  commands; driver-framework-recovery.md, "Health reporters"): the
  drivers' health reporters, devlink health's counterpart: each one's
  state, errors, recoveries and dump; and, by hand, a reporter's
  diagnose, its dump, its recovery, clearing its dump (as devlink health
  diagnose, dump show, recover, dump clear); and the dumps the driver
  service saved as files (Devices.HealthDumps: "dumps REPORTER" lists
  them and shows the newest).
}
unit DevicesCommand.Health;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model,
  Devices.Source;

{ Node's reporters (nil: every device's). }
procedure ShowHealthReporters(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode; AsJson: Boolean);
{ Verb is diagnose, dump, recover, clear or dumps (the saved files). }
procedure RunHealthAction(Source: TDeviceSource; Node: TDeviceNode; const Verb, Reporter: string; AsJson: Boolean);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Json.Values,
  Util.Messages,
  Devices.ManagerReader,
  Devices.HealthDumps,
  DevicesCommand.Manager;

function Text(const Chars: array of Char): string;
begin
  Result := StrPas(PChar(@Chars[0]));
end;

procedure NeedManager(Source: TDeviceSource);
begin
  if (Source = nil) or (Source.DeviceManager = nil) then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
end;

function NodeIdOf(Node: TDeviceNode): QWord;
begin
  Result := 0;
  if Node = nil then
    Exit;
  if Node.KernelId = 0 then
    Fail(1, Format('%s has no device manager node', [Node.Id]));
  Result := Node.KernelId;
end;

function FlagsText(Flags: LongWord): string;
begin
  if (Flags and DeviceHealthActive) = 0 then
    Result := 'inactive'
  else if (Flags and DeviceHealthInError) <> 0 then
    Result := 'error'
  else
    Result := 'healthy';
  if (Flags and DeviceHealthDumpHeld) <> 0 then
    Result := Result + ', dump held';
end;

function SecondsText(Milliseconds: QWord): string;
begin
  if Milliseconds = 0 then
    Result := '-'
  else
    Result := Format('%d.%.3d s', [Milliseconds div 1000, Milliseconds mod 1000]);
end;

procedure ShowHealthReporters(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode; AsJson: Boolean);
var
  List: TAbiHealthReporterList;
  Error: LongInt;
  Index: Integer;
  Total: Integer;
  Summary: ^TAbiHealthReporterSummary;
  Items: TJsonArray;
  Item: TJsonObject;
  Location: string;
  Found: TDeviceNode;
  Saved: THealthDumpFiles;
  Paths: TJsonArray;
  Place: Integer;
begin
  NeedManager(Source);
  Items := nil;
  if AsJson then
    Items := TJsonArray.Create;
  if not AsJson then
    WriteLn(Format('%-24s %-10s %-20s %8s %10s %11s %5s  %s', ['DEVICE', 'REPORTER', 'STATE', 'ERRORS',
      'RECOVERIES', 'ESCALATIONS', 'DUMPS', 'LAST RECOVERY']));
  FillChar(List, SizeOf(List), 0);
  List.NodeId := NodeIdOf(Node);
  Total := 0;
  repeat
    Error := Source.DeviceManager.Control(ControlDevicesListHealthReporters, List, SizeOf(List));
    if Error <> ErrorNone then
      FailWithError(1, Error, 'the device manager did not list its health reporters');
    for Index := 0 to Integer(List.Count) - 1 do
    begin
      Summary := @List.Reporters[Index];
      Location := Format('node %d', [Summary^.NodeId]);
      Found := Tree.FindKernelNode(Summary^.NodeId);
      Saved := nil;
      if Found <> nil then
      begin
        Location := Found.Id;
        Saved := ListHealthDumps(DefaultHealthDumpFolder, HealthDumpDeviceId(Found), Text(Summary^.Name));
      end;
      if AsJson then
      begin
        Item := TJsonObject.Create;
        Item.PutString('device', Location);
        Item.PutInteger('node', Int64(Summary^.NodeId));
        Item.PutString('reporter', Text(Summary^.Name));
        Item.PutString('state', FlagsText(Summary^.Flags));
        Item.PutBoolean('active', (Summary^.Flags and DeviceHealthActive) <> 0);
        Item.PutBoolean('dumpHeld', (Summary^.Flags and DeviceHealthDumpHeld) <> 0);
        Item.PutBoolean('canDiagnose', (Summary^.Flags and DeviceHealthCanDiagnose) <> 0);
        Item.PutBoolean('canDump', (Summary^.Flags and DeviceHealthCanDump) <> 0);
        Item.PutBoolean('canRecover', (Summary^.Flags and DeviceHealthCanRecover) <> 0);
        Item.PutBoolean('autoRecover', (Summary^.Flags and DeviceHealthAutoRecover) <> 0);
        Item.PutInteger('errors', Int64(Summary^.Errors));
        Item.PutInteger('recoveries', Int64(Summary^.Recoveries));
        Item.PutInteger('escalations', Int64(Summary^.Escalations));
        Item.PutInteger('lastRecoveryMilliseconds', Int64(Summary^.LastRecoveryTime));
        Item.PutInteger('dumpMilliseconds', Int64(Summary^.DumpTime));
        Item.PutInteger('graceMilliseconds', Int64(Summary^.GraceMilliseconds));
        Paths := TJsonArray.Create;
        for Place := 0 to High(Saved) do
          Paths.AddString(Saved[Place].Path);
        Item.Put('dumps', Paths);
        Items.Add(Item);
      end
      else
        WriteLn(Format('%-24s %-10s %-20s %8d %10d %11d %5d  %s', [Location, Text(Summary^.Name),
          FlagsText(Summary^.Flags), Summary^.Errors, Summary^.Recoveries, Summary^.Escalations,
          Length(Saved), SecondsText(Summary^.LastRecoveryTime)]));
      Inc(Total);
    end;
    List.AfterIndex := List.Next;
  until List.More = 0;
  if AsJson then
  begin
    WriteLn(Items.ToPrettyJson);
    Items.Free;
  end
  else if Total = 0 then
    WriteLn('(no health reporters)');
end;

{ The dumps saved of Node's Reporter, newest first, and the newest's
  text. }
procedure ShowSavedDumps(Node: TDeviceNode; const Reporter: string; AsJson: Boolean);
var
  Saved: THealthDumpFiles;
  Index: Integer;
  Json: TJsonObject;
  Paths: TJsonArray;
begin
  Saved := ListHealthDumps(DefaultHealthDumpFolder, HealthDumpDeviceId(Node), Reporter);
  if AsJson then
  begin
    Json := TJsonObject.Create;
    Json.PutString('device', Node.Id);
    Json.PutString('reporter', Reporter);
    Paths := TJsonArray.Create;
    for Index := 0 to High(Saved) do
      Paths.AddString(Saved[Index].Path);
    Json.Put('dumps', Paths);
    if Length(Saved) > 0 then
      Json.PutString('newest', ReadHealthDump(Saved[0].Path));
    WriteLn(Json.ToPrettyJson);
    Json.Free;
    Exit;
  end;
  if Length(Saved) = 0 then
  begin
    WriteLn(Format('%s %s: no dumps saved in %s', [Node.Id, Reporter, DefaultHealthDumpFolder]));
    Exit;
  end;
  for Index := 0 to High(Saved) do
    WriteLn(Format('%s  %d bytes', [Saved[Index].Path, Saved[Index].Size]));
  WriteLn;
  Write(ReadHealthDump(Saved[0].Path));
end;

procedure RunHealthAction(Source: TDeviceSource; Node: TDeviceNode; const Verb, Reporter: string; AsJson: Boolean);
var
  Action: TAbiHealthAction;
  Error: LongInt;
  Json: TJsonObject;
begin
  if Verb = 'dumps' then
  begin
    ShowSavedDumps(Node, Reporter, AsJson);
    Exit;
  end;
  NeedManager(Source);
  FillChar(Action, SizeOf(Action), 0);
  if Verb = 'diagnose' then
    Action.Action := DeviceHealthDiagnose
  else if Verb = 'dump' then
    Action.Action := DeviceHealthDump
  else if Verb = 'recover' then
    Action.Action := DeviceHealthRecover
  else if Verb = 'clear' then
    Action.Action := DeviceHealthClearDump
  else
    Fail(1, Format('''%s'': drivers health takes diagnose, dump, recover, clear or dumps', [Verb]));
  Action.NodeId := NodeIdOf(Node);
  StrPLCopy(PChar(@Action.Name[0]), Reporter, SizeOf(Action.Name) - 1);
  Error := Source.DeviceManager.Control(ControlDevicesHealthAction, Action, SizeOf(Action));
  if Error = ErrorNotPermitted then
    Fail(ExitRefused, Format('drivers health %s is root''s (su -c "devices ...")', [Verb]));
  if Error = ErrorNotFound then
    Fail(1, Format('%s has no health reporter ''%s''', [Node.Id, Reporter]));
  if Error <> ErrorNone then
    FailWithError(1, Error, 'the device manager did not take the health action');
  if AsJson then
  begin
    Json := TJsonObject.Create;
    Json.PutString('device', Node.Id);
    Json.PutString('reporter', Reporter);
    Json.PutString('action', Verb);
    Json.PutBoolean('done', Action.Done <> 0);
    Json.PutString('text', Text(Action.Text));
    WriteLn(Json.ToPrettyJson);
    Json.Free;
  end
  else
  begin
    if Action.Done <> 0 then
      WriteLn(Format('%s %s %s: done', [Node.Id, Reporter, Verb]))
    else
      WriteLn(Format('%s %s %s: not done', [Node.Id, Reporter, Verb]));
    if Action.Text[0] <> #0 then
      WriteLn(Text(Action.Text));
  end;
  if Action.Done = 0 then
    Halt(1);
end;

end.
