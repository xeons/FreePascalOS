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
  Local sockets for programs: sockets between programs on this system,
  named by a path (a socket node in the file system) or by a name in the
  abstract namespace, in the manner of Unix domain sockets.

    Server := CreateLocalSocket(LocalSocketStream, 0);
    BindLocalSocket(Server, MakeLocalSocketName('/tmp/server'));
    ListenOnSocket(Server, 8);                       (Sys.Sockets)
    Client := AcceptOnSocket(Server, Peer);
    ...
    Socket := CreateLocalSocket(LocalSocketStream, 0);
    ConnectLocalSocket(Socket, MakeLocalSocketName('/tmp/server'));

  A local socket is a handle (HandleKindSocket) like a network one:
  ListenOnSocket, AcceptOnSocket, ShutdownSocket, the options and
  WaitForSocket of Sys.Sockets take it, CallRead and CallWrite move its
  bytes, and SendLocalMessage and ReceiveLocalMessage also pass handles
  and tell who sent what. Calls return ErrorNone or an Abi error code;
  those that move data return the byte count or minus the error code;
  CreateLocalSocket the new handle or minus the error code.
}
unit Sys.LocalSockets;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{ A socket of Kind (LocalSocketStream, LocalSocketDatagram,
  LocalSocketPackets), Flags LocalSocketNonBlocking or 0. }
function CreateLocalSocket(Kind, Flags: LongWord): Int64;
{ Two sockets of Kind connected to each other. }
function CreateLocalSocketPair(Kind, Flags: LongWord; out First, Second: Int64): LongInt;
function BindLocalSocket(Socket: Int64; constref Name: TAbiLocalSocketName): LongInt;
function ConnectLocalSocket(Socket: Int64; constref Name: TAbiLocalSocketName): LongInt;
function SendLocalMessage(Socket: Int64; var Message: TAbiLocalMessage; Flags: LongWord): Int64;
function ReceiveLocalMessage(Socket: Int64; var Message: TAbiLocalMessage; Flags: LongWord): Int64;
{ The name the socket is bound to, or its peer's. }
function GetLocalSocketName(Socket: Int64; out Name: TAbiLocalSocketName): LongInt;
function GetLocalSocketPeerName(Socket: Int64; out Name: TAbiLocalSocketName): LongInt;
function GetLocalSocketPeerCredentials(Socket: Int64; out Credentials: TAbiLocalCredentials): LongInt;
{ The socket's LocalSocket* kind, or minus the error code
  (ErrorUnsupported for a network socket). }
function GetLocalSocketKind(Socket: Int64): Int64;

{ A name of a path, or (Abstract) in the abstract namespace; a path too
  long for LocalSocketNameCapacity gives Length 0. }
function MakeLocalSocketName(const Path: AnsiString; Abstract: Boolean = False): TAbiLocalSocketName;
{ The path or abstract name (without its leading zero byte). }
function LocalSocketNameText(constref Name: TAbiLocalSocketName): AnsiString;
function IsAbstractLocalSocketName(constref Name: TAbiLocalSocketName): Boolean;

implementation

uses
  Sys.Errors;

function CreateLocalSocket(Kind, Flags: LongWord): Int64;
begin
  Result := SystemCall(CallCreateLocalSocket, Kind, Flags, 0, 0, 0, 0);
end;

function CreateLocalSocketPair(Kind, Flags: LongWord; out First, Second: Int64): LongInt;
var
  Handles: array[0..1] of Int64;
begin
  Handles[0] := -1;
  Handles[1] := -1;
  Result := ErrorCodeOf(SystemCall(CallCreateLocalSocket, Kind, Flags, QWord(PtrUInt(@Handles[0])), 0, 0, 0));
  First := Handles[0];
  Second := Handles[1];
end;

function BindLocalSocket(Socket: Int64; constref Name: TAbiLocalSocketName): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallBindLocalSocket, QWord(Socket), QWord(PtrUInt(@Name)), 0, 0, 0, 0));
end;

function ConnectLocalSocket(Socket: Int64; constref Name: TAbiLocalSocketName): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallConnectLocalSocket, QWord(Socket), QWord(PtrUInt(@Name)), 0, 0, 0, 0));
end;

function SendLocalMessage(Socket: Int64; var Message: TAbiLocalMessage; Flags: LongWord): Int64;
begin
  Result := SystemCall(CallSendLocalMessage, QWord(Socket), QWord(PtrUInt(@Message)), Flags, 0, 0, 0);
end;

function ReceiveLocalMessage(Socket: Int64; var Message: TAbiLocalMessage; Flags: LongWord): Int64;
begin
  Result := SystemCall(CallReceiveLocalMessage, QWord(Socket), QWord(PtrUInt(@Message)), Flags, 0, 0, 0);
end;

function QueryLocalSocket(Socket: Int64; Which: LongWord; Buffer: Pointer): Int64;
begin
  Result := SystemCall(CallQueryLocalSocket, QWord(Socket), Which, QWord(PtrUInt(Buffer)), 0, 0, 0);
end;

function GetLocalSocketName(Socket: Int64; out Name: TAbiLocalSocketName): LongInt;
begin
  FillChar(Name, SizeOf(Name), 0);
  Result := ErrorCodeOf(QueryLocalSocket(Socket, LocalQueryName, @Name));
end;

function GetLocalSocketPeerName(Socket: Int64; out Name: TAbiLocalSocketName): LongInt;
begin
  FillChar(Name, SizeOf(Name), 0);
  Result := ErrorCodeOf(QueryLocalSocket(Socket, LocalQueryPeerName, @Name));
end;

function GetLocalSocketPeerCredentials(Socket: Int64; out Credentials: TAbiLocalCredentials): LongInt;
begin
  FillChar(Credentials, SizeOf(Credentials), 0);
  Result := ErrorCodeOf(QueryLocalSocket(Socket, LocalQueryPeerCredentials, @Credentials));
end;

function GetLocalSocketKind(Socket: Int64): Int64;
begin
  Result := QueryLocalSocket(Socket, LocalQueryKind, nil);
end;

function MakeLocalSocketName(const Path: AnsiString; Abstract: Boolean): TAbiLocalSocketName;
var
  Offset: LongInt;
begin
  FillChar(Result, SizeOf(Result), 0);
  if Abstract then
    Offset := 1
  else
    Offset := 0;
  if Length(Path) + Offset > LocalSocketNameCapacity then
    Exit;
  if Length(Path) > 0 then
    Move(Path[1], Result.Bytes[Offset], Length(Path));
  Result.Length := Length(Path) + Offset;
end;

function IsAbstractLocalSocketName(constref Name: TAbiLocalSocketName): Boolean;
begin
  Result := (Name.Length > 0) and (Name.Bytes[0] = #0);
end;

function LocalSocketNameText(constref Name: TAbiLocalSocketName): AnsiString;
var
  First, Count: LongInt;
begin
  Result := '';
  Count := Name.Length;
  if Count > LocalSocketNameCapacity then
    Count := LocalSocketNameCapacity;
  First := 0;
  if IsAbstractLocalSocketName(Name) then
    First := 1;
  { A path's length may count a terminating zero. }
  while (Count > First) and (Name.Bytes[Count - 1] = #0) do
    Dec(Count);
  if Count > First then
  begin
    SetLength(Result, Count - First);
    Move(Name.Bytes[First], Result[1], Count - First);
  end;
end;

end.
