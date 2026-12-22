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

  Follows the behaviour of hostapd's integrated EAP server
  (src/eap_server: eap_server_peap.c, eap_server_ttls.c,
  eap_server_tls.c; Copyright (c) 2004-2019, Jouni Malinen <j@w1.fi>),
  used under its BSD licence: redistribution and use in source and
  binary forms, with or without modification, are permitted provided
  that the copyright notice, this list of conditions and the disclaimer
  are retained, and that the names of the copyright holders are not used
  to endorse derived products without permission. THIS SOFTWARE IS
  PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY
  EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
}

{
  An EAP server without RADIUS, as an access point with an integrated
  authentication server runs it (the simulated access points, wifisim):
  the identity request, then EAP-TLS (the client's certificate checked
  against a CA), EAP-PEAP version 0 with EAP-MSCHAPv2 and the result TLV,
  or EAP-TTLS with PAP or MS-CHAPv2, over libtls's TLS 1.2 server
  (Wpa.TlsTunnel). Users are identities with passwords. When EAP
  succeeds the MSK gives the PMK of the 4-way handshake.
}
unit Wpa.EapServer;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Tls.Connections,
  Wpa.Eap,
  Wpa.EapPeer,
  Wpa.TlsTunnel;

type
  TEapUser = record
    Identity: string;
    Password: string;
  end;

  TEapServerConfiguration = record
    Method: TEapMethod;
    Users: array of TEapUser;
    { The server's certificate and key; for EAP-TLS the client CA. }
    Tls: TTlsServerOptions;
  end;

  TPeapStep = (PeapIdentity, PeapChallenge, PeapSuccessSent, PeapResultSent);

  TEapServer = class
  private
    FConfiguration: TEapServerConfiguration;
    FIdentifier: Byte;
    FOuterIdentity: string;
    FInnerIdentity: string;
    FTunnel: TTlsTunnel;
    FFraming: TEapTlsFraming;
    FMsk: TBytes;
    FFailure: string;
    FPeapStep: TPeapStep;
    FChallenge: array[0..15] of Byte;
    FTtlsChallengeSent: Boolean;
    FTtlsWaitingAck: Boolean;
    function MethodType: Byte;
    function NextRequest(EapType: Byte; const Data: TBytes): TBytes;
    function SendFragment(Start: Boolean = False): TBytes;
    function Finish(Success: Boolean; const Why: string; out Packet: TBytes): TEapOutcome;
    function FindPassword(const Identity: string; out Password: string): Boolean;
    function HandleMethod(const Response: TEapPacket; out Packet: TBytes): TEapOutcome;
    function PeapPhase2(const Plain: TBytes; out Reply: TBytes): TEapOutcome;
    function TtlsPhase2(const Plain: TBytes; out Reply: TBytes): TEapOutcome;
    function PeapRequest(EapType: Byte; const Data: TBytes): TBytes;
    procedure DeriveMsk;
  public
    constructor Create(constref Configuration: TEapServerConfiguration);
    destructor Destroy; override;
    { The first request (identity). }
    function Start: TBytes;
    { A response from the peer: Packet gets what to send (a request,
      Success or Failure). }
    function HandlePacket(const Response: TBytes; out Packet: TBytes): TEapOutcome;
    property Msk: TBytes read FMsk;
    property Failure: string read FFailure;
    property Identity: string read FInnerIdentity;
  end;

implementation

uses
  Crypto.Random,
  Wpa.MsChapV2;

type
  PMsChapChallenge = ^TMsChapChallenge;

constructor TEapServer.Create(constref Configuration: TEapServerConfiguration);
begin
  inherited Create;
  FConfiguration := Configuration;
  RandomBytes(@FIdentifier, 1);
end;

destructor TEapServer.Destroy;
begin
  FTunnel.Free;
  inherited Destroy;
end;

function TEapServer.MethodType: Byte;
begin
  case FConfiguration.Method of
    EapMethodPeap: Result := EapTypePeap;
    EapMethodTtls: Result := EapTypeTtls;
  else
    Result := EapTypeTls;
  end;
end;

function TEapServer.NextRequest(EapType: Byte; const Data: TBytes): TBytes;
begin
  FIdentifier := Byte(FIdentifier + 1); { the identifier wraps modulo 256 }
  Result := BuildEapPacket(EapRequest, FIdentifier, EapType, Data);
end;

function TEapServer.SendFragment(Start: Boolean): TBytes;
begin
  Result := NextRequest(MethodType, NextTlsFragment(FFraming, 0, Start));
end;

function TEapServer.Start: TBytes;
begin
  Result := NextRequest(EapTypeIdentity, nil);
end;

function TEapServer.FindPassword(const Identity: string; out Password: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FConfiguration.Users) do
    if FConfiguration.Users[Index].Identity = Identity then
    begin
      Password := FConfiguration.Users[Index].Password;
      Exit(True);
    end;
  Password := '';
  Result := False;
end;

procedure TEapServer.DeriveMsk;
var
  Keys: TBytes;
begin
  if FConfiguration.Method = EapMethodTtls then
    Keys := FTunnel.ExportKeys('ttls keying material', 64)
  else
    Keys := FTunnel.ExportKeys('client EAP encryption', 128);
  FMsk := Copy(Keys, 0, 64);
end;

function TEapServer.Finish(Success: Boolean; const Why: string; out Packet: TBytes): TEapOutcome;
begin
  if Success then
  begin
    DeriveMsk;
    Packet := BuildEapSuccessOrFailure(EapSuccess, FIdentifier);
    Result := EapSucceeded;
  end
  else
  begin
    FFailure := Why;
    Packet := BuildEapSuccessOrFailure(EapFailure, FIdentifier);
    Result := EapFailed;
  end;
end;

function TEapServer.HandlePacket(const Response: TBytes; out Packet: TBytes): TEapOutcome;
var
  Received: TEapPacket;
begin
  Packet := nil;
  Result := EapContinue;
  if (Length(Response) = 0) or not ParseEapPacket(@Response[0], Length(Response), Received) or
    (Received.Code <> EapResponse) or (Received.Identifier <> FIdentifier) then
    Exit;
  case Received.EapType of
    EapTypeIdentity:
      begin
        FOuterIdentity := BytesText(Received.Data);
        FInnerIdentity := FOuterIdentity;
        FreeAndNil(FTunnel);
        FFraming := Default(TEapTlsFraming);
        FPeapStep := PeapIdentity;
        FTtlsChallengeSent := False;
        FTtlsWaitingAck := False;
        Packet := SendFragment(True);
      end;
    EapTypeNak:
      Result := Finish(False, 'the station does not do the method asked for', Packet);
  else
    if Received.EapType = MethodType then
      Result := HandleMethod(Received, Packet);
  end;
end;

function TEapServer.HandleMethod(const Response: TEapPacket; out Packet: TBytes): TEapOutcome;
var
  Flags: Byte;
  Bad, Whole: Boolean;
  Incoming, Plain, Reply: TBytes;
begin
  Result := EapContinue;
  Packet := nil;
  if Length(Response.Data) < 1 then
    Exit;
  { The peer acknowledges a fragment, or answers with nothing. }
  if Length(Response.Data) = 1 then
  begin
    if TlsDataPending(FFraming) then
    begin
      Packet := SendFragment;
      Exit;
    end;
    if (FTunnel <> nil) and (FTunnel.State = TunnelOpen) then
    begin
      case FConfiguration.Method of
        EapMethodTls:
          Exit(Finish(True, '', Packet));
        EapMethodPeap:
          if FPeapStep = PeapIdentity then
          begin
            { Phase 2 begins: the identity request inside the tunnel. }
            QueueTlsData(FFraming, FTunnel.Encrypt(PeapRequest(EapTypeIdentity, nil)));
            Packet := SendFragment;
            Exit;
          end;
        EapMethodTtls:
          if FTtlsWaitingAck then
            Exit(Finish(True, '', Packet));
      end;
    end;
    Exit(Finish(False, 'the station gave up', Packet));
  end;
  Whole := TakeTlsFragment(FFraming, Response.Data, Flags, Bad);
  if Bad then
    Exit(Finish(False, 'a malformed TLS message', Packet));
  if not Whole then
  begin
    Packet := SendFragment;
    Exit;
  end;
  Incoming := FFraming.Incoming;
  FFraming.Incoming := nil;
  FFraming.Expected := 0;
  if FTunnel = nil then
  begin
    FTunnel := TTlsTunnel.CreateServer(FConfiguration.Tls);
    if FTunnel.State = TunnelFailed then
      Exit(Finish(False, FTunnel.Error, Packet));
  end;
  if FTunnel.State in [TunnelNew, TunnelHandshaking] then
  begin
    QueueTlsData(FFraming, FTunnel.Push(Incoming));
    if FTunnel.State = TunnelFailed then
    begin
      FFailure := 'TLS failed: ' + FTunnel.Error;
      if TlsDataPending(FFraming) then
      begin
        { The alert goes; the failure follows its acknowledgement. }
        Packet := SendFragment;
        Exit;
      end;
      Exit(Finish(False, FFailure, Packet));
    end;
    Packet := SendFragment;
    Exit;
  end;
  if FTunnel.State <> TunnelOpen then
    Exit(Finish(False, FFailure, Packet));
  Plain := FTunnel.Decrypt(Incoming);
  case FConfiguration.Method of
    EapMethodPeap: Result := PeapPhase2(Plain, Reply);
    EapMethodTtls: Result := TtlsPhase2(Plain, Reply);
  else
    Result := EapContinue;
  end;
  if Result = EapSucceeded then
    Exit(Finish(True, '', Packet));
  if Result = EapFailed then
    Exit(Finish(False, FFailure, Packet));
  if Length(Reply) > 0 then
    QueueTlsData(FFraming, FTunnel.Encrypt(Reply));
  Packet := SendFragment;
end;

{ An inner request for PEAP version 0: without its header, except for
  the extensions (result TLV) packet. }
function TEapServer.PeapRequest(EapType: Byte; const Data: TBytes): TBytes;
var
  Whole: TBytes;
begin
  FIdentifier := Byte(FIdentifier + 1); { the identifier wraps modulo 256 }
  Whole := BuildEapPacket(EapRequest, FIdentifier, EapType, Data);
  if EapType = EapTypeExtensions then
    Result := Whole
  else
    Result := Copy(Whole, 4, Length(Whole) - 4);
  { The outer request carrying it takes the next identifier. }
  FIdentifier := Byte(FIdentifier - 1); { modulo 256 }
end;

function TEapServer.PeapPhase2(const Plain: TBytes; out Reply: TBytes): TEapOutcome;
var
  Inner: TEapPacket;
  Full: TBytes;
  Password, Expected: string;
  Peer: TMsChapChallenge;
  Response, Computed: TNtResponse;
  Name: string;
  Tlv: TBytes;
begin
  Result := EapContinue;
  Reply := nil;
  if Length(Plain) = 0 then
    Exit;
  { Version 0: a response without its header, or the result TLV whole. }
  if (Length(Plain) >= 5) and (Plain[0] = EapResponse) and (((Plain[2] shl 8) or Plain[3]) = Length(Plain)) and
    (Plain[4] = EapTypeExtensions) then
    Full := Plain
  else
  begin
    SetLength(Full, 4 + Length(Plain));
    Full[0] := EapResponse;
    Full[1] := Byte(FIdentifier + 1); { modulo 256 }
    Full[2] := Length(Full) shr 8;
    Full[3] := Length(Full) and $FF;
    Move(Plain[0], Full[4], Length(Plain));
  end;
  if not ParseEapPacket(@Full[0], Length(Full), Inner) then
    Exit;
  case Inner.EapType of
    EapTypeIdentity:
      begin
        FInnerIdentity := BytesText(Inner.Data);
        RandomBytes(@FChallenge[0], 16);
        FPeapStep := PeapChallenge;
        Reply := PeapRequest(EapTypeMsChapV2, BuildMsChapChallenge(Byte(FIdentifier + 1), TMsChapChallenge(FChallenge),
          'wifisim'));
      end;
    EapTypeMsChapV2:
      begin
        if (Length(Inner.Data) >= 1) and (Inner.Data[0] = MsChapSuccess) and (FPeapStep = PeapSuccessSent) then
        begin
          { MS-CHAPv2 succeeded: the result TLV. }
          FPeapStep := PeapResultSent;
          SetLength(Tlv, 6);
          Tlv[0] := $80;
          Tlv[1] := 3;
          Tlv[2] := 0;
          Tlv[3] := 2;
          Tlv[4] := 0;
          Tlv[5] := 1;
          Reply := PeapRequest(EapTypeExtensions, Tlv);
          Exit;
        end;
        if (FPeapStep <> PeapChallenge) or (Length(Inner.Data) < 4 + 50) or (Inner.Data[0] <> MsChapResponse) then
        begin
          FFailure := 'an unexpected MS-CHAPv2 message';
          Exit(EapFailed);
        end;
        Move(Inner.Data[5], Peer[0], 16);
        Move(Inner.Data[29], Response[0], 24);
        SetLength(Name, Length(Inner.Data) - 54);
        if Length(Name) > 0 then
          Move(Inner.Data[54], Name[1], Length(Name));
        if not FindPassword(FInnerIdentity, Password) then
        begin
          FFailure := Format('unknown user "%s"', [FInnerIdentity]);
          Exit(EapFailed);
        end;
        GenerateNtResponse(TMsChapChallenge(FChallenge), Peer, Name, Password, Computed);
        if CompareByte(Computed[0], Response[0], 24) <> 0 then
        begin
          FFailure := Format('wrong password for "%s"', [FInnerIdentity]);
          Exit(EapFailed);
        end;
        Expected := GenerateAuthenticatorResponse(Password, Response, Peer, TMsChapChallenge(FChallenge), Name);
        FPeapStep := PeapSuccessSent;
        Reply := PeapRequest(EapTypeMsChapV2, BuildMsChapSuccess(Inner.Data[1], Expected + ' M=OK'));
      end;
    EapTypeExtensions:
      if (FPeapStep = PeapResultSent) and (Length(Inner.Data) >= 6) and (Inner.Data[5] = 1) then
        Exit(EapSucceeded)
      else
      begin
        FFailure := 'the station reported a failure';
        Exit(EapFailed);
      end;
  else
    begin
      FFailure := 'the station does not do MS-CHAPv2';
      Exit(EapFailed);
    end;
  end;
end;

function TEapServer.TtlsPhase2(const Plain: TBytes; out Reply: TBytes): TEapOutcome;
var
  Avps: TAvpArray;
  Avp, Challenge, Answer: TAvp;
  Password, Given, Expected: string;
  Keys, Success: TBytes;
  Peer: TMsChapChallenge;
  Response, Computed: TNtResponse;
  Index: Integer;
begin
  Result := EapContinue;
  Reply := nil;
  if not ParseAvps(Plain, Avps) or not FindAvp(Avps, AvpUserName, 0, Avp) then
  begin
    FFailure := 'no user name in the tunnel';
    Exit(EapFailed);
  end;
  FInnerIdentity := BytesText(Avp.Data);
  if not FindPassword(FInnerIdentity, Password) then
  begin
    FFailure := Format('unknown user "%s"', [FInnerIdentity]);
    Exit(EapFailed);
  end;
  if FindAvp(Avps, AvpUserPassword, 0, Avp) then
  begin
    Given := BytesText(Avp.Data);
    { The padding zeros go. }
    Index := Pos(#0, Given);
    if Index > 0 then
      SetLength(Given, Index - 1);
    if Given <> Password then
    begin
      FFailure := Format('wrong password for "%s"', [FInnerIdentity]);
      Exit(EapFailed);
    end;
    Exit(EapSucceeded);
  end;
  if FindAvp(Avps, AvpMsChapChallenge, AvpMicrosoftVendor, Challenge) and
    FindAvp(Avps, AvpMsChap2Response, AvpMicrosoftVendor, Answer) and (Length(Challenge.Data) = 16) and
    (Length(Answer.Data) = 50) then
  begin
    Keys := FTunnel.ExportKeys('ttls challenge', 17);
    if (CompareByte(Keys[0], Challenge.Data[0], 16) <> 0) or (Answer.Data[0] <> Keys[16]) then
    begin
      FFailure := 'the MS-CHAPv2 challenge is not the tunnel''s';
      Exit(EapFailed);
    end;
    Move(Answer.Data[2], Peer[0], 16);
    Move(Answer.Data[26], Response[0], 24);
    GenerateNtResponse(PMsChapChallenge(@Keys[0])^, Peer, FInnerIdentity, Password, Computed);
    if CompareByte(Computed[0], Response[0], 24) <> 0 then
    begin
      FFailure := Format('wrong password for "%s"', [FInnerIdentity]);
      Exit(EapFailed);
    end;
    Expected := GenerateAuthenticatorResponse(Password, Response, Peer, PMsChapChallenge(@Keys[0])^,
      FInnerIdentity);
    SetLength(Success, 1);
    Success[0] := Keys[16];
    Success := Concat(Success, TextBytes(Expected));
    AddAvp(Reply, AvpMsChap2Success, AvpMicrosoftVendor, Success);
    FTtlsWaitingAck := True;
    Exit;
  end;
  FFailure := 'no credentials in the tunnel';
  Result := EapFailed;
end;

end.
