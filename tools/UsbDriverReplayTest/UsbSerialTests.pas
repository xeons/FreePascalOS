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
  The usb-serial package on modelled adapters (part of make
  usb-driver-replay-test):

    - the rates: FTDI's divisors (232AM, 232BM, 2232H and which a chip
      uses), CH34x's prescaler and divisor (with and without the
      limited prescaler) and the CP210x's rates (AN205's quantising,
      the 48 MHz arithmetic), each compared with what Linux's
      ftdi_sio.c, ch341.c and cp210x.c compute for the same rates
      (BaudChecks: printed by Linux's own functions, compiled on the
      host);
    - FTDI (an FT232R, an FT2232H's second port): the port published,
      open, settings, modem outputs, break, purge as the vendor
      requests Linux sends, the status bytes taken out of the bulk IN
      packets (modem inputs, errors), a transmit write on bulk OUT,
      settings the chip lacks refused, close, unplug;
    - CP210x (a CP2102): the part number, IFC_ENABLE, the rate
      quantised, the line control, the flow record read and written
      back with DTR, RTS and RTS/CTS, the modem inputs polled;
    - CH34x (version 31h): the probe's register writes, a rate, the
      line control, flow, the modem outputs inverted, the inverted
      modem inputs of the interrupt endpoint, break by read, change,
      write;
    - PL2303: the type from the device descriptor and the HX status
      read (H, HX, HXD, TA, TB, the G chips), the rates encoded as
      Linux does (direct, the divisor, the TA's and TB's divisor), the
      HX's start sequence, the pipes reset, SET_LINE_CODING, flow
      control read, changed and written (register 0, or 0Ah on a G
      chip), the modem outputs and break, the status byte;
    - CDC ACM: the data interface found through the union descriptor,
      SET_LINE_CODING, SET_CONTROL_LINE_STATE, SEND_BREAK, SERIAL_STATE
      notifications, RTS/CTS refused;
    - the grant's policy: vendor requests to the device allowed only
      with GrantUsbVendorDeviceRequests.
}
unit UsbSerialTests;

{$mode objfpc}{$H+}

interface

procedure TestUsbSerial;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  SerialLineSettings,
  TestChecks,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Driver.UsbReplay,
  Relay.UsbPolicy,
  UsbSerial.Chip,
  UsbSerial.Ftdi,
  UsbSerial.Cp210x,
  UsbSerial.Ch34x,
  UsbSerial.Pl2303,
  UsbSerial.CdcAcm,
  UsbSerial.Driver,
  UsbDriverHarness;

type
  TBaudCheck = record
    Baud: LongWord;
    { $FFFFFFFF: the chip cannot make it. }
    Ftdi232am, Ftdi232bm, Ftdi2232h: LongWord;
    { -1: out of range. }
    Ch34x, Ch34xLimited: LongInt;
    Cp210xActual, Cp210xQuantised: LongWord;
  end;

