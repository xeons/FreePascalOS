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
  Opportunistic Wireless Encryption, Wi-Fi's "Enhanced Open" (RFC 8110),
  on group 19: each side sends the x coordinate of an ephemeral P-256
  public key in a Diffie-Hellman parameter element (in the association
  request and response); both derive
    prk = HKDF-Extract(C || A || group, x(z))   (SHA-256)
    PMK = HKDF-Expand(prk, "OWE Key Generation", 32)
    PMKID = Truncate-128(SHA-256(C || A))
  where C is the station's public key and A the access point's, then
  run the 4-way handshake with AKM 18.
}
unit Wpa.Owe;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Wpa.Keys,
  Wpa.Curve;

const
  OweGroup19 = 19;
  OweDhElementBytes = 2 + 1 + 2 + PrimeBytes;

type
  TOweKeyPair = record
    PrivateKey: array[0..PrimeBytes - 1] of Byte;
    PublicX: array[0..PrimeBytes - 1] of Byte;
  end;

function GenerateOweKeyPair(out Pair: TOweKeyPair): Boolean;
{ The Diffie-Hellman parameter element (255, ext 32) with our key. }
function BuildOweDhElement(constref Pair: TOweKeyPair; Output: PByte): Integer;
{ The peer's public x from its element (identifier first); False if the
  group is not 19 or it is short. }
function ParseOweDhElement(Element: PByte; out PeerX: TElementBytes): Boolean;
{ Station: Own is C, PeerX is A; access point: the reverse (IsStation
  False). }
function DeriveOwePmk(constref Pair: TOweKeyPair; PeerX: PByte; IsStation: Boolean; out Pmk: TPmk;
  out Pmkid: TPmkid): Boolean;

implementation

uses
  Crypto.BigNumbers,
  Crypto.EllipticCurves,
  Crypto.Ecdh,
  Crypto.Digests,
  Crypto.Hkdf,
  Crypto.Random;

function GenerateOweKeyPair(out Pair: TOweKeyPair): Boolean;
var
  PublicKey: array[0..2 * PrimeBytes] of Byte;
  Attempt: Integer;
begin
  Result := False;
  for Attempt := 1 to 8 do
  begin
    RandomBytes(@Pair.PrivateKey[0], PrimeBytes);
    if EcdhPublicKey(CurveP256, @Pair.PrivateKey[0], PrimeBytes, @PublicKey[0]) then
    begin
      Move(PublicKey[1], Pair.PublicX[0], PrimeBytes);
      Exit(True);
    end;
  end;
end;

function BuildOweDhElement(constref Pair: TOweKeyPair; Output: PByte): Integer;
begin
  Output[0] := 255;
  Output[1] := 1 + 2 + PrimeBytes;
  Output[2] := 32;
  Output[3] := OweGroup19;
  Output[4] := 0;
  Move(Pair.PublicX[0], Output[5], PrimeBytes);
  Result := OweDhElementBytes;
end;

function ParseOweDhElement(Element: PByte; out PeerX: TElementBytes): Boolean;
begin
  Result := (Element <> nil) and (Element[0] = 255) and (Element[1] >= 3 + PrimeBytes) and (Element[2] = 32) and
    ((Element[3] or (Element[4] shl 8)) = OweGroup19);
  if Result then
    Move(Element[5], PeerX[0], PrimeBytes);
end;

function DeriveOwePmk(constref Pair: TOweKeyPair; PeerX: PByte; IsStation: Boolean; out Pmk: TPmk;
  out Pmkid: TPmkid): Boolean;
var
  Curve: TEllipticCurve;
  Peer: TCurvePoint;
  PeerKey: array[0..2 * PrimeBytes] of Byte;
  Secret: array[0..PrimeBytes - 1] of Byte;
  Salt: array[0..2 * PrimeBytes + 1] of Byte;
  Prk, Digest: TDigestOutput;
begin
  Result := False;
  PrepareGroup19(Curve);
  if not PointFromX(Curve, PeerX, Peer) then
    Exit;
  PeerKey[0] := 4;
  if not PointToBytes(Curve, Peer, @PeerKey[1]) then
    Exit;
  if not EcdhSharedSecret(CurveP256, @Pair.PrivateKey[0], PrimeBytes, @PeerKey[0], SizeOf(PeerKey), @Secret[0]) then
    Exit;
  if IsStation then
  begin
    Move(Pair.PublicX[0], Salt[0], PrimeBytes);
    Move(PeerX^, Salt[PrimeBytes], PrimeBytes);
  end
  else
  begin
    Move(PeerX^, Salt[0], PrimeBytes);
    Move(Pair.PublicX[0], Salt[PrimeBytes], PrimeBytes);
  end;
  ComputeDigest(DigestSha256, @Salt[0], 2 * PrimeBytes, Digest);
  Move(Digest[0], Pmkid[0], 16);
  Salt[2 * PrimeBytes] := OweGroup19;
  Salt[2 * PrimeBytes + 1] := 0;
  HkdfExtract(DigestSha256, @Salt[0], SizeOf(Salt), @Secret[0], PrimeBytes, Prk);
  Result := HkdfExpand(DigestSha256, @Prk[0], 32, PByte(PChar('OWE Key Generation')), 18, @Pmk[0], PmkBytes);
  FillChar(Secret, SizeOf(Secret), 0);
  FillChar(Prk, SizeOf(Prk), 0);
end;

end.
