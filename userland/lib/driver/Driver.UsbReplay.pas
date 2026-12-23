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
  USB interface buses for tests on the development host (Driver.UsbBus):

  - TModelUsbBus: a device modelled in Pascal. A test subclasses it:
    AnswerControl answers control transfers, TakeOut takes what is sent
    on OUT endpoints, and the test (or the model, answering) calls
    SendReport, which completes the oldest interrupt IN read waiting on
    the endpoint (a report that finds none waits for one, as the
    kernel's bus ring keeps it).
  - TRecordingUsbBus: wraps another bus and writes a capture of what
    went over it: every submission, cancel and completion, in order.
  - TReplayUsbBus: plays a capture back. Every submission must be the
    one recorded next (operation, endpoint, setup packet, length and the
    bytes sent), every cancel too; completions come in the recorded
    order as soon as the transfer they complete was submitted. Anything
    else is a mismatch (Mismatches, FirstMismatch), the test's failure.

  A capture is text, a line an event:

    S <id> <operation> <endpoint> <setup> <length> <data|->
    X <id>
    C <id> <status> <moved> <data|->

  numbers in hexadecimal but status and length in decimal, data as hex
  bytes; '#' starts a comment line. Ids are the recorded run's.
}
unit Driver.UsbReplay;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Driver.UsbBus;

type
  TModelUsbBus = class(TUsbDeviceBus)
  private
    type
      TWaitingRead = record
        Id: QWord;
        Tag: QWord;
        Endpoint: Byte;
        Length: LongWord;
      end;
      TKeptReport = record
        Endpoint: Byte;
        Data: TBytes;
        Time: QWord;
      end;
    var
      FReads: array of TWaitingRead;
      FKept: array of TKeptReport;
      FCompletions: array of TUsbCompletion;
      FNextId: QWord;
    procedure AddCompletion(const Completion: TUsbCompletion);
  protected
    FDescription: TAbiGrantUsbDescription;
    { Control transfers: Status and what comes in (IN). }
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; virtual;
    { What is sent on an OUT endpoint (interrupt or bulk). }
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; virtual;
  public
    Gone: Boolean;
    Clock: QWord;
    constructor Create(const Description: TAbiGrantUsbDescription);
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; override;
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; override;
    procedure CancelTransfer(TransferId: QWord); override;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; override;
    function Outstanding: LongInt; override;
    { A report on an interrupt IN endpoint, made at Clock. }
    procedure SendReport(Endpoint: Byte; const Data: TBytes);
    { The device was unplugged: everything waiting fails. }
    procedure Unplug;
    function WaitingReads(Endpoint: Byte): LongInt;
  end;

  TRecordingUsbBus = class(TUsbDeviceBus)
  private
    FInner: TUsbDeviceBus;
    FCapture: TStringList;
  public
    constructor Create(Inner: TUsbDeviceBus);
    destructor Destroy; override;
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; override;
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; override;
    procedure CancelTransfer(TransferId: QWord); override;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; override;
    function Outstanding: LongInt; override;
    procedure Comment(const Text: string);
    property Capture: TStringList read FCapture;
  end;

  TReplayUsbBus = class(TUsbDeviceBus)
  private
    type
      TCaptureEvent = record
        Kind: Char;
        Id: QWord;
        Operation: LongWord;
        Endpoint: Byte;
        Setup: QWord;
        Length: LongWord;
        Status: LongInt;
        Moved: LongWord;
        Data: TBytes;
      end;
      TIdPair = record
        Recorded: QWord;
        Live: QWord;
        Tag: QWord;
        Operation: LongWord;
        Endpoint: Byte;
      end;
    var
      FEvents: array of TCaptureEvent;
      FPosition: LongInt;
      FPairs: array of TIdPair;
      FNextId: QWord;
      FDescription: TAbiGrantUsbDescription;
      FOutstanding: LongInt;
    function PairOf(Recorded: QWord): LongInt;
    procedure Mismatch(const Text: string);
  public
    Mismatches: LongInt;
    FirstMismatch: string;
    constructor Create(const Description: TAbiGrantUsbDescription; Capture: TStrings);
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; override;
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; override;
    procedure CancelTransfer(TransferId: QWord); override;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; override;
    function Outstanding: LongInt; override;
    { Every recorded event was played. }
    function Finished: Boolean;
    property Position: LongInt read FPosition;
    function EventCount: LongInt;
  end;

function BytesToHex(const Data: TBytes): string;
function HexToBytes(const Text: string): TBytes;
function MakeBytes(const Values: array of Byte): TBytes;

implementation

function BytesToHex(const Data: TBytes): string;
var
  Index: LongInt;
begin
  if Length(Data) = 0 then
    Exit('-');
  Result := '';
  for Index := 0 to High(Data) do
    Result := Result + IntToHex(Data[Index], 2);
