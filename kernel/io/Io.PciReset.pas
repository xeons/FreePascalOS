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
  Resetting a PCI function (migration phase 9; docs/architecture/
  driver-framework-recovery.md, "What recovery does", step 4), as
  Linux's drivers/pci/pci.c: pci_reset_function with its methods in
  pci_reset_fn_methods' order, each probed first (pci_init_reset_methods)
  and the first that works ending the reset:

    device_specific  the quirks' resets (quirks.c, pci_dev_reset_methods)
                     for the devices of the targets' kind: Samsung's
                     NVMe a804 disabled before its FLR
                     (nvme_disable_and_flr), Intel's 0953 and 0a54 and
                     Solidigm's f1ac given 250 ms after it
                     (delay_250ms_after_flr)
    acpi             the companion's _RST (pci_dev_acpi_reset)
    flr              PCI Express function level reset (pcie_reset_flr,
                     pcie_flr): pending transactions waited for, BCR_FLR
                     set, 100 ms, then until it answers
    af_flr           the conventional advanced features' FLR (pci_af_flr)
    pm               D3hot and back to D0 where No_Soft_Reset is clear
                     (pci_pm_reset), d3hot_delay after each
    bus              a secondary bus reset of the bridge above a function
                     alone on its bus (pci_parent_bus_reset,
                     pci_reset_secondary_bus: 2 ms of reset, then
                     pci_bridge_wait_for_secondary_bus)

  around which the function is saved and disabled (pci_dev_save_and_
  disable: D0, its configuration saved, its command register cleared
  but for INTx disable) and restored after (pci_dev_restore).

  The quirks that take methods away are Linux's: no FLR on AMD's
  Starship and Matisse audio and USB, 7901, its NPUs, Intel's 82579LM
  and V, MediaTek's MT7922 and MT7925 (quirk_no_flr); no bus reset on
  Atheros' AR9xxx and QCA988x, Qualcomm's WCN6855, WCN7850 and SDX62,
  NVIDIA's GB10 ports and 2340 family, ASMedia's 1164
  (quirk_no_bus_reset); no PM reset for AMD's display functions not on
  a root bus (quirk_no_pm_reset); Samsung's a80c and a80d waited for
  after an FLR though they claim Immediate Readiness
  (quirk_no_imm_ready). A hot plug slot's own reset
  (pci_dev_reset_slot_function) and CXL's bus reset are not built; a
  bus reset below a hot plug port keeps the port's rescans from taking
  its link down for a removal (Io.PciHotplug.BeginPciLinkReset), what
  pciehp_reset_slot does for Linux by masking the slot's link events.

  The recovery ladder asks for the function's reset first, and for the
  strongest the bus offers (the bus method, when there is one) after a
  recovery that did not hold. Passive level; the caller has stopped the
  function's driver and fenced the function.
}
unit Io.PciReset;

{$mode objfpc}

interface

uses
  Io.DeviceNodes;

type
  TPciResetMethod = (PciResetDeviceSpecific, PciResetAcpi, PciResetFunctionLevel, PciResetAdvancedFeatures,
    PciResetPowerCycle, PciResetSecondaryBus);
  TPciResetMethods = set of TPciResetMethod;

{ The methods Node's function can be reset with (probed now). }
function PciResetMethodsOf(Node: PDeviceNode): TPciResetMethods;
{ Resets Node's function: with Strongest, the bus method first (when it
  has one). True if a method worked; Used says which. Passive level. }
