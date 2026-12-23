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
  The smart card service's messages (docs/architecture/
  driver-framework-user-mode-u3.md, "Smart cards"): one fixed record
  each way, on the service's port (SmartcardPortName) for programs (a
  PC/SC-like API: the readers, connect, transmit, disconnect, status,
  waiting for a card) and on the channel a CCID reader's driver host is
  given ([service] port).
}
unit Smartcard.Messages;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects;

const
  SmartcardPortName = 'smartcard';

  { Programs to the service. Answers: the same Code. }
  { Answer Text: "index name state protocol atr-hex" lines; Value: count. }
  SmartcardAskReaders = 1;
  { Value: the reader; Value2: SmartcardShare*. Answer: Value the
    protocol (0 T=0, 1 T=1), Data the ATR. }
  SmartcardAskConnect = 2;
  { Data: the APDU. Answer Data: the response with its status word. }
  SmartcardAskTransmit = 3;
  { Value: SmartcardLeave/Reset/Unpower. }
  SmartcardAskDisconnect = 4;
  { Value: the reader. Answer: State, Data the ATR. }
  SmartcardAskStatus = 5;
  { Value: the reader; Value2: how long (ms); State: the state known.
    Answered when the state differs, or at the end with ErrorTimedOut. }
  SmartcardAskWaitChange = 6;

  { Driver and service. }
  { Driver to service: Text "vendor:product\nlocation\nlevel", Value the
    slots. }
  SmartcardDriverRegister = 100;
  { Driver to service: Value the slot, State the card's. }
  SmartcardDriverSlotChange = 101;
  { Value: the slot. Answer: Value the protocol, Data the ATR. }
  SmartcardDriverPowerOn = 102;
  SmartcardDriverPowerOff = 103;
  { Value: the slot; Data: the APDU. Answer Data: the response. }
  SmartcardDriverTransmit = 104;

  SmartcardShareExclusive = 1;
  SmartcardShareShared = 0;
  SmartcardLeave = 0;
  SmartcardReset = 1;
  SmartcardUnpower = 2;

  SmartcardStateAbsent = 0;
  SmartcardStatePresent = 1;
  SmartcardStatePowered = 2;

  { No card in the reader. }
  SmartcardNoCard = ErrorNotFound;

  SmartcardTextBytes = 1024;
  SmartcardDataBytes = 8192;

type
  TSmartcardMessage = record
    Code: LongWord;
    Status: LongInt;
    Value: LongInt;
    Value2: LongInt;
    State: LongInt;
    TextLength: LongWord;
    DataLength: LongWord;
    Text: array[0..SmartcardTextBytes - 1] of Char;
    Data: array[0..SmartcardDataBytes - 1] of Byte;
  end;

function NewSmartcardMessage(Code: LongWord; Value: LongInt; const Text: string): TSmartcardMessage;
function SmartcardText(const Message: TSmartcardMessage): string;
procedure SetSmartcardText(var Message: TSmartcardMessage; const Text: string);
function SmartcardData(const Message: TSmartcardMessage): TBytes;
{ False if Data does not fit. }
function SetSmartcardData(var Message: TSmartcardMessage; const Data: TBytes): Boolean;
function SendSmartcardMessage(Channel: Int64; const Message: TSmartcardMessage): LongInt;
function ReceiveSmartcardMessage(Channel: Int64; Timeout: Int64; out Message: TSmartcardMessage): LongInt;
function SmartcardStateName(State: LongInt): string;

implementation

function NewSmartcardMessage(Code: LongWord; Value: LongInt; const Text: string): TSmartcardMessage;
begin
  Result := Default(TSmartcardMessage);
  Result.Code := Code;
  Result.Value := Value;
  SetSmartcardText(Result, Text);
end;

function SmartcardText(const Message: TSmartcardMessage): string;
var
  Count: LongWord;
begin
  Count := Message.TextLength;
  if Count > SmartcardTextBytes then
    Count := SmartcardTextBytes;
  Result := '';
  SetLength(Result, Count);
  if Count > 0 then
    Move(Message.Text[0], Result[1], Count);
end;

procedure SetSmartcardText(var Message: TSmartcardMessage; const Text: string);
var
  Count: LongInt;
begin
  Count := Length(Text);
  if Count > SmartcardTextBytes then
    Count := SmartcardTextBytes;
  if Count > 0 then
    Move(Text[1], Message.Text[0], Count);
  Message.TextLength := Count;
end;

function SmartcardData(const Message: TSmartcardMessage): TBytes;
var
  Count: LongWord;
begin
  Count := Message.DataLength;
  if Count > SmartcardDataBytes then
    Count := SmartcardDataBytes;
  Result := nil;
  SetLength(Result, Count);
  if Count > 0 then
    Move(Message.Data[0], Result[0], Count);
end;

function SetSmartcardData(var Message: TSmartcardMessage; const Data: TBytes): Boolean;
begin
  Result := Length(Data) <= SmartcardDataBytes;
  if not Result then
    Exit;
  if Length(Data) > 0 then
    Move(Data[0], Message.Data[0], Length(Data));
  Message.DataLength := Length(Data);
end;

function SendSmartcardMessage(Channel: Int64; const Message: TSmartcardMessage): LongInt;
var
  Count: QWord;
begin
  { Only the data used goes. }
  Count := SizeOf(Message) - SmartcardDataBytes + Message.DataLength;
  Result := SendMessage(Channel, @Message, Count, []);
end;

function ReceiveSmartcardMessage(Channel: Int64; Timeout: Int64; out Message: TSmartcardMessage): LongInt;
var
  Received, HandleCount, Index: QWord;
  Handles: array[0..MaximumMessageHandles - 1] of Int64;
begin
  Message := Default(TSmartcardMessage);
  Result := WaitForMessage(Channel, @Message, SizeOf(Message), Received, Handles, HandleCount, Timeout);
  if Result <> ErrorNone then
    Exit;
  for Index := 1 to HandleCount do
    CloseHandle(Handles[Index - 1]);
  if Received < SizeOf(Message) - SmartcardDataBytes then
    Exit(ErrorInvalidArgument);
  if Message.DataLength > Received - (SizeOf(Message) - SmartcardDataBytes) then
    Message.DataLength := Received - (SizeOf(Message) - SmartcardDataBytes);
end;

function SmartcardStateName(State: LongInt): string;
begin
  case State of
    SmartcardStateAbsent: Result := 'empty';
    SmartcardStatePresent: Result := 'card';
    SmartcardStatePowered: Result := 'card-powered';
  else
    Result := 'unknown';
  end;
end;

end.
