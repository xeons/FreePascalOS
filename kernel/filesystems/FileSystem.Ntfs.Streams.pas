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
  Attribute values (streams) of NTFS files: finding every extent of an
  attribute, through the file's $ATTRIBUTE_LIST when it has one, and
  reading the value - resident, in runs, with holes (sparse files),
  past the initialized size (zeros) or compressed (LZNT1, one unit at a
  time, the last unit kept for the next read).

  Encrypted values (EFS) are not readable here: reading them fails with
  StatusAccessDenied instead of handing out ciphertext.
}
unit FileSystem.Ntfs.Streams;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Volume;

const
  { The most bytes of a resident value or an attribute list kept in
    memory. }
  MaximumAttributeListBytes = 256 * 1024;

var
  { The names of $I30 indexes. }
  IndexName: array[0..3] of Word = (Ord('$'), Ord('I'), Ord('3'), Ord('0'));

procedure InitializeStream(out Stream: TNtfsStream; AttributeType: LongWord; Name: PWord; NameLength: Byte);
procedure FreeStream(var Stream: TNtfsStream);

{ Describes attribute (Type, Name) of the file whose base record is
  BaseRecord (its contents in BaseBuffer). StatusNotFound if the file
  has no such attribute. }
function LoadStream(Volume: PVolume; BaseRecord: QWord; BaseBuffer: PByte; AttributeType: LongWord;
  Name: PWord; NameLength: Byte; out Stream: TNtfsStream): TFileSystemStatus;

{ Takes the attribute record of an attribute's first extent (or of a
  resident attribute) into Stream, which must be fresh. }
function TakeFirstExtent(Volume: PVolume; var Stream: TNtfsStream; Attribute: PAttributeHeader): TFileSystemStatus;

{ Reads the attribute list of a record (nil without one): a heap copy
  of its value, Length bytes. }
function LoadAttributeList(Volume: PVolume; BaseBuffer: PByte; out List: PByte; out Length: LongWord): TFileSystemStatus;

{ Reads ByteCount bytes at Offset (clipped to the value's size; BytesRead
  says how many). UnitCache and UnitCacheVcn keep the last decompressed
  unit of a compressed value (UnitCache nil: none kept, allocated here
  when needed). }
function ReadStream(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; ByteCount: QWord; Buffer: PByte;
  out BytesRead: QWord; var UnitCache: PByte; var UnitCacheVcn: Int64): TFileSystemStatus;
{ The same without keeping a decompressed unit. }
function ReadStreamSimply(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; ByteCount: QWord;
  Buffer: PByte): TFileSystemStatus;

function StreamIsCompressed(constref Stream: TNtfsStream): Boolean;
function StreamIsEncrypted(constref Stream: TNtfsStream): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ntfs.Compression;

procedure InitializeStream(out Stream: TNtfsStream; AttributeType: LongWord; Name: PWord; NameLength: Byte);
begin
  ZeroMemory(@Stream, SizeOf(Stream));
  Stream.AttributeType := AttributeType;
  Stream.Name := Name;
  Stream.NameLength := NameLength;
  InitializeRunList(Stream.Runs);
end;

procedure FreeStream(var Stream: TNtfsStream);
begin
  FreeKernelMemory(Stream.ResidentValue);
  Stream.ResidentValue := nil;
  FreeRunList(Stream.Runs);
end;

function StreamIsCompressed(constref Stream: TNtfsStream): Boolean;
begin
  Result := not Stream.IsResident and ((Stream.Flags and AttributeFlagCompressionMask) <> 0) and
    (Stream.CompressionUnitShift <> 0);
end;

function StreamIsEncrypted(constref Stream: TNtfsStream): Boolean;
begin
  Result := (Stream.Flags and AttributeFlagEncrypted) <> 0;
end;

{ --- Loading --------------------------------------------------------- }

function TakeResident(Volume: PVolume; var Stream: TNtfsStream; Attribute: PAttributeHeader): TFileSystemStatus;
var
  Value: PByte;
  ValueLength: LongWord;
begin
  Value := ResidentValue(Attribute, ValueLength);
  if Value = nil then
    Exit(StatusCorrupted);
  Stream.IsResident := True;
  Stream.Flags := Attribute^.Flags;
  Stream.DataSize := ValueLength;
  Stream.InitializedSize := ValueLength;
  Stream.AllocatedSize := (ValueLength + 7) and not LongWord(7);
  Stream.ResidentValue := PByte(AllocateKernelMemory(ValueLength + 1));
  if Stream.ResidentValue = nil then
    Exit(StatusOutOfMemory);
  if ValueLength > 0 then
    CopyMemory(Stream.ResidentValue, Value, ValueLength);
  Result := StatusSuccess;
