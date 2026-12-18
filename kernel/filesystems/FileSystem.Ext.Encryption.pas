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
  Encrypted files and folders on ext4 (the encrypt feature), with the
  policies, keys and ciphers of FileSystem.Encryption.

  An encrypted inode has the encrypt flag and its 40-byte context as the
  extended attribute "c" of index 9, inside the inode (inodes of more
  than 128 bytes). Regular files' blocks are encrypted with AES-XTS,
  each block a data unit numbered by its logical block; holes stay holes
  (zeros, unencrypted). A block of zeros on disk is one just allocated
  and not written yet: its plain text is taken as zeros when part of it
  is written. Names in encrypted folders are encrypted
  (FileSystem.Ext.EncryptedNames), and so are symbolic links' targets:
  stored as a 16-bit length and the encrypted target, in the inode (when
  shorter than 60 bytes) or a block, never encrypted as contents.

  New files and folders in an encrypted folder get its policy with a
  nonce of their own; that needs the folder's key, as does anything that
  reads or writes names or contents (StatusAccessDenied without it).
  The keys of a node are derived when first needed and kept with it
  until it is released or its master key is removed.
}
unit FileSystem.Ext.Encryption;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Encryption,
  FileSystem.Ext.Volume;

function NodeIsEncrypted(Node: PExtNode): Boolean;
{ The node's context: StatusCorrupted if an encrypted node has none (or
  a damaged one), StatusUnsupported for a policy this driver cannot use. }
function ReadNodeContext(Node: PExtNode; out Context: TEncryptionContext): TFileSystemStatus;
{ The node's keys (owned by the node): StatusAccessDenied if its master
  key is not present. }
function NodeKeysOf(Node: PExtNode; out Keys: PFileKeys): TFileSystemStatus;
procedure ForgetNodeKeys(Node: PExtNode);

{ Gives Child, new in Parent, the folder's policy (if it has one) with a
  nonce of its own. The inode is not written. }
