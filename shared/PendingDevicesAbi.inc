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
  PENDING ABI (migration phase 9, recovery): these additions belong in
  shared/Abi.Devices.inc, where they change the toolchain's C headers
  and runtime, so they are applied there in the main tree. Until then
  the kernel (through the unit PendingDevicesAbi) and the devices
  command include this file. Once Abi.Devices.inc has them, the commit
  marked "ABI-DEPENDENT" removes this file, the unit and their uses.

  Abi.Devices.inc's own changes, not here because they edit what is
  there: DevicesAbiVersion 7, and TAbiDeviceAction's Reserved field
  renamed ResetKind (code uses Reserved until then).
}

const
  { Status codes. }
  { DEVICE-FAILED/DRIVER-FAULT: a fault in its driver's code was unwound
    at a recovery point (StatusText: in which call); its recovery takes
    it. }
  DeviceStatusDriverFault = $0505;
  { DEVICE-DISABLED/RECOVERY-LIMIT: it failed more often than its
    recovery allows (3 times in 10 minutes): disabled until reboot,
    StatusText says what failed last. }
  DeviceStatusRecoveryLimit = $0602;
  { DEVICE-DISABLED/DRIVER-HUNG: a call into its driver never returned:
    disabled until reboot. }
  DeviceStatusDriverHung = $0603;
  { DEVICE-STOPPED/RECOVERING: stopped by its recovery, to start again
    after its device's reset. }
  DeviceStatusRecovering = $0B02;

  { TAbiDeviceAction.Action: restart its driver around a reset of the
    device (TAbiDeviceAction.ResetKind), the recovery ladder's restart
    by hand. The impact is a restart's. }
  DeviceActionReset = 6;

  { TAbiDeviceAction.ResetKind. }
  { The bus's first choice: a PCI function's reset (Linux's
    pci_reset_function), a reset on a USB device's port. }
  DeviceResetFunction = 0;
  { The stronger one: the secondary bus reset of a PCI function's
    bridge (a USB device's port reset again). }
  DeviceResetBus = 1;
  { No reset: the driver restarted alone. }
  DeviceResetNone = 2;

  { Health reporters (docs/architecture/driver-framework-recovery.md,
    "Health reporters"): TAbiHealthReporterList and TAbiHealthAction
    with CallControlHandleWithData. Anyone may list them and run a
    diagnose; a dump, a recovery and clearing a dump are root's
    (ErrorNotPermitted). }
  ControlDevicesListHealthReporters = 812;
  ControlDevicesHealthAction = 813;

  DeviceHealthNameLength = 32;
  DeviceHealthTextLength = 2048;
  DeviceHealthPageSize = 16;

  { TAbiHealthReporterSummary.Flags. }
  { An error was reported and not recovered since. }
  DeviceHealthInError = $1;
  { A dump is held (DeviceHealthDump gives it, DeviceHealthClearDump
    lets it go). }
  DeviceHealthDumpHeld = $2;
  DeviceHealthCanDiagnose = $4;
  DeviceHealthCanDump = $8;
  DeviceHealthCanRecover = $10;
  { Recovers by itself when an error is reported. }
  DeviceHealthAutoRecover = $20;
  { Its driver runs (registered, not forgotten by a stop). }
  DeviceHealthActive = $40;

  { TAbiHealthAction.Action. }
  { Describe the state now; changes nothing. }
  DeviceHealthDiagnose = 1;
  { The dump held; one is taken first when none is. }
  DeviceHealthDump = 2;
  { The reporter's recovery, in the error state only (devlink's
    devlink_health_reporter_recover). }
  DeviceHealthRecover = 3;
  DeviceHealthClearDump = 4;

type
  TAbiHealthReporterSummary = record
    NodeId: QWord;
    Name: array[0..DeviceHealthNameLength - 1] of Char;
    { DeviceHealth* flags. }
    Flags: LongWord;
    Reserved: LongWord;
    Errors: QWord;
    Recoveries: QWord;
    { Reports that went on to the device's recovery ladder. }
    Escalations: QWord;
    { Uptime in milliseconds of the last recovery and of the dump held;
      0: none. }
    LastRecoveryTime: QWord;
    DumpTime: QWord;
    GraceMilliseconds: QWord;
  end;

  TAbiHealthReporterList = record
    { In: one node's reporters (0: every node's), from AfterIndex (0
      for the first page, then the page before's Next). }
    NodeId: QWord;
    AfterIndex: LongWord;
    { Out. }
    Count: LongWord;
    Next: LongWord;
    { 1 when there are more. }
    More: LongWord;
    Generation: QWord;
    Reporters: array[0..DeviceHealthPageSize - 1] of TAbiHealthReporterSummary;
  end;
  PAbiHealthReporterList = ^TAbiHealthReporterList;

  TAbiHealthAction = record
    { In. }
    NodeId: QWord;
    Name: array[0..DeviceHealthNameLength - 1] of Char;
    { DeviceHealth*. }
    Action: LongWord;
    { Out: 1 if it ran (a recovery: and worked). }
    Done: LongWord;
    { Diagnose's and dump's text; why not, when not done. }
    Text: array[0..DeviceHealthTextLength - 1] of Char;
  end;
  PAbiHealthAction = ^TAbiHealthAction;