end;

function TakeExtent(Volume: PVolume; var Stream: TNtfsStream; Attribute: PAttributeHeader;
  IsFirst: Boolean): TFileSystemStatus;
var
  NonResident: PNonResidentAttribute;
  Ntfs: PNtfsVolume;
  OutOfMemory: Boolean;
begin
  Ntfs := NtfsDataOf(Volume);
  NonResident := PNonResidentAttribute(Attribute);
  if (NonResident^.MappingPairsOffset > Attribute^.Length) or (NonResident^.MappingPairsOffset < 64) then
    Exit(StatusCorrupted);
  if IsFirst then
  begin
    if NonResident^.LowestVcn <> 0 then
      Exit(StatusCorrupted);
    Stream.Flags := Attribute^.Flags;
    Stream.AllocatedSize := NonResident^.AllocatedSize;
    Stream.DataSize := NonResident^.DataSize;
    Stream.InitializedSize := NonResident^.InitializedSize;
    Stream.CompressionUnitShift := NonResident^.CompressionUnit;
    if ((Attribute^.Flags and (AttributeFlagCompressionMask or AttributeFlagSparse)) <> 0) and
       (NonResident^.MappingPairsOffset >= SizeOf(TNonResidentAttribute)) and
       ((Attribute^.NameLength = 0) or (Attribute^.NameOffset >= SizeOf(TNonResidentAttribute))) then
      Stream.CompressedSize := NonResident^.CompressedSize
    else
      Stream.CompressedSize := Stream.AllocatedSize;
    if (Stream.DataSize > Stream.AllocatedSize) or (Stream.InitializedSize > Stream.DataSize) or
       ((Stream.AllocatedSize and (Ntfs^.BytesPerCluster - 1)) <> 0) or (Stream.CompressionUnitShift > 16) then
      Exit(StatusCorrupted);
  end;
  if not DecodeMappingPairs(Stream.Runs, PByte(Attribute) + NonResident^.MappingPairsOffset,
    Attribute^.Length - NonResident^.MappingPairsOffset, NonResident^.LowestVcn, NonResident^.HighestVcn,
    OutOfMemory) then
  begin
    if OutOfMemory then
      Exit(StatusOutOfMemory);
    Exit(StatusCorrupted);
  end;
  Result := StatusSuccess;
end;

function TakeFirstExtent(Volume: PVolume; var Stream: TNtfsStream; Attribute: PAttributeHeader): TFileSystemStatus;
begin
  if Attribute^.NonResident = 0 then
    Result := TakeResident(Volume, Stream, Attribute)
  else
    Result := TakeExtent(Volume, Stream, Attribute, True);
  Stream.ExtentCount := 1;
end;

function LoadAttributeList(Volume: PVolume; BaseBuffer: PByte; out List: PByte; out Length: LongWord): TFileSystemStatus;
var
  Attribute: PAttributeHeader;
  Stream: TNtfsStream;
begin
  List := nil;
  Length := 0;
  Attribute := FindRecordAttribute(BaseBuffer, AttributeAttributeList, nil, 0);
  if Attribute = nil then
    Exit(StatusSuccess);
  InitializeStream(Stream, AttributeAttributeList, nil, 0);
  if Attribute^.NonResident = 0 then
    Result := TakeResident(Volume, Stream, Attribute)
  else
    Result := TakeExtent(Volume, Stream, Attribute, True);
  if (Result = StatusSuccess) and (Stream.DataSize > MaximumAttributeListBytes) then
    Result := StatusCorrupted;
  if (Result = StatusSuccess) and Stream.IsResident then
  begin
    List := Stream.ResidentValue;
    Stream.ResidentValue := nil;
    Length := LongWord(Stream.DataSize);
  end
  else if Result = StatusSuccess then
  begin
    List := PByte(AllocateKernelMemory(Stream.DataSize + 1));
    if List = nil then
      Result := StatusOutOfMemory
    else
    begin
      Result := ReadStreamSimply(Volume, Stream, 0, Stream.DataSize, List);
      Length := LongWord(Stream.DataSize);
      if Result <> StatusSuccess then
      begin
        FreeKernelMemory(List);
        List := nil;
      end;
    end;
  end;
  FreeStream(Stream);
end;

{ The entry at Offset of an attribute list, checked; nil at the end or
  at damage (Corrupt). }
function ListEntryAt(List: PByte; Length: LongWord; Offset: LongWord; out Corrupt: Boolean): PAttributeListEntry;
var
  Entry: PAttributeListEntry;
