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
  Device nodes: every device the kernel knows, in one tree
  (docs/architecture/driver-framework.md, "Device nodes").

  A bus makes a node for each device it finds (Io.PciBus: one per PCI
  function, under its bridge or root bus) with its location,
  identifiers, properties and resources, and hands it to the device
  manager (Io.DeviceManager), which chooses its driver and starts it.
  The node records the bus's device (BusDevice: a PPciDevice), its
  state with the reason for it, the driver bound and what the driver
  keeps for it (DriverContext), its dependency links (suppliers) and a
  short history of its states.

  Identifiers are never reused in a boot: 1 is the root, then each node
  as it is made, so a parent always has a lower one than its children.
  Nodes are never freed: a removed device's node stays with
  DeviceStateRemoved (a driver without a stop path may still hold it;
  migration phase 3 gives drivers one, Io.DeviceStopping), and a
  device that comes back gets a new node.

  The tree's lock (a mutex, passive level only) covers the structure
  and every node's fields that queries read; it is held briefly, never
  across a driver's routine. Every change goes through a routine here
  that raises the generation.

  The driver descriptions are declared here too, since nodes and
  drivers name each other; Io.DeviceManager registers and binds them.
}
unit Io.DeviceNodes;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  PendingManagerAbi,
  Io.DeviceMatching,
  Io.UsbMatching,
  Io.AcpiMatching,
  Io.DeviceTreeMatching,
  Io.SubFunctionMatching,
  Io.RuntimePowerEngine;

