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
  HID over I2C devices (ACPI PNP0C50): laptop touchpads (the Framework
  Laptop 16's PixArt one, 093A:0274), touch screens, some keyboards.

  Each device the namespace describes with an I2cSerialBus gets a thread
  of its own (the bring-up waits a lot, and the interpreter wants a
  large stack), which:

    1. finds its bus (Io.I2cBuses) and has it set up for the device's
       speed; powers the device up (_PS0);
    2. asks _DSM (Firmware.AcpiDeviceFunctions) where the HID descriptor
       is, and reads it;
    3. connects its attention line: the GpioInt (Io.GpioControllers) or
       an edge interrupt of the interrupt controller's; without either
       the device is read every 10 ms;
    4. powers it on, resets it (the reset ends with an input of length
       0, waited for up to a second) and powers it on again;
    5. reads and parses its report descriptor: a precision touchpad
       (Drivers.HidDigitizer) is switched to multi-touch reports (Input
       Mode 3, surface and button reporting on) and its frames go to
       Drivers.Touchpad; a mouse goes to the pointer driver
       Drivers.UsbPointer (it is HID, whatever the transport);
    6. then reads an input whenever the line says there is one (a level
       line: until the device lets it go, then it is unmasked again),
       and checks the line every few milliseconds as well, so an
       interrupt that never comes only slows it down; a polled device
       is read every 10 ms until it has nothing more (a report the same
       as the one before also ends the period's reads).

  Around a suspend (to RAM or to idle) the device sleeps: its power
  handler asks the thread, which sets it to sleep (SET_POWER, a sensor
  off) and stops reading; resuming, the thread sets the bus up again,
  powers the device on and gives a touchpad its mode again. A thread
  that does not answer within a second is not waited for.

  How the thread keeps up (polls and reports a second, the longest gap
  between its turns, the slowest read) is logged every ten seconds
  while the device sends reports (Drivers.I2cHidStatistics).

  Everything is logged under [i2c-hid] and [touchpad]: the only feedback
  from a real laptop is its boot log.
}
unit Drivers.I2cHid;

{$mode objfpc}
{$pointermath on}

interface

{ Binds every PNP0C50 device and starts its thread; returns how many. }
function InitializeI2cHidDevices: Integer;

implementation

uses
  Runtime.Memory,
  Kernel.Events,
  Kernel.Threads,
  Kernel.DeferredCalls,
  Kernel.Scheduler,
  Kernel.Arch.TrapFrame,
  Processes.Thread,
  Memory.KernelHeap,
  Firmware.AmlNamespace,
  Firmware.AcpiConnections,
  Firmware.AcpiDeviceFunctions,
  Firmware.AcpiProperties,
  Io.AcpiNamespace,
  Io.PlatformDevices,
  Io.PlatformConnections,
  Io.I2cBuses,
  Io.GpioControllers,
  Drivers.I2cHidProtocol,
  Drivers.I2cHidDevice,
  Drivers.I2cHidSetup,
  Drivers.I2cHidStatistics,
  Kernel.Clock,
  Io.PowerManagement,
  Debug.Output;

const
  ThreadStackSize = 256 * 1024;
  ThreadPriority = 16;
  PollMilliseconds = 10;
  { Checking a GPIO line between interrupts. }
  LineCheckMilliseconds = 8;
  MaximumReadsPerAttention = 16;
  MaximumLoggedFailures = 5;

procedure Say(Hid: PI2cHidDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(@Hid^.Device^.Path[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayResult(Hid: PI2cHidDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(@Hid^.Device^.Path[0]);
  DebugWrite(': FAILED: ');
  DebugWrite(Text);
  DebugWrite(' (');
  DebugWrite(I2cResultText(Hid^.LastResult));
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ --- Suspend --------------------------------------------------------------------------- }

const
  PowerAnswerMilliseconds = 1000;

procedure SuspendHidDevice(Context: Pointer);
var
  Hid: PI2cHidDevice;
begin
  Hid := PI2cHidDevice(Context);
  ResetEvent(Hid^.PowerDone);
  { Left signaled if the thread missed the last suspend. }
  ResetEvent(Hid^.Woken);
  Hid^.Sleeping := True;
  SignalEvent(Hid^.Attended);
  if WaitForEventWithOptions(Hid^.PowerDone, PowerAnswerMilliseconds, False) <> WaitSignaled then
    Say(Hid, 'its thread did not put it to sleep within a second; going on');
end;

procedure ResumeHidDevice(Context: Pointer);
var
  Hid: PI2cHidDevice;
begin
  Hid := PI2cHidDevice(Context);
  if not Hid^.Sleeping then
    Exit;
  Hid^.Sleeping := False;
  SignalEvent(Hid^.Woken);
  if WaitForEventWithOptions(Hid^.PowerDone, PowerAnswerMilliseconds, False) <> WaitSignaled then
    Say(Hid, 'its thread did not wake it within a second; going on');
end;

{ --- The device's thread ------------------------------------------------------------ }

{ Whether the input just read is the one read before it in this turn
  (a device that does not say it has nothing would be read again and
  again). }
function SameAsPrevious(Hid: PI2cHidDevice; Previous: PByte; PreviousLength: LongWord): Boolean;
begin
  Result := (PreviousLength = Hid^.InputLength) and (PreviousLength > 0) and
    MemoryIsEqual(Previous, @Hid^.Input[0], PreviousLength);
end;

{ Reads what the device has: while its line is asserted, or (polled)
  while it answers with reports, so a queue of reports in the device is
  emptied each period instead of growing (the pointer would fall ever
  further behind the finger); at most MaximumReadsPerAttention. }
procedure ServeInputs(Hid: PI2cHidDevice; var Consumers: THidConsumers; var Failures: LongWord;
  var Statistics: TI2cHidStatistics);
var
  Reads: Integer;
  Started: QWord;
  Read: Boolean;
  Previous: array[0..MaximumInputLength - 1] of Byte;
  PreviousLength: LongWord;
begin
  Reads := 0;
  PreviousLength := 0;
  NoteI2cHidTurn(Statistics, @Hid^.Device^.Path[0]);
  while (Reads < MaximumReadsPerAttention) and HidAttentionAsserted(Hid) do
  begin
    Inc(Reads);
    Started := ClockNanoseconds;
    Read := ReadHidInput(Hid);
    if not Read then
    begin
      NoteI2cHidRead(Statistics, @Hid^.Device^.Path[0], ClockNanoseconds - Started, False, True);
      Inc(Failures);
      if Failures <= MaximumLoggedFailures then
        SayResult(Hid, 'reading an input');
      Break;
    end;
    if (Hid^.Attention <> AttentionGpio) and SameAsPrevious(Hid, @Previous[0], PreviousLength) then
    begin
      NoteI2cHidRead(Statistics, @Hid^.Device^.Path[0], ClockNanoseconds - Started, False, False);
      Break;
    end;
    if not DispatchHidInput(Hid, Consumers) then
    begin
      NoteI2cHidRead(Statistics, @Hid^.Device^.Path[0], ClockNanoseconds - Started, False, False);
      Break;
    end;
    NoteI2cHidRead(Statistics, @Hid^.Device^.Path[0], ClockNanoseconds - Started, True, False);
    PreviousLength := Hid^.InputLength;
    CopyMemory(@Previous[0], @Hid^.Input[0], PreviousLength);
  end;
  RearmHidAttention(Hid);
  EndI2cHidTurn(Statistics, @Hid^.Device^.Path[0], Reads, Hid^.Bus, Hid^.AttentionCount);
end;

{ Asked to sleep: the device sleeps, the handler hears it, and the
  thread waits for the resume before it wakes the device. }
procedure SleepThroughSuspend(Hid: PI2cHidDevice; var Consumers: THidConsumers);
begin
  PutHidDeviceToSleep(Hid, Consumers);
  SignalEvent(Hid^.PowerDone);
  WaitForEvent(Hid^.Woken);
  WakeHidDevice(Hid, Consumers);
  SignalEvent(Hid^.PowerDone);
end;

procedure RunI2cHidDevice(Context: Pointer);
var
  Hid: PI2cHidDevice;
  Consumers: THidConsumers;
  Failures: LongWord;
  Wait: QWord;
  Statistics: TI2cHidStatistics;
begin
  Hid := PI2cHidDevice(Context);
  FillMemory(@Consumers, SizeOf(Consumers), 0);
  if not BringUpHidDevice(Hid, Consumers) then
    Exit;
  Failures := 0;
  ResetI2cHidStatistics(Statistics);
  RegisterPowerHandler(@Hid^.Device^.Path[0], PowerStageDevices, @SuspendHidDevice, @ResumeHidDevice, Hid);
  repeat
    if Hid^.Attention = AttentionPolled then
      Wait := PollMilliseconds
    else
      Wait := LineCheckMilliseconds;
    WaitForEventWithOptions(Hid^.Attended, Wait, False);
    ResetEvent(Hid^.Attended);
    if Hid^.Sleeping then
      SleepThroughSuspend(Hid, Consumers)
    else
      ServeInputs(Hid, Consumers, Failures, Statistics);
  until False;
end;

{ --- Binding --------------------------------------------------------------------- }

function SerialBusOf(Device: PPlatformDevice): PAcpiSerialBusConnection;
var
  Index: Integer;
begin
  for Index := 0 to Device^.Resources.SerialBusCount - 1 do
    if Device^.Resources.SerialBuses[Index].BusType = SerialBusI2c then
      Exit(@Device^.Resources.SerialBuses[Index]);
  Result := nil;
end;

procedure ReportFound(Hid: PI2cHidDevice; Connection: PAcpiSerialBusConnection);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(@Hid^.Device^.Path[0]);
  DebugWrite(' (');
  DebugWrite(@Hid^.Device^.HardwareId[0]);
  DebugWrite('): on ');
  DebugWrite(@Connection^.Source[0]);
  DebugWrite(' at address 0x');
  DebugWriteHex(Connection^.Address, 2);
  DebugWrite(', ');
  DebugWriteDecimal(Connection^.Speed);
  DebugWrite(' Hz');
  if Connection^.TenBitAddressing then
    DebugWrite(' (ten-bit address: not supported)');
  DebugWriteLine('');
  DebugEndMessage;
end;

function ProbeI2cHid(Device: PPlatformDevice): Boolean;
var
  Hid: PI2cHidDevice;
  Connection: PAcpiSerialBusConnection;
begin
  Result := False;
  Connection := SerialBusOf(Device);
  if Connection = nil then
    Exit;
  Hid := PI2cHidDevice(AllocateZeroedKernelMemory(SizeOf(TI2cHidDevice)));
  if Hid = nil then
    Exit;
  Hid^.Device := Device;
  Hid^.Address := Connection^.Address;
  Hid^.Speed := Connection^.Speed;
  if Hid^.Speed = 0 then
    Hid^.Speed := I2cFastSpeed;
  InitializeHidAttention(Hid);
  ReportFound(Hid, Connection);
  if Connection^.TenBitAddressing then
  begin
    FreeKernelMemory(Hid);
    Exit;
  end;
  Hid^.Bus := FindI2cBus(Device, @Connection^.Source[0]);
  if Hid^.Bus = nil then
  begin
    Say(Hid, 'FAILED: its I2C controller has no driver (not an AMD DesignWare or Intel LPSS one?)');
    FreeKernelMemory(Hid);
    Exit;
  end;
  if CreateSystemThread(@RunI2cHidDevice, Hid, ThreadPriority, 'I2cHid', False, ThreadStackSize) = nil then
  begin
    Say(Hid, 'FAILED: no thread');
    FreeKernelMemory(Hid);
    Exit;
  end;
  Result := True;
end;

const
  I2cHidIds: array[0..2] of PChar = ('PNP0C50', 'ACPI0C50', nil);
  I2cHidDriver: TPlatformDriver = (Name: 'i2c-hid'; Ids: @I2cHidIds[0]; Probe: @ProbeI2cHid);

function InitializeI2cHidDevices: Integer;
begin
  Result := BindPlatformDriver(I2cHidDriver);
end;

end.
