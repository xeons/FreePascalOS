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
  /dev/serialN of a serial port a user-mode driver publishes
  (Relay.SerialClass): the serial port ABI as the kernel's own ports
  have it (Abi.SerialPorts.inc, Drivers.SerialPortRequests and
  Drivers.SerialPortControl), on the port's rings.

  Every request runs in the caller's thread and waits there, alertably.
  One open takes the port for data (ErrorBusy for a second); an open
  with neither OpenRead nor OpenWrite only asks. Settings are answered
  by the driver (ControlSerialSetSettings waits for it, at most
  SerialSettingsWaitMilliseconds): ErrorUnsupported for what the chip
  cannot do, the port's settings unchanged then. Modem outputs, break
  and purges are noted and sent in order. ControlSerialDrain waits for
  the transmit ring to empty and the last piece to be taken by the
  driver, then (where the chip says) for its transmitter. Loopback is
  ErrorUnsupported. Once the device went, everything but closing fails
  ErrorNoDevice; after a restart of the driver, the next read or write
  of an open from before fails ErrorIo once (bytes were lost).
}
unit Relay.SerialPortFiles;

{$mode objfpc}

interface

uses
  Io.Manager,
  Relay.SerialState;

function CreateSerialRelayDevice(Port: PSerialRelayPort; Name: PChar): PDeviceObject;
{ The device went: the record is freed now if nothing has it open,
  else at the last close. }
procedure ReleaseWithdrawnSerialPort(Port: PSerialRelayPort);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.Clock,
  SerialLineSettings,
  Drivers.SerialRing,
  Drivers.SerialPortRequests;

const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }
  MaximumCloseDrainMilliseconds = 2000;

var
  SerialRelayDriver: PDriverObject = nil;

function PortOf(Device: PDeviceObject): PSerialRelayPort;
begin
  Result := PSerialRelayPort(Device^.Extension);
end;

function OpenOf(var Request: TIoRequest): PSerialRelayOpen;
begin
  Result := PSerialRelayOpen(Request.OpenFile^.Context);
end;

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

{ ErrorNoDevice once gone, ErrorIo once after a restart. }
function CheckOpen(Port: PSerialRelayPort; Open: PSerialRelayOpen): LongInt;
begin
  if Port^.Withdrawn then
    Exit(ErrorNoDevice);
  if Open^.Generation <> Port^.Generation then
  begin
    Open^.Generation := Port^.Generation;
    Exit(ErrorIo);
  end;
  Result := ErrorNone;
end;

function DrainPort(Port: PSerialRelayPort; Milliseconds: QWord): LongInt;
var
  Start: QWord;
  Timeout: LongWord;
  Previous: TPriorityLevel;
  Idle: Boolean;
begin
  Start := UptimeMilliseconds;
  if Milliseconds >= SerialTimeoutInfinite then
    Timeout := SerialTimeoutInfinite
  else
    Timeout := LongWord(Milliseconds);
  repeat
    Result := WaitForSerialEvent(Port^.TransmitEmpty, RemainingMilliseconds(Timeout, Start));
    if Result <> ErrorNone then
      Exit;
    if Port^.Withdrawn then
      Exit(ErrorNoDevice);
    Previous := LockSerialRelayPort(Port);
    Idle := SerialRelayTransmitIsIdle(Port);
    UnlockSerialRelayPort(Port, Previous);
  until Idle;
  Result := ErrorNone;
end;

function OpenPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialRelayPort;
  Open: PSerialRelayOpen;
  Previous: TPriorityLevel;
  Taken: Boolean;