const
  BaudChecks: array[0..51] of TBaudCheck = (
    (Baud: 50; Ftdi232am: $EA60; Ftdi232bm: $EA60; Ftdi2232h: $EA60; Ch34x: 5632; Ch34xLimited: 5632; Cp210xActual: 50; Cp210xQuantised: 300),
    (Baud: 75; Ftdi232am: $9C40; Ftdi232bm: $9C40; Ftdi2232h: $9C40; Ch34x: 25600; Ch34xLimited: 25600; Cp210xActual: 75; Cp210xQuantised: 300),
    (Baud: 110; Ftdi232am: $6A88; Ftdi232bm: $1EA88; Ftdi2232h: $1EA88; Ch34x: 11012; Ch34xLimited: 38144; Cp210xActual: 110; Cp210xQuantised: 300),
    (Baud: 134; Ftdi232am: $5774; Ftdi232bm: $5774; Ftdi2232h: $5774; Ch34x: 20740; Ch34xLimited: 43264; Cp210xActual: 134; Cp210xQuantised: 300),
    (Baud: 150; Ftdi232am: $4E20; Ftdi232bm: $4E20; Ftdi2232h: $4E20; Ch34x: 45568; Ch34xLimited: 45568; Cp210xActual: 150; Cp210xQuantised: 300),
    (Baud: 183; Ftdi232am: $4009; Ftdi232bm: $4009; Ftdi2232h: $4009; Ch34x: 49152; Ch34xLimited: 49152; Cp210xActual: 182; Cp210xQuantised: 300),
    (Baud: 200; Ftdi232am: $3A98; Ftdi232bm: $3A98; Ftdi2232h: $3A98; Ch34x: 35588; Ch34xLimited: 50432; Cp210xActual: 200; Cp210xQuantised: 300),
    (Baud: 300; Ftdi232am: $2710; Ftdi232bm: $2710; Ftdi2232h: $2710; Ch34x: 55552; Ch34xLimited: 55552; Cp210xActual: 300; Cp210xQuantised: 300),
    (Baud: 365; Ftdi232am: $E01B; Ftdi232bm: $E01B; Ftdi2232h: $E01B; Ch34x: 57344; Ch34xLimited: 57344; Cp210xActual: 365; Cp210xQuantised: 600),
    (Baud: 366; Ftdi232am: $6004; Ftdi232bm: $1A004; Ftdi2232h: $1A004; Ch34x: 57344; Ch34xLimited: 57344; Cp210xActual: 365; Cp210xQuantised: 600),
    (Baud: 600; Ftdi232am: $1388; Ftdi232bm: $1388; Ftdi2232h: $1388; Ch34x: 25601; Ch34xLimited: 25601; Cp210xActual: 600; Cp210xQuantised: 600),
    (Baud: 1200; Ftdi232am: $9C4; Ftdi232bm: $9C4; Ftdi2232h: $22710; Ch34x: 45569; Ch34xLimited: 45569; Cp210xActual: 1200; Cp210xQuantised: 1200),
    (Baud: 1800; Ftdi232am: $4682; Ftdi232bm: $14682; Ftdi2232h: $35A0A; Ch34x: 52225; Ch34xLimited: 52225; Cp210xActual: 1800; Cp210xQuantised: 1800),
    (Baud: 2400; Ftdi232am: $4E2; Ftdi232bm: $4E2; Ftdi2232h: $21388; Ch34x: 55553; Ch34xLimited: 55553; Cp210xActual: 2400; Cp210xQuantised: 2400),
    (Baud: 4000; Ftdi232am: $2EE; Ftdi232bm: $2EE; Ftdi2232h: $20BB8; Ch34x: 17410; Ch34xLimited: 17410; Cp210xActual: 4000; Cp210xQuantised: 4000),
    (Baud: 4800; Ftdi232am: $271; Ftdi232bm: $271; Ftdi2232h: $209C4; Ch34x: 25602; Ch34xLimited: 25602; Cp210xActual: 4800; Cp210xQuantised: 4800),
    (Baud: 7200; Ftdi232am: $41A0; Ftdi232bm: $141A0; Ftdi2232h: $34682; Ch34x: 38914; Ch34xLimited: 38914; Cp210xActual: 7200; Cp210xQuantised: 7200),
    (Baud: 9600; Ftdi232am: $4138; Ftdi232bm: $4138; Ftdi2232h: $204E2; Ch34x: 45570; Ch34xLimited: 45570; Cp210xActual: 9600; Cp210xQuantised: 9600),
    (Baud: 14400; Ftdi232am: $80D0; Ftdi232bm: $100D0; Ftdi2232h: $30341; Ch34x: 52226; Ch34xLimited: 52226; Cp210xActual: 14397; Cp210xQuantised: 14400),
    (Baud: 19200; Ftdi232am: $809C; Ftdi232bm: $809C; Ftdi2232h: $20271; Ch34x: 55554; Ch34xLimited: 55554; Cp210xActual: 19200; Cp210xQuantised: 19200),
    (Baud: 28800; Ftdi232am: $C068; Ftdi232bm: $C068; Ftdi2232h: $341A0; Ch34x: 12291; Ch34xLimited: 12291; Cp210xActual: 28811; Cp210xQuantised: 28800),
    (Baud: 31250; Ftdi232am: $60; Ftdi232bm: $60; Ftdi2232h: $20180; Ch34x: 16387; Ch34xLimited: 16387; Cp210xActual: 31250; Cp210xQuantised: 38400),
    (Baud: 38400; Ftdi232am: $C04E; Ftdi232bm: $C04E; Ftdi2232h: $24138; Ch34x: 25603; Ch34xLimited: 25603; Cp210xActual: 38400; Cp210xQuantised: 38400),
    (Baud: 56000; Ftdi232am: $4035; Ftdi232bm: $14035; Ftdi2232h: $280D6; Ch34x: 38147; Ch34xLimited: 38147; Cp210xActual: 55944; Cp210xQuantised: 56000),
    (Baud: 57600; Ftdi232am: $C034; Ftdi232bm: $C034; Ftdi2232h: $300D0; Ch34x: 38915; Ch34xLimited: 38915; Cp210xActual: 57553; Cp210xQuantised: 57600),
    (Baud: 64000; Ftdi232am: $2F; Ftdi232bm: $1C02E; Ftdi2232h: $240BB; Ch34x: 41475; Ch34xLimited: 41475; Cp210xActual: 64000; Cp210xQuantised: 64000),
    (Baud: 76800; Ftdi232am: $C027; Ftdi232bm: $C027; Ftdi2232h: $2809C; Ch34x: 45571; Ch34xLimited: 45571; Cp210xActual: 76677; Cp210xQuantised: 76800),
    (Baud: 100000; Ftdi232am: $1E; Ftdi232bm: $1E; Ftdi2232h: $20078; Ch34x: 50179; Ch34xLimited: 50179; Cp210xActual: 100000; Cp210xQuantised: 115200),
    (Baud: 115200; Ftdi232am: $1A; Ftdi232bm: $1A; Ftdi2232h: $2C068; Ch34x: 52227; Ch34xLimited: 52227; Cp210xActual: 115384; Cp210xQuantised: 115200),
    (Baud: 128000; Ftdi232am: $4017; Ftdi232bm: $4017; Ftdi2232h: $3805D; Ch34x: 53507; Ch34xLimited: 53507; Cp210xActual: 127659; Cp210xQuantised: 128000),
    (Baud: 153600; Ftdi232am: $4013; Ftdi232bm: $4013; Ftdi2232h: $2C04E; Ch34x: 55555; Ch34xLimited: 55555; Cp210xActual: 153846; Cp210xQuantised: 153600),
    (Baud: 230400; Ftdi232am: $D; Ftdi232bm: $D; Ftdi2232h: $2C034; Ch34x: 58883; Ch34xLimited: 58883; Cp210xActual: 230769; Cp210xQuantised: 230400),
    (Baud: 250000; Ftdi232am: $C; Ftdi232bm: $C; Ftdi2232h: $20030; Ch34x: 59395; Ch34xLimited: 59395; Cp210xActual: 250000; Cp210xQuantised: 250000),
    (Baud: 256000; Ftdi232am: $400B; Ftdi232bm: $1800B; Ftdi2232h: $3C02E; Ch34x: 53511; Ch34xLimited: 53511; Cp210xActual: 255319; Cp210xQuantised: 256000),
    (Baud: 460800; Ftdi232am: $4006; Ftdi232bm: $4006; Ftdi2232h: $2001A; Ch34x: 62211; Ch34xLimited: 62211; Cp210xActual: 461538; Cp210xQuantised: 460800),
    (Baud: 500000; Ftdi232am: $6; Ftdi232bm: $6; Ftdi2232h: $20018; Ch34x: 62467; Ch34xLimited: 62467; Cp210xActual: 500000; Cp210xQuantised: 500000),
    (Baud: 576000; Ftdi232am: $8005; Ftdi232bm: $8005; Ftdi2232h: $3C014; Ch34x: 60167; Ch34xLimited: 60167; Cp210xActual: 571428; Cp210xQuantised: 576000),
    (Baud: 921600; Ftdi232am: $8003; Ftdi232bm: $8003; Ftdi2232h: $2000D; Ch34x: 62215; Ch34xLimited: 62215; Cp210xActual: 923076; Cp210xQuantised: 921600),
    (Baud: 1000000; Ftdi232am: $3; Ftdi232bm: $3; Ftdi2232h: $2000C; Ch34x: 64003; Ch34xLimited: 64003; Cp210xActual: 1000000; Cp210xQuantised: 1000000),
    (Baud: 1152000; Ftdi232am: $4002; Ftdi232bm: $14002; Ftdi2232h: $3000A; Ch34x: 64259; Ch34xLimited: 64259; Cp210xActual: 1142857; Cp210xQuantised: 1152000),
    (Baud: 1500000; Ftdi232am: $2; Ftdi232bm: $2; Ftdi2232h: $20008; Ch34x: 64515; Ch34xLimited: 64515; Cp210xActual: 1500000; Cp210xQuantised: 1500000),
    (Baud: 2000000; Ftdi232am: $4001; Ftdi232bm: $1; Ftdi2232h: $20006; Ch34x: 64771; Ch34xLimited: 64771; Cp210xActual: 2000000; Cp210xQuantised: 2000000),
    (Baud: 2500000; Ftdi232am: $8001; Ftdi232bm: $8001; Ftdi2232h: $38004; Ch34x: 64771; Ch34xLimited: 64771; Cp210xActual: 2400000; Cp210xQuantised: 2500000),
    (Baud: 3000000; Ftdi232am: $0; Ftdi232bm: $0; Ftdi2232h: $20004; Ch34x: 65027; Ch34xLimited: 65027; Cp210xActual: 3000000; Cp210xQuantised: 3000000),
    (Baud: 3500000; Ftdi232am: $FFFFFFFF; Ftdi232bm: $FFFFFFFF; Ftdi2232h: $30003; Ch34x: -1; Ch34xLimited: -1; Cp210xActual: 3428571; Cp210xQuantised: 3500000),
    (Baud: 4000000; Ftdi232am: $FFFFFFFF; Ftdi232bm: $FFFFFFFF; Ftdi2232h: $20003; Ch34x: -1; Ch34xLimited: -1; Cp210xActual: 4000000; Cp210xQuantised: 4000000),
    (Baud: 6000000; Ftdi232am: $FFFFFFFF; Ftdi232bm: $FFFFFFFF; Ftdi2232h: $20002; Ch34x: -1; Ch34xLimited: -1; Cp210xActual: 6000000; Cp210xQuantised: 6000000),
    (Baud: 12000000; Ftdi232am: $FFFFFFFF; Ftdi232bm: $FFFFFFFF; Ftdi2232h: $20000; Ch34x: -1; Ch34xLimited: -1; Cp210xActual: 12000000; Cp210xQuantised: 12000000),
    (Baud: 1234; Ftdi232am: $C97F; Ftdi232bm: $C97F; Ftdi2232h: $265FC; Ch34x: 46081; Ch34xLimited: 46081; Cp210xActual: 1233; Cp210xQuantised: 1800),
    (Baud: 12345; Ftdi232am: $F3; Ftdi232bm: $F3; Ftdi2232h: $203CC; Ch34x: 49922; Ch34xLimited: 49922; Cp210xActual: 12345; Cp210xQuantised: 14400),
    (Baud: 123456; Ftdi232am: $8018; Ftdi232bm: $8018; Ftdi2232h: $28061; Ch34x: 40711; Ch34xLimited: 40711; Cp210xActual: 123711; Cp210xQuantised: 128000),
    (Baud: 777777; Ftdi232am: $4; Ftdi232bm: $1C003; Ftdi2232h: $3000F; Ch34x: 61703; Ch34xLimited: 61703; Cp210xActual: 774193; Cp210xQuantised: 921600));

