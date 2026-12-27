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
  The PCI bus's runtime power (migration phase 4a;
  docs/architecture/driver-framework-runtime-power.md): D-states and
  PME, as Linux's drivers/pci/pci-driver.c (pci_pm_runtime_suspend,
  pci_pm_runtime_resume, pci_pm_runtime_idle, local_pci_probe's hold),
  drivers/pci/pci.c (pci_pm_init, pci_power_up, pci_set_power_state,
  pci_target_state, pci_finish_runtime_suspend, __pci_enable_wake,
  pci_pme_active, pci_check_pme_status, pci_pme_list_scan,
  pci_bridge_d3_possible, pci_dev_check_d3cold, pci_dev_run_wake) and
  drivers/pci/pci-acpi.c (acpi_pci_choose_state, acpi_pci_set_power_state,
  acpi_pci_wakeup, pci_acpi_wake_dev, pci_acpi_wake_bus).

  - Every function's node takes part from its node's making: active,
    runtime power on and forbidden (pci_pm_init: Linux's power/control
    "on" for every PCI device). A driver that supports runtime power
    says so (DeviceSupportsRuntimePower), which lets go of the hold the
    bus takes for it before its start, and allows its device when Linux's
    does (pm_runtime_allow).
  - An unbound function "suspends" without leaving D0 (its
    configuration saved, in case the bridge above cuts its power).
  - A bound function's runtime suspend: the driver's routine, then its
    configuration saved, PME enabled when it can signal from the target
    state (or D3cold), the platform's wake armed (its ACPI companion's
    _PRW, or the first bridge above with one), and the target state set:
    D3hot through the PM capability (10 ms), D3cold through the
    companion's _PS3 and power resources when the platform says it can.
    Resume: the platform's D0 (power resources, _PS0), D0 through the
    capability (10 ms after D3hot, then until the function answers),
    the configuration written back, PME off, the driver's routine.
  - PME: a suspended function with PME enabled is polled every second
    (PME_TIMEOUT), its bridge active; a Notify(device, 2) from the GPE of
    its companion's _PRW (or the root bridge's) wakes it too.
  - Bridges: a PCI Express root, upstream or downstream port may go to
    D3 when pci_bridge_d3_possible would let it (the BIOS from 2015 on,
    not hot plug capable, not on Linux's list of boards), and only
    while every function below it may (pci_dev_check_d3cold).

  Where it differs from Linux (kept on purpose, all on the safe side):
  - hot plug capable ports never go to D3 (Linux lets them with ACPI's
    HotPlugSupportInD3 or a Thunderbolt controller: our hot plug code
    polls them);
  - functions found not in D0 at boot are left as they are until a
    driver starts on them (Linux powers every function up at
    enumeration); their driver's start brings them to D0;
  - the configuration restored is the first 256 bytes (Io.Pci's save,
    as for suspend to RAM); the extended capabilities (LTR, L1 PM
    substates, ACS) are not saved, so a D3cold of a function with such
    settings loses them - only GPUs below a root port with _PR3 reach
    D3cold here;
  - _REG is not run for PCI configuration space around D3cold;
  - no ASPM state changes around D-state changes.
}
unit Io.PciPower;

{$mode objfpc}

interface

uses
  Io.Pci,
  Io.DeviceNodes;

const
  PciStateD0 = 0;
  PciStateD1 = 1;
  PciStateD2 = 2;
  PciStateD3Hot = 3;
  PciStateD3Cold = 4;
  PciStateUnknown = 5;

procedure InitializePciPower;
{ pci_pm_init's runtime part for a new node (Io.PciBus): active,
  forbidden, runtime power on; PME off. }
procedure PreparePciNodePower(Node: PDeviceNode);
{ The function's companion was just attached (Io.PciBus): its ACPI
  power state read and the power resources of that state counted, as
  Linux's scan does for every device (acpi_bus_init_power), so that a
  resource it shares with a port is not turned off under it when the
  port suspends. }
