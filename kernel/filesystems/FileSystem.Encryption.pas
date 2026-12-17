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
  Encrypted folders, as Linux's fscrypt (policy version 2) lays them
  out, independent of the file system that stores them.

  A folder's policy names a master key (by its identifier,
  FileSystem.EncryptionKeys), how contents and names are encrypted and
  how names are padded. Each encrypted file and folder keeps a context:
  the policy and a random 16-byte nonce of its own. From the master key
  and the nonce comes the file's key (HKDF-SHA512, info "fscrypt\0", 2,
  nonce): 64 bytes for AES-256-XTS contents (the data unit's number,
  little endian, is the tweak), the first 32 for AES-256-CTS-CBC names
  (a zero IV, the name padded with NULs to a multiple of 4, 8, 16 or 32
  bytes and to at least 16). Only these modes are supported, and none
  of the optional flags (direct keys, inode-number IVs).

  Without the key a name is shown as a no-key name: base64url (without
  padding) of 8 bytes of name hash (zero here) and the ciphertext, or
  for a long ciphertext its first 149 bytes and the SHA-256 of the rest.
  Such a name can be looked up and removed, as on Linux, but nothing can
  be created in the folder.
}
unit FileSystem.Encryption;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.EncryptionKeys,
  Cryptography.Aes,
  Cryptography.AesModes,
  Cryptography.Sha256;

const
  EncryptionContextSize = 40;
  EncryptionNonceSize = 16;
  EncryptionPolicyVersion2 = 2;
  ContentsModeAes256Xts = 1;
  NamesModeAes256Cts = 4;
  { The low two flag bits: names padded to 4, 8, 16 or 32 bytes. }
  PolicyFlagsPaddingMask = $03;
  { Encrypted names are never shorter (one AES block). }
  MinimumEncryptedNameSize = 16;
  MaximumEncryptedNameSize = 255;
  { No-key names: the ciphertext kept whole up to this size. }
  NoKeyCipherPrefixSize = 149;
  NoKeyHashSize = 8;
  NoKeyNameRecordSize = NoKeyHashSize + NoKeyCipherPrefixSize + Sha256DigestBytes;
  { Encoded: 189 bytes in base64url. }
  MaximumNoKeyNameLength = (NoKeyNameRecordSize * 4 + 2) div 3;

type
  TEncryptionContext = packed record
    Version: Byte;
    ContentsMode: Byte;
    NamesMode: Byte;
    Flags: Byte;
    LogDataUnitSize: Byte;
    Reserved: array[0..2] of Byte;
    KeyIdentifier: TEncryptionKeyIdentifier;
    Nonce: array[0..EncryptionNonceSize - 1] of Byte;
  end;

  { The keys of one file or folder, derived from its context. }
  PFileKeys = ^TFileKeys;
  TFileKeys = record
    Contents: TXtsKey;
    Names: TAesKeySchedule;
    NamePadding: LongWord;
    { EncryptionKeyGeneration when they were derived. }
    Generation: LongWord;
  end;

  { A no-key name taken apart. }
  PNoKeyName = ^TNoKeyName;
  TNoKeyName = record
    Cipher: array[0..NoKeyCipherPrefixSize - 1] of Byte;
    { All of the ciphertext (CipherSize bytes), or only its first
      NoKeyCipherPrefixSize bytes and the digest of the rest. }
    IsWhole: Boolean;
    CipherSize: LongWord;
    Digest: TSha256Digest;
  end;

{ The policy is one this driver can use (version 2, AES-256-XTS and
  AES-256-CTS, no flag but padding, data units of a whole block). }
function PolicyIsSupported(const Policy: TEncryptionPolicy): Boolean;
function ContextIsSupported(const Context: TEncryptionContext): Boolean;
procedure PolicyOfContext(const Context: TEncryptionContext; out Policy: TEncryptionPolicy);
{ A context for Policy with a fresh random nonce. }
procedure NewContext(const Policy: TEncryptionPolicy; out Context: TEncryptionContext);
{ Both have the same policy (the nonces aside). }
function SamePolicy(const First, Second: TEncryptionContext): Boolean;

{ The keys of the file with Context; False if its master key is not
  present (or too short for the modes). }
function DeriveFileKeys(const Context: TEncryptionContext; out Keys: TFileKeys): Boolean;
function FileKeysAreCurrent(const Keys: TFileKeys): Boolean;
procedure WipeFileKeys(var Keys: TFileKeys);

{ Encrypts a name of 1-255 bytes into Output (255 bytes of room);
  False if the padded name would be longer than 255 bytes. }
