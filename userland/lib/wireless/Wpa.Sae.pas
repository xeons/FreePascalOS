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
  (802.11-2020 12.4), on group 19 (P-256), for either side: the station
  (the wireless service) and the simulated access point.

  The password element (PWE) comes from hunting and pecking (12.4.4.2.2:
  always at least 40 rounds, whichever finds x, as hostapd does against
  timing attacks) or from hash to element (12.4.4.2.3: PT = SSWU(u1) +
  SSWU(u2) from the SSID and password, then PWE = val * PT). Each side
  commits (scalar = rand + mask mod r, element = -(mask * PWE)), takes
  the peer's commit (checked: scalar in 2..r-1, element on the curve and
  not a reflection), derives k = x(rand * (peer-scalar * PWE +
  peer-element)), keyseed, KCK and PMK, and confirms with HMAC-SHA256
  over both commits.

  Note: the big number arithmetic underneath is not constant-time; the
  hunting loop's count is hidden, the arithmetic's timing is not
  (documented in docs/Architecture.md as a limit).
}
unit Wpa.Sae;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Crypto.BigNumbers,
  Crypto.EllipticCurves,
  Wpa.Curve,
  Wpa.Keys;

const
  SaeGroup19 = 19;
  SaeCommitBytes = 2 + PrimeBytes + 2 * PrimeBytes;
  SaeConfirmBytes = 2 + 32;
  { Status codes of SAE authentication frames. }
  SaeStatusHuntAndPeck = 0;
  SaeStatusHashToElement = 126;

type
  TSaeSession = record
    Curve: TEllipticCurve;
    HashToElement: Boolean;
    Pwe: TCurvePoint;
    Rand: TBigNumber;
    Mask: TBigNumber;
    OwnScalar: TBigNumber;
    OwnElement: TElementBytes;
    PeerScalar: TBigNumber;
    PeerElement: TElementBytes;
    PeerElementPoint: TCurvePoint;
    SendConfirm: Word;
    Kck: array[0..31] of Byte;
    Pmk: TPmk;
    Pmkid: TPmkid;
  end;

procedure BeginSae(out Session: TSaeSession);
{ PWE by hunting and pecking from both addresses and the password. False
  if no PWE was found (never in practice). }
function DeriveSaePweHuntAndPeck(var Session: TSaeSession; const Address1, Address2: TMacAddress;
  const Password: string): Boolean;
{ PT of hash to element (Identifier: the password identifier or ''). }
function DeriveSaePt(var Session: TSaeSession; Ssid: PByte; SsidLength: Integer; const Password, Identifier: string;
  out Pt: TCurvePoint): Boolean;
{ PWE = val * PT for the two addresses. }
function DeriveSaePweFromPt(var Session: TSaeSession; constref Pt: TCurvePoint;
  const Address1, Address2: TMacAddress): Boolean;
{ The commit: random rand and mask unless given (tests: Rand, Mask as
  big endian 32 bytes). }
function MakeSaeCommit(var Session: TSaeSession; Rand: PByte = nil; Mask: PByte = nil): Boolean;
{ group || scalar || element; returns the length. }
function WriteSaeCommit(constref Session: TSaeSession; Output: PByte): Integer;
{ The peer's commit body (from the group on). Returns a status code (0:
  taken). Data past the element (tokens, rejected groups) is ignored. }
function ParseSaeCommit(var Session: TSaeSession; Data: PByte; Length: Integer): Word;
{ k, keyseed, KCK, PMK and PMKID from both commits. }
function ProcessSaeCommit(var Session: TSaeSession): Boolean;
function WriteSaeConfirm(var Session: TSaeSession; Output: PByte): Integer;
function CheckSaeConfirm(constref Session: TSaeSession; Data: PByte; Length: Integer): Boolean;
procedure WipeSae(var Session: TSaeSession);

implementation

uses
  Crypto.Digests,
  Crypto.Hmac,
  Crypto.Hkdf,
  Crypto.Random;

const
  MinimumHuntingRounds = 40;

procedure BeginSae(out Session: TSaeSession);
begin
  FillChar(Session, SizeOf(Session), 0);
  PrepareGroup19(Session.Curve);
end;

procedure WipeSae(var Session: TSaeSession);
begin
  FillChar(Session, SizeOf(Session), 0);
end;

