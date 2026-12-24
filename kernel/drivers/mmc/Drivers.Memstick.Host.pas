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
  A Memory Stick host (Linux's include/linux/memstick.h): what a
  Memory Stick core would ask of a host controller's driver. Only the
  host side exists so far (Drivers.RtsxUsb.MsHost); the core that
  identifies the card (memstick.c: the register window, the card's
  type, category and class) and its block drivers (mspro_block.c for
  Memory Stick PRO, ms_block.c for the older sticks) are not written.

    Request       one TPC (transport protocol command): up to 15 bytes
                  in Data, or a long transfer of 512-byte sectors in
                  Buffer; the card's INT register after it if asked
    SetParameter  MEMSTICK_POWER (on, off), MEMSTICK_INTERFACE (serial,
                  4-bit parallel)
}
unit Drivers.Memstick.Host;

{$mode objfpc}

interface

const
  { The INT register's bits (MEMSTICK_INT_*). }
  MemstickInterruptCommandNak = $01;
  MemstickInterruptBufferRequest = $20;
  MemstickInterruptError = $40;
  MemstickInterruptCommandEnd = $80;

  { TPCs (MS_TPC_*) a host looks at. }
  MsTpcGetInterrupt = $07;

  { Parameters and their values (enum memstick_param, MEMSTICK_POWER_*,
    MEMSTICK_SERIAL, MEMSTICK_PAR4). }
  MemstickParameterPower = 1;
  MemstickParameterInterface = 2;
  MemstickPowerOff = 0;
  MemstickPowerOn = 1;
  MemstickSerial = 0;
  MemstickParallel4 = 1;

  { The card's type (MEMSTICK_TYPE_PRO): what the core reads from it. }
  MemstickTypePro = $01;

  { Host capabilities (MEMSTICK_CAP_PAR4). }
  MemstickCapParallel4 = 2;

  { A request's error, as Linux's errno values (EIO, ETIMEDOUT,
    ENOMEDIUM, EINVAL). }
  MemstickErrorNone = 0;
  MemstickErrorIo = -5;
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
  end;

implementation

end.
