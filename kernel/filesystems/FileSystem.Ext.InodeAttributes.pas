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
  Extended attributes kept inside an inode, after its extra fields: a
  magic number, then entries (each a 16-byte header and the name, padded
  to 4 bytes) ending with four zero bytes, and the values packed at the
  end of the inode. Value offsets count from the first entry.

  Used for the inline data value ("system.data", FileSystem.Ext.
  InlineData) and the encryption context (index 9, "c", FileSystem.Ext.
  Encryption). Entries added here get hash 0, which e2fsck accepts for
  values inside the inode.
}
unit FileSystem.Ext.InodeAttributes;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Volume;

const
  InodeAttributeMagic = $EA020000;
  AttributeEntryHeaderSize = 16;
  { e_name_index values. }
  AttributeIndexSystem = 7;
  AttributeIndexEncryption = 9;

type
  TAttributeEntry = packed record
    NameLength: Byte;
    NameIndex: Byte;
    ValueOffset: Word;
    ValueInode: LongWord;
    ValueSize: LongWord;
    Hash: LongWord;
  end;
  PAttributeEntry = ^TAttributeEntry;

{ The in-inode attribute area: where its entries start (after the
  magic) and where it ends. False if the inode has none. }
function InodeAttributeArea(Node: PExtNode; out First, Limit: LongWord): Boolean;
{ The room an entry with a name of NameLength bytes takes. }
function AttributeEntrySize(NameLength: LongWord): LongWord;
{ Walks the entries looking for the attribute: Index is the entry's
  offset in the inode when Found. False when the list is damaged. }
function FindInodeAttribute(Node: PExtNode; NameIndex: Byte; Name: PChar; NameLength: LongWord;
  out Index: LongWord; out Found: Boolean): Boolean;
{ Where the attribute's value is in the inode bytes: StatusNotFound if
  there is none, StatusCorrupted if the list or the value is damaged
  (or the value lives in another inode). }
function InodeAttributeValue(Node: PExtNode; NameIndex: Byte; Name: PChar; NameLength: LongWord;
  out ValueOffset, ValueSize: LongWord): TFileSystemStatus;
{ Adds an attribute that is not there yet (the inode is not written).
  StatusNoSpace if the inode has no room for it. }
