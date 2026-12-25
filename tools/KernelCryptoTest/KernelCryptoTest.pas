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
  Known answers for the kernel's cryptography (kernel/cryptography), on
  the host:

    AES          FIPS 197 appendix C (128, 192, 256-bit keys), both ways
    XTS          IEEE 1619 vectors 1 and 2 (AES-128); AES-256 with a
                 tweak as fscrypt makes it
    CTS-CBC      RFC 3962 (AES-128, the ciphertext stealing Linux's
                 cts(cbc(aes)) does); AES-256 at 16 to 48 bytes
    SHA-512      FIPS 180-4 "abc", and 1000 bytes
    HMAC-SHA512  RFC 4231 cases 1 and 6
    HKDF-SHA512  and the fscrypt key identifier and per-file key

  Answers not from a standard were computed on the host with Python's
  hashlib and hmac, and AES from the openssl command
  (tools/FileSystemImageTest/fscrypt_reference.py), independently of
  this code. Every encryption is also decrypted back.
}
program KernelCryptoTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Cryptography.Aes,
  Cryptography.AesModes,
  Cryptography.Sha512,
  Cryptography.Hkdf,
  Cryptography.Ed25519;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

function FromHex(const Text: string): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Text) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Text, 2 * Index + 1, 2));
end;

function ToHex(const Bytes: TBytes): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Bytes) do
    Result := Result + LowerCase(IntToHex(Bytes[Index], 2));
end;

function Sequence(First, Count: Integer): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Count);
  for Index := 0 to Count - 1 do
    Result[Index] := Byte(First + Index);
end;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('FAIL ', What);
    Inc(Failures);
  end;
end;

procedure CheckBytes(const Actual: TBytes; const Expected, What: string);
begin
  Check(ToHex(Actual) = Expected, What + ': ' + ToHex(Actual) + ', expected ' + Expected);
end;

{ --- AES --------------------------------------------------------------------- }

procedure CheckAes(KeyLength: Integer; const Expected: string);
var
  Schedule: TAesKeySchedule;
  Key, Plain, Output: TBytes;
begin
  Key := Sequence(0, KeyLength);
  Plain := FromHex('00112233445566778899aabbccddeeff');
  Output := nil;
  SetLength(Output, 16);
  Check(ExpandAesKey(@Key[0], KeyLength, Schedule), Format('AES-%d key expansion', [KeyLength * 8]));
  EncryptAesBlock(Schedule, @Plain[0], @Output[0]);
  CheckBytes(Output, Expected, Format('AES-%d (FIPS 197)', [KeyLength * 8]));
  DecryptAesBlock(Schedule, @Output[0], @Output[0]);
  CheckBytes(Output, ToHex(Plain), Format('AES-%d decryption', [KeyLength * 8]));
end;

procedure AesTests;
var
  Schedule: TAesKeySchedule;
  Key: TBytes;
begin
  CheckAes(16, '69c4e0d86a7b0430d8cdb78070b4c55a');
  CheckAes(24, 'dda97ca4864cdfe06eaf70a0ec0d7191');
  CheckAes(32, '8ea2b7ca516745bfeafc49904b496089');
  Key := Sequence(0, 20);
  Check(not ExpandAesKey(@Key[0], 20, Schedule), 'a 160-bit AES key is refused');
end;

{ --- XTS ------------------------------------------------------------------------ }

procedure CheckXts(const Key, Tweak, Plain: TBytes; const Expected, What: string);
var
  XtsKey: TXtsKey;
  Data: TBytes;
begin
  Check(PrepareXtsKey(@Key[0], Length(Key), XtsKey), What + ': key');
  Data := Copy(Plain);
  Check(EncryptXts(XtsKey, @Tweak[0], @Data[0], Length(Data)), What + ': encryption');
  CheckBytes(Data, Expected, What);
  Check(DecryptXts(XtsKey, @Tweak[0], @Data[0], Length(Data)), What + ': decryption');
  CheckBytes(Data, ToHex(Plain), What + ' decrypted');
end;

function LittleEndianTweak(Value: QWord): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, 16);
  for Index := 0 to 7 do
    Result[Index] := Byte(Value shr (8 * Index));
end;

procedure XtsTests;
var
  Key, Plain: TBytes;
  Index: Integer;
  XtsKey: TXtsKey;
