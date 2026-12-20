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
  Kernel.Events,
  Kernel.SpinLock,
  IntelWireless.Reorder,
  IntelWireless.PowerTables,
  IntelWireless.Commands,
  IntelWireless.LinkSequence,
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

{ The 802.11 layer's routines (Wireless.Adapters). }
function IntelStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
procedure IntelStopScan(Context: Pointer);
function IntelJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
procedure IntelLeave(Context: Pointer);
function IntelAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
procedure IntelPortAuthorized(Context: Pointer; Authorized: Boolean);
function IntelTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
function IntelTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
function IntelSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
procedure IntelRemoveKeys(Context: Pointer);
function IntelSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
procedure IntelSetPowerSave(Context: Pointer; Enabled: Boolean);
procedure IntelGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);

implementation

uses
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
  MissedBeaconsLimit = 16;
  ScanBringUpWaitMilliseconds = 12000;
  { IWL_MVM_6GHZ_PASSIVE_SCAN_TIMEOUT: 3000 s. }
  PassiveSixGhzScanInterval = 3000 * 1000;
  TxFlagEncryptionOff = $0002;
  TxFlagHighPriority = $0004;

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

function Configure(Device: PIntelDevice): Boolean;
var
  Buffer: TCommandBuffer;
  Image: PFirmwareImage;
begin
  Result := False;
  Image := Device^.Image;
  if not Send(Device, GroupLong, CommandTxAntennaConfiguration, Buffer,
    EncodeTxAntennaConfiguration(@Buffer[0], Device^.TxChains)) then
    Exit;
  if not Send(Device, GroupLong, CommandBtConfig, Buffer, EncodeBtConfig(@Buffer[0])) then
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
  if not Send(Device, GroupLong, CommandPowerTable, Buffer, EncodeDevicePower(@Buffer[0], Device^.PowerSaveAllowed)) then
    Exit;
  InitializeRegulatoryDomain(Device, Device^.BiosCountry[0], Device^.BiosCountry[1]);
  if HasCapability(Image^, CapabilityUmacScan) then
    if not Send(Device, GroupLong, CommandScanConfig, Buffer,
      EncodeScanConfig(@Buffer[0], Device^.TxChains, Device^.RxChains)) then
      Exit;
  SendPowerLimits(Device);
  Result := True;
end;

procedure InitializeIntelDevice(Device: PIntelDevice);
var
  Index: Integer;
begin
  InitializeEvent(Device^.BringUpDone, EventKindNotification, False);
  InitializeSpinLock(Device^.BlockAckLock);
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
  Scan.AdaptiveDwell := HasApi(Device^.Image^, ApiAdaptiveDwell);
  Scan.ChannelParameterFlags := ScanChannelFlagEnableChannelOrder;
  Scan.Version := CommandVersion(Device^.Image^, GroupLong, CommandScanRequest, 17);
  { The broadcast (empty) SSID always, then the ones asked for. }
  Scan.SsidCount := 1;
  for Index := 0 to Request.SsidCount - 1 do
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
  from what it hears that it may use them. }
function WantPassiveSixGhzScan(Device: PIntelDevice; const Scan: TScanParameters): Boolean;
begin
  Result := False;
  if Device^.Options.No6Ghz or not HasCapability(Device^.Image^, CapabilityPassive6GhzScan) or
    (Device^.Capabilities.Bands[2].ChannelCount > 0) or Scan.Associated or (Scan.ChannelCount < 4) then
    Exit;
  if (Device^.LastPassiveSixGhzScan <> 0) and
    (UptimeMilliseconds - Device^.LastPassiveSixGhzScan < PassiveSixGhzScanInterval) then
    Exit;
  Result := True;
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
    { Not forced passive: the firmware decides from what it learns. }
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
    HasSixGhz := PlanSixGhzScan(Device^.SixGhzScan, SixGhzChannels, SixGhzCount, Request,
      HasCapability(Device^.Image^, CapabilityHidden6GhzScan), Request.Associated);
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

function AddQueue(Device: PIntelDevice; Queue: PTransmitQueue; Tid: Byte): Boolean;
var
  Buffer: TCommandBuffer;
  Code: LongWord;
  Length: Integer;
  QueueId: Word;
