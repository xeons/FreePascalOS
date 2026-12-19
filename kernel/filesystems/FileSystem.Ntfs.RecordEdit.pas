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
  Changing MFT records in memory: new records, attributes added,
  removed and resized (the ones after them moved along), resident
  values resized, non-resident attributes given new run lists and
  sizes, and resident attributes made non-resident.

  Attributes stay in the order NTFS wants (by type, then name, as
  ntfs-3g's attrib.c keeps them); every new one gets the record's next
  instance number. Nothing here reads or writes the disk: the caller
  writes the record (FileSystem.Ntfs.Volume.WriteMftRecord). A change
  that does not fit in the record fails with StatusNoSpace and leaves
  the record as it was.
}
unit FileSystem.Ntfs.RecordEdit;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.Volume;

{ Makes Buffer a fresh record in use (no attributes): Sequence is its
  sequence number, IsDirectory sets the directory flag. }
procedure FormatRecord(Volume: PVolume; Buffer: PByte; RecordNumber: QWord; Sequence: Word; IsDirectory: Boolean);

{ Free bytes left in the record. }
function RecordFreeSpace(Buffer: PByte): LongWord;

{ Adds a resident attribute with a value of ValueLength bytes (zeroed,
  or copied from Value) at its place in the order; Attribute is it. }
function InsertResidentAttribute(Buffer: PByte; AttributeType: LongWord; Name: PWord; NameLength: Byte;
  Value: Pointer; ValueLength: LongWord; out Attribute: PAttributeHeader): TFileSystemStatus;

{ Removes an attribute. }
procedure RemoveAttribute(Buffer: PByte; Attribute: PAttributeHeader);

{ Gives an attribute a new length (a multiple of 8), moving the ones
  after it. The bytes added are zeroed. }
function ResizeAttribute(Buffer: PByte; Attribute: PAttributeHeader; NewLength: LongWord): TFileSystemStatus;

{ Gives a resident attribute's value a new length (the bytes added are
  zeroed). }
function ResizeResidentValue(Buffer: PByte; Attribute: PAttributeHeader; NewValueLength: LongWord): TFileSystemStatus;

{ Writes a non-resident attribute's run list (the runs from LowestVcn
  on) and sizes from Stream. }
function StoreRuns(Volume: PVolume; Buffer: PByte; Attribute: PAttributeHeader;
  constref Stream: TNtfsStream): TFileSystemStatus;

{ Replaces a resident attribute by a non-resident one described by
  Stream (same type, name, flags and instance); Attribute then points at
  the new one. }
function MakeNonResident(Volume: PVolume; Buffer: PByte; var Attribute: PAttributeHeader;
  constref Stream: TNtfsStream): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  FileSystem.Ntfs.RunLists;

function Align8(Value: LongWord): LongWord; inline;
begin
  Result := (Value + 7) and not LongWord(7);
end;

procedure FormatRecord(Volume: PVolume; Buffer: PByte; RecordNumber: QWord; Sequence: Word; IsDirectory: Boolean);
var
  Ntfs: PNtfsVolume;
  Header: PFileRecordHeader;
  Size: LongWord;
  OldUsn: Word;
begin
  Ntfs := NtfsDataOf(Volume);
  Size := Ntfs^.MftRecordSize;
  Header := PFileRecordHeader(Buffer);
  { Keep counting the update sequence number of an old record. }
  OldUsn := 0;
  if (Header^.Magic = RecordMagicFile) and (Header^.UpdateSequenceOffset = $30) then
    OldUsn := PWord(@Buffer[$30])^;
  ZeroMemory(Buffer, Size);
  Header^.Magic := RecordMagicFile;
  Header^.UpdateSequenceOffset := $30;
  Header^.UpdateSequenceCount := Word(Size div UpdateSequenceStride + 1);
  Header^.SequenceNumber := Sequence;
  Header^.LinkCount := 0;
  Header^.AttributesOffset := Align8($30 + 2 * Header^.UpdateSequenceCount);
  Header^.Flags := RecordFlagInUse;
  if IsDirectory then
    Header^.Flags := Header^.Flags or RecordFlagDirectory;
  Header^.BytesAllocated := Size;
  Header^.BaseRecord := 0;
  Header^.NextAttributeInstance := 0;
  Header^.RecordNumber := LongWord(RecordNumber);
  PWord(@Buffer[$30])^ := OldUsn;
  PLongWord(@Buffer[Header^.AttributesOffset])^ := AttributeEnd;
  Header^.BytesInUse := Header^.AttributesOffset + 8;
