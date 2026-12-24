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
  The Goodix match-on-chip fingerprint reader driver (docs/architecture/
  driver-framework-user-mode-u3.md, "Fingerprints"): a class service
  driver; the fingerprint service keeps who enrolled what. The reader
  keeps the templates and matches on its chip (Goodix.Protocol): the
  driver only runs its commands.

  One command at a time: the package goes out on bulk OUT, the reader
  acknowledges it and then answers, both on bulk IN (one read kept
  posted, its data assembled into packages). The acknowledgement must
  come within 2 s, the answer within 5 s, except for a command that
  waits for a finger (a capture, waiting for the finger to lift).

  At the start: the serial number (the string descriptor), which
  libfprint's goodixmoc expects to end in "B0" (it says so and goes on,
  and so does this driver: libfprint read for behaviour); the serial is
  given to the service with the reader. Then the firmware's version (an
  "APP" firmware, not the boot loader's), the sensor configuration written to its flash (which
  answers how many templates it holds), the template list (if it
  cannot be read, every template is deleted). Then the reader is
  registered with the service, which asks for:

    enrol      the power button shield on, the template list (full:
               refused), a new template, then as many touches as the
               reader takes (12 for the 609c family, else 8): a
               capture (its quality and coverage against the
               configuration's thresholds), the enrolment step (too
               much overlap with the previous touch: lift the finger),
               the finger lifted; then the duplicate check, the commit
               with the template id and user id, the shield off;
    identify   the shield on, a capture, an identification, the shield
               off;
    list, delete, delete all.
}
unit Goodix.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Goodix.Protocol,
  Fingerprint.Messages;

type
  TGoodixOperation = (OperationNone, OperationStart, OperationEnroll, OperationIdentify, OperationList,
    OperationDelete, OperationDeleteAll);

  TGoodixStep = (StepIdle, StepVersion, StepConfiguration, StepStartList, StepStartDeleteAll, StepShieldOn,
    StepEnrollList, StepEnrollStart, StepCapture, StepEnrollUpdate, StepFingerUp, StepCheckDuplicate,
    StepCommit, StepIdentify, StepShieldOff, StepList, StepDelete, StepDeleteAll);

  TGoodixDriver = class(TUsbClassDriver)
  private
    FBulkIn, FBulkOut: Byte;
    FAssembler: TGoodixAssembler;
    FReadPosted: Boolean;
    FSequence: Byte;
    FCommand: Byte;
    FAcknowledged: Boolean;
    FWaitsForFinger: Boolean;
    FDeadline: QWord;
    FOperation: TGoodixOperation;
    FStep: TGoodixStep;
    FShieldOn: Boolean;
    FStages, FStage: LongInt;
    FMaximumPrints: LongInt;
    FFirmware: string;
    FSerial: string;
    FTemplateId: TBytes;
    FUserId: string;
    FEndStatus: LongInt;
    FAnswer: TFingerprintMessage;
    FReady: Boolean;
    FRegistered: Boolean;
    FCommandsSent: LongInt;
    procedure PostRead;
    procedure Send(Command0, Command1: Byte; const Payload: TBytes; WaitsForFinger: Boolean);
    procedure Take(const Package: TBytes);
    procedure Answered(const Response: TGoodixResponse);
    procedure Fail(Status: LongInt; const Why: string);
    procedure Finish(Status: LongInt);
    procedure EndOperation;
    procedure Register;
    procedure AskVersion;
    procedure SerialRead(const Completion: TUsbCompletion);
    procedure Tell(Code: LongWord; Status, Value, Value2: LongInt);
    procedure Capture;
    procedure Begin_(Operation: TGoodixOperation; const Request: TFingerprintMessage);
    procedure StartedAnswered(const Response: TGoodixResponse);
    procedure EnrollAnswered(const Response: TGoodixResponse);
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
  public
    constructor Create;
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    procedure ServeService; override;
    function NextTimer: QWord; override;
    procedure TimerDue(Time: QWord); override;
    property Ready: Boolean read FReady;
    property Registered: Boolean read FRegistered;
    property Stages: LongInt read FStages;
    property MaximumPrints: LongInt read FMaximumPrints;
    property Firmware: string read FFirmware;
    property Serial: string read FSerial;
    property Step: TGoodixStep read FStep;
    property Operation: TGoodixOperation read FOperation;
    property CommandsSent: LongInt read FCommandsSent;
  end;

