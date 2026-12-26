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
  Synopsys DesignWare HS OTG controllers (DWC2) in host mode, behind the
  USB core: the Raspberry Pi's (brcm,bcm2835-usb in the device tree,
  BCM2848 in the Pi 4 UEFI firmware's ACPI tables) and the other
  platforms of Linux 7.3.7's drivers/usb/dwc2 (params.c's table, in
  Drivers.Dwc2Params). One root port.

  Bring-up (platform.c, core.c, hcd.c): the registers' byte order
  (GSNPSID), the core's release, a core soft reset, GHWCFG1-4 and the
  FIFO registers read, host mode forced, the platform's parameters,
  dwc2_core_init (PHY, GAHBCFG with buffer DMA, GUSBCFG, the common
  interrupts) and dwc2_core_host_init (PCGCTL, HCFG's PHY clock, the
  FIFOs sized, flushed, every channel halted, the port powered, the
  host interrupts).

  Transfers (hcd.c, hcd_queue.c, hcd_intr.c): an endpoint is a queue
  head on one of the host's lists (non-periodic inactive, waiting and
  active; periodic inactive, ready, assigned and queued), with one
  transfer (qtd) at a time; dwc2_hcd_select_transactions gives free
  channels to the ready ones, dwc2_hc_init and dwc2_hc_start_transfer
  program them (buffer DMA, splits through a TT with their start and
  complete splits, the even/odd frame of periodic ones), and a channel
  halt is handled as dwc2_hc_chhltd_intr_dma does: transfer complete,
  stall, transaction errors (three, then the transfer fails), babble,
  frame overrun, NAK, ACK and NYET with the ping protocol, the split
  state machine and the periodic incomplete case. Periodic endpoints
  are scheduled by Drivers.Dwc2Schedule (the microframe scheduler, with
  the TTs' low speed maps) when they get a transfer and kept reserved
  5 ms after (the unreserve timer). The interrupt handler masks
  GAHBCFG's global interrupt bit and queues a deferred call, which does
  dwc2_handle_hcd_intr and the common interrupts under the lock, then
  unmasks it. Control, bulk and interrupt transfers go through each
  device's bounce buffer (one transfer at a time, as with xHCI);
  repeating interrupt and bulk IN reads call the class driver's handler
  at dispatch level; isochronous streams pull their packets from the
  class driver, one channel run a (micro)frame.

  The root port (hcd.c's hub_control): powered, reset (50 ms), enabled,
  suspended and resumed (with clock gating where the platform allows),
  watched by a thread as the other controllers' ports are. A device's
  address is its SlotId.

  Not done (docs/architecture/driver-framework-status.md, DWC2): FIFO
  (slave) mode, descriptor DMA (no platform of params.c enables it for
  host mode), partial power down and hibernation, the change_speed
  quirk (HiSilicon), the gadget side.
}
unit Drivers.Dwc2;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of DWC2 controllers in the device tree and the ACPI
  namespace. }
procedure RegisterDwc2Driver;
{ How many DWC2 controllers run. }
function Dwc2ControllerCount: Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Memory.Layout,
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
  Io.Dma,
  Io.DeviceNodes,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.PlatformDevices,
  Io.PlatformProperties,
  Io.DeviceTreeDrivers,
  Io.DeviceTreeMatching,
  Io.AcpiPlatformDrivers,
  Io.RuntimePower,
  Io.PowerManagement,
  Processes.Thread,
  Drivers.UsbCore,
  Drivers.UsbDescriptors,
  Drivers.UsbTopology,
  Drivers.UsbIsochronous,
  Drivers.UsbInterfaces,
  Drivers.UsbBus,
  Drivers.UsbHubs,
  Drivers.XhciContexts,
  Drivers.EhciRules,
  Drivers.Dwc2Registers,
  Drivers.Dwc2Params,
  Drivers.Dwc2Schedule,
  Debug.Output;