end;

function HexToBytes(const Text: string): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  if (Text = '-') or (Text = '') then
    Exit;
  SetLength(Result, Length(Text) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Text, 1 + Index * 2, 2));
end;

function MakeBytes(const Values: array of Byte): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

{ --- TModelUsbBus ---------------------------------------------------------- }

constructor TModelUsbBus.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create;
  FDescription := Description;
end;

function TModelUsbBus.DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt;
begin
  Description := FDescription;
  Result := ErrorNone;
end;

function TModelUsbBus.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
begin
  Answer := nil;
  Result := ErrorBusy;
end;

function TModelUsbBus.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
begin
  Result := ErrorNone;
end;

procedure TModelUsbBus.AddCompletion(const Completion: TUsbCompletion);
begin
  SetLength(FCompletions, Length(FCompletions) + 1);
  FCompletions[High(FCompletions)] := Completion;
end;

function TModelUsbBus.Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt;
var
  Completion: TUsbCompletion;
  Answer: TBytes;
  Index: LongInt;
begin
  Inc(FNextId);
  TransferId := FNextId;
  Completion := Default(TUsbCompletion);
  Completion.Tag := Transfer.Tag;
  Completion.TransferId := TransferId;
  Completion.Operation := Transfer.Operation;
  Completion.Endpoint := Transfer.Endpoint;
  if Gone then
  begin
    Completion.Status := ErrorNoDevice;
    AddCompletion(Completion);
    Exit(ErrorNone);
  end;
  case Transfer.Operation of
    DriverUsbControl:
      begin
        Completion.Status := AnswerControl(Transfer.Setup, Transfer.Data, Answer);
        if (Byte(Transfer.Setup) and UsbDirectionIn) <> 0 then
        begin
          if Length(Answer) > Int64(Transfer.Length) then
            SetLength(Answer, Transfer.Length);
          Completion.Data := Answer;
          Completion.Moved := Length(Answer);
        end
        else
          Completion.Moved := Transfer.Length;
        AddCompletion(Completion);
      end;
    DriverUsbInterruptIn:
      begin
        for Index := 0 to High(FKept) do
          if FKept[Index].Endpoint = Transfer.Endpoint then
          begin
            Completion.Status := ErrorNone;
            Completion.Data := Copy(FKept[Index].Data, 0, Transfer.Length);
            Completion.Moved := Length(Completion.Data);
            Completion.ReportTime := FKept[Index].Time;
            Delete(FKept, Index, 1);
            AddCompletion(Completion);
            Exit(ErrorNone);
          end;
        SetLength(FReads, Length(FReads) + 1);
        FReads[High(FReads)].Id := TransferId;
        FReads[High(FReads)].Tag := Transfer.Tag;
        FReads[High(FReads)].Endpoint := Transfer.Endpoint;
        FReads[High(FReads)].Length := Transfer.Length;
      end;
    DriverUsbInterruptOut, DriverUsbBulkOut:
      begin
        Completion.Status := TakeOut(Transfer.Endpoint, Copy(Transfer.Data, 0, Transfer.Length));
        Completion.Moved := Transfer.Length;
        AddCompletion(Completion);
      end;
  else
    begin
      Completion.Status := ErrorUnsupported;
      AddCompletion(Completion);
    end;
  end;
  Result := ErrorNone;
end;

procedure TModelUsbBus.CancelTransfer(TransferId: QWord);
var
  Index: LongInt;
  Completion: TUsbCompletion;
begin
  for Index := 0 to High(FReads) do
    if FReads[Index].Id = TransferId then
    begin
      Completion := Default(TUsbCompletion);
      Completion.Tag := FReads[Index].Tag;
      Completion.TransferId := TransferId;
      Completion.Operation := DriverUsbInterruptIn;
      Completion.Endpoint := FReads[Index].Endpoint;
      Completion.Status := ErrorInterrupted;
      Delete(FReads, Index, 1);
      AddCompletion(Completion);
      Exit;
    end;
end;

function TModelUsbBus.TakeCompletion(out Completion: TUsbCompletion): Boolean;
begin
  Result := Length(FCompletions) > 0;
  if not Result then
  begin
    Completion := Default(TUsbCompletion);
    Exit;
  end;
  Completion := FCompletions[0];
  Delete(FCompletions, 0, 1);
end;

function TModelUsbBus.Outstanding: LongInt;
begin
  Result := Length(FReads) + Length(FCompletions);
end;

procedure TModelUsbBus.SendReport(Endpoint: Byte; const Data: TBytes);
var
  Index: LongInt;
  Completion: TUsbCompletion;
