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
  mounttest - checks mounting volumes at directories and memory volumes

  Run by coretest as root. Works in /tmp/mounttest (on the memory volume
  /etc/fstab mounts on /tmp, so the mounts here are nested) and checks:

    * a memory volume (tmpfs) mounted at a directory with size= and
      mode=: another volume number, the root's mode, its free space;
    * its pages: written files take the RAM the kernel counts for
      drivers, a write past size= fails with "no space", and removing
      the files gives every page back, unmounting too;
    * crossing mount points: a rename or a hard link from it to the
      volume below fails with ErrorCrossVolume, the mount point cannot
      be renamed or removed (ErrorBusy), a symbolic link with ".." or
      an absolute target leads out of the mounted volume;
    * the /volumes/system alias names the system volume;
    * unmounting: refused while a file is open (ErrorBusy), done once it
      is closed (the directory below shows again); forced while open,
      after which the open file fails with ErrorNoDevice;
    * an unknown option is refused (ErrorInvalidArgument);
    * file times to the nanosecond: a birth time on a memory volume,
      the access time set alone, both times kept to the nanosecond on
      a memory volume, "now" for one time leaving the other alone;
    * a folder renamed above a mount point: the mount follows and is
      listed at the new path;
    * bind mounts: the folder shows at the second place and is listed
      with its root, a rename out of it is refused, rbind brings the
      mounts inside along (and unmounting it is refused until they are
      taken away first), the volume stays mounted where it was;
    * remounting: read-only refused while a file is open for writing,
      then done (writing fails), and writable again;
    * mount namespaces: a program started with a namespace of its own
      (the creation flag, and unshare) unmounts there without touching
      ours;
    * the write policy of formats read-only by default: NTFS's allowed
      and denied (the call and mount --allow-write/--deny-write), a
      format that is not one of them or none refused;
    * the longest path, 1023 bytes, on the system volume (whose name
      the kernel puts in front of it) and through /volumes; a byte more
      is refused as too long.

  Stacked and moved mounts, lazy unmounts, per-mount flags and the
  namespace refused to a program with threads are in MountTest.Changes;
  the shared helpers in MountTest.Support.

  Prints a line per check and "mounttest: N of N checks passed"; the
  exit status is 1 if any check failed.
}
program mounttest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.Mounts,
  Sys.Processes,
  Sys.Streams,
  Sys.SystemUsage,
  Util.FileTree,
  MountTest.Support,
  MountTest.Changes;

const
  MegaByte = 1024 * 1024;
  { Other drivers may take or give back pages meanwhile. }
  MemorySlack = 512 * 1024;

function DriverMemory: QWord;
var
  Usage: TSystemUsage;
begin
  Result := 0;
  if GetSystemUsage(Usage) = ErrorNone then
    Result := Usage.DriverMemory;
end;

function ModeOf(const Path: string): LongWord;
var
  Information: TFileInformation;
begin
  Result := $FFFF;
  if GetFileInformation(PChar(Path), Information) = ErrorNone then
    Result := Information.Mode and $FFF;
end;

function FreeBytesAt(const Path: string): QWord;
var
  Information: TAbiVolumeInformation;
begin
  Result := 0;
  if SystemCall(CallGetVolumeInformation, QWord(PChar(Path)), QWord(@Information), 0, 0, 0, 0) = 0 then
    Result := Information.FreeBytes;
end;

{ Writes Count bytes of Value; the first error, or ErrorNone. }
function WriteFilled(const Path: string; Count: QWord): LongInt;
var
  Handle: Int64;
  Buffer: array[0..65535] of Byte;
  Piece: QWord;
begin
  FillChar(Buffer, SizeOf(Buffer), $A5);
  Handle := OpenFile(PChar(Path), OpenWrite or OpenCreate or OpenTruncate);
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  Result := ErrorNone;
  while (Count > 0) and (Result = ErrorNone) do
  begin
    Piece := SizeOf(Buffer);
    if Piece > Count then
      Piece := Count;
    Result := WriteAll(Handle, @Buffer[0], Piece);
    Count := Count - Piece;
  end;
  CloseFile(Handle);
