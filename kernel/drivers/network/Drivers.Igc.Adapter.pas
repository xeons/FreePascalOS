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
  Intel I225 and I226 Ethernet (Linux 7.3.7's igc_main.c and
  igc_ethtool.c): what struct igc_adapter holds of the hardware's state
  and the routines that program it: igc_reset, the hardware control
  handshake, the queue configuration and interrupt scheme (queue pairs,
  q-vectors, igc_cache_ring_register), the receive and transmit ring
  registers, RSS (igc_setup_mrqc, igc_write_rss_key,
  igc_write_rss_indir_tbl), RCTL and TCTL, the address filters and
  receive mode, igc_configure, MSI-X (igc_configure_msix, the IVARs,
  igc_irq_enable and igc_irq_disable), the interrupt moderation
  (igc_update_itr, igc_set_itr, igc_update_ring_itr, igc_write_itr), the
  link check (igc_has_link), the statistics (igc_update_stats), the
  interrupt causes, the hardware half of igc_down, of __igc_shutdown and
  __igc_resume, and the LEDs (igc_leds.c).

  Pure, like Drivers.Igc.Hardware: the kernel's side (interrupts,
  memory, timers, the network layer) is Drivers.Igc's.
}
unit Drivers.Igc.Adapter;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Igc.Registers,
  Drivers.Igc.Hardware,
  Drivers.Igc.Mac,
  Drivers.Igc.Rings;

