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
  Realtek RTL8152, RTL8153, RTL8156, RTL8157 and RTL8159 USB Ethernet
  (Linux 7.3.7's drivers/net/usb/r8152.c) in the network class over
  usbnet's queue, thread and repeating reads: r8152 is not a usbnet
  minidriver in Linux, but what it does with its own URBs, tasklet and
  work is what usbnet's are here.

    - Probe (rtl8152_probe): the vendor class interface with its bulk
      IN 1, bulk OUT 2 and interrupt 3 endpoints (rtl_check_vendor_ok),
      the version from PLA_TCR0 (__rtl_get_hw_ver, three tries), then
      rtl8152_probe_once's settings, wake options, rtl_ops.init, the
      address; the firmware file is asked for (rtl8152_request_firmware
      at the PHY work) and the PHY work (hw_phy_cfg, rtl8152_set_speed)
      runs on the device's thread once it is there or known missing.
      A probe whose control transfers failed is tried again, three
      times (PROBE_SHOULD_RETRY).
    - Open (usbnet's reset, rtl8152_open): rtl_ops.up, carrier off.
    - The interrupt endpoint's report (intr_callback, dispatch level):
      INTR_LINK against the carrier asks the thread for the link work
      (rtl_work_func_t: set_carrier, enable or disable, the filter).
    - Receive: each bulk IN transfer is rx_bottom's aggregate;
      transmit: the queue packed as r8152_tx_agg_fill packs.
    - Sleep: rtl8152_system_suspend at suspend (rtl_ops.down: the chip
      out of band with its wake settings); after resume the device was
      reset and configured again (the USB core's resume handler), so
      rtl8152_reset_resume: rtl_ops.init, the PHY work, the address,
      rtl8152_system_resume (rtl_ops.up).
    - Stop: rtl_ops.down (rtl8152_close), rtl_ops.unload
      (rtl8152_disconnect), the firmware released.
}
unit Drivers.UsbR8152;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterR8152Driver;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Scheduler,
  Kernel.Mutex,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Io.NetworkAdapters,
  Io.Firmware,
  Io.PowerManagement,
  Io.AcpiNamespace,
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Drivers.UsbDescriptors,
  Drivers.UsbTopology,
  Drivers.UsbCore,
  Drivers.UsbInterfaces,
  Drivers.UsbNetFraming,
  Drivers.UsbNet,
  Drivers.UsbVendorConfigurations,
  Drivers.R8152Registers,
  Drivers.R8152Access,
  Drivers.R8152Firmware,
  Drivers.R8152Hardware,
  Drivers.R8152Chips,
  Drivers.R8152Setup;

const
  DriverName = 'r8152';
  UsbClassVendorSpecific = $FF;
  ProbeTries = 3;
  ConfigurationRemoteWakeup = $20;
  ControlTimeoutMilliseconds = 5000;

type
  PR8152Context = ^TR8152Context;
  TR8152Context = record
    Net: PUsbNet;
    Usb: PUsbDevice;
    Chip: TR8152;
    { tp->control. }
    Control: TMutex;
    { Set at dispatch level, taken by the thread. }
    LinkChangePending: PtrUInt;
    PhyWorkPending: PtrUInt;
    FirmwareAsked: Boolean;
    FirmwareName: PChar;
    PowerRegistered: Boolean;
  end;

function ContextOf(Net: PUsbNet): PR8152Context;
begin
  Result := PR8152Context(Net^.Data[0]);
end;

{ --- The host side ---------------------------------------------------------------- }

function HostControl(Context: Pointer; RequestType: Byte; Value, Index, Size: Word; Data: PByte): LongInt;
var
  Ctx: PR8152Context;
begin
  Ctx := PR8152Context(Context);
  if Ctx^.Usb^.IsGone then
    Exit(ErrorNoDevice);
  if UsbControlTransfer(Ctx^.Usb, RequestType, Rtl8152ReqGetRegs, Value, Index, Data, Size) then
    Result := Size
  else if Ctx^.Usb^.IsGone then
    Result := ErrorNoDevice
  else
    Result := ErrorTimedOut;
end;

procedure HostSleepMilliseconds(Context: Pointer; Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

function HostMicroseconds(Context: Pointer): QWord;
begin
  Result := ClockNanoseconds div 1000;
end;

{ usleep_range: a millisecond sleep from 1000 us up, else the time
  waited out yielding. }
procedure HostSleepRange(Context: Pointer; Minimum, Maximum: LongWord);
var
  Deadline: QWord;
begin
  if Maximum >= 1000 then
  begin
    SleepMilliseconds((Maximum + 999) div 1000);
    Exit;
  end;
  Deadline := ClockNanoseconds + QWord(Minimum) * 1000;
  while ClockNanoseconds < Deadline do
    YieldExecution;
end;

procedure HostLog(Context: Pointer; Text: PChar; Number: LongInt);
var
  Ctx: PR8152Context;
begin
  Ctx := PR8152Context(Context);
  if Number <> 0 then
    UsbNetWriteNumber(Ctx^.Net, Text, QWord(LongWord(Number)))
  else
    UsbNetWrite(Ctx^.Net, Text);
end;

procedure HostStopTx(Context: Pointer);
begin
  { rtl_drop_queued_tx: usbnet's queue goes with the carrier. }
end;

procedure HostCarrier(Context: Pointer; IsOn: Boolean);
var
  Ctx: PR8152Context;
  Speed: Word;
  Megabits: LongWord;
begin
  Ctx := PR8152Context(Context);
  if IsOn then
  begin
    Speed := Rtl8152GetSpeed(@Ctx^.Chip);
    if (Speed and Speed10000bps) <> 0 then
      Megabits := 10000
    else if (Speed and Speed5000bps) <> 0 then
      Megabits := 5000
    else if (Speed and Speed2500bps) <> 0 then
      Megabits := 2500
    else if (Speed and Speed1000bps) <> 0 then
      Megabits := 1000
    else if (Speed and Speed100bps) <> 0 then
      Megabits := 100
    else
      Megabits := 10;
    UsbNetSetSpeeds(Ctx^.Net, Megabits * 1000000, Megabits * 1000000);
    Ctx^.Net^.Card.Link.FullDuplex := (Speed and SpeedFullDuplex) <> 0;
    UsbNetLinkChange(Ctx^.Net, True, False);
  end
  else
    UsbNetLinkChange(Ctx^.Net, False, False);
end;

procedure HostApplyRxMode(Context: Pointer);
begin
  UsbNetDeferEvent(PR8152Context(Context)^.Net, UsbNetEventSetRxMode);
end;

procedure HostScheduleLinkChange(Context: Pointer);
begin
  UsbNetDeferEvent(PR8152Context(Context)^.Net, UsbNetEventLinkReset);
end;

procedure HostRandomAddress(Context: Pointer; Address: PByte);
var
  Ctx: PR8152Context;
  Index: Integer;
begin
  Ctx := PR8152Context(Context);
  UsbNetRandomAddress(Ctx^.Net);
  for Index := 0 to 5 do
    Address[Index] := Ctx^.Net^.Address[Index];
end;

{ vendor_mac_passthru_addr_read's acpi_evaluate_object. }
function HostReadPassthruAddress(Context: Pointer; Path: PChar; IsString: Boolean; Length: LongWord;
  Address: PByte): Boolean;
var
  Value: TAmlValue;
  Bytes: array[0..5] of Byte;
  Index: Integer;
  Wanted: TAmlValueKind;
begin
  Result := False;
  if not AcpiNamespaceIsLoaded then
    Exit;
  if IsString then
    Wanted := AmlString
  else
    Wanted := AmlBuffer;
  LockAmlInterpreter;
  if EvaluatePath(nil, Path, nil, 0, Value) then
  begin
    if (Value.Kind = Wanted) and (Value.Bytes <> nil) and (Value.Bytes^.Length = Length) then
    begin
      Result := ParsePassthruAddress(Value.Bytes^.Data, Value.Bytes^.Length, Bytes);
      if Result then
        for Index := 0 to 5 do
          Address[Index] := Bytes[Index]
      else
        HostLog(Context, 'Invalid MAC for pass-thru MAC addr', 0);
    end
    else
      HostLog(Context, 'Invalid buffer for pass-thru MAC addr', LongInt(Value.Kind));
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

procedure SetUpHost(Ctx: PR8152Context);
begin
  Ctx^.Chip.Host.Context := Ctx;
  Ctx^.Chip.Host.Control := @HostControl;
  Ctx^.Chip.Host.SleepMilliseconds := @HostSleepMilliseconds;
  Ctx^.Chip.Host.SleepRange := @HostSleepRange;
  Ctx^.Chip.Host.Microseconds := @HostMicroseconds;
  Ctx^.Chip.Host.Log := @HostLog;
  Ctx^.Chip.Host.StopTx := @HostStopTx;
  Ctx^.Chip.Host.Carrier := @HostCarrier;
  Ctx^.Chip.Host.ApplyRxMode := @HostApplyRxMode;
  Ctx^.Chip.Host.ScheduleLinkChange := @HostScheduleLinkChange;
  Ctx^.Chip.Host.RandomAddress := @HostRandomAddress;
  Ctx^.Chip.Host.ReadPassthruAddress := @HostReadPassthruAddress;
end;

{ --- Firmware and the PHY work ----------------------------------------------------- }

procedure FirmwareArrived(Context: Pointer; Data: PByte; Size: QWord; NameIndex: LongInt);
var
  Ctx: PR8152Context;
  Status: LongInt;
begin
  Ctx := PR8152Context(Context);
  AcquireMutex(Ctx^.Control);
  if (Data <> nil) and (Size <= High(LongWord)) then
  begin
    Status := Rtl8152CheckFirmware(@Ctx^.Chip, Data, LongWord(Size));
    if Status < 0 then
    begin
      ReleaseFirmware(Data);
      UsbNetWriteNumber(Ctx^.Net, 'unable to load firmware patch (check) ', QWord(LongWord(-Status)));
    end
    else
    begin
      Ctx^.Chip.Firmware.Data := Data;
      Ctx^.Chip.Firmware.Size := LongWord(Size);
    end;
  end
  else
  begin
    if Data <> nil then
      ReleaseFirmware(Data);
    UsbNetWrite(Ctx^.Net, 'unable to load firmware patch');
  end;
  ReleaseMutex(Ctx^.Control);
  AtomicExchange(Ctx^.PhyWorkPending, 1);
  UsbNetDeferEvent(Ctx^.Net, UsbNetEventLinkReset);
end;

{ queue_delayed_work(hw_phy_work): the file asked for first, the work
  once it answered. }
procedure QueuePhyWork(Ctx: PR8152Context);
begin
  if (Ctx^.Chip.Firmware.Name <> nil) and (Ctx^.Chip.Firmware.Data = nil) and not Ctx^.FirmwareAsked then
  begin
    Ctx^.FirmwareAsked := True;
    Ctx^.FirmwareName := Ctx^.Chip.Firmware.Name;
    RequestDeviceFirmware(Ctx^.Usb^.ProbingNode, @Ctx^.FirmwareName, 1, FirmwareOptional or FirmwareKeepForResume,
      @FirmwareArrived, Ctx);
    Exit;
  end;
  AtomicExchange(Ctx^.PhyWorkPending, 1);
  UsbNetDeferEvent(Ctx^.Net, UsbNetEventLinkReset);
end;

{ --- usbnet's routines --------------------------------------------------------------- }

function ReadVersion(Net: PUsbNet): Byte;
var
  Value: array[0..3] of Byte;
  Index: Integer;
begin
  Result := RtlVerUnknown;
  for Index := 1 to ProbeTries do
    if UsbControlTransfer(Net^.Usb, Rtl8152ReqtRead, Rtl8152ReqGetRegs, PlaTcr0, McuTypePla, @Value[0], 4) then
    begin
      Result := RtlVersionOfTcr0(Value[0] or (LongWord(Value[1]) shl 8) or (LongWord(Value[2]) shl 16) or
        (LongWord(Value[3]) shl 24));
      if Result = RtlVerUnknown then
        UsbNetWriteNumber(Net, 'Unknown version ', (LongWord(Value[2]) or (LongWord(Value[3]) shl 8)) and
          VersionMask);
      Exit;
    end;
end;

{ rtl_check_vendor_ok over the interface's endpoints. }
function CheckVendorOk(Net: PUsbNet): Boolean;
var
  UsbInterface: PUsbInterfaceInfo;
  Index: Integer;
  Endpoint: ^TUsbEndpointInfo;
  HasIn, HasOut, HasInterrupt: Boolean;
begin
  Result := False;
  UsbInterface := Net^.UsbInterface;
  HasIn := False;
  HasOut := False;
  HasInterrupt := False;
  for Index := 0 to UsbInterface^.EndpointCount - 1 do
  begin
    Endpoint := @UsbInterface^.Endpoints[Index];
    case Endpoint^.Attributes and 3 of
      UsbTransferBulk:
        if ((Endpoint^.Address and $80) <> 0) and not HasIn then
        begin
          HasIn := True;
          if (Endpoint^.Address and $0F) <> 1 then
          begin
            UsbNetWrite(Net, 'Invalid Rx endpoint address');
            Exit;
          end;
          Net^.Endpoints.BulkIn.Address := Endpoint^.Address;
          Net^.Endpoints.BulkIn.MaximumPacket := Endpoint^.MaximumPacket;
        end
        else if ((Endpoint^.Address and $80) = 0) and not HasOut then
        begin
          HasOut := True;
          if (Endpoint^.Address and $0F) <> 2 then
          begin
            UsbNetWrite(Net, 'Invalid Tx endpoint address');
            Exit;
          end;
          Net^.Endpoints.BulkOut.Address := Endpoint^.Address;
          Net^.Endpoints.BulkOut.MaximumPacket := Endpoint^.MaximumPacket;
        end;
      UsbTransferInterrupt:
        if ((Endpoint^.Address and $80) <> 0) and not HasInterrupt then
        begin
          HasInterrupt := True;
          if (Endpoint^.Address and $0F) <> 3 then
          begin
            UsbNetWrite(Net, 'Invalid interrupt endpoint address');
            Exit;
          end;
          Net^.Status.Present := True;
          Net^.Status.Address := Endpoint^.Address;
          Net^.Status.MaximumPacket := Endpoint^.MaximumPacket;
          Net^.Status.Interval := Endpoint^.Interval;
        end;
    end;
  end;
  Result := HasIn and HasOut and HasInterrupt;
  if not Result then
    UsbNetWrite(Net, 'Expected endpoints are not found');
end;

procedure ReadIdentity(Usb: PUsbDevice; out Identity: TR8152Identity);
begin
  ZeroMemory(@Identity, SizeOf(Identity));
  Identity.VendorId := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Identity.ProductId := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  Identity.BcdDevice := Usb^.DeviceDescriptor[12] or (Word(Usb^.DeviceDescriptor[13]) shl 8);
  if Usb^.Parent <> nil then
    Identity.ParentVendorId := Usb^.Parent^.DeviceDescriptor[8] or (Word(Usb^.Parent^.DeviceDescriptor[9]) shl 8);
  if Usb^.DeviceDescriptor[16] <> 0 then
    UsbString(Usb, Usb^.DeviceDescriptor[16], @Identity.Serial[0], SizeOf(Identity.Serial));
  Identity.RemoteWakeup := (Usb^.Configuration <> nil) and (Usb^.ConfigurationLength > 7) and
    ((Usb^.Configuration[7] and ConfigurationRemoteWakeup) <> 0);
end;

function UsbSpeedValue(Speed: LongWord): Byte;
begin
  case Speed of
    UsbSpeedLow: Result := UsbSpeedLowValue;
    UsbSpeedFull: Result := UsbSpeedFullValue;
    UsbSpeedHigh: Result := UsbSpeedHighValue;
    UsbSpeedSuper: Result := UsbSpeedSuperValue;
    UsbSpeedSuperPlus: Result := UsbSpeedSuperPlusValue;
  else
    Result := UsbSpeedHighValue;
  end;
end;

procedure CopyAddressOut(Ctx: PR8152Context);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Ctx^.Net^.Address[Index] := Ctx^.Chip.Address[Index];
end;

procedure SuspendDevice(Context: Pointer);
var
  Ctx: PR8152Context;
begin
  Ctx := PR8152Context(Context);
  AcquireMutex(Ctx^.Control);
  Rtl8152SystemSuspend(@Ctx^.Chip);
  ReleaseMutex(Ctx^.Control);
end;

{ rtl8152_reset_resume: the device was reset and configured again. }
procedure ResumeDevice(Device: PUsbDevice; Context: Pointer);
var
  Ctx: PR8152Context;
begin
  Ctx := PR8152Context(Context);
  AcquireMutex(Ctx^.Control);
  RtlSetAccessible(@Ctx^.Chip);
  Ctx^.Chip.CarrierOk := False;
  Rtl8152ResetResumeInit(@Ctx^.Chip);
  SetEthernetAddress(@Ctx^.Chip, True);
  CopyAddressOut(Ctx);
  Rtl8152SystemResume(@Ctx^.Chip);
  ReleaseMutex(Ctx^.Control);
  QueuePhyWork(Ctx);
end;

{ rtl8152_probe_once's chip part; False with PROBE_SHOULD_RETRY: again. }
function ProbeOnce(Ctx: PR8152Context; Version: Byte; const Identity: TR8152Identity): Boolean;
begin
  ZeroMemory(@Ctx^.Chip, SizeOf(Ctx^.Chip));
  SetUpHost(Ctx);
  Ctx^.Chip.Version := Version;
  Ctx^.Chip.UsbSpeed := UsbSpeedValue(Ctx^.Usb^.Speed);
  Ctx^.Chip.Mtu := Ctx^.Net^.Mtu;
  RtlResetOcpBase(@Ctx^.Chip);
  Result := R8152ProbeSettings(@Ctx^.Chip, Identity);
  if not Result then
    Exit;
  R8152ProbeInit(@Ctx^.Chip);
  SetEthernetAddress(@Ctx^.Chip, False);
  Result := not TestFlag(@Ctx^.Chip, FlagProbeShouldRetry);
  if not Result then
    RtlOpsUnload(@Ctx^.Chip);
end;

function Bind(Net: PUsbNet): Boolean;
var
  Ctx: PR8152Context;
  Version: Byte;
  Identity: TR8152Identity;
  Attempt: Integer;
begin
  Result := False;
  if Net^.UsbInterface^.InterfaceClass <> UsbClassVendorSpecific then
    Exit;
  if not CheckVendorOk(Net) then
    Exit;
  Version := ReadVersion(Net);
  if Version = RtlVerUnknown then
    Exit;
  Ctx := PR8152Context(AllocateZeroedKernelMemory(SizeOf(TR8152Context)));
  if Ctx = nil then
    Exit;
  Ctx^.Net := Net;
  Ctx^.Usb := Net^.Usb;
  InitializeMutex(Ctx^.Control);
  ReadIdentity(Net^.Usb, Identity);
  for Attempt := 1 to ProbeTries do
  begin
    AcquireMutex(Ctx^.Control);
    Result := ProbeOnce(Ctx, Version, Identity);
    ReleaseMutex(Ctx^.Control);
    if Result or not TestFlag(@Ctx^.Chip, FlagProbeShouldRetry) then
      Break;
  end;
  if not Result then
  begin
    if TestFlag(@Ctx^.Chip, FlagProbeShouldRetry) then
      UsbNetWriteNumber(Net, 'r8152 failed probe after tries; giving up: ', ProbeTries);
    FreeKernelMemory(Ctx);
    Exit;
  end;
  SetFlag(@Ctx^.Chip, FlagProbedWithNoErrors);
  Net^.Data[0] := PtrUInt(Ctx);
  CopyAddressOut(Ctx);
  Net^.RxUrbSize := Ctx^.Chip.RxBufferSize;
  Net^.HardMtu := Net^.Mtu + Net^.HardHeaderLength;
  if Assigned(Ctx^.Chip.Host.SetWakeup) then
    Ctx^.Chip.Host.SetWakeup(Ctx, Ctx^.Chip.SavedWolOptions <> 0);
  RegisterPowerHandler(DriverName, PowerStageDevices, @SuspendDevice, nil, Ctx);
  Ctx^.PowerRegistered := True;
  UsbAddResumeHandler(Net^.Usb, @ResumeDevice, Ctx);
  QueuePhyWork(Ctx);
end;

procedure Unbind(Net: PUsbNet);
var
  Ctx: PR8152Context;
begin
  Ctx := ContextOf(Net);
  if Ctx = nil then
    Exit;
  if Ctx^.FirmwareAsked then
    WithdrawFirmwareRequests(Ctx);
  if Ctx^.PowerRegistered then
    UnregisterPowerHandlersWith(Ctx);
  UsbRemoveHandlers(Net^.Usb, Ctx);
  AcquireMutex(Ctx^.Control);
  if Net^.Usb^.IsGone then
    RtlSetInaccessible(@Ctx^.Chip);
  RtlOpsUnload(@Ctx^.Chip);
  if Ctx^.Chip.Firmware.Data <> nil then
    ReleaseFirmware(Ctx^.Chip.Firmware.Data);
  Ctx^.Chip.Firmware.Data := nil;
  ReleaseMutex(Ctx^.Control);
  Net^.Data[0] := 0;
  FreeKernelMemory(Ctx);
end;

{ usbnet_open's reset: rtl8152_open, which runs a pending PHY work
  first. }
function Reset(Net: PUsbNet): Boolean;
var
  Ctx: PR8152Context;
begin
  Ctx := ContextOf(Net);
  AcquireMutex(Ctx^.Control);
  if AtomicExchange(Ctx^.PhyWorkPending, 0) <> 0 then
    RtlHwPhyWork(@Ctx^.Chip);
  Rtl8152Open(@Ctx^.Chip);
  ReleaseMutex(Ctx^.Control);
  Result := True;
end;

{ usbnet_stop's info->stop: rtl8152_close. }
procedure Stop(Net: PUsbNet);
var
  Ctx: PR8152Context;
begin
  Ctx := ContextOf(Net);
  AcquireMutex(Ctx^.Control);
  Rtl8152Close(@Ctx^.Chip);
  ReleaseMutex(Ctx^.Control);
end;

{ intr_callback, at dispatch level. }
procedure Status(Net: PUsbNet; Data: PByte; Length: LongWord);
var
  Ctx: PR8152Context;
begin
  Ctx := ContextOf(Net);
  if (Ctx = nil) or not R8152InterruptNeedsWork(@Ctx^.Chip, Data, Length) then
    Exit;
  AtomicExchange(Ctx^.LinkChangePending, 1);
  UsbNetDeferEvent(Net, UsbNetEventLinkReset);
end;

{ The device's thread: rtl_hw_phy_work_func_t and rtl_work_func_t. }
function LinkReset(Net: PUsbNet): Boolean;
var
  Ctx: PR8152Context;
begin
  Result := True;
  Ctx := ContextOf(Net);
  if Ctx = nil then
    Exit;
  AcquireMutex(Ctx^.Control);
  if AtomicExchange(Ctx^.PhyWorkPending, 0) <> 0 then
    RtlHwPhyWork(@Ctx^.Chip);
  if AtomicExchange(Ctx^.LinkChangePending, 0) <> 0 then
    SetFlag(@Ctx^.Chip, FlagLinkChange);
  RtlLinkWork(@Ctx^.Chip);
  ReleaseMutex(Ctx^.Control);
end;

procedure Deliver(Context: Pointer; Frame: PByte; Length: LongWord; ChecksumOk: Boolean);
begin
  UsbNetReceive(PUsbNet(Context), Frame, Length);
end;

function RxFixup(Net: PUsbNet; Data: PByte; Length: LongWord): Boolean;
var
  Ctx: PR8152Context;
begin
  Ctx := ContextOf(Net);
  Result := Ctx <> nil;
  if Result then
    R8152ParseReceive(@Ctx^.Chip, Data, Length, @Deliver, Net);
end;

function TxFixup(Net: PUsbNet; const Frames: array of TUsbNetFrame; Count: Integer; Buffer: PByte;
  Capacity: LongWord; out Taken: Integer): LongWord;
var
  Ctx: PR8152Context;
begin
  Taken := 0;
  Result := 0;
  Ctx := ContextOf(Net);
  if (Ctx = nil) or (Count = 0) then
    Exit;
  Result := R8152FillTransmit(@Ctx^.Chip, Frames, Count, Buffer, Capacity, Taken);
end;

{ _rtl8152_set_rx_mode (the device's thread). }
procedure SetRxMode(Net: PUsbNet);
var
  Ctx: PR8152Context;
  Addresses: array[0..UsbNetMaximumMulticast - 1] of TEthernetAddress;
  Count, Index: LongWord;
begin
  Ctx := ContextOf(Net);
  if (Ctx = nil) or not Ctx^.Chip.CarrierOk then
    Exit;
  Count := Net^.MulticastCount;
  Index := 0;
  while (Index < Count) and (Index < UsbNetMaximumMulticast) do
  begin
    Addresses[Index] := Net^.MulticastAddresses[Index];
    Inc(Index);
  end;
  AcquireMutex(Ctx^.Control);
  Rtl8152SetRxMode(@Ctx^.Chip, Net^.Promiscuous, Net^.AllMulticast, @Addresses[0], Count);
  ReleaseMutex(Ctx^.Control);
end;

const
  R8152Info: TUsbNetInfo = (
    Description: 'Realtek USB Ethernet'; Flags: UsbNetFlagEther or UsbNetFlagLinkInterrupt; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @Reset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);

var
  Driver: TDriverDescription;
  Matches: array[0..RealtekEthernetDeviceCount] of TDeviceMatch;

function Probe(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Match: PDeviceMatch;
begin
  Match := UsbNetMatch(Device, UsbInterface, @Matches[0]);
  Result := (Match <> nil) and UsbNetProbe(Device, UsbInterface, PUsbNetInfo(Match^.Data), DriverName);
end;

procedure RegisterR8152Driver;
var
  Index: Integer;
begin
  for Index := 0 to RealtekEthernetDeviceCount - 1 do
    Matches[Index] := UsbDeviceMatch(RealtekEthernetDevices[Index][0], RealtekEthernetDevices[Index][1], @R8152Info);
  Matches[RealtekEthernetDeviceCount] := EndOfMatches;
  RegisterUsbInterfaceDriver(Driver, DriverName, @Matches[0], @Probe);
  SetUsbInterfaceDriverStop(Driver, @UsbNetStop, @UsbNetFree);
end;

end.
