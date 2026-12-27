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
  The serial port class through the relay (DriverClassSerial,
  docs/architecture/driver-framework-user-mode-u3.md): a USB serial
  adapter's user-mode driver publishes a port, which becomes
  /dev/serialN with the serial port ABI unchanged (Abi.SerialPorts.inc;
  Relay.SerialPortFiles answers programs).

  - The relay keeps SerialEventReads reads of DriverControlSerialEvent
    posted: the driver's first event publishes the port (its device is
    made then), later ones bring the modem inputs, errors and whether
    the chip's transmitter is empty.
  - It keeps SerialReceiveReads reads of DriverControlSerialReceive
    posted: each completed with received bytes puts them in the port's
    receive ring and goes again, unless the ring has no room for a
    whole piece (then it waits for a program to read: the adapter and,
    with RTS/CTS, the other end are held back, nothing is lost here).
  - The worker (ServeSerialClass) sends, one at a time, what the opener
    set and the driver has not had yet: the chip opened or closed
    (DriverControlSerialOpen), the settings, the modem outputs, break,
    purges; then the next piece of the transmit ring as a
    DriverControlSerialTransmit write (as long as about a tenth of a
    second at the line's speed, at most a pool slot).
  - After a restart the reads are posted again and everything set is
    sent again; bytes the last instance had are lost, which an open
    from before is told once (ErrorIo) and ControlSerialTakeErrors
    reports as an overrun (a byte stream can't be replayed safely).
  - After a removal the device leaves /dev, every waiter wakes to
    ErrorNoDevice, and the record is the kernel's until the last open
    closes.
}
unit Relay.SerialClass;

{$mode objfpc}

interface

uses
  Relay.Types;

function InitializeSerialClass(Relay: PRelay): Boolean;
procedure SerialInstanceRunning(Relay: PRelay);
procedure ServeSerialClass(Relay: PRelay);
procedure WithdrawSerialClass(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Io.Manager,
  Io.TextBuffers,
  SerialLineSettings,
  Drivers.SerialRing,
  Relay.Requests,
  Relay.SerialState,
  Relay.SerialPortFiles;

const
  MaximumPortNumber = 64;

function PortOf(Relay: PRelay): PSerialRelayPort;
begin
  Result := PSerialRelayPort(Relay^.ClassPart);
end;

function InitializeSerialClass(Relay: PRelay): Boolean;
var
  Port: PSerialRelayPort;
  Index: LongInt;
begin
  { A record of an earlier device went to the kernel with it (Withdraw):
    every device gets a fresh one. }
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TSerialRelayPort))
  else
    FillMemory(Relay^.ClassPart, SizeOf(TSerialRelayPort), 0);
  Port := PortOf(Relay);
  if Port = nil then
    Exit(False);
  Port^.Relay := Relay;
  Port^.NodeId := Relay^.NodeId;
  InitializeSpinLock(Port^.Lock);
  InitializeSerialRing(Port^.Receive, SerialReceiveRingCapacity);
  InitializeSerialRing(Port^.Transmit, SerialTransmitRingCapacity);
  InitializeEvent(Port^.Readable, EventKindNotification, False);
  InitializeEvent(Port^.Writable, EventKindNotification, True);
  InitializeEvent(Port^.TransmitEmpty, EventKindNotification, True);
  InitializeEvent(Port^.SettingsDone, EventKindNotification, False);
  GetDefaultSerialSettings(Port^.Settings);
  for Index := 0 to SerialEventReads - 1 do
    Port^.EventReads[Index].Port := Port;
  for Index := 0 to SerialReceiveReads - 1 do
    Port^.ReceiveReads[Index].Port := Port;
  Port^.TransmitRequest.Port := Port;
  Port^.ControlRequest.Port := Port;
  Result := True;
end;

{ --- Sending ---------------------------------------------------------------- }

procedure Send(Port: PSerialRelayPort; var Slot: TSerialRelayRequest; Operation: TIoFunction; Code: QWord;
  Argument: QWord; Buffer: Pointer; Length: LongWord; Done: TCompletionRoutine);
begin
  FillMemory(@Slot.Request, SizeOf(TIoRequest), 0);
  Slot.Request.Operation := Operation;
  Slot.Request.Device := Port^.Relay^.ClassDevice;
  Slot.Request.ControlCode := Code;
  Slot.Request.ControlArgument := Argument;
  Slot.Request.Buffer := Buffer;
  Slot.Request.Length := Length;
  Slot.Request.Status := StatusPending;
  Slot.Request.CompletionRoutine := Done;
  Slot.Request.CompletionContext := @Slot;
  Slot.InFlight := True;
  if SendRelayRequest(Port^.Relay, Slot.Request) <> StatusPending then
    Slot.InFlight := False;
