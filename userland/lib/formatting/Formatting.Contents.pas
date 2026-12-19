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
  The contents of libformatting.so: making ext4, FAT12/16/32 and exFAT
  file systems on a block target (a disk, a partition or an image
  file), and measuring how far an existing volume could shrink or
  grow. Compiling this unit compiles all of them.
}
unit Formatting.Contents;

{$mode objfpc}

interface

uses
  Formatting.Bytes,
  Formatting.Crc32c,
  Formatting.Targets,
  Formatting.Identifiers,
  Formatting.Options,
  Formatting.BlockRuns,
  Formatting.BootCode,
  Formatting.Ext4Layout,
  Formatting.Ext4Records,
  Formatting.Ext4Inodes,
  Formatting.Ext4Journal,
  Formatting.Ext4,
  Formatting.FatLayout,
  Formatting.Fat,
  Formatting.ExFatUpcase,
  Formatting.ExFat,
  Formatting.Creation,
  Formatting.Bounds,
  Formatting.Ext4Bounds,
  Formatting.FatBounds,
  Formatting.SectorTargets,
  Formatting.DiskTargets,
  Formatting.Resizing;

implementation

end.
