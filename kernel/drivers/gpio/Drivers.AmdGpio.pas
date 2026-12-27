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
  The GPIO controller of AMD's fusion controller hub (ACPI AMDI0030, on
  every Ryzen laptop): the pins devices interrupt the processor through
  (a HID over I2C touchpad's attention line), all behind one shared
  level interrupt of the controller's own.

  Its registers (Drivers.AmdGpioPins) are described by its _CRS: one
  memory range, a register per pin (its length / 4 pins), and the
  controller's interrupt. Connecting a pin (Io.GpioControllers) sets its
  trigger, polarity and debounce as the device's GpioInt says, clears
  its status and lets it interrupt. The pins nobody connected are left
  as the firmware set them, but one that interrupts anyway is masked
  (and counted) rather than left to keep the shared line busy.

  The interrupt: the controller's status registers say which groups of
  four pins have their status set; each such pin's status is cleared
  (written back as read, the status bits clearing themselves), a level
  triggered one is masked until its driver has served the device
  (UnmaskGpioLine), the controller is told the interrupt ended and the
  connected pins' handlers run.

  Stopping (docs/architecture/stop-and-start.md): the devices whose
  lines come through it stop first (their interrupt links are in use
  while a line is connected); a line a device gives back is disabled
  and masked (DisconnectedPinValue) once no interrupt runs its handler.
  The stop takes the controller off the list (only with no line
  connected), disconnects its interrupt; the removal unmaps the
  registers and frees the record. Pins are left as they are, as Linux's
  pinctrl-amd leaves them on remove. Started again, it is probed as at
  boot.

  Behaviour follows Linux's pinctrl-amd (read for how the hardware
  behaves, not translated).
}
unit Drivers.AmdGpio;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of the controllers' ACPI nodes (Io.BuiltinDrivers), bound once
  the I/O system runs (Io.AcpiPlatformDrivers). }
procedure RegisterAmdGpioDriver;

implementation

uses
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.AcpiPlatformDrivers,
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Interrupts,
  Kernel.SpinLock,
  Kernel.Arch.Cpu,
  Kernel.Arch.TrapFrame,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Firmware.AcpiConnections,
  Firmware.LegacyIrqOverrides,
  Io.PlatformDevices,
  Io.InterruptRouting,
  Io.GpioControllers,
  Drivers.AmdGpioPins,
  Debug.Output;

const
  MaximumPins = 256;
  { How long a configuration change may take to settle (the enable bit
    reads back as 0 while a debounce change is applied). }
  SettleSpins = 100000;

type
  PAmdGpioPin = ^TAmdGpioPin;
  TAmdGpioPin = record
    Handler: TGpioInterruptHandler;
    Context: Pointer;
    Fired: QWord;
  end;

  PAmdGpio = ^TAmdGpio;
  TAmdGpio = record
    Controller: TGpioController;
    Registers: PByte;
    PinCount: LongWord;
    Lock: TSpinLock;
    InterruptConnected: Boolean;
    Pins: array[0..MaximumPins - 1] of TAmdGpioPin;
    { Pins that interrupted with nobody connected: masked. }
    StrayPins: LongWord;
    Interrupts: QWord;
    { The interrupt handler is running pins' handlers (outside the
      lock): a disconnect waits for it. }
    Calling: Int64;
    RegistersLength: QWord;
  end;

function ReadRegister(Gpio: PAmdGpio; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Gpio^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteRegister(Gpio: PAmdGpio; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Gpio^.Registers + Offset)^ := Value;
end;

function LockGpio(Gpio: PAmdGpio): Boolean;
begin
  Result := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Gpio^.Lock);
end;

procedure UnlockGpio(Gpio: PAmdGpio; WereEnabled: Boolean);
begin
  ReleaseSpinLockAtCurrentLevel(Gpio^.Lock);
  RestoreInterrupts(WereEnabled);
end;

{ --- The interrupt -------------------------------------------------------------- }