const
  { A request not completed (yet). }
  StatusPendingInTest = -9999;

type
  TModelAnswer = record
    RequestType, Request: Byte;
    Value: Word;
    Data: TBytes;
    Status: LongInt;
  end;

  { An adapter that keeps every control request and OUT transfer it is
    sent, and answers IN requests as told. }
  TSerialModel = class(TModelUsbBus)
  protected
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; override;
  public
    Controls: TStringList;
    Sent: TBytes;
    Answers: array of TModelAnswer;
    constructor Create(const Description: TAbiGrantUsbDescription);
    destructor Destroy; override;
    procedure AnswerWith(RequestType, Request: Byte; Value: Word; const Data: TBytes; Status: LongInt = ErrorNone);
    { The requests since Mark, "TT RR VVVV IIII[:data]" joined by spaces. }
    function Since(Mark: LongInt): string;
  end;

constructor TSerialModel.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create(Description);
  Controls := TStringList.Create;
end;

destructor TSerialModel.Destroy;
begin
  Controls.Free;
  inherited Destroy;
end;

procedure TSerialModel.AnswerWith(RequestType, Request: Byte; Value: Word; const Data: TBytes; Status: LongInt);
var
  Item: TModelAnswer;
begin
  Item.RequestType := RequestType;
  Item.Request := Request;
  Item.Value := Value;
  Item.Data := Data;
  Item.Status := Status;
  Insert(Item, Answers, Length(Answers));
end;

function TSerialModel.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
var
  Text: string;
  Index: LongInt;
