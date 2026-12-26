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
  devices by-power's partner commands (driver-framework-device-manager.md,
  "The command line"): devices power DEVICE (its Power tab) and devices
  power DEVICE idle on|off (allow or forbid idle power-down, Linux's
  power/control "auto" and "on"; root; until the next boot or its
  driver's next start), devices show DEVICE --tab performance (its
  counters, read twice a second apart for the rates), and devices top
  (every device's interrupt and request rates over -t SECONDS, default
  2, busiest first).

  Wake has no switch: the kernel arms no device for wake from system
  sleep yet, and runtime wake is the driver's (devices power says
  whether it can and is armed).
}
unit DevicesCommand.Power;

{$mode objfpc}{$H+}

interface

uses
  Devices.Model,
  Devices.Source;

procedure ShowDevicePower(Node: TDeviceNode);
{ devices power DEVICE --json (and show --tab=power --json): the power
  record's fields by name. }
procedure ShowDevicePowerJson(Node: TDeviceNode);
{ devices show DEVICE --tab=KEY (or all): the device pane's pages as
  text, the window's own texts (Devices.DevicePages). }
procedure ShowDevicePages(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode; const Key: string;
  AsJson: Boolean);
procedure SetDeviceIdlePolicy(Source: TDeviceSource; Node: TDeviceNode; const Value: string);
procedure ShowDevicePerformance(Source: TDeviceSource; Node: TDeviceNode);
procedure ShowTop(Source: TDeviceSource; Tree: TDeviceTree; Seconds: Integer);

implementation

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Util.Messages,
  Devices.ManagerReader,
  Devices.PowerTexts,
  Devices.Views,
  Devices.DevicePages,
  Devices.DriverTexts,
  Devices.PersistentActions,
  Devices.KernelLog,
  HardwareReport.System,
  Json.Values,
  DevicesCommand.Manager;

const
  SampleMilliseconds = 1000;

procedure PrintLines(Lines: TStrings);
var
  Line: string;
begin
  for Line in Lines do
    WriteLn(Line);
end;

procedure NeedManager(Source: TDeviceSource);
begin
  if (Source = nil) or (Source.DeviceManager = nil) then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
end;

procedure ShowDevicePower(Node: TDeviceNode);
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.Add(Format('%s %s  [%s]', [StatusMark(Node.Status), Node.Name, Node.Id]));
    AddPowerLines(Node, Lines);
    PrintLines(Lines);
  finally
    Lines.Free;
  end;
end;

function PowerStatusKey(Status: LongWord): string;
begin
  case Status of
    DevicePowerActive: Result := 'active';
    DevicePowerResuming: Result := 'resuming';
    DevicePowerSuspended: Result := 'suspended';
    DevicePowerSuspending: Result := 'suspending';
  else
    Result := 'unknown';
  end;
end;

procedure ShowDevicePowerJson(Node: TDeviceNode);
var
  Item, Flags: TJsonObject;
  Power: TDevicePower;

  procedure Flag(const Key: string; Bit: LongWord);
  begin
    Flags.PutBoolean(Key, (Power.Flags and Bit) <> 0);
  end;

begin
  Power := Node.Power;
  Item := TJsonObject.Create;
  try
    Item.PutString('id', Node.Id);
    Item.PutString('name', Node.Name);
    Item.PutBoolean('known', Power.Known);
    if Power.Known then
    begin
      Item.PutString('status', PowerStatusKey(Power.Status));
      Item.PutString('state', PowerStateText(Node));
      Item.PutString('group', PowerGroupKey(PowerGroupOf(Node)));
      Item.PutInteger('usage_count', Power.UsageCount);
      Item.PutInteger('active_children', Power.ActiveChildren);
      Item.PutInteger('autosuspend_delay_ms', Power.DelayMilliseconds);
      Item.PutInteger('resume_latency_us', Power.ResumeLatencyMicroseconds);
      Item.PutInteger('suspends', Power.SuspendCount);
      Item.PutInteger('resumes', Power.ResumeCount);
      Item.PutInteger('failures', Power.FailureCount);
      Item.PutInteger('status_since_ms', Power.StatusSince);
      Item.PutInteger('suspended_ms', Power.SuspendedMilliseconds);
      Item.PutInteger('active_ms', Power.ActiveMilliseconds);
      Item.PutString('bus_state', Power.BusState);
      Item.PutString('holders', Power.Holders);
      Item.PutString('wake', Power.Wake);
      Item.PutInteger('constraint_state', Power.ConstraintState);
      Flags := TJsonObject.Create;
      Flag('listed', DevicePowerListed);
      Flag('driver_takes_part', DevicePowerDriverTakesPart);
      Flag('enabled', DevicePowerEnabled);
      Flag('idle_allowed', DevicePowerAllowed);
      Flag('uses_delay', DevicePowerUsesDelay);
      Flag('failed', DevicePowerFailed);
      Flag('ignores_children', DevicePowerIgnoresChildren);
      Flag('wake_capable', DevicePowerWakeCapable);
      Flag('wake_armed', DevicePowerWakeArmed);
      Flag('has_constraint', DevicePowerHasConstraint);
      Flag('constraint_checked', DevicePowerConstraintChecked);
      Flag('constraint_met', DevicePowerConstraintMet);
      Flag('kept_up_by_option', DevicePowerKeptUpByOption);
      Item.Put('flags', Flags);
    end;
    WriteLn(Item.ToPrettyJson);
  finally
    Item.Free;
  end;
end;

procedure ShowDevicePages(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode; const Key: string;
  AsJson: Boolean);
var
  Page, Chosen: TDevicePage;
  Log, NodeLog: TStringList;
  Item: TJsonObject;
  Text: string;
begin
  if (Key <> 'all') and not DevicePageOfKey(Key, Chosen) then
    FailWithUsageHint(Format('''%s'': --tab takes overview, identifiers, resources, driver, power, ' +
      'performance, health, history, firmware, dependencies, log, parity, details or all', [Key]));
  if (Source <> nil) and (Source.DeviceManager <> nil) then
  begin
    CountersReader := Source.DeviceManager;
    ModulesText := ReadModulesFile;
  end;
  Log := ReadKernelLogLines;
  NodeLog := nil;
  Item := TJsonObject.Create;
  try
    if Log <> nil then
      NodeLog := LogLinesFor(Node, Log);
    for Page := Low(TDevicePage) to High(TDevicePage) do
      if (Key = 'all') or (Page = Chosen) then
      begin
        Text := DevicePageText(Node, Page, Tree, NodeLog, nil);
        if AsJson then
          Item.PutString(DevicePageKeys[Page], Text)
        else
        begin
          if Key = 'all' then
            WriteLn('== ', DevicePageCaptions[Page]);
          Write(Text);
          if (Text <> '') and (Text[Length(Text)] <> #10) then
            WriteLn;
        end;
      end;
    if AsJson then
      WriteLn(Item.ToPrettyJson);
  finally
    Item.Free;
    NodeLog.Free;
    Log.Free;
  end;
end;

procedure SetDeviceIdlePolicy(Source: TDeviceSource; Node: TDeviceNode; const Value: string);
var
  Allow: Boolean;
  Error: LongInt;
  Reason: string;
begin
  NeedManager(Source);
  if Value = 'on' then
    Allow := True
  else if Value = 'off' then
    Allow := False
  else
    FailWithUsageHint(Format('''%s'': idle takes on (may power down) or off (kept up)', [Value]));
  if Node.KernelId = 0 then
    Fail(1, Node.Name + ' is not a device manager node');
  Error := SetDevicePowerPolicy(Source.DeviceManager, Node.KernelId, Allow, Reason);
  if Error = ErrorNotPermitted then
    Fail(1, 'only root may change a device''s power policy');
  if Error <> ErrorNone then
    FailWithError(1, Error, 'the power policy could not be changed');
  WriteLn(Format('%s: %s', [Node.Name, Reason]));
end;

procedure ShowDevicePerformance(Source: TDeviceSource; Node: TDeviceNode);
var
  First: TDeviceCounters;
  Second: TDeviceCounters;
  Lines: TStringList;
begin
  NeedManager(Source);
  First := ReadDeviceCounters(Source.DeviceManager, Node.KernelId);
  if not First.Known then
    Fail(1, Node.Name + ': the device manager has no counters for it');
  KernelSleep(SampleMilliseconds);
  Second := ReadDeviceCounters(Source.DeviceManager, Node.KernelId);
  Lines := TStringList.Create;
  try
    Lines.Add(Format('%s %s  [%s]', [StatusMark(Node.Status), Node.Name, Node.Id]));
    AddCounterLines(Second, First, Lines);
    PrintLines(Lines);
  finally
    Lines.Free;
  end;
end;

type
  TTopRow = record
    Node: TDeviceNode;
    Interrupts: Double;
    Requests: Double;
    InFlight: LongWord;
  end;

procedure ShowTop(Source: TDeviceSource; Tree: TDeviceTree; Seconds: Integer);
var
  Before: array of TDeviceCounters;
  Rows: array of TTopRow;
  Index: Integer;
  Other: Integer;
  Now: TDeviceCounters;
  Swap: TTopRow;
  Count: Integer;
begin
  NeedManager(Source);
  if Seconds <= 0 then
    Seconds := 2;
  SetLength(Before, Tree.Count);
  for Index := 0 to Tree.Count - 1 do
    Before[Index] := ReadDeviceCounters(Source.DeviceManager, Tree[Index].KernelId);
  KernelSleep(QWord(Seconds) * 1000);
  Rows := nil;
  Count := 0;
  SetLength(Rows, Tree.Count);
  for Index := 0 to Tree.Count - 1 do
  begin
    if not Before[Index].Known then
      Continue;
    Now := ReadDeviceCounters(Source.DeviceManager, Tree[Index].KernelId);
    if not Now.Known then
      Continue;
    Rows[Count].Node := Tree[Index];
    Rows[Count].Interrupts := InterruptRate(Now, Before[Index]);
    Rows[Count].Requests := RequestRate(Now, Before[Index]);
    Rows[Count].InFlight := Now.Raw.InFlight;
    if (Rows[Count].Interrupts > 0) or (Rows[Count].Requests > 0) or (Rows[Count].InFlight > 0) then
      Inc(Count);
  end;
  for Index := 1 to Count - 1 do
    for Other := Index downto 1 do
      if Rows[Other].Interrupts + Rows[Other].Requests > Rows[Other - 1].Interrupts + Rows[Other - 1].Requests then
      begin
        Swap := Rows[Other];
        Rows[Other] := Rows[Other - 1];
        Rows[Other - 1] := Swap;
      end
      else
        Break;
  WriteLn(Format('%10s %10s %8s  %s', ['irq/s', 'req/s', 'queue', 'device']));
  for Index := 0 to Count - 1 do
    WriteLn(Format('%10.1f %10.1f %8d  %s [%s]', [Rows[Index].Interrupts, Rows[Index].Requests, Rows[Index].InFlight,
      Rows[Index].Node.Name, Rows[Index].Node.Id]));
  if Count = 0 then
    WriteLn(Format('No device had interrupts or requests in %d s.', [Seconds]));
end;

end.
