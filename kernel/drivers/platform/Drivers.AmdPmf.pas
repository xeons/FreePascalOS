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
  AMD's Platform Management Framework (module amd-pmf, Linux's
  amd-pmf): the ACPI device AMDI0102 and its kin (AMDI0100 only with
  amd_pmf.force_load=1) on a Rembrandt, Phoenix (the Framework 16) or
  family 1Ah root complex. The SMU mailbox at the SMN's PMF base (core.c's
  probe), the APMF interface (Drivers.AmdPmfCore), then what the
  firmware offers:

  - the static slider: the platform profile (Power.PlatformProfiles,
    driven by the power profile) sets the power and skin temperature
    limits the firmware gives for the profile and the power source, and
    tells the EC of the slider's place (the OS power slider);
  - auto mode and CnQF: a loop every amd_pmf.metrics_table_loop_ms
    (1000) reads the SMU's metrics table and moves between the
    firmware's modes by the socket power, under the balanced profile;
    auto mode follows the firmware's AMT and CQL events (Notify);
  - the SBIOS heartbeats (V1 periodic, V2 at load, unload, suspend and
    resume).

  Views (/dev/amd_pmf): current_power_limits (debugfs, interface V1),
  cnqf_enable (sysfs, when CnQF is offered; write 0 or 1).

  Left out: Smart PC (spc.c, tee-if.c): it runs the firmware's policy
  in AMD's trusted application through the PSP's TEE, which is not
  here; a firmware that advertises it gets the static slider and auto
  mode or CnQF as Linux gives without the TEE. The util interface
  (/dev/amdpmf_interface) and the 1Ah M80h NPU metrics it serves.
}
unit Drivers.AmdPmf;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterAmdPmfDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Options,
  Kernel.Scheduler,
  Kernel.Threads,
  Memory.DeviceMapping,
  Memory.Layout,
  Memory.PhysicalPages,
  Processes.Thread,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.DeviceNodes,
  Io.Pci,
  Io.PlatformDevices,
  Io.AcpiNamespace,
  Io.AcpiPlatformDrivers,
  Io.AcpiDeviceNotify,
  Io.PowerManagement,
  Io.PowerSupplies,
  Io.PowerSupplyProperties,
  Io.ViewText,
  Io.DiagnosticFiles,
  Power.PlatformProfiles,
  Debug.Output,
  Drivers.AmdPmfTypes,
  Drivers.AmdPmfCore;

const
  SmnIndexRegister = $60;
  SmnDataRegister = $64;
  AmdVendorId = $1022;
  ThreadPriority = 8;
  EndMilliseconds = 5000;
  ViewCurrentPowerLimits = 0;
  ViewCnqfEnable = 1;

var
  Lock: TMutex;
  Pmf: TPmfDevice;
  Present: Boolean = False;
  Platform: PPlatformDevice = nil;
  Root: PPciDevice = nil;
  Registers: PByte = nil;
  MetricsPage: TPhysicalAddress = 0;
  Notified: Boolean = False;
  ProfileHandler: TPlatformProfileHandler;
  ProfileRegistered: Boolean = False;
  ListenerAdded: Boolean = False;
  Views: PDiagnosticFile = nil;
  { The worker: metrics, heartbeats, power source changes. }
  Wake: TEvent;
  Ended: TEvent;
  Stopping: Boolean = False;
  WorkerRunning: Boolean = False;
  SourceChanged: Boolean = False;
  MetricsDue: QWord = 0;
  HeartbeatDue: QWord = 0;
  HeartbeatRunning: Boolean = False;

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('amd-pmf');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ --- Access ------------------------------------------------------------------------- }

function AccessRead32(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Registers + Offset)^;
end;

procedure AccessWrite32(Context: Pointer; Offset, Value: LongWord);
begin
  PLongWord(Registers + Offset)^ := Value;
end;

procedure AccessSleep(Context: Pointer; Microseconds: LongWord);
begin
  SleepMilliseconds((Microseconds + 999) div 1000);
end;

function Evaluate(Name: PChar; Arguments: PAmlValue; Count: LongInt; Output: Pointer; Capacity: LongWord;
  out Length: LongWord; out IsBuffer: Boolean): Boolean;