begin
  Key := nil;
  SetLength(Key, 32);
  Plain := nil;
  SetLength(Plain, 32);
  CheckXts(Key, LittleEndianTweak(0), Plain,
    '917cf69ebd68b2ec9b9fe9a3eadda692cd43d2f59598ed858c02c2652fbf922e', 'XTS-AES-128 (IEEE 1619 vector 1)');
  for Index := 0 to 15 do
  begin
    Key[Index] := $11;
    Key[16 + Index] := $22;
  end;
  for Index := 0 to 31 do
    Plain[Index] := $44;
  CheckXts(Key, LittleEndianTweak($3333333333), Plain,
    'c454185e6a16936e39334038acef838bfb186fff7480adc4289382ecd6d394f0', 'XTS-AES-128 (IEEE 1619 vector 2)');
  Key := Sequence(0, 64);
  SetLength(Plain, 64);
  for Index := 0 to 63 do
    Plain[Index] := Byte(Index * 7 + 3);
  CheckXts(Key, LittleEndianTweak(5), Plain,
    'f89e38302834fc8d2523b7497fed01819302b0c5c6d8fc419835563bf3eb6cd2' +
    'a65564073403db859b5c1bd6287ce15fc6e16770a50d8e0f483469da1505a908', 'XTS-AES-256, block 5');
  Check(PrepareXtsKey(@Key[0], 64, XtsKey) and not EncryptXts(XtsKey, @Key[0], @Plain[0], 24),
    'XTS refuses a partial block');
end;

{ --- CTS-CBC ------------------------------------------------------------------------ }

procedure CheckCts(const Key: TBytes; const Plain: string; const Expected, What: string);
var
  Schedule: TAesKeySchedule;
  Iv, Data, Original: TBytes;
begin
  Iv := nil;
  SetLength(Iv, 16);
  Original := nil;
  SetLength(Original, Length(Plain));
  Move(Plain[1], Original[0], Length(Plain));
  Data := Copy(Original);
  Check(ExpandAesKey(@Key[0], Length(Key), Schedule), What + ': key');
  Check(EncryptCtsCbc(Schedule, @Iv[0], @Data[0], Length(Data)), What + ': encryption');
  CheckBytes(Data, Expected, What);
  Check(DecryptCtsCbc(Schedule, @Iv[0], @Data[0], Length(Data)), What + ': decryption');
  CheckBytes(Data, ToHex(Original), What + ' decrypted');
end;

procedure CtsTests;
const
  Chicken = 'I would like the General Gau''s Chicken, please, and wonton soup.';
  Name = 'a-name-of-forty-eight-bytes-for-the-cts-cbc-test';
var
  Key: TBytes;
begin
  Key := FromHex('636869636b656e207465726979616b69');
  CheckCts(Key, Copy(Chicken, 1, 17), 'c6353568f2bf8cb4d8a580362da7ff7f97', 'CTS-AES-128, 17 bytes (RFC 3962)');
  CheckCts(Key, Copy(Chicken, 1, 31), 'fc00783e0efdb2c1d445d4c8eff7ed2297687268d6ecccc0c07b25e25ecfe5',
    'CTS-AES-128, 31 bytes (RFC 3962)');
  CheckCts(Key, Copy(Chicken, 1, 32), '39312523a78662d5be7fcbcc98ebf5a897687268d6ecccc0c07b25e25ecfe584',
    'CTS-AES-128, 32 bytes (RFC 3962)');
  CheckCts(Key, Copy(Chicken, 1, 47),
    '97687268d6ecccc0c07b25e25ecfe584b3fffd940c16a18c1b5549d2f838029e39312523a78662d5be7fcbcc98ebf5',
    'CTS-AES-128, 47 bytes (RFC 3962)');
  CheckCts(Key, Copy(Chicken, 1, 48),
    '97687268d6ecccc0c07b25e25ecfe5849dad8bbb96c4cdc03bc103e1a194bbd839312523a78662d5be7fcbcc98ebf5a8',
    'CTS-AES-128, 48 bytes (RFC 3962)');
  CheckCts(Key, Chicken,
    '97687268d6ecccc0c07b25e25ecfe58439312523a78662d5be7fcbcc98ebf5a8' +
    '4807efe836ee89a526730dbc2f7bc8409dad8bbb96c4cdc03bc103e1a194bbd8', 'CTS-AES-128, 64 bytes (RFC 3962)');
  Key := Sequence(0, 32);
  CheckCts(Key, Copy(Name, 1, 16), 'e8469db5a8be13b6993db91d8ec83a2f', 'CTS-AES-256, 16 bytes');
  CheckCts(Key, Copy(Name, 1, 17), 'ac9fa2b1f4b2bdabaac4cdbf11025042e8', 'CTS-AES-256, 17 bytes');
  CheckCts(Key, Copy(Name, 1, 32), 'a14a395e46cae84f99402d57956b2012e8469db5a8be13b6993db91d8ec83a2f',
    'CTS-AES-256, 32 bytes');
  CheckCts(Key, Copy(Name, 1, 33), 'e8469db5a8be13b6993db91d8ec83a2f4196904a66cca397a330259f969d35b2a1',
    'CTS-AES-256, 33 bytes');
  CheckCts(Key, Name, 'e8469db5a8be13b6993db91d8ec83a2f1e9c6b0909740441cc06597a41cc4426' +
    'a14a395e46cae84f99402d57956b2012', 'CTS-AES-256, 48 bytes');