end;

procedure TestMemoryVolume;
var
  BeforeMount: QWord;
  BeforeWrite: QWord;
  Error: LongInt;
begin
  BeforeMount := DriverMemory;
  Check('mounting tmpfs with size=4m,mode=0750',
    MountVolume('tmpfs', MountPoint, 'tmpfs', 'size=4m,mode=0750') = ErrorNone);
  Check('it is listed at its directory', IsMounted(MountPoint));
  Check('it is another volume', VolumeNumberOf(MountPoint) <> VolumeNumberOf(WorkDirectory));
  Check('its root has the mode asked for', ModeOf(MountPoint) = $1E8);
  Check('its free space is the size asked for', FreeBytesAt(MountPoint) = 4 * MegaByte);

  BeforeWrite := DriverMemory;
  Check('writing 2 MiB', WriteFilled(MountPoint + '/big', 2 * MegaByte) = ErrorNone);
  Check('the pages are taken from the RAM', DriverMemory + MemorySlack >= BeforeWrite + 2 * MegaByte);
  Check('the free space shrinks', FreeBytesAt(MountPoint) = 2 * MegaByte);
  Error := WriteFilled(MountPoint + '/more', 3 * MegaByte);
  Check('a write past size= fails with no space', Error = ErrorNoSpace);
  RemovePath(PChar(MountPoint + '/more'));
  RemovePath(PChar(MountPoint + '/big'));
  Check('removing gives the pages back', DriverMemory <= BeforeWrite + MemorySlack);
  Check('the free space is whole again', FreeBytesAt(MountPoint) = 4 * MegaByte);

  Check('unmounting the idle volume', UnmountVolume(MountPoint, False) = ErrorNone);
  Check('it is no longer listed', not IsMounted(MountPoint));
  Check('the memory is back after unmounting', DriverMemory <= BeforeMount + MemorySlack);
end;

procedure TestCrossing;
var
  Outside: string;
begin
  Check('mounting tmpfs again', MountVolume('tmpfs', MountPoint, 'tmpfs', '') = ErrorNone);
  Outside := WorkDirectory + '/outside.txt';
  WriteText(Outside, 'outside');
  WriteText(MountPoint + '/inside.txt', 'inside');
  Check('a rename out of the mounted volume is refused',
    RenamePath(PChar(MountPoint + '/inside.txt'), PChar(WorkDirectory + '/moved.txt')) = ErrorCrossVolume);
  Check('a rename into it is refused',
    RenamePath(PChar(Outside), PChar(MountPoint + '/outside.txt')) = ErrorCrossVolume);
  Check('a hard link across is refused',
    CreateHardLink(PChar(Outside), PChar(MountPoint + '/link.txt')) = ErrorCrossVolume);
  Check('the mount point cannot be renamed',
    RenamePath(PChar(MountPoint), PChar(WorkDirectory + '/renamed')) = ErrorBusy);
  Check('the mount point cannot be removed', RemovePath(PChar(MountPoint)) = ErrorBusy);
  Check('".." of a path leads back out', ReadText(MountPoint + '/../outside.txt') = 'outside');
  CreateSymbolicLink('../outside.txt', PChar(MountPoint + '/up'));
  Check('a link with ".." leads out of the mounted volume', ReadText(MountPoint + '/up') = 'outside');
  CreateSymbolicLink(PChar(Outside), PChar(MountPoint + '/absolute'));
  Check('an absolute link starts at the system root', ReadText(MountPoint + '/absolute') = 'outside');
  CreateSymbolicLink(PChar(MountPoint + '/inside.txt'), PChar(WorkDirectory + '/down'));
  Check('a link into the mounted volume', ReadText(WorkDirectory + '/down') = 'inside');
  Check('/volumes/system is the system volume',
    (VolumeNumberOf('/volumes/system/bin') <> 0) and (VolumeNumberOf('/volumes/system/bin') = VolumeNumberOf('/bin')));
