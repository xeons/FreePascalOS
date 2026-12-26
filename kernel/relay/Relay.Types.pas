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
  The device relay's state: one TRelay per device bound to a user-mode
  driver (docs/architecture/driver-framework-user-mode.md, "The
  relay").

  A relay knows its device only through TRelayedDevice: what a grant
  may reach of it (its description, its registers, its interrupt
  sources) and how it is reset, and for a USB interface through
  TRelayUsbBackend (its descriptors, its transfers, its interrupt IN
  reports). Whatever owns the device fills that in: the relay test
  device (Relay.TestDevice), a USB interface node bound to a user-mode
  driver (Relay.UsbDevices), the virtual USB devices of the tests
  (Relay.VirtualUsb). Nothing in the relay looks at the device
  otherwise.

  The units: Relay.Interrupts (interrupt objects), Relay.Grants (grant
  objects and their calls), Relay.Trace (the trace ring), Relay.Rings
  (the ring section and transfer pool in kernel memory), Relay.Requests
  (the class device's requests through the rings), Relay.Control (the
  control channel), Relay.Recovery (fencing and restart),
  Relay.Service (the driver service's port), Relay.Worker (each
  relay's thread), Relay.Admin (/dev/relays), Relay.Options
  (driver.check= and driver.inject=), Relay.Devices (making relays),
  Relay.BusRing and Relay.UsbPolicy (a USB interface grant's
  transfers), Relay.Classes, Relay.LightClass and Relay.GamepadClass
  (the classes a driver publishes), Relay.Index (the user-mode drivers
  the driver service registered, dual mode), Relay.UsbDevices (USB
  interfaces bound to a user-mode driver), Relay.Removal (the device
  went away), Relay.VirtualUsb (test devices).
}
unit Relay.Types;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  PendingDriversAbi,
  DriverRings,
  Kernel.Events,
  Kernel.SpinLock,
  Io.Manager,
  Io.Dma,
  Objects.Sections,
  Objects.Events,
  Processes.Channels,
  Relay.Interrupts,
  Relay.Trace;

const
  RelayMaximumRelays = 32;
  RelayMaximumOutstanding = DriverRingEntries;
  RelayPoolSlotBytes = 4096;
  RelayPoolSlots = DriverRingPoolBytes div RelayPoolSlotBytes;
  RelayPoolPages = DriverRingPoolBytes div 4096;
  RelayMaximumClients = 32;
  { Deadlines of the control messages (milliseconds), before checking
    mode quarters them. }
  HelloDeadline = 5000;
  AddDeviceDeadline = 5000;
  StartDeviceDeadline = 30000;
  StopDeviceDeadline = 1000;
  SetupStreamDeadline = 2000;
  PingDeadline = 5000;
  ClientDeadline = 2000;
  { How long the driver service may take to start a host. }
  HostStartDeadline = 10000;
  PingInterval = 10000;
  { A host's answer to a system Suspend (the suspend goes on without it). }
  SuspendDeadline = 1000;
  InterruptAcknowledgeDeadline = 2000;
  { The test class's request watchdog. }
  TestClassRequestDeadline = 4000;
  { The light and gamepad classes' (a light set, a rumble written). }
  DeviceClassRequestDeadline = 2000;
  { A serial port's transmit write (a piece the other end may hold back). }
  SerialTransmitDeadline = 15000;
  { How long a removal waits for the driver's answer to SurpriseRemoved. }
  SurpriseRemovedDeadline = 1000;
  RecoveryWindowMilliseconds = 600000;
  RecoveryLimit = 3;
  ViolationLimit = 16;
  ViolationWindowMilliseconds = 60000;

type
  { What a grant reaches of the device. Called at PassiveLevel. }
  TRelayedDevice = record
    Context: Pointer;
    Describe: procedure(Context: Pointer; var Description: TAbiGrantDescription);
    { ErrorNone, or ErrorInvalidArgument outside the resource. }
    ReadRegister: function(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord;
      out Value: QWord): LongInt;
    WriteRegister: function(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord;
      Value: QWord): LongInt;
    { The interrupt source of resource Index; nil if it is none. }
    InterruptSource: function(Context: Pointer; Index: LongWord): PInterruptSource;
    { The strongest reset the device has (after a failure). }
    Reset: procedure(Context: Pointer);
    { Control requests on the class device the device answers itself
      (the test device's ControlRelayTestRaise); ErrorUnsupported for
      the rest, which go to the driver. }
    ClassControl: function(Context: Pointer; Code, Argument: QWord; out Information: Int64): LongInt;
    { 1.5, nil for devices the driver reaches only by call: a fence's
      own steps for a device whose registers and DMA the driver reaches
      directly (a PCI function: bus mastering off, its DMA blocked, its
      register mappings redirected, its INTx masked), and what follows
      the reset (the DMA the instance held given back, the DMA unblocked
      for the next one). }
    Fence: procedure(Context: Pointer);
    AfterReset: procedure(Context: Pointer);
  end;
  PRelayedDevice = ^TRelayedDevice;

  { A PCI function's grant calls (1.5, Relay.PciDevices): Information
    out, or minus an Abi error; Handled False for a code it has none
    of. ProcessId is the host's (the bound process). Passive level. }
  TRelayPciGrantCall = function(Context: Pointer; Code: QWord; Data: Pointer; DataBytes: QWord;
    ProcessId: QWord; out Handled: Boolean): Int64;

  { Each report of an interrupt IN endpoint, at dispatch level. }
  TRelayReportHandler = procedure(Context: Pointer; Endpoint: Byte; Data: PByte; Length: LongWord);

  TRelayPacketStatus = (RelayPacketDone, RelayPacketMissed, RelayPacketFailed, RelayPacketStopped);

  { An isochronous packet of a stream pool (Relay.UsbStreams), as the
    host controller (or a virtual device) is given it: one piece (IN),
    or two where an OUT packet crosses a page. Address: the kernel's
    view of the first piece, Address2 of the second. }
  TRelayIsochronousPacket = record
    PieceCount: Integer;
    Address: PByte;
    Address2: PByte;
    Physical: array[0..1] of QWord;
    DeviceAddress: array[0..1] of QWord;
    Length: array[0..1] of LongWord;
    Tag: QWord;
  end;

  { How a stream's packets are supplied and heard back, at dispatch
    level (the controller's event lock held) or, for a virtual device,
    from its thread. }
  TRelayIsochronousRoutines = record
    NextPacket: function(Context: Pointer; out Packet: TRelayIsochronousPacket): Boolean;
    PacketDone: procedure(Context: Pointer; Tag: QWord; Status: TRelayPacketStatus; Length: LongWord);
  end;

  { A USB interface as its grant reaches it (DriverBusUsbInterface). The
    transfers are called at PassiveLevel and wait for the transfer;
    each answers an Abi error (ErrorNoDevice once the device is gone,
    ErrorBusy for a stalled endpoint). }
  TRelayUsbBackend = record
    Context: Pointer;
    Describe: procedure(Context: Pointer; var Description: TAbiGrantUsbDescription);
    { Setup as in DriverUsbControl; Buffer holds wLength bytes. }
    Control: function(Context: Pointer; Setup: QWord; Buffer: Pointer; out Moved: LongWord): LongInt;
    InterruptOut: function(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord): LongInt;
    Bulk: function(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord;
      out Moved: LongWord): LongInt;
    ClearHalt: function(Context: Pointer; Endpoint: Byte): LongInt;
    { Starts reading the interrupt IN endpoint over and over: Handler
      gets each report. It cannot be stopped; it ends with the device. }
    StartReports: function(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler;
      HandlerContext: Pointer): LongInt;
    IsGone: function(Context: Pointer): Boolean;
    { Streams (U2; nil in a backend without them). The configuration
      descriptor, for the alternate settings' endpoints. }
    Configuration: function(Context: Pointer; out Data: PByte; out Length: LongWord): Boolean;
    { SET_INTERFACE for one of the grant's interfaces (its endpoints
      closed first by the caller). }
    SetInterface: function(Context: Pointer; InterfaceNumber, Setting: Byte): LongInt;
    { Opens an isochronous endpoint of the setting selected (ErrorNoSpace:
      no bandwidth); Limit packets kept queued. }
    OpenIsochronous: function(Context: Pointer; Endpoint: Byte; RawMaximumPacket: Word; Interval: Byte;
      Limit: Integer; const Routines: TRelayIsochronousRoutines; RoutinesContext: Pointer): LongInt;
    { Queues packets (NextPacket) on every stream open; any level up to
      dispatch. }
    StartIsochronous: procedure(Context: Pointer);
    { Closes the stream on Endpoint: what was in flight finishes as
      stopped. Passive level. }
    CloseIsochronous: procedure(Context: Pointer; Endpoint: Byte);
    { The bus's frame number now (1 ms, 11 bits). }
    CurrentFrame: function(Context: Pointer): LongWord;
    { The controller's DMA attributes (the stream pool's pages are mapped
      with them); nil for a device that does no DMA (a virtual one). }
    Dma: function(Context: Pointer): PDmaAttributes;
    { 1.3 (nil in a backend without them: bulk IN reads are carried out
      one at a time). Starts reading the bulk IN endpoint over and over,
      as StartReports does; HoldReports, called by Handler inside it,
      stops it after that transfer, ReleaseReports (never inside it)
      starts it again. }
    StartBulkReads: function(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler;
      HandlerContext: Pointer): LongInt;
    HoldReports: procedure(Context: Pointer; Endpoint: Byte);
    ReleaseReports: procedure(Context: Pointer; Endpoint: Byte);
  end;
  PRelayUsbBackend = ^TRelayUsbBackend;

  { A bus grant other than a USB interface's (DriverBusI2cDevice,
    DriverBusHidCollection) as its bus ring reaches it (Relay.BusRing).
    Called at PassiveLevel; the report handler at any level up to
    dispatch. }
  TRelayBusBackend = record
    Context: Pointer;
    { Checks Entry against the grant's policy and carries it out: Buffer
      holds the pool's BufferLength bytes and gets what was read (from
      its start); Moved is the completion's Value. ErrorAccessDenied for
      what the policy refuses (counted in Relay^.Refused). }
    CarryOut: function(Context: Pointer; const Entry: TAbiDriverRingEntry; Buffer: PByte;
      out Moved: LongWord): LongInt;
    { The operation whose reads wait for reports (0: none) and its check;
      Reports start at the first such read and run for the device's
      life, handed to Handler with endpoint 0. }
    ReportOperation: LongWord;
    CheckRead: function(Context: Pointer; const Entry: TAbiDriverRingEntry): LongInt;
    StartReports: function(Context: Pointer; Handler: TRelayReportHandler; HandlerContext: Pointer): LongInt;
    IsGone: function(Context: Pointer): Boolean;
    { The largest buffer an operation takes. }
    MaximumTransfer: LongWord;
  end;

  { What the grant calls of an I2C or HID grant reach besides the ring
    (Relay.PlatformGrants): nil routines are refused (ErrorUnsupported).
    Passive level. }
  TRelayPlatformAccess = record
    Context: Pointer;
    DescribeI2c: function(Context: Pointer; out Description: TAbiGrantI2cDescription): LongInt;
    { ControlGrantI2cClaimAddresses (protocol 1.7). }
    ClaimI2cAddresses: function(Context: Pointer; var Request: TAbiGrantI2cAddresses): LongInt;
    DescribeGpio: function(Context: Pointer; out Description: TAbiGrantGpioDescription): LongInt;
    { ControlGrantGpioRead, ControlGrantGpioWrite, ControlGrantGpioDirection. }
    AccessGpio: function(Context: Pointer; Code: QWord; var Access: TAbiGrantGpioAccess): LongInt;
    { Argument: Request.ArgumentLength bytes; Output: room for
      ResultCapacity bytes. }
    EvaluateAcpi: function(Context: Pointer; var Request: TAbiGrantAcpiEvaluate; Argument: PByte;
      Output: PByte; ResultCapacity: LongWord): LongInt;
    { The resource of TAbiGrantDescription that is the device's ACPI
      notifications (an edge interrupt source); -1 if none. }
    NotifyResource: function(Context: Pointer): LongInt;
    TakeNotifications: function(Context: Pointer; out Notifications: TAbiGrantAcpiNotifications): LongInt;
    SetPower: function(Context: Pointer; State: LongWord): LongInt;
    DescribeHid: function(Context: Pointer; out Description: TAbiGrantHidDescription): LongInt;
    HidDescriptor: function(Context: Pointer; out Data: PByte; out Length: LongWord): Boolean;
  end;

  TRelayPhase = (
    PhaseIdle,
    PhaseWaitingForService,
    PhaseWaitingForHost,
    PhaseHello,
    PhaseAddDevice,
    PhaseStartDevice,
    PhaseSetupStream,
    PhaseRunning,
    PhaseRestartDelay,
    PhaseFailed,
    { No driver of its name registered by the driver service yet. }
    PhaseWaitingForDriver,
    { The device went away: the worker took the instance down and ended. }
    PhaseRemoved,
    { A program's raw access (/dev/usb, Relay.UsbRaw): no driver host;
      the program holds the grant, and the relay goes when it lets go. }
    PhaseProgram
  );

  TOutstandingRequest = record
    InUse: Boolean;
    { nil once the relay completed it itself (abandoned, past its
      deadline): a later completion is dropped. }
    Request: PIoRequest;
    RequestId: QWord;
    Operation: Word;
    Length: LongWord;
    Deadline: QWord;
    { When the cancel entry went out (0: none); CancelWaiting: one is
      owed but the ring was full. }
    CancelSentAt: QWord;
    CancelWaiting: Boolean;
    PoolSlot: LongInt;
  end;

  { An open of the class device. Told: the driver instance running now
    had OpenClient for it; ClosePending: closed, CloseClient still owed
    (the entry is free once it went). }
  TRelayClient = record
    InUse: Boolean;
    Told: Boolean;
    ClosePending: Boolean;
    Context: LongWord;
    ProcessId: QWord;
    UserId: LongWord;
  end;

  TRelayInjection = record
    CrashEverySeconds: QWord;
    { A DriverMessage* kind whose answer is dropped; 0 none. }
    HangAtMessage: LongWord;
    { The Nth request fails (ErrorIo) in the relay; 0 none. }
    RequestFailAt: QWord;
    InterruptLoseAt: QWord;
    InterruptSpuriousAt: QWord;
  end;

  TRelayCounters = record
    Submitted: QWord;
    Completed: QWord;
    Cancelled: QWord;
    Abandoned: QWord;
    Replayed: QWord;
    Violations: QWord;
    DeadlinesMissed: QWord;
    Interrupts: QWord;
  end;

  { Why the driver instance is being ended. }
  TRelayFailure = (
    FailureNone,
    FailureHostEnded,
    FailureDeadline,
    FailureRequestHang,
    FailureInterruptHang,
    FailureViolations,
    FailureReported,
    FailureNotConfined,
    FailureVersion,
    FailureStartRefused,
    FailureInjectedCrash,
    FailureRestartAsked,
    FailureDeviceGone,
    { 1.5: the IOMMU caught the device's DMA outside the buffers the
      host was given. }
    FailureDmaFault
  );

  PRelay = ^TRelay;
  TRelay = record
    Id: LongWord;
    DriverName: array[0..DriverNameLength - 1] of Char;
    LibraryName: array[0..DriverNameLength - 1] of Char;
    Identifier: array[0..DriverIdentifierLength - 1] of Char;
    DeviceName: array[0..DriverNameLength - 1] of Char;
    Device: TRelayedDevice;
    ClassDevice: PDeviceObject;
    MemoryLimit: QWord;
    { Goes up each time the record is used for another device (removed
      relays' records are used again): a class device of an earlier one
      finds it changed. }
    Incarnation: LongWord;
    { The device node it drives (0: none, the test device or a virtual
      device) and its location. }
    NodeId: QWord;
    { DriverBus*; for DriverBusUsbInterface, Usb is the interface and
      Bus the bus ring's state (Relay.BusRing). }
    BusKind: LongWord;
    Usb: TRelayUsbBackend;
    { The other bus grants' (DriverBusI2cDevice, DriverBusHidCollection). }
    BusBackend: TRelayBusBackend;
    Platform: TRelayPlatformAccess;
    { A PCI function's grant calls (DriverBusPciFunction; nil else). }
    PciGrantCall: TRelayPciGrantCall;
    { DriverGrant*: what the grant reaches (Device Manager, drivers). }
    GrantKinds: LongWord;
    Bus: Pointer;
    { The grant's stream pool and isochronous streams (Relay.UsbStreams),
      kept with the record like Bus. }
    Streams: Pointer;
    { The class it publishes (DriverClass*) and the class part's state
      (Relay.LightClass, Relay.GamepadClass). }
    ClassKind: LongWord;
    ClassState: Pointer;
    { The light's or the game controller's own state (the record is kept
      for the relay's next device, sized for the larger). }
    ClassPart: Pointer;
    { The user-mode build of a dual-mode driver. }
    DualMode: Boolean;
    { Interrupt IN endpoints whose reports run (bit: endpoint number);
      they cannot be stopped, so they outlive instances. }
    ReportsStarted: LongWord;
    { Set by Relay.Removal; the worker takes the instance down, says so
      (RemovalDone) and ends. }
    RemovalAsked: Boolean;
    RemovalDone: TEvent;
    WorkerEnded: Boolean;
    { Its interrupt to event latency path (Io.EventLatency), found at the
      first sample. }
    LatencyPath: LongInt;
    LatencyPathKnown: Boolean;
    { Its stages (Relay.Latency): the host waking, the driver
      completing, the relay taking the completion. }
    StagePaths: array[0..2] of LongInt;
    StagePathsKnown: Boolean;

    { Guards the request state below (and the submission ring, whose
      only producer the relay is). Never held while waiting. }
    Lock: TSpinLock;
    { The worker's wake-up (synchronization event). }
    Work: TEvent;

    Phase: TRelayPhase;
    PhaseDeadline: QWord;
    AwaitedKind: LongWord;
    AwaitedSequence: LongWord;
    NextSequence: LongWord;
    Generation: LongWord;
    Restarts: LongWord;
    StartAttempts: LongWord;
    FailureTimes: array[0..RecoveryLimit - 1] of QWord;
    RestartAt: QWord;
    HostProcessId: QWord;
    { PhaseProgram: the program that holds the grant, and whether the
      relay went because it let go (closed the grant or ended). }
    ProgramProcessId: QWord;
    ProgramClosed: Boolean;
    { Set by the driver service's thread. }
    HostReported: Boolean;
    HostReportStatus: LongInt;
    HostReportProcessId: QWord;

    { The relay's end of the control channel (the kernel holds it); nil
      between instances. }
    KernelEnd: PChannelEnd;
    Grant: Pointer;
    Interrupts: array[0..GrantMaximumResources - 1] of PInterruptObject;

    { The class device's rings (one queue). }
    RingSection: PSectionObject;
    RingHeader: PAbiDriverRingHeader;
    Submission: TDriverRingView;
    Completion: TDriverRingView;
    PoolPages: array[0..RelayPoolPages - 1] of PByte;
    SubmitEvent: PEventObject;
    CompleteEvent: PEventObject;
    StreamReady: Boolean;
    SubmitSignalOwed: Boolean;

    Outstanding: array[0..RelayMaximumOutstanding - 1] of TOutstandingRequest;
    PoolSlotsUsed: LongWord;
    NextSerial: QWord;
    { Requests waiting for the driver: those sent again after a restart
      first, then new ones. }
    Replay: TRequestQueue;
    Held: TRequestQueue;

    Clients: array[0..RelayMaximumClients - 1] of TRelayClient;
    NextClientContext: LongWord;

    Counters: TRelayCounters;
    RequestCount: QWord;
    ViolationTimes: array[0..ViolationLimit - 1] of QWord;
    ViolationIndex: LongWord;

    CheckFlags: LongWord;
    Injection: TRelayInjection;
    Rules: array[0..RelayRulesLength - 1] of Char;
    NextInjectedCrash: QWord;

    DriverVersion: array[0..DriverVersionLength - 1] of Char;
    RestartRecord: PByte;
    RestartRecordBytes: LongWord;
    RestartRecordVersion: array[0..DriverVersionLength - 1] of Char;
    { Failures in a row of instances given the record. }
    RecordFailures: LongWord;
    GaveRecord: Boolean;

    { The worker's buffer for the host's messages (MaximumMessageBytes). }
    ReceiveBuffer: PByte;
    LastActivity: QWord;
    PingOutstanding: Boolean;

    { Asked from outside (Relay.Admin), done by the worker. }
    RestartAsked: Boolean;
    { Set by the IOMMU's fault thread (Relay.PciDevices): the device's
      DMA faulted; the worker ends the instance. }
    DmaFaulted: Boolean;
    EnableAsked: Boolean;
    PendingFailure: TRelayFailure;
    { System suspend (Relay.SystemPower): asked by the suspend thread,
      sent by the worker; the host answered Suspend (its devices quiet)
      and is told Resume after the thaw. A host that did not answer in
      time is restarted after the resume, as the design says. }
    SuspendAsked: Boolean;
    ResumeAsked: Boolean;
    SuspendSent: Boolean;
    HostSuspended: Boolean;
    RestartAfterResume: Boolean;
    { When Suspend was sent: request deadlines, interrupt acknowledgement
      and injected crashes wait while the host is frozen, and the
      requests' deadlines move on by the time asleep at the resume. }
    SuspendedSince: QWord;

    Trace: TRelayTrace;
    { The grant's policy at work (TAbiRelayStatus): bus ring operations
      and grant calls refused, GPIO calls, ACPI evaluations and the ones
      refused, notifications delivered. }
    Refused: QWord;
    GpioCalls: QWord;
    AcpiEvaluations: QWord;
    AcpiRefused: QWord;
    Notifications: QWord;
  end;

{ The deadline of a control message of Kind under the relay's checking
  flags. }
function ScaledDeadline(Relay: PRelay; Milliseconds: QWord): QWord;

implementation

function ScaledDeadline(Relay: PRelay; Milliseconds: QWord): QWord;
begin
  if (Relay^.CheckFlags and DriverCheckTightDeadlines) <> 0 then
    Result := Milliseconds div 4
  else
    Result := Milliseconds;
end;

end.
