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
  The wireless stack's pure logic on the host (make wireless-test):
    - libcryptography's additions: PBKDF2 (802.11 J.4 and RFC 6070),
      AES key wrap (RFC 3394), AES-CMAC (RFC 4493);
    - libwireless: the PRF-SHA1 (802.11 J.3), PTK derivation, EAPOL-Key
      frames, the 4-way and group handshakes between a station and an
      access point (WPA2-PSK, PSK-SHA256, SAE's AKM, OWE's), a wrong
      password, SAE against IEEE 802.11-2020 Annex J.10 (commit, KCK,
      PMK, PMKID, and the hash-to-element PWE, as hostapd checks them)
      and both sides of SAE and OWE agreeing;
    - the kernel's 802.11 units: channels and frequencies, elements of
      a beacon, data frames to and from Ethernet (A-MSDU too), the BSS
      table's choice, the regulatory table;
    - the Intel driver's firmware files (TLV parsing) when linux-firmware
      is in ~/Downloads/sources/linux-firmware (or the folder given).
}
program WirelessTest;

{$mode objfpc}
{$H+}
{$pointermath on}

uses
  {$ifdef unix}cthreads,{$endif}
  SysUtils,
  TestChecks,
  WirelessTest.Kernel,
  WirelessTest.Firmware,
  WirelessTest.Protection,
  WirelessTest.Sae,
  WirelessTest.Eap,
  WirelessTest.IntelLayouts,
  WirelessTest.IntelAccessPoint,
  WirelessTest.IntelPlatform,
  WirelessTest.IntelBoot,
  WirelessTest.IntelScan,
  WirelessTest.IntelDeviceEvents,
  WirelessTest.IntelReceive,
  WirelessTest.IntelTransport,
  WirelessTest.Defragment,
  WirelessTest.IntelCapture,
  WirelessTest.IntelCommandAudit,
  WirelessTest.IntelJoinSequence,
  WirelessTest.IntelLeaveSequence,
  WirelessTest.IntelStationValues,
  WirelessTest.Realtek,
  WirelessTest.RealtekDescriptors,
  WirelessTest.RealtekPhy,
  WirelessTest.RealtekCommands,
  WirelessTest.RealtekAc,
  WirelessTest.RealtekAcLink,
  WirelessTest.Mediatek,
  WirelessTest.MediatekCommands,
  WirelessTest.MediatekHighEfficiency,
  WirelessTest.MediatekPower,
  WirelessTest.MediatekBlockAck,
  WirelessTest.MediatekSuspend,
  WirelessTest.MediatekAccessPoint,
  WirelessTest.MediatekConnac3,
  WirelessTest.Atheros,
  WirelessTest.Mhi,
  WirelessTest.QualcommQmi,
  WirelessTest.QualcommQrtr,
  WirelessTest.QualcommHardware,
  WirelessTest.QualcommQmiFlow,
  WirelessTest.QualcommWlan,
  WirelessTest.QualcommDataPath,
  WirelessTest.QualcommDataPathRuntime,
  WirelessTest.QualcommWmiCommands,
  WirelessTest.QualcommWmiEvents,
  WirelessTest.QualcommRxDescriptors,
  WirelessTest.QualcommMac,
  Crypto.Pbkdf2,
  Crypto.Digests,
  Crypto.AesKeyWrap,
  Crypto.AesCmac,
  Crypto.EllipticCurves,
  Wpa.Keys,
  Wpa.EapolKeys,
  Wpa.RsnElements,
  Wpa.Curve,
  Wpa.Sae,
  Wpa.Owe,
  Wpa.Handshake;

procedure TestPrimitives;
var
  Output: array[0..63] of Byte;
  Key, Plain, Wrapped: TByteArray;
  Mac: array[0..15] of Byte;
  Message: TByteArray;