{ How many touches an enrolment takes on Product. }
function GoodixEnrollStages(Product: Word): LongInt;
{ Product is one of libfprint's goodixmoc readers. }
function GoodixKnownProduct(Product: Word): Boolean;

implementation

uses
  Sys.Objects;

const
  TagOut = 1;
  TagIn = 2;
  TagDeviceDescriptor = 3;
  TagSerial = 4;
  DeviceDescriptorBytes = 18;
  StringDescriptorBytes = 255;
  LanguageEnglishUs = $0409;
  ReadBytes = 2048;
  AcknowledgeMilliseconds = 2000;
  AnswerMilliseconds = 5000;
  DefaultStages = 8;
  IdentifyCoverage = 35;
  { The products of 12 touches (libfprint's list). }
  TwelveStageProducts: array[0..23] of Word = ($6496, $60A2, $60A4, $6014, $6092, $6094, $609A, $609C, $60BC,
    $60C2, $6304, $631C, $633C, $634C, $6384, $639C, $63AC, $63BC, $63CC, $650A, $650C, $6582, $6A94, $659A);
  KnownProducts: array[0..31] of Word = ($5840, $6014, $6092, $6094, $609A, $609C, $60A2, $60A4, $60BC, $60C2,
    $6304, $631C, $633C, $634C, $6384, $639C, $63AC, $63BC, $63CC, $6496, $650A, $650C, $6512, $6582, $6584, $658C,
    $6592, $6594, $659A, $659C, $689A, $6A94);

function GoodixKnownProduct(Product: Word): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(KnownProducts) do
    if KnownProducts[Index] = Product then
      Exit(True);
  Result := False;
end;

function GoodixEnrollStages(Product: Word): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(TwelveStageProducts) do
    if TwelveStageProducts[Index] = Product then
      Exit(12);
  Result := DefaultStages;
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

function Zeros(Count: LongInt): TBytes;
begin
  Result := nil;
  SetLength(Result, Count);
  FillChar(Result[0], Count, 0);
end;

constructor TGoodixDriver.Create;
begin
  inherited Create;
  FAssembler := TGoodixAssembler.Create;
end;

destructor TGoodixDriver.Destroy;
begin
  FAssembler.Free;
  inherited Destroy;
end;

function TGoodixDriver.Name: string;
begin
  Result := 'goodix-fingerprint';
end;

function TGoodixDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TGoodixDriver.ClassKind: LongWord;
begin
  Result := DriverClassService;
end;

function TGoodixDriver.StartUsb: LongInt;
var
  Found: TAbiGrantUsbEndpoint;
begin
  if not GoodixKnownProduct(FUsbDescription.Product) then
  begin
    Say(Format('27c6:%.4x is not a match-on-chip reader this driver knows', [FUsbDescription.Product]));
    Exit(ErrorNoDevice);
  end;
  { libfprint's endpoints (OUT 01h, IN 83h) unless the interface says
    otherwise. }
  FBulkOut := $01;
  FBulkIn := $83;
  if FindUsbEndpoint(FUsbDescription, 2, False, Found) then
    FBulkOut := Found.Address;
  if FindUsbEndpoint(FUsbDescription, 2, True, Found) then
    FBulkIn := Found.Address;
  FStages := GoodixEnrollStages(FUsbDescription.Product);
  FMaximumPrints := GoodixMaximumFingers;
  PostRead;
  FOperation := OperationStart;
  FStep := StepVersion;
  FDeadline := Now + AcknowledgeMilliseconds;
  if not Submit(UsbControlTransfer(TagDeviceDescriptor, $80, 6, $0100, 0, nil, DeviceDescriptorBytes)) then
    AskVersion;
  Result := ErrorNone;
end;

procedure TGoodixDriver.AskVersion;
begin
  if FSerial = '' then
    Say('the reader has no serial number')
  else if not FSerial.EndsWith('B0') then
    Say(Format('serial %s does not end in B0, which libfprint does not support either; going on', [FSerial]));
  Send(GoodixGetVersion, GoodixDefault, Bytes([0]), False);
end;

{ The device descriptor's iSerialNumber, then that string. }
procedure TGoodixDriver.SerialRead(const Completion: TUsbCompletion);
var
  Index: LongInt;
begin
  if Completion.Tag = TagDeviceDescriptor then
  begin
    if (Completion.Status = ErrorNone) and (Completion.Moved >= DeviceDescriptorBytes) and
       (Completion.Data[16] <> 0) and
       Submit(UsbControlTransfer(TagSerial, $80, 6, $0300 or Completion.Data[16], LanguageEnglishUs, nil,
         StringDescriptorBytes)) then
      Exit;
    AskVersion;
    Exit;
  end;
  FSerial := '';
  if (Completion.Status = ErrorNone) and (Completion.Moved >= 2) and (Completion.Data[1] = 3) then
  begin
    Index := 2;
    while (Index + 1 < LongInt(Completion.Moved)) and (Index + 1 < Completion.Data[0]) do
    begin
      { The serial's characters are ASCII; others shown as "?". }
      if (Completion.Data[Index + 1] = 0) and (Completion.Data[Index] in [$20..$7E]) then
        FSerial := FSerial + Char(Completion.Data[Index])
      else
        FSerial := FSerial + '?';
      Inc(Index, 2);
    end;
  end;
  AskVersion;
end;

procedure TGoodixDriver.PostRead;
var
  Transfer: TUsbTransfer;
begin
  if FReadPosted or FGone then
    Exit;
  Transfer := Default(TUsbTransfer);
  Transfer.Tag := TagIn;
  Transfer.Operation := DriverUsbBulkIn;
  Transfer.Endpoint := FBulkIn;
  Transfer.Length := ReadBytes;
  FReadPosted := Submit(Transfer);
end;

procedure TGoodixDriver.Send(Command0, Command1: Byte; const Payload: TBytes; WaitsForFinger: Boolean);
var
  Transfer: TUsbTransfer;
begin
  Transfer := Default(TUsbTransfer);
  Transfer.Tag := TagOut;
  Transfer.Operation := DriverUsbBulkOut;
  Transfer.Endpoint := FBulkOut;
  Transfer.Data := BuildGoodixPackage(Command0, Command1, FSequence, Payload);
  Transfer.Length := Length(Transfer.Data);
  Inc(FSequence);
  FCommand := Command0;
  FAcknowledged := False;
  FWaitsForFinger := WaitsForFinger;
  FDeadline := Now + AcknowledgeMilliseconds;
  Inc(FCommandsSent);
  if not Submit(Transfer) then
    Fail(ErrorNoDevice, 'the command cannot be sent');
end;

function TGoodixDriver.NextTimer: QWord;
begin
  Result := FDeadline;
end;

procedure TGoodixDriver.TimerDue(Time: QWord);
begin
  if (FDeadline <> 0) and (Time >= FDeadline) then
  begin
    FDeadline := 0;
    Fail(ErrorTimedOut, Format('no answer to command %.2Xh', [FCommand]));
  end;
end;

procedure TGoodixDriver.UsbCompleted(const Completion: TUsbCompletion);
var
  Package: TBytes;
  Bad: Boolean;
begin
  case Completion.Tag of
    TagDeviceDescriptor, TagSerial:
      if FOperation = OperationStart then
        SerialRead(Completion);
    TagOut:
      if Completion.Status <> ErrorNone then
      begin
        if Completion.Status = ErrorNoDevice then
          FGone := True;
        Fail(Completion.Status, 'the command was not taken');
      end;
    TagIn:
      begin
        FReadPosted := False;
        if Completion.Status = ErrorNoDevice then
        begin
          FGone := True;
          Fail(ErrorNoDevice, 'the reader is gone');
          Exit;
        end;
        if (Completion.Status = ErrorNone) and (Completion.Moved > 0) then
        begin
          FAssembler.Add(Copy(Completion.Data, 0, Completion.Moved));
          while FAssembler.Take(Package, Bad) do
            if Bad then
              Fail(ErrorCorrupted, 'a package with a wrong CRC came')
            else
              Take(Package);
        end;
        PostRead;
      end;
  end;
end;

procedure TGoodixDriver.Take(const Package: TBytes);
var
  Header: TGoodixHeader;
  Body: TBytes;
  Response: TGoodixResponse;
begin
  if (FStep = StepIdle) or not ParseGoodixPackage(Package, Header, Body) then
    Exit;
  if not ParseGoodixResponse(Header, Body, Response) then
  begin
    Fail(ErrorCorrupted, Format('a cut answer to %.2Xh', [Header.Command0]));
    Exit;
  end;
  if Header.Command0 = GoodixAcknowledge then
  begin
    { An acknowledgement or answer of another command (one let go by a
      cancel) is not looked at. }
    if Response.AcknowledgedCommand <> FCommand then
      Exit;
    FAcknowledged := True;
    if FWaitsForFinger then
      FDeadline := 0
    else
      FDeadline := Now + AnswerMilliseconds;
    Exit;
  end;
  if Header.Command0 <> FCommand then
    Exit;
  FDeadline := 0;
  Answered(Response);
end;

procedure TGoodixDriver.Tell(Code: LongWord; Status, Value, Value2: LongInt);
var
  Message: TFingerprintMessage;
begin
  if ServiceChannel < 0 then
    Exit;
  Message := NewFingerprintMessage(Code, Value, '');
  Message.Status := Status;
  Message.Value2 := Value2;
  SendFingerprintMessage(ServiceChannel, Message);
end;

procedure TGoodixDriver.Capture;
begin
  FStep := StepCapture;
  Tell(FingerprintEventTouch, 0, FStage, FStages);
  if FOperation = OperationEnroll then
    Send(GoodixCapture, GoodixDefault, Bytes([0, GoodixConfigurationValue(4), GoodixConfigurationValue(5)]), True)
  else
    Send(GoodixCapture, GoodixDefault, Bytes([1, GoodixConfigurationValue(10), GoodixConfigurationValue(11)]),
      True);
end;

procedure TGoodixDriver.Answered(const Response: TGoodixResponse);
var
  Lines: string;
  Index: LongInt;
begin
  case FOperation of
    OperationStart:
      StartedAnswered(Response);
    OperationEnroll:
      EnrollAnswered(Response);
    OperationIdentify:
      case FStep of
        StepShieldOn:
          begin
            if Response.Result >= GoodixFailed then
            begin
              Fail(ErrorIo, 'the power button shield cannot be set');
              Exit;
            end;
            FShieldOn := True;
            Capture;
          end;
        StepCapture:
          if Response.Result >= GoodixFailed then
            Finish(-FingerprintRetryGeneral)
          else if Response.Quality = 0 then
            Finish(-FingerprintRetryRemove)
          else if Response.Coverage < IdentifyCoverage then
            Finish(-FingerprintRetryCenter)
          else
          begin
            FStep := StepIdentify;
            Send(GoodixIdentify, GoodixDefault, Zeros(GoodixTemplateIdBytes), False);
          end;
        StepIdentify:
          begin
            FAnswer.Value := 0;
            if Response.Match and (Length(Response.Templates) = 1) then
            begin
              FAnswer.Value := 1;
              SetMessageTemplate(FAnswer, Response.Templates[0].TemplateId);
              SetMessageText(FAnswer, Response.Templates[0].UserId);
            end;
            Finish(ErrorNone);
          end;
        StepShieldOff:
          begin
            FShieldOn := False;
            EndOperation;
          end;
      end;
    OperationList:
      begin
        if Response.Result <> GoodixSuccess then
        begin
          Fail(ErrorIo, Format('the template list cannot be read (%.2Xh)', [Response.Result]));
          Exit;
        end;
        Lines := '';
        for Index := 0 to High(Response.Templates) do
          Lines := Lines + HexText(Response.Templates[Index].TemplateId) + ' ' + Response.Templates[Index].UserId + #10;
        FAnswer.Value := Length(Response.Templates);
        SetMessageText(FAnswer, Lines);
        Finish(ErrorNone);
      end;
    OperationDelete, OperationDeleteAll:
      if (Response.Result >= GoodixFailed) and (Response.Result <> GoodixFingerIdMissing) then
        Fail(ErrorIo, Format('the reader did not delete (%.2Xh)', [Response.Result]))
      else
        Finish(ErrorNone);
  end;
end;

procedure TGoodixDriver.StartedAnswered(const Response: TGoodixResponse);
begin
  case FStep of
    StepVersion:
      begin
        FFirmware := Response.FirmwareVersion;
        if Response.FirmwareType <> 'APP' then
        begin
          Fail(ErrorUnsupported, Format('the reader runs its "%s" firmware: update it (fwupd)',
            [Response.FirmwareType]));
          Exit;
        end;
        FStep := StepConfiguration;
        Send(GoodixUpdateConfiguration, GoodixWriteConfigurationToFlash, GoodixSensorConfiguration, False);
      end;
    StepConfiguration:
      begin
        FMaximumPrints := Response.MaximumPrints;
        FStep := StepStartList;
        Send(GoodixFingerList, GoodixDefault, Bytes([0]), False);
      end;
    StepStartList:
      Register;
    StepStartDeleteAll:
      if (Response.Result >= GoodixFailed) and (Response.Result <> GoodixFingerIdMissing) then
        Fail(ErrorIo, Format('the reader''s storage cannot be cleared (%.2Xh)', [Response.Result]))
      else
        Register;
  end;
end;

procedure TGoodixDriver.EnrollAnswered(const Response: TGoodixResponse);
begin
  case FStep of
    StepShieldOn:
      begin
        if Response.Result >= GoodixFailed then
        begin
          Fail(ErrorIo, 'the power button shield cannot be set');
          Exit;
        end;
        FShieldOn := True;
        FStep := StepEnrollList;
        Send(GoodixFingerList, GoodixDefault, Bytes([0]), False);
      end;
    StepEnrollList:
      if Response.Result <> GoodixSuccess then
        Fail(ErrorIo, Format('the template list cannot be read (%.2Xh)', [Response.Result]))
      else if Length(Response.Templates) >= FMaximumPrints then
        Fail(ErrorNoSpace, 'the reader holds as many templates as it can')
      else
      begin
        FStep := StepEnrollStart;
        Send(GoodixEnrollStart, GoodixDefault, Bytes([0]), False);
      end;
    StepEnrollStart:
      if Response.Result <> GoodixSuccess then
        Fail(ErrorIo, Format('the reader cannot start a template (%.2Xh)', [Response.Result]))
      else
      begin
        FTemplateId := Response.TemplateId;
        FStage := 0;
        Capture;
      end;
    StepCapture:
      if Response.Result >= GoodixFailed then
      begin
        Tell(FingerprintEventProgress, FingerprintRetryGeneral, FStage, FStages);
        Capture;
      end
      else if (Response.Quality < GoodixConfigurationValue(4)) or (Response.Coverage < GoodixConfigurationValue(5)) then
      begin
        Tell(FingerprintEventProgress, FingerprintRetryCenter, FStage, FStages);
        Capture;
      end
      else
      begin
        FStep := StepEnrollUpdate;
        Send(GoodixEnroll, GoodixDefault, Bytes([1, GoodixConfigurationValue(2), GoodixConfigurationValue(3)]), False);
      end;
    StepEnrollUpdate:
      begin
        if Response.PreOverlay > GoodixConfigurationValue(3) then
          Tell(FingerprintEventProgress, FingerprintRetryRemove, FStage, FStages)
        else if Response.Rollback then
          Tell(FingerprintEventProgress, FingerprintRetryGeneral, FStage, FStages)
        else
        begin
          Inc(FStage);
          Tell(FingerprintEventProgress, 0, FStage, FStages);
        end;
        if FStage >= FStages then
        begin
          FStep := StepCheckDuplicate;
          Send(GoodixCheckDuplicate, GoodixDefault, Bytes([0, GoodixConfigurationValue(4),
            GoodixConfigurationValue(5)]), False);
        end
        else
        begin
          FStep := StepFingerUp;
          Send(GoodixFingerMode, GoodixSetFingerUp, Bytes([0]), True);
        end;
      end;
    StepFingerUp:
      if Response.Result = GoodixWaitFingerUpTimeout then
        Send(GoodixFingerMode, GoodixSetFingerUp, Bytes([0]), True)
      else
        Capture;
    StepCheckDuplicate:
      if Response.Duplicate then
      begin
        if Length(Response.Templates) = 1 then
          SetMessageText(FAnswer, Response.Templates[0].UserId);
        Finish(ErrorExists);
      end
      else
      begin
        FStep := StepCommit;
        Send(GoodixCommitEnrollment, GoodixDefault, EncodeFingerId(FTemplateId, FUserId), False);
      end;
    StepCommit:
      if Response.Result >= GoodixFailed then
        Fail(ErrorIo, Format('the reader did not keep the template (%.2Xh)', [Response.Result]))
      else
      begin
        SetMessageTemplate(FAnswer, FTemplateId);
        SetMessageText(FAnswer, FUserId);
        Finish(ErrorNone);
      end;
    StepShieldOff:
      begin
        FShieldOn := False;
        EndOperation;
      end;
  end;
end;

procedure TGoodixDriver.Register;
var
  Message: TFingerprintMessage;
begin
  FReady := True;
  FOperation := OperationNone;
  FStep := StepIdle;
  Say(Format('reader %.4x:%.4x, firmware %s, %d templates, %d touches to enrol', [FUsbDescription.Vendor,
    FUsbDescription.Product, FFirmware, FMaximumPrints, FStages]));
  if ServiceChannel < 0 then
  begin
    Say('no fingerprint service to register with');
    Exit;
  end;
  Message := NewFingerprintMessage(FingerprintDriverRegister, FMaximumPrints, LowerCase(IntToHex(
    FUsbDescription.Vendor, 4) + ':' + IntToHex(FUsbDescription.Product, 4)) + #10 + FFirmware + #10 +
    string(PChar(@FUsbDescription.Location[0])) + #10 + FSerial);
  Message.Value2 := FStages;
  FRegistered := SendFingerprintMessage(ServiceChannel, Message) = ErrorNone;
end;

procedure TGoodixDriver.Fail(Status: LongInt; const Why: string);
begin
  if FOperation = OperationNone then
    Exit;
  Say(Why);
  if FOperation = OperationStart then
  begin
    if (FStep = StepStartList) and (Status = ErrorCorrupted) then
    begin
      { The list cannot be read: start over with an empty reader. }
      FStep := StepStartDeleteAll;
      Send(GoodixDeleteTemplate, GoodixDeleteAll, nil, False);
      Exit;
    end;
    FOperation := OperationNone;
    FStep := StepIdle;
    FDeadline := 0;
    Exit;
  end;
  { The power button shield is not left on by a failed command. }
  if FGone or (Status = ErrorTimedOut) then
    FShieldOn := False;
  Finish(Status);
end;

{ The operation's answer is ready (Status; a negative one a retry
  reason): the shield off first if it is on. }
procedure TGoodixDriver.Finish(Status: LongInt);
begin
  FEndStatus := Status;
  if FShieldOn and not FGone then
  begin
    FStep := StepShieldOff;
    Send(GoodixPowerButtonShield, GoodixShieldOff, nil, False);
    Exit;
  end;
  EndOperation;
end;

procedure TGoodixDriver.EndOperation;
begin
  FDeadline := 0;
  if FEndStatus < 0 then
  begin
    { A touch that could not be read ends a verification. }
    FAnswer.Status := ErrorNone;
    FAnswer.Value := 0;
    FAnswer.Value2 := -FEndStatus;
  end
  else
    FAnswer.Status := FEndStatus;
  if ServiceChannel >= 0 then
    SendFingerprintMessage(ServiceChannel, FAnswer);
  FOperation := OperationNone;
  FStep := StepIdle;
end;

procedure TGoodixDriver.Begin_(Operation: TGoodixOperation; const Request: TFingerprintMessage);
begin
  FAnswer := NewFingerprintMessage(Request.Code, 0, '');
  FOperation := Operation;
  FEndStatus := ErrorNone;
  case Operation of
    OperationEnroll:
      begin
        FUserId := MessageText(Request);
        if Length(FUserId) > GoodixUserIdBytes then
          SetLength(FUserId, GoodixUserIdBytes);
        FStep := StepShieldOn;
        Send(GoodixPowerButtonShield, GoodixShieldOn, nil, False);
      end;
    OperationIdentify:
      begin
        FStep := StepShieldOn;
        Send(GoodixPowerButtonShield, GoodixShieldOn, nil, False);
      end;
    OperationList:
      begin
        FStep := StepList;
        Send(GoodixFingerList, GoodixDefault, Bytes([0]), False);
      end;
    OperationDelete:
      begin
        FStep := StepDelete;
        Send(GoodixDeleteTemplate, GoodixDefault, EncodeFingerId(MessageTemplate(Request), MessageText(Request)),
          False);
      end;
    OperationDeleteAll:
      begin
        FStep := StepDeleteAll;
        Send(GoodixDeleteTemplate, GoodixDeleteAll, nil, False);
      end;
  end;
end;

procedure TGoodixDriver.ServeService;
var
  Request, Answer: TFingerprintMessage;
  Status: LongInt;
begin
  if ServiceChannel < 0 then
    Exit;
  repeat
    Status := ReceiveFingerprintMessage(ServiceChannel, 0, Request);
    if (Status = ErrorTimedOut) or (Status = ErrorWouldBlock) then
      Exit;
    if Status <> ErrorNone then
    begin
      Say('the fingerprint service closed its channel');
      CloseHandle(ServiceChannel);
      ServiceChannel := -1;
      Exit;
    end;
    if Request.Code = FingerprintDriverCancel then
    begin
      { The reader's wait for a finger is let go: what it answers later
        is not looked at (libfprint cancels the read the same way). }
      if FOperation in [OperationEnroll, OperationIdentify] then
      begin
        FEndStatus := ErrorCanceled;
        FAnswer.Status := ErrorCanceled;
        FShieldOn := False;
        EndOperation;
        FDeadline := 0;
      end;
      Continue;
    end;
    if not FReady or (FOperation <> OperationNone) or FGone then
    begin
      Answer := NewFingerprintMessage(Request.Code, 0, '');
      if FGone then
        Answer.Status := ErrorNoDevice
      else
        Answer.Status := ErrorBusy;
      SendFingerprintMessage(ServiceChannel, Answer);
      Continue;
    end;
    case Request.Code of
      FingerprintDriverEnroll: Begin_(OperationEnroll, Request);
      FingerprintDriverIdentify: Begin_(OperationIdentify, Request);
      FingerprintDriverList: Begin_(OperationList, Request);
      FingerprintDriverDelete: Begin_(OperationDelete, Request);
      FingerprintDriverDeleteAll: Begin_(OperationDeleteAll, Request);
    else
      begin
        Answer := NewFingerprintMessage(Request.Code, 0, '');
        Answer.Status := ErrorUnsupported;
        SendFingerprintMessage(ServiceChannel, Answer);
      end;
    end;
  until False;
end;

end.
