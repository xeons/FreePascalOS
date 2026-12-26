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

{ Host stand-in for the volume manager (FuseClientTest): a virtual
  volume is made and mounted, nothing more. }
unit FileSystem.Volumes;

{$mode objfpc}

interface

uses
  FileSystem.MountOptions,
  FileSystem.Types;

function MountVirtualVolume(Driver: PFileSystemDriver; NamePrefix: PChar; const Options: TMountOptions;
  MountData: Pointer; out Status: TFileSystemStatus): PVolume;
{ Unmounts and frees a volume MountVirtualVolume made. }
procedure UnmountStandInVolume(Volume: PVolume);

implementation

uses
  Runtime.Text,
  Kernel.Mutex,
  Memory.KernelHeap;

var
  LastNumber: LongWord = 0;

function MountVirtualVolume(Driver: PFileSystemDriver; NamePrefix: PChar; const Options: TMountOptions;
  MountData: Pointer; out Status: TFileSystemStatus): PVolume;
var
  Volume: PVolume;
  Digits: ShortString;
  Length: PtrUInt;
  Index: Integer;
begin
  Result := nil;
  Status := StatusOutOfMemory;
  Volume := AllocateZeroedKernelMemory(SizeOf(TVolume));
  if Volume = nil then
    Exit;
  Volume^.Driver := Driver;
  InitializeMutex(Volume^.Lock);
  Inc(LastNumber);
  Str(LastNumber, Digits);
  CopyText(@Volume^.Name[0], NamePrefix, VolumeNameLength);
  Length := TextLength(@Volume^.Name[0]);
  for Index := 1 to System.Length(Digits) do
    if Length + 1 < VolumeNameLength then
    begin
      Volume^.Name[Length] := Digits[Index];
      Inc(Length);
      Volume^.Name[Length] := #0;
    end;
  Volume^.DriverData := MountData;
  Status := Driver^.Mount(Volume);
  if Status <> StatusSuccess then
  begin
    FreeKernelMemory(Volume);
    Exit;
  end;
  Result := Volume;
end;

procedure UnmountStandInVolume(Volume: PVolume);
begin
  Volume^.Driver^.Unmount(Volume);
  FreeKernelMemory(Volume);
end;

end.