begin
  Result := nil;
  Corrupt := False;
  if Offset >= Length then
    Exit;
  Entry := PAttributeListEntry(@List[Offset]);
  if (Offset + 26 > Length) or (Entry^.Length < 26) or (QWord(Offset) + Entry^.Length > Length) or
     (LongWord(Entry^.NameOffset) + LongWord(Entry^.NameLength) * 2 > Entry^.Length) then
  begin
    Corrupt := True;
    Exit;
  end;
  Result := Entry;
end;

{ The attribute (Type, Name, LowestVcn) in an extension record. }
function FindExtentAttribute(Buffer: PByte; AttributeType: LongWord; Name: PWord; NameLength: Byte;
  LowestVcn: QWord): PAttributeHeader;
var
  Corrupt: Boolean;
begin
  Result := FirstAttribute(Buffer, Corrupt);
  while Result <> nil do
  begin
    if (Result^.AttributeType = AttributeType) and
       NamesAreEqual(AttributeName(Result), Result^.NameLength, Name, NameLength) and
       ((Result^.NonResident = 0) or (PNonResidentAttribute(Result)^.LowestVcn = LowestVcn)) then
      Exit;
    Result := NextAttribute(Buffer, Result, Corrupt);
  end;
end;

function LoadFromList(Volume: PVolume; BaseRecord: QWord; BaseBuffer: PByte; List: PByte; ListLength: LongWord;
  var Stream: TNtfsStream): TFileSystemStatus;
var
  Offset: LongWord;
  Entry: PAttributeListEntry;
  Corrupt: Boolean;
  ExtentBuffer: PByte;
  RecordBuffer: PByte;
  RecordNumber: QWord;
  Attribute: PAttributeHeader;
begin
  ExtentBuffer := nil;
  Result := StatusNotFound;
  Offset := 0;
  repeat
    Entry := ListEntryAt(List, ListLength, Offset, Corrupt);
    if Corrupt then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    if Entry = nil then
      Break;
    Offset := Offset + Entry^.Length;
    if (Entry^.AttributeType <> Stream.AttributeType) or
       not NamesAreEqual(PWord(PByte(Entry) + Entry^.NameOffset), Entry^.NameLength, Stream.Name, Stream.NameLength) then
      Continue;
    RecordNumber := ReferenceRecord(Entry^.Reference);
    if RecordNumber = BaseRecord then
      RecordBuffer := BaseBuffer
    else
    begin
      if ExtentBuffer = nil then
      begin
        ExtentBuffer := AllocateRecordBuffer(Volume);
        if ExtentBuffer = nil then
        begin
          Result := StatusOutOfMemory;
          Break;
        end;
      end;
      Result := ReadMftRecord(Volume, RecordNumber, ExtentBuffer);
      if Result <> StatusSuccess then
        Break;
      if (ReferenceRecord(PFileRecordHeader(ExtentBuffer)^.BaseRecord) <> BaseRecord) or
         ((PFileRecordHeader(ExtentBuffer)^.Flags and RecordFlagInUse) = 0) then
      begin
        Result := StatusCorrupted;
        Break;
      end;
      RecordBuffer := ExtentBuffer;
    end;
    Attribute := FindExtentAttribute(RecordBuffer, Entry^.AttributeType, Stream.Name, Stream.NameLength,
      Entry^.LowestVcn);
    if Attribute = nil then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    if Attribute^.NonResident = 0 then
    begin
      if Stream.ExtentCount > 0 then
      begin
        Result := StatusCorrupted;
        Break;
      end;
      Result := TakeResident(Volume, Stream, Attribute);
    end
    else
    begin
      if Stream.IsResident then
      begin
        Result := StatusCorrupted;
        Break;
      end;
      Result := TakeExtent(Volume, Stream, Attribute, Stream.ExtentCount = 0);
    end;
    if Result <> StatusSuccess then
      Break;
    if Stream.ExtentCount = 0 then
      Stream.HomeRecord := RecordNumber;
    Inc(Stream.ExtentCount);
  until False;
  FreeKernelMemory(ExtentBuffer);
end;

function LoadStream(Volume: PVolume; BaseRecord: QWord; BaseBuffer: PByte; AttributeType: LongWord;
  Name: PWord; NameLength: Byte; out Stream: TNtfsStream): TFileSystemStatus;
var
  List: PByte;
  ListLength: LongWord;
  Attribute: PAttributeHeader;
  Ntfs: PNtfsVolume;