{ MAX(A, B) || MIN(A, B). }
procedure OrderAddresses(const Address1, Address2: TMacAddress; Output: PByte);
var
  Index: Integer;
  FirstIsHigher: Boolean;
begin
  FirstIsHigher := False;
  for Index := 0 to 5 do
    if Address1[Index] <> Address2[Index] then
    begin
      FirstIsHigher := Address1[Index] > Address2[Index];
      Break;
    end;
  if FirstIsHigher then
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

function DeriveSaePweHuntAndPeck(var Session: TSaeSession; const Address1, Address2: TMacAddress;
  const Password: string): Boolean;
var
  Addresses: array[0..11] of Byte;
  Counter: Byte;
  Context: THmacContext;
  Seed: TDigestOutput;
  Value: array[0..PrimeBytes - 1] of Byte;
  PrimeBytesValue: array[0..PrimeBytes - 1] of Byte;
  Candidate, YSquared, Y, Prime, NegatedY: TBigNumber;
  Found: Boolean;
  FoundX: array[0..PrimeBytes - 1] of Byte;
  SeedOdd: Boolean;
  X: TBigNumber;
begin
  Result := False;
  OrderAddresses(Address1, Address2, @Addresses[0]);
  FieldPrime(Session.Curve, Prime);
  NumberToBytes(Prime, @PrimeBytesValue[0], PrimeBytes);
  Found := False;
  SeedOdd := False;
  FillChar(FoundX, SizeOf(FoundX), 0);
  Counter := 1;
  while (Counter <= MinimumHuntingRounds) or not Found do
  begin
    if Counter > 200 then
      Exit;
    BeginHmac(Context, DigestSha256, @Addresses[0], 12);
    UpdateHmac(Context, PByte(PChar(Password)), Length(Password));
    UpdateHmac(Context, @Counter, 1);
    FinishHmac(Context, Seed);
    KdfSha(False, @Seed[0], 32, 'SAE Hunting and Pecking', @PrimeBytesValue[0], PrimeBytes, @Value[0], 256);
    NumberFromBytes(@Value[0], PrimeBytes, Candidate);
    if not Found and (CompareBigNumbers(Candidate, Prime) < 0) then
    begin
      ComputeYSquared(Session.Curve, Candidate, YSquared);
      if IsQuadraticResidue(Session.Curve, YSquared) then
      begin
        Found := True;
        Move(Value[0], FoundX[0], PrimeBytes);
        SeedOdd := (Seed[31] and 1) <> 0;
      end;
    end;
    Inc(Counter);
  end;
  NumberFromBytes(@FoundX[0], PrimeBytes, X);
  ComputeYSquared(Session.Curve, X, YSquared);
  SquareRoot(Session.Curve, YSquared, Y);
  if BigNumberBit(Y, 0) <> SeedOdd then
  begin
    SubtractBigNumbers(NegatedY, Prime, Y);
    Y := NegatedY;
  end;
  PointFromAffine(Session.Curve, X, Y, Session.Pwe);
  Session.HashToElement := False;
  FillChar(Seed, SizeOf(Seed), 0);
  Result := True;
end;

{ Simplified SWU for group 19 (z = -10), as 12.4.4.2.3 and hostapd's
  sswu(). }
procedure MapToCurve(constref Curve: TEllipticCurve; constref U: TBigNumber; out Point: TCurvePoint);
var
  Prime, Z, A, B, U2, T1, T2, M, T, X1, X2, Gx1, Gx2, V, X, Y, Small, Exponent, Inverse, One: TBigNumber;
  Field: TMontgomeryModulus;

  procedure Multiply(constref First, Second: TBigNumber; out Product: TBigNumber);
  var
    FirstMont, SecondMont, ProductMont: TBigNumber;
  begin
    ToMontgomeryForm(Field, First, FirstMont);
    ToMontgomeryForm(Field, Second, SecondMont);
    MontgomeryMultiply(Field, FirstMont, SecondMont, ProductMont);
    FromMontgomeryForm(Field, ProductMont, Product);
  end;

  procedure Add(constref First, Second: TBigNumber; out Sum: TBigNumber);
  begin
    AddModulo(First, Second, Prime, Sum);
  end;

  procedure Subtract(constref First, Second: TBigNumber; out Difference: TBigNumber);
  var
    Total: TBigNumber;
  begin
    if CompareBigNumbers(First, Second) >= 0 then
      SubtractBigNumbers(Difference, First, Second)
    else
    begin
      AddBigNumbers(Total, First, Prime);
      SubtractBigNumbers(Difference, Total, Second);
    end;
  end;

  procedure Invert(constref Value: TBigNumber; out Result: TBigNumber);
  begin
    SetBigNumberSmall(Small, 2);
    SubtractBigNumbers(Exponent, Prime, Small);
    ModularPower(Field, Value, Exponent, Result);
  end;

  procedure Cube(constref Value: TBigNumber; out Result: TBigNumber);
  var
    Square: TBigNumber;
  begin
    Multiply(Value, Value, Square);
    Multiply(Square, Value, Result);
  end;

