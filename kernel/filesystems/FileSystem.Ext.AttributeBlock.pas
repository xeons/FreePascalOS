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
  The extended attribute block of an ext inode (i_file_acl): attributes
  that did not fit in the inode, shared between inodes with the same
  ones (a reference count in its header).

  The driver keeps attribute blocks it finds (it writes none): when an
  inode is freed, its block loses a reference and is freed with the
  last. The block's header and checksum are checked first; a damaged
  one is left alone (StatusCorrupted).
}
unit FileSystem.Ext.AttributeBlock;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Volume;

{ The node's inode is being freed: its attribute block (if any) loses
  this reference. The inode is not written. }
function ReleaseAttributeBlock(Node: PExtNode): TFileSystemStatus;

implementation

uses
  Memory.KernelHeap,
  FileSystem.Ext.Structures,
  FileSystem.Ext.Checksums,
  FileSystem.Ext.ExtentList,
  FileSystem.Ext.Allocation;

const
  AttributeBlockMagic = $EA020000;
  HeaderMagicOffset = 0;
  HeaderReferenceCountOffset = 4;
  HeaderBlockCountOffset = 8;

function ReleaseAttributeBlock(Node: PExtNode): TFileSystemStatus;
var
  Ext: PExtVolume;
  Inode: PInode;
  Block: QWord;
  Data: PByte;
  References: LongWord;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Inode := InodeRecord(Node);
  Block := Inode^.FileAclLow;
  if HasIncompatibleFeature(Ext, Incompatible64Bit) then
    Block := Block or (QWord(Inode^.FileAclHigh) shl 32);
  if Block = 0 then
    Exit(StatusSuccess);
  if (Block < Ext^.FirstDataBlock) or (Block >= Ext^.BlockCount) then
    Exit(StatusCorrupted);
  Data := PByte(AllocateKernelMemory(Ext^.BlockSize));
  if Data = nil then
    Exit(StatusOutOfMemory);
  if not ExtRead(Node^.Common.Volume, Block * Ext^.BlockSize, Ext^.BlockSize, Data) then
    Result := StatusIoError
  else if (PLongWord(Data + HeaderMagicOffset)^ <> AttributeBlockMagic) or
     (PLongWord(Data + HeaderBlockCountOffset)^ <> 1) or (PLongWord(Data + HeaderReferenceCountOffset)^ = 0) or
     not AttributeBlockChecksumIsValid(Ext, Block, Data) then
    Result := StatusCorrupted
  else
  begin
    References := PLongWord(Data + HeaderReferenceCountOffset)^;
    if References > 1 then
    begin
      PLongWord(Data + HeaderReferenceCountOffset)^ := References - 1;
      UpdateAttributeBlockChecksum(Ext, Block, Data);
      if ExtWriteMetadata(Node^.Common.Volume, Block * Ext^.BlockSize, Ext^.BlockSize, Data) then
        Result := StatusSuccess
      else
        Result := StatusIoError;
    end
    else
      Result := FreeBlock(Node^.Common.Volume, Block);
    if Result = StatusSuccess then
    begin
      AdjustBlockCount(Node, -1);
      Inode^.FileAclLow := 0;
      Inode^.FileAclHigh := 0;
    end;
  end;
  FreeKernelMemory(Data);
end;

end.
