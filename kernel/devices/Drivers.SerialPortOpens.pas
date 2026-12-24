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
  One open of a serial port's device file and the serial class's wait,
  shared by the kernel's serial ports (Drivers.SerialPortRequests) and
  the user-mode serial class (Relay.SerialPortFiles), as their rings are
  (Drivers.SerialRing): the serial class's side, which the core keeps.
}
unit Drivers.SerialPortOpens;

{$mode objfpc}

interface

uses
  Kernel.Events;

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

{ Waits for Event at most Milliseconds (SerialTimeoutInfinite: no
  limit), alertably: ErrorNone, ErrorTimedOut or ErrorInterrupted. }
function WaitForSerialEvent(var Event: TEvent; Milliseconds: QWord): LongInt;

implementation

uses
  Abi.SystemCalls,
  Kernel.Threads,
  Kernel.Scheduler;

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

end.