end;

{ --- The port's events -------------------------------------------------- }

procedure PostEventRead(Slot: PSerialRelayRequest; Index: LongInt); forward;

procedure Publish(Port: PSerialRelayPort; const Event: TAbiDriverSerialEvent);
var
  Number: LongInt;
  Name: array[0..SerialRelayNameLength - 1] of Char;
  PreviousOwner: TLedgerOwner;
begin
  Port^.SerialKind := Event.SerialKind;
  Port^.Capabilities := Event.Capabilities or SerialCapabilityUsb;
  Port^.MaximumBaud := Event.MaximumBaud;
  CopyText(@Port^.ChipName[0], @Event.Name[0], SizeOf(Port^.ChipName));
  Port^.ChipName[High(Port^.ChipName)] := #0;
  if Port^.Published then
    Exit;
  { /dev/serialN: the first number no port has. }
  for Number := 1 to MaximumPortNumber do
  begin
    CopyText(@Name[0], 'serial', SerialRelayNameLength);
    AppendDecimalText(@Name[0], SerialRelayNameLength, Number);
    if FindDevice(@Name[0]) = nil then
      Break;
  end;
  CopyText(@Port^.Name[0], @Name[0], SerialRelayNameLength);
  { The device may outlive the node (a program keeps it open). }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Port^.Device := CreateSerialRelayDevice(Port, @Port^.Name[0]);
  LeaveLedgerOwner(PreviousOwner);
  Port^.Published := Port^.Device <> nil;
end;

procedure TakeStatus(Port: PSerialRelayPort; const Event: TAbiDriverSerialEvent);
var
  Previous: TPriorityLevel;
begin
  Previous := LockSerialRelayPort(Port);
  Port^.ModemInputs := Event.ModemInputs and
    (SerialModemCts or SerialModemDsr or SerialModemRing or SerialModemCarrier);
  Port^.PendingErrors := Port^.PendingErrors or (Event.Errors and $1F);
  Port^.ChipTransmitterEmpty := Event.TransmitterEmpty <> 0;
  UnlockSerialRelayPort(Port, Previous);
end;

procedure EventDone(Request: PIoRequest);
var
  Slot: PSerialRelayRequest;
  Port: PSerialRelayPort;
  Index: LongInt;
begin
  Slot := PSerialRelayRequest(Request^.CompletionContext);
  Port := Slot^.Port;
  Slot^.InFlight := False;
  if Port^.Withdrawn then
    Exit;
  Index := (PtrUInt(Slot) - PtrUInt(@Port^.EventReads[0])) div SizeOf(TSerialRelayRequest);
  if (Request^.Status = ErrorNone) and (Request^.Information >= SizeOf(LongWord) * 2) and
     (Port^.EventBuffers[Index].Size >= SizeOf(TAbiDriverSerialEvent)) then
    case Port^.EventBuffers[Index].Kind of
      DriverSerialEventPublished: Publish(Port, Port^.EventBuffers[Index]);
      DriverSerialEventStatus: TakeStatus(Port, Port^.EventBuffers[Index]);
    end;
  if Request^.Status <> ErrorNoDevice then
    PostEventRead(Slot, Index);
end;

procedure PostEventRead(Slot: PSerialRelayRequest; Index: LongInt);
var
  Port: PSerialRelayPort;
begin
  Port := Slot^.Port;
  if Slot^.InFlight or Port^.Withdrawn or (Port^.Relay = nil) then
    Exit;
  FillMemory(@Port^.EventBuffers[Index], SizeOf(TAbiDriverSerialEvent), 0);
  Send(Port, Slot^, IoFunctionRead, DriverControlSerialEvent, 0, @Port^.EventBuffers[Index],
    SizeOf(TAbiDriverSerialEvent), @EventDone);
end;

{ --- Received bytes ------------------------------------------------------ }

procedure PostReceiveRead(Slot: PSerialRelayRequest); forward;

procedure ReceiveDone(Request: PIoRequest);
var
  Slot: PSerialRelayRequest;
  Port: PSerialRelayPort;
  Index: LongInt;
  Previous: TPriorityLevel;
  Put: LongWord;
  Count: LongWord;
begin
  Slot := PSerialRelayRequest(Request^.CompletionContext);
  Port := Slot^.Port;
  Slot^.InFlight := False;
  if Port^.Withdrawn then
    Exit;
  Index := (PtrUInt(Slot) - PtrUInt(@Port^.ReceiveReads[0])) div SizeOf(TSerialRelayRequest);
  if (Request^.Status = ErrorNone) and (Request^.Information > 0) then
  begin
    Count := LongWord(Request^.Information);
    if Count > SerialPieceBytes then
      Count := SerialPieceBytes;
    Previous := LockSerialRelayPort(Port);
    { Bytes nobody has the port open for are dropped, as a UART's are. }
    if Port^.IsOpenForData then
    begin
      Put := PutSerialBytes(Port^.Receive, @Port^.ReceiveBuffers[Index][0], Count);
      if Put < Count then
        Port^.PendingErrors := Port^.PendingErrors or SerialErrorBufferFull;
    end;
    UnlockSerialRelayPort(Port, Previous);
    RefreshSerialRelayEvents(Port);
  end;
  if Request^.Status <> ErrorNoDevice then
    PostReceiveRead(Slot);
end;

procedure PostReceiveRead(Slot: PSerialRelayRequest);
var
  Port: PSerialRelayPort;
  Index: LongInt;
  Previous: TPriorityLevel;
  HasRoom: Boolean;
begin
  Port := Slot^.Port;
  if Slot^.InFlight or Port^.Withdrawn or (Port^.Relay = nil) then
    Exit;
  Previous := LockSerialRelayPort(Port);
  HasRoom := SerialRingFree(Port^.Receive) >= SerialPieceBytes;
  if not HasRoom then
    Port^.ReadsStarved := True;
  UnlockSerialRelayPort(Port, Previous);
  if not HasRoom then
    Exit;
  Index := (PtrUInt(Slot) - PtrUInt(@Port^.ReceiveReads[0])) div SizeOf(TSerialRelayRequest);
  Send(Port, Slot^, IoFunctionRead, DriverControlSerialReceive, 0, @Port^.ReceiveBuffers[Index][0],
    SerialPieceBytes, @ReceiveDone);
end;

{ --- What the opener set ---------------------------------------------------- }

procedure ControlDone(Request: PIoRequest);
var
  Slot: PSerialRelayRequest;
  Port: PSerialRelayPort;
begin
  Slot := PSerialRelayRequest(Request^.CompletionContext);
  Port := Slot^.Port;
  Slot^.InFlight := False;
  if Port^.ControlCode = DriverControlSerialSettings then
  begin
    Port^.SettingsStatus := Request^.Status;
    SignalEvent(Port^.SettingsDone);
  end;
  WakeSerialRelay(Port);
end;

procedure TransmitDone(Request: PIoRequest);
var
  Slot: PSerialRelayRequest;
  Port: PSerialRelayPort;
begin
  Slot := PSerialRelayRequest(Request^.CompletionContext);
  Port := Slot^.Port;
  Slot^.InFlight := False;
  Port^.TransmitBytes := 0;
  if (Request^.Status <> ErrorNone) and (Request^.Status <> ErrorNoDevice) then
    Port^.PendingErrors := Port^.PendingErrors or SerialErrorOverrun;
  RefreshSerialRelayEvents(Port);
  WakeSerialRelay(Port);
end;

{ The next control request owed, False if none. Port's lock held. }
function NextOwedLocked(Port: PSerialRelayPort; out Code, Argument: QWord): Boolean;
var
  Lines: QWord;
begin
  Result := True;
  if Port^.OpenOwed then
  begin
    Port^.OpenOwed := False;
    Code := DriverControlSerialOpen;
    Argument := Ord(Port^.IsOpenForData);
    Port^.ChipOpen := Port^.IsOpenForData;
  end
  else if not Port^.ChipOpen then
    Result := False
  else if Port^.SettingsOwed then
  begin
    Port^.SettingsOwed := False;
    Code := DriverControlSerialSettings;
    Argument := EncodeSerialSettings(Port^.Settings);
  end
  else if Port^.ModemOwed then
  begin
    Port^.ModemOwed := False;
    Lines := 0;
    if Port^.WantDtr then
      Lines := Lines or SerialModemDtr;
    if Port^.WantRts then
      Lines := Lines or SerialModemRts;
    Code := DriverControlSerialModemLines;
    Argument := Lines;
  end
  else if Port^.BreakOwed then
  begin
    Port^.BreakOwed := False;
    Code := DriverControlSerialBreak;
    Argument := Ord(Port^.BreakOn);
  end
  else if Port^.PurgeOwed <> 0 then
  begin
    Code := DriverControlSerialPurge;
    Argument := Port^.PurgeOwed;
    Port^.PurgeOwed := 0;
  end
  else
    Result := False;
end;

{ The bytes a piece takes: about a tenth of a second at the line's
  speed (ten bits a byte), at least 64, at most a pool slot. }
function PieceBytes(Port: PSerialRelayPort): LongWord;
begin
  Result := Port^.Settings.BaudRate div 100;
  if Result < 64 then
    Result := 64;
  if Result > SerialPieceBytes then
    Result := SerialPieceBytes;
end;

procedure ServePort(Port: PSerialRelayPort);
var
  Previous: TPriorityLevel;
  Code, Argument: QWord;
  Owed: Boolean;
  Count: LongWord;
  Index: LongInt;
  Starved: Boolean;
begin
  if Port^.Withdrawn or (Port^.Relay = nil) then
    Exit;
  Previous := LockSerialRelayPort(Port);
  Starved := Port^.ReadsStarved and (SerialRingFree(Port^.Receive) >= SerialPieceBytes);
  if Starved then
    Port^.ReadsStarved := False;
  Owed := False;
  if not Port^.ControlRequest.InFlight then
    Owed := NextOwedLocked(Port, Code, Argument);
  Count := 0;
  if not Port^.TransmitRequest.InFlight and Port^.ChipOpen and Port^.IsOpenForData then
  begin
    Count := TakeSerialBytes(Port^.Transmit, @Port^.TransmitBuffer[0], PieceBytes(Port));
    Port^.TransmitBytes := Count;
    if Count > 0 then
      Port^.TransmitRequest.InFlight := True;
  end;
  UnlockSerialRelayPort(Port, Previous);
  if Starved then
    for Index := 0 to SerialReceiveReads - 1 do
      PostReceiveRead(@Port^.ReceiveReads[Index]);
  if Owed then
  begin
    Port^.ControlCode := Code;
    Send(Port, Port^.ControlRequest, IoFunctionControl, Code, Argument, nil, 0, @ControlDone);
    { Refused at once (the instance ended): answered as done. }
    if not Port^.ControlRequest.InFlight and (Code = DriverControlSerialSettings) then
    begin
      Port^.SettingsStatus := ErrorNoDevice;
      SignalEvent(Port^.SettingsDone);
    end;
  end;
  if Count > 0 then
  begin
    Send(Port, Port^.TransmitRequest, IoFunctionWrite, DriverControlSerialTransmit, 0, @Port^.TransmitBuffer[0],
      Count, @TransmitDone);
    if not Port^.TransmitRequest.InFlight then
      Port^.TransmitBytes := 0;
    RefreshSerialRelayEvents(Port);
  end;
end;

procedure ServeSerialClass(Relay: PRelay);
var
  Port: PSerialRelayPort;
begin
  Port := PortOf(Relay);
  if Port <> nil then
    ServePort(Port);
end;

procedure SerialInstanceRunning(Relay: PRelay);
var
  Port: PSerialRelayPort;
  Index: LongInt;
  Previous: TPriorityLevel;
begin
  Port := PortOf(Relay);
  if (Port = nil) or Port^.Withdrawn then
    Exit;
  Previous := LockSerialRelayPort(Port);
  Inc(Port^.Generation);
  if Port^.Generation > 1 then
    { The last instance's bytes are gone. }
    Port^.PendingErrors := Port^.PendingErrors or SerialErrorOverrun;
  { What the opener had, for the new instance. }
  Port^.ChipOpen := False;
  Port^.OpenOwed := Port^.IsOpenForData;
  Port^.SettingsOwed := Port^.IsOpenForData;
  Port^.ModemOwed := Port^.IsOpenForData;
  Port^.BreakOwed := Port^.BreakOn;
  Port^.ReadsStarved := False;
  UnlockSerialRelayPort(Port, Previous);
  { Reads posted before stay posted (sent again to this instance). }
  for Index := 0 to SerialEventReads - 1 do
    PostEventRead(@Port^.EventReads[Index], Index);
  for Index := 0 to SerialReceiveReads - 1 do
    PostReceiveRead(@Port^.ReceiveReads[Index]);
  WakeSerialRelay(Port);
end;

procedure WithdrawSerialClass(Relay: PRelay);
var
  Port: PSerialRelayPort;
begin
  Port := PortOf(Relay);
  if (Port = nil) or Port^.Withdrawn then
    Exit;
  Port^.Withdrawn := True;
  Port^.Relay := nil;
  Relay^.ClassPart := nil;
  { Waiting programs wake to ErrorNoDevice; a settings wait too. }
  Port^.SettingsStatus := ErrorNoDevice;
  SignalEvent(Port^.SettingsDone);
  RefreshSerialRelayEvents(Port);
  if Port^.Device <> nil then
    UnlistDevice(Port^.Device);
  SetKernelMemoryOwner(Port, LedgerOwnerKernel);
  ReleaseWithdrawnSerialPort(Port);
end;

end.