const
  MaximumControllers = 4;
  MaximumAddresses = 127;
  { Endpoint records a device: 0 is the control endpoint, then 2n - 1
    for OUT n and 2n for IN n. }
  MaximumEndpoints = 31;
  MaximumTranslators = 32;
  { The low speed maps a multi-TT hub's record has (its ports). }
  MaximumTranslatorPorts = 16;
  MaximumUnreservePending = 32;

  TransferTimeoutMilliseconds = 5000;
  { A wait looks at its transfer this often too (a polled controller). }
  TransferLookMilliseconds = 10;
  PortWatchIntervalMilliseconds = 1000;
  WatcherEndMilliseconds = 8000;
  PortWatcherPriority = DefaultThreadPriority + 4;
  { hub.c's debounce (HUB_DEBOUNCE_STEP, _STABLE, _TIMEOUT). }
  DebounceStepMilliseconds = 25;
  DebounceStableMilliseconds = 100;
  DebounceTimeoutMilliseconds = 2000;
  { dwc2_hcd_hub_control's port reset (msleep(50)), the port enable
    looked for after it, hub.c's reset recovery (10 ms plus 40). }
  PortResetMilliseconds = 50;
  PortEnableMilliseconds = 100;
  ResetRecoveryMilliseconds = 10 + 40;
  SetUpRetryMilliseconds = 100;
  SetAddressRecoveryMilliseconds = 10;
  PortSettleMilliseconds = 100;
  { USB_RESUME_TIMEOUT. }
  ResumeMilliseconds = 40;
  { DWC2_UNRESERVE_DELAY (5 jiffies; one more as mod_timer gives),
    DWC2_RETRY_WAIT_DELAY (1 ms), DWC2_NAKS_BEFORE_DELAY. }
  UnreserveMilliseconds = 5 + 1;
  RetryWaitNanoseconds = 1000000;
  NaksBeforeDelay = 3;
  { dwc2_wait_for_mode's 110 ms, dwc2_core_reset's 10000 us waits,
    dwc2_core_host_init's 1000 us channel halt. }
  ModeWaitMilliseconds = 110;
  ResetWaitMicroseconds = 10000;
  ChannelHaltMicroseconds = 1000;
  { How long a closing endpoint waits for its channel's halt
    (dwc2_hcd_endpoint_disable's retries). }
  ChannelReleaseMilliseconds = 1000;
  { What a register of a controller that went reads. }
  ControllerGoneValue = $FFFFFFFF;

  { lx_state. }
  LinkL0 = 0;
  LinkL2 = 2;
  LinkL3 = 3;
  LinkStateU0 = 0;
  LinkStateU3 = 3;

type
  PDwc2Controller = ^TDwc2Controller;
  PDwc2Device = ^TDwc2Device;
  PDwc2Endpoint = ^TDwc2Endpoint;
  PDwc2Channel = ^TDwc2Channel;
  PDwc2Transfer = ^TDwc2Transfer;

  { The host's queue head lists (hsotg->non_periodic_sched_*,
    periodic_sched_*). }
  TDwc2List = (ListNone, ListNonPeriodicInactive, ListNonPeriodicWaiting, ListNonPeriodicActive, ListPeriodicInactive,
    ListPeriodicReady, ListPeriodicAssigned, ListPeriodicQueued);

  { enum dwc2_halt_status. }
  TDwc2HaltStatus = (HaltNone, HaltComplete, HaltUrbComplete, HaltAck, HaltNak, HaltNyet, HaltStall,
    HaltTransactionError, HaltFrameOverrun, HaltBabble, HaltDataToggleError, HaltAhbError, HaltPeriodicIncomplete,
    HaltDequeue);

  TDwc2ControlPhase = (PhaseSetup, PhaseData, PhaseStatus);

  { How a transfer ended (the URB's status). }
  TDwc2Result = (ResultPending, ResultDone, ResultStalled, ResultFailed, ResultGivenUp);

  { An isochronous packet (struct dwc2_hcd_iso_packet_desc). }
  TDwc2IsoFrame = record
    Bus: LongWord;
    Length: LongWord;
    Actual: LongWord;
    Failed: Boolean;
    Missed: Boolean;
    Tag: QWord;
    Physical: QWord;
  end;
  PDwc2IsoFrame = ^TDwc2IsoFrame;

  { A transfer: struct dwc2_qtd with its struct dwc2_hcd_urb. }
  TDwc2Transfer = record
    SetupBus: LongWord;
    Bus: LongWord;
    Length: LongWord;
    Actual: LongWord;
    ControlPhase: TDwc2ControlPhase;
    DataToggle: LongWord;
    ErrorCount: LongWord;
    NakCount: LongWord;
    CompleteSplit: Boolean;
    SplitPosition: LongWord;
    SplitOffset: LongWord;
    OutSplitCount: LongWord;
    InProcess: Boolean;
    Result: TDwc2Result;
    { Isochronous: the packets and the one at hand. }
    Frames: PDwc2IsoFrame;
    FrameCount: LongWord;
    FrameIndex: LongWord;
  end;

  { A TT's low speed maps (struct dwc2_tt): one, or one a port of a
    multi-TT hub. }
  TDwc2Translator = record
    InUse: Boolean;
    HubAddress: LongWord;
    IsMultiple: Boolean;
    Users: LongWord;
    Maps: array[0..MaximumTranslatorPorts - 1] of TLowSpeedBitmap;
  end;

  { An endpoint: struct dwc2_qh. }
  TDwc2Endpoint = record
    Device: PDwc2Device;
    Address: Byte;
    Number: LongWord;
    IsInput: Boolean;
    EndpointType: LongWord;
    MaximumPacket: LongWord;
    Multiplier: LongWord;
    Interval: LongWord;
    DataToggle: LongWord;
    PingState: Boolean;
    DoSplit: Boolean;
    IsPeriodic: Boolean;
    Timing: TDwc2PeriodicTiming;
    Translator: Integer;
    HubAddress: LongWord;
    HubPort: LongWord;
    UnreservePending: Boolean;
    UnreserveAt: QWord;
    WantWait: Boolean;
    WaitUntil: QWord;
    List: TDwc2List;
    Previous: PDwc2Endpoint;
    Next: PDwc2Endpoint;
    Channel: PDwc2Channel;
    { The transfer on it (qtd_list's first; nil: none), its storage. }
    Transfer: PDwc2Transfer;
    Own: TDwc2Transfer;
    { A repeating read: its buffer, handler, hold. }
    IsPipe: Boolean;
    PipeDma: TDmaBuffer;
    PipeLength: LongWord;
    Handler: TUsbReportHandler;
    HandlerContext: Pointer;
    Held: Boolean;
    PipeFailures: LongWord;
    { An isochronous stream: the class driver's routines, the packets
      queued at most (Limit), whether it streams. }
    IsIsochronous: Boolean;
    Routines: TIsochronousRoutines;
    RoutinesContext: Pointer;
    Limit: LongWord;
    Streaming: Boolean;
    IsoFrames: array[0..MaximumIsochronousPackets - 1] of TDwc2IsoFrame;
  end;

  { A host channel: struct dwc2_host_chan. }
  TDwc2Channel = record
    Number: LongWord;
    IsFree: Boolean;
    Endpoint: PDwc2Endpoint;
    DeviceAddress: LongWord;
    EndpointNumber: LongWord;
    IsInput: Boolean;
    Speed: LongWord;
    EndpointType: LongWord;
    MaximumPacket: LongWord;
    DataPidStart: LongWord;
    MultiCount: LongWord;
    XferBus: LongWord;
    XferLength: LongWord;
    StartPacketCount: LongWord;
    DoPing: Boolean;
    DoSplit: Boolean;
    CompleteSplit: Boolean;
    HubAddress: LongWord;
    HubPort: LongWord;
    TransactionPosition: LongWord;
    ErrorState: Boolean;
    HaltStatus: TDwc2HaltStatus;
    HaltPending: Boolean;
    XferStarted: Boolean;
    InSplitOrder: Boolean;
    RawInterrupt: LongWord;
  end;

  TDwc2Device = object(TUsbDevice)
    Endpoints: array[0..MaximumEndpoints] of PDwc2Endpoint;
    SetupDma: TDmaBuffer;
    BounceDma: TDmaBuffer;
    TransferLock: TMutex;
    TransferDone: TEvent;
  end;

  TDwc2Controller = record
    Host: TUsbHostController;
    Platform: PPlatformDevice;
    PlatformKind: TDwc2Platform;
    Registers: PByte;
    RegistersBytes: QWord;
    ByteSwap: Boolean;
    Hardware: TDwc2HardwareParams;
    Params: TDwc2CoreParams;
    Properties: TDwc2Properties;
    { The schedules' lock (hsotg->lock) and the deferred call that does
      the interrupts. }
    Lock: TSpinLock;
    InterruptCall: TDeferredCall;
    Channels: array[0..MaximumHostChannels - 1] of TDwc2Channel;
    AvailableChannels: LongInt;
    ListHeads: array[TDwc2List] of PDwc2Endpoint;
    ListTails: array[TDwc2List] of PDwc2Endpoint;
    { non_periodic_qh_ptr: where the next non-periodic round starts. }
    NonPeriodicNext: PDwc2Endpoint;
    SplitOrder: array[0..MaximumHostChannels - 1] of LongWord;
    SplitOrderCount: LongWord;
    HighSpeedMap: THighSpeedBitmap;
    RootTranslator: TDwc2Translator;
    Translators: array[0..MaximumTranslators - 1] of TDwc2Translator;
    PeriodicMicroseconds: LongInt;
    PeriodicEndpointCount: LongInt;
    FrameNumber: Word;
    Unreserving: array[0..MaximumUnreservePending - 1] of PDwc2Endpoint;
    { status_buf: the status stage's DMA target. }
    StatusDma: TDmaBuffer;
    Devices: array[1..MaximumAddresses] of PDwc2Device;
    LastAddress: LongWord;
    PortDevice: PDwc2Device;
    PortFailed: Boolean;
    SettingUp: PDwc2Device;
    { What the interrupts saw of the port (hsotg->flags). }
    PortConnectChange: PtrUInt;
    PortOverCurrentChange: PtrUInt;
    Disconnected: PtrUInt;
    LinkState: LongWord;
    ClockGated: Boolean;
    { GINTMSK as the driver wants it; the register reads 0 while the
      interrupt handler holds the interrupts for the deferred call
      (InterruptsHeld). GINTMSK rather than GAHBCFG's global enable:
      QEMU's DWC2 does not lower its line when only that is cleared. }
    InterruptMask: LongWord;
    InterruptsHeld: Boolean;
    PortsChanged: TEvent;
    WatcherEnded: TEvent;
    HasWatcher: Boolean;
    WatcherStopping: Boolean;
    UsesInterrupts: Boolean;
    InterruptConnected: Boolean;
    IsDead: Boolean;
    IsStopped: Boolean;
    IsAsleep: Boolean;
    PowerHandlerRegistered: Boolean;
    { What went wrong at dispatch level, written by the port watcher. }
    AhbErrors: Int64;
    ReportedAhbErrors: PtrUInt;
  end;

var
  Controllers: array[0..MaximumControllers - 1] of PDwc2Controller;
  ControllerCount: Integer;

{ --- Registers -------------------------------------------------------------------- }

function SwapBytes(Value: LongWord): LongWord; inline;
begin
  Result := (Value shr 24) or ((Value shr 8) and $FF00) or ((Value shl 8) and $FF0000) or (Value shl 24);
end;

function Read32(Controller: PDwc2Controller; Offset: LongWord): LongWord; inline;
begin
  Result := PLongWord(Controller^.Registers + Offset)^;
  if Controller^.ByteSwap then
    Result := SwapBytes(Result);
end;

procedure Write32(Controller: PDwc2Controller; Offset, Value: LongWord); inline;
begin
  if Controller^.ByteSwap then
    Value := SwapBytes(Value);
  PLongWord(Controller^.Registers + Offset)^ := Value;
  FullMemoryBarrier;
end;

function ChannelRegister(Base, Channel: LongWord): LongWord; inline;
begin
  Result := Base + Channel * Dwc2ChannelStride;
end;

{ dwc2_read_hprt0: HPRT0 without the bits a write would clear. }
function ReadHostPort(Controller: PDwc2Controller): LongWord;
begin
  Result := Read32(Controller, Dwc2HostPort) and not PortWriteClearBits;
end;

procedure StallMicroseconds(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

{ dwc2_hsotg_wait_bit_set and _clear: False on a timeout. }
function WaitBits(Controller: PDwc2Controller; Offset, Mask: LongWord; WantSet: Boolean;
  Microseconds: LongWord): Boolean;
var
  Deadline: QWord;
  Value: LongWord;
begin
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  repeat
    Value := Read32(Controller, Offset) and Mask;
    if WantSet and (Value = Mask) then
      Exit(True);
    if not WantSet and (Value = 0) then
      Exit(True);
    StallMicroseconds(1);
  until ClockNanoseconds > Deadline;
  Result := False;
end;

function IsHostMode(Controller: PDwc2Controller): Boolean;
begin
  Result := (Read32(Controller, Dwc2InterruptStatus) and InterruptCurrentModeHost) <> 0;
end;

procedure WriteControllerName(Controller: PDwc2Controller);
begin
  DebugWriteDecimal(Controller^.Host.Number);
  DebugWrite(' (');
  if Controller^.Platform <> nil then
    DebugWrite(PChar(@Controller^.Platform^.Path[0]))
  else
    DebugWrite('?');
  DebugWrite(')');
end;

procedure ReportController(Controller: PDwc2Controller; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  DebugWrite('DWC2 controller ');
  WriteControllerName(Controller);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure ReportPort(Controller: PDwc2Controller; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbRootPortLocation(@Controller^.Host, 1);
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ --- The core (core.c) -------------------------------------------------------------- }

function WaitForMode(Controller: PDwc2Controller; Host: Boolean): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(ModeWaitMilliseconds);
  repeat
    if IsHostMode(Controller) = Host then
      Exit(True);
    StallMicroseconds(20);
  until ClockTickCount > Deadline;
  Result := False;
end;

{ dwc2_core_reset(hsotg, false). }
function CoreReset(Controller: PDwc2Controller): Boolean;
var
  Reset, OtgControl: LongWord;
  WaitForHost: Boolean;
begin
  WaitForHost := False;
  { dwc2_iddig_filter_enabled: an OTG core with the ID filter switches
    to host mode only after it. }
  if Dwc2ModeIsOtg(Controller^.Hardware.OperatingMode) and
     ((Read32(Controller, Dwc2HardwareConfig4) and Config4IdDigFilterEnable) <> 0) then
  begin
    OtgControl := Read32(Controller, Dwc2OtgControl);
    WaitForHost := (OtgControl and OtgControlConnectorIdB) = 0;
  end;
  Reset := Read32(Controller, Dwc2ResetControl) or ResetControlCoreSoftReset;
  Write32(Controller, Dwc2ResetControl, Reset);
  if (Controller^.Hardware.SynopsysId and Dwc2CoreRevisionMask) < (Dwc2CoreRevision420a and Dwc2CoreRevisionMask) then
  begin
    if not WaitBits(Controller, Dwc2ResetControl, ResetControlCoreSoftReset, False, ResetWaitMicroseconds) then
      Exit(False);
  end
  else
  begin
    if not WaitBits(Controller, Dwc2ResetControl, ResetControlSoftResetDone, True, ResetWaitMicroseconds) then
      Exit(False);
    Reset := Read32(Controller, Dwc2ResetControl);
    Reset := (Reset and not ResetControlCoreSoftReset) or ResetControlSoftResetDone;
    Write32(Controller, Dwc2ResetControl, Reset);
  end;
  if not WaitBits(Controller, Dwc2ResetControl, ResetControlAhbIdle, True, ResetWaitMicroseconds) then
    Exit(False);
  if WaitForHost then
    WaitForMode(Controller, True);
  Result := True;
end;

{ dwc2_force_mode(hsotg, true) and dwc2_force_dr_mode for host mode. }
procedure ForceHostMode(Controller: PDwc2Controller);
var
  UsbConfig: LongWord;
begin
  if not Dwc2ModeIsOtg(Controller^.Hardware.OperatingMode) then
  begin
    { "required for some rockchip soc based platforms on their
      host-only dwc2" }
    SleepMilliseconds(50);
    Exit;
  end;
  UsbConfig := Read32(Controller, Dwc2UsbConfig);
  UsbConfig := (UsbConfig and not (UsbConfigForceHostMode or UsbConfigForceDeviceMode)) or UsbConfigForceHostMode;
  Write32(Controller, Dwc2UsbConfig, UsbConfig);
  WaitForMode(Controller, True);
end;

procedure FlushTxFifo(Controller: PDwc2Controller; Number: LongWord);
begin
  WaitBits(Controller, Dwc2ResetControl, ResetControlAhbIdle, True, ResetWaitMicroseconds);
  Write32(Controller, Dwc2ResetControl, ResetControlTxFifoFlush or
    ((Number shl ResetControlTxFifoNumberShift) and ResetControlTxFifoNumberMask));
  WaitBits(Controller, Dwc2ResetControl, ResetControlTxFifoFlush, False, ResetWaitMicroseconds);
  StallMicroseconds(1);
end;

procedure FlushRxFifo(Controller: PDwc2Controller);
begin
  WaitBits(Controller, Dwc2ResetControl, ResetControlAhbIdle, True, ResetWaitMicroseconds);
  Write32(Controller, Dwc2ResetControl, ResetControlRxFifoFlush);
  WaitBits(Controller, Dwc2ResetControl, ResetControlRxFifoFlush, False, ResetWaitMicroseconds);
  StallMicroseconds(1);
end;

procedure InitFsLsClock(Controller: PDwc2Controller);
var
  HostConfig: LongWord;
begin
  HostConfig := Read32(Controller, Dwc2HostConfig) and not HostConfigFsLsClockSelectMask;
  HostConfig := HostConfig or Dwc2FsLsClockSelect(Controller^.Hardware, Controller^.Params);
  Write32(Controller, Dwc2HostConfig, HostConfig);
end;

{ dwc2_phy_init with dwc2_fs_phy_init and dwc2_hs_phy_init. }
function PhyInit(Controller: PDwc2Controller; SelectPhy: Boolean): Boolean;
var
  UsbConfig, OldConfig, OtgControl, Timer: LongWord;
begin
  Result := True;
  if (Controller^.Params.Speed = SpeedParamFull) and (Controller^.Params.PhyType = PhyTypeFullSpeed) then
  begin
    UsbConfig := Read32(Controller, Dwc2UsbConfig);
    if (UsbConfig and UsbConfigPhySelect) = 0 then
    begin
      Write32(Controller, Dwc2UsbConfig, UsbConfig or UsbConfigPhySelect);
      Result := CoreReset(Controller);
    end;
    if IsHostMode(Controller) then
      InitFsLsClock(Controller);
  end
  else if SelectPhy then
  begin
    UsbConfig := Read32(Controller, Dwc2UsbConfig);
    OldConfig := UsbConfig;
    case Controller^.Params.PhyType of
      PhyTypeUlpi:
        begin
          UsbConfig := (UsbConfig or UsbConfigUlpiUtmiSelect) and not (UsbConfigPhyInterface16 or UsbConfigDdrSelect);
          if Controller^.Params.PhyUlpiDdr then
            UsbConfig := UsbConfig or UsbConfigDdrSelect;
          if Controller^.Params.OverCurrentDisable then
            UsbConfig := UsbConfig or UsbConfigUlpiInternalVbusIndicator or UsbConfigIndicatorPassThrough;
        end;
      PhyTypeUtmi:
        begin
          UsbConfig := UsbConfig and not (UsbConfigUlpiUtmiSelect or UsbConfigPhyInterface16);
          if Controller^.Params.PhyUtmiWidth = 16 then
            UsbConfig := UsbConfig or UsbConfigPhyInterface16;
        end;
    end;
    if UsbConfig <> OldConfig then
    begin
      Write32(Controller, Dwc2UsbConfig, UsbConfig);
      Result := CoreReset(Controller);
    end;
  end;
  { dwc2_set_clock_switch_timer. }
  if Dwc2ClockSwitchTimer(Controller^.Hardware, Controller^.Params, Timer) then
    Write32(Controller, Dwc2ResetControl, (Read32(Controller, Dwc2ResetControl) and
      not ResetControlClockSwitchTimerMask) or ((Timer shl ResetControlClockSwitchTimerShift) and
      ResetControlClockSwitchTimerMask));
  UsbConfig := Read32(Controller, Dwc2UsbConfig);
  if (Controller^.Params.PhyType = PhyTypeUlpi) and (Controller^.Hardware.FsPhyType = FsPhyDedicated) and
     Controller^.Params.UlpiFsLs then
    UsbConfig := UsbConfig or UsbConfigUlpiFsLs or UsbConfigUlpiClockSuspendM
  else
    UsbConfig := UsbConfig and not (UsbConfigUlpiFsLs or UsbConfigUlpiClockSuspendM);
  Write32(Controller, Dwc2UsbConfig, UsbConfig);
  if not Controller^.Params.ActivateIngenicOverCurrentDetection and IsHostMode(Controller) then
  begin
    OtgControl := Read32(Controller, Dwc2OtgControl);
    Write32(Controller, Dwc2OtgControl, OtgControl or OtgControlVbusValidOverrideEnable or
      OtgControlVbusValidOverrideValue);
  end;
end;

procedure WriteInterruptMask(Controller: PDwc2Controller; Mask: LongWord);
begin
  Controller^.InterruptMask := Mask;
  if not Controller^.InterruptsHeld then
    Write32(Controller, Dwc2InterruptMask, Mask);
end;

procedure EnableCommonInterrupts(Controller: PDwc2Controller);
var
  Mask: LongWord;
begin
  Write32(Controller, Dwc2OtgInterrupt, $FFFFFFFF);
  Write32(Controller, Dwc2InterruptStatus, $FFFFFFFF);
  Mask := InterruptModeMismatch or InterruptOtg;
  if not Controller^.Params.HostDma then
    Mask := Mask or InterruptRxFifoLevel;
  if not Controller^.Params.ExternalIdPinControl then
    Mask := Mask or InterruptConnectorIdChange;
  Mask := Mask or InterruptWakeup or InterruptUsbSuspend or InterruptSessionRequest;
  WriteInterruptMask(Controller, Mask);
end;

{ dwc2_core_init. }
function CoreInit(Controller: PDwc2Controller; InitialSetUp: Boolean): Boolean;
var
  UsbConfig, AhbConfig, OtgControl: LongWord;
begin
  UsbConfig := Read32(Controller, Dwc2UsbConfig);
  UsbConfig := UsbConfig and not (UsbConfigUlpiExternalVbusDrive or UsbConfigTermSelectDlinePulse);
  if Controller^.Params.PhyUlpiExternalVbus then
    UsbConfig := UsbConfig or UsbConfigUlpiExternalVbusDrive;
  if Controller^.Params.TermSelectDline then
    UsbConfig := UsbConfig or UsbConfigTermSelectDlinePulse;
  Write32(Controller, Dwc2UsbConfig, UsbConfig);
  if not InitialSetUp and not CoreReset(Controller) then
    Exit(False);
  if not PhyInit(Controller, InitialSetUp) then
    Exit(False);
  { dwc2_gahbcfg_init: internal DMA (an external DMA core was refused
    at the probe). }
  AhbConfig := Read32(Controller, Dwc2AhbConfig);
  if Controller^.Hardware.Architecture = ArchitectureInternalDma then
  begin
    if Controller^.Params.AhbConfig <> AhbConfigNotGiven then
      AhbConfig := (AhbConfig and AhbConfigControlMask) or (LongWord(Controller^.Params.AhbConfig) and
        not AhbConfigControlMask);
    if Controller^.Params.HostDma then
      AhbConfig := AhbConfig or AhbConfigDmaEnable
    else
      Controller^.Params.DescriptorDma := False;
  end;
  Write32(Controller, Dwc2AhbConfig, AhbConfig);
  { dwc2_gusbcfg_init. }
  UsbConfig := Read32(Controller, Dwc2UsbConfig) and not (UsbConfigHnpCapable or UsbConfigSrpCapable);
  case Controller^.Hardware.OperatingMode of
    OpModeHnpSrpCapable:
      begin
        if Controller^.Params.HnpSupport then
          UsbConfig := UsbConfig or UsbConfigHnpCapable;
        if Controller^.Params.SrpSupport then
          UsbConfig := UsbConfig or UsbConfigSrpCapable;
      end;
    OpModeSrpOnlyCapable, OpModeSrpCapableDevice, OpModeSrpCapableHost:
      if Controller^.Params.SrpSupport then
        UsbConfig := UsbConfig or UsbConfigSrpCapable;
  end;
  Write32(Controller, Dwc2UsbConfig, UsbConfig);
  OtgControl := Read32(Controller, Dwc2OtgControl) and not OtgControlOtgVersion;
  Write32(Controller, Dwc2OtgControl, OtgControl);
  EnableCommonInterrupts(Controller);
  Result := True;
end;

procedure EnableHostInterrupts(Controller: PDwc2Controller);
begin
  WriteInterruptMask(Controller, 0);
  Write32(Controller, Dwc2HostAllChannelsInterruptMask, 0);
  EnableCommonInterrupts(Controller);
  WriteInterruptMask(Controller, Controller^.InterruptMask or InterruptDisconnect or
    InterruptPort or InterruptHostChannel);
end;

procedure SetGlobalInterrupts(Controller: PDwc2Controller; Enabled: Boolean);
var
  AhbConfig: LongWord;
begin
  AhbConfig := Read32(Controller, Dwc2AhbConfig);
  if Enabled then
    AhbConfig := AhbConfig or AhbConfigGlobalInterruptEnable
  else
    AhbConfig := AhbConfig and not AhbConfigGlobalInterruptEnable;
  Write32(Controller, Dwc2AhbConfig, AhbConfig);
end;

{ dwc2_core_host_init. }
procedure CoreHostInit(Controller: PDwc2Controller);
var
  Value, RxDepth, NonPeriodic, Periodic, InfoBase, Index: LongWord;
begin
  Write32(Controller, Dwc2PowerClockGating, 0);
  InitFsLsClock(Controller);
  if (Controller^.Params.Speed = SpeedParamFull) or (Controller^.Params.Speed = SpeedParamLow) then
    Write32(Controller, Dwc2HostConfig, Read32(Controller, Dwc2HostConfig) or HostConfigFsLsSupportOnly);
  if Controller^.Params.ReloadControl then
    Write32(Controller, Dwc2HostFrameInterval, Read32(Controller, Dwc2HostFrameInterval) or FrameIntervalReloadControl);
  { dwc2_config_fifos. }
  if Controller^.Params.EnableDynamicFifo then
  begin
    if not Dwc2CalculateDynamicFifo(Controller^.Hardware, Controller^.Params) then
      ReportController(Controller, 'invalid FIFO sizes (the FIFO RAM is too small)');
    Dwc2FifoRegisterValues(Controller^.Params, RxDepth, NonPeriodic, Periodic, InfoBase);
    Write32(Controller, Dwc2RxFifoSize, (Read32(Controller, Dwc2RxFifoSize) and not RxFifoDepthMask) or RxDepth);
    Write32(Controller, Dwc2NonPeriodicTxFifoSize, NonPeriodic);
    Write32(Controller, Dwc2HostPeriodicTxFifoSize, Periodic);
    if Dwc2WritesEndpointInfoBase(Controller^.Hardware, Controller^.Params) then
      Write32(Controller, Dwc2DynamicFifoConfig, (Read32(Controller, Dwc2DynamicFifoConfig) and
        not DynamicFifoEndpointInfoBaseMask) or InfoBase);
  end;
  Write32(Controller, Dwc2OtgControl, Read32(Controller, Dwc2OtgControl) and not OtgControlHostSetHnpEnable);
  FlushTxFifo(Controller, AllTxFifos);
  FlushRxFifo(Controller);
  Write32(Controller, Dwc2OtgControl, Read32(Controller, Dwc2OtgControl) and not OtgControlHostSetHnpEnable);
  if Controller^.Params.HostChannels > 0 then
    for Index := 0 to Controller^.Params.HostChannels - 1 do
  begin
    Value := Read32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Index));
    if (Value and CharacteristicsEnable) <> 0 then
      Write32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Index),
        (Value and not (CharacteristicsEnable or CharacteristicsEndpointIn)) or CharacteristicsDisable);
  end;
  if Controller^.Params.HostChannels > 0 then
    for Index := 0 to Controller^.Params.HostChannels - 1 do
  begin
    Value := Read32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Index));
    if (Value and CharacteristicsEnable) <> 0 then
    begin
      Write32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Index),
        (Value or CharacteristicsEnable or CharacteristicsDisable) and not CharacteristicsEndpointIn);
      WaitBits(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Index), CharacteristicsEnable, False,
        ChannelHaltMicroseconds);
    end;
  end;
  { dwc2_enable_acg. }
  if Controller^.Hardware.ActiveClockGating and Controller^.Params.ActiveClockGating then
    Write32(Controller, Dwc2PowerClockGating1, Read32(Controller, Dwc2PowerClockGating1) or PowerClock1GateEnable);
  { The port's power (op_state A_HOST). }
  Value := ReadHostPort(Controller);
  if (Value and PortPower) = 0 then
    Write32(Controller, Dwc2HostPort, Value or PortPower);
  EnableHostInterrupts(Controller);
end;

{ --- The lists (hcd_queue.c) ---------------------------------------------------------- }

procedure ListRemove(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
var
  List: TDwc2List;
begin
  List := Endpoint^.List;
  if List = ListNone then
    Exit;
  if Endpoint^.Previous <> nil then
    Endpoint^.Previous^.Next := Endpoint^.Next
  else
    Controller^.ListHeads[List] := Endpoint^.Next;
  if Endpoint^.Next <> nil then
    Endpoint^.Next^.Previous := Endpoint^.Previous
  else
    Controller^.ListTails[List] := Endpoint^.Previous;
  Endpoint^.Previous := nil;
  Endpoint^.Next := nil;
  Endpoint^.List := ListNone;
end;

procedure ListAppend(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint; List: TDwc2List);
begin
  ListRemove(Controller, Endpoint);
  Endpoint^.List := List;
  Endpoint^.Previous := Controller^.ListTails[List];
  Endpoint^.Next := nil;
  if Controller^.ListTails[List] <> nil then
    Controller^.ListTails[List]^.Next := Endpoint
  else
    Controller^.ListHeads[List] := Endpoint;
  Controller^.ListTails[List] := Endpoint;
end;

function CurrentFrameNumber(Controller: PDwc2Controller): Word;
begin
  Result := Read32(Controller, Dwc2HostFrameNumber) and FrameNumberMask;
end;

function PortIsHighSpeed(Controller: PDwc2Controller): Boolean;
begin
  Result := ((Read32(Controller, Dwc2HostPort) and PortSpeedMask) shr PortSpeedShift) = PortSpeedHigh;
end;

procedure SetStartOfFrameInterrupt(Controller: PDwc2Controller; Enabled: Boolean);
var
  Mask: LongWord;
begin
  Mask := Controller^.InterruptMask;
  if Enabled then
    Mask := Mask or InterruptStartOfFrame
  else
    Mask := Mask and not InterruptStartOfFrame;
  if Mask <> Controller^.InterruptMask then
    WriteInterruptMask(Controller, Mask);
end;

{ The SOF interrupt is on while periodic endpoints are scheduled or
  non-periodic ones wait out their NAK holdoff (the wait timer). }
procedure UpdateStartOfFrameInterrupt(Controller: PDwc2Controller);
begin
  SetStartOfFrameInterrupt(Controller, (Controller^.PeriodicEndpointCount > 0) or
    (Controller^.ListHeads[ListNonPeriodicWaiting] <> nil));
end;

procedure DoUnreserve(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
var
  Index: Integer;
begin
  if not Endpoint^.UnreservePending then
    Exit;
  Endpoint^.UnreservePending := False;
  for Index := 0 to MaximumUnreservePending - 1 do
    if Controller^.Unreserving[Index] = Endpoint then
      Controller^.Unreserving[Index] := nil;
  Dec(Controller^.PeriodicMicroseconds, Endpoint^.Timing.HostMicroseconds);
  UnscheduleMicroframes(Endpoint^.Timing, @Controller^.HighSpeedMap);
end;

{ dwc2_unreserve_timer_fn for the endpoints whose 5 ms are up. }
procedure RunUnreserveTimers(Controller: PDwc2Controller);
var
  Index: Integer;
  Now: QWord;
begin
  Now := ClockTickCount;
  for Index := 0 to MaximumUnreservePending - 1 do
    if (Controller^.Unreserving[Index] <> nil) and (Controller^.Unreserving[Index]^.UnreserveAt <= Now) then
      DoUnreserve(Controller, Controller^.Unreserving[Index]);
end;

{ dwc2_do_reserve with the microframe scheduler. }
function DoReserve(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint): Boolean;
begin
  if not ScheduleMicroframes(Endpoint^.Timing, @Controller^.HighSpeedMap) then
    Exit(False);
  Inc(Controller^.PeriodicMicroseconds, Endpoint^.Timing.HostMicroseconds);
  PickFirstFrame(Endpoint^.Timing, CurrentFrameNumber(Controller));
  Result := True;
end;

{ dwc2_schedule_periodic. }
function SchedulePeriodic(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint): Boolean;
var
  Index: Integer;
begin
  if Endpoint^.MaximumPacket * Endpoint^.Multiplier > Controller^.Params.MaximumTransferSize then
    Exit(False);
  if not Endpoint^.UnreservePending then
  begin
    if not DoReserve(Controller, Endpoint) then
      Exit(False);
  end
  else
  begin
    for Index := 0 to MaximumUnreservePending - 1 do
      if Controller^.Unreserving[Index] = Endpoint then
        Controller^.Unreserving[Index] := nil;
    if FrameNumberLessOrEqual(Endpoint^.Timing.NextActiveFrame, Controller^.FrameNumber) then
      PickFirstFrame(Endpoint^.Timing, CurrentFrameNumber(Controller));
  end;
  Endpoint^.UnreservePending := False;
  ListAppend(Controller, Endpoint, ListPeriodicInactive);
  Result := True;
end;

{ dwc2_deschedule_periodic: the bandwidth kept 5 ms more. }
procedure DeschedulePeriodic(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
var
  Index: Integer;
begin
  Endpoint^.UnreservePending := True;
  Endpoint^.UnreserveAt := ClockTickCount + MillisecondsToTicks(UnreserveMilliseconds);
  ListRemove(Controller, Endpoint);
  for Index := 0 to MaximumUnreservePending - 1 do
    if Controller^.Unreserving[Index] = nil then
    begin
      Controller^.Unreserving[Index] := Endpoint;
      Exit;
    end;
  { No room to wait: given back now. }
  DoUnreserve(Controller, Endpoint);
end;

{ dwc2_hcd_qh_add. }
function QueueHeadAdd(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint): Boolean;
begin
  Result := True;
  if Endpoint^.List <> ListNone then
    Exit;
  if not Endpoint^.IsPeriodic then
  begin
    Endpoint^.Timing.StartActiveFrame := Controller^.FrameNumber;
    Endpoint^.Timing.NextActiveFrame := Controller^.FrameNumber;
    if Endpoint^.WantWait then
    begin
      Endpoint^.WaitUntil := ClockNanoseconds + RetryWaitNanoseconds;
      ListAppend(Controller, Endpoint, ListNonPeriodicWaiting);
      UpdateStartOfFrameInterrupt(Controller);
    end
    else
      ListAppend(Controller, Endpoint, ListNonPeriodicInactive);
    Exit;
  end;
  if not SchedulePeriodic(Controller, Endpoint) then
    Exit(False);
  Inc(Controller^.PeriodicEndpointCount);
  UpdateStartOfFrameInterrupt(Controller);
end;

{ dwc2_hcd_qh_unlink. }
procedure QueueHeadUnlink(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
begin
  if Endpoint^.List = ListNone then
    Exit;
  if not Endpoint^.IsPeriodic then
  begin
    if Controller^.NonPeriodicNext = Endpoint then
      Controller^.NonPeriodicNext := Endpoint^.Next;
    ListRemove(Controller, Endpoint);
    UpdateStartOfFrameInterrupt(Controller);
    Exit;
  end;
  DeschedulePeriodic(Controller, Endpoint);
  Dec(Controller^.PeriodicEndpointCount);
  UpdateStartOfFrameInterrupt(Controller);
end;

{ dwc2_hcd_qh_deactivate. }
procedure QueueHeadDeactivate(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint; NextPeriodicSplit: Boolean);
var
  Frame: Word;
begin
  if not Endpoint^.IsPeriodic then
  begin
    QueueHeadUnlink(Controller, Endpoint);
    if Endpoint^.Transfer <> nil then
      QueueHeadAdd(Controller, Endpoint);
    Exit;
  end;
  Frame := CurrentFrameNumber(Controller);
  if NextPeriodicSplit then
    NextForPeriodicSplit(Endpoint^.Timing, Frame)
  else
    NextPeriodicStart(Endpoint^.Timing, Frame);
  if Endpoint^.Transfer = nil then
  begin
    QueueHeadUnlink(Controller, Endpoint);
    Exit;
  end;
  if FrameNumberLessOrEqual(Endpoint^.Timing.NextActiveFrame, Controller^.FrameNumber) then
    ListAppend(Controller, Endpoint, ListPeriodicReady)
  else
    ListAppend(Controller, Endpoint, ListPeriodicInactive);
end;

{ dwc2_hcd_qtd_init. }
procedure InitializeTransfer(Endpoint: PDwc2Endpoint; Transfer: PDwc2Transfer);
begin
  Transfer^.Actual := 0;
  Transfer^.ErrorCount := 0;
  Transfer^.NakCount := 0;
  Transfer^.CompleteSplit := False;
  Transfer^.SplitPosition := SplitPositionAll;
  Transfer^.SplitOffset := 0;
  Transfer^.OutSplitCount := 0;
  Transfer^.InProcess := False;
  Transfer^.Result := ResultPending;
  Transfer^.FrameIndex := 0;
  if Endpoint^.EndpointType = EndpointControl then
  begin
    Transfer^.DataToggle := PidData1;
    Transfer^.ControlPhase := PhaseSetup;
  end;
end;

{ --- Channels (hcd.c) ---------------------------------------------------------------- }

procedure ChannelCleanup(Controller: PDwc2Controller; Channel: PDwc2Channel);
var
  Index, Kept: LongWord;
begin
  Channel^.XferStarted := False;
  if Channel^.InSplitOrder then
  begin
    Kept := 0;
    if Controller^.SplitOrderCount > 0 then
      for Index := 0 to Controller^.SplitOrderCount - 1 do
      if Controller^.SplitOrder[Index] <> Channel^.Number then
      begin
        Controller^.SplitOrder[Kept] := Controller^.SplitOrder[Index];
        Inc(Kept);
      end;
    Controller^.SplitOrderCount := Kept;
    Channel^.InSplitOrder := False;
  end;
  Write32(Controller, ChannelRegister(Dwc2ChannelInterruptMaskBase, Channel^.Number), 0);
  Write32(Controller, ChannelRegister(Dwc2ChannelInterruptBase, Channel^.Number), (LongWord($FFFFFFFF) xor ChannelInterruptReserved));
end;

procedure DisableChannelInterrupt(Controller: PDwc2Controller; Channel: PDwc2Channel; Bits: LongWord);
var
  Offset: LongWord;
begin
  Offset := ChannelRegister(Dwc2ChannelInterruptMaskBase, Channel^.Number);
  Write32(Controller, Offset, Read32(Controller, Offset) and not Bits);
end;

{ dwc2_hc_enable_dma_ints with dwc2_hc_enable_ints. }
procedure EnableChannelInterrupts(Controller: PDwc2Controller; Channel: PDwc2Channel);
var
  Mask: LongWord;
begin
  Mask := ChannelHalted or ChannelAhbError;
  if Channel^.ErrorState and not Channel^.DoSplit and (Channel^.EndpointType <> EndpointIsochronous) then
  begin
    Mask := Mask or ChannelAck;
    if Channel^.IsInput then
    begin
      Mask := Mask or ChannelDataToggleError;
      if Channel^.EndpointType <> EndpointInterrupt then
        Mask := Mask or ChannelNak;
    end;
  end;
  Write32(Controller, ChannelRegister(Dwc2ChannelInterruptMaskBase, Channel^.Number), Mask);
  Write32(Controller, Dwc2HostAllChannelsInterruptMask, Read32(Controller, Dwc2HostAllChannelsInterruptMask) or
    (LongWord(1) shl Channel^.Number));
  if (Controller^.InterruptMask and InterruptHostChannel) = 0 then
    WriteInterruptMask(Controller, Controller^.InterruptMask or InterruptHostChannel);
end;

{ dwc2_hc_init. }
procedure ChannelInit(Controller: PDwc2Controller; Channel: PDwc2Channel);
var
  Characteristics, Split: LongWord;
begin
  Write32(Controller, ChannelRegister(Dwc2ChannelInterruptBase, Channel^.Number), (LongWord($FFFFFFFF) xor ChannelInterruptReserved));
  EnableChannelInterrupts(Controller, Channel);
  Characteristics := ((Channel^.DeviceAddress shl CharacteristicsDeviceAddressShift) and
    CharacteristicsDeviceAddressMask) or ((Channel^.EndpointNumber shl CharacteristicsEndpointNumberShift) and
    CharacteristicsEndpointNumberMask) or ((Channel^.EndpointType shl CharacteristicsEndpointTypeShift) and
    CharacteristicsEndpointTypeMask) or (Channel^.MaximumPacket and CharacteristicsMaximumPacketMask);
  if Channel^.IsInput then
    Characteristics := Characteristics or CharacteristicsEndpointIn;
  if Channel^.Speed = UsbSpeedLow then
    Characteristics := Characteristics or CharacteristicsLowSpeedDevice;
  Write32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Channel^.Number), Characteristics);
  Split := 0;
  if Channel^.DoSplit then
  begin
    if Channel^.CompleteSplit then
      Split := SplitCompleteSplit;
    Split := Split or ((Channel^.TransactionPosition shl SplitTransactionPositionShift) and
      SplitTransactionPositionMask) or ((Channel^.HubAddress shl SplitHubAddressShift) and SplitHubAddressMask) or
      (Channel^.HubPort and SplitPortAddressMask);
  end;
  Write32(Controller, ChannelRegister(Dwc2ChannelSplitBase, Channel^.Number), Split);
end;

{ dwc2_hcd_get_future_frame_number. }
function FutureFrameNumber(Controller: PDwc2Controller; Microseconds: LongWord): Word;
var
  PerFrame, Frame, Remaining, Interval, Clocks: LongWord;
begin
  if (Read32(Controller, Dwc2HostPort) and PortSpeedMask) <> 0 then
    PerFrame := 1000
  else
    PerFrame := 125;
  Frame := Read32(Controller, Dwc2HostFrameNumber);
  Remaining := (Frame and FrameRemainingMask) shr FrameRemainingShift;
  Frame := Frame and Drivers.Dwc2Registers.FrameNumberMask;
  Interval := Read32(Controller, Dwc2HostFrameInterval) and FrameIntervalMask;
  if Interval = 0 then
    Exit(Frame);
  Clocks := (Interval - Remaining) + (Interval * Microseconds + PerFrame - 1) div PerFrame;
  Result := FrameNumberIncrement(Frame, Clocks div Interval);
end;

{ dwc2_hc_set_even_odd_frame. }
procedure SetEvenOddFrame(Controller: PDwc2Controller; Channel: PDwc2Channel; var Characteristics: LongWord);
var
  HostSpeed, FifoSpace, BytesInFifo, Microseconds: LongWord;
  Frame, WireFrame: Word;
  Endpoint: PDwc2Endpoint;
begin
  if (Channel^.EndpointType <> EndpointInterrupt) and (Channel^.EndpointType <> EndpointIsochronous) then
    Exit;
  Endpoint := Channel^.Endpoint;
  if (Channel^.Speed <> UsbSpeedHigh) and not Channel^.DoSplit then
    HostSpeed := Channel^.Speed
  else
    HostSpeed := UsbSpeedHigh;
  FifoSpace := Read32(Controller, Dwc2HostPeriodicTxStatus) and TxStatusFifoSpaceMask;
  if Controller^.Params.HostPeriodicTxFifoSize > FifoSpace then
    BytesInFifo := 4 * (Controller^.Params.HostPeriodicTxFifoSize - FifoSpace)
  else
    BytesInFifo := 0;
  Microseconds := NanosecondsToMicroseconds(UsbBusTimeNanoseconds(HostSpeed, False, False,
    Channel^.XferLength + BytesInFifo));
  Frame := FutureFrameNumber(Controller, Microseconds);
  WireFrame := FrameNumberIncrement(Endpoint^.Timing.NextActiveFrame, 1);
  if FrameNumberGreater(Frame, WireFrame) then
  begin
    WireFrame := Frame;
    Endpoint^.Timing.NextActiveFrame := FrameNumberDecrement(Frame, 1);
  end;
  if (WireFrame and 1) <> 0 then
    Characteristics := Characteristics or CharacteristicsOddFrame
  else
    Characteristics := Characteristics and not CharacteristicsOddFrame;
end;

{ dwc2_set_pid_isoc. }
procedure SetIsochronousPid(Channel: PDwc2Channel);
begin
  if Channel^.Speed = UsbSpeedHigh then
  begin
    if Channel^.IsInput then
    begin
      if Channel^.MultiCount = 1 then
        Channel^.DataPidStart := PidData0
      else if Channel^.MultiCount = 2 then
        Channel^.DataPidStart := PidData1
      else
        Channel^.DataPidStart := PidData2;
    end
    else if Channel^.MultiCount = 1 then
      Channel^.DataPidStart := PidData0
    else
      Channel^.DataPidStart := PidMdata;
  end
  else
    Channel^.DataPidStart := PidData0;
end;

{ dwc2_hc_start_transfer, buffer DMA. }
procedure ChannelStartTransfer(Controller: PDwc2Controller; Channel: PDwc2Channel);
var
  TransferSize, PacketCount, MultiCount, Characteristics, Split, Periodic: LongWord;
begin
  TransferSize := 0;
  if Channel^.DoPing then
    TransferSize := TransferSizeDoPing;
  if Channel^.DoSplit then
  begin
    PacketCount := 1;
    if Channel^.CompleteSplit and not Channel^.IsInput then
      Channel^.XferLength := 0
    else if Channel^.IsInput or (Channel^.XferLength > Channel^.MaximumPacket) then
      Channel^.XferLength := Channel^.MaximumPacket
    else if not Channel^.IsInput and (Channel^.XferLength > SplitBytesPerMicroframe) then
      Channel^.XferLength := SplitBytesPerMicroframe;
    TransferSize := TransferSize or (Channel^.XferLength and TransferSizeBytesMask);
    if (Channel^.EndpointType = EndpointInterrupt) or (Channel^.EndpointType = EndpointIsochronous) then
      MultiCount := 3
    else
      MultiCount := 1;
  end
  else
  begin
    if (Channel^.EndpointType = EndpointInterrupt) or (Channel^.EndpointType = EndpointIsochronous) then
    begin
      Periodic := Channel^.MultiCount * Channel^.MaximumPacket;
      if Channel^.XferLength > Periodic then
        Channel^.XferLength := Periodic;
    end
    else if Channel^.XferLength > Controller^.Params.MaximumTransferSize then
      Channel^.XferLength := Controller^.Params.MaximumTransferSize - Channel^.MaximumPacket + 1;
    if Channel^.XferLength > 0 then
    begin
      PacketCount := (Channel^.XferLength + Channel^.MaximumPacket - 1) div Channel^.MaximumPacket;
      if PacketCount > Controller^.Params.MaximumPacketCount then
      begin
        PacketCount := Controller^.Params.MaximumPacketCount;
        Channel^.XferLength := PacketCount * Channel^.MaximumPacket;
      end
      else if Channel^.IsInput then
        Channel^.XferLength := PacketCount * Channel^.MaximumPacket;
    end
    else
      PacketCount := 1;
    if (Channel^.EndpointType = EndpointInterrupt) or (Channel^.EndpointType = EndpointIsochronous) then
      Channel^.MultiCount := PacketCount;
    if Channel^.EndpointType = EndpointIsochronous then
      SetIsochronousPid(Channel);
    TransferSize := TransferSize or (Channel^.XferLength and TransferSizeBytesMask);
    MultiCount := Channel^.MultiCount;
  end;
  Channel^.StartPacketCount := PacketCount;
  TransferSize := TransferSize or ((PacketCount shl TransferSizePacketCountShift) and TransferSizePacketCountMask) or
    ((Channel^.DataPidStart shl TransferSizePidShift) and TransferSizePidMask);
  Write32(Controller, ChannelRegister(Dwc2ChannelTransferSizeBase, Channel^.Number), TransferSize);
  Write32(Controller, ChannelRegister(Dwc2ChannelDmaBase, Channel^.Number), Channel^.XferBus);
  if Channel^.DoSplit then
  begin
    Split := Read32(Controller, ChannelRegister(Dwc2ChannelSplitBase, Channel^.Number));
    Write32(Controller, ChannelRegister(Dwc2ChannelSplitBase, Channel^.Number), Split or SplitEnable);
    { split_order: splits are looked at first, in the order started. }
    if not Channel^.InSplitOrder and (Controller^.SplitOrderCount < MaximumHostChannels) then
    begin
      Controller^.SplitOrder[Controller^.SplitOrderCount] := Channel^.Number;
      Inc(Controller^.SplitOrderCount);
      Channel^.InSplitOrder := True;
    end;
  end;
  Characteristics := Read32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Channel^.Number));
  Characteristics := (Characteristics and not CharacteristicsMultiCountMask) or
    ((MultiCount shl CharacteristicsMultiCountShift) and CharacteristicsMultiCountMask);
  SetEvenOddFrame(Controller, Channel, Characteristics);
  Characteristics := (Characteristics or CharacteristicsEnable) and not CharacteristicsDisable;
  Write32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Channel^.Number), Characteristics);
  Channel^.XferStarted := True;
end;

{ dwc2_hc_halt, buffer DMA. }
procedure ChannelHalt(Controller: PDwc2Controller; Channel: PDwc2Channel; Status: TDwc2HaltStatus);
var
  Characteristics: LongWord;
begin
  if (Status = HaltDequeue) or (Status = HaltAhbError) then
  begin
    Write32(Controller, ChannelRegister(Dwc2ChannelInterruptMaskBase, Channel^.Number), ChannelHalted);
    Write32(Controller, ChannelRegister(Dwc2ChannelInterruptBase, Channel^.Number), (LongWord($FFFFFFFF) xor ChannelHalted));
    Channel^.HaltStatus := Status;
    Characteristics := Read32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Channel^.Number));
    if (Characteristics and CharacteristicsEnable) = 0 then
      Exit;
  end;
  if Channel^.HaltPending then
    Exit;
  Characteristics := Read32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Channel^.Number));
  Characteristics := Characteristics or CharacteristicsEnable or CharacteristicsDisable;
  Write32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Channel^.Number), Characteristics);
  Channel^.HaltStatus := Status;
  Channel^.HaltPending := True;
