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
  SMBus transactions (the SMBus 3.0 protocols as Linux's i2c-core-smbus
  names them) and how a controller that only does I2C carries them out:
  as one I2C transfer, a write then a read after a repeated start, as
  Linux's i2c_smbus_xfer_emulated builds its messages.

  The data of a transaction, in and out, is laid out as the driver ABI
  has it (Abi.Drivers.inc, DriverI2cSmbus): a byte, a word little
  endian, or a block with its count first. An I2C block read names the
  count it wants in that first byte.

  What emulation cannot do over a write-then-read transfer: the quick
  command (no data at all: the controllers here refuse empty
  transfers), and a block read or block process call (the length comes
  from the device in the middle of the read, Linux's I2C_M_RECV_LEN,
  which the controllers here do not support). Those are refused
  (ErrorUnsupported), and the emulated functionality says so.

  Plain Pascal (host tested by tools/I2cDriverReplayTest).
}
unit Io.I2cSmbus;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  { A block, its count byte first. }
  SmbusDataCapacity = DriverSmbusBlockMaximum + 2;

type
  { The one I2C transfer an emulated transaction is: WriteLength bytes
    of Write, then ReadLength bytes read. }
  TSmbusEmulation = record
    Write: array[0..SmbusDataCapacity] of Byte;
    WriteLength: LongWord;
    ReadLength: LongWord;
  end;

{ What a controller doing only I2C transfers can carry out of SMBus
  (DriverI2cFunction*), with DriverI2cFunctionI2c. }
