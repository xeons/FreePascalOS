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
  A Memory Stick host (Linux's include/linux/memstick.h): what the
  Memory Stick core (Drivers.Memstick.Core: memstick.c) asks of a host
  controller's driver (Drivers.RtsxUsb.MsHost):

    Request       one TPC (transport protocol command): up to 15 bytes
                  in Data, or a long transfer of 512-byte sectors in
                  Buffer; the card's INT register after it if asked
    SetParameter  MEMSTICK_POWER (on, off), MEMSTICK_INTERFACE (serial,
                  4-bit parallel)

  The host keeps the card's type once the core read it (a host moves
  Memory Stick PRO data differently) and its lock (host->lock: one
  user, the core's check or the disk's request, at a time).
}
unit Drivers.Memstick.Host;

{$mode objfpc}

interface

uses
  Kernel.Mutex;

const
  { Parameters and their values (enum memstick_param, MEMSTICK_POWER_*,
    MEMSTICK_SERIAL, MEMSTICK_PAR4, MEMSTICK_PAR8). }
  MemstickParameterPower = 1;
  MemstickParameterInterface = 2;
  MemstickPowerOff = 0;
  MemstickPowerOn = 1;
  MemstickSerial = 0;
  MemstickParallel4 = 1;
  MemstickParallel8 = 2;

  { Host capabilities (MEMSTICK_CAP_*). }
  MemstickCapAutoGetInterrupt = 1;
  MemstickCapParallel4 = 2;
  MemstickCapParallel8 = 4;

  { A request's error, as Linux's errno values (EIO, EFAULT, ENXIO,
    ENODEV, EINVAL, ETIMEDOUT, ENOMEDIUM). }
  MemstickErrorNone = 0;
  MemstickErrorIo = -5;
  MemstickErrorNoDevice = -6;
  MemstickErrorFault = -14;
  MemstickErrorNotDevice = -19;
  MemstickErrorInvalid = -22;
  MemstickErrorTimedOut = -110;
  MemstickErrorNoMedium = -123;

type
  PMemstickRequest = ^TMemstickRequest;
  TMemstickRequest = record
    Tpc: Byte;
    IsRead: Boolean;
    NeedCardInterrupt: Boolean;
    { Buffer and Length (512-byte sectors), else Data and DataLength. }
    LongData: Boolean;
    InterruptRegister: Byte;
    Error: Integer;
    Buffer: PByte;
    Length: LongWord;
    DataLength: Byte;
    Data: array[0..14] of Byte;
  end;

  TMemstickHostOperations = record
    { Request.Error says how it went. }
    Request: procedure(Context: Pointer; var Request: TMemstickRequest);
    { MemstickError*. }
    SetParameter: function(Context: Pointer; Parameter, Value: Integer): Integer;
  end;

  PMemstickHost = ^TMemstickHost;
  TMemstickHost = record
    Operations: TMemstickHostOperations;
    Context: Pointer;
    Capabilities: LongWord;
    { The card's type once the core read it (MemstickTypePro). }
    CardType: Byte;
    Lock: TMutex;
  end;

procedure InitializeMemstickHost(Host: PMemstickHost);

implementation

procedure InitializeMemstickHost(Host: PMemstickHost);
begin
  InitializeMutex(Host^.Lock);
  Host^.CardType := 0;
end;

end.
