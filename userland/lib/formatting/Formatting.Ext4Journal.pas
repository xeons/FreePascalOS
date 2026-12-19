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
  The superblock of a new, empty internal ext4 journal (JBD2, version
  2): every number big endian, 64-bit block numbers and version 3
  checksums (CRC-32C) as the volume has metadata checksums, nothing to
  replay (s_start 0), the first transaction to be number 1.
}
unit Formatting.Ext4Journal;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.Identifiers;

const
  JournalSuperblockSize = 1024;

{ Fills Buffer (BlockSize bytes: the journal's first block). }
procedure BuildJournalSuperblock(BlockSize, JournalBlocks: LongWord; const Uuid: TVolumeUuid; Buffer: PByte);

implementation

uses
  Formatting.Bytes,
  Formatting.Crc32c;

const
  JournalMagic = $C03B3998;
  BlockTypeSuperblockVersion2 = 4;
  Incompatible64Bit = $2;
  IncompatibleChecksumV3 = $10;
  ChecksumTypeCrc32c = 4;
  ChecksumOffset = $FC;

procedure BuildJournalSuperblock(BlockSize, JournalBlocks: LongWord; const Uuid: TVolumeUuid; Buffer: PByte);
begin
  FillChar(Buffer^, BlockSize, 0);
  PutBig32(Buffer, 0, JournalMagic);
  PutBig32(Buffer, 4, BlockTypeSuperblockVersion2);
  PutBig32(Buffer, 12, BlockSize);
  PutBig32(Buffer, 16, JournalBlocks);
  PutBig32(Buffer, 20, 1);                   { first log block }
  PutBig32(Buffer, 24, 1);                   { next transaction }
  PutBig32(Buffer, 40, Incompatible64Bit or IncompatibleChecksumV3);
  Move(Uuid[0], Buffer[48], 16);
  PutBig32(Buffer, $40, 1);                  { one file system uses it }
  Buffer[80] := ChecksumTypeCrc32c;
  PutBig32(Buffer, ChecksumOffset, Crc32cContinue($FFFFFFFF, Buffer, JournalSuperblockSize));
end;

end.
