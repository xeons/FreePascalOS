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
  SAE beyond group 19 on the host: the constant-time curves
  (Crypto.SecretCurves) against the generators and known multiples, then
  groups 20 and 21 (hunting and pecking, hash to element, SAE-EXT-KEY)
  against the vectors of make-sae-vectors.py, both sides of each agreeing,
  the anti-clogging token's round trip and rejected groups.
}
unit WirelessTest.Sae;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestSaeGroups;

implementation

uses
  SysUtils,
  TestChecks,
  Crypto.SecretCurves,
  Wpa.Keys,
  Wpa.Sae;

{$include WirelessTest.SaeVectors.inc}

const
  StationAddress: TMacAddress = ($02, $00, $00, $00, $01, $00);
  AccessPointAddress: TMacAddress = ($02, $00, $00, $00, $00, $10);
  AkmSelectorElement = 'ff0572000fac18';

procedure TestCurves;
var
  Curve: TSecretCurve;
  Generator, Product: TSecretPoint;
  Scalar: TSecretNumber;
  Bytes, Other: array[0..131] of Byte;
  Group: Integer;
  Two: TSecretNumber;
  Doubled: TSecretPoint;
  OrderLessOne: TSecretNumber;
  One: TSecretNumber;
begin
  for Group := 19 to 21 do
  begin
    Check(PrepareSecretCurve(Group, Curve), Format('group %d curve', [Group]));
    SecretPointFromAffine(Curve, Curve.GeneratorX, Curve.GeneratorY, Generator);
    SecretPointToBytes(Curve, Generator, @Bytes[0]);
    Check(SecretPointFromBytes(Curve, @Bytes[0], Product), Format('group %d: the generator is on the curve', [Group]));
    SetSecretSmall(Two, 2);
    SecretMultiplyPoint(Curve, Two, Generator, Product);
    SecretAddPoints(Curve, Generator, Generator, Doubled);
    SecretPointToBytes(Curve, Product, @Bytes[0]);
    SecretPointToBytes(Curve, Doubled, @Other[0]);
    Check(CompareByte(Bytes[0], Other[0], 2 * Curve.CoordinateBytes) = 0,
      Format('group %d: 2 G by the ladder is G + G', [Group]));
    { (n - 1) G = -G, and n G is the point at infinity. }
    SetSecretSmall(One, 1);
    OrderLessOne := Curve.Order.Value;
    OrderLessOne[0] := OrderLessOne[0] - 1;
    SecretMultiplyPoint(Curve, OrderLessOne, Generator, Product);
    SecretAddPoints(Curve, Product, Generator, Doubled);
    Check(not SecretPointToBytes(Curve, Doubled, @Bytes[0]), Format('group %d: (n - 1) G + G = O', [Group]));
    SecretMultiplyPoint(Curve, Curve.Order.Value, Generator, Product);
    Check(not SecretPointToBytes(Curve, Product, @Bytes[0]), Format('group %d: n G = O', [Group]));
  end;
  { A known multiple on P-384 (NIST): k = 2 gives x of 2G. }
  PrepareSecretCurve(20, Curve);
  SecretPointFromAffine(Curve, Curve.GeneratorX, Curve.GeneratorY, Generator);
  SetSecretSmall(Scalar, 2);
  SecretMultiplyPoint(Curve, Scalar, Generator, Product);
  SecretPointToBytes(Curve, Product, @Bytes[0]);
  CheckBytes(@Bytes[0], 48, '08d999057ba3d2d969260045c55b97f089025959a6f434d651d207d19fb96e9e4fe0e86ebe0e64f85b96a9c75295df61',
    'P-384: 2 G (constant-time ladder)');
end;

procedure TestVector(Group: Integer; HashToElement, Extended: Boolean; const Name, RandHex, MaskHex, CommitHex,
  PeerHex, PweHex, KckHex, PmkHex, PmkidHex: string);
var
  Session: TSaeSession;
  Pt: TSaePt;
  Rand, Mask, Peer, Expected: TByteArray;
  Commit: array[0..SaeMaximumCommitBytes - 1] of Byte;
  Pwe: array[0..131] of Byte;
  Length_: Integer;
