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
  USB 2.0 host controllers (EHCI), a host controller driver behind the
  USB core (Drivers.UsbCore), as Linux 7.3.7's drivers/usb/host/
  ehci-hcd.c, ehci-q.c, ehci-sched.c, ehci-hub.c, ehci-pci.c and
  pci-quirks.c's quirk_usb_disable_ehci (its AMD chipset quirks in
  Drivers.UsbAmdChipset). The rules that need no
  hardware are Drivers.EhciRules'.

  Starting a controller (PCI class 0Ch, subclass 03h, interface 20h):
  ehci-pci.c's vendor quirks (an AMD8111 is refused, AMD's and ATI's
  SB700/SB800 get the dummy queue head in empty frame list entries,
  NVIDIA's MCP04/CK804/CK8/CK8S keep their DMA below 2 GB, VIA's VT6212
  its 10 us sleep time), the firmware's ownership taken over (the
  legacy support capability's OS semaphore, up to a second for the
  firmware to let go, its SMIs off: ehci_bios_handoff), the controller
  halted and its interrupts off, then ehci_setup: its schedules made
  (a 512-frame periodic list where the size can be chosen, 1024
  otherwise; the async ring's head queue head with its halted dummy
  qTD, which short reads stop at), halted again and reset (CMD_RESET,
  250 ms), and ehci_run: the list addresses written, the segment 0 on a
  64-bit controller (every structure and buffer below 4 GB, as Linux
  keeps it), run, CONFIGFLAG set (every port routed here), 5 ms, then
  the halt bit must clear within 100 ms; interrupts on (the controller's
  MSI if it has one, else its line, else polled). Ports with power
  switches get power.

  Root ports (ehci-hub.c): a port whose connection changed is debounced
  as hub.c does (stable for 100 ms, looked at every 25 ms, at most 2 s),
  then reset: a low speed device (line status K) goes to the companion
  controller before the reset, a full speed one after it (the port did
  not enable: check_reset_complete), as PORT_OWNER says; a high speed
  device stays (the reset held 50 ms, ended and waited for, then
  hub.c's 10 + 40 ms of reset recovery). This driver drives no OHCI or
  UHCI companion (the class survey's decision: a low or full speed
  device works through a high speed hub's transaction translator, or
  a rate matching hub, as on Intel's PCHs); one handed over is said so.

  Devices are set up as hub.c's hub_port_init does, in the attempts
  Drivers.XhciContexts' hub.c rules give: the first 64 bytes of the
  device descriptor at address 0, the port reset again, SET_ADDRESS
  (or the address first and 8 bytes after), the control endpoint's
  queue head made again with the address and packet size (usb_ep0_
  reinit), the device descriptor, the first configuration, then the
  class drivers. A device's address is its SlotId. Devices behind hubs
  come through UsbEnumerateHubDevice; a low or full speed one behind a
  high speed hub is reached through its transaction translator (the
  queue head's hub address and port; split transactions for its
  interrupt endpoints, scheduled within the TT's budget).

  Transfers (ehci-q.c): a queue head an endpoint, in the async ring for
  control and bulk endpoints, in the periodic tree for interrupt ones
  (qh_link_periodic: sorted by period so that branches share their
  tail). A transfer's qTDs are made as qh_urb_transaction makes them and
  put on the queue head by qh_append_tds' dummy swap: the first goes in
  the dummy the queue head stopped at, a fresh dummy ends the list, and
  the first is activated last, so the controller never sees a half
  made list. A device does one transfer at a time (as with xHCI); its
  data goes through bounce pages of its own. A transfer that ended
  early (a halt, a short read that stopped at the async head's dummy,
  a timeout) has its queue head taken off the schedule (the async
  advance doorbell, or one frame for the periodic tree) and its overlay
  pointed at the dummy again (qh_refresh), then put back. Repeating
  interrupt IN reads go to the class driver's handler at dispatch
  level from the deferred call that scans the schedules.

  Isochronous streams (ehci-sched.c; the schedule's rules in
  Drivers.EhciIsochronous): iTDs at high speed, siTDs through a TT, the
  stream's slot and bandwidth chosen when it is opened (refused if
  there is no room), its packets pulled from the class driver as the
  scan finishes the last ones; per-stream start and stop. A split
  control or bulk transaction that failed has its TT's buffer cleared
  (Clear-TT-Buffer) before the queue head goes back.

  Power (ehci-hub.c, ehci-hcd.c): root ports suspended and resumed for
  USB selective suspend, a remote wakeup (PORT_RESUME) asking its
  device's resume; the controller's runtime suspend and resume
  (ehci_bus_suspend with ehci_suspend, ehci_resume with
  ehci_bus_resume; a controller that cannot wake at runtime is kept up,
  as Linux keeps it) and the same around system sleep; after a power
  loss the controller is set up again on its schedules and its devices
  again in place.
}
unit Drivers.Ehci;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of EHCI controllers on PCI (class 0c:03:20). }
procedure RegisterEhciDriver;
{ How many EHCI controllers run. }
function EhciControllerCount: Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Cpu,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.DeferredCalls,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Memory.Layout,
  Io.Dma,
  Io.Pci,
  Io.PciBus,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Io.DeviceNodes,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.NodeDma,
  Io.RuntimePower,
  Io.RuntimePowerEngine,
  Io.PciPower,
  Io.PowerManagement,
  Processes.Thread,
  Drivers.UsbPowerRules,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbTopology,
  Drivers.UsbIsochronous,
  Drivers.UsbInterfaces,
  Drivers.UsbBus,
  Drivers.UsbHubs,
  Drivers.XhciContexts,
  Drivers.EhciRules,
  Drivers.EhciIsochronous,
  Drivers.UsbAmdChipset,
  Debug.Output;

