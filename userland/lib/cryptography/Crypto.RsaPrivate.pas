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
  RSA with the private key (RFC 8017): PKCS #1 v1.5 and PSS signatures,
  and OAEP encryption (with the public key) and decryption. The private
  key operation is m^d mod n (no CRT). Digests: SHA-1, SHA-256, SHA-384
  and SHA-512; MGF1 uses the same digest. Callers hash the message to
  sign themselves.

  Signatures and ciphertexts are exactly as long as the modulus
  (ModulusBytes).
}
unit Crypto.RsaPrivate;

{$mode objfpc}
{$pointermath on}

interface

uses
  Crypto.BigNumbers,
  Crypto.Digests,
  Crypto.Rsa;

type
  TRsaPrivateKey = record
    Modulus: TMontgomeryModulus;
    PrivateExponent: TBigNumber;
    ModulusBits: Integer;
    ModulusBytes: Integer;
  end;

{ From the big endian modulus and private exponent; False for a modulus
  that is even, too small or too large, or an exponent not below it. }
function PrepareRsaPrivateKey(out Key: TRsaPrivateKey; Modulus: PByte; ModulusLength: PtrUInt;
  PrivateExponent: PByte; PrivateExponentLength: PtrUInt): Boolean;
procedure WipeRsaPrivateKey(var Key: TRsaPrivateKey);

{ Signature: ModulusBytes bytes. False when the key is too small for the
  digest. }
function SignRsaPkcs1(constref Key: TRsaPrivateKey; Algorithm: TDigestAlgorithm; Digest: PByte;
  Signature: PByte): Boolean;
{ A random salt of SaltLength bytes. }
function SignRsaPss(constref Key: TRsaPrivateKey; Algorithm: TDigestAlgorithm; Digest: PByte; SaltLength: Integer;
  Signature: PByte): Boolean;

{ Output: ModulusBytes bytes. False when the message is too long (more
  than ModulusBytes - 2 * digest size - 2 bytes). }
function EncryptRsaOaep(constref Key: TRsaPublicKey; Algorithm: TDigestAlgorithm; LabelBytes: PByte;
  LabelLength: PtrUInt; Message: PByte; MessageLength: PtrUInt; Output: PByte): Boolean;
{ Output needs room for ModulusBytes bytes; False for a ciphertext that
  does not decrypt (one answer for every kind of failure). }
function DecryptRsaOaep(constref Key: TRsaPrivateKey; Algorithm: TDigestAlgorithm; LabelBytes: PByte;
  LabelLength: PtrUInt; Ciphertext: PByte; CiphertextLength: PtrUInt; Output: PByte;
  out OutputLength: Integer): Boolean;

implementation

uses
  Crypto.Bits,
  Crypto.Random;

const
  SupportedDigests = [DigestSha1, DigestSha256, DigestSha384, DigestSha512];

function PrepareRsaPrivateKey(out Key: TRsaPrivateKey; Modulus: PByte; ModulusLength: PtrUInt;
  PrivateExponent: PByte; PrivateExponentLength: PtrUInt): Boolean;
var
  ModulusNumber: TBigNumber;
begin
  FillChar(Key, SizeOf(Key), 0);
  if not BigNumberFromBytes(ModulusNumber, Modulus, ModulusLength) then
    Exit(False);
  if not BigNumberFromBytes(Key.PrivateExponent, PrivateExponent, PrivateExponentLength) then
    Exit(False);
  Key.ModulusBits := BigNumberBitLength(ModulusNumber);
  if (Key.ModulusBits < 512) or (Key.ModulusBits > 8192) then
    Exit(False);
  if BigNumberIsZero(Key.PrivateExponent) or (CompareBigNumbers(Key.PrivateExponent, ModulusNumber) >= 0) then
    Exit(False);
  if not PrepareMontgomeryModulus(Key.Modulus, ModulusNumber) then
    Exit(False);
  Key.ModulusBytes := (Key.ModulusBits + 7) div 8;
  Result := True;
end;

procedure WipeRsaPrivateKey(var Key: TRsaPrivateKey);
begin
  WipeMemory(@Key, SizeOf(Key));
end;

{ Input^d mod n, Input being ModulusBytes big endian bytes below n. }
function ApplyPrivateKey(constref Key: TRsaPrivateKey; Input: PByte; Output: PByte): Boolean;
var
  Value, Outcome: TBigNumber;