begin
  Field := Curve.Field;
  FieldPrime(Curve, Prime);
  SetBigNumberSmall(Small, 10);
  SubtractBigNumbers(Z, Prime, Small);
  SetBigNumberSmall(Small, 3);
  SubtractBigNumbers(A, Prime, Small);
  FromMontgomeryForm(Field, Curve.B, B);
  SetBigNumberSmall(One, 1);
  { m = z^2 u^4 + z u^2 = t1^2 + t1 with t1 = z u^2. }
  Multiply(U, U, U2);
  Multiply(Z, U2, T1);
  Multiply(T1, T1, T2);
  Add(T1, T2, M);
  { t = m^(p-2) (zero when m is). }
  Invert(M, T);
  if BigNumberIsZero(M) then
  begin
    { x1 = b / (z a). }
    Multiply(Z, A, T1);
    Invert(T1, Inverse);
    Multiply(B, Inverse, X1);
  end
  else
  begin
    { x1 = (-b / a) (1 + t). }
    Subtract(Prime, B, T1);
    Invert(A, Inverse);
    Multiply(T1, Inverse, T1);
    Add(One, T, T2);
    Multiply(T1, T2, X1);
  end;
  { gx1 = x1^3 + a x1 + b. }
  Cube(X1, T1);
  Multiply(A, X1, T2);
  Add(T1, T2, T1);
  Add(T1, B, Gx1);
  { x2 = z u^2 x1, gx2 likewise. }
  Multiply(Z, U2, T1);
  Multiply(T1, X1, X2);
  Cube(X2, T1);
  Multiply(A, X2, T2);
  Add(T1, T2, T1);
  Add(T1, B, Gx2);
  if IsQuadraticResidue(Curve, Gx1) then
  begin
    V := Gx1;
    X := X1;
  end
  else
  begin
    V := Gx2;
    X := X2;
  end;
  SquareRoot(Curve, V, Y);
  if BigNumberBit(U, 0) <> BigNumberBit(Y, 0) then
    Subtract(Prime, Y, Y);
  PointFromAffine(Curve, X, Y, Point);
end;

function DeriveSaePt(var Session: TSaeSession; Ssid: PByte; SsidLength: Integer; const Password, Identifier: string;
  out Pt: TCurvePoint): Boolean;
var
  Material: string;
  Seed: TDigestOutput;
  Value: array[0..47] of Byte;
  Wide, U, Prime: TBigNumber;
  First, Second: TCurvePoint;
begin
  Material := Password + Identifier;
  HkdfExtract(DigestSha256, Ssid, SsidLength, PByte(PChar(Material)), Length(Material), Seed);
  FieldPrime(Session.Curve, Prime);
  Result := HkdfExpand(DigestSha256, @Seed[0], 32, PByte(PChar('SAE Hash to Element u1 P1')), 25, @Value[0], 48);
  NumberFromBytes(@Value[0], 48, Wide);
  ReduceModulo(Wide, Prime, U);
  MapToCurve(Session.Curve, U, First);
  Result := Result and HkdfExpand(DigestSha256, @Seed[0], 32, PByte(PChar('SAE Hash to Element u2 P2')), 25,
    @Value[0], 48);
  NumberFromBytes(@Value[0], 48, Wide);
  ReduceModulo(Wide, Prime, U);
  MapToCurve(Session.Curve, U, Second);
  AddPoints(Session.Curve, First, Second, Pt);
  FillChar(Seed, SizeOf(Seed), 0);
  Result := Result and not Pt.IsInfinity;
end;

function DeriveSaePweFromPt(var Session: TSaeSession; constref Pt: TCurvePoint;
  const Address1, Address2: TMacAddress): Boolean;