begin
  Answer := nil;
  Result := ErrorNone;
  Text := LowerCase(Format('%.2x %.2x %.4x %.4x', [Byte(Setup), Byte(Setup shr 8), Word(Setup shr 16),
    Word(Setup shr 32)]));
  if ((Byte(Setup) and $80) = 0) and (Length(Data) > 0) then
    Text := Text + ':' + BytesToHex(Data);
  { The configuration read is the driver's start, not a request. }
  if not ((Byte(Setup) = $80) and (Byte(Setup shr 8) = 6)) then
    Controls.Add(Text);
  for Index := 0 to High(Answers) do
    if (Answers[Index].RequestType = Byte(Setup)) and (Answers[Index].Request = Byte(Setup shr 8)) and
       (Answers[Index].Value = Word(Setup shr 16)) then
    begin
      Answer := Copy(Answers[Index].Data);
      Exit(Answers[Index].Status);
    end;
  if (Byte(Setup) and $80) <> 0 then
    SetLength(Answer, Word(Setup shr 48));
end;

function TSerialModel.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
var
  Start: LongInt;
begin
  Start := Length(Sent);
  SetLength(Sent, Start + Length(Data));
  if Length(Data) > 0 then
    Move(Data[0], Sent[Start], Length(Data));
  Result := ErrorNone;
end;

function TSerialModel.Since(Mark: LongInt): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := Mark to Controls.Count - 1 do
  begin
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + Controls[Index];
  end;
end;

{ --- the rates ---------------------------------------------------------------- }

procedure TestRates;
var
  Index: LongInt;
  Check1: TBaudCheck;
  Divisor: LongWord;
  Value: Word;
  Wrong: string;
begin
  Wrong := '';
  for Index := 0 to High(BaudChecks) do
  begin
    Check1 := BaudChecks[Index];
    if Check1.Ftdi232am <> $FFFFFFFF then
    begin
      if not FtdiDivisorOf(Ftdi232A, Check1.Baud, Divisor) or (Divisor <> Check1.Ftdi232am) then
        Wrong := Wrong + Format(' 232am@%d', [Check1.Baud]);
    end
    else if FtdiDivisorOf(Ftdi232A, Check1.Baud, Divisor) then
      Wrong := Wrong + Format(' 232am-range@%d', [Check1.Baud]);
    if Check1.Ftdi232bm <> $FFFFFFFF then
    begin
      if not FtdiDivisorOf(Ftdi232R, Check1.Baud, Divisor) or (Divisor <> Check1.Ftdi232bm) then
        Wrong := Wrong + Format(' 232bm@%d', [Check1.Baud]);
    end
    else if FtdiDivisorOf(Ftdi232R, Check1.Baud, Divisor) then
      Wrong := Wrong + Format(' 232bm-range@%d', [Check1.Baud]);
    if Check1.Ftdi2232h <> $FFFFFFFF then
    begin
      if not FtdiDivisorOf(Ftdi232H, Check1.Baud, Divisor) or (Divisor <> Check1.Ftdi2232h) then
        Wrong := Wrong + Format(' 2232h@%d', [Check1.Baud]);
    end
    else if FtdiDivisorOf(Ftdi232H, Check1.Baud, Divisor) then
      Wrong := Wrong + Format(' 2232h-range@%d', [Check1.Baud]);
    if Check1.Ch34x >= 0 then
    begin
      if not Ch34xDivisorOf(Check1.Baud, False, Value) or (Value <> Check1.Ch34x) then
        Wrong := Wrong + Format(' ch34x@%d', [Check1.Baud]);
      if not Ch34xDivisorOf(Check1.Baud, True, Value) or (Value <> Check1.Ch34xLimited) then
        Wrong := Wrong + Format(' ch34x-limited@%d', [Check1.Baud]);
    end
    else if Ch34xDivisorOf(Check1.Baud, False, Value) then
      Wrong := Wrong + Format(' ch34x-range@%d', [Check1.Baud]);
    if Cp210xActualRate(Check1.Baud) <> Check1.Cp210xActual then
      Wrong := Wrong + Format(' cp210x-actual@%d', [Check1.Baud]);
    if (Check1.Baud < 1000000) and (Cp210xQuantisedRate(Check1.Baud) <> Check1.Cp210xQuantised) then
      Wrong := Wrong + Format(' cp210x-an205@%d', [Check1.Baud]);
  end;
  Check(Wrong = '', 'usb-serial: every rate as Linux computes it' + Wrong);
  Check(FtdiDivisorOf(FtdiSio, 9600, Divisor) and (Divisor = 5), 'usb-serial: the SIO''s 9600 is code 5');
  Check(not FtdiDivisorOf(FtdiSio, 14400, Divisor), 'usb-serial: the SIO has no 14400');
  Check(not FtdiDivisorOf(Ftdi232R, 3000001, Divisor), 'usb-serial: an FT232R stops at 3 Mbaud');
  Check(FtdiDivisorOf(Ftdi2232H, 12000000, Divisor) and not FtdiDivisorOf(Ftdi2232H, 12000001, Divisor),
    'usb-serial: an FT2232H goes to 12 Mbaud');
end;

{ --- running the driver ---------------------------------------------------------- }

type
  TSerialRun = class
  public
    Model: TSerialModel;
    Driver: TUsbSerialDriver;
    Completer: TListCompleter;
    Requests: TList;
    NextId: QWord;
    constructor Create(const Description: TAbiGrantUsbDescription);
    destructor Destroy; override;
    function Start: Boolean;
    function Ask(Operation, Code: LongWord; Value: Int64; BufferLength: LongWord): QWord;
    function Status(Id: QWord): LongInt;
    function Value(Id: QWord): Int64;
    function Data(Id: QWord): TBytes;
    function Event(Id: QWord): TAbiDriverSerialEvent;
    function Settings(Baud: LongWord; DataBits, Parity, StopBits, Flow: Byte): QWord;
    function Write(const Text: string): QWord;
  end;

constructor TSerialRun.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create;
  Model := TSerialModel.Create(Description);
  Driver := TUsbSerialDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  NextId := 100;
end;

destructor TSerialRun.Destroy;
var
  Index: LongInt;
begin
  Driver.Free;
  for Index := 0 to Requests.Count - 1 do
    TTestRequest(Requests[Index]).Free;
  Requests.Free;
  Completer.Free;
  Model.Free;
  inherited Destroy;
end;

function TSerialRun.Start: Boolean;
var
  Classes: TClassDeviceList;
begin
  Driver.Clock := @TestClock;
  Driver.Completer := Completer;
  Result := (Driver.AddDevice(Model, 'usb:1-3', 1, nil) = ErrorNone) and (Driver.StartDevice(Classes) = ErrorNone) and
    (Classes.Count = 1) and (Classes.Classes[0] = DriverClassSerial);
  Settle(Driver);
end;

function TSerialRun.Ask(Operation, Code: LongWord; Value: Int64; BufferLength: LongWord): QWord;
var
  Request: TTestRequest;
begin
  Inc(NextId);
  Result := NextId;
  Request := TTestRequest.Create(Result, Operation, Code, Value, BufferLength);
  Requests.Add(Request);
  Driver.StartRequest(Request.Request);
  Settle(Driver);
end;

function TSerialRun.Write(const Text: string): QWord;
var
  Request: TTestRequest;
begin
  Inc(NextId);
  Result := NextId;
  Request := TTestRequest.Create(Result, DriverRequestWrite, DriverControlSerialTransmit, 0, Length(Text));
  Move(Text[1], Request.Buffer[0], Length(Text));
  Requests.Add(Request);
  Driver.StartRequest(Request.Request);
  Settle(Driver);
end;

function TSerialRun.Status(Id: QWord): LongInt;
var
  Completion: TCompletion;
begin
  if Completer.Find(Id, Completion) then
    Result := Completion.Status
  else
    Result := StatusPendingInTest;
end;

function TSerialRun.Value(Id: QWord): Int64;
var
  Completion: TCompletion;
begin
  Result := -1;
  if Completer.Find(Id, Completion) then
    Result := Completion.Value;
end;

function TSerialRun.Data(Id: QWord): TBytes;
var
  Completion: TCompletion;
begin
  Result := nil;
  if Completer.Find(Id, Completion) and (Completion.Value > 0) then
    Result := Copy(Completion.Data, 0, Completion.Value);
end;

function TSerialRun.Event(Id: QWord): TAbiDriverSerialEvent;
var
  Completion: TCompletion;
begin
  Result := Default(TAbiDriverSerialEvent);
  if Completer.Find(Id, Completion) and (Length(Completion.Data) >= SizeOf(Result)) then
    Move(Completion.Data[0], Result, SizeOf(Result));
end;

function TSerialRun.Settings(Baud: LongWord; DataBits, Parity, StopBits, Flow: Byte): QWord;
var
  Line: TSerialLineSettings;
begin
  Line.BaudRate := Baud;
  Line.DataBits := DataBits;
  Line.Parity := Parity;
  Line.StopBits := StopBits;
  Line.FlowControl := Flow;
  Result := Ask(DriverRequestControl, DriverControlSerialSettings, Int64(EncodeSerialSettings(Line)), 0);
end;

function EventRead(Run: TSerialRun): QWord;
begin
  Result := Run.Ask(DriverRequestRead, DriverControlSerialEvent, 0, SizeOf(TAbiDriverSerialEvent));
end;

function ReceiveRead(Run: TSerialRun): QWord;
begin
  Result := Run.Ask(DriverRequestRead, DriverControlSerialReceive, 0, 4096);
end;

function AsText(const Data: TBytes): string;
begin
  SetLength(Result, Length(Data));
  if Length(Data) > 0 then
    Move(Data[0], Result[1], Length(Data));
end;

{ --- FTDI --------------------------------------------------------------------------- }

const
  FirstPacketText = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

function FtdiPacket(Modem, Line: Byte; const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, 2 + Length(Text));
  Result[0] := Modem;
  Result[1] := Line;
  if Text <> '' then
    Move(Text[1], Result[2], Length(Text));
end;

procedure TestFtdi;
var
  Run: TSerialRun;
  Description: TAbiGrantUsbDescription;
  Published, Status1, Status2, Receive, Request, Written: QWord;
  Mark: LongInt;
  Event: TAbiDriverSerialEvent;
begin
  Description := UsbInterface($0403, $6001, 0, $FF, $FF, $FF, [Endpoint($81, 2, 64), Endpoint($02, 2, 64)]);
  Description.Release := $0600;
  Run := TSerialRun.Create(Description);
  Check(Run.Start, 'ftdi: starts');
  Check(Run.Model.Since(0) = '40 09 0010 0000', 'ftdi: the latency timer set at the start');
  Published := EventRead(Run);
  Event := Run.Event(Published);
  Check((Run.Status(Published) = ErrorNone) and (Event.Kind = DriverSerialEventPublished) and
    (Event.SerialKind = SerialKindUsbFtdi) and (Event.MaximumBaud = 3000000) and
    (StrPas(@Event.Name[0]) = 'FTDI FT232R'), 'ftdi: an FT232R published');
  Mark := Run.Model.Controls.Count;
  Request := Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Check((Run.Status(Request) = ErrorNone) and (Run.Model.Since(Mark) = '40 00 0000 0000'), 'ftdi: open resets the SIO');
  Check(Run.Driver.BulkReadsWaiting = BulkReadsPosted, 'ftdi: bulk IN reads posted once open');
  Mark := Run.Model.Controls.Count;
  Request := Run.Settings(115200, 8, SerialParityNone, SerialStopBitsOne, SerialFlowRtsCts);
  Check((Run.Status(Request) = ErrorNone) and
    (Run.Model.Since(Mark) = '40 04 0008 0000 40 03 001a 0000 40 02 0000 0100'),
    'ftdi: 115200 8N1 RTS/CTS as SET_DATA, SET_BAUD_RATE, SET_FLOW_CTRL');
  Mark := Run.Model.Controls.Count;
  Request := Run.Settings(9600, 7, SerialParityEven, SerialStopBitsTwo, SerialFlowNone);
  Check(Run.Model.Since(Mark) = '40 04 1207 0000 40 03 4138 0000 40 02 0000 0000', 'ftdi: 9600 7E2');
  Mark := Run.Model.Controls.Count;
  Request := Run.Settings(9600, 5, SerialParityNone, SerialStopBitsOne, SerialFlowNone);
  Check((Run.Status(Request) = ErrorUnsupported) and (Run.Model.Controls.Count = Mark),
    'ftdi: 5 data bits are refused, nothing sent');
  Request := Run.Settings(4000000, 8, SerialParityNone, SerialStopBitsOne, SerialFlowNone);
  Check(Run.Status(Request) = ErrorUnsupported, 'ftdi: 4 Mbaud is refused on an FT232R');
  Mark := Run.Model.Controls.Count;
  Request := Run.Ask(DriverRequestControl, DriverControlSerialModemLines, SerialModemDtr or SerialModemRts, 0);
  Check(Run.Model.Since(Mark) = '40 01 0303 0000', 'ftdi: DTR and RTS on');
  Mark := Run.Model.Controls.Count;
  Request := Run.Ask(DriverRequestControl, DriverControlSerialBreak, 1, 0);
  Request := Run.Ask(DriverRequestControl, DriverControlSerialBreak, 0, 0);
  Check(Run.Model.Since(Mark) = '40 04 5207 0000 40 04 1207 0000', 'ftdi: break on and off in SET_DATA');
  Mark := Run.Model.Controls.Count;
  Request := Run.Ask(DriverRequestControl, DriverControlSerialPurge, SerialPurgeReceive or SerialPurgeTransmit, 0);
  Check(Run.Model.Since(Mark) = '40 00 0001 0000 40 00 0002 0000', 'ftdi: purges');
  Receive := ReceiveRead(Run);
  Status1 := EventRead(Run);
  Run.Model.SendReport($81, MakeBytes([$31, $60, Ord('h'), Ord('i')]));
  Settle(Run.Driver);
  Check(AsText(Run.Data(Receive)) = 'hi', 'ftdi: the line''s bytes without the status bytes');
  Event := Run.Event(Status1);
  Check((Event.Kind = DriverSerialEventStatus) and (Event.ModemInputs = SerialModemCts or SerialModemDsr) and
    (Event.TransmitterEmpty = 1) and (Event.Errors = 0), 'ftdi: CTS and DSR from the status bytes');
  Receive := ReceiveRead(Run);
  Status2 := EventRead(Run);
  { Two packets of 64: each starts with the status bytes. }
  Run.Model.SendReport($81, Concat(FtdiPacket($31, $62, FirstPacketText), FtdiPacket($31, $60, '89')));
  Settle(Run.Driver);
  Check(AsText(Run.Data(Receive)) = FirstPacketText + '89',
    'ftdi: a read of two packets, both status pairs taken out');
  Event := Run.Event(Status2);
  Check((Event.Kind = DriverSerialEventStatus) and ((Event.Errors and SerialErrorOverrun) <> 0),
    'ftdi: an overrun the line status said');
  Written := Run.Write('hello');
  Check((Run.Status(Written) = ErrorNone) and (Run.Value(Written) = 5) and (AsText(Run.Model.Sent) = 'hello'),
    'ftdi: a transmit write on bulk OUT');
  Mark := Run.Model.Controls.Count;
  Request := Run.Ask(DriverRequestControl, DriverControlSerialOpen, 0, 0);
  Check(Run.Model.Since(Mark) = '40 01 0300 0000 40 02 0000 0000', 'ftdi: close drops DTR and RTS, flow off');
  Request := Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Receive := ReceiveRead(Run);
  Run.Model.Unplug;
  Settle(Run.Driver);
  Request := Run.Ask(DriverRequestControl, DriverControlSerialModemLines, 0, 0);
  Check(Run.Status(Request) = ErrorNoDevice, 'ftdi: unplugged, a request fails ErrorNoDevice');
  Check(Run.Model.Outstanding = 0, 'ftdi: nothing left on the bus after the unplug');
  Run.Free;
  { An FT2232H's second port: channel B (2) in wIndex. }
  Description := UsbInterface($0403, $6010, 1, $FF, $FF, $FF, [Endpoint($83, 2, 512), Endpoint($04, 2, 512)]);
  Description.Release := $0700;
  Run := TSerialRun.Create(Description);
  Check(Run.Start, 'ftdi: an FT2232H''s port B starts');
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Mark := Run.Model.Controls.Count;
  Run.Settings(115200, 8, SerialParityNone, SerialStopBitsOne, SerialFlowNone);
  Check(Run.Model.Since(Mark) = '40 04 0008 0002 40 03 c068 0202 40 02 0000 0002',
    'ftdi: an FT2232H''s 115200 on channel B (the 2232H divisor, its high bits in wIndex)');
  Run.Free;
end;

{ --- CP210x ------------------------------------------------------------------------- }

procedure TestCp210x;
var
  Run: TSerialRun;
  Description: TAbiGrantUsbDescription;
  Published, Request, Status1: QWord;
  Mark: LongInt;
  Event: TAbiDriverSerialEvent;
begin
  Description := UsbInterface($10C4, $EA60, 0, $FF, 0, 0, [Endpoint($81, 2, 64), Endpoint($01, 2, 64)]);
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($C0, $FF, $370B, MakeBytes([$02]));
  { The flow record as a CP2102 has it at power on. }
  Run.Model.AnswerWith($C1, $14, 0, MakeBytes([$01, 0, 0, 0, $40, 0, 0, 0, $80, 0, 0, 0, $80, 0, 0, 0]));
  Run.Model.AnswerWith($C1, $08, 0, MakeBytes([$31]));
  Check(Run.Start, 'cp210x: starts');
  Check(Run.Model.Since(0) = 'c0 ff 370b 0000', 'cp210x: the part number read');
  Published := EventRead(Run);
  Event := Run.Event(Published);
  Check((Event.Kind = DriverSerialEventPublished) and (Event.MaximumBaud = 1000000) and
    (StrPas(@Event.Name[0]) = 'Silicon Labs CP2102'), 'cp210x: a CP2102 published, 1 Mbaud');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Check(Run.Model.Since(Mark) = '41 00 0001 0000', 'cp210x: open enables the interface');
  Mark := Run.Model.Controls.Count;
  Request := Run.Settings(115200, 8, SerialParityNone, SerialStopBitsOne, SerialFlowRtsCts);
  Check((Run.Status(Request) = ErrorNone) and (Run.Model.Since(Mark) =
    '41 1e 0000 0000:00C20100 41 03 0800 0000 c1 14 0000 0000 41 13 0000 0000:08000000000000008000000080000000'),
    'cp210x: 115200 8N1 RTS/CTS (the rate, the line control, the flow record read and written)');
  Mark := Run.Model.Controls.Count;
  Run.Settings(14000, 7, SerialParityOdd, SerialStopBitsTwo, SerialFlowNone);
  Check(Pos('41 1e 0000 0000:40380000 41 03 0712 0000 c1 14', Run.Model.Since(Mark)) = 1,
    'cp210x: 14000 made as AN205''s 14400, 7O2');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialModemLines, SerialModemDtr or SerialModemRts, 0);
  Check(Run.Model.Since(Mark) = 'c1 14 0000 0000 41 13 0000 0000:01000000400000008000000080000000',
    'cp210x: DTR and RTS on in the flow record');
  Request := Run.Settings(1500000, 8, SerialParityNone, SerialStopBitsOne, SerialFlowNone);
  Check(Run.Status(Request) = ErrorUnsupported, 'cp210x: a CP2102 refuses 1.5 Mbaud');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialBreak, 1, 0);
  Check(Run.Model.Since(Mark) = '41 05 0001 0000', 'cp210x: SET_BREAK');
  Status1 := EventRead(Run);
  Mark := Run.Model.Controls.Count;
  TestNow := TestNow + 1000;
  Run.Driver.NextTimer;
  TestNow := TestNow + PollMilliseconds;
  Run.Driver.TimerDue(TestNow);
  Settle(Run.Driver);
  Event := Run.Event(Status1);
  Check((Run.Model.Since(Mark) = 'c1 08 0000 0000') and (Event.Kind = DriverSerialEventStatus) and
    (Event.ModemInputs = SerialModemCts or SerialModemDsr), 'cp210x: the modem inputs polled');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 0, 0);
  Check(Run.Model.Since(Mark) = '41 12 000f 0000 41 00 0000 0000', 'cp210x: close purges and disables');
  Run.Free;