begin
  Result := False;
  if not AllocateTransmitQueue(@Device^.Transport, Queue, DataQueueSize) then
    Exit;
  FillMemory(Queue^.Ring.Address, DataQueueSize * TfdBytes, 0);
  FillMemory(Queue^.ByteCounts.Address, ByteCountEntries * 2, 0);
  { log2(256) - 3 }
  Code := 5;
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

function AddTransmitQueues(Device: PIntelDevice): Boolean;
begin
  Result := AddQueue(Device, @Device^.ManagementQueue, ManagementTid) and
    AddQueue(Device, @Device^.DataQueue, DataTid);
  if not Result then
    Report(Device, 'the firmware gave no transmit queue');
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
end;

const
  JoinLogPerJoin = 12;
  JoinLogMost = 240;

{ One line per join command before it is sent (no I/O while the line is
  open): what and the LINK fields the firmware checks. }
procedure LogJoinCommand(Device: PIntelDevice; Name: PChar; const Link: TLinkParameters; HasLink: Boolean);
begin
  if (Device^.JoinLogLines >= JoinLogPerJoin) or (Device^.JoinLogTotal >= JoinLogMost) then
    Exit;
  Inc(Device^.JoinLogLines);
  Inc(Device^.JoinLogTotal);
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

function SendLink(Device: PIntelDevice; Name: PChar; const Link: TLinkParameters): Boolean;
var
  Buffer: TCommandBuffer;
begin
  LogJoinCommand(Device, Name, Link, True);
  Result := Send(Device, GroupMacConfiguration, CommandLinkConfig, Buffer, EncodeLinkConfig(@Buffer[0], Link));
  if Result and ((Link.ModifyMask and LinkModifyActive) <> 0) then
    Device^.LinkActive := Link.Active;
end;

procedure StationLinkSettings(Device: PIntelDevice; out Settings: TLinkSettings);
begin
  FillChar(Settings, SizeOf(Settings), 0);
  Move(Device^.Address[0], Settings.Address[0], 6);
  Settings.TwoGigahertz := Device^.Band = Band24Gigahertz;
  Settings.ShortSlot := True;
end;

procedure StartJoin(Device: PIntelDevice; const Join: TWirelessJoin);
begin
  Device^.Bssid := Join.Bssid;
  Device^.Band := Join.Band;
  Device^.LostReported := False;
  Device^.PairwiseKey := False;
  Device^.KeyOffsetsUsed := 0;
  Device^.JoinLogLines := 0;
end;

procedure FinishJoin(Device: PIntelDevice; const Join: TWirelessJoin);
var
  Buffer: TCommandBuffer;
begin
  { Stay on the channel while authenticating and associating. }
  Send(Device, GroupMacConfiguration, CommandSessionProtection, Buffer,
    EncodeSessionProtection(@Buffer[0], ActionAdd, 1000));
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
function StationMacConfig(Device: PIntelDevice; Buffer: PByte; Action: LongWord; Associated: Boolean;
  AssociationId: Word; HighEfficiency: Boolean): Integer;