{ A pin with its status set: its status cleared, masked if it is a
  level one (its handler's thread unmasks it once the device let go) or
  nobody's; True if it has a handler to call. Lock held. }
function TakePendingPin(Gpio: PAmdGpio; Pin: LongWord): Boolean;
var
  Value: LongWord;
  Entry: PAmdGpioPin;
begin
  Result := False;
  Value := ReadRegister(Gpio, Pin * 4);
  if ((Value and AmdPinPending) = 0) or ((Value and AmdPinInterruptUnmasked) = 0) then
    Exit;
  Entry := @Gpio^.Pins[Pin];
  if Assigned(Entry^.Handler) then
  begin
    Inc(Entry^.Fired);
    if (Value and AmdPinLevelTriggered) <> 0 then
      Value := Value and not AmdPinInterruptUnmasked;
    Result := True;
  end
  else
  begin
    Value := Value and not AmdPinInterruptUnmasked;
    Inc(Gpio^.StrayPins);
  end;
  { The status bits are cleared by writing them back as 1. }
  WriteRegister(Gpio, Pin * 4, Value);
end;

procedure HandleGpioInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Gpio: PAmdGpio;
  Status: QWord;
  Group: LongWord;
  Pin: Integer;
  WereEnabled: Boolean;
  Ready: array[0..7] of LongWord;
  ReadyCount: LongWord;
  Index: LongWord;
begin
  Gpio := PAmdGpio(Context);
  ReadyCount := 0;
  WereEnabled := LockGpio(Gpio);
  Inc(Gpio^.Interrupts);
  Status := ReadRegister(Gpio, AmdGpioInterruptStatus0) or
    (QWord(ReadRegister(Gpio, AmdGpioInterruptStatus1)) shl 32);
  Status := Status and ((QWord(1) shl AmdGpioStatusGroups) - 1);
  for Group := 0 to AmdGpioStatusGroups - 1 do
    if (Status and (QWord(1) shl Group)) <> 0 then
      for Pin := Group * AmdGpioPinsPerStatusBit to Group * AmdGpioPinsPerStatusBit + AmdGpioPinsPerStatusBit - 1 do
        if (Pin < Gpio^.PinCount) and TakePendingPin(Gpio, Pin) and (ReadyCount <= High(Ready)) then
        begin
          Ready[ReadyCount] := Pin;
          Inc(ReadyCount);
        end;
  WriteRegister(Gpio, AmdGpioWakeInterruptMaster,
    ReadRegister(Gpio, AmdGpioWakeInterruptMaster) or AmdGpioEndOfInterrupt);
  if ReadyCount > 0 then
    AtomicIncrement(Gpio^.Calling);
  UnlockGpio(Gpio, WereEnabled);
  { Outside the lock: a handler may mask or unmask pins. }
  Index := 0;
  while Index < ReadyCount do
  begin
    Gpio^.Pins[Ready[Index]].Handler(Gpio^.Pins[Ready[Index]].Context);
    Inc(Index);
  end;
  if ReadyCount > 0 then
    AtomicDecrement(Gpio^.Calling);
end;

{ --- The controller's routines ------------------------------------------------------ }

function PolarityOf(constref Connection: TAcpiGpioConnection): LongWord;
begin
  case Connection.Polarity of
    GpioActiveLow: Result := AmdActiveLow;
    GpioActiveBoth: Result := AmdActiveBoth;
  else
    Result := AmdActiveHigh;
  end;
end;

procedure ReportPin(Gpio: PAmdGpio; Pin: LongWord; Before, After: LongWord; constref Connection: TAcpiGpioConnection);
begin
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite('pin ');
  DebugWriteDecimal(Pin);
  if Connection.LevelTriggered then
    DebugWrite(': level')
  else
    DebugWrite(': edge');
  case Connection.Polarity of
    GpioActiveLow: DebugWrite(', active low');
    GpioActiveBoth: DebugWrite(', both edges');
  else
    DebugWrite(', active high');
  end;
  DebugWrite(', debounce ');
  DebugWriteDecimal(DebounceMicroseconds(After));
  DebugWrite(' us, register 0x');
  DebugWriteHex(Before, 8);
  DebugWrite(' -> 0x');
  DebugWriteHex(After, 8);
  if Gpio^.InterruptConnected then
    DebugWriteLine('')
  else
    DebugWriteLine(' (the controller has no interrupt: the line is polled)');
  DebugEndMessage;
end;

function ConnectAmdPin(Controller: PGpioController; Pin: LongWord; constref Connection: TAcpiGpioConnection;
  Handler: TGpioInterruptHandler; Context: Pointer): Boolean;
var
  Gpio: PAmdGpio;
  Before: LongWord;
  Value: LongWord;
  Spins: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PAmdGpio(Controller^.Context);
  Result := False;
  if (Pin >= Gpio^.PinCount) or Assigned(Gpio^.Pins[Pin].Handler) then
    Exit;
  WereEnabled := LockGpio(Gpio);
  Before := ReadRegister(Gpio, Pin * 4);
  { Enabled but masked until the configuration has settled (the enable
    bit reads back once it has). }
  Value := ConnectedPinValue(Before, Connection.LevelTriggered, PolarityOf(Connection),
    LongWord(Connection.DebounceTimeout) * 10, False);
  WriteRegister(Gpio, Pin * 4, Value);
  Spins := 0;
  while ((ReadRegister(Gpio, Pin * 4) and AmdPinInterruptEnable) = 0) and (Spins < SettleSpins) do
    Inc(Spins);
  Gpio^.Pins[Pin].Handler := Handler;
  Gpio^.Pins[Pin].Context := Context;
  Value := ConnectedPinValue(Before, Connection.LevelTriggered, PolarityOf(Connection),
    LongWord(Connection.DebounceTimeout) * 10, Gpio^.InterruptConnected);
  WriteRegister(Gpio, Pin * 4, Value);
  UnlockGpio(Gpio, WereEnabled);
  ReportPin(Gpio, Pin, Before, ReadRegister(Gpio, Pin * 4), Connection);
  Result := True;
end;

procedure DisconnectAmdPin(Controller: PGpioController; Pin: LongWord);
var
  Gpio: PAmdGpio;
  WereEnabled: Boolean;
  Spins: LongWord;
begin
  Gpio := PAmdGpio(Controller^.Context);
  if Pin >= Gpio^.PinCount then
    Exit;
  WereEnabled := LockGpio(Gpio);
  WriteRegister(Gpio, Pin * 4, DisconnectedPinValue(ReadRegister(Gpio, Pin * 4)));
  Gpio^.Pins[Pin].Handler := nil;
  UnlockGpio(Gpio, WereEnabled);
  { A handler taken before the lock may still be running elsewhere. }
  Spins := 0;
  while (AtomicFetchAndAdd(Gpio^.Calling, 0) <> 0) and (Spins < SettleSpins) do
  begin
    CpuRelax;
    Inc(Spins);
  end;
  Gpio^.Pins[Pin].Context := nil;
end;

procedure SetAmdPinMasked(Controller: PGpioController; Pin: LongWord; Masked: Boolean);
var
  Gpio: PAmdGpio;
  Value: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PAmdGpio(Controller^.Context);
  if (Pin >= Gpio^.PinCount) or not Gpio^.InterruptConnected then
    Exit;
  WereEnabled := LockGpio(Gpio);
  { Not the status bits: writing them as read would clear them. }
  Value := ReadRegister(Gpio, Pin * 4) and not AmdPinPending;
  if Masked then
    Value := Value and not AmdPinInterruptUnmasked
  else
    Value := Value or AmdPinInterruptUnmasked;
  WriteRegister(Gpio, Pin * 4, Value);
  UnlockGpio(Gpio, WereEnabled);
end;

function ReadAmdPin(Controller: PGpioController; Pin: LongWord): Boolean;
var
  Gpio: PAmdGpio;
begin
  Gpio := PAmdGpio(Controller^.Context);
  if Pin >= Gpio^.PinCount then
    Exit(False);
  Result := (ReadRegister(Gpio, Pin * 4) and AmdPinLevel) <> 0;
end;

{ pinctrl-amd's amd_gpio_set_value. }
procedure WriteAmdPin(Controller: PGpioController; Pin: LongWord; High: Boolean);
var
  Gpio: PAmdGpio;
  Value: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PAmdGpio(Controller^.Context);
  if Pin >= Gpio^.PinCount then
    Exit;
  WereEnabled := LockGpio(Gpio);
  Value := ReadRegister(Gpio, Pin * 4) and not AmdPinPending;
  if High then
    Value := Value or AmdPinOutputValue
  else
    Value := Value and not AmdPinOutputValue;
  WriteRegister(Gpio, Pin * 4, Value);
  UnlockGpio(Gpio, WereEnabled);
end;

{ amd_gpio_direction_input and _output (the level set with the enable,
  in one write). }
function SetAmdPinDirection(Controller: PGpioController; Pin: LongWord; Output, High: Boolean): Boolean;
var
  Gpio: PAmdGpio;
  Value: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PAmdGpio(Controller^.Context);
  if Pin >= Gpio^.PinCount then
    Exit(False);
  WereEnabled := LockGpio(Gpio);
  Value := ReadRegister(Gpio, Pin * 4) and not AmdPinPending;
  if Output then
  begin
    Value := Value or AmdPinOutputEnable;
    if High then
      Value := Value or AmdPinOutputValue
    else
      Value := Value and not AmdPinOutputValue;
  end
  else
    Value := Value and not AmdPinOutputEnable;
  WriteRegister(Gpio, Pin * 4, Value);
  UnlockGpio(Gpio, WereEnabled);
  Result := True;
end;

{ --- Probing ---------------------------------------------------------------------- }

procedure ReportController(Device: PPlatformDevice; Gpio: PAmdGpio; Start: QWord);
var
  Programming: TInterruptProgramming;
  Line: TGlobalInterruptState;
  HaveLine: Boolean;
  Master: LongWord;
begin
  { Read before the message is begun. }
  HaveLine := Gpio^.InterruptConnected and PlatformInterruptProgramming(Device, 0, Programming) and
    GetGlobalInterruptState(Programming.GlobalInterrupt, Line);
  Master := ReadRegister(Gpio, AmdGpioWakeInterruptMaster);
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite('AMD GPIO controller ');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(' at 0x');
  DebugWriteHex(Start, 1);
  DebugWrite(': ');
  DebugWriteDecimal(Gpio^.PinCount);
  DebugWrite(' pins, interrupt ');
  if Device^.Resources.InterruptCount = 0 then
    DebugWriteLine('none (lines are polled)')
  else
  begin
    DebugWriteDecimal(PlatformInterruptNumber(Device, 0));
    if Gpio^.InterruptConnected then
      DebugWrite(' connected')
    else
      DebugWrite(' NOT connected (lines are polled)');
    DebugWrite(', master 0x');
    DebugWriteHex(Master, 8);
    if HaveLine then
    begin
      DebugWrite(';');
      WriteGlobalInterruptState(Line);
    end;
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

function ProbeAmdGpio(Device: PPlatformDevice): Boolean;
var
  Gpio: PAmdGpio;
  Start: QWord;
  Length: QWord;
begin
  Result := False;
  if not PlatformMemoryRange(Device, 0, Start, Length) or (Length < 4) then
    Exit;
  Gpio := PAmdGpio(AllocateZeroedKernelMemory(SizeOf(TAmdGpio)));
  if Gpio = nil then
    Exit;
  Gpio^.Registers := PByte(MapPlatformMemory(Device, 0, Length));
  Gpio^.RegistersLength := Length;
  if Gpio^.Registers = nil then
  begin
    FreeKernelMemory(Gpio);
    Exit;
  end;
  InitializeSpinLock(Gpio^.Lock);
  Gpio^.PinCount := LongWord(Length div 4);
  if Gpio^.PinCount > MaximumPins then
    Gpio^.PinCount := MaximumPins;
  { Below the status registers only. }
  if Gpio^.PinCount > AmdGpioStatusGroups * AmdGpioPinsPerStatusBit then
    Gpio^.PinCount := AmdGpioStatusGroups * AmdGpioPinsPerStatusBit;
  Gpio^.Controller.Name := 'amd-gpio';
  Gpio^.Controller.Device := Device;
  Gpio^.Controller.PinCount := Gpio^.PinCount;
  Gpio^.Controller.Connect := @ConnectAmdPin;
  Gpio^.Controller.Disconnect := @DisconnectAmdPin;
  Gpio^.Controller.SetMasked := @SetAmdPinMasked;
  Gpio^.Controller.ReadPin := @ReadAmdPin;
  Gpio^.Controller.WritePin := @WriteAmdPin;
  Gpio^.Controller.SetDirection := @SetAmdPinDirection;
  Gpio^.Controller.Context := Gpio;
  if Device^.Resources.InterruptCount > 0 then
    Gpio^.InterruptConnected := ConnectPlatformInterrupt(Device, 0, @HandleGpioInterrupt, Gpio);
  RegisterGpioController(@Gpio^.Controller);
  if Device^.DeviceNode <> nil then
    PDeviceNode(Device^.DeviceNode)^.DriverContext := Gpio;
  ReportController(Device, Gpio, Start);
  Result := True;
end;

{ --- Stopping ----------------------------------------------------------------- }

function GpioOfNode(Node: PDeviceNode): PAmdGpio;
begin
  Result := nil;
  if Node <> nil then
    Result := PAmdGpio(Node^.DriverContext);
end;

function RefuseAmdGpio(Device: PPlatformDevice): PChar;
var
  Gpio: PAmdGpio;
begin
  Result := nil;
  Gpio := GpioOfNode(PDeviceNode(Device^.DeviceNode));
  if Gpio <> nil then
    Result := GpioControllerStopRefusal(@Gpio^.Controller);
end;

function StopAmdGpio(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Gpio: PAmdGpio;
begin
  Gpio := GpioOfNode(Node);
  if Gpio = nil then
    Exit(True);
  { The consumers stopped first and gave their lines back. }
  if not UnregisterGpioController(@Gpio^.Controller) then
    Exit(False);
  if Gpio^.InterruptConnected then
    DisconnectPlatformInterrupt(Device, 0, @HandleGpioInterrupt, Gpio);
  Gpio^.InterruptConnected := False;
  Result := True;
end;

procedure RemoveAmdGpio(Device: PPlatformDevice; Node: PDeviceNode);
var
  Gpio: PAmdGpio;
begin
  Gpio := GpioOfNode(Node);
  if Gpio = nil then
    Exit;
  Node^.DriverContext := nil;
  if Gpio^.Registers <> nil then
    UnmapDeviceMemory(Gpio^.Registers, Gpio^.RegistersLength);
  FreeKernelMemory(Gpio);
end;

const
  AmdGpioIds: array[0..2] of PChar = ('AMDI0030', 'AMD0030', nil);
  AmdGpioDriver: TPlatformDriver = (Name: 'amd-gpio'; Ids: @AmdGpioIds[0]; Probe: @ProbeAmdGpio);

procedure RegisterAmdGpioDriver;
begin
  RegisterAcpiPlatformDriver(AmdGpioDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  { docs/architecture/stop-and-start.md }
  SetAcpiPlatformDriverStop(AmdGpioDriver, @StopAmdGpio, @RemoveAmdGpio, @RefuseAmdGpio, nil);
end;

end.
