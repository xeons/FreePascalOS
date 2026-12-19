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
  Writing attribute values (streams) on NTFS.

  A resident value is changed in its record; one that no longer fits
  there becomes non-resident (clusters allocated, the value copied
  out). A non-resident value grows by clusters allocated after its last
  one where they are free and shrinks by giving clusters back; its
  attribute record is rewritten with the new run list and sizes each
  time. Bytes past the initialized size are never read from the disk
  (they read as zeros), so new clusters need not be cleared: a write
  past the initialized size first zeroes the gap before it.

  Only values held by one attribute record can be changed (a run list
  spread over extension records through an attribute list cannot yet),
  and not compressed or sparse ones: those fail with StatusUnsupported,
  encrypted ones with StatusAccessDenied. A run list that outgrows its
  record fails with StatusNoSpace.
}
unit FileSystem.Ntfs.StreamWrite;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Volume;

{ Whether the value may be changed here (see above). }
function StreamIsWritable(constref Stream: TNtfsStream): TFileSystemStatus;

{ Rewrites the attribute in its record from Stream: the run list and
  sizes of a non-resident value. }
function StoreStream(Volume: PVolume; var Stream: TNtfsStream): TFileSystemStatus;

{ Writes Count bytes at Offset within the value's present size (Source
  nil: zeros). }
function WriteStreamBytes(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; Count: QWord;
  Source: PByte): TFileSystemStatus;

{ Makes the value NewSize bytes long; what is added reads as zeros. }
function SetStreamSize(Volume: PVolume; var Stream: TNtfsStream; NewSize: QWord): TFileSystemStatus;

{ Writes Count bytes at Offset, growing the value as needed. }
function WriteStreamData(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; Count: QWord;
  Source: PByte): TFileSystemStatus;

{ Zeroes a non-resident value from its initialized size to its end on
  the disk and makes all of it initialized (for metadata such as
  bitmaps, which are read and written in place). }
function InitializeWholeStream(Volume: PVolume; var Stream: TNtfsStream): TFileSystemStatus;

{ Gives every cluster of a non-resident value back. }
function FreeStreamClusters(Volume: PVolume; var Stream: TNtfsStream): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.Allocation,
  FileSystem.Ntfs.RecordEdit;

const
  { A resident value is kept resident only while the record keeps this
    much room spare (for names and the like added later). }
  ResidentSlack = 64;

function StreamIsWritable(constref Stream: TNtfsStream): TFileSystemStatus;
begin
  if StreamIsEncrypted(Stream) then
    Exit(StatusAccessDenied);
  if (Stream.ExtentCount <> 1) or
     ((Stream.Flags and (AttributeFlagCompressionMask or AttributeFlagSparse)) <> 0) then
    Exit(StatusUnsupported);
  Result := StatusSuccess;
end;

{ Reads the home record and finds the stream's attribute in it. }
function OpenHome(Volume: PVolume; constref Stream: TNtfsStream; out Buffer: PByte;
  out Attribute: PAttributeHeader): TFileSystemStatus;
begin
  Attribute := nil;
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, Stream.HomeRecord, Buffer);
  if Result = StatusSuccess then
  begin
    Attribute := FindRecordAttribute(Buffer, Stream.AttributeType, Stream.Name, Stream.NameLength);
    if (Attribute = nil) or ((Attribute^.NonResident <> 0) = Stream.IsResident) then
      Result := StatusCorrupted;
  end;
  if Result <> StatusSuccess then
  begin
    FreeKernelMemory(Buffer);
    Buffer := nil;
  end;
end;

{ Copies a resident value from its attribute into Stream. }
function RefreshResidentCopy(var Stream: TNtfsStream; Attribute: PAttributeHeader): TFileSystemStatus;
var
  Value: PByte;
  ValueLength: LongWord;
  Copy: PByte;
begin
  Value := ResidentValue(Attribute, ValueLength);
  if Value = nil then
    Exit(StatusCorrupted);
  Copy := PByte(AllocateKernelMemory(ValueLength + 1));
  if Copy = nil then
    Exit(StatusOutOfMemory);
  if ValueLength > 0 then
    CopyMemory(Copy, Value, ValueLength);
  FreeKernelMemory(Stream.ResidentValue);
  Stream.ResidentValue := Copy;
  Stream.DataSize := ValueLength;
  Stream.InitializedSize := ValueLength;
  Stream.AllocatedSize := (ValueLength + 7) and not LongWord(7);
  Result := StatusSuccess;
end;

function StoreStream(Volume: PVolume; var Stream: TNtfsStream): TFileSystemStatus;
var
  Buffer: PByte;
  Attribute: PAttributeHeader;
