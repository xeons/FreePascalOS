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
  PENDING ABI (migration phase 8, control: safe mode, last known good,
  Device Manager's M4): these additions belong in shared/Abi.Devices.inc,
  where they change the toolchain's C headers and runtime, so they are
  applied there in the main tree. Until then the kernel (through the
  unit PendingControlAbi) and userland include this file. Once
  Abi.Devices.inc has them, the commit marked "ABI-DEPENDENT" removes
  this file, the unit and their uses.

  Abi.Devices.inc's own change, not here because it edits what is
  there: DevicesAbiVersion 9, with the version history's line
    9: control (migration phase 8): the DEVICE-DISABLED/SAFE-MODE and
    DEVICE-DISABLED/LAST-KNOWN-GOOD status codes, DevicePartPower and
    DevicePartCounters with TAbiDevicePower and TAbiDeviceCounters, and
    DeviceActionPowerPolicy.
}

const
  { DEVICE-DISABLED/SAFE-MODE: safe mode (the kernel option safemode)
    loads only the boot set and the modules marked safe (input and
    what it needs); this device's driver is in none of them. }
  DeviceStatusDisabledSafeMode = $0604;
  { DEVICE-DISABLED/LAST-KNOWN-GOOD: its driver's module was being
    started when the machine last stopped (a crash, a hang, the power
    lost), and driver.last-known-good=on leaves it out for this boot. }
  DeviceStatusDisabledLastKnownGood = $0605;

  { Parts of ControlDevicesDescribeNode. }
  { Runtime power, wake and the standby constraint (TAbiDevicePower). }
  DevicePartPower = 10;
  { What the framework counts for it (TAbiDeviceCounters). }
  DevicePartCounters = 11;

  { TAbiDeviceAction.Action: the node's power policy, TAbiDeviceAction.
    Count the DevicePowerPolicy* bits (Linux's power/control: "auto"
    allows idle power-down, "on" forbids it). Root only; no impact. }
  DeviceActionPowerPolicy = 7;

  DevicePowerPolicyAllowIdle = $1;
  DevicePowerPolicyForbidIdle = $2;

  { TAbiDevicePower.Status (Linux's runtime_status). }
  DevicePowerActive = 0;
  DevicePowerResuming = 1;
  DevicePowerSuspended = 2;
  DevicePowerSuspending = 3;

  { TAbiDevicePower.Flags. }
  { The bus manages its power (it has a runtime power record). }
  DevicePowerListed = $0001;
  { Its driver takes part (DeviceSupportsRuntimePower). }
  DevicePowerDriverTakesPart = $0002;
  { Enabled (disable depth 0). }
  DevicePowerEnabled = $0004;
  { Idle power-down allowed (power/control "auto"). }
  DevicePowerAllowed = $0008;
  { An autosuspend delay is used (DelayMilliseconds). }
  DevicePowerUsesDelay = $0010;
  { A step failed and nothing is tried until it is cleared
    (runtime_error). }
  DevicePowerFailed = $0020;
  { Its children do not keep it up. }
  DevicePowerIgnoresChildren = $0040;
  { It can wake the system or itself (PCI PME, ACPI _PRW, USB remote
    wakeup). }
  DevicePowerWakeCapable = $0080;
  { Wake is armed now. }
  DevicePowerWakeArmed = $0100;
  { The firmware's standby constraint names it (LPS0 function 1). }
  DevicePowerHasConstraint = $0200;
  { ... checked at the last suspend to idle, and met then. }
  DevicePowerConstraintChecked = $0400;
  DevicePowerConstraintMet = $0800;
  { Kept up by power.runtime=off or power.runtime.on=. }
  DevicePowerKeptUpByOption = $1000;

  DevicePowerTextLength = 96;

  DeviceCounterNameLength = 24;
  DeviceMaximumDriverCounters = 8;
  { Request latency buckets: bucket N counts completions that took
    under 2^N microseconds (the last: the rest). }
  DeviceLatencyBuckets = 20;

type
  { DevicePartPower. }
  TAbiDevicePower = record
    Header: TAbiDevicePartHeader;
    { DevicePower*. }
    Status: LongWord;
    Flags: LongWord;
    { Holds (usage count) and active children. }
    UsageCount: LongInt;
    ActiveChildren: LongInt;
    { The autosuspend delay; negative: never suspended. }
    DelayMilliseconds: LongInt;
    { The tightest resume latency asked for, -1: none. }
    ResumeLatencyMicroseconds: LongInt;
    SuspendCount: LongWord;
    ResumeCount: LongWord;
    FailureCount: LongWord;
    { The D-state (0 to 4: D0, D1, D2, D3hot, D3cold) the standby
      constraint asks for, with DevicePowerHasConstraint. }
    ConstraintState: LongWord;
    { When the status last changed (milliseconds since start). }
    StatusSince: QWord;
    { Time suspended and active so far. }
    SuspendedMilliseconds: QWord;
    ActiveMilliseconds: QWord;
    { The bus's state in words ("D3hot", "U3", "suspended"). }
    BusState: array[0..15] of Char;
    { Who holds it up, in words ("2 holds: open handles; a child
      active"), or why it may not power down. }
    Holders: array[0..DevicePowerTextLength - 1] of Char;
    { Wake and link power in words ("PME from D3hot, D3cold"; "ASPM
      L1"). }
    Wake: array[0..DevicePowerTextLength - 1] of Char;
  end;
  PAbiDevicePower = ^TAbiDevicePower;

  TAbiDeviceCounter = record
    Name: array[0..DeviceCounterNameLength - 1] of Char;
    Value: QWord;
  end;

  { DevicePartCounters: what the framework counts for every node at no
    cost to its driver, and the counters its driver registered. }
  TAbiDeviceCounters = record
    Header: TAbiDevicePartHeader;
    { Milliseconds since start, when read. }
    Time: QWord;
    { Interrupts of its vectors (the dispatcher's counts). }
    Interrupts: QWord;
    { Through its request queues (Io.DeviceQueues) and the block gate. }
    RequestsStarted: QWord;
    RequestsCompleted: QWord;
    RequestsFailed: QWord;
    RequestsTimedOut: QWord;
    BytesRead: QWord;
    BytesWritten: QWord;
    InFlight: LongWord;
    { How often its queues were held (restarts, swaps, sleep). }
    QueueHolds: LongWord;
    PowerSuspends: LongWord;
    PowerResumes: LongWord;
    Recoveries: LongWord;
    DriverCounterCount: LongWord;
    { Completions by how long they took (DeviceLatencyBuckets). }
    Latency: array[0..DeviceLatencyBuckets - 1] of QWord;
    DriverCounters: array[0..DeviceMaximumDriverCounters - 1] of TAbiDeviceCounter;
  end;
  PAbiDeviceCounters = ^TAbiDeviceCounters;
