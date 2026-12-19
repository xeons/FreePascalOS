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
  Making a file system: CreateFileSystem picks the formatter for the
  kind asked for. FileSystemFat becomes FAT12, FAT16 or FAT32 by size.
}
unit Formatting.Creation;

{$mode objfpc}{$H+}

interface

uses
  Formatting.Targets,
  Formatting.Options;

procedure CreateFileSystem(Target: TBlockTarget; Kind: TFileSystemKind; const Options: TFormatOptions;
  out Report: TFormatReport);

implementation

uses
  Formatting.Ext4,
  Formatting.Fat,
  Formatting.ExFat;

procedure CreateFileSystem(Target: TBlockTarget; Kind: TFileSystemKind; const Options: TFormatOptions;
  out Report: TFormatReport);
begin
  case Kind of
    FileSystemExt4:
      CreateExt4(Target, Options, Report);
    FileSystemFat, FileSystemFat12, FileSystemFat16, FileSystemFat32:
      CreateFat(Target, Kind, Options, Report);
    FileSystemExFat:
      CreateExFat(Target, Options, Report);
  end;
end;

end.
