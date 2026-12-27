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
  Finds printers and scanners by DNS-SD (Dnssd.Messages): a one-shot
  multicast DNS query (RFC 6762 5.1) from a port of its own to
  224.0.0.251:5353 and [ff02::fb]:5353, the answers coming back by
  unicast (the questions' unicast-response bit, and a source port that
  is not 5353). Answers are gathered for the time given; instances
  whose SRV, TXT or address records did not come are asked for again
  (once). Server ("host:port") sends the queries there instead, by
  unicast: a DNS-SD server, or the tests' responder.
}
unit Dnssd.Browser;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Dnssd.Messages;

{ The services of ServiceTypes that answered within TimeoutMilliseconds.
  Status is ErrorNone or why no query could be sent. }
function BrowseServices(const ServiceTypes: array of string; const Server: string; TimeoutMilliseconds: LongInt;
  out Status: LongInt): TDiscoveredServices;

implementation

uses
  Abi.SystemCalls,
  Sys.Sockets,
  Sys.HostNames,
  Sys.InternetAddresses,
  Sys.Time;

const
  MulticastDnsGroupIpv6 = 'ff02::fb';
  ReceiveCapacity = 9000;

type
  TQueryTarget = record
    Socket: Int64;
    Address: TAbiSocketAddress;
  end;

  TQueryTargets = array of TQueryTarget;

procedure AddTarget(var Targets: TQueryTargets; Host: string; Port: Word);
var
  Address: TInternetAddress;
  Local: TInternetAddress;
  Socket: Int64;
begin
  if (Length(Host) > 2) and (Host[1] = '[') and (Host[Length(Host)] = ']') then
    Host := Copy(Host, 2, Length(Host) - 2);
  if not TextToAddress(Host, Address) then
    if LookUpHost(Host, Address) <> ErrorNone then
      Exit;
  Socket := CreateSocket(Address.Family, SocketKindDatagram, ProtocolUdp);
  if Socket < 0 then
    Exit;
  { Any port but 5353: answers come by unicast to it. }
  Local := Default(TInternetAddress);
  Local.Family := Address.Family;
  if BindSocket(Socket, MakeSocketAddress(Local, 0)) <> ErrorNone then
  begin
    CloseSocket(Socket);
    Exit;
  end;
  SetLength(Targets, Length(Targets) + 1);
  Targets[High(Targets)].Socket := Socket;
  Targets[High(Targets)].Address := MakeSocketAddress(Address, Port);
end;

function SendToAll(const Targets: TQueryTargets; const Query: TBytes): Integer;
var
  Target: TQueryTarget;
begin
  Result := 0;
  for Target in Targets do
    if SendSocketTo(Target.Socket, @Query[0], Length(Query), 0, Target.Address) = Length(Query) then
      Inc(Result);
end;

{ Answers until the time is up, merged into Services. }
procedure Gather(const Targets: TQueryTargets; const ServiceTypes: array of string; Milliseconds: LongInt;
  var Services: TDiscoveredServices);
var
  Deadline, Now: QWord;
  Target: TQueryTarget;
  Data: TBytes;
  Received: Int64;
  From: TAbiSocketAddress;
  Records: TDnssdRecords;
  Waited: Boolean;
begin
  SetLength(Data, ReceiveCapacity);
  Deadline := UptimeMilliseconds + QWord(Milliseconds);
  repeat
    Waited := False;
    for Target in Targets do
    begin
      Now := UptimeMilliseconds;
      if Now >= Deadline then
        Exit;
      { The first socket waits; the others are only looked at. }
      if not Waited then
      begin
        Waited := True;
        if WaitForSocket(Target.Socket, SocketReadable, Int64(Deadline - Now) div LongInt(Length(Targets))) <= 0 then
          Continue;
      end
      else if WaitForSocket(Target.Socket, SocketReadable, 0) <= 0 then
        Continue;
      Received := ReceiveSocketFrom(Target.Socket, @Data[0], Length(Data), 0, From);
      if Received <= 0 then
        Continue;
      if ParseDnssdResponse(Copy(Data, 0, Received), Records) then
        MergeDnssdRecords(Records, ServiceTypes, Services);
    end;
  until UptimeMilliseconds >= Deadline;
end;

function Listed(const Names: TStringArray; const Name: string): Boolean;
var
  Known: string;
begin
  for Known in Names do
    if SameText(Known, Name) then
      Exit(True);
  Result := False;
end;

function BrowseServices(const ServiceTypes: array of string; const Server: string; TimeoutMilliseconds: LongInt;
  out Status: LongInt): TDiscoveredServices;
var
  Targets: TQueryTargets;
  Target: TQueryTarget;
  Colon: Integer;
  Missing, Hosts: TStringArray;
  Service: TDiscoveredService;
  Id: Word;
begin
  Result := nil;
  Targets := nil;
  if Server <> '' then
  begin
    Colon := LastDelimiter(':', Server);
    if Colon > 0 then
      AddTarget(Targets, Copy(Server, 1, Colon - 1), StrToIntDef(Copy(Server, Colon + 1, MaxInt), MulticastDnsPort))
    else
      AddTarget(Targets, Server, MulticastDnsPort);
  end
  else
  begin
    AddTarget(Targets, MulticastDnsGroup, MulticastDnsPort);
    AddTarget(Targets, MulticastDnsGroupIpv6, MulticastDnsPort);
  end;
  try
    {$push}{$Q-}{$R-} { any 16 bits do as the id }
    Id := Word(UptimeMilliseconds) and $FFF0;
    {$pop}
    if (Length(Targets) = 0) or (SendToAll(Targets, BuildBrowseQuery(Id, ServiceTypes)) = 0) then
    begin
      Status := ErrorNetworkUnreachable;
      Exit;
    end;
    Status := ErrorNone;
    Gather(Targets, ServiceTypes, (TimeoutMilliseconds * 2) div 3, Result);
    { What the answers left out. }
    Missing := nil;
    Hosts := nil;
    for Service in Result do
    begin
      if not Service.HasSrv or not Service.HasTxt then
        Missing := Concat(Missing, [Service.Instance]);
      if Service.HasSrv and (Length(Service.Addresses) = 0) and not Listed(Hosts, Service.Host) then
        Hosts := Concat(Hosts, [Service.Host]);
    end;
    if (Length(Missing) = 0) and (Length(Hosts) = 0) then
      Exit;
    if Length(Missing) > 0 then
    begin
      SendToAll(Targets, BuildRecordQuery(Id + 1, Missing, DnssdTypeSrv));
      SendToAll(Targets, BuildRecordQuery(Id + 2, Missing, DnssdTypeTxt));
    end;
    if Length(Hosts) > 0 then
      SendToAll(Targets, BuildRecordQuery(Id + 3, Hosts, DnssdTypeA));
    Gather(Targets, ServiceTypes, TimeoutMilliseconds div 3, Result);
  finally
    for Target in Targets do
      CloseSocket(Target.Socket);
  end;
end;

end.
