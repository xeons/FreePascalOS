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
  The on-disk structures of APFS, from Apple's "Apple File System
  Reference" (2020-06-22): objects and their header, the container and
  volume superblocks, checkpoint maps, object maps, B-tree nodes and
  the file-system records. Everything is little-endian.

  A container holds volumes; every object starts with a header (a
  Fletcher-64 checksum, its id, the transaction that wrote it, its
  type). Physical objects are named by their block, virtual ones by an
  id an object map turns into a block for a transaction, ephemeral ones
  live in the checkpoint area. A volume's files are records in its
  file-system tree, keyed by object id and record type.
}
unit FileSystem.Apfs.Structures;

{$mode objfpc}
{$pointermath on}

interface

const
  ContainerMagic = $4253584E;   { 'NXSB' }
  VolumeMagic = $42535041;      { 'APSB' }
  MinimumBlockSize = 4096;
  MaximumBlockSize = 65536;
  ObjectHeaderSize = 32;
  MaximumVolumes = 100;

  ObjectTypeMask = $0000FFFF;
  ObjectStorageMask = $C0000000;
  ObjectVirtual = $00000000;
  ObjectEphemeral = $80000000;
  ObjectPhysical = $40000000;
  ObjectNoHeader = $20000000;

  ObjectTypeContainer = $01;
  ObjectTypeBTree = $02;
  ObjectTypeBTreeNode = $03;
  ObjectTypeSpaceManager = $05;
  ObjectTypeObjectMap = $0B;
  ObjectTypeCheckpointMap = $0C;
  ObjectTypeVolume = $0D;

  { Container features this driver reads (version 2; version 1 is an
    early format; fusion containers span two devices). }
  ContainerIncompatibleVersion1 = $1;
  ContainerIncompatibleVersion2 = $2;
  ContainerIncompatibleFusion = $100;
  { nx_xp_desc_blocks: the descriptor area is a B-tree, not blocks. }
  CheckpointAreaIsTree = $80000000;

  VolumeIncompatibleCaseInsensitive = $1;
  VolumeIncompatibleDatalessSnapshots = $2;
  VolumeIncompatibleEncryptionRolled = $4;
  VolumeIncompatibleNormalizationInsensitive = $8;
  VolumeIncompatibleIncompleteRestore = $10;
  VolumeIncompatibleSealed = $20;
  VolumeIncompatibleKnown = $3F;
  VolumeFlagUnencrypted = $1;

  VolumeRoleNone = $0;
  VolumeRoleSystem = $1;
  VolumeRoleUser = $2;
  VolumeRoleData = $40;

  OmapValueDeleted = $1;
  OmapValueEncrypted = $4;
  OmapValueNoHeader = $8;

  NodeFlagRoot = $1;
  NodeFlagLeaf = $2;
  NodeFlagFixedSize = $4;
  NodeFlagHashed = $8;
  NodeFlagNoHeader = $10;
  NodeHeaderSize = 56;
  TreeInfoSize = 40;
  InvalidOffset = $FFFF;
  TreeFlagPhysical = $10;
  TreeFlagHashed = $80;

  ObjectIdMask = QWord($0FFFFFFFFFFFFFFF);
  RecordTypeShift = 60;
  RecordTypeExtent = 2;
  RecordTypeInode = 3;
  RecordTypeExtendedAttribute = 4;
  RecordTypeSiblingLink = 5;
  RecordTypeDataStreamId = 6;
  RecordTypeFileExtent = 8;
  RecordTypeDirectoryEntry = 9;

  RootDirectoryParent = 1;
  RootDirectoryInode = 2;
  PrivateDirectoryInode = 3;

  DirectoryEntryLengthMask = $3FF;
  DirectoryEntryHashShift = 10;
  DirectoryEntryTypeMask = $F;
  EntryTypeFifo = 1;
  EntryTypeCharacter = 2;
  EntryTypeDirectory = 4;
  EntryTypeBlock = 6;
  EntryTypeRegular = 8;
  EntryTypeLink = 10;
  EntryTypeSocket = 12;

  ExtendedFieldDataStream = 8;
  FileExtentLengthMask = QWord($00FFFFFFFFFFFFFF);

  AttributeDataStream = $1;
  AttributeDataEmbedded = $2;
  SymbolicLinkAttribute = 'com.apple.fs.symlink';

  ModeTypeMask = $F000;
  ModeFifo = $1000;
  ModeCharacter = $2000;
  ModeDirectory = $4000;
  ModeBlock = $6000;
  ModeRegular = $8000;
  ModeLink = $A000;
  ModeSocket = $C000;
  CompressedFileFlag = $20;

  { Inode values: the fixed part (the extended fields follow). }
  InodeFixedSize = 92;

