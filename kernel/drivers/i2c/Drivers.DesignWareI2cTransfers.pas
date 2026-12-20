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
  Transfers on a DesignWare I2C controller (Drivers.DesignWareI2c brings
  it up): a write, a read, or a write then a read at one address, as the
  controller's command FIFO wants them.

  The controller is disabled to take the target's address, then enabled;
  every byte is a command in the transmit FIFO (a byte to write, or a
  read), the first read after writes with a repeated start, the last
  command with a stop. Commands are fed while the FIFO has room, reads
  only as far as the receive FIFO has room for what they bring (so it
  never overflows), received bytes drained as they come; the controller
  holds the clock while its FIFO runs empty before the stop. The
  transfer ends at the stop with every byte read, or when the controller
  aborts it (the abort source says why: no answer at the address, a byte
  refused, arbitration lost), or at the deadline: then the controller is
  told to abort and disabled, which ends what it was doing on the bus.

  Waiting: with the controller's interrupt, the receive-full, transmit-
  empty, stop and abort interrupts wake the thread (the handler masks
  them all; the thread unmasks what it waits for again); with none, or
  if it never comes (counted, given up after a few misses), the thread
  polls the status, spinning a little and then sleeping a millisecond
  at a time.
}
unit Drivers.DesignWareI2cTransfers;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Events,
  Kernel.DeferredCalls,
  Io.PlatformDevices,
  Io.I2cBuses,
  Drivers.DesignWareI2cTiming;

