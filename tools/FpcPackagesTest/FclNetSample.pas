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
  fcl-net and rtl-extra: a TCP server and client on the loopback, and a local socket pair.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclNetSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, ctypes, Sockets, SSockets, Resolve, SampleChecks;

type
  TEchoThread = class(TThread)
  public
    Listener: TInetServer;
    procedure Execute; override;
  end;

procedure TEchoThread.Execute;
var
  Connection: TSocketStream;
  Buffer: array[0..15] of Char;
  Count: Integer;
  Accepted: cint;
begin
  Accepted := fpAccept(Listener.Socket, nil, nil);
  if Accepted < 0 then
    Exit;
  Connection := TSocketStream.Create(Accepted);
  try
    Count := Connection.Read(Buffer, SizeOf(Buffer));
    if Count > 0 then
      Connection.Write(Buffer, Count);
  finally
    Connection.Free;
  end;
end;

var
  Listener: TInetServer;
  Echo: TEchoThread;
  Client: TInetSocket;
  Reply: array[0..15] of Char;
  Pair: array[0..1] of cint;
  Address: TInetSockAddr;
  Count: Integer;
begin
  CheckSample(NetAddrToStr(StrToNetAddr('127.0.0.1')) = '127.0.0.1', 'NetAddrToStr');
  CheckSample(fpSocketPair(AF_UNIX, SOCK_STREAM, 0, @Pair[0]) = 0, 'fpSocketPair');
  CheckSample(fpSend(Pair[0], PChar('pair'), 4, 0) = 4, 'fpSend');
  CheckSample(fpRecv(Pair[1], @Reply[0], 4, 0) = 4, 'fpRecv');
  CloseSocket(Pair[0]);
  CloseSocket(Pair[1]);
  Listener := TInetServer.Create('127.0.0.1', 0);
  try
    Listener.Bind;
    Listener.Listen;
    Count := SizeOf(Address);
    CheckSample(fpGetSockName(Listener.Socket, @Address, @Count) = 0, 'fpGetSockName');
    Echo := TEchoThread.Create(True);
    Echo.Listener := Listener;
    Echo.Start;
    Client := TInetSocket.Create('127.0.0.1', NToHs(Address.sin_port));
    try
      Client.Write(PChar('echo')^, 4);
      FillChar(Reply, SizeOf(Reply), 0);
      CheckSample((Client.Read(Reply, 4) = 4) and (Copy(Reply, 1, 4) = 'echo'), 'TInetSocket echo');
    finally
      Client.Free;
    end;
    Echo.WaitFor;
    Echo.Free;
  finally
    Listener.Free;
  end;
  CheckSample(THostResolver.ClassName = 'THostResolver', 'THostResolver');
  FinishSample('fcl-net');
end.
