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
  TResizeBounds: how far a volume could shrink or grow
  (Formatting.Resizing explains the four bounds).
}
unit Formatting.Bounds;

{$mode objfpc}{$H+}

interface

uses
  Formatting.Options;

type
  TResizeBounds = record
    Kind: TFileSystemKind;
    FormatName: string;
    CurrentBytes: QWord;
    UsedBytes: QWord;
    MinimumBytes: QWord;
    MinimumInPlaceBytes: QWord;
    MaximumInPlaceBytes: QWord;
    MaximumBytes: QWord;
  end;

implementation

end.