end;

{ --- CH34x -------------------------------------------------------------------------- }

procedure TestCh34x;
var
  Run: TSerialRun;
  Description: TAbiGrantUsbDescription;
  Published, Status1, Request: QWord;
  Mark: LongInt;
  Event: TAbiDriverSerialEvent;
begin
  Description := UsbInterface($1A86, $7523, 0, $FF, 1, 2, [Endpoint($82, 2, 32), Endpoint($02, 2, 32),
    Endpoint($81, 3, 8)]);
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($C0, $5F, 0, MakeBytes([$31, 0]));
  Run.Model.AnswerWith($C0, $95, $0005, MakeBytes([$FF, $EE]));
  Run.Model.AnswerWith($C0, $95, $1805, MakeBytes([$FF, $C3]));
  Run.Model.AnswerWith($C0, $95, $0706, MakeBytes([$FF, $EE]));
  Check(Run.Start, 'ch34x: starts');
  Check(Run.Model.Since(0) = 'c0 5f 0000 0000 40 a1 0000 0000 40 9a 1312 b282 40 9a 2518 00c3 40 a4 ffff 0000 ' +
    'c0 95 0005 0000', 'ch34x: version 31h, init, 9600 8N1, outputs off, break register probed');
  Published := EventRead(Run);
  Event := Run.Event(Published);
  Check((Event.Kind = DriverSerialEventPublished) and (Event.SerialKind = SerialKindUsbCh34x) and
    not TCh34xChip(Run.Driver.Chip).LimitedPrescaler, 'ch34x: published, a full prescaler');
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Mark := Run.Model.Controls.Count;
  Run.Settings(115200, 7, SerialParitySpace, SerialStopBitsTwo, SerialFlowRtsCts);
  Check(Run.Model.Since(Mark) = '40 9a 1312 cc83 40 9a 2518 00fe 40 9a 2727 0101',
    'ch34x: 115200 7S2 RTS/CTS');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialModemLines, SerialModemDtr, 0);
  Check(Run.Model.Since(Mark) = '40 a4 ffdf 0000', 'ch34x: DTR on, inverted');
  Status1 := EventRead(Run);
  Run.Model.SendReport($81, MakeBytes([$08, $7D, $FE xor $08, $EE]));
  Settle(Run.Driver);
  Event := Run.Event(Status1);
  Check((Event.Kind = DriverSerialEventStatus) and (Event.ModemInputs = SerialModemCts or SerialModemCarrier),
    'ch34x: CTS and DCD from the interrupt endpoint');
  Mark := Run.Model.Controls.Count;
  Request := Run.Ask(DriverRequestControl, DriverControlSerialBreak, 1, 0);
  Check((Run.Status(Request) = ErrorNone) and (Run.Model.Since(Mark) = 'c0 95 1805 0000 40 9a 1805 83fe'),
    'ch34x: break on (the break and line control registers read, changed, written)');
  Run.Free;
  { One that cannot read the break register: limited, no break. }
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($C0, $5F, 0, MakeBytes([$27, 0]));
  Run.Model.AnswerWith($C0, $95, $0005, nil, ErrorIo);
  Check(Run.Start, 'ch34x: a limited one starts');
  Check(TCh34xChip(Run.Driver.Chip).LimitedPrescaler, 'ch34x: its prescaler is limited');
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Request := Run.Ask(DriverRequestControl, DriverControlSerialBreak, 1, 0);
  Check(Run.Status(Request) = ErrorUnsupported, 'ch34x: and has no break');
  Mark := Run.Model.Controls.Count;
  Run.Settings(9600, 8, SerialParityNone, SerialStopBitsOne, SerialFlowNone);
  Check(Run.Model.Since(Mark) = '40 9a 1312 b202 40 9a 2727 0000',
    'ch34x: version 27h: no bit 7, no line control register');
  Run.Free;
