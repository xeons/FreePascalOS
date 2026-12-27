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
  A serial port published by a user-mode driver (a USB serial adapter:
  the usb-serial package), as the relay keeps it (Relay.SerialClass)
  and programs reach it (/dev/serialN, Relay.SerialPortFiles).

  The kernel keeps the bytes: received ones in Receive until a program
  reads them, written ones in Transmit until the relay's worker hands
  them to the driver, a piece at a time. What the opener sets (line
  settings, DTR and RTS, break, purges) is noted here and sent by the
  worker as the class's requests, one at a time; a new driver instance
  gets it all again. Lock guards the rings and the fields the
  completion routines and the program's thread share; it is never held
  while waiting.

  The record belongs to the relay while its device is there; once the
  device went (Withdrawn) it is the kernel's and is freed when the last
  open of its device file closes.
}
unit Relay.SerialState;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Events,
  Io.Manager,
  SerialLineSettings,
  Drivers.SerialRing,
  Relay.Types;

const
  SerialRelayNameLength = 16;
  { The receive reads kept posted, and what each moves (a pool slot). }
  SerialReceiveReads = 2;
  SerialEventReads = 2;
  SerialPieceBytes = 4096;
  { How long a program's ControlSerialSetSettings waits for the driver. }
  SerialSettingsWaitMilliseconds = 3000;

type
  PSerialRelayPort = ^TSerialRelayPort;

  PSerialRelayRequest = ^TSerialRelayRequest;
  TSerialRelayRequest = record
    Request: TIoRequest;
    InFlight: Boolean;
    Port: PSerialRelayPort;
  end;

  TSerialRelayPort = record
    { nil once the device went. }
    Relay: PRelay;
    Lock: TSpinLock;
    Device: PDeviceObject;
    Name: array[0..SerialRelayNameLength - 1] of Char;
    Published: Boolean;
    Withdrawn: Boolean;
    { Freed by whoever saw it gone and unopened first. }
    Freed: Boolean;
    { What the driver said the port is. }
    SerialKind: LongWord;
    Capabilities: LongWord;
    MaximumBaud: LongWord;
    ChipName: array[0..31] of Char;
    NodeId: QWord;
    Receive: TSerialRing;
    Transmit: TSerialRing;
    Readable: TEvent;
    Writable: TEvent;
    TransmitEmpty: TEvent;
    { Signaled when the driver answered the settings last sent. }
    SettingsDone: TEvent;
    Settings: TSerialLineSettings;
    SettingsOwed: Boolean;
    SettingsStatus: LongInt;
    WantDtr: Boolean;
    WantRts: Boolean;
    ModemOwed: Boolean;
    BreakOn: Boolean;
    BreakOwed: Boolean;
    PurgeOwed: LongWord;
    IsOpenForData: Boolean;
    { The chip enabled (DriverControlSerialOpen 1 sent) or not. }
    ChipOpen: Boolean;
    OpenOwed: Boolean;
    ModemInputs: LongWord;
    PendingErrors: LongWord;
    ChipTransmitterEmpty: Boolean;
    { Goes up at every driver instance: an open from before is told once
      (ErrorIo) that bytes in flight were lost. }
    Generation: LongWord;
    OpenCount: LongWord;
    { A receive read left unposted for want of room in Receive. }
    ReadsStarved: Boolean;
    EventReads: array[0..SerialEventReads - 1] of TSerialRelayRequest;
    EventBuffers: array[0..SerialEventReads - 1] of TAbiDriverSerialEvent;
    ReceiveReads: array[0..SerialReceiveReads - 1] of TSerialRelayRequest;
    ReceiveBuffers: array[0..SerialReceiveReads - 1, 0..SerialPieceBytes - 1] of Byte;
    TransmitRequest: TSerialRelayRequest;
    TransmitBuffer: array[0..SerialPieceBytes - 1] of Byte;
    TransmitBytes: LongWord;
    ControlRequest: TSerialRelayRequest;
    ControlCode: QWord;
  end;

  { An open of /dev/serialN (TDeviceFile.Context). }
  PSerialRelayOpen = ^TSerialRelayOpen;
  TSerialRelayOpen = record
    IsForData: Boolean;
    NonBlocking: Boolean;
    ReadTimeout: LongWord;
    WriteTimeout: LongWord;
    Generation: LongWord;
  end;

function LockSerialRelayPort(Port: PSerialRelayPort): TPriorityLevel;
procedure UnlockSerialRelayPort(Port: PSerialRelayPort; Previous: TPriorityLevel);
{ Brings Readable, Writable and TransmitEmpty up to date. }
procedure RefreshSerialRelayEvents(Port: PSerialRelayPort);
{ Asks the relay's worker to send what is owed (nothing once gone). }
procedure WakeSerialRelay(Port: PSerialRelayPort);
{ Everything sent: the ring empty and no piece with the driver. }
function SerialRelayTransmitIsIdle(Port: PSerialRelayPort): Boolean;

implementation

function LockSerialRelayPort(Port: PSerialRelayPort): TPriorityLevel;
begin
  Result := AcquireSpinLock(Port^.Lock);
end;

procedure UnlockSerialRelayPort(Port: PSerialRelayPort; Previous: TPriorityLevel);
begin
  ReleaseSpinLock(Port^.Lock, Previous);
end;

procedure SetOrReset(var Event: TEvent; Signaled: Boolean);
begin
  if Signaled then
    SignalEvent(Event)
  else
    ResetEvent(Event);
end;

function SerialRelayTransmitIsIdle(Port: PSerialRelayPort): Boolean;
begin
  Result := SerialRingIsEmpty(Port^.Transmit) and not Port^.TransmitRequest.InFlight;
end;

procedure RefreshSerialRelayEvents(Port: PSerialRelayPort);
var
  Previous: TPriorityLevel;
  HasData, HasRoom, IsEmpty, Gone: Boolean;
begin
  Previous := LockSerialRelayPort(Port);
  Gone := Port^.Withdrawn;
  HasData := not SerialRingIsEmpty(Port^.Receive);
  HasRoom := not SerialRingIsFull(Port^.Transmit);
  IsEmpty := SerialRelayTransmitIsIdle(Port);
  UnlockSerialRelayPort(Port, Previous);
  { A port gone wakes every waiter: each call then fails ErrorNoDevice. }
  SetOrReset(Port^.Readable, HasData or Gone);
  SetOrReset(Port^.Writable, HasRoom or Gone);
  SetOrReset(Port^.TransmitEmpty, IsEmpty or Gone);
end;

procedure WakeSerialRelay(Port: PSerialRelayPort);
var
  Relay: PRelay;
begin
  Relay := Port^.Relay;
  if (Relay <> nil) and not Port^.Withdrawn then
    SignalEvent(Relay^.Work);
end;

end.
