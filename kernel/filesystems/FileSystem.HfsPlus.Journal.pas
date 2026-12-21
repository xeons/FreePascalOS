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
  The journal of HFS+ (TN1150 "Journal"): a circular buffer in a file
  of the volume (the journal info block says where), whose header gives
  the oldest and the newest end of the transactions not yet known to be
  on disk. A transaction is one or more block lists: a header listing
  sectors of the device and their new contents after it. The journal is
  in the byte order of the machine that wrote it (the header's endian
  field tells which).

  Mounting replays the transactions left in it: onto the disk on a
  writable mount (then empties it), into the volume's pending blocks on
  a read-only one (so the volume reads as after the replay; nothing is
  written). A block list whose checksum is wrong ends the replay, as
  that transaction was never finished.

  Writing journals metadata only (the Mac does the same): the changes
  of one driver call (or of an atomic change of the VFS) are kept as
  pending blocks; Commit writes them to the journal as one transaction,
  waits for the disk, moves the header's end past it, waits, writes the
  blocks in place, waits, and empties the journal again. A transaction
  must fit in the journal.
}
unit FileSystem.HfsPlus.Journal;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume;

type
  PHfsJournal = ^THfsJournal;
  THfsJournal = record
    { Where the journal starts on the device, and its size (header
      included). }
    Offset: QWord;
    Size: QWord;
    HeaderSize: LongWord;
    BlockListSize: LongWord;
    Start: QWord;
    Finish: QWord;
    { The journal was written by a little-endian machine. }
    LittleEndian: Boolean;
    { The journal info block (its device offset) said the journal needs
      making: the first writable mount writes a fresh header. }
    NeedsInitialization: Boolean;
    InfoBlockOffset: QWord;
  end;

{ Reads the journal info block and the journal's header. StatusUnsupported
  for a journal on another device. }
function OpenJournal(Volume: PVolume): TFileSystemStatus;
procedure CloseJournal(Volume: PVolume);

{ Whether transactions are waiting in the journal. }
function JournalHasTransactions(Volume: PVolume): Boolean;

{ Replays the journal: onto the disk (then empties the journal) or into
  the pending blocks (IntoMemory). }
function ReplayJournal(Volume: PVolume; IntoMemory: Boolean): TFileSystemStatus;

{ Writes a fresh empty header where the journal needs one. }
function PrepareJournalForWriting(Volume: PVolume): TFileSystemStatus;

{ The changes of a driver call: metadata writes become pending blocks
  between these. Nested calls make one transaction. }
procedure BeginChange(Volume: PVolume);
{ Ends a change; the outermost writes the transaction (on a journaled
  volume). Returns Status unless writing failed. }
function FinishChange(Volume: PVolume; Status: TFileSystemStatus): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Io.BlockCache;

const
  { Block lists written by this driver. }
  DefaultBlockListSize = 4096;
  BlockInfoSize = SizeOf(TJournalBlockInfo);
  BlockListFixedSize = 16;
  SkippedBlock = QWord($FFFFFFFFFFFFFFFF);

function JournalOf(Volume: PVolume): PHfsJournal; inline;
begin
  Result := PHfsJournal(HfsDataOf(Volume)^.Journal);
end;

{ --- Byte order --------------------------------------------------------- }

function Swap32(Value: LongWord): LongWord; inline;
begin
  Result := BigEndian32(Value);
end;

function Swap16(Value: Word): Word; inline;
begin
  Result := BigEndian16(Value);
end;

function Swap64(Value: QWord): QWord; inline;
begin
  Result := BigEndian64(Value);
end;

{ Journal fields to and from host order (little-endian machine). }
function Field32(Journal: PHfsJournal; Value: LongWord): LongWord; inline;
begin
  if Journal^.LittleEndian then
    Result := Value
  else
    Result := Swap32(Value);
end;

function Field16(Journal: PHfsJournal; Value: Word): Word; inline;
begin
  if Journal^.LittleEndian then
    Result := Value
  else
    Result := Swap16(Value);
end;

