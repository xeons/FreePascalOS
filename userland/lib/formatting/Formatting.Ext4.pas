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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Making an ext4 volume on a block target.

  The blocks are laid out first (Formatting.BlockRuns): the superblock
  and descriptor copies of the sparse groups, then for each flexible
  group of 16 its block bitmaps, inode bitmaps and inode tables in a
  row at the start of its first group, the root folder and lost+found
  in group 0, and the journal from the middle group on (in as few runs
  as the copies in between allow). Then everything is written: the
  bitmaps, the reserved inodes 1-11, the folders, the journal, and last
  the descriptors and superblocks, so that a volume cut short does not
  look whole.

  The inode tables are not zeroed unless asked (or the target reads as
  zero, when they are known to be): each group's unused inode count
  says no inode past the first ones was ever used, which the checksums
  make trustworthy, and the descriptor's "zeroed" flag stays clear.
}
unit Formatting.Ext4;

{$mode objfpc}{$H+}
{$pointermath on}
{$modeswitch nestedprocvars}

interface

uses
  Formatting.Targets,
  Formatting.Options;

procedure CreateExt4(Target: TBlockTarget; const Options: TFormatOptions; out Report: TFormatReport);

implementation

uses
  SysUtils,
  Formatting.Bytes,
  Formatting.Identifiers,
  Formatting.BlockRuns,
  Formatting.Ext4Layout,
  Formatting.Ext4Records,
  Formatting.Ext4Inodes,
  Formatting.Ext4Journal;

type
  TJournalRuns = array of TBlockRun;

  TExt4Builder = class
  private
    FTarget: TBlockTarget;
    FGeometry: TExt4Geometry;
    FUsed: TBlockRuns;
    FFacts: TExt4VolumeFacts;
    FGroups: array of TExt4GroupFacts;
    FSeed: LongWord;
    FTablesZeroed: Boolean;
    FRootBlock: QWord;
    FLostAndFoundBlock: QWord;
    FLostAndFoundBlocks: LongWord;
    FJournalRuns: TJournalRuns;
    FJournalLeaf: QWord;
    FJournalBlockMap: array[0..59] of Byte;
    procedure WriteBlocks(Block: QWord; Buffer: PByte; Count: QWord);
    procedure LayOutGroups;
    procedure LayOutJournal;
    procedure CountGroups;
    procedure WriteBitmaps;
    procedure WriteInodes;
    procedure WriteFolders;
    procedure WriteJournal;
    procedure WriteDescriptorsAndSuperblocks;
  public
    constructor Create(Target: TBlockTarget; const Options: TFormatOptions);
    destructor Destroy; override;
    procedure Build;
  end;

constructor TExt4Builder.Create(Target: TBlockTarget; const Options: TFormatOptions);
begin
  inherited Create;
  FTarget := Target;
  FGeometry := ComputeExt4Geometry(Target.SizeInBytes, Options.ClusterSize, not Options.WithoutJournal);
  FUsed := TBlockRuns.Create(FGeometry.FirstDataBlock, FGeometry.BlockCount);
  FFacts.Uuid := NewVolumeUuid;
  FFacts.HashSeed := NewVolumeUuid;
  FFacts.VolumeLabel := Options.VolumeLabel;
  FFacts.Time := FormatTime(Options);
  FFacts.HasJournal := FGeometry.JournalBlocks > 0;
  FSeed := Ext4ChecksumSeed(FFacts.Uuid);
  FTablesZeroed := Options.ZeroInodeTables or Target.ReadsAsZero;
  if Length(Options.VolumeLabel) > 16 then
    raise EFormatError.Create('an ext4 label has at most 16 bytes');
  SetLength(FGroups, FGeometry.GroupCount);
end;

destructor TExt4Builder.Destroy;
begin
  FUsed.Free;
  inherited Destroy;
end;

procedure TExt4Builder.WriteBlocks(Block: QWord; Buffer: PByte; Count: QWord);
begin
  FTarget.WriteAt(Block * FGeometry.BlockSize, Buffer, Count * FGeometry.BlockSize);