begin
  Port := PortOf(Device);
  if Port^.Withdrawn then
    Exit(ErrorNoDevice);
  Open := PSerialRelayOpen(AllocateZeroedKernelMemory(SizeOf(TSerialRelayOpen)));
  if Open = nil then
    Exit(ErrorOutOfMemory);
  Open^.IsForData := (Request.OpenFlags and (OpenRead or OpenWrite)) <> 0;
  Open^.ReadTimeout := SerialTimeoutInfinite;
  Open^.WriteTimeout := SerialTimeoutInfinite;
  Open^.Generation := Port^.Generation;
  Previous := LockSerialRelayPort(Port);
  Taken := True;
  if Open^.IsForData then
  begin
    Taken := not Port^.IsOpenForData;
    if Taken then
    begin
      Port^.IsOpenForData := True;
      ClearSerialRing(Port^.Receive);
      ClearSerialRing(Port^.Transmit);
      Port^.PendingErrors := 0;
      Port^.WantDtr := True;
      Port^.WantRts := True;
      Port^.BreakOn := False;
      Port^.OpenOwed := True;
      Port^.SettingsOwed := True;
      Port^.ModemOwed := True;
      Port^.PurgeOwed := SerialPurgeReceive or SerialPurgeTransmit;
    end;
  end;
  if Taken then
    Inc(Port^.OpenCount);
  UnlockSerialRelayPort(Port, Previous);
  if not Taken then
  begin
    FreeKernelMemory(Open);
    Exit(ErrorBusy);
  end;
  Request.OpenFile^.Context := Open;
  RefreshSerialRelayEvents(Port);
  WakeSerialRelay(Port);
  Result := ErrorNone;
end;

procedure FreePortIfDone(Port: PSerialRelayPort);
var
  Previous: TPriorityLevel;
  Free: Boolean;
begin
  Previous := LockSerialRelayPort(Port);
  Free := Port^.Withdrawn and (Port^.OpenCount = 0) and not Port^.Freed;
  if Free then
    Port^.Freed := True;
  UnlockSerialRelayPort(Port, Previous);
  if Free then
  begin
    if Port^.Device <> nil then
    begin
      Port^.Device^.Extension := nil;
      Port^.Device^.ReadyEvent := nil;
      Port^.Device^.WritableEvent := nil;
    end;
    FreeKernelMemory(Port);
  end;
end;

function ClosePort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialRelayPort;
  Open: PSerialRelayOpen;
  Previous: TPriorityLevel;
  Milliseconds: QWord;
begin
  Port := PortOf(Device);
  Open := OpenOf(Request);
  Result := ErrorNone;
  if (Open = nil) or (Port = nil) then
    Exit;
  if Open^.IsForData then
  begin
    if not Port^.Withdrawn then
    begin
      { What was written goes out first, for as long as the ring takes. }
      Milliseconds := QWord(SerialTransmitRingCapacity) * 10 * 1000 div Port^.Settings.BaudRate + 100;
      if Milliseconds > MaximumCloseDrainMilliseconds then
        Milliseconds := MaximumCloseDrainMilliseconds;
      DrainPort(Port, Milliseconds);
    end;
    Previous := LockSerialRelayPort(Port);
    Port^.IsOpenForData := False;
    Port^.OpenOwed := True;
    Port^.BreakOn := False;
    ClearSerialRing(Port^.Receive);
    ClearSerialRing(Port^.Transmit);
    UnlockSerialRelayPort(Port, Previous);
    RefreshSerialRelayEvents(Port);
    WakeSerialRelay(Port);
  end;
  FreeKernelMemory(Open);
  Request.OpenFile^.Context := nil;
  Previous := LockSerialRelayPort(Port);
  if Port^.OpenCount > 0 then
    Dec(Port^.OpenCount);
  UnlockSerialRelayPort(Port, Previous);
  FreePortIfDone(Port);
end;

function ReadPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialRelayPort;
  Open: PSerialRelayOpen;
  Wanted, Taken: LongWord;
  Start: QWord;
  Previous: TPriorityLevel;
  Starved: Boolean;
