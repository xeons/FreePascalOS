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
  A block target seen as libpartitions' sector device
  (Partitions.Sectors), so that Partitions.FileSystems' probe tells
  what a target holds (Formatting.Resizing) instead of libformatting
  recognizing file systems a second time.
}
unit Formatting.SectorTargets;

{$mode objfpc}{$H+}

interface

uses
  Partitions.Sectors,
  Formatting.Targets;

type
  TTargetSectorDevice = class(TSectorDevice)
  private
    FTarget: TBlockTarget;
  public
    { Target stays the caller's. }
    constructor Create(Target: TBlockTarget);
    function SectorSize: LongWord; override;
    function SectorCount: QWord; override;
    function ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean; override;
    function WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean; override;
    function Flush: Boolean; override;
  end;

implementation

uses
  SysUtils;

constructor TTargetSectorDevice.Create(Target: TBlockTarget);
begin
  inherited Create;
  FTarget := Target;
end;

function TTargetSectorDevice.SectorSize: LongWord;
begin
  Result := FTarget.SectorSize;
end;

function TTargetSectorDevice.SectorCount: QWord;
begin
  Result := FTarget.SizeInBytes div FTarget.SectorSize;
end;

function TTargetSectorDevice.ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean;
begin
  Result := First + Count <= SectorCount;
  if not Result then
    Exit;
  try
    FTarget.ReadAt(First * FTarget.SectorSize, @Buffer, QWord(Count) * FTarget.SectorSize);
  except
    on EFormatError do
      Result := False;
  end;
end;

function TTargetSectorDevice.WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean;
begin
  Result := First + Count <= SectorCount;
  if not Result then
    Exit;
  try
    FTarget.WriteAt(First * FTarget.SectorSize, @Buffer, QWord(Count) * FTarget.SectorSize);
  except
    on EFormatError do
      Result := False;
  end;
end;

function TTargetSectorDevice.Flush: Boolean;
begin
  Result := True;
  try
    FTarget.Flush;
  except
    on EFormatError do
      Result := False;
  end;
end;

end.
