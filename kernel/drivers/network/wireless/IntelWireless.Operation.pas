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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The operation layer of the AX210 family's firmware (iwlwifi's iwlmvm,
  the MLD interface it uses with firmware that has it): bringing the
  firmware up and driving it for the 802.11 layer.

  Bring-up (mvm/fw.c iwl_run_unified_mvm_ucode, iwl_mvm_up): the boot
  (IntelWireless.Transport), the ALIVE notification (status 0xCAFE, the
  error tables' addresses, the SKU id), the PNVM (fw/pnvm.c: the .pnvm
  section of that SKU in DMA memory, the ISR6 doorbell, PNVM_INIT_COMPLETE),
  INIT_EXTENDED_CFG (NVM), NVM_ACCESS_COMPLETE, INIT_COMPLETE, NVM_GET_INFO
  (the channels and the SKU, IntelWireless.Nvm), the TX antennas, BT
  coexistence, the SOC latency, DQA, the device power, the regulatory
  domain (MCC "ZZ": the firmware's location-aware rules), the scan
  configuration.

  Driving: UMAC scans (v17), joining (PHY context, MAC, link, the access
  point's station, the data and management queues the firmware
  allocates, session protection while authenticating), association
  (the MAC, link and station updated, firmware rate scaling - TLC -,
  beacon filtering, power save), keys (SEC_KEY: CCMP, GCMP, BIP),
  leaving; frames out through TX_CMD, frames in from RX_MPDU with their
  signal, channel and decryption status; scan completion, missed
  beacons, transmit status, firmware errors (dumped by
  IntelWireless.Errors) and the radio switch reported to the layer.
}
unit IntelWireless.Operation;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.Events,
  Kernel.SpinLock,
  IntelWireless.Reorder,
  IntelWireless.ReceiveChecks,
  IntelWireless.Capture,
  IntelWireless.PowerTables,
  IntelWireless.Commands,
  IntelWireless.LinkSequence,
  IntelWireless.PeerCapabilities,
  IntelWireless.StationValues,
  IntelWireless.DeviceCommands,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  IntelWireless.FirmwareFile,
  IntelWireless.Models,
  IntelWireless.Nvm,
  IntelWireless.ScanStatistics,
  IntelWireless.RestartPolicy,
  IntelWireless.Transport;

const
  MaximumBlockAckRequests = 8;
  { Clients of our access point (station ids 4 and up). }
  MaximumAccessPointStations = 8;
  { As many as the network layer hands (Network.MulticastGroups). }
  MaximumMulticastFilterEntries = 64;
  BlockAckRequestBytes = 32;