function ResetPciFunction(Node: PDeviceNode; Strongest: Boolean; out Used: TPciResetMethod): Boolean;
{ Linux's name of a method ("flr", "bus"). }
function PciResetMethodName(Method: TPciResetMethod): PChar;
{ The methods as Linux's reset_method attribute lists them ("flr pm
  bus"). }
procedure DescribePciResetMethods(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);

implementation

uses
  Abi.SystemCalls,
  Kernel.Scheduler,
  Io.TextBuffers,
  Memory.DeviceMapping,
  Debug.Output,
  Io.Pci,
  Io.PciBus,
  Io.PciPower,
  Io.PciHotplug,
  Io.AcpiDevicePower;

const
  { pci_regs.h. }
  PciStatusImmediateReadiness = $01;
  PciCapabilityPowerManagement = $01;
  PciCapabilityAdvancedFeatures = $13;
  PmControl = 4;
  PmControlStateMask = $0003;
  PmControlNoSoftReset = $0008;
  PmStateD0 = 0;
  PmStateD3Hot = 3;
  ExpressFlags = $02;
  ExpressFlagsType = $00F0;
  ExpressFlagsTypeShift = 4;
  ExpressDeviceCapabilities = $04;
  ExpressDeviceControl = $08;
  ExpressDeviceStatus = $0A;
  ExpressDeviceCapabilityFlr = $10000000;
  ExpressDeviceControlFlr = $8000;
  ExpressDeviceStatusTransactionsPending = $0020;
  AdvancedCapabilities = 3;
  AdvancedCapabilityTransactionsPending = $01;
  AdvancedCapabilityFlr = $02;
  AdvancedControl = 4;
  AdvancedControlFlr = $01;
  AdvancedStatusTransactionsPending = $01;
  BridgeControl = $3E;
  BridgeControlSecondaryReset = $40;
  { pci.c: PCIE_RESET_READY_POLL_MS; the 100 ms of PCIe r4.0 6.6.2 after
    an FLR; PCI 3.0 7.6.4.2's Trst doubled (pci_reset_secondary_bus);
    pci.h's PCI_PM_D3HOT_WAIT. }
  ResetReadyPollMilliseconds = 60000;
  FlrSettleMilliseconds = 100;
  SecondaryResetHoldMilliseconds = 2;
  D3HotDelayMilliseconds = 10;
  { delay_250ms_after_flr. }
  ExtraFlrDelayMilliseconds = 250;
  { The NVMe registers nvme_disable_and_flr reads (nvme.h). }
  NvmeRegisterCapabilities = $00;
  NvmeRegisterConfiguration = $14;
  NvmeRegisterStatus = $1C;
  NvmeConfigurationEnable = $00000001;
  NvmeConfigurationShutdownMask = $0000C000;
  NvmeStatusReady = $00000001;
  NvmeCapabilityTimeoutShift = 24;
  NvmeCapabilityTimeoutMask = $FF;
  NvmeDisablePollMilliseconds = 100;
  PciClassStorageExpress = $010802;

  VendorIntel = $8086;
  VendorAmd = $1022;
  VendorAti = $1002;
  VendorMediatek = $14C3;
  VendorAtheros = $168C;
  VendorQualcomm = $17CB;
  VendorNvidia = $10DE;
  VendorAsmedia = $1B21;
  VendorCavium = $177D;
  VendorTexasInstruments = $104C;
  VendorSamsung = $144D;
  VendorSolidigm = $025E;

  NoFlrDevices: array[0..9] of record Vendor, Device: Word; end = (
    (Vendor: VendorAmd; Device: $1487), (Vendor: VendorAmd; Device: $148C), (Vendor: VendorAmd; Device: $149C),
    (Vendor: VendorAmd; Device: $7901), (Vendor: VendorAmd; Device: $1502), (Vendor: VendorAmd; Device: $17F0),
    (Vendor: VendorIntel; Device: $1502), (Vendor: VendorIntel; Device: $1503),
    (Vendor: VendorMediatek; Device: $0616), (Vendor: VendorMediatek; Device: $7925));
  NoBusResetDevices: array[0..13] of record Vendor, Device: Word; end = (
    (Vendor: VendorNvidia; Device: $22CE), (Vendor: VendorNvidia; Device: $22D0),
    (Vendor: VendorAtheros; Device: $0030), (Vendor: VendorAtheros; Device: $0032),
    (Vendor: VendorAtheros; Device: $003C), (Vendor: VendorAtheros; Device: $0033),
    (Vendor: VendorAtheros; Device: $0034), (Vendor: VendorAtheros; Device: $003E),
    (Vendor: VendorQualcomm; Device: $1103), (Vendor: VendorQualcomm; Device: $1107),
    (Vendor: VendorQualcomm; Device: $0308), (Vendor: VendorCavium; Device: $A100),
    (Vendor: VendorTexasInstruments; Device: $B005), (Vendor: VendorAsmedia; Device: $1164));

type
  TDeviceSpecificKind = (SpecificNone, SpecificNvmeDisableAndFlr, SpecificDelayAfterFlr);

function PciResetMethodName(Method: TPciResetMethod): PChar;
begin
  case Method of
    PciResetDeviceSpecific: Result := 'device_specific';
    PciResetAcpi: Result := 'acpi';
    PciResetFunctionLevel: Result := 'flr';
    PciResetAdvancedFeatures: Result := 'af_flr';
    PciResetPowerCycle: Result := 'pm';
  else
    Result := 'bus';
  end;
end;

procedure Say(Node: PDeviceNode; Text: PChar; Method: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('pci');
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWrite(Text);
  if Method <> nil then
    DebugWrite(Method);
  DebugWriteLine('');
  DebugEndMessage;
end;

function NoFlr(Pci: PPciDevice): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(NoFlrDevices) do
    if (NoFlrDevices[Index].Vendor = Pci^.VendorId) and (NoFlrDevices[Index].Device = Pci^.DeviceId) then
      Exit(True);
  Result := False;
end;

function NoBusReset(Pci: PPciDevice): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(NoBusResetDevices) do
    if (NoBusResetDevices[Index].Vendor = Pci^.VendorId) and (NoBusResetDevices[Index].Device = Pci^.DeviceId) then
      Exit(True);
  { quirk_nvidia_no_bus_reset. }
  Result := (Pci^.VendorId = VendorNvidia) and ((Pci^.DeviceId and $FFC0) = $2340);
end;

function ExpressOffset(Pci: PPciDevice): Word;
begin
  Result := FindPciCapability(Pci, PciCapabilityExpress);
end;

{ dev->imm_ready: the status register's Immediate Readiness, read while
  the function answers (Linux reads it at enumeration; during a reset a
  function may discard reads, or answer all ones, which has the bit
  set), not for Samsung's a80c and a80d, which advertise it and are not
  ready after an FLR (quirk_no_imm_ready). }
function ImmediatelyReady(Pci: PPciDevice): Boolean;
var
  Status: Word;
begin
  if (Pci^.VendorId = VendorSamsung) and ((Pci^.DeviceId = $A80C) or (Pci^.DeviceId = $A80D)) then
    Exit(False);
  Status := PciRead16(Pci, PciConfigurationStatus);
  Result := (Status <> $FFFF) and ((Status and PciStatusImmediateReadiness) <> 0);
end;

{ pci_dev_config_accessible. }
function ConfigurationAccessible(Node: PDeviceNode; Pci: PPciDevice; What: PChar): Boolean;
begin
  Result := PciRead32(Pci, PciConfigurationCommand) <> $FFFFFFFF;
  if not Result then
  begin
    DebugBeginMessage;
    DebugWriteTag('pci');
    DebugWrite(@Node^.Location[0]);
    DebugWrite(': configuration space inaccessible; unable to ');
    DebugWriteLine(What);
    DebugEndMessage;
  end;
end;

{ pci_wait_for_pending: True once Mask is clear at Offset (four reads,
  100, 200 and 400 ms apart). }
function WaitForPending(Pci: PPciDevice; Offset: Word; Mask: Word): Boolean;
var
  Attempt: Integer;
begin
  for Attempt := 0 to 3 do
  begin
    if Attempt > 0 then
      SleepMilliseconds(LongWord(1 shl (Attempt - 1)) * 100);
    if (PciRead16(Pci, Offset) and Mask) = 0 then
      Exit(True);
  end;
  Result := False;
end;

{ --- The methods, each with a probe (Linux's PCI_RESET_PROBE) ------------- }

function FlrPossible(Pci: PPciDevice): Boolean;
var
  Express: Word;
begin
  Result := False;
  if NoFlr(Pci) then
    Exit;
  Express := ExpressOffset(Pci);
  if Express = 0 then
    Exit;
  Result := (PciRead32(Pci, Express + ExpressDeviceCapabilities) and ExpressDeviceCapabilityFlr) <> 0;
end;

{ pcie_flr. }
function DoFlr(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Express: Word;
  Immediate: Boolean;
begin
  Result := False;
  if not ConfigurationAccessible(Node, Pci, 'FLR') then
    Exit;
  Immediate := ImmediatelyReady(Pci);
  Express := ExpressOffset(Pci);
  if not WaitForPending(Pci, Express + ExpressDeviceStatus, ExpressDeviceStatusTransactionsPending) then
    Say(Node, 'timed out waiting for pending transaction; performing function level reset anyway', nil);
  PciWrite16(Pci, Express + ExpressDeviceControl,
    PciRead16(Pci, Express + ExpressDeviceControl) or ExpressDeviceControlFlr);
  if Immediate then
    Exit(True);
  SleepMilliseconds(FlrSettleMilliseconds);
  Result := WaitForPciFunctionReady(Pci, ResetReadyPollMilliseconds);
  if not Result then
    Say(Node, 'not ready after FLR; giving up', nil);
end;

function AdvancedFlrPossible(Pci: PPciDevice; out Offset: Word): Boolean;
var
  Capabilities: Byte;
begin
  Result := False;
  Offset := FindPciCapability(Pci, PciCapabilityAdvancedFeatures);
  if (Offset = 0) or NoFlr(Pci) then
    Exit;
  Capabilities := PciRead8(Pci, Offset + AdvancedCapabilities);
  Result := ((Capabilities and AdvancedCapabilityTransactionsPending) <> 0) and
    ((Capabilities and AdvancedCapabilityFlr) <> 0);
end;

{ pci_af_flr. }
function DoAdvancedFlr(Node: PDeviceNode; Pci: PPciDevice; Offset: Word): Boolean;
var
  Immediate: Boolean;
begin
  Immediate := ImmediatelyReady(Pci);
  { The word at the control offset has the status in its high byte. }
  if not WaitForPending(Pci, Offset + AdvancedControl, AdvancedStatusTransactionsPending shl 8) then
    Say(Node, 'timed out waiting for pending transaction; performing AF function level reset anyway', nil);
  PciWrite8(Pci, Offset + AdvancedControl, AdvancedControlFlr);
  if Immediate then
    Exit(True);
  SleepMilliseconds(FlrSettleMilliseconds);
  Result := WaitForPciFunctionReady(Pci, ResetReadyPollMilliseconds);
end;

{ quirk_no_pm_reset: AMD/ATI display functions not on a root bus. }
function NoPowerReset(Node: PDeviceNode; Pci: PPciDevice): Boolean;
begin
  Result := (Pci^.VendorId = VendorAti) and (Pci^.ClassCode = $03) and (Pci^.Subclass = $00) and
    (Node^.Parent <> nil) and (Node^.Parent^.Bus = DeviceBusPci);
end;

function PowerResetPossible(Node: PDeviceNode; Pci: PPciDevice; out Offset: Word): Boolean;
begin
  Result := False;
  Offset := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if (Offset = 0) or NoPowerReset(Node, Pci) then
    Exit;
  Result := (PciRead16(Pci, Offset + PmControl) and PmControlNoSoftReset) = 0;
end;

{ pci_pm_reset: only from D0. }
function DoPowerReset(Pci: PPciDevice; Offset: Word): Boolean;
var
  Control: Word;
begin
  Control := PciRead16(Pci, Offset + PmControl);
  if (Control and PmControlStateMask) <> PmStateD0 then
    Exit(False);
  Control := (Control and not PmControlStateMask) or PmStateD3Hot;
  PciWrite16(Pci, Offset + PmControl, Control);
  SleepMilliseconds(D3HotDelayMilliseconds);
  Control := (Control and not PmControlStateMask) or PmStateD0;
  PciWrite16(Pci, Offset + PmControl, Control);
  SleepMilliseconds(D3HotDelayMilliseconds);
  Result := WaitForPciFunctionReady(Pci, ResetReadyPollMilliseconds);
end;

{ The bridge node above Node when Node's function is alone on its bus
  and no bridge itself (pci_parent_bus_reset). }
function BusResetBridge(Node: PDeviceNode; Pci: PPciDevice): PDeviceNode;
var
  Parent: PDeviceNode;
  Sibling: PDeviceNode;
begin
  Result := nil;
  if NoBusReset(Pci) or ((Pci^.HeaderType and $7F) = 1) then
    Exit;
  Parent := Node^.Parent;
  if (Parent = nil) or (Parent^.Bus <> DeviceBusPci) or (PciOfNode(Parent) = nil) or
     ((PciOfNode(Parent)^.HeaderType and $7F) <> 1) then
    Exit;
  Sibling := Parent^.FirstChild;
  while Sibling <> nil do
  begin
    if (Sibling <> Node) and (Sibling^.Bus = DeviceBusPci) and (Sibling^.State <> DeviceStateRemoved) then
      Exit;
    Sibling := Sibling^.NextSibling;
  end;
  Result := Parent;
end;

{ pci_bridge_secondary_bus_reset. }
function DoBusReset(Node, Bridge: PDeviceNode): Boolean;
var
  BridgePci: PPciDevice;
  Control: Word;
begin
  BridgePci := PciOfNode(Bridge);
  { The link goes down: a hot plug port's rescan meanwhile must not take
    it for a removal (pciehp_reset_slot's part). }
  BeginPciLinkReset;
  Control := PciRead16(BridgePci, BridgeControl);
  PciWrite16(BridgePci, BridgeControl, Control or BridgeControlSecondaryReset);
  SleepMilliseconds(SecondaryResetHoldMilliseconds);
  PciWrite16(BridgePci, BridgeControl, Control and not BridgeControlSecondaryReset);
  Result := WaitForPciSecondaryBus(Bridge) and
    WaitForPciFunctionReady(PciOfNode(Node), ResetReadyPollMilliseconds);
  EndPciLinkReset;
end;

function DeviceSpecificKind(Pci: PPciDevice): TDeviceSpecificKind;
var
  ClassWord: LongWord;
begin
  Result := SpecificNone;
  ClassWord := (LongWord(Pci^.ClassCode) shl 16) or (LongWord(Pci^.Subclass) shl 8) or Pci^.ProgrammingInterface;
  if (Pci^.VendorId = VendorSamsung) and (Pci^.DeviceId = $A804) and (ClassWord = PciClassStorageExpress) and
     FlrPossible(Pci) then
    Exit(SpecificNvmeDisableAndFlr);
  if (((Pci^.VendorId = VendorIntel) and ((Pci^.DeviceId = $0953) or (Pci^.DeviceId = $0A54))) or
      ((Pci^.VendorId = VendorSolidigm) and (Pci^.DeviceId = $F1AC))) and FlrPossible(Pci) then
    Exit(SpecificDelayAfterFlr);
end;

{ nvme_disable_and_flr: the controller disabled (no shutdown
  notification), CSTS.RDY waited for up to CAP.TO, then the FLR. }
function DoNvmeDisableAndFlr(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Bar: TPciBar;
  Registers: PByte;
  Command: Word;
  Configuration: LongWord;
  Capabilities: LongWord;
  Waited: QWord;
  Limit: QWord;
begin
  Result := False;
  if not PciReadBar(Pci, 0, Bar) or (Bar.PhysicalAddress = 0) or Bar.IsIoPort then
    Exit;
  Registers := MapDeviceMemory(Bar.PhysicalAddress, NvmeRegisterStatus + 4);
  if Registers = nil then
    Exit;
  Command := PciRead16(Pci, PciConfigurationCommand);
  PciWrite16(Pci, PciConfigurationCommand, Command or PciCommandMemorySpace);
  Configuration := PLongWord(Registers + NvmeRegisterConfiguration)^;
  if (Configuration and NvmeConfigurationEnable) <> 0 then
  begin
    Capabilities := PLongWord(Registers + NvmeRegisterCapabilities)^;
    Configuration := Configuration and not (NvmeConfigurationShutdownMask or NvmeConfigurationEnable);
    PLongWord(Registers + NvmeRegisterConfiguration)^ := Configuration;
    Limit := (QWord((Capabilities shr NvmeCapabilityTimeoutShift) and NvmeCapabilityTimeoutMask) + 1) * 500;
    Waited := 0;
    while (PLongWord(Registers + NvmeRegisterStatus)^ and NvmeStatusReady) <> 0 do
    begin
      SleepMilliseconds(NvmeDisablePollMilliseconds);
      Inc(Waited, NvmeDisablePollMilliseconds);
      if Waited > Limit then
      begin
        Say(Node, 'timeout waiting for NVMe ready status to clear after disable', nil);
        Break;
      end;
    end;
  end;
  UnmapDeviceMemory(Registers, NvmeRegisterStatus + 4);
  Result := DoFlr(Node, Pci);
end;

function PciResetMethodsOf(Node: PDeviceNode): TPciResetMethods;
var
  Pci: PPciDevice;
  Offset: Word;
begin
  Result := [];
  Pci := PciOfNode(Node);
  if (Pci = nil) or Pci^.Removed then
    Exit;
  if DeviceSpecificKind(Pci) <> SpecificNone then
    Include(Result, PciResetDeviceSpecific);
  if (Node^.FirmwareCompanion <> nil) and AcpiDeviceHasMethod(Node^.FirmwareCompanion, '_RST') then
    Include(Result, PciResetAcpi);
  if FlrPossible(Pci) then
    Include(Result, PciResetFunctionLevel);
  if AdvancedFlrPossible(Pci, Offset) then
    Include(Result, PciResetAdvancedFeatures);
  if PowerResetPossible(Node, Pci, Offset) then
    Include(Result, PciResetPowerCycle);
  if BusResetBridge(Node, Pci) <> nil then
    Include(Result, PciResetSecondaryBus);
end;

function RunMethod(Node: PDeviceNode; Pci: PPciDevice; Method: TPciResetMethod): Boolean;
var
  Offset: Word;
begin
  Result := False;
  case Method of
    PciResetDeviceSpecific:
      case DeviceSpecificKind(Pci) of
        SpecificNvmeDisableAndFlr: Result := DoNvmeDisableAndFlr(Node, Pci);
        SpecificDelayAfterFlr:
          begin
            DoFlr(Node, Pci);
            SleepMilliseconds(ExtraFlrDelayMilliseconds);
            Result := True;
          end;
      end;
    PciResetAcpi:
      begin
        Result := RunAcpiDeviceMethod(Node^.FirmwareCompanion, '_RST');
        if not Result then
          Say(Node, 'ACPI _RST failed', nil);
      end;
    PciResetFunctionLevel: Result := DoFlr(Node, Pci);
    PciResetAdvancedFeatures:
      if AdvancedFlrPossible(Pci, Offset) then
        Result := DoAdvancedFlr(Node, Pci, Offset);
    PciResetPowerCycle:
      if PowerResetPossible(Node, Pci, Offset) then
        Result := DoPowerReset(Pci, Offset);
    PciResetSecondaryBus: Result := DoBusReset(Node, BusResetBridge(Node, Pci));
  end;
end;

function ResetPciFunction(Node: PDeviceNode; Strongest: Boolean; out Used: TPciResetMethod): Boolean;
var
  Pci: PPciDevice;
  Methods: TPciResetMethods;
  Method: TPciResetMethod;
  Saved: TPciSavedConfiguration;
begin
  Result := False;
  Used := PciResetSecondaryBus;
  Pci := PciOfNode(Node);
  if (Pci = nil) or Pci^.Removed then
    Exit;
  Methods := PciResetMethodsOf(Node);
  if Methods = [] then
    Exit;
  { pci_dev_save_and_disable: the caller brought it to D0 (its driver's
    stop keeps runtime power up). }
  if not ConfigurationAccessible(Node, Pci, 'save state') then
    Exit;
  SavePciFunctionConfiguration(Pci, Saved);
  PciWrite16(Pci, PciConfigurationCommand, PciCommandInterruptDisable);
  { The strongest first: the bus's, when there is one. }
  if Strongest and (PciResetSecondaryBus in Methods) then
  begin
    Say(Node, 'reset via ', PciResetMethodName(PciResetSecondaryBus));
    Result := RunMethod(Node, Pci, PciResetSecondaryBus);
    Used := PciResetSecondaryBus;
  end
  else
    { __pci_reset_function_locked: the first that works. A function
      that does not answer after a method, or a _RST that failed, is
      Linux's -ENOTTY: the next method is tried. }
    for Method := Low(TPciResetMethod) to High(TPciResetMethod) do
      if Method in Methods then
      begin
        Say(Node, 'reset via ', PciResetMethodName(Method));
        Result := RunMethod(Node, Pci, Method);
        Used := Method;
        if Result then
          Break;
      end;
  { pci_dev_restore. }
  RestorePciFunctionConfiguration(Pci, Saved);
  if not Result then
    Say(Node, 'the reset failed: ', PciResetMethodName(Used));
end;

procedure DescribePciResetMethods(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);
var
  Methods: TPciResetMethods;
  Method: TPciResetMethod;
begin
  if Capacity = 0 then
    Exit;
  Text[0] := #0;
  Methods := PciResetMethodsOf(Node);
  for Method := Low(TPciResetMethod) to High(TPciResetMethod) do
    if Method in Methods then
    begin
      if Text[0] <> #0 then
        AppendText(Text, Capacity, ' ');
      AppendText(Text, Capacity, PciResetMethodName(Method));
    end;
end;

end.