end;

{ --- PL2303 ----------------------------------------------------------------------- }

type
  TPl2303RateCheck = record
    Baud: LongWord;
    Kind: TPl2303Type;
    Encoded: LongWord;
    Actual: LongWord;
  end;

const
  { As Linux's pl2303_encode_baud_rate gives them. }
  Pl2303Rates: array[0..17] of TPl2303RateCheck = (
    (Baud: 75; Kind: Pl2303Hx; Encoded: $4B; Actual: 75),
    (Baud: 110; Kind: Pl2303Hx; Encoded: $80000ED5; Actual: 110),
    (Baud: 110; Kind: Pl2303Ta; Encoded: $8001A6A8; Actual: 110),
    (Baud: 1234; Kind: Pl2303Hx; Encoded: $80000B2F; Actual: 1237),
    (Baud: 1234; Kind: Pl2303Ta; Encoded: $800084BF; Actual: 1234),
    (Baud: 1234; Kind: Pl2303Hxn; Encoded: 1234; Actual: 1234),
    (Baud: 9600; Kind: Pl2303H; Encoded: 9600; Actual: 9600),
    (Baud: 31250; Kind: Pl2303Hx; Encoded: $800006C0; Actual: 31250),
    (Baud: 31250; Kind: Pl2303Tb; Encoded: $80012600; Actual: 31250),
    (Baud: 100000; Kind: Pl2303Hxd; Encoded: $800004F0; Actual: 100000),
    (Baud: 115200; Kind: Pl2303Hx; Encoded: 115200; Actual: 115200),
    (Baud: 250000; Kind: Pl2303Hx; Encoded: $80000380; Actual: 250000),
    (Baud: 250000; Kind: Pl2303Ta; Encoded: $80000600; Actual: 250000),
    (Baud: 250000; Kind: Pl2303Hxn; Encoded: 250000; Actual: 250000),
    (Baud: 2000000; Kind: Pl2303H; Encoded: 1228800; Actual: 1228800),
    (Baud: 2000000; Kind: Pl2303Hx; Encoded: $800000C0; Actual: 2000000),
    (Baud: 7000000; Kind: Pl2303Hx; Encoded: 6000000; Actual: 6000000),
    (Baud: 12000000; Kind: Pl2303Hxn; Encoded: 12000000; Actual: 12000000));

function Pl2303DeviceDescriptor(DeviceClass, ControlPacket: Byte; UsbVersion: Word): TBytes;
begin
  Result := MakeBytes([18, 1, Byte(UsbVersion), Byte(UsbVersion shr 8), DeviceClass, 0, 0, ControlPacket,
    $7B, $06, $03, $23, 0, 3, 1, 2, 0, 1]);
end;

procedure TestPl2303;
var
  Index: LongInt;
  Encoded, Actual: LongWord;
  Wrong: string;
  Run: TSerialRun;
  Description: TAbiGrantUsbDescription;
  Published, Status1: QWord;
  Mark: LongInt;
  Event: TAbiDriverSerialEvent;
begin
  Wrong := '';
  for Index := 0 to High(Pl2303Rates) do
  begin
    Actual := Pl2303EncodeBaud(Pl2303Rates[Index].Kind, Pl2303Rates[Index].Baud, Encoded);
    if (Encoded <> Pl2303Rates[Index].Encoded) or (Actual <> Pl2303Rates[Index].Actual) then
      Wrong := Wrong + Format(' %s@%d=%.8x/%d', [Pl2303TypeName(Pl2303Rates[Index].Kind), Pl2303Rates[Index].Baud,
        Encoded, Actual]);
  end;
  Check(Wrong = '', 'pl2303: every rate as Linux encodes it' + Wrong);
  Check((Pl2303TypeOf($02, $40, $110, $300, False) = Pl2303H) and (Pl2303TypeOf(0, 8, $110, $300, False) = Pl2303H),
    'pl2303: class 02h or an 8 byte control packet is the H');
  Check((Pl2303TypeOf(0, $40, $110, $300, False) = Pl2303Hx) and (Pl2303TypeOf(0, $40, $101, $300, False) = Pl2303Hx) and
    (Pl2303TypeOf(0, $40, $110, $400, False) = Pl2303Hxd), 'pl2303: USB 1.1 is the HX, bcdDevice 400h the HXD');
  Check((Pl2303TypeOf(0, $40, $200, $300, True) = Pl2303Ta) and (Pl2303TypeOf(0, $40, $200, $300, False) = Pl2303Hxn) and
    (Pl2303TypeOf(0, $40, $200, $500, True) = Pl2303Tb) and (Pl2303TypeOf(0, $40, $200, $500, False) = Pl2303Hxn),
    'pl2303: 300h and 500h at USB 2.0: the TA and TB if the HX status answers, else G chips');
  Check((Pl2303TypeOf(0, $40, $200, $100, False) = Pl2303Hxn) and (Pl2303TypeOf(0, $40, $200, $905, False) = Pl2303Hxn) and
    (Pl2303TypeOf(0, $40, $200, $999, False) = Pl2303Unknown), 'pl2303: the G family''s releases; an unknown one');
  Check(Pl2303IsKnownProduct($2303) and Pl2303IsKnownProduct($23A3) and not Pl2303IsKnownProduct($0001),
    'pl2303: Prolific''s serial products, not its others');
  Check(TUsbSerialDriver.ChipFor(UsbInterface($067B, $0001, 0, $FF, 0, 0, [])) = nil,
    'pl2303: another Prolific vendor interface is refused');
  { An HX: USB 1.1, bcdDevice 300h. }
  Description := UsbInterface($067B, $2303, 0, $FF, 0, 0, [Endpoint($81, 3, 10), Endpoint($02, 2, 64),
    Endpoint($83, 2, 64)]);
  Description.Release := $0300;
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($80, 6, $0100, Pl2303DeviceDescriptor(0, $40, $110));
  Run.Model.AnswerWith($C0, 1, $0080, MakeBytes([$0F]));
  Check(Run.Start, 'pl2303: an HX starts');
  Check(Run.Model.Since(0) = 'c0 01 8484 0000 40 01 0404 0000 c0 01 8484 0000 c0 01 8383 0000 c0 01 8484 0000 ' +
    '40 01 0404 0001 c0 01 8484 0000 c0 01 8383 0000 40 01 0000 0001 40 01 0001 0000 40 01 0002 0044',
    'pl2303: the HX''s start sequence (register 2 44h)');
  Published := EventRead(Run);
  Event := Run.Event(Published);
  Check((Event.Kind = DriverSerialEventPublished) and (Event.SerialKind = SerialKindUsbPl2303) and
    (TPl2303Chip(Run.Driver.Chip).Kind = Pl2303Hx), 'pl2303: published, an HX');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Check(Pos('40 01 0008 0000 40 01 0009 0000', Run.Model.Since(Mark)) = 1, 'pl2303: opening resets the data pipes');
  Mark := Run.Model.Controls.Count;
  Run.Settings(250000, 7, SerialParityEven, SerialStopBitsTwo, SerialFlowRtsCts);
  Check(Run.Model.Since(Mark) = '21 20 0000 0000:80030080020207 c0 01 0080 0000 40 01 0000 006f',
    'pl2303: 250000 7E2 as a divisor, RTS/CTS into register 0''s high nibble (' + Run.Model.Since(Mark) + ')');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialModemLines, SerialModemDtr or SerialModemRts, 0);
  Check(Run.Model.Since(Mark) = '21 22 0003 0000', 'pl2303: DTR and RTS');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialBreak, 1, 0);
  Check(Run.Model.Since(Mark) = '21 23 ffff 0000', 'pl2303: break on');
  Status1 := EventRead(Run);
  Run.Model.SendReport($81, MakeBytes([$A1, $20, 0, 0, 0, 0, 2, 0, Pl2303StatusCts or Pl2303StatusDcd, 0]));
  Settle(Run.Driver);
  Event := Run.Event(Status1);
  Check((Event.Kind = DriverSerialEventStatus) and (Event.ModemInputs = SerialModemCts or SerialModemCarrier),
    'pl2303: CTS and DCD from the status byte');
  Run.Free;
  { A G chip (GC): USB 2.0, bcdDevice 100h: no start sequence, its own
    requests and flow register, any rate direct. }
  Description.Release := $0100;
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($80, 6, $0100, Pl2303DeviceDescriptor(0, $40, $200));
  Run.Model.AnswerWith($C0, $81, $000A, MakeBytes([$FF]));
  Check(Run.Start and (TPl2303Chip(Run.Driver.Chip).Kind = Pl2303Hxn) and (Run.Model.Since(0) = ''),
    'pl2303: a G chip starts with no sequence');
  Mark := Run.Model.Controls.Count;
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Check(Pos('40 80 0007 0003', Run.Model.Since(Mark)) = 1, 'pl2303: a G chip resets its pipes by register 7');
  Mark := Run.Model.Controls.Count;
  Run.Settings(1234, 8, SerialParityNone, SerialStopBitsOne, SerialFlowNone);
  Check(Run.Model.Since(Mark) = '21 20 0000 0000:D2040000000008 c0 81 000a 0000 40 80 000a 00ff',
    'pl2303: 1234 direct, no flow control in register 0Ah (' + Run.Model.Since(Mark) + ')');
  Run.Free;
  { A TA: USB 2.0, bcdDevice 300h, the HX status answered. }
  Description.Release := $0300;
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($80, 6, $0100, Pl2303DeviceDescriptor(0, $40, $200));
  Run.Model.AnswerWith($C0, 1, $8080, MakeBytes([0]));
  Check(Run.Start and (TPl2303Chip(Run.Driver.Chip).Kind = Pl2303Ta), 'pl2303: a TA (the HX status answered)');
  Run.Free;
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($80, 6, $0100, Pl2303DeviceDescriptor(0, $40, $200));
  Run.Model.AnswerWith($C0, 1, $8080, nil, ErrorIo);
  Check(Run.Start and (TPl2303Chip(Run.Driver.Chip).Kind = Pl2303Hxn), 'pl2303: the same release without it: a GT');
  Run.Free;
