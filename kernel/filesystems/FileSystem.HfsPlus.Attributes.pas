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
  Extended attributes of HFS+ (the attributes B-tree, TN1150 "Attributes
  File"): each a record keyed by the file's ID and the attribute's name,
  holding its value inline or describing a fork of its own (whose
  extents past the first eight are in further extent records of the
  same key).

  The VFS has no extended attributes yet (see TODO.md), so the driver
  reads them only for itself: com.apple.decmpfs of compressed files.
  Removing a file removes its attributes (FileSystem.HfsPlus.Write).
}
unit FileSystem.HfsPlus.Attributes;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.HfsPlus.Structures,
  FileSystem.HfsPlus.Volume;

const
  { The most of an attribute's value read into memory. }
  MaximumAttributeValue = 4 * 1024 * 1024;

{ Reads the attribute Name (ASCII) of file FileId: its value in a new
  heap block (Value, ValueLength). StatusNotFound if it has none. }
function ReadAttribute(Volume: PVolume; FileId: LongWord; Name: PChar; out Value: PByte;
  out ValueLength: LongWord): TFileSystemStatus;

{ Turns an ASCII attribute name into UTF-16 (host order). }
function AttributeNameUnits(Name: PChar; Units: PWord): LongWord;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  FileSystem.HfsPlus.BTrees;

function AttributeNameUnits(Name: PChar; Units: PWord): LongWord;
begin
  Result := 0;
  while (Name[Result] <> #0) and (Result < MaximumAttributeNameUnits) do
  begin
    Units[Result] := Ord(Name[Result]);
    Inc(Result);
  end;
end;

{ Reads a fork-held value: the fork of the record, and its further
  extents from the attribute records that follow. }
function ReadForkValue(Volume: PVolume; FileId: LongWord; Units: PWord; UnitCount: LongWord;
  ForkRecord: PAttributeFork; out Value: PByte; out ValueLength: LongWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Fork: THfsFork;
  Key: TAttributeKey;
  Buffer: PByte;
  Position: TTreePosition;
  RecordStart: PByte;
  RecordLength, KeySize: LongWord;
  Extents: PAttributeExtents;
  Index: Integer;
  Count: LongWord;
  Mapped: QWord;
begin
  Value := nil;
  ValueLength := 0;
  Hfs := HfsDataOf(Volume);
  InitializeFork(Fork, FileId, ForkData);
  if not TakeForkRecord(Fork, ForkRecord^.Fork) then
  begin
    FreeFork(Fork);
    Exit(StatusCorrupted);
  end;
  Result := StatusSuccess;
  Buffer := nil;
  while (Result = StatusSuccess) and (ForkMappedBlocks(Fork) < Fork.TotalBlocks) do
  begin
    if Buffer = nil then
      Buffer := AllocateNodeBuffer(Hfs^.Attributes);
    if Buffer = nil then
    begin
      Result := StatusOutOfMemory;
      Break;
    end;
    Mapped := ForkMappedBlocks(Fork);
    BuildAttributeKey(Key, FileId, Units, UnitCount, LongWord(Mapped));
    Result := SearchTree(Volume, Hfs^.Attributes, @Key, Buffer, Position);
    if (Result = StatusNotFound) or ((Result = StatusSuccess) and not Position.Found) then
      Result := StatusCorrupted;
    if Result <> StatusSuccess then
      Break;
    if not NodeRecord(Hfs^.Attributes, Buffer, Position.Index, RecordStart, RecordLength) or
       not RecordKeySize(Hfs^.Attributes, Buffer, RecordStart, RecordLength, KeySize) or
       (KeySize + SizeOf(TAttributeExtents) > RecordLength) then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    Extents := PAttributeExtents(RecordStart + KeySize);
    if BigEndian32(Extents^.RecordType) <> AttributeExtents then
    begin
      Result := StatusCorrupted;
      Break;
    end;
    for Index := 0 to MaximumExtentsPerRecord - 1 do
    begin
      Count := BigEndian32(Extents^.Extents[Index].BlockCount);
      if Count = 0 then
        Break;
      if (ForkMappedBlocks(Fork) + Count > Fork.TotalBlocks) or
         not AppendForkExtent(Fork, BigEndian32(Extents^.Extents[Index].StartBlock), Count) then
      begin
        Result := StatusCorrupted;
        Break;
      end;
    end;
    if (Result = StatusSuccess) and (ForkMappedBlocks(Fork) = Mapped) then
      Result := StatusCorrupted;
  end;
  FreeKernelMemory(Buffer);
  if (Result = StatusSuccess) and ((Fork.LogicalSize > MaximumAttributeValue) or
     (Fork.LogicalSize > QWord(Fork.TotalBlocks) shl Hfs^.BlockShift)) then
    Result := StatusUnsupported;
  if Result = StatusSuccess then
  begin
    Value := PByte(AllocateKernelMemory(Fork.LogicalSize + 1));
    if Value = nil then
      Result := StatusOutOfMemory
    else
      Result := ReadForkBytes(Volume, Fork, 0, Fork.LogicalSize, Value);
    if Result = StatusSuccess then
      ValueLength := LongWord(Fork.LogicalSize)
    else
    begin
      FreeKernelMemory(Value);
      Value := nil;
    end;
  end;
  FreeFork(Fork);
end;

function ReadAttribute(Volume: PVolume; FileId: LongWord; Name: PChar; out Value: PByte;
  out ValueLength: LongWord): TFileSystemStatus;
var
  Hfs: PHfsVolume;
  Units: array[0..MaximumAttributeNameUnits - 1] of Word;
  UnitCount: LongWord;
  Key: TAttributeKey;
  Buffer: PByte;
  Position: TTreePosition;
  RecordStart: PByte;
  RecordLength, KeySize: LongWord;
  InlineRecord: PAttributeInline;
  DataSize: LongWord;
begin
  Value := nil;
  ValueLength := 0;
  Hfs := HfsDataOf(Volume);
  if not Hfs^.HasAttributes then
    Exit(StatusNotFound);
  UnitCount := AttributeNameUnits(Name, @Units[0]);
  BuildAttributeKey(Key, FileId, @Units[0], UnitCount, 0);
  Buffer := AllocateNodeBuffer(Hfs^.Attributes);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := SearchTree(Volume, Hfs^.Attributes, @Key, Buffer, Position);
  if (Result = StatusSuccess) and not Position.Found then
    Result := StatusNotFound;
  if Result = StatusSuccess then
  begin
    if not NodeRecord(Hfs^.Attributes, Buffer, Position.Index, RecordStart, RecordLength) or
       not RecordKeySize(Hfs^.Attributes, Buffer, RecordStart, RecordLength, KeySize) or
       (KeySize + 4 > RecordLength) then
      Result := StatusCorrupted;
  end;
  if Result = StatusSuccess then
    case ReadBigEndian32(RecordStart + KeySize) of
      AttributeInlineData:
        begin
          InlineRecord := PAttributeInline(RecordStart + KeySize);
          DataSize := BigEndian32(InlineRecord^.DataSize);
          if KeySize + SizeOf(TAttributeInline) + DataSize > RecordLength then
            Result := StatusCorrupted
          else
          begin
            Value := PByte(AllocateKernelMemory(DataSize + 1));
            if Value = nil then
              Result := StatusOutOfMemory
            else
            begin
              MoveMemory(Value, RecordStart + KeySize + SizeOf(TAttributeInline), DataSize);
              ValueLength := DataSize;
            end;
          end;
        end;
      AttributeForkData:
        if KeySize + SizeOf(TAttributeFork) > RecordLength then
          Result := StatusCorrupted
        else
          Result := ReadForkValue(Volume, FileId, @Units[0], UnitCount, PAttributeFork(RecordStart + KeySize),
            Value, ValueLength);
    else
      Result := StatusCorrupted;
    end;
  FreeKernelMemory(Buffer);
end;

end.
