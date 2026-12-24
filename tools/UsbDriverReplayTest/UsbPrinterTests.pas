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
  The usb-printer package on a modelled printer (part of make
  usb-driver-replay-test): an HP-like printer whose interface 0 has a
  legacy 7/1/2 setting and an IPP over USB 7/1/4 one (setting 1), and
  whose interface 1 is IPP over USB at setting 0, both granted (the
  relay claims every printer interface with the first):
    - the IPP over USB setting chosen (interface 0, setting 1) and
      selected (SET_INTERFACE), GET_DEVICE_ID with the interface in
      wIndex's high byte and the setting in its low one;
    - the registration on the service channel (the device ID, ipp-usb,
      the location);
    - the service's bytes out on the setting's bulk OUT endpoint (in
      pieces of at most 4 KiB, in order), the printer's on bulk IN back
      to the service (an HTTP answer in two packets);
    - PrintUsbReset dropping what waits, a failed write reported to
      the service, the service's channel closing, the unplug;
    - a legacy printer (7/1/2 only) registered as legacy;
    - the grant policy: GET_DEVICE_ID's wIndex allowed for a printer's
      interfaces only, class requests to a claimed interface allowed.
}
unit UsbPrinterTests;

{$mode objfpc}{$H+}

interface

procedure TestUsbPrinter;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  TestChecks,
  Sys.Objects,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Driver.UsbReplay,
  Relay.UsbPolicy,
  Print.Protocol,
  UsbPrinter.Interfaces,
  UsbPrinter.Driver,
  UsbDriverHarness;

const
  DeviceId = 'MFG:HP;MDL:OfficeJet Pro 9010;CMD:PCL,PDF,URF,PWG;CLS:PRINTER;SN:CN12345;';

type
  TPrinterModel = class(TModelUsbBus)
  protected
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; override;
    function SelectSetting(InterfaceNumber, Setting: Byte): LongInt; override;
  public
    Configuration: TBytes;
    Selected: string;
    DeviceIdIndex: LongInt;
    OutEndpoint: Byte;
    Sent: TBytes;
    Pieces: LongInt;
    FailWrites: Boolean;
  end;

function Bytes(const Values: array of Byte): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

function InterfaceDescriptor(Number, Setting, Protocol: Byte): TBytes;
begin
  Result := Bytes([9, 4, Number, Setting, 2, $07, $01, Protocol, 0]);
end;

function BulkEndpoint(Address: Byte): TBytes;
begin
  Result := Bytes([7, 5, Address, 2, $00, $02, 0]);
end;

function PrinterConfiguration(WithIppUsb: Boolean): TBytes;
var
  Body: TBytes;
begin
  Body := Concat(InterfaceDescriptor(0, 0, 2), BulkEndpoint($01), BulkEndpoint($81));
  if WithIppUsb then
    Body := Concat(Body, InterfaceDescriptor(0, 1, 4), BulkEndpoint($02), BulkEndpoint($82),
      InterfaceDescriptor(1, 0, 4), BulkEndpoint($03), BulkEndpoint($83));
  Result := Concat(Bytes([9, 2, 0, 0, 2, 1, 0, $C0, 1]), Body);
  Result[2] := Byte(Length(Result));
  Result[3] := Byte(Length(Result) shr 8);
end;

function TPrinterModel.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
var
  RequestType, Request: Byte;
  Value, Index, Count: Word;
  Text: string;
begin
  Answer := nil;
  RequestType := Byte(Setup);
  Request := Byte(Setup shr 8);
  Value := Word(Setup shr 16);
  Index := Word(Setup shr 32);
  Count := Word(Setup shr 48);
  if (RequestType = $80) and (Request = 6) and (Value = $0200) then
  begin
    Answer := Copy(Configuration, 0, Count);
    Exit(ErrorNone);
  end;
  if (RequestType = $A1) and (Request = 0) then
  begin
    DeviceIdIndex := Index;
    Text := '  ' + DeviceId;
    SetLength(Answer, Length(Text));
    Move(Text[1], Answer[0], Length(Text));
    Answer[0] := Byte(Length(Text) shr 8);
    Answer[1] := Byte(Length(Text));
    Exit(ErrorNone);
  end;
  Result := ErrorIo;
