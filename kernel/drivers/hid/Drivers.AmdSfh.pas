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
  AMD's sensor fusion hub (module amd-sfh, Linux's amd_sfh): the MP2
  (PCI 1022:15E4, its V1 and V2 interfaces) and SFH 1.1 (1022:164A,
  Phoenix and later: the Framework 16's). Each sensor the firmware
  reports becomes a HID device of its own, as Linux makes one per
  sensor: a function sub-node "hid.sensor-hub" (Io.HidFunctions) with
  the sensor's report descriptor (Drivers.AmdSfhDescriptors), its
  feature and input reports built from the firmware's readings
  (Drivers.AmdSfhCore), so the HID sensor hub (kernel or user mode)
  drives the light sensor and accelerometer as it drives an I2C hub's.

  The firmware is started from a worker thread (SFH 1.1 wants five
  seconds before its memory is read), which then gives every enabled
  sensor's input report each 200 ms (amd_sfh_work_buffer). GET_REPORT
  is answered at once; SET_REPORT is taken and ignored, as the
  reference does.

  Options: amd_sfh.sensor_mask=N (the MP2's sensors, Linux's
  sensor_mask). /dev/amd_sfh's view hpd (SFH 1.1 with a presence
  sensor): enabled or disabled, written as Linux's sysfs attribute.

  Left out: the MP2's interrupt (its handler only clears the
  interrupt's registers; the worker clears them instead and INTx stays
  off), the tablet mode auxiliary device and amd_get_sfh_info (AMD
  PMF's Smart PC inputs: no consumer here).
}
unit Drivers.AmdSfh;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterAmdSfhDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Options,
  Kernel.Scheduler,
  Kernel.Threads,
  Memory.DeviceMapping,
  Memory.KernelHeap,
  Processes.Thread,
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Io.Dma,
  Io.Pci,
  Io.PciBus,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctions,
  Io.SubFunctionMatching,
  Io.HidFunctions,
  Io.PowerManagement,
  Io.ViewText,
  Io.DiagnosticFiles,
  Debug.Output,
  Drivers.AmdSfhCore,
  Drivers.AmdSfhDescriptors;

const
  ThreadPriority = 8;
  ResponseTimeoutMilliseconds = 10000;
  Sfh11SettleMilliseconds = 5000;
  EndMilliseconds = 15000;
  HidUsagePageSensor = $20;

type
  TSfhGeneration = (Mp2V1, Mp2V2, Sfh11);

  PSfhSensor = ^TSfhSensor;
  TSfhSensor = record
    Index: Byte;
    Kind: TSfhSensorKind;
    Status: LongWord;
    ReportId: Byte;
    Buffer: TDmaBuffer;
    HasBuffer: Boolean;
    Fn: PHidFunction;
    Hub: Pointer;
  end;

  PSfhHub = ^TSfhHub;
  TSfhHub = record
    Node: PDeviceNode;
    Pci: PPciDevice;
    Registers: PByte;
    RegistersSize: QWord;
    Generation: TSfhGeneration;
    { SFH 1.1 on family 1Ah: the other register window (rver 1). }
    OtherWindow: Boolean;
    Memory: PByte;
    ActiveControl: LongWord;
    InterruptDisable: Boolean;
    MaskOverride: LongInt;
    Lock: TMutex;
    Count: LongInt;
    Sensors: array[0..AmdSfhMaximumHidDevices - 1] of TSfhSensor;
    AnyEnabled: Boolean;
    InitDone: Boolean;
    PresenceFound: Boolean;
    PresenceEnabled: Boolean;
    LightFound: Boolean;
    SraFound: Boolean;
    Suspended: Boolean;
    Stopping: Boolean;
    Wake: TEvent;
    Ended: TEvent;
    WorkerRunning: Boolean;
    Views: PDiagnosticFile;
  end;

var
  SfhMatches: array[0..2] of TDeviceMatch;
  SfhDescription: TDriverDescription;

procedure Say(Hub: PSfhHub; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('amd-sfh');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- Registers ---------------------------------------------------------------------- }

function C2p(Hub: PSfhHub; Index: LongWord): LongWord;
begin
  if Hub^.OtherWindow then
    Result := $10900 + Index * 4
  else
    Result := $10500 + Index * 4;
end;

function P2c(Hub: PSfhHub; Index: LongWord): LongWord;
begin
  if Hub^.OtherWindow then
    Result := $10500 + Index * 4
  else
    Result := $10680 + Index * 4;
end;

function ReadRegister(Hub: PSfhHub; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Hub^.Registers + Offset)^;
end;

procedure WriteRegister(Hub: PSfhHub; Offset, Value: LongWord);
begin
  PLongWord(Hub^.Registers + Offset)^ := Value;
end;

procedure WriteRegister64(Hub: PSfhHub; Offset: LongWord; Value: QWord);
begin
  PQWord(Hub^.Registers + Offset)^ := Value;
end;

