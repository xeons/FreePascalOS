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
  Modelled USB devices for the user-mode USB drivers' host test, each a
  TModelUsbBus that answers as the real device does:

    - TQmkModel: a QMK keyboard's raw HID interface speaking VIA (its
      protocol version, a lighting channel with a brightness, the
      unhandled answer FFh to everything else), or a silent one;
    - TPadModel: a game controller that keeps every message it was
      sent (on its OUT endpoint or as SET_REPORT) and answers
      GET_REPORT with a fixed feature report;
    - TKeyboardModel: QEMU's USB keyboard, its device descriptor
      answered and the control policy of a grant (Relay.UsbPolicy)
      applied, so a refused request fails as it does in the kernel.
}
unit UsbDriverModels;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.UsbBus,
  Driver.UsbReplay,
  Drivers.QmkVia;

type
  TQmkModel = class(TModelUsbBus)
  protected
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; override;
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
  public
    Version: Word;
    { The channel that has lights (0: none) and its brightness. }
    Channel: Byte;
    Brightness: Byte;
    Silent: Boolean;
    Sets: LongInt;
    InEndpoint: Byte;
  end;

  TSentMessage = record
    { 0 for the OUT endpoint, else the SET_REPORT's setup packet. }
    Setup: QWord;
    Data: TBytes;
  end;

  TPadModel = class(TModelUsbBus)
  protected
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; override;
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
  public
    Sent: array of TSentMessage;
    FeatureAsks: LongInt;
    function SentHex(Index: LongInt): string;
  end;

  TKeyboardModel = class(TModelUsbBus)
  protected
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
  end;

implementation

uses
  Relay.UsbPolicy;

function TQmkModel.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
var
  Answer: TBytes;
begin
  Result := ErrorNone;
  if Silent or (Length(Data) < 4) then
    Exit;
  Answer := Copy(Data);
  SetLength(Answer, QmkRawReportSize);
  case Data[0] of
    ViaGetProtocolVersion:
      begin
        Answer[1] := Hi(Version);
        Answer[2] := Lo(Version);
      end;
    ViaCustomGetValue:
      if (Channel <> 0) and (Data[1] = Channel) and (Data[2] = ViaValueBrightness) then
        Answer[3] := Brightness
      else
        Answer[0] := ViaUnhandled;
    ViaCustomSetValue:
      if (Channel <> 0) and (Data[1] = Channel) and (Data[2] = ViaValueBrightness) then
      begin
        Brightness := Data[3];
        Inc(Sets);
      end
      else
        Answer[0] := ViaUnhandled;
  else
    Answer[0] := ViaUnhandled;
  end;
  SendReport(InEndpoint, Answer);
end;

function TQmkModel.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
begin
  Answer := nil;
  Result := CheckUsbControl(FDescription, Setup, Length(Data));
end;

function TPadModel.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
var
  Message: TSentMessage;
begin
  Message.Setup := 0;
  Message.Data := Copy(Data);
  Insert(Message, Sent, Length(Sent));
  Result := ErrorNone;
end;

function TPadModel.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
var
  Message: TSentMessage;
  Fields: TUsbSetupFields;
  Index: LongInt;
begin
  Answer := nil;
  Fields := DecodeUsbSetup(Setup);
  Result := CheckUsbControl(FDescription, Setup, Fields.Length);
  if Result <> ErrorNone then
    Exit;
  if (Fields.RequestType and UsbDirectionIn) <> 0 then
  begin
    Inc(FeatureAsks);
    SetLength(Answer, Fields.Length);
    for Index := 0 to High(Answer) do
      Answer[Index] := Byte(Index);
    if Length(Answer) > 0 then
      Answer[0] := Byte(Fields.Value);
    Exit;
  end;
  Message.Setup := Setup;
  Message.Data := Copy(Data);
  Insert(Message, Sent, Length(Sent));
end;

function TPadModel.SentHex(Index: LongInt): string;
begin
  if (Index < 0) or (Index > High(Sent)) then
    Result := '(none)'
  else
    Result := BytesToHex(Sent[Index].Data);
end;

function TKeyboardModel.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
const
  DeviceDescriptor: array[0..17] of Byte = ($12, $01, $00, $02, $00, $00, $00, $40, $27, $06, $01, $00, $00, $00,
    $01, $04, $0B, $01);
var
  Fields: TUsbSetupFields;
  Index: LongInt;
begin
  Answer := nil;
  Fields := DecodeUsbSetup(Setup);
  Result := CheckUsbControl(FDescription, Setup, Fields.Length);
  if Result <> ErrorNone then
    Exit;
  if (Fields.RequestType = $80) and (Fields.Request = $06) and (Fields.Value = $0100) then
  begin
    SetLength(Answer, Length(DeviceDescriptor));
    for Index := 0 to High(DeviceDescriptor) do
      Answer[Index] := DeviceDescriptor[Index];
  end;
end;

end.
