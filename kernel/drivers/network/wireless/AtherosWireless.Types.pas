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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The QCA6174/QCA9377 driver's state: the PCI function and its copy
  engines (ath10k_pci, ath10k_ce), HTC's endpoints (ath10k_htc), WMI's
  waits (ath10k_wmi), HTT's receive ring and transmit slots
  (ath10k_htt), and the station's vdev, peers and scan (ath10k_vif,
  ath10k_peer, ar->scan), in one record. Linux's skbs become fixed DMA
  slots: received buffers are handed back as soon as they are read,
  frames to send are copied into a slot that stays the target's until
  its completion comes.
}
unit AtherosWireless.Types;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Pci,
  Io.Dma,
  Wireless.Adapters,
  Wireless.Devices,
  AtherosWireless.Registers,
  AtherosWireless.CopyEngine,
  AtherosWireless.FirmwareFile,
  AtherosWireless.Regulatory,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiEvents,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands,
  AtherosWireless.Capabilities,
  AtherosWireless.HtcFrames;

const
  { Receive slots of the copy engines that bring messages (CE1, CE2):
    their attributes' src_sz_max (pipe->buf_sz). }
  PipeSlotsPerChunk = 32;
  MaximumPipeChunks = 16;
  { The HTT receive ring (HTT_RX_RING_SIZE, HTT_RX_RING_FILL_LEVEL). }
  HttRingSize = 2048;
  HttRingMask = HttRingSize - 1;
  HttRingFillLevel = HttRingSize div 2 - 1;
  HttBufferBytes = 2048;
  HttBuffersPerChunk = 32;
  HttPoolChunks = 36;
  HttPoolBuffers = HttPoolChunks * HttBuffersPerChunk;
  { ATH10K_HTT_MAX_NUM_REFILL; the retry delays. }
  HttMaximumRefill = 100;
  HttRefillRetryMilliseconds = 50;
  HttRefillReschedMilliseconds = 5;
  { Transmit slots: the 40-byte htt_data_tx_desc buffer, then the
    frame. Linux allows 1056 frames in flight (TARGET_TLV_NUM_MSDU_DESC
    stays in the resource config). }
  TransmitSlotCount = 256;
  TransmitSlotBytes = 4096;
  TransmitBufferBytes = 40;
  TransmitFrameOffset = 64;
  { HTT messages to the target (version request, ring config, aggr)
    sent on CE4 with their HTC header. }
  ControlSlotCount = 16;
  ControlSlotBytes = 256;
  { WMI. }
  WmiCommandHeaderBytes = 4;
  WmiCommandCapacity = 2048 - HtcHeaderBytes - WmiCommandHeaderBytes;
  ServiceReadyCapacity = 2048;
  MaximumHostMemoryBuffers = 16;
  { Peers (ath10k_peer). }
  MaximumPeers = 8;
  MaximumPeerIds = 4;
  { Scan states (ATH10K_SCAN_*). }
  ScanIdle = 0;
  ScanStarting = 1;
  ScanRunning = 2;
  ScanAborting = 3;
  { Boot stages for ath10k.stage=N. }
  StageProbe = 1;
  StageBmi = 2;
  StageFirmware = 3;
  StageServices = 4;
  StageFull = 9;
  PollMilliseconds = 20;
  MaximumWmiChannels = 64;
  MaximumKeySlots = 5;

type
  TAtherosPipe = record
    Number: Integer;
    Attributes: TCopyEngineAttributes;
    Base: LongWord;
    Source: TCopyEngineRing;
    Destination: TCopyEngineRing;
    SourceMemory: TDmaBuffer;
    DestinationMemory: TDmaBuffer;
    { Send pipes CE0 and CE3: a bounce slot per descriptor. }
    Bounce: TDmaBuffer;
    BounceBytes: LongWord;
    { Receive pipes: Destination.Count slots of SlotBytes. }
    SlotBytes: LongWord;
    SlotChunks: array[0..MaximumPipeChunks - 1] of TDmaBuffer;
    SlotChunkCount: Integer;
    HasSendCallback: Boolean;
    HasReceiveCallback: Boolean;
    Received: QWord;
  end;
  PAtherosPipe = ^TAtherosPipe;

  TAtherosEndpoint = record
    Service: Word;
    UplinkPipe: Byte;
    DownlinkPipe: Byte;
    Connected: Boolean;
    CreditFlow: Boolean;
    Credits: LongInt;
    CreditSize: LongInt;
    MaximumMessage: LongWord;
    Sequence: Byte;
  end;

  TAtherosPeer = record
    Used: Boolean;
    VdevId: LongWord;
    Address: TWmiAddressBytes;
    PeerIds: array[0..MaximumPeerIds - 1] of Integer;
  end;

  THostMemoryBuffer = record
    Memory: TDmaBuffer;
    RequestId: LongWord;
    Length: LongWord;
  end;

  PAtherosDevice = ^TAtherosDevice;
  { A message for an HTC endpoint (its HTC header and trailer gone), or
    what a receive pipe brought (the HTC header first). Dispatch level. }
  TAtherosMessageHandler = procedure(Device: PAtherosDevice; Data: PByte; Length: Integer);

  TAtherosDevice = record
    Pci: PPciDevice;
    { The device node (Io.DeviceNodes), for the firmware requests. }
    Node: Pointer;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    ChipId: LongWord;
    TargetVersion: LongWord;
    TargetType: LongWord;
    Chip: PAtherosChip;
    LinkControl: Word;
    ExpressCapability: Word;
    MessageInterrupt: Boolean;
    LineInterrupt: Boolean;
    Stage: Integer;
    Name: array[0..15] of Char;

    { Copy engines (ath10k_ce: ce_lock). }
    Pipes: array[0..HostCopyEngineCount - 1] of TAtherosPipe;
    PipeLock: TSpinLock;
    DiagMemory: TDmaBuffer;
    DiagMutex: TMutex;
    BmiRequest: TDmaBuffer;
    BmiResponse: TDmaBuffer;
    BmiDoneSent: Boolean;

    { Interrupts, the deferred routine, the poll. }
    ServiceLock: TSpinLock;
    ServiceCall: TDeferredCall;
    PollTimer: TTimer;
    PollCall: TDeferredCall;
    RefillTimer: TTimer;
    RefillCall: TDeferredCall;
    Started: Boolean;
    Stopped: Boolean;
    Crashed: Boolean;
    Interrupts: QWord;
    { ath10k_core_restart's states: a restart under way (a crash then
      wedges the device, ATH10K_STATE_RESTARTED), the device given up
      (ATH10K_STATE_WEDGED), stopped for system sleep. }
    Restarting: Boolean;
    Wedged: Boolean;
    Suspended: Boolean;
    Restarts: LongWord;
    { ar->target_suspend: HTC's SEND_SUSPEND_COMPLETE. }
    TargetSuspended: TEvent;

    { HTC (ath10k_htc: tx_lock). }
    Endpoints: array[0..HtcEndpointCount - 1] of TAtherosEndpoint;
    HtcLock: TSpinLock;
    TotalCredits: LongInt;
    CreditSize: LongInt;
    AlternateCreditSize: LongInt;
    { The extended READY's max_msgs_per_htc_bundle (0 without it). }
    MaximumMessagesPerBundle: LongInt;
    ControlResponse: array[0..HtcControlResponseCapacity - 1] of Byte;
    ControlResponseLength: Integer;
    ControlResponseDone: TEvent;
    WmiEndpoint: Integer;
    HttEndpoint: Integer;
    EndpointHandlers: array[0..HtcEndpointCount - 1] of TAtherosMessageHandler;
    PipeReceived: TAtherosMessageHandler;

    { WMI (ath10k_wmi). }
    WmiMutex: TMutex;
    WmiCommand: array[0..WmiCommandCapacity - 1] of Byte;
    CreditsReturned: TEvent;
    ServiceReadyDone: TEvent;
    ServiceReadyData: array[0..ServiceReadyCapacity - 1] of Byte;
    ServiceReadyLength: Integer;
    { A ready event that was refused (its parse status, 0 if none; its
      length; the TLV's tag at the refusal, -1 for none, and length):
      kept by the receive path, said by the boot thread on the wait's
      timeout. }
    ReadyRefusedStatus: Integer;
    ReadyRefusedLength: Integer;
    ReadyRefusedTag: Integer;
    ReadyRefusedTlvLength: Integer;
    ServiceReady: TWmiServiceReady;
    Services: TWmiServices;
    UnifiedReadyDone: TEvent;
    BarrierDone: TEvent;
    HostMemory: array[0..MaximumHostMemoryBuffers - 1] of THostMemoryBuffer;
    HostMemoryCount: Integer;
    MacAddress: TWmiAddressBytes;
    HtCapabilities: LongWord;
    VhtCapabilities: LongWord;
    VhtSupportedMcs: LongWord;
    RfChains: LongWord;
    ChainMask: LongWord;
    SystemCapabilities: LongWord;
    EepromRegulatoryDomain: LongWord;
    MinimumTransmitPower: LongWord;
    MaximumTransmitPower: LongWord;
    FirmwareVersion: array[0..31] of Char;
    Regulatory: TAtherosRegulatory;

    { Firmware files (ath10k_fw_file). }
    FirmwareData: PByte;
    FirmwareSize: QWord;
    Firmware: TAtherosFirmwareFile;
    BoardFile: PByte;
    BoardFileSize: QWord;
    Board: PByte;
    BoardLength: LongWord;
    Identity: TAtherosBoardIdentity;
    BoardApi: Integer;
    FirmwareApi: Integer;
    ExtendedBoardIdSupported: Boolean;

    { HTT (ath10k_htt). }
    HttVersionDone: TEvent;
    HttMajor: Byte;
    HttMinor: Byte;
    RingMemory: TDmaBuffer;
    AllocationIndexMemory: TDmaBuffer;
    HttChunks: array[0..HttPoolChunks - 1] of TDmaBuffer;
    { Ring position -> pool buffer ($FFFF empty), pool buffer -> posted. }
    RingBuffers: array[0..HttRingSize - 1] of Word;
    BufferPosted: array[0..HttPoolBuffers - 1] of Boolean;
    FreeBuffers: array[0..HttPoolBuffers - 1] of Word;
    FreeBufferCount: Integer;
    FillCount: Integer;
    ReadIndex: LongWord;
    InOrder: Boolean;
    RxLock: TSpinLock;
    RxConfused: Boolean;
    RxFrame: PByte;
    { ath10k_unchain_msdu's frame. }
    RxChain: PByte;
    RxUnchained: QWord;
    RxDropped: QWord;
    RxFrames: QWord;
    { What the 802.11 layer's statistics show of the driver (AtherosGetStatistics):
      data frames handed on by their address 1, management frames HTT
      brought (WMI brings the station's), dropped for a bad CRC, for a
      descriptor or frame that did not add up (no channel yet, a bad
      A-MSDU, an undecap refused), TKIP MIC errors, protected frames the
      hardware did not decrypt (handed on, the layer drops them). }
    RxUnicastData: QWord;
    RxGroupData: QWord;
    RxManagement: QWord;
    RxBadCrc: QWord;
    RxMalformed: QWord;
    RxBadMic: QWord;
    RxNotDecrypted: QWord;
    { UptimeMilliseconds of the last receive drop and transmit failure
      logged (at most one every 10 s each). }
    RxDropLogged: QWord;
    TransmitFailureLogged: QWord;

    TransmitMemory: array[0..TransmitSlotCount div 16 - 1] of TDmaBuffer;
    TransmitBusy: array[0..TransmitSlotCount - 1] of Boolean;
    TransmitFree: Integer;
    TransmitLock: TSpinLock;
    TransmitBlocked: Boolean;
    TransmitFrames: QWord;
    TransmitFailed: QWord;
    TransmitAcknowledged: QWord;
    { The HTT status of the last frame not acknowledged (HTT_DATA_TX_STATUS_*). }
    TransmitLastFailure: QWord;
    { Slots WMI holds by reference (wmi->mgmt_pending_tx, at most
      TARGET_TLV_MGMT_NUM_MSDU_DESC). }
    ManagementSlot: array[0..TransmitSlotCount - 1] of Boolean;
    ManagementPending: Integer;
    ControlMemory: TDmaBuffer;
    ControlBusy: array[0..ControlSlotCount - 1] of Boolean;

    { The station (ath10k_vif) and its peers. }
    VdevId: LongWord;
    VdevCreated: Boolean;
    VdevStarted: Boolean;
    VdevUp: Boolean;
    VdevSetupDone: TEvent;
    VdevStartStatus: LongInt;
    Peers: array[0..MaximumPeers - 1] of TAtherosPeer;
    PeerLock: TSpinLock;
    PeerMapped: TEvent;
    PeerDeleteDone: TEvent;
    VdevDeleteDone: TEvent;
    InstallKeyDone: TEvent;
    Bssid: TWmiAddressBytes;
    BssPeer: Boolean;
    AssociationId: LongWord;
    Frequency: LongWord;
    BeaconInterval: LongWord;
    DtimPeriod: LongWord;
    PairwiseKey: Boolean;
    PairwiseCipher: LongWord;
    PairwiseKeyIndex: LongWord;
    { The keys installed (pairwise, then groups 1 to 3 by index), for
      RemoveKeys' DISABLE_KEY. }
    Keys: array[0..MaximumKeySlots - 1] of TWirelessKey;
    KeyInstalled: array[0..MaximumKeySlots - 1] of Boolean;
    { The ERP state ath10k_bss_info_changed last applied. }
    UseCtsProtection: Boolean;
    ShortPreamble: Boolean;
    ShortSlot: Boolean;
    ManagementPacketNumber: QWord;
    UseManagementProtection: Boolean;
    PowerSave: Boolean;
    Authorized: Boolean;
    LastSignal: LongInt;
    BeaconLossCall: TDeferredCall;
    ConnectionLossTimer: TTimer;
    ConnectionLossCall: TDeferredCall;
    ConnectionLossPending: Boolean;
    { ath10k_mac_vif_tx_lock's reasons (bit per pause id). }
    TransmitPaused: LongWord;
    Kickouts: QWord;
    { The worker ("ath10k-work"). }
    WorkerStarted: Boolean;
    WorkEvent: TEvent;
    WorkPending: PtrUInt;
    { The driver's stop: the bring-up thread (the worker after it) ends
      at Stopping and says so with ThreadEnded, as the kernel's. }
    Stopping: Boolean;
    ThreadRunning: Boolean;
    ThreadEnded: TEvent;
    { The station's configuration (ar->conf_mutex). }
    ConfigurationMutex: TMutex;
    Own: TAtherosOwnCapabilities;
    Wmm: TWmiWmmParameters;
    Uapsd: LongWord;
    Band: LongWord;
    ChannelWidth: LongWord;
    CenterFrequency: LongWord;
    { The transmit power ath10k_mac_txpower_setup gives (dBm, 0: none)
      and the joined channel's max_power. }
    TransmitPower: LongInt;
    ChannelPower: LongInt;

    { The scan (ar->scan). }
    ScanState: Integer;
    ScanLock: TSpinLock;
    ScanStarted: TEvent;
    ScanCompleted: TEvent;
    ScanFrequency: LongWord;
    ScanTimer: TTimer;
    ScanTimeoutCall: TDeferredCall;
    ScanTimeoutPending: Boolean;
    ScanParameters: TWmiScanParameters;
    Channels: array[0..MaximumWmiChannels - 1] of TWmiChannel;
    ChannelCount: Integer;
    { The layer's request, scanned band by band; the band still to come
      (0 2.4 GHz, 1 5 GHz, -1 none). }
    ScanRequest: TWirelessScanRequest;
    ScanNextBand: Integer;

    { The 802.11 layer. }
    Wireless: PWirelessDevice;
    Capabilities: TWirelessCapabilities;
    RadioEnabled: Boolean;
    { The rfkill switch's state (WMI_TLV_RFKILL_STATE_CHANGE_EVENTID). }
    HardwareRadioOn: Boolean;
    Running: Boolean;
  end;

procedure SayDevice(Device: PAtherosDevice; Text: PChar);
procedure SayEnd;
procedure Report(Device: PAtherosDevice; Text: PChar);
procedure ReportNumber(Device: PAtherosDevice; Text: PChar; Value: Int64);
{ wait_for_completion_timeout: True when Event came within Milliseconds.
  Passive level. }
function WaitForSignal(var Event: TEvent; Milliseconds: QWord): Boolean;
{ Rate limiting of a log line: True (and Last the time now) when the
  last one was 10 s or more ago. }
function LogDue(var Last: QWord): Boolean;

implementation

uses
  Kernel.Threads,
  Kernel.Clock,
  Debug.Output;

const
  LogIntervalMilliseconds = 10000;

function LogDue(var Last: QWord): Boolean;
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  Result := (Last = 0) or (Now - Last >= LogIntervalMilliseconds);
  if Result then
    Last := Now;
end;

function WaitForSignal(var Event: TEvent; Milliseconds: QWord): Boolean;
begin
  Result := WaitForEventWithOptions(Event, Milliseconds, False) = WaitSignaled;
end;

procedure SayDevice(Device: PAtherosDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('ath10k');
  DebugWriteHex(Device^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Pci^.FunctionNumber);
  DebugWrite(' 168c:');
  DebugWriteHex(Device^.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure Report(Device: PAtherosDevice; Text: PChar);
begin
  SayDevice(Device, Text);
  SayEnd;
end;

procedure ReportNumber(Device: PAtherosDevice; Text: PChar; Value: Int64);
begin
  SayDevice(Device, Text);
  DebugWriteSignedDecimal(Value);
  SayEnd;
end;

end.