{ amd_sfh_clear_intr_v2 (the MP2 before V2 has none). }
procedure ClearInterrupt(Hub: PSfhHub);
begin
  if Hub^.Generation = Mp2V1 then
    Exit;
  if ReadRegister(Hub, P2c(Hub, 4)) <> 0 then
  begin
    WriteRegister(Hub, P2c(Hub, 4), 0);
    WriteRegister(Hub, P2c(Hub, 5), $F);
  end;
end;

{ --- Commands ----------------------------------------------------------------------- }

procedure StartSensor(Hub: PSfhHub; Sensor: PSfhSensor);
var
  MemoryType: Byte;
begin
  case Hub^.Generation of
    Mp2V1:
      begin
        WriteRegister64(Hub, AmdC2pMessage2, Sensor^.Buffer.DeviceAddress);
        WriteRegister(Hub, AmdC2pMessage1, Mp2CommandParameter);
        WriteRegister(Hub, AmdC2pMessage0, Mp2Command(SfhCommandEnableSensor, Sensor^.Index,
          AmdSfhIdleLoopMilliseconds));
      end;
    Mp2V2:
      begin
        MemoryType := Mp2MemoryUseDram;
        if Sensor^.Index = Mp2LightIndex then
          MemoryType := Mp2MemoryUseC2pRegister;
        WriteRegister64(Hub, AmdC2pMessage1, Sensor^.Buffer.DeviceAddress);
        WriteRegister(Hub, AmdC2pMessage0, Mp2V2Command(SfhCommandEnableSensor, Sensor^.Index,
          AmdSfhIdleLoopMilliseconds, Hub^.InterruptDisable, MemoryType));
      end;
    Sfh11:
      WriteRegister(Hub, C2p(Hub, 0), Sfh11Command(SfhCommandEnableSensor, Sensor^.Index));
  end;
end;

procedure StopSensor(Hub: PSfhHub; Sensor: PSfhSensor);
begin
  case Hub^.Generation of
    Mp2V1:
      begin
        WriteRegister64(Hub, AmdC2pMessage2, 0);
        WriteRegister(Hub, AmdC2pMessage0, Mp2Command(SfhCommandDisableSensor, Sensor^.Index, 0));
      end;
    Mp2V2:
      begin
        WriteRegister64(Hub, AmdC2pMessage1, 0);
        WriteRegister(Hub, AmdC2pMessage0, Mp2V2Command(SfhCommandDisableSensor, Sensor^.Index, 0,
          Hub^.InterruptDisable, 0));
      end;
    Sfh11:
      begin
        WriteRegister64(Hub, C2p(Hub, 1), 0);
        WriteRegister(Hub, C2p(Hub, 0), Sfh11Command(SfhCommandDisableSensor, Sensor^.Index));
      end;
  end;
end;

procedure StopAllSensors(Hub: PSfhHub);
begin
  case Hub^.Generation of
    Mp2V1: WriteRegister(Hub, AmdC2pMessage0, Mp2Command(SfhCommandStopAllSensors, 0, 0));
    Mp2V2: WriteRegister(Hub, AmdC2pMessage0, Mp2V2Command(SfhCommandStopAllSensors, 0, 0, Hub^.InterruptDisable, 0));
    Sfh11: WriteRegister(Hub, C2p(Hub, 0), Sfh11Command(SfhCommandDisableSensor, $F));
  end;
end;

{ amd_sfh_wait_for_response: the MP2 before V2 does not answer (the
  status asked for is the answer); V2 answers the status or
  SensorDisabled after ten seconds; 1.1 answers 0 or -1. }
function WaitForResponse(Hub: PSfhHub; Sensor: Byte; Wanted: LongWord): LongInt;
var
  Deadline: QWord;
  Response: LongWord;
begin
  case Hub^.Generation of
    Mp2V1:
      Exit(LongInt(Wanted));
    Mp2V2:
      Result := SensorDisabled;
  else
    Result := -1;
  end;
  Deadline := UptimeMilliseconds + ResponseTimeoutMilliseconds;
  repeat
    if Hub^.Generation = Mp2V2 then
    begin
      Response := ReadRegister(Hub, $10680);
      if Mp2V2ResponseMatches(Response, Sensor, Wanted) then
        Exit(LongInt(Mp2V2ResponseCode(Response)));
    end
    else
    begin
      Response := ReadRegister(Hub, P2c(Hub, 0));
      if Sfh11ResponseMatches(Response, Sensor, Wanted) then
        Exit(0);
    end;
    if UptimeMilliseconds >= Deadline then
      Exit;
    SleepMilliseconds(1);
  until False;
end;

{ --- Reports ------------------------------------------------------------------------ }

function SensorReading(Hub: PSfhHub; Sensor: PSfhSensor; out Reading: TSfhReading): Boolean;
var
  Register: Int64;
  Data: PByte;
  Color: Boolean;