end;

function TPrinterModel.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
begin
  if FailWrites then
    Exit(ErrorIo);
  OutEndpoint := Endpoint;
  Sent := Concat(Sent, Data);
  Inc(Pieces);
  Result := ErrorNone;
end;

function TPrinterModel.SelectSetting(InterfaceNumber, Setting: Byte): LongInt;
begin
  Selected := Selected + Format('%d/%d ', [InterfaceNumber, Setting]);
  Result := ErrorNone;
end;

type
  TPrinterRun = record
    Model: TPrinterModel;
    Driver: TUsbPrinterDriver;
    Completer: TListCompleter;
    Channel: Int64;
  end;

function StartPrinter(WithIppUsb: Boolean; out Run: TPrinterRun): Boolean;
var
  Description: TAbiGrantUsbDescription;
  Classes: TClassDeviceList;
begin
  Description := UsbInterface($03F0, $0653, 0, $07, $01, $02, [Endpoint($01, 2, 512), Endpoint($81, 2, 512)]);
  if WithIppUsb then
  begin
    Description.ClaimedCount := 1;
    Description.Claimed[0] := 1;
  end;
  Run.Model := TPrinterModel.Create(Description);
  Run.Model.Configuration := PrinterConfiguration(WithIppUsb);
  Run.Driver := TUsbPrinterDriver.Create;
  Run.Completer := TListCompleter.Create;
  Run.Channel := NewStubChannel;
  Run.Driver.Completer := Run.Completer;
  Run.Driver.ServiceChannel := Run.Channel;
  Result := (Run.Driver.AddDevice(Run.Model, 'usb:1-4', 1, nil) = ErrorNone) and
    (Run.Driver.StartDevice(Classes) = ErrorNone) and (Classes.Count = 1) and (Classes.Classes[0] = DriverClassService);
  Settle(Run.Driver);
end;

procedure StopPrinter(var Run: TPrinterRun);
begin
  Run.Driver.Free;
  Run.Completer.Free;
  Run.Model.Free;
end;

{ The next message the driver sent the service; Kind 0 if none. }
function TakeMessage(Channel: Int64): TPrintMessage;
var
  Data: TBytes;
begin
  Result := Default(TPrintMessage);
  if not TakeStubMessage(Channel, Data) or (Length(Data) < SizeOf(TPrintMessageHeader)) then
    Exit;
  Move(Data[0], Result.Header, SizeOf(Result.Header));
  Result.Payload := Copy(Data, SizeOf(Result.Header), Result.Header.Length);
end;

procedure PutMessage(Channel: Int64; Kind: LongWord; const Payload: TBytes);
var
  Message: TPrintMessage;
  Data: TBytes;
begin
  Message := MakePrintMessage(Kind, 0, Payload);
  Data := nil;
  SetLength(Data, SizeOf(Message.Header) + Length(Payload));
  Move(Message.Header, Data[0], SizeOf(Message.Header));
  if Length(Payload) > 0 then
    Move(Payload[0], Data[SizeOf(Message.Header)], Length(Payload));
  PutStubMessage(Channel, Data);
end;

function Filled(Count: LongInt; Seed: Byte): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Count);
  for Index := 0 to Count - 1 do
    Result[Index] := Byte(Index * 7 + Seed);
end;

procedure TestIppUsbPrinter;
var
  Run: TPrinterRun;
  Message: TPrintMessage;
  Lines: TStringArray;
  Request, Answer: TBytes;
  Index: LongInt;