begin
  InitializeStream(Stream, AttributeType, Name, NameLength);
  Ntfs := NtfsDataOf(Volume);
  Result := LoadAttributeList(Volume, BaseBuffer, List, ListLength);
  if Result <> StatusSuccess then
    Exit;
  if List <> nil then
  begin
    Result := LoadFromList(Volume, BaseRecord, BaseBuffer, List, ListLength, Stream);
    FreeKernelMemory(List);
  end
  else
  begin
    Attribute := FindRecordAttribute(BaseBuffer, AttributeType, Name, NameLength);
    if Attribute = nil then
      Result := StatusNotFound
    else
    begin
      if Attribute^.NonResident = 0 then
        Result := TakeResident(Volume, Stream, Attribute)
      else
        Result := TakeExtent(Volume, Stream, Attribute, True);
      Stream.HomeRecord := BaseRecord;
      Stream.ExtentCount := 1;
    end;
  end;
  { Every allocated byte must be mapped. }
  if (Result = StatusSuccess) and not Stream.IsResident and
     (RunListEnd(Stream.Runs) shl Ntfs^.ClusterShift < Stream.AllocatedSize) then
    Result := StatusCorrupted;
  if Result <> StatusSuccess then
    FreeStream(Stream);
end;

{ --- Reading --------------------------------------------------------- }

{ Reads bytes of uncompressed runs: holes and what lies past the
  initialized size read as zeros. }