begin
  if Device^.StationMacType = 0 then
    Result := EncodeMacConfig(Buffer, Action, Device^.Address, Associated, AssociationId, HighEfficiency,
      not Associated)
  else
    Result := EncodeMacConfigTyped(Buffer, OurMacId, Action, Device^.StationMacType, Device^.Address,
      StationFilterFlags(Associated), HighEfficiency, False, Associated, AssociationId, False);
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
  if not Device^.MldApi then
  begin
    Result := LegacyJoin(Device, Join);
    if Result then
      FinishJoin(Device, Join);
    Exit;
  end;
  { iwlwifi's order (IntelWireless.LinkSequence). }
  StationLinkSettings(Device, Settings);
  Settings.BeaconInterval := Join.BeaconInterval;
  Settings.DtimPeriod := Join.DtimPeriod;
  PlanStationJoin(Device^.PhyAdded, Device^.MacAdded, Device^.LinkAdded, Device^.LinkActive, Plan);
  FillChar(Link, SizeOf(Link), 0);
  for Index := 0 to Plan.Count - 1 do
  begin
    Step := Plan.Steps[Index];
    case Step of
      JoinMacAdd:
        begin
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          if not Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, StationMacConfig(Device, @Buffer[0],
            ActionAdd, False, 0, (Device^.Capabilities.Flags and CapabilityHighEfficiency) <> 0)) then
            Exit;
          Device^.MacAdded := True;
        end;
      JoinLinkAdd:
        begin
          LinkAdd(Settings, Link);
          if not SendLink(Device, JoinStepName(Step), Link) then
            Exit;
          Device^.LinkAdded := True;
        end;
      JoinLinkDeactivate:
        begin
          LinkDeactivate(Settings, Link);
          if not SendLink(Device, JoinStepName(Step), Link) then
            Exit;
        end;
      JoinPhyAdd, JoinPhyModify:
        begin
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          if Step = JoinPhyAdd then
            Action := ActionAdd
          else
            Action := ActionModify;
          if not SendPhyContext(Device, Action, Join.Frequency, 20, 0) then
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
        end;
      JoinStationAdd:
        begin
          LogJoinCommand(Device, JoinStepName(Step), Link, False);
          if not Send(Device, GroupMacConfiguration, CommandStaConfig, Buffer, EncodeStaConfig(@Buffer[0], Join.Bssid,
            0, False, Device^.TxChains = 3)) then
            Exit;
          Device^.StationAdded := True;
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

procedure IntelLeave(Context: Pointer);
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
  Link: TLinkParameters;
  Settings: TLinkSettings;
begin
  Device := PIntelDevice(Context);
  Device^.ManagementProtection := False;
  Device^.Associated := False;
  if not Device^.Running then
    Exit;
  EndBlockAckSessions(Device, Device^.StationAdded);
  Send(Device, GroupMacConfiguration, CommandSessionProtection, Buffer,
    EncodeSessionProtection(@Buffer[0], ActionRemove, 0));
  RemoveTransmitQueues(Device);
  if not Device^.MldApi then
  begin
    LegacyLeave(Device);
    Device^.PairwiseKey := False;
    Exit;
  end;
  if Device^.StationAdded then
    Send(Device, GroupMacConfiguration, CommandStaRemove, Buffer, EncodeStaRemove(@Buffer[0], AccessPointStationId));
  Device^.StationAdded := False;
  if Device^.LinkAdded then
  begin
    StationLinkSettings(Device, Settings);
    if Device^.LinkActive then
    begin
      LinkDeactivate(Settings, Link);
      SendLink(Device, 'LINK_CONFIG deactivate (leaving)', Link);
    end;
    LinkRemove(Link);
    SendLink(Device, 'LINK_CONFIG remove (leaving)', Link);
  end;
  Device^.LinkAdded := False;
  Device^.LinkActive := False;
  if Device^.MacAdded then
    Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, EncodeMacConfig(@Buffer[0], ActionRemove,
      Device^.Address, False, 0, False, False));
  Device^.MacAdded := False;
  if Device^.PhyAdded then
    SendPhyContext(Device, ActionRemove, 2412, 20, 0);
  Device^.PhyAdded := False;
  Device^.PairwiseKey := False;
end;

{ The association's last steps, shared: the channel widened to what the
  access point and we settled, firmware rate scaling (TLC v3 or v4),
  beacon filtering, power save. }
procedure FinishAssociation(Device: PIntelDevice; const Association: TWirelessAssociation);
var
  Buffer: TCommandBuffer;
  Mode, Width: Byte;
  Bitmap, NonHtRates: Word;
  TlcVersion: Integer;
  ShortGuardWidths: Byte;
