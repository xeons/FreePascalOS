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
  Mounting and unmounting volumes, the list of mounts, and file times
  to the nanosecond (system calls 172-175).

  MountVolume mounts a device ("/dev/disk1p2"), a volume of /volumes
  ("/volumes/disk1p2") or a new memory volume (FileSystemType "tmpfs")
  at a directory, with options such as "ro,noexec,uid=1000,umask=022"
  or "size=64m,mode=1777"; root only. UnmountVolume takes it away again
  (ErrorBusy while it is in use, unless forced). GetMountDescription
  lists every mounted volume and where it is.
}
unit Sys.Mounts;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TMountDescription = record
    Name: string;
    Source: string;
    FileSystemType: string;
    MountPoint: string;
    Options: string;
    VolumeNumber: LongWord;
    IsAtDirectory: Boolean;
    { A bind mount (listed after the volumes): Root is the folder of the
      volume shown at MountPoint. }
    IsBindMount: Boolean;
    Root: string;
    { Propagation: the peer group (0: not shared), the master group (0:
      not a slave), unbindable. }
    PeerGroup: LongWord;
    MasterGroup: LongWord;
    IsUnbindable: Boolean;
  end;

  TFileTimes = TAbiFileTimes;

{ Returns ErrorNone or an Abi error code. }
function MountVolume(const Source, Target, FileSystemType, Options: string): LongInt;
{ CallMountVolume with Mount* flags: a bind mount (MountBind, Source the
  folder; ro, noexec and nosuid of Options for it alone), a remount
  (MountRemount, Options the new ones; with MountBind, ro, noexec and
  nosuid for the mount alone), a propagation change (MountMake*), each
  at Target, or a move of the mount at Source to Target (MountMove). }
function MountWithFlags(const Source, Target, FileSystemType, Options: string; Flags: QWord): LongInt;
{ The caller gets a copy of its mount namespace (MountNewNamespace). }
function EnterNewMountNamespace: LongInt;
{ Whether volumes of FileSystemType ("ntfs"), a format read-only by
  default, may be written until the next boot (MountWritePolicy);
  allowing it makes those mounted read-only for that reason writable.
  ErrorNotFound if the format is not read-only by default. Root only. }
function SetFileSystemWritePolicy(const FileSystemType: string; Allowed: Boolean): LongInt;
{ Takes the words that are no volume options out of Options (as mount
  -o and /etc/fstab write them): bind, rbind, remount, shared, slave,
  private, unbindable and their "r" forms; Flags gets the Mount* flags
  they stand for. False (Problem: the word) if two of them clash. }
function SeparateMountFlags(const Options: string; out VolumeOptions: string; out Flags: QWord;
  out Problem: string): Boolean;
{ The propagation as Linux's mountinfo writes it ("shared:3 master:1",
  "unbindable", "" for private). }
function PropagationText(const Description: TMountDescription): string;
function UnmountVolume(const Path: string; Force: Boolean): LongInt;
{ umount -l: the mount and what is mounted inside it go at once, busy
  or not; a volume left mounted nowhere goes when it is no longer used. }
function UnmountLazily(const Path: string): LongInt;
{ The Index-th mounted volume (from 0); False after the last. }
function GetMountDescription(Index: Integer; out Description: TMountDescription): Boolean;
{ The four times of a file; FollowLinks describes what a final link
  points at. }
function GetFileTimes(const Path: string; FollowLinks: Boolean; out Times: TFileTimes): LongInt;
function GetHandleFileTimes(Handle: Int64; out Times: TFileTimes): LongInt;

implementation

uses
  SysUtils,
  Sys.Errors;

procedure CopyField(const Text: string; Destination: PChar; Capacity: Integer);
var
  Count: Integer;
begin
  Count := Length(Text);
  if Count > Capacity - 1 then
    Count := Capacity - 1;
  if Count > 0 then
    Move(Text[1], Destination^, Count);
  Destination[Count] := #0;
end;

function MountVolume(const Source, Target, FileSystemType, Options: string): LongInt;
var
  Request: TAbiMountRequest;
begin
  FillChar(Request, SizeOf(Request), 0);
  CopyField(Source, @Request.Source[0], AbiMountTextCapacity);
  CopyField(Target, @Request.Target[0], AbiMountTextCapacity);
  CopyField(FileSystemType, @Request.FileSystemType[0], AbiTextCapacity);
  CopyField(Options, @Request.Options[0], AbiMountTextCapacity);
  Result := ErrorCodeOf(SystemCall(CallMountVolume, QWord(@Request), 0, 0, 0, 0, 0));
end;

function MountWithFlags(const Source, Target, FileSystemType, Options: string; Flags: QWord): LongInt;
var
  Request: TAbiMountRequest;
begin
  FillChar(Request, SizeOf(Request), 0);
  CopyField(Source, @Request.Source[0], AbiMountTextCapacity);
  CopyField(Target, @Request.Target[0], AbiMountTextCapacity);
  CopyField(FileSystemType, @Request.FileSystemType[0], AbiTextCapacity);
  CopyField(Options, @Request.Options[0], AbiMountTextCapacity);
  Result := ErrorCodeOf(SystemCall(CallMountVolume, QWord(@Request), Flags, 0, 0, 0, 0));
end;

function EnterNewMountNamespace: LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallMountVolume, 0, MountNewNamespace, 0, 0, 0, 0));
end;

function SetFileSystemWritePolicy(const FileSystemType: string; Allowed: Boolean): LongInt;
const
  OptionOf: array[Boolean] of string = ('ro', 'rw');
