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
  Attributes, hard links and free space for ext2, ext3 and ext4.

  Owner and group are stored as 32-bit ids split over two 16-bit inode
  fields. Times keep their nanoseconds and the seconds past 2038 where
  the inode has the extra fields (FileSystem.Ext.Times).
}
unit FileSystem.Ext.Attributes;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

function ExtSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
function ExtCreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
function ExtGetFreeSpace(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;

implementation

uses
  FileSystem.Ext.Times,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Volume,
  FileSystem.Ext.Directories,
  FileSystem.Ext.Write,
  FileSystem.Ext.Quota,
  FileSystem.Ext.Encryption;

function ExtSetAttributes(Node: PNode; const Changes: TAttributeChanges): TFileSystemStatus;
var
  ExtNode: PExtNode;
  Inode: PInode;
  NewOwner, NewGroup: LongWord;
begin
  ExtNode := PExtNode(Node);
  Inode := InodeRecord(ExtNode);

  if (Changes.Fields and AttributeChangeMode) <> 0 then
    Inode^.Mode := (Inode^.Mode and ModeTypeMask) or (Changes.Mode and ModePermissionMask);
  { The quotas follow the new owner and group (never refused: only root
    gives files away). }
  if (Changes.Fields and (AttributeChangeOwner or AttributeChangeGroup)) <> 0 then
  begin
    NewOwner := Inode^.UserId or (LongWord(Inode^.UserIdHigh) shl 16);
    NewGroup := Inode^.GroupId or (LongWord(Inode^.GroupIdHigh) shl 16);
    if (Changes.Fields and AttributeChangeOwner) <> 0 then
      NewOwner := Changes.OwnerId;
    if (Changes.Fields and AttributeChangeGroup) <> 0 then
      NewGroup := Changes.GroupId;
    TransferNodeQuota(ExtNode, NewOwner, NewGroup);
  end;
  if (Changes.Fields and AttributeChangeOwner) <> 0 then
  begin
    Inode^.UserId := Word(Changes.OwnerId and $FFFF);
    Inode^.UserIdHigh := Word(Changes.OwnerId shr 16);
  end;
  if (Changes.Fields and AttributeChangeGroup) <> 0 then
  begin
    Inode^.GroupId := Word(Changes.GroupId and $FFFF);
    Inode^.GroupIdHigh := Word(Changes.GroupId shr 16);
  end;
  { Times given in whole seconds have no nanoseconds. }
  if (Changes.Fields and AttributeChangeModificationTime) <> 0 then
  begin
    if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
      StoreInodeTime(ExtNode, InodeTimeModification, Changes.ModificationTime, Changes.ModificationNanoseconds)
    else
      StoreInodeTime(ExtNode, InodeTimeModification, Changes.ModificationTime, 0);
  end;
  if (Changes.Fields and AttributeChangeAccessTime) <> 0 then
  begin
    if (Changes.Fields and AttributeChangeNanoseconds) <> 0 then
      StoreInodeTime(ExtNode, InodeTimeAccess, Changes.AccessTime, Changes.AccessNanoseconds)
    else
      StoreInodeTime(ExtNode, InodeTimeAccess, Changes.AccessTime, 0);
  end;

  StoreTimeNow(ExtNode, InodeTimeChange);
  RefreshNodeInformation(ExtNode);
  Result := WriteNodeInode(ExtNode);
end;

function ExtCreateHardLink(Directory: PNode; Name: PChar; Node: PNode): TFileSystemStatus;
var
  Parent: PExtNode;
  ExtNode: PExtNode;
begin
  Parent := PExtNode(Directory);
  ExtNode := PExtNode(Node);
  if InodeRecord(ExtNode)^.LinksCount >= MaximumLinkCount then
    Exit(StatusTooManyLinks);
  if not ProjectAccepts(Parent, ExtNode) or not EncryptionAcceptsNode(Parent, ExtNode) then
    Exit(StatusCrossesVolumes);
  Result := PrepareDirectoryForChange(Parent);
  if Result <> StatusSuccess then
    Exit;

  Result := AddDirectoryEntry(Parent, Name, ExtNode^.InodeNumber, FileTypeOf(Node^.Information.Kind));
  if Result <> StatusSuccess then
    Exit;

  Inc(InodeRecord(ExtNode)^.LinksCount);
  StampTimes(ExtNode, False);
  RefreshNodeInformation(ExtNode);
  Result := WriteNodeInode(ExtNode);
  if Result <> StatusSuccess then
    Exit;

  StampTimes(Parent, True);
  RefreshNodeInformation(Parent);
  Result := WriteNodeInode(Parent);
end;

function ExtGetFreeSpace(Volume: PVolume; out FreeBytes: QWord): TFileSystemStatus;
var
  Ext: PExtVolume;
begin
  Ext := PExtVolume(Volume^.DriverData);
  FreeBytes := (Ext^.FreeClusterCount shl Ext^.ClusterShift) * Ext^.BlockSize;
  Result := StatusSuccess;
end;

end.