end;

procedure TExt4Builder.LayOutGroups;
var
  Group, Index: Integer;
  FlexFirst, InFlex: LongWord;
  BlockBitmaps, InodeBitmaps, InodeTables: QWord;
begin
  for Group := 0 to FGeometry.GroupCount - 1 do
    if Ext4GroupHasSuperblock(Group) then
      FUsed.Take(Ext4GroupFirstBlock(FGeometry, Group), 1 + FGeometry.DescriptorBlocks);

  FlexFirst := 0;
  while FlexFirst < FGeometry.GroupCount do
  begin
    InFlex := FGeometry.GroupCount - FlexFirst;
    if InFlex > FGeometry.FlexGroupSize then
      InFlex := FGeometry.FlexGroupSize;
    BlockBitmaps := FUsed.TakeRun(Ext4GroupFirstBlock(FGeometry, FlexFirst), InFlex);
    InodeBitmaps := FUsed.TakeRun(BlockBitmaps + InFlex, InFlex);
    InodeTables := FUsed.TakeRun(InodeBitmaps + InFlex, QWord(InFlex) * FGeometry.InodeTableBlocks);
    for Index := 0 to InFlex - 1 do
    begin
      FGroups[FlexFirst + Index].BlockBitmap := BlockBitmaps + Index;
      FGroups[FlexFirst + Index].InodeBitmap := InodeBitmaps + Index;
      FGroups[FlexFirst + Index].InodeTable := InodeTables + QWord(Index) * FGeometry.InodeTableBlocks;
    end;
    Inc(FlexFirst, InFlex);
  end;

  FRootBlock := FUsed.TakeRun(Ext4GroupFirstBlock(FGeometry, 0), 1);
  FLostAndFoundBlocks := Ext4LostAndFoundBytes div FGeometry.BlockSize;
  FLostAndFoundBlock := FUsed.TakeRun(FRootBlock + 1, FLostAndFoundBlocks);
end;

procedure TExt4Builder.LayOutJournal;
var
  Left, Start, First, Count: QWord;
begin
  FJournalRuns := nil;
  FJournalLeaf := 0;
  if not FFacts.HasJournal then
    Exit;
  Left := FGeometry.JournalBlocks;
  Start := Ext4GroupFirstBlock(FGeometry, FGeometry.GroupCount div 2);
  while Left > 0 do
  begin
    if not FUsed.FindFree(Start, Left, First, Count) then
      raise EFormatError.Create('no room for the journal');
    FUsed.Take(First, Count);
    SetLength(FJournalRuns, Length(FJournalRuns) + 1);
    FJournalRuns[High(FJournalRuns)].First := First;
    FJournalRuns[High(FJournalRuns)].Count := Count;
    Dec(Left, Count);
    Start := First + Count;
  end;
  if Ext4ExtentCount(FJournalRuns) > Ext4ExtentsInInode then
    FJournalLeaf := FUsed.TakeRun(FJournalRuns[0].First, 1);
end;

procedure TExt4Builder.CountGroups;
var
  Group: Integer;
  GroupBlocks: LongWord;
begin
  FFacts.FreeBlocks := 0;
  for Group := 0 to FGeometry.GroupCount - 1 do
  begin
    GroupBlocks := Ext4GroupBlockCount(FGeometry, Group);
    FGroups[Group].FreeBlocks := GroupBlocks -
      LongWord(FUsed.CountUsed(Ext4GroupFirstBlock(FGeometry, Group), GroupBlocks));
    Inc(FFacts.FreeBlocks, FGroups[Group].FreeBlocks);
    FGroups[Group].FreeInodes := FGeometry.InodesPerGroup;
    FGroups[Group].UnusedInodes := FGeometry.InodesPerGroup;
    if FTablesZeroed then
      FGroups[Group].Flags := Ext4GroupInodeTableZeroed;
  end;
  Dec(FGroups[0].FreeInodes, Ext4FirstInode);
  Dec(FGroups[0].UnusedInodes, Ext4FirstInode);
  FGroups[0].UsedDirectories := 2;
  FFacts.FreeInodes := FGeometry.InodesPerGroup * FGeometry.GroupCount - Ext4FirstInode;