begin
  if Stream.IsResident then
    Exit(StatusSuccess);
  Result := OpenHome(Volume, Stream, Buffer, Attribute);
  if Result <> StatusSuccess then
    Exit;
  Result := StoreRuns(Volume, Buffer, Attribute, Stream);
  if Result = StatusSuccess then
    Result := WriteMftRecord(Volume, Stream.HomeRecord, Buffer);
  FreeKernelMemory(Buffer);
end;

{ Writes to the clusters of a non-resident value (allocated, no holes). }
function WriteClusters(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; Count: QWord;
  Source: PByte): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Vcn: QWord;
  WithinCluster: QWord;
  Lcn: Int64;
  ClustersLeft: QWord;
  Piece: QWord;
  Written: Boolean;
begin
  Ntfs := NtfsDataOf(Volume);
  while Count > 0 do
  begin
    Vcn := Offset shr Ntfs^.ClusterShift;
    WithinCluster := Offset and (Ntfs^.BytesPerCluster - 1);
    if not MapVcn(Stream.Runs, Vcn, Lcn, ClustersLeft) then
      Exit(StatusCorrupted);
    if Lcn = NoCluster then
      Exit(StatusUnsupported);
    Piece := (ClustersLeft shl Ntfs^.ClusterShift) - WithinCluster;
    if Piece > Count then
      Piece := Count;
    if Source = nil then
      Written := VolumeWriteZeros(Volume, ClusterOffset(Ntfs, QWord(Lcn)) + WithinCluster, Piece)
    else
      Written := VolumeWrite(Volume, ClusterOffset(Ntfs, QWord(Lcn)) + WithinCluster, Piece, Source);
    if not Written then
      Exit(StatusIoError);
    if Source <> nil then
      Source := Source + Piece;
    Offset := Offset + Piece;
    Count := Count - Piece;
  end;
  Result := StatusSuccess;
end;

function WriteStreamBytes(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; Count: QWord;
  Source: PByte): TFileSystemStatus;
var
  Buffer: PByte;
  Attribute: PAttributeHeader;
  Value: PByte;
  ValueLength: LongWord;
begin
  if Count = 0 then
    Exit(StatusSuccess);
  if (Offset > Stream.DataSize) or (Count > Stream.DataSize - Offset) then
    Exit(StatusCorrupted);
  if not Stream.IsResident then
  begin
    { Past the initialized size: the gap before is zeroed, and the
      initialized size moves along. }
    if Offset > Stream.InitializedSize then
    begin
      Result := WriteClusters(Volume, Stream, Stream.InitializedSize, Offset - Stream.InitializedSize, nil);
      if Result <> StatusSuccess then
        Exit;
    end;
    Result := WriteClusters(Volume, Stream, Offset, Count, Source);
    if (Result = StatusSuccess) and (Offset + Count > Stream.InitializedSize) then
    begin
      Stream.InitializedSize := Offset + Count;
      Result := StoreStream(Volume, Stream);
    end;
    Exit;
  end;
  Result := OpenHome(Volume, Stream, Buffer, Attribute);
  if Result <> StatusSuccess then
    Exit;
  Value := ResidentValue(Attribute, ValueLength);
  if (Value = nil) or (Offset + Count > ValueLength) then
    Result := StatusCorrupted
  else
  begin
    if Source = nil then
      ZeroMemory(Value + Offset, Count)
    else
      CopyMemory(Value + Offset, Source, Count);
    Result := WriteMftRecord(Volume, Stream.HomeRecord, Buffer);
    if Result = StatusSuccess then
      Result := RefreshResidentCopy(Stream, Attribute);
  end;
  FreeKernelMemory(Buffer);
end;

{ Gives back the clusters from Vcn on and drops them from the list. }
function ReleaseClustersFrom(Volume: PVolume; var Stream: TNtfsStream; Vcn: QWord): TFileSystemStatus;
var
  Index: LongWord;
  Run: PNtfsRun;
  Skip: QWord;
begin
  Result := StatusSuccess;
  Index := 0;
  while Index < Stream.Runs.Count do
  begin
    Run := @Stream.Runs.Runs[Index];
    Inc(Index);
    if (Run^.Vcn + Run^.Length <= Vcn) or (Run^.Lcn = NoCluster) then
      Continue;
    Skip := 0;
    if Run^.Vcn < Vcn then
      Skip := Vcn - Run^.Vcn;
    Result := FreeClusterRun(Volume, QWord(Run^.Lcn) + Skip, Run^.Length - Skip);
    if Result <> StatusSuccess then
      Break;
  end;
  TruncateRunList(Stream.Runs, Vcn);
end;

