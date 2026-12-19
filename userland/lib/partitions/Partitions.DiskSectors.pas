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
  A disk of the system as a sector device for the partitioning code: a
  TDisk (Sys.Disks) opened by name, read and written in whole sectors.
  Using this unit also makes new partition GUIDs come from the system's
  random numbers (Sys.RandomNumbers).
}
unit Partitions.DiskSectors;

{$mode objfpc}
{$H+}

interface

uses
  Sys.Disks,
  Partitions.Sectors;

type
  TDiskSectorDevice = class(TSectorDevice)
  private
    FDisk: TDisk;
    FLastError: LongInt;
  public
    constructor Create;
    destructor Destroy; override;
    { ErrorNone or an Abi error code. }
    function Open(const DiskName: string; Writable: Boolean): LongInt;
    function SectorSize: LongWord; override;
    function SectorCount: QWord; override;
    function ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean; override;
    function WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean; override;
    function Flush: Boolean; override;
    property Disk: TDisk read FDisk;
    { The Abi error of the last read, write or flush that failed. }
    property LastError: LongInt read FLastError;
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.RandomNumbers,
  Partitions.Guids;

constructor TDiskSectorDevice.Create;
begin
  inherited Create;
  FDisk := TDisk.Create;
end;

destructor TDiskSectorDevice.Destroy;
begin
  FDisk.Free;
  inherited Destroy;
end;

function TDiskSectorDevice.Open(const DiskName: string; Writable: Boolean): LongInt;
begin
  Result := FDisk.Open(DiskName, Writable);
end;

function TDiskSectorDevice.SectorSize: LongWord;
begin
  Result := FDisk.SectorSize;
end;

function TDiskSectorDevice.SectorCount: QWord;
begin
  Result := FDisk.SectorCount;
end;

function TDiskSectorDevice.ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean;
begin
  if (Count = 0) or (First >= SectorCount) or (Count > SectorCount - First) then
    Exit(False);
  FLastError := FDisk.ReadAt(First * SectorSize, Buffer, QWord(Count) * SectorSize);
  Result := FLastError = ErrorNone;
end;

function TDiskSectorDevice.WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean;
begin
  if (Count = 0) or (First >= SectorCount) or (Count > SectorCount - First) then
    Exit(False);
  FLastError := FDisk.WriteAt(First * SectorSize, Buffer, QWord(Count) * SectorSize);
  Result := FLastError = ErrorNone;
end;

function TDiskSectorDevice.Flush: Boolean;
begin
  FLastError := FDisk.Flush;
  Result := FLastError = ErrorNone;
end;

procedure SystemRandomBytes(Destination: PByte; Count: QWord);
begin
  FillRandomBytes(Destination, Count);
end;

initialization
  RandomBytesSource := @SystemRandomBytes;
end.
