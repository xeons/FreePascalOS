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
  The smart card service's API for programs (docs/architecture/
  driver-framework-user-mode-u3.md, "Smart cards"), PC/SC's shape: the
  readers, connecting to a reader's card (its ATR and protocol),
  transmitting APDUs, disconnecting, a reader's state and waiting for
  it to change. One connection to a card per client.
}
unit Smartcard.Client;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Smartcard.Messages;

type
  TSmartcardReader = record
    Index: LongInt;
    Name: string;
    State: string;
    Protocol: string;
    Atr: string;
  end;
  TSmartcardReaders = array of TSmartcardReader;

  TSmartcardClient = class
  private
    FChannel: Int64;
    FProblem: string;
    function Call(var Request: TSmartcardMessage; Timeout: Int64; out Answer: TSmartcardMessage): LongInt;
  public
    constructor Create;
    destructor Destroy; override;
    function Connect: Boolean;
    function Readers(out List: TSmartcardReaders): LongInt;
    function ConnectCard(Reader: LongInt; Exclusive: Boolean; out Atr: TBytes; out Protocol: LongInt): LongInt;
    function Transmit(const Apdu: TBytes; out Response: TBytes): LongInt;
    function Disconnect(Disposition: LongInt): LongInt;
    function Status(Reader: LongInt; out State: LongInt; out Atr: TBytes): LongInt;
    { Waits up to Milliseconds for Reader's state to differ from Known. }
    function WaitForChange(Reader, Known: LongInt; Milliseconds: LongInt; out State: LongInt): LongInt;
    property Problem: string read FProblem;
  end;

implementation

uses
  Sys.Objects;

const
  QuickMilliseconds = 5000;
  TransmitMilliseconds = 70000;

constructor TSmartcardClient.Create;
begin
  inherited Create;
  FChannel := -1;
end;

destructor TSmartcardClient.Destroy;
begin
  if FChannel >= 0 then
    CloseHandle(FChannel);
  inherited Destroy;
end;

function TSmartcardClient.Connect: Boolean;
begin
  if FChannel < 0 then
    FChannel := ConnectPort(SmartcardPortName);
  Result := FChannel >= 0;
  if not Result then
    FProblem := 'the smart card service is not running';
end;

function TSmartcardClient.Call(var Request: TSmartcardMessage; Timeout: Int64; out Answer: TSmartcardMessage): LongInt;
begin
  Answer := Default(TSmartcardMessage);
  FProblem := '';
  if not Connect then
    Exit(ErrorNotConnected);
  Result := SendSmartcardMessage(FChannel, Request);
  if Result <> ErrorNone then
    Exit;
  repeat
    Result := ReceiveSmartcardMessage(FChannel, Timeout, Answer);
  until (Result <> ErrorNone) or (Answer.Code = Request.Code);
  if Result = ErrorNone then
  begin
    Result := Answer.Status;
    FProblem := SmartcardText(Answer);
  end;
end;

function TSmartcardClient.Readers(out List: TSmartcardReaders): LongInt;
var
  Request, Answer: TSmartcardMessage;
  Lines, Fields: TStringArray;
  Index: LongInt;
  Entry: TSmartcardReader;
begin
  List := nil;
  Request := NewSmartcardMessage(SmartcardAskReaders, 0, '');
  Result := Call(Request, QuickMilliseconds, Answer);
  if Result <> ErrorNone then
    Exit;
  Lines := SmartcardText(Answer).Split([#10]);
  for Index := 0 to High(Lines) do
  begin
    Fields := Lines[Index].Split([' ']);
    if Length(Fields) < 4 then
      Continue;
    Entry.Index := StrToIntDef(Fields[0], -1);
    Entry.Name := Fields[1];
    Entry.State := Fields[2];
    Entry.Protocol := Fields[3];
    if Length(Fields) > 4 then
      Entry.Atr := Fields[4]
    else
      Entry.Atr := '';
    Insert(Entry, List, Length(List));
  end;
  FProblem := '';
end;

function TSmartcardClient.ConnectCard(Reader: LongInt; Exclusive: Boolean; out Atr: TBytes;
  out Protocol: LongInt): LongInt;
var
  Request, Answer: TSmartcardMessage;
begin
  Atr := nil;
  Protocol := -1;
  Request := NewSmartcardMessage(SmartcardAskConnect, Reader, '');
  if Exclusive then
    Request.Value2 := SmartcardShareExclusive;
  Result := Call(Request, QuickMilliseconds * 4, Answer);
  if Result = ErrorNone then
  begin
    Atr := SmartcardData(Answer);
    Protocol := Answer.Value;
  end;
end;

function TSmartcardClient.Transmit(const Apdu: TBytes; out Response: TBytes): LongInt;
var
  Request, Answer: TSmartcardMessage;
begin
  Response := nil;
  Request := NewSmartcardMessage(SmartcardAskTransmit, 0, '');
  if not SetSmartcardData(Request, Apdu) then
    Exit(ErrorMessageTooLong);
  Result := Call(Request, TransmitMilliseconds, Answer);
  if Result = ErrorNone then
    Response := SmartcardData(Answer);
end;

function TSmartcardClient.Disconnect(Disposition: LongInt): LongInt;
var
  Request, Answer: TSmartcardMessage;
begin
  Request := NewSmartcardMessage(SmartcardAskDisconnect, Disposition, '');
  Result := Call(Request, QuickMilliseconds, Answer);
end;

function TSmartcardClient.Status(Reader: LongInt; out State: LongInt; out Atr: TBytes): LongInt;
var
  Request, Answer: TSmartcardMessage;
begin
  State := -1;
  Atr := nil;
  Request := NewSmartcardMessage(SmartcardAskStatus, Reader, '');
  Result := Call(Request, QuickMilliseconds, Answer);
  if Result = ErrorNone then
  begin
    State := Answer.State;
    Atr := SmartcardData(Answer);
  end;
end;

function TSmartcardClient.WaitForChange(Reader, Known: LongInt; Milliseconds: LongInt; out State: LongInt): LongInt;
var
  Request, Answer: TSmartcardMessage;
begin
  State := Known;
  Request := NewSmartcardMessage(SmartcardAskWaitChange, Reader, '');
  Request.Value2 := Milliseconds;
  Request.State := Known;
  Result := Call(Request, Int64(Milliseconds) + QuickMilliseconds, Answer);
  if (Result = ErrorNone) or (Result = ErrorTimedOut) then
    State := Answer.State;
end;

end.
