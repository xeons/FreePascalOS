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
  WPA2/WPA3-Enterprise on the host: MD4 (RFC 1320), DES (FIPS 81's
  example), MS-CHAPv2 (RFC 2759 section 9.2), libtls's private keys,
  then the EAP peer against the EAP server - EAP-PEAP/MSCHAPv2,
  EAP-TTLS/PAP and /MSCHAPv2, EAP-TLS with a client certificate - each
  agreeing on the MSK, and failing for a wrong password, a server
  certificate from another CA, a wrong server name and a client without
  a certificate. Certificates: tools/WirelessTest/certificates.
}
unit WirelessTest.Eap;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestEnterprise(const CertificateFolder: string);

implementation

uses
  SysUtils,
  Classes,
  DateUtils,
  TestChecks,
  Crypto.Md4,
  Crypto.Des,
  Tls.Connections,
  Tls.TrustStore,
  Tls.Pem,
  Tls.PrivateKeys,
  Wpa.Eap,
  Wpa.MsChapV2,
  Wpa.EapPeer,
  Wpa.EapServer;

var
  Folder: string;

function ReadText(const Name: string): string;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Folder + '/' + Name);
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function ReadChain(const Name: string): TTlsCertificateChain;
var
  Scanner: TPemScanner;
  Der: TBytes;
begin
  Result := nil;
  BeginPemScan(Scanner, ReadText(Name));
  while NextPemCertificate(Scanner, Der) do
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Der;
  end;
end;

procedure TestPrimitives;
var
  Digest: TMd4Digest;
  Key, Plain: TByteArray;
  Output: array[0..7] of Byte;
  Hash: TPasswordHash;
  Response: TNtResponse;
  Authenticator, Peer: TMsChapChallenge;
  Bytes: TByteArray;
begin
  ComputeMd4(PByte(PChar('abc')), 3, Digest);
  CheckBytes(@Digest[0], 16, 'a448017aaf21d8525fc10ae87aa6729d', 'MD4 "abc" (RFC 1320)');
  ComputeMd4(PByte(PChar('12345678901234567890123456789012345678901234567890123456789012345678901234567890')), 80,
    Digest);
  CheckBytes(@Digest[0], 16, 'e33b4ddc9c38f2199c3e7b164fcc0536', 'MD4 of 80 digits (RFC 1320)');
  Key := HexToBytes('133457799bbcdff1');
  Plain := HexToBytes('0123456789abcdef');
  DesEncryptBlock(@Key[0], @Plain[0], @Output[0]);
  CheckBytes(@Output[0], 8, '85e813540f0ab405', 'DES encryption (the classic example)');
  NtPasswordHash('clientPass', Hash);
  CheckBytes(@Hash[0], 16, '44ebba8d5312b8d611474411f56989ae', 'MS-CHAPv2 NT password hash (RFC 2759 9.2)');
  Bytes := HexToBytes('5b5d7c7d7b3f2f3e3c2c602132262628');
  Move(Bytes[0], Authenticator[0], 16);
  Bytes := HexToBytes('21402324255e262a28295f2b3a337c7e');
  Move(Bytes[0], Peer[0], 16);
  GenerateNtResponse(Authenticator, Peer, 'User', 'clientPass', Response);
  CheckBytes(@Response[0], 24, '82309ecd8d708b5ea08faa3981cd83544233114a3d85d6df', 'MS-CHAPv2 NT response (RFC 2759 9.2)');
  Check(GenerateAuthenticatorResponse('clientPass', Response, Peer, Authenticator, 'User') =
    'S=407A5589115FD0D6209F510FE9C04566932CDA56', 'MS-CHAPv2 authenticator response (RFC 2759 9.2)');
end;

function MakeTrust(const Name: string): PTlsTrustStore;
begin
  Result := CreateTrustStore;
  AddPemCertificates(Result, ReadText(Name));
end;

{ One whole EAP exchange; True when both sides succeeded with one MSK. }
function RunEap(Method: TEapMethod; Phase2: TEapPhase2; const Password, ServerCertificate, ServerKey, TrustedCa,
  ServerName: string; WithClientCertificate: Boolean; out Why: string): Boolean;
var
  PeerConfiguration: TEapPeerConfiguration;
  ServerConfiguration: TEapServerConfiguration;
  Peer: TEapPeer;
  Server: TEapServer;
  ToPeer, ToServer: TBytes;
  PeerOutcome, ServerOutcome: TEapOutcome;
  Rounds: Integer;
  Trust, ClientTrust: PTlsTrustStore;
