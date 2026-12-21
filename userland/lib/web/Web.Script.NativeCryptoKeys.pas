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
  The public key natives of platform/34-subtle-crypto*.js (Web
  Cryptography), over libcryptography; as in
  Web.Script.NativeCryptoCiphers, null means the operation failed.
  Curves are P-256, P-384 or P-521; points are uncompressed (04 || x ||
  y); RSA numbers are big endian bytes.

    cryptoEcGenerate(curve)                  a private key d
    cryptoEcPublic(curve, d)                 its point
    cryptoEcValidate(curve, point)           whether the point is on it
    cryptoEcdsaSign(curve, hash, d, data)    r || s
    cryptoEcdsaVerify(curve, hash, point, signature, data)
    cryptoEcdh(curve, d, point)              the shared x
    cryptoEd25519Public(seed)
    cryptoEd25519Sign(seed, data)
    cryptoEd25519Verify(publicKey, signature, data)
    cryptoX25519Public(privateKey)
    cryptoX25519(privateKey, peer)
    cryptoRsaGenerate(bits, exponent)        [n, e, d, p, q, dp, dq, qi]
    cryptoRsaSign(pss, hash, n, d, data, saltLength)
    cryptoRsaVerify(pss, hash, n, e, signature, data, saltLength)
    cryptoRsaEncrypt(hash, n, e, label, data)   OAEP
    cryptoRsaDecrypt(hash, n, d, label, data)
}
unit Web.Script.NativeCryptoKeys;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineCryptoKeyNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Functions,
  Crypto.Bits,
  Crypto.BigNumbers,
  Crypto.Digests,
  Crypto.EllipticCurves,
  Crypto.Ecdsa,
  Crypto.Ecdh,
  Crypto.KeyGeneration,
  Crypto.Ed25519,
  Crypto.X25519,
  Crypto.Random,
  Crypto.Rsa,
  Crypto.RsaPrivate,
  Crypto.RsaKeyGeneration,
  Web.Script.NativeCryptoCiphers;

type
  TKeyOperation = (OperationEcGenerate, OperationEcPublic, OperationEcValidate, OperationEcdsaSign,
    OperationEcdsaVerify, OperationEcdh, OperationEd25519Public, OperationEd25519Sign, OperationEd25519Verify,
    OperationX25519Public, OperationX25519, OperationRsaGenerate, OperationRsaSign, OperationRsaVerify,
    OperationRsaEncrypt, OperationRsaDecrypt);

const
  OperationNames: array[TKeyOperation] of string = ('cryptoEcGenerate', 'cryptoEcPublic', 'cryptoEcValidate',
    'cryptoEcdsaSign', 'cryptoEcdsaVerify', 'cryptoEcdh', 'cryptoEd25519Public', 'cryptoEd25519Sign',
    'cryptoEd25519Verify', 'cryptoX25519Public', 'cryptoX25519', 'cryptoRsaGenerate', 'cryptoRsaSign',
    'cryptoRsaVerify', 'cryptoRsaEncrypt', 'cryptoRsaDecrypt');
  X25519KeySize = 32;

type
  TKeyContext = record
    Context: TBindingContext;
    Args: PJsValueArray;
    Count: Integer;
  end;

function Bytes(constref Call: TKeyContext; Index: Integer): TBytes;
begin
  Result := CryptoBytesArgument(Call.Context, Call.Args, Call.Count, Index);
end;

function Text(constref Call: TKeyContext; Index: Integer): string;
begin
  Result := Call.Context.Engine.ToText(CryptoArgument(Call.Args, Call.Count, Index));
end;

function Number(constref Call: TKeyContext; Index: Integer): Int64;
begin
  Result := Trunc(Call.Context.Engine.ToNumber(CryptoArgument(Call.Args, Call.Count, Index)));
end;

function PointerOf(const Value: TBytes): PByte; inline;
begin
  if Length(Value) = 0 then
    Result := nil
  else
    Result := @Value[0];
end;

