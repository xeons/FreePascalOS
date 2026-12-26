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
  What an I2C device's grant lets through (docs/architecture/
  driver-framework-user-mode.md, "Bus grants"; U4), apart from carrying
  it out:

    - the bus ring's operations: I2C transfers and SMBus transactions,
      always to the grant's own address (the ring entry names none:
      there is nothing to name), within a pool slot
      (DriverI2cTransferMaximum), of the protocols the controller can do
      (Linux's adapter functionality); no bus-wide operation (no general
      call, no other address, no speed: the bus keeps the speed the
      firmware gave);
    - GPIO lines: the device's own, by their place in its resources; an
      output only if the resource allows it (IoRestriction);
    - ACPI: methods of the device's own scope that the manifest lists
      (four characters, a method, not a power method: _PS0-_PS3, _PR0-
      _PR3, _ON, _OFF, _INI, _REG, _STA, _SxD and _SxW are the kernel's),
      its _DSM with a UUID the manifest lists and a function among its
      functions (function 0, the query, always).

  Plain Pascal (host tested by tools/I2cDriverReplayTest).
}
unit Relay.I2cPolicy;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  PendingDriversAbi;

type
  TAcpiMethodName = array[0..3] of Char;

  TI2cGrantPolicy = record
    Functionality: LongWord;
    MaximumTransfer: LongWord;
    { The addresses the grant reaches (1: its own; more once it claimed
      the chip's others, ControlGrantI2cClaimAddresses). }
    AddressCount: LongWord;
    { The manifest's methods (four characters each, MethodCount of them)
      and _DSM UUIDs with their functions. }
    MethodCount: LongWord;
    Methods: array[0..DriverIndexMaximumAcpiMethods - 1] of TAcpiMethodName;
    FunctionCount: LongWord;
    Functions: array[0..DriverIndexMaximumAcpiFunctions - 1] of TAbiDriverAcpiFunctions;
  end;

{ The policy's ACPI part from the driver index's record. }
procedure LoadAcpiPolicy(var Policy: TI2cGrantPolicy; const Methods: array of Char;
  const Functions: array of TAbiDriverAcpiFunctions);
{ A ring entry of an I2C grant: ErrorNone, ErrorAccessDenied (what the
  policy never lets through), ErrorUnsupported (the controller cannot),
  ErrorInvalidArgument (malformed). }
function CheckI2cEntry(constref Policy: TI2cGrantPolicy; Operation: LongWord; Code: QWord; Value: Int64;
  BufferLength: LongWord): LongInt;
{ The SMBus fields of an entry's Code. }
function SmbusProtocolOf(Code: QWord): LongWord;
function SmbusIsRead(Code: QWord): Boolean;
function SmbusCommandOf(Code: QWord): Byte;
{ The address index of a ring entry's Code (DriverI2cAddressIndexMask). }
function I2cAddressIndexOf(Code: QWord): LongWord;
{ A method name the grant may evaluate (not _DSM: CheckDeviceFunction). }
function CheckAcpiMethod(constref Policy: TI2cGrantPolicy; constref Name: TAcpiMethodName): LongInt;
function CheckDeviceFunction(constref Policy: TI2cGrantPolicy; constref Uuid: array of Byte;
  FunctionIndex: LongWord): LongInt;
{ A GpioIo line of IoRestriction (AcpiGpioIo*) may be made an output, or
  an input. }
function GpioDirectionAllowed(IoRestriction: Byte; Output: Boolean): Boolean;

implementation

const
  { The kernel's methods (power, enumeration, sleep), never a driver's. }
  ReservedMethods: array[0..19] of TAcpiMethodName = (
    '_PS0', '_PS1', '_PS2', '_PS3', '_PR0', '_PR1', '_PR2', '_PR3', '_ON_', '_OFF',
    '_INI', '_REG', '_STA', '_S0W', '_S3W', '_S4W', '_S3D', '_S4D', '_EJ0', '_DSW');

procedure LoadAcpiPolicy(var Policy: TI2cGrantPolicy; const Methods: array of Char;
  const Functions: array of TAbiDriverAcpiFunctions);
var
  Index: LongInt;
  Part: LongInt;
  Empty: Boolean;
begin
  Policy.MethodCount := 0;
  Index := 0;
  while (Index + 3 <= High(Methods)) and (Methods[Index] <> #0) and
        (Policy.MethodCount < DriverIndexMaximumAcpiMethods) do
  begin
    for Part := 0 to 3 do
      Policy.Methods[Policy.MethodCount][Part] := Methods[Index + Part];
    Inc(Policy.MethodCount);
    Inc(Index, 4);
  end;
  Policy.FunctionCount := 0;
  for Index := 0 to High(Functions) do
  begin
    Empty := True;
    for Part := 0 to 15 do
      if Functions[Index].Uuid[Part] <> 0 then
        Empty := False;
    if Empty or (Policy.FunctionCount >= DriverIndexMaximumAcpiFunctions) then
      Continue;
    Policy.Functions[Policy.FunctionCount] := Functions[Index];
    Inc(Policy.FunctionCount);
  end;
end;

function I2cAddressIndexOf(Code: QWord): LongWord;
begin
  Result := LongWord((Code and DriverI2cAddressIndexMask) shr DriverI2cAddressIndexShift);
end;

function SmbusProtocolOf(Code: QWord): LongWord;
begin
  Result := LongWord(Code and $FF);
end;

function SmbusIsRead(Code: QWord): Boolean;
begin
  Result := (Code and DriverSmbusRead) <> 0;
end;

function SmbusCommandOf(Code: QWord): Byte;
begin
  Result := Byte((Code shr 16) and $FF);
end;

function SmbusFunction(Protocol: LongWord; IsRead: Boolean): LongWord;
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

{ The buffer a transaction needs: its data in, and room for what comes
  back (a block: its count and up to 32 bytes). }
function SmbusRoomNeeded(Protocol: LongWord; IsRead: Boolean): LongWord;
begin
  case Protocol of
    DriverSmbusQuick: Result := 0;
    DriverSmbusByte, DriverSmbusByteData: Result := 1;
    DriverSmbusWordData, DriverSmbusProcessCall: Result := 2;
    DriverSmbusBlockProcessCall: Result := DriverSmbusBlockMaximum + 1;
  else
    if IsRead then
      Result := DriverSmbusBlockMaximum + 1
    else
      Result := 2;
  end;
end;

function CheckI2cEntry(constref Policy: TI2cGrantPolicy; Operation: LongWord; Code: QWord; Value: Int64;
  BufferLength: LongWord): LongInt;
var
  Wanted: LongWord;
begin
  if BufferLength > Policy.MaximumTransfer then
    Exit(ErrorInvalidArgument);
  { An address of the grant's, by index (0: its own; protocol 1.7). }
  if (I2cAddressIndexOf(Code) > 0) and (I2cAddressIndexOf(Code) >= Policy.AddressCount) then
    Exit(ErrorAccessDenied);
  Code := Code and not QWord(DriverI2cAddressIndexMask);
  case Operation of
    DriverI2cTransfer:
      begin
        { No flags beyond the address index: plain transfers. }
        if Code <> 0 then
          Exit(ErrorAccessDenied);
        if (Value < 0) or (Value > BufferLength) or (BufferLength = 0) then
          Exit(ErrorInvalidArgument);
        if (Policy.Functionality and DriverI2cFunctionI2c) = 0 then
          Exit(ErrorUnsupported);
        Result := ErrorNone;
      end;
    DriverI2cSmbus:
      begin
        { Bits beyond the protocol, the read bit and the command (PEC,
          a host notify, another address) are refused. }
        if (Code and not QWord($00FF01FF)) <> 0 then
          Exit(ErrorAccessDenied);
        Wanted := SmbusFunction(SmbusProtocolOf(Code), SmbusIsRead(Code));
        if Wanted = 0 then
          Exit(ErrorInvalidArgument);
        if (Policy.Functionality and Wanted) = 0 then
          Exit(ErrorUnsupported);
        if BufferLength < SmbusRoomNeeded(SmbusProtocolOf(Code), SmbusIsRead(Code)) then
          Exit(ErrorInvalidArgument);
        Result := ErrorNone;
      end;
  else
    Result := ErrorInvalidArgument;
  end;
end;

function NameIsWellFormed(constref Name: TAcpiMethodName): Boolean;
var
  Index: LongInt;
begin
  Result := Name[0] in ['A'..'Z', '_'];
  for Index := 1 to 3 do
    if not (Name[Index] in ['A'..'Z', '0'..'9', '_']) then
      Result := False;
end;

function SameName(constref First, Second: TAcpiMethodName): Boolean;
begin
  Result := (First[0] = Second[0]) and (First[1] = Second[1]) and (First[2] = Second[2]) and
    (First[3] = Second[3]);
end;

function CheckAcpiMethod(constref Policy: TI2cGrantPolicy; constref Name: TAcpiMethodName): LongInt;
var
  Index: LongInt;
begin
  if not NameIsWellFormed(Name) then
    Exit(ErrorInvalidArgument);
  for Index := Low(ReservedMethods) to High(ReservedMethods) do
    if SameName(Name, ReservedMethods[Index]) then
      Exit(ErrorAccessDenied);
  if (Name[0] = '_') and (Name[1] = 'D') and (Name[2] = 'S') and (Name[3] = 'M') then
    Exit(ErrorAccessDenied);
  for Index := 0 to LongInt(Policy.MethodCount) - 1 do
    if SameName(Name, Policy.Methods[Index]) then
      Exit(ErrorNone);
  Result := ErrorAccessDenied;
end;

function CheckDeviceFunction(constref Policy: TI2cGrantPolicy; constref Uuid: array of Byte;
  FunctionIndex: LongWord): LongInt;
var
  Index: LongInt;
  Part: LongInt;
  Same: Boolean;
begin
  if High(Uuid) < 15 then
    Exit(ErrorInvalidArgument);
  for Index := 0 to LongInt(Policy.FunctionCount) - 1 do
  begin
    Same := True;
    for Part := 0 to 15 do
      if Policy.Functions[Index].Uuid[Part] <> Uuid[Part] then
        Same := False;
    if not Same then
      Continue;
    if FunctionIndex = 0 then
      Exit(ErrorNone);
    if (FunctionIndex < 64) and (((Policy.Functions[Index].Functions shr FunctionIndex) and 1) <> 0) then
      Exit(ErrorNone);
    Exit(ErrorAccessDenied);
  end;
  Result := ErrorAccessDenied;
end;

function GpioDirectionAllowed(IoRestriction: Byte; Output: Boolean): Boolean;
begin
  case IoRestriction of
    1: Result := not Output;
    2: Result := Output;
  else
    Result := True;
  end;
end;

end.