begin
  Result := MountWithFlags('', '', FileSystemType, OptionOf[Allowed], MountWritePolicy);
end;

function FlagOfWord(const Word: string; out Flag: QWord): Boolean;
begin
  Result := True;
  if Word = 'bind' then
    Flag := MountBind
  else if Word = 'rbind' then
    Flag := MountBind or MountRecursive
  else if Word = 'remount' then
    Flag := MountRemount
  else if Word = 'shared' then
    Flag := MountMakeShared
  else if Word = 'rshared' then
    Flag := MountMakeShared or MountRecursive
  else if Word = 'slave' then
    Flag := MountMakeSlave
  else if Word = 'rslave' then
    Flag := MountMakeSlave or MountRecursive
  else if Word = 'private' then
    Flag := MountMakePrivate
  else if Word = 'rprivate' then
    Flag := MountMakePrivate or MountRecursive
  else if Word = 'unbindable' then
    Flag := MountMakeUnbindable
  else if Word = 'runbindable' then
    Flag := MountMakeUnbindable or MountRecursive
  else
  begin
    Flag := 0;
    Result := False;
  end;
end;

function SeparateMountFlags(const Options: string; out VolumeOptions: string; out Flags: QWord;
  out Problem: string): Boolean;
const
  PropagationFlags = MountMakeShared or MountMakeSlave or MountMakePrivate or MountMakeUnbindable;
var
  Position: Integer;
  Start: Integer;
  Word: string;
  Flag: QWord;
begin
  VolumeOptions := '';
  Flags := 0;
  Problem := '';
  Position := 1;
  while Position <= Length(Options) do
  begin
    Start := Position;
    while (Position <= Length(Options)) and (Options[Position] <> ',') do
      Inc(Position);
    Word := Copy(Options, Start, Position - Start);
    Inc(Position);
    if FlagOfWord(Word, Flag) then
    begin
      { One propagation at a time, and none with a bind or remount. }
      if (((Flag and PropagationFlags) <> 0) and (Flags <> 0)) or
         (((Flags and PropagationFlags) <> 0) and ((Flag and PropagationFlags) = 0)) then
      begin
        Problem := Word;
        Exit(False);
      end;
      Flags := Flags or Flag;
    end
    else if Word <> '' then
    begin
      if VolumeOptions <> '' then
        VolumeOptions := VolumeOptions + ',';
      VolumeOptions := VolumeOptions + Word;
    end;
  end;
  { bind with remount: flags of one mount (CallMountVolume). }
  if ((Flags and MountRecursive) <> 0) and ((Flags and MountRemount) <> 0) then
  begin
    Problem := 'remount';
    Exit(False);
  end;
  Result := True;
end;

function PropagationText(const Description: TMountDescription): string;
begin
  Result := '';
  if Description.PeerGroup <> 0 then
    Result := 'shared:' + IntToStr(Description.PeerGroup);
  if Description.MasterGroup <> 0 then
  begin
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + 'master:' + IntToStr(Description.MasterGroup);
  end;
  if Description.IsUnbindable then
    Result := 'unbindable';
end;

function UnmountVolume(const Path: string; Force: Boolean): LongInt;
var
  Flags: QWord;
begin
  Flags := 0;
  if Force then
    Flags := UnmountForce;
  Result := ErrorCodeOf(SystemCall(CallUnmountVolume, QWord(PChar(Path)), Flags, 0, 0, 0, 0));
end;

function UnmountLazily(const Path: string): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallUnmountVolume, QWord(PChar(Path)), UnmountLazy, 0, 0, 0, 0));
end;

function GetMountDescription(Index: Integer; out Description: TMountDescription): Boolean;
var
  Information: TAbiMountInformation;
begin
  Description := Default(TMountDescription);
  FillChar(Information, SizeOf(Information), 0);
  Result := SystemCall(CallListMounts, QWord(Index), QWord(@Information), 0, 0, 0, 0) = 1;
  if not Result then
    Exit;
  Description.Name := PChar(@Information.Name[0]);
  Description.Source := PChar(@Information.Source[0]);
  Description.FileSystemType := PChar(@Information.FileSystemType[0]);
  Description.MountPoint := PChar(@Information.MountPoint[0]);
  Description.Options := PChar(@Information.Options[0]);
  Description.VolumeNumber := Information.VolumeNumber;
  Description.IsAtDirectory := Information.IsAtDirectory <> 0;
  Description.IsBindMount := Information.IsBindMount <> 0;
  Description.Root := PChar(@Information.Root[0]);
  Description.PeerGroup := Information.PeerGroup;
  Description.MasterGroup := Information.MasterGroup;
  Description.IsUnbindable := Information.IsUnbindable <> 0;
end;

function GetFileTimes(const Path: string; FollowLinks: Boolean; out Times: TFileTimes): LongInt;
var
  Flags: QWord;
begin
  FillChar(Times, SizeOf(Times), 0);
  Flags := 0;
  if FollowLinks then
    Flags := FileTimesFollowLinks;
  Result := ErrorCodeOf(SystemCall(CallGetFileTimes, QWord(PChar(Path)), 0, Flags, QWord(@Times), 0, 0));
end;

function GetHandleFileTimes(Handle: Int64; out Times: TFileTimes): LongInt;
begin
  FillChar(Times, SizeOf(Times), 0);
  Result := ErrorCodeOf(SystemCall(CallGetFileTimes, 0, QWord(Handle), 0, QWord(@Times), 0, 0));
end;

end.
