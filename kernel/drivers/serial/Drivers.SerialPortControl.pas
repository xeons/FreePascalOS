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
  The control requests of a serial port (ControlSerial*, and
  ControlSetNonBlocking; Abi.SerialPorts.inc says what each does). An
  open that only asks may use the four that read what the port is and
  has; the rest need the data open.
}
unit Drivers.SerialPortControl;

{$mode objfpc}

interface

uses
  Io.Manager;

function ControlSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;

{ ControlSerialGetInformation's answer for a port. }
function SerialPortInformation(Device: PDeviceObject): LongWord;

implementation

uses
  Abi.SystemCalls,
  SerialLineSettings,
  Drivers.SerialRing,
  Drivers.SerialHardware,
  Drivers.SerialPortState,
  Drivers.SerialPortRequests,
  Drivers.SerialPortOpens;

function SerialPortInformation(Device: PDeviceObject): LongWord;
var
  Port: PSerialPort;
  Capabilities: LongWord;
begin
  Port := PSerialPort(Device^.Extension);
  Capabilities := SerialCapabilityLoopback;
  if Port^.Hardware.IsPortIo then
    Capabilities := Capabilities or SerialCapabilityPortIo;
  if Port^.IsInterruptDriven then
    Capabilities := Capabilities or SerialCapabilityInterrupts;
  if SerialHardwareCanSetSpeed(Port^.Hardware) then
    Capabilities := Capabilities or SerialCapabilitySetSpeed;
  if SerialHardwareHasModemLines(Port^.Hardware) then
    Capabilities := Capabilities or SerialCapabilityModemLines or SerialCapabilityFlowControl
  else
    Capabilities := Capabilities and not LongWord(SerialCapabilityLoopback);
  Result := (Port^.Hardware.ReportedKind and $FF) or (Capabilities shl 8);
end;

function ModemStatus(var Port: TSerialPort): LongWord;
var
  WereEnabled: Boolean;
begin
  WereEnabled := LockSerialPort(Port);
  Port.ModemInputs := ReadSerialModemInputs(Port.Hardware);
  Result := Port.ModemInputs or SerialModemOutputs(Port.Hardware);
  UnlockSerialPort(Port, WereEnabled);
end;

function SetSettings(var Port: TSerialPort; Value: QWord): LongInt;
var
  Settings: TSerialLineSettings;
  WereEnabled: Boolean;
  FlowWasOn: Boolean;
begin
  if not DecodeSerialSettings(Value, Settings) then
    Exit(ErrorInvalidArgument);
  if not SerialHardwareCanSetSpeed(Port.Hardware) and (Settings.BaudRate <> Port.Settings.BaudRate) then
    Exit(ErrorUnsupported);
  if (Settings.FlowControl <> SerialFlowNone) and not SerialHardwareHasModemLines(Port.Hardware) then
    Exit(ErrorUnsupported);
  WereEnabled := LockSerialPort(Port);
  Result := ApplySerialSettings(Port.Hardware, Settings);
  if Result = ErrorNone then
  begin
    FlowWasOn := Port.Settings.FlowControl = SerialFlowRtsCts;
    Port.Settings := Settings;
    Port.UartWatchesCts := SetSerialHardwareFlowControl(Port.Hardware, Settings.FlowControl = SerialFlowRtsCts) and
      (Settings.FlowControl = SerialFlowRtsCts);
    if FlowWasOn and (Settings.FlowControl <> SerialFlowRtsCts) then
      Port.ReceivePaused := False;
    ApplyModemOutputsLocked(Port);
    Port.ModemInputs := ReadSerialModemInputs(Port.Hardware);
    StartTransmitterLocked(Port);
  end;
  UnlockSerialPort(Port, WereEnabled);
  RefreshSerialPortEvents(Port);
end;

function SetModemLines(var Port: TSerialPort; Argument: QWord): LongInt;
var
  Change, Values: LongWord;
  WereEnabled: Boolean;
begin
  Change := LongWord(Argument shr 8) and (SerialModemDtr or SerialModemRts);
  Values := LongWord(Argument) and (SerialModemDtr or SerialModemRts);
  if not SerialHardwareHasModemLines(Port.Hardware) then
    Exit(ErrorUnsupported);
  if ((Change and SerialModemRts) <> 0) and (Port.Settings.FlowControl = SerialFlowRtsCts) then
    Exit(ErrorBusy);
  WereEnabled := LockSerialPort(Port);
  if (Change and SerialModemDtr) <> 0 then
    Port.WantDtr := (Values and SerialModemDtr) <> 0;
  if (Change and SerialModemRts) <> 0 then
    Port.WantRts := (Values and SerialModemRts) <> 0;
  ApplyModemOutputsLocked(Port);
  UnlockSerialPort(Port, WereEnabled);
  Result := ErrorNone;
end;

function SetBreak(var Port: TSerialPort; Enabled: Boolean): LongInt;
var
  WereEnabled: Boolean;
begin
  if Port.Hardware.IsSbsaSubset then
    Exit(ErrorUnsupported);
  WereEnabled := LockSerialPort(Port);
  Port.IsBreakOn := Enabled;
  SetSerialBreak(Port.Hardware, Enabled);
  UnlockSerialPort(Port, WereEnabled);
  Result := ErrorNone;
end;

function SetLoopback(var Port: TSerialPort; Enabled: Boolean): LongInt;
var
  WereEnabled: Boolean;
begin
  if not SerialHardwareHasModemLines(Port.Hardware) then
    Exit(ErrorUnsupported);
  WereEnabled := LockSerialPort(Port);
  Port.IsLoopbackOn := Enabled;
  SetSerialLoopback(Port.Hardware, Enabled);
  Port.ModemInputs := ReadSerialModemInputs(Port.Hardware);
  UnlockSerialPort(Port, WereEnabled);
  UpdateSerialPortPolling(Port);
  Result := ErrorNone;
end;

function Purge(var Port: TSerialPort; What: QWord): LongInt;
var
  Receive, Transmit: Boolean;
  WereEnabled: Boolean;
begin
  Receive := (What and SerialPurgeReceive) <> 0;
  Transmit := (What and SerialPurgeTransmit) <> 0;
  WereEnabled := LockSerialPort(Port);
  ClearSerialFifos(Port.Hardware, Receive, Transmit);
  if Receive then
  begin
    ClearSerialRing(Port.Receive);
    ResumeReceiveLocked(Port);
  end;
  if Transmit then
  begin
    ClearSerialRing(Port.Transmit);
    StartTransmitterLocked(Port);
  end;
  UnlockSerialPort(Port, WereEnabled);
  RefreshSerialPortEvents(Port);
  Result := ErrorNone;
end;

function QueueCounts(var Port: TSerialPort): QWord;
var
  WereEnabled: Boolean;
begin
  WereEnabled := LockSerialPort(Port);
  Result := QWord(SerialRingCount(Port.Receive)) or (QWord(SerialRingCount(Port.Transmit)) shl 32);
  UnlockSerialPort(Port, WereEnabled);
end;

function TakeErrors(var Port: TSerialPort): LongWord;
var
  WereEnabled: Boolean;
begin
  WereEnabled := LockSerialPort(Port);
  Result := Port.PendingErrors;
  Port.PendingErrors := 0;
  UnlockSerialPort(Port, WereEnabled);
end;

function ClampedTimeout(Milliseconds: QWord): LongWord;
begin
  if Milliseconds >= SerialTimeoutInfinite then
    Result := SerialTimeoutInfinite
  else
    Result := LongWord(Milliseconds);
end;

{ The requests an open that only asks may make. }
function ControlForAnyOpen(Device: PDeviceObject; var Request: TIoRequest; out Handled: Boolean): LongInt;
var
  Port: PSerialPort;
begin
  Port := PSerialPort(Device^.Extension);
  Handled := True;
  Result := ErrorNone;
  case Request.ControlCode of
    ControlSerialGetInformation:
      Request.Information := SerialPortInformation(Device);
    ControlSerialGetAddress:
      Request.Information := Int64(Port^.Hardware.PhysicalAddress);
    ControlSerialGetSettings:
      Request.Information := Int64(EncodeSerialSettings(Port^.Settings));
    ControlSerialGetModemStatus:
      Request.Information := ModemStatus(Port^);
  else
    Handled := False;
  end;
end;

function ControlSerialPort(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Port: PSerialPort;
  Open: PSerialOpen;
  Handled: Boolean;
begin
  Port := PSerialPort(Device^.Extension);
  Open := PSerialOpen(Request.OpenFile^.Context);
  Request.Information := 0;
  Result := ControlForAnyOpen(Device, Request, Handled);
  if Handled then
    Exit;
  if (Open = nil) or not Open^.IsForData then
    Exit(ErrorAccessDenied);
  { Its driver stopped (docs/architecture/stop-and-start.md): the UART
    cannot be changed until it starts again. }
  if Port^.IsStopped and (Request.ControlCode <> ControlSetNonBlocking) and
     (Request.ControlCode <> ControlSerialGetQueueCounts) and (Request.ControlCode <> ControlSerialSetTimeouts) and
     (Request.ControlCode <> ControlSerialGetTimeouts) and (Request.ControlCode <> ControlSerialTakeErrors) then
    Exit(ErrorBusy);
  case Request.ControlCode of
    ControlSetNonBlocking:
      Open^.NonBlocking := Request.ControlArgument <> 0;
    ControlSerialSetSettings:
      Result := SetSettings(Port^, Request.ControlArgument);
    ControlSerialSetModemLines:
      Result := SetModemLines(Port^, Request.ControlArgument);
    ControlSerialSetBreak:
      Result := SetBreak(Port^, Request.ControlArgument <> 0);
    ControlSerialPurge:
      Result := Purge(Port^, Request.ControlArgument);
    ControlSerialDrain:
      Result := DrainSerialPort(Port^, Request.ControlArgument);
    ControlSerialGetQueueCounts:
      Request.Information := Int64(QueueCounts(Port^));
    ControlSerialSetTimeouts:
      begin
        Open^.ReadTimeout := ClampedTimeout(Request.ControlArgument and $FFFFFFFF);
        Open^.WriteTimeout := ClampedTimeout(Request.ControlArgument shr 32);
      end;
    ControlSerialGetTimeouts:
      Request.Information := Int64(QWord(Open^.ReadTimeout) or (QWord(Open^.WriteTimeout) shl 32));
    ControlSerialTakeErrors:
      Request.Information := TakeErrors(Port^);
    ControlSerialSetLoopback:
      Result := SetLoopback(Port^, Request.ControlArgument <> 0);
  else
    Result := ErrorUnsupported;
  end;
end;

end.
