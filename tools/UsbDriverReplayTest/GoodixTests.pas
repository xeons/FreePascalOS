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
  goodix-fingerprint on a modelled Goodix match-on-chip reader
  (docs/architecture/driver-framework-user-mode-u3.md, "Fingerprints"):

    - the protocol: the CRC-8 and CRC-32 (check values), a package's
      bytes (GET_VERSION), the sensor configuration's CRC, a finger id's
      layout, packages cut across reads and two in one read, an
      identification's answer;
    - the start: the serial (the device descriptor's iSerialNumber and
      its string), version, configuration (to flash), template list, the
      registration (vendor:product, firmware, place, serial, templates,
      12 touches for 609c); a boot loader firmware refused; a template list that
      cannot be read clearing the reader;
    - an enrolment (the shield, the list, a new template, captures with
      a retry to center the finger, 12 steps with the finger lifted
      between, the duplicate check, the commit with the finger id, the
      shield off), its progress told to the service;
    - an identification, a list, a delete (the finger id sent), a
      request while busy, a cancel (the late answer not looked at), an
      answer that never comes (2 s), a package with a wrong CRC, the
      service closing its channel, the unplug.
}
unit GoodixTests;

{$mode objfpc}{$H+}

interface

procedure TestGoodixFingerprint;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  TestChecks,
  Sys.Objects,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Driver.UsbReplay,
  Goodix.Protocol,
  Goodix.Driver,
  Fingerprint.Messages,
  UsbDriverHarness;

type
  TGoodixModel = class(TModelUsbBus)
  protected
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; override;
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
  public
    Pending: TBytes;
    Commands: string;
    Firmware: string;
    { The string descriptor 3 ('': iSerialNumber 0). }
    Serial: string;
    Silent, CorruptNext, CorruptList: Boolean;
    Captures: LongInt;
    TemplateIds: array of TBytes;
    FingerIds: array of TBytes;
    LastPayload: TBytes;
    Sequence: Byte;
    procedure Queue(Command0, Command1: Byte; const Body: TBytes);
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

function TextField(const Text: string; Count: LongInt): TBytes;
begin
  Result := nil;
  SetLength(Result, Count);
  FillChar(Result[0], Count, 0);
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

procedure TGoodixModel.Queue(Command0, Command1: Byte; const Body: TBytes);
var
  Package: TBytes;
begin
  Package := BuildGoodixPackage(Command0, Command1, Sequence, Body);
  Inc(Sequence);
  if CorruptNext and (Command0 <> GoodixAcknowledge) then
  begin
    Package[GoodixHeaderBytes] := Package[GoodixHeaderBytes] xor $FF;
    CorruptNext := False;
  end;
  Pending := Concat(Pending, Package);
end;

function TGoodixModel.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
var
  Index: LongInt;
begin
  Answer := nil;
  if (Byte(Setup) = $80) and (Byte(Setup shr 8) = 6) and (Word(Setup shr 16) = $0100) then
  begin
    Answer := Bytes([18, 1, 0, 2, 0, 0, 0, 64, $C6, $27, $9C, $60, 0, 1, 1, 2, 3, 1]);
    if Serial = '' then
      Answer[16] := 0;
    Exit(ErrorNone);
  end;
  if (Byte(Setup) = $80) and (Byte(Setup shr 8) = 6) and (Word(Setup shr 16) = $0303) and (Serial <> '') then
  begin
    SetLength(Answer, 2 + 2 * Length(Serial));
    Answer[0] := Length(Answer);
    Answer[1] := 3;
    for Index := 1 to Length(Serial) do
    begin
      Answer[2 * Index] := Ord(Serial[Index]);
      Answer[2 * Index + 1] := 0;
    end;
    Exit(ErrorNone);
  end;
  Result := ErrorIo;
end;

function TGoodixModel.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
var
  Header: TGoodixHeader;
  Payload, Body, Template: TBytes;
  Index: LongInt;
