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
  The VFS side of encrypted folders: a policy set on or read from an
  open folder or file, through its driver (TFileSystemDriver.
  SetEncryptionPolicy, GetEncryptionPolicy) with the volume's lock held.
  The caller (Processes.EncryptionCalls) checks who may ask.
}
unit FileSystem.EncryptionPolicies;

{$mode objfpc}

interface

uses
  FileSystem.Types,
  FileSystem.Files;

function SetFileEncryptionPolicy(OpenedFile: POpenFile; const Policy: TEncryptionPolicy): TFileSystemStatus;
function GetFileEncryptionPolicy(OpenedFile: POpenFile; out Policy: TEncryptionPolicy): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  FileSystem.MountTable;

function LockVolumeOf(OpenedFile: POpenFile; out Volume: PVolume): TFileSystemStatus;
begin
  Volume := OpenedFile^.Volume;
  { The root of everything (the list of volumes) has no policy. }
  if Volume = nil then
    Exit(StatusUnsupported);
  AcquireMutex(Volume^.Lock);
  if Volume^.IsGone then
  begin
    ReleaseMutex(Volume^.Lock);
    Exit(StatusVolumeGone);
  end;
  Result := StatusSuccess;
end;

function SetFileEncryptionPolicy(OpenedFile: POpenFile; const Policy: TEncryptionPolicy): TFileSystemStatus;
var
  Volume: PVolume;
begin
  if (OpenedFile^.Volume <> nil) and not Assigned(OpenedFile^.Volume^.Driver^.SetEncryptionPolicy) then
    Exit(StatusUnsupported);
  { Read-only: the volume, or the mount the folder was opened through. }
  if (OpenedFile^.Volume <> nil) and (OpenedFile^.Volume^.IsReadOnly or
     ((OpenedFile^.MountFlags and MountFlagReadOnly) <> 0)) then
    Exit(StatusReadOnly);
  Result := LockVolumeOf(OpenedFile, Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := Volume^.Driver^.SetEncryptionPolicy(OpenedFile^.Node, Policy);
  ReleaseMutex(Volume^.Lock);
end;

function GetFileEncryptionPolicy(OpenedFile: POpenFile; out Policy: TEncryptionPolicy): TFileSystemStatus;
var
  Volume: PVolume;
begin
  FillMemory(@Policy, SizeOf(Policy), 0);
  if (OpenedFile^.Volume <> nil) and not Assigned(OpenedFile^.Volume^.Driver^.GetEncryptionPolicy) then
    Exit(StatusNotFound);
  Result := LockVolumeOf(OpenedFile, Volume);
  if Result <> StatusSuccess then
    Exit;
  Result := Volume^.Driver^.GetEncryptionPolicy(OpenedFile^.Node, Policy);
  ReleaseMutex(Volume^.Lock);
end;

end.