var
  Method: PAmlNode;
  Value: TAmlValue;
begin
  Result := False;
  Length := 0;
  IsBuffer := False;
  LockAmlInterpreter;
  Method := FindChild(PAmlNode(Platform^.Node), SegmentOf(Name));
  if (Method <> nil) and EvaluateNode(Method, Arguments, Count, Value) then
  begin
    Result := True;
    if Value.Kind = AmlBuffer then
    begin
      IsBuffer := True;
      Length := ValueLength(Value);
      if Output <> nil then
        if Length < Capacity then
          CopyMemory(Output, ValueData(Value), Length)
        else
          CopyMemory(Output, ValueData(Value), Capacity);
    end;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

function AccessCallApmf(Context: Pointer; FunctionIndex: LongWord; Param: Pointer; ParamLength: LongWord;
  Output: Pointer; Capacity: LongWord; out Length: LongWord; out IsBuffer: Boolean): Boolean;
var
  Arguments: array[0..1] of TAmlValue;
begin
  Arguments[0] := MakeInteger(FunctionIndex);
  if Param <> nil then
    Arguments[1] := MakeBufferFrom(Param, ParamLength)
  else
    Arguments[1] := MakeInteger(0);
  Result := Evaluate('APMF', @Arguments[0], 2, Output, Capacity, Length, IsBuffer);
  ReleaseValue(Arguments[0]);
  ReleaseValue(Arguments[1]);
end;

function AccessCallApts(Context: Pointer; Index: LongWord; Output: Pointer; Capacity: LongWord;
  out Length: LongWord; out IsBuffer: Boolean): Boolean;
var
  Arguments: array[0..2] of TAmlValue;
  Position: LongInt;
begin
  Arguments[0] := MakeInteger(1);
  Arguments[1] := MakeInteger(Index);
  Arguments[2] := MakeInteger(0);
  Result := Evaluate('APTS', @Arguments[0], 3, Output, Capacity, Length, IsBuffer);
  for Position := 0 to 2 do
    ReleaseValue(Arguments[Position]);
end;

function AccessPowerSource(Context: Pointer): LongInt;
var
  Summary: TSystemPowerSummary;
begin
  GetSystemPowerSummary(Summary);
  if Summary.Supplied then
    Result := PowerSourceAc
  else
    Result := PowerSourceDc;
end;

function AccessAllocateMetrics(Context: Pointer; Size: LongWord): Boolean;
begin
  { The SMU writes the table by physical address (kzalloc and
    virt_to_phys in the reference): one page, below 4 GiB not needed. }
  Result := (Size > 0) and (Size <= 4096);
  if not Result then
    Exit;
  if MetricsPage = 0 then
    MetricsPage := AllocateZeroedPhysicalPage(PageUsageGeneral);
  Result := MetricsPage <> 0;
  if Result then
  begin
    Pmf.MetricsPhysical := MetricsPage;
    Pmf.MetricsTable := PhysicalToVirtual(MetricsPage);
  end;
end;

procedure AccessStartMetrics(Context: Pointer; FirstDelayMilliseconds: LongWord);
begin
  MetricsDue := UptimeMilliseconds + FirstDelayMilliseconds;
  SignalEvent(Wake);
end;

procedure AccessLog(Context: Pointer; Text: PChar);
begin
  Say(Text);
end;

{ --- The worker --------------------------------------------------------------------- }

procedure RunWorker(Context: Pointer);
var
  Now, Next: QWord;
  Timeout: QWord;
begin
  while not Stopping do
  begin
    Now := UptimeMilliseconds;
    AcquireMutex(Lock);
    if SourceChanged then
    begin
      SourceChanged := False;
      PmfPowerSourceChanged(Pmf);
    end;
    if (MetricsDue <> 0) and (Now >= MetricsDue) then
    begin
      SamplePmfMetrics(Pmf, Int64(Now));
      MetricsDue := Now + Pmf.MetricsLoopMilliseconds;
    end;
    if HeartbeatRunning and (Now >= HeartbeatDue) then
    begin
      { Rescheduled only while the firmware answers. }
      if SendPmfHeartbeat(Pmf) then
        HeartbeatDue := Now + QWord(Pmf.HeartbeatInterval) * 1000
      else
        HeartbeatRunning := False;
    end;
    ReleaseMutex(Lock);
    Next := 0;
    if MetricsDue <> 0 then
      Next := MetricsDue;
    if HeartbeatRunning and ((Next = 0) or (HeartbeatDue < Next)) then
      Next := HeartbeatDue;
    Now := UptimeMilliseconds;
    if Next = 0 then
      Timeout := InfiniteTimeout
    else if Next > Now then
      Timeout := Next - Now
    else
      Timeout := 1;
    WaitForEventWithOptions(Wake, Timeout, False);
  end;
  SignalEvent(Ended);