end;

function RecordFreeSpace(Buffer: PByte): LongWord;
var
  Header: PFileRecordHeader;
begin
  Header := PFileRecordHeader(Buffer);
  if Header^.BytesInUse >= Header^.BytesAllocated then
    Exit(0);
  Result := Header^.BytesAllocated - Header^.BytesInUse;
end;

{ Moves everything from Offset to the end of the used part by Delta
  bytes (positive: towards the end). }
function ShiftTail(Buffer: PByte; Offset: LongWord; Delta: LongInt): TFileSystemStatus;
var
  Header: PFileRecordHeader;
  NewInUse: Int64;
begin
  Header := PFileRecordHeader(Buffer);
  NewInUse := Int64(Header^.BytesInUse) + Delta;
  if NewInUse > Header^.BytesAllocated then
    Exit(StatusNoSpace);
  MoveMemory(@Buffer[Int64(Offset) + Delta], @Buffer[Offset], Header^.BytesInUse - Offset);
  if Delta > 0 then
    ZeroMemory(@Buffer[Offset], LongWord(Delta));
  Header^.BytesInUse := LongWord(NewInUse);
  Result := StatusSuccess;
end;

{ Where an attribute (Type, Name) goes: before the first attribute that
  sorts after it. }
function InsertionOffset(Buffer: PByte; AttributeType: LongWord; Name: PWord; NameLength: Byte): LongWord;
var
  Attribute: PAttributeHeader;
  Corrupt: Boolean;
  Names: Integer;
  Index: LongWord;
  OtherName: PWord;
begin
  Attribute := FirstAttribute(Buffer, Corrupt);
  while Attribute <> nil do
  begin
    if Attribute^.AttributeType > AttributeType then
      Break;
    if Attribute^.AttributeType = AttributeType then
    begin
      { Binary order of the names, shorter first on a common start. }
      OtherName := AttributeName(Attribute);
      Names := 0;
      Index := 0;
      while (Names = 0) and (Index < NameLength) and (Index < Attribute^.NameLength) do
      begin
        if Name[Index] < OtherName[Index] then
          Names := -1
        else if Name[Index] > OtherName[Index] then
          Names := 1;
        Inc(Index);
      end;
      if (Names = 0) and (NameLength < Attribute^.NameLength) then
        Names := -1;
      if Names < 0 then
        Break;
    end;
    Attribute := NextAttribute(Buffer, Attribute, Corrupt);
  end;
  if Attribute = nil then
    { Before the end marker. }
    Result := PFileRecordHeader(Buffer)^.BytesInUse - 8
  else
    Result := LongWord(PByte(Attribute) - Buffer);
end;

function InsertResidentAttribute(Buffer: PByte; AttributeType: LongWord; Name: PWord; NameLength: Byte;
  Value: Pointer; ValueLength: LongWord; out Attribute: PAttributeHeader): TFileSystemStatus;
var
  Header: PFileRecordHeader;
  Offset: LongWord;
  NameBytes: LongWord;
  ValueOffset: LongWord;
  Length: LongWord;
  Resident: PResidentAttribute;
