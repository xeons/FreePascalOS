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
  wifisim: simulated Wi-Fi access points on the simulated radio (boot
  option simradio), for testing the wireless stack in QEMU.

    wifisim "ssid=Home,security=wpa2,password=correct horse,channel=6,signal=-50" [more access points ...]

  Each argument is an access point: ssid=, security= (open, owe, wpa2,
  wpa3, transition), password=, channel= (2.4 GHz 1-13, 5 GHz 36-165),
  signal= (dBm as the station hears it), hidden=1, h2e=0 (SAE by hunting
  and pecking only), subnet= (the 192.168.N.0/24 behind it; the same
  SSID shares one). It sends beacons, answers probes, authentication
  (open system and SAE), association (OWE's Diffie-Hellman too), runs
  the access point's side of the 4-way handshake with libwireless, and
  routes for the station: ARP, ping and DHCP for 192.168.N.1, and IPv6
  (WifiSim.Ipv6Router: router advertisements of 2001:db8:0:N::/64,
  neighbour discovery, ping and a TCP echo service on port 7).

  While it runs, lines written to /tmp/wifisim.control are carried out
  (the file is then removed): "signal N DBM", "remove N", "deauth N".
  It prints what happens ("wifisim: ap 0 ... 4-way handshake done") for
  the tests to wait for.
}
program wifisim;

{$mode objfpc}
{$H+}
{$pointermath on}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Time,
  Sys.Wireless,
  Crypto.Random,
  Crypto.EllipticCurves,
  Wpa.Keys,
  Wpa.Curve,
  Wpa.RsnElements,
  Wpa.Handshake,
  Wpa.Sae,
  Wpa.Owe,
  Wpa.Bip,
  Wpa.Eap,
  Wpa.EapPeer,
  Wpa.EapServer,
  Tls.Connections,
  Tls.TrustStore,
  Tls.Pem,
  Tls.PrivateKeys,
  DateUtils,
  Wpa.FastTransition,
  WifiSim.Ipv6Router,
  WifiSim.Network;

const
  ControlPath = '/tmp/wifisim.control';
  RouterMacBase: TBytes6 = ($02, $00, $00, $00, $99, $00);
  BeaconMilliseconds = 100;
  BroadcastMac: TMacAddress = ($FF, $FF, $FF, $FF, $FF, $FF);

