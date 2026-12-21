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

  Follows the behaviour of wpa_supplicant's src/eap_peer (eap_peap.c,
  eap_ttls.c, eap_tls.c; Copyright (c) 2004-2019, Jouni Malinen
  <j@w1.fi>), used under its BSD licence: redistribution and use in
  source and binary forms, with or without modification, are permitted
  provided that the copyright notice, this list of conditions and the
  disclaimer are retained, and that the names of the copyright holders
  are not used to endorse derived products without permission. THIS
  SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
  AND ANY EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
}

{
  The EAP peer of WPA2/WPA3-Enterprise: what the station answers the
  authenticator's EAP requests with, for EAP-TLS (RFC 5216), EAP-PEAP
  version 0 with EAP-MSCHAPv2 inside ([MS-PEAP], the result TLV) and
  EAP-TTLS (RFC 5281) with PAP or MS-CHAPv2 inside. The TLS runs over
  libtls (Wpa.TlsTunnel, TLS 1.2): the server's certificate checked
  against the profile's CA certificate and server name, the client's
  certificate and key for EAP-TLS. When EAP succeeds, Msk is the master
  session key whose first 32 (or 48) bytes are the PMK of the 4-way
  handshake.

  Identity: the outer identity of the tunnelled methods is the anonymous
  one when the profile has one; the real one goes inside the tunnel.
}
unit Wpa.EapPeer;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Tls.Connections,
  Wpa.Eap,
  Wpa.TlsTunnel;

type
  TEapMethod = (EapMethodPeap, EapMethodTtls, EapMethodTls);
  TEapPhase2 = (Phase2MsChapV2, Phase2Pap);
  TEapOutcome = (EapContinue, EapSucceeded, EapFailed);

  TEapPeerConfiguration = record
    Method: TEapMethod;
    Phase2: TEapPhase2;
    Identity: string;
    AnonymousIdentity: string;
    Password: string;
    { The server's certificate check (trust store, server name, time)
      and, for EAP-TLS, our certificate chain and key. }
    Tls: TTlsClientOptions;
  end;

  TEapPeer = class
  private
    FConfiguration: TEapPeerConfiguration;
    FTunnel: TTlsTunnel;
    FFraming: TEapTlsFraming;
    FMsk: TBytes;
    FFailure: string;
    FPhase2Done: Boolean;
    FTtlsSent: Boolean;
    FMsChapSucceeded: Boolean;
    FPeerChallenge: array[0..15] of Byte;
    FAuthenticatorChallenge: array[0..15] of Byte;
    FNtResponse: array[0..23] of Byte;
    function MethodType: Byte;
    function MethodVersion: Byte;
    function HandleMethod(const Request: TEapPacket; out Response: TBytes): TEapOutcome;
    function Phase2Peap(const Plain: TBytes; OuterIdentifier: Byte): TBytes;
    function Phase2Ttls(const Plain: TBytes): TBytes;
    function TtlsCredentials: TBytes;
    function InnerMsChapV2(const Data: TBytes; out Reply: TBytes): Boolean;
    function DeriveMsk: Boolean;
  public
    constructor Create(constref Configuration: TEapPeerConfiguration);
    destructor Destroy; override;
    { An EAP packet from the authenticator: Response gets our answer
      (empty for Success and Failure). }
    function HandlePacket(const Packet: TBytes; out Response: TBytes): TEapOutcome;
    property Msk: TBytes read FMsk;
    property Failure: string read FFailure;
  end;

function EapMethodName(Method: TEapMethod): string;

implementation

uses
  Crypto.Random,
  Wpa.MsChapV2;

function EapMethodName(Method: TEapMethod): string;
begin
  case Method of
    EapMethodPeap: Result := 'PEAP';
    EapMethodTtls: Result := 'TTLS';
  else
    Result := 'TLS';
  end;
end;

constructor TEapPeer.Create(constref Configuration: TEapPeerConfiguration);
begin
  inherited Create;
  FConfiguration := Configuration;
end;

destructor TEapPeer.Destroy;
begin
  FTunnel.Free;
  inherited Destroy;
end;

function TEapPeer.MethodType: Byte;
begin
  case FConfiguration.Method of
    EapMethodPeap: Result := EapTypePeap;
    EapMethodTtls: Result := EapTypeTtls;
  else
    Result := EapTypeTls;
  end;
end;

function TEapPeer.MethodVersion: Byte;
begin
  Result := 0;
end;

function TEapPeer.DeriveMsk: Boolean;
var
  Keys: TBytes;
begin
  if (FTunnel = nil) or (FTunnel.State <> TunnelOpen) then
    Exit(False);
  if FConfiguration.Method = EapMethodTtls then
    Keys := FTunnel.ExportKeys('ttls keying material', 64)
  else
    Keys := FTunnel.ExportKeys('client EAP encryption', 128);
  Result := Length(Keys) >= 64;
  if Result then
    FMsk := Copy(Keys, 0, 64);