begin
  if Gone then
    Exit;
  for Index := 0 to High(FReads) do
    if FReads[Index].Endpoint = Endpoint then
    begin
      Completion := Default(TUsbCompletion);
      Completion.Tag := FReads[Index].Tag;
      Completion.TransferId := FReads[Index].Id;
      Completion.Operation := DriverUsbInterruptIn;
      Completion.Endpoint := Endpoint;
      Completion.Status := ErrorNone;
      Completion.Data := Copy(Data, 0, FReads[Index].Length);
      Completion.Moved := Length(Completion.Data);
      Completion.ReportTime := Clock;
      Delete(FReads, Index, 1);
      AddCompletion(Completion);
      Exit;
    end;
  SetLength(FKept, Length(FKept) + 1);
  FKept[High(FKept)].Endpoint := Endpoint;
  FKept[High(FKept)].Data := Copy(Data);
  FKept[High(FKept)].Time := Clock;
end;

procedure TModelUsbBus.Unplug;
var
  Completion: TUsbCompletion;
  Index: LongInt;
begin
  Gone := True;
  for Index := 0 to High(FReads) do
  begin
    Completion := Default(TUsbCompletion);
    Completion.Tag := FReads[Index].Tag;
    Completion.TransferId := FReads[Index].Id;
    Completion.Operation := DriverUsbInterruptIn;
    Completion.Endpoint := FReads[Index].Endpoint;
    Completion.Status := ErrorNoDevice;
    AddCompletion(Completion);
  end;
  FReads := nil;
end;

function TModelUsbBus.WaitingReads(Endpoint: Byte): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(FReads) do
    if FReads[Index].Endpoint = Endpoint then
      Inc(Result);
end;

{ --- TRecordingUsbBus ------------------------------------------------------ }

constructor TRecordingUsbBus.Create(Inner: TUsbDeviceBus);
begin
  inherited Create;
  FInner := Inner;
  FCapture := TStringList.Create;
end;

destructor TRecordingUsbBus.Destroy;
begin
  FCapture.Free;
  inherited Destroy;
end;

function TRecordingUsbBus.DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt;
begin
  Result := FInner.DescribeUsb(Description);
end;

function TRecordingUsbBus.Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt;
var
  Sent: TBytes;
begin
  Result := FInner.Submit(Transfer, TransferId);
  if Result <> ErrorNone then
    Exit;
  Sent := nil;
  if not (Transfer.Operation in [DriverUsbInterruptIn, DriverUsbBulkIn]) and
     not ((Transfer.Operation = DriverUsbControl) and ((Byte(Transfer.Setup) and UsbDirectionIn) <> 0)) then
    Sent := Copy(Transfer.Data, 0, Transfer.Length);
  FCapture.Add(Format('S %x %d %x %x %d %s', [TransferId, Transfer.Operation, Transfer.Endpoint, Transfer.Setup,
    Transfer.Length, BytesToHex(Sent)]));
end;

procedure TRecordingUsbBus.CancelTransfer(TransferId: QWord);
begin
  FCapture.Add(Format('X %x', [TransferId]));
  FInner.CancelTransfer(TransferId);
end;

function TRecordingUsbBus.TakeCompletion(out Completion: TUsbCompletion): Boolean;
begin
  Result := FInner.TakeCompletion(Completion);
  if Result then
    FCapture.Add(Format('C %x %d %d %s', [Completion.TransferId, Completion.Status, Completion.Moved,
      BytesToHex(Completion.Data)]));
end;

function TRecordingUsbBus.Outstanding: LongInt;
begin
  Result := FInner.Outstanding;
end;

procedure TRecordingUsbBus.Comment(const Text: string);
begin
  FCapture.Add('# ' + Text);
end;

{ --- TReplayUsbBus ---------------------------------------------------------- }

constructor TReplayUsbBus.Create(const Description: TAbiGrantUsbDescription; Capture: TStrings);
var
  Line: LongInt;
  Fields: TStringArray;
  Event: TCaptureEvent;
begin
  inherited Create;
  FDescription := Description;
  for Line := 0 to Capture.Count - 1 do
  begin
    if (Trim(Capture[Line]) = '') or (Capture[Line][1] = '#') then
      Continue;
    Fields := Capture[Line].Split([' ']);
    Event := Default(TCaptureEvent);
    Event.Kind := Fields[0][1];
    Event.Id := StrToQWord('$' + Fields[1]);
    case Event.Kind of
      'S':
        begin
          Event.Operation := StrToInt(Fields[2]);
          Event.Endpoint := StrToInt('$' + Fields[3]);
          Event.Setup := StrToQWord('$' + Fields[4]);
          Event.Length := StrToInt(Fields[5]);
          Event.Data := HexToBytes(Fields[6]);
        end;
      'C':
        begin
          Event.Status := StrToInt(Fields[2]);
          Event.Moved := StrToInt(Fields[3]);
          Event.Data := HexToBytes(Fields[4]);
        end;
    end;
    SetLength(FEvents, Length(FEvents) + 1);
    FEvents[High(FEvents)] := Event;
  end;
