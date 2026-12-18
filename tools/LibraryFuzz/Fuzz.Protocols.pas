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
  The target for the network libraries' parsers of what a peer sends.
  The first byte picks the parser, the rest is its input:

     0  X.509 certificate (DER), then a PKCS#1/PKCS#8/SEC1 private key
     1  TLS ServerHello body
     2  TLS EncryptedExtensions (QUIC mode too), CertificateRequest
     3  TLS Certificate and CertificateVerify bodies
     4  HPACK header block (twice, the dynamic table kept)
     5  QPACK encoder stream, then a field section
     6  QUIC frames, then a packet header and transport parameters
     7  HTTP/1.1 response head and chunked body
     8  WebSocket frames
     9  HTTP/3 frames
    10  SSH public key blob, certificate, private key file
    11  URL (with a base)
    12  PEM certificates and base64

  Seeds for each are made by make-protocol-seeds.py.
}
unit Fuzz.Protocols;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

procedure FuzzProtocols(const Data: TBytes);

implementation

uses
  Tls.ByteBuffers, Tls.Certificates, Tls.PrivateKeys, Tls.ServerMessages, Tls.Pem, Http.HpackDecoder,
  Qpack.Decoder, Quic.Buffers, Quic.Frames, Quic.PacketHeaders, Quic.TransportParameters, Http.ResponseHeads,
  Http.HeaderFields, Http.Chunks, Http.WebSocketFrames, Http3.FrameParser, Ssh.HostKeys, Ssh.PublicKeys, Ssh.Certificates,
  Ssh.KeyFiles, Url.Records, Url.Parser;

function AsText(Data: PByte; Length: PtrUInt): string;
begin
  SetLength(Result, Length);
  if Length > 0 then
    Move(Data^, Result[1], Length);
end;

procedure FuzzCertificate(Data: PByte; Length: PtrUInt);
var
  Certificate: PTlsCertificate;
  Key: TTlsPrivateKey;
begin
  Certificate := nil;
  if Tls.Certificates.ParseCertificate(Data, Length, Certificate) = 0 then
    FreeCertificate(Certificate)
  else if Certificate <> nil then
    FreeCertificate(Certificate);
  if ReadDerPrivateKey(Data, Length, Key) then
    WipePrivateKey(Key);
end;

procedure FuzzServerHello(Data: PByte; Length: PtrUInt);
var
  Hello: TServerHello;
begin
  ParseServerHello(Data, Length, 'h2', Hello);
end;

procedure FuzzExtensions(Data: PByte; Length: PtrUInt);
var
  Selected, Parameters, Context: TTlsByteRange;
begin
  ParseEncryptedExtensions(Data, Length, 'h2', Selected);
  ParseEncryptedExtensions(Data, Length, 'h3', True, Selected, Parameters);
  ParseCertificateRequest(Data, Length, Context);
end;

procedure FuzzCertificateMessages(Data: PByte; Length: PtrUInt);
var
  Certificates: TServerCertificates;
  Staple, Signature: TTlsByteRange;
  Scheme: Word;
begin
  ParseCertificateMessage(Data, Length, Certificates, Staple);
  ParseCertificateVerify(Data, Length, Scheme, Signature);
end;

procedure FuzzHpack(Data: PByte; Length: PtrUInt);
var
  Decoder: THpackDecoder;
  Headers: THpackHeaderList;
begin
  Decoder := THpackDecoder.Create;
  try
    Headers := nil;
    if Decoder.Decode(Data, Length, Headers) then
    begin
      Headers := nil;
      Decoder.Decode(Data, Length, Headers);
    end;
  finally
    Decoder.Free;
  end;
end;

procedure FuzzQpack(Data: PByte; Length: PtrUInt);
var
  Decoder: TQpackDecoder;
  Fields: THttpHeaderFieldArray;
  Error: QWord;
  Split: PtrUInt;
begin
  Decoder := TQpackDecoder.Create(4096, 4);
  try
    Split := 0;
    if Length > 0 then
      Split := Data[0] mod (Length + 1);
    if Split > 1 then
      Decoder.ProcessEncoderStream(Data + 1, Split - 1);
    Decoder.DecodeFieldSection(0, Data + Split, Length - Split, Fields, Error);
    Decoder.DecodeFieldSection(4, Data, Length, Fields, Error);
  finally
    Decoder.Free;
  end;
end;

procedure FuzzQuic(Data: PByte; Length: PtrUInt);
var
  Reader: TQuicReader;
  Frame: TQuicFrame;
  Header: TQuicPacketHeader;
  Parameters: TQuicTransportParameters;
  Count: LongInt;
begin
  Reader.Initialize(Data, Length);
  Count := 0;
  while (Count < 1000) and not Reader.AtEnd and Quic.Frames.ParseFrame(Reader, Frame) do
    Inc(Count);
  ParsePacketHeader(Data, Length, 8, Header);
  ParsePacketHeader(Data, Length, 0, Header);
  DecodeTransportParameters(Data, Length, True, Parameters);
  DecodeTransportParameters(Data, Length, False, Parameters);
end;