function InheritEncryption(Parent, Child: PExtNode): TFileSystemStatus;
{ Node may be given a name in Directory: an encrypted folder takes only
  nodes with its policy (Linux's rule; EXDEV there). }
function EncryptionAcceptsNode(Directory, Node: PExtNode): Boolean;

{ Reads or writes the contents of an encrypted regular file (blocks
  allocated already for a write; a nil Buffer writes zeros). }
function TransferEncryptedData(Node: PExtNode; Offset, ByteCount: QWord; Buffer: PByte;
  IsWrite: Boolean): TFileSystemStatus;

{ Symbolic links: the bytes stored for Target (Stored has room for 2 +
  255 bytes), and Target from the bytes stored. Without the key the
  target is the no-key form of its ciphertext. }
function EncryptLinkTarget(Node: PExtNode; Target: PChar; Stored: PByte; out StoredSize: LongWord): TFileSystemStatus;
function DecryptLinkTarget(Node: PExtNode; Stored: PByte; StoredSize: LongWord; Target: PChar;
  Capacity: PtrUInt): TFileSystemStatus;

{ The driver's SetEncryptionPolicy and GetEncryptionPolicy. }
function ExtSetEncryptionPolicy(Node: PNode; const Policy: TEncryptionPolicy): TFileSystemStatus;
function ExtGetEncryptionPolicy(Node: PNode; out Policy: TEncryptionPolicy): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Cryptography.Aes,
  FileSystem.EncryptionKeys,
  FileSystem.Ext.Structures,
  FileSystem.Ext.InodeAttributes,
  FileSystem.Ext.Blocks,
  FileSystem.Ext.Directories,
  FileSystem.Ext.DirectoryNames;

const
  ContextAttributeName: PChar = 'c';
  { Symbolic link targets: their length before the ciphertext. }
  LinkLengthSize = 2;

function NodeIsEncrypted(Node: PExtNode): Boolean;
begin
  Result := (InodeRecord(Node)^.Flags and InodeFlagEncrypted) <> 0;
end;

function ReadNodeContext(Node: PExtNode; out Context: TEncryptionContext): TFileSystemStatus;
var
  ValueOffset, ValueSize: LongWord;
begin
  FillMemory(@Context, SizeOf(Context), 0);
  Result := InodeAttributeValue(Node, AttributeIndexEncryption, ContextAttributeName, 1, ValueOffset, ValueSize);
  if Result = StatusNotFound then
    Exit(StatusCorrupted);
  if Result <> StatusSuccess then
    Exit;
  { Version 1 contexts (28 bytes) are not supported. }
  if (ValueSize >= 1) and (Node^.InodeBytes[ValueOffset] <> EncryptionPolicyVersion2) then
    Exit(StatusUnsupported);
  if ValueSize <> EncryptionContextSize then
    Exit(StatusCorrupted);
  CopyMemory(@Context, @Node^.InodeBytes[ValueOffset], EncryptionContextSize);
  if not ContextIsSupported(Context) then
    Result := StatusUnsupported;
end;

procedure ForgetNodeKeys(Node: PExtNode);
begin
  if Node^.Keys = nil then
    Exit;
  WipeFileKeys(PFileKeys(Node^.Keys)^);
  FreeKernelMemory(Node^.Keys);
  Node^.Keys := nil;
end;

function NodeKeysOf(Node: PExtNode; out Keys: PFileKeys): TFileSystemStatus;
var
  Context: TEncryptionContext;
begin
  Keys := PFileKeys(Node^.Keys);
  if (Keys <> nil) and FileKeysAreCurrent(Keys^) then
    Exit(StatusSuccess);
  ForgetNodeKeys(Node);
  Keys := nil;
  Result := ReadNodeContext(Node, Context);
  if Result <> StatusSuccess then
    Exit;
  Keys := PFileKeys(AllocateKernelMemory(SizeOf(TFileKeys)));
  if Keys = nil then
    Exit(StatusOutOfMemory);
  if not DeriveFileKeys(Context, Keys^) then
  begin
    WipeFileKeys(Keys^);
    FreeKernelMemory(Keys);
    Keys := nil;
    Exit(StatusAccessDenied);
  end;
  Node^.Keys := Keys;
end;

function StoreContext(Node: PExtNode; const Context: TEncryptionContext): TFileSystemStatus;
begin
  Result := AddInodeAttribute(Node, AttributeIndexEncryption, ContextAttributeName, 1, @Context,
    EncryptionContextSize);
  { 128-byte inodes, or no room left: Linux would use an attribute
    block, which this driver does not write. }
  if Result = StatusNoSpace then
    Result := StatusUnsupported;
  if Result = StatusSuccess then
    InodeRecord(Node)^.Flags := InodeRecord(Node)^.Flags or InodeFlagEncrypted;
end;

function InheritEncryption(Parent, Child: PExtNode): TFileSystemStatus;
var
  ParentContext: TEncryptionContext;
  Context: TEncryptionContext;
  Policy: TEncryptionPolicy;
  Keys: PFileKeys;
begin
  if not NodeIsEncrypted(Parent) then
    Exit(StatusSuccess);
  Result := NodeKeysOf(Parent, Keys);
  if Result = StatusSuccess then
    Result := ReadNodeContext(Parent, ParentContext);
  if Result <> StatusSuccess then
    Exit;
  PolicyOfContext(ParentContext, Policy);
  NewContext(Policy, Context);
  Result := StoreContext(Child, Context);
end;

function EncryptionAcceptsNode(Directory, Node: PExtNode): Boolean;
var
  DirectoryContext, NodeContext: TEncryptionContext;
begin
  if not NodeIsEncrypted(Directory) then
    Exit(True);
  Result := NodeIsEncrypted(Node) and (ReadNodeContext(Directory, DirectoryContext) = StatusSuccess) and
    (ReadNodeContext(Node, NodeContext) = StatusSuccess) and SamePolicy(DirectoryContext, NodeContext);
end;

{ --- Contents -------------------------------------------------------- }

function BlockIsZero(Data: PByte; Size: LongWord): Boolean;
var
  Index: LongWord;
begin
  for Index := 0 to Size - 1 do
    if Data[Index] <> 0 then
      Exit(False);
  Result := True;
end;

function TransferEncryptedData(Node: PExtNode; Offset, ByteCount: QWord; Buffer: PByte;
  IsWrite: Boolean): TFileSystemStatus;
var
  Ext: PExtVolume;
  Volume: PVolume;
  Keys: PFileKeys;
  Block: PByte;
  LogicalBlock: QWord;
  OffsetInBlock: QWord;
  ChunkBytes: QWord;
  PhysicalBlock: QWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Volume := Node^.Common.Volume;
  Result := NodeKeysOf(Node, Keys);
  if Result <> StatusSuccess then
    Exit;
  Block := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if Block = nil then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
  while ByteCount > 0 do
  begin
    LogicalBlock := Offset div Ext^.BlockSize;
    if LogicalBlock > High(LongWord) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    OffsetInBlock := Offset mod Ext^.BlockSize;
    ChunkBytes := Ext^.BlockSize - OffsetInBlock;
    if ChunkBytes > ByteCount then
      ChunkBytes := ByteCount;
    Result := MapLogicalBlock(Node, LongWord(LogicalBlock), PhysicalBlock);
    if Result <> StatusSuccess then
      Break;

    if not IsWrite then
    begin
      if PhysicalBlock = 0 then
        ZeroMemory(Buffer, ChunkBytes)
      else
      begin
        if not ExtRead(Volume, PhysicalBlock * Ext^.BlockSize, Ext^.BlockSize, Block) then
        begin
          Result := StatusIoError;
          Break;
        end;
        DecryptDataUnit(Keys^, LogicalBlock, Block, Ext^.BlockSize);
        CopyMemory(Buffer, Block + OffsetInBlock, ChunkBytes);
      end;
    end
    else
    begin
      if PhysicalBlock = 0 then
      begin
        Result := StatusCorrupted; { the caller should have allocated it }
        Break;
      end;
      if ChunkBytes < Ext^.BlockSize then
      begin
        if not ExtRead(Volume, PhysicalBlock * Ext^.BlockSize, Ext^.BlockSize, Block) then
        begin
          Result := StatusIoError;
          Break;
        end;
        if not BlockIsZero(Block, Ext^.BlockSize) then
          DecryptDataUnit(Keys^, LogicalBlock, Block, Ext^.BlockSize);
      end;
      if Buffer = nil then
        ZeroMemory(Block + OffsetInBlock, ChunkBytes)
      else
        CopyMemory(Block + OffsetInBlock, Buffer, ChunkBytes);
      EncryptDataUnit(Keys^, LogicalBlock, Block, Ext^.BlockSize);
      if not ExtWriteData(Volume, PhysicalBlock * Ext^.BlockSize, Ext^.BlockSize, Block) then
      begin
        Result := StatusIoError;
        Break;
      end;
    end;

    if Buffer <> nil then
      Buffer := Buffer + ChunkBytes;
    Offset := Offset + ChunkBytes;
    ByteCount := ByteCount - ChunkBytes;
  end;
  WipeBytes(Block, Ext^.BlockSize);
  FreeKernelMemory(Block);
end;

{ --- Symbolic links -------------------------------------------------- }

function EncryptLinkTarget(Node: PExtNode; Target: PChar; Stored: PByte; out StoredSize: LongWord): TFileSystemStatus;
var
  Keys: PFileKeys;
  CipherSize: LongWord;
  TargetSize: LongWord;
begin
  StoredSize := 0;
  Result := NodeKeysOf(Node, Keys);
  if Result <> StatusSuccess then
    Exit;
  TargetSize := 0;
  while Target[TargetSize] <> #0 do
  begin
    Inc(TargetSize);
    if TargetSize > MaximumEncryptedNameSize then
      Exit(StatusNameTooLong);
  end;
  if not EncryptName(Keys^, PByte(Target), TargetSize, Stored + LinkLengthSize, CipherSize) then
    Exit(StatusNameTooLong);
  PWord(Stored)^ := Word(CipherSize);
  StoredSize := LinkLengthSize + CipherSize;
end;

function DecryptLinkTarget(Node: PExtNode; Stored: PByte; StoredSize: LongWord; Target: PChar;
  Capacity: PtrUInt): TFileSystemStatus;
var
  Keys: PFileKeys;
  CipherSize: LongWord;
  Plain: array[0..MaximumEncryptedNameSize] of Byte;
  Shown: array[0..MaximumNoKeyNameLength] of Char;
  PlainSize: LongWord;
  ShownSize: LongWord;
begin
  if StoredSize < LinkLengthSize then
    Exit(StatusCorrupted);
  CipherSize := PWord(Stored)^;
  if (LinkLengthSize + CipherSize <> StoredSize) or (CipherSize < MinimumEncryptedNameSize) or
     (CipherSize > MaximumEncryptedNameSize) then
    Exit(StatusCorrupted);
  Result := NodeKeysOf(Node, Keys);
  if Result = StatusAccessDenied then
  begin
    EncodeNoKeyName(Stored + LinkLengthSize, CipherSize, @Shown[0]);
    ShownSize := 0;
    while Shown[ShownSize] <> #0 do
      Inc(ShownSize);
    if ShownSize + 1 > Capacity then
      Exit(StatusNameTooLong);
    CopyMemory(Target, @Shown[0], ShownSize + 1);
    Exit(StatusSuccess);
  end;
  if Result <> StatusSuccess then
    Exit;
  if not DecryptName(Keys^, Stored + LinkLengthSize, CipherSize, @Plain[0], PlainSize, True) then
    Exit(StatusCorrupted);
  if PlainSize + 1 > Capacity then
    Exit(StatusNameTooLong);
  CopyMemory(Target, @Plain[0], PlainSize);
  Target[PlainSize] := #0;
  Result := StatusSuccess;
end;

{ --- Policies -------------------------------------------------------- }

function ExtSetEncryptionPolicy(Node: PNode; const Policy: TEncryptionPolicy): TFileSystemStatus;
var
  ExtNode: PExtNode;
  Existing: TEncryptionContext;
  Context: TEncryptionContext;
  IsEmpty: Boolean;
begin
  ExtNode := PExtNode(Node);
  if not HasIncompatibleFeature(ExtVolumeOf(Node), IncompatibleEncryption) then
    Exit(StatusUnsupported);
  if Node^.Information.Kind <> NodeKindDirectory then
    Exit(StatusNotADirectory);
  if not PolicyIsSupported(Policy) then
    Exit(StatusUnsupported);
  if NodeIsEncrypted(ExtNode) then
  begin
    Result := ReadNodeContext(ExtNode, Existing);
    if Result <> StatusSuccess then
      Exit;
    NewContext(Policy, Context);
    if SamePolicy(Existing, Context) then
      Exit(StatusSuccess);
    Exit(StatusAlreadyExists);
  end;
  if DirectoryFoldsCase(ExtNode) then
    Exit(StatusUnsupported);
  Result := DirectoryIsEmpty(ExtNode, IsEmpty);
  if Result <> StatusSuccess then
    Exit;
  if not IsEmpty then
    Exit(StatusDirectoryNotEmpty);
  if not EncryptionKeyIsPresent(Policy.KeyIdentifier) then
    Exit(StatusAccessDenied);
  Result := PrepareDirectoryForChange(ExtNode);
  if Result <> StatusSuccess then
    Exit;
  NewContext(Policy, Context);
  Result := StoreContext(ExtNode, Context);
  if Result = StatusSuccess then
    Result := WriteNodeInode(ExtNode);
end;

function ExtGetEncryptionPolicy(Node: PNode; out Policy: TEncryptionPolicy): TFileSystemStatus;
var
  Context: TEncryptionContext;
begin
  FillMemory(@Policy, SizeOf(Policy), 0);
  if not NodeIsEncrypted(PExtNode(Node)) then
    Exit(StatusNotFound);
  Result := ReadNodeContext(PExtNode(Node), Context);
  if Result = StatusSuccess then
    PolicyOfContext(Context, Policy);
end;

end.