end;

function TReplayUsbBus.EventCount: LongInt;
begin
  Result := Length(FEvents);
end;

function TReplayUsbBus.DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt;
begin
  Description := FDescription;
  Result := ErrorNone;
end;

procedure TReplayUsbBus.Mismatch(const Text: string);
begin
  Inc(Mismatches);
  if FirstMismatch = '' then
    FirstMismatch := Format('event %d: %s', [FPosition + 1, Text]);
end;

function TReplayUsbBus.PairOf(Recorded: QWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPairs) do
    if FPairs[Index].Recorded = Recorded then
      Exit(Index);
  Result := -1;
end;

function TReplayUsbBus.Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt;
var
  Event: TCaptureEvent;
  Sent: TBytes;
begin
  Inc(FNextId);
  TransferId := FNextId;
  if (FPosition >= Length(FEvents)) or (FEvents[FPosition].Kind <> 'S') then
  begin
    Mismatch(Format('an unrecorded %s transfer on endpoint %x', [UsbOperationName(Transfer.Operation),
      Transfer.Endpoint]));
    Exit(ErrorIo);
  end;
  Event := FEvents[FPosition];
  Sent := nil;
  if not (Transfer.Operation in [DriverUsbInterruptIn, DriverUsbBulkIn]) and
     not ((Transfer.Operation = DriverUsbControl) and ((Byte(Transfer.Setup) and UsbDirectionIn) <> 0)) then
    Sent := Copy(Transfer.Data, 0, Transfer.Length);
  if (Event.Operation <> Transfer.Operation) or (Event.Endpoint <> Transfer.Endpoint) or
     (Event.Setup <> Transfer.Setup) or (Event.Length <> Transfer.Length) or
     (BytesToHex(Event.Data) <> BytesToHex(Sent)) then
  begin
    Mismatch(Format('%s %x %x %d %s, recorded %s %x %x %d %s', [UsbOperationName(Transfer.Operation),
      Transfer.Endpoint, Transfer.Setup, Transfer.Length, BytesToHex(Sent), UsbOperationName(Event.Operation),
      Event.Endpoint, Event.Setup, Event.Length, BytesToHex(Event.Data)]));
    Exit(ErrorIo);
  end;
  SetLength(FPairs, Length(FPairs) + 1);
  FPairs[High(FPairs)].Recorded := Event.Id;
  FPairs[High(FPairs)].Live := TransferId;
  FPairs[High(FPairs)].Tag := Transfer.Tag;
  FPairs[High(FPairs)].Operation := Transfer.Operation;
  FPairs[High(FPairs)].Endpoint := Transfer.Endpoint;
  Inc(FOutstanding);
  Inc(FPosition);
  Result := ErrorNone;
end;

procedure TReplayUsbBus.CancelTransfer(TransferId: QWord);
var
  Index: LongInt;
begin
  if (FPosition >= Length(FEvents)) or (FEvents[FPosition].Kind <> 'X') then
  begin
    Mismatch('an unrecorded cancel');
    Exit;
  end;
  Index := PairOf(FEvents[FPosition].Id);
  if (Index < 0) or (FPairs[Index].Live <> TransferId) then
  begin
    Mismatch('a cancel of another transfer');
    Exit;
  end;
  Inc(FPosition);
end;

function TReplayUsbBus.TakeCompletion(out Completion: TUsbCompletion): Boolean;
var
  Index: LongInt;
  Event: TCaptureEvent;
begin
  Completion := Default(TUsbCompletion);
  Result := False;
  if (FPosition >= Length(FEvents)) or (FEvents[FPosition].Kind <> 'C') then
    Exit;
  Event := FEvents[FPosition];
  Index := PairOf(Event.Id);
  if Index < 0 then
    Exit;
  Completion.Tag := FPairs[Index].Tag;
  Completion.TransferId := FPairs[Index].Live;
  Completion.Operation := FPairs[Index].Operation;
  Completion.Endpoint := FPairs[Index].Endpoint;
  Completion.Status := Event.Status;
  Completion.Moved := Event.Moved;
  Completion.Data := Copy(Event.Data);
  Delete(FPairs, Index, 1);
  Dec(FOutstanding);
  Inc(FPosition);
  Result := True;
end;

function TReplayUsbBus.Outstanding: LongInt;
begin
  Result := FOutstanding;
end;

function TReplayUsbBus.Finished: Boolean;
begin
  Result := FPosition >= Length(FEvents);
end;

end.