type
  PMacAddress = ^TMacAddress;
  TSecurity = (ApOpen, ApOwe, ApWpa2, ApWpa3, ApTransition, ApWpa3Ext, ApWpa2Enterprise, ApWpa3Enterprise,
    ApWpa3Enterprise192);

  TAccessPoint = record
    Number: Integer;
    Ssid: string;
    Security: TSecurity;
    Password: string;
    Channel: Integer;
    Frequency: LongWord;
    Signal: LongInt;
    Hidden: Boolean;
    HashToElement: Boolean;
    Bssid: TMacAddress;
    Router: TRouter;
    Rsn: array[0..63] of Byte;
    RsnLength: Integer;
    Gtk: array[0..31] of Byte;
    PairwiseCipher: LongWord;
    GroupCipher: LongWord;
    { WPA2/WPA3-Enterprise: the integrated EAP server (eap=peap|ttls|tls,
      user=NAME:PASSWORD, certs=FOLDER with radius.pem, radius.key and
      ca.pem). }
    EapMethod: TEapMethod;
    EapUser: string;
    EapPassword: string;
    CertificateFolder: string;
    EapServer: TEapServer;
    { Fast BSS transition (ft=1, mdid=N): the mobility domain this access
      point belongs to and its R0KH-ID; for the station, whether it uses
      FT, its key hierarchy and, during an FT authentication, the PTK the
      reassociation must prove. }
    Ft: Boolean;
    MobilityDomain: Word;
    R0khId: string;
    StationFt: Boolean;
    FtKeys: TFtKeys;
    FtPending: Boolean;
    FtSNonce: TNonce;
    FtANonce: TNonce;
    FtPtk: TPtk;
    { The XXKey of the initial association: the PSK, SAE's PMK or the
      MSK's second half. }
    FtXXKey: array[0..31] of Byte;
    Igtk: array[0..31] of Byte;
    { BIP's cipher (bip=cmac128|cmac256|gmac128|gmac256) and beacon
      protection (beaconprot=1: beacons signed with the BIGTK, key 6). }
    BipCipher: LongWord;
    BeaconProtection: Boolean;
    Bigtk: array[0..31] of Byte;
    IgtkIpn: QWord;
    BigtkIpn: QWord;
    Active: Boolean;
    { The station (one at a time). }
    Station: TMacAddress;
    Associated: Boolean;
    Akm: LongWord;
    Pmk: array[0..63] of Byte;
    PmkLength: Integer;
    { The SAE groups taken (groups=19,20,21) and whether a commit must
      bring an anti-clogging token first (anticlog=1). }
    SaeGroups: set of Byte;
    AntiClogging: Boolean;
    TokenSecret: array[0..31] of Byte;
    Sae: TSaeSession;
    SaeDone: Boolean;
    { PMKSA caching: the last SAE's PMK and PMKID, taken again when the
      station offers that PMKID after open system authentication. }
    CachedPmk: array[0..63] of Byte;
    CachedPmkLength: Integer;
    CachedPmkid: TPmkid;
    HasCachedPmk: Boolean;
    StationRsn: array[0..127] of Byte;
    StationRsnLength: Integer;
    Handshake: TAccessPointHandshake;
    HandshakeRunning: Boolean;
    Sequence: Word;
    { The station said it does beacon protection (extended capability
      84) and got the BIGTK. }
    StationBeaconProtection: Boolean;
    { Data goes with a CCMP header (the packet numbers the station's
      802.11 layer checks) once the keys are in. }
    KeysInstalled: Boolean;
    PairwisePn: QWord;
    GroupPn: QWord;
    { The last protected data frame sent, for "replay N". }
    LastProtected: array[0..1599] of Byte;
    LastProtectedLength: Integer;
  end;

type
  { The mobility domain's key holders: the PMK-R0s of initial
    associations, which the other access points (R1KHs) of the domain
    take (as the R0KH-R1KH protocol would carry them). }
  TR0Entry = record
    MobilityDomain: Word;
    Station: TMacAddress;
    Name: TPmkName;
    PmkR0: array[0..31] of Byte;
    R0khId: string;
  end;

var
  R0Store: array of TR0Entry;
  Points: array of TAccessPoint;
  Buffer: array[0..2399] of Byte;
  Reply: array[0..2399] of Byte;

procedure Say(const Text: string);
begin
  WriteLn('wifisim: ', Text);
  Flush(Output);
end;

procedure PutWord(Bytes: PByte; Value: Word);
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := Value shr 8;
end;

function ReadWord(Bytes: PByte): Word;
begin
  Result := Bytes[0] or (Bytes[1] shl 8);
end;

procedure Transmit(var Point: TAccessPoint; Frame: PByte; Length: Integer);
begin
  WirelessRequest(WirelessSimulatorTransmit, 0, Frame, Length, Point.Number);
end;

function Header(var Point: TAccessPoint; Frame: PByte; Subtype: Byte; const Destination: TMacAddress): Integer;
begin
  Frame[0] := Subtype;
  Frame[1] := 0;
  PutWord(Frame + 2, 0);
  Move(Destination[0], Frame[4], 6);
  Move(Point.Bssid[0], Frame[10], 6);
  Move(Point.Bssid[0], Frame[16], 6);
  PutWord(Frame + 22, (Point.Sequence and $FFF) shl 4);
  Inc(Point.Sequence);
  Result := 24;
end;

function PutElement(Output: PByte; Identifier: Byte; const Bytes: array of Byte): Integer;
begin
  Output[0] := Identifier;
  Output[1] := Length(Bytes);
  if Length(Bytes) > 0 then
    Move(Bytes[0], Output[2], Length(Bytes));
  Result := 2 + Length(Bytes);
end;

{ The elements after the fixed fields of a beacon or probe response. }
function BeaconElements(var Point: TAccessPoint; Output: PByte; ShowSsid: Boolean): Integer;
const
  Rates24: array[0..7] of Byte = ($82, $84, $8B, $96, $0C, $12, $18, $24);
  Rates5: array[0..7] of Byte = ($8C, $12, $98, $24, $B0, $48, $60, $6C);
  Ht: array[0..25] of Byte = ($EF, $01, $1B, $FF, $FF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
  Wmm: array[0..23] of Byte = ($00, $50, $F2, $02, $01, $01, $00, $00, $03, $A4, $00, $00, $27, $A4, $00, $00,
    $42, $43, $5E, $00, $62, $32, $2F, $00);
var
  Position: Integer;
begin
  Position := 0;
  Output[0] := 0;
  if ShowSsid then
  begin
    Output[1] := Length(Point.Ssid);
    Move(Point.Ssid[1], Output[2], Length(Point.Ssid));
  end
  else
    Output[1] := 0;
  Inc(Position, 2 + Output[1]);
  if Point.Frequency < 3000 then
    Inc(Position, PutElement(Output + Position, 1, Rates24))
  else
    Inc(Position, PutElement(Output + Position, 1, Rates5));
  Inc(Position, PutElement(Output + Position, 3, [Point.Channel]));
  Inc(Position, PutElement(Output + Position, 5, [0, 1, 0, 0]));
  Inc(Position, PutElement(Output + Position, 7, [Ord('U'), Ord('S'), Ord(' '), 1, 11, 30]));
  if Point.RsnLength > 0 then
  begin
    Move(Point.Rsn[0], Output[Position], Point.RsnLength);
    Inc(Position, Point.RsnLength);
  end;
  if (Point.Security in [ApWpa3, ApTransition, ApWpa3Ext]) and Point.HashToElement then
    Inc(Position, BuildRsnExtension(True, Output + Position));
  Inc(Position, PutElement(Output + Position, 45, Ht));
  Inc(Position, PutElement(Output + Position, 61, [Point.Channel, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0]));
  if Point.Ft then
    Inc(Position, PutElement(Output + Position, ElementMobilityDomain, [Point.MobilityDomain and $FF,
      Point.MobilityDomain shr 8, 0]));
  if Point.BeaconProtection then
    Inc(Position, PutElement(Output + Position, 127, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, $10]));
  Inc(Position, PutElement(Output + Position, 221, Wmm));
  Result := Position;
end;

procedure SendBeaconLike(var Point: TAccessPoint; Subtype: Byte; const Destination: TMacAddress; ShowSsid: Boolean);
var
  Length: Integer;
begin
  Length := Header(Point, @Buffer[0], Subtype, Destination);
  FillChar(Buffer[Length], 8, 0);
  PutWord(@Buffer[Length + 8], 100);
  if Point.Security = ApOpen then
    PutWord(@Buffer[Length + 10], $0401)
  else
    PutWord(@Buffer[Length + 10], $0411);
  Inc(Length, 12);
  Inc(Length, BeaconElements(Point, @Buffer[Length], ShowSsid));
  if (Subtype = $80) and Point.BeaconProtection then
  begin
    Inc(Point.BigtkIpn);
    Length := SignManagementFrame(Point.BipCipher, @Point.Bigtk[0], 6, Point.BigtkIpn, @Buffer[0], Length);
  end;
  Transmit(Point, @Buffer[0], Length);
end;

procedure SetUp(var Point: TAccessPoint);
var
  Akms: array of LongWord;
  Capabilities: Word;
begin
  Point.Bssid[0] := $02;
  Point.Bssid[1] := $00;
  Point.Bssid[2] := $00;
  Point.Bssid[3] := $00;
  Point.Bssid[4] := $00;
  Point.Bssid[5] := $10 + Point.Number;
  if Point.Channel <= 14 then
    Point.Frequency := 2407 + Point.Channel * 5
  else
    Point.Frequency := 5000 + Point.Channel * 5;
  Point.Router.Address := RouterMacBase;
  Point.Router.Address[5] := Point.Router.Subnet;
  StartIpv6Router(Point.Router.Ipv6, TMac6(Point.Router.Address), Point.Router.Subnet);
  RandomBytes(@Point.Gtk[0], 32);
  Point.PairwiseCipher := CipherCcmp128;
  Point.GroupCipher := CipherCcmp128;
  RandomBytes(@Point.Igtk[0], 32);
  RandomBytes(@Point.Bigtk[0], 32);
  Point.RsnLength := 0;
  Capabilities := 0;
  case Point.Security of
    ApOwe: Akms := [AkmOwe];
    ApWpa2: Akms := [AkmPsk];
    ApWpa3: Akms := [AkmSae];
    ApTransition: Akms := [AkmPsk, AkmSae];
    ApWpa3Ext: Akms := [AkmSaeExt];
    ApWpa2Enterprise: Akms := [Akm8021X];
    ApWpa3Enterprise: Akms := [Akm8021XSha256];
    ApWpa3Enterprise192:
      begin
        Akms := [Akm8021XSuiteB192];
        Point.PairwiseCipher := CipherGcmp256;
        Point.GroupCipher := CipherGcmp256;
        Point.BipCipher := CipherBipGmac256;
      end;
  else
    Akms := nil;
  end;
  if Point.Security in [ApOwe, ApWpa3, ApWpa3Ext, ApWpa3Enterprise, ApWpa3Enterprise192] then
    Capabilities := RsnCapabilityMfpCapable or RsnCapabilityMfpRequired
  else if Point.Security = ApTransition then
    Capabilities := RsnCapabilityMfpCapable;
  if Akms <> nil then
    Point.RsnLength := BuildAccessPointRsnElement(Point.GroupCipher, Point.PairwiseCipher, Akms, Capabilities, @Point.Rsn[0],
      Point.BipCipher);
  if Point.Ft and (Akms <> nil) then
  begin
    case Point.Security of
      ApWpa2: Akms := [AkmPsk, AkmFtPsk];
      ApWpa3: Akms := [AkmSae, AkmFtSae];
      ApWpa2Enterprise: Akms := [Akm8021X, AkmFt8021X];
    end;
    Point.RsnLength := BuildAccessPointRsnElement(Point.GroupCipher, Point.PairwiseCipher, Akms, Capabilities,
      @Point.Rsn[0], Point.BipCipher);
  end;
  Point.R0khId := Format('r0kh-%d', [Point.Number]);
  { Beacon protection needs management frame protection. }
  Point.BeaconProtection := Point.BeaconProtection and ((Capabilities and RsnCapabilityMfpCapable) <> 0);
  Point.Active := True;
end;

procedure SendAuthentication(var Point: TAccessPoint; Algorithm, Transaction, Status: Word; Body: PByte;
  BodyLength: Integer);
var
  Length: Integer;
begin
  Length := Header(Point, @Buffer[0], $B0, Point.Station);
  PutWord(@Buffer[24], Algorithm);
  PutWord(@Buffer[26], Transaction);
  PutWord(@Buffer[28], Status);
  Length := 30;
  if BodyLength > 0 then
    Move(Body^, Buffer[30], BodyLength);
  Transmit(Point, @Buffer[0], Length + BodyLength);
end;

procedure SetApKey(var Point: TAccessPoint; Kind: LongWord; Key: PByte; Length: Integer);
var
  Record_: TAbiWirelessKey;
begin
  FillChar(Record_, SizeOf(Record_), 0);
  Record_.Kind := Kind;
  if Kind = WirelessKeyGroup then
    Record_.Cipher := Point.GroupCipher
  else
    Record_.Cipher := Point.PairwiseCipher;
  Record_.KeyLength := Length;
  if Kind = WirelessKeyGroup then
    Record_.KeyIndex := 1;
  if Length > 0 then
    Move(Key^, Record_.Key[0], Length);
  Move(Point.Station[0], Record_.Address[0], 6);
  WirelessRequest(WirelessSimulatorSetKey, 0, @Record_, SizeOf(Record_), Point.Number);
end;

procedure ForgetStation(var Point: TAccessPoint);
begin
  Point.KeysInstalled := False;
  Point.Associated := False;
  Point.HandshakeRunning := False;
  Point.SaeDone := False;
  SetApKey(Point, WirelessKeyPairwise, nil, 0);
  SetApKey(Point, WirelessKeyGroup, nil, 0);
end;

{ Data frames from the access point: from DS, SNAP, plain data. }
{ The 8-byte CCMP header: PN0 PN1, reserved, key ID with Extended IV,
  PN2-PN5. }
procedure PutCcmpHeader(Output: PByte; PacketNumber: QWord; KeyIndex: Integer);
begin
  Output[0] := Byte(PacketNumber);
  Output[1] := Byte(PacketNumber shr 8);
  Output[2] := 0;
  Output[3] := $20 or (KeyIndex shl 6);
  Output[4] := Byte(PacketNumber shr 16);
  Output[5] := Byte(PacketNumber shr 24);
  Output[6] := Byte(PacketNumber shr 32);
  Output[7] := Byte(PacketNumber shr 40);
end;

procedure SendData(var Point: TAccessPoint; Ethernet: PByte; Length: Integer);
var
  Frame: array[0..1599] of Byte;
  Position: Integer;
begin
  Frame[0] := $08;
  Frame[1] := $02;
  PutWord(@Frame[2], 0);
  Move(Ethernet[0], Frame[4], 6);
  Move(Point.Bssid[0], Frame[10], 6);
  Move(Ethernet[6], Frame[16], 6);
  PutWord(@Frame[22], (Point.Sequence and $FFF) shl 4);
  Inc(Point.Sequence);
  Position := 24;
  if Point.KeysInstalled then
  begin
    Frame[1] := Frame[1] or $40;
    if (Ethernet[0] and 1) <> 0 then
    begin
      Inc(Point.GroupPn);
      PutCcmpHeader(@Frame[24], Point.GroupPn, 1);
    end
    else
    begin
      Inc(Point.PairwisePn);
      PutCcmpHeader(@Frame[24], Point.PairwisePn, 0);
    end;
    Inc(Position, 8);
  end;
  Frame[Position] := $AA;
  Frame[Position + 1] := $AA;
  Frame[Position + 2] := 3;
  Frame[Position + 3] := 0;
  Frame[Position + 4] := 0;
  Frame[Position + 5] := 0;
  Move(Ethernet[12], Frame[Position + 6], Length - 12);
  Transmit(Point, @Frame[0], Position + 6 + Length - 12);
  if Point.KeysInstalled then
  begin
    Point.LastProtectedLength := Position + 6 + Length - 12;
    Move(Frame[0], Point.LastProtected[0], Point.LastProtectedLength);
  end;
end;

procedure SendEapol(var Point: TAccessPoint; Eapol: PByte; Length: Integer);
var
  Ethernet: array[0..1513] of Byte;
begin
  Move(Point.Station[0], Ethernet[0], 6);
  Move(Point.Bssid[0], Ethernet[6], 6);
  Ethernet[12] := $88;
  Ethernet[13] := $8E;
  Move(Eapol^, Ethernet[14], Length);
  SendData(Point, @Ethernet[0], Length + 14);
end;

function FtRsn(var Point: TAccessPoint; const Name: TPmkName): TBytes;
var
  Request: TRsnRequest;
  Output: array[0..127] of Byte;
  Count: Integer;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.GroupCipher := Point.GroupCipher;
  Request.PairwiseCipher := Point.PairwiseCipher;
  Request.Akm := Point.Akm;
  if Point.Security in [ApWpa3, ApWpa3Enterprise, ApWpa3Enterprise192] then
  begin
    Request.Capabilities := RsnCapabilityMfpCapable or RsnCapabilityMfpRequired;
    Request.GroupManagementCipher := Point.BipCipher;
  end;
  Request.HasPmkid := True;
  Move(Name[0], Request.Pmkid[0], 16);
  Count := BuildRsnElement(Request, @Output[0]);
  Result := nil;
  SetLength(Result, Count);
  Move(Output[0], Result[0], Count);
end;

function MobilityDomainBytes(var Point: TAccessPoint): TBytes;
begin
  Result := BuildMobilityDomainElement(Point.MobilityDomain, 0);
end;

function InitialFtElement(var Point: TAccessPoint): TBytes;
var
  Element: TFtElement;
begin
  Element := Default(TFtElement);
  Element.R0khId := Point.R0khId;
  Element.R1khId := Point.Bssid;
  Element.HasR1khId := True;
  Result := BuildFtElement(Element, 0);
end;

{ The initial mobility domain association's handshake: PMK-R0 kept for
  the domain, PMK-R1 for us; message 3 brings RSNE with PMKR1Name, MDE,
  FTE and a timeout interval. }
procedure PrepareFtHandshake(var Point: TAccessPoint; var Configuration: THandshakeConfiguration; XXKey: PByte);
var
  Entry: TR0Entry;
  Rsne, Mde, Fte: TBytes;
  Position: Integer;
  Timeout: array[0..6] of Byte = (ElementTimeoutInterval, 5, 2, $10, $27, 0, 0);
begin
  DerivePmkR0(XXKey, PByte(PChar(Point.Ssid)), System.Length(Point.Ssid), Point.MobilityDomain, Point.R0khId,
    Point.Station, Point.FtKeys);
  DerivePmkR1(Point.FtKeys, Point.Bssid, Point.Station);
  Entry := Default(TR0Entry);
  Entry.MobilityDomain := Point.MobilityDomain;
  Entry.Station := Point.Station;
  Entry.Name := Point.FtKeys.PmkR0Name;
  Move(Point.FtKeys.PmkR0[0], Entry.PmkR0[0], 32);
  Entry.R0khId := Point.R0khId;
  SetLength(R0Store, System.Length(R0Store) + 1);
  R0Store[High(R0Store)] := Entry;
  Configuration.Ft := True;
  Configuration.FtKeys := Point.FtKeys;
  { Message 3 repeats the beacon's RSNE (the station compares them
    without the PMKID list). }
  Mde := MobilityDomainBytes(Point);
  Fte := InitialFtElement(Point);
  Position := 0;
  Move(Mde[0], Configuration.AccessPointFtData[Position], System.Length(Mde));
  Inc(Position, System.Length(Mde));
  Move(Fte[0], Configuration.AccessPointFtData[Position], System.Length(Fte));
  Inc(Position, System.Length(Fte));
  Move(Timeout[0], Configuration.AccessPointFtData[Position], SizeOf(Timeout));
  Inc(Position, SizeOf(Timeout));
  Configuration.AccessPointFtDataLength := Position;