function EmulatedSmbusFunctionality: LongWord;
{ The DriverI2cFunction* bit a transaction needs. }
function SmbusFunctionOf(Protocol: LongWord; IsRead: Boolean): LongWord;
{ How many bytes of Data a transaction takes in (a write's data), or 0
  for none; -1 if the protocol is unknown or the block count is out of
  range (1 to DriverSmbusBlockMaximum). DataLength: what the caller
  has. }
function SmbusInputLength(Protocol: LongWord; IsRead: Boolean; Data: PByte; DataLength: LongWord): LongInt;
{ The transfer an emulated transaction is; ErrorNone, ErrorUnsupported
  or ErrorInvalidArgument. }
function PlanEmulatedSmbus(Protocol: LongWord; IsRead: Boolean; Command: Byte; Data: PByte; DataLength: LongWord;
  out Plan: TSmbusEmulation): LongInt;
{ The bytes read (ReadLength of them) as the transaction's data, into
  Data (SmbusDataCapacity bytes); DataLength the bytes of it. }
procedure FinishEmulatedSmbus(Protocol: LongWord; IsRead: Boolean; constref Plan: TSmbusEmulation; Read: PByte;
  Data: PByte; out DataLength: LongWord);

implementation

function EmulatedSmbusFunctionality: LongWord;
begin
  Result := DriverI2cFunctionI2c or DriverI2cFunctionSmbusByte or DriverI2cFunctionSmbusByteData or
    DriverI2cFunctionSmbusWordData or DriverI2cFunctionSmbusProcessCall or DriverI2cFunctionSmbusReadI2cBlock or
    DriverI2cFunctionSmbusWriteI2cBlock;
end;

function SmbusFunctionOf(Protocol: LongWord; IsRead: Boolean): LongWord;
begin
  case Protocol of
    DriverSmbusQuick: Result := DriverI2cFunctionSmbusQuick;
    DriverSmbusByte: Result := DriverI2cFunctionSmbusByte;
    DriverSmbusByteData: Result := DriverI2cFunctionSmbusByteData;
    DriverSmbusWordData: Result := DriverI2cFunctionSmbusWordData;
    DriverSmbusProcessCall: Result := DriverI2cFunctionSmbusProcessCall;
    DriverSmbusBlockData: Result := DriverI2cFunctionSmbusBlockData;
    DriverSmbusI2cBlockData:
      if IsRead then
        Result := DriverI2cFunctionSmbusReadI2cBlock
      else
        Result := DriverI2cFunctionSmbusWriteI2cBlock;
    DriverSmbusBlockProcessCall: Result := DriverI2cFunctionSmbusBlockProcessCall;
  else
    Result := 0;
  end;
end;

function BlockCountOk(Data: PByte; DataLength: LongWord): Boolean;
begin
  Result := (DataLength >= 1) and (Data[0] >= 1) and (Data[0] <= DriverSmbusBlockMaximum) and
    (DataLength >= LongWord(Data[0]) + 1);
end;

function SmbusInputLength(Protocol: LongWord; IsRead: Boolean; Data: PByte; DataLength: LongWord): LongInt;
begin
  case Protocol of
    DriverSmbusQuick: Result := 0;
    DriverSmbusByte, DriverSmbusByteData:
      if IsRead then
        Result := 0
      else
        Result := 1;
    DriverSmbusWordData:
      if IsRead then
        Result := 0
      else
        Result := 2;
    DriverSmbusProcessCall: Result := 2;
    DriverSmbusBlockData:
      if IsRead then
        Result := 0
      else if BlockCountOk(Data, DataLength) then
        Result := Data[0] + 1
      else
        Result := -1;
    DriverSmbusI2cBlockData:
      { A read names the count it wants. }
      if (DataLength >= 1) and (Data[0] >= 1) and (Data[0] <= DriverSmbusBlockMaximum) then
      begin
        if IsRead then
          Result := 1
        else if BlockCountOk(Data, DataLength) then
          Result := Data[0] + 1
        else
          Result := -1;
      end
      else
        Result := -1;
    DriverSmbusBlockProcessCall:
      if BlockCountOk(Data, DataLength) then
        Result := Data[0] + 1
      else
        Result := -1;
  else
    Result := -1;
  end;
  if (Result > 0) and (LongWord(Result) > DataLength) then
    Result := -1;
end;

function PlanEmulatedSmbus(Protocol: LongWord; IsRead: Boolean; Command: Byte; Data: PByte; DataLength: LongWord;
  out Plan: TSmbusEmulation): LongInt;
var
  Count: LongWord;
  Index: LongWord;
begin
  Plan.WriteLength := 0;
  Plan.ReadLength := 0;
  if SmbusInputLength(Protocol, IsRead, Data, DataLength) < 0 then
    Exit(ErrorInvalidArgument);
  if (EmulatedSmbusFunctionality and SmbusFunctionOf(Protocol, IsRead)) = 0 then
    Exit(ErrorUnsupported);
  Result := ErrorNone;
  case Protocol of
    DriverSmbusByte:
      if IsRead then
        Plan.ReadLength := 1
      else
      begin
        Plan.Write[0] := Command;
        Plan.WriteLength := 1;
      end;
    DriverSmbusByteData:
      begin
        Plan.Write[0] := Command;
        Plan.WriteLength := 1;
        if IsRead then
          Plan.ReadLength := 1
        else
        begin
          Plan.Write[1] := Data[0];
          Plan.WriteLength := 2;
        end;
      end;
    DriverSmbusWordData, DriverSmbusProcessCall:
      begin
        Plan.Write[0] := Command;
        Plan.WriteLength := 1;
        if IsRead or (Protocol = DriverSmbusProcessCall) then
          Plan.ReadLength := 2;
        if not IsRead or (Protocol = DriverSmbusProcessCall) then
        begin
          Plan.Write[1] := Data[0];
          Plan.Write[2] := Data[1];
          Plan.WriteLength := 3;
        end;
      end;
    DriverSmbusBlockData:
      begin
        { A block write (a read was refused above). }
        Count := Data[0];
        Plan.Write[0] := Command;
        Plan.Write[1] := Count;
        for Index := 1 to Count do
          Plan.Write[1 + Index] := Data[Index];
        Plan.WriteLength := Count + 2;
      end;
    DriverSmbusI2cBlockData:
      begin
        Count := Data[0];
        Plan.Write[0] := Command;
        Plan.WriteLength := 1;
        if IsRead then
          Plan.ReadLength := Count
        else
        begin
          { No count on the bus: the bytes follow the command. }
          for Index := 1 to Count do
            Plan.Write[Index] := Data[Index];
          Plan.WriteLength := Count + 1;
        end;
      end;
  else
    Result := ErrorUnsupported;
  end;
end;

procedure FinishEmulatedSmbus(Protocol: LongWord; IsRead: Boolean; constref Plan: TSmbusEmulation; Read: PByte;
  Data: PByte; out DataLength: LongWord);
var
  Index: LongWord;
begin
  DataLength := 0;
  if Plan.ReadLength = 0 then
    Exit;
  case Protocol of
    DriverSmbusByte, DriverSmbusByteData:
      begin
        Data[0] := Read[0];
        DataLength := 1;
      end;
    DriverSmbusWordData, DriverSmbusProcessCall:
      begin
        Data[0] := Read[0];
        Data[1] := Read[1];
        DataLength := 2;
      end;
    DriverSmbusI2cBlockData:
      begin
        Data[0] := Byte(Plan.ReadLength);
        for Index := 0 to Plan.ReadLength - 1 do
          Data[1 + Index] := Read[Index];
        DataLength := Plan.ReadLength + 1;
      end;
  end;
end;

end.
