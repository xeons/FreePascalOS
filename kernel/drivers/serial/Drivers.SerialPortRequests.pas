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
  Opening, closing, reading and writing a serial port (the "serialport"
  driver's dispatch routines; control requests are in
  Drivers.SerialPortControl).

  Every request runs in the caller's thread and waits there, alertably,
  so a program blocked on a port can be ended or stopped (the wait ends
  with ErrorInterrupted, and a stopped program's call starts again).

  - An open with OpenRead or OpenWrite takes the port for data (one at a
    time, ErrorBusy otherwise): the UART is reset and programmed with the
    port's settings, DTR and RTS go on, and its interrupts (or the poll)
    start. Any other open only asks (Abi.SerialPorts.inc).
  - Closing the data open lets what was written go out (at most as long
    as the transmit ring takes at the port's speed, and never more than
    two seconds), then quiets the UART: interrupts off, DTR and RTS off,
    no break, no loopback, the rings emptied.
  - A read takes what waits, at least one byte, waiting for the first at
    most the read timeout.
  - A write queues everything, waiting for room at most the write
    timeout.
}
unit Drivers.SerialPortRequests;

{$mode objfpc}

interface

uses
  Kernel.Events,
  Io.Manager,
  Drivers.SerialPortState;

type
  { What belongs to one open of a port (TDeviceFile.Context). }
  PSerialOpen = ^TSerialOpen;
  TSerialOpen = record
    IsForData: Boolean;
    NonBlocking: Boolean;
    { Milliseconds, or SerialTimeoutInfinite. }
    ReadTimeout: LongWord;
    WriteTimeout: LongWord;
  end;

function OpenSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
function CloseSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
function ReadSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
function WriteSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;

{ Waits for Event at most Milliseconds (SerialTimeoutInfinite: no
  limit), alertably: ErrorNone, ErrorTimedOut or ErrorInterrupted. }
function WaitForSerialEvent(var Event: TEvent; Milliseconds: QWord): LongInt;
{ Waits until everything written has left the UART, at most Milliseconds
  (SerialTimeoutInfinite: no limit). }
function DrainSerialPort(var Port: TSerialPort; Milliseconds: QWord): LongInt;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Clock,
  Drivers.SerialRing,
  Drivers.SerialHardware;

const
  MaximumCloseDrainMilliseconds = 2000;

function PortOf(Device: PDeviceObject): PSerialPort;
begin
  Result := PSerialPort(Device^.Extension);
end;

function OpenOf(var Request: TIoRequest): PSerialOpen;
begin
  Result := PSerialOpen(Request.OpenFile^.Context);
end;

function WaitForSerialEvent(var Event: TEvent; Milliseconds: QWord): LongInt;
var
  Timeout: QWord;
begin
  if Milliseconds >= SerialTimeoutInfinite then
    Timeout := InfiniteTimeout
  else
    Timeout := Milliseconds;
  case WaitForEventWithOptions(Event, Timeout, True) of
    WaitSignaled: Result := ErrorNone;
    WaitTimedOut: Result := ErrorTimedOut;
  else
    Result := ErrorInterrupted;
  end;
end;

{ What is left of a timeout that started at Start (UptimeMilliseconds),
  or SerialTimeoutInfinite. }
function RemainingMilliseconds(Timeout: LongWord; Start: QWord): QWord;
var
  Passed: QWord;
begin
  if Timeout = SerialTimeoutInfinite then
    Exit(SerialTimeoutInfinite);
  Passed := UptimeMilliseconds - Start;
  if Passed >= Timeout then
    Result := 0
  else
    Result := Timeout - Passed;
end;

function DrainSerialPort(var Port: TSerialPort; Milliseconds: QWord): LongInt;
var
  Start: QWord;
  Timeout: LongWord;
  WereEnabled: Boolean;
  Idle: Boolean;