end;

{ FT authentication from a station of the mobility domain: its PMK-R0
  (by PMKR0Name) gives PMK-R1 for us and, with both nonces, the PTK. }
procedure HandleFtAuthentication(var Point: TAccessPoint; Frame: PByte; Length: Integer);
var
  Elements: PByte;
  ElementsLength, Index, Found: Integer;
  RsnElement, FteElement: PByte;
  Parsed: TRsnElement;
  Fte, Reply: TFtElement;
  Body: TBytes;
begin
  Elements := Frame + 30;
  ElementsLength := Length - 30;
  RsnElement := FindElement(Elements, ElementsLength, 48);
  FteElement := FindElement(Elements, ElementsLength, ElementFastTransition);
  Found := -1;
  if (RsnElement <> nil) and (FteElement <> nil) and ParseFtElement(FteElement, FteElement[1] + 2, Fte) then
  begin
    Parsed := ParseRsnElement(RsnElement, RsnElement[1] + 2);
    if Parsed.PmkidCount > 0 then
      for Index := 0 to High(R0Store) do
        if (R0Store[Index].MobilityDomain = Point.MobilityDomain) and
          (CompareByte(R0Store[Index].Station[0], Point.Station[0], 6) = 0) and
          (CompareByte(R0Store[Index].Name[0], Parsed.FirstPmkid[0], 16) = 0) then
          Found := Index;
  end;
  ForgetStation(Point);
  if not Point.Ft or (Found < 0) then
  begin
    SendAuthentication(Point, AuthenticationFastTransition, 2, 53, nil, 0);
    Say(Format('ap %d: FT authentication refused (no PMK-R0 known)', [Point.Number]));
    Exit;
  end;
  Point.Akm := AkmFtPsk;
  if (Parsed.KeyManagement and (1 shl AkmFtSae)) <> 0 then
    Point.Akm := AkmFtSae
  else if (Parsed.KeyManagement and (1 shl AkmFt8021X)) <> 0 then
    Point.Akm := AkmFt8021X;
  Point.FtKeys := Default(TFtKeys);
  Move(R0Store[Found].PmkR0[0], Point.FtKeys.PmkR0[0], 32);
  Point.FtKeys.PmkR0Name := R0Store[Found].Name;
  DerivePmkR1(Point.FtKeys, Point.Bssid, Point.Station);
  Point.FtSNonce := Fte.SNonce;
  RandomBytes(@Point.FtANonce[0], 32);
  DeriveFtPtk(Point.FtKeys, Point.PairwiseCipher, Point.FtSNonce, Point.FtANonce, Point.Bssid, Point.Station,
    Point.FtPtk);
  Reply := Default(TFtElement);
  Reply.ANonce := Point.FtANonce;
  Reply.SNonce := Point.FtSNonce;
  Reply.R1khId := Point.Bssid;
  Reply.HasR1khId := True;
  Reply.R0khId := R0Store[Found].R0khId;
  Body := Concat(FtRsn(Point, Point.FtKeys.PmkR0Name), MobilityDomainBytes(Point), BuildFtElement(Reply, 0));
  SendAuthentication(Point, AuthenticationFastTransition, 2, 0, @Body[0], System.Length(Body));
  Point.FtPending := True;
  Point.StationFt := True;
  Say(Format('ap %d: FT authentication of %s (PMK-R0 of %s)', [Point.Number, BssidText(Point.Station),
    R0Store[Found].R0khId]));