end;

{ --- Notifications, profiles, power --------------------------------------------------- }

procedure NoteSbios(Context: Pointer; Value: LongWord);
begin
  AcquireMutex(Lock);
  HandlePmfSbiosEvent(Pmf);
  ReleaseMutex(Lock);
end;

procedure NoteSupply(Supply: PPowerSupply);
begin
  SourceChanged := True;
  SignalEvent(Wake);
end;

function SetProfile(Context: Pointer; Profile: LongWord): LongInt;
begin
  AcquireMutex(Lock);
  Result := SetPmfProfile(Pmf, Profile);
  ReleaseMutex(Lock);
end;

procedure SuspendPmf(Context: Pointer);
begin
  AcquireMutex(Lock);
  if PmfFunctionSupported(Pmf, ApmfFunctionSbiosHeartbeatV2) then
    NotifyPmfHeartbeatV2(Pmf, HeartbeatOnSuspend);
  ReleaseMutex(Lock);
end;

procedure ResumePmf(Context: Pointer);
begin
  AcquireMutex(Lock);
  if Pmf.MetricsTable <> nil then
    SetPmfDramAddress(Pmf, False);
  if PmfFunctionSupported(Pmf, ApmfFunctionSbiosHeartbeatV2) then
    NotifyPmfHeartbeatV2(Pmf, HeartbeatOnResume);
  ReleaseMutex(Lock);
end;

{ --- Views -------------------------------------------------------------------------- }

procedure RenderView(Context: Pointer; Index: LongInt; var View: TViewText);
begin
  AcquireMutex(Lock);
  case Index of
    ViewCurrentPowerLimits: ViewPmfCurrentPowerLimits(Pmf, View);
    ViewCnqfEnable: ViewPmfCnqfEnable(Pmf, View);
  end;
  ReleaseMutex(Lock);
end;

function WriteView(Context: Pointer; Index: LongInt; Text: PChar; Count: LongWord): LongInt;
begin
  Result := PmfErrorInvalid;
  if Index <> ViewCnqfEnable then
    Exit;
  AcquireMutex(Lock);
  Result := WritePmfCnqfEnable(Pmf, Text, Count);
  ReleaseMutex(Lock);
end;

procedure MakeViews;
var
  List: TDiagnosticViews;
