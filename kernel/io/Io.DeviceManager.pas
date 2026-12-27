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
  The device manager: binds drivers to device nodes
  (docs/architecture/driver-framework.md, "The device model").

  Drivers describe themselves (TDriverDescription: a name, a match
  table, the kernel service they need, a start routine) and register
  (Io.BuiltinDrivers, at start; modules later). A bus makes nodes and
  offers each (OfferDeviceNode): every driver whose table matches it
  becomes a candidate, the candidates are ranked (Io.DeviceMatching) and
  the best one that is not disabled is chosen. driver.disable=NAME[,...]
  disables drivers by name: their candidates lose, and a node whose
  only candidates are disabled is DeviceStateDisabled. The module
  loader disables more for one boot (DisableDriverForThisBoot): safe
  mode's modules left out, and the module last known good names; their
  nodes say which (DEVICE-DISABLED/SAFE-MODE, /LAST-KNOWN-GOOD).

  BindDevices starts what may start: a node with a chosen driver whose
  service runs (MarkDeviceServiceReady) and whose suppliers (its parent,
  its dependency links) are started, the earliest registered driver
  first (Io.DeviceStartPlanning). A driver that declines a node passes
  it to the next candidate; one that fails leaves it failed with the
  driver's reason. Whatever cannot start waits and says for what.
  Binding is serialized (the bind mutex), and no tree lock is held
  while a driver's routine runs; a driver may itself make nodes and
  bind them (a bus driver below a bus driver).

  After boot, buses offer new nodes (PCI hot plug) and call BindDevices
  again; everything is bound as it arrives.
}
unit Io.DeviceManager;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceMatching,
  Io.DeviceNodes;

const
  MaximumDeviceDrivers = 512;
  DisableOption = 'driver.disable';

procedure InitializeDeviceManager;

type
  { Why a driver is disabled. }
  TDriverDisableReason = (
    DriverNotDisabled,
    { driver.disable= names it. }
    DriverDisabledByOption,
    { Safe mode leaves its module out (Modules.Requests). }
    DriverDisabledBySafeMode,
    { Its module was being started when the machine last stopped, and
      driver.last-known-good=on leaves it out (Modules.LastKnownGood). }
    DriverDisabledByLastKnownGood,
    { The administrator's drivers disable, for the rest of this boot (the
      next boots have it in driver.disable=). }
    DriverDisabledByAdministrator);

{ Name (a driver's, which a module's stand-in shares with its module)
  is disabled for this boot for Reason; before its driver registers
  (a driver registered already keeps what it had). At most 32 names. }
procedure DisableDriverForThisBoot(Name: PChar; Reason: TDriverDisableReason);
{ Why Name is disabled, DriverNotDisabled if it is not. }
function DriverDisableReason(Name: PChar): TDriverDisableReason;
{ The status code (DEVICE-DISABLED/...) and the words for Reason. }
function DisabledStatusCode(Reason: TDriverDisableReason): LongWord;
function DisableReasonText(Reason: TDriverDisableReason): PChar;
{ The administrator's drivers disable and enable now (/dev/modules
  "disable NAME", "enable NAME"): the registered driver Name is
  disabled or enabled for the rest of this boot, whatever disabled it
  before (driver.disable=, safe mode, last known good). The devices it
  drives are not stopped here: the caller unbinds them, after showing
  their impact. Enabling offers it the devices without a driver it
  matches (those left disabled by it among them), then binds. False if
  the list of names is full. Passive level. }
function SetDriverDisabledByAdministrator(Name: PChar; Disabled: Boolean): Boolean;
{ Checking mode changed for Name (Io.ResourceLedger.SetDriverChecking):
  its registered driver's flag follows (its devices are checked from
  their next start). Passive level. }
procedure RefreshDriverChecking(Name: PChar);

