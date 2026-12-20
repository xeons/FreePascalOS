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
  Synopsys DesignWare I2C controllers as AMD's fusion controller hub has
  them (ACPI AMDI0010, AMD0010: the buses a Ryzen laptop's touchpad and
  touch screen sit on), as bus masters.

  Binding only maps the registers and registers the bus (Io.I2cBuses);
  nothing is written until a device on the bus asks for it (PrepareI2cBus
  from a driver's thread): then the controller is powered up (_PS0),
  checked (its component type), its FIFO depths read, and set up as a
  master with seven-bit addresses and repeated starts at the speed the
  device's I2cSerialBus asks for: the SCL counts from the firmware's
  SSCN, FMCN or FPCN method if it has one, else worked out from the
  controller's clock (Drivers.DesignWareI2cTiming): 150 MHz on AMDI0010
  (Zen 2 onwards, Phoenix included), 133 MHz on the older AMD0010, the
  clocks Linux's ACPI platform data gives them. Its interrupt is
  connected if it has one (transfers wait on it; without it they poll:
  Drivers.DesignWareI2cTransfers).

  AMDI0019 (the buses some Cezanne and Mendocino designs share with the
  platform security processor, which arbitrates through a mailbox) is
  not taken: that arbitration is not done here. Phoenix's touchpad bus
  is an AMDI0010.
}
unit Drivers.DesignWareI2c;

{$mode objfpc}
{$pointermath on}

interface

{ Binds every controller (registers its bus); returns how many. }
function InitializeDesignWareI2cControllers: Integer;

implementation

uses
  Runtime.Memory,
  Kernel.Interrupts,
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
  Io.PlatformDevices,
  Io.PlatformConnections,
  Io.I2cBuses,
  Drivers.DesignWareI2cRegisters,
  Drivers.DesignWareI2cTiming,
  Drivers.DesignWareI2cTransfers,
  Debug.Output;

const
  NewerAmdClock = 150000;
  OlderAmdClock = 133000;
  MinimumFifoDepth = 2;