function CurveOf(const Name: string; out Curve: TCurveName): Boolean;
begin
  Result := True;
  if Name = 'P-256' then
    Curve := CurveP256
  else if Name = 'P-384' then
    Curve := CurveP384
  else if Name = 'P-521' then
    Curve := CurveP521
  else
    Result := False;
end;

function CoordinateSize(Curve: TCurveName): Integer;
var
  Parameters: TEllipticCurve;
begin
  PrepareCurve(Curve, Parameters);
  Result := Parameters.CoordinateBytes;
end;

function Value(constref Call: TKeyContext; const Output: TBytes): TJsValue;
begin
  Result := CryptoBytesValue(Call.Context, Output);
end;

function HashOf(constref Call: TKeyContext; Index: Integer; const Data: TBytes; out Digest: TDigestOutput): Integer;
var
  Algorithm: TDigestAlgorithm;
begin
  Algorithm := CryptoHashArgument(Call.Context, Call.Args, Call.Count, Index);
  ComputeDigest(Algorithm, PointerOf(Data), Length(Data), Digest);
  Result := DigestSize(Algorithm);
end;

function RunEc(constref Call: TKeyContext; Operation: TKeyOperation): TJsValue;
var
  Curve: TCurveName;
  Parameters: TEllipticCurve;
  Point: TCurvePoint;
  Size, DigestLength: Integer;
  Key, Peer, Data, Signature, Output: TBytes;
  Digest: TDigestOutput;
begin
  Result := JsNull;
  if not CurveOf(Text(Call, 0), Curve) then
    Exit;
  Size := CoordinateSize(Curve);
  case Operation of
    OperationEcGenerate:
      begin
        SetLength(Output, Size);
        GenerateEcdsaPrivateKey(Curve, @Output[0]);
        Result := Value(Call, Output);
      end;
    OperationEcPublic:
      begin
        Key := Bytes(Call, 1);
        SetLength(Output, 1 + 2 * Size);
        if EcdsaPublicKey(Curve, PointerOf(Key), Length(Key), @Output[0]) then
          Result := Value(Call, Output);
      end;
    OperationEcValidate:
      begin
        Peer := Bytes(Call, 1);
        PrepareCurve(Curve, Parameters);
        Result := JsBoolean(DecodeCurvePoint(Parameters, PointerOf(Peer), Length(Peer), Point));
      end;
    OperationEcdsaSign:
      begin
        Key := Bytes(Call, 2);
        Data := Bytes(Call, 3);
        DigestLength := HashOf(Call, 1, Data, Digest);
        SetLength(Output, 2 * Size);
        if SignEcdsa(Curve, PointerOf(Key), Length(Key), CryptoHashArgument(Call.Context, Call.Args, Call.Count, 1),
          @Digest[0], DigestLength, @Output[0], @Output[Size]) then
          Result := Value(Call, Output);
      end;
    OperationEcdsaVerify:
      begin
        Peer := Bytes(Call, 2);
        Signature := Bytes(Call, 3);
        Data := Bytes(Call, 4);
        DigestLength := HashOf(Call, 1, Data, Digest);
        if Length(Signature) <> 2 * Size then
          Exit(JsFalse);
        Result := JsBoolean(VerifyEcdsaSignature(Curve, PointerOf(Peer), Length(Peer), @Digest[0], DigestLength,
          @Signature[0], Size, @Signature[Size], Size));
      end;
    OperationEcdh:
      begin
        Key := Bytes(Call, 1);
        Peer := Bytes(Call, 2);
        SetLength(Output, EcdhSharedSecretLength(Curve));
        if EcdhSharedSecret(Curve, PointerOf(Key), Length(Key), PointerOf(Peer), Length(Peer), @Output[0]) then
          Result := Value(Call, Output);
        WipeMemory(PointerOf(Key), Length(Key));
      end;
  end;
end;

function RunEdwards(constref Call: TKeyContext; Operation: TKeyOperation): TJsValue;
var
  Key, Peer, Data, Signature, Output: TBytes;