type
  PDesignWareI2c = ^TDesignWareI2c;
  { Run before the controller is set up (after the companion's _PS0):
    what the platform around the controller needs first (Intel LPSS:
    out of reset). False: the controller cannot be used. }
  TDesignWarePlatformPrepare = function(Controller: PDesignWareI2c): Boolean;

  TDesignWareI2c = record
    Bus: TI2cBus;
    { The ACPI device the controller is (AMD), or its PCI function's ACPI
      companion (Intel LPSS). }
    Device: PPlatformDevice;
    Registers: PByte;
    PhysicalStart: QWord;
    ClockKilohertz: LongWord;
    { The platform's line timing (0: the defaults): SDA hold, SDA and SCL
      fall times, in nanoseconds. }
    SdaHoldNanoseconds: LongWord;
    SdaFallNanoseconds: LongWord;
    SclFallNanoseconds: LongWord;
    PreparePlatform: TDesignWarePlatformPrepare;
    PlatformContext: Pointer;
    TransmitDepth: LongWord;
    ReceiveDepth: LongWord;
    Timing: TDesignWareTiming;
    InterruptConnected: Boolean;
    { Cleared after MaximumMissedInterrupts waits the interrupt did not
      end although it was due. }
    InterruptsWork: Boolean;
    MissedInterrupts: LongWord;
    InterruptsSeen: QWord;
    Woken: TEvent;
    WakeCall: TDeferredCall;
    LastAbortSource: LongWord;
  end;

function ReadDwRegister(Controller: PDesignWareI2c; Offset: LongWord): LongWord;
procedure WriteDwRegister(Controller: PDesignWareI2c; Offset: LongWord; Value: LongWord);
{ Disables the controller, waiting until it says it is; False if it
  stayed enabled. }
function DisableDwController(Controller: PDesignWareI2c): Boolean;
{ The controller's interrupt handler's work: True if it was the cause. }
function TakeDwInterrupt(Controller: PDesignWareI2c): Boolean;
{ The bus's transfer routine (TI2cTransferRoutine). }
function TransferOnDesignWare(Bus: PI2cBus; Address: Word; WriteData: PByte; WriteLength: LongWord;
  ReadData: PByte; ReadLength: LongWord): TI2cResult;

implementation

uses
  Runtime.Atomic,
  Kernel.Threads,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Scheduler,
  Drivers.DesignWareI2cRegisters,
  Debug.Output;

const
  NanosecondsPerMillisecond = 1000000;
  { Room for the slowest transfer the touchpad makes (its report
    descriptor, a few hundred bytes at 100 kHz: some 60 ms). }
  TransferMilliseconds = 250;
  { Spinning on the status before sleeping between looks. }
  SpinNanoseconds = 3 * NanosecondsPerMillisecond;
  MaximumMissedInterrupts = 3;
  DisableAttempts = 100;

function ReadDwRegister(Controller: PDesignWareI2c; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Controller^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteDwRegister(Controller: PDesignWareI2c; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Controller^.Registers + Offset)^ := Value;
end;

function DisableDwController(Controller: PDesignWareI2c): Boolean;
var
  Attempt: LongWord;
begin
  for Attempt := 1 to DisableAttempts do
  begin
    WriteDwRegister(Controller, DwEnable, 0);
    if (ReadDwRegister(Controller, DwEnableStatus) and 1) = 0 then
      Exit(True);
    { The databook: wait 10 times the bus's signalling period. }
    SleepMilliseconds(1);
  end;
  Result := False;
end;

function TakeDwInterrupt(Controller: PDesignWareI2c): Boolean;
begin
  Result := ReadDwRegister(Controller, DwInterruptStatus) <> 0;
  if not Result then
    Exit;
  WriteDwRegister(Controller, DwInterruptMask, 0);
  Inc(Controller^.InterruptsSeen);
  QueueDeferredCall(Controller^.WakeCall);
end;

type
  TTransferState = record
    WriteData: PByte;
    WriteLength: LongWord;
    ReadData: PByte;
    ReadLength: LongWord;
    { Commands queued (writes then reads) and bytes received. }
    Queued: LongWord;
    Received: LongWord;
  end;

function CommandCount(constref State: TTransferState): LongWord;
begin
  Result := State.WriteLength + State.ReadLength;
end;

{ Queues commands while the FIFOs have room. }
procedure FeedCommands(Controller: PDesignWareI2c; var State: TTransferState);
var
  Command: LongWord;
  Room: LongWord;
  Level: LongWord;
begin
  Level := ReadDwRegister(Controller, DwTransmitLevel);
  if Level >= Controller^.TransmitDepth then
    Exit;
  Room := Controller^.TransmitDepth - Level;
  while (Room > 0) and (State.Queued < CommandCount(State)) do
  begin
    if State.Queued < State.WriteLength then
      Command := State.WriteData[State.Queued]
    else
    begin
      { Reads only as far as the receive FIFO can hold what they bring. }
      if State.Queued - State.WriteLength - State.Received >= Controller^.ReceiveDepth then
        Break;
      Command := DwCommandRead;
      if (State.Queued = State.WriteLength) and (State.WriteLength > 0) then
        Command := Command or DwCommandRestart;
    end;
    if State.Queued = CommandCount(State) - 1 then
      Command := Command or DwCommandStop;
    WriteDwRegister(Controller, DwDataCommand, Command);
    Inc(State.Queued);
    Dec(Room);
  end;
end;

procedure DrainReceived(Controller: PDesignWareI2c; var State: TTransferState);
var
  Level: LongWord;
  Value: LongWord;
begin
  Level := ReadDwRegister(Controller, DwReceiveLevel);
  while Level > 0 do
  begin
    Value := ReadDwRegister(Controller, DwDataCommand);
    if State.Received < State.ReadLength then
    begin
      State.ReadData[State.Received] := Byte(Value);
      Inc(State.Received);
    end;
    Dec(Level);
  end;
end;

function AbortResult(Source: LongWord): TI2cResult;
begin
  if (Source and (DwAbortAddressNoAnswer or DwAbortTenBitFirstNoAnswer or DwAbortTenBitSecondNoAnswer)) <> 0 then
    Result := I2cNoAnswer
  else if (Source and DwAbortDataRefused) <> 0 then
    Result := I2cDataRefused
  else if (Source and DwAbortArbitrationLost) <> 0 then
    Result := I2cArbitrationLost
  else
    Result := I2cFailed;
end;

{ The interrupts that move the transfer on from here. }
function WantedInterrupts(constref State: TTransferState): LongWord;
begin
  Result := DwInterruptAbort or DwInterruptStop;
  if State.Queued < CommandCount(State) then
    Result := Result or DwInterruptTransmitEmpty;
  if State.Received < State.ReadLength then
    Result := Result or DwInterruptReceiveFull;
end;

{ Waits for the controller to move the transfer on (or a while). }
procedure WaitForProgress(Controller: PDesignWareI2c; constref State: TTransferState; Started: QWord);
var
  Wanted: LongWord;
begin
  if Controller^.InterruptsWork then
  begin
    Wanted := WantedInterrupts(State);
    ResetEvent(Controller^.Woken);
    WriteDwRegister(Controller, DwInterruptMask, Wanted);
    if WaitForEventWithOptions(Controller^.Woken, 2, False) = WaitTimedOut then
    begin
      WriteDwRegister(Controller, DwInterruptMask, 0);
      { Due but not delivered: the interrupt does not work. }
      if (ReadDwRegister(Controller, DwRawInterruptStatus) and Wanted) <> 0 then
      begin
        Inc(Controller^.MissedInterrupts);
        if Controller^.MissedInterrupts >= MaximumMissedInterrupts then
          Controller^.InterruptsWork := False;
      end;
    end;
    Exit;
  end;
  if ClockNanoseconds - Started < SpinNanoseconds then
    CpuRelax
  else
    SleepMilliseconds(1);
end;

procedure EndWithAbort(Controller: PDesignWareI2c);
begin
  WriteDwRegister(Controller, DwInterruptMask, 0);
  WriteDwRegister(Controller, DwEnable, DwEnableController or DwEnableAbort);
  SleepMilliseconds(1);
  DisableDwController(Controller);
end;

function TransferOnDesignWare(Bus: PI2cBus; Address: Word; WriteData: PByte; WriteLength: LongWord;
  ReadData: PByte; ReadLength: LongWord): TI2cResult;
var
  Controller: PDesignWareI2c;
  State: TTransferState;
  Started: QWord;
  Raw: LongWord;
  InterruptsWorked: Boolean;
begin
  Controller := PDesignWareI2c(Bus^.Context);
  State.WriteData := WriteData;
  State.WriteLength := WriteLength;
  State.ReadData := ReadData;
  State.ReadLength := ReadLength;
  State.Queued := 0;
  State.Received := 0;
  InterruptsWorked := Controller^.InterruptsWork;
  if not DisableDwController(Controller) then
    Exit(I2cFailed);
  WriteDwRegister(Controller, DwTargetAddress, Address and $3FF);
  WriteDwRegister(Controller, DwInterruptMask, 0);
  ReadDwRegister(Controller, DwClearInterrupts);
  WriteDwRegister(Controller, DwEnable, DwEnableController);
  Started := ClockNanoseconds;
  Result := I2cTimedOut;
  while ClockNanoseconds - Started < QWord(TransferMilliseconds) * NanosecondsPerMillisecond do
  begin
    FeedCommands(Controller, State);
    DrainReceived(Controller, State);
    Raw := ReadDwRegister(Controller, DwRawInterruptStatus);
    if (Raw and DwInterruptAbort) <> 0 then
    begin
      Controller^.LastAbortSource := ReadDwRegister(Controller, DwAbortSource);
      ReadDwRegister(Controller, DwClearAbort);
      Result := AbortResult(Controller^.LastAbortSource);
      Break;
    end;
    if ((Raw and DwInterruptStop) <> 0) and (State.Queued = CommandCount(State)) then
    begin
      DrainReceived(Controller, State);
      if State.Received >= State.ReadLength then
        Result := I2cDone
      else
        Result := I2cFailed;
      Break;
    end;
    WaitForProgress(Controller, State, Started);
  end;
  WriteDwRegister(Controller, DwInterruptMask, 0);
  ReadDwRegister(Controller, DwClearInterrupts);
  if Result = I2cTimedOut then
    EndWithAbort(Controller)
  else
    DisableDwController(Controller);
  if InterruptsWorked and not Controller^.InterruptsWork then
  begin
    DebugBeginMessage;
    DebugWriteTag('i2c');
    DebugWrite(@Controller^.Device^.Path[0]);
    DebugWriteLine(': the controller''s interrupt does not come; polled from now on');
    DebugEndMessage;
  end;
end;

end.
