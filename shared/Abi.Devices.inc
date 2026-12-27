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
  The device manager's device, /dev/devices (Io.DevicesDevice;
  docs/architecture/driver-framework-device-manager.md, "Kernel: the
  devices device"). Included at the end of Abi.SystemCalls.inc.

  Every device the kernel knows is a node of one tree (the root, then
  the buses' nodes: PCI root buses and their functions so far). A node
  is named by a 64-bit identifier that is never used again in the same
  boot, so a stale identifier is ErrorNotFound, never another device.
  Every answer carries the tree's generation: a number that goes up at
  every change (a node added or removed, a state changed, a driver
  bound). A client paging through a list that sees the generation move
  starts again, or applies the events in between.

  Queries (CallControlHandleWithData, ControlDataIn or ControlDataOut,
  the record named; anyone may ask):

  - ControlDevicesGetSnapshotInfo: TAbiDevicesSnapshotInfo.
  - ControlDevicesListNodes: TAbiDevicesNodeList, a page of node
    summaries in identifier order (parents come before their children).
    In: Parent (0: every node; otherwise its children only) and
    AfterNode (0 for the first page, then the last Id of the page
    before). Out: Count, More (1 when there are more), Generation.
  - ControlDevicesDescribeNode: one part of one node. Every part's
    record starts with NodeId, Part (DevicePart*) and Generation, and
    the record's size must be that part's: TAbiDeviceIdentity,
    TAbiDeviceIdentifiers, TAbiDeviceProperties, TAbiDeviceBinding,
    TAbiDeviceResources, TAbiDeviceDependencies, TAbiDeviceHistory,
    TAbiDeviceLedger, TAbiDeviceAssembly.
    Physical addresses in the resources are root's only: others get
    sizes and kinds, with DeviceResourceAddressHidden set.
  - ControlDevicesListDrivers: TAbiDevicesDriverList, a page of the
    drivers the kernel has (AfterIndex: 0, then the Next of the page
    before).
  - ControlDevicesDescribeDriver: TAbiDeviceDriverMatches, what a
    driver (by Name) would bind: its match rules with their ranks.
  - ControlDevicesReadEvents: TAbiDevicesEventPage, the timeline of
    this boot from the kernel's ring of recent events, after
    AfterSequence (0 for the oldest kept); Lost counts events that
    fell out of the ring before the first one given.

  - ControlDevicesListClassDevices: TAbiClassDeviceList, a page of the
    class devices drivers registered (power supplies, thermal zones,
    lights, sensors, radio switches, Type-C connectors, SCSI devices,
    card hosts, entropy sources), by class and node.
  - ControlDevicesDescribeClassDevice: TAbiClassDeviceAttributes, one
    class device's attributes, in its class's (Linux's) names and units.
  - ControlDevicesSetClassAttribute: TAbiClassAttributeWrite, sets one
    writable attribute (a light's brightness or trigger, a radio's soft
    block, a battery's charge threshold); the class keeps what was set
    and gives it again to a restarted driver.

  Events of this open: every open of /dev/devices has a queue of its
  own, filled from the moment it was opened. read() gives whole
  TAbiDeviceEvent records and never waits (ErrorWouldBlock when none
  waits); the handle is ready (CallWaitForHandles) while events wait.
  ControlDevicesSetEventFilter (TAbiDevicesEventFilter) chooses kinds
  and a subtree. A reader that falls behind loses nothing silently:
  when its queue is full it gets one DeviceEventEventsLost record and
  should read the snapshot again.

  Actions (root only, ErrorNotPermitted otherwise):

  - ControlDevicesRescan (CallControlHandle, the argument a bus node or
    0 for all): looks behind every hot plug capable PCI Express port
    again; returns how many functions arrived. What arrives gets nodes
    and drivers as at boot.
  - ControlDevicesAction (TAbiDeviceAction, in and out): unbind, bind,
    rebind, restart or cycle one node's driver (DeviceAction*). The
    answer is the impact first (what stops with it, through the tree
    and the dependency links; the class devices that go and who uses
    them; a severity), computed whether or not the action runs:
    DeviceActionDryRun only computes it. A refused action (the system
    volume's disk, a driver that cannot stop yet) answers Done 0 with
    the reason; DeviceActionForce overrides the system volume's
    protection, never a driver that cannot stop. Anyone may ask for a
    dry run; acting is root's (ErrorNotPermitted).

  Status codes: every state that is not working carries one, a class
  and a reason (DEVICE-WAITING/SUPPLIER-NO-DRIVER). The records give
  its words in StatusCodeText as well as the number, and the reason in
  a sentence in StatusText; the words are what bug reports quote.
}

const
  { 2: locations of 64 characters (device tree paths); interrupt
    resources; the DMA, IOMMU and mailbox links; relaxed links.
    3: the resource ledger (DevicePartLedger), drivers in checking
    mode, the ledger's events.
    4: stop and start (migration phase 3): the stopping, stopped and
    unbound states, ControlDevicesAction with its impact, drivers that
    can stop, the driver events.
    5: composite nodes and function sub-nodes (migration phase 3a): the
    composite bus, the sub-node and composite flags, the parts' wait
    (DEVICE-WAITING/COMPOSITE-PARTS), DevicePartAssembly, and the part
    and property events.
    6: class devices (migration phase 3b): ControlDevicesListClassDevices,
    ControlDevicesDescribeClassDevice and ControlDevicesSetClassAttribute,
    the DeviceClass* kinds, the class device events, and the event's
    ClassDeviceId.
    7: recovery (migration phase 9): the DEVICE-FAILED/DRIVER-FAULT,
    DEVICE-DISABLED/RECOVERY-LIMIT, DEVICE-DISABLED/DRIVER-HUNG and
    DEVICE-STOPPED/RECOVERING status codes, DeviceActionReset with
    TAbiDeviceAction.ResetKind, and the health reporters' controls.
    8: module unload and swap (migration phase 7):
    ControlDevicesModuleAction and ControlDevicesListModules with
    TAbiModuleAction, TAbiModuleSummary and TAbiModuleList, and the
    DEVICE-NO-DRIVER/MODULE-UNLOADED and DEVICE-STOPPED/SWAPPING status
    codes.
    9: control (migration phase 8): the DEVICE-DISABLED/SAFE-MODE and
    DEVICE-DISABLED/LAST-KNOWN-GOOD status codes, DevicePartPower and
    DevicePartCounters with TAbiDevicePower and TAbiDeviceCounters, and
    DeviceActionPowerPolicy.
    10: the Device Manager's actions (migration phase 8, M3 to M6):
    DeviceActionEject with the DEVICE-STOPPED/EJECTED status code, and
    tracing (DeviceActionTrace, DevicePartTrace with TAbiDeviceTrace and
    TAbiDeviceTraceEntry). }
  DevicesAbiVersion = 10;

  DeviceNameTextLength = 64;
  DeviceLocationLength = 64;
  DeviceDriverNameLength = 32;
  DeviceIdentifierLength = 48;
  DeviceStatusCodeTextLength = 48;
  DeviceStatusTextLength = 96;
  DevicePropertyNameLength = 32;
  DevicePropertyTextLength = 64;
  DeviceEventTextLength = 64;
  DeviceRuleLength = 48;

  DevicesNodePageSize = 64;
  DevicesDriverPageSize = 32;
  DevicesEventPageSize = 32;
  DeviceMaximumIdentifiers = 8;
  DeviceMaximumProperties = 32;
  DeviceMaximumCandidates = 8;
  DeviceMaximumResources = 16;
  DeviceMaximumLinks = 16;
  DeviceMaximumHistory = 8;
  DeviceDriverMaximumMatches = 32;

  { Requests with records (CallControlHandleWithData). }
  ControlDevicesGetSnapshotInfo = 800;
  ControlDevicesListNodes = 801;
  ControlDevicesDescribeNode = 802;
  ControlDevicesListDrivers = 803;
  ControlDevicesDescribeDriver = 804;
  ControlDevicesReadEvents = 805;
  ControlDevicesSetEventFilter = 806;
  { Without a record (CallControlHandle); root only. }
  ControlDevicesRescan = 807;
  { With a record, in and out (TAbiDeviceAction). }
  ControlDevicesAction = 808;
  { Class devices (TAbiClassDeviceList, TAbiClassDeviceAttributes,
    TAbiClassAttributeWrite). Anyone may list and describe; writing is
    root's, except the attributes a class lets anyone set
    (ClassAttributeAnyoneWrites). }
  ControlDevicesListClassDevices = 809;
  ControlDevicesDescribeClassDevice = 810;
  ControlDevicesSetClassAttribute = 811;
  { Health reporters (driver-framework-recovery.md, "Health
    reporters"): TAbiHealthReporterList and TAbiHealthAction. Anyone
    may list them and run a diagnose; a dump, a recovery and clearing
    a dump are root's (ErrorNotPermitted). }
  ControlDevicesListHealthReporters = 812;
  ControlDevicesHealthAction = 813;
  { Driver modules (driver-framework-recovery.md, "As built (phase 7)"). }
  { Unloads, reloads, rolls back or cycles a driver module
    (TAbiModuleAction; root, but for a dry run). }
  ControlDevicesModuleAction = 814;
  { The loaded module copies (TAbiModuleList). }
  ControlDevicesListModules = 815;

  { The classes (TAbiClassDeviceSummary.ClassKind;
    docs/architecture/device-classes.md). }
  DeviceClassPowerSupply = 1;
  DeviceClassThermalZone = 2;
  DeviceClassCoolingDevice = 3;
  DeviceClassHardwareMonitor = 4;
  DeviceClassLight = 5;
  DeviceClassSensor = 6;
  DeviceClassRadioSwitch = 7;
  DeviceClassTypecPort = 8;
  DeviceClassTypecPartner = 9;
  DeviceClassTypecCable = 10;
  DeviceClassTypecAltMode = 11;
  DeviceClassScsiDevice = 12;
  DeviceClassCardHost = 13;
  DeviceClassMemoryCard = 14;
  DeviceClassEntropySource = 15;
  DeviceClassCount = 16;

  { TAbiClassDeviceSummary.Flags. }
  { Its driver is stopped for a restart or rebind: the class keeps it
    (and serves its last attributes) until a driver claims it back. }
  ClassDeviceHeld = $1;
  { Its driver was unbound: it goes when the node settles. }
  ClassDeviceFailing = $2;

  { TAbiClassAttribute.Kind. }
  ClassAttributeKindInteger = 1;
  ClassAttributeKindText = 2;
  { TAbiClassAttribute.Flags. }
  ClassAttributeWritable = $1;
  { ... by anyone, not only root (a light's brightness, a radio's soft
    block). }
  ClassAttributeAnyoneWrites = $2;

  ClassDeviceNameLength = 32;
  ClassAttributeNameLength = 32;
  ClassAttributeTextLength = 64;
  ClassDevicePageSize = 32;
  ClassAttributePageSize = 48;

  { The bus that found a node. }
  DeviceBusRoot = 0;
  DeviceBusPci = 1;
  DeviceBusUsb = 2;
  DeviceBusAcpi = 3;
  DeviceBusI2c = 4;
  DeviceBusDeviceTree = 5;
  { A function sub-node a parent driver made (Linux's auxiliary bus and
    multi-function device cells): an HD Audio codec below its
    controller, an embedded controller's fans below the controller. }
  DeviceBusSubFunction = 6;
  { A composite node: one device made of several parts on other nodes
    (Linux's component framework): HDMI audio from a GPU's display and
    an HD Audio codec. }
  DeviceBusComposite = 7;

  { States. }
  { Found; not looked at by the device manager yet. }
  DeviceStateFound = 1;
  { Can't start yet: StatusCode and StatusText say what it waits for. }
  DeviceStateWaiting = 2;
  DeviceStateStarting = 3;
  { A driver is bound and the device works. }
  DeviceStateStarted = 4;
  { The driver's start failed. }
  DeviceStateFailed = 5;
  { Its driver is disabled (driver.disable=, by the user). }
  DeviceStateDisabled = 6;
  { Nothing matched, or every driver that matched declined it. }
  DeviceStateNoDriver = 7;
  DeviceStateRemoving = 8;
  { The hardware is gone (remembered until replaced). }
  DeviceStateRemoved = 9;
  { Its driver is being stopped (requests held or failed, the driver
    quiescing the device). }
  DeviceStateStopping = 10;
  { Its driver stopped it: the device is quiet and fenced; it starts
    again with the same or another driver. }
  DeviceStateStopped = 11;
  { No driver, by an administrator's unbind (devices unbind): left
    alone until devices bind. }
  DeviceStateUnbound = 12;

  { Status codes (StatusCodeText in parentheses). }
  DeviceStatusNone = 0;
  { DEVICE-WAITING/KERNEL-SERVICE: the part of the kernel its driver
    needs is not running yet (the I/O system, the displays). }
  DeviceStatusWaitingKernelService = $0201;
  { DEVICE-WAITING/SUPPLIER-NOT-STARTED: a supplier has not started yet. }
  DeviceStatusWaitingSupplier = $0202;
  { DEVICE-WAITING/SUPPLIER-NO-DRIVER }
  DeviceStatusWaitingSupplierNoDriver = $0203;
  { DEVICE-WAITING/SUPPLIER-FAILED }
  DeviceStatusWaitingSupplierFailed = $0204;
  { DEVICE-WAITING/SUPPLIER-DISABLED }
  DeviceStatusWaitingSupplierDisabled = $0205;
  { DEVICE-WAITING/SUPPLIER-REMOVED }
  DeviceStatusWaitingSupplierRemoved = $0206;
  { DEVICE-WAITING/BUS-DEVICE: its bus took its device away to set it up
    again (a USB controller or hub stopped and started): the node is
    kept for the device found again in its place, and removed if none
    is. }
  DeviceStatusWaitingBusDevice = $0207;
  { DEVICE-WAITING/COMPOSITE-PARTS: a composite node whose required
    parts are not all there yet (StatusText names the first missing;
    DevicePartAssembly lists them all). }
  DeviceStatusWaitingParts = $0208;
  { DEVICE-START-FAILED/DRIVER-ERROR: the driver said why in StatusText. }
  DeviceStatusStartFailedDriver = $0501;
  { DEVICE-START-FAILED/NO-RESOURCES: the bus could not give it what it
    needs (a hot plugged function left without memory). }
  DeviceStatusStartFailedResources = $0502;
  { DEVICE-DISABLED/DRIVER-DISABLED: driver.disable= names its driver. }
  DeviceStatusDisabledDriver = $0601;
  { DEVICE-NO-DRIVER/NO-MATCH }
  DeviceStatusNoDriverMatch = $0701;
  { DEVICE-NO-DRIVER/ALL-DECLINED: drivers matched and each declined. }
  DeviceStatusNoDriverDeclined = $0702;
  { DEVICE-NO-DRIVER/KERNEL-HANDLED: the kernel drives the hardware
    itself and no driver binds the node, as on Linux (the 8259s, the
    8254: Io.KernelHandledDevices); StatusText says how. }
  DeviceStatusNoDriverKernel = $0703;
  { DEVICE-NO-DRIVER/MODULE-UNLOADED: its driver's module was unloaded
    (it binds again when a module with a driver for it is loaded). }
  DeviceStatusNoDriverModuleUnloaded = $0704;
  { DEVICE-REMOVED/GONE }
  DeviceStatusRemoved = $0901;
  { DEVICE-FAILED/STOP-TIMED-OUT: its driver's stop or remove did not
    return within the deadline; the node keeps what it holds (never
    reclaimed) and its recovery is phase 9's. }
  DeviceStatusStopTimedOut = $0503;
  { DEVICE-FAILED/STOP-FAILED: its driver said it could not quiesce
    the device. }
  DeviceStatusStopFailed = $0504;
  { DEVICE-STOPPED/RESTARTING: stopped for a restart or a rebind. }
  DeviceStatusStoppedForRestart = $0B01;
  { DEVICE-UNBOUND/BY-ADMINISTRATOR }
  DeviceStatusUnboundByAdministrator = $0C01;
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
  { DEVICE-DISABLED/SAFE-MODE: safe mode (the kernel option safemode)
    loads only the boot set and the modules marked safe (input and
    what it needs); this device's driver is in none of them. }
  DeviceStatusDisabledSafeMode = $0604;
  { DEVICE-DISABLED/LAST-KNOWN-GOOD: its driver's module was being
    started when the machine last stopped (a crash, a hang, the power
    lost), and driver.last-known-good=on leaves it out for this boot. }
  DeviceStatusDisabledLastKnownGood = $0605;

  { DEVICE-STOPPED/RECOVERING: stopped by its recovery, to start again
    after its device's reset. }
  DeviceStatusRecovering = $0B02;
  { DEVICE-STOPPED/SWAPPING: stopped for its driver's module to be
    replaced by another copy (its requests are held). }
  DeviceStatusStoppedForSwap = $0B03;
  { DEVICE-STOPPED/EJECTED: safely removed (devices eject, Device
    Manager's Eject): its disks flushed, its driver stopped, its slot
    powered off where it has power control; it can be unplugged, and
    is not bound again until it is plugged in again (or enabled). }
  DeviceStatusEjected = $0B04;

  { TAbiDeviceNodeSummary.Flags. }
  { Has children of its own (a bridge, a root bus). }
  DeviceNodeFlagBus = $0001;
  { Arrived after boot (behind a hot plugged link). }
  DeviceNodeFlagHotPlugged = $0002;
  { Has a firmware companion (an ACPI device node). }
  DeviceNodeFlagCompanion = $0004;
  { A function sub-node (DeviceBusSubFunction): its parent's driver made
    it. }
  DeviceNodeFlagSubFunction = $0008;
  { A composite node (DeviceBusComposite). }
  DeviceNodeFlagComposite = $0010;
  { Has function sub-nodes below it. }
  DeviceNodeFlagHasSubFunctions = $0020;
  { Is a part of a composite node. }
  DeviceNodeFlagCompositePart = $0040;

  { Parts of ControlDevicesDescribeNode. }
  DevicePartIdentity = 1;
  DevicePartIdentifiers = 2;
  DevicePartProperties = 3;
  DevicePartBinding = 4;
  DevicePartResources = 5;
  DevicePartDependencies = 6;
  DevicePartHistory = 7;
  { What the node's driver holds (TAbiDeviceLedger). }
  DevicePartLedger = 8;
  { A composite's parts, or a sub-node's function (TAbiDeviceAssembly). }
  DevicePartAssembly = 9;
  { Runtime power, wake and the standby constraint (TAbiDevicePower). }
  DevicePartPower = 10;
  { What the framework counts for it (TAbiDeviceCounters). }
  DevicePartCounters = 11;
  { DevicePartTrace: the ring's entries after TAbiDeviceTrace.After. }
  DevicePartTrace = 12;
  DeviceTraceRings = 8;
  DeviceTraceRingLength = 256;
  DeviceTraceEntriesPerPart = 64;

  { TAbiDeviceTraceEntry.Kind. }
  DeviceTraceRequestStarted = 1;
  DeviceTraceRequestFinished = 2;
  DeviceTraceTransferStarted = 3;
  DeviceTraceTransferFinished = 4;
  DeviceTraceEvent = 5;


  { TAbiDeviceAssembly.Kind. }
  DeviceAssemblyNone = 0;
  DeviceAssemblyComposite = 1;
  DeviceAssemblySubFunction = 2;
  { TAbiDeviceAssemblyPart.Flags. }
  { The composite cannot start without it. }
  DeviceAssemblyPartRequired = $1;
  { A node plays it. }
  DeviceAssemblyPartPresent = $2;
  { ... and that node's driver is started. }
  DeviceAssemblyPartStarted = $4;
  DeviceMaximumParts = 8;
  DeviceRoleLength = 32;

  { TAbiDeviceBinding.DriverMode. }
  DeviceDriverModeKernel = 0;
  { The relay drives it for a driver host (a user-mode driver). }
  DeviceDriverModeUser = 1;

  { The resource ledger's kinds (TAbiDeviceLedgerEntry.Kind, the index
    of TAbiDeviceLedger.Kinds). }
  DeviceLedgerHeap = 1;
  DeviceLedgerDmaBuffer = 2;
  DeviceLedgerDmaMapping = 3;
  DeviceLedgerDeviceMemory = 4;
  DeviceLedgerIoPorts = 5;
  DeviceLedgerFirmware = 6;
  DeviceLedgerInterrupt = 7;
  DeviceLedgerTimer = 8;
  DeviceLedgerThread = 9;
  DeviceLedgerDeferredCall = 10;
  DeviceLedgerDeviceFile = 11;
  DeviceLedgerNetworkAdapter = 12;
  DeviceLedgerBlockDevice = 13;
  DeviceLedgerAudio = 14;
  DeviceLedgerInput = 15;
  DeviceLedgerDisplay = 16;
  { Any other class registration (game pads, cameras, backlights...). }
  DeviceLedgerClass = 17;
  DeviceLedgerEvent = 18;
  { Routines registered with a framework (power, USB removal). }
  DeviceLedgerHandler = 19;
  DeviceLedgerKindCount = 20;
  DeviceLedgerPageSize = 32;
  DeviceLedgerTextLength = 32;
  DeviceLedgerWhereLength = 48;

  { TAbiDeviceLedger.Flags. }
  { Its driver is in checking mode (driver.check=). }
  DeviceLedgerChecked = $1;
  { Removed, and the check after its removal ran. }
  DeviceLedgerRemovalChecked = $2;

  { TAbiDeviceProperty.Kind. }
  DevicePropertyInteger = 1;
  DevicePropertyText = 2;
  { Value: another node's identifier. }
  DevicePropertyNode = 3;

  { Match ranks, best last: a match of a higher rank wins. }
  DeviceRankGenericFallback = 1;
  DeviceRankClass = 2;
  DeviceRankCompatible = 3;
  DeviceRankVendorDevice = 4;
  DeviceRankSubsystem = 5;
  DeviceRankUserChoice = 6;

  { TAbiDeviceCandidate.Outcome. }
  DeviceCandidateWon = 1;
  DeviceCandidateLowerRank = 2;
  DeviceCandidateDisabled = 3;
  { Its driver looked and said the device is not one it drives. }
  DeviceCandidateDeclined = 4;
  DeviceCandidateFailed = 5;
  { Ranked below the winner; never asked. }
  DeviceCandidateNotTried = 6;

  { TAbiDeviceResource.Kind. }
  DeviceResourceMemory = 1;
  DeviceResourcePorts = 2;
  { Start: the pin (1 INTA to 4 INTD); Length: the line the firmware
    routed it to, or 0 when not known yet. }
  DeviceResourceInterruptPin = 3;
  { Length: the vectors the function can have (MSI or MSI-X); Index 0
    MSI, 1 MSI-X. }
  DeviceResourceMessageInterrupts = 4;
  { Start: the DMA group; Index: DeviceDmaDomain*. }
  DeviceResourceDma = 5;
  DeviceResourceExpansionRom = 6;
  { A platform device's interrupt: Start its number (an INTID, a
    global system interrupt, an ISA IRQ with DeviceResourceIsaIrq, or
    the parent's own number with DeviceResourceInterruptLocal), Index
    its place in the list; Flags its trigger and polarity. }
  DeviceResourceInterrupt = 7;
  { A line on a GPIO controller (ACPI GpioInt, GpioIo): Start the pin,
    Length how many pins, Index the connection's place; the controller
    is the node's interrupt or GPIO link. }
  DeviceResourceGpio = 8;
  { A place on a serial bus (ACPI I2cSerialBusV2): Start the address,
    Length the speed in hertz. }
  DeviceResourceSerialBus = 9;

  { TAbiDeviceResource.Flags. }
  DeviceResourcePrefetchable = $1;
  DeviceResource64Bit = $2;
  DeviceResourceAddressHidden = $4;
  { DeviceResourceInterrupt and DeviceResourceGpio: level triggered
    (else edge), active low, numbered by its parent's own interrupt
    controller (RP1's), shared, an ISA IRQ, able to wake. }
  DeviceResourceLevelTriggered = $8;
  DeviceResourceActiveLow = $10;
  DeviceResourceInterruptLocal = $20;
  DeviceResourceShared = $40;
  DeviceResourceIsaIrq = $80;
  DeviceResourceWakeCapable = $100;
  { A GPIO line that is an interrupt (GpioInt), not an output or input. }
  DeviceResourceGpioInterrupt = $200;
  { DeviceResourceSerialBus: a ten-bit address. }
  DeviceResourceTenBitAddress = $400;

  { DMA domains (DeviceResourceDma's Index). }
  DeviceDmaDirect = 0;
  DeviceDmaIdentity = 1;
  DeviceDmaTranslated = 2;
  DeviceDmaBlocked = 3;

  { TAbiDeviceLink.Kind. }
  DeviceLinkParent = 1;
  DeviceLinkInterrupt = 2;
  DeviceLinkGpio = 3;
  DeviceLinkClock = 4;
  DeviceLinkReset = 5;
  DeviceLinkRegulator = 6;
  DeviceLinkPhy = 7;
  DeviceLinkPwm = 8;
  DeviceLinkPinControl = 9;
  DeviceLinkPower = 10;
  { ACPI _DEP; a link a driver or a quirk adds. }
  DeviceLinkOrdering = 11;
  DeviceLinkCompositePart = 12;
  DeviceLinkPartner = 13;
  { Device tree "dmas", "iommus" (and "iommu-map"), "mboxes". }
  DeviceLinkDma = 14;
  DeviceLinkIommu = 15;
  DeviceLinkMailbox = 16;

  { TAbiDeviceLink.Direction. }
  { The other node supplies this one. }
  DeviceLinkToSupplier = 1;
  { The other node consumes this one. }
  DeviceLinkToConsumer = 2;

  { TAbiDeviceLink.Flags. }
  { The consumer may start without the supplier. }
  DeviceLinkOptional = $1;
  { Would have closed a cycle: kept for the record, not followed. }
  DeviceLinkDroppedCycle = $2;
  { The firmware names an object that is no node (yet): OtherId 0,
    Name the firmware's path. Not waited for. }
  DeviceLinkUnresolved = $4;
  { The supplier is a node no driver matches, so it never starts: kept
    for the record, not waited for (Linux's fw_devlink relaxing a link
    to a supplier that cannot match once the drivers are registered). }
  DeviceLinkRelaxed = $8;
  { An ordering link that holds the consumer only while the supplier
    may start now: one without a driver, failed, disabled or waiting
    itself does not hold it (an ACPI _DEP Linux only orders enumeration
    by, a GPIO line a driver can do without). }
  DeviceLinkWeak = $10;
  { The consumer's driver uses the supplier now (a GPIO interrupt line
    connected through it): a stop of the supplier stops the consumer
    first, though the link is weak (docs/architecture/stop-and-start.md). }
  DeviceLinkInUse = $20;

  { TAbiDeviceDriverSummary.Flags. }
  DeviceDriverDisabled = $1;
  { Compiled into the kernel image. }
  DeviceDriverBuiltIn = $2;
  { In checking mode (driver.check=). }
  DeviceDriverChecked = $4;
  { Has the stop and remove routines: may be unbound, rebound and
    restarted while the system runs. }
  DeviceDriverCanStop = $8;

  { TAbiDeviceAction.Action. }
  { Stop the node's driver and take it away; the node stays unbound. }
  DeviceActionUnbind = 1;
  { Bind the node's best match, or the driver named (an unbound or
    driverless node). }
  DeviceActionBind = 2;
  { Unbind, then bind the best match or the driver named; the class
    devices are held across it (requests wait). }
  DeviceActionRebind = 3;
  { Stop and start with the same driver, keeping its state where the
    driver can. }
  DeviceActionRestart = 4;
  { Checking mode's stop and start cycling: Count rebinds, one after
    the other, under whatever load runs; Cycles and Leaks say how it
    went. }
  DeviceActionCycle = 5;
  { Restart its driver around a reset of the device
    (TAbiDeviceAction.ResetKind), the recovery ladder's restart by hand.
    The impact is a restart's. }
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

  { TAbiDeviceAction.Action: the node's power policy, TAbiDeviceAction.
    Count the DevicePowerPolicy* bits (Linux's power/control: "auto"
    allows idle power-down, "on" forbids it). Root only; no impact. }
  DeviceActionPowerPolicy = 7;
  { TAbiDeviceAction.Action: safely remove a removable device (a USB
    device, a function behind a PCI Express hot plug slot): as unbind,
    with its disks flushed first and its driver told it is shut down;
    refused while a volume on its disks is mounted (the caller unmounts
    them first), and for a device that is not removable. }
  DeviceActionEject = 8;
  { TAbiDeviceAction.Action: the trace ring of the device's kernel
    driver (drivers trace NODE on|off): Count 1 turns it on (a ring of
    DeviceTraceRingLength entries: each request the framework gives the
    driver and its end, each block transfer through the gate, each
    event of the node), 0 off (the ring is freed), 2 empties it. Root
    only; refused with ErrorNoSpace while DeviceTraceRings devices are
    traced. }
  DeviceActionTrace = 9;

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

  { TAbiDeviceAction.Flags. }
  { Only compute the impact. }
  DeviceActionDryRun = $1;
  { Act though the impact is refused for being in use (the system
    volume's disk); never overrides a driver that cannot stop. }
  DeviceActionForce = $2;

  { TAbiDeviceAction.Severity (the Device Manager design's). }
  DeviceImpactNone = 0;
  DeviceImpactNotice = 1;
  DeviceImpactWarning = 2;
  { Not done without DeviceActionForce. }
  DeviceImpactForcedOnly = 3;
  DeviceImpactRefused = 4;

  { TAbiDeviceAffected.Relation. }
  DeviceAffectedTarget = 1;
  { Below it in the tree. }
  DeviceAffectedChild = 2;
  { Takes something from it through a dependency link. }
  DeviceAffectedConsumer = 3;

  { TAbiDeviceUser.Kind: what a stopped node's class devices are to
    their users. }
  DeviceUserOpenFiles = 1;
  DeviceUserMountedVolume = 2;
  { The volume the system runs from. }
  DeviceUserSystemVolume = 3;
  DeviceUserNetworkInterface = 4;
  DeviceUserAudioStream = 5;
  DeviceUserInputDevice = 6;
  { One of the newer classes' devices (a power supply, a light, a radio
    switch: Io.ClassDevices), kept across a restart. }
  DeviceUserClassDevice = 7;

  { TAbiDeviceUser.Effect: what happens to that user. }
  { Its requests wait and go on with the driver started again. }
  DeviceUserHeld = 1;
  { Its requests fail (ErrorNoDevice) until a driver is bound again. }
  DeviceUserFailed = 2;
  { The device goes away and comes back as a new one (USB below a
    controller that stops). }
  DeviceUserRemoved = 3;

  DeviceActionMaximumAffected = 24;
  DeviceActionMaximumUsers = 8;

  { Event kinds (TAbiDeviceEvent.Kind). }
  DeviceEventNodeAdded = 1;
  DeviceEventNodeRemoved = 2;
  DeviceEventStateChanged = 3;
  DeviceEventDriverBound = 4;
  DeviceEventDriverUnbound = 5;
  DeviceEventStartFailed = 6;
  DeviceEventWaitingBegan = 7;
  DeviceEventWaitingEnded = 8;
  DeviceEventPowerChanged = 9;
  DeviceEventFailureDetected = 10;
  DeviceEventRecoveryStep = 11;
  DeviceEventFirmwareRequested = 12;
  DeviceEventFirmwareAnswered = 13;
  DeviceEventHardwareError = 14;
  DeviceEventDriverLoaded = 15;
  DeviceEventDriverUnloaded = 16;
  DeviceEventConfigurationChanged = 17;
  DeviceEventActionRequested = 18;
  { This open's queue was full: events were dropped; read the snapshot
    again. }
  DeviceEventEventsLost = 19;
  { The check after the node's removal found what its driver left. }
  DeviceEventLedgerLeak = 20;
  { A checking mode check failed (a foreign or double release, a use
    after removal). }
  DeviceEventLedgerCheckFailed = 21;
  { Its driver stopped it (Text: why: unbind, rebind, restart, cycle,
    sleep, shutdown). }
  DeviceEventDriverStopped = 22;
  { On a composite node: a part's node arrived (Text: its role), or went
    (removed, failed, stopped: the composite stops first). }
  DeviceEventPartArrived = 23;
  DeviceEventPartLost = 24;
  { A property its driver keeps up to date changed (Text: "name=value":
    a jack plugged in, a monitor's audio). }
  DeviceEventPropertyChanged = 25;
  { A class device (TAbiDeviceEvent.ClassDeviceId) was registered, taken
    away, or changed as its class tells (Linux's uevents: a supply's
    status, a radio's block, a Type-C partner; Text: what, as
    "name=value"). }
  DeviceEventClassDeviceAdded = 26;
  DeviceEventClassDeviceRemoved = 27;
  DeviceEventClassDeviceChanged = 28;

type
  TAbiDevicesSnapshotInfo = record
    { DevicesAbiVersion. }
    Version: LongWord;
    NodeCount: LongWord;
    Generation: QWord;
    DriverCount: LongWord;
    Reserved: LongWord;
    { The newest event's sequence number (0: none yet). }
    LastEventSequence: QWord;
  end;
  PAbiDevicesSnapshotInfo = ^TAbiDevicesSnapshotInfo;

  TAbiDeviceNodeSummary = record
    Id: QWord;
    { 0 for the root. }
    ParentId: QWord;
    { DeviceBus*. }
    Bus: LongWord;
    { DeviceState*. }
    State: LongWord;
    { DeviceStatus*. }
    StatusCode: LongWord;
    { DeviceNodeFlag*. }
    Flags: LongWord;
    { Where on its bus: "0000:00:1f.2" for PCI. }
    Location: array[0..DeviceLocationLength - 1] of Char;
    { What it is, in words ("SATA controller (AHCI)"). }
    Name: array[0..DeviceNameTextLength - 1] of Char;
    { The bound driver, empty if none. }
    Driver: array[0..DeviceDriverNameLength - 1] of Char;
  end;
  PAbiDeviceNodeSummary = ^TAbiDeviceNodeSummary;

  TAbiDevicesNodeList = record
    { In. }
    Parent: QWord;
    AfterNode: QWord;
    { Out. }
    Generation: QWord;
    Count: LongWord;
    More: LongWord;
    Nodes: array[0..DevicesNodePageSize - 1] of TAbiDeviceNodeSummary;
  end;
  PAbiDevicesNodeList = ^TAbiDevicesNodeList;

  { Every part of ControlDevicesDescribeNode starts with these. }
  TAbiDevicePartHeader = record
    { In. }
    NodeId: QWord;
    Part: LongWord;
    Reserved: LongWord;
    { Out. }
    Generation: QWord;
  end;
  PAbiDevicePartHeader = ^TAbiDevicePartHeader;

  TAbiDeviceAssemblyPart = record
    { 0 while no node plays it. }
    NodeId: QWord;
    { The node's DeviceState* (0 without a node). }
    State: LongWord;
    { DeviceAssemblyPart*. }
    Flags: LongWord;
    Role: array[0..DeviceRoleLength - 1] of Char;
    Location: array[0..DeviceLocationLength - 1] of Char;
    { What plays the part, or is looked for ("an HD Audio HDMI codec"). }
    Text: array[0..DeviceEventTextLength - 1] of Char;
  end;

  { DevicePartAssembly: what a composite is made of, or which function
    of its parent a sub-node is. }
  TAbiDeviceAssembly = record
    Header: TAbiDevicePartHeader;
    { DeviceAssembly*. }
    Kind: LongWord;
    PartCount: LongWord;
    { A sub-node: its function ("hd-audio.codec"); a composite: its
      kind ("display-audio"). }
    FunctionName: array[0..DeviceRoleLength - 1] of Char;
    { A sub-node: the node whose driver made it. }
    ParentId: QWord;
    { How many sub-nodes this node's driver made (any kind). }
    SubFunctionCount: LongWord;
    { How many composites this node is a part of. }
    CompositeCount: LongWord;
    Parts: array[0..DeviceMaximumParts - 1] of TAbiDeviceAssemblyPart;
  end;
  PAbiDeviceAssembly = ^TAbiDeviceAssembly;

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

  TAbiDeviceTraceEntry = record
    { Counts up from 1 while the ring is on. }
    Sequence: QWord;
    { Nanoseconds since the system started. }
    Time: QWord;
    Kind: LongWord;
    { A request's function (TIoFunction's number), an event's kind
      (DeviceEvent*). }
    Operation: LongWord;
    { A finished request's or transfer's status (ErrorNone, an error). }
    Status: LongInt;
    { A transfer: 1 for a write. }
    Flags: LongWord;
    Offset: QWord;
    Length: QWord;
    { A request's control code; a finished one's nanoseconds in the
      driver. }
    Value: QWord;
  end;

  TAbiDeviceTrace = record
    Header: TAbiDevicePartHeader;
    { In: give entries with a larger Sequence. Out: the last sequence
      looked at (the next part's After). }
    After: QWord;
    { The ring is on; the entries written since it was turned on (the
      ring holds the last DeviceTraceRingLength of them). }
    Enabled: LongWord;
    Count: LongWord;
    Written: QWord;
    { More entries after these. }
    More: LongWord;
    Reserved: LongWord;
    Entries: array[0..DeviceTraceEntriesPerPart - 1] of TAbiDeviceTraceEntry;
  end;
  PAbiDeviceTrace = ^TAbiDeviceTrace;
  PAbiDeviceTraceEntry = ^TAbiDeviceTraceEntry;

  TAbiDeviceIdentity = record
    Header: TAbiDevicePartHeader;
    Summary: TAbiDeviceNodeSummary;
    StatusCodeText: array[0..DeviceStatusCodeTextLength - 1] of Char;
    StatusText: array[0..DeviceStatusTextLength - 1] of Char;
    { The firmware companion's path ("\_SB_.PCI0.GP17.XHC1"), empty if
      none. }
    FirmwarePath: array[0..DevicePropertyTextLength - 1] of Char;
    { Milliseconds since the system started: when the node was made,
      and when it entered its state. }
    CreatedTime: QWord;
    StateTime: QWord;
  end;
  PAbiDeviceIdentity = ^TAbiDeviceIdentity;

  TAbiDeviceIdentifierText = record
    Text: array[0..DeviceIdentifierLength - 1] of Char;
  end;

  TAbiDeviceIdentifiers = record
    Header: TAbiDevicePartHeader;
    { PCI: the configuration space's fields. }
    VendorId: Word;
    DeviceId: Word;
    SubsystemVendorId: Word;
    SubsystemId: Word;
    { Class, subclass and programming interface: $010601. }
    ClassCode: LongWord;
    Revision: Byte;
    HeaderType: Byte;
    Reserved: Word;
    { The identifiers the matcher used, most specific first
      ("pci:v8086d2922sv1af4sd1100", "pci:v8086d2922", "pci:c010601"). }
    Count: LongWord;
    Identifiers: array[0..DeviceMaximumIdentifiers - 1] of TAbiDeviceIdentifierText;
  end;
  PAbiDeviceIdentifiers = ^TAbiDeviceIdentifiers;

  TAbiDeviceProperty = record
    Name: array[0..DevicePropertyNameLength - 1] of Char;
    { DeviceProperty*. }
    Kind: LongWord;
    Reserved: LongWord;
    { DevicePropertyInteger: the number; DevicePropertyNode: the node. }
    Value: Int64;
    { DevicePropertyText: the text. }
    Text: array[0..DevicePropertyTextLength - 1] of Char;
  end;
  PAbiDeviceProperty = ^TAbiDeviceProperty;

  TAbiDeviceProperties = record
    Header: TAbiDevicePartHeader;
    Count: LongWord;
    Reserved: LongWord;
    Properties: array[0..DeviceMaximumProperties - 1] of TAbiDeviceProperty;
  end;
  PAbiDeviceProperties = ^TAbiDeviceProperties;

  TAbiDeviceCandidate = record
    Driver: array[0..DeviceDriverNameLength - 1] of Char;
    { The rule of the driver's that matched ("pci:c0106"). }
    Rule: array[0..DeviceRuleLength - 1] of Char;
    { DeviceRank*. }
    Rank: LongWord;
    { DeviceCandidate*. }
    Outcome: LongWord;
    { Why it lost, declined or failed, in words. }
    Text: array[0..DeviceEventTextLength - 1] of Char;
  end;

  TAbiDeviceBinding = record
    Header: TAbiDevicePartHeader;
    { The driver bound, its rule and rank (empty and 0 when none). }
    Driver: array[0..DeviceDriverNameLength - 1] of Char;
    Rule: array[0..DeviceRuleLength - 1] of Char;
    Rank: LongWord;
    { Every driver whose rules matched, best first, the winner among
      them. }
    CandidateCount: LongWord;
    Candidates: array[0..DeviceMaximumCandidates - 1] of TAbiDeviceCandidate;
    { DeviceDriverMode*: where the driver runs. A user-mode driver's
      relay, its state (RelayState*), its host process (0 while there
      is none), and how often its host was restarted. }
    DriverMode: LongWord;
    RelayId: LongWord;
    RelayState: LongWord;
    Restarts: LongWord;
    HostProcessId: QWord;
    { A user-mode driver's grant: DriverGrant* (Abi.Drivers.inc). }
    GrantKinds: LongWord;
    Reserved: LongWord;
  end;
  PAbiDeviceBinding = ^TAbiDeviceBinding;

  TAbiDeviceResource = record
    { DeviceResource*. }
    Kind: LongWord;
    { The BAR's number for memory and ports. }
    Index: LongWord;
    Flags: LongWord;
    Reserved: LongWord;
    Start: QWord;
    Length: QWord;
  end;
  PAbiDeviceResource = ^TAbiDeviceResource;

  TAbiDeviceResources = record
    Header: TAbiDevicePartHeader;
    Count: LongWord;
    Reserved: LongWord;
    Resources: array[0..DeviceMaximumResources - 1] of TAbiDeviceResource;
  end;
  PAbiDeviceResources = ^TAbiDeviceResources;

  TAbiDeviceLink = record
    { The node at the other end (0: DeviceLinkUnresolved). }
    OtherId: QWord;
    { DeviceLink*. }
    Kind: LongWord;
    { DeviceLinkToSupplier or DeviceLinkToConsumer. }
    Direction: LongWord;
    Flags: LongWord;
    { The other node's DeviceState*. }
    OtherState: LongWord;
    { The other node's location, or the firmware's path. }
    Name: array[0..DevicePropertyTextLength - 1] of Char;
  end;

  TAbiDeviceDependencies = record
    Header: TAbiDevicePartHeader;
    Count: LongWord;
    Reserved: LongWord;
    Links: array[0..DeviceMaximumLinks - 1] of TAbiDeviceLink;
  end;
  PAbiDeviceDependencies = ^TAbiDeviceDependencies;

  TAbiDeviceHistoryEntry = record
    Time: QWord;
    State: LongWord;
    StatusCode: LongWord;
  end;

  TAbiDeviceHistory = record
    Header: TAbiDevicePartHeader;
    { The last DeviceMaximumHistory states, oldest first. }
    Count: LongWord;
    Reserved: LongWord;
    Entries: array[0..DeviceMaximumHistory - 1] of TAbiDeviceHistoryEntry;
  end;
  PAbiDeviceHistory = ^TAbiDeviceHistory;

  TAbiDeviceLedgerKind = record
    Count: LongWord;
    Reserved: LongWord;
    Bytes: QWord;
  end;

  TAbiDeviceLedgerEntry = record
    { DeviceLedger*. }
    Kind: LongWord;
    Reserved: LongWord;
    { Root only (0 for others): what it is found by (an address, a
      vector) and the code that took it, with its routine's name. }
    Key: QWord;
    Where: QWord;
    Size: QWord;
    { Milliseconds since the system started. }
    Time: QWord;
    { A firmware file's or a thread's name, a class device's. }
    Text: array[0..DeviceLedgerTextLength - 1] of Char;
    WhereText: array[0..DeviceLedgerWhereLength - 1] of Char;
  end;

  TAbiDeviceLedger = record
    Header: TAbiDevicePartHeader;
    { In: the entries to skip (the Count of the pages before). }
    AfterEntry: LongWord;
    { Out. DeviceLedger* flags. }
    Flags: LongWord;
    { Found by the check after removal, and failed checking mode checks. }
    LeakCount: LongWord;
    ViolationCount: LongWord;
    { Everything held, by kind (index DeviceLedger*). }
    Kinds: array[0..DeviceLedgerKindCount - 1] of TAbiDeviceLedgerKind;
    { The entries; root only (0 for others). }
    Count: LongWord;
    More: LongWord;
    Entries: array[0..DeviceLedgerPageSize - 1] of TAbiDeviceLedgerEntry;
  end;
  PAbiDeviceLedger = ^TAbiDeviceLedger;

  TAbiDeviceDriverSummary = record
    Name: array[0..DeviceDriverNameLength - 1] of Char;
    { DeviceBus*: the bus its rules are for. }
    Bus: LongWord;
    { DeviceDriver*. }
    Flags: LongWord;
    { Nodes it drives now. }
    BoundCount: LongWord;
    MatchCount: LongWord;
  end;

  TAbiDevicesDriverList = record
    { In: 0, then the Next of the page before. }
    AfterIndex: LongWord;
    { Out. }
    Next: LongWord;
    Generation: QWord;
    Count: LongWord;
    More: LongWord;
    Drivers: array[0..DevicesDriverPageSize - 1] of TAbiDeviceDriverSummary;
  end;
  PAbiDevicesDriverList = ^TAbiDevicesDriverList;

  TAbiDeviceDriverMatch = record
    Rule: array[0..DeviceRuleLength - 1] of Char;
    Rank: LongWord;
    Reserved: LongWord;
  end;

  TAbiDeviceDriverMatches = record
    { In. }
    Name: array[0..DeviceDriverNameLength - 1] of Char;
    { Out. }
    Count: LongWord;
    { DeviceDriver*. }
    Flags: LongWord;
    Matches: array[0..DeviceDriverMaximumMatches - 1] of TAbiDeviceDriverMatch;
  end;
  PAbiDeviceDriverMatches = ^TAbiDeviceDriverMatches;

  TAbiDeviceEvent = record
    { Counts up from 1 across the boot. }
    Sequence: QWord;
    { Milliseconds since the system started. }
    Time: QWord;
    NodeId: QWord;
    { DeviceEvent*. }
    Kind: LongWord;
    { The node's DeviceState* and DeviceStatus* after the event. }
    State: LongWord;
    StatusCode: LongWord;
    { The class device events': which (0 for the others). }
    ClassDeviceId: LongWord;
    Driver: array[0..DeviceDriverNameLength - 1] of Char;
    Text: array[0..DeviceEventTextLength - 1] of Char;
  end;
  PAbiDeviceEvent = ^TAbiDeviceEvent;

  TAbiDevicesEventFilter = record
    { Bit N: events of kind N (0: every kind). DeviceEventEventsLost is
      always given. }
    KindMask: QWord;
    { Only events of this node and the nodes below it (0: all). }
    Subtree: QWord;
  end;
  PAbiDevicesEventFilter = ^TAbiDevicesEventFilter;

  TAbiDeviceAffected = record
    NodeId: QWord;
    { DeviceAffected*. }
    Relation: LongWord;
    { Its DeviceState* now. }
    State: LongWord;
    { Its driver can stop (0: it refuses, and so does the action). }
    CanStop: LongWord;
    Reserved: LongWord;
    Location: array[0..DeviceLocationLength - 1] of Char;
    Driver: array[0..DeviceDriverNameLength - 1] of Char;
  end;

  TAbiDeviceUser = record
    { DeviceUser* (what), DeviceUserEffect* (what happens to it). }
    Kind: LongWord;
    Effect: LongWord;
    { The node whose class device it uses. }
    NodeId: QWord;
    { How many (open files, streams). }
    Count: LongWord;
    Reserved: LongWord;
    { The class device: disk1, eth0, audio0, a volume's mount point. }
    Name: array[0..DeviceDriverNameLength - 1] of Char;
    Text: array[0..DeviceEventTextLength - 1] of Char;
  end;

  TAbiDeviceAction = record
    { In. }
    NodeId: QWord;
    { DeviceAction*. }
    Action: LongWord;
    { DeviceActionDryRun, DeviceActionForce. }
    Flags: LongWord;
    { DeviceActionCycle: how many rebinds. }
    Count: LongWord;
    { DeviceActionReset: DeviceReset*. }
    ResetKind: LongWord;
    { Bind, rebind: the driver to bind (empty: the best match). }
    Driver: array[0..DeviceDriverNameLength - 1] of Char;
    { Out. }
    Generation: QWord;
    { DeviceImpact*. }
    Severity: LongWord;
    { The action ran (0: a dry run, or refused). }
    Done: LongWord;
    { Cycles that went through, and what the ledger found left after
      the removals (0 when clean). }
    Cycles: LongWord;
    Leaks: LongWord;
    { Why it was refused, or what it did. }
    Reason: array[0..DeviceStatusTextLength - 1] of Char;
    AffectedCount: LongWord;
    UserCount: LongWord;
    Affected: array[0..DeviceActionMaximumAffected - 1] of TAbiDeviceAffected;
    Users: array[0..DeviceActionMaximumUsers - 1] of TAbiDeviceUser;
  end;
  PAbiDeviceAction = ^TAbiDeviceAction;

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
  PAbiDeviceUser = ^TAbiDeviceUser;
  PAbiDeviceAffected = ^TAbiDeviceAffected;

  TAbiDevicesEventPage = record
    { In. }
    AfterSequence: QWord;
    { Out. }
    Generation: QWord;
    Count: LongWord;
    Lost: LongWord;
    Events: array[0..DevicesEventPageSize - 1] of TAbiDeviceEvent;
  end;
  PAbiDevicesEventPage = ^TAbiDevicesEventPage;

  TAbiClassDeviceSummary = record
    { Never used again in the boot; a class device held across its
      driver's restart keeps it. }
    Id: LongWord;
    { DeviceClass*. }
    ClassKind: LongWord;
    { The node it belongs to (0: the system, no node). }
    NodeId: QWord;
    { ClassDevice*. }
    Flags: LongWord;
    { Raised each time a restarted driver claims it back. }
    Generation: LongWord;
    { Raised at each change its class posts. }
    Changes: LongWord;
    Reserved: LongWord;
    { Its class's name for it, Linux's where Linux has one: "BAT0",
      "thermal_zone0", "input3::capslock", "phy0", "port0". }
    Name: array[0..ClassDeviceNameLength - 1] of Char;
    { The kind within the class, in Linux's words: "Battery", "Mains",
      "acpitz", "kbd_backlight", "wlan", "illuminance". }
    KindText: array[0..ClassDeviceNameLength - 1] of Char;
  end;
  PAbiClassDeviceSummary = ^TAbiClassDeviceSummary;

  TAbiClassDeviceList = record
    { In: a class (0: all), a node (0: all), and the last Id of the page
      before (0 for the first). }
    ClassKind: LongWord;
    AfterId: LongWord;
    NodeId: QWord;
    { Out. }
    Generation: QWord;
    Count: LongWord;
    More: LongWord;
    Devices: array[0..ClassDevicePageSize - 1] of TAbiClassDeviceSummary;
  end;
  PAbiClassDeviceList = ^TAbiClassDeviceList;

  TAbiClassAttribute = record
    { Linux's attribute name where it has one: "status", "capacity",
      "temp", "trip_point_0_temp", "brightness", "trigger", "soft". }
    Name: array[0..ClassAttributeNameLength - 1] of Char;
    { ClassAttribute* kind and flags. }
    Kind: LongWord;
    Flags: LongWord;
    { In Linux's units (micro-units for power supplies, milli-degrees
      for temperatures). }
    Value: Int64;
    Text: array[0..ClassAttributeTextLength - 1] of Char;
  end;
  PAbiClassAttribute = ^TAbiClassAttribute;

  TAbiClassDeviceAttributes = record
    { In: the class device, and how many attributes to skip. }
    Id: LongWord;
    Skip: LongWord;
    { Out: its summary, and a page of its attributes. }
    Device: TAbiClassDeviceSummary;
    Count: LongWord;
    More: LongWord;
    Attributes: array[0..ClassAttributePageSize - 1] of TAbiClassAttribute;
  end;
  PAbiClassDeviceAttributes = ^TAbiClassDeviceAttributes;

  TAbiClassAttributeWrite = record
    Id: LongWord;
    Reserved: LongWord;
    { Name, and the value: Value for an integer attribute, Text for a
      text one (a trigger's name, a charge behaviour). }
    Attribute: TAbiClassAttribute;
  end;
  PAbiClassAttributeWrite = ^TAbiClassAttributeWrite;

const
  { Driver modules: ControlDevicesModuleAction and
    ControlDevicesListModules. }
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