begin
  Check(BeginSae(Session, Group), Name + ': session');
  Session.ExtendedKey := Extended;
  if HashToElement then
    Check(DeriveSaePt(Group, PByte(PChar('home')), 4, 'correct horse', '', Pt) and
      DeriveSaePweFromPt(Session, Pt, StationAddress, AccessPointAddress), Name + ': PT and PWE')
  else
    Check(DeriveSaePweHuntAndPeck(Session, StationAddress, AccessPointAddress, 'correct horse'), Name + ': PWE');
  SaePweBytes(Session, @Pwe[0]);
  CheckBytes(@Pwe[0], 2 * Session.PrimeBytes, PweHex, Name + ': PWE');
  Rand := HexToBytes(RandHex);
  Mask := HexToBytes(MaskHex);
  Check(MakeSaeCommit(Session, @Rand[0], @Mask[0]), Name + ': commit');
  Length_ := WriteSaeCommit(Session, @Commit[0]);
  Expected := HexToBytes(CommitHex);
  CheckBytes(@Commit[0], System.Length(Expected), CommitHex, Name + ': commit bytes');
  if Extended then
    CheckBytes(@Commit[System.Length(Expected)], Length_ - System.Length(Expected), AkmSelectorElement,
      Name + ': the commit names AKM 24');
  if Extended then
    Peer := HexToBytes(PeerHex + AkmSelectorElement)
  else
    Peer := HexToBytes(PeerHex);
  Check(ParseSaeCommit(Session, @Peer[0], System.Length(Peer)) = 0, Name + ': takes the peer''s commit');
  Check(ProcessSaeCommit(Session), Name + ': derives the keys');
  CheckBytes(@Session.Kck[0], Session.KckLength, KckHex, Name + ': KCK');
  CheckBytes(@Session.Pmk[0], Session.PmkLength, PmkHex, Name + ': PMK');
  CheckBytes(@Session.Pmkid[0], 16, PmkidHex, Name + ': PMKID');
end;

{ Both sides of one SAE run; True if both confirm and agree. }
function Exchange(Group: Integer; HashToElement, Extended: Boolean; const StationPassword, AccessPointPassword: string;
  UseToken, RejectGroup: Boolean): Boolean;
var
  Station, AccessPoint: TSaeSession;
  Pt: TSaePt;
  Commit: array[0..SaeMaximumCommitBytes - 1] of Byte;
  Confirm: array[0..SaeMaximumConfirmBytes - 1] of Byte;
  Request: array[0..255] of Byte;
  Token: array[0..31] of Byte;
  Secret: array[0..31] of Byte;
  CommitLength, ConfirmLength, RequestLength, Expected: Integer;
begin
  BeginSae(Station, Group);
  BeginSae(AccessPoint, Group);
  Station.ExtendedKey := Extended;
  if RejectGroup then
  begin
    Station.OwnRejected.Count := 1;
    Station.OwnRejected.Groups[0] := 19;
  end;
  if HashToElement then
  begin
    DeriveSaePt(Group, PByte(PChar('home')), 4, StationPassword, '', Pt);
    DeriveSaePweFromPt(Station, Pt, StationAddress, AccessPointAddress);
    DeriveSaePt(Group, PByte(PChar('home')), 4, AccessPointPassword, '', Pt);
    DeriveSaePweFromPt(AccessPoint, Pt, AccessPointAddress, StationAddress);
  end
  else
  begin
    DeriveSaePweHuntAndPeck(Station, StationAddress, AccessPointAddress, StationPassword);
    DeriveSaePweHuntAndPeck(AccessPoint, AccessPointAddress, StationAddress, AccessPointPassword);
  end;
  MakeSaeCommit(Station);
  MakeSaeCommit(AccessPoint);
  Expected := 0;
  if UseToken then
  begin
    { The access point is busy: the first commit gets status 76 with a
      token; the station repeats its commit with it. }
    FillChar(Secret, SizeOf(Secret), 7);
    ComputeAntiCloggingToken(@Secret[0], 32, StationAddress, @Token[0]);
    RequestLength := WriteSaeTokenRequest(Group, HashToElement, @Token[0], 32, @Request[0]);
    if not TakeSaeTokenRequest(Station, @Request[0], RequestLength) then
      Exit(False);
    Expected := 32;
  end;
  CommitLength := WriteSaeCommit(Station, @Commit[0]);
  AccessPoint.ExtendedKey := False;
  if ParseSaeCommit(AccessPoint, @Commit[0], CommitLength, Expected) <> 0 then
    Exit(False);
  if UseToken and ((AccessPoint.PeerTokenLength <> 32) or (CompareByte(AccessPoint.PeerToken[0], Token[0], 32) <> 0)) then
    Exit(False);
  AccessPoint.ExtendedKey := AccessPoint.PeerAkmSuite = AkmSaeExt;
  CommitLength := WriteSaeCommit(AccessPoint, @Commit[0]);
  if ParseSaeCommit(Station, @Commit[0], CommitLength) <> 0 then
    Exit(False);
  if not ProcessSaeCommit(Station) or not ProcessSaeCommit(AccessPoint) then
    Exit(False);
  ConfirmLength := WriteSaeConfirm(Station, @Confirm[0]);
  if not CheckSaeConfirm(AccessPoint, @Confirm[0], ConfirmLength) then
    Exit(False);
  ConfirmLength := WriteSaeConfirm(AccessPoint, @Confirm[0]);
  if not CheckSaeConfirm(Station, @Confirm[0], ConfirmLength) then
    Exit(False);
  Result := (Station.PmkLength = AccessPoint.PmkLength) and
    (CompareByte(Station.Pmk[0], AccessPoint.Pmk[0], Station.PmkLength) = 0) and
    ((not Extended) or (Station.PmkLength = SaeHashLength(Station)));