begin
  Result := True;
  if Hub^.Generation = Sfh11 then
  begin
    Data := nil;
    if Sensor^.Kind <> SfhPresence then
      Data := Hub^.Memory + Sfh11SensorDataOffset + LongWord(Sensor^.Index) * Sfh11SensorDataSize;
    { s_prop[ALS_IDX].sf.feat bit 1: the color values. }
    Color := ((PLongWord(Hub^.Memory + 16 + Sfh11LightIndex * 4)^ shr 16) and 2) <> 0;
    Sfh11Reading(Sensor^.Kind, Data, Color, ReadRegister(Hub, C2p(Hub, 4)), Reading);
  end
  else
  begin
    if not Sensor^.HasBuffer then
      Exit(False);
    Register := -1;
    if Sensor^.Kind = SfhPresence then
      Register := ReadRegister(Hub, AmdC2pMessage0 + 4 * 4)
    else if (Sensor^.Kind = SfhLight) and ((Hub^.ActiveControl and $F) = AmdV2Status) then
      Register := ReadRegister(Hub, AmdC2pMessage0 + 5 * 4);
    Mp2Reading(Sensor^.Kind, Sensor^.Index, PLongWord(Sensor^.Buffer.Address), Register, Reading);
  end;
end;

function GetSensorReport(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Capacity: LongWord): LongWord;
var
  Sensor: PSfhSensor;
  Hub: PSfhHub;
  Report: TSfhReport;
  Reading: TSfhReading;
begin
  Sensor := PSfhSensor(Context);
  Hub := PSfhHub(Sensor^.Hub);
  Result := 0;
  AcquireMutex(Hub^.Lock);
  if Kind = HidFunctionReportFeature then
    Result := BuildSfhFeatureReport(Sensor^.Kind, Id, Report)
  else if Kind = HidFunctionReportInput then
  begin
    Sensor^.ReportId := Id;
    if SensorReading(Hub, Sensor, Reading) then
      Result := BuildSfhInputReport(Sensor^.Kind, Id, Reading, Report);
  end;
  ReleaseMutex(Hub^.Lock);
  if Result > Capacity then
    Result := Capacity;
  if Result > 0 then
    CopyMemory(Buffer, @Report[0], Result);
end;

function SetSensorReport(Context: Pointer; Kind, Id: Byte; Buffer: PByte; Length: LongWord): Boolean;
begin
  { amd_sfh_set_report: taken, nothing done. }
  Result := True;
end;

procedure DescriptorOf(Kind: TSfhSensorKind; out Descriptor: PByte; out Length: LongWord);
begin
  case Kind of
    SfhAccelerometer:
      begin
        Descriptor := @AmdSfhAccelerometerDescriptor[0];
        Length := SizeOf(AmdSfhAccelerometerDescriptor);
      end;
    SfhGyroscope:
      begin
        Descriptor := @AmdSfhGyroscopeDescriptor[0];
        Length := SizeOf(AmdSfhGyroscopeDescriptor);
      end;
    SfhCompass:
      begin
        Descriptor := @AmdSfhCompassDescriptor[0];
        Length := SizeOf(AmdSfhCompassDescriptor);
      end;
    SfhLight:
      begin
        Descriptor := @AmdSfhLightDescriptor[0];
        Length := SizeOf(AmdSfhLightDescriptor);
      end;
    SfhPresence:
      begin
        Descriptor := @AmdSfhPresenceDescriptor[0];
        Length := SizeOf(AmdSfhPresenceDescriptor);
      end;
  else
    begin
      Descriptor := nil;
      Length := 0;
    end;
  end;
end;

{ amdtp_hid_probe: the sensor's HID device. }
function MakeHidDevice(Hub: PSfhHub; Position: LongInt): Boolean;
var
  Sensor: PSfhSensor;
  Fn: PHidFunction;
  Identity: TSubFunctionIdentity;
  Instance: array[0..15] of Char;
  Title: array[0..47] of Char;
  Reading: TSfhReading;
  Report: TSfhReport;
begin
  Result := False;
  Sensor := @Hub^.Sensors[Position];
  Fn := AllocateZeroedKernelMemory(SizeOf(THidFunction));
  if Fn = nil then
    Exit;
  InitializeHidFunction(Fn^);
  DescriptorOf(Sensor^.Kind, Fn^.Descriptor, Fn^.DescriptorLength);
  Fn^.Context := Sensor;
  Fn^.GetReport := @GetSensorReport;
  Fn^.SetReport := @SetSensorReport;
  Fn^.BusType := AmdSfhBus;
  Fn^.Vendor := AmdSfhHidVendor;
  Fn^.Product := AmdSfhHidProduct;
  Fn^.Version := 0;
  Fn^.NumberedReports := True;
  { The descriptor's first usage (page 0x20, the sensor's type). }
  Fn^.Application := (LongWord(HidUsagePageSensor) shl 16) or Fn^.Descriptor[3];
  FillMemory(@Reading, SizeOf(Reading), 0);
  Fn^.MaximumInput := BuildSfhInputReport(Sensor^.Kind, Sensor^.ReportId, Reading, Report);
  AddHidFunctionReportId(Fn^, Sensor^.ReportId);
  CopyText(@Fn^.Location[0], 'pcie_mp2_amd', SizeOf(Fn^.Location));
  FillMemory(@Identity, SizeOf(Identity), 0);
  CopyText(@Identity.Name[0], HidSensorHubFunction, SizeOf(Identity.Name));
  CopyText(@Instance[0], 'sensor', SizeOf(Instance));
  Instance[6] := Char(Ord('0') + Position);
  Instance[7] := #0;
  CopyText(@Title[0], 'hid-amdsfh 1022:0001 ', SizeOf(Title));
  CopyText(@Title[21], SensorKindName(Sensor^.Kind), SizeOf(Title) - 21);
  if CreateSubFunctionNode(Hub^.Node, @Instance[0], Identity, @Title[0], Fn) = nil then
  begin
    FreeKernelMemory(Fn);
    Exit;
  end;
  Sensor^.Fn := Fn;
  Result := True;
