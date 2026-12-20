{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The sockets unit (rtl-extra) for FreePascalOS: Free Pascal's BSD
    socket calls (fpSocket, fpBind, fpConnect, fpSend, fpRecv, ...) on the
    kernel's network sockets (Sys.Sockets: TCP, UDP and ICMP over IPv4
    and IPv6) and local sockets (Sys.LocalSockets, AF_UNIX: a path or a
    name in the abstract namespace). The addresses are the usual
    sockaddr_in, sockaddr_in6 and sockaddr_un, in network byte order,
    translated to and from the kernel's; SocketError gives the kernel's
    error codes, which have errno's numbers (EsockEWOULDBLOCK =
    ErrorWouldBlock = 11). SO_RCVTIMEO and SO_SNDTIMEO take a cint of
    milliseconds, as on Windows. Part of the FreePascalOS patches to Free
    Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit Sockets;

Interface

{$mode objfpc}
{$ModeSwitch out}

uses
  ctypes;

type
  size_t = csize_t;
  ssize_t = PtrInt;
  TSockLen = cuint32;
  psocklen = ^TSockLen;

const
  { Address families: those the system has. }
  AF_UNSPEC     = 0;
  AF_UNIX       = 1;
  AF_LOCAL      = AF_UNIX;
  AF_INET       = 2;
  AF_INET6      = 10;
  AF_MAX        = 11;

  PF_UNSPEC     = AF_UNSPEC;
  PF_UNIX       = AF_UNIX;
  PF_LOCAL      = AF_LOCAL;
  PF_INET       = AF_INET;
  PF_INET6      = AF_INET6;
  PF_MAX        = AF_MAX;

  { Or'ed into fpSocket's type: the socket never waits. }
  SOCK_NONBLOCK = $800;

  SOMAXCONN = 4096;

  { Levels and options of fpGetSockOpt and fpSetSockOpt. }
  SOL_SOCKET    = 1;
  SO_DEBUG      = 1;
  SO_REUSEADDR  = 2;
  SO_TYPE       = 3;
  SO_ERROR      = 4;
  SO_DONTROUTE  = 5;
  SO_BROADCAST  = 6;
  SO_SNDBUF     = 7;
  SO_RCVBUF     = 8;
  SO_KEEPALIVE  = 9;
  SO_OOBINLINE  = 10;
  SO_LINGER     = 13;
  SO_REUSEPORT  = 15;
  SO_PASSCRED   = 16;
  SO_PEERCRED   = 17;
  SO_RCVTIMEO   = 20;
  SO_SNDTIMEO   = 21;
  SO_ACCEPTCONN = 30;

  IPPROTO_IP    = 0;
  IPPROTO_ICMP  = 1;
  IPPROTO_TCP   = 6;
  IPPROTO_UDP   = 17;
  IPPROTO_IPV6  = 41;
  IPPROTO_ICMPV6 = 58;
  IPPROTO_RAW   = 255;

  IP_TTL             = 2;
  IP_MULTICAST_IF    = 32;
  IP_MULTICAST_TTL   = 33;
  IP_MULTICAST_LOOP  = 34;
  IP_ADD_MEMBERSHIP  = 35;
  IP_DROP_MEMBERSHIP = 36;

  IPV6_UNICAST_HOPS   = 16;
  IPV6_MULTICAST_IF   = 17;
  IPV6_MULTICAST_HOPS = 18;
  IPV6_MULTICAST_LOOP = 19;
  IPV6_JOIN_GROUP     = 20;
  IPV6_LEAVE_GROUP    = 21;
  IPV6_ADD_MEMBERSHIP = IPV6_JOIN_GROUP;
  IPV6_DROP_MEMBERSHIP = IPV6_LEAVE_GROUP;
  IPV6_V6ONLY         = 26;

  TCP_NODELAY   = 1;
  TCP_KEEPIDLE  = 4;
  TCP_KEEPINTVL = 5;
  TCP_KEEPCNT   = 6;

  { Flags of fpSend and fpRecv. }
  MSG_OOB       = $0001;
  MSG_PEEK      = $0002;
  MSG_DONTROUTE = $0004;
  MSG_TRUNC     = $0020;
  MSG_DONTWAIT  = $0040;
  MSG_EOR       = $0080;
  MSG_WAITALL   = $0100;
  MSG_NOSIGNAL  = $4000;

  { fpShutdown. }
  SHUT_RD   = 0;
  SHUT_WR   = 1;
  SHUT_RDWR = 2;

  INADDR_LOOPBACK  = $7F000001;
  INADDR_BROADCAST = $FFFFFFFF;

  INET_ADDRSTRLEN  = 16;
  INET6_ADDRSTRLEN = 46;

