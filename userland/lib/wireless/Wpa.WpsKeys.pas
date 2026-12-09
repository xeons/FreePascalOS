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

  The derivations follow hostapd/wpa_supplicant's src/wps/wps_common.c
  (Copyright (c) 2008-2024, Jouni Malinen <j@w1.fi> and contributors),
  used under its BSD licence: redistribution and use in source and
  binary forms, with or without modification, are permitted provided
  that the copyright notice, this list of conditions and the disclaimer
  are retained, and that the names of the copyright holders are not used
  to endorse derived products without permission. THIS SOFTWARE IS
  PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY
  EXPRESS OR IMPLIED WARRANTIES ARE DISCLAIMED.
}

{
  The keys of the WPS registration protocol (Wi-Fi Simple Configuration
  2.0, section 7):
    Diffie-Hellman on group 5 (the 1536-bit MODP group of RFC 3526, g = 2);
    DHKey = SHA-256(g^AB mod p, padded to 192 bytes)
    KDK = HMAC-SHA-256(DHKey, N1 || EnrolleeMAC || N2)
    AuthKey || KeyWrapKey || EMSK = KDF(KDK, "Wi-Fi Easy and Secure Key
      Derivation", 640 bits), the KDF being HMAC-SHA-256 in counter mode
    Authenticator = HMAC-SHA-256(AuthKey, previous message || this one)
      cut to 64 bits
    PSK1, PSK2 = HMAC-SHA-256(AuthKey, first / second half of the device
      password) cut to 128 bits
    E-Hash1 = HMAC-SHA-256(AuthKey, E-S1 || PSK1 || PKE || PKR), and so on
    Encrypted Settings = IV || AES-128-CBC(KeyWrapKey, settings || KWA),
      the KWA being HMAC-SHA-256(AuthKey, settings) cut to 64 bits.
  And the 8-digit PIN with its checksum digit.
}
unit Wpa.WpsKeys;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils;

const
  WpsPublicKeyBytes = 192;
  WpsNonceBytes = 16;
  WpsHashBytes = 32;
  WpsAuthenticatorBytes = 8;
  WpsAuthKeyBytes = 32;
  WpsKeyWrapKeyBytes = 16;
  WpsEmskBytes = 32;
  WpsPskBytes = 16;
  { The PIN of push-button configuration. }
  WpsPushButtonPin = '00000000';

type
  TWpsPublicKey = array[0..WpsPublicKeyBytes - 1] of Byte;
  TWpsNonce = array[0..WpsNonceBytes - 1] of Byte;
  TWpsHash = array[0..WpsHashBytes - 1] of Byte;

  TWpsKeyPair = record
    PrivateKey: array[0..WpsPublicKeyBytes - 1] of Byte;
    PublicKey: TWpsPublicKey;
  end;

  TWpsSessionKeys = record
    AuthKey: array[0..WpsAuthKeyBytes - 1] of Byte;
    KeyWrapKey: array[0..WpsKeyWrapKeyBytes - 1] of Byte;
    Emsk: array[0..WpsEmskBytes - 1] of Byte;
    Psk1: array[0..WpsPskBytes - 1] of Byte;
    Psk2: array[0..WpsPskBytes - 1] of Byte;
  end;

function GenerateWpsKeyPair(out Pair: TWpsKeyPair): Boolean;
{ g^AB from our private key and the peer's public key; False if the
  peer's key is not in 2..p-2. }
function ComputeWpsSharedSecret(constref Pair: TWpsKeyPair; PeerPublic: PByte; out Shared: TWpsPublicKey): Boolean;
{ AuthKey, KeyWrapKey and EMSK from the shared secret and the nonces. }
procedure DeriveWpsSessionKeys(constref Shared: TWpsPublicKey; constref EnrolleeNonce: TWpsNonce;
  constref EnrolleeAddress: array of Byte; constref RegistrarNonce: TWpsNonce; out Keys: TWpsSessionKeys);
{ The KDF (exposed for the tests). }
procedure WpsKdf(Key: PByte; const Text: string; Output: PByte; OutputBytes: Integer);
{ PSK1 and PSK2 from the device password (the PIN). }
procedure DeriveWpsPsks(var Keys: TWpsSessionKeys; const Password: string);
{ E-Hash or R-Hash: HMAC(AuthKey, Secret || Psk || PKE || PKR). }
procedure ComputeWpsHash(constref Keys: TWpsSessionKeys; Secret, Psk: PByte; constref EnrolleePublic,
  RegistrarPublic: TWpsPublicKey; out Hash: TWpsHash);
{ The Authenticator of Current (its attributes up to the Authenticator,
  excluded) given the Previous message. }
procedure ComputeWpsAuthenticator(constref Keys: TWpsSessionKeys; const Previous, Current: TBytes; Output: PByte);
{ Builds the Encrypted Settings value (IV and ciphertext) from the
  settings' attributes, adding the Key Wrap Authenticator. }
function EncryptWpsSettings(constref Keys: TWpsSessionKeys; const Settings: TBytes): TBytes;
{ The settings' attributes; False if the padding or the KWA is wrong. }
function DecryptWpsSettings(constref Keys: TWpsSessionKeys; const Value: TBytes; out Settings: TBytes): Boolean;

{ The checksum digit of a 7-digit PIN. }
function WpsPinChecksum(Pin: LongWord): LongWord;
{ An 8-digit PIN whose last digit is the checksum. }
function GenerateWpsPin: string;
{ 8 digits with a good checksum, or 4 digits; other lengths of digits
  are taken as they are (WSC 2.0 allows 4-digit and 8-digit PINs). }
function WpsPinValid(const Pin: string): Boolean;

implementation

uses
  Crypto.BigNumbers,
  Crypto.Digests,
  Crypto.Hmac,
  Crypto.Aes,
  Crypto.Random;

const
  Group5Prime = 'FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD' +
    'EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED' +
    'EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F' +
    '83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA237327FFFFFFFFFFFFFFFF';
  KeyDerivationLabel = 'Wi-Fi Easy and Secure Key Derivation';

var
  ModulusReady: Boolean;
  Group5Modulus: TMontgomeryModulus;

procedure PrepareModulus;
var
  Prime: TBigNumber;
begin
  if ModulusReady then
    Exit;
  BigNumberFromHex(Prime, Group5Prime);
  PrepareMontgomeryModulus(Group5Modulus, Prime);
  ModulusReady := True;
end;

function GenerateWpsKeyPair(out Pair: TWpsKeyPair): Boolean;
var
  Generator, Exponent, PublicValue: TBigNumber;
begin
  PrepareModulus;
  RandomBytes(@Pair.PrivateKey[0], WpsPublicKeyBytes);
  { Below p: the top bit off. }
  Pair.PrivateKey[0] := Pair.PrivateKey[0] and $7F;
  BigNumberFromBytes(Exponent, @Pair.PrivateKey[0], WpsPublicKeyBytes);
  SetBigNumberSmall(Generator, 2);
  ModularPower(Group5Modulus, Generator, Exponent, PublicValue);
  Result := BigNumberToBytes(PublicValue, @Pair.PublicKey[0], WpsPublicKeyBytes);
  FillChar(Exponent, SizeOf(Exponent), 0);
end;

function ComputeWpsSharedSecret(constref Pair: TWpsKeyPair; PeerPublic: PByte; out Shared: TWpsPublicKey): Boolean;
var
  Peer, Exponent, Value, Limit, One: TBigNumber;
begin
  PrepareModulus;
  FillChar(Shared, SizeOf(Shared), 0);
  BigNumberFromBytes(Peer, PeerPublic, WpsPublicKeyBytes);
  SetBigNumberSmall(One, 1);
  SubtractBigNumbers(Limit, Group5Modulus.Modulus, One);
  if (CompareBigNumbers(Peer, One) <= 0) or (CompareBigNumbers(Peer, Limit) >= 0) then
    Exit(False);
  BigNumberFromBytes(Exponent, @Pair.PrivateKey[0], WpsPublicKeyBytes);
  ModularPower(Group5Modulus, Peer, Exponent, Value);
  Result := BigNumberToBytes(Value, @Shared[0], WpsPublicKeyBytes);
  FillChar(Exponent, SizeOf(Exponent), 0);
  FillChar(Value, SizeOf(Value), 0);
end;

procedure WpsKdf(Key: PByte; const Text: string; Output: PByte; OutputBytes: Integer);
var
  Context: THmacContext;
  Digest: TDigestOutput;
  Counter, Bits: array[0..3] of Byte;
  Iteration, Done, Piece: Integer;
  TotalBits: LongWord;
begin
  TotalBits := OutputBytes * 8;
  Bits[0] := TotalBits shr 24;
  Bits[1] := (TotalBits shr 16) and $FF;
  Bits[2] := (TotalBits shr 8) and $FF;
  Bits[3] := TotalBits and $FF;
  Done := 0;
  Iteration := 1;
  while Done < OutputBytes do
  begin
    Counter[0] := Iteration shr 24;
    Counter[1] := (Iteration shr 16) and $FF;
    Counter[2] := (Iteration shr 8) and $FF;
    Counter[3] := Iteration and $FF;
    BeginHmac(Context, DigestSha256, Key, 32);
    UpdateHmac(Context, @Counter[0], 4);
    UpdateHmac(Context, PByte(PChar(Text)), Length(Text));
    UpdateHmac(Context, @Bits[0], 4);
    FinishHmac(Context, Digest);
    Piece := OutputBytes - Done;
    if Piece > 32 then
      Piece := 32;
    Move(Digest[0], Output[Done], Piece);
    Inc(Done, Piece);
    Inc(Iteration);
  end;
  FillChar(Digest, SizeOf(Digest), 0);
end;

procedure DeriveWpsSessionKeys(constref Shared: TWpsPublicKey; constref EnrolleeNonce: TWpsNonce;
  constref EnrolleeAddress: array of Byte; constref RegistrarNonce: TWpsNonce; out Keys: TWpsSessionKeys);
var
  DhKey, Kdk: TDigestOutput;
  Context: THmacContext;
  Material: array[0..WpsAuthKeyBytes + WpsKeyWrapKeyBytes + WpsEmskBytes - 1] of Byte;
begin
  FillChar(Keys, SizeOf(Keys), 0);
  ComputeDigest(DigestSha256, @Shared[0], WpsPublicKeyBytes, DhKey);
  BeginHmac(Context, DigestSha256, @DhKey[0], 32);
  UpdateHmac(Context, @EnrolleeNonce[0], WpsNonceBytes);
  UpdateHmac(Context, @EnrolleeAddress[0], 6);
  UpdateHmac(Context, @RegistrarNonce[0], WpsNonceBytes);
  FinishHmac(Context, Kdk);
  WpsKdf(@Kdk[0], KeyDerivationLabel, @Material[0], SizeOf(Material));
  Move(Material[0], Keys.AuthKey[0], WpsAuthKeyBytes);
  Move(Material[WpsAuthKeyBytes], Keys.KeyWrapKey[0], WpsKeyWrapKeyBytes);
  Move(Material[WpsAuthKeyBytes + WpsKeyWrapKeyBytes], Keys.Emsk[0], WpsEmskBytes);
  FillChar(Material, SizeOf(Material), 0);
  FillChar(DhKey, SizeOf(DhKey), 0);
  FillChar(Kdk, SizeOf(Kdk), 0);
end;

procedure DeriveWpsPsks(var Keys: TWpsSessionKeys; const Password: string);
var
  Digest: TDigestOutput;
  FirstHalf: Integer;
begin
  FirstHalf := (Length(Password) + 1) div 2;
  ComputeHmac(DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes, PByte(PChar(Password)), FirstHalf, Digest);
  Move(Digest[0], Keys.Psk1[0], WpsPskBytes);
  ComputeHmac(DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes, PByte(PChar(Password)) + FirstHalf,
    Length(Password) div 2, Digest);
  Move(Digest[0], Keys.Psk2[0], WpsPskBytes);
  FillChar(Digest, SizeOf(Digest), 0);
end;

procedure ComputeWpsHash(constref Keys: TWpsSessionKeys; Secret, Psk: PByte; constref EnrolleePublic,
  RegistrarPublic: TWpsPublicKey; out Hash: TWpsHash);
var
  Context: THmacContext;
  Digest: TDigestOutput;
begin
  BeginHmac(Context, DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes);
  UpdateHmac(Context, Secret, WpsNonceBytes);
  UpdateHmac(Context, Psk, WpsPskBytes);
  UpdateHmac(Context, @EnrolleePublic[0], WpsPublicKeyBytes);
  UpdateHmac(Context, @RegistrarPublic[0], WpsPublicKeyBytes);
  FinishHmac(Context, Digest);
  Move(Digest[0], Hash[0], WpsHashBytes);
end;

procedure ComputeWpsAuthenticator(constref Keys: TWpsSessionKeys; const Previous, Current: TBytes; Output: PByte);
var
  Context: THmacContext;
  Digest: TDigestOutput;
begin
  BeginHmac(Context, DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes);
  if Length(Previous) > 0 then
    UpdateHmac(Context, @Previous[0], Length(Previous));
  if Length(Current) > 0 then
    UpdateHmac(Context, @Current[0], Length(Current));
  FinishHmac(Context, Digest);
  Move(Digest[0], Output^, WpsAuthenticatorBytes);
end;

function EncryptWpsSettings(constref Keys: TWpsSessionKeys; const Settings: TBytes): TBytes;
var
  Plain: TBytes;
  Digest: TDigestOutput;
  Key: TAesKey;
  Vector: TAesBlock;
  Written: QWord;
  Position: Integer;
begin
  Plain := Copy(Settings);
  if Length(Settings) > 0 then
    ComputeHmac(DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes, @Settings[0], Length(Settings), Digest)
  else
    ComputeHmac(DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes, nil, 0, Digest);
  Position := Length(Plain);
  SetLength(Plain, Position + 4 + WpsAuthenticatorBytes);
  Plain[Position] := $10;
  Plain[Position + 1] := $1E;
  Plain[Position + 2] := 0;
  Plain[Position + 3] := WpsAuthenticatorBytes;
  Move(Digest[0], Plain[Position + 4], WpsAuthenticatorBytes);
  RandomBytes(@Vector[0], AesBlockSize);
  ExpandAesKey(Key, @Keys.KeyWrapKey[0], WpsKeyWrapKeyBytes);
  SetLength(Result, AesBlockSize + Length(Plain) + AesBlockSize);
  Move(Vector[0], Result[0], AesBlockSize);
  Written := EncryptAesCbc(Key, Vector, @Plain[0], Length(Plain), @Result[AesBlockSize]);
  SetLength(Result, AesBlockSize + Written);
  WipeAesKey(Key);
  FillChar(Plain[0], Length(Plain), 0);
end;

function DecryptWpsSettings(constref Keys: TWpsSessionKeys; const Value: TBytes; out Settings: TBytes): Boolean;
var
  Plain: TBytes;
  Key: TAesKey;
  Vector: TAesBlock;
  PlainLength: Int64;
  Digest: TDigestOutput;
  Body: Integer;
begin
  Settings := nil;
  Result := False;
  if (Length(Value) < 2 * AesBlockSize) or ((Length(Value) mod AesBlockSize) <> 0) then
    Exit;
  Move(Value[0], Vector[0], AesBlockSize);
  SetLength(Plain, Length(Value) - AesBlockSize);
  ExpandAesKey(Key, @Keys.KeyWrapKey[0], WpsKeyWrapKeyBytes);
  PlainLength := DecryptAesCbc(Key, Vector, @Value[AesBlockSize], Length(Value) - AesBlockSize, @Plain[0]);
  WipeAesKey(Key);
  if PlainLength < 4 + WpsAuthenticatorBytes then
    Exit;
  Body := PlainLength - 4 - WpsAuthenticatorBytes;
  if (Plain[Body] <> $10) or (Plain[Body + 1] <> $1E) or (Plain[Body + 2] <> 0) or
    (Plain[Body + 3] <> WpsAuthenticatorBytes) then
    Exit;
  if Body > 0 then
    ComputeHmac(DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes, @Plain[0], Body, Digest)
  else
    ComputeHmac(DigestSha256, @Keys.AuthKey[0], WpsAuthKeyBytes, nil, 0, Digest);
  if CompareByte(Digest[0], Plain[Body + 4], WpsAuthenticatorBytes) <> 0 then
    Exit;
  Settings := Copy(Plain, 0, Body);
  FillChar(Plain[0], Length(Plain), 0);
  Result := True;
end;

function WpsPinChecksum(Pin: LongWord): LongWord;
var
  Accumulator: LongWord;
begin
  Accumulator := 0;
  Pin := Pin * 10;
  while Pin <> 0 do
  begin
    Inc(Accumulator, 3 * (Pin mod 10));
    Pin := Pin div 10;
    Inc(Accumulator, Pin mod 10);
    Pin := Pin div 10;
  end;
  Result := (10 - Accumulator mod 10) mod 10;
end;

function GenerateWpsPin: string;
var
  Value: LongWord;
begin
  Value := RandomBelow(10000000);
  Result := Format('%.7d%d', [Value, WpsPinChecksum(Value)]);
end;

function WpsPinValid(const Pin: string): Boolean;
var
  Index: Integer;
  Value: LongWord;
begin
  if (Length(Pin) < 4) or (Length(Pin) > 8) then
    Exit(False);
  for Index := 1 to Length(Pin) do
    if not (Pin[Index] in ['0'..'9']) then
      Exit(False);
  if Length(Pin) = 8 then
  begin
    Value := StrToInt(Copy(Pin, 1, 7));
    Exit(WpsPinChecksum(Value) = LongWord(Ord(Pin[8]) - Ord('0')));
  end;
  Result := Length(Pin) = 4;
end;

end.