begin
  StartDiagnosticViews(List, @RenderView, @WriteView, nil);
  { The reference's order: debugfs's, then the device's attribute. }
  AddDiagnosticView(List, 'current_power_limits', Pmf.InterfaceVersion = PmfInterfaceV1, False);
  AddDiagnosticView(List, 'cnqf_enable', Pmf.CnqfSupported, Pmf.CnqfSupported);
  if (Pmf.InterfaceVersion = PmfInterfaceV1) or Pmf.CnqfSupported then
    Views := CreateDiagnosticFile('amd_pmf', List);
end;

{ --- Probe -------------------------------------------------------------------------- }

function ReadSmn(Address: LongWord): LongWord;
begin
  PciWrite32(Root, SmnIndexRegister, Address);
  Result := PciRead32(Root, SmnDataRegister);
end;

{ amd_pmf_init_smart_pc's steps before the TEE: the policy's memory,
  the buffer the SMU fills, a policy there. }
procedure CheckSmartPc;
var
  Start, Length, Size, Index: QWord;
  Policy: PByte;
  Valid: Boolean;
begin
  if not PlatformMemoryRange(Platform, 0, Start, Length) or (Start = 0) or (Length < 2) or
     (Length - 1 > PmfPolicyBufferMaximumSize) then
  begin
    Say('PMF Smart PC not advertised in BIOS!:-22');
    Exit;
  end;
  { end - start: the _CRS's length (resource_size would add a byte). }
  Size := Length - 1;
  if SetPmfDramAddress(Pmf, True) <> 0 then
    Exit;
  Policy := MapDeviceMemory(Start, Size);
  if Policy = nil then
    Exit;
  { amd_pmf_pb_valid: anything but 0xFF bytes. }
  Valid := False;
  Index := 0;
  while (Index < Size) and not Valid do
  begin
    Valid := Policy[Index] <> $FF;
    Inc(Index);
  end;
  if not Valid then
    Say('No Smart PC policy present')
  else
    Say('Smart PC policy present, but the AMD TEE it runs in is not here: the static slider and auto mode or CnQF only');
  UnmapDeviceMemory(Policy, Size);
end;

procedure SayStarted;
var
  Buffer: array[0..255] of Char;
  View: TViewText;
begin
  StartViewText(View, @Buffer[0], SizeOf(Buffer));
  AddViewText(View, 'registered PMF device successfully (root 0x');
  AddViewHex(View, Pmf.CpuId, 4);
  AddViewText(View, ', APMF V');
  AddViewDecimal(View, Pmf.InterfaceVersion);
  AddViewText(View, ', functions 0x');
  AddViewHex(View, Pmf.SupportedFunctions, 1);
  if ProfileRegistered then
    AddViewText(View, ', static slider');
  if PmfFunctionSupported(Pmf, ApmfFunctionAutoMode) then
    AddViewText(View, ', auto mode');
  if Pmf.CnqfSupported then
    AddViewText(View, ', CnQF');
  AddViewText(View, ')');
  Say(View.Buffer);
end;

function ProbePmf(Device: PPlatformDevice): Boolean;
var
  Access: TPmfAccess;
  Low, High: LongWord;
  Base, Option: QWord;
begin
  Result := False;
  if Present or (Device^.Node = nil) then
    Exit;
  if PlatformDeviceHasId(Device, 'AMDI0100') and not KernelOptionIsSet('amd_pmf.force_load') then
    Exit;
  Root := FindPciFunction(0, 0, 0, 0);
  if (Root = nil) or (Root^.VendorId <> AmdVendorId) then
    Exit;
  FillMemory(@Access, SizeOf(Access), 0);
  Access.Read32 := @AccessRead32;
  Access.Write32 := @AccessWrite32;
  Access.SleepMicroseconds := @AccessSleep;
  Access.CallApmf := @AccessCallApmf;
  Access.CallApts := @AccessCallApts;
  Access.PowerSource := @AccessPowerSource;
  Access.AllocateMetrics := @AccessAllocateMetrics;
  Access.StartMetrics := @AccessStartMetrics;
  Access.Log := @AccessLog;
  InitializePmfDevice(Pmf, Access);
  if not SelectPmfMailbox(Pmf, Root^.DeviceId) then
    Exit;
  if GetKernelOptionNumber('amd_pmf.metrics_table_loop_ms', Option) and (Option > 0) then
    Pmf.MetricsLoopMilliseconds := LongWord(Option);
  Low := ReadSmn(PmfBaseAddressLow) and PmfBaseAddressHighMask;
  High := ReadSmn(PmfBaseAddressHigh) and PmfBaseAddressLowMask;
  Base := (QWord(High) shl 32) or Low;
  Registers := MapDeviceMemory(Base + PmfBaseAddressOffset, PmfMappingSize);
  if Registers = nil then
    Exit;
  Platform := Device;
  InitializeMutex(Lock);
  InitializeEvent(Wake, EventKindSynchronization, False);
  InitializeEvent(Ended, EventKindNotification, False);
  Stopping := False;
  AcquireMutex(Lock);
  if PmfSupportsAccumulatorMetrics(Pmf) and (GetPmfTableDramAddress(Pmf) <> 0) then
  begin
    ReleaseMutex(Lock);
    UnmapDeviceMemory(Registers, PmfMappingSize);
    Registers := nil;
    Exit;
  end;
  { Its failure leaves the functions unknown, as in the reference. }
  PmfAcpiInitialize(Pmf);
  if (Pmf.HeartbeatInterval <> 0) and (Pmf.InterfaceVersion = PmfInterfaceV1) then
  begin
    HeartbeatRunning := True;
    HeartbeatDue := 0;
  end;
  ReleaseMutex(Lock);
  if CreateSystemThread(@RunWorker, nil, ThreadPriority, 'AmdPmf', False) = nil then
  begin
    UnmapDeviceMemory(Registers, PmfMappingSize);
    Registers := nil;
    Exit;
  end;
  WorkerRunning := True;
  AcquireMutex(Lock);
  if PmfOffersStaticSlider(Pmf) then
    InitializePmfSps(Pmf);
  CheckSmartPc;
  if not Pmf.SmartPcEnabled then
    InitializePmfModes(Pmf);
  ReleaseMutex(Lock);
  if PmfOffersStaticSlider(Pmf) then
  begin
    ProfileHandler.Name := 'amd-pmf';
    ProfileHandler.Choices := [PlatformProfileLowPower, PlatformProfileBalanced, PlatformProfilePerformance,
      PlatformProfileQuiet, PlatformProfileBalancedPerformance];
    ProfileHandler.SetProfile := @SetProfile;
    ProfileHandler.Context := nil;
    ProfileRegistered := RegisterPlatformProfileHandler(@ProfileHandler);
    if not ProfileRegistered then
      Say('Failed to register SPS support, this is most likely an SBIOS bug');
    AddPowerSupplyListener(@NoteSupply);
    ListenerAdded := True;
  end;
  if PmfNeedsSbiosEvents(Pmf) then
  begin
    Notified := InstallAcpiDeviceNotify(Platform^.Node, @NoteSbios, nil);
    if not Notified then
      Say('failed to install notify handler');
    { Once by hand: notifies that came before. }
    NoteSbios(nil, 0);
  end;
  AcquireMutex(Lock);
  if PmfFunctionSupported(Pmf, ApmfFunctionSbiosHeartbeatV2) then
    NotifyPmfHeartbeatV2(Pmf, HeartbeatOnLoad);
  ReleaseMutex(Lock);
  MakeViews;
  RegisterPowerHandler('amd-pmf', PowerStageDevices, @SuspendPmf, @ResumePmf, @Pmf);
  Present := True;
  SignalEvent(Wake);
  SayStarted;
  Result := True;
end;

function StopPmf(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
  if not Present or (Device <> Platform) then
    Exit;
  if ListenerAdded then
    RemovePowerSupplyListener(@NoteSupply);
  ListenerAdded := False;
  if ProfileRegistered then
    UnregisterPlatformProfileHandler(@ProfileHandler);
  ProfileRegistered := False;
  if Notified then
    RemoveAcpiDeviceNotify(Platform^.Node);
  Notified := False;
  UnregisterPowerHandlersWith(@Pmf);
  if Views <> nil then
    RemoveDiagnosticFile(Views);
  Stopping := True;
  SignalEvent(Wake);
  if WorkerRunning and (WaitForEventWithOptions(Ended, EndMilliseconds, False) <> WaitSignaled) then
    Say('the worker did not end');
  WorkerRunning := False;
  AcquireMutex(Lock);
  if PmfFunctionSupported(Pmf, ApmfFunctionSbiosHeartbeatV2) then
    NotifyPmfHeartbeatV2(Pmf, HeartbeatOnUnload);
  ReleaseMutex(Lock);
  MetricsDue := 0;
  HeartbeatRunning := False;
  UnmapDeviceMemory(Registers, PmfMappingSize);
  Registers := nil;
  { The SMU may still write the table: the page is kept. }
  Present := False;
end;

const
  PmfIds: array[0..8] of PChar = ('AMDI0100', 'AMDI0102', 'AMDI0103', 'AMDI0105', 'AMDI0107', 'AMDI0108',
    'AMDI0109', 'AMDI0112', nil);
  PmfDriver: TPlatformDriver = (Name: 'amd-pmf'; Ids: @PmfIds[0]; Probe: @ProbePmf);

procedure RegisterAmdPmfDriver;
begin
  PrepareAcpiDeviceNotify;
  RegisterAcpiPlatformDriver(PmfDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(PmfDriver, @StopPmf, nil, nil, nil);
end;

end.