function Field64(Journal: PHfsJournal; Value: QWord): QWord; inline;
begin
  if Journal^.LittleEndian then
    Result := Value
  else
    Result := Swap64(Value);
end;

{ --- The header ---------------------------------------------------------- }

function ReadJournalHeader(Volume: PVolume; Journal: PHfsJournal): TFileSystemStatus;
var
  Header: TJournalHeader;
  Stored: LongWord;
begin
  if not ReadVolumeBytes(Volume, Journal^.Offset, SizeOf(Header), @Header) then
    Exit(StatusIoError);
  if (Header.Magic = JournalHeaderMagic) and (Header.Endian = JournalEndianMagic) then
    Journal^.LittleEndian := True
  else if (Swap32(Header.Magic) = JournalHeaderMagic) and (Swap32(Header.Endian) = JournalEndianMagic) then
    Journal^.LittleEndian := False
  else
    Exit(StatusCorrupted);
  Stored := Field32(Journal, Header.Checksum);
  Header.Checksum := 0;
  if JournalChecksum(@Header, JournalHeaderChecksumSize) <> Stored then
    Exit(StatusCorrupted);
  Journal^.Start := Field64(Journal, Header.Start);
  Journal^.Finish := Field64(Journal, Header.Finish);
  Journal^.HeaderSize := Field32(Journal, Header.HeaderSize);
  Journal^.BlockListSize := Field32(Journal, Header.BlockListHeaderSize);
  if Field64(Journal, Header.Size) <> Journal^.Size then
    Exit(StatusCorrupted);
  if (Journal^.HeaderSize < 512) or (Journal^.HeaderSize > 65536) or
     ((Journal^.HeaderSize and (Journal^.HeaderSize - 1)) <> 0) or
     (Journal^.BlockListSize < Journal^.HeaderSize) or (Journal^.BlockListSize > 1024 * 1024) or
     (Journal^.BlockListSize mod 512 <> 0) or (Journal^.Size <= QWord(Journal^.HeaderSize) + Journal^.BlockListSize) or
     (Journal^.Start < Journal^.HeaderSize) or (Journal^.Start >= Journal^.Size) or
     (Journal^.Finish < Journal^.HeaderSize) or (Journal^.Finish >= Journal^.Size) then
    Exit(StatusCorrupted);
  Result := StatusSuccess;
end;

function WriteJournalHeader(Volume: PVolume; Journal: PHfsJournal): Boolean;
var
  Sector: PByte;
  Header: PJournalHeader;
begin
  Sector := PByte(AllocateZeroedKernelMemory(Journal^.HeaderSize));
  if Sector = nil then
    Exit(False);
  { The rest of the sector is kept as it was. }
  Result := VolumeRead(Volume, Journal^.Offset, Journal^.HeaderSize, Sector);
  Header := PJournalHeader(Sector);
  Header^.Magic := Field32(Journal, JournalHeaderMagic);
  Header^.Endian := Field32(Journal, JournalEndianMagic);
  Header^.Start := Field64(Journal, Journal^.Start);
  Header^.Finish := Field64(Journal, Journal^.Finish);
  Header^.Size := Field64(Journal, Journal^.Size);
  Header^.BlockListHeaderSize := Field32(Journal, Journal^.BlockListSize);
  Header^.HeaderSize := Field32(Journal, Journal^.HeaderSize);
  Header^.Checksum := 0;
  Header^.Checksum := Field32(Journal, JournalChecksum(Sector, JournalHeaderChecksumSize));
  Result := Result and VolumeWrite(Volume, Journal^.Offset, Journal^.HeaderSize, Sector);
  FreeKernelMemory(Sector);
end;