begin
  DerivePbkdf2(DigestSha1, PByte(PChar('password')), 8, PByte(PChar('IEEE')), 4, 4096, @Output[0], 32);
  CheckBytes(@Output[0], 32, 'f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e',
    'PBKDF2-SHA1 802.11 J.4 ("password", "IEEE")');
  DerivePbkdf2(DigestSha1, PByte(PChar('passwordPASSWORDpassword')), 24,
    PByte(PChar('saltSALTsaltSALTsaltSALTsaltSALTsalt')), 36, 4096, @Output[0], 25);
  CheckBytes(@Output[0], 25, '3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038', 'PBKDF2-SHA1 RFC 6070 case 5');
  Key := HexToBytes('000102030405060708090a0b0c0d0e0f');
  Plain := HexToBytes('00112233445566778899aabbccddeeff');
  SetLength(Wrapped, 24);
  Check(WrapAesKey(@Key[0], 16, @Plain[0], 16, @Wrapped[0]), 'AES key wrap runs');
  CheckBytes(@Wrapped[0], 24, '1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5', 'AES key wrap RFC 3394 4.1');
  FillChar(Output, SizeOf(Output), 0);
  Check(UnwrapAesKey(@Key[0], 16, @Wrapped[0], 24, @Output[0]), 'AES key unwrap checks');
  CheckBytes(@Output[0], 16, '00112233445566778899aabbccddeeff', 'AES key unwrap gives the key back');
  Wrapped[3] := Wrapped[3] xor 1;
  Check(not UnwrapAesKey(@Key[0], 16, @Wrapped[0], 24, @Output[0]), 'AES key unwrap refuses a damaged wrap');
  Key := HexToBytes('2b7e151628aed2a6abf7158809cf4f3c');
  ComputeAesCmac(@Key[0], 16, nil, 0, @Mac[0]);
  CheckBytes(@Mac[0], 16, 'bb1d6929e95937287fa37d129b756746', 'AES-CMAC RFC 4493 empty');
  Message := HexToBytes('6bc1bee22e409f96e93d7e117393172a');
  ComputeAesCmac(@Key[0], 16, @Message[0], 16, @Mac[0]);
  CheckBytes(@Mac[0], 16, '070a16b46b4d4144f79bdd9dd04a287c', 'AES-CMAC RFC 4493 16 bytes');
  Message := HexToBytes('6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411');
  ComputeAesCmac(@Key[0], 16, @Message[0], 40, @Mac[0]);
  CheckBytes(@Mac[0], 16, 'dfa66747de9ae63030ca32611497c827', 'AES-CMAC RFC 4493 40 bytes');
end;

procedure TestKeys;
var
  Key: TByteArray;
  Output: array[0..63] of Byte;
  Pmk: TPmk;
begin
  Key := HexToBytes('0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b');
  PrfSha1(@Key[0], 20, 'prefix', PByte(PChar('Hi There')), 8, @Output[0], 64);
  CheckBytes(@Output[0], 64, 'bcd4c650b30b9684951829e0d75f9d54b862175ed9f00606e17d8da35402ffee' +
    '75df78c3d31e0f889f012120c0862beb67753e7439ae242edb8373698356cf5a', 'PRF-SHA1 802.11 J.3 test 1');
  PmkFromPassphrase('password', PByte(PChar('IEEE')), 4, Pmk);
  CheckBytes(@Pmk[0], 32, 'f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e',
    'the PMK of a passphrase');
end;

const
  StationAddress: TMacAddress = ($02, $00, $00, $00, $01, $00);
  AccessPointAddress: TMacAddress = ($02, $00, $00, $00, $00, $01);

{ Station and access point talk over the 4-way handshake; True if both
  completed with the same keys. Trailing: junk bytes after message 3,
  as a driver that leaves padding on a frame hands it up. }
function RunHandshake(Akm: LongWord; StationPmk, AccessPointPmk: PByte; out Failure: string;
  PmkLength: Integer = 32; Trailing: Integer = 0): Boolean;
var
  Configuration: THandshakeConfiguration;
  Station: TStationHandshake;
  AccessPoint: TAccessPointHandshake;
  Actions, StationActions: THandshakeActions;
  Request: TRsnRequest;
  Gtk: array[0..15] of Byte;
  Igtk: array[0..15] of Byte;
  StationTk: array[0..31] of Byte;
  Index: Integer;
