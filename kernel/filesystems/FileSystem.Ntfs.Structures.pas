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
  On-disk structures of NTFS (version 3.1, as Windows XP and later write
  it). Every field is little endian.

  Everything on the volume is a file, described by a record in the
  master file table ($MFT, itself the file of record 0). A record holds
  attributes, each either resident (its value inside the record) or
  non-resident (its value in clusters, described by a run list). A file
  whose attributes do not fit in one record has an $ATTRIBUTE_LIST
  naming the extension records that hold the rest.

  Records and index blocks are protected by update sequence arrays: the
  last two bytes of every 512-byte stride are replaced on disk by a
  sequence number, and the original bytes kept in the array
  (FileSystem.Ntfs.Records).

  Field layouts follow the ntfs-3g project's layout.h, whose names are
  the format's own.
}
unit FileSystem.Ntfs.Structures;

{$mode objfpc}

interface

const
  NtfsOemIdentifier = 'NTFS    ';
  BootSignature = $AA55;
  { The stride of update sequence arrays, whatever the sector size. }
  UpdateSequenceStride = 512;

  RecordMagicFile = $454C4946;    { 'FILE' }
  RecordMagicIndex = $58444E49;   { 'INDX' }
  RecordMagicBad = $44414142;     { 'BAAD' }
  RecordMagicRestart = $52545352; { 'RSTR' }
  RecordMagicCheckDisk = $444B4843; { 'CHKD' }
  RecordMagicLog = $44524352;     { 'RCRD' }

  { System files (record numbers). }
  RecordMft = 0;
  RecordMftMirror = 1;
  RecordLogFile = 2;
  RecordVolume = 3;
  RecordAttributeDefinitions = 4;
  RecordRoot = 5;
  RecordBitmap = 6;
  RecordBoot = 7;
  RecordBadClusters = 8;
  RecordSecure = 9;
  RecordUpcase = 10;
  RecordExtend = 11;
  { Records below this are the format's own and never shown. }
  FirstUserRecord = 16;
  { Where new records are looked for first (records 16 to 23 are kept
    for the MFT's own extension records; ntfs-3g starts at 64 too). }
  FirstAllocatedRecord = 64;

  { A file reference: the record number in the low 48 bits and the
    record's sequence number in the high 16. }
  ReferenceRecordMask = $0000FFFFFFFFFFFF;

  { TFileRecordHeader.Flags }
  RecordFlagInUse = $0001;
  RecordFlagDirectory = $0002;
  RecordFlagIsExtendFile = $0004;
  RecordFlagViewIndex = $0008;

  { Attribute types. }
  AttributeStandardInformation = $10;
  AttributeAttributeList = $20;
  AttributeFileName = $30;
  AttributeObjectId = $40;
  AttributeSecurityDescriptor = $50;
  AttributeVolumeName = $60;
  AttributeVolumeInformation = $70;
  AttributeData = $80;
  AttributeIndexRoot = $90;
  AttributeIndexAllocation = $A0;
  AttributeBitmap = $B0;
  AttributeReparsePoint = $C0;
  AttributeExtendedAttributeInformation = $D0;
  AttributeExtendedAttribute = $E0;
  AttributeLoggedUtilityStream = $100;
  AttributeEnd = $FFFFFFFF;

  { TAttributeHeader.Flags }
  AttributeFlagCompressionMask = $00FF;
  AttributeFlagEncrypted = $4000;
  AttributeFlagSparse = $8000;

  { Resident attribute flags. }
  ResidentFlagIndexed = $01;

  { File attributes ($STANDARD_INFORMATION, $FILE_NAME). }
  FileAttributeReadOnly = $00000001;
  FileAttributeHidden = $00000002;
  FileAttributeSystem = $00000004;
  FileAttributeDirectoryLegacy = $00000010;
  FileAttributeArchive = $00000020;
  FileAttributeNormal = $00000080;
  FileAttributeSparse = $00000200;
  FileAttributeReparsePoint = $00000400;
  FileAttributeCompressed = $00000800;
  FileAttributeOffline = $00001000;
  FileAttributeEncrypted = $00004000;
  { In $FILE_NAME (and index entries): the file has a $I30 index, i.e.
    is a directory. }
  FileAttributeHasFileNameIndex = $10000000;
  FileAttributeHasViewIndex = $20000000;

  { $FILE_NAME name spaces. }
  NameSpacePosix = 0;
  NameSpaceWin32 = 1;
  NameSpaceDos = 2;
  NameSpaceWin32AndDos = 3;

  MaximumNameCharacters = 255;

  { Index roots and blocks. }
  CollationBinary = 0;
  CollationFileName = 1;
  IndexHeaderFlagHasChildren = $01;
  IndexEntryFlagHasChild = $0001;
  IndexEntryFlagLast = $0002;

  { $VOLUME_INFORMATION flags. }
  VolumeFlagDirty = $0001;
  VolumeFlagResizeLogFile = $0002;
  VolumeFlagUpgradeOnMount = $0004;
  VolumeFlagModifiedByCheckDisk = $8000;

  { Reparse tags. }
  ReparseTagMountPoint = $A0000003;
  ReparseTagSymbolicLink = $A000000C;
  ReparseTagLinuxSymbolicLink = $A000001D;
  { Bit 29 of a tag: the target names something else (a link). }
  ReparseTagIsNameSurrogate = $20000000;
  { Symbolic link flags. }
  SymbolicLinkFlagRelative = $00000001;

  { $LogFile restart areas. }
  RestartAreaFlagVolumeIsClean = $0002;
  LogFileNoClient = $FFFF;

  { The time NTFS counts from (1601-01-01) in its 100 ns units, seen
    from the Unix epoch. }
  NtfsTimeOfUnixEpoch = 116444736000000000;
  NtfsTicksPerSecond = 10000000;

  { The compression unit of compressed attributes, as a power of two
    clusters (the only one Windows writes). }
  StandardCompressionUnitShift = 4;
  LznT1ChunkSize = 4096;

type
  TNtfsBootSector = packed record
    JumpInstruction: array[0..2] of Byte;
    OemIdentifier: array[0..7] of Char;
    BytesPerSector: Word;
    { Above $80: the negative power of two (newer Windows, clusters past
      64 KiB). }
    SectorsPerCluster: Byte;
    ReservedSectors: Word;
    FatCount: Byte;
    RootEntries: Word;
    Sectors: Word;
    MediaDescriptor: Byte;
    SectorsPerFat: Word;
    SectorsPerTrack: Word;
    Heads: Word;
    HiddenSectors: LongWord;
    LargeSectors: LongWord;
    Unused: LongWord;
    TotalSectors: QWord;
    MftCluster: QWord;
    MftMirrorCluster: QWord;
    { Positive: clusters per record; negative: the record is 2^-N bytes. }
    ClustersPerMftRecord: ShortInt;
    Reserved0: array[0..2] of Byte;
    ClustersPerIndexBlock: ShortInt;
    Reserved1: array[0..2] of Byte;
    VolumeSerialNumber: QWord;
    Checksum: LongWord;
    Bootstrap: array[0..425] of Byte;
    EndMarker: Word;
  end;
  PNtfsBootSector = ^TNtfsBootSector;

  { The header of an MFT record ("FILE"). }
  TFileRecordHeader = packed record
    Magic: LongWord;
    UpdateSequenceOffset: Word;
    UpdateSequenceCount: Word;
    LogSequenceNumber: QWord;
    SequenceNumber: Word;
    LinkCount: Word;
    AttributesOffset: Word;
    Flags: Word;
    BytesInUse: LongWord;
    BytesAllocated: LongWord;
    BaseRecord: QWord;
    NextAttributeInstance: Word;
    Reserved: Word;
    RecordNumber: LongWord;
  end;
  PFileRecordHeader = ^TFileRecordHeader;

  { The common start of every attribute record. }
  TAttributeHeader = packed record
    AttributeType: LongWord;
    Length: LongWord;
    NonResident: Byte;
    NameLength: Byte;
    NameOffset: Word;
    Flags: Word;
    Instance: Word;
  end;
  PAttributeHeader = ^TAttributeHeader;

  TResidentAttribute = packed record
    Header: TAttributeHeader;
    ValueLength: LongWord;
    ValueOffset: Word;
    ResidentFlags: Byte;
    Reserved: Byte;
  end;
  PResidentAttribute = ^TResidentAttribute;

  TNonResidentAttribute = packed record
    Header: TAttributeHeader;
    LowestVcn: QWord;
    HighestVcn: QWord;
    MappingPairsOffset: Word;
    CompressionUnit: Byte;
    Reserved: array[0..4] of Byte;
    AllocatedSize: QWord;
    DataSize: QWord;
    InitializedSize: QWord;
    { Only in compressed and sparse attributes (their first extent). }
    CompressedSize: QWord;
  end;
  PNonResidentAttribute = ^TNonResidentAttribute;

  TStandardInformation = packed record
    CreationTime: QWord;
    ModificationTime: QWord;
    RecordChangeTime: QWord;
    AccessTime: QWord;
    FileAttributes: LongWord;
    MaximumVersions: LongWord;
    VersionNumber: LongWord;
    ClassId: LongWord;
    { NTFS 3.0 and later. }
    OwnerId: LongWord;
    SecurityId: LongWord;
    QuotaCharged: QWord;
    UpdateSequenceNumber: QWord;
  end;
  PStandardInformation = ^TStandardInformation;

const
  { The $STANDARD_INFORMATION of NTFS 1.x (no owner, security id, ...). }
  ShortStandardInformationSize = 48;

type
  TFileNameAttribute = packed record
    ParentDirectory: QWord;
    CreationTime: QWord;
    ModificationTime: QWord;
    RecordChangeTime: QWord;
    AccessTime: QWord;
    AllocatedSize: QWord;
    DataSize: QWord;
    FileAttributes: LongWord;
    ReparseTagOrExtendedAttributeSize: LongWord;
    NameLength: Byte;
    NameSpace: Byte;
    Name: array[0..MaximumNameCharacters - 1] of Word;
  end;
  PFileNameAttribute = ^TFileNameAttribute;

const
  FileNameHeaderSize = 66;

type
  TAttributeListEntry = packed record
    AttributeType: LongWord;
    Length: Word;
    NameLength: Byte;
    NameOffset: Byte;
    LowestVcn: QWord;
    Reference: QWord;
    Instance: Word;
  end;
  PAttributeListEntry = ^TAttributeListEntry;

  TIndexHeader = packed record
    EntriesOffset: LongWord;
    IndexLength: LongWord;
    AllocatedSize: LongWord;
    Flags: Byte;
    Reserved: array[0..2] of Byte;
  end;
  PIndexHeader = ^TIndexHeader;

  TIndexRoot = packed record
    IndexedAttributeType: LongWord;
    CollationRule: LongWord;
    IndexBlockSize: LongWord;
    ClustersPerIndexBlock: Byte;
    Reserved: array[0..2] of Byte;
    Index: TIndexHeader;
  end;
  PIndexRoot = ^TIndexRoot;

  { The header of an index block ("INDX") in $INDEX_ALLOCATION. }
  TIndexBlockHeader = packed record
    Magic: LongWord;
    UpdateSequenceOffset: Word;
    UpdateSequenceCount: Word;
    LogSequenceNumber: QWord;
    IndexBlockVcn: QWord;
    Index: TIndexHeader;
  end;
  PIndexBlockHeader = ^TIndexBlockHeader;

  TIndexEntryHeader = packed record
    { The file the entry names (directories); data in view indexes. }
    Reference: QWord;
    Length: Word;
    KeyLength: Word;
    Flags: Word;
    Reserved: Word;
  end;
  PIndexEntryHeader = ^TIndexEntryHeader;

  TVolumeInformation = packed record
    Reserved: QWord;
    MajorVersion: Byte;
    MinorVersion: Byte;
    Flags: Word;
  end;
  PVolumeInformation = ^TVolumeInformation;

  TReparseHeader = packed record
    ReparseTag: LongWord;
    ReparseDataLength: Word;
    Reserved: Word;
  end;
  PReparseHeader = ^TReparseHeader;

  { The data of symbolic links (with Flags) and mount points (without). }
  TLinkReparseData = packed record
    SubstituteNameOffset: Word;
    SubstituteNameLength: Word;
    PrintNameOffset: Word;
    PrintNameLength: Word;
  end;
  PLinkReparseData = ^TLinkReparseData;

  { $LogFile restart pages. }
  TRestartPageHeader = packed record
    Magic: LongWord;
    UpdateSequenceOffset: Word;
    UpdateSequenceCount: Word;
    CheckDiskLogSequenceNumber: QWord;
    SystemPageSize: LongWord;
    LogPageSize: LongWord;
    RestartAreaOffset: Word;
    MinorVersion: SmallInt;
    MajorVersion: SmallInt;
  end;
  PRestartPageHeader = ^TRestartPageHeader;

  TRestartArea = packed record
    CurrentLogSequenceNumber: QWord;
    LogClients: Word;
    ClientFreeList: Word;
    ClientInUseList: Word;
    Flags: Word;
  end;
  PRestartArea = ^TRestartArea;

{ The record number of a file reference. }
function ReferenceRecord(Reference: QWord): QWord;
function ReferenceSequence(Reference: QWord): Word;
function MakeReference(RecordNumber: QWord; Sequence: Word): QWord;

implementation

function ReferenceRecord(Reference: QWord): QWord;
begin
  Result := Reference and ReferenceRecordMask;
end;

function ReferenceSequence(Reference: QWord): Word;
begin
  Result := Word(Reference shr 48);
end;

function MakeReference(RecordNumber: QWord; Sequence: Word): QWord;
begin
  Result := (RecordNumber and ReferenceRecordMask) or (QWord(Sequence) shl 48);
end;

end.