end;

{ --- CDC ACM ------------------------------------------------------------------------- }

function AcmConfiguration: TBytes;
begin
  Result := MakeBytes([
    9, 2, 67, 0, 2, 1, 0, $80, 50,
    9, 4, 0, 0, 1, 2, 2, 1, 0,
    5, $24, 0, $10, 1,
    4, $24, 2, $06,
    5, $24, 6, 0, 1,
    5, $24, 1, 0, 1,
    7, 5, $83, 3, 8, 0, 16,
    9, 4, 1, 0, 2, $0A, 0, 0, 0,
    7, 5, $81, 2, 64, 0, 0,
    7, 5, $02, 2, 64, 0, 0]);
end;

procedure TestCdcAcm;
var
  Run: TSerialRun;
  Description: TAbiGrantUsbDescription;
  Found: TCdcFunction;
  Published, Request, Status1, Receive: QWord;
  Mark: LongInt;
  Event: TAbiDriverSerialEvent;
begin
  Check(ParseCdcFunction(AcmConfiguration, 0, Found) and (Found.DataInterface = 1) and (Found.BulkIn.Address = $81) and
    (Found.BulkOut.Address = $02) and (Found.AcmCapabilities = 6), 'cdc-acm: the union names the data interface');
  Description := UsbInterface($2E8A, $000A, 0, 2, 2, 1, [Endpoint($83, 3, 8)]);
  Run := TSerialRun.Create(Description);
  Run.Model.AnswerWith($80, 6, $0200, AcmConfiguration);
  Check(Run.Start, 'cdc-acm: starts');
  Published := EventRead(Run);
  Event := Run.Event(Published);
  Check((Event.Kind = DriverSerialEventPublished) and (Event.SerialKind = SerialKindUsbCdcAcm) and
    ((Event.Capabilities and SerialCapabilityFlowControl) = 0), 'cdc-acm: published, without RTS/CTS');
  Run.Ask(DriverRequestControl, DriverControlSerialOpen, 1, 0);
  Mark := Run.Model.Controls.Count;
  Run.Settings(115200, 8, SerialParityEven, SerialStopBitsTwo, SerialFlowNone);
  Run.Ask(DriverRequestControl, DriverControlSerialModemLines, SerialModemDtr or SerialModemRts, 0);
  Run.Ask(DriverRequestControl, DriverControlSerialBreak, 1, 0);
  Check(Run.Model.Since(Mark) = '21 20 0000 0000:00C20100020208 21 22 0003 0000 21 23 ffff 0000',
    'cdc-acm: SET_LINE_CODING, SET_CONTROL_LINE_STATE, SEND_BREAK');
  Request := Run.Settings(115200, 8, SerialParityNone, SerialStopBitsOne, SerialFlowRtsCts);
  Check(Run.Status(Request) = ErrorUnsupported, 'cdc-acm: RTS/CTS is refused');
  Status1 := EventRead(Run);
  Run.Model.SendReport($83, MakeBytes([$A1, $20, 0, 0, 0, 0, 2, 0, $43, 0]));
  Settle(Run.Driver);
  Event := Run.Event(Status1);
  Check((Event.ModemInputs = SerialModemCarrier or SerialModemDsr) and (Event.Errors = SerialErrorOverrun),
    'cdc-acm: SERIAL_STATE: DCD, DSR, an overrun');
  Receive := ReceiveRead(Run);
  Run.Model.SendReport($81, MakeBytes([Ord('o'), Ord('k')]));
  Settle(Run.Driver);
  Check(AsText(Run.Data(Receive)) = 'ok', 'cdc-acm: the data interface''s bytes');
  Run.Free;