function AddInodeAttribute(Node: PExtNode; NameIndex: Byte; Name: PChar; NameLength: LongWord;
  Value: PByte; ValueSize: LongWord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  FileSystem.Ext.Structures;

function InodeAttributeArea(Node: PExtNode; out First, Limit: LongWord): Boolean;
var
  Ext: PExtVolume;
  ExtraSize: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  First := 0;
  Limit := 0;
  if Ext^.InodeSize <= GoodOldInodeSize then
    Exit(False);
  ExtraSize := PWord(@Node^.InodeBytes[InodeExtraSizeOffset])^;
  if (ExtraSize mod 4 <> 0) or (GoodOldInodeSize + ExtraSize + 4 > Ext^.InodeSize) then
    Exit(False);
  if PLongWord(@Node^.InodeBytes[GoodOldInodeSize + ExtraSize])^ <> InodeAttributeMagic then
    Exit(False);
  First := GoodOldInodeSize + ExtraSize + 4;
  Limit := Ext^.InodeSize;
  Result := True;
end;

function AttributeEntrySize(NameLength: LongWord): LongWord;
begin
  Result := (AttributeEntryHeaderSize + NameLength + 3) and not LongWord(3);
end;

{ Walks to the end of the list: EndIndex is where its four zero bytes
  are, LowestValue the lowest value offset (from First) of the values in
  the inode (Limit - First if there are none). False if damaged. }
function WalkEntries(Node: PExtNode; First, Limit: LongWord; out EndIndex, LowestValue: LongWord): Boolean;
var
  Index: LongWord;
  Entry: PAttributeEntry;
  Steps: LongWord;
begin
  Index := First;
  LowestValue := Limit - First;
  Steps := 0;
  while True do
  begin
    if Index + 4 > Limit then
      Exit(False);
    if PLongWord(@Node^.InodeBytes[Index])^ = 0 then
      Break;
    if Index + AttributeEntryHeaderSize > Limit then
      Exit(False);
    Entry := PAttributeEntry(@Node^.InodeBytes[Index]);
    if Index + AttributeEntrySize(Entry^.NameLength) > Limit then
      Exit(False);
    if (Entry^.ValueInode = 0) and (Entry^.ValueSize > 0) and (Entry^.ValueOffset < LowestValue) then
      LowestValue := Entry^.ValueOffset;
    Index := Index + AttributeEntrySize(Entry^.NameLength);
    Inc(Steps);
    if Steps > MaximumInodeSize then
      Exit(False);
  end;
  EndIndex := Index;
  Result := True;
end;

function FindInodeAttribute(Node: PExtNode; NameIndex: Byte; Name: PChar; NameLength: LongWord;
  out Index: LongWord; out Found: Boolean): Boolean;
var
  First, Limit: LongWord;
  Entry: PAttributeEntry;
  Steps: LongWord;
begin
  Found := False;
  Index := 0;
  if not InodeAttributeArea(Node, First, Limit) then
    Exit(True);
  Index := First;
  Steps := 0;
  while True do
  begin
    if Index + 4 > Limit then
      Exit(False);
    if PLongWord(@Node^.InodeBytes[Index])^ = 0 then
      Exit(True); { the end of the list }
    if Index + AttributeEntryHeaderSize > Limit then
      Exit(False);
    Entry := PAttributeEntry(@Node^.InodeBytes[Index]);
    if Index + AttributeEntrySize(Entry^.NameLength) > Limit then
      Exit(False);
    if (Entry^.NameIndex = NameIndex) and (Entry^.NameLength = NameLength) and
       MemoryIsEqual(@Node^.InodeBytes[Index + AttributeEntryHeaderSize], Name, NameLength) then
    begin
      Found := True;
      Exit(True);
    end;
    Index := Index + AttributeEntrySize(Entry^.NameLength);
    Inc(Steps);
    if Steps > MaximumInodeSize then
      Exit(False);
  end;
end;

function InodeAttributeValue(Node: PExtNode; NameIndex: Byte; Name: PChar; NameLength: LongWord;
  out ValueOffset, ValueSize: LongWord): TFileSystemStatus;
var
  First, Limit: LongWord;
  Index: LongWord;
  Found: Boolean;
  Entry: PAttributeEntry;
begin
  ValueOffset := 0;
  ValueSize := 0;
  if not FindInodeAttribute(Node, NameIndex, Name, NameLength, Index, Found) then
    Exit(StatusCorrupted);
  if not Found then
    Exit(StatusNotFound);
  InodeAttributeArea(Node, First, Limit);
  Entry := PAttributeEntry(@Node^.InodeBytes[Index]);
  if (Entry^.ValueInode <> 0) or (QWord(First) + Entry^.ValueOffset + Entry^.ValueSize > Limit) then
    Exit(StatusCorrupted);
  ValueOffset := First + Entry^.ValueOffset;
  ValueSize := Entry^.ValueSize;
  Result := StatusSuccess;
end;

function AddInodeAttribute(Node: PExtNode; NameIndex: Byte; Name: PChar; NameLength: LongWord;
  Value: PByte; ValueSize: LongWord): TFileSystemStatus;
var
  Ext: PExtVolume;
  ExtraSize: LongWord;
  First, Limit: LongWord;
  EndIndex, LowestValue: LongWord;
  ValueRoom: LongWord;
  NewValue: LongWord;
  Entry: PAttributeEntry;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  if Ext^.InodeSize <= GoodOldInodeSize then
    Exit(StatusNoSpace);
  if not InodeAttributeArea(Node, First, Limit) then
  begin
    { No area yet: it starts after the extra fields. }
    ExtraSize := PWord(@Node^.InodeBytes[InodeExtraSizeOffset])^;
    if (ExtraSize mod 4 <> 0) or (GoodOldInodeSize + ExtraSize + 8 > Ext^.InodeSize) then
      Exit(StatusNoSpace);
    PLongWord(@Node^.InodeBytes[GoodOldInodeSize + ExtraSize])^ := InodeAttributeMagic;
    First := GoodOldInodeSize + ExtraSize + 4;
    Limit := Ext^.InodeSize;
    FillMemory(@Node^.InodeBytes[First], Limit - First, 0);
  end;
  if not WalkEntries(Node, First, Limit, EndIndex, LowestValue) then
    Exit(StatusCorrupted);
  ValueRoom := (ValueSize + 3) and not LongWord(3);
  if ValueRoom > LowestValue then
    Exit(StatusNoSpace);
  NewValue := LowestValue - ValueRoom;
  { The new entry and the list's end marker stay before the values. }
  if QWord(EndIndex) + AttributeEntrySize(NameLength) + 4 > QWord(First) + NewValue then
    Exit(StatusNoSpace);
  Entry := PAttributeEntry(@Node^.InodeBytes[EndIndex]);
  FillMemory(Entry, AttributeEntrySize(NameLength) + 4, 0);
  Entry^.NameLength := Byte(NameLength);
  Entry^.NameIndex := NameIndex;
  Entry^.ValueOffset := Word(NewValue);
  Entry^.ValueInode := 0;
  Entry^.ValueSize := ValueSize;
  Entry^.Hash := 0;
  CopyMemory(@Node^.InodeBytes[EndIndex + AttributeEntryHeaderSize], Name, NameLength);
  FillMemory(@Node^.InodeBytes[First + NewValue], ValueRoom, 0);
  CopyMemory(@Node^.InodeBytes[First + NewValue], Value, ValueSize);
  Result := StatusSuccess;
end;

end.
