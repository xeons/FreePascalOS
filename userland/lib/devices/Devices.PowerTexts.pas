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
  Power and counters as Device Manager's Power and Performance tabs and
  the devices command show them (devices by-power, devices power,
  devices top, devices show --tab power|performance):

  - a device's power group for the By power view (active, idle and
    powered down, suspended, not managed by its bus) and the words of
    its Power tab, from the node's DevicePartPower record;
  - its counters (DevicePartCounters, read when asked: they change all
    the time), and the rates and latency percentiles between two reads;
  - the power policy switch (DeviceActionPowerPolicy: allow or forbid
    idle power-down), sent as any device action is.
}
unit Devices.PowerTexts;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Devices.Model,
  Devices.ManagerReader;

{$include PendingControlAbi.inc}

type
  TPowerGroup = (PowerGroupActive, PowerGroupSuspended, PowerGroupKeptUp, PowerGroupNotManaged);

  TDeviceCounters = record
    Known: Boolean;
    Raw: TAbiDeviceCounters;
  end;

function PowerGroupOf(Node: TDeviceNode): TPowerGroup;
function PowerGroupName(Group: TPowerGroup): string;
function PowerGroupKey(Group: TPowerGroup): string;
{ "suspended (D3hot)", "active, 2 holds" }
function PowerStateText(Node: TDeviceNode): string;
{ The Power tab, one "Name: value" line each. }
procedure AddPowerLines(Node: TDeviceNode; Lines: TStrings);

function ReadDeviceCounters(Reader: TDeviceManagerReader; KernelId: QWord): TDeviceCounters;
{ The Performance tab: totals, and with Previous (Known) the rates over
  the time between the two reads. }
