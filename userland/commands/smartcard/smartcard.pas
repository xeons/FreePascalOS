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
  smartcard: smart card readers and cards through the smart card
  service.

    smartcard readers                       the readers, their cards and ATRs
    smartcard atr [-r READER]               powers the card on, shows its ATR
                                            and protocol
    smartcard apdu [-r READER] [-x] APDU... sends each APDU (hex) and shows
                                            the response and status word;
                                            -x: the card exclusively
    smartcard wait [-r READER] [SECONDS]    waits for a card to be put in or
                                            taken out

  READER is a reader's index (0 by default).
}
program smartcard;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Smartcard.Messages,
  Smartcard.Client;

var
  Client: TSmartcardClient;
  Reader: LongInt;
  Exclusive: Boolean;
  Operands: array of string;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'smartcard: ', Text);
  Halt(2);
end;

procedure Usage;
begin
  WriteLn(StdErr, 'Usage: smartcard readers | atr [-r READER] | apdu [-r READER] [-x] APDU... | ',
    'wait [-r READER] [SECONDS]');
  Halt(2);
end;

procedure Check(Status: LongInt; const What: string);
var
  Text: string;
begin
  if Status = ErrorNone then
    Exit;
  Text := Client.Problem;
  if Text = '' then
    Text := string(ErrorMessage(Status));
  Fail(What + ': ' + Text);
end;

function Hex(const Data: TBytes): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Data) do
  begin
    if Index > 0 then
      Result := Result + ' ';
    Result := Result + IntToHex(Data[Index], 2);
  end;
end;

function ParseHex(const Text: string; out Data: TBytes): Boolean;
var
  Clean: string;
  Index, Value: LongInt;
begin
  Data := nil;
  Clean := StringReplace(StringReplace(Text, ' ', '', [rfReplaceAll]), ':', '', [rfReplaceAll]);
  Result := (Clean <> '') and not Odd(Length(Clean));
  if not Result then
    Exit;
  SetLength(Data, Length(Clean) div 2);
  for Index := 0 to High(Data) do
  begin
    if not TryStrToInt('$' + Copy(Clean, Index * 2 + 1, 2), Value) then
      Exit(False);
    Data[Index] := Byte(Value);
  end;
end;

procedure ReadArguments;
var
  Index: LongInt;
begin
  Reader := 0;
  Exclusive := False;
  Operands := nil;
  Index := 2;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '-r') and (Index < ParamCount) then
    begin
      Inc(Index);
      Reader := StrToIntDef(ParamStr(Index), 0);
    end
    else if ParamStr(Index) = '-x' then
      Exclusive := True
    else
      Insert(ParamStr(Index), Operands, Length(Operands));
    Inc(Index);
  end;
end;

procedure ShowReaders;
var
  List: TSmartcardReaders;
  Index: LongInt;
begin
  Check(Client.Readers(List), 'readers');
  if Length(List) = 0 then
    WriteLn('no smart card readers');
  for Index := 0 to High(List) do
    WriteLn(Format('%d  %s  %s  %s  %s', [List[Index].Index, List[Index].Name, List[Index].State,
      List[Index].Protocol, List[Index].Atr]));
end;

procedure ConnectCard;
var
  Atr: TBytes;
  Protocol: LongInt;
begin
  Check(Client.ConnectCard(Reader, Exclusive, Atr, Protocol), 'connect');
  WriteLn('ATR: ', Hex(Atr));
  WriteLn('protocol: T=', Protocol);
end;

procedure SendApdus;
var
  Index: LongInt;
  Apdu, Response: TBytes;
begin
  if Length(Operands) = 0 then
    Fail('name an APDU (hex)');
  ConnectCard;
  for Index := 0 to High(Operands) do
  begin
    if not ParseHex(Operands[Index], Apdu) then
      Fail('not hex: ' + Operands[Index]);
    WriteLn('> ', Hex(Apdu));
    Check(Client.Transmit(Apdu, Response), 'transmit');
    WriteLn('< ', Hex(Response));
    if Length(Response) >= 2 then
      WriteLn(Format('SW: %.2X%.2X', [Response[High(Response) - 1], Response[High(Response)]]));
  end;
  Client.Disconnect(SmartcardLeave);
end;

procedure Wait;
var
  State, Known, Seconds: LongInt;
  Atr: TBytes;
begin
  Seconds := 30;
  if Length(Operands) > 0 then
    Seconds := StrToIntDef(Operands[0], 30);
  Check(Client.Status(Reader, Known, Atr), 'status');
  WriteLn('reader ', Reader, ': ', SmartcardStateName(Known));
  Flush(Output);
  if Client.WaitForChange(Reader, Known, Seconds * 1000, State) = ErrorTimedOut then
  begin
    WriteLn('no change');
    Halt(1);
  end;
  WriteLn('reader ', Reader, ': ', SmartcardStateName(State));
end;

var
  Command: string;

begin
  if ParamCount < 1 then
    Usage;
  Command := ParamStr(1);
  ReadArguments;
  Client := TSmartcardClient.Create;
  if not Client.Connect then
    Fail(Client.Problem);
  if (Command = 'readers') or (Command = 'list') then
    ShowReaders
  else if Command = 'atr' then
  begin
    ConnectCard;
    Client.Disconnect(SmartcardLeave);
  end
  else if Command = 'apdu' then
    SendApdus
  else if Command = 'wait' then
    Wait
  else
    Usage;
  Client.Free;
end.