begin
  Result := False;
  Failure := '';
  FillChar(Configuration, SizeOf(Configuration), 0);
  Configuration.Akm := Akm;
  Configuration.PairwiseCipher := CipherCcmp128;
  Configuration.GroupCipher := CipherCcmp128;
  Configuration.PmkLength := PmkLength;
  Configuration.AuthenticatorAddress := AccessPointAddress;
  Configuration.SupplicantAddress := StationAddress;
  FillChar(Request, SizeOf(Request), 0);
  Request.GroupCipher := CipherCcmp128;
  Request.PairwiseCipher := CipherCcmp128;
  Request.Akm := Akm;
  if Akm = AkmSae then
  begin
    Request.Capabilities := RsnCapabilityMfpCapable or RsnCapabilityMfpRequired;
    Request.GroupManagementCipher := CipherBipCmac128;
  end;
  Configuration.StationRsnLength := BuildRsnElement(Request, @Configuration.StationRsn[0]);
  Configuration.AccessPointRsnLength := BuildAccessPointRsnElement(CipherCcmp128, CipherCcmp128, [Akm],
    Request.Capabilities, @Configuration.AccessPointRsn[0]);
  for Index := 0 to 15 do
  begin
    Gtk[Index] := Index * 7 + 1;
    Igtk[Index] := Index * 3 + 5;
  end;
  Move(StationPmk^, Configuration.Pmk[0], PmkLength);
  BeginStationHandshake(Station, Configuration);
  Move(AccessPointPmk^, Configuration.Pmk[0], PmkLength);
  if Akm = AkmSae then
    BeginAccessPointHandshake(AccessPoint, Configuration, 1, @Gtk[0], 16, @Igtk[0])
  else
    BeginAccessPointHandshake(AccessPoint, Configuration, 1, @Gtk[0], 16, nil);
  StartAccessPointHandshake(AccessPoint, Actions);
  HandleStationFrame(Station, @Actions.Reply[0], Actions.ReplyLength, StationActions);
  if StationActions.Failure <> '' then
  begin
    Failure := 'station, message 1: ' + StationActions.Failure;
    Exit;
  end;
  HandleAccessPointFrame(AccessPoint, @StationActions.Reply[0], StationActions.ReplyLength, Actions);
  if Actions.Failure <> '' then
  begin
    Failure := 'access point, message 2: ' + Actions.Failure;
    Exit;
  end;
  for Index := 0 to Trailing - 1 do
    Actions.Reply[Actions.ReplyLength + Index] := $A5 + Index;
  HandleStationFrame(Station, @Actions.Reply[0], Actions.ReplyLength + Trailing, StationActions);
  if StationActions.Failure <> '' then
  begin
    Failure := 'station, message 3: ' + StationActions.Failure;
    Exit;
  end;
  Move(Station.Ptk.Tk[0], StationTk[0], 16);
  if not StationActions.InstallPairwise or not StationActions.InstallGroup or
    (CompareByte(StationActions.Group[0], Gtk[0], 16) <> 0) then
  begin
    Failure := 'the station did not get the group key';
    Exit;
  end;
  if (Akm = AkmSae) and (not StationActions.InstallManagementGroup or
    (CompareByte(StationActions.ManagementGroup[0], Igtk[0], 16) <> 0)) then
  begin
    Failure := 'the station did not get the IGTK';
    Exit;
  end;
  HandleAccessPointFrame(AccessPoint, @StationActions.Reply[0], StationActions.ReplyLength, Actions);
  if Actions.Failure <> '' then
  begin
    Failure := 'access point, message 4: ' + Actions.Failure;
    Exit;
  end;
  Result := Actions.Completed and (CompareByte(StationTk[0], AccessPoint.Ptk.Tk[0], 16) = 0);
end;

procedure TestHandshakes;
var
  Pmk, OtherPmk: TPmk;
  LongPmk: array[0..63] of Byte;
  Failure: string;
