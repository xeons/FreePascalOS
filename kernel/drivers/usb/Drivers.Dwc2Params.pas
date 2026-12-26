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
  DWC2's hardware parameters and core parameters, as Linux 7.3.7's
  drivers/usb/dwc2/params.c: GHWCFG1 to 4, GRXFSIZ, GNPTXFSIZ and
  HPTXFSIZ read into the hardware's (dwc2_get_hwparams with
  dwc2_get_host_hwparams); the defaults from them
  (dwc2_set_default_params), the device tree's properties
  (dwc2_get_device_properties), the platform's own values by its
  compatible string or ACPI id (dwc2_of_match_table, dwc2_acpi_match,
  dwc2_pci_ids' Loongson), the maximum-speed limit and the checks
  (dwc2_check_params). Also hcd.c's FIFO sizing
  (dwc2_calculate_dynamic_fifo, dwc2_config_fifos' register values) and
  frame interval (dwc2_calc_frame_interval), and platform.c's
  endianness and version checks.

  This is a host driver (Linux's CONFIG_USB_DWC2_HOST): the dual-role
  mode is always host (dwc2_get_dr_mode), so the gadget's parameters
  (g_rx_fifo_size, g_tx_fifo_size...) are not kept.

  Plain Pascal with no kernel dependencies: the host test
  (tools/UsbDescriptorTest) checks it.
}
unit Drivers.Dwc2Params;

{$mode objfpc}

interface

uses
  Drivers.Dwc2Registers;

const
  { DWC2_PHY_TYPE_PARAM_*, DWC2_SPEED_PARAM_*, DWC2_POWER_DOWN_PARAM_*. }
  PhyTypeFullSpeed = 0;
  PhyTypeUtmi = 1;
  PhyTypeUlpi = 2;
  SpeedParamHigh = 0;
  SpeedParamFull = 1;
  SpeedParamLow = 2;
  PowerDownNone = 0;
  PowerDownPartial = 1;
  PowerDownHibernation = 2;
  { params.ahbcfg's "not given" (-1). }
  AhbConfigNotGiven = -1;

type
  { The platforms with values of their own (params.c's dwc2_set_*_params). }
  TDwc2Platform = (
    Dwc2PlatformGeneric,
    Dwc2PlatformBroadcom,
    Dwc2PlatformHiSilicon,
    Dwc2PlatformIngenicJz4775,
    Dwc2PlatformIngenicX1600,
    Dwc2PlatformIngenicX2000,
    Dwc2PlatformRockchip,
    Dwc2PlatformLantiqDanube,
    Dwc2PlatformLantiqAse,
    Dwc2PlatformLantiqXrx200,
    Dwc2PlatformSamsungS3c6400,
    Dwc2PlatformAmlogic,
    Dwc2PlatformAmlogicG12a,
    Dwc2PlatformAmlogicA1,
    Dwc2PlatformAmcc,
    Dwc2PlatformSophgoCv1800,
    Dwc2PlatformStm32f4x9FullSpeed,
    Dwc2PlatformStm32f7HighSpeed,
    Dwc2PlatformStm32mp15FullSpeed,
    Dwc2PlatformStm32mp15HighSpeed,
    Dwc2PlatformSocfpgaAgilex,
    Dwc2PlatformLoongson);

  { struct dwc2_hw_params. }
  TDwc2HardwareParams = record
    SynopsysId: LongWord;
    DeviceEndpointDirections: LongWord;
    OperatingMode: LongWord;
    Architecture: LongWord;
    EnableDynamicFifo: Boolean;
    HostChannels: LongWord;
    HsPhyType: LongWord;
    FsPhyType: LongWord;
    DeviceEndpoints: LongWord;
    NonPeriodicTxQueueDepth: LongWord;
    HostPeriodicTxQueueDepth: LongWord;
    DeviceTokenQueueDepth: LongWord;
    MaximumTransferSize: LongWord;
    MaximumPacketCount: LongWord;
    I2cEnable: Boolean;
    TotalFifoSize: LongWord;
    LpmMode: Boolean;
    MultipleTxFifo: Boolean;
    DevicePeriodicInEndpoints: LongWord;
    DeviceInEndpoints: LongWord;
    DescriptorDma: Boolean;
    PowerOptimized: Boolean;
    Hibernation: Boolean;
    UtmiPhyDataWidth: LongWord;
    ActiveClockGating: Boolean;
    IpgIsochronous: Boolean;
    ServiceIntervalMode: Boolean;
    RxFifoSize: LongWord;
    HostNonPeriodicTxFifoSize: LongWord;
    HostPeriodicTxFifoSize: LongWord;
  end;

  { struct dwc2_core_params, the host's part. }
  TDwc2CoreParams = record
    HnpSupport: Boolean;
    SrpSupport: Boolean;
    PhyType: LongWord;
    Speed: LongWord;
    PhyUtmiWidth: LongWord;
    PhyUlpiDdr: Boolean;
    PhyUlpiExternalVbus: Boolean;
    Eusb2Disconnect: Boolean;
    EnableDynamicFifo: Boolean;
    MultipleTxFifo: Boolean;
    I2cEnable: Boolean;
    ActiveClockGating: Boolean;
    UlpiFsLs: Boolean;
    TermSelectDline: Boolean;
    ReloadControl: Boolean;
    MicroframeScheduler: Boolean;
    ExternalIdPinControl: Boolean;
    IpgIsochronous: Boolean;
    ServiceInterval: Boolean;
    MaximumPacketCount: LongWord;
    MaximumTransferSize: LongWord;
    AhbConfig: LongInt;
    ReferenceClockPeriod: LongWord;
    SofCountWakeupAlert: LongWord;
    PowerDown: LongWord;
    NoClockGating: Boolean;
    Lpm: Boolean;
    LpmClockGating: Boolean;
    Besl: Boolean;
    HirdThresholdEnable: Boolean;
    HirdThreshold: LongWord;
    HostDma: Boolean;
    DescriptorDma: Boolean;
    DescriptorDmaFullSpeed: Boolean;
    HostSupportFsLsLowPower: Boolean;
    HostLsLowPowerPhyClock: Boolean;
    HostChannels: LongWord;
    HostRxFifoSize: LongWord;
    HostNonPeriodicTxFifoSize: LongWord;
    HostPeriodicTxFifoSize: LongWord;
    OverCurrentDisable: Boolean;
    ChangeSpeedQuirk: Boolean;
    ActivateStmFsTransceiver: Boolean;
    ActivateStmIdVbusDetection: Boolean;
    ActivateIngenicOverCurrentDetection: Boolean;
  end;

  { The device tree (or ACPI _DSD) properties params.c reads. }
  TDwc2Properties = record
    DisableOverCurrent: Boolean;
    UsbRoleSwitch: Boolean;
    { "maximum-speed": 0 none, else Drivers.UsbTopology's speed. }
    MaximumSpeed: LongWord;
  end;

{ The platform of a compatible string (dwc2_of_match_table) or ACPI id
  (BCM2848); False if it is none of DWC2's. }
function Dwc2PlatformOfId(Id: PChar; out Platform: TDwc2Platform): Boolean;
function Dwc2PlatformName(Platform: TDwc2Platform): PChar;
{ The compatible strings and ACPI ids, one by one (0 up to
  Dwc2PlatformIdCount - 1). }
function Dwc2PlatformIdCount: Integer;
function Dwc2PlatformId(Index: Integer): PChar;
{ The registers in the core's byte order are the other way round
  (dwc2_check_core_endianness): GSNPSID as read. }
function Dwc2NeedsByteSwap(RawSynopsysId: LongWord): Boolean;
{ dwc2_check_core_version: an OTG, FS IOT or HS IOT core. }
function Dwc2IsKnownCore(SynopsysId: LongWord): Boolean;
function Dwc2IsFsIot(SynopsysId: LongWord): Boolean;
function Dwc2IsHsIot(SynopsysId: LongWord): Boolean;
{ dwc2_hw_is_otg, dwc2_hw_is_host, dwc2_hw_is_device by GHWCFG2's
  operating mode. }
function Dwc2ModeIsOtg(OperatingMode: LongWord): Boolean;
function Dwc2ModeIsHost(OperatingMode: LongWord): Boolean;
function Dwc2ModeIsDevice(OperatingMode: LongWord): Boolean;
{ dwc2_get_hwparams (with dwc2_get_host_hwparams' GNPTXFSIZ and HPTXFSIZ
  read in host mode). }
procedure Dwc2ReadHardwareParams(SynopsysId, Config1, Config2, Config3, Config4, RxFifoSize,
  NonPeriodicTxFifoSize, PeriodicTxFifoSize: LongWord; out Hardware: TDwc2HardwareParams);
{ dwc2_init_params for a host: the defaults, the properties, the
  platform's values, the speed limit and the checks; False for a
  "maximum-speed" of low-speed, which Linux refuses. }
function Dwc2InitParams(const Hardware: TDwc2HardwareParams; Platform: TDwc2Platform;
  const Properties: TDwc2Properties; out Params: TDwc2CoreParams): Boolean;
{ dwc2_calculate_dynamic_fifo: Linux's fallback sizes when the FIFO
  RAM cannot hold the asked ones; False if even those do not fit
  ("invalid fifo sizes"). }
function Dwc2CalculateDynamicFifo(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams): Boolean;
{ dwc2_config_fifos' values: GRXFSIZ's depth, GNPTXFSIZ, HPTXFSIZ and
  GDFIFOCFG's endpoint information base. }
procedure Dwc2FifoRegisterValues(const Params: TDwc2CoreParams; out RxDepth, NonPeriodicTx, PeriodicTx,
  EndpointInfoBase: LongWord);
{ dwc2_config_fifos writes GDFIFOCFG (dedicated FIFOs on 2.91a or
  later). }
function Dwc2WritesEndpointInfoBase(const Hardware: TDwc2HardwareParams; const Params: TDwc2CoreParams): Boolean;
{ dwc2_calc_frame_interval: HFIR's frame interval for GUSBCFG and
  HPRT0 (the PHY's clock; 125 us or 1 ms frames). }
function Dwc2FrameInterval(UsbConfig, HostPort, FsPhyType: LongWord): LongWord;
{ dwc2_init_fs_ls_pclk_sel: HCFG's FS/LS PHY clock. }
function Dwc2FsLsClockSelect(const Hardware: TDwc2HardwareParams; const Params: TDwc2CoreParams): LongWord;
{ dwc2_set_clock_switch_timer's GRSTCTL value; False where it leaves
  GRSTCTL alone (not an OTG core of 5.00a or later). }
function Dwc2ClockSwitchTimer(const Hardware: TDwc2HardwareParams; const Params: TDwc2CoreParams;
  out Value: LongWord): Boolean;
{ The core's release, "4.30a". }
procedure Dwc2ReleaseText(SynopsysId: LongWord; out Text: ShortString);

implementation

{ Zeroes Count bytes at Start (the kernel has no FillChar; host tests
  use these units too). }
procedure ZeroBytes(Start: Pointer; Count: PtrUInt);
var
  Cursor: PByte;
begin
  Cursor := PByte(Start);
  while Count > 0 do
  begin
    Cursor^ := 0;
    Inc(Cursor);
    Dec(Count);
  end;
end;

type
  TPlatformId = record
    Id: PChar;
    Platform: TDwc2Platform;
  end;

const
  PlatformIds: array[0..31] of TPlatformId = (
    (Id: 'brcm,bcm2835-usb'; Platform: Dwc2PlatformBroadcom),
    (Id: 'hisilicon,hi6220-usb'; Platform: Dwc2PlatformHiSilicon),
    (Id: 'ingenic,jz4775-otg'; Platform: Dwc2PlatformIngenicJz4775),
    (Id: 'ingenic,jz4780-otg'; Platform: Dwc2PlatformIngenicJz4775),
    (Id: 'ingenic,x1000-otg'; Platform: Dwc2PlatformIngenicJz4775),
    (Id: 'ingenic,x1600-otg'; Platform: Dwc2PlatformIngenicX1600),
    (Id: 'ingenic,x1700-otg'; Platform: Dwc2PlatformIngenicX1600),
    (Id: 'ingenic,x1830-otg'; Platform: Dwc2PlatformIngenicX1600),
    (Id: 'ingenic,x2000-otg'; Platform: Dwc2PlatformIngenicX2000),
    (Id: 'rockchip,rk3066-usb'; Platform: Dwc2PlatformRockchip),
    (Id: 'lantiq,danube-usb'; Platform: Dwc2PlatformLantiqDanube),
    (Id: 'lantiq,ase-usb'; Platform: Dwc2PlatformLantiqAse),
    (Id: 'lantiq,arx100-usb'; Platform: Dwc2PlatformLantiqAse),
    (Id: 'lantiq,xrx200-usb'; Platform: Dwc2PlatformLantiqXrx200),
    (Id: 'lantiq,xrx300-usb'; Platform: Dwc2PlatformLantiqXrx200),
    (Id: 'snps,dwc2'; Platform: Dwc2PlatformGeneric),
    (Id: 'samsung,s3c6400-hsotg'; Platform: Dwc2PlatformSamsungS3c6400),
    (Id: 'amlogic,meson8-usb'; Platform: Dwc2PlatformAmlogic),
    (Id: 'amlogic,meson8b-usb'; Platform: Dwc2PlatformAmlogic),
    (Id: 'amlogic,meson-gxbb-usb'; Platform: Dwc2PlatformAmlogic),
    (Id: 'amlogic,meson-g12a-usb'; Platform: Dwc2PlatformAmlogicG12a),
    (Id: 'amlogic,meson-a1-usb'; Platform: Dwc2PlatformAmlogicA1),
    (Id: 'amcc,dwc-otg'; Platform: Dwc2PlatformAmcc),
    (Id: 'apm,apm82181-dwc-otg'; Platform: Dwc2PlatformAmcc),
    (Id: 'sophgo,cv1800b-usb'; Platform: Dwc2PlatformSophgoCv1800),
    (Id: 'st,stm32f4x9-fsotg'; Platform: Dwc2PlatformStm32f4x9FullSpeed),
    (Id: 'st,stm32f4x9-hsotg'; Platform: Dwc2PlatformGeneric),
    (Id: 'st,stm32f7-hsotg'; Platform: Dwc2PlatformStm32f7HighSpeed),
    (Id: 'st,stm32mp15-fsotg'; Platform: Dwc2PlatformStm32mp15FullSpeed),
    (Id: 'st,stm32mp15-hsotg'; Platform: Dwc2PlatformStm32mp15HighSpeed),
    (Id: 'intel,socfpga-agilex-hsotg'; Platform: Dwc2PlatformSocfpgaAgilex),
    { dwc2_acpi_match: the same block as brcm,bcm2835-usb (the Pi's
      UEFI firmware's ACPI tables). }
    (Id: 'BCM2848'; Platform: Dwc2PlatformBroadcom));

  PlatformNames: array[TDwc2Platform] of PChar = ('generic', 'Broadcom BCM2835', 'HiSilicon Hi6220',
    'Ingenic JZ4775', 'Ingenic X1600', 'Ingenic X2000', 'Rockchip RK3066', 'Lantiq Danube', 'Lantiq ASE',
    'Lantiq xRX200', 'Samsung S3C6400', 'Amlogic Meson', 'Amlogic G12A', 'Amlogic A1', 'AMCC',
    'Sophgo CV1800', 'STM32F4x9 full speed', 'STM32F7 high speed', 'STM32MP15 full speed',
    'STM32MP15 high speed', 'Intel SoCFPGA Agilex', 'Loongson');

function TextIsEqual(First, Second: PChar): Boolean;
begin
  while (First^ <> #0) and (First^ = Second^) do
  begin
    Inc(First);
    Inc(Second);
  end;
  Result := First^ = Second^;
end;

function Dwc2PlatformOfId(Id: PChar; out Platform: TDwc2Platform): Boolean;
var
  Index: Integer;
begin
  Platform := Dwc2PlatformGeneric;
  if Id = nil then
    Exit(False);
  for Index := Low(PlatformIds) to High(PlatformIds) do
    if (PlatformIds[Index].Id <> nil) and TextIsEqual(PlatformIds[Index].Id, Id) then
    begin
      Platform := PlatformIds[Index].Platform;
      Exit(True);
    end;
  Result := False;
end;

function Dwc2PlatformName(Platform: TDwc2Platform): PChar;
begin
  Result := PlatformNames[Platform];
end;

function Dwc2PlatformIdCount: Integer;
begin
  Result := Length(PlatformIds);
end;

function Dwc2PlatformId(Index: Integer): PChar;
begin
  if (Index < Low(PlatformIds)) or (Index > High(PlatformIds)) then
    Exit(nil);
  Result := PlatformIds[Index].Id;
end;

function Dwc2NeedsByteSwap(RawSynopsysId: LongWord): Boolean;
var
  Id: LongWord;
begin
  Id := RawSynopsysId and SynopsysIdMask;
  Result := (Id <> Dwc2OtgId) and (Id <> Dwc2FsIotId) and (Id <> Dwc2HsIotId);
end;

function Dwc2IsKnownCore(SynopsysId: LongWord): Boolean;
begin
  Result := not Dwc2NeedsByteSwap(SynopsysId);
end;

function Dwc2IsFsIot(SynopsysId: LongWord): Boolean;
begin
  Result := (SynopsysId and $FFFF0000) = Dwc2FsIotId;
end;

function Dwc2IsHsIot(SynopsysId: LongWord): Boolean;
begin
  Result := (SynopsysId and $FFFF0000) = Dwc2HsIotId;
end;

function Dwc2ModeIsOtg(OperatingMode: LongWord): Boolean;
begin
  Result := (OperatingMode = OpModeHnpSrpCapable) or (OperatingMode = OpModeSrpOnlyCapable) or
    (OperatingMode = OpModeNoHnpSrpCapable);
end;

function Dwc2ModeIsHost(OperatingMode: LongWord): Boolean;
begin
  Result := (OperatingMode = OpModeSrpCapableHost) or (OperatingMode = OpModeNoSrpCapableHost);
end;

function Dwc2ModeIsDevice(OperatingMode: LongWord): Boolean;
begin
  Result := (OperatingMode = OpModeSrpCapableDevice) or (OperatingMode = OpModeNoSrpCapableDevice);
end;

procedure Dwc2ReadHardwareParams(SynopsysId, Config1, Config2, Config3, Config4, RxFifoSize,
  NonPeriodicTxFifoSize, PeriodicTxFifoSize: LongWord; out Hardware: TDwc2HardwareParams);
var
  Width: LongWord;
begin
  ZeroBytes(@Hardware, SizeOf(Hardware));
  Hardware.SynopsysId := SynopsysId;
  Hardware.DeviceEndpointDirections := Config1;
  Hardware.OperatingMode := Config2 and Config2OperatingModeMask;
  Hardware.Architecture := (Config2 and Config2ArchitectureMask) shr Config2ArchitectureShift;
  Hardware.EnableDynamicFifo := (Config2 and Config2DynamicFifo) <> 0;
  Hardware.HostChannels := 1 + ((Config2 and Config2HostChannelsMask) shr Config2HostChannelsShift);
  Hardware.HsPhyType := (Config2 and Config2HsPhyTypeMask) shr Config2HsPhyTypeShift;
  Hardware.FsPhyType := (Config2 and Config2FsPhyTypeMask) shr Config2FsPhyTypeShift;
  Hardware.DeviceEndpoints := (Config2 and Config2DeviceEndpointsMask) shr Config2DeviceEndpointsShift;
  Hardware.NonPeriodicTxQueueDepth :=
    ((Config2 and Config2NonPeriodicTxQueueDepthMask) shr Config2NonPeriodicTxQueueDepthShift) shl 1;
  Hardware.HostPeriodicTxQueueDepth :=
    ((Config2 and Config2HostPeriodicTxQueueDepthMask) shr Config2HostPeriodicTxQueueDepthShift) shl 1;
  Hardware.DeviceTokenQueueDepth := (Config2 and Config2DeviceTokenQueueDepthMask) shr Config2DeviceTokenQueueDepthShift;
  Width := Config3 and Config3TransferSizeCounterWidthMask;
  Hardware.MaximumTransferSize := (LongWord(1) shl (Width + 11)) - 1;
  Width := (Config3 and Config3PacketSizeCounterWidthMask) shr Config3PacketSizeCounterWidthShift;
  Hardware.MaximumPacketCount := (LongWord(1) shl (Width + 4)) - 1;
  Hardware.I2cEnable := (Config3 and Config3I2c) <> 0;
  Hardware.TotalFifoSize := (Config3 and Config3FifoDepthMask) shr Config3FifoDepthShift;
  Hardware.LpmMode := (Config3 and Config3OtgLpmEnable) <> 0;
  Hardware.MultipleTxFifo := (Config4 and Config4DedicatedFifoEnable) <> 0;
  Hardware.DevicePeriodicInEndpoints := Config4 and Config4PeriodicInEndpointsMask;
  Hardware.DeviceInEndpoints := (Config4 and Config4InEndpointsMask) shr Config4InEndpointsShift;
  Hardware.DescriptorDma := (Config4 and Config4DescriptorDma) <> 0;
  Hardware.PowerOptimized := (Config4 and Config4PowerOptimized) <> 0;
  Hardware.Hibernation := (Config4 and Config4Hibernation) <> 0;
  Hardware.UtmiPhyDataWidth := (Config4 and Config4UtmiPhyDataWidthMask) shr Config4UtmiPhyDataWidthShift;
  Hardware.ActiveClockGating := (Config4 and Config4ActiveClockGatingSupported) <> 0;
  Hardware.IpgIsochronous := (Config4 and Config4IpgIsochronousSupported) <> 0;
  Hardware.ServiceIntervalMode := (Config4 and Config4ServiceIntervalSupported) <> 0;
  Hardware.RxFifoSize := RxFifoSize and RxFifoDepthMask;
  Hardware.HostNonPeriodicTxFifoSize := (NonPeriodicTxFifoSize and FifoSizeDepthMask) shr FifoSizeDepthShift;
  Hardware.HostPeriodicTxFifoSize := (PeriodicTxFifoSize and FifoSizeDepthMask) shr FifoSizeDepthShift;
end;

{ --- dwc2_set_default_params ----------------------------------------------------- }

procedure SetOtgCapabilities(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
begin
  case Hardware.OperatingMode of
    OpModeHnpSrpCapable:
      begin
        Params.HnpSupport := True;
        Params.SrpSupport := True;
      end;
    OpModeSrpOnlyCapable, OpModeSrpCapableDevice, OpModeSrpCapableHost:
      begin
        Params.HnpSupport := False;
        Params.SrpSupport := True;
      end;
  else
    Params.HnpSupport := False;
    Params.SrpSupport := False;
  end;
end;

procedure SetPhyType(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
var
  Value: LongWord;
begin
  Value := PhyTypeFullSpeed;
  if Hardware.HsPhyType <> HsPhyNotSupported then
  begin
    if (Hardware.HsPhyType = HsPhyUtmi) or (Hardware.HsPhyType = HsPhyUtmiUlpi) then
      Value := PhyTypeUtmi
    else
      Value := PhyTypeUlpi;
  end;
  { Linux sets the FS PHY for FS IOT cores and then overwrites it with
    Value: kept as it is. }
  if Dwc2IsFsIot(Hardware.SynopsysId) then
    Params.PhyType := PhyTypeFullSpeed;
  Params.PhyType := Value;
end;

procedure SetSpeed(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
var
  Value: LongWord;
begin
  if Params.PhyType = PhyTypeFullSpeed then
    Value := SpeedParamFull
  else
    Value := SpeedParamHigh;
  if Dwc2IsFsIot(Hardware.SynopsysId) then
    Value := SpeedParamFull;
  if Dwc2IsHsIot(Hardware.SynopsysId) then
    Value := SpeedParamHigh;
  Params.Speed := Value;
end;

procedure SetPhyUtmiWidth(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
begin
  { No generic PHY whose bus width would say 8. }
  if Hardware.UtmiPhyDataWidth = UtmiPhyDataWidth8 then
    Params.PhyUtmiWidth := 8
  else
    Params.PhyUtmiWidth := 16;
end;

procedure SetPowerDown(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
begin
  if Hardware.Hibernation then
    Params.PowerDown := PowerDownHibernation
  else if Hardware.PowerOptimized then
    Params.PowerDown := PowerDownPartial
  else
    Params.PowerDown := PowerDownNone;
end;

procedure SetLpm(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
begin
  Params.Lpm := Hardware.LpmMode;
  if Params.Lpm then
  begin
    Params.LpmClockGating := True;
    Params.Besl := True;
    Params.HirdThresholdEnable := True;
    Params.HirdThreshold := 4;
  end
  else
  begin
    Params.LpmClockGating := False;
    Params.Besl := False;
    Params.HirdThresholdEnable := False;
  end;
end;

procedure SetDefaultParams(const Hardware: TDwc2HardwareParams; out Params: TDwc2CoreParams);
var
  DmaCapable: Boolean;
begin
  ZeroBytes(@Params, SizeOf(Params));
  DmaCapable := Hardware.Architecture <> ArchitectureSlaveOnly;
  SetOtgCapabilities(Hardware, Params);
  SetPhyType(Hardware, Params);
  SetSpeed(Hardware, Params);
  SetPhyUtmiWidth(Hardware, Params);
  SetPowerDown(Hardware, Params);
  SetLpm(Hardware, Params);
  Params.PhyUlpiDdr := False;
  Params.PhyUlpiExternalVbus := False;
  Params.Eusb2Disconnect := False;
  Params.EnableDynamicFifo := Hardware.EnableDynamicFifo;
  Params.MultipleTxFifo := Hardware.MultipleTxFifo;
  Params.I2cEnable := Hardware.I2cEnable;
  Params.ActiveClockGating := Hardware.ActiveClockGating;
  Params.UlpiFsLs := False;
  Params.TermSelectDline := False;
  Params.ReloadControl := Hardware.SynopsysId >= Dwc2CoreRevision292a;
  Params.MicroframeScheduler := True;
  Params.ExternalIdPinControl := False;
  Params.IpgIsochronous := False;
  Params.ServiceInterval := False;
  Params.MaximumPacketCount := Hardware.MaximumPacketCount;
  Params.MaximumTransferSize := Hardware.MaximumTransferSize;
  Params.AhbConfig := AhbBurstIncr shl AhbConfigBurstLengthShift;
  Params.ReferenceClockPeriod := 33333;
  Params.SofCountWakeupAlert := 100;
  { The host's (dr_mode host). }
  Params.HostDma := DmaCapable;
  Params.DescriptorDma := False;
  Params.DescriptorDmaFullSpeed := False;
  Params.HostSupportFsLsLowPower := False;
  Params.HostLsLowPowerPhyClock := False;
  Params.HostChannels := Hardware.HostChannels;
  Params.HostRxFifoSize := Hardware.RxFifoSize;
  Params.HostNonPeriodicTxFifoSize := Hardware.HostNonPeriodicTxFifoSize;
  Params.HostPeriodicTxFifoSize := Hardware.HostPeriodicTxFifoSize;
end;

{ --- The platforms' values ---------------------------------------------------------- }

procedure NoOtg(var Params: TDwc2CoreParams);
begin
  Params.HnpSupport := False;
  Params.SrpSupport := False;
end;

procedure NoLpm(var Params: TDwc2CoreParams);
begin
  Params.Lpm := False;
  Params.LpmClockGating := False;
  Params.Besl := False;
  Params.HirdThresholdEnable := False;
end;

procedure SetHostFifos(var Params: TDwc2CoreParams; Rx, NonPeriodic, Periodic: LongWord);
begin
  Params.HostRxFifoSize := Rx;
  Params.HostNonPeriodicTxFifoSize := NonPeriodic;
  Params.HostPeriodicTxFifoSize := Periodic;
end;

procedure ApplyPlatformParams(Platform: TDwc2Platform; const Properties: TDwc2Properties;
  var Params: TDwc2CoreParams);
begin
  case Platform of
    Dwc2PlatformBroadcom:
      begin
        Params.HostRxFifoSize := 774;
        Params.MaximumTransferSize := 65535;
        Params.MaximumPacketCount := 511;
        Params.AhbConfig := $10;
      end;
    Dwc2PlatformHiSilicon:
      begin
        NoOtg(Params);
        Params.Speed := SpeedParamHigh;
        SetHostFifos(Params, 512, 512, 512);
        Params.MaximumTransferSize := 65535;
        Params.MaximumPacketCount := 511;
        Params.HostChannels := 16;
        Params.PhyType := PhyTypeUtmi;
        Params.PhyUtmiWidth := 8;
        Params.I2cEnable := False;
        Params.ReloadControl := False;
        Params.AhbConfig := AhbBurstIncr16 shl AhbConfigBurstLengthShift;
        Params.ChangeSpeedQuirk := True;
        Params.PowerDown := PowerDownNone;
      end;
    Dwc2PlatformIngenicJz4775:
      begin
        Params.HnpSupport := False;
        Params.Speed := SpeedParamHigh;
        Params.PhyType := PhyTypeUtmi;
        Params.PhyUtmiWidth := 16;
        Params.ActivateIngenicOverCurrentDetection := not Properties.DisableOverCurrent;
      end;
    Dwc2PlatformIngenicX1600:
      begin
        Params.HnpSupport := False;
        Params.Speed := SpeedParamHigh;
        Params.HostChannels := 16;
        Params.PhyType := PhyTypeUtmi;
        Params.PhyUtmiWidth := 16;
        Params.ActivateIngenicOverCurrentDetection := not Properties.DisableOverCurrent;
      end;
    Dwc2PlatformIngenicX2000:
      begin
        Params.HnpSupport := False;
        Params.Speed := SpeedParamHigh;
        SetHostFifos(Params, 1024, 1024, 1024);
        Params.HostChannels := 16;
        Params.PhyType := PhyTypeUtmi;
        Params.PhyUtmiWidth := 16;
        Params.ActivateIngenicOverCurrentDetection := not Properties.DisableOverCurrent;
      end;
    Dwc2PlatformRockchip:
      begin
        NoOtg(Params);
        SetHostFifos(Params, 525, 128, 256);
        Params.AhbConfig := AhbBurstIncr16 shl AhbConfigBurstLengthShift;
        Params.PowerDown := PowerDownNone;
        NoLpm(Params);
        Params.NoClockGating := True;
      end;
    Dwc2PlatformLantiqDanube:
      NoOtg(Params);
    Dwc2PlatformLantiqAse:
      begin
        NoOtg(Params);
        SetHostFifos(Params, 288, 128, 96);
        Params.AhbConfig := AhbBurstIncr16 shl AhbConfigBurstLengthShift;
      end;
    Dwc2PlatformLantiqXrx200:
      begin
        NoOtg(Params);
        SetHostFifos(Params, 288, 128, 136);
      end;
    Dwc2PlatformSamsungS3c6400:
      begin
        Params.PowerDown := PowerDownNone;
        Params.NoClockGating := True;
        Params.PhyUtmiWidth := 8;
      end;
    Dwc2PlatformAmlogic:
      begin
        NoOtg(Params);
        Params.Speed := SpeedParamHigh;
        SetHostFifos(Params, 512, 500, 500);
        Params.HostChannels := 16;
        Params.PhyType := PhyTypeUtmi;
        Params.AhbConfig := AhbBurstIncr8 shl AhbConfigBurstLengthShift;
        Params.PowerDown := PowerDownNone;
      end;
    Dwc2PlatformAmlogicG12a:
      NoLpm(Params);
    Dwc2PlatformAmlogicA1:
      begin
        NoOtg(Params);
        Params.Speed := SpeedParamHigh;
        SetHostFifos(Params, 192, 128, 128);
        Params.PhyType := PhyTypeUtmi;
        Params.PhyUtmiWidth := 8;
        Params.AhbConfig := AhbBurstIncr8 shl AhbConfigBurstLengthShift;
        NoLpm(Params);
      end;
    Dwc2PlatformAmcc:
      Params.AhbConfig := AhbBurstIncr16 shl AhbConfigBurstLengthShift;
    Dwc2PlatformSophgoCv1800:
      begin
        NoOtg(Params);
        Params.HostDma := False;
        Params.Speed := SpeedParamHigh;
        Params.PhyType := PhyTypeUtmi;
        Params.PhyUtmiWidth := 16;
        Params.AhbConfig := AhbBurstIncr16 shl AhbConfigBurstLengthShift;
        NoLpm(Params);
        Params.PowerDown := PowerDownNone;
      end;
    Dwc2PlatformStm32f4x9FullSpeed:
      begin
        NoOtg(Params);
        Params.Speed := SpeedParamFull;
        SetHostFifos(Params, 128, 96, 96);
        Params.MaximumPacketCount := 256;
        Params.PhyType := PhyTypeFullSpeed;
        Params.I2cEnable := False;
        Params.ActivateStmFsTransceiver := True;
      end;
    Dwc2PlatformStm32f7HighSpeed:
      SetHostFifos(Params, 622, 128, 256);
    Dwc2PlatformStm32mp15FullSpeed:
      begin
        NoOtg(Params);
        Params.Speed := SpeedParamFull;
        SetHostFifos(Params, 128, 96, 96);
        Params.MaximumPacketCount := 256;
        Params.PhyType := PhyTypeFullSpeed;
        Params.I2cEnable := False;
        Params.ActivateStmFsTransceiver := True;
        Params.ActivateStmIdVbusDetection := True;
        Params.AhbConfig := AhbBurstIncr16 shl AhbConfigBurstLengthShift;
        Params.PowerDown := PowerDownNone;
        Params.HostSupportFsLsLowPower := True;
        Params.HostLsLowPowerPhyClock := True;
      end;
    Dwc2PlatformStm32mp15HighSpeed:
      begin
        NoOtg(Params);
        Params.ActivateStmIdVbusDetection := not Properties.UsbRoleSwitch;
        SetHostFifos(Params, 440, 256, 256);
        Params.AhbConfig := AhbBurstIncr16 shl AhbConfigBurstLengthShift;
        Params.PowerDown := PowerDownNone;
        NoLpm(Params);
      end;
    Dwc2PlatformSocfpgaAgilex:
      begin
        Params.PowerDown := PowerDownNone;
        Params.NoClockGating := True;
      end;
    Dwc2PlatformLoongson:
      begin
        Params.PhyUtmiWidth := 8;
        Params.PowerDown := PowerDownPartial;
      end;
  end;
end;

{ --- dwc2_check_params --------------------------------------------------------------- }

procedure CheckOtgCapabilities(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
var
  Valid: Boolean;
begin
  Valid := True;
  if Params.HnpSupport and Params.SrpSupport then
  begin
    if Hardware.OperatingMode <> OpModeHnpSrpCapable then
      Valid := False;
  end
  else if not Params.HnpSupport then
  begin
    if Params.SrpSupport then
      case Hardware.OperatingMode of
        OpModeHnpSrpCapable, OpModeSrpOnlyCapable, OpModeSrpCapableDevice, OpModeSrpCapableHost: ;
      else
        Valid := False;
      end;
  end
  else
    Valid := False;
  if not Valid then
    SetOtgCapabilities(Hardware, Params);
end;

procedure CheckPhyType(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
var
  Valid: Boolean;
begin
  Valid := False;
  case Params.PhyType of
    PhyTypeFullSpeed:
      Valid := Hardware.FsPhyType = FsPhyDedicated;
    PhyTypeUtmi, PhyTypeUlpi:
      Valid := (Hardware.HsPhyType = HsPhyUtmi) or (Hardware.HsPhyType = HsPhyUtmiUlpi);
  end;
  if not Valid then
    SetPhyType(Hardware, Params);
end;

procedure CheckSpeed(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
var
  Valid: Boolean;
begin
  Valid := True;
  case Params.Speed of
    SpeedParamHigh:
      if Params.PhyType = PhyTypeFullSpeed then
        Valid := False;
    SpeedParamFull, SpeedParamLow: ;
  else
    Valid := False;
  end;
  if not Valid then
    SetSpeed(Hardware, Params);
end;

procedure CheckPhyUtmiWidth(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
var
  Valid: Boolean;
begin
  Valid := False;
  case Hardware.UtmiPhyDataWidth of
    UtmiPhyDataWidth8:
      Valid := Params.PhyUtmiWidth = 8;
    UtmiPhyDataWidth16:
      Valid := Params.PhyUtmiWidth = 16;
    UtmiPhyDataWidth8Or16:
      Valid := (Params.PhyUtmiWidth = 8) or (Params.PhyUtmiWidth = 16);
  end;
  if not Valid then
    SetPhyUtmiWidth(Hardware, Params);
end;

procedure CheckPowerDown(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
begin
  case Params.PowerDown of
    PowerDownNone: ;
    PowerDownPartial:
      if not Hardware.PowerOptimized then
        Params.PowerDown := PowerDownNone;
    PowerDownHibernation:
      if not Hardware.Hibernation then
        Params.PowerDown := PowerDownNone;
  else
    Params.PowerDown := PowerDownNone;
  end;
end;

procedure CheckEusb2Disconnect(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
begin
  if not Params.Eusb2Disconnect then
    Exit;
  if ((Hardware.SynopsysId and not Dwc2CoreRevisionMask) = Dwc2FsIotId) or
     ((Hardware.SynopsysId and Dwc2CoreRevisionMask) < (Dwc2CoreRevision500a and Dwc2CoreRevisionMask)) then
    Params.Eusb2Disconnect := False;
end;

procedure CheckRange(var Value: LongWord; Minimum, Maximum, Default: LongWord);
begin
  if (LongInt(Value) < LongInt(Minimum)) or (Value > Maximum) then
    Value := Default;
end;

procedure CheckBoolean(var Value: Boolean; Allowed: Boolean);
begin
  if Value and not Allowed then
    Value := False;
end;

procedure CheckParams(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams);
var
  DmaCapable: Boolean;
  HirdMaximum: LongWord;
begin
  DmaCapable := Hardware.Architecture <> ArchitectureSlaveOnly;
  CheckOtgCapabilities(Hardware, Params);
  CheckPhyType(Hardware, Params);
  CheckSpeed(Hardware, Params);
  CheckPhyUtmiWidth(Hardware, Params);
  CheckPowerDown(Hardware, Params);
  CheckEusb2Disconnect(Hardware, Params);
  CheckBoolean(Params.EnableDynamicFifo, Hardware.EnableDynamicFifo);
  CheckBoolean(Params.MultipleTxFifo, Hardware.MultipleTxFifo);
  CheckBoolean(Params.I2cEnable, Hardware.I2cEnable);
  CheckBoolean(Params.IpgIsochronous, Hardware.IpgIsochronous);
  CheckBoolean(Params.ActiveClockGating, Hardware.ActiveClockGating);
  CheckBoolean(Params.ReloadControl, Hardware.SynopsysId > Dwc2CoreRevision292a);
  CheckBoolean(Params.Lpm, Hardware.SynopsysId >= Dwc2CoreRevision280a);
  CheckBoolean(Params.Lpm, Hardware.LpmMode);
  CheckBoolean(Params.LpmClockGating, Params.Lpm);
  CheckBoolean(Params.Besl, Params.Lpm);
  CheckBoolean(Params.Besl, Hardware.SynopsysId >= Dwc2CoreRevision300a);
  CheckBoolean(Params.HirdThresholdEnable, Params.Lpm);
  if Params.Besl then
    HirdMaximum := 12
  else
    HirdMaximum := 7;
  CheckRange(Params.HirdThreshold, 0, HirdMaximum, 0);
  CheckBoolean(Params.ServiceInterval, Hardware.ServiceIntervalMode);
  CheckRange(Params.MaximumPacketCount, 15, Hardware.MaximumPacketCount, Hardware.MaximumPacketCount);
  CheckRange(Params.MaximumTransferSize, 2047, Hardware.MaximumTransferSize, Hardware.MaximumTransferSize);
  { The host's. }
  CheckBoolean(Params.HostDma, DmaCapable);
  CheckBoolean(Params.DescriptorDma, Params.HostDma);
  CheckBoolean(Params.DescriptorDmaFullSpeed, Params.DescriptorDma);
  CheckBoolean(Params.HostLsLowPowerPhyClock, Params.PhyType = PhyTypeFullSpeed);
  CheckRange(Params.HostChannels, 1, Hardware.HostChannels, Hardware.HostChannels);
  CheckRange(Params.HostRxFifoSize, 16, Hardware.RxFifoSize, Hardware.RxFifoSize);
  CheckRange(Params.HostNonPeriodicTxFifoSize, 16, Hardware.HostNonPeriodicTxFifoSize,
    Hardware.HostNonPeriodicTxFifoSize);
  CheckRange(Params.HostPeriodicTxFifoSize, 16, Hardware.HostPeriodicTxFifoSize, Hardware.HostPeriodicTxFifoSize);
end;

function Dwc2InitParams(const Hardware: TDwc2HardwareParams; Platform: TDwc2Platform;
  const Properties: TDwc2Properties; out Params: TDwc2CoreParams): Boolean;
const
  { Drivers.UsbTopology's. }
  UsbSpeedFull = 1;
  UsbSpeedLow = 2;
begin
  SetDefaultParams(Hardware, Params);
  { dwc2_get_device_properties: the host's part. }
  Params.OverCurrentDisable := Properties.DisableOverCurrent;
  ApplyPlatformParams(Platform, Properties, Params);
  { dwc2_limit_speed: "maximum-speed" full-speed lowers a high speed
  core to full speed (low speed is left as it is). }
  if (Properties.MaximumSpeed = UsbSpeedFull) and (Params.Speed = SpeedParamHigh) then
    Params.Speed := SpeedParamFull;
  CheckParams(Hardware, Params);
  Result := Properties.MaximumSpeed <> UsbSpeedLow;
end;

{ --- FIFOs and frames ------------------------------------------------------------------ }

function Dwc2CalculateDynamicFifo(const Hardware: TDwc2HardwareParams; var Params: TDwc2CoreParams): Boolean;
var
  Rx, NonPeriodic, Periodic: LongWord;
begin
  Rx := Params.HostRxFifoSize;
  NonPeriodic := Params.HostNonPeriodicTxFifoSize;
  Periodic := Params.HostPeriodicTxFifoSize;
  if Hardware.TotalFifoSize < Rx + NonPeriodic + Periodic then
  begin
    { "512 + 1 + 2 * host_channels... ": Linux's 516 + channels, 256,
      768. }
    Rx := 516 + Hardware.HostChannels;
    NonPeriodic := 256;
    Periodic := 768;
    Params.HostRxFifoSize := Rx;
    Params.HostNonPeriodicTxFifoSize := NonPeriodic;
    Params.HostPeriodicTxFifoSize := Periodic;
  end;
  Result := Hardware.TotalFifoSize >= Rx + NonPeriodic + Periodic;
end;

procedure Dwc2FifoRegisterValues(const Params: TDwc2CoreParams; out RxDepth, NonPeriodicTx, PeriodicTx,
  EndpointInfoBase: LongWord);
begin
  RxDepth := Params.HostRxFifoSize and RxFifoDepthMask;
  NonPeriodicTx := ((Params.HostNonPeriodicTxFifoSize shl FifoSizeDepthShift) and FifoSizeDepthMask) or
    (Params.HostRxFifoSize and FifoSizeStartAddressMask);
  PeriodicTx := ((Params.HostPeriodicTxFifoSize shl FifoSizeDepthShift) and FifoSizeDepthMask) or
    ((Params.HostRxFifoSize + Params.HostNonPeriodicTxFifoSize) and FifoSizeStartAddressMask);
  EndpointInfoBase := ((Params.HostRxFifoSize + Params.HostNonPeriodicTxFifoSize + Params.HostPeriodicTxFifoSize)
    shl DynamicFifoEndpointInfoBaseShift) and DynamicFifoEndpointInfoBaseMask;
end;

function Dwc2WritesEndpointInfoBase(const Hardware: TDwc2HardwareParams; const Params: TDwc2CoreParams): Boolean;
begin
  Result := Params.MultipleTxFifo and (Hardware.SynopsysId >= Dwc2CoreRevision291a);
end;

function Dwc2FrameInterval(UsbConfig, HostPort, FsPhyType: LongWord): LongWord;
var
  Clock: LongWord;
  PhySelect, UlpiUtmi, Phy16, LowPowerClock: Boolean;
begin
  Clock := 60;
  PhySelect := (UsbConfig and UsbConfigPhySelect) <> 0;
  UlpiUtmi := (UsbConfig and UsbConfigUlpiUtmiSelect) <> 0;
  Phy16 := (UsbConfig and UsbConfigPhyInterface16) <> 0;
  LowPowerClock := (UsbConfig and UsbConfigPhyLowPowerClockSelect) <> 0;
  { ULPI, 60 MHz. }
  if not PhySelect and UlpiUtmi and not Phy16 then
    Clock := 60;
  if PhySelect and (FsPhyType = FsPhySharedUlpi) then
    Clock := 48;
  if not LowPowerClock and not PhySelect and not UlpiUtmi and Phy16 then
    Clock := 30;
  if not LowPowerClock and not PhySelect and not UlpiUtmi and not Phy16 then
    Clock := 60;
  if LowPowerClock and not PhySelect and not UlpiUtmi and Phy16 then
    Clock := 48;
  if PhySelect and not Phy16 and (FsPhyType = FsPhySharedUtmi) then
    Clock := 48;
  if PhySelect and (FsPhyType = FsPhyDedicated) then
    Clock := 48;
  if ((HostPort and PortSpeedMask) shr PortSpeedShift) = PortSpeedHigh then
    Result := 125 * Clock - 1
  else
    Result := 1000 * Clock - 1;
end;

function Dwc2FsLsClockSelect(const Hardware: TDwc2HardwareParams; const Params: TDwc2CoreParams): LongWord;
begin
  if ((Hardware.HsPhyType = HsPhyUlpi) and (Hardware.FsPhyType = FsPhyDedicated) and Params.UlpiFsLs) or
     (Params.PhyType = PhyTypeFullSpeed) then
    Result := FsLsClock48Mhz
  else
    Result := FsLsClock30Or60Mhz;
end;

function Dwc2ClockSwitchTimer(const Hardware: TDwc2HardwareParams; const Params: TDwc2CoreParams;
  out Value: LongWord): Boolean;
begin
  Value := 0;
  if ((Hardware.SynopsysId and not Dwc2CoreRevisionMask) <> Dwc2OtgId) or (Hardware.SynopsysId < Dwc2CoreRevision500a) then
    Exit(False);
  if ((Hardware.HsPhyType = HsPhyUtmi) and (Hardware.FsPhyType = FsPhyNotSupported)) or
     ((Hardware.HsPhyType = HsPhyUlpi) and (Hardware.FsPhyType = FsPhyNotSupported)) or
     ((Hardware.HsPhyType = HsPhyNotSupported) and (Hardware.FsPhyType <> FsPhyNotSupported)) then
    Value := ClockSwitchTimerDisabled;
  if (Params.Speed = SpeedParamLow) and (Hardware.HsPhyType <> HsPhyNotSupported) and
     (Hardware.FsPhyType <> FsPhyNotSupported) then
    Value := ClockSwitchTimer147;
  Result := True;
end;

procedure Dwc2ReleaseText(SynopsysId: LongWord; out Text: ShortString);
const
  Digits: array[0..15] of Char = '0123456789abcdef';
begin
  Text[0] := #5;
  Text[1] := Digits[(SynopsysId shr 12) and $F];
  Text[2] := '.';
  Text[3] := Digits[(SynopsysId shr 8) and $F];
  Text[4] := Digits[(SynopsysId shr 4) and $F];
  Text[5] := Digits[SynopsysId and $F];
end;

end.
