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
  On-disk structures of HFS+ and HFSX, from Apple's Technical Note
  TN1150 "HFS Plus Volume Format" (names follow the note's, without
  their prefixes). Everything on disk is big-endian, except the journal
  (in the byte order of the machine that wrote it, which its header
  tells) and the decmpfs header of compressed files (little-endian):
  the records keep the raw values, read and written through BigEndian16,
  BigEndian32 and BigEndian64.
}
unit FileSystem.HfsPlus.Structures;

{$mode objfpc}
{$pointermath on}

interface

const
  VolumeHeaderOffset = 1024;
  SignatureHfsPlus = $482B; { 'H+' }
  SignatureHfsx = $4858; { 'HX' }
  SignatureHfs = $4244; { 'BD', the HFS wrapper }
  VersionHfsPlus = 4;
  VersionHfsx = 5;

  { TVolumeHeader.Attributes }
  VolumeHardwareLockBit = 1 shl 7;
  VolumeUnmountedBit = 1 shl 8;
  VolumeSparedBlocksBit = 1 shl 9;
  VolumeInconsistentBit = 1 shl 11;
  VolumeIdsReusedBit = 1 shl 12;
  VolumeJournaledBit = 1 shl 13;
  VolumeSoftwareLockBit = 1 shl 15;

  { What this driver writes in LastMountedVersion ('fpos'). }
  LastMountedVersionOurs = $66706F73;
  { A journaled volume mounted by Mac OS X without its journal. }
  LastMountedVersionUnjournaled = $6673636B; { 'fsck' }
  LastMountedVersionJournaled = $4846534A; { 'HFSJ' }

  { Catalog node IDs. }
  RootParentId = 1;
  RootFolderId = 2;
  ExtentsFileId = 3;
  CatalogFileId = 4;
  BadBlockFileId = 5;
  AllocationFileId = 6;
  StartupFileId = 7;
  AttributesFileId = 8;
  FirstUserCatalogId = 16;

  { B-tree node kinds and header attributes. }
  NodeKindLeaf = -1;
  NodeKindIndex = 0;
  NodeKindHeader = 1;
  NodeKindMap = 2;
  BTreeBadClose = $01;
  BTreeBigKeys = $02;
  BTreeVariableIndexKeys = $04;
  { THeaderRecord.KeyCompareType of HFSX catalogs. }
  KeyCompareCaseFolding = $CF;
  KeyCompareBinary = $BC;

  { Catalog record types. }
  RecordFolder = 1;
  RecordFile = 2;
  RecordFolderThread = 3;
  RecordFileThread = 4;

  { TCatalogFile.Flags and TCatalogFolder.Flags }
  CatalogFileLocked = $0001;
  CatalogThreadExists = $0002;
  CatalogHasAttributes = $0004;
  CatalogHasSecurity = $0008;
  CatalogHasFolderCount = $0010;
  CatalogHasLinkChain = $0020;
  CatalogHasChildLink = $0040;
  CatalogHasDateAdded = $0080;

  { Fork types in extent keys. }
  ForkData = $00;
  ForkResource = $FF;

  { Attribute record types. }
  AttributeInlineData = $10;
  AttributeForkData = $20;
  AttributeExtents = $30;

  { BSD owner flags. }
  OwnerFlagImmutable = $02;
  OwnerFlagAppend = $04;
  OwnerFlagCompressed = $20;

  { File types and creators of the special files. }
  TypeHardLink = $686C6E6B; { 'hlnk' }
  CreatorHardLink = $6866732B; { 'hfs+' }
  TypeDirectoryAlias = $66647270; { 'fdrp' }
  CreatorDirectoryAlias = $4D414353; { 'MACS' }
  TypeSymbolicLink = $736C6E6B; { 'slnk' }
  CreatorSymbolicLink = $72686170; { 'rhap' }

  { Unix file types in TBsdInfo.FileMode. }
  ModeTypeMask = $F000;
  ModeTypeFifo = $1000;
  ModeTypeCharacter = $2000;
  ModeTypeDirectory = $4000;
  ModeTypeBlock = $6000;
  ModeTypeFile = $8000;
  ModeTypeSymbolicLink = $A000;
  ModeTypeSocket = $C000;

  { Seconds from 1904-01-01 (HFS+ dates) to 1970-01-01. }
  MacEpochOffset = 2082844800;

  MaximumExtentsPerRecord = 8;
  MaximumCatalogKeyLength = 516;
  ExtentKeyLength = 10;
  MaximumAttributeKeyLength = 266;
  MaximumAttributeNameUnits = 127;

  { The journal (TN1150 "Journal"). }
  JournalInFileSystem = $00000001;
  JournalOnOtherDevice = $00000002;
  JournalNeedsInitialization = $00000004;
  JournalHeaderMagic = $4A4E4C78;
  JournalEndianMagic = $12345678;