end;

{ dwc2_assign_and_init_hc (with dwc2_hc_init_split and
  dwc2_hc_init_xfer). }
function AssignChannel(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint): Boolean;
var
  Channel: PDwc2Channel;
  Transfer: PDwc2Transfer;
  Index: LongWord;
  Frame: PDwc2IsoFrame;
begin
  Result := False;
  Transfer := Endpoint^.Transfer;
  if Transfer = nil then
    Exit;
  Channel := nil;
  if Controller^.Params.HostChannels > 0 then
    for Index := 0 to Controller^.Params.HostChannels - 1 do
    if Controller^.Channels[Index].IsFree then
    begin
      Channel := @Controller^.Channels[Index];
      Break;
    end;
  if Channel = nil then
    Exit;
  Channel^.IsFree := False;
  Endpoint^.Channel := Channel;
  Transfer^.InProcess := True;
  Channel^.DeviceAddress := Endpoint^.Device^.SlotId;
  Channel^.EndpointNumber := Endpoint^.Number;
  Channel^.Speed := Endpoint^.Device^.Speed;
  Channel^.MaximumPacket := Endpoint^.MaximumPacket;
  Channel^.XferStarted := False;
  Channel^.HaltStatus := HaltNone;
  Channel^.ErrorState := Transfer^.ErrorCount > 0;
  Channel^.HaltPending := False;
  Channel^.IsInput := Endpoint^.IsInput;
  Channel^.DoPing := not Channel^.IsInput and Endpoint^.PingState;
  Channel^.DataPidStart := Endpoint^.DataToggle;
  Channel^.MultiCount := 1;
  if (Transfer^.Actual > Transfer^.Length) and not Endpoint^.IsInput then
    Transfer^.Actual := Transfer^.Length;
  Channel^.XferBus := Transfer^.Bus + Transfer^.Actual;
  Channel^.XferLength := Transfer^.Length - Transfer^.Actual;
  Channel^.DoSplit := Endpoint^.DoSplit;
  if Channel^.DoSplit then
  begin
    Channel^.TransactionPosition := Transfer^.SplitPosition;
    Channel^.CompleteSplit := Transfer^.CompleteSplit;
    Channel^.HubAddress := Endpoint^.HubAddress;
    Channel^.HubPort := Endpoint^.HubPort;
  end
  else
    Channel^.CompleteSplit := False;
  Channel^.EndpointType := Endpoint^.EndpointType;
  case Endpoint^.EndpointType of
    EndpointControl:
      case Transfer^.ControlPhase of
        PhaseSetup:
          begin
            Channel^.DoPing := False;
            Channel^.IsInput := False;
            Channel^.DataPidStart := PidSetup;
            Channel^.XferBus := Transfer^.SetupBus;
            Channel^.XferLength := 8;
          end;
        PhaseData:
          Channel^.DataPidStart := Transfer^.DataToggle;
        PhaseStatus:
          begin
            if Transfer^.Length = 0 then
              Channel^.IsInput := True
            else
              Channel^.IsInput := not Endpoint^.IsInput;
            if Channel^.IsInput then
              Channel^.DoPing := False;
            Channel^.DataPidStart := PidData1;
            Channel^.XferLength := 0;
            Channel^.XferBus := Controller^.StatusDma.DeviceAddress;
          end;
      end;
    EndpointIsochronous:
      begin
        Frame := @Transfer^.Frames[Transfer^.FrameIndex];
        Frame^.Failed := False;
        Frame^.Missed := False;
        Channel^.XferBus := Frame^.Bus + Transfer^.SplitOffset;
        Channel^.XferLength := Frame^.Length - Transfer^.SplitOffset;
        if Channel^.TransactionPosition = SplitPositionAll then
        begin
          if Channel^.XferLength <= SplitBytesPerMicroframe then
            Channel^.TransactionPosition := SplitPositionAll
          else
            Channel^.TransactionPosition := SplitPositionBegin;
        end;
      end;
  end;
  if (Endpoint^.EndpointType = EndpointInterrupt) or (Endpoint^.EndpointType = EndpointIsochronous) then
    Channel^.MultiCount := Endpoint^.Multiplier;
  Channel^.Endpoint := Endpoint;
  ChannelInit(Controller, Channel);
  Result := True;
end;

{ dwc2_hcd_select_transactions (with the microframe scheduler). }
function SelectTransactions(Controller: PDwc2Controller): Boolean;
var
  Endpoint, Following: PDwc2Endpoint;
begin
  Result := False;
  Endpoint := Controller^.ListHeads[ListPeriodicReady];
  while Endpoint <> nil do
  begin
    if Controller^.AvailableChannels <= 1 then
      Break;
    Dec(Controller^.AvailableChannels);
    Following := Endpoint^.Next;
    if not AssignChannel(Controller, Endpoint) then
    begin
      Inc(Controller^.AvailableChannels);
      Break;
    end;
    ListAppend(Controller, Endpoint, ListPeriodicAssigned);
    Result := True;
    Endpoint := Following;
  end;
  Endpoint := Controller^.ListHeads[ListNonPeriodicInactive];
  while Endpoint <> nil do
  begin
    if Controller^.AvailableChannels < 1 then
      Break;
    Dec(Controller^.AvailableChannels);
    Following := Endpoint^.Next;
    if not AssignChannel(Controller, Endpoint) then
    begin
      Inc(Controller^.AvailableChannels);
      Break;
    end;
    ListAppend(Controller, Endpoint, ListNonPeriodicActive);
    Result := True;
    Endpoint := Following;
  end;
end;

{ dwc2_hcd_queue_transactions, buffer DMA: every assigned periodic
  channel and every active non-periodic one not started yet is
  started (dwc2_queue_transaction). }
procedure QueueTransactions(Controller: PDwc2Controller);
var
  Endpoint, Following: PDwc2Endpoint;
begin
  Endpoint := Controller^.ListHeads[ListPeriodicAssigned];
  while Endpoint <> nil do
  begin
    Following := Endpoint^.Next;
    if (Endpoint^.Channel <> nil) and not Endpoint^.Channel^.XferStarted then
      ChannelStartTransfer(Controller, Endpoint^.Channel);
    ListAppend(Controller, Endpoint, ListPeriodicQueued);
    Endpoint := Following;
  end;
  Endpoint := Controller^.ListHeads[ListNonPeriodicActive];
  while Endpoint <> nil do
  begin
    if (Endpoint^.Channel <> nil) and not Endpoint^.Channel^.XferStarted then
      ChannelStartTransfer(Controller, Endpoint^.Channel);
    Endpoint := Endpoint^.Next;
  end;
  Controller^.NonPeriodicNext := Controller^.ListHeads[ListNonPeriodicActive];
end;

procedure Schedule(Controller: PDwc2Controller);
begin
  if Controller^.IsDead or Controller^.IsStopped then
    Exit;
  if SelectTransactions(Controller) then
    QueueTransactions(Controller);
end;

{ --- Completions -------------------------------------------------------------------- }

procedure RefillIsochronous(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint); forward;

{ dwc2_host_complete: the transfer's result; its waiter woken. A pipe's
  report and an isochronous stream's packets are given back once the
  channel is let go (FinishEndpoint). }
procedure HostComplete(Controller: PDwc2Controller; Transfer: PDwc2Transfer; Result: TDwc2Result);
begin
  if Transfer = nil then
    Exit;
  if Transfer^.Result = ResultPending then
    Transfer^.Result := Result;
end;

{ The isochronous packets done so far go back to the class driver. }
procedure GiveBackIsochronous(Endpoint: PDwc2Endpoint; Count: LongWord; Stopped: Boolean);
var
  Index: LongWord;
  Frame: PDwc2IsoFrame;
  Status: TIsochronousPacketStatus;
begin
  if Count = 0 then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    Frame := @Endpoint^.IsoFrames[Index];
    if Stopped then
      Status := IsochronousPacketStopped
    else if Frame^.Missed then
      Status := IsochronousPacketMissed
    else if Frame^.Failed then
      Status := IsochronousPacketFailed
    else
      Status := IsochronousPacketDone;
    if Endpoint^.Routines.PacketDone <> nil then
      Endpoint^.Routines.PacketDone(Endpoint^.RoutinesContext, Frame^.Tag, Status, Frame^.Actual);
  end;
end;

