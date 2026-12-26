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
  The USB core: what does not depend on the host controller, as Linux's
  drivers/usb/core (hcd.c's usb_hcd and hc_driver, urb.c, message.c,
  the device and endpoint records of usb.h). A host controller driver
  (Drivers.Xhci, Drivers.Ehci) registers each controller it starts as a
  TUsbHostController with its operations table (hc_driver), and makes a
  record for each device it sets up whose first part is TUsbDevice
  (usb_device): where the device is, its descriptors, interfaces and
  nodes, its class drivers' handlers and its runtime power state. The
  rest of the record is the host controller driver's (an object
  inheriting TUsbDevice).

  Class drivers call the routines below, never a host controller
  driver: each transfer routine hands the request to the operations of
  the device's controller (usb_submit_urb, usb_control_msg,
  usb_bulk_msg, usb_set_interface's endpoint work through
  usb_hcd_alloc_bandwidth). An operation a controller does not have
  (streams on EHCI) fails as Linux's does without the hc_driver hook
  (-ENOSYS, no streams).

  Status codes: a queued transfer's Code is in xHCI's completion code
  values (1 success, 6 stall, 13 short packet, 26 stopped), which every
  host controller driver reports its outcomes in, so class drivers have
  one set of values (Linux has its -EPIPE, -EREMOTEIO...).
}
unit Drivers.UsbCore;

{$mode objfpc}

interface

uses
  Kernel.Mutex,
  Kernel.Events,
  Io.Dma,
  Io.Pci,
  Io.DeviceNodes,
  Drivers.UsbDescriptors,
  Drivers.UsbTopology,
  Drivers.UsbIsochronous;

