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

  Derived in part from hostapd/wpa_supplicant's src/common/sae.c
  (Copyright (c) 2012-2019, Jouni Malinen <j@w1.fi>), used under its
  BSD licence:

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions are
  met:
  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name(s) of the above-listed copyright holder(s) nor the
     names of its contributors may be used to endorse or promote products
     derived from this software without specific prior written permission.
  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
  IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
  THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
  PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
  CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
  EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
  PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
  PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
  LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
  NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
  SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  SAE, the simultaneous authentication of equals of WPA3-Personal
  (802.11-2020 12.4), for either side (the wireless service's station,
  the simulated access point), on groups 19, 20 and 21 (P-256, P-384,
  P-521), for AKM 8 and SAE-EXT-KEY (AKM 24).

  The password element (PWE) comes from hunting and pecking (12.4.4.2.2:
  always at least 40 rounds, the candidate kept or not by masks, as
  hostapd does) or from hash to element (12.4.4.2.3: PT = SSWU(u1) +
  SSWU(u2) from the SSID and password, then PWE = val * PT). Each side
  commits (scalar = rand + mask mod r, element = -(mask * PWE)), takes
  the peer's commit (checked: scalar in 2..r-1, element on the curve and
  not a reflection), derives k = x(rand * (peer-scalar * PWE +
  peer-element)), keyseed, KCK and PMK, and confirms with an HMAC over
  both commits. All arithmetic on secrets is constant time
  (Crypto.SecretCurves).

  The hash: SHA-256 for hunting and pecking; with hash to element the
  one of the prime's size (SHA-256, SHA-384, SHA-512), which also sets
  the KCK's length and, with SAE-EXT-KEY, the PMK's. Commits may carry
  an anti-clogging token (raw after the group, or in its container
  element with hash to element), the rejected groups (H2E; they become
  the keyseed's salt) and, for SAE-EXT-KEY, the AKM suite selector.
}
unit Wpa.Sae;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Crypto.SecretCurves,
  Wpa.Keys;