procedure FuzzHttp1(Data: PByte; Length: PtrUInt);
var
  Response: THttpResponseHead;
  HeadEnd, OutputLength, Consumed, Position: PtrUInt;
  Decoder: TChunkDecoder;
  Output: array[0..511] of Byte;
  Rounds: LongInt;
begin
  HeadEnd := FindHeadEnd(PChar(Data), Length);
  if (HeadEnd > 0) and (HeadEnd <= Length) then
    ParseResponseHead(AsText(Data, HeadEnd), Response)
  else
  begin
    ParseResponseHead(AsText(Data, Length), Response);
    HeadEnd := 0;
  end;
  BeginChunkDecoder(Decoder);
  Position := HeadEnd;
  Rounds := 0;
  while (Position < Length) and (Rounds < 100000) do
  begin
    Inc(Rounds);
    if not DecodeChunks(Decoder, Data + Position, Length - Position, @Output[0], OutputLength, Consumed) then
      Break;
    if (Consumed = 0) and (OutputLength = 0) then
      Break;
    Inc(Position, Consumed);
    if ChunkDecoderFinished(Decoder) then
      Break;
  end;
end;

procedure FuzzWebSocket(Data: PByte; Length: PtrUInt);
var
  Reader: TWebSocketFrameReader;
  Item: TWebSocketItem;
  Count: LongInt;
begin
  Reader := TWebSocketFrameReader.Create;
  try
    Reader.Feed(Data, Length div 2);
    Count := 0;
    while (Count < 1000) and (Reader.Next(Item) = ReaderItem) do
      Inc(Count);
    Reader.Feed(Data + Length div 2, Length - Length div 2);
    while (Count < 2000) and (Reader.Next(Item) = ReaderItem) do
      Inc(Count);
  finally
    Reader.Free;
  end;
end;

procedure FuzzHttp3(Data: PByte; Length: PtrUInt);
var
  Parser: THttp3FrameParser;
  FrameType: QWord;
  Payload: PByte;
  PayloadLength: PtrUInt;
  Count: LongInt;
begin
  Parser := THttp3FrameParser.Create(65536);
  try
    Parser.Append(Data, Length);
    Count := 0;
    while (Count < 1000) and
      (Parser.Next(FrameType, Payload, PayloadLength) in [ParseData, Http3.FrameParser.ParseFrame]) do
      Inc(Count);
  finally
    Parser.Free;
  end;
end;

procedure FuzzSsh(Data: PByte; Length: PtrUInt);
var
  Text: string;
  Key: TSshPublicKey;
  Certificate: TSshCertificate;
  HostKey: TSshHostKey;
begin
  Text := AsText(Data, Length);
  ParsePublicKeyBlob(Text, Key);
  Ssh.Certificates.ParseCertificate(Text, Certificate);
  HostKey := nil;
  try
    HostKey := DecodePrivateKeyFile(Text);
  except
    on E: Exception do
      if E is EConvertError then
        HostKey := nil
      else
        raise;
  end;
  HostKey.Free;
end;

procedure FuzzUrl(Data: PByte; Length: PtrUInt);
var
  Base, Url: TUrlRecord;
begin
  if ParseUrl('https://user:pass@example.com:8080/a/b/c?q=1#f', Base) then
    ParseUrl(AsText(Data, Length), Base, Url);
  ParseUrl(AsText(Data, Length), Url);
end;

procedure FuzzPem(Data: PByte; Length: PtrUInt);
var
  Scanner: TPemScanner;
  Der, Decoded: TBytes;
  Certificate: PTlsCertificate;
  Count: LongInt;
begin
  BeginPemScan(Scanner, AsText(Data, Length));
  Count := 0;
  while (Count < 100) and NextPemCertificate(Scanner, Der) do
  begin
    Inc(Count);
    Certificate := nil;
    if System.Length(Der) > 0 then
    begin
      if Tls.Certificates.ParseCertificate(PByte(Der), System.Length(Der), Certificate) = 0 then
        FreeCertificate(Certificate)
      else if Certificate <> nil then
        FreeCertificate(Certificate);
    end;
  end;
  DecodeBase64(AsText(Data, Length), Decoded);
end;

procedure FuzzProtocols(const Data: TBytes);
var
  Body: PByte;
  Length: PtrUInt;
  Copy: TBytes;
begin
  if System.Length(Data) = 0 then
    Exit;
  { The parsers get exactly the bytes after the selector, in a block of
    their own, so reading one past the end faults. }
  Copy := System.Copy(Data, 1, System.Length(Data) - 1);
  Length := System.Length(Copy);
  if Length > 0 then
    Body := @Copy[0]
  else
    Body := nil;
  case Data[0] mod 13 of
    0: FuzzCertificate(Body, Length);
    1: FuzzServerHello(Body, Length);
    2: FuzzExtensions(Body, Length);
    3: FuzzCertificateMessages(Body, Length);
    4: FuzzHpack(Body, Length);
    5: FuzzQpack(Body, Length);
    6: FuzzQuic(Body, Length);
    7: FuzzHttp1(Body, Length);
    8: FuzzWebSocket(Body, Length);
    9: FuzzHttp3(Body, Length);
    10: FuzzSsh(Body, Length);
    11: FuzzUrl(Body, Length);
    12: FuzzPem(Body, Length);
  end;
end;

end.