end;

procedure TExt4Builder.WriteBitmaps;
var
  Bitmap: array of Byte;
  Group: Integer;
  GroupFirst: QWord;
  Bit: Integer;
  GroupBlocks: LongWord;

  procedure MarkUsed(First, Count: QWord);
  var
    Index: QWord;
  begin
    Index := First - GroupFirst;
    while Index < First - GroupFirst + Count do
    begin
      Bitmap[Index shr 3] := Bitmap[Index shr 3] or (1 shl (Index and 7));
      Inc(Index);
    end;
  end;

begin
  SetLength(Bitmap, FGeometry.BlockSize);
  for Group := 0 to FGeometry.GroupCount - 1 do
  begin
    GroupFirst := Ext4GroupFirstBlock(FGeometry, Group);
    GroupBlocks := Ext4GroupBlockCount(FGeometry, Group);
    FillChar(Bitmap[0], FGeometry.BlockSize, 0);
    FUsed.VisitUsed(GroupFirst, GroupBlocks, @MarkUsed);
    { Past the volume's end the last group's bits are set. }
    for Bit := GroupBlocks to FGeometry.BlockSize * 8 - 1 do
      Bitmap[Bit shr 3] := Bitmap[Bit shr 3] or (1 shl (Bit and 7));
    FGroups[Group].BlockBitmapChecksum := Ext4BitmapChecksum(FSeed, @Bitmap[0], FGeometry.BlocksPerGroup div 8);
    WriteBlocks(FGroups[Group].BlockBitmap, @Bitmap[0], 1);

    FillChar(Bitmap[0], FGeometry.BlockSize, 0);
    if Group = 0 then
      for Bit := 0 to Ext4FirstInode - 1 do
        Bitmap[Bit shr 3] := Bitmap[Bit shr 3] or (1 shl (Bit and 7));
    for Bit := FGeometry.InodesPerGroup to FGeometry.BlockSize * 8 - 1 do
      Bitmap[Bit shr 3] := Bitmap[Bit shr 3] or (1 shl (Bit and 7));
    FGroups[Group].InodeBitmapChecksum := Ext4BitmapChecksum(FSeed, @Bitmap[0], FGeometry.InodesPerGroup div 8);
    WriteBlocks(FGroups[Group].InodeBitmap, @Bitmap[0], 1);
  end;
end;

procedure TExt4Builder.WriteInodes;
var
  Table: array of Byte;
  Leaf: array of Byte;
  TableBlocks: LongWord;
  Group: Integer;
  Inode: LongWord;
  Fields: TExt4InodeFields;
  Slot: PByte;
  Runs: array of TBlockRun;
  SectorsPerBlock: QWord;
