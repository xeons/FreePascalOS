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

(*
  The server's side of TLS 1.2 (RFC 5246 section 7.3), as small as an
  EAP server needs (the simulated access point's PEAP, TTLS and TLS),
  with the same record layer, key schedule and checks as the client:

    ClientHello              -->
                             <--  ServerHello
                                  Certificate
                                  ServerKeyExchange      (ECDHE, signed)
                                  [CertificateRequest]
                                  ServerHelloDone
    [Certificate]
    ClientKeyExchange
    [CertificateVerify]
    ChangeCipherSpec
    Finished                 -->
                             <--  ChangeCipherSpec
                                  Finished

  ECDHE over x25519 or secp256r1 with an ECDSA certificate (P-256 or
  P-384 key), AES-GCM or ChaCha20-Poly1305 suites, the extended master
  secret and secure renegotiation required of the client (as the client
  requires them of servers). A client offering TLS 1.3 gets the
  downgrade sentinel in our random (RFC 8446 section 4.1.3). A client
  certificate, when asked for, is checked against the client trust store
  (clientAuth) and its CertificateVerify over the handshake so far. No
  session resumption, no renegotiation.
*)
unit Tls.Server12;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Tls.Connections,
  Tls.Transport;

function CreateTlsServer(constref Transport: TTlsTransport; constref Options: TTlsServerOptions;
  out Connection: PTlsConnection): LongInt;
{ Runs the server's handshake; TlsErrorNone, or the error it failed with
  (TlsErrorDescription tells it). Afterwards TlsRead, TlsWrite and
  TlsClose of Tls.Client work on the connection as on a client's. }
function TlsServerHandshake(Connection: PTlsConnection): LongInt;

implementation

uses
  SysUtils,
  Crypto.Bits,
  Crypto.Digests,
  Crypto.Random,
  Tls.ByteBuffers,
  Tls.Certificates,
  Tls.CertificateChains,
  Tls.CipherSuites,
  Tls.Constants,
  Tls.Errors,
  Tls.HandshakeMessages,
  Tls.KeySchedule12,
  Tls.KeyShares,
  Tls.PrivateKeys,
  Tls.RecordLayer,
  Tls.RecordProtection,
  Tls.ServerMessages,
  Tls.ServerMessages12,
  Tls.Signatures,
  Tls.Transcript;

const
  { Our preference among the client's. }
  PreferredSuites: array[0..2] of Word = ($C02B, $C02C, $CCA9);
  PreferredGroups: array[0..1] of Word = (29, 23);
  DowngradeSentinel: array[0..7] of Byte = ($44, $4F, $57, $4E, $47, $52, $44, $01);

type
  TWordArray = array of Word;

  TClientHelloSummary = record
    Random: array[0..31] of Byte;
    SessionId: TTlsByteRange;
    Suites: TWordArray;
    Groups: TWordArray;
    Schemes: TWordArray;
    ExtendedMasterSecret: Boolean;
    SecureRenegotiation: Boolean;
    OffersTls13: Boolean;
  end;

  TServerState = record
    Hello: TClientHelloSummary;
    ServerRandom: array[0..31] of Byte;
    Share: TTlsKeyShare;
    MasterSecret: array[0..Tls12MasterSecretLength - 1] of Byte;
    { Every handshake message so far, for the client's CertificateVerify
      (signed with its own hash). }
    Messages: TTlsBuilder;
  end;

function CreateTlsServer(constref Transport: TTlsTransport; constref Options: TTlsServerOptions;
  out Connection: PTlsConnection): LongInt;
var
  Client: TTlsClientOptions;
begin
  Connection := nil;
  if (Transport.Send = nil) or (Transport.Receive = nil) or (Length(Options.CertificateChain) = 0) or
    not Options.PrivateKey.Present then
    Exit(TlsErrorInvalidArgument);
  Client := Default(TTlsClientOptions);
  Client.MinimumVersion := VersionTls12;
  Client.MaximumVersion := VersionTls12;
  Connection := AllocateConnection(Transport, Client);
  if Connection = nil then
    Exit(TlsErrorOutOfMemory);
  Connection^.IsServer := True;
  Connection^.ServerOptions := Options;
  Result := TlsErrorNone;
end;

function Contains(const List: array of Word; Value: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(List) do
    if List[Index] = Value then
      Exit(True);
  Result := False;
end;

function ReadWords(var Reader: TTlsReader; PrefixBytes: Integer; out List: TWordArray): Boolean;
var
  Inner: TTlsReader;
  Value: Word;
begin
  List := nil;
  Result := ReadVector(Reader, PrefixBytes, Inner);
  if not Result then
    Exit;
  while ReaderRemaining(Inner) >= 2 do
  begin
    ReadUInt16(Inner, Value);
    SetLength(List, Length(List) + 1);
    List[High(List)] := Value;
  end;
  Result := ReaderAtEnd(Inner);
end;

function ParseClientHello(Body: PByte; Length: PtrUInt; out Hello: TClientHelloSummary): LongInt;
var
  Reader, Extensions, Data, Versions: TTlsReader;
  Version, ExtensionType, Value: Word;
  RandomBytes_: PByte;
  Compression: TTlsByteRange;
  Words: TWordArray;
begin
  Hello := Default(TClientHelloSummary);
  InitializeReader(Reader, Body, Length);
  if not ReadUInt16(Reader, Version) or not ReadBytes(Reader, 32, RandomBytes_) or
    not ReadVectorBytes(Reader, 1, Hello.SessionId) or not ReadWords(Reader, 2, Words) or
    not ReadVectorBytes(Reader, 1, Compression) then
    Exit(TlsErrorMalformedMessage);
  Move(RandomBytes_^, Hello.Random[0], 32);
  Hello.Suites := Words;
  if Version < VersionTls12 then
    Exit(TlsErrorProtocolVersion);
  { TLS_EMPTY_RENEGOTIATION_INFO_SCSV. }
  if Contains(Hello.Suites, $00FF) then
    Hello.SecureRenegotiation := True;
  if ReaderAtEnd(Reader) then
    Exit(TlsErrorNone);
  if not ReadVector(Reader, 2, Extensions) or not ReaderAtEnd(Reader) then
    Exit(TlsErrorMalformedMessage);
  while not ReaderAtEnd(Extensions) do
  begin
    if not ReadUInt16(Extensions, ExtensionType) or not ReadVector(Extensions, 2, Data) then
      Exit(TlsErrorMalformedMessage);
    case ExtensionType of
      ExtensionSupportedGroups:
        if not ReadWords(Data, 2, Hello.Groups) then
          Exit(TlsErrorMalformedMessage);
      ExtensionSignatureAlgorithms:
        if not ReadWords(Data, 2, Hello.Schemes) then
          Exit(TlsErrorMalformedMessage);
      ExtensionExtendedMasterSecret:
        Hello.ExtendedMasterSecret := True;
      ExtensionRenegotiationInfo:
        Hello.SecureRenegotiation := True;
      ExtensionSupportedVersions:
        begin
          if not ReadVector(Data, 1, Versions) then
            Exit(TlsErrorMalformedMessage);
          while ReaderRemaining(Versions) >= 2 do
          begin
            ReadUInt16(Versions, Value);
            if Value = VersionTls13 then
              Hello.OffersTls13 := True;
          end;
        end;
    end;
  end;
  Result := TlsErrorNone;
end;

function ReceiveClientHello(Connection: PTlsConnection; var State: TServerState; out Suite, Group: Word): LongInt;
var
  MessageType: Byte;
  Message: PByte;
  MessageLength: PtrUInt;
  Index: Integer;
begin
  Result := ExpectMessage(Connection, HandshakeClientHello, 0, MessageType, Message, MessageLength);
  if Result <> TlsErrorNone then
    Exit;
  Result := ParseClientHello(Message + 4, MessageLength - 4, State.Hello);
  if Result <> TlsErrorNone then
    Exit;
  if not State.Hello.ExtendedMasterSecret or not State.Hello.SecureRenegotiation then
    Exit(TlsErrorHandshakeFailure);
  Suite := 0;
  for Index := 0 to High(PreferredSuites) do
    if Contains(State.Hello.Suites, PreferredSuites[Index]) then
    begin
      Suite := PreferredSuites[Index];
      Break;
    end;
  Group := 0;
  for Index := 0 to High(PreferredGroups) do
    if (Length(State.Hello.Groups) = 0) or Contains(State.Hello.Groups, PreferredGroups[Index]) then
    begin
      Group := PreferredGroups[Index];
      Break;
    end;
  if (Suite = 0) or (Group = 0) or not FindCipherSuite(Suite, Connection^.Suite) then
    Exit(TlsErrorHandshakeFailure);
  { ecdsa with SHA-256 is what we sign with. }
  if (Length(State.Hello.Schemes) > 0) and not Contains(State.Hello.Schemes, SchemeEcdsaP256Sha256) then
    Exit(TlsErrorHandshakeFailure);
  Connection^.Version := VersionTls12;
  Connection^.Group := Group;
  StartTranscript(Connection^.Transcript, Connection^.Suite.Hash);
  AddToTranscript(Connection^.Transcript, Message, MessageLength);
  AppendBytes(State.Messages, Message, MessageLength);
end;

function Send(Connection: PTlsConnection; var State: TServerState; var Message: TTlsBuilder): LongInt;
begin
  if Message.Failed then
    Exit(TlsErrorOutOfMemory);
  AppendBytes(State.Messages, Message.Data, Message.Length);
  Result := SendHandshakeMessage(Connection, Message.Data, Message.Length);
end;

function SendServerHello(Connection: PTlsConnection; var State: TServerState; Suite: Word): LongInt;
var
  Message: TTlsBuilder;
  Body, Extensions, Data: PtrUInt;
begin
  RandomBytes(@State.ServerRandom[0], 32);
  if State.Hello.OffersTls13 then
    Move(DowngradeSentinel[0], State.ServerRandom[24], 8);
  InitializeBuilder(Message);
  AppendByte(Message, HandshakeServerHello);
  Body := BeginVector(Message, 3);
  AppendUInt16(Message, VersionTls12);
  AppendBytes(Message, @State.ServerRandom[0], 32);
  { No session id: nothing to resume. }
  AppendByte(Message, 0);
  AppendUInt16(Message, Suite);
  AppendByte(Message, 0);
  Extensions := BeginVector(Message, 2);
  AppendUInt16(Message, ExtensionExtendedMasterSecret);
  AppendUInt16(Message, 0);
  AppendUInt16(Message, ExtensionRenegotiationInfo);
  Data := BeginVector(Message, 2);
  AppendByte(Message, 0);
  EndVector(Message, Data, 2);
  { ec_point_formats: uncompressed. }
  AppendUInt16(Message, 11);
  Data := BeginVector(Message, 2);
  AppendByte(Message, 1);
  AppendByte(Message, 0);
  EndVector(Message, Data, 2);
  EndVector(Message, Extensions, 2);
  EndVector(Message, Body, 3);
  Result := Send(Connection, State, Message);
  FreeBuilder(Message);
end;

function SendCertificate(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  Message: TTlsBuilder;
  Body, List, Entry: PtrUInt;
  Index: Integer;
  Chain: TTlsCertificateChain;
begin
  Chain := Connection^.ServerOptions.CertificateChain;
  InitializeBuilder(Message);
  AppendByte(Message, HandshakeCertificate);
  Body := BeginVector(Message, 3);
  List := BeginVector(Message, 3);
  for Index := 0 to High(Chain) do
  begin
    Entry := BeginVector(Message, 3);
    AppendBytes(Message, @Chain[Index][0], Length(Chain[Index]));
    EndVector(Message, Entry, 3);
  end;
  EndVector(Message, List, 3);
  EndVector(Message, Body, 3);
  Result := Send(Connection, State, Message);
  FreeBuilder(Message);
end;

function SendKeyExchange(Connection: PTlsConnection; var State: TServerState; Group: Word): LongInt;
var
  Message, Signed: TTlsBuilder;
  Body, Vector, ParametersStart: PtrUInt;
  Signature: TBytes;
begin
  if not MakeKeyShare(Group, State.Share) then
    Exit(TlsErrorInternal);
  InitializeBuilder(Message);
  AppendByte(Message, HandshakeServerKeyExchange);
  Body := BeginVector(Message, 3);
  ParametersStart := Message.Length;
  { ServerECDHParams: named_curve, the group, the point. }
  AppendByte(Message, 3);
  AppendUInt16(Message, Group);
  Vector := BeginVector(Message, 1);
  AppendBytes(Message, @State.Share.PublicKey[0], State.Share.PublicLength);
  EndVector(Message, Vector, 1);
  InitializeBuilder(Signed);
  AppendBytes(Signed, @State.Hello.Random[0], 32);
  AppendBytes(Signed, @State.ServerRandom[0], 32);
  AppendBytes(Signed, Message.Data + ParametersStart, Message.Length - ParametersStart);
  if Signed.Failed or not SignWithPrivateKey(Connection^.ServerOptions.PrivateKey, DigestSha256, Signed.Data,
    Signed.Length, Signature) then
  begin
    FreeBuilder(Signed);
    FreeBuilder(Message);
    Exit(TlsErrorInternal);
  end;
  FreeBuilder(Signed);
  AppendUInt16(Message, SchemeEcdsaP256Sha256);
  Vector := BeginVector(Message, 2);
  AppendBytes(Message, @Signature[0], Length(Signature));
  EndVector(Message, Vector, 2);
  EndVector(Message, Body, 3);
  Result := Send(Connection, State, Message);
  FreeBuilder(Message);
end;

function SendCertificateRequest(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  Message: TTlsBuilder;
  Body, Vector: PtrUInt;
begin
  InitializeBuilder(Message);
  AppendByte(Message, HandshakeCertificateRequest);
  Body := BeginVector(Message, 3);
  { ecdsa_sign. }
  Vector := BeginVector(Message, 1);
  AppendByte(Message, 64);
  EndVector(Message, Vector, 1);
  Vector := BeginVector(Message, 2);
  AppendUInt16(Message, SchemeEcdsaP256Sha256);
  AppendUInt16(Message, SchemeEcdsaP384Sha384);
  AppendUInt16(Message, $0603);
  EndVector(Message, Vector, 2);
  { No certificate_authorities. }
  AppendUInt16(Message, 0);
  EndVector(Message, Body, 3);
  Result := Send(Connection, State, Message);
  FreeBuilder(Message);
end;

function SendServerHelloDone(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  Message: TTlsBuilder;
begin
  InitializeBuilder(Message);
  AppendByte(Message, HandshakeServerHelloDone);
  AppendUInt24(Message, 0);
  Result := Send(Connection, State, Message);
  FreeBuilder(Message);
end;

procedure Take(var State: TServerState; Connection: PTlsConnection; Message: PByte; MessageLength: PtrUInt);
begin
  AddToTranscript(Connection^.Transcript, Message, MessageLength);
  AppendBytes(State.Messages, Message, MessageLength);
end;

function CheckClientChain(Connection: PTlsConnection): LongInt;
var
  Check: TChainCheck;
  Outcome: TChainResult;
begin
  if Connection^.ServerOptions.ClientTrustStore = nil then
    Exit(TlsErrorNoTrustStore);
  Check := Default(TChainCheck);
  Check.Presented := @Connection^.ClientCertificates[0];
  Check.PresentedCount := Length(Connection^.ClientCertificates);
  Check.Anchors := Connection^.ServerOptions.ClientTrustStore;
  Check.Time := Connection^.ServerOptions.VerificationTime;
  Check.ForClient := True;
  Outcome := VerifyCertificateChain(Check);
  Result := Outcome.Error;
  if (Result <> TlsErrorNone) and (Outcome.Culprit <> nil) then
    SetErrorDetail(Connection, 'client certificate: ' + CommonNameText(Outcome.Culprit^.SubjectCommonName));
end;

function ReceiveClientCertificate(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  MessageType: Byte;
  Message: PByte;
  MessageLength: PtrUInt;
  Entries: TServerCertificates;
  Index: Integer;
  Certificate: PTlsCertificate;
begin
  Result := ExpectMessage(Connection, HandshakeCertificate, 0, MessageType, Message, MessageLength);
  if Result <> TlsErrorNone then
    Exit;
  Result := ParseTls12CertificateMessage(Message + 4, MessageLength - 4, Entries);
  if Result <> TlsErrorNone then
    Exit;
  Take(State, Connection, Message, MessageLength);
  for Index := 0 to Entries.Count - 1 do
  begin
    Result := ParseCertificate(Entries.Entries[Index].Data, Entries.Entries[Index].Length, Certificate);
    if Result <> TlsErrorNone then
      Exit;
    Insert(Certificate, Connection^.ClientCertificates, Length(Connection^.ClientCertificates));
  end;
  if Length(Connection^.ClientCertificates) = 0 then
  begin
    if Connection^.ServerOptions.RequireClientCertificate then
      Exit(TlsErrorCertificateMissing);
    Exit(TlsErrorNone);
  end;
  Result := CheckClientChain(Connection);
end;

function ReceiveClientKeyExchange(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  MessageType: Byte;
  Message: PByte;
  MessageLength: PtrUInt;
  Reader: TTlsReader;
  Point: TTlsByteRange;
  PreMaster: array[0..MaximumSharedSecretLength - 1] of Byte;
  PreMasterLength: Integer;
  SessionHash: TDigestOutput;
  Keys: TTls12Keys;
begin
  Result := ExpectMessage(Connection, HandshakeClientKeyExchange, 0, MessageType, Message, MessageLength);
  if Result <> TlsErrorNone then
    Exit;
  InitializeReader(Reader, Message + 4, MessageLength - 4);
  if not ReadVectorBytes(Reader, 1, Point) or not ReaderAtEnd(Reader) then
    Exit(TlsErrorMalformedMessage);
  Result := CompleteKeyShare(State.Share, Point.Data, Point.Length, @PreMaster[0], PreMasterLength);
  if Result <> TlsErrorNone then
    Exit;
  Take(State, Connection, Message, MessageLength);
  TranscriptHash(Connection^.Transcript, SessionHash);
  DeriveExtendedMasterSecret(Connection^.Suite.Hash, @PreMaster[0], PreMasterLength, @SessionHash[0],
    @State.MasterSecret[0]);
  WipeMemory(@PreMaster[0], SizeOf(PreMaster));
  Move(State.MasterSecret[0], Connection^.MasterSecret[0], Tls12MasterSecretLength);
  Move(State.Hello.Random[0], Connection^.ClientRandom[0], 32);
  Move(State.ServerRandom[0], Connection^.ServerRandom[0], 32);
  Connection^.HasMasterSecret := True;
  DeriveTls12Keys(Connection^.Suite, @State.MasterSecret[0], @State.Hello.Random[0], @State.ServerRandom[0], Keys);
  { The client's keys start with its change_cipher_spec. }
  SetTls12RecordProtection(Connection^.PendingReadProtection, Connection^.Suite, @Keys.ClientKey[0],
    @Keys.ClientIv[0], Keys.IvLength);
  SetTls12RecordProtection(Connection^.WriteProtection, Connection^.Suite, @Keys.ServerKey[0], @Keys.ServerIv[0],
    Keys.IvLength);
  { Not ours until we send change_cipher_spec. }
  Connection^.WriteProtection.Active := False;
  WipeMemory(@Keys, SizeOf(Keys));
end;

function ReceiveCertificateVerify(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  MessageType: Byte;
  Message: PByte;
  MessageLength: PtrUInt;
  Scheme: Word;
  Signature: TTlsByteRange;
  Reader: TTlsReader;
  Outcome: TSignatureCheck;
begin
  Result := ExpectMessage(Connection, HandshakeCertificateVerify, 0, MessageType, Message, MessageLength);
  if Result <> TlsErrorNone then
    Exit;
  InitializeReader(Reader, Message + 4, MessageLength - 4);
  if not ReadUInt16(Reader, Scheme) or not ReadVectorBytes(Reader, 2, Signature) or not ReaderAtEnd(Reader) then
    Exit(TlsErrorMalformedMessage);
  if State.Messages.Failed then
    Exit(TlsErrorOutOfMemory);
  Outcome := CheckHandshakeSignature(Connection^.ClientCertificates[0]^, Scheme, State.Messages.Data,
    State.Messages.Length, Signature.Data, Signature.Length, True);
  if Outcome <> SignatureValid then
    Exit(TlsErrorBadCertificateVerify);
  Take(State, Connection, Message, MessageLength);
end;

function ReceiveFinished(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  Hash: TDigestOutput;
  Expected: array[0..Tls12VerifyDataLength - 1] of Byte;
  MessageType: Byte;
  Message: PByte;
  MessageLength: PtrUInt;
begin
  TranscriptHash(Connection^.Transcript, Hash);
  ComputeTls12VerifyData(Connection^.Suite.Hash, @State.MasterSecret[0], True, @Hash[0], @Expected[0]);
  Result := ExpectMessage(Connection, HandshakeFinished, 0, MessageType, Message, MessageLength);
  if Result <> TlsErrorNone then
    Exit;
  if not Connection^.ReadProtection.Active then
    Exit(TlsErrorUnexpectedMessage);
  if (MessageLength - 4 <> Tls12VerifyDataLength) or
    not ConstantTimeEqual(@Expected[0], Message + 4, Tls12VerifyDataLength) then
    Exit(TlsErrorBadFinished);
  Take(State, Connection, Message, MessageLength);
  Result := EnsureNoBufferedHandshake(Connection);
end;

function SendFinished(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  Hash: TDigestOutput;
  Message: array[0..4 + Tls12VerifyDataLength - 1] of Byte;
begin
  Result := SendChangeCipherSpec(Connection);
  if Result <> TlsErrorNone then
    Exit;
  Connection^.WriteProtection.Active := True;
  TranscriptHash(Connection^.Transcript, Hash);
  Message[0] := HandshakeFinished;
  Message[1] := 0;
  Message[2] := 0;
  Message[3] := Tls12VerifyDataLength;
  ComputeTls12VerifyData(Connection^.Suite.Hash, @State.MasterSecret[0], False, @Hash[0], @Message[4]);
  Result := SendHandshakeMessage(Connection, @Message[0], SizeOf(Message));
end;

function RunServerSteps(Connection: PTlsConnection; var State: TServerState): LongInt;
var
  Suite, Group: Word;
  Requested: Boolean;
begin
  Result := ReceiveClientHello(Connection, State, Suite, Group);
  if Result <> TlsErrorNone then
    Exit;
  Result := SendServerHello(Connection, State, Suite);
  if Result = TlsErrorNone then
    Result := SendCertificate(Connection, State);
  if Result = TlsErrorNone then
    Result := SendKeyExchange(Connection, State, Group);
  Requested := Connection^.ServerOptions.RequestClientCertificate;
  if (Result = TlsErrorNone) and Requested then
    Result := SendCertificateRequest(Connection, State);
  if Result = TlsErrorNone then
    Result := SendServerHelloDone(Connection, State);
  if Result <> TlsErrorNone then
    Exit;
  if Requested then
  begin
    Result := ReceiveClientCertificate(Connection, State);
    if Result <> TlsErrorNone then
      Exit;
  end;
  Result := ReceiveClientKeyExchange(Connection, State);
  if Result <> TlsErrorNone then
    Exit;
  if Length(Connection^.ClientCertificates) > 0 then
  begin
    Result := ReceiveCertificateVerify(Connection, State);
    if Result <> TlsErrorNone then
      Exit;
  end;
  Result := ReceiveFinished(Connection, State);
  if Result <> TlsErrorNone then
    Exit;
  Result := SendFinished(Connection, State);
end;

function TlsServerHandshake(Connection: PTlsConnection): LongInt;
var
  State: TServerState;
begin
  if (Connection = nil) or not Connection^.IsServer then
    Exit(TlsErrorInvalidArgument);
  if Connection^.State <> ConnectionNew then
    Exit(TlsErrorInvalidArgument);
  Connection^.State := ConnectionHandshaking;
  State := Default(TServerState);
  InitializeBuilder(State.Messages);
  Result := RunServerSteps(Connection, State);
  WipeKeyShare(State.Share);
  FreeBuilder(State.Messages);
  WipeMemory(@State.MasterSecret[0], SizeOf(State.MasterSecret));
  if Result <> TlsErrorNone then
    Exit(FailConnection(Connection, Result));
  Connection^.State := ConnectionOpen;
end;

end.