end;

function TEapPeer.HandlePacket(const Packet: TBytes; out Response: TBytes): TEapOutcome;
var
  Request: TEapPacket;
  Identity: string;
  Nak: TBytes;
begin
  Response := nil;
  Result := EapContinue;
  if not ParseEapPacket(@Packet[0], Length(Packet), Request) then
    Exit;
  case Request.Code of
    EapSuccess:
      begin
        { Only once the method is through (a TLS tunnel open and, inside,
          the server proven). }
        if (FConfiguration.Method <> EapMethodTls) and not FPhase2Done and
          not ((FConfiguration.Method = EapMethodTtls) and (FConfiguration.Phase2 = Phase2Pap) and FTtlsSent) then
        begin
          FFailure := 'EAP success before the inner authentication finished';
          Exit(EapFailed);
        end;
        if not DeriveMsk then
        begin
          FFailure := 'EAP success before the TLS tunnel was up';
          Exit(EapFailed);
        end;
        Exit(EapSucceeded);
      end;
    EapFailure:
      begin
        if FFailure = '' then
        begin
          if (FTunnel <> nil) and (FTunnel.State = TunnelFailed) then
            FFailure := 'TLS failed: ' + FTunnel.Error
          else
            FFailure := 'the authentication server refused us (wrong identity, password or certificate?)';
        end;
        Exit(EapFailed);
      end;
    EapRequest: ;
  else
    Exit;
  end;
  case Request.EapType of
    EapTypeIdentity:
      begin
        Identity := FConfiguration.Identity;
        if (FConfiguration.Method <> EapMethodTls) and (FConfiguration.AnonymousIdentity <> '') then
          Identity := FConfiguration.AnonymousIdentity;
        Response := BuildEapPacket(EapResponse, Request.Identifier, EapTypeIdentity, TextBytes(Identity));
      end;
    EapTypeNotification:
      Response := BuildEapPacket(EapResponse, Request.Identifier, EapTypeNotification, nil);
  else
    if Request.EapType = MethodType then
      Result := HandleMethod(Request, Response)
    else
    begin
      { Another method: say which one we do. }
      SetLength(Nak, 1);
      Nak[0] := MethodType;
      Response := BuildEapPacket(EapResponse, Request.Identifier, EapTypeNak, Nak);
    end;
  end;
end;

function TEapPeer.HandleMethod(const Request: TEapPacket; out Response: TBytes): TEapOutcome;
var
  Flags: Byte;
  Bad, Whole: Boolean;
  Incoming, Output, Plain, Reply: TBytes;
begin
  Result := EapContinue;
  Response := nil;
  if Length(Request.Data) < 1 then
    Exit;
  Flags := Request.Data[0];
  if (Flags and EapTlsFlagStart) <> 0 then
  begin
    FreeAndNil(FTunnel);
    FFraming := Default(TEapTlsFraming);
    FPhase2Done := False;
    FTtlsSent := False;
    FMsChapSucceeded := False;
    FTunnel := TTlsTunnel.CreateClient(FConfiguration.Tls);
    if FTunnel.State = TunnelFailed then
    begin
      FFailure := FTunnel.Error;
      Exit(EapFailed);
    end;
    QueueTlsData(FFraming, FTunnel.Push(nil));
    Response := BuildEapPacket(EapResponse, Request.Identifier, MethodType, NextTlsFragment(FFraming, MethodVersion));
    Exit;
  end;
  if FTunnel = nil then
    Exit;
  { An acknowledgement of our fragment: the next one. }
  if (Length(Request.Data) = 1) and TlsDataPending(FFraming) then
  begin
    Response := BuildEapPacket(EapResponse, Request.Identifier, MethodType, NextTlsFragment(FFraming, MethodVersion));
    Exit;
  end;
  Whole := TakeTlsFragment(FFraming, Request.Data, Flags, Bad);
  if Bad then
  begin
    FFailure := 'a malformed TLS message from the server';
    Exit(EapFailed);
  end;
  if not Whole then
  begin
    Response := BuildEapPacket(EapResponse, Request.Identifier, MethodType, NextTlsFragment(FFraming, MethodVersion));
    Exit;
  end;
  Incoming := FFraming.Incoming;
  FFraming.Incoming := nil;
  FFraming.Expected := 0;
  if FTunnel.State = TunnelHandshaking then
  begin
    Output := FTunnel.Push(Incoming);
    QueueTlsData(FFraming, Output);
    if FTunnel.State = TunnelFailed then
    begin
      FFailure := 'TLS failed: ' + FTunnel.Error;
      { The alert goes out; the server ends it. }
      Response := BuildEapPacket(EapResponse, Request.Identifier, MethodType,
        NextTlsFragment(FFraming, MethodVersion));
      Exit(EapFailed);
    end;
    if (FTunnel.State = TunnelOpen) and (FConfiguration.Method = EapMethodTtls) and not FTtlsSent then
    begin
      QueueTlsData(FFraming, FTunnel.Encrypt(TtlsCredentials));
      FTtlsSent := True;
    end;
  end
  else if FTunnel.State = TunnelOpen then
  begin
    Plain := FTunnel.Decrypt(Incoming);
    Reply := nil;
    case FConfiguration.Method of
      EapMethodPeap: Reply := Phase2Peap(Plain, Request.Identifier);
      EapMethodTtls: Reply := Phase2Ttls(Plain);
    end;
    if FFailure <> '' then
      Exit(EapFailed);
    if Length(Reply) > 0 then
      QueueTlsData(FFraming, FTunnel.Encrypt(Reply));
  end;
  Response := BuildEapPacket(EapResponse, Request.Identifier, MethodType, NextTlsFragment(FFraming, MethodVersion));
