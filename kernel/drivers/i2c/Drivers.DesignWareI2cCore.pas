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
  The DesignWare I2C controller as a bus master, whatever bus it is on
  (Linux's i2c-designware-core, i2c_dw_probe_master and its runtime
  power): Drivers.DesignWareI2c (i2c-designware-platform, the ACPI
  controllers) and Drivers.IntelLpssI2c (intel-lpss-pci) register
  their controllers here (RegisterDesignWareController). A library of
  the programming interface, so each of the two is a module of its own
  as in Linux, where both depend on the core.

  Binding only maps the registers and registers the bus (Io.I2cBuses);
  nothing is written until a device on the bus asks for it (PrepareI2cBus
  from a driver's thread): then the controller is powered up (_PS0),
  checked (its component type), its FIFO depths read, and set up as a
  master with seven-bit addresses and repeated starts at the speed the
  device's I2cSerialBus asks for: the SCL counts from the firmware's
  SSCN, FMCN or FPCN method if it has one, else worked out from the
  controller's clock (Drivers.DesignWareI2cTiming). Its interrupt is
  connected if it has one (transfers wait on it; without it they poll:
  Drivers.DesignWareI2cTransfers). Registering a bus makes the nodes of
  the devices on it (Io.I2cBusNodes).

  Stopping (docs/architecture/stop-and-start.md; Linux's
  i2c_dw_remove): the devices on the bus stop first (they are below the
  controller's node), then the bus is unregistered (their nodes
  removed: Io.I2cBuses.UnregisterI2cBus), the controller disabled with
  its interrupts masked, its interrupt disconnected; the removal frees
  the record and unmaps the registers. The interrupt is connected as the
  controller's node (the first device's thread prepares the bus), so it
  is never counted as that device's.
}
unit Drivers.DesignWareI2cCore;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.PlatformDevices,
  Drivers.DesignWareI2cTransfers;

type
  { What a platform says about its controllers' clock and lines
    (nanoseconds; 0: the defaults). }
  TDesignWarePlatformTiming = record
    ClockKilohertz: LongWord;
    SdaHoldNanoseconds: LongWord;
    SdaFallNanoseconds: LongWord;
    SclFallNanoseconds: LongWord;
  end;

{ A controller whose registers are mapped at Registers (PhysicalStart),
  described by Device (its ACPI node: the bus devices' I2cSerialBus
  names it), registered as a bus; nil if there is no memory for it. }
function RegisterDesignWareController(Device: PPlatformDevice; Node: Pointer; Registers: PByte; PhysicalStart: QWord;
  constref Timing: TDesignWarePlatformTiming; PreparePlatform: TDesignWarePlatformPrepare;
  PlatformContext: Pointer): PDesignWareI2c;
{ Runtime power (Linux's i2c_dw_runtime_suspend and _resume): the
  controller disabled with its interrupts masked and cleared
  (i2c_dw_disable), and set up again as before (i2c_dw_init: its counts,
  SDA hold, control and FIFO thresholds) on resume. A controller not set
  up yet is left alone. The resume does the whole setup again if the
  controller does not answer as one (it lost power). Passive level, no
  transfer running (transfers hold its node: Io.I2cBuses). }
procedure SuspendDesignWareController(Controller: PDesignWareI2c);
function ResumeDesignWareController(Controller: PDesignWareI2c): Boolean;
{ A driver's stop: the bus unregistered (False: a device on it still
  has its driver), the controller disabled, its interrupt disconnected. }