begin
  Device^.Associated := True;
  Device^.AssociatedHt := Association.UseHt or Association.UseVht or Association.UseHe;
  if Association.ChannelWidth > 20 then
    if not SendPhyContext(Device, ActionModify, Association.Frequency, Association.ChannelWidth,
      Association.CenterFrequency) then
      Report(Device, 'the wide channel was refused; staying at 20 MHz');
  Send(Device, GroupMacConfiguration, CommandSessionProtection, Buffer,
    EncodeSessionProtection(@Buffer[0], ActionRemove, 0));
  { Firmware rate scaling. Before the MLD interface HE also needs the HE
    station context (STA_HE_CTXT), which is not sent: VHT at most. }
  if Association.UseHe and Device^.MldApi then
  begin
    Mode := TlcModeHe;
    Bitmap := $0FFF;
  end
  else if Association.UseVht then
  begin
    Mode := TlcModeVht;
    Bitmap := $03FF;
  end
  else if Association.UseHt or Association.UseHe then
  begin
    Mode := TlcModeHt;
    Bitmap := $00FF;
  end
  else
  begin
    Mode := TlcModeNonHt;
    Bitmap := 0;
  end;
  case Association.ChannelWidth of
    40: Width := TlcWidth40;
    80: Width := TlcWidth80;
    160: Width := TlcWidth160;
  else
    Width := TlcWidth20;
  end;
  NonHtRates := $0FF0 or (Ord(Association.Band = Band24Gigahertz) * $000F);
  { rs_fw_rate_init: v4 as it is, the v3 struct below (4 bytes shorter
    before v3), nothing for a version it does not know. }
  TlcVersion := CommandVersion(Device^.Image^, GroupDataPath, CommandTlcConfig, 0);
  ShortGuardWidths := TlcShortGuardWidths(Association.UseHe, Association.BssElements,
    Association.BssElementsLength);
  if TlcVersion = 4 then
    Send(Device, GroupDataPath, CommandTlcConfig, Buffer, EncodeTlcConfig(@Buffer[0], Mode, Width,
      Byte(Device^.TxChains), NonHtRates, Bitmap, Device^.TxChains = 3, 3895, ShortGuardWidths))
  else if TlcVersion < 4 then
    Send(Device, GroupDataPath, CommandTlcConfig, Buffer, EncodeTlcConfigV3(@Buffer[0], TlcVersion,
      AccessPointStationId, Mode, Width, Byte(Device^.TxChains), NonHtRates, Bitmap, Device^.TxChains = 3, 3895,
      ShortGuardWidths));
  Send(Device, GroupLong, CommandBeaconFiltering, Buffer, EncodeBeaconFiltering(@Buffer[0], True));
  Device^.PowerSave := Device^.PowerSaveAllowed;
  Send(Device, GroupLong, CommandMacPowerTable, Buffer, EncodeMacPower(@Buffer[0], Device^.PowerSave, 30));
  Say(Device, 'associated, id ');
  DebugWriteDecimal(Association.AssociationId);
  DebugWrite(', ');
  DebugWriteDecimal(Association.ChannelWidth);
  DebugWrite(' MHz, rate scaling mode ');
  DebugWriteDecimal(Mode);
  SayEnd;
end;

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
  if not Device^.MldApi then
  begin
    if not LegacyAssociated(Device, Association) then
      Exit;
    Device^.ManagementProtection := Association.UseManagementProtection;
    FinishAssociation(Device, Association);
    Exit(True);
  end;
  if not Send(Device, GroupMacConfiguration, CommandStaConfig, Buffer, EncodeStaConfig(@Buffer[0], Association.Bssid,
    Association.AssociationId, Association.UseManagementProtection, Device^.TxChains = 3)) then
    Exit;
  Device^.ManagementProtection := Association.UseManagementProtection;
  if not Send(Device, GroupMacConfiguration, CommandMacConfig, Buffer, StationMacConfig(Device, @Buffer[0],
    ActionModify, True, Association.AssociationId, Association.UseHe)) then
    Exit;
  StationLinkSettings(Device, Settings);
  Settings.Qos := Association.UseQos;
  Settings.Ht := Association.UseHt;
  Settings.He := Association.UseHe;
  Settings.ShortPreamble := (Association.Capability and $20) <> 0;
  Settings.ShortSlot := (Association.Capability and $400) <> 0;
  Settings.BeaconInterval := Association.BeaconInterval;
  Settings.DtimPeriod := Association.DtimPeriod;
  if Association.UseHe then
    FindBssColor(Association.BssElements, Association.BssElementsLength, Settings.BssColor,
      Settings.BssColorEnabled);
  LinkAssociated(Settings, Link);
  if not SendLink(Device, 'LINK_CONFIG associated', Link) then
    Exit;
  FinishAssociation(Device, Association);
  Result := True;
end;

procedure IntelPortAuthorized(Context: Pointer; Authorized: Boolean);
begin
end;

{ --- Transmit -------------------------------------------------------------------- }