end;

procedure TestSaeGroups;
var
  Group: Integer;
  HashToElement: Boolean;
  Name: string;
begin
  TestCurves;
  TestVector(20, False, False, 'SAE group 20', Group20HnpRand, Group20HnpMask, Group20HnpCommit, Group20HnpPeer,
    Group20HnpPwe, Group20HnpKck, Group20HnpPmk, Group20HnpPmkid);
  TestVector(20, True, False, 'SAE group 20 H2E', Group20H2eRand, Group20H2eMask, Group20H2eCommit, Group20H2ePeer,
    Group20H2ePwe, Group20H2eKck, Group20H2ePmk, Group20H2ePmkid);
  TestVector(21, False, False, 'SAE group 21', Group21HnpRand, Group21HnpMask, Group21HnpCommit, Group21HnpPeer,
    Group21HnpPwe, Group21HnpKck, Group21HnpPmk, Group21HnpPmkid);
  TestVector(21, True, False, 'SAE group 21 H2E', Group21H2eRand, Group21H2eMask, Group21H2eCommit, Group21H2ePeer,
    Group21H2ePwe, Group21H2eKck, Group21H2ePmk, Group21H2ePmkid);
  TestVector(20, True, True, 'SAE-EXT-KEY group 20', Group20H2eExtRand, Group20H2eExtMask, Group20H2eExtCommit,
    Group20H2eExtPeer, Group20H2eExtPwe, Group20H2eExtKck, Group20H2eExtPmk, Group20H2eExtPmkid);
  TestVector(21, True, True, 'SAE-EXT-KEY group 21', Group21H2eExtRand, Group21H2eExtMask, Group21H2eExtCommit,
    Group21H2eExtPeer, Group21H2eExtPwe, Group21H2eExtKck, Group21H2eExtPmk, Group21H2eExtPmkid);
  for Group := 19 to 21 do
    for HashToElement in [False, True] do
    begin
      Name := Format('SAE group %d%s', [Group, BoolToStr(HashToElement, ' H2E', '')]);
      Check(Exchange(Group, HashToElement, False, 'correct horse', 'correct horse', False, False),
        Name + ': both sides confirm with the same PMK');
      Check(not Exchange(Group, HashToElement, False, 'correct horse', 'wrong horse', False, False),
        Name + ': a wrong password fails');
      Check(Exchange(Group, HashToElement, False, 'correct horse', 'correct horse', True, False),
        Name + ': with an anti-clogging token');
    end;
  Check(Exchange(20, True, True, 'correct horse', 'correct horse', False, False),
    'SAE-EXT-KEY group 20: both sides, PMK of 48 bytes');
  Check(Exchange(21, True, True, 'correct horse', 'correct horse', True, False),
    'SAE-EXT-KEY group 21 with a token: PMK of 64 bytes');
  Check(Exchange(20, True, False, 'correct horse', 'correct horse', False, True),
    'SAE H2E with rejected groups: both sides salt the keyseed alike');
end;

end.
