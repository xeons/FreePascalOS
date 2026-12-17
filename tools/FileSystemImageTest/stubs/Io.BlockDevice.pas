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
  Host stand-in for the kernel's block devices (FileSystemImageTest): a
  device is a disk image held in memory. Only what the file system
  drivers use is here.
}
unit Io.BlockDevice;

{$mode objfpc}

interface

const
  BlockDeviceNameLength = 32;
  BlockDeviceModelLength = 41;

type
  PBlockDevice = ^TBlockDevice;

  TBlockDevice = record
    Name: array[0..BlockDeviceNameLength - 1] of Char;
    Model: array[0..BlockDeviceModelLength - 1] of Char;
    BlockSize: LongWord;
    BlockCount: QWord;
    WriteProtected: Boolean;
    IsRemovable: Boolean;
    IsRemoved: Boolean;
    SupportsDiscard: Boolean;
    MaximumDiscardBlocks: QWord;
    Parent: PBlockDevice;
    FirstBlockOnParent: QWord;
    PartitionNumber: LongWord;
    { The image: BlockSize * BlockCount bytes. }
    Image: PByte;
  end;

function BlockDeviceSizeInBytes(Device: PBlockDevice): QWord;
function BlockDeviceIsReadOnly(Device: PBlockDevice): Boolean;
function BlockDeviceIsRemoved(Device: PBlockDevice): Boolean;

{ The devices a driver may look for (a journal on its own device): the
  harness lists them. }
procedure SetBlockDevices(const Devices: array of PBlockDevice);
function BlockDeviceCount: Integer;
function BlockDeviceAt(Index: Integer): PBlockDevice;

implementation

var
  Listed: array of PBlockDevice;

procedure SetBlockDevices(const Devices: array of PBlockDevice);
var
  Index: Integer;
begin
  SetLength(Listed, Length(Devices));
  for Index := 0 to High(Devices) do
    Listed[Index] := Devices[Index];
end;

function BlockDeviceCount: Integer;
begin
  Result := Length(Listed);
end;

function BlockDeviceAt(Index: Integer): PBlockDevice;
begin
  if (Index < 0) or (Index >= Length(Listed)) then
    Exit(nil);
  Result := Listed[Index];
end;

function BlockDeviceIsRemoved(Device: PBlockDevice): Boolean;
begin
  Result := Device^.IsRemoved;
end;

function BlockDeviceSizeInBytes(Device: PBlockDevice): QWord;
begin
  Result := QWord(Device^.BlockSize) * Device^.BlockCount;
end;

function BlockDeviceIsReadOnly(Device: PBlockDevice): Boolean;
begin
  Result := Device^.WriteProtected;
end;

end.