function ReadPlain(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; ByteCount: QWord;
  Buffer: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Vcn: QWord;
  WithinCluster: QWord;
  Lcn: Int64;
  ClustersLeft: QWord;
  Piece: QWord;
  Initialized: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  while ByteCount > 0 do
  begin
    Vcn := Offset shr Ntfs^.ClusterShift;
    WithinCluster := Offset and (Ntfs^.BytesPerCluster - 1);
    if not MapVcn(Stream.Runs, Vcn, Lcn, ClustersLeft) then
      Exit(StatusCorrupted);
    Piece := (ClustersLeft shl Ntfs^.ClusterShift) - WithinCluster;
    if Piece > ByteCount then
      Piece := ByteCount;
    if (Lcn = NoCluster) or (Offset >= Stream.InitializedSize) then
      ZeroMemory(Buffer, Piece)
    else
    begin
      Initialized := Piece;
      if Offset + Piece > Stream.InitializedSize then
        Initialized := Stream.InitializedSize - Offset;
      if QWord(Lcn) + ((WithinCluster + Initialized + Ntfs^.BytesPerCluster - 1) shr Ntfs^.ClusterShift) >
         Ntfs^.ClusterCount then
        Exit(StatusCorrupted);
      if not VolumeRead(Volume, ClusterOffset(Ntfs, QWord(Lcn)) + WithinCluster, Initialized, Buffer) then
        Exit(StatusIoError);
      if Initialized < Piece then
        ZeroMemory(Buffer + Initialized, Piece - Initialized);
    end;
    Buffer := Buffer + Piece;
    Offset := Offset + Piece;
    ByteCount := ByteCount - Piece;
  end;
  Result := StatusSuccess;
end;

{ Decompresses (or copies) the compression unit starting at UnitVcn
  into Destination (a whole unit). }
function LoadCompressionUnit(Volume: PVolume; var Stream: TNtfsStream; UnitVcn: QWord;
  Destination: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  UnitClusters: QWord;
  UnitBytes: QWord;
  Vcn: QWord;
  Lcn: Int64;
  ClustersLeft: QWord;
  Piece: QWord;
  Allocated: QWord;
  Compressed: PByte;
begin
  Ntfs := NtfsDataOf(Volume);
  UnitClusters := QWord(1) shl Stream.CompressionUnitShift;
  UnitBytes := UnitClusters shl Ntfs^.ClusterShift;
  { How many of the unit's clusters are allocated (they come first). }
  Allocated := 0;
  Vcn := UnitVcn;
  while Vcn < UnitVcn + UnitClusters do
  begin
    if not MapVcn(Stream.Runs, Vcn, Lcn, ClustersLeft) then
      Break;
    Piece := ClustersLeft;
    if Piece > UnitVcn + UnitClusters - Vcn then
      Piece := UnitVcn + UnitClusters - Vcn;
    if Lcn <> NoCluster then
      Allocated := Allocated + Piece;
    Vcn := Vcn + Piece;
  end;
  if Allocated = 0 then
  begin
    ZeroMemory(Destination, UnitBytes);
    Exit(StatusSuccess);
  end;
  if (Allocated = UnitClusters) or (Vcn < UnitVcn + UnitClusters) then
  begin
    { Stored as it is (the last unit may be cut short by the list). }
    if Vcn < UnitVcn + UnitClusters then
      ZeroMemory(Destination, UnitBytes);
    Exit(ReadPlain(Volume, Stream, UnitVcn shl Ntfs^.ClusterShift, (Vcn - UnitVcn) shl Ntfs^.ClusterShift,
      Destination));
  end;
  Compressed := PByte(AllocateKernelMemory(Allocated shl Ntfs^.ClusterShift));
  if Compressed = nil then
    Exit(StatusOutOfMemory);
  Result := ReadPlain(Volume, Stream, UnitVcn shl Ntfs^.ClusterShift, Allocated shl Ntfs^.ClusterShift, Compressed);
  if (Result = StatusSuccess) and
     not DecompressLznt1(Compressed, LongWord(Allocated shl Ntfs^.ClusterShift), Destination, LongWord(UnitBytes)) then
    Result := StatusCorrupted;
  FreeKernelMemory(Compressed);
end;

function ReadCompressed(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; ByteCount: QWord;
  Buffer: PByte; var UnitCache: PByte; var UnitCacheVcn: Int64): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  UnitBytes: QWord;
  UnitVcn: QWord;
  WithinUnit: QWord;
  Piece: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  { Units of more than 64 KiB (clusters past 4 KiB) are not written by
    Windows. }
  UnitBytes := (QWord(1) shl Stream.CompressionUnitShift) shl Ntfs^.ClusterShift;
  if UnitBytes > 1024 * 1024 then
    Exit(StatusUnsupported);
  if UnitCache = nil then
  begin
    UnitCache := PByte(AllocateKernelMemory(UnitBytes));
    if UnitCache = nil then
      Exit(StatusOutOfMemory);
    UnitCacheVcn := -1;
  end;
  while ByteCount > 0 do
  begin
    UnitVcn := (Offset div UnitBytes) shl Stream.CompressionUnitShift;
    WithinUnit := Offset mod UnitBytes;
    if UnitCacheVcn <> Int64(UnitVcn) then
    begin
      UnitCacheVcn := -1;
      Result := LoadCompressionUnit(Volume, Stream, UnitVcn, UnitCache);
      if Result <> StatusSuccess then
        Exit;
      UnitCacheVcn := Int64(UnitVcn);
    end;
    Piece := UnitBytes - WithinUnit;
    if Piece > ByteCount then
      Piece := ByteCount;
    CopyMemory(Buffer, UnitCache + WithinUnit, Piece);
    Buffer := Buffer + Piece;
    Offset := Offset + Piece;
    ByteCount := ByteCount - Piece;
  end;
  Result := StatusSuccess;
end;

function ReadStream(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; ByteCount: QWord; Buffer: PByte;
  out BytesRead: QWord; var UnitCache: PByte; var UnitCacheVcn: Int64): TFileSystemStatus;
var
  Zeroed: QWord;
begin
  BytesRead := 0;
  if Offset >= Stream.DataSize then
    Exit(StatusSuccess);
  if ByteCount > Stream.DataSize - Offset then
    ByteCount := Stream.DataSize - Offset;
  if StreamIsEncrypted(Stream) then
    Exit(StatusAccessDenied);
  if Stream.IsResident then
  begin
    CopyMemory(Buffer, Stream.ResidentValue + Offset, ByteCount);
    BytesRead := ByteCount;
    Exit(StatusSuccess);
  end;
  if StreamIsCompressed(Stream) then
  begin
    { Past the initialized size reads as zeros. }
    Zeroed := 0;
    if Offset + ByteCount > Stream.InitializedSize then
    begin
      if Offset >= Stream.InitializedSize then
        Zeroed := ByteCount
      else
        Zeroed := Offset + ByteCount - Stream.InitializedSize;
      ZeroMemory(Buffer + (ByteCount - Zeroed), Zeroed);
    end;
    Result := ReadCompressed(Volume, Stream, Offset, ByteCount - Zeroed, Buffer, UnitCache, UnitCacheVcn);
  end
  else
    Result := ReadPlain(Volume, Stream, Offset, ByteCount, Buffer);
  if Result = StatusSuccess then
    BytesRead := ByteCount;
end;

function ReadStreamSimply(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; ByteCount: QWord;
  Buffer: PByte): TFileSystemStatus;
var
  UnitCache: PByte;
  UnitCacheVcn: Int64;
  BytesRead: QWord;
begin
  UnitCache := nil;
  UnitCacheVcn := -1;
  Result := ReadStream(Volume, Stream, Offset, ByteCount, Buffer, BytesRead, UnitCache, UnitCacheVcn);
  FreeKernelMemory(UnitCache);
  if (Result = StatusSuccess) and (BytesRead <> ByteCount) then
    Result := StatusCorrupted;
end;

end.
