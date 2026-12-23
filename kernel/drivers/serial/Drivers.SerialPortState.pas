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
  A serial port's state and the work done whenever its UART asks for
  attention.

  The port's lock is taken with interrupts disabled: the interrupt
  handler (or the poll, for a port without an interrupt) moves bytes
  between the UART and the two rings under it, and readers, writers and
  control requests change the rings, the UART and the copies of its
  registers under it.

  Servicing the UART takes every received byte into the receive ring
  (counting what was wrong with it), reads the modem inputs and refills
  the transmitter from the transmit ring, until the UART asks for
  nothing more. With RTS/CTS flow control the transmitter is refilled
  only while CTS is on (unless the UART watches CTS itself), and RTS
  goes off when the receive ring is nearly full and on again when a
  reader made room.

  The events programs wait on (readable, room to write, everything sent)
  are notification events kept in step with the rings: changed under
  the event lock with the port's state read under the port's lock, so
  they never say something that is not so. The interrupt handler only
  queues a deferred call to bring them up to date.

  While its driver is stopped (IsStopped,
  docs/architecture/stop-and-start.md) the UART is not touched: bytes
  written wait in the transmit ring, readers wait, and the driver
  started again sets the UART up as the opener had it.
}
unit Drivers.SerialPortState;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Manager,
  SerialLineSettings,
  Drivers.SerialRing,
  Drivers.SerialHardware;

const
  SerialPortNameLength = 16;
  { How often a port without an interrupt is looked at while open. }
  SerialPollMilliseconds = 1;

type
  PSerialPort = ^TSerialPort;
  TSerialPort = record
    Lock: TSpinLock;
    Hardware: TSerialHardware;
    Number: Integer;
    Name: array[0..SerialPortNameLength - 1] of Char;
    Device: PDeviceObject;
    Receive: TSerialRing;
    Transmit: TSerialRing;
    Settings: TSerialLineSettings;
    { Someone has it open for data. }
    IsOpenForData: Boolean;
    { Its interrupt is connected; otherwise it is polled while open. }
    IsInterruptDriven: Boolean;
    IsPolling: Boolean;
    PollTimer: TTimer;
    PollCall: TDeferredCall;
    { Queued by the interrupt handler: brings the events up to date. }
    EventsCall: TDeferredCall;
    Readable: TEvent;
    Writable: TEvent;
    TransmitEmpty: TEvent;
    { SerialError* since the last ControlSerialTakeErrors. }
    PendingErrors: LongWord;
    { The modem inputs as last read. }
    ModemInputs: LongWord;
    { The outputs the opener asked for. }
    WantDtr: Boolean;
    WantRts: Boolean;
    { RTS/CTS: the UART pauses its transmitter itself (PL011 CTSEn). }
    UartWatchesCts: Boolean;
    { RTS/CTS: RTS is off because the receive ring is nearly full. }
    ReceivePaused: Boolean;
    IsBreakOn: Boolean;
    IsLoopbackOn: Boolean;
    { The platform device (ACPI or device tree node) it was found as, or
      nil (a COM port nothing described). }
    Platform: Pointer;
    { Its driver is stopped: the UART is left alone. }
    IsStopped: Boolean;
  end;

procedure InitializeSerialPortState(var Port: TSerialPort);

{ Taking and giving back the port's lock (interrupts disabled while it
  is held). }
function LockSerialPort(var Port: TSerialPort): Boolean;
procedure UnlockSerialPort(var Port: TSerialPort; WereEnabled: Boolean);

{ The work of an interrupt (or a poll); lock held. }
procedure ServiceSerialPortLocked(var Port: TSerialPort);
{ Starts sending what waits in the transmit ring (taking what was
  received first); lock held. }
procedure StartTransmitterLocked(var Port: TSerialPort);
{ Drives DTR and RTS as asked, RTS as flow control has it; lock held. }
procedure ApplyModemOutputsLocked(var Port: TSerialPort);
{ After a reader took bytes: RTS on again if flow control turned it off
  and there is room now; lock held. }
procedure ResumeReceiveLocked(var Port: TSerialPort);

{ Brings the events up to date with the rings. At or below DispatchLevel,
  lock not held. }
procedure RefreshSerialPortEvents(var Port: TSerialPort);

