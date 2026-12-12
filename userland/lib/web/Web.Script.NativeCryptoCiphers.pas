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
  The secret key natives of platform/34-subtle-crypto*.js (Web
  Cryptography), over libcryptography. Bytes come as BufferSources and
  go back as Uint8Arrays; hashes are named SHA-1, SHA-256, SHA-384 or
  SHA-512. The scripts check every parameter first; null means the
  operation failed (an OperationError).

    cryptoHmac(hash, key, data)
    cryptoAesGcm(encrypt, key, iv, data, additionalData, tagBytes)
                                 ciphertext || tag, or the plaintext
    cryptoAesCbc(encrypt, key, iv, data)    PKCS #7 padding
    cryptoAesCtr(key, counter, lengthBits, data)
    cryptoAesKw(wrap, key, data)
    cryptoPbkdf2(hash, password, salt, iterations, byteCount)
    cryptoHkdf(hash, key, salt, info, byteCount)
}
unit Web.Script.NativeCryptoCiphers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Js.Values,
  Js.Objects,
  Crypto.Digests,
  Web.Bindings.Context;

procedure DefineCryptoCipherNatives(Context: TBindingContext; Natives: TJsObject);

{ Shared with Web.Script.NativeCryptoKeys. }
function CryptoBytesArgument(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): TBytes;
function CryptoBytesValue(Context: TBindingContext; const Bytes: TBytes): TJsValue;
function CryptoHashArgument(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): TDigestAlgorithm;
function CryptoArgument(Args: PJsValueArray; Count, Index: Integer): TJsValue;

implementation

uses
  Js.Functions,
  Crypto.Bits,
  Crypto.Aes,
  Crypto.AesGcm,
  Crypto.AesKeyWrap,
  Crypto.Hmac,
  Crypto.Hkdf,
  Crypto.Pbkdf2;

const
  OperationHmac = 0;
  OperationAesGcm = 1;
  OperationAesCbc = 2;
  OperationAesCtr = 3;
  OperationAesKw = 4;
  OperationPbkdf2 = 5;
  OperationHkdf = 6;

function CryptoArgument(Args: PJsValueArray; Count, Index: Integer): TJsValue;
begin
  if Index < Count then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

