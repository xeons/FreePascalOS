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
  fcl-process: a program run with its output read, and a message through simpleipc.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclProcessSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, Process, SimpleIPC, SampleChecks;

var
  Output: string;
  Server: TSimpleIPCServer;
  Client: TSimpleIPCClient;
begin
  CheckSample(RunCommand('/bin/echo', ['fcl-process'], Output) and (Trim(Output) = 'fcl-process'), 'RunCommand');
  Server := TSimpleIPCServer.Create(nil);
  Client := TSimpleIPCClient.Create(nil);
  try
    Server.ServerID := 'fpc-packages-sample';
    Server.Global := True;
    Server.StartServer(False);
    Client.ServerID := 'fpc-packages-sample';
    CheckSample(Client.ServerRunning, 'ServerRunning');
    Client.Connect;
    Client.SendStringMessage('hello over local sockets');
    CheckSample(Server.PeekMessage(2000, True), 'PeekMessage');
    CheckSample(Server.StringMessage = 'hello over local sockets', 'StringMessage');
    Client.Disconnect;
    Server.StopServer;
  finally
    Client.Free;
    Server.Free;
  end;
  FinishSample('fcl-process');
end.