end;

{ --- SHA-512, HMAC, HKDF --------------------------------------------------------- }

function Sha512Of(const Data: TBytes; Pieces: Integer): TBytes;
var
  Context: TSha512Context;
  Done, Step: Integer;
begin
  Result := nil;
  SetLength(Result, Sha512DigestSize);
  StartSha512(Context);
  Done := 0;
  Step := (Length(Data) + Pieces - 1) div Pieces;
  while Done < Length(Data) do
  begin
    if Done + Step > Length(Data) then
      Step := Length(Data) - Done;
    AddSha512(Context, @Data[Done], Step);
    Inc(Done, Step);
  end;
  FinishSha512(Context, @Result[0]);
end;

function HmacOf(const Key: TBytes; const Data: string): TBytes;
var
  Hmac: THmacSha512;
begin
  Result := nil;
  SetLength(Result, Sha512DigestSize);
  StartHmacSha512(Hmac, @Key[0], Length(Key));
  AddHmacSha512(Hmac, @Data[1], Length(Data));
  FinishHmacSha512(Hmac, @Result[0]);
end;

function BytesOf(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

procedure HashTests;
var
  Key, Long, Prk, Output, Info, Master: TBytes;
  Index: Integer;
begin
  CheckBytes(Sha512Of(BytesOf('abc'), 1), 'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a' +
    '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f', 'SHA-512 "abc"');
  Long := nil;
  SetLength(Long, 1000);
  for Index := 0 to 999 do
    Long[Index] := Ord('a');
  CheckBytes(Sha512Of(Long, 7), '67ba5535a46e3f86dbfbed8cbbaf0125c76ed549ff8b0b9e03e0c88cf90fa634' +
    'fa7b12b47d77b694de488ace8d9a65967dc96df599727d3292a8d9d447709c97', 'SHA-512 of 1000 bytes, in pieces');
  Key := nil;
  SetLength(Key, 20);
  FillChar(Key[0], 20, $0B);
  CheckBytes(HmacOf(Key, 'Hi There'), '87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cde' +
    'daa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854', 'HMAC-SHA512 (RFC 4231 case 1)');
  SetLength(Key, 131);
  FillChar(Key[0], 131, $AA);
  CheckBytes(HmacOf(Key, 'Test Using Larger Than Block-Size Key - Hash Key First'),
    '80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f352' +
    '6b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598', 'HMAC-SHA512 (RFC 4231 case 6)');

  Prk := HmacOf(BytesOf('salt'), 'material');
  Info := BytesOf('info');
  Output := nil;
  SetLength(Output, 100);
  Check(ExpandHkdf(@Prk[0], @Info[0], Length(Info), @Output[0], 100), 'HKDF-Expand of 100 bytes');
  CheckBytes(Output, 'de3a5073062120a8795bc91f06a807887422da146acdea7630143dea8815236f' +
    'fded3464487bd1165afc7059203a125187b2866aeffbe1826a827f223f3d19bd' +
    'cb0b2b79bb250ef01e1e819e4acef7eec0e3a156fe8627d4ed1540117439281529ceb074', 'HKDF-SHA512 Expand');
  Check(not ExpandHkdf(@Prk[0], @Info[0], Length(Info), @Output[0], 255 * 64 + 1), 'HKDF refuses too much');

  { fscrypt: the master key 00..3f; the per-file key of nonce 10..1f. }
  Master := Sequence(0, 64);
  SetLength(Prk, HkdfPseudorandomKeySize);
  ExtractHkdf(nil, 0, @Master[0], 64, @Prk[0]);
  CheckBytes(Prk, 'd01b94e6c33009238d646e1b4bd415be27c47437d8f0e45003ed684b1e1cf6e6' +
    '4099b4469ef62d99b3fbc1e98e65a55bf8da5a1a83e967d26b8659fcd3432a17', 'HKDF-SHA512 Extract (no salt)');
  Info := BytesOf('fscrypt'#0#1);
  SetLength(Output, 16);
  ExpandHkdf(@Prk[0], @Info[0], Length(Info), @Output[0], 16);
  CheckBytes(Output, '8699c2c53707405da5aba5ae4d8583c0', 'fscrypt key identifier');
  Info := BytesOf('fscrypt'#0#2);
  SetLength(Info, 9 + 16);
  for Index := 0 to 15 do
    Info[9 + Index] := 16 + Index;
  SetLength(Output, 64);
  ExpandHkdf(@Prk[0], @Info[0], Length(Info), @Output[0], 64);
  CheckBytes(Output, '661abec4a365fe5730e9781264d00a9816f0b5f50e41e49f3200b78ed390ed41' +
    '0be87de1011e6342781b08ab011f12107a4c08eb07a5d9e0b6cce65d31463010', 'fscrypt per-file key');
end;

{ RFC 8032, section 7.1, tests 1 to 3 and 1024 (the module loader's
  signatures), and the changes that must fail. }
procedure Ed25519Tests;
const
  PublicKeys: array[0..2] of string = (
    'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
    '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
    'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025');
  Messages: array[0..2] of string = ('', '72', 'af82');
  Signatures: array[0..2] of string = (
    'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
    '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
    '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a');
var
  Index: Integer;
  PublicKey, Message, Signature, Changed: TBytes;
  Empty: Byte;
  MessagePointer: PByte;
begin
  Empty := 0;
  for Index := 0 to 2 do
  begin
    PublicKey := FromHex(PublicKeys[Index]);
    Message := FromHex(Messages[Index]);
    Signature := FromHex(Signatures[Index]);
    if Length(Message) > 0 then
      MessagePointer := @Message[0]
    else
      MessagePointer := @Empty;
    Check(Ed25519Verify(@PublicKey[0], MessagePointer, Length(Message), @Signature[0]),
      Format('Ed25519 test %d verifies', [Index + 1]));
    Changed := Copy(Signature);
    Changed[5] := Changed[5] xor 1;
    Check(not Ed25519Verify(@PublicKey[0], MessagePointer, Length(Message), @Changed[0]),
      Format('Ed25519 test %d: a changed R fails', [Index + 1]));
    Changed := Copy(Signature);
    Changed[40] := Changed[40] xor $10;
    Check(not Ed25519Verify(@PublicKey[0], MessagePointer, Length(Message), @Changed[0]),
      Format('Ed25519 test %d: a changed S fails', [Index + 1]));
    Check(not Ed25519Verify(@PublicKey[0], @Empty, 1, @Signature[0]),
      Format('Ed25519 test %d: another message fails', [Index + 1]));
    Changed := Copy(PublicKey);
    Changed[0] := Changed[0] xor 2;
    Check(not Ed25519Verify(@Changed[0], MessagePointer, Length(Message), @Signature[0]),
      Format('Ed25519 test %d: another key fails', [Index + 1]));
  end;
  { S = L (not below the group order) must be refused. }
  PublicKey := FromHex(PublicKeys[0]);
  Signature := FromHex(Signatures[0]);
  Changed := FromHex('edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010');
  Move(Changed[0], Signature[32], 32);
  Check(not Ed25519Verify(@PublicKey[0], @Empty, 0, @Signature[0]), 'Ed25519: S equal to L fails');
  { Keys that are no canonical encoding, or of small order: R = B and
    S = 1 would verify for every message with the neutral element as
    the key. }
  Signature := FromHex('5866666666666666666666666666666666666666666666666666666666666666' +
    '0100000000000000000000000000000000000000000000000000000000000000');
  PublicKey := FromHex('eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f');
  Check(not Ed25519Verify(@PublicKey[0], @Empty, 0, @Signature[0]), 'Ed25519: a key with y = p + 1 fails');
  PublicKey := FromHex('0100000000000000000000000000000000000000000000000000000000000000');
  Check(not Ed25519Verify(@PublicKey[0], @Empty, 0, @Signature[0]), 'Ed25519: the neutral element as key fails');
  PublicKey := FromHex('0100000000000000000000000000000000000000000000000000000000000080');
  Check(not Ed25519Verify(@PublicKey[0], @Empty, 0, @Signature[0]), 'Ed25519: x = 0 with the sign bit fails');
  PublicKey := FromHex('ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f');
  Check(not Ed25519Verify(@PublicKey[0], @Empty, 0, @Signature[0]), 'Ed25519: the point of order 2 as key fails');
  PublicKey := FromHex('26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05');
  Check(not Ed25519Verify(@PublicKey[0], @Empty, 0, @Signature[0]), 'Ed25519: a point of order 8 as key fails');
end;

begin
  AesTests;
  XtsTests;
  CtsTests;
  HashTests;
  Ed25519Tests;
  if Failures > 0 then
  begin
    WriteLn(Format('KERNEL CRYPTO TEST FAILED: %d of %d', [Failures, Checks]));
    Halt(1);
  end;
  WriteLn(Format('KERNEL CRYPTO TEST PASSED: %d', [Checks]));
end.