function OpenJournal(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Info: TJournalInfoBlock;
  Journal: PHfsJournal;
  Flags: LongWord;
  InfoBlock: LongWord;
begin
  Hfs := HfsDataOf(Volume);
  InfoBlock := BigEndian32(Hfs^.Header.JournalInfoBlock);
  if (InfoBlock = 0) or (InfoBlock >= Hfs^.TotalBlocks) then
    Exit(StatusCorrupted);
  if not ReadVolumeBytes(Volume, BlockOffset(Hfs, InfoBlock), SizeOf(Info), @Info) then
    Exit(StatusIoError);
  Flags := BigEndian32(Info.Flags);
  if ((Flags and JournalOnOtherDevice) <> 0) or ((Flags and JournalInFileSystem) = 0) then
    Exit(StatusUnsupported);
  Journal := PHfsJournal(AllocateZeroedKernelMemory(SizeOf(THfsJournal)));
  if Journal = nil then
    Exit(StatusOutOfMemory);
  Journal^.InfoBlockOffset := BlockOffset(Hfs, InfoBlock);
  { The journal's offset counts from the start of the HFS+ volume. }
  Journal^.Offset := Hfs^.VolumeStart + BigEndian64(Info.Offset);
  Journal^.Size := BigEndian64(Info.Size);
  Journal^.NeedsInitialization := (Flags and JournalNeedsInitialization) <> 0;
  if (Journal^.Size < 64 * 1024) or (BigEndian64(Info.Offset) + Journal^.Size > Hfs^.VolumeBytes) then
  begin
    FreeKernelMemory(Journal);
    Exit(StatusCorrupted);
  end;
  Hfs^.Journal := Journal;
  if Journal^.NeedsInitialization then
  begin
    Journal^.LittleEndian := True;
    Journal^.HeaderSize := 512;
    Journal^.BlockListSize := DefaultBlockListSize;
    Journal^.Start := Journal^.HeaderSize;
    Journal^.Finish := Journal^.HeaderSize;
    Exit(StatusSuccess);
  end;
  Result := ReadJournalHeader(Volume, Journal);
  if Result <> StatusSuccess then
    CloseJournal(Volume);
end;

procedure CloseJournal(Volume: PVolume);
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  FreeKernelMemory(Hfs^.Journal);
  Hfs^.Journal := nil;
end;

function JournalHasTransactions(Volume: PVolume): Boolean;
var
  Journal: PHfsJournal;
begin
  Journal := JournalOf(Volume);
  Result := (Journal <> nil) and not Journal^.NeedsInitialization and (Journal^.Start <> Journal^.Finish);
end;

{ --- The circular buffer -------------------------------------------------- }

{ Reads Length bytes of the buffer at Position, wrapping past its end;
  Position moves past them. }
function ReadCircular(Volume: PVolume; Journal: PHfsJournal; var Position: QWord; Length: QWord;
  Buffer: PByte): Boolean;
var
  Piece: QWord;
begin
  Result := True;
  while Length > 0 do
  begin
    if Position >= Journal^.Size then
      Position := Journal^.HeaderSize;
    Piece := Journal^.Size - Position;
    if Piece > Length then
      Piece := Length;
    { The journal itself is read as on disk, not through the overlay. }
    if not VolumeRead(Volume, Journal^.Offset + Position, Piece, Buffer) then
      Exit(False);
    Inc(Position, Piece);
    Inc(Buffer, Piece);
    Dec(Length, Piece);
  end;
  if Position >= Journal^.Size then
    Position := Journal^.HeaderSize;
end;

function WriteCircular(Volume: PVolume; Journal: PHfsJournal; var Position: QWord; Length: QWord;
  Buffer: PByte): Boolean;
var
  Piece: QWord;
begin
  Result := True;
  while Length > 0 do
  begin
    if Position >= Journal^.Size then
      Position := Journal^.HeaderSize;
    Piece := Journal^.Size - Position;
    if Piece > Length then
      Piece := Length;
    if not VolumeWrite(Volume, Journal^.Offset + Position, Piece, Buffer) then
      Exit(False);
    Inc(Position, Piece);
    Inc(Buffer, Piece);
    Dec(Length, Piece);
  end;
  if Position >= Journal^.Size then
    Position := Journal^.HeaderSize;
end;

{ --- Replay ----------------------------------------------------------------- }

function BlockListIsSound(Journal: PHfsJournal; List: PByte; out BlockCount: LongWord; out BytesUsed: LongWord): Boolean;
var
  Header: PBlockListHeader;
  Stored: LongWord;
  Copy: array[0..BlockListHeaderChecksumSize - 1] of Byte;
begin
  Header := PBlockListHeader(List);
  BlockCount := Field16(Journal, Header^.BlockCount);
  BytesUsed := Field32(Journal, Header^.BytesUsed);
  MoveMemory(@Copy[0], List, BlockListHeaderChecksumSize);
  PBlockListHeader(@Copy[0])^.Checksum := 0;
  Stored := Field32(Journal, Header^.Checksum);
  Result := (JournalChecksum(@Copy[0], BlockListHeaderChecksumSize) = Stored) and (BlockCount >= 1) and
    (BlockListFixedSize + QWord(BlockCount) * BlockInfoSize <= Journal^.BlockListSize) and
    (BytesUsed >= Journal^.BlockListSize) and (BytesUsed <= Journal^.Size - Journal^.HeaderSize);
end;

function ReplayJournal(Volume: PVolume; IntoMemory: Boolean): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Journal: PHfsJournal;
  List: PByte;
  Data: PByte;
  Position, ListStart: QWord;
  BlockCount, BytesUsed: LongWord;
  Index: Integer;
  Info: PJournalBlockInfo;
  Target: QWord;
  ByteCount: LongWord;
  Total: QWord;
  Steps: QWord;
  TransactionEnd: QWord;
begin
  Hfs := HfsDataOf(Volume);
  Journal := JournalOf(Volume);
  if not JournalHasTransactions(Volume) then
    Exit(StatusSuccess);
  List := PByte(AllocateKernelMemory(Journal^.BlockListSize));
  if List = nil then
    Exit(StatusOutOfMemory);
  Data := nil;
  Result := StatusSuccess;
  Position := Journal^.Start;
  TransactionEnd := Position;
  Steps := 0;
  while (Result = StatusSuccess) and (Position <> Journal^.Finish) do
  begin
    Inc(Steps);
    if Steps > Journal^.Size div 512 then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    ListStart := Position;
    if not ReadCircular(Volume, Journal, Position, Journal^.BlockListSize, List) then
    begin
      Result := StatusIoError;
      Break;
    end;
    { An unfinished block list ends what can be replayed. }
    if not BlockListIsSound(Journal, List, BlockCount, BytesUsed) then
      Break;
    Total := Journal^.BlockListSize;
    for Index := 1 to BlockCount - 1 do
    begin
      Info := PJournalBlockInfo(List + BlockListFixedSize + QWord(Index) * BlockInfoSize);
      Target := Field64(Journal, Info^.BlockNumber);
      ByteCount := Field32(Journal, Info^.ByteCount);
      Inc(Total, ByteCount);
      if (ByteCount = 0) or (ByteCount mod 512 <> 0) or (ByteCount > 1024 * 1024) or (Total > BytesUsed) then
      begin
        Result := StatusCorrupted;
        Break;
      end;
      Data := PByte(AllocateKernelMemory(ByteCount));
      if Data = nil then
      begin
        Result := StatusOutOfMemory;
        Break;
      end;
      if not ReadCircular(Volume, Journal, Position, ByteCount, Data) then
        Result := StatusIoError
      else if Target <> SkippedBlock then
      begin
        Target := Target * Journal^.HeaderSize;
        if Target + ByteCount > Hfs^.VolumeStart + Hfs^.VolumeBytes then
          Result := StatusCorrupted
        else if IntoMemory then
        begin
          if not AddPendingBytes(Volume, Target, ByteCount, Data) then
            Result := StatusUnsupported;
        end
        else if not VolumeWrite(Volume, Target, ByteCount, Data) then
          Result := StatusIoError;
      end;
      FreeKernelMemory(Data);
      Data := nil;
      if Result <> StatusSuccess then
        Break;
    end;
    if Result <> StatusSuccess then
      Break;
    { The next block list starts BytesUsed after this one. }
    Position := ListStart + BytesUsed;
    if Position >= Journal^.Size then
      Position := Position - Journal^.Size + Journal^.HeaderSize;
    if PJournalBlockInfo(List + BlockListFixedSize)^.Next = 0 then
      TransactionEnd := Position;
  end;
  FreeKernelMemory(List);
  if (Result = StatusSuccess) and not IntoMemory then
  begin
    if not FlushCachedDevice(Volume^.Device) then
      Exit(StatusIoError);
    Journal^.Start := TransactionEnd;
    Journal^.Finish := TransactionEnd;
    if not WriteJournalHeader(Volume, Journal) or not FlushCachedDevice(Volume^.Device) then
      Exit(StatusIoError);
  end;
end;

function PrepareJournalForWriting(Volume: PVolume): TFileSystemStatus;
var
  Journal: PHfsJournal;
  Info: TJournalInfoBlock;
begin
  Journal := JournalOf(Volume);
  if (Journal = nil) or not Journal^.NeedsInitialization then
    Exit(StatusSuccess);
  if not WriteJournalHeader(Volume, Journal) then
    Exit(StatusIoError);
  if not VolumeRead(Volume, Journal^.InfoBlockOffset, SizeOf(Info), @Info) then
    Exit(StatusIoError);
  Info.Flags := BigEndian32(BigEndian32(Info.Flags) and not LongWord(JournalNeedsInitialization));
  if not VolumeWrite(Volume, Journal^.InfoBlockOffset, SizeOf(Info), @Info) or
     not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  Journal^.NeedsInitialization := False;
  Result := StatusSuccess;
end;

{ --- Transactions ------------------------------------------------------------ }

{ Writes the pending blocks to the journal as one transaction. }
function WriteTransaction(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Journal: PHfsJournal;
  List: PByte;
  PerList: LongWord;
  Index: Integer;
  First, Count: LongWord;
  Bytes: QWord;
  Position: QWord;
  Total: QWord;
  Header: PBlockListHeader;
  Info: PJournalBlockInfo;
  Item: PPendingBlock;
  Room: QWord;
begin
  Hfs := HfsDataOf(Volume);
  Journal := JournalOf(Volume);
  PerList := (Journal^.BlockListSize - BlockListFixedSize) div BlockInfoSize - 1;
  { Everything must fit, with a sector to spare (a full buffer would
    read as an empty one). }
  Total := 0;
  First := 0;
  while First < Hfs^.Pending.Count do
  begin
    Inc(Total, Journal^.BlockListSize);
    Count := Hfs^.Pending.Count - First;
    if Count > PerList then
      Count := PerList;
    for Index := First to First + Count - 1 do
      Inc(Total, Hfs^.Pending.Items[Index].Length);
    Inc(First, Count);
  end;
  Room := Journal^.Size - Journal^.HeaderSize - Journal^.HeaderSize;
  if Total > Room then
    Exit(StatusNoSpace);
  List := PByte(AllocateKernelMemory(Journal^.BlockListSize));
  if List = nil then
    Exit(StatusOutOfMemory);
  Result := StatusSuccess;
  Position := Journal^.Finish;
  First := 0;
  while First < Hfs^.Pending.Count do
  begin
    Count := Hfs^.Pending.Count - First;
    if Count > PerList then
      Count := PerList;
    ZeroMemory(List, Journal^.BlockListSize);
    Header := PBlockListHeader(List);
    Bytes := Journal^.BlockListSize;
    for Index := First to First + Count - 1 do
    begin
      Item := @Hfs^.Pending.Items[Index];
      Info := PJournalBlockInfo(List + BlockListFixedSize + QWord(Index - First + 1) * BlockInfoSize);
      Info^.BlockNumber := Field64(Journal, Item^.DeviceOffset div Journal^.HeaderSize);
      Info^.ByteCount := Field32(Journal, Item^.Length);
      Inc(Bytes, Item^.Length);
    end;
    Header^.MaximumBlocks := Field16(Journal, Word(PerList + 1));
    Header^.BlockCount := Field16(Journal, Word(Count + 1));
    Header^.BytesUsed := Field32(Journal, LongWord(Bytes));
    if First + Count < Hfs^.Pending.Count then
      PJournalBlockInfo(List + BlockListFixedSize)^.Next := Field32(Journal, 1);
    Header^.Checksum := 0;
    Header^.Checksum := Field32(Journal, JournalChecksum(List, BlockListHeaderChecksumSize));
    if not WriteCircular(Volume, Journal, Position, Journal^.BlockListSize, List) then
      Result := StatusIoError;
    for Index := First to First + Count - 1 do
    begin
      if Result <> StatusSuccess then
        Break;
      Item := @Hfs^.Pending.Items[Index];
      if not WriteCircular(Volume, Journal, Position, Item^.Length, Item^.Data) then
        Result := StatusIoError;
    end;
    if Result <> StatusSuccess then
      Break;
    Inc(First, Count);
  end;
  FreeKernelMemory(List);
  if Result <> StatusSuccess then
    Exit;
  { The transaction is on disk before the header says so. }
  if not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  Journal^.Finish := Position;
  if not WriteJournalHeader(Volume, Journal) or not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  Result := StatusSuccess;
end;

{ Writes the pending blocks in place, then empties the journal. }
function CheckpointTransaction(Volume: PVolume): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Journal: PHfsJournal;
  Index: LongWord;
  Item: PPendingBlock;
begin
  Hfs := HfsDataOf(Volume);
  Journal := JournalOf(Volume);
  for Index := 1 to Hfs^.Pending.Count do
  begin
    Item := @Hfs^.Pending.Items[Index - 1];
    if not VolumeWrite(Volume, Item^.DeviceOffset, Item^.Length, Item^.Data) then
      Exit(StatusIoError);
  end;
  if not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  Journal^.Start := Journal^.Finish;
  if not WriteJournalHeader(Volume, Journal) or not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  Result := StatusSuccess;
end;

procedure BeginChange(Volume: PVolume);
var
  Hfs: PHfsVolume;
begin
  Hfs := HfsDataOf(Volume);
  Inc(Hfs^.ChangeDepth);
  if (Hfs^.ChangeDepth = 1) and (Hfs^.Journal <> nil) then
    Hfs^.InTransaction := True;
  { The volume a sync left marked unmounted is in use again. }
  if (Hfs^.ChangeDepth = 1) and Hfs^.MarkedCleanBySync then
  begin
    Hfs^.Header.Attributes := BigEndian32(BigEndian32(Hfs^.Header.Attributes) and
      not LongWord(VolumeUnmountedBit));
    Hfs^.HeaderChanged := True;
    Hfs^.MarkedCleanBySync := False;
  end;
end;

function FinishChange(Volume: PVolume; Status: TFileSystemStatus): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Written: TFileSystemStatus;
begin
  Result := Status;
  Hfs := HfsDataOf(Volume);
  if Hfs^.ChangeDepth > 0 then
    Dec(Hfs^.ChangeDepth);
  if Hfs^.ChangeDepth > 0 then
    Exit;
  if Hfs^.HeaderChanged and not WriteVolumeHeader(Volume) and (Result = StatusSuccess) then
    Result := StatusIoError;
  if not Hfs^.InTransaction then
    Exit;
  Hfs^.InTransaction := False;
  if Hfs^.Pending.Count = 0 then
    Exit;
  { What the call changed is written even when it failed part way: the
    driver changes the disk in steps that each leave it consistent. }
  Written := WriteTransaction(Volume);
  { A change too big for the journal is written in place alone: whole
    when the disk is not cut off part way. }
  if Written = StatusNoSpace then
    Written := StatusSuccess;
  if Written = StatusSuccess then
    Written := CheckpointTransaction(Volume);
  ClearPendingBlocks(Hfs^.Pending);
  if Written <> StatusSuccess then
  begin
    Hfs^.WriteRefusal := WriteRefusedDamaged;
    Volume^.IsReadOnly := True;
    Result := Written;
  end;
end;

end.
