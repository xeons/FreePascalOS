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
  default), with TLS for ipps and https (libtls), and IPP over USB: the HTTP stream the usb-printer driver
  carries on a 7/1/4 interface's bulk endpoints, as PrintUsbData
  messages on the channel its host has to the print service.

  TLS: printers' certificates are mostly their own, signed by nobody
  the system trusts. One the system's roots vouch for (with the
  printer's name) is taken; another is taken by its SHA-256
  fingerprint, as CUPS does for ipps: the first connection to a printer
  learns it (PeerPin, which the print service keeps with the printer)
  and later ones must see the same, so a printer whose certificate
  changed is refused until it is added again.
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
  Tls.Sessions,
  Tls.SocketTransport,
  Ipp.Http,
  Print.Protocol;

const
  { The TLS handshake's waits. }
  TlsHandshakeMilliseconds = 15000;

type
  TTcpTransport = class(TByteTransport)
  private
    FSocket: Int64;
    FSession: TTlsSocketSession;
    FTlsContext: TSocketTransportContext;
    FPeerPin: string;
    FTlsError: string;
  public
    constructor Create;
    destructor Destroy; override;
    function Connect(const Host: string; Port: Word): LongInt;
    { After Connect: TLS with ServerName. Pin: the fingerprint the
      printer's certificate must have if the system's roots do not vouch
      for it ('' takes any and learns it: PeerPin). ErrorAccessDenied
      for a certificate refused (TlsError says why). }
    function StartTls(const ServerName, Pin: string): LongInt;
    { "sha256:" and the hex of the server certificate's digest. }
    property PeerPin: string read FPeerPin;
    property TlsError: string read FTlsError;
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

uses
  Crypto.Digests,
  Tls.Connections,
  Tls.Errors,
  Tls.Transport;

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

function CertificatePin(Session: TTlsSocketSession): string;
var
  Connection: PTlsConnection;
  Digest: TDigestOutput;
begin
  Result := '';
  Connection := Session.Connection;
  if (Connection = nil) or (Length(Connection^.ServerCertificates) = 0) or
     (Connection^.ServerCertificates[0] = nil) then
    Exit;
  ComputeDigest(DigestSha256, Connection^.ServerCertificates[0]^.Encoding.Data,
    Connection^.ServerCertificates[0]^.Encoding.Length, Digest);
  Result := 'sha256:' + LowerCase(HexText(@Digest[0], DigestSize(DigestSha256)));
end;

function TTcpTransport.StartTls(const ServerName, Pin: string): LongInt;
var
  Transport: TTlsTransport;
  Status: LongInt;
begin
  FTlsError := '';
  FPeerPin := '';
  if FSocket < 0 then
    Exit(ErrorNotConnected);
  FreeAndNil(FSession);
  FSession := TTlsSocketSession.Create;
  FSession.ServerName := ServerName;
  { Checked here, below: by the roots, else by the pin. }
  FSession.VerifyCertificates := False;
  FSession.ApplicationProtocol := 'http/1.1';
  FSession.TimeoutMilliseconds := TlsHandshakeMilliseconds;
  MakeSocketTransport(@FTlsContext, FSocket, TlsHandshakeMilliseconds, Transport);
  Status := FSession.OpenOver(Transport);
  if Status <> TlsErrorNone then
  begin
    FTlsError := FSession.DescribeError(Status);
    FreeAndNil(FSession);
    if Status = TlsErrorTimedOut then
      Exit(ErrorTimedOut);
    Exit(ErrorIo);
  end;
  FPeerPin := CertificatePin(FSession);
  if FSession.IgnoredCertificateError = TlsErrorNone then
    Exit(ErrorNone);
  if (Pin <> '') and (Pin <> FPeerPin) then
  begin
    FTlsError := 'the printer''s certificate changed (' + FPeerPin + ', ' + Pin + ' was kept)';
    FreeAndNil(FSession);
    Exit(ErrorAccessDenied);
  end;
  Result := ErrorNone;
end;

function TTcpTransport.Write(const Data: TBytes): LongInt;
var
  Done, Moved: Int64;
begin
  if FSocket < 0 then
    Exit(ErrorNotConnected);
  if Length(Data) = 0 then
    Exit(ErrorNone);
  if FSession = nil then
    Exit(SendAll(FSocket, @Data[0], Length(Data)));
  Done := 0;
  while Done < Length(Data) do
  begin
    Moved := FSession.Write(@Data[Done], Length(Data) - Done);
    if Moved <= 0 then
      Exit(ErrorIo);
    Inc(Done, Moved);
  end;
  Result := ErrorNone;
end;

function TTcpTransport.Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt;
var
  Ready, Received: Int64;
begin
  Data := nil;
  if FSocket < 0 then
    Exit(ErrorNotConnected);
  if FSession <> nil then
  begin
    FTlsContext.TimeoutMilliseconds := TimeoutMilliseconds;
    SetLength(Data, Capacity);
    Received := FSession.Read(@Data[0], Capacity);
    if Received >= 0 then
    begin
      SetLength(Data, Received);
      Exit(ErrorNone);
    end;
    Data := nil;
    if Received = TlsErrorTimedOut then
      Exit(ErrorTimedOut);
    if Received = TlsErrorClosed then
      Exit(ErrorNone);
    Exit(ErrorIo);
  end;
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
  if FSession <> nil then
  begin
    FSession.Close;
    FreeAndNil(FSession);
  end;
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