var
  Addresses: array[0..11] of Byte;
  Salt: array[0..31] of Byte;
  Hash: TDigestOutput;
  Value, Order, OrderLessOne, One, Reduced, Scalar: TBigNumber;
begin
  OrderAddresses(Address1, Address2, @Addresses[0]);
  FillChar(Salt, SizeOf(Salt), 0);
  HkdfExtract(DigestSha256, @Salt[0], 32, @Addresses[0], 12, Hash);
  NumberFromBytes(@Hash[0], 32, Value);
  GroupOrder(Session.Curve, Order);
  SetBigNumberSmall(One, 1);
  SubtractBigNumbers(OrderLessOne, Order, One);
  ReduceModulo(Value, OrderLessOne, Reduced);
  AddBigNumbers(Scalar, Reduced, One);
  MultiplyPoint(Session.Curve, Scalar, Pt, Session.Pwe);
  Session.HashToElement := True;
  Result := not Session.Pwe.IsInfinity;
end;

procedure RandomScalar(constref Order: TBigNumber; out Scalar: TBigNumber);
var
  Bytes: array[0..PrimeBytes - 1] of Byte;
  Two: TBigNumber;
begin
  SetBigNumberSmall(Two, 2);
  repeat
    RandomBytes(@Bytes[0], PrimeBytes);
    NumberFromBytes(@Bytes[0], PrimeBytes, Scalar);
  until (CompareBigNumbers(Scalar, Order) < 0) and (CompareBigNumbers(Scalar, Two) >= 0);
  FillChar(Bytes, SizeOf(Bytes), 0);
end;

function MakeSaeCommit(var Session: TSaeSession; Rand: PByte; Mask: PByte): Boolean;
var
  Order, Two: TBigNumber;
  Element: TCurvePoint;
  Attempt: Integer;
begin
  Result := False;
  GroupOrder(Session.Curve, Order);
  SetBigNumberSmall(Two, 2);
  for Attempt := 1 to 16 do
  begin
    if Rand <> nil then
      NumberFromBytes(Rand, PrimeBytes, Session.Rand)
    else
      RandomScalar(Order, Session.Rand);
    if Mask <> nil then
      NumberFromBytes(Mask, PrimeBytes, Session.Mask)
    else
      RandomScalar(Order, Session.Mask);
    AddModulo(Session.Rand, Session.Mask, Order, Session.OwnScalar);
    if CompareBigNumbers(Session.OwnScalar, Two) >= 0 then
      Break;
  end;
  if CompareBigNumbers(Session.OwnScalar, Two) < 0 then
    Exit;
  MultiplyPoint(Session.Curve, Session.Mask, Session.Pwe, Element);
  NegatePoint(Session.Curve, Element);
  Result := PointToBytes(Session.Curve, Element, @Session.OwnElement[0]);
  Session.SendConfirm := 1;
end;

function WriteSaeCommit(constref Session: TSaeSession; Output: PByte): Integer;
begin
  Output[0] := SaeGroup19;
  Output[1] := 0;
  NumberToBytes(Session.OwnScalar, Output + 2, PrimeBytes);
  Move(Session.OwnElement[0], Output[2 + PrimeBytes], 2 * PrimeBytes);
  Result := SaeCommitBytes;
end;

function ParseSaeCommit(var Session: TSaeSession; Data: PByte; Length: Integer): Word;
var
  Group: Word;
  Order, One: TBigNumber;
begin
  if Length < 2 then
    Exit(1);
  Group := Data[0] or (Data[1] shl 8);
  if Group <> SaeGroup19 then
    Exit(77);
  if Length < SaeCommitBytes then
    Exit(1);
  NumberFromBytes(Data + 2, PrimeBytes, Session.PeerScalar);
  GroupOrder(Session.Curve, Order);
  SetBigNumberSmall(One, 1);
  if (CompareBigNumbers(Session.PeerScalar, One) <= 0) or (CompareBigNumbers(Session.PeerScalar, Order) >= 0) then
    Exit(1);
  Move(Data[2 + PrimeBytes], Session.PeerElement[0], 2 * PrimeBytes);
  if not PointFromBytes(Session.Curve, @Session.PeerElement[0], Session.PeerElementPoint) then
    Exit(1);
  { A reflection of our own commit is an attack (12.4.5.4). }
  if BigNumbersEqual(Session.PeerScalar, Session.OwnScalar) and
    (CompareByte(Session.PeerElement[0], Session.OwnElement[0], 2 * PrimeBytes) = 0) then
    Exit(1);
  Result := 0;
