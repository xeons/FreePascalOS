{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The FreePascalOS part of the resolver classes (fcl-net): the C
    library's host and service lookups (gethostbyname, gethostbyaddr,
    getservbyname, getservbyport), which resolve.pp's classes call, on
    the system's resolver (Sys.HostNames: /etc/hosts, then DNS, with the
    process's cache). The system keeps no services or networks database
    (/etc/services holds the service manager's services), so the
    services are a table of the well-known ports here and no network
    names are known. The results live until the next call, as the C
    library's do. Part of the FreePascalOS patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

uses
  SysUtils, Abi.SystemCalls, Sys.InternetAddresses, Sys.HostNames;

const
  { Error codes of GetDNSError (the C library's h_errno). }
  NETDB_INTERNAL= -1;
  NETDB_SUCCESS = 0;
  HOST_NOT_FOUND= 1;
  TRY_AGAIN     = 2;
  NO_RECOVERY   = 3;
  NO_DATA       = 4;
  NO_ADDRESS    = NO_DATA;

Type
  THostEnt = record
    H_Name     : pchar;   { Official name }
    H_Aliases  : ppchar;  { Nil-terminated list of aliases }
    H_Addrtype : longint; { Host address type }
    H_length   : longint; { Length of address }
    H_Addr     : ppchar;  { Nil-terminated list of addresses }
  end;
  PHostEntry = ^THostEnt;

  TNetEnt = record
    N_Name     : pchar;
    N_Aliases  : ppchar;
    N_AddrType : longint;
    N_net      : Cardinal;
  end;
  PNetEntry = ^TNetEnt;

  TServEnt = record
    s_name    : pchar;
    s_aliases : ppchar;
    s_port    : longint;  { In network byte order }
    s_proto   : pchar;
  end;
  PServEntry = ^TServEnt;

  TWellKnownService = record
    Name : String;
    Port : Word;
    Protocols : String;
  end;

const
  WellKnownServices : array[0..23] of TWellKnownService = (
    (Name: 'echo'; Port: 7; Protocols: 'tcp udp'),
    (Name: 'discard'; Port: 9; Protocols: 'tcp udp'),
    (Name: 'daytime'; Port: 13; Protocols: 'tcp udp'),
    (Name: 'ftp-data'; Port: 20; Protocols: 'tcp'),
    (Name: 'ftp'; Port: 21; Protocols: 'tcp'),
    (Name: 'ssh'; Port: 22; Protocols: 'tcp'),
    (Name: 'telnet'; Port: 23; Protocols: 'tcp'),
    (Name: 'smtp'; Port: 25; Protocols: 'tcp'),
    (Name: 'time'; Port: 37; Protocols: 'tcp udp'),
    (Name: 'domain'; Port: 53; Protocols: 'tcp udp'),
    (Name: 'bootps'; Port: 67; Protocols: 'udp'),
    (Name: 'bootpc'; Port: 68; Protocols: 'udp'),
    (Name: 'tftp'; Port: 69; Protocols: 'udp'),
    (Name: 'http'; Port: 80; Protocols: 'tcp udp'),
    (Name: 'pop3'; Port: 110; Protocols: 'tcp'),
    (Name: 'ntp'; Port: 123; Protocols: 'udp'),
    (Name: 'imap'; Port: 143; Protocols: 'tcp'),
    (Name: 'snmp'; Port: 161; Protocols: 'udp'),
    (Name: 'ldap'; Port: 389; Protocols: 'tcp'),
    (Name: 'https'; Port: 443; Protocols: 'tcp udp'),
    (Name: 'submission'; Port: 587; Protocols: 'tcp'),
    (Name: 'imaps'; Port: 993; Protocols: 'tcp'),
    (Name: 'pop3s'; Port: 995; Protocols: 'tcp'),
    (Name: 'mdns'; Port: 5353; Protocols: 'udp'));

var
  DNSError : Longint = 0;
  { What the last lookup returned points into these. }
  HostEntry : THostEnt;
  HostName : AnsiString;
  HostAddresses : array of in_addr;
  HostAddressList : array of PChar;
  HostNoAliases : array[0..0] of PChar = (nil);
  ServiceEntry : TServEnt;
  ServiceName, ServiceProtocol : AnsiString;

function DNSErrorOf(Error : LongInt) : Longint;
begin
  case Error of
    ErrorNone: Result := NETDB_SUCCESS;
    ErrorNotFound: Result := HOST_NOT_FOUND;
    ErrorWouldBlock, ErrorTimedOut: Result := TRY_AGAIN;
  else
    Result := NO_RECOVERY;
  end;
end;

{ The IPv4 addresses (network byte order, as the C library gives them)
  of Name as the static host entry. }
function MakeHostEntry(const Name : AnsiString; constref Addresses : TInternetAddressArray) : PHostEntry;
var
  Index, Count : Integer;
begin
  Result := nil;
  Count := 0;
  HostAddresses := nil;
  SetLength(HostAddresses, Length(Addresses));
  for Index := 0 to High(Addresses) do
    if Addresses[Index].Family = AddressFamilyIPv4 then
      begin
      Move(Addresses[Index].Bytes[0], HostAddresses[Count], 4);
      Inc(Count);
      end;
  if Count = 0 then
    begin
    DNSError := NO_DATA;
    Exit;
    end;
  HostAddressList := nil;
  SetLength(HostAddressList, Count + 1);
  for Index := 0 to Count - 1 do
    HostAddressList[Index] := PChar(@HostAddresses[Index]);
  HostAddressList[Count] := nil;
  HostName := Name;
  HostEntry.H_Name := PChar(HostName);
  HostEntry.H_Aliases := @HostNoAliases[0];
  HostEntry.H_Addrtype := AF_INET;
  HostEntry.H_length := 4;
  HostEntry.H_Addr := @HostAddressList[0];
  DNSError := NETDB_SUCCESS;
  Result := @HostEntry;
end;

function gethostbyname ( Name : Pchar) : PHostEntry;
var
  Found : THostAddresses;
  Error : LongInt;
begin
  Result := nil;
  Error := LookUpHostAddresses(StrPas(Name), HostFamilyIpv4, Found);
  if Error <> ErrorNone then
    begin
    DNSError := DNSErrorOf(Error);
    Exit;
    end;
  if Found.CanonicalName = '' then
    Found.CanonicalName := StrPas(Name);
  Result := MakeHostEntry(Found.CanonicalName, Found.Addresses);
end;

function gethostbyaddr ( Addr : PChar; Len : Longint; HType : Longint) : PHostentry;
var
  Address : TInternetAddress;
  Name : String;
  Error : LongInt;
  Addresses : TInternetAddressArray;
begin
  Result := nil;
  if (HType <> AF_INET) or (Len <> 4) then
    begin
    DNSError := NO_RECOVERY;
    Exit;
    end;
  FillChar(Address, SizeOf(Address), 0);
  Address.Family := AddressFamilyIPv4;
  Move(Addr^, Address.Bytes[0], 4);
  Error := LookUpAddressName(Address, Name);
  if Error <> ErrorNone then
    begin
    DNSError := DNSErrorOf(Error);
    Exit;
    end;
  Addresses := nil;
  SetLength(Addresses, 1);
  Addresses[0] := Address;
  Result := MakeHostEntry(Name, Addresses);
end;

function getnetbyname ( Name : pchar) : PNetEntry;
begin
  DNSError := HOST_NOT_FOUND;
  Result := nil;
end;

function getnetbyaddr ( Net : Longint; nettype : Longint) : PNetEntry;
begin
  DNSError := HOST_NOT_FOUND;
  Result := nil;
end;

function ProtocolMatches(const Service : TWellKnownService; Protocol : PChar) : Boolean;
begin
  Result := (Protocol = nil) or (Protocol^ = #0)
    or (Pos(LowerCase(StrPas(Protocol)), Service.Protocols) > 0);
end;

function MakeServiceEntry(const Service : TWellKnownService; Protocol : PChar) : PServEntry;
begin
  ServiceName := Service.Name;
  if (Protocol = nil) or (Protocol^ = #0) then
    ServiceProtocol := Copy(Service.Protocols, 1, 3)
  else
    ServiceProtocol := LowerCase(StrPas(Protocol));
  ServiceEntry.s_name := PChar(ServiceName);
  ServiceEntry.s_aliases := @HostNoAliases[0];
  ServiceEntry.s_port := htons(Service.Port);
  ServiceEntry.s_proto := PChar(ServiceProtocol);
  DNSError := NETDB_SUCCESS;
  Result := @ServiceEntry;
end;

function getservbyname (name : pchar  ; protocol : pchar) : PServEntry;
var
  Index : Integer;
begin
  for Index := Low(WellKnownServices) to High(WellKnownServices) do
    if SameText(WellKnownServices[Index].Name, StrPas(name))
      and ProtocolMatches(WellKnownServices[Index], protocol) then
      Exit(MakeServiceEntry(WellKnownServices[Index], protocol));
  DNSError := HOST_NOT_FOUND;
  Result := nil;
end;

{ Port in network byte order, as the C library takes it. }
function getservbyport (port : longint; protocol : pchar) : PServEntry;
var
  Index : Integer;
begin
  for Index := Low(WellKnownServices) to High(WellKnownServices) do
    if (WellKnownServices[Index].Port = ntohs(Word(port)))
      and ProtocolMatches(WellKnownServices[Index], protocol) then
      Exit(MakeServiceEntry(WellKnownServices[Index], protocol));
  DNSError := HOST_NOT_FOUND;
  Result := nil;
end;

Function GetDNSError : Longint;
begin
  Result := DNSError;
  DNSError := 0;
end;

Function InitResolve : Boolean;
begin
  Result := True;
end;

Function FinalResolve : Boolean;
begin
  Result := True;
end;
