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
  The Qualcomm 802.11ax driver (ath11k, Linux 7.3.7's
  drivers/net/wireless/ath/ath11k pci.c, pcic.c, mhi.c, core.c, qmi.c)
  for QCA6390 (17cb:1101), WCN6855 with its QCA2066 and QCA6698AQ
  variants (17cb:1103) and QCN9074 (17cb:1104): the PCI claim (BAR 0,
  a 36-bit DMA mask, one MSI), the revision read, the hardware
  parameters, the MHI controller on BAR 0 with amss.bin (or
  firmware-2.bin's image), ath11k_pci_power_up (the software reset,
  ASPM off, MHI to mission mode), the IPC router on the IPCR channels
  and the QMI conversation up to the firmware's ready indication: the
  firmware memory, the regulatory database, the board data from
  board-2.bin and M3.

  What comes after firmware ready (ath11k_core_qmi_firmware_ready: the
  WLAN configuration with the copy engine tables and shadow registers,
  the copy engines, HAL rings, HTC, WMI, the data path and the adapter)
  is not written yet; the driver says so and leaves the chip with its
  firmware running. ath11k.disable leaves the chips alone;
  ath11k.stage=1 stops after the probe, 2 after MHI's mission mode.

  One thread does everything: the interrupt queues a deferred call
  that wakes it, and its waits run MHI's rings (Mhi.Host) and so the
  router (Qualcomm.Qrtr) and the QMI client (QualcommWireless.Qmi).
}
unit Drivers.QualcommWireless;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterQualcommWirelessDriver;

implementation

uses
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.Clock,
  Kernel.Random,
  Kernel.Events,
  Kernel.Threads,
  Kernel.DeferredCalls,
  Kernel.LedgerOwners,
  Kernel.Arch.TrapFrame,
  Io.Pci,
  Io.Dma,
  Io.NodeDma,
  Io.Firmware,
  Firmware.ReportTables,
  Abi.SystemCalls,
  Io.PciMessageInterrupts,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Processes.Thread,
  Debug.Output,
  Runtime.Memory,
  Mhi.Definitions,
  Mhi.Host,
  Qualcomm.Qrtr,
  QualcommWireless.HardwareTables,
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Hardware,
  QualcommWireless.Qmi,
  QualcommWireless.Hal,
  QualcommWireless.CopyEngine,
  QualcommWireless.Htc,
  QualcommWireless.Htt,
  QualcommWireless.Wmi,
  QualcommWireless.DataPath,
  QualcommWireless.WmiCommands,
  QualcommWireless.WmiEvents,
  QualcommWireless.Mac,
  QualcommWireless.DataPathTransmit,
  QualcommWireless.DataPathReceive,
  QualcommWireless.ReceiveQueues,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  Wireless.AdapterRemoval;

