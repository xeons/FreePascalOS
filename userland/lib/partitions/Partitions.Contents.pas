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
  The contents of libpartitions.so: partition tables read, edited and
  written (GPT with its protective MBR and both copies, MBR), 1 MiB
  alignment, free space, the known partition types, and what file
  system a partition holds and whether it could follow a resize; over
  a sector device, which may be a disk of the system
  (Partitions.DiskSectors), an image file or memory.

  Compiling this unit compiles every unit of the library; programs use
  the individual units. All but Partitions.DiskSectors build on the host
  too (tools/PartitionTest, make partition-test).
}
unit Partitions.Contents;

{$mode objfpc}

interface

uses
  Partitions.Sectors,
  Partitions.Guids,
  Partitions.Types,
  Partitions.Tables,
  Partitions.Mbr,
  Partitions.Gpt,
  Partitions.TableIo,
  Partitions.FileSystems,
  Partitions.DiskSectors;

implementation

end.