const
  PciClassSerialBus = $0C;
  PciSubclassUsb = $03;
  PciInterfaceEhci = $20;

  MaximumControllers = 8;
  MaximumPorts = 15;
  MaximumAddresses = 127;
  { Endpoint records a device: 0 is the control endpoint, then 2n - 1
    for OUT n and 2n for IN n. }
  MaximumEndpoints = 31;
  { A device's bounce pages (UsbMaximumTransfer bytes). }
  BouncePages = UsbMaximumTransfer div 4096;
  { An endpoint's page: its queue head, then its qTDs. }
  QueueHeadBytes = 128;
  QtdBytes = 64;
  QtdSlots = (4096 - QueueHeadBytes) div QtdBytes;
  { The qTDs a transfer may use: a setup, five 20 KiB pieces of 64 KiB
    at most (four, aligned), a status. }
  MaximumChain = 8;
  { Transaction translators a controller keeps budgets for. }
  MaximumTranslators = 32;

  TransferTimeoutMilliseconds = 5000;
  { A wait looks at its transfer this often too (lost interrupts, a
    polled controller: ehci's io watchdog). }
  TransferLookMilliseconds = 10;
  { ehci-timer.c's IAA watchdog. }
  AsyncAdvanceMilliseconds = 10;
  PortWatchIntervalMilliseconds = 1000;
  WatcherEndMilliseconds = 8000;
  PortWatcherPriority = DefaultThreadPriority + 4;
  { hub.c's debounce (HUB_DEBOUNCE_STEP, _STABLE, _TIMEOUT). }
  DebounceStepMilliseconds = 25;
  DebounceStableMilliseconds = 100;
  DebounceTimeoutMilliseconds = 2000;
  { ehci-hub.c: a root port's reset lasts 50 ms; hub.c looks after
    HUB_ROOT_RESET_TIME (60 ms), ehci waits up to 1 ms for the reset bit
    to clear, then hub.c's reset recovery (TRSTRCY 10 ms plus 40). }
  RootResetMilliseconds = 60;
  ResetClearMilliseconds = 2;
  ResetRecoveryMilliseconds = 10 + 40;
  SetUpRetryMilliseconds = 100;
  SetAddressRecoveryMilliseconds = 10;
  { ehci_reset's 250 ms, ehci_halt's 16 microframes (2 ms, rounded up),
    ehci_run's 100 ms, the BIOS handoff's second. }
  ResetMilliseconds = 250;
  HaltMilliseconds = 2;
  RunMilliseconds = 100;
  HandoffMilliseconds = 1000;
  { ehci_hub's power-on-to-power-good (bPwrOn2PwrGood 10, in 2 ms
    units), and time for a device to connect after. }
  PortPowerMilliseconds = 20;
  PortSettleMilliseconds = 100;

  { What a transfer of a device that went ends with. }
  ControllerGoneValue = $FFFFFFFF;

type
  PEhciController = ^TEhciController;
  PEhciDevice = ^TEhciDevice;
  PEhciEndpoint = ^TEhciEndpoint;

  { How a transfer ended. }
  TEhciOutcome = (EhciPending, EhciDone, EhciHalted, EhciShortStopped, EhciGivenUp);

  { An endpoint's queue head and qTDs (ehci_qh): the page they live in,
    the dummy qTD the queue head stops at, the transfer on it. }
  TEhciEndpoint = record
    Device: PEhciDevice;
    Address: Byte;
    Kind: LongWord;
    IsInput: Boolean;
    RawMaximumPacket: Word;
    Interval: Byte;
    PageDma: TDmaBuffer;
    QueueHead: PLongWord;
    QueueHeadBus: LongWord;
    SlotUsed: array[0..QtdSlots - 1] of Boolean;
    Dummy: Integer;
    { In the async ring or the periodic tree, and its neighbours there
      (qh_next). }
    Linked: Boolean;
    NextAsync: PEhciEndpoint;
    NextPeriodic: PEhciEndpoint;
    Shape: TEhciPeriodicShape;
    Translator: Integer;
    { The transfer on it: its qTDs in order, the bytes each was given,
      whether each stops at the async head's dummy on a short read, how
      it ended and the bytes it moved. }
    Busy: Boolean;
    Chain: array[0..MaximumChain - 1] of Integer;
    ChainLength: array[0..MaximumChain - 1] of LongWord;
    ChainStops: array[0..MaximumChain - 1] of Boolean;
    ChainIsData: array[0..MaximumChain - 1] of Boolean;
    ChainCount: Integer;
    Outcome: TEhciOutcome;
    Moved: LongWord;
    HaltToken: LongWord;
    { A repeating read (UsbStartInterruptIn, UsbStartBulkIn): its page,
      its handler, the hold, a halt the port watcher recovers. }
    IsPipe: Boolean;
    PipeDma: TDmaBuffer;
    PipeLength: LongWord;
    Handler: TUsbReportHandler;
    HandlerContext: Pointer;
    HoldAsked: Boolean;
    Held: Boolean;
    NeedsRecovery: Boolean;
    Failures: LongWord;
  end;

  { An isochronous stream on one of a device's endpoints: its
    descriptors' memory, its TT's budget record (-1: high speed). }
  PEhciIsoRecord = ^TEhciIsoRecord;
  TEhciIsoRecord = record
    Address: Byte;
    Translator: Integer;
    Dma: TDmaBuffer;
    Stream: TEhciIsoStream;
  end;

  { A device as this driver keeps it. }
  TEhciDevice = object(TUsbDevice)
    Endpoints: array[0..MaximumEndpoints] of PEhciEndpoint;
    Isochronous: array[0..MaximumIsochronousStreams - 1] of PEhciIsoRecord;
    { Remote wakeup set for suspend to idle (cleared on waking). }
    SleepWakeArmed: Boolean;
    { The setup packet's page and the bounce pages. }
    SetupDma: TDmaBuffer;
    BounceDma: array[0..BouncePages - 1] of TDmaBuffer;
    BounceBus: array[0..BouncePages - 1] of QWord;
    TransferLock: TMutex;
    TransferDone: TEvent;
  end;

  { A transaction translator's budget (ehci_tt): its hub and port (0
    for a single TT), its frames' bus time and its endpoints. }
  TEhciTranslator = record
    InUse: Boolean;
    HubAddress: LongWord;
    Port: LongWord;
    Bandwidth: TEhciTranslatorBandwidth;
  end;

  TEhciController = record
    Host: TUsbHostController;
    Capabilities: PByte;
    Operational: PByte;
    RegistersBytes: QWord;
    StructuralParameters: LongWord;
    CapabilityParameters: LongWord;
    InterfaceVersion: Word;
    SerialBusRelease: Byte;
    PortCount: LongWord;
    { USBCMD as last written (ehci->command). }
    Command: LongWord;
    { Quirks (ehci-pci.c). }
    UsesDummyQueueHead: Boolean;
    { Aspeed's: STS_HALT follows the schedules' status too; running is
      read from CMD_RUN. }
    IsAspeed: Boolean;
    { The periodic frame list and its shadow (pshadow: the first queue
      head of each frame's branch). }
    FrameListDma: TDmaBuffer;
    FrameList: PLongWord;
    FrameListSize: LongWord;
    Shadow: ^PEhciEndpoint;
    { The iTDs and siTDs at the front of each frame. }
    Iso: TEhciIsoSchedule;
    IsoShadow: PPEhciIsoDescriptor;
    { ehci-pci.c's: MosChip's frame index read twice where its
      microframe is 0 (frame_index_bug); the AMD PLL held while
      isochronous transfers run (amd_pll_fix); the async list pointer
      given again after each IAA (has_synopsys_hc_bug); Zhaoxin's wakeup
      cleared on resume (zx_wakeup_clear_needed); no selective suspend
      (NVIDIA's early NForce2). }
    FrameIndexBug: Boolean;
    AmdPllFix: Boolean;
    HasSynopsysBug: Boolean;
    ZhaoxinWakeupClear: Boolean;
    NoSelectiveSuspend: Boolean;
    { The async ring's head (with its halted dummy, which short reads
      stop at), and the AMD dummy queue head. }
    AsyncHead: TEhciEndpoint;
    StopQtdBus: LongWord;
    DummyQueueHead: TEhciEndpoint;
    { The schedules' lock (ehci->lock), the deferred call that scans
      them, what the interrupt saw. }
    Lock: TSpinLock;
    ScanCall: TDeferredCall;
    PendingStatus: PtrUInt;
    UnlinkLock: TMutex;
    AsyncAdvanced: TEvent;
    Bandwidth: TEhciBandwidth;
    RandomFrame: LongWord;
    Translators: array[0..MaximumTranslators - 1] of TEhciTranslator;
    Devices: array[1..MaximumAddresses] of PEhciDevice;
    PortDevices: array[1..MaximumPorts] of PEhciDevice;
    PortFailed: array[1..MaximumPorts] of Boolean;
    PortCompanion: array[1..MaximumPorts] of Boolean;
    { The device being set up (at address 0 until SET_ADDRESS; one at a
      time, under the port lock). }
    SettingUp: PEhciDevice;
    PipesNeedRecovery: Boolean;
    { The port watcher thread. }
    PortsChanged: TEvent;
    WatcherEnded: TEvent;
    HasWatcher: Boolean;
    WatcherStopping: Boolean;
    UsesInterrupts: Boolean;
    InterruptIsLine: Boolean;
    InterruptConnected: Boolean;
    IsDead: Boolean;
    IsDeathHandled: Boolean;
    IsStopped: Boolean;
    { Its root hub suspended (ehci_bus_suspend: halted, the ports
      suspended) and the controller's interrupts off (ehci_suspend). }
    IsSuspended: Boolean;
    { Asleep (system sleep): the port watcher leaves the ports alone;
      SleepSuspended if its root hub was suspended for it. }
    IsAsleep: Boolean;
    SleepSuspended: Boolean;
    { The ports the bus suspend suspended (bus_suspended), when the next
      state change may come (next_statechange). }
    BusSuspended: LongWord;
    NextStateChange: QWord;
    PowerHandlerRegistered: Boolean;
    { Its runtime power held for good: its function cannot wake at
      runtime (usb_hcd_pci_probe's pci_dev_run_wake). }
    HeldUp: Boolean;
  end;

var
  Controllers: array[0..MaximumControllers - 1] of PEhciController;
  ControllerCount: Integer;

{ --- Registers ------------------------------------------------------------------ }

function Read32(Base: PByte; Offset: LongWord): LongWord; inline;
begin
  Result := PLongWord(Base + Offset)^;
end;

procedure Write32(Base: PByte; Offset: LongWord; Value: LongWord); inline;
begin
  PLongWord(Base + Offset)^ := Value;
end;

function ReadStatus(Controller: PEhciController): LongWord;
begin
  Result := Read32(Controller^.Operational, EhciStatus);
end;

{ ehci_read_frame_index: FRINDEX, read again where its microframe is 0
  on a MosChip MCS9990 (it updates the microframe counter a little
  before the frame counter). }
function ReadFrameIndex(Controller: PEhciController): LongWord;
begin
  Result := Read32(Controller^.Operational, EhciFrameIndex);
  if Controller^.FrameIndexBug and ((Result and 7) = 0) then
    Result := Read32(Controller^.Operational, EhciFrameIndex);
end;

function PortRegister(PortNumber: LongWord): LongWord;
begin
  Result := EhciPortStatusBase + (PortNumber - 1) * 4;
end;

{ ehci_handshake: waits until (register and Mask) = Expected. }
function Handshake(Controller: PEhciController; Offset: LongWord; Mask, Expected: LongWord;
  Milliseconds: QWord): Boolean;
var
  Deadline: QWord;
  Value: LongWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(Milliseconds + 1);
  repeat
    Value := Read32(Controller^.Operational, Offset);
    if Value = ControllerGoneValue then
    begin
      Controller^.IsDead := True;
      Exit(False);
    end;
    if (Value and Mask) = Expected then
      Exit(True);
    CpuRelax;
  until ClockTickCount > Deadline;
  Result := False;
end;

procedure WriteControllerName(Controller: PEhciController);
begin
  DebugWriteDecimal(Controller^.Host.Number);
  if Controller^.Host.Pci <> nil then
  begin
    DebugWrite(' (');
    DebugWriteHex(Controller^.Host.Pci^.VendorId, 4);
    DebugWrite(':');
    DebugWriteHex(Controller^.Host.Pci^.DeviceId, 4);
    DebugWrite(')');
  end;
end;

procedure ReportController(Controller: PEhciController; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('ehci');
  DebugWrite('Controller ');
  WriteControllerName(Controller);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure ReportPort(Controller: PEhciController; PortNumber: LongWord; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbRootPortLocation(@Controller^.Host, PortNumber);
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ --- Queue heads and qTDs ------------------------------------------------------- }

function QtdAddress(Endpoint: PEhciEndpoint; Slot: Integer): PLongWord;
begin
  Result := PLongWord(PByte(Endpoint^.QueueHead) + QueueHeadBytes + Slot * QtdBytes);
end;

function QtdBus(Endpoint: PEhciEndpoint; Slot: Integer): LongWord;
begin
  Result := Endpoint^.QueueHeadBus + QueueHeadBytes + LongWord(Slot) * QtdBytes;
end;

{ ehci_qtd_init: an inactive qTD at the end of nothing. }
procedure InitializeQtd(Qtd: PLongWord);
begin
  ZeroMemory(Qtd, QtdBytes);
  Qtd[0] := EhciListEnd;
  Qtd[1] := EhciListEnd;
  Qtd[2] := QtdHalted;
end;

function TakeSlot(Endpoint: PEhciEndpoint): Integer;
var
  Slot: Integer;
begin
  for Slot := 0 to QtdSlots - 1 do
    if not Endpoint^.SlotUsed[Slot] then
    begin
      Endpoint^.SlotUsed[Slot] := True;
      Exit(Slot);
    end;
  Result := -1;
end;

{ The endpoint's page: its queue head (Info1, Info2) pointing at a
  fresh dummy (qh_make, then qh_refresh's qh_update). }
function AllocateEndpointPage(Controller: PEhciController; Endpoint: PEhciEndpoint; Info1, Info2: LongWord): Boolean;
begin
  Result := AllocateDmaBuffer(Controller^.Host.Dma, 4096, DmaShared, Endpoint^.PageDma);
  if not Result then
    Exit;
  Endpoint^.QueueHead := PLongWord(Endpoint^.PageDma.Address);
  Endpoint^.QueueHeadBus := LongWord(Endpoint^.PageDma.DeviceAddress);
  ZeroMemory(Endpoint^.QueueHead, 4096);
  FillMemory(@Endpoint^.SlotUsed[0], SizeOf(Endpoint^.SlotUsed), 0);
  Endpoint^.Dummy := TakeSlot(Endpoint);
  InitializeQtd(QtdAddress(Endpoint, Endpoint^.Dummy));
  Endpoint^.QueueHead[0] := EhciListEnd;
  Endpoint^.QueueHead[1] := Info1;
  Endpoint^.QueueHead[2] := Info2;
  Endpoint^.QueueHead[4] := QtdBus(Endpoint, Endpoint^.Dummy);
  Endpoint^.QueueHead[5] := EhciListEnd;
  Endpoint^.QueueHead[6] := 0;
end;

{ qh_update on a queue head off the schedule (or whose overlay is
  inactive and off it): its overlay at the dummy, the toggle and ping
  state kept (ResetToggle: the toggle cleared, usb_clear_halt's). }
procedure PointOverlayAtDummy(Endpoint: PEhciEndpoint; ResetToggle: Boolean);
var
  Keep: LongWord;
begin
  Endpoint^.QueueHead[4] := QtdBus(Endpoint, Endpoint^.Dummy);
  Endpoint^.QueueHead[5] := EhciListEnd;
  Keep := QtdToggle or QtdPing;
  if ResetToggle then
    Keep := QtdPing;
  Endpoint^.QueueHead[6] := Endpoint^.QueueHead[6] and Keep;
end;

{ --- The async ring -------------------------------------------------------------- }

{ qh_link_async: after the head. Caller holds the lock. }
procedure LinkAsyncLocked(Controller: PEhciController; Endpoint: PEhciEndpoint);
begin
  if Endpoint^.Linked then
    Exit;
  Endpoint^.NextAsync := Controller^.AsyncHead.NextAsync;
  Endpoint^.QueueHead[0] := Controller^.AsyncHead.QueueHead[0];
  FullMemoryBarrier;
  Controller^.AsyncHead.NextAsync := Endpoint;
  Controller^.AsyncHead.QueueHead[0] := Endpoint^.QueueHeadBus or EhciTypeQh;
  Endpoint^.Linked := True;
end;

procedure LinkAsync(Controller: PEhciController; Endpoint: PEhciEndpoint);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  LinkAsyncLocked(Controller, Endpoint);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

{ The async advance doorbell (end_unlink_async's IAA cycle): once it
  rang, the controller holds no pointer to a queue head taken off the
  ring before. Caller holds the unlink lock. }
procedure RingAsyncAdvance(Controller: PEhciController);
var
  Deadline: QWord;
  Status: LongWord;
  Advanced: Boolean;
begin
  if Controller^.IsDead or Controller^.IsStopped then
    Exit;
  ResetEvent(Controller^.AsyncAdvanced);
  Controller^.Command := Controller^.Command or CmdAsyncAdvanceDoorbell;
  Write32(Controller^.Operational, EhciCommand, Controller^.Command);
  Controller^.Command := Controller^.Command and not CmdAsyncAdvanceDoorbell;
  Read32(Controller^.Operational, EhciCommand);
  Deadline := ClockTickCount + MillisecondsToTicks(AsyncAdvanceMilliseconds);
  Advanced := False;
  repeat
    if WaitForEventWithOptions(Controller^.AsyncAdvanced, 1, False) = WaitSignaled then
      Advanced := True
    else
    begin
      { Polled, or the interrupt lost (ehci's lost IAA). }
      Status := ReadStatus(Controller);
      if Status = ControllerGoneValue then
      begin
        Controller^.IsDead := True;
        Exit;
      end;
      if (Status and StsAsyncAdvance) <> 0 then
      begin
        Write32(Controller^.Operational, EhciStatus, StsAsyncAdvance);
        Advanced := True;
      end;
    end;
  until Advanced or (ClockTickCount > Deadline);
  { end_iaa_cycle: a Synopsys controller (Kunpeng920) loses its place
    in the async list; it is given the head again. }
  if Controller^.HasSynopsysBug then
    Write32(Controller^.Operational, EhciAsyncNext, Controller^.AsyncHead.QueueHeadBus);
end;

{ start_unlink_async + end_unlink_async: off the ring and the doorbell
  rung. Passive level. }
procedure UnlinkAsync(Controller: PEhciController; Endpoint: PEhciEndpoint);
var
  PreviousLevel: TPriorityLevel;
  Previous: PEhciEndpoint;
begin
  AcquireMutex(Controller^.UnlinkLock);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if Endpoint^.Linked then
  begin
    Previous := @Controller^.AsyncHead;
    while (Previous^.NextAsync <> nil) and (Previous^.NextAsync <> Endpoint) do
      Previous := Previous^.NextAsync;
    if Previous^.NextAsync = Endpoint then
    begin
      Previous^.QueueHead[0] := Endpoint^.QueueHead[0];
      Previous^.NextAsync := Endpoint^.NextAsync;
    end;
    Endpoint^.NextAsync := nil;
    Endpoint^.Linked := False;
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  RingAsyncAdvance(Controller);
  ReleaseMutex(Controller^.UnlinkLock);
end;

{ --- The periodic tree ------------------------------------------------------------ }

function EmptyFrameEntry(Controller: PEhciController): LongWord;
begin
  if Controller^.UsesDummyQueueHead then
    Result := Controller^.DummyQueueHead.QueueHeadBus or EhciTypeQh
  else
    Result := EhciListEnd;
end;

{ qh_link_periodic: in every frame of its phase and period, after the
  slower queue heads of the branch. Caller holds the lock. }
procedure LinkPeriodicLocked(Controller: PEhciController; Endpoint: PEhciEndpoint);
var
  Period: LongWord;
  Frame: LongWord;
  Previous: PEhciEndpoint;
  Here: PEhciEndpoint;
begin
  Period := Endpoint^.Shape.Period;
  if Period = 0 then
    Period := 1;
  Frame := Endpoint^.Shape.Phase;
  while Frame < Controller^.FrameListSize do
  begin
    Previous := nil;
    Here := Controller^.Shadow[Frame];
    while (Here <> nil) and (Here <> Endpoint) do
    begin
      if Endpoint^.Shape.Period > Here^.Shape.Period then
        Break;
      Previous := Here;
      Here := Here^.NextPeriodic;
    end;
    if Here <> Endpoint then
    begin
      Endpoint^.NextPeriodic := Here;
      if Here <> nil then
        Endpoint^.QueueHead[0] := Here^.QueueHeadBus or EhciTypeQh
      else
        Endpoint^.QueueHead[0] := EmptyFrameEntry(Controller);
      FullMemoryBarrier;
      if Previous = nil then
      begin
        Controller^.Shadow[Frame] := Endpoint;
        EhciSetFrameTree(Controller^.Iso, Frame, Endpoint^.QueueHeadBus or EhciTypeQh);
      end
      else
      begin
        Previous^.NextPeriodic := Endpoint;
        Previous^.QueueHead[0] := Endpoint^.QueueHeadBus or EhciTypeQh;
      end;
    end;
    Frame := Frame + Period;
  end;
  Endpoint^.Linked := True;
end;

{ qh_unlink_periodic (periodic_unlink in each of its frames), then a
  wait past the frame the controller may be in (end_unlink_intr waits
  for the next frame; two, to be sure). Passive level. }
procedure UnlinkPeriodic(Controller: PEhciController; Endpoint: PEhciEndpoint);
var
  PreviousLevel: TPriorityLevel;
  Period: LongWord;
  Frame: LongWord;
  Previous: PEhciEndpoint;
  Here: PEhciEndpoint;
begin
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if Endpoint^.Linked then
  begin
    Period := Endpoint^.Shape.Period;
    if Period = 0 then
      Period := 1;
    Frame := Endpoint^.Shape.Phase;
    while Frame < Controller^.FrameListSize do
    begin
      Previous := nil;
      Here := Controller^.Shadow[Frame];
      while (Here <> nil) and (Here <> Endpoint) do
      begin
        Previous := Here;
        Here := Here^.NextPeriodic;
      end;
      if Here = Endpoint then
      begin
        if Previous = nil then
        begin
          Controller^.Shadow[Frame] := Endpoint^.NextPeriodic;
          if Endpoint^.NextPeriodic <> nil then
            EhciSetFrameTree(Controller^.Iso, Frame, Endpoint^.NextPeriodic^.QueueHeadBus or EhciTypeQh)
          else
            EhciSetFrameTree(Controller^.Iso, Frame, EmptyFrameEntry(Controller));
        end
        else
        begin
          Previous^.NextPeriodic := Endpoint^.NextPeriodic;
          Previous^.QueueHead[0] := Endpoint^.QueueHead[0];
        end;
      end;
      Frame := Frame + Period;
    end;
    Endpoint^.NextPeriodic := nil;
    Endpoint^.Linked := False;
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if not Controller^.IsDead and not Controller^.IsStopped then
    SleepMilliseconds(2);
end;

procedure Unlink(Controller: PEhciController; Endpoint: PEhciEndpoint);
begin
  if Endpoint^.Kind = EhciInterrupt then
    UnlinkPeriodic(Controller, Endpoint)
  else
    UnlinkAsync(Controller, Endpoint);
end;

procedure Relink(Controller: PEhciController; Endpoint: PEhciEndpoint);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if Endpoint^.Kind = EhciInterrupt then
    LinkPeriodicLocked(Controller, Endpoint)
  else
    LinkAsyncLocked(Controller, Endpoint);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

{ The transaction translator record for Device's TT (find_tt), -1 if
  it has none or there is no room. }
function TranslatorOf(Controller: PEhciController; Device: PEhciDevice): Integer;
var
  Index: Integer;
  Port: LongWord;
begin
  Result := -1;
  if Device^.Translator.HubSlot = 0 then
    Exit;
  Port := 0;
  if Device^.Translator.IsMultiple then
    Port := Device^.Translator.PortNumber;
  for Index := 0 to MaximumTranslators - 1 do
    if Controller^.Translators[Index].InUse and
       (Controller^.Translators[Index].HubAddress = Device^.Translator.HubSlot) and
       (Controller^.Translators[Index].Port = Port) then
      Exit(Index);
  for Index := 0 to MaximumTranslators - 1 do
    if not Controller^.Translators[Index].InUse then
    begin
      ZeroMemory(@Controller^.Translators[Index], SizeOf(TEhciTranslator));
      Controller^.Translators[Index].InUse := True;
      Controller^.Translators[Index].HubAddress := Device^.Translator.HubSlot;
      Controller^.Translators[Index].Port := Port;
      Exit(Index);
    end;
end;

{ compute_tt_budget over the interrupt endpoints scheduled on the TT. }
procedure ComputeTranslatorBudget(Controller: PEhciController; Translator: Integer; out Budget: TEhciBudget);
var
  Address: Integer;
  Index: Integer;
  Device: PEhciDevice;
begin
  FillMemory(@Budget[0], SizeOf(Budget), 0);
  for Address := 1 to MaximumAddresses do
  begin
    Device := Controller^.Devices[Address];
    if Device = nil then
      Continue;
    for Index := 0 to MaximumEndpoints do
      if (Device^.Endpoints[Index] <> nil) and (Device^.Endpoints[Index]^.Kind = EhciInterrupt) and
         (Device^.Endpoints[Index]^.Translator = Translator) and Device^.Endpoints[Index]^.Linked then
        AddToTranslatorBudget(Budget, Device^.Endpoints[Index]^.Shape);
    { The TT's isochronous streams (its ps_list holds both). }
    for Index := 0 to MaximumIsochronousStreams - 1 do
      if (Device^.Isochronous[Index] <> nil) and (Device^.Isochronous[Index]^.Translator = Translator) then
        AddToTranslatorBudget(Budget, Device^.Isochronous[Index]^.Stream.Shape.Periodic);
  end;
end;

{ --- Transfers --------------------------------------------------------------------- }

type
  { A piece of a transfer as qh_urb_transaction lays it out: its PID,
    its bytes (in Pages from Offset), whether it starts DATA1. }
  TEhciPiece = record
    Pid: LongWord;
    Pages: array[0..BouncePages - 1] of QWord;
    PageCount: Integer;
    Offset: LongWord;
    Length: LongWord;
  end;

{ The qTDs of a transfer on Endpoint (qh_urb_transaction), put on it by
  qh_append_tds' dummy swap. Setup: a control transfer's setup packet
  at SetupBus first; Data: the data stage (or the whole transfer); a
  control transfer ends with its status stage. False if the endpoint
  has no room (nothing changed then). Caller holds the lock. }
function QueueTransferLocked(Controller: PEhciController; Endpoint: PEhciEndpoint; SetupBus: QWord;
  const Data: TEhciPiece): Boolean;
var
  Fields: array[0..MaximumChain - 1] of TEhciQtdFields;
  Stops: array[0..MaximumChain - 1] of Boolean;
  IsData: array[0..MaximumChain - 1] of Boolean;
  Count: Integer;
  Token: LongWord;
  Remaining: LongWord;
  Offset: LongWord;
  Piece: LongWord;
  MaximumPacket: LongWord;
  SetupPage: array[0..0] of QWord;
  Slots: array[0..MaximumChain] of Integer;
  Index: Integer;
  Qtd: PLongWord;
  FirstToken: LongWord;
  IsControl: Boolean;
  Part: Integer;
begin
  Result := False;
  IsControl := Endpoint^.Kind = EhciControl;
  MaximumPacket := Endpoint^.RawMaximumPacket and $7FF;
  if MaximumPacket = 0 then
    MaximumPacket := 8;
  Count := 0;
  Token := EhciQtdToken(PidOut);
  if IsControl then
  begin
    SetupPage[0] := SetupBus and not QWord($FFF);
    EhciFillQtd(Fields[0], SetupPage, LongWord(SetupBus and $FFF), 8, Token or (LongWord(PidSetup) shl 8), 8);
    Stops[0] := False;
    IsData[0] := False;
    Count := 1;
    Token := Token xor QtdToggle;
    { A control transfer with no data stage has an IN status stage. }
    if Data.Length = 0 then
      Token := Token or (LongWord(PidIn) shl 8);
  end;
  if Data.Pid = PidIn then
    Token := Token or (LongWord(PidIn) shl 8);
  Remaining := Data.Length;
  Offset := Data.Offset;
  { The data stage: at least one qTD, a zero length one too (a control
    transfer without data: its IN status stage). }
  repeat
    if Count >= MaximumChain - 1 then
      Exit;
    Piece := EhciFillQtd(Fields[Count], Data.Pages, Offset, Remaining, Token, MaximumPacket);
    Stops[Count] := Data.Pid = PidIn;
    IsData[Count] := True;
    Inc(Count);
    Remaining := Remaining - Piece;
    Offset := Offset + Piece;
    { An odd number of packets flips the toggle (control: the qTD's). }
    if (MaximumPacket and (Piece + (MaximumPacket - 1))) = 0 then
      Token := Token xor QtdToggle;
  until Remaining = 0;
  { The last data qTD keeps the queue running on a short read. }
  if Count > 0 then
    Stops[Count - 1] := False;
  if IsControl and (Data.Length > 0) then
  begin
    { The status stage: the other direction, DATA1, no data. }
    Token := Token xor (LongWord(PidIn) shl 8);
    Token := Token or QtdToggle;
    EhciFillQtd(Fields[Count], Data.Pages, 0, 0, Token, 0);
    Stops[Count] := False;
    IsData[Count] := False;
    Inc(Count);
  end;
  Fields[Count - 1].Token := Fields[Count - 1].Token or QtdInterruptOnComplete;

  { Slots: the dummy, Count - 1 more, and the next dummy. }
  Slots[0] := Endpoint^.Dummy;
  for Index := 1 to Count do
  begin
    Slots[Index] := TakeSlot(Endpoint);
    if Slots[Index] < 0 then
    begin
      for Part := 1 to Index - 1 do
        Endpoint^.SlotUsed[Slots[Part]] := False;
      Exit;
    end;
  end;
  InitializeQtd(QtdAddress(Endpoint, Slots[Count]));
  for Index := Count - 1 downto 0 do
  begin
    Qtd := QtdAddress(Endpoint, Slots[Index]);
    Qtd[0] := QtdBus(Endpoint, Slots[Index + 1]);
    if Stops[Index] then
      Qtd[1] := Controller^.StopQtdBus
    else
      Qtd[1] := EhciListEnd;
    for Part := 0 to 4 do
    begin
      Qtd[3 + Part] := Fields[Index].Buffers[Part];
      Qtd[8 + Part] := Fields[Index].BuffersHigh[Part];
    end;
    if Index > 0 then
      Qtd[2] := Fields[Index].Token;
    Endpoint^.Chain[Index] := Slots[Index];
    Endpoint^.ChainLength[Index] := (Fields[Index].Token shr 16) and $7FFF;
    Endpoint^.ChainStops[Index] := Stops[Index];
    Endpoint^.ChainIsData[Index] := IsData[Index];
  end;
  Endpoint^.ChainCount := Count;
  Endpoint^.Dummy := Slots[Count];
  Endpoint^.Busy := True;
  Endpoint^.Outcome := EhciPending;
  Endpoint^.Moved := 0;
  Endpoint^.HaltToken := 0;
  { Let the controller have them: the old dummy's token last. }
  FirstToken := Fields[0].Token;
  FullMemoryBarrier;
  QtdAddress(Endpoint, Slots[0])[2] := FirstToken;
  Result := True;
end;

{ How the transfer on Endpoint stands (qh_completions): each qTD in
  order, until an active one (not done), a halted one, a short read
  that stopped at the async head's dummy, or the last. Caller holds the
  lock. }
procedure ScanEndpointLocked(Endpoint: PEhciEndpoint);
var
  Index: Integer;
  Token: LongWord;
  Remaining: LongWord;
begin
  if not Endpoint^.Busy or (Endpoint^.Outcome <> EhciPending) then
    Exit;
  Endpoint^.Moved := 0;
  for Index := 0 to Endpoint^.ChainCount - 1 do
  begin
    Token := QtdAddress(Endpoint, Endpoint^.Chain[Index])[2];
    if (Token and QtdActive) <> 0 then
      Exit;
    Remaining := (Token shr 16) and $7FFF;
    if Endpoint^.ChainIsData[Index] and (Remaining <= Endpoint^.ChainLength[Index]) then
      Endpoint^.Moved := Endpoint^.Moved + Endpoint^.ChainLength[Index] - Remaining;
    if (Token and QtdHalted) <> 0 then
    begin
      Endpoint^.HaltToken := Token;
      Endpoint^.Outcome := EhciHalted;
      Exit;
    end;
    if (Remaining > 0) and Endpoint^.ChainStops[Index] then
    begin
      Endpoint^.Outcome := EhciShortStopped;
      Exit;
    end;
  end;
  Endpoint^.Outcome := EhciDone;
end;

{ The transfer's qTDs back to the endpoint (all but the dummy). }
procedure FreeChain(Endpoint: PEhciEndpoint);
var
  Index: Integer;
begin
  for Index := 0 to Endpoint^.ChainCount - 1 do
    Endpoint^.SlotUsed[Endpoint^.Chain[Index]] := False;
  Endpoint^.ChainCount := 0;
  Endpoint^.Busy := False;
end;

{ Running: neither dead, stopped nor suspended. }
function ControllerIsLive(Controller: PEhciController): Boolean;
begin
  Result := not Controller^.IsDead and not Controller^.IsStopped and not Controller^.IsSuspended;
end;

function EhciControlTransfer(Device: PEhciDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean; forward;

{ ehci_clear_tt_buffer with hub.c's hub_clear_tt_buffer: a split
  control or bulk transaction that failed (not a stall: some hubs'
  TTs stop sending isochronous packets after a clear that follows one)
  or was given up may have left the TT's buffer busy, so the hub is
  told to clear it (CLEAR_TT_BUFFER; a control endpoint's both
  directions) before the queue head goes back on the ring
  (qh_link_async waits for clearing_tt). Passive level. }
procedure ClearTranslatorBuffer(Controller: PEhciController; Endpoint: PEhciEndpoint);
const
  RequestTypeClassOther = $23;
  RequestClearTranslatorBuffer = 8;
var
  Device: PEhciDevice;
  Hub: PEhciDevice;
  Info: Word;
  Translator: Word;
  IsControl: Boolean;
begin
  Device := Endpoint^.Device;
  if (Device^.Speed = UsbSpeedHigh) or (Device^.Translator.HubSlot = 0) or (Endpoint^.Kind = EhciInterrupt) or
     (Device^.Translator.HubSlot > MaximumAddresses) then
    Exit;
  Hub := Controller^.Devices[Device^.Translator.HubSlot];
  if (Hub = nil) or Hub^.IsGone then
    Exit;
  IsControl := Endpoint^.Kind = EhciControl;
  Info := EhciClearTranslatorInfo(Device^.SlotId, Endpoint^.Address and $0F, IsControl, Endpoint^.IsInput);
  if Device^.Translator.IsMultiple then
    Translator := Device^.Translator.PortNumber
  else
    Translator := 1;
  if IsControl then
    EhciControlTransfer(Hub, RequestTypeClassOther, RequestClearTranslatorBuffer, Info xor $8000, Translator, nil, 0);
  EhciControlTransfer(Hub, RequestTypeClassOther, RequestClearTranslatorBuffer, Info, Translator, nil, 0);
end;

{ A transfer that ended early or was given up: the queue head off the
  schedule, its qTDs made inactive, its overlay at the dummy again
  (qh_refresh), the TT's buffer cleared if ClearTranslator, back on the
  schedule. Passive level. }
procedure RecoverEndpoint(Controller: PEhciController; Endpoint: PEhciEndpoint; ResetToggle: Boolean;
  ClearTranslator: Boolean = False);
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Unlink(Controller, Endpoint);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  for Index := 0 to Endpoint^.ChainCount - 1 do
    QtdAddress(Endpoint, Endpoint^.Chain[Index])[2] := QtdHalted;
  PointOverlayAtDummy(Endpoint, ResetToggle);
  FreeChain(Endpoint);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if ClearTranslator and not PEhciDevice(Endpoint^.Device)^.IsGone and ControllerIsLive(Controller) then
    ClearTranslatorBuffer(Controller, Endpoint);
  if not PEhciDevice(Endpoint^.Device)^.IsGone then
    Relink(Controller, Endpoint);
end;

{ Queues a transfer and waits for it (a device's one transfer at a
  time: the caller holds its transfer lock). }
function RunTransfer(Controller: PEhciController; Device: PEhciDevice; Endpoint: PEhciEndpoint; SetupBus: QWord;
  const Data: TEhciPiece; TimeoutMilliseconds: LongWord; out Moved: LongWord): TEhciOutcome;
var
  PreviousLevel: TPriorityLevel;
  Deadline: QWord;
  Queued: Boolean;
begin
  Moved := 0;
  if Device^.IsGone or Controller^.IsDead or not Endpoint^.Linked then
    Exit(EhciGivenUp);
  ResetEvent(Device^.TransferDone);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Queued := not Endpoint^.Busy and QueueTransferLocked(Controller, Endpoint, SetupBus, Data);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if not Queued then
    Exit(EhciGivenUp);
  if TimeoutMilliseconds = 0 then
    TimeoutMilliseconds := TransferTimeoutMilliseconds;
  Deadline := ClockTickCount + MillisecondsToTicks(TimeoutMilliseconds);
  repeat
    WaitForEventWithOptions(Device^.TransferDone, TransferLookMilliseconds, False);
    PreviousLevel := AcquireSpinLock(Controller^.Lock);
    ScanEndpointLocked(Endpoint);
    Result := Endpoint^.Outcome;
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  until (Result <> EhciPending) or Device^.IsGone or Controller^.IsDead or (ClockTickCount > Deadline);
  Moved := Endpoint^.Moved;
  case Result of
    EhciDone:
      begin
        PreviousLevel := AcquireSpinLock(Controller^.Lock);
        FreeChain(Endpoint);
        ReleaseSpinLock(Controller^.Lock, PreviousLevel);
      end;
    EhciPending:
      begin
        Result := EhciGivenUp;
        RecoverEndpoint(Controller, Endpoint, False, True);
      end;
    EhciHalted:
      RecoverEndpoint(Controller, Endpoint, False, not EhciHaltIsStall(Endpoint^.HaltToken));
  else
    RecoverEndpoint(Controller, Endpoint, False);
  end;
end;

{ The endpoint record of endpoint Address (0: the control endpoint). }
function EndpointIndex(Address: Byte): Integer;
var
  Number: Integer;
begin
  Number := Address and $0F;
  if Number = 0 then
    Exit(0);
  if (Address and $80) <> 0 then
    Result := Number * 2
  else
    Result := Number * 2 - 1;
end;

function EndpointOf(Device: PEhciDevice; Address: Byte): PEhciEndpoint;
begin
  Result := Device^.Endpoints[EndpointIndex(Address)];
end;

{ The bounce pages as a piece of Length bytes. }
procedure BouncePiece(Device: PEhciDevice; Pid, Length: LongWord; out Piece: TEhciPiece);
var
  Index: Integer;
begin
  Piece.Pid := Pid;
  for Index := 0 to BouncePages - 1 do
    Piece.Pages[Index] := Device^.BounceBus[Index];
  Piece.PageCount := BouncePages;
  Piece.Offset := 0;
  Piece.Length := Length;
end;

procedure CopyToBounce(Device: PEhciDevice; Buffer: PByte; Length: LongWord);
var
  Page: Integer;
  Piece: LongWord;
begin
  Page := 0;
  while Length > 0 do
  begin
    Piece := Length;
    if Piece > 4096 then
      Piece := 4096;
    CopyMemory(Device^.BounceDma[Page].Address, Buffer, Piece);
    Buffer := Buffer + Piece;
    Length := Length - Piece;
    Inc(Page);
  end;
end;

procedure CopyFromBounce(Device: PEhciDevice; Buffer: PByte; Length: LongWord);
var
  Page: Integer;
  Piece: LongWord;
begin
  Page := 0;
  while Length > 0 do
  begin
    Piece := Length;
    if Piece > 4096 then
      Piece := 4096;
    CopyMemory(Buffer, Device^.BounceDma[Page].Address, Piece);
    Buffer := Buffer + Piece;
    Length := Length - Piece;
    Inc(Page);
  end;
end;

function StatusOfOutcome(Endpoint: PEhciEndpoint; Outcome: TEhciOutcome): TUsbTransferStatus;
begin
  case Outcome of
    EhciDone, EhciShortStopped:
      Result := UsbTransferDone;
    EhciHalted:
      { A halt with no other error is a stall (-EPIPE). }
      if (Endpoint^.HaltToken and (QtdDataBufferError or QtdBabble or QtdTransactionError)) = 0 then
        Result := UsbTransferStalled
      else
        Result := UsbTransferFailed;
  else
    Result := UsbTransferTimedOut;
  end;
end;

function EhciControlTransfer(Device: PEhciDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
var
  Controller: PEhciController;
  Setup: PByte;
  Piece: TEhciPiece;
  Moved: LongWord;
  Outcome: TEhciOutcome;
  IsInput: Boolean;
begin
  Result := False;
  Controller := PEhciController(Device^.Controller);
  if Device^.Endpoints[0] = nil then
    Exit;
  IsInput := (RequestType and $80) <> 0;
  AcquireMutex(Device^.TransferLock);
  Setup := Device^.SetupDma.Address;
  Setup[0] := RequestType;
  Setup[1] := Request;
  Setup[2] := Byte(Value);
  Setup[3] := Byte(Value shr 8);
  Setup[4] := Byte(Index);
  Setup[5] := Byte(Index shr 8);
  Setup[6] := Byte(Length);
  Setup[7] := Byte(Length shr 8);
  if IsInput then
    BouncePiece(Device, PidIn, Length, Piece)
  else
  begin
    BouncePiece(Device, PidOut, Length, Piece);
    if Length > 0 then
      CopyToBounce(Device, Buffer, Length);
  end;
  Outcome := RunTransfer(Controller, Device, Device^.Endpoints[0], Device^.SetupDma.DeviceAddress, Piece, 0, Moved);
  if (Outcome = EhciDone) or (Outcome = EhciShortStopped) then
  begin
    if IsInput and (Moved > 0) then
      CopyFromBounce(Device, Buffer, Moved);
    Result := True;
  end;
  ReleaseMutex(Device^.TransferLock);
end;

function EhciBulkTransfer(Device: PEhciDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
var
  Endpoint: PEhciEndpoint;
  Piece: TEhciPiece;
  Outcome: TEhciOutcome;
  IsInput: Boolean;
begin
  Transferred := 0;
  Endpoint := EndpointOf(Device, EndpointAddress);
  if (EndpointAddress and $0F = 0) or (Endpoint = nil) or Endpoint^.IsPipe or (Length > UsbMaximumTransfer) then
    Exit(UsbTransferFailed);
  IsInput := (EndpointAddress and $80) <> 0;
  AcquireMutex(Device^.TransferLock);
  if IsInput then
    BouncePiece(Device, PidIn, Length, Piece)
  else
  begin
    BouncePiece(Device, PidOut, Length, Piece);
    CopyToBounce(Device, Buffer, Length);
  end;
  Outcome := RunTransfer(PEhciController(Device^.Controller), Device, Endpoint, 0, Piece, TimeoutMilliseconds,
    Transferred);
  if IsInput and (Transferred > 0) then
    CopyFromBounce(Device, Buffer, Transferred);
  Result := StatusOfOutcome(Endpoint, Outcome);
  if Device^.IsGone and (Result <> UsbTransferDone) then
    Result := UsbTransferFailed;
  ReleaseMutex(Device^.TransferLock);
end;

function EhciInterruptOutTransfer(Device: PEhciDevice; Address: Byte; Buffer: Pointer;
  Length: LongWord): TUsbTransferStatus;
var
  Endpoint: PEhciEndpoint;
  Transferred: LongWord;
begin
  Endpoint := EndpointOf(Device, Address);
  if (Endpoint = nil) or (Endpoint^.Kind <> EhciInterrupt) or Endpoint^.IsInput then
    Exit(UsbTransferFailed);
  Result := EhciBulkTransfer(Device, Address, Buffer, Length, Transferred, 0);
end;

{ --- Opening endpoints -------------------------------------------------------------- }

{ The TT hub's think time in nanoseconds (tt->think_time: 666 ns a
  step of wHubCharacteristics' TTTT), from the hub the device's TT is. }
function TranslatorThinkTime(Device: PEhciDevice): LongWord;
var
  Hub: PUsbDevice;
begin
  Result := 0;
  Hub := Device^.Parent;
  while (Hub <> nil) and (Hub^.SlotId <> Device^.Translator.HubSlot) do
    Hub := Hub^.Parent;
  if Hub <> nil then
    Result := 666 * (Hub^.HubThinkTime + 1);
end;

{ An endpoint record and queue head (qh_make), for the device's
  endpoint Address of kind Kind. nil if there is no memory or the
  endpoint is bad. }
function MakeEndpoint(Controller: PEhciController; Device: PEhciDevice; Address: Byte; Kind: LongWord;
  RawMaximumPacket: Word; Interval: Byte): PEhciEndpoint;
var
  Info1: LongWord;
  Info2: LongWord;
  TranslatorHub: LongWord;
  TranslatorPort: LongWord;
begin
  Result := nil;
  TranslatorHub := 0;
  TranslatorPort := 0;
  if Device^.Speed <> UsbSpeedHigh then
  begin
    TranslatorHub := Device^.Translator.HubSlot;
    TranslatorPort := Device^.Translator.PortNumber;
  end;
  if not EhciQueueHeadInfo(Device^.Speed, Device^.SlotId, Address and $0F, Kind, RawMaximumPacket, TranslatorHub,
     TranslatorPort, Info1, Info2) then
    Exit;
  Result := PEhciEndpoint(AllocateZeroedKernelMemory(SizeOf(TEhciEndpoint)));
  if Result = nil then
    Exit;
  Result^.Device := Device;
  Result^.Address := Address;
  Result^.Kind := Kind;
  Result^.IsInput := (Address and $80) <> 0;
  Result^.RawMaximumPacket := RawMaximumPacket;
  Result^.Interval := Interval;
  Result^.Translator := -1;
  if not AllocateEndpointPage(Controller, Result, Info1, Info2) then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
end;

procedure FreeEndpoint(Endpoint: PEhciEndpoint);
begin
  FreeDmaBuffer(Endpoint^.PipeDma);
  FreeDmaBuffer(Endpoint^.PageDma);
  FreeKernelMemory(Endpoint);
end;

{ enable_periodic: the periodic schedule on, once. }
procedure EnablePeriodicSchedule(Controller: PEhciController);
begin
  if (Controller^.Command and CmdPeriodicEnable) <> 0 then
    Exit;
  { Don't start the schedule until PSS is 0 (ehci_poll_PSS). }
  Handshake(Controller, EhciStatus, StsPeriodicStatus, 0, HaltMilliseconds);
  Controller^.Command := Controller^.Command or CmdPeriodicEnable;
  Write32(Controller^.Operational, EhciCommand, Controller^.Command);
end;

{ An interrupt endpoint scheduled (qh_schedule, reserving its
  bandwidth) and linked. False if there is no room in the schedule. }
function ScheduleInterruptEndpoint(Controller: PEhciController; Device: PEhciDevice; Endpoint: PEhciEndpoint): Boolean;
var
  Budget: TEhciBudget;
  Empty: TEhciTranslatorBandwidth;
  PreviousLevel: TPriorityLevel;
  HasTranslator: Boolean;
begin
  EhciInterruptShape(Device^.Speed, Endpoint^.IsInput, Endpoint^.RawMaximumPacket, Endpoint^.Interval,
    UsbInterruptUrbInterval(Device^.Speed, Endpoint^.Interval), TranslatorThinkTime(Device),
    Controller^.FrameListSize, Endpoint^.Shape);
  HasTranslator := (Device^.Speed <> UsbSpeedHigh) and (Device^.Translator.HubSlot <> 0);
  FillMemory(@Empty[0], SizeOf(Empty), 0);
  FillMemory(@Budget[0], SizeOf(Budget), 0);
  AcquireMutex(Controller^.Host.PortLock);
  if HasTranslator then
  begin
    Endpoint^.Translator := TranslatorOf(Controller, Device);
    if Endpoint^.Translator < 0 then
    begin
      ReleaseMutex(Controller^.Host.PortLock);
      Exit(False);
    end;
    ComputeTranslatorBudget(Controller, Endpoint^.Translator, Budget);
    Result := EhciScheduleInterrupt(Endpoint^.Shape, Controller^.Bandwidth,
      Controller^.Translators[Endpoint^.Translator].Bandwidth, Budget, True, Controller^.RandomFrame);
  end
  else
    Result := EhciScheduleInterrupt(Endpoint^.Shape, Controller^.Bandwidth, Empty, Budget, False,
      Controller^.RandomFrame);
  if Result then
  begin
    Endpoint^.QueueHead[2] := (Endpoint^.QueueHead[2] and not (QhSMask or QhCMask)) or Endpoint^.Shape.Masks;
    if Endpoint^.Translator >= 0 then
      EhciReserveInterrupt(Endpoint^.Shape, Controller^.Bandwidth,
        Controller^.Translators[Endpoint^.Translator].Bandwidth, 1)
    else
      EhciReserveInterrupt(Endpoint^.Shape, Controller^.Bandwidth, Empty, 1);
    PreviousLevel := AcquireSpinLock(Controller^.Lock);
    LinkPeriodicLocked(Controller, Endpoint);
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
    EnablePeriodicSchedule(Controller);
  end;
  ReleaseMutex(Controller^.Host.PortLock);
end;

{ An endpoint opened: made, linked and recorded. False if the address
  is bad or open already. }
function OpenEndpoint(Device: PEhciDevice; Address: Byte; Kind: LongWord; RawMaximumPacket: Word;
  Interval: Byte): PEhciEndpoint;
var
  Controller: PEhciController;
begin
  Result := nil;
  Controller := PEhciController(Device^.Controller);
  if ((Address and $0F) = 0) or ((Address and $70) <> 0) or (EndpointOf(Device, Address) <> nil) or Device^.IsGone then
    Exit;
  Result := MakeEndpoint(Controller, Device, Address, Kind, RawMaximumPacket, Interval);
  if Result = nil then
    Exit;
  if Kind = EhciInterrupt then
  begin
    if not ScheduleInterruptEndpoint(Controller, Device, Result) then
    begin
      FreeEndpoint(Result);
      Exit(nil);
    end;
  end
  else
    LinkAsync(Controller, Result);
  Device^.Endpoints[EndpointIndex(Address)] := Result;
end;

{ An endpoint closed: its pipe stopped, off the schedule, its bandwidth
  given back, freed. Passive level. }
procedure CloseEndpoint(Device: PEhciDevice; Index: Integer);
var
  Controller: PEhciController;
  Endpoint: PEhciEndpoint;
  Empty: TEhciTranslatorBandwidth;
  PreviousLevel: TPriorityLevel;
begin
  Controller := PEhciController(Device^.Controller);
  Endpoint := Device^.Endpoints[Index];
  if Endpoint = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.IsPipe := False;
  Endpoint^.Handler := nil;
  Endpoint^.HandlerContext := nil;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  Unlink(Controller, Endpoint);
  if Endpoint^.Kind = EhciInterrupt then
  begin
    AcquireMutex(Controller^.Host.PortLock);
    FillMemory(@Empty[0], SizeOf(Empty), 0);
    if Endpoint^.Translator >= 0 then
      EhciReserveInterrupt(Endpoint^.Shape, Controller^.Bandwidth,
        Controller^.Translators[Endpoint^.Translator].Bandwidth, -1)
    else
      EhciReserveInterrupt(Endpoint^.Shape, Controller^.Bandwidth, Empty, -1);
    ReleaseMutex(Controller^.Host.PortLock);
  end;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Device^.Endpoints[Index] := nil;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  FreeEndpoint(Endpoint);
end;

function EhciOpenBulkIn(Device: PEhciDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := ((Address and $80) <> 0) and (OpenEndpoint(Device, Address, EhciBulk, MaximumPacket, 0) <> nil);
end;

function EhciOpenBulkOut(Device: PEhciDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := ((Address and $80) = 0) and (OpenEndpoint(Device, Address, EhciBulk, MaximumPacket, 0) <> nil);
end;

function EhciOpenBulkEndpoints(Device: PEhciDevice; InAddress, OutAddress: Byte;
  InMaximumPacket, OutMaximumPacket: Word): Boolean;
begin
  Result := EhciOpenBulkIn(Device, InAddress, InMaximumPacket);
  if Result and not EhciOpenBulkOut(Device, OutAddress, OutMaximumPacket) then
  begin
    CloseEndpoint(Device, EndpointIndex(InAddress));
    Result := False;
  end;
end;

function EhciOpenInterruptOut(Device: PEhciDevice; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
begin
  Result := ((Address and $80) = 0) and (OpenEndpoint(Device, Address, EhciInterrupt, MaximumPacket, Interval) <> nil);
end;

{ usb_clear_halt: CLEAR_FEATURE(ENDPOINT_HALT), then the endpoint's
  toggle back to DATA0 (ehci_endpoint_reset on its idle queue head). }
function EhciClearEndpointHalt(Device: PEhciDevice; Address: Byte): Boolean;
const
  RequestClearFeature = 1;
  FeatureEndpointHalt = 0;
var
  Endpoint: PEhciEndpoint;
  Controller: PEhciController;
  PreviousLevel: TPriorityLevel;
begin
  Result := EhciControlTransfer(Device, $02, RequestClearFeature, FeatureEndpointHalt, Address, nil, 0);
  Endpoint := EndpointOf(Device, Address);
  if not Result or (Endpoint = nil) or ((Address and $0F) = 0) then
    Exit;
  Controller := PEhciController(Device^.Controller);
  AcquireMutex(Device^.TransferLock);
  Unlink(Controller, Endpoint);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if not Endpoint^.Busy then
    PointOverlayAtDummy(Endpoint, True);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if not Device^.IsGone then
    Relink(Controller, Endpoint);
  ReleaseMutex(Device^.TransferLock);
end;

{ --- Isochronous streams ------------------------------------------------------------- }

procedure IsoBarrier;
begin
  FullMemoryBarrier;
end;

{ The AMD PLL quirk around the controller's isochronous transfers
  (itd_link_urb's and itd_complete's usb_amd_quirk_pll_disable and
  _enable as bandwidth_isoc_reqs leaves and reaches 0). }
procedure IsoBusyChanged(Context: Pointer; Busy: Boolean);
begin
  if Busy then
    UsbAmdQuirkPllDisable
  else
    UsbAmdQuirkPllEnable;
end;

procedure PrepareIsoOut(Context: Pointer; Physical: QWord; Length: LongWord);
begin
  PrepareDmaToDevice(PDmaAttributes(Context)^, PhysicalToVirtual(Physical), Length);
end;

{ The controller's isochronous part over its frame list (after
  MakeSchedules). }
procedure SetUpIsoSchedule(Controller: PEhciController);
begin
  InitializeEhciIsoSchedule(Controller^.Iso, Controller^.FrameList, Controller^.FrameListSize, Controller^.IsoShadow,
    EhciIsoThreshold(Controller^.CapabilityParameters), Controller^.UsesDummyQueueHead, EmptyFrameEntry(Controller));
  Controller^.Iso.Barrier := @IsoBarrier;
  if Controller^.AmdPllFix then
    Controller^.Iso.BusyChanged := @IsoBusyChanged;
end;

function IsoSlotOf(Device: PEhciDevice; Address: Byte): Integer;
var
  Slot: Integer;
begin
  for Slot := 0 to MaximumIsochronousStreams - 1 do
    if (Device^.Isochronous[Slot] <> nil) and (Device^.Isochronous[Slot]^.Address = Address) then
      Exit(Slot);
  Result := -1;
end;

{ Every streaming stream filled again (the scan finished packets).
  Caller holds the lock. }
procedure FillIsoStreamsLocked(Controller: PEhciController);
var
  Address: Integer;
  Slot: Integer;
  Device: PEhciDevice;
  Now: LongWord;
begin
  if not ControllerIsLive(Controller) then
    Exit;
  Now := ReadFrameIndex(Controller);
  for Address := 1 to MaximumAddresses do
  begin
    Device := Controller^.Devices[Address];
    if (Device = nil) or Device^.IsGone then
      Continue;
    for Slot := 0 to MaximumIsochronousStreams - 1 do
      if (Device^.Isochronous[Slot] <> nil) and Device^.Isochronous[Slot]^.Stream.Streaming then
        FillEhciIsoStream(Controller^.Iso, Device^.Isochronous[Slot]^.Stream, Now);
  end;
end;

{ scan_isoc, then the streams fed again. Caller holds the lock. }
procedure ScanIsochronousLocked(Controller: PEhciController);
begin
  if Controller^.Iso.LinkedCount > 0 then
    ScanEhciIsochronous(Controller^.Iso, ReadFrameIndex(Controller), ControllerIsLive(Controller));
  FillIsoStreamsLocked(Controller);
end;

{ An isochronous stream opened on endpoint Address (iso_stream_find
  with iso_stream_init, then iso_stream_schedule's search for the
  stream's slot and its bandwidth reserved: here when it is opened, so
  that a stream with no room is refused at once). }
function OpenIsochronousStream(Device: PEhciDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
var
  Controller: PEhciController;
  Shape: TEhciIsoShape;
  TranslatorHub: LongWord;
  TranslatorPort: LongWord;
  Slot: Integer;
  Index: Integer;
  Iso: PEhciIsoRecord;
  Count: Integer;
  Budget: TEhciBudget;
  Empty: TEhciTranslatorBandwidth;
  Scheduled: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  Controller := PEhciController(Device^.Controller);
  if Device^.IsGone or ((Address and $0F) = 0) or ((Address and $70) <> 0) or (EndpointOf(Device, Address) <> nil) or
     (IsoSlotOf(Device, Address) >= 0) or (Routines.NextPacket = nil) then
    Exit;
  Slot := -1;
  for Index := MaximumIsochronousStreams - 1 downto 0 do
    if Device^.Isochronous[Index] = nil then
      Slot := Index;
  if Slot < 0 then
    Exit;
  TranslatorHub := 0;
  TranslatorPort := 0;
  if Device^.Speed <> UsbSpeedHigh then
  begin
    { A full speed stream needs its hub's TT (one on a root port went to
      the companion). }
    if Device^.Translator.HubSlot = 0 then
      Exit;
    TranslatorHub := Device^.Translator.HubSlot;
    TranslatorPort := Device^.Translator.PortNumber;
  end;
  if not EhciIsoStreamShape(Device^.Speed, (Address and $80) <> 0, Address and $0F, Device^.SlotId, RawMaximumPacket,
     Interval, TranslatorHub, TranslatorPort, TranslatorThinkTime(Device), Controller^.FrameListSize, Shape) then
    Exit;
  Iso := PEhciIsoRecord(AllocateZeroedKernelMemory(SizeOf(TEhciIsoRecord)));
  if Iso = nil then
    Exit;
  if Limit < 1 then
    Limit := 1;
  if Limit > MaximumIsochronousPackets then
    Limit := MaximumIsochronousPackets;
  Count := 2 * Limit + 16;
  if Count > MaximumEhciIsoDescriptors then
    Count := MaximumEhciIsoDescriptors;
  if not AllocateDmaBuffer(Controller^.Host.Dma, (QWord(Count) * EhciIsoDescriptorBytes + 4095) and not QWord(4095),
     DmaShared, Iso^.Dma) then
  begin
    FreeKernelMemory(Iso);
    Exit;
  end;
  ZeroMemory(Iso^.Dma.Address, (QWord(Count) * EhciIsoDescriptorBytes + 4095) and not QWord(4095));
  Iso^.Address := Address;
  Iso^.Translator := -1;
  FillMemory(@Empty[0], SizeOf(Empty), 0);
  FillMemory(@Budget[0], SizeOf(Budget), 0);
  AcquireMutex(Controller^.Host.PortLock);
  if not Shape.IsHighSpeed then
  begin
    Iso^.Translator := TranslatorOf(Controller, Device);
    if Iso^.Translator >= 0 then
    begin
      ComputeTranslatorBudget(Controller, Iso^.Translator, Budget);
      Scheduled := EhciScheduleIsoStream(Shape, Controller^.Bandwidth,
        Controller^.Translators[Iso^.Translator].Bandwidth, Budget, Controller^.RandomFrame);
      if Scheduled then
        EhciReserveIso(Shape, Controller^.Bandwidth, Controller^.Translators[Iso^.Translator].Bandwidth, 1);
    end
    else
      Scheduled := False;
  end
  else
  begin
    Scheduled := EhciScheduleIsoStream(Shape, Controller^.Bandwidth, Empty, Budget, Controller^.RandomFrame);
    if Scheduled then
      EhciReserveIso(Shape, Controller^.Bandwidth, Empty, 1);
  end;
  if Scheduled then
  begin
    InitializeEhciIsoStream(Iso^.Stream, Shape, Limit, InterruptEvery, Routines, Context, Iso^.Dma.Address,
      LongWord(Iso^.Dma.DeviceAddress), Count);
    Iso^.Stream.PrepareOut := @PrepareIsoOut;
    Iso^.Stream.PrepareContext := @Controller^.Host.Dma;
    PreviousLevel := AcquireSpinLock(Controller^.Lock);
    Device^.Isochronous[Slot] := Iso;
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  end;
  ReleaseMutex(Controller^.Host.PortLock);
  if not Scheduled then
  begin
    DebugBeginMessage;
    DebugWriteTag('usb');
    WriteUsbDeviceLocation(Device);
    DebugWrite(': isochronous endpoint ');
    DebugWriteHex(Address, 2);
    DebugWriteLine(': no room in the periodic schedule');
    DebugEndMessage;
    FreeDmaBuffer(Iso^.Dma);
    FreeKernelMemory(Iso);
    Exit;
  end;
  EnablePeriodicSchedule(Controller);
  Result := True;
end;

{ A stream closed: its descriptors out of the schedule, its packets in
  flight finished as stopped, a frame or two for the controller to let
  go of them, its bandwidth given back (ehci_endpoint_disable's
  reserve_release_iso_bandwidth), its memory freed. Passive level. }
procedure CloseIsochronousStream(Device: PEhciDevice; Slot: Integer);
var
  Controller: PEhciController;
  Iso: PEhciIsoRecord;
  PreviousLevel: TPriorityLevel;
  Empty: TEhciTranslatorBandwidth;
begin
  Controller := PEhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Iso := Device^.Isochronous[Slot];
  if Iso <> nil then
  begin
    FinishStoppedEhciIsoStream(Controller^.Iso, Iso^.Stream);
    ReleaseEhciIsoStream(Iso^.Stream);
    Device^.Isochronous[Slot] := nil;
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if Iso = nil then
    Exit;
  if ControllerIsLive(Controller) then
    SleepMilliseconds(2);
  AcquireMutex(Controller^.Host.PortLock);
  FillMemory(@Empty[0], SizeOf(Empty), 0);
  if Iso^.Translator >= 0 then
    EhciReserveIso(Iso^.Stream.Shape, Controller^.Bandwidth, Controller^.Translators[Iso^.Translator].Bandwidth, -1)
  else
    EhciReserveIso(Iso^.Stream.Shape, Controller^.Bandwidth, Empty, -1);
  ReleaseMutex(Controller^.Host.PortLock);
  FreeDmaBuffer(Iso^.Dma);
  FreeKernelMemory(Iso);
end;

procedure CloseIsochronousStreams(Device: PEhciDevice);
var
  Slot: Integer;
begin
  for Slot := 0 to MaximumIsochronousStreams - 1 do
    CloseIsochronousStream(Device, Slot);
end;

{ A stream's queueing started (its packets fed from the first slot of
  its phase after the threshold) or stopped (what is queued still
  completes). Any level. }
procedure SetIsochronousStreaming(Device: PEhciDevice; Slot: Integer; Streaming: Boolean);
var
  Controller: PEhciController;
  PreviousLevel: TPriorityLevel;
  Iso: PEhciIsoRecord;
begin
  Controller := PEhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Iso := Device^.Isochronous[Slot];
  if Iso <> nil then
  begin
    Iso^.Stream.Streaming := Streaming and not Device^.IsGone;
    if Iso^.Stream.Streaming and ControllerIsLive(Controller) then
      FillEhciIsoStream(Controller^.Iso, Iso^.Stream, ReadFrameIndex(Controller));
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

function EhciOpenIsochronousOut(Device: PEhciDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := ((Address and $80) = 0) and ((MaximumPacket and $7FF) <> 0) and
    OpenIsochronousStream(Device, Address, MaximumPacket, Interval, Limit, InterruptEvery, Routines, Context);
end;

function EhciOpenIsochronousIn(Device: PEhciDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := ((Address and $80) <> 0) and ((RawMaximumPacket and $7FF) <> 0) and
    OpenIsochronousStream(Device, Address, RawMaximumPacket, Interval, Limit, InterruptEvery, Routines, Context);
end;

procedure EhciCloseIsochronousEndpoint(Device: PEhciDevice; Address: Byte);
var
  Slot: Integer;
begin
  Slot := IsoSlotOf(Device, Address);
  if Slot >= 0 then
    CloseIsochronousStream(Device, Slot);
end;

procedure EhciStartIsochronous(Device: PEhciDevice);
var
  Slot: Integer;
begin
  for Slot := 0 to MaximumIsochronousStreams - 1 do
    SetIsochronousStreaming(Device, Slot, True);
end;

procedure EhciStopIsochronous(Device: PEhciDevice);
var
  Slot: Integer;
begin
  for Slot := 0 to MaximumIsochronousStreams - 1 do
    SetIsochronousStreaming(Device, Slot, False);
end;

procedure EhciStartIsochronousEndpoint(Device: PEhciDevice; Address: Byte);
var
  Slot: Integer;
begin
  Slot := IsoSlotOf(Device, Address);
  if Slot >= 0 then
    SetIsochronousStreaming(Device, Slot, True);
end;

procedure EhciStopIsochronousEndpoint(Device: PEhciDevice; Address: Byte);
var
  Slot: Integer;
begin
  Slot := IsoSlotOf(Device, Address);
  if Slot >= 0 then
    SetIsochronousStreaming(Device, Slot, False);
end;

function EhciDeviceStreamsOpen(Device: PEhciDevice): Boolean;
var
  Slot: Integer;
begin
  for Slot := 0 to MaximumIsochronousStreams - 1 do
    if Device^.Isochronous[Slot] <> nil then
      Exit(True);
  Result := False;
end;

{ --- Repeating reads ---------------------------------------------------------------- }

{ The next read of a pipe on its endpoint. Caller holds the lock. }
procedure QueuePipeReadLocked(Controller: PEhciController; Endpoint: PEhciEndpoint);
var
  Piece: TEhciPiece;
  Page: Integer;
begin
  if Endpoint^.Busy or not Endpoint^.Linked or PEhciDevice(Endpoint^.Device)^.PipesPaused or
     PEhciDevice(Endpoint^.Device)^.IsGone then
    Exit;
  Piece.Pid := PidIn;
  { The buffer is contiguous: its pages one after the other. }
  Piece.PageCount := (Endpoint^.PipeLength + 4095) div 4096;
  for Page := 0 to Piece.PageCount - 1 do
    Piece.Pages[Page] := Endpoint^.PipeDma.DeviceAddress + QWord(Page) * 4096;
  Piece.Offset := 0;
  Piece.Length := Endpoint^.PipeLength;
  QueueTransferLocked(Controller, Endpoint, 0, Piece);
end;

{ A pipe's read ended (the scan): its report to the handler and the
  next read queued; a halt is left to the port watcher, which can wait
  for the queue head's unlink. Caller holds the lock. }
procedure FinishPipeReadLocked(Controller: PEhciController; Endpoint: PEhciEndpoint);
var
  Device: PEhciDevice;
  Moved: LongWord;
begin
  Device := Endpoint^.Device;
  case Endpoint^.Outcome of
    EhciDone, EhciShortStopped:
      begin
        Moved := Endpoint^.Moved;
        FreeChain(Endpoint);
        Endpoint^.Failures := 0;
        if (Endpoint^.Handler <> nil) and (Moved <= Endpoint^.PipeLength) then
          Endpoint^.Handler(Device, Endpoint^.PipeDma.Address, Moved, Endpoint^.HandlerContext);
        if Device^.Node <> nil then
          MarkDevicePowerBusy(Device^.Node);
        if Endpoint^.HoldAsked then
          Endpoint^.Held := True
        else
          QueuePipeReadLocked(Controller, Endpoint);
      end;
    EhciHalted:
      begin
        Endpoint^.NeedsRecovery := True;
        Controller^.PipesNeedRecovery := True;
        SignalEvent(Controller^.PortsChanged);
      end;
  end;
end;

{ What the interrupt saw, at dispatch level (ehci_irq's work: ehci_work
  scanning the schedules, the IAA, port changes). Also called by waits
  and the polled port watcher. }
procedure ScanSchedules(Context: Pointer);
var
  Controller: PEhciController;
  Status: LongWord;
  PreviousLevel: TPriorityLevel;
  Address: Integer;
  Index: Integer;
  Device: PEhciDevice;
  Endpoint: PEhciEndpoint;
  Waiting: Boolean;
begin
  Controller := PEhciController(Context);
  Status := LongWord(AtomicExchange(Controller^.PendingStatus, 0));
  if (Status and StsAsyncAdvance) <> 0 then
    SignalEvent(Controller^.AsyncAdvanced);
  if (Status and StsPortChange) <> 0 then
    SignalEvent(Controller^.PortsChanged);
  if (Status and StsFatal) <> 0 then
  begin
    Controller^.IsDead := True;
    SignalEvent(Controller^.PortsChanged);
  end;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  for Address := 1 to MaximumAddresses do
  begin
    Device := Controller^.Devices[Address];
    if Device = nil then
      Continue;
    Waiting := False;
    for Index := 0 to MaximumEndpoints do
    begin
      Endpoint := Device^.Endpoints[Index];
      if (Endpoint = nil) or not Endpoint^.Busy then
        Continue;
      if Endpoint^.IsPipe then
      begin
        ScanEndpointLocked(Endpoint);
        if Endpoint^.Outcome <> EhciPending then
          FinishPipeReadLocked(Controller, Endpoint);
      end
      else
        Waiting := True;
    end;
    if Waiting then
      SignalEvent(Device^.TransferDone);
  end;
  { A device being set up has no address yet. }
  if Controller^.SettingUp <> nil then
    SignalEvent(Controller^.SettingUp^.TransferDone);
  ScanIsochronousLocked(Controller);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

{ ehci_irq: the status bits it enables acknowledged here (a shared
  line would otherwise stay asserted), the rest in the deferred call.
  Nothing else: no lock, no log. }
procedure HandleEhciInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Controller: PEhciController;
  Status: LongWord;
begin
  Controller := PEhciController(Context);
  { Stopped, or suspended at runtime (maybe in D3hot: its registers
    would read as all ones, a dead controller). }
  if Controller^.IsStopped or Controller^.IsSuspended then
    Exit;
  Status := Read32(Controller^.Operational, EhciStatus);
  if Status = ControllerGoneValue then
  begin
    Controller^.IsDead := True;
    Exit;
  end;
  Status := Status and EhciInterruptMask;
  if Status = 0 then
    Exit;
  Write32(Controller^.Operational, EhciStatus, Status);
  AtomicOr(Controller^.PendingStatus, Status);
  QueueDeferredCall(Controller^.ScanCall);
end;

{ The pipe started on an endpoint opened for it. }
function StartPipe(Device: PEhciDevice; Endpoint: PEhciEndpoint; Length: LongWord; Handler: TUsbReportHandler;
  Context: Pointer): Boolean;
var
  Controller: PEhciController;
  PreviousLevel: TPriorityLevel;
begin
  Controller := PEhciController(Device^.Controller);
  Result := AllocateDmaBuffer(Controller^.Host.Dma, (Length + 4095) and not 4095, DmaShared, Endpoint^.PipeDma);
  if not Result then
  begin
    CloseEndpoint(Device, EndpointIndex(Endpoint^.Address));
    Exit;
  end;
  ZeroMemory(Endpoint^.PipeDma.Address, (Length + 4095) and not 4095);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.PipeLength := Length;
  Endpoint^.Handler := Handler;
  Endpoint^.HandlerContext := Context;
  Endpoint^.IsPipe := True;
  QueuePipeReadLocked(Controller, Endpoint);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

function PipeCount(Device: PEhciDevice): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumEndpoints do
    if (Device^.Endpoints[Index] <> nil) and Device^.Endpoints[Index]^.IsPipe then
      Inc(Result);
end;

function EhciStartInterruptIn(Device: PEhciDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
var
  Endpoint: PEhciEndpoint;
  Length: LongWord;
begin
  Result := False;
  if ((Address and $80) = 0) or (Handler = nil) or (PipeCount(Device) >= MaximumInterruptPipes) then
    Exit;
  Endpoint := OpenEndpoint(Device, Address, EhciInterrupt, MaximumPacket, Interval);
  if Endpoint = nil then
    Exit;
  { One report a read: the endpoint's packet (its high bandwidth
    transactions too). }
  Length := (MaximumPacket and $7FF) * (((MaximumPacket shr 11) and 3) + 1);
  if (Length = 0) or (Length > 4096) then
    Length := 4096;
  Result := StartPipe(Device, Endpoint, Length, Handler, Context);
end;

function EhciStartBulkIn(Device: PEhciDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
var
  Endpoint: PEhciEndpoint;
begin
  Result := False;
  if ((Address and $80) = 0) or (Handler = nil) or (Length = 0) or (Length > UsbMaximumTransfer) or
     (PipeCount(Device) >= MaximumInterruptPipes) then
    Exit;
  Endpoint := OpenEndpoint(Device, Address, EhciBulk, MaximumPacket, 0);
  if Endpoint = nil then
    Exit;
  Result := StartPipe(Device, Endpoint, Length, Handler, Context);
end;

procedure EhciHoldReports(Device: PEhciDevice; Address: Byte);
var
  Endpoint: PEhciEndpoint;
begin
  Endpoint := EndpointOf(Device, Address);
  if (Endpoint <> nil) and Endpoint^.IsPipe then
    Endpoint^.HoldAsked := True;
end;

procedure EhciReleaseReports(Device: PEhciDevice; Address: Byte);
var
  Controller: PEhciController;
  Endpoint: PEhciEndpoint;
  PreviousLevel: TPriorityLevel;
begin
  Controller := PEhciController(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint := EndpointOf(Device, Address);
  if (Endpoint <> nil) and Endpoint^.IsPipe then
  begin
    Endpoint^.HoldAsked := False;
    if Endpoint^.Held then
    begin
      Endpoint^.Held := False;
      QueuePipeReadLocked(Controller, Endpoint);
    end;
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure EhciDisableInterface(Device: PEhciDevice; UsbInterface: PUsbInterfaceInfo);
var
  Index: Integer;
  Endpoint: PEhciEndpoint;
begin
  if (Device = nil) or (UsbInterface = nil) then
    Exit;
  AcquireMutex(Device^.TransferLock);
  for Index := 1 to MaximumEndpoints do
  begin
    Endpoint := Device^.Endpoints[Index];
    if (Endpoint <> nil) and UsbInterfaceHasEndpoint(Device^.Configuration, Device^.ConfigurationLength,
       UsbInterface^, Endpoint^.Address) then
      CloseEndpoint(Device, Index);
  end;
  for Index := 0 to MaximumIsochronousStreams - 1 do
    if (Device^.Isochronous[Index] <> nil) and UsbInterfaceHasEndpoint(Device^.Configuration,
       Device^.ConfigurationLength, UsbInterface^, Device^.Isochronous[Index]^.Address) then
      CloseIsochronousStream(Device, Index);
  ReleaseMutex(Device^.TransferLock);
end;

{ usb_hcd_flush_endpoint for a suspend: every pipe's read taken off. }
procedure EhciPauseDevicePipes(Device: PEhciDevice);
var
  Index: Integer;
  Endpoint: PEhciEndpoint;
begin
  Device^.PipesPaused := True;
  for Index := 1 to MaximumEndpoints do
  begin
    Endpoint := Device^.Endpoints[Index];
    if (Endpoint <> nil) and Endpoint^.IsPipe and Endpoint^.Busy then
      RecoverEndpoint(PEhciController(Device^.Controller), Endpoint, False);
  end;
end;

procedure EhciResumeDevicePipes(Device: PEhciDevice);
var
  Controller: PEhciController;
  Index: Integer;
  Endpoint: PEhciEndpoint;
  PreviousLevel: TPriorityLevel;
begin
  Controller := PEhciController(Device^.Controller);
  Device^.PipesPaused := False;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  for Index := 1 to MaximumEndpoints do
  begin
    Endpoint := Device^.Endpoints[Index];
    if (Endpoint <> nil) and Endpoint^.IsPipe and not Endpoint^.HoldAsked then
      QueuePipeReadLocked(Controller, Endpoint);
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

{ A pipe whose read halted its endpoint (port watcher): the queue head
  refreshed, a stall cleared on the device (as the HID driver does),
  reading started again; one failing MaximumPipeFailures times in a
  row, no report between, is no longer read. }
procedure RecoverPipes(Controller: PEhciController);
const
  MaximumPipeFailures = 5;
  RequestClearFeature = 1;
  FeatureEndpointHalt = 0;
var
  Address: Integer;
  Index: Integer;
  Device: PEhciDevice;
  Endpoint: PEhciEndpoint;
  Stalled: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  if not Controller^.PipesNeedRecovery then
    Exit;
  Controller^.PipesNeedRecovery := False;
  for Address := 1 to MaximumAddresses do
  begin
    Device := Controller^.Devices[Address];
    if (Device = nil) or Device^.IsGone then
      Continue;
    for Index := 1 to MaximumEndpoints do
    begin
      Endpoint := Device^.Endpoints[Index];
      if (Endpoint = nil) or not Endpoint^.NeedsRecovery then
        Continue;
      Endpoint^.NeedsRecovery := False;
      Stalled := (Endpoint^.HaltToken and (QtdDataBufferError or QtdBabble or QtdTransactionError)) = 0;
      RecoverEndpoint(Controller, Endpoint, Stalled);
      Inc(Endpoint^.Failures);
      if Endpoint^.Failures > MaximumPipeFailures then
      begin
        DebugBeginMessage;
        DebugWriteTag('usb');
        WriteUsbDeviceLocation(Device);
        DebugWrite(': endpoint ');
        DebugWriteHex(Endpoint^.Address, 2);
        DebugWriteLine(' failed again and again: no longer read');
        DebugEndMessage;
        Continue;
      end;
      if Stalled then
        EhciControlTransfer(Device, $02, RequestClearFeature, FeatureEndpointHalt, Endpoint^.Address, nil, 0);
      SleepMilliseconds(Endpoint^.Failures * 10);
      PreviousLevel := AcquireSpinLock(Controller^.Lock);
      QueuePipeReadLocked(Controller, Endpoint);
      ReleaseSpinLock(Controller^.Lock, PreviousLevel);
    end;
  end;
end;

{ --- Device records -------------------------------------------------------------- }

procedure FreeDeviceMemory(Device: PEhciDevice);
var
  Index: Integer;
begin
  for Index := 0 to MaximumEndpoints do
    if Device^.Endpoints[Index] <> nil then
    begin
      FreeEndpoint(Device^.Endpoints[Index]);
      Device^.Endpoints[Index] := nil;
    end;
  for Index := 0 to BouncePages - 1 do
    FreeDmaBuffer(Device^.BounceDma[Index]);
  FreeDmaBuffer(Device^.SetupDma);
end;

{ A device record for the device of speed Speed on port Port of Hub (a
  root port if nil), at address 0 with its control endpoint on the
  async ring; its memory the controller's node's. }
function CreateDeviceRecord(Controller: PEhciController; Hub: PEhciDevice; Port, Speed: LongWord): PEhciDevice;
var
  Device: PEhciDevice;
  PreviousOwner: TLedgerOwner;
  Index: Integer;
  Complete: Boolean;
begin
  Result := nil;
  if Controller^.Host.Node <> nil then
    PreviousOwner := EnterLedgerOwner(Controller^.Host.Node^.Id)
  else
    PreviousOwner := EnterLedgerOwner(CurrentLedgerOwner);
  Device := PEhciDevice(AllocateZeroedKernelMemory(SizeOf(TEhciDevice)));
  if Device <> nil then
  begin
    Device^.Host := @Controller^.Host;
    Device^.Controller := Controller;
    Device^.SlotId := 0;
    Device^.Speed := Speed;
    if not UsbPlaceDevice(Device, Hub, Port) then
    begin
      FreeKernelMemory(Device);
      Device := nil;
    end;
  end;
  if Device <> nil then
  begin
    InitializeMutex(Device^.TransferLock);
    InitializeEvent(Device^.TransferDone, EventKindNotification, False);
    Complete := AllocateDmaBuffer(Controller^.Host.Dma, 4096, DmaShared, Device^.SetupDma);
    Index := 0;
    while Complete and (Index < BouncePages) do
    begin
      Complete := AllocateDmaBuffer(Controller^.Host.Dma, 4096, DmaShared, Device^.BounceDma[Index]);
      if Complete then
        Device^.BounceBus[Index] := Device^.BounceDma[Index].DeviceAddress;
      Inc(Index);
    end;
    if Complete then
    begin
      Device^.ControlPacketSize := XhciInitialControlPacketSize(Speed);
      Device^.Endpoints[0] := MakeEndpoint(Controller, Device, 0, EhciControl, Device^.ControlPacketSize, 0);
      Complete := Device^.Endpoints[0] <> nil;
    end;
    if Complete then
    begin
      LinkAsync(Controller, Device^.Endpoints[0]);
      Result := Device;
    end
    else
    begin
      FreeDeviceMemory(Device);
      FreeKernelMemory(Device);
    end;
  end;
  LeaveLedgerOwner(PreviousOwner);
end;

{ The next free address after the last one given (choose_devnum's
  round robin), 0 if none is. }
function ChooseAddress(Controller: PEhciController): LongWord;
var
  Tries: Integer;
  Address: LongWord;
begin
  Address := Controller^.RandomFrame mod MaximumAddresses;
  for Tries := 1 to MaximumAddresses do
  begin
    Address := (Address mod MaximumAddresses) + 1;
    if Controller^.Devices[Address] = nil then
      Exit(Address);
  end;
  Result := 0;
end;

{ usb_ep0_reinit: the control endpoint's queue head made again for
  address Address and the device's packet size (off the ring
  meanwhile). }
procedure ReinitializeControlEndpointAt(Controller: PEhciController; Device: PEhciDevice; Address: LongWord);
var
  Endpoint: PEhciEndpoint;
  Info1: LongWord;
begin
  Endpoint := Device^.Endpoints[0];
  UnlinkAsync(Controller, Endpoint);
  Info1 := Endpoint^.QueueHead[1];
  Info1 := (Info1 and not LongWord($7F)) or (Address and $7F);
  Info1 := (Info1 and not (LongWord($7FF) shl 16)) or ((LongWord(Device^.ControlPacketSize) and $7FF) shl 16);
  Endpoint^.QueueHead[1] := Info1;
  Endpoint^.RawMaximumPacket := Device^.ControlPacketSize;
  PointOverlayAtDummy(Endpoint, True);
  LinkAsync(Controller, Endpoint);
end;

procedure ReinitializeControlEndpoint(Controller: PEhciController; Device: PEhciDevice);
begin
  ReinitializeControlEndpointAt(Controller, Device, Device^.SlotId);
end;

{ The port the device is on: its root port, or its hub's port. }
function DevicePortOf(Device: PEhciDevice): LongWord;
begin
  if Device^.Parent = nil then
    Result := Device^.PortNumber
  else
    Result := Device^.ParentPort;
end;

{ The device record leaves its address (under the lock: the scan reads
  the addresses). }
procedure ForgetAddress(Controller: PEhciController; Device: PEhciDevice);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if (Device^.SlotId >= 1) and (Device^.SlotId <= MaximumAddresses) and
     (Controller^.Devices[Device^.SlotId] = Device) then
    Controller^.Devices[Device^.SlotId] := nil;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

{ Every endpoint off the schedule and freed, the record's memory given
  back (a device that failed to set up, or went). }
procedure ReleaseDevice(Controller: PEhciController; Device: PEhciDevice);
var
  Index: Integer;
begin
  CloseIsochronousStreams(Device);
  for Index := MaximumEndpoints downto 0 do
    if Device^.Endpoints[Index] <> nil then
      CloseEndpoint(Device, Index);
  ForgetAddress(Controller, Device);
  FreeDeviceMemory(Device);
end;

{ --- Root ports ---------------------------------------------------------------------- }

function ReadPort(Controller: PEhciController; PortNumber: LongWord): LongWord;
begin
  Result := Read32(Controller^.Operational, PortRegister(PortNumber));
end;

{ A port write that leaves the write-1-to-clear changes alone. }
procedure WritePort(Controller: PEhciController; PortNumber: LongWord; Value: LongWord);
begin
  Write32(Controller^.Operational, PortRegister(PortNumber), Value and not PortWriteClearBits);
end;

procedure ClearPortChanges(Controller: PEhciController; PortNumber: LongWord; Status: LongWord);
begin
  if (Status and PortWriteClearBits) <> 0 then
    Write32(Controller^.Operational, PortRegister(PortNumber),
      (Status and not PortWriteClearBits) or (Status and PortWriteClearBits));
end;

{ ehci-hub.c's port owner write: the port to the companion controller
  (or back). }
procedure SetPortOwner(Controller: PEhciController; PortNumber: LongWord; ToCompanion: Boolean);
var
  Status: LongWord;
begin
  Status := ReadPort(Controller, PortNumber) and not PortWriteClearBits;
  if ToCompanion then
    Status := Status or PortOwner
  else
    Status := Status and not PortOwner;
  WritePort(Controller, PortNumber, Status);
end;

{ hub_port_debounce on a root port: connected and unchanged for 100 ms,
  looked at every 25 ms, for at most 2 s. }
function DebounceRootPort(Controller: PEhciController; PortNumber: LongWord): Boolean;
var
  Waited: LongWord;
  Stable: LongWord;
  Status: LongWord;
  Connected: Boolean;
  WasConnected: Boolean;
begin
  Waited := 0;
  Stable := 0;
  WasConnected := (ReadPort(Controller, PortNumber) and PortConnect) <> 0;
  while Waited < DebounceTimeoutMilliseconds do
  begin
    SleepMilliseconds(DebounceStepMilliseconds);
    Inc(Waited, DebounceStepMilliseconds);
    Status := ReadPort(Controller, PortNumber);
    if Status = ControllerGoneValue then
      Exit(False);
    Connected := (Status and PortConnect) <> 0;
    if ((Status and PortConnectChange) = 0) and (Connected = WasConnected) then
    begin
      Inc(Stable, DebounceStepMilliseconds);
      if Stable >= DebounceStableMilliseconds then
        Exit(Connected);
    end
    else
    begin
      Stable := 0;
      WasConnected := Connected;
      if (Status and PortConnectChange) <> 0 then
        ClearPortChanges(Controller, PortNumber, Status and PortConnectChange);
    end;
  end;
  Result := False;
end;

{ ehci_hub_control's SetPortFeature(USB_PORT_FEAT_RESET) and the
  GetPortStatus that ends it, with hub.c's waits: a low speed device
  goes to the companion first; the reset held 50 ms (hub.c asks after
  60), ended, the reset bit cleared within 1 ms; a port that did not
  enable has a full speed device, for the companion
  (check_reset_complete); then the reset recovery. True with a high
  speed device on an enabled port. }
function ResetRootPort(Controller: PEhciController; PortNumber: LongWord; out Decision: TEhciPortDecision): Boolean;
var
  Status: LongWord;
begin
  Result := False;
  Status := ReadPort(Controller, PortNumber);
  Decision := EhciPortBeforeReset(Status);
  if Decision <> EhciPortKeep then
  begin
    if Decision = EhciPortToCompanion then
      SetPortOwner(Controller, PortNumber, True);
    Exit;
  end;
  { Start the reset: PE cleared, PR set. }
  Status := (Status or PortReset) and not PortEnable;
  WritePort(Controller, PortNumber, Status);
  SleepMilliseconds(RootResetMilliseconds);
  { Force the reset to end (ehci_hub_control's GetPortStatus after 50 ms). }
  Status := ReadPort(Controller, PortNumber);
  WritePort(Controller, PortNumber, Status and not (PortReset or PortEnable));
  if not Handshake(Controller, PortRegister(PortNumber), PortReset, 0, ResetClearMilliseconds) then
  begin
    ReportPort(Controller, PortNumber, ': the port reset did not end');
    Exit;
  end;
  Status := ReadPort(Controller, PortNumber);
  Decision := EhciPortAfterReset(Status);
  if Decision = EhciPortToCompanion then
  begin
    SetPortOwner(Controller, PortNumber, True);
    Exit;
  end;
  if Decision = EhciPortEmpty then
    Exit;
  ClearPortChanges(Controller, PortNumber, Status and (PortEnableChange or PortConnectChange));
  SleepMilliseconds(ResetRecoveryMilliseconds);
  Result := True;
end;

{ --- Setting devices up --------------------------------------------------------------- }

function ReadControlPacketSize(Device: PEhciDevice; Length: Word; out Size: Word): Boolean;
var
  Start: array[0..63] of Byte;
  Attempt: Integer;
begin
  Size := 0;
  for Attempt := 1 to 2 do
  begin
    FillMemory(@Start[0], SizeOf(Start), 0);
    if UsbGetDescriptor(Device, UsbDescriptorDevice, @Start[0], Length) and (Start[1] = UsbDescriptorDevice) and
       XhciControlPacketSizeFromDescriptor(Device^.Speed, Start[7], Size) then
      Exit(True);
    if Device^.IsGone then
      Break;
  end;
  Result := False;
end;

{ The port Device is on again reset (a root port, or its hub's). }
function ResetPortAgain(Controller: PEhciController; Hub: PEhciDevice; Port: LongWord; out Speed: LongWord): Boolean;
var
  Decision: TEhciPortDecision;
begin
  Speed := 0;
  if Hub = nil then
  begin
    Result := ResetRootPort(Controller, Port, Decision);
    if Result then
      Speed := UsbSpeedHigh;
  end
  else
    Result := not Hub^.IsGone and ResetUsbHubPortAfterWaking(Hub, Port, Speed) and
      UsbChildSpeedFitsHub(Speed, Hub^.Speed);
end;

{ hub_set_address: SET_ADDRESS, the control endpoint made again with
  it, 10 ms. }
function SetAddress(Controller: PEhciController; Device: PEhciDevice; Address: LongWord): Boolean;
const
  RequestSetAddress = 5;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := EhciControlTransfer(Device, 0, RequestSetAddress, Address, 0, nil, 0);
  if not Result then
    Exit;
  Device^.SlotId := Address;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Controller^.Devices[Address] := Device;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  ReinitializeControlEndpoint(Controller, Device);
  SleepMilliseconds(SetAddressRecoveryMilliseconds);
end;

{ hub_port_init's address and control packet size, in the order
  attempt Attempt takes (Drivers.XhciContexts' hub.c rules): the first
  64 bytes of the device descriptor at address 0, the port reset again,
  SET_ADDRESS; or SET_ADDRESS, then the first 8 bytes. }
function AssignAddress(Controller: PEhciController; Device: PEhciDevice; Attempt: LongWord;
  out Failed: PChar): Boolean;
var
  Size: Word;
  Speed: LongWord;
  Address: LongWord;
begin
  Result := False;
  Failed := 'no address free';
  Address := ChooseAddress(Controller);
  if Address = 0 then
    Exit;
  if XhciReadsDescriptorFirst(Device^.Speed, Attempt) then
  begin
    Failed := 'first 64 bytes of the device descriptor not read';
    if not ReadControlPacketSize(Device, 64, Size) then
      Exit;
    Failed := 'port reset after the first descriptor read failed';
    if not ResetPortAgain(Controller, PEhciDevice(Device^.Parent), DevicePortOf(Device), Speed) or
       (Speed <> Device^.Speed) then
      Exit;
    Failed := 'SET_ADDRESS refused';
    if not SetAddress(Controller, Device, Address) then
      Exit;
  end
  else
  begin
    Failed := 'SET_ADDRESS refused';
    if not SetAddress(Controller, Device, Address) then
      Exit;
    Failed := 'first 8 bytes of the device descriptor not read';
    if not ReadControlPacketSize(Device, 8, Size) then
      Exit;
  end;
  if Size <> Device^.ControlPacketSize then
  begin
    Device^.ControlPacketSize := Size;
    ReinitializeControlEndpoint(Controller, Device);
  end;
  Result := True;
end;

procedure ReportSetUpFailure(Controller: PEhciController; Hub: PEhciDevice; Port, Attempt: LongWord; Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  if Hub = nil then
    WriteUsbRootPortLocation(@Controller^.Host, Port)
  else
    WriteUsbPortLocation(Hub, Port);
  DebugWrite(': setting up the device failed (attempt ');
  DebugWriteDecimal(Attempt + 1);
  DebugWrite(' of ');
  DebugWriteDecimal(XhciSetUpAttempts);
  DebugWrite('): ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

type
  TSetUpOutcome = (SetUpDone, SetUpFailed, SetUpImpossible);

function TrySetUpDevice(Controller: PEhciController; Hub: PEhciDevice; Port, Speed, Attempt: LongWord;
  Place: PPUsbDevice): TSetUpOutcome;
var
  Device: PEhciDevice;
  Failed: PChar;
  PreviousLevel: TPriorityLevel;
begin
  Device := CreateDeviceRecord(Controller, Hub, Port, Speed);
  if Device = nil then
    Exit(SetUpImpossible);
  { Seen by the scan while it has no address. }
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Controller^.SettingUp := Device;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  Failed := nil;
  if AssignAddress(Controller, Device, Attempt, Failed) then
  begin
    Failed := 'device descriptor not read';
    if UsbGetDescriptor(Device, UsbDescriptorDevice, @Device^.DeviceDescriptor[0], 18) then
    begin
      Failed := 'configuration not read or not set';
      if UsbChooseConfiguration(Device) then
        Failed := nil;
    end;
  end;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Controller^.SettingUp := nil;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if Failed <> nil then
  begin
    ReleaseDevice(Controller, Device);
    if Device^.Configuration <> nil then
      FreeKernelMemory(Device^.Configuration);
    FreeKernelMemory(Device);
    ReportSetUpFailure(Controller, Hub, Port, Attempt, Failed);
    Exit(SetUpFailed);
  end;
  WriteUsbDeviceSetUp(Device);
  Place^ := Device;
  NoteUsbDevicesChanged;
  Device^.IsBinding := True;
  BindUsbInterfaces(Device);
  Device^.IsBinding := False;
  Result := SetUpDone;
end;

function SetUpDevice(Controller: PEhciController; Hub: PEhciDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
var
  Attempt: LongWord;
begin
  Result := False;
  for Attempt := 0 to XhciSetUpAttempts - 1 do
  begin
    if Attempt > 0 then
    begin
      SleepMilliseconds(SetUpRetryMilliseconds);
      if Controller^.IsDead or not ResetPortAgain(Controller, Hub, Port, Speed) then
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

function EhciEnumerateHubDevice(Hub: PEhciDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
begin
  Result := not Hub^.IsGone and (Speed <> UsbSpeedSuper) and
    SetUpDevice(PEhciController(Hub^.Controller), Hub, Port, Speed, Place);
end;

{ A hub's fields: what its TT (ehci_tt) and its devices' queue heads
  need. }
function EhciConfigureHub(Device: PEhciDevice; PortCount, ThinkTime: LongWord; IsMultipleTranslator: Boolean): Boolean;
begin
  Device^.HubPortCount := PortCount;
  Device^.HubThinkTime := ThinkTime and 3;
  Device^.HubIsMultipleTranslator := IsMultipleTranslator;
  Result := not Device^.IsGone;
end;

{ --- Taking devices away ---------------------------------------------------------------- }

{ Its transfers fail: every endpoint's waiter is woken, its pipes stop. }
procedure FailDeviceTransfers(Controller: PEhciController; Device: PEhciDevice);
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
begin
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Device^.IsGone := True;
  for Index := 0 to MaximumEndpoints do
    if Device^.Endpoints[Index] <> nil then
    begin
      Device^.Endpoints[Index]^.Handler := nil;
      Device^.Endpoints[Index]^.IsPipe := False;
    end;
  for Index := 0 to MaximumIsochronousStreams - 1 do
    if Device^.Isochronous[Index] <> nil then
      Device^.Isochronous[Index]^.Stream.Streaming := False;
  SignalEvent(Device^.TransferDone);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure ReleaseTranslators(Controller: PEhciController; Device: PEhciDevice);
var
  Index: Integer;
begin
  { The TTs of a hub that went. }
  if Device^.Hub = nil then
    Exit;
  for Index := 0 to MaximumTranslators - 1 do
    if Controller^.Translators[Index].InUse and (Controller^.Translators[Index].HubAddress = Device^.SlotId) then
      Controller^.Translators[Index].InUse := False;
end;

procedure TakeDeviceAway(Controller: PEhciController; Device: PEhciDevice; What: PChar);
begin
  if Device^.IsTakenAway then
    Exit;
  Device^.IsTakenAway := True;
  NoteUsbDevicesChanged;
  if Device^.Hub <> nil then
    TakeUsbHubDevicesAway(Device);
  FailDeviceTransfers(Controller, Device);
  UsbTellDeviceGone(Device, What);
  { Its drivers are done with it: its endpoints go. }
  AcquireMutex(Device^.TransferLock);
  ReleaseDevice(Controller, Device);
  ReleaseMutex(Device^.TransferLock);
  ReleaseTranslators(Controller, Device);
  if Device^.KeepsNodes then
    FreeKeptUsbDeviceRecord(Device);
end;

procedure TakePortDeviceAway(Controller: PEhciController; PortNumber: LongWord; What: PChar);
var
  Device: PEhciDevice;
begin
  Device := Controller^.PortDevices[PortNumber];
  if Device = nil then
    Exit;
  Controller^.PortDevices[PortNumber] := nil;
  TakeDeviceAway(Controller, Device, What);
end;

{ usb_reset_device: the port reset and the device set up again at the
  same address (SET_ADDRESS at address 0, then its configuration), its
  configuration and endpoints kept, their toggles back at DATA0. }
function EhciResetDevice(Device: PEhciDevice): Boolean;
const
  RequestSetAddress = 5;
  RequestSetConfiguration = 9;
var
  Controller: PEhciController;
  Speed: LongWord;
  Index: Integer;
begin
  Controller := PEhciController(Device^.Controller);
  Result := False;
  AcquireMutex(Controller^.Host.PortLock);
  if Device^.IsGone or Device^.IsTakenAway or Controller^.IsDead or Controller^.IsStopped then
  begin
    ReleaseMutex(Controller^.Host.PortLock);
    Exit;
  end;
  if ResetPortAgain(Controller, PEhciDevice(Device^.Parent), DevicePortOf(Device), Speed) and
     (Speed = Device^.Speed) then
  begin
    ReinitializeControlEndpointAt(Controller, Device, 0);
    Result := EhciControlTransfer(Device, 0, RequestSetAddress, Device^.SlotId, 0, nil, 0);
    ReinitializeControlEndpoint(Controller, Device);
    if Result then
    begin
      SleepMilliseconds(SetAddressRecoveryMilliseconds);
      AcquireMutex(Device^.TransferLock);
      for Index := 1 to MaximumEndpoints do
        if (Device^.Endpoints[Index] <> nil) and not Device^.Endpoints[Index]^.Busy then
        begin
          Unlink(Controller, Device^.Endpoints[Index]);
          PointOverlayAtDummy(Device^.Endpoints[Index], True);
          Relink(Controller, Device^.Endpoints[Index]);
        end;
      ReleaseMutex(Device^.TransferLock);
      Result := EhciControlTransfer(Device, 0, RequestSetConfiguration, Device^.ConfigurationValue, 0, nil, 0);
    end;
  end;
  ReleaseMutex(Controller^.Host.PortLock);
  if not Result then
  begin
    Device^.IsGone := True;
    SignalEvent(Controller^.PortsChanged);
  end;
end;

{ --- The port watcher ----------------------------------------------------------------- }

procedure SetUpPluggedDevice(Controller: PEhciController; PortNumber: LongWord);
var
  Decision: TEhciPortDecision;
begin
  if not DebounceRootPort(Controller, PortNumber) then
    Exit;
  if not ResetRootPort(Controller, PortNumber, Decision) then
  begin
    case Decision of
      EhciPortToCompanion:
        begin
          Controller^.PortCompanion[PortNumber] := True;
          if ((Controller^.StructuralParameters shr 12) and $F) <> 0 then
            ReportPort(Controller, PortNumber,
              ': a low or full speed device, handed to the companion controller (not driven here)')
          else
            ReportPort(Controller, PortNumber,
              ': a low or full speed device, and no companion controller to hand it to');
        end;
      EhciPortKeep:
        begin
          Controller^.PortFailed[PortNumber] := True;
          ReportPort(Controller, PortNumber, ': the port could not be reset (enabled)');
        end;
    end;
    Exit;
  end;
  ReportPort(Controller, PortNumber, ': device plugged in');
  if not SetUpDevice(Controller, nil, PortNumber, UsbSpeedHigh, @Controller^.PortDevices[PortNumber]) then
  begin
    Controller^.PortFailed[PortNumber] := True;
    ReportPort(Controller, PortNumber, ': the device could not be set up');
  end;
end;

{ A root port's changes (ehci-hub.c's GetPortStatus with hub.c's
  port_event): an over-current, a device gone, one replaced, a new one. }
procedure CheckPort(Controller: PEhciController; PortNumber: LongWord);
var
  Status: LongWord;
  Device: PEhciDevice;
begin
  Status := ReadPort(Controller, PortNumber);
  if Status = ControllerGoneValue then
    Exit;
  { A port the companion owns says nothing here; once its device goes
    the companion gives it back (PORT_OWNER clears on disconnect). }
  if (Status and PortOwner) <> 0 then
    Exit;
  ClearPortChanges(Controller, PortNumber, Status);
  if ((Status and PortOverCurrentChange) <> 0) and ((Status and PortOverCurrent) <> 0) then
    ReportPort(Controller, PortNumber, ': over-current');
  Device := Controller^.PortDevices[PortNumber];
  if (Status and PortConnect) = 0 then
  begin
    Controller^.PortFailed[PortNumber] := False;
    Controller^.PortCompanion[PortNumber] := False;
    if Device <> nil then
      TakePortDeviceAway(Controller, PortNumber, ': device unplugged');
    Exit;
  end;
  { A suspended device's remote wakeup: the controller drives resume
    signaling on its port (PORT_RESUME). Its resume is asked
    (usb_remote_wakeup); the runtime power thread finishes the port's
    resume. }
  if (Device <> nil) and Device^.PortSuspended and ((Status and PortResume) <> 0) and not Device^.IsGone and
     (Device^.Node <> nil) then
  begin
    ReportPort(Controller, PortNumber, ': remote wakeup');
    RequestDevicePowerResume(Device^.Node);
    Exit;
  end;
  if Device <> nil then
  begin
    if Device^.EnumerateAgain and not Device^.IsGone then
    begin
      TakePortDeviceAway(Controller, PortNumber, ': device taken away to be set up again (a better driver wants it)');
      SetUpPluggedDevice(Controller, PortNumber);
    end
    else if Device^.IsGone then
    begin
      TakePortDeviceAway(Controller, PortNumber, ': device failed, taken away');
      Controller^.PortFailed[PortNumber] := True;
    end
    else if ((Status and PortConnectChange) <> 0) or ((Status and PortEnable) = 0) then
    begin
      TakePortDeviceAway(Controller, PortNumber,
        ': device taken away (its connection changed, or its port was disabled)');
      Controller^.PortFailed[PortNumber] := False;
      SetUpPluggedDevice(Controller, PortNumber);
    end;
    Exit;
  end;
  if (Status and PortConnectChange) <> 0 then
    Controller^.PortFailed[PortNumber] := False;
  if not Controller^.PortFailed[PortNumber] and not Controller^.PortCompanion[PortNumber] then
    SetUpPluggedDevice(Controller, PortNumber);
end;

{ The controller died (all ones, a host system error): every device
  taken away, once. }
procedure HandleDeadController(Controller: PEhciController);
var
  PortNumber: LongWord;
begin
  if Controller^.IsDeathHandled then
    Exit;
  Controller^.IsDeathHandled := True;
  ReportController(Controller, 'it stopped working (a host system error, or gone): its devices are taken away');
  for PortNumber := 1 to Controller^.PortCount do
    TakePortDeviceAway(Controller, PortNumber, ': device taken away (its controller died)');
end;

procedure CheckPorts(Controller: PEhciController);
var
  PortNumber: LongWord;
  Held: Boolean;
begin
  { Suspended at runtime: its registers are left alone; a change on a
    port wakes it through its PCI function's PME, which resumes it. }
  if Controller^.IsSuspended then
    Exit;
  { Kept up while its ports are looked at (hub_event's hold on the root
    hub), if it is up now. }
  Held := False;
  if Controller^.Host.Node <> nil then
  begin
    if not HoldDevicePowerIfActive(Controller^.Host.Node) then
      Exit;
    Held := True;
  end;
  AcquireMutex(Controller^.Host.PortLock);
  if Controller^.IsDead then
    HandleDeadController(Controller)
  else if not Controller^.IsStopped and not Controller^.IsAsleep and not Controller^.IsSuspended then
  begin
    RecoverPipes(Controller);
    for PortNumber := 1 to Controller^.PortCount do
      CheckPort(Controller, PortNumber);
    for PortNumber := 1 to Controller^.PortCount do
      if Controller^.PortDevices[PortNumber] <> nil then
        CheckUsbHubTree(Controller^.PortDevices[PortNumber]);
    RemoveDetachedUsbNodes(Controller^.Host.Node);
  end;
  ReleaseMutex(Controller^.Host.PortLock);
  if Held then
    ReleaseDevicePowerIdle(Controller^.Host.Node);
end;

procedure RunPortWatcher(Context: Pointer);
var
  Controller: PEhciController;
  Interval: LongWord;
  Waited: LongWord;
begin
  Controller := PEhciController(Context);
  { A polled controller's schedules are scanned every 10 ms (its pipes'
    reports), its ports every second. }
  Interval := PortWatchIntervalMilliseconds;
  if not Controller^.UsesInterrupts then
    Interval := TransferLookMilliseconds;
  Waited := 0;
  while not Controller^.WatcherStopping do
  begin
    if WaitForEventWithOptions(Controller^.PortsChanged, Interval, False) = WaitSignaled then
      Waited := PortWatchIntervalMilliseconds
    else
      Inc(Waited, Interval);
    if Controller^.WatcherStopping then
      Break;
    if not Controller^.UsesInterrupts and not Controller^.IsSuspended and not Controller^.IsAsleep then
    begin
      AtomicOr(Controller^.PendingStatus, ReadStatus(Controller) and EhciInterruptMask);
      Write32(Controller^.Operational, EhciStatus, LongWord(Controller^.PendingStatus) and EhciInterruptMask);
      QueueDeferredCall(Controller^.ScanCall);
    end;
    if Waited >= PortWatchIntervalMilliseconds then
    begin
      Waited := 0;
      CheckPorts(Controller);
    end;
  end;
  SignalEvent(Controller^.WatcherEnded);
end;

function StartPortWatcher(Controller: PEhciController): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  if Controller^.HasWatcher then
    Exit(True);
  Controller^.WatcherStopping := False;
  ResetEvent(Controller^.WatcherEnded);
  if Controller^.Host.Node <> nil then
    PreviousOwner := EnterLedgerOwner(Controller^.Host.Node^.Id)
  else
    PreviousOwner := EnterLedgerOwner(CurrentLedgerOwner);
  Controller^.HasWatcher := CreateSystemThread(@RunPortWatcher, Controller, PortWatcherPriority, 'EhciPorts',
    False) <> nil;
  LeaveLedgerOwner(PreviousOwner);
  Result := Controller^.HasWatcher;
  if not Result then
    ReportController(Controller, 'its port watcher thread could not be made: plugging in is not noticed');
end;

function EndPortWatcher(Controller: PEhciController): Boolean;
begin
  if not Controller^.HasWatcher then
    Exit(True);
  Controller^.WatcherStopping := True;
  SignalEvent(Controller^.PortsChanged);
  Result := WaitForEventWithOptions(Controller^.WatcherEnded, WatcherEndMilliseconds, False) = WaitSignaled;
  if Result then
    Controller^.HasWatcher := False;
end;

{ --- Starting a controller -------------------------------------------------------------- }

{ pci-quirks.c's ehci_bios_handoff on every legacy support capability
  (quirk_usb_disable_ehci walks at most 64 of the extended capability
  list), then the controller halted with its interrupts off and its
  status cleared. }
procedure TakeOverFromFirmware(Controller: PEhciController);
var
  Pci: PPciDevice;
  Offset: LongWord;
  Capability: LongWord;
  Count: Integer;
  Waited: Integer;
  Tried: Boolean;
  Command: LongWord;
begin
  Pci := Controller^.Host.Pci;
  Offset := (Controller^.CapabilityParameters shr 8) and $FF;
  Count := 64;
  while (Offset <> 0) and (Count > 0) do
  begin
    Capability := PciRead32(Pci, Offset);
    if (Capability and $FF) = LegacySupportCapability then
    begin
      Tried := False;
      if (Capability and LegacyBiosOwned) <> 0 then
        PciWrite8(Pci, Offset + 3, 1);
      Waited := 0;
      while ((Capability and LegacyBiosOwned) <> 0) and (Waited < HandoffMilliseconds) do
      begin
        Tried := True;
        SleepMilliseconds(10);
        Inc(Waited, 10);
        Capability := PciRead32(Pci, Offset);
      end;
      if (Capability and LegacyBiosOwned) <> 0 then
      begin
        ReportController(Controller, 'the firmware did not let go of it (its handoff failed): taken anyway');
        PciWrite8(Pci, Offset + 2, 0);
      end;
      PciWrite32(Pci, Offset + LegacyControlStatus, 0);
      if Tried then
        Write32(Controller^.Operational, EhciConfiguredFlag, 0);
    end;
    if Capability = $FFFFFFFF then
      Break;
    Offset := (Capability shr 8) and $FF;
    Dec(Count);
  end;
  { Halt it if it runs. }
  Command := Read32(Controller^.Operational, EhciCommand);
  if (Command and CmdRun) <> 0 then
  begin
    Write32(Controller^.Operational, EhciCommand, Command and not CmdRun);
    Handshake(Controller, EhciStatus, StsHalted, StsHalted, HaltMilliseconds);
  end;
  Write32(Controller^.Operational, EhciInterruptEnable, 0);
  Write32(Controller^.Operational, EhciStatus, $3F);
end;

{ ehci_halt: interrupts off, run and the doorbell cleared, halted within
  16 microframes. }
function HaltController(Controller: PEhciController): Boolean;
begin
  Write32(Controller^.Operational, EhciInterruptEnable, 0);
  Controller^.Command := Controller^.Command and not (CmdRun or CmdAsyncAdvanceDoorbell);
  Write32(Controller^.Operational, EhciCommand,
    Read32(Controller^.Operational, EhciCommand) and not (CmdRun or CmdAsyncAdvanceDoorbell));
  Result := Handshake(Controller, EhciStatus, StsHalted, StsHalted, HaltMilliseconds);
end;

{ ehci_reset: CMD_RESET, up to 250 ms. }
function ResetController(Controller: PEhciController): Boolean;
begin
  Write32(Controller^.Operational, EhciCommand, Read32(Controller^.Operational, EhciCommand) or CmdReset);
  Result := Handshake(Controller, EhciCommand, CmdReset, 0, ResetMilliseconds);
end;

{ ehci_mem_init's and ehci_init's schedules: the frame list (every
  entry the end, or the dummy queue head), the async ring's head. }
function MakeSchedules(Controller: PEhciController): Boolean;
var
  Frame: LongWord;
  Head: PEhciEndpoint;
  Stop: Integer;
begin
  Result := False;
  Controller^.FrameListSize := DefaultFrameListSize;
  if (Controller^.CapabilityParameters and HccProgrammableFrameList) <> 0 then
    case TuneFrameListSize of
      0: Controller^.FrameListSize := 1024;
      1: Controller^.FrameListSize := 512;
      2: Controller^.FrameListSize := 256;
    end;
  if not AllocateDmaBuffer(Controller^.Host.Dma, 4096, DmaShared, Controller^.FrameListDma) then
    Exit;
  Controller^.FrameList := PLongWord(Controller^.FrameListDma.Address);
  Controller^.Shadow := AllocateZeroedKernelMemory(Controller^.FrameListSize * SizeOf(Pointer));
  if Controller^.Shadow = nil then
    Exit;
  Controller^.IsoShadow := AllocateZeroedKernelMemory(Controller^.FrameListSize * SizeOf(Pointer));
  if Controller^.IsoShadow = nil then
    Exit;
  { The async ring's head: linked to itself, H set, halted, its dummy
    the stop for short reads (hw_alt_next of their qTDs). }
  Head := @Controller^.AsyncHead;
  if not AllocateEndpointPage(Controller, Head, QhHead, 0) then
    Exit;
  Stop := Head^.Dummy;
  Controller^.StopQtdBus := QtdBus(Head, Stop);
  Head^.QueueHead[0] := Head^.QueueHeadBus or EhciTypeQh;
  Head^.QueueHead[4] := EhciListEnd;
  Head^.QueueHead[5] := Controller^.StopQtdBus;
  Head^.QueueHead[6] := QtdHalted;
  Head^.Linked := True;
  if Controller^.UsesDummyQueueHead then
  begin
    if not AllocateEndpointPage(Controller, @Controller^.DummyQueueHead, 0, 0) then
      Exit;
    Controller^.DummyQueueHead.QueueHead[0] := EhciListEnd;
    Controller^.DummyQueueHead.QueueHead[4] := EhciListEnd;
    Controller^.DummyQueueHead.QueueHead[5] := EhciListEnd;
  end;
  for Frame := 0 to Controller^.FrameListSize - 1 do { unsigned-loop: the frame list has 256, 512 or 1024 entries }
    Controller^.FrameList[Frame] := EmptyFrameEntry(Controller);
  SetUpIsoSchedule(Controller);
  Result := True;
end;

procedure FreeSchedules(Controller: PEhciController);
begin
  FreeDmaBuffer(Controller^.FrameListDma);
  Controller^.FrameList := nil;
  if Controller^.Shadow <> nil then
    FreeKernelMemory(Controller^.Shadow);
  Controller^.Shadow := nil;
  if Controller^.IsoShadow <> nil then
    FreeKernelMemory(Controller^.IsoShadow);
  Controller^.IsoShadow := nil;
  FreeDmaBuffer(Controller^.AsyncHead.PageDma);
  FreeDmaBuffer(Controller^.DummyQueueHead.PageDma);
end;

{ ehci_init's USBCMD: the interrupt threshold (1 microframe), per-port
  change events if it has them, the frame list size. Park mode stays
  off (the park parameter's default). }
procedure ChooseCommand(Controller: PEhciController; AllowPerPortChange: Boolean);
var
  Command: LongWord;
begin
  Command := LongWord(1) shl 16;
  if AllowPerPortChange and ((Controller^.CapabilityParameters and HccPerPortChangeEvent) <> 0) then
    Command := Command or CmdPerPortChangeEnable;
  if (Controller^.CapabilityParameters and HccProgrammableFrameList) <> 0 then
  begin
    Command := Command and not (LongWord(3) shl 2);
    Command := Command or (LongWord(TuneFrameListSize) shl 2);
  end;
  Controller^.Command := Command;
end;

{ ehci_run, and the async schedule on (Linux turns it on with the first
  queue head and off when idle; here it stays on). }
function RunController(Controller: PEhciController): Boolean;
begin
  Write32(Controller^.Operational, EhciFrameList, LongWord(Controller^.FrameListDma.DeviceAddress));
  Write32(Controller^.Operational, EhciAsyncNext, Controller^.AsyncHead.QueueHeadBus);
  if (Controller^.CapabilityParameters and Hcc64BitAddress) <> 0 then
    Write32(Controller^.Operational, EhciSegment, 0);
  Controller^.Command := Controller^.Command and not (CmdLightReset or CmdAsyncAdvanceDoorbell or CmdPeriodicEnable or
    CmdAsyncEnable or CmdReset);
  Controller^.Command := Controller^.Command or CmdRun;
  Write32(Controller^.Operational, EhciCommand, Controller^.Command);
  { Every port routed here. }
  Write32(Controller^.Operational, EhciConfiguredFlag, FlagConfigured);
  Read32(Controller^.Operational, EhciCommand);
  SleepMilliseconds(5);
  if Controller^.IsAspeed then
    Result := Handshake(Controller, EhciCommand, CmdRun, CmdRun, RunMilliseconds)
  else
    Result := Handshake(Controller, EhciStatus, StsHalted, 0, RunMilliseconds);
  if not Result then
    Exit;
  Controller^.Command := Controller^.Command or CmdAsyncEnable;
  Write32(Controller^.Operational, EhciCommand, Controller^.Command);
  Handshake(Controller, EhciStatus, StsAsyncStatus, StsAsyncStatus, HaltMilliseconds);
end;

{ ehci-pci.c's vendor quirks, before and after setup. False: a
  controller not to be used. }
function ApplyPciQuirks(Controller: PEhciController; out AllowPerPortChange: Boolean): Boolean;
const
  VendorNvidia = $10DE;
  VendorAmd = $1022;
  VendorAti = $1002;
  VendorVia = $1106;
  VendorGenesys = $17A0;
  VendorStMicro = $104A;
  VendorHuawei = $19E5;
  VendorAspeed = $1A03;
  VendorIntel = $8086;
  VendorNetmos = $9710;
  VendorZhaoxin = $1D17;
  { Intel Quark X1000's I/O threshold, at HOSTPC (operational 84h). }
  QuarkX1000 = $0939;
  QuarkThresholdRegister = $84;
  QuarkMaximumThreshold = $007F007F;
var
  Pci: PPciDevice;
  Value: Byte;
  Expected: LongWord;
begin
  Result := True;
  AllowPerPortChange := True;
  Pci := Controller^.Host.Pci;
  case Pci^.VendorId of
    VendorNvidia:
      case Pci^.DeviceId of
        { MCP04, CK804, CK8, CK8S: no queue head above 2 GB. }
        $003C, $005B, $00D8, $00E8:
          LimitDmaBusAddresses(Controller^.Host.Dma, QWord($80000000));
        { MCP89: no per-port change events. }
        $0D9D:
          AllowPerPortChange := False;
        { NForce2 before revision A4: no selective suspend. }
        $0068:
          if Pci^.Revision < $A4 then
            Controller^.NoSelectiveSuspend := True;
      end;
    VendorAmd:
      begin
        { The PLL held while isochronous transfers run. }
        if UsbAmdQuirkPllCheck then
          Controller^.AmdPllFix := True;
        if Pci^.DeviceId = $7463 then
        begin
          ReportController(Controller, 'an AMD8111, which does not work (AMD errata): not used');
          Exit(False);
        end;
        if Pci^.DeviceId = $7808 then
          Controller^.UsesDummyQueueHead := True;
      end;
    VendorAti:
      begin
        if UsbAmdQuirkPllCheck then
          Controller^.AmdPllFix := True;
        if Pci^.DeviceId = $4396 then
          Controller^.UsesDummyQueueHead := True;
        { SB600 and early SB700: devices stop answering unless bit 3 of
          53h is set (the USB freeze workaround). }
        if ((Pci^.DeviceId = $4386) or (Pci^.DeviceId = $4396)) and UsbAmdHangSymptomQuirk then
        begin
          ReportController(Controller, 'applying the AMD SB600/SB700 USB freeze workaround');
          PciWrite8(Pci, $53, PciRead8(Pci, $53) or (1 shl 3));
        end;
      end;
    VendorNetmos:
      { MosChip's frame index. }
      Controller^.FrameIndexBug := True;
    VendorHuawei:
      { Kunpeng920's Synopsys controller: the async list pointer given
        again after each async advance. }
      if Pci^.DeviceId = $A239 then
        Controller^.HasSynopsysBug := True;
    VendorZhaoxin:
      if (Pci^.DeviceId = $3104) and ((Pci^.Revision and $F0) = $90) then
        Controller^.ZhaoxinWakeupClear := True;
    VendorIntel:
      { ehci_pci_reinit: Quark X1000's I/O threshold at its most. }
      if Pci^.DeviceId = QuarkX1000 then
        Write32(Controller^.Operational, QuarkThresholdRegister, QuarkMaximumThreshold);
    VendorAspeed:
      if Pci^.DeviceId = $2603 then
        Controller^.IsAspeed := True;
    VendorVia:
      { VT6212: the conventional 10 us sleep time, not 1 us. }
      if (Pci^.DeviceId = $3104) and ((Pci^.Revision and $F0) = $60) then
      begin
        Value := PciRead8(Pci, $4B);
        if (Value and $20) = 0 then
          PciWrite8(Pci, $4B, Value or $20);
      end;
  end;
  { The Genesys GL880S's port count (its companions' ports). }
  Expected := ((Controller^.StructuralParameters shr 12) and $F) * ((Controller^.StructuralParameters shr 8) and $F);
  Expected := Expected and $F;
  if (Expected <> 0) and ((Controller^.StructuralParameters and $F) > Expected) and (Pci^.VendorId = VendorGenesys) then
    Controller^.StructuralParameters := Expected or (Controller^.StructuralParameters and not LongWord($F));
  { The serial bus release number (PCI 60h). }
  Controller^.SerialBusRelease := $20;
  if not (((Pci^.VendorId = VendorStMicro) and (Pci^.DeviceId = $CC00)) or
          ((Pci^.VendorId = VendorHuawei) and (Pci^.DeviceId = $A239))) then
    Controller^.SerialBusRelease := PciRead8(Pci, $60);
end;

procedure WriteStartLine(Controller: PEhciController);
begin
  DebugBeginMessage;
  DebugWriteTag('ehci');
  DebugWrite('Controller ');
  WriteControllerName(Controller);
  DebugWrite(': USB ');
  DebugWriteHex((Controller^.SerialBusRelease shr 4) and $F, 1);
  DebugWrite('.');
  DebugWriteHex(Controller^.SerialBusRelease and $F, 1);
  DebugWrite(' started, EHCI ');
  DebugWriteHex(Controller^.InterfaceVersion shr 8, 1);
  DebugWrite('.');
  DebugWriteHex(Controller^.InterfaceVersion and $FF, 2);
  DebugWrite(', ');
  DebugWriteDecimal(Controller^.PortCount);
  DebugWrite(' ports');
  if ((Controller^.StructuralParameters shr 12) and $F) <> 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal((Controller^.StructuralParameters shr 12) and $F);
    DebugWrite(' companion controllers');
  end;
  DebugWrite(', ');
  DebugWriteDecimal(Controller^.FrameListSize);
  DebugWrite('-frame schedule');
  if Controller^.UsesDummyQueueHead then
    DebugWrite(', dummy queue head (AMD SB700/SB800)');
  if not Controller^.UsesInterrupts then
    DebugWrite(', polled')
  else if Controller^.InterruptIsLine then
    DebugWrite(', line interrupt')
  else
    DebugWrite(', message interrupt');
  DebugWriteLine('');
  DebugEndMessage;
end;

function ConnectControllerInterrupt(Controller: PEhciController): Boolean;
begin
  Controller^.InterruptIsLine := False;
  Result := ConnectPciInterrupt(Controller^.Host.Pci, @HandleEhciInterrupt, Controller) <> PciInterruptNone;
  if not Result then
  begin
    Result := ConnectPciLineInterrupt(Controller^.Host.Pci, @HandleEhciInterrupt, Controller);
    Controller^.InterruptIsLine := Result;
  end;
end;

procedure DisconnectControllerInterrupt(Controller: PEhciController);
begin
  if Controller^.InterruptConnected then
  begin
    DisconnectPciInterrupt(Controller^.Host.Pci, @HandleEhciInterrupt, Controller);
    Controller^.InterruptConnected := False;
  end;
  Controller^.UsesInterrupts := False;
  CancelDeferredCall(Controller^.ScanCall);
end;

{ The ports with switches get power (ehci_port_power), then a moment
  for their devices to connect. }
procedure PowerPorts(Controller: PEhciController);
var
  PortNumber: LongWord;
  Status: LongWord;
begin
  if (Controller^.StructuralParameters and HcsPortPowerControl) = 0 then
    Exit;
  for PortNumber := 1 to Controller^.PortCount do
  begin
    Status := ReadPort(Controller, PortNumber);
    if (Status and PortPower) = 0 then
      WritePort(Controller, PortNumber, Status or PortPower);
  end;
  SleepMilliseconds(PortPowerMilliseconds);
end;

procedure SuspendEhciForSleep(Context: Pointer); forward;
procedure ResumeEhciAfterSleep(Context: Pointer); forward;

function StartController(Controller: PEhciController): Boolean;
var
  AllowPerPortChange: Boolean;
begin
  Result := False;
  if Controller^.Host.Number = 0 then
    Controller^.Host.Number := NewUsbControllerNumber;
  Controller^.Operational := Controller^.Capabilities + PByte(Controller^.Capabilities)[EhciCapabilityLength];
  Controller^.InterfaceVersion := PWord(Controller^.Capabilities + EhciInterfaceVersion)^;
  Controller^.StructuralParameters := Read32(Controller^.Capabilities, EhciStructuralParameters);
  Controller^.CapabilityParameters := Read32(Controller^.Capabilities, EhciCapabilityParameters);
  if Controller^.StructuralParameters = ControllerGoneValue then
    Exit;
  TakeOverFromFirmware(Controller);
  if not ApplyPciQuirks(Controller, AllowPerPortChange) then
    Exit;
  Controller^.PortCount := Controller^.StructuralParameters and $F;
  if Controller^.PortCount > MaximumPorts then
    Controller^.PortCount := MaximumPorts;
  { Linux never gives an EHCI 64-bit DMA: every structure and buffer
    below 4 GB, segment 0. A qTD's buffer may not cross 4 KiB (each
    buffer pointer is a page). }
  LimitDmaBusAddresses(Controller^.Host.Dma, QWord($100000000));
  ChooseCommand(Controller, AllowPerPortChange);
  if not MakeSchedules(Controller) then
  begin
    ReportController(Controller, 'no memory for its schedules');
    Exit;
  end;
  if not HaltController(Controller) then
  begin
    ReportController(Controller, 'it does not halt');
    Exit;
  end;
  if not ResetController(Controller) then
  begin
    ReportController(Controller, 'it does not reset');
    Exit;
  end;
  InitializeSpinLock(Controller^.Lock);
  InitializeDeferredCall(Controller^.ScanCall, @ScanSchedules, Controller);
  Controller^.UsesInterrupts := ConnectControllerInterrupt(Controller);
  Controller^.InterruptConnected := Controller^.UsesInterrupts;
  if not RunController(Controller) then
  begin
    ReportController(Controller, 'it refused to start (still halted)');
    DisconnectControllerInterrupt(Controller);
    Exit;
  end;
  Write32(Controller^.Operational, EhciInterruptEnable, EhciInterruptMask);
  Controller^.Host.IsRunning := True;
  Controller^.IsStopped := False;
  Controller^.IsSuspended := False;
  Controller^.IsAsleep := False;
  if not Controller^.PowerHandlerRegistered then
  begin
    RegisterPowerHandler('EHCI', PowerStageBuses, @SuspendEhciForSleep, @ResumeEhciAfterSleep, Controller);
    Controller^.PowerHandlerRegistered := True;
  end;
  WriteStartLine(Controller);
  PowerPorts(Controller);
  SleepMilliseconds(PortSettleMilliseconds);
  { What is plugged in now is set up by the port watcher; until threads
    may run, here. }
  if UsbPortWatchersMayRun then
    StartPortWatcher(Controller)
  else
    CheckPorts(Controller);
  Result := True;
end;

function StopController(Controller: PEhciController): Boolean;
var
  PortNumber: LongWord;
  Address: Integer;
begin
  if not EndPortWatcher(Controller) then
  begin
    ReportController(Controller, 'its port watcher did not end in time: not stopped');
    Exit(False);
  end;
  AcquireMutex(Controller^.Host.PortLock);
  for Address := 1 to MaximumAddresses do
    if Controller^.Devices[Address] <> nil then
      Controller^.Devices[Address]^.KeepsNodes := True;
  for PortNumber := 1 to Controller^.PortCount do
    TakePortDeviceAway(Controller, PortNumber, ': device taken away (its controller stops)');
  Controller^.IsStopped := True;
  Controller^.Host.IsRunning := False;
  ReleaseMutex(Controller^.Host.PortLock);
  if not Controller^.Host.Pci^.Removed then
  begin
    HaltController(Controller);
    { The ports back to the companions (CONFIGFLAG 0), as ehci_shutdown
      leaves them for the firmware. }
    Write32(Controller^.Operational, EhciConfiguredFlag, 0);
  end;
  DisconnectControllerInterrupt(Controller);
  Result := True;
end;

{ --- Power ------------------------------------------------------------------------------ }

const
  PortWakeBits = PortWakeConnect or PortWakeDisconnect or PortWakeOverCurrent;
  { ehci_hub_control's resume end (PORT_RESUME cleared within 2 ms), a
    remote wakeup's resume signaling (20 ms), Bugzilla #8190's wait for
    a port status that is wrong right after the run (8 ms). }
  ResumeEndMilliseconds = 2;
  RemoteWakeResumeMilliseconds = 20;
  WrongPortStatusMilliseconds = 8;
  { next_statechange: 10 ms after a bus suspend, 5 ms after a resume;
    the waits before the next (msleep(5) in bus suspend and resume,
    msleep(100) in ehci_resume). }
  SuspendStateChangeMilliseconds = 10;
  ResumeStateChangeMilliseconds = 5;
  StateChangeWaitMilliseconds = 5;
  ControllerResumeWaitMilliseconds = 100;
  { usleep_range(5000, 5500): the bus to full speed idle before the
    halt, with wake on disconnect. }
  FullSpeedIdleMilliseconds = 5;
  { The quiesced schedules' status bits (16 microframes). }
  QuiesceMilliseconds = 2;
  PowerPortLockMilliseconds = 2000;
  { Root port link states in xHCI's numbers (UsbRootPortLinkState). }
  LinkStateU0 = 0;
  LinkStateU3 = 3;
  LinkStateResume = 15;
  RequestSetFeature = 3;
  RequestClearFeature = 1;
  FeatureDeviceRemoteWakeup = 1;
  AttributeRemoteWakeup = $20;

procedure ReportControllerPower(Controller: PEhciController; What: PChar);
begin
  ReportController(Controller, What);
end;

{ ehci_hub_control's SetPortFeature(USB_PORT_FEAT_SUSPEND) on a root
  port: wake on disconnect and over-current, not on connect. Refused
  (busy) where Linux's no_selective_suspend answers without suspending. }
function EhciSuspendRootPort(Device: PEhciDevice): Boolean;
var
  Controller: PEhciController;
  PortNumber: LongWord;
  Status: LongWord;
begin
  Controller := PEhciController(Device^.Controller);
  PortNumber := Device^.PortNumber;
  if Controller^.IsDead or Controller^.IsSuspended or Device^.IsGone or (Device^.Parent <> nil) or
     Controller^.NoSelectiveSuspend then
    Exit(False);
  Status := ReadPort(Controller, PortNumber);
  if (Status = ControllerGoneValue) or ((Status and PortOwner) <> 0) then
    Exit(False);
  Status := Status and not PortWriteClearBits;
  if ((Status and PortEnable) = 0) or ((Status and PortReset) <> 0) then
    Exit(False);
  Status := (Status and not PortWakeConnect) or PortWakeDisconnect or PortWakeOverCurrent;
  WritePort(Controller, PortNumber, Status or PortSuspend);
  Result := True;
end;

{ ClearPortFeature(USB_PORT_FEAT_SUSPEND) and the GetPortStatus that
  ends the resume: resume signaling for USB_RESUME_TIMEOUT (a remote
  wakeup's, the controller's own, 20 ms), PORT_SUSPEND and PORT_RESUME
  cleared, then TRSMRCY. True with the port enabled, connected and not
  suspended. }
function EhciResumeRootPort(Device: PEhciDevice): Boolean;
var
  Controller: PEhciController;
  PortNumber: LongWord;
  Status: LongWord;
begin
  Controller := PEhciController(Device^.Controller);
  PortNumber := Device^.PortNumber;
  if Controller^.IsDead or Controller^.IsSuspended or Device^.IsGone or (Device^.Parent <> nil) then
    Exit(False);
  Status := ReadPort(Controller, PortNumber);
  if (Status = ControllerGoneValue) or ((Status and PortReset) <> 0) then
    Exit(False);
  Status := Status and not PortWriteClearBits;
  if (Status and PortSuspend) <> 0 then
  begin
    if (Status and PortResume) = 0 then
    begin
      if (Status and PortEnable) = 0 then
        Exit(False);
      WritePort(Controller, PortNumber, (Status and not PortWakeBits) or PortResume);
      SleepMilliseconds(UsbResumeTimeoutMilliseconds);
    end
    else
      SleepMilliseconds(RemoteWakeResumeMilliseconds);
    Status := ReadPort(Controller, PortNumber) and not PortWriteClearBits;
    WritePort(Controller, PortNumber, Status and not (PortSuspend or PortResume));
    if not Handshake(Controller, PortRegister(PortNumber), PortResume, 0, ResumeEndMilliseconds) then
    begin
      ReportPort(Controller, PortNumber, ': the port resume did not end');
      Exit(False);
    end;
  end;
  SleepMilliseconds(UsbResumeRecoveryMilliseconds);
  Status := ReadPort(Controller, PortNumber);
  Result := (Status <> ControllerGoneValue) and ((Status and PortConnect) <> 0) and ((Status and PortEnable) <> 0) and
    ((Status and PortSuspend) = 0);
end;

function EhciRootPortLinkState(Device: PEhciDevice): LongWord;
var
  Controller: PEhciController;
  Status: LongWord;
begin
  Controller := PEhciController(Device^.Controller);
  if (Device^.Parent <> nil) or Controller^.IsSuspended or Controller^.IsDead then
    Exit($FF);
  Status := ReadPort(Controller, Device^.PortNumber);
  if Status = ControllerGoneValue then
    Exit($FF);
  if (Status and PortSuspend) = 0 then
    Result := LinkStateU0
  else if (Status and PortResume) <> 0 then
    Result := LinkStateResume
  else
    Result := LinkStateU3;
end;

{ ehci_quiesce: the schedules' enables taken effect, then both off. }
procedure QuiesceSchedules(Controller: PEhciController);
var
  Expected: LongWord;
begin
  Expected := (Controller^.Command shl 10) and (StsAsyncStatus or StsPeriodicStatus);
  Handshake(Controller, EhciStatus, StsAsyncStatus or StsPeriodicStatus, Expected, QuiesceMilliseconds);
  Controller^.Command := Controller^.Command and not (CmdAsyncEnable or CmdPeriodicEnable);
  Write32(Controller^.Operational, EhciCommand, Controller^.Command);
  Handshake(Controller, EhciStatus, StsAsyncStatus or StsPeriodicStatus, 0, QuiesceMilliseconds);
end;

procedure WaitForStateChange(Controller: PEhciController; Milliseconds: LongWord);
begin
  if ClockTickCount < Controller^.NextStateChange then
    SleepMilliseconds(Milliseconds);
end;

{ ehci_bus_suspend: the schedules stopped, every enabled port the
  controller owns suspended (EHCI has no bus-wide suspend), each port's
  wake bits set for remote wakeup (connect where empty, disconnect
  where connected, over-current), the controller halted, its interrupts
  left for remote wakeup. False (busy) if a port is in the middle of a
  resume. Caller holds the port lock. }
function SuspendRootHub(Controller: PEhciController; RemoteWakeup: Boolean): Boolean;
var
  PortNumber: LongWord;
  Before: LongWord;
  After: LongWord;
  IdleDelay: Boolean;
  Mask: LongWord;
begin
  WaitForStateChange(Controller, StateChangeWaitMilliseconds);
  if RemoteWakeup then
    for PortNumber := 1 to Controller^.PortCount do
      if (ReadPort(Controller, PortNumber) and (PortResume or PortOwner)) = PortResume then
        Exit(False);
  QuiesceSchedules(Controller);
  Controller^.BusSuspended := 0;
  IdleDelay := False;
  for PortNumber := Controller^.PortCount downto 1 do
  begin
    Before := ReadPort(Controller, PortNumber) and not PortWriteClearBits;
    After := Before and not PortWakeBits;
    if (Before and PortOwner) = 0 then
      if ((Before and PortEnable) <> 0) and ((Before and PortSuspend) = 0) then
      begin
        After := After or PortSuspend;
        Controller^.BusSuspended := Controller^.BusSuspended or (LongWord(1) shl (PortNumber - 1));
      end;
    if RemoteWakeup then
    begin
      if (Before and PortConnect) <> 0 then
        After := After or PortWakeOverCurrent or PortWakeDisconnect
      else
        After := After or PortWakeOverCurrent or PortWakeConnect;
    end;
    if Before <> After then
    begin
      { Wake on disconnect may wake falsely until the bus is in full
        speed idle (every EHCI port is high speed to ehci_port_speed). }
      if (After and PortWakeDisconnect) <> 0 then
        IdleDelay := True;
      WritePort(Controller, PortNumber, After);
    end;
  end;
  if IdleDelay then
    SleepMilliseconds(FullSpeedIdleMilliseconds);
  { Some devices need a microframe or more (udelay(150)). }
  if Controller^.BusSuspended <> 0 then
    SleepMilliseconds(1);
  HaltController(Controller);
  { Some Synopsys controllers leave IAA on. }
  Write32(Controller^.Operational, EhciStatus, StsAsyncAdvance);
  Mask := EhciInterruptMask;
  if not RemoteWakeup then
    Mask := Mask and not StsPortChange;
  Write32(Controller^.Operational, EhciInterruptEnable, Mask);
  Read32(Controller^.Operational, EhciInterruptEnable);
  Controller^.NextStateChange := ClockTickCount + MillisecondsToTicks(SuspendStateChangeMilliseconds);
  Result := True;
end;

{ ehci_zx_wakeup_clear: Zhaoxin's wakeup signal latched on port 5 when a
  device is plugged in, cleared with a force enable test mode. }
procedure ClearZhaoxinWakeup(Controller: PEhciController);
const
  PortTestMask = LongWord($F) shl 16;
  PortTestForceEnable = LongWord($5) shl 16;
var
  Register: LongWord;
  Value: LongWord;
begin
  if Controller^.PortCount < 5 then
    Exit;
  Register := PortRegister(5);
  Value := Read32(Controller^.Operational, Register);
  Value := (Value and not PortTestMask) or PortTestForceEnable;
  Write32(Controller^.Operational, Register, Value);
  Value := Read32(Controller^.Operational, Register);
  SleepMilliseconds(1);
  Value := Value and not PortTestMask;
  Write32(Controller^.Operational, Register, Value);
  Read32(Controller^.Operational, Register);
  SleepMilliseconds(1);
  Value := Read32(Controller^.Operational, Register);
  Write32(Controller^.Operational, Register, Value or PortConnectChange);
  Read32(Controller^.Operational, Register);
end;

{ ehci_resume with its power kept (CONFIGFLAG still set), then
  ehci_bus_resume: the operational registers given again, run, the
  ports suspended by the bus suspend resumed (USB_RESUME_TIMEOUT), the
  interrupts on. False if the power was lost (CONFIGFLAG clear): the
  caller sets the controller up afresh. Caller holds the port lock. }
function ResumeRootHub(Controller: PEhciController): Boolean;
var
  PortNumber: LongWord;
  Status: LongWord;
  ResumeNeeded: LongWord;
begin
  WaitForStateChange(Controller, ControllerResumeWaitMilliseconds);
  if Controller^.ZhaoxinWakeupClear then
    ClearZhaoxinWakeup(Controller);
  Status := Read32(Controller^.Operational, EhciConfiguredFlag);
  if (Status = ControllerGoneValue) or (Status <> FlagConfigured) then
    Exit(False);
  Write32(Controller^.Operational, EhciInterruptEnable, 0);
  if (Controller^.CapabilityParameters and Hcc64BitAddress) <> 0 then
    Write32(Controller^.Operational, EhciSegment, 0);
  Write32(Controller^.Operational, EhciFrameList, LongWord(Controller^.FrameListDma.DeviceAddress));
  Write32(Controller^.Operational, EhciAsyncNext, Controller^.AsyncHead.QueueHeadBus);
  Controller^.Command := Controller^.Command or CmdRun;
  Write32(Controller^.Operational, EhciCommand, Controller^.Command);
  { Bugzilla #8190: a port enabled, neither suspended nor resuming, is
    a status read too early. }
  for PortNumber := Controller^.PortCount downto 1 do
  begin
    Status := ReadPort(Controller, PortNumber);
    if ((Status and PortEnable) <> 0) and ((Status and (PortSuspend or PortResume)) = 0) then
    begin
      SleepMilliseconds(WrongPortStatusMilliseconds);
      Break;
    end;
  end;
  ResumeNeeded := 0;
  for PortNumber := Controller^.PortCount downto 1 do
  begin
    Status := ReadPort(Controller, PortNumber) and not (PortWriteClearBits or PortWakeBits);
    if ((Controller^.BusSuspended and (LongWord(1) shl (PortNumber - 1))) <> 0) and
       ((Status and PortSuspend) <> 0) then
    begin
      Status := Status or PortResume;
      ResumeNeeded := ResumeNeeded or (LongWord(1) shl (PortNumber - 1));
    end;
    WritePort(Controller, PortNumber, Status);
  end;
  if ResumeNeeded <> 0 then
    SleepMilliseconds(UsbResumeTimeoutMilliseconds);
  for PortNumber := Controller^.PortCount downto 1 do
    if (ResumeNeeded and (LongWord(1) shl (PortNumber - 1))) <> 0 then
    begin
      Status := ReadPort(Controller, PortNumber) and not (PortWriteClearBits or PortSuspend or PortResume);
      WritePort(Controller, PortNumber, Status);
    end;
  Controller^.BusSuspended := 0;
  Controller^.NextStateChange := ClockTickCount + MillisecondsToTicks(ResumeStateChangeMilliseconds);
  { The schedules on again (Linux's come on with their next queue head;
    here they are always on). }
  Controller^.Command := Controller^.Command or CmdAsyncEnable;
  Write32(Controller^.Operational, EhciCommand, Controller^.Command);
  EnablePeriodicSchedule(Controller);
  Write32(Controller^.Operational, EhciInterruptEnable, EhciInterruptMask);
  Read32(Controller^.Operational, EhciInterruptEnable);
  Result := True;
end;

{ usb_reset_and_verify_device for a device whose port lost power: its
  port reset, its address and configuration given again, its endpoints'
  data toggles reset and its pipes' reads queued again, its class
  drivers' resume handlers run if RunResumeHandlers. Caller holds the
  port lock. }
function SetDeviceUpAgain(Controller: PEhciController; Device: PEhciDevice; RunResumeHandlers: Boolean): Boolean;
const
  RequestSetAddress = 5;
  RequestSetConfiguration = 9;
var
  Speed: LongWord;
  Index: Integer;
  Endpoint: PEhciEndpoint;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  if Device^.IsGone or Device^.IsTakenAway or Controller^.IsDead then
    Exit;
  if not ResetPortAgain(Controller, PEhciDevice(Device^.Parent), DevicePortOf(Device), Speed) or
     (Speed <> Device^.Speed) then
    Exit;
  ReinitializeControlEndpointAt(Controller, Device, 0);
  if not EhciControlTransfer(Device, 0, RequestSetAddress, Device^.SlotId, 0, nil, 0) then
  begin
    ReinitializeControlEndpoint(Controller, Device);
    Exit;
  end;
  ReinitializeControlEndpoint(Controller, Device);
  SleepMilliseconds(SetAddressRecoveryMilliseconds);
  AcquireMutex(Device^.TransferLock);
  for Index := 1 to MaximumEndpoints do
  begin
    Endpoint := Device^.Endpoints[Index];
    if Endpoint = nil then
      Continue;
    if Endpoint^.Busy then
      RecoverEndpoint(Controller, Endpoint, True)
    else
    begin
      Unlink(Controller, Endpoint);
      PointOverlayAtDummy(Endpoint, True);
      Relink(Controller, Endpoint);
    end;
    Endpoint^.NeedsRecovery := False;
    Endpoint^.Failures := 0;
  end;
  ReleaseMutex(Device^.TransferLock);
  if not EhciControlTransfer(Device, 0, RequestSetConfiguration, Device^.ConfigurationValue, 0, nil, 0) then
    Exit;
  if RunResumeHandlers then
    for Index := 0 to Device^.ResumeHandlerCount - 1 do
      Device^.ResumeHandlers[Index].Handler(Device, Device^.ResumeHandlers[Index].Context);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  for Index := 1 to MaximumEndpoints do
  begin
    Endpoint := Device^.Endpoints[Index];
    if (Endpoint <> nil) and Endpoint^.IsPipe and not Endpoint^.HoldAsked then
      QueuePipeReadLocked(Controller, Endpoint);
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  Result := True;
end;

{ ehci_resume after a power loss with hub_activate's reset-resume: the
  controller halted, reset and run on its schedules (in the same
  pages), its ports powered, then each device set up again in place
  (hubs before the devices behind them); one that does not come back is
  taken away, as if unplugged, and the port watcher enumerates what is
  there afresh. Caller holds the port lock. }
function SetControllerUpAgain(Controller: PEhciController): Boolean;
var
  Known: array[1..MaximumAddresses] of PEhciDevice;
  Address: Integer;
  Depth: LongWord;
begin
  Result := False;
  HaltController(Controller);
  if not ResetController(Controller) then
    Exit;
  if not RunController(Controller) then
    Exit;
  EnablePeriodicSchedule(Controller);
  Write32(Controller^.Operational, EhciInterruptEnable, EhciInterruptMask);
  Controller^.BusSuspended := 0;
  PowerPorts(Controller);
  SleepMilliseconds(PortSettleMilliseconds);
  for Address := 1 to MaximumAddresses do
  begin
    Known[Address] := Controller^.Devices[Address];
    if Known[Address] <> nil then
    begin
      Known[Address]^.PipesPaused := False;
      if Known[Address]^.PortSuspended then
      begin
        Known[Address]^.PortSuspended := False;
        Known[Address]^.DoRemoteWakeup := False;
        Known[Address]^.ResetResumed := True;
      end;
    end;
  end;
  for Depth := 0 to MaximumHubDepth do
    for Address := 1 to MaximumAddresses do
      if (Known[Address] <> nil) and (Known[Address]^.Depth = Depth) and not Known[Address]^.IsGone and
         not Known[Address]^.IsTakenAway and not SetDeviceUpAgain(Controller, Known[Address], True) then
      begin
        Known[Address]^.IsGone := True;
        if Known[Address]^.Parent = nil then
          TakePortDeviceAway(Controller, Known[Address]^.PortNumber,
            ': device taken away (not set up again after its controller lost power)');
      end;
  NoteUsbControllerLostState;
  for Address := 1 to MaximumAddresses do
    if (Known[Address] <> nil) and not Known[Address]^.IsGone and (Known[Address]^.Node <> nil) and
       Known[Address]^.ResetResumed then
      RequestDevicePowerResume(Known[Address]^.Node);
  SignalEvent(Controller^.PortsChanged);
  Result := True;
end;

{ Suspend to idle: each device that may wake the machine (its
  configuration's remote wakeup attribute: a keyboard, a hub) told it
  may (usb_port_suspend's usb_enable_remote_wakeup). }
procedure AllowRemoteWakeup(Controller: PEhciController);
var
  Address: Integer;
  Device: PEhciDevice;
  Allowed: LongWord;
begin
  Allowed := 0;
  for Address := 1 to MaximumAddresses do
  begin
    Device := Controller^.Devices[Address];
    if (Device = nil) or Device^.IsGone or (Device^.Configuration = nil) or (Device^.ConfigurationLength < 8) or
       ((Device^.Configuration[7] and AttributeRemoteWakeup) = 0) or Device^.PortSuspended then
      Continue;
    if EhciControlTransfer(Device, 0, RequestSetFeature, FeatureDeviceRemoteWakeup, 0, nil, 0) then
    begin
      Device^.SleepWakeArmed := True;
      Inc(Allowed);
    end;
  end;
  if Allowed > 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('ehci');
    DebugWriteDecimal(Allowed);
    DebugWriteLine(' devices may wake the machine (remote wakeup)');
    DebugEndMessage;
  end;
end;

{ finish_port_resume's usb_disable_remote_wakeup after waking. }
procedure DisarmRemoteWakeup(Controller: PEhciController);
var
  Address: Integer;
  Device: PEhciDevice;
begin
  for Address := 1 to MaximumAddresses do
  begin
    Device := Controller^.Devices[Address];
    if (Device = nil) or not Device^.SleepWakeArmed then
      Continue;
    Device^.SleepWakeArmed := False;
    if not Device^.IsGone then
      EhciControlTransfer(Device, 0, RequestClearFeature, FeatureDeviceRemoteWakeup, 0, nil, 0);
  end;
end;

function ControllerRemoved(Controller: PEhciController): Boolean;
begin
  Result := (Controller^.Host.Pci <> nil) and Controller^.Host.Pci^.Removed;
end;

{ System sleep (the buses' stage): hcd_bus_suspend of the root hub
  (with remote wakeup) and ehci_suspend (interrupts off). A controller
  already suspended at runtime stays as it is. }
procedure SuspendEhciForSleep(Context: Pointer);
var
  Controller: PEhciController;
begin
  Controller := PEhciController(Context);
  if ControllerRemoved(Controller) or Controller^.IsStopped then
    Exit;
  if SuspendingToIdle and not Controller^.IsDead and not Controller^.IsSuspended then
    AllowRemoteWakeup(Controller);
  AcquireMutex(Controller^.Host.PortLock);
  Controller^.IsAsleep := True;
  if not Controller^.IsDead and not Controller^.IsSuspended then
  begin
    if not SuspendRootHub(Controller, True) then
    begin
      { A port resuming: halted all the same (Linux fails the suspend
        and tries again; here the sleep goes on). }
      HaltController(Controller);
    end;
    Write32(Controller^.Operational, EhciInterruptEnable, 0);
    Read32(Controller^.Operational, EhciInterruptEnable);
    Controller^.SleepSuspended := True;
  end;
  ReleaseMutex(Controller^.Host.PortLock);
end;

{ Waking: ehci_resume and ehci_bus_resume with the power kept (suspend
  to idle; the devices go on where they were), else the controller set
  up afresh and its devices set up again in place (suspend to RAM: the
  firmware reset it). }
procedure ResumeEhciAfterSleep(Context: Pointer);
var
  Controller: PEhciController;
  Kept: Boolean;
begin
  Controller := PEhciController(Context);
  if ControllerRemoved(Controller) or Controller^.IsStopped then
    Exit;
  AcquireMutex(Controller^.Host.PortLock);
  Controller^.IsAsleep := False;
  Kept := True;
  if Controller^.SleepSuspended and not Controller^.IsDead then
  begin
    Controller^.SleepSuspended := False;
    Kept := ResumeRootHub(Controller);
    if not Kept then
    begin
      ReportControllerPower(Controller, 'lost its state while asleep: set up again');
      if not SetControllerUpAgain(Controller) then
        ReportControllerPower(Controller, 'could not be set up again after waking');
    end;
  end;
  ReleaseMutex(Controller^.Host.PortLock);
  if Kept then
    DisarmRemoteWakeup(Controller);
  SignalEvent(Controller^.PortsChanged);
end;

{ hcd_pci_runtime_suspend: ehci_bus_suspend of the root hub (every
  device below is already suspended: their nodes are its children,
  with remote wakeup), then ehci_suspend. Busy if a port is resuming,
  the port watcher has the ports, or isochronous transfers run. }
function SuspendEhciControllerAtRuntime(Controller: PEhciController): TRuntimePowerAnswer;
begin
  if Controller^.IsStopped or Controller^.IsDead or Controller^.IsSuspended or ControllerRemoved(Controller) then
    Exit(RuntimePowerDone);
  if not TryAcquireMutex(Controller^.Host.PortLock) then
    Exit(RuntimePowerBusy);
  if (Controller^.Iso.LinkedCount > 0) or not SuspendRootHub(Controller, True) then
  begin
    ReleaseMutex(Controller^.Host.PortLock);
    Exit(RuntimePowerBusy);
  end;
  Write32(Controller^.Operational, EhciInterruptEnable, 0);
  Read32(Controller^.Operational, EhciInterruptEnable);
  { From here its registers are not looked at by others. }
  Controller^.IsSuspended := True;
  ReleaseMutex(Controller^.Host.PortLock);
  Result := RuntimePowerDone;
end;

{ hcd_pci_runtime_resume: ehci_resume, ehci_bus_resume; after a power
  loss the controller set up afresh with its devices set up again. }
function ResumeEhciControllerAtRuntime(Controller: PEhciController): TRuntimePowerAnswer;
var
  Waited: LongWord;
begin
  if not Controller^.IsSuspended then
    Exit(RuntimePowerDone);
  { Who holds the port lock may be waiting for this resume (a transfer
    of its): waited for a while, not for ever. }
  Waited := 0;
  while not TryAcquireMutex(Controller^.Host.PortLock) do
  begin
    if Waited >= PowerPortLockMilliseconds then
    begin
      ReportControllerPower(Controller, 'its port lock stays taken: not resumed');
      Exit(RuntimePowerFailed);
    end;
    SleepMilliseconds(10);
    Inc(Waited, 10);
  end;
  Controller^.IsSuspended := False;
  Result := RuntimePowerDone;
  if not ResumeRootHub(Controller) then
  begin
    ReportControllerPower(Controller, 'lost its state in its runtime suspend: set up again');
    if not SetControllerUpAgain(Controller) then
      Result := RuntimePowerFailed;
  end;
  ReleaseMutex(Controller^.Host.PortLock);
  SignalEvent(Controller^.PortsChanged);
end;

{ --- The core's operations (Drivers.UsbCore) ----------------------------------------- }

function OperationControlTransfer(Device: PUsbDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
begin
  Result := EhciControlTransfer(PEhciDevice(Device), RequestType, Request, Value, Index, Buffer, Length);
end;

function OperationBulkTransfer(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
begin
  Result := EhciBulkTransfer(PEhciDevice(Device), EndpointAddress, Buffer, Length, Transferred, TimeoutMilliseconds);
end;

function OperationInterruptOutTransfer(Device: PUsbDevice; Address: Byte; Buffer: Pointer;
  Length: LongWord): TUsbTransferStatus;
begin
  Result := EhciInterruptOutTransfer(PEhciDevice(Device), Address, Buffer, Length);
end;

function OperationOpenBulkEndpoints(Device: PUsbDevice; InAddress, OutAddress: Byte;
  InMaximumPacket, OutMaximumPacket: Word): Boolean;
begin
  Result := EhciOpenBulkEndpoints(PEhciDevice(Device), InAddress, OutAddress, InMaximumPacket, OutMaximumPacket);
end;

function OperationOpenBulkOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := EhciOpenBulkOut(PEhciDevice(Device), Address, MaximumPacket);
end;

function OperationOpenBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := EhciOpenBulkIn(PEhciDevice(Device), Address, MaximumPacket);
end;

function OperationOpenInterruptOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
begin
  Result := EhciOpenInterruptOut(PEhciDevice(Device), Address, MaximumPacket, Interval);
end;

function OperationClearEndpointHalt(Device: PUsbDevice; Address: Byte): Boolean;
begin
  Result := EhciClearEndpointHalt(PEhciDevice(Device), Address);
end;

procedure OperationDisableInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
begin
  EhciDisableInterface(PEhciDevice(Device), UsbInterface);
end;

function OperationStartInterruptIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := EhciStartInterruptIn(PEhciDevice(Device), Address, MaximumPacket, Interval, Handler, Context);
end;

function OperationStartBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := EhciStartBulkIn(PEhciDevice(Device), Address, MaximumPacket, Length, Handler, Context);
end;

procedure OperationHoldReports(Device: PUsbDevice; Address: Byte);
begin
  EhciHoldReports(PEhciDevice(Device), Address);
end;

procedure OperationReleaseReports(Device: PUsbDevice; Address: Byte);
begin
  EhciReleaseReports(PEhciDevice(Device), Address);
end;

function OperationOpenIsochronousOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := EhciOpenIsochronousOut(PEhciDevice(Device), Address, MaximumPacket, Interval, Limit, InterruptEvery,
    Routines, Context);
end;

function OperationOpenIsochronousIn(Device: PUsbDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := EhciOpenIsochronousIn(PEhciDevice(Device), Address, RawMaximumPacket, Interval, Limit, InterruptEvery,
    Routines, Context);
end;

procedure OperationCloseIsochronous(Device: PUsbDevice);
begin
  CloseIsochronousStreams(PEhciDevice(Device));
end;

procedure OperationCloseIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  EhciCloseIsochronousEndpoint(PEhciDevice(Device), Address);
end;

procedure OperationStartIsochronous(Device: PUsbDevice);
begin
  EhciStartIsochronous(PEhciDevice(Device));
end;

procedure OperationStopIsochronous(Device: PUsbDevice);
begin
  EhciStopIsochronous(PEhciDevice(Device));
end;

procedure OperationStartIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  EhciStartIsochronousEndpoint(PEhciDevice(Device), Address);
end;

procedure OperationStopIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  EhciStopIsochronousEndpoint(PEhciDevice(Device), Address);
end;

function OperationDeviceStreamsOpen(Device: PUsbDevice): Boolean;
begin
  Result := EhciDeviceStreamsOpen(PEhciDevice(Device));
end;

{ ehci_get_frame: FRINDEX in frames. }
function OperationCurrentFrame(Device: PUsbDevice): LongWord;
var
  Controller: PEhciController;
begin
  Controller := PEhciController(Device^.Controller);
  Result := (ReadFrameIndex(Controller) shr 3) and $7FF;
end;

function OperationDeviceCanDoStreams(Device: PUsbDevice): Boolean;
begin
  Result := False;
end;

function OperationEnumerateHubDevice(Hub: PUsbDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
begin
  Result := EhciEnumerateHubDevice(PEhciDevice(Hub), Port, Speed, Place);
end;

function OperationConfigureHub(Device: PUsbDevice; PortCount, ThinkTime: LongWord;
  IsMultipleTranslator: Boolean): Boolean;
begin
  Result := EhciConfigureHub(PEhciDevice(Device), PortCount, ThinkTime, IsMultipleTranslator);
end;

function OperationResetDevice(Device: PUsbDevice): Boolean;
begin
  Result := EhciResetDevice(PEhciDevice(Device));
end;

procedure OperationTakeDeviceAway(Device: PUsbDevice; What: PChar);
begin
  TakeDeviceAway(PEhciController(Device^.Controller), PEhciDevice(Device), What);
end;

procedure OperationEnumerateDeviceAgain(Device: PUsbDevice);
begin
  if (Device = nil) or Device^.IsTakenAway then
    Exit;
  Device^.EnumerateAgain := True;
  SignalEvent(PEhciController(Device^.Controller)^.PortsChanged);
end;

procedure OperationWakePortWatcher(Device: PUsbDevice);
begin
  SignalEvent(PEhciController(Device^.Controller)^.PortsChanged);
end;

procedure OperationPauseDevicePipes(Device: PUsbDevice);
begin
  EhciPauseDevicePipes(PEhciDevice(Device));
end;

procedure OperationResumeDevicePipes(Device: PUsbDevice);
begin
  EhciResumeDevicePipes(PEhciDevice(Device));
end;

function OperationSuspendRootPort(Device: PUsbDevice): Boolean;
begin
  Result := EhciSuspendRootPort(PEhciDevice(Device));
end;

function OperationResumeRootPort(Device: PUsbDevice): Boolean;
begin
  Result := EhciResumeRootPort(PEhciDevice(Device));
end;

function OperationRootPortLinkState(Device: PUsbDevice): LongWord;
begin
  Result := EhciRootPortLinkState(PEhciDevice(Device));
end;

function OperationControllerSuspendedAtRuntime(Device: PUsbDevice): Boolean;
begin
  Result := PEhciController(Device^.Controller)^.IsSuspended;
end;

function OperationVisitDevices(Host: PUsbHostController; Visit: TUsbDeviceVisitor; Context: Pointer): Boolean;
var
  Controller: PEhciController;
  Address: Integer;
  Device: PEhciDevice;
begin
  Result := True;
  Controller := PEhciController(Host^.Driver);
  AcquireMutex(Controller^.Host.PortLock);
  Address := 1;
  while Result and (Address <= MaximumAddresses) and not Controller^.IsStopped do
  begin
    Device := Controller^.Devices[Address];
    if (Device <> nil) and not Device^.IsGone and not Device^.IsTakenAway then
      Result := Visit(Device, Controller^.Host.Number, Controller^.Host.Pci, Context);
    Inc(Address);
  end;
  ReleaseMutex(Controller^.Host.PortLock);
end;

procedure OperationWritePortSummary(Host: PUsbHostController);
var
  Controller: PEhciController;
  PortNumber: LongWord;
  Status: LongWord;
  Device: PEhciDevice;
begin
  Controller := PEhciController(Host^.Driver);
  if Controller^.IsStopped then
    Exit;
  AcquireMutex(Controller^.Host.PortLock);
  DebugBeginMessage;
  DebugWriteTag('usb');
  DebugWrite('Controller ');
  WriteControllerName(Controller);
  DebugWrite(': EHCI, ');
  DebugWriteDecimal(Controller^.PortCount);
  DebugWriteLine(' ports');
  DebugEndMessage;
  for PortNumber := 1 to Controller^.PortCount do
  begin
    Status := ReadPort(Controller, PortNumber);
    Device := Controller^.PortDevices[PortNumber];
    if ((Status and (PortConnect or PortEnable or PortOverCurrent or PortOwner)) = 0) and (Device = nil) then
      Continue;
    DebugBeginMessage;
    DebugWriteTag('usb');
    WriteUsbRootPortLocation(@Controller^.Host, PortNumber);
    if (Status and PortConnect) <> 0 then
      DebugWrite(': connected')
    else
      DebugWrite(': nothing connected');
    if (Status and PortEnable) <> 0 then
      DebugWrite(', enabled')
    else
      DebugWrite(', not enabled');
    if (Status and PortOwner) <> 0 then
      DebugWrite(', owned by the companion controller');
    if (Status and PortOverCurrent) <> 0 then
      DebugWrite(', over-current');
    if Device <> nil then
    begin
      DebugWrite(',');
      WriteUsbDeviceIdentity(Device);
    end
    else if Controller^.PortFailed[PortNumber] then
      DebugWrite(', its device could not be set up');
    DebugWriteLine('');
    DebugEndMessage;
    if Device <> nil then
      WriteUsbHubSummary(Device);
  end;
  ReleaseMutex(Controller^.Host.PortLock);
end;

procedure OperationStartPortWatcher(Host: PUsbHostController);
begin
  StartPortWatcher(PEhciController(Host^.Driver));
end;

const
  EhciOperations: TUsbHostControllerOperations = (
    ControlTransfer: @OperationControlTransfer;
    BulkTransfer: @OperationBulkTransfer;
    InterruptOutTransfer: @OperationInterruptOutTransfer;
    OpenBulkEndpoints: @OperationOpenBulkEndpoints;
    OpenBulkOut: @OperationOpenBulkOut;
    OpenBulkIn: @OperationOpenBulkIn;
    OpenInterruptOut: @OperationOpenInterruptOut;
    ClearEndpointHalt: @OperationClearEndpointHalt;
    DisableInterface: @OperationDisableInterface;
    StartInterruptIn: @OperationStartInterruptIn;
    StartBulkIn: @OperationStartBulkIn;
    HoldReports: @OperationHoldReports;
    ReleaseReports: @OperationReleaseReports;
    OpenIsochronousOut: @OperationOpenIsochronousOut;
    OpenIsochronousIn: @OperationOpenIsochronousIn;
    CloseIsochronous: @OperationCloseIsochronous;
    CloseIsochronousEndpoint: @OperationCloseIsochronousEndpoint;
    StartIsochronous: @OperationStartIsochronous;
    StopIsochronous: @OperationStopIsochronous;
    StartIsochronousEndpoint: @OperationStartIsochronousEndpoint;
    StopIsochronousEndpoint: @OperationStopIsochronousEndpoint;
    DeviceStreamsOpen: @OperationDeviceStreamsOpen;
    CurrentFrame: @OperationCurrentFrame;
    DeviceCanDoStreams: @OperationDeviceCanDoStreams;
    AllocateStreams: nil;
    FreeStreams: nil;
    QueueBulkTransfer: nil;
    WaitQueuedTransfer: nil;
    CancelQueuedTransfer: nil;
    EnumerateHubDevice: @OperationEnumerateHubDevice;
    ConfigureHub: @OperationConfigureHub;
    ResetDevice: @OperationResetDevice;
    TakeDeviceAway: @OperationTakeDeviceAway;
    EnumerateDeviceAgain: @OperationEnumerateDeviceAgain;
    WakePortWatcher: @OperationWakePortWatcher;
    PauseDevicePipes: @OperationPauseDevicePipes;
    ResumeDevicePipes: @OperationResumeDevicePipes;
    SuspendRootPort: @OperationSuspendRootPort;
    ResumeRootPort: @OperationResumeRootPort;
    RootPortLinkState: @OperationRootPortLinkState;
    ControllerSuspendedAtRuntime: @OperationControllerSuspendedAtRuntime;
    VisitDevices: @OperationVisitDevices;
    WritePortSummary: @OperationWritePortSummary;
    StartPortWatcher: @OperationStartPortWatcher);

{ --- On PCI ------------------------------------------------------------------------------ }

function FindController(Pci: PPciDevice): PEhciController;
var
  Index: Integer;
begin
  for Index := 0 to ControllerCount - 1 do
    if Controllers[Index]^.Host.Pci = Pci then
      Exit(Controllers[Index]);
  Result := nil;
end;

function ControllerOfNode(Node: PDeviceNode): PEhciController;
var
  Index: Integer;
begin
  for Index := 0 to ControllerCount - 1 do
    if Controllers[Index]^.Host.Node = Node then
      Exit(Controllers[Index]);
  Result := nil;
end;

{ The controller's record: a new one, or a stopped one's again (its
  number kept). }
function ControllerRecordFor(Pci: PPciDevice; Node: PDeviceNode): PEhciController;
var
  Number: LongWord;
begin
  Result := FindController(Pci);
  if Result <> nil then
  begin
    if not Result^.IsStopped then
      Exit(nil);
    Number := Result^.Host.Number;
    { Everything but the core's part (the host record stays registered)
      starts afresh. }
    FillMemory(PByte(Result) + SizeOf(TUsbHostController), SizeOf(TEhciController) - SizeOf(TUsbHostController), 0);
    Result^.Host.Number := Number;
  end
  else
  begin
    if ControllerCount >= MaximumControllers then
      Exit(nil);
    Result := PEhciController(AllocateZeroedKernelMemory(SizeOf(TEhciController)));
    if Result = nil then
      Exit;
    SetKernelMemoryOwner(Result, LedgerOwnerKernel);
    InitializeMutex(Result^.Host.PortLock);
    Result^.Host.Operations := @EhciOperations;
    Result^.Host.Driver := Result;
    Result^.Host.Kind := 'EHCI';
    Result^.Host.Pci := Pci;
    Controllers[ControllerCount] := Result;
    Inc(ControllerCount);
    RegisterUsbHostController(@Result^.Host);
  end;
  Result^.IsStopped := True;
  InitializeMutex(Result^.UnlinkLock);
  InitializeEvent(Result^.AsyncAdvanced, EventKindNotification, False);
  InitializeEvent(Result^.PortsChanged, EventKindSynchronization, False);
  InitializeEvent(Result^.WatcherEnded, EventKindNotification, False);
  Result^.Host.Node := Node;
end;

procedure RemoveController(Controller: PEhciController);
begin
  FreeSchedules(Controller);
  if Controller^.Capabilities <> nil then
    UnmapDeviceMemory(Controller^.Capabilities, Controller^.RegistersBytes);
  Controller^.Capabilities := nil;
  Controller^.Host.Node := nil;
end;

{ usb_hcd_pci_probe's end: the controller takes part in runtime power;
  its usage stays held (pm_runtime_put_noidle only if pci_dev_run_wake)
  unless its function can wake at runtime and leave D0. Linux leaves
  power/control "on" by default for it. }
procedure SetUpEhciRuntimePower(Controller: PEhciController; Node: PDeviceNode);
begin
  DeviceSupportsRuntimePower(Node);
  if Controller^.HeldUp then
    Exit;
  Controller^.HeldUp := not PciFunctionRunWake(Node) or (PciFunctionSuspendState(Node) = PciStateD0);
  if Controller^.HeldUp then
  begin
    HoldDevicePowerNoResume(Node);
    ReportController(Controller, 'kept up at runtime: its function cannot wake (no PME)');
  end;
end;

function StartEhciDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Controller: PEhciController;
  Bar: TPciBar;
begin
  Result := DeviceStartFailed;
  Pci := PciOfNode(Node);
  if (Pci = nil) or not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
  begin
    SetNodeReason(Node, 'its registers (BAR 0) are missing');
    Exit;
  end;
  Controller := ControllerRecordFor(Pci, Node);
  if Controller = nil then
  begin
    SetNodeReason(Node, 'no room for another controller');
    Exit;
  end;
  GetPciFunctionDmaAttributes(Pci, Controller^.Host.Dma);
  PciEnableDevice(Pci, True);
  Controller^.Capabilities := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  Controller^.RegistersBytes := Bar.SizeInBytes;
  if (Controller^.Capabilities <> nil) and StartController(Controller) then
  begin
    SetUpEhciRuntimePower(Controller, Node);
    Exit(DeviceStartOk);
  end;
  RemoveController(Controller);
  SetNodeReason(Node, 'the controller could not be reset or run');
end;

function StopEhciNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PEhciController;
begin
  Controller := ControllerOfNode(Node);
  Result := (Controller = nil) or Controller^.IsStopped or StopController(Controller);
end;

procedure RemoveEhciNode(Node: PDeviceNode);
var
  Controller: PEhciController;
begin
  Controller := ControllerOfNode(Node);
  if Controller <> nil then
  begin
    if Controller^.HeldUp then
      ReleaseDevicePowerNoIdle(Node);
    Controller^.HeldUp := False;
    RemoveController(Controller);
  end;
end;

var
  EhciMatches: array[0..1] of TDeviceMatch;
  EhciDescription: TDriverDescription;

function SuspendEhciAtRuntime(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Controller: PEhciController;
begin
  Controller := ControllerOfNode(Node);
  if Controller = nil then
    Exit(RuntimePowerDone);
  Result := SuspendEhciControllerAtRuntime(Controller);
end;

function ResumeEhciAtRuntime(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Controller: PEhciController;
begin
  Controller := ControllerOfNode(Node);
  if Controller = nil then
    Exit(RuntimePowerDone);
  Result := ResumeEhciControllerAtRuntime(Controller);
end;

procedure RegisterEhciDriver;
begin
  EhciMatches[0] := PciClassMatch(MatchAny, (LongWord(PciClassSerialBus) shl 16) or (LongWord(PciSubclassUsb) shl 8) or
    PciInterfaceEhci, $FFFFFF, nil);
  EhciMatches[1] := EndOfMatches;
  RegisterPciDriver(EhciDescription, 'ehci', @EhciMatches[0], DeviceServiceIoSystem, @StartEhciDevice);
  EhciDescription.StopDevice := @StopEhciNode;
  EhciDescription.RemoveDevice := @RemoveEhciNode;
  { usb_hcd_pci_pm_ops' runtime routines. }
  EhciDescription.RuntimeSuspend := @SuspendEhciAtRuntime;
  EhciDescription.RuntimeResume := @ResumeEhciAtRuntime;
end;

function EhciControllerCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to ControllerCount - 1 do
    if not Controllers[Index]^.IsStopped then
      Inc(Result);
end;

end.