end;

{ The reassociation of a fast transition: the station's FTE MIC
  (transaction 5) checked; ours (6) with the GTK and IGTK wrapped; the
  keys in at once. }
procedure FinishFastTransition(var Point: TAccessPoint; Elements: PByte; ElementsLength: Integer);
var
  RsnElement, MdeElement, FteElement: PByte;
  Fte, Reply: TFtElement;
  Rsne, Mde, FteBytes, ReplyRsne, ReplyMde, ReplyFte: TBytes;
  Mic: array[0..15] of Byte;
  Rsc: array[0..7] of Byte;
  Ipn: array[0..5] of Byte;
  Position: Integer;
  Status: Word;
begin
  Point.FtPending := False;
  Status := 0;
  RsnElement := FindElement(Elements, ElementsLength, 48);
  MdeElement := FindElement(Elements, ElementsLength, ElementMobilityDomain);
  FteElement := FindElement(Elements, ElementsLength, ElementFastTransition);
  if (RsnElement = nil) or (MdeElement = nil) or (FteElement = nil) or
    not ParseFtElement(FteElement, FteElement[1] + 2, Fte) then
    Status := 55
  else
  begin
    SetLength(Rsne, RsnElement[1] + 2);
    Move(RsnElement^, Rsne[0], System.Length(Rsne));
    SetLength(Mde, MdeElement[1] + 2);
    Move(MdeElement^, Mde[0], System.Length(Mde));
    SetLength(FteBytes, FteElement[1] + 2);
    Move(FteElement^, FteBytes[0], System.Length(FteBytes));
    ComputeFtMic(Point.FtPtk, Point.Station, Point.Bssid, 5, Rsne, Mde, FteBytes, nil, @Mic[0]);
    if CompareByte(Mic[0], Fte.Mic[0], 16) <> 0 then
      Status := 55;
  end;
  Position := Header(Point, @Buffer[0], $30, Point.Station);
  PutWord(@Buffer[24], $0411);
  PutWord(@Buffer[26], Status);
  PutWord(@Buffer[28], $C001);
  Position := 30;
  Inc(Position, PutElement(@Buffer[Position], 1, [$82, $84, $8B, $96, $0C, $12, $18, $24]));
  if Status = 0 then
  begin
    ReplyRsne := FtRsn(Point, Point.FtKeys.PmkR1Name);
    ReplyMde := MobilityDomainBytes(Point);
    Reply := Default(TFtElement);
    Reply.ANonce := Point.FtANonce;
    Reply.SNonce := Point.FtSNonce;
    Reply.R1khId := Point.Bssid;
    Reply.HasR1khId := True;
    Reply.R0khId := Fte.R0khId;
    FillChar(Rsc, SizeOf(Rsc), 0);
    Reply.Gtk := WrapFtGtk(Point.FtPtk, 1, @Point.Gtk[0], CipherKeyLength(Point.GroupCipher), @Rsc[0]);
    if Point.Security in [ApWpa3, ApWpa3Enterprise] then
    begin
      FillChar(Ipn, SizeOf(Ipn), 0);
      Reply.Igtk := WrapFtIgtk(Point.FtPtk, 4, @Ipn[0], @Point.Igtk[0], ManagementCipherKeyLength(Point.BipCipher));
    end;
    ReplyFte := BuildFtElement(Reply, 3);
    ComputeFtMic(Point.FtPtk, Point.Station, Point.Bssid, 6, ReplyRsne, ReplyMde, ReplyFte, nil, @Mic[0]);
    Move(Mic[0], ReplyFte[4], 16);
    Move(ReplyRsne[0], Buffer[Position], System.Length(ReplyRsne));
    Inc(Position, System.Length(ReplyRsne));
    Move(ReplyMde[0], Buffer[Position], System.Length(ReplyMde));
    Inc(Position, System.Length(ReplyMde));
    Move(ReplyFte[0], Buffer[Position], System.Length(ReplyFte));
    Inc(Position, System.Length(ReplyFte));
  end;
  Transmit(Point, @Buffer[0], Position);
  if Status <> 0 then
  begin
    Say(Format('ap %d: fast transition refused (bad FTE MIC)', [Point.Number]));
    Exit;
  end;
  Point.Associated := True;
  SetApKey(Point, WirelessKeyPairwise, @Point.FtPtk.Tk[0], Point.FtPtk.TkLength);
  SetApKey(Point, WirelessKeyGroup, @Point.Gtk[0], CipherKeyLength(Point.GroupCipher));
  Point.KeysInstalled := True;
  Point.PairwisePn := 0;
  Say(Format('ap %d: fast transition of %s done (%s), no 4-way handshake', [Point.Number, BssidText(Point.Station),
    KeyManagementName(Point.Akm)]));
end;

procedure StartHandshake(var Point: TAccessPoint);
var
  Configuration: THandshakeConfiguration;
  Actions: THandshakeActions;
begin
  FillChar(Configuration, SizeOf(Configuration), 0);
  Configuration.Akm := Point.Akm;
  Configuration.PairwiseCipher := Point.PairwiseCipher;
  Configuration.GroupCipher := Point.GroupCipher;
  Configuration.PmkLength := Point.PmkLength;
  Configuration.GroupManagementCipher := Point.BipCipher;
  Move(Point.Pmk[0], Configuration.Pmk[0], Point.PmkLength);
  Configuration.AuthenticatorAddress := Point.Bssid;
  Configuration.SupplicantAddress := Point.Station;
  Configuration.StationRsnLength := Point.StationRsnLength;
  Move(Point.StationRsn[0], Configuration.StationRsn[0], Point.StationRsnLength);
  Configuration.AccessPointRsnLength := Point.RsnLength;
  Move(Point.Rsn[0], Configuration.AccessPointRsn[0], Point.RsnLength);
  if Point.StationFt then
    PrepareFtHandshake(Point, Configuration, Point.FtXXKey);
  if Point.Akm in [AkmSae, AkmSaeExt, AkmFtSae, AkmOwe, Akm8021XSha256, Akm8021XSuiteB192] then
    BeginAccessPointHandshake(Point.Handshake, Configuration, 1, @Point.Gtk[0], CipherKeyLength(Point.GroupCipher),
      @Point.Igtk[0])
  else
    BeginAccessPointHandshake(Point.Handshake, Configuration, 1, @Point.Gtk[0], CipherKeyLength(Point.GroupCipher),
      nil);
  if Point.BeaconProtection and Point.StationBeaconProtection then
    SetAccessPointBeaconKey(Point.Handshake, @Point.Bigtk[0]);
  StartAccessPointHandshake(Point.Handshake, Actions);
  Point.HandshakeRunning := True;
  SendEapol(Point, @Actions.Reply[0], Actions.ReplyLength);