end;

procedure TestVendorPolicy;
var
  Grant: TAbiGrantUsbDescription;
begin
  Grant := UsbInterface($0403, $6001, 0, $FF, $FF, $FF, [Endpoint($81, 2, 64), Endpoint($02, 2, 64)]);
  Check(CheckUsbControl(Grant, EncodeUsbSetup($40, $03, $1A, 0, 0), 0) = ErrorAccessDenied,
    'usb-serial policy: a vendor request to the device needs the grant''s flag');
  Grant.GrantFlags := GrantUsbVendorDeviceRequests;
  Check(CheckUsbControl(Grant, EncodeUsbSetup($40, $03, $1A, 0, 0), 0) = ErrorNone,
    'usb-serial policy: allowed when the whole device is the grant''s');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($00, $09, 1, 0, 0), 0) = ErrorAccessDenied,
    'usb-serial policy: SET_CONFIGURATION stays refused');
  Check(CheckUsbTransfer(Grant, DriverUsbBulkIn, $81, 1024) = ErrorNone, 'usb-serial policy: bulk IN on its endpoint');
end;

procedure TestUsbSerial;
begin
  TestRates;
  TestVendorPolicy;
  TestFtdi;
  TestCp210x;
  TestCh34x;
  TestPl2303;
  TestCdcAcm;
end;

end.