begin
  if not BigNumberFromBytes(Value, Input, Key.ModulusBytes) then
    Exit(False);
  if CompareBigNumbers(Value, Key.Modulus.Modulus) >= 0 then
    Exit(False);
  ModularPower(Key.Modulus, Value, Key.PrivateExponent, Outcome);
  Result := BigNumberToBytes(Outcome, Output, Key.ModulusBytes);
  WipeMemory(@Outcome, SizeOf(Outcome));
end;

function SignRsaPkcs1(constref Key: TRsaPrivateKey; Algorithm: TDigestAlgorithm; Digest: PByte;
  Signature: PByte): Boolean;
var
  Encoded: array[0..BigNumberMaximumBytes - 1] of Byte;
  Prefix: PByte;
  PrefixLength, HashLength, PaddingEnd, Index: Integer;
begin
  Result := False;
  if not DigestInfoPrefix(Algorithm, Prefix, PrefixLength) then
    Exit;
  HashLength := DigestSize(Algorithm);
  if Key.ModulusBytes < PrefixLength + HashLength + 11 then
    Exit;
  { EM = 00 01 FF..FF 00 DigestInfo digest. }
  PaddingEnd := Key.ModulusBytes - PrefixLength - HashLength - 1;
  Encoded[0] := 0;
  Encoded[1] := 1;
  for Index := 2 to PaddingEnd - 1 do
    Encoded[Index] := $FF;
  Encoded[PaddingEnd] := 0;
  Move(Prefix^, Encoded[PaddingEnd + 1], PrefixLength);
  Move(Digest^, Encoded[PaddingEnd + 1 + PrefixLength], HashLength);
  Result := ApplyPrivateKey(Key, @Encoded[0], Signature);
end;

function SignRsaPss(constref Key: TRsaPrivateKey; Algorithm: TDigestAlgorithm; Digest: PByte; SaltLength: Integer;
  Signature: PByte): Boolean;
var
  Encoded: array[0..BigNumberMaximumBytes - 1] of Byte;
  Salt: array[0..BigNumberMaximumBytes - 1] of Byte;
  Zeros: array[0..7] of Byte;
  Context: TDigestContext;
  Hash: TDigestOutput;
  EncodedMessage: PByte;
  EncodedBits, EncodedLength, HashLength, MaskedLength, PaddingLength, UnusedBits: Integer;
begin
  Result := False;
  if not (Algorithm in SupportedDigests) or (SaltLength < 0) then
    Exit;
  HashLength := DigestSize(Algorithm);
  EncodedBits := Key.ModulusBits - 1;
  EncodedLength := (EncodedBits + 7) div 8;
  if EncodedLength < HashLength + SaltLength + 2 then
    Exit;
  if SaltLength > 0 then
    RandomBytes(@Salt[0], SaltLength);
  { H = Hash(00 x 8 || mHash || salt). }
  FillChar(Zeros, SizeOf(Zeros), 0);
  BeginDigest(Context, Algorithm);
  UpdateDigest(Context, @Zeros[0], 8);
  UpdateDigest(Context, Digest, QWord(HashLength));
  if SaltLength > 0 then
    UpdateDigest(Context, @Salt[0], QWord(SaltLength));
  FinishDigest(Context, Hash);

  { EM = maskedDB || H || BC, DB = PS (zeros) || 01 || salt; a shorter EM
    than the modulus has a zero byte before it. }
  FillChar(Encoded, Key.ModulusBytes, 0);
  EncodedMessage := @Encoded[Key.ModulusBytes - EncodedLength];
  MaskedLength := EncodedLength - HashLength - 1;
  PaddingLength := EncodedLength - HashLength - SaltLength - 2;
  EncodedMessage[PaddingLength] := 1;
  if SaltLength > 0 then
    Move(Salt[0], EncodedMessage[PaddingLength + 1], SaltLength);
  ApplyMgf1Mask(Algorithm, @Hash[0], HashLength, EncodedMessage, MaskedLength);
  UnusedBits := 8 * EncodedLength - EncodedBits;
  if UnusedBits > 0 then
    EncodedMessage[0] := EncodedMessage[0] and Byte($FF shr UnusedBits);
  Move(Hash[0], EncodedMessage[MaskedLength], HashLength);
  EncodedMessage[EncodedLength - 1] := $BC;
  Result := ApplyPrivateKey(Key, @Encoded[0], Signature);
  WipeMemory(@Salt[0], SizeOf(Salt));