begin
  Result := ErrorNone;
  if (Endpoint <> $01) or not ParseGoodixPackage(Data, Header, Payload) then
    Exit(ErrorIo);
  Commands := Commands + IntToHex(Header.Command0, 2) + ' ';
  LastPayload := Payload;
  if Silent then
    Exit;
  Queue(GoodixAcknowledge, 0, Bytes([0, Header.Command0]));
  case Header.Command0 of
    GoodixGetVersion:
      Body := Concat(Bytes([0, 1, 0]), TextField(Firmware, 8), TextField('03.02.17', 8), TextField('', 16),
        TextField('GM5288', 8), TextField('', 32 + 38));
    GoodixUpdateConfiguration:
      Body := Bytes([0, 0, 10]);
    GoodixFingerList:
      begin
        Body := Bytes([0, Length(FingerIds)]);
        for Index := 0 to High(FingerIds) do
          Body := Concat(Body, Bytes([Length(FingerIds[Index]), 0]), FingerIds[Index]);
        if CorruptList then
        begin
          CorruptList := False;
          CorruptNext := True;
        end;
      end;
    GoodixPowerButtonShield, GoodixCheckDuplicate, GoodixFingerMode:
      Body := Bytes([0]);
    GoodixEnrollStart:
      begin
        Template := nil;
        SetLength(Template, GoodixTemplateIdBytes);
        for Index := 0 to High(Template) do
          Template[Index] := Byte(Index + 1 + Length(TemplateIds) * 50);
        Insert(Template, TemplateIds, Length(TemplateIds));
        Body := Concat(Bytes([0]), Template);
        Captures := 0;
      end;
    GoodixCapture:
      begin
        Inc(Captures);
        if (Payload[0] = 0) and (Captures = 1) then
          Body := Bytes([0, 80, 20])
        else
          Body := Bytes([0, 80, 90]);
      end;
    GoodixEnroll:
      Body := Bytes([0, 60, 30]);
    GoodixCommitEnrollment:
      begin
        Insert(Copy(Payload, 2, MaxInt), FingerIds, Length(FingerIds));
        Body := Bytes([0]);
      end;
    GoodixIdentify:
      if Length(FingerIds) = 0 then
        Body := Bytes([1])
      else
        Body := Concat(Bytes([0, 0, 0, 90, 0, 0, 0, 0, Length(FingerIds[High(FingerIds)]), 0]),
          FingerIds[High(FingerIds)]);
    GoodixDeleteTemplate:
      begin
        if Header.Command1 = GoodixDeleteAll then
          FingerIds := nil
        else if Length(FingerIds) > 0 then
          Delete(FingerIds, 0, 1);
        Body := Bytes([0]);
      end;
  else
    Body := Bytes([$80]);
  end;
  Queue(Header.Command0, Header.Command1, Body);
end;

type
  TReaderRun = record
    Model: TGoodixModel;
    Driver: TGoodixDriver;
    Completer: TListCompleter;
    Channel: Int64;
  end;

