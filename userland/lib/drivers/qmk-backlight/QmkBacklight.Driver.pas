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
  The qmk-backlight package's driver: a QMK keyboard's backlight over
  VIA on its raw HID interface (the Framework Laptop 16's keyboard and
  macropad modules, 32AC:00xx), in user mode. The kernel's own build is
  Drivers.QmkKeyboardBacklight; both speak Drivers.QmkVia, and the
  kernel checked the interface is QMK's raw HID before binding it here.

  The keyboard answers each 32-byte command sent on the interrupt OUT
  endpoint with 32 bytes on the interrupt IN endpoint (two reads are
  kept posted). One command is in flight at a time, each given
  AnswerMilliseconds; at the start the protocol version is asked, then
  each lighting channel's brightness until one answers, and the light
  is published (DriverClassEventLightPublished) with its level. A
  keyboard that does not answer VIA, or has no lighting channel, keeps
  the interface and publishes nothing, as the kernel's build does.

  The light's requests (controls): DriverControlLightSet (Value: the
  percent) sets the brightness, completed when the keyboard answered;
  DriverControlLightGet reads it again (Value of the completion: the
  percent), or answers the last known level if the keyboard is slow.
}
unit QmkBacklight.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Drivers.QmkVia;

const
  AnswerMilliseconds = 100;
  PostedReads = 2;

