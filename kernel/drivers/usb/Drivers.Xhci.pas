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
  USB through xHCI controllers, and the little of the USB core that goes
  with it. A controller is found on PCI (class 0Ch, subclass 03h,
  interface 30h) or as an ACPI platform device (PNP0D10: the Raspberry
  Pi 4's VL805, which its firmware set up behind the BCM2711 PCIe bridge
  and describes by its registers, interrupt, _CCA and _DMA), or as a
  device tree platform device: "snps,dwc3", the Raspberry Pi 5's two
  DesignWare USB3 controllers in RP1, whose global registers
  Drivers.Dwc3 sets up for host mode first. All attachments share
  everything past finding the registers and the interrupt. All of the controller's memory (contexts, rings,
  scratchpads, each device's DMA pages) is DMA memory shared with it
  (Io.Dma): uncached for a controller that does not snoop the caches,
  and handed over at its bus address.

  Starting a controller: take it over from the firmware (its SMIs
  switched off), stop and reset it, give it the device context array
  (and the scratchpad pages it asks for), a command ring and an event
  ring, connect its interrupt (MSI-X or MSI; else events are polled)
  and run it. Its root ports (Drivers.XhciRootPorts: USB 2 and USB 3
  ranges from its protocol capabilities) get their power switched on
  and time for devices to connect and USB 3 links to train. Then every
  port with a device is reset (USB 2 and USB 3 alike; a warm reset if a
  USB 3 link is stuck) and its device set up, in up to four attempts as
  Linux does (Drivers.XhciContexts has the rules): a slot is enabled,
  the device addressed (the first attempts of a USB 2 device read the
  start of its device descriptor at address 0 first, as Windows does),
  its control packet size corrected, its device and configuration
  descriptors read and its first configuration set. Then
  Drivers.UsbInterfaces offers each of its interfaces to the class
  drivers: a driver takes an interface, not the device, so a composite
  device (a keyboard and mouse receiver) gets a driver per interface.

  Devices behind hubs are found by the hub class driver
  (Drivers.UsbHubs), which this driver serves: a device record knows
  where it is (its hub and that hub's port, its depth, route string and
  transaction translator: Drivers.UsbTopology), its slot context says
  so, and a hub's says it is one (UsbConfigureHub). The port watcher
  looks at the hubs' changed ports after the root ports, and taking a
  hub away takes what is behind it first. Devices are named by where
  they are: "Port 1-2" (controller 1, root port 2), "Port 1-2.4.1".

  Plugging in and unplugging: a port whose connection changes raises a
  port status change event, which wakes the port watcher thread
  (RunPortWatcher, one thread per controller, which also looks at every
  port once a second, for polled controllers and changes that raised no
  event). What it does with a port is Drivers.XhciPortStatus' decision. A device on a port
  that lost its connection is taken away: it is marked gone (its
  transfers fail, the one waited for at once), its slot disabled, and
  its class drivers told (UsbAddRemovalHandler). A port that gained a
  connection gets its device set up as at startup, once the connection
  stayed for 100 ms. A port whose connection changed while its device
  was there (unplugged and plugged in again while the watcher was busy)
  or whose port or USB 3 link went down has its device taken away and
  set up afresh. The record of a device taken away is kept, since its
  class driver may still hold it.

  Commands and transfers are waited for: the interrupt's deferred call
  takes the events off the event ring and wakes whoever waits for them.
  A device may also have repeating interrupt IN endpoints (up to
  MaximumInterruptPipes, one per interface that wants one: reports
  handed to a routine) and one isochronous stream, OUT or IN
  (Drivers.XhciIsochronous: packets fed by the class driver), which a
  class driver may close again (a camera switching alternate settings:
  Stop Endpoint, then a Configure Endpoint dropping it).
  A device does one transfer at a time; its data goes through DMA pages
  of its own (up to UsbMaximumTransfer bytes per transfer), so callers'
  buffers can be anywhere.

  A device may be broken or hostile, and the controller may misbehave;
  either may only fail that device, never corrupt memory or wedge the
  controller:
  - endpoint addresses are checked (Drivers.XhciTransfers): endpoint 0
    in either direction, which would take the slot's or the control
    endpoint's context, is refused, and so is an endpoint that already
    has a ring;
  - a transfer that times out is taken off its endpoint before its DMA
    pages are used again: Stop Endpoint (or Reset Endpoint, if it
    halted meanwhile), then Set TR Dequeue Pointer past it. If the
    controller refuses, the device is failed: marked gone and its slot
    disabled, so the controller drops everything it had queued;
  - a stall, babble, transaction or split transaction error halts the
    endpoint; bulk and control endpoints are reset at once (Reset
    Endpoint, Set TR Dequeue Pointer) and the transfer reports a stall,
    so the class driver can clear the device's side
    (UsbClearEndpointHalt, which also starts the controller's side of
    a bulk endpoint afresh: Stop Endpoint, then Configure Endpoint
    dropping and adding it, as Linux's usb_reset_endpoint, so the two
    sides' sequence numbers or data toggles agree even when the halt
    cleared was not a stall's) and carry on; a bulk transaction error is
    first tried again (soft retry); an interrupt IN pipe that halted is
    recovered by the port watcher, and given up only after failing
    over and over;
  - a controller that reads as gone, or reports a host system or
    controller error, is dead: its commands fail at once and its
    devices are taken away;
  - a command that times out is aborted (Command Abort); a controller
    whose command ring does not stop then is given up;
  - a device that fails to enumerate gives its slot back (Disable Slot)
    and its memory (only once the controller let go of the slot), so a
    device failing over and over cannot use the slots up; one that
    cannot be set up again after waking is taken away like an unplugged
    one (and enumerated afresh by the port watcher);
  - a class driver whose device stopped answering may have it reset on
    its port and set up again in place (UsbResetDevice: its old slot
    disabled, then as after waking, without its resume handlers); one
    that cannot be is failed and taken away by the port watcher.
}
unit Drivers.Xhci;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Mutex,
  Kernel.Events,
  Io.Dma,
  Io.Pci,
  Io.DeviceNodes,
  Drivers.UsbDescriptors,
  Drivers.UsbTopology,
  Drivers.XhciTrbs,
  Drivers.XhciTransfers,
  Drivers.XhciContexts,
  Drivers.XhciIsochronousTracking,
  Drivers.XhciIsochronous;

const
  UsbMaximumTransfer = 64 * 1024;
  { A queued transfer's largest buffer: TRBs of at most 64 KiB, none
    crossing a 64 KiB line. }
  UsbMaximumQueuedTransfer = 1024 * 1024;
  MaximumEndpointContexts = 32;
  UsbDmaPages = UsbMaximumTransfer div 4096;

  { Interrupt IN endpoints read over and over, per device. }
  MaximumInterruptPipes = 8;
  { Isochronous streams a device, one an endpoint, of either direction
    (a Bluetooth controller's SCO audio goes both ways at once; a UVC
    1.5 camera streams video and metadata on two IN endpoints, and may
    have a microphone besides). Each open endpoint gets its bandwidth
    from Configure Endpoint. }
  MaximumIsochronousStreams = 4;
  { Resume and removal handlers per device (one per class driver of an
    interface, at most). }
  MaximumDeviceHandlers = 8;
  { Bulk endpoints with streams a device (uas: status, data in, data
    out), and transfers queued at once without waiting for each
    (UsbQueueBulkTransfer). }
  MaximumStreamEndpoints = 4;
  MaximumQueuedTransfers = 16;

type
  PUsbDevice = ^TUsbDevice;
  PPUsbDevice = ^PUsbDevice;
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

  { A repeating interrupt IN transfer: its endpoint context, buffer,
    length, the TRB in flight and who gets the reports. A read that
    halted the endpoint (a stall, or a transaction error, babble or
    split transaction error after the controller's own three tries)
    leaves the pipe for the port watcher to recover (NeedsRecovery,
    with the completion it ended with); Failures counts the recoveries
    since the last report. }
  PUsbInterruptPipe = ^TUsbInterruptPipe;
  TUsbInterruptPipe = record
    ContextIndex: LongWord;
    BufferDma: TDmaBuffer;
    Buffer: PByte;
    BufferBusAddress: QWord;
    Length: LongWord;
    Trb: QWord;
    Handler: TUsbReportHandler;
    HandlerContext: Pointer;
    NeedsRecovery: Boolean;
    FailedCode: LongWord;
    Failures: LongWord;
    { The handler asked for no next read (UsbHoldReports: whoever takes
      the reports has no room), and the pipe stopped after that report
      (Held) until UsbReleaseReports queues the next read. }
    HoldAsked: Boolean;
    Held: Boolean;
  end;

  TUsbResumeEntry = record
    Handler: TUsbResumeHandler;
    Context: Pointer;
  end;

  TUsbRemovalEntry = record
    Handler: TUsbRemovalHandler;
    Context: Pointer;
  end;

  { A bulk endpoint's streams (xhci_stream_info): the stream context
    array and a ring for each stream from 1 (Streams includes stream 0,
    which has none). Private to the xHCI driver. }
  PXhciStreamSet = ^TXhciStreamSet;
  TXhciStreamSet = record
    { Its endpoint context (0: the entry is free). }
    ContextIndex: LongWord;
    Streams: LongWord;
    Contexts: LongWord;
    ArrayDma: TDmaBuffer;
    Rings: PProducerRing;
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
    { Signalled when its event came, it was given up or the device went. }
    Done: TEvent;
    { Queued and not yet finished (changed under the event lock). }
    InFlight: Boolean;
    { Its completion code (CompletionSuccess 1, a short packet 13, a
      stall 6...) and the bytes it moved. }
    Code: LongWord;
    Transferred: LongWord;
    { Private: its context and TRBs. }
    ContextIndex: LongWord;
    Pending: TPendingTransfer;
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

  TUsbDevice = record
    Controller: Pointer;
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
      what the slot context says of it (UsbConfigureHub; no ports until
      then). }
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

    { Private to the xHCI driver. }
    InputContextDma: TDmaBuffer;
    InputContext: PByte;
    InputContextBusAddress: QWord;
    OutputContextDma: TDmaBuffer;
    OutputContext: PByte;
    OutputContextBusAddress: QWord;
    Rings: array[1..MaximumEndpointContexts - 1] of TProducerRing;
    DmaPageBuffers: array[0..UsbDmaPages - 1] of TDmaBuffer;
    DmaPages: array[0..UsbDmaPages - 1] of PByte;
    DmaPagesBusAddress: array[0..UsbDmaPages - 1] of QWord;
    TransferLock: TMutex;
    TransferDone: TEvent;
    { The TRBs of the transfer waited for (emptied, under the event lock,
      once its event came or it was given up), and how its event came
      out. }
    Pending: TPendingTransfer;
    EventCode: LongWord;
    EventTrb: QWord;
    EventResidue: LongWord;
    { The bytes the event says moved (Drivers.XhciTransfers). }
    EventCompletedBytes: LongWord;
    { The highest endpoint context in use (for the slot context). }
    HighestContext: LongWord;
    { The repeating interrupt IN transfers (filled before they count;
      the count goes up under the event lock). }
    InterruptPipes: array[0..MaximumInterruptPipes - 1] of TUsbInterruptPipe;
    InterruptPipeCount: Integer;
    { Buffers of pipes taken off whose endpoints the controller would
      not drop (UsbDisableInterface): it may still write them, so they
      are freed with the device's other DMA memory. }
    HeldBuffers: array[0..MaximumInterruptPipes - 1] of TDmaBuffer;
    HeldBufferCount: Integer;
    { The isochronous streams (at most one OUT and one IN): each one's
      endpoint context (0 if none). }
    IsochronousContexts: array[0..MaximumIsochronousStreams - 1] of LongWord;
    Isochronous: array[0..MaximumIsochronousStreams - 1] of TIsochronousStream;
    { The default control endpoint's packet size. }
    ControlPacketSize: Word;
    { What suspend to RAM needs to set the device up again: the
      configuration chosen, each endpoint opened (its context's fields,
      Drivers.XhciContexts; type 0 if none) and the class drivers'
      part. }
    ConfigurationValue: Byte;
    Endpoints: array[1..MaximumEndpointContexts - 1] of TXhciEndpointSettings;
    ResumeHandlers: array[0..MaximumDeviceHandlers - 1] of TUsbResumeEntry;
    ResumeHandlerCount: Integer;
    { Its interfaces are being offered to the class drivers. }
    IsBinding: Boolean;
    { Unplugged: every transfer fails. }
    IsGone: Boolean;
    { Transfers waited for that timed out with none finished between:
      the request watchdog's count (WaitForTransfer). }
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
    { Bulk endpoints with streams (UsbAllocateStreams) and the queued
      transfers in flight (UsbQueueBulkTransfer; changed under the event
      lock). }
    StreamSets: array[0..MaximumStreamEndpoints - 1] of TXhciStreamSet;
    Queued: array[0..MaximumQueuedTransfers - 1] of PUsbQueuedTransfer;
  end;

{ The driver of xHCI controllers on PCI (class 0c:03:30), those a hot
  plugged link brings (a dock's) as well: each is started and its
  devices enumerated. }
procedure RegisterXhciDriver;
{ The driver of a device tree's DesignWare USB3 blocks (dwc3, after
  RegisterXhciDriver): each start sets the block up for host mode and
  starts it as an xHCI controller, whose devices go below its node. }
procedure RegisterDwc3Driver;
{ Starts the ACPI namespace's ones (PNP0D10/PNP0D15); returns how many
  devices they found. }
function StartPlatformXhciControllers: Integer;
{ The same, for the start stage after the I/O system's drivers. }
procedure StartXhciPlatformControllers;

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
  a page; it ends early at a short packet) goes to Handler. For a class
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
  endpoint, up to MaximumIsochronousStreams a device. }
function UsbOpenIsochronousOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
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
  packet in flight finished as stopped, the endpoint dropped from the
  device's context and its ring freed. Waits for commands: not at
  dispatch level. }
procedure UsbCloseIsochronous(Device: PUsbDevice);
{ Closes only the isochronous stream on endpoint Address (if one is
  open there), as UsbCloseIsochronous does. Not at dispatch level. }
procedure UsbCloseIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
{ The bus's frame number now (1 ms frames, 11 bits), from the
  controller's microframe index (xHCI 5.5.1, MFINDEX). Any level. }
function UsbCurrentFrame(Device: PUsbDevice): LongWord;
{ The DMA attributes of the device's controller: what a class driver
  allocates the memory of its isochronous IN packets with (DmaShared). }
function UsbDeviceDma(Device: PUsbDevice): PDmaAttributes;
{ Starts and stops queueing the stream's packets (callable at dispatch
  level). }
procedure UsbStartIsochronous(Device: PUsbDevice);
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
  them is finished as stopped, each endpoint is stopped (Stop Endpoint)
  and dropped from the device's context in one Configure Endpoint with
  their drop flags, and their rings and buffers are freed. The device
  and its other interfaces go on. For an interface driver's stop, after
  its transfers ended (a transfer still waited for on one of them
  fails). Passive level. }
procedure UsbDisableInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
{ The controller's port lock (what the port watcher holds while it
  sets devices up and takes them away): for a hub driver's stop, which
  takes the devices behind its hub away. }
procedure UsbAcquirePortLock(Device: PUsbDevice);
procedure UsbReleasePortLock(Device: PUsbDevice);
{ How many controllers run (the port watcher is needed if any). }
function XhciControllerCount: Integer;

type
  { Visiting the devices (VisitUsbDevices): False stops the visit. }
  TUsbDeviceVisitor = function(Device: PUsbDevice; ControllerNumber: LongWord; ControllerPci: PPciDevice;
    Context: Pointer): Boolean;

{ Calls Visit for every device set up on every controller, slot by slot,
  each controller's under its port lock, so that no device of it comes
  or goes meanwhile (the hardware report, Drivers.UsbReport). At
  passive level, never inside a log message. }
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
  Speed on port Port of the hub Hub (the port reset): a slot, its
  address, descriptors, configuration and class drivers, as for a
  device on a root port. Place gets the device before the class drivers
  see it. False if it could not be set up (everything given back). }