end;

function ProcessSaeCommit(var Session: TSaeSession): Boolean;
var
  Product, Sum, K: TCurvePoint;
  KBytes: TElementBytes;
  Salt: array[0..31] of Byte;
  Keyseed: TDigestOutput;
  Order, Value: TBigNumber;
  ValueBytes: array[0..PrimeBytes - 1] of Byte;
  Keys: array[0..63] of Byte;
begin
  Result := False;
  MultiplyPoint(Session.Curve, Session.PeerScalar, Session.Pwe, Product);
  AddPoints(Session.Curve, Product, Session.PeerElementPoint, Sum);
  MultiplyPoint(Session.Curve, Session.Rand, Sum, K);
  if K.IsInfinity or not PointToBytes(Session.Curve, K, @KBytes[0]) then
    Exit;
  FillChar(Salt, SizeOf(Salt), 0);
  HkdfExtract(DigestSha256, @Salt[0], 32, @KBytes[0], PrimeBytes, Keyseed);
  GroupOrder(Session.Curve, Order);
  AddModulo(Session.OwnScalar, Session.PeerScalar, Order, Value);
  NumberToBytes(Value, @ValueBytes[0], PrimeBytes);
  KdfSha(False, @Keyseed[0], 32, 'SAE KCK and PMK', @ValueBytes[0], PrimeBytes, @Keys[0], 512);
  Move(Keys[0], Session.Kck[0], 32);
  Move(Keys[32], Session.Pmk[0], 32);
  Move(ValueBytes[0], Session.Pmkid[0], 16);
  FillChar(Keys, SizeOf(Keys), 0);
  FillChar(Keyseed, SizeOf(Keyseed), 0);
  FillChar(KBytes, SizeOf(KBytes), 0);
  Result := True;
end;

procedure ComputeConfirm(constref Session: TSaeSession; SendConfirm: Word; constref Scalar1: TBigNumber;
  Element1: PByte; constref Scalar2: TBigNumber; Element2: PByte; Output: PByte);
var
  Context: THmacContext;
  Counter: array[0..1] of Byte;
  ScalarBytes: array[0..PrimeBytes - 1] of Byte;
  Digest: TDigestOutput;
begin
  Counter[0] := SendConfirm and $FF;
  Counter[1] := SendConfirm shr 8;
  BeginHmac(Context, DigestSha256, @Session.Kck[0], 32);
  UpdateHmac(Context, @Counter[0], 2);
  NumberToBytes(Scalar1, @ScalarBytes[0], PrimeBytes);
  UpdateHmac(Context, @ScalarBytes[0], PrimeBytes);
  UpdateHmac(Context, Element1, 2 * PrimeBytes);
  NumberToBytes(Scalar2, @ScalarBytes[0], PrimeBytes);
  UpdateHmac(Context, @ScalarBytes[0], PrimeBytes);
  UpdateHmac(Context, Element2, 2 * PrimeBytes);
  FinishHmac(Context, Digest);
  Move(Digest[0], Output^, 32);
end;

function WriteSaeConfirm(var Session: TSaeSession; Output: PByte): Integer;
begin
  Output[0] := Session.SendConfirm and $FF;
  Output[1] := Session.SendConfirm shr 8;
  ComputeConfirm(Session, Session.SendConfirm, Session.OwnScalar, @Session.OwnElement[0], Session.PeerScalar,
    @Session.PeerElement[0], Output + 2);
  Result := SaeConfirmBytes;
end;

function CheckSaeConfirm(constref Session: TSaeSession; Data: PByte; Length: Integer): Boolean;
var
  Expected: array[0..31] of Byte;
  Index: Integer;
  Difference: Byte;
begin
  Result := False;
  if Length < SaeConfirmBytes then
    Exit;
  ComputeConfirm(Session, Data[0] or (Data[1] shl 8), Session.PeerScalar, @Session.PeerElement[0],
    Session.OwnScalar, @Session.OwnElement[0], @Expected[0]);
  Difference := 0;
  for Index := 0 to 31 do
    Difference := Difference or (Expected[Index] xor Data[2 + Index]);
  Result := Difference = 0;
end;

end.