begin
  Port := PortOf(Device);
  Open := OpenOf(Request);
  Request.Information := 0;
  if (Open = nil) or not Open^.IsForData then
    Exit(ErrorAccessDenied);
  Result := CheckOpen(Port, Open);
  if Result <> ErrorNone then
    Exit;
  if Request.Length = 0 then
    Exit(ErrorNone);
  if Request.Length > SerialReceiveRingCapacity then
    Wanted := SerialReceiveRingCapacity
  else
    Wanted := LongWord(Request.Length);
  Start := UptimeMilliseconds;
  repeat
    Previous := LockSerialRelayPort(Port);
    Taken := TakeSerialBytes(Port^.Receive, PByte(Request.Buffer), Wanted);
    Starved := Port^.ReadsStarved and (Taken > 0);
    UnlockSerialRelayPort(Port, Previous);
    if Taken > 0 then
    begin
      RefreshSerialRelayEvents(Port);
      { Room again: the worker posts the reads it held back. }
      if Starved then
        WakeSerialRelay(Port);
      Request.Information := Taken;
      Exit(ErrorNone);
    end;
    if Port^.Withdrawn then
      Exit(ErrorNoDevice);
    if Open^.NonBlocking then
      Exit(ErrorWouldBlock);
    Result := WaitForSerialEvent(Port^.Readable, RemainingMilliseconds(Open^.ReadTimeout, Start));
    if Result <> ErrorNone then
      Exit;
  until False;
end;

function WritePort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialRelayPort;
  Open: PSerialRelayOpen;
  Source: PByte;
  Left: QWord;
  Piece, Put: LongWord;
  Start: QWord;
  Previous: TPriorityLevel;
begin
  Port := PortOf(Device);
  Open := OpenOf(Request);
  Request.Information := 0;
  if (Open = nil) or not Open^.IsForData then
    Exit(ErrorAccessDenied);
  Result := CheckOpen(Port, Open);
  if Result <> ErrorNone then
    Exit;
  Source := PByte(Request.Buffer);
  Left := Request.Length;
  Start := UptimeMilliseconds;
  while Left > 0 do
  begin
    if Port^.Withdrawn then
    begin
      Result := ErrorNoDevice;
      Break;
    end;
    if Left > SerialTransmitRingCapacity then
      Piece := SerialTransmitRingCapacity
    else
      Piece := LongWord(Left);
    Previous := LockSerialRelayPort(Port);
    Put := PutSerialBytes(Port^.Transmit, Source, Piece);
    UnlockSerialRelayPort(Port, Previous);
    Inc(Source, Put);
    Dec(Left, Put);
    Request.Information := Request.Information + Put;
    if Put > 0 then
    begin
      RefreshSerialRelayEvents(Port);
      WakeSerialRelay(Port);
    end;
    if Left = 0 then
      Break;
    if Open^.NonBlocking then
      Result := ErrorWouldBlock
    else
      Result := WaitForSerialEvent(Port^.Writable, RemainingMilliseconds(Open^.WriteTimeout, Start));
    if Result <> ErrorNone then
      Break;
  end;
  if Request.Information > 0 then
    Result := ErrorNone;
end;

function Information(Port: PSerialRelayPort): LongWord;
begin
  Result := (Port^.SerialKind and $FF) or ((Port^.Capabilities and not LongWord(SerialCapabilityLoopback)) shl 8);
end;

function ModemStatus(Port: PSerialRelayPort): LongWord;
begin
  Result := Port^.ModemInputs;
  if Port^.IsOpenForData then
  begin
    if Port^.WantDtr then
      Result := Result or SerialModemDtr;
    if Port^.WantRts then
      Result := Result or SerialModemRts;
  end;
end;

function SetSettings(Port: PSerialRelayPort; Value: QWord): LongInt;
var
  Settings, Before: TSerialLineSettings;
  Previous: TPriorityLevel;