end;

{ --- Start ------------------------------------------------------------------------- }

function PrepareSensor(Hub: PSfhHub; Position: LongInt; Index: Byte): Boolean;
var
  Sensor: PSfhSensor;
  Attributes: TDmaAttributes;
begin
  Sensor := @Hub^.Sensors[Position];
  FillMemory(Sensor, SizeOf(TSfhSensor), 0);
  Sensor^.Hub := Hub;
  Sensor^.Index := Index;
  Sensor^.Status := SensorDisabled;
  if Hub^.Generation = Sfh11 then
    Sensor^.Kind := Sfh11KindOf(Index)
  else
  begin
    Sensor^.Kind := Mp2KindOf(Index);
    { dmam_alloc_coherent(sizeof(int) * 8): the firmware's readings. }
    GetPciDmaAttributes(Hub^.Pci, Attributes);
    Sensor^.HasBuffer := AllocateDmaBuffer(Attributes, 32, DmaShared, Sensor^.Buffer);
    if not Sensor^.HasBuffer then
      Exit(False);
  end;
  Sensor^.ReportId := SensorReportId(Sensor^.Kind);
  Result := True;
end;

procedure StopEnabledSensors(Hub: PSfhHub; KeepPresence: Boolean);
var
  Position: LongInt;
  Status: LongInt;
  Sensor: PSfhSensor;
begin
  for Position := 0 to Hub^.Count - 1 do
  begin
    Sensor := @Hub^.Sensors[Position];
    if KeepPresence and (Sensor^.Kind = SfhPresence) then
      Continue;
    if Sensor^.Status <> SensorEnabled then
      Continue;
    StopSensor(Hub, Sensor);
    if Hub^.Generation = Sfh11 then
    begin
      Status := WaitForResponse(Hub, Sensor^.Index, SfhCommandDisableSensor);
      if Status = 0 then
        Status := SensorDisabled;
    end
    else
      Status := WaitForResponse(Hub, Sensor^.Index, SensorDisabled);
    if Status <> SensorEnabled then
      Sensor^.Status := SensorDisabled;
  end;
end;

procedure StartDisabledSensors(Hub: PSfhHub);
var
  Position: LongInt;
  Status: LongInt;
  Sensor: PSfhSensor;
begin
  for Position := 0 to Hub^.Count - 1 do
  begin
    Sensor := @Hub^.Sensors[Position];
    { SFH 1.1 leaves the presence sensor to its attribute. }
    if (Hub^.Generation = Sfh11) and (Sensor^.Kind = SfhPresence) then
      Continue;
    if Sensor^.Status <> SensorDisabled then
      Continue;
    StartSensor(Hub, Sensor);
    if Hub^.Generation = Sfh11 then
    begin
      Status := WaitForResponse(Hub, Sensor^.Index, SfhCommandEnableSensor);
      if Status = 0 then
        Status := SensorEnabled;
    end
    else
      Status := WaitForResponse(Hub, Sensor^.Index, SensorEnabled);
    if Status = SensorEnabled then
      Sensor^.Status := SensorEnabled;
  end;
end;

procedure ToggleHpd(Hub: PSfhHub; Enable: Boolean);
var
  Position: LongInt;
  Status: LongInt;
  Sensor: PSfhSensor;
begin
  if Hub^.PresenceEnabled = Enable then
    Exit;
  for Position := 0 to Hub^.Count - 1 do
  begin
    Sensor := @Hub^.Sensors[Position];
    if Sensor^.Kind <> SfhPresence then
      Continue;
    if Enable then
    begin
      StartSensor(Hub, Sensor);
      Status := WaitForResponse(Hub, Sensor^.Index, SfhCommandEnableSensor);
      if Status = 0 then
        Status := SensorEnabled;
      if Status = SensorEnabled then
        Sensor^.Status := SensorEnabled;
    end
    else
    begin
      StopSensor(Hub, Sensor);
      Status := WaitForResponse(Hub, Sensor^.Index, SfhCommandDisableSensor);
      if Status = 0 then
        Status := SensorDisabled;
      if Status <> SensorEnabled then
        Sensor^.Status := SensorDisabled;
    end;
    Break;
  end;
  Hub^.PresenceEnabled := Enable;
end;

{ amd_sfh_hid_client_init (the MP2). }
function StartMp2Sensors(Hub: PSfhHub): LongInt;
var
  Indexes: array[0..AmdSfhMaximumHidDevices - 1] of Byte;
  Position: LongInt;
  Sensor: PSfhSensor;
begin
  Hub^.Count := Mp2SensorList(Hub^.ActiveControl, Hub^.MaskOverride, @Indexes[0]);
  if Hub^.Count = 0 then
    Exit(-19);
  for Position := 0 to Hub^.Count - 1 do
  begin
    if not PrepareSensor(Hub, Position, Indexes[Position]) then
      Exit(-12);
    Sensor := @Hub^.Sensors[Position];
    if (Sensor^.Kind = SfhOther) and (Sensor^.Index <> Mp2OperatingModeIndex) then
      Exit(-22);
    StartSensor(Hub, Sensor);
    Sensor^.Status := LongWord(WaitForResponse(Hub, Sensor^.Index, SensorEnabled));
    if Sensor^.Status = SensorEnabled then
      Hub^.AnyEnabled := True;
  end;
  if not Hub^.AnyEnabled or ((Hub^.Generation = Mp2V2) and
     (((ReadRegister(Hub, $10684) and SensorDiscoveryStatusMask) shr SensorDiscoveryStatusShift) = 0)) then
  begin
    if Hub^.AnyEnabled then
      Say(Hub, 'Failed to discover, sensors not enabled is 1')
    else
      Say(Hub, 'Failed to discover, sensors not enabled is 0');
    Exit(-95);
  end;
  for Position := 0 to Hub^.Count - 1 do
  begin
    Sensor := @Hub^.Sensors[Position];
    if Sensor^.Index = Mp2OperatingModeIndex then
      Continue;
    if Sensor^.Status = SensorEnabled then
    begin
      if not MakeHidDevice(Hub, Position) then
        Exit(-12);
    end
    else
      Sensor^.Status := SensorDisabled;
  end;
  Result := 0;
end;

{ amd_sfh1_1_init and amd_sfh1_1_hid_client_init. }
function StartSfh11Sensors(Hub: PSfhHub): LongInt;
var
  Base: QWord;
  Indexes: array[0..Sfh11MaximumIndex - 1] of Byte;
  Position: LongInt;
  Sensor: PSfhSensor;
  Status: LongInt;
begin
  Base := QWord(ReadRegister(Hub, C2p(Hub, 22))) shl 21;
  Hub^.Memory := MapDeviceMemory(Base, Sfh11MemorySize);
  if Hub^.Memory = nil then
    Exit(-12);
  { The firmware takes its time with its configuration first. }
  SleepMilliseconds(Sfh11SettleMilliseconds);
  if Hub^.Stopping then
    Exit(-4);
  if (PLongWord(Hub^.Memory + 4)^ = 0) or ((PLongWord(Hub^.Memory + 8)^ and $FFFF) = 0) then
  begin
    Say(Hub, 'No sensor registered');
    Exit(-95);
  end;
  Hub^.Count := Sfh11SensorList(PLongWord(Hub^.Memory + 8)^ and $FFFF, @Indexes[0]);
  if Hub^.Count > AmdSfhMaximumHidDevices then
    Hub^.Count := AmdSfhMaximumHidDevices;
  if Hub^.Count = 0 then
    Exit(-19);
  for Position := 0 to Hub^.Count - 1 do
  begin
    PrepareSensor(Hub, Position, Indexes[Position]);
    Sensor := @Hub^.Sensors[Position];
    if Sensor^.Index = Sfh11SraIndex then
    begin
      WriteRegister(Hub, P2c(Hub, 0), 0);
      StartSensor(Hub, Sensor);
      Status := WaitForResponse(Hub, Sensor^.Index, SfhCommandEnableSensor);
      if Status = 0 then
      begin
        Sensor^.Status := SensorEnabled;
        Hub^.AnyEnabled := True;
        Hub^.SraFound := True;
      end;
      Continue;
    end;
    StopSensor(Hub, Sensor);
    WaitForResponse(Hub, Sensor^.Index, SfhCommandDisableSensor);
    WriteRegister(Hub, P2c(Hub, 0), 0);
    StartSensor(Hub, Sensor);
    if WaitForResponse(Hub, Sensor^.Index, SfhCommandEnableSensor) = 0 then
      Sensor^.Status := SensorEnabled
    else
      Sensor^.Status := SensorDisabled;
  end;
  for Position := 0 to Hub^.Count - 1 do
  begin
    Sensor := @Hub^.Sensors[Position];
    if (Sensor^.Index = Sfh11SraIndex) or (Sensor^.Status <> SensorEnabled) then
      Continue;
    Hub^.AnyEnabled := True;
    if not MakeHidDevice(Hub, Position) then
      Exit(-12);
    case Sensor^.Kind of
      SfhPresence:
        begin
          Hub^.PresenceFound := True;
          Hub^.PresenceEnabled := True;
          ToggleHpd(Hub, False);
        end;
      SfhLight:
        Hub^.LightFound := True;
    end;
  end;
  if not Hub^.AnyEnabled then
  begin
    Say(Hub, 'No sensor registered, sensors not enabled is 0');
    Exit(-95);
  end;
  Result := 0;
end;

procedure SaySensors(Hub: PSfhHub);
var
  Buffer: array[0..255] of Char;
  View: TViewText;
  Position: LongInt;
begin
  StartViewText(View, @Buffer[0], SizeOf(Buffer));
  case Hub^.Generation of
    Mp2V1: AddViewText(View, 'MP2');
    Mp2V2: AddViewText(View, 'MP2 V2');
    Sfh11:
      begin
        AddViewText(View, 'SFH 1.1, firmware 0x');
        AddViewHex(View, PLongWord(Hub^.Memory + 4)^, 1);
      end;
  end;
  AddViewText(View, ':');
  for Position := 0 to Hub^.Count - 1 do
  begin
    AddViewCharacter(View, ' ');
    if Hub^.Sensors[Position].Kind = SfhOther then
    begin
      AddViewText(View, 'sid 0x');
      AddViewHex(View, Hub^.Sensors[Position].Index, 1);
    end
    else
      AddViewText(View, SensorKindName(Hub^.Sensors[Position].Kind));
    if Hub^.Sensors[Position].Status = SensorEnabled then
      AddViewText(View, ' (on)')
    else
      AddViewText(View, ' (off)');
  end;
  Say(Hub, View.Buffer);
end;

{ --- The worker -------------------------------------------------------------------- }

procedure PollSensors(Hub: PSfhHub);
var
  Position: LongInt;
  Sensor: PSfhSensor;
  Reading: TSfhReading;
  Reports: array[0..AmdSfhMaximumHidDevices - 1] of TSfhReport;
  Lengths: array[0..AmdSfhMaximumHidDevices - 1] of LongWord;
begin
  AcquireMutex(Hub^.Lock);
  ClearInterrupt(Hub);
  for Position := 0 to Hub^.Count - 1 do
  begin
    Lengths[Position] := 0;
    Sensor := @Hub^.Sensors[Position];
    if (Sensor^.Status = SensorEnabled) and (Sensor^.Fn <> nil) and SensorReading(Hub, Sensor, Reading) then
      Lengths[Position] := BuildSfhInputReport(Sensor^.Kind, Sensor^.ReportId, Reading, Reports[Position]);
  end;
  ReleaseMutex(Hub^.Lock);
  { Handed on with no lock held. }
  for Position := 0 to Hub^.Count - 1 do
    if Lengths[Position] > 0 then
      DeliverHidInput(Hub^.Sensors[Position].Fn, @Reports[Position][0], Lengths[Position]);
end;

procedure RunWorker(Context: Pointer);
var
  Hub: PSfhHub;
  Status: LongInt;
  Buffer: array[0..95] of Char;
  View: TViewText;
begin
  Hub := PSfhHub(Context);
  AcquireMutex(Hub^.Lock);
  if Hub^.Generation = Sfh11 then
    Status := StartSfh11Sensors(Hub)
  else
    Status := StartMp2Sensors(Hub);
  ClearInterrupt(Hub);
  Hub^.InitDone := Status = 0;
  ReleaseMutex(Hub^.Lock);
  if Status <> 0 then
  begin
    if (Status <> -95) and (Status <> -19) and (Status <> -4) then
    begin
      StartViewText(View, @Buffer[0], SizeOf(Buffer));
      AddViewText(View, 'amd_sfh_hid_client_init failed err ');
      AddViewSigned(View, Status);
      Say(Hub, View.Buffer);
    end;
  end
  else
    SaySensors(Hub);
  while Hub^.InitDone and not Hub^.Stopping do
  begin
    WaitForEventWithOptions(Hub^.Wake, AmdSfhIdleLoopMilliseconds, False);
    if not Hub^.Stopping and not Hub^.Suspended then
      PollSensors(Hub);
  end;
  SignalEvent(Hub^.Ended);
end;

{ --- Views, power ------------------------------------------------------------------- }

procedure RenderView(Context: Pointer; Index: LongInt; var View: TViewText);
var
  Hub: PSfhHub;
begin
  Hub := PSfhHub(Context);
  if Hub^.PresenceEnabled then
    AddViewLine(View, 'enabled')
  else
    AddViewLine(View, 'disabled');
end;

function WriteView(Context: Pointer; Index: LongInt; Text: PChar; Count: LongWord): LongInt;
var
  Hub: PSfhHub;
  Enable: Boolean;
begin
  Hub := PSfhHub(Context);
  { The attribute is only there with a presence sensor. }
  if not Hub^.PresenceFound then
    Exit(-19);
  if Count = 0 then
    Exit(-22);
  case Text[0] of
    '1', 'y', 'Y', 't', 'T': Enable := True;
    '0', 'n', 'N', 'f', 'F': Enable := False;
    'o', 'O':
      if (Count >= 2) and (Text[1] in ['n', 'N']) then
        Enable := True
      else if (Count >= 2) and (Text[1] in ['f', 'F']) then
        Enable := False
      else
        Exit(-22);
  else
    Exit(-22);
  end;
  AcquireMutex(Hub^.Lock);
  ToggleHpd(Hub, Enable);
  ReleaseMutex(Hub^.Lock);
  Result := LongInt(Count);
end;

procedure SuspendHub(Context: Pointer);
var
  Hub: PSfhHub;
begin
  Hub := PSfhHub(Context);
  if not Hub^.InitDone then
    Exit;
  AcquireMutex(Hub^.Lock);
  Hub^.Suspended := True;
  if Hub^.AnyEnabled or (Hub^.Generation <> Sfh11) then
    StopEnabledSensors(Hub, True);
  ClearInterrupt(Hub);
  ReleaseMutex(Hub^.Lock);
end;

procedure ResumeHub(Context: Pointer);
var
  Hub: PSfhHub;
begin
  Hub := PSfhHub(Context);
  if not Hub^.InitDone then
    Exit;
  AcquireMutex(Hub^.Lock);
  if Hub^.AnyEnabled or (Hub^.Generation <> Sfh11) then
    StartDisabledSensors(Hub);
  Hub^.Suspended := False;
  ClearInterrupt(Hub);
  ReleaseMutex(Hub^.Lock);
end;

{ --- The driver -------------------------------------------------------------------- }

function DmiText(StructureType: Byte; Field: Integer; Text: PChar; Capacity: LongInt): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
begin
  Table := ReportedSmbiosTable(Header);
  Result := (Table <> nil) and FindSmbiosString(Table, Header.TableLength, StructureType, Field, Text, Capacity);
end;

{ DMI_MATCH: a substring. }
function Contains(Text, Part: PChar): Boolean;
var
  Start, Index: LongInt;
begin
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Index := 0;
    while (Part[Index] <> #0) and (Text[Start + Index] = Part[Index]) do
      Inc(Index);
    if Part[Index] = #0 then
      Exit(True);
    Inc(Start);
  end;
  Result := Part[0] = #0;
end;

function StartSfh(Node: PDeviceNode): TDeviceStartStatus;
const
  SystemStructure = 1;
  ManufacturerField = 4;
  ProductField = 5;
var
  Hub: PSfhHub;
  Bar: TPciBar;
  Vendor, Product: array[0..63] of Char;
  HasVendor, HasProduct: Boolean;
  Cpu: TCpuidResult;
  Family: LongWord;
  Option: QWord;
  Views: TDiagnosticViews;
begin
  Result := DeviceStartFailed;
  HasVendor := DmiText(SystemStructure, ManufacturerField, @Vendor[0], SizeOf(Vendor));
  HasProduct := DmiText(SystemStructure, ProductField, @Product[0], SizeOf(Product));
  { Chromebooks use the EC's sensor hub and leave the MP2 off. }
  if HasVendor and Contains(@Vendor[0], 'Google') then
  begin
    SetNodeReason(Node, 'a Chromebook: its EC has the sensors');
    Exit(DeviceStartDeclined);
  end;
  Hub := AllocateZeroedKernelMemory(SizeOf(TSfhHub));
  if Hub = nil then
    Exit;
  Hub^.Node := Node;
  Hub^.Pci := PciOfNode(Node);
  Hub^.InterruptDisable := True;
  if HasVendor and HasProduct and Contains(@Vendor[0], 'HP') and Contains(@Product[0], 'HP ProBook x360 435 G7') then
    Hub^.InterruptDisable := False;
  Hub^.MaskOverride := -1;
  if GetKernelOptionNumber('amd_sfh.sensor_mask', Option) then
    Hub^.MaskOverride := LongInt(Option)
  else if HasProduct and (Contains(@Product[0], 'HP ENVY x360 Convertible 13-ag0xxx') or
          Contains(@Product[0], 'HP ENVY x360 Convertible 15-cp0xxx')) then
    Hub^.MaskOverride := Mp2AccelerometerEnable or Mp2MagnetometerEnable;
  if not PciReadBar(Hub^.Pci, 2, Bar) or Bar.IsIoPort or (Bar.PhysicalAddress = 0) then
  begin
    SetNodeReason(Node, 'BAR 2 is not IORESOURCE_MEM');
    FreeKernelMemory(Hub);
    Exit;
  end;
  if Bar.SizeInBytes < AmdSfhMinimumBarSize then
  begin
    SetNodeReason(Node, 'BAR 2 is too small');
    FreeKernelMemory(Hub);
    Exit;
  end;
  PciEnableDevice(Hub^.Pci, True);
  Hub^.RegistersSize := Bar.SizeInBytes;
  Hub^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  if Hub^.Registers = nil then
  begin
    FreeKernelMemory(Hub);
    Exit;
  end;
  if Hub^.Pci^.DeviceId = AmdMp2V11DeviceId then
  begin
    Hub^.Generation := Sfh11;
    ExecuteCpuid(1, 0, Cpu);
    Family := (Cpu.Eax shr 8) and $F;
    if Family = $F then
      Inc(Family, (Cpu.Eax shr 20) and $FF);
    Hub^.OtherWindow := Family >= $1A;
  end
  else
  begin
    { mp2_select_ops. }
    Hub^.ActiveControl := ReadRegister(Hub, AmdP2cMessage3);
    if (Hub^.ActiveControl and $F) = AmdV2Status then
      Hub^.Generation := Mp2V2
    else
      Hub^.Generation := Mp2V1;
  end;
  InitializeMutex(Hub^.Lock);
  InitializeEvent(Hub^.Wake, EventKindSynchronization, False);
  InitializeEvent(Hub^.Ended, EventKindNotification, False);
  Node^.DriverContext := Hub;
  if CreateSystemThread(@RunWorker, Hub, ThreadPriority, 'AmdSfh', False) = nil then
  begin
    UnmapDeviceMemory(Hub^.Registers, Hub^.RegistersSize);
    Node^.DriverContext := nil;
    FreeKernelMemory(Hub);
    Exit;
  end;
  Hub^.WorkerRunning := True;
  RegisterPowerHandler('amd-sfh', PowerStageDevices, @SuspendHub, @ResumeHub, Hub);
  if Hub^.Generation = Sfh11 then
  begin
    StartDiagnosticViews(Views, @RenderView, @WriteView, Hub);
    AddDiagnosticView(Views, 'hpd', True, True);
    { Made now; it reads "disabled" until a presence sensor is found. }
    Hub^.Views := CreateDiagnosticFile('amd_sfh', Views);
  end;
  Result := DeviceStartOk;
end;

function StopSfh(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Hub: PSfhHub;
begin
  Result := True;
  Hub := PSfhHub(Node^.DriverContext);
  if Hub = nil then
    Exit;
  UnregisterPowerHandlersWith(Hub);
  if Hub^.Views <> nil then
    RemoveDiagnosticFile(Hub^.Views);
  Hub^.Stopping := True;
  SignalEvent(Hub^.Wake);
  if Hub^.WorkerRunning and (WaitForEventWithOptions(Hub^.Ended, EndMilliseconds, False) <> WaitSignaled) then
    Say(Hub, 'the worker did not end');
  Hub^.WorkerRunning := False;
  AcquireMutex(Hub^.Lock);
  if Hub^.InitDone then
  begin
    { amd_mp2_pci_remove: the sensors stopped, then all. }
    StopEnabledSensors(Hub, False);
    StopAllSensors(Hub);
    ClearInterrupt(Hub);
  end;
  Hub^.InitDone := False;
  ReleaseMutex(Hub^.Lock);
end;

procedure RemoveSfh(Node: PDeviceNode);
var
  Hub: PSfhHub;
  Position: LongInt;
begin
  Hub := PSfhHub(Node^.DriverContext);
  if Hub = nil then
    Exit;
  for Position := 0 to Hub^.Count - 1 do
  begin
    if Hub^.Sensors[Position].Fn <> nil then
      FreeKernelMemory(Hub^.Sensors[Position].Fn);
    if Hub^.Sensors[Position].HasBuffer then
      FreeDmaBuffer(Hub^.Sensors[Position].Buffer);
  end;
  if Hub^.Memory <> nil then
    UnmapDeviceMemory(Hub^.Memory, Sfh11MemorySize);
  UnmapDeviceMemory(Hub^.Registers, Hub^.RegistersSize);
  Node^.DriverContext := nil;
  FreeKernelMemory(Hub);
end;

procedure RegisterAmdSfhDriver;
begin
  SfhMatches[0] := PciDeviceMatch(AmdVendorId, AmdMp2DeviceId, nil);
  SfhMatches[1] := PciDeviceMatch(AmdVendorId, AmdMp2V11DeviceId, nil);
  SfhMatches[2] := EndOfMatches;
  RegisterPciDriver(SfhDescription, 'pcie_mp2_amd', @SfhMatches[0], DeviceServiceIoSystem, @StartSfh);
  SfhDescription.StopDevice := @StopSfh;
  SfhDescription.RemoveDevice := @RemoveSfh;
end;

end.
