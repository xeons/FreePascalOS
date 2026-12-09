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
  The DNS forwarder of shared interfaces (ShareFlagDnsForwarder): the
  hosts of a shared network ask the interface's address (DHCP hands it
  out as their DNS server) and the forwarder passes each query on to
  this machine's DNS servers - those of Network.settings' [Sharing]
  DnsServers if it names any (an address with a port: "10.0.2.2:5353",
  "[fd00::1]:53"), else the system's (CallGetDnsServers) - and the
  answer back.

  It listens on UDP port 53 of each shared interface's address. A query
  goes out of one upstream socket per address family (a random port)
  with an identifier of its own, so answers cannot be confused or
  guessed; an answer counts only from the server the query went to,
  with that identifier, and goes back with the client's identifier.
  Unanswered, a query goes to the next server after 2 s, and is given
  up after 6 s. At most 256 queries wait at once. UDP only (an answer
  too long for UDP says so with TC, and the client may ask over TCP
  elsewhere).
}
unit NetworkService.DnsForwarder;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Sys.InternetAddresses;

type
  TSocketAddressArray = array of TAbiSocketAddress;

  TDnsListener = record
    InterfaceName: string;
    Address: TInternetAddress;
    Socket: Int64;
  end;

  TPendingQuery = record
    InUse: Boolean;
    { The identifier the query went upstream with, and the client's. }
    UpstreamId: Word;
    ClientId: Word;
    Client: TAbiSocketAddress;
    ListenerSocket: Int64;
    ServerIndex: Integer;
    Server: TAbiSocketAddress;
    SentAt: QWord;
    StartedAt: QWord;
    Query: array of Byte;
  end;

  TDnsForwarder = class
  private
    FListeners: array of TDnsListener;
    FUpstream4: Int64;
    FUpstream6: Int64;
    FServerOverride: TSocketAddressArray;
    FPending: array of TPendingQuery;
    function Servers: TSocketAddressArray;
    function UpstreamSocket(Family: Word): Int64;
    function SendUpstream(var Query: TPendingQuery; Now: QWord): Boolean;
    procedure HandleQuery(Listener: Int64);
    procedure HandleAnswer(Upstream: Int64);
    function FreePendingSlot: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    { Listens on exactly these interfaces' addresses (port 53). }
    procedure ListenOn(const Names: array of string; const Addresses: array of TInternetAddress);
    { The servers asked (empty: the system's). }
    procedure SetServers(const Chosen: TSocketAddressArray);
    procedure CollectSockets(var Handles: array of Int64; var Count: Integer);
    { True if Socket was one of the forwarder's. }
    function HandleReadable(Socket: Int64): Boolean;
    procedure HandleDeadlines(Now: QWord);
    function NextDeadline: QWord;
    procedure StopAll;
  end;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Sockets,
  Sys.NetworkInterfaces,
  Sys.RandomNumbers,
  NetworkService.Log;

const
  DnsPort = 53;
  DnsHeaderBytes = 12;
  MaximumDnsMessage = 4096;
  MaximumPendingQueries = 256;
  RetryMilliseconds = 2000;
  GiveUpMilliseconds = 6000;
  NoForwarderDeadline = High(QWord);

function UptimeMilliseconds: QWord;
begin
  Result := QWord(KernelGetTime(TimeUptimeMilliseconds));
end;

function SameSocketAddress(constref First, Second: TAbiSocketAddress): Boolean;
begin
  Result := (First.Family = Second.Family) and (First.Port = Second.Port) and
    CompareMem(@First.Address[0], @Second.Address[0], 16);
end;

constructor TDnsForwarder.Create;
begin
  inherited Create;
  FUpstream4 := -1;
  FUpstream6 := -1;
end;

destructor TDnsForwarder.Destroy;
begin
  StopAll;
  inherited Destroy;
end;

procedure TDnsForwarder.StopAll;
var
  Index: Integer;
begin
  for Index := 0 to High(FListeners) do
    if FListeners[Index].Socket >= 0 then
      CloseSocket(FListeners[Index].Socket);
  FListeners := nil;
  if FUpstream4 >= 0 then
    CloseSocket(FUpstream4);
  if FUpstream6 >= 0 then
    CloseSocket(FUpstream6);
  FUpstream4 := -1;
  FUpstream6 := -1;
  FPending := nil;
end;

function OpenListener(const Name: string; constref Address: TInternetAddress): Int64;
var
  Error: LongInt;
begin
  Result := CreateSocket(Address.Family, SocketKindDatagram or SocketKindNonBlocking, ProtocolUdp);
  if Result < 0 then
  begin
    Say(Name + ': DNS forwarder: cannot make a socket: ' + ErrorText(LongInt(-Result)));
    Exit(-1);
  end;
  Error := BindSocket(Result, MakeSocketAddress(Address, DnsPort));
  if Error <> ErrorNone then
  begin
    Say(Name + ': DNS forwarder: cannot take ' + AddressToText(Address) + ' port 53: ' + ErrorText(Error));
    CloseSocket(Result);
    Exit(-1);
  end;
  Say(Name + ': DNS forwarder on ' + AddressToText(Address));
end;

procedure TDnsForwarder.ListenOn(const Names: array of string; const Addresses: array of TInternetAddress);
var
  Kept: array of TDnsListener;
  Index: Integer;
  Position: Integer;
  Found: Boolean;
begin
  Kept := nil;
  { Keep the listeners still wanted, close the others. }
  for Position := 0 to High(FListeners) do
  begin
    Found := False;
    for Index := 0 to High(Names) do
      if (Names[Index] = FListeners[Position].InterfaceName) and
         AddressesAreEqual(Addresses[Index], FListeners[Position].Address) then
        Found := True;
    if Found and (FListeners[Position].Socket >= 0) then
    begin
      SetLength(Kept, Length(Kept) + 1);
      Kept[High(Kept)] := FListeners[Position];
    end
    else
    begin
      if FListeners[Position].Socket >= 0 then
        CloseSocket(FListeners[Position].Socket);
      Say(FListeners[Position].InterfaceName + ': DNS forwarder stopped');
    end;
  end;
  for Index := 0 to High(Names) do
  begin
    Found := False;
    for Position := 0 to High(Kept) do
      if (Kept[Position].InterfaceName = Names[Index]) and AddressesAreEqual(Kept[Position].Address, Addresses[Index]) then
        Found := True;
    if Found then
      Continue;
    SetLength(Kept, Length(Kept) + 1);
    Kept[High(Kept)].InterfaceName := Names[Index];
    Kept[High(Kept)].Address := Addresses[Index];
    Kept[High(Kept)].Socket := OpenListener(Names[Index], Addresses[Index]);
  end;
  FListeners := Kept;
end;

procedure TDnsForwarder.SetServers(const Chosen: TSocketAddressArray);
begin
  FServerOverride := Copy(Chosen);
end;

function TDnsForwarder.Servers: TSocketAddressArray;
var
  SystemServers: TAbiDnsServers;
  Index: Integer;
  Position: Integer;
  Server: TAbiSocketAddress;
  Loops: Boolean;
begin
  Result := nil;
  if Length(FServerOverride) > 0 then
    Exit(Copy(FServerOverride));
  if GetDnsServers(SystemServers) <> ErrorNone then
    Exit;
  for Index := 0 to LongInt(SystemServers.Count) - 1 do
  begin
    if Index >= MaximumDnsServers then
      Break;
    Server := SystemServers.Servers[Index];
    if Server.Port = 0 then
      Server.Port := DnsPort;
    { Never ask ourselves round in a circle. }
    Loops := False;
    for Position := 0 to High(FListeners) do
      if AddressesAreEqual(SocketAddressHost(Server), FListeners[Position].Address) then
        Loops := True;
    if Loops then
      Continue;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Server;
  end;
end;

function TDnsForwarder.UpstreamSocket(Family: Word): Int64;
var
  Error: LongInt;
  Attempt: Integer;
begin
  if Family = AddressFamilyIPv6 then
    Result := FUpstream6
  else
    Result := FUpstream4;
  if Result >= 0 then
    Exit;
  Result := CreateSocket(Family, SocketKindDatagram or SocketKindNonBlocking, ProtocolUdp);
  if Result < 0 then
  begin
    Say('DNS forwarder: cannot make an upstream socket: ' + ErrorText(LongInt(-Result)));
    Exit(-1);
  end;
  if Family = AddressFamilyIPv6 then
    SetSocketOption(Result, SocketOptionIpv6Only, 1);
  { A random port, so answers cannot be guessed (RFC 5452). }
  Error := ErrorAddressInUse;
  Attempt := 0;
  while (Error <> ErrorNone) and (Attempt < 8) do
  begin
    if Family = AddressFamilyIPv6 then
      Error := BindSocket(Result, MakeSocketAddress(AnyIpv6Address, Word(49152 + RandomBelow(16384))))
    else
      Error := BindSocket(Result, MakeSocketAddress(AnyIpv4Address, Word(49152 + RandomBelow(16384))));
    Inc(Attempt);
  end;
  if Family = AddressFamilyIPv6 then
    FUpstream6 := Result
  else
    FUpstream4 := Result;
end;

function TDnsForwarder.FreePendingSlot: Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FPending) do
    if not FPending[Index].InUse then
      Exit(Index);
  if Length(FPending) >= MaximumPendingQueries then
    Exit(-1);
  SetLength(FPending, Length(FPending) + 1);
  Result := High(FPending);
end;

function TDnsForwarder.SendUpstream(var Query: TPendingQuery; Now: QWord): Boolean;
var
  List: TSocketAddressArray;
  Upstream: Int64;
begin
  Result := False;
  List := Servers;
  while Query.ServerIndex < Length(List) do
  begin
    Query.Server := List[Query.ServerIndex];
    Upstream := UpstreamSocket(Query.Server.Family);
    if (Upstream >= 0) and (SendSocketTo(Upstream, @Query.Query[0], Length(Query.Query), SocketFlagDontWait,
       Query.Server) >= 0) then
    begin
      Query.SentAt := Now;
      Exit(True);
    end;
    Inc(Query.ServerIndex);
  end;
end;

function IdIsPending(const Pending: array of TPendingQuery; Id: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Pending) do
    if Pending[Index].InUse and (Pending[Index].UpstreamId = Id) then
      Exit(True);
  Result := False;
end;

procedure TDnsForwarder.HandleQuery(Listener: Int64);
var
  Buffer: array[0..MaximumDnsMessage - 1] of Byte;
  Received: Int64;
  Client: TAbiSocketAddress;
  Slot: Integer;
  Id: Word;
  Now: QWord;
begin
  repeat
    Received := ReceiveSocketFrom(Listener, @Buffer[0], SizeOf(Buffer), SocketFlagDontWait, Client);
    if Received < 0 then
      Exit;
    { A query (QR clear) with at least a header. }
    if (Received < DnsHeaderBytes) or ((Buffer[2] and $80) <> 0) then
      Continue;
    Slot := FreePendingSlot;
    if Slot < 0 then
      Continue;
    repeat
      Id := RandomWord;
    until not IdIsPending(FPending, Id);
    Now := UptimeMilliseconds;
    FPending[Slot].InUse := True;
    FPending[Slot].UpstreamId := Id;
    FPending[Slot].ClientId := (Word(Buffer[0]) shl 8) or Buffer[1];
    FPending[Slot].Client := Client;
    FPending[Slot].ListenerSocket := Listener;
    FPending[Slot].ServerIndex := 0;
    FPending[Slot].StartedAt := Now;
    SetLength(FPending[Slot].Query, Received);
    Move(Buffer[0], FPending[Slot].Query[0], Received);
    FPending[Slot].Query[0] := Byte(Id shr 8);
    FPending[Slot].Query[1] := Byte(Id);
    if not SendUpstream(FPending[Slot], Now) then
    begin
      FPending[Slot].InUse := False;
      FPending[Slot].Query := nil;
    end;
  until False;
end;

procedure TDnsForwarder.HandleAnswer(Upstream: Int64);
var
  Buffer: array[0..MaximumDnsMessage - 1] of Byte;
  Received: Int64;
  Server: TAbiSocketAddress;
  Id: Word;
  Index: Integer;
begin
  repeat
    Received := ReceiveSocketFrom(Upstream, @Buffer[0], SizeOf(Buffer), SocketFlagDontWait, Server);
    if Received < 0 then
      Exit;
    if (Received < DnsHeaderBytes) or ((Buffer[2] and $80) = 0) then
      Continue;
    Id := (Word(Buffer[0]) shl 8) or Buffer[1];
    for Index := 0 to High(FPending) do
      if FPending[Index].InUse and (FPending[Index].UpstreamId = Id) and
         SameSocketAddress(FPending[Index].Server, Server) then
      begin
        Buffer[0] := Byte(FPending[Index].ClientId shr 8);
        Buffer[1] := Byte(FPending[Index].ClientId);
        SendSocketTo(FPending[Index].ListenerSocket, @Buffer[0], Received, SocketFlagDontWait,
          FPending[Index].Client);
        FPending[Index].InUse := False;
        FPending[Index].Query := nil;
        Break;
      end;
  until False;
end;

procedure TDnsForwarder.CollectSockets(var Handles: array of Int64; var Count: Integer);

  procedure Add(Socket: Int64);
  begin
    if (Socket >= 0) and (Count <= High(Handles)) then
    begin
      Handles[Count] := Socket;
      Inc(Count);
    end;
  end;

var
  Index: Integer;
begin
  for Index := 0 to High(FListeners) do
    Add(FListeners[Index].Socket);
  Add(FUpstream4);
  Add(FUpstream6);
end;

function TDnsForwarder.HandleReadable(Socket: Int64): Boolean;
var
  Index: Integer;
begin
  if Socket < 0 then
    Exit(False);
  if (Socket = FUpstream4) or (Socket = FUpstream6) then
  begin
    HandleAnswer(Socket);
    Exit(True);
  end;
  for Index := 0 to High(FListeners) do
    if FListeners[Index].Socket = Socket then
    begin
      HandleQuery(Socket);
      Exit(True);
    end;
  Result := False;
end;

procedure TDnsForwarder.HandleDeadlines(Now: QWord);
var
  Index: Integer;
begin
  for Index := 0 to High(FPending) do
  begin
    if not FPending[Index].InUse then
      Continue;
    if Now >= FPending[Index].StartedAt + GiveUpMilliseconds then
    begin
      FPending[Index].InUse := False;
      FPending[Index].Query := nil;
    end
    else if Now >= FPending[Index].SentAt + RetryMilliseconds then
    begin
      Inc(FPending[Index].ServerIndex);
      if not SendUpstream(FPending[Index], Now) then
      begin
        { No other server: ask the first again. }
        FPending[Index].ServerIndex := 0;
        if not SendUpstream(FPending[Index], Now) then
        begin
          FPending[Index].InUse := False;
          FPending[Index].Query := nil;
        end;
      end;
    end;
  end;
end;

function TDnsForwarder.NextDeadline: QWord;
var
  Index: Integer;
  Candidate: QWord;
begin
  Result := NoForwarderDeadline;
  for Index := 0 to High(FPending) do
    if FPending[Index].InUse then
    begin
      Candidate := FPending[Index].SentAt + RetryMilliseconds;
      if FPending[Index].StartedAt + GiveUpMilliseconds < Candidate then
        Candidate := FPending[Index].StartedAt + GiveUpMilliseconds;
      if Candidate < Result then
        Result := Candidate;
    end;
end;

end.