end;

{ --- PEAP version 0: EAP inside the tunnel, without its header except
  for the extensions (result TLV) packets. ------------------------------ }

function TEapPeer.InnerMsChapV2(const Data: TBytes; out Reply: TBytes): Boolean;
var
  Identifier: Byte;
  Expected, Message: string;
  Challenge, Peer: TMsChapChallenge;
  Response: TNtResponse;
begin
  Result := True;
  Reply := nil;
  if Length(Data) < 1 then
    Exit(False);
  case Data[0] of
    MsChapChallenge:
      begin
        if Length(Data) < 21 then
          Exit(False);
        Identifier := Data[1];
        Move(Data[5], Challenge[0], 16);
        RandomBytes(@Peer[0], 16);
        GenerateNtResponse(Challenge, Peer, FConfiguration.Identity, FConfiguration.Password, Response);
        Move(Challenge[0], FAuthenticatorChallenge[0], 16);
        Move(Peer[0], FPeerChallenge[0], 16);
        Move(Response[0], FNtResponse[0], 24);
        Reply := BuildMsChapResponse(Identifier, Peer, Response, FConfiguration.Identity);
      end;
    MsChapSuccess:
      begin
        if Length(Data) < 4 then
          Exit(False);
        SetLength(Message, Length(Data) - 4);
        if Length(Message) > 0 then
          Move(Data[4], Message[1], Length(Message));
        Expected := GenerateAuthenticatorResponse(FConfiguration.Password, TNtResponse(FNtResponse),
          TMsChapChallenge(FPeerChallenge), TMsChapChallenge(FAuthenticatorChallenge), FConfiguration.Identity);
        { The server proves it knows the password too. }
        if Copy(Message, 1, Length(Expected)) <> Expected then
        begin
          FFailure := 'the authentication server''s MS-CHAPv2 response is wrong (not the real server?)';
          Exit(False);
        end;
        FMsChapSucceeded := True;
        Reply := BuildMsChapSuccess(0, '');
      end;
    MsChapFailure:
      begin
        FFailure := 'wrong user name or password (MS-CHAPv2 failure)';
        Exit(False);
      end;
  end;
end;

function ResultTlv(Success: Boolean): TBytes;
begin
  Result := nil;
  SetLength(Result, 6);
  Result[0] := $80;
  Result[1] := 3;
  Result[2] := 0;
  Result[3] := 2;
  Result[4] := 0;
  if Success then
    Result[5] := 1
  else
    Result[5] := 2;
end;

function TEapPeer.Phase2Peap(const Plain: TBytes; OuterIdentifier: Byte): TBytes;
var
  Full: TBytes;
  Inner: TEapPacket;
  Reply, Packet: TBytes;
  Total: Integer;
  IsFull: Boolean;