begin
  if not DecodeSerialSettings(Value, Settings) then
    Exit(ErrorInvalidArgument);
  if (Port^.MaximumBaud <> 0) and (Settings.BaudRate > Port^.MaximumBaud) then
    Exit(ErrorUnsupported);
  Previous := LockSerialRelayPort(Port);
  Before := Port^.Settings;
  Port^.Settings := Settings;
  Port^.SettingsOwed := True;
  Port^.SettingsStatus := StatusPending;
  UnlockSerialRelayPort(Port, Previous);
  ResetEvent(Port^.SettingsDone);
  WakeSerialRelay(Port);
  Result := WaitForSerialEvent(Port^.SettingsDone, SerialSettingsWaitMilliseconds);
  if Result = ErrorNone then
    Result := Port^.SettingsStatus;
  if Result = StatusPending then
    Result := ErrorTimedOut;
  if (Result <> ErrorNone) and not Port^.Withdrawn then
  begin
    Previous := LockSerialRelayPort(Port);
    Port^.Settings := Before;
    { The chip may have taken part of it: what it had goes again. }
    if Result <> ErrorUnsupported then
      Port^.SettingsOwed := True;
    UnlockSerialRelayPort(Port, Previous);
    WakeSerialRelay(Port);
  end;
end;

function SetModemLines(Port: PSerialRelayPort; Argument: QWord): LongInt;
var
  Change, Values: LongWord;
  Previous: TPriorityLevel;
begin
  Change := LongWord(Argument shr 8) and (SerialModemDtr or SerialModemRts);
  Values := LongWord(Argument) and (SerialModemDtr or SerialModemRts);
  if (Port^.Capabilities and SerialCapabilityModemLines) = 0 then
    Exit(ErrorUnsupported);
  if ((Change and SerialModemRts) <> 0) and (Port^.Settings.FlowControl = SerialFlowRtsCts) then
    Exit(ErrorBusy);
  Previous := LockSerialRelayPort(Port);
  if (Change and SerialModemDtr) <> 0 then
    Port^.WantDtr := (Values and SerialModemDtr) <> 0;
  if (Change and SerialModemRts) <> 0 then
    Port^.WantRts := (Values and SerialModemRts) <> 0;
  Port^.ModemOwed := True;
  UnlockSerialRelayPort(Port, Previous);
  WakeSerialRelay(Port);
  Result := ErrorNone;
end;

function SetBreak(Port: PSerialRelayPort; Enabled: Boolean): LongInt;
var
  Previous: TPriorityLevel;
begin
  Previous := LockSerialRelayPort(Port);
  Port^.BreakOn := Enabled;
  Port^.BreakOwed := True;
  UnlockSerialRelayPort(Port, Previous);
  WakeSerialRelay(Port);
  Result := ErrorNone;
end;

function Purge(Port: PSerialRelayPort; What: QWord): LongInt;
var
  Previous: TPriorityLevel;
begin
  Previous := LockSerialRelayPort(Port);
  if (What and SerialPurgeReceive) <> 0 then
    ClearSerialRing(Port^.Receive);
  if (What and SerialPurgeTransmit) <> 0 then
    ClearSerialRing(Port^.Transmit);
  Port^.PurgeOwed := Port^.PurgeOwed or LongWord(What and (SerialPurgeReceive or SerialPurgeTransmit));
  UnlockSerialRelayPort(Port, Previous);
  RefreshSerialRelayEvents(Port);
  WakeSerialRelay(Port);
  Result := ErrorNone;
end;

function ClampedTimeout(Milliseconds: QWord): LongWord;
begin
  if Milliseconds >= SerialTimeoutInfinite then
    Result := SerialTimeoutInfinite
  else
    Result := LongWord(Milliseconds);
end;

function ControlPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialRelayPort;
  Open: PSerialRelayOpen;
  Previous: TPriorityLevel;
