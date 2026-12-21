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
  Private keys for signing in TLS: a client's certificate key (EAP-TLS)
  and a server's (Tls.Server12). Elliptic curve keys on P-256 and P-384,
  from PEM: PKCS #8 ("PRIVATE KEY", RFC 5208/5915) or SEC 1 ("EC PRIVATE
  KEY", RFC 5915). Signing is ECDSA with RFC 6979 nonces
  (Crypto.Ecdsa), the signature DER encoded as TLS sends it.
}
unit Tls.PrivateKeys;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Crypto.Digests,
  Crypto.EllipticCurves;

type
  TTlsPrivateKey = record
    Present: Boolean;
    Curve: TCurveName;
    Scalar: TBytes;
  end;

{ The first private key of a PEM text; False if there is none it reads. }
function ReadPemPrivateKey(const Text: string; out Key: TTlsPrivateKey): Boolean;
{ From DER: PKCS #8 or SEC 1. }
function ReadDerPrivateKey(Der: PByte; Length: PtrUInt; out Key: TTlsPrivateKey): Boolean;
{ The TLS signature scheme for a key and a hash (ecdsa_secp256r1_sha256
  0x0403, ecdsa_secp384r1_sha384 0x0503...). }
function SignatureSchemeFor(constref Key: TTlsPrivateKey; Hash: TDigestAlgorithm): Word;
{ Signs Data (hashed with Hash) into a DER ECDSA-Sig-Value. }
function SignWithPrivateKey(constref Key: TTlsPrivateKey; Hash: TDigestAlgorithm; Data: PByte; DataLength: PtrUInt;
  out Signature: TBytes): Boolean;
{ Signs a digest already made with Hash. }
function SignDigestWithPrivateKey(constref Key: TTlsPrivateKey; Hash: TDigestAlgorithm; Digest: PByte;
  DigestLength: PtrUInt; out Signature: TBytes): Boolean;
procedure WipePrivateKey(var Key: TTlsPrivateKey);

implementation

uses
  StrUtils,
  Crypto.Bits,
  Crypto.Ecdsa,
  Tls.Asn1,
  Tls.ObjectIdentifiers,
  Tls.Pem;

function CurveFromOid(constref Element: TAsn1Element; out Curve: TCurveName): Boolean;
begin
  Result := True;
  if Asn1ObjectIdentifierIs(Element, @OidCurveP256[0], SizeOf(OidCurveP256)) then
    Curve := CurveP256
  else if Asn1ObjectIdentifierIs(Element, @OidCurveP384[0], SizeOf(OidCurveP384)) then
    Curve := CurveP384
  else
    Result := False;
end;

function CurveBytes(Curve: TCurveName): Integer;
begin
  case Curve of
    CurveP256: Result := 32;
    CurveP384: Result := 48;
  else
    Result := 66;
  end;
end;

(* ECPrivateKey ::= SEQUENCE { version 1, privateKey OCTET STRING,
  [0] parameters OPTIONAL, [1] publicKey OPTIONAL }. HaveCurve: the
  curve is known already (PKCS #8). *)
function ReadEcPrivateKey(Data: PByte; Length: PtrUInt; HaveCurve: Boolean; var Key: TTlsPrivateKey): Boolean;
var
  Reader, Inner, Parameters: TAsn1Reader;
  Sequence, Version, Octets, Tagged, Oid: TAsn1Element;
  Present: Boolean;
  Value: LongInt;
  Size: Integer;
begin
  Result := False;
  InitializeAsn1Reader(Reader, Data, Length);
  if not ReadAsn1Expected(Reader, Asn1Sequence, Sequence) then
    Exit;
  OpenAsn1Element(Inner, Sequence);
  if not ReadAsn1Expected(Inner, Asn1Integer, Version) or not ReadAsn1SmallInteger(Version, Value) or (Value <> 1) or
    not ReadAsn1Expected(Inner, Asn1OctetString, Octets) then
    Exit;
  if not ReadAsn1Optional(Inner, Asn1ContextSpecific or Asn1Constructed, Tagged, Present) then
    Exit;
  if Present then
  begin
    OpenAsn1Element(Parameters, Tagged);
    if not ReadAsn1Expected(Parameters, Asn1ObjectIdentifier, Oid) or not CurveFromOid(Oid, Key.Curve) then
      Exit;
    HaveCurve := True;
  end;
  if not HaveCurve then
    Exit;
  Size := CurveBytes(Key.Curve);
  if (Octets.ContentsLength = 0) or (Octets.ContentsLength > PtrUInt(Size)) then
    Exit;
  { Left-padded to the curve's size. }
  SetLength(Key.Scalar, Size);
  FillChar(Key.Scalar[0], Size, 0);
  Move(Octets.Contents^, Key.Scalar[Size - Integer(Octets.ContentsLength)], Octets.ContentsLength);
  Key.Present := True;
  Result := True;
end;

function ReadDerPrivateKey(Der: PByte; Length: PtrUInt; out Key: TTlsPrivateKey): Boolean;
var
  Reader, Inner, Algorithm: TAsn1Reader;
  Sequence, Version, AlgorithmElement, KeyOid, CurveOid, Octets: TAsn1Element;
  Value: LongInt;
begin
  Key := Default(TTlsPrivateKey);
  Result := False;
  InitializeAsn1Reader(Reader, Der, Length);
  if not ReadAsn1Expected(Reader, Asn1Sequence, Sequence) then
    Exit;
  OpenAsn1Element(Inner, Sequence);
  if not ReadAsn1Expected(Inner, Asn1Integer, Version) or not ReadAsn1SmallInteger(Version, Value) then
    Exit;
  if Value = 1 then
    { SEC 1 directly. }
    Exit(ReadEcPrivateKey(Der, Length, False, Key));
  (* PKCS #8: version 0, AlgorithmIdentifier { ecPublicKey, curve }, OCTET STRING. *)
  if (Value <> 0) or not ReadAsn1Expected(Inner, Asn1Sequence, AlgorithmElement) then
    Exit;
  OpenAsn1Element(Algorithm, AlgorithmElement);
  if not ReadAsn1Expected(Algorithm, Asn1ObjectIdentifier, KeyOid) or
    not Asn1ObjectIdentifierIs(KeyOid, @OidEcPublicKey[0], SizeOf(OidEcPublicKey)) or
    not ReadAsn1Expected(Algorithm, Asn1ObjectIdentifier, CurveOid) or not CurveFromOid(CurveOid, Key.Curve) then
    Exit;
  if not ReadAsn1Expected(Inner, Asn1OctetString, Octets) then
    Exit;
  Result := ReadEcPrivateKey(Octets.Contents, Octets.ContentsLength, True, Key);
end;

function ReadPemBlock(const Text, Name: string; out Der: TBytes): Boolean;
var
  StartMarker, EndMarker: string;
  First, Last: Integer;
begin
  Result := False;
  StartMarker := '-----BEGIN ' + Name + '-----';
  EndMarker := '-----END ' + Name + '-----';
  First := Pos(StartMarker, Text);
  if First = 0 then
    Exit;
  Inc(First, Length(StartMarker));
  Last := PosEx(EndMarker, Text, First);
  if Last = 0 then
    Exit;
  Result := DecodeBase64(Copy(Text, First, Last - First), Der);
end;

function ReadPemPrivateKey(const Text: string; out Key: TTlsPrivateKey): Boolean;
var
  Der: TBytes;
begin
  Key := Default(TTlsPrivateKey);
  Result := (ReadPemBlock(Text, 'PRIVATE KEY', Der) or ReadPemBlock(Text, 'EC PRIVATE KEY', Der)) and
    (Length(Der) > 0) and ReadDerPrivateKey(@Der[0], Length(Der), Key);
  if Length(Der) > 0 then
    WipeMemory(@Der[0], Length(Der));
end;

function SignatureSchemeFor(constref Key: TTlsPrivateKey; Hash: TDigestAlgorithm): Word;
begin
  { TLS 1.2 pairs a hash with ECDSA whatever the curve. }
  case Hash of
    DigestSha384: Result := $0503;
    DigestSha512: Result := $0603;
  else
    Result := $0403;
  end;
end;

{ An INTEGER from a big-endian magnitude (leading zeros dropped, a zero
  byte added before a high bit). }
procedure AppendInteger(var Output: TBytes; Magnitude: PByte; Count: Integer);
var
  Start, Size, Position: Integer;
  Pad: Boolean;
begin
  Start := 0;
  while (Start < Count - 1) and (Magnitude[Start] = 0) do
    Inc(Start);
  Pad := (Magnitude[Start] and $80) <> 0;
  Size := Count - Start + Ord(Pad);
  Position := Length(Output);
  SetLength(Output, Position + 2 + Size);
  Output[Position] := Asn1Integer;
  Output[Position + 1] := Size;
  if Pad then
    Output[Position + 2] := 0;
  Move(Magnitude[Start], Output[Position + 2 + Ord(Pad)], Count - Start);
end;

function SignDigestWithPrivateKey(constref Key: TTlsPrivateKey; Hash: TDigestAlgorithm; Digest: PByte;
  DigestLength: PtrUInt; out Signature: TBytes): Boolean;
var
  R, S: array[0..65] of Byte;
  Size: Integer;
  Body: TBytes;
begin
  Signature := nil;
  Result := False;
  if not Key.Present then
    Exit;
  Size := CurveBytes(Key.Curve);
  if not SignEcdsa(Key.Curve, @Key.Scalar[0], Length(Key.Scalar), Hash, Digest, DigestLength, @R[0], @S[0]) then
    Exit;
  Body := nil;
  AppendInteger(Body, @R[0], Size);
  AppendInteger(Body, @S[0], Size);
  { Short-form length: at most 2 * (2 + 49) bytes for P-384. }
  SetLength(Signature, 2 + Length(Body));
  Signature[0] := Asn1Sequence;
  Signature[1] := Length(Body);
  Move(Body[0], Signature[2], Length(Body));
  Result := True;
end;

function SignWithPrivateKey(constref Key: TTlsPrivateKey; Hash: TDigestAlgorithm; Data: PByte; DataLength: PtrUInt;
  out Signature: TBytes): Boolean;
var
  Digest: TDigestOutput;
begin
  ComputeDigest(Hash, Data, DataLength, Digest);
  Result := SignDigestWithPrivateKey(Key, Hash, @Digest[0], DigestSize(Hash), Signature);
end;

procedure WipePrivateKey(var Key: TTlsPrivateKey);
begin
  if Length(Key.Scalar) > 0 then
    WipeMemory(@Key.Scalar[0], Length(Key.Scalar));
  Key := Default(TTlsPrivateKey);
end;

end.