type
  TTimingSource = (TimingComputed, TimingFromFirmware);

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
begin
  Result := False;
  if (Controller^.Device^.Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  if EvaluateChild(PAmlNode(Controller^.Device^.Node), MethodNames[Mode], Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package^.Count >= 2) then
    begin
      Elements := Value.Package^.Elements;
      if (Elements[0].Kind = AmlInteger) and (Elements[1].Kind = AmlInteger) and (Elements[0].Integer > 0) and
         (Elements[1].Integer > 0) and (Elements[0].Integer <= $FFFF) and (Elements[1].Integer <= $FFFF) then
      begin
        Timing.HighCount := Word(Elements[0].Integer);
        Timing.LowCount := Word(Elements[1].Integer);
        if (Value.Package^.Count >= 3) and (Elements[2].Kind = AmlInteger) and (Elements[2].Integer <= $FFFF) then
          Timing.SdaHold := Word(Elements[2].Integer);
        Result := True;
      end;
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

procedure ReportPrepared(Controller: PDesignWareI2c; Version: LongWord; Source: TTimingSource; SdaHold: LongWord);
var
  Programming: TInterruptProgramming;
  Line: TGlobalInterruptState;
  HaveLine: Boolean;
begin
  { The interrupt controller is read before the message is begun. }
  HaveLine := Controller^.InterruptConnected and PlatformInterruptProgramming(Controller^.Device, 0, Programming) and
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
function PrepareDesignWare(Bus: PI2cBus; Speed: LongWord): Boolean;
var
  Controller: PDesignWareI2c;
  Version: LongWord;
  Source: TTimingSource;
  Control: LongWord;
  SdaHold: LongWord;
begin
  Result := False;
  Controller := PDesignWareI2c(Bus^.Context);
  PowerUpPlatformDevice(Controller^.Device);
  if ReadDwRegister(Controller, DwComponentType) <> DwComponentTypeValue then
  begin
    ReportFailure(Controller, 'not a DesignWare controller (or powered off): component type',
      ReadDwRegister(Controller, DwComponentType));
    Exit;
  end;
  Version := ReadDwRegister(Controller, DwComponentVersion);
  ReadFifoDepths(Controller);
  ComputeTiming(SpeedModeOf(Speed), Controller^.ClockKilohertz, 0, Controller^.Timing);
  Source := TimingComputed;
  if FirmwareTiming(Controller, Controller^.Timing.Mode, Controller^.Timing) then
    Source := TimingFromFirmware;
  if not DisableDwController(Controller) then
  begin
    ReportFailure(Controller, 'the controller stays enabled: status', ReadDwRegister(Controller, DwEnableStatus));
    Exit;
  end;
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
  SdaHold := 0;
  if Version >= DwVersionWithSdaHold then
  begin
    SdaHold := ReadDwRegister(Controller, DwSdaHold);
    if Controller^.Timing.SdaHold <> 0 then
      SdaHold := (SdaHold and $FFFF0000) or Controller^.Timing.SdaHold
    else if (SdaHold and $FFFF) = 0 then
      SdaHold := SdaHold or DefaultSdaHold(Controller^.ClockKilohertz);
    WriteDwRegister(Controller, DwSdaHold, SdaHold);
  end;
  WriteDwRegister(Controller, DwControl, Control or DwControlMaster or DwControlRestartEnable or
    DwControlTargetDisable);
  WriteDwRegister(Controller, DwTransmitThreshold, Controller^.TransmitDepth div 2);
  WriteDwRegister(Controller, DwReceiveThreshold, 0);
  WriteDwRegister(Controller, DwInterruptMask, 0);
  ReadDwRegister(Controller, DwClearInterrupts);
  if Controller^.Device^.Resources.InterruptCount > 0 then
    Controller^.InterruptConnected := ConnectPlatformInterrupt(Controller^.Device, 0, @HandleDwInterrupt,
      Controller);
  Controller^.InterruptsWork := Controller^.InterruptConnected;
  Controller^.Bus.Statistics.InterruptDriven := Controller^.InterruptsWork;
  Controller^.BusHertz := Speed;
  ReportPrepared(Controller, Version, Source, SdaHold);
  Result := True;
end;

function ClockOf(Device: PPlatformDevice): LongWord;
begin
  if PlatformDeviceHasId(Device, 'AMD0010') and not PlatformDeviceHasId(Device, 'AMDI0010') then
    Result := OlderAmdClock
  else
    Result := NewerAmdClock;
end;

function ProbeDesignWare(Device: PPlatformDevice): Boolean;
var
  Controller: PDesignWareI2c;
  Start: QWord;
  Length: QWord;
begin
  Result := False;
  if not PlatformMemoryRange(Device, 0, Start, Length) or (Length < $100) then
    Exit;
  Controller := PDesignWareI2c(AllocateZeroedKernelMemory(SizeOf(TDesignWareI2c)));
  if Controller = nil then
    Exit;
  Controller^.Registers := PByte(MapPlatformMemory(Device, 0, Length));
  if Controller^.Registers = nil then
  begin
    FreeKernelMemory(Controller);
    Exit;
  end;
  Controller^.Device := Device;
  Controller^.PhysicalStart := Start;
  Controller^.ClockKilohertz := ClockOf(Device);
  InitializeEvent(Controller^.Woken, EventKindNotification, False);
  InitializeDeferredCall(Controller^.WakeCall, @WakeTransfer, Controller);
  Controller^.Bus.Name := 'designware-i2c';
  Controller^.Bus.Device := Device;
  Controller^.Bus.Prepare := @PrepareDesignWare;
  Controller^.Bus.Transfer := @TransferOnDesignWare;
  Controller^.Bus.Context := Controller;
  RegisterI2cBus(@Controller^.Bus);
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('DesignWare controller ');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(' (');
  DebugWrite(@Device^.HardwareId[0]);
  DebugWrite(') at 0x');
  DebugWriteHex(Start, 1);
  DebugWriteLine(': registered, set up when a device on it is used');
  DebugEndMessage;
  Result := True;
end;

const
  DesignWareIds: array[0..2] of PChar = ('AMDI0010', 'AMD0010', nil);
  DesignWareDriver: TPlatformDriver = (Name: 'designware-i2c'; Ids: @DesignWareIds[0]; Probe: @ProbeDesignWare);

function InitializeDesignWareI2cControllers: Integer;
var
  Index: Integer;
begin
  Result := BindPlatformDriver(DesignWareDriver);
  Index := FindPlatformDevice('AMDI0019', 0);
  if Index >= 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('i2c');
    DebugWrite(@PlatformDeviceAt(Index)^.Path[0]);
    DebugWriteLine(': AMDI0019 (shared with the security processor) not taken: no arbitration');
    DebugEndMessage;
  end;
end;

end.