begin
  Result := JsNull;
  Key := Bytes(Call, 0);
  case Operation of
    OperationEd25519Public:
      if Length(Key) = Ed25519SeedSize then
      begin
        SetLength(Output, Ed25519PublicKeySize);
        Ed25519PublicKey(@Key[0], @Output[0]);
        Result := Value(Call, Output);
      end;
    OperationEd25519Sign:
      if Length(Key) = Ed25519SeedSize then
      begin
        Data := Bytes(Call, 1);
        SetLength(Output, Ed25519SignatureSize);
        Ed25519Sign(@Key[0], PointerOf(Data), Length(Data), @Output[0]);
        Result := Value(Call, Output);
      end;
    OperationEd25519Verify:
      begin
        Signature := Bytes(Call, 1);
        Data := Bytes(Call, 2);
        Result := JsBoolean((Length(Key) = Ed25519PublicKeySize) and (Length(Signature) = Ed25519SignatureSize) and
          Ed25519Verify(@Key[0], PointerOf(Data), Length(Data), @Signature[0]));
      end;
    OperationX25519Public:
      if Length(Key) = X25519KeySize then
      begin
        SetLength(Output, X25519KeySize);
        X25519PublicKey(@Key[0], @Output[0]);
        Result := Value(Call, Output);
      end;
    OperationX25519:
      begin
        Peer := Bytes(Call, 1);
        if (Length(Key) <> X25519KeySize) or (Length(Peer) <> X25519KeySize) then
          Exit;
        SetLength(Output, X25519KeySize);
        if X25519SharedSecret(@Key[0], @Peer[0], @Output[0]) then
          Result := Value(Call, Output);
      end;
  end;
  if Length(Key) > 0 then
    WipeMemory(@Key[0], Length(Key));
end;

function NumberBytes(constref Number: TBigNumber): TBytes;
var
  Count: Integer;
begin
  Count := (BigNumberBitLength(Number) + 7) div 8;
  if Count = 0 then
    Count := 1;
  Result := nil;
  SetLength(Result, Count);
  BigNumberToBytes(Number, @Result[0], Count);
end;

function RunRsaGenerate(constref Call: TKeyContext): TJsValue;
var
  Parts: TRsaKeyParts;
  Bits, Exponent: Int64;
begin
  Bits := Number(Call, 0);
  Exponent := Number(Call, 1);
  if (Bits < 256) or (Bits > 8192) or (Exponent < 3) or (Exponent > High(LongWord)) then
    Exit(JsNull);
  if not GenerateRsaKey(Bits, LongWord(Exponent), Parts) then
    Exit(JsNull);
  try
    Result := Call.Context.NewArray([Value(Call, NumberBytes(Parts.Modulus)),
      Value(Call, NumberBytes(Parts.PublicExponent)), Value(Call, NumberBytes(Parts.PrivateExponent)),
      Value(Call, NumberBytes(Parts.Prime1)), Value(Call, NumberBytes(Parts.Prime2)),
      Value(Call, NumberBytes(Parts.Exponent1)), Value(Call, NumberBytes(Parts.Exponent2)),
      Value(Call, NumberBytes(Parts.Coefficient))]);
  finally
    WipeRsaKeyParts(Parts);
  end;
end;

function RunRsa(constref Call: TKeyContext; Operation: TKeyOperation): TJsValue;
var
  Algorithm: TDigestAlgorithm;
  Modulus, Exponent, Data, Signature, LabelBytes, Output: TBytes;
  PublicKey: TRsaPublicKey;
  PrivateKey: TRsaPrivateKey;
  Digest: TDigestOutput;
  Pss, Done: Boolean;
  Salt, Written: Integer;