function StopDesignWareController(Controller: PDesignWareI2c): Boolean;
{ After the stop: the record freed (the registers are the caller's). }
procedure FreeDesignWareController(Controller: PDesignWareI2c);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Interrupts,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Memory.DeviceMapping,
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.Arch.TrapFrame,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceWalk,
  Firmware.AcpiResourceList,
  Firmware.LegacyIrqOverrides,
  Io.AcpiNamespace,
  Io.InterruptRouting,
  Io.PlatformConnections,
  Io.I2cBuses,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.AcpiMatching,
  Io.AcpiPlatformDrivers,
  Io.AcpiDevicePower,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Drivers.DesignWareI2cRegisters,
  Drivers.DesignWareI2cTiming,
  Debug.Output;

const
  MinimumFifoDepth = 2;

type
  TTimingSource = (TimingComputed, TimingFromFirmware);
  THoldSource = (HoldFromController, HoldFromPlatform, HoldFromFirmware);

procedure HandleDwInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  TakeDwInterrupt(PDesignWareI2c(Context));
end;

procedure WakeTransfer(Context: Pointer);
begin
  SignalEvent(PDesignWareI2c(Context)^.Woken);
end;

{ The firmware's counts for Mode (a package of HCNT, LCNT, SDA hold). }
function FirmwareTiming(Controller: PDesignWareI2c; Mode: TI2cSpeedMode; var Timing: TDesignWareTiming): Boolean;
const
  MethodNames: array[TI2cSpeedMode] of PChar = ('SSCN', 'FMCN', 'FPCN');
var
  Value: TAmlValue;
  Elements: PAmlValue;
  Counts: array[0..2] of QWord;
  Count: Integer;
begin
  Result := False;
  if (Controller^.Device^.Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  if EvaluateChild(PAmlNode(Controller^.Device^.Node), MethodNames[Mode], Value) then
  begin
    if Value.Kind = AmlPackage then
    begin
      { Linux's i2c_dw_acpi_params takes a package of exactly three
        (HCNT, LCNT, SDA hold) and ignores any other: the ASUS
        VivoBook E210MA's FMCN has two. }
      Elements := Value.Package^.Elements;
      Count := 0;
      if Integer(Value.Package^.Count) = Length(Counts) then
        while (Count < Length(Counts)) and (Elements[Count].Kind = AmlInteger) do
        begin
          Counts[Count] := Elements[Count].Integer;
          Inc(Count);
        end;
      Result := TimingFromFirmwareValues(Counts, Count, Timing);
    end;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

{ How the controller's interrupt was described and programmed, into a
  begun message: " interrupt 6 (IRQ descriptor edge, active high;
  programmed edge, active high: GSI 6 vector 0x37 ...)". }
procedure WriteInterruptSetup(Controller: PDesignWareI2c; constref Programming: TInterruptProgramming;
  constref Line: TGlobalInterruptState; HaveLine: Boolean);
var
  Interrupt: TAcpiInterrupt;
begin
  Interrupt := Controller^.Device^.Resources.Interrupts[0];
  DebugWrite(', interrupt ');
  DebugWriteDecimal(Interrupt.Number);
  { Connected by another controller (Intel LPSS: the PCI function's MSI
    or line, its own line says which): no ACPI descriptor or GSI. }
  if Assigned(Controller^.Device^.InterruptConnect) then
  begin
    if HaveLine or Controller^.InterruptConnected then
      DebugWrite(' (connected by its bus)')
    else
      DebugWrite(' (by its bus: not connected)');
    Exit;
  end;
  if Interrupt.IsIsaIrq then
    DebugWrite(' (IRQ descriptor ')
  else
    DebugWrite(' (Interrupt descriptor ');
  if Interrupt.LevelTriggered then
    DebugWrite('level')
  else
    DebugWrite('edge');
  if Interrupt.ActiveLow then
    DebugWrite(', active low')
  else
    DebugWrite(', active high');
  if Interrupt.Shared then
    DebugWrite(', shared');
  if Programming.DescriptorOverridden then
    DebugWrite('; the MADT''s flags used instead');
  DebugWrite(';');
  if HaveLine then
    WriteGlobalInterruptState(Line)
  else
    DebugWrite(' not connected');
  DebugWrite(')');
end;

procedure ReportPrepared(Controller: PDesignWareI2c; Version: LongWord; Source: TTimingSource; SdaHold: LongWord;
  HoldSource: THoldSource);
var
  Programming: TInterruptProgramming;
  Line: TGlobalInterruptState;
  HaveLine: Boolean;
begin
  { The interrupt controller is read before the message is begun. }
  HaveLine := Controller^.InterruptConnected and not Assigned(Controller^.Device^.InterruptConnect) and
    PlatformInterruptProgramming(Controller^.Device, 0, Programming) and
    GetGlobalInterruptState(Programming.GlobalInterrupt, Line);
  if not Controller^.InterruptConnected then
    PlatformInterruptProgramming(Controller^.Device, 0, Programming);
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('DesignWare controller ');
  DebugWrite(@Controller^.Device^.Path[0]);
  DebugWrite(' at 0x');
  DebugWriteHex(Controller^.PhysicalStart, 1);
  DebugWrite(': version 0x');
  DebugWriteHex(Version, 8);
  DebugWrite(', clock ');
  DebugWriteDecimal(Controller^.ClockKilohertz div 1000);
  DebugWrite(' MHz, FIFOs ');
  DebugWriteDecimal(Controller^.TransmitDepth);
  DebugWrite('/');
  DebugWriteDecimal(Controller^.ReceiveDepth);
  DebugWrite(', ');
  DebugWrite(SpeedModeName(Controller^.Timing.Mode));
  DebugWrite(', HCNT ');
  DebugWriteDecimal(Controller^.Timing.HighCount);
  DebugWrite(' LCNT ');
  DebugWriteDecimal(Controller^.Timing.LowCount);
  if Source = TimingFromFirmware then
    DebugWrite(' (firmware)')
  else
    DebugWrite(' (computed)');
  DebugWrite(', SDA hold 0x');
  DebugWriteHex(SdaHold, 1);
  case HoldSource of
    HoldFromFirmware: DebugWrite(' (firmware)');
    HoldFromPlatform: DebugWrite(' (platform)');
  else
    DebugWrite(' (controller)');
  end;
  if Controller^.Device^.Resources.InterruptCount > 0 then
  begin
    WriteInterruptSetup(Controller, Programming, Line, HaveLine);
    if Controller^.InterruptConnected then
      DebugWriteLine('')
    else
      DebugWriteLine(': NOT connected (polled)');
  end
  else
    DebugWriteLine(', no interrupt (polled)');
  DebugEndMessage;
end;

procedure ReportFailure(Controller: PDesignWareI2c; Text: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite(@Controller^.Device^.Path[0]);
  DebugWrite(': FAILED: ');
  DebugWrite(Text);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 8);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReadFifoDepths(Controller: PDesignWareI2c);
var
  Parameters: LongWord;
begin
  Parameters := ReadDwRegister(Controller, DwComponentParameters);
  Controller^.TransmitDepth := ((Parameters shr 16) and $FF) + 1;
  Controller^.ReceiveDepth := ((Parameters shr 8) and $FF) + 1;
  if (Parameters = 0) or (Controller^.TransmitDepth < MinimumFifoDepth) then
    Controller^.TransmitDepth := MinimumFifoDepth;
  if (Parameters = 0) or (Controller^.ReceiveDepth < MinimumFifoDepth) then
    Controller^.ReceiveDepth := MinimumFifoDepth;
end;

{ The bus's prepare routine: the controller set up as a master at Speed. }
{ i2c_dw_init's part: disabled, the counts and SDA hold written, the
  controller a master with repeated starts, its FIFO thresholds set and
  its interrupts masked and cleared. False if it stays enabled. SdaHold
  is the value written (0: none). }
function ProgramDesignWare(Controller: PDesignWareI2c; out SdaHold: LongWord): Boolean;
var
  Control: LongWord;
begin
  SdaHold := 0;
  if not DisableDwController(Controller) then
    Exit(False);
  WriteDwRegister(Controller, DwSmbusInterruptMask, 0);
  if Controller^.Timing.Mode = I2cModeStandard then
  begin
    WriteDwRegister(Controller, DwStandardHighCount, Controller^.Timing.HighCount);
    WriteDwRegister(Controller, DwStandardLowCount, Controller^.Timing.LowCount);
    Control := DwControlSpeedStandard;
  end
  else
  begin
    WriteDwRegister(Controller, DwFastHighCount, Controller^.Timing.HighCount);
    WriteDwRegister(Controller, DwFastLowCount, Controller^.Timing.LowCount);
    Control := DwControlSpeedFast;
  end;
  if Controller^.ComponentVersion >= DwVersionWithSdaHold then
  begin
    SdaHold := SdaHoldRegister(ReadDwRegister(Controller, DwSdaHold), Controller^.Timing.SdaHold,
      Controller^.ClockKilohertz);
    WriteDwRegister(Controller, DwSdaHold, SdaHold);
  end;
  WriteDwRegister(Controller, DwControl, Control or DwControlMaster or DwControlRestartEnable or
    DwControlTargetDisable);
  WriteDwRegister(Controller, DwTransmitThreshold, Controller^.TransmitDepth div 2);
  WriteDwRegister(Controller, DwReceiveThreshold, 0);
  WriteDwRegister(Controller, DwInterruptMask, 0);
  ReadDwRegister(Controller, DwClearInterrupts);
  Result := True;
end;

function PrepareDesignWare(Bus: PI2cBus; Speed: LongWord): Boolean;
var
  Controller: PDesignWareI2c;
  Version: LongWord;
  Source: TTimingSource;
  HoldSource: THoldSource;
  SdaHold: LongWord;
  PreviousOwner: TLedgerOwner;
begin
  Result := False;
  Controller := PDesignWareI2c(Bus^.Context);
  PowerUpPlatformDevice(Controller^.Device);
  if Assigned(Controller^.PreparePlatform) and not Controller^.PreparePlatform(Controller) then
    Exit;
  if ReadDwRegister(Controller, DwComponentType) <> DwComponentTypeValue then
  begin
    ReportFailure(Controller, 'not a DesignWare controller (or powered off): component type',
      ReadDwRegister(Controller, DwComponentType));
    Exit;
  end;
  Version := ReadDwRegister(Controller, DwComponentVersion);
  Controller^.ComponentVersion := Version;
  ReadFifoDepths(Controller);
  ComputeTimingWithFalls(SpeedModeOf(Speed), Controller^.ClockKilohertz, Controller^.SdaFallNanoseconds,
    Controller^.SclFallNanoseconds, Controller^.Timing);
  Source := TimingComputed;
  if FirmwareTiming(Controller, Controller^.Timing.Mode, Controller^.Timing) then
    Source := TimingFromFirmware;
  HoldSource := HoldFromController;
  if Controller^.Timing.SdaHold <> 0 then
    HoldSource := HoldFromFirmware
  else if Controller^.SdaHoldNanoseconds <> 0 then
  begin
    Controller^.Timing.SdaHold := SdaHoldCounts(Controller^.ClockKilohertz, Controller^.SdaHoldNanoseconds);
    HoldSource := HoldFromPlatform;
  end;
  if not ProgramDesignWare(Controller, SdaHold) then
  begin
    ReportFailure(Controller, 'the controller stays enabled: status', ReadDwRegister(Controller, DwEnableStatus));
    Exit;
  end;
  { Once (a resume prepares the bus again), as the controller's node. }
  if (Controller^.Device^.Resources.InterruptCount > 0) and not Controller^.InterruptConnected then
  begin
    PreviousOwner := CurrentLedgerOwner;
    if Bus^.Node <> nil then
      PreviousOwner := EnterLedgerOwner(TLedgerOwner(PDeviceNode(Bus^.Node)^.Id));
    Controller^.InterruptConnected := ConnectPlatformInterrupt(Controller^.Device, 0, @HandleDwInterrupt,
      Controller);
    if Bus^.Node <> nil then
      LeaveLedgerOwner(PreviousOwner);
  end;
  Controller^.InterruptsWork := Controller^.InterruptConnected;
  Controller^.Bus.Statistics.InterruptDriven := Controller^.InterruptsWork;
  Controller^.BusHertz := Speed;
  ReportPrepared(Controller, Version, Source, SdaHold, HoldSource);
  Result := True;
end;

function RegisterDesignWareController(Device: PPlatformDevice; Node: Pointer; Registers: PByte; PhysicalStart: QWord;
  constref Timing: TDesignWarePlatformTiming; PreparePlatform: TDesignWarePlatformPrepare;
  PlatformContext: Pointer): PDesignWareI2c;
var
  Controller: PDesignWareI2c;
begin
  Result := nil;
  Controller := PDesignWareI2c(AllocateZeroedKernelMemory(SizeOf(TDesignWareI2c)));
  if Controller = nil then
    Exit;
  Controller^.Registers := Registers;
  Controller^.Device := Device;
  Controller^.PhysicalStart := PhysicalStart;
  Controller^.ClockKilohertz := Timing.ClockKilohertz;
  Controller^.SdaHoldNanoseconds := Timing.SdaHoldNanoseconds;
  Controller^.SdaFallNanoseconds := Timing.SdaFallNanoseconds;
  Controller^.SclFallNanoseconds := Timing.SclFallNanoseconds;
  Controller^.PreparePlatform := PreparePlatform;
  Controller^.PlatformContext := PlatformContext;
  InitializeEvent(Controller^.Woken, EventKindNotification, False);
  InitializeDeferredCall(Controller^.WakeCall, @WakeTransfer, Controller);
  Controller^.Bus.Name := 'designware-i2c';
  Controller^.Bus.Device := Device;
  Controller^.Bus.Node := Node;
  Controller^.Bus.PowerNode := Node;
  Controller^.Bus.Prepare := @PrepareDesignWare;
  Controller^.Bus.Transfer := @TransferOnDesignWare;
  Controller^.Bus.Context := Controller;
  RegisterI2cBus(@Controller^.Bus);
  Result := Controller;
end;

procedure SuspendDesignWareController(Controller: PDesignWareI2c);
begin
  AcquireMutex(Controller^.Bus.Turn);
  if Controller^.Bus.IsPrepared then
  begin
    DisableDwController(Controller);
    WriteDwRegister(Controller, DwInterruptMask, 0);
    ReadDwRegister(Controller, DwClearInterrupts);
  end;
  Controller^.RuntimeSuspended := True;
  ReleaseMutex(Controller^.Bus.Turn);
end;

function ResumeDesignWareController(Controller: PDesignWareI2c): Boolean;
var
  SdaHold: LongWord;
begin
  Result := True;
  AcquireMutex(Controller^.Bus.Turn);
  Controller^.RuntimeSuspended := False;
  if Controller^.Bus.IsPrepared then
  begin
    { Powered off meanwhile (its registers lost, or reading all ones):
      the whole setup again, as the first use did it. }
    if (ReadDwRegister(Controller, DwComponentType) <> DwComponentTypeValue) or
       not ProgramDesignWare(Controller, SdaHold) then
    begin
      Controller^.Bus.IsPrepared := PrepareDesignWare(@Controller^.Bus, Controller^.Bus.PreparedSpeed);
      if not Controller^.Bus.IsPrepared then
        ReportFailure(Controller, 'not set up again after its runtime suspend: component type',
          ReadDwRegister(Controller, DwComponentType));
      Result := Controller^.Bus.IsPrepared;
    end;
  end;
  ReleaseMutex(Controller^.Bus.Turn);
end;

function StopDesignWareController(Controller: PDesignWareI2c): Boolean;
begin
  Result := UnregisterI2cBus(@Controller^.Bus);
  if not Result then
    Exit;
  AcquireMutex(Controller^.Bus.Turn);
  WriteDwRegister(Controller, DwInterruptMask, 0);
  DisableDwController(Controller);
  ReadDwRegister(Controller, DwClearInterrupts);
  ReleaseMutex(Controller^.Bus.Turn);
  if Controller^.InterruptConnected then
    DisconnectPlatformInterrupt(Controller^.Device, 0, @HandleDwInterrupt, Controller);
  Controller^.InterruptConnected := False;
  Controller^.InterruptsWork := False;
  CancelDeferredCall(Controller^.WakeCall);
end;

procedure FreeDesignWareController(Controller: PDesignWareI2c);
begin
  FreeKernelMemory(Controller);
end;

end.
