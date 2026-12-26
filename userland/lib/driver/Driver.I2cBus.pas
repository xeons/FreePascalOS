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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  An I2C device as its driver reaches it (DriverBusI2cDevice, U4): its
  address on its bus (transfers and SMBus transactions, Linux's
  i2c_transfer and i2c_smbus_xfer, each to the device's own address or
  to one of the chip's others it claimed, by AddressIndex),
  its GPIO lines, its ACPI methods and power state, its notifications.
  The host gives a driver a TGrantI2cBus (Driver.GrantI2cBus, the
  kernel's grant); a test gives it a model (Driver.I2cReplay). The
  driver cannot tell which. Nothing here calls the kernel.

  Transfers are carried out as they are asked (the call returns with the
  outcome): an I2C transfer takes milliseconds, and the host serves one
  thing at a time anyway. SMBus data is laid out as Abi.Drivers.inc has
  it (a byte, a word little endian, a block with its count first).
}
unit Driver.I2cBus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus;

{$include PendingDriversAbi.inc}

type
  TI2cAddressList = array of Word;

  TAcpiUuid = array[0..15] of Byte;
  TLongWordArray = array of LongWord;

  { An ACPI method's result. }
  TAcpiResult = record
    Kind: LongWord;
    Integer: QWord;
    Data: TBytes;
  end;

  TI2cDeviceBus = class(TDeviceBus)
  protected
    FAddressIndex: LongWord;
  public
    function DescribeI2c(out Description: TAbiGrantI2cDescription): LongInt; virtual; abstract;
    { The chip's other addresses (Linux's dummy clients, protocol 1.7):
      Count in all, address N the grant's own plus (N shl Shift). The
      addresses claimed, or an Abi error (ErrorBusy: another device has
      one). }
    function ClaimAddresses(Count, Shift: LongWord; out Addresses: TI2cAddressList): LongInt; virtual;
    { The address the transfers and SMBus transactions go to from now
      on, by index (0: the grant's own; below the count claimed). }
    property AddressIndex: LongWord read FAddressIndex write FAddressIndex;
    { WriteData first, then ReadLength bytes after a repeated start
      (either may be empty). }
    function Transfer(const WriteData: TBytes; ReadLength: LongWord; out ReadData: TBytes): LongInt;
      virtual; abstract;
    { Protocol DriverSmbus*; Data in (a write's) and out (a read's). }
    function Smbus(Protocol: LongWord; IsRead: Boolean; Command: Byte; var Data: TBytes): LongInt;
      virtual; abstract;
    function DescribeGpio(out Description: TAbiGrantGpioDescription): LongInt; virtual; abstract;
    function GpioRead(Index: LongWord; out Level: Boolean): LongInt; virtual; abstract;
    function GpioWrite(Index: LongWord; Level: Boolean): LongInt; virtual; abstract;
    function GpioDirection(Index: LongWord; Output, Level: Boolean): LongInt; virtual; abstract;
    { A method of the device's own scope (Argument: ArgumentKind
      GrantAcpiNone, Integer, Buffer or String). }
    function EvaluateMethod(const Method: string; ArgumentKind: LongWord; ArgumentInteger: QWord;
      const Argument: TBytes; out Answer: TAcpiResult): LongInt; virtual; abstract;
    function EvaluateDsm(const Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord; ArgumentKind: LongWord;
      ArgumentInteger: QWord; const Argument: TBytes; out Answer: TAcpiResult): LongInt; virtual; abstract;
    function ConnectNotify(out Interrupt: TDeviceInterrupt): LongInt; virtual; abstract;
    function TakeNotifications(out Values: TLongWordArray; out Lost: LongWord): LongInt; virtual; abstract;
    function SetPower(State: LongWord): LongInt; virtual; abstract;

    { SMBus helpers (Linux's i2c_smbus_read_byte_data and friends): the
      value, or minus an Abi error. }
    function ReadByteData(Command: Byte): LongInt;
    function WriteByteData(Command, Value: Byte): LongInt;
    function ReadWordData(Command: Byte): LongInt;
    { Up to Count (1-32) bytes from Command; an Abi error. }
    function ReadI2cBlock(Command: Byte; Count: LongWord; out Data: TBytes): LongInt;
  end;

{ A UUID as text ("3CDFF6F7-4267-4555-AD05-B30A3D8938DE") as _DSM takes
  it; False if malformed. }
function ParseAcpiUuid(const Text: string; out Uuid: TAcpiUuid): Boolean;
function FunctionalityText(Functionality: LongWord): string;

implementation

function TI2cDeviceBus.ClaimAddresses(Count, Shift: LongWord; out Addresses: TI2cAddressList): LongInt;
begin
  Addresses := nil;
  Result := ErrorUnsupported;
end;

function TI2cDeviceBus.ReadByteData(Command: Byte): LongInt;
var
  Data: TBytes;
begin
  Data := nil;
  Result := Smbus(DriverSmbusByteData, True, Command, Data);
  if Result <> ErrorNone then
    Exit(-Result);
  if Length(Data) < 1 then
    Exit(-ErrorIo);
  Result := Data[0];
end;

function TI2cDeviceBus.WriteByteData(Command, Value: Byte): LongInt;
var
  Data: TBytes;
begin
  SetLength(Data, 1);
  Data[0] := Value;
  Result := Smbus(DriverSmbusByteData, False, Command, Data);
  if Result <> ErrorNone then
    Result := -Result;
end;

function TI2cDeviceBus.ReadWordData(Command: Byte): LongInt;
var
  Data: TBytes;
begin
  Data := nil;
  Result := Smbus(DriverSmbusWordData, True, Command, Data);
  if Result <> ErrorNone then
    Exit(-Result);
  if Length(Data) < 2 then
    Exit(-ErrorIo);
  Result := Data[0] or (LongInt(Data[1]) shl 8);
end;

function TI2cDeviceBus.ReadI2cBlock(Command: Byte; Count: LongWord; out Data: TBytes): LongInt;
var
  Block: TBytes;
begin
  Data := nil;
  if (Count = 0) or (Count > DriverSmbusBlockMaximum) then
    Exit(ErrorInvalidArgument);
  SetLength(Block, 1);
  Block[0] := Byte(Count);
  Result := Smbus(DriverSmbusI2cBlockData, True, Command, Block);
  if Result <> ErrorNone then
    Exit;
  if (Length(Block) < 1) or (Block[0] > Length(Block) - 1) then
    Exit(ErrorProtocol);
  Data := Copy(Block, 1, Block[0]);
end;

function HexValue(C: Char; out Value: Byte): Boolean;
begin
  Result := True;
  case C of
    '0'..'9': Value := Ord(C) - Ord('0');
    'a'..'f': Value := Ord(C) - Ord('a') + 10;
    'A'..'F': Value := Ord(C) - Ord('A') + 10;
  else
    Result := False;
  end;
end;

function ParseAcpiUuid(const Text: string; out Uuid: TAcpiUuid): Boolean;
var
  Digits: string;
  Raw: array[0..15] of Byte;
  Index: LongInt;
  High, Low: Byte;
begin
  FillChar(Uuid, SizeOf(Uuid), 0);
  Result := False;
  if (Length(Text) <> 36) or (Text[9] <> '-') or (Text[14] <> '-') or (Text[19] <> '-') or (Text[24] <> '-') then
    Exit;
  Digits := StringReplace(Text, '-', '', [rfReplaceAll]);
  if Length(Digits) <> 32 then
    Exit;
  for Index := 0 to 15 do
  begin
    if not HexValue(Digits[Index * 2 + 1], High) or not HexValue(Digits[Index * 2 + 2], Low) then
      Exit;
    Raw[Index] := (High shl 4) or Low;
  end;
  { The first three fields little endian (ToUUID). }
  Uuid[0] := Raw[3];
  Uuid[1] := Raw[2];
  Uuid[2] := Raw[1];
  Uuid[3] := Raw[0];
  Uuid[4] := Raw[5];
  Uuid[5] := Raw[4];
  Uuid[6] := Raw[7];
  Uuid[7] := Raw[6];
  for Index := 8 to 15 do
    Uuid[Index] := Raw[Index];
  Result := True;
end;

function FunctionalityText(Functionality: LongWord): string;

  procedure Add(Bit: LongWord; const Name: string);
  begin
    if (Functionality and Bit) <> 0 then
    begin
      if Result <> '' then
        Result := Result + ',';
      Result := Result + Name;
    end;
  end;

begin
  Result := '';
  Add(DriverI2cFunctionI2c, 'i2c');
  Add(DriverI2cFunctionSmbusQuick, 'quick');
  Add(DriverI2cFunctionSmbusByte, 'byte');
  Add(DriverI2cFunctionSmbusByteData, 'byte-data');
  Add(DriverI2cFunctionSmbusWordData, 'word-data');
  Add(DriverI2cFunctionSmbusProcessCall, 'proc-call');
  Add(DriverI2cFunctionSmbusBlockData, 'block-data');
  Add(DriverI2cFunctionSmbusReadI2cBlock, 'read-i2c-block');
  Add(DriverI2cFunctionSmbusWriteI2cBlock, 'write-i2c-block');
  Add(DriverI2cFunctionSmbusBlockProcessCall, 'block-proc-call');
end;

end.