const
  UsbMaximumTransfer = 64 * 1024;
  { A queued transfer's largest buffer. }
  UsbMaximumQueuedTransfer = 1024 * 1024;

  { Interrupt IN endpoints read over and over, per device. }
  MaximumInterruptPipes = 8;
  { Isochronous streams a device, one an endpoint, of either direction
    (a Bluetooth controller's SCO audio goes both ways at once; a UVC
    1.5 camera streams video and metadata on two IN endpoints, and may
    have a microphone besides). }
  MaximumIsochronousStreams = 4;
  { Resume and removal handlers per device (one per class driver of an
    interface, at most). }
  MaximumDeviceHandlers = 8;
  { Bulk endpoints with streams a device (uas: status, data in, data
    out), and transfers queued at once without waiting for each
    (UsbQueueBulkTransfer). }
  MaximumStreamEndpoints = 4;
  MaximumQueuedTransfers = 16;

  { The completion codes queued transfers end with (xHCI's values). }
  UsbCompletionSuccess = 1;
  UsbCompletionTransactionError = 4;
  UsbCompletionBabble = 3;
  UsbCompletionStall = 6;
  UsbCompletionShortPacket = 13;
  UsbCompletionStopped = 26;

  { A queued transfer's room for its host controller driver's state. }
  UsbQueuedTransferPrivateBytes = 256;
  { Host controllers of every kind together. }
  MaximumUsbHostControllers = 16;

type
  PUsbDevice = ^TUsbDevice;
  PPUsbDevice = ^PUsbDevice;
  PUsbHostController = ^TUsbHostController;

  { Called with each report of an interrupt IN endpoint, at dispatch
    level (it must not wait). }
  TUsbReportHandler = procedure(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
  { Called after waking from suspend to RAM, once the device has its
    address, configuration and endpoints again: the class driver's own
    setup (an interface's alternate setting, say). }
  TUsbResumeHandler = procedure(Device: PUsbDevice; Context: Pointer);
  { Called in the port watcher thread when the device was unplugged:
    its transfers fail from then on. }
  TUsbRemovalHandler = procedure(Device: PUsbDevice; Context: Pointer);

  TUsbResumeEntry = record
    Handler: TUsbResumeHandler;
    Context: Pointer;
  end;

  TUsbRemovalEntry = record
    Handler: TUsbRemovalHandler;
    Context: Pointer;
  end;

  { A bulk transfer queued without waiting for it (an URB of Linux's
    usb_submit_urb): the caller fills Address, StreamId (0 on an
    endpoint without streams), BusAddress and Length (its DMA buffer,
    in one piece, at most UsbMaximumQueuedTransfer bytes), and waits on
    it with UsbWaitQueuedTransfer; the rest is the controller's. }
  PUsbQueuedTransfer = ^TUsbQueuedTransfer;
  TUsbQueuedTransfer = record
    Address: Byte;
    StreamId: LongWord;
    BusAddress: QWord;
    Length: LongWord;
    { Signalled when it finished, was given up or the device went. }
    Done: TEvent;
    { Queued and not yet finished (changed under the controller's lock). }
    InFlight: Boolean;
    { Its completion code (UsbCompletionSuccess, a short packet, a
      stall...) and the bytes it moved. }
    Code: LongWord;
    Transferred: LongWord;
    { Private: the host controller driver's (its endpoint and TDs). }
    HostPrivate: array[0..UsbQueuedTransferPrivateBytes div 8 - 1] of QWord;
  end;

  { How a bulk transfer ended. }
  TUsbTransferStatus = (
    UsbTransferDone,
    { The endpoint stalled: the controller's side was reset; the class
      driver clears the device's side (UsbClearEndpointHalt). }
    UsbTransferStalled,
    { Timed out: taken off the endpoint (or the device failed). }
    UsbTransferTimedOut,
    { Anything else: an error, a bad endpoint, the device gone. }
    UsbTransferFailed);

  { A USB device (usb_device), the part every host controller driver
    fills. A host controller driver's record inherits it. }
  TUsbDevice = object
    { Its controller (usb_bus / usb_hcd), and the host controller
      driver's own record of that controller. }
    Host: PUsbHostController;
    Controller: Pointer;
    { The controller's handle of it: an xHCI slot ID, an EHCI device
      address (devnum). The transaction translator of a device behind a
      hub names its hub by this. }
    SlotId: LongWord;
    { The root port it is reached through. }
    PortNumber: LongWord;
    { Drivers.UsbTopology's speeds. }
    Speed: LongWord;
    { Where it is behind hubs (Drivers.UsbTopology): the hub it is on
      (nil on a root port) and that hub's port, its depth (0 on a root
      port), its route string and the transaction translator it is
      reached through. }
    Parent: PUsbDevice;
    ParentPort: LongWord;
    Depth: LongWord;
    RouteString: LongWord;
    Translator: TUsbTranslator;
    { A hub's: its state (Drivers.UsbHubs, nil for other devices), and
      what the controller was told of it (UsbConfigureHub; no ports
      until then). }
    Hub: Pointer;
    HubPortCount: LongWord;
    HubThinkTime: LongWord;
    HubIsMultipleTranslator: Boolean;
    DeviceDescriptor: array[0..17] of Byte;
    { The whole configuration descriptor, interfaces and endpoints. }
    Configuration: PByte;
    ConfigurationLength: LongWord;
    { Its interfaces (Drivers.UsbDescriptors), and the name of the class
      driver that took each (nil: none). }
    Interfaces: TUsbConfigurationInfo;
    InterfaceDrivers: array[0..MaximumUsbInterfaces - 1] of PChar;
    { An interface claimed along with another (UsbClaimInterface): that
      one's index + 1 (0: none). It goes with that one's driver. }
    InterfaceClaimedBy: array[0..MaximumUsbInterfaces - 1] of Byte;
    { The class driver being offered an interface (UsbClaimInterface
      claims more for it) and that interface's node (where the probe
      keeps its record: UsbSetInterfaceContext). }
    ProbingDriver: PChar;
    ProbingNode: PDeviceNode;
    { Its device node and its interfaces' (Drivers.UsbBus): made as its
      interfaces are bound, removed when it is taken away (nil then, and
      when the node list had no room). Guarded by the port lock. }
    Node: PDeviceNode;
    InterfaceNodes: array[0..MaximumUsbInterfaces - 1] of PDeviceNode;
    { The default control endpoint's packet size (bMaxPacketSize0 as
      the speed means it). }
    ControlPacketSize: Word;
    { The configuration chosen (bConfigurationValue). }
    ConfigurationValue: Byte;
    ResumeHandlers: array[0..MaximumDeviceHandlers - 1] of TUsbResumeEntry;
    ResumeHandlerCount: Integer;
    { Its interfaces are being offered to the class drivers. }
    IsBinding: Boolean;
    { Unplugged: every transfer fails. }
    IsGone: Boolean;
    { Transfers waited for that timed out with none finished between:
      the request watchdog's count. }
    TimeoutsInRow: LongWord;
    { Its class drivers were told it went (only once). }
    IsTakenAway: Boolean;
    { UsbEnumerateDeviceAgain asked for it: the port watcher takes it
      away and sets it up afresh, as if unplugged and plugged in. }
    EnumerateAgain: Boolean;
    { Taken away by a stop (its controller's, or its hub's for a stop
      of what is behind it): its nodes are kept for the device found
      again (Drivers.UsbBus), and its record is freed, since every
      driver of it stopped and let go of it. }
    KeepsNodes: Boolean;
    RemovalHandlers: array[0..MaximumDeviceHandlers - 1] of TUsbRemovalEntry;
    RemovalHandlerCount: Integer;
    { Runtime power (Drivers.UsbPower): Linux's usb_device quirks
      (Drivers.UsbQuirks), each interface driver's needs_remote_wakeup,
      whether its port is suspended (U3, or a hub port's suspend
      feature: port_is_suspended) and its remote wakeup armed
      (do_remote_wakeup); its interrupt and bulk IN pipes stopped while
      it is suspended (no read is queued); set up again in place while
      suspended at runtime (its controller lost its state), so its
      resume has no port to resume. }
    Quirks: LongWord;
    InterfaceNeedsRemoteWakeup: array[0..MaximumUsbInterfaces - 1] of Boolean;
    PortSuspended: Boolean;
    DoRemoteWakeup: Boolean;
    PipesPaused: Boolean;
    ResetResumed: Boolean;
  end;

  { Visiting the devices (VisitUsbDevices): False stops the visit. }
  TUsbDeviceVisitor = function(Device: PUsbDevice; ControllerNumber: LongWord; ControllerPci: PPciDevice;
    Context: Pointer): Boolean;

  { A host controller driver's operations (Linux's hc_driver, with the
    root hub's and hub.c's port work a controller does its own way).
    Each takes the device (or controller) the core routine of the same
    name was called with; nil entries are operations the controller
    does not have. }
  PUsbHostControllerOperations = ^TUsbHostControllerOperations;
  TUsbHostControllerOperations = record
    { Transfers (urb_enqueue, usb_control_msg, usb_bulk_msg). }
    ControlTransfer: function(Device: PUsbDevice; RequestType, Request: Byte; Value, Index: Word;
      Buffer: Pointer; Length: Word): Boolean;
    BulkTransfer: function(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
      out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
    InterruptOutTransfer: function(Device: PUsbDevice; Address: Byte; Buffer: Pointer;
      Length: LongWord): TUsbTransferStatus;
    { Endpoints (add_endpoint, check_bandwidth, endpoint_reset). }
    OpenBulkEndpoints: function(Device: PUsbDevice; InAddress, OutAddress: Byte;
      InMaximumPacket, OutMaximumPacket: Word): Boolean;
    OpenBulkOut: function(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
    OpenBulkIn: function(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
    OpenInterruptOut: function(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
    ClearEndpointHalt: function(Device: PUsbDevice; Address: Byte): Boolean;
    DisableInterface: procedure(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
    { Repeating reads. }
    StartInterruptIn: function(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
      Handler: TUsbReportHandler; Context: Pointer): Boolean;
    StartBulkIn: function(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
      Handler: TUsbReportHandler; Context: Pointer): Boolean;
    HoldReports: procedure(Device: PUsbDevice; Address: Byte);
    ReleaseReports: procedure(Device: PUsbDevice; Address: Byte);
    { Isochronous streams. }
    OpenIsochronousOut: function(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
      Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
    OpenIsochronousIn: function(Device: PUsbDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
      Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
    CloseIsochronous: procedure(Device: PUsbDevice);
    CloseIsochronousEndpoint: procedure(Device: PUsbDevice; Address: Byte);
    StartIsochronous: procedure(Device: PUsbDevice);
    StopIsochronous: procedure(Device: PUsbDevice);
    { One stream's start and stop (nil: the whole device's are used). }
    StartIsochronousEndpoint: procedure(Device: PUsbDevice; Address: Byte);
    StopIsochronousEndpoint: procedure(Device: PUsbDevice; Address: Byte);
    DeviceStreamsOpen: function(Device: PUsbDevice): Boolean;
    { get_frame_number. }
    CurrentFrame: function(Device: PUsbDevice): LongWord;
    { Bulk streams and queued transfers (alloc_streams, free_streams,
      urb_enqueue, urb_dequeue). }
    DeviceCanDoStreams: function(Device: PUsbDevice): Boolean;
    AllocateStreams: function(Device: PUsbDevice; const Addresses: array of Byte;
      const EndpointStreams: array of LongWord; Count: Integer; Wanted: LongWord): LongInt;
    FreeStreams: procedure(Device: PUsbDevice; const Addresses: array of Byte; Count: Integer);
    QueueBulkTransfer: function(Device: PUsbDevice; Transfer: PUsbQueuedTransfer): Boolean;
    WaitQueuedTransfer: function(Device: PUsbDevice; Transfer: PUsbQueuedTransfer;
      TimeoutMilliseconds: LongWord): Boolean;
    CancelQueuedTransfer: procedure(Device: PUsbDevice; Transfer: PUsbQueuedTransfer);
    { Hubs and enumeration (hub.c's hub_port_init with alloc_dev,
      address_device, update_hub_device, reset_device). }
    EnumerateHubDevice: function(Hub: PUsbDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
    ConfigureHub: function(Device: PUsbDevice; PortCount, ThinkTime: LongWord;
      IsMultipleTranslator: Boolean): Boolean;
    ResetDevice: function(Device: PUsbDevice): Boolean;
    TakeDeviceAway: procedure(Device: PUsbDevice; What: PChar);
    EnumerateDeviceAgain: procedure(Device: PUsbDevice);
    WakePortWatcher: procedure(Device: PUsbDevice);
    { Runtime power (bus_suspend, bus_resume and the root hub's port
      suspend). }
    PauseDevicePipes: procedure(Device: PUsbDevice);
    ResumeDevicePipes: procedure(Device: PUsbDevice);
    SuspendRootPort: function(Device: PUsbDevice): Boolean;
    ResumeRootPort: function(Device: PUsbDevice): Boolean;
    RootPortLinkState: function(Device: PUsbDevice): LongWord;
    ControllerSuspendedAtRuntime: function(Device: PUsbDevice): Boolean;
    { The controller's own: its devices visited under its port lock (False
      if Visit stopped the visit), its ports written to the log, its port
      watcher started. }
    VisitDevices: function(Host: PUsbHostController; Visit: TUsbDeviceVisitor; Context: Pointer): Boolean;
    WritePortSummary: procedure(Host: PUsbHostController);
    StartPortWatcher: procedure(Host: PUsbHostController);
  end;

  { A host controller (usb_hcd with its usb_bus): the host controller
    driver's record holds it, the kernel's, for as long as the kernel
    runs (a stopped controller keeps its number). }
  TUsbHostController = record
    Operations: PUsbHostControllerOperations;
    { The host controller driver's record of the controller. }
    Driver: Pointer;
    { "xHCI", "EHCI". }
    Kind: PChar;
    { Its number in device locations ("Port 1-2"), from 1, given by
      NewUsbControllerNumber (usb_register_bus's busnum). }
    Number: LongWord;
    { Its PCI function (nil for a platform controller), its node, what
      its DMA reaches. }
    Pci: PPciDevice;
    Node: PDeviceNode;
    Dma: TDmaAttributes;
    { Running (started and not stopped). }
    IsRunning: Boolean;
    { What the port watcher holds while it sets devices up and takes
      them away (hub_event's usb_lock_device of the root hub). }
    PortLock: TMutex;
  end;

{ --- For host controller drivers -------------------------------------------- }

{ The next controller number (usb_register_bus). }
function NewUsbControllerNumber: LongWord;
{ Lists Host (once; its Operations, Driver, Kind and port lock set):
  the core's visits, summaries and port watchers reach it. False if
  MaximumUsbHostControllers are listed. }
function RegisterUsbHostController(Host: PUsbHostController): Boolean;
{ A device was set up or taken away (UsbDeviceGeneration). }
procedure NoteUsbDevicesChanged;
{ A runtime resume found a controller's state lost. }
procedure NoteUsbControllerLostState;
{ Records where Device (of its speed) is: on root port Port (Hub nil)
  or on port Port of Hub, with its depth, route string and translator.
  False if a route string cannot name it (too deep, or a hub port above
  15). }
function UsbPlaceDevice(Device: PUsbDevice; Hub: PUsbDevice; Port: LongWord): Boolean;
{ GET_DESCRIPTOR of type DescriptorType (index 0) into Buffer. }
function UsbGetDescriptor(Device: PUsbDevice; DescriptorType: Byte; Buffer: Pointer; Length: Word): Boolean;
{ usb_string: string descriptor Index (iManufacturer, iProduct,
  iSerialNumber...) in the device's first language (usb_get_langid),
  as UTF-8 in Text (Capacity bytes, ended by a zero). False if Index is
  0 or the device gave none (Text is empty then). Passive level. }
function UsbString(Device: PUsbDevice; Index: Byte; Text: PChar; Capacity: LongWord): Boolean;
{ Chooses the configuration as usb_choose_configuration does
  (ChooseUsbConfiguration: the first for most devices, a class one
  over a first RNDIS one), or the one the kernel option
  usbconfig=VVVV:PPPP:N names for this vendor and product (what writing
  bConfigurationValue in Linux's sysfs does); reads its configuration
  descriptor (all of it, the controller's node's memory) and sets it
  (usb_set_configuration). }
function UsbChooseConfiguration(Device: PUsbDevice): Boolean;
{ The device's setup line: "usb: Port 1-2: device 0627:0001, full
  speed, control packets of 8 bytes". }
procedure WriteUsbDeviceSetUp(Device: PUsbDevice);
{ "Port 1-2" for root port PortNumber of Host. }
procedure WriteUsbRootPortLocation(Host: PUsbHostController; PortNumber: LongWord);
{ The device went (the host controller driver took a hub's devices away
  first and made its transfers fail): its class drivers are told and its
  nodes removed, or (KeepsNodes, a stop) its nodes kept
  for the device found again. The host controller driver has made its
  transfers fail before and frees its memory after. Port watcher
  thread, under the port lock. }
procedure UsbTellDeviceGone(Device: PUsbDevice; What: PChar);
{ A device record taken away by a stop, every driver of it stopped: its
  configuration descriptor and the record itself. }
procedure FreeKeptUsbDeviceRecord(Device: PUsbDevice);

{ --- For class drivers --------------------------------------------------------- }

{ A control transfer on endpoint 0: the setup packet's fields, and Length
  bytes of data from or to Buffer (direction from RequestType). }
function UsbControlTransfer(Device: PUsbDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
{ Makes the bulk endpoints InAddress (80h set) and OutAddress usable.
  False if either is not a valid endpoint or already open. }
function UsbOpenBulkEndpoints(Device: PUsbDevice; InAddress, OutAddress: Byte;
  InMaximumPacket, OutMaximumPacket: Word): Boolean;
{ Makes the bulk OUT endpoint Address alone usable (its IN partner read
  by UsbStartBulkIn). }
function UsbOpenBulkOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
{ Makes the bulk IN endpoint Address alone usable (a camera streaming
  by bulk transfers, through a user-mode driver's grant). }
function UsbOpenBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
{ Starts reading the interrupt IN endpoint Address (Interval as in its
  endpoint descriptor) over and over; Handler gets every report. Each
  interface may have its own (up to MaximumInterruptPipes a device). }
function UsbStartInterruptIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
{ Starts reading the bulk IN endpoint Address over and over, as an
  interrupt pipe is read: each transfer of up to Length bytes (at most
  UsbMaximumTransfer; it ends early at a short packet) goes to Handler. For a class
  driver whose device sends on a bulk endpoint whenever it likes (a
  Bluetooth controller's ACL data). Counts among the device's
  MaximumInterruptPipes. }
function UsbStartBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
{ Called by a report handler (UsbStartInterruptIn, UsbStartBulkIn) of
  endpoint Address, inside the handler: no next read is queued after
  this report, so nothing more comes until UsbReleaseReports (a bulk
  stream whose taker has no room: the device holds the data, nothing is
  lost). }
procedure UsbHoldReports(Device: PUsbDevice; Address: Byte);
{ Queues the next read of a pipe held (any level up to dispatch, never
  inside its handler); nothing if it is not held. }
procedure UsbReleaseReports(Device: PUsbDevice; Address: Byte);
{ Makes the isochronous OUT endpoint Address (Interval as in its
  endpoint descriptor) usable for a stream fed by Routines. A stream an
  endpoint, up to MaximumIsochronousStreams a device. MaximumPacket is
  the descriptor's wMaxPacketSize as it is (bits 11-12 a high speed
  endpoint's extra transactions). Up to Limit packets are kept queued
  (at most MaximumIsochronousPackets); every InterruptEvery'th
  interrupts. }
function UsbOpenIsochronousOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  const Routines: TIsochronousRoutines; Context: Pointer; Limit: Integer = PacketsInFlight;
  InterruptEvery: Integer = 1): Boolean;
{ Makes the isochronous IN endpoint Address usable for a stream whose
  packets Routines supply (each a single piece of shared DMA memory).
  RawMaximumPacket is the endpoint descriptor's wMaxPacketSize as it is
  (bits 11-12: a high speed endpoint's extra transactions), which tells
  apart alternate settings of the same endpoint. Up to Limit packets
  are kept queued; every InterruptEvery'th interrupts. False if the
  controller refuses it (not enough bandwidth, say), or a stream is
  open on Address already or MaximumIsochronousStreams are. }
function UsbOpenIsochronousIn(Device: PUsbDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
{ Closes the device's isochronous streams: each endpoint stopped, every
  packet in flight finished as stopped, the endpoint dropped and its
  memory freed. Waits for the controller: not at dispatch level. }
procedure UsbCloseIsochronous(Device: PUsbDevice);
{ Closes only the isochronous stream on endpoint Address (if one is
  open there), as UsbCloseIsochronous does. Not at dispatch level. }
procedure UsbCloseIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
{ The bus's frame number now (1 ms frames, 11 bits). Any level. }
function UsbCurrentFrame(Device: PUsbDevice): LongWord;
{ The DMA attributes of the device's controller: what a class driver
  allocates the memory of its isochronous IN packets with (DmaShared). }
function UsbDeviceDma(Device: PUsbDevice): PDmaAttributes;
{ Starts and stops queueing the streams' packets (callable at dispatch
  level). }
procedure UsbStartIsochronous(Device: PUsbDevice);
procedure UsbStopIsochronous(Device: PUsbDevice);
{ The same for the stream on endpoint Address alone (another driver's
  streams on the device, a camera's beside its microphone's, go on). }
procedure UsbStartIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
procedure UsbStopIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
{ A class driver's part of setting the device up after waking (each
  driver of an interface adds its own; they run in the order added). }
procedure UsbAddResumeHandler(Device: PUsbDevice; Handler: TUsbResumeHandler; Context: Pointer);
{ What a class driver does when the device is unplugged. }
procedure UsbAddRemovalHandler(Device: PUsbDevice; Handler: TUsbRemovalHandler; Context: Pointer);
{ Takes back a class driver's resume and removal handlers whose context
  is Context (its driver stops: Drivers.UsbInterfaces). }
procedure UsbRemoveHandlers(Device: PUsbDevice; Context: Pointer);
{ Closes every endpoint of the interface (any of its settings), as
  Linux's usb_disable_interface with usb_hcd_alloc_bandwidth: its
  interrupt and bulk IN pipes stop, an isochronous stream on one of
  them is finished as stopped, each endpoint is dropped and its memory
  freed. The device and its other interfaces go on. For an interface
  driver's stop, after its transfers ended (a transfer still waited for
  on one of them fails). Passive level. }
procedure UsbDisableInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
{ The controller's port lock (what the port watcher holds while it
  sets devices up and takes them away): for a hub driver's stop, which
  takes the devices behind its hub away. }
procedure UsbAcquirePortLock(Device: PUsbDevice);
procedure UsbReleasePortLock(Device: PUsbDevice);
{ How many controllers of every kind run (the port watchers are needed
  if any). }
function UsbHostControllerCount: Integer;

{ Calls Visit for every device set up on every controller, each
  controller's under its port lock, so that no device of it comes or
  goes meanwhile (the hardware report, Drivers.UsbReport). At passive
  level, never inside a log message. }
procedure VisitUsbDevices(Visit: TUsbDeviceVisitor; Context: Pointer);
{ Goes up each time a device is set up or taken away. }
function UsbDeviceGeneration: QWord;
{ The device node of the device's controller (nil for a platform
  controller, which has none yet) and the controller's number ("1" of
  "1-2.4"). }
function UsbControllerNode(Device: PUsbDevice): PDeviceNode;
function UsbControllerNumber(Device: PUsbDevice): LongWord;
{ The PCI function of the device's controller (nil for one that is not
  on PCI): where its ACPI companion is found. }
function UsbControllerPci(Device: PUsbDevice): PPciDevice;

{ For the hub driver (Drivers.UsbHubs). Sets up the device of speed
  Speed on port Port of the hub Hub (the port reset): its address,
  descriptors, configuration and class drivers, as for a device on a
  root port. Place gets the device before the class drivers see it.
  False if it could not be set up (everything given back). }
function UsbEnumerateHubDevice(Hub: PUsbDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
{ Tells the controller that Device is a hub with PortCount ports (its
  TT think time and whether it uses multiple TTs, for a high speed hub). }
function UsbConfigureHub(Device: PUsbDevice; PortCount, ThinkTime: LongWord; IsMultipleTranslator: Boolean): Boolean;
{ Resets the device on its port and sets it up again in place, keeping
  its record, configuration and open endpoints, as Linux's
  usb_reset_device: for a class driver whose device stopped answering.
  Its resume handlers are not run (the caller does its own part). Waits
  for the port watcher (giving up if the device goes meanwhile); a
  transfer of the device still waited for fails. False if it could not
  be set up again: it is then failed, and the port watcher takes it
  away. PassiveLevel; not from a removal handler. }
function UsbResetDevice(Device: PUsbDevice): Boolean;
{ The device went (unplugged from its hub, or its hub went): the devices
  behind it first if it is a hub, then its controller's side, then its
  class drivers are told. Port watcher thread. }
procedure UsbTakeDeviceAway(Device: PUsbDevice; What: PChar);
{ Asks the port watcher to take the device away and set it up afresh
  (its interfaces offered to the drivers again), as if it were
  unplugged and plugged in. Any level below dispatch; does not wait. }
procedure UsbEnumerateDeviceAgain(Device: PUsbDevice);
{ Wakes the port watcher of the device's controller (callable at
  dispatch level): a hub's port changed. }
procedure UsbWakePortWatcher(Device: PUsbDevice);

{ --- Runtime power, the device's side (Drivers.UsbPower) ------------------- }

{ The device's interrupt and bulk IN pipes stopped for its suspend
  (Linux's usb_hcd_flush_endpoint), and no read is queued until
  UsbResumeDevicePipes queues each again. Passive level. }
procedure UsbPauseDevicePipes(Device: PUsbDevice);
procedure UsbResumeDevicePipes(Device: PUsbDevice);
{ A device on a root port: its port suspended, and resumed with the
  resume signaling and recovery times of usb_port_resume. The resume
  answers whether the device is still there afterwards, connected and
  enabled (check_port_resume_type). Passive level. }
function UsbSuspendRootPort(Device: PUsbDevice): Boolean;
function UsbResumeRootPort(Device: PUsbDevice): Boolean;
{ Whether one of the device's isochronous streams is open. }
function UsbDeviceStreamsOpen(Device: PUsbDevice): Boolean;
{ For the runtime power test: the link state of the root port of a
  device on one (xHCI's PORTSC PLS: 0 U0, 3 U3), $FF if the device is
  behind a hub, its controller is suspended at runtime or says nothing
  of link states. }
function UsbRootPortLinkState(Device: PUsbDevice): LongWord;
{ Whether the device's controller is suspended at runtime. }
function UsbControllerSuspendedAtRuntime(Device: PUsbDevice): Boolean;
{ How many runtime resumes found a controller's state lost (and set it
  up again), every controller together. }
function UsbControllerLostStateCount: LongInt;
{ Each running controller's port watcher thread is started (at boot,
  once the system threads may run; a controller started after that
  starts its own: UsbPortWatchersMayRun). }
procedure StartUsbPortWatchers;
function UsbPortWatchersMayRun: Boolean;
{ Writes where the device is, "Port 1-2" (controller 1, root port 2) or
  "Port 1-2.4.1" behind hubs. }
procedure WriteUsbDeviceLocation(Device: PUsbDevice);
{ The same as text in Text (Capacity bytes, ended by a zero; cut short
  if it does not fit). }
procedure FormatUsbDeviceLocation(Device: PUsbDevice; Text: PChar; Capacity: LongWord);
{ The same for port Port of the hub Hub. }
procedure WriteUsbPortLocation(Hub: PUsbDevice; Port: LongWord);
{ Its vendor and product, speed and the class drivers of its interfaces,
  for summaries: " device 0781:5581, high speed, usb-storage". }
procedure WriteUsbDeviceIdentity(Device: PUsbDevice);
{ Writes every controller, its ports with something on them (or in an
  odd state) and the device on each, to the log: what a photograph of
  the screen needs when a USB disk was not found. }
procedure WriteUsbPortSummary;
{ Moves up to Length (at most UsbMaximumTransfer) bytes on the bulk
  endpoint EndpointAddress (opened with UsbOpenBulkEndpoints; Length 0
  on an OUT endpoint: a zero length packet);
  Transferred says how many moved. TimeoutMilliseconds: how long it may
  take before it is given up (0: the controller's usual 5 s; a driver
  ported from Linux passes usb_bulk_msg's timeout). }
function UsbBulkTransfer(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord = 0): TUsbTransferStatus;
{ CLEAR_FEATURE(ENDPOINT_HALT) on the device's endpoint Address: after
  a stall, what makes the device take transfers on it again (and the
  controller's side of it starts afresh, usb_reset_endpoint). }
function UsbClearEndpointHalt(Device: PUsbDevice; Address: Byte): Boolean;
{ Makes the interrupt OUT endpoint Address (Interval as in its endpoint
  descriptor) usable: game controllers take their rumble, lights and
  handshakes there. False if it is no OUT endpoint or already open. }
function UsbOpenInterruptOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
{ Sends Length bytes (at most UsbMaximumTransfer) on the interrupt OUT
  endpoint Address (opened with UsbOpenInterruptOut), waiting until they
  went. Passive level. }
function UsbInterruptOutTransfer(Device: PUsbDevice; Address: Byte; Buffer: Pointer;
  Length: LongWord): TUsbTransferStatus;

{ --- Streams and queued transfers (Linux's usb_alloc_streams,
  usb_submit_urb) --- }

{ The device is on a SuperSpeed link of a controller that can do streams
  (hcd->can_do_streams). }
function UsbDeviceCanDoStreams(Device: PUsbDevice): Boolean;
{ Gives the open bulk endpoints Addresses (Count of them, each with the
  streams its SuperSpeed companion allows in EndpointStreams) Wanted
  stream IDs each, fewer if an endpoint or the controller allows fewer.
  Returns the stream IDs a driver may use (1 to the result), or a
  negative number if streams could not be set up (none of the endpoints
  changed then). Passive level; no transfer may be queued on the
  endpoints. }
function UsbAllocateStreams(Device: PUsbDevice; const Addresses: array of Byte;
  const EndpointStreams: array of LongWord; Count: Integer; Wanted: LongWord): LongInt;
{ Takes the endpoints' streams away again. Nothing happens for an
  endpoint without streams. }
procedure UsbFreeStreams(Device: PUsbDevice; const Addresses: array of Byte; Count: Integer);
{ Queues Transfer (filled as its record says). False if the endpoint is
  not an open bulk one, the stream is not set up, the buffer is too
  large or the device went; Transfer is not in flight then. Passive or
  dispatch level. }
function UsbQueueBulkTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer): Boolean;
{ Waits up to TimeoutMilliseconds (0: for ever) for Transfer. True if
  it finished (its Code and Transferred say how); a transfer that
  halted its endpoint has had the controller's side of the endpoint
  reset. False if it is still in flight: the caller gives it up with
  UsbCancelQueuedTransfer. Passive level. }
function UsbWaitQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer;
  TimeoutMilliseconds: LongWord): Boolean;
{ Takes Transfer off its endpoint if it is still in flight (usb_kill_urb);
  it ends with Code UsbCompletionStopped unless it finished meanwhile.
  Passive level. }
procedure UsbCancelQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer);
{ How a finished queued transfer ended: done (a short packet too: its
  Transferred says how much), stalled, or failed. }
function UsbQueuedTransferStatus(const Transfer: TUsbQueuedTransfer): TUsbTransferStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Options,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
  Drivers.UsbBus,
  Drivers.UsbVendorConfigurations,
  Debug.Output;

type
  TUsbConfigurationHeader = record
    Bytes: array[0..8] of Byte;
    TotalLength: Word;
  end;

var
  HostControllers: array[0..MaximumUsbHostControllers - 1] of PUsbHostController;
  HostControllerCount: Integer;
  LastControllerNumber: LongWord;
  DeviceGeneration: Int64 = 0;
  LostStateResumes: LongInt = 0;
  WatchersMayRun: Boolean;

{ --- For host controller drivers -------------------------------------------- }

function NewUsbControllerNumber: LongWord;
begin
  Inc(LastControllerNumber);
  Result := LastControllerNumber;
end;

function RegisterUsbHostController(Host: PUsbHostController): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to HostControllerCount - 1 do
    if HostControllers[Index] = Host then
      Exit(True);
  if HostControllerCount >= MaximumUsbHostControllers then
    Exit(False);
  HostControllers[HostControllerCount] := Host;
  Inc(HostControllerCount);
  Result := True;
end;

procedure NoteUsbDevicesChanged;
begin
  AtomicIncrement(DeviceGeneration);
end;

procedure NoteUsbControllerLostState;
begin
  Inc(LostStateResumes);
end;

function UsbPlaceDevice(Device: PUsbDevice; Hub: PUsbDevice; Port: LongWord): Boolean;
begin
  Device^.Parent := Hub;
  if Hub = nil then
  begin
    Device^.PortNumber := Port;
    Device^.ParentPort := 0;
    Device^.Depth := 0;
    Device^.RouteString := 0;
    UsbChildTranslator(Device^.Speed, 0, 0, 0, False, Device^.Translator, Device^.Translator);
    Exit(True);
  end;
  Device^.PortNumber := Hub^.PortNumber;
  Device^.ParentPort := Port;
  Device^.Depth := Hub^.Depth + 1;
  Result := UsbChildRouteString(Hub^.RouteString, Hub^.Depth, Port, Device^.RouteString);
  UsbChildTranslator(Device^.Speed, Hub^.Speed, Hub^.SlotId, Port, Hub^.HubIsMultipleTranslator,
    Hub^.Translator, Device^.Translator);
end;

function UsbGetDescriptor(Device: PUsbDevice; DescriptorType: Byte; Buffer: Pointer; Length: Word): Boolean;
const
  RequestGetDescriptor = 6;
begin
  Result := UsbControlTransfer(Device, $80, RequestGetDescriptor, Word(DescriptorType) shl 8, 0, Buffer, Length);
end;

{ usb_string: the string descriptor Index in the device's first
  language, as UTF-8. False if there is none. }
function UsbString(Device: PUsbDevice; Index: Byte; Text: PChar; Capacity: LongWord): Boolean;
const
  RequestGetDescriptor = 6;
  UsbDescriptorString = 3;
var
  Buffer: array[0..255] of Byte;
  Language: Word;
  Position: LongWord;
  Output: LongWord;
  Character: Word;
begin
  Result := False;
  Text[0] := #0;
  if (Index = 0) or (Capacity < 2) then
    Exit;
  ZeroMemory(@Buffer, SizeOf(Buffer));
  if not UsbControlTransfer(Device, $80, RequestGetDescriptor, Word(UsbDescriptorString) shl 8, 0,
       @Buffer[0], 255) then
    Exit;
  { usb_get_langid: no language given, English (0409h). }
  if (Buffer[0] < 4) or (Buffer[1] <> UsbDescriptorString) then
    Language := $0409
  else
    Language := Buffer[2] or (Word(Buffer[3]) shl 8);
  ZeroMemory(@Buffer, SizeOf(Buffer));
  if not UsbControlTransfer(Device, $80, RequestGetDescriptor, (Word(UsbDescriptorString) shl 8) or
       Index, Language, @Buffer[0], 255) or (Buffer[0] < 2) or (Buffer[1] <> UsbDescriptorString) then
    Exit;
  Position := 2;
  Output := 0;
  while (Position + 1 < Buffer[0]) do
  begin
    Character := Buffer[Position] or (Word(Buffer[Position + 1]) shl 8);
    Inc(Position, 2);
    if Character < $80 then
    begin
      if Output + 1 >= Capacity then
        Break;
      Text[Output] := Char(Character);
      Inc(Output);
    end
    else if Character < $800 then
    begin
      if Output + 2 >= Capacity then
        Break;
      Text[Output] := Char($C0 or (Character shr 6));
      Text[Output + 1] := Char($80 or (Character and $3F));
      Inc(Output, 2);
    end
    else
    begin
      if Output + 3 >= Capacity then
        Break;
      Text[Output] := Char($E0 or (Character shr 12));
      Text[Output + 1] := Char($80 or ((Character shr 6) and $3F));
      Text[Output + 2] := Char($80 or (Character and $3F));
      Inc(Output, 3);
    end;
  end;
  Text[Output] := #0;
  Result := Output > 0;
end;

{ usbconfig=VVVV:PPPP:N for this device: N, else 0. }
function ConfigurationAsked(Device: PUsbDevice): Byte;
var
  Text: array[0..31] of Char;
  Position, Field: Integer;
  Values: array[0..2] of LongWord;
  Digit: LongWord;
begin
  Result := 0;
  if not GetKernelOptionValue('usbconfig', @Text[0], SizeOf(Text)) then
    Exit;
  Values[0] := 0;
  Values[1] := 0;
  Values[2] := 0;
  Field := 0;
  Position := 0;
  while (Text[Position] <> #0) and (Position < High(Text)) do
  begin
    case Text[Position] of
      '0'..'9': Digit := Ord(Text[Position]) - Ord('0');
      'a'..'f': Digit := Ord(Text[Position]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Text[Position]) - Ord('A') + 10;
      ':':
        begin
          Inc(Field);
          if Field > 2 then
            Exit;
          Inc(Position);
          Continue;
        end;
    else
      Exit;
    end;
    if (Field = 2) and (Digit > 9) then
      Exit;
    if Field = 2 then
      Values[2] := Values[2] * 10 + Digit
    else
      Values[Field] := Values[Field] * 16 + Digit;
    Inc(Position);
  end;
  if (Field = 2) and (Values[0] = (Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8))) and
     (Values[1] = (Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8))) and
     (Values[2] <= 255) then
    Result := Values[2];
end;

{ rtl8152_cfgselector_choose_configuration's condition: a device of
  r8152's table whose chip version (__rtl_get_hw_ver, three tries) the
  driver knows. }
function VendorModeKnown(Device: PUsbDevice): Boolean;
var
  Value: array[0..3] of Byte;
  Attempt: Integer;
begin
  Result := False;
  if not RealtekEthernetListed(Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8),
    Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8)) then
    Exit;
  for Attempt := 1 to RealtekVersionTries do
    if UsbControlTransfer(Device, RealtekReadRequestType, RealtekReadRequest, RealtekTcr0Address, RealtekMcuTypePla,
      @Value[0], 4) then
      Exit(RealtekEthernetVersion(Value[0] or (LongWord(Value[1]) shl 8) or (LongWord(Value[2]) shl 16) or
        (LongWord(Value[3]) shl 24)) <> 0);
end;

{ GET_DESCRIPTOR of configuration Index: its header and whole length. }
function ReadConfigurationHeader(Device: PUsbDevice; Index: Byte; out Header: TUsbConfigurationHeader): Boolean;
const
  RequestGetDescriptor = 6;
begin
  Result := UsbControlTransfer(Device, $80, RequestGetDescriptor, (Word(UsbDescriptorConfiguration) shl 8) or Index,
    0, @Header.Bytes[0], 9) and (Header.Bytes[1] = UsbDescriptorConfiguration);
  if Result then
    Header.TotalLength := Header.Bytes[2] or (Word(Header.Bytes[3]) shl 8);
  Result := Result and (Header.TotalLength >= 9);
end;

{ The first interface descriptor of configuration Index (read whole
  into the heap for the look). }
procedure ReadConfigurationChoice(Device: PUsbDevice; Index: Byte; out Choice: TUsbConfigurationChoice);
const
  RequestGetDescriptor = 6;
var
  Header: TUsbConfigurationHeader;
  Data: PByte;
  Position: LongWord;
begin
  ZeroMemory(@Choice, SizeOf(Choice));
  if not ReadConfigurationHeader(Device, Index, Header) then
    Exit;
  Choice.Value := Header.Bytes[5];
  Data := PByte(AllocateKernelMemory(Header.TotalLength));
  if Data = nil then
    Exit;
  if UsbControlTransfer(Device, $80, RequestGetDescriptor, (Word(UsbDescriptorConfiguration) shl 8) or Index, 0,
    Data, Header.TotalLength) then
  begin
    Position := 0;
    while Position + 2 <= Header.TotalLength do
    begin
      if Data[Position] < 2 then
        Break;
      if (Data[Position + 1] = UsbDescriptorInterface) and (Data[Position] >= 9) and
         (Position + 9 <= Header.TotalLength) and (Data[Position + 3] = 0) then
      begin
        Choice.HasInterface := True;
        Choice.InterfaceClass := Data[Position + 5];
        Choice.Subclass := Data[Position + 6];
        Choice.Protocol := Data[Position + 7];
        Break;
      end;
      Inc(Position, Data[Position]);
    end;
  end;
  FreeKernelMemory(Data);
end;

function UsbChooseConfiguration(Device: PUsbDevice): Boolean;
const
  RequestSetConfiguration = 9;
var
  Header: TUsbConfigurationHeader;
  Choices: array[0..MaximumUsbConfigurations - 1] of TUsbConfigurationChoice;
  Count, Index, Chosen, Vendor: Integer;
  Asked: Byte;
begin
  Result := False;
  Count := Device^.DeviceDescriptor[17];
  if Count > MaximumUsbConfigurations then
    Count := MaximumUsbConfigurations;
  Chosen := 0;
  if Count > 1 then
  begin
    for Index := 0 to Count - 1 do
      ReadConfigurationChoice(Device, Index, Choices[Index]);
    Chosen := ChooseUsbConfiguration(Device^.DeviceDescriptor[4], Choices, Count);
    if VendorModeKnown(Device) then
    begin
      Vendor := ChooseVendorConfiguration(Choices, Count);
      if Vendor >= 0 then
        Chosen := Vendor;
    end;
    Asked := ConfigurationAsked(Device);
    if Asked <> 0 then
      for Index := 0 to Count - 1 do
        if Choices[Index].Value = Asked then
          Chosen := Index;
    if Chosen < 0 then
      Chosen := 0;
  end;
  if not ReadConfigurationHeader(Device, Chosen, Header) then
    Exit;
  { Freed with the device if anything fails from here on. }
  Device^.Configuration := PByte(AllocateKernelMemory(Header.TotalLength));
  if (Device^.Configuration <> nil) and (Device^.Host^.Node <> nil) then
    SetKernelMemoryOwner(Device^.Configuration, Device^.Host^.Node^.Id);
  if (Device^.Configuration = nil) or
     not UsbControlTransfer(Device, $80, 6, (Word(UsbDescriptorConfiguration) shl 8) or Chosen, 0,
       Device^.Configuration, Header.TotalLength) then
    Exit;
  Device^.ConfigurationLength := Header.TotalLength;
  Device^.ConfigurationValue := Header.Bytes[5];
  Result := UsbControlTransfer(Device, 0, RequestSetConfiguration, Header.Bytes[5], 0, nil, 0);
end;

procedure WriteUsbDeviceSetUp(Device: PUsbDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWrite(': device ');
  DebugWriteHex(Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8), 4);
  DebugWrite(':');
  DebugWriteHex(Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8), 4);
  DebugWrite(', ');
  DebugWrite(UsbSpeedName(Device^.Speed));
  DebugWrite(' speed, control packets of ');
  DebugWriteDecimal(Device^.ControlPacketSize);
  DebugWriteLine(' bytes');
  DebugEndMessage;
end;

procedure WriteUsbRootPortLocation(Host: PUsbHostController; PortNumber: LongWord);
begin
  DebugWrite('Port ');
  DebugWriteDecimal(Host^.Number);
  DebugWrite('-');
  DebugWriteDecimal(PortNumber);
end;

procedure UsbTellDeviceGone(Device: PUsbDevice; What: PChar);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWriteLine(What);
  DebugEndMessage;
  if Device^.KeepsNodes then
    DetachUsbNodes(Device)
  else
  begin
    for Index := 0 to Device^.RemovalHandlerCount - 1 do
      Device^.RemovalHandlers[Index].Handler(Device, Device^.RemovalHandlers[Index].Context);
    { Then its nodes go (its interfaces' first), each removal posted. }
    RemoveUsbNodes(Device);
    { Outliving its controller's node, maybe: the kernel's. }
    SetKernelMemoryOwner(Device, LedgerOwnerKernel);
    if Device^.Configuration <> nil then
      SetKernelMemoryOwner(Device^.Configuration, LedgerOwnerKernel);
    if Device^.Hub <> nil then
      SetKernelMemoryOwner(Device^.Hub, LedgerOwnerKernel);
  end;
end;

procedure FreeKeptUsbDeviceRecord(Device: PUsbDevice);
begin
  if Device^.Hub <> nil then
    { Its hub driver should have taken it: the kernel's, not freed. }
    SetKernelMemoryOwner(Device^.Hub, LedgerOwnerKernel);
  if Device^.Configuration <> nil then
    FreeKernelMemory(Device^.Configuration);
  FreeKernelMemory(Device);
end;

{ --- Transfers ------------------------------------------------------------------ }

function OperationsOf(Device: PUsbDevice): PUsbHostControllerOperations; inline;
begin
  Result := Device^.Host^.Operations;
end;

function UsbControlTransfer(Device: PUsbDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
begin
  Result := OperationsOf(Device)^.ControlTransfer(Device, RequestType, Request, Value, Index, Buffer, Length);
end;

function UsbBulkTransfer(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
begin
  Transferred := 0;
  if OperationsOf(Device)^.BulkTransfer = nil then
    Exit(UsbTransferFailed);
  Result := OperationsOf(Device)^.BulkTransfer(Device, EndpointAddress, Buffer, Length, Transferred,
    TimeoutMilliseconds);
end;

function UsbInterruptOutTransfer(Device: PUsbDevice; Address: Byte; Buffer: Pointer;
  Length: LongWord): TUsbTransferStatus;
begin
  if OperationsOf(Device)^.InterruptOutTransfer = nil then
    Exit(UsbTransferFailed);
  Result := OperationsOf(Device)^.InterruptOutTransfer(Device, Address, Buffer, Length);
end;

function UsbOpenBulkEndpoints(Device: PUsbDevice; InAddress, OutAddress: Byte;
  InMaximumPacket, OutMaximumPacket: Word): Boolean;
begin
  Result := (OperationsOf(Device)^.OpenBulkEndpoints <> nil) and
    OperationsOf(Device)^.OpenBulkEndpoints(Device, InAddress, OutAddress, InMaximumPacket, OutMaximumPacket);
end;

function UsbOpenBulkOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := (OperationsOf(Device)^.OpenBulkOut <> nil) and
    OperationsOf(Device)^.OpenBulkOut(Device, Address, MaximumPacket);
end;

function UsbOpenBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := (OperationsOf(Device)^.OpenBulkIn <> nil) and
    OperationsOf(Device)^.OpenBulkIn(Device, Address, MaximumPacket);
end;

function UsbOpenInterruptOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
begin
  Result := (OperationsOf(Device)^.OpenInterruptOut <> nil) and
    OperationsOf(Device)^.OpenInterruptOut(Device, Address, MaximumPacket, Interval);
end;

function UsbClearEndpointHalt(Device: PUsbDevice; Address: Byte): Boolean;
begin
  Result := OperationsOf(Device)^.ClearEndpointHalt(Device, Address);
end;

procedure UsbDisableInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
begin
  if OperationsOf(Device)^.DisableInterface <> nil then
    OperationsOf(Device)^.DisableInterface(Device, UsbInterface);
end;

function UsbStartInterruptIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := (OperationsOf(Device)^.StartInterruptIn <> nil) and
    OperationsOf(Device)^.StartInterruptIn(Device, Address, MaximumPacket, Interval, Handler, Context);
end;

function UsbStartBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := (OperationsOf(Device)^.StartBulkIn <> nil) and
    OperationsOf(Device)^.StartBulkIn(Device, Address, MaximumPacket, Length, Handler, Context);
end;

procedure UsbHoldReports(Device: PUsbDevice; Address: Byte);
begin
  if OperationsOf(Device)^.HoldReports <> nil then
    OperationsOf(Device)^.HoldReports(Device, Address);
end;

procedure UsbReleaseReports(Device: PUsbDevice; Address: Byte);
begin
  if OperationsOf(Device)^.ReleaseReports <> nil then
    OperationsOf(Device)^.ReleaseReports(Device, Address);
end;

function UsbOpenIsochronousOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  const Routines: TIsochronousRoutines; Context: Pointer; Limit: Integer; InterruptEvery: Integer): Boolean;
begin
  Result := (OperationsOf(Device)^.OpenIsochronousOut <> nil) and
    OperationsOf(Device)^.OpenIsochronousOut(Device, Address, MaximumPacket, Interval, Limit, InterruptEvery,
      Routines, Context);
end;

function UsbOpenIsochronousIn(Device: PUsbDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := (OperationsOf(Device)^.OpenIsochronousIn <> nil) and
    OperationsOf(Device)^.OpenIsochronousIn(Device, Address, RawMaximumPacket, Interval, Limit, InterruptEvery,
      Routines, Context);
end;

procedure UsbCloseIsochronous(Device: PUsbDevice);
begin
  if OperationsOf(Device)^.CloseIsochronous <> nil then
    OperationsOf(Device)^.CloseIsochronous(Device);
end;

procedure UsbCloseIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  if OperationsOf(Device)^.CloseIsochronousEndpoint <> nil then
    OperationsOf(Device)^.CloseIsochronousEndpoint(Device, Address);
end;

procedure UsbStartIsochronous(Device: PUsbDevice);
begin
  if OperationsOf(Device)^.StartIsochronous <> nil then
    OperationsOf(Device)^.StartIsochronous(Device);
end;

procedure UsbStopIsochronous(Device: PUsbDevice);
begin
  if OperationsOf(Device)^.StopIsochronous <> nil then
    OperationsOf(Device)^.StopIsochronous(Device);
end;

procedure UsbStartIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  if OperationsOf(Device)^.StartIsochronousEndpoint <> nil then
    OperationsOf(Device)^.StartIsochronousEndpoint(Device, Address)
  else
    UsbStartIsochronous(Device);
end;

procedure UsbStopIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  if OperationsOf(Device)^.StopIsochronousEndpoint <> nil then
    OperationsOf(Device)^.StopIsochronousEndpoint(Device, Address)
  else
    UsbStopIsochronous(Device);
end;

function UsbDeviceStreamsOpen(Device: PUsbDevice): Boolean;
begin
  Result := (OperationsOf(Device)^.DeviceStreamsOpen <> nil) and OperationsOf(Device)^.DeviceStreamsOpen(Device);
end;

function UsbCurrentFrame(Device: PUsbDevice): LongWord;
begin
  if OperationsOf(Device)^.CurrentFrame = nil then
    Exit(0);
  Result := OperationsOf(Device)^.CurrentFrame(Device);
end;

function UsbDeviceDma(Device: PUsbDevice): PDmaAttributes;
begin
  Result := @Device^.Host^.Dma;
end;

{ --- Streams and queued transfers ------------------------------------------- }

function UsbDeviceCanDoStreams(Device: PUsbDevice): Boolean;
begin
  Result := (OperationsOf(Device)^.DeviceCanDoStreams <> nil) and OperationsOf(Device)^.DeviceCanDoStreams(Device);
end;

function UsbAllocateStreams(Device: PUsbDevice; const Addresses: array of Byte;
  const EndpointStreams: array of LongWord; Count: Integer; Wanted: LongWord): LongInt;
begin
  if OperationsOf(Device)^.AllocateStreams = nil then
    Exit(-1);
  Result := OperationsOf(Device)^.AllocateStreams(Device, Addresses, EndpointStreams, Count, Wanted);
end;

procedure UsbFreeStreams(Device: PUsbDevice; const Addresses: array of Byte; Count: Integer);
begin
  if OperationsOf(Device)^.FreeStreams <> nil then
    OperationsOf(Device)^.FreeStreams(Device, Addresses, Count);
end;

function UsbQueueBulkTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer): Boolean;
begin
  Result := (OperationsOf(Device)^.QueueBulkTransfer <> nil) and
    OperationsOf(Device)^.QueueBulkTransfer(Device, Transfer);
end;

function UsbWaitQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer;
  TimeoutMilliseconds: LongWord): Boolean;
begin
  Result := (OperationsOf(Device)^.WaitQueuedTransfer = nil) or
    OperationsOf(Device)^.WaitQueuedTransfer(Device, Transfer, TimeoutMilliseconds);
end;

procedure UsbCancelQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer);
begin
  if OperationsOf(Device)^.CancelQueuedTransfer <> nil then
    OperationsOf(Device)^.CancelQueuedTransfer(Device, Transfer);
end;

function UsbQueuedTransferStatus(const Transfer: TUsbQueuedTransfer): TUsbTransferStatus;
begin
  case Transfer.Code of
    UsbCompletionSuccess, UsbCompletionShortPacket:
      Result := UsbTransferDone;
    UsbCompletionStall:
      Result := UsbTransferStalled;
  else
    Result := UsbTransferFailed;
  end;
end;

{ --- Handlers ------------------------------------------------------------------- }

procedure UsbAddResumeHandler(Device: PUsbDevice; Handler: TUsbResumeHandler; Context: Pointer);
begin
  if Device^.ResumeHandlerCount = MaximumDeviceHandlers then
    Exit;
  Device^.ResumeHandlers[Device^.ResumeHandlerCount].Handler := Handler;
  Device^.ResumeHandlers[Device^.ResumeHandlerCount].Context := Context;
  Inc(Device^.ResumeHandlerCount);
end;

procedure UsbAddRemovalHandler(Device: PUsbDevice; Handler: TUsbRemovalHandler; Context: Pointer);
begin
  if Device^.RemovalHandlerCount = MaximumDeviceHandlers then
    Exit;
  Device^.RemovalHandlers[Device^.RemovalHandlerCount].Handler := Handler;
  Device^.RemovalHandlers[Device^.RemovalHandlerCount].Context := Context;
  Inc(Device^.RemovalHandlerCount);
end;

procedure UsbRemoveHandlers(Device: PUsbDevice; Context: Pointer);
var
  Index: Integer;
  Kept: Integer;
begin
  if (Device = nil) or (Context = nil) then
    Exit;
  Kept := 0;
  for Index := 0 to Device^.ResumeHandlerCount - 1 do
    if Device^.ResumeHandlers[Index].Context <> Context then
    begin
      Device^.ResumeHandlers[Kept] := Device^.ResumeHandlers[Index];
      Inc(Kept);
    end;
  { The entries closed up over go too: they name the driver's routines
    (its module may be unloaded next). }
  for Index := Kept to Device^.ResumeHandlerCount - 1 do
    ZeroMemory(@Device^.ResumeHandlers[Index], SizeOf(Device^.ResumeHandlers[Index]));
  Device^.ResumeHandlerCount := Kept;
  Kept := 0;
  for Index := 0 to Device^.RemovalHandlerCount - 1 do
    if Device^.RemovalHandlers[Index].Context <> Context then
    begin
      Device^.RemovalHandlers[Kept] := Device^.RemovalHandlers[Index];
      Inc(Kept);
    end;
  for Index := Kept to Device^.RemovalHandlerCount - 1 do
    ZeroMemory(@Device^.RemovalHandlers[Index], SizeOf(Device^.RemovalHandlers[Index]));
  Device^.RemovalHandlerCount := Kept;
end;

{ --- Hubs, enumeration and the port watchers ------------------------------------ }

function UsbEnumerateHubDevice(Hub: PUsbDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
begin
  Result := OperationsOf(Hub)^.EnumerateHubDevice(Hub, Port, Speed, Place);
end;

function UsbConfigureHub(Device: PUsbDevice; PortCount, ThinkTime: LongWord; IsMultipleTranslator: Boolean): Boolean;
begin
  Result := OperationsOf(Device)^.ConfigureHub(Device, PortCount, ThinkTime, IsMultipleTranslator);
end;

function UsbResetDevice(Device: PUsbDevice): Boolean;
begin
  Result := (OperationsOf(Device)^.ResetDevice <> nil) and OperationsOf(Device)^.ResetDevice(Device);
end;

procedure UsbTakeDeviceAway(Device: PUsbDevice; What: PChar);
begin
  OperationsOf(Device)^.TakeDeviceAway(Device, What);
end;

procedure UsbEnumerateDeviceAgain(Device: PUsbDevice);
begin
  if (Device = nil) or Device^.IsTakenAway then
    Exit;
  OperationsOf(Device)^.EnumerateDeviceAgain(Device);
end;

procedure UsbWakePortWatcher(Device: PUsbDevice);
begin
  OperationsOf(Device)^.WakePortWatcher(Device);
end;

procedure UsbAcquirePortLock(Device: PUsbDevice);
begin
  AcquireMutex(Device^.Host^.PortLock);
end;

procedure UsbReleasePortLock(Device: PUsbDevice);
begin
  ReleaseMutex(Device^.Host^.PortLock);
end;

function UsbHostControllerCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to HostControllerCount - 1 do
    if HostControllers[Index]^.IsRunning then
      Inc(Result);
end;

procedure VisitUsbDevices(Visit: TUsbDeviceVisitor; Context: Pointer);
var
  Index: Integer;
  Host: PUsbHostController;
begin
  for Index := 0 to HostControllerCount - 1 do
  begin
    Host := HostControllers[Index];
    if not Host^.Operations^.VisitDevices(Host, Visit, Context) then
      Exit;
  end;
end;

function UsbDeviceGeneration: QWord;
begin
  Result := QWord(AtomicFetchAndAdd(DeviceGeneration, 0));
end;

function UsbControllerNode(Device: PUsbDevice): PDeviceNode;
begin
  Result := Device^.Host^.Node;
end;

function UsbControllerNumber(Device: PUsbDevice): LongWord;
begin
  Result := Device^.Host^.Number;
end;

function UsbControllerPci(Device: PUsbDevice): PPciDevice;
begin
  Result := Device^.Host^.Pci;
end;

procedure StartUsbPortWatchers;
var
  Index: Integer;
begin
  WatchersMayRun := True;
  for Index := 0 to HostControllerCount - 1 do
    if HostControllers[Index]^.IsRunning then
      HostControllers[Index]^.Operations^.StartPortWatcher(HostControllers[Index]);
end;

function UsbPortWatchersMayRun: Boolean;
begin
  Result := WatchersMayRun;
end;

{ --- Runtime power ------------------------------------------------------------ }

procedure UsbPauseDevicePipes(Device: PUsbDevice);
begin
  if OperationsOf(Device)^.PauseDevicePipes <> nil then
    OperationsOf(Device)^.PauseDevicePipes(Device);
end;

procedure UsbResumeDevicePipes(Device: PUsbDevice);
begin
  if OperationsOf(Device)^.ResumeDevicePipes <> nil then
    OperationsOf(Device)^.ResumeDevicePipes(Device);
end;

function UsbSuspendRootPort(Device: PUsbDevice): Boolean;
begin
  Result := (OperationsOf(Device)^.SuspendRootPort <> nil) and OperationsOf(Device)^.SuspendRootPort(Device);
end;

function UsbResumeRootPort(Device: PUsbDevice): Boolean;
begin
  Result := (OperationsOf(Device)^.ResumeRootPort <> nil) and OperationsOf(Device)^.ResumeRootPort(Device);
end;

function UsbRootPortLinkState(Device: PUsbDevice): LongWord;
begin
  if OperationsOf(Device)^.RootPortLinkState = nil then
    Exit($FF);
  Result := OperationsOf(Device)^.RootPortLinkState(Device);
end;

function UsbControllerSuspendedAtRuntime(Device: PUsbDevice): Boolean;
begin
  Result := (OperationsOf(Device)^.ControllerSuspendedAtRuntime <> nil) and
    OperationsOf(Device)^.ControllerSuspendedAtRuntime(Device);
end;

function UsbControllerLostStateCount: LongInt;
begin
  Result := LostStateResumes;
end;

{ --- Where devices are ---------------------------------------------------------- }

{ "2", "2.4", "2.4.1": the root port, then each hub's port down to the
  device. }
procedure WritePortPath(Device: PUsbDevice);
begin
  if Device^.Parent = nil then
    DebugWriteDecimal(Device^.PortNumber)
  else
  begin
    WritePortPath(Device^.Parent);
    DebugWrite('.');
    DebugWriteDecimal(Device^.ParentPort);
  end;
end;

procedure WriteUsbDeviceLocation(Device: PUsbDevice);
begin
  DebugWrite('Port ');
  DebugWriteDecimal(Device^.Host^.Number);
  DebugWrite('-');
  WritePortPath(Device);
end;

{ Adds Piece to the text of Length characters in Text. }
procedure AppendLocationText(Text: PChar; Capacity: LongWord; var Length: LongWord; Piece: PChar);
begin
  while (Piece^ <> #0) and (Length + 1 < Capacity) do
  begin
    Text[Length] := Piece^;
    Inc(Length);
    Inc(Piece);
  end;
  Text[Length] := #0;
end;

procedure AppendPortPath(Device: PUsbDevice; Text: PChar; Capacity: LongWord; var Length: LongWord);
var
  Number: TNumberText;
begin
  if Device^.Parent = nil then
    AppendLocationText(Text, Capacity, Length, FormatDecimal(Device^.PortNumber, Number))
  else
  begin
    AppendPortPath(Device^.Parent, Text, Capacity, Length);
    AppendLocationText(Text, Capacity, Length, '.');
    AppendLocationText(Text, Capacity, Length, FormatDecimal(Device^.ParentPort, Number));
  end;
end;

procedure FormatUsbDeviceLocation(Device: PUsbDevice; Text: PChar; Capacity: LongWord);
var
  Length: LongWord;
  Number: TNumberText;
begin
  if Capacity = 0 then
    Exit;
  Length := 0;
  Text[0] := #0;
  AppendLocationText(Text, Capacity, Length, 'Port ');
  AppendLocationText(Text, Capacity, Length, FormatDecimal(Device^.Host^.Number, Number));
  AppendLocationText(Text, Capacity, Length, '-');
  AppendPortPath(Device, Text, Capacity, Length);
end;

procedure WriteUsbPortLocation(Hub: PUsbDevice; Port: LongWord);
begin
  WriteUsbDeviceLocation(Hub);
  DebugWrite('.');
  DebugWriteDecimal(Port);
end;

procedure WriteUsbDeviceIdentity(Device: PUsbDevice);
var
  Index: Integer;
  First: Boolean;
begin
  DebugWrite(' device ');
  DebugWriteHex(Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8), 4);
  DebugWrite(':');
  DebugWriteHex(Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8), 4);
  DebugWrite(', ');
  DebugWrite(UsbSpeedName(Device^.Speed));
  DebugWrite(' speed');
  First := True;
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
    if Device^.InterfaceDrivers[Index] <> nil then
    begin
      if First then
        DebugWrite(', ')
      else
        DebugWrite(' + ');
      DebugWrite(Device^.InterfaceDrivers[Index]);
      First := False;
    end;
  if Device^.IsBinding then
    DebugWrite(', being set up')
  else if First then
    DebugWrite(', no driver');
  if Device^.IsGone then
    DebugWrite(' (gone)');
end;

procedure WriteUsbPortSummary;
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  DebugWriteDecimal(UsbHostControllerCount);
  DebugWriteLine(' host controllers running');
  DebugEndMessage;
  for Index := 0 to HostControllerCount - 1 do
    if HostControllers[Index]^.IsRunning then
      HostControllers[Index]^.Operations^.WritePortSummary(HostControllers[Index]);
end;

end.
