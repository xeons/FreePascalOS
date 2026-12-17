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
  The checks of mounttest that change mounts in place or stack them:

    * a mount stacked on another covers it (both listed at the
      directory) until it is unmounted;
    * a mount moved (mount --move too) with the mount inside it, and
      refused a place inside itself;
    * umount -l: a mount with one inside it taken away at once while a
      file on the inner one is open, which still reads;
    * per-mount flags: a bind mount read-only (listed "ro") while the
      folder stays writable, made writable again (mount -o
      remount,bind,rw), refused read-only while a file opened through
      it is written (writers elsewhere on the volume do not count),
      read-only by the command, noexec keeping a
      program there from starting while it starts from the folder;
    * a program with a second thread is refused a mount namespace of
      its own.
}
unit MountTest.Changes;

{$mode objfpc}
{$H+}

interface

procedure RunMountChangeChecks;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.Mounts,
  Sys.Processes,
  MountTest.Support;

{ How many mounts are listed at Path. }
function MountsListedAt(const Path: string): Integer;
var
  Index: Integer;
  Description: TMountDescription;
begin
  Result := 0;
  Index := 0;
  while GetMountDescription(Index, Description) do
  begin
    if Description.IsAtDirectory and (Description.MountPoint = Path) then
      Inc(Result);
    Inc(Index);
  end;
end;

{ The options listed for the bind mount at Path. }
function BindOptionsAt(const Path: string): string;
var
  Index: Integer;
  Description: TMountDescription;
begin
  Index := 0;
  while GetMountDescription(Index, Description) do
  begin
    if Description.IsBindMount and (Description.MountPoint = Path) then
      Exit(Description.Options);
    Inc(Index);
  end;
  Result := '';
end;

procedure CheckStackedMounts;
var
  Stack: string;
begin
  Stack := WorkDirectory + '/stack';
  CreateDirectory(PChar(Stack));
  Check('the lower mount', MountVolume('tmpfs', Stack, 'tmpfs', '') = ErrorNone);
  WriteText(Stack + '/lower.txt', 'lower');
  Check('a mount stacked on it', MountVolume('tmpfs', Stack, 'tmpfs', '') = ErrorNone);
  Check('both are listed at the directory', MountsListedAt(Stack) = 2);
  Check('the stacked mount covers the lower one', not PathExists(PChar(Stack + '/lower.txt')));
  Check('unmounting takes the stacked one', UnmountVolume(Stack, False) = ErrorNone);
  Check('the lower mount shows again', ReadText(Stack + '/lower.txt') = 'lower');
  Check('then the lower one', UnmountVolume(Stack, False) = ErrorNone);
  Check('nothing is left there', MountsListedAt(Stack) = 0);
end;

procedure CheckMovedMount;
var
  Source: string;
  Target: string;
begin
  Source := WorkDirectory + '/move-from';
  Target := WorkDirectory + '/move-to';
  CreateDirectory(PChar(Source));
  CreateDirectory(PChar(Target));
  Check('a mount to move', MountVolume('tmpfs', Source, 'tmpfs', '') = ErrorNone);
  CreateDirectory(PChar(Source + '/in'));
  Check('a mount inside it', MountVolume('tmpfs', Source + '/in', 'tmpfs', '') = ErrorNone);
  WriteText(Source + '/in/kept.txt', 'moved');
  Check('moving the mount', MountWithFlags(Source, Target, '', '', MountMove) = ErrorNone);
  Check('it is at its new place', IsMounted(Target) and not IsMounted(Source));
  Check('the mount inside came along', IsMounted(Target + '/in') and
    (ReadText(Target + '/in/kept.txt') = 'moved'));
  CreateDirectory(PChar(Target + '/in/deeper'));
  Check('a mount cannot move inside itself',
    MountWithFlags(Target, Target + '/in/deeper', '', '', MountMove) = ErrorInvalidArgument);
  Check('mount --move moves it back', RunWith(['/bin/mount', '--move', Target, Source], False) = 0);
  Check('back at the old place', IsMounted(Source + '/in'));
  UnmountVolume(Source + '/in', False);
  Check('unmounting the moved mount', UnmountVolume(Source, False) = ErrorNone);
end;

procedure CheckLazyUnmount;
var
  Lazy: string;
  Handle: Int64;
  Buffer: array[0..15] of Char;
  Count: Int64;
