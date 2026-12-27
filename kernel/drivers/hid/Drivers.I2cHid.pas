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

  Stopping (docs/architecture/stop-and-start.md; Linux's
  i2c_hid_core_remove): the input class hold first lets go of what the
  touchpad or pointer held (every finger lifted, so a gesture in
  progress ends; buttons up), then the thread is told to end: it parks
  the touchpad (the kernel's, taken back with its input source by the
  next driver of the same device, its frames started over), gives the
  pointer and light sensor back, puts the device to sleep, disconnects
  its attention line from the GPIO controller and says it ended. The
  removal frees the device's record. Its node is below its I2C
  controller's and its interrupt link to the GPIO controller is in use
  while the line is connected, so either of those stopping stops it
  first.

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

{ The driver of I2C devices with PNP0C50 or ACPI0C50 (Linux's
  i2c_hid_acpi_match), less Linux's i2c_hid_acpi_blacklist (CHPN0001,
  whose _CID is PNP0C50 but which is no HID device; IDEA5002, whose
  interrupts storm): its start finds the bus and starts the device's
  thread. }
procedure RegisterI2cHidDriver;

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
  Abi.SystemCalls,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.AcpiMatching,
  Io.AcpiPlatformDrivers,
  Drivers.I2cHidProtocol,
  Drivers.I2cHidDevice,
  Drivers.I2cHidSetup,
  Drivers.I2cHidStatistics,
  Kernel.Clock,
  Kernel.LedgerOwners,
  Io.PowerManagement,
  Io.InputClassHolds,
  Debug.Output;

const
  { How long a stop waits for the thread to let go of the device (a
    bring-up still running takes up to about a second and a half). }
  EndMilliseconds = 4000;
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

{ The input class hold's release routine (Io.InputClassHolds): the
  thread lets go of the keys and buttons at its next turn (it alone
  touches the touchpad's assembler). }
procedure ReleaseHidInputsSoon(Context: Pointer);
var
  Hid: PI2cHidDevice;
begin
  Hid := PI2cHidDevice(Context);
  Hid^.ReleaseWanted := True;
  SignalEvent(Hid^.Attended);
end;

{ The touchpad or pointer as an input class device of the node. }
procedure RegisterInputs(Hid: PI2cHidDevice; constref Consumers: THidConsumers);
var
  Name: PChar;
begin
  if Hid^.Node = nil then
    Exit;
  if Consumers.Touchpad <> nil then
    Name := 'touchpad'
  else if Consumers.Pointer <> nil then
    Name := 'I2C HID pointer'
  else
    Exit;
  RegisterInputClassDevice(LongWord(PDeviceNode(Hid^.Node)^.Id), Name, nil, @ReleaseHidInputsSoon, Hid);
end;

{ The device let go of; the thread is the kernel's from here, so the
  check after the removal does not find it ending. }
procedure EndDeviceThread(Hid: PI2cHidDevice; var Consumers: THidConsumers; BroughtUp: Boolean);
begin
  if BroughtUp then
    ShutDownHidDevice(Hid, Consumers);
  DisconnectHidAttention(Hid);
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Hid^.Ended);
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
  begin
    EndDeviceThread(Hid, Consumers, False);
    Exit;
  end;
  Failures := 0;
  ResetI2cHidStatistics(Statistics);
  RegisterInputs(Hid, Consumers);
  RegisterPowerHandler(@Hid^.Device^.Path[0], PowerStageDevices, @SuspendHidDevice, @ResumeHidDevice, Hid);
  while not Hid^.Stopping do
  begin
    if Hid^.Attention = AttentionPolled then
      Wait := PollMilliseconds
    else
      Wait := LineCheckMilliseconds;
    WaitForEventWithOptions(Hid^.Attended, Wait, False);
    ResetEvent(Hid^.Attended);
    if Hid^.Stopping then
      Break;
    if Hid^.ReleaseWanted then
    begin
      Hid^.ReleaseWanted := False;
      ReleaseHidInputs(Consumers);
    end;
    if Hid^.Sleeping then
      SleepThroughSuspend(Hid, Consumers)
    else
      ServeInputs(Hid, Consumers, Failures, Statistics);
  end;
  EndDeviceThread(Hid, Consumers, True);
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

function ProbeI2cHid(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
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
  Hid^.Node := Node;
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
  Node^.DriverContext := Hid;
  if CreateSystemThread(@RunI2cHidDevice, Hid, ThreadPriority, 'I2cHid', False, ThreadStackSize) = nil then
  begin
    Say(Hid, 'FAILED: no thread');
    Node^.DriverContext := nil;
    FreeKernelMemory(Hid);
    Exit;
  end;
  Result := True;
end;

var
  Matches: array[0..2] of TDeviceMatch;
  Description: TDriverDescription;

function StartI2cHidNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
begin
  Device := PlatformDeviceOfNode(Node);
  if Device = nil then
    Exit(DeviceStartDeclined);
  if AcpiIdentityHasId(Node^.Acpi, 'CHPN0001') or AcpiIdentityHasId(Node^.Acpi, 'IDEA5002') then
  begin
    SetNodeReason(Node, 'listed by Linux as no HID device (or one whose interrupts storm)');
    Exit(DeviceStartDeclined);
  end;
  if not ProbeI2cHid(Device, Node) then
  begin
    SetNodeReason(Node, 'its bus or its thread could not be had (the log says which)');
    Exit(DeviceStartFailed);
  end;
  Device^.DriverName := 'i2c-hid';
  Result := DeviceStartOk;
end;

function StopI2cHidNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Hid: PI2cHidDevice;
begin
  Hid := PI2cHidDevice(Node^.DriverContext);
  if Hid = nil then
    Exit(True);
  Hid^.Stopping := True;
  { A suspend's handshake waiting for the thread is let go too. }
  SignalEvent(Hid^.Woken);
  SignalEvent(Hid^.Attended);
  Result := WaitForEventWithOptions(Hid^.Ended, EndMilliseconds, False) = WaitSignaled;
  if Result then
    UnregisterPowerHandlersOf(LongWord(Node^.Id));
end;

procedure RemoveI2cHidNode(Node: PDeviceNode);
var
  Hid: PI2cHidDevice;
  Device: PPlatformDevice;
begin
  Hid := PI2cHidDevice(Node^.DriverContext);
  Node^.DriverContext := nil;
  UnregisterInputClassDevices(LongWord(Node^.Id));
  Device := PlatformDeviceOfNode(Node);
  if Device <> nil then
    Device^.DriverName := nil;
  if Hid <> nil then
    FreeKernelMemory(Hid);
end;

procedure RegisterI2cHidDriver;
begin
  Matches[0] := AcpiIdMatch(DeviceBusI2c, 'ACPI0C50', nil);
  Matches[1] := AcpiIdMatch(DeviceBusI2c, 'PNP0C50', nil);
  Matches[2] := EndOfMatches;
  RegisterBusDriver(Description, DeviceBusI2c, 'i2c-hid', @Matches[0], DeviceServiceIoSystem, @StartI2cHidNode);
  { docs/architecture/stop-and-start.md }
  Description.StopDevice := @StopI2cHidNode;
  Description.RemoveDevice := @RemoveI2cHidNode;
end;

end.