type
  TObjectHeader = packed record
    Checksum: QWord;
    ObjectId: QWord;
    TransactionId: QWord;
    ObjectType: LongWord;
    Subtype: LongWord;
  end;
  PObjectHeader = ^TObjectHeader;

  TContainerSuperblock = packed record
    Header: TObjectHeader;
    Magic: LongWord;
    BlockSize: LongWord;
    BlockCount: QWord;
    Features: QWord;
    ReadOnlyCompatibleFeatures: QWord;
    IncompatibleFeatures: QWord;
    Uuid: array[0..15] of Byte;
    NextObjectId: QWord;
    NextTransactionId: QWord;
    DescriptorBlocks: LongWord;
    DataBlocks: LongWord;
    DescriptorBase: QWord;
    DataBase: QWord;
    DescriptorNext: LongWord;
    DataNext: LongWord;
    DescriptorIndex: LongWord;
    DescriptorLength: LongWord;
    DataIndex: LongWord;
    DataLength: LongWord;
    SpaceManagerId: QWord;
    ObjectMapId: QWord;
    ReaperId: QWord;
    TestType: LongWord;
    MaximumFileSystems: LongWord;
    FileSystemIds: array[0..MaximumVolumes - 1] of QWord;
  end;
  PContainerSuperblock = ^TContainerSuperblock;

  TCheckpointMapping = packed record
    ObjectType: LongWord;
    Subtype: LongWord;
    Size: LongWord;
    Pad: LongWord;
    FileSystemId: QWord;
    ObjectId: QWord;
    Address: QWord;
  end;
  PCheckpointMapping = ^TCheckpointMapping;

  TCheckpointMap = packed record
    Header: TObjectHeader;
    Flags: LongWord;
    Count: LongWord;
    { Count mappings follow. }
  end;
  PCheckpointMap = ^TCheckpointMap;

  TObjectMap = packed record
    Header: TObjectHeader;
    Flags: LongWord;
    SnapshotCount: LongWord;
    TreeType: LongWord;
    SnapshotTreeType: LongWord;
    TreeId: QWord;
    SnapshotTreeId: QWord;
  end;
  PObjectMap = ^TObjectMap;

  TObjectMapKey = packed record
    ObjectId: QWord;
    TransactionId: QWord;
  end;
  PObjectMapKey = ^TObjectMapKey;

  TObjectMapValue = packed record
    Flags: LongWord;
    Size: LongWord;
    Address: QWord;
  end;
  PObjectMapValue = ^TObjectMapValue;

  TNodeLocation = packed record
    Offset: Word;
    Length: Word;
  end;

  TTreeNode = packed record
    Header: TObjectHeader;
    Flags: Word;
    Level: Word;
    KeyCount: LongWord;
    TableSpace: TNodeLocation;
    FreeSpace: TNodeLocation;
    KeyFreeList: TNodeLocation;
    ValueFreeList: TNodeLocation;
  end;
  PTreeNode = ^TTreeNode;

  TTreeInfo = packed record
    Flags: LongWord;
    NodeSize: LongWord;
    KeySize: LongWord;
    ValueSize: LongWord;
    LongestKey: LongWord;
    LongestValue: LongWord;
    KeyCount: QWord;
    NodeCount: QWord;
  end;
  PTreeInfo = ^TTreeInfo;

  TSpaceManagerDevice = packed record
    BlockCount: QWord;
    ChunkCount: QWord;
    InfoBlockCount: LongWord;
    InfoAddressBlockCount: LongWord;
    FreeCount: QWord;
    AddressOffset: LongWord;
    Reserved: LongWord;
    Reserved2: QWord;
  end;

  TSpaceManager = packed record
    Header: TObjectHeader;
    BlockSize: LongWord;
    BlocksPerChunk: LongWord;
    ChunksPerInfoBlock: LongWord;
    InfoBlocksPerAddressBlock: LongWord;
    Devices: array[0..1] of TSpaceManagerDevice;
  end;
  PSpaceManager = ^TSpaceManager;

  TVolumeSuperblock = packed record
    Header: TObjectHeader;
    Magic: LongWord;
    Index: LongWord;
    Features: QWord;
    ReadOnlyCompatibleFeatures: QWord;
    IncompatibleFeatures: QWord;
    UnmountTime: QWord;
    ReserveBlockCount: QWord;
    QuotaBlockCount: QWord;
    AllocatedCount: QWord;
    MetaCrypto: array[0..19] of Byte;
    RootTreeType: LongWord;
    ExtentReferenceTreeType: LongWord;
    SnapshotMetaTreeType: LongWord;
    ObjectMapId: QWord;
    RootTreeId: QWord;
    ExtentReferenceTreeId: QWord;
    SnapshotMetaTreeId: QWord;
    RevertToTransaction: QWord;
    RevertToSuperblock: QWord;
    NextObjectId: QWord;
    FileCount: QWord;
    DirectoryCount: QWord;
    SymbolicLinkCount: QWord;
    OtherCount: QWord;
    SnapshotCount: QWord;
    TotalBlocksAllocated: QWord;
    TotalBlocksFreed: QWord;
    Uuid: array[0..15] of Byte;
    LastModificationTime: QWord;
    Flags: QWord;
    FormattedBy: array[0..47] of Byte;
    ModifiedBy: array[0..8 * 48 - 1] of Byte;
    Name: array[0..255] of Char;
    NextDocumentId: LongWord;
    Role: Word;
    Reserved: Word;
    RootToTransaction: QWord;
    EncryptionRollingStateId: QWord;
    CloneInfoIdEpoch: QWord;
    CloneInfoTransaction: QWord;
    SnapshotMetaExtendedId: QWord;
    VolumeGroupId: array[0..15] of Byte;
    IntegrityMetaId: QWord;
    FileExtentTreeId: QWord;
    FileExtentTreeType: LongWord;
  end;
  PVolumeSuperblock = ^TVolumeSuperblock;

  TInodeValue = packed record
    ParentId: QWord;
    PrivateId: QWord;
    CreateTime: QWord;
    ModificationTime: QWord;
    ChangeTime: QWord;
    AccessTime: QWord;
    InternalFlags: QWord;
    ChildrenOrLinks: LongInt;
    DefaultProtectionClass: LongWord;
    WriteGenerationCounter: LongWord;
    BsdFlags: LongWord;
    Owner: LongWord;
    Group: LongWord;
    Mode: Word;
    Pad1: Word;
    UncompressedSize: QWord;
  end;
  PInodeValue = ^TInodeValue;

  TDataStream = packed record
    Size: QWord;
    AllocatedSize: QWord;
    DefaultCryptoId: QWord;
    TotalBytesWritten: QWord;
    TotalBytesRead: QWord;
  end;
  PDataStream = ^TDataStream;

  TFileExtentValue = packed record
    LengthAndFlags: QWord;
    PhysicalBlock: QWord;
    CryptoId: QWord;
  end;
  PFileExtentValue = ^TFileExtentValue;

  TDirectoryEntryValue = packed record
    FileId: QWord;
    DateAdded: QWord;
    Flags: Word;
  end;
  PDirectoryEntryValue = ^TDirectoryEntryValue;

  TAttributeValueHeader = packed record
    Flags: Word;
    DataLength: Word;
  end;
  PAttributeValueHeader = ^TAttributeValueHeader;

  TAttributeStream = packed record
    StreamId: QWord;
    Stream: TDataStream;
  end;
  PAttributeStream = ^TAttributeStream;

  { Sealed volumes' file extents (their own tree). }
  TFileExtentTreeKey = packed record
    PrivateId: QWord;
    LogicalAddress: QWord;
  end;
  PFileExtentTreeKey = ^TFileExtentTreeKey;

  TFileExtentTreeValue = packed record
    LengthAndFlags: QWord;
    PhysicalBlock: QWord;
  end;
  PFileExtentTreeValue = ^TFileExtentTreeValue;

{ Whether Block (Size bytes) carries its correct Fletcher-64 checksum. }
function ObjectChecksumIsValid(Block: PByte; Size: LongWord): Boolean;

function RecordObjectId(Key: PByte): QWord; inline;
function RecordType(Key: PByte): LongWord; inline;

implementation

function ObjectChecksumIsValid(Block: PByte; Size: LongWord): Boolean;
const
  Modulus = QWord($FFFFFFFF);
var
  Words: PLongWord;
  Index: LongWord;
  Sum1, Sum2, Check1, Check2: QWord;
begin
  Words := PLongWord(Block + 8);
  Sum1 := 0;
  Sum2 := 0;
  for Index := 1 to (Size - 8) div 4 do
  begin
    Sum1 := (Sum1 + Words[Index - 1]) mod Modulus;
    Sum2 := (Sum2 + Sum1) mod Modulus;
  end;
  Check1 := Modulus - ((Sum1 + Sum2) mod Modulus);
  Check2 := Modulus - ((Sum1 + Check1) mod Modulus);
  Result := PObjectHeader(Block)^.Checksum = (Check2 shl 32) or Check1;
end;

function RecordObjectId(Key: PByte): QWord; inline;
begin
  Result := PQWord(Key)^ and ObjectIdMask;
end;

function RecordType(Key: PByte): LongWord; inline;
begin
  Result := LongWord(PQWord(Key)^ shr RecordTypeShift);
end;

end.