begin
  Result := nil;
  if Length(Plain) = 0 then
    Exit;
  { A whole EAP packet (an extensions request, or a server that sends
    the identity request whole), else type and data alone. }
  Total := 0;
  if Length(Plain) >= 4 then
    Total := (Plain[2] shl 8) or Plain[3];
  IsFull := (Length(Plain) >= 5) and (Plain[0] in [EapRequest, EapSuccess, EapFailure]) and (Total = Length(Plain)) and
    ((Plain[4] = EapTypeExtensions) or ((Total = 5) and (Plain[4] = EapTypeIdentity)));
  if IsFull then
    Full := Plain
  else
  begin
    SetLength(Full, 4 + Length(Plain));
    Full[0] := EapRequest;
    Full[1] := OuterIdentifier;
    Full[2] := Length(Full) shr 8;
    Full[3] := Length(Full) and $FF;
    Move(Plain[0], Full[4], Length(Plain));
  end;
  if not ParseEapPacket(@Full[0], Length(Full), Inner) then
    Exit;
  case Inner.EapType of
    EapTypeIdentity:
      Packet := BuildEapPacket(EapResponse, Inner.Identifier, EapTypeIdentity, TextBytes(FConfiguration.Identity));
    EapTypeMsChapV2:
      begin
        if not InnerMsChapV2(Inner.Data, Reply) then
        begin
          if FFailure = '' then
            FFailure := 'a malformed MS-CHAPv2 request';
          Exit;
        end;
        Packet := BuildEapPacket(EapResponse, Inner.Identifier, EapTypeMsChapV2, Reply);
      end;
    EapTypeExtensions:
      begin
        { The result TLV: success only after MS-CHAPv2 succeeded. }
        if (Length(Inner.Data) >= 6) and ((Inner.Data[1] and $3F) = 3) and (Inner.Data[5] = 1) and
          FMsChapSucceeded then
        begin
          FPhase2Done := True;
          Exit(BuildEapPacket(EapResponse, Inner.Identifier, EapTypeExtensions, ResultTlv(True)));
        end;
        FFailure := 'the authentication server reported a failure';
        Exit(BuildEapPacket(EapResponse, Inner.Identifier, EapTypeExtensions, ResultTlv(False)));
      end;
  else
    begin
      SetLength(Reply, 1);
      Reply[0] := EapTypeMsChapV2;
      Packet := BuildEapPacket(EapResponse, Inner.Identifier, EapTypeNak, Reply);
    end;
  end;
  { Version 0: the header goes. }
  Result := Copy(Packet, 4, Length(Packet) - 4);
end;

{ --- TTLS: attribute-value pairs in the tunnel. -------------------------- }

function TEapPeer.TtlsCredentials: TBytes;
var
  Password, Challenge, Response: TBytes;
  Padded: Integer;
  Peer: TMsChapChallenge;
  NtResponse: TNtResponse;
begin
  Result := nil;
  AddAvp(Result, AvpUserName, 0, TextBytes(FConfiguration.Identity));
  if FConfiguration.Phase2 = Phase2Pap then
  begin
    Password := TextBytes(FConfiguration.Password);
    { Padded with zeros to a multiple of 16 (RFC 5281 11.2.5). }
    Padded := ((Length(Password) + 15) div 16) * 16;
    if Padded = 0 then
      Padded := 16;
    SetLength(Password, Padded);
    AddAvp(Result, AvpUserPassword, 0, Password);
    Exit;
  end;
  { The challenge comes from the tunnel's keys (RFC 5281 11.2.4). }
  Challenge := FTunnel.ExportKeys('ttls challenge', 17);
  Move(Challenge[0], FAuthenticatorChallenge[0], 16);
  RandomBytes(@Peer[0], 16);
  GenerateNtResponse(TMsChapChallenge(FAuthenticatorChallenge), Peer, FConfiguration.Identity,
    FConfiguration.Password, NtResponse);
  Move(Peer[0], FPeerChallenge[0], 16);
  Move(NtResponse[0], FNtResponse[0], 24);
  AddAvp(Result, AvpMsChapChallenge, AvpMicrosoftVendor, Copy(Challenge, 0, 16));
  SetLength(Response, 50);
  FillChar(Response[0], 50, 0);
  Response[0] := Challenge[16];
  Move(Peer[0], Response[2], 16);
  Move(NtResponse[0], Response[26], 24);
  AddAvp(Result, AvpMsChap2Response, AvpMicrosoftVendor, Response);
end;

function TEapPeer.Phase2Ttls(const Plain: TBytes): TBytes;
var
  Avps: TAvpArray;
  Avp: TAvp;
  Expected, Message: string;
begin
  Result := nil;
  if Length(Plain) = 0 then
    Exit;
  if not ParseAvps(Plain, Avps) then
    Exit;
  if FindAvp(Avps, AvpMsChap2Success, AvpMicrosoftVendor, Avp) and (Length(Avp.Data) > 1) then
  begin
    Message := BytesText(Copy(Avp.Data, 1, Length(Avp.Data) - 1));
    Expected := GenerateAuthenticatorResponse(FConfiguration.Password, TNtResponse(FNtResponse),
      TMsChapChallenge(FPeerChallenge), TMsChapChallenge(FAuthenticatorChallenge), FConfiguration.Identity);
    if Copy(Message, 1, Length(Expected)) <> Expected then
      FFailure := 'the authentication server''s MS-CHAPv2 response is wrong (not the real server?)'
    else
      FPhase2Done := True;
  end;
end;

end.
