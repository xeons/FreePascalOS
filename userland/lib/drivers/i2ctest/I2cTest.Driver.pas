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
  The i2ctest package's driver (a test driver: taken only with
  driver.test=i2c): the I2C device the user-mode driver test's SSDT
  declares (FPOS0001, \_SB.TST0: QEMU's SMBus EEPROM at 50 on the ICH9
  SMBus, a GPIO line and a GPIO interrupt of the GPIO simulator, methods
  of its own), driven through every grant U4 has, each step logged as
  "i2ctest: ..." for make i2c-user-mode-driver-test:

  - SMBus: a byte written at command 10 and read back; a plain I2C
    transfer (the i801 has none: refused, unsupported); a word read.
  - GPIO: the GpioIo line made an output, written high and read back;
    the GpioInt line connected as an interrupt object, each interrupt
    logged and counted.
  - ACPI: TSTM(5) (granted: 1005), SECR and _STA (not: refused), _DSM
    function 1 of the test UUID (granted) and 2 (not), the device's
    power D3 then D0, notifications connected and NTFY evaluated (its
    Notify (TST0, 0x80) logged as it comes).
  - Its class device (/dev/i2ctestN, the test class): a control
    DriverControlI2cTestCounters answers interrupts (low 32 bits) and
    notifications (high 32); a read answers the byte at command 10.
}
unit I2cTest.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.Objects,
  Driver.I2cBus;

const
  DriverControlI2cTestCounters = 1;
  { The SSDT's _DSM UUID. }
  I2cTestDsmUuid = '6E3A2C91-5B1D-4F7A-9C2E-0F4B8D7A1C35';

type
  TI2cTestDriver = class(TDriver)
  private
    FI2c: TI2cDeviceBus;
    FGpioInterrupt: TDeviceInterrupt;
    FNotify: TDeviceInterrupt;
    FInterrupts: QWord;
    FNotifications: QWord;
    FOutputLine: LongInt;
    procedure Say(const Text: string);
    procedure TrySmbus;
    procedure TryGpio;
    procedure TryAcpi;
    function Evaluate(const Method: string; Argument: QWord): string;
  public
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord); override;
    function InterruptCount: LongInt; override;
    function InterruptAt(Index: LongInt): TDeviceInterrupt; override;
  end;

implementation

destructor TI2cTestDriver.Destroy;
begin
  FGpioInterrupt.Free;
  FNotify.Free;
  inherited Destroy;
end;

function TI2cTestDriver.Name: string;
begin
  Result := 'i2ctest';
end;

function TI2cTestDriver.Version: string;
begin
  Result := '1.0.0';
end;

procedure TI2cTestDriver.Say(const Text: string);
begin
  WriteLn(StdErr, 'i2ctest: ', Text);
end;

function TI2cTestDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is TI2cDeviceBus) then
    Exit(ErrorInvalidArgument);
  FI2c := TI2cDeviceBus(DeviceBus);
  FOutputLine := -1;
end;

procedure TI2cTestDriver.TrySmbus;
var
  Value: LongInt;
  Data: TBytes;
  Status: LongInt;
begin
  Status := -FI2c.WriteByteData($10, $5A);
  Value := FI2c.ReadByteData($10);
  if (Status = 0) and (Value >= 0) then
    Say('smbus byte data ' + IntToHex(Value, 2))
  else
    Say(Format('smbus byte data failed (error %d, %d)', [-Status, Value]));
  SetLength(Data, 1);
  Data[0] := 0;
  Status := FI2c.Transfer(Data, 1, Data);
  Say(Format('plain I2C transfer: error %d', [Status]));
  Value := FI2c.ReadWordData($10);
  if Value >= 0 then
    Say('smbus word data ' + IntToHex(Value, 4))
  else
    Say(Format('smbus word data failed (error %d)', [-Value]));
end;

procedure TI2cTestDriver.TryGpio;
var
  Description: TAbiGrantGpioDescription;
  Index: LongInt;
  Level: Boolean;
  Status: LongInt;
begin
  Status := FI2c.DescribeGpio(Description);
  if Status <> ErrorNone then
  begin
    Say(Format('no GPIO lines (error %d)', [Status]));
    Exit;
  end;
  Say(Format('%d GPIO lines', [Description.Count]));
  for Index := 0 to LongInt(Description.Count) - 1 do
    if (Index <= High(Description.Lines)) and (Description.Lines[Index].Kind = GrantGpioIo) then
    begin
      FOutputLine := Index;
      Status := FI2c.GpioDirection(Index, True, False);
      if Status = ErrorNone then
        Status := FI2c.GpioWrite(Index, True);
      if Status = ErrorNone then
        Status := FI2c.GpioRead(Index, Level);
      if Status = ErrorNone then
        Say(Format('gpio %d output 1 reads %d', [Index, Ord(Level)]))
      else
        Say(Format('gpio %d failed (error %d)', [Index, Status]));
    end
    else if Index <= High(Description.Lines) then
    begin
      Status := FI2c.GpioRead(Index, Level);
      Say(Format('gpio %d is an interrupt line: read refused (error %d)', [Index, Status]));
    end;
  Status := FI2c.ConnectInterrupt(0, FGpioInterrupt);
  if Status = ErrorNone then
    Say('gpio interrupt connected')
  else
    Say(Format('gpio interrupt not connected (error %d)', [Status]));
