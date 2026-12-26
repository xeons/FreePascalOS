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
  QualcommWireless.Hardware,
  QualcommWireless.Qmi;

const
  StageProbe = 1;
  StageMissionMode = 2;
  StageFull = 9;
  MaximumDmaBuffers = 400;
  ThreadStackBytes = 256 * 1024;
  ThreadEndMilliseconds = 25000;
  FirmwareReadyMilliseconds = 30000;
  FirmwareNameBytes = 100;
  PciExpressLinkControl = $10;
  PciExpressLinkControlAspm = $3;
  ErrorNoDevice = -19;
  PciSubsystemVendorOffset = $2C;
  PciSubsystemOffset = $2E;

type
  TFirmwareFetch = record
    Done: TEvent;
    Data: PByte;
    Size: QWord;
    Index: LongInt;
  end;
  PFirmwareFetch = ^TFirmwareFetch;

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
begin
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
  Status := QrtrSayHello(Device^.Qmi.Router);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to say hello to the firmware: ', Status);
    Exit;
  end;
  Deadline := UptimeMilliseconds + FirmwareReadyMilliseconds;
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
  Report(Device, 'the WLAN start (copy engines, HAL, HTC, WMI, data path) is not written yet; no adapter');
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
    Device^.MsiConfiguration := @Ath11kOneMsiConfiguration;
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
