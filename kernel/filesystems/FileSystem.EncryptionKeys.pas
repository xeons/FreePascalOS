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
  The master keys of encrypted folders (FileSystem.Encryption), as
  root adds and removes them (CallEncryptionRequest): one store for the
  whole system, where Linux keeps one per file system.

  A key is known by its identifier, which is derived from it (HKDF-
  SHA512, as fscrypt version 2 does), so that a policy names its key
  without telling anything about it. The store keeps the key's HKDF
  pseudorandom key (every per-file key is derived from that), never the
  key itself, and wipes it when the key is removed.

  Generation changes whenever a key goes: what was derived from a key
  (the per-file keys cached with nodes) is thrown away when it no longer
  matches, so a removed key stops working on the next use. Files that
  are open keep their name but can be read or written no more.
}
unit FileSystem.EncryptionKeys;

{$mode objfpc}

interface

uses
  FileSystem.Types;

const
  EncryptionKeyIdentifierSize = 16;
  { Master keys are 16 to 64 bytes (64 for AES-256-XTS contents). }
  MinimumMasterKeySize = 16;
  MaximumMasterKeySize = 64;
  { The most keys present at once. }
  MaximumEncryptionKeys = 32;

type
  { What per-file keys are derived from: the HKDF pseudorandom key of a
    master key, and the master key's size. }
  TMasterSecret = record
    PseudorandomKey: array[0..63] of Byte;
    KeySize: LongWord;
  end;

procedure InitializeEncryptionKeys;

{ Adds a master key (16 to 64 bytes): its identifier is returned. Adding
  a key present already succeeds. StatusNoSpace if the store is full. }
function AddEncryptionKey(Key: PByte; KeySize: LongWord;
  out Identifier: TEncryptionKeyIdentifier): TFileSystemStatus;
{ StatusNotFound if no such key is present. }
function RemoveEncryptionKey(const Identifier: TEncryptionKeyIdentifier): TFileSystemStatus;
function EncryptionKeyIsPresent(const Identifier: TEncryptionKeyIdentifier): Boolean;
{ A copy of the key's secret (wipe it after use, Cryptography.Aes.WipeBytes);
  False if the key is not present. }
function FindMasterSecret(const Identifier: TEncryptionKeyIdentifier; out Secret: TMasterSecret): Boolean;
{ Changes whenever a key is removed. }
function EncryptionKeyGeneration: LongWord;

{ The fscrypt HKDF info contexts. }
const
  HkdfContextKeyIdentifier = 1;
  HkdfContextPerFileKey = 2;

{ Derives Size bytes for Context ("fscrypt\0", the context byte, then
  Info) from Secret. }
procedure DeriveFromSecret(const Secret: TMasterSecret; Context: Byte; Info: PByte; InfoSize: LongWord;
  Output: PByte; Size: LongWord);

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  Cryptography.Aes,
  Cryptography.Hkdf;

type
  TStoredKey = record
    InUse: Boolean;
    Identifier: TEncryptionKeyIdentifier;
    Secret: TMasterSecret;
  end;

var
  Keys: array[0..MaximumEncryptionKeys - 1] of TStoredKey;
  KeysLock: TMutex;
  Generation: LongWord;
  Initialized: Boolean = False;

procedure InitializeEncryptionKeys;
begin
  if Initialized then
    Exit;
  FillMemory(@Keys[0], SizeOf(Keys), 0);
  InitializeMutex(KeysLock);
  Generation := 1;
  Initialized := True;
end;

procedure DeriveFromSecret(const Secret: TMasterSecret; Context: Byte; Info: PByte; InfoSize: LongWord;
  Output: PByte; Size: LongWord);
const
  Prefix: array[0..7] of Char = ('f', 's', 'c', 'r', 'y', 'p', 't', #0);
var
  FullInfo: array[0..63] of Byte;
begin
  CopyMemory(@FullInfo[0], @Prefix[0], 8);
  FullInfo[8] := Context;
  if InfoSize > SizeOf(FullInfo) - 9 then
    InfoSize := SizeOf(FullInfo) - 9;
  if InfoSize > 0 then
    CopyMemory(@FullInfo[9], Info, InfoSize);
  ExpandHkdf(@Secret.PseudorandomKey[0], @FullInfo[0], 9 + InfoSize, Output, Size);
end;

function FindSlot(const Identifier: TEncryptionKeyIdentifier): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumEncryptionKeys - 1 do
    if Keys[Index].InUse and MemoryIsEqual(@Keys[Index].Identifier[0], @Identifier[0], EncryptionKeyIdentifierSize) then
      Exit(Index);
  Result := -1;
end;

function AddEncryptionKey(Key: PByte; KeySize: LongWord;
  out Identifier: TEncryptionKeyIdentifier): TFileSystemStatus;
var
  Secret: TMasterSecret;
  Index: LongInt;
begin
  FillMemory(@Identifier[0], EncryptionKeyIdentifierSize, 0);
  if (KeySize < MinimumMasterKeySize) or (KeySize > MaximumMasterKeySize) then
    Exit(StatusInvalidName);
  InitializeEncryptionKeys;
  ExtractHkdf(nil, 0, Key, KeySize, @Secret.PseudorandomKey[0]);
  Secret.KeySize := KeySize;
  DeriveFromSecret(Secret, HkdfContextKeyIdentifier, nil, 0, @Identifier[0], EncryptionKeyIdentifierSize);

  AcquireMutex(KeysLock);
  Result := StatusSuccess;
  if FindSlot(Identifier) < 0 then
  begin
    Index := 0;
    while (Index < MaximumEncryptionKeys) and Keys[Index].InUse do
      Inc(Index);
    if Index >= MaximumEncryptionKeys then
      Result := StatusNoSpace
    else
    begin
      Keys[Index].Identifier := Identifier;
      Keys[Index].Secret := Secret;
      Keys[Index].InUse := True;
    end;
  end;
  ReleaseMutex(KeysLock);
  WipeBytes(@Secret, SizeOf(Secret));
end;

function RemoveEncryptionKey(const Identifier: TEncryptionKeyIdentifier): TFileSystemStatus;
var
  Index: LongInt;
begin
  InitializeEncryptionKeys;
  AcquireMutex(KeysLock);
  Index := FindSlot(Identifier);
  if Index < 0 then
    Result := StatusNotFound
  else
  begin
    WipeBytes(@Keys[Index], SizeOf(TStoredKey));
    Inc(Generation);
    Result := StatusSuccess;
  end;
  ReleaseMutex(KeysLock);
end;

function EncryptionKeyIsPresent(const Identifier: TEncryptionKeyIdentifier): Boolean;
begin
  InitializeEncryptionKeys;
  AcquireMutex(KeysLock);
  Result := FindSlot(Identifier) >= 0;
  ReleaseMutex(KeysLock);
end;

function FindMasterSecret(const Identifier: TEncryptionKeyIdentifier; out Secret: TMasterSecret): Boolean;
var
  Index: LongInt;
begin
  InitializeEncryptionKeys;
  AcquireMutex(KeysLock);
  Index := FindSlot(Identifier);
  Result := Index >= 0;
  if Result then
    Secret := Keys[Index].Secret
  else
    FillMemory(@Secret, SizeOf(Secret), 0);
  ReleaseMutex(KeysLock);
end;

function EncryptionKeyGeneration: LongWord;
begin
  InitializeEncryptionKeys;
  Result := Generation;
end;

end.
