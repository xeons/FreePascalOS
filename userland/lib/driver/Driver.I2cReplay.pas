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
  A modelled I2C device for a driver's tests (U4), on the development
  host: TModelI2cBus is a TI2cDeviceBus whose device is a memory with
  an address pointer (as an EEPROM or a register file: a transfer's
  first written byte, or two with SixteenBitAddress, sets the pointer;
  reads go on from it, rolling over; a chip of several addresses has
  BankSize bytes behind each of the addresses it claimed, as a 24c04's
  two banks of 256), behind a controller of the
  functionality given (an SMBus-only host refuses plain transfers, as
  the kernel would). Its GPIO lines, ACPI methods (a fixed integer or
  buffer each), _DSM functions and notifications are tables the test
  fills; FailNext makes the next transfers fail (a busy EEPROM). Every
  operation is logged as text, for the test to check the driver's
  sequence.
}
unit Driver.I2cReplay;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.I2cBus;

type
  TModelAcpiMethod = record
    Name: string;
    Answer: TAcpiResult;
    Calls: LongInt;
  end;

  TModelInterrupt = class(TDeviceInterrupt)
  public
    Pending: QWord;
    Acknowledged: QWord;
    function Take(out Count: QWord): LongInt; override;
    function Acknowledge: LongInt; override;
  end;

  TModelI2cBus = class(TI2cDeviceBus)
  private
    FLog: TStringList;
    FInterrupts: array of TModelInterrupt;
    FNotify: TModelInterrupt;
    procedure Note(const Text: string);
    function Check(Wanted: LongWord): LongInt;
    { The memory's start of the address transfers go to (BankSize a
      claimed address). }
    function BankStart: LongWord;
    function AtText: string;
    function ReadMemory(Count: LongWord): TBytes;
  public
    I2c: TAbiGrantI2cDescription;
    Gpio: TAbiGrantGpioDescription;
    GpioLevels: array[0..GrantMaximumGpioLines - 1] of Boolean;
    GpioOutputs: array[0..GrantMaximumGpioLines - 1] of Boolean;
    Memory: TBytes;
    Position: LongWord;
    SixteenBitAddress: Boolean;
    FailNext: LongInt;
    Methods: array of TModelAcpiMethod;
    DsmUuid: TAcpiUuid;
    DsmFunctions: QWord;
    Notifications: array of LongWord;
    Power: LongWord;
    Transfers: LongInt;
    { The chip's other addresses: claimed (1: only its own), the bytes
      behind each (256 by default), the bus's other devices' addresses
      (a claim of one is ErrorBusy). }
    AddressCount: LongWord;
    BankSize: LongWord;
    BusyAddresses: array of Word;
    constructor Create(Functionality: LongWord; const ClientName: string; Size: LongWord);
    destructor Destroy; override;
    procedure AddMethod(const Name: string; Value: QWord);
    { A notification the firmware sends (Notify (Device, Value)). }
    procedure Notify(Value: LongWord);
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    function DescribeI2c(out Description: TAbiGrantI2cDescription): LongInt; override;
    function ClaimAddresses(Count, Shift: LongWord; out Addresses: TI2cAddressList): LongInt; override;
    function Transfer(const WriteData: TBytes; ReadLength: LongWord; out ReadData: TBytes): LongInt; override;
    function Smbus(Protocol: LongWord; IsRead: Boolean; Command: Byte; var Data: TBytes): LongInt; override;
    function DescribeGpio(out Description: TAbiGrantGpioDescription): LongInt; override;
    function GpioRead(Index: LongWord; out Level: Boolean): LongInt; override;
    function GpioWrite(Index: LongWord; Level: Boolean): LongInt; override;
    function GpioDirection(Index: LongWord; Output, Level: Boolean): LongInt; override;
    function EvaluateMethod(const Method: string; ArgumentKind: LongWord; ArgumentInteger: QWord;
      const Argument: TBytes; out Answer: TAcpiResult): LongInt; override;
    function EvaluateDsm(const Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord; ArgumentKind: LongWord;
      ArgumentInteger: QWord; const Argument: TBytes; out Answer: TAcpiResult): LongInt; override;
    function ConnectNotify(out Interrupt: TDeviceInterrupt): LongInt; override;
    function TakeNotifications(out Values: TLongWordArray; out Lost: LongWord): LongInt; override;
    function SetPower(State: LongWord): LongInt; override;
    property Log: TStringList read FLog;
  end;