{ What is done with an endpoint whose transfer ended, after its
  channel went (the class driver's completion of Linux): a synchronous
  waiter woken, a pipe's report handed over and its read queued again,
  an isochronous stream's packets given back and more pulled. }
procedure FinishEndpoint(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
var
  Transfer: PDwc2Transfer;
  Device: PDwc2Device;
begin
  Transfer := @Endpoint^.Own;
  Device := Endpoint^.Device;
  if (Endpoint^.Transfer <> nil) or (Transfer^.Result = ResultPending) then
    Exit;
  if Endpoint^.IsIsochronous then
  begin
    GiveBackIsochronous(Endpoint, Transfer^.FrameCount, False);
    Transfer^.FrameCount := 0;
    Transfer^.Result := ResultPending;
    RefillIsochronous(Controller, Endpoint);
    Exit;
  end;
  if Endpoint^.IsPipe then
  begin
    if Transfer^.Result = ResultDone then
    begin
      Endpoint^.PipeFailures := 0;
      if (Endpoint^.Handler <> nil) and (Transfer^.Actual > 0) then
        Endpoint^.Handler(Device, Endpoint^.PipeDma.Address, Transfer^.Actual, Endpoint^.HandlerContext);
    end
    else
      Inc(Endpoint^.PipeFailures);
    Transfer^.Result := ResultPending;
    if Device^.IsGone or not Endpoint^.IsPipe or Endpoint^.Held or (Endpoint^.PipeFailures > 3) then
      Exit;
    if Transfer^.Result = ResultPending then
    begin
      Transfer^.Bus := Endpoint^.PipeDma.DeviceAddress;
      Transfer^.Length := Endpoint^.PipeLength;
      InitializeTransfer(Endpoint, Transfer);
      Endpoint^.Transfer := Transfer;
      QueueHeadAdd(Controller, Endpoint);
    end;
    Exit;
  end;
  SignalEvent(Device^.TransferDone);
end;

{ dwc2_deactivate_qh. }
procedure DeactivateQueueHead(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint; FreeTransfer: Boolean);
var
  ContinueSplit: Boolean;
  Transfer: PDwc2Transfer;
begin
  ContinueSplit := False;
  Transfer := Endpoint^.Transfer;
  if Transfer <> nil then
  begin
    Transfer^.InProcess := False;
    if Transfer^.CompleteSplit then
      ContinueSplit := True
    else if (Transfer^.SplitPosition = SplitPositionMid) or (Transfer^.SplitPosition = SplitPositionEnd) then
      ContinueSplit := True;
    if FreeTransfer then
    begin
      Endpoint^.Transfer := nil;
      ContinueSplit := False;
    end;
  end;
  Endpoint^.Channel := nil;
  QueueHeadDeactivate(Controller, Endpoint, ContinueSplit);
end;

{ dwc2_release_channel. }
procedure ReleaseChannel(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer;
  Status: TDwc2HaltStatus);
var
  FreeTransfer: Boolean;
  Endpoint: PDwc2Endpoint;
begin
  FreeTransfer := False;
  Endpoint := Channel^.Endpoint;
  case Status of
    HaltUrbComplete, HaltAhbError, HaltStall, HaltBabble:
      FreeTransfer := True;
    HaltTransactionError:
      if (Transfer <> nil) and (Transfer^.ErrorCount >= 3) then
      begin
        FreeTransfer := True;
        HostComplete(Controller, Transfer, ResultFailed);
      end;
    HaltPeriodicIncomplete:
      begin
        FreeTransfer := True;
        HostComplete(Controller, Transfer, ResultFailed);
      end;
  end;
  if Status <> HaltDequeue then
    DeactivateQueueHead(Controller, Endpoint, FreeTransfer);
  ChannelCleanup(Controller, Channel);
  Channel^.IsFree := True;
  Channel^.Endpoint := nil;
  Inc(Controller^.AvailableChannels);
  Write32(Controller, Dwc2HostAllChannelsInterruptMask, Read32(Controller, Dwc2HostAllChannelsInterruptMask) and
    not (LongWord(1) shl Channel^.Number));
  if (Status <> HaltDequeue) and (Endpoint <> nil) then
    FinishEndpoint(Controller, Endpoint);
  Schedule(Controller);
end;

{ dwc2_halt_channel, buffer DMA: the channel halted already. }
procedure HaltChannel(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer;
  Status: TDwc2HaltStatus);
begin
  ReleaseChannel(Controller, Channel, Transfer, Status);
end;

{ dwc2_get_actual_xfer_length. }
function ActualLength(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer;
  Status: TDwc2HaltStatus; out ShortRead: Boolean): LongWord;
var
  Size, Count: LongWord;
begin
  ShortRead := False;
  Size := Read32(Controller, ChannelRegister(Dwc2ChannelTransferSizeBase, Channel^.Number));
  if Status = HaltComplete then
  begin
    if Channel^.IsInput then
    begin
      Count := Size and TransferSizeBytesMask;
      if Count > Channel^.XferLength then
        Count := Channel^.XferLength;
      Result := Channel^.XferLength - Count;
      ShortRead := Count <> 0;
    end
    else if Channel^.Endpoint^.DoSplit then
      Result := Transfer^.OutSplitCount
    else
      Result := Channel^.XferLength;
  end
  else
  begin
    Count := (Size and TransferSizePacketCountMask) shr TransferSizePacketCountShift;
    if Count > Channel^.StartPacketCount then
      Count := Channel^.StartPacketCount;
    Result := (Channel^.StartPacketCount - Count) * Channel^.MaximumPacket;
  end;
end;

{ dwc2_update_urb_state: True when the transfer is done. }
function UpdateTransferState(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer): Boolean;
var
  Length: LongWord;
  ShortRead: Boolean;
begin
  Length := ActualLength(Controller, Channel, Transfer, HaltComplete, ShortRead);
  if Transfer^.Actual + Length > Transfer^.Length then
    Length := Transfer^.Length - Transfer^.Actual;
  Inc(Transfer^.Actual, Length);
  Result := ShortRead or (Transfer^.Actual >= Transfer^.Length);
  if Result then
    HostComplete(Controller, Transfer, ResultDone);
end;

{ dwc2_update_urb_state_abn. }
procedure UpdateTransferStateAbnormal(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer;
  Status: TDwc2HaltStatus);
var
  Length: LongWord;
  ShortRead: Boolean;
begin
  Length := ActualLength(Controller, Channel, Transfer, Status, ShortRead);
  if Transfer^.Actual + Length > Transfer^.Length then
    Length := Transfer^.Length - Transfer^.Actual;
  Inc(Transfer^.Actual, Length);
end;

{ dwc2_hcd_save_data_toggle. }
procedure SaveDataToggle(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
var
  Pid, Toggle: LongWord;
begin
  Pid := (Read32(Controller, ChannelRegister(Dwc2ChannelTransferSizeBase, Channel^.Number)) and
    TransferSizePidMask) shr TransferSizePidShift;
  if Pid = PidData0 then
    Toggle := PidData0
  else
    Toggle := PidData1;
  if Channel^.EndpointType <> EndpointControl then
    Channel^.Endpoint^.DataToggle := Toggle
  else
    Transfer^.DataToggle := Toggle;
end;

{ dwc2_update_isoc_urb_state. }
function UpdateIsochronousState(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer;
  Status: TDwc2HaltStatus): TDwc2HaltStatus;
var
  Frame: PDwc2IsoFrame;
  ShortRead: Boolean;
begin
  Frame := @Transfer^.Frames[Transfer^.FrameIndex];
  case Status of
    HaltComplete:
      Frame^.Actual := ActualLength(Controller, Channel, Transfer, Status, ShortRead);
    HaltFrameOverrun:
      begin
        Frame^.Missed := True;
        Frame^.Actual := 0;
      end;
    HaltBabble:
      Frame^.Failed := True;
    HaltTransactionError:
      begin
        Frame^.Failed := True;
        Frame^.Actual := ActualLength(Controller, Channel, Transfer, Status, ShortRead);
        if Channel^.Endpoint^.DoSplit and Channel^.IsInput then
        begin
          Transfer^.CompleteSplit := False;
          Transfer^.SplitOffset := 0;
        end;
      end;
  end;
  Inc(Transfer^.FrameIndex);
  if Transfer^.FrameIndex >= Transfer^.FrameCount then
  begin
    HostComplete(Controller, Transfer, ResultDone);
    Result := HaltUrbComplete;
  end
  else
    Result := HaltComplete;
end;

procedure CompleteNonPeriodic(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer;
  Status: TDwc2HaltStatus);
begin
  Transfer^.ErrorCount := 0;
  if (Channel^.RawInterrupt and ChannelNyet) <> 0 then
    Channel^.Endpoint^.PingState := True;
  ReleaseChannel(Controller, Channel, Transfer, Status);
end;

procedure CompletePeriodic(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer;
  Status: TDwc2HaltStatus);
begin
  Transfer^.ErrorCount := 0;
  ReleaseChannel(Controller, Channel, Transfer, Status);
end;

{ dwc2_xfercomp_isoc_split_in: True if the channel was let go. }
function TransferCompleteIsochronousSplitIn(Controller: PDwc2Controller; Channel: PDwc2Channel;
  Transfer: PDwc2Transfer): Boolean;
var
  Frame: PDwc2IsoFrame;
  Length, Pid: LongWord;
  ShortRead: Boolean;
begin
  Frame := @Transfer^.Frames[Transfer^.FrameIndex];
  Length := ActualLength(Controller, Channel, Transfer, HaltComplete, ShortRead);
  if (Length = 0) and (Transfer^.SplitOffset = 0) then
  begin
    Transfer^.CompleteSplit := False;
    Exit(False);
  end;
  Inc(Frame^.Actual, Length);
  Inc(Transfer^.SplitOffset, Length);
  Pid := (Read32(Controller, ChannelRegister(Dwc2ChannelTransferSizeBase, Channel^.Number)) and
    TransferSizePidMask) shr TransferSizePidShift;
  if (Frame^.Actual >= Frame^.Length) or (Pid = 0) then
  begin
    Inc(Transfer^.FrameIndex);
    Transfer^.CompleteSplit := False;
    Transfer^.SplitOffset := 0;
  end;
  if Transfer^.FrameIndex >= Transfer^.FrameCount then
  begin
    HostComplete(Controller, Transfer, ResultDone);
    ReleaseChannel(Controller, Channel, Transfer, HaltUrbComplete);
  end
  else
    ReleaseChannel(Controller, Channel, Transfer, HaltNone);
  Result := True;
end;

procedure ChannelAckInterrupt(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer); forward;

{ dwc2_hc_xfercomp_intr. }
procedure HandleTransferComplete(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
var
  Status: TDwc2HaltStatus;
  Done: Boolean;
  Endpoint: PDwc2Endpoint;
begin
  Endpoint := Channel^.Endpoint;
  Status := HaltComplete;
  if Endpoint^.DoSplit then
  begin
    if (Channel^.EndpointType = EndpointIsochronous) and Channel^.IsInput then
    begin
      if Transfer^.CompleteSplit and TransferCompleteIsochronousSplitIn(Controller, Channel, Transfer) then
        Exit;
    end
    else
      Transfer^.CompleteSplit := False;
  end;
  case Endpoint^.EndpointType of
    EndpointControl:
      begin
        case Transfer^.ControlPhase of
          PhaseSetup:
            if Transfer^.Length > 0 then
              Transfer^.ControlPhase := PhaseData
            else
              Transfer^.ControlPhase := PhaseStatus;
          PhaseData:
            begin
              Done := UpdateTransferState(Controller, Channel, Transfer);
              if Done then
              begin
                { Not done yet: the status stage is to come. }
                Transfer^.Result := ResultPending;
                Transfer^.ControlPhase := PhaseStatus;
              end
              else
                SaveDataToggle(Controller, Channel, Transfer);
            end;
          PhaseStatus:
            begin
              HostComplete(Controller, Transfer, ResultDone);
              Status := HaltUrbComplete;
            end;
        end;
        CompleteNonPeriodic(Controller, Channel, Transfer, Status);
      end;
    EndpointBulk:
      begin
        if UpdateTransferState(Controller, Channel, Transfer) then
          Status := HaltUrbComplete;
        SaveDataToggle(Controller, Channel, Transfer);
        CompleteNonPeriodic(Controller, Channel, Transfer, Status);
      end;
    EndpointInterrupt:
      begin
        if UpdateTransferState(Controller, Channel, Transfer) then
          Status := HaltUrbComplete;
        SaveDataToggle(Controller, Channel, Transfer);
        CompletePeriodic(Controller, Channel, Transfer, Status);
      end;
    EndpointIsochronous:
      begin
        if Transfer^.SplitPosition = SplitPositionAll then
          Status := UpdateIsochronousState(Controller, Channel, Transfer, HaltComplete);
        CompletePeriodic(Controller, Channel, Transfer, Status);
      end;
  end;
end;

procedure ChannelStallInterrupt(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
begin
  case Channel^.Endpoint^.EndpointType of
    EndpointControl:
      HostComplete(Controller, Transfer, ResultStalled);
    EndpointBulk, EndpointInterrupt:
      begin
        HostComplete(Controller, Transfer, ResultStalled);
        Channel^.Endpoint^.DataToggle := PidData0;
      end;
  end;
  HaltChannel(Controller, Channel, Transfer, HaltStall);
end;

procedure ChannelNakInterrupt(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
begin
  if Channel^.DoSplit then
  begin
    if Channel^.CompleteSplit then
      Transfer^.ErrorCount := 0;
    Transfer^.CompleteSplit := False;
    Inc(Transfer^.NakCount);
    Channel^.Endpoint^.WantWait := (Transfer^.NakCount >= NaksBeforeDelay) and
      not ((Channel^.EndpointType = EndpointControl) and Channel^.IsInput);
    HaltChannel(Controller, Channel, Transfer, HaltNak);
    Exit;
  end;
  case Channel^.Endpoint^.EndpointType of
    EndpointControl, EndpointBulk:
      begin
        Transfer^.ErrorCount := 0;
        if Channel^.IsInput then
          Exit;
        if not Channel^.Endpoint^.PingState then
        begin
          UpdateTransferStateAbnormal(Controller, Channel, Transfer, HaltNak);
          SaveDataToggle(Controller, Channel, Transfer);
          if Channel^.Speed = UsbSpeedHigh then
            Channel^.Endpoint^.PingState := True;
        end;
        HaltChannel(Controller, Channel, Transfer, HaltNak);
      end;
    EndpointInterrupt:
      begin
        Transfer^.ErrorCount := 0;
        HaltChannel(Controller, Channel, Transfer, HaltNak);
      end;
  end;
end;

procedure ChannelAckInterrupt(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
var
  Frame: PDwc2IsoFrame;
begin
  if Channel^.DoSplit then
  begin
    if not Channel^.IsInput and (Channel^.DataPidStart <> PidSetup) then
      Transfer^.OutSplitCount := Channel^.XferLength;
    if (Channel^.EndpointType <> EndpointIsochronous) or Channel^.IsInput then
    begin
      Transfer^.CompleteSplit := True;
      HaltChannel(Controller, Channel, Transfer, HaltAck);
    end
    else
      case Channel^.TransactionPosition of
        SplitPositionEnd:
          begin
            Transfer^.SplitPosition := SplitPositionAll;
            Transfer^.SplitOffset := 0;
          end;
        SplitPositionBegin, SplitPositionMid:
          begin
            Frame := @Transfer^.Frames[Transfer^.FrameIndex];
            Inc(Transfer^.SplitOffset, SplitBytesPerMicroframe);
            if Frame^.Length - Transfer^.SplitOffset <= SplitBytesPerMicroframe then
              Transfer^.SplitPosition := SplitPositionEnd
            else
              Transfer^.SplitPosition := SplitPositionMid;
          end;
      end;
  end
  else
  begin
    Transfer^.ErrorCount := 0;
    if Channel^.Endpoint^.PingState then
    begin
      Channel^.Endpoint^.PingState := False;
      HaltChannel(Controller, Channel, Transfer, HaltAck);
    end;
  end;
end;

procedure ChannelNyetInterrupt(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
var
  Endpoint: PDwc2Endpoint;
  EndFrame: Word;
begin
  Endpoint := Channel^.Endpoint;
  if Channel^.DoSplit and Channel^.CompleteSplit then
  begin
    if Channel^.IsInput and (Channel^.EndpointType = EndpointIsochronous) then
    begin
      Transfer^.CompleteSplit := False;
      Transfer^.SplitOffset := 0;
      Inc(Transfer^.FrameIndex);
      if Transfer^.FrameIndex >= Transfer^.FrameCount then
      begin
        HostComplete(Controller, Transfer, ResultDone);
        ReleaseChannel(Controller, Channel, Transfer, HaltUrbComplete);
      end
      else
        ReleaseChannel(Controller, Channel, Transfer, HaltNone);
      Exit;
    end;
    if (Channel^.EndpointType = EndpointInterrupt) or (Channel^.EndpointType = EndpointIsochronous) then
    begin
      EndFrame := FrameNumberIncrement(Endpoint^.Timing.StartActiveFrame,
        Word(Endpoint^.Timing.HighSpeedTransferCount));
      if (Endpoint^.EndpointType <> EndpointIsochronous) or Endpoint^.IsInput then
        EndFrame := FrameNumberIncrement(EndFrame, 1);
      if FrameNumberLessOrEqual(EndFrame, Endpoint^.Timing.NextActiveFrame) then
      begin
        Transfer^.CompleteSplit := False;
        HaltChannel(Controller, Channel, Transfer, HaltTransactionError);
        Exit;
      end;
    end;
    HaltChannel(Controller, Channel, Transfer, HaltNyet);
    Exit;
  end;
  Endpoint^.PingState := True;
  Transfer^.ErrorCount := 0;
  UpdateTransferStateAbnormal(Controller, Channel, Transfer, HaltNyet);
  SaveDataToggle(Controller, Channel, Transfer);
  HaltChannel(Controller, Channel, Transfer, HaltNyet);
end;

procedure ChannelBabbleInterrupt(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
begin
  if Channel^.EndpointType <> EndpointIsochronous then
  begin
    HostComplete(Controller, Transfer, ResultFailed);
    HaltChannel(Controller, Channel, Transfer, HaltBabble);
  end
  else
    HaltChannel(Controller, Channel, Transfer, UpdateIsochronousState(Controller, Channel, Transfer, HaltBabble));
end;

procedure HandleTransactionError(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
begin
  case Channel^.Endpoint^.EndpointType of
    EndpointControl, EndpointBulk:
      begin
        Inc(Transfer^.ErrorCount);
        if not Channel^.Endpoint^.PingState then
        begin
          UpdateTransferStateAbnormal(Controller, Channel, Transfer, HaltTransactionError);
          SaveDataToggle(Controller, Channel, Transfer);
          if not Channel^.IsInput and (Channel^.Speed = UsbSpeedHigh) then
            Channel^.Endpoint^.PingState := True;
        end;
        HaltChannel(Controller, Channel, Transfer, HaltTransactionError);
      end;
    EndpointInterrupt:
      begin
        Inc(Transfer^.ErrorCount);
        if Channel^.DoSplit and Channel^.CompleteSplit then
          Transfer^.CompleteSplit := False;
        HaltChannel(Controller, Channel, Transfer, HaltTransactionError);
      end;
    EndpointIsochronous:
      HaltChannel(Controller, Channel, Transfer, UpdateIsochronousState(Controller, Channel, Transfer,
        HaltTransactionError));
  end;
end;

procedure HandleFrameOverrun(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
begin
  case Channel^.Endpoint^.EndpointType of
    EndpointInterrupt:
      HaltChannel(Controller, Channel, Transfer, HaltFrameOverrun);
    EndpointIsochronous:
      HaltChannel(Controller, Channel, Transfer, UpdateIsochronousState(Controller, Channel, Transfer,
        HaltFrameOverrun));
  end;
end;

{ dwc2_hc_chhltd_intr_dma. }
procedure ChannelHaltedDma(Controller: PDwc2Controller; Channel: PDwc2Channel; Transfer: PDwc2Transfer);
var
  Mask, Raw: LongWord;
  OutNakEnhanced: Boolean;
begin
  OutNakEnhanced := (Controller^.Hardware.SynopsysId >= Dwc2CoreRevision271a) and (Channel^.Speed = UsbSpeedHigh) and
    not Channel^.IsInput and ((Channel^.EndpointType = EndpointControl) or (Channel^.EndpointType = EndpointBulk));
  if (Channel^.HaltStatus = HaltDequeue) or (Channel^.HaltStatus = HaltAhbError) then
  begin
    ReleaseChannel(Controller, Channel, Transfer, Channel^.HaltStatus);
    Exit;
  end;
  Mask := Read32(Controller, ChannelRegister(Dwc2ChannelInterruptMaskBase, Channel^.Number));
  Raw := Channel^.RawInterrupt;
  if (Raw and ChannelTransferComplete) <> 0 then
  begin
    if (Channel^.EndpointType = EndpointIsochronous) and not Channel^.IsInput then
      ChannelAckInterrupt(Controller, Channel, Transfer);
    HandleTransferComplete(Controller, Channel, Transfer);
  end
  else if (Raw and ChannelStall) <> 0 then
    ChannelStallInterrupt(Controller, Channel, Transfer)
  else if (Raw and ChannelTransactionError) <> 0 then
  begin
    if OutNakEnhanced and ((Raw and (ChannelNyet or ChannelNak or ChannelAck)) <> 0) then
      Transfer^.ErrorCount := 0;
    HandleTransactionError(Controller, Channel, Transfer);
  end
  else if (Raw and ChannelBabbleError) <> 0 then
    ChannelBabbleInterrupt(Controller, Channel, Transfer)
  else if (Raw and ChannelFrameOverrun) <> 0 then
    HandleFrameOverrun(Controller, Channel, Transfer)
  else if not OutNakEnhanced and ((Raw and ChannelNyet) <> 0) then
    ChannelNyetInterrupt(Controller, Channel, Transfer)
  else if not OutNakEnhanced and ((Raw and ChannelNak) <> 0) and ((Mask and ChannelNak) = 0) then
    ChannelNakInterrupt(Controller, Channel, Transfer)
  else if not OutNakEnhanced and ((Raw and ChannelAck) <> 0) and ((Mask and ChannelAck) = 0) then
    ChannelAckInterrupt(Controller, Channel, Transfer)
  else if not OutNakEnhanced and ((Channel^.EndpointType = EndpointInterrupt) or
    (Channel^.EndpointType = EndpointIsochronous)) then
    HaltChannel(Controller, Channel, Transfer, HaltPeriodicIncomplete)
  else
  begin
    { "ChHltd set, but reason is unknown", or NYET/NAK/ACK with the OUT
      NAK enhancement: counted as a transaction error. }
    Inc(Transfer^.ErrorCount);
    UpdateTransferStateAbnormal(Controller, Channel, Transfer, HaltTransactionError);
    if Transfer^.Actual >= Transfer^.Length then
      Transfer^.ErrorCount := 3;
    SaveDataToggle(Controller, Channel, Transfer);
    HaltChannel(Controller, Channel, Transfer, HaltTransactionError);
  end;
end;

{ Whether the endpoint's transfer is still the one the channel had
  (dwc2_check_qtd_still_ok). }
function TransferStillOk(Channel: PDwc2Channel; Transfer: PDwc2Transfer): Boolean;
begin
  Result := (Channel^.Endpoint <> nil) and (Channel^.Endpoint^.Transfer = Transfer);
end;

{ dwc2_hc_n_intr, buffer DMA. }
procedure ChannelInterrupt(Controller: PDwc2Controller; Number: LongWord);
var
  Channel: PDwc2Channel;
  Raw, Mask, Status: LongWord;
  Transfer: PDwc2Transfer;
begin
  Channel := @Controller^.Channels[Number];
  Raw := Read32(Controller, ChannelRegister(Dwc2ChannelInterruptBase, Number));
  Mask := Read32(Controller, ChannelRegister(Dwc2ChannelInterruptMaskBase, Number));
  Status := Raw and Mask;
  Write32(Controller, ChannelRegister(Dwc2ChannelInterruptBase, Number), Status);
  if Channel^.IsFree then
    Exit;
  Channel^.RawInterrupt := Raw;
  if Channel^.HaltStatus = HaltDequeue then
  begin
    ReleaseChannel(Controller, Channel, nil, HaltDequeue);
    Exit;
  end;
  if (Channel^.Endpoint = nil) or (Channel^.Endpoint^.Transfer = nil) then
  begin
    Channel^.HaltStatus := HaltNone;
    DisableChannelInterrupt(Controller, Channel, ChannelHalted);
    Channel^.RawInterrupt := 0;
    Exit;
  end;
  Transfer := Channel^.Endpoint^.Transfer;
  if (Status and ChannelHalted) <> 0 then
  begin
    ChannelHaltedDma(Controller, Channel, Transfer);
    if not TransferStillOk(Channel, Transfer) then
      Exit;
  end;
  if (Status and ChannelAhbError) <> 0 then
  begin
    { dwc2_hc_ahberr_intr: written to the log by the port watcher. }
    AtomicIncrement(Controller^.AhbErrors);
    HostComplete(Controller, Transfer, ResultFailed);
    ChannelHalt(Controller, Channel, HaltAhbError);
    DisableChannelInterrupt(Controller, Channel, ChannelAhbError);
    if not TransferStillOk(Channel, Transfer) then
      Exit;
  end;
  if (Status and ChannelStall) <> 0 then
  begin
    ChannelStallInterrupt(Controller, Channel, Transfer);
    if not TransferStillOk(Channel, Transfer) then
      Exit;
  end;
  if (Status and ChannelNak) <> 0 then
  begin
    ChannelNakInterrupt(Controller, Channel, Transfer);
    DisableChannelInterrupt(Controller, Channel, ChannelNak);
    if not TransferStillOk(Channel, Transfer) then
      Exit;
  end;
  if (Status and ChannelAck) <> 0 then
  begin
    ChannelAckInterrupt(Controller, Channel, Transfer);
    DisableChannelInterrupt(Controller, Channel, ChannelAck);
    if not TransferStillOk(Channel, Transfer) then
      Exit;
  end;
  if (Status and ChannelDataToggleError) <> 0 then
  begin
    if Channel^.IsInput then
      Transfer^.ErrorCount := 0;
    DisableChannelInterrupt(Controller, Channel, ChannelDataToggleError);
  end;
  Channel^.RawInterrupt := 0;
end;

{ dwc2_hc_intr: the split channels first, in the order started. }
procedure ChannelsInterrupt(Controller: PDwc2Controller);
var
  Pending, Index, Count: LongWord;
  Order: array[0..MaximumHostChannels - 1] of LongWord;
begin
  Pending := Read32(Controller, Dwc2HostAllChannelsInterrupt);
  Count := Controller^.SplitOrderCount;
  if Count > 0 then
  begin
    if Count > 0 then
      for Index := 0 to Count - 1 do
      Order[Index] := Controller^.SplitOrder[Index];
    if Count > 0 then
      for Index := 0 to Count - 1 do
      if (Pending and (LongWord(1) shl Order[Index])) <> 0 then
      begin
        ChannelInterrupt(Controller, Order[Index]);
        Pending := Pending and not (LongWord(1) shl Order[Index]);
      end;
  end;
  if Controller^.Params.HostChannels > 0 then
    for Index := 0 to Controller^.Params.HostChannels - 1 do
    if (Pending and (LongWord(1) shl Index)) <> 0 then
      ChannelInterrupt(Controller, Index);
end;

{ dwc2_sof_intr, with the wait timer's and unreserve timer's work. }
procedure StartOfFrameInterrupt(Controller: PDwc2Controller);
var
  Endpoint, Following: PDwc2Endpoint;
  Now: QWord;
begin
  Controller^.FrameNumber := CurrentFrameNumber(Controller);
  Endpoint := Controller^.ListHeads[ListPeriodicInactive];
  while Endpoint <> nil do
  begin
    Following := Endpoint^.Next;
    if FrameNumberLessOrEqual(Endpoint^.Timing.NextActiveFrame, Controller^.FrameNumber) then
      ListAppend(Controller, Endpoint, ListPeriodicReady);
    Endpoint := Following;
  end;
  Now := ClockNanoseconds;
  Endpoint := Controller^.ListHeads[ListNonPeriodicWaiting];
  while Endpoint <> nil do
  begin
    Following := Endpoint^.Next;
    if Endpoint^.WaitUntil <= Now then
    begin
      Endpoint^.WantWait := False;
      ListAppend(Controller, Endpoint, ListNonPeriodicInactive);
    end;
    Endpoint := Following;
  end;
  RunUnreserveTimers(Controller);
  UpdateStartOfFrameInterrupt(Controller);
  Schedule(Controller);
  Write32(Controller, Dwc2InterruptStatus, InterruptStartOfFrame);
end;

{ dwc2_kill_all_urbs and dwc2_hcd_cleanup_channels: every transfer
  fails, every channel is halted and let go. }
procedure KillTransfers(Controller: PDwc2Controller);
var
  List: TDwc2List;
  Endpoint: PDwc2Endpoint;
  Index, Characteristics: LongWord;
  Channel: PDwc2Channel;
begin
  if Controller^.Params.HostChannels > 0 then
    for Index := 0 to Controller^.Params.HostChannels - 1 do
  begin
    Channel := @Controller^.Channels[Index];
    if Channel^.IsFree then
      Continue;
    Characteristics := Read32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Index));
    if (Characteristics and CharacteristicsEnable) <> 0 then
      Write32(Controller, ChannelRegister(Dwc2ChannelCharacteristicsBase, Index),
        Characteristics or CharacteristicsDisable);
    ChannelCleanup(Controller, Channel);
    if Channel^.Endpoint <> nil then
      Channel^.Endpoint^.Channel := nil;
    Channel^.Endpoint := nil;
    Channel^.IsFree := True;
  end;
  Controller^.AvailableChannels := Controller^.Params.HostChannels;
  for List := ListNonPeriodicInactive to High(TDwc2List) do
    while Controller^.ListHeads[List] <> nil do
    begin
      Endpoint := Controller^.ListHeads[List];
      if Endpoint^.Transfer <> nil then
        HostComplete(Controller, Endpoint^.Transfer, ResultFailed);
      Endpoint^.Transfer := nil;
      QueueHeadUnlink(Controller, Endpoint);
      ListRemove(Controller, Endpoint);
      if Endpoint^.IsPipe then
        Endpoint^.Own.Result := ResultPending
      else if not Endpoint^.IsIsochronous then
        SignalEvent(Endpoint^.Device^.TransferDone);
    end;
end;

{ dwc2_port_intr. }
procedure PortInterrupt(Controller: PDwc2Controller);
var
  Port, Modify, Interval: LongWord;
begin
  Port := Read32(Controller, Dwc2HostPort);
  Modify := Port and not PortWriteClearBits;
  if (Port and PortConnectDetected) <> 0 then
  begin
    Write32(Controller, Dwc2HostPort, Modify or PortConnectDetected);
    AtomicOr(Controller^.PortConnectChange, 1);
  end;
  if (Port and PortEnableChange) <> 0 then
  begin
    Write32(Controller, Dwc2HostPort, Modify or PortEnableChange);
    { dwc2_hprt0_enable: HFIR at every enable (no FS/LS low power). }
    if (Port and PortEnable) <> 0 then
    begin
      Interval := Dwc2FrameInterval(Read32(Controller, Dwc2UsbConfig), Port, Controller^.Hardware.FsPhyType);
      Write32(Controller, Dwc2HostFrameInterval, (Read32(Controller, Dwc2HostFrameInterval) and
        not FrameIntervalMask) or (Interval and FrameIntervalMask));
    end;
  end;
  if (Port and PortOverCurrentChange) <> 0 then
  begin
    Write32(Controller, Dwc2HostPort, Modify or PortOverCurrentChange);
    AtomicOr(Controller^.PortOverCurrentChange, 1);
  end;
  SignalEvent(Controller^.PortsChanged);
end;

{ dwc2_hcd_disconnect(hsotg, false). }
procedure DisconnectInterrupt(Controller: PDwc2Controller);
var
  Mask: LongWord;
begin
  AtomicOr(Controller^.PortConnectChange, 1);
  AtomicOr(Controller^.Disconnected, 1);
  Mask := Controller^.InterruptMask and not (InterruptNonPeriodicTxFifoEmpty or
    InterruptPeriodicTxFifoEmpty or InterruptHostChannel);
  WriteInterruptMask(Controller, Mask);
  Write32(Controller, Dwc2InterruptStatus, InterruptNonPeriodicTxFifoEmpty or InterruptPeriodicTxFifoEmpty or
    InterruptHostChannel);
  KillTransfers(Controller);
  SignalEvent(Controller^.PortsChanged);
end;

{ dwc2_handle_common_intr and dwc2_handle_hcd_intr, until nothing is
  left; then the global interrupt bit the handler cleared is set
  again. }
procedure HandleInterrupts(Context: Pointer);
var
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
  Status, Rounds: LongWord;
begin
  Controller := PDwc2Controller(Context);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if Controller^.IsStopped or Controller^.ClockGated then
  begin
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
    Exit;
  end;
  Rounds := 0;
  repeat
    Status := Read32(Controller, Dwc2InterruptStatus);
    if Status = ControllerGoneValue then
    begin
      Controller^.IsDead := True;
      Break;
    end;
    Status := Status and Controller^.InterruptMask;
    if Status = 0 then
      Break;
    if (Status and InterruptModeMismatch) <> 0 then
      Write32(Controller, Dwc2InterruptStatus, InterruptModeMismatch);
    if (Status and InterruptOtg) <> 0 then
      Write32(Controller, Dwc2OtgInterrupt, Read32(Controller, Dwc2OtgInterrupt));
    if (Status and InterruptConnectorIdChange) <> 0 then
      Write32(Controller, Dwc2InterruptStatus, InterruptConnectorIdChange);
    if (Status and InterruptDisconnect) <> 0 then
    begin
      Write32(Controller, Dwc2InterruptStatus, InterruptDisconnect);
      DisconnectInterrupt(Controller);
    end;
    if (Status and InterruptSessionRequest) <> 0 then
      Write32(Controller, Dwc2InterruptStatus, InterruptSessionRequest);
    if (Status and InterruptWakeup) <> 0 then
    begin
      Write32(Controller, Dwc2InterruptStatus, InterruptWakeup);
      SignalEvent(Controller^.PortsChanged);
    end;
    if (Status and InterruptUsbSuspend) <> 0 then
      Write32(Controller, Dwc2InterruptStatus, InterruptUsbSuspend);
    if (Status and InterruptLpmTransactionReceived) <> 0 then
      Write32(Controller, Dwc2InterruptStatus, InterruptLpmTransactionReceived);
    if (Status and InterruptStartOfFrame) <> 0 then
      StartOfFrameInterrupt(Controller);
    if (Status and InterruptPort) <> 0 then
      PortInterrupt(Controller);
    if (Status and InterruptHostChannel) <> 0 then
      ChannelsInterrupt(Controller);
    Inc(Rounds);
  until Rounds >= 64;
  if Controller^.InterruptsHeld then
  begin
    Controller^.InterruptsHeld := False;
    if not Controller^.IsDead then
      Write32(Controller, Dwc2InterruptMask, Controller^.InterruptMask);
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure HandleDwc2Interrupt(Frame: PTrapFrame; Context: Pointer);
var
  Controller: PDwc2Controller;
  Status: LongWord;
begin
  Controller := PDwc2Controller(Context);
  if Controller^.IsStopped or Controller^.ClockGated then
    Exit;
  Status := Read32(Controller, Dwc2InterruptStatus);
  if Status = ControllerGoneValue then
    Exit;
  if Controller^.InterruptsHeld or ((Status and Controller^.InterruptMask) = 0) then
    Exit;
  Controller^.InterruptsHeld := True;
  Write32(Controller, Dwc2InterruptMask, 0);
  QueueDeferredCall(Controller^.InterruptCall);
end;

{ --- Transfers ------------------------------------------------------------------------ }

function ControllerIsLive(Controller: PDwc2Controller): Boolean;
begin
  Result := not Controller^.IsDead and not Controller^.IsStopped;
end;

{ dwc2_hcd_urb_dequeue, under the lock. }
procedure DequeueLocked(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
var
  Transfer: PDwc2Transfer;
  InProcess: Boolean;
begin
  Transfer := Endpoint^.Transfer;
  if Transfer = nil then
    Exit;
  InProcess := Transfer^.InProcess;
  if InProcess and (Endpoint^.Channel <> nil) then
  begin
    if (Read32(Controller, Dwc2HostPort) and PortConnectStatus) <> 0 then
      ChannelHalt(Controller, Endpoint^.Channel, HaltDequeue)
    else
      Endpoint^.Channel^.HaltStatus := HaltDequeue;
    { The channel is let go at its halt; it no longer belongs to the
      endpoint. }
    Endpoint^.Channel^.Endpoint := nil;
  end;
  Endpoint^.Transfer := nil;
  if InProcess then
  begin
    QueueHeadDeactivate(Controller, Endpoint, False);
    Endpoint^.Channel := nil;
  end
  else
    QueueHeadUnlink(Controller, Endpoint);
end;

{ The transfer on Endpoint queued and waited for (TimeoutMilliseconds,
  0: the default); dequeued if it does not end in time. }
function RunTransfer(Controller: PDwc2Controller; Device: PDwc2Device; Endpoint: PDwc2Endpoint;
  TimeoutMilliseconds: LongWord): TDwc2Result;
var
  PreviousLevel: TPriorityLevel;
  Deadline: QWord;
  Transfer: PDwc2Transfer;
  Queued: Boolean;
begin
  Transfer := @Endpoint^.Own;
  if Device^.IsGone or not ControllerIsLive(Controller) then
    Exit(ResultGivenUp);
  ResetEvent(Device^.TransferDone);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Queued := Endpoint^.Transfer = nil;
  if Queued then
  begin
    InitializeTransfer(Endpoint, Transfer);
    Endpoint^.Transfer := Transfer;
    Queued := QueueHeadAdd(Controller, Endpoint);
    if Queued then
      Schedule(Controller)
    else
      Endpoint^.Transfer := nil;
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if not Queued then
    Exit(ResultGivenUp);
  if TimeoutMilliseconds = 0 then
    TimeoutMilliseconds := TransferTimeoutMilliseconds;
  Deadline := ClockTickCount + MillisecondsToTicks(TimeoutMilliseconds);
  repeat
    WaitForEventWithOptions(Device^.TransferDone, TransferLookMilliseconds, False);
    if not Controller^.UsesInterrupts then
      QueueDeferredCall(Controller^.InterruptCall);
    PreviousLevel := AcquireSpinLock(Controller^.Lock);
    if (Endpoint^.Transfer = nil) and (Transfer^.Result <> ResultPending) then
      Result := Transfer^.Result
    else
      Result := ResultPending;
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  until (Result <> ResultPending) or Device^.IsGone or not ControllerIsLive(Controller) or
    (ClockTickCount > Deadline);
  if Result = ResultPending then
  begin
    PreviousLevel := AcquireSpinLock(Controller^.Lock);
    if Endpoint^.Transfer <> nil then
      DequeueLocked(Controller, Endpoint);
    if Transfer^.Result <> ResultPending then
      Result := Transfer^.Result
    else
      Result := ResultGivenUp;
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  end;
end;

function EndpointIndex(Address: Byte): Integer;
var
  Number: Integer;
begin
  Number := Address and $0F;
  if Number = 0 then
    Exit(0);
  if (Address and $80) <> 0 then
    Result := 2 * Number
  else
    Result := 2 * Number - 1;
end;

function EndpointOf(Device: PDwc2Device; Address: Byte): PDwc2Endpoint;
begin
  Result := Device^.Endpoints[EndpointIndex(Address)];
end;

function StatusOfResult(Outcome: TDwc2Result): TUsbTransferStatus;
begin
  case Outcome of
    ResultDone:
      StatusOfResult := UsbTransferDone;
    ResultStalled:
      StatusOfResult := UsbTransferStalled;
    ResultFailed:
      StatusOfResult := UsbTransferFailed;
  else
    StatusOfResult := UsbTransferTimedOut;
  end;
end;

function Dwc2ControlTransfer(Device: PDwc2Device; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
var
  Controller: PDwc2Controller;
  Endpoint: PDwc2Endpoint;
  Setup: PByte;
  Outcome: TDwc2Result;
begin
  Result := False;
  Controller := PDwc2Controller(Device^.Controller);
  Endpoint := Device^.Endpoints[0];
  if Endpoint = nil then
    Exit;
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
  Endpoint^.IsInput := (RequestType and $80) <> 0;
  Endpoint^.Own.SetupBus := Device^.SetupDma.DeviceAddress;
  Endpoint^.Own.Bus := Device^.BounceDma.DeviceAddress;
  Endpoint^.Own.Length := Length;
  if not Endpoint^.IsInput and (Length > 0) then
    CopyMemory(Device^.BounceDma.Address, Buffer, Length);
  Outcome := RunTransfer(Controller, Device, Endpoint, 0);
  if Outcome = ResultDone then
  begin
    if Endpoint^.IsInput and (Endpoint^.Own.Actual > 0) then
      CopyMemory(Buffer, Device^.BounceDma.Address, Endpoint^.Own.Actual);
    Result := True;
  end;
  ReleaseMutex(Device^.TransferLock);
end;

function Dwc2BulkTransfer(Device: PDwc2Device; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
var
  Endpoint: PDwc2Endpoint;
  Outcome: TDwc2Result;
begin
  Transferred := 0;
  Endpoint := EndpointOf(Device, EndpointAddress);
  if ((EndpointAddress and $0F) = 0) or (Endpoint = nil) or Endpoint^.IsPipe or Endpoint^.IsIsochronous or
     (Length > UsbMaximumTransfer) then
    Exit(UsbTransferFailed);
  AcquireMutex(Device^.TransferLock);
  Endpoint^.Own.Bus := Device^.BounceDma.DeviceAddress;
  Endpoint^.Own.Length := Length;
  if not Endpoint^.IsInput and (Length > 0) then
    CopyMemory(Device^.BounceDma.Address, Buffer, Length);
  Outcome := RunTransfer(PDwc2Controller(Device^.Controller), Device, Endpoint, TimeoutMilliseconds);
  Transferred := Endpoint^.Own.Actual;
  if Endpoint^.IsInput and (Transferred > 0) then
    CopyMemory(Buffer, Device^.BounceDma.Address, Transferred);
  Result := StatusOfResult(Outcome);
  if Device^.IsGone and (Result <> UsbTransferDone) then
    Result := UsbTransferFailed;
  ReleaseMutex(Device^.TransferLock);
end;

{ --- Endpoints ------------------------------------------------------------------------- }

function FindTranslator(Controller: PDwc2Controller; HubAddress: LongWord; IsMultiple: Boolean): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MaximumTranslators - 1 do
    if Controller^.Translators[Index].InUse and (Controller^.Translators[Index].HubAddress = HubAddress) then
      Exit(Index);
  for Index := 0 to MaximumTranslators - 1 do
    if not Controller^.Translators[Index].InUse then
    begin
      FillMemory(@Controller^.Translators[Index], SizeOf(TDwc2Translator), 0);
      Controller^.Translators[Index].InUse := True;
      Controller^.Translators[Index].HubAddress := HubAddress;
      Controller^.Translators[Index].IsMultiple := IsMultiple;
      Exit(Index);
    end;
  Result := -1;
end;

{ The TT hub's think time (tt->think_time: 666 ns a step). }
function TranslatorThinkTime(Device: PDwc2Device): LongWord;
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

{ dwc2_hcd_qh_create with dwc2_qh_init: the endpoint record of
  endpoint Address of type EndpointType. }
function MakeEndpoint(Controller: PDwc2Controller; Device: PDwc2Device; Address: Byte; EndpointType: LongWord;
  RawMaximumPacket: Word; Interval: Byte): PDwc2Endpoint;
var
  Endpoint: PDwc2Endpoint;
  PortSpeed, UrbInterval, ThinkTime, Port: LongWord;
  Map: PLowSpeedBitmap;
  PreviousOwner: TLedgerOwner;
begin
  Result := nil;
  if (RawMaximumPacket and $7FF) = 0 then
    Exit;
  if Controller^.Host.Node <> nil then
    PreviousOwner := EnterLedgerOwner(Controller^.Host.Node^.Id)
  else
    PreviousOwner := EnterLedgerOwner(CurrentLedgerOwner);
  Endpoint := PDwc2Endpoint(AllocateZeroedKernelMemory(SizeOf(TDwc2Endpoint)));
  LeaveLedgerOwner(PreviousOwner);
  if Endpoint = nil then
    Exit;
  Endpoint^.Device := Device;
  Endpoint^.Address := Address;
  Endpoint^.Number := Address and $0F;
  Endpoint^.IsInput := (Address and $80) <> 0;
  Endpoint^.EndpointType := EndpointType;
  Endpoint^.MaximumPacket := RawMaximumPacket and $7FF;
  Endpoint^.Multiplier := 1 + ((RawMaximumPacket shr 11) and 3);
  Endpoint^.DataToggle := PidData0;
  Endpoint^.Translator := -1;
  Endpoint^.IsPeriodic := (EndpointType = EndpointInterrupt) or (EndpointType = EndpointIsochronous);
  if PortIsHighSpeed(Controller) then
    PortSpeed := UsbSpeedHigh
  else
    PortSpeed := Device^.Speed;
  Endpoint^.DoSplit := (PortSpeed = UsbSpeedHigh) and (Device^.Speed <> UsbSpeedHigh);
  if Endpoint^.DoSplit then
  begin
    { dwc2_host_hub_info: the TT's hub and port. }
    Endpoint^.HubAddress := Device^.Translator.HubSlot;
    Endpoint^.HubPort := Device^.Translator.PortNumber;
  end;
  if Endpoint^.IsPeriodic then
  begin
    { dwc2_host_get_tt_info: the root port's TT below high speed, the
      hub's (its port's, multi-TT) for a split. }
    Map := nil;
    ThinkTime := 0;
    if PortSpeed <> UsbSpeedHigh then
      Map := @Controller^.RootTranslator.Maps[0]
    else if Endpoint^.DoSplit then
    begin
      Endpoint^.Translator := FindTranslator(Controller, Device^.Translator.HubSlot, Device^.Translator.IsMultiple);
      if Endpoint^.Translator >= 0 then
      begin
        Port := 0;
        if Controller^.Translators[Endpoint^.Translator].IsMultiple and (Device^.Translator.PortNumber > 0) then
          Port := (Device^.Translator.PortNumber - 1) mod MaximumTranslatorPorts;
        Map := @Controller^.Translators[Endpoint^.Translator].Maps[Port];
        Inc(Controller^.Translators[Endpoint^.Translator].Users);
      end;
      ThinkTime := TranslatorThinkTime(Device);
    end;
    if EndpointType = EndpointInterrupt then
      UrbInterval := UsbInterruptUrbInterval(Device^.Speed, Interval)
    else if (Interval >= 1) and (Interval <= 16) then
      UrbInterval := LongWord(1) shl (Interval - 1)
    else
      UrbInterval := 1;
    if UrbInterval = 0 then
      UrbInterval := 1;
    Endpoint^.Interval := UrbInterval;
    InitPeriodicTiming(Endpoint^.Timing, EndpointType, Endpoint^.IsInput, Device^.Speed, PortSpeed,
      Endpoint^.MaximumPacket, Endpoint^.Multiplier, UrbInterval, ThinkTime, Map);
  end;
  Result := Endpoint;
end;

procedure ReleaseTranslatorUse(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
begin
  if Endpoint^.Translator < 0 then
    Exit;
  if Controller^.Translators[Endpoint^.Translator].Users > 0 then
    Dec(Controller^.Translators[Endpoint^.Translator].Users);
  if Controller^.Translators[Endpoint^.Translator].Users = 0 then
    Controller^.Translators[Endpoint^.Translator].InUse := False;
  Endpoint^.Translator := -1;
end;

{ dwc2_hcd_endpoint_disable: its transfer dequeued, its channel's halt
  waited for, its bandwidth given back, its record freed. }
procedure FreeEndpoint(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
var
  PreviousLevel: TPriorityLevel;
  Deadline: QWord;
  Busy: Boolean;
  Index: LongWord;
begin
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.IsPipe := False;
  Endpoint^.Handler := nil;
  Endpoint^.Streaming := False;
  DequeueLocked(Controller, Endpoint);
  QueueHeadUnlink(Controller, Endpoint);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  Deadline := ClockTickCount + MillisecondsToTicks(ChannelReleaseMilliseconds);
  repeat
    PreviousLevel := AcquireSpinLock(Controller^.Lock);
    Busy := False;
    if Controller^.Params.HostChannels > 0 then
      for Index := 0 to Controller^.Params.HostChannels - 1 do
      if not Controller^.Channels[Index].IsFree and (Controller^.Channels[Index].Endpoint = Endpoint) then
        Busy := True;
    if not Busy or (ClockTickCount > Deadline) or not ControllerIsLive(Controller) then
    begin
      if Controller^.Params.HostChannels > 0 then
        for Index := 0 to Controller^.Params.HostChannels - 1 do
        if Controller^.Channels[Index].Endpoint = Endpoint then
          Controller^.Channels[Index].Endpoint := nil;
      DoUnreserve(Controller, Endpoint);
      Busy := False;
    end;
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
    if Busy then
    begin
      if not Controller^.UsesInterrupts then
        QueueDeferredCall(Controller^.InterruptCall);
      SleepMilliseconds(1);
    end;
  until not Busy;
  ReleaseTranslatorUse(Controller, Endpoint);
  FreeDmaBuffer(Endpoint^.PipeDma);
  FreeKernelMemory(Endpoint);
end;

function OpenEndpoint(Device: PDwc2Device; Address: Byte; EndpointType: LongWord; RawMaximumPacket: Word;
  Interval: Byte): PDwc2Endpoint;
var
  Index: Integer;
  Controller: PDwc2Controller;
begin
  Controller := PDwc2Controller(Device^.Controller);
  Index := EndpointIndex(Address);
  Result := Device^.Endpoints[Index];
  if Result <> nil then
  begin
    if (Result^.EndpointType = EndpointType) and (Result^.MaximumPacket = (RawMaximumPacket and $7FF)) and
       not Result^.IsPipe and not Result^.IsIsochronous then
      Exit;
    Device^.Endpoints[Index] := nil;
    FreeEndpoint(Controller, Result);
  end;
  Result := MakeEndpoint(Controller, Device, Address, EndpointType, RawMaximumPacket, Interval);
  Device^.Endpoints[Index] := Result;
end;

procedure CloseEndpoint(Device: PDwc2Device; Index: Integer);
var
  Endpoint: PDwc2Endpoint;
begin
  Endpoint := Device^.Endpoints[Index];
  if Endpoint = nil then
    Exit;
  Device^.Endpoints[Index] := nil;
  FreeEndpoint(PDwc2Controller(Device^.Controller), Endpoint);
end;

function Dwc2OpenBulkIn(Device: PDwc2Device; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := OpenEndpoint(Device, Address or $80, EndpointBulk, MaximumPacket, 0) <> nil;
end;

function Dwc2OpenBulkOut(Device: PDwc2Device; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := OpenEndpoint(Device, Address and $0F, EndpointBulk, MaximumPacket, 0) <> nil;
end;

function Dwc2OpenInterruptOut(Device: PDwc2Device; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
begin
  Result := OpenEndpoint(Device, Address and $0F, EndpointInterrupt, MaximumPacket, Interval) <> nil;
end;

{ usb_clear_halt: CLEAR_FEATURE(ENDPOINT_HALT), the toggle back at
  DATA0 (dwc2_hcd_endpoint_reset). }
function Dwc2ClearEndpointHalt(Device: PDwc2Device; Address: Byte): Boolean;
const
  RequestClearFeature = 1;
  FeatureEndpointHalt = 0;
var
  Endpoint: PDwc2Endpoint;
  PreviousLevel: TPriorityLevel;
  Controller: PDwc2Controller;
begin
  Result := Dwc2ControlTransfer(Device, $02, RequestClearFeature, FeatureEndpointHalt, Address, nil, 0);
  Endpoint := EndpointOf(Device, Address);
  if Endpoint = nil then
    Exit;
  Controller := PDwc2Controller(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.DataToggle := PidData0;
  Endpoint^.PingState := False;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

{ --- Pipes ---------------------------------------------------------------------------- }

function StartPipe(Device: PDwc2Device; Address: Byte; EndpointType: LongWord; MaximumPacket: Word; Interval: Byte;
  Length: LongWord; Handler: TUsbReportHandler; Context: Pointer): Boolean;
var
  Controller: PDwc2Controller;
  Endpoint: PDwc2Endpoint;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  Controller := PDwc2Controller(Device^.Controller);
  if (Length = 0) or (Length > 4096) then
    Exit;
  CloseEndpoint(Device, EndpointIndex(Address or $80));
  Endpoint := OpenEndpoint(Device, Address or $80, EndpointType, MaximumPacket, Interval);
  if Endpoint = nil then
    Exit;
  if not AllocateDmaBuffer(Controller^.Host.Dma, 4096, DmaShared, Endpoint^.PipeDma) then
  begin
    CloseEndpoint(Device, EndpointIndex(Address or $80));
    Exit;
  end;
  Endpoint^.PipeLength := Length;
  Endpoint^.Handler := Handler;
  Endpoint^.HandlerContext := Context;
  Endpoint^.IsPipe := True;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.Own.Bus := Endpoint^.PipeDma.DeviceAddress;
  Endpoint^.Own.Length := Length;
  InitializeTransfer(Endpoint, @Endpoint^.Own);
  Endpoint^.Transfer := @Endpoint^.Own;
  Result := QueueHeadAdd(Controller, Endpoint);
  if Result then
    Schedule(Controller)
  else
    Endpoint^.Transfer := nil;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if not Result then
    CloseEndpoint(Device, EndpointIndex(Address or $80));
end;

function Dwc2StartInterruptIn(Device: PDwc2Device; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := StartPipe(Device, Address, EndpointInterrupt, MaximumPacket, Interval, MaximumPacket and $7FF,
    Handler, Context);
end;

function Dwc2StartBulkIn(Device: PDwc2Device; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := StartPipe(Device, Address, EndpointBulk, MaximumPacket, 0, Length, Handler, Context);
end;

procedure Dwc2HoldReports(Device: PDwc2Device; Address: Byte);
var
  Endpoint: PDwc2Endpoint;
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
begin
  Endpoint := EndpointOf(Device, Address or $80);
  if (Endpoint = nil) or not Endpoint^.IsPipe then
    Exit;
  Controller := PDwc2Controller(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.Held := True;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure Dwc2ReleaseReports(Device: PDwc2Device; Address: Byte);
var
  Endpoint: PDwc2Endpoint;
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
begin
  Endpoint := EndpointOf(Device, Address or $80);
  if (Endpoint = nil) or not Endpoint^.IsPipe then
    Exit;
  Controller := PDwc2Controller(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.Held := False;
  Endpoint^.PipeFailures := 0;
  if (Endpoint^.Transfer = nil) and not Device^.IsGone then
  begin
    Endpoint^.Own.Bus := Endpoint^.PipeDma.DeviceAddress;
    Endpoint^.Own.Length := Endpoint^.PipeLength;
    InitializeTransfer(Endpoint, @Endpoint^.Own);
    Endpoint^.Transfer := @Endpoint^.Own;
    if QueueHeadAdd(Controller, Endpoint) then
      Schedule(Controller)
    else
      Endpoint^.Transfer := nil;
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure Dwc2PauseDevicePipes(Device: PDwc2Device);
var
  Index: Integer;
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
begin
  Controller := PDwc2Controller(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  for Index := 1 to MaximumEndpoints do
    if (Device^.Endpoints[Index] <> nil) and Device^.Endpoints[Index]^.IsPipe then
    begin
      Device^.Endpoints[Index]^.Held := True;
      DequeueLocked(Controller, Device^.Endpoints[Index]);
    end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure Dwc2ResumeDevicePipes(Device: PDwc2Device);
var
  Index: Integer;
begin
  for Index := 1 to MaximumEndpoints do
    if (Device^.Endpoints[Index] <> nil) and Device^.Endpoints[Index]^.IsPipe then
      Dwc2ReleaseReports(Device, Device^.Endpoints[Index]^.Address);
end;

{ Every endpoint of the interface goes (usb_disable_interface). }
procedure Dwc2DisableInterface(Device: PDwc2Device; UsbInterface: PUsbInterfaceInfo);
var
  Index: Integer;
  Endpoint: PDwc2Endpoint;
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
  ReleaseMutex(Device^.TransferLock);
end;

{ --- Isochronous streams ----------------------------------------------------------------- }

{ The stream's packets pulled from the class driver (up to its
  Limit), one channel run each in its (micro)frame. A packet in two
  pieces is one DMA run only if they are adjacent on the bus; otherwise
  it fails. }
procedure RefillIsochronous(Controller: PDwc2Controller; Endpoint: PDwc2Endpoint);
var
  Packet: TIsochronousPacket;
  Frame: PDwc2IsoFrame;
  Count: LongWord;
begin
  if not Endpoint^.Streaming or (Endpoint^.Transfer <> nil) or Endpoint^.Device^.IsGone or
     (Endpoint^.Routines.NextPacket = nil) then
    Exit;
  Count := 0;
  while (Count < Endpoint^.Limit) and Endpoint^.Routines.NextPacket(Endpoint^.RoutinesContext, Packet) do
  begin
    Frame := @Endpoint^.IsoFrames[Count];
    FillMemory(Frame, SizeOf(TDwc2IsoFrame), 0);
    Frame^.Tag := Packet.Tag;
    Frame^.Bus := LongWord(Packet.DeviceAddress[0]);
    Frame^.Physical := Packet.Physical[0];
    Frame^.Length := Packet.Length[0];
    if Packet.PieceCount > 1 then
    begin
      if Packet.DeviceAddress[1] = Packet.DeviceAddress[0] + Packet.Length[0] then
        Inc(Frame^.Length, Packet.Length[1])
      else
        Frame^.Failed := True;
    end;
    if not Endpoint^.IsInput and (Frame^.Length > 0) then
      PrepareDmaToDevice(Controller^.Host.Dma, PhysicalToVirtual(Frame^.Physical), Frame^.Length);
    Inc(Count);
  end;
  if Count = 0 then
    Exit;
  Endpoint^.Own.Frames := @Endpoint^.IsoFrames[0];
  Endpoint^.Own.FrameCount := Count;
  InitializeTransfer(Endpoint, @Endpoint^.Own);
  Endpoint^.Transfer := @Endpoint^.Own;
  if QueueHeadAdd(Controller, Endpoint) then
    Schedule(Controller)
  else
  begin
    Endpoint^.Transfer := nil;
    GiveBackIsochronous(Endpoint, Count, True);
    Endpoint^.Own.FrameCount := 0;
  end;
end;

function OpenIsochronous(Device: PDwc2Device; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
var
  Endpoint: PDwc2Endpoint;
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  Controller := PDwc2Controller(Device^.Controller);
  CloseEndpoint(Device, EndpointIndex(Address));
  Endpoint := MakeEndpoint(Controller, Device, Address, EndpointIsochronous, RawMaximumPacket, Interval);
  if Endpoint = nil then
    Exit;
  Endpoint^.IsIsochronous := True;
  Endpoint^.Routines := Routines;
  Endpoint^.RoutinesContext := Context;
  if (Limit <= 0) or (Limit > MaximumIsochronousPackets) then
    Limit := MaximumIsochronousPackets;
  Endpoint^.Limit := Limit;
  { The bandwidth is looked for now (refused if there is none): kept as
    if just descheduled. }
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Result := DoReserve(Controller, Endpoint);
  if Result then
    DeschedulePeriodic(Controller, Endpoint);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  if not Result then
  begin
    ReleaseTranslatorUse(Controller, Endpoint);
    FreeKernelMemory(Endpoint);
    Exit;
  end;
  Device^.Endpoints[EndpointIndex(Address)] := Endpoint;
end;

function Dwc2OpenIsochronousOut(Device: PDwc2Device; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := OpenIsochronous(Device, Address and $0F, MaximumPacket, Interval, Limit, Routines, Context);
end;

function Dwc2OpenIsochronousIn(Device: PDwc2Device; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := OpenIsochronous(Device, Address or $80, RawMaximumPacket, Interval, Limit, Routines, Context);
end;

procedure SetStreaming(Device: PDwc2Device; Endpoint: PDwc2Endpoint; Streaming: Boolean);
var
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
  Count: LongWord;
begin
  if (Endpoint = nil) or not Endpoint^.IsIsochronous then
    Exit;
  Controller := PDwc2Controller(Device^.Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Endpoint^.Streaming := Streaming;
  if Streaming then
    RefillIsochronous(Controller, Endpoint)
  else if Endpoint^.Transfer <> nil then
  begin
    Count := Endpoint^.Own.FrameCount;
    DequeueLocked(Controller, Endpoint);
    GiveBackIsochronous(Endpoint, Count, True);
    Endpoint^.Own.FrameCount := 0;
  end;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure Dwc2StartIsochronousEndpoint(Device: PDwc2Device; Address: Byte);
begin
  SetStreaming(Device, EndpointOf(Device, Address), True);
end;

procedure Dwc2StopIsochronousEndpoint(Device: PDwc2Device; Address: Byte);
begin
  SetStreaming(Device, EndpointOf(Device, Address), False);
end;

procedure Dwc2StartIsochronous(Device: PDwc2Device);
var
  Index: Integer;
begin
  for Index := 1 to MaximumEndpoints do
    if (Device^.Endpoints[Index] <> nil) and Device^.Endpoints[Index]^.IsIsochronous then
      SetStreaming(Device, Device^.Endpoints[Index], True);
end;

procedure Dwc2StopIsochronous(Device: PDwc2Device);
var
  Index: Integer;
begin
  for Index := 1 to MaximumEndpoints do
    if (Device^.Endpoints[Index] <> nil) and Device^.Endpoints[Index]^.IsIsochronous then
      SetStreaming(Device, Device^.Endpoints[Index], False);
end;

procedure Dwc2CloseIsochronousEndpoint(Device: PDwc2Device; Address: Byte);
var
  Endpoint: PDwc2Endpoint;
begin
  Endpoint := EndpointOf(Device, Address);
  if (Endpoint = nil) or not Endpoint^.IsIsochronous then
    Exit;
  SetStreaming(Device, Endpoint, False);
  CloseEndpoint(Device, EndpointIndex(Address));
end;

procedure Dwc2CloseIsochronous(Device: PDwc2Device);
var
  Index: Integer;
begin
  for Index := 1 to MaximumEndpoints do
    if (Device^.Endpoints[Index] <> nil) and Device^.Endpoints[Index]^.IsIsochronous then
      Dwc2CloseIsochronousEndpoint(Device, Device^.Endpoints[Index]^.Address);
end;

function Dwc2DeviceStreamsOpen(Device: PDwc2Device): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 1 to MaximumEndpoints do
    if (Device^.Endpoints[Index] <> nil) and Device^.Endpoints[Index]^.IsIsochronous then
      Exit(True);
end;

{ --- Devices -------------------------------------------------------------------------- }

procedure FreeDeviceMemory(Device: PDwc2Device);
var
  Index: Integer;
begin
  for Index := 0 to MaximumEndpoints do
    CloseEndpoint(Device, Index);
  FreeDmaBuffer(Device^.BounceDma);
  FreeDmaBuffer(Device^.SetupDma);
end;

{ A device record for the device of speed Speed on port Port of Hub (the
  root port if nil), at address 0. }
function CreateDeviceRecord(Controller: PDwc2Controller; Hub: PDwc2Device; Port, Speed: LongWord): PDwc2Device;
var
  Device: PDwc2Device;
  PreviousOwner: TLedgerOwner;
  Complete: Boolean;
begin
  Result := nil;
  if Controller^.Host.Node <> nil then
    PreviousOwner := EnterLedgerOwner(Controller^.Host.Node^.Id)
  else
    PreviousOwner := EnterLedgerOwner(CurrentLedgerOwner);
  Device := PDwc2Device(AllocateZeroedKernelMemory(SizeOf(TDwc2Device)));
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
    Complete := AllocateDmaBuffer(Controller^.Host.Dma, 4096, DmaShared, Device^.SetupDma) and
      AllocateDmaBuffer(Controller^.Host.Dma, UsbMaximumTransfer, DmaShared, Device^.BounceDma);
    if Complete then
    begin
      Device^.ControlPacketSize := XhciInitialControlPacketSize(Speed);
      Device^.Endpoints[0] := MakeEndpoint(Controller, Device, 0, EndpointControl, Device^.ControlPacketSize, 0);
      Complete := Device^.Endpoints[0] <> nil;
    end;
    if Complete then
      Result := Device
    else
    begin
      FreeDeviceMemory(Device);
      FreeKernelMemory(Device);
    end;
  end;
  LeaveLedgerOwner(PreviousOwner);
end;

{ choose_devnum's round robin. }
function ChooseAddress(Controller: PDwc2Controller): LongWord;
var
  Tries: Integer;
  Address: LongWord;
begin
  Address := Controller^.LastAddress;
  for Tries := 1 to MaximumAddresses do
  begin
    Address := (Address mod MaximumAddresses) + 1;
    if Controller^.Devices[Address] = nil then
    begin
      Controller^.LastAddress := Address;
      Exit(Address);
    end;
  end;
  Result := 0;
end;

procedure SetControlPacketSize(Device: PDwc2Device; Size: Word);
begin
  Device^.ControlPacketSize := Size;
  if Device^.Endpoints[0] <> nil then
    Device^.Endpoints[0]^.MaximumPacket := Size and $7FF;
end;

procedure ReleaseDevice(Controller: PDwc2Controller; Device: PDwc2Device);
var
  PreviousLevel: TPriorityLevel;
begin
  FreeDeviceMemory(Device);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if (Device^.SlotId >= 1) and (Device^.SlotId <= MaximumAddresses) and
     (Controller^.Devices[Device^.SlotId] = Device) then
    Controller^.Devices[Device^.SlotId] := nil;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

function DevicePortOf(Device: PDwc2Device): LongWord;
begin
  if Device^.Parent = nil then
    Result := 1
  else
    Result := Device^.ParentPort;
end;

function PortSpeedOf(Status: LongWord): LongWord;
begin
  case (Status and PortSpeedMask) shr PortSpeedShift of
    PortSpeedHigh:
      Result := UsbSpeedHigh;
    PortSpeedLow:
      Result := UsbSpeedLow;
  else
    Result := UsbSpeedFull;
  end;
end;

{ dwc2_hcd_hub_control's SetPortFeature(PORT_RESET), with hub.c's wait
  for the enable and its recovery: the speed, 0 if it did not enable. }
function ResetRootPort(Controller: PDwc2Controller): LongWord;
var
  Port: LongWord;
  Deadline: QWord;
begin
  Result := 0;
  Port := ReadHostPort(Controller);
  Write32(Controller, Dwc2HostPort, (Port and not PortSuspend) or PortPower or PortReset);
  SleepMilliseconds(PortResetMilliseconds);
  Port := ReadHostPort(Controller);
  Write32(Controller, Dwc2HostPort, Port and not PortReset);
  Deadline := ClockTickCount + MillisecondsToTicks(PortEnableMilliseconds);
  repeat
    Port := Read32(Controller, Dwc2HostPort);
    if (Port and PortConnectStatus) = 0 then
      Exit;
    if (Port and PortEnable) <> 0 then
      Break;
    SleepMilliseconds(1);
  until ClockTickCount > Deadline;
  if (Port and PortEnable) = 0 then
    Exit;
  { HFIR for the speed (dwc2_hprt0_enable), in case the port interrupt
    has not come yet. }
  Write32(Controller, Dwc2HostFrameInterval, (Read32(Controller, Dwc2HostFrameInterval) and not FrameIntervalMask) or
    (Dwc2FrameInterval(Read32(Controller, Dwc2UsbConfig), Port, Controller^.Hardware.FsPhyType) and
    FrameIntervalMask));
  Controller^.LinkState := LinkL0;
  SleepMilliseconds(ResetRecoveryMilliseconds);
  Result := PortSpeedOf(Port);
end;

function ResetPortAgain(Controller: PDwc2Controller; Hub: PDwc2Device; Port: LongWord; out Speed: LongWord): Boolean;
begin
  Speed := 0;
  if Hub = nil then
  begin
    Speed := ResetRootPort(Controller);
    Result := Speed <> 0;
  end
  else
    Result := not Hub^.IsGone and ResetUsbHubPortAfterWaking(Hub, Port, Speed) and
      UsbChildSpeedFitsHub(Speed, Hub^.Speed);
end;

function ReadControlPacketSize(Device: PDwc2Device; Length: Word; out Size: Word): Boolean;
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

function SetAddress(Controller: PDwc2Controller; Device: PDwc2Device; Address: LongWord): Boolean;
const
  RequestSetAddress = 5;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := Dwc2ControlTransfer(Device, 0, RequestSetAddress, Address, 0, nil, 0);
  if not Result then
    Exit;
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Device^.SlotId := Address;
  Controller^.Devices[Address] := Device;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  SleepMilliseconds(SetAddressRecoveryMilliseconds);
end;

{ hub_port_init's address and control packet size (Drivers.
  XhciContexts' hub.c rules). }
function AssignAddress(Controller: PDwc2Controller; Device: PDwc2Device; Attempt: LongWord;
  out Failed: PChar): Boolean;
var
  Size: Word;
  Speed, Address: LongWord;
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
    if not ResetPortAgain(Controller, PDwc2Device(Device^.Parent), DevicePortOf(Device), Speed) or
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
    SetControlPacketSize(Device, Size);
  Result := True;
end;

procedure ReportSetUpFailure(Controller: PDwc2Controller; Hub: PDwc2Device; Port, Attempt: LongWord; Reason: PChar);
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

function TrySetUpDevice(Controller: PDwc2Controller; Hub: PDwc2Device; Port, Speed, Attempt: LongWord;
  Place: PPUsbDevice): TSetUpOutcome;
var
  Device: PDwc2Device;
  Failed: PChar;
begin
  Device := CreateDeviceRecord(Controller, Hub, Port, Speed);
  if Device = nil then
    Exit(SetUpImpossible);
  Controller^.SettingUp := Device;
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
  Controller^.SettingUp := nil;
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

function SetUpDevice(Controller: PDwc2Controller; Hub: PDwc2Device; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
var
  Attempt: LongWord;
begin
  Result := False;
  for Attempt := 0 to XhciSetUpAttempts - 1 do
  begin
    if Attempt > 0 then
    begin
      SleepMilliseconds(SetUpRetryMilliseconds);
      if not ControllerIsLive(Controller) or not ResetPortAgain(Controller, Hub, Port, Speed) then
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

function Dwc2EnumerateHubDevice(Hub: PDwc2Device; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
begin
  Result := not Hub^.IsGone and (Speed <> UsbSpeedSuper) and
    SetUpDevice(PDwc2Controller(Hub^.Controller), Hub, Port, Speed, Place);
end;

function Dwc2ConfigureHub(Device: PDwc2Device; PortCount, ThinkTime: LongWord; IsMultipleTranslator: Boolean): Boolean;
begin
  Device^.HubPortCount := PortCount;
  Device^.HubThinkTime := ThinkTime and 3;
  Device^.HubIsMultipleTranslator := IsMultipleTranslator;
  Result := not Device^.IsGone;
end;

procedure FailDeviceTransfers(Controller: PDwc2Controller; Device: PDwc2Device);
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
      Device^.Endpoints[Index]^.Streaming := False;
    end;
  SignalEvent(Device^.TransferDone);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
end;

procedure TakeDeviceAway(Controller: PDwc2Controller; Device: PDwc2Device; What: PChar);
begin
  if Device^.IsTakenAway then
    Exit;
  Device^.IsTakenAway := True;
  NoteUsbDevicesChanged;
  if Device^.Hub <> nil then
    TakeUsbHubDevicesAway(Device);
  FailDeviceTransfers(Controller, Device);
  UsbTellDeviceGone(Device, What);
  AcquireMutex(Device^.TransferLock);
  ReleaseDevice(Controller, Device);
  ReleaseMutex(Device^.TransferLock);
  if Device^.KeepsNodes then
    FreeKeptUsbDeviceRecord(Device);
end;

procedure TakePortDeviceAway(Controller: PDwc2Controller; What: PChar);
var
  Device: PDwc2Device;
begin
  Device := Controller^.PortDevice;
  if Device = nil then
    Exit;
  Controller^.PortDevice := nil;
  TakeDeviceAway(Controller, Device, What);
end;

{ usb_reset_device: the port reset, the same address again, the
  configuration set again, the toggles back at DATA0. }
function Dwc2ResetDevice(Device: PDwc2Device): Boolean;
const
  RequestSetAddress = 5;
  RequestSetConfiguration = 9;
var
  Controller: PDwc2Controller;
  Speed, Address: LongWord;
  Index: Integer;
begin
  Controller := PDwc2Controller(Device^.Controller);
  Result := False;
  AcquireMutex(Controller^.Host.PortLock);
  if Device^.IsGone or Device^.IsTakenAway or not ControllerIsLive(Controller) then
  begin
    ReleaseMutex(Controller^.Host.PortLock);
    Exit;
  end;
  if ResetPortAgain(Controller, PDwc2Device(Device^.Parent), DevicePortOf(Device), Speed) and
     (Speed = Device^.Speed) then
  begin
    Address := Device^.SlotId;
    Device^.SlotId := 0;
    Result := Dwc2ControlTransfer(Device, 0, RequestSetAddress, Address, 0, nil, 0);
    Device^.SlotId := Address;
    if Result then
    begin
      SleepMilliseconds(SetAddressRecoveryMilliseconds);
      for Index := 1 to MaximumEndpoints do
        if Device^.Endpoints[Index] <> nil then
        begin
          Device^.Endpoints[Index]^.DataToggle := PidData0;
          Device^.Endpoints[Index]^.PingState := False;
        end;
      Result := Dwc2ControlTransfer(Device, 0, RequestSetConfiguration, Device^.ConfigurationValue, 0, nil, 0);
    end;
  end;
  ReleaseMutex(Controller^.Host.PortLock);
  if not Result then
  begin
    Device^.IsGone := True;
    SignalEvent(Controller^.PortsChanged);
  end;
end;

{ --- The port watcher ------------------------------------------------------------------- }

function DebounceRootPort(Controller: PDwc2Controller): Boolean;
var
  Stable, Waited: LongWord;
  Connected, WasConnected: Boolean;
begin
  Stable := 0;
  Waited := 0;
  WasConnected := (Read32(Controller, Dwc2HostPort) and PortConnectStatus) <> 0;
  while Waited < DebounceTimeoutMilliseconds do
  begin
    SleepMilliseconds(DebounceStepMilliseconds);
    Inc(Waited, DebounceStepMilliseconds);
    Connected := (Read32(Controller, Dwc2HostPort) and PortConnectStatus) <> 0;
    if Connected = WasConnected then
    begin
      Inc(Stable, DebounceStepMilliseconds);
      if Stable >= DebounceStableMilliseconds then
        Exit(Connected);
    end
    else
    begin
      Stable := 0;
      WasConnected := Connected;
    end;
  end;
  Result := False;
end;

procedure SetUpPluggedDevice(Controller: PDwc2Controller);
var
  Speed: LongWord;
begin
  if not DebounceRootPort(Controller) then
    Exit;
  Speed := ResetRootPort(Controller);
  if Speed = 0 then
  begin
    Controller^.PortFailed := True;
    ReportPort(Controller, ': the port could not be reset (enabled)');
    Exit;
  end;
  case Speed of
    UsbSpeedHigh:
      ReportPort(Controller, ': high speed device plugged in');
    UsbSpeedFull:
      ReportPort(Controller, ': full speed device plugged in');
  else
    ReportPort(Controller, ': low speed device plugged in');
  end;
  if not SetUpDevice(Controller, nil, 1, Speed, @Controller^.PortDevice) then
  begin
    Controller^.PortFailed := True;
    ReportPort(Controller, ': the device could not be set up');
  end;
end;

{ The root port's changes (hub_control's GetPortStatus with hub.c's
  port_event). }
procedure CheckPort(Controller: PDwc2Controller);
var
  Status: LongWord;
  ConnectChange: Boolean;
  Device: PDwc2Device;
begin
  Status := Read32(Controller, Dwc2HostPort);
  if Status = ControllerGoneValue then
  begin
    Controller^.IsDead := True;
    Exit;
  end;
  ConnectChange := AtomicExchange(Controller^.PortConnectChange, 0) <> 0;
  AtomicExchange(Controller^.Disconnected, 0);
  if AtomicExchange(Controller^.PortOverCurrentChange, 0) <> 0 then
    if (Status and PortOverCurrentActive) <> 0 then
      ReportPort(Controller, ': over-current');
  if Controller^.ReportedAhbErrors <> PtrUInt(Controller^.AhbErrors) then
  begin
    Controller^.ReportedAhbErrors := PtrUInt(Controller^.AhbErrors);
    ReportController(Controller, 'a channel had an AHB error (a bad DMA address): its transfer failed');
  end;
  Device := Controller^.PortDevice;
  if (Status and PortConnectStatus) = 0 then
  begin
    Controller^.PortFailed := False;
    if Device <> nil then
      TakePortDeviceAway(Controller, ': device unplugged');
    Exit;
  end;
  if Device <> nil then
  begin
    if Device^.EnumerateAgain and not Device^.IsGone then
    begin
      TakePortDeviceAway(Controller, ': device taken away to be set up again (a better driver wants it)');
      SetUpPluggedDevice(Controller);
    end
    else if Device^.IsGone then
    begin
      TakePortDeviceAway(Controller, ': device failed, taken away');
      Controller^.PortFailed := True;
    end
    else if ConnectChange or (((Status and PortEnable) = 0) and not Device^.PortSuspended) then
    begin
      TakePortDeviceAway(Controller, ': device taken away (its connection changed, or its port was disabled)');
      Controller^.PortFailed := False;
      SetUpPluggedDevice(Controller);
    end;
    Exit;
  end;
  if ConnectChange then
    Controller^.PortFailed := False;
  if not Controller^.PortFailed then
    SetUpPluggedDevice(Controller);
end;

procedure HandleDeadController(Controller: PDwc2Controller);
begin
  if Controller^.PortDevice = nil then
    Exit;
  ReportController(Controller, 'it stopped working (its registers read as all ones): its devices are taken away');
  TakePortDeviceAway(Controller, ': device taken away (its controller died)');
end;

procedure CheckPorts(Controller: PDwc2Controller);
var
  PreviousLevel: TPriorityLevel;
begin

  if Controller^.ClockGated or Controller^.IsAsleep then
    Exit;
  AcquireMutex(Controller^.Host.PortLock);
  if Controller^.IsDead then
    HandleDeadController(Controller)
  else if not Controller^.IsStopped then
  begin
    PreviousLevel := AcquireSpinLock(Controller^.Lock);
    RunUnreserveTimers(Controller);
    ReleaseSpinLock(Controller^.Lock, PreviousLevel);
    CheckPort(Controller);
    if Controller^.PortDevice <> nil then
      CheckUsbHubTree(Controller^.PortDevice);
    RemoveDetachedUsbNodes(Controller^.Host.Node);
  end;
  ReleaseMutex(Controller^.Host.PortLock);
end;

procedure RunPortWatcher(Context: Pointer);
var
  Controller: PDwc2Controller;
  Interval, Waited: LongWord;
begin
  Controller := PDwc2Controller(Context);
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
    if not Controller^.UsesInterrupts and not Controller^.ClockGated then
      QueueDeferredCall(Controller^.InterruptCall);
    if Waited >= PortWatchIntervalMilliseconds then
    begin
      Waited := 0;
      CheckPorts(Controller);
    end;
  end;
  SignalEvent(Controller^.WatcherEnded);
end;

function StartPortWatcher(Controller: PDwc2Controller): Boolean;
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
  Controller^.HasWatcher := CreateSystemThread(@RunPortWatcher, Controller, PortWatcherPriority, 'Dwc2Ports',
    False) <> nil;
  LeaveLedgerOwner(PreviousOwner);
  Result := Controller^.HasWatcher;
  if not Result then
    ReportController(Controller, 'its port watcher thread could not be made: plugging in is not noticed');
end;

function EndPortWatcher(Controller: PDwc2Controller): Boolean;
begin
  if not Controller^.HasWatcher then
    Exit(True);
  Controller^.WatcherStopping := True;
  SignalEvent(Controller^.PortsChanged);
  Result := WaitForEventWithOptions(Controller^.WatcherEnded, WatcherEndMilliseconds, False) = WaitSignaled;
  if Result then
    Controller^.HasWatcher := False;
end;

{ --- Root port power (hcd.c) ------------------------------------------------------------- }

{ dwc2_host_enter_clock_gating's PCGCTL steps. }
procedure EnterClockGating(Controller: PDwc2Controller);
var
  Gating: LongWord;
begin
  Gating := Read32(Controller, Dwc2PowerClockGating) or PowerClockStopPclk;
  Write32(Controller, Dwc2PowerClockGating, Gating);
  StallMicroseconds(5);
  Gating := Gating or PowerClockGateHclk;
  Write32(Controller, Dwc2PowerClockGating, Gating);
  StallMicroseconds(5);
  Controller^.ClockGated := True;
end;

procedure ExitClockGating(Controller: PDwc2Controller);
var
  Gating: LongWord;
begin
  Gating := Read32(Controller, Dwc2PowerClockGating) and not PowerClockGateHclk;
  Write32(Controller, Dwc2PowerClockGating, Gating);
  StallMicroseconds(5);
  Gating := Gating and not PowerClockStopPclk;
  Write32(Controller, Dwc2PowerClockGating, Gating);
  StallMicroseconds(5);
  Controller^.ClockGated := False;
end;

{ dwc2_port_suspend (no power down): the port suspended, the clocks
  gated unless the platform says not to. }
function Dwc2SuspendRootPort(Device: PDwc2Device): Boolean;
var
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
begin
  Controller := PDwc2Controller(Device^.Controller);
  if (Device^.Parent <> nil) or not ControllerIsLive(Controller) then
    Exit(False);
  if Controller^.LinkState = LinkL2 then
    Exit(True);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Write32(Controller, Dwc2HostPort, ReadHostPort(Controller) or PortSuspend);
  Controller^.LinkState := LinkL2;
  if not Controller^.Params.NoClockGating and (Controller^.Params.PowerDown = PowerDownNone) then
    EnterClockGating(Controller);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  Device^.PortSuspended := True;
  Result := True;
end;

{ dwc2_port_resume: the clocks back, resume signaling for
  USB_RESUME_TIMEOUT, then L0. }
function Dwc2ResumeRootPort(Device: PDwc2Device): Boolean;
var
  Controller: PDwc2Controller;
  PreviousLevel: TPriorityLevel;
begin
  Controller := PDwc2Controller(Device^.Controller);
  if (Device^.Parent <> nil) or not ControllerIsLive(Controller) then
    Exit(False);
  if Controller^.LinkState <> LinkL2 then
    Exit(True);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  if Controller^.ClockGated then
    ExitClockGating(Controller);
  Write32(Controller, Dwc2HostPort, (ReadHostPort(Controller) and not PortSuspend) or PortResume);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  SleepMilliseconds(ResumeMilliseconds);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Write32(Controller, Dwc2HostPort, ReadHostPort(Controller) and not PortResume);
  Controller^.LinkState := LinkL0;
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  Device^.PortSuspended := False;
  Result := True;
end;

function Dwc2RootPortLinkState(Device: PDwc2Device): LongWord;
var
  Controller: PDwc2Controller;
begin
  Controller := PDwc2Controller(Device^.Controller);
  if (Device^.Parent <> nil) or not ControllerIsLive(Controller) then
    Exit($FF);
  if Controller^.LinkState = LinkL2 then
    Result := LinkStateU3
  else
    Result := LinkStateU0;
end;

{ --- Starting a controller ---------------------------------------------------------------- }

procedure WriteStartLine(Controller: PDwc2Controller);
var
  Release: ShortString;
begin
  Dwc2ReleaseText(Controller^.Hardware.SynopsysId, Release);
  Release[Length(Release) + 1] := #0;
  DebugBeginMessage;
  DebugWriteTag('usb');
  DebugWrite('DWC2 controller ');
  WriteControllerName(Controller);
  DebugWrite(': ');
  DebugWrite(Dwc2PlatformName(Controller^.PlatformKind));
  DebugWrite(', core ');
  DebugWrite(PChar(@Release[1]));
  DebugWrite(', ');
  DebugWriteDecimal(Controller^.Params.HostChannels);
  DebugWrite(' channels, FIFOs ');
  DebugWriteDecimal(Controller^.Params.HostRxFifoSize);
  DebugWrite('/');
  DebugWriteDecimal(Controller^.Params.HostNonPeriodicTxFifoSize);
  DebugWrite('/');
  DebugWriteDecimal(Controller^.Params.HostPeriodicTxFifoSize);
  DebugWrite(' of ');
  DebugWriteDecimal(Controller^.Hardware.TotalFifoSize);
  DebugWrite(' words, buffer DMA');
  if Controller^.Hardware.DescriptorDma then
    DebugWrite(' (descriptor DMA there, not used)');
  case Controller^.Params.PhyType of
    PhyTypeUtmi:
      DebugWrite(', UTMI+ PHY');
    PhyTypeUlpi:
      DebugWrite(', ULPI PHY');
  else
    DebugWrite(', full speed PHY');
  end;
  if Controller^.ByteSwap then
    DebugWrite(', big-endian registers');
  if Controller^.UsesInterrupts then
    DebugWrite(', interrupts')
  else
    DebugWrite(', polled');
  DebugWrite(', ');
  DebugWriteLine(DmaCoherenceText(Controller^.Host.Dma));
  DebugEndMessage;
end;

{ dwc2_hcd_reinit's channel and list state. }
procedure ResetSchedules(Controller: PDwc2Controller);
var
  Index: LongWord;
  List: TDwc2List;
begin
  for List := Low(TDwc2List) to High(TDwc2List) do
  begin
    Controller^.ListHeads[List] := nil;
    Controller^.ListTails[List] := nil;
  end;
  Controller^.NonPeriodicNext := nil;
  Controller^.SplitOrderCount := 0;
  Controller^.AvailableChannels := Controller^.Params.HostChannels;
  for Index := 0 to MaximumHostChannels - 1 do
  begin
    FillMemory(@Controller^.Channels[Index], SizeOf(TDwc2Channel), 0);
    Controller^.Channels[Index].Number := Index;
    Controller^.Channels[Index].IsFree := Index < Controller^.Params.HostChannels;
  end;
  if Controller^.Params.HostChannels > 0 then
    for Index := 0 to Controller^.Params.HostChannels - 1 do
    ChannelCleanup(Controller, @Controller^.Channels[Index]);
  FillMemory(@Controller^.HighSpeedMap, SizeOf(Controller^.HighSpeedMap), 0);
  FillMemory(@Controller^.RootTranslator, SizeOf(Controller^.RootTranslator), 0);
  FillMemory(@Controller^.Translators[0], SizeOf(Controller^.Translators), 0);
  FillMemory(@Controller^.Unreserving[0], SizeOf(Controller^.Unreserving), 0);
  Controller^.PeriodicMicroseconds := 0;
  Controller^.PeriodicEndpointCount := 0;
end;

function ReadProperties(Controller: PDwc2Controller): Boolean;
var
  Text: array[0..31] of Char;
  Device: PPlatformDevice;
begin
  Device := Controller^.Platform;
  FillMemory(@Controller^.Properties, SizeOf(TDwc2Properties), 0);
  Controller^.Properties.DisableOverCurrent := PlatformHasProperty(Device, 'disable-over-current');
  Controller^.Properties.UsbRoleSwitch := PlatformHasProperty(Device, 'usb-role-switch');
  FillMemory(@Text[0], SizeOf(Text), 0);
  if PlatformPropertyText(Device, 'maximum-speed', @Text[0], SizeOf(Text)) then
  begin
    if TextIsEqual(@Text[0], 'full-speed') then
      Controller^.Properties.MaximumSpeed := UsbSpeedFull
    else if TextIsEqual(@Text[0], 'low-speed') then
      Controller^.Properties.MaximumSpeed := UsbSpeedLow
    else if TextIsEqual(@Text[0], 'high-speed') then
      Controller^.Properties.MaximumSpeed := UsbSpeedHigh;
  end;
  Result := True;
end;

function StartController(Controller: PDwc2Controller): Boolean;
var
  Raw: LongWord;
  PortValue: LongWord;
begin
  Result := False;
  if Controller^.Host.Number = 0 then
    Controller^.Host.Number := NewUsbControllerNumber;
  { dwc2_check_core_endianness and dwc2_check_core_version. }
  Controller^.ByteSwap := False;
  Raw := Read32(Controller, Dwc2SynopsysId);
  if Raw = ControllerGoneValue then
  begin
    ReportController(Controller, 'its registers read as all ones');
    Exit;
  end;
  Controller^.ByteSwap := Dwc2NeedsByteSwap(Raw);
  Controller^.Hardware.SynopsysId := Read32(Controller, Dwc2SynopsysId);
  if not Dwc2IsKnownCore(Controller^.Hardware.SynopsysId) then
  begin
    ReportController(Controller, 'not a DWC2 core (GSNPSID)');
    Exit;
  end;
  Controller^.Hardware.OperatingMode := Read32(Controller, Dwc2HardwareConfig2) and Config2OperatingModeMask;
  if Dwc2ModeIsDevice(Controller^.Hardware.OperatingMode) then
  begin
    ReportController(Controller, 'a device-only core: no host mode');
    Exit;
  end;
  if not CoreReset(Controller) then
  begin
    ReportController(Controller, 'it does not come out of its core soft reset');
    Exit;
  end;
  Dwc2ReadHardwareParams(Controller^.Hardware.SynopsysId, Read32(Controller, Dwc2HardwareConfig1),
    Read32(Controller, Dwc2HardwareConfig2), Read32(Controller, Dwc2HardwareConfig3),
    Read32(Controller, Dwc2HardwareConfig4), Read32(Controller, Dwc2RxFifoSize),
    Read32(Controller, Dwc2NonPeriodicTxFifoSize), Read32(Controller, Dwc2HostPeriodicTxFifoSize),
    Controller^.Hardware);
  if Controller^.Hardware.Architecture = ArchitectureExternalDma then
  begin
    ReportController(Controller, 'external DMA mode is not supported (as in Linux)');
    Exit;
  end;
  ForceHostMode(Controller);
  ReadProperties(Controller);
  if not Dwc2InitParams(Controller^.Hardware, Controller^.PlatformKind, Controller^.Properties, Controller^.Params) then
  begin
    ReportController(Controller, '"maximum-speed" cannot be low-speed');
    Exit;
  end;
  if not Controller^.Params.HostDma then
  begin
    ReportController(Controller, 'a FIFO (slave) mode core: not driven yet (buffer DMA only)');
    Exit;
  end;
  Controller^.Params.DescriptorDma := False;
  if (Controller^.StatusDma.Address = nil) and
     not AllocateDmaBuffer(Controller^.Host.Dma, 4096, DmaShared, Controller^.StatusDma) then
  begin
    ReportController(Controller, 'no memory for its status buffer');
    Exit;
  end;
  InitializeSpinLock(Controller^.Lock);
  InitializeDeferredCall(Controller^.InterruptCall, @HandleInterrupts, Controller);
  SetGlobalInterrupts(Controller, False);
  Controller^.InterruptsHeld := False;
  if not CoreInit(Controller, True) then
  begin
    ReportController(Controller, 'its PHY did not come up (a core reset failed)');
    Exit;
  end;
  ResetSchedules(Controller);
  CoreHostInit(Controller);
  Controller^.LinkState := LinkL0;
  Controller^.ClockGated := False;
  Controller^.IsDead := False;
  Controller^.UsesInterrupts := ConnectPlatformInterrupt(Controller^.Platform, 0, @HandleDwc2Interrupt, Controller);
  Controller^.InterruptConnected := Controller^.UsesInterrupts;
  Controller^.IsStopped := False;
  Controller^.IsAsleep := False;
  Controller^.Host.IsRunning := True;
  if Controller^.UsesInterrupts then
    SetGlobalInterrupts(Controller, True);
  WriteStartLine(Controller);
  PortValue := ReadHostPort(Controller);
  if (PortValue and PortPower) = 0 then
    Write32(Controller, Dwc2HostPort, PortValue or PortPower);
  SleepMilliseconds(PortSettleMilliseconds);
  if UsbPortWatchersMayRun then
    StartPortWatcher(Controller)
  else
    CheckPorts(Controller);
  Result := True;
end;

{ dwc2_hcd_stop: the devices taken away (their nodes kept), the host
  interrupts off, the port's power off. }
function StopController(Controller: PDwc2Controller): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  if not EndPortWatcher(Controller) then
  begin
    ReportController(Controller, 'its port watcher did not end in time: not stopped');
    Exit(False);
  end;
  AcquireMutex(Controller^.Host.PortLock);
  if Controller^.PortDevice <> nil then
    Controller^.PortDevice^.KeepsNodes := True;
  TakePortDeviceAway(Controller, ': device taken away (its controller stops)');
  if Controller^.ClockGated then
    ExitClockGating(Controller);
  PreviousLevel := AcquireSpinLock(Controller^.Lock);
  Controller^.IsStopped := True;
  Controller^.Host.IsRunning := False;
  KillTransfers(Controller);
  SetGlobalInterrupts(Controller, False);
  Controller^.InterruptMask := 0;
  Write32(Controller, Dwc2InterruptMask, 0);
  Write32(Controller, Dwc2HostAllChannelsInterruptMask, 0);
  Write32(Controller, Dwc2HostPort, ReadHostPort(Controller) and not PortPower);
  ReleaseSpinLock(Controller^.Lock, PreviousLevel);
  ReleaseMutex(Controller^.Host.PortLock);
  SleepMilliseconds(1);
  if Controller^.InterruptConnected then
  begin
    DisconnectPlatformInterrupt(Controller^.Platform, 0, @HandleDwc2Interrupt, Controller);
    Controller^.InterruptConnected := False;
  end;
  Controller^.UsesInterrupts := False;
  CancelDeferredCall(Controller^.InterruptCall);
  Result := True;
end;

{ System sleep: the controller stops before (its devices' nodes kept)
  and starts again after, its devices set up afresh (the registers are
  not kept as dwc2_backup_host_registers keeps them). }
procedure SuspendDwc2ForSleep(Context: Pointer);
var
  Controller: PDwc2Controller;
begin
  Controller := PDwc2Controller(Context);
  if Controller^.IsStopped then
    Exit;
  if StopController(Controller) then
    Controller^.IsAsleep := True;
end;

procedure ResumeDwc2AfterSleep(Context: Pointer);
var
  Controller: PDwc2Controller;
begin
  Controller := PDwc2Controller(Context);
  if not Controller^.IsAsleep then
    Exit;
  Controller^.IsAsleep := False;
  if not StartController(Controller) then
    ReportController(Controller, 'it did not start again after sleep');
end;

{ --- Operations ------------------------------------------------------------------------- }

function OperationControlTransfer(Device: PUsbDevice; RequestType, Request: Byte; Value, Index: Word;
  Buffer: Pointer; Length: Word): Boolean;
begin
  Result := Dwc2ControlTransfer(PDwc2Device(Device), RequestType, Request, Value, Index, Buffer, Length);
end;

function OperationBulkTransfer(Device: PUsbDevice; EndpointAddress: Byte; Buffer: Pointer; Length: LongWord;
  out Transferred: LongWord; TimeoutMilliseconds: LongWord): TUsbTransferStatus;
begin
  Result := Dwc2BulkTransfer(PDwc2Device(Device), EndpointAddress, Buffer, Length, Transferred, TimeoutMilliseconds);
end;

function OperationInterruptOutTransfer(Device: PUsbDevice; Address: Byte; Buffer: Pointer;
  Length: LongWord): TUsbTransferStatus;
var
  Endpoint: PDwc2Endpoint;
  Transferred: LongWord;
begin
  Endpoint := EndpointOf(PDwc2Device(Device), Address);
  if (Endpoint = nil) or (Endpoint^.EndpointType <> EndpointInterrupt) or Endpoint^.IsInput then
    Exit(UsbTransferFailed);
  Result := Dwc2BulkTransfer(PDwc2Device(Device), Address, Buffer, Length, Transferred, 0);
end;

function OperationOpenBulkEndpoints(Device: PUsbDevice; InAddress, OutAddress: Byte;
  InMaximumPacket, OutMaximumPacket: Word): Boolean;
begin
  Result := Dwc2OpenBulkIn(PDwc2Device(Device), InAddress, InMaximumPacket) and
    Dwc2OpenBulkOut(PDwc2Device(Device), OutAddress, OutMaximumPacket);
end;

function OperationOpenBulkOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := Dwc2OpenBulkOut(PDwc2Device(Device), Address, MaximumPacket);
end;

function OperationOpenBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word): Boolean;
begin
  Result := Dwc2OpenBulkIn(PDwc2Device(Device), Address, MaximumPacket);
end;

function OperationOpenInterruptOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte): Boolean;
begin
  Result := Dwc2OpenInterruptOut(PDwc2Device(Device), Address, MaximumPacket, Interval);
end;

function OperationClearEndpointHalt(Device: PUsbDevice; Address: Byte): Boolean;
begin
  Result := Dwc2ClearEndpointHalt(PDwc2Device(Device), Address);
end;

procedure OperationDisableInterface(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo);
begin
  Dwc2DisableInterface(PDwc2Device(Device), UsbInterface);
end;

function OperationStartInterruptIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := Dwc2StartInterruptIn(PDwc2Device(Device), Address, MaximumPacket, Interval, Handler, Context);
end;

function OperationStartBulkIn(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Length: LongWord;
  Handler: TUsbReportHandler; Context: Pointer): Boolean;
begin
  Result := Dwc2StartBulkIn(PDwc2Device(Device), Address, MaximumPacket, Length, Handler, Context);
end;

procedure OperationHoldReports(Device: PUsbDevice; Address: Byte);
begin
  Dwc2HoldReports(PDwc2Device(Device), Address);
end;

procedure OperationReleaseReports(Device: PUsbDevice; Address: Byte);
begin
  Dwc2ReleaseReports(PDwc2Device(Device), Address);
end;

function OperationOpenIsochronousOut(Device: PUsbDevice; Address: Byte; MaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := Dwc2OpenIsochronousOut(PDwc2Device(Device), Address, MaximumPacket, Interval, Limit, InterruptEvery,
    Routines, Context);
end;

function OperationOpenIsochronousIn(Device: PUsbDevice; Address: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit, InterruptEvery: Integer; const Routines: TIsochronousRoutines; Context: Pointer): Boolean;
begin
  Result := Dwc2OpenIsochronousIn(PDwc2Device(Device), Address, RawMaximumPacket, Interval, Limit, InterruptEvery,
    Routines, Context);
end;

procedure OperationCloseIsochronous(Device: PUsbDevice);
begin
  Dwc2CloseIsochronous(PDwc2Device(Device));
end;

procedure OperationCloseIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  Dwc2CloseIsochronousEndpoint(PDwc2Device(Device), Address);
end;

procedure OperationStartIsochronous(Device: PUsbDevice);
begin
  Dwc2StartIsochronous(PDwc2Device(Device));
end;

procedure OperationStopIsochronous(Device: PUsbDevice);
begin
  Dwc2StopIsochronous(PDwc2Device(Device));
end;

procedure OperationStartIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  Dwc2StartIsochronousEndpoint(PDwc2Device(Device), Address);
end;

procedure OperationStopIsochronousEndpoint(Device: PUsbDevice; Address: Byte);
begin
  Dwc2StopIsochronousEndpoint(PDwc2Device(Device), Address);
end;

function OperationDeviceStreamsOpen(Device: PUsbDevice): Boolean;
begin
  Result := Dwc2DeviceStreamsOpen(PDwc2Device(Device));
end;

{ The frame number (frames: microframes shifted down at high speed). }
function OperationCurrentFrame(Device: PUsbDevice): LongWord;
var
  Controller: PDwc2Controller;
begin
  Controller := PDwc2Controller(Device^.Controller);
  if Controller^.ClockGated or not ControllerIsLive(Controller) then
    Exit(0);
  Result := CurrentFrameNumber(Controller);
  if PortIsHighSpeed(Controller) then
    Result := Result shr 3;
  Result := Result and $7FF;
end;

function OperationDeviceCanDoStreams(Device: PUsbDevice): Boolean;
begin
  Result := False;
end;

function OperationEnumerateHubDevice(Hub: PUsbDevice; Port, Speed: LongWord; Place: PPUsbDevice): Boolean;
begin
  Result := Dwc2EnumerateHubDevice(PDwc2Device(Hub), Port, Speed, Place);
end;

function OperationConfigureHub(Device: PUsbDevice; PortCount, ThinkTime: LongWord;
  IsMultipleTranslator: Boolean): Boolean;
begin
  Result := Dwc2ConfigureHub(PDwc2Device(Device), PortCount, ThinkTime, IsMultipleTranslator);
end;

function OperationResetDevice(Device: PUsbDevice): Boolean;
begin
  Result := Dwc2ResetDevice(PDwc2Device(Device));
end;

procedure OperationTakeDeviceAway(Device: PUsbDevice; What: PChar);
begin
  TakeDeviceAway(PDwc2Controller(Device^.Controller), PDwc2Device(Device), What);
end;

procedure OperationEnumerateDeviceAgain(Device: PUsbDevice);
begin
  if (Device = nil) or Device^.IsTakenAway then
    Exit;
  Device^.EnumerateAgain := True;
  SignalEvent(PDwc2Controller(Device^.Controller)^.PortsChanged);
end;

procedure OperationWakePortWatcher(Device: PUsbDevice);
begin
  SignalEvent(PDwc2Controller(Device^.Controller)^.PortsChanged);
end;

procedure OperationPauseDevicePipes(Device: PUsbDevice);
begin
  Dwc2PauseDevicePipes(PDwc2Device(Device));
end;

procedure OperationResumeDevicePipes(Device: PUsbDevice);
begin
  Dwc2ResumeDevicePipes(PDwc2Device(Device));
end;

function OperationSuspendRootPort(Device: PUsbDevice): Boolean;
begin
  Result := Dwc2SuspendRootPort(PDwc2Device(Device));
end;

function OperationResumeRootPort(Device: PUsbDevice): Boolean;
begin
  Result := Dwc2ResumeRootPort(PDwc2Device(Device));
end;

function OperationRootPortLinkState(Device: PUsbDevice): LongWord;
begin
  Result := Dwc2RootPortLinkState(PDwc2Device(Device));
end;

function OperationControllerSuspendedAtRuntime(Device: PUsbDevice): Boolean;
begin
  Result := PDwc2Controller(Device^.Controller)^.ClockGated;
end;

function OperationVisitDevices(Host: PUsbHostController; Visit: TUsbDeviceVisitor; Context: Pointer): Boolean;
var
  Controller: PDwc2Controller;
  Address: Integer;
  Device: PDwc2Device;
begin
  Result := True;
  Controller := PDwc2Controller(Host^.Driver);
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
  Controller: PDwc2Controller;
  Status: LongWord;
  Device: PDwc2Device;
begin
  Controller := PDwc2Controller(Host^.Driver);
  if Controller^.IsStopped then
    Exit;
  AcquireMutex(Controller^.Host.PortLock);
  DebugBeginMessage;
  DebugWriteTag('usb');
  DebugWrite('Controller ');
  WriteControllerName(Controller);
  DebugWriteLine(': DWC2, 1 port');
  DebugEndMessage;
  if Controller^.ClockGated then
    Status := 0
  else
    Status := Read32(Controller, Dwc2HostPort);
  Device := Controller^.PortDevice;
  if ((Status and (PortConnectStatus or PortEnable or PortOverCurrentActive)) <> 0) or (Device <> nil) then
  begin
    DebugBeginMessage;
    DebugWriteTag('usb');
    WriteUsbRootPortLocation(@Controller^.Host, 1);
    if (Status and PortConnectStatus) <> 0 then
      DebugWrite(': connected')
    else
      DebugWrite(': nothing connected');
    if (Status and PortEnable) <> 0 then
      DebugWrite(', enabled')
    else
      DebugWrite(', not enabled');
    if Controller^.LinkState = LinkL2 then
      DebugWrite(', suspended');
    if (Status and PortOverCurrentActive) <> 0 then
      DebugWrite(', over-current');
    if Device <> nil then
    begin
      DebugWrite(',');
      WriteUsbDeviceIdentity(Device);
    end
    else if Controller^.PortFailed then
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
  StartPortWatcher(PDwc2Controller(Host^.Driver));
end;

const
  Dwc2Operations: TUsbHostControllerOperations = (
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

{ --- On the device tree and ACPI ---------------------------------------------------------- }

function FindController(Device: PPlatformDevice): PDwc2Controller;
var
  Index: Integer;
begin
  for Index := 0 to ControllerCount - 1 do
    if Controllers[Index]^.Platform = Device then
      Exit(Controllers[Index]);
  Result := nil;
end;

function ControllerOfNode(Node: PDeviceNode): PDwc2Controller;
var
  Index: Integer;
begin
  for Index := 0 to ControllerCount - 1 do
    if Controllers[Index]^.Host.Node = Node then
      Exit(Controllers[Index]);
  Result := nil;
end;

{ The controller's record, kept with its number across restarts; nil
  if it runs, or there is no room. }
function ControllerRecordFor(Device: PPlatformDevice; Node: PDeviceNode): PDwc2Controller;
var
  Number: LongWord;
  Status: TDmaBuffer;
  Registered: Boolean;
begin
  Result := FindController(Device);
  if Result <> nil then
  begin
    if not Result^.IsStopped then
      Exit(nil);
    Number := Result^.Host.Number;
    Status := Result^.StatusDma;
    Registered := Result^.PowerHandlerRegistered;
    FillMemory(PByte(Result) + SizeOf(TUsbHostController), SizeOf(TDwc2Controller) - SizeOf(TUsbHostController), 0);
    Result^.Host.Number := Number;
    Result^.StatusDma := Status;
    Result^.PowerHandlerRegistered := Registered;
  end
  else
  begin
    if ControllerCount >= MaximumControllers then
      Exit(nil);
    Result := PDwc2Controller(AllocateZeroedKernelMemory(SizeOf(TDwc2Controller)));
    if Result = nil then
      Exit;
    SetKernelMemoryOwner(Result, LedgerOwnerKernel);
    InitializeMutex(Result^.Host.PortLock);
    Result^.Host.Operations := @Dwc2Operations;
    Result^.Host.Driver := Result;
    Result^.Host.Kind := 'DWC2';
    Result^.Host.Pci := nil;
    Controllers[ControllerCount] := Result;
    Inc(ControllerCount);
    RegisterUsbHostController(@Result^.Host);
  end;
  Result^.Platform := Device;
  Result^.IsStopped := True;
  InitializeEvent(Result^.PortsChanged, EventKindSynchronization, False);
  InitializeEvent(Result^.WatcherEnded, EventKindNotification, False);
  Result^.Host.Node := Node;
end;

var
  StartingNode: PDeviceNode;
  PlatformStarted: Boolean;

function ProbePlatformController(Device: PPlatformDevice): Boolean;
var
  Controller: PDwc2Controller;
  Length: QWord;
  Node: PDeviceNode;
  Index: Integer;
  Kind: TDwc2Platform;
begin
  Result := False;
  PlatformStarted := False;
  Node := StartingNode;
  if Node = nil then
    Node := PDeviceNode(Device^.DeviceNode);
  Controller := ControllerRecordFor(Device, Node);
  if Controller = nil then
    Exit;
  Controller^.PlatformKind := Dwc2PlatformGeneric;
  for Index := 0 to Dwc2PlatformIdCount - 1 do
    if (Dwc2PlatformId(Index) <> nil) and PlatformDeviceHasId(Device, Dwc2PlatformId(Index)) and
       Dwc2PlatformOfId(Dwc2PlatformId(Index), Kind) then
    begin
      Controller^.PlatformKind := Kind;
      Break;
    end;
  { dwc2_driver_probe's 32-bit DMA mask. }
  Controller^.Host.Dma := Device^.Dma;
  LimitDmaBusAddresses(Controller^.Host.Dma, QWord($100000000));
  if Controller^.Registers = nil then
    Controller^.Registers := PByte(MapPlatformMemory(Device, 0, Length))
  else
    Length := Controller^.RegistersBytes;
  Controller^.RegistersBytes := Length;
  if (Controller^.Registers = nil) or (Length < Dwc2ChannelFifoBase) then
    Exit;
  PlatformStarted := StartController(Controller);
  if PlatformStarted and not Controller^.PowerHandlerRegistered then
  begin
    RegisterPowerHandler('DWC2', PowerStageBuses, @SuspendDwc2ForSleep, @ResumeDwc2AfterSleep, Controller);
    Controller^.PowerHandlerRegistered := True;
  end;
  Result := True;
end;

function StartDwc2Device(Node: PDeviceNode): TDeviceStartStatus;
begin
  StartingNode := Node;
  Result := StartWithPlatformProbe(Node, @ProbePlatformController, 'its registers are missing');
  StartingNode := nil;
  if (Result = DeviceStartOk) and not PlatformStarted then
  begin
    SetNodeReason(Node, 'the controller could not be reset or set up for host mode');
    Result := DeviceStartFailed;
  end;
end;

function StopDwc2Node(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PDwc2Controller;
begin
  Controller := ControllerOfNode(Node);
  Result := (Controller = nil) or Controller^.IsStopped or StopController(Controller);
end;

function StopPlatformDwc2(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PDwc2Controller;
begin
  Controller := FindController(Device);
  Result := (Controller = nil) or Controller^.IsStopped or StopController(Controller);
end;

procedure RemovePlatformDwc2(Device: PPlatformDevice; Node: PDeviceNode);
begin
end;

var
  Dwc2Ids: array[0..39] of PChar;
  Dwc2Matches: array[0..41] of TDeviceMatch;
  Dwc2Description: TDriverDescription;

const
  AcpiIds: array[0..1] of PChar = ('BCM2848', nil);
  AcpiDriver: TPlatformDriver = (
    Name: 'dwc2';
    Ids: @AcpiIds[0];
    Probe: @ProbePlatformController);

procedure RegisterDwc2Driver;
var
  Index, Count: Integer;
  Id: PChar;
begin
  Count := 0;
  for Index := 0 to Dwc2PlatformIdCount - 1 do
  begin
    Id := Dwc2PlatformId(Index);
    { The ACPI id is not a compatible string. }
    if (Id = nil) or (Id[0] in ['A'..'Z']) or (Count > High(Dwc2Ids)) then
      Continue;
    Dwc2Ids[Count] := Id;
    Inc(Count);
  end;
  FillCompatibleMatches(Dwc2Matches, Dwc2Ids[0..Count - 1]);
  RegisterDeviceTreeDriver(Dwc2Description, 'dwc2', @Dwc2Matches[0], DeviceServiceIoSystem, @StartDwc2Device);
  Dwc2Description.StopDevice := @StopDwc2Node;
  RegisterAcpiPlatformDriver(AcpiDriver, 'dwc2-platform', DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(AcpiDriver, @StopPlatformDwc2, @RemovePlatformDwc2, nil, nil);
end;

function Dwc2ControllerCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to ControllerCount - 1 do
    if not Controllers[Index]^.IsStopped then
      Inc(Result);
end;

end.