const
  SaeGroup19 = 19;
  SaeGroup20 = 20;
  SaeGroup21 = 21;
  SaeMaximumPrimeBytes = 66;
  SaeMaximumHashBytes = 64;
  { Group 19's commit (group, scalar, element) and confirm. }
  SaeCommitBytes = 2 + 32 + 64;
  SaeConfirmBytes = 2 + 32;
  SaeMaximumCommitBytes = 2 + 3 * SaeMaximumPrimeBytes + 400;
  SaeMaximumConfirmBytes = 2 + SaeMaximumHashBytes + 200;
  SaeMaximumTokenBytes = 128;
  { Status codes of SAE authentication frames. }
  SaeStatusHuntAndPeck = 0;
  SaeStatusHashToElement = 126;
  SaeStatusPublicKey = 127;
  SaeStatusAntiCloggingToken = 76;
  SaeStatusUnsupportedGroup = 77;

  { Extension element identifiers in commits. }
  ExtensionPasswordIdentifier = 33;
  ExtensionRejectedGroups = 92;
  ExtensionAntiCloggingToken = 93;
  ExtensionAkmSuiteSelector = 114;

type
  TSaePt = record
    Group: Integer;
    Point: TSecretPoint;
  end;

  TSaeGroupList = record
    Count: Integer;
    Groups: array[0..7] of Word;
  end;

  TSaeSession = record
    Group: Integer;
    Curve: TSecretCurve;
    PrimeBytes: Integer;
    HashToElement: Boolean;
    { SAE-EXT-KEY (AKM 24): the PMK is as long as the hash. }
    ExtendedKey: Boolean;
    Pwe: TSecretPoint;
    Rand: TSecretNumber;
    Mask: TSecretNumber;
    OwnScalar: TSecretNumber;
    OwnElement: array[0..2 * SaeMaximumPrimeBytes - 1] of Byte;
    PeerScalar: TSecretNumber;
    PeerElement: array[0..2 * SaeMaximumPrimeBytes - 1] of Byte;
    PeerElementPoint: TSecretPoint;
    SendConfirm: Word;
    KckLength: Integer;
    Kck: array[0..SaeMaximumHashBytes - 1] of Byte;
    PmkLength: Integer;
    Pmk: array[0..SaeMaximumHashBytes - 1] of Byte;
    Pmkid: TPmkid;
    { The anti-clogging token our commit carries (the peer asked). }
    TokenLength: Integer;
    Token: array[0..SaeMaximumTokenBytes - 1] of Byte;
    { The token found in the peer's commit (the access point checks it). }
    PeerTokenLength: Integer;
    PeerToken: array[0..SaeMaximumTokenBytes - 1] of Byte;
    { Groups each side tried that the other refused (H2E). }
    OwnRejected: TSaeGroupList;
    PeerRejected: TSaeGroupList;
    OwnAddressHigher: Boolean;
    PeerAkmSuite: LongWord;
  end;

{ Prepares a session on Group (19, 20 or 21); False for another. }
function BeginSae(out Session: TSaeSession; Group: Integer = SaeGroup19): Boolean;
function SaeGroupSupported(Group: Integer): Boolean;
{ PWE by hunting and pecking from both addresses (Address1 ours) and the
  password. False if no PWE was found (never in practice). }
function DeriveSaePweHuntAndPeck(var Session: TSaeSession; const Address1, Address2: TMacAddress;
  const Password: string): Boolean;
{ PT of hash to element for Group (Identifier: the password identifier
  or ''). }
function DeriveSaePt(Group: Integer; Ssid: PByte; SsidLength: Integer; const Password, Identifier: string;
  out Pt: TSaePt): Boolean;
{ PWE = val * PT for the two addresses (Address1 ours). }
function DeriveSaePweFromPt(var Session: TSaeSession; constref Pt: TSaePt;
  const Address1, Address2: TMacAddress): Boolean;
{ The commit: random rand and mask unless given (tests: big endian, the
  order's length). }
function MakeSaeCommit(var Session: TSaeSession; Rand: PByte = nil; Mask: PByte = nil): Boolean;
{ group, [token], scalar, element, [rejected groups], [token container],
  [AKM suite selector]; returns the length. }
function WriteSaeCommit(constref Session: TSaeSession; Output: PByte): Integer;
{ The peer's commit body (from the group on). ExpectedTokenLength: the
  length of the token we asked for, for hunting and pecking's raw token
  (0: none expected). Returns a status code (0: taken). }
function ParseSaeCommit(var Session: TSaeSession; Data: PByte; Length: Integer;
  ExpectedTokenLength: Integer = 0): Word;
{ The token of a commit refused with status 76 (Body: from the group
  on); our next commit carries it. }
function TakeSaeTokenRequest(var Session: TSaeSession; Body: PByte; Length: Integer): Boolean;
{ The access point's side: status 76 with Token (H2E: in its container). }
function WriteSaeTokenRequest(Group: Integer; HashToElement: Boolean; Token: PByte; TokenLength: Integer;
  Output: PByte): Integer;
{ An anti-clogging token for a station's address: HMAC-SHA256 under the
  access point's secret (32 bytes). }
procedure ComputeAntiCloggingToken(Secret: PByte; SecretLength: Integer; const Address: TMacAddress; Token: PByte);
{ k, keyseed, KCK, PMK and PMKID from both commits. }
function ProcessSaeCommit(var Session: TSaeSession): Boolean;
function WriteSaeConfirm(var Session: TSaeSession; Output: PByte): Integer;
function CheckSaeConfirm(constref Session: TSaeSession; Data: PByte; Length: Integer): Boolean;
{ The hash length of the session's keys (32, 48 or 64). }
function SaeHashLength(constref Session: TSaeSession): Integer;
procedure WipeSae(var Session: TSaeSession);
{ x || y of the PWE, for tests. }
function SaePweBytes(constref Session: TSaeSession; Output: PByte): Boolean;

implementation

uses
  Crypto.Digests,
  Crypto.Hmac,
  Crypto.Hkdf,
  Crypto.Random;

const
  MinimumHuntingRounds = 40;
  MaximumHuntingRounds = 200;

function SaeGroupSupported(Group: Integer): Boolean;
begin
  Result := Group in [SaeGroup19, SaeGroup20, SaeGroup21];
end;

function DigestOfLength(HashLength: Integer): TDigestAlgorithm;
begin
  case HashLength of
    48: Result := DigestSha384;
    64: Result := DigestSha512;
  else
    Result := DigestSha256;
  end;
end;

{ The hash of a prime of PrimeBytes for hash to element. }
function PrimeHashLength(PrimeBytes: Integer): Integer;
begin
  if PrimeBytes <= 32 then
    Result := 32
  else if PrimeBytes <= 48 then
    Result := 48
  else
    Result := 64;
end;

function SaeHashLength(constref Session: TSaeSession): Integer;
begin
  if Session.HashToElement then
    Result := PrimeHashLength(Session.PrimeBytes)
  else
    Result := 32;
end;

function BeginSae(out Session: TSaeSession; Group: Integer): Boolean;
begin
  FillChar(Session, SizeOf(Session), 0);
  Result := PrepareSecretCurve(Group, Session.Curve);
  Session.Group := Group;
  Session.PrimeBytes := Session.Curve.CoordinateBytes;
end;

procedure WipeSae(var Session: TSaeSession);
begin
  FillChar(Session, SizeOf(Session), 0);
end;

function SaePweBytes(constref Session: TSaeSession; Output: PByte): Boolean;
begin
  Result := SecretPointToBytes(Session.Curve, Session.Pwe, Output);
end;

function FirstAddressHigher(const Address1, Address2: TMacAddress): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if Address1[Index] <> Address2[Index] then
      Exit(Address1[Index] > Address2[Index]);
  Result := False;
end;

{ MAX(A, B) || MIN(A, B). }
procedure OrderAddresses(const Address1, Address2: TMacAddress; Output: PByte);
begin
  if FirstAddressHigher(Address1, Address2) then
  begin
    Move(Address1[0], Output^, 6);
    Move(Address2[0], Output[6], 6);
  end
  else
  begin
    Move(Address2[0], Output^, 6);
    Move(Address1[0], Output[6], 6);
  end;
end;

{ Bytes shifted right by Count bits (1-7). }
procedure ShiftBytesRight(Bytes: PByte; Length, Count: Integer);
var
  Index: Integer;
begin
  for Index := Length - 1 downto 1 do
    Bytes[Index] := Byte((Bytes[Index] shr Count) or (Bytes[Index - 1] shl (8 - Count)));
  Bytes[0] := Bytes[0] shr Count;
end;

function DeriveSaePweHuntAndPeck(var Session: TSaeSession; const Address1, Address2: TMacAddress;
  const Password: string): Boolean;
var
  Addresses: array[0..11] of Byte;
  Counter: Byte;
  Context: THmacContext;
  Seed: TDigestOutput;
  Value: array[0..SaeMaximumPrimeBytes - 1] of Byte;
  PrimeBytesValue: array[0..SaeMaximumPrimeBytes - 1] of Byte;
  Candidate, CandidateMont, RightSide, FoundX, XMont, Y, YOrdinary, NegatedY: TSecretNumber;
  FoundMask, Take, SeedOddMask, FlipMask: LongWord;
  Bits, Length_: Integer;
begin
  Result := False;
  Session.OwnAddressHigher := FirstAddressHigher(Address1, Address2);
  OrderAddresses(Address1, Address2, @Addresses[0]);
  Length_ := Session.PrimeBytes;
  Bits := Session.Curve.Field.Bits;
  SecretNumberToBytes(Session.Curve.Field.Value, @PrimeBytesValue[0], Length_);
  FoundMask := 0;
  SeedOddMask := 0;
  FillChar(FoundX, SizeOf(FoundX), 0);
  Counter := 1;
  while (Counter <= MinimumHuntingRounds) or (FoundMask = 0) do
  begin
    if Counter > MaximumHuntingRounds then
      Exit;
    BeginHmac(Context, DigestSha256, @Addresses[0], 12);
    UpdateHmac(Context, PByte(PChar(Password)), System.Length(Password));
    UpdateHmac(Context, @Counter, 1);
    FinishHmac(Context, Seed);
    KdfHash(32, @Seed[0], 32, 'SAE Hunting and Pecking', @PrimeBytesValue[0], Length_, @Value[0], Bits);
    if Bits mod 8 <> 0 then
      ShiftBytesRight(@Value[0], Length_, 8 - Bits mod 8);
    SecretNumberFromBytes(@Value[0], Length_, Candidate);
    ToMontgomery(Session.Curve.Field, Candidate, CandidateMont);
    CurveRightSide(Session.Curve, CandidateMont, RightSide);
    Take := SecretLessMask(Candidate, Session.Curve.Field.Value, Session.Curve.Field.Width) and
      QuadraticResidueMask(Session.Curve, RightSide) and not FoundMask;
    SecretSelect(FoundX, Candidate, Take);
    SeedOddMask := (SeedOddMask and not Take) or (MaskOfBit(Seed[31]) and Take);
    FoundMask := FoundMask or Take;
    Inc(Counter);
  end;
  ToMontgomery(Session.Curve.Field, FoundX, XMont);
  CurveRightSide(Session.Curve, XMont, RightSide);
  FieldSquareRoot(Session.Curve, RightSide, Y);
  FromMontgomery(Session.Curve.Field, Y, YOrdinary);
  { y keeps the seed's parity: negated by a mask otherwise. }
  FlipMask := MaskOfBit(YOrdinary[0]) xor SeedOddMask;
  FieldNegate(Session.Curve, Y, NegatedY);
  SecretSelect(Y, NegatedY, FlipMask);
  SecretPointFromAffine(Session.Curve, XMont, Y, Session.Pwe);
  Session.HashToElement := False;
  FillChar(Seed, SizeOf(Seed), 0);
  FillChar(Value, SizeOf(Value), 0);
  WipeSecret(FoundX);
  WipeSecret(XMont);
  WipeSecret(Y);
  WipeSecret(Candidate);
  Result := True;
end;

function SswuParameter(Group: Integer): LongWord;
begin
  case Group of
    SaeGroup19: Result := 10;
    SaeGroup20: Result := 12;
  else
    Result := 4;
  end;
end;

{ Simplified SWU (z = -10, -12 or -4), in constant time, as
  12.4.4.2.3 and hostapd's sswu(). U is an ordinary number below p. }
procedure MapToCurve(constref Curve: TSecretCurve; constref U: TSecretNumber; out Point: TSecretPoint);
var
  Small, Z, A, UMont, U2, T1, T2, M, T, Product, Inverse, NegatedB, X1A, X1B, X1, Gx1, X2, Gx2, V, X, Y,
    YOrdinary, NegatedY, OnePlusT: TSecretNumber;
  ZeroM, Square, Flip: LongWord;
begin
  SetSecretSmall(Small, SswuParameter(Curve.Group));
  FieldNegate(Curve, Small, T1);
  ToMontgomery(Curve.Field, T1, Z);
  SetSecretSmall(Small, 3);
  FieldNegate(Curve, Small, T1);
  ToMontgomery(Curve.Field, T1, A);
  ToMontgomery(Curve.Field, U, UMont);
  { m = z^2 u^4 + z u^2 = t1^2 + t1 with t1 = z u^2. }
  ModularMultiply(Curve.Field, UMont, UMont, U2);
  ModularMultiply(Curve.Field, Z, U2, T1);
  ModularMultiply(Curve.Field, T1, T1, T2);
  ModularAdd(Curve.Field, T1, T2, M);
  ZeroM := SecretZeroMask(M, Curve.Field.Width);
  { t = 1/m (0 when m is). }
  ModularInvert(Curve.Field, M, T);
  { x1 = b / (z a) when m = 0, else (-b / a) (1 + t). }
  ModularMultiply(Curve.Field, Z, A, Product);
  ModularInvert(Curve.Field, Product, Inverse);
  ModularMultiply(Curve.Field, Curve.B, Inverse, X1A);
  FieldNegate(Curve, Curve.B, NegatedB);
  ModularInvert(Curve.Field, A, Inverse);
  ModularMultiply(Curve.Field, NegatedB, Inverse, Product);
  ModularAdd(Curve.Field, Curve.Field.One, T, OnePlusT);
  ModularMultiply(Curve.Field, Product, OnePlusT, X1B);
  X1 := X1B;
  SecretSelect(X1, X1A, ZeroM);
  CurveRightSide(Curve, X1, Gx1);
  { x2 = z u^2 x1. }
  ModularMultiply(Curve.Field, T1, X1, X2);
  CurveRightSide(Curve, X2, Gx2);
  Square := QuadraticResidueMask(Curve, Gx1);
  V := Gx2;
  SecretSelect(V, Gx1, Square);
  X := X2;
  SecretSelect(X, X1, Square);
  FieldSquareRoot(Curve, V, Y);
  FromMontgomery(Curve.Field, Y, YOrdinary);
  Flip := MaskOfBit(U[0] xor YOrdinary[0]);
  FieldNegate(Curve, Y, NegatedY);
  SecretSelect(Y, NegatedY, Flip);
  SecretPointFromAffine(Curve, X, Y, Point);
  WipeSecret(UMont);
  WipeSecret(U2);
  WipeSecret(T1);
  WipeSecret(T2);
  WipeSecret(X1);
  WipeSecret(X2);
end;

function DeriveSaePt(Group: Integer; Ssid: PByte; SsidLength: Integer; const Password, Identifier: string;
  out Pt: TSaePt): Boolean;
var
  Curve: TSecretCurve;
  Material: string;
  Seed: TDigestOutput;
  Value: array[0..SaeMaximumPrimeBytes + SaeMaximumPrimeBytes div 2] of Byte;
  U: TSecretNumber;
  First, Second: TSecretPoint;
  HashLength, ValueLength: Integer;
  Algorithm: TDigestAlgorithm;
  X, Y: TSecretNumber;
begin
  FillChar(Pt, SizeOf(Pt), 0);
  Result := PrepareSecretCurve(Group, Curve);
  if not Result then
    Exit;
  Pt.Group := Group;
  HashLength := PrimeHashLength(Curve.CoordinateBytes);
  Algorithm := DigestOfLength(HashLength);
  ValueLength := Curve.CoordinateBytes + (Curve.CoordinateBytes + 1) div 2;
  Material := Password + Identifier;
  HkdfExtract(Algorithm, Ssid, SsidLength, PByte(PChar(Material)), System.Length(Material), Seed);
  Result := HkdfExpand(Algorithm, @Seed[0], HashLength, PByte(PChar('SAE Hash to Element u1 P1')), 25, @Value[0],
    ValueLength);
  ReduceBytes(Curve.Field, @Value[0], ValueLength, U);
  MapToCurve(Curve, U, First);
  Result := Result and HkdfExpand(Algorithm, @Seed[0], HashLength, PByte(PChar('SAE Hash to Element u2 P2')), 25,
    @Value[0], ValueLength);
  ReduceBytes(Curve.Field, @Value[0], ValueLength, U);
  MapToCurve(Curve, U, Second);
  SecretAddPoints(Curve, First, Second, Pt.Point);
  FillChar(Seed, SizeOf(Seed), 0);
  FillChar(Value, SizeOf(Value), 0);
  WipeSecret(U);
  Result := Result and SecretToAffine(Curve, Pt.Point, X, Y);
end;

function DeriveSaePweFromPt(var Session: TSaeSession; constref Pt: TSaePt;
  const Address1, Address2: TMacAddress): Boolean;
var
  Addresses: array[0..11] of Byte;
  Salt: array[0..SaeMaximumHashBytes - 1] of Byte;
  Hash: TDigestOutput;
  HashLength: Integer;
  Reduced, One, Scalar: TSecretNumber;
  OrderLessOne: TSecretModulus;
  X, Y: TSecretNumber;
begin
  Result := False;
  if Pt.Group <> Session.Group then
    Exit;
  Session.OwnAddressHigher := FirstAddressHigher(Address1, Address2);
  OrderAddresses(Address1, Address2, @Addresses[0]);
  HashLength := PrimeHashLength(Session.PrimeBytes);
  FillChar(Salt, SizeOf(Salt), 0);
  HkdfExtract(DigestOfLength(HashLength), @Salt[0], HashLength, @Addresses[0], 12, Hash);
  { val = val mod (r - 1) + 1 (public: from the addresses). }
  OrderLessOne := Session.Curve.Order;
  OrderLessOne.Value[0] := OrderLessOne.Value[0] - 1;
  ReduceBytes(OrderLessOne, @Hash[0], HashLength, Reduced);
  SetSecretSmall(One, 1);
  AddReduced(Session.Curve.Order, Reduced, One, Scalar);
  SecretMultiplyPoint(Session.Curve, Scalar, Pt.Point, Session.Pwe);
  Session.HashToElement := True;
  Result := SecretToAffine(Session.Curve, Session.Pwe, X, Y);
end;

procedure RandomScalar(constref Curve: TSecretCurve; out Scalar: TSecretNumber);
var
  Bytes: array[0..SaeMaximumPrimeBytes - 1] of Byte;
  Two: TSecretNumber;
  Extra: Integer;
begin
  SetSecretSmall(Two, 2);
  Extra := 8 * Curve.OrderBytes - Curve.Order.Bits;
  repeat
    RandomBytes(@Bytes[0], Curve.OrderBytes);
    Bytes[0] := Bytes[0] and Byte($FF shr Extra);
    SecretNumberFromBytes(@Bytes[0], Curve.OrderBytes, Scalar);
  until (SecretLessMask(Scalar, Curve.Order.Value, Curve.Order.Width) <> 0) and
    (SecretLessMask(Scalar, Two, Curve.Order.Width) = 0);
  FillChar(Bytes, SizeOf(Bytes), 0);
end;

function MakeSaeCommit(var Session: TSaeSession; Rand: PByte; Mask: PByte): Boolean;
var
  Two: TSecretNumber;
  Element: TSecretPoint;
  Attempt: Integer;
begin
  Result := False;
  SetSecretSmall(Two, 2);
  for Attempt := 1 to 16 do
  begin
    if Rand <> nil then
      SecretNumberFromBytes(Rand, Session.Curve.OrderBytes, Session.Rand)
    else
      RandomScalar(Session.Curve, Session.Rand);
    if Mask <> nil then
      SecretNumberFromBytes(Mask, Session.Curve.OrderBytes, Session.Mask)
    else
      RandomScalar(Session.Curve, Session.Mask);
    AddReduced(Session.Curve.Order, Session.Rand, Session.Mask, Session.OwnScalar);
    { The commit scalar is public: comparing it may branch. }
    if SecretLessMask(Session.OwnScalar, Two, Session.Curve.Order.Width) = 0 then
      Break;
  end;
  if SecretLessMask(Session.OwnScalar, Two, Session.Curve.Order.Width) <> 0 then
    Exit;
  SecretMultiplyPoint(Session.Curve, Session.Mask, Session.Pwe, Element);
  SecretNegatePoint(Session.Curve, Element);
  Result := SecretPointToBytes(Session.Curve, Element, @Session.OwnElement[0]);
  Session.SendConfirm := 1;
end;

function PutExtension(Output: PByte; Identifier: Byte; Data: PByte; Length: Integer): Integer;
begin
  Output[0] := 255;
  Output[1] := 1 + Length;
  Output[2] := Identifier;
  if Length > 0 then
    Move(Data^, Output[3], Length);
  Result := 3 + Length;
end;

function WriteSaeCommit(constref Session: TSaeSession; Output: PByte): Integer;
var
  Position, Index: Integer;
  Groups: array[0..15] of Byte;
  Suite: array[0..3] of Byte;
begin
  Output[0] := Session.Group and $FF;
  Output[1] := Session.Group shr 8;
  Position := 2;
  if not Session.HashToElement and (Session.TokenLength > 0) then
  begin
    Move(Session.Token[0], Output[Position], Session.TokenLength);
    Inc(Position, Session.TokenLength);
  end;
  SecretNumberToBytes(Session.OwnScalar, Output + Position, Session.PrimeBytes);
  Inc(Position, Session.PrimeBytes);
  Move(Session.OwnElement[0], Output[Position], 2 * Session.PrimeBytes);
  Inc(Position, 2 * Session.PrimeBytes);
  if Session.HashToElement and (Session.OwnRejected.Count > 0) then
  begin
    for Index := 0 to Session.OwnRejected.Count - 1 do
    begin
      Groups[2 * Index] := Session.OwnRejected.Groups[Index] and $FF;
      Groups[2 * Index + 1] := Session.OwnRejected.Groups[Index] shr 8;
    end;
    Inc(Position, PutExtension(Output + Position, ExtensionRejectedGroups, @Groups[0], 2 * Session.OwnRejected.Count));
  end;
  if Session.HashToElement and (Session.TokenLength > 0) then
    Inc(Position, PutExtension(Output + Position, ExtensionAntiCloggingToken, @Session.Token[0], Session.TokenLength));
  if Session.ExtendedKey then
  begin
    Suite[0] := $00;
    Suite[1] := $0F;
    Suite[2] := $AC;
    Suite[3] := AkmSaeExt;
    Inc(Position, PutExtension(Output + Position, ExtensionAkmSuiteSelector, @Suite[0], 4));
  end;
  Result := Position;
end;

function ParseSaeCommit(var Session: TSaeSession; Data: PByte; Length: Integer; ExpectedTokenLength: Integer): Word;
var
  Group: Word;
  Position, ElementLength, Index: Integer;
  One: TSecretNumber;
begin
  if Length < 2 then
    Exit(1);
  Group := Data[0] or (Data[1] shl 8);
  if Group <> Session.Group then
    Exit(SaeStatusUnsupportedGroup);
  Position := 2;
  Session.PeerTokenLength := 0;
  Session.PeerRejected.Count := 0;
  Session.PeerAkmSuite := 0;
  if not Session.HashToElement and (ExpectedTokenLength > 0) and
    (Length >= 2 + ExpectedTokenLength + 3 * Session.PrimeBytes) and (ExpectedTokenLength <= SaeMaximumTokenBytes) then
  begin
    Session.PeerTokenLength := ExpectedTokenLength;
    Move(Data[2], Session.PeerToken[0], ExpectedTokenLength);
    Inc(Position, ExpectedTokenLength);
  end;
  if Length < Position + 3 * Session.PrimeBytes then
    Exit(1);
  SecretNumberFromBytes(Data + Position, Session.PrimeBytes, Session.PeerScalar);
  SetSecretSmall(One, 1);
  { 1 < scalar < r (public values). }
  if (SecretLessMask(One, Session.PeerScalar, Session.Curve.Order.Width) = 0) or
    (SecretLessMask(Session.PeerScalar, Session.Curve.Order.Value, Session.Curve.Order.Width) = 0) then
    Exit(1);
  Inc(Position, Session.PrimeBytes);
  Move(Data[Position], Session.PeerElement[0], 2 * Session.PrimeBytes);
  if not SecretPointFromBytes(Session.Curve, @Session.PeerElement[0], Session.PeerElementPoint) then
    Exit(1);
  Inc(Position, 2 * Session.PrimeBytes);
  { A reflection of our own commit is an attack (12.4.5.4). }
  if (SecretEqualMask(Session.PeerScalar, Session.OwnScalar, Session.Curve.Order.Width) <> 0) and
    (CompareByte(Session.PeerElement[0], Session.OwnElement[0], 2 * Session.PrimeBytes) = 0) then
    Exit(1);
  { Elements after: password identifier, rejected groups, the token's
    container, the AKM suite selector. }
  while Position + 3 <= Length do
  begin
    ElementLength := Data[Position + 1];
    if (Data[Position] <> 255) or (Position + 2 + ElementLength > Length) or (ElementLength < 1) then
      Break;
    case Data[Position + 2] of
      ExtensionRejectedGroups:
        for Index := 0 to (ElementLength - 1) div 2 - 1 do
          if Session.PeerRejected.Count < 8 then
          begin
            Session.PeerRejected.Groups[Session.PeerRejected.Count] := Data[Position + 3 + 2 * Index] or
              (Data[Position + 4 + 2 * Index] shl 8);
            Inc(Session.PeerRejected.Count);
          end;
      ExtensionAntiCloggingToken:
        if ElementLength - 1 <= SaeMaximumTokenBytes then
        begin
          Session.PeerTokenLength := ElementLength - 1;
          Move(Data[Position + 3], Session.PeerToken[0], ElementLength - 1);
        end;
      ExtensionAkmSuiteSelector:
        if ElementLength >= 5 then
          Session.PeerAkmSuite := Data[Position + 6];
    end;
    Inc(Position, 2 + ElementLength);
  end;
  { SAE-EXT-KEY: the peer names the same AKM. }
  if Session.ExtendedKey and (Session.PeerAkmSuite <> AkmSaeExt) then
    Exit(1);
  Result := 0;
end;

function TakeSaeTokenRequest(var Session: TSaeSession; Body: PByte; Length: Integer): Boolean;
var
  TokenLength: Integer;
begin
  Result := False;
  if Length <= 2 then
    Exit;
  if Session.HashToElement then
  begin
    { The token's container element. }
    if (Length < 2 + 3) or (Body[2] <> 255) or (Body[4] <> ExtensionAntiCloggingToken) then
      Exit;
    TokenLength := Body[3] - 1;
    if (TokenLength <= 0) or (5 + TokenLength > Length) or (TokenLength > SaeMaximumTokenBytes) then
      Exit;
    Move(Body[5], Session.Token[0], TokenLength);
  end
  else
  begin
    TokenLength := Length - 2;
    if TokenLength > SaeMaximumTokenBytes then
      Exit;
    Move(Body[2], Session.Token[0], TokenLength);
  end;
  Session.TokenLength := TokenLength;
  Result := True;
end;

function WriteSaeTokenRequest(Group: Integer; HashToElement: Boolean; Token: PByte; TokenLength: Integer;
  Output: PByte): Integer;
begin
  Output[0] := Group and $FF;
  Output[1] := Group shr 8;
  if HashToElement then
    Result := 2 + PutExtension(Output + 2, ExtensionAntiCloggingToken, Token, TokenLength)
  else
  begin
    Move(Token^, Output[2], TokenLength);
    Result := 2 + TokenLength;
  end;
end;

procedure ComputeAntiCloggingToken(Secret: PByte; SecretLength: Integer; const Address: TMacAddress; Token: PByte);
var
  Digest: TDigestOutput;
begin
  ComputeHmac(DigestSha256, Secret, SecretLength, @Address[0], 6, Digest);
  Move(Digest[0], Token^, 32);
end;

function ProcessSaeCommit(var Session: TSaeSession): Boolean;
var
  Product, Sum, K: TSecretPoint;
  KX, KY: TSecretNumber;
  KBytes: array[0..SaeMaximumPrimeBytes - 1] of Byte;
  Salt: array[0..2 * 16 + SaeMaximumHashBytes - 1] of Byte;
  SaltLength, HashLength, PmkLength, Index: Integer;
  Keyseed: TDigestOutput;
  Value: TSecretNumber;
  ValueBytes: array[0..SaeMaximumPrimeBytes - 1] of Byte;
  Keys: array[0..2 * SaeMaximumHashBytes - 1] of Byte;

  procedure AddGroups(constref List: TSaeGroupList);
  var
    Item: Integer;
  begin
    for Item := 0 to List.Count - 1 do
    begin
      Salt[SaltLength] := List.Groups[Item] and $FF;
      Salt[SaltLength + 1] := List.Groups[Item] shr 8;
      Inc(SaltLength, 2);
    end;
  end;

begin
  Result := False;
  SecretMultiplyPoint(Session.Curve, Session.PeerScalar, Session.Pwe, Product);
  SecretAddPoints(Session.Curve, Product, Session.PeerElementPoint, Sum);
  SecretMultiplyPoint(Session.Curve, Session.Rand, Sum, K);
  if not SecretToAffine(Session.Curve, K, KX, KY) then
    Exit;
  SecretNumberToBytes(KX, @KBytes[0], Session.PrimeBytes);
  HashLength := SaeHashLength(Session);
  if Session.ExtendedKey then
    PmkLength := HashLength
  else
    PmkLength := PmkBytes;
  { keyseed = H(salt, k): the salt is the rejected groups (H2E, when
    any; the higher address's first) or zeros. }
  SaltLength := 0;
  if Session.HashToElement and ((Session.OwnRejected.Count > 0) or (Session.PeerRejected.Count > 0)) then
  begin
    if Session.OwnAddressHigher then
    begin
      AddGroups(Session.OwnRejected);
      AddGroups(Session.PeerRejected);
    end
    else
    begin
      AddGroups(Session.PeerRejected);
      AddGroups(Session.OwnRejected);
    end;
  end
  else
  begin
    FillChar(Salt, HashLength, 0);
    SaltLength := HashLength;
  end;
  HkdfExtract(DigestOfLength(HashLength), @Salt[0], SaltLength, @KBytes[0], Session.PrimeBytes, Keyseed);
  AddReduced(Session.Curve.Order, Session.OwnScalar, Session.PeerScalar, Value);
  SecretNumberToBytes(Value, @ValueBytes[0], Session.Curve.OrderBytes);
  KdfHash(HashLength, @Keyseed[0], HashLength, 'SAE KCK and PMK', @ValueBytes[0], Session.Curve.OrderBytes,
    @Keys[0], 8 * (HashLength + PmkLength));
  Session.KckLength := HashLength;
  Move(Keys[0], Session.Kck[0], HashLength);
  Session.PmkLength := PmkLength;
  Move(Keys[HashLength], Session.Pmk[0], PmkLength);
  Move(ValueBytes[0], Session.Pmkid[0], 16);
  for Index := 0 to High(Keys) do
    Keys[Index] := 0;
  FillChar(Keyseed, SizeOf(Keyseed), 0);
  FillChar(KBytes, SizeOf(KBytes), 0);
  WipeSecret(KX);
  WipeSecret(KY);
  Result := True;
end;

procedure ComputeConfirm(constref Session: TSaeSession; SendConfirm: Word; constref Scalar1: TSecretNumber;
  Element1: PByte; constref Scalar2: TSecretNumber; Element2: PByte; Output: PByte);
var
  Context: THmacContext;
  Counter: array[0..1] of Byte;
  ScalarBytes: array[0..SaeMaximumPrimeBytes - 1] of Byte;
  Digest: TDigestOutput;
begin
  Counter[0] := SendConfirm and $FF;
  Counter[1] := SendConfirm shr 8;
  BeginHmac(Context, DigestOfLength(Session.KckLength), @Session.Kck[0], Session.KckLength);
  UpdateHmac(Context, @Counter[0], 2);
  SecretNumberToBytes(Scalar1, @ScalarBytes[0], Session.PrimeBytes);
  UpdateHmac(Context, @ScalarBytes[0], Session.PrimeBytes);
  UpdateHmac(Context, Element1, 2 * Session.PrimeBytes);
  SecretNumberToBytes(Scalar2, @ScalarBytes[0], Session.PrimeBytes);
  UpdateHmac(Context, @ScalarBytes[0], Session.PrimeBytes);
  UpdateHmac(Context, Element2, 2 * Session.PrimeBytes);
  FinishHmac(Context, Digest);
  Move(Digest[0], Output^, Session.KckLength);
end;

function WriteSaeConfirm(var Session: TSaeSession; Output: PByte): Integer;
begin
  Output[0] := Session.SendConfirm and $FF;
  Output[1] := Session.SendConfirm shr 8;
  ComputeConfirm(Session, Session.SendConfirm, Session.OwnScalar, @Session.OwnElement[0], Session.PeerScalar,
    @Session.PeerElement[0], Output + 2);
  Result := 2 + Session.KckLength;
end;

function CheckSaeConfirm(constref Session: TSaeSession; Data: PByte; Length: Integer): Boolean;
var
  Expected: array[0..SaeMaximumHashBytes - 1] of Byte;
  Index: Integer;
  Difference: Byte;
begin
  Result := False;
  if (Session.KckLength = 0) or (Length < 2 + Session.KckLength) then
    Exit;
  ComputeConfirm(Session, Data[0] or (Data[1] shl 8), Session.PeerScalar, @Session.PeerElement[0],
    Session.OwnScalar, @Session.OwnElement[0], @Expected[0]);
  Difference := 0;
  for Index := 0 to Session.KckLength - 1 do
    Difference := Difference or (Expected[Index] xor Data[2 + Index]);
  Result := Difference = 0;
end;

end.