type
  TBlockAckRequest = record
    Length: Integer;
    Bytes: array[0..BlockAckRequestBytes - 1] of Byte;
  end;

  { A client of our access point (IntelWireless.AccessPoint). }
  TAccessPointStation = record
    Used: Boolean;
    Address: TWirelessAddress;
    StationId: Byte;
    AssociationId: Word;
    ManagementProtection: Boolean;
    Authorized: Boolean;
    PairwiseKey: Boolean;
    Queue: TTransmitQueue;
  end;

  PIntelDevice = ^TIntelDevice;
  TIntelDevice = record
    Transport: TIntelTransport;
    Model: PIntelWirelessModel;
    Name: PChar;
    Stem: PChar;
    Image: PFirmwareImage;
    FirmwareData: PByte;
    FirmwareSize: QWord;
    PnvmData: PByte;
    PnvmSize: QWord;
    Api: Integer;
    FirmwareName: array[0..95] of Char;
    PnvmFileName: array[0..95] of Char;
    Wireless: PWirelessDevice;
    Capabilities: TWirelessCapabilities;
    Address: TWirelessAddress;
    Options: TNvmOptions;
    PowerSaveAllowed: Boolean;
    PowerSave: Boolean;
    Running: Boolean;
    Failed: Boolean;
    LmacErrorTable: LongWord;
    UmacErrorTable: LongWord;
    SkuId: array[0..2] of LongWord;
    TxChains: LongWord;
    RxChains: LongWord;
    DataQueue: TTransmitQueue;
    ManagementQueue: TTransmitQueue;
    PhyAdded, MacAdded, LinkAdded, StationAdded: Boolean;
    { The link is active (LINK_CONFIG MODIFY ACTIVE sent with 1). }
    LinkActive: Boolean;
    { The join commands logged: per join, and in all (a rate limit). }
    JoinLogLines, JoinLogTotal: Integer;
    Bssid: TWirelessAddress;
    Band: LongWord;
    PairwiseKey: Boolean;
    ScanRunning: Boolean;
    ScanUid: LongWord;
    { What the current scan heard (IntelWireless.ScanStatistics), and
      the scans sent, for the log's rate limit. }
    ScanStatistics: TScanStatistics;
    ScansSent: LongWord;
    { The firmware puts the band in the RX MPDU descriptor. }
    BandInReceive: Boolean;
    { Restarts after firmware errors (IntelWireless.Worker). }
    Restarts: TRestartBudget;
    LostReported: Boolean;
    LastSignal: LongInt;
    HardwareBlocked: Boolean;
    { Bring-up: signalled when it ends (well or not), so a scan asked for
      before the NVM arrived waits for it. }
    BringUpDone: TEvent;
    BringingUp: Boolean;
    SkuFlags: LongWord;
    LarEnabled: Boolean;
    { The firmware's regulatory domain (MCC). }
    Country: array[0..1] of Char;
    CountrySource: Byte;
    { The worker thread: what the deferred routine found that needs
      commands (IntelWireless.Worker). }
    WorkEvent: TEvent;
    WorkPending: PtrUInt;
    WorkerStarted: Boolean;
    { The 'firmware' health reporter (Io.HealthReporters): a firmware
      error is reported to it, its recovery the restart. }
    FirmwareReporter: Pointer;
    { A driver's stop: the worker ends at WorkerStopping and says so
      with WorkerEnded, as the kernel's. }
    WorkerStopping: Boolean;
    WorkerEnded: TEvent;
    NotifiedCountry: array[0..1] of Char;
    NotifiedSource: Byte;
    { The platform's country (ACPI WRDD), #0 when it names none. }
    BiosCountry: array[0..1] of Char;
    { The platform's power tables (IntelWireless.PlatformPower). }
    PlatformRead: Boolean;
    PpagApproved: Boolean;
    TasApproved: Boolean;
    PowerTables: TPowerTables;
    { Scans: the regular part and the 6 GHz part sent after it. }
    RegularScan: TScanParameters;
    SixGhzScan: TScanParameters;
    SixGhzPending: Boolean;
    LastPassiveSixGhzScan: QWord;
    { The firmware has the MLD interface (MAC, link and station
      configuration, SEC_KEY); without it IntelWireless.LegacyStation's
      commands. }
    MldApi: Boolean;
    BindingAdded: Boolean;
    { ADD_STA_KEY's key slots in use (firmware before the MLD
      interface). }
    KeyOffsetsUsed: LongWord;
    { The association in force (for Wake-on-WLAN). }
    Associated: Boolean;
    AssociatedHt: Boolean;
    { Wake-on-WLAN: the wake reasons iwl.wowlan asks for, and whether the
      firmware was left armed through a suspend. }
    WakeFilter: LongWord;
    WakeArmed: Boolean;
    { Management frames the driver builds itself, and whether robust
      ones are protected (MFP negotiated). }
    ManagementSequence: Word;
    ManagementProtection: Boolean;
    { The access point as mac80211 would keep it (empty until the
      association), what the station commands are built from
      (IntelWireless.StationValues), and the state they depend on. }
    Peer: TPeerCapabilities;
    AssociationId: Word;
    DtimPeriod: LongWord;
    BeaconInterval: LongWord;
    Authorized: Boolean;
    { The join's rates (firmware indices): all the AP's, the basic ones. }
    SupportedHardwareRates: Word;
    BasicHardwareRates: Word;
    { The PHY's width now (MHz), the join's channel is HT. }
    PhyWidth: LongWord;
    HtChannel: Boolean;
    BeaconFilterOn: Boolean;
    SessionProtected: Boolean;
    { The PHY context's channel (its removal names it, at 20 MHz, as
      iwl_mvm_phy_ctxt_unref does). }
    PhyFrequency: LongWord;
    { mac80211's vif->cfg.aid and bss_conf.he_support / twt_protected:
      set at the association and kept after it ends, until the next one
      (the MAC_CONFIG commands in between carry them). }
    VifAssociationId: Word;
    VifHeSupport: Boolean;
    VifProtectedTwt: Boolean;
    { The keys given to the firmware (SEC_KEY), by key index: their
      key_flags, 0 for none. Removed when the connection ends, as
      iwlwifi removes them (IntelLeave). }
    PairwiseKeyFlags: array[0..7] of LongWord;
    GroupKeyFlags: array[0..7] of LongWord;
    { A connection ending: power save off from the start
      (ieee80211_set_disassoc), the part before the layer's frame done
      (IntelDisassociating) and whether it sends one; the "leave:" lines
      logged, per leave and in all. }
    Leaving: Boolean;
    LeaveStarted: Boolean;
    LeaveDeauthenticating: Boolean;
    LeaveLogLines, LeaveLogTotal: Integer;
    { SHARED_MEM_CFG's answer (IntelWireless.DeviceCommands). }
    SharedMemory: TSharedMemory;
    { CT-kill from the firmware: the radio blocked until ThermalUntil
      (uptime); the last temperature heard. }
    ThermalBlocked: Boolean;
    ThermalUntil: QWord;
    Temperature: LongInt;
    { TLC_MNG_UPDATE_NOTIF: the rate sent at (100 kbit/s), the A-MSDU
      size allowed; the firmware's rate_n_flags format. }
    TransmitRate: LongWord;
    AmsduSize: LongWord;
    RateVersion: Integer;
    { The antennas the host-rate frames go out on (IntelWireless.
      TransmitRates): mgmt_last_antenna_idx for management frames,
      the station's tx_ant for its data before the port opens; each
      moves on when such a frame fails. }
    ManagementAntenna: Byte;
    StationAntenna: Byte;
    AntennasChosen: Boolean;
    { The stack's multicast addresses (MCAST_FILTER_CMD), under
      MulticastLock; MulticastKnown once it told them. }
    MulticastLock: TSpinLock;
    MulticastKnown: Boolean;
    MulticastAll: Boolean;
    MulticastCount: Integer;
    MulticastAddresses: array[0..MaximumMulticastFilterEntries - 1, 0..5] of Byte;
    PeriodicStatistics: Boolean;
    { iwlwifi's last_ebs_successful, inverted; the last firmware start
      (6 GHz passive scans are let through for a while after it). }
    EbsFailed: Boolean;
    LastFirmwareStart: QWord;
    { Block-ack sessions (IntelWireless.BlockAck): the requests queued for
      the worker, the reorder buffer of each TID, the BAIDs. }
    BlockAckLock: TSpinLock;
    BlockAckRequests: array[0..MaximumBlockAckRequests - 1] of TBlockAckRequest;
    BlockAckRequestFirst: Integer;
    BlockAckRequestCount: Integer;
    ReorderSessions: array[0..7] of TReorderSession;
    ReorderPools: array[0..7] of PReorderPool;
    TidBaid: array[0..7] of Integer;
    BaidTid: array[0..31] of Integer;
    { The access point's last sequence per TID (iwl_mvm_is_dup), reset
      when its station is added; the deferred routine's. }
    Duplicates: TDuplicateState;
    { What became of the frames (WirelessGetStatistics): the deferred
      routine counts what it receives and the transmit statuses, the
      transmit path what it hands over. }
    Counters: TAbiWirelessDriverCounters;
    { The data path's capture for debugging (IntelWireless.Capture), nil
      until asked for; under CaptureLock. }
    CaptureLock: TSpinLock;
    Capture: PCaptureBuffer;
    Scratch: array[0..MaximumWirelessFrameBytes + 64] of Byte;
    TransmitCommand: array[0..127] of Byte;
    { Access point, P2P group owner and client (IntelWireless.AccessPoint):
      the interface's mode, the MAC type a station join uses (BSS station
      or P2P client; 0: BSS station), the AP's channel and beacon, its
      broadcast and multicast stations and their queues, the clients,
      remain-on-channel through the auxiliary station. }
    Mode: LongWord;
    StationMacType: LongWord;
    AccessPointRunning: Boolean;
    AccessPointFrequency: LongWord;
    AccessPointBand: LongWord;
    BroadcastAdded: Boolean;
    MulticastAdded: Boolean;
    GroupKey: Boolean;
    BroadcastQueue: TTransmitQueue;
    MulticastQueue: TTransmitQueue;
    AccessPointStations: array[0..MaximumAccessPointStations - 1] of TAccessPointStation;
    AuxiliaryAdded: Boolean;
    { The P2P device MAC (FW_MAC_TYPE_P2P_DEVICE) for discovery. }
    P2pDeviceAdded: Boolean;
    AuxiliaryQueue: TTransmitQueue;
    RemainOnChannelActive: Boolean;
    RemainOnChannelActivity: LongWord;
    RemainOnChannelStarted: Boolean;
    ChannelTuned: Boolean;
  end;

{ The whole bring-up after the firmware file arrived; False with a
  logged reason. Passive level. }
function BringUpFirmware(Device: PIntelDevice): Boolean;
procedure ShutDownFirmware(Device: PIntelDevice);
{ The device record's own setup (once, before anything else). }
procedure InitializeIntelDevice(Device: PIntelDevice);
{ A management frame through the management queue; a robust one
  (deauthentication, disassociation, most action frames) to the access
  point is protected with the pairwise key once MFP is in use. }
function TransmitManagementFrame(Device: PIntelDevice; Frame: PByte; Length: Integer): Boolean;
{ The worker: the 6 GHz part of a scan once the first part ended; False
  if there was none or it could not be sent. }
function SendPendingSixGhzScan(Device: PIntelDevice): Boolean;
{ Whether the log tells of the scan just sent (the first ones, then
  every 25th). }
function ScanSendLogged(Device: PIntelDevice): Boolean;
{ Shared with IntelWireless.LegacyStation (firmware before the MLD
  interface). }
function SendCommandBuffer(Device: PIntelDevice; Group, Command: Byte; const Buffer: TCommandBuffer;
  Length: Integer): Boolean;
function SendPhyContext(Device: PIntelDevice; Action: LongWord; Frequency, ChannelWidth,
  CenterFrequency: LongWord): Boolean;
function AddTransmitQueues(Device: PIntelDevice): Boolean;
function AddDataQueue(Device: PIntelDevice): Boolean;

{ The 802.11 layer's routines (Wireless.Adapters). }
function IntelStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
procedure IntelStopScan(Context: Pointer);
function IntelJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
procedure IntelLeave(Context: Pointer);
{ The association starts to end (mac80211's ieee80211_set_disassoc, before
  the deauthentication or disassociation frame, which the layer sends
  when Deauthenticating): power save off, the station's queues flushed. }
procedure IntelDisassociating(Context: Pointer; Deauthenticating: Boolean);
{ After IntelLeave: the station MAC and its link go too
  (iwl_mvm_mld_mac_remove_interface), for another interface mode. }
procedure RemoveStationInterface(Device: PIntelDevice);
{ The stack's multicast addresses kept and MCAST_FILTER_CMD queued for
  the worker (iwl_mvm_prepare_multicast, iwl_mvm_configure_filter). }
procedure IntelSetMulticastFilter(Context: Pointer; Addresses: PByte; Count: Integer; AllMulticast: Boolean);
{ MCAST_FILTER_CMD for the associated station, then ECHO. }
procedure SendMulticastFilter(Device: PIntelDevice);
function IntelAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
procedure IntelPortAuthorized(Context: Pointer; Authorized: Boolean);
function IntelTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
function IntelTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
function IntelSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
procedure IntelRemoveKeys(Context: Pointer);
function IntelSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
procedure IntelSetPowerSave(Context: Pointer; Enabled: Boolean);
procedure IntelGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
procedure IntelGetStatistics(Context: Pointer; out Counters: TAbiWirelessDriverCounters);

implementation

uses
  IntelWireless.QueueSizes,
  IntelWireless.TransmitRates,
  IntelWireless.Notifications,
  Runtime.Memory,
  Kernel.Scheduler,
  IntelWireless.Bytes,
  IntelWireless.Registers,
  Kernel.Clock,
  IntelWireless.ScanPlanning,
  IntelWireless.Errors,
  IntelWireless.Alive,
  IntelWireless.Regulatory,
  IntelWireless.BlockAck,
  IntelWireless.Worker,
  IntelWireless.PlatformPower,
  IntelWireless.LegacyCommands,
  IntelWireless.LegacyStation,
  IntelWireless.AccessPointCommands,
  IntelWireless.PowerEnvelope,
  Kernel.PriorityLevel,
  Io.BootLogFile,
  Debug.Output;

const
  AliveTimeoutMilliseconds = 4000;
  PnvmTimeoutMilliseconds = 2000;
  { How long a step that may hang the machine waits for the boot log to
    reach the disk first (as the graphics drivers do). }
  BootLogFlushMilliseconds = 2000;
  InitTimeoutMilliseconds = 3000;
  ManagementTid = 15;
  DataTid = 0;
  ScanBringUpWaitMilliseconds = 12000;
  { IWL_MVM_6GHZ_PASSIVE_SCAN_TIMEOUT: 3000 s. }
  PassiveSixGhzScanInterval = 3000 * 1000;
  { IWL_MVM_6GHZ_PASSIVE_SCAN_ASSOC_TIMEOUT: 60 s after a reset or a
    resume. }
  PassiveSixGhzScanAfterStart = 60 * 1000;

procedure Say(Device: PIntelDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Device^.Transport.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Transport.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Transport.Pci^.FunctionNumber);
  DebugWrite(' 8086:');
  DebugWriteHex(Device^.Transport.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure Report(Device: PIntelDevice; Text: PChar);
begin
  Say(Device, Text);
  SayEnd;
end;

{ Before a step that, on a bad day, takes the whole machine down (a
  device's fatal bus error powers an AMD laptop off at once): says it
  and puts the log on the disk, so the boot log ends at it. }
procedure AnnounceRiskyStep(Device: PIntelDevice; Text: PChar);
begin
  Report(Device, Text);
  FlushBootLogFile(BootLogFlushMilliseconds);
end;

function Send(Device: PIntelDevice; Group, Command: Byte; const Buffer: TCommandBuffer; Length: Integer): Boolean;
begin
  Result := SendCommand(@Device^.Transport, Group, Command, @Buffer[0], Length);
end;

{ A command without a payload. }
function SendWithoutData(Device: PIntelDevice; Group, Command: Byte): Boolean;
begin
  Result := SendCommand(@Device^.Transport, Group, Command, nil, 0);
end;

{ The command's answer is a status word: 0 (or ADD_STA_SUCCESS 1) is
  success for the ones that have one. }
function StatusOf(Device: PIntelDevice): LongWord;
begin
  if Device^.Transport.ResponseLength >= 4 then
    Result := GetLong(@Device^.Transport.Response[0], 0)
  else
    Result := 0;
end;

{ --- Bring-up ------------------------------------------------------------------ }

function ParseAlive(Device: PIntelDevice): Boolean;
var
  Info: TAliveInfo;
begin
  Result := False;
  if not DecodeAlive(@Device^.Transport.Response[0], Device^.Transport.ResponseLength, Info) then
  begin
    Say(Device, 'the ALIVE notification is too short: ');
    DebugWriteDecimal(Device^.Transport.ResponseLength);
    DebugWrite(' bytes');
    SayEnd;
    Exit;
  end;
  Device^.LmacErrorTable := Info.LmacErrorTable;
  Device^.UmacErrorTable := Info.UmacErrorTable;
  Device^.SkuId[0] := Info.SkuId[0];
  Device^.SkuId[1] := Info.SkuId[1];
  Device^.SkuId[2] := Info.SkuId[2];
  Say(Device, 'firmware alive, status 0x');
  DebugWriteHex(Info.Status, 4);
  DebugWrite(', ');
  DebugWriteDecimal(Device^.Transport.ResponseLength);
  DebugWrite(' bytes, error tables 0x');
  DebugWriteHex(Device^.LmacErrorTable, 8);
  DebugWrite(' / 0x');
  DebugWriteHex(Device^.UmacErrorTable, 8);
  DebugWrite(', SKU ');
  DebugWriteHex(Device^.SkuId[0], 8);
  DebugWrite(' ');
  DebugWriteHex(Device^.SkuId[1], 8);
  DebugWrite(' ');
  DebugWriteHex(Device^.SkuId[2], 8);
  DebugWrite(', receive ring restocked ');
  DebugWriteDecimal(Device^.Transport.RestockCount);
  DebugWrite(' time(s)');
  SayEnd;
  Result := Info.Status = AliveStatusOk;
end;

{ fw/pnvm.c iwl_pnvm_load: with a SKU id in ALIVE the firmware waits for
  the ISR6 PNVM doorbell whether or not there is a PNVM for it (it then
  runs on its defaults), and answers PNVM_INIT_COMPLETE. }
function LoadPnvmFile(Device: PIntelDevice): Boolean;
var
  Pnvm: TPnvmImage;
  Loaded: Boolean;
begin
  Result := True;
  Loaded := False;
  FillChar(Pnvm, SizeOf(Pnvm), 0);
  if (Device^.SkuId[0] = 0) and (Device^.SkuId[1] = 0) and (Device^.SkuId[2] = 0) then
    Exit;
  if Device^.PnvmData = nil then
    Report(Device, 'no .pnvm file; the radio runs without its platform tables (it may not scan)')
  else if not ParsePnvmFile(Device^.PnvmData, Device^.PnvmSize, Device^.SkuId, Device^.Transport.MacType,
    Device^.Transport.RadioType, Pnvm) then
    Report(Device, 'the .pnvm file has no section for this SKU and radio')
  else if not LoadPnvm(@Device^.Transport, Pnvm, HasCapability(Device^.Image^, CapabilityFragmentedPnvm)) then
  begin
    Report(Device, 'the PNVM could not be placed in DMA memory');
    Exit(False);
  end
  else
    Loaded := True;
  ArmWait(@Device^.Transport, GroupRegulatory, CommandPnvmInitComplete);
  WritePrph(@Device^.Transport, PrphDoorbellToIsr6 + UmacPrphOffset, Isr6Pnvm);
  if not WaitArmed(@Device^.Transport, PnvmTimeoutMilliseconds) then
  begin
    Report(Device, 'the firmware did not confirm the PNVM (PNVM_INIT_COMPLETE)');
    DumpFirmwareError(@Device^.Transport, Device^.LmacErrorTable, Device^.UmacErrorTable);
    Exit(False);
  end;
  if not Loaded then
  begin
    Report(Device, 'the firmware runs without a PNVM (PNVM_INIT_COMPLETE received)');
    Exit;
  end;
  Say(Device, 'PNVM loaded, ');
  DebugWriteDecimal(Pnvm.ChunkCount);
  DebugWrite(' chunks, version 0x');
  DebugWriteHex(Pnvm.Version, 8);
  SayEnd;
end;

function ReadNvm(Device: PIntelDevice): Boolean;
var
  Buffer: TCommandBuffer;
  Summary: TNvmSummary;
begin
  Result := False;
  if not Send(Device, GroupRegulatory, CommandNvmGetInfo, Buffer, EncodeZeroLong(@Buffer[0])) then
    Exit;
  if not ParseNvmInfo(@Device^.Transport.Response[0], Device^.Transport.ResponseLength, Device^.Options, Summary,
    Device^.Capabilities) then
  begin
    Report(Device, 'NVM_GET_INFO gave no usable channel');
    Exit;
  end;
  Device^.SkuFlags := Summary.SkuFlags;
  Device^.LarEnabled := Summary.LarEnabled;
  Device^.TxChains := Summary.TxChains and $F;
  Device^.RxChains := Summary.RxChains and $F;
  if Device^.TxChains = 0 then
    Device^.TxChains := 3;
  if Device^.RxChains = 0 then
    Device^.RxChains := 3;
  { iwl_mvm_start_post_nvm toggles the management antenna once (from
    index 0), for the life of the driver. }
  if not Device^.AntennasChosen then
  begin
    Device^.ManagementAntenna := NextAntenna(Byte(Device^.TxChains), 0);
    Device^.AntennasChosen := True;
  end;
  Say(Device, 'NVM version 0x');
  DebugWriteHex(Summary.NvmVersion, 4);
  DebugWrite(', SKU 0x');
  DebugWriteHex(Summary.SkuFlags, 4);
  DebugWrite(', antennas tx ');
  DebugWriteHex(Device^.TxChains, 1);
  DebugWrite(' rx ');
  DebugWriteHex(Device^.RxChains, 1);
  DebugWrite(', channels ');
  DebugWriteDecimal(Device^.Capabilities.Bands[0].ChannelCount);
  DebugWrite(' + ');
  DebugWriteDecimal(Device^.Capabilities.Bands[1].ChannelCount);
  DebugWrite(' + ');
  DebugWriteDecimal(Device^.Capabilities.Bands[2].ChannelCount);
  if Summary.LarEnabled then
    DebugWrite(', location-aware regulatory');
  SayEnd;
  Result := True;
end;

{ iwl_get_shared_mem_conf: the query right after the firmware is up
  (the system group's with EXTEND_SHARED_MEM_CFG, else the legacy
  SHARED_MEM_CFG). }
procedure ReadSharedMemory(Device: PIntelDevice);
var
  Sent: Boolean;
begin
  if HasCapability(Device^.Image^, CapabilityExtendSharedMemory) then
    Sent := SendWithoutData(Device, GroupSystem, CommandSharedMemoryConfig)
  else
    Sent := SendWithoutData(Device, GroupLong, CommandSharedMemoryConfigLegacy);
  if not Sent or not DecodeSharedMemory(@Device^.Transport.Response[0], Device^.Transport.ResponseLength,
    Device^.SharedMemory) then
    Report(Device, 'the shared memory configuration (SHARED_MEM_CFG) was not read');
end;

{ The rate_n_flags format (mvm/ops.c): 2 when TX_CMD v8, TLC update v3,
  RX MPDU v4 and TX response v6 say so, 3 from TX_CMD v11, TLC v4, RX
  MPDU v6 and TX response v9; else 1. }
function RateFormatOf(const Image: TFirmwareImage): Integer;
begin
  Result := 1;
  if (CommandVersion(Image, GroupLong, CommandTransmit, 0) >= 8) and
    (NotificationVersion(Image, GroupDataPath, CommandTlcUpdateNotification, 0) >= 3) then
    Result := 2;
  if (CommandVersion(Image, GroupLong, CommandTransmit, 0) >= 11) and
    (NotificationVersion(Image, GroupDataPath, CommandTlcUpdateNotification, 0) >= 4) then
    Result := 3;
end;

{ iwl_mvm_up's order after the firmware is alive (the unified image:
  no PHY database, no PHY_CONFIGURATION; one receive queue: no
  RFH_QUEUE_CONFIG nor RSS_CONFIG; SMART_FIFO_OFFLOAD: no SF_CFG; the
  new station API: no auxiliary station; SET_LTR_GEN2: no LTR_CONFIG;
  no CTDP). }
function Configure(Device: PIntelDevice): Boolean;
var
  Buffer: TCommandBuffer;
  Image: PFirmwareImage;
begin
  Result := False;
  Image := Device^.Image;
  Device^.RateVersion := RateFormatOf(Image^);
  Device^.LastFirmwareStart := UptimeMilliseconds;
  ReadSharedMemory(Device);
  if not Send(Device, GroupLong, CommandTxAntennaConfiguration, Buffer,
    EncodeTxAntennaConfiguration(@Buffer[0], Device^.TxChains)) then
    Exit;
  if not Send(Device, GroupLong, CommandBtConfig, Buffer, EncodeBtConfig(@Buffer[0],
    HasCapability(Image^, CapabilityBtMplut))) then
    Exit;
  if HasCapability(Image^, CapabilitySocLatency) then
    if not Send(Device, GroupSystem, CommandSocConfiguration, Buffer,
      EncodeSocConfiguration(@Buffer[0], not Device^.Model^.Integrated,
      Device^.Model^.LowLatencyCrystal and (CommandVersion(Image^, GroupLong, CommandScanRequest, 99) >= 2),
      Device^.Model^.LtrDelay, Device^.Model^.CrystalLatency)) then
      Exit;
  ReadPlatformPower(Device);
  SendLariConfiguration(Device);
  if HasCapability(Image^, CapabilityDqaSupport) then
    Send(Device, GroupDataPath, CommandDqaEnable, Buffer, EncodeZeroLong(@Buffer[0]));
  { iwl_mvm_is_tt_in_fw: the empty thresholds hand the CT-kill to the
    firmware; otherwise no transmit backoff. }
  if HasCapability(Image^, CapabilityCtKillByFirmware) and HasCapability(Image^, CapabilityTemperatureThresholds) then
    Send(Device, GroupPhyOperations, CommandTemperatureThresholds, Buffer, EncodeTemperatureThresholds(@Buffer[0]))
  else
    Send(Device, GroupLong, CommandThermalBackoff, Buffer, EncodeZeroLong(@Buffer[0]));
  if not HasCapability(Image^, CapabilitySetLtrGen2) then
    Report(Device, 'the firmware lacks SET_LTR_GEN2 (LTR_CONFIG is not sent)');
  if not Send(Device, GroupLong, CommandPowerTable, Buffer, EncodeDevicePower(@Buffer[0], Device^.PowerSaveAllowed)) then
    Exit;
  InitializeRegulatoryDomain(Device, Device^.BiosCountry[0], Device^.BiosCountry[1]);
  if HasCapability(Image^, CapabilityUmacScan) then
    if not Send(Device, GroupLong, CommandScanConfig, Buffer,
      EncodeScanConfig(@Buffer[0], Device^.TxChains, Device^.RxChains)) then
      Exit;
  SendPowerLimits(Device);
  { iwl_mvm_leds_sync: the radio LED (on while the radio is up). }
  if HasCapability(Image^, CapabilityLedCommand) then
    Send(Device, GroupLong, CommandLeds, Buffer, EncodeLeds(@Buffer[0], True));
  Result := True;
end;

{ A fresh (or stopped) firmware has none of a connection's objects. }
procedure ForgetConnectionState(Device: PIntelDevice);
begin
  FillChar(Device^.PairwiseKeyFlags, SizeOf(Device^.PairwiseKeyFlags), 0);
  FillChar(Device^.GroupKeyFlags, SizeOf(Device^.GroupKeyFlags), 0);
  Device^.SessionProtected := False;
  Device^.BeaconFilterOn := False;
  Device^.PeriodicStatistics := False;
  Device^.Leaving := False;
  Device^.LeaveStarted := False;
  Device^.VifAssociationId := 0;
  Device^.VifHeSupport := False;
  Device^.VifProtectedTwt := False;
end;

procedure InitializeIntelDevice(Device: PIntelDevice);
var
  Index: Integer;
begin
  InitializeEvent(Device^.BringUpDone, EventKindNotification, False);
  InitializeSpinLock(Device^.BlockAckLock);
  InitializeSpinLock(Device^.MulticastLock);
  for Index := 0 to High(Device^.TidBaid) do
    Device^.TidBaid[Index] := -1;
  for Index := 0 to High(Device^.BaidTid) do
    Device^.BaidTid[Index] := -1;
end;

function BringUpSteps(Device: PIntelDevice): Boolean; forward;

function BringUpFirmware(Device: PIntelDevice): Boolean;
begin
  Device^.BringingUp := True;
  ResetEvent(Device^.BringUpDone);
  Result := BringUpSteps(Device);
  Device^.BringingUp := False;
  SignalEvent(Device^.BringUpDone);
end;

function BringUpSteps(Device: PIntelDevice): Boolean;
var
  Buffer: TCommandBuffer;
  Transport: PIntelTransport;
begin
  Result := False;
  Transport := @Device^.Transport;
  Device^.Running := False;
  AnnounceRiskyStep(Device, 'starting the device (power, clocks, reset)');
  if not StartHardware(Transport, Device^.Address) then
    Exit;
  if not AllocateTransport(Transport) then
  begin
    Report(Device, 'not enough DMA memory for the rings');
    Exit;
  end;
  ArmWait(Transport, GroupLegacy, CommandAlive);
  AnnounceRiskyStep(Device, 'sending the firmware (the device starts reading memory)');
  if not StartFirmware(Transport, Device^.Image^) then
    Exit;
  Report(Device, 'firmware sent to the device (context info), waiting for ALIVE');
  if not WaitArmed(Transport, AliveTimeoutMilliseconds) then
  begin
    Report(Device, 'the firmware did not come alive');
    DumpBootFailure(Transport);
    StopDevice(Transport);
    Exit;
  end;
  if not ParseAlive(Device) then
  begin
    Report(Device, 'the firmware reported a bad ALIVE status');
    StopDevice(Transport);
    Exit;
  end;
  FirmwareAlive(Transport);
  Device^.MldApi := HasCapability(Device^.Image^, CapabilityMldApi);
  Device^.BandInReceive := HasApi(Device^.Image^, ApiBandInReceive);
  Device^.BindingAdded := False;
  if not LoadPnvmFile(Device) then
  begin
    StopDevice(Transport);
    Exit;
  end;
  ArmWait(Transport, GroupLegacy, CommandInitComplete);
  if not Send(Device, GroupSystem, CommandInitExtendedConfig, Buffer, EncodeInitExtendedConfig(@Buffer[0])) or
    not Send(Device, GroupRegulatory, CommandNvmAccessComplete, Buffer, EncodeZeroLong(@Buffer[0])) then
  begin
    Report(Device, 'the init configuration was refused');
    DumpFirmwareError(Transport, Device^.LmacErrorTable, Device^.UmacErrorTable);
    StopDevice(Transport);
    Exit;
  end;
  if not WaitArmed(Transport, InitTimeoutMilliseconds) then
  begin
    Report(Device, 'no INIT_COMPLETE from the firmware');
    DumpFirmwareError(Transport, Device^.LmacErrorTable, Device^.UmacErrorTable);
    StopDevice(Transport);
    Exit;
  end;
  if not ReadNvm(Device) or not Configure(Device) then
  begin
    Report(Device, 'the firmware refused its configuration');
    DumpFirmwareError(Transport, Device^.LmacErrorTable, Device^.UmacErrorTable);
    StopDevice(Transport);
    Exit;
  end;
  Device^.PhyAdded := False;
  Device^.MacAdded := False;
  Device^.LinkAdded := False;
  Device^.LinkActive := False;
  Device^.StationAdded := False;
  Device^.DataQueue.Active := False;
  Device^.ManagementQueue.Active := False;
  Device^.ScanRunning := False;
  Device^.ManagementProtection := False;
  ForgetConnectionState(Device);
  { A fresh firmware has none of the AP/P2P stations or MACs. }
  Device^.AuxiliaryAdded := False;
  Device^.AuxiliaryQueue.Active := False;
  Device^.P2pDeviceAdded := False;
  Device^.RemainOnChannelActive := False;
  Device^.Running := True;
  Device^.Failed := False;
  StartIntelWorker(Device);
  Report(Device, 'firmware running, ready to scan');
  Result := True;
end;

procedure ShutDownFirmware(Device: PIntelDevice);
begin
  EndBlockAckSessions(Device, False);
  Device^.Associated := False;
  Device^.Running := False;
  StopDevice(@Device^.Transport);
  Device^.DataQueue.Active := False;
  Device^.ManagementQueue.Active := False;
  Device^.PhyAdded := False;
  Device^.MacAdded := False;
  Device^.LinkAdded := False;
  Device^.LinkActive := False;
  Device^.StationAdded := False;
  Device^.ScanRunning := False;
  ForgetConnectionState(Device);
  Device^.AuxiliaryAdded := False;
  Device^.AuxiliaryQueue.Active := False;
  Device^.P2pDeviceAdded := False;
  Device^.RemainOnChannelActive := False;
end;

{ --- Scans --------------------------------------------------------------------- }

function PhyBandOf(Frequency: LongWord): Byte;
begin
  case FrequencyBand(Frequency) of
    Band5Gigahertz: Result := PhyBand5;
    Band6Gigahertz: Result := PhyBand6;
  else
    Result := PhyBand24;
  end;
end;

procedure PutRates(var Scan: TScanParameters; Band: Integer; const Rates: array of Byte; Split: Boolean);
var
  Count, Index, Position: Integer;
begin
  Count := Length(Rates);
  Position := 0;
  if Split and (Count > 8) then
  begin
    Scan.BandData[Band, 0] := 1;
    Scan.BandData[Band, 1] := 8;
    for Index := 0 to 7 do
      Scan.BandData[Band, 2 + Index] := Rates[Index];
    Position := 10;
    Scan.BandData[Band, Position] := 50;
    Scan.BandData[Band, Position + 1] := Count - 8;
    for Index := 8 to Count - 1 do
      Scan.BandData[Band, Position + 2 + Index - 8] := Rates[Index];
    Scan.BandDataLength[Band] := Position + 2 + Count - 8;
    Exit;
  end;
  Scan.BandData[Band, 0] := 1;
  Scan.BandData[Band, 1] := Count;
  for Index := 0 to Count - 1 do
    Scan.BandData[Band, 2 + Index] := Rates[Index];
  Scan.BandDataLength[Band] := 2 + Count;
end;

{ The NVM's (or the MCC answer's) flags of the channel at Frequency;
  False if the adapter does not have it. }
function FindChannel(Device: PIntelDevice; Frequency: LongWord; out Flags: Byte): Boolean;
var
  BandNumber, Index: Integer;
begin
  Result := False;
  Flags := 0;
  BandNumber := BandIndex(FrequencyBand(Frequency));
  if BandNumber < 0 then
    Exit;
  for Index := 0 to Device^.Capabilities.Bands[BandNumber].ChannelCount - 1 do
    if Device^.Capabilities.Bands[BandNumber].Frequencies[Index] = Frequency then
    begin
      Flags := Device^.Capabilities.Bands[BandNumber].ChannelFlags[Index];
      Exit(True);
    end;
end;

{ A scan asked for before the firmware is up (the adapter is registered
  at once, the firmware comes after the volumes are mounted) waits for
  the bring-up instead of failing. }
function WaitForBringUp(Device: PIntelDevice): Boolean;
begin
  if not Device^.Running and not Device^.Failed and (Device^.BringingUp or (Device^.FirmwareData = nil)) then
  begin
    Report(Device, 'a scan waits for the firmware to come up');
    WaitForEventWithOptions(Device^.BringUpDone, ScanBringUpWaitMilliseconds, False);
  end;
  Result := Device^.Running;
end;

function ScanSendLogged(Device: PIntelDevice): Boolean;
begin
  Result := (Device^.ScansSent <= 16) or (Device^.ScansSent mod 25 = 0);
end;

function SendScan(Device: PIntelDevice; var Scan: TScanParameters): Boolean;
var
  Buffer: TCommandBuffer;
begin
  Result := False;
  Inc(Device^.ScanUid);
  if Device^.ScanUid = 0 then
    Device^.ScanUid := 1;
  Scan.Uid := Device^.ScanUid;
  Inc(Device^.ScansSent);
  ResetScanStatistics(Device^.ScanStatistics);
  if not Send(Device, GroupLong, CommandScanRequest, Buffer, EncodeScanRequest(@Buffer[0], Scan)) then
  begin
    Say(Device, 'the scan request (SCAN_REQ_UMAC) got no answer');
    SayEnd;
    Exit;
  end;
  if StatusOf(Device) <> 0 then
  begin
    Say(Device, 'the scan request was refused, status ');
    DebugWriteDecimal(StatusOf(Device));
    SayEnd;
    Exit;
  end;
  if ScanSendLogged(Device) then
  begin
    Say(Device, 'scan ');
    DebugWriteDecimal(Scan.Uid);
    DebugWrite(' accepted (SCAN_REQ_UMAC v');
    DebugWriteDecimal(Scan.Version);
    DebugWrite('): ');
    DebugWriteDecimal(Scan.ChannelCount);
    DebugWrite(' channels');
    if Scan.SixGhz then
      DebugWrite(' of 6 GHz');
    if Scan.PassiveSixGhzScan then
      DebugWrite(', listening on 6 GHz');
    DebugWrite(', ');
    DebugWriteDecimal(Scan.SsidCount);
    DebugWrite(' SSIDs');
    SayEnd;
  end;
  Result := True;
end;

function SendPendingSixGhzScan(Device: PIntelDevice): Boolean;
begin
  Result := False;
  if not Device^.SixGhzPending then
    Exit;
  Device^.SixGhzPending := False;
  if not Device^.Running then
    Exit;
  Result := SendScan(Device, Device^.SixGhzScan);
  if Result then
    Device^.ScanRunning := True;
end;

{ What every part of a scan shares: the probe request template and its
  elements, the dwell. }
procedure PrepareScan(Device: PIntelDevice; const Request: TWirelessScanRequest; out Scan: TScanParameters);
var
  Index: Integer;
begin
  FillChar(Scan, SizeOf(Scan), 0);
  Scan.Associated := Request.Associated;
  { _iwl_mvm_get_scan_type: an access point always WILD, otherwise WILD
    with a channel in use and UNASSOC without (no traffic load is
    measured here: never MILD nor FRAGMENTED). }
  Scan.ChannelInUse := Device^.PhyAdded or (Device^.Mode = WirelessModeAccessPoint);
  Scan.AdaptiveDwell := HasApi(Device^.Image^, ApiAdaptiveDwell);
  { iwl_mvm_scan_umac_chan_flags_v2: EBS when the firmware has it, the
    last one did not fail and the interface is not an access point. }
  Scan.ChannelParameterFlags := ScanChannelFlagEnableChannelOrder;
  if ((Device^.Image^.UcodeFlags and UcodeFlagEbsSupport) <> 0) and not Device^.EbsFailed and
    (Device^.Mode <> WirelessModeAccessPoint) then
    Scan.ChannelParameterFlags := Scan.ChannelParameterFlags or ScanChannelFlagEbs or ScanChannelFlagEbsAccurate or
      ScanChannelFlagCacheAdd;
  Scan.Version := CommandVersion(Device^.Image^, GroupLong, CommandScanRequest, 17);
  { iwl_scan_build_ssids takes cfg80211's SSIDs (the named ones, the
    broadcast one last) from the last: the broadcast SSID first, then
    the named ones backwards. }
  Scan.SsidCount := 1;
  for Index := Request.SsidCount - 1 downto 0 do
    if Scan.SsidCount < 20 then
    begin
      Scan.SsidLengths[Scan.SsidCount] := Request.SsidLengths[Index];
      Move(Request.Ssids[Index, 0], Scan.Ssids[Scan.SsidCount, 0], Request.SsidLengths[Index]);
      Inc(Scan.SsidCount);
    end;
  Scan.ProbeHeader[0] := $40;
  FillChar(Scan.ProbeHeader[4], 6, $FF);
  Move(Device^.Address[0], Scan.ProbeHeader[10], 6);
  FillChar(Scan.ProbeHeader[16], 6, $FF);
  PutRates(Scan, 0, [$82, $84, $8B, $96, $0C, $12, $18, $24, $30, $48, $60, $6C], True);
  PutRates(Scan, 1, [$8C, $12, $98, $24, $B0, $48, $60, $6C], False);
  PutRates(Scan, 2, [$8C, $12, $98, $24, $B0, $48, $60, $6C], False);
  Scan.CommonDataLength := Request.ProbeElementsLength;
  if Scan.CommonDataLength > 256 then
    Scan.CommonDataLength := 256;
  Move(Request.ProbeElements[0], Scan.CommonData[0], Scan.CommonDataLength);
end;

{ iwl_mvm_scan_6ghz_passive_scan: with no 6 GHz channel allowed (the
  firmware's rules have not opened any yet), now and then a scan also
  listens on the preferred 6 GHz channels so the firmware can learn
  from what it hears that it may use them: a station's scan of at least
  4 channels with the broadcast SSID, either not associated and 3000 s
  after the last one, or within 60 s of the firmware's start. }
function WantPassiveSixGhzScan(Device: PIntelDevice; const Scan: TScanParameters): Boolean;
var
  Now: QWord;
  Expired, AfterStart: Boolean;
begin
  Result := False;
  if Device^.Options.No6Ghz or not HasCapability(Device^.Image^, CapabilityPassive6GhzScan) or
    (Device^.Mode <> WirelessModeStation) or (Device^.Capabilities.Bands[2].ChannelCount > 0) or
    (Scan.ChannelCount < 4) then
    Exit;
  Now := UptimeMilliseconds;
  Expired := (Device^.LastPassiveSixGhzScan = 0) or (Now - Device^.LastPassiveSixGhzScan >= PassiveSixGhzScanInterval);
  AfterStart := Now - Device^.LastFirmwareStart < PassiveSixGhzScanAfterStart;
  Result := (not Scan.Associated and Expired) or AfterStart;
end;

procedure AddPassiveSixGhzChannels(var Scan: TScanParameters);
var
  Channel: Integer;
begin
  Channel := 5;
  while (Channel <= 233) and (Scan.ChannelCount < Length(Scan.Channels)) do
  begin
    Scan.Channels[Scan.ChannelCount].Channel := Channel;
    Scan.Channels[Scan.ChannelCount].Band := PhyBand6;
    { Only the band: the firmware decides from what it learns. }
    Scan.Channels[Scan.ChannelCount].SixGhzFlags := 0;
    Scan.Channels[Scan.ChannelCount].Psd := PsdReserved;
    Inc(Scan.ChannelCount);
    Inc(Channel, 16);
  end;
end;

function IntelStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Device: PIntelDevice;
  Regular: ^TScanParameters;
  SixGhzChannels: array[0..MaximumScanChannels - 1] of Byte;
  SixGhzCount: Integer;
  Index: Integer;
  ChannelFlags: Byte;
  HasSixGhz: Boolean;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not WaitForBringUp(Device) then
  begin
    if Device^.ScansSent <= 16 then
      Report(Device, 'no scan: the firmware is not running');
    Exit;
  end;
  if Device^.ScanRunning then
  begin
    if Device^.ScansSent <= 16 then
      Report(Device, 'no scan: the firmware has not ended the last one');
    Exit;
  end;
  Device^.SixGhzPending := False;
  Regular := @Device^.RegularScan;
  PrepareScan(Device, Request, Regular^);
  SixGhzCount := 0;
  for Index := 0 to Request.ChannelCount - 1 do
  begin
    { The request may have been built from the channels the adapter was
      registered with, before the NVM: only the NVM's own are scanned. }
    if not FindChannel(Device, Request.Frequencies[Index], ChannelFlags) then
      Continue;
    if FrequencyBand(Request.Frequencies[Index]) = Band6Gigahertz then
    begin
      SixGhzChannels[SixGhzCount] := FrequencyToChannel(Request.Frequencies[Index]);
      Inc(SixGhzCount);
      Continue;
    end;
    if Regular^.ChannelCount >= Length(Regular^.Channels) then
      Continue;
    Regular^.Channels[Regular^.ChannelCount].Channel := FrequencyToChannel(Request.Frequencies[Index]);
    Regular^.Channels[Regular^.ChannelCount].Band := PhyBandOf(Request.Frequencies[Index]);
    Regular^.Channels[Regular^.ChannelCount].Passive := Request.Passive[Index] or
      ((ChannelFlags and BandChannelPassive) <> 0);
    Inc(Regular^.ChannelCount);
  end;
  if WantPassiveSixGhzScan(Device, Regular^) then
  begin
    Regular^.PassiveSixGhzScan := True;
    AddPassiveSixGhzChannels(Regular^);
    Device^.LastPassiveSixGhzScan := UptimeMilliseconds;
    Report(Device, 'this scan also listens on 6 GHz (no 6 GHz channel is allowed yet)');
  end;
  { The 6 GHz part, after the rest (as cfg80211 splits it). }
  HasSixGhz := False;
  if SixGhzCount > 0 then
  begin
    PrepareScan(Device, Request, Device^.SixGhzScan);
    Device^.SixGhzScan.DontToggleAntenna := HasCapability(Device^.Image^, CapabilityScanDontToggleAntenna);
    { Never fragmented: iwlwifi's scan type is FRAGMENTED only under a
      high traffic load or low latency, neither measured here. }
    HasSixGhz := PlanSixGhzScan(Device^.SixGhzScan, SixGhzChannels, SixGhzCount, Request,
      HasCapability(Device^.Image^, CapabilityHidden6GhzScan), False);
  end;
  if (Regular^.ChannelCount = 0) and not HasSixGhz then
  begin
    Report(Device, 'none of the channels asked for is in the NVM; no scan');
    Exit;
  end;
  if Regular^.ChannelCount = 0 then
    Result := SendScan(Device, Device^.SixGhzScan)
  else
  begin
    Result := SendScan(Device, Regular^);
    Device^.SixGhzPending := Result and HasSixGhz;
  end;
  Device^.ScanRunning := Result;
end;

procedure IntelStopScan(Context: Pointer);
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
begin
  Device := PIntelDevice(Context);
  Device^.SixGhzPending := False;
  if not Device^.Running or not Device^.ScanRunning then
    Exit;
  Send(Device, GroupLong, CommandScanAbort, Buffer, EncodeScanAbort(@Buffer[0], Device^.ScanUid));
  { The layer counts the scan as ended (it gave up on it, or it was
    told to stop): a firmware that never says so must not keep every
    later scan out. Its late notification is for an old uid. }
  Device^.ScanRunning := False;
end;

{ --- Joining ------------------------------------------------------------------ }

function AddQueue(Device: PIntelDevice; Queue: PTransmitQueue; Tid: Byte; Size: Integer): Boolean;
var
  Buffer: TCommandBuffer;
  Code: LongWord;
  Length: Integer;
  QueueId: Word;
begin
  Result := False;
  if not AllocateTransmitQueue(@Device^.Transport, Queue, Size) then
    Exit;
  FillMemory(Queue^.Ring.Address, Size * TfdBytes, 0);
  FillMemory(Queue^.ByteCounts.Address, ByteCountEntries * 2, 0);
  Code := QueueSizeCode(Size);
  { SCD_QUEUE_CONFIG v3 with the MLD interface; before it, the gen2
    transport's SCD_QUEUE_CFG (iwl_tx_queue_cfg_cmd). Both answer with
    the queue's number and write pointer at the same places. }
  if Device^.MldApi then
    Result := Send(Device, GroupDataPath, CommandScdQueueConfig, Buffer,
      EncodeQueueAdd(@Buffer[0], 1 shl AccessPointStationId, Tid, Code, Queue^.ByteCounts.DeviceAddress,
      Queue^.Ring.DeviceAddress))
  else
  begin
    Length := EncodeTxQueueConfig(@Buffer[0], AccessPointStationId, Tid, Code, Queue^.ByteCounts.DeviceAddress,
      Queue^.Ring.DeviceAddress);
    Result := Send(Device, GroupLong, CommandScdQueueConfigLegacy, Buffer, Length);
  end;
  if not Result or not DecodeQueueResponse(@Device^.Transport.Response[0], Device^.Transport.ResponseLength,
    QueueId, Queue^.WritePointer) then
    Exit(False);
  Queue^.Id := QueueId;
  Queue^.ReadPointer := Queue^.WritePointer;
  Queue^.Active := True;
  Result := True;
end;

{ The station's management TID queue, at the station's addition
  (iwl_mvm_tvqm_enable_txq for IWL_MAX_TID_COUNT). }
function AddTransmitQueues(Device: PIntelDevice): Boolean;
begin
  Result := AddQueue(Device, @Device^.ManagementQueue, ManagementTid, ManagementTidQueueSize);
  if not Result then
    Report(Device, 'the firmware gave no management queue');
end;

{ The data TID's queue, which iwlwifi allocates with the first data
  frame - after the association, when the access point's HE is known
  (iwl_mvm_get_queue_size: 1024 entries with HE, else 256). }
function AddDataQueue(Device: PIntelDevice): Boolean;
begin
  if Device^.DataQueue.Active then
    Exit(True);
  Result := AddQueue(Device, @Device^.DataQueue, DataTid, StationQueueSize(Device^.Peer.HeSupported));
  if not Result then
    Report(Device, 'the firmware gave no data queue');
end;

procedure RemoveQueue(Device: PIntelDevice; Queue: PTransmitQueue; Tid: Byte);
var
  Buffer: TCommandBuffer;
begin
  if not Queue^.Active then
    Exit;
  Queue^.Active := False;
  { Before the MLD interface the queues go with the station. }
  if Device^.MldApi then
    Send(Device, GroupDataPath, CommandScdQueueConfig, Buffer,
      EncodeQueueRemove(@Buffer[0], 1 shl AccessPointStationId, Tid));
end;

procedure RemoveTransmitQueues(Device: PIntelDevice);
begin
  RemoveQueue(Device, @Device^.DataQueue, DataTid);
  RemoveQueue(Device, @Device^.ManagementQueue, ManagementTid);
end;

function SendCommandBuffer(Device: PIntelDevice; Group, Command: Byte; const Buffer: TCommandBuffer;
  Length: Integer): Boolean;
begin
  Result := Send(Device, Group, Command, Buffer, Length);
end;

function SendPhyContext(Device: PIntelDevice; Action: LongWord; Frequency, ChannelWidth,
  CenterFrequency: LongWord): Boolean;
var
  Buffer: TCommandBuffer;
  Width, Position: Byte;
begin
  if (ChannelWidth <= 20) or (CenterFrequency = 0) then
  begin
    Width := PhyChannelMode20;
    Position := 0;
  end
  else
  begin
    Width := PhyChannelWidth(ChannelWidth);
    Position := ControlPosition(Frequency, CenterFrequency);
  end;
  if CommandVersion(Device^.Image^, GroupLong, CommandPhyContext, 1) >= 4 then
  begin
    Result := Send(Device, GroupLong, CommandPhyContext, Buffer, EncodePhyContext(@Buffer[0], Action,
      FrequencyToChannel(Frequency), PhyBandOf(Frequency), Width, Position));
    { RLC_CONFIG v2 sets the receive chains apart (iwl_mvm_phy_send_rlc);
      from v3 the firmware does it. }
    if Result and (Action <> ActionRemove) and
      RlcConfigWanted(CommandVersion(Device^.Image^, GroupDataPath, CommandRlcConfig, 0)) then
      Send(Device, GroupDataPath, CommandRlcConfig, Buffer, EncodeRlcConfig(@Buffer[0], OurPhyId, Device^.RxChains));
  end
  else
    Result := Send(Device, GroupLong, CommandPhyContext, Buffer, EncodePhyContextV1(@Buffer[0], Action,
      FrequencyToChannel(Frequency), PhyBandOf(Frequency), Width, Position, Device^.TxChains, Device^.RxChains));
  if Result and (Action <> ActionRemove) then
    Device^.PhyFrequency := Frequency;
end;

const
  JoinLogPerJoin = 13;
  JoinLogMost = 260;
  LeaveLogPerLeave = 48;
  LeaveLogMost = 480;

{ A "join:" or "leave:" line may be written (their rate limits). }
function TakeLogLine(Device: PIntelDevice; Leave: Boolean): Boolean;
begin
  if Leave then
  begin
    Result := (Device^.LeaveLogLines < LeaveLogPerLeave) and (Device^.LeaveLogTotal < LeaveLogMost);
    if Result then
    begin
      Inc(Device^.LeaveLogLines);
      Inc(Device^.LeaveLogTotal);
    end;
  end
  else
  begin
    Result := (Device^.JoinLogLines < JoinLogPerJoin) and (Device^.JoinLogTotal < JoinLogMost);
    if Result then
    begin
      Inc(Device^.JoinLogLines);
      Inc(Device^.JoinLogTotal);
    end;
  end;
end;

{ One line per join or leave command before it is sent (no I/O while the
  line is open): what and the LINK fields the firmware checks. }
procedure LogLinkCommand(Device: PIntelDevice; Leave: Boolean; Name: PChar; const Link: TLinkParameters;
  HasLink: Boolean);
begin
  if not TakeLogLine(Device, Leave) then
    Exit;
  if Leave then
    Say(Device, 'leave: ')
  else
    Say(Device, 'join: ');
  DebugWrite(Name);
  if HasLink then
  begin
    DebugWrite(' (action ');
    DebugWriteDecimal(Link.Action);
    DebugWrite(', modify_mask 0x');
    DebugWriteHex(Link.ModifyMask, 2);
    DebugWrite(', active ');
    DebugWriteDecimal(Ord(Link.Active));
    DebugWrite(', phy ');
    if Link.PhyAttached and (Link.Action = ActionModify) then
      DebugWriteDecimal(OurPhyId)
    else
      DebugWrite('none');
    DebugWrite(', flags 0x');
    DebugWriteHex(Link.Flags, 2);
    DebugWrite(')');
  end;
  SayEnd;
end;

procedure LogJoinCommand(Device: PIntelDevice; Name: PChar; const Link: TLinkParameters; HasLink: Boolean);
begin
  LogLinkCommand(Device, False, Name, Link, HasLink);
end;

{ A "leave:" line: the step and, with a label, one value. }
procedure LogLeave(Device: PIntelDevice; Name: PChar; Labelled: PChar; Value: LongWord);
begin
  if not TakeLogLine(Device, True) then
    Exit;
  Say(Device, 'leave: ');
  DebugWrite(Name);
  if Labelled <> nil then
  begin
    DebugWrite(' (');
    DebugWrite(Labelled);
    DebugWrite(' 0x');
    DebugWriteHex(Value, 2);
    DebugWrite(')');
  end;
  SayEnd;
end;

function SendLink(Device: PIntelDevice; Name: PChar; const Link: TLinkParameters; Leave: Boolean = False): Boolean;
var
  Buffer: TCommandBuffer;
begin
  LogLinkCommand(Device, Leave, Name, Link, True);
  Result := Send(Device, GroupMacConfiguration, CommandLinkConfig, Buffer, EncodeLinkConfig(@Buffer[0], Link));
  if Result and ((Link.ModifyMask and LinkModifyActive) <> 0) then
    Device^.LinkActive := Link.Active;
end;

function OwnRadioOf(Device: PIntelDevice): TOwnRadio;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.TwoGigahertz := Device^.Band = Band24Gigahertz;
  Result.SixGigahertz := Device^.Band = Band6Gigahertz;
  Result.TxChains := Byte(Device^.TxChains);
  Result.RxChains := Byte(Device^.RxChains);
end;

procedure StationFeaturesOf(Device: PIntelDevice; out Features: TStationFeatures);
begin
  Features.ChecksumOffload := HasCapability(Device^.Image^, CapabilityChecksumSupport);
  Features.ExpectManagementProtection := HasCapability(Device^.Image^, CapabilityExpectManagementProtection);
  Features.CoexHighPriority := HasCapability(Device^.Image^, CapabilityCoexHighPriority);
  Features.ProtectedTwt := HasCapability(Device^.Image^, CapabilityProtectedTwt);
end;

{ The link as mac80211's bss_conf has it: before the association the
  non-QoS ACs (ieee80211_set_wmm_default for a station interface), no
  short preamble or slot, the ACK rates of the basic rates; after it
  the access point's values. }
procedure StationLinkSettingsAt(Device: PIntelDevice; Associated: Boolean; out Settings: TLinkSettings);
var
  Ac: Integer;
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Move(Device^.Address[0], Settings.Address[0], 6);
  Settings.TwoGigahertz := Device^.Band = Band24Gigahertz;
  Settings.Ht := Device^.HtChannel;
  Settings.BeaconInterval := Device^.BeaconInterval;
  Settings.DtimPeriod := Device^.DtimPeriod;
  Settings.EdcaValid := True;
  { mac80211 sets the basic rates before the channel
    (ieee80211_prep_connection), so already for the join's links. }
  AckRates(Device^.BasicHardwareRates, Settings.CckRates, Settings.OfdmRates);
  if not Associated then
  begin
    { The DTIM period comes with the association
      (ieee80211_assoc_success): dtim_interval 0 until then (and again
      after it, ieee80211_set_disassoc). }
    Settings.DtimPeriod := 0;
    DefaultEdca(False, False, Settings.Edca);
    Exit;
  end;
  for Ac := 0 to 3 do
    Settings.Edca[Ac] := Device^.Peer.Edca[Ac];
  Settings.Qos := Device^.Peer.Qos;
  Settings.He := Device^.Peer.HeSupported;
  Settings.ShortPreamble := Device^.Peer.ShortPreamble;
  Settings.ShortSlot := Device^.Peer.ShortSlot;
  Settings.ProtectionFlags := ProtectionFlags(Device^.Peer, Device^.PhyWidth);
  Settings.Peer := @Device^.Peer;
  if Settings.He then
  begin
    Settings.BssColor := (Device^.Peer.HeOperationParameters shr 24) and $3F;
    Settings.BssColorEnabled := (Device^.Peer.HeOperationParameters and $80000000) = 0;
  end;
end;

procedure StationLinkSettings(Device: PIntelDevice; out Settings: TLinkSettings);
begin
  StationLinkSettingsAt(Device, Device^.Associated, Settings);
end;

{ The link while mac80211 tells the disassociation: the access point's
  ACs, beacon interval and DTIM period still, QoS off, short preamble,
  short slot and CTS protection reset (ieee80211_reset_erp_info), and no
  HE part (not associated). }
procedure DisassociatingLinkSettings(Device: PIntelDevice; out Settings: TLinkSettings);
begin
  StationLinkSettingsAt(Device, True, Settings);
  Settings.Qos := False;
  Settings.ShortPreamble := False;
  Settings.ShortSlot := False;
  Settings.ProtectionFlags := Settings.ProtectionFlags and not LinkProtectionTgg;
  Settings.He := False;
  Settings.Peer := nil;
  Settings.BssColor := 0;
  Settings.BssColorEnabled := False;
end;

{ TLC_MNG_CONFIG as iwl_mvm_rs_fw_rate_init sends it for the stage (v4,
  or the v3 struct, 4 bytes shorter before v3). Before the MLD
  interface HE would also need STA_HE_CTXT, not sent: VHT at most. }
procedure SendRateScaling(Device: PIntelDevice; Stage: TStationStage);
var
  Buffer: TCommandBuffer;
  Features: TStationFeatures;
  Tlc: TTlcValues;
  Peer: TPeerCapabilities;
  Version: Integer;
begin
  StationFeaturesOf(Device, Features);
  Peer := Device^.Peer;
  if not Device^.MldApi then
    Peer.HeSupported := False;
  BuildTlc(Peer, OwnRadioOf(Device), Stage, Device^.SupportedHardwareRates, Features, Tlc);
  if TakeLogLine(Device, Device^.Leaving) then
  begin
    if Device^.Leaving then
      Say(Device, 'leave: TLC_MNG_CONFIG (width ')
    else
      Say(Device, 'join: TLC_MNG_CONFIG (width ');
    DebugWriteDecimal(Tlc.MaximumWidth);
    DebugWrite(', mode ');
    DebugWriteDecimal(Tlc.Mode);
    DebugWrite(', flags 0x');
    DebugWriteHex(Tlc.Flags, 2);
    DebugWrite(', legacy 0x');
    DebugWriteHex(Tlc.NonHtRates, 4);
    DebugWrite(', MCS 0x');
    DebugWriteHex(Tlc.HtRates[0, 0], 4);
    DebugWrite('/0x');
    DebugWriteHex(Tlc.HtRates[1, 0], 4);
    DebugWrite(', MPDU ');
    DebugWriteDecimal(Tlc.MaximumMpdu);
    DebugWrite(')');
    SayEnd;
  end;
  Version := CommandVersion(Device^.Image^, GroupDataPath, CommandTlcConfig, 0);
  if Version = 4 then
    Send(Device, GroupDataPath, CommandTlcConfig, Buffer, EncodeTlcConfig(@Buffer[0], AccessPointStationId, Tlc))
  else if Version < 4 then
    Send(Device, GroupDataPath, CommandTlcConfig, Buffer, EncodeTlcConfigV3(@Buffer[0], Version,
      AccessPointStationId, Tlc));
end;

{ STA_CONFIG for the access point's station (iwl_mvm_mld_cfg_sta). }
function SendStationConfig(Device: PIntelDevice; Stage: TStationStage): Boolean;
var
  Buffer: TCommandBuffer;
  Features: TStationFeatures;
  Station: TStationValues;
begin
  StationFeaturesOf(Device, Features);
  BuildStation(Device^.Peer, Stage, Device^.AssociationId, Device^.ManagementProtection, Features, Station);
  Result := Send(Device, GroupMacConfiguration, CommandStaConfig, Buffer, EncodeStaConfig(@Buffer[0],
    Device^.Bssid, Station));
end;

{ MAC_PM_POWER_TABLE (iwl_mvm_power_build_cmd): power save unless
  disabled; power management once authorized with power save wanted. }
procedure SendMacPower(Device: PIntelDevice);
var
  Buffer: TCommandBuffer;
  Power: TMacPowerValues;
begin
  { vif->cfg.ps: off from the start of a disassociation. }
  BuildMacPower(Device^.PowerSaveAllowed, Device^.Authorized and Device^.PowerSave and not Device^.Leaving, False,
    Device^.DtimPeriod, Device^.BeaconInterval, Power);
  Send(Device, GroupLong, CommandMacPowerTable, Buffer, EncodeMacPower(@Buffer[0], Power));
end;

{ Beacon filtering, with beacon abort as power management is. }
procedure SendBeaconFilter(Device: PIntelDevice; Enable: Boolean);
var
  Buffer: TCommandBuffer;
begin
  if Send(Device, GroupLong, CommandBeaconFiltering, Buffer, EncodeBeaconFiltering(@Buffer[0], Enable,
    Device^.Authorized and Device^.PowerSave and not Device^.Leaving)) then
    Device^.BeaconFilterOn := Enable;
end;

procedure StartJoin(Device: PIntelDevice; const Join: TWirelessJoin);
begin
  Device^.Bssid := Join.Bssid;
  Device^.Band := Join.Band;
  FillChar(Device^.Peer, SizeOf(Device^.Peer), 0);
  Device^.Associated := False;
  Device^.Authorized := False;
  Device^.AssociationId := 0;
  Device^.BeaconInterval := Join.BeaconInterval;
  Device^.DtimPeriod := Join.DtimPeriod;
  Device^.SupportedHardwareRates := HardwareRates(Join.SupportedRates, Join.Band = Band24Gigahertz);
  Device^.BasicHardwareRates := HardwareRates(Join.BasicRates, Join.Band = Band24Gigahertz);
  Device^.HtChannel := Join.HighThroughput;
  Device^.PhyWidth := 20;
  Device^.LostReported := False;
  Device^.PairwiseKey := False;
  Device^.TransmitRate := 0;
  Device^.AmsduSize := 0;
  Device^.KeyOffsetsUsed := 0;
  Device^.JoinLogLines := 0;
  Device^.Leaving := False;
  Device^.LeaveStarted := False;
end;

procedure FinishJoin(Device: PIntelDevice; const Join: TWirelessJoin);
var
  Buffer: TCommandBuffer;
begin
  { Stay on the channel while authenticating and associating
    (iwl_mvm_protect_assoc: 900 ms). }
  if Send(Device, GroupMacConfiguration, CommandSessionProtection, Buffer,
    EncodeSessionProtection(@Buffer[0], ActionAdd, SessionProtectionAssociationTu)) then
    Device^.SessionProtected := True;
  Say(Device, 'joined the channel of ');
  DebugWriteDecimal(Join.Frequency);
  DebugWrite(' MHz, queues ');
  DebugWriteDecimal(Device^.ManagementQueue.Id);
  DebugWrite('/');
  DebugWriteDecimal(Device^.DataQueue.Id);
  if not Device^.MldApi then
    DebugWrite(' (firmware before the MLD interface)');
  SayEnd;
end;

{ MAC_CONFIG for the station: the BSS station's type, or the P2P
  client's (IntelWireless.AccessPoint's SetMode). }
function StationMacConfigFor(Device: PIntelDevice; Buffer: PByte; Action: LongWord; Associated: Boolean;
  AssociationId: Word; HighEfficiency: Boolean; const Peer: TPeerCapabilities): Integer;
var
  Features: TStationFeatures;
begin
  StationFeaturesOf(Device, Features);
  if Device^.StationMacType = 0 then
    Result := EncodeMacConfig(Buffer, Action, Device^.Address, Associated, AssociationId, HighEfficiency,
      not Associated, MacDataPolicy(Peer, Associated, Device^.Authorized, Features))
  else
    Result := EncodeMacConfigTyped(Buffer, OurMacId, Action, Device^.StationMacType, Device^.Address,
      StationFilterFlags(Associated), HighEfficiency, False, Associated, AssociationId, False);
end;

function StationMacConfig(Device: PIntelDevice; Buffer: PByte; Action: LongWord; Associated: Boolean;
  AssociationId: Word; HighEfficiency: Boolean): Integer;
begin
  Result := StationMacConfigFor(Device, Buffer, Action, Associated, AssociationId, HighEfficiency, Device^.Peer);
end;

{ MAC_CONFIG MODIFY not associated as iwl_mvm_mld_mac_ctxt_cmd_sta builds
  it from the vif: the aid, he_support and protected TWT mac80211 keeps
  from the last association (none before the first). }
function UnassociatedMacConfig(Device: PIntelDevice; Buffer: PByte): Integer;
var
  Peer: TPeerCapabilities;
begin
  FillChar(Peer, SizeOf(Peer), 0);
  Peer.HeSupported := Device^.VifHeSupport;
  Peer.ProtectedTwt := Device^.VifProtectedTwt;
  Result := StationMacConfigFor(Device, Buffer, ActionModify, False, Device^.VifAssociationId, Device^.VifHeSupport,
    Peer);
end;

{ iwl_mvm_send_ap_tx_power_constraint_cmd for the station's link: on
  6 GHz only, when the firmware knows the command and the access point
  has a power type. }
procedure SendTxPowerConstraints(Device: PIntelDevice; const Join: TWirelessJoin);
var
  Buffer: TCommandBuffer;
  Constraints: TTxPowerConstraints;
  Width, Center: LongWord;
begin
  if (Join.Band <> Band6Gigahertz) or
    (CommandVersion(Device^.Image^, GroupPhyOperations, CommandApTxPowerConstraints, 0) = 0) then
    Exit;
  Width := Join.OperatingWidth;
  Center := Join.OperatingCenter;
  if (Width < 20) or (Center = 0) then
  begin
    Width := 20;
    Center := Join.Frequency;
  end;
  if not StationTxPowerConstraints(Join.BssElements, Join.BssElementsLength, Join.Frequency, Width, Center,
    Constraints) then
    Exit;
  Send(Device, GroupPhyOperations, CommandApTxPowerConstraints, Buffer,
    EncodeApTxPowerConstraints(@Buffer[0], OurLinkId, Constraints));
end;

function IntelJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
  Link: TLinkParameters;
  Settings: TLinkSettings;
  Plan: TJoinPlan;
  Step: TJoinStep;
  Index: Integer;
  Action: LongWord;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.Running then
    Exit;
  StartJoin(Device, Join);
  { iwl_mvm_mac_sta_state to AUTH: last_ebs_successful = true. }
  Device^.EbsFailed := False;
  if not Device^.MldApi then
  begin
    Result := LegacyJoin(Device, Join);
    if Result then
      FinishJoin(Device, Join);
    Exit;
  end;
  { iwlwifi's order (IntelWireless.LinkSequence). }
  StationLinkSettings(Device, Settings);
  PlanStationJoin(Device^.PhyAdded, Device^.MacAdded, Device^.LinkAdded, Device^.LinkActive, Plan);
  FillChar(Link, SizeOf(Link), 0);
  for Index := 0 to Plan.Count - 1 do
  begin
    Step := Plan.Steps[Index];
    case Step of
      JoinMacAdd:
        begin
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          { he_support follows the access point from the association on. }
          if not Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, StationMacConfig(Device, @Buffer[0],
            ActionAdd, False, 0, False)) then
            Exit;
          Device^.MacAdded := True;
          { iwl_mvm_mld_mac_add_interface: beacon filtering off. }
          SendBeaconFilter(Device, False);
        end;
      JoinLinkAdd:
        begin
          LinkAdd(Settings, Link);
          if not SendLink(Device, JoinStepName(Step), Link) then
            Exit;
          Device^.LinkAdded := True;
          { ... then iwl_mvm_power_update_mac. }
          SendMacPower(Device);
        end;
      JoinLinkDeactivate:
        begin
          LinkDeactivate(Settings, Link);
          if not SendLink(Device, JoinStepName(Step), Link) then
            Exit;
          { __iwl_mvm_mld_unassign_vif_chanctx. }
          SendMacPower(Device);
        end;
      JoinPhyAdd, JoinPhyModify:
        begin
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          if Step = JoinPhyAdd then
            Action := ActionAdd
          else
            Action := ActionModify;
          { The access point's channel as mac80211 tunes to it. }
          if (Join.OperatingWidth > 20) and (Join.OperatingCenter <> 0) then
          begin
            if not SendPhyContext(Device, Action, Join.Frequency, Join.OperatingWidth, Join.OperatingCenter) then
              Exit;
            Device^.PhyWidth := Join.OperatingWidth;
          end
          else if not SendPhyContext(Device, Action, Join.Frequency, 20, 0) then
            Exit;
          Device^.PhyAdded := True;
        end;
      JoinLinkAttachPhy:
        begin
          LinkAttachPhy(Settings, Link);
          if not SendLink(Device, JoinStepName(Step), Link) then
            Exit;
        end;
      JoinLinkActivate:
        begin
          LinkActivate(Settings, Link);
          if not SendLink(Device, JoinStepName(Step), Link) then
            Exit;
          { __iwl_mvm_mld_assign_vif_chanctx: the 6 GHz power
            constraints, then the power command. }
          SendTxPowerConstraints(Device, Join);
          SendMacPower(Device);
        end;
      JoinMacModify:
        begin
          { ieee80211_prep_connection: BSS_CHANGED_BSSID | BASIC_RATES |
            BEACON_INT after the channel; iwl_mvm_mld_link_info_changed_
            station has no link change before the association and sends
            the MAC (iwl_mvm_mld_mac_ctxt_changed). }
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          if not Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, UnassociatedMacConfig(Device,
            @Buffer[0])) then
            Exit;
        end;
      JoinStationAdd:
        begin
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          if not SendStationConfig(Device, StationStageAdded) then
            Exit;
          Device^.StationAdded := True;
          ResetDuplicateState(Device^.Duplicates);
          { iwl_mvm_sta_init: the station's antenna toggled from 0. }
          Device^.StationAntenna := NextAntenna(Byte(Device^.TxChains), 0);
          { The legacy rates of the beacon, so that authentication and
            association go out at one of them
            (iwl_mvm_sta_state_notexist_to_none). }
          SendRateScaling(Device, StationStageAdded);
        end;
      JoinQueues:
        begin
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          if not AddTransmitQueues(Device) then
            Exit;
        end;
      JoinSessionProtection:
        LogJoinCommand(Device, JoinStepName(Step), Link, False);
    end;
  end;
  FinishJoin(Device, Join);
  Result := True;
end;

{ --- Leaving ----------------------------------------------------------------- }

const
  { IWL_FLUSH_WAIT_MS (iwl_trans_pcie_wait_txq_empty). }
  QueueDrainMilliseconds = 2000;

{ TXPATH_FLUSH for the access point's station, every TID
  (iwl_mvm_flush_sta_tids, 0xffff); with a TXPATH_FLUSH notification
  version the answer gives each flushed queue's read pointer, taken as
  iwl_mvm_tx_reclaim takes it. }
procedure FlushStationQueues(Device: PIntelDevice);
var
  Buffer: TCommandBuffer;
  StationId, Tid, QueueNumber, ReadAfter: Word;
  Count, Index: Integer;
begin
  if not Send(Device, GroupLong, CommandTransmitPathFlush, Buffer, EncodeTransmitPathFlush(@Buffer[0],
    AccessPointStationId, $FFFF)) then
  begin
    Report(Device, 'TXPATH_FLUSH failed');
    Exit;
  end;
  if NotificationVersion(Device^.Image^, GroupLong, CommandTransmitPathFlush, 0) = 0 then
    Exit;
  if not DecodeTransmitPathFlush(@Device^.Transport.Response[0], Device^.Transport.ResponseLength, StationId,
    Count) or (StationId <> AccessPointStationId) then
  begin
    Report(Device, 'TXPATH_FLUSH: an answer of another size or station');
    Exit;
  end;
  for Index := 0 to Count - 1 do
    if TransmitPathFlushQueue(@Device^.Transport.Response[0], Index, Tid, QueueNumber, ReadAfter) then
    begin
      if Device^.DataQueue.Active and (QueueNumber = Device^.DataQueue.Id) then
        ReclaimQueue(@Device^.DataQueue, ReadAfter)
      else if Device^.ManagementQueue.Active and (QueueNumber = Device^.ManagementQueue.Id) then
        ReclaimQueue(@Device^.ManagementQueue, ReadAfter);
    end;
end;

function QueueDrained(Queue: PTransmitQueue): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Queue^.Lock);
  Result := not Queue^.Active or (Queue^.ReadPointer = Queue^.WritePointer);
  ReleaseSpinLock(Queue^.Lock, PreviousLevel);
end;

{ iwl_mvm_wait_sta_queues_empty / iwl_trans_wait_txq_empty: the
  station's queues until the firmware has sent (or dropped) what they
  hold, 2 s at most. Passive level. }
procedure WaitStationQueuesEmpty(Device: PIntelDevice);
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + QueueDrainMilliseconds;
  while not (QueueDrained(@Device^.DataQueue) and QueueDrained(@Device^.ManagementQueue)) do
  begin
    if (UptimeMilliseconds >= Deadline) or not Device^.Running or Device^.Transport.FirmwareError then
    begin
      Report(Device, 'leave: the station''s queues did not drain');
      Exit;
    end;
    SleepMilliseconds(1);
  end;
end;

{ The connection's state as PlanStationLeave takes it. }
procedure LeaveStateOf(Device: PIntelDevice; Deauthenticating: Boolean; out State: TLeaveState);
var
  Index: Integer;
begin
  FillChar(State, SizeOf(State), 0);
  State.Associated := Device^.Associated;
  State.Authorized := Device^.Authorized;
  State.PowerManagement := Device^.Authorized and Device^.PowerSave;
  State.BeaconFilter := Device^.BeaconFilterOn;
  State.SessionProtected := Device^.SessionProtected;
  State.Deauthenticating := Deauthenticating;
  State.StationAdded := Device^.StationAdded;
  State.DataQueue := Device^.DataQueue.Active;
  State.ManagementQueue := Device^.ManagementQueue.Active;
  State.MacAdded := Device^.MacAdded;
  State.LinkAdded := Device^.LinkAdded;
  State.LinkActive := Device^.LinkActive;
  State.PhyAdded := Device^.PhyAdded;
  State.ScanConfig := HasCapability(Device^.Image^, CapabilityUmacScan);
  for Index := 0 to 7 do
  begin
    if Device^.TidBaid[Index] >= 0 then
      Inc(State.BlockAckSessions);
    if Device^.PairwiseKeyFlags[Index] <> 0 then
      Inc(State.PairwiseKeys);
    if Device^.GroupKeyFlags[Index] <> 0 then
      Inc(State.GroupKeys);
  end;
end;

{ The next key of Flags (a key index, its flags cleared), False when none
  is left. }
function TakeKey(var Flags: array of LongWord; out KeyIndex: Integer; out KeyFlags: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Flags) do
    if Flags[Index] <> 0 then
    begin
      KeyIndex := Index;
      KeyFlags := Flags[Index];
      Flags[Index] := 0;
      Exit(True);
    end;
  KeyIndex := 0;
  KeyFlags := 0;
  Result := False;
end;

procedure RemoveKey(Device: PIntelDevice; Step: TLeaveStep; KeyIndex: Integer; KeyFlags: LongWord);
var
  Buffer: TCommandBuffer;
begin
  LogLeave(Device, LeaveStepName(Step), 'key index', KeyIndex);
  Send(Device, GroupDataPath, CommandSecurityKey, Buffer, EncodeSecurityKeyRemove(@Buffer[0],
    1 shl AccessPointStationId, KeyIndex, KeyFlags));
end;

{ One step of the plan (IntelWireless.LinkSequence). Each command's line
  is written before it is sent. }
procedure RunLeaveStep(Device: PIntelDevice; Step: TLeaveStep);
var
  Buffer: TCommandBuffer;
  Link: TLinkParameters;
  Settings: TLinkSettings;
  Tid, KeyIndex: Integer;
  KeyFlags: LongWord;
begin
  case Step of
    LeaveMacPower:
      begin
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        SendMacPower(Device);
      end;
    LeaveBeaconAbort:
      begin
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        if Device^.BeaconFilterOn then
          SendBeaconFilter(Device, True);
      end;
    LeaveFlush:
      begin
        LogLeave(Device, LeaveStepName(Step), 'TIDs', $FFFF);
        FlushStationQueues(Device);
      end;
    LeaveFrame:
      ;
    LeaveWaitQueues:
      begin
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        WaitStationQueuesEmpty(Device);
      end;
    LeaveSessionProtection:
      { iwl_mvm_stop_session_protection: only while it is still on (its
        end notification may have come since). }
      if Device^.SessionProtected then
      begin
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        Send(Device, GroupMacConfiguration, CommandSessionProtection, Buffer,
          EncodeSessionProtection(@Buffer[0], ActionRemove, 0));
        Device^.SessionProtected := False;
      end;
    LeaveRateScaling:
      begin
        { iwl_mvm_sta_state_authorized_to_assoc. }
        Device^.Authorized := False;
        SendRateScaling(Device, StationStageAssociated);
      end;
    LeaveBeaconFilterOff:
      begin
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        SendBeaconFilter(Device, False);
      end;
    LeaveMacDisassociated:
      begin
        { vif->cfg.assoc is false from here. }
        Device^.Associated := False;
        Device^.Authorized := False;
        LogLeave(Device, LeaveStepName(Step), 'aid', Device^.VifAssociationId);
        Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, UnassociatedMacConfig(Device, @Buffer[0]));
      end;
    LeaveStatisticsOff:
      begin
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        Send(Device, GroupSystem, CommandSystemStatistics, Buffer, EncodePeriodicStatistics(@Buffer[0], False));
        Device^.PeriodicStatistics := False;
      end;
    LeaveEcho:
      begin
        { iwl_mvm_recalc_multicast: no filter for a station not
          associated, then ECHO_CMD. }
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        SendWithoutData(Device, GroupLong, CommandEcho);
      end;
    LeaveScanConfig:
      begin
        LogLeave(Device, LeaveStepName(Step), nil, 0);
        Send(Device, GroupLong, CommandScanConfig, Buffer, EncodeScanConfig(@Buffer[0], Device^.TxChains,
          Device^.RxChains));
      end;
    LeaveLinkDisassociated:
      begin
        DisassociatingLinkSettings(Device, Settings);
        LinkDisassociated(Settings, Link);
        SendLink(Device, LeaveStepName(Step), Link, True);
      end;
    LeaveBlockAck:
      for Tid := 0 to 7 do
        if Device^.TidBaid[Tid] >= 0 then
        begin
          LogLeave(Device, LeaveStepName(Step), 'TID', Tid);
          EndBlockAckSession(Device, Tid);
          Break;
        end;
    LeavePairwiseKey:
      if TakeKey(Device^.PairwiseKeyFlags, KeyIndex, KeyFlags) then
        RemoveKey(Device, Step, KeyIndex, KeyFlags);
    LeaveGroupKey:
      if TakeKey(Device^.GroupKeyFlags, KeyIndex, KeyFlags) then
        RemoveKey(Device, Step, KeyIndex, KeyFlags);
    LeaveQueueData:
      begin
        LogLeave(Device, LeaveStepName(Step), 'queue', Device^.DataQueue.Id);
        RemoveQueue(Device, @Device^.DataQueue, DataTid);
      end;
    LeaveQueueManagement:
      begin
        LogLeave(Device, LeaveStepName(Step), 'queue', Device^.ManagementQueue.Id);
        RemoveQueue(Device, @Device^.ManagementQueue, ManagementTid);
      end;
    LeaveStationRemove:
      begin
        LogLeave(Device, LeaveStepName(Step), 'station', AccessPointStationId);
        Send(Device, GroupMacConfiguration, CommandStaRemove, Buffer, EncodeStaRemove(@Buffer[0],
          AccessPointStationId));
        Device^.StationAdded := False;
        { ieee80211_set_disassoc after the station: the DTIM period
          unknown again, the default ACs. }
        Device^.DtimPeriod := 0;
      end;
    LeaveLinkDeactivate:
      begin
        StationLinkSettings(Device, Settings);
        LinkDeactivate(Settings, Link);
        SendLink(Device, LeaveStepName(Step), Link, True);
        Device^.LinkActive := False;
      end;
    LeaveLinkRemove:
      begin
        LinkRemove(Link);
        SendLink(Device, LeaveStepName(Step), Link, True);
        Device^.LinkAdded := False;
      end;
    LeaveLinkAdd:
      begin
        StationLinkSettings(Device, Settings);
        LinkAdd(Settings, Link);
        if SendLink(Device, LeaveStepName(Step), Link, True) then
          Device^.LinkAdded := True;
      end;
    LeavePhyRemove:
      begin
        LogLeave(Device, LeaveStepName(Step), 'channel', FrequencyToChannel(Device^.PhyFrequency));
        SendPhyContext(Device, ActionRemove, Device^.PhyFrequency, 20, 0);
        Device^.PhyAdded := False;
      end;
  end;
end;

procedure IntelDisassociating(Context: Pointer; Deauthenticating: Boolean);
var
  Device: PIntelDevice;
  State: TLeaveState;
  Plan: TLeavePlan;
  Index: Integer;
begin
  Device := PIntelDevice(Context);
  if not Device^.Running or not Device^.MldApi or not Device^.Associated or Device^.LeaveStarted then
    Exit;
  Device^.LeaveLogLines := 0;
  LeaveStateOf(Device, Deauthenticating, State);
  PlanStationLeave(State, Plan);
  Device^.LeaveStarted := True;
  Device^.LeaveDeauthenticating := Deauthenticating;
  { vif->cfg.ps false (ieee80211_recalc_ps_vif) from here. }
  Device^.Leaving := True;
  for Index := 0 to Plan.Count - 1 do
  begin
    if Plan.Steps[Index] = LeaveFrame then
      Break;
    RunLeaveStep(Device, Plan.Steps[Index]);
  end;
end;

{ The firmware as iwlwifi leaves it once mac80211 has ended the
  connection (PlanStationLeave): the station, its queues, keys and
  block-ack sessions gone, the link inactive and added again, the PHY
  removed; the MAC kept. }
procedure IntelLeave(Context: Pointer);
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
  State: TLeaveState;
  Plan: TLeavePlan;
  Index, First: Integer;
begin
  Device := PIntelDevice(Context);
  if not Device^.Running then
  begin
    Device^.ManagementProtection := False;
    Device^.Associated := False;
    Device^.Authorized := False;
    Device^.Leaving := False;
    Device^.LeaveStarted := False;
    Exit;
  end;
  if not Device^.MldApi then
  begin
    Device^.ManagementProtection := False;
    Device^.Associated := False;
    Device^.Authorized := False;
    { Disassociated with the access point's station still there:
      periodic statistics off (iwl_mvm_mld_vif_cfg_changed_station). }
    if Device^.PeriodicStatistics then
    begin
      Send(Device, GroupSystem, CommandSystemStatistics, Buffer, EncodePeriodicStatistics(@Buffer[0], False));
      Device^.PeriodicStatistics := False;
    end;
    EndBlockAckSessions(Device, Device^.StationAdded);
    if Device^.BeaconFilterOn then
      SendBeaconFilter(Device, False);
    if Device^.SessionProtected then
      Send(Device, GroupMacConfiguration, CommandSessionProtection, Buffer,
        EncodeSessionProtection(@Buffer[0], ActionRemove, 0));
    Device^.SessionProtected := False;
    RemoveTransmitQueues(Device);
    LegacyLeave(Device);
    Device^.PairwiseKey := False;
    Exit;
  end;
  if not Device^.LeaveStarted then
    Device^.LeaveLogLines := 0;
  LeaveStateOf(Device, Device^.LeaveStarted and Device^.LeaveDeauthenticating, State);
  PlanStationLeave(State, Plan);
  { The steps before the layer's frame are IntelDisassociating's; without
    it (an association ended with no word before) they come now. }
  First := 0;
  if Device^.LeaveStarted then
    for Index := 0 to Plan.Count - 1 do
      if Plan.Steps[Index] = LeaveFrame then
      begin
        First := Index + 1;
        Break;
      end;
  Device^.Leaving := True;
  Device^.LeaveStarted := True;
  for Index := First to Plan.Count - 1 do
    RunLeaveStep(Device, Plan.Steps[Index]);
  Device^.ManagementProtection := False;
  Device^.Associated := False;
  Device^.Authorized := False;
  Device^.StationAdded := False;
  Device^.LinkActive := False;
  Device^.PhyAdded := False;
  Device^.SessionProtected := False;
  Device^.PairwiseKey := False;
  FillChar(Device^.PairwiseKeyFlags, SizeOf(Device^.PairwiseKeyFlags), 0);
  FillChar(Device^.GroupKeyFlags, SizeOf(Device^.GroupKeyFlags), 0);
  FillChar(Device^.Peer, SizeOf(Device^.Peer), 0);
  Device^.AssociationId := 0;
  Device^.Leaving := False;
  Device^.LeaveStarted := False;
  Say(Device, 'left: ');
  DebugWriteDecimal(Plan.Count - First);
  DebugWrite(' steps, the MAC ');
  if Device^.MacAdded then
    DebugWrite('kept')
  else
    DebugWrite('absent');
  DebugWrite(', the link ');
  if Device^.LinkAdded then
    DebugWrite('added again, inactive')
  else
    DebugWrite('absent');
  SayEnd;
end;

{ iwl_mvm_mld_mac_remove_interface for the station: the power command,
  the link deactivated and removed (iwl_mvm_disable_link), the MAC
  removed. }
procedure RemoveStationInterface(Device: PIntelDevice);
var
  Buffer: TCommandBuffer;
  Link: TLinkParameters;
  Settings: TLinkSettings;
begin
  if not Device^.Running or not Device^.MldApi then
    Exit;
  if Device^.MacAdded then
    SendMacPower(Device);
  if Device^.LinkAdded then
  begin
    StationLinkSettings(Device, Settings);
    if Device^.LinkActive then
    begin
      LinkDeactivate(Settings, Link);
      SendLink(Device, 'LINK_CONFIG deactivate (interface removed)', Link, True);
    end;
    LinkRemove(Link);
    SendLink(Device, 'LINK_CONFIG remove (interface removed)', Link, True);
  end;
  Device^.LinkAdded := False;
  Device^.LinkActive := False;
  if Device^.MacAdded then
  begin
    LogLeave(Device, 'MAC_CONFIG remove (interface removed)', nil, 0);
    Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, EncodeMacConfig(@Buffer[0], ActionRemove,
      Device^.Address, False, 0, False, False));
  end;
  Device^.MacAdded := False;
  if Device^.PhyAdded then
    SendPhyContext(Device, ActionRemove, Device^.PhyFrequency, 20, 0);
  Device^.PhyAdded := False;
end;

{ iwl_mvm_request_statistics with the system statistics command: on
  demand, then SYSTEM_STATISTICS_END_NOTIF waited for (HZ / 2). }
procedure RequestStatistics(Device: PIntelDevice; Clear: Boolean);
var
  Buffer: TCommandBuffer;
begin
  { Version 1 only (older firmware has the legacy STATISTICS_CMD, not
    sent here). }
  if CommandVersion(Device^.Image^, GroupSystem, CommandSystemStatistics, 0) <> 1 then
    Exit;
  ArmWait(@Device^.Transport, GroupSystem, NotificationSystemStatisticsEnd);
  if not Send(Device, GroupSystem, CommandSystemStatistics, Buffer, EncodeStatisticsRequest(@Buffer[0], Clear)) then
    Exit;
  if not WaitArmed(@Device^.Transport, StatisticsWaitMilliseconds) then
    Report(Device, 'no SYSTEM_STATISTICS_END_NOTIF');
end;

{ MCAST_FILTER_CMD (iwl_mvm_recalc_multicast) for the associated
  station: the stack's addresses, or all multicast passed when it gave
  none yet or more than the firmware filters; then an ECHO so that the
  firmware has taken it. }
procedure SendMulticastFilter(Device: PIntelDevice);
var
  Buffer: TCommandBuffer;
  Addresses: array[0..MaximumMulticastFilterEntries - 1, 0..5] of Byte;
  Count: Integer;
  PassAll: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  if not Device^.Associated then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.MulticastLock);
  Count := Device^.MulticastCount;
  PassAll := not Device^.MulticastKnown or Device^.MulticastAll;
  if Count > 0 then
    Move(Device^.MulticastAddresses, Addresses, Count * 6);
  ReleaseSpinLock(Device^.MulticastLock, PreviousLevel);
  if PassAll then
    Count := 0;
  Send(Device, GroupLong, CommandMulticastFilter, Buffer,
    EncodeMulticastFilter(@Buffer[0], Device^.Bssid, PassAll, @Addresses[0, 0], Count));
  SendWithoutData(Device, GroupLong, CommandEcho);
  { What the firmware holds now (wifi stats). }
  Inc(Device^.Counters.MulticastFilterSent);
  Device^.Counters.MulticastFilterEntries := Count;
  Device^.Counters.MulticastFilterPassAll := Ord(PassAll);
end;

procedure IntelSetMulticastFilter(Context: Pointer; Addresses: PByte; Count: Integer; AllMulticast: Boolean);
var
  Device: PIntelDevice;
  PreviousLevel: TPriorityLevel;
begin
  Device := PIntelDevice(Context);
  PreviousLevel := AcquireSpinLock(Device^.MulticastLock);
  Device^.MulticastKnown := True;
  { More than the firmware filters (or than kept here): all of them. }
  Device^.MulticastAll := AllMulticast or (Count > MaximumMulticastFilterAddresses) or
    (Count > MaximumMulticastFilterEntries);
  if Device^.MulticastAll or (Count < 0) then
    Count := 0;
  Device^.MulticastCount := Count;
  if Count > 0 then
    Move(Addresses^, Device^.MulticastAddresses, Count * 6);
  ReleaseSpinLock(Device^.MulticastLock, PreviousLevel);
  QueueIntelWork(Device, WorkMulticast);
end;

{ The access point's capabilities and BSS parameters as mac80211 keeps
  them after the association. }
procedure TakePeer(Device: PIntelDevice; const Association: TWirelessAssociation);
var
  Source: TPeerSource;
begin
  FillChar(Source, SizeOf(Source), 0);
  Source.Response := Association.ResponseElements;
  Source.ResponseLength := Association.ResponseElementsLength;
  Source.Bss := Association.BssElements;
  Source.BssLength := Association.BssElementsLength;
  Source.UseHt := Association.UseHt;
  Source.UseVht := Association.UseVht;
  Source.UseHe := Association.UseHe;
  Source.ChannelWidth := Association.ChannelWidth;
  Source.Capability := Association.Capability;
  Source.HasOfdmRates := (HardwareRates(Association.SupportedRates, Association.Band = Band24Gigahertz) and
    $0FF0) <> 0;
  ParsePeerCapabilities(Source, OwnRadioOf(Device), Device^.Peer);
  Device^.AssociationId := Association.AssociationId;
  Device^.BeaconInterval := Association.BeaconInterval;
  Device^.DtimPeriod := Association.DtimPeriod;
  Device^.ManagementProtection := Association.UseManagementProtection;
  Device^.HtChannel := Association.UseHt or Association.UseHe;
  { ieee80211_assoc_config_link and ieee80211_assoc_success: kept by the
    vif after the connection. }
  Device^.VifAssociationId := Association.AssociationId;
  Device^.VifHeSupport := Device^.Peer.HeSupported;
  Device^.VifProtectedTwt := Device^.Peer.HeSupported and Device^.Peer.ProtectedTwt;
end;

{ The association's last steps, shared: the channel to what the
  association settled (mac80211 already tuned to the access point's),
  then what iwlwifi does on the first beacon (BSS_CHANGED_BEACON_INFO):
  the session protection ends, beacon filtering starts, the power
  command again. }
procedure FinishAssociation(Device: PIntelDevice; const Association: TWirelessAssociation);
var
  Buffer: TCommandBuffer;
begin
  Device^.Associated := True;
  Device^.AssociatedHt := Association.UseHt or Association.UseVht or Association.UseHe;
  if Association.ChannelWidth <> Device^.PhyWidth then
  begin
    if SendPhyContext(Device, ActionModify, Association.Frequency, Association.ChannelWidth,
      Association.CenterFrequency) then
      Device^.PhyWidth := Association.ChannelWidth
    else
      Report(Device, 'the channel width change was refused');
  end;
  if not Device^.MldApi then
    SendRateScaling(Device, StationStageAssociated);
  if Device^.SessionProtected then
    Send(Device, GroupMacConfiguration, CommandSessionProtection, Buffer,
      EncodeSessionProtection(@Buffer[0], ActionRemove, 0));
  Device^.SessionProtected := False;
  Device^.PowerSave := Device^.PowerSaveAllowed;
  SendBeaconFilter(Device, True);
  SendMacPower(Device);
  { iwl_mvm_bss_info_changed_station_assoc: the multicast filter, then
    the scan configuration again. }
  SendMulticastFilter(Device);
  if HasCapability(Device^.Image^, CapabilityUmacScan) then
    Send(Device, GroupLong, CommandScanConfig, Buffer,
      EncodeScanConfig(@Buffer[0], Device^.TxChains, Device^.RxChains));
  Say(Device, 'associated, id ');
  DebugWriteDecimal(Association.AssociationId);
  DebugWrite(', ');
  DebugWriteDecimal(Association.ChannelWidth);
  DebugWrite(' MHz, ');
  DebugWriteDecimal(Device^.Peer.RxNss);
  DebugWrite(' streams');
  if Device^.Peer.HeSupported then
    DebugWrite(', HE')
  else if Device^.Peer.VhtSupported then
    DebugWrite(', VHT')
  else if Device^.Peer.HtSupported then
    DebugWrite(', HT');
  if Device^.Peer.Qos then
    DebugWrite(', QoS');
  SayEnd;
end;

{ iwlwifi's order (mvm/mac80211.c iwl_mvm_sta_state_auth_to_assoc, then
  BSS_CHANGED_ASSOC): MAC_CONFIG with HE as the access point has it,
  LINK_CONFIG with every change but ACTIVE and HE (not associated yet),
  rate scaling at 20 MHz, STA_CONFIG with the association id and the
  capabilities; then MAC_CONFIG associated, the power command, and the
  link's association changes (LINK_CONFIG with the HE part). }
function IntelAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
  Link: TLinkParameters;
  Settings: TLinkSettings;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.StationAdded then
    Exit;
  TakePeer(Device, Association);
  { BSS_CHANGED_ASSOC: the statistics cleared (a clean beacon count)
    and asked for periodically. }
  RequestStatistics(Device, True);
  if Send(Device, GroupSystem, CommandSystemStatistics, Buffer, EncodePeriodicStatistics(@Buffer[0], True)) then
    Device^.PeriodicStatistics := True;
  if not Device^.MldApi then
  begin
    if not LegacyAssociated(Device, Association) or not AddDataQueue(Device) then
      Exit;
    FinishAssociation(Device, Association);
    Exit(True);
  end;
  if not Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, StationMacConfig(Device, @Buffer[0],
    ActionModify, False, 0, Device^.Peer.HeSupported)) then
    Exit;
  { From here the link carries the association's values. }
  Device^.Associated := True;
  StationLinkSettings(Device, Settings);
  LinkStationAssociating(Settings, Link);
  if not SendLink(Device, 'LINK_CONFIG associating', Link) then
    Exit;
  SendRateScaling(Device, StationStageAssociated);
  if not SendStationConfig(Device, StationStageAssociated) then
    Exit;
  if not Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, StationMacConfig(Device, @Buffer[0],
    ActionModify, True, Association.AssociationId, Device^.Peer.HeSupported)) then
    Exit;
  SendMacPower(Device);
  LinkAssociated(Settings, Link);
  if not SendLink(Device, 'LINK_CONFIG associated', Link) then
    Exit;
  if not AddDataQueue(Device) then
    Exit;
  FinishAssociation(Device, Association);
  Result := True;
end;

{ ASSOC -> AUTHORIZED (iwl_mvm_sta_state_assoc_to_authorized): beacon
  filtering, MAC_CONFIG without the coexistence priority, STA_CONFIG
  without MFP unless it is used, rate scaling at the full width; then
  power save as mac80211 allows it once authorized. Back to ASSOC: rate
  scaling at 20 MHz and no beacon filtering. }
procedure IntelPortAuthorized(Context: Pointer; Authorized: Boolean);
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
begin
  Device := PIntelDevice(Context);
  if not Device^.Running or not Device^.StationAdded or not Device^.Associated then
    Exit;
  if Authorized = Device^.Authorized then
    Exit;
  if Authorized then
  begin
    SendBeaconFilter(Device, True);
    Device^.Authorized := True;
    if Device^.MldApi then
    begin
      Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, StationMacConfig(Device, @Buffer[0],
        ActionModify, True, Device^.AssociationId, Device^.Peer.HeSupported));
      if not Device^.ManagementProtection then
        SendStationConfig(Device, StationStageAuthorized);
    end;
    SendRateScaling(Device, StationStageAuthorized);
    SendMacPower(Device);
    if Device^.PowerSave then
      SendBeaconFilter(Device, True);
  end
  else
  begin
    Device^.Authorized := False;
    SendRateScaling(Device, StationStageAssociated);
    SendBeaconFilter(Device, False);
    SendMacPower(Device);
  end;
end;

{ --- Transmit -------------------------------------------------------------------- }

{ The TX command's rate for a frame the host picks the rate of
  (IntelWireless.TransmitRates): the BSS's lowest basic rate on
  Antenna. }
function HostRate(Device: PIntelDevice; Antenna: Byte): LongWord;
begin
  Result := LegacyRateFlags(LowestBasicRate(Device^.BasicHardwareRates, Device^.Band = Band24Gigahertz), Antenna,
    Device^.RateVersion);
end;

function Transmit(Device: PIntelDevice; Queue: PTransmitQueue; Frame: PByte; Length: Integer;
  Flags: Word; RateFlags: LongWord): Boolean;
var
  HeaderLength, CommandLength: Integer;
  Command: PByte;
begin
  Result := False;
  if not Device^.Running or not Queue^.Active then
    Exit;
  { ieee80211_hdrlen. }
  HeaderLength := ReceivedHeaderLength(Frame, Length);
  if HeaderLength = 0 then
    Exit;
  Command := @Device^.TransmitCommand[0];
  CommandLength := EncodeTransmitCommand(Command, Frame, Length, HeaderLength, Flags, RateFlags);
  Result := TransmitFrame(@Device^.Transport, Queue, Command, CommandLength, Length, Frame + HeaderLength,
    Length - HeaderLength);
end;

{ IEEE 802.11-2020 9.6.1 table 9-51: the action categories that are not
  robust (sent unprotected even with MFP). }
function IsRobustAction(Category: Byte): Boolean;
begin
  case Category and $7F of
    4, 7, 11, 15, 20, 21, 22, 127: Result := False;
  else
    Result := True;
  end;
end;

function IsRobustManagement(Frame: PByte; Length: Integer): Boolean;
begin
  case Frame[0] of
    $A0, $C0: Result := True;
    $D0: Result := (Length > 24) and IsRobustAction(Frame[24]);
  else
    Result := False;
  end;
end;

{ iwl_mvm_set_tx_params for a management frame of the station
  (tx.c:553): ENCRYPT_DIS without a key for it; the host's rate
  (iwl_mvm_use_host_rate: a device before Bz), so no HIGH_PRI. }
function TransmitManagementFrame(Device: PIntelDevice; Frame: PByte; Length: Integer): Boolean;
var
  Flags: Word;
begin
  Flags := TxFlagCommandRate or TxFlagEncryptionOff;
  { A unicast robust frame to the access point once MFP is in force and
    the pairwise key is in: the firmware protects it with that key (CCMP
    or GCMP header and MIC), as for data, when the Protected bit is set.
    Group-addressed robust frames would need BIP, which a station does
    not send. }
  if (Length >= 24) and Device^.ManagementProtection and Device^.PairwiseKey and ((Frame[4] and 1) = 0) and
    IsRobustManagement(Frame, Length) then
  begin
    Frame[1] := Frame[1] or $40;
    Flags := TxFlagCommandRate;
  end;
  Result := Transmit(Device, @Device^.ManagementQueue, Frame, Length, Flags,
    HostRate(Device, Device^.ManagementAntenna));
end;

function IntelTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
begin
  Result := TransmitManagementFrame(PIntelDevice(Context), Frame, Length);
  if Result then
    Inc(PIntelDevice(Context)^.Counters.ManagementSent);
end;

function IntelTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Device: PIntelDevice;
  TxFlags: Word;
  RateFlags: LongWord;
  HeaderLength: Integer;
begin
  Device := PIntelDevice(Context);
  TxFlags := 0;
  if not Device^.PairwiseKey or ((Flags and TransmitNoEncryption) <> 0) then
    TxFlags := TxFlags or TxFlagEncryptionOff
  else
    { As mac80211 hands frames to iwlwifi: the Protected bit set, no room
      for the CCMP header (the firmware inserts it and the MIC). }
    Frame[1] := Frame[1] or $40;
  { iwl_mvm_set_tx_params (tx.c:597): data before the station is
    authorized (the EAPOL frames among it) goes at the host's rate on the
    station's antenna (iwl_mvm_use_host_rate, a device before Bz: no
    HIGH_PRI then); after it the firmware's rate scaling picks. }
  RateFlags := 0;
  if UseHostRate(True, Device^.Authorized) then
  begin
    TxFlags := TxFlags or TxFlagCommandRate;
    RateFlags := HostRate(Device, Device^.StationAntenna);
  end;
  { Everything goes through the TID 0 queue: its QoS control says so. }
  HeaderLength := ReceivedHeaderLength(Frame, Length);
  if HeaderLength = 0 then
    Exit(False);
  if (Frame[0] and $80) <> 0 then
    Frame[HeaderLength - 2] := Frame[HeaderLength - 2] and $F0;
  if not Device^.DataQueue.Active then
  begin
    Inc(Device^.Counters.TransmitNoQueue);
    Exit(True);
  end;
  Result := Transmit(Device, @Device^.DataQueue, Frame, Length, TxFlags, RateFlags);
  if Result then
    Inc(Device^.Counters.TransmitData)
  else
    Inc(Device^.Counters.TransmitQueueFull);
end;

{ --- Keys, radio, power ------------------------------------------------------------- }

function IntelSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.StationAdded then
    Exit;
  if not Device^.MldApi then
  begin
    if not LegacySetKey(Device, Key) then
      Exit;
  end
  else
  begin
    { iwl_mvm_sec_key_add (mld-key.c:198): the firmware holds one IGTK;
      the old one is removed before another index's is added. }
    if ((Key.KeyIndex = 4) or (Key.KeyIndex = 5)) and (Device^.GroupKeyFlags[9 - Key.KeyIndex] <> 0) then
    begin
      Send(Device, GroupDataPath, CommandSecurityKey, Buffer, EncodeSecurityKeyRemove(@Buffer[0],
        1 shl AccessPointStationId, 9 - Key.KeyIndex, Device^.GroupKeyFlags[9 - Key.KeyIndex]));
      Device^.GroupKeyFlags[9 - Key.KeyIndex] := 0;
    end;
    if not Send(Device, GroupDataPath, CommandSecurityKey, Buffer, EncodeSecurityKey(@Buffer[0],
      1 shl AccessPointStationId, Key.KeyIndex, Key.Cipher, Key.Kind <> 1, @Key.Key[0], Key.KeyLength, 0,
      (Key.Kind = 1) and Device^.ManagementProtection)) then
      Exit;
    { Kept for the removal (the same key_flags, iwl_mvm_sec_key_del). }
    if Key.KeyIndex <= 7 then
    begin
      if Key.Kind = 1 then
        Device^.PairwiseKeyFlags[Key.KeyIndex] := SecurityKeyFlags(Key.Cipher, Key.KeyIndex, False, Key.KeyLength,
          Device^.ManagementProtection)
      else
        Device^.GroupKeyFlags[Key.KeyIndex] := SecurityKeyFlags(Key.Cipher, Key.KeyIndex, True, Key.KeyLength, False);
    end;
  end;
  if Key.Kind = 1 then
    Device^.PairwiseKey := True;
  Say(Device, 'key installed: ');
  case Key.Kind of
    1: DebugWrite('pairwise');
    2: DebugWrite('group');
  else
    DebugWrite('management group');
  end;
  DebugWrite(', cipher ');
  DebugWriteDecimal(Key.Cipher);
  DebugWrite(', index ');
  DebugWriteDecimal(Key.KeyIndex);
  SayEnd;
  Result := True;
end;

procedure IntelRemoveKeys(Context: Pointer);
begin
  { The layer calls this right before IntelLeave, which removes the keys
    where iwlwifi does: the pairwise ones as mac80211 frees the
    station's keys, the group ones in iwl_mvm_sta_del, before
    STA_REMOVE. }
  PIntelDevice(Context)^.PairwiseKey := False;
end;

function IntelSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  { Turning the radio off and on is also how the user brings back an
    adapter whose firmware failed more often than it is restarted. }
  ResetRestartBudget(Device^.Restarts);
  if not Enabled then
  begin
    if Device^.Running or Device^.Failed then
      ShutDownFirmware(Device);
    Report(Device, 'radio off (the firmware is stopped)');
    Exit(True);
  end;
  if Device^.Running then
    Exit(True);
  if Device^.Failed then
    ShutDownFirmware(Device);
  Result := BringUpFirmware(Device);
end;

procedure IntelSetPowerSave(Context: Pointer; Enabled: Boolean);
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  Device^.PowerSave := Enabled and Device^.PowerSaveAllowed;
  if Device^.Running and Device^.StationAdded then
  begin
    SendMacPower(Device);
    if Device^.BeaconFilterOn then
      SendBeaconFilter(Device, True);
  end;
end;

procedure IntelGetStatistics(Context: Pointer; out Counters: TAbiWirelessDriverCounters);
var
  Device: PIntelDevice;
  PreviousLevel: TPriorityLevel;
  Tid: Integer;
  Held: QWord;
begin
  Device := PIntelDevice(Context);
  Counters := Device^.Counters;
  Held := 0;
  PreviousLevel := AcquireSpinLock(Device^.BlockAckLock);
  for Tid := 0 to 7 do
    if Device^.ReorderSessions[Tid].Active and (Device^.ReorderSessions[Tid].StoredCount > 0) then
      Inc(Held, QWord(Device^.ReorderSessions[Tid].StoredCount));
  ReleaseSpinLock(Device^.BlockAckLock, PreviousLevel);
  Counters.ReorderHeld := Held;
end;

procedure IntelGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.SignalDbm := PIntelDevice(Context)^.LastSignal;
  { The rate the firmware's rate scaling last told (TLC_MNG_UPDATE_NOTIF,
    BA_NOTIF). }
  if PIntelDevice(Context)^.Associated then
    Info.TransmitRate := PIntelDevice(Context)^.TransmitRate;
end;

end.