end;

procedure TestUnmounting;
var
  Handle: Int64;
  Buffer: array[0..15] of Char;
begin
  Handle := OpenFile(PChar(MountPoint + '/inside.txt'), OpenRead);
  Check('unmounting is refused while a file is open', UnmountVolume(MountPoint, False) = ErrorBusy);
  CloseFile(Handle);
  Check('unmounting once it is closed', UnmountVolume(MountPoint, False) = ErrorNone);
  Check('the directory below shows again', not PathExists(PChar(MountPoint + '/inside.txt')));

  Check('mounting for a forced unmount', MountVolume('tmpfs', MountPoint, 'tmpfs', '') = ErrorNone);
  WriteText(MountPoint + '/open.txt', 'open');
  Handle := OpenFile(PChar(MountPoint + '/open.txt'), OpenRead);
  Check('a forced unmount while a file is open', UnmountVolume(MountPoint, True) = ErrorNone);
  Check('the open file fails afterwards', ErrorCodeOf(ReadFile(Handle, @Buffer[0], SizeOf(Buffer))) = ErrorNoDevice);
  CloseFile(Handle);

  Check('an unknown option is refused',
    MountVolume('tmpfs', MountPoint, 'tmpfs', 'nonsense') = ErrorInvalidArgument);
  Check('unmounting a folder that is no mount point is refused',
    UnmountVolume(WorkDirectory, False) = ErrorInvalidArgument);
  Check('the system volume is never unmounted', UnmountVolume('/', False) = ErrorBusy);
end;

procedure TestTimes;
var
  Path: string;
  Before: TFileTimes;
  After: TFileTimes;
begin
  Path := WorkDirectory + '/timed.txt';
  WriteText(Path, 'time');
  Check('reading the times', GetFileTimes(Path, True, Before) = ErrorNone);
  Check('a memory volume keeps the birth time', (Before.Flags and FileTimesHasBirthTime) <> 0);
  Check('nanoseconds are in range', Before.Modification.Nanoseconds < 1000000000);
  Check('setting the access time alone',
    SetFileTimes(PChar(Path), -1, 1000000000, True) = ErrorNone);
  GetFileTimes(Path, True, After);
  Check('the access time changed', After.Access.Seconds = 1000000000);
  Check('the modification time stayed', After.Modification.Seconds = Before.Modification.Seconds);
end;

procedure TestPreciseTimes;
var
  Path: string;
  Times: TFileTimes;
  Before: TFileTimes;
begin
  Check('mounting tmpfs for times', MountVolume('tmpfs', MountPoint, 'tmpfs', '') = ErrorNone);
  Path := MountPoint + '/precise.txt';
  WriteText(Path, 'precise');
  Check('setting both times to the nanosecond',
    SetFileTimesPrecisely(PChar(Path), FileTimeGivenSetting(1600000000, 987654321),
      FileTimeGivenSetting(1700000001, 123456789), True) = ErrorNone);
  GetFileTimes(Path, True, Times);
  Check('tmpfs keeps the modification time to the nanosecond',
    (Times.Modification.Seconds = 1700000001) and (Times.Modification.Nanoseconds = 123456789));
  Check('tmpfs keeps the access time to the nanosecond',
    (Times.Access.Seconds = 1600000000) and (Times.Access.Nanoseconds = 987654321));
  Before := Times;
  Check('"now" for the modification time alone',
    SetFileTimesPrecisely(PChar(Path), FileTimeUnchangedSetting, FileTimeNowSetting, True) = ErrorNone);
  GetFileTimes(Path, True, Times);
  Check('the modification time is now', Times.Modification.Seconds > 1700000001);
  Check('the access time stayed', (Times.Access.Seconds = Before.Access.Seconds) and
    (Times.Access.Nanoseconds = Before.Access.Nanoseconds));
  Check('a nanosecond count past a second is refused',
    SetFileTimesPrecisely(PChar(Path), FileTimeUnchangedSetting, FileTimeGivenSetting(1, 1000000000), True) =
      ErrorInvalidArgument);
  UnmountVolume(MountPoint, True);
