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
  The devices command's actions (migration phase 3, M3:
  docs/architecture/stop-and-start.md): unbind, bind, rebind, restart
  and cycle a device's driver, and reset a device around a restart of
  its driver (recovery, phase 9: driver-framework-recovery.md). Each first shows what the action affects
  (the kernel computes it: the devices that stop with it through the
  tree and the dependency links, who uses their disks, volumes and
  network interfaces, and a severity), then does it: at once for none
  or a notice, after asking (or with --yes) for a warning, only with
  --force for the system volume's disk; never for a driver that cannot
  stop yet.
}
unit DevicesCommand.Actions;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Devices.Model,
  Devices.Source;

type
  TDeviceActionOptions = record
    DryRun: Boolean;
    Yes: Boolean;
    Force: Boolean;
    AsJson: Boolean;
    { cycle: how many restarts. }
    Cycles: LongWord;
    { bind, rebind: the driver (empty: the device manager's choice). }
    Driver: string;
    { reset: --kind (flr, port, bus, none; empty: flr). }
    ResetKind: string;
    { bind --always: kept as an override for the next boots. }
    Always: Boolean;
    { --keep: a provisional action kept without waiting for Enter. }
    Keep: Boolean;
  end;

{ Command is unbind, bind, rebind, restart, cycle, reset or eject. }
procedure RunDeviceActionCommand(Source: TDeviceSource; Node: TDeviceNode; const Command: string;
  constref Options: TDeviceActionOptions);
{ The impact a dry run gave, as lines. }
procedure PrintImpact(constref Action: TAbiDeviceAction; const Command: string);
{ Asks on the terminal; True for y or yes. }
function Ask(const Question: string): Boolean;
{ drivers check NAME cycle=N: cycles every device NAME drives. }
procedure CycleDriverDevices(Source: TDeviceSource; Tree: TDeviceTree; const DriverName: string;
  constref Options: TDeviceActionOptions);

implementation

uses
  Classes,
  SysUtils,
  Json.Values,
  Util.Messages,
  Devices.ManagerReader,
  Devices.ManagerTexts,
  Sys.SafeRemoval,
  DevicesCommand.Manager;

{$include PendingManagerAbi.inc}

{ --kind: the design's names (driver-framework-device-manager.md):
  flr, a PCI function's reset (pci_reset_function's choice of FLR and
  the rest); port, a USB device's port reset, the same request; bus, the
  bridge's secondary bus reset; none, a restart alone. power is not
  there yet (no D3cold cycle in the ladder). }
function ResetKindOf(const Kind: string): LongWord;
begin
  Result := DeviceResetFunction;
  if (Kind = '') or (Kind = 'flr') or (Kind = 'function') or (Kind = 'port') then
    Result := DeviceResetFunction
  else if Kind = 'bus' then
    Result := DeviceResetBus
  else if Kind = 'none' then
    Result := DeviceResetNone
  else if Kind = 'power' then
    Fail(ExitRefused, 'reset --kind=power: a power cycle is not in the recovery ladder yet')
  else
    Fail(1, Format('''%s'' is not a reset kind (flr, port, bus, none)', [Kind]));
end;

function ActionOf(const Command: string): LongWord;
begin
  if Command = 'unbind' then
    Result := DeviceActionUnbind
  else if Command = 'bind' then
    Result := DeviceActionBind
  else if Command = 'rebind' then
    Result := DeviceActionRebind
  else if Command = 'restart' then
    Result := DeviceActionRestart
  else if Command = 'reset' then
    Result := DeviceActionReset
  else if Command = 'eject' then
    Result := DeviceActionEject
  else
    Result := DeviceActionCycle;
end;

function SeverityText(Severity: LongWord): string;
begin
  case Severity of
    DeviceImpactNone: Result := 'none';
    DeviceImpactNotice: Result := 'notice';
    DeviceImpactWarning: Result := 'warning';
    DeviceImpactForcedOnly: Result := 'only with --force';
  else
    Result := 'refused';
  end;
end;

function RelationText(Relation: LongWord): string;
begin
  case Relation of
    DeviceAffectedTarget: Result := 'the device';
    DeviceAffectedChild: Result := 'below it';
    DeviceAffectedConsumer: Result := 'depends on it';
  else
    Result := '';
  end;
end;

function UserKindText(Kind: LongWord): string;
begin
  case Kind of
    DeviceUserOpenFiles: Result := 'open';
    DeviceUserMountedVolume: Result := 'volume';
    DeviceUserSystemVolume: Result := 'system volume';
    DeviceUserNetworkInterface: Result := 'network interface';
    DeviceUserAudioStream: Result := 'audio';
    DeviceUserInputDevice: Result := 'input';
  else
    Result := 'user';
  end;
end;

function EffectText(Effect: LongWord): string;
begin
  case Effect of
    DeviceUserHeld: Result := 'waits for the driver to come back';
    DeviceUserFailed: Result := 'fails until a driver is bound again';
    DeviceUserRemoved: Result := 'goes away and comes back as new';
  else
    Result := '';
  end;
end;

function Text(const Chars: array of Char): string;
begin
  Result := StrPas(PChar(@Chars[0]));
end;

procedure PrintImpact(constref Action: TAbiDeviceAction; const Command: string);
var
  Index: Integer;
  Affected: string;
begin
  WriteLn(Format('%s: %s', [Command, SeverityText(Action.Severity)]));
  for Index := 0 to Integer(Action.AffectedCount) - 1 do
  begin
    Affected := Format('  %-14s %s', [RelationText(Action.Affected[Index].Relation),
      Text(Action.Affected[Index].Location)]);
    if Action.Affected[Index].Driver[0] <> #0 then
      Affected := Affected + ' (' + Text(Action.Affected[Index].Driver) + ')';
    Affected := Affected + ', ' + DeviceStateText(Action.Affected[Index].State);
    if Action.Affected[Index].CanStop = 0 then
      Affected := Affected + ', cannot stop yet';
    WriteLn(Affected);
  end;
  for Index := 0 to Integer(Action.UserCount) - 1 do
    WriteLn(Format('  %-14s %s: %s', [UserKindText(Action.Users[Index].Kind), Text(Action.Users[Index].Text),
      EffectText(Action.Users[Index].Effect)]));
  if Action.Reason[0] <> #0 then
    WriteLn('  ' + Text(Action.Reason));
end;

function ActionJson(constref Action: TAbiDeviceAction; const Command: string): TJsonObject;
var
  Items: TJsonArray;
  Item: TJsonObject;
  Index: Integer;
begin
  Result := TJsonObject.Create;
  Result.PutString('action', Command);
  Result.PutInteger('node', Int64(Action.NodeId));
  Result.PutString('severity', SeverityText(Action.Severity));
  Result.PutBoolean('done', Action.Done <> 0);
  Result.PutInteger('cycles', Int64(Action.Cycles));
  Result.PutInteger('leaks', Int64(Action.Leaks));
  Result.PutString('reason', Text(Action.Reason));
  Items := TJsonArray.Create;
  for Index := 0 to Integer(Action.AffectedCount) - 1 do
  begin
    Item := TJsonObject.Create;
    Item.PutInteger('node', Int64(Action.Affected[Index].NodeId));
    Item.PutString('relation', RelationText(Action.Affected[Index].Relation));
    Item.PutString('location', Text(Action.Affected[Index].Location));
    Item.PutString('driver', Text(Action.Affected[Index].Driver));
    Item.PutString('state', DeviceStateText(Action.Affected[Index].State));
    Item.PutBoolean('canStop', Action.Affected[Index].CanStop <> 0);
    Items.Add(Item);
  end;
  Result.Put('affected', Items);
  Items := TJsonArray.Create;
  for Index := 0 to Integer(Action.UserCount) - 1 do
  begin
    Item := TJsonObject.Create;
    Item.PutString('kind', UserKindText(Action.Users[Index].Kind));
    Item.PutString('name', Text(Action.Users[Index].Name));
    Item.PutString('text', Text(Action.Users[Index].Text));
    Item.PutString('effect', EffectText(Action.Users[Index].Effect));
    Items.Add(Item);
  end;
  Result.Put('users', Items);
end;

function Ask(const Question: string): Boolean;
var
  Answer: string;
begin
  Write(Question + ' [y/N] ');
  Answer := '';
  if not Eof(Input) then
    ReadLn(Answer);
  Result := (Answer = 'y') or (Answer = 'Y') or (Answer = 'yes');
end;

procedure Send(Source: TDeviceSource; var Action: TAbiDeviceAction);
var
  Error: LongInt;
begin
  Error := Source.DeviceManager.Control(ControlDevicesAction, Action, SizeOf(Action));
  if Error = ErrorNotPermitted then
    Fail(ExitRefused, 'acting on a device is root''s (su -c "devices ...")');
  if Error = ErrorNotFound then
    Fail(1, 'no such device or driver');
  if Error <> ErrorNone then
    FailWithError(1, Error, 'the device manager did not take the action');
end;

{ The action on Node; True if it was done. Fails (exits) on refusal. }
function Act(Source: TDeviceSource; NodeId: QWord; const Command: string; constref Options: TDeviceActionOptions;
  Quiet: Boolean): Boolean;
var
  Action: TAbiDeviceAction;
  Json: TJsonObject;
  Volumes: TStringList;
  Unmounted: TStringList;
  Why: string;
  Line: string;
begin
  FillChar(Action, SizeOf(Action), 0);
  Action.NodeId := NodeId;
  Action.Action := ActionOf(Command);
  Action.Count := Options.Cycles;
  if Action.Action = DeviceActionReset then
    Action.ResetKind := ResetKindOf(Options.ResetKind);
  if Options.Driver <> '' then
    StrPLCopy(PChar(@Action.Driver[0]), Options.Driver, SizeOf(Action.Driver) - 1);
  Action.Flags := DeviceActionDryRun;
  Send(Source, Action);
  { Eject: the volumes mounted from its disks are unmounted first (asked
    for, as a warning is), then the impact is read again. }
  if (Action.Action = DeviceActionEject) and not Options.DryRun and (Action.Severity = DeviceImpactRefused) then
  begin
    Volumes := MountedVolumesOf(Action);
    try
      if Volumes.Count > 0 then
      begin
        if not Quiet and not Options.AsJson then
          PrintImpact(Action, Command);
        if not Options.Yes and not Options.Force and
           not Ask(Format('Unmount %s and eject?', [StringReplace(Trim(Volumes.Text), LineEnding, ', ',
           [rfReplaceAll])])) then
          Fail(ExitRefused, 'not done');
        Unmounted := TStringList.Create;
        try
          Why := UnmountVolumesForRemoval(Action, Unmounted);
          for Line in Unmounted do
            WriteLn('unmounted ' + Line);
          if Why <> '' then
            Fail(ExitRefused, 'refused: ' + Why);
        finally
          Unmounted.Free;
        end;
        Action.Flags := DeviceActionDryRun;
        Send(Source, Action);
      end;
    finally
      Volumes.Free;
    end;
  end;
  if Options.DryRun then
  begin
    if Options.AsJson then
    begin
      Json := ActionJson(Action, Command);
      WriteLn(Json.ToPrettyJson);
      Json.Free;
    end
    else
      PrintImpact(Action, Command);
    Exit(False);
  end;
  if not Quiet and not Options.AsJson then
    PrintImpact(Action, Command);
  if Action.Severity = DeviceImpactRefused then
    Fail(ExitRefused, 'refused: ' + Text(Action.Reason));
  if (Action.Severity = DeviceImpactForcedOnly) and not Options.Force then
    Fail(ExitRefused, 'refused without --force: ' + Text(Action.Reason));
  if (Action.Severity >= DeviceImpactWarning) and not Options.Yes and not Options.Force then
    if not Ask('Go on?') then
      Fail(ExitRefused, 'not done');
  Action.Flags := 0;
  if Options.Force then
    Action.Flags := DeviceActionForce;
  Send(Source, Action);
  Result := Action.Done <> 0;
  if Options.AsJson then
  begin
    Json := ActionJson(Action, Command);
    WriteLn(Json.ToPrettyJson);
    Json.Free;
  end
  else if Result then
  begin
    if Action.Action = DeviceActionCycle then
      WriteLn(Format('%s: done, %d cycles, %d leaks', [Command, Action.Cycles, Action.Leaks]))
    else if Action.Action = DeviceActionReset then
      WriteLn(Format('%s: done, %s', [Command, Text(Action.Reason)]))
    else if Action.Action = DeviceActionEject then
      WriteLn(Format('%s: done: it can be unplugged now', [Command]))
    else
      WriteLn(Format('%s: done, %d leaks', [Command, Action.Leaks]));
  end;
  if not Result then
    Fail(1, Format('%s: not done: %s', [Command, Text(Action.Reason)]));
end;

procedure RunDeviceActionCommand(Source: TDeviceSource; Node: TDeviceNode; const Command: string;
  constref Options: TDeviceActionOptions);
begin
  if (Source = nil) or (Source.DeviceManager = nil) then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
  if Node.KernelId = 0 then
    Fail(1, Format('%s has no device manager node', [Node.Id]));
  Act(Source, Node.KernelId, Command, Options, False);
end;

procedure CycleDriverDevices(Source: TDeviceSource; Tree: TDeviceTree; const DriverName: string;
  constref Options: TDeviceActionOptions);
var
  Index: Integer;
  Count: Integer;
begin
  if (Source = nil) or (Source.DeviceManager = nil) then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
  Count := 0;
  for Index := 0 to Tree.Count - 1 do
    if (Tree[Index].KernelId <> 0) and (Tree[Index].Driver = DriverName) and
       (Tree[Index].Status = StatusStarted) then
    begin
      WriteLn(Format('%s (%s):', [Tree[Index].Id, DriverName]));
      Act(Source, Tree[Index].KernelId, 'cycle', Options, True);
      Inc(Count);
    end;
  if Count = 0 then
    Fail(1, Format('%s drives no started device', [DriverName]));
end;

end.