{ Polling while the port is open without an interrupt (or in loopback,
  where a PC's 16550 cannot interrupt). Start or stop as the state says;
  below DispatchLevel. }
procedure UpdateSerialPortPolling(var Port: TSerialPort);

implementation

uses
  Abi.SystemCalls,
  Kernel.Arch.Cpu,
  Kernel.PriorityLevel;

const
  { Bounds the work of one interrupt if bytes keep coming. }
  MaximumServicePasses = 32;
  MaximumBytesPerPass = 256;
  { RTS goes off with this little room left in the receive ring (what a
    sender's FIFO may still send after it), and on again once the ring is
    down to a quarter. }
  ReceivePauseRoom = 1024;
  ReceiveResumeCount = SerialReceiveRingCapacity div 4;

procedure HandleEventsCall(Context: Pointer);
begin
  RefreshSerialPortEvents(PSerialPort(Context)^);
end;

procedure HandlePollCall(Context: Pointer);
var
  Port: PSerialPort;
  WereEnabled: Boolean;
begin
  Port := PSerialPort(Context);
  WereEnabled := LockSerialPort(Port^);
  ServiceSerialPortLocked(Port^);
  UnlockSerialPort(Port^, WereEnabled);
  RefreshSerialPortEvents(Port^);
  if Port^.IsPolling then
    SetTimer(Port^.PollTimer, SerialPollMilliseconds, Port^.PollCall);
end;

procedure InitializeSerialPortState(var Port: TSerialPort);
begin
  InitializeSpinLock(Port.Lock);
  InitializeSerialRing(Port.Receive, SerialReceiveRingCapacity);
  InitializeSerialRing(Port.Transmit, SerialTransmitRingCapacity);
  GetDefaultSerialSettings(Port.Settings);
  InitializeTimer(Port.PollTimer);
  InitializeDeferredCall(Port.PollCall, @HandlePollCall, @Port);
  InitializeDeferredCall(Port.EventsCall, @HandleEventsCall, @Port);
  InitializeEvent(Port.Readable, EventKindNotification, False);
  InitializeEvent(Port.Writable, EventKindNotification, True);
  InitializeEvent(Port.TransmitEmpty, EventKindNotification, True);
end;

function LockSerialPort(var Port: TSerialPort): Boolean;
begin
  Result := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Port.Lock);
end;

procedure UnlockSerialPort(var Port: TSerialPort; WereEnabled: Boolean);
begin
  ReleaseSpinLockAtCurrentLevel(Port.Lock);
  RestoreInterrupts(WereEnabled);
end;

function FlowControlIsOn(constref Port: TSerialPort): Boolean;
begin
  Result := Port.Settings.FlowControl = SerialFlowRtsCts;
end;

procedure ApplyModemOutputsLocked(var Port: TSerialPort);
var
  Rts: Boolean;
begin
  if Port.IsStopped then
    Exit;
  if FlowControlIsOn(Port) then
    Rts := not Port.ReceivePaused
  else
    Rts := Port.WantRts;
  SetSerialModemOutputs(Port.Hardware, Port.WantDtr, Rts);
end;

procedure DrainReceiverLocked(var Port: TSerialPort);
var
  Value: Byte;
  Errors: LongWord;
  Count: Integer;
  Received: Boolean;
begin
  if Port.IsStopped then
    Exit;
  Count := 0;
  repeat
    Received := ReceiveSerialByte(Port.Hardware, Value, Errors);
    Port.PendingErrors := Port.PendingErrors or Errors;
    if not Received then
      Break;
    Inc(Count);
    { A break arrives as a zero byte that was never sent. }
    if ((Errors and SerialErrorBreak) <> 0) and (Value = 0) then
      Continue;
    if not PutSerialByte(Port.Receive, Value) then
      Port.PendingErrors := Port.PendingErrors or SerialErrorBufferFull;
  until Count >= MaximumBytesPerPass;
  if FlowControlIsOn(Port) and not Port.ReceivePaused and (SerialRingFree(Port.Receive) <= ReceivePauseRoom) then
  begin
    Port.ReceivePaused := True;
    ApplyModemOutputsLocked(Port);
  end;
end;

procedure ResumeReceiveLocked(var Port: TSerialPort);
begin
  if Port.ReceivePaused and (SerialRingCount(Port.Receive) <= ReceiveResumeCount) then
  begin
    Port.ReceivePaused := False;
    ApplyModemOutputsLocked(Port);
  end;
end;

{ CTS stops the transmitter when the driver, not the UART, watches it. }
function TransmitterMayRun(constref Port: TSerialPort): Boolean;
begin
  Result := not FlowControlIsOn(Port) or Port.UartWatchesCts or ((Port.ModemInputs and SerialModemCts) <> 0);
end;

{ Gives the transmitter at most one FIFO's worth. Writing more because
  it still says it has room would be wrong for a UART that sends at once
  (a virtual one, QEMU's): in loopback every byte written is received
  at once, and more than the receive FIFO holds, written before the
  receiver is emptied again, overruns it. }
procedure FillTransmitterLocked(var Port: TSerialPort);
var
  Room: LongWord;
  Value: Byte;
  Written: LongWord;
begin
  Written := 0;
  while (Written < Port.Hardware.TransmitFifoDepth) and not SerialRingIsEmpty(Port.Transmit) and
        TransmitterMayRun(Port) do
  begin
    Room := SerialTransmitRoom(Port.Hardware);
    if Room = 0 then
      Break;
    while (Room > 0) and (Written < Port.Hardware.TransmitFifoDepth) and
          TakeSerialByte(Port.Transmit, Value) do
    begin
      TransmitSerialByte(Port.Hardware, Value);
      Dec(Room);
      Inc(Written);
    end;
  end;
  { The "room" interrupt is wanted only while there is more to send and
    the line may carry it; a CTS change brings a modem interrupt. }
  EnableSerialTransmitInterrupt(Port.Hardware, not SerialRingIsEmpty(Port.Transmit) and TransmitterMayRun(Port));
end;

procedure StartTransmitterLocked(var Port: TSerialPort);
begin
  if Port.IsStopped then
    Exit;
  { What arrived first, so the receive FIFO has room for what this may
    bring back at once. }
  DrainReceiverLocked(Port);
  FillTransmitterLocked(Port);
end;

procedure ServiceSerialPortLocked(var Port: TSerialPort);
var
  Pass: Integer;
  StillPending: Boolean;
begin
  if Port.IsStopped then
    Exit;
  Pass := 0;
  repeat
    Inc(Pass);
    DrainReceiverLocked(Port);
    Port.ModemInputs := ReadSerialModemInputs(Port.Hardware);
    FillTransmitterLocked(Port);
    StillPending := SerialInterruptIsPending(Port.Hardware);
  until not StillPending or (Pass >= MaximumServicePasses);
  { Left asking (bytes keep coming, or a UART that sends at once keeps
    its transmitter empty): an edge triggered line would never fire
    again, so the UART is made to raise it afresh. }
  if StillPending then
    RetriggerSerialInterrupt(Port.Hardware);
end;

procedure SetEventLocked(var Event: TEvent; Signaled: Boolean);
begin
  if Signaled then
    SignalEventLocked(Event)
  else
    ResetEventLocked(Event);
end;

procedure RefreshSerialPortEvents(var Port: TSerialPort);
var
  PreviousLevel: TPriorityLevel;
  WereEnabled: Boolean;
  HasData, HasRoom, IsEmpty: Boolean;
begin
  PreviousLevel := AcquireEventLock;
  WereEnabled := LockSerialPort(Port);
  HasData := not SerialRingIsEmpty(Port.Receive);
  HasRoom := not SerialRingIsFull(Port.Transmit);
  IsEmpty := SerialRingIsEmpty(Port.Transmit);
  UnlockSerialPort(Port, WereEnabled);
  SetEventLocked(Port.Readable, HasData);
  SetEventLocked(Port.Writable, HasRoom);
  SetEventLocked(Port.TransmitEmpty, IsEmpty);
  ReleaseEventLock(PreviousLevel);
end;

procedure UpdateSerialPortPolling(var Port: TSerialPort);
var
  ShouldPoll: Boolean;
begin
  ShouldPoll := Port.IsOpenForData and not Port.IsStopped and (not Port.IsInterruptDriven or Port.IsLoopbackOn);
  if ShouldPoll = Port.IsPolling then
    Exit;
  Port.IsPolling := ShouldPoll;
  if ShouldPoll then
  begin
    SetTimer(Port.PollTimer, SerialPollMilliseconds, Port.PollCall);
    Exit;
  end;
  CancelTimer(Port.PollTimer);
  CancelDeferredCall(Port.PollCall);
  { The poll may have set the timer once more before it saw the change. }
  CancelTimer(Port.PollTimer);
end;

end.