begin
  PmkFromPassphrase('correct horse', PByte(PChar('home')), 4, Pmk);
  Check(RunHandshake(AkmPsk, @Pmk[0], @Pmk[0], Failure), 'WPA2-PSK 4-way handshake ' + Failure);
  Check(RunHandshake(AkmPskSha256, @Pmk[0], @Pmk[0], Failure), 'PSK-SHA256 4-way handshake ' + Failure);
  Check(RunHandshake(AkmSae, @Pmk[0], @Pmk[0], Failure), 'SAE (AES-CMAC MIC) 4-way handshake with IGTK ' + Failure);
  Check(RunHandshake(AkmOwe, @Pmk[0], @Pmk[0], Failure), 'OWE (HMAC-SHA256 MIC) 4-way handshake ' + Failure);
  FillChar(LongPmk, SizeOf(LongPmk), $5A);
  Check(RunHandshake(AkmSaeExt, @LongPmk[0], @LongPmk[0], Failure, 32), 'SAE-EXT-KEY, PMK of 32 bytes (HMAC-SHA256 MIC) ' +
    Failure);
  Check(RunHandshake(AkmSaeExt, @LongPmk[0], @LongPmk[0], Failure, 48), 'SAE-EXT-KEY, PMK of 48 bytes (24-byte MIC) ' +
    Failure);
  Check(RunHandshake(AkmSaeExt, @LongPmk[0], @LongPmk[0], Failure, 64), 'SAE-EXT-KEY, PMK of 64 bytes (32-byte MIC) ' +
    Failure);
  Check(RunHandshake(Akm8021X, @Pmk[0], @Pmk[0], Failure), 'WPA2-Enterprise (AKM 1) 4-way handshake ' + Failure);
  Check(RunHandshake(Akm8021XSha256, @Pmk[0], @Pmk[0], Failure), '802.1X-SHA256 (AKM 5) 4-way handshake ' + Failure);
  Check(RunHandshake(Akm8021XSuiteB192, @LongPmk[0], @LongPmk[0], Failure, 48),
    'WPA3-Enterprise 192-bit (AKM 12, HMAC-SHA384 MIC) 4-way handshake ' + Failure);
  Check(RunHandshake(AkmPsk, @Pmk[0], @Pmk[0], Failure, 32, 2),
    'message 3 with 2 bytes after the EAPOL frame (a padded receive) still checks ' + Failure);
  Check(RunHandshake(AkmPsk, @Pmk[0], @Pmk[0], Failure, 32, 4),
    'message 3 with 4 bytes after the EAPOL frame (an FCS) still checks ' + Failure);
  PmkFromPassphrase('wrong horse', PByte(PChar('home')), 4, OtherPmk);
  Check(not RunHandshake(AkmPsk, @OtherPmk[0], @Pmk[0], Failure) and (Pos('bad MIC', Failure) > 0),
    'a wrong password fails at message 2''s MIC (' + Failure + ')');
end;

procedure TestSaeVectors;
const
  Address1: TMacAddress = ($4d, $3f, $2f, $ff, $e3, $87);
  Address2: TMacAddress = ($a5, $d8, $aa, $95, $8e, $3c);
  Address1b: TMacAddress = ($00, $09, $5b, $66, $ec, $1e);
  Address2b: TMacAddress = ($00, $0b, $6b, $d9, $02, $46);
var
  Session: TSaeSession;
  Rand, Mask, PeerCommit: TByteArray;
  Commit: array[0..SaeCommitBytes - 1] of Byte;
  Pt: TSaePt;
  Pwe: array[0..63] of Byte;