function EncryptName(const Keys: TFileKeys; Name: PByte; NameSize: LongWord; Output: PByte;
  out OutputSize: LongWord): Boolean;
{ Decrypts a stored name (16-255 bytes) into Output (255 bytes of
  room), dropping the padding; False if it is not a valid name (too
  short, a NUL inside - or a '/', unless it is a link's target -,
  nothing but padding). }
function DecryptName(const Keys: TFileKeys; Cipher: PByte; CipherSize: LongWord; Output: PByte;
  out NameSize: LongWord; IsLinkTarget: Boolean = False): Boolean;

{ Contents: Size bytes (a multiple of 16) of data unit Index. }
procedure EncryptDataUnit(const Keys: TFileKeys; Index: QWord; Data: PByte; Size: LongWord);
procedure DecryptDataUnit(const Keys: TFileKeys; Index: QWord; Data: PByte; Size: LongWord);

{ The no-key name of a stored name, as a NUL-terminated string (Output
  has room for MaximumNoKeyNameLength + 1 characters). }
procedure EncodeNoKeyName(Cipher: PByte; CipherSize: LongWord; Output: PChar);
{ False if Name is not a no-key name this could have made. }
function DecodeNoKeyName(Name: PChar; out NoKey: TNoKeyName): Boolean;
{ The stored name is the one the no-key name stands for. }
function NoKeyNameMatches(const NoKey: TNoKeyName; Cipher: PByte; CipherSize: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Random;

const
  ContentsKeySize = 64;
  NamesKeySize = 32;
  Base64UrlAlphabet: PChar = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

function PolicyIsSupported(const Policy: TEncryptionPolicy): Boolean;
var
  Index: Integer;
begin
  Result := (Policy.Version = EncryptionPolicyVersion2) and (Policy.ContentsMode = ContentsModeAes256Xts) and
    (Policy.NamesMode = NamesModeAes256Cts) and ((Policy.Flags and not PolicyFlagsPaddingMask) = 0) and
    (Policy.LogDataUnitSize = 0);
  for Index := 0 to 2 do
    if Policy.Reserved[Index] <> 0 then
      Result := False;
end;

procedure PolicyOfContext(const Context: TEncryptionContext; out Policy: TEncryptionPolicy);
begin
  Policy.Version := Context.Version;
  Policy.ContentsMode := Context.ContentsMode;
  Policy.NamesMode := Context.NamesMode;
  Policy.Flags := Context.Flags;
  Policy.LogDataUnitSize := Context.LogDataUnitSize;
  Policy.Reserved[0] := Context.Reserved[0];
  Policy.Reserved[1] := Context.Reserved[1];
  Policy.Reserved[2] := Context.Reserved[2];
  CopyMemory(@Policy.KeyIdentifier[0], @Context.KeyIdentifier[0], EncryptionKeyIdentifierSize);
end;

function ContextIsSupported(const Context: TEncryptionContext): Boolean;
var
  Policy: TEncryptionPolicy;
begin
  PolicyOfContext(Context, Policy);
  Result := PolicyIsSupported(Policy);
end;

procedure NewContext(const Policy: TEncryptionPolicy; out Context: TEncryptionContext);
begin
  Context.Version := Policy.Version;
  Context.ContentsMode := Policy.ContentsMode;
  Context.NamesMode := Policy.NamesMode;
  Context.Flags := Policy.Flags;
  Context.LogDataUnitSize := Policy.LogDataUnitSize;
  FillMemory(@Context.Reserved[0], 3, 0);
  CopyMemory(@Context.KeyIdentifier[0], @Policy.KeyIdentifier[0], EncryptionKeyIdentifierSize);
  FillRandom(@Context.Nonce[0], EncryptionNonceSize);
end;

function SamePolicy(const First, Second: TEncryptionContext): Boolean;
begin
  Result := MemoryIsEqual(@First, @Second, EncryptionContextSize - EncryptionNonceSize);
end;

function DeriveFileKeys(const Context: TEncryptionContext; out Keys: TFileKeys): Boolean;
var
  Secret: TMasterSecret;
  Derived: array[0..ContentsKeySize - 1] of Byte;
begin
  FillMemory(@Keys, SizeOf(Keys), 0);
  Keys.Generation := EncryptionKeyGeneration;
  if not ContextIsSupported(Context) or not FindMasterSecret(Context.KeyIdentifier, Secret) then
    Exit(False);
  { Linux refuses a master key shorter than the longest key it needs. }
  if Secret.KeySize < ContentsKeySize then
  begin
    WipeBytes(@Secret, SizeOf(Secret));
    Exit(False);
  end;
  DeriveFromSecret(Secret, HkdfContextPerFileKey, @Context.Nonce[0], EncryptionNonceSize, @Derived[0],
    ContentsKeySize);
  Result := PrepareXtsKey(@Derived[0], ContentsKeySize, Keys.Contents) and
    ExpandAesKey(@Derived[0], NamesKeySize, Keys.Names);
  Keys.NamePadding := LongWord(4) shl (Context.Flags and PolicyFlagsPaddingMask);
  WipeBytes(@Derived[0], SizeOf(Derived));
  WipeBytes(@Secret, SizeOf(Secret));
end;

function FileKeysAreCurrent(const Keys: TFileKeys): Boolean;
begin
  Result := Keys.Generation = EncryptionKeyGeneration;
end;

procedure WipeFileKeys(var Keys: TFileKeys);
begin
  WipeBytes(@Keys, SizeOf(Keys));
end;

{ --- Names ----------------------------------------------------------- }

function EncryptName(const Keys: TFileKeys; Name: PByte; NameSize: LongWord; Output: PByte;
  out OutputSize: LongWord): Boolean;
var
  Iv: TAesBlock;
begin
  OutputSize := 0;
  if (NameSize = 0) or (NameSize > MaximumEncryptedNameSize) then
    Exit(False);
  OutputSize := NameSize;
  if OutputSize < MinimumEncryptedNameSize then
    OutputSize := MinimumEncryptedNameSize;
  OutputSize := (OutputSize + Keys.NamePadding - 1) div Keys.NamePadding * Keys.NamePadding;
  if OutputSize > MaximumEncryptedNameSize then
    OutputSize := MaximumEncryptedNameSize;
  FillMemory(Output, OutputSize, 0);
  CopyMemory(Output, Name, NameSize);
  FillMemory(@Iv[0], SizeOf(Iv), 0);
  Result := EncryptCtsCbc(Keys.Names, @Iv[0], Output, OutputSize);
end;

function DecryptName(const Keys: TFileKeys; Cipher: PByte; CipherSize: LongWord; Output: PByte;
  out NameSize: LongWord; IsLinkTarget: Boolean): Boolean;
var
  Iv: TAesBlock;
  Index: LongWord;
begin
  NameSize := 0;
  if (CipherSize < MinimumEncryptedNameSize) or (CipherSize > MaximumEncryptedNameSize) then
    Exit(False);
  CopyMemory(Output, Cipher, CipherSize);
  FillMemory(@Iv[0], SizeOf(Iv), 0);
  if not DecryptCtsCbc(Keys.Names, @Iv[0], Output, CipherSize) then
    Exit(False);
  NameSize := CipherSize;
  while (NameSize > 0) and (Output[NameSize - 1] = 0) do
    Dec(NameSize);
  if NameSize = 0 then
    Exit(False);
  for Index := 0 to NameSize - 1 do
    if (Output[Index] = 0) or ((Output[Index] = Ord('/')) and not IsLinkTarget) then
      Exit(False);
  Result := True;
end;

{ --- Contents -------------------------------------------------------- }

procedure TweakOf(Index: QWord; out Tweak: TAesBlock);
var
  Position: Integer;
begin
  FillMemory(@Tweak[0], SizeOf(Tweak), 0);
  for Position := 0 to 7 do
    Tweak[Position] := Byte(Index shr (8 * Position));
end;

procedure EncryptDataUnit(const Keys: TFileKeys; Index: QWord; Data: PByte; Size: LongWord);
var
  Tweak: TAesBlock;
begin
  TweakOf(Index, Tweak);
  EncryptXts(Keys.Contents, @Tweak[0], Data, Size);
end;

procedure DecryptDataUnit(const Keys: TFileKeys; Index: QWord; Data: PByte; Size: LongWord);
var
  Tweak: TAesBlock;
begin
  TweakOf(Index, Tweak);
  DecryptXts(Keys.Contents, @Tweak[0], Data, Size);
end;

{ --- No-key names ---------------------------------------------------- }

procedure EncodeNoKeyName(Cipher: PByte; CipherSize: LongWord; Output: PChar);
var
  Gathered: array[0..NoKeyNameRecordSize - 1] of Byte;
  PackedSize: LongWord;
  Context: TSha256Context;
  Digest: TSha256Digest;
  Bits: LongWord;
  BitCount: LongWord;
  Index: LongWord;
  Length: LongWord;
begin
  FillMemory(@Gathered[0], SizeOf(Gathered), 0);
  if CipherSize <= NoKeyCipherPrefixSize then
  begin
    CopyMemory(@Gathered[NoKeyHashSize], Cipher, CipherSize);
    PackedSize := NoKeyHashSize + CipherSize;
  end
  else
  begin
    CopyMemory(@Gathered[NoKeyHashSize], Cipher, NoKeyCipherPrefixSize);
    BeginSha256(Context);
    AddToSha256(Context, Cipher + NoKeyCipherPrefixSize, CipherSize - NoKeyCipherPrefixSize);
    FinishSha256(Context, Digest);
    CopyMemory(@Gathered[NoKeyHashSize + NoKeyCipherPrefixSize], @Digest[0], Sha256DigestBytes);
    PackedSize := NoKeyNameRecordSize;
  end;
  Bits := 0;
  BitCount := 0;
  Length := 0;
  for Index := 0 to PackedSize - 1 do
  begin
    Bits := (Bits shl 8) or Gathered[Index];
    Inc(BitCount, 8);
    while BitCount >= 6 do
    begin
      Dec(BitCount, 6);
      Output[Length] := Base64UrlAlphabet[(Bits shr BitCount) and 63];
      Inc(Length);
    end;
  end;
  if BitCount > 0 then
  begin
    Output[Length] := Base64UrlAlphabet[(Bits shl (6 - BitCount)) and 63];
    Inc(Length);
  end;
  Output[Length] := #0;
end;

function Base64UrlValue(Character: Char): Integer;
begin
  case Character of
    'A'..'Z': Result := Ord(Character) - Ord('A');
    'a'..'z': Result := Ord(Character) - Ord('a') + 26;
    '0'..'9': Result := Ord(Character) - Ord('0') + 52;
    '-': Result := 62;
    '_': Result := 63;
  else
    Result := -1;
  end;
end;

function DecodeNoKeyName(Name: PChar; out NoKey: TNoKeyName): Boolean;
var
  Gathered: array[0..NoKeyNameRecordSize - 1] of Byte;
  PackedSize: LongWord;
  Bits: LongWord;
  BitCount: LongWord;
  Index: LongWord;
  Value: Integer;
begin
  FillMemory(@NoKey, SizeOf(NoKey), 0);
  PackedSize := 0;
  Bits := 0;
  BitCount := 0;
  Index := 0;
  while Name[Index] <> #0 do
  begin
    if Index >= MaximumNoKeyNameLength then
      Exit(False);
    Value := Base64UrlValue(Name[Index]);
    if Value < 0 then
      Exit(False);
    Bits := ((Bits shl 6) or LongWord(Value)) and $FFFF;
    Inc(BitCount, 6);
    if BitCount >= 8 then
    begin
      Dec(BitCount, 8);
      if PackedSize >= NoKeyNameRecordSize then
        Exit(False);
      Gathered[PackedSize] := Byte(Bits shr BitCount);
      Inc(PackedSize);
    end;
    Inc(Index);
  end;
  { Left-over bits must be zero, and fewer than a byte (one encoding
    per name). }
  if (BitCount >= 8) or ((Bits and ((LongWord(1) shl BitCount) - 1)) <> 0) then
    Exit(False);
  { At least one byte of ciphertext; whole, or exactly the long form. }
  if (PackedSize < NoKeyHashSize + 1) or
     ((PackedSize > NoKeyHashSize + NoKeyCipherPrefixSize) and (PackedSize <> NoKeyNameRecordSize)) then
    Exit(False);
  NoKey.IsWhole := PackedSize <> NoKeyNameRecordSize;
  if NoKey.IsWhole then
  begin
    NoKey.CipherSize := PackedSize - NoKeyHashSize;
    CopyMemory(@NoKey.Cipher[0], @Gathered[NoKeyHashSize], NoKey.CipherSize);
  end
  else
  begin
    NoKey.CipherSize := NoKeyCipherPrefixSize;
    CopyMemory(@NoKey.Cipher[0], @Gathered[NoKeyHashSize], NoKeyCipherPrefixSize);
    CopyMemory(@NoKey.Digest[0], @Gathered[NoKeyHashSize + NoKeyCipherPrefixSize], Sha256DigestBytes);
  end;
  Result := True;
end;

function NoKeyNameMatches(const NoKey: TNoKeyName; Cipher: PByte; CipherSize: LongWord): Boolean;
var
  Context: TSha256Context;
  Digest: TSha256Digest;
begin
  if NoKey.IsWhole then
    Exit((CipherSize = NoKey.CipherSize) and MemoryIsEqual(Cipher, @NoKey.Cipher[0], CipherSize));
  if (CipherSize <= NoKeyCipherPrefixSize) or not MemoryIsEqual(Cipher, @NoKey.Cipher[0], NoKeyCipherPrefixSize) then
    Exit(False);
  BeginSha256(Context);
  AddToSha256(Context, Cipher + NoKeyCipherPrefixSize, CipherSize - NoKeyCipherPrefixSize);
  FinishSha256(Context, Digest);
  Result := MemoryIsEqual(@Digest[0], @NoKey.Digest[0], Sha256DigestBytes);
end;

end.