begin
  Port := PortOf(Device);
  Open := OpenOf(Request);
  Request.Information := 0;
  if Port^.Withdrawn then
    Exit(ErrorNoDevice);
  Result := ErrorNone;
  case Request.ControlCode of
    ControlSerialGetInformation:
      begin
        Request.Information := Information(Port);
        Exit;
      end;
    ControlSerialGetAddress:
      begin
        Request.Information := Int64(Port^.NodeId);
        Exit;
      end;
    ControlSerialGetSettings:
      begin
        Request.Information := Int64(EncodeSerialSettings(Port^.Settings));
        Exit;
      end;
    ControlSerialGetModemStatus:
      begin
        Request.Information := ModemStatus(Port);
        Exit;
      end;
  end;
  if (Open = nil) or not Open^.IsForData then
    Exit(ErrorAccessDenied);
  case Request.ControlCode of
    ControlSetNonBlocking:
      Open^.NonBlocking := Request.ControlArgument <> 0;
    ControlSerialSetSettings:
      Result := SetSettings(Port, Request.ControlArgument);
    ControlSerialSetModemLines:
      Result := SetModemLines(Port, Request.ControlArgument);
    ControlSerialSetBreak:
      Result := SetBreak(Port, Request.ControlArgument <> 0);
    ControlSerialPurge:
      Result := Purge(Port, Request.ControlArgument);
    ControlSerialDrain:
      Result := DrainPort(Port, Request.ControlArgument);
    ControlSerialGetQueueCounts:
      begin
        Previous := LockSerialRelayPort(Port);
        Request.Information := Int64(QWord(SerialRingCount(Port^.Receive)) or
          (QWord(SerialRingCount(Port^.Transmit) + Port^.TransmitBytes) shl 32));
        UnlockSerialRelayPort(Port, Previous);
      end;
    ControlSerialSetTimeouts:
      begin
        Open^.ReadTimeout := ClampedTimeout(Request.ControlArgument and $FFFFFFFF);
        Open^.WriteTimeout := ClampedTimeout(Request.ControlArgument shr 32);
      end;
    ControlSerialGetTimeouts:
      Request.Information := Int64(QWord(Open^.ReadTimeout) or (QWord(Open^.WriteTimeout) shl 32));
    ControlSerialTakeErrors:
      begin
        Previous := LockSerialRelayPort(Port);
        Request.Information := Port^.PendingErrors;
        Port^.PendingErrors := 0;
        UnlockSerialRelayPort(Port, Previous);
      end;
  else
    Result := ErrorUnsupported;
  end;
end;

{ A device file of a port whose record was freed (gone, closed by all):
  only closing works. }
function DispatchOpen(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if PortOf(Device) = nil then
    Exit(ErrorNoDevice);
  Result := OpenPort(Device, Request);
end;

function DispatchClose(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Result := ClosePort(Device, Request);
end;

function DispatchRead(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if PortOf(Device) = nil then
    Exit(ErrorNoDevice);
  Result := ReadPort(Device, Request);
end;

function DispatchWrite(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if PortOf(Device) = nil then
    Exit(ErrorNoDevice);
  Result := WritePort(Device, Request);
end;

function DispatchControl(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if PortOf(Device) = nil then
    Exit(ErrorNoDevice);
  Result := ControlPort(Device, Request);
end;

function CreateSerialRelayDevice(Port: PSerialRelayPort; Name: PChar): PDeviceObject;
var
  Dispatch: TDispatchTable;
begin
  if SerialRelayDriver = nil then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionOpen] := @DispatchOpen;
    Dispatch[IoFunctionClose] := @DispatchClose;
    Dispatch[IoFunctionRead] := @DispatchRead;
    Dispatch[IoFunctionWrite] := @DispatchWrite;
    Dispatch[IoFunctionControl] := @DispatchControl;
    SerialRelayDriver := CreateDriver('usbserial', Dispatch);
    if SerialRelayDriver = nil then
      Exit(nil);
  end;
  Result := CreateDevice(SerialRelayDriver, Name, DeviceKindCharacter, EveryoneReadWrite, 0);
  if Result = nil then
    Exit;
  Result^.Extension := Port;
  Result^.ReadyEvent := @Port^.Readable;
  Result^.WritableEvent := @Port^.Writable;
end;

procedure ReleaseWithdrawnSerialPort(Port: PSerialRelayPort);
begin
  FreePortIfDone(Port);
end;

end.