{ A copy: the operation may run scripts' allocations before it is done. }
function CryptoBytesArgument(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): TBytes;
var
  Data: PByte;
  Length_: SizeInt;
begin
  Result := nil;
  if Context.Engine.BufferSourceData(CryptoArgument(Args, Count, Index), Data, Length_) and (Length_ > 0) then
  begin
    SetLength(Result, Length_);
    Move(Data^, Result[0], Length_);
  end;
end;

function CryptoBytesValue(Context: TBindingContext; const Bytes: TBytes): TJsValue;
begin
  if Length(Bytes) = 0 then
    Result := Context.Engine.NewUint8Array(nil, 0)
  else
    Result := Context.Engine.NewUint8Array(@Bytes[0], Length(Bytes));
end;

function CryptoHashArgument(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): TDigestAlgorithm;
var
  Name: string;
begin
  Name := Context.Engine.ToText(CryptoArgument(Args, Count, Index));
  if Name = 'SHA-1' then
    Result := DigestSha1
  else if Name = 'SHA-384' then
    Result := DigestSha384
  else if Name = 'SHA-512' then
    Result := DigestSha512
  else
    Result := DigestSha256;
end;

function PointerOf(const Bytes: TBytes): PByte; inline;
begin
  if Length(Bytes) = 0 then
    Result := nil
  else
    Result := @Bytes[0];
end;

function Flag(Args: PJsValueArray; Count, Index: Integer): Boolean;
begin
  Result := CryptoArgument(Args, Count, Index) = JsTrue;
end;

function Number(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): Int64;
begin
  Result := Trunc(Context.Engine.ToNumber(CryptoArgument(Args, Count, Index)));
end;

function RunHmac(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TJsValue;
var
  Algorithm: TDigestAlgorithm;
  Key, Data, Output: TBytes;
  Digest: TDigestOutput;
begin
  Algorithm := CryptoHashArgument(Context, Args, Count, 0);
  Key := CryptoBytesArgument(Context, Args, Count, 1);
  Data := CryptoBytesArgument(Context, Args, Count, 2);
  ComputeHmac(Algorithm, PointerOf(Key), Length(Key), PointerOf(Data), Length(Data), Digest);
  SetLength(Output, DigestSize(Algorithm));
  Move(Digest[0], Output[0], Length(Output));
  Result := CryptoBytesValue(Context, Output);
end;

function RunAesGcm(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TJsValue;
var
  Key: TAesGcmKey;
  KeyBytes, Nonce, Data, Additional, Output: TBytes;
  TagLength, TextLength: Integer;
begin
  Result := JsNull;
  KeyBytes := CryptoBytesArgument(Context, Args, Count, 1);
  Nonce := CryptoBytesArgument(Context, Args, Count, 2);
  Data := CryptoBytesArgument(Context, Args, Count, 3);
  Additional := CryptoBytesArgument(Context, Args, Count, 4);
  TagLength := Number(Context, Args, Count, 5);
  if (Length(Nonce) = 0) or (TagLength < 4) or (TagLength > AesGcmTagSize) then
    Exit;
  if not PrepareAesGcmKey(Key, PointerOf(KeyBytes), Length(KeyBytes)) then
    Exit;
  try
    if Flag(Args, Count, 0) then
    begin
      SetLength(Output, Length(Data) + TagLength);
      SealAesGcmWith(Key, @Nonce[0], Length(Nonce), PointerOf(Additional), Length(Additional), PointerOf(Data),
        Length(Data), PointerOf(Output), @Output[Length(Data)], TagLength);
    end
    else
    begin
      TextLength := Length(Data) - TagLength;
      if TextLength < 0 then
        Exit;
      SetLength(Output, TextLength);
      if not OpenAesGcmWith(Key, @Nonce[0], Length(Nonce), PointerOf(Additional), Length(Additional),
        PointerOf(Data), TextLength, @Data[TextLength], TagLength, PointerOf(Output)) then
        Exit;
    end;
    Result := CryptoBytesValue(Context, Output);
  finally
    WipeAesGcmKey(Key);
  end;
end;

function RunAesCbc(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TJsValue;
var
  Key: TAesKey;
  KeyBytes, Vector, Data, Output: TBytes;
  InitialVector: TAesBlock;
  Written: Int64;
begin
  Result := JsNull;
  KeyBytes := CryptoBytesArgument(Context, Args, Count, 1);
  Vector := CryptoBytesArgument(Context, Args, Count, 2);
  Data := CryptoBytesArgument(Context, Args, Count, 3);
  if Length(Vector) <> AesBlockSize then
    Exit;
  Move(Vector[0], InitialVector[0], AesBlockSize);
  if not ExpandAesKey(Key, PointerOf(KeyBytes), Length(KeyBytes)) then
    Exit;
  try
    SetLength(Output, Length(Data) + AesBlockSize);
    if Flag(Args, Count, 0) then
      Written := EncryptAesCbc(Key, InitialVector, PointerOf(Data), Length(Data), @Output[0])
    else
    begin
      if (Length(Data) = 0) or (Length(Data) mod AesBlockSize <> 0) then
        Exit;
      Written := DecryptAesCbc(Key, InitialVector, PointerOf(Data), Length(Data), @Output[0]);
    end;
    if Written < 0 then
      Exit;
    SetLength(Output, Written);
    Result := CryptoBytesValue(Context, Output);
  finally
    WipeAesKey(Key);
  end;
end;

{ Adds one to the counter block's low Bits bits (wrapping within them). }
procedure IncrementCounter(var Counter: TAesBlock; Bits: Integer);
var
  Position, Remaining: Integer;
  Mask, Low: Byte;
begin
  Position := AesBlockSize - 1;
  Remaining := Bits;
  while (Remaining > 0) and (Position >= 0) do
  begin
    if Remaining >= 8 then
      Mask := $FF
    else
      Mask := Byte((1 shl Remaining) - 1);
    Low := Byte((Counter[Position] and Mask) + 1) and Mask;
    Counter[Position] := (Counter[Position] and not Mask) or Low;
    if Low <> 0 then
      Exit;
    Dec(Remaining, 8);
    Dec(Position);
  end;
end;

function RunAesCtr(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TJsValue;
var
  Key: TAesKey;
  KeyBytes, CounterBytes, Data, Output: TBytes;
  Counter, Stream: TAesBlock;
  Bits, Index, Take: Integer;
  Blocks, Done: Int64;
begin
  Result := JsNull;
  KeyBytes := CryptoBytesArgument(Context, Args, Count, 0);
  CounterBytes := CryptoBytesArgument(Context, Args, Count, 1);
  Bits := Number(Context, Args, Count, 2);
  Data := CryptoBytesArgument(Context, Args, Count, 3);
  if (Length(CounterBytes) <> AesBlockSize) or (Bits < 1) or (Bits > 128) then
    Exit;
  { The counter must not come round to a value used already. }
  Blocks := (Int64(Length(Data)) + AesBlockSize - 1) div AesBlockSize;
  if (Bits < 62) and (Blocks > (Int64(1) shl Bits)) then
    Exit;
  if not ExpandAesKey(Key, PointerOf(KeyBytes), Length(KeyBytes)) then
    Exit;
  try
    Move(CounterBytes[0], Counter[0], AesBlockSize);
    SetLength(Output, Length(Data));
    Done := 0;
    while Done < Length(Data) do
    begin
      EncryptAesBlock(Key, @Counter[0], @Stream[0]);
      Take := AesBlockSize;
      if Take > Length(Data) - Done then
        Take := Length(Data) - Done;
      for Index := 0 to Take - 1 do
        Output[Done + Index] := Data[Done + Index] xor Stream[Index];
      Inc(Done, Take);
      IncrementCounter(Counter, Bits);
    end;
    Result := CryptoBytesValue(Context, Output);
  finally
    WipeAesKey(Key);
    WipeMemory(@Stream[0], SizeOf(Stream));
  end;
end;

function RunAesKw(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TJsValue;
var
  KeyBytes, Data, Output: TBytes;
begin
  Result := JsNull;
  KeyBytes := CryptoBytesArgument(Context, Args, Count, 1);
  Data := CryptoBytesArgument(Context, Args, Count, 2);
  if Flag(Args, Count, 0) then
  begin
    if (Length(Data) < 16) or (Length(Data) mod 8 <> 0) then
      Exit;
    SetLength(Output, Length(Data) + 8);
    if not WrapAesKey(PointerOf(KeyBytes), Length(KeyBytes), @Data[0], Length(Data), @Output[0]) then
      Exit;
  end
  else
  begin
    if (Length(Data) < 24) or (Length(Data) mod 8 <> 0) then
      Exit;
    SetLength(Output, Length(Data) - 8);
    if not UnwrapAesKey(PointerOf(KeyBytes), Length(KeyBytes), @Data[0], Length(Data), @Output[0]) then
      Exit;
  end;
  Result := CryptoBytesValue(Context, Output);
end;

function RunPbkdf2(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TJsValue;
var
  Algorithm: TDigestAlgorithm;
  Password, Salt, Output: TBytes;
  Iterations, ByteCount: Int64;
begin
  Algorithm := CryptoHashArgument(Context, Args, Count, 0);
  Password := CryptoBytesArgument(Context, Args, Count, 1);
  Salt := CryptoBytesArgument(Context, Args, Count, 2);
  Iterations := Number(Context, Args, Count, 3);
  ByteCount := Number(Context, Args, Count, 4);
  if (Iterations < 1) or (Iterations > High(LongWord)) or (ByteCount < 0) or (ByteCount > 1 shl 24) then
    Exit(JsNull);
  SetLength(Output, ByteCount);
  if ByteCount > 0 then
    DerivePbkdf2(Algorithm, PointerOf(Password), Length(Password), PointerOf(Salt), Length(Salt),
      LongWord(Iterations), @Output[0], ByteCount);
  Result := CryptoBytesValue(Context, Output);
end;

function RunHkdf(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TJsValue;
var
  Algorithm: TDigestAlgorithm;
  Key, Salt, Info, Output: TBytes;
  ByteCount: Int64;
  Zeros: array[0..MaximumDigestSize - 1] of Byte;
  PseudoRandomKey: TDigestOutput;
begin
  Result := JsNull;
  Algorithm := CryptoHashArgument(Context, Args, Count, 0);
  Key := CryptoBytesArgument(Context, Args, Count, 1);
  Salt := CryptoBytesArgument(Context, Args, Count, 2);
  Info := CryptoBytesArgument(Context, Args, Count, 3);
  ByteCount := Number(Context, Args, Count, 4);
  if (ByteCount < 0) or (ByteCount > 255 * DigestSize(Algorithm)) then
    Exit;
  { An empty salt is a digest's length of zeros (RFC 5869). }
  FillChar(Zeros, SizeOf(Zeros), 0);
  if Length(Salt) = 0 then
    HkdfExtract(Algorithm, @Zeros[0], DigestSize(Algorithm), PointerOf(Key), Length(Key), PseudoRandomKey)
  else
    HkdfExtract(Algorithm, @Salt[0], Length(Salt), PointerOf(Key), Length(Key), PseudoRandomKey);
  SetLength(Output, ByteCount);
  if (ByteCount > 0) and not HkdfExpand(Algorithm, @PseudoRandomKey[0], DigestSize(Algorithm), PointerOf(Info),
    Length(Info), @Output[0], ByteCount) then
    Exit;
  WipeMemory(@PseudoRandomKey[0], SizeOf(PseudoRandomKey));
  Result := CryptoBytesValue(Context, Output);
end;

function CipherNativeEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  try
    case Callee.Magic of
      OperationHmac: Result := RunHmac(Context, Args, ArgCount);
      OperationAesGcm: Result := RunAesGcm(Context, Args, ArgCount);
      OperationAesCbc: Result := RunAesCbc(Context, Args, ArgCount);
      OperationAesCtr: Result := RunAesCtr(Context, Args, ArgCount);
      OperationAesKw: Result := RunAesKw(Context, Args, ArgCount);
      OperationPbkdf2: Result := RunPbkdf2(Context, Args, ArgCount);
      OperationHkdf: Result := RunHkdf(Context, Args, ArgCount);
    else
      Result := JsNull;
    end;
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

procedure DefineCryptoCipherNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'cryptoHmac', @CipherNativeEntry, 3, OperationHmac);
  Context.Engine.DefineFunction(Natives, 'cryptoAesGcm', @CipherNativeEntry, 6, OperationAesGcm);
  Context.Engine.DefineFunction(Natives, 'cryptoAesCbc', @CipherNativeEntry, 4, OperationAesCbc);
  Context.Engine.DefineFunction(Natives, 'cryptoAesCtr', @CipherNativeEntry, 4, OperationAesCtr);
  Context.Engine.DefineFunction(Natives, 'cryptoAesKw', @CipherNativeEntry, 3, OperationAesKw);
  Context.Engine.DefineFunction(Natives, 'cryptoPbkdf2', @CipherNativeEntry, 5, OperationPbkdf2);
  Context.Engine.DefineFunction(Natives, 'cryptoHkdf', @CipherNativeEntry, 5, OperationHkdf);
end;

end.
