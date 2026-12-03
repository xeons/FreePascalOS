{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    What ssockets (fcl-net) needs of a socket beyond the sockets unit,
    on FreePascalOS: switching it between waiting and not waiting, and
    waiting until it can be read or written. Unix does these with fcntl
    and select, Windows with ioctlsocket and select; here they are the
    kernel's socket option and socket wait (Sys.Sockets). Part of the
    FreePascalOS patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit SocketWaits;

{$mode objfpc}

interface

{ Makes calls on the socket fail with EsockEWOULDBLOCK instead of
  waiting (or wait again); True if that was done. }
function SetSocketNonBlocking(Socket: LongInt; NonBlocking: Boolean): Boolean;

{ Waits up to TimeoutMilliseconds (negative: no limit) until the socket
  can be read (data, a connection to accept, the end of the stream or
  an error) or written, as asked: 1 when it can, 0 after the timeout,
  -1 for an error. }
function WaitForSocketReady(Socket: LongInt; Readable, Writable: Boolean; TimeoutMilliseconds: LongInt): LongInt;

implementation

uses
  Abi.SystemCalls, Sys.Sockets;

function SetSocketNonBlocking(Socket: LongInt; NonBlocking: Boolean): Boolean;
begin
  Result := SetSocketOption(Socket, SocketOptionNonBlocking, Ord(NonBlocking)) = ErrorNone;
end;

function WaitForSocketReady(Socket: LongInt; Readable, Writable: Boolean; TimeoutMilliseconds: LongInt): LongInt;
var
  Conditions: LongWord;
  Timeout, Outcome: Int64;
begin
  Conditions := 0;
  if Readable then
    Conditions := Conditions or SocketReadable;
  if Writable then
    Conditions := Conditions or SocketWritable;
  if TimeoutMilliseconds < 0 then
    Timeout := InfiniteWait
  else
    Timeout := TimeoutMilliseconds;
  Outcome := WaitForSocket(Socket, Conditions, Timeout);
  if Outcome >= 0 then
    Result := 1
  else if Outcome = -ErrorTimedOut then
    Result := 0
  else
    Result := -1;
end;

end.