implementation

function TModelInterrupt.Take(out Count: QWord): LongInt;
begin
  Count := Pending;
  Pending := 0;
  Result := ErrorNone;
end;

function TModelInterrupt.Acknowledge: LongInt;
begin
  Inc(Acknowledged);
  Result := ErrorNone;
end;

constructor TModelI2cBus.Create(Functionality: LongWord; const ClientName: string; Size: LongWord);
var
  Index: LongWord;
begin
  inherited Create;
  FLog := TStringList.Create;
  I2c := Default(TAbiGrantI2cDescription);
  I2c.Size := SizeOf(I2c);
  I2c.Address := $50;
  I2c.Speed := 100000;
  I2c.Functionality := Functionality;
  I2c.MaximumTransfer := DriverI2cTransferMaximum;
  if ClientName <> '' then
    Move(ClientName[1], I2c.ClientName[0], Length(ClientName));
  Gpio := Default(TAbiGrantGpioDescription);
  Gpio.Size := SizeOf(Gpio);
  SetLength(Memory, Size);
  if Size > 0 then
    for Index := 0 to Size - 1 do
      Memory[Index] := Byte(Index * 7 + 3);
  Power := GrantPowerD0;
  AddressCount := 1;
  BankSize := 256;
end;

destructor TModelI2cBus.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FInterrupts) do
    FInterrupts[Index].Free;
  FNotify.Free;
  FLog.Free;
  inherited Destroy;
end;

procedure TModelI2cBus.Note(const Text: string);
begin
  FLog.Add(Text);
end;

function TModelI2cBus.BankStart: LongWord;
begin
  Result := FAddressIndex * BankSize;
end;

function TModelI2cBus.AtText: string;
begin
  Result := '';
  if FAddressIndex > 0 then
    Result := Format(' at %d', [FAddressIndex]);
end;