function UsbEnumerateHubDevice(Hub: PUsbDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
{ Tells the controller that Device is a hub with PortCount ports (its
  TT think time and whether it uses multiple TTs, for a high speed hub):
  the slot context's hub fields. }
function UsbConfigureHub(Device: PUsbDevice; PortCount, ThinkTime: LongWord; IsMultipleTranslator: Boolean): Boolean;
{ The device went (unplugged from its hub, or its hub went): the devices
  behind it first if it is a hub, then its slot, then its class drivers
  are told. Port watcher thread. }
{ Resets the device on its port and sets it up again in place, keeping
  its record, configuration and open endpoints (rings emptied), as
  Linux's usb_reset_device: for a class driver whose device stopped
  answering. Its resume handlers are not run (the caller does its own
  part). Waits for the port watcher (giving up if the device goes
  meanwhile); a transfer of the device still waited for fails. False if
  it could not be set up again: it is then failed, and the port watcher
  takes it away. PassiveLevel; not from a removal handler. }
function UsbResetDevice(Device: PUsbDevice): Boolean;
procedure UsbTakeDeviceAway(Device: PUsbDevice; What: PChar);
{ Asks the port watcher to take the device away and set it up afresh
  (its interfaces offered to the drivers again), as if it were
  unplugged and plugged in: for a device whose interface a better
  driver now wants while the driver bound to it cannot stop (the device
  manager's matching again, once the driver index is complete). Any
  level below dispatch; does not wait. }
procedure UsbEnumerateDeviceAgain(Device: PUsbDevice);
{ Wakes the port watcher of the device's controller (callable at
  dispatch level): a hub's port changed. }
procedure UsbWakePortWatcher(Device: PUsbDevice);

{ --- Runtime power, the device's side (Drivers.UsbPower) ------------------- }

{ The device's interrupt and bulk IN pipes stopped for its suspend
  (Linux's usb_hcd_flush_endpoint and xhci_stop_device): each endpoint
  with a read queued is stopped and its dequeue pointer set past it, and
  no read is queued until UsbResumeDevicePipes queues each again. Passive
  level (waits for commands). }
procedure UsbPauseDevicePipes(Device: PUsbDevice);
procedure UsbResumeDevicePipes(Device: PUsbDevice);
{ A device on a root port: its port to U3 (xhci_hub_control's
  SetPortFeature SUSPEND and LINK_STATE U3), and back to U0 with the
  resume signaling and recovery times of usb_port_resume. The resume
  answers whether the device is still there afterwards, connected and
  enabled (check_port_resume_type). Passive level. }
function UsbSuspendRootPort(Device: PUsbDevice): Boolean;
function UsbResumeRootPort(Device: PUsbDevice): Boolean;
{ Whether one of the device's isochronous streams is open. }
function UsbDeviceStreamsOpen(Device: PUsbDevice): Boolean;
{ For the runtime power test: the link state of the root port of a
  device on one (PORTSC's PLS: 0 U0, 3 U3), $FF if the device is behind
  a hub or its controller is suspended at runtime. }
function UsbRootPortLinkState(Device: PUsbDevice): LongWord;
{ Whether the device's controller is suspended at runtime (its
  registers saved, Controller Save State done). }
function UsbControllerSuspendedAtRuntime(Device: PUsbDevice): Boolean;
{ How many runtime resumes found a controller's state lost (and set it
  up again), every controller together. }
function UsbControllerLostStateCount: LongInt;
{ Each running controller's port watcher thread is started (at boot,
  once the system threads may run; a controller started after that
  starts its own). }
procedure StartUsbPortWatchers;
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
procedure UsbStopIsochronous(Device: PUsbDevice);
{ Moves up to Length (at most UsbMaximumTransfer) bytes on the bulk
  endpoint EndpointAddress (opened with UsbOpenBulkEndpoints);
  Transferred says how many moved. TimeoutMilliseconds: how long it may
  take before it is given up (0: the controller's usual 5 s; a driver
  ported from Linux passes usb_bulk_msg's timeout). }
function UsbBulkTransfer(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord = 0): TUsbTransferStatus;
{ CLEAR_FEATURE(ENDPOINT_HALT) on the device's endpoint Address: after
  a stall, what makes the device take transfers on it again. }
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
  (hcd->can_do_streams; xhci-pci.c's XHCI_BROKEN_STREAMS controllers
  cannot). }
function UsbDeviceCanDoStreams(Device: PUsbDevice): Boolean;
{ Gives the open bulk endpoints Addresses (Count of them, each with the
  streams its SuperSpeed companion allows in EndpointStreams) Wanted
  stream IDs each, fewer if an endpoint or the controller allows fewer,
  as xhci_alloc_streams: a stream context array and a ring a stream,
  installed with one Configure Endpoint. Returns the stream IDs a
  driver may use (1 to the result), or a negative number if streams
  could not be set up (none of the endpoints changed then). Passive
  level; no transfer may be queued on the endpoints. }
function UsbAllocateStreams(Device: PUsbDevice; const Addresses: array of Byte;
  const EndpointStreams: array of LongWord; Count: Integer; Wanted: LongWord): LongInt;
{ Takes the endpoints' streams away again (xhci_free_streams): their
  ordinary rings back with one Configure Endpoint, the stream memory
  freed. Nothing happens for an endpoint without streams. }
procedure UsbFreeStreams(Device: PUsbDevice; const Addresses: array of Byte; Count: Integer);
{ Queues Transfer (filled as its record says) and rings the endpoint's
  doorbell for its stream. False if the endpoint is not an open bulk
  one, the stream is not set up, the buffer is too large or the device
  went; Transfer is not in flight then. Passive or dispatch level. }
function UsbQueueBulkTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer): Boolean;
{ Waits up to TimeoutMilliseconds (0: for ever) for Transfer. True if
  it finished (its Code and Transferred say how); a transfer that
  halted its endpoint has had the endpoint reset and its ring moved past
  it, as xhci_handle_halted_endpoint does. False if it is still in
  flight: the caller gives it up with UsbCancelQueuedTransfer. Passive
  level. }
function UsbWaitQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer;
  TimeoutMilliseconds: LongWord): Boolean;
{ Takes Transfer off its endpoint if it is still in flight (usb_kill_urb:
  Stop Endpoint, Set TR Dequeue Pointer past it for its stream, the
  doorbells of the endpoint's other transfers rung again); it ends with
  Code CompletionStopped (26) unless it finished meanwhile. Passive
  level. }
procedure UsbCancelQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer);
{ How a finished queued transfer ended: done (a short packet too: its
  Transferred says how much), stalled, or failed. }
function UsbQueuedTransferStatus(const Transfer: TUsbQueuedTransfer): TUsbTransferStatus;

implementation

uses
  Abi.SystemCalls,
  Io.AcpiPlatformDrivers,
  Io.PowerManagement,
  Runtime.Memory,
  Runtime.Atomic,
  Runtime.Text,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Cpu,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.DeferredCalls,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Kernel.Options,
  Io.ResourceLedger,
  Io.RecoveryPolicy,
  Io.DeviceRecovery,
  Io.FaultInjectionRules,
  Io.FaultInjection,
  Io.PciMessageInterrupts,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.PciBus,
  Io.DeviceTreeMatching,
  Io.DeviceTreeDrivers,
  Drivers.XhciRings,
  Drivers.XhciStreams,
  Drivers.XhciProtocols,
  Drivers.XhciPortStatus,
  Drivers.XhciRootPorts,
  Drivers.Dwc3,
  Drivers.UsbInterfaces,
  Drivers.UsbBus,
  Drivers.UsbHubs,
  Drivers.UsbPowerRules,
  Io.RuntimePower,
  Io.RuntimePowerEngine,
  Io.PciPower,
  Processes.Thread,
  Debug.Output;

const
  PciClassSerialBus = $0C;
  PciSubclassUsb = $03;
  PciInterfaceXhci = $30;

  MaximumEnabledSlots = 64;
  { A Framework Laptop 16 has four. }
  MaximumControllers = 8;
  MaximumRootPorts = 255;
  { A new connection settles for this long before the port is reset
    (the USB specification's debounce interval). }
  ConnectionSettleMilliseconds = 100;
  { The watcher looks at the ports at least this often. }
  PortWatchIntervalMilliseconds = 1000;
  { How long a stop waits for the port watcher to end (it may be setting
    a device up). }
  WatcherEndMilliseconds = 8000;
  PortWatcherPriority = DefaultThreadPriority + 4;
  { What a transfer of an unplugged device ends with (a USB transaction
    error). }
  CompletionDeviceGone = 4;
  CommandTimeoutMilliseconds = 5000;
  { How long an aborted command ring may take to stop. }
  CommandAbortMilliseconds = 5000;
  TransferTimeoutMilliseconds = 5000;
  { A bulk transfer that ends with a transaction error is tried again
    this often (Reset Endpoint keeping its state) before it fails, as
    Linux's soft retry; not for devices behind a transaction translator. }
  BulkSoftRetries = 3;
  { An interrupt IN endpoint is recovered this often without a report
    in between before it is no longer read. }
  MaximumPipeRecoveries = 8;
  { Between a setup attempt that failed and the next. }
  SetUpRetryMilliseconds = 100;
  { After SET_ADDRESS, before the device is spoken to at its address
    (USB 2.0 section 9.2.6.3 gives it 2 ms; Linux waits 10). }
  SetAddressRecoveryMilliseconds = 10;

  { Capability registers. }
  CapabilityLengthRegister = $00;
  StructuralParameters1 = $04;
  StructuralParameters2 = $08;
  CapabilityParameters1 = $10;
  DoorbellOffsetRegister = $14;
  RuntimeOffsetRegister = $18;

  { Operational registers. }
  UsbCommand = $00;
  UsbStatus = $04;
  CommandRingControl = $18;
  PageSizeRegister = $08;
  ContextArrayPointer = $30;
  ConfigureRegister = $38;

  CommandRingAbort = LongWord(1) shl 2;
  CommandRingRunning = LongWord(1) shl 3;

  CommandRun = LongWord(1) shl 0;
  CommandReset = LongWord(1) shl 1;
  CommandInterrupterEnable = LongWord(1) shl 2;
  StatusHalted = LongWord(1) shl 0;
  StatusHostSystemError = LongWord(1) shl 2;
  StatusEventInterrupt = LongWord(1) shl 3;
  StatusNotReady = LongWord(1) shl 11;
  StatusHostControllerError = LongWord(1) shl 12;
  { What a register of a controller that is no longer there reads. }
  ControllerGoneValue = $FFFFFFFF;

  { Interrupter 0, in the runtime registers. }
  InterrupterBase = $20;
  InterrupterManagement = $00;
  InterrupterModeration = $04;
  { At most an interrupt every 40 us (in 250 ns units), as Linux: events
    that come together are taken off the ring together. }
  ModerationInterval = 160;
  InterrupterSegmentTableSize = $08;
  InterrupterSegmentTableBase = $10;
  InterrupterDequeuePointer = $18;
  ManagementPending = LongWord(1) shl 0;
  ManagementEnable = LongWord(1) shl 1;
  DequeueEventHandlerBusy = QWord(1) shl 3;

  { The legacy support capability (USBLEGSUP) and the control and status
    register after it (USBLEGCTLSTS). }
  LegacyBiosOwned = LongWord(1) shl 16;
  LegacyOsOwned = LongWord(1) shl 24;
  LegacyControlStatus = 4;
  { USBLEGCTLSTS: what stays when its SMI enables are cleared (the
    reserved bits), and its SMI events (written 1 to clear). }
  LegacyKeepWhenDisabling = (LongWord(7) shl 1) or (LongWord($FF) shl 5) or (LongWord(7) shl 17);
  LegacySmiEvents = LongWord(7) shl 29;
  { HCCPARAMS1: ports have power switches. }
  CapabilityPortPowerControl = LongWord(1) shl 3;

  { HCCPARAMS2: the controller takes large ESIT payloads (LEC). }
  CapabilityParameters2 = $1C;
  CapabilityLargeEsit = LongWord(1) shl 4;

type
  PXhciController = ^TXhciController;
  TXhciController = record
    { Its number in device locations ("Port 1-2"), from 1. }
    Number: LongWord;
    { The interface version it implements (HCIVERSION: 0100h for 1.0). }
    InterfaceVersion: Word;
    { How it was found: on PCI, or as an ACPI platform device. }
    Pci: PPciDevice;
    Platform: PPlatformDevice;
    { What its DMA reaches and whether it snoops (Io.Dma). }
    Dma: TDmaAttributes;
    Capabilities: PByte;
    Operational: PByte;
    Runtime: PByte;
    Doorbells: PLongWord;
    MaximumSlots: LongWord;
    MaximumPorts: LongWord;
    { Its root ports (Drivers.XhciRootPorts): which are USB 2 and USB 3,
      and their speed IDs. }
    RootPorts: TXhciRootPorts;
    ContextSize: LongWord;
    ContextArray: PQWord;
    ContextArrayBusAddress: QWord;
    CommandRing: TProducerRing;
    EventRing: TEventRing;
    EventLock: TSpinLock;
    ProcessEventsCall: TDeferredCall;
    UsesInterrupts: Boolean;
    CommandLock: TMutex;
    CommandDone: TEvent;
    PendingCommandTrb: QWord;
    CommandCode: LongWord;
    CommandSlot: LongWord;
    { Its command ring would not stop after a command timed out, or it
      reported a host system or controller error, or reads as all ones
      (gone from the bus): every command fails at once from then on. }
    IsDead: Boolean;
    { Its death was reported and its devices taken away. }
    IsDeathHandled: Boolean;
    { It takes large ESIT payloads (HCCPARAMS2 LEC). }
    LargeEsit: Boolean;
    { HCCPARAMS1 (its MaxPSASize: the stream arrays it takes) and
      xhci-pci.c's XHCI_BROKEN_STREAMS quirk (Drivers.XhciStreams). }
    CapabilityParameters1: LongWord;
    StreamsBroken: Boolean;
    { An interrupt pipe of one of its devices needs the port watcher to
      recover it (set under the event lock). }
    PipesNeedRecovery: Boolean;
    Devices: array[0..MaximumEnabledSlots] of PUsbDevice;
    { The device on each root port, and the ports whose device could not
      be set up (not tried again until it is unplugged). Guarded by
      PortLock, which the port watcher and waking hold. }
    PortDevices: array[1..MaximumRootPorts] of PUsbDevice;
    PortFailed: array[1..MaximumRootPorts] of Boolean;
    PortLock: TMutex;
    { Its PCI function's node (nil for a platform controller). }
    Node: PDeviceNode;
    { From suspending until the controller is set up again after waking:
      its ports say nothing about the devices then, and are not looked
      at. }
    IsAsleep: Boolean;
    { Its port watcher thread (RunPortWatcher): woken by port status
      change events, hubs' reports and requests; told to end by a stop
      (WatcherStopping), saying so with WatcherEnded. }
    PortsChanged: TEvent;
    WatcherEnded: TEvent;
    HasWatcher: Boolean;
    WatcherStopping: Boolean;
    { Its driver stopped it (Drivers.XhciStopping): no registers are
      touched, nothing is looked at, until it starts again. The record
      stays (the kernel's), so the controller keeps its number. }
    IsStopped: Boolean;
    { Its interrupt is connected (UsesInterrupts) and how. }
    InterruptConnected: Boolean;
    { Its own DMA memory as allocated, for giving it back: the device
      context array, the scratchpad array and pages (ScratchpadCount
      records at ScratchpadPages). }
    ContextArrayDma: TDmaBuffer;
    ScratchpadArrayDma: TDmaBuffer;
    ScratchpadPages: PDmaBuffer;
    ScratchpadCount: LongWord;
    { Its registers as mapped. }
    RegistersBytes: QWord;
    { Devices taken away whose slot the controller would not give back:
      their memory stays the controller's until it is reset (a stop). }
    Unreleased: array[0..MaximumEnabledSlots - 1] of PUsbDevice;
    UnreleasedCount: Integer;
    { Runtime power (xhci_suspend, xhci_resume, xhci-pci's probe): its
      registers are not touched while it is suspended (the port watcher
      and its interrupt leave it alone); the registers
      xhci_save_registers keeps; its suspend quirks
      (Drivers.UsbPowerRules); its save state was unreliable (an AMD
      SNPS controller's broken suspend); held up for good because its
      function cannot leave D0 (pci_choose_state). }
    IsRuntimeSuspended: Boolean;
    SavedCommand: LongWord;
    SavedNotification: LongWord;
    SavedConfigure: LongWord;
    SavedContextArray: QWord;
    SavedSegmentTableSize: LongWord;
    SavedSegmentTableBase: QWord;
    SavedDequeue: QWord;
    SavedManagement: LongWord;
    SavedModeration: LongWord;
    SuspendQuirks: LongWord;
    BrokenSuspend: Boolean;
    HeldInD0: Boolean;
    { When its root hubs may change state again (bus_state's
      next_statechange, 10 ms after a bus suspend), clock ticks. }
    NextStateChange: QWord;
  end;

var
  Controllers: array[0..MaximumControllers - 1] of PXhciController;
  ControllerCount: Integer;
  { The last controller number given. }
  LastControllerNumber: LongWord;
  { The system threads may run: a controller started from now on starts
    its port watcher at once (StartUsbPortWatchers). }
  WatchersMayRun: Boolean;
  { UsbDeviceGeneration. }
  DeviceGeneration: Int64 = 0;

{ --- Registers -------------------------------------------------------------- }

function Read32(Base: PByte; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Base + Offset)^;
  FullMemoryBarrier;
end;

procedure Write32(Base: PByte; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Base + Offset)^ := Value;
end;

procedure Write64(Base: PByte; Offset: LongWord; Value: QWord);
begin
  Write32(Base, Offset, LongWord(Value));
  Write32(Base, Offset + 4, LongWord(Value shr 32));
end;

{ Waits until the register's Mask bits are Expected; False after the
  timeout, or at once if the register reads all ones (the controller is
  gone from the bus: nothing it says means anything). }
function WaitForBits(Base: PByte; Offset: LongWord; Mask, Expected: LongWord;
  TimeoutMilliseconds: QWord): Boolean;
var
  Deadline: QWord;
  Value: LongWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(TimeoutMilliseconds);
  repeat
    Value := Read32(Base, Offset);
    if (Value and Mask) = Expected then
      Exit(True);
    if Value = ControllerGoneValue then
      Exit(False);
    CpuRelax;
  until ClockTickCount > Deadline;
  Result := False;
end;

function Interrupter(Controller: PXhciController): PByte;
begin
  Result := Controller^.Runtime + InterrupterBase;
end;

procedure RingDoorbell(Device: PUsbDevice; ContextIndex: LongWord); forward;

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
  DebugWriteDecimal(PXhciController(Device^.Controller)^.Number);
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
  AppendLocationText(Text, Capacity, Length, FormatDecimal(PXhciController(Device^.Controller)^.Number, Number));
  AppendLocationText(Text, Capacity, Length, '-');
  AppendPortPath(Device, Text, Capacity, Length);
end;

procedure WriteUsbPortLocation(Hub: PUsbDevice; Port: LongWord);
begin
  WriteUsbDeviceLocation(Hub);
  DebugWrite('.');
  DebugWriteDecimal(Port);
end;

{ "Port 1-2" for root port PortNumber. }
procedure WriteRootPortLocation(Controller: PXhciController; PortNumber: LongWord);
begin
  DebugWrite('Port ');
  DebugWriteDecimal(Controller^.Number);
  DebugWrite('-');
  DebugWriteDecimal(PortNumber);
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

{ --- Events ----------------------------------------------------------------- }

{ Puts the next read of one of the device's interrupt endpoints on its
  ring. Caller holds the event lock. }
procedure QueueInterruptRead(Device: PUsbDevice; var Pipe: TUsbInterruptPipe);
begin
  Pipe.Trb := EnqueueTrb(Device^.Rings[Pipe.ContextIndex], Pipe.BufferBusAddress, Pipe.Length,
    (TrbTypeNormal shl TrbTypeShift) or TrbInterruptOnCompletion or TrbInterruptOnShortPacket);
  FullMemoryBarrier;
  PXhciController(Device^.Controller)^.Doorbells[Device^.SlotId] := Pipe.ContextIndex;
end;

{ The interrupt pipe whose read is the TRB Trb, or nil. }
function InterruptPipeOf(Device: PUsbDevice; Trb: QWord): Pointer;
var
  Index: Integer;
begin
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    if (Device^.InterruptPipes[Index].Trb <> 0) and (Device^.InterruptPipes[Index].Trb = Trb) then
      Exit(@Device^.InterruptPipes[Index]);
  Result := nil;
end;

{ A read of an interrupt pipe ended: a report goes to the handler and
  the next read is queued. A missed service interval retires the TRB
  and the endpoint runs on: the next read is queued. A read that halted
  the endpoint is left to the port watcher (which can wait for commands)
  to recover; anything else (the endpoint stopped, a TRB the controller
  refused) ends the reading, rather than queueing reads that fail at
  once over and over at dispatch level. Caller holds the event lock. }
procedure HandleInterruptReport(Controller: PXhciController; Device: PUsbDevice; var Pipe: TUsbInterruptPipe;
  const Event: TTrb);
var
  Code: LongWord;
  Residue: LongWord;
begin
  Code := CompletionCode(Event);
  Pipe.Trb := 0;
  if (Code = CompletionSuccess) or (Code = CompletionShortPacket) then
  begin
    Pipe.Failures := 0;
    Residue := Event.Status and $FFFFFF;
    if Residue <= Pipe.Length then
      Pipe.Handler(Device, Pipe.Buffer, Pipe.Length - Residue, Pipe.HandlerContext);
    { A report counts as use (usbhid_mark_busy, btusb's
      usb_mark_last_busy): the device's idle delay starts again. }
    if Device^.Node <> nil then
      MarkDevicePowerBusy(Device^.Node);
    if Pipe.HoldAsked then
      Pipe.Held := True
    else if not Device^.PipesPaused then
      QueueInterruptRead(Device, Pipe);
  end
  else if (Code = CompletionMissedService) and not Device^.PipesPaused then
    QueueInterruptRead(Device, Pipe)
  else if IsHaltingCompletion(Code) then
  begin
    Pipe.FailedCode := Code;
    Pipe.NeedsRecovery := True;
    Controller^.PipesNeedRecovery := True;
    SignalEvent(Controller^.PortsChanged);
  end;
end;

{ The event finishes one of the device's queued transfers: it ends (the
  bytes moved as the event says, never more than its length) and its
  waiter is woken. Caller holds the event lock. }
function CompleteQueuedTransfer(Device: PUsbDevice; const Event: TTrb): Boolean;
var
  Index: Integer;
  Transfer: PUsbQueuedTransfer;
  Moved: LongWord;
begin
  for Index := 0 to MaximumQueuedTransfers - 1 do
  begin
    Transfer := Device^.Queued[Index];
    if (Transfer = nil) or not IsPendingTrb(Transfer^.Pending, Event.Parameter) then
      Continue;
    Device^.Queued[Index] := nil;
    Transfer^.Code := CompletionCode(Event);
    Moved := CompletedBytes(Transfer^.Pending, Event.Parameter, Event.Status and $FFFFFF);
    if Moved > Transfer^.Length then
      Moved := Transfer^.Length;
    Transfer^.Transferred := Moved;
    ClearPendingTransfer(Transfer^.Pending);
    Transfer^.InFlight := False;
    SignalEvent(Transfer^.Done);
    Exit(True);
  end;
  Result := False;
end;

procedure HandleEvent(Controller: PXhciController; const Event: TTrb);
var
  Slot: LongWord;
  Device: PUsbDevice;
  Pipe: ^TUsbInterruptPipe;
  Stream: Integer;
begin
  case TrbType(Event) of
    TrbTypeCommandCompletionEvent:
      if Event.Parameter = Controller^.PendingCommandTrb then
      begin
        Controller^.CommandCode := CompletionCode(Event);
        Controller^.CommandSlot := Event.Control shr 24;
        Controller^.PendingCommandTrb := 0;
        SignalEvent(Controller^.CommandDone);
      end;
    TrbTypeTransferEvent:
      begin
        Slot := Event.Control shr 24;
        if Slot > MaximumEnabledSlots then
          Exit;
        Device := Controller^.Devices[Slot];
        if Device = nil then
          Exit;
        Pipe := InterruptPipeOf(Device, Event.Parameter);
        if Pipe <> nil then
        begin
          HandleInterruptReport(Controller, Device, Pipe^, Event);
          Exit;
        end;
        for Stream := 0 to MaximumIsochronousStreams - 1 do
          if (Device^.IsochronousContexts[Stream] <> 0) and
             (((Event.Control shr 16) and $1F) = Device^.IsochronousContexts[Stream]) then
          begin
            if IsochronousEventArrived(Device^.Isochronous[Stream], Event) then
              RingDoorbell(Device, Device^.IsochronousContexts[Stream]);
            Exit;
          end;
        if CompleteQueuedTransfer(Device, Event) then
          Exit;
        { Only an event for a TRB of the transfer waited for counts (a
          second event of a transfer, after a short packet, or one of a
          transfer given up, names TRBs no longer pending). }
        if not IsPendingTrb(Device^.Pending, Event.Parameter) then
          Exit;
        Device^.EventCode := CompletionCode(Event);
        Device^.EventTrb := Event.Parameter;
        Device^.EventResidue := Event.Status and $FFFFFF;
        Device^.EventCompletedBytes := CompletedBytes(Device^.Pending, Event.Parameter, Device^.EventResidue);
        ClearPendingTransfer(Device^.Pending);
        SignalEvent(Device^.TransferDone);
      end;
    TrbTypePortStatusChangeEvent:
      SignalEvent(Controller^.PortsChanged);
  end;
end;

{ Acknowledges the controller's interrupt: the event interrupt in
  USBSTS and the interrupter's pending bit (both written 1 to clear;
  the interrupter stays enabled). False if the controller reads as gone
  (it is marked dead). }
function AcknowledgeInterrupt(Controller: PXhciController): Boolean;
var
  Status: LongWord;
  Management: LongWord;
begin
  Status := Read32(Controller^.Operational, UsbStatus);
  if Status = ControllerGoneValue then
  begin
    Controller^.IsDead := True;
    Exit(False);
  end;
  if (Status and (StatusHostSystemError or StatusHostControllerError)) <> 0 then
    Controller^.IsDead := True;
  if (Status and StatusEventInterrupt) <> 0 then
    Write32(Controller^.Operational, UsbStatus, StatusEventInterrupt);
  Management := Read32(Interrupter(Controller), InterrupterManagement);
  if (Management and ManagementPending) <> 0 then
    Write32(Interrupter(Controller), InterrupterManagement, Management or ManagementPending);
  Result := True;
end;

{ Takes every event the controller wrote off the ring, then tells it how
  far that went (ERDP), clearing Event Handler Busy: while that is set
  the interrupter raises no interrupt, so it is cleared every time, also
  when there were no new events (a second call for one interrupt). }
procedure ProcessEvents(Context: Pointer);
var
  Controller: PXhciController;
  Event: TTrb;
  PreviousLevel: TPriorityLevel;
  Taken: LongWord;
begin
  Controller := PXhciController(Context);
  if Controller^.IsRuntimeSuspended then
    Exit;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  if AcknowledgeInterrupt(Controller) then
  begin
    { At most a ring's worth each call: a controller writing events
      without end cannot hold the processor here. }
    Taken := 0;
    while (Taken < TrbsPerRing) and NextEvent(Controller^.EventRing, Event) do
    begin
      HandleEvent(Controller, Event);
      Inc(Taken);
    end;
    Write64(Interrupter(Controller), InterrupterDequeuePointer,
      EventDequeuePointer(Controller^.EventRing) or DequeueEventHandlerBusy);
    if Taken = TrbsPerRing then
      QueueDeferredCall(Controller^.ProcessEventsCall);
  end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
end;

{ The interrupt is acknowledged here, as Linux does: a level-triggered
  line (a platform controller's) would otherwise stay asserted and
  interrupt again before the deferred call ever ran. }
procedure HandleXhciInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  { Suspended at runtime (maybe in D3hot): its registers are not read
    (they would read as all ones, a dead controller). }
  if PXhciController(Context)^.IsRuntimeSuspended then
    Exit;
  if AcknowledgeInterrupt(PXhciController(Context)) then
    QueueDeferredCall(PXhciController(Context)^.ProcessEventsCall);
end;

{ Waits for Event, taking events off the ring meanwhile if the controller
  has no interrupt. }
function WaitForCompletion(Controller: PXhciController; var Event: TEvent; TimeoutMilliseconds: QWord): Boolean;
var
  Deadline: QWord;
begin
  if Controller^.UsesInterrupts then
    Exit(WaitForEventWithOptions(Event, TimeoutMilliseconds, False) = WaitSignaled);
  Deadline := ClockTickCount + MillisecondsToTicks(TimeoutMilliseconds);
  repeat
    ProcessEvents(Controller);
    if WaitForEventWithOptions(Event, 1, False) = WaitSignaled then
      Exit(True);
  until ClockTickCount > Deadline;
  Result := False;
end;

{ --- Commands ---------------------------------------------------------------- }

procedure WriteControllerName(Controller: PXhciController); forward;
procedure ReportPortEvent(Controller: PXhciController; PortNumber: LongWord; What: PChar); forward;

procedure ReportControllerFailure(Controller: PXhciController; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('xhci');
  DebugWrite('Controller ');
  WriteControllerName(Controller);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ A command timed out: the controller is told to abort it (and stop the
  command ring), its completion no longer awaited. The ring pointer
  written with the abort is where the next command goes, so a ring that
  had stopped already starts there. Caller holds the command lock. }
procedure AbortCommand(Controller: PXhciController);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Controller^.PendingCommandTrb := 0;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  Write64(Controller^.Operational, CommandRingControl,
    RingResumePointer(Controller^.CommandRing) or CommandRingAbort);
  if not WaitForBits(Controller^.Operational, CommandRingControl, CommandRingRunning, 0,
       CommandAbortMilliseconds) then
  begin
    Controller^.IsDead := True;
    ReportControllerFailure(Controller, 'Command ring does not stop: the controller is given up');
    Exit;
  end;
  { Stopped: it starts again where the next command goes. }
  Write64(Controller^.Operational, CommandRingControl, RingResumePointer(Controller^.CommandRing));
end;

{ Runs a command TRB; True if it completed successfully. Slot returns the
  slot the completion names (for Enable Slot). }
function RunCommandWithStatus(Controller: PXhciController; Parameter: QWord; Status, Control: LongWord;
  out Slot: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Completed: Boolean;
begin
  Slot := 0;
  AcquireMutex(Controller^.CommandLock);
  if Controller^.IsDead then
  begin
    ReleaseMutex(Controller^.CommandLock);
    Exit(False);
  end;
  ResetEvent(Controller^.CommandDone);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Controller^.PendingCommandTrb := EnqueueTrb(Controller^.CommandRing, Parameter, Status, Control);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  FullMemoryBarrier;
  Controller^.Doorbells[0] := 0;
  Completed := WaitForCompletion(Controller, Controller^.CommandDone, CommandTimeoutMilliseconds);
  if not Completed then
  begin
    { It may have completed just now. }
    PreviousLevel := AcquireSpinLock(Controller^.EventLock);
    Completed := Controller^.PendingCommandTrb = 0;
    ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
    if not Completed then
      AbortCommand(Controller);
  end;
  Result := Completed and (Controller^.CommandCode = CompletionSuccess);
  if Completed then
    Slot := Controller^.CommandSlot;
  ReleaseMutex(Controller^.CommandLock);
end;

function RunCommand(Controller: PXhciController; Parameter: QWord; Control: LongWord;
  out Slot: LongWord): Boolean;
begin
  Result := RunCommandWithStatus(Controller, Parameter, 0, Control, Slot);
end;

{ --- Contexts ---------------------------------------------------------------- }

function InputControlContext(Device: PUsbDevice): PLongWord;
begin
  Result := PLongWord(Device^.InputContext);
end;

function InputSlotContext(Device: PUsbDevice): PLongWord;
begin
  Result := PLongWord(Device^.InputContext + PXhciController(Device^.Controller)^.ContextSize);
end;

function InputEndpointContext(Device: PUsbDevice; ContextIndex: LongWord): PLongWord;
begin
  Result := PLongWord(Device^.InputContext + PXhciController(Device^.Controller)^.ContextSize *
    (ContextIndex + 1));
end;

{ The default control endpoint's context fields for a packet size. }
procedure ControlEndpointSettings(PacketSize: Word; out Settings: TXhciEndpointSettings);
var
  Shape: TXhciEndpointShape;
begin
  ZeroMemory(@Shape, SizeOf(Shape));
  Shape.RawMaximumPacket := PacketSize;
  XhciEndpointSettings(UsbSpeedHigh, XhciEndpointControl, Shape, 0, False, Settings);
  Settings.MaximumPacket := PacketSize;
end;


{ --- Transfers ---------------------------------------------------------------- }

procedure RingDoorbell(Device: PUsbDevice; ContextIndex: LongWord);
begin
  FullMemoryBarrier;
  PXhciController(Device^.Controller)^.Doorbells[Device^.SlotId] := ContextIndex;
end;

{ Notes TRB (of Length bytes) as part of the transfer about to be waited
  for. The lists hold every TRB a transfer can have. }
procedure NotePending(Device: PUsbDevice; Trb: QWord; Length: LongWord);
begin
  NotePendingTrb(Device^.Pending, Trb, Length);
end;

{ Every queued transfer of the device in flight ends with Code (the
  device went, or its slot did). Caller holds the event lock. }
procedure FailQueuedTransfers(Device: PUsbDevice; Code: LongWord);
var
  Index: Integer;
  Transfer: PUsbQueuedTransfer;
begin
  for Index := 0 to MaximumQueuedTransfers - 1 do
  begin
    Transfer := Device^.Queued[Index];
    if Transfer = nil then
      Continue;
    Device^.Queued[Index] := nil;
    Transfer^.InFlight := False;
    Transfer^.Code := Code;
    Transfer^.Transferred := 0;
    ClearPendingTransfer(Transfer^.Pending);
    SignalEvent(Transfer^.Done);
  end;
end;

{ Gives the device's slot back to the controller (Disable Slot), which
  stops everything it had queued for it; the device is marked gone, so
  its transfers fail. True if the slot is no longer the controller's
  (disabled now, or already another device's). }
function DisableDeviceSlot(Controller: PXhciController; Device: PUsbDevice): Boolean;
var
  PreviousLevel: TPriorityLevel;
  OwnsSlot: Boolean;
  Index: Integer;
  Ignored: LongWord;
begin
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Device^.IsGone := True;
  { After waking from suspend the slot may belong to another device. }
  OwnsSlot := (Device^.SlotId <> 0) and (Device^.SlotId <= MaximumEnabledSlots) and
    (Controller^.Devices[Device^.SlotId] = Device);
  if OwnsSlot then
    Controller^.Devices[Device^.SlotId] := nil;
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    Device^.InterruptPipes[Index].Trb := 0;
  for Index := 0 to MaximumIsochronousStreams - 1 do
    Device^.Isochronous[Index].Streaming := False;
  if Device^.Pending.Count > 0 then
  begin
    Device^.EventCode := CompletionDeviceGone;
    ClearPendingTransfer(Device^.Pending);
    SignalEvent(Device^.TransferDone);
  end;
  FailQueuedTransfers(Device, CompletionDeviceGone);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  Result := True;
  if not OwnsSlot then
    Exit;
  Result := RunCommand(Controller, 0, (TrbTypeDisableSlot shl TrbTypeShift) or (Device^.SlotId shl 24), Ignored);
  Controller^.ContextArray[Device^.SlotId] := 0;
end;

procedure ReportDeviceFailure(Device: PUsbDevice; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ An endpoint whose transfer stalled (or failed with a babble or
  transaction error) is halted, and takes no more transfers until reset:
  a Reset Endpoint command, then Set TR Dequeue Pointer past the failed
  transfer's TRBs (to where the next one goes). A device that refuses a
  request it does not support (SET_IDLE on many mice) answers the next
  one again. Caller holds the transfer lock. }
function RecoverHaltedEndpoint(Device: PUsbDevice; ContextIndex: LongWord): Boolean;
var
  Controller: PXhciController;
  Target: LongWord;
  Ignored: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  Target := (ContextIndex shl 16) or (Device^.SlotId shl 24);
  RunCommand(Controller, 0, (TrbTypeResetEndpoint shl TrbTypeShift) or Target, Ignored);
  Result := RunCommand(Controller, RingResumePointer(Device^.Rings[ContextIndex]),
    (TrbTypeSetDequeuePointer shl TrbTypeShift) or Target, Ignored);
end;

{ The transfer waited for on endpoint context ContextIndex timed out:
  it no longer counts (an event for it is ignored), and it is taken off
  the endpoint before its DMA pages are used again: Stop Endpoint (Reset
  Endpoint if it halted meanwhile, which a stop refuses), then Set TR
  Dequeue Pointer past it. If the controller refuses that, the device
  is failed: its slot disabled, so nothing it had queued runs. Caller
  holds the transfer lock. True if it was finished meanwhile after all
  (its event came just now). }
function GiveUpTransfer(Device: PUsbDevice; ContextIndex: LongWord): Boolean;
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Target: LongWord;
  Ignored: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Result := (Device^.Pending.Count = 0) and not Device^.IsGone;
  ClearPendingTransfer(Device^.Pending);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if Result or Device^.IsGone then
    Exit;
  Target := (ContextIndex shl 16) or (Device^.SlotId shl 24);
  if not RunCommand(Controller, 0, (TrbTypeStopEndpoint shl TrbTypeShift) or Target, Ignored) then
    RunCommand(Controller, 0, (TrbTypeResetEndpoint shl TrbTypeShift) or Target, Ignored);
  if RunCommand(Controller, RingResumePointer(Device^.Rings[ContextIndex]),
       (TrbTypeSetDequeuePointer shl TrbTypeShift) or Target, Ignored) then
    Exit;
  ReportDeviceFailure(Device, 'a transfer could not be taken off its endpoint: the device is given up');
  DisableDeviceSlot(Controller, Device);
end;

{ Waits for the transfer queued on ContextIndex; a timeout gives it up
  (GiveUpTransfer). True if its event came. }
{ bus-timeout=N of driver.inject= for the driver of the device or of
  one of its interfaces: this transfer times out. }
function InjectTransferTimeout(Device: PUsbDevice): Boolean;
var
  Index: Integer;
  Node: PDeviceNode;
begin
  Result := False;
  if not FaultInjectionIsActive then
    Exit;
  for Index := -1 to MaximumUsbInterfaces - 1 do
  begin
    if Index < 0 then
      Node := Device^.Node
    else
      Node := Device^.InterfaceNodes[Index];
    if (Node <> nil) and (Node^.Driver <> nil) and CountInjectionEvent(Node^.Driver^.Name, InjectionBusTimeout) then
    begin
      SayInjection(Node^.Driver^.Name, InjectionBusTimeout, @Node^.Location[0]);
      Exit(True);
    end;
  end;
end;

{ The request watchdog for USB (driver-framework-recovery.md): a device
  whose transfers time out UsbTimeoutsBeforeRecovery times in a row,
  none finishing between, is reported to the recovery ladder, which
  restarts its drivers around a reset on its port (Drivers.UsbBus). A
  single timeout is the class driver's own business, as in Linux (a
  mouse that refuses a request, a storage device's BOT reset). }
procedure NoteTransferOutcome(Device: PUsbDevice; Finished: Boolean);
const
  UsbTimeoutsBeforeRecovery = 3;
begin
  if Finished then
  begin
    Device^.TimeoutsInRow := 0;
    Exit;
  end;
  Inc(Device^.TimeoutsInRow);
  if (Device^.TimeoutsInRow >= UsbTimeoutsBeforeRecovery) and (Device^.Node <> nil) and not Device^.IsGone then
  begin
    Device^.TimeoutsInRow := 0;
    Io.DeviceRecovery.ReportDeviceFailure(Device^.Node, DeviceFailureRequestHang,
      'its transfers timed out 3 times in a row');
  end;
end;

function WaitForTransfer(Device: PUsbDevice; ContextIndex: LongWord; TimeoutMilliseconds: LongWord = 0): Boolean;
var
  Controller: PXhciController;
  Injected: Boolean;
begin
  Controller := PXhciController(Device^.Controller);
  if TimeoutMilliseconds = 0 then
    TimeoutMilliseconds := TransferTimeoutMilliseconds;
  Injected := InjectTransferTimeout(Device);
  if Injected then
  begin
    { As a transfer that did not finish in time: taken off its
      endpoint, failed whatever the device did. }
    WaitForCompletion(Controller, Device^.TransferDone, 0);
    GiveUpTransfer(Device, ContextIndex);
    Result := False;
  end
  else
  begin
    Result := WaitForCompletion(Controller, Device^.TransferDone, TimeoutMilliseconds);
    if not Result then
      Result := GiveUpTransfer(Device, ContextIndex);
  end;
  if not Device^.IsGone then
    NoteTransferOutcome(Device, Result);
end;

{ Copies Length bytes from Buffer into the device's DMA pages. }
procedure CopyToDmaPages(Device: PUsbDevice; Buffer: Pointer; Length: LongWord);
var
  PageIndex: Integer;
  Chunk: LongWord;
begin
  { A gone device's pages may be freed (ReleaseGoneDeviceMemory): its
    transfer fails anyway. }
  if Device^.DmaPages[0] = nil then
    Exit;
  PageIndex := 0;
  while LongWord(PageIndex) * 4096 < Length do
  begin
    Chunk := Length - LongWord(PageIndex) * 4096;
    if Chunk > 4096 then
      Chunk := 4096;
    CopyMemory(Device^.DmaPages[PageIndex], PByte(Buffer) + PageIndex * 4096, Chunk);
    Inc(PageIndex);
  end;
end;

{ Copies Length bytes from the device's DMA pages to Buffer (nil:
  zeroes the pages' first Length bytes instead). }
procedure CopyFromDmaPages(Device: PUsbDevice; Buffer: Pointer; Length: LongWord);
var
  PageIndex: Integer;
  Chunk: LongWord;
begin
  if Device^.DmaPages[0] = nil then
    Exit;
  PageIndex := 0;
  while LongWord(PageIndex) * 4096 < Length do
  begin
    Chunk := Length - LongWord(PageIndex) * 4096;
    if Chunk > 4096 then
      Chunk := 4096;
    if Buffer = nil then
      FillMemory(Device^.DmaPages[PageIndex], Chunk, 0)
    else
      CopyMemory(PByte(Buffer) + PageIndex * 4096, Device^.DmaPages[PageIndex], Chunk);
    Inc(PageIndex);
  end;
end;

{ Queues Length bytes (at most UsbMaximumTransfer) of the device's DMA
  pages on the ring of ContextIndex as one TD: a TRB per page, chained,
  each with its TD Size, all noted as pending. FirstControl is the first
  TRB's type and flags (a control transfer's data stage), Control the
  others' (normal TRBs); Flags go on every TRB, LastFlags on the last.
  Caller holds the event lock. }
procedure QueueDataTrbs(Device: PUsbDevice; ContextIndex: LongWord; Length: LongWord; MaximumPacket: LongWord;
  FirstControl, Control, Flags, LastFlags: LongWord);
var
  Controller: PXhciController;
  PageIndex: Integer;
  Before: LongWord;
  Chunk: LongWord;
  TrbControl: LongWord;
  IsLast: Boolean;
begin
  Controller := PXhciController(Device^.Controller);
  PageIndex := 0;
  Before := 0;
  while Before < Length do
  begin
    Chunk := Length - Before;
    if Chunk > 4096 then
      Chunk := 4096;
    IsLast := Before + Chunk = Length;
    if PageIndex = 0 then
      TrbControl := FirstControl or Flags
    else
      TrbControl := Control or Flags;
    if IsLast then
      TrbControl := TrbControl or LastFlags
    else
      TrbControl := TrbControl or TrbChain;
    NotePending(Device, EnqueueTrb(Device^.Rings[ContextIndex], Device^.DmaPagesBusAddress[PageIndex],
      Chunk or XhciTdSizeField(Controller^.InterfaceVersion, Length, Before, Chunk, MaximumPacket, IsLast),
      TrbControl), Chunk);
    Before := Before + Chunk;
    Inc(PageIndex);
  end;
end;

function RunControlTransfer(Device: PUsbDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
const
  TransferTypeNoData = 0;
  TransferTypeOut = 2;
  TransferTypeIn = 3;
  DirectionIn = LongWord(1) shl 16;
var
  Controller: PXhciController;
  Setup: QWord;
  IsIn: Boolean;
  TransferType: LongWord;
  StatusDirection: LongWord;
  DataDirection: LongWord;
  StatusTrb: QWord;
  PreviousLevel: TPriorityLevel;
  Completed: Boolean;
begin
  Controller := PXhciController(Device^.Controller);
  IsIn := (RequestType and $80) <> 0;
  Setup := QWord(RequestType) or (QWord(Request) shl 8) or (QWord(Value) shl 16) or
    (QWord(Index) shl 32) or (QWord(Length) shl 48);
  if Length = 0 then
    TransferType := TransferTypeNoData
  else if IsIn then
    TransferType := TransferTypeIn
  else
    TransferType := TransferTypeOut;
  AcquireMutex(Device^.TransferLock);
  { What a device sends less of than asked for (a short packet) reads as
    zeros past its end, not as an earlier transfer's bytes. }
  if (Length > 0) and not IsIn then
    CopyToDmaPages(Device, Buffer, Length)
  else if Length > 0 then
    CopyFromDmaPages(Device, nil, Length);
  ResetEvent(Device^.TransferDone);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  { Checked under the event lock, which taking a device away holds. }
  if Device^.IsGone then
  begin
    ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
    ReleaseMutex(Device^.TransferLock);
    Exit(False);
  end;
  ClearPendingTransfer(Device^.Pending);
  { Every stage is noted: a stall ends the transfer with an event for the
    stage it hit. }
  NotePending(Device, EnqueueTrb(Device^.Rings[1], Setup, 8,
    (TrbTypeSetupStage shl TrbTypeShift) or TrbImmediateData or (TransferType shl 16)), 0);
  { The data stage: a data stage TRB, then normal TRBs for the pages
    past the first (a configuration descriptor may be longer than a
    page). }
  if Length > 0 then
  begin
    DataDirection := 0;
    if IsIn then
      DataDirection := DirectionIn;
    QueueDataTrbs(Device, 1, Length, Device^.ControlPacketSize, (TrbTypeDataStage shl TrbTypeShift) or DataDirection,
      TrbTypeNormal shl TrbTypeShift, 0, 0);
  end;
  { The status stage goes the other way (in, without data). }
  StatusDirection := DirectionIn;
  if (Length > 0) and IsIn then
    StatusDirection := 0;
  StatusTrb := EnqueueTrb(Device^.Rings[1], 0, 0,
    (TrbTypeStatusStage shl TrbTypeShift) or TrbInterruptOnCompletion or StatusDirection);
  NotePending(Device, StatusTrb, 0);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  RingDoorbell(Device, 1);
  Completed := WaitForTransfer(Device, 1);
  { A short IN data stage is a success (a controller may report it for
    the data stage even without Interrupt on Short Packet; the status
    stage follows it on the ring). }
  Result := Completed and ((Device^.EventCode = CompletionSuccess) or
    (IsIn and (Length > 0) and (Device^.EventCode = CompletionShortPacket)));
  if Completed and not Device^.IsGone and IsHaltingCompletion(Device^.EventCode) then
    RecoverHaltedEndpoint(Device, 1);
  if Result and (Length > 0) and IsIn then
    CopyFromDmaPages(Device, Buffer, Length);
  ReleaseMutex(Device^.TransferLock);
end;

{ True if Address names an open bulk endpoint, or interrupt OUT
  endpoint, of the device (both are fed by UsbBulkTransfer's normal
  TRBs); ContextIndex is its context. }
{ --- Holding a device up for a transfer --------------------------------------- }

{ A transfer to a device that may be suspended at runtime resumes it
  and holds it for the transfer (Linux's drivers take that hold
  themselves, usb_autopm_get_interface; here the transfer does, for
  every driver): not for its own runtime power routines (the runtime
  power thread), a device being set up (no node yet) or gone. The hold
  goes after the transfer, the idle delay starting again
  (usb_autopm_put_interface_async's mark_last_busy). Passive level. }
function HoldForTransfer(Device: PUsbDevice): PDeviceNode;
begin
  Result := nil;
  if Device^.IsGone or (Device^.Node = nil) or OnRuntimePowerThread then
    Exit;
  Result := Device^.Node;
  HoldDevicePower(Result);
end;

procedure ReleaseAfterTransfer(Node: PDeviceNode);
begin
  if Node <> nil then
    ReleaseDevicePower(Node);
end;

function UsbControlTransfer(Device: PUsbDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
var
  Held: PDeviceNode;
begin
  { A fenced driver's stale call (recovery's fence): not sent. }
  if NodeCallerIsFenced then
    Exit(False);
  Held := HoldForTransfer(Device);
  Result := RunControlTransfer(Device, RequestType, Request, Value, Index, Buffer, Length);
  ReleaseAfterTransfer(Held);
end;

function IsOpenBulkEndpoint(Device: PUsbDevice; Address: Byte; out ContextIndex: LongWord): Boolean;
begin
  Result := EndpointContextIndex(Address, ContextIndex) and (Device^.Rings[ContextIndex].Trbs <> nil) and
    (Device^.Endpoints[ContextIndex].EndpointType in [XhciEndpointBulkIn, XhciEndpointBulkOut,
      XhciEndpointInterruptOut]);
end;

function ProgramEndpoint(Device: PUsbDevice; ContextIndex: LongWord; DropFirst: Boolean = False): Boolean; forward;

{ The controller's side of an open bulk endpoint starts afresh, as the
  device's does when its halt is cleared (Linux's usb_reset_endpoint):
  Stop Endpoint (refused by one already stopped or halted, which is as
  good), then a Configure Endpoint that drops and adds it, its ring
  going on where the next TRB goes. Without it the two sides disagree
  after a halt is cleared on an endpoint that had not stalled (a
  Bulk-Only reset recovery): on USB 2 the device takes the next packet
  for a repeat and drops it, on USB 3 it waits for a sequence number
  that never comes. Caller holds the transfer lock. }
function ResetHostEndpoint(Device: PUsbDevice; ContextIndex: LongWord): Boolean;
var
  Ignored: LongWord;
begin
  RunCommand(PXhciController(Device^.Controller), 0,
    (TrbTypeStopEndpoint shl TrbTypeShift) or (ContextIndex shl 16) or (Device^.SlotId shl 24), Ignored);
  Result := ProgramEndpoint(Device, ContextIndex, True);
end;

function UsbClearEndpointHalt(Device: PUsbDevice; Address: Byte): Boolean;
const
  StandardToEndpoint = $02;
  RequestClearFeature = 1;
  FeatureEndpointHalt = 0;
var
  ContextIndex: LongWord;
begin
  if not UsbEndpointAddressIsValid(Address) then
    Exit(False);
  AcquireMutex(Device^.TransferLock);
  Result := UsbControlTransfer(Device, StandardToEndpoint, RequestClearFeature, FeatureEndpointHalt, Address,
    nil, 0);
  if Result and not Device^.IsGone and IsOpenBulkEndpoint(Device, Address, ContextIndex) then
    Result := ResetHostEndpoint(Device, ContextIndex);
  ReleaseMutex(Device^.TransferLock);
end;

{ The transfer waited for on ContextIndex ended with a transaction
  error: the controller already tried each transaction three times, but
  a USB 3 link's errors are often passing. The endpoint is reset keeping
  the transfer's state (Transfer State Preserve), so ringing its
  doorbell tries the failed TRB again, and the transfer is waited for
  anew (Linux's soft retry). Not for a device behind a transaction
  translator, whose hub would need its buffer cleared. True if the
  transfer was started again; Saved is its TRB list. }
function RetryAfterTransactionError(Device: PUsbDevice; ContextIndex: LongWord;
  const Saved: TPendingTransfer): Boolean;
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Ignored: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  Result := False;
  if Device^.IsGone or (Device^.Translator.HubSlot <> 0) then
    Exit;
  if not RunCommand(Controller, 0, (TrbTypeResetEndpoint shl TrbTypeShift) or TrbTransferStatePreserve or
       (ContextIndex shl 16) or (Device^.SlotId shl 24), Ignored) then
    Exit;
  ResetEvent(Device^.TransferDone);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Result := not Device^.IsGone;
  if Result then
    Device^.Pending := Saved;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if Result then
    RingDoorbell(Device, ContextIndex);
end;

function RunBulkTransfer(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
var
  Controller: PXhciController;
  ContextIndex: LongWord;
  IsIn: Boolean;
  Completed: Boolean;
  PreviousLevel: TPriorityLevel;
  Saved: TPendingTransfer;
  Retries: Integer;
begin
  Transferred := 0;
  Controller := PXhciController(Device^.Controller);
  IsIn := (EndpointAddress and $80) <> 0;
  if (Length = 0) or (Length > UsbMaximumTransfer) or
     not IsOpenBulkEndpoint(Device, EndpointAddress, ContextIndex) then
    Exit(UsbTransferFailed);
  AcquireMutex(Device^.TransferLock);
  if not IsIn then
    CopyToDmaPages(Device, Buffer, Length);
  ResetEvent(Device^.TransferDone);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  if Device^.IsGone then
  begin
    ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
    ReleaseMutex(Device^.TransferLock);
    Exit(UsbTransferFailed);
  end;
  ClearPendingTransfer(Device^.Pending);
  QueueDataTrbs(Device, ContextIndex, Length, Device^.Endpoints[ContextIndex].MaximumPacket,
    TrbTypeNormal shl TrbTypeShift, TrbTypeNormal shl TrbTypeShift, TrbInterruptOnShortPacket,
    TrbInterruptOnCompletion);
  Saved := Device^.Pending;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  RingDoorbell(Device, ContextIndex);
  Completed := WaitForTransfer(Device, ContextIndex, TimeoutMilliseconds);
  Retries := 0;
  while Completed and (Device^.EventCode = CompletionTransactionError) and (Retries < BulkSoftRetries) and
        RetryAfterTransactionError(Device, ContextIndex, Saved) do
  begin
    Inc(Retries);
    Completed := WaitForTransfer(Device, ContextIndex, TimeoutMilliseconds);
  end;
  if not Completed then
    Result := UsbTransferTimedOut
  else if (Device^.EventCode = CompletionSuccess) or (Device^.EventCode = CompletionShortPacket) then
    Result := UsbTransferDone
  else if not Device^.IsGone and IsHaltingCompletion(Device^.EventCode) then
  begin
    { The controller's side reset; the class driver clears the device's. }
    if RecoverHaltedEndpoint(Device, ContextIndex) and (Device^.EventCode = CompletionStall) then
      Result := UsbTransferStalled
    else
      Result := UsbTransferFailed;
  end
  else
    Result := UsbTransferFailed;
  if Result = UsbTransferDone then
  begin
    { What the event says moved: never more than was asked for. }
    Transferred := Device^.EventCompletedBytes;
    if Transferred > Length then
      Transferred := Length;
    if IsIn then
      CopyFromDmaPages(Device, Buffer, Transferred);
  end;
  ReleaseMutex(Device^.TransferLock);
end;

function UsbBulkTransfer(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
var
  Held: PDeviceNode;
begin
  if NodeCallerIsFenced then
  begin
    Transferred := 0;
    Exit(UsbTransferFailed);
  end;
  Held := HoldForTransfer(Device);
  Result := RunBulkTransfer(Device, EndpointAddress, Buffer, Length, Transferred, TimeoutMilliseconds);
  ReleaseAfterTransfer(Held);
end;

{ The streams of endpoint context ContextIndex, or nil. }
function StreamSetOf(Device: PUsbDevice; ContextIndex: LongWord): PXhciStreamSet;
var
  Index: Integer;
begin
  for Index := 0 to MaximumStreamEndpoints - 1 do
    if Device^.StreamSets[Index].ContextIndex = ContextIndex then
      Exit(@Device^.StreamSets[Index]);
  Result := nil;
end;

{ The input context's endpoint context ContextIndex as recorded in
  Device: its ring as it stands, or with streams its stream context
  array (MaxPStreams, LSA, the array's address; xhci_setup_streams_ep_
  input_ctx), each stream's entry at its ring's next TRB. }
procedure FillEndpointInput(Device: PUsbDevice; ContextIndex: LongWord);
var
  Context: PLongWord;
  StreamSet: PXhciStreamSet;
  Stream: LongInt;
  Entries: PQWord;
begin
  Context := InputEndpointContext(Device, ContextIndex);
  FillXhciEndpointContext(Context, Device^.Endpoints[ContextIndex], RingResumePointer(Device^.Rings[ContextIndex]));
  StreamSet := StreamSetOf(Device, ContextIndex);
  if StreamSet = nil then
    Exit;
  Entries := PQWord(StreamSet^.ArrayDma.Address);
  for Stream := 1 to LongInt(StreamSet^.Streams) - 1 do
    Entries[Stream * 2] := XhciStreamContextEntry(RingResumePointer(StreamSet^.Rings[Stream]) and not QWord(1),
      StreamSet^.Rings[Stream].Cycle);
  Context[0] := XhciStreamEndpointInfo(Context[0], StreamSet^.Contexts);
  Context[2] := LongWord(StreamSet^.ArrayDma.DeviceAddress and $FFFFFFF0);
  Context[3] := LongWord(StreamSet^.ArrayDma.DeviceAddress shr 32);
end;

{ Gives the controller endpoint context ContextIndex as recorded in
  Device (its ring as it stands): a Configure Endpoint command with the
  slot (for its context entries) and that endpoint. DropFirst: the
  endpoint is dropped and added in the same command (an open one
  starting afresh: its sequence number or data toggle back to 0). }
function ProgramEndpoint(Device: PUsbDevice; ContextIndex: LongWord; DropFirst: Boolean = False): Boolean;
var
  Slot: LongWord;
begin
  if ContextIndex > Device^.HighestContext then
    Device^.HighestContext := ContextIndex;
  FillMemory(Device^.InputContext, 4096, 0);
  if DropFirst then
    InputControlContext(Device)[0] := LongWord(1) shl ContextIndex;
  InputControlContext(Device)[1] := 1 or (LongWord(1) shl ContextIndex);
  CopyMemory(InputSlotContext(Device), Device^.OutputContext, 32);
  InputSlotContext(Device)[0] := (InputSlotContext(Device)[0] and not (LongWord($1F) shl 27)) or
    (Device^.HighestContext shl 27);
  FillEndpointInput(Device, ContextIndex);
  Result := RunCommand(PXhciController(Device^.Controller), Device^.InputContextBusAddress,
    (TrbTypeConfigureEndpoint shl TrbTypeShift) or (Device^.SlotId shl 24), Slot);
end;

{ Adds endpoint Address (of EndpointType, as its descriptor says: packet
  size, bInterval) with a fresh transfer ring, and records it. The
  context's other fields (burst, Mult, payload per interval, the
  interval as an exponent) come from the endpoint's descriptors in the
  configuration (Drivers.XhciContexts). Refuses endpoint 0 (whose
  contexts are the slot's and the control endpoint's), an endpoint
  already open, and one whose direction does not fit EndpointType (IN
  types are 5-7). A refused or failed endpoint leaves nothing behind. }
function ConfigureEndpointLocked(Device: PUsbDevice; Address: Byte; EndpointType: LongWord; MaximumPacket: Word;
  Interval: Byte): Boolean;
var
  ContextIndex: LongWord;
  Controller: PXhciController;
  Shape: TXhciEndpointShape;
begin
  Controller := PXhciController(Device^.Controller);
  if not EndpointContextIndex(Address, ContextIndex) or (Device^.Rings[ContextIndex].Trbs <> nil) or
     (((Address and $80) <> 0) <> (EndpointType >= 5)) or ((MaximumPacket and $7FF) = 0) or Device^.IsGone then
    Exit(False);
  if not AllocateProducerRing(Controller^.Dma, Device^.Rings[ContextIndex]) then
    Exit(False);
  FindXhciEndpointShape(Device^.Configuration, Device^.ConfigurationLength, Address, MaximumPacket, Shape);
  XhciEndpointSettings(Device^.Speed, EndpointType, Shape, Interval, Controller^.LargeEsit,
    Device^.Endpoints[ContextIndex]);
  Result := ProgramEndpoint(Device, ContextIndex);
  if Result then
    Exit;
  { Refused: the controller never took the ring (a Configure Endpoint
    that fails changes nothing). }
  ReportDeviceFailure(Device, 'the controller refused an endpoint');
  Device^.Endpoints[ContextIndex].EndpointType := 0;
  FreeProducerRing(Controller^.Dma, Device^.Rings[ContextIndex]);
end;

{ The memory of a device's endpoints is the controller's (its driver
  frees it when the device goes), whichever class driver opens them. }
function EnterControllerOwner(Device: PUsbDevice): TLedgerOwner;
var
  Node: PDeviceNode;
begin
  Node := PXhciController(Device^.Controller)^.Node;
  if Node <> nil then
    Result := EnterLedgerOwner(Node^.Id)
  else
    Result := EnterLedgerOwner(CurrentLedgerOwner);
end;

{ Under the transfer lock, so a device taken away meanwhile does not
  have its memory freed under it (ReleaseGoneDeviceMemory). }
function ConfigureEndpoint(Device: PUsbDevice; Address: Byte; EndpointType: LongWord; MaximumPacket: Word;
  Interval: Byte): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterControllerOwner(Device);
  AcquireMutex(Device^.TransferLock);
  Result := ConfigureEndpointLocked(Device, Address, EndpointType, MaximumPacket, Interval);
  ReleaseMutex(Device^.TransferLock);
  LeaveLedgerOwner(PreviousOwner);
end;

function UsbOpenBulkEndpoints(Device: PUsbDevice; InAddress, OutAddress: Byte;
  InMaximumPacket, OutMaximumPacket: Word): Boolean;
begin
  Result := ConfigureEndpoint(Device, InAddress, XhciEndpointBulkIn, InMaximumPacket, 0) and
    ConfigureEndpoint(Device, OutAddress, XhciEndpointBulkOut, OutMaximumPacket, 0);
end;

function UsbOpenBulkOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := ((Address and $80) = 0) and ConfigureEndpoint(Device, Address, XhciEndpointBulkOut, MaximumPacket, 0);
end;

function UsbOpenBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := ((Address and $80) <> 0) and ConfigureEndpoint(Device, Address, XhciEndpointBulkIn, MaximumPacket, 0);
end;

function UsbOpenInterruptOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
begin
  Result := ((Address and $80) = 0) and (MaximumPacket <= 1024) and
    ConfigureEndpoint(Device, Address, XhciEndpointInterruptOut, MaximumPacket, Interval);
end;

function UsbInterruptOutTransfer(Device: PUsbDevice; Address: Byte; Buffer: Pointer;
  Length: LongWord): TUsbTransferStatus;
var
  ContextIndex: LongWord;
  Transferred: LongWord;
begin
  if ((Address and $80) <> 0) or not EndpointContextIndex(Address, ContextIndex) or
     (Device^.Endpoints[ContextIndex].EndpointType <> XhciEndpointInterruptOut) then
    Exit(UsbTransferFailed);
  Result := UsbBulkTransfer(Device, Address, Buffer, Length, Transferred);
end;

{ --- Streams and queued transfers ------------------------------------------- }

function UsbDeviceCanDoStreams(Device: PUsbDevice): Boolean;
var
  Controller: PXhciController;
begin
  Controller := PXhciController(Device^.Controller);
  Result := (Device^.Speed >= UsbSpeedSuper) and
    XhciCanDoStreams(Controller^.CapabilityParameters1, Controller^.StreamsBroken);
end;

{ Gives a stream set's memory back (xhci_free_stream_info), once the
  controller no longer uses it. }
procedure FreeStreamSet(Controller: PXhciController; var StreamSet: TXhciStreamSet);
var
  Stream: LongInt;
begin
  if StreamSet.Rings <> nil then
  begin
    for Stream := 1 to LongInt(StreamSet.Streams) - 1 do
      FreeProducerRing(Controller^.Dma, StreamSet.Rings[Stream]);
    FreeKernelMemory(StreamSet.Rings);
  end;
  FreeDmaBuffer(StreamSet.ArrayDma);
  ZeroMemory(@StreamSet, SizeOf(StreamSet));
end;

{ Every stream set of the device, or those of Contexts (a mask of
  endpoint contexts), freed: the controller dropped them (the endpoints,
  the slot, or its contexts were made anew). }
procedure FreeStreamSets(Controller: PXhciController; Device: PUsbDevice; Contexts: LongWord);
var
  Index: Integer;
begin
  for Index := 0 to MaximumStreamEndpoints - 1 do
    if (Device^.StreamSets[Index].ContextIndex <> 0) and
       ((Contexts and (LongWord(1) shl Device^.StreamSets[Index].ContextIndex)) <> 0) then
      FreeStreamSet(Controller, Device^.StreamSets[Index]);
end;

{ Allocates a stream set for ContextIndex (xhci_alloc_stream_info): a
  stream context array of Contexts entries (zero past the streams, so a
  device asking for a stream not set up gets an error rather than a
  ring that never fills) and a ring a stream from 1. }
function AllocateStreamSet(Controller: PXhciController; ContextIndex: LongWord;
  constref Allocation: TStreamAllocation; out StreamSet: TXhciStreamSet): Boolean;
var
  Stream: LongInt;
begin
  ZeroMemory(@StreamSet, SizeOf(StreamSet));
  StreamSet.Streams := Allocation.Streams;
  StreamSet.Contexts := Allocation.Contexts;
  Result := AllocateDmaBuffer(Controller^.Dma, QWord(Allocation.Contexts) * 16, DmaShared, StreamSet.ArrayDma);
  if not Result then
    Exit;
  FillMemory(StreamSet.ArrayDma.Address, Allocation.Contexts * 16, 0);
  StreamSet.Rings := PProducerRing(AllocateZeroedKernelMemory(SizeOf(TProducerRing) * Allocation.Streams));
  Result := StreamSet.Rings <> nil;
  if Result then
    for Stream := 1 to LongInt(Allocation.Streams) - 1 do
      if not AllocateProducerRing(Controller^.Dma, StreamSet.Rings[Stream]) then
      begin
        Result := False;
        Break;
      end;
  if not Result then
  begin
    FreeStreamSet(Controller, StreamSet);
    Exit;
  end;
  StreamSet.ContextIndex := ContextIndex;
end;

{ One Configure Endpoint that drops and adds every context of Contexts
  as recorded (xhci_setup_input_ctx_for_config_ep with the same drop and
  add flags), each with or without its streams. Caller holds the
  transfer lock. }
function ReprogramEndpoints(Device: PUsbDevice; Contexts: LongWord): Boolean;
var
  ContextIndex: LongWord;
  Slot: LongWord;
begin
  FillMemory(Device^.InputContext, 4096, 0);
  InputControlContext(Device)[0] := Contexts;
  InputControlContext(Device)[1] := 1 or Contexts;
  CopyMemory(InputSlotContext(Device), Device^.OutputContext, 32);
  InputSlotContext(Device)[0] := (InputSlotContext(Device)[0] and not (LongWord($1F) shl 27)) or
    (Device^.HighestContext shl 27);
  for ContextIndex := 2 to MaximumEndpointContexts - 1 do
    if (Contexts and (LongWord(1) shl ContextIndex)) <> 0 then
      FillEndpointInput(Device, ContextIndex);
  Result := RunCommand(PXhciController(Device^.Controller), Device^.InputContextBusAddress,
    (TrbTypeConfigureEndpoint shl TrbTypeShift) or (Device^.SlotId shl 24), Slot);
end;

{ A queued transfer of the device on endpoint context ContextIndex in
  flight. Caller holds the event lock. }
function HasQueuedTransfer(Device: PUsbDevice; ContextIndex: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to MaximumQueuedTransfers - 1 do
    if (Device^.Queued[Index] <> nil) and (Device^.Queued[Index]^.ContextIndex = ContextIndex) then
      Exit(True);
  Result := False;
end;

function UsbAllocateStreams(Device: PUsbDevice; const Addresses: array of Byte;
  const EndpointStreams: array of LongWord; Count: Integer; Wanted: LongWord): LongInt;
var
  Controller: PXhciController;
  PreviousOwner: TLedgerOwner;
  PreviousLevel: TPriorityLevel;
  Allocation: TStreamAllocation;
  Usable: LongWord;
  Contexts: LongWord;
  ContextIndex: LongWord;
  Indices: array[0..MaximumStreamEndpoints - 1] of LongWord;
  Sets: array[0..MaximumStreamEndpoints - 1] of TXhciStreamSet;
  Free: array[0..MaximumStreamEndpoints - 1] of Integer;
  Index: Integer;
  Slot: Integer;
  Busy: Boolean;
begin
  Result := -1;
  Controller := PXhciController(Device^.Controller);
  if (Count <= 0) or (Count > MaximumStreamEndpoints) or not UsbDeviceCanDoStreams(Device) or
     not XhciCalculateStreams(Controller^.CapabilityParameters1, Controller^.StreamsBroken, Wanted,
       EndpointStreams, Count, Allocation, Usable) then
    Exit;
  PreviousOwner := EnterControllerOwner(Device);
  AcquireMutex(Device^.TransferLock);
  Contexts := 0;
  Busy := Device^.IsGone;
  for Index := 0 to Count - 1 do
  begin
    { xhci_check_streams_endpoint: an open bulk endpoint, without
      streams yet, nothing queued, named once. }
    if not IsOpenBulkEndpoint(Device, Addresses[Index], ContextIndex) or
       (Device^.Endpoints[ContextIndex].EndpointType = XhciEndpointInterruptOut) or
       (StreamSetOf(Device, ContextIndex) <> nil) or ((Contexts and (LongWord(1) shl ContextIndex)) <> 0) then
      Busy := True
    else
    begin
      Indices[Index] := ContextIndex;
      Contexts := Contexts or (LongWord(1) shl ContextIndex);
    end;
  end;
  if not Busy then
  begin
    PreviousLevel := AcquireSpinLock(Controller^.EventLock);
    for Index := 0 to Count - 1 do
      if HasQueuedTransfer(Device, Indices[Index]) then
        Busy := True;
    ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  end;
  { Room for the sets. }
  Slot := 0;
  for Index := 0 to MaximumStreamEndpoints - 1 do
    if (Device^.StreamSets[Index].ContextIndex = 0) and (Slot < Count) then
    begin
      Free[Slot] := Index;
      Inc(Slot);
    end;
  if Busy or (Slot < Count) then
  begin
    ReleaseMutex(Device^.TransferLock);
    LeaveLedgerOwner(PreviousOwner);
    Exit;
  end;
  for Index := 0 to Count - 1 do
    if not AllocateStreamSet(Controller, Indices[Index], Allocation, Sets[Index]) then
    begin
      for Slot := 0 to Index - 1 do
        FreeStreamSet(Controller, Sets[Slot]);
      ReleaseMutex(Device^.TransferLock);
      LeaveLedgerOwner(PreviousOwner);
      Exit;
    end;
  for Index := 0 to Count - 1 do
    Device^.StreamSets[Free[Index]] := Sets[Index];
  if ReprogramEndpoints(Device, Contexts) then
    Result := LongInt(Usable)
  else
  begin
    { Refused: the endpoints keep their ordinary rings. }
    ReportDeviceFailure(Device, 'the controller refused its endpoints'' streams');
    for Index := 0 to Count - 1 do
      FreeStreamSet(Controller, Device^.StreamSets[Free[Index]]);
  end;
  ReleaseMutex(Device^.TransferLock);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure UsbFreeStreams(Device: PUsbDevice; const Addresses: array of Byte; Count: Integer);
var
  Controller: PXhciController;
  Contexts: LongWord;
  ContextIndex: LongWord;
  Index: Integer;
  Detached: array[0..MaximumStreamEndpoints - 1] of TXhciStreamSet;
  DetachedCount: Integer;
  StreamSet: PXhciStreamSet;
begin
  Controller := PXhciController(Device^.Controller);
  AcquireMutex(Device^.TransferLock);
  Contexts := 0;
  DetachedCount := 0;
  for Index := 0 to Count - 1 do
  begin
    if not EndpointContextIndex(Addresses[Index], ContextIndex) then
      Continue;
    StreamSet := StreamSetOf(Device, ContextIndex);
    if StreamSet = nil then
      Continue;
    Detached[DetachedCount] := StreamSet^;
    Inc(DetachedCount);
    ZeroMemory(StreamSet, SizeOf(StreamSet^));
    Contexts := Contexts or (LongWord(1) shl ContextIndex);
  end;
  if (Contexts <> 0) and not Device^.IsGone and (Device^.InputContext <> nil) and
     not ReprogramEndpoints(Device, Contexts) then
  begin
    { The controller keeps its streams: so do the endpoints. }
    ReportDeviceFailure(Device, 'the controller would not take its endpoints'' streams away');
    for Index := 0 to DetachedCount - 1 do
      for ContextIndex := 0 to MaximumStreamEndpoints - 1 do
        if Device^.StreamSets[ContextIndex].ContextIndex = 0 then
        begin
          Device^.StreamSets[ContextIndex] := Detached[Index];
          Break;
        end;
    DetachedCount := 0;
  end;
  for Index := 0 to DetachedCount - 1 do
    FreeStreamSet(Controller, Detached[Index]);
  ReleaseMutex(Device^.TransferLock);
end;

{ The ring a queued transfer goes on: the endpoint's own, or its
  stream's (nil if that is not set up: stream 0 on an endpoint with
  streams, or a stream past them). }
function QueuedTransferRing(Device: PUsbDevice; ContextIndex, StreamId: LongWord): PProducerRing;
var
  StreamSet: PXhciStreamSet;
begin
  StreamSet := StreamSetOf(Device, ContextIndex);
  if StreamSet = nil then
  begin
    if StreamId <> 0 then
      Exit(nil);
    Exit(@Device^.Rings[ContextIndex]);
  end;
  if (StreamId = 0) or (StreamId >= StreamSet^.Streams) then
    Exit(nil);
  Result := @StreamSet^.Rings[StreamId];
end;

{ The TRBs a buffer of Length bytes at BusAddress takes: pieces of at
  most 64 KiB that cross no 64 KiB line. }
function QueuedTrbCount(BusAddress: QWord; Length: LongWord): Integer;
var
  Done: LongWord;
  Piece: LongWord;
begin
  Result := 0;
  Done := 0;
  while Done < Length do
  begin
    Piece := LongWord($10000 - ((BusAddress + Done) and $FFFF));
    if Piece > Length - Done then
      Piece := Length - Done;
    Done := Done + Piece;
    Inc(Result);
  end;
end;

function UsbQueueBulkTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer): Boolean;
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  ContextIndex: LongWord;
  Ring: PProducerRing;
  Index: Integer;
  Free: Integer;
  Done: LongWord;
  Piece: LongWord;
  Control: LongWord;
  IsLast: Boolean;
  Trb: QWord;
begin
  Result := False;
  Controller := PXhciController(Device^.Controller);
  Transfer^.InFlight := False;
  Transfer^.Code := 0;
  Transfer^.Transferred := 0;
  ClearPendingTransfer(Transfer^.Pending);
  InitializeEvent(Transfer^.Done, EventKindNotification, False);
  if NodeCallerIsFenced or (Transfer^.Length = 0) or (Transfer^.Length > UsbMaximumQueuedTransfer) or
     not IsOpenBulkEndpoint(Device, Transfer^.Address, ContextIndex) or
     (QueuedTrbCount(Transfer^.BusAddress, Transfer^.Length) > MaximumPendingTrbs) then
    Exit;
  Transfer^.ContextIndex := ContextIndex;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Ring := QueuedTransferRing(Device, ContextIndex, Transfer^.StreamId);
  Free := -1;
  for Index := 0 to MaximumQueuedTransfers - 1 do
    if Device^.Queued[Index] = nil then
    begin
      Free := Index;
      Break;
    end;
  if Device^.IsGone or (Ring = nil) or (Ring^.Trbs = nil) or (Free < 0) or (Device^.Endpoints[ContextIndex].EndpointType = 0) then
  begin
    ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
    Exit;
  end;
  Done := 0;
  while Done < Transfer^.Length do
  begin
    Piece := LongWord($10000 - ((Transfer^.BusAddress + Done) and $FFFF));
    if Piece > Transfer^.Length - Done then
      Piece := Transfer^.Length - Done;
    IsLast := Done + Piece = Transfer^.Length;
    Control := (TrbTypeNormal shl TrbTypeShift) or TrbInterruptOnShortPacket;
    if IsLast then
      Control := Control or TrbInterruptOnCompletion
    else
      Control := Control or TrbChain;
    Trb := EnqueueTrb(Ring^, Transfer^.BusAddress + Done,
      Piece or XhciTdSizeField(Controller^.InterfaceVersion, Transfer^.Length, Done, Piece,
        Device^.Endpoints[ContextIndex].MaximumPacket, IsLast), Control);
    NotePendingTrb(Transfer^.Pending, Trb, Piece);
    Done := Done + Piece;
  end;
  Transfer^.InFlight := True;
  Device^.Queued[Free] := Transfer;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  FullMemoryBarrier;
  Controller^.Doorbells[Device^.SlotId] := XhciDoorbellValue(ContextIndex, Transfer^.StreamId);
  Result := True;
end;

{ Rings the doorbell of every stream (or the endpoint itself) with a
  queued transfer in flight on ContextIndex: after a stop or a reset the
  endpoint runs again only for a doorbell (ring_doorbell_for_active_rings). }
procedure RingActiveStreams(Device: PUsbDevice; ContextIndex: LongWord);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Streams: array[0..MaximumQueuedTransfers - 1] of LongWord;
  Count: Integer;
begin
  Controller := PXhciController(Device^.Controller);
  Count := 0;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  for Index := 0 to MaximumQueuedTransfers - 1 do
    if (Device^.Queued[Index] <> nil) and (Device^.Queued[Index]^.ContextIndex = ContextIndex) then
    begin
      Streams[Count] := Device^.Queued[Index]^.StreamId;
      Inc(Count);
    end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  for Index := 0 to Count - 1 do
  begin
    FullMemoryBarrier;
    Controller^.Doorbells[Device^.SlotId] := XhciDoorbellValue(ContextIndex, Streams[Index]);
  end;
end;

{ Set TR Dequeue Pointer for the transfer's ring (its stream's), past
  everything queued on it. }
function MoveQueuedRingPast(Device: PUsbDevice; Transfer: PUsbQueuedTransfer): Boolean;
var
  Ring: PProducerRing;
  Ignored: LongWord;
begin
  Ring := QueuedTransferRing(Device, Transfer^.ContextIndex, Transfer^.StreamId);
  if (Ring = nil) or (Ring^.Trbs = nil) then
    Exit(False);
  Result := RunCommandWithStatus(PXhciController(Device^.Controller),
    XhciSetDequeueParameter(RingResumePointer(Ring^), Transfer^.StreamId), XhciSetDequeueStatus(Transfer^.StreamId),
    (TrbTypeSetDequeuePointer shl TrbTypeShift) or (Transfer^.ContextIndex shl 16) or (Device^.SlotId shl 24),
    Ignored);
end;

function UsbWaitQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer;
  TimeoutMilliseconds: LongWord): Boolean;
var
  Controller: PXhciController;
  Ignored: LongWord;
  Wait: QWord;
begin
  Controller := PXhciController(Device^.Controller);
  Wait := TimeoutMilliseconds;
  if Wait = 0 then
    Wait := High(LongWord);
  Result := WaitForCompletion(Controller, Transfer^.Done, Wait) or not Transfer^.InFlight;
  if not Result then
    Exit;
  if Device^.IsGone or not IsHaltingCompletion(Transfer^.Code) then
    Exit;
  { xhci_handle_halted_endpoint: Reset Endpoint, the halted ring moved
    past the transfer, the endpoint's other streams started again. }
  AcquireMutex(Device^.TransferLock);
  RunCommand(Controller, 0, (TrbTypeResetEndpoint shl TrbTypeShift) or (Transfer^.ContextIndex shl 16) or
    (Device^.SlotId shl 24), Ignored);
  MoveQueuedRingPast(Device, Transfer);
  ReleaseMutex(Device^.TransferLock);
  RingActiveStreams(Device, Transfer^.ContextIndex);
end;

function UsbQueuedTransferStatus(const Transfer: TUsbQueuedTransfer): TUsbTransferStatus;
begin
  case Transfer.Code of
    CompletionSuccess, CompletionShortPacket: Result := UsbTransferDone;
    CompletionStall: Result := UsbTransferStalled;
    CompletionStopped, CompletionStoppedLengthInvalid: Result := UsbTransferTimedOut;
  else
    Result := UsbTransferFailed;
  end;
end;

procedure UsbCancelQueuedTransfer(Device: PUsbDevice; Transfer: PUsbQueuedTransfer);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Ignored: LongWord;
  Target: LongWord;
  Other: PUsbQueuedTransfer;
begin
  Controller := PXhciController(Device^.Controller);
  if not Transfer^.InFlight then
    Exit;
  AcquireMutex(Device^.TransferLock);
  Target := (Transfer^.ContextIndex shl 16) or (Device^.SlotId shl 24);
  if not Device^.IsGone and
     not RunCommand(Controller, 0, (TrbTypeStopEndpoint shl TrbTypeShift) or Target, Ignored) then
    { Halted meanwhile (a stop is refused then). }
    RunCommand(Controller, 0, (TrbTypeResetEndpoint shl TrbTypeShift) or Target, Ignored);
  { It, and whatever else is queued on the same ring, no longer counts. }
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  for Index := 0 to MaximumQueuedTransfers - 1 do
  begin
    Other := Device^.Queued[Index];
    if (Other = nil) or (Other^.ContextIndex <> Transfer^.ContextIndex) or
       (Other^.StreamId <> Transfer^.StreamId) then
      Continue;
    Device^.Queued[Index] := nil;
    Other^.InFlight := False;
    Other^.Code := CompletionStopped;
    Other^.Transferred := 0;
    ClearPendingTransfer(Other^.Pending);
    SignalEvent(Other^.Done);
  end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if not Device^.IsGone and not MoveQueuedRingPast(Device, Transfer) then
  begin
    ReportDeviceFailure(Device, 'a transfer could not be taken off its endpoint: the device is given up');
    DisableDeviceSlot(Controller, Device);
  end;
  ReleaseMutex(Device^.TransferLock);
  if not Device^.IsGone then
    RingActiveStreams(Device, Transfer^.ContextIndex);
end;

{ True if one of the device's interrupt pipes reads endpoint context
  ContextIndex already. }
function HasInterruptPipe(Device: PUsbDevice; ContextIndex: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    if Device^.InterruptPipes[Index].ContextIndex = ContextIndex then
      Exit(True);
  Result := False;
end;

function StartInterruptInLocked(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Pipe: ^TUsbInterruptPipe;
  ContextIndex: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  if Device^.IsGone or (Device^.InterruptPipeCount = MaximumInterruptPipes) or ((Address and $80) = 0) or
     not EndpointContextIndex(Address, ContextIndex) or HasInterruptPipe(Device, ContextIndex) or
     (MaximumPacket = 0) or (MaximumPacket > 1024) then
    Exit(False);
  { Filled before it counts: the event processing looks at the pipes
    counted. }
  Pipe := @Device^.InterruptPipes[Device^.InterruptPipeCount];
  if not AllocateDmaBuffer(Controller^.Dma, PageSize, DmaShared, Pipe^.BufferDma) then
    Exit(False);
  Pipe^.Buffer := Pipe^.BufferDma.Address;
  Pipe^.BufferBusAddress := Pipe^.BufferDma.DeviceAddress;
  if not ConfigureEndpoint(Device, Address, XhciEndpointInterruptIn, MaximumPacket, Interval) then
  begin
    FreeDmaBuffer(Pipe^.BufferDma);
    Pipe^.Buffer := nil;
    Exit(False);
  end;
  Pipe^.ContextIndex := ContextIndex;
  Pipe^.Length := MaximumPacket;
  Pipe^.Handler := Handler;
  Pipe^.HandlerContext := Context;
  Pipe^.Trb := 0;
  Pipe^.NeedsRecovery := False;
  Pipe^.Failures := 0;
  Pipe^.HoldAsked := False;
  Pipe^.Held := False;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Inc(Device^.InterruptPipeCount);
  QueueInterruptRead(Device, Pipe^);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  Result := True;
end;

function UsbStartInterruptIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterControllerOwner(Device);
  AcquireMutex(Device^.TransferLock);
  Result := StartInterruptInLocked(Device, Address, MaximumPacket, Interval, Handler, Context);
  ReleaseMutex(Device^.TransferLock);
  LeaveLedgerOwner(PreviousOwner);
end;

function StartBulkInLocked(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Pipe: ^TUsbInterruptPipe;
  ContextIndex: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  if Device^.IsGone or (Device^.InterruptPipeCount = MaximumInterruptPipes) or ((Address and $80) = 0) or
     not EndpointContextIndex(Address, ContextIndex) or HasInterruptPipe(Device, ContextIndex) or
     (MaximumPacket = 0) or (Length = 0) or (Length > PageSize) then
    Exit(False);
  Pipe := @Device^.InterruptPipes[Device^.InterruptPipeCount];
  if not AllocateDmaBuffer(Controller^.Dma, PageSize, DmaShared, Pipe^.BufferDma) then
    Exit(False);
  Pipe^.Buffer := Pipe^.BufferDma.Address;
  Pipe^.BufferBusAddress := Pipe^.BufferDma.DeviceAddress;
  if not ConfigureEndpoint(Device, Address, XhciEndpointBulkIn, MaximumPacket, 0) then
  begin
    FreeDmaBuffer(Pipe^.BufferDma);
    Pipe^.Buffer := nil;
    Exit(False);
  end;
  Pipe^.ContextIndex := ContextIndex;
  Pipe^.Length := Length;
  Pipe^.Handler := Handler;
  Pipe^.HandlerContext := Context;
  Pipe^.Trb := 0;
  Pipe^.NeedsRecovery := False;
  Pipe^.Failures := 0;
  Pipe^.HoldAsked := False;
  Pipe^.Held := False;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Inc(Device^.InterruptPipeCount);
  QueueInterruptRead(Device, Pipe^);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  Result := True;
end;

{ The pipe reading endpoint Address, nil if none. Caller holds the
  event lock (or is the pipe's handler). }
function PipeOfAddress(Device: PUsbDevice; Address: Byte): PUsbInterruptPipe;
var
  ContextIndex: LongWord;
  Index: Integer;
begin
  Result := nil;
  if not EndpointContextIndex(Address, ContextIndex) then
    Exit;
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    if Device^.InterruptPipes[Index].ContextIndex = ContextIndex then
      Exit(@Device^.InterruptPipes[Index]);
end;

procedure UsbHoldReports(Device: PUsbDevice; Address: Byte);
var
  Pipe: PUsbInterruptPipe;
begin
  Pipe := PipeOfAddress(Device, Address);
  if Pipe <> nil then
    Pipe^.HoldAsked := True;
end;

procedure UsbReleaseReports(Device: PUsbDevice; Address: Byte);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Pipe: PUsbInterruptPipe;
begin
  Controller := PXhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Pipe := PipeOfAddress(Device, Address);
  if Pipe <> nil then
  begin
    Pipe^.HoldAsked := False;
    if Pipe^.Held and not Device^.IsGone and (Pipe^.Trb = 0) and not Pipe^.NeedsRecovery then
    begin
      Pipe^.Held := False;
      QueueInterruptRead(Device, Pipe^);
    end;
  end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
end;

function UsbStartBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterControllerOwner(Device);
  AcquireMutex(Device^.TransferLock);
  Result := StartBulkInLocked(Device, Address, MaximumPacket, Length, Handler, Context);
  ReleaseMutex(Device^.TransferLock);
  LeaveLedgerOwner(PreviousOwner);
end;

{ The stream's shape from the endpoint context just programmed. }
procedure IsochronousShapeOf(Device: PUsbDevice; ContextIndex: LongWord; IsInput: Boolean;
  Limit, InterruptEvery: Integer; out Shape: TIsochronousShape);
begin
  Shape.IsInput := IsInput;
  Shape.Limit := Limit;
  Shape.InterruptEvery := InterruptEvery;
  Shape.MaximumPacket := Device^.Endpoints[ContextIndex].MaximumPacket;
  Shape.MaximumBurst := Device^.Endpoints[ContextIndex].MaximumBurst;
  Shape.IsSuperSpeed := UsbSpeedIsSuper(Device^.Speed);
  Shape.IsVersionOneOrLater := PXhciController(Device^.Controller)^.InterfaceVersion >= $100;
end;

{ A free stream slot of the device, -1 if none or if a stream is open
  on endpoint context ContextIndex already. }
function FreeIsochronousStream(Device: PUsbDevice; ContextIndex: LongWord): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := MaximumIsochronousStreams - 1 downto 0 do
    if Device^.IsochronousContexts[Index] = 0 then
      Result := Index
    else if Device^.IsochronousContexts[Index] = ContextIndex then
      Exit(-1);
end;

function UsbOpenIsochronousOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
var
  ContextIndex: LongWord;
  Shape: TIsochronousShape;
  Stream: Integer;
  Held: PDeviceNode;
begin
  if (MaximumPacket = 0) or ((Address and $80) <> 0) or not EndpointContextIndex(Address, ContextIndex) then
    Exit(False);
  Stream := FreeIsochronousStream(Device, ContextIndex);
  if Stream < 0 then
    Exit(False);
  { Up for it (a stream holds it from then on: Drivers.UsbPower's
    check). }
  Held := HoldForTransfer(Device);
  Result := ConfigureEndpoint(Device, Address, XhciEndpointIsochronousOut, MaximumPacket, Interval);
  ReleaseAfterTransfer(Held);
  if not Result then
    Exit;
  IsochronousShapeOf(Device, ContextIndex, False, PacketsInFlight, 1, Shape);
  InitializeIsochronousStream(Device^.Isochronous[Stream], Device^.Rings[ContextIndex],
    @PXhciController(Device^.Controller)^.Dma, Shape, Routines, Context);
  Device^.IsochronousContexts[Stream] := ContextIndex;
end;

function UsbOpenIsochronousIn(Device: PUsbDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
var
  ContextIndex: LongWord;
  Shape: TIsochronousShape;
  Stream: Integer;
  Held: PDeviceNode;
begin
  if ((RawMaximumPacket and $7FF) = 0) or ((Address and $80) = 0) or
     not EndpointContextIndex(Address, ContextIndex) then
    Exit(False);
  Stream := FreeIsochronousStream(Device, ContextIndex);
  if Stream < 0 then
    Exit(False);
  Held := HoldForTransfer(Device);
  Result := ConfigureEndpoint(Device, Address, XhciEndpointIsochronousIn, RawMaximumPacket, Interval);
  ReleaseAfterTransfer(Held);
  if not Result then
    Exit;
  IsochronousShapeOf(Device, ContextIndex, True, Limit, InterruptEvery, Shape);
  InitializeIsochronousStream(Device^.Isochronous[Stream], Device^.Rings[ContextIndex],
    @PXhciController(Device^.Controller)^.Dma, Shape, Routines, Context);
  Device^.IsochronousContexts[Stream] := ContextIndex;
end;

{ Drops endpoint context ContextIndex from the device (a Configure
  Endpoint with only its drop flag and the slot, whose context entries
  shrink to the highest endpoint still open). }
function DropEndpoint(Device: PUsbDevice; ContextIndex: LongWord): Boolean;
var
  Slot: LongWord;
  Highest: LongWord;
  Index: LongWord;
begin
  AcquireMutex(Device^.TransferLock);
  if Device^.IsGone then
  begin
    ReleaseMutex(Device^.TransferLock);
    Exit(False);
  end;
  Device^.Endpoints[ContextIndex].EndpointType := 0;
  Highest := 1;
  for Index := 2 to MaximumEndpointContexts - 1 do
    if Device^.Endpoints[Index].EndpointType <> 0 then
      Highest := Index;
  Device^.HighestContext := Highest;
  FillMemory(Device^.InputContext, 4096, 0);
  InputControlContext(Device)[0] := LongWord(1) shl ContextIndex;
  InputControlContext(Device)[1] := 1;
  CopyMemory(InputSlotContext(Device), Device^.OutputContext, 32);
  InputSlotContext(Device)[0] := (InputSlotContext(Device)[0] and not (LongWord($1F) shl 27)) or (Highest shl 27);
  Result := RunCommand(PXhciController(Device^.Controller), Device^.InputContextBusAddress,
    (TrbTypeConfigureEndpoint shl TrbTypeShift) or (Device^.SlotId shl 24), Slot);
  ReleaseMutex(Device^.TransferLock);
end;

procedure CloseIsochronousStream(Device: PUsbDevice; Stream: Integer);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  ContextIndex: LongWord;
  Ignored: LongWord;
  Dropped: Boolean;
begin
  Controller := PXhciController(Device^.Controller);
  ContextIndex := Device^.IsochronousContexts[Stream];
  if ContextIndex = 0 then
    Exit;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Device^.Isochronous[Stream].Streaming := False;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  { Stopped, then dropped: the controller lets go of the ring (a stop
    refused by an endpoint already stopped is as good). A gone device's
    rings are freed with it, once its slot is surely disabled. }
  Dropped := False;
  if not Device^.IsGone then
  begin
    RunCommand(Controller, 0, (TrbTypeStopEndpoint shl TrbTypeShift) or (ContextIndex shl 16) or
      (Device^.SlotId shl 24), Ignored);
    Dropped := DropEndpoint(Device, ContextIndex);
    if not Dropped then
      ReportDeviceFailure(Device, 'the controller would not drop an isochronous endpoint');
  end;
  Device^.Endpoints[ContextIndex].EndpointType := 0;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Device^.IsochronousContexts[Stream] := 0;
  FinishStoppedIsochronousStream(Device^.Isochronous[Stream]);
  ReleaseIsochronousStream(Device^.Isochronous[Stream]);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  { A ring the controller may still hold is kept (the endpoint can then
    not be opened again: ConfigureEndpoint refuses one with a ring). }
  if Dropped then
    FreeProducerRing(Controller^.Dma, Device^.Rings[ContextIndex]);
end;

procedure UsbCloseIsochronous(Device: PUsbDevice);
var
  Stream: Integer;
begin
  for Stream := 0 to MaximumIsochronousStreams - 1 do
    CloseIsochronousStream(Device, Stream);
end;

procedure UsbCloseIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
var
  Stream: Integer;
  ContextIndex: LongWord;
begin
  if not EndpointContextIndex(Address, ContextIndex) then
    Exit;
  for Stream := 0 to MaximumIsochronousStreams - 1 do
    if Device^.IsochronousContexts[Stream] = ContextIndex then
      CloseIsochronousStream(Device, Stream);
end;

function UsbCurrentFrame(Device: PUsbDevice): LongWord;
const
  MicroframeIndexRegister = 0;
begin
  Result := (Read32(PXhciController(Device^.Controller)^.Runtime, MicroframeIndexRegister) shr 3) and $7FF;
end;

{ The open endpoint contexts of the device whose endpoints belong to the
  interface (bit N for context N). }
function InterfaceContexts(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): LongWord;
var
  ContextIndex: LongWord;
  Address: Byte;
begin
  Result := 0;
  for ContextIndex := 2 to MaximumEndpointContexts - 1 do
  begin
    if Device^.Rings[ContextIndex].Trbs = nil then
      Continue;
    Address := Byte(ContextIndex div 2);
    if (ContextIndex and 1) <> 0 then
      Address := Address or $80;
    if UsbInterfaceHasEndpoint(Device^.Configuration, Device^.ConfigurationLength, UsbInterface^, Address) then
      Result := Result or (LongWord(1) shl ContextIndex);
  end;
end;

{ Takes the interrupt and bulk IN pipes of the contexts in Contexts off
  the device's list, their buffers into Freed; finishes isochronous
  streams on them as stopped. Under the event lock: no report is handed
  to a pipe taken off. Returns how many buffers. }
function TakePipesOff(Device: PUsbDevice; Contexts: LongWord; var Freed: array of TDmaBuffer): Integer;
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Kept: Integer;
  Stream: Integer;
begin
  Result := 0;
  Controller := PXhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Kept := 0;
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    if (Contexts and (LongWord(1) shl Device^.InterruptPipes[Index].ContextIndex)) <> 0 then
    begin
      Freed[Result] := Device^.InterruptPipes[Index].BufferDma;
      Inc(Result);
    end
    else
    begin
      if Kept <> Index then
        Device^.InterruptPipes[Kept] := Device^.InterruptPipes[Index];
      Inc(Kept);
    end;
  { The entries closed up over go: their handlers are a driver's. }
  for Index := Kept to Device^.InterruptPipeCount - 1 do
    ZeroMemory(@Device^.InterruptPipes[Index], SizeOf(Device^.InterruptPipes[Index]));
  Device^.InterruptPipeCount := Kept;
  for Stream := 0 to MaximumIsochronousStreams - 1 do
    if (Device^.IsochronousContexts[Stream] <> 0) and
       ((Contexts and (LongWord(1) shl Device^.IsochronousContexts[Stream])) <> 0) then
    begin
      Device^.Isochronous[Stream].Streaming := False;
      Device^.IsochronousContexts[Stream] := 0;
      FinishStoppedIsochronousStream(Device^.Isochronous[Stream]);
      ReleaseIsochronousStream(Device^.Isochronous[Stream]);
    end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
end;

{ One Configure Endpoint dropping every context in Contexts (the slot's
  context entries shrink to the highest left). }
function DropEndpointsLocked(Device: PUsbDevice; Contexts: LongWord): Boolean;
var
  Slot: LongWord;
  Highest: LongWord;
  Index: LongWord;
begin
  for Index := 2 to MaximumEndpointContexts - 1 do
    if (Contexts and (LongWord(1) shl Index)) <> 0 then
      Device^.Endpoints[Index].EndpointType := 0;
  Highest := 1;
  for Index := 2 to MaximumEndpointContexts - 1 do
    if Device^.Endpoints[Index].EndpointType <> 0 then
      Highest := Index;
  Device^.HighestContext := Highest;
  FillMemory(Device^.InputContext, 4096, 0);
  InputControlContext(Device)[0] := Contexts;
  InputControlContext(Device)[1] := 1;
  CopyMemory(InputSlotContext(Device), Device^.OutputContext, 32);
  InputSlotContext(Device)[0] := (InputSlotContext(Device)[0] and not (LongWord($1F) shl 27)) or (Highest shl 27);
  Result := RunCommand(PXhciController(Device^.Controller), Device^.InputContextBusAddress,
    (TrbTypeConfigureEndpoint shl TrbTypeShift) or (Device^.SlotId shl 24), Slot);
end;

var
  { usbdropfault=LOCATION (a device node's, "1-8.1"): the first
    interface drop of the device there fails, as a controller refusing
    it would (the test of the path that keeps the endpoints' memory). }
  DropFaultRead: Boolean;
  DropFaultLocation: array[0..31] of Char;
  DropFaultArmed: Boolean;

function DropFaultInjected(Device: PUsbDevice): Boolean;
begin
  if not DropFaultRead then
  begin
    DropFaultRead := True;
    DropFaultArmed := GetKernelOptionValue('usbdropfault', @DropFaultLocation[0], SizeOf(DropFaultLocation));
  end;
  Result := DropFaultArmed and (Device^.Node <> nil) and TextIsEqual(@Device^.Node^.Location[0], @DropFaultLocation[0]);
  if Result then
    DropFaultArmed := False;
end;

{ Endpoints the controller would not drop: their rings and the buffers
  of their pipes stay with the device (it may still write them), freed
  with its other DMA memory; the kernel's in the ledger from now on, so
  the interface's driver, which stops, is not charged with them. }
procedure HoldUndroppedMemory(Device: PUsbDevice; Contexts: LongWord; const Freed: array of TDmaBuffer;
  FreedCount: Integer);
var
  Index: Integer;
  ContextIndex: LongWord;
begin
  for Index := 0 to FreedCount - 1 do
  begin
    LedgerHandOver(DeviceLedgerDmaBuffer, Freed[Index].Physical, LedgerOwnerKernel);
    LedgerHandOver(DeviceLedgerDmaMapping, Freed[Index].DeviceAddress, LedgerOwnerKernel);
    if Device^.HeldBufferCount < MaximumInterruptPipes then
    begin
      Device^.HeldBuffers[Device^.HeldBufferCount] := Freed[Index];
      Inc(Device^.HeldBufferCount);
    end;
  end;
  for ContextIndex := 2 to MaximumEndpointContexts - 1 do
    if ((Contexts and (LongWord(1) shl ContextIndex)) <> 0) and (Device^.Rings[ContextIndex].Trbs <> nil) then
    begin
      LedgerHandOver(DeviceLedgerDmaBuffer, Device^.Rings[ContextIndex].Physical, LedgerOwnerKernel);
      LedgerHandOver(DeviceLedgerDmaMapping, Device^.Rings[ContextIndex].BusAddress, LedgerOwnerKernel);
    end;
end;

procedure UsbDisableInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
var
  Controller: PXhciController;
  Contexts: LongWord;
  ContextIndex: LongWord;
  Freed: array[0..MaximumInterruptPipes - 1] of TDmaBuffer;
  FreedCount: Integer;
  Index: Integer;
  Ignored: LongWord;
  Dropped: Boolean;
begin
  if (Device = nil) or (UsbInterface = nil) then
    Exit;
  Controller := PXhciController(Device^.Controller);
  { A transfer runs under the transfer lock: the interface's last one
    finished (or failed) before this goes on. }
  AcquireMutex(Device^.TransferLock);
  Contexts := InterfaceContexts(Device, UsbInterface);
  { A gone device's endpoints go with all its memory (its slot may not
    be disabled yet). }
  if (Contexts = 0) or Device^.IsGone then
  begin
    ReleaseMutex(Device^.TransferLock);
    Exit;
  end;
  FreedCount := TakePipesOff(Device, Contexts, Freed);
  for ContextIndex := 2 to MaximumEndpointContexts - 1 do
    if (Contexts and (LongWord(1) shl ContextIndex)) <> 0 then
      { Refused by an endpoint already stopped or halted: as good. }
      RunCommand(Controller, 0, (TrbTypeStopEndpoint shl TrbTypeShift) or (ContextIndex shl 16) or
        (Device^.SlotId shl 24), Ignored);
  if DropFaultInjected(Device) then
    Dropped := False
  else
    Dropped := DropEndpointsLocked(Device, Contexts);
  if Dropped then
  begin
    FreeStreamSets(Controller, Device, Contexts);
    for ContextIndex := 2 to MaximumEndpointContexts - 1 do
      if (Contexts and (LongWord(1) shl ContextIndex)) <> 0 then
        FreeProducerRing(Controller^.Dma, Device^.Rings[ContextIndex]);
    for Index := 0 to FreedCount - 1 do
      FreeDmaBuffer(Freed[Index]);
  end
  else
    HoldUndroppedMemory(Device, Contexts, Freed, FreedCount);
  ReleaseMutex(Device^.TransferLock);
  if not Dropped then
    { Kept for the controller, which may still use them; freed with the
      device. The endpoints cannot be opened again meanwhile. }
    ReportDeviceFailure(Device, 'the controller would not drop an interface''s endpoints');
end;

function UsbControllerNode(Device: PUsbDevice): PDeviceNode;
begin
  Result := PXhciController(Device^.Controller)^.Node;
end;

function UsbControllerNumber(Device: PUsbDevice): LongWord;
begin
  Result := PXhciController(Device^.Controller)^.Number;
end;

function UsbControllerPci(Device: PUsbDevice): PPciDevice;
begin
  Result := PXhciController(Device^.Controller)^.Pci;
end;

function UsbDeviceDma(Device: PUsbDevice): PDmaAttributes;
begin
  Result := @PXhciController(Device^.Controller)^.Dma;
end;

procedure UsbStartIsochronous(Device: PUsbDevice);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Stream: Integer;
begin
  Controller := PXhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  for Stream := 0 to MaximumIsochronousStreams - 1 do
    if Device^.IsochronousContexts[Stream] <> 0 then
    begin
      Device^.Isochronous[Stream].Streaming := True;
      if FillIsochronousStream(Device^.Isochronous[Stream]) then
        RingDoorbell(Device, Device^.IsochronousContexts[Stream]);
    end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
end;

procedure UsbStopIsochronous(Device: PUsbDevice);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Stream: Integer;
begin
  Controller := PXhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  for Stream := 0 to MaximumIsochronousStreams - 1 do
    Device^.Isochronous[Stream].Streaming := False;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
end;

{ --- Enumeration ---------------------------------------------------------------- }

{ A device's page of DMA memory: Buffer keeps what giving it back
  needs; Address and BusAddress are where the driver and the controller
  see it (nil and 0 if there is none). }
function AllocateDevicePage(Controller: PXhciController; out Buffer: TDmaBuffer; out Address: PByte;
  out BusAddress: QWord): Boolean;
begin
  Result := AllocateDmaBuffer(Controller^.Dma, PageSize, DmaShared, Buffer);
  Address := Buffer.Address;
  BusAddress := Buffer.DeviceAddress;
end;

function GetDescriptor(Device: PUsbDevice; DescriptorType: Byte; Buffer: Pointer; Length: Word): Boolean;
const
  RequestGetDescriptor = 6;
begin
  Result := UsbControlTransfer(Device, $80, RequestGetDescriptor, Word(DescriptorType) shl 8, 0, Buffer, Length);
end;

{ Reads the configuration descriptor (all of it) and sets that
  configuration. }
function SetFirstConfiguration(Device: PUsbDevice): Boolean;
const
  RequestSetConfiguration = 9;
var
  Header: array[0..8] of Byte;
  TotalLength: Word;
begin
  Result := False;
  if not GetDescriptor(Device, UsbDescriptorConfiguration, @Header[0], 9) then
    Exit;
  TotalLength := Header[2] or (Word(Header[3]) shl 8);
  if TotalLength < 9 then
    Exit;
  { Freed with the device if anything fails from here on. }
  Device^.Configuration := PByte(AllocateKernelMemory(TotalLength));
  if (Device^.Configuration <> nil) and (PXhciController(Device^.Controller)^.Node <> nil) then
    SetKernelMemoryOwner(Device^.Configuration, PXhciController(Device^.Controller)^.Node^.Id);
  if (Device^.Configuration = nil) or
     not GetDescriptor(Device, UsbDescriptorConfiguration, Device^.Configuration, TotalLength) then
    Exit;
  Device^.ConfigurationLength := TotalLength;
  Device^.ConfigurationValue := Header[5];
  Result := UsbControlTransfer(Device, 0, RequestSetConfiguration, Header[5], 0, nil, 0);
end;

{ Tells the controller the default control endpoint takes Size bytes a
  packet (Evaluate Context), if it does not already. }
function SetControlPacketSize(Device: PUsbDevice; Size: Word): Boolean;
var
  Slot: LongWord;
  Context: PLongWord;
begin
  if Size = Device^.ControlPacketSize then
    Exit(True);
  FillMemory(Device^.InputContext, 4096, 0);
  InputControlContext(Device)[1] := LongWord(1) shl 1;
  Context := InputEndpointContext(Device, 1);
  CopyMemory(Context, Device^.OutputContext + PXhciController(Device^.Controller)^.ContextSize, 32);
  Context[1] := (Context[1] and $FFFF) or (LongWord(Size) shl 16);
  Result := RunCommand(PXhciController(Device^.Controller), Device^.InputContextBusAddress,
    (TrbTypeEvaluateContext shl TrbTypeShift) or (Device^.SlotId shl 24), Slot);
  if Result then
    Device^.ControlPacketSize := Size;
end;

{ Reads the start of the device descriptor (Length bytes: 64 at address
  0, as Windows does first, or 8) and the control packet size its
  bMaxPacketSize0 means for the device's speed (Drivers.XhciContexts);
  tried twice, as a device may fail the first request after its reset. }
function ReadControlPacketSize(Device: PUsbDevice; Length: Word; out Size: Word): Boolean;
var
  Start: array[0..63] of Byte;
  Attempt: Integer;
begin
  Size := 0;
  for Attempt := 1 to 2 do
  begin
    FillMemory(@Start[0], SizeOf(Start), 0);
    if GetDescriptor(Device, UsbDescriptorDevice, @Start[0], Length) and (Start[1] = UsbDescriptorDevice) and
       XhciControlPacketSizeFromDescriptor(Device^.Speed, Start[7], Size) then
      Exit(True);
    if Device^.IsGone then
      Break;
  end;
  Result := False;
end;

{ Records where Device (of its speed) is: on root port Port (Hub nil)
  or on port Port of Hub, with its depth, route string and translator.
  False if a route string cannot name it (too deep, or a hub port above
  15). }
function PlaceDevice(Device: PUsbDevice; Hub: PUsbDevice; Port: LongWord): Boolean;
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

{ The slot context of Device as it stands, ContextEntries endpoint
  contexts in use (Drivers.XhciContexts): route string, speed, root
  port, the transaction translator of a low or full speed device behind
  a high speed hub, and a hub's fields once it is known to be one. }
procedure FillSlotContext(Device: PUsbDevice; Context: PLongWord; ContextEntries: LongWord);
var
  Place: TXhciSlotPlace;
begin
  Place.Speed := Device^.Speed;
  Place.RouteString := Device^.RouteString;
  Place.RootPort := Device^.PortNumber;
  Place.Translator := Device^.Translator;
  Place.HubPortCount := Device^.HubPortCount;
  Place.HubThinkTime := Device^.HubThinkTime;
  Place.HubIsMultipleTranslator := Device^.HubIsMultipleTranslator;
  FillXhciSlotContext(Context, Place, ContextEntries);
end;

{ Device takes slot Slot: its output context in the device context
  array, and its events go to it. }
procedure TakeSlot(Controller: PXhciController; Device: PUsbDevice; Slot: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  Device^.SlotId := Slot;
  Controller^.ContextArray[Slot] := Device^.OutputContextBusAddress;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Controller^.Devices[Slot] := Device;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  AtomicIncrement(DeviceGeneration);
end;

{ Address Device for Device (its port reset, its slot taken): the slot
  context (one context entry: where it is and its speed) and the default
  control endpoint, PacketSize bytes a packet, its ring where it stands
  (a second Address Device follows transfers made at address 0).
  BlockSetAddress: the slot is set up without SET_ADDRESS being sent,
  so the device still answers at address 0. }
function AddressDevice(Controller: PXhciController; Device: PUsbDevice; PacketSize: Word;
  BlockSetAddress: Boolean): Boolean;
var
  Settings: TXhciEndpointSettings;
  Control: LongWord;
  Ignored: LongWord;
begin
  FillMemory(Device^.InputContext, 4096, 0);
  InputControlContext(Device)[1] := 3;
  FillSlotContext(Device, InputSlotContext(Device), 1);
  ControlEndpointSettings(PacketSize, Settings);
  FillXhciEndpointContext(InputEndpointContext(Device, 1), Settings, RingResumePointer(Device^.Rings[1]));
  Control := (TrbTypeAddressDevice shl TrbTypeShift) or (Device^.SlotId shl 24);
  if BlockSetAddress then
    Control := Control or TrbBlockSetAddress;
  Result := RunCommand(Controller, Device^.InputContextBusAddress, Control, Ignored);
  if not Result then
    Exit;
  Device^.ControlPacketSize := PacketSize;
  Device^.HighestContext := 1;
end;

{ The memory of a device that is no longer the controller's (its slot
  disabled, or never addressed): DMA pages, rings, its configuration
  descriptor and the record. }
procedure FreeHeldBuffers(Device: PUsbDevice);
var
  Index: Integer;
begin
  for Index := 0 to Device^.HeldBufferCount - 1 do
    FreeDmaBuffer(Device^.HeldBuffers[Index]);
  Device^.HeldBufferCount := 0;
end;

procedure FreeDeviceMemory(Controller: PXhciController; Device: PUsbDevice);
var
  Index: Integer;
  ContextIndex: LongWord;
begin
  FreeHeldBuffers(Device);
  FreeStreamSets(Controller, Device, High(LongWord));
  for Index := 0 to UsbDmaPages - 1 do
    FreeDmaBuffer(Device^.DmaPageBuffers[Index]);
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    FreeDmaBuffer(Device^.InterruptPipes[Index].BufferDma);
  for ContextIndex := 1 to MaximumEndpointContexts - 1 do
    FreeProducerRing(Controller^.Dma, Device^.Rings[ContextIndex]);
  FreeDmaBuffer(Device^.InputContextDma);
  FreeDmaBuffer(Device^.OutputContextDma);
  if Device^.Configuration <> nil then
    FreeKernelMemory(Device^.Configuration);
  FreeKernelMemory(Device);
end;

{ A device that could not be set up, before any class driver saw it:
  its slot is given back, then its memory, once the controller can no
  longer reach it (if the controller would not give the slot back, the
  memory is left to it: kept is safer than reused under its DMA). }
procedure ReleaseFailedDevice(Controller: PXhciController; Device: PUsbDevice; Slot: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Released: Boolean;
  Ignored: LongWord;
begin
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Device^.IsGone := True;
  if Controller^.Devices[Slot] = Device then
    Controller^.Devices[Slot] := nil;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  Released := RunCommand(Controller, 0, (TrbTypeDisableSlot shl TrbTypeShift) or (Slot shl 24), Ignored);
  Controller^.ContextArray[Slot] := 0;
  if Released then
    FreeDeviceMemory(Controller, Device);
end;

{ The rest of CreateUsbDeviceRecord (Device as allocated). }
function FinishUsbDeviceRecord(Controller: PXhciController; Device: PUsbDevice; Hub: PUsbDevice;
  Port, Speed, Slot: LongWord): PUsbDevice;
var
  Index: Integer;
  Complete: Boolean;
begin
  Result := nil;
  if Device = nil then
    Exit;
  Device^.Controller := Controller;
  Device^.SlotId := Slot;
  Device^.Speed := Speed;
  if not PlaceDevice(Device, Hub, Port) then
  begin
    FreeKernelMemory(Device);
    Exit;
  end;
  InitializeMutex(Device^.TransferLock);
  InitializeEvent(Device^.TransferDone, EventKindNotification, False);
  Complete := AllocateDevicePage(Controller, Device^.InputContextDma, Device^.InputContext,
      Device^.InputContextBusAddress) and
    AllocateDevicePage(Controller, Device^.OutputContextDma, Device^.OutputContext,
      Device^.OutputContextBusAddress) and
    AllocateProducerRing(Controller^.Dma, Device^.Rings[1]);
  Index := 0;
  while Complete and (Index < UsbDmaPages) do
  begin
    Complete := AllocateDevicePage(Controller, Device^.DmaPageBuffers[Index], Device^.DmaPages[Index],
      Device^.DmaPagesBusAddress[Index]);
    Inc(Index);
  end;
  if not Complete then
  begin
    FreeDeviceMemory(Controller, Device);
    Exit;
  end;
  Result := Device;
end;

{ The device record and its memory for the device of speed Speed on
  port Port (of Hub, or a root port if nil), slot Slot (not yet the
  controller's). }
function CreateUsbDeviceRecord(Controller: PXhciController; Hub: PUsbDevice; Port, Speed, Slot: LongWord): PUsbDevice;
var
  Device: PUsbDevice;
  PreviousOwner: TLedgerOwner;
begin
  Result := nil;
  { The record and its memory are the controller's, whichever thread (a
    hub driver's) sets the device up. }
  if Controller^.Node <> nil then
    PreviousOwner := EnterLedgerOwner(Controller^.Node^.Id)
  else
    PreviousOwner := EnterLedgerOwner(CurrentLedgerOwner);
  Device := PUsbDevice(AllocateZeroedKernelMemory(SizeOf(TUsbDevice)));
  Result := FinishUsbDeviceRecord(Controller, Device, Hub, Port, Speed, Slot);
  LeaveLedgerOwner(PreviousOwner);
end;

{ Resets port Port of Hub (a root port if nil) again for the device on
  it; Speed is the device's then. Warm: a USB 3 root port's reset is a
  warm one (a hub's port is reset as its hub driver sees fit). }
function ResetPortAgain(Controller: PXhciController; Hub: PUsbDevice; Port: LongWord; Warm: Boolean;
  out Speed: LongWord): Boolean;
begin
  Speed := 0;
  if Hub = nil then
  begin
    Result := ResetRootPort(Controller^.RootPorts, Port, Warm);
    if Result then
      Speed := RootPortSpeed(Controller^.RootPorts, Port);
    Result := Result and (Speed <> 0);
  end
  else
    Result := not Hub^.IsGone and ResetUsbHubPortAfterWaking(Hub, Port, Speed) and
      UsbChildSpeedFitsHub(Speed, Hub^.Speed);
end;

{ The port Device is on: its root port, or its hub's port. }
function DevicePort(Device: PUsbDevice): LongWord;
begin
  if Device^.Parent = nil then
    Result := Device^.PortNumber
  else
    Result := Device^.ParentPort;
end;

{ Gives Device (its port reset, its slot taken) its address and the
  control packet size its descriptor says, in the order attempt Attempt
  takes (Drivers.XhciContexts): the descriptor's first 64 bytes read at
  address 0 (Address Device blocking SET_ADDRESS), the port reset again
  (as Linux and Windows do), then SET_ADDRESS (Address Device again);
  or the address first, then the descriptor's first 8 bytes. Failed
  says which step failed. }
function AssignAddress(Controller: PXhciController; Device: PUsbDevice; Attempt: LongWord;
  out Failed: PChar): Boolean;
var
  Size: Word;
  Speed: LongWord;
begin
  Result := False;
  if XhciReadsDescriptorFirst(Device^.Speed, Attempt) then
  begin
    Failed := 'Address Device (at address 0) refused';
    if not AddressDevice(Controller, Device, XhciInitialControlPacketSize(Device^.Speed), True) then
      Exit;
    Failed := 'first 64 bytes of the device descriptor not read';
    if not ReadControlPacketSize(Device, 64, Size) then
      Exit;
    Failed := 'port reset after the first descriptor read failed';
    if not ResetPortAgain(Controller, Device^.Parent, DevicePort(Device), False, Speed) or
       (Speed <> Device^.Speed) then
      Exit;
    Failed := 'Address Device (SET_ADDRESS) refused';
    if not AddressDevice(Controller, Device, Device^.ControlPacketSize, False) then
      Exit;
    SleepMilliseconds(SetAddressRecoveryMilliseconds);
  end
  else
  begin
    Failed := 'Address Device (SET_ADDRESS) refused';
    if not AddressDevice(Controller, Device, XhciInitialControlPacketSize(Device^.Speed), False) then
      Exit;
    SleepMilliseconds(SetAddressRecoveryMilliseconds);
    Failed := 'first 8 bytes of the device descriptor not read';
    if not ReadControlPacketSize(Device, 8, Size) then
      Exit;
  end;
  Failed := 'Evaluate Context (control packet size) refused';
  Result := SetControlPacketSize(Device, Size);
end;

type
  TSetUpOutcome = (SetUpDone, SetUpFailed, SetUpImpossible);

{ Why an attempt at setting up the device on port Port of Hub (a root
  port if nil) failed, with the controller's last command and transfer
  completion codes. }
procedure ReportSetUpFailure(Controller: PXhciController; Hub: PUsbDevice; Port, Attempt: LongWord; Reason: PChar;
  CommandCode, TransferCode: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  if Hub = nil then
    WriteRootPortLocation(Controller, Port)
  else
    WriteUsbPortLocation(Hub, Port);
  DebugWrite(': setting up the device failed (attempt ');
  DebugWriteDecimal(Attempt + 1);
  DebugWrite(' of ');
  DebugWriteDecimal(XhciSetUpAttempts);
  DebugWrite('): ');
  DebugWrite(Reason);
  DebugWrite(' (command completion ');
  DebugWriteDecimal(CommandCode);
  DebugWrite(', transfer completion ');
  DebugWriteDecimal(TransferCode);
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ One attempt at setting up the device of speed Speed on port Port of
  Hub (a root port if nil), its port reset: a slot, its address and
  control packet size (AssignAddress), its device and configuration
  descriptors and its first configuration; then it is offered to the
  class drivers, Place getting it first. A device that fails on the way
  gives everything back (ReleaseFailedDevice). SetUpImpossible: there
  is no slot or memory for it; trying again would not help. }
function TrySetUpDevice(Controller: PXhciController; Hub: PUsbDevice; Port, Speed, Attempt: LongWord;
  Place: PPUsbDevice): TSetUpOutcome;
var
  Device: PUsbDevice;
  Slot: LongWord;
  Ignored: LongWord;
  Failed: PChar;
  TransferCode: LongWord;
begin
  Result := SetUpImpossible;
  if not RunCommand(Controller, 0, TrbTypeEnableSlot shl TrbTypeShift, Slot) or (Slot = 0) then
  begin
    ReportSetUpFailure(Controller, Hub, Port, Attempt, 'no slot (Enable Slot refused)', Controller^.CommandCode, 0);
    Exit;
  end;
  if Slot > MaximumEnabledSlots then
  begin
    { A slot past the ones kept: given back at once. }
    RunCommand(Controller, 0, (TrbTypeDisableSlot shl TrbTypeShift) or (Slot shl 24), Ignored);
    Exit;
  end;
  Device := CreateUsbDeviceRecord(Controller, Hub, Port, Speed, Slot);
  if Device = nil then
  begin
    RunCommand(Controller, 0, (TrbTypeDisableSlot shl TrbTypeShift) or (Slot shl 24), Ignored);
    Exit;
  end;
  TakeSlot(Controller, Device, Slot);
  Failed := nil;
  if AssignAddress(Controller, Device, Attempt, Failed) then
  begin
    Failed := 'device descriptor not read';
    if GetDescriptor(Device, UsbDescriptorDevice, @Device^.DeviceDescriptor[0], 18) then
    begin
      Failed := 'configuration not read or not set';
      if SetFirstConfiguration(Device) then
        Failed := nil;
    end;
  end;
  if Failed <> nil then
  begin
    TransferCode := Device^.EventCode;
    ReleaseFailedDevice(Controller, Device, Slot);
    ReportSetUpFailure(Controller, Hub, Port, Attempt, Failed, Controller^.CommandCode, TransferCode);
    Exit(SetUpFailed);
  end;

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

  { Before the class drivers: one may wait long enough for the device
    to be unplugged meanwhile. }
  Place^ := Device;
  Device^.IsBinding := True;
  BindUsbInterfaces(Device);
  Device^.IsBinding := False;
  Result := SetUpDone;
end;

{ Sets up the device of speed Speed on port Port of Hub (a root port if
  nil), its port reset: up to XhciSetUpAttempts attempts, as Linux
  (hub_port_connect): after a failed one the port is reset again (a USB
  3 root port's warm from the third attempt) and the device may have
  another speed. False if it could not be set up, or went. }
function SetUpDevice(Controller: PXhciController; Hub: PUsbDevice; Port, Speed: LongWord;
  Place: PPUsbDevice): Boolean;
var
  Attempt: LongWord;
begin
  Result := False;
  for Attempt := 0 to XhciSetUpAttempts - 1 do
  begin
    if Attempt > 0 then
    begin
      SleepMilliseconds(SetUpRetryMilliseconds);
      if Controller^.IsDead or not ResetPortAgain(Controller, Hub, Port, Attempt >= 2, Speed) then
        Exit;
    end;
    case TrySetUpDevice(Controller, Hub, Port, Speed, Attempt, Place) of
      SetUpDone:
        Exit(True);
      SetUpImpossible:
        Exit;
    end;
  end;
end;

{ Resets root port PortNumber and sets its device up. }
function EnumerateDevice(Controller: PXhciController; PortNumber: LongWord): Boolean;
var
  Speed: LongWord;
begin
  Result := False;
  if not ResetRootPort(Controller^.RootPorts, PortNumber, False) then
  begin
    ReportPortEvent(Controller, PortNumber, ': the port could not be reset (enabled)');
    Exit;
  end;
  Speed := RootPortSpeed(Controller^.RootPorts, PortNumber);
  if Speed = 0 then
    Exit;
  Result := SetUpDevice(Controller, nil, PortNumber, Speed, @Controller^.PortDevices[PortNumber]);
end;

function UsbEnumerateHubDevice(Hub: PUsbDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
begin
  Result := not Hub^.IsGone and SetUpDevice(PXhciController(Hub^.Controller), Hub, Port, Speed, Place);
end;

function ConfigureHubLocked(Device: PUsbDevice; PortCount, ThinkTime: LongWord; IsMultipleTranslator: Boolean): Boolean;
var
  Controller: PXhciController;
  Ignored: LongWord;
  First: LongWord;
  Second: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  Device^.HubPortCount := PortCount;
  Device^.HubThinkTime := ThinkTime and 3;
  Device^.HubIsMultipleTranslator := IsMultipleTranslator;
  { Interface version 0.96 and later take a hub's fields (Hub, Number of
    Ports, TT Think Time, MTT) only with Configure Endpoint: Evaluate
    Context evaluates just the slot's Max Exit Latency and Interrupter
    Target, and succeeds leaving the hub unknown (so the translator of
    a full speed keyboard behind it is not scheduled). Version 0.95
    took them with Evaluate Context. Linux does the same. Each is tried
    after the other fails. }
  First := TrbTypeConfigureEndpoint;
  Second := TrbTypeEvaluateContext;
  if Controller^.InterfaceVersion < $96 then
  begin
    First := TrbTypeEvaluateContext;
    Second := TrbTypeConfigureEndpoint;
  end;
  FillMemory(Device^.InputContext, 4096, 0);
  InputControlContext(Device)[1] := 1;
  FillSlotContext(Device, InputSlotContext(Device), Device^.HighestContext);
  Result := RunCommand(Controller, Device^.InputContextBusAddress,
    (First shl TrbTypeShift) or (Device^.SlotId shl 24), Ignored);
  if Result then
    Exit;
  FillMemory(Device^.InputContext, 4096, 0);
  InputControlContext(Device)[1] := 1;
  FillSlotContext(Device, InputSlotContext(Device), Device^.HighestContext);
  Result := RunCommand(Controller, Device^.InputContextBusAddress,
    (Second shl TrbTypeShift) or (Device^.SlotId shl 24), Ignored);
end;

function UsbConfigureHub(Device: PUsbDevice; PortCount, ThinkTime: LongWord; IsMultipleTranslator: Boolean): Boolean;
begin
  AcquireMutex(Device^.TransferLock);
  Result := not Device^.IsGone and ConfigureHubLocked(Device, PortCount, ThinkTime, IsMultipleTranslator);
  ReleaseMutex(Device^.TransferLock);
end;

{ --- Starting a controller ----------------------------------------------------- }

{ Reads a capability register (Drivers.XhciProtocols' reader). }
function ReadCapabilityRegister(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := Read32(PByte(Context), Offset);
end;

{ Where the extended capabilities start (HCCPARAMS1, in bytes). }
function ExtendedCapabilities(Controller: PXhciController): LongWord;
begin
  Result := (Read32(Controller^.Capabilities, CapabilityParameters1) shr 16) * 4;
end;

{ Takes the controller over from the firmware, which may be using it for
  a USB keyboard or disk (USB legacy support, xHCI 1.2 section 7.1): the
  OS owned semaphore is set and the firmware has a second to let go of
  its own; one that does not is overruled (its semaphore cleared, as
  Linux and the BSDs do). Then the firmware's system management
  interrupts on USB events are switched off and any pending cleared. }
procedure TakeOverFromFirmware(Controller: PXhciController);
var
  Offset: LongWord;
  Capability: LongWord;
  Control: LongWord;
begin
  Offset := FindXhciExtendedCapability(@ReadCapabilityRegister, Controller^.Capabilities,
    ExtendedCapabilities(Controller), ExtendedCapabilityLegacySupport, 0);
  if Offset = 0 then
    Exit;
  Capability := Read32(Controller^.Capabilities, Offset);
  if (Capability and LegacyBiosOwned) <> 0 then
  begin
    Write32(Controller^.Capabilities, Offset, Capability or LegacyOsOwned);
    if not WaitForBits(Controller^.Capabilities, Offset, LegacyBiosOwned, 0, 1000) then
    begin
      ReportControllerFailure(Controller, 'The firmware did not hand the controller over: taken anyway');
      Write32(Controller^.Capabilities, Offset,
        (Read32(Controller^.Capabilities, Offset) and not LegacyBiosOwned) or LegacyOsOwned);
    end;
  end
  else
    Write32(Controller^.Capabilities, Offset, Capability or LegacyOsOwned);
  Control := Read32(Controller^.Capabilities, Offset + LegacyControlStatus);
  Write32(Controller^.Capabilities, Offset + LegacyControlStatus,
    (Control and LegacyKeepWhenDisabling) or LegacySmiEvents);
end;

{ The scratchpad pages the controller asks for (HCSPARAMS2, up to 1023),
  and their array (more than a page of entries when it asks for over
  512). Pages are the controller's page size, which must be 4 KiB. }
function AllocateScratchpads(Controller: PXhciController): Boolean;
var
  Parameters: LongWord;
  Count: LongWord;
  ScratchArray: PQWord;
  Page: PDmaBuffer;
begin
  Parameters := Read32(Controller^.Capabilities, StructuralParameters2);
  Count := (((Parameters shr 21) and $1F) shl 5) or ((Parameters shr 27) and $1F);
  if Count = 0 then
    Exit(True);
  if (Read32(Controller^.Operational, PageSizeRegister) and 1) = 0 then
  begin
    ReportControllerFailure(Controller, 'Its page size is not 4 KiB: not used');
    Exit(False);
  end;
  Controller^.ScratchpadPages := PDmaBuffer(AllocateZeroedKernelMemory(Count * SizeOf(TDmaBuffer)));
  if (Controller^.ScratchpadPages = nil) or
     not AllocateDmaBuffer(Controller^.Dma, (Count * SizeOf(QWord) + PageSize - 1) and not QWord(PageSize - 1),
       DmaShared, Controller^.ScratchpadArrayDma) then
    Exit(False);
  ScratchArray := PQWord(Controller^.ScratchpadArrayDma.Address);
  while Controller^.ScratchpadCount < Count do
  begin
    Page := @Controller^.ScratchpadPages[Controller^.ScratchpadCount];
    if not AllocateDmaBuffer(Controller^.Dma, PageSize, DmaShared, Page^) then
      Exit(False);
    ScratchArray[Controller^.ScratchpadCount] := Page^.DeviceAddress;
    Inc(Controller^.ScratchpadCount);
  end;
  Controller^.ContextArray[0] := Controller^.ScratchpadArrayDma.DeviceAddress;
  Result := True;
end;

{ Everything the controller itself was given (its context array, its
  scratchpads, its command and event rings), once it was reset and can
  no longer reach any of it. }
procedure FreeControllerMemory(Controller: PXhciController);
var
  Index: LongWord;
begin
  if Controller^.ScratchpadPages <> nil then
  begin
    Index := 0;
    while Index < Controller^.ScratchpadCount do
    begin
      FreeDmaBuffer(Controller^.ScratchpadPages[Index]);
      Inc(Index);
    end;
    FreeKernelMemory(Controller^.ScratchpadPages);
    Controller^.ScratchpadPages := nil;
  end;
  Controller^.ScratchpadCount := 0;
  if Controller^.ScratchpadArrayDma.Address <> nil then
    FreeDmaBuffer(Controller^.ScratchpadArrayDma);
  ZeroMemory(@Controller^.ScratchpadArrayDma, SizeOf(TDmaBuffer));
  if Controller^.ContextArrayDma.Address <> nil then
    FreeDmaBuffer(Controller^.ContextArrayDma);
  ZeroMemory(@Controller^.ContextArrayDma, SizeOf(TDmaBuffer));
  Controller^.ContextArray := nil;
  Controller^.ContextArrayBusAddress := 0;
  FreeProducerRing(Controller^.Dma, Controller^.CommandRing);
  FreeEventRing(Controller^.EventRing);
end;

{ Stops the controller and resets it. It may not be ready yet after the
  firmware let go (Controller Not Ready); the reset is given 2 seconds,
  and the registers are left alone for a millisecond after it starts
  (some controllers hang if read then). }
function ResetHostController(Controller: PXhciController): Boolean;
const
  ReadyMilliseconds = 2000;
begin
  Result := WaitForBits(Controller^.Operational, UsbStatus, StatusNotReady, 0, ReadyMilliseconds);
  if not Result then
  begin
    ReportControllerFailure(Controller, 'The controller does not become ready');
    Exit;
  end;
  Write32(Controller^.Operational, UsbCommand, Read32(Controller^.Operational, UsbCommand) and not CommandRun);
  Result := WaitForBits(Controller^.Operational, UsbStatus, StatusHalted, StatusHalted, 1000);
  if not Result then
  begin
    ReportControllerFailure(Controller, 'The controller does not halt');
    Exit;
  end;
  Write32(Controller^.Operational, UsbCommand, CommandReset);
  SleepMilliseconds(1);
  Result := WaitForBits(Controller^.Operational, UsbCommand, CommandReset, 0, ReadyMilliseconds) and
    WaitForBits(Controller^.Operational, UsbStatus, StatusNotReady, 0, ReadyMilliseconds);
  if not Result then
    ReportControllerFailure(Controller, 'The controller does not finish its reset');
end;

{ After the controller runs: the root ports' power (a controller with
  port power control has it off after a reset), then time for devices
  to connect and USB 3 links to train. }
procedure BringUpRootPorts(Controller: PXhciController);
begin
  PowerRootPorts(Controller^.RootPorts);
  WaitForRootPortsToSettle(Controller^.RootPorts);
end;

{ Gives the controller (just reset) its slots, device context array,
  command and event rings, enables its interrupter and runs it. }
function RunHostController(Controller: PXhciController): Boolean;
begin
  Write32(Controller^.Operational, ConfigureRegister, Controller^.MaximumSlots);
  Write64(Controller^.Operational, ContextArrayPointer, Controller^.ContextArrayBusAddress);
  Write64(Controller^.Operational, CommandRingControl, Controller^.CommandRing.BusAddress or 1);
  Write32(Interrupter(Controller), InterrupterModeration, ModerationInterval);
  Write32(Interrupter(Controller), InterrupterSegmentTableSize, 1);
  Write64(Interrupter(Controller), InterrupterDequeuePointer, Controller^.EventRing.BusAddress);
  Write64(Interrupter(Controller), InterrupterSegmentTableBase, Controller^.EventRing.SegmentTableBusAddress);
  Write32(Interrupter(Controller), InterrupterManagement, ManagementEnable or ManagementPending);
  Write32(Controller^.Operational, UsbCommand, CommandRun or CommandInterrupterEnable);
  Result := WaitForBits(Controller^.Operational, UsbStatus, StatusHalted, 0, 1000);
end;

{ --- Suspend to RAM -------------------------------------------------------------- }

const
  PortReturnMilliseconds = 2000;

type
  TDeviceFailureReport = procedure(Device: PUsbDevice; Reason: PChar);

procedure ReportResumeFailure(Device: PUsbDevice; Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWrite(': not set up again after waking: ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

procedure ReportResetFailure(Device: PUsbDevice; Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWrite(': not set up again after a reset: ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

{ Sets a device up again in place (after waking, or reset at its class
  driver's request): the port reset, a slot (maybe another), its
  address, its configuration, every endpoint it had open (rings
  emptied), the class drivers' own part (RunResumeHandlers), then the
  interrupt reads and isochronous state. False if it could not be (the
  caller takes it away). Reports why as Failure says. }
function SetDeviceUpAgain(Controller: PXhciController; Device: PUsbDevice; RunResumeHandlers: Boolean;
  Failure: TDeviceFailureReport): Boolean;
const
  RequestSetConfiguration = 9;
var
  Slot: LongWord;
  ContextIndex: LongWord;
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Speed: LongWord;
  PacketSize: Word;
begin
  { The port comes back after the controller's reset (a USB 3 link takes
    a while to train); one on a hub once the hub (set up again before
    it) has its ports' power back. }
  if Device^.Parent = nil then
  begin
    if not WaitForBits(Controller^.Operational, PortRegisterBase + (Device^.PortNumber - 1) * PortRegisterStride,
         PortConnected, PortConnected, PortReturnMilliseconds) or
       not ResetRootPort(Controller^.RootPorts, Device^.PortNumber, False) then
    begin
      Failure(Device, 'its port did not come back');
      Exit(False);
    end;
  end
  else
  begin
    if not ResetUsbHubPortAfterWaking(Device^.Parent, Device^.ParentPort, Speed) or (Speed <> Device^.Speed) then
    begin
      Failure(Device, 'its hub port did not come back');
      Exit(False);
    end;
    { The hub has another slot now: its translator too. }
    PlaceDevice(Device, Device^.Parent, Device^.ParentPort);
  end;
  if not RunCommand(Controller, 0, TrbTypeEnableSlot shl TrbTypeShift, Slot) or
     (Slot = 0) or (Slot > MaximumEnabledSlots) then
  begin
    Failure(Device, 'no slot');
    Exit(False);
  end;
  FillMemory(Device^.OutputContext, 4096, 0);
  ResetProducerRing(Device^.Rings[1]);
  TakeSlot(Controller, Device, Slot);
  { The packet size its descriptor said when it was first set up. }
  if not XhciControlPacketSizeFromDescriptor(Device^.Speed, Device^.DeviceDescriptor[7], PacketSize) then
    PacketSize := XhciInitialControlPacketSize(Device^.Speed);
  if not AddressDevice(Controller, Device, PacketSize, False) or
     not UsbControlTransfer(Device, 0, RequestSetConfiguration, Device^.ConfigurationValue, 0, nil, 0) then
  begin
    Failure(Device, 'it did not take its address and configuration');
    Exit(False);
  end;
  { The new slot's endpoints have no streams: their class driver sets
    them up again (uas_post_reset, uas_reset_resume). }
  FreeStreamSets(Controller, Device, High(LongWord));
  for ContextIndex := 2 to MaximumEndpointContexts - 1 do
    if Device^.Endpoints[ContextIndex].EndpointType <> 0 then
    begin
      ResetProducerRing(Device^.Rings[ContextIndex]);
      if not ProgramEndpoint(Device, ContextIndex) then
      begin
        Failure(Device, 'its endpoints could not be opened again');
        Exit(False);
      end;
    end;
  { The class drivers' settings before reports flow again. }
  if RunResumeHandlers then
    for Index := 0 to Device^.ResumeHandlerCount - 1 do
      Device^.ResumeHandlers[Index].Handler(Device, Device^.ResumeHandlers[Index].Context);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  for Index := 0 to MaximumIsochronousStreams - 1 do
    ForgetIsochronousStream(Device^.Isochronous[Index]);
  for Index := 0 to Device^.InterruptPipeCount - 1 do
  begin
    Device^.InterruptPipes[Index].NeedsRecovery := False;
    Device^.InterruptPipes[Index].Failures := 0;
    QueueInterruptRead(Device, Device^.InterruptPipes[Index]);
  end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  Result := True;
end;

procedure TakeDeviceAway(Controller: PXhciController; Device: PUsbDevice; What: PChar); forward;

{ Before sleeping: the port watcher leaves the ports alone until the
  controller is set up again, since the firmware resets it on waking
  and the ports look empty until then. }
{ Suspend to idle: each device that can wake the machine (a keyboard,
  its configuration's remote wakeup attribute) is told it may. }
procedure AllowRemoteWakeup(Controller: PXhciController);
const
  RequestSetFeature = 3;
  FeatureDeviceRemoteWakeup = 1;
  AttributeRemoteWakeup = $20;
var
  Slot: LongWord;
  Device: PUsbDevice;
  Allowed: LongWord;
begin
  Allowed := 0;
  for Slot := 1 to MaximumEnabledSlots do
  begin
    Device := Controller^.Devices[Slot];
    if (Device = nil) or Device^.IsGone or (Device^.Configuration = nil) or
       (Device^.ConfigurationLength < 8) or ((Device^.Configuration[7] and AttributeRemoteWakeup) = 0) then
      Continue;
    if UsbControlTransfer(Device, 0, RequestSetFeature, FeatureDeviceRemoteWakeup, 0, nil, 0) then
      Inc(Allowed);
  end;
  if Allowed > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('xhci');
    DebugWriteDecimal(Allowed);
    DebugWriteLine(' devices may wake the machine (remote wakeup)');
    DebugEndMessage;
  end;
end;

{ Suspend to idle: the controller halted (it keeps its power, and goes
  to D3hot after, Io.Pci) with its ports' wake bits set; resuming resets
  it as after suspend to RAM. }
procedure HaltForIdle(Controller: PXhciController);
var
  PortNumber: LongWord;
begin
  Write32(Controller^.Operational, UsbCommand, Read32(Controller^.Operational, UsbCommand) and not CommandRun);
  if not WaitForBits(Controller^.Operational, UsbStatus, StatusHalted, StatusHalted, 20) then
    ReportControllerFailure(Controller, 'The controller does not halt for suspend to idle');
  for PortNumber := 1 to Controller^.MaximumPorts do
    SetRootPortWake(Controller^.RootPorts, PortNumber, True);
end;

{ Hot plugged behind a PCIe tunnel (a dock's controller) and gone. }
function ControllerRemoved(Controller: PXhciController): Boolean;
begin
  Result := (Controller^.Pci <> nil) and Controller^.Pci^.Removed;
end;

procedure SuspendController(Context: Pointer);
var
  Controller: PXhciController;
begin
  Controller := PXhciController(Context);
  if ControllerRemoved(Controller) then
    Exit;
  if SuspendingToIdle and not Controller^.IsDead then
    AllowRemoteWakeup(Controller);
  AcquireMutex(Controller^.PortLock);
  Controller^.IsAsleep := True;
  if SuspendingToIdle and not Controller^.IsDead then
    HaltForIdle(Controller);
  ReleaseMutex(Controller^.PortLock);
end;

{ Waking reset the controller and every device on it (the transfers
  were finished before: block I/O and audio stopped). The controller
  gets its rings again, emptied, in the same pages; then each device is
  set up again on its port. }
{ The controller reset, given its rings again (emptied, in the same
  pages) and run, then each device set up again on its port (hubs
  before the devices behind them), with its class drivers' resume
  handlers: after waking, and after a runtime resume that found the
  controller's state lost. The caller holds the port lock. False if the
  controller could not be reset or run. }
function SetControllerUpAgain(Controller: PXhciController): Boolean; forward;

procedure ResumeController(Context: Pointer);
var
  Controller: PXhciController;
  Slot: LongWord;
begin
  Controller := PXhciController(Context);
  if ControllerRemoved(Controller) then
    Exit;
  { The port watcher waits meanwhile; a device that does not come back
    is taken away by it afterwards. }
  AcquireMutex(Controller^.PortLock);
  TakeOverFromFirmware(Controller);
  Controller^.IsAsleep := False;
  { The wake bits are sticky: a reset keeps them. }
  if SuspendingToIdle and not Controller^.IsDead then
    for Slot := 1 to Controller^.MaximumPorts do
      SetRootPortWake(Controller^.RootPorts, Slot, False);
  SetControllerUpAgain(Controller);
  ReleaseMutex(Controller^.PortLock);
end;

function SetControllerUpAgain(Controller: PXhciController): Boolean;
var
  Known: array[0..MaximumEnabledSlots] of PUsbDevice;
  Slot: LongWord;
  Depth: LongWord;
begin
  Result := False;
  if not ResetHostController(Controller) then
    Exit;
  for Slot := 0 to MaximumEnabledSlots do
  begin
    Known[Slot] := Controller^.Devices[Slot];
    Controller^.Devices[Slot] := nil;
    if Slot > 0 then
      Controller^.ContextArray[Slot] := 0;
  end;
  ResetProducerRing(Controller^.CommandRing);
  ResetEventRing(Controller^.EventRing);
  Controller^.PendingCommandTrb := 0;
  if not RunHostController(Controller) then
    Exit;
  Result := True;
  BringUpRootPorts(Controller);
  { Hubs before the devices behind them. One that does not come back is
    taken away, as if unplugged (with whatever is behind it); the port
    watcher enumerates it afresh if it is still there. }
  for Depth := 0 to MaximumHubDepth do
    for Slot := 1 to MaximumEnabledSlots do
      if (Known[Slot] <> nil) and (Known[Slot]^.Depth = Depth) and not Known[Slot]^.IsGone and
         not SetDeviceUpAgain(Controller, Known[Slot], True, @ReportResumeFailure) then
      begin
        TakeDeviceAway(Controller, Known[Slot], ': device taken away (not set up again after waking)');
        if Known[Slot]^.Parent <> nil then
          ForgetUsbHubDevice(Known[Slot])
        else if Controller^.PortDevices[Known[Slot]^.PortNumber] = Known[Slot] then
          Controller^.PortDevices[Known[Slot]^.PortNumber] := nil;
      end;
end;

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

{ --- Plugging in and unplugging ------------------------------------------------ }

function PortOffset(PortNumber: LongWord): LongWord;
begin
  Result := RootPortOffset(PortNumber);
end;

{ Clears the change bits that are set in Status. }
procedure ClearPortChanges(Controller: PXhciController; PortNumber: LongWord; Status: LongWord);
begin
  ClearRootPortChanges(Controller^.RootPorts, PortNumber, Status);
end;

procedure ReportPortEvent(Controller: PXhciController; PortNumber: LongWord; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteRootPortLocation(Controller, PortNumber);
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure ReportDeviceEvent(Device: PUsbDevice; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ The DMA memory of a device taken away, once the controller no longer
  has its slot: its interrupt pipes' buffers, its rings, its contexts
  and its transfer pages, under the transfer lock (a transfer started
  meanwhile finds the device gone and touches none of it; one waited
  for was failed by DisableDeviceSlot). Its isochronous streams are
  finished as stopped. The record and its configuration descriptor are
  kept (a class driver may still hold the device), the controller's. }
procedure ReleaseGoneDeviceMemory(Controller: PXhciController; Device: PUsbDevice);
var
  PreviousLevel: TPriorityLevel;
  PipeCount: Integer;
  Index: Integer;
  Stream: Integer;
  ContextIndex: LongWord;
begin
  AcquireMutex(Device^.TransferLock);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  PipeCount := Device^.InterruptPipeCount;
  Device^.InterruptPipeCount := 0;
  for Stream := 0 to MaximumIsochronousStreams - 1 do
    if Device^.IsochronousContexts[Stream] <> 0 then
    begin
      Device^.IsochronousContexts[Stream] := 0;
      FinishStoppedIsochronousStream(Device^.Isochronous[Stream]);
      ReleaseIsochronousStream(Device^.Isochronous[Stream]);
    end;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  for Index := 0 to PipeCount - 1 do
  begin
    FreeDmaBuffer(Device^.InterruptPipes[Index].BufferDma);
    ZeroMemory(@Device^.InterruptPipes[Index], SizeOf(Device^.InterruptPipes[Index]));
  end;
  FreeHeldBuffers(Device);
  FreeStreamSets(Controller, Device, High(LongWord));
  for ContextIndex := 1 to MaximumEndpointContexts - 1 do
  begin
    FreeProducerRing(Controller^.Dma, Device^.Rings[ContextIndex]);
    Device^.Endpoints[ContextIndex].EndpointType := 0;
  end;
  for Index := 0 to UsbDmaPages - 1 do
  begin
    FreeDmaBuffer(Device^.DmaPageBuffers[Index]);
    Device^.DmaPages[Index] := nil;
  end;
  FreeDmaBuffer(Device^.InputContextDma);
  FreeDmaBuffer(Device^.OutputContextDma);
  Device^.InputContext := nil;
  Device^.OutputContext := nil;
  ReleaseMutex(Device^.TransferLock);
end;

{ A device taken away by a stop, every driver of it stopped: its
  record and configuration descriptor (its DMA memory is freed). }
procedure FreeKeptDeviceRecord(Device: PUsbDevice);
begin
  if Device^.Hub <> nil then
    { Its hub driver should have taken it: the kernel's, not freed. }
    SetKernelMemoryOwner(Device^.Hub, LedgerOwnerKernel);
  if Device^.Configuration <> nil then
    FreeKernelMemory(Device^.Configuration);
  FreeKernelMemory(Device);
end;

{ The device was unplugged (or failed): a hub's devices go first, then
  its transfers fail (the one waited for at once), the controller
  forgets its slot, its class drivers are told (once), its device nodes
  are removed and, once the slot is surely disabled, its DMA memory is
  freed (ReleaseGoneDeviceMemory). The record is kept, the kernel's: a
  class driver may still hold it. A slot the controller would not give
  back keeps its memory until the controller is reset.

  Taken away by a stop (KeepsNodes): its drivers stopped and let go of
  it already, so they are not told; its nodes are kept for the device
  found again in its place (Drivers.UsbBus) and its record is freed. }
procedure TakeDeviceAway(Controller: PXhciController; Device: PUsbDevice; What: PChar);
var
  Index: Integer;
  SlotReleased: Boolean;
begin
  if Device^.IsTakenAway then
    Exit;
  Device^.IsTakenAway := True;
  AtomicIncrement(DeviceGeneration);
  if Device^.Hub <> nil then
    TakeUsbHubDevicesAway(Device);
  SlotReleased := DisableDeviceSlot(Controller, Device);
  ReportDeviceEvent(Device, What);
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
  if not SlotReleased then
  begin
    if Controller^.UnreleasedCount < MaximumEnabledSlots then
    begin
      Controller^.Unreleased[Controller^.UnreleasedCount] := Device;
      Inc(Controller^.UnreleasedCount);
    end;
    Exit;
  end;
  ReleaseGoneDeviceMemory(Controller, Device);
  if Device^.KeepsNodes then
    FreeKeptDeviceRecord(Device);
end;

{ The controller was reset: the memory of the devices whose slot it
  would not give back is no longer its. }
procedure ReleaseUnreleasedDevices(Controller: PXhciController);
var
  Index: Integer;
  Device: PUsbDevice;
begin
  for Index := 0 to Controller^.UnreleasedCount - 1 do
  begin
    Device := Controller^.Unreleased[Index];
    ReleaseGoneDeviceMemory(Controller, Device);
    if Device^.KeepsNodes then
      FreeKeptDeviceRecord(Device);
    Controller^.Unreleased[Index] := nil;
  end;
  Controller^.UnreleasedCount := 0;
end;

procedure UsbTakeDeviceAway(Device: PUsbDevice; What: PChar);
begin
  TakeDeviceAway(PXhciController(Device^.Controller), Device, What);
end;

procedure UsbWakePortWatcher(Device: PUsbDevice);
begin
  SignalEvent(PXhciController(Device^.Controller)^.PortsChanged);
end;

procedure UsbEnumerateDeviceAgain(Device: PUsbDevice);
begin
  if (Device = nil) or Device^.IsTakenAway then
    Exit;
  Device^.EnumerateAgain := True;
  SignalEvent(PXhciController(Device^.Controller)^.PortsChanged);
end;

procedure UsbAcquirePortLock(Device: PUsbDevice);
begin
  AcquireMutex(PXhciController(Device^.Controller)^.PortLock);
end;

procedure UsbReleasePortLock(Device: PUsbDevice);
begin
  ReleaseMutex(PXhciController(Device^.Controller)^.PortLock);
end;

function UsbResetDevice(Device: PUsbDevice): Boolean;
const
  PortLockWaitMilliseconds = 30000;
  PortLockPollMilliseconds = 20;
var
  Controller: PXhciController;
  Waited: QWord;
  PreviousLevel: TPriorityLevel;
  OldSlot: LongWord;
  Index: Integer;
  Ignored: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  Result := False;
  { The port watcher may be taking this very device away, and waiting
    for its class driver, which waits here: then the device is gone and
    the reset given up. }
  Waited := 0;
  while not TryAcquireMutex(Controller^.PortLock) do
  begin
    if Device^.IsGone or (Waited >= PortLockWaitMilliseconds) then
      Exit;
    SleepMilliseconds(PortLockPollMilliseconds);
    Inc(Waited, PortLockPollMilliseconds);
  end;
  if Device^.IsGone or Device^.IsTakenAway or Controller^.IsDead or Controller^.IsAsleep or
     Controller^.IsStopped then
  begin
    ReleaseMutex(Controller^.PortLock);
    Exit;
  end;
  AcquireMutex(Device^.TransferLock);
  { The old slot goes, and everything queued for it: a transfer still
    waited for fails, the interrupt reads stop until set up again. }
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  OldSlot := Device^.SlotId;
  if (OldSlot <> 0) and (OldSlot <= MaximumEnabledSlots) and (Controller^.Devices[OldSlot] = Device) then
    Controller^.Devices[OldSlot] := nil
  else
    OldSlot := 0;
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    Device^.InterruptPipes[Index].Trb := 0;
  for Index := 0 to MaximumIsochronousStreams - 1 do
    Device^.Isochronous[Index].Streaming := False;
  if Device^.Pending.Count > 0 then
  begin
    Device^.EventCode := CompletionDeviceGone;
    ClearPendingTransfer(Device^.Pending);
    SignalEvent(Device^.TransferDone);
  end;
  FailQueuedTransfers(Device, CompletionDeviceGone);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if OldSlot <> 0 then
  begin
    RunCommand(Controller, 0, (TrbTypeDisableSlot shl TrbTypeShift) or (OldSlot shl 24), Ignored);
    Controller^.ContextArray[OldSlot] := 0;
  end;
  Result := SetDeviceUpAgain(Controller, Device, False, @ReportResetFailure);
  if Result then
    ReportDeviceEvent(Device, ': reset on its port and set up again in place')
  else
    { Failed: the port watcher takes it away (its drivers told) and
      leaves the port alone until it is unplugged. }
    DisableDeviceSlot(Controller, Device);
  ReleaseMutex(Device^.TransferLock);
  ReleaseMutex(Controller^.PortLock);
  if not Result then
    SignalEvent(Controller^.PortsChanged);
end;

{ A port gained a connection: once it has stayed for 100 ms
  (DebounceRootPort), the device is set up as at startup; one that
  cannot be is left alone until its connection changes. }
procedure SetUpPluggedDevice(Controller: PXhciController; PortNumber: LongWord);
begin
  if not DebounceRootPort(Controller^.RootPorts, PortNumber) then
    Exit;
  ReportPortEvent(Controller, PortNumber, ': device plugged in');
  if not EnumerateDevice(Controller, PortNumber) then
  begin
    Controller^.PortFailed[PortNumber] := True;
    ReportPortEvent(Controller, PortNumber, ': the device could not be set up');
  end;
end;

{ Takes the device on root port PortNumber away, if there is one. }
procedure TakePortDeviceAway(Controller: PXhciController; PortNumber: LongWord; What: PChar);
begin
  if Controller^.PortDevices[PortNumber] = nil then
    Exit;
  TakeDeviceAway(Controller, Controller^.PortDevices[PortNumber], What);
  Controller^.PortDevices[PortNumber] := nil;
end;

{ Looks at root port PortNumber: its changes are cleared and what they
  and its state call for is done (Drivers.XhciPortStatus): a device
  unplugged is taken away, one replaced (unplugged and plugged in again
  while the watcher was busy, or its port disabled by an error, or its
  USB 3 link stuck) is taken away and the port set up again, a new
  connection is set up. }
procedure CheckPort(Controller: PXhciController; PortNumber: LongWord);
var
  Status: LongWord;
  Device: PUsbDevice;
begin
  Status := Read32(Controller^.Operational, PortOffset(PortNumber));
  if Status = ControllerGoneValue then
    Exit;
  ClearPortChanges(Controller, PortNumber, Status);
  if (Status and PortOverCurrentChange) <> 0 then
  begin
    if (Status and PortOverCurrentActive) <> 0 then
      ReportPortEvent(Controller, PortNumber, ': over-current')
    else if (Status and PortPower) = 0 then
    begin
      { The controller switched the port off for it: on again once it
        is over. }
      ReportPortEvent(Controller, PortNumber, ': over-current over, power switched on again');
      PowerRootPort(Controller^.RootPorts, PortNumber);
    end;
  end;
  if (Status and PortConnected) = 0 then
    Controller^.PortFailed[PortNumber] := False;
  Device := Controller^.PortDevices[PortNumber];
  { A suspended device's remote wakeup: its link left U3 by itself (a
    USB 2 port in resume signaling, a USB 3 link back in U0), which the
    link state change says. Its resume is asked (usb_remote_wakeup);
    the runtime power thread finishes the port's resume. }
  if ((Status and PortLinkStateChange) <> 0) and (Device <> nil) and Device^.PortSuspended and
     not Device^.IsGone and (Device^.Node <> nil) and ((Status and PortConnected) <> 0) and
     ((RootPortLinkState(Status) = LinkStateResume) or (RootPortLinkState(Status) = LinkStateU0)) then
  begin
    ReportDeviceEvent(Device, ': remote wakeup');
    RequestDevicePowerResume(Device^.Node);
  end;
  if (Device <> nil) and Device^.EnumerateAgain and not Device^.IsGone and ((Status and PortConnected) <> 0) then
  begin
    TakePortDeviceAway(Controller, PortNumber, ': device taken away to be set up again (a better driver wants it)');
    Controller^.PortFailed[PortNumber] := False;
    SetUpPluggedDevice(Controller, PortNumber);
    Exit;
  end;
  case DecideRootPortAction(Status, RootPortIsUsb3(Controller^.RootPorts, PortNumber), Device <> nil,
       (Device <> nil) and Device^.IsGone, Controller^.PortFailed[PortNumber]) of
    RootPortTakeAway:
      TakePortDeviceAway(Controller, PortNumber, ': device unplugged');
    RootPortReplace:
      begin
        TakePortDeviceAway(Controller, PortNumber,
          ': device taken away (its connection changed, or its port or link went down)');
        Controller^.PortFailed[PortNumber] := False;
        SetUpPluggedDevice(Controller, PortNumber);
      end;
    RootPortTakeFailedAway:
      begin
        { Failed while plugged in (a transfer that could not be taken off
          its endpoint): its class drivers are told here, where no lock
          of theirs is held, and the port is left alone until it
          changes. }
        TakePortDeviceAway(Controller, PortNumber, ': device failed, taken away');
        Controller^.PortFailed[PortNumber] := True;
      end;
    RootPortSetUp:
      begin
        if (Status and PortConnectChange) <> 0 then
          Controller^.PortFailed[PortNumber] := False;
        SetUpPluggedDevice(Controller, PortNumber);
      end;
  end;
end;

{ The hubs on the root ports, and every hub behind them: their ports
  that changed (Drivers.UsbHubs). Caller holds the port lock. }
procedure CheckHubs(Controller: PXhciController);
var
  PortNumber: LongWord;
begin
  for PortNumber := 1 to Controller^.MaximumPorts do
    if Controller^.PortDevices[PortNumber] <> nil then
      CheckUsbHubTree(Controller^.PortDevices[PortNumber]);
end;

{ The address of the endpoint of device context ContextIndex. }
function EndpointAddressOf(ContextIndex: LongWord): Byte;
begin
  Result := Byte(ContextIndex div 2);
  if (ContextIndex and 1) <> 0 then
    Result := Result or $80;
end;

{ Recovers an interrupt IN pipe whose read halted its endpoint (port
  watcher thread): the controller's side is reset (Reset Endpoint, then
  Set TR Dequeue Pointer past the failed read), the device's is cleared
  after a stall (CLEAR_FEATURE(ENDPOINT_HALT), as Linux's HID driver
  does), and reading starts again, a little later each time it failed
  again. A pipe that fails MaximumPipeRecoveries times with no report in
  between is no longer read. }
procedure RecoverInterruptPipe(Controller: PXhciController; Device: PUsbDevice; var Pipe: TUsbInterruptPipe);
var
  PreviousLevel: TPriorityLevel;
  Code: LongWord;
  Failures: LongWord;
  Target: LongWord;
  Ignored: LongWord;
begin
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Code := Pipe.FailedCode;
  Pipe.NeedsRecovery := False;
  Inc(Pipe.Failures);
  Failures := Pipe.Failures;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if Failures > MaximumPipeRecoveries then
  begin
    if Failures = MaximumPipeRecoveries + 1 then
      ReportDeviceFailure(Device, 'an interrupt endpoint keeps failing: it is no longer read');
    Exit;
  end;
  Target := (Pipe.ContextIndex shl 16) or (Device^.SlotId shl 24);
  RunCommand(Controller, 0, (TrbTypeResetEndpoint shl TrbTypeShift) or Target, Ignored);
  if not RunCommand(Controller, RingResumePointer(Device^.Rings[Pipe.ContextIndex]),
       (TrbTypeSetDequeuePointer shl TrbTypeShift) or Target, Ignored) then
  begin
    ReportDeviceFailure(Device, 'a halted interrupt endpoint could not be reset: it is no longer read');
    Exit;
  end;
  if Code = CompletionStall then
    UsbClearEndpointHalt(Device, EndpointAddressOf(Pipe.ContextIndex));
  SleepMilliseconds(10 * Failures);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  if not Device^.IsGone and (Pipe.Trb = 0) then
    QueueInterruptRead(Device, Pipe);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
end;

{ Every interrupt pipe of the controller's devices that needs it is
  recovered. Port watcher thread, the port lock held (only that thread
  takes devices away, so the records looked at stay). }
procedure RecoverInterruptPipes(Controller: PXhciController);
var
  PreviousLevel: TPriorityLevel;
  IsNeeded: Boolean;
  Slot: LongWord;
  Device: PUsbDevice;
  Index: Integer;
begin
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  IsNeeded := Controller^.PipesNeedRecovery;
  Controller^.PipesNeedRecovery := False;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if not IsNeeded then
    Exit;
  for Slot := 1 to MaximumEnabledSlots do
  begin
    Device := Controller^.Devices[Slot];
    { A device suspended at runtime has its pipes recovered when it
      resumes (UsbResumeDevicePipes asks again). }
    if (Device = nil) or Device^.IsGone or Device^.PipesPaused then
      Continue;
    for Index := 0 to Device^.InterruptPipeCount - 1 do
      if Device^.InterruptPipes[Index].NeedsRecovery then
        RecoverInterruptPipe(Controller, Device, Device^.InterruptPipes[Index]);
  end;
end;

{ True if the controller died: it reads as gone from the bus, or a host
  system or controller error halted it, or its command ring would not
  stop. The first time, every device on it is taken away (their
  transfers fail at once), so class drivers stop waiting for it. }
function HandleDeadController(Controller: PXhciController): Boolean;
var
  Status: LongWord;
  PortNumber: LongWord;
begin
  Status := Read32(Controller^.Operational, UsbStatus);
  if (Status = ControllerGoneValue) or ((Status and (StatusHostSystemError or StatusHostControllerError)) <> 0) then
    Controller^.IsDead := True;
  Result := Controller^.IsDead;
  if not Result or Controller^.IsDeathHandled then
    Exit;
  Controller^.IsDeathHandled := True;
  ReportControllerFailure(Controller, 'The controller stopped working: its devices are taken away');
  for PortNumber := 1 to Controller^.MaximumPorts do
    TakePortDeviceAway(Controller, PortNumber, ': device taken away (its controller stopped working)');
end;

procedure CheckPorts(Controller: PXhciController);
var
  PortNumber: LongWord;
begin
  { Suspended at runtime: its registers are left alone; a change on a
    port wakes it through its PCI function's PME, which resumes it. }
  if Controller^.IsRuntimeSuspended then
    Exit;
  { Kept up while its ports are looked at (hub_event's hold on the root
    hub), if it is up now. }
  if (Controller^.Node <> nil) and not HoldDevicePowerIfActive(Controller^.Node) then
    Exit;
  AcquireMutex(Controller^.PortLock);
  if Controller^.IsAsleep or Controller^.IsStopped or HandleDeadController(Controller) then
  begin
    ReleaseMutex(Controller^.PortLock);
    if Controller^.Node <> nil then
      ReleaseDevicePowerIdle(Controller^.Node);
    Exit;
  end;
  { Without an interrupt nobody else takes the port events off the ring. }
  if not Controller^.UsesInterrupts then
    ProcessEvents(Controller);
  for PortNumber := 1 to Controller^.MaximumPorts do
    CheckPort(Controller, PortNumber);
  CheckHubs(Controller);
  RecoverInterruptPipes(Controller);
  ReleaseMutex(Controller^.PortLock);
  if Controller^.Node <> nil then
    ReleaseDevicePowerIdle(Controller^.Node);
end;

function XhciControllerCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to ControllerCount - 1 do
    if not Controllers[Index]^.IsStopped then
      Inc(Result);
end;

procedure VisitUsbDevices(Visit: TUsbDeviceVisitor; Context: Pointer);
var
  Index: Integer;
  Controller: PXhciController;
  Slot: LongWord;
  Device: PUsbDevice;
  KeepGoing: Boolean;
begin
  KeepGoing := True;
  Index := 0;
  while KeepGoing and (Index < ControllerCount) do
  begin
    Controller := Controllers[Index];
    AcquireMutex(Controller^.PortLock);
    Slot := 1;
    while KeepGoing and (Slot <= MaximumEnabledSlots) and not Controller^.IsStopped do
    begin
      Device := Controller^.Devices[Slot];
      if (Device <> nil) and not Device^.IsGone and not Device^.IsTakenAway then
        KeepGoing := Visit(Device, Controller^.Number, Controller^.Pci, Context);
      Inc(Slot);
    end;
    ReleaseMutex(Controller^.PortLock);
    Inc(Index);
  end;
end;

function UsbDeviceGeneration: QWord;
begin
  Result := QWord(AtomicFetchAndAdd(DeviceGeneration, 0));
end;

{ One line for a port: its state and the device on it. }
procedure WritePortSummary(Controller: PXhciController; PortNumber: LongWord; Status: LongWord);
var
  Device: PUsbDevice;
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteRootPortLocation(Controller, PortNumber);
  if (Status and PortConnected) <> 0 then
    DebugWrite(': connected')
  else
    DebugWrite(': nothing connected');
  if (Status and PortEnabled) <> 0 then
    DebugWrite(', enabled')
  else
    DebugWrite(', not enabled');
  if (Status and PortPower) = 0 then
    DebugWrite(', no power');
  if (Status and PortOverCurrentActive) <> 0 then
    DebugWrite(', over-current');
  if RootPortIsUsb3(Controller^.RootPorts, PortNumber) then
    DebugWrite(', USB 3')
  else
    DebugWrite(', USB 2');
  DebugWrite(', speed ID ');
  DebugWriteDecimal((Status shr PortSpeedShift) and $F);
  DebugWrite(', link ');
  DebugWrite(RootPortLinkStateName(RootPortLinkState(Status)));
  Device := Controller^.PortDevices[PortNumber];
  if Device <> nil then
  begin
    DebugWrite(',');
    WriteUsbDeviceIdentity(Device);
  end
  else if Controller^.PortFailed[PortNumber] then
    DebugWrite(', its device could not be set up');
  DebugWriteLine('');
  DebugEndMessage;
  { What is behind a hub, a line each. }
  if Device <> nil then
    WriteUsbHubSummary(Device);
end;

procedure WriteUsbPortSummary;
var
  Index: Integer;
  Controller: PXhciController;
  PortNumber: LongWord;
  Status: LongWord;
  LinkState: LongWord;
  Unpowered: LongWord;
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  DebugWriteDecimal(ControllerCount);
  DebugWriteLine(' xHCI controllers running');
  DebugEndMessage;
  for Index := 0 to ControllerCount - 1 do
  begin
    Controller := Controllers[Index];
    if Controller^.IsStopped then
      Continue;
    { Up while its registers are read. }
    if Controller^.Node <> nil then
      HoldDevicePower(Controller^.Node);
    AcquireMutex(Controller^.PortLock);
    Unpowered := 0;
    for PortNumber := 1 to Controller^.MaximumPorts do
      if (Read32(Controller^.Operational, PortOffset(PortNumber)) and PortPower) = 0 then
        Inc(Unpowered);
    DebugBeginMessage;
    DebugWriteTag('usb');
    DebugWrite('Controller ');
    WriteControllerName(Controller);
    DebugWrite(': ');
    DebugWriteDecimal(Controller^.MaximumPorts);
    DebugWrite(' ports, ');
    DebugWriteDecimal(Unpowered);
    DebugWriteLine(' without power');
    DebugEndMessage;
    for PortNumber := 1 to Controller^.MaximumPorts do
    begin
      Status := Read32(Controller^.Operational, PortOffset(PortNumber));
      LinkState := RootPortLinkState(Status);
      { An empty port sits in Rx.Detect (USB 3) or disabled (USB 2). }
      if ((Status and (PortConnected or PortEnabled or PortOverCurrentActive)) <> 0) or
         (Controller^.PortDevices[PortNumber] <> nil) or
         (((Status and PortPower) <> 0) and (LinkState <> LinkStateRxDetect) and
          (LinkState <> LinkStateDisabled)) then
        WritePortSummary(Controller, PortNumber, Status);
    end;
    ReleaseMutex(Controller^.PortLock);
    if Controller^.Node <> nil then
      ReleaseDevicePowerIdle(Controller^.Node);
  end;
end;

{ A controller's port watcher thread, until its stop tells it to end. }
procedure RunPortWatcher(Context: Pointer);
var
  Controller: PXhciController;
begin
  Controller := PXhciController(Context);
  while not Controller^.WatcherStopping do
  begin
    WaitForEventWithOptions(Controller^.PortsChanged, PortWatchIntervalMilliseconds, False);
    if Controller^.WatcherStopping then
      Break;
    CheckPorts(Controller);
  end;
  SignalEvent(Controller^.WatcherEnded);
end;

{ The controller's port watcher, made in its node's name. }
function StartPortWatcher(Controller: PXhciController): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  if Controller^.HasWatcher then
    Exit(True);
  Controller^.WatcherStopping := False;
  ResetEvent(Controller^.WatcherEnded);
  if Controller^.Node <> nil then
    PreviousOwner := EnterLedgerOwner(Controller^.Node^.Id)
  else
    PreviousOwner := EnterLedgerOwner(CurrentLedgerOwner);
  Controller^.HasWatcher := CreateSystemThread(@RunPortWatcher, Controller, PortWatcherPriority, 'UsbPorts',
    False) <> nil;
  LeaveLedgerOwner(PreviousOwner);
  Result := Controller^.HasWatcher;
  if not Result then
    ReportControllerFailure(Controller, 'Its port watcher thread could not be made: plugging in is not noticed');
end;

procedure StartUsbPortWatchers;
var
  Index: Integer;
begin
  WatchersMayRun := True;
  for Index := 0 to ControllerCount - 1 do
    if not Controllers[Index]^.IsStopped then
      StartPortWatcher(Controllers[Index]);
end;

{ Tells the port watcher to end and waits for it; False if it did not
  in time (busy setting a device up that does not answer). }
function EndPortWatcher(Controller: PXhciController): Boolean;
begin
  if not Controller^.HasWatcher then
    Exit(True);
  Controller^.WatcherStopping := True;
  SignalEvent(Controller^.PortsChanged);
  Result := WaitForEventWithOptions(Controller^.WatcherEnded, WatcherEndMilliseconds, False) = WaitSignaled;
  if Result then
    Controller^.HasWatcher := False;
end;

{ Describes the controller for its start-up line. }
procedure WriteControllerName(Controller: PXhciController);
begin
  if Controller^.Pci <> nil then
  begin
    DebugWriteHex(Controller^.Pci^.VendorId, 4);
    DebugWrite(':');
    DebugWriteHex(Controller^.Pci^.DeviceId, 4);
  end
  else
  begin
    DebugWrite(@Controller^.Platform^.Path[0]);
    if Controller^.Platform^.DeviceTreeNode = NoDeviceTreeNode then
      DebugWrite(' (ACPI ')
    else
      DebugWrite(' (DT ');
    DebugWrite(@Controller^.Platform^.HardwareId[0]);
    DebugWrite(')');
  end;
end;

{ ", USB 2.0 ports 1-4, USB 3.1 ports 5-8": its root hubs. }
procedure WriteProtocols(Controller: PXhciController);
var
  Index: Integer;
  Protocol: ^TXhciProtocol;
begin
  for Index := 0 to Controller^.RootPorts.Protocols.Count - 1 do
  begin
    Protocol := @Controller^.RootPorts.Protocols.Protocols[Index];
    DebugWrite(', USB ');
    DebugWriteDecimal(Protocol^.MajorRevision);
    DebugWrite('.');
    DebugWriteHex(Protocol^.MinorRevision shr 4, 1);
    if (Protocol^.MinorRevision and $F) <> 0 then
      DebugWriteHex(Protocol^.MinorRevision and $F, 1);
    DebugWrite(' ports ');
    DebugWriteDecimal(Protocol^.FirstPort);
    if Protocol^.PortCount > 1 then
    begin
      DebugWrite('-');
      DebugWriteDecimal(Protocol^.FirstPort + Protocol^.PortCount - 1);
    end;
  end;
end;

{ Connects the controller's interrupt: MSI-X or MSI on PCI, the _CRS
  interrupt of a platform device. False if it is to be polled. }
function ConnectControllerInterrupt(Controller: PXhciController): Boolean;
begin
  if Controller^.Pci <> nil then
    Result := ConnectPciInterrupt(Controller^.Pci, @HandleXhciInterrupt, Controller) <> PciInterruptNone
  else
    Result := ConnectPlatformInterrupt(Controller^.Platform, 0, @HandleXhciInterrupt, Controller);
end;

{ Its interrupt taken away (the controller reset, so it raises none),
  then the deferred call it queues, so neither runs again. }
procedure DisconnectControllerInterrupt(Controller: PXhciController);
begin
  if Controller^.InterruptConnected then
  begin
    if Controller^.Pci <> nil then
      DisconnectPciMessageInterrupt(Controller^.Pci, @HandleXhciInterrupt, Controller)
    else
      DisconnectPlatformInterrupt(Controller^.Platform, 0, @HandleXhciInterrupt, Controller);
    Controller^.InterruptConnected := False;
  end;
  Controller^.UsesInterrupts := False;
  CancelDeferredCall(Controller^.ProcessEventsCall);
end;

{ Starts a controller whose registers are mapped at Capabilities (and
  whose Pci or Platform, and Dma, are filled in; its record from
  ControllerRecordFor): False if it could not be reset or run. Found:
  how many devices it found on its root ports. A controller started
  again (its driver's restart) finds its devices in the places of
  those it had, whose nodes were kept: the nodes of those not found
  again go once its ports and hubs were looked at. }
function StartController(Controller: PXhciController; out Found: Integer): Boolean;
const
  CapabilityAddresses64 = 1;
  { No xHCI data structure (ring, context, scratchpad) may cross a 64
    KiB line (xHCI 1.2, table 6-1). }
  StructureBoundary = 64 * 1024;
var
  Parameters: LongWord;
  PortNumber: LongWord;
  PoweredPorts: LongWord;
  Status: LongWord;
begin
  Result := False;
  Found := 0;
  if Controller^.Number = 0 then
  begin
    Inc(LastControllerNumber);
    Controller^.Number := LastControllerNumber;
  end;
  LimitDmaBoundary(Controller^.Dma, StructureBoundary);
  Controller^.InterfaceVersion := PWord(Controller^.Capabilities + 2)^;
  Controller^.Operational := Controller^.Capabilities + Controller^.Capabilities[CapabilityLengthRegister];
  Controller^.Runtime := Controller^.Capabilities +
    (Read32(Controller^.Capabilities, RuntimeOffsetRegister) and not LongWord($1F));
  Controller^.Doorbells := PLongWord(Controller^.Capabilities +
    (Read32(Controller^.Capabilities, DoorbellOffsetRegister) and not LongWord(3)));
  Parameters := Read32(Controller^.Capabilities, StructuralParameters1);
  Controller^.MaximumSlots := Parameters and $FF;
  if Controller^.MaximumSlots > MaximumEnabledSlots then
    Controller^.MaximumSlots := MaximumEnabledSlots;
  Controller^.MaximumPorts := Parameters shr 24;
  if Controller^.MaximumPorts > MaximumRootPorts then
    Controller^.MaximumPorts := MaximumRootPorts;
  Controller^.RootPorts.Operational := Controller^.Operational;
  Controller^.RootPorts.PortCount := Controller^.MaximumPorts;
  ReadXhciProtocols(@ReadCapabilityRegister, Controller^.Capabilities, ExtendedCapabilities(Controller),
    Controller^.RootPorts.Protocols);
  Controller^.ContextSize := 32;
  if (Read32(Controller^.Capabilities, CapabilityParameters1) and 4) <> 0 then
    Controller^.ContextSize := 64;
  { Interface 1.1 and later may take large ESIT payloads (then a
    SuperSpeed isochronous endpoint's Mult stays 0). }
  Controller^.LargeEsit := (Controller^.InterfaceVersion > $100) and
    ((Read32(Controller^.Capabilities, CapabilityParameters2) and CapabilityLargeEsit) <> 0);
  Controller^.CapabilityParameters1 := Read32(Controller^.Capabilities, CapabilityParameters1);
  Controller^.StreamsBroken := (Controller^.Pci <> nil) and
    XhciStreamsBroken(Controller^.Pci^.VendorId, Controller^.Pci^.DeviceId);
  { A controller without 64-bit addressing reaches only the low 4 GiB. }
  if (Read32(Controller^.Capabilities, CapabilityParameters1) and CapabilityAddresses64) = 0 then
    LimitDmaBusAddresses(Controller^.Dma, QWord(1) shl 32);
  InitializeSpinLock(Controller^.EventLock);
  InitializeMutex(Controller^.CommandLock);
  InitializeEvent(Controller^.CommandDone, EventKindNotification, False);
  InitializeDeferredCall(Controller^.ProcessEventsCall, @ProcessEvents, Controller);

  TakeOverFromFirmware(Controller);
  if not ResetHostController(Controller) then
    Exit;
  InitializeEvent(Controller^.PortsChanged, EventKindSynchronization, False);
  InitializeEvent(Controller^.WatcherEnded, EventKindNotification, False);
  if AllocateDmaBuffer(Controller^.Dma, PageSize, DmaShared, Controller^.ContextArrayDma) then
  begin
    Controller^.ContextArray := PQWord(Controller^.ContextArrayDma.Address);
    Controller^.ContextArrayBusAddress := Controller^.ContextArrayDma.DeviceAddress;
  end;
  if (Controller^.ContextArray = nil) or not AllocateScratchpads(Controller) or
     not AllocateProducerRing(Controller^.Dma, Controller^.CommandRing) or
     not AllocateEventRing(Controller^.Dma, Controller^.EventRing) then
  begin
    FreeControllerMemory(Controller);
    Exit;
  end;
  Controller^.UsesInterrupts := ConnectControllerInterrupt(Controller);
  Controller^.InterruptConnected := Controller^.UsesInterrupts;
  if not RunHostController(Controller) then
  begin
    ResetHostController(Controller);
    DisconnectControllerInterrupt(Controller);
    FreeControllerMemory(Controller);
    Exit;
  end;

  DebugBeginMessage;
  DebugWriteTag('xhci');
  DebugWrite('Controller ');
  WriteControllerName(Controller);
  DebugWrite(', ');
  DebugWriteDecimal(Controller^.MaximumPorts);
  if Controller^.UsesInterrupts then
    DebugWrite(' ports, interrupts')
  else
    DebugWrite(' ports, polled');
  if not Controller^.Dma.Coherent then
  begin
    DebugWrite(', ');
    DebugWrite(DmaCoherenceText(Controller^.Dma));
  end;
  WriteProtocols(Controller);
  DebugWriteLine('');
  DebugEndMessage;

  Controller^.IsStopped := False;
  RegisterPowerHandler('xHCI', PowerStageBuses, @SuspendController, @ResumeController, Controller);
  if Controller^.Pci <> nil then
    AllowPciLowPowerInIdle(Controller^.Pci);
  PoweredPorts := PowerRootPorts(Controller^.RootPorts);
  if PoweredPorts > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('xhci');
    DebugWrite('Controller ');
    WriteControllerName(Controller);
    DebugWrite(': power switched on for ');
    DebugWriteDecimal(PoweredPorts);
    DebugWriteLine(' ports');
    DebugEndMessage;
  end;
  WaitForRootPortsToSettle(Controller^.RootPorts);
  { Each port's changes are cleared before it is looked at: from then on
    a change bit means a device came or went (the port's own reset
    clears what it causes). A device that fails here is tried again by
    the port watcher only once its connection changes. }
  for PortNumber := 1 to Controller^.MaximumPorts do
  begin
    Status := Read32(Controller^.Operational, PortOffset(PortNumber));
    ClearPortChanges(Controller, PortNumber, Status);
    if (Status and PortConnected) = 0 then
      Continue;
    if EnumerateDevice(Controller, PortNumber) then
      Inc(Found)
    else
    begin
      Controller^.PortFailed[PortNumber] := True;
      ReportPortEvent(Controller, PortNumber, ': the device could not be set up');
    end;
  end;
  { The devices behind hubs, now too, so a disk behind one is there
    before the file systems are mounted. }
  CheckHubs(Controller);
  if Controller^.Node <> nil then
    RemoveDetachedUsbNodes(Controller^.Node);
  if WatchersMayRun then
    StartPortWatcher(Controller);
  Result := True;
end;

{ --- Controller records ---------------------------------------------------------- }

{ The record of the controller on Pci or Platform (one stopped keeps its
  record, and its number, for its next start), nil if none. }
function FindControllerRecord(Pci: PPciDevice; Platform: PPlatformDevice): PXhciController;
var
  Index: Integer;
begin
  for Index := 0 to ControllerCount - 1 do
    if ((Pci <> nil) and (Controllers[Index]^.Pci = Pci)) or
       ((Platform <> nil) and (Controllers[Index]^.Platform = Platform)) then
      Exit(Controllers[Index]);
  Result := nil;
end;

{ A stopped record's state from its last run, cleared for a start (its
  number and port lock stay: a visitor may be taking the lock). }
procedure ClearControllerState(Controller: PXhciController);
begin
  Controller^.Capabilities := nil;
  Controller^.RegistersBytes := 0;
  Controller^.PendingCommandTrb := 0;
  Controller^.CommandCode := 0;
  Controller^.CommandSlot := 0;
  Controller^.IsDead := False;
  Controller^.IsDeathHandled := False;
  Controller^.PipesNeedRecovery := False;
  Controller^.IsAsleep := False;
  Controller^.HasWatcher := False;
  Controller^.WatcherStopping := False;
  Controller^.UsesInterrupts := False;
  Controller^.InterruptConnected := False;
  Controller^.UnreleasedCount := 0;
  FillMemory(@Controller^.Devices[0], SizeOf(Controller^.Devices), 0);
  FillMemory(@Controller^.PortDevices[1], SizeOf(Controller^.PortDevices), 0);
  FillMemory(@Controller^.PortFailed[1], SizeOf(Controller^.PortFailed), 0);
end;

{ The record for a start of the controller on Pci or Platform: its own
  from an earlier run, or a new one, listed (the kernel's: it outlives
  its driver's stops). nil if it runs already or there is no room. }
function ControllerRecordFor(Pci: PPciDevice; Platform: PPlatformDevice; Node: PDeviceNode): PXhciController;
begin
  Result := FindControllerRecord(Pci, Platform);
  if Result <> nil then
  begin
    if not Result^.IsStopped then
      Exit(nil);
    ClearControllerState(Result);
  end
  else
  begin
    if ControllerCount >= MaximumControllers then
      Exit(nil);
    Result := PXhciController(AllocateZeroedKernelMemory(SizeOf(TXhciController)));
    if Result = nil then
      Exit;
    SetKernelMemoryOwner(Result, LedgerOwnerKernel);
    InitializeMutex(Result^.PortLock);
    Result^.IsStopped := True;
    Result^.Pci := Pci;
    Result^.Platform := Platform;
    Controllers[ControllerCount] := Result;
    Inc(ControllerCount);
  end;
  Result^.Node := Node;
end;

function ControllerOfNode(Node: PDeviceNode): PXhciController;
var
  Index: Integer;
begin
  for Index := 0 to ControllerCount - 1 do
    if Controllers[Index]^.Node = Node then
      Exit(Controllers[Index]);
  Result := nil;
end;

{ --- Runtime power ------------------------------------------------------------ }

const
  { USBCMD's Controller Save State and Controller Restore State, USBSTS's
    Save and Restore State Status and Save/Restore Error. }
  CommandSaveState = LongWord(1) shl 8;
  CommandRestoreState = LongWord(1) shl 9;
  StatusSaving = LongWord(1) shl 8;
  StatusRestoring = LongWord(1) shl 9;
  StatusSaveRestoreError = LongWord(1) shl 10;
  NotificationControlRegister = $14;
  { PORTSC's wake on connect, disconnect and over-current. }
  PortWakeOnConnect = LongWord(1) shl 25;
  PortWakeOnDisconnect = LongWord(1) shl 26;
  PortWakeOnOverCurrent = LongWord(1) shl 27;
  { xhci_suspend's wait for Save State; xhci_resume's for Controller Not
    Ready (10 s) and Restore State (100 ms); the run after (250 ms). }
  SaveStateMilliseconds = 20;
  ControllerReadyMilliseconds = 10000;
  RestoreStateMilliseconds = 100;
  RunAgainMilliseconds = 250;
  { xhci_set_link_state to U3 on a USB 3 port: up to 16 looks 4-8 ms
    apart; to U0 from U3, the U3 exit's port change, up to 500 ms. }
  LinkU3Looks = 16;
  LinkU3LookMilliseconds = 6;
  LinkU0Milliseconds = 500;
  { USB 3 devices send their U3 wake again 100 ms after a first one
    failed: xhci_resume looks again after 120 ms. }
  WakeAgainMilliseconds = 120;
  { xhci_bus_suspend's usleep_range(5000, 10000) after suspending ports. }
  BusSuspendSettleMilliseconds = 10;
  { The port lock, for a resume that sets the devices up again. }
  PortLockMilliseconds = 5000;
  { XHCI_PORT_POLLING_LFPS_TIME: a USB 3 port in link training is given
    this long, ten times at most, before the bus suspends. }
  PollingLfpsMilliseconds = 36;
  PollingRetries = 10;
  { xhci_bus_suspend's next_statechange (10 ms), and xhci_resume's wait
    for a root hub resumed before it (100 ms). }
  BusStateChangeMilliseconds = 10;
  StateChangeSettleMilliseconds = 100;

function Read64(Base: PByte; Offset: LongWord): QWord;
begin
  Result := QWord(Read32(Base, Offset)) or (QWord(Read32(Base, Offset + 4)) shl 32);
end;

function UsbDeviceStreamsOpen(Device: PUsbDevice): Boolean;
var
  Stream: Integer;
begin
  for Stream := 0 to MaximumIsochronousStreams - 1 do
    if Device^.IsochronousContexts[Stream] <> 0 then
      Exit(True);
  Result := False;
end;

function UsbRootPortLinkState(Device: PUsbDevice): LongWord;
var
  Controller: PXhciController;
begin
  Controller := PXhciController(Device^.Controller);
  if (Device^.Parent <> nil) or Controller^.IsRuntimeSuspended or Controller^.IsDead then
    Exit($FF);
  Result := RootPortLinkState(Read32(Controller^.Operational, PortOffset(Device^.PortNumber)));
end;

var
  LostStateResumes: LongInt = 0;

function UsbControllerLostStateCount: LongInt;
begin
  Result := LostStateResumes;
end;

function UsbControllerSuspendedAtRuntime(Device: PUsbDevice): Boolean;
begin
  Result := PXhciController(Device^.Controller)^.IsRuntimeSuspended;
end;

procedure UsbPauseDevicePipes(Device: PUsbDevice);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Contexts: LongWord;
  ContextIndex: LongWord;
  Index: Integer;
  Target: LongWord;
  Ignored: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Device^.PipesPaused := True;
  Contexts := 0;
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    if Device^.InterruptPipes[Index].Trb <> 0 then
      Contexts := Contexts or (LongWord(1) shl Device^.InterruptPipes[Index].ContextIndex);
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if Device^.IsGone or Controller^.IsDead then
    Exit;
  for ContextIndex := 2 to MaximumEndpointContexts - 1 do
    if (Contexts and (LongWord(1) shl ContextIndex)) <> 0 then
    begin
      { Stopped (refused if it halted meanwhile: the port watcher's
        recovery has it), then its dequeue pointer past the read. }
      Target := (ContextIndex shl 16) or (Device^.SlotId shl 24);
      RunCommand(Controller, 0, (TrbTypeStopEndpoint shl TrbTypeShift) or Target, Ignored);
      RunCommand(Controller, RingResumePointer(Device^.Rings[ContextIndex]),
        (TrbTypeSetDequeuePointer shl TrbTypeShift) or Target, Ignored);
    end;
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  for Index := 0 to Device^.InterruptPipeCount - 1 do
    if (Contexts and (LongWord(1) shl Device^.InterruptPipes[Index].ContextIndex)) <> 0 then
      Device^.InterruptPipes[Index].Trb := 0;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
end;

procedure UsbResumeDevicePipes(Device: PUsbDevice);
var
  Controller: PXhciController;
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Recover: Boolean;
begin
  Controller := PXhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.EventLock);
  Device^.PipesPaused := False;
  Recover := False;
  if not Device^.IsGone then
    for Index := 0 to Device^.InterruptPipeCount - 1 do
      if Device^.InterruptPipes[Index].NeedsRecovery then
        Recover := True
      else if (Device^.InterruptPipes[Index].Trb = 0) and not Device^.InterruptPipes[Index].Held then
        QueueInterruptRead(Device, Device^.InterruptPipes[Index]);
  if Recover then
    Controller^.PipesNeedRecovery := True;
  ReleaseSpinLock(Controller^.EventLock, PreviousLevel);
  if Recover then
    SignalEvent(Controller^.PortsChanged);
end;

{ xhci_set_link_state: the link state written with its strobe. }
procedure SetRootPortLinkState(Controller: PXhciController; PortNumber, State: LongWord);
var
  Status: LongWord;
begin
  Status := PortStatusNeutral(Read32(Controller^.Operational, PortOffset(PortNumber)));
  Status := (Status and not (PortLinkStateMask shl PortLinkStateShift)) or PortLinkWriteStrobe or
    (State shl PortLinkStateShift);
  Write32(Controller^.Operational, PortOffset(PortNumber), Status);
end;

{ The link state change bit alone written back (its port's other
  changes are the port watcher's). }
procedure ClearRootPortLinkChange(Controller: PXhciController; PortNumber: LongWord);
begin
  Write32(Controller^.Operational, PortOffset(PortNumber),
    PortStatusNeutral(Read32(Controller^.Operational, PortOffset(PortNumber))) or PortLinkStateChange);
end;

function UsbSuspendRootPort(Device: PUsbDevice): Boolean;
var
  Controller: PXhciController;
  PortNumber: LongWord;
  Status: LongWord;
  Look: LongWord;
begin
  Controller := PXhciController(Device^.Controller);
  PortNumber := Device^.PortNumber;
  if Controller^.IsDead or Device^.IsGone then
    Exit(False);
  Status := Read32(Controller^.Operational, PortOffset(PortNumber));
  if RootPortIsUsb3(Controller^.RootPorts, PortNumber) then
  begin
    { SetPortFeature(PORT_LINK_STATE, U3): the port must be enabled. }
    if (Status and PortEnabled) = 0 then
      Exit(False);
    SetRootPortLinkState(Controller, PortNumber, LinkStateU3);
    for Look := 1 to LinkU3Looks do
    begin
      SleepMilliseconds(LinkU3LookMilliseconds);
      if RootPortLinkState(Read32(Controller^.Operational, PortOffset(PortNumber))) = LinkStateU3 then
        Break;
    end;
    Exit(True);
  end;
  { SetPortFeature(PORT_SUSPEND): from U0 (back there first from U1 or
    U2), the port enabled and not resetting. }
  if RootPortLinkState(Status) <> LinkStateU0 then
  begin
    SetRootPortLinkState(Controller, PortNumber, LinkStateU0);
    SleepMilliseconds(10);
    Status := Read32(Controller^.Operational, PortOffset(PortNumber));
  end;
  if ((Status and PortEnabled) = 0) or ((Status and PortReset) <> 0) or
     (RootPortLinkState(Status) >= LinkStateU3) then
    Exit(False);
  SetRootPortLinkState(Controller, PortNumber, LinkStateU3);
  { "wait device to enter" }
  SleepMilliseconds(10);
  Result := True;
end;

{ Waits for a USB 3 link to reach U0 (the U3 exit's port change). }
function WaitForLinkU0(Controller: PXhciController; PortNumber: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    if RootPortLinkState(Read32(Controller^.Operational, PortOffset(PortNumber))) = LinkStateU0 then
      Exit(True);
    SleepMilliseconds(5);
    Inc(Waited, 5);
  until Waited >= LinkU0Milliseconds;
  Result := False;
end;

function UsbResumeRootPort(Device: PUsbDevice): Boolean;
var
  Controller: PXhciController;
  PortNumber: LongWord;
  Status: LongWord;
  State: LongWord;
  IsUsb3: Boolean;
begin
  Controller := PXhciController(Device^.Controller);
  PortNumber := Device^.PortNumber;
  if Controller^.IsDead or Device^.IsGone then
    Exit(False);
  IsUsb3 := RootPortIsUsb3(Controller^.RootPorts, PortNumber);
  Status := Read32(Controller^.Operational, PortOffset(PortNumber));
  State := RootPortLinkState(Status);
  if State = LinkStateU3 then
  begin
    { usb_port_resume through xhci_hub_control: a USB 3 link set to U0
      and its exit waited for; a USB 2 port driven in resume for
      USB_RESUME_TIMEOUT, then to U0. Then usb_port_resume's own
      USB_RESUME_TIMEOUT. }
    if IsUsb3 then
    begin
      SetRootPortLinkState(Controller, PortNumber, LinkStateU0);
      WaitForLinkU0(Controller, PortNumber);
    end
    else
    begin
      if (Status and PortEnabled) = 0 then
        Exit(False);
      SetRootPortLinkState(Controller, PortNumber, LinkStateResume);
      SleepMilliseconds(UsbResumeTimeoutMilliseconds);
      SetRootPortLinkState(Controller, PortNumber, LinkStateU0);
    end;
    SleepMilliseconds(UsbResumeTimeoutMilliseconds);
  end
  else if State = LinkStateResume then
  begin
    { A remote wakeup: the device signals resume; the host finishes it
      USB_RESUME_TIMEOUT later (xhci_handle_usb2_port_link_resume), a
      USB 3 device's link reaches U0 by itself. }
    if IsUsb3 then
      WaitForLinkU0(Controller, PortNumber)
    else
    begin
      SleepMilliseconds(UsbResumeTimeoutMilliseconds);
      SetRootPortLinkState(Controller, PortNumber, LinkStateU0);
    end;
  end
  else if State = LinkStateRecovery then
    WaitForLinkU0(Controller, PortNumber);
  { SuspendCleared: the link change cleared, TRSMRCY. }
  ClearRootPortLinkChange(Controller, PortNumber);
  SleepMilliseconds(UsbResumeRecoveryMilliseconds);
  { check_port_resume_type: still connected, enabled, powered and not
    suspended. }
  Status := Read32(Controller^.Operational, PortOffset(PortNumber));
  State := RootPortLinkState(Status);
  Result := (Status <> ControllerGoneValue) and ((Status and PortConnected) <> 0) and
    ((Status and PortEnabled) <> 0) and ((Status and PortPower) <> 0) and (State < LinkStateU3);
end;

{ xhci_bus_suspend and xhci_disable_hub_port_wake for both root hubs,
  with wake enabled (the root hub's remote wakeup is armed at runtime:
  the hub driver's interface needs it). Busy if a port is resuming, has
  a new connection or an over-current. }
function SuspendRootHubs(Controller: PXhciController): Boolean;
var
  PortNumber: LongWord;
  Status: LongWord;
  Value: LongWord;
  Suspended: Boolean;
  Values: array[1..MaximumRootPorts] of LongWord;
  Retries: LongWord;
begin
  Result := False;
  Suspended := False;
  for PortNumber := 1 to Controller^.MaximumPorts do
  begin
    Status := Read32(Controller^.Operational, PortOffset(PortNumber));
    Retries := PollingRetries;
    while RootPortIsUsb3(Controller^.RootPorts, PortNumber) and (Retries > 0) and
      (RootPortLinkState(Status) = LinkStatePolling) do
    begin
      SleepMilliseconds(PollingLfpsMilliseconds);
      Dec(Retries);
      Status := Read32(Controller^.Operational, PortOffset(PortNumber));
    end;
    Values[PortNumber] := 0;
    if Status = ControllerGoneValue then
      Exit;
    if RootPortLinkState(Status) = LinkStateResume then
      Exit;
    if (Status and PortOverCurrentActive) <> 0 then
      Exit;
    Value := PortStatusNeutral(Status);
    if ((Status and PortEnabled) <> 0) and (RootPortLinkState(Status) = LinkStateU0) then
    begin
      if (Status and PortConnectChange) <> 0 then
        Exit;
      { A port in U0 with no suspended device (one that failed to be set
        up): to U3 as well. }
      Value := (Value and not (PortLinkStateMask shl PortLinkStateShift)) or PortLinkWriteStrobe or
        (LinkStateU3 shl PortLinkStateShift);
      Suspended := True;
    end;
    if (Status and PortConnected) <> 0 then
      Value := (Value or PortWakeOnOverCurrent or PortWakeOnDisconnect) and not PortWakeOnConnect
    else
      Value := (Value or PortWakeOnOverCurrent or PortWakeOnConnect) and not PortWakeOnDisconnect;
    { xhci_disable_hub_port_wake: a stale internal wake of a port with
      nothing connected cleared. }
    if (Status and (PortConnectChange or PortConnected)) = 0 then
      Value := Value or PortConnectChange;
    if Value <> PortStatusNeutral(Status) then
      Values[PortNumber] := Value;
  end;
  for PortNumber := 1 to Controller^.MaximumPorts do
    if Values[PortNumber] <> 0 then
      Write32(Controller^.Operational, PortOffset(PortNumber), Values[PortNumber]);
  if Suspended then
    SleepMilliseconds(BusSuspendSettleMilliseconds);
  Controller^.NextStateChange := ClockTickCount + MillisecondsToTicks(BusStateChangeMilliseconds);
  Result := True;
end;

{ A USB 3 root port with its link in U3 (bus_state's suspended_ports or
  bus_suspended of the USB 3 root hub). }
function Usb3PortSuspended(Controller: PXhciController): Boolean;
var
  PortNumber: LongWord;
begin
  for PortNumber := 1 to Controller^.MaximumPorts do
    if RootPortIsUsb3(Controller^.RootPorts, PortNumber) and
       (RootPortLinkState(Read32(Controller^.Operational, PortOffset(PortNumber))) = LinkStateU3) then
      Exit(True);
  Result := False;
end;

{ xhci_pending_portevent. }
function PortEventPending(Controller: PXhciController): Boolean;
var
  PortNumber: LongWord;
  Status: LongWord;
begin
  if (Read32(Controller^.Operational, UsbStatus) and StatusEventInterrupt) <> 0 then
    Exit(True);
  for PortNumber := 1 to Controller^.MaximumPorts do
  begin
    Status := Read32(Controller^.Operational, PortOffset(PortNumber));
    if ((Status and PortChangeBits) <> 0) or (RootPortLinkState(Status) = LinkStateResume) then
      Exit(True);
  end;
  Result := False;
end;

procedure SaveControllerRegisters(Controller: PXhciController);
begin
  Controller^.SavedCommand := Read32(Controller^.Operational, UsbCommand);
  Controller^.SavedNotification := Read32(Controller^.Operational, NotificationControlRegister);
  Controller^.SavedContextArray := Read64(Controller^.Operational, ContextArrayPointer);
  Controller^.SavedConfigure := Read32(Controller^.Operational, ConfigureRegister);
  Controller^.SavedSegmentTableSize := Read32(Interrupter(Controller), InterrupterSegmentTableSize);
  Controller^.SavedSegmentTableBase := Read64(Interrupter(Controller), InterrupterSegmentTableBase);
  Controller^.SavedDequeue := Read64(Interrupter(Controller), InterrupterDequeuePointer);
  Controller^.SavedManagement := Read32(Interrupter(Controller), InterrupterManagement);
  Controller^.SavedModeration := Read32(Interrupter(Controller), InterrupterModeration);
end;

procedure RestoreControllerRegisters(Controller: PXhciController);
begin
  Write32(Controller^.Operational, UsbCommand, Controller^.SavedCommand);
  Write32(Controller^.Operational, NotificationControlRegister, Controller^.SavedNotification);
  Write64(Controller^.Operational, ContextArrayPointer, Controller^.SavedContextArray);
  Write32(Controller^.Operational, ConfigureRegister, Controller^.SavedConfigure);
  Write32(Interrupter(Controller), InterrupterSegmentTableSize, Controller^.SavedSegmentTableSize);
  Write64(Interrupter(Controller), InterrupterSegmentTableBase, Controller^.SavedSegmentTableBase);
  Write64(Interrupter(Controller), InterrupterDequeuePointer, Controller^.SavedDequeue);
  Write32(Interrupter(Controller), InterrupterManagement, Controller^.SavedManagement);
  Write32(Interrupter(Controller), InterrupterModeration, Controller^.SavedModeration);
end;

procedure ReportControllerPower(Controller: PXhciController; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('xhci');
  WriteControllerName(Controller);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function ResetXhciAfterRuntimeSuspend(Controller: PXhciController): TRuntimePowerAnswer; forward;

{ hcd_pci_runtime_suspend's xhci_pci_suspend: the root hubs suspended
  (every device below is already: their nodes are its children), then
  xhci_suspend: halted, the command ring emptied, the registers saved,
  Controller Save State. Busy (the controller left running) where Linux
  fails with a timeout. }
function SuspendXhciAtRuntime(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Controller: PXhciController;
  Status: LongWord;
  HaltMilliseconds: LongWord;
begin
  Controller := ControllerOfNode(Node);
  if (Controller = nil) or Controller^.IsStopped or Controller^.IsDead or ControllerRemoved(Controller) then
    Exit(RuntimePowerDone);
  if not SuspendRootHubs(Controller) then
    Exit(RuntimePowerBusy);
  if (Controller^.SuspendQuirks and XhciQuirkSuspendDelay) <> 0 then
    SleepMilliseconds(2);
  { From here its registers are not looked at by others. }
  Controller^.IsRuntimeSuspended := True;
  Write32(Controller^.Operational, UsbCommand, Read32(Controller^.Operational, UsbCommand) and not CommandRun);
  HaltMilliseconds := 2 * XhciMaximumHaltMicroseconds div 1000;
  if (Controller^.SuspendQuirks and XhciQuirkSlowSuspend) <> 0 then
    HaltMilliseconds := HaltMilliseconds * 10;
  if not WaitForBits(Controller^.Operational, UsbStatus, StatusHalted, StatusHalted, HaltMilliseconds) then
  begin
    ReportControllerPower(Controller, 'did not halt for its runtime suspend; it stays up');
    Write32(Controller^.Operational, UsbCommand, Read32(Controller^.Operational, UsbCommand) or CommandRun);
    Controller^.IsRuntimeSuspended := False;
    Exit(RuntimePowerBusy);
  end;
  { xhci_clear_command_ring: emptied, its pointer given again. }
  ResetProducerRing(Controller^.CommandRing);
  Controller^.PendingCommandTrb := 0;
  Write64(Controller^.Operational, CommandRingControl, Controller^.CommandRing.BusAddress or 1);
  SaveControllerRegisters(Controller);
  Write32(Controller^.Operational, UsbCommand, Read32(Controller^.Operational, UsbCommand) or CommandSaveState);
  Controller^.BrokenSuspend := False;
  if not WaitForBits(Controller^.Operational, UsbStatus, StatusSaving, 0, SaveStateMilliseconds) then
  begin
    Status := Read32(Controller^.Operational, UsbStatus);
    if ((Controller^.SuspendQuirks and XhciQuirkSnpsBrokenSuspend) = 0) or
       ((Status and (StatusSaveRestoreError or StatusHostControllerError)) <> 0) then
    begin
      { Linux fails the suspend with the controller halted; here it is
        set up again (the reset path of its resume) and stays up. }
      ReportControllerPower(Controller, 'did not save its state; it stays up');
      Controller^.IsRuntimeSuspended := False;
      if ResetXhciAfterRuntimeSuspend(Controller) <> RuntimePowerDone then
        Exit(RuntimePowerFailed);
      Exit(RuntimePowerBusy);
    end;
    Controller^.BrokenSuspend := True;
  end;
  Result := RuntimePowerDone;
end;

{ Resumed devices that were suspended at runtime when the controller
  lost its state and was set up again: their records follow. }
procedure ResumeDevicesSetUpAgain(Controller: PXhciController; const Known: array of PUsbDevice; Count: Integer);
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if (Known[Index] <> nil) and not Known[Index]^.IsGone and (Known[Index]^.Node <> nil) then
      RequestDevicePowerResume(Known[Index]^.Node);
end;

{ The reset half of xhci_resume (the state lost, a restore error, a
  broken save, or XHCI_RESET_ON_RESUME): the controller set up afresh
  and every device on it set up again in place, as after waking (Linux
  marks them for a reset resume, done as each is resumed). }
function ResetXhciAfterRuntimeSuspend(Controller: PXhciController): TRuntimePowerAnswer;
var
  Waited: LongWord;
  Slot: LongWord;
  Known: array[0..MaximumEnabledSlots - 1] of PUsbDevice;
  Count: Integer;
begin
  Waited := 0;
  while not TryAcquireMutex(Controller^.PortLock) do
  begin
    if Waited >= PortLockMilliseconds then
    begin
      ReportControllerPower(Controller, 'its state was lost and its port lock stays taken: not resumed');
      Exit(RuntimePowerFailed);
    end;
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  Count := 0;
  for Slot := 1 to MaximumEnabledSlots do
    if Controller^.Devices[Slot] <> nil then
    begin
      Known[Count] := Controller^.Devices[Slot];
      Inc(Count);
      Controller^.Devices[Slot]^.PipesPaused := False;
      if Controller^.Devices[Slot]^.PortSuspended then
      begin
        Controller^.Devices[Slot]^.PortSuspended := False;
        Controller^.Devices[Slot]^.DoRemoteWakeup := False;
        Controller^.Devices[Slot]^.ResetResumed := True;
      end;
    end;
  TakeOverFromFirmware(Controller);
  if not SetControllerUpAgain(Controller) then
  begin
    ReleaseMutex(Controller^.PortLock);
    ReportControllerPower(Controller, 'could not be set up again after its runtime suspend');
    Exit(RuntimePowerFailed);
  end;
  ReleaseMutex(Controller^.PortLock);
  ReportControllerPower(Controller, 'lost its state in its runtime suspend: set up again');
  Inc(LostStateResumes);
  ResumeDevicesSetUpAgain(Controller, Known, Count);
  SignalEvent(Controller^.PortsChanged);
  Result := RuntimePowerDone;
end;

{ hcd_pci_runtime_resume's xhci_pci_resume: xhci_resume with the state
  kept (Controller Not Ready waited out, the registers restored, the
  command ring given again, Controller Restore State, run), else the
  reset path. The port watcher looks at the ports if an event waits
  (a USB 3 device's wake given 120 ms more). }
function ResumeXhciAtRuntime(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Controller: PXhciController;
  Status: LongWord;
  PowerLost: Boolean;
begin
  Controller := ControllerOfNode(Node);
  if (Controller = nil) or not Controller^.IsRuntimeSuspended then
    Exit(RuntimePowerDone);
  PowerLost := Controller^.BrokenSuspend or ((Controller^.SuspendQuirks and XhciQuirkResetOnResume) <> 0);
  { Wait a bit if the root hubs need to settle from the transition into
    bus suspend. }
  if ClockTickCount < Controller^.NextStateChange then
    SleepMilliseconds(StateChangeSettleMilliseconds);
  Controller^.IsRuntimeSuspended := False;
  if not PowerLost then
  begin
    if not WaitForBits(Controller^.Operational, UsbStatus, StatusNotReady, 0, ControllerReadyMilliseconds) then
    begin
      ReportControllerPower(Controller, 'not ready after its runtime suspend');
      Exit(RuntimePowerFailed);
    end;
    RestoreControllerRegisters(Controller);
    Write64(Controller^.Operational, CommandRingControl, Controller^.CommandRing.BusAddress or 1);
    Write32(Controller^.Operational, UsbCommand, Read32(Controller^.Operational, UsbCommand) or CommandRestoreState);
    if not WaitForBits(Controller^.Operational, UsbStatus, StatusRestoring, 0, RestoreStateMilliseconds) then
    begin
      ReportControllerPower(Controller, 'did not restore its state after its runtime suspend');
      Exit(RuntimePowerFailed);
    end;
    Status := Read32(Controller^.Operational, UsbStatus);
    if (Status and (StatusSaveRestoreError or StatusHostControllerError)) <> 0 then
      PowerLost := True;
  end;
  if PowerLost then
    Exit(ResetXhciAfterRuntimeSuspend(Controller));
  Write32(Controller^.Operational, UsbCommand, Read32(Controller^.Operational, UsbCommand) or CommandRun);
  WaitForBits(Controller^.Operational, UsbStatus, StatusHalted, 0, RunAgainMilliseconds);
  if not PortEventPending(Controller) then
  begin
    if not Usb3PortSuspended(Controller) then
      Exit(RuntimePowerDone);
    SleepMilliseconds(WakeAgainMilliseconds);
    if not PortEventPending(Controller) then
      Exit(RuntimePowerDone);
  end;
  SignalEvent(Controller^.PortsChanged);
  Result := RuntimePowerDone;
end;

{ xhci_pci_common_probe's end: the controller takes part, held up for
  good if its function cannot leave D0, else allowed if Linux allows it
  by default (XHCI_DEFAULT_PM_RUNTIME_ALLOW). }
procedure SetUpXhciRuntimePower(Controller: PXhciController; Node: PDeviceNode);
begin
  if Controller^.Pci = nil then
    Exit;
  Controller^.SuspendQuirks := XhciSuspendQuirks(Controller^.Pci^.VendorId, Controller^.Pci^.DeviceId,
    Controller^.Pci^.Revision);
  DeviceSupportsRuntimePower(Node);
  Controller^.HeldInD0 := PciFunctionSuspendState(Node) = PciStateD0;
  if Controller^.HeldInD0 then
    HoldDevicePowerNoResume(Node)
  else if XhciRuntimePowerAllowedByDefault(Controller^.Pci^.VendorId, Controller^.Pci^.DeviceId,
       Controller^.InterfaceVersion) then
    AllowDevicePowerDown(Node);
end;

{ xhci_pci_remove's: the hold of a controller kept in D0 given back. }
procedure LetGoOfXhciRuntimePower(Controller: PXhciController);
begin
  if Controller^.HeldInD0 and (Controller^.Node <> nil) then
    ReleaseDevicePowerNoIdle(Controller^.Node);
  Controller^.HeldInD0 := False;
end;

{ --- Stop and start ----------------------------------------------------------- }

{ The controller's stop (docs/architecture/stop-and-start.md): as Linux's
  usb_remove_hcd, after its devices' drivers (their nodes are below its
  node, so they stopped first): the port watcher ends, every device is
  taken away as an unplug does, its nodes kept for the start (each
  device's slot disabled, its memory freed), then the controller is
  reset (halted first), its interrupt taken away and its deferred call
  cancelled. }
function StopController(Controller: PXhciController): Boolean;
var
  Slot: LongWord;
  PortNumber: LongWord;
begin
  if not EndPortWatcher(Controller) then
  begin
    ReportControllerFailure(Controller, 'Its port watcher did not end in time: not stopped');
    Exit(False);
  end;
  AcquireMutex(Controller^.PortLock);
  for Slot := 1 to MaximumEnabledSlots do
    if Controller^.Devices[Slot] <> nil then
      Controller^.Devices[Slot]^.KeepsNodes := True;
  for PortNumber := 1 to Controller^.MaximumPorts do
    TakePortDeviceAway(Controller, PortNumber, ': device taken away (its controller stops)');
  for Slot := 1 to MaximumEnabledSlots do
    if Controller^.Devices[Slot] <> nil then
      TakeDeviceAway(Controller, Controller^.Devices[Slot], ': device taken away (its controller stops)');
  Controller^.IsStopped := True;
  ReleaseMutex(Controller^.PortLock);
  if not ControllerRemoved(Controller) then
    ResetHostController(Controller);
  DisconnectControllerInterrupt(Controller);
  ReleaseUnreleasedDevices(Controller);
  Result := True;
end;

{ After the stop: its own memory and its registers' mapping. }
procedure RemoveController(Controller: PXhciController);
begin
  FreeControllerMemory(Controller);
  if Controller^.Capabilities <> nil then
    UnmapDeviceMemory(Controller^.Capabilities, Controller^.RegistersBytes);
  Controller^.Capabilities := nil;
  Controller^.Node := nil;
end;

function StopXhciNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PXhciController;
begin
  Controller := ControllerOfNode(Node);
  if Controller <> nil then
    LetGoOfXhciRuntimePower(Controller);
  Result := (Controller = nil) or Controller^.IsStopped or StopController(Controller);
end;

procedure RemoveXhciNode(Node: PDeviceNode);
var
  Controller: PXhciController;
begin
  Controller := ControllerOfNode(Node);
  if Controller <> nil then
    RemoveController(Controller);
end;

function StopPlatformXhci(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PXhciController;
begin
  Controller := FindControllerRecord(nil, Device);
  Result := (Controller = nil) or Controller^.IsStopped or StopController(Controller);
end;

procedure RemovePlatformXhci(Device: PPlatformDevice; Node: PDeviceNode);
var
  Controller: PXhciController;
begin
  Controller := FindControllerRecord(nil, Device);
  if Controller <> nil then
    RemoveController(Controller);
end;

{ --- Finding them -------------------------------------------------------------- }

function StartPciController(Pci: PPciDevice; Node: PDeviceNode; out Started: Boolean): Integer;
var
  Controller: PXhciController;
  Bar: TPciBar;
begin
  Result := 0;
  Started := False;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  Controller := ControllerRecordFor(Pci, nil, Node);
  if Controller = nil then
    Exit;
  GetPciFunctionDmaAttributes(Pci, Controller^.Dma);
  PciEnableDevice(Pci, True);
  Controller^.Capabilities := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  if Controller^.Capabilities = nil then
    Exit;
  Controller^.RegistersBytes := Bar.SizeInBytes;
  Started := StartController(Controller, Result);
  if not Started then
    RemoveController(Controller);
end;

var
  { The devices the platform controllers found, for the caller. }
  PlatformDevicesFound: Integer;
  { The last platform controller probed started. }
  PlatformStarted: Boolean;

var
  { The node of the device tree controller being started. }
  StartingNode: PDeviceNode;

function ProbePlatformController(Device: PPlatformDevice): Boolean;
var
  Controller: PXhciController;
  Length: QWord;
  Node: PDeviceNode;
  Found: Integer;
begin
  Result := False;
  PlatformStarted := False;
  Node := StartingNode;
  if Node = nil then
    Node := PDeviceNode(Device^.DeviceNode);
  Controller := ControllerRecordFor(nil, Device, Node);
  if Controller = nil then
    Exit;
  Controller^.Dma := Device^.Dma;
  Controller^.Capabilities := PByte(MapPlatformMemory(Device, 0, Length));
  Controller^.RegistersBytes := Length;
  if (Controller^.Capabilities = nil) or (Length < PortRegisterBase) then
  begin
    RemoveController(Controller);
    Exit;
  end;
  { A DesignWare USB3 block (the Pi 5's RP1 has two): its global
    registers set up for host mode first (again at each start). }
  if PlatformDeviceHasId(Device, 'snps,dwc3') and not PrepareDwc3Host(Device, Controller^.Capabilities) then
  begin
    RemoveController(Controller);
    Exit;
  end;
  PlatformStarted := StartController(Controller, Found);
  if not PlatformStarted then
    RemoveController(Controller);
  PlatformDevicesFound := PlatformDevicesFound + Found;
  Result := True;
end;

const
  { xHCI controllers with and without the USB debug capability. }
  PlatformControllerIds: array[0..2] of PChar = ('PNP0D10', 'PNP0D15', nil);
  Dwc3Ids: array[0..0] of PChar = ('snps,dwc3');
  PlatformControllerDriver: TPlatformDriver = (
    Name: 'xhci';
    Ids: @PlatformControllerIds[0];
    Probe: @ProbePlatformController);

var
  XhciMatches: array[0..1] of TDeviceMatch;
  XhciDescription: TDriverDescription;
  Dwc3Matches: array[0..1] of TDeviceMatch;
  Dwc3Description: TDriverDescription;

function StartDwc3Device(Node: PDeviceNode): TDeviceStartStatus;
begin
  StartingNode := Node;
  Result := StartWithPlatformProbe(Node, @ProbePlatformController,
    'its registers are missing, or it would not take host mode');
  StartingNode := nil;
  if (Result = DeviceStartOk) and not PlatformStarted then
  begin
    SetNodeReason(Node, 'the controller could not be reset or run');
    Result := DeviceStartFailed;
  end;
end;

procedure RegisterDwc3Driver;
begin
  FillCompatibleMatches(Dwc3Matches, Dwc3Ids);
  RegisterDeviceTreeDriver(Dwc3Description, 'dwc3', @Dwc3Matches[0], DeviceServiceIoSystem, @StartDwc3Device);
  { docs/architecture/stop-and-start.md }
  Dwc3Description.StopDevice := @StopXhciNode;
  Dwc3Description.RemoveDevice := @RemoveXhciNode;
end;

function StartXhciDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Started: Boolean;
begin
  StartPciController(PciOfNode(Node), Node, Started);
  if Started then
  begin
    if ControllerOfNode(Node) <> nil then
      SetUpXhciRuntimePower(ControllerOfNode(Node), Node);
    Exit(DeviceStartOk);
  end;
  SetNodeReason(Node, 'the controller could not be reset or run');
  Result := DeviceStartFailed;
end;

procedure RegisterXhciDriver;
begin
  XhciMatches[0] := PciClassMatch(MatchAny, (LongWord(PciClassSerialBus) shl 16) or (LongWord(PciSubclassUsb) shl 8) or
    PciInterfaceXhci, $FFFFFF, nil);
  XhciMatches[1] := EndOfMatches;
  RegisterPciDriver(XhciDescription, 'xhci', @XhciMatches[0], DeviceServiceIoSystem, @StartXhciDevice);
  XhciDescription.StopDevice := @StopXhciNode;
  XhciDescription.RemoveDevice := @RemoveXhciNode;
  { usb_hcd_pci_pm_ops' runtime routines (the PCI controllers only). }
  XhciDescription.RuntimeSuspend := @SuspendXhciAtRuntime;
  XhciDescription.RuntimeResume := @ResumeXhciAtRuntime;
  { The ACPI namespace's controllers (PNP0D10, PNP0D15). }
  RegisterAcpiPlatformDriver(PlatformControllerDriver, 'xhci-platform', DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(PlatformControllerDriver, @StopPlatformXhci, @RemovePlatformXhci, nil, nil);
end;

procedure StartXhciPlatformControllers;
begin
  StartPlatformXhciControllers;
end;

function StartPlatformXhciControllers: Integer;
begin
  BindPlatformDriver(PlatformControllerDriver);
  Result := PlatformDevicesFound;
end;

end.