{ Lets the model's answers come, 64 bytes a read, until none is left. }
procedure Pump(var Run: TReaderRun);
var
  Rounds: LongInt;
begin
  Rounds := 0;
  Settle(Run.Driver);
  while (Length(Run.Model.Pending) > 0) and (Run.Model.WaitingReads($83) > 0) and (Rounds < 10000) do
  begin
    Run.Model.SendReport($83, Copy(Run.Model.Pending, 0, 64));
    Delete(Run.Model.Pending, 0, 64);
    Settle(Run.Driver);
    Inc(Rounds);
  end;
end;

function StartReader(const Firmware: string; CorruptList: Boolean; out Run: TReaderRun): Boolean;
var
  Description: TAbiGrantUsbDescription;
  Classes: TClassDeviceList;
begin
  Description := UsbInterface($27C6, $609C, 0, $FF, $00, $00, [Endpoint($01, 2, 64), Endpoint($83, 2, 64)]);
  Run.Model := TGoodixModel.Create(Description);
  Run.Model.Firmware := Firmware;
  Run.Model.Serial := 'UID0FA5C0DE_XXXX_MOC_B0';
  Run.Model.CorruptList := CorruptList;
  Run.Driver := TGoodixDriver.Create;
  Run.Driver.Clock := @TestClock;
  Run.Completer := TListCompleter.Create;
  Run.Channel := NewStubChannel;
  Run.Driver.Completer := Run.Completer;
  Run.Driver.ServiceChannel := Run.Channel;
  Result := (Run.Driver.AddDevice(Run.Model, 'usb:3-2', 1, nil) = ErrorNone) and
    (Run.Driver.StartDevice(Classes) = ErrorNone) and (Classes.Count = 1) and (Classes.Classes[0] = DriverClassService);
  Pump(Run);
end;

procedure StopReader(var Run: TReaderRun);
begin
  Run.Driver.Free;
  Run.Completer.Free;
  Run.Model.Free;
end;

function TakeMessage(Channel: Int64; out Message: TFingerprintMessage): Boolean;
var
  Data: TBytes;
begin
  Message := Default(TFingerprintMessage);
  Result := TakeStubMessage(Channel, Data) and (Length(Data) = SizeOf(Message));
  if Result then
    Move(Data[0], Message, SizeOf(Message));
end;

{ The driver's answer of Code, counting the progress messages before it. }
function AnswerOf(Channel: Int64; Code: LongWord; out Message: TFingerprintMessage; out Stages, Retries,
  Touches: LongInt): Boolean;
begin
  Stages := 0;
  Retries := 0;
  Touches := 0;
  while TakeMessage(Channel, Message) do
  begin
    if Message.Code = FingerprintEventTouch then
      Inc(Touches)
    else if (Message.Code = FingerprintEventProgress) and (Message.Status = 0) then
      Inc(Stages)
    else if Message.Code = FingerprintEventProgress then
      Inc(Retries)
    else if Message.Code = Code then
      Exit(True);
  end;
  Result := False;
end;

procedure Ask(var Run: TReaderRun; Code: LongWord; const Text: string; const Template: TBytes);
var
  Message: TFingerprintMessage;
  Data: TBytes;
begin
  Message := NewFingerprintMessage(Code, 0, Text);
  SetMessageTemplate(Message, Template);
  Data := nil;
  SetLength(Data, SizeOf(Message));
  Move(Message, Data[0], SizeOf(Message));
  PutStubMessage(Run.Channel, Data);
  Run.Driver.ServeService;
end;

procedure TestProtocol;
var
  Text: string;
  Package, Body, FingerId, Configuration: TBytes;
  Header: TGoodixHeader;
  Response: TGoodixResponse;
  Assembler: TGoodixAssembler;
  Bad: Boolean;
  First, Second: TBytes;
  Template: TBytes;
begin
  Text := '123456789';
  Check(GoodixCrc32(Text[1], 9) = $CBF43926, 'goodix: CRC-32 check value');
  Check(GoodixCrc8(Text[1], 9) = $0B, 'goodix: header CRC-8 check value (poly 07h, inverted)');
  Package := BuildGoodixPackage(GoodixGetVersion, 0, 0, Bytes([0]));
  Check(HexText(Package) = 'D00000000500BA4500611A297F', 'goodix: a GET_VERSION package byte for byte');
  Check(ParseGoodixPackage(Package, Header, Body) and (Header.Command0 = $D0) and (Header.BodyLength = 1),
    'goodix: a package parses');
  Package[8] := 1;
  Check(not ParseGoodixPackage(Package, Header, Body), 'goodix: a wrong CRC-32 is refused');
  Configuration := GoodixSensorConfiguration;
  Check((Length(Configuration) = 128) and (Configuration[2] = $64) and (Configuration[26] = 1) and
    (HexText(Copy(Configuration, 124, 4)) = 'B737316F'), 'goodix: the sensor configuration and its CRC-32');
  Template := nil;
  SetLength(Template, 32);
  FillChar(Template[0], 32, $5A);
  FingerId := EncodeFingerId(Template, 'FP1-root');
  Check((Length(FingerId) = 72 + 8) and (FingerId[0] = 78) and (FingerId[2] = $43) and (FingerId[3] = 1) and
    (FingerId[4] = 1) and (FingerId[6] = 0) and (FingerId[38] = $5A) and (FingerId[70] = 8) and
    (FingerId[71] = Ord('F')) and (FingerId[79] = 0), 'goodix: a finger id''s layout (libfprint''s)');
  Header := Default(TGoodixHeader);
  Header.Command0 := GoodixIdentify;
  Check(ParseGoodixResponse(Header, Concat(Bytes([0, 0, 0, 1, 0, 0, 0, 0, 78, 0]), Copy(FingerId, 2, MaxInt)),
    Response) and Response.Match and (Length(Response.Templates) = 1) and (Response.Templates[0].UserId = 'FP1-root')
    and (HexText(Response.Templates[0].TemplateId) = HexText(Template)), 'goodix: an identification''s match');
  Assembler := TGoodixAssembler.Create;
  First := BuildGoodixPackage($AA, 0, 1, Bytes([0, $A6]));
  Second := BuildGoodixPackage($A6, 0, 2, Bytes([0, 0]));
  Assembler.Add(Copy(First, 0, 5));
  Check(not Assembler.Take(Package, Bad), 'goodix: half a header is no package');
  Assembler.Add(Concat(Copy(First, 5, MaxInt), Copy(Second, 0, 9)));
  Check(Assembler.Take(Package, Bad) and not Bad and (HexText(Package) = HexText(First)),
    'goodix: a package cut across reads');
  Check(not Assembler.Take(Package, Bad), 'goodix: the next one waits for its end');
  Assembler.Add(Copy(Second, 9, MaxInt));
  Check(Assembler.Take(Package, Bad) and (HexText(Package) = HexText(Second)), 'goodix: then comes whole');
  Assembler.Free;
  Check((GoodixEnrollStages($609C) = 12) and (GoodixEnrollStages($5840) = 8), 'goodix: touches per product');
end;

procedure TestReader;
var
  Run: TReaderRun;
  Message: TFingerprintMessage;
  Stages, Retries, Touches: LongInt;
  Lines: TStringArray;
  Template: TBytes;
  Commands: string;
begin
  Check(StartReader('APP', False, Run), 'goodix: starts as a class service driver');
  Check(Run.Model.Commands = 'D0 C0 A6 ', 'goodix: start: version, configuration, template list');
  Check(HexText(Run.Model.LastPayload) = '00', 'goodix: the list asks with one zero byte');
  Check(TakeMessage(Run.Channel, Message) and (Message.Code = FingerprintDriverRegister) and (Message.Value = 10) and
    (Message.Value2 = 12), 'goodix: registers the reader (10 templates, 12 touches)');
  Lines := MessageText(Message).Split([#10]);
  Check((Length(Lines) = 4) and (Lines[0] = '27c6:609c') and (Lines[1] = '03.02.17') and (Lines[2] = 'usb:1-2') and
    (Lines[3] = 'UID0FA5C0DE_XXXX_MOC_B0'), 'goodix: the registration names the reader, its firmware, place and serial');
  Check(Run.Driver.Ready and (Run.Model.WaitingReads($83) = 1), 'goodix: ready, one bulk IN read posted');

  Run.Model.Commands := '';
  Ask(Run, FingerprintDriverEnroll, 'FP1-20261223-2-0000ABCD-root', nil);
  Pump(Run);
  Check(AnswerOf(Run.Channel, FingerprintDriverEnroll, Message, Stages, Retries, Touches) and
    (Message.Status = ErrorNone), 'goodix: an enrolment completes');
  Check((Stages = 12) and (Retries = 1) and (Touches = 13), 'goodix: 12 stages told, one retry to center, 13 touches');
  Commands := Run.Model.Commands;
  Check(Copy(Commands, 1, 27) = 'E0 A6 A1 A2 A2 A0 B0 A2 A0 ', 'goodix: shield, list, new template, captures, '
    + 'step, finger lifted');
  Check(Copy(Commands, Length(Commands) - 8, 9) = 'A3 A4 E0 ', 'goodix: duplicate check, commit, shield off');
  Template := MessageTemplate(Message);
  Check((Length(Template) = 32) and (Template[0] = 1) and (MessageText(Message) = 'FP1-20261223-2-0000ABCD-root'),
    'goodix: the answer has the template id and user id');
  Check((Length(Run.Model.FingerIds) = 1) and (Run.Model.FingerIds[0][70 - 2 + 1] = Ord('F')),
    'goodix: the commit gave the reader the finger id');

  Run.Model.Commands := '';
  Ask(Run, FingerprintDriverIdentify, '', nil);
  Ask(Run, FingerprintDriverList, '', nil);
  Check(TakeMessage(Run.Channel, Message) and (Message.Code = FingerprintDriverList) and (Message.Status = ErrorBusy),
    'goodix: a request while busy is answered busy');
  Pump(Run);
  Check(AnswerOf(Run.Channel, FingerprintDriverIdentify, Message, Stages, Retries, Touches) and (Message.Value = 1) and
    (HexText(MessageTemplate(Message)) = HexText(Template)) and (Run.Model.Commands = 'E0 A2 A5 E0 '),
    'goodix: an identification matches the template');
  Check(HexText(Run.Model.LastPayload) = '', 'goodix: the shield off has no payload');

  Ask(Run, FingerprintDriverList, '', nil);
  Pump(Run);
  Check(AnswerOf(Run.Channel, FingerprintDriverList, Message, Stages, Retries, Touches) and (Message.Value = 1) and
    (Pos(HexText(Template) + ' FP1-20261223-2-0000ABCD-root', MessageText(Message)) = 1), 'goodix: the template list');

  { A cancel while the reader waits for a finger. }
  Ask(Run, FingerprintDriverIdentify, '', nil);
  Ask(Run, FingerprintDriverCancel, '', nil);
  Check(AnswerOf(Run.Channel, FingerprintDriverIdentify, Message, Stages, Retries, Touches) and
    (Message.Status = ErrorCanceled), 'goodix: a cancel answers the identification');
  Pump(Run);
  Check(not TakeMessage(Run.Channel, Message), 'goodix: the late answers are not looked at');
  Ask(Run, FingerprintDriverList, '', nil);
  Pump(Run);
  Check(AnswerOf(Run.Channel, FingerprintDriverList, Message, Stages, Retries, Touches) and (Message.Status = 0),
    'goodix: the next request runs');

  Ask(Run, FingerprintDriverDelete, 'FP1-20261223-2-0000ABCD-root', Template);
  Pump(Run);
  Check(AnswerOf(Run.Channel, FingerprintDriverDelete, Message, Stages, Retries, Touches) and
    (Message.Status = ErrorNone) and (Length(Run.Model.FingerIds) = 0), 'goodix: a template deleted');
  Check(HexText(Run.Model.LastPayload) = HexText(EncodeFingerId(Template, 'FP1-20261223-2-0000ABCD-root')),
    'goodix: the delete names the finger id');

  { No answer: 2 s for the acknowledgement. }
  Run.Model.Silent := True;
  Ask(Run, FingerprintDriverList, '', nil);
  Inc(TestNow, 2001);
  Run.Driver.TimerDue(TestNow);
  Check(AnswerOf(Run.Channel, FingerprintDriverList, Message, Stages, Retries, Touches) and
    (Message.Status = ErrorTimedOut), 'goodix: no answer in 2 s is a timeout');
  Run.Model.Silent := False;
  Run.Model.CorruptNext := True;
  Ask(Run, FingerprintDriverList, '', nil);
  Pump(Run);
  Check(AnswerOf(Run.Channel, FingerprintDriverList, Message, Stages, Retries, Touches) and
    (Message.Status = ErrorCorrupted), 'goodix: a package with a wrong CRC fails the request');

  CloseStubPeer(Run.Channel);
  Run.Driver.ServeService;
  Check(Run.Driver.ServiceChannel = -1, 'goodix: lets go of a channel the service closed');
  Run.Model.Unplug;
  Settle(Run.Driver);
  Check(Run.Model.Outstanding = 0, 'goodix: nothing outstanding after the unplug');
  StopReader(Run);
end;

procedure TestStarts;
var
  Run: TReaderRun;
  Message: TFingerprintMessage;
begin
  StartReader('IAP', False, Run);
  Check(not Run.Driver.Ready and not TakeMessage(Run.Channel, Message) and (Run.Model.Commands = 'D0 '),
    'goodix: a reader in its boot loader firmware is not registered');
  StopReader(Run);
  StartReader('APP', True, Run);
  Check(Run.Driver.Ready and (Run.Model.Commands = 'D0 C0 A6 A7 ') and TakeMessage(Run.Channel, Message) and
    (Message.Code = FingerprintDriverRegister), 'goodix: an unreadable template list clears the reader');
  StopReader(Run);
end;

procedure TestGoodixFingerprint;
begin
  TestProtocol;
  TestReader;
  TestStarts;
end;

end.