end;

procedure HandleSae(var Point: TAccessPoint; Frame: PByte; Length: Integer);
var
  Transaction, Status, Group: Word;
  Body: array[0..SaeMaximumCommitBytes - 1] of Byte;
  Pt: TSaePt;
  Token: array[0..31] of Byte;
  ExpectedToken: Integer;
begin
  Transaction := ReadWord(Frame + 26);
  Status := ReadWord(Frame + 28);
  if Transaction = 1 then
  begin
    if Length < 32 then
      Exit;
    ForgetStation(Point);
    Group := ReadWord(Frame + 30);
    if not SaeGroupSupported(Group) or not (Byte(Group) in Point.SaeGroups) then
    begin
      PutWord(@Body[0], Group);
      SendAuthentication(Point, 3, 1, SaeStatusUnsupportedGroup, @Body[0], 2);
      Say(Format('ap %d: SAE group %d refused', [Point.Number, Group]));
      Exit;
    end;
    BeginSae(Point.Sae, Group);
    if Status = SaeStatusHashToElement then
    begin
      DeriveSaePt(Group, PByte(PChar(Point.Ssid)), System.Length(Point.Ssid), Point.Password, '', Pt);
      DeriveSaePweFromPt(Point.Sae, Pt, Point.Bssid, Point.Station);
    end
    else
      DeriveSaePweHuntAndPeck(Point.Sae, Point.Bssid, Point.Station, Point.Password);
    MakeSaeCommit(Point.Sae);
    ExpectedToken := 0;
    if Point.AntiClogging then
    begin
      ComputeAntiCloggingToken(@Point.TokenSecret[0], 32, Point.Station, @Token[0]);
      ExpectedToken := 32;
    end;
    if ParseSaeCommit(Point.Sae, Frame + 30, Length - 30, ExpectedToken) <> 0 then
    begin
      SendAuthentication(Point, 3, 1, 1, nil, 0);
      Say(Format('ap %d: SAE commit refused', [Point.Number]));
      Exit;
    end;
    if Point.AntiClogging and ((Point.Sae.PeerTokenLength <> 32) or
      (CompareByte(Point.Sae.PeerToken[0], Token[0], 32) <> 0)) then
    begin
      SendAuthentication(Point, 3, 1, SaeStatusAntiCloggingToken, @Body[0],
        WriteSaeTokenRequest(Group, Status = SaeStatusHashToElement, @Token[0], 32, @Body[0]));
      Say(Format('ap %d: SAE anti-clogging token asked for', [Point.Number]));
      Exit;
    end;
    if Point.AntiClogging then
      Say(Format('ap %d: SAE anti-clogging token checked', [Point.Number]));
    { SAE-EXT-KEY when the station's commit names AKM 24. }
    Point.Sae.ExtendedKey := Point.Sae.PeerAkmSuite = AkmSaeExt;
    if not ProcessSaeCommit(Point.Sae) then
    begin
      SendAuthentication(Point, 3, 1, 1, nil, 0);
      Say(Format('ap %d: SAE commit refused', [Point.Number]));
      Exit;
    end;
    SendAuthentication(Point, 3, 1, Status, @Body[0], WriteSaeCommit(Point.Sae, @Body[0]));
    Say(Format('ap %d: SAE commit (%s)', [Point.Number, BoolToStr(Status = SaeStatusHashToElement, 'hash to element',
      'hunting and pecking')]));
    if Group <> SaeGroup19 then
      Say(Format('ap %d: SAE group %d taken', [Point.Number, Group]));
    if Point.Sae.ExtendedKey then
      Say(Format('ap %d: SAE-EXT-KEY, PMK of %d bytes', [Point.Number, Point.Sae.PmkLength]));
  end
  else if Transaction = 2 then
  begin
    if not CheckSaeConfirm(Point.Sae, Frame + 30, Length - 30) then
    begin
      SendAuthentication(Point, 3, 2, 15, nil, 0);
      Say(Format('ap %d: SAE confirm does not match: wrong password', [Point.Number]));
      Exit;
    end;
    SendAuthentication(Point, 3, 2, 0, @Body[0], WriteSaeConfirm(Point.Sae, @Body[0]));
    Move(Point.Sae.Pmk[0], Point.Pmk[0], Point.Sae.PmkLength);
    Point.PmkLength := Point.Sae.PmkLength;
    Point.SaeDone := True;
    Move(Point.Sae.Pmk[0], Point.CachedPmk[0], Point.Sae.PmkLength);
    Point.CachedPmkLength := Point.Sae.PmkLength;
    Point.CachedPmkid := Point.Sae.Pmkid;
    Point.HasCachedPmk := True;
    Say(Format('ap %d: SAE done', [Point.Number]));
  end;
end;

procedure StartEap(var Point: TAccessPoint); forward;

procedure HandleAssociation(var Point: TAccessPoint; Frame: PByte; Length: Integer; Reassociation: Boolean);
var
  Elements: PByte;
  ElementsLength: Integer;
  Rsn, Owe: PByte;
  Parsed: TRsnElement;
  Position: Integer;
  OweKeys: TOweKeyPair;
  PeerX: TElementBytes;
  Pmkid: TPmkid;
  Status: Word;
  FtResponse: TBytes;
begin
  Elements := Frame + 28;
  if Reassociation then
    Inc(Elements, 6);
  ElementsLength := Length - (Elements - Frame);
  Status := 0;
  Point.StationRsnLength := 0;
  Rsn := FindElement(Elements, ElementsLength, 48);
  Point.Akm := 0;
  if Point.Security <> ApOpen then
  begin
    if Rsn = nil then
      Status := 43
    else
    begin
      Parsed := ParseRsnElement(Rsn, Rsn[1] + 2);
      if (Parsed.KeyManagement and ((1 shl AkmFtPsk) or (1 shl AkmFtSae) or (1 shl AkmFt8021X))) <> 0 then
      begin
        if (Parsed.KeyManagement and (1 shl AkmFtSae)) <> 0 then
          Point.Akm := AkmFtSae
        else if (Parsed.KeyManagement and (1 shl AkmFt8021X)) <> 0 then
          Point.Akm := AkmFt8021X
        else
          Point.Akm := AkmFtPsk;
      end
      else if (Parsed.KeyManagement and (1 shl Akm8021XSuiteB192)) <> 0 then
        Point.Akm := Akm8021XSuiteB192
      else if (Parsed.KeyManagement and (1 shl Akm8021XSha256)) <> 0 then
        Point.Akm := Akm8021XSha256
      else if (Parsed.KeyManagement and (1 shl Akm8021X)) <> 0 then
        Point.Akm := Akm8021X
      else if (Parsed.KeyManagement and (1 shl AkmSaeExt)) <> 0 then
        Point.Akm := AkmSaeExt
      else if (Parsed.KeyManagement and (1 shl AkmSae)) <> 0 then
        Point.Akm := AkmSae
      else if (Parsed.KeyManagement and (1 shl AkmOwe)) <> 0 then
        Point.Akm := AkmOwe
      else
        Point.Akm := AkmPsk;
      { The station's RSN element (and extension) as message 2 has it. }
      Point.StationRsnLength := Rsn[1] + 2;
      Move(Rsn^, Point.StationRsn[0], Point.StationRsnLength);
      Rsn := FindElement(Elements, ElementsLength, 244);
      if Rsn <> nil then
      begin
        Move(Rsn^, Point.StationRsn[Point.StationRsnLength], Rsn[1] + 2);
        Inc(Point.StationRsnLength, Rsn[1] + 2);
      end;
      if Reassociation and Point.FtPending then
      begin
        { The end of a fast transition: checked below. }
      end
      else if (Point.Akm in [AkmSae, AkmSaeExt, AkmFtSae]) and not Point.SaeDone then
        if Point.HasCachedPmk and (Parsed.PmkidCount > 0) and
          (CompareByte(Parsed.FirstPmkid[0], Point.CachedPmkid[0], 16) = 0) then
        begin
          Move(Point.CachedPmk[0], Point.Pmk[0], Point.CachedPmkLength);
          Point.PmkLength := Point.CachedPmkLength;
          Point.SaeDone := True;
          Say(Format('ap %d: PMKSA cached, SAE skipped', [Point.Number]));
        end
        else
          Status := 53;
      Rsn := FindElement(Elements, ElementsLength, 127);
      Point.StationBeaconProtection := (Rsn <> nil) and (Rsn[1] >= 11) and ((Rsn[2 + 10] and $10) <> 0);
    end;
  end;
  if Reassociation and Point.FtPending and (Status = 0) then
  begin
    FinishFastTransition(Point, Elements, ElementsLength);
    Exit;
  end;
  Point.StationFt := IsFtAkm(Point.Akm);
  Position := Header(Point, @Buffer[0], $10 + Ord(Reassociation) * $20, Point.Station);
  PutWord(@Buffer[24], $0411);
  PutWord(@Buffer[26], Status);
  PutWord(@Buffer[28], $C001);
  Position := 30;
  Inc(Position, PutElement(@Buffer[Position], 1, [$82, $84, $8B, $96, $0C, $12, $18, $24]));
  if (Status = 0) and (Point.Akm = AkmOwe) then
  begin
    Owe := FindElement(Elements, ElementsLength, 255, 32);
    GenerateOweKeyPair(OweKeys);
    if not ParseOweDhElement(Owe, PeerX) or not DeriveOwePmk(OweKeys, @PeerX[0], False, PPmk(@Point.Pmk[0])^, Pmkid) then
      PutWord(@Buffer[26], 77)
    else
    begin
      Inc(Position, BuildOweDhElement(OweKeys, @Buffer[Position]));
      Point.PmkLength := 32;
    end;
  end;
  { FT's initial association: the MDE and an FTE naming our R0KH-ID and
    R1KH-ID. }
  if (Status = 0) and Point.StationFt then
  begin
    Inc(Position, PutElement(@Buffer[Position], ElementMobilityDomain, [Point.MobilityDomain and $FF,
      Point.MobilityDomain shr 8, 0]));
    FtResponse := InitialFtElement(Point);
    Move(FtResponse[0], Buffer[Position], System.Length(FtResponse));
    Inc(Position, System.Length(FtResponse));
  end;
  Transmit(Point, @Buffer[0], Position);
  if ReadWord(@Buffer[26]) <> 0 then
  begin
    Say(Format('ap %d: association refused, status %d', [Point.Number, ReadWord(@Buffer[26])]));
    Exit;
  end;
  Point.Associated := True;
  Say(Format('ap %d: %s %s (%s)', [Point.Number, BoolToStr(Reassociation, 'reassociated', 'associated'),
    BssidText(Point.Station), KeyManagementName(Point.Akm)]));
  if Point.Akm in [AkmPsk, AkmFtPsk] then
  begin
    PmkFromPassphrase(Point.Password, PByte(PChar(Point.Ssid)), System.Length(Point.Ssid), PPmk(@Point.Pmk[0])^);
    Point.PmkLength := 32;
  end;
  Move(Point.Pmk[0], Point.FtXXKey[0], 32);
  if Point.Akm in [Akm8021X, Akm8021XSha256, Akm8021XSuiteB192, AkmFt8021X] then
    StartEap(Point)
  else if Point.Akm <> 0 then
    StartHandshake(Point);
end;

procedure SendEapPacket(var Point: TAccessPoint; const Packet: TBytes);
var
  Frame: TBytes;
begin
  Frame := BuildEapolFrame(EapolPacket, Packet);
  SendEapol(Point, @Frame[0], System.Length(Frame));
end;

function ReadFileText(const Path: string): string;
var
  Lines: TStringList;
begin
  Result := '';
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
      Result := Lines.Text;
    except
      Say('cannot read ' + Path);
    end;
  finally
    Lines.Free;
  end;
end;

{ The integrated EAP server: a new conversation for the station. }
procedure StartEap(var Point: TAccessPoint);
var
  Configuration: TEapServerConfiguration;
  Scanner: TPemScanner;
  Der: TBytes;
  Trust: PTlsTrustStore;
begin
  FreeAndNil(Point.EapServer);
  Configuration := Default(TEapServerConfiguration);
  Configuration.Method := Point.EapMethod;
  SetLength(Configuration.Users, 1);
  Configuration.Users[0].Identity := Point.EapUser;
  Configuration.Users[0].Password := Point.EapPassword;
  BeginPemScan(Scanner, ReadFileText(Point.CertificateFolder + '/radius.pem'));
  while NextPemCertificate(Scanner, Der) do
  begin
    SetLength(Configuration.Tls.CertificateChain, System.Length(Configuration.Tls.CertificateChain) + 1);
    Configuration.Tls.CertificateChain[High(Configuration.Tls.CertificateChain)] := Der;
  end;
  ReadPemPrivateKey(ReadFileText(Point.CertificateFolder + '/radius.key'), Configuration.Tls.PrivateKey);
  Configuration.Tls.VerificationTime := CurrentTime;
  if Point.EapMethod = EapMethodTls then
  begin
    Trust := CreateTrustStore;
    AddPemCertificates(Trust, ReadFileText(Point.CertificateFolder + '/ca.pem'));
    Configuration.Tls.RequestClientCertificate := True;
    Configuration.Tls.RequireClientCertificate := True;
    Configuration.Tls.ClientTrustStore := Trust;
  end;
  Point.EapServer := TEapServer.Create(Configuration);
  SendEapPacket(Point, Point.EapServer.Start);
  Say(Format('ap %d: EAP-%s begins with %s', [Point.Number, EapMethodName(Point.EapMethod),
    BssidText(Point.Station)]));
end;

procedure HandleEap(var Point: TAccessPoint; Eapol: PByte; Length: Integer);
var
  Packet, Reply: TBytes;
  Outcome: TEapOutcome;
begin
  if Eapol[1] = EapolStart then
  begin
    if not Point.HandshakeRunning then
      StartEap(Point);
    Exit;
  end;
  if (Point.EapServer = nil) or not TakeEapFromEapol(Eapol, Length, Packet) then
    Exit;
  Outcome := Point.EapServer.HandlePacket(Packet, Reply);
  if System.Length(Reply) > 0 then
    SendEapPacket(Point, Reply);
  case Outcome of
    EapSucceeded:
      begin
        Say(Format('ap %d: EAP-%s succeeded for "%s"', [Point.Number, EapMethodName(Point.EapMethod),
          Point.EapServer.Identity]));
        if Point.Akm = Akm8021XSuiteB192 then
          Point.PmkLength := 48
        else
          Point.PmkLength := 32;
        Move(Point.EapServer.Msk[0], Point.Pmk[0], Point.PmkLength);
        Move(Point.EapServer.Msk[32], Point.FtXXKey[0], 32);
        FreeAndNil(Point.EapServer);
        StartHandshake(Point);
      end;
    EapFailed:
      begin
        Say(Format('ap %d: EAP-%s failed: %s', [Point.Number, EapMethodName(Point.EapMethod),
          Point.EapServer.Failure]));
        FreeAndNil(Point.EapServer);
      end;
  end;
end;

procedure HandleData(var Point: TAccessPoint; Frame: PByte; Length: Integer);
var
  Answers: TFrameList;
  Answer: TFrame;
  Event: string;
  HeaderLength: Integer;
  Payload: PByte;
  Actions: THandshakeActions;
  Ethernet: array[0..1513] of Byte;
  ReplyLength: Integer;
begin
  if not Point.Associated then
    Exit;
  HeaderLength := 24;
  if (Frame[0] and $80) <> 0 then
    Inc(HeaderLength, 2);
  Payload := Frame + HeaderLength;
  if (Length - HeaderLength < 8) or (Payload[0] <> $AA) then
    Exit;
  if (Payload[6] = $88) and (Payload[7] = $8E) then
  begin
    { EAP packets and EAPOL-Start (802.1X) go to the EAP server. }
    if (Length - HeaderLength - 8 >= 4) and (Payload[8 + 1] in [EapolPacket, EapolStart]) then
    begin
      HandleEap(Point, Payload + 8, Length - HeaderLength - 8);
      Exit;
    end;
    if not Point.HandshakeRunning then
      Exit;
    HandleAccessPointFrame(Point.Handshake, Payload + 8, Length - HeaderLength - 8, Actions);
    if Actions.Failure <> '' then
    begin
      Say(Format('ap %d: EAPOL: %s', [Point.Number, Actions.Failure]));
      Exit;
    end;
    if Actions.ReplyLength > 0 then
      SendEapol(Point, @Actions.Reply[0], Actions.ReplyLength);
    if Actions.Completed then
    begin
      SetApKey(Point, WirelessKeyPairwise, @Point.Handshake.Ptk.Tk[0], Point.Handshake.Ptk.TkLength);
      SetApKey(Point, WirelessKeyGroup, @Point.Gtk[0], CipherKeyLength(Point.GroupCipher));
      Point.HandshakeRunning := False;
      Point.KeysInstalled := True;
      Point.PairwisePn := 0;
      Say(Format('ap %d: 4-way handshake done with %s', [Point.Number, BssidText(Point.Station)]));
      if Point.Handshake.HasBeaconGroup then
        Say(Format('ap %d: beacon protection key sent', [Point.Number]));
    end;
    Exit;
  end;
  { An Ethernet frame for the router: destination (address 3), source
    (address 2), then the EtherType and payload. }
  Move(Frame[16], Ethernet[0], 6);
  Move(Frame[10], Ethernet[6], 6);
  Move(Payload[6], Ethernet[12], Length - HeaderLength - 6);
  if (Payload[6] = $86) and (Payload[7] = $DD) then
  begin
    Answers := nil;
    AnswerIpv6(Point.Router.Ipv6, @Ethernet[0], 12 + Length - HeaderLength - 6, Answers);
    for Answer in Answers do
      SendData(Point, @Answer[0], System.Length(Answer));
    for Event in Point.Router.Ipv6.Events do
      Say(Format('ap %d: %s', [Point.Number, Event]));
    Point.Router.Ipv6.Events := nil;
    Exit;
  end;
  AnswerEthernet(Point.Router, @Ethernet[0], 12 + Length - HeaderLength - 6, @Reply[0], ReplyLength);
  if ReplyLength > 0 then
  begin
    SendData(Point, @Reply[0], ReplyLength);
    if (Reply[23] = 17) and (Reply[36] = 0) and (Reply[37] = 67) then
      Say(Format('ap %d: DHCP answered (192.168.%d.100)', [Point.Number, Point.Router.Subnet]));
    if Reply[23] = 1 then
      Say(Format('ap %d: ping answered', [Point.Number]));
  end;
end;

procedure HandleFrame(var Point: TAccessPoint; Frame: PByte; Length: Integer);
var
  Kind: Byte;
  Ssid: PByte;
  Matches: Boolean;
begin
  if not Point.Active or (Length < 24) then
    Exit;
  Kind := Frame[0] and $FC;
  if Kind <> $40 then
    Move(Frame[10], Point.Station[0], 6);
  case Kind of
    $40:
      begin
        Ssid := FindElement(Frame + 24, Length - 24, 0);
        if Ssid = nil then
          Exit;
        Matches := (Ssid[1] = System.Length(Point.Ssid)) and (CompareByte(Ssid[2], Point.Ssid[1], Ssid[1]) = 0);
        if ((Ssid[1] = 0) and not Point.Hidden) or Matches then
          SendBeaconLike(Point, $50, PMacAddress(Frame + 10)^, True);
      end;
    $B0:
      case ReadWord(Frame + 24) of
        0:
          begin
            { A new authentication starts the station afresh: its old
              keys go (a station that roamed away and comes back). }
            { (WPA3 too: open system with a cached PMKSA, else the
              association is refused with status 53.) }
            ForgetStation(Point);
            SendAuthentication(Point, 0, 2, 0, nil, 0);
          end;
        AuthenticationFastTransition:
          HandleFtAuthentication(Point, Frame, Length);
        3:
          if Point.Security in [ApWpa3, ApTransition, ApWpa3Ext] then
            HandleSae(Point, Frame, Length)
          else
            SendAuthentication(Point, 3, 2, 13, nil, 0);
      end;
    $00: HandleAssociation(Point, Frame, Length, False);
    $20: HandleAssociation(Point, Frame, Length, True);
    $A0, $C0:
      begin
        Say(Format('ap %d: the station left (reason %d)', [Point.Number, ReadWord(Frame + 24)]));
        ForgetStation(Point);
      end;
    $08, $88: HandleData(Point, Frame, Length);
  end;
end;

procedure Deauthenticate(var Point: TAccessPoint);
var
  Length: Integer;
begin
  Length := Header(Point, @Buffer[0], $C0, Point.Station);
  PutWord(@Buffer[24], 3);
  Transmit(Point, @Buffer[0], Length + 2);
  ForgetStation(Point);
end;

{ A broadcast deauthentication with an MME: signed with the IGTK (the
  station leaves), or with a damaged MIC (it must stay). }
procedure BroadcastDeauthentication(var Point: TAccessPoint; Forged: Boolean);
var
  Length: Integer;
begin
  Length := Header(Point, @Buffer[0], $C0, BroadcastMac);
  PutWord(@Buffer[24], 3);
  Inc(Point.IgtkIpn);
  Length := SignManagementFrame(Point.BipCipher, @Point.Igtk[0], 4, Point.IgtkIpn, @Buffer[0], Length + 2);
  if Forged then
    Buffer[Length - 1] := Buffer[Length - 1] xor $5A;
  Transmit(Point, @Buffer[0], Length);
end;

{ A beacon whose MME does not check (an attacker's). }
procedure ForgedBeacon(var Point: TAccessPoint);
var
  Length: Integer;
begin
  Length := Header(Point, @Buffer[0], $80, BroadcastMac);
  FillChar(Buffer[Length], 8, 0);
  PutWord(@Buffer[Length + 8], 100);
  PutWord(@Buffer[Length + 10], $0411);
  Inc(Length, 12);
  Inc(Length, BeaconElements(Point, @Buffer[Length], True));
  Length := SignManagementFrame(Point.BipCipher, @Point.Igtk[0], 6, Point.BigtkIpn + 1000, @Buffer[0], Length);
  Transmit(Point, @Buffer[0], Length);
end;

procedure ReadControl;
var
  Lines: TStringList;
  Words: TStringArray;
  Index, Number: Integer;
begin
  if not FileExists(ControlPath) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(ControlPath);
    except
      Exit;
    end;
    DeleteFile(ControlPath);
    for Index := 0 to Lines.Count - 1 do
    begin
      Words := Lines[Index].Split([' ']);
      if System.Length(Words) < 2 then
        Continue;
      Number := StrToIntDef(Words[1], -1);
      { "regulatory RADIO XX": the simulated radio's firmware names a
        country. }
      if (Words[0] = 'regulatory') and (System.Length(Words) >= 3) and (System.Length(Words[2]) = 2) then
      begin
        WirelessRequest(WirelessSimulatorRegulatoryHint, 0, @Words[2][1], 2, Number);
        Say(Format('radio %d: the firmware says the country is %s', [Number, Words[2]]));
        Continue;
      end;
      if (Number < 0) or (Number > High(Points)) then
        Continue;
      if (Words[0] = 'signal') and (System.Length(Words) >= 3) then
      begin
        Points[Number].Signal := StrToIntDef(Words[2], -60);
        WirelessRequest(WirelessSimulatorSetSignal, 0, nil, Points[Number].Signal + 256, Number);
        Say(Format('ap %d: signal %d dBm', [Number, Points[Number].Signal]));
      end
      else if Words[0] = 'remove' then
      begin
        Points[Number].Active := False;
        WirelessRequest(WirelessSimulatorRemoveAccessPoint, 0, nil, 0, Number);
        Say(Format('ap %d: removed', [Number]));
      end
      else if Words[0] = 'deauth' then
      begin
        Deauthenticate(Points[Number]);
        Say(Format('ap %d: deauthenticated the station', [Number]));
      end
      else if Words[0] = 'unprotected-deauth' then
      begin
        { Sent without protection and without forgetting the station. }
        Header(Points[Number], @Buffer[0], $C0, Points[Number].Station);
        PutWord(@Buffer[24], 3);
        Transmit(Points[Number], @Buffer[0], 26);
        Say(Format('ap %d: sent an unprotected deauthentication', [Number]));
      end
      else if Words[0] = 'forged-broadcast-deauth' then
      begin
        BroadcastDeauthentication(Points[Number], True);
        Say(Format('ap %d: sent a broadcast deauthentication with a bad MIC', [Number]));
      end
      else if Words[0] = 'broadcast-deauth' then
      begin
        BroadcastDeauthentication(Points[Number], False);
        ForgetStation(Points[Number]);
        Say(Format('ap %d: sent a protected broadcast deauthentication', [Number]));
      end
      else if Words[0] = 'forged-beacon' then
      begin
        ForgedBeacon(Points[Number]);
        Say(Format('ap %d: sent a forged beacon', [Number]));
      end
      else if Words[0] = 'replay' then
      begin
        if Points[Number].LastProtectedLength > 0 then
          Transmit(Points[Number], @Points[Number].LastProtected[0], Points[Number].LastProtectedLength);
        Say(Format('ap %d: replayed its last protected data frame', [Number]));
      end;
    end;
  finally
    Lines.Free;
  end;
end;

procedure ParseAccessPoint(const Text: string; Number: Integer; out Point: TAccessPoint);
var
  Group: string;
  Pairs: TStringArray;
  Index, Equals: Integer;
  Name, Value: string;
begin
  Point := Default(TAccessPoint);
  Point.Number := Number;
  Point.Ssid := 'FreePascalOS';
  Point.Password := '';
  Point.Security := ApOpen;
  Point.Channel := 6;
  Point.Signal := -50;
  Point.HashToElement := True;
  Point.Router.Subnet := 77;
  Point.BipCipher := CipherBipCmac128;
  Point.SaeGroups := [SaeGroup19, SaeGroup20, SaeGroup21];
  Point.CertificateFolder := '/etc/wifisim';
  Point.MobilityDomain := $A1B2;
  Point.EapMethod := EapMethodPeap;
  Point.PmkLength := 32;
  RandomBytes(@Point.TokenSecret[0], 32);
  Pairs := Text.Split([',']);
  for Index := 0 to High(Pairs) do
  begin
    Equals := Pos('=', Pairs[Index]);
    if Equals = 0 then
      Continue;
    Name := Copy(Pairs[Index], 1, Equals - 1);
    Value := Copy(Pairs[Index], Equals + 1, MaxInt);
    if Name = 'ssid' then
      Point.Ssid := Value
    else if Name = 'password' then
      Point.Password := Value
    else if Name = 'channel' then
      Point.Channel := StrToIntDef(Value, 6)
    else if Name = 'signal' then
      Point.Signal := StrToIntDef(Value, -50)
    else if Name = 'hidden' then
      Point.Hidden := Value = '1'
    else if Name = 'h2e' then
      Point.HashToElement := Value <> '0'
    else if Name = 'ft' then
      Point.Ft := Value = '1'
    else if Name = 'mdid' then
      Point.MobilityDomain := StrToIntDef(Value, $A1B2)
    else if Name = 'eap' then
    begin
      if Value = 'ttls' then
        Point.EapMethod := EapMethodTtls
      else if Value = 'tls' then
        Point.EapMethod := EapMethodTls
      else
        Point.EapMethod := EapMethodPeap;
    end
    else if Name = 'user' then
    begin
      Point.EapUser := Copy(Value, 1, Pos(':', Value) - 1);
      Point.EapPassword := Copy(Value, Pos(':', Value) + 1, MaxInt);
    end
    else if Name = 'certs' then
      Point.CertificateFolder := Value
    else if Name = 'groups' then
    begin
      Point.SaeGroups := [];
      for Group in Value.Split([';', ' ']) do
        Include(Point.SaeGroups, Byte(StrToIntDef(Group, 19)));
    end
    else if Name = 'anticlog' then
      Point.AntiClogging := Value = '1'
    else if Name = 'beaconprot' then
      Point.BeaconProtection := Value = '1'
    else if Name = 'bip' then
    begin
      if Value = 'cmac256' then
        Point.BipCipher := CipherBipCmac256
      else if Value = 'gmac128' then
        Point.BipCipher := CipherBipGmac128
      else if Value = 'gmac256' then
        Point.BipCipher := CipherBipGmac256
      else
        Point.BipCipher := CipherBipCmac128;
    end
    else if Name = 'subnet' then
      Point.Router.Subnet := StrToIntDef(Value, 77)
    else if Name = 'security' then
      if Value = 'owe' then
        Point.Security := ApOwe
      else if Value = 'wpa2' then
        Point.Security := ApWpa2
      else if Value = 'wpa3' then
        Point.Security := ApWpa3
      else if Value = 'transition' then
        Point.Security := ApTransition
      else if Value = 'wpa3ext' then
        Point.Security := ApWpa3Ext
      else if Value = 'wpa2ent' then
        Point.Security := ApWpa2Enterprise
      else if Value = 'wpa3ent' then
        Point.Security := ApWpa3Enterprise
      else if Value = 'wpa3ent192' then
        Point.Security := ApWpa3Enterprise192
      else
        Point.Security := ApOpen;
  end;
end;

var
  Index: Integer;
  Event: TAbiWirelessEvent;
  NextBeacon: QWord;
  Added: Int64;
  Simulated: TAbiSimulatedAccessPoint;
begin
  if ParamCount = 0 then
  begin
    WriteLn('usage: wifisim "ssid=NAME,security=open|owe|wpa2|wpa3|transition,password=...,channel=N,signal=DBM" ...');
    Halt(2);
  end;
  SetLength(Points, ParamCount);
  for Index := 0 to ParamCount - 1 do
  begin
    ParseAccessPoint(ParamStr(Index + 1), Index, Points[Index]);
    SetUp(Points[Index]);
    FillChar(Simulated, SizeOf(Simulated), 0);
    Move(Points[Index].Bssid[0], Simulated.Bssid[0], 6);
    Simulated.Frequency := Points[Index].Frequency;
    Simulated.SignalDbm := Points[Index].Signal;
    Added := WirelessRequest(WirelessSimulatorAddAccessPoint, 0, @Simulated, SizeOf(Simulated), 0);
    if Added < 0 then
    begin
      WriteLn('wifisim: the simulated radio is not there (boot with simradio) or is full: error ', -Added);
      Halt(1);
    end;
    Points[Index].Number := Added;
    Say(Format('ap %d: "%s" %s on channel %d (%d MHz), %s, signal %d dBm', [Added, Points[Index].Ssid,
      BssidText(Points[Index].Bssid), Points[Index].Channel, Points[Index].Frequency,
      ParamStr(Index + 1), Points[Index].Signal]));
  end;
  Say('ready');
  NextBeacon := 0;
  repeat
    if UptimeMilliseconds >= NextBeacon then
    begin
      for Index := 0 to High(Points) do
        if Points[Index].Active then
          SendBeaconLike(Points[Index], $80, BroadcastMac, not Points[Index].Hidden);
      NextBeacon := UptimeMilliseconds + BeaconMilliseconds;
      ReadControl;
    end;
    while ReadWirelessEvent(WirelessSimulatorQueue, Event, 50) > 0 do
      for Index := 0 to High(Points) do
        if Points[Index].Number = LongInt(Event.Status) then
          HandleFrame(Points[Index], @Event.Data[0], Event.DataLength);
  until False;
end.