begin
  if FTablesZeroed and not FTarget.ReadsAsZero then
    for Group := 0 to FGeometry.GroupCount - 1 do
      FTarget.WriteZeros(FGroups[Group].InodeTable * FGeometry.BlockSize,
        QWord(FGeometry.InodeTableBlocks) * FGeometry.BlockSize);

  TableBlocks := LongWord(DivideRoundingUp(QWord(Ext4FirstInode) * Ext4InodeSize, FGeometry.BlockSize));
  SetLength(Table, TableBlocks * FGeometry.BlockSize);
  FillChar(Table[0], Length(Table), 0);
  SetLength(Leaf, FGeometry.BlockSize);
  SectorsPerBlock := FGeometry.BlockSize div 512;
  for Inode := 1 to Ext4FirstInode do
  begin
    Fields := Default(TExt4InodeFields);
    Runs := nil;
    case Inode of
      1:
        Fields.Time := FFacts.Time;
      Ext4RootInode:
        begin
          Fields.Mode := Ext4ModeDirectory or &755;
          Fields.LinksCount := 3;
          Fields.SizeInBytes := FGeometry.BlockSize;
          SetLength(Runs, 1);
          Runs[0].First := FRootBlock;
          Runs[0].Count := 1;
        end;
      Ext4JournalInode:
        if FFacts.HasJournal then
        begin
          Fields.Mode := Ext4ModeRegular or &600;
          Fields.LinksCount := 1;
          Fields.SizeInBytes := QWord(FGeometry.JournalBlocks) * FGeometry.BlockSize;
          Runs := Copy(FJournalRuns);
        end;
      Ext4LostAndFoundInode:
        begin
          Fields.Mode := Ext4ModeDirectory or &700;
          Fields.LinksCount := 2;
          Fields.SizeInBytes := QWord(FLostAndFoundBlocks) * FGeometry.BlockSize;
          SetLength(Runs, 1);
          Runs[0].First := FLostAndFoundBlock;
          Runs[0].Count := FLostAndFoundBlocks;
        end;
    end;
    if Fields.Mode <> 0 then
    begin
      Fields.Time := FFacts.Time;
      Fields.SectorCount := (Fields.SizeInBytes div FGeometry.BlockSize) * SectorsPerBlock;
      if (Inode = Ext4JournalInode) and (FJournalLeaf <> 0) then
        Inc(Fields.SectorCount, SectorsPerBlock);
    end;
    Slot := @Table[(Inode - 1) * Ext4InodeSize];
    BuildExt4Inode(Fields, Runs, FJournalLeaf, @Leaf[0], FGeometry.BlockSize,
      Ext4InodeSeed(FSeed, Inode, 0), Slot);
    SealExt4Inode(FSeed, Inode, Slot);
    if Inode = Ext4JournalInode then
    begin
      Move(Slot[$28], FJournalBlockMap[0], 60);
      if FJournalLeaf <> 0 then
        WriteBlocks(FJournalLeaf, @Leaf[0], 1);
    end;
  end;
  WriteBlocks(FGroups[0].InodeTable, @Table[0], TableBlocks);
  Move(FJournalBlockMap[0], FFacts.JournalBlockMap[0], 60);
  FFacts.JournalSizeInBytes := QWord(FGeometry.JournalBlocks) * FGeometry.BlockSize;
end;

procedure TExt4Builder.WriteFolders;
var
  Block: array of Byte;
  Entries: array[0..2] of TExt4DirectoryEntry;
  Index: Integer;
  Seed: LongWord;
begin
  SetLength(Block, FGeometry.BlockSize);
  Entries[0].Inode := Ext4RootInode;
  Entries[0].Name := '.';
  Entries[0].FileType := Ext4FileTypeDirectory;
  Entries[1].Inode := Ext4RootInode;
  Entries[1].Name := '..';
  Entries[1].FileType := Ext4FileTypeDirectory;
  Entries[2].Inode := Ext4LostAndFoundInode;
  Entries[2].Name := 'lost+found';
  Entries[2].FileType := Ext4FileTypeDirectory;
  BuildExt4DirectoryBlock(Entries, FGeometry.BlockSize, Ext4InodeSeed(FSeed, Ext4RootInode, 0), @Block[0]);
  WriteBlocks(FRootBlock, @Block[0], 1);

  Seed := Ext4InodeSeed(FSeed, Ext4LostAndFoundInode, 0);
  Entries[0].Inode := Ext4LostAndFoundInode;
  BuildExt4DirectoryBlock(Slice(Entries, 2), FGeometry.BlockSize, Seed, @Block[0]);
  WriteBlocks(FLostAndFoundBlock, @Block[0], 1);
  BuildExt4DirectoryBlock([], FGeometry.BlockSize, Seed, @Block[0]);
  for Index := 1 to FLostAndFoundBlocks - 1 do
    WriteBlocks(FLostAndFoundBlock + Index, @Block[0], 1);
end;

procedure TExt4Builder.WriteJournal;
var
  Block: array of Byte;
  Index: Integer;