begin
  Check(StartPrinter(True, Run), 'usb-printer: starts as a class service driver');
  Check((Run.Driver.Setting.InterfaceNumber = 0) and (Run.Driver.Setting.Setting = 1) and
    (Run.Driver.Setting.Protocol = PrinterProtocolIppUsb) and (Run.Driver.Setting.BulkOut = $02) and
    (Run.Driver.Setting.BulkIn = $82), 'usb-printer: chooses the IPP over USB setting (interface 0, setting 1)');
  Check(Run.Model.Selected = '0/1 ', 'usb-printer: selects that setting');
  Check(Run.Model.DeviceIdIndex = $0001, 'usb-printer: GET_DEVICE_ID names interface 0 setting 1 in wIndex');
  Check(Run.Driver.DeviceId = Trim(DeviceId), 'usb-printer: reads the device ID');
  Message := TakeMessage(Run.Channel);
  Lines := PayloadLines(Message);
  Check((Message.Header.Kind = PrintUsbRegister) and (Length(Lines) = 3) and (Lines[0] = Trim(DeviceId)) and
    (Lines[1] = 'ipp-usb') and (Lines[2] = 'usb:1-2'), 'usb-printer: registers with the print service');
  Check(Run.Model.WaitingReads($82) = 2, 'usb-printer: keeps two bulk IN reads posted');
  { A request larger than a bulk write. }
  Request := Concat(Print.Protocol.TextBytes('POST /ipp/print HTTP/1.1'#13#10'Content-Length: 9000'#13#10#13#10),
    Filled(9000, 3));
  PutMessage(Run.Channel, PrintUsbData, Request);
  Run.Driver.ServeService;
  Settle(Run.Driver);
  Check((Length(Run.Model.Sent) = Length(Request)) and CompareMem(@Run.Model.Sent[0], @Request[0], Length(Request)),
    'usb-printer: the service''s bytes go out in order');
  Check((Run.Model.OutEndpoint = $02) and (Run.Model.Pieces = 3), 'usb-printer: on bulk OUT 02h in 4 KiB pieces');
  Answer := Print.Protocol.TextBytes('HTTP/1.1 200 OK'#13#10'Content-Length: 4'#13#10#13#10'done');
  Run.Model.SendReport($82, Copy(Answer, 0, 20));
  Run.Model.SendReport($82, Copy(Answer, 20, MaxInt));
  Settle(Run.Driver);
  Message := TakeMessage(Run.Channel);
  Index := Length(Message.Payload);
  Message := TakeMessage(Run.Channel);
  Check((Message.Header.Kind = PrintUsbData) and (Index = 20) and (Index + Length(Message.Payload) = Length(Answer)),
    'usb-printer: the printer''s answer comes to the service as it was read');
  Check(Run.Model.WaitingReads($82) = 2, 'usb-printer: reads posted again');
  Check(Run.Driver.BytesIn = QWord(Length(Answer)), 'usb-printer: counts what came in');
  { A write that fails: the service hears of it. }
  Run.Model.FailWrites := True;
  PutMessage(Run.Channel, PrintUsbData, Filled(100, 1));
  Run.Driver.ServeService;
  Settle(Run.Driver);
  Message := TakeMessage(Run.Channel);
  Check((Message.Header.Kind = PrintUsbData) and (Message.Header.Status = ErrorIo) and (Length(Message.Payload) = 0),
    'usb-printer: a failed write is told to the service');
  Run.Model.FailWrites := False;
  { Reset: what waits is dropped (two pieces in flight at most). }
  Run.Model.Sent := nil;
  PutMessage(Run.Channel, PrintUsbData, Filled(20000, 9));
  PutMessage(Run.Channel, PrintUsbReset, nil);
  Run.Driver.ServeService;
  Settle(Run.Driver);
  Check(Length(Run.Model.Sent) <= 2 * UsbMaximumTransfer, 'usb-printer: PrintUsbReset drops what still waits to go');
  { The service goes away. }
  CloseStubPeer(Run.Channel);
  Run.Driver.ServeService;
  Check((Run.Driver.ServiceChannel = -1) and StubChannelClosed(Run.Channel),
    'usb-printer: lets go of a channel the service closed');
  Run.Model.Unplug;
  Settle(Run.Driver);
  Check(Run.Model.Outstanding = 0, 'usb-printer: nothing outstanding after the unplug');
  StopPrinter(Run);
end;

procedure TestLegacyPrinter;
var
  Run: TPrinterRun;
  Message: TPrintMessage;
  Lines: TStringArray;
begin
  Check(StartPrinter(False, Run), 'usb-printer: a legacy printer starts');
  Check((Run.Driver.Setting.Protocol = PrinterProtocolBidirectional) and (Run.Model.Selected = '') and
    (Run.Model.DeviceIdIndex = 0), 'usb-printer: a 7/1/2 printer is driven at setting 0');
  Message := TakeMessage(Run.Channel);
  Lines := PayloadLines(Message);
  Check((Message.Header.Kind = PrintUsbRegister) and (Length(Lines) = 3) and (Lines[1] = 'legacy'),
    'usb-printer: registers a legacy printer');
  PutMessage(Run.Channel, PrintUsbData, Print.Protocol.TextBytes(#27'E'#27'%-12345X'));
  Run.Driver.ServeService;
  Settle(Run.Driver);
  Check((Run.Model.OutEndpoint = $01) and (Length(Run.Model.Sent) = 11), 'usb-printer: raw data on bulk OUT 01h');
  StopPrinter(Run);
end;

procedure TestDeviceIdParsing;
begin
  Check(DeviceIdField(DeviceId, 'MDL') = 'OfficeJet Pro 9010', 'usb-printer: the device ID''s model');
  Check(DeviceIdField('MANUFACTURER:Brother;MODEL:HL-L2350DW;COMMAND SET:PCL,PCLXL;', 'CMD') = 'PCL,PCLXL',
    'usb-printer: the long keys of a device ID');
  Check(DeviceIdText(Bytes([0, 6, Ord('M'), Ord('F'), Ord('G'), Ord(':')]), 6) = 'MFG:',
    'usb-printer: a device ID whose length counts its two bytes');
  Check(DeviceIdText(Bytes([0, 200, Ord('A'), Ord(';')]), 4) = 'A;', 'usb-printer: a length past what came is cut');
end;

procedure TestPrinterPolicy;
var
  Description: TAbiGrantUsbDescription;
begin
  Description := UsbInterface($03F0, $0653, 0, $07, $01, $02, [Endpoint($01, 2, 512), Endpoint($81, 2, 512)]);
  Description.ClaimedCount := 1;
  Description.Claimed[0] := 1;
  Check(CheckUsbControl(Description, UsbSetup($A1, 0, 0, $0001, 1024), 1024) = ErrorNone,
    'usb-printer policy: GET_DEVICE_ID of interface 0 setting 1');
  Check(CheckUsbControl(Description, UsbSetup($A1, 0, 0, $0100, 1024), 1024) = ErrorNone,
    'usb-printer policy: GET_DEVICE_ID of the claimed interface 1');
  Check(CheckUsbControl(Description, UsbSetup($A1, 0, 0, $0205, 1024), 1024) = ErrorAccessDenied,
    'usb-printer policy: GET_DEVICE_ID of an interface not granted is refused');
  Check(CheckUsbControl(Description, UsbSetup($A1, 1, 0, $0001, 1), 1) = ErrorNone,
    'usb-printer policy: a class request to the claimed interface 1');
  Description.InterfaceClass := $03;
  Check(CheckUsbControl(Description, UsbSetup($A1, 0, 0, $0105, 64), 64) = ErrorAccessDenied,
    'usb-printer policy: wIndex''s high byte means nothing for other classes');
end;

procedure TestUsbPrinter;
begin
  TestDeviceIdParsing;
  TestIppUsbPrinter;
  TestLegacyPrinter;
  TestPrinterPolicy;
end;

end.