function TModelI2cBus.Check(Wanted: LongWord): LongInt;
begin
  { The relay's policy: an address the grant has not claimed. }
  if FAddressIndex >= AddressCount then
    Exit(ErrorAccessDenied);
  if (I2c.Functionality and Wanted) = 0 then
    Exit(ErrorUnsupported);
  Inc(Transfers);
  if FailNext > 0 then
  begin
    Dec(FailNext);
    { An EEPROM busy writing does not answer its address. }
    Exit(ErrorNoSuchAddress);
  end;
  Result := ErrorNone;
end;

function TModelI2cBus.ReadMemory(Count: LongWord): TBytes;
var
  Index: LongWord;
begin
  Result := nil;
  SetLength(Result, Count);
  if Count = 0 then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    if Length(Memory) = 0 then
      Result[Index] := $FF
    else
      Result[Index] := Memory[Position mod LongWord(Length(Memory))];
    Inc(Position);
  end;
  if Length(Memory) > 0 then
    Position := Position mod LongWord(Length(Memory));
end;

procedure TModelI2cBus.AddMethod(const Name: string; Value: QWord);
begin
  SetLength(Methods, Length(Methods) + 1);
  Methods[High(Methods)].Name := Name;
  Methods[High(Methods)].Answer := Default(TAcpiResult);
  Methods[High(Methods)].Answer.Kind := GrantAcpiInteger;
  Methods[High(Methods)].Answer.Integer := Value;
end;

procedure TModelI2cBus.Notify(Value: LongWord);
begin
  SetLength(Notifications, Length(Notifications) + 1);
  Notifications[High(Notifications)] := Value;
  if FNotify <> nil then
    Inc(FNotify.Pending);
end;

function TModelI2cBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Description := Default(TAbiGrantDescription);
  Description.Size := SizeOf(Description);
  Result := ErrorNone;
end;

function TModelI2cBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Value := 0;
  Result := ErrorUnsupported;
end;

function TModelI2cBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  Result := ErrorUnsupported;
end;

function TModelI2cBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
var
  Model: TModelInterrupt;
begin
  Interrupt := nil;
  if Index >= I2c.InterruptCount then
    Exit(ErrorInvalidArgument);
  Model := TModelInterrupt.Create;
  Model.Index := Index;
  SetLength(FInterrupts, Length(FInterrupts) + 1);
  FInterrupts[High(FInterrupts)] := Model;
  Interrupt := Model;
  Note(Format('connect interrupt %d', [Index]));
  Result := ErrorNone;
end;

function TModelI2cBus.DescribeI2c(out Description: TAbiGrantI2cDescription): LongInt;
begin
  Description := I2c;
  Description.AddressCount := Word(AddressCount);
  Result := ErrorNone;
end;

function TModelI2cBus.ClaimAddresses(Count, Shift: LongWord; out Addresses: TI2cAddressList): LongInt;
var
  Index, Other: LongInt;
  Address: LongWord;
begin
  Addresses := nil;
  Note(Format('claim %d addresses shift %d', [Count, Shift]));
  if (Count = 0) or (Count > DriverI2cMaximumAddresses) or (Shift > 3) then
    Exit(ErrorInvalidArgument);
  SetLength(Addresses, Count);
  Addresses[0] := I2c.Address;
  for Index := 1 to LongInt(Count) - 1 do
  begin
    Address := LongWord(I2c.Address) + (LongWord(Index) shl Shift);
    if (Address = 0) or (Address > $7F) then
    begin
      Addresses := nil;
      Exit(ErrorInvalidArgument);
    end;
    for Other := 0 to High(BusyAddresses) do
      if BusyAddresses[Other] = Address then
      begin
        Addresses := nil;
        Exit(ErrorBusy);
      end;
    Addresses[Index] := Word(Address);
  end;
  AddressCount := Count;
  Result := ErrorNone;
end;

function TModelI2cBus.Transfer(const WriteData: TBytes; ReadLength: LongWord; out ReadData: TBytes): LongInt;
var
  Index: LongInt;
  First: LongInt;
begin
  ReadData := nil;
  Note(Format('i2c write %d read %d', [Length(WriteData), ReadLength]) + AtText);
  Result := Check(DriverI2cFunctionI2c);
  if Result <> ErrorNone then
    Exit;
  First := 0;
  if Length(WriteData) > 0 then
  begin
    if SixteenBitAddress and (Length(WriteData) >= 2) then
    begin
      Position := BankStart + ((LongWord(WriteData[0]) shl 8) or WriteData[1]);
      First := 2;
    end
    else
    begin
      Position := BankStart + WriteData[0];
      First := 1;
    end;
    for Index := First to High(WriteData) do
      if Length(Memory) > 0 then
      begin
        Memory[Position mod LongWord(Length(Memory))] := WriteData[Index];
        Inc(Position);
      end;
  end;
  if ReadLength > 0 then
    ReadData := ReadMemory(ReadLength);
end;

function TModelI2cBus.Smbus(Protocol: LongWord; IsRead: Boolean; Command: Byte; var Data: TBytes): LongInt;
var
  Wanted: LongWord;
  Count: LongWord;
  Block: TBytes;
begin
  Note(Format('smbus %d %s command %d', [Protocol, BoolToStr(IsRead, 'read', 'write'), Command]) + AtText);
  case Protocol of
    DriverSmbusByte: Wanted := DriverI2cFunctionSmbusByte;
    DriverSmbusByteData: Wanted := DriverI2cFunctionSmbusByteData;
    DriverSmbusWordData: Wanted := DriverI2cFunctionSmbusWordData;
    DriverSmbusI2cBlockData:
      if IsRead then
        Wanted := DriverI2cFunctionSmbusReadI2cBlock
      else
        Wanted := DriverI2cFunctionSmbusWriteI2cBlock;
  else
    Exit(ErrorUnsupported);
  end;
  Result := Check(Wanted);
  if Result <> ErrorNone then
    Exit;
  if Protocol <> DriverSmbusByte then
    Position := BankStart + Command;
  case Protocol of
    DriverSmbusByte:
      if IsRead then
        Data := ReadMemory(1)
      else
        Position := BankStart + Command;
    DriverSmbusByteData:
      if IsRead then
        Data := ReadMemory(1)
      else if (Length(Data) >= 1) and (Length(Memory) > 0) then
        Memory[Position mod LongWord(Length(Memory))] := Data[0];
    DriverSmbusWordData:
      if IsRead then
        Data := ReadMemory(2);
    DriverSmbusI2cBlockData:
      if IsRead then
      begin
        if (Length(Data) < 1) or (Data[0] = 0) or (Data[0] > DriverSmbusBlockMaximum) then
          Exit(ErrorInvalidArgument);
        Count := Data[0];
        Block := ReadMemory(Count);
        SetLength(Data, Count + 1);
        Data[0] := Byte(Count);
        Move(Block[0], Data[1], Count);
      end;
  end;
end;

function TModelI2cBus.DescribeGpio(out Description: TAbiGrantGpioDescription): LongInt;
begin
  Description := Gpio;
  Result := ErrorNone;
end;

function TModelI2cBus.GpioRead(Index: LongWord; out Level: Boolean): LongInt;
begin
  Level := False;
  if Index >= Gpio.Count then
    Exit(ErrorInvalidArgument);
  Level := GpioLevels[Index];
  Result := ErrorNone;
end;

function TModelI2cBus.GpioWrite(Index: LongWord; Level: Boolean): LongInt;
begin
  if (Index >= Gpio.Count) or not GpioOutputs[Index] then
    Exit(ErrorAccessDenied);
  GpioLevels[Index] := Level;
  Note(Format('gpio %d %d', [Index, Ord(Level)]));
  Result := ErrorNone;
end;

function TModelI2cBus.GpioDirection(Index: LongWord; Output, Level: Boolean): LongInt;
begin
  if Index >= Gpio.Count then
    Exit(ErrorInvalidArgument);
  if Output and ((Gpio.Lines[Index].Flags and GrantGpioInputOnly) <> 0) then
    Exit(ErrorAccessDenied);
  GpioOutputs[Index] := Output;
  if Output then
    GpioLevels[Index] := Level;
  Result := ErrorNone;
end;

function TModelI2cBus.EvaluateMethod(const Method: string; ArgumentKind: LongWord; ArgumentInteger: QWord;
  const Argument: TBytes; out Answer: TAcpiResult): LongInt;
var
  Index: LongInt;
begin
  Answer := Default(TAcpiResult);
  Note('acpi ' + Method);
  for Index := 0 to High(Methods) do
    if Methods[Index].Name = Method then
    begin
      Inc(Methods[Index].Calls);
      Answer := Methods[Index].Answer;
      Exit(ErrorNone);
    end;
  Result := ErrorAccessDenied;
end;

function TModelI2cBus.EvaluateDsm(const Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord; ArgumentKind: LongWord;
  ArgumentInteger: QWord; const Argument: TBytes; out Answer: TAcpiResult): LongInt;
begin
  Answer := Default(TAcpiResult);
  Note(Format('acpi _DSM %d', [FunctionIndex]));
  if not CompareMem(@Uuid[0], @DsmUuid[0], 16) or (FunctionIndex > 63) then
    Exit(ErrorAccessDenied);
  if FunctionIndex = 0 then
  begin
    Answer.Kind := GrantAcpiBuffer;
    SetLength(Answer.Data, 1);
    Answer.Data[0] := Byte(DsmFunctions or 1);
    Exit(ErrorNone);
  end;
  if (DsmFunctions and (QWord(1) shl FunctionIndex)) = 0 then
    Exit(ErrorAccessDenied);
  Answer.Kind := GrantAcpiInteger;
  Answer.Integer := FunctionIndex * 16;
  Result := ErrorNone;
end;

function TModelI2cBus.ConnectNotify(out Interrupt: TDeviceInterrupt): LongInt;
begin
  if FNotify = nil then
    FNotify := TModelInterrupt.Create;
  FNotify.Index := High(LongWord);
  Interrupt := FNotify;
  Result := ErrorNone;
end;

function TModelI2cBus.TakeNotifications(out Values: TLongWordArray; out Lost: LongWord): LongInt;
begin
  Values := Copy(Notifications);
  Notifications := nil;
  Lost := 0;
  Result := ErrorNone;
end;

function TModelI2cBus.SetPower(State: LongWord): LongInt;
begin
  if not (State in [GrantPowerD0, GrantPowerD3]) then
    Exit(ErrorInvalidArgument);
  Power := State;
  Note(Format('power D%d', [State]));
  Result := ErrorNone;
end;

end.