{ Adds clusters until the list covers ClusterCount clusters. }
function AddClusters(Volume: PVolume; var Stream: TNtfsStream; ClusterCount: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Have: QWord;
  Near: QWord;
  Lcn: QWord;
  Length: QWord;
  Last: PNtfsRun;
begin
  Ntfs := NtfsDataOf(Volume);
  Have := RunListEnd(Stream.Runs);
  Result := StatusSuccess;
  while Have < ClusterCount do
  begin
    Near := Ntfs^.ClusterCount;
    if Stream.Runs.Count > 0 then
    begin
      Last := @Stream.Runs.Runs[Stream.Runs.Count - 1];
      if Last^.Lcn <> NoCluster then
        Near := QWord(Last^.Lcn) + Last^.Length;
    end;
    Result := AllocateClusterRun(Volume, ClusterCount - Have, Near, Lcn, Length);
    if Result <> StatusSuccess then
      Exit;
    if not AppendRun(Stream.Runs, Have, Int64(Lcn), Length) then
    begin
      FreeClusterRun(Volume, Lcn, Length);
      Exit(StatusOutOfMemory);
    end;
    Have := Have + Length;
  end;
end;

{ Moves a resident value that is to grow to NewSize into clusters. }
function MoveOutOfRecord(Volume: PVolume; var Stream: TNtfsStream; NewSize: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Buffer: PByte;
  Attribute: PAttributeHeader;
  OldSize: QWord;
  Old: PByte;
  Clusters: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  Result := OpenHome(Volume, Stream, Buffer, Attribute);
  if Result <> StatusSuccess then
    Exit;
  OldSize := Stream.DataSize;
  Old := Stream.ResidentValue;
  Clusters := (NewSize + Ntfs^.BytesPerCluster - 1) shr Ntfs^.ClusterShift;
  InitializeRunList(Stream.Runs);
  Result := AddClusters(Volume, Stream, Clusters);
  if Result = StatusSuccess then
  begin
    Stream.IsResident := False;
    Stream.ResidentValue := nil;
    Stream.AllocatedSize := Clusters shl Ntfs^.ClusterShift;
    Stream.DataSize := NewSize;
    Stream.InitializedSize := OldSize;
    Stream.CompressedSize := Stream.AllocatedSize;
    Result := WriteClusters(Volume, Stream, 0, OldSize, Old);
    if Result = StatusSuccess then
      Result := MakeNonResident(Volume, Buffer, Attribute, Stream);
    if Result = StatusSuccess then
      Result := WriteMftRecord(Volume, Stream.HomeRecord, Buffer);
    if Result <> StatusSuccess then
    begin
      { Back to resident, as the record still says. }
      ReleaseClustersFrom(Volume, Stream, 0);
      FreeRunList(Stream.Runs);
      Stream.IsResident := True;
      Stream.ResidentValue := Old;
      Stream.DataSize := OldSize;
      Stream.InitializedSize := OldSize;
      Stream.AllocatedSize := (OldSize + 7) and not QWord(7);
      Old := nil;
    end;
  end
  else
  begin
    ReleaseClustersFrom(Volume, Stream, 0);
    FreeRunList(Stream.Runs);
  end;
  FreeKernelMemory(Old);
  FreeKernelMemory(Buffer);
end;

function SetResidentSize(Volume: PVolume; var Stream: TNtfsStream; NewSize: QWord): TFileSystemStatus;
var
  Buffer: PByte;
  Attribute: PAttributeHeader;
  Growth: LongWord;
  NewLength: QWord;
begin
  Result := OpenHome(Volume, Stream, Buffer, Attribute);
  if Result <> StatusSuccess then
    Exit;
  NewLength := (QWord(PResidentAttribute(Attribute)^.ValueOffset) + NewSize + 7) and not QWord(7);
  Growth := 0;
  if NewLength > Attribute^.Length then
    Growth := LongWord(NewLength - Attribute^.Length);
  if (NewSize > Stream.DataSize) and (Growth + ResidentSlack > RecordFreeSpace(Buffer)) then
  begin
    FreeKernelMemory(Buffer);
    Exit(MoveOutOfRecord(Volume, Stream, NewSize));
  end;
  Result := ResizeResidentValue(Buffer, Attribute, LongWord(NewSize));
  if Result = StatusSuccess then
    Result := WriteMftRecord(Volume, Stream.HomeRecord, Buffer);
  if Result = StatusSuccess then
    Result := RefreshResidentCopy(Stream, Attribute);
  FreeKernelMemory(Buffer);
end;

{ Cuts a non-resident value's clusters down to Clusters: the record is
  written first, so it never names clusters given back. }
function ShrinkClusters(Volume: PVolume; var Stream: TNtfsStream; Clusters: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Tail: TNtfsRunList;
  Index: LongWord;
  Run: PNtfsRun;
  Skip: QWord;
  Lcn: Int64;
begin
  Ntfs := NtfsDataOf(Volume);
  InitializeRunList(Tail);
  Index := 0;
  while Index < Stream.Runs.Count do
  begin
    Run := @Stream.Runs.Runs[Index];
    Inc(Index);
    if Run^.Vcn + Run^.Length <= Clusters then
      Continue;
    Skip := 0;
    if Run^.Vcn < Clusters then
      Skip := Clusters - Run^.Vcn;
    Lcn := Run^.Lcn;
    if Lcn <> NoCluster then
      Lcn := Lcn + Int64(Skip);
    if not AppendRun(Tail, Run^.Vcn + Skip, Lcn, Run^.Length - Skip) then
    begin
      FreeRunList(Tail);
      Exit(StatusOutOfMemory);
    end;
  end;
  TruncateRunList(Stream.Runs, Clusters);
  Stream.AllocatedSize := Clusters shl Ntfs^.ClusterShift;
  Stream.CompressedSize := Stream.AllocatedSize;
  Result := StoreStream(Volume, Stream);
  Index := 0;
  while (Result = StatusSuccess) and (Index < Tail.Count) do
  begin
    Run := @Tail.Runs[Index];
    Inc(Index);
    if Run^.Lcn <> NoCluster then
      Result := FreeClusterRun(Volume, QWord(Run^.Lcn), Run^.Length);
  end;
  FreeRunList(Tail);
end;

function SetStreamSize(Volume: PVolume; var Stream: TNtfsStream; NewSize: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Clusters: QWord;
  OldClusters: QWord;
  OldAllocated: QWord;
  OldData: QWord;
  OldInitialized: QWord;
begin
  Result := StreamIsWritable(Stream);
  if Result <> StatusSuccess then
    Exit;
  if NewSize = Stream.DataSize then
    Exit(StatusSuccess);
  if Stream.IsResident then
    Exit(SetResidentSize(Volume, Stream, NewSize));
  Ntfs := NtfsDataOf(Volume);
  Clusters := (NewSize + Ntfs^.BytesPerCluster - 1) shr Ntfs^.ClusterShift;
  OldClusters := RunListEnd(Stream.Runs);
  OldAllocated := Stream.AllocatedSize;
  OldData := Stream.DataSize;
  OldInitialized := Stream.InitializedSize;
  if Clusters > OldClusters then
  begin
    Result := AddClusters(Volume, Stream, Clusters);
    if Result <> StatusSuccess then
    begin
      ReleaseClustersFrom(Volume, Stream, OldClusters);
      Exit;
    end;
  end;
  Stream.AllocatedSize := RunListEnd(Stream.Runs) shl Ntfs^.ClusterShift;
  Stream.CompressedSize := Stream.AllocatedSize;
  Stream.DataSize := NewSize;
  if Stream.InitializedSize > NewSize then
    Stream.InitializedSize := NewSize;
  if Clusters < OldClusters then
    Exit(ShrinkClusters(Volume, Stream, Clusters));
  Result := StoreStream(Volume, Stream);
  if Result <> StatusSuccess then
  begin
    ReleaseClustersFrom(Volume, Stream, OldClusters);
    Stream.AllocatedSize := OldAllocated;
    Stream.CompressedSize := OldAllocated;
    Stream.DataSize := OldData;
    Stream.InitializedSize := OldInitialized;
  end;
end;

function WriteStreamData(Volume: PVolume; var Stream: TNtfsStream; Offset: QWord; Count: QWord;
  Source: PByte): TFileSystemStatus;
var
  NewEnd: QWord;
begin
  Result := StreamIsWritable(Stream);
  if (Result <> StatusSuccess) or (Count = 0) then
    Exit;
  NewEnd := Offset + Count;
  if NewEnd > Stream.DataSize then
  begin
    Result := SetStreamSize(Volume, Stream, NewEnd);
    if Result <> StatusSuccess then
      Exit;
  end;
  Result := WriteStreamBytes(Volume, Stream, Offset, Count, Source);
end;

function InitializeWholeStream(Volume: PVolume; var Stream: TNtfsStream): TFileSystemStatus;
begin
  Result := StatusSuccess;
  if Stream.IsResident or (Stream.InitializedSize >= Stream.DataSize) then
    Exit;
  Result := WriteClusters(Volume, Stream, Stream.InitializedSize, Stream.DataSize - Stream.InitializedSize, nil);
  if Result = StatusSuccess then
  begin
    Stream.InitializedSize := Stream.DataSize;
    Result := StoreStream(Volume, Stream);
  end;
end;

function FreeStreamClusters(Volume: PVolume; var Stream: TNtfsStream): TFileSystemStatus;
begin
  if Stream.IsResident then
    Exit(StatusSuccess);
  Result := ReleaseClustersFrom(Volume, Stream, 0);
end;

end.