const
  { Removed nodes stay (see above), so this is the boot's devices plus
    every arrival since: USB devices make a node and one per interface
    each time they are plugged in. }
  MaximumDeviceNodes = 4096;
  MaximumNodeProperties = DeviceMaximumProperties;
  MaximumNodeLinks = DeviceMaximumLinks;
  NodeCandidateTextLength = DeviceEventTextLength;

  { TDriverDescription.Flags: a display driver that can take the
    firmware's console over (Drivers.Displays's console step starts it
    first, on the node that holds the firmware's framebuffer). }
  DriverFlagFirmwareConsole = $1;
  { Only takes the firmware's console over (Intel's display driver):
    tried in the console step even when no BAR holds the framebuffer. }
  DriverFlagConsoleOnly = $2;
  { A USB device driver (Linux's usb_device_driver: the generic "usb"):
    it binds devices' nodes. A USB driver without it is an interface
    driver (usb_driver), which binds interfaces' nodes only, whatever
    its rules name. }
  DriverFlagUsbDevice = $4;
  { A bus driver whose stop takes its children away itself (xHCI: the
    USB devices below it are removed as on unplug, and found again when
    it starts): the device manager does not stop them first. }
  DriverFlagRemovesChildren = $8;
  { StartDevice after StopDevice (a restart) finds the driver's state
    still in DriverContext and starts the device from it; without the
    flag a restart removes the driver's state first. }
  DriverFlagRestartsInPlace = $10;
  { The device still scans the firmware's framebuffer out after its
    stop (Intel's display: the stop puts the planes back on it so the
    console shows): the stop's fence leaves bus mastering and the IOMMU
    alone, since the display engine reads memory through them. }
  DriverFlagScansOutAfterStop = $20;
  { A USB interface driver that supports autosuspend (Linux's
    usb_driver.supports_autosuspend): its interface's runtime power is
    enabled while it is bound (usb_probe_interface), so the device can
    suspend when the interface is not in use. Without it a bound
    interface keeps its device up. }
  DriverFlagUsbSupportsAutosuspend = $40;
  { A driver whose device is resumed for every system sleep, never left
    suspended through it (Linux's DPM_FLAG_NO_DIRECT_COMPLETE, or a
    prepare routine answering 0, as intel-lpss's). }
  DriverFlagNoDirectComplete = $80;

  { TDeviceNode.Flags past the ABI's (DeviceNodeFlag*, never shown): a
    function sub-node whose parent's driver stopped (Io.SubFunctions):
    it has no interface until that driver starts and makes it again. }
  DeviceNodeFlagDetached = $10000;
  DeviceNodeFlagsShown = $FFFF;

type
  PDeviceNode = ^TDeviceNode;
  PPDeviceNode = ^PDeviceNode;
  PDriverDescription = ^TDriverDescription;
  PPDriverDescription = ^PDriverDescription;

  { The part of the kernel a driver needs running before it may start a
    device; the device manager's nodes wait for it (Io.Startup says
    when each runs). }
  TDeviceService = (
    { The device manager runs (Io.Startup.InitializeBuses, after PCI's
      configuration space is found): the platform's own devices that
      need nothing more (interrupt controllers, PCI host bridges a
      driver brings up, a watchdog, the firmware's mailbox, serial
      ports, buses of the device tree). }
    DeviceServicePlatform,
    { The buses are scanned (Io.Startup.InitializeBuses): bus drivers
      (bridges, RP1). }
    DeviceServiceBuses,
    { The I/O system's frameworks are up (block devices, the 802.11
      layer, the USB class drivers): almost every driver. }
    DeviceServiceIoSystem,
    { The display framework (Drivers.Displays): graphics drivers. }
    DeviceServiceDisplays);

  TDeviceStartStatus = (
    DeviceStartOk,
    { Not a device this driver drives after all (a model it doesn't
      know, an option leaving it alone): the next candidate is tried. }
    DeviceStartDeclined,
    { The driver's start failed: the node is failed. }
    DeviceStartFailed);

  { Starts Node; the driver sets Node^.DriverContext as it likes and,
    declining or failing, says why with SetNodeReason. }
  TStartDeviceRoutine = function(Node: PDeviceNode): TDeviceStartStatus;
  { Scores Node among candidates of equal rank (higher wins). }
  TProbeDeviceRoutine = function(Node: PDeviceNode): LongInt;
  TNodeRoutine = procedure(Node: PDeviceNode);

  { Why a driver is asked to stop (Io.DeviceStopping). The class
    frameworks hold the node's class devices across a restart or a
    rebind (requests wait) and fail them for an unbind. }
  TDeviceStopReason = (
    DeviceStopUnbind,
    DeviceStopRebind,
    DeviceStopRestart,
    { The parent's driver stops (its children with it), or a supplier's. }
    DeviceStopForSupplier,
    DeviceStopShutdown);
  { Quiesces Node's device: no new requests reach the hardware, those
    in flight are finished or cancelled, interrupts are off and
    disconnected, timers and deferred calls cancelled, DMA stopped. What
    the driver allocated stays (RemoveDevice frees it), and so do the
    node's resources. False: the device could not be quiesced (the
    node is failed and keeps what it holds). }
  TStopDeviceRoutine = function(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
  { Why this one node of a driver that can stop cannot (nil: it can). }
  TNodeStopRefusalRoutine = function(Node: PDeviceNode): PChar;
  { System sleep's phases (Io.DeviceSleep): False refuses the sleep
    (prepare) or fails it (suspend, late); the noirq phase cannot fail. }
  TSleepRoutine = function(Node: PDeviceNode): Boolean;
  { Runtime power (migration phase 4a, Io.RuntimePower; Linux's
    runtime_suspend and runtime_resume): the device to a low power state
    while the system runs, and back; Busy tries again after the next
    idle delay, Failed keeps the device where it is (a failed resume
    restarts its driver). }
  TRuntimePowerRoutine = function(Node: PDeviceNode): TRuntimePowerAnswer;
  { runtime_idle: False keeps the device up for now. }
  TRuntimeIdleRoutine = function(Node: PDeviceNode): Boolean;

  { PCI Express error recovery (migration phase 9a, Io.PciErrorRecovery;
    Linux's pci_error_handlers): the state of the device's link... }
  TPciChannelState = (
    PciChannelNormal,
    { ... no longer reaching the device (a fatal error, or containment
      took the link down): no register access until reset. }
    PciChannelFrozen,
    { ... gone for good. }
    PciChannelPermanentFailure);
  { ... and what the driver says should happen next. }
  TPciRecoveryVote = (
    PciRecoveryNone,
    PciRecoveryCanRecover,
    PciRecoveryNeedReset,
    PciRecoveryDisconnect,
    PciRecoveryRecovered,
    { The driver has no error routine: recovery fails (Linux's
      PCI_ERS_RESULT_NO_AER_DRIVER). }
    PciRecoveryNoRoutine);
  TErrorDetectedRoutine = function(Node: PDeviceNode; State: TPciChannelState): TPciRecoveryVote;
  TErrorRecoveryRoutine = function(Node: PDeviceNode): TPciRecoveryVote;

  { A driver describes itself once (Io.DeviceManager.RegisterDeviceDriver);
    the record must stay where it is. Only Name, Bus, Matches, Service
    and StartDevice are required. }
  TDriverDescription = record
    Name: PChar;
    Bus: LongWord;
    { Ended by an entry with Bus 0. }
    Matches: PDeviceMatch;
    Service: TDeviceService;
    StartDevice: TStartDeviceRoutine;
    ProbeDevice: TProbeDeviceRoutine;
    { Migration phase 3 (Io.DeviceStopping): quiesce, then free what the
      driver took for the node (after RemoveDevice the resource ledger
      finds nothing of the node's). A driver without StopDevice cannot
      be unbound, rebound or restarted; StopRefusal says why (nil: the
      generic answer). }
    StopDevice: TStopDeviceRoutine;
    RemoveDevice: TNodeRoutine;
    SurpriseRemoved: TNodeRoutine;
    StopRefusal: PChar;
    { Optional: a node of the driver that cannot stop though others can
      (the console's UART), and why. }
    NodeStopRefusal: TNodeStopRefusalRoutine;
    { Optional: after its start in a restart, waits (bounded) until the
      children its bus finds again in its own time (a hub's port pass)
      are back, so that what was held for them is claimed before the
      plan settles (Io.DeviceStopping). }
    AwaitChildren: TNodeRoutine;
    { System sleep (Io.DeviceSleep), each optional, in Linux's phases:
      prepare (may refuse; stop making children) and complete; suspend
      (quiesce I/O, save state; interrupts still work) and resume;
      late suspend (arm wake; no interrupts but wake from here) and
      early resume; no-interrupt suspend (the final state, device
      interrupts off) and no-interrupt resume. A driver without its own
      Suspend still gets the power handlers it registered while
      starting, in the suspend phase and in its node's place. }
    PrepareSleep: TSleepRoutine;
    CompleteSleep: TNodeRoutine;
    Suspend: TSleepRoutine;
    Resume: TNodeRoutine;
    SuspendLate: TSleepRoutine;
    ResumeEarly: TNodeRoutine;
    SuspendNoInterrupts: TSleepRoutine;
    ResumeNoInterrupts: TNodeRoutine;
    { Runtime power (Io.RuntimePower), each optional. The bus's routines
      run around them (PCI: configuration space saved and the D-state
      set after RuntimeSuspend, the other way before RuntimeResume); a
      driver takes part by saying so from its start
      (DeviceSupportsRuntimePower), its routines then run in the runtime
      power thread, at passive level, never with a sleep phase. }
    RuntimeSuspend: TRuntimePowerRoutine;
    RuntimeResume: TRuntimePowerRoutine;
    RuntimeIdle: TRuntimeIdleRoutine;
    { DriverFlag*. }
    Flags: LongWord;
    { The bus's own routine for the driver (USB: its TUsbClassProbe,
      which Drivers.UsbInterfaces's start routine calls). }
    BusRoutine: Pointer;
    { A framework's description of a module's driver (in the framework's
      table): an address in the module (Io.DeviceManager's
      SetDriverOwnerAddress), so the description is the module's. }
    OwnerAddress: Pointer;
    { PCI Express error recovery (Io.PciErrorRecovery), each optional:
      an error was detected (stop using the device, say what is next);
      register access works again (after a non-fatal error); the link
      was reset (initialize the device again); all went well (go on).
      Without ErrorDetected, a bound driver's device cannot be
      recovered. }
    ErrorDetected: TErrorDetectedRoutine;
    MemoryAccessEnabled: TErrorRecoveryRoutine;
    LinkReset: TErrorRecoveryRoutine;
    ResumeAfterError: TNodeRoutine;
    { The device manager's. }
    Order: LongInt;
    Disabled: Boolean;
    { In checking mode (driver.check=, Io.ResourceLedger). }
    Checked: Boolean;
    BoundCount: LongInt;
    { The module copy that registered it (the loader's slot and one; 0
      for a driver built into the kernel), and whether that copy is being
      replaced (a swap: Modules.Unload): a retiring driver takes only the
      nodes chosen for it, and its name may be registered again by the
      copy that replaces it. }
    Module: LongInt;
    Retiring: Boolean;
  end;

  TDeviceLinkRecord = record
    { nil for a firmware object that is no node (DeviceLinkUnresolved). }
    Supplier: PDeviceNode;
    { DeviceLink*. }
    Kind: LongWord;
    Flags: LongWord;
    { The firmware's name for the supplier, when it gave one. }
    FirmwarePath: array[0..DevicePropertyTextLength - 1] of Char;
  end;

  { Counted without locks (atomic adds) at any level up to dispatch:
    the request queues (Io.DeviceQueues), the block gate, the
    drivers' own counters (RegisterDeviceCounter). Kept across driver
    restarts: they belong to the device. }
  TDeviceNodeCounters = record
    RequestsStarted: Int64;
    RequestsCompleted: Int64;
    RequestsFailed: Int64;
    RequestsTimedOut: Int64;
    BytesRead: Int64;
    BytesWritten: Int64;
    InFlight: Int64;
    QueueHolds: Int64;
    { A request queue of its driver's counts its requests (a disk's
      transfers are then not counted again at the block gate). }
    CountsRequests: Boolean;
    Latency: array[0..DeviceLatencyBuckets - 1] of Int64;
    DriverCounterCount: LongInt;
    DriverCounterNames: array[0..DeviceMaximumDriverCounters - 1] of array[0..DeviceCounterNameLength - 1] of Char;
    DriverCounterValues: array[0..DeviceMaximumDriverCounters - 1] of Int64;
  end;

  TDeviceNode = record
    Id: QWord;
    Parent: PDeviceNode;
    FirstChild: PDeviceNode;
    LastChild: PDeviceNode;
    NextSibling: PDeviceNode;
    { DeviceBus*, DeviceNodeFlag*. }
    Bus: LongWord;
    Flags: LongWord;
    Location: array[0..DeviceLocationLength - 1] of Char;
    Name: array[0..DeviceNameTextLength - 1] of Char;
    { The bus's own record of the device (Io.PciBus: PPciDevice;
      Drivers.UsbBus: PUsbDevice, an interface's node with the
      interface's place in the device's list in BusIndex;
      Io.DeviceTreeBus: PPlatformDevice, the tree node in BusIndex;
      a function sub-node: the interface its parent's driver hands
      down, Io.SubFunctions; a composite: its record,
      Io.DeviceComposites). }
    BusDevice: Pointer;
    BusIndex: LongInt;
    Pci: TPciIdentity;
    PciHeaderType: Byte;
    { A USB device's or interface's (Drivers.UsbBus). }
    Usb: TUsbIdentity;
    { An ACPI device's, or an I2C device's the namespace places
      (Io.AcpiBus, Io.I2cBusNodes). }
    Acpi: TAcpiIdentity;
    { A device tree node's "compatible" (Io.DeviceTreeBus). }
    Compatible: TCompatibleList;
    { A function sub-node's function and, for an HD Audio codec, its
      identifiers (Io.SubFunctions); a composite's kind
      (Io.DeviceComposites). }
    SubFunction: TSubFunctionIdentity;
    IdentifierCount: LongInt;
    Identifiers: array[0..DeviceMaximumIdentifiers - 1] of TMatchText;
    PropertyCount: LongInt;
    Properties: array[0..MaximumNodeProperties - 1] of TAbiDeviceProperty;
    ResourceCount: LongInt;
    Resources: array[0..DeviceMaximumResources - 1] of TAbiDeviceResource;
    { This node's suppliers. }
    LinkCount: LongInt;
    Links: array[0..MaximumNodeLinks - 1] of TDeviceLinkRecord;
    { DeviceState*, DeviceStatus*, and the reason in words. }
    State: LongWord;
    StatusCode: LongWord;
    StatusText: array[0..DeviceStatusTextLength - 1] of Char;
    CreatedTime: QWord;
    StateTime: QWord;
    HistoryCount: LongInt;
    HistoryNext: LongInt;
    History: array[0..DeviceMaximumHistory - 1] of TAbiDeviceHistoryEntry;
    { The drivers whose rules matched, best first, and why each lost. }
    CandidateCount: LongInt;
    Candidates: array[0..DeviceMaximumCandidates - 1] of TMatchCandidate;
    CandidateText: array[0..DeviceMaximumCandidates - 1] of array[0..NodeCandidateTextLength - 1] of Char;
    { Bound driver, the rule that matched, the driver's state. }
    Driver: PDriverDescription;
    Match: PDeviceMatch;
    DriverContext: Pointer;
    { The ACPI device node (a PAmlNode) of a PCI function, a PCI root
      bus, an ACPI node or an I2C device, and its path. }
    FirmwareCompanion: Pointer;
    FirmwarePath: array[0..DevicePropertyTextLength - 1] of Char;
    { Set by a bus: not to be started (DeviceStatus*), 0 if it may. }
    HeldStatus: LongWord;
    { What a driver said when declining or failing (SetNodeReason). }
    PendingReason: array[0..DeviceStatusTextLength - 1] of Char;
    { When its driver last began to start it, counting up across the
      boot: system sleep resumes in this order and suspends in the
      reverse (Linux's dpm_list), the links permitting. }
    StartSequence: QWord;
    { Io.DeviceStopping: why its driver is stopping or stopped, and how
      often it was stopped this boot. }
    StopReason: TDeviceStopReason;
    StopCount: LongWord;
    { The driver an administrator chose (devices bind NODE DRIVER), nil
      for the best match. }
    ChosenDriver: PDriverDescription;
    { Runtime power (Io.RuntimePower, which alone changes it, under its
      lock): the state machine's record (the parent's is the parent
      node's), and the runtime power unit's own. }
    Power: TRuntimePowerRecord;
    PowerFlags: LongWord;
    { The class frameworks' holds on it (HoldDeviceForClass): a network
      interface up, a display lit, an input device open, a sound stream
      playing. }
    PowerClassHolds: LongInt;
    { What the bus set before the driver started, put back after its
      removal (Io.RuntimePower). }
    PowerBaseline: TRuntimePowerBaseline;
    { Fenced by recovery while its driver may still run (Io.DeviceStopping):
      bus client calls made as its ledger owner fail with "device
      fenced" (NodeCallerIsFenced), its ports read all ones. Cleared
      before its next start. }
    Fenced: Boolean;
    { Its last start faulted (unwound at its recovery point): failed
      with DEVICE-FAILED/DRIVER-FAULT. }
    StartFaulted: Boolean;
    { What the framework counts for it (Io.DeviceCounters; Device
      Manager's Performance tab). }
    Counters: TDeviceNodeCounters;
    { Its trace ring (Io.DeviceTrace), 1 to DeviceTraceRings; 0: not
      traced. }
    TraceSlot: LongInt;
  end;

procedure InitializeDeviceNodes;

procedure LockDeviceTree;
procedure UnlockDeviceTree;

function DeviceTreeRoot: PDeviceNode;
function DeviceTreeGeneration: QWord;
{ Raises the generation (the tree's lock held). }
procedure NoteDeviceTreeChange;

{ A new node below Parent (nil: the root), zeroed but for its
  identifier, parent, bus and state (Found). The caller fills it in and
  publishes it with PublishDeviceNode. nil when the list is full. }
function CreateDeviceNode(Parent: PDeviceNode; Bus: LongWord): PDeviceNode;
{ Links Node into the tree, raises the generation and posts its
  arrival. }
procedure PublishDeviceNode(Node: PDeviceNode);

function DeviceNodeCount: LongInt;
{ In identifier order (index 0 the root); nil past the end. }
function DeviceNodeAt(Index: LongInt): PDeviceNode;
function FindDeviceNode(Id: QWord): PDeviceNode;
{ The node made for BusDevice (the newest one), nil if none. }
function FindDeviceNodeOfBusDevice(Bus: LongWord; BusDevice: Pointer): PDeviceNode;
{ The live node whose firmware companion (an ACPI device node) is
  Companion, nil if none. }
function FindDeviceNodeOfCompanion(Companion: Pointer): PDeviceNode;
function NodeIsBelow(Node, Ancestor: PDeviceNode): Boolean;
{ The calling thread's ledger owner is a fenced node (a stale driver's
  call to a bus: USB transfers, I2C messages fail). Lock free. }
function NodeCallerIsFenced: Boolean;

{ Records a new state, status and reason (nil: none) and posts the
  event Kind (0: DeviceEventStateChanged). Takes the tree's lock. }
procedure SetDeviceNodeState(Node: PDeviceNode; State, StatusCode: LongWord; Reason: PChar; EventKind: LongWord);

{ For drivers declining or failing a start: the sentence that says why. }
procedure SetNodeReason(Node: PDeviceNode; Reason: PChar);

{ Properties (the node not yet published, or the tree's lock held). }
procedure SetNodeIntegerProperty(Node: PDeviceNode; Name: PChar; Value: Int64);
procedure SetNodeTextProperty(Node: PDeviceNode; Name: PChar; Text: PChar);
procedure SetNodeReferenceProperty(Node: PDeviceNode; Name: PChar; Other: PDeviceNode);
{ False if Node has no such property, or not of that kind. }
function ReadNodeIntegerProperty(Node: PDeviceNode; Name: PChar; out Value: Int64): Boolean;
function ReadNodeTextProperty(Node: PDeviceNode; Name: PChar; Text: PChar; Capacity: PtrUInt): Boolean;

procedure AddNodeResource(Node: PDeviceNode; Kind, Index, Flags: LongWord; Start, Length: QWord);

function DeviceStateName(State: LongWord): PChar;
{ "DEVICE-WAITING/SUPPLIER-NO-DRIVER" }
function DeviceStatusCodeText(StatusCode: LongWord): PChar;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Clock,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.DeviceEvents;

var
  TreeLock: TMutex;
  Nodes: array[0..MaximumDeviceNodes - 1] of PDeviceNode;
  NodeCount: LongInt;
  NextId: QWord;
  Generation: QWord;

procedure LockDeviceTree;
begin
  AcquireMutex(TreeLock);
end;

procedure UnlockDeviceTree;
begin
  ReleaseMutex(TreeLock);
end;

function DeviceTreeRoot: PDeviceNode;
begin
  Result := Nodes[0];
end;

function DeviceTreeGeneration: QWord;
begin
  Result := Generation;
end;

procedure NoteDeviceTreeChange;
begin
  Inc(Generation);
end;

procedure RecordHistory(Node: PDeviceNode);
begin
  Node^.History[Node^.HistoryNext].Time := Node^.StateTime;
  Node^.History[Node^.HistoryNext].State := Node^.State;
  Node^.History[Node^.HistoryNext].StatusCode := Node^.StatusCode;
  Node^.HistoryNext := (Node^.HistoryNext + 1) mod DeviceMaximumHistory;
  if Node^.HistoryCount < DeviceMaximumHistory then
    Inc(Node^.HistoryCount);
end;

function CreateDeviceNode(Parent: PDeviceNode; Bus: LongWord): PDeviceNode;
var
  PreviousOwner: LongWord;
begin
  Result := nil;
  if NodeCount >= MaximumDeviceNodes then
    Exit;
  { Nodes are the device manager's, never freed, whoever makes them. }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := PDeviceNode(AllocateZeroedKernelMemory(SizeOf(TDeviceNode)));
  LeaveLedgerOwner(PreviousOwner);
  if Result = nil then
    Exit;
  if Parent = nil then
    Parent := Nodes[0];
  Result^.Parent := Parent;
  Result^.Bus := Bus;
  { Linux's pm_runtime_init: suspended, runtime power off. }
  InitializeRuntimePowerRecord(Result^.Power, @Parent^.Power, Result);
  Result^.State := DeviceStateFound;
  Result^.CreatedTime := UptimeMilliseconds;
  Result^.StateTime := Result^.CreatedTime;
end;

procedure PostNodeEvent(Node: PDeviceNode; Kind: LongWord; Text: PChar);
var
  DriverName: PChar;
begin
  DriverName := nil;
  if Node^.Driver <> nil then
    DriverName := Node^.Driver^.Name;
  PostDeviceEvent(Node, Kind, DriverName, Text);
end;

procedure PublishDeviceNode(Node: PDeviceNode);
var
  Parent: PDeviceNode;
begin
  LockDeviceTree;
  if NodeCount >= MaximumDeviceNodes then
  begin
    UnlockDeviceTree;
    Exit;
  end;
  Node^.Id := NextId;
  Inc(NextId);
  Nodes[NodeCount] := Node;
  Inc(NodeCount);
  Parent := Node^.Parent;
  if Parent <> nil then
  begin
    if Parent^.LastChild = nil then
      Parent^.FirstChild := Node
    else
      Parent^.LastChild^.NextSibling := Node;
    Parent^.LastChild := Node;
    Parent^.Flags := Parent^.Flags or DeviceNodeFlagBus;
  end;
  RecordHistory(Node);
  NoteDeviceTreeChange;
  UnlockDeviceTree;
  PostNodeEvent(Node, DeviceEventNodeAdded, @Node^.Location[0]);
end;

function DeviceNodeCount: LongInt;
begin
  Result := NodeCount;
end;

function DeviceNodeAt(Index: LongInt): PDeviceNode;
begin
  if (Index < 0) or (Index >= NodeCount) then
    Exit(nil);
  Result := Nodes[Index];
end;

function FindDeviceNode(Id: QWord): PDeviceNode;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  { Identifiers grow with the index. }
  Low := 0;
  High := NodeCount - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Nodes[Middle]^.Id = Id then
      Exit(Nodes[Middle]);
    if Nodes[Middle]^.Id < Id then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Result := nil;
end;

function FindDeviceNodeOfBusDevice(Bus: LongWord; BusDevice: Pointer): PDeviceNode;
var
  Index: LongInt;
begin
  for Index := NodeCount - 1 downto 0 do
    if (Nodes[Index]^.Bus = Bus) and (Nodes[Index]^.BusDevice = BusDevice) then
      Exit(Nodes[Index]);
  Result := nil;
end;

function FindDeviceNodeOfCompanion(Companion: Pointer): PDeviceNode;
var
  Index: LongInt;
begin
  Result := nil;
  if Companion = nil then
    Exit;
  for Index := NodeCount - 1 downto 0 do
    if (Nodes[Index]^.FirmwareCompanion = Companion) and (Nodes[Index]^.State <> DeviceStateRemoved) then
      Exit(Nodes[Index]);
end;

function NodeIsBelow(Node, Ancestor: PDeviceNode): Boolean;
begin
  while Node <> nil do
  begin
    if Node = Ancestor then
      Exit(True);
    Node := Node^.Parent;
  end;
  Result := False;
end;

procedure SetDeviceNodeState(Node: PDeviceNode; State, StatusCode: LongWord; Reason: PChar; EventKind: LongWord);
var
  Changed: Boolean;
begin
  LockDeviceTree;
  Changed := (Node^.State <> State) or (Node^.StatusCode <> StatusCode);
  Node^.State := State;
  Node^.StatusCode := StatusCode;
  if Reason = nil then
    Node^.StatusText[0] := #0
  else
    CopyText(@Node^.StatusText[0], Reason, SizeOf(Node^.StatusText));
  if Changed then
  begin
    Node^.StateTime := UptimeMilliseconds;
    RecordHistory(Node);
  end;
  NoteDeviceTreeChange;
  UnlockDeviceTree;
  if EventKind = 0 then
    EventKind := DeviceEventStateChanged;
  if Changed or (EventKind <> DeviceEventStateChanged) then
    PostNodeEvent(Node, EventKind, Reason);
end;

procedure SetNodeReason(Node: PDeviceNode; Reason: PChar);
begin
  CopyText(@Node^.PendingReason[0], Reason, SizeOf(Node^.PendingReason));
end;

function FindProperty(Node: PDeviceNode; Name: PChar): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Node^.PropertyCount - 1 do
    if TextIsEqual(@Node^.Properties[Index].Name[0], Name) then
      Exit(Index);
  Result := -1;
end;

function PropertySlot(Node: PDeviceNode; Name: PChar): PAbiDeviceProperty;
var
  Index: LongInt;
begin
  Result := nil;
  Index := FindProperty(Node, Name);
  if Index < 0 then
  begin
    if Node^.PropertyCount >= MaximumNodeProperties then
      Exit;
    Index := Node^.PropertyCount;
    Inc(Node^.PropertyCount);
  end;
  Result := @Node^.Properties[Index];
  ZeroMemory(Result, SizeOf(Result^));
  CopyText(@Result^.Name[0], Name, SizeOf(Result^.Name));
end;

procedure SetNodeIntegerProperty(Node: PDeviceNode; Name: PChar; Value: Int64);
var
  Slot: PAbiDeviceProperty;
begin
  Slot := PropertySlot(Node, Name);
  if Slot = nil then
    Exit;
  Slot^.Kind := DevicePropertyInteger;
  Slot^.Value := Value;
end;

procedure SetNodeTextProperty(Node: PDeviceNode; Name: PChar; Text: PChar);
var
  Slot: PAbiDeviceProperty;
begin
  Slot := PropertySlot(Node, Name);
  if Slot = nil then
    Exit;
  Slot^.Kind := DevicePropertyText;
  CopyText(@Slot^.Text[0], Text, SizeOf(Slot^.Text));
end;

procedure SetNodeReferenceProperty(Node: PDeviceNode; Name: PChar; Other: PDeviceNode);
var
  Slot: PAbiDeviceProperty;
begin
  Slot := PropertySlot(Node, Name);
  if (Slot = nil) or (Other = nil) then
    Exit;
  Slot^.Kind := DevicePropertyNode;
  Slot^.Value := Int64(Other^.Id);
  CopyText(@Slot^.Text[0], @Other^.Location[0], SizeOf(Slot^.Text));
end;

function ReadNodeIntegerProperty(Node: PDeviceNode; Name: PChar; out Value: Int64): Boolean;
var
  Index: LongInt;
begin
  Value := 0;
  Index := FindProperty(Node, Name);
  Result := (Index >= 0) and (Node^.Properties[Index].Kind <> DevicePropertyText);
  if Result then
    Value := Node^.Properties[Index].Value;
end;

function ReadNodeTextProperty(Node: PDeviceNode; Name: PChar; Text: PChar; Capacity: PtrUInt): Boolean;
var
  Index: LongInt;
begin
  Index := FindProperty(Node, Name);
  Result := (Index >= 0) and (Node^.Properties[Index].Kind = DevicePropertyText);
  if Result then
    CopyText(Text, @Node^.Properties[Index].Text[0], Capacity)
  else if Capacity > 0 then
    Text[0] := #0;
end;

procedure AddNodeResource(Node: PDeviceNode; Kind, Index, Flags: LongWord; Start, Length: QWord);
var
  Resource: PAbiDeviceResource;
begin
  if Node^.ResourceCount >= DeviceMaximumResources then
    Exit;
  Resource := @Node^.Resources[Node^.ResourceCount];
  Inc(Node^.ResourceCount);
  Resource^.Kind := Kind;
  Resource^.Index := Index;
  Resource^.Flags := Flags;
  Resource^.Reserved := 0;
  Resource^.Start := Start;
  Resource^.Length := Length;
end;

function DeviceStateName(State: LongWord): PChar;
begin
  case State of
    DeviceStateFound: Result := 'found';
    DeviceStateWaiting: Result := 'waiting';
    DeviceStateStarting: Result := 'starting';
    DeviceStateStarted: Result := 'started';
    DeviceStateFailed: Result := 'failed';
    DeviceStateDisabled: Result := 'disabled';
    DeviceStateNoDriver: Result := 'no driver';
    DeviceStateRemoving: Result := 'removing';
    DeviceStateRemoved: Result := 'removed';
    DeviceStateStopping: Result := 'stopping';
    DeviceStateStopped: Result := 'stopped';
    DeviceStateUnbound: Result := 'unbound';
  else
    Result := 'unknown';
  end;
end;

function DeviceStatusCodeText(StatusCode: LongWord): PChar;
begin
  case StatusCode of
    DeviceStatusNone: Result := '';
    DeviceStatusWaitingKernelService: Result := 'DEVICE-WAITING/KERNEL-SERVICE';
    DeviceStatusWaitingSupplier: Result := 'DEVICE-WAITING/SUPPLIER-NOT-STARTED';
    DeviceStatusWaitingSupplierNoDriver: Result := 'DEVICE-WAITING/SUPPLIER-NO-DRIVER';
    DeviceStatusWaitingSupplierFailed: Result := 'DEVICE-WAITING/SUPPLIER-FAILED';
    DeviceStatusWaitingSupplierDisabled: Result := 'DEVICE-WAITING/SUPPLIER-DISABLED';
    DeviceStatusWaitingSupplierRemoved: Result := 'DEVICE-WAITING/SUPPLIER-REMOVED';
    DeviceStatusWaitingBusDevice: Result := 'DEVICE-WAITING/BUS-DEVICE';
    DeviceStatusWaitingParts: Result := 'DEVICE-WAITING/COMPOSITE-PARTS';
    DeviceStatusStartFailedDriver: Result := 'DEVICE-START-FAILED/DRIVER-ERROR';
    DeviceStatusStartFailedResources: Result := 'DEVICE-START-FAILED/NO-RESOURCES';
    DeviceStatusDisabledDriver: Result := 'DEVICE-DISABLED/DRIVER-DISABLED';
    DeviceStatusNoDriverMatch: Result := 'DEVICE-NO-DRIVER/NO-MATCH';
    DeviceStatusNoDriverDeclined: Result := 'DEVICE-NO-DRIVER/ALL-DECLINED';
    DeviceStatusNoDriverKernel: Result := 'DEVICE-NO-DRIVER/KERNEL-HANDLED';
    DeviceStatusRemoved: Result := 'DEVICE-REMOVED/GONE';
    DeviceStatusStopTimedOut: Result := 'DEVICE-FAILED/STOP-TIMED-OUT';
    DeviceStatusStopFailed: Result := 'DEVICE-FAILED/STOP-FAILED';
    DeviceStatusStoppedForRestart: Result := 'DEVICE-STOPPED/RESTARTING';
    DeviceStatusUnboundByAdministrator: Result := 'DEVICE-UNBOUND/BY-ADMINISTRATOR';
    DeviceStatusDriverFault: Result := 'DEVICE-FAILED/DRIVER-FAULT';
    DeviceStatusRecoveryLimit: Result := 'DEVICE-DISABLED/RECOVERY-LIMIT';
    DeviceStatusDriverHung: Result := 'DEVICE-DISABLED/DRIVER-HUNG';
    DeviceStatusRecovering: Result := 'DEVICE-STOPPED/RECOVERING';
    DeviceStatusNoDriverModuleUnloaded: Result := 'DEVICE-NO-DRIVER/MODULE-UNLOADED';
    DeviceStatusStoppedForSwap: Result := 'DEVICE-STOPPED/SWAPPING';
    DeviceStatusEjected: Result := 'DEVICE-STOPPED/EJECTED';
    DeviceStatusDisabledSafeMode: Result := 'DEVICE-DISABLED/SAFE-MODE';
    DeviceStatusDisabledLastKnownGood: Result := 'DEVICE-DISABLED/LAST-KNOWN-GOOD';
  else
    Result := 'DEVICE-UNKNOWN';
  end;
end;

procedure InitializeDeviceNodes;
var
  Root: PDeviceNode;
begin
  InitializeMutex(TreeLock);
  NodeCount := 0;
  NextId := 1;
  Generation := 1;
  Root := PDeviceNode(AllocateZeroedKernelMemory(SizeOf(TDeviceNode)));
  if Root = nil then
    Exit;
  Root^.Id := NextId;
  Inc(NextId);
  Root^.Bus := DeviceBusRoot;
  InitializeRuntimePowerRecord(Root^.Power, nil, Root);
  Root^.State := DeviceStateStarted;
  CopyText(@Root^.Location[0], 'root', SizeOf(Root^.Location));
  CopyText(@Root^.Name[0], 'This computer', SizeOf(Root^.Name));
  Root^.CreatedTime := UptimeMilliseconds;
  Root^.StateTime := Root^.CreatedTime;
  RecordHistory(Root);
  Nodes[0] := Root;
  NodeCount := 1;
end;

function NodeCallerIsFenced: Boolean;
var
  Owner: LongWord;
  Node: PDeviceNode;
begin
  Result := False;
  Owner := CurrentLedgerOwner;
  if Owner = 0 then
    Exit;
  Node := FindDeviceNode(Owner);
  Result := (Node <> nil) and Node^.Fenced;
end;

end.