function HeaderLengthOf(Frame: PByte): Integer;
begin
  Result := 24;
  if ((Frame[0] and $0C) = $08) and ((Frame[0] and $80) <> 0) then
    Inc(Result, 2);
  if ((Frame[1] and $03) = $03) then
    Inc(Result, 6);
end;

function Transmit(Device: PIntelDevice; Queue: PTransmitQueue; Frame: PByte; Length: Integer;
  Flags: Word): Boolean;
var
  HeaderLength, CommandLength: Integer;
  Command: PByte;
begin
  Result := False;
  if not Device^.Running or not Queue^.Active or (Length < 24) then
    Exit;
  HeaderLength := HeaderLengthOf(Frame);
  if HeaderLength > Length then
    Exit;
  Command := @Device^.TransmitCommand[0];
  CommandLength := EncodeTransmitCommand(Command, Frame, Length, HeaderLength, Flags, 0);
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

function TransmitManagementFrame(Device: PIntelDevice; Frame: PByte; Length: Integer): Boolean;
var
  Flags: Word;
begin
  Flags := TxFlagHighPriority or TxFlagEncryptionOff;
  { A unicast robust frame to the access point once MFP is in force and
    the pairwise key is in: the firmware protects it with that key (CCMP
    or GCMP header and MIC), as for data, when the Protected bit is set.
    Group-addressed robust frames would need BIP, which a station does
    not send. }
  if (Length >= 24) and Device^.ManagementProtection and Device^.PairwiseKey and ((Frame[4] and 1) = 0) and
    IsRobustManagement(Frame, Length) then
  begin
    Frame[1] := Frame[1] or $40;
    Flags := TxFlagHighPriority;
  end;
  Result := Transmit(Device, @Device^.ManagementQueue, Frame, Length, Flags);
end;

function IntelTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
begin
  Result := TransmitManagementFrame(PIntelDevice(Context), Frame, Length);
end;

function IntelTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Device: PIntelDevice;
  TxFlags: Word;
  Copy: array[0..63] of Byte;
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
  if (Flags and TransmitEapol) <> 0 then
    TxFlags := TxFlags or TxFlagHighPriority;
  { Everything goes through the TID 0 queue: its QoS control says so. }
  HeaderLength := HeaderLengthOf(Frame);
  if ((Frame[0] and $80) <> 0) and (HeaderLength <= SizeOf(Copy)) and (Length >= HeaderLength) then
    Frame[HeaderLength - 2] := Frame[HeaderLength - 2] and $F0;
  Result := Transmit(Device, @Device^.DataQueue, Frame, Length, TxFlags);
  if not Device^.DataQueue.Active then
    Result := True;
end;

{ --- Keys, radio, power ------------------------------------------------------------- }

function IntelSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Device: PIntelDevice;
  Buffer: TCommandBuffer;
  Sequence: QWord;
  Index: Integer;
begin
  Device := PIntelDevice(Context);
  Result := False;
  if not Device^.Running or not Device^.StationAdded then
    Exit;
  Sequence := 0;
  for Index := 5 downto 0 do
    Sequence := (Sequence shl 8) or Key.ReceiveSequence[Index];
  if not Device^.MldApi then
  begin
    if not LegacySetKey(Device, Key) then
      Exit;
  end
  else if not Send(Device, GroupDataPath, CommandSecurityKey, Buffer, EncodeSecurityKey(@Buffer[0],
    1 shl AccessPointStationId, Key.KeyIndex, Key.Cipher, Key.Kind <> 1, @Key.Key[0], Key.KeyLength, Sequence)) then
    Exit;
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
  { Removing the station (IntelLeave) removes its keys in the firmware. }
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
  Buffer: TCommandBuffer;
begin
  Device := PIntelDevice(Context);
  Device^.PowerSave := Enabled and Device^.PowerSaveAllowed;
  if Device^.Running and Device^.StationAdded then
    Send(Device, GroupLong, CommandMacPowerTable, Buffer, EncodeMacPower(@Buffer[0], Device^.PowerSave, 30));
end;

procedure IntelGetLinkInfo(Context: Pointer; out Info: TWirelessLinkInfo);
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.SignalDbm := PIntelDevice(Context)^.LastSignal;
end;

end.
