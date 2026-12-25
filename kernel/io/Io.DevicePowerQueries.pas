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
  Device Manager's Power tab (DevicePartPower; migration phase 8) and
  its power policy switch (DeviceActionPowerPolicy):

    the runtime power record (Io.RuntimePower: status, holds, active
    children, the autosuspend delay, the resume latency asked for, the
    suspends, resumes and failures, time suspended and active), who
    holds it up in words, the bus's state ("D3hot"), whether it can
    wake and is armed (Io.PciPower: PME, the companion's _PRW), and the
    firmware's standby constraint on it (Io.LowPowerStandby: the
    D-state the deepest idle state needs, met or not at the last
    suspend to idle);

    the policy: allow idle power-down ("auto") or forbid it ("on"), as
    Linux's /sys/devices/.../power/control, root only. It is the
    device's until the next boot or its driver's next start (a bus's
    baseline goes back then, as Linux's pm_runtime_reinit); the kernel
    options power.runtime.on= and power.runtime.auto= keep a choice
    across boots.

  Linux has no wake switch for runtime power (power/wakeup is for
  system sleep, and this system arms no device for system sleep wake
  yet): the tab shows wake as capable and armed, with no switch.
}
unit Io.DevicePowerQueries;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  PendingControlAbi,
  Io.DeviceNodes;

{ DevicePartPower (the tree's lock not held). }
procedure DescribeNodePower(Node: PDeviceNode; var Power: TAbiDevicePower);
{ DeviceActionPowerPolicy: Action.Count holds DevicePowerPolicy*. }
function RunPowerPolicyAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;

implementation

uses
  Runtime.Text,
  Kernel.Clock,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Io.PciPower,
  Io.LowPowerStandby,
  Io.AcpiDevicePower,
  Io.TextBuffers,
  Debug.Output;

const
  ConstraintTextLength = 64;

procedure DescribeNodePower(Node: PDeviceNode; var Power: TAbiDevicePower);
var
  Rec: TRuntimePowerRecord;
  Now: QWord;
  Suspended: QWord;
  Capable: Boolean;
  Armed: Boolean;
  Checked: Boolean;
  Met: Boolean;
  MinimumState: Byte;
  Constraint: array[0..ConstraintTextLength - 1] of Char;
  Flags: LongWord;
begin
  ReadRuntimePowerRecord(Node, Rec);
  Now := UptimeMilliseconds;
  Power.Status := LongWord(Ord(Rec.Status));
  Flags := 0;
  if (Node^.PowerFlags and PowerFlagListed) <> 0 then
    Flags := Flags or DevicePowerListed;
  if DriverTakesPartInRuntimePower(Node) then
    Flags := Flags or DevicePowerDriverTakesPart;
  if Rec.DisableDepth = 0 then
    Flags := Flags or DevicePowerEnabled;
  if Rec.Allowed then
    Flags := Flags or DevicePowerAllowed;
  if Rec.UseDelay then
    Flags := Flags or DevicePowerUsesDelay;
  if Rec.Failed then
    Flags := Flags or DevicePowerFailed;
  if Rec.IgnoreChildren then
    Flags := Flags or DevicePowerIgnoresChildren;
  if RuntimePowerKeptUpByOption(Node) then
    Flags := Flags or DevicePowerKeptUpByOption;
  Power.UsageCount := Rec.UsageCount;
  Power.ActiveChildren := Rec.ActiveChildren;
  Power.DelayMilliseconds := Rec.DelayMilliseconds;
  if Rec.ResumeLatencyMicroseconds < 0 then
    Power.ResumeLatencyMicroseconds := -1
  else
    Power.ResumeLatencyMicroseconds := Rec.ResumeLatencyMicroseconds;
  Power.SuspendCount := Rec.SuspendCount;
  Power.ResumeCount := Rec.ResumeCount;
  Power.FailureCount := Rec.FailureCount;
  Power.StatusSince := Rec.StatusSince;
  Suspended := Rec.SuspendedMilliseconds;
  if (Rec.Status = RuntimePowerSuspended) and (Rec.StatusSince > 1) and (Now > Rec.StatusSince) then
    Inc(Suspended, Now - Rec.StatusSince);
  Power.SuspendedMilliseconds := Suspended;
  if (Now > Node^.CreatedTime) and (Now - Node^.CreatedTime > Suspended) then
    Power.ActiveMilliseconds := Now - Node^.CreatedTime - Suspended;
  DescribeRuntimePowerBusState(Node, @Power.BusState[0], SizeOf(Power.BusState));
  DescribeRuntimePowerHolders(Node, @Power.Holders[0], SizeOf(Power.Holders));
  if DescribePciWake(Node, @Power.Wake[0], SizeOf(Power.Wake), Capable, Armed) then
  begin
    if Capable then
      Flags := Flags or DevicePowerWakeCapable;
    if Armed then
      Flags := Flags or DevicePowerWakeArmed;
  end
  else if (Node^.FirmwareCompanion <> nil) and AcpiDeviceCanWake(Node^.FirmwareCompanion) then
  begin
    Flags := Flags or DevicePowerWakeCapable;
    CopyText(@Power.Wake[0], 'ACPI wake (_PRW)', SizeOf(Power.Wake));
  end;
  if DescribeStandbyConstraint(Node^.FirmwareCompanion, @Constraint[0], SizeOf(Constraint), Checked, Met,
     MinimumState) then
  begin
    Flags := Flags or DevicePowerHasConstraint;
    if Checked then
      Flags := Flags or DevicePowerConstraintChecked;
    if Met then
      Flags := Flags or DevicePowerConstraintMet;
    Power.ConstraintState := MinimumState;
    if Power.Wake[0] <> #0 then
      AppendText(@Power.Wake[0], SizeOf(Power.Wake), '; ');
    AppendText(@Power.Wake[0], SizeOf(Power.Wake), 'standby: ');
    AppendText(@Power.Wake[0], SizeOf(Power.Wake), @Constraint[0]);
  end;
  Power.Flags := Flags;
end;

function RunPowerPolicyAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;
var
  Node: PDeviceNode;
begin
  Action.Done := 0;
  Action.Reason[0] := #0;
  Action.Severity := DeviceImpactNone;
  Action.AffectedCount := 0;
  Action.UserCount := 0;
  Action.Generation := DeviceTreeGeneration;
  if (Action.Count <> DevicePowerPolicyAllowIdle) and (Action.Count <> DevicePowerPolicyForbidIdle) then
    Exit(ErrorInvalidArgument);
  Node := FindDeviceNode(Action.NodeId);
  if Node = nil then
    Exit(ErrorNotFound);
  if (Action.Flags and DeviceActionDryRun) <> 0 then
    Exit(ErrorNone);
  if not Administrator then
    Exit(ErrorNotPermitted);
  if (Node^.PowerFlags and PowerFlagListed) = 0 then
  begin
    CopyText(@Action.Reason[0], 'its bus does not manage its power', SizeOf(Action.Reason));
    Action.Severity := DeviceImpactRefused;
    Exit(ErrorNone);
  end;
  if Action.Count = DevicePowerPolicyAllowIdle then
  begin
    AllowDevicePowerDown(Node);
    CopyText(@Action.Reason[0], 'idle power-down allowed (auto)', SizeOf(Action.Reason));
  end
  else
  begin
    ForbidDevicePowerDown(Node);
    CopyText(@Action.Reason[0], 'kept up (on)', SizeOf(Action.Reason));
  end;
  Action.Done := 1;
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWrite(@Action.Reason[0]);
  DebugWriteLine(' (Device Manager)');
  DebugEndMessage;
  Result := ErrorNone;
end;

end.