const
  StageProbe = 1;
  StageMissionMode = 2;
  StageFull = 9;
  MaximumDmaBuffers = 640;
  { af_qrtr.c's msecs_to_jiffies(100) for the say_hello work. }
  QrtrHelloRetryMilliseconds = 100;
  ThreadStackBytes = 256 * 1024;
  ThreadEndMilliseconds = 25000;
  FirmwareReadyMilliseconds = 30000;
  FirmwareNameBytes = 100;
  PciExpressLinkControl = $10;
  PciExpressLinkControlAspm = $3;
  ErrorNoDevice = -19;
  PciSubsystemVendorOffset = $2C;
  PciSubsystemOffset = $2E;
  { The RX buffers (DP_RX_BUFFER_SIZE each, 128-byte aligned): carved
    from DMA chunks of ReceiveChunkBuffers. }
  ReceiveChunkBuffers = 32;
  MaximumReceiveChunks = 256;
  { How long a routine of the wireless layer waits for the thread. }
  RequestMilliseconds = 30000;
  { The thread's wait between its timers' checks. }
  StationPollMilliseconds = 100;
  { TQualcommDevice.RequestKind. }
  RequestNone = 0;
  RequestScan = 1;
  RequestCancelScan = 2;

type
  TFirmwareFetch = record
    Done: TEvent;
    Data: PByte;
    Size: QWord;
    Index: LongInt;
  end;
  PFirmwareFetch = ^TFirmwareFetch;

  TReceiveChunk = record
    Memory: PByte;
    Bus: QWord;
    Used: LongWord;
  end;

  TQualcommDevice = record
    Pci: PPciDevice;
    Node: PDeviceNode;
    Stage: Integer;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    Access: TAth11kRegisterAccess;
    HardwareRevision: LongWord;
    Parameters: PAth11kHardwareParameters;
    MsiConfiguration: PAth11kMsiConfiguration;
    MessageInterrupt: Boolean;
    InterruptCall: TDeferredCall;
    InterruptEvent: TEvent;
    ThreadEnded: TEvent;
    ThreadRunning: Boolean;
    Stopping: Boolean;
    MhiRegistered: Boolean;
    MhiPoweredUp: Boolean;
    TransferPrepared: Boolean;
    PreviousCallback: LongWord;
    LinkControl: Word;
    AspmRestore: Boolean;
    AmssFile: PByte;
    AmssFileSize: QWord;
    DmaBuffers: array[0..MaximumDmaBuffers - 1] of TDmaBuffer;
    Mhi: TMhiController;
    Qmi: TAth11kQmi;
    Tables: ^TAth11kParameterTables;
    MsiAddress: QWord;
    MsiData: LongWord;
    HalReady: Boolean;
    EnginesReady: Boolean;
    FirmwareStarted: Boolean;
    Hal: TAth11kHal;
    Engines: TAth11kCopyEngines;
    Htc: TAth11kHtc;
    Htt: TAth11kHtt;
    Wmi: TAth11kWmi;
    DataPath: TAth11kDataPath;
    ReceiveChunks: array[0..MaximumReceiveChunks - 1] of TReceiveChunk;
    { The data path at run time (dp_tx.c, dp_rx.c) once the pdevs are
      allocated; TransmitLock is the TCL rings' and the slots'. }
    Transmit: TAth11kDpTransmit;
    Receive: TAth11kDpReceive;
    TransmitLock: TSpinLock;
    DataPathRunning: Boolean;
    HttUnhandled: QWord;
    PpduStatsMessages: QWord;
    { The radio (mac.c) once WMI is up; a regulatory event that came
      before it, kept (ab->reg_info_store). }
    Mac: TAth11kMac;
    MacReady: Boolean;
    EarlyRegulatoryValid: Boolean;
    EarlyRegulatory: TAth11kRegulatoryInfo;
    EventTable: array[0..WmiTagMax - 1] of Pointer;
    Wireless: PWirelessDevice;
    { The wireless layer's routines hand their work to the thread: one at
      a time (RequestMutex), RequestPending until the thread is done. }
    RunLoop: Boolean;
    RequestMutex: TMutex;
    RequestDone: TEvent;
    RequestPending: Boolean;
    RequestKind: Integer;
    RequestResult: Boolean;
    RequestScanParameters: TWirelessScanRequest;
  end;
  PQualcommDevice = ^TQualcommDevice;

{ --- Logging ----------------------------------------------------------------------- }

procedure SayDevice(Device: PQualcommDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('ath11k');
  DebugWriteHex(Device^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Pci^.FunctionNumber);
  DebugWrite(' 17cb:');
  DebugWriteHex(Device^.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure Report(Device: PQualcommDevice; Text: PChar);
begin
  SayDevice(Device, Text);
  SayEnd;
end;

procedure ReportNumber(Device: PQualcommDevice; Text: PChar; Value: Int64);
begin
  SayDevice(Device, Text);
  DebugWriteSignedDecimal(Value);
  SayEnd;
end;

function StageOption: Integer;
var
  Value: array[0..7] of Char;
begin
  Result := StageFull;
  if GetKernelOptionValue('ath11k.stage', @Value[0], SizeOf(Value)) and (Value[0] in ['1'..'9']) then
    Result := Ord(Value[0]) - Ord('0');
end;

{ --- Registers, interrupts and DMA ------------------------------------------------ }

function BarRead(Context: Pointer; Offset: LongWord): LongWord;
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if Offset + 4 > Device^.RegistersBytes then
    Exit($FFFFFFFF);
  Result := PLongWord(Device^.Registers + Offset)^;
end;

procedure BarWrite(Context: Pointer; Offset, Value: LongWord);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if Offset + 4 > Device^.RegistersBytes then
    Exit;
  PLongWord(Device^.Registers + Offset)^ := Value;
end;

{ mdelay, on the driver's thread. }
procedure Delay(Context: Pointer; Milliseconds: LongWord);
var
  Device: PQualcommDevice;
  Unused: TEvent;
begin
  Device := PQualcommDevice(Context);
  InitializeEvent(Unused, EventKindNotification, False);
  WaitForEventWithOptions(Unused, Milliseconds, False);
  if Device = nil then
    Exit;
end;

{ The MSI handler. Interrupt level: the deferred call only. }
procedure HandleInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PQualcommDevice(Context)^.InterruptCall);
end;

procedure InterruptRoutine(Context: Pointer);
begin
  SignalEvent(PQualcommDevice(Context)^.InterruptEvent);
end;

function AllocateDma(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
var
  Device: PQualcommDevice;
  Index: Integer;
begin
  Device := PQualcommDevice(Context);
  BusAddress := 0;
  for Index := 0 to MaximumDmaBuffers - 1 do
    if Device^.DmaBuffers[Index].Address = nil then
    begin
      if not AllocateDmaBuffer(Device^.Dma, Size, DmaShared, Device^.DmaBuffers[Index]) then
        Exit(nil);
      BusAddress := Device^.DmaBuffers[Index].DeviceAddress;
      Exit(Device^.DmaBuffers[Index].Address);
    end;
  Result := nil;
end;

procedure FreeDma(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
var
  Device: PQualcommDevice;
  Index: Integer;
begin
  Device := PQualcommDevice(Context);
  for Index := 0 to MaximumDmaBuffers - 1 do
    if Device^.DmaBuffers[Index].Address = Memory then
    begin
      FreeDmaBuffer(Device^.DmaBuffers[Index]);
      Device^.DmaBuffers[Index].Address := nil;
      Exit;
    end;
end;

{ --- Firmware files ---------------------------------------------------------------- }

procedure FirmwareDelivered(Context: Pointer; Data: PByte; Size: QWord; NameIndex: LongInt);
var
  Fetch: PFirmwareFetch;
begin
  Fetch := PFirmwareFetch(Context);
  Fetch^.Data := Data;
  Fetch^.Size := Size;
  Fetch^.Index := NameIndex;
  SignalEvent(Fetch^.Done);
end;

function LoadFirmware(Context: Pointer; Path: PChar; out Data: PByte; out Size: PtrUInt): Boolean;
var
  Device: PQualcommDevice;
  Request: TFirmwareFetch;
  Names: array[0..0] of PChar;
begin
  Device := PQualcommDevice(Context);
  Data := nil;
  Size := 0;
  InitializeEvent(Request.Done, EventKindNotification, False);
  Request.Data := nil;
  Request.Size := 0;
  Request.Index := -1;
  Names[0] := Path;
  RequestDeviceFirmware(Device^.Node, @Names[0], 1, 0, @FirmwareDelivered, @Request);
  while WaitForEventWithOptions(Request.Done, 100, False) <> WaitSignaled do
    if Device^.Stopping and (WithdrawFirmwareRequests(@Request) > 0) then
      Exit(False);
  if (Request.Data = nil) or (Request.Index < 0) then
    Exit(False);
  Data := Request.Data;
  Size := Request.Size;
  Result := True;
end;

procedure ReleaseFirmwareFile(Context: Pointer; Data: PByte; Size: PtrUInt);
begin
  if Data <> nil then
    ReleaseFirmware(Data);
end;

{ --- MHI's platform ---------------------------------------------------------------- }

function MhiRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := BarRead(Context, Offset);
end;

procedure MhiWrite(Context: Pointer; Offset, Value: LongWord);
begin
  BarWrite(Context, Offset, Value);
end;

procedure MhiIdle(Context: Pointer; Milliseconds: LongWord);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if Device^.MessageInterrupt then
    WaitForEventWithOptions(Device^.InterruptEvent, Milliseconds, False)
  else
    Delay(Context, Milliseconds);
end;

function MhiMilliseconds(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

function MhiRandom(Context: Pointer): LongWord;
begin
  Result := LongWord(RandomQWord);
end;

{ ath11k_mhi_op_status_cb. }
procedure MhiStatus(Context: Pointer; Reason: LongWord);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  case Reason of
    MhiCallbackSystemError:
      Report(Device, 'firmware crashed: MHI_CB_SYS_ERROR');
    MhiCallbackRamDump:
      if Device^.PreviousCallback <> MhiCallbackRamDump then
        Report(Device, 'firmware crashed: MHI_CB_EE_RDDM (recovery is not written yet)');
  end;
  Device^.PreviousCallback := Reason;
end;

{ qcom_mhi_qrtr_dl_callback. }
procedure MhiReceived(Context: Pointer; Channel: LongWord; Data: PByte; Length: LongWord; Status: Integer);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if (Status = 0) and (Channel = Ath11kIpcrInbound) then
    Ath11kQmiReceive(Device^.Qmi, Data, Length);
end;

procedure MhiReport(Context: Pointer; Text: PChar; Value: Int64);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  SayDevice(Device, 'mhi: ');
  DebugWrite(Text);
  DebugWrite(' ');
  DebugWriteSignedDecimal(Value);
  SayEnd;
end;

{ --- QMI's platform ---------------------------------------------------------------- }

procedure QmiPump(Context: Pointer; Milliseconds: LongWord);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  MhiService(Device^.Mhi);
  MhiIdle(Context, Milliseconds);
  MhiService(Device^.Mhi);
end;

{ qcom_mhi_qrtr_send. }
function QmiTransmit(Context: Pointer; Data: PByte; Length: LongWord): Integer;
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  Result := MhiQueueTransfer(Device^.Mhi, Ath11kIpcrOutbound, Data, Length);
end;

procedure QmiReport(Context: Pointer; Text: PChar; Value: Int64);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  SayDevice(Device, Text);
  if Value <> -1 then
  begin
    DebugWrite(' 0x');
    DebugWriteHex(QWord(Value), 1);
  end;
  SayEnd;
end;

{ ath11k_core_check_smbios: the board variant and country of the
  platform's SMBIOS table; the device's name for the calibration file. }
procedure CheckSmbios(Device: PQualcommDevice);
const
  Digits: PChar = '0123456789abcdef';
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Name: PChar;

  procedure Hex(Value: LongWord; Count: Integer; var At: Integer);
  var
    Index: Integer;
  begin
    for Index := Count - 1 downto 0 do
    begin
      Name[At] := Digits[(Value shr (4 * Index)) and $F];
      Inc(At);
    end;
  end;

var
  At: Integer;
begin
  { dev_name: "%04x:%02x:%02x.%d", for cal-pci-<name>.bin. }
  Name := @Device^.Qmi.DeviceName[0];
  At := 0;
  Hex(Device^.Pci^.Segment, 4, At);
  Name[At] := ':';
  Inc(At);
  Hex(Device^.Pci^.Bus, 2, At);
  Name[At] := ':';
  Inc(At);
  Hex(Device^.Pci^.Device, 2, At);
  Name[At] := '.';
  Name[At + 1] := Char(Ord('0') + (Device^.Pci^.FunctionNumber and 7));
  Name[At + 2] := #0;
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Ath11kQmiCheckSmbios(Device^.Qmi, nil, 0)
  else
    Ath11kQmiCheckSmbios(Device^.Qmi, Table, Header.TableLength);
  if Device^.Qmi.SmbiosBoardDataExtension[0] <> #0 then
  begin
    SayDevice(Device, 'smbios bdf variant: ');
    DebugWrite(@Device^.Qmi.SmbiosBoardDataExtension[0]);
    SayEnd;
  end;
end;

{ --- HAL, copy engines and HTC's platform ------------------------------------------ }

function HalRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := Ath11kRead32(PQualcommDevice(Context)^.Access, Offset);
end;

procedure HalWrite(Context: Pointer; Offset, Value: LongWord);
begin
  Ath11kWrite32(PQualcommDevice(Context)^.Access, Offset, Value);
end;

function AllocateMemory(Context: Pointer; Size: PtrUInt): Pointer;
begin
  Result := AllocateZeroedKernelMemory(Size);
end;

procedure FreeMemory(Context: Pointer; Memory: Pointer);
begin
  FreeKernelMemory(Memory);
end;

{ The copy engines' receive: HTC's (ath11k_htc_rx_completion_handler);
  HTT's target-to-host messages on CE5 wait for the data path. }
procedure EngineReceive(Context: Pointer; Pipe: Integer; Handler: LongWord; Data: PByte; Length: LongWord);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if Handler = Ath11kCopyEngineHandlerHtcRxCompletionHandler then
    Ath11kHtcReceive(Device^.Htc, Data, Length)
  else if Handler = Ath11kCopyEngineHandlerDpHttHtcT2hMsgHandler then
    { CE5's recv_cb: ath11k_dp_htt_htc_t2h_msg_handler, no HTC header. }
    Ath11kHttReceive(Device^.Htt, Data, Length);
end;

{ ath11k_dp_service_srng for every group of the one MSI: the TCL
  completion rings, the WBM error ring, the REO destination rings; then
  the shadow timers. }
procedure ServiceDataPath(Device: PQualcommDevice);
var
  Ring: Integer;
begin
  for Ring := 0 to Integer(Device^.DataPath.HalParameters^.TransmitRingCount) - 1 do
    Ath11kDpTransmitCompletion(Device^.Transmit, Ring);
  Ath11kDpProcessWbmErrors(Device^.Receive, Ath11kReceiveBudget);
  for Ring := 0 to DpReoDstRingMax - 1 do
    Ath11kDpProcessReceive(Device^.Receive, Ring, Ath11kReceiveBudget);
  Ath11kDpShadowTimers(Device^.Transmit, UptimeMilliseconds);
end;

function HtcSend(Context: Pointer; Pipe: Integer; Data: PByte; Length: LongWord; TransferId: Word): Integer;
begin
  Result := Ath11kCopyEngineSend(PQualcommDevice(Context)^.Engines, Pipe, Data, Length, TransferId);
end;

{ The interrupt's work on the thread: MHI (the router), then every copy
  engine (one MSI is shared by all of them). }
procedure HtcPump(Context: Pointer; Milliseconds: LongWord);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  QmiPump(Context, Milliseconds);
  if Device^.EnginesReady then
    Ath11kCopyEngineServiceAll(Device^.Engines);
  if Device^.DataPathRunning then
    ServiceDataPath(Device);
end;

procedure HtcPollSendCompleted(Context: Pointer; Pipe: Integer);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if (Pipe >= 0) and (Pipe < Device^.Engines.Count) and
    ((Device^.Engines.Pipes[Pipe].AttributeFlags and CeAttrDisIntr) <> 0) then
    Ath11kCopyEngineService(Device^.Engines, Pipe);
end;

function HtcMilliseconds(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

{ --- The data path's platform -------------------------------------------------------- }

function ReceiveBufferAllocate(Context: Pointer; out BusAddress: QWord): PByte;
var
  Device: PQualcommDevice;
  Chunk: ^TReceiveChunk;
  Index, Slot: Integer;
begin
  Device := PQualcommDevice(Context);
  BusAddress := 0;
  for Index := 0 to MaximumReceiveChunks - 1 do
  begin
    Chunk := @Device^.ReceiveChunks[Index];
    if Chunk^.Memory = nil then
    begin
      Chunk^.Memory := AllocateDma(Device, ReceiveChunkBuffers * DpRxBufferSize, Chunk^.Bus);
      if Chunk^.Memory = nil then
        Exit(nil);
      Chunk^.Used := 0;
    end;
    if Chunk^.Used <> High(LongWord) then
      for Slot := 0 to ReceiveChunkBuffers - 1 do
        if (Chunk^.Used and (LongWord(1) shl Slot)) = 0 then
        begin
          Chunk^.Used := Chunk^.Used or (LongWord(1) shl Slot);
          BusAddress := Chunk^.Bus + QWord(Slot) * DpRxBufferSize;
          Exit(Chunk^.Memory + Slot * DpRxBufferSize);
        end;
  end;
  Result := nil;
end;

procedure ReceiveBufferFree(Context: Pointer; Data: PByte; BusAddress: QWord);
var
  Device: PQualcommDevice;
  Chunk: ^TReceiveChunk;
  Index: Integer;
begin
  Device := PQualcommDevice(Context);
  for Index := 0 to MaximumReceiveChunks - 1 do
  begin
    Chunk := @Device^.ReceiveChunks[Index];
    if (Chunk^.Memory <> nil) and (Data >= Chunk^.Memory) and
      (Data < Chunk^.Memory + ReceiveChunkBuffers * DpRxBufferSize) then
    begin
      Chunk^.Used := Chunk^.Used and not (LongWord(1) shl ((Data - Chunk^.Memory) div DpRxBufferSize));
      Exit;
    end;
  end;
end;

procedure ReceiveChunksRelease(Device: PQualcommDevice);
var
  Index: Integer;
begin
  for Index := 0 to MaximumReceiveChunks - 1 do
    if Device^.ReceiveChunks[Index].Memory <> nil then
    begin
      FreeDma(Device, Device^.ReceiveChunks[Index].Memory, ReceiveChunkBuffers * DpRxBufferSize,
        Device^.ReceiveChunks[Index].Bus);
      Device^.ReceiveChunks[Index].Memory := nil;
    end;
end;

function DataPathHttSend(Context: Pointer; Data: PByte; Length: LongWord): Integer;
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  Result := Ath11kHtcSend(Device^.Htc, Device^.Htt.EndpointId, Data, Length);
end;

{ ath11k_dp_alloc's ab->dp before the first ring. }
{ ath11k_dp_htt_htc_t2h_msg_handler's messages other than the
  version's. }
procedure HttMessage(Context: Pointer; MessageType: LongWord; Data: PByte; Length: LongWord);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if not Device^.DataPathRunning then
    Exit;
  if Ath11kDpHttPeerMessage(Device^.Transmit, MessageType, Data, Length) then
    Exit;
  case MessageType of
    HttT2hMsgTypePpduStatsInd:
      { ath11k_htt_pull_ppdu_stats: the per-peer rates are not read yet. }
      Inc(Device^.PpduStatsMessages);
    HttT2hMsgTypePktlog, HttT2hMsgTypeExtStatsConf, HttT2hMsgTypeBkpressureEventInd:
      { debugfs, pktlog and the back-pressure report only. };
  else
    Inc(Device^.HttUnhandled);
    ReportNumber(Device, 'htt event not handled: ', MessageType);
  end;
end;

function DataPathLock(Context: Pointer): LongWord;
begin
  Result := AcquireSpinLock(PQualcommDevice(Context)^.TransmitLock);
end;

procedure DataPathUnlock(Context: Pointer; Previous: LongWord);
begin
  ReleaseSpinLock(PQualcommDevice(Context)^.TransmitLock, TPriorityLevel(Previous));
end;

function DataPathMilliseconds(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

procedure DataPathRoomAgain(Context: Pointer);
begin
  if PQualcommDevice(Context)^.Wireless <> nil then
    WirelessTransmitReady(PQualcommDevice(Context)^.Wireless);
end;

procedure DataPathReport(Context: Pointer; Text: PChar; Value: Int64);
begin
  ReportNumber(PQualcommDevice(Context), Text, Value);
end;

{ ath11k_dp_rx_deliver_msdu: the frame to the wireless layer with
  ieee80211_rx_status's flags as the layer has them. }
procedure DataPathDeliver(Context: Pointer; Frame: PByte; Length: LongWord; const Info: TAth11kReceiveInfo);
var
  Device: PQualcommDevice;
  Receive: TWirelessReceiveInfo;
begin
  Device := PQualcommDevice(Context);
  if Device^.Wireless = nil then
    Exit;
  ZeroMemory(@Receive, SizeOf(Receive));
  Receive.Frequency := Info.Frequency;
  if (Info.Flags and Ath11kReceiveDecrypted) <> 0 then
  begin
    Receive.Flags := ReceiveDecrypted;
    if (Info.Flags and Ath11kReceivePnValidated) <> 0 then
      Receive.Flags := Receive.Flags or ReceiveReplayChecked;
    if (Info.Flags and Ath11kReceiveIvStripped) = 0 then
      Receive.Flags := Receive.Flags or ReceiveSecurityHeaderPresent;
  end;
  WirelessFrameReceived(Device^.Wireless, Frame, Length, Receive);
end;

{ The transmit and receive sides of the data path at run time, once the
  pdevs are allocated. }
function StartDataPath(Device: PQualcommDevice): Integer;
var
  TransmitPlatform: TAth11kDpTransmitPlatform;
  ReceivePlatform: TAth11kDpReceivePlatform;
begin
  InitializeSpinLock(Device^.TransmitLock);
  ZeroMemory(@TransmitPlatform, SizeOf(TransmitPlatform));
  TransmitPlatform.Context := Device;
  TransmitPlatform.Lock := @DataPathLock;
  TransmitPlatform.Unlock := @DataPathUnlock;
  TransmitPlatform.Milliseconds := @DataPathMilliseconds;
  TransmitPlatform.RoomAgain := @DataPathRoomAgain;
  TransmitPlatform.Report := @DataPathReport;
  Result := Ath11kDpTransmitInitialize(Device^.Transmit, TransmitPlatform, @Device^.DataPath);
  if Result <> 0 then
    Exit;
  ZeroMemory(@ReceivePlatform, SizeOf(ReceivePlatform));
  ReceivePlatform.Context := Device;
  ReceivePlatform.Deliver := @DataPathDeliver;
  ReceivePlatform.Report := @DataPathReport;
  Ath11kDpReceiveInitialize(Device^.Receive, ReceivePlatform, @Device^.DataPath, @Device^.Transmit,
    Device^.Tables^.Operations, Device^.Parameters^.HalDescriptorSize);
  Device^.DataPathRunning := True;
  Result := 0;
end;

function PpduStatsRequest(Context: Pointer): Integer;
begin
  Result := Ath11kDpPpduStatsRequest(PQualcommDevice(Context)^.DataPath, 0, HttPpduStatsTagDefault);
end;

procedure InitializeDataPath(Device: PQualcommDevice);
var
  Platform: TAth11kDpPlatform;
  VectorCount, UserBaseData, BaseVector: LongWord;
begin
  ZeroMemory(@Platform, SizeOf(Platform));
  Platform.Context := Device;
  Platform.AllocateDma := @AllocateDma;
  Platform.FreeDma := @FreeDma;
  Platform.AllocateMemory := @AllocateMemory;
  Platform.FreeMemory := @FreeMemory;
  Platform.AllocateReceiveBuffer := @ReceiveBufferAllocate;
  Platform.FreeReceiveBuffer := @ReceiveBufferFree;
  Platform.HttSend := @DataPathHttSend;
  { ath11k_dp_srng_msi_setup's ath11k_get_user_msi_vector(ab, "DP"). }
  VectorCount := 0;
  UserBaseData := 0;
  if not (Device^.MessageInterrupt and Ath11kUserMsiAssignment(Device^.MsiConfiguration, 'DP', Device^.MsiData,
    VectorCount, UserBaseData, BaseVector)) then
    VectorCount := 0;
  Ath11kDpInitialize(Device^.DataPath, Platform, @Device^.Hal, Device^.Parameters, Device^.Tables^, VectorCount,
    UserBaseData, Device^.MsiAddress);
end;

{ ath11k_pci_alloc_msi's ab->pci.msi: what the MSI capability holds. }
procedure ReadMessageAddress(Device: PQualcommDevice);
var
  Capability: Word;
  Control: Word;
begin
  Device^.MsiAddress := 0;
  Device^.MsiData := 0;
  Capability := FindPciCapability(Device^.Pci, PciCapabilityMessageInterrupts);
  if Capability = 0 then
    Exit;
  Control := PciRead16(Device^.Pci, Capability + 2);
  Device^.MsiAddress := PciRead32(Device^.Pci, Capability + 4);
  if (Control and $80) <> 0 then
  begin
    Device^.MsiAddress := Device^.MsiAddress or (QWord(PciRead32(Device^.Pci, Capability + 8)) shl 32);
    Device^.MsiData := PciRead16(Device^.Pci, Capability + $C);
  end
  else
    Device^.MsiData := PciRead16(Device^.Pci, Capability + 8);
end;

{ ath11k_pci_probe's ath11k_hal_srng_init and ath11k_ce_alloc_pipes. }
function PrepareRings(Device: PQualcommDevice): Integer;
var
  HalPlatform: TAth11kHalPlatform;
  EnginePlatform: TAth11kCopyEnginePlatform;
  Index: Integer;
  VectorCount, UserBaseData, BaseVector: LongWord;
begin
  Device^.Tables := nil;
  for Index := 0 to Ath11kHardwareParameterCount - 1 do
    if @Ath11kHardwareParameterTable[Index] = Device^.Parameters then
      Device^.Tables := @Ath11kParameterTableIndexes[Index];
  if (Device^.Tables = nil) or (Device^.Tables^.HostCopyEngineTable < 0) then
    Exit(Ath11kHalErrorInvalid);
  ZeroMemory(@HalPlatform, SizeOf(HalPlatform));
  HalPlatform.Context := Device;
  HalPlatform.ReadRegister := @HalRead;
  HalPlatform.WriteRegister := @HalWrite;
  HalPlatform.AllocateDma := @AllocateDma;
  HalPlatform.FreeDma := @FreeDma;
  Result := Ath11kHalInitialize(Device^.Hal, HalPlatform, Device^.Parameters^.RegisterTable,
    Device^.Parameters^.SupportsShadowRegisters);
  if Result <> 0 then
    Exit;
  Device^.HalReady := True;
  ZeroMemory(@EnginePlatform, SizeOf(EnginePlatform));
  EnginePlatform.Context := Device;
  EnginePlatform.AllocateDma := @AllocateDma;
  EnginePlatform.FreeDma := @FreeDma;
  EnginePlatform.AllocateMemory := @AllocateMemory;
  EnginePlatform.FreeMemory := @FreeMemory;
  EnginePlatform.Receive := @EngineReceive;
  Result := Ath11kCopyEngineAllocatePipes(Device^.Engines, EnginePlatform, @Device^.Hal,
    Ath11kCopyEngineAttributeTables[Device^.Tables^.HostCopyEngineTable], Device^.Parameters^.CopyEngineCount,
    Device^.Parameters^.CreditFlow);
  if Result <> 0 then
    Exit;
  if Device^.MessageInterrupt and Ath11kUserMsiAssignment(Device^.MsiConfiguration, 'CE', Device^.MsiData,
    VectorCount, UserBaseData, BaseVector) then
    Ath11kCopyEngineSetMessageInterrupt(Device^.Engines, Device^.MsiAddress, UserBaseData, VectorCount);
end;

{ ath11k_core_start from HTC's ready message: ath11k_dp_htt_connect,
  ath11k_wmi_connect, ath11k_htc_start, the service ready wait,
  ath11k_wmi_cmd_init, the unified ready wait, the DBS hardware mode of
  single-pdev chips with two RXDMAs, and HTT's version. }
function StartWmi(Device: PQualcommDevice): Integer;
var
  Parameters: PAth11kHardwareParameters;
  Index: Integer;
begin
  Parameters := Device^.Parameters;
  Result := Ath11kHttConnect(Device^.Htt, @Device^.Htc, Device, @HttMessage);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to connect to HTT: ', Result);
    Exit;
  end;
  Result := Ath11kWmiConnect(Device^.Wmi);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to connect wmi: ', Result);
    Exit;
  end;
  Result := Ath11kHtcStart(Device^.Htc);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to start HTC: ', Result);
    Exit;
  end;
  Result := Ath11kWmiWaitServiceReady(Device^.Wmi);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to receive wmi service ready event: ', Result);
    Exit;
  end;
  { ath11k_mac_allocate's pdevs, ath11k_dp_pdev_pre_alloc, then
    ath11k_dp_pdev_reo_setup. }
  Result := Ath11kDpPdevReoSetup(Device^.DataPath);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to initialize reo destination rings: ', Result);
    Exit;
  end;
  Result := Ath11kWmiCommandInit(Device^.Wmi, Ath11kOperationsWmiInitConfig[Device^.Tables^.Operations],
    Parameters^.VdevCount, Parameters^.PeerCount);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to send wmi init cmd: ', Result);
    Exit;
  end;
  Result := Ath11kWmiWaitUnifiedReady(Device^.Wmi);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to receive wmi unified ready event: ', Result);
    Exit;
  end;
  if Parameters^.SinglePdevOnly and (Parameters^.RxdmaPerPdev > 1) then
  begin
    Result := Ath11kWmiSetHardwareMode(Device^.Wmi, WmiHostHwModeDbs);
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to send dbs mode: ', Result);
      Exit;
    end;
  end;
  Result := Ath11kHttVersionRequest(Device^.Htt);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to send htt version request message: ', Result);
    Exit;
  end;
  SayDevice(Device, 'wmi ready: ');
  for Index := 0 to 5 do
  begin
    if Index > 0 then
      DebugWrite(':');
    DebugWriteHex(Device^.Wmi.MacAddress[Index], 2);
  end;
  DebugWrite(', radios ');
  DebugWriteDecimal(Device^.Wmi.RadioCount);
  DebugWrite(', rf chains ');
  DebugWriteDecimal(Device^.Wmi.TargetCapabilities.NumRfChains);
  DebugWrite(', htt ');
  DebugWriteDecimal(Device^.Htt.TargetMajor);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Htt.TargetMinor);
  SayEnd;
end;

procedure WmiEvent(Context: Pointer; Id: LongWord; Data: PByte; Length: LongWord); forward;

{ ath11k_core_qmi_firmware_ready up to HTC's ready message:
  ath11k_core_start_firmware, ath11k_ce_init_pipes, ath11k_htc_init,
  ath11k_hif_start, ath11k_htc_wait_target. }
function StartWlan(Device: PQualcommDevice): Integer;
var
  HtcPlatform: TAth11kHtcPlatform;
  WmiPlatform: TAth11kWmiPlatform;
begin
  Ath11kCopyEngineShadowConfiguration(Device^.Engines);
  Result := Ath11kQmiFirmwareStart(Device^.Qmi, Ath11kFirmwareModeNormal,
    Ath11kTargetPipeTables[Device^.Tables^.TargetCopyEngineTable], Device^.Parameters^.TargetCopyEngineCount,
    Ath11kServicePipeTables[Device^.Tables^.ServiceMapTable], Device^.Parameters^.ServiceMapLength,
    @Device^.Hal.ShadowRegisterAddress[0], Device^.Hal.ShadowRegisterCount);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to start firmware: ', Result);
    Exit;
  end;
  Device^.FirmwareStarted := True;
  Result := Ath11kCopyEngineInitializePipes(Device^.Engines);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to initialize CE: ', Result);
    Exit;
  end;
  Device^.EnginesReady := True;
  InitializeDataPath(Device);
  Result := Ath11kDpAllocate(Device^.DataPath);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to init DP: ', Result);
    Exit;
  end;
  { ath11k_wmi_attach: the preferred hardware mode HTC's endpoint count
    follows (WMI_HOST_HW_MODE_SINGLE on single-pdev chips with two
    RXDMAs: one WMI endpoint). }
  ZeroMemory(@WmiPlatform, SizeOf(WmiPlatform));
  WmiPlatform.Context := Device;
  WmiPlatform.Event := @WmiEvent;
  Ath11kWmiAttach(Device^.Wmi, WmiPlatform, @Device^.Htc, Device^.Parameters^.CreditFlow,
    Device^.Parameters^.SinglePdevOnly, Device^.Parameters^.RxdmaPerPdev, Device^.Parameters^.MaximumRadios);
  ZeroMemory(@HtcPlatform, SizeOf(HtcPlatform));
  HtcPlatform.Context := Device;
  HtcPlatform.Send := @HtcSend;
  HtcPlatform.Pump := @HtcPump;
  HtcPlatform.Milliseconds := @HtcMilliseconds;
  HtcPlatform.PollSendCompleted := @HtcPollSendCompleted;
  Result := Ath11kHtcInitialize(Device^.Htc, HtcPlatform, Device^.Parameters^.CreditFlow,
    Device^.Parameters^.SupportsShadowRegisters, Ath11kServicePipeTables[Device^.Tables^.ServiceMapTable],
    Device^.Parameters^.ServiceMapLength, Device^.Wmi.PreferredHardwareMode, Device^.Parameters^.MaximumRadios);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to init htc: ', Result);
    Exit;
  end;
  { ath11k_pcic_start: the copy engines' receive buffers. }
  Result := Ath11kCopyEnginePostReceiveBuffers(Device^.Engines);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to post rx buf: ', Result);
    Exit;
  end;
  Result := Ath11kHtcWaitTarget(Device^.Htc);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to connect to HTC: ', Result);
    Exit;
  end;
  SayDevice(Device, 'htc ready: ');
  DebugWriteDecimal(Device^.Htc.TotalTransmitCredits);
  DebugWrite(' credits of ');
  DebugWriteDecimal(Device^.Htc.TargetCreditSize);
  DebugWrite(' bytes');
  SayEnd;
  Result := StartWmi(Device);
end;

{ --- The station ------------------------------------------------------------------- }

{ The events wmi.c hands on: the radio's, or a regulatory channel list
  kept for it until it exists. }
procedure WmiEvent(Context: Pointer; Id: LongWord; Data: PByte; Length: LongWord);
var
  Device: PQualcommDevice;
  Status: Integer;
begin
  Device := PQualcommDevice(Context);
  if Device^.MacReady then
  begin
    Ath11kMacHandleEvent(Device^.Mac, Id, Data, Length);
    Exit;
  end;
  if (Id = WmiRegChanListCcEventid) or (Id = WmiRegChanListCcExtEventid) then
  begin
    Status := Ath11kPullRegulatoryChannelList(Data, Length, @Device^.EventTable[0],
      Id = WmiRegChanListCcExtEventid, Device^.EarlyRegulatory);
    if Status <> 0 then
      ReportNumber(Device, 'failed to extract regulatory info from received event: ', Status)
    else if Device^.EarlyRegulatory.StatusCode <> RegSetCcStatusPass then
      ReportNumber(Device, 'Failed to set the requested Country regulatory setting: ',
        Device^.EarlyRegulatory.StatusCode)
    else
      Device^.EarlyRegulatoryValid := True;
  end;
end;

procedure MacFrame(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if Device^.Wireless <> nil then
    WirelessFrameReceived(Device^.Wireless, Frame, Length, Info);
end;

procedure MacScanFinished(Context: Pointer; Aborted: Boolean);
var
  Device: PQualcommDevice;
begin
  Device := PQualcommDevice(Context);
  if Device^.Wireless <> nil then
    WirelessScanFinished(Device^.Wireless, Aborted);
end;

procedure MacReport(Context: Pointer; Text: PChar; Value: Int64);
begin
  ReportNumber(PQualcommDevice(Context), Text, Value);
end;

function MacMilliseconds(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

function MacRandom(Context: Pointer): LongWord;
begin
  Result := LongWord(RandomQWord);
end;

{ Hands Kind to the thread and waits for it. }
function PostRequest(Device: PQualcommDevice; Kind: Integer; const Scan: TWirelessScanRequest): Boolean;
begin
  Result := False;
  AcquireMutex(Device^.RequestMutex);
  if not Device^.RunLoop or Device^.Stopping then
  begin
    ReleaseMutex(Device^.RequestMutex);
    Report(Device, 'request refused: the device is not running');
    Exit;
  end;
  if Kind = RequestScan then
    Device^.RequestScanParameters := Scan;
  Device^.RequestKind := Kind;
  Device^.RequestResult := False;
  ResetEvent(Device^.RequestDone);
  Device^.RequestPending := True;
  SignalEvent(Device^.InterruptEvent);
  if WaitForEventWithOptions(Device^.RequestDone, RequestMilliseconds, False) <> WaitSignaled then
    Report(Device, 'the thread did not take the request in time')
  else
    Result := Device^.RequestResult;
  ReleaseMutex(Device^.RequestMutex);
end;

var
  NoScan: TWirelessScanRequest;

function QualcommStartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
begin
  Result := PostRequest(PQualcommDevice(Context), RequestScan, Request);
end;

procedure QualcommStopScan(Context: Pointer);
begin
  PostRequest(PQualcommDevice(Context), RequestCancelScan, NoScan);
end;

function QualcommJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
begin
  Report(PQualcommDevice(Context), 'join refused: connecting (vdev start, peers, the data path) is not written yet');
  Result := False;
end;

procedure QualcommLeave(Context: Pointer);
begin
end;

function QualcommAssociated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
begin
  Report(PQualcommDevice(Context), 'association refused: connecting is not written yet');
  Result := False;
end;

procedure QualcommPortAuthorized(Context: Pointer; Authorized: Boolean);
begin
end;

function QualcommTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
begin
  Report(PQualcommDevice(Context), 'management frame refused: management TX by reference is not wired yet');
  Result := False;
end;

function QualcommTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
begin
  { Dispatch level: no logging here; the data path is not written. }
  Result := False;
end;

function QualcommSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
begin
  Report(PQualcommDevice(Context), 'key refused: key installation is not wired yet');
  Result := False;
end;

procedure QualcommRemoveKeys(Context: Pointer);
begin
end;

function QualcommSetRadio(Context: Pointer; Enabled: Boolean): Boolean;
begin
  Result := Enabled;
  if not Enabled then
    Report(PQualcommDevice(Context), 'radio off refused: ath11k_mac_op_stop is not written yet');
end;

procedure QualcommSetPowerSave(Context: Pointer; Enabled: Boolean);
begin
end;

{ The thread's side of a request. }
procedure ServeRequest(Device: PQualcommDevice);
begin
  if not Device^.RequestPending then
    Exit;
  case Device^.RequestKind of
    RequestScan:
      Device^.RequestResult := Ath11kMacStartScan(Device^.Mac, Device^.RequestScanParameters);
    RequestCancelScan:
      begin
        Ath11kMacCancelScan(Device^.Mac);
        Device^.RequestResult := True;
      end;
  end;
  Device^.RequestPending := False;
  SignalEvent(Device^.RequestDone);
end;

{ The wait of the radio's commands: the interrupt's work, events back
  into the radio. }
procedure MacPump(Context: Pointer; Milliseconds: LongWord);
begin
  HtcPump(Context, Milliseconds);
end;

{ ath11k_mac_register and the first ath11k_mac_op_start and
  ath11k_mac_op_add_interface mac80211 makes, then the thread's loop:
  the interrupt's work, the requests, the timers. }
procedure RunStation(Device: PQualcommDevice);
var
  Platform: TAth11kMacPlatform;
  Routines: TWirelessDriverRoutines;
  Capabilities: TWirelessCapabilities;
  Address: TWirelessAddress;
  Status: Integer;
begin
  ZeroMemory(@Platform, SizeOf(Platform));
  Platform.Context := Device;
  Platform.FrameReceived := @MacFrame;
  Platform.ScanFinished := @MacScanFinished;
  Platform.Report := @MacReport;
  Platform.Pump := @MacPump;
  Platform.Milliseconds := @MacMilliseconds;
  Platform.Random := @MacRandom;
  Platform.PpduStatsRequest := @PpduStatsRequest;
  Ath11kMacInitialize(Device^.Mac, Platform, @Device^.Wmi, 0, Device^.Parameters^.SinglePdevOnly,
    Device^.Parameters^.IdlePowerSave, Device^.Parameters^.CurrentCountryCodeSupport);
  { ath11k_regd_update: the rules of the initialization. }
  if Device^.EarlyRegulatoryValid then
    Ath11kMacApplyRegulatory(Device^.Mac, Device^.EarlyRegulatory)
  else
    Report(Device, 'no regulatory channel list came from the firmware; every channel of the phy is kept');
  Device^.MacReady := True;
  if Device^.Parameters^.CurrentCountryCodeSupport and (Device^.Qmi.SmbiosAlpha2[0] <> #0) then
  begin
    Status := Ath11kWmiSetCurrentCountry(Device^.Wmi, 0, Device^.Mac.PdevId, Device^.Qmi.SmbiosAlpha2[0],
      Device^.Qmi.SmbiosAlpha2[1]);
    if Status <> 0 then
      ReportNumber(Device, 'failed set cc code for mac register: ', Status);
  end;
  Status := Ath11kMacStart(Device^.Mac);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'the radio did not start: ', Status);
    Exit;
  end;
  Status := Ath11kMacAddStation(Device^.Mac);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'the station interface was not created: ', Status);
    Exit;
  end;
  Ath11kMacCapabilities(Device^.Mac, Capabilities);
  ZeroMemory(@Routines, SizeOf(Routines));
  Routines.StartScan := @QualcommStartScan;
  Routines.StopScan := @QualcommStopScan;
  Routines.Join := @QualcommJoin;
  Routines.Leave := @QualcommLeave;
  Routines.Associated := @QualcommAssociated;
  Routines.PortAuthorized := @QualcommPortAuthorized;
  Routines.TransmitManagement := @QualcommTransmitManagement;
  Routines.TransmitData := @QualcommTransmitData;
  Routines.SetKey := @QualcommSetKey;
  Routines.RemoveKeys := @QualcommRemoveKeys;
  Routines.SetRadio := @QualcommSetRadio;
  Routines.SetPowerSave := @QualcommSetPowerSave;
  MoveMemory(@Address, @Device^.Mac.Address[0], 6);
  Device^.RunLoop := True;
  Device^.Wireless := RegisterWirelessAdapter(Routines, Device, Address, Device^.Parameters^.Name, Capabilities);
  if Device^.Wireless = nil then
  begin
    Device^.RunLoop := False;
    Report(Device, 'the wireless adapter could not be registered');
    Exit;
  end;
  SayDevice(Device, 'adapter registered: ');
  DebugWriteDecimal(Capabilities.Bands[0].ChannelCount);
  DebugWrite(' + ');
  DebugWriteDecimal(Capabilities.Bands[1].ChannelCount);
  DebugWrite(' + ');
  DebugWriteDecimal(Capabilities.Bands[2].ChannelCount);
  DebugWrite(' channels; scanning only (connecting is not written yet)');
  SayEnd;
  while not Device^.Stopping do
  begin
    HtcPump(Device, StationPollMilliseconds);
    ServeRequest(Device);
    Ath11kMacPoll(Device^.Mac);
  end;
  Device^.RunLoop := False;
  { A request that came as the loop ended is refused. }
  if Device^.RequestPending then
  begin
    Device^.RequestResult := False;
    Device^.RequestPending := False;
    SignalEvent(Device^.RequestDone);
  end;
end;

{ --- Bring-up ---------------------------------------------------------------------- }

{ ath11k_pci_aspm_disable and ath11k_pci_aspm_restore. }
procedure AspmDisable(Device: PQualcommDevice);
var
  Capability: Word;
begin
  Capability := FindPciCapability(Device^.Pci, PciCapabilityExpress);
  if Capability = 0 then
    Exit;
  Device^.LinkControl := PciRead16(Device^.Pci, Capability + PciExpressLinkControl);
  PciWrite16(Device^.Pci, Capability + PciExpressLinkControl,
    Device^.LinkControl and not Word(PciExpressLinkControlAspm));
  Device^.AspmRestore := True;
end;

procedure AspmRestore(Device: PQualcommDevice);
var
  Capability: Word;
  Value: Word;
begin
  if not Device^.AspmRestore then
    Exit;
  Device^.AspmRestore := False;
  Capability := FindPciCapability(Device^.Pci, PciCapabilityExpress);
  if Capability = 0 then
    Exit;
  Value := PciRead16(Device^.Pci, Capability + PciExpressLinkControl) and not Word(PciExpressLinkControlAspm);
  PciWrite16(Device^.Pci, Capability + PciExpressLinkControl,
    Value or (Device^.LinkControl and PciExpressLinkControlAspm));
end;

{ ath11k_mhi_register. }
function RegisterMhi(Device: PQualcommDevice): Integer;
var
  Configuration: TMhiControllerConfiguration;
  Platform: TMhiPlatform;
  Image: PByte;
  ImageSize: PtrUInt;
  Path: array[0..FirmwareNameBytes - 1] of Char;
  Loaded: PByte;
  LoadedSize: PtrUInt;
begin
  if not Ath11kMhiConfiguration(Device^.HardwareRevision, Configuration) then
    Exit(MhiErrorInvalid);
  Image := Ath11kQmiAmssImage(Device^.Qmi, ImageSize);
  if Image = nil then
  begin
    Ath11kFirmwarePath(Device^.Parameters, Ath11kAmssFile, @Path[0], SizeOf(Path));
    if not LoadFirmware(Device, @Path[0], Loaded, LoadedSize) then
    begin
      SayDevice(Device, 'could not load ');
      DebugWrite(@Path[0]);
      DebugWrite(' (make wifi-firmware, then make system-disk)');
      SayEnd;
      Exit(ErrorNoDevice);
    end;
    Device^.AmssFile := Loaded;
    Device^.AmssFileSize := LoadedSize;
    Image := Loaded;
    ImageSize := LoadedSize;
  end;
  ZeroMemory(@Platform, SizeOf(Platform));
  Platform.Context := Device;
  Platform.ReadRegister := @MhiRead;
  Platform.WriteRegister := @MhiWrite;
  Platform.AllocateDma := @AllocateDma;
  Platform.FreeDma := @FreeDma;
  Platform.Idle := @MhiIdle;
  Platform.Milliseconds := @MhiMilliseconds;
  Platform.Random := @MhiRandom;
  Platform.Status := @MhiStatus;
  Platform.Received := @MhiReceived;
  Platform.Report := @MhiReport;
  Device^.PreviousCallback := Ath11kMhiCallbackInvalid;
  Result := MhiRegisterController(Device^.Mhi, Configuration, Platform);
  if Result <> 0 then
    Exit;
  Device^.Mhi.RegisterLength := LongWord(Device^.RegistersBytes);
  Ath11kPrepareMhiController(Device^.Mhi, (QWord(1) shl Ath11kPciDmaMask) - 1, Image, ImageSize);
  Device^.MhiRegistered := True;
end;

{ ath11k_pci_power_up with ath11k_mhi_start. }
function PowerUp(Device: PQualcommDevice): Integer;
begin
  Device^.Access.RegisterWindow := 0;
  Device^.Access.DeviceInitDone := False;
  Ath11kSoftwareReset(Device^.Access, True);
  AspmDisable(Device);
  Result := MhiPrepareForPowerUp(Device^.Mhi);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to prepare mhi: ', Result);
    Exit;
  end;
  Result := MhiSyncPowerUp(Device^.Mhi);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to power up mhi: ', Result);
    Exit;
  end;
  Device^.MhiPoweredUp := True;
  if Device^.Parameters^.StaticWindowMap then
    Ath11kSelectStaticWindow(Device^.Access);
end;

{ ath11k_pci_power_down. }
procedure PowerDown(Device: PQualcommDevice);
var
  Index: Integer;
begin
  { ath11k_core_deinit's ath11k_dp_pdev_free, ath11k_dp_pdev_reo_cleanup
    and ath11k_dp_free, after the copy engines stop below. }
  if Device^.EnginesReady then
    Ath11kCopyEngineCleanupPipes(Device^.Engines);
  Device^.EnginesReady := False;
  { ath11k_dp_free's tx_ring buffers (the slots) with the rings. }
  if Device^.DataPathRunning then
  begin
    Device^.DataPathRunning := False;
    Ath11kDpTransmitFlush(Device^.Transmit);
    for Index := 0 to Ath11kMaximumPeers - 1 do
      Ath11kPeerFreeTids(Device^.Transmit, Device^.Transmit.Peers[Index]);
    Ath11kDpTransmitFree(Device^.Transmit);
  end;
  Ath11kDpPdevFree(Device^.DataPath);
  Ath11kDpPdevReoCleanup(Device^.DataPath);
  Ath11kDpFree(Device^.DataPath);
  { ath11k_qmi_firmware_stop. }
  if Device^.FirmwareStarted then
    Ath11kQmiFirmwareStop(Device^.Qmi);
  Device^.FirmwareStarted := False;
  AspmRestore(Device);
  Ath11kForceWake(Device^.Access);
  if Device^.TransferPrepared then
    MhiUnprepareFromTransfer(Device^.Mhi, Ath11kIpcrOutbound, Ath11kIpcrInbound);
  Device^.TransferPrepared := False;
  if Device^.MhiPoweredUp then
  begin
    MhiPowerDown(Device^.Mhi, True);
    MhiUnprepareAfterPowerDown(Device^.Mhi);
  end;
  Device^.MhiPoweredUp := False;
  Device^.Access.DeviceInitDone := False;
  Ath11kSoftwareReset(Device^.Access, False);
end;

function InitializeQmi(Device: PQualcommDevice): Integer;
var
  Platform: TAth11kQmiPlatform;
begin
  ZeroMemory(@Platform, SizeOf(Platform));
  Platform.Context := Device;
  Platform.Pump := @QmiPump;
  Platform.Milliseconds := @MhiMilliseconds;
  Platform.AllocateDma := @AllocateDma;
  Platform.FreeDma := @FreeDma;
  Platform.LoadFirmware := @LoadFirmware;
  Platform.ReleaseFirmware := @ReleaseFirmwareFile;
  Platform.Report := @QmiReport;
  Platform.Transmit := @QmiTransmit;
  Result := Ath11kQmiInitialize(Device^.Qmi, Platform, Device^.Parameters, Device^.Pci^.VendorId,
    Device^.Pci^.DeviceId, PciRead16(Device^.Pci, PciSubsystemVendorOffset), PciRead16(Device^.Pci, PciSubsystemOffset));
end;

procedure RunBringUp(Device: PQualcommDevice);
var
  Status: Integer;
  Deadline: QWord;
begin
  Status := InitializeQmi(Device);
  if Status = 0 then
    CheckSmbios(Device);
  if Status = 0 then
  begin
    Status := PrepareRings(Device);
    if Status <> 0 then
      ReportNumber(Device, 'failed to set up the rings and copy engines: ', Status);
  end;
  if Status = 0 then
    Status := RegisterMhi(Device);
  if Status <> 0 then
    Exit;
  Status := PowerUp(Device);
  if Status <> 0 then
    Exit;
  Report(Device, 'mhi in mission mode');
  if Device^.Stage <= StageMissionMode then
  begin
    Report(Device, 'stopped in mission mode (ath11k.stage)');
    Exit;
  end;
  { qcom_mhi_qrtr_probe: the IPCR channels, then the router's HELLO. }
  Status := MhiPrepareForTransfer(Device^.Mhi, Ath11kIpcrOutbound, Ath11kIpcrInbound);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to start the IPCR channels: ', Status);
    Exit;
  end;
  Device^.TransferPrepared := True;
  Device^.Access.DeviceInitDone := True;
  Deadline := UptimeMilliseconds + FirmwareReadyMilliseconds;
  { qrtr_node_enqueue: a HELLO the full channel refused (-EAGAIN) is
    sent again 100 ms later (the say_hello work), until it goes. }
  Status := QrtrSayHello(Device^.Qmi.Router);
  while (Status = MhiErrorTryAgain) and not Device^.Stopping and (UptimeMilliseconds < Deadline) do
  begin
    QmiPump(Device, QrtrHelloRetryMilliseconds);
    Status := QrtrSayHello(Device^.Qmi.Router);
  end;
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to say hello to the firmware: ', Status);
    Exit;
  end;
  while not Device^.Stopping and not Device^.Qmi.FirmwareReady and not Device^.Qmi.Failed and
    (UptimeMilliseconds < Deadline) do
  begin
    QmiPump(Device, 20);
    Ath11kQmiProcessEvents(Device^.Qmi);
  end;
  if Device^.Qmi.Failed then
  begin
    ReportNumber(Device, 'the firmware conversation failed: ', Device^.Qmi.LastError);
    Exit;
  end;
  if not Device^.Qmi.FirmwareReady then
  begin
    if not Device^.Stopping then
    begin
      if Device^.Qmi.ServerArrived then
        Report(Device, 'the firmware did not become ready')
      else
        Report(Device, 'no WLFW service from the firmware');
    end;
    Exit;
  end;
  SayDevice(Device, 'firmware ready: ');
  DebugWrite(Device^.Parameters^.Name);
  DebugWrite(', chip_id 0x');
  DebugWriteHex(Device^.Qmi.Target.ChipId, 1);
  DebugWrite(', board_id 0x');
  DebugWriteHex(Device^.Qmi.Target.BoardId, 1);
  DebugWrite(', fw_version 0x');
  DebugWriteHex(Device^.Qmi.Target.FirmwareVersion, 8);
  SayEnd;
  if StartWlan(Device) <> 0 then
    Exit;
  { ath11k_core_pdev_create: ath11k_dp_pdev_alloc for every radio. }
  Status := Ath11kDpPdevAllocate(Device^.DataPath, Device^.Wmi.RadioCount);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to attach DP pdev: ', Status);
    Exit;
  end;
  Status := StartDataPath(Device);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to start the data path: ', Status);
    Exit;
  end;
  RunStation(Device);
end;

procedure BringUp(Context: Pointer);
begin
  RunBringUp(PQualcommDevice(Context));
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(PQualcommDevice(Context)^.ThreadEnded);
end;

{ ath11k_pci_probe up to ath11k_core_init. }
function StartAdapter(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Device: PQualcommDevice;
  Bar: TPciBar;
  Status: Integer;
  Major, Minor, SubVersion: LongWord;
begin
  Result := False;
  Device := AllocateZeroedKernelMemory(SizeOf(TQualcommDevice));
  if Device = nil then
    Exit;
  Device^.Pci := Pci;
  Device^.Node := Node;
  Device^.Stage := StageOption;
  InitializeEvent(Device^.ThreadEnded, EventKindNotification, False);
  InitializeEvent(Device^.InterruptEvent, EventKindSynchronization, False);
  InitializeEvent(Device^.RequestDone, EventKindNotification, False);
  InitializeMutex(Device^.RequestMutex);
  InitializeDeferredCall(Device^.InterruptCall, @InterruptRoutine, Device);
  Node^.DriverContext := Device;
  if not PciReadBar(Pci, Ath11kPciBar, Bar) or Bar.IsIoPort or (Bar.SizeInBytes = 0) then
  begin
    Report(Device, 'failed to assign pci resource');
    Exit;
  end;
  GetPciFunctionDmaAttributes(Pci, Device^.Dma);
  { ATH11K_PCI_COHERENT_DMA_MASK: the coherent memory below 4 GiB. }
  LimitDmaBusAddresses(Device^.Dma, QWord(1) shl Ath11kPciCoherentDmaMask);
  PciEnableDevice(Pci, True);
  Device^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  if Device^.Registers = nil then
  begin
    Report(Device, 'failed to map pci bar 0');
    Exit;
  end;
  Device^.RegistersBytes := Bar.SizeInBytes;
  Device^.Access.Context := Device;
  Device^.Access.ReadBar := @BarRead;
  Device^.Access.WriteBar := @BarWrite;
  Device^.Access.Delay := @Delay;
  Status := Ath11kReadHardwareRevision(Device^.Access, Pci^.DeviceId, Major, Minor, SubVersion);
  if Status < 0 then
  begin
    SayDevice(Device, 'Unsupported SOC hardware version: ');
    DebugWriteDecimal(Major);
    DebugWrite(' ');
    DebugWriteDecimal(Minor);
    SayEnd;
    Exit;
  end;
  Device^.HardwareRevision := LongWord(Status);
  Device^.Parameters := Ath11kFindParameters(Device^.HardwareRevision);
  Device^.MsiConfiguration := Ath11kFindMsiConfiguration(Device^.HardwareRevision);
  if (Device^.Parameters = nil) or (Device^.MsiConfiguration = nil) then
  begin
    ReportNumber(Device, 'failed to fetch hw params, revision ', Device^.HardwareRevision);
    Exit;
  end;
  Device^.Access.Parameters := Device^.Parameters;
  Device^.Access.Registers := @Ath11kRegisterTables[Device^.Parameters^.RegisterTable];
  { ath11k_pci_alloc_msi: one vector (msi_config_one_msi). }
  Device^.MessageInterrupt := ConnectPciMessageInterrupt(Pci, @HandleInterrupt, Device);
  if Device^.MessageInterrupt then
  begin
    Device^.MsiConfiguration := @Ath11kOneMsiConfiguration;
    ReadMessageAddress(Device);
  end;
  SayDevice(Device, Device^.Parameters^.Name);
  DebugWrite(', soc version ');
  DebugWriteDecimal(Major);
  DebugWrite('.');
  DebugWriteDecimal(Minor);
  DebugWrite(', sub ');
  DebugWriteHex(PciRead16(Pci, PciSubsystemVendorOffset), 4);
  DebugWrite(':');
  DebugWriteHex(PciRead16(Pci, PciSubsystemOffset), 4);
  DebugWrite(', BAR 0 ');
  DebugWriteDecimal(Bar.SizeInBytes div 1024);
  if Device^.MessageInterrupt then
    DebugWrite(' KiB, MSI vectors: 1')
  else
    DebugWrite(' KiB, no MSI; polled');
  SayEnd;
  Result := True;
  if Device^.Stage <= StageProbe then
  begin
    Report(Device, 'stopped after the probe (ath11k.stage)');
    Exit;
  end;
  Device^.ThreadRunning := CreateSystemThread(@BringUp, Device, 12, 'ath11k', False, ThreadStackBytes) <> nil;
  if not Device^.ThreadRunning then
  begin
    Report(Device, 'could not start the bring-up thread');
    Result := False;
  end;
end;

{ --- Stopping ---------------------------------------------------------------------- }

function StopQualcommWirelessDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PQualcommDevice;
begin
  Result := True;
  Device := PQualcommDevice(Node^.DriverContext);
  if Device = nil then
    Exit;
  Device^.Stopping := True;
  SignalEvent(Device^.InterruptEvent);
  if Device^.ThreadRunning and
    (WaitForEventWithOptions(Device^.ThreadEnded, ThreadEndMilliseconds, False) <> WaitSignaled) then
  begin
    Report(Device, 'the bring-up did not end; not stopped');
    Exit(False);
  end;
  Device^.ThreadRunning := False;
  if Device^.Wireless <> nil then
    UnregisterWirelessAdapter(Device^.Wireless);
  Device^.Wireless := nil;
  Device^.MacReady := False;
  if Device^.MhiRegistered then
    PowerDown(Device);
  if Device^.MessageInterrupt then
    DisconnectPciMessageInterrupt(Device^.Pci, @HandleInterrupt, Device);
  Device^.MessageInterrupt := False;
  CancelDeferredCall(Device^.InterruptCall);
  Report(Device, 'stopped');
end;

procedure RemoveQualcommWirelessDevice(Node: PDeviceNode);
var
  Device: PQualcommDevice;
  Index: Integer;
begin
  Device := PQualcommDevice(Node^.DriverContext);
  if Device = nil then
    Exit;
  Ath11kQmiRelease(Device^.Qmi);
  Ath11kCopyEngineFreePipes(Device^.Engines);
  ReceiveChunksRelease(Device);
  if Device^.HalReady then
    Ath11kHalRelease(Device^.Hal);
  Device^.HalReady := False;
  if Device^.AmssFile <> nil then
    ReleaseFirmware(Device^.AmssFile);
  Device^.AmssFile := nil;
  for Index := 0 to MaximumDmaBuffers - 1 do
    if Device^.DmaBuffers[Index].Address <> nil then
      FreeDmaBuffer(Device^.DmaBuffers[Index]);
  if Device^.Registers <> nil then
    UnmapDeviceMemory(Device^.Registers, Device^.RegistersBytes);
  Device^.Registers := nil;
  Node^.DriverContext := nil;
  FreeKernelMemory(Device);
end;

var
  QualcommWirelessMatches: array[0..3] of TDeviceMatch;
  QualcommWirelessDescription: TDriverDescription;

function StartQualcommWirelessDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if KernelOptionIsSet('ath11k.disable') then
  begin
    DebugBeginMessage;
    DebugWriteTag('ath11k');
    DebugWrite('17cb:');
    DebugWriteHex(Pci^.DeviceId, 4);
    DebugWriteLine(' left alone (ath11k.disable)');
    DebugEndMessage;
    SetNodeReason(Node, 'left alone (ath11k.disable)');
    Exit(DeviceStartDeclined);
  end;
  if StartAdapter(Node, Pci) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

procedure RegisterQualcommWirelessDriver;
begin
  QualcommWirelessMatches[0] := PciDeviceMatch(QualcommVendor, Qca6390DeviceId, nil);
  QualcommWirelessMatches[1] := PciDeviceMatch(QualcommVendor, Wcn6855DeviceId, nil);
  QualcommWirelessMatches[2] := PciDeviceMatch(QualcommVendor, Qcn9074DeviceId, nil);
  QualcommWirelessMatches[3] := EndOfMatches;
  RegisterPciDriver(QualcommWirelessDescription, 'ath11k', @QualcommWirelessMatches[0], DeviceServiceIoSystem,
    @StartQualcommWirelessDevice);
  QualcommWirelessDescription.StopDevice := @StopQualcommWirelessDevice;
  QualcommWirelessDescription.RemoveDevice := @RemoveQualcommWirelessDevice;
end;

end.
