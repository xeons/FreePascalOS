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
  fcl-web: HTTP definitions, the HTTP client and server classes.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclWebSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, HTTPDefs, HTTPProtocol, fphttpclient, fphttpserver, SampleChecks;

var
  Client: TFPHTTPClient;
  Request: TRequest;
begin
  CheckSample(HTTPEncode('a b') = 'a+b', 'HTTPEncode');
  Request := TRequest.Create;
  try
    Request.SetHeader(hhContentType, 'text/plain');
    CheckSample(Request.ContentType = 'text/plain', 'TRequest');
  finally
    Request.Free;
  end;
  Client := TFPHTTPClient.Create(nil);
  try
    Client.AddHeader('User-Agent', 'FreePascalOS sample');
    CheckSample(Client.RequestHeaders.Count = 1, 'TFPHTTPClient');
  finally
    Client.Free;
  end;
  CheckSample(SameText(TFPHTTPServer.ClassName, 'TFPHTTPServer'), 'TFPHTTPServer');
  FinishSample('fcl-web');
end.