end;

procedure TestRenameAboveMount;
begin
  CreateDirectory(WorkDirectory + '/outer');
  CreateDirectory(WorkDirectory + '/outer/inner');
  Check('mounting below a folder',
    MountVolume('tmpfs', WorkDirectory + '/outer/inner', 'tmpfs', '') = ErrorNone);
  WriteText(WorkDirectory + '/outer/inner/kept.txt', 'kept');
  Check('a folder above a mount point can be renamed',
    RenamePath(PChar(WorkDirectory + '/outer'), PChar(WorkDirectory + '/renamed')) = ErrorNone);
  Check('the mount is listed at the new path', IsMounted(WorkDirectory + '/renamed/inner'));
  Check('and no longer at the old one', not IsMounted(WorkDirectory + '/outer/inner'));
  Check('the mounted volume is reached by the new path',
    ReadText(WorkDirectory + '/renamed/inner/kept.txt') = 'kept');
end;

procedure TestBindMounts;
var
  Inner: string;
begin
  Inner := WorkDirectory + '/renamed/inner';
  CreateDirectory(WorkDirectory + '/source');
  CreateDirectory(WorkDirectory + '/bound');
  WriteText(WorkDirectory + '/source/file.txt', 'bound');
  Check('a bind mount',
    MountWithFlags(WorkDirectory + '/source', WorkDirectory + '/bound', '', '', MountBind) = ErrorNone);
  Check('the folder shows at the bind mount', ReadText(WorkDirectory + '/bound/file.txt') = 'bound');
  Check('the bind mount is listed with its root', BindRootAt(WorkDirectory + '/bound') <> '');
  Check('a rename out of a bind mount is refused',
    RenamePath(PChar(WorkDirectory + '/bound/file.txt'), PChar(WorkDirectory + '/moved.txt')) = ErrorCrossVolume);
  Check('unmounting the bind mount', UnmountVolume(WorkDirectory + '/bound', False) = ErrorNone);
  Check('the folder below shows again', not PathExists(PChar(WorkDirectory + '/bound/file.txt')));
  Check('the bound folder is still there', ReadText(WorkDirectory + '/source/file.txt') = 'bound');

  { rbind: the mount inside comes along. }
  Check('a recursive bind mount',
    MountWithFlags(WorkDirectory + '/renamed', WorkDirectory + '/bound', '', '', MountBind or MountRecursive) =
      ErrorNone);
  Check('the mount inside came along', ReadText(WorkDirectory + '/bound/inner/kept.txt') = 'kept');
  Check('unmounting it with a mount inside is refused',
    UnmountVolume(WorkDirectory + '/bound', False) = ErrorBusy);
  Check('unmounting the mount inside first', UnmountVolume(WorkDirectory + '/bound/inner', False) = ErrorNone);
  Check('the volume stays mounted where it was', ReadText(Inner + '/kept.txt') = 'kept');
  Check('then the recursive bind', UnmountVolume(WorkDirectory + '/bound', False) = ErrorNone);
end;

procedure TestRemount;
var
  Inner: string;
  Handle: Int64;
begin
  Inner := WorkDirectory + '/renamed/inner';
  Handle := OpenFile(PChar(Inner + '/kept.txt'), OpenWrite);
  Check('remounting read-only is refused while a file is open for writing',
    MountWithFlags('', Inner, '', 'ro', MountRemount) = ErrorBusy);
  CloseFile(Handle);
  Check('remounting read-only', MountWithFlags('', Inner, '', 'ro', MountRemount) = ErrorNone);
  Check('writing then fails', not WriteText(Inner + '/new.txt', 'no'));
  Check('remounting writable', MountWithFlags('', Inner, '', 'rw', MountRemount) = ErrorNone);
  Check('writing works again', WriteText(Inner + '/new.txt', 'yes'));
  Check('remounting a folder that is no mount''s root is refused',
    MountWithFlags('', WorkDirectory, '', 'ro', MountRemount) = ErrorInvalidArgument);