begin
  Result := False;
  Why := '';
  Trust := MakeTrust(TrustedCa);
  ClientTrust := MakeTrust('ca.pem');
  PeerConfiguration := Default(TEapPeerConfiguration);
  PeerConfiguration.Method := Method;
  PeerConfiguration.Phase2 := Phase2;
  PeerConfiguration.Identity := 'alice@example.test';
  PeerConfiguration.AnonymousIdentity := 'anonymous@example.test';
  PeerConfiguration.Password := Password;
  PeerConfiguration.Tls.ServerName := ServerName;
  PeerConfiguration.Tls.TrustStore := Trust;
  PeerConfiguration.Tls.VerifyCertificates := True;
  PeerConfiguration.Tls.VerificationTime := DateTimeToUnix(Now);
  if WithClientCertificate then
  begin
    PeerConfiguration.Tls.CertificateChain := ReadChain('alice.pem');
    ReadPemPrivateKey(ReadText('alice.key'), PeerConfiguration.Tls.PrivateKey);
  end;
  ServerConfiguration := Default(TEapServerConfiguration);
  ServerConfiguration.Method := Method;
  SetLength(ServerConfiguration.Users, 1);
  ServerConfiguration.Users[0].Identity := 'alice@example.test';
  ServerConfiguration.Users[0].Password := 'correct horse';
  ServerConfiguration.Tls.CertificateChain := ReadChain(ServerCertificate);
  ReadPemPrivateKey(ReadText(ServerKey), ServerConfiguration.Tls.PrivateKey);
  ServerConfiguration.Tls.VerificationTime := DateTimeToUnix(Now);
  if Method = EapMethodTls then
  begin
    ServerConfiguration.Tls.RequestClientCertificate := True;
    ServerConfiguration.Tls.RequireClientCertificate := True;
    ServerConfiguration.Tls.ClientTrustStore := ClientTrust;
  end;
  Peer := TEapPeer.Create(PeerConfiguration);
  Server := TEapServer.Create(ServerConfiguration);
  try
    ToPeer := Server.Start;
    PeerOutcome := EapContinue;
    ServerOutcome := EapContinue;
    for Rounds := 1 to 60 do
    begin
      PeerOutcome := Peer.HandlePacket(ToPeer, ToServer);
      if (PeerOutcome <> EapContinue) or (Length(ToServer) = 0) then
        Break;
      ServerOutcome := Server.HandlePacket(ToServer, ToPeer);
      if Length(ToPeer) = 0 then
        Break;
    end;
    Why := Peer.Failure + ' / ' + Server.Failure;
    Result := (PeerOutcome = EapSucceeded) and (ServerOutcome = EapSucceeded) and (Length(Peer.Msk) = 64) and
      (Length(Server.Msk) = 64) and (CompareByte(Peer.Msk[0], Server.Msk[0], 64) = 0);
  finally
    Peer.Free;
    Server.Free;
    FreeTrustStore(Trust);
    FreeTrustStore(ClientTrust);
  end;
end;

procedure TestExchanges;
var
  Why: string;
  Key: TTlsPrivateKey;
begin
  Check(ReadPemPrivateKey(ReadText('radius.key'), Key) and (Length(Key.Scalar) = 32),
    'a P-256 private key from PKCS #8 PEM');
  Check(RunEap(EapMethodPeap, Phase2MsChapV2, 'correct horse', 'radius.pem', 'radius.key', 'ca.pem',
    'radius.example.test', False, Why), 'EAP-PEAP/MSCHAPv2: both sides succeed with the same MSK ' + Why);
  Check(RunEap(EapMethodTtls, Phase2Pap, 'correct horse', 'radius.pem', 'radius.key', 'ca.pem',
    'radius.example.test', False, Why), 'EAP-TTLS/PAP ' + Why);
  Check(RunEap(EapMethodTtls, Phase2MsChapV2, 'correct horse', 'radius.pem', 'radius.key', 'ca.pem',
    'radius.example.test', False, Why), 'EAP-TTLS/MSCHAPv2 ' + Why);
  Check(RunEap(EapMethodTls, Phase2MsChapV2, '', 'radius.pem', 'radius.key', 'ca.pem',
    'radius.example.test', True, Why), 'EAP-TLS with a client certificate ' + Why);
  Check(not RunEap(EapMethodPeap, Phase2MsChapV2, 'wrong horse', 'radius.pem', 'radius.key', 'ca.pem',
    'radius.example.test', False, Why) and (Pos('wrong password', Why) > 0),
    'EAP-PEAP with a wrong password fails (' + Why + ')');
  Check(not RunEap(EapMethodTtls, Phase2Pap, 'wrong horse', 'radius.pem', 'radius.key', 'ca.pem',
    'radius.example.test', False, Why), 'EAP-TTLS/PAP with a wrong password fails');
  Check(not RunEap(EapMethodPeap, Phase2MsChapV2, 'correct horse', 'impostor.pem', 'impostor.key', 'ca.pem',
    'radius.example.test', False, Why) and (Pos('TLS', Why) > 0),
    'a server whose certificate another CA issued is refused (' + Why + ')');
  Check(not RunEap(EapMethodPeap, Phase2MsChapV2, 'correct horse', 'radius.pem', 'radius.key', 'ca.pem',
    'other.example.test', False, Why), 'a server with another name is refused');
  Check(not RunEap(EapMethodTls, Phase2MsChapV2, '', 'radius.pem', 'radius.key', 'ca.pem',
    'radius.example.test', False, Why), 'EAP-TLS without a client certificate fails');
end;

procedure TestEnterprise(const CertificateFolder: string);
begin
  Folder := CertificateFolder;
  TestPrimitives;
  TestExchanges;
end;

end.
