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
  The byte transports IPP and eSCL run over (Ipp.Http): a TCP
  connection to a network printer (ipp://host:port/path, 631 by
  default), and IPP over USB: the HTTP stream the usb-printer driver
  carries on a 7/1/4 interface's bulk endpoints, as PrintUsbData
  messages on the channel its host has to the print service.
}
unit Ipp.Transports;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Sockets,
  Sys.InternetAddresses,
  Sys.HostNames,
  Ipp.Http,
  Print.Protocol;

type
  TTcpTransport = class(TByteTransport)
  private
    FSocket: Int64;
  public
    constructor Create;
    destructor Destroy; override;
    function Connect(const Host: string; Port: Word): LongInt;
    function Write(const Data: TBytes): LongInt; override;
    function Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt; override;
    procedure Close; override;
  end;

  TUsbPipeTransport = class(TByteTransport)
  private
    FChannel: Int64;
  public
    constructor Create(Channel: Int64);
    function Write(const Data: TBytes): LongInt; override;
    function Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt; override;
    { Drops what the driver still has (after an exchange that failed). }
    procedure Reset;
    property Channel: Int64 read FChannel;
  end;


implementation

constructor TTcpTransport.Create;
begin
  inherited Create;
  FSocket := -1;
end;

destructor TTcpTransport.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TTcpTransport.Connect(const Host: string; Port: Word): LongInt;
var
  Address: TInternetAddress;
  SocketAddress: TAbiSocketAddress;
begin
  Close;
  if not TextToAddress(Host, Address) then
  begin
    Result := LookUpHost(Host, Address);
    if Result <> ErrorNone then
      Exit;
  end;
  FSocket := CreateSocket(Address.Family, SocketKindStream, ProtocolTcp);
  if FSocket < 0 then
  begin
    Result := LongInt(-FSocket);
    FSocket := -1;
    Exit;
  end;
  SocketAddress := MakeSocketAddress(Address, Port);
  Result := ConnectSocket(FSocket, SocketAddress);
  if Result <> ErrorNone then
    Close;
end;

function TTcpTransport.Write(const Data: TBytes): LongInt;
begin
  if FSocket < 0 then
    Exit(ErrorNotConnected);
  if Length(Data) = 0 then
    Exit(ErrorNone);
  Result := SendAll(FSocket, @Data[0], Length(Data));
end;

function TTcpTransport.Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt;
var
  Ready, Received: Int64;
begin
  Data := nil;
  if FSocket < 0 then
    Exit(ErrorNotConnected);
  Ready := WaitForSocket(FSocket, SocketReadable, TimeoutMilliseconds);
  if Ready < 0 then
    Exit(LongInt(-Ready));
  SetLength(Data, Capacity);
  Received := ReceiveOnSocket(FSocket, @Data[0], Capacity, 0);
  if Received < 0 then
  begin
    Data := nil;
    Exit(LongInt(-Received));
  end;
  SetLength(Data, Received);
  Result := ErrorNone;
end;

procedure TTcpTransport.Close;
begin
  if FSocket >= 0 then
    CloseSocket(FSocket);
  FSocket := -1;
end;

constructor TUsbPipeTransport.Create(Channel: Int64);
begin
  inherited Create;
  FChannel := Channel;
end;

function TUsbPipeTransport.Write(const Data: TBytes): LongInt;
var
  Offset, Piece: LongInt;
begin
  Offset := 0;
  Result := ErrorNone;
  while (Offset < Length(Data)) and (Result = ErrorNone) do
  begin
    Piece := Length(Data) - Offset;
    if Piece > PrintPayloadBytes then
      Piece := PrintPayloadBytes;
    Result := SendPrintMessage(FChannel, MakePrintMessage(PrintUsbData, 0, Copy(Data, Offset, Piece)));
    Inc(Offset, Piece);
  end;
end;

function TUsbPipeTransport.Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt;
var
  Message: TPrintMessage;
begin
  Data := nil;
  repeat
    Result := ReceivePrintMessage(FChannel, TimeoutMilliseconds, Message);
    if Result <> ErrorNone then
      Exit;
  until Message.Header.Kind = PrintUsbData;
  if Message.Header.Status <> ErrorNone then
    Exit(Message.Header.Status);
  Data := Message.Payload;
  { An empty piece would read as the end of the stream. }
  if Length(Data) = 0 then
    Result := ErrorTimedOut;
end;

procedure TUsbPipeTransport.Reset;
begin
  SendPrintMessage(FChannel, MakePrintMessage(PrintUsbReset, 0, nil));
end;

end.