type
  TQmkStage = (StageVersion, StageChannels, StageReady, StageIdle);

  TQmkCommand = record
    Report: TQmkRawReport;
    { The request it answers (Code 0: the driver's own). }
    Request: TDriverRequest;
    HasRequest: Boolean;
  end;

  TQmkBacklightDriver = class(TUsbClassDriver)
  private
    FIn: TAbiGrantUsbEndpoint;
    FOut: TAbiGrantUsbEndpoint;
    FStage: TQmkStage;
    FChannelIndex: LongInt;
    FChannel: Byte;
    FPercent: LongWord;
    FVersion: Word;
    FQueue: array of TQmkCommand;
    FInFlight: Boolean;
    FCurrent: TQmkCommand;
    FAnswerDue: QWord;
    FReadsPosted: LongInt;
    FPublished: Boolean;
    FSetsDone: LongWord;
    procedure PostReads;
    procedure Enqueue(const Report: TQmkRawReport; const Request: TDriverRequest; HasRequest: Boolean);
    procedure SendNext;
    procedure QueryChannel;
    procedure TakeAnswer(const Answer: TQmkRawReport);
    procedure Unanswered;
    procedure Finish(const Answer: TQmkRawReport; Answered: Boolean);
    procedure PublishLight;
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
    procedure ClassRequest(const Request: TDriverRequest); override;
  public
    function Name: string; override;
    function Version: string; override;
    function NextTimer: QWord; override;
    procedure TimerDue(TimeNow: QWord); override;
    property Percent: LongWord read FPercent;
    property Channel: Byte read FChannel;
    property Stage: TQmkStage read FStage;
    property SetsDone: LongWord read FSetsDone;
  end;

implementation

const
  Channels: array[0..2] of Byte = (ViaChannelRgbMatrix, ViaChannelLedMatrix, ViaChannelBacklight);
  TagRead = 1;
  TagCommand = 2;

function TQmkBacklightDriver.Name: string;
begin
  Result := 'qmk-backlight';
end;

function TQmkBacklightDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TQmkBacklightDriver.ClassKind: LongWord;
begin
  Result := DriverClassKeyboardLight;
end;

procedure TQmkBacklightDriver.PostReads;
begin
  while (FReadsPosted < PostedReads) and not FGone do
  begin
    if not Submit(UsbInterruptInTransfer(TagRead, FIn.Address, QmkRawReportSize)) then
      Exit;
    Inc(FReadsPosted);
  end;
end;

function TQmkBacklightDriver.StartUsb: LongInt;
var
  Query: TQmkRawReport;
  NoRequest: TDriverRequest;
begin
  if not FindUsbEndpoint(FUsbDescription, UsbTransferInterrupt, True, FIn) or
     not FindUsbEndpoint(FUsbDescription, UsbTransferInterrupt, False, FOut) then
  begin
    Say('the interface has no interrupt IN and OUT endpoints');
    Exit(ErrorNoDevice);
  end;
  FStage := StageVersion;
  PostReads;
  BuildProtocolVersionQuery(Query);
  NoRequest := Default(TDriverRequest);
  Enqueue(Query, NoRequest, False);
  Result := ErrorNone;
end;

procedure TQmkBacklightDriver.Enqueue(const Report: TQmkRawReport; const Request: TDriverRequest;
  HasRequest: Boolean);
begin
  SetLength(FQueue, Length(FQueue) + 1);
  FQueue[High(FQueue)].Report := Report;
  FQueue[High(FQueue)].Request := Request;
  FQueue[High(FQueue)].HasRequest := HasRequest;
  SendNext;
end;

procedure TQmkBacklightDriver.SendNext;
var
  Data: TBytes;
begin
  if FInFlight or (Length(FQueue) = 0) or FGone then
    Exit;
  FCurrent := FQueue[0];
  Delete(FQueue, 0, 1);
  SetLength(Data, QmkRawReportSize);
  Move(FCurrent.Report[0], Data[0], QmkRawReportSize);
  if not Submit(UsbInterruptOutTransfer(TagCommand, FOut.Address, Data)) then
  begin
    Finish(FCurrent.Report, False);
    Exit;
  end;
  FInFlight := True;
  FAnswerDue := Now + AnswerMilliseconds;
end;

procedure TQmkBacklightDriver.QueryChannel;
var
  Query: TQmkRawReport;
  NoRequest: TDriverRequest;
begin
  if FChannelIndex > High(Channels) then
  begin
    Say('VIA answers, but no lighting channel does (a module without lights)');
    FStage := StageIdle;
    Exit;
  end;
  BuildBrightnessQuery(Channels[FChannelIndex], Query);
  NoRequest := Default(TDriverRequest);
  Enqueue(Query, NoRequest, False);
end;

procedure TQmkBacklightDriver.PublishLight;
var
  Event: TAbiDriverClassEvent;
  LightName: string;
begin
  Event := BlankClassEvent(DriverClassEventLightPublished);
  Event.Percent := FPercent;
  Event.ReportTime := 0;
  LightName := Format('QMK keyboard %.4X:%.4X', [FUsbDescription.Vendor, FUsbDescription.Product]);
  StrPLCopy(@Event.Name[0], LightName, High(Event.Name));
  Publish(Event);
  FPublished := True;
end;

{ The command in flight was answered (Answered) or not. }
procedure TQmkBacklightDriver.Finish(const Answer: TQmkRawReport; Answered: Boolean);
var
  Brightness: Byte;
  Command: TQmkCommand;
begin
  Command := FCurrent;
  FInFlight := False;
  case Command.Report[0] of
    ViaGetProtocolVersion:
      if FStage = StageVersion then
      begin
        if Answered and DecodeProtocolVersion(Answer, FVersion) then
        begin
          FStage := StageChannels;
          FChannelIndex := 0;
          QueryChannel;
        end
        else
        begin
          Say('raw HID interface, but it does not answer VIA: no backlight control');
          FStage := StageIdle;
        end;
      end;
    ViaCustomGetValue:
      if FStage = StageChannels then
      begin
        if Answered and DecodeBrightness(Answer, Channels[FChannelIndex], Brightness) then
        begin
          FChannel := Channels[FChannelIndex];
          FPercent := ViaBrightnessToPercent(Brightness);
          FStage := StageReady;
          Say(Format('VIA protocol %d, %s brightness %d%%', [FVersion, StrPas(ViaChannelName(FChannel)), FPercent]));
          PublishLight;
        end
        else
        begin
          Inc(FChannelIndex);
          QueryChannel;
        end;
      end
      else if Command.HasRequest then
      begin
        if Answered and DecodeBrightness(Answer, FChannel, Brightness) then
          FPercent := ViaBrightnessToPercent(Brightness);
        Complete(Command.Request, ErrorNone, FPercent);
      end;
    ViaCustomSetValue:
      if Command.HasRequest then
      begin
        if Answered and not IsUnhandledAnswer(Answer) then
        begin
          Inc(FSetsDone);
          Complete(Command.Request, ErrorNone, FPercent);
        end
        else if FGone then
          Complete(Command.Request, ErrorNoDevice, 0)
        else
          Complete(Command.Request, ErrorIo, 0);
      end;
  end;
  SendNext;
end;

procedure TQmkBacklightDriver.TakeAnswer(const Answer: TQmkRawReport);
begin
  { An answer is the command echoed (or FFh): one not for the command in
    flight is a stale one, from before a restart. }
  if not FInFlight then
    Exit;
  if (Answer[0] <> FCurrent.Report[0]) and not IsUnhandledAnswer(Answer) then
    Exit;
  Finish(Answer, True);
end;

procedure TQmkBacklightDriver.Unanswered;
var
  Nothing: TQmkRawReport;
begin
  FillChar(Nothing, SizeOf(Nothing), 0);
  Finish(Nothing, False);
end;

procedure TQmkBacklightDriver.UsbCompleted(const Completion: TUsbCompletion);
var
  Answer: TQmkRawReport;
begin
  case Completion.Tag of
    TagRead:
      begin
        Dec(FReadsPosted);
        if Completion.Status = ErrorNone then
        begin
          FillChar(Answer, SizeOf(Answer), 0);
          if Completion.Moved > 0 then
            Move(Completion.Data[0], Answer[0], Completion.Moved);
          TakeAnswer(Answer);
        end;
        if Completion.Status <> ErrorNoDevice then
          PostReads;
      end;
    TagCommand:
      if (Completion.Status <> ErrorNone) and FInFlight then
        Unanswered;
  end;
end;

procedure TQmkBacklightDriver.ClassRequest(const Request: TDriverRequest);
var
  Report: TQmkRawReport;
  Level: Int64;
begin
  if Request.Entry.Operation <> DriverRequestControl then
  begin
    Complete(Request, ErrorUnsupported, 0);
    Exit;
  end;
  if FStage <> StageReady then
  begin
    Complete(Request, ErrorNoDevice, 0);
    Exit;
  end;
  case Request.Entry.Code of
    DriverControlLightSet:
      begin
        Level := Request.Entry.Value;
        if (Level < 0) or (Level > 100) then
        begin
          Complete(Request, ErrorInvalidArgument, 0);
          Exit;
        end;
        FPercent := LongWord(Level);
        BuildBrightnessSetting(FChannel, PercentToViaBrightness(FPercent), Report);
        Enqueue(Report, Request, True);
      end;
    DriverControlLightGet:
      begin
        BuildBrightnessQuery(FChannel, Report);
        Enqueue(Report, Request, True);
      end;
  else
    Complete(Request, ErrorUnsupported, 0);
  end;
end;

function TQmkBacklightDriver.NextTimer: QWord;
begin
  if FInFlight then
    Result := FAnswerDue
  else
    Result := 0;
end;

procedure TQmkBacklightDriver.TimerDue(TimeNow: QWord);
begin
  if FInFlight and (TimeNow >= FAnswerDue) then
    Unanswered;
end;

end.