type
  { struct igc_ring_container. }
  TIgcRingContainer = record
    Ring: PIgcRing;
    TotalBytes: LongWord;
    TotalPackets: LongWord;
    Count: Byte;
    Itr: Byte;
  end;

  PIgcQueueVector = ^TIgcQueueVector;
  { struct igc_q_vector (the hardware's part). }
  TIgcQueueVector = record
    Index: LongWord;
    Rx: TIgcRingContainer;
    Tx: TIgcRingContainer;
    EimsValue: LongWord;
    { The EITR register this vector's interrupts are moderated by. }
    ItrRegister: LongWord;
    ItrValue: LongWord;
    SetItr: Boolean;
  end;

  { The adapter's counters (struct igc_hw_stats, the ones
    igc_update_stats reads). }
  TIgcHardwareStatistics = record
    CrcErrors, Gprc, Gorc, Bprc, Mprc, Roc, Prc64, Prc127, Prc255, Prc511, Prc1023, Prc1522: QWord;
    Tlpic, Rlpic, Hgptc, Mpc, Scc, Ecol, Mcc, Latecol, Dc, Rlec, Xonrxc, Xontxc, Xoffrxc, Xofftxc: QWord;
    Fcruc, Gptc, Gotc, Rnbc, Ruc, Rfc, Rjc, Tor, Tot, Tpr, Ptc64, Ptc127, Ptc255, Ptc511, Ptc1023: QWord;
    Ptc1522, Mptc, Bptc, Tpt, Colc, Algnerrc, Tsctc, Iac, Rxerrc, Cexterr, Tncrs, Txdrop, Doosync: QWord;
    Mgptc, Mgprc, Mgpdc: QWord;
  end;

  { rtnl_link_stats64 as igc_update_stats fills it. }
  TIgcNetworkStatistics = record
    RxPackets, RxBytes, TxPackets, TxBytes: QWord;
    RxFifoErrors, Multicast, Collisions, RxErrors, RxLengthErrors, RxCrcErrors, RxFrameErrors: QWord;
    RxMissedErrors, TxErrors, TxAbortedErrors, TxWindowErrors, TxCarrierErrors, TxDropped: QWord;
  end;

  { What an interrupt said (igc_msix_other, igc_intr_msi, igc_intr). }
  TIgcInterruptCauses = record
    Reset: Boolean;
    LinkChange: Boolean;
    Timestamp: Boolean;
    OutOfSync: Boolean;
  end;

  PIgcAdapter = ^TIgcAdapter;
  TIgcAdapter = record
    Hardware: TIgcHardware;
    Flags: LongWord;
    RssQueues: LongWord;
    NumRxQueues: LongWord;
    NumTxQueues: LongWord;
    NumQueueVectors: LongWord;
    { adapter->msix_entries: MSI-X is on. }
    UsesMsix: Boolean;
    RxRings: array[0..IgcMaxRxQueues - 1] of TIgcRing;
    TxRings: array[0..IgcMaxTxQueues - 1] of TIgcRing;
    QueueVectors: array[0..MaxQVectors - 1] of TIgcQueueVector;
    EimsEnableMask: LongWord;
    EimsOther: LongWord;
    RssKey: array[0..IgcRssKeySize - 1] of Byte;
    RssIndirectionTable: array[0..IgcRetaSize - 1] of Byte;
    RssIndirectionTableInit: LongWord;
    RxItrSetting: LongWord;
    TxItrSetting: LongWord;
    TxWorkLimit: LongWord;
    TxRingCount: Word;
    RxRingCount: Word;
    MaxFrameSize: LongWord;
    MinFrameSize: LongWord;
    LinkSpeed: Word;
    LinkDuplex: Word;
    { __IGC_DOWN; netif_running; netif_carrier_ok. }
    IsDown: Boolean;
    Running: Boolean;
    CarrierOk: Boolean;
    LinkCheckTimeout: QWord;
    TxTimeoutFactor: LongWord;
    TxTimeoutCount: QWord;
    Wol: LongWord;
    EnableManagementPassThrough: Boolean;
    FlowControlAutoneg: Boolean;
    { The receive mode (netdev->flags and its multicast list). }
    Promiscuous: Boolean;
    AllMulticast: Boolean;
    MulticastAddresses: PByte;
    MulticastCount: LongWord;
    Statistics: TIgcHardwareStatistics;
    NetworkStatistics: TIgcNetworkStatistics;
  end;

{ igc_sw_init's values (the RSS key is the caller's: netdev_rss_key_fill
  is random). }
procedure IgcInitializeSoftware(var Adapter: TIgcAdapter; OnlineProcessors: LongWord);
{ igc_init_queue_configuration. }
procedure IgcInitializeQueueConfiguration(var Adapter: TIgcAdapter; OnlineProcessors: LongWord);
{ igc_set_interrupt_capability's counts: with MSI-X, the vectors it
  needs (the q-vectors and the one for other causes); without, one
  queue pair on MSI or the line. }
function IgcInterruptVectorsNeeded(var Adapter: TIgcAdapter): LongWord;
procedure IgcSetSingleVectorScheme(var Adapter: TIgcAdapter; UsesMsi: Boolean);
{ igc_alloc_q_vectors (the rings' places in the vectors) and
  igc_cache_ring_register. }
procedure IgcAssignQueueVectors(var Adapter: TIgcAdapter);

{ igc_reset. }
procedure IgcReset(var Adapter: TIgcAdapter);
{ igc_power_up_link. }
procedure IgcPowerUpLink(var Adapter: TIgcAdapter);
{ igc_get_hw_control, igc_release_hw_control. }
procedure IgcGetHardwareControl(var Adapter: TIgcAdapter);
procedure IgcReleaseHardwareControl(var Adapter: TIgcAdapter);
{ igc_configure (with igc_alloc_rx_buffers on every receive ring). }
procedure IgcConfigure(var Adapter: TIgcAdapter);
{ igc_set_rx_mode. }
procedure IgcSetReceiveMode(var Adapter: TIgcAdapter);
{ igc_setup_rctl (also used by __igc_shutdown). }
procedure IgcSetupReceiveControl(var Adapter: TIgcAdapter);
{ igc_set_default_mac_filter. }
procedure IgcSetDefaultMacFilter(var Adapter: TIgcAdapter);
{ igc_configure_rx_ring, igc_configure_tx_ring. }
procedure IgcConfigureReceiveRing(var Adapter: TIgcAdapter; var Ring: TIgcRing);
procedure IgcConfigureTransmitRing(var Adapter: TIgcAdapter; var Ring: TIgcRing);
{ igc_disable_all_tx_rings_hw; igc_disable_rx_ring_hw. }
procedure IgcDisableAllTransmitRings(var Adapter: TIgcAdapter);
procedure IgcDisableReceiveRingHardware(var Adapter: TIgcAdapter; var Ring: TIgcRing);
{ igc_assign_vector, igc_configure_msix. }
procedure IgcAssignVector(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector; MsixVector: LongWord);
procedure IgcConfigureMsix(var Adapter: TIgcAdapter);
{ igc_request_msix's EITR registers: vector i+1 for q-vector i. }
procedure IgcSetVectorItrRegisters(var Adapter: TIgcAdapter);
{ igc_irq_enable, igc_irq_disable (the waits for running handlers are
  the caller's). }
procedure IgcInterruptsEnable(var Adapter: TIgcAdapter);
procedure IgcInterruptsDisable(var Adapter: TIgcAdapter);
{ igc_write_itr. }
procedure IgcWriteItr(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector);
{ igc_ring_irq_enable (after a poll that finished). }
procedure IgcRingInterruptEnable(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector);
{ The poll's counts into the vector (igc_update_rx_stats and
  igc_update_tx_stats' q_vector part). }
procedure IgcAddVectorTraffic(var Vector: TIgcQueueVector; RxPackets, RxBytes, TxPackets, TxBytes: LongWord);

{ The interrupt causes: igc_msix_other (ICR read, then EIMS for the
  other vector written back), igc_intr_msi, igc_intr (False: not this
  card's). They set get_link_status for a link change. }
function IgcOtherInterrupt(var Adapter: TIgcAdapter): TIgcInterruptCauses;
function IgcMessageInterrupt(var Adapter: TIgcAdapter): TIgcInterruptCauses;
function IgcLineInterrupt(var Adapter: TIgcAdapter; out Causes: TIgcInterruptCauses): Boolean;

{ igc_has_link. Now: milliseconds. }
function IgcHasLink(var Adapter: TIgcAdapter; Now: QWord): Boolean;
{ igc_update_stats (nothing while the link is down). }
procedure IgcUpdateStatistics(var Adapter: TIgcAdapter);

{ igc_down's register writes before the interrupts go: RCTL.EN off,
  TCTL.EN off, a flush and a 10 ms wait. }
procedure IgcStopReceiveAndTransmit(var Adapter: TIgcAdapter);
{ __igc_shutdown after the close (WakeFilters: adapter->wol, or
  IGC_WUFC_LNKC at runtime): the wake filters set (or cleared), the PHY
  powered down when nothing wakes, else the link kept. Answers whether
  the device is to wake. }
function IgcShutdownHardware(var Adapter: TIgcAdapter; WakeFilters: LongWord): Boolean;
{ __igc_resume's part after the PCI function is back: igc_reset,
  igc_get_hw_control, WUS read and cleared. Answers WUS. }
function IgcResumeHardware(var Adapter: TIgcAdapter): LongWord;

{ igc_led_set, igc_led_get (igc_leds.c). }
procedure IgcLedSet(var Adapter: TIgcAdapter; Led: LongWord; Mode: LongWord; Blink: Boolean);
function IgcLedGet(var Adapter: TIgcAdapter; Led: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

{ --- The queues and vectors ---------------------------------------------------- }

procedure IgcSetFlagQueuePairs(var Adapter: TIgcAdapter; MaximumRssQueues: LongWord);
begin
  { Determine if we need to pair queues. If rss_queues > half of
    max_rss_queues, pair the queues in order to conserve interrupts due
    to limited supply. }
  if Adapter.RssQueues > (MaximumRssQueues div 2) then
    Adapter.Flags := Adapter.Flags or IgcFlagQueuePairs
  else
    Adapter.Flags := Adapter.Flags and not IgcFlagQueuePairs;
end;

procedure IgcInitializeQueueConfiguration(var Adapter: TIgcAdapter; OnlineProcessors: LongWord);
var
  MaximumRssQueues: LongWord;
begin
  MaximumRssQueues := IgcMaxRxQueues;
  Adapter.RssQueues := MaximumRssQueues;
  if OnlineProcessors < Adapter.RssQueues then
    Adapter.RssQueues := OnlineProcessors;
  IgcSetFlagQueuePairs(Adapter, MaximumRssQueues);
end;

procedure IgcInitializeSoftware(var Adapter: TIgcAdapter; OnlineProcessors: LongWord);
begin
  Adapter.TxRingCount := IgcDefaultTxd;
  Adapter.RxRingCount := IgcDefaultRxd;
  { set default ITR values }
  Adapter.RxItrSetting := IgcDefaultItr;
  Adapter.TxItrSetting := IgcDefaultItr;
  { set default work limits }
  Adapter.TxWorkLimit := IgcDefaultTxWork;
  { adjust max frame to be at least the size of a standard frame }
  Adapter.MaxFrameSize := 1500 + EthHlen + EthFcsLen + VlanHlen;
  Adapter.MinFrameSize := EthZlen + EthFcsLen;
  Adapter.Flags := Adapter.Flags or IgcFlagHasMsix;
  IgcInitializeQueueConfiguration(Adapter, OnlineProcessors);
end;

function IgcInterruptVectorsNeeded(var Adapter: TIgcAdapter): LongWord;
var
  Vectors: LongWord;
begin
  Adapter.Flags := Adapter.Flags or IgcFlagHasMsix;
  { Number of supported queues. }
  Adapter.NumRxQueues := Adapter.RssQueues;
  Adapter.NumTxQueues := Adapter.RssQueues;
  { start with one vector for every Rx queue }
  Vectors := Adapter.NumRxQueues;
  { if Tx handler is separate add 1 for every Tx queue }
  if (Adapter.Flags and IgcFlagQueuePairs) = 0 then
    Inc(Vectors, Adapter.NumTxQueues);
  { store the number of vectors reserved for queues }
  Adapter.NumQueueVectors := Vectors;
  { add 1 vector for link status interrupts }
  Result := Vectors + 1;
end;

procedure IgcSetSingleVectorScheme(var Adapter: TIgcAdapter; UsesMsi: Boolean);
begin
  Adapter.Flags := Adapter.Flags and not IgcFlagHasMsix;
  Adapter.UsesMsix := False;
  Adapter.RssQueues := 1;
  Adapter.Flags := Adapter.Flags or IgcFlagQueuePairs;
  Adapter.NumRxQueues := 1;
  Adapter.NumTxQueues := 1;
  Adapter.NumQueueVectors := 1;
  if UsesMsi then
    Adapter.Flags := Adapter.Flags or IgcFlagHasMsi
  else
    Adapter.Flags := Adapter.Flags and not IgcFlagHasMsi;
end;

{ igc_alloc_q_vector. }
procedure AllocateQueueVector(var Adapter: TIgcAdapter; VectorIndex, TxCount, TxIndex, RxCount, RxIndex: LongWord);
var
  Vector: PIgcQueueVector;
begin
  Vector := @Adapter.QueueVectors[VectorIndex];
  ZeroMemory(Vector, SizeOf(Vector^));
  Vector^.Index := VectorIndex;
  { initialize ITR configuration }
  Vector^.ItrRegister := IgcEitr(0);
  Vector^.ItrValue := IgcStartItr;
  if RxCount <> 0 then
  begin
    { rx or rx/tx vector }
    if (Adapter.RxItrSetting = 0) or (Adapter.RxItrSetting > 3) then
      Vector^.ItrValue := Adapter.RxItrSetting;
  end
  else if (Adapter.TxItrSetting = 0) or (Adapter.TxItrSetting > 3) then
    { tx only vector }
    Vector^.ItrValue := Adapter.TxItrSetting;
  if TxCount <> 0 then
  begin
    Vector^.Tx.Ring := @Adapter.TxRings[TxIndex];
    Inc(Vector^.Tx.Count);
    Adapter.TxRings[TxIndex].Count := Adapter.TxRingCount;
    Adapter.TxRings[TxIndex].QueueIndex := TxIndex;
  end;
  if RxCount <> 0 then
  begin
    Vector^.Rx.Ring := @Adapter.RxRings[RxIndex];
    Inc(Vector^.Rx.Count);
    Adapter.RxRings[RxIndex].Count := Adapter.RxRingCount;
    Adapter.RxRings[RxIndex].QueueIndex := RxIndex;
  end;
end;

procedure IgcAssignQueueVectors(var Adapter: TIgcAdapter);
var
  RxRemaining: LongWord;
  TxRemaining: LongWord;
  RxIndex: LongWord;
  TxIndex: LongWord;
  VectorIndex: LongWord;
  QueueVectors: LongWord;
  RxPerVector: LongWord;
  TxPerVector: LongWord;
  Index: Integer;
begin
  RxRemaining := Adapter.NumRxQueues;
  TxRemaining := Adapter.NumTxQueues;
  RxIndex := 0;
  TxIndex := 0;
  VectorIndex := 0;
  QueueVectors := Adapter.NumQueueVectors;
  if QueueVectors >= RxRemaining + TxRemaining then
    while RxRemaining <> 0 do
    begin
      AllocateQueueVector(Adapter, VectorIndex, 0, 0, 1, RxIndex);
      { update counts and index }
      Dec(RxRemaining);
      Inc(RxIndex);
      Inc(VectorIndex);
    end;
  while VectorIndex < QueueVectors do
  begin
    RxPerVector := (RxRemaining + (QueueVectors - VectorIndex) - 1) div (QueueVectors - VectorIndex);
    TxPerVector := (TxRemaining + (QueueVectors - VectorIndex) - 1) div (QueueVectors - VectorIndex);
    AllocateQueueVector(Adapter, VectorIndex, TxPerVector, TxIndex, RxPerVector, RxIndex);
    { update counts and index }
    Dec(RxRemaining, RxPerVector);
    Dec(TxRemaining, TxPerVector);
    Inc(RxIndex);
    Inc(TxIndex);
    Inc(VectorIndex);
  end;
  { igc_cache_ring_register. }
  for Index := 0 to Integer(Adapter.NumRxQueues) - 1 do
    Adapter.RxRings[Index].RegisterIndex := Index;
  for Index := 0 to Integer(Adapter.NumTxQueues) - 1 do
    Adapter.TxRings[Index].RegisterIndex := Index;
end;

{ --- Reset and hardware control ------------------------------------------------- }

procedure IgcReset(var Adapter: TIgcAdapter);
var
  Pba: LongWord;
  HighWaterMark: LongWord;
begin
  { Repartition PBA for greater than 9k MTU if required. }
  Pba := IgcPba34k;
  { flow control settings: the high water mark should leave enough room
    for at least two times the maximum frame (the jumbo frame size). }
  HighWaterMark := (Pba shl 10) - (Adapter.MaxFrameSize + MaxJumboFrameSize);
  Adapter.Hardware.FlowControl.HighWater := HighWaterMark and $FFFFFFF0;
  Adapter.Hardware.FlowControl.LowWater := Adapter.Hardware.FlowControl.HighWater - 16;
  Adapter.Hardware.FlowControl.PauseTime := $FFFF;
  Adapter.Hardware.FlowControl.SendXon := True;
  Adapter.Hardware.FlowControl.CurrentMode := Adapter.Hardware.FlowControl.RequestedMode;
  IgcResetHardwareBase(Adapter.Hardware);
  IgcInitializeHardwareBase(Adapter.Hardware);
  { Re-establish EEE setting. }
  IgcSetEeeI225(Adapter.Hardware, True, True, True);
  if not Adapter.Running then
    IgcPowerDownPhyCopperBase(Adapter.Hardware);
  { Enable HW to recognize an 802.1Q VLAN Ethernet packet. }
  IgcWrite(Adapter.Hardware, IgcVet, EthP8021q);
  { Re-enable PTP, where applicable; TSN off (igc_ptp_reset,
    igc_tsn_reset: neither is driven here). }
  { igc_get_phy_info: no get_phy_info routine on this board. }
end;

procedure IgcPowerUpLink(var Adapter: TIgcAdapter);
begin
  IgcPhyHardwareReset(Adapter.Hardware);
  IgcPowerUpPhyCopper(Adapter.Hardware);
  IgcSetupLink(Adapter.Hardware);
end;

procedure IgcReleaseHardwareControl(var Adapter: TIgcAdapter);
var
  ControlExtended: LongWord;
begin
  if Adapter.Hardware.Removed then
    Exit;
  { Let firmware take over control of h/w. }
  ControlExtended := IgcRead(Adapter.Hardware, IgcCtrlExt);
  IgcWrite(Adapter.Hardware, IgcCtrlExt, ControlExtended and not IgcCtrlExtDrvLoad);
end;

procedure IgcGetHardwareControl(var Adapter: TIgcAdapter);
var
  ControlExtended: LongWord;
begin
  { Let firmware know the driver has taken over. }
  ControlExtended := IgcRead(Adapter.Hardware, IgcCtrlExt);
  IgcWrite(Adapter.Hardware, IgcCtrlExt, ControlExtended or IgcCtrlExtDrvLoad);
end;

{ --- The rings' registers --------------------------------------------------------- }

procedure IgcDisableTransmitRingHardware(var Adapter: TIgcAdapter; var Ring: TIgcRing);
var
  Txdctl: LongWord;
begin
  Txdctl := IgcRead(Adapter.Hardware, IgcTxdctl(Ring.RegisterIndex));
  Txdctl := Txdctl and not IgcTxdctlQueueEnable;
  Txdctl := Txdctl or IgcTxdctlSwflush;
  IgcWrite(Adapter.Hardware, IgcTxdctl(Ring.RegisterIndex), Txdctl);
end;

procedure IgcDisableAllTransmitRings(var Adapter: TIgcAdapter);
var
  Index: Integer;
begin
  for Index := 0 to Integer(Adapter.NumTxQueues) - 1 do
    IgcDisableTransmitRingHardware(Adapter, Adapter.TxRings[Index]);
end;

procedure IgcDisableReceiveRingHardware(var Adapter: TIgcAdapter; var Ring: TIgcRing);
var
  Rxdctl: LongWord;
begin
  Rxdctl := IgcRead(Adapter.Hardware, IgcRxdctl(Ring.RegisterIndex));
  Rxdctl := Rxdctl and not IgcRxdctlQueueEnable;
  Rxdctl := Rxdctl or IgcRxdctlSwflush;
  IgcWrite(Adapter.Hardware, IgcRxdctl(Ring.RegisterIndex), Rxdctl);
end;

procedure IgcConfigureReceiveRing(var Adapter: TIgcAdapter; var Ring: TIgcRing);
var
  RegisterIndex: LongWord;
  Srrctl: LongWord;
  Rxdctl: LongWord;
  Index: Integer;
begin
  RegisterIndex := Ring.RegisterIndex;
  Rxdctl := 0;
  { disable the queue }
  IgcWrite(Adapter.Hardware, IgcRxdctl(RegisterIndex), 0);
  { Set DMA base address registers. }
  IgcWrite(Adapter.Hardware, IgcRdbal(RegisterIndex), LongWord(Ring.DescriptorsDeviceAddress and $FFFFFFFF));
  IgcWrite(Adapter.Hardware, IgcRdbah(RegisterIndex), LongWord(Ring.DescriptorsDeviceAddress shr 32));
  IgcWrite(Adapter.Hardware, IgcRdlen(RegisterIndex), LongWord(Ring.Count) * IgcDescriptorBytes);
  { initialize head and tail }
  IgcWrite(Adapter.Hardware, IgcRdh(RegisterIndex), 0);
  IgcWrite(Adapter.Hardware, IgcRdt(RegisterIndex), 0);
  { reset next-to-use/next-to-clean to place SW in sync with hardware }
  Ring.NextToClean := 0;
  Ring.NextToUse := 0;
  Srrctl := IgcRead(Adapter.Hardware, IgcSrrctl(RegisterIndex));
  Srrctl := Srrctl and not (IgcSrrctlBsizepktMask or IgcSrrctlBsizehdrMask or IgcSrrctlDesctypeMask);
  Srrctl := Srrctl or IgcSrrctlBsizehdr(IgcRxHdrLen);
  Srrctl := Srrctl or IgcSrrctlBsizepkt(IgcRxbuffer2048);
  Srrctl := Srrctl or IgcSrrctlDesctypeAdvOnebuf;
  IgcWrite(Adapter.Hardware, IgcSrrctl(RegisterIndex), Srrctl);
  Rxdctl := Rxdctl or IgcRxdctlPthresh;
  Rxdctl := Rxdctl or (IgcRxdctlHthresh shl 8);
  Rxdctl := Rxdctl or (IgcRxdctlWthresh shl 16);
  { initialize rx_buffer_info (the slots keep their buffers) }
  for Index := 0 to Integer(Ring.Count) - 1 do
    Ring.Slots[Index].InFlight := False;
  Ring.DroppingPieces := False;
  { initialize Rx descriptor 0 }
  PWord(IgcDescriptor(Ring, 0) + IgcReceiveLengthOffset)^ := 0;
  { enable receive descriptor fetching }
  Rxdctl := Rxdctl or IgcRxdctlQueueEnable;
  IgcWrite(Adapter.Hardware, IgcRxdctl(RegisterIndex), Rxdctl);
end;

procedure IgcConfigureTransmitRing(var Adapter: TIgcAdapter; var Ring: TIgcRing);
var
  RegisterIndex: LongWord;
  Txdctl: LongWord;
begin
  RegisterIndex := Ring.RegisterIndex;
  { disable the queue }
  IgcWrite(Adapter.Hardware, IgcTxdctl(RegisterIndex), 0);
  IgcFlush(Adapter.Hardware);
  IgcWrite(Adapter.Hardware, IgcTdlen(RegisterIndex), LongWord(Ring.Count) * IgcDescriptorBytes);
  IgcWrite(Adapter.Hardware, IgcTdbal(RegisterIndex), LongWord(Ring.DescriptorsDeviceAddress and $FFFFFFFF));
  IgcWrite(Adapter.Hardware, IgcTdbah(RegisterIndex), LongWord(Ring.DescriptorsDeviceAddress shr 32));
  IgcWrite(Adapter.Hardware, IgcTdh(RegisterIndex), 0);
  IgcWrite(Adapter.Hardware, IgcTdt(RegisterIndex), 0);
  Txdctl := IgcTxdctlPthresh(8) or IgcTxdctlHthresh(1) or IgcTxdctlWthresh(16) or IgcTxdctlQueueEnable;
  IgcWrite(Adapter.Hardware, IgcTxdctl(RegisterIndex), Txdctl);
end;

{ igc_write_rss_key (igc_ethtool.c). }
procedure WriteRssKey(var Adapter: TIgcAdapter);
var
  Index: Integer;
  Value: LongWord;
begin
  for Index := 0 to IgcRssKeySize div 4 - 1 do
  begin
    Value := LongWord(Adapter.RssKey[Index * 4]) or (LongWord(Adapter.RssKey[Index * 4 + 1]) shl 8) or
      (LongWord(Adapter.RssKey[Index * 4 + 2]) shl 16) or (LongWord(Adapter.RssKey[Index * 4 + 3]) shl 24);
    IgcWrite(Adapter.Hardware, IgcRssrk(Index), Value);
  end;
end;

{ igc_write_rss_indir_tbl (igc_ethtool.c). }
procedure WriteRssIndirectionTable(var Adapter: TIgcAdapter);
var
  RegisterOffset: LongWord;
  Index: Integer;
  Entry: Integer;
  Value: LongWord;
begin
  RegisterOffset := IgcReta(0);
  Index := 0;
  while Index < IgcRetaSize do
  begin
    Value := 0;
    for Entry := 3 downto 0 do
    begin
      Value := Value shl 8;
      Value := Value or Adapter.RssIndirectionTable[Index + Entry];
    end;
    IgcWrite(Adapter.Hardware, RegisterOffset, Value);
    Inc(RegisterOffset, 4);
    Inc(Index, 4);
  end;
end;

{ igc_setup_mrqc. }
procedure SetupMrqc(var Adapter: TIgcAdapter);
var
  Index: LongWord;
  NumRxQueues: LongWord;
  Mrqc: LongWord;
  Rxcsum: LongWord;
begin
  WriteRssKey(Adapter);
  NumRxQueues := Adapter.RssQueues;
  if Adapter.RssIndirectionTableInit <> NumRxQueues then
  begin
    for Index := 0 to IgcRetaSize - 1 do
      Adapter.RssIndirectionTable[Index] := Byte((Index * NumRxQueues) div IgcRetaSize);
    Adapter.RssIndirectionTableInit := NumRxQueues;
  end;
  WriteRssIndirectionTable(Adapter);
  { Disable raw packet checksumming so that RSS hash is placed in
    descriptor on writeback. No need to enable TCP/UDP/IP checksum
    offloads as they are enabled by default. }
  Rxcsum := IgcRead(Adapter.Hardware, IgcRxcsum);
  Rxcsum := Rxcsum or IgcRxcsumPcsd;
  { Enable Receive Checksum Offload for SCTP. }
  Rxcsum := Rxcsum or IgcRxcsumCrcofl;
  { Don't need to set TUOFL or IPOFL, they default to 1. }
  IgcWrite(Adapter.Hardware, IgcRxcsum, Rxcsum);
  { Generate RSS hash based on packet types, TCP/UDP port numbers and/or
    IPv4/v6 src and dst addresses since UDP cannot be hashed reliably
    due to IP fragmentation. }
  Mrqc := IgcMrqcRssFieldIpv4 or IgcMrqcRssFieldIpv4Tcp or IgcMrqcRssFieldIpv6 or IgcMrqcRssFieldIpv6Tcp or
    IgcMrqcRssFieldIpv6TcpEx;
  if (Adapter.Flags and IgcFlagRssFieldIpv4Udp) <> 0 then
    Mrqc := Mrqc or IgcMrqcRssFieldIpv4Udp;
  if (Adapter.Flags and IgcFlagRssFieldIpv6Udp) <> 0 then
    Mrqc := Mrqc or IgcMrqcRssFieldIpv6Udp;
  Mrqc := Mrqc or IgcMrqcEnableRssMq;
  IgcWrite(Adapter.Hardware, IgcMrqc, Mrqc);
end;

procedure IgcSetupReceiveControl(var Adapter: TIgcAdapter);
var
  Rctl: LongWord;
begin
  Rctl := IgcRead(Adapter.Hardware, IgcRctl);
  Rctl := Rctl and not (3 shl IgcRctlMoShift);
  Rctl := Rctl and not (IgcRctlLbmTcvr or IgcRctlLbmMac);
  Rctl := Rctl or IgcRctlEn or IgcRctlBam or IgcRctlRdmtsHalf or
    (Adapter.Hardware.Mac.McFilterType shl IgcRctlMoShift);
  { enable stripping of CRC. Newer features require that the HW strips
    the CRC. }
  Rctl := Rctl or IgcRctlSecrc;
  { disable store bad packets and clear size bits. }
  Rctl := Rctl and not (IgcRctlSbp or IgcRctlSz256);
  { enable LPE to allow for reception of jumbo frames }
  Rctl := Rctl or IgcRctlLpe;
  { disable queue 0 to prevent tail write w/o re-config }
  IgcWrite(Adapter.Hardware, IgcRxdctl(0), 0);
  { This is useful for sniffing bad packets (NETIF_F_RXALL, off). }
  IgcWrite(Adapter.Hardware, IgcRctl, Rctl);
end;

{ igc_setup_tctl. }
procedure SetupTransmitControl(var Adapter: TIgcAdapter);
var
  Tctl: LongWord;
begin
  { disable queue 0 which icould be enabled by default }
  IgcWrite(Adapter.Hardware, IgcTxdctl(0), 0);
  { Program the Transmit Control Register }
  Tctl := IgcRead(Adapter.Hardware, IgcTctl);
  Tctl := Tctl and not IgcTctlCt;
  Tctl := Tctl or IgcTctlPsp or IgcTctlRtlc or (IgcCollisionThreshold shl IgcCtShift);
  { Enable transmits }
  Tctl := Tctl or IgcTctlEn;
  IgcWrite(Adapter.Hardware, IgcTctl, Tctl);
end;

{ igc_set_mac_filter_hw for a destination address with no queue. }
procedure SetMacFilterHardware(var Adapter: TIgcAdapter; Index: LongWord; const Address: array of Byte);
var
  Ral: LongWord;
  Rah: LongWord;
begin
  if Index >= Adapter.Hardware.Mac.RarEntryCount then
    Exit;
  Ral := LongWord(Address[0]) or (LongWord(Address[1]) shl 8) or (LongWord(Address[2]) shl 16) or
    (LongWord(Address[3]) shl 24);
  Rah := LongWord(Address[4]) or (LongWord(Address[5]) shl 8);
  Rah := Rah or IgcRahAv;
  IgcWrite(Adapter.Hardware, IgcRal(Index), Ral);
  IgcWrite(Adapter.Hardware, IgcRah(Index), Rah);
end;

procedure IgcSetDefaultMacFilter(var Adapter: TIgcAdapter);
begin
  SetMacFilterHardware(Adapter, 0, Adapter.Hardware.Mac.Address);
end;

procedure IgcSetReceiveMode(var Adapter: TIgcAdapter);
var
  Rctl: LongWord;
  Rlpml: LongWord;
begin
  Rctl := 0;
  Rlpml := MaxJumboFrameSize;
  { Check for Promiscuous and All Multicast modes. }
  if Adapter.Promiscuous then
    Rctl := Rctl or IgcRctlUpe or IgcRctlMpe
  else if Adapter.AllMulticast then
    Rctl := Rctl or IgcRctlMpe
  else
    { Write addresses to the MTA (igc_write_mc_addr_list). }
    IgcUpdateMulticastAddressList(Adapter.Hardware, Adapter.MulticastAddresses, Adapter.MulticastCount);
  { The unicast list is empty here (the network class keeps none):
    __dev_uc_sync adds no filter. }
  Rctl := Rctl or (IgcRead(Adapter.Hardware, IgcRctl) and not (IgcRctlUpe or IgcRctlMpe));
  IgcWrite(Adapter.Hardware, IgcRctl, Rctl);
  if Adapter.MaxFrameSize <= IgcMaxFrameBuildSkb then
    Rlpml := IgcMaxFrameBuildSkb;
  IgcWrite(Adapter.Hardware, IgcRlpml, Rlpml);
end;

procedure IgcConfigure(var Adapter: TIgcAdapter);
var
  Index: Integer;
begin
  IgcGetHardwareControl(Adapter);
  IgcSetReceiveMode(Adapter);
  { igc_restore_vlan: no VLANs are filtered (the class has none). }
  SetupTransmitControl(Adapter);
  SetupMrqc(Adapter);
  IgcSetupReceiveControl(Adapter);
  IgcSetDefaultMacFilter(Adapter);
  { igc_restore_nfc_rules: no rules. }
  for Index := 0 to Integer(Adapter.NumTxQueues) - 1 do
    IgcConfigureTransmitRing(Adapter, Adapter.TxRings[Index]);
  for Index := 0 to Integer(Adapter.NumRxQueues) - 1 do
    IgcConfigureReceiveRing(Adapter, Adapter.RxRings[Index]);
  IgcReceiveFifoFlushBase(Adapter.Hardware);
  { call igc_desc_unused which always leaves at least 1 descriptor
    free, so we can never let the hardware head catch the tail. }
  for Index := 0 to Integer(Adapter.NumRxQueues) - 1 do
    IgcAllocateReceiveBuffers(Adapter.RxRings[Index], IgcDescriptorsUnused(Adapter.RxRings[Index]));
end;

{ --- MSI-X and the interrupt masks ------------------------------------------------ }

{ igc_write_ivar. }
procedure WriteIvar(var Adapter: TIgcAdapter; MsixVector, Index, Offset: LongWord);
var
  Ivar: LongWord;
begin
  Ivar := IgcReadArray(Adapter.Hardware, IgcIvar0, Index);
  { clear any bits that are currently set }
  Ivar := Ivar and not (LongWord($FF) shl Offset);
  { write vector and valid bit }
  Ivar := Ivar or ((MsixVector or IgcIvarValid) shl Offset);
  IgcWriteArray(Adapter.Hardware, IgcIvar0, Index, Ivar);
end;

procedure IgcAssignVector(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector; MsixVector: LongWord);
var
  RxQueue: LongInt;
  TxQueue: LongInt;
begin
  RxQueue := IgcN0Queue;
  TxQueue := IgcN0Queue;
  if Vector.Rx.Ring <> nil then
    RxQueue := Vector.Rx.Ring^.RegisterIndex;
  if Vector.Tx.Ring <> nil then
    TxQueue := Vector.Tx.Ring^.RegisterIndex;
  if RxQueue > IgcN0Queue then
    WriteIvar(Adapter, MsixVector, LongWord(RxQueue) shr 1, (LongWord(RxQueue) and 1) shl 4);
  if TxQueue > IgcN0Queue then
    WriteIvar(Adapter, MsixVector, LongWord(TxQueue) shr 1, ((LongWord(TxQueue) and 1) shl 4) + 8);
  Vector.EimsValue := LongWord(1) shl MsixVector;
  Adapter.EimsEnableMask := Adapter.EimsEnableMask or Vector.EimsValue;
  { add q_vector eims value to global eims_enable_mask }
  Vector.SetItr := True;
end;

procedure IgcConfigureMsix(var Adapter: TIgcAdapter);
var
  Index: Integer;
  Vector: LongWord;
  Value: LongWord;
begin
  Vector := 0;
  Adapter.EimsEnableMask := 0;
  { set vector for other causes, i.e. link changes }
  { Turn on MSI-X capability first, or our settings won't stick. And it
    will take days to debug. }
  IgcWrite(Adapter.Hardware, IgcGpie, IgcGpieMsixMode or IgcGpiePba or IgcGpieEiame or IgcGpieNsicr);
  { enable msix_other interrupt }
  Adapter.EimsOther := LongWord(1) shl Vector;
  Value := (Vector or IgcIvarValid) shl 8;
  Inc(Vector);
  IgcWrite(Adapter.Hardware, IgcIvarMisc, Value);
  Adapter.EimsEnableMask := Adapter.EimsEnableMask or Adapter.EimsOther;
  for Index := 0 to Integer(Adapter.NumQueueVectors) - 1 do
  begin
    IgcAssignVector(Adapter, Adapter.QueueVectors[Index], Vector);
    Inc(Vector);
  end;
  IgcFlush(Adapter.Hardware);
end;

procedure IgcSetVectorItrRegisters(var Adapter: TIgcAdapter);
var
  Index: Integer;
begin
  for Index := 0 to Integer(Adapter.NumQueueVectors) - 1 do
    Adapter.QueueVectors[Index].ItrRegister := IgcEitr(Index + 1);
end;

procedure IgcInterruptsEnable(var Adapter: TIgcAdapter);
var
  Ims: LongWord;
  Value: LongWord;
begin
  if Adapter.UsesMsix then
  begin
    Ims := IgcImsLsc or IgcImsDoutsync or IgcImsDrsta;
    Value := IgcRead(Adapter.Hardware, IgcEiac);
    IgcWrite(Adapter.Hardware, IgcEiac, Value or Adapter.EimsEnableMask);
    Value := IgcRead(Adapter.Hardware, IgcEiam);
    IgcWrite(Adapter.Hardware, IgcEiam, Value or Adapter.EimsEnableMask);
    IgcWrite(Adapter.Hardware, IgcEims, Adapter.EimsEnableMask);
    IgcWrite(Adapter.Hardware, IgcIms, Ims);
  end
  else
  begin
    IgcWrite(Adapter.Hardware, IgcIms, ImsEnableMask or IgcImsDrsta);
    IgcWrite(Adapter.Hardware, IgcIam, ImsEnableMask or IgcImsDrsta);
  end;
end;

procedure IgcInterruptsDisable(var Adapter: TIgcAdapter);
var
  Value: LongWord;
begin
  if Adapter.UsesMsix then
  begin
    Value := IgcRead(Adapter.Hardware, IgcEiam);
    IgcWrite(Adapter.Hardware, IgcEiam, Value and not Adapter.EimsEnableMask);
    IgcWrite(Adapter.Hardware, IgcEimc, Adapter.EimsEnableMask);
    Value := IgcRead(Adapter.Hardware, IgcEiac);
    IgcWrite(Adapter.Hardware, IgcEiac, Value and not Adapter.EimsEnableMask);
  end;
  IgcWrite(Adapter.Hardware, IgcIam, 0);
  IgcWrite(Adapter.Hardware, IgcImc, $FFFFFFFF);
  IgcFlush(Adapter.Hardware);
end;

{ --- Interrupt moderation ------------------------------------------------------------ }

{ igc_update_itr. }
procedure UpdateItr(var Container: TIgcRingContainer);
var
  Packets: LongWord;
  Bytes: LongWord;
  ItrValue: Byte;
begin
  Packets := Container.TotalPackets;
  Bytes := Container.TotalBytes;
  ItrValue := Container.Itr;
  { no packets, exit with status unchanged }
  if Packets = 0 then
    Exit;
  case ItrValue of
    LowestLatency:
      { handle TSO and jumbo frames }
      if Bytes div Packets > 8000 then
        ItrValue := BulkLatency
      else if (Packets < 5) and (Bytes > 512) then
        ItrValue := LowLatency;
    LowLatency:
      { 50 usec aka 20000 ints/s }
      if Bytes > 10000 then
      begin
        { this if handles the TSO accounting }
        if Bytes div Packets > 8000 then
          ItrValue := BulkLatency
        else if (Packets < 10) or ((Bytes div Packets) > 1200) then
          ItrValue := BulkLatency
        else if Packets > 35 then
          ItrValue := LowestLatency;
      end
      else if Bytes div Packets > 2000 then
        ItrValue := BulkLatency
      else if (Packets <= 2) and (Bytes < 512) then
        ItrValue := LowestLatency;
    BulkLatency:
      { 250 usec aka 4000 ints/s }
      if Bytes > 25000 then
      begin
        if Packets > 35 then
          ItrValue := LowLatency;
      end
      else if Bytes < 1500 then
        ItrValue := LowLatency;
  end;
  { clear work counters since we have the values we need }
  Container.TotalBytes := 0;
  Container.TotalPackets := 0;
  { write updated itr to ring container }
  Container.Itr := ItrValue;
end;

{ igc_set_itr. }
procedure SetItr(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector);
var
  NewItr: LongWord;
  CurrentItr: Byte;
begin
  NewItr := Vector.ItrValue;
  { for non-gigabit speeds, just fix the interrupt rate at 4000 }
  if (Adapter.LinkSpeed = Speed10) or (Adapter.LinkSpeed = Speed100) then
    NewItr := Igc4kItr
  else
  begin
    UpdateItr(Vector.Tx);
    UpdateItr(Vector.Rx);
    CurrentItr := Vector.Rx.Itr;
    if Vector.Tx.Itr > CurrentItr then
      CurrentItr := Vector.Tx.Itr;
    { conservative mode (itr 3) eliminates the lowest_latency setting }
    if (CurrentItr = LowestLatency) and (((Vector.Rx.Ring <> nil) and (Adapter.RxItrSetting = 3)) or
      ((Vector.Rx.Ring = nil) and (Adapter.TxItrSetting = 3))) then
      CurrentItr := LowLatency;
    case CurrentItr of
      { counts and packets in update_itr are dependent on these numbers }
      LowestLatency: NewItr := Igc70kItr;
      LowLatency: NewItr := Igc20kItr;
      BulkLatency: NewItr := Igc4kItr;
    end;
  end;
  if NewItr <> Vector.ItrValue then
  begin
    { this attempts to bias the interrupt rate towards Bulk by adding
      intermediate steps when interrupt rate is increasing }
    if NewItr > Vector.ItrValue then
    begin
      if (NewItr * Vector.ItrValue) div (NewItr + (Vector.ItrValue shr 2)) > NewItr then
        NewItr := (NewItr * Vector.ItrValue) div (NewItr + (Vector.ItrValue shr 2));
    end;
    { Don't write the value here; it resets the adapter's internal timer,
      and causes us to delay far longer than we should between
      interrupts. Instead, we write the ITR value at the beginning of
      the next interrupt so the timing ends up being correct. }
    Vector.ItrValue := NewItr;
    Vector.SetItr := True;
  end;
end;

{ igc_update_ring_itr. }
procedure UpdateRingItr(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector);
var
  NewValue: LongInt;
  AverageWireSize: LongWord;
  Packets: LongWord;
begin
  NewValue := Vector.ItrValue;
  AverageWireSize := 0;
  { For non-gigabit speeds, just fix the interrupt rate at 4000 ints/sec
    - ITR timer value of 120 ticks. }
  if (Adapter.LinkSpeed = Speed10) or (Adapter.LinkSpeed = Speed100) then
    NewValue := Igc4kItr
  else
  begin
    Packets := Vector.Rx.TotalPackets;
    if Packets <> 0 then
      AverageWireSize := Vector.Rx.TotalBytes div Packets;
    Packets := Vector.Tx.TotalPackets;
    if (Packets <> 0) and (Vector.Tx.TotalBytes div Packets > AverageWireSize) then
      AverageWireSize := Vector.Tx.TotalBytes div Packets;
    { if avg_wire_size isn't set no work was done }
    if AverageWireSize = 0 then
    begin
      Vector.Rx.TotalBytes := 0;
      Vector.Rx.TotalPackets := 0;
      Vector.Tx.TotalBytes := 0;
      Vector.Tx.TotalPackets := 0;
      Exit;
    end;
    { Add 24 bytes to size to account for CRC, preamble, and gap }
    Inc(AverageWireSize, 24);
    { Don't starve jumbo frames }
    if AverageWireSize > 3000 then
      AverageWireSize := 3000;
    { Give a little boost to mid-size frames }
    if (AverageWireSize > 300) and (AverageWireSize < 1200) then
      NewValue := AverageWireSize div 3
    else
      NewValue := AverageWireSize div 2;
    { conservative mode (itr 3) eliminates the lowest_latency setting }
    if (NewValue < Igc20kItr) and (((Vector.Rx.Ring <> nil) and (Adapter.RxItrSetting = 3)) or
      ((Vector.Rx.Ring = nil) and (Adapter.TxItrSetting = 3))) then
      NewValue := Igc20kItr;
  end;
  if LongWord(NewValue) <> Vector.ItrValue then
  begin
    Vector.ItrValue := NewValue;
    Vector.SetItr := True;
  end;
  Vector.Rx.TotalBytes := 0;
  Vector.Rx.TotalPackets := 0;
  Vector.Tx.TotalBytes := 0;
  Vector.Tx.TotalPackets := 0;
end;

procedure IgcWriteItr(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector);
var
  ItrValue: LongWord;
begin
  ItrValue := Vector.ItrValue and IgcQvectorMask;
  if not Vector.SetItr then
    Exit;
  if ItrValue = 0 then
    ItrValue := IgcItrValMask;
  ItrValue := ItrValue or IgcEitrCntIgnr;
  IgcWrite(Adapter.Hardware, Vector.ItrRegister, ItrValue);
  Vector.SetItr := False;
end;

procedure IgcRingInterruptEnable(var Adapter: TIgcAdapter; var Vector: TIgcQueueVector);
begin
  if ((Vector.Rx.Ring <> nil) and ((Adapter.RxItrSetting and 3) <> 0)) or
    ((Vector.Rx.Ring = nil) and ((Adapter.TxItrSetting and 3) <> 0)) then
  begin
    if Adapter.NumQueueVectors = 1 then
      SetItr(Adapter, Vector)
    else
      UpdateRingItr(Adapter, Vector);
  end;
  if not Adapter.IsDown then
  begin
    if Adapter.UsesMsix then
      IgcWrite(Adapter.Hardware, IgcEims, Vector.EimsValue)
    else
      IgcInterruptsEnable(Adapter);
  end;
end;

procedure IgcAddVectorTraffic(var Vector: TIgcQueueVector; RxPackets, RxBytes, TxPackets, TxBytes: LongWord);
begin
  Inc(Vector.Rx.TotalPackets, RxPackets);
  Inc(Vector.Rx.TotalBytes, RxBytes);
  Inc(Vector.Tx.TotalPackets, TxPackets);
  Inc(Vector.Tx.TotalBytes, TxBytes);
end;

{ --- Interrupt causes ------------------------------------------------------------------ }

procedure DecodeCauses(var Adapter: TIgcAdapter; Icr: LongWord; LinkBits: LongWord; out Causes: TIgcInterruptCauses);
begin
  Causes.Reset := (Icr and IgcIcrDrsta) <> 0;
  Causes.OutOfSync := (Icr and IgcIcrDoutsync) <> 0;
  if Causes.OutOfSync then
    { HW is reporting DMA is out of sync }
    Inc(Adapter.Statistics.Doosync);
  Causes.LinkChange := (Icr and LinkBits) <> 0;
  if Causes.LinkChange then
    Adapter.Hardware.Mac.GetLinkStatus := True;
  Causes.Timestamp := (Icr and IgcIcrTs) <> 0;
end;

function IgcOtherInterrupt(var Adapter: TIgcAdapter): TIgcInterruptCauses;
begin
  DecodeCauses(Adapter, IgcRead(Adapter.Hardware, IgcIcr), IgcIcrLsc, Result);
  IgcWrite(Adapter.Hardware, IgcEims, Adapter.EimsOther);
end;

function IgcMessageInterrupt(var Adapter: TIgcAdapter): TIgcInterruptCauses;
var
  Icr: LongWord;
begin
  { read ICR disables interrupts using IAM }
  Icr := IgcRead(Adapter.Hardware, IgcIcr);
  IgcWriteItr(Adapter, Adapter.QueueVectors[0]);
  DecodeCauses(Adapter, Icr, IgcIcrRxseq or IgcIcrLsc, Result);
end;

function IgcLineInterrupt(var Adapter: TIgcAdapter; out Causes: TIgcInterruptCauses): Boolean;
var
  Icr: LongWord;
begin
  { Interrupt Auto-Mask...upon reading ICR, interrupts are masked. No
    need for the IMC write. }
  Icr := IgcRead(Adapter.Hardware, IgcIcr);
  ZeroMemory(@Causes, SizeOf(Causes));
  { IMS will not auto-mask if INT_ASSERTED is not set, and if it is not
    set, then the adapter didn't send an interrupt. }
  if (Icr and IgcIcrIntAsserted) = 0 then
    Exit(False);
  IgcWriteItr(Adapter, Adapter.QueueVectors[0]);
  DecodeCauses(Adapter, Icr, IgcIcrRxseq or IgcIcrLsc, Causes);
  Result := True;
end;

{ --- Link and statistics ------------------------------------------------------------------ }

function IgcHasLink(var Adapter: TIgcAdapter; Now: QWord): Boolean;
begin
  { get_link_status is set on LSC (link status) interrupt or rx
    sequence error interrupt (except on intel ce4100). get_link_status
    will stay false until the igc_e1000e_check_for_copper_link finds
    the link. }
  if not Adapter.Hardware.Mac.GetLinkStatus then
    Exit(True);
  IgcCheckForCopperLink(Adapter.Hardware);
  Result := not Adapter.Hardware.Mac.GetLinkStatus;
  if not Adapter.CarrierOk then
    Adapter.Flags := Adapter.Flags and not IgcFlagNeedLinkUpdate
  else if (Adapter.Flags and IgcFlagNeedLinkUpdate) = 0 then
  begin
    Adapter.Flags := Adapter.Flags or IgcFlagNeedLinkUpdate;
    Adapter.LinkCheckTimeout := Now;
  end;
end;

procedure IgcUpdateStatistics(var Adapter: TIgcAdapter);
var
  Index: Integer;
  Rqdpc: LongWord;
  Packets: QWord;
  Bytes: QWord;
  Mpc: LongWord;
  Hardware: PIgcHardware;
  Counters: ^TIgcHardwareStatistics;
  Totals: ^TIgcNetworkStatistics;
begin
  Hardware := @Adapter.Hardware;
  Counters := @Adapter.Statistics;
  Totals := @Adapter.NetworkStatistics;
  { Prevent stats update while adapter is being reset, or if the pci
    connection is down. }
  if Adapter.LinkSpeed = 0 then
    Exit;
  if Hardware^.Removed then
    Exit;
  Packets := 0;
  Bytes := 0;
  for Index := 0 to Integer(Adapter.NumRxQueues) - 1 do
  begin
    Rqdpc := IgcRead(Hardware^, IgcRqdpc(Index));
    IgcWrite(Hardware^, IgcRqdpc(Index), 0);
    if Rqdpc <> 0 then
    begin
      Inc(Adapter.RxRings[Index].Statistics.Drops, Rqdpc);
      Inc(Adapter.NetworkStatistics.RxFifoErrors, Rqdpc);
    end;
    Inc(Bytes, Adapter.RxRings[Index].Statistics.Bytes);
    Inc(Packets, Adapter.RxRings[Index].Statistics.Packets);
  end;
  Adapter.NetworkStatistics.RxBytes := Bytes;
  Adapter.NetworkStatistics.RxPackets := Packets;
  Packets := 0;
  Bytes := 0;
  for Index := 0 to Integer(Adapter.NumTxQueues) - 1 do
  begin
    Inc(Bytes, Adapter.TxRings[Index].Statistics.Bytes);
    Inc(Packets, Adapter.TxRings[Index].Statistics.Packets);
  end;
  Adapter.NetworkStatistics.TxBytes := Bytes;
  Adapter.NetworkStatistics.TxPackets := Packets;
  Inc(Counters^.CrcErrors, IgcRead(Hardware^, IgcCrcerrs));
  Inc(Counters^.Gprc, IgcRead(Hardware^, IgcGprc));
  Inc(Counters^.Gorc, IgcRead(Hardware^, IgcGorcl));
  IgcRead(Hardware^, IgcGorch); { clear GORCL }
  Inc(Counters^.Bprc, IgcRead(Hardware^, IgcBprc));
  Inc(Counters^.Mprc, IgcRead(Hardware^, IgcMprc));
  Inc(Counters^.Roc, IgcRead(Hardware^, IgcRoc));
  Inc(Counters^.Prc64, IgcRead(Hardware^, IgcPrc64));
  Inc(Counters^.Prc127, IgcRead(Hardware^, IgcPrc127));
  Inc(Counters^.Prc255, IgcRead(Hardware^, IgcPrc255));
  Inc(Counters^.Prc511, IgcRead(Hardware^, IgcPrc511));
  Inc(Counters^.Prc1023, IgcRead(Hardware^, IgcPrc1023));
  Inc(Counters^.Prc1522, IgcRead(Hardware^, IgcPrc1522));
  Inc(Counters^.Tlpic, IgcRead(Hardware^, IgcTlpic));
  Inc(Counters^.Rlpic, IgcRead(Hardware^, IgcRlpic));
  Inc(Counters^.Hgptc, IgcRead(Hardware^, IgcHgptc));
  Mpc := IgcRead(Hardware^, IgcMpc);
  Inc(Counters^.Mpc, Mpc);
  Inc(Adapter.NetworkStatistics.RxFifoErrors, Mpc);
  Inc(Counters^.Scc, IgcRead(Hardware^, IgcScc));
  Inc(Counters^.Ecol, IgcRead(Hardware^, IgcEcol));
  Inc(Counters^.Mcc, IgcRead(Hardware^, IgcMcc));
  Inc(Counters^.Latecol, IgcRead(Hardware^, IgcLatecol));
  Inc(Counters^.Dc, IgcRead(Hardware^, IgcDc));
  Inc(Counters^.Rlec, IgcRead(Hardware^, IgcRlec));
  Inc(Counters^.Xonrxc, IgcRead(Hardware^, IgcXonrxc));
  Inc(Counters^.Xontxc, IgcRead(Hardware^, IgcXontxc));
  Inc(Counters^.Xoffrxc, IgcRead(Hardware^, IgcXoffrxc));
  Inc(Counters^.Xofftxc, IgcRead(Hardware^, IgcXofftxc));
  Inc(Counters^.Fcruc, IgcRead(Hardware^, IgcFcruc));
  Inc(Counters^.Gptc, IgcRead(Hardware^, IgcGptc));
  Inc(Counters^.Gotc, IgcRead(Hardware^, IgcGotcl));
  IgcRead(Hardware^, IgcGotch); { clear GOTCL }
  Inc(Counters^.Rnbc, IgcRead(Hardware^, IgcRnbc));
  Inc(Counters^.Ruc, IgcRead(Hardware^, IgcRuc));
  Inc(Counters^.Rfc, IgcRead(Hardware^, IgcRfc));
  Inc(Counters^.Rjc, IgcRead(Hardware^, IgcRjc));
  Inc(Counters^.Tor, IgcRead(Hardware^, IgcTorh));
  Inc(Counters^.Tot, IgcRead(Hardware^, IgcToth));
  Inc(Counters^.Tpr, IgcRead(Hardware^, IgcTpr));
  Inc(Counters^.Ptc64, IgcRead(Hardware^, IgcPtc64));
  Inc(Counters^.Ptc127, IgcRead(Hardware^, IgcPtc127));
  Inc(Counters^.Ptc255, IgcRead(Hardware^, IgcPtc255));
  Inc(Counters^.Ptc511, IgcRead(Hardware^, IgcPtc511));
  Inc(Counters^.Ptc1023, IgcRead(Hardware^, IgcPtc1023));
  Inc(Counters^.Ptc1522, IgcRead(Hardware^, IgcPtc1522));
  Inc(Counters^.Mptc, IgcRead(Hardware^, IgcMptc));
  Inc(Counters^.Bptc, IgcRead(Hardware^, IgcBptc));
  Inc(Counters^.Tpt, IgcRead(Hardware^, IgcTpt));
  Inc(Counters^.Colc, IgcRead(Hardware^, IgcColc));
  Inc(Counters^.Colc, IgcRead(Hardware^, IgcRerc));
  Inc(Counters^.Algnerrc, IgcRead(Hardware^, IgcAlgnerrc));
  Inc(Counters^.Tsctc, IgcRead(Hardware^, IgcTsctc));
  Inc(Counters^.Iac, IgcRead(Hardware^, IgcIac));
  { Fill out the OS statistics structure. }
  Totals^.Multicast := Counters^.Mprc;
  Totals^.Collisions := Counters^.Colc;
  { Rx Errors: RLEC on some newer hardware can be incorrect so build
    our own version based on RUC and ROC. }
  Totals^.RxErrors := Counters^.Rxerrc + Counters^.CrcErrors + Counters^.Algnerrc + Counters^.Ruc +
    Counters^.Roc + Counters^.Cexterr;
  Totals^.RxLengthErrors := Counters^.Ruc + Counters^.Roc;
  Totals^.RxCrcErrors := Counters^.CrcErrors;
  Totals^.RxFrameErrors := Counters^.Algnerrc;
  Totals^.RxMissedErrors := Counters^.Mpc;
  { Tx Errors }
  Totals^.TxErrors := Counters^.Ecol + Counters^.Latecol;
  Totals^.TxAbortedErrors := Counters^.Ecol;
  Totals^.TxWindowErrors := Counters^.Latecol;
  Totals^.TxCarrierErrors := Counters^.Tncrs;
  { Tx Dropped }
  Totals^.TxDropped := Counters^.Txdrop;
  { Management Stats }
  Inc(Counters^.Mgptc, IgcRead(Hardware^, IgcMgtptc));
  Inc(Counters^.Mgprc, IgcRead(Hardware^, IgcMgtprc));
  Inc(Counters^.Mgpdc, IgcRead(Hardware^, IgcMgtpdc));
end;

{ --- Down, shutdown, resume ---------------------------------------------------------- }

procedure IgcStopReceiveAndTransmit(var Adapter: TIgcAdapter);
var
  Rctl: LongWord;
  Tctl: LongWord;
begin
  Adapter.IsDown := True;
  if not Adapter.Hardware.Removed then
  begin
    { disable receives in the hardware }
    Rctl := IgcRead(Adapter.Hardware, IgcRctl);
    IgcWrite(Adapter.Hardware, IgcRctl, Rctl and not IgcRctlEn);
    { flush and sleep below }
  end;
  Adapter.CarrierOk := False;
  if not Adapter.Hardware.Removed then
  begin
    { disable transmits in the hardware }
    Tctl := IgcRead(Adapter.Hardware, IgcTctl);
    Tctl := Tctl and not IgcTctlEn;
    IgcWrite(Adapter.Hardware, IgcTctl, Tctl);
    { flush both disables and wait for them to finish }
    IgcFlush(Adapter.Hardware);
    IgcWait(Adapter.Hardware, IgcWaitSleepRange, 10000, 20000);
    IgcInterruptsDisable(Adapter);
  end;
  Adapter.Flags := Adapter.Flags and not IgcFlagNeedLinkUpdate;
end;

function IgcShutdownHardware(var Adapter: TIgcAdapter; WakeFilters: LongWord): Boolean;
var
  Control: LongWord;
  Rctl: LongWord;
  Status: LongWord;
begin
  Status := IgcRead(Adapter.Hardware, IgcStatus);
  if (Status and IgcStatusLu) <> 0 then
    WakeFilters := WakeFilters and not IgcWufcLnkc;
  if WakeFilters <> 0 then
  begin
    IgcSetupReceiveControl(Adapter);
    IgcSetReceiveMode(Adapter);
    { turn on all-multi mode if wake on multicast is enabled }
    if (WakeFilters and IgcWufcMc) <> 0 then
    begin
      Rctl := IgcRead(Adapter.Hardware, IgcRctl);
      Rctl := Rctl or IgcRctlMpe;
      IgcWrite(Adapter.Hardware, IgcRctl, Rctl);
    end;
    Control := IgcRead(Adapter.Hardware, IgcCtrl);
    Control := Control or IgcCtrlAdvd3wuc;
    IgcWrite(Adapter.Hardware, IgcCtrl, Control);
    { Allow time for pending master requests to run }
    IgcDisablePcieMaster(Adapter.Hardware);
    IgcWrite(Adapter.Hardware, IgcWuc, IgcWucPmeEn);
    IgcWrite(Adapter.Hardware, IgcWufc, WakeFilters);
  end
  else
  begin
    IgcWrite(Adapter.Hardware, IgcWuc, 0);
    IgcWrite(Adapter.Hardware, IgcWufc, 0);
  end;
  Result := (WakeFilters <> 0) or Adapter.EnableManagementPassThrough;
  if not Result then
    IgcPowerDownPhyCopperBase(Adapter.Hardware)
  else
    IgcPowerUpLink(Adapter);
  { Release control of h/w to f/w. If f/w is AMT enabled, this
    would have already happened in close and is redundant. }
  IgcReleaseHardwareControl(Adapter);
end;

function IgcResumeHardware(var Adapter: TIgcAdapter): LongWord;
begin
  IgcReset(Adapter);
  { let the f/w know that the h/w is now under the control of the
    driver. }
  IgcGetHardwareControl(Adapter);
  Result := IgcRead(Adapter.Hardware, IgcWus);
  IgcWrite(Adapter.Hardware, IgcWus, $FFFFFFFF);
end;

{ --- LEDs (igc_leds.c) ------------------------------------------------------------------ }

procedure SelectLed(Led: LongWord; out Mask, Shift, BlinkBit: LongWord);
begin
  case Led of
    0:
      begin
        Mask := IgcLedctlLed0ModeMask;
        Shift := IgcLedctlLed0ModeShift;
        BlinkBit := IgcLedctlLed0Blink;
      end;
    1:
      begin
        Mask := IgcLedctlLed1ModeMask;
        Shift := IgcLedctlLed1ModeShift;
        BlinkBit := IgcLedctlLed1Blink;
      end;
    2:
      begin
        Mask := IgcLedctlLed2ModeMask;
        Shift := IgcLedctlLed2ModeShift;
        BlinkBit := IgcLedctlLed2Blink;
      end;
  else
    Mask := 0;
    Shift := 0;
    BlinkBit := 0;
  end;
end;

procedure IgcLedSet(var Adapter: TIgcAdapter; Led: LongWord; Mode: LongWord; Blink: Boolean);
var
  Mask: LongWord;
  Shift: LongWord;
  BlinkBit: LongWord;
  Ledctl: LongWord;
begin
  SelectLed(Led, Mask, Shift, BlinkBit);
  Ledctl := IgcRead(Adapter.Hardware, IgcLedctl);
  Ledctl := Ledctl and not Mask;
  Ledctl := Ledctl or (Mode shl Shift);
  if Blink then
    Ledctl := Ledctl or BlinkBit
  else
    Ledctl := Ledctl and not BlinkBit;
  IgcWrite(Adapter.Hardware, IgcLedctl, Ledctl);
end;

function IgcLedGet(var Adapter: TIgcAdapter; Led: LongWord): LongWord;
var
  Mask: LongWord;
  Shift: LongWord;
  BlinkBit: LongWord;
begin
  SelectLed(Led, Mask, Shift, BlinkBit);
  Result := (IgcRead(Adapter.Hardware, IgcLedctl) and Mask) shr Shift;
end;

end.