end;

procedure TestNamespaces;
var
  Inner: string;
begin
  Inner := WorkDirectory + '/renamed/inner';
  Check('a program with a namespace of its own unmounts there',
    RunWith(['/bin/umount', Inner], True) = 0);
  Check('the mount stays in ours', ReadText(Inner + '/kept.txt') = 'kept');
  Check('unshare runs a program in a namespace of its own',
    RunWith(['/bin/unshare', '-m', '/bin/umount', Inner], False) = 0);
  Check('the mount still stays in ours', IsMounted(Inner));
  Check('unmounting in our own namespace', UnmountVolume(Inner, False) = ErrorNone);
  Check('then it is gone', not IsMounted(Inner));
end;

{ The kernel's fstest has already denied writing NTFS again after its
  own checks; this leaves it denied too. }
procedure TestWritePolicy;
begin
  Check('allowing writing NTFS', SetFileSystemWritePolicy('ntfs', True) = ErrorNone);
  Check('denying it again', SetFileSystemWritePolicy('ntfs', False) = ErrorNone);
  Check('FAT is not read-only by default', SetFileSystemWritePolicy('fat12', True) = ErrorNotFound);
  Check('a write policy needs a format', SetFileSystemWritePolicy('', True) = ErrorInvalidArgument);
  Check('mount --allow-write ntfs', RunWith(['/bin/mount', '--allow-write', 'ntfs'], False) = 0);
  Check('mount --deny-write ntfs', RunWith(['/bin/mount', '--deny-write', 'ntfs'], False) = 0);
  Check('mount --allow-write of another format fails',
    RunWith(['/bin/mount', '--allow-write', 'exfat'], False) <> 0);
end;

{ Folders of 200-byte names under Base, then a file whose path is
  exactly 1023 bytes (the longest), then one a byte longer. }
procedure CheckLongestPath(const Base: string);
const
  LongestPath = 1023;
var
  Path, Name: string;
  Handle: Int64;
begin
  Path := Base + '/deep';
  CreateDirectory(PChar(Path));
  while Length(Path) + 1 + 200 + 1 + 10 <= LongestPath do
  begin
    Path := Path + '/' + StringOfChar('d', 200);
    CreateDirectory(PChar(Path));
  end;
  Name := Path + '/' + StringOfChar('f', LongestPath - Length(Path) - 1);
  Handle := OpenFile(PChar(Name), OpenWrite or OpenCreate);
  Check('a file at a path of 1023 bytes under ' + Base, Handle >= 0);
  if Handle >= 0 then
    CloseFile(Handle);
  Handle := OpenFile(PChar(Name + 'f'), OpenWrite or OpenCreate);
  Check('a path of 1024 bytes is too long', Handle = -ErrorNameTooLong);
  if Handle >= 0 then
    CloseFile(Handle);
  RemoveTree(Base + '/deep');
end;

procedure TestLongestPath;
begin
  CheckLongestPath(WorkDirectory);
  CheckLongestPath('/volumes/system' + WorkDirectory);
end;

begin
  if PathExists(WorkDirectory) then
    RemoveTree(WorkDirectory);
  CreateDirectory(WorkDirectory);
  CreateDirectory(MountPoint);
  TestMemoryVolume;
  TestCrossing;
  TestUnmounting;
  TestTimes;
  TestPreciseTimes;
  TestRenameAboveMount;
  TestBindMounts;
  TestRemount;
  TestNamespaces;
  TestWritePolicy;
  TestLongestPath;
  RunMountChangeChecks;
  if IsMounted(MountPoint) then
    UnmountVolume(MountPoint, True);
  RemoveTree(WorkDirectory);
  PrintStringLine(Format('mounttest: %d of %d checks passed', [Checks - Failures, Checks]));
  FlushStream(StandardOutput);
  if Failures > 0 then
    Halt(1);
end.