begin
  if not FFacts.HasJournal then
    Exit;
  { Old contents could pass for transactions: zeroed, but for the
    superblock written over its first block. }
  for Index := 0 to High(FJournalRuns) do
    FTarget.WriteZeros(FJournalRuns[Index].First * FGeometry.BlockSize,
      FJournalRuns[Index].Count * FGeometry.BlockSize);
  SetLength(Block, FGeometry.BlockSize);
  BuildJournalSuperblock(FGeometry.BlockSize, FGeometry.JournalBlocks, FFacts.Uuid, @Block[0]);
  WriteBlocks(FJournalRuns[0].First, @Block[0], 1);
end;

procedure TExt4Builder.WriteDescriptorsAndSuperblocks;
var
  Descriptors: array of Byte;
  Superblock: array of Byte;
  Group: Integer;
  First: QWord;
begin
  SetLength(Descriptors, QWord(FGeometry.DescriptorBlocks) * FGeometry.BlockSize);
  FillChar(Descriptors[0], Length(Descriptors), 0);
  for Group := 0 to FGeometry.GroupCount - 1 do
    BuildExt4Descriptor(FGroups[Group], FSeed, Group, @Descriptors[QWord(Group) * Ext4DescriptorSize]);

  SetLength(Superblock, FGeometry.BlockSize);
  for Group := FGeometry.GroupCount - 1 downto 0 do
  begin
    if not Ext4GroupHasSuperblock(Group) then
      Continue;
    First := Ext4GroupFirstBlock(FGeometry, Group);
    WriteBlocks(First + 1, @Descriptors[0], FGeometry.DescriptorBlocks);
    FillChar(Superblock[0], FGeometry.BlockSize, 0);
    if Group = 0 then
    begin
      { The first 1024 bytes are left for a boot sector: zeroed, so no
        other format's signature stays. }
      FTarget.WriteZeros(0, Ext4SuperblockOffset);
      BuildExt4Superblock(FGeometry, FFacts, Group, @Superblock[0]);
      FTarget.WriteAt(Ext4SuperblockOffset, @Superblock[0], Ext4SuperblockSize);
      { The rest of a 2 or 4 KiB block 0 belongs to no one. }
      if FGeometry.BlockSize > Ext4SuperblockOffset + Ext4SuperblockSize then
        FTarget.WriteZeros(Ext4SuperblockOffset + Ext4SuperblockSize,
          FGeometry.BlockSize - Ext4SuperblockOffset - Ext4SuperblockSize);
    end
    else
    begin
      BuildExt4Superblock(FGeometry, FFacts, Group, @Superblock[0]);
      WriteBlocks(First, @Superblock[0], 1);
    end;
  end;
end;

procedure TExt4Builder.Build;
begin
  LayOutGroups;
  LayOutJournal;
  CountGroups;
  WriteBitmaps;
  WriteInodes;
  WriteFolders;
  WriteJournal;
  FTarget.Flush;
  WriteDescriptorsAndSuperblocks;
  FTarget.Flush;
end;

procedure CreateExt4(Target: TBlockTarget; const Options: TFormatOptions; out Report: TFormatReport);
var
  Builder: TExt4Builder;
begin
  Builder := TExt4Builder.Create(Target, Options);
  try
    Builder.Build;
    Report := Default(TFormatReport);
    Report.Kind := FileSystemExt4;
    Report.FormatName := 'ext4';
    Report.VolumeLabel := Options.VolumeLabel;
    Report.Identifier := UuidToText(Builder.FFacts.Uuid);
    Report.BytesUsed := Builder.FGeometry.BlockCount * Builder.FGeometry.BlockSize;
    Report.ClusterSize := Builder.FGeometry.BlockSize;
    Report.ClusterCount := Builder.FGeometry.BlockCount;
    Report.InodeCount := QWord(Builder.FGeometry.InodesPerGroup) * Builder.FGeometry.GroupCount;
    Report.GroupCount := Builder.FGeometry.GroupCount;
    Report.JournalBlocks := Builder.FGeometry.JournalBlocks;
  finally
    Builder.Free;
  end;
end;

end.
