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
  The fingerprint service's messages (docs/architecture/
  driver-framework-user-mode-u3.md, "Fingerprints"): one fixed record
  each way, on the service's port (FingerprintPortName) for programs
  and on the channel the driver host is given ([service] port) for a
  reader's driver.

  Programs ask (FingerprintAsk*) and are answered with a message of
  the same Code; an enrolment or a verification sends
  FingerprintEventProgress messages (a stage done, a touch to retry,
  the finger wanted) before its answer.

  The service drives a reader's driver (FingerprintDriver*): the
  driver registers its reader, then is asked to enrol (Text: the
  template's user id, which the reader stores with it), identify,
  list, delete; it answers each with a message of the same Code,
  Template the template's id (32 bytes) and Text its user id.
}
unit Fingerprint.Messages;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects;

const
  FingerprintPortName = 'fingerprint';

  { Programs to the service. }
  FingerprintAskReaders = 1;
  { Value: the finger (1-10); Text: the user (root only; empty: the
    caller). }
  FingerprintAskEnroll = 2;
  { Text: the user (another user's: root only); Value: how long to wait
    for a touch (ms). Answer Value: 1 a match. }
  FingerprintAskVerify = 3;
  { Text: the user. Answer Text: "finger name" lines; Value: count. }
  FingerprintAskList = 4;
  { Value: the finger, 0 all; Text: the user. }
  FingerprintAskDelete = 5;
  FingerprintAskCancel = 6;

  { An enrolment's or verification's progress (to the program, and
    from the driver): Value the stages done, Value2 of how many;
    Status a FingerprintRetry* (0: a stage done). }
  FingerprintEventProgress = 20;
  { The reader waits for a finger. }
  FingerprintEventTouch = 21;

  { The driver and the service. }
  { Driver to service: Text "vendor:product\nfirmware\nlocation", Value
    how many templates the reader holds, Value2 the enrolment's
    stages. }
  FingerprintDriverRegister = 100;
  { Text: the user id to store. Answer: Template, Text. }
  FingerprintDriverEnroll = 101;
  { Answer: Value 1 a match (Template, Text: the matching template), 0
    none. }
  FingerprintDriverIdentify = 102;
  { Template, Text: the template to delete. }
  FingerprintDriverDelete = 103;
  FingerprintDriverDeleteAll = 104;
  { Answer: Value the count, Text "template-hex user-id" lines. }
  FingerprintDriverList = 105;
  FingerprintDriverCancel = 106;

  FingerprintRetryGeneral = 1;
  FingerprintRetryCenter = 2;
  FingerprintRetryRemove = 3;
  FingerprintRetryDuplicate = 4;

  FingerprintTemplateBytes = 32;
  FingerprintTextBytes = 2048;

type
  TFingerprintMessage = record
    Code: LongWord;
    Status: LongInt;
    Value: LongInt;
    Value2: LongInt;
    TemplateLength: LongWord;
    TextLength: LongWord;
    Template: array[0..FingerprintTemplateBytes - 1] of Byte;
    Text: array[0..FingerprintTextBytes - 1] of Char;
  end;

function NewFingerprintMessage(Code: LongWord; Value: LongInt; const Text: string): TFingerprintMessage;
function MessageText(const Message: TFingerprintMessage): string;
procedure SetMessageText(var Message: TFingerprintMessage; const Text: string);
procedure SetMessageTemplate(var Message: TFingerprintMessage; const Template: TBytes);
function MessageTemplate(const Message: TFingerprintMessage): TBytes;
function SendFingerprintMessage(Channel: Int64; const Message: TFingerprintMessage): LongInt;
{ ErrorTimedOut when nothing came in Timeout ms (0: do not wait). }
function ReceiveFingerprintMessage(Channel: Int64; Timeout: Int64; out Message: TFingerprintMessage): LongInt;
function HexText(const Data: TBytes): string;
function HexBytes(const Text: string): TBytes;
function RetryText(Reason: LongInt): string;
function FingerName(Finger: LongInt): string;
{ 1-10 for a finger's name or number; 0 if it is none. }
function FingerOfName(const Name: string): LongInt;

implementation

const
  FingerNames: array[1..10] of string = ('right-thumb', 'right-index', 'right-middle', 'right-ring',
    'right-little', 'left-thumb', 'left-index', 'left-middle', 'left-ring', 'left-little');

function NewFingerprintMessage(Code: LongWord; Value: LongInt; const Text: string): TFingerprintMessage;
begin
  Result := Default(TFingerprintMessage);
  Result.Code := Code;
  Result.Value := Value;
  SetMessageText(Result, Text);
end;

function MessageText(const Message: TFingerprintMessage): string;
var
  Count: LongWord;
begin
  Count := Message.TextLength;
  if Count > FingerprintTextBytes then
    Count := FingerprintTextBytes;
  Result := '';
  SetLength(Result, Count);
  if Count > 0 then
    Move(Message.Text[0], Result[1], Count);
end;

procedure SetMessageText(var Message: TFingerprintMessage; const Text: string);
var
  Count: LongInt;
begin
  Count := Length(Text);
  if Count > FingerprintTextBytes then
    Count := FingerprintTextBytes;
  FillChar(Message.Text, SizeOf(Message.Text), 0);
  if Count > 0 then
    Move(Text[1], Message.Text[0], Count);
  Message.TextLength := Count;
end;

procedure SetMessageTemplate(var Message: TFingerprintMessage; const Template: TBytes);
var
  Count: LongInt;
begin
  Count := Length(Template);
  if Count > FingerprintTemplateBytes then
    Count := FingerprintTemplateBytes;
  FillChar(Message.Template, SizeOf(Message.Template), 0);
  if Count > 0 then
    Move(Template[0], Message.Template[0], Count);
  Message.TemplateLength := Count;
end;

function MessageTemplate(const Message: TFingerprintMessage): TBytes;
var
  Count: LongWord;
begin
  Count := Message.TemplateLength;
  if Count > FingerprintTemplateBytes then
    Count := FingerprintTemplateBytes;
  Result := nil;
  SetLength(Result, Count);
  if Count > 0 then
    Move(Message.Template[0], Result[0], Count);
end;

function SendFingerprintMessage(Channel: Int64; const Message: TFingerprintMessage): LongInt;
begin
  Result := SendMessage(Channel, @Message, SizeOf(Message), []);
end;

function ReceiveFingerprintMessage(Channel: Int64; Timeout: Int64; out Message: TFingerprintMessage): LongInt;
var
  Received, HandleCount, Index: QWord;
  Handles: array[0..MaximumMessageHandles - 1] of Int64;
begin
  Message := Default(TFingerprintMessage);
  Result := WaitForMessage(Channel, @Message, SizeOf(Message), Received, Handles, HandleCount, Timeout);
  if Result <> ErrorNone then
    Exit;
  for Index := 1 to HandleCount do
    CloseHandle(Handles[Index - 1]);
  if Received < SizeOf(Message) - SizeOf(Message.Text) then
    Exit(ErrorInvalidArgument);
  if Message.TextLength > Received - (SizeOf(Message) - SizeOf(Message.Text)) then
    Message.TextLength := Received - (SizeOf(Message) - SizeOf(Message.Text));
end;

function HexText(const Data: TBytes): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Data) do
    Result := Result + IntToHex(Data[Index], 2);
end;

function HexBytes(const Text: string): TBytes;
var
  Index, Value: LongInt;
begin
  Result := nil;
  if Odd(Length(Text)) then
    Exit;
  SetLength(Result, Length(Text) div 2);
  for Index := 0 to High(Result) do
  begin
    if not TryStrToInt('$' + Copy(Text, Index * 2 + 1, 2), Value) then
      Exit(nil);
    Result[Index] := Byte(Value);
  end;
end;

function RetryText(Reason: LongInt): string;
begin
  case Reason of
    FingerprintRetryGeneral: Result := 'the touch was not read, try again';
    FingerprintRetryCenter: Result := 'center the finger on the reader';
    FingerprintRetryRemove: Result := 'lift the finger and touch again';
    FingerprintRetryDuplicate: Result := 'this finger is already enrolled';
  else
    Result := Format('retry (%d)', [Reason]);
  end;
end;

function FingerName(Finger: LongInt): string;
begin
  if (Finger >= Low(FingerNames)) and (Finger <= High(FingerNames)) then
    Result := FingerNames[Finger]
  else
    Result := Format('finger-%d', [Finger]);
end;

function FingerOfName(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := Low(FingerNames) to High(FingerNames) do
    if SameText(Name, FingerNames[Index]) then
      Exit(Index);
  if TryStrToInt(Name, Result) and (Result >= 1) and (Result <= 10) then
    Exit;
  Result := 0;
end;

end.
