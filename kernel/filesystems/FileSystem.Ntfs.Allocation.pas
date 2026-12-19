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
  Allocating clusters and MFT records on NTFS.

  Clusters in use have their bit set in $Bitmap; records in use theirs
  in the $MFT's $BITMAP. Both bitmaps are read and changed through the
  block cache a chunk at a time.

  Clusters are looked for near where the caller wants them (after a
  file's last cluster, so files grow in one run), else from a hint that
  starts past the MFT zone (the eighth of the volume after the $MFT
  that Windows keeps free for it to grow into) and moves along.

  Records are looked for from record 64 on (as ntfs-3g does; 16 to 23
  are kept for the $MFT's own extension records). When every record is
  in use the $MFT grows by 64 records: new clusters at its end, each new
  record formatted (not in use), its $DATA and $BITMAP made larger. The
  $MFT must then still fit its first record (no attribute list is made
  for it).
}
unit FileSystem.Ntfs.Allocation;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Volume;

{ Counts the free clusters (Ntfs^.FreeClusters). }
function CountFreeClusters(Volume: PVolume): TFileSystemStatus;

{ Allocates up to Wanted clusters in one run, as near Near as it can
  (Near past the volume: anywhere). StatusNoSpace when none is free. }
function AllocateClusterRun(Volume: PVolume; Wanted: QWord; Near: QWord; out Lcn: QWord;
  out Length: QWord): TFileSystemStatus;
{ Gives clusters back. }
function FreeClusterRun(Volume: PVolume; Lcn: QWord; Length: QWord): TFileSystemStatus;

{ Takes a free record (growing the $MFT if every one is in use). }
function AllocateRecord(Volume: PVolume; out RecordNumber: QWord): TFileSystemStatus;
function FreeRecord(Volume: PVolume; RecordNumber: QWord): TFileSystemStatus;

{ fstrim: discards every run of free clusters. }
function TrimFreeClusters(Volume: PVolume; var Discarded: QWord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.Discards,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.StreamWrite,
  FileSystem.Ntfs.RecordEdit;

const
  ChunkBytes = 4096;
  ChunkBits = ChunkBytes * 8;
  MftGrowthRecords = 64;

type
  { A chunk of a bitmap in memory. }
  TBitmapWindow = record
    Data: array[0..ChunkBytes - 1] of Byte;
    { Its first bit, and how many bits it holds (-1: none read). }
    FirstBit: Int64;
    BitCount: QWord;
  end;
  PBitmapWindow = ^TBitmapWindow;

function NewWindow: PBitmapWindow;
begin
  Result := PBitmapWindow(AllocateKernelMemory(SizeOf(TBitmapWindow)));
  if Result <> nil then
    Result^.FirstBit := -1;
end;

{ Reads the chunk holding Bit of a bitmap whose meaningful bits are
  TotalBits. }
function LoadWindow(Volume: PVolume; var Bitmap: TNtfsStream; TotalBits: QWord; Bit: QWord;
  Window: PBitmapWindow): TFileSystemStatus;
var
  First: QWord;
  Bytes: QWord;
begin
  First := Bit - Bit mod ChunkBits;
  if Window^.FirstBit = Int64(First) then
    Exit(StatusSuccess);
  Window^.FirstBit := -1;
  Bytes := ChunkBytes;
  if First div 8 + Bytes > Bitmap.DataSize then
    Bytes := Bitmap.DataSize - First div 8;
  Window^.BitCount := Bytes * 8;
  if First + Window^.BitCount > TotalBits then
    Window^.BitCount := TotalBits - First;
  Result := ReadStreamSimply(Volume, Bitmap, First div 8, Bytes, @Window^.Data[0]);
  if Result = StatusSuccess then
    Window^.FirstBit := Int64(First);
end;

function WindowBit(Window: PBitmapWindow; Bit: QWord): Boolean; inline;
var
  Index: QWord;
begin
  Index := Bit - QWord(Window^.FirstBit);
  Result := (Window^.Data[Index shr 3] and (1 shl (Index and 7))) <> 0;
end;

{ Sets or clears Count bits from First in a bitmap. }
function ChangeBits(Volume: PVolume; var Bitmap: TNtfsStream; First: QWord; Count: QWord; Value: Boolean): TFileSystemStatus;
var
  FirstByte: QWord;
  LastByte: QWord;
  Bytes: PByte;
  ByteCount: QWord;
  Bit: QWord;
  Index: QWord;
begin
  if Count = 0 then
    Exit(StatusSuccess);
  FirstByte := First div 8;
  LastByte := (First + Count - 1) div 8;
  if LastByte >= Bitmap.DataSize then
    Exit(StatusCorrupted);
  ByteCount := LastByte - FirstByte + 1;
  Bytes := PByte(AllocateKernelMemory(ByteCount));
  if Bytes = nil then
    Exit(StatusOutOfMemory);
  Result := ReadStreamSimply(Volume, Bitmap, FirstByte, ByteCount, Bytes);
  if Result = StatusSuccess then
  begin
    Bit := First;
    while Bit < First + Count do
    begin
      Index := Bit div 8 - FirstByte;
      if Value then
        Bytes[Index] := Bytes[Index] or Byte(1 shl (Bit mod 8))
      else
        Bytes[Index] := Bytes[Index] and not Byte(1 shl (Bit mod 8));
      Inc(Bit);
    end;
    Result := WriteStreamBytes(Volume, Bitmap, FirstByte, ByteCount, Bytes);
  end;
  FreeKernelMemory(Bytes);
end;

{ --- Clusters -------------------------------------------------------- }

function PopulationCount(Value: Byte): LongWord;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, Value and 1);
    Value := Value shr 1;
  end;
end;

function CountFreeClusters(Volume: PVolume): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Window: PBitmapWindow;
  Bit: QWord;
  Used: QWord;
  Index: QWord;
  WholeBytes: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  Window := NewWindow;
  if Window = nil then
    Exit(StatusOutOfMemory);
  Used := 0;
  Bit := 0;
  Result := StatusSuccess;
  while Bit < Ntfs^.ClusterCount do
  begin
    Result := LoadWindow(Volume, Ntfs^.ClusterBitmap, Ntfs^.ClusterCount, Bit, Window);
    if Result <> StatusSuccess then
      Break;
    WholeBytes := Window^.BitCount div 8;
    Index := 0;
    while Index < WholeBytes do
    begin
      Used := Used + PopulationCount(Window^.Data[Index]);
      Inc(Index);
    end;
    Index := WholeBytes * 8;
    while Index < Window^.BitCount do
    begin
      if WindowBit(Window, Bit + Index) then
        Inc(Used);
      Inc(Index);
    end;
    Bit := Bit + Window^.BitCount;
    if Window^.BitCount = 0 then
      Break;
  end;
  FreeKernelMemory(Window);
  if Result <> StatusSuccess then
    Exit;
  if Used > Ntfs^.ClusterCount then
    Used := Ntfs^.ClusterCount;
  Ntfs^.FreeClusters := Ntfs^.ClusterCount - Used;
  Ntfs^.FreeClustersCounted := True;
end;

{ The first free cluster from Start to Limit (exclusive), or Limit. }
function FindFreeCluster(Volume: PVolume; Window: PBitmapWindow; Start, Limit: QWord;
  out Found: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Bit: QWord;
  Index: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  Found := Limit;
  Bit := Start;
  while Bit < Limit do
  begin
    Result := LoadWindow(Volume, Ntfs^.ClusterBitmap, Ntfs^.ClusterCount, Bit, Window);
    if Result <> StatusSuccess then
      Exit;
    Index := Bit - QWord(Window^.FirstBit);
    { Whole bytes in use are skipped at once. }
    if ((Index and 7) = 0) and (Window^.Data[Index shr 3] = $FF) and (Index + 8 <= Window^.BitCount) then
    begin
      Bit := Bit + 8;
      Continue;
    end;
    if Index >= Window^.BitCount then
      Break;
    if not WindowBit(Window, Bit) then
    begin
      Found := Bit;
      Exit(StatusSuccess);
    end;
    Inc(Bit);
  end;
  Result := StatusSuccess;
end;

function AllocateClusterRun(Volume: PVolume; Wanted: QWord; Near: QWord; out Lcn: QWord;
  out Length: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Window: PBitmapWindow;
  Start: QWord;
  Found: QWord;
  Bit: QWord;
begin
  Lcn := 0;
  Length := 0;
  Ntfs := NtfsDataOf(Volume);
  if not Ntfs^.FreeClustersCounted then
  begin
    Result := CountFreeClusters(Volume);
    if Result <> StatusSuccess then
      Exit;
  end;
  if (Ntfs^.FreeClusters = 0) or (Wanted = 0) then
    Exit(StatusNoSpace);
  Window := NewWindow;
  if Window = nil then
    Exit(StatusOutOfMemory);
  Start := Near;
  if Start >= Ntfs^.ClusterCount then
    Start := Ntfs^.NextClusterHint;
  if Start >= Ntfs^.ClusterCount then
    Start := 0;
  Result := FindFreeCluster(Volume, Window, Start, Ntfs^.ClusterCount, Found);
  if (Result = StatusSuccess) and (Found = Ntfs^.ClusterCount) and (Start > 0) then
  begin
    Result := FindFreeCluster(Volume, Window, 0, Start, Found);
    if Found = Start then
      Found := Ntfs^.ClusterCount;
  end;
  if (Result = StatusSuccess) and (Found >= Ntfs^.ClusterCount) then
    Result := StatusNoSpace;
  if Result = StatusSuccess then
  begin
    { As many free clusters after it as wanted. }
    Bit := Found;
    while (Bit < Ntfs^.ClusterCount) and (Bit - Found < Wanted) do
    begin
      Result := LoadWindow(Volume, Ntfs^.ClusterBitmap, Ntfs^.ClusterCount, Bit, Window);
      if Result <> StatusSuccess then
        Break;
      if WindowBit(Window, Bit) then
        Break;
      Inc(Bit);
    end;
    if Result = StatusSuccess then
    begin
      Lcn := Found;
      Length := Bit - Found;
      Result := ChangeBits(Volume, Ntfs^.ClusterBitmap, Lcn, Length, True);
    end;
  end;
  FreeKernelMemory(Window);
  if Result <> StatusSuccess then
  begin
    Length := 0;
    Exit;
  end;
  CancelVolumeDiscard(Volume, ClusterOffset(Ntfs, Lcn), Length shl Ntfs^.ClusterShift);
  if Ntfs^.FreeClusters >= Length then
    Ntfs^.FreeClusters := Ntfs^.FreeClusters - Length
  else
    Ntfs^.FreeClusters := 0;
  Ntfs^.NextClusterHint := Lcn + Length;
end;

function FreeClusterRun(Volume: PVolume; Lcn: QWord; Length: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  if (Lcn >= Ntfs^.ClusterCount) or (Length > Ntfs^.ClusterCount - Lcn) then
    Exit(StatusCorrupted);
  Result := ChangeBits(Volume, Ntfs^.ClusterBitmap, Lcn, Length, False);
  if Result <> StatusSuccess then
    Exit;
  QueueVolumeDiscard(Volume, ClusterOffset(Ntfs, Lcn), Length shl Ntfs^.ClusterShift, False);
  if Ntfs^.FreeClustersCounted then
    Ntfs^.FreeClusters := Ntfs^.FreeClusters + Length;
end;

function TrimFreeClusters(Volume: PVolume; var Discarded: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Window: PBitmapWindow;
  Bit: QWord;
  RunStart: Int64;
  InUse: Boolean;
begin
  Ntfs := NtfsDataOf(Volume);
  Window := NewWindow;
  if Window = nil then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
  RunStart := -1;
  Bit := 0;
  while Bit <= Ntfs^.ClusterCount do
  begin
    InUse := True;
    if Bit < Ntfs^.ClusterCount then
    begin
      Result := LoadWindow(Volume, Ntfs^.ClusterBitmap, Ntfs^.ClusterCount, Bit, Window);
      if Result <> StatusSuccess then
        Break;
      InUse := WindowBit(Window, Bit);
    end;
    if not InUse and (RunStart < 0) then
      RunStart := Int64(Bit)
    else if InUse and (RunStart >= 0) then
    begin
      if not TrimFreeRange(Volume, ClusterOffset(Ntfs, QWord(RunStart)),
        (Bit - QWord(RunStart)) shl Ntfs^.ClusterShift, Discarded) then
      begin
        Result := StatusIoError;
        Break;
      end;
      RunStart := -1;
    end;
    Inc(Bit);
  end;
  FreeKernelMemory(Window);
end;

{ --- Records --------------------------------------------------------- }

{ Makes the $MFT MftGrowthRecords records larger. }
function GrowMft(Volume: PVolume): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  OldCount: QWord;
  NewCount: QWord;
  NeededBytes: QWord;
  NeededClusters: QWord;
  HaveClusters: QWord;
  Lcn: QWord;
  Length: QWord;
  Near: QWord;
  Last: PNtfsRun;
  Buffer: PByte;
  RecordNumber: QWord;
  OldRunCount: LongWord;
  OldAllocated: QWord;
  OldData: QWord;
  OldInitialized: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  if Ntfs^.Mft.ExtentCount <> 1 then
    Exit(StatusNoSpace);
  OldCount := MftRecordCount(Volume);
  NewCount := OldCount + MftGrowthRecords;
  NeededBytes := NewCount * Ntfs^.MftRecordSize;
  OldRunCount := Ntfs^.Mft.Runs.Count;
  OldAllocated := Ntfs^.Mft.AllocatedSize;
  OldData := Ntfs^.Mft.DataSize;
  OldInitialized := Ntfs^.Mft.InitializedSize;
  { Clusters for the new records, after the last one if free. }
  NeededClusters := (NeededBytes + Ntfs^.BytesPerCluster - 1) shr Ntfs^.ClusterShift;
  HaveClusters := Ntfs^.Mft.AllocatedSize shr Ntfs^.ClusterShift;
  Result := StatusSuccess;
  while HaveClusters < NeededClusters do
  begin
    Near := Ntfs^.ClusterCount;
    if Ntfs^.Mft.Runs.Count > 0 then
    begin
      Last := @Ntfs^.Mft.Runs.Runs[Ntfs^.Mft.Runs.Count - 1];
      if Last^.Lcn <> NoCluster then
        Near := QWord(Last^.Lcn) + Last^.Length;
    end;
    Result := AllocateClusterRun(Volume, NeededClusters - HaveClusters, Near, Lcn, Length);
    if Result <> StatusSuccess then
      Break;
    if not AppendRun(Ntfs^.Mft.Runs, HaveClusters, Int64(Lcn), Length) then
    begin
      FreeClusterRun(Volume, Lcn, Length);
      Result := StatusOutOfMemory;
      Break;
    end;
    HaveClusters := HaveClusters + Length;
  end;
  if Result = StatusSuccess then
  begin
    if HaveClusters shl Ntfs^.ClusterShift > Ntfs^.Mft.AllocatedSize then
      Ntfs^.Mft.AllocatedSize := HaveClusters shl Ntfs^.ClusterShift;
    Ntfs^.Mft.DataSize := NeededBytes;
    Ntfs^.Mft.InitializedSize := NeededBytes;
    { The new records exist (unused) before the $MFT says so. }
    Buffer := AllocateRecordBuffer(Volume);
    if Buffer = nil then
      Result := StatusOutOfMemory
    else
    begin
      ZeroMemory(Buffer, Ntfs^.MftRecordSize);
      RecordNumber := OldCount;
      while (Result = StatusSuccess) and (RecordNumber < NewCount) do
      begin
        FormatRecord(Volume, Buffer, RecordNumber, 1, False);
        PFileRecordHeader(Buffer)^.Flags := 0;
        Result := WriteMftRecord(Volume, RecordNumber, Buffer);
        Inc(RecordNumber);
      end;
      FreeKernelMemory(Buffer);
    end;
  end;
  if Result = StatusSuccess then
    Result := StoreStream(Volume, Ntfs^.Mft);
  if Result = StatusSuccess then
  begin
    if Ntfs^.MftBitmap.DataSize < (NewCount + 7) div 8 then
      Result := SetStreamSize(Volume, Ntfs^.MftBitmap, (NewCount + 63) div 64 * 8);
    if Result = StatusSuccess then
      Result := InitializeWholeStream(Volume, Ntfs^.MftBitmap);
    Exit;
  end;
  { Undo: the clusters taken go back. }
  while Ntfs^.Mft.Runs.Count > OldRunCount do
  begin
    Last := @Ntfs^.Mft.Runs.Runs[Ntfs^.Mft.Runs.Count - 1];
    FreeClusterRun(Volume, QWord(Last^.Lcn), Last^.Length);
    Dec(Ntfs^.Mft.Runs.Count);
  end;
  TruncateRunList(Ntfs^.Mft.Runs, OldAllocated shr Ntfs^.ClusterShift);
  Ntfs^.Mft.AllocatedSize := OldAllocated;
  Ntfs^.Mft.DataSize := OldData;
  Ntfs^.Mft.InitializedSize := OldInitialized;
end;

function FindFreeRecord(Volume: PVolume; Start, Limit: QWord; out Found: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Window: PBitmapWindow;
  Bit: QWord;
  TotalBits: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  Found := Limit;
  Window := NewWindow;
  if Window = nil then
    Exit(StatusOutOfMemory);
  TotalBits := Ntfs^.MftBitmap.DataSize * 8;
  if Limit > TotalBits then
    Limit := TotalBits;
  Result := StatusSuccess;
  Bit := Start;
  while Bit < Limit do
  begin
    Result := LoadWindow(Volume, Ntfs^.MftBitmap, TotalBits, Bit, Window);
    if Result <> StatusSuccess then
      Break;
    if not WindowBit(Window, Bit) then
    begin
      Found := Bit;
      Break;
    end;
    Inc(Bit);
  end;
  FreeKernelMemory(Window);
end;

function AllocateRecord(Volume: PVolume; out RecordNumber: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Count: QWord;
  Start: QWord;
  Found: QWord;
  Attempt: Integer;
begin
  RecordNumber := 0;
  Ntfs := NtfsDataOf(Volume);
  for Attempt := 0 to 1 do
  begin
    Count := MftRecordCount(Volume);
    Start := Ntfs^.NextRecordHint;
    if (Start < FirstAllocatedRecord) or (Start >= Count) then
      Start := FirstAllocatedRecord;
    Result := FindFreeRecord(Volume, Start, Count, Found);
    if (Result = StatusSuccess) and (Found >= Count) and (Start > FirstAllocatedRecord) then
    begin
      Result := FindFreeRecord(Volume, FirstAllocatedRecord, Start, Found);
      if Found >= Start then
        Found := Count;
    end;
    if Result <> StatusSuccess then
      Exit;
    if Found < Count then
    begin
      Result := ChangeBits(Volume, Ntfs^.MftBitmap, Found, 1, True);
      if Result = StatusSuccess then
      begin
        RecordNumber := Found;
        Ntfs^.NextRecordHint := Found + 1;
      end;
      Exit;
    end;
    if Attempt = 0 then
    begin
      Result := GrowMft(Volume);
      if Result <> StatusSuccess then
        Exit;
    end;
  end;
  Result := StatusNoSpace;
end;

function FreeRecord(Volume: PVolume; RecordNumber: QWord): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  Result := ChangeBits(Volume, Ntfs^.MftBitmap, RecordNumber, 1, False);
  if (Result = StatusSuccess) and (RecordNumber < Ntfs^.NextRecordHint) and (RecordNumber >= FirstAllocatedRecord) then
    Ntfs^.NextRecordHint := RecordNumber;
end;

end.