begin
  Start := UptimeMilliseconds;
  if Milliseconds >= SerialTimeoutInfinite then
    Timeout := SerialTimeoutInfinite
  else
    Timeout := LongWord(Milliseconds);
  Result := WaitForSerialEvent(Port.TransmitEmpty, RemainingMilliseconds(Timeout, Start));
  if Result <> ErrorNone then
    Exit;
  { The ring is empty; the UART may still hold a FIFO's worth. }
  repeat
    WereEnabled := LockSerialPort(Port);
    Idle := SerialRingIsEmpty(Port.Transmit) and SerialTransmitterIsIdle(Port.Hardware);
    UnlockSerialPort(Port, WereEnabled);
    if Idle then
      Exit(ErrorNone);
    if RemainingMilliseconds(Timeout, Start) = 0 then
      Exit(ErrorTimedOut);
    if not SleepAlertable(1) then
      Exit(ErrorInterrupted);
  until False;
end;

{ Takes the port for data: the UART reset and set up, lines on. }
procedure StartPortForData(var Port: TSerialPort);
var
  WereEnabled: Boolean;
begin
  WereEnabled := LockSerialPort(Port);
  { Its driver stopped: set up when it starts again. }
  if not Port.IsStopped then
  begin
    ResetSerialHardware(Port.Hardware);
    { Settings the UART took before (or the defaults, which every UART
      with a known clock makes): nothing to refuse. }
    ApplySerialSettings(Port.Hardware, Port.Settings);
    Port.UartWatchesCts := (Port.Settings.FlowControl = SerialFlowRtsCts) and
      SetSerialHardwareFlowControl(Port.Hardware, True);
  end;
  ClearSerialRing(Port.Receive);
  ClearSerialRing(Port.Transmit);
  Port.PendingErrors := 0;
  Port.ReceivePaused := False;
  Port.IsBreakOn := False;
  Port.IsLoopbackOn := False;
  Port.WantDtr := True;
  Port.WantRts := True;
  ApplyModemOutputsLocked(Port);
  if not Port.IsStopped then
  begin
    Port.ModemInputs := ReadSerialModemInputs(Port.Hardware);
    EnableSerialInterrupts(Port.Hardware, True);
  end;
  UnlockSerialPort(Port, WereEnabled);
  UpdateSerialPortPolling(Port);
  RefreshSerialPortEvents(Port);
end;

{ How long the transmit ring takes to send at the port's speed (about
  ten bits a byte), capped. }
function CloseDrainMilliseconds(constref Port: TSerialPort): QWord;
begin
  Result := QWord(SerialTransmitRingCapacity) * 10 * 1000 div Port.Settings.BaudRate + 100;
  if Result > MaximumCloseDrainMilliseconds then
    Result := MaximumCloseDrainMilliseconds;
end;

procedure StopPortForData(var Port: TSerialPort);
var
  WereEnabled: Boolean;
begin
  { Its driver stopped: nothing is sent, so nothing to wait for. }
  if not Port.IsStopped then
    DrainSerialPort(Port, CloseDrainMilliseconds(Port));
  WereEnabled := LockSerialPort(Port);
  if not Port.IsStopped then
    EnableSerialInterrupts(Port.Hardware, False);
  Port.IsOpenForData := False;
  UnlockSerialPort(Port, WereEnabled);
  UpdateSerialPortPolling(Port);
  WereEnabled := LockSerialPort(Port);
  if not Port.IsStopped then
  begin
    SetSerialBreak(Port.Hardware, False);
    SetSerialLoopback(Port.Hardware, False);
    SetSerialHardwareFlowControl(Port.Hardware, False);
    SetSerialModemOutputs(Port.Hardware, False, False);
    ClearSerialFifos(Port.Hardware, True, True);
  end;
  ClearSerialRing(Port.Receive);
  ClearSerialRing(Port.Transmit);
  Port.IsBreakOn := False;
  Port.IsLoopbackOn := False;
  UnlockSerialPort(Port, WereEnabled);
  RefreshSerialPortEvents(Port);
end;

function OpenSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialPort;
  Open: PSerialOpen;
  WereEnabled: Boolean;
  Taken: Boolean;