begin
  BeginSae(Session);
  Check(DeriveSaePweHuntAndPeck(Session, Address1, Address2, 'mekmitasdigoat'), 'SAE hunting and pecking finds PWE');
  Rand := HexToBytes('992465fd3daa3c60aa6565b7f62a2a7f2e12dd12f198faf4fbed89d7ff1ace94');
  Mask := HexToBytes('9507a90f777a044d6a0830b91ea3d5dd70bece44e1acffb86983b5e1bf9fb322');
  Check(MakeSaeCommit(Session, @Rand[0], @Mask[0]), 'SAE commit');
  WriteSaeCommit(Session, @Commit[0]);
  CheckBytes(@Commit[0], SaeCommitBytes, '13002e2c0f0db52440ad146d967114ce005ce1eab0aa2c2e5c2871b774f6c2575c65d5ad9e' +
    '00829707aa36ba8b859738fc961d08243505f47c035376d7ac4bc8d7b95083bf43827d0fc31ed778dd3671fd21a46d1091d64b6f9a1e1272' +
    '621325dbe1', 'SAE commit, IEEE 802.11-2020 J.10');
  PeerCommit := HexToBytes('1300591b96f3397fb945100848e7b550543b6720d88337ee93fc49fd6df7e08b5223e71b9bb048d3873f20' +
    '556953a96c91536fd8ee6ca9b4a68a148b056a909be03e83ae208f60f8ef5537858074db0668703239986299' + '9b511e0a1552a5fea317c2');
  Check(ParseSaeCommit(Session, @PeerCommit[0], Length(PeerCommit)) = 0, 'SAE takes the peer''s commit');
  Check(ProcessSaeCommit(Session), 'SAE derives the keys');
  CheckBytes(@Session.Kck[0], 32, '1e733f6d9bd53256287304338831b09a39406d121017073a5c30db36f36cb81a', 'SAE KCK');
  CheckBytes(@Session.Pmk[0], 32, '4e4dfab1a2dd8ac1a91790f953faaa452ae5c6873ab75b63605ba663f8a7fe59', 'SAE PMK');
  CheckBytes(@Session.Pmkid[0], 16, '8747a600eea3f9f22475df58ca1e5498', 'SAE PMKID');
  BeginSae(Session);
  Check(DeriveSaePt(19, PByte(PChar('byteme')), 6, 'mekmitasdigoat', 'psk4internet', Pt), 'SAE hash to element PT');
  Check(DeriveSaePweFromPt(Session, Pt, Address1b, Address2b), 'SAE PWE from PT');
  SaePweBytes(Session, @Pwe[0]);
  CheckBytes(@Pwe[0], 64, 'c93049b9e64000f848201649e999f2b5c22dea69b5632c9df4d633b8aa1f6c1e' +
    '73634e94b53d82e7383a8d258199d9dc1a5ee8269d060382ccbf33e614ff59a0', 'SAE H2E PWE, IEEE 802.11-2020 J.10');
end;

procedure TestSaeExchange(HashToElement: Boolean);
var
  Station, AccessPoint: TSaeSession;
  Pt: TSaePt;
  Commit: array[0..SaeCommitBytes - 1] of Byte;
  Confirm: array[0..SaeConfirmBytes - 1] of Byte;
  Name: string;
begin
  if HashToElement then
    Name := 'SAE H2E'
  else
    Name := 'SAE';
  BeginSae(Station);
  BeginSae(AccessPoint);
  if HashToElement then
  begin
    DeriveSaePt(19, PByte(PChar('home')), 4, 'correct horse', '', Pt);
    DeriveSaePweFromPt(Station, Pt, StationAddress, AccessPointAddress);
    DeriveSaePt(19, PByte(PChar('home')), 4, 'correct horse', '', Pt);
    DeriveSaePweFromPt(AccessPoint, Pt, AccessPointAddress, StationAddress);
  end
  else
  begin
    DeriveSaePweHuntAndPeck(Station, StationAddress, AccessPointAddress, 'correct horse');
    DeriveSaePweHuntAndPeck(AccessPoint, AccessPointAddress, StationAddress, 'correct horse');
  end;
  MakeSaeCommit(Station);
  MakeSaeCommit(AccessPoint);
  WriteSaeCommit(Station, @Commit[0]);
  Check(ParseSaeCommit(AccessPoint, @Commit[0], SaeCommitBytes) = 0, Name + ': the access point takes the commit');
  WriteSaeCommit(AccessPoint, @Commit[0]);
  Check(ParseSaeCommit(Station, @Commit[0], SaeCommitBytes) = 0, Name + ': the station takes the commit');
  Check(ProcessSaeCommit(Station) and ProcessSaeCommit(AccessPoint), Name + ': both derive keys');
  WriteSaeConfirm(Station, @Confirm[0]);
  Check(CheckSaeConfirm(AccessPoint, @Confirm[0], SaeConfirmBytes), Name + ': the station''s confirm checks');
  WriteSaeConfirm(AccessPoint, @Confirm[0]);
  Check(CheckSaeConfirm(Station, @Confirm[0], SaeConfirmBytes), Name + ': the access point''s confirm checks');
  Check(CompareByte(Station.Pmk[0], AccessPoint.Pmk[0], 32) = 0, Name + ': the same PMK');
  { A wrong password: the confirms do not check. }
  BeginSae(AccessPoint);
  DeriveSaePweHuntAndPeck(AccessPoint, AccessPointAddress, StationAddress, 'wrong horse');
  MakeSaeCommit(AccessPoint);
  WriteSaeCommit(AccessPoint, @Commit[0]);
  ParseSaeCommit(Station, @Commit[0], SaeCommitBytes);
  WriteSaeCommit(Station, @Commit[0]);
  ParseSaeCommit(AccessPoint, @Commit[0], SaeCommitBytes);
  ProcessSaeCommit(Station);
  ProcessSaeCommit(AccessPoint);
  WriteSaeConfirm(Station, @Confirm[0]);
  Check(not CheckSaeConfirm(AccessPoint, @Confirm[0], SaeConfirmBytes), Name + ': a wrong password fails the confirm');