begin
  Attribute := nil;
  Header := PFileRecordHeader(Buffer);
  NameBytes := LongWord(NameLength) * 2;
  ValueOffset := Align8(SizeOf(TResidentAttribute) + NameBytes);
  Length := Align8(ValueOffset + ValueLength);
  Offset := InsertionOffset(Buffer, AttributeType, Name, NameLength);
  Result := ShiftTail(Buffer, Offset, LongInt(Length));
  if Result <> StatusSuccess then
    Exit;
  Resident := PResidentAttribute(@Buffer[Offset]);
  Resident^.Header.AttributeType := AttributeType;
  Resident^.Header.Length := Length;
  Resident^.Header.NonResident := 0;
  Resident^.Header.NameLength := NameLength;
  Resident^.Header.NameOffset := SizeOf(TResidentAttribute);
  Resident^.Header.Flags := 0;
  Resident^.Header.Instance := Header^.NextAttributeInstance;
  Header^.NextAttributeInstance := Header^.NextAttributeInstance + 1;
  Resident^.ValueLength := ValueLength;
  Resident^.ValueOffset := Word(ValueOffset);
  if NameBytes > 0 then
    CopyMemory(@Buffer[Offset + SizeOf(TResidentAttribute)], Name, NameBytes);
  if (Value <> nil) and (ValueLength > 0) then
    CopyMemory(@Buffer[Offset + ValueOffset], Value, ValueLength);
  Attribute := @Resident^.Header;
end;

procedure RemoveAttribute(Buffer: PByte; Attribute: PAttributeHeader);
var
  Offset: LongWord;
begin
  Offset := LongWord(PByte(Attribute) - Buffer);
  ShiftTail(Buffer, Offset + Attribute^.Length, -LongInt(Attribute^.Length));
end;

function ResizeAttribute(Buffer: PByte; Attribute: PAttributeHeader; NewLength: LongWord): TFileSystemStatus;
var
  Offset: LongWord;
  OldLength: LongWord;
begin
  NewLength := Align8(NewLength);
  OldLength := Attribute^.Length;
  if NewLength = OldLength then
    Exit(StatusSuccess);
  Offset := LongWord(PByte(Attribute) - Buffer);
  Result := ShiftTail(Buffer, Offset + OldLength, LongInt(NewLength) - LongInt(OldLength));
  if Result = StatusSuccess then
    Attribute^.Length := NewLength;
end;

function ResizeResidentValue(Buffer: PByte; Attribute: PAttributeHeader; NewValueLength: LongWord): TFileSystemStatus;
var
  Resident: PResidentAttribute;
  OldValueLength: LongWord;
begin
  Resident := PResidentAttribute(Attribute);
  OldValueLength := Resident^.ValueLength;
  Result := ResizeAttribute(Buffer, Attribute, Resident^.ValueOffset + NewValueLength);
  if Result <> StatusSuccess then
    Exit;
  if NewValueLength > OldValueLength then
    ZeroMemory(PByte(Attribute) + Resident^.ValueOffset + OldValueLength, NewValueLength - OldValueLength);
  Resident^.ValueLength := NewValueLength;
end;

{ The offset of the mapping pairs in a non-resident attribute with
  NameLength units of name (after the compressed size for compressed
  and sparse ones). }
function PairsOffset(NameLength: Byte; HasCompressedSize: Boolean): LongWord;
begin
  if HasCompressedSize then
    Result := Align8(SizeOf(TNonResidentAttribute) + LongWord(NameLength) * 2)
  else
    Result := Align8(SizeOf(TNonResidentAttribute) - 8 + LongWord(NameLength) * 2);
end;

{ Whether a non-resident attribute has the compressed size field (only
  compressed and sparse ones do: in others a name may sit there). }
function HasCompressedSizeField(Attribute: PNonResidentAttribute): Boolean;
begin
  Result := ((Attribute^.Header.Flags and (AttributeFlagCompressionMask or AttributeFlagSparse)) <> 0) and
    (Attribute^.MappingPairsOffset >= SizeOf(TNonResidentAttribute)) and
    ((Attribute^.Header.NameLength = 0) or (Attribute^.Header.NameOffset >= SizeOf(TNonResidentAttribute)));
end;

procedure StoreSizes(Attribute: PNonResidentAttribute; constref Stream: TNtfsStream);
begin
  Attribute^.AllocatedSize := Stream.AllocatedSize;
  Attribute^.DataSize := Stream.DataSize;
  Attribute^.InitializedSize := Stream.InitializedSize;
  if HasCompressedSizeField(Attribute) then
    Attribute^.CompressedSize := Stream.CompressedSize;