begin
  Port := PortOf(Device);
  Open := PSerialOpen(AllocateKernelMemory(SizeOf(TSerialOpen)));
  if Open = nil then
    Exit(ErrorOutOfMemory);
  FillMemory(Open, SizeOf(TSerialOpen), 0);
  Open^.IsForData := (Request.OpenFlags and (OpenRead or OpenWrite)) <> 0;
  Open^.ReadTimeout := SerialTimeoutInfinite;
  Open^.WriteTimeout := SerialTimeoutInfinite;
  if Open^.IsForData then
  begin
    WereEnabled := LockSerialPort(Port^);
    Taken := not Port^.IsOpenForData;
    if Taken then
      Port^.IsOpenForData := True;
    UnlockSerialPort(Port^, WereEnabled);
    if not Taken then
    begin
      FreeKernelMemory(Open);
      Exit(ErrorBusy);
    end;
    StartPortForData(Port^);
  end;
  Request.OpenFile^.Context := Open;
  Result := ErrorNone;
end;

function CloseSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: PSerialOpen;
begin
  Open := OpenOf(Request);
  if Open <> nil then
  begin
    if Open^.IsForData then
      StopPortForData(PortOf(Device)^);
    FreeKernelMemory(Open);
    Request.OpenFile^.Context := nil;
  end;
  Result := ErrorNone;
end;

function ReadSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialPort;
  Open: PSerialOpen;
  Wanted: LongWord;
  Taken: LongWord;
  Start: QWord;
  WereEnabled: Boolean;
begin
  Port := PortOf(Device);
  Open := OpenOf(Request);
  Request.Information := 0;
  if (Open = nil) or not Open^.IsForData then
    Exit(ErrorAccessDenied);
  if Request.Length = 0 then
    Exit(ErrorNone);
  if Request.Length > SerialReceiveRingCapacity then
    Wanted := SerialReceiveRingCapacity
  else
    Wanted := LongWord(Request.Length);
  Start := UptimeMilliseconds;
  repeat
    WereEnabled := LockSerialPort(Port^);
    Taken := TakeSerialBytes(Port^.Receive, PByte(Request.Buffer), Wanted);
    if Taken > 0 then
      ResumeReceiveLocked(Port^);
    UnlockSerialPort(Port^, WereEnabled);
    if Taken > 0 then
    begin
      RefreshSerialPortEvents(Port^);
      Request.Information := Taken;
      Exit(ErrorNone);
    end;
    if Open^.NonBlocking then
      Exit(ErrorWouldBlock);
    Result := WaitForSerialEvent(Port^.Readable, RemainingMilliseconds(Open^.ReadTimeout, Start));
    if Result <> ErrorNone then
      Exit;
  until False;
end;

function WriteSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialPort;
  Open: PSerialOpen;
  Source: PByte;
  Left: QWord;
  Piece: LongWord;
  Put: LongWord;
  Start: QWord;
  WereEnabled: Boolean;
begin
  Port := PortOf(Device);
  Open := OpenOf(Request);
  Request.Information := 0;
  if (Open = nil) or not Open^.IsForData then
    Exit(ErrorAccessDenied);
  Source := PByte(Request.Buffer);
  Left := Request.Length;
  Start := UptimeMilliseconds;
  Result := ErrorNone;
  while Left > 0 do
  begin
    if Left > SerialTransmitRingCapacity then
      Piece := SerialTransmitRingCapacity
    else
      Piece := LongWord(Left);
    WereEnabled := LockSerialPort(Port^);
    Put := PutSerialBytes(Port^.Transmit, Source, Piece);
    if Put > 0 then
      StartTransmitterLocked(Port^);
    UnlockSerialPort(Port^, WereEnabled);
    Inc(Source, Put);
    Dec(Left, Put);
    Request.Information := Request.Information + Put;
    if Put > 0 then
      RefreshSerialPortEvents(Port^);
    if Left = 0 then
      Break;
    if Open^.NonBlocking then
      Result := ErrorWouldBlock
    else
      Result := WaitForSerialEvent(Port^.Writable, RemainingMilliseconds(Open^.WriteTimeout, Start));
    if Result <> ErrorNone then
      Break;
  end;
  { Part of it queued: that is what the call returns. }
  if Request.Information > 0 then
    Result := ErrorNone;
end;

end.