procedure AddCounterLines(constref Now, Previous: TDeviceCounters; Lines: TStrings);
{ The latency under which Fraction (0.5, 0.99) of the completions fell,
  in microseconds (the bucket's upper bound); 0 when none. }
function LatencyPercentile(constref Counters: TAbiDeviceCounters; Fraction: Double): QWord;
{ For devices top: interrupts and requests per second between two reads. }
function InterruptRate(constref Now, Previous: TDeviceCounters): Double;
function RequestRate(constref Now, Previous: TDeviceCounters): Double;

{ Allows (True) or forbids idle power-down: ErrorNone, or the error;
  Reason says what was done or why not. Root (or through the system
  settings service). }
function SetDevicePowerPolicy(Reader: TDeviceManagerReader; KernelId: QWord; Allow: Boolean;
  out Reason: string): LongInt;

implementation

function PowerGroupOf(Node: TDeviceNode): TPowerGroup;
begin
  if not Node.Power.Known or ((Node.Power.Flags and DevicePowerListed) = 0) then
    Exit(PowerGroupNotManaged);
  if (Node.Power.Flags and DevicePowerKeptUpByOption) <> 0 then
    Exit(PowerGroupKeptUp);
  if Node.Power.Status = DevicePowerSuspended then
    Result := PowerGroupSuspended
  else if ((Node.Power.Flags and DevicePowerEnabled) = 0) or ((Node.Power.Flags and DevicePowerAllowed) = 0) then
    Result := PowerGroupKeptUp
  else
    Result := PowerGroupActive;
end;

function PowerGroupName(Group: TPowerGroup): string;
begin
  case Group of
    PowerGroupActive: Result := 'Active';
    PowerGroupSuspended: Result := 'Idle and powered down';
    PowerGroupKeptUp: Result := 'Kept up (not allowed to power down)';
  else
    Result := 'Not managed by its bus';
  end;
end;

function PowerGroupKey(Group: TPowerGroup): string;
begin
  case Group of
    PowerGroupActive: Result := 'active';
    PowerGroupSuspended: Result := 'suspended';
    PowerGroupKeptUp: Result := 'kept-up';
  else
    Result := 'not-managed';
  end;
end;

function StatusWord(Status: LongWord): string;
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

function PowerStateText(Node: TDeviceNode): string;
begin
  if not Node.Power.Known then
    Exit('not known');
  if (Node.Power.Flags and DevicePowerListed) = 0 then
    Exit('not managed');
  Result := StatusWord(Node.Power.Status);
  if Node.Power.BusState <> '' then
    Result := Result + ' (' + Node.Power.BusState + ')';
  if Node.Power.UsageCount = 1 then
    Result := Result + ', 1 hold'
  else if Node.Power.UsageCount > 1 then
    Result := Result + Format(', %d holds', [Node.Power.UsageCount]);
end;

function DurationText(Milliseconds: QWord): string;
begin
  if Milliseconds < 1000 then
    Result := Format('%d ms', [Milliseconds])
  else if Milliseconds < 120000 then
    Result := Format('%d s', [Milliseconds div 1000])
  else if Milliseconds < 7200000 then
    Result := Format('%d min', [Milliseconds div 60000])
  else
    Result := Format('%d h %d min', [Milliseconds div 3600000, (Milliseconds div 60000) mod 60]);
end;

function YesNo(Value: Boolean): string;
begin
  if Value then
    Result := 'yes'
  else
    Result := 'no';
end;

function DStateName(State: LongWord): string;
const
  Names: array[0..4] of string = ('D0', 'D1', 'D2', 'D3hot', 'D3cold');
begin
  if State <= 4 then
    Result := Names[State]
  else
    Result := 'D?';
end;

procedure AddPowerLines(Node: TDeviceNode; Lines: TStrings);
var
  Power: TDevicePower;
  Total: QWord;
begin
  Power := Node.Power;
  if not Power.Known then
  begin
    Lines.Add('Power: the device manager does not say');
    Exit;
  end;
  Lines.Add('State: ' + PowerStateText(Node));
  Lines.Add('Group: ' + PowerGroupName(PowerGroupOf(Node)));
  if (Power.Flags and DevicePowerListed) = 0 then
  begin
    Lines.Add('Runtime power: its bus does not manage it');
    Exit;
  end;
  if (Power.Flags and DevicePowerEnabled) <> 0 then
    Lines.Add('Runtime power: enabled')
  else
    Lines.Add('Runtime power: not enabled');
  Lines.Add('Driver takes part: ' + YesNo((Power.Flags and DevicePowerDriverTakesPart) <> 0));
  if (Power.Flags and DevicePowerAllowed) <> 0 then
    Lines.Add('Idle power-down: allowed (auto)')
  else
    Lines.Add('Idle power-down: forbidden (on)');
  if (Power.Flags and DevicePowerKeptUpByOption) <> 0 then
    Lines.Add('Kept up by: a kernel option (power.runtime=off or power.runtime.on=)');
  Lines.Add('Held by: ' + Power.Holders);
  Lines.Add(Format('Holds: %d; children active: %d', [Power.UsageCount, Power.ActiveChildren]));
  if (Power.Flags and DevicePowerUsesDelay) <> 0 then
  begin
    if Power.DelayMilliseconds < 0 then
      Lines.Add('Idle delay: never powered down')
    else
      Lines.Add(Format('Idle delay: %d ms', [Power.DelayMilliseconds]));
  end;
  if Power.ResumeLatencyMicroseconds >= 0 then
    Lines.Add(Format('Resume latency asked for: %d us', [Power.ResumeLatencyMicroseconds]));
  Lines.Add(Format('Suspends: %d; resumes: %d; failures: %d', [Power.SuspendCount, Power.ResumeCount,
    Power.FailureCount]));
  if (Power.Flags and DevicePowerFailed) <> 0 then
    Lines.Add('Failed: a step failed; nothing is tried until it is cleared');
  Total := Power.SuspendedMilliseconds + Power.ActiveMilliseconds;
  if Total > 0 then
    Lines.Add(Format('Time: %s active, %s suspended (%d%% suspended)', [DurationText(Power.ActiveMilliseconds),
      DurationText(Power.SuspendedMilliseconds), (Power.SuspendedMilliseconds * 100) div Total]));
  if (Power.Flags and DevicePowerWakeCapable) <> 0 then
  begin
    if (Power.Flags and DevicePowerWakeArmed) <> 0 then
      Lines.Add('Wake: capable, armed now')
    else
      Lines.Add('Wake: capable, not armed now');
  end
  else
    Lines.Add('Wake: not capable');
  if Power.Wake <> '' then
    Lines.Add('Wake and standby: ' + Power.Wake);
  if (Power.Flags and DevicePowerHasConstraint) <> 0 then
  begin
    if (Power.Flags and DevicePowerConstraintChecked) = 0 then
      Lines.Add('Standby constraint: needs ' + DStateName(Power.ConstraintState) + '; not checked yet (no suspend to idle)')
    else if (Power.Flags and DevicePowerConstraintMet) <> 0 then
      Lines.Add('Standby constraint: needs ' + DStateName(Power.ConstraintState) + '; met at the last suspend')
    else
      Lines.Add('Standby constraint: needs ' + DStateName(Power.ConstraintState) +
        '; NOT met at the last suspend (it kept the machine out of its deepest idle state)');
  end;
end;

function ReadDeviceCounters(Reader: TDeviceManagerReader; KernelId: QWord): TDeviceCounters;
begin
  Result := Default(TDeviceCounters);
  if (Reader = nil) or (KernelId = 0) then
    Exit;
  Result.Raw.Header.NodeId := KernelId;
  Result.Raw.Header.Part := DevicePartCounters;
  Result.Known := Reader.Control(ControlDevicesDescribeNode, Result.Raw, SizeOf(Result.Raw)) = ErrorNone;
end;

function LatencyPercentile(constref Counters: TAbiDeviceCounters; Fraction: Double): QWord;
var
  Total: QWord;
  Sum: QWord;
  Index: Integer;
begin
  Result := 0;
  Total := 0;
  for Index := 0 to DeviceLatencyBuckets - 1 do
    Inc(Total, Counters.Latency[Index]);
  if Total = 0 then
    Exit;
  Sum := 0;
  for Index := 0 to DeviceLatencyBuckets - 1 do
  begin
    Inc(Sum, Counters.Latency[Index]);
    if Sum >= Total * Fraction then
      Exit(QWord(1) shl Index);
  end;
  Result := QWord(1) shl (DeviceLatencyBuckets - 1);
end;

function Seconds(constref Now, Previous: TDeviceCounters): Double;
begin
  Result := 0;
  if Now.Known and Previous.Known and (Now.Raw.Time > Previous.Raw.Time) then
    Result := (Now.Raw.Time - Previous.Raw.Time) / 1000;
end;

function Rate(NowValue, PreviousValue: QWord; Elapsed: Double): Double;
begin
  Result := 0;
  if (Elapsed > 0) and (NowValue >= PreviousValue) then
    Result := (NowValue - PreviousValue) / Elapsed;
end;

function InterruptRate(constref Now, Previous: TDeviceCounters): Double;
begin
  Result := Rate(Now.Raw.Interrupts, Previous.Raw.Interrupts, Seconds(Now, Previous));
end;

function RequestRate(constref Now, Previous: TDeviceCounters): Double;
begin
  Result := Rate(Now.Raw.RequestsCompleted, Previous.Raw.RequestsCompleted, Seconds(Now, Previous));
end;

function LatencyText(Microseconds: QWord): string;
begin
  if Microseconds = 0 then
    Result := '-'
  else if Microseconds < 1000 then
    Result := Format('under %d us', [Microseconds])
  else
    Result := Format('under %d ms', [Microseconds div 1000]);
end;

procedure AddCounterLines(constref Now, Previous: TDeviceCounters; Lines: TStrings);
var
  Elapsed: Double;
  Index: Integer;
  C: TAbiDeviceCounters;
begin
  if not Now.Known then
  begin
    Lines.Add('Counters: the device manager does not say');
    Exit;
  end;
  C := Now.Raw;
  Elapsed := Seconds(Now, Previous);
  Lines.Add(Format('Interrupts: %d', [C.Interrupts]));
  if Elapsed > 0 then
    Lines.Add(Format('Interrupts per second: %.1f', [InterruptRate(Now, Previous)]));
  Lines.Add(Format('Requests: %d started, %d completed, %d failed, %d timed out', [C.RequestsStarted,
    C.RequestsCompleted, C.RequestsFailed, C.RequestsTimedOut]));
  Lines.Add(Format('In flight: %d', [C.InFlight]));
  if Elapsed > 0 then
  begin
    Lines.Add(Format('Completed per second: %.1f', [RequestRate(Now, Previous)]));
    Lines.Add(Format('Read per second: %.0f bytes; written: %.0f bytes', [Rate(C.BytesRead, Previous.Raw.BytesRead,
      Elapsed), Rate(C.BytesWritten, Previous.Raw.BytesWritten, Elapsed)]));
  end;
  Lines.Add(Format('Bytes: %d read, %d written', [C.BytesRead, C.BytesWritten]));
  Lines.Add('Latency: median ' + LatencyText(LatencyPercentile(C, 0.5)) + ', 99th percentile ' +
    LatencyText(LatencyPercentile(C, 0.99)));
  Lines.Add(Format('Queue holds: %d; recoveries: %d', [C.QueueHolds, C.Recoveries]));
  Lines.Add(Format('Power: %d suspends, %d resumes', [C.PowerSuspends, C.PowerResumes]));
  for Index := 0 to Integer(C.DriverCounterCount) - 1 do
    if Index < DeviceMaximumDriverCounters then
      Lines.Add(Format('%s: %d', [FieldText(C.DriverCounters[Index].Name), C.DriverCounters[Index].Value]));
end;

function SetDevicePowerPolicy(Reader: TDeviceManagerReader; KernelId: QWord; Allow: Boolean;
  out Reason: string): LongInt;
var
  Action: TAbiDeviceAction;
begin
  Reason := '';
  Action := Default(TAbiDeviceAction);
  Action.NodeId := KernelId;
  Action.Action := DeviceActionPowerPolicy;
  if Allow then
    Action.Count := DevicePowerPolicyAllowIdle
  else
    Action.Count := DevicePowerPolicyForbidIdle;
  Result := Reader.Control(ControlDevicesAction, Action, SizeOf(Action));
  Reason := FieldText(Action.Reason);
  if (Result = ErrorNone) and (Action.Done = 0) and (Reason = '') then
    Reason := 'not done';
end;

end.