end;

function StoreRuns(Volume: PVolume; Buffer: PByte; Attribute: PAttributeHeader;
  constref Stream: TNtfsStream): TFileSystemStatus;
var
  NonResident: PNonResidentAttribute;
  PairsSize: LongWord;
  EndVcn: QWord;
begin
  NonResident := PNonResidentAttribute(Attribute);
  PairsSize := MappingPairsSize(Stream.Runs, NonResident^.LowestVcn);
  Result := ResizeAttribute(Buffer, Attribute, NonResident^.MappingPairsOffset + PairsSize);
  if Result <> StatusSuccess then
    Exit;
  ZeroMemory(PByte(Attribute) + NonResident^.MappingPairsOffset, Attribute^.Length - NonResident^.MappingPairsOffset);
  EncodeMappingPairs(Stream.Runs, NonResident^.LowestVcn, PByte(Attribute) + NonResident^.MappingPairsOffset,
    Attribute^.Length - NonResident^.MappingPairsOffset);
  EndVcn := RunListEnd(Stream.Runs);
  if EndVcn = 0 then
    NonResident^.HighestVcn := High(QWord)
  else
    NonResident^.HighestVcn := EndVcn - 1;
  StoreSizes(NonResident, Stream);
end;

function MakeNonResident(Volume: PVolume; Buffer: PByte; var Attribute: PAttributeHeader;
  constref Stream: TNtfsStream): TFileSystemStatus;
var
  Offset: LongWord;
  OldLength: LongWord;
  NewLength: LongWord;
  PairsStart: LongWord;
  PairsSize: LongWord;
  Saved: TAttributeHeader;
  Name: array[0..255] of Word;
  NonResident: PNonResidentAttribute;
  EndVcn: QWord;
begin
  Offset := LongWord(PByte(Attribute) - Buffer);
  Saved := Attribute^;
  if Saved.NameLength > 0 then
    CopyMemory(@Name[0], AttributeName(Attribute), LongWord(Saved.NameLength) * 2);
  OldLength := Attribute^.Length;
  PairsStart := PairsOffset(Saved.NameLength,
    (Stream.Flags and (AttributeFlagCompressionMask or AttributeFlagSparse)) <> 0);
  PairsSize := MappingPairsSize(Stream.Runs, 0);
  NewLength := Align8(PairsStart + PairsSize);
  Result := ShiftTail(Buffer, Offset + OldLength, LongInt(NewLength) - LongInt(OldLength));
  if Result <> StatusSuccess then
    Exit;
  ZeroMemory(@Buffer[Offset], NewLength);
  NonResident := PNonResidentAttribute(@Buffer[Offset]);
  NonResident^.Header.AttributeType := Saved.AttributeType;
  NonResident^.Header.Length := NewLength;
  NonResident^.Header.NonResident := 1;
  NonResident^.Header.NameLength := Saved.NameLength;
  NonResident^.Header.Flags := Stream.Flags;
  NonResident^.Header.Instance := Saved.Instance;
  if Saved.NameLength > 0 then
  begin
    NonResident^.Header.NameOffset := Word(PairsStart - Align8(LongWord(Saved.NameLength) * 2));
    CopyMemory(@Buffer[Offset + NonResident^.Header.NameOffset], @Name[0], LongWord(Saved.NameLength) * 2);
  end
  else
    NonResident^.Header.NameOffset := Word(PairsStart);
  NonResident^.LowestVcn := 0;
  EndVcn := RunListEnd(Stream.Runs);
  if EndVcn = 0 then
    NonResident^.HighestVcn := High(QWord)
  else
    NonResident^.HighestVcn := EndVcn - 1;
  NonResident^.MappingPairsOffset := Word(PairsStart);
  NonResident^.CompressionUnit := Stream.CompressionUnitShift;
  StoreSizes(NonResident, Stream);
  EncodeMappingPairs(Stream.Runs, 0, @Buffer[Offset + PairsStart], NewLength - PairsStart);
  Attribute := @NonResident^.Header;
end;

end.
