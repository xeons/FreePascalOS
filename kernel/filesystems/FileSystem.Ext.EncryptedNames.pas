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
  Names in encrypted ext folders (FileSystem.Ext.Encryption): the bytes
  stored for a name asked for, and the name shown for the bytes stored.

  With the folder's key a name is stored encrypted (FileSystem.
  Encryption.EncryptName) and shown decrypted. Without it the names are
  shown in their no-key form, and such a name finds the entry it stands
  for: whole (its ciphertext is in it) or, for a long one, by the first
  149 bytes and the digest of the rest, which only a search of every
  block can match (there is no hash to follow). Nothing can be added
  without the key. Folders that are also case-insensitive are not
  supported (Linux hashes those names differently).

  In other folders names are stored as they are.
}
unit FileSystem.Ext.EncryptedNames;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Encryption,
  FileSystem.Ext.Volume;

type
  TStoredName = record
    Bytes: array[0..MaximumEncryptedNameSize] of Byte;
    Length: LongWord;
    { A long no-key name: matched through NoKey, not Bytes. }
    UsesNoKey: Boolean;
    NoKey: TNoKeyName;
  end;

{ The stored form of Name, to look it up or remove it: StatusNotFound if
  no stored name can match it. }
function StoredNameForLookup(Directory: PExtNode; Name: PChar; out Stored: TStoredName): TFileSystemStatus;
{ The stored form of a name to add: StatusAccessDenied without the key. }
function StoredNameForAdding(Directory: PExtNode; Name: PChar; out Stored: TStoredName): TFileSystemStatus;
{ The name to show for Bytes, NUL-terminated in Shown (Capacity bytes). }
function ShownNameOf(Directory: PExtNode; Bytes: PByte; Length: LongWord; Shown: PChar;
  Capacity: LongWord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  FileSystem.Ext.DirectoryNames,
  FileSystem.Ext.Encryption;

function CopyPlainName(Name: PChar; out Stored: TStoredName): TFileSystemStatus;
var
  Length: LongWord;
begin
  FillMemory(@Stored, SizeOf(Stored), 0);
  Length := TextLength(Name);
  if (Length = 0) or (Length > MaximumEncryptedNameSize) then
    Exit(StatusNameTooLong);
  CopyMemory(@Stored.Bytes[0], Name, Length);
  Stored.Length := Length;
  Result := StatusSuccess;
end;

function IsDotName(Name: PChar): Boolean;
begin
  Result := TextIsEqual(Name, '.') or TextIsEqual(Name, '..');
end;

function StoredNameForLookup(Directory: PExtNode; Name: PChar; out Stored: TStoredName): TFileSystemStatus;
var
  Keys: PFileKeys;
begin
  if not NodeIsEncrypted(Directory) or IsDotName(Name) then
  begin
    Result := CopyPlainName(Name, Stored);
    if Result = StatusNameTooLong then
      Result := StatusNotFound;
    Exit;
  end;
  FillMemory(@Stored, SizeOf(Stored), 0);
  if DirectoryFoldsCase(Directory) then
    Exit(StatusUnsupported);
  Result := NodeKeysOf(Directory, Keys);
  if Result = StatusSuccess then
  begin
    if not EncryptName(Keys^, PByte(Name), TextLength(Name), @Stored.Bytes[0], Stored.Length) then
      Result := StatusNotFound;
    Exit;
  end;
  if Result <> StatusAccessDenied then
    Exit;
  if not DecodeNoKeyName(Name, Stored.NoKey) then
    Exit(StatusNotFound);
  Stored.UsesNoKey := not Stored.NoKey.IsWhole;
  Stored.Length := Stored.NoKey.CipherSize;
  CopyMemory(@Stored.Bytes[0], @Stored.NoKey.Cipher[0], Stored.Length);
  Result := StatusSuccess;
end;

function StoredNameForAdding(Directory: PExtNode; Name: PChar; out Stored: TStoredName): TFileSystemStatus;
var
  Keys: PFileKeys;
begin
  if not NodeIsEncrypted(Directory) then
    Exit(CopyPlainName(Name, Stored));
  FillMemory(@Stored, SizeOf(Stored), 0);
  if DirectoryFoldsCase(Directory) then
    Exit(StatusUnsupported);
  Result := NodeKeysOf(Directory, Keys);
  if Result <> StatusSuccess then
    Exit;
  if not EncryptName(Keys^, PByte(Name), TextLength(Name), @Stored.Bytes[0], Stored.Length) then
    Result := StatusNameTooLong;
end;

function ShownNameOf(Directory: PExtNode; Bytes: PByte; Length: LongWord; Shown: PChar;
  Capacity: LongWord): TFileSystemStatus;
var
  Keys: PFileKeys;
  Plain: array[0..MaximumEncryptedNameSize] of Byte;
  PlainSize: LongWord;
  IsDot: Boolean;
begin
  IsDot := ((Length = 1) and (Bytes[0] = Ord('.'))) or
    ((Length = 2) and (Bytes[0] = Ord('.')) and (Bytes[1] = Ord('.')));
  if not NodeIsEncrypted(Directory) or IsDot then
  begin
    if Length + 1 > Capacity then
      Exit(StatusNameTooLong);
    CopyMemory(Shown, Bytes, Length);
    Shown[Length] := #0;
    Exit(StatusSuccess);
  end;
  Result := NodeKeysOf(Directory, Keys);
  if (Result = StatusSuccess) and DecryptName(Keys^, Bytes, Length, @Plain[0], PlainSize) then
  begin
    if PlainSize + 1 > Capacity then
      Exit(StatusNameTooLong);
    CopyMemory(Shown, @Plain[0], PlainSize);
    Shown[PlainSize] := #0;
    Exit(StatusSuccess);
  end;
  if (Result <> StatusSuccess) and (Result <> StatusAccessDenied) then
    Exit;
  if Capacity < MaximumNoKeyNameLength + 1 then
    Exit(StatusNameTooLong);
  EncodeNoKeyName(Bytes, Length, Shown);
  Result := StatusSuccess;
end;

end.