end;

procedure TestOwe;
var
  Station, AccessPoint: TOweKeyPair;
  Element: array[0..63] of Byte;
  PeerX: TElementBytes;
  StationPmk, AccessPointPmk: TPmk;
  StationPmkid, AccessPointPmkid: TPmkid;
begin
  Check(GenerateOweKeyPair(Station) and GenerateOweKeyPair(AccessPoint), 'OWE key pairs');
  BuildOweDhElement(Station, @Element[0]);
  Check(ParseOweDhElement(@Element[0], PeerX), 'OWE element round trip');
  Check(DeriveOwePmk(AccessPoint, @PeerX[0], False, AccessPointPmk, AccessPointPmkid), 'OWE access point PMK');
  Check(DeriveOwePmk(Station, @AccessPoint.PublicX[0], True, StationPmk, StationPmkid), 'OWE station PMK');
  Check((CompareByte(StationPmk[0], AccessPointPmk[0], 32) = 0) and
    (CompareByte(StationPmkid[0], AccessPointPmkid[0], 16) = 0), 'OWE: both sides have the same PMK and PMKID');
end;

var
  FirmwareFolder: string;
begin
  TestPrimitives;
  TestKeys;
  TestHandshakes;
  TestSaeVectors;
  TestSaeExchange(False);
  TestSaeExchange(True);
  TestSaeGroups;
  TestEnterprise('tools/WirelessTest/certificates');
  TestOwe;
  TestKernelUnits;
  TestFrameProtection;
  if ParamCount >= 1 then
    FirmwareFolder := ParamStr(1)
  else
    FirmwareFolder := GetEnvironmentVariable('HOME') + '/Downloads/sources/linux-firmware';
  TestFirmwareFiles(FirmwareFolder);
  TestIntelLayouts;
  TestIntelAccessPoint;
  TestIntelPlatform;
  TestIntelBoot(FirmwareFolder);
  TestIntelScan;
  TestIntelDeviceEvents;
  TestIntelReceive;
  TestIntelTransport;
  TestDefragment;
  TestIntelCapture('tools/WirelessTest/captures/intel-sample.bin');
  TestIntelCommandAudit(FirmwareFolder);
  TestIntelJoinSequence;
  TestIntelLeaveSequence;
  TestIntelStationValues;
  TestRealtek(FirmwareFolder);
  TestRealtekDescriptors(FirmwareFolder);
  TestRealtekPhy(FirmwareFolder);
  TestRealtekCommands;
  TestRealtekAc(FirmwareFolder);
  TestRealtekAcLink;
  TestMediatek(FirmwareFolder);
  TestMediatekCommands(FirmwareFolder);
  TestMediatekHighEfficiency;
  TestMediatekPower(FirmwareFolder);
  TestMediatekBlockAck;
  TestMediatekSuspend;
  TestMediatekAccessPoint;
  TestMediatekConnac3;
  TestAtheros(FirmwareFolder);
  TestMhi;
  TestQualcommQmi;
  TestQualcommQrtr;
  TestQualcommHardware;
  TestQualcommQmiFlow(FirmwareFolder);
  TestQualcommWlan;
  TestQualcommDataPath;
  TestQualcommDataPathRuntime;
  TestQualcommWmiCommands;
  TestQualcommWmiEvents;
  TestQualcommRxDescriptors;
  TestQualcommMac;
  FinishChecks('WIRELESS TEST');
end.