type
  { What the frameworks above nodes (Io.SubFunctions,
    Io.DeviceComposites) add to binding; each optional. }
  TDeviceManagerHooks = record
    { Node must not start yet though its driver and suppliers would let
      it (a composite missing a part). }
    IsHeld: function(Node: PDeviceNode): Boolean;
    { Before each round of binding (the bind lock held): composites'
      parts found among the nodes made since. }
    BeforeBinding: procedure;
    { Node's driver started it (the bind lock held). }
    AfterStart: TNodeRoutine;
    { Node is removed (its state is DeviceStateRemoved already). }
    NodeRemoved: TNodeRoutine;
    { Node's started driver failed (MarkDeviceNodeFailed). }
    NodeFailed: TNodeRoutine;
  end;

procedure RegisterDeviceManagerHooks(constref Hooks: TDeviceManagerHooks);

procedure RegisterDeviceDriver(Driver: PDriverDescription);
{ Fills Driver in as a driver of Bus (the optional routines nil) and
  registers it. }
{ The same once devices are being bound (the binding lock taken): for
  drivers registered at run time. True if Driver is registered. }
function RegisterLateDeviceDriver(Driver: PDriverDescription): Boolean;
procedure RegisterBusDriver(var Driver: TDriverDescription; Bus: LongWord; Name: PChar; Matches: PDeviceMatch;
  Service: TDeviceService; Start: TStartDeviceRoutine);
{ RegisterBusDriver for a PCI driver. }
procedure RegisterPciDriver(var Driver: TDriverDescription; Name: PChar; Matches: PDeviceMatch;
  Service: TDeviceService; Start: TStartDeviceRoutine);
{ The driver slots used so far (a slot an unloaded module's driver left
  holds a vacant description: no name, no rules). }
function DeviceDriverCount: LongInt;
function DeviceDriverAt(Index: LongInt): PDriverDescription;
{ The registered driver named Name (not a retiring one), nil if none. }
function FindDeviceDriver(Name: PChar): PDriverDescription;

type
  { The module copy (the loader's slot and one) whose code or data holds
    Address; 0 for the kernel's. Lock free. }
  TDriverModuleQuery = function(Address: QWord): LongInt;

{ The module loader's: which module copy registers a driver. }
procedure SetDriverModuleQuery(Query: TDriverModuleQuery);
{ Module's driver named Name, nil if it has none. }
function FindModuleDriver(Module: LongInt; Name: PChar): PDriverDescription;
{ How many drivers Module registered, and how many nodes they drive. }
procedure CountModuleDrivers(Module: LongInt; out Count, Bound: LongInt);
{ Module's drivers retire (a swap to another copy: they keep the nodes
  chosen for them and take no others) or come back (the swap rolled
  back). }
procedure SetModuleDriversRetiring(Module: LongInt; Retiring: Boolean);
{ Module's drivers leave the driver list (the module is being
  unloaded): every node forgets them as candidates and choices, their
  slots are vacant for later drivers. A driver that still drives a node
  is left (the count of those is returned; the caller stops its nodes
  first). }
function UnregisterModuleDrivers(Module: LongInt): LongInt;
type
  { A framework's: Driver is unregistered (its module goes); what the
    framework keeps for it (a stop routine registered with it, a slot of
    its table) goes, as a driver's module_exit in Linux undoes its
    usb_register. Called with no lock of the device manager's held. }
  TDriverGoingRoutine = procedure(Driver: PDriverDescription);
{ At most MaximumDriverGoingRoutines; a module's framework removes its
  routine in its unit's finalization. }
procedure AddDriverGoingRoutine(Routine: TDriverGoingRoutine);
procedure RemoveDriverGoingRoutine(Routine: TDriverGoingRoutine);
{ A framework registering a driver description of its own (in its table)
  for a driver of a module: the description is that module's (Address is
  in it), unregistered with it. After RegisterBusDriver. }
procedure SetDriverOwnerAddress(var Driver: TDriverDescription; Address: Pointer);
{ The nodes whose driver is one of Module's (started, stopped or failed
  with it), at most Capacity of them; the count found (it may be more
  than Capacity). }
function FindModuleNodes(Module: LongInt; Nodes: PPDeviceNode; Capacity: LongInt): LongInt;

{ For buses: a published node is matched against the drivers. }
procedure OfferDeviceNode(Node: PDeviceNode);
{ The module loader's (Modules.Requests): told each node offered, after
  its candidates are found, so the modules its rules match can be
  loaded (Linux's uevent and modalias, for modprobe). The routine takes
  no lock but a spin lock and may not wait. }
procedure SetDeviceOfferHook(Hook: TNodeRoutine);
{ True if one of Driver's rules matches Node, as binding matches them
  (a module index entry's rules, Modules.Requests). }
function DriverMatchesNode(Driver: PDriverDescription; Node: PDeviceNode): Boolean;
{ For buses: Node must not start (StatusCode: why). }
procedure HoldDeviceNode(Node: PDeviceNode; StatusCode: LongWord; Reason: PChar);
{ For buses: the device is gone. }
procedure RemoveDeviceNode(Node: PDeviceNode);
{ For drivers that finish starting later (in a thread of their own):
  the started Node could not be brought up after all. }
procedure MarkDeviceNodeFailed(Node: PDeviceNode; Reason: PChar);
{ Node's stop failed or did not return (it stays failed with its
  driver): the binding it counted is given back, as a stop that ended
  gives it back with its driver (an unload or a swap waits for no
  device). }
procedure ReleaseFailedStopBinding(Node: PDeviceNode);
{ Supplier (nil: a firmware object that is no node, named by
  FirmwarePath) supplies Consumer. A link that would close a cycle is
  kept with DeviceLinkDroppedCycle and not waited on (logged once). }
procedure AddDeviceLink(Consumer, Supplier: PDeviceNode; Kind, Flags: LongWord; FirmwarePath: PChar);
{ The link of Kind from Consumer to Supplier goes (a composite's part
  played by another node now). }
procedure RemoveDeviceLink(Consumer, Supplier: PDeviceNode; Kind: LongWord);
{ Consumer's driver uses Supplier now through a link of Kind (a GPIO
  line connected), or no longer: DeviceLinkInUse set or cleared, so a
  stop of Supplier stops Consumer first (Io.DeviceStopPlanning). A link
  is added (weak) if the firmware described none. Passive level. }
procedure MarkDeviceLinkInUse(Consumer, Supplier: PDeviceNode; Kind: LongWord; InUse: Boolean);
{ A bus made New again for the device Old was made for (RP1's
  peripherals after RP1 started again): the links of other nodes to Old
  go to New (no longer in use: their drivers stopped with Old's). }
procedure MoveDeviceLinksToNode(Old, New: PDeviceNode);

procedure MarkDeviceServiceReady(Service: TDeviceService);
function DeviceServiceIsReady(Service: TDeviceService): Boolean;
{ Starts every node that may start, in order; the others wait. }
procedure BindDevices;
{ Starts Node now if its driver is chosen and its suppliers are
  started, whatever its service (the console's display, before the
  display framework takes the rest). True if it started. }
function StartDeviceNodeNow(Node: PDeviceNode): Boolean;

{ For buses that make and start nodes as one step (USB): while held,
  no other thread binds, so the nodes made are started by the thread
  that made them (StartBusChildNow), with the bus's own locks. Held
  recursively; never while waiting for a lock a driver's start takes. }
procedure AcquireDeviceBinding;
procedure ReleaseDeviceBinding;
{ True if the current thread holds the binding lock (it is starting a
  driver, or a bus holds binding): Modules.Requests' RequestModule
  refuses then, since a module's entry registers its drivers under it. }
function DeviceBindingIsHeldHere: Boolean;
{ For a bus driver making children (a USB device's interfaces, the
  devices on a hub): offers nothing, but starts the offered Node at
  once in this thread, trying its candidates in order until one starts
  it or none is left, as Linux probes a device when it is added. Its
  parent counts as started while it is starting (the bus driver making
  it is the parent's). A node that must wait for something else stays
  waiting, for BindDevices. }
procedure StartBusChildNow(Node: PDeviceNode);
{ Driver took Node along with another of its nodes (a USB driver
  claiming a further interface of its function): Node is bound to it
  and started, if no driver has it. }
procedure BindClaimedDeviceNode(Node: PDeviceNode; Driver: PDriverDescription; Reason: PChar);

{ The chosen driver of Node (bound or not), nil if none. }
function ChosenDriverOf(Node: PDeviceNode): PDriverDescription;

{ Matching again for drivers registered late (the driver index's user-
  mode drivers: Relay.Rematching). A driver is new to Node when it is
  not among Node's candidates: it was registered after they were
  found. }
{ The best new driver whose rule outranks the bound driver's (higher
  rank, or more conditions at the same rank, or a better device tree
  score); nil if none, if Node is not started or its driver was the
  administrator's choice. }
function NewDriverOutranking(Node: PDeviceNode): PDriverDescription;
{ NewDriverOutranking for a node bound by a generic driver's rule
  (DeviceRankGenericFallback: the HID driver, Linux's hid-generic):
  the new driver that should have it, nil if none or if the node is
  bound by a rule of its own. Linux's __hid_bus_driver_added, which
  reprobes the devices hid-generic holds when a driver that matches
  them registers. }
function NewDriverOutrankingGeneric(Node: PDeviceNode): PDriverDescription;
{ Node has no driver (none matched, or each declined) and a new driver
  matches it: its candidates are found again (those that declined keep
  their decline) and it is Found, for the next BindDevices. False if
  no new driver matches. A new driver that matches but is disabled
  (driver.disable=) makes the node Disabled, as if it had been
  registered when the node was offered. }
function OfferNodeToNewDrivers(Node: PDeviceNode): Boolean;

{ For Io.DeviceStopping (stop and start, migration phase 3). }
{ Node's driver was stopped and removed: the node keeps no driver and
  goes to State with StatusCode and Reason (Unbound, or Found to be
  bound again). }
procedure ForgetNodeDriver(Node: PDeviceNode; State, StatusCode: LongWord; Reason: PChar);
{ Node's candidates are matched again (an administrator's choice,
  Node^.ChosenDriver, ranked first) and it is Found: the next
  BindDevices starts it. False if Node^.ChosenDriver is set but does
  not match the node. }
function PrepareNodeForBinding(Node: PDeviceNode): Boolean;
{ Node (stopped, its driver's state kept) is started again by the same
  driver: its StartDevice finds DriverContext as it left it. }
function RestartStoppedNode(Node: PDeviceNode): Boolean;
{ Hook for Io.DeviceStopping: run before a driver's start, on the
  starting thread (unfencing a node it fenced). }
procedure SetBeforeStartHook(Hook: TNodeRoutine);
{ True if one of Node's memory resources holds Address. }
function NodeHoldsAddress(Node: PDeviceNode; Address: QWord): Boolean;

{ "[devices]" lines: every node of Bus with its state and driver, and a
  count; the nodes without a working driver say why. }
procedure WriteDeviceList(Bus: LongWord);
{ One node's "[devices]" line (a node a module's driver took after the
  list was written). }
procedure WriteDeviceNodeLine(Node: PDeviceNode);

implementation

uses
  { First: the units after it win where a name is in both. }
  Io.Manager,
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Io.UsbMatching,
  Io.AcpiMatching,
  Io.KernelHandledDevices,
  Io.DeviceTreeMatching,
  Io.SubFunctionMatching,
  Kernel.Mutex,
  Kernel.Options,
  Debug.Output,
  Io.TextBuffers,
  Io.DeviceEvents,
  Io.DeviceStartPlanning,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
  Io.RuntimePower,
  Modules.Area,
  Kernel.RecoveryPoints,
  Io.FaultInjectionRules,
  Io.FaultInjection;

const
  DisableListLength = 256;
  MaximumHookSets = 4;
  MaximumBootDisables = 32;
  BootDisableNameLength = 48;

type
  TStartPlan = record
    Count: LongInt;
    SupplierCount: LongInt;
    Items: array[0..MaximumDeviceNodes - 1] of TStartItem;
    Nodes: array[0..MaximumDeviceNodes - 1] of PDeviceNode;
    Suppliers: array[0..MaximumDeviceNodes * 2 - 1] of TStartSupplier;
    SupplierNodes: array[0..MaximumDeviceNodes * 2 - 1] of PDeviceNode;
  end;
  PStartPlan = ^TStartPlan;

var
  { What an unloaded module's driver slot holds: no name, bus 0 (no node
    is of it), no rules. }
  VacantDriver: TDriverDescription;
  DriverModuleQuery: TDriverModuleQuery = nil;
  { Registration order (ties between equal rules), never reused. }
  DriverOrderCounter: LongInt;
  BeforeStartHook: TNodeRoutine;
  StartSequenceCounter: QWord;
  BindLock: TMutex;
  { The frameworks' driver going routines (taken alone: a driver's
    registration may add one under the bind lock). }
  GoingLock: TMutex;
  Drivers: array[0..MaximumDeviceDrivers - 1] of PDriverDescription;
  DriverCount: LongInt;
  ServicesReady: set of TDeviceService;
  DisableList: array[0..DisableListLength - 1] of Char;
  { The names disabled for this boot by the module loader, and why
    (written before binding, read under the bind lock or before). }
  BootDisables: array[0..MaximumBootDisables - 1] of record
    Name: array[0..BootDisableNameLength - 1] of Char;
    Reason: TDriverDisableReason;
  end;
  BootDisableCount: LongInt;
  { The names the administrator enabled again this boot (drivers
    enable): not disabled for any reason. }
  AdministratorEnabled: array[0..MaximumBootDisables - 1] of array[0..BootDisableNameLength - 1] of Char;
  AdministratorEnabledCount: LongInt;
  { The bind loop's working memory (the bind lock held). }
  Plan: PStartPlan;
  HookSets: array[0..MaximumHookSets - 1] of TDeviceManagerHooks;
  HookSetCount: LongInt;
  { The module loader's, told each node offered. }
  OfferHook: TNodeRoutine;
  { Set by the first binding: from then on the driver list changes
    under the bind lock. }
  BindingStarted: Boolean;

procedure RegisterDeviceManagerHooks(constref Hooks: TDeviceManagerHooks);
begin
  if HookSetCount >= MaximumHookSets then
    Exit;
  HookSets[HookSetCount] := Hooks;
  Inc(HookSetCount);
end;

function NodeIsHeldByHooks(Node: PDeviceNode): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to HookSetCount - 1 do
    if Assigned(HookSets[Index].IsHeld) and HookSets[Index].IsHeld(Node) then
      Exit(True);
  Result := False;
end;

procedure RunBeforeBindingHooks;
var
  Index: LongInt;
begin
  for Index := 0 to HookSetCount - 1 do
    if Assigned(HookSets[Index].BeforeBinding) then
      HookSets[Index].BeforeBinding();
end;

const
  HookAfterStart = 0;
  HookNodeRemoved = 1;
  HookNodeFailed = 2;

procedure RunNodeHooks(Node: PDeviceNode; Which: LongInt);
var
  Index: LongInt;
  Routine: TNodeRoutine;
begin
  for Index := 0 to HookSetCount - 1 do
  begin
    case Which of
      HookAfterStart: Routine := HookSets[Index].AfterStart;
      HookNodeRemoved: Routine := HookSets[Index].NodeRemoved;
    else
      Routine := HookSets[Index].NodeFailed;
    end;
    if Assigned(Routine) then
      Routine(Node);
  end;
end;

procedure InitializeDeviceManager;
begin
  { The ledger first: what the drivers take from here on is theirs. }
  InitializeResourceLedger;
  StartResourceLedgerThread;
  InitializeDeviceEvents;
  InitializeDeviceNodes;
  InitializeMutex(BindLock);
  InitializeMutex(GoingLock);
  DriverCount := 0;
  DriverOrderCounter := 0;
  ZeroMemory(@VacantDriver, SizeOf(VacantDriver));
  VacantDriver.Name := '';
  ServicesReady := [];
  if not GetKernelOptionValue(DisableOption, @DisableList[0], SizeOf(DisableList)) then
    DisableList[0] := #0;
end;

{ True if Name is one of the comma separated names of driver.disable=. }
function NameIsDisabled(Name: PChar): Boolean;
var
  Start: LongInt;
  Index: LongInt;
  Length: LongInt;
begin
  Length := TextLength(Name);
  Start := 0;
  while DisableList[Start] <> #0 do
  begin
    Index := 0;
    while (Index < Length) and (DisableList[Start + Index] = Name[Index]) do
      Inc(Index);
    if (Index = Length) and ((DisableList[Start + Index] = ',') or (DisableList[Start + Index] = #0)) then
      Exit(True);
    while (DisableList[Start] <> ',') and (DisableList[Start] <> #0) do
      Inc(Start);
    if DisableList[Start] = ',' then
      Inc(Start);
  end;
  Result := False;
end;

function DriverDisableReason(Name: PChar): TDriverDisableReason;
var
  Index: LongInt;
begin
  for Index := 0 to AdministratorEnabledCount - 1 do
    if TextIsEqual(@AdministratorEnabled[Index][0], Name) then
      Exit(DriverNotDisabled);
  if NameIsDisabled(Name) then
    Exit(DriverDisabledByOption);
  for Index := 0 to BootDisableCount - 1 do
    if TextIsEqual(@BootDisables[Index].Name[0], Name) then
      Exit(BootDisables[Index].Reason);
  Result := DriverNotDisabled;
end;

procedure DisableDriverForThisBoot(Name: PChar; Reason: TDriverDisableReason);
begin
  if (Name = nil) or (Reason = DriverNotDisabled) or (DriverDisableReason(Name) <> DriverNotDisabled) or
     (BootDisableCount >= MaximumBootDisables) then
    Exit;
  CopyText(@BootDisables[BootDisableCount].Name[0], Name, BootDisableNameLength);
  BootDisables[BootDisableCount].Reason := Reason;
  Inc(BootDisableCount);
end;

function DisabledStatusCode(Reason: TDriverDisableReason): LongWord;
begin
  case Reason of
    DriverDisabledBySafeMode: Result := DeviceStatusDisabledSafeMode;
    DriverDisabledByLastKnownGood: Result := DeviceStatusDisabledLastKnownGood;
  else
    Result := DeviceStatusDisabledDriver;
  end;
end;

function DisableReasonText(Reason: TDriverDisableReason): PChar;
begin
  case Reason of
    DriverDisabledBySafeMode: Result := 'safe mode';
    DriverDisabledByLastKnownGood: Result := 'last known good: it was starting when the machine last stopped';
    DriverDisabledByAdministrator: Result := 'the administrator (drivers disable)';
  else
    Result := 'driver.disable=';
  end;
end;

function DriverModuleOf(Driver: PDriverDescription): LongInt;
var
  Query: TDriverModuleQuery;
begin
  Result := 0;
  Query := DriverModuleQuery;
  if not Assigned(Query) then
    Exit;
  if Driver^.OwnerAddress <> nil then
    Result := Query(QWord(Driver^.OwnerAddress));
  if Result = 0 then
    Result := Query(QWord(Driver));
  if (Result = 0) and Assigned(Driver^.StartDevice) then
    Result := Query(QWord(Pointer(Driver^.StartDevice)));
end;

{ A free slot: a vacant one, else the next; -1 if the list is full. }
function FreeDriverSlot: LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to DriverCount - 1 do
    if Drivers[Index] = @VacantDriver then
      Exit(Index);
  if DriverCount < MaximumDeviceDrivers then
    Exit(DriverCount);
  Result := -1;
end;

procedure RegisterDeviceDriver(Driver: PDriverDescription);
var
  Locked: Boolean;
  Slot: LongInt;
begin
  { Once binding runs, a module's entry registers its drivers while
    other threads bind: the list changes under the binding lock (which
    is recursive, so a caller holding it already may call this). }
  Locked := BindingStarted;
  if Locked then
    AcquireMutex(BindLock);
  { A name may be registered again only by the copy replacing a retiring
    driver's module (FindDeviceDriver leaves retiring ones out). }
  if (Driver <> nil) and (FindDeviceDriver(Driver^.Name) = nil) then
  begin
    Slot := FreeDriverSlot;
    if Slot >= 0 then
    begin
      Driver^.Order := DriverOrderCounter;
      Inc(DriverOrderCounter);
      Driver^.Disabled := DriverDisableReason(Driver^.Name) <> DriverNotDisabled;
      Driver^.Checked := DriverIsChecked(Driver^.Name);
      Driver^.BoundCount := 0;
      Driver^.Module := DriverModuleOf(Driver);
      Driver^.Retiring := False;
      Drivers[Slot] := Driver;
      if Slot = DriverCount then
        Inc(DriverCount);
    end;
  end;
  if Locked then
    ReleaseMutex(BindLock);
end;

procedure SetDriverModuleQuery(Query: TDriverModuleQuery);
begin
  DriverModuleQuery := Query;
end;

function FindModuleDriver(Module: LongInt; Name: PChar): PDriverDescription;
var
  Index: LongInt;
begin
  Result := nil;
  if Module = 0 then
    Exit;
  AcquireMutex(BindLock);
  for Index := 0 to DriverCount - 1 do
    if (Drivers[Index]^.Module = Module) and (Drivers[Index] <> @VacantDriver) and
       TextIsEqual(Drivers[Index]^.Name, Name) then
    begin
      Result := Drivers[Index];
      Break;
    end;
  ReleaseMutex(BindLock);
end;

procedure CountModuleDrivers(Module: LongInt; out Count, Bound: LongInt);
var
  Index: LongInt;
begin
  Count := 0;
  Bound := 0;
  if Module = 0 then
    Exit;
  AcquireMutex(BindLock);
  for Index := 0 to DriverCount - 1 do
    if (Drivers[Index] <> @VacantDriver) and (Drivers[Index]^.Module = Module) then
    begin
      Inc(Count);
      Inc(Bound, Drivers[Index]^.BoundCount);
    end;
  ReleaseMutex(BindLock);
end;

procedure SetModuleDriversRetiring(Module: LongInt; Retiring: Boolean);
var
  Index: LongInt;
begin
  if Module = 0 then
    Exit;
  AcquireMutex(BindLock);
  for Index := 0 to DriverCount - 1 do
    if (Drivers[Index] <> @VacantDriver) and (Drivers[Index]^.Module = Module) then
      Drivers[Index]^.Retiring := Retiring;
  ReleaseMutex(BindLock);
end;

{ The bind lock held: Node forgets driver slot Slot (its candidates
  close up, its choice is cleared). }
procedure ForgetDriverSlotOfNode(Node: PDeviceNode; Slot: LongInt);
var
  Index: LongInt;
  Kept: LongInt;
begin
  if Node^.ChosenDriver = Drivers[Slot] then
    Node^.ChosenDriver := nil;
  Kept := 0;
  for Index := 0 to Node^.CandidateCount - 1 do
    if Node^.Candidates[Index].DriverIndex <> Slot then
    begin
      if Kept <> Index then
      begin
        Node^.Candidates[Kept] := Node^.Candidates[Index];
        Node^.CandidateText[Kept] := Node^.CandidateText[Index];
      end;
      Inc(Kept);
    end;
  { The entries closed up over are cleared: their match pointed into the
    module going (the reference scan reads the whole node). }
  for Index := Kept to Node^.CandidateCount - 1 do
  begin
    ZeroMemory(@Node^.Candidates[Index], SizeOf(Node^.Candidates[Index]));
    Node^.CandidateText[Index][0] := #0;
  end;
  Node^.CandidateCount := Kept;
end;

const
  MaximumDriverGoingRoutines = 8;
  { A module's drivers (the largest registers a few dozen). }
  MaximumGoneAtOnce = 128;

var
  DriverGoingRoutines: array[0..MaximumDriverGoingRoutines - 1] of TDriverGoingRoutine;

procedure AddDriverGoingRoutine(Routine: TDriverGoingRoutine);
var
  Index: LongInt;
begin
  AcquireMutex(GoingLock);
  for Index := 0 to MaximumDriverGoingRoutines - 1 do
    if DriverGoingRoutines[Index] = nil then
    begin
      DriverGoingRoutines[Index] := Routine;
      Break;
    end;
  ReleaseMutex(GoingLock);
end;

procedure RemoveDriverGoingRoutine(Routine: TDriverGoingRoutine);
var
  Index: LongInt;
begin
  AcquireMutex(GoingLock);
  for Index := 0 to MaximumDriverGoingRoutines - 1 do
    if DriverGoingRoutines[Index] = Routine then
      DriverGoingRoutines[Index] := nil;
  ReleaseMutex(GoingLock);
end;

{ The frameworks are told of each driver unregistered (the table no
  longer names it). }
procedure TellDriversGoing(Gone: PPDriverDescription; Count: LongInt);
var
  Index: LongInt;
  Routine: LongInt;
  Going: array[0..MaximumDriverGoingRoutines - 1] of TDriverGoingRoutine;
begin
  AcquireMutex(GoingLock);
  Going := DriverGoingRoutines;
  ReleaseMutex(GoingLock);
  for Index := 0 to Count - 1 do
    for Routine := 0 to MaximumDriverGoingRoutines - 1 do
      if Assigned(Going[Routine]) then
        Going[Routine](Gone[Index]);
end;

function UnregisterModuleDrivers(Module: LongInt): LongInt;
var
  Index: LongInt;
  NodeIndex: LongInt;
  Node: PDeviceNode;
  Gone: array[0..MaximumGoneAtOnce - 1] of PDriverDescription;
  GoneCount: LongInt;
begin
  Result := 0;
  GoneCount := 0;
  if Module = 0 then
    Exit;
  AcquireMutex(BindLock);
  for Index := 0 to DriverCount - 1 do
  begin
    if (Drivers[Index] = @VacantDriver) or (Drivers[Index]^.Module <> Module) then
      Continue;
    if Drivers[Index]^.BoundCount > 0 then
    begin
      Inc(Result);
      Continue;
    end;
    LockDeviceTree;
    for NodeIndex := 0 to DeviceNodeCount - 1 do
    begin
      Node := DeviceNodeAt(NodeIndex);
      if Node = nil then
        Continue;
      ForgetDriverSlotOfNode(Node, Index);
      { A node its driver failed on (not counted as bound) forgets it
        too: nothing may point into the module's memory once it goes. }
      if Node^.Driver = Drivers[Index] then
      begin
        Node^.Driver := nil;
        Node^.Match := nil;
        Node^.DriverContext := nil;
      end;
    end;
    UnlockDeviceTree;
    if GoneCount < MaximumGoneAtOnce then
    begin
      Gone[GoneCount] := Drivers[Index];
      Inc(GoneCount);
    end;
    Drivers[Index] := @VacantDriver;
  end;
  ReleaseMutex(BindLock);
  TellDriversGoing(@Gone[0], GoneCount);
  { None of its drivers drives a device any more: the driver objects its
    drivers made for their devices go too (Io.Manager), so no record of
    the kernel's heap still names the module's routines (a disk driver's
    transfer routine in its dispatch table kept every old copy of nvme
    and virtio-blk after a recovery's swap). }
  if Result = 0 then
    Io.Manager.DeleteModuleDriverObjects(Module, DriverModuleQuery);
end;

function FindModuleNodes(Module: LongInt; Nodes: PPDeviceNode; Capacity: LongInt): LongInt;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  Result := 0;
  if Module = 0 then
    Exit;
  LockDeviceTree;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node = nil) or (Node^.Driver = nil) or (Node^.Driver^.Module <> Module) or
       (Node^.State = DeviceStateRemoved) then
      Continue;
    if Result < Capacity then
      Nodes[Result] := Node;
    Inc(Result);
  end;
  UnlockDeviceTree;
end;

procedure SetDeviceOfferHook(Hook: TNodeRoutine);
begin
  OfferHook := Hook;
end;

function RegisterLateDeviceDriver(Driver: PDriverDescription): Boolean;
begin
  AcquireMutex(BindLock);
  RegisterDeviceDriver(Driver);
  Result := FindDeviceDriver(Driver^.Name) = Driver;
  ReleaseMutex(BindLock);
end;

procedure RegisterBusDriver(var Driver: TDriverDescription; Bus: LongWord; Name: PChar; Matches: PDeviceMatch;
  Service: TDeviceService; Start: TStartDeviceRoutine);
begin
  ZeroMemory(@Driver, SizeOf(Driver));
  Driver.Name := Name;
  Driver.Bus := Bus;
  Driver.Matches := Matches;
  Driver.Service := Service;
  Driver.StartDevice := Start;
  RegisterDeviceDriver(@Driver);
end;

procedure SetDriverOwnerAddress(var Driver: TDriverDescription; Address: Pointer);
begin
  AcquireMutex(BindLock);
  Driver.OwnerAddress := Address;
  Driver.Module := DriverModuleOf(@Driver);
  ReleaseMutex(BindLock);
end;

procedure RegisterPciDriver(var Driver: TDriverDescription; Name: PChar; Matches: PDeviceMatch;
  Service: TDeviceService; Start: TStartDeviceRoutine);
begin
  RegisterBusDriver(Driver, DeviceBusPci, Name, Matches, Service, Start);
end;

function DeviceDriverCount: LongInt;
begin
  Result := DriverCount;
end;

function DeviceDriverAt(Index: LongInt): PDriverDescription;
begin
  if (Index < 0) or (Index >= DriverCount) then
    Exit(nil);
  Result := Drivers[Index];
end;

function FindDeviceDriver(Name: PChar): PDriverDescription;
var
  Index: LongInt;
begin
  for Index := 0 to DriverCount - 1 do
    if (Drivers[Index] <> @VacantDriver) and not Drivers[Index]^.Retiring and
       TextIsEqual(Drivers[Index]^.Name, Name) then
      Exit(Drivers[Index]);
  Result := nil;
end;

function ChosenIndex(Node: PDeviceNode): LongInt;
begin
  Result := NextCandidateToTry(Node^.Candidates, Node^.CandidateCount);
end;

function ChosenDriverOf(Node: PDeviceNode): PDriverDescription;
var
  Index: LongInt;
begin
  if Node^.Driver <> nil then
    Exit(Node^.Driver);
  Index := ChosenIndex(Node);
  if Index < 0 then
    Exit(nil);
  Result := Drivers[Node^.Candidates[Index].DriverIndex];
end;

function NodeHoldsAddress(Node: PDeviceNode; Address: QWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Node^.ResourceCount - 1 do
    if (Node^.Resources[Index].Kind = DeviceResourceMemory) and (Address >= Node^.Resources[Index].Start) and
       (Address - Node^.Resources[Index].Start < Node^.Resources[Index].Length) then
      Exit(True);
  Result := False;
end;

{ --- Candidates ------------------------------------------------------------ }

{ The entry of Driver's table that applies to Node, nil if none; Rank
  its rank, Score how well a device tree entry matched (0 otherwise). }
function MatchOf(Driver: PDriverDescription; Node: PDeviceNode; out Rank: LongWord; out Score: LongInt): PDeviceMatch;
begin
  Result := nil;
  Rank := 0;
  Score := 0;
  if Driver^.Bus <> Node^.Bus then
    Exit;
  if Node^.Bus = DeviceBusDeviceTree then
    Result := BestCompatibleMatch(Driver^.Matches, Node^.Compatible, Score)
  else if Node^.Bus = DeviceBusPci then
    Result := BestPciMatch(Driver^.Matches, Node^.Pci)
  else if (Node^.Bus = DeviceBusUsb) and
     (((Driver^.Flags and DriverFlagUsbDevice) <> 0) <> Node^.Usb.IsInterface) then
    { A device driver binds devices, an interface driver interfaces. }
    Result := FirstUsbMatch(Driver^.Matches, Node^.Usb)
  else if (Node^.Bus = DeviceBusSubFunction) or (Node^.Bus = DeviceBusComposite) then
    Result := BestSubFunctionMatch(Driver^.Matches, Node^.Bus, Node^.SubFunction)
  else if (Node^.Bus = DeviceBusAcpi) or (Node^.Bus = DeviceBusI2c) then
  begin
    { The rank is the id's that matched (the _HID, a _CID, ...). }
    Result := FirstAcpiMatch(Driver^.Matches, Node^.Bus, Node^.Acpi, Rank);
    Exit;
  end;
  if Result <> nil then
    Rank := MatchRank(Result^);
end;

function DriverMatchesNode(Driver: PDriverDescription; Node: PDeviceNode): Boolean;
var
  Rank: LongWord;
  Score: LongInt;
begin
  Result := (Driver <> nil) and (Node <> nil) and (MatchOf(Driver, Node, Rank, Score) <> nil);
end;

procedure FindCandidates(Node: PDeviceNode);
var
  PreviousOwner: LongWord;
  Index: LongInt;
  Match: PDeviceMatch;
  Rank: LongWord;
  Score: LongInt;
  Candidate: TMatchCandidate;
begin
  Node^.CandidateCount := 0;
  { No match of an earlier list is left past the new one's end. }
  ZeroMemory(@Node^.Candidates, SizeOf(Node^.Candidates));
  for Index := 0 to DriverCount - 1 do
  begin
    { A retiring driver (its module being swapped) takes only the nodes
      chosen for it. }
    if Drivers[Index]^.Retiring and (Node^.ChosenDriver <> Drivers[Index]) then
      Continue;
    Match := MatchOf(Drivers[Index], Node, Rank, Score);
    if (Match = nil) or (Node^.CandidateCount >= DeviceMaximumCandidates) then
      Continue;
    ZeroMemory(@Candidate, SizeOf(Candidate));
    Candidate.DriverIndex := Index;
    Candidate.Order := Drivers[Index]^.Order;
    Candidate.Rank := Rank;
    Candidate.MatchScore := Score;
    Candidate.Conditions := MatchConditionCount(Match^);
    Candidate.Match := Match;
    Candidate.Disabled := Drivers[Index]^.Disabled;
    if Candidate.Disabled then
      Candidate.Outcome := DeviceCandidateDisabled;
    if Assigned(Drivers[Index]^.ProbeDevice) and not Candidate.Disabled then
    begin
      PreviousOwner := EnterLedgerOwner(LongWord(Node^.Id));
      Candidate.ProbeScore := Drivers[Index]^.ProbeDevice(Node);
      LeaveLedgerOwner(PreviousOwner);
    end;
    Node^.Candidates[Node^.CandidateCount] := Candidate;
    Inc(Node^.CandidateCount);
  end;
  { An administrator's choice beats every rule (the design's ranks). }
  if Node^.ChosenDriver <> nil then
    for Index := 0 to Node^.CandidateCount - 1 do
      if Drivers[Node^.Candidates[Index].DriverIndex] = Node^.ChosenDriver then
        Node^.Candidates[Index].Rank := DeviceRankUserChoice;
  OrderCandidates(Node^.Candidates, Node^.CandidateCount);
  for Index := 0 to Node^.CandidateCount - 1 do
    if Node^.Candidates[Index].Disabled then
    begin
      CopyText(@Node^.CandidateText[Index][0], 'disabled by ', NodeCandidateTextLength);
      AppendText(@Node^.CandidateText[Index][0], NodeCandidateTextLength,
        DisableReasonText(DriverDisableReason(Drivers[Node^.Candidates[Index].DriverIndex]^.Name)));
    end
    else
      Node^.CandidateText[Index][0] := #0;
end;

{ Says why Node's driver is disabled in Reason and returns the status
  code: the first disabled candidate's reason. }
function SayDisabled(Node: PDeviceNode; Reason: PChar; Capacity: PtrUInt): LongWord;
var
  Index: LongInt;
  Name: PChar;
  Why: TDriverDisableReason;
begin
  Reason[0] := #0;
  Result := DeviceStatusDisabledDriver;
  for Index := 0 to Node^.CandidateCount - 1 do
    if Node^.Candidates[Index].Disabled then
    begin
      Name := Drivers[Node^.Candidates[Index].DriverIndex]^.Name;
      Why := DriverDisableReason(Name);
      Result := DisabledStatusCode(Why);
      case Why of
        DriverDisabledBySafeMode:
          begin
            AppendText(Reason, Capacity, 'safe mode: ');
            AppendText(Reason, Capacity, Name);
            AppendText(Reason, Capacity, ' is not loaded in safe mode');
          end;
        DriverDisabledByLastKnownGood:
          begin
            AppendText(Reason, Capacity, 'last known good: ');
            AppendText(Reason, Capacity, Name);
            AppendText(Reason, Capacity, ' was starting when the machine last stopped; left out this boot');
          end;
      else
        AppendText(Reason, Capacity, 'its driver is disabled (driver.disable=');
        AppendText(Reason, Capacity, Name);
        AppendText(Reason, Capacity, ')');
      end;
      Exit;
    end;
  AppendText(Reason, Capacity, 'its driver is disabled (driver.disable=)');
end;

{ No driver matches: the kernel has it itself (Io.KernelHandledDevices),
  or nothing does. }
procedure SayNoMatch(Node: PDeviceNode);
var
  Reason: PChar;
begin
  Reason := KernelHandledReason(Node);
  if Reason <> nil then
    SetDeviceNodeState(Node, DeviceStateNoDriver, DeviceStatusNoDriverKernel, Reason, 0)
  else
    SetDeviceNodeState(Node, DeviceStateNoDriver, DeviceStatusNoDriverMatch, 'no driver matches its identifiers', 0);
end;

procedure OfferDeviceNode(Node: PDeviceNode);
var
  Reason: array[0..DeviceStatusTextLength - 1] of Char;
  Code: LongWord;
begin
  if Assigned(OfferHook) then
    OfferHook(Node);
  AcquireMutex(BindLock);
  FindCandidates(Node);
  if Node^.HeldStatus <> 0 then
    { The bus said why already. }
  else if Node^.CandidateCount = 0 then
    SayNoMatch(Node)
  else if ChosenIndex(Node) < 0 then
  begin
    Code := SayDisabled(Node, @Reason[0], SizeOf(Reason));
    SetDeviceNodeState(Node, DeviceStateDisabled, Code, @Reason[0], 0);
  end;
  ReleaseMutex(BindLock);
end;

procedure HoldDeviceNode(Node: PDeviceNode; StatusCode: LongWord; Reason: PChar);
begin
  Node^.HeldStatus := StatusCode;
  SetDeviceNodeState(Node, DeviceStateFailed, StatusCode, Reason, DeviceEventStartFailed);
end;

procedure RemoveDeviceNode(Node: PDeviceNode);
begin
  if Node^.State = DeviceStateRemoved then
    Exit;
  if (Node^.Driver <> nil) and (Node^.State = DeviceStateStarted) and (Node^.Driver^.BoundCount > 0) then
    Dec(Node^.Driver^.BoundCount);
  SetDeviceNodeState(Node, DeviceStateRemoved, DeviceStatusRemoved, 'the hardware is gone', DeviceEventNodeRemoved);
  { What its driver still holds is a leak (looked for once things have
    settled: Io.ResourceLedger). }
  ScheduleRemovalCheck(LongWord(Node^.Id));
  { Its runtime power holds on its parent and suppliers go. }
  RuntimePowerNodeRemoved(Node);
  { Its sub-nodes go with it; composites lose a part. }
  RunNodeHooks(Node, HookNodeRemoved);
end;

procedure ReleaseFailedStopBinding(Node: PDeviceNode);
begin
  AcquireMutex(BindLock);
  if (Node^.Driver <> nil) and (Node^.Driver^.BoundCount > 0) then
    Dec(Node^.Driver^.BoundCount);
  ReleaseMutex(BindLock);
end;

procedure MarkDeviceNodeFailed(Node: PDeviceNode; Reason: PChar);
begin
  if Node^.State <> DeviceStateStarted then
    Exit;
  AcquireMutex(BindLock);
  if (Node^.Driver <> nil) and (Node^.Driver^.BoundCount > 0) then
    Dec(Node^.Driver^.BoundCount);
  SetDeviceNodeState(Node, DeviceStateFailed, DeviceStatusStartFailedDriver, Reason, DeviceEventStartFailed);
  ReleaseMutex(BindLock);
  RunNodeHooks(Node, HookNodeFailed);
end;

{ --- Links ------------------------------------------------------------------ }

function GraphSupplierCount(Context: Pointer; Node: Pointer): LongInt;
begin
  Result := PDeviceNode(Node)^.LinkCount + 1;
end;

{ Index 0 is the parent, then the links that are followed. }
function GraphSupplierAt(Context: Pointer; Node: Pointer; Index: LongInt): Pointer;
var
  Link: ^TDeviceLinkRecord;
begin
  if Index = 0 then
    Exit(PDeviceNode(Node)^.Parent);
  Link := @PDeviceNode(Node)^.Links[Index - 1];
  if (Link^.Flags and (DeviceLinkDroppedCycle or DeviceLinkUnresolved or DeviceLinkRelaxed)) <> 0 then
    Exit(nil);
  Result := Link^.Supplier;
end;

procedure SayDroppedCycle(Consumer, Supplier: PDeviceNode);
begin
  DebugBeginMessage;
  DebugWriteTag('devices');
  DebugWrite(@Consumer^.Location[0]);
  DebugWrite(': the link to ');
  DebugWrite(@Supplier^.Location[0]);
  DebugWriteLine(' would close a cycle; kept but not waited on');
  DebugEndMessage;
end;

procedure AddDeviceLink(Consumer, Supplier: PDeviceNode; Kind, Flags: LongWord; FirmwarePath: PChar);
var
  Graph: TLinkGraph;
  Link: ^TDeviceLinkRecord;
  Dropped: Boolean;
begin
  if (Consumer = nil) or (Consumer^.LinkCount >= MaximumNodeLinks) then
    Exit;
  Dropped := False;
  if Supplier = nil then
    Flags := Flags or DeviceLinkUnresolved
  else
  begin
    Graph.Context := nil;
    Graph.SupplierCount := @GraphSupplierCount;
    Graph.SupplierAt := @GraphSupplierAt;
    LockDeviceTree;
    Dropped := LinkWouldCloseCycle(Graph, Consumer, Supplier);
    UnlockDeviceTree;
    if Dropped then
      Flags := Flags or DeviceLinkDroppedCycle;
  end;
  LockDeviceTree;
  Link := @Consumer^.Links[Consumer^.LinkCount];
  Link^.Supplier := Supplier;
  Link^.Kind := Kind;
  Link^.Flags := Flags;
  Link^.FirmwarePath[0] := #0;
  if FirmwarePath <> nil then
    CopyText(@Link^.FirmwarePath[0], FirmwarePath, SizeOf(Link^.FirmwarePath));
  Inc(Consumer^.LinkCount);
  NoteDeviceTreeChange;
  UnlockDeviceTree;
  if Dropped then
    SayDroppedCycle(Consumer, Supplier);
end;

procedure RemoveDeviceLink(Consumer, Supplier: PDeviceNode; Kind: LongWord);
var
  Index: LongInt;
  Kept: LongInt;
begin
  if (Consumer = nil) or (Supplier = nil) then
    Exit;
  LockDeviceTree;
  Kept := 0;
  for Index := 0 to Consumer^.LinkCount - 1 do
  begin
    if (Consumer^.Links[Index].Supplier = Supplier) and (Consumer^.Links[Index].Kind = Kind) then
      Continue;
    if Kept <> Index then
      Consumer^.Links[Kept] := Consumer^.Links[Index];
    Inc(Kept);
  end;
  if Kept <> Consumer^.LinkCount then
  begin
    Consumer^.LinkCount := Kept;
    NoteDeviceTreeChange;
  end;
  UnlockDeviceTree;
end;

procedure MoveDeviceLinksToNode(Old, New: PDeviceNode);
var
  Index: LongInt;
  LinkIndex: LongInt;
  Node: PDeviceNode;
  Moved: Boolean;
begin
  if (Old = nil) or (New = nil) or (Old = New) then
    Exit;
  Moved := False;
  LockDeviceTree;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if (Node = nil) or (Node = Old) or (Node = New) then
      Continue;
    for LinkIndex := 0 to Node^.LinkCount - 1 do
      if Node^.Links[LinkIndex].Supplier = Old then
      begin
        Node^.Links[LinkIndex].Supplier := New;
        Node^.Links[LinkIndex].Flags := Node^.Links[LinkIndex].Flags and not DeviceLinkInUse;
        Moved := True;
      end;
  end;
  if Moved then
    NoteDeviceTreeChange;
  UnlockDeviceTree;
end;

procedure MarkDeviceLinkInUse(Consumer, Supplier: PDeviceNode; Kind: LongWord; InUse: Boolean);
var
  Index: LongInt;
  Found: Boolean;
begin
  if (Consumer = nil) or (Supplier = nil) or (Consumer = Supplier) then
    Exit;
  Found := False;
  LockDeviceTree;
  for Index := 0 to Consumer^.LinkCount - 1 do
    if (Consumer^.Links[Index].Supplier = Supplier) and (Consumer^.Links[Index].Kind = Kind) then
    begin
      Found := True;
      if InUse then
        Consumer^.Links[Index].Flags := Consumer^.Links[Index].Flags or DeviceLinkInUse
      else
        Consumer^.Links[Index].Flags := Consumer^.Links[Index].Flags and not DeviceLinkInUse;
    end;
  if Found then
    NoteDeviceTreeChange;
  UnlockDeviceTree;
  if not Found and InUse then
    AddDeviceLink(Consumer, Supplier, Kind, DeviceLinkWeak or DeviceLinkInUse, nil);
end;

{ --- Binding ----------------------------------------------------------------- }

procedure MarkDeviceServiceReady(Service: TDeviceService);
begin
  Include(ServicesReady, Service);
  BindDevices;
end;

function DeviceServiceIsReady(Service: TDeviceService): Boolean;
begin
  Result := Service in ServicesReady;
end;

function SupplierStateOf(Node: PDeviceNode): TSupplierState;
begin
  case Node^.State of
    DeviceStateStarted: Result := SupplierStarted;
    DeviceStateNoDriver: Result := SupplierNoDriver;
    DeviceStateFailed: Result := SupplierFailed;
    DeviceStateDisabled: Result := SupplierDisabled;
    DeviceStateRemoved, DeviceStateRemoving: Result := SupplierRemoved;
  else
    Result := SupplierPending;
  end;
end;

function NodeMayBeStarted(Node: PDeviceNode): Boolean;
begin
  Result := ((Node^.State = DeviceStateFound) or (Node^.State = DeviceStateWaiting)) and (Node^.HeldStatus = 0) and
    (ChosenIndex(Node) >= 0) and not NodeIsHeldByHooks(Node);
end;

procedure AddSupplier(Supplier: PDeviceNode; Optional, Weak: Boolean);
begin
  if Plan^.SupplierCount >= Length(Plan^.Suppliers) then
    Exit;
  Plan^.Suppliers[Plan^.SupplierCount].State := SupplierStateOf(Supplier);
  Plan^.Suppliers[Plan^.SupplierCount].Optional := Optional;
  Plan^.Suppliers[Plan^.SupplierCount].Weak := Weak;
  { Found by FindWeakSupplierItems once every item is in the plan. }
  Plan^.Suppliers[Plan^.SupplierCount].Item := -1;
  Plan^.SupplierNodes[Plan^.SupplierCount] := Supplier;
  Inc(Plan^.SupplierCount);
end;

procedure AddPlanItem(Node: PDeviceNode; IgnoreService: Boolean);
var
  Item: PStartItem;
  Driver: PDriverDescription;
  Index: LongInt;
  Link: ^TDeviceLinkRecord;
begin
  if Plan^.Count >= MaximumDeviceNodes then
    Exit;
  Driver := ChosenDriverOf(Node);
  Item := @Plan^.Items[Plan^.Count];
  Plan^.Nodes[Plan^.Count] := Node;
  Inc(Plan^.Count);
  Item^.DriverOrder := Driver^.Order;
  Item^.NodeOrder := Node^.Id;
  Item^.ServiceReady := IgnoreService or (Driver^.Service in ServicesReady);
  Item^.Done := False;
  Item^.FirstSupplier := Plan^.SupplierCount;
  if Node^.Parent <> nil then
    AddSupplier(Node^.Parent, False, False);
  for Index := 0 to Node^.LinkCount - 1 do
  begin
    Link := @Node^.Links[Index];
    if (Link^.Supplier <> nil) and
       ((Link^.Flags and (DeviceLinkDroppedCycle or DeviceLinkUnresolved or DeviceLinkRelaxed)) = 0) then
      AddSupplier(Link^.Supplier, (Link^.Flags and DeviceLinkOptional) <> 0, (Link^.Flags and DeviceLinkWeak) <> 0);
  end;
  Item^.SupplierCount := Plan^.SupplierCount - Item^.FirstSupplier;
end;

{ A weak supplier holds its consumer while it may start itself: its
  item in the plan, if it has one. }
procedure FindWeakSupplierItems;
var
  Index: LongInt;
  ItemIndex: LongInt;
begin
  for Index := 0 to Plan^.SupplierCount - 1 do
    if Plan^.Suppliers[Index].Weak then
      for ItemIndex := 0 to Plan^.Count - 1 do
        if Plan^.Nodes[ItemIndex] = Plan^.SupplierNodes[Index] then
        begin
          Plan^.Suppliers[Index].Item := ItemIndex;
          Break;
        end;
end;

{ Every node that may be started, with its suppliers as they are now. }
procedure BuildPlan;
var
  Index: LongInt;
  Node: PDeviceNode;
begin
  Plan^.Count := 0;
  Plan^.SupplierCount := 0;
  LockDeviceTree;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if NodeMayBeStarted(Node) then
      AddPlanItem(Node, False);
  end;
  FindWeakSupplierItems;
  UnlockDeviceTree;
end;

procedure DescribeWait(Node: PDeviceNode; Reason: TWaitReason; Supplier: PDeviceNode; out StatusCode: LongWord;
  Text: PChar; Capacity: PtrUInt);
var
  Driver: PDriverDescription;
begin
  Text[0] := #0;
  if Reason = WaitKernelService then
  begin
    StatusCode := DeviceStatusWaitingKernelService;
    Driver := ChosenDriverOf(Node);
    AppendText(Text, Capacity, 'waits for the kernel''s ');
    case Driver^.Service of
      DeviceServicePlatform: AppendText(Text, Capacity, 'device manager');
      DeviceServiceBuses: AppendText(Text, Capacity, 'buses');
      DeviceServiceIoSystem: AppendText(Text, Capacity, 'I/O system');
      DeviceServiceDisplays: AppendText(Text, Capacity, 'display framework');
    end;
    AppendText(Text, Capacity, ' (driver ');
    AppendText(Text, Capacity, Driver^.Name);
    AppendText(Text, Capacity, ')');
    Exit;
  end;
  case Reason of
    WaitSupplierNoDriver: StatusCode := DeviceStatusWaitingSupplierNoDriver;
    WaitSupplierFailed: StatusCode := DeviceStatusWaitingSupplierFailed;
    WaitSupplierDisabled: StatusCode := DeviceStatusWaitingSupplierDisabled;
    WaitSupplierRemoved: StatusCode := DeviceStatusWaitingSupplierRemoved;
  else
    StatusCode := DeviceStatusWaitingSupplier;
  end;
  AppendText(Text, Capacity, 'waits for ');
  if Supplier = nil then
  begin
    AppendText(Text, Capacity, 'a supplier');
    Exit;
  end;
  AppendText(Text, Capacity, @Supplier^.Location[0]);
  AppendText(Text, Capacity, ' (');
  AppendText(Text, Capacity, @Supplier^.Name[0]);
  AppendText(Text, Capacity, '): ');
  AppendText(Text, Capacity, DeviceStateName(Supplier^.State));
end;

procedure MarkWaiting(Index: LongInt);
var
  Reason: TWaitReason;
  Blocking: LongInt;
  Supplier: PDeviceNode;
  StatusCode: LongWord;
  Text: array[0..DeviceStatusTextLength - 1] of Char;
  Node: PDeviceNode;
begin
  Node := Plan^.Nodes[Index];
  Reason := WaitReasonInPlan(@Plan^.Items[0], Index, @Plan^.Suppliers[0], Blocking);
  if Reason = WaitNone then
    Exit;
  Supplier := nil;
  if Blocking >= 0 then
    Supplier := Plan^.SupplierNodes[Blocking];
  DescribeWait(Node, Reason, Supplier, StatusCode, @Text[0], SizeOf(Text));
  if (Node^.State = DeviceStateWaiting) and (Node^.StatusCode = StatusCode) and
     TextIsEqual(@Node^.StatusText[0], @Text[0]) then
    Exit;
  SetDeviceNodeState(Node, DeviceStateWaiting, StatusCode, @Text[0], DeviceEventWaitingBegan);
end;

procedure SayCandidateOutcomes(Node: PDeviceNode; Winner: LongInt);
var
  Index: LongInt;
begin
  for Index := 0 to Node^.CandidateCount - 1 do
  begin
    if Index = Winner then
      Node^.Candidates[Index].Outcome := DeviceCandidateWon
    else if Node^.Candidates[Index].Outcome = 0 then
    begin
      { A device tree rule for a later compatible string ranks lower too. }
      if (Node^.Candidates[Index].Rank < Node^.Candidates[Winner].Rank) or
         ((Node^.Candidates[Index].Rank = Node^.Candidates[Winner].Rank) and
          ((Node^.Candidates[Index].Conditions < Node^.Candidates[Winner].Conditions) or
           ((Node^.Candidates[Index].Conditions = Node^.Candidates[Winner].Conditions) and
            (Node^.Candidates[Index].MatchScore < Node^.Candidates[Winner].MatchScore)))) then
        Node^.Candidates[Index].Outcome := DeviceCandidateLowerRank
      else
        Node^.Candidates[Index].Outcome := DeviceCandidateNotTried;
    end;
  end;
end;

procedure DescribeDeclines(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt);
var
  Index: LongInt;
begin
  Text[0] := #0;
  AppendText(Text, Capacity, 'declined by ');
  for Index := 0 to Node^.CandidateCount - 1 do
    if Node^.Candidates[Index].Outcome = DeviceCandidateDeclined then
    begin
      AppendText(Text, Capacity, Drivers[Node^.Candidates[Index].DriverIndex]^.Name);
      if Node^.CandidateText[Index][0] <> #0 then
      begin
        AppendText(Text, Capacity, ': ');
        AppendText(Text, Capacity, @Node^.CandidateText[Index][0]);
      end;
      Break;
    end;
end;

{ The driver's StartDevice as the node's ledger owner (a node bound
  again after its driver's removal is no longer removed). }
type
  TStartCall = record
    Node: PDeviceNode;
    Driver: PDriverDescription;
    Status: TDeviceStartStatus;
  end;
  PStartCall = ^TStartCall;

procedure CallStartDevice(Argument: Pointer);
begin
  { driver.inject=...:hang-in=start: the start never returns (the last
    known good test: the machine stops while a module starts). }
  if HangWanted(PStartCall(Argument)^.Node, InjectionRoutineStart) then
    HangOnPurpose;
  PStartCall(Argument)^.Status := PStartCall(Argument)^.Driver^.StartDevice(PStartCall(Argument)^.Node);
end;

{ A failed start's status code: a fault unwound, or the driver's own
  failure. }
function StartFailureStatus(Node: PDeviceNode): LongWord;
begin
  if Node^.StartFaulted then
    Result := DeviceStatusDriverFault
  else
    Result := DeviceStatusStartFailedDriver;
end;

function RunDriverStart(Node: PDeviceNode; Driver: PDriverDescription): TDeviceStartStatus;
var
  PreviousOwner: LongWord;
  Call: TStartCall;
begin
  Inc(StartSequenceCounter);
  Node^.StartSequence := StartSequenceCounter;
  ClearLedgerOwnerRemoved(LongWord(Node^.Id));
  { A module's driver: its calls run with the module's protection key
    rights (when they are on). }
  SetOwnerRunsModuleCode(LongWord(Node^.Id), (QWord(Driver) >= ModuleAreaBase) and (QWord(Driver) < ModuleAreaEnd));
  if Assigned(BeforeStartHook) then
    BeforeStartHook(Node);
  { What the start takes is the node's (Io.ResourceLedger). }
  if Driver^.Checked then
    MarkLedgerNodeChecked(LongWord(Node^.Id));
  { Runtime power around the start (Linux's driver core and
    local_pci_probe; Io.RuntimePower). }
  PrepareRuntimePowerForStart(Node);
  PreviousOwner := EnterLedgerOwner(LongWord(Node^.Id));
  { A fault in the start is unwound here (Kernel.RecoveryPoints): the
    start failed, and the recovery ladder takes the node. }
  Call.Node := Node;
  Call.Driver := Driver;
  Call.Status := DeviceStartFailed;
  Node^.StartFaulted := False;
  if CallRecoverable(@CallStartDevice, @Call, LongWord(Node^.Id), 'start') then
    Result := Call.Status
  else
  begin
    SetNodeReason(Node, 'a fault in its driver''s start');
    Node^.StartFaulted := True;
    Result := DeviceStartFailed;
  end;
  LeaveLedgerOwner(PreviousOwner);
  FinishRuntimePowerStart(Node, Result = DeviceStartOk);
end;

{ Runs the chosen driver's start (the bind lock held, no tree lock). A
  node its driver declined goes back to found with the next candidate
  chosen, for the next round of the plan (that driver may need another
  service). }
procedure StartNode(Node: PDeviceNode);
var
  Chosen: LongInt;
  Driver: PDriverDescription;
  Status: TDeviceStartStatus;
  Text: array[0..DeviceStatusTextLength - 1] of Char;
begin
  Chosen := ChosenIndex(Node);
  if Chosen < 0 then
    Exit;
  Driver := Drivers[Node^.Candidates[Chosen].DriverIndex];
  if Node^.State = DeviceStateWaiting then
    PostDeviceEvent(Node, DeviceEventWaitingEnded, Driver^.Name, nil);
  LockDeviceTree;
  Node^.Driver := Driver;
  Node^.Match := Node^.Candidates[Chosen].Match;
  Node^.PendingReason[0] := #0;
  UnlockDeviceTree;
  SetDeviceNodeState(Node, DeviceStateStarting, DeviceStatusNone, nil, 0);
  Status := RunDriverStart(Node, Driver);
  case Status of
    DeviceStartOk:
      begin
        LockDeviceTree;
        SayCandidateOutcomes(Node, Chosen);
        Inc(Driver^.BoundCount);
        UnlockDeviceTree;
        SetDeviceNodeState(Node, DeviceStateStarted, DeviceStatusNone, nil, DeviceEventDriverBound);
        RunNodeHooks(Node, HookAfterStart);
      end;
    DeviceStartDeclined:
      begin
        LockDeviceTree;
        Node^.Candidates[Chosen].Outcome := DeviceCandidateDeclined;
        CopyText(@Node^.CandidateText[Chosen][0], @Node^.PendingReason[0], NodeCandidateTextLength);
        Node^.Driver := nil;
        Node^.Match := nil;
        Node^.DriverContext := nil;
        UnlockDeviceTree;
        if ChosenIndex(Node) >= 0 then
          SetDeviceNodeState(Node, DeviceStateFound, DeviceStatusNone, nil, DeviceEventDriverUnbound)
        else
        begin
          DescribeDeclines(Node, @Text[0], SizeOf(Text));
          SetDeviceNodeState(Node, DeviceStateNoDriver, DeviceStatusNoDriverDeclined, @Text[0],
            DeviceEventDriverUnbound);
        end;
      end;
  else
    begin
      LockDeviceTree;
      Node^.Candidates[Chosen].Outcome := DeviceCandidateFailed;
      CopyText(@Node^.CandidateText[Chosen][0], @Node^.PendingReason[0], NodeCandidateTextLength);
      UnlockDeviceTree;
      if Node^.PendingReason[0] = #0 then
        SetNodeReason(Node, 'the driver could not start it');
      SetDeviceNodeState(Node, DeviceStateFailed, StartFailureStatus(Node), @Node^.PendingReason[0],
        DeviceEventStartFailed);
    end;
  end;
end;

procedure BindDevicesLocked;
var
  Next: LongInt;
  Index: LongInt;
begin
  BindingStarted := True;
  if Plan = nil then
    Plan := PStartPlan(AllocateZeroedKernelMemory(SizeOf(TStartPlan)));
  if Plan = nil then
    Exit;
  repeat
    RunBeforeBindingHooks;
    BuildPlan;
    Next := PickNextStart(@Plan^.Items[0], Plan^.Count, @Plan^.Suppliers[0]);
    if Next < 0 then
      Break;
    StartNode(Plan^.Nodes[Next]);
  until False;
  for Index := 0 to Plan^.Count - 1 do
    MarkWaiting(Index);
end;

procedure BindDevices;
begin
  AcquireMutex(BindLock);
  BindDevicesLocked;
  ReleaseMutex(BindLock);
end;

function StartDeviceNodeNow(Node: PDeviceNode): Boolean;
var
  Blocking: LongInt;
begin
  Result := False;
  AcquireMutex(BindLock);
  if Plan = nil then
    Plan := PStartPlan(AllocateZeroedKernelMemory(SizeOf(TStartPlan)));
  if (Plan <> nil) and NodeMayBeStarted(Node) then
  begin
    Plan^.Count := 0;
    Plan^.SupplierCount := 0;
    LockDeviceTree;
    AddPlanItem(Node, True);
    UnlockDeviceTree;
    if WaitReasonOf(Plan^.Items[0], @Plan^.Suppliers[0], Blocking) = WaitNone then
      StartNode(Node);
    Result := Node^.State = DeviceStateStarted;
  end;
  ReleaseMutex(BindLock);
end;

procedure AcquireDeviceBinding;
begin
  AcquireMutex(BindLock);
end;

procedure ReleaseDeviceBinding;
begin
  ReleaseMutex(BindLock);
end;

function DeviceBindingIsHeldHere: Boolean;
begin
  Result := MutexIsOwnedByCurrentThread(BindLock);
end;

procedure StartBusChildNow(Node: PDeviceNode);
var
  Blocking: LongInt;
  FirstSupplier: LongInt;
  Tries: LongInt;
begin
  AcquireMutex(BindLock);
  if Plan = nil then
    Plan := PStartPlan(AllocateZeroedKernelMemory(SizeOf(TStartPlan)));
  { One start a candidate: a decline brings the next one. }
  Tries := 0;
  while (Plan <> nil) and NodeMayBeStarted(Node) and (Tries <= DeviceMaximumCandidates) do
  begin
    Plan^.Count := 0;
    Plan^.SupplierCount := 0;
    LockDeviceTree;
    AddPlanItem(Node, False);
    FirstSupplier := Plan^.Items[0].FirstSupplier;
    if (Node^.Parent <> nil) and (Node^.Parent^.State = DeviceStateStarting) and
       (Plan^.Items[0].SupplierCount > 0) then
      Plan^.Suppliers[FirstSupplier].State := SupplierStarted;
    UnlockDeviceTree;
    if WaitReasonOf(Plan^.Items[0], @Plan^.Suppliers[0], Blocking) <> WaitNone then
    begin
      MarkWaiting(0);
      Break;
    end;
    StartNode(Node);
    Inc(Tries);
  end;
  ReleaseMutex(BindLock);
end;

procedure BindClaimedDeviceNode(Node: PDeviceNode; Driver: PDriverDescription; Reason: PChar);
var
  Index: LongInt;
  Chosen: LongInt;
begin
  if (Node = nil) or (Driver = nil) then
    Exit;
  AcquireMutex(BindLock);
  if (Node^.State = DeviceStateStarted) or (Node^.State = DeviceStateRemoved) or (Node^.Driver <> nil) then
  begin
    ReleaseMutex(BindLock);
    Exit;
  end;
  LockDeviceTree;
  Chosen := -1;
  for Index := 0 to Node^.CandidateCount - 1 do
    if Drivers[Node^.Candidates[Index].DriverIndex] = Driver then
      Chosen := Index;
  Node^.Driver := Driver;
  Node^.Match := nil;
  if Chosen >= 0 then
  begin
    Node^.Match := Node^.Candidates[Chosen].Match;
    SayCandidateOutcomes(Node, Chosen);
  end;
  for Index := 0 to Node^.CandidateCount - 1 do
    if (Index <> Chosen) and (Node^.CandidateText[Index][0] = #0) then
      CopyText(@Node^.CandidateText[Index][0], Reason, NodeCandidateTextLength);
  Inc(Driver^.BoundCount);
  UnlockDeviceTree;
  SetDeviceNodeState(Node, DeviceStateStarted, DeviceStatusNone, nil, DeviceEventDriverBound);
  ReleaseMutex(BindLock);
end;

{ --- Matching again (Relay.Rematching) --------------------------------------- }

function IsCandidateOf(Node: PDeviceNode; DriverIndex: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Node^.CandidateCount - 1 do
    if Node^.Candidates[Index].DriverIndex = DriverIndex then
      Exit(True);
  Result := False;
end;

{ Candidate's rule ranks above Other's: probes and registration order
  are left out (they only order equals). }
function RuleOutranks(constref Candidate, Other: TMatchCandidate): Boolean;
begin
  Result := RuleIsBetter(Candidate, Other) > 0;
end;

function NewDriverOutranking(Node: PDeviceNode): PDriverDescription;
var
  Index: LongInt;
  Bound: LongInt;
  Match: PDeviceMatch;
  Rank: LongWord;
  Score: LongInt;
  Best: TMatchCandidate;
  Trial: TMatchCandidate;
begin
  Result := nil;
  AcquireMutex(BindLock);
  if (Node^.State <> DeviceStateStarted) or (Node^.Driver = nil) or (Node^.ChosenDriver <> nil) then
  begin
    ReleaseMutex(BindLock);
    Exit;
  end;
  Bound := -1;
  for Index := 0 to Node^.CandidateCount - 1 do
    if Drivers[Node^.Candidates[Index].DriverIndex] = Node^.Driver then
      Bound := Index;
  { Bound without a rule of its own (claimed along with another
    interface): left as it is. }
  if Bound >= 0 then
  begin
    Best := Node^.Candidates[Bound];
    for Index := 0 to DriverCount - 1 do
    begin
      if Drivers[Index]^.Disabled or Drivers[Index]^.Retiring or IsCandidateOf(Node, Index) then
        Continue;
      Match := MatchOf(Drivers[Index], Node, Rank, Score);
      if Match = nil then
        Continue;
      ZeroMemory(@Trial, SizeOf(Trial));
      Trial.DriverIndex := Index;
      Trial.Rank := Rank;
      Trial.MatchScore := Score;
      Trial.Conditions := MatchConditionCount(Match^);
      Trial.Match := Match;
      if RuleOutranks(Trial, Best) then
      begin
        Best := Trial;
        Result := Drivers[Index];
      end;
    end;
  end;
  ReleaseMutex(BindLock);
end;

function NewDriverOutrankingGeneric(Node: PDeviceNode): PDriverDescription;
var
  Index: LongInt;
  BoundByGeneric: Boolean;
begin
  Result := nil;
  AcquireMutex(BindLock);
  BoundByGeneric := False;
  if (Node^.State = DeviceStateStarted) and (Node^.Driver <> nil) then
    for Index := 0 to Node^.CandidateCount - 1 do
      if (Drivers[Node^.Candidates[Index].DriverIndex] = Node^.Driver) and
         (Node^.Candidates[Index].Rank = DeviceRankGenericFallback) then
        BoundByGeneric := True;
  ReleaseMutex(BindLock);
  if BoundByGeneric then
    Result := NewDriverOutranking(Node);
end;

function OfferNodeToNewDrivers(Node: PDeviceNode): Boolean;
var
  Index: LongInt;
  Kept: LongInt;
  Rank: LongWord;
  Score: LongInt;
  Declined: array[0..DeviceMaximumCandidates - 1] of LongInt;
  DeclinedCount: LongInt;
  DisabledMatches: Boolean;
  Reason: array[0..DeviceStatusTextLength - 1] of Char;
  Code: LongWord;
begin
  Result := False;
  AcquireMutex(BindLock);
  { A node disabled only because every driver it had was (driver.disable=)
    is as one without a driver to a driver new since. }
  if ((Node^.State <> DeviceStateNoDriver) and not ((Node^.State = DeviceStateDisabled) and
      (Node^.StatusCode = DeviceStatusDisabledDriver))) or (Node^.Driver <> nil) or (Node^.HeldStatus <> 0) then
  begin
    ReleaseMutex(BindLock);
    Exit;
  end;
  DisabledMatches := False;
  for Index := 0 to DriverCount - 1 do
    if not Drivers[Index]^.Retiring and not IsCandidateOf(Node, Index) and
       (MatchOf(Drivers[Index], Node, Rank, Score) <> nil) then
      if Drivers[Index]^.Disabled then
        DisabledMatches := True
      else
        Result := True;
  if Result or DisabledMatches then
  begin
    { The candidates found again, those that declined kept declined. }
    DeclinedCount := 0;
    for Index := 0 to Node^.CandidateCount - 1 do
      if Node^.Candidates[Index].Outcome = DeviceCandidateDeclined then
      begin
        Declined[DeclinedCount] := Node^.Candidates[Index].DriverIndex;
        Inc(DeclinedCount);
      end;
    FindCandidates(Node);
    for Index := 0 to Node^.CandidateCount - 1 do
      for Kept := 0 to DeclinedCount - 1 do
        if Node^.Candidates[Index].DriverIndex = Declined[Kept] then
          Node^.Candidates[Index].Outcome := DeviceCandidateDeclined;
  end;
  if not Result and DisabledMatches then
  begin
    { Only a disabled driver is left (the others declined, or there
      were none): that is why it has none, the status says so
      (driver.disable=, safe mode, last known good). }
    if (Node^.CandidateCount > 0) and (ChosenIndex(Node) < 0) then
    begin
      Code := SayDisabled(Node, @Reason[0], SizeOf(Reason));
      SetDeviceNodeState(Node, DeviceStateDisabled, Code, @Reason[0], 0);
    end;
  end;
  if Result then
  begin
    if ChosenIndex(Node) >= 0 then
      SetDeviceNodeState(Node, DeviceStateFound, DeviceStatusNone, nil, 0)
    else
      Result := False;
  end;
  ReleaseMutex(BindLock);
end;

procedure ForgetAdministratorEnable(Name: PChar);
var
  Index: LongInt;
begin
  for Index := 0 to AdministratorEnabledCount - 1 do
    if TextIsEqual(@AdministratorEnabled[Index][0], Name) then
    begin
      AdministratorEnabled[Index] := AdministratorEnabled[AdministratorEnabledCount - 1];
      Dec(AdministratorEnabledCount);
      Exit;
    end;
end;

procedure ForgetBootDisable(Name: PChar);
var
  Index: LongInt;
begin
  Index := 0;
  while Index < BootDisableCount do
    if TextIsEqual(@BootDisables[Index].Name[0], Name) then
    begin
      BootDisables[Index] := BootDisables[BootDisableCount - 1];
      Dec(BootDisableCount);
    end
    else
      Inc(Index);
end;

{ Node (without a driver, or left disabled) looked at again for Driver
  (enabled now): its candidates found again, those that declined kept
  declined, and Found if one may be tried. The bind lock held. }
procedure OfferNodeToEnabledDriver(Node: PDeviceNode; DriverIndex: LongInt);
var
  Index: LongInt;
  Kept: LongInt;
  Rank: LongWord;
  Score: LongInt;
  Declined: array[0..DeviceMaximumCandidates - 1] of LongInt;
  DeclinedCount: LongInt;
begin
  if ((Node^.State <> DeviceStateNoDriver) and (Node^.State <> DeviceStateDisabled)) or (Node^.Driver <> nil) or
     (Node^.HeldStatus <> 0) or (MatchOf(Drivers[DriverIndex], Node, Rank, Score) = nil) then
    Exit;
  DeclinedCount := 0;
  for Index := 0 to Node^.CandidateCount - 1 do
    if Node^.Candidates[Index].Outcome = DeviceCandidateDeclined then
    begin
      Declined[DeclinedCount] := Node^.Candidates[Index].DriverIndex;
      Inc(DeclinedCount);
    end;
  FindCandidates(Node);
  for Index := 0 to Node^.CandidateCount - 1 do
    for Kept := 0 to DeclinedCount - 1 do
      if Node^.Candidates[Index].DriverIndex = Declined[Kept] then
        Node^.Candidates[Index].Outcome := DeviceCandidateDeclined;
  if ChosenIndex(Node) >= 0 then
    SetDeviceNodeState(Node, DeviceStateFound, DeviceStatusNone, nil, 0);
end;

procedure RefreshDriverChecking(Name: PChar);
var
  Index: LongInt;
begin
  AcquireMutex(BindLock);
  for Index := 0 to DriverCount - 1 do
    if (Drivers[Index] <> @VacantDriver) and (TextIsEqual(Name, 'all') or TextIsEqual(Drivers[Index]^.Name, Name)) then
      Drivers[Index]^.Checked := DriverIsChecked(Drivers[Index]^.Name);
  ReleaseMutex(BindLock);
end;

function SetDriverDisabledByAdministrator(Name: PChar; Disabled: Boolean): Boolean;
var
  Index: LongInt;
  Position: LongInt;
  Count: LongInt;
  Ids: PQWord;
  Node: PDeviceNode;
begin
  Result := False;
  if (Name = nil) or (Name^ = #0) then
    Exit;
  AcquireMutex(BindLock);
  ForgetAdministratorEnable(Name);
  ForgetBootDisable(Name);
  if Disabled then
  begin
    if NameIsDisabled(Name) then
      Result := True
    else if BootDisableCount < MaximumBootDisables then
    begin
      CopyText(@BootDisables[BootDisableCount].Name[0], Name, BootDisableNameLength);
      BootDisables[BootDisableCount].Reason := DriverDisabledByAdministrator;
      Inc(BootDisableCount);
      Result := True;
    end;
  end
  else if AdministratorEnabledCount < MaximumBootDisables then
  begin
    CopyText(@AdministratorEnabled[AdministratorEnabledCount][0], Name, BootDisableNameLength);
    Inc(AdministratorEnabledCount);
    Result := True;
  end;
  for Index := 0 to DriverCount - 1 do
    if (Drivers[Index] <> @VacantDriver) and TextIsEqual(Drivers[Index]^.Name, Name) then
    begin
      { A disabled module's stand-in (Modules.Requests: no routines, only
        its rules) is never enabled: it retires, so the module's own
        drivers may register under the name. }
      if not Assigned(Drivers[Index]^.StartDevice) then
        Drivers[Index]^.Retiring := not Disabled
      else
        Drivers[Index]^.Disabled := DriverDisableReason(Name) <> DriverNotDisabled;
    end;
  ReleaseMutex(BindLock);
  if Disabled or not Result then
    Exit;
  Ids := AllocateKernelMemory(SizeOf(QWord) * MaximumDeviceNodes);
  if Ids = nil then
    Exit;
  LockDeviceTree;
  Count := DeviceNodeCount;
  if Count > MaximumDeviceNodes then
    Count := MaximumDeviceNodes;
  for Position := 0 to Count - 1 do
    Ids[Position] := QWord(DeviceNodeAt(Position)^.Id);
  UnlockDeviceTree;
  AcquireMutex(BindLock);
  for Index := 0 to DriverCount - 1 do
    if (Drivers[Index] <> @VacantDriver) and not Drivers[Index]^.Retiring and
       Assigned(Drivers[Index]^.StartDevice) and TextIsEqual(Drivers[Index]^.Name, Name) then
      for Position := 0 to Count - 1 do
      begin
        Node := FindDeviceNode(Ids[Position]);
        if Node <> nil then
          OfferNodeToEnabledDriver(Node, Index);
      end;
  ReleaseMutex(BindLock);
  FreeKernelMemory(Ids);
  BindDevices;
end;

{ --- Stop and start (Io.DeviceStopping) ------------------------------------- }

procedure SetBeforeStartHook(Hook: TNodeRoutine);
begin
  BeforeStartHook := Hook;
end;

procedure ForgetNodeDriver(Node: PDeviceNode; State, StatusCode: LongWord; Reason: PChar);
var
  Driver: PDriverDescription;
begin
  AcquireMutex(BindLock);
  LockDeviceTree;
  Driver := Node^.Driver;
  if (Driver <> nil) and (Driver^.BoundCount > 0) then
    Dec(Driver^.BoundCount);
  Node^.Driver := nil;
  Node^.Match := nil;
  Node^.DriverContext := nil;
  Node^.PendingReason[0] := #0;
  UnlockDeviceTree;
  { A node its bus removed meanwhile (a USB device unplugged while its
    driver stopped) stays removed. }
  if Node^.State <> DeviceStateRemoved then
    SetDeviceNodeState(Node, State, StatusCode, Reason, DeviceEventDriverUnbound);
  ReleaseMutex(BindLock);
end;

function PrepareNodeForBinding(Node: PDeviceNode): Boolean;
var
  Index: LongInt;
  Found: Boolean;
  Reason: array[0..DeviceStatusTextLength - 1] of Char;
  Code: LongWord;
begin
  AcquireMutex(BindLock);
  if Node^.State = DeviceStateRemoved then
  begin
    { Its bus removed it meanwhile: nothing to bind. }
    ReleaseMutex(BindLock);
    Exit(False);
  end;
  FindCandidates(Node);
  Found := Node^.ChosenDriver = nil;
  for Index := 0 to Node^.CandidateCount - 1 do
    if Drivers[Node^.Candidates[Index].DriverIndex] = Node^.ChosenDriver then
      Found := True;
  Result := Found;
  if not Found then
    { Not a driver of this device: the node stays as it is. }
  else if Node^.CandidateCount = 0 then
    SayNoMatch(Node)
  else if ChosenIndex(Node) < 0 then
  begin
    Code := SayDisabled(Node, @Reason[0], SizeOf(Reason));
    SetDeviceNodeState(Node, DeviceStateDisabled, Code, @Reason[0], 0);
  end
  else
    SetDeviceNodeState(Node, DeviceStateFound, DeviceStatusNone, nil, 0);
  ReleaseMutex(BindLock);
end;

function RestartStoppedNode(Node: PDeviceNode): Boolean;
var
  Driver: PDriverDescription;
  Status: TDeviceStartStatus;
begin
  AcquireMutex(BindLock);
  Driver := Node^.Driver;
  Result := False;
  if (Driver <> nil) and (Node^.State = DeviceStateStopped) then
  begin
    SetDeviceNodeState(Node, DeviceStateStarting, DeviceStatusNone, nil, 0);
    Status := RunDriverStart(Node, Driver);
    Result := Status = DeviceStartOk;
    if Result then
    begin
      SetDeviceNodeState(Node, DeviceStateStarted, DeviceStatusNone, nil, DeviceEventDriverBound);
      RunNodeHooks(Node, HookAfterStart);
    end
    else
    begin
      if Node^.PendingReason[0] = #0 then
        SetNodeReason(Node, 'the driver could not start it again');
      SetDeviceNodeState(Node, DeviceStateFailed, StartFailureStatus(Node), @Node^.PendingReason[0],
        DeviceEventStartFailed);
    end;
  end;
  ReleaseMutex(BindLock);
end;

{ --- The list in the log ----------------------------------------------------- }

type
  TListedNode = record
    Location: array[0..DeviceLocationLength - 1] of Char;
    Name: array[0..DeviceNameTextLength - 1] of Char;
    VendorId: Word;
    DeviceId: Word;
    { An ACPI or I2C node's first identifier ("acpi:PNP0C0A"), else empty. }
    Identifier: array[0..DeviceIdentifierLength - 1] of Char;
    { A device tree node (its name holds its compatible string). }
    IsTreeNode: Boolean;
    State: LongWord;
    Driver: PChar;
    StatusText: array[0..DeviceStatusTextLength - 1] of Char;
    StatusCode: LongWord;
  end;

procedure WriteListedNode(constref Listed: TListedNode);
begin
  DebugBeginMessage;
  DebugWriteTag('devices');
  DebugWrite(@Listed.Location[0]);
  DebugWrite(' ');
  if Listed.Identifier[0] <> #0 then
  begin
    DebugWrite(@Listed.Identifier[0]);
    DebugWrite(' ');
  end
  else if not Listed.IsTreeNode then
  begin
    DebugWriteHex(Listed.VendorId, 4);
    DebugWrite(':');
    DebugWriteHex(Listed.DeviceId, 4);
    DebugWrite(' ');
  end;
  DebugWrite(@Listed.Name[0]);
  DebugWrite(': ');
  DebugWrite(DeviceStateName(Listed.State));
  if Listed.Driver <> nil then
  begin
    DebugWrite(', ');
    DebugWrite(Listed.Driver);
  end;
  if Listed.StatusCode <> DeviceStatusNone then
  begin
    DebugWrite(' (');
    DebugWrite(DeviceStatusCodeText(Listed.StatusCode));
    if Listed.StatusText[0] <> #0 then
    begin
      DebugWrite(': ');
      DebugWrite(@Listed.StatusText[0]);
    end;
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure FillListedNode(Node: PDeviceNode; out Listed: TListedNode);
begin
  CopyMemory(@Listed.Location[0], @Node^.Location[0], SizeOf(Listed.Location));
  CopyMemory(@Listed.Name[0], @Node^.Name[0], SizeOf(Listed.Name));
  CopyMemory(@Listed.StatusText[0], @Node^.StatusText[0], SizeOf(Listed.StatusText));
  Listed.VendorId := Node^.Pci.VendorId;
  Listed.DeviceId := Node^.Pci.DeviceId;
  Listed.IsTreeNode := Node^.Bus = DeviceBusDeviceTree;
  if Node^.Bus = DeviceBusUsb then
  begin
    Listed.VendorId := Node^.Usb.VendorId;
    Listed.DeviceId := Node^.Usb.ProductId;
  end;
  Listed.Identifier[0] := #0;
  if ((Node^.Bus = DeviceBusAcpi) or (Node^.Bus = DeviceBusI2c)) and (Node^.IdentifierCount > 0) then
    CopyMemory(@Listed.Identifier[0], @Node^.Identifiers[0][0], SizeOf(Listed.Identifier));
  Listed.State := Node^.State;
  Listed.StatusCode := Node^.StatusCode;
  Listed.Driver := nil;
  if Node^.Driver <> nil then
    Listed.Driver := Node^.Driver^.Name;
end;

procedure WriteDeviceNodeLine(Node: PDeviceNode);
var
  Listed: TListedNode;
begin
  LockDeviceTree;
  FillListedNode(Node, Listed);
  UnlockDeviceTree;
  WriteListedNode(Listed);
end;

procedure WriteDeviceList(Bus: LongWord);
var
  Index: LongInt;
  Node: PDeviceNode;
  Listed: TListedNode;
  Counts: array[DeviceStateFound..DeviceStateUnbound] of LongInt;
  State: LongWord;
  Total: LongInt;
begin
  FillMemory(@Counts, SizeOf(Counts), 0);
  Total := 0;
  Index := 0;
  repeat
    LockDeviceTree;
    Node := DeviceNodeAt(Index);
    if (Node <> nil) and (Node^.Bus = Bus) then
      FillListedNode(Node, Listed);
    UnlockDeviceTree;
    if Node = nil then
      Break;
    Inc(Index);
    if Node^.Bus <> Bus then
      Continue;
    WriteListedNode(Listed);
    if (Listed.State >= DeviceStateFound) and (Listed.State <= DeviceStateUnbound) then
      Inc(Counts[Listed.State]);
    Inc(Total);
  until False;
  { No device tree (a PC): nothing to say. }
  if (Total = 0) and (Bus = DeviceBusDeviceTree) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('devices');
  DebugWriteDecimal(Total);
  DebugWrite(' nodes:');
  for State := DeviceStateFound to DeviceStateUnbound do
    if Counts[State] > 0 then
    begin
      DebugWrite(' ');
      DebugWriteDecimal(Counts[State]);
      DebugWrite(' ');
      DebugWrite(DeviceStateName(State));
    end;
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
