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
  A mounted NTFS volume: its state, nodes, and the MFT records they are
  made from.

  Records are read and written whole, through the $MFT's run list, with
  their update sequence arrays undone on reading and redone on writing
  (a copy is written, so the caller's buffer stays readable). The first
  records also live in $MFTMirr, which is kept in step.

  Nodes are the record number of their file (NodeNumber); the root is
  record 5. A file's unnamed $DATA attribute is described once, when the
  node is made (TNtfsStream, FileSystem.Ntfs.Streams), and kept up to
  date by the writes; a directory's index is read afresh each time.
}
unit FileSystem.Ntfs.Volume;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.RunLists;

type
  { One attribute's value: where it is and how big. Name points at a
    constant (the attribute's name is never kept). }
  TNtfsStream = record
    AttributeType: LongWord;
    Name: PWord;
    NameLength: Byte;
    IsResident: Boolean;
    { A copy of a resident value (DataSize bytes). }
    ResidentValue: PByte;
    Flags: Word;
    { Clusters per compression unit as a power of two (0: none). }
    CompressionUnitShift: Byte;
    AllocatedSize: QWord;
    DataSize: QWord;
    InitializedSize: QWord;
    CompressedSize: QWord;
    Runs: TNtfsRunList;
    { The record holding the attribute, when one record holds all of it
      (ExtentCount = 1); several extents cannot be written yet. }
    HomeRecord: QWord;
    ExtentCount: LongWord;
  end;
  PNtfsStream = ^TNtfsStream;

  PNtfsVolume = ^TNtfsVolume;
  TNtfsVolume = record
    BytesPerSector: LongWord;
    BytesPerCluster: LongWord;
    ClusterShift: Byte;
    ClusterCount: QWord;
    MftRecordSize: LongWord;
    DefaultIndexBlockSize: LongWord;
    MftCluster: QWord;
    MftMirrorCluster: QWord;
    { Records kept in $MFTMirr too (normally 4). }
    MirroredRecords: LongWord;
    SerialNumber: QWord;
    MajorVersion: Byte;
    MinorVersion: Byte;
    VolumeFlags: Word;
    { $MFT's $DATA and $BITMAP, $Bitmap's $DATA. }
    Mft: TNtfsStream;
    MftBitmap: TNtfsStream;
    ClusterBitmap: TNtfsStream;
    { $UpCase: the upper case form of every UTF-16 unit. }
    Upcase: PWord;
    UpcaseLength: LongWord;
    { Why the volume may not be written (0 if it may): see
      FileSystem.Ntfs.Journal. }
    WriteRefusal: LongWord;
    { Writing: the volume is marked dirty on disk, $LogFile was emptied. }
    IsMarkedDirty: Boolean;
    LogFileIsEmpty: Boolean;
    FreeClusters: QWord;
    FreeClustersCounted: Boolean;
    NextClusterHint: QWord;
    NextRecordHint: QWord;
    { The security identifier ($Secure) new files get: the root's. }
    DefaultSecurityId: LongWord;
  end;

  PNtfsNode = ^TNtfsNode;
  TNtfsNode = record
    Common: TNode;
    RecordNumber: QWord;
    SequenceNumber: Word;
    { From $STANDARD_INFORMATION. }
    FileAttributes: LongWord;
    IsDirectory: Boolean;
    ReparseTag: LongWord;
    { The unnamed $DATA (files). }
    Data: TNtfsStream;
    HasData: Boolean;
    { The last compression unit decompressed (compressed files), and
      its first VCN (-1: none yet). }
    UnitCache: PByte;
    UnitCacheVcn: Int64;
    { Removed while open: no name, no index entry; its record goes
      when the node is let go (FinishRemoval). }
    IsDetached: Boolean;
    { Directories: the index as read last (a PIndexReader of
      FileSystem.Ntfs.Indexes), dropped by every change of it. }
    IndexCache: Pointer;
  end;

function NtfsVolumeOf(Node: PNode): PNtfsVolume; inline;
function NtfsDataOf(Volume: PVolume): PNtfsVolume; inline;

{ --- Update sequence arrays ----------------------------------------- }

{ Undoes the update sequence array of a record or index block in place;
  False if a stride does not end in the sequence number (torn write). }
function RemoveFixups(Buffer: PByte; Size: LongWord): Boolean;
{ Redoes it (a new sequence number) before writing. }
function ApplyFixups(Buffer: PByte; Size: LongWord): Boolean;

{ --- Records --------------------------------------------------------- }

{ Reads record RecordNumber whole (MftRecordSize bytes, fixups undone).
  StatusCorrupted if it is not a valid record; an unused record is
  valid (check RecordFlagInUse). }
function ReadMftRecord(Volume: PVolume; RecordNumber: QWord; Buffer: PByte): TFileSystemStatus;
{ Writes it (and its copy in $MFTMirr for the first records). }
function WriteMftRecord(Volume: PVolume; RecordNumber: QWord; Buffer: PByte): TFileSystemStatus;
{ A record buffer from the heap, or nil. }
function AllocateRecordBuffer(Volume: PVolume): PByte;
{ How many records the $MFT holds. }
function MftRecordCount(Volume: PVolume): QWord;

{ Checks the header of a record read from disk. }
function RecordIsSound(Volume: PVolume; Buffer: PByte): Boolean;

{ The first attribute of a record, and the next one; nil at the end or
  at a malformed attribute (Corrupt is then set). }
function FirstAttribute(Buffer: PByte; out Corrupt: Boolean): PAttributeHeader;
function NextAttribute(Buffer: PByte; Attribute: PAttributeHeader; out Corrupt: Boolean): PAttributeHeader;
{ The attribute Type named Name in the record (not following attribute
  lists), or nil. }
function FindRecordAttribute(Buffer: PByte; AttributeType: LongWord; Name: PWord; NameLength: Byte): PAttributeHeader;
{ The value of a resident attribute and its length; nil if it does not
  lie within the attribute. }
function ResidentValue(Attribute: PAttributeHeader; out ValueLength: LongWord): PByte;
{ The attribute's name. }
function AttributeName(Attribute: PAttributeHeader): PWord;
function NamesAreEqual(First: PWord; FirstLength: LongWord; Second: PWord; SecondLength: LongWord): Boolean;

{ --- Clusters -------------------------------------------------------- }

function ClusterOffset(Ntfs: PNtfsVolume; Cluster: QWord): QWord; inline;

{ --- Times ----------------------------------------------------------- }

{ NTFS times (100 ns units since 1601) as Unix seconds and nanoseconds,
  and back. }
procedure NtfsTimeToUnix(Time: QWord; out Seconds: Int64; out Nanoseconds: LongWord);
function UnixToNtfsTime(Seconds: Int64; Nanoseconds: LongWord): QWord;
{ The wall clock now, as an NTFS time. }
function CurrentNtfsTime: QWord;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.WallClock;

function NtfsVolumeOf(Node: PNode): PNtfsVolume; inline;
begin
  Result := PNtfsVolume(Node^.Volume^.DriverData);
end;

function NtfsDataOf(Volume: PVolume): PNtfsVolume; inline;
begin
  Result := PNtfsVolume(Volume^.DriverData);
end;

function ClusterOffset(Ntfs: PNtfsVolume; Cluster: QWord): QWord; inline;
begin
  Result := Cluster shl Ntfs^.ClusterShift;
end;

{ --- Update sequence arrays ----------------------------------------- }

{ The array's place and length, checked against the buffer. }
function SequenceArray(Buffer: PByte; Size: LongWord; out Sequence: PWord; out StrideCount: LongWord): Boolean;
var
  Offset: LongWord;
  Count: LongWord;
begin
  Sequence := nil;
  StrideCount := 0;
  Offset := PWord(@Buffer[4])^;
  Count := PWord(@Buffer[6])^;
  if (Size < UpdateSequenceStride) or ((Size mod UpdateSequenceStride) <> 0) or (Count = 0) or
     (Count - 1 <> Size div UpdateSequenceStride) or ((Offset and 1) <> 0) or
     (Offset + Count * 2 > UpdateSequenceStride - 2) then
    Exit(False);
  Sequence := PWord(@Buffer[Offset]);
  StrideCount := Count - 1;
  Result := True;
end;

function RemoveFixups(Buffer: PByte; Size: LongWord): Boolean;
var
  Sequence: PWord;
  StrideCount: LongWord;
  Stride: LongWord;
  StrideEnd: PWord;
begin
  if not SequenceArray(Buffer, Size, Sequence, StrideCount) then
    Exit(False);
  Stride := 0;
  while Stride < StrideCount do
  begin
    StrideEnd := PWord(@Buffer[(Stride + 1) * UpdateSequenceStride - 2]);
    if StrideEnd^ <> Sequence[0] then
      Exit(False);
    StrideEnd^ := Sequence[Stride + 1];
    Inc(Stride);
  end;
  Result := True;
end;

function ApplyFixups(Buffer: PByte; Size: LongWord): Boolean;
var
  Sequence: PWord;
  StrideCount: LongWord;
  Stride: LongWord;
  StrideEnd: PWord;
  Number: Word;
begin
  if not SequenceArray(Buffer, Size, Sequence, StrideCount) then
    Exit(False);
  { 0 and $FFFF are never used (as ntfs-3g does). }
  Number := Sequence[0] + 1;
  if (Number = 0) or (Number = $FFFF) then
    Number := 1;
  Sequence[0] := Number;
  Stride := 0;
  while Stride < StrideCount do
  begin
    StrideEnd := PWord(@Buffer[(Stride + 1) * UpdateSequenceStride - 2]);
    Sequence[Stride + 1] := StrideEnd^;
    StrideEnd^ := Number;
    Inc(Stride);
  end;
  Result := True;
end;

{ --- Records --------------------------------------------------------- }

function AllocateRecordBuffer(Volume: PVolume): PByte;
begin
  Result := PByte(AllocateKernelMemory(NtfsDataOf(Volume)^.MftRecordSize));
end;

function MftRecordCount(Volume: PVolume): QWord;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  Result := Ntfs^.Mft.InitializedSize div Ntfs^.MftRecordSize;
end;

{ Reads or writes Length bytes at Offset of the $MFT through its runs
  (records may straddle runs when clusters are smaller than records). }
function TransferMftBytes(Volume: PVolume; Offset: QWord; Length: LongWord; Buffer: PByte;
  Writing: Boolean): Boolean;
var
  Ntfs: PNtfsVolume;
  Vcn: QWord;
  WithinCluster: QWord;
  Lcn: Int64;
  ClustersLeft: QWord;
  Piece: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  while Length > 0 do
  begin
    Vcn := Offset shr Ntfs^.ClusterShift;
    WithinCluster := Offset and (Ntfs^.BytesPerCluster - 1);
    if not MapVcn(Ntfs^.Mft.Runs, Vcn, Lcn, ClustersLeft) or (Lcn = NoCluster) then
      Exit(False);
    Piece := (ClustersLeft shl Ntfs^.ClusterShift) - WithinCluster;
    if Piece > Length then
      Piece := Length;
    if Writing then
    begin
      if not VolumeWrite(Volume, ClusterOffset(Ntfs, QWord(Lcn)) + WithinCluster, Piece, Buffer) then
        Exit(False);
    end
    else if not VolumeRead(Volume, ClusterOffset(Ntfs, QWord(Lcn)) + WithinCluster, Piece, Buffer) then
      Exit(False);
    Buffer := Buffer + Piece;
    Offset := Offset + Piece;
    Length := Length - LongWord(Piece);
  end;
  Result := True;
end;

function RecordIsSound(Volume: PVolume; Buffer: PByte): Boolean;
var
  Header: PFileRecordHeader;
  Size: LongWord;
begin
  Header := PFileRecordHeader(Buffer);
  Size := NtfsDataOf(Volume)^.MftRecordSize;
  Result := (Header^.Magic = RecordMagicFile) and (Header^.BytesAllocated = Size) and
    (Header^.BytesInUse <= Size) and (Header^.BytesInUse >= SizeOf(TFileRecordHeader)) and
    (Header^.AttributesOffset >= SizeOf(TFileRecordHeader)) and
    (LongWord(Header^.AttributesOffset) + 8 <= Header^.BytesInUse) and ((Header^.AttributesOffset and 7) = 0);
end;

function ReadMftRecord(Volume: PVolume; RecordNumber: QWord; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  if RecordNumber >= MftRecordCount(Volume) then
    Exit(StatusCorrupted);
  if not TransferMftBytes(Volume, RecordNumber * Ntfs^.MftRecordSize, Ntfs^.MftRecordSize, Buffer, False) then
    Exit(StatusIoError);
  if (PFileRecordHeader(Buffer)^.Magic <> RecordMagicFile) or
     not RemoveFixups(Buffer, Ntfs^.MftRecordSize) or not RecordIsSound(Volume, Buffer) then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
end;

function WriteMftRecord(Volume: PVolume; RecordNumber: QWord; Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Copy: PByte;
  MirrorOffset: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  if RecordNumber >= MftRecordCount(Volume) then
    Exit(StatusCorrupted);
  Copy := AllocateRecordBuffer(Volume);
  if Copy = nil then
    Exit(StatusOutOfMemory);
  CopyMemory(Copy, Buffer, Ntfs^.MftRecordSize);
  PFileRecordHeader(Copy)^.RecordNumber := LongWord(RecordNumber);
  { The caller's buffer keeps the new sequence number too, so writing it
    again later does not reuse it. }
  if not ApplyFixups(Copy, Ntfs^.MftRecordSize) then
  begin
    FreeKernelMemory(Copy);
    Exit(StatusCorrupted);
  end;
  PWord(@Buffer[PFileRecordHeader(Buffer)^.UpdateSequenceOffset])^ :=
    PWord(@Copy[PFileRecordHeader(Copy)^.UpdateSequenceOffset])^;
  Result := StatusSuccess;
  if not TransferMftBytes(Volume, RecordNumber * Ntfs^.MftRecordSize, Ntfs^.MftRecordSize, Copy, True) then
    Result := StatusIoError
  else if RecordNumber < Ntfs^.MirroredRecords then
  begin
    MirrorOffset := ClusterOffset(Ntfs, Ntfs^.MftMirrorCluster) + RecordNumber * Ntfs^.MftRecordSize;
    if not VolumeWrite(Volume, MirrorOffset, Ntfs^.MftRecordSize, Copy) then
      Result := StatusIoError;
  end;
  FreeKernelMemory(Copy);
end;

{ --- Attributes in a record ----------------------------------------- }

function AttributeAt(Buffer: PByte; Offset: LongWord; out Corrupt: Boolean): PAttributeHeader;
var
  Header: PFileRecordHeader;
  Attribute: PAttributeHeader;
begin
  Result := nil;
  Corrupt := False;
  Header := PFileRecordHeader(Buffer);
  if Offset + 4 > Header^.BytesInUse then
  begin
    Corrupt := True;
    Exit;
  end;
  Attribute := PAttributeHeader(@Buffer[Offset]);
  if Attribute^.AttributeType = AttributeEnd then
    Exit;
  if (Offset + SizeOf(TAttributeHeader) > Header^.BytesInUse) or (Attribute^.Length < SizeOf(TResidentAttribute)) or
     ((Attribute^.Length and 7) <> 0) or (QWord(Offset) + Attribute^.Length > Header^.BytesInUse) or
     (LongWord(Attribute^.NameOffset) + LongWord(Attribute^.NameLength) * 2 > Attribute^.Length) or
     ((Attribute^.NonResident <> 0) and (Attribute^.Length < SizeOf(TNonResidentAttribute) - 8)) then
  begin
    Corrupt := True;
    Exit;
  end;
  Result := Attribute;
end;

function FirstAttribute(Buffer: PByte; out Corrupt: Boolean): PAttributeHeader;
begin
  Result := AttributeAt(Buffer, PFileRecordHeader(Buffer)^.AttributesOffset, Corrupt);
end;

function NextAttribute(Buffer: PByte; Attribute: PAttributeHeader; out Corrupt: Boolean): PAttributeHeader;
begin
  Result := AttributeAt(Buffer, LongWord(PByte(Attribute) - Buffer) + Attribute^.Length, Corrupt);
end;

function AttributeName(Attribute: PAttributeHeader): PWord;
begin
  Result := PWord(PByte(Attribute) + Attribute^.NameOffset);
end;

function NamesAreEqual(First: PWord; FirstLength: LongWord; Second: PWord; SecondLength: LongWord): Boolean;
var
  Index: LongWord;
begin
  if FirstLength <> SecondLength then
    Exit(False);
  Index := 0;
  while Index < FirstLength do
  begin
    if First[Index] <> Second[Index] then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

function FindRecordAttribute(Buffer: PByte; AttributeType: LongWord; Name: PWord; NameLength: Byte): PAttributeHeader;
var
  Corrupt: Boolean;
begin
  Result := FirstAttribute(Buffer, Corrupt);
  while Result <> nil do
  begin
    if (Result^.AttributeType = AttributeType) and
       NamesAreEqual(AttributeName(Result), Result^.NameLength, Name, NameLength) then
      Exit;
    Result := NextAttribute(Buffer, Result, Corrupt);
  end;
end;

function ResidentValue(Attribute: PAttributeHeader; out ValueLength: LongWord): PByte;
var
  Resident: PResidentAttribute;
begin
  Result := nil;
  ValueLength := 0;
  if Attribute^.NonResident <> 0 then
    Exit;
  Resident := PResidentAttribute(Attribute);
  if QWord(Resident^.ValueOffset) + Resident^.ValueLength > Attribute^.Length then
    Exit;
  ValueLength := Resident^.ValueLength;
  Result := PByte(Attribute) + Resident^.ValueOffset;
end;

{ --- Times ----------------------------------------------------------- }

procedure NtfsTimeToUnix(Time: QWord; out Seconds: Int64; out Nanoseconds: LongWord);
var
  Ticks: Int64;
begin
  if Time > QWord(High(Int64)) then
    Time := QWord(High(Int64));
  Ticks := Int64(Time) - NtfsTimeOfUnixEpoch;
  Seconds := Ticks div NtfsTicksPerSecond;
  if Ticks mod NtfsTicksPerSecond < 0 then
    Dec(Seconds);
  Nanoseconds := LongWord((Ticks - Seconds * NtfsTicksPerSecond) * 100);
end;

function UnixToNtfsTime(Seconds: Int64; Nanoseconds: LongWord): QWord;
var
  Ticks: Int64;
begin
  Ticks := Seconds * NtfsTicksPerSecond + Int64(Nanoseconds mod 1000000000) div 100 + NtfsTimeOfUnixEpoch;
  if Ticks < 0 then
    Ticks := 0;
  Result := QWord(Ticks);
end;

function CurrentNtfsTime: QWord;
var
  Now: Int64;
begin
  Now := WallClockNanoseconds;
  Result := UnixToNtfsTime(Now div 1000000000, LongWord(Now mod 1000000000));
end;

end.
