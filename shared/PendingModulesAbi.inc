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
  PENDING ABI (migration phase 7, unloading and swapping modules): these
  additions belong in shared/Abi.Devices.inc, where they change the
  toolchain's C headers and runtime, so they are applied there in the
  main tree. Until then the kernel (through the unit PendingModulesAbi)
  and the drivers command include this file. Once Abi.Devices.inc has
  them, the commit marked "ABI-DEPENDENT" removes this file, the unit
  and their uses.

  Abi.Devices.inc's own change, not here because it edits what is
  there: DevicesAbiVersion 8.
}

const
  { Status codes. }
  { DEVICE-NO-DRIVER/MODULE-UNLOADED: its driver's module was unloaded
    (it binds again when a module with a driver for it is loaded). }
  DeviceStatusNoDriverModuleUnloaded = $0704;
  { DEVICE-STOPPED/SWAPPING: stopped for its driver's module to be
    replaced by another copy (its requests are held). }
  DeviceStatusStoppedForSwap = $0B03;

  { /dev/devices controls. }
  { Unloads, reloads, rolls back or cycles a driver module
    (TAbiModuleAction; root, but for a dry run). }
  ControlDevicesModuleAction = 814;
  { The loaded module copies (TAbiModuleList). }
  ControlDevicesListModules = 815;

  AbiModuleNameLength = 48;
  AbiModuleReasonLength = 128;
  AbiModuleNoteLength = 64;
  AbiModuleListCapacity = 64;

  { TAbiModuleAction.Action. }
  { Its drivers' devices are unbound (DEVICE-NO-DRIVER/MODULE-UNLOADED),
    its units' finalization runs, and its memory is freed once nothing
    points into it. }
  ModuleActionUnload = 1;
  { A new copy (the module's file read again, or with
    ModuleActionFromImage the bytes it was loaded from) replaces it:
    each device moves to the new copy's driver of the same name, its
    requests held meanwhile; if one does not start, every device goes
    back to the old copy (rolled back) and the new one is unloaded. }
  ModuleActionReload = 2;
  { The copy it replaced last comes back (a reload from the previous
    copy's bytes). }
  ModuleActionRollback = 3;
  { Unloaded and loaded again Count times (a test of its unloading:
    MemoryBefore and MemoryAfter say what the kernel held). }
  ModuleActionCycle = 4;
  { Loaded from the index (as drivers load NAME). }
  ModuleActionLoad = 5;

  { TAbiModuleAction.Flags. }
  ModuleActionFromImage = $0001;
  { Only the decision: whether it may run now, and why not. }
  ModuleActionDryRun = $0002;
  { Count is a device node's id: the module is the one whose driver
    drives it (its name is said back in Name). }
  ModuleActionOfNode = $0004;

  { TAbiModuleAction.Outcome. }
  ModuleOutcomeDone = 1;
  { Not done (Reason says why); nothing changed. }
  ModuleOutcomeRefused = 2;
  { A reload whose new copy did not start a device: the old copy drives
    them again. }
  ModuleOutcomeRolledBack = 3;
  { Unloaded, but something still points into it (Reason: what): its
    memory is kept, never reused, and looked at again later. }
  ModuleOutcomeKept = 4;
  { It went wrong half way (Reason: where); the kernel log says more. }
  ModuleOutcomeFailed = 5;
  ModuleOutcomeNotLoaded = 6;

  { TAbiModuleSummary.State. }
  ModuleCopyStateLive = 1;
  { Its devices are moving to another copy (a reload). }
  ModuleCopyStateReplacing = 2;
  ModuleCopyStateGoing = 3;
  { Unloaded, its memory kept (Note: what points into it). }
  ModuleCopyStateKept = 4;
  { Left by recovery while a call into it never returned: its code stays
    for that call (Note: which). }
  ModuleCopyStateHung = 5;

  { TAbiModuleSummary.Flags. }
  ModuleCopyFlagLibrary = $0001;
  ModuleCopyFlagBootSet = $0002;
  ModuleCopyFlagSigned = $0004;
  { The copy it replaced is kept (a rollback can bring it back). }
  ModuleCopyFlagPrevious = $0008;

type
  TAbiModuleAction = record
    { ModuleAction*, ModuleAction* flags, the cycles wanted (with
      ModuleActionOfNode: the node's id). }
    Action: LongWord;
    Flags: LongWord;
    Count: LongWord;
    { ModuleOutcome*. }
    Outcome: LongWord;
    Name: array[0..AbiModuleNameLength - 1] of Char;
    { Cycles done; devices moved to another copy (or unbound); heap
      blocks the module left allocated (freed with its heap); the copies
      before and after (TAbiModuleSummary.Copy, 0: none). }
    Cycles: LongWord;
    Nodes: LongWord;
    LeakedBlocks: LongWord;
    OldCopy: LongWord;
    NewCopy: LongWord;
    Reserved: LongWord;
    LeakedBytes: QWord;
    { The pages the kernel held (its heap, its own pages and the module
      area's) before and after a cycle. }
    MemoryBefore: QWord;
    MemoryAfter: QWord;
    Reason: array[0..AbiModuleReasonLength - 1] of Char;
  end;
  PAbiModuleAction = ^TAbiModuleAction;

  TAbiModuleSummary = record
    Name: array[0..AbiModuleNameLength - 1] of Char;
    { ModuleCopyState*, ModuleCopyFlag*. }
    State: LongWord;
    Flags: LongWord;
    { Counts up across the boot with every copy loaded. }
    Copy: LongWord;
    Drivers: LongWord;
    { Devices its drivers drive. }
    Nodes: LongWord;
    { References taken on it (Linux's module refcount). }
    References: LongWord;
    { Loaded modules linking against it (a library). }
    Users: LongWord;
    Reserved: LongWord;
    { The first eight bytes of its file's SHA-512. }
    ImageHash: QWord;
    Base: QWord;
    Size: QWord;
    { Milliseconds since start. }
    LoadedAt: QWord;
    Note: array[0..AbiModuleNoteLength - 1] of Char;
  end;
  PAbiModuleSummary = ^TAbiModuleSummary;

  TAbiModuleList = record
    { Filled in; there were Total. }
    Count: LongWord;
    Total: LongWord;
    { Copies unloaded so far, and kept among them. }
    Unloaded: LongWord;
    Kept: LongWord;
    Modules: array[0..AbiModuleListCapacity - 1] of TAbiModuleSummary;
  end;
  PAbiModuleList = ^TAbiModuleList;