end;

function EncryptRsaOaep(constref Key: TRsaPublicKey; Algorithm: TDigestAlgorithm; LabelBytes: PByte;
  LabelLength: PtrUInt; Message: PByte; MessageLength: PtrUInt; Output: PByte): Boolean;
var
  Encoded: array[0..BigNumberMaximumBytes - 1] of Byte;
  LabelHash: TDigestOutput;
  HashLength, DataLength: Integer;
  Value, Outcome: TBigNumber;
begin
  Result := False;
  if not (Algorithm in SupportedDigests) then
    Exit;
  HashLength := DigestSize(Algorithm);
  if Key.ModulusBytes < 2 * HashLength + 2 then
    Exit;
  if MessageLength > PtrUInt(Key.ModulusBytes - 2 * HashLength - 2) then
    Exit;
  ComputeDigest(Algorithm, LabelBytes, LabelLength, LabelHash);
  { EM = 00 || maskedSeed || maskedDB, DB = lHash || PS || 01 || M. }
  FillChar(Encoded, Key.ModulusBytes, 0);
  DataLength := Key.ModulusBytes - HashLength - 1;
  Move(LabelHash[0], Encoded[1 + HashLength], HashLength);
  Encoded[Key.ModulusBytes - Integer(MessageLength) - 1] := 1;
  if MessageLength > 0 then
    Move(Message^, Encoded[Key.ModulusBytes - Integer(MessageLength)], MessageLength);
  RandomBytes(@Encoded[1], HashLength);
  ApplyMgf1Mask(Algorithm, @Encoded[1], HashLength, @Encoded[1 + HashLength], DataLength);
  ApplyMgf1Mask(Algorithm, @Encoded[1 + HashLength], DataLength, @Encoded[1], HashLength);
  if not BigNumberFromBytes(Value, @Encoded[0], Key.ModulusBytes) then
    Exit;
  ModularPower(Key.Modulus, Value, Key.Exponent, Outcome);
  Result := BigNumberToBytes(Outcome, Output, Key.ModulusBytes);
  WipeMemory(@Encoded[0], SizeOf(Encoded));
end;

function DecryptRsaOaep(constref Key: TRsaPrivateKey; Algorithm: TDigestAlgorithm; LabelBytes: PByte;
  LabelLength: PtrUInt; Ciphertext: PByte; CiphertextLength: PtrUInt; Output: PByte;
  out OutputLength: Integer): Boolean;
var
  Encoded: array[0..BigNumberMaximumBytes - 1] of Byte;
  LabelHash: TDigestOutput;
  HashLength, DataLength, Index, Separator: Integer;
  Good, Stray: Boolean;
begin
  Result := False;
  OutputLength := 0;
  if not (Algorithm in SupportedDigests) then
    Exit;
  HashLength := DigestSize(Algorithm);
  if (CiphertextLength <> PtrUInt(Key.ModulusBytes)) or (Key.ModulusBytes < 2 * HashLength + 2) then
    Exit;
  if not ApplyPrivateKey(Key, Ciphertext, @Encoded[0]) then
    Exit;
  ComputeDigest(Algorithm, LabelBytes, LabelLength, LabelHash);
  DataLength := Key.ModulusBytes - HashLength - 1;
  ApplyMgf1Mask(Algorithm, @Encoded[1 + HashLength], DataLength, @Encoded[1], HashLength);
  ApplyMgf1Mask(Algorithm, @Encoded[1], HashLength, @Encoded[1 + HashLength], DataLength);
  { Every check runs, whatever fails first. }
  Good := Encoded[0] = 0;
  Good := ConstantTimeEqual(@Encoded[1 + HashLength], @LabelHash[0], HashLength) and Good;
  { PS (zeros), then 01: anything else before the 01 is bad. }
  Separator := -1;
  Stray := False;
  for Index := 1 + 2 * HashLength to Key.ModulusBytes - 1 do
    if (Separator < 0) and not Stray then
    begin
      if Encoded[Index] = 1 then
        Separator := Index
      else if Encoded[Index] <> 0 then
        Stray := True;
    end;
  if Good and not Stray and (Separator > 0) then
  begin
    OutputLength := Key.ModulusBytes - Separator - 1;
    if OutputLength > 0 then
      Move(Encoded[Separator + 1], Output^, OutputLength);
    Result := True;
  end;
  WipeMemory(@Encoded[0], SizeOf(Encoded));
end;

end.