end;

function TI2cTestDriver.Evaluate(const Method: string; Argument: QWord): string;
var
  Answer: TAcpiResult;
  Status: LongInt;
  Kind: LongWord;
begin
  if Argument = High(QWord) then
    Kind := GrantAcpiNone
  else
    Kind := GrantAcpiInteger;
  Status := FI2c.EvaluateMethod(Method, Kind, Argument, nil, Answer);
  if Status <> ErrorNone then
    Exit(Format('%s refused (error %d)', [Method, Status]));
  Result := Format('%s %x', [Method, Answer.Integer]);
end;

procedure TI2cTestDriver.TryAcpi;
var
  Uuid: TAcpiUuid;
  Answer: TAcpiResult;
  Status: LongInt;
begin
  Say(Evaluate('TSTM', 5));
  Say(Evaluate('SECR', High(QWord)));
  Say(Evaluate('_STA', High(QWord)));
  ParseAcpiUuid(I2cTestDsmUuid, Uuid);
  Status := FI2c.EvaluateDsm(Uuid, 1, 1, GrantAcpiNone, 0, nil, Answer);
  if Status = ErrorNone then
    Say(Format('_DSM 1 %x', [Answer.Integer]))
  else
    Say(Format('_DSM 1 refused (error %d)', [Status]));
  Status := FI2c.EvaluateDsm(Uuid, 1, 2, GrantAcpiNone, 0, nil, Answer);
  if Status = ErrorNone then
    Say(Format('_DSM 2 %x', [Answer.Integer]))
  else
    Say(Format('_DSM 2 refused (error %d)', [Status]));
  Say(Format('power D3 %d, D0 %d', [FI2c.SetPower(GrantPowerD3), FI2c.SetPower(GrantPowerD0)]));
  Status := FI2c.ConnectNotify(FNotify);
  if Status = ErrorNone then
    Say('notifications connected')
  else
    Say(Format('notifications not connected (error %d)', [Status]));
  Say(Evaluate('NTFY', High(QWord)));
end;

function TI2cTestDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Description: TAbiGrantI2cDescription;
begin
  Classes := Default(TClassDeviceList);
  Result := FI2c.DescribeI2c(Description);
  if Result <> ErrorNone then
    Exit;
  Description.BusName[High(Description.BusName)] := #0;
  Description.AcpiPath[High(Description.AcpiPath)] := #0;
  Say(Format('address %x on %s (%s), %s', [Description.Address, StrPas(@Description.BusName[0]),
    FunctionalityText(Description.Functionality), StrPas(@Description.AcpiPath[0])]));
  TrySmbus;
  TryGpio;
  TryAcpi;
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassTest;
  Result := ErrorNone;
end;

procedure TI2cTestDriver.StartRequest(const Request: TDriverRequest);
var
  Value: LongInt;
begin
  case Request.Entry.Operation of
    DriverRequestRead:
      begin
        Value := FI2c.ReadByteData($10);
        if Value < 0 then
          Complete(Request, -Value, 0)
        else if (Request.Data = nil) or (Request.Entry.BufferLength = 0) then
          Complete(Request, ErrorNone, 0)
        else
        begin
          Request.Data^ := Byte(Value);
          Complete(Request, ErrorNone, 1);
        end;
      end;
    DriverRequestControl:
      if Request.Entry.Code = DriverControlI2cTestCounters then
        Complete(Request, ErrorNone, Int64((FNotifications shl 32) or (FInterrupts and $FFFFFFFF)))
      else
        Complete(Request, ErrorUnsupported, 0);
  else
    Complete(Request, ErrorUnsupported, 0);
  end;
end;

procedure TI2cTestDriver.Cancel(RequestId: QWord);
begin
end;

procedure TI2cTestDriver.InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord);
var
  Values: TLongWordArray;
  Lost: LongWord;
  Index: LongInt;
begin
  if Interrupt = FNotify then
  begin
    if FI2c.TakeNotifications(Values, Lost) = ErrorNone then
      for Index := 0 to High(Values) do
      begin
        Inc(FNotifications);
        Say(Format('notification %x', [Values[Index]]));
      end;
  end
  else
  begin
    Inc(FInterrupts, Count);
    Say(Format('gpio interrupt (%d so far)', [FInterrupts]));
  end;
  Interrupt.Acknowledge;
end;

function TI2cTestDriver.InterruptCount: LongInt;
begin
  Result := 0;
  if FGpioInterrupt <> nil then
    Inc(Result);
  if FNotify <> nil then
    Inc(Result);
end;

function TI2cTestDriver.InterruptAt(Index: LongInt): TDeviceInterrupt;
begin
  Result := nil;
  if (Index = 0) and (FGpioInterrupt <> nil) then
    Result := FGpioInterrupt
  else if FNotify <> nil then
    Result := FNotify;
end;

end.