begin
  Result := JsNull;
  if Operation in [OperationRsaSign, OperationRsaVerify] then
  begin
    Pss := CryptoArgument(Call.Args, Call.Count, 0) = JsTrue;
    Algorithm := CryptoHashArgument(Call.Context, Call.Args, Call.Count, 1);
    Modulus := Bytes(Call, 2);
    Exponent := Bytes(Call, 3);
  end
  else
  begin
    Pss := False;
    Algorithm := CryptoHashArgument(Call.Context, Call.Args, Call.Count, 0);
    Modulus := Bytes(Call, 1);
    Exponent := Bytes(Call, 2);
    LabelBytes := Bytes(Call, 3);
    Data := Bytes(Call, 4);
  end;
  case Operation of
    OperationRsaSign:
      begin
        Data := Bytes(Call, 4);
        Salt := Number(Call, 5);
        if not PrepareRsaPrivateKey(PrivateKey, PointerOf(Modulus), Length(Modulus), PointerOf(Exponent),
          Length(Exponent)) then
          Exit;
        ComputeDigest(Algorithm, PointerOf(Data), Length(Data), Digest);
        SetLength(Output, PrivateKey.ModulusBytes);
        if Pss then
          Done := SignRsaPss(PrivateKey, Algorithm, @Digest[0], Salt, @Output[0])
        else
          Done := SignRsaPkcs1(PrivateKey, Algorithm, @Digest[0], @Output[0]);
        WipeRsaPrivateKey(PrivateKey);
        if Done then
          Result := Value(Call, Output);
      end;
    OperationRsaVerify:
      begin
        Signature := Bytes(Call, 4);
        Data := Bytes(Call, 5);
        Salt := Number(Call, 6);
        if not PrepareRsaPublicKey(PublicKey, PointerOf(Modulus), Length(Modulus), PointerOf(Exponent),
          Length(Exponent)) then
          Exit(JsFalse);
        ComputeDigest(Algorithm, PointerOf(Data), Length(Data), Digest);
        if Pss then
          Done := VerifyRsaPssSignature(PublicKey, Algorithm, @Digest[0], Salt, PointerOf(Signature),
            Length(Signature))
        else
          Done := VerifyRsaPkcs1Signature(PublicKey, Algorithm, @Digest[0], PointerOf(Signature),
            Length(Signature));
        Result := JsBoolean(Done);
      end;
    OperationRsaEncrypt:
      begin
        if not PrepareRsaPublicKey(PublicKey, PointerOf(Modulus), Length(Modulus), PointerOf(Exponent),
          Length(Exponent)) then
          Exit;
        SetLength(Output, PublicKey.ModulusBytes);
        if EncryptRsaOaep(PublicKey, Algorithm, PointerOf(LabelBytes), Length(LabelBytes), PointerOf(Data),
          Length(Data), @Output[0]) then
          Result := Value(Call, Output);
      end;
    OperationRsaDecrypt:
      begin
        if not PrepareRsaPrivateKey(PrivateKey, PointerOf(Modulus), Length(Modulus), PointerOf(Exponent),
          Length(Exponent)) then
          Exit;
        SetLength(Output, PrivateKey.ModulusBytes);
        Done := DecryptRsaOaep(PrivateKey, Algorithm, PointerOf(LabelBytes), Length(LabelBytes), PointerOf(Data),
          Length(Data), @Output[0], Written);
        WipeRsaPrivateKey(PrivateKey);
        if Done then
        begin
          SetLength(Output, Written);
          Result := Value(Call, Output);
        end;
      end;
  end;
end;

function KeyNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Call: TKeyContext;
  Operation: TKeyOperation;
begin
  Call.Context := ContextOfRealm(R);
  Call.Args := Args;
  Call.Count := ArgCount;
  Operation := TKeyOperation(Callee.Magic);
  try
    case Operation of
      OperationEcGenerate..OperationEcdh: Result := RunEc(Call, Operation);
      OperationEd25519Public..OperationX25519: Result := RunEdwards(Call, Operation);
      OperationRsaGenerate: Result := RunRsaGenerate(Call);
    else
      Result := RunRsa(Call, Operation);
    end;
  except
    on Error: Exception do
      Result := Call.Context.ThrowFromException(Error);
  end;
end;

procedure DefineCryptoKeyNatives(Context: TBindingContext; Natives: TJsObject);
var
  Operation: TKeyOperation;
begin
  for Operation := Low(TKeyOperation) to High(TKeyOperation) do
    Context.Engine.DefineFunction(Natives, OperationNames[Operation], @KeyNativeEntry, 0, Ord(Operation));
end;

end.