{$i socketsh.inc}

type
  TUnixSockAddr = packed Record
                  family       : sa_family_t;
                  path:array[0..107] of char;
                  end;

  { IP_ADD_MEMBERSHIP, IP_DROP_MEMBERSHIP. }
  ip_mreq = record
    imr_multiaddr : in_addr;
    imr_interface : in_addr;
  end;
  pip_mreq = ^ip_mreq;
  { IPV6_JOIN_GROUP, IPV6_LEAVE_GROUP. }
  ipv6_mreq = record
    ipv6mr_multiaddr : in6_addr;
    ipv6mr_interface : cuint32;
  end;
  pipv6_mreq = ^ipv6_mreq;

const
  { SocketError's values: the kernel's error codes (errno's numbers). }
  EsockEINTR            = 4;    { ErrorInterrupted }
  EsockEBADF            = 9;    { ErrorBadHandle }
  EsockEFAULT           = 14;   { ErrorBadAddress }
  EsockEINVAL           = 22;   { ErrorInvalidArgument }
  EsockEACCESS          = 13;   { ErrorAccessDenied }
  EsockEMFILE           = 24;   { ErrorTooManyHandles }
  EsockEMSGSIZE         = 90;   { ErrorMessageTooLong }
  EsockENOBUFS          = 12;   { ErrorOutOfMemory }
  EsockENOTCONN         = 107;  { ErrorNotConnected }
  EsockENOTSOCK         = 9;    { ErrorBadHandle }
  EsockEPROTONOSUPPORT  = 93;   { ErrorProtocolNotSupported }
  EsockEWOULDBLOCK      = 11;   { ErrorWouldBlock }
  EsockADDRINUSE        = 98;   { ErrorAddressInUse }
  EsockEINPROGRESS      = 115;  { ErrorInProgress }
  EsockECONNREFUSED     = 111;  { ErrorConnectionRefused }
  EsockECONNRESET       = 104;  { ErrorConnectionReset }
  EsockETIMEDOUT        = 110;  { ErrorTimedOut }
  EsockEAFNOSUPPORT     = 97;   { ErrorAddressFamilyNotSupported }
  EsockENOPROTOOPT      = 95;   { ErrorUnsupported }

{ unix socket specific functions; their addresses are AnsiStrings from
  FPC 3.2.4 on (sockovl.inc), ShortStrings before }
{$if FPC_FULLVERSION >= 30204}
type
  TUnixSocketPath = AnsiString;
{$else}
type
  TUnixSocketPath = String;
{$endif}

Procedure Str2UnixSockAddr(const addr:TUnixSocketPath;var t:TUnixSockAddr;var len:longint); deprecated;
Function Bind(Sock:longint;const addr:TUnixSocketPath):boolean; deprecated;
Function Connect(Sock:longint;const addr:TUnixSocketPath;var SockIn,SockOut:text):Boolean; deprecated;
Function Connect(Sock:longint;const addr:TUnixSocketPath;var SockIn,SockOut:file):Boolean; deprecated;
Function Accept(Sock:longint;var addr:TUnixSocketPath;var SockIn,SockOut:text):Boolean;    deprecated;
Function Accept(Sock:longint;var addr:TUnixSocketPath;var SockIn,SockOut:File):Boolean;    deprecated;

Implementation

uses
  Abi.SystemCalls, Sys.Sockets, Sys.LocalSockets;

threadvar
  internal_socketerror : cint;

function socketerror:cint;
begin
  socketerror := internal_socketerror;
end;

{ -1 with SocketError set for an error (a negative CallResult), else
  CallResult with SocketError 0. }
function CallResultOf(CallResult: Int64): Int64;
begin
  if CallResult < 0 then
    begin
    internal_socketerror := cint(-CallResult);
    Result := -1;
    end
  else
    begin
    internal_socketerror := 0;
    Result := CallResult;
    end;
end;

{ ErrorNone (0) or -1 with SocketError set. }
function ErrorResultOf(Error: LongInt): cint;
begin
  internal_socketerror := Error;
  if Error = ErrorNone then
    Result := 0
  else
    Result := -1;
end;

function FailWith(Error: LongInt): cint;
begin
  internal_socketerror := Error;
  Result := -1;
end;

function IsLocalSocket(s: cint): Boolean;
begin
  Result := GetLocalSocketKind(s) >= 0;
end;

{ ---------------------------------------------------------------------
    Addresses
  ---------------------------------------------------------------------}

{ A sockaddr_in or sockaddr_in6 of addrlen bytes as the kernel's
  address; False (SocketError set) when it is neither. }
function ToKernelAddress(addr: psockaddr; addrlen: tsocklen; out Address: TAbiSocketAddress): Boolean;
begin
  FillChar(Address, SizeOf(Address), 0);
  Result := False;
  if (addr = nil) or (addrlen < SizeOf(sa_family_t)) then
    begin
    internal_socketerror := ErrorInvalidArgument;
    Exit;
    end;
  case addr^.sa_family of
    AF_INET:
      begin
      if addrlen < SizeOf(sockaddr_in) - 8 then
        begin
        internal_socketerror := ErrorInvalidArgument;
        Exit;
        end;
      Address.Family := AddressFamilyIPv4;
      Address.Port := NToHs(psockaddr_in(addr)^.sin_port);
      Move(psockaddr_in(addr)^.sin_addr, Address.Address[0], 4);
      end;
    AF_INET6:
      begin
      if addrlen < SizeOf(sockaddr_in6) then
        begin
        internal_socketerror := ErrorInvalidArgument;
        Exit;
        end;
      Address.Family := AddressFamilyIPv6;
      Address.Port := NToHs(psockaddr_in6(addr)^.sin6_port);
      Address.ScopeId := psockaddr_in6(addr)^.sin6_scope_id;
      Move(psockaddr_in6(addr)^.sin6_addr, Address.Address[0], 16);
      end;
  else
    begin
    internal_socketerror := ErrorAddressFamilyNotSupported;
    Exit;
    end;
  end;
  Result := True;
end;

{ Writes the kernel's address as a sockaddr_in or sockaddr_in6 into
  addr (as much as addrlen^ holds) and its full size into addrlen^. }
procedure FromKernelAddress(constref Address: TAbiSocketAddress; addr: psockaddr; addrlen: psocklen);
var
  Inet : sockaddr_in;
  Inet6 : sockaddr_in6;
  Source : Pointer;
  Size : TSockLen;
begin
  if Address.Family = AddressFamilyIPv6 then
    begin
    FillChar(Inet6, SizeOf(Inet6), 0);
    Inet6.sin6_family := AF_INET6;
    Inet6.sin6_port := HToNs(Address.Port);
    Inet6.sin6_scope_id := Address.ScopeId;
    Move(Address.Address[0], Inet6.sin6_addr, 16);
    Source := @Inet6;
    Size := SizeOf(Inet6);
    end
  else
    begin
    FillChar(Inet, SizeOf(Inet), 0);
    Inet.sin_family := AF_INET;
    Inet.sin_port := HToNs(Address.Port);
    Move(Address.Address[0], Inet.sin_addr, 4);
    Source := @Inet;
    Size := SizeOf(Inet);
    end;
  if (addr <> nil) and (addrlen <> nil) then
    begin
    if addrlen^ < Size then
      Move(Source^, addr^, addrlen^)
    else
      Move(Source^, addr^, Size);
    end;
  if addrlen <> nil then
    addrlen^ := Size;
end;

{ A sockaddr_un of addrlen bytes as a local socket name: a path (up to
  its first zero byte) or, starting with a zero byte, an abstract name
  of the bytes that follow. }
function ToLocalName(addr: psockaddr; addrlen: tsocklen; out Name: TAbiLocalSocketName): Boolean;
var
  PathBytes : PChar;
  Count : TSockLen;
begin
  FillChar(Name, SizeOf(Name), 0);
  Result := False;
  if (addr = nil) or (addrlen < SizeOf(sa_family_t)) or (addr^.sa_family <> AF_UNIX) then
    begin
    internal_socketerror := ErrorInvalidArgument;
    Exit;
    end;
  Count := addrlen - SizeOf(sa_family_t);
  if Count > LocalSocketNameCapacity then
    Count := LocalSocketNameCapacity;
  PathBytes := @psockaddr_un(addr)^.sun_path[0];
  if (Count > 0) and (PathBytes[0] <> #0) then
    Count := StrLen(PathBytes) and $7FFFFFFF;
  if Count > LocalSocketNameCapacity then
    Count := LocalSocketNameCapacity;
  if Count > 0 then
    Move(PathBytes^, Name.Bytes[0], Count);
  Name.Length := Count;
  Result := True;
end;

procedure FromLocalName(constref Name: TAbiLocalSocketName; addr: psockaddr; addrlen: psocklen);
var
  Local : sockaddr_un;
  Count, Size : TSockLen;
begin
  FillChar(Local, SizeOf(Local), 0);
  Local.sun_family := AF_UNIX;
  Count := Name.Length;
  if Count > LocalSocketNameCapacity then
    Count := LocalSocketNameCapacity;
  if Count > 0 then
    Move(Name.Bytes[0], Local.sun_path[0], Count);
  Size := SizeOf(sa_family_t) + Count;
  { A path is given with its terminating zero when there is room. }
  if (Count > 0) and (Local.sun_path[0] <> #0) and (Count < SizeOf(Local.sun_path)) then
    Inc(Size);
  if (addr <> nil) and (addrlen <> nil) then
    begin
    if addrlen^ < Size then
      Move(Local, addr^, addrlen^)
    else
      Move(Local, addr^, Size);
    end;
  if addrlen <> nil then
    addrlen^ := Size;
end;

{ ---------------------------------------------------------------------
    Socket calls
  ---------------------------------------------------------------------}

function fpsocket(domain:cint; xtype:cint; protocol: cint):cint;
var
  Kind : LongWord;
  NonBlocking : Boolean;
begin
  NonBlocking := (xtype and SOCK_NONBLOCK) <> 0;
  Kind := xtype and $FF;
  case domain of
    AF_UNIX:
      if NonBlocking then
        Result := CallResultOf(CreateLocalSocket(Kind, LocalSocketNonBlocking))
      else
        Result := CallResultOf(CreateLocalSocket(Kind, 0));
    AF_INET, AF_INET6:
      begin
      if NonBlocking then
        Kind := Kind or SocketKindNonBlocking;
      Result := CallResultOf(CreateSocket(domain, Kind, protocol));
      end;
  else
    Result := FailWith(ErrorAddressFamilyNotSupported);
  end;
end;

{ The kernel's flags for fpSend's and fpRecv's. }
function NetworkFlagsOf(flags: cint): LongWord;
begin
  Result := 0;
  if (flags and MSG_PEEK) <> 0 then
    Result := Result or SocketFlagPeek;
  if (flags and MSG_DONTWAIT) <> 0 then
    Result := Result or SocketFlagDontWait;
end;

function LocalFlagsOf(flags: cint): LongWord;
begin
  Result := 0;
  if (flags and MSG_PEEK) <> 0 then
    Result := Result or LocalMessagePeek;
  if (flags and MSG_DONTWAIT) <> 0 then
    Result := Result or LocalMessageDontWait;
  if (flags and MSG_WAITALL) <> 0 then
    Result := Result or LocalMessageWaitAll;
end;

{ A local socket's receive: the bytes, and the sender's name if from
  is given. }
function ReceiveLocal(s:cint; buf: pointer; len: size_t; flags: cint; from : psockaddr; fromlen : psocklen):ssize_t;
var
  Message : TAbiLocalMessage;
  Sender : TAbiLocalSocketName;
begin
  FillChar(Message, SizeOf(Message), 0);
  FillChar(Sender, SizeOf(Sender), 0);
  Message.BufferAddress := QWord(PtrUInt(buf));
  Message.Length := len;
  if from <> nil then
    Message.NameAddress := QWord(PtrUInt(@Sender));
  Result := CallResultOf(ReceiveLocalMessage(s, Message, LocalFlagsOf(flags)));
  if (Result >= 0) and (from <> nil) then
    FromLocalName(Sender, from, fromlen);
end;

function SendLocal(s:cint; msg:pointer; len:size_t; flags:cint; tox :psockaddr; tolen: tsocklen):ssize_t;
var
  Message : TAbiLocalMessage;
  Target : TAbiLocalSocketName;
begin
  FillChar(Message, SizeOf(Message), 0);
  Message.BufferAddress := QWord(PtrUInt(msg));
  Message.Length := len;
  if tox <> nil then
    begin
    if not ToLocalName(tox, tolen, Target) then
      Exit(-1);
    Message.NameAddress := QWord(PtrUInt(@Target));
    end;
  Result := CallResultOf(SendLocalMessage(s, Message, LocalFlagsOf(flags)));
end;

function fprecv(s:cint; buf: pointer; len: size_t; flags: cint):ssize_t;
begin
  if IsLocalSocket(s) then
    Result := ReceiveLocal(s, buf, len, flags, nil, nil)
  else
    Result := CallResultOf(ReceiveOnSocket(s, buf, len, NetworkFlagsOf(flags)));
end;

function fprecvfrom(s:cint; buf: pointer; len: size_t; flags: cint; from : psockaddr; fromlen : psocklen):ssize_t;
var
  Address : TAbiSocketAddress;
begin
  if IsLocalSocket(s) then
    Exit(ReceiveLocal(s, buf, len, flags, from, fromlen));
  Result := CallResultOf(ReceiveSocketFrom(s, buf, len, NetworkFlagsOf(flags), Address));
  if (Result >= 0) and (from <> nil) then
    FromKernelAddress(Address, from, fromlen);
end;

function fpsend(s:cint; msg:pointer; len:size_t; flags:cint):ssize_t;
begin
  if IsLocalSocket(s) then
    Result := SendLocal(s, msg, len, flags, nil, 0)
  else
    Result := CallResultOf(SendOnSocket(s, msg, len, NetworkFlagsOf(flags)));
end;

function fpsendto(s:cint; msg:pointer; len:size_t; flags:cint; tox :psockaddr; tolen: tsocklen):ssize_t;
var
  Address : TAbiSocketAddress;
begin
  if IsLocalSocket(s) then
    Exit(SendLocal(s, msg, len, flags, tox, tolen));
  if tox = nil then
    Exit(fpsend(s, msg, len, flags));
  if not ToKernelAddress(tox, tolen, Address) then
    Exit(-1);
  Result := CallResultOf(SendSocketTo(s, msg, len, NetworkFlagsOf(flags), Address));
end;

function fpbind(s:cint; addrx : psockaddr; addrlen : tsocklen):cint;
var
  Address : TAbiSocketAddress;
  Name : TAbiLocalSocketName;
begin
  if (addrx <> nil) and (addrlen >= SizeOf(sa_family_t)) and (addrx^.sa_family = AF_UNIX) then
    begin
    if not ToLocalName(addrx, addrlen, Name) then
      Exit(-1);
    Result := ErrorResultOf(BindLocalSocket(s, Name));
    end
  else if ToKernelAddress(addrx, addrlen, Address) then
    Result := ErrorResultOf(BindSocket(s, Address))
  else
    Result := -1;
end;

function fplisten(s:cint; backlog : cint):cint;
begin
  if backlog < 0 then
    backlog := SOMAXCONN;
  Result := ErrorResultOf(ListenOnSocket(s, backlog));
end;

function fpaccept(s:cint; addrx : psockaddr; addrlen : psocklen):cint;
var
  Peer : TAbiSocketAddress;
  Name : TAbiLocalSocketName;
  Local : Boolean;
begin
  Local := IsLocalSocket(s);
  Result := CallResultOf(AcceptOnSocket(s, Peer));
  if (Result < 0) or (addrx = nil) then
    Exit;
  if Local then
    begin
    if GetLocalSocketPeerName(Result, Name) <> ErrorNone then
      FillChar(Name, SizeOf(Name), 0);
    FromLocalName(Name, addrx, addrlen);
    end
  else
    FromKernelAddress(Peer, addrx, addrlen);
end;

function fpconnect(s:cint; name  : psockaddr; namelen : tsocklen):cint;
var
  Address : TAbiSocketAddress;
  LocalName : TAbiLocalSocketName;
begin
  if (name <> nil) and (namelen >= SizeOf(sa_family_t)) and (name^.sa_family = AF_UNIX) then
    begin
    if not ToLocalName(name, namelen, LocalName) then
      Exit(-1);
    Result := ErrorResultOf(ConnectLocalSocket(s, LocalName));
    end
  else if ToKernelAddress(name, namelen, Address) then
    Result := ErrorResultOf(ConnectSocket(s, Address))
  else
    Result := -1;
end;

function fpshutdown(s:cint; how:cint):cint;
begin
  case how of
    SHUT_RD: Result := ErrorResultOf(ShutdownSocket(s, SocketShutdownReceive));
    SHUT_WR: Result := ErrorResultOf(ShutdownSocket(s, SocketShutdownSend));
    SHUT_RDWR: Result := ErrorResultOf(ShutdownSocket(s, SocketShutdownBoth));
  else
    Result := FailWith(ErrorInvalidArgument);
  end;
end;

function fpgetsockname(s:cint; name  : psockaddr; namelen : psocklen):cint;
var
  Address : TAbiSocketAddress;
  LocalName : TAbiLocalSocketName;
begin
  if IsLocalSocket(s) then
    begin
    Result := ErrorResultOf(GetLocalSocketName(s, LocalName));
    if Result = 0 then
      FromLocalName(LocalName, name, namelen);
    end
  else
    begin
    Result := ErrorResultOf(GetLocalSocketAddress(s, Address));
    if Result = 0 then
      FromKernelAddress(Address, name, namelen);
    end;
end;

function fpgetpeername(s:cint; name  : psockaddr; namelen : psocklen):cint;
var
  Address : TAbiSocketAddress;
  LocalName : TAbiLocalSocketName;
begin
  if IsLocalSocket(s) then
    begin
    Result := ErrorResultOf(GetLocalSocketPeerName(s, LocalName));
    if Result = 0 then
      FromLocalName(LocalName, name, namelen);
    end
  else
    begin
    Result := ErrorResultOf(GetPeerSocketAddress(s, Address));
    if Result = 0 then
      FromKernelAddress(Address, name, namelen);
    end;
end;

{ The kernel's option for a level and option name whose value is a
  cint; 0 if there is none. }
function KernelOptionOf(level, optname: cint): LongWord;
begin
  Result := 0;
  case level of
    SOL_SOCKET:
      case optname of
        SO_REUSEADDR, SO_REUSEPORT: Result := SocketOptionReuseAddress;
        SO_TYPE: Result := SocketOptionKind;
        SO_ERROR: Result := SocketOptionError;
        SO_BROADCAST: Result := SocketOptionBroadcast;
        SO_SNDBUF: Result := SocketOptionSendBuffer;
        SO_RCVBUF: Result := SocketOptionReceiveBuffer;
        SO_KEEPALIVE: Result := SocketOptionKeepAlive;
        SO_PASSCRED: Result := SocketOptionPassCredentials;
        SO_RCVTIMEO: Result := SocketOptionReceiveTimeout;
        SO_SNDTIMEO: Result := SocketOptionSendTimeout;
        SO_ACCEPTCONN: Result := SocketOptionListening;
      end;
    IPPROTO_IP:
      case optname of
        IP_TTL: Result := SocketOptionTimeToLive;
        IP_MULTICAST_IF: Result := SocketOptionMulticastInterface;
        IP_MULTICAST_TTL: Result := SocketOptionMulticastHops;
        IP_MULTICAST_LOOP: Result := SocketOptionMulticastLoop;
      end;
    IPPROTO_IPV6:
      case optname of
        IPV6_V6ONLY: Result := SocketOptionIpv6Only;
        IPV6_UNICAST_HOPS: Result := SocketOptionTimeToLive;
        IPV6_MULTICAST_IF: Result := SocketOptionMulticastInterface;
        IPV6_MULTICAST_HOPS: Result := SocketOptionMulticastHops;
        IPV6_MULTICAST_LOOP: Result := SocketOptionMulticastLoop;
      end;
    IPPROTO_TCP:
      case optname of
        TCP_NODELAY: Result := SocketOptionNoDelay;
        TCP_KEEPIDLE: Result := SocketOptionKeepIdle;
        TCP_KEEPINTVL: Result := SocketOptionKeepInterval;
        TCP_KEEPCNT: Result := SocketOptionKeepCount;
      end;
  end;
end;

function fpgetsockopt(s:cint; level:cint; optname:cint; optval:pointer; optlen : psocklen):cint;
var
  Option : LongWord;
  Value : Int64;
  Credentials : TAbiLocalCredentials;
begin
  if (optval = nil) or (optlen = nil) then
    Exit(FailWith(ErrorBadAddress));
  if (level = SOL_SOCKET) and (optname = SO_PEERCRED) then
    begin
    { struct ucred: pid, uid, gid. }
    if optlen^ < 3 * SizeOf(cuint32) then
      Exit(FailWith(ErrorInvalidArgument));
    Result := ErrorResultOf(GetLocalSocketPeerCredentials(s, Credentials));
    if Result = 0 then
      begin
      pcuint32(optval)[0] := Credentials.ProcessId;
      pcuint32(optval)[1] := Credentials.UserId;
      pcuint32(optval)[2] := Credentials.GroupId;
      optlen^ := 3 * SizeOf(cuint32);
      end;
    Exit;
    end;
  Option := KernelOptionOf(level, optname);
  if Option = 0 then
    Exit(FailWith(ErrorUnsupported));
  if optlen^ < SizeOf(cint) then
    Exit(FailWith(ErrorInvalidArgument));
  Result := ErrorResultOf(GetSocketOption(s, Option, Value));
  if Result = 0 then
    begin
    { SO_TYPE: the kernel's kind without its non-blocking flag. }
    if Option = SocketOptionKind then
      Value := Value and $FF;
    pcint(optval)^ := cint(Value);
    optlen^ := SizeOf(cint);
    end;
end;

function fpsetsockopt(s:cint; level:cint; optname:cint; optval:pointer; optlen : tsocklen):cint;
var
  Option : LongWord;
  Value : Int64;
  Group : array[0..15] of Byte;
begin
  if optval = nil then
    Exit(FailWith(ErrorBadAddress));
  if (level = IPPROTO_IP) and ((optname = IP_ADD_MEMBERSHIP) or (optname = IP_DROP_MEMBERSHIP)) then
    begin
    if optlen < SizeOf(ip_mreq) then
      Exit(FailWith(ErrorInvalidArgument));
    FillChar(Group, SizeOf(Group), 0);
    Move(pip_mreq(optval)^.imr_multiaddr, Group[0], 4);
    Exit(ErrorResultOf(ChangeMulticastMembership(s, optname = IP_ADD_MEMBERSHIP, AddressFamilyIPv4,
      @Group[0], 0)));
    end;
  if (level = IPPROTO_IPV6) and ((optname = IPV6_JOIN_GROUP) or (optname = IPV6_LEAVE_GROUP)) then
    begin
    if optlen < SizeOf(ipv6_mreq) then
      Exit(FailWith(ErrorInvalidArgument));
    Exit(ErrorResultOf(ChangeMulticastMembership(s, optname = IPV6_JOIN_GROUP, AddressFamilyIPv6,
      @pipv6_mreq(optval)^.ipv6mr_multiaddr, pipv6_mreq(optval)^.ipv6mr_interface)));
    end;
  Option := KernelOptionOf(level, optname);
  if (Option = 0) or (Option = SocketOptionKind) or (Option = SocketOptionError)
    or (Option = SocketOptionListening) then
    Exit(FailWith(ErrorUnsupported));
  if optlen >= SizeOf(cint) then
    Value := pcint(optval)^
  else if optlen = 1 then
    Value := pcuint8(optval)^
  else
    Exit(FailWith(ErrorInvalidArgument));
  Result := ErrorResultOf(SetSocketOption(s, Option, Value));
end;

function fpsocketpair(d:cint; xtype:cint; protocol:cint; sv:pcint):cint;
var
  First, Second : Int64;
  Flags : LongWord;
begin
  if d <> AF_UNIX then
    Exit(FailWith(ErrorAddressFamilyNotSupported));
  if sv = nil then
    Exit(FailWith(ErrorBadAddress));
  Flags := 0;
  if (xtype and SOCK_NONBLOCK) <> 0 then
    Flags := LocalSocketNonBlocking;
  Result := ErrorResultOf(CreateLocalSocketPair(xtype and $FF, Flags, First, Second));
  if Result = 0 then
    begin
    sv[0] := First;
    sv[1] := Second;
    end;
end;

{ What sockovl.inc closes a socket with. }
function fpclose(s: cint): cint;
begin
  Result := ErrorResultOf(Sys.Sockets.CloseSocket(s));
end;

{$i sockovl.inc}
{$i sockets.inc}

end.
