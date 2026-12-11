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
  TCP connects to a host's addresses on FreePascalOS sockets, raced as
  Http.ConnectionRace decides: non-blocking sockets, each waited on for
  writability, its pending error read once it is ready. The socket that
  wins is handed back blocking; the others are closed. The settings'
  ConnectAbort stops the race (HttpCanceled).

  FreePascalOS only.
}
unit Http.SocketAttempts;

{$mode objfpc}
{$H+}

interface

uses
  Http.Observers,
  Http.Results,
  Sys.InternetAddresses;

{ Socket is the connected socket (blocking) and Reached its address. }
function ConnectToAddresses(const Host: string; constref Addresses: TInternetAddressArray; Port: Word;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Socket: Int64;
  out Reached: TInternetAddress): THttpResult;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.AddressText,
  Sys.Errors,
  Sys.Sockets,
  Http.ConnectAborts,
  Http.ConnectionRace;

type
  TSocketConnectRace = class(TConnectionRaceDriver)
  public
    Host: string;
    Port: Word;
    Observer: THttpClientObserver;
    Addresses: TInternetAddressArray;
    Order: TAddressOrder;
    Sockets: array of Int64;
    LastError: LongInt;
    Abort: THttpConnectAbort;
    function Canceled: Boolean; override;
    function StartAttempt(Index: Integer): Boolean; override;
    function PollAttempt(Index: Integer; WaitMilliseconds: Int64): TConnectAttemptState; override;
    procedure AbandonAttempt(Index: Integer); override;
    function NowMilliseconds: Int64; override;
    procedure Fail(Index: Integer; Error: LongInt);
  end;

procedure TSocketConnectRace.Fail(Index: Integer; Error: LongInt);
begin
  LastError := Error;
  Observer.ConnectFailed(ErrorMessage(Error));
  if Sockets[Index] >= 0 then
    CloseSocket(Sockets[Index]);
  Sockets[Index] := -1;
end;

function TSocketConnectRace.StartAttempt(Index: Integer): Boolean;
var
  Address: TInternetAddress;
  Error: LongInt;
begin
  Address := Addresses[Order[Index]];
  Observer.Connecting(Host, AddressToText(Address), Port);
  Sockets[Index] := CreateSocket(Address.Family, SocketKindStream or SocketKindNonBlocking, ProtocolDefault);
  if Sockets[Index] < 0 then
  begin
    Error := ErrorCodeOf(Sockets[Index]);
    Sockets[Index] := -1;
    Fail(Index, Error);
    Exit(False);
  end;
  Error := ConnectSocket(Sockets[Index], MakeSocketAddress(Address, Port));
  if (Error <> ErrorNone) and (Error <> ErrorInProgress) then
  begin
    Fail(Index, Error);
    Exit(False);
  end;
  Result := True;
end;

function TSocketConnectRace.PollAttempt(Index: Integer; WaitMilliseconds: Int64): TConnectAttemptState;
var
  Waited, Pending: Int64;
  Error: LongInt;
begin
  if WaitMilliseconds = High(Int64) then
    WaitMilliseconds := InfiniteWait;
  Waited := WaitForSocket(Sockets[Index], SocketWritable, WaitMilliseconds);
  if Waited < 0 then
  begin
    Error := ErrorCodeOf(Waited);
    if Error = ErrorTimedOut then
      Exit(AttemptPending);
    Fail(Index, Error);
    Exit(AttemptFailed);
  end;
  Error := GetSocketOption(Sockets[Index], SocketOptionError, Pending);
  if Error = ErrorNone then
    Error := LongInt(Pending);
  if Error <> ErrorNone then
  begin
    Fail(Index, Error);
    Exit(AttemptFailed);
  end;
  Result := AttemptConnected;
end;

procedure TSocketConnectRace.AbandonAttempt(Index: Integer);
begin
  if Sockets[Index] >= 0 then
    CloseSocket(Sockets[Index]);
  Sockets[Index] := -1;
end;

function TSocketConnectRace.Canceled: Boolean;
begin
  Result := ConnectAborted(Abort);
end;

function TSocketConnectRace.NowMilliseconds: Int64;
begin
  Result := Int64(GetTickCount64);
end;

function ConnectToAddresses(const Host: string; constref Addresses: TInternetAddressArray; Port: Word;
  constref Settings: THttpClientSettings; Observer: THttpClientObserver; out Socket: Int64;
  out Reached: TInternetAddress): THttpResult;
var
  Race: TSocketConnectRace;
  Families: TAddressFamilyList;
  Index, Winner: Integer;
  Outcome: TConnectionRaceOutcome;
begin
  Socket := -1;
  Reached := Default(TInternetAddress);
  Race := TSocketConnectRace.Create;
  try
    Race.Host := Host;
    Race.Port := Port;
    Race.Observer := Observer;
    Race.Abort := Settings.ConnectAbort;
    Race.Addresses := Addresses;
    Families := nil;
    SetLength(Families, Length(Addresses));
    for Index := 0 to High(Addresses) do
      Families[Index] := Addresses[Index].Family;
    Race.Order := InterleaveAddressFamilies(Families);
    SetLength(Race.Sockets, Length(Addresses));
    for Index := 0 to High(Race.Sockets) do
      Race.Sockets[Index] := -1;
    Race.LastError := ErrorNotFound;
    Outcome := RaceConnections(Race, Length(Addresses), Settings.TimeoutMilliseconds,
      DefaultAttemptDelayMilliseconds, Winner);
    case Outcome of
      RaceConnected:
        begin
          Socket := Race.Sockets[Winner];
          Reached := Addresses[Race.Order[Winner]];
          SetSocketOption(Socket, SocketOptionNonBlocking, 0);
          Observer.Connected;
          Result := HttpOk;
        end;
      RaceCanceled:
        Result := HttpFailure(HttpCanceled, 'canceled');
      RaceTimedOut:
        begin
          Observer.ConnectFailed(ErrorMessage(ErrorTimedOut));
          Result := HttpFailure(HttpTimedOut, ErrorMessage(ErrorTimedOut), ErrorTimedOut);
        end;
    else
      Result := HttpFailure(HttpConnectFailed, ErrorMessage(Race.LastError), Race.LastError);
    end;
  finally
    Race.Free;
  end;
end;

end.