begin
  Lazy := WorkDirectory + '/lazy';
  CreateDirectory(PChar(Lazy));
  Check('a mount to unmount lazily', MountVolume('tmpfs', Lazy, 'tmpfs', '') = ErrorNone);
  CreateDirectory(PChar(Lazy + '/in'));
  Check('a mount inside it', MountVolume('tmpfs', Lazy + '/in', 'tmpfs', '') = ErrorNone);
  WriteText(Lazy + '/in/open.txt', 'still open');
  Handle := OpenFile(PChar(Lazy + '/in/open.txt'), OpenRead);
  Check('a file open on the inner mount', Handle >= 0);
  Check('unmounting is refused while busy', UnmountVolume(Lazy, False) = ErrorBusy);
  Check('a lazy unmount is not', UnmountLazily(Lazy) = ErrorNone);
  Check('both mounts are gone at once', not IsMounted(Lazy) and not IsMounted(Lazy + '/in'));
  Count := ReadFile(Handle, @Buffer[0], 10);
  Check('the open file still reads', Count = 10);
  CloseFile(Handle);
  Check('mounting there again', MountVolume('tmpfs', Lazy, 'tmpfs', '') = ErrorNone);
  Check('umount -l', RunWith(['/bin/umount', '-l', Lazy], False) = 0);
  Check('it is gone', not IsMounted(Lazy));
end;

procedure CheckPerMountFlags;
var
  Source: string;
  View: string;
  Handle: Int64;
begin
  Source := WorkDirectory + '/flags-source';
  View := WorkDirectory + '/flags-view';
  CreateDirectory(PChar(Source));
  CreateDirectory(PChar(View));
  WriteText(Source + '/file.txt', 'flags');
  Check('a read-only bind mount', MountWithFlags(Source, View, '', 'ro', MountBind) = ErrorNone);
  Check('it reads', ReadText(View + '/file.txt') = 'flags');
  Check('writing through it fails', not WriteText(View + '/new.txt', 'no'));
  Check('the folder itself stays writable', WriteText(Source + '/new.txt', 'yes'));
  Check('the bind is listed read-only', Copy(BindOptionsAt(View), 1, 2) = 'ro');
  Check('mount -o remount,bind,rw', RunWith(['/bin/mount', '-o', 'remount,bind,rw', View], False) = 0);
  Check('writing through it works again', WriteText(View + '/new.txt', 'again'));
  Handle := OpenFile(PChar(View + '/new.txt'), OpenWrite);
  Check('read-only refused while a file opened through it is written',
    MountWithFlags('', View, '', 'ro', MountRemount or MountBind) = ErrorBusy);
  CloseFile(Handle);
  Check('mount -o remount,bind,ro', RunWith(['/bin/mount', '-o', 'remount,bind,ro', View], False) = 0);
  Check('read-only again', not WriteText(View + '/new.txt', 'no'));
  Check('copying a program into the folder', RunWith(['/bin/cp', '/bin/true', Source + '/true'], False) = 0);
  Check('noexec for the bind alone',
    MountWithFlags('', View, '', 'noexec', MountRemount or MountBind) = ErrorNone);
  Check('the program does not start through the bind', RunWith([View + '/true'], False) <> 0);
  Check('it starts from the folder', RunWith([Source + '/true'], False) = 0);
  Check('unmounting the bind', UnmountVolume(View, False) = ErrorNone);
end;

var
  StopWaiting: Boolean = False;

function WaitUntilStopped(Argument: Pointer): PtrInt;
begin
  while not StopWaiting do
    SleepMilliseconds(5);
  Result := 0;
end;

procedure CheckNamespaceWithThreads;
var
  Thread: TThreadID;
begin
  Thread := BeginThread(@WaitUntilStopped, nil);
  Check('a mount namespace of its own is refused with a second thread',
    EnterNewMountNamespace = ErrorInvalidArgument);
  StopWaiting := True;
  WaitForThreadTerminate(Thread, 0);
  CloseThread(Thread);
end;

procedure RunMountChangeChecks;
begin
  CheckStackedMounts;
  CheckMovedMount;
  CheckLazyUnmount;
  CheckPerMountFlags;
  CheckNamespaceWithThreads;
end;

end.