type
  TExtentDescriptor = packed record
    StartBlock: LongWord;
    BlockCount: LongWord;
  end;
  TExtentRecord = packed array[0..MaximumExtentsPerRecord - 1] of TExtentDescriptor;
  PExtentRecord = ^TExtentRecord;

  TForkData = packed record
    LogicalSize: QWord;
    ClumpSize: LongWord;
    TotalBlocks: LongWord;
    Extents: TExtentRecord;
  end;
  PForkData = ^TForkData;

  TVolumeHeader = packed record
    Signature: Word;
    Version: Word;
    Attributes: LongWord;
    LastMountedVersion: LongWord;
    JournalInfoBlock: LongWord;
    CreateDate: LongWord;
    ModifyDate: LongWord;
    BackupDate: LongWord;
    CheckedDate: LongWord;
    FileCount: LongWord;
    FolderCount: LongWord;
    BlockSize: LongWord;
    TotalBlocks: LongWord;
    FreeBlocks: LongWord;
    NextAllocation: LongWord;
    ResourceClumpSize: LongWord;
    DataClumpSize: LongWord;
    NextCatalogId: LongWord;
    WriteCount: LongWord;
    EncodingsBitmap: QWord;
    FinderInfo: packed array[0..7] of LongWord;
    AllocationFile: TForkData;
    ExtentsFile: TForkData;
    CatalogFile: TForkData;
    AttributesFile: TForkData;
    StartupFile: TForkData;
  end;
  PVolumeHeader = ^TVolumeHeader;

  { The master directory block of an HFS volume wrapping an HFS+ one
    (the fields needed to find it). }
  TWrapperBlock = packed record
    Signature: Word;
    Reserved1: packed array[0..17] of Byte;
    AllocationBlockSize: LongWord; { $14 }
    Reserved2: packed array[0..3] of Byte;
    FirstAllocationBlock: Word; { $1C, in 512-byte sectors }
    Reserved3: packed array[0..93] of Byte;
    EmbeddedSignature: Word; { $7C }
    EmbeddedStartBlock: Word; { $7E }
    EmbeddedBlockCount: Word; { $80 }
  end;
  PWrapperBlock = ^TWrapperBlock;

  TNodeDescriptor = packed record
    ForwardLink: LongWord;
    BackwardLink: LongWord;
    Kind: ShortInt;
    Height: Byte;
    RecordCount: Word;
    Reserved: Word;
  end;
  PNodeDescriptor = ^TNodeDescriptor;

  THeaderRecord = packed record
    TreeDepth: Word;
    RootNode: LongWord;
    LeafRecords: LongWord;
    FirstLeafNode: LongWord;
    LastLeafNode: LongWord;
    NodeSize: Word;
    MaximumKeyLength: Word;
    TotalNodes: LongWord;
    FreeNodes: LongWord;
    Reserved1: Word;
    ClumpSize: LongWord;
    TreeType: Byte;
    KeyCompareType: Byte;
    Attributes: LongWord;
    Reserved3: packed array[0..15] of LongWord;
  end;
  PHeaderRecord = ^THeaderRecord;

  TBsdInfo = packed record
    OwnerId: LongWord;
    GroupId: LongWord;
    AdminFlags: Byte;
    OwnerFlags: Byte;
    FileMode: Word;
    { The link's inode number (hard links), the inode's link count, or
      the device of a device file. }
    Special: LongWord;
  end;

  TFinderFileInfo = packed record
    FileType: LongWord;
    FileCreator: LongWord;
    FinderFlags: Word;
    Location: LongWord;
    Reserved: Word;
  end;

  TCatalogFolder = packed record
    RecordType: SmallInt;
    Flags: Word;
    Valence: LongWord;
    FolderId: LongWord;
    CreateDate: LongWord;
    ContentModifyDate: LongWord;
    AttributeModifyDate: LongWord;
    AccessDate: LongWord;
    BackupDate: LongWord;
    Permissions: TBsdInfo;
    UserInfo: packed array[0..15] of Byte;
    FinderInfo: packed array[0..15] of Byte;
    TextEncoding: LongWord;
    FolderCount: LongWord;
  end;
  PCatalogFolder = ^TCatalogFolder;

  TCatalogFile = packed record
    RecordType: SmallInt;
    Flags: Word;
    { Hard link inodes: the ID of the newest link (the chain's first). }
    FirstLinkId: LongWord;
    FileId: LongWord;
    CreateDate: LongWord;
    ContentModifyDate: LongWord;
    AttributeModifyDate: LongWord;
    AccessDate: LongWord;
    BackupDate: LongWord;
    Permissions: TBsdInfo;
    UserInfo: TFinderFileInfo;
    FinderInfo: packed array[0..15] of Byte;
    TextEncoding: LongWord;
    Reserved2: LongWord;
    DataFork: TForkData;
    ResourceFork: TForkData;
  end;
  PCatalogFile = ^TCatalogFile;

  { The fixed part of a thread record; the name follows (a length and
    UTF-16 units). }
  TCatalogThread = packed record
    RecordType: SmallInt;
    Reserved: SmallInt;
    ParentId: LongWord;
    NameLength: Word;
  end;
  PCatalogThread = ^TCatalogThread;

  TCatalogKey = packed record
    KeyLength: Word;
    ParentId: LongWord;
    NameLength: Word;
    Name: packed array[0..254] of Word;
  end;
  PCatalogKey = ^TCatalogKey;

  TExtentKey = packed record
    KeyLength: Word;
    ForkType: Byte;
    Pad: Byte;
    FileId: LongWord;
    StartBlock: LongWord;
  end;
  PExtentKey = ^TExtentKey;

  TAttributeKey = packed record
    KeyLength: Word;
    Pad: Word;
    FileId: LongWord;
    StartBlock: LongWord;
    NameLength: Word;
    Name: packed array[0..MaximumAttributeNameUnits - 1] of Word;
  end;
  PAttributeKey = ^TAttributeKey;

  TAttributeInline = packed record
    RecordType: LongWord;
    Reserved: packed array[0..1] of LongWord;
    DataSize: LongWord;
  end;
  PAttributeInline = ^TAttributeInline;

  TAttributeFork = packed record
    RecordType: LongWord;
    Reserved: LongWord;
    Fork: TForkData;
  end;
  PAttributeFork = ^TAttributeFork;

  TAttributeExtents = packed record
    RecordType: LongWord;
    Reserved: LongWord;
    Extents: TExtentRecord;
  end;
  PAttributeExtents = ^TAttributeExtents;

  TJournalInfoBlock = packed record
    Flags: LongWord;
    DeviceSignature: packed array[0..7] of LongWord;
    Offset: QWord;
    Size: QWord;
    Reserved: packed array[0..31] of LongWord;
  end;
  PJournalInfoBlock = ^TJournalInfoBlock;

  TJournalHeader = packed record
    Magic: LongWord;
    Endian: LongWord;
    Start: QWord;
    Finish: QWord;
    Size: QWord;
    BlockListHeaderSize: LongWord;
    Checksum: LongWord;
    HeaderSize: LongWord;
  end;
  PJournalHeader = ^TJournalHeader;

  TJournalBlockInfo = packed record
    BlockNumber: QWord;
    ByteCount: LongWord;
    Next: LongWord;
  end;
  PJournalBlockInfo = ^TJournalBlockInfo;

  TBlockListHeader = packed record
    MaximumBlocks: Word;
    BlockCount: Word;
    BytesUsed: LongWord;
    Checksum: LongWord;
    Pad: LongWord;
    { BlockInfo[0].Next is not zero when the transaction goes on in the
      next block list; BlockInfo[1..BlockCount - 1] are the blocks. }
    BlockInfo: packed array[0..0] of TJournalBlockInfo;
  end;
  PBlockListHeader = ^TBlockListHeader;

const
  JournalHeaderChecksumSize = SizeOf(TJournalHeader);
  BlockListHeaderChecksumSize = 32;

function BigEndian16(Value: Word): Word; inline;
function BigEndian32(Value: LongWord): LongWord; inline;
function BigEndian64(Value: QWord): QWord; inline;

{ Reads and writes big-endian values at P. }
function ReadBigEndian16(P: PByte): Word; inline;
function ReadBigEndian32(P: PByte): LongWord; inline;
procedure WriteBigEndian16(P: PByte; Value: Word); inline;
procedure WriteBigEndian32(P: PByte; Value: LongWord); inline;

{ HFS+ dates (seconds since 1904, GMT) and Unix seconds. }
function MacDateToUnix(Date: LongWord): Int64; inline;
function UnixToMacDate(Seconds: Int64): LongWord;

{ The journal's checksum of Length bytes (TN1150 calc_checksum). }
function JournalChecksum(Data: PByte; Length: LongWord): LongWord;

implementation

function BigEndian16(Value: Word): Word; inline;
begin
  Result := Word(((Value and $FF) shl 8) or (Value shr 8));
end;

function BigEndian32(Value: LongWord): LongWord; inline;
begin
  Result := (Value shr 24) or ((Value shr 8) and $FF00) or ((Value and $FF00) shl 8) or ((Value and $FF) shl 24);
end;

function BigEndian64(Value: QWord): QWord; inline;
begin
  Result := (QWord(BigEndian32(LongWord(Value))) shl 32) or BigEndian32(LongWord(Value shr 32));
end;

function ReadBigEndian16(P: PByte): Word; inline;
begin
  Result := (Word(P[0]) shl 8) or P[1];
end;

function ReadBigEndian32(P: PByte): LongWord; inline;
begin
  Result := (LongWord(P[0]) shl 24) or (LongWord(P[1]) shl 16) or (LongWord(P[2]) shl 8) or P[3];
end;

procedure WriteBigEndian16(P: PByte; Value: Word); inline;
begin
  P[0] := Byte(Value shr 8);
  P[1] := Byte(Value and $FF);
end;

procedure WriteBigEndian32(P: PByte; Value: LongWord); inline;
begin
  P[0] := Byte(Value shr 24);
  P[1] := Byte((Value shr 16) and $FF);
  P[2] := Byte((Value shr 8) and $FF);
  P[3] := Byte(Value and $FF);
end;

function MacDateToUnix(Date: LongWord): Int64; inline;
begin
  Result := Int64(Date) - MacEpochOffset;
end;

function UnixToMacDate(Seconds: Int64): LongWord;
begin
  if Seconds + MacEpochOffset < 0 then
    Result := 0
  else if Seconds + MacEpochOffset > High(LongWord) then
    Result := High(LongWord)
  else
    Result := LongWord(Seconds + MacEpochOffset);
end;

function JournalChecksum(Data: PByte; Length: LongWord): LongWord;
var
  Index: LongWord;
  Sum: LongWord;
begin
  Sum := 0;
  for Index := 1 to Length do
    Sum := (Sum shl 8) xor (Sum + Data[Index - 1]);
  Result := not Sum;
end;

end.