procedure PreparePciCompanionPower(Node: PDeviceNode);
{ The function's state as this unit last set or read it. }
function PciPowerStateOf(Pci: PPciDevice): Byte;
{ Whether the port may go to D3 (pci_bridge_d3_possible). }
function PciBridgeD3Possible(Node: PDeviceNode): Boolean;
{ What Linux's pcie_portdrv_probe does for a port that may go to D3:
  100 ms idle delay, allowed. For the PCI bridge driver's start. }
procedure SetUpPciPortRuntimePower(Node: PDeviceNode);
{ pcie_port_runtime_idle and _suspend: only while bridge_d3 holds. }
function PciPortMaySuspend(Node: PDeviceNode): Boolean;
{ pci_wake_from_d3 for a driver (amdgpu asks it for its GPU). }
procedure WakePciFunctionFromD3(Node: PDeviceNode; Enable: Boolean);
{ pci_dev_run_wake. }
function PciFunctionRunWake(Node: PDeviceNode): Boolean;
{ pci_choose_state(dev, PMSG_SUSPEND) (pci_target_state without wake):
  PciStateD0 when the function cannot leave D0 (no power management
  capability and no platform power), as xhci-pci asks. }
function PciFunctionSuspendState(Node: PDeviceNode): Byte;
{ The name of a state. }
function PciStateName(State: Byte): PChar;
{ Device Manager's Power tab (phase 8): whether the function can wake
  (device_can_wakeup: PME or its companion's _PRW) and is armed now
  (a runtime suspend prepared its wake), and the words: "PME from D0,
  D3hot, D3cold; ACPI wake (_PRW); armed". False for a node without
  PCI power management or a companion that wakes. }
function DescribePciWake(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt; out Capable, Armed: Boolean): Boolean;
{ pci_dev_wait: True once Pci's command register reads as something
  other than all ones, within Timeout milliseconds (the delay doubling
  from 1 ms). For a reset (Io.PciReset). Passive level. }
function WaitForPciFunctionReady(Pci: PPciDevice; Timeout: LongWord): Boolean;
{ pci_bridge_wait_for_secondary_bus for the bridge node Bridge after a
  reset of its secondary bus; False when the link did not come back or
  the first function below never answered. Passive level. }
function WaitForPciSecondaryBus(Bridge: PDeviceNode): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Firmware.SmbiosStrings,
  Firmware.ReportTables,
  Io.PciBus,
  Io.AcpiEvents,
  Io.AcpiDevicePower,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Io.TextBuffers,
  Debug.Output;

const
  { PCI_CAP_ID_PM; PCI_PM_PMC, PCI_PM_CTRL and their bits (pci_regs.h). }
  PciCapabilityPowerManagement = $01;
  PmCapabilities = 2;
  PmControl = 4;
  PmCapabilityVersionMask = $0007;
  PmCapabilityD1 = $0200;
  PmCapabilityD2 = $0400;
  PmCapabilityPmeMask = $F800;
  PmCapabilityPmeShift = 11;
  PmControlStateMask = $0003;
  PmControlNoSoftReset = $0008;
  PmControlPmeEnable = $0100;
  PmControlPmeStatus = $8000;
  { PCI_EXP_FLAGS, PCI_EXP_SLTCAP. }
  ExpressFlags = $02;
  ExpressFlagsType = $00F0;
  ExpressFlagsSlot = $0100;
  ExpressSlotCapabilities = $14;
  ExpressSlotHotPlugCapable = $00000040;
  ExpressTypeRootPort = $4;
  ExpressTypeUpstream = $5;
  ExpressTypeDownstream = $6;
  { PCI_EXP_TYPE_PCIE_BRIDGE (pcie_downstream_port counts it). }
  ExpressTypeToPciBridge = $8;
  ExpressFlagsVersion = $000F;
  { PCI_EXP_LNKCAP, PCI_EXP_LNKSTA, PCI_EXP_LNKCAP2 and their bits. }
  ExpressLinkCapabilities = $0C;
  ExpressLinkStatus = $12;
  ExpressLinkCapabilities2 = $2C;
  ExpressLinkSpeedMask = $0000000F;
  ExpressLinkSpeed5GT = 2;
  ExpressLinkActiveReporting = $00100000;
  ExpressLinkActive = $2000;
  { LNKCAP2's Supported Link Speeds Vector from 8 GT/s up. }
  ExpressLinkSpeedsAbove5GT = $000000F8;
  { pci.h's PCI_RESET_WAIT, PCIE_LINK_RETRAIN_TIMEOUT_MS; conventional
    PCI's Tpvrh + Trhfa. }
  ResetWaitMilliseconds = 1000;
  LinkTrainMilliseconds = 1000;
  LinkPollMilliseconds = 10;
  LinkDetectMilliseconds = 20;
  ConventionalBusWaitMilliseconds = 1000;
  { pci.h: PCI_PM_D3HOT_WAIT, PCI_PM_D3COLD_WAIT; pci.c: PME_TIMEOUT,
    PCIE_RESET_READY_POLL_MS. }
  D3HotWaitMilliseconds = 10;
  D3ColdWaitMilliseconds = 100;
  PmeTimeoutMilliseconds = 1000;
  ResetReadyPollMilliseconds = 60000;
  { portdrv: pm_runtime_set_autosuspend_delay(&dev->dev, 100). }
  PortAutosuspendMilliseconds = 100;
  MaximumWakeNotes = 16;
  { The ACPI notification of a device wake (ACPI_NOTIFY_DEVICE_WAKE). }
  NotifyDeviceWake = 2;

type
  TPciPower = record
    Known: Boolean;
    Capability: Word;
    PmeSupport: Byte;
    D1Support: Boolean;
    D2Support: Boolean;
    CurrentState: Byte;
    StateSaved: Boolean;
    WakePrepared: Boolean;
    PmePoll: Boolean;
    PmeListed: Boolean;
    D3ColdAllowed: Boolean;
    BridgeD3Possible: Boolean;
    BridgeD3Known: Boolean;
    Saved: TPciSavedConfiguration;
  end;
  PPciPower = ^TPciPower;

var
  States: array[0..MaximumPciDevices - 1] of TPciPower;
  BiosYear: LongInt;
  BiosYearRead: Boolean;
  BoardListed: Boolean;
  WakeLock: TSpinLock;
  WakeNotes: array[0..MaximumWakeNotes - 1] of Pointer;
  WakeNoteCount: LongInt;

function PciStateName(State: Byte): PChar;
begin
  case State of
    PciStateD0: Result := 'D0';
    PciStateD1: Result := 'D1';
    PciStateD2: Result := 'D2';
    PciStateD3Hot: Result := 'D3hot';
    PciStateD3Cold: Result := 'D3cold';
  else
    Result := 'unknown';
  end;
end;

function PowerOf(Pci: PPciDevice): PPciPower;
var
  Index: Integer;
  Pmc: Word;
  Control: Word;
begin
  Result := nil;
  if Pci = nil then
    Exit;
  Index := PciDeviceIndexOf(Pci);
  if (Index < 0) or (Index >= MaximumPciDevices) then
    Exit;
  Result := @States[Index];
  if Result^.Known then
    Exit;
  { pci_pm_init. }
  Result^.Known := True;
  Result^.CurrentState := PciStateD0;
  Result^.Capability := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if Result^.Capability = 0 then
    Exit;
  Pmc := PciRead16(Pci, Result^.Capability + PmCapabilities);
  if (Pmc and PmCapabilityVersionMask) > 3 then
  begin
    Result^.Capability := 0;
    Exit;
  end;
  { d3cold_allowed only for a function with the capability: one without
    keeps the bridge above out of D3 (pci_dev_check_d3cold) and gets no
    deeper than D3hot from its companion (acpi_pci_choose_state). }
  Result^.D3ColdAllowed := True;
  Result^.D1Support := (Pmc and PmCapabilityD1) <> 0;
  Result^.D2Support := (Pmc and PmCapabilityD2) <> 0;
  Result^.PmeSupport := Byte((Pmc and PmCapabilityPmeMask) shr PmCapabilityPmeShift);
  Result^.PmePoll := Result^.PmeSupport <> 0;
  Control := PciRead16(Pci, Result^.Capability + PmControl);
  if Control = $FFFF then
    Result^.CurrentState := PciStateD3Cold
  else
    Result^.CurrentState := Control and PmControlStateMask;
end;

function PciPowerStateOf(Pci: PPciDevice): Byte;
var
  Power: PPciPower;
begin
  Power := PowerOf(Pci);
  if Power = nil then
    Exit(PciStateUnknown);
  Result := Power^.CurrentState;
end;

function PmeCapable(Power: PPciPower; State: Byte): Boolean;
begin
  Result := (Power^.Capability <> 0) and (State <= PciStateD3Cold) and
    ((Power^.PmeSupport and (1 shl State)) <> 0);
end;

{ --- The platform (ACPI) --------------------------------------------------- }

function CompanionOf(Node: PDeviceNode): Pointer;
begin
  Result := Node^.FirmwareCompanion;
end;

function PlatformManageable(Node: PDeviceNode): Boolean;
begin
  Result := (CompanionOf(Node) <> nil) and AcpiDevicePowerManageable(CompanionOf(Node));
end;

{ acpi_pci_set_power_state: False when the platform cannot (no
  companion, _EJ0, not manageable, or the methods failed). }
function PlatformSetState(Node: PDeviceNode; State: Byte): Boolean;
var
  Companion: Pointer;
begin
  Companion := CompanionOf(Node);
  if (Companion = nil) or AcpiDeviceHasMethod(Companion, '_EJ0') or not AcpiDevicePowerManageable(Companion) then
    Exit(False);
  Result := SetAcpiDevicePower(Companion, State);
end;

function PlatformState(Node: PDeviceNode): Byte;
var
  State: Byte;
begin
  Result := PciStateUnknown;
  if not PlatformManageable(Node) then
    Exit;
  State := AcpiDevicePowerState(CompanionOf(Node));
  if State <= AcpiStateD3Cold then
    Result := State;
end;

{ acpi_pci_wakeup with acpi_pci_propagate_wakeup: the function's
  companion when it can wake, else the first bridge above (or the root
  bridge) that can. }
function PlatformSetWake(Node: PDeviceNode; Enable: Boolean): Boolean;
var
  Above: PDeviceNode;
begin
  Result := True;
  if (CompanionOf(Node) <> nil) and AcpiDeviceCanWake(CompanionOf(Node)) then
    Exit(SetAcpiDeviceWake(CompanionOf(Node), Enable));
  Above := Node^.Parent;
  while Above <> nil do
  begin
    if (Above^.FirmwareCompanion <> nil) and AcpiDeviceCanWake(Above^.FirmwareCompanion) then
      Exit(SetAcpiDeviceWake(Above^.FirmwareCompanion, Enable));
    if Above^.Bus <> DeviceBusPci then
      Break;
    Above := Above^.Parent;
  end;
end;

{ device_can_wakeup: PME (pci_pm_init) or the companion's _PRW. }
function CanWakeup(Node: PDeviceNode; Power: PPciPower): Boolean;
begin
  Result := (Power^.PmeSupport <> 0) or ((CompanionOf(Node) <> nil) and AcpiDeviceCanWake(CompanionOf(Node)));
end;

{ --- States ----------------------------------------------------------------- }

{ pci_update_current_state. }
procedure UpdateCurrentState(Node: PDeviceNode; Pci: PPciDevice; Power: PPciPower; State: Byte);
var
  Control: Word;
begin
  if PlatformState(Node) = PciStateD3Cold then
    Power^.CurrentState := PciStateD3Cold
  else if Power^.Capability <> 0 then
  begin
    Control := PciRead16(Pci, Power^.Capability + PmControl);
    if Control = $FFFF then
      Power^.CurrentState := PciStateD3Cold
    else
      Power^.CurrentState := Control and PmControlStateMask;
  end
  else
    Power^.CurrentState := State;
end;

{ pci_platform_power_transition. }
function PlatformTransition(Node: PDeviceNode; Pci: PPciDevice; Power: PPciPower; State: Byte): Boolean;
begin
  Result := PlatformSetState(Node, State);
  if Result then
    UpdateCurrentState(Node, Pci, Power, State)
  else if Power^.Capability = 0 then
    Power^.CurrentState := PciStateD0;
end;

{ pci_dev_wait: until the command register reads as something other
  than all ones, the delay doubling from 1 ms. }
function WaitUntilReady(Pci: PPciDevice; Timeout: LongWord): Boolean;
var
  Delay: LongWord;
begin
  Delay := 1;
  repeat
    if Pci^.Removed then
      Exit(False);
    if PciRead32(Pci, PciConfigurationCommand) <> $FFFFFFFF then
      Exit(True);
    if Delay > Timeout then
      Exit(False);
    SleepMilliseconds(Delay);
    Delay := Delay * 2;
  until False;
end;

{ pci_power_up: 1 when the configuration must be written back, 0 done,
  -1 failed. }
function PowerUp(Node: PDeviceNode; Pci: PPciDevice; Power: PPciPower): LongInt;
var
  Control: Word;
  State: Byte;
  NeedRestore: Boolean;
begin
  PlatformSetState(Node, PciStateD0);
  if Power^.Capability = 0 then
  begin
    State := PlatformState(Node);
    if State = PciStateUnknown then
      Power^.CurrentState := PciStateD0
    else
      Power^.CurrentState := State;
    Exit(-1);
  end;
  if Pci^.Removed then
  begin
    Power^.CurrentState := PciStateD3Cold;
    Exit(-1);
  end;
  Control := PciRead16(Pci, Power^.Capability + PmControl);
  if Control = $FFFF then
  begin
    Power^.CurrentState := PciStateD3Cold;
    Exit(-1);
  end;
  State := Control and PmControlStateMask;
  NeedRestore := ((State = PciStateD3Hot) or (Power^.CurrentState >= PciStateD3Hot)) and
    ((Control and PmControlNoSoftReset) = 0);
  if State <> PciStateD0 then
  begin
    { The whole word 0: PME_Status untouched, PME_En off, D0. }
    PciWrite16(Pci, Power^.Capability + PmControl, 0);
    if State = PciStateD3Hot then
    begin
      SleepMilliseconds(D3HotWaitMilliseconds);
      if ((Control and PmControlNoSoftReset) = 0) and not WaitUntilReady(Pci, ResetReadyPollMilliseconds) then
      begin
        Power^.CurrentState := PciStateD3Cold;
        Exit(-1);
      end;
    end
    else if State = PciStateD2 then
      { PCI_PM_D2_DELAY: 200 us. }
      SleepMilliseconds(1);
  end;
  Power^.CurrentState := PciStateD0;
  if NeedRestore then
    Result := 1
  else
    Result := 0;
end;

{ pci_set_low_power_state. }
function SetLowPowerState(Pci: PPciDevice; Power: PPciPower; State: Byte): Boolean;
var
  Control: Word;
begin
  if Power^.Capability = 0 then
    Exit(False);
  if (Power^.CurrentState <= PciStateD3Cold) and (Power^.CurrentState > State) then
    Exit(False);
  if ((State = PciStateD1) and not Power^.D1Support) or ((State = PciStateD2) and not Power^.D2Support) then
    Exit(False);
  if Power^.CurrentState = State then
    Exit(True);
  Control := PciRead16(Pci, Power^.Capability + PmControl);
  if Control = $FFFF then
  begin
    Power^.CurrentState := PciStateD3Cold;
    Exit(False);
  end;
  { PME_Status is write-one-to-clear: not written back as read. }
  Control := (Control and not (PmControlStateMask or PmControlPmeStatus)) or State;
  PciWrite16(Pci, Power^.Capability + PmControl, Control);
  if State = PciStateD3Hot then
    SleepMilliseconds(D3HotWaitMilliseconds)
  else if State = PciStateD2 then
    SleepMilliseconds(1);
  Control := PciRead16(Pci, Power^.Capability + PmControl);
  Power^.CurrentState := Control and PmControlStateMask;
  Result := True;
end;

{ The functions below a bridge whose power went: D3cold too
  (__pci_bus_set_current_state). }
procedure MarkBelowD3Cold(Node: PDeviceNode);
var
  Child: PDeviceNode;
  Power: PPciPower;
begin
  Child := Node^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Bus = DeviceBusPci) and (PciOfNode(Child) <> nil) then
    begin
      Power := PowerOf(PciOfNode(Child));
      if Power <> nil then
        Power^.CurrentState := PciStateD3Cold;
      MarkBelowD3Cold(Child);
    end;
    Child := Child^.NextSibling;
  end;
end;

{ __pci_set_power_state for the low states. }
function SetPowerState(Node: PDeviceNode; Pci: PPciDevice; Power: PPciPower; State: Byte): Boolean;
var
  Native: Boolean;
begin
  if State > PciStateD3Cold then
    State := PciStateD3Cold;
  if Power^.CurrentState = State then
    Exit(True);
  if State = PciStateD0 then
    Exit(PowerUp(Node, Pci, Power) >= 0);
  if State = PciStateD3Cold then
  begin
    { D3hot the native way, then D3cold through the platform. }
    Native := SetLowPowerState(Pci, Power, PciStateD3Hot);
    if not PlatformTransition(Node, Pci, Power, PciStateD3Cold) then
      Exit(Native);
    if Power^.CurrentState = PciStateD3Cold then
      MarkBelowD3Cold(Node);
  end
  else
  begin
    Native := SetLowPowerState(Pci, Power, State);
    if not PlatformTransition(Node, Pci, Power, State) then
      Exit(Native);
  end;
  Result := True;
end;

{ pci_target_state. }
function TargetState(Node: PDeviceNode; Power: PPciPower; Wakeup: Boolean): Byte;
var
  Deepest: Byte;
  State: Byte;
begin
  if PlatformManageable(Node) then
  begin
    { acpi_pci_choose_state. }
    if Power^.D3ColdAllowed then
      Deepest := AcpiStateD3Cold
    else
      Deepest := AcpiStateD3Hot;
    State := ChooseAcpiDeviceState(CompanionOf(Node), Deepest);
    if State > AcpiStateD3Cold then
      Exit(PciStateD3Hot);
    Exit(State);
  end;
  if Power^.CurrentState = PciStateD3Cold then
    Exit(PciStateD3Cold);
  if Power^.Capability = 0 then
    Exit(PciStateD0);
  if Wakeup and (Power^.PmeSupport <> 0) then
  begin
    State := PciStateD3Hot;
    while (State > 0) and ((Power^.PmeSupport and (1 shl State)) = 0) do
      Dec(State);
    if State > 0 then
      Exit(State);
    if (Power^.PmeSupport and 1) <> 0 then
      Exit(PciStateD0);
  end;
  Result := PciStateD3Hot;
end;

function PciFunctionSuspendState(Node: PDeviceNode): Byte;
var
  Power: PPciPower;
begin
  Power := PowerOf(PciOfNode(Node));
  if Power = nil then
    Exit(PciStateD0);
  Result := TargetState(Node, Power, False);
end;

function DescribePciWake(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt; out Capable, Armed: Boolean): Boolean;
var
  Power: PPciPower;
  State: Byte;
  First: Boolean;
begin
  Text[0] := #0;
  Capable := False;
  Armed := False;
  Power := PowerOf(PciOfNode(Node));
  if Power = nil then
    Exit(False);
  Capable := CanWakeup(Node, Power);
  Armed := Power^.WakePrepared;
  if Power^.PmeSupport <> 0 then
  begin
    AppendText(Text, Capacity, 'PME from ');
    First := True;
    for State := PciStateD0 to PciStateD3Cold do
      if (Power^.PmeSupport and (1 shl State)) <> 0 then
      begin
        if not First then
          AppendText(Text, Capacity, ', ');
        AppendText(Text, Capacity, PciStateName(State));
        First := False;
      end;
  end;
  if (CompanionOf(Node) <> nil) and AcpiDeviceCanWake(CompanionOf(Node)) then
  begin
    if Text[0] <> #0 then
      AppendText(Text, Capacity, '; ');
    AppendText(Text, Capacity, 'ACPI wake (_PRW)');
  end;
  if not Capable then
    AppendText(Text, Capacity, 'cannot wake');
  if Armed then
    AppendText(Text, Capacity, '; armed');
  Result := True;
end;

function PciFunctionRunWake(Node: PDeviceNode): Boolean;
var
  Power: PPciPower;
  Above: PDeviceNode;
begin
  Result := False;
  Power := PowerOf(PciOfNode(Node));
  if (Power = nil) or (Power^.PmeSupport = 0) then
    Exit;
  if not PmeCapable(Power, TargetState(Node, Power, True)) then
    Exit;
  if CanWakeup(Node, Power) then
    Exit(True);
  Above := Node^.Parent;
  while (Above <> nil) and (Above^.Bus = DeviceBusPci) and (PciOfNode(Above) <> nil) do
  begin
    if CanWakeup(Above, PowerOf(PciOfNode(Above))) then
      Exit(True);
    Above := Above^.Parent;
  end;
  { The root bus's bridge. }
  Result := (Above <> nil) and (Above^.FirmwareCompanion <> nil) and AcpiDeviceCanWake(Above^.FirmwareCompanion);
end;

{ --- PME ---------------------------------------------------------------------- }

{ pci_pme_active. }
procedure PmeActive(Pci: PPciDevice; Power: PPciPower; Enable: Boolean);
var
  Control: Word;
begin
  if Power^.PmeSupport = 0 then
    Exit;
  Control := PciRead16(Pci, Power^.Capability + PmControl);
  { PME_Status cleared by writing 1 to it. }
  Control := Control or PmControlPmeStatus or PmControlPmeEnable;
  if not Enable then
    Control := Control and not PmControlPmeEnable;
  PciWrite16(Pci, Power^.Capability + PmControl, Control);
  if Power^.PmePoll then
    Power^.PmeListed := Enable;
end;

{ pci_pme_restore. }
procedure PmeRestore(Pci: PPciDevice; Power: PPciPower);
var
  Control: Word;
begin
  if Power^.PmeSupport = 0 then
    Exit;
  Control := PciRead16(Pci, Power^.Capability + PmControl);
  if Power^.WakePrepared then
    Control := (Control or PmControlPmeEnable) and not PmControlPmeStatus
  else
    Control := (Control and not PmControlPmeEnable) or PmControlPmeStatus;
  PciWrite16(Pci, Power^.Capability + PmControl, Control);
end;

{ pci_check_pme_status: True when it signaled a PME with PME enabled
  (cleared, and PME turned off against a flood). }
function CheckPmeStatus(Pci: PPciDevice; Power: PPciPower): Boolean;
var
  Control: Word;
begin
  Result := False;
  if Power^.Capability = 0 then
    Exit;
  Control := PciRead16(Pci, Power^.Capability + PmControl);
  if (Control = $FFFF) or ((Control and PmControlPmeStatus) = 0) then
    Exit;
  if (Control and PmControlPmeEnable) <> 0 then
  begin
    Control := Control and not PmControlPmeEnable;
    Result := True;
  end;
  PciWrite16(Pci, Power^.Capability + PmControl, Control);
end;

{ pci_power_manageable: no subordinate bus, or a bridge that may go to
  D3. }
function PowerManageable(Node: PDeviceNode): Boolean;
begin
  Result := ((Node^.PciHeaderType and $7F) <> 1) or PciBridgeD3Possible(Node);
end;

{ __pci_enable_wake. }
function EnableWake(Node: PDeviceNode; Pci: PPciDevice; Power: PPciPower; State: Byte; Enable: Boolean): Boolean;
var
  Failed: Boolean;
begin
  Result := True;
  if not PowerManageable(Node) then
    Exit;
  if Enable = Power^.WakePrepared then
    Exit;
  if Enable then
  begin
    { PME on if it can signal from the state, or from D3cold (the
      hierarchy above may cut its power). }
    Failed := not (PmeCapable(Power, State) or PmeCapable(Power, PciStateD3Cold));
    if not Failed then
      PmeActive(Pci, Power, True);
    { Without PME, the platform's answer is the answer. }
    if not PlatformSetWake(Node, True) and Failed then
      Exit(False);
    Power^.WakePrepared := True;
  end
  else
  begin
    PlatformSetWake(Node, False);
    PmeActive(Pci, Power, False);
    Power^.WakePrepared := False;
  end;
end;

procedure WakePciFunctionFromD3(Node: PDeviceNode; Enable: Boolean);
var
  Pci: PPciDevice;
  Power: PPciPower;
begin
  Pci := PciOfNode(Node);
  Power := PowerOf(Pci);
  if Power = nil then
    Exit;
  if PmeCapable(Power, PciStateD3Cold) then
    EnableWake(Node, Pci, Power, PciStateD3Cold, Enable)
  else
    EnableWake(Node, Pci, Power, PciStateD3Hot, Enable);
end;

{ pci_pme_wakeup: a resume asked when it signaled. }
procedure WakeIfSignaled(Node: PDeviceNode);
var
  Pci: PPciDevice;
  Power: PPciPower;
begin
  Pci := PciOfNode(Node);
  Power := PowerOf(Pci);
  if (Power <> nil) and CheckPmeStatus(Pci, Power) then
    RequestDevicePowerResume(Node);
end;

procedure WakeBelow(Node: PDeviceNode);
var
  Child: PDeviceNode;
begin
  Child := Node^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Bus = DeviceBusPci) and (PciOfNode(Child) <> nil) and (Child^.State <> DeviceStateRemoved) then
    begin
      WakeIfSignaled(Child);
      WakeBelow(Child);
    end;
    Child := Child^.NextSibling;
  end;
end;

{ pci_pme_list_scan: every second, each suspended function with PME
  enabled, its bridge up and in D0, not in D3cold itself. }
procedure ScanPme;
var
  Index: Integer;
  Node: PDeviceNode;
  Bridge: PDeviceNode;
  Held: Boolean;
  BridgePower: PPciPower;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    if not States[Index].PmeListed or not States[Index].PmePoll then
      Continue;
    Node := FindPciNode(PciDeviceAt(Index));
    if (Node = nil) or (Node^.State = DeviceStateRemoved) then
      Continue;
    Bridge := Node^.Parent;
    Held := False;
    if (Bridge <> nil) and (Bridge^.Bus = DeviceBusPci) and (PciOfNode(Bridge) <> nil) then
    begin
      if not HoldDevicePowerIfActive(Bridge) then
        Continue;
      Held := True;
      BridgePower := PowerOf(PciOfNode(Bridge));
      if (BridgePower <> nil) and (BridgePower^.CurrentState <> PciStateD0) then
      begin
        ReleaseDevicePowerIdle(Bridge);
        Continue;
      end;
    end;
    if DevicePowerIsSuspended(Node) and (States[Index].CurrentState <> PciStateD3Cold) then
      WakeIfSignaled(Node);
    if Held then
      ReleaseDevicePowerIdle(Bridge);
  end;
end;

{ The PCI function's node, or the root bus's, whose companion is
  Companion. }
function PciNodeOfCompanion(Companion: Pointer): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  Result := nil;
  for Index := DeviceNodeCount - 1 downto 0 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node = nil) or (Node^.FirmwareCompanion <> Companion) or (Node^.State = DeviceStateRemoved) then
      Continue;
    if Node^.Bus = DeviceBusPci then
      Exit(Node);
    if (Node^.FirstChild <> nil) and (Node^.FirstChild^.Bus = DeviceBusPci) then
      Result := Node;
  end;
end;

{ pci_acpi_wake_dev and pci_acpi_wake_bus, for the notifications noted. }
procedure HandleWakeNotes;
var
  Taken: array[0..MaximumWakeNotes - 1] of Pointer;
  Count: LongInt;
  Index: LongInt;
  Level: TPriorityLevel;
  Node: PDeviceNode;
  Power: PPciPower;
begin
  Level := AcquireSpinLock(WakeLock);
  Count := WakeNoteCount;
  for Index := 0 to Count - 1 do
    Taken[Index] := WakeNotes[Index];
  WakeNoteCount := 0;
  ReleaseSpinLock(WakeLock, Level);
  for Index := 0 to Count - 1 do
  begin
    Node := PciNodeOfCompanion(Taken[Index]);
    if Node = nil then
      Continue;
    if (Node^.Bus = DeviceBusPci) and (PciOfNode(Node) <> nil) then
    begin
      Power := PowerOf(PciOfNode(Node));
      Power^.PmePoll := False;
      if Power^.CurrentState <> PciStateD3Cold then
        CheckPmeStatus(PciOfNode(Node), Power);
      RequestDevicePowerResume(Node);
      if Power^.CurrentState <> PciStateD3Cold then
        WakeBelow(Node);
    end
    else
      { A root bridge: whatever below signaled. }
      WakeBelow(Node);
  end;
end;

procedure PollPci;
begin
  HandleWakeNotes;
  ScanPme;
end;

{ Notify(device, 2) while AML runs: noted only, for the thread. }
function NoteWakeNotify(Node: Pointer; Value: QWord): Boolean;
var
  Level: TPriorityLevel;
begin
  Result := False;
  if Value <> NotifyDeviceWake then
    Exit;
  Level := AcquireSpinLock(WakeLock);
  if WakeNoteCount < MaximumWakeNotes then
  begin
    WakeNotes[WakeNoteCount] := Node;
    Inc(WakeNoteCount);
  end;
  ReleaseSpinLock(WakeLock, Level);
  PollRuntimePowerSoon;
end;

{ --- Bridges ------------------------------------------------------------------ }

function BiosYearOf: LongInt;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Date: array[0..31] of Char;
  Position: LongInt;
  Slash: LongInt;
  Year: LongInt;
begin
  if BiosYearRead then
    Exit(BiosYear);
  BiosYearRead := True;
  BiosYear := -1;
  Table := ReportedSmbiosTable(Header);
  if (Table = nil) or not FindSmbiosString(Table, Header.TableLength, 0, 8, @Date[0], SizeOf(Date)) then
    Exit(BiosYear);
  { dmi_get_date: the year after the last '/', two digits counted from
    1996. }
  Slash := -1;
  Position := 0;
  while Date[Position] <> #0 do
  begin
    if Date[Position] = '/' then
      Slash := Position;
    Inc(Position);
  end;
  if Slash < 0 then
    Exit(0);
  Year := 0;
  Position := Slash + 1;
  while Date[Position] in ['0'..'9'] do
  begin
    Year := Year * 10 + Ord(Date[Position]) - Ord('0');
    Inc(Position);
    if Year > 9999 then
      Break;
  end;
  if (Position > Slash + 1) and (Year < 100) then
  begin
    Inc(Year, 1900);
    if Year < 1996 then
      Inc(Year, 100);
  end;
  if Year > 9999 then
    Year := 0;
  BiosYear := Year;
  Result := BiosYear;
end;

function Contains(Text, Part: PChar): Boolean;
var
  Start: LongInt;
  Index: LongInt;
begin
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Index := 0;
    while (Part[Index] <> #0) and (Text[Start + Index] = Part[Index]) do
      Inc(Index);
    if Part[Index] = #0 then
      Exit(True);
    Inc(Start);
  end;
  Result := Part[0] = #0;
end;

{ bridge_d3_blacklist (DMI_MATCH: the field contains the text). }
function BoardIsListed: Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Vendor: array[0..63] of Char;
  Name: array[0..63] of Char;
  Version: array[0..63] of Char;
begin
  if BiosYearRead then
    Exit(BoardListed);
  BiosYearOf;
  BoardListed := False;
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Exit(False);
  Vendor[0] := #0;
  Name[0] := #0;
  Version[0] := #0;
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeBoard, 4, @Vendor[0], SizeOf(Vendor));
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeBoard, 5, @Name[0], SizeOf(Name));
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeBoard, 6, @Version[0], SizeOf(Version));
  BoardListed :=
    (Contains(@Vendor[0], 'Gigabyte Technology Co., Ltd.') and Contains(@Name[0], 'X299 DESIGNARE EX-CF')) or
    (Contains(@Vendor[0], 'Elo Touch Solutions') and Contains(@Name[0], 'Geminilake') and
      Contains(@Version[0], 'Continental Z2')) or
    (Contains(@Vendor[0], 'Hewlett-Packard') and Contains(@Name[0], '1972') and Contains(@Version[0], '95.33'));
  Result := BoardListed;
end;

function ExpressTypeOf(Pci: PPciDevice; out Flags: Word; out Offset: Word): Word;
begin
  Result := $FFFF;
  Flags := 0;
  Offset := FindPciCapability(Pci, PciCapabilityExpress);
  if Offset = 0 then
    Exit;
  Flags := PciRead16(Pci, Offset + ExpressFlags);
  Result := (Flags and ExpressFlagsType) shr 4;
end;

function PciBridgeD3Possible(Node: PDeviceNode): Boolean;
var
  Pci: PPciDevice;
  Power: PPciPower;
  PortType: Word;
  Flags: Word;
  Offset: Word;
  HotPlug: Boolean;
begin
  Result := False;
  Pci := PciOfNode(Node);
  Power := PowerOf(Pci);
  if Power = nil then
    Exit;
  if Power^.BridgeD3Known then
    Exit(Power^.BridgeD3Possible);
  Power^.BridgeD3Known := True;
  PortType := ExpressTypeOf(Pci, Flags, Offset);
  if not (PortType in [ExpressTypeRootPort, ExpressTypeUpstream, ExpressTypeDownstream]) then
    Exit;
  HotPlug := ((Flags and ExpressFlagsSlot) <> 0) and
    ((PciRead32(Pci, Offset + ExpressSlotCapabilities) and ExpressSlotHotPlugCapable) <> 0);
  { Hot plug ports: kept up (see above; Linux lets the platform or a
    Thunderbolt controller allow them, and refuses the rest on x86). }
  if HotPlug then
    Exit;
  { acpi_pci_bridge_d3 needs a hot plug port: nothing for the others. }
  if BoardIsListed then
    Exit;
{$ifdef CPUX86_64}
  if BiosYearOf < 2015 then
    Exit;
{$endif}
  Power^.BridgeD3Possible := True;
  Result := True;
end;

{ pci_dev_check_d3cold over what is below: each function allowed
  D3cold, a wake capable one able to signal PME from it, a bridge one
  that may go to D3. }
function BelowAllowsD3(Node: PDeviceNode): Boolean;
var
  Child: PDeviceNode;
  Power: PPciPower;
begin
  Result := True;
  Child := Node^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Bus = DeviceBusPci) and (PciOfNode(Child) <> nil) and (Child^.State <> DeviceStateRemoved) then
    begin
      Power := PowerOf(PciOfNode(Child));
      if not Power^.D3ColdAllowed then
        Exit(False);
      if not PowerManageable(Child) then
        Exit(False);
      if not BelowAllowsD3(Child) then
        Exit(False);
    end;
    Child := Child^.NextSibling;
  end;
end;

function PciPortMaySuspend(Node: PDeviceNode): Boolean;
begin
  Result := PciBridgeD3Possible(Node) and BelowAllowsD3(Node);
end;

procedure SetUpPciPortRuntimePower(Node: PDeviceNode);
begin
  if not PciBridgeD3Possible(Node) then
    Exit;
  DeviceSupportsRuntimePower(Node);
  SetDevicePowerDelay(Node, PortAutosuspendMilliseconds);
  MarkDevicePowerBusy(Node);
  AllowDevicePowerDown(Node);
end;

{ --- The bus's routines -------------------------------------------------------- }

procedure SaveState(Pci: PPciDevice; Power: PPciPower);
begin
  SavePciFunctionConfiguration(Pci, Power^.Saved);
  Power^.StateSaved := True;
end;

{ pci_restore_state. }
procedure RestoreState(Pci: PPciDevice; Power: PPciPower);
begin
  if not Power^.StateSaved then
    Exit;
  RestorePciFunctionConfiguration(Pci, Power^.Saved);
  Power^.StateSaved := False;
end;

{ pci_finish_runtime_suspend. }
procedure FinishRuntimeSuspend(Node: PDeviceNode; Pci: PPciDevice; Power: PPciPower);
var
  Target: Byte;
begin
  Target := TargetState(Node, Power, CanWakeup(Node, Power));
  EnableWake(Node, Pci, Power, Target, PciFunctionRunWake(Node));
  if not SetPowerState(Node, Pci, Power, Target) then
    EnableWake(Node, Pci, Power, Target, False);
end;

function BusSuspend(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Pci: PPciDevice;
  Power: PPciPower;
  Previous: Byte;
begin
  Pci := PciOfNode(Node);
  Power := PowerOf(Pci);
  if Power = nil then
    Exit(RuntimePowerDone);
  { Unbound: left in D0, its configuration kept in case the bridge
    above cuts the power. }
  if Node^.Driver = nil then
  begin
    SaveState(Pci, Power);
    Exit(RuntimePowerDone);
  end;
  Previous := Power^.CurrentState;
  Power^.StateSaved := False;
  if Assigned(Node^.Driver^.RuntimeSuspend) then
  begin
    Result := CallDriverRuntimeSuspend(Node);
    if Result <> RuntimePowerDone then
      Exit;
    { The driver set the state itself. }
    UpdateCurrentState(Node, Pci, Power, Previous);
    if not Power^.StateSaved and (Power^.CurrentState <> PciStateD0) and
       (Power^.CurrentState <> PciStateUnknown) then
      Exit(RuntimePowerDone);
  end;
  if not Power^.StateSaved then
  begin
    SaveState(Pci, Power);
    FinishRuntimeSuspend(Node, Pci, Power);
  end;
  Result := RuntimePowerDone;
end;

{ The first function below Bridge and pci_bus_max_d3cold_delay: 100 ms
  if any function below has the power management capability (its
  d3cold_delay, pci_pm_init's PCI_PM_D3COLD_WAIT), else 0. }
function FirstChildAndDelay(Bridge: PDeviceNode; out First: PPciDevice): LongWord;
var
  Child: PDeviceNode;
  Power: PPciPower;
begin
  Result := 0;
  First := nil;
  Child := Bridge^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Bus = DeviceBusPci) and (PciOfNode(Child) <> nil) and (Child^.State <> DeviceStateRemoved) then
    begin
      if First = nil then
        First := PciOfNode(Child);
      Power := PowerOf(PciOfNode(Child));
      if (Power <> nil) and (Power^.Capability <> 0) then
        Result := D3ColdWaitMilliseconds;
    end;
    Child := Child^.NextSibling;
  end;
end;

{ pcie_wait_for_link_status for an active link: Data Link Layer Link
  Active within PCIE_LINK_RETRAIN_TIMEOUT_MS. }
function WaitForLinkActive(Pci: PPciDevice; Offset: Word): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    if (PciRead16(Pci, Offset + ExpressLinkStatus) and ExpressLinkActive) <> 0 then
      Exit(True);
    if Waited >= LinkTrainMilliseconds then
      Exit(False);
    SleepMilliseconds(LinkPollMilliseconds);
    Inc(Waited, LinkPollMilliseconds);
  until False;
end;

{ pci_bridge_wait_for_secondary_bus: the functions below a bridge that
  came out of D3cold given the time PCI Express asks (100 ms, after the
  link is up on a port faster than 5 GT/s), then waited for until their
  configuration space answers (pci_dev_wait). False when the link did not
  come up or the first function never answered. }
function WaitForSecondaryBus(Node: PDeviceNode): Boolean;
var
  Pci: PPciDevice;
  First: PPciDevice;
  Delay: LongWord;
  PortType: Word;
  Flags: Word;
  Offset: Word;
  LinkCapabilities: LongWord;
  LinkCapabilities2: LongWord;
  ActiveReporting: Boolean;
begin
  Result := True;
  Pci := PciOfNode(Node);
  if (Pci = nil) or Pci^.Removed then
    Exit;
  Delay := FirstChildAndDelay(Node, First);
  if (First = nil) or (Delay = 0) then
    Exit;
  PortType := ExpressTypeOf(Pci, Flags, Offset);
  if Offset = 0 then
  begin
    { Conventional PCI and PCI-X. }
    SleepMilliseconds(ConventionalBusWaitMilliseconds + Delay);
    Exit;
  end;
  if not (PortType in [ExpressTypeRootPort, ExpressTypeDownstream, ExpressTypeToPciBridge]) then
    Exit;
  LinkCapabilities := PciRead32(Pci, Offset + ExpressLinkCapabilities);
  LinkCapabilities2 := 0;
  if (Flags and ExpressFlagsVersion) >= 2 then
    LinkCapabilities2 := PciRead32(Pci, Offset + ExpressLinkCapabilities2);
  ActiveReporting := (LinkCapabilities and ExpressLinkActiveReporting) <> 0;
  { pcie_get_speed_cap: the speeds vector when there is one. }
  if ((LinkCapabilities2 <> 0) and ((LinkCapabilities2 and ExpressLinkSpeedsAbove5GT) = 0)) or
     ((LinkCapabilities2 = 0) and ((LinkCapabilities and ExpressLinkSpeedMask) <= ExpressLinkSpeed5GT)) then
  begin
    SleepMilliseconds(Delay);
    if WaitUntilReady(First, ResetWaitMilliseconds - Delay) then
      Exit(True);
    { Link active reporting tells a function that is gone. }
    if not ActiveReporting or ((PciRead16(Pci, Offset + ExpressLinkStatus) and ExpressLinkActive) = 0) then
      Exit(False);
    Exit(WaitUntilReady(First, ResetReadyPollMilliseconds - ResetWaitMilliseconds));
  end;
  { pcie_wait_for_link_delay: without link active reporting 1000 ms more. }
  if not ActiveReporting then
    SleepMilliseconds(LinkTrainMilliseconds + Delay)
  else
  begin
    SleepMilliseconds(LinkDetectMilliseconds);
    if not WaitForLinkActive(Pci, Offset) then
      Exit(False);
    SleepMilliseconds(Delay);
  end;
  Result := WaitUntilReady(First, ResetReadyPollMilliseconds - Delay);
end;

function WaitForPciFunctionReady(Pci: PPciDevice; Timeout: LongWord): Boolean;
begin
  Result := WaitUntilReady(Pci, Timeout);
end;

function WaitForPciSecondaryBus(Bridge: PDeviceNode): Boolean;
begin
  Result := WaitForSecondaryBus(Bridge);
end;

{ The bridge's part after D3cold (pci_pm_bridge_power_up_actions): the
  secondary bus given its time, what is below asked to resume; if the
  link did not come back, nothing below is resumed (Linux marks it
  disconnected). }
procedure BridgePowerUpActions(Node: PDeviceNode);
var
  Child: PDeviceNode;
begin
  if (Node^.PciHeaderType and $7F) <> 1 then
    Exit;
  if not WaitForSecondaryBus(Node) then
  begin
    DebugBeginMessage;
    DebugWriteTag('pci');
    DebugWrite(@Node^.Location[0]);
    DebugWriteLine(': the link below did not come back after D3cold; what is below is not resumed');
    DebugEndMessage;
    Exit;
  end;
  Child := Node^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Bus = DeviceBusPci) and (Child^.State <> DeviceStateRemoved) then
      RequestDevicePowerResume(Child);
    Child := Child^.NextSibling;
  end;
end;

function BusResume(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Pci: PPciDevice;
  Power: PPciPower;
  Previous: Byte;
begin
  Pci := PciOfNode(Node);
  Power := PowerOf(Pci);
  if Power = nil then
    Exit(RuntimePowerDone);
  Previous := Power^.CurrentState;
  { pci_pm_default_resume_early: D0, the configuration back, PME as it
    was set. }
  if (PowerUp(Node, Pci, Power) < 0) and (Power^.CurrentState <> PciStateD0) then
  begin
    Power^.StateSaved := False;
    Exit(RuntimePowerFailed);
  end;
  RestoreState(Pci, Power);
  PmeRestore(Pci, Power);
  if Node^.Driver = nil then
    Exit(RuntimePowerDone);
  { pci_pm_default_resume: wake off. }
  EnableWake(Node, Pci, Power, PciStateD0, False);
  if Previous = PciStateD3Cold then
    BridgePowerUpActions(Node);
  if PciRead32(Pci, PciConfigurationCommand) = $FFFFFFFF then
    Exit(RuntimePowerFailed);
  Result := CallDriverRuntimeResume(Node);
end;

function BusIdle(Node: PDeviceNode): Boolean;
begin
  { Unbound: may "suspend" (stays in D0). }
  if Node^.Driver = nil then
    Exit(True);
  Result := CallDriverRuntimeIdle(Node);
end;

{ local_pci_probe's pm_runtime_get_sync; the function brought to D0
  first if the firmware or a failed resume left it lower. }
procedure BusBeforeStart(Node: PDeviceNode);
var
  Pci: PPciDevice;
  Power: PPciPower;
  Answer: LongInt;
begin
  Pci := PciOfNode(Node);
  Power := PowerOf(Pci);
  if (Power <> nil) and (Power^.CurrentState <> PciStateD0) and DevicePowerIsActive(Node) then
  begin
    Answer := PowerUp(Node, Pci, Power);
    if Answer > 0 then
      RestoreState(Pci, Power);
  end;
  HoldDevicePowerForDriver(Node);
end;

function BusDescribeState(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt): Boolean;
var
  Power: PPciPower;
begin
  Power := PowerOf(PciOfNode(Node));
  { A function without the capability too: D0, or D3cold through its
    companion (pci_update_current_state). }
  Result := Power <> nil;
  if Result then
    CopyText(Text, PciStateName(Power^.CurrentState), Capacity);
end;

procedure PreparePciNodePower(Node: PDeviceNode);
var
  Pci: PPciDevice;
  Power: PPciPower;
begin
  Pci := PciOfNode(Node);
  Power := PowerOf(Pci);
  if Power = nil then
    Exit;
  { The PME function off until a suspend wants it. }
  if Power^.PmeSupport <> 0 then
    PmeActive(Pci, Power, False);
  ForbidDevicePowerDown(Node);
  SetDevicePowerActive(Node);
  EnableDevicePower(Node);
end;

procedure PreparePciCompanionPower(Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.FirmwareCompanion <> nil) then
    AcpiDevicePowerState(Node^.FirmwareCompanion);
end;

procedure InitializePciPower;
var
  Operations: TRuntimePowerBusOperations;
begin
  InitializeSpinLock(WakeLock);
  Operations.Bus := DeviceBusPci;
  Operations.BeforeStart := @BusBeforeStart;
  Operations.AfterRemove := nil;
  Operations.Suspend := @BusSuspend;
  Operations.Resume := @BusResume;
  Operations.Idle := @BusIdle;
  Operations.DescribeState := @BusDescribeState;
  Operations.NoDirectComplete := False;
  RegisterRuntimePowerBus(Operations);
  RegisterRuntimePowerPoll(@PollPci, PmeTimeoutMilliseconds);
  RegisterNotifyHandler(@NoteWakeNotify);
end;

end.
