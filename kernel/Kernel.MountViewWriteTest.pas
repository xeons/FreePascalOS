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
  The mount checks of the file system write test that go past one
  volume on one directory (Kernel.MountWriteTest runs them): a folder
  renamed above a mount point (the mount follows), bind mounts (a view
  of their own: renames and links out of one refused, mounts made
  through one not seen elsewhere, the bound folder renamed), shared
  mounts passing a mount on to a bind of their folder and taking it
  away again, a mount namespace (a copy; an unmount in it leaves the
  initial one alone), remounting read-only and back, and a subtree
  watch seeing a change on a volume mounted below it and its unmount.
  Stacked and moved mounts, lazy unmounts and per-mount flags are in
  Kernel.MountStackWriteTest. A failure panics.
}
unit Kernel.MountViewWriteTest;

{$mode objfpc}

interface

uses
  FileSystem.Types;

procedure RunMountViewWriteTests(TestVolume: PVolume);

{ For Kernel.MountStackWriteTest: paths are relative to TestVolume's
  root. }
function NewMemoryVolume: PVolume;
procedure MakeFolder(TestVolume: PVolume; Relative: PChar);
function MountAt(Volume, TestVolume: PVolume; Relative: PChar): TFileSystemStatus;
function UnmountAt(TestVolume: PVolume; Relative: PChar): TFileSystemStatus;
function BindAt(TestVolume: PVolume; Source, Target: PChar; Recursive: Boolean): TFileSystemStatus;
function IsOn(TestVolume: PVolume; Relative: PChar; Volume: PVolume): Boolean;
function MountPointIs(Volume: PVolume; Expected: PChar): Boolean;
procedure RemoveFolder(TestVolume: PVolume; Relative: PChar);

implementation

uses
  Runtime.Text,
  Abi.SystemCalls,
  Objects.Manager,
  FileSystem.MountOptions,
  FileSystem.MountTable,
  FileSystem.MountNamespaces,
  FileSystem.MountViews,
  FileSystem.Files,
  FileSystem.Volumes,
  FileSystem.Mounts,
  FileSystem.Watches,
  Kernel.MountWriteTest,
  Kernel.MountStackWriteTest,
  Debug.Output,
  Debug.FramebufferConsole;

var
  { The namespace the test stands in a process for. }
  TestNamespace: PMountNamespace;

function TestNamespaceHook: PMountNamespace;
begin
  Result := TestNamespace;
end;

function NewMemoryVolume: PVolume;
var
  Options: TMountOptions;
begin
  SetDefaultMountOptions(Options);
  Options.SizeLimitBytes := 1024 * 1024;
  Options.SizePercent := 0;
  Result := MountMemoryVolume(Options);
  Check(Result <> nil, 'making a memory volume');
end;

procedure MakeFolder(TestVolume: PVolume; Relative: PChar);
var
  Path: TPath;
begin
  VolumePath(TestVolume, Relative, Path);
  Expect(CreateDirectory(@Path[0]), StatusSuccess, Relative);
end;

function MountAt(Volume, TestVolume: PVolume; Relative: PChar): TFileSystemStatus;
var
  Path: TPath;
begin
  VolumePath(TestVolume, Relative, Path);
  Result := MountAtDirectory(Volume, @Path[0]);
end;

function UnmountAt(TestVolume: PVolume; Relative: PChar): TFileSystemStatus;
var
  Path: TPath;
  Volume: PVolume;
begin
  VolumePath(TestVolume, Relative, Path);
  Result := UnmountAtPath(@Path[0], False, False, Volume);
end;

function BindAt(TestVolume: PVolume; Source, Target: PChar; Recursive: Boolean): TFileSystemStatus;
var
  SourcePath: TPath;
  TargetPath: TPath;
begin
  VolumePath(TestVolume, Source, SourcePath);
  VolumePath(TestVolume, Target, TargetPath);
  Result := BindAtDirectory(@SourcePath[0], @TargetPath[0], Recursive, 0);
end;

function IsOn(TestVolume: PVolume; Relative: PChar; Volume: PVolume): Boolean;
var
  Path: TPath;
begin
  VolumePath(TestVolume, Relative, Path);
  Result := VolumeNumberOf(@Path[0]) = Volume^.Number;
end;

function RenameOn(TestVolume: PVolume; Source, Target: PChar): TFileSystemStatus;
var
  SourcePath: TPath;
  TargetPath: TPath;
begin
  VolumePath(TestVolume, Source, SourcePath);
  VolumePath(TestVolume, Target, TargetPath);
  Result := RenamePath(@SourcePath[0], @TargetPath[0]);
end;

{ The mount point Volume's own mount shows, in the initial namespace. }
function MountPointIs(Volume: PVolume; Expected: PChar): Boolean;
var
  Description: TMountDescription;
begin
  Result := DescribeVolumeMount(InitialMountNamespace, Volume, Description) and
    (Description.Kind = MountKindVolume) and TextIsEqual(@Description.MountPoint[0], Expected);
end;

{ The folder shown by the first bind mount of Volume. }
function BindRootIs(Volume: PVolume; Expected: PChar): Boolean;
var
  Description: TMountDescription;
  Index: Integer;
begin
  Index := 0;
  while DescribeMount(InitialMountNamespace, Index, Description) do
  begin
    if (Description.Kind = MountKindBind) and (Description.Child = Volume) then
      Exit(TextIsEqual(@Description.Root[0], Expected));
    Inc(Index);
  end;
  Result := False;
end;

{ The oldest record of Watch is Kind about Name. }
function NextWatchRecordIs(Watch: PWatch; Kind: Word; Name: PChar): Boolean;
var
  Buffer: array[0..511] of Byte;
  Used: QWord;
  Header: PAbiWatchRecord;
begin
  Result := False;
  if ReadWatchRecords(Watch, @Buffer[0], SizeOf(Buffer), Used) <> WatchReadDone then
    Exit;
  Header := PAbiWatchRecord(@Buffer[0]);
  Result := (Header^.Kind = Kind) and
    TextIsEqual(PChar(@Buffer[SizeOf(TAbiWatchRecord)]), Name);
end;

procedure TestRenameAboveMountPoint(TestVolume, Memory: PVolume);
var
  Path: TPath;
  Watch: PWatch;
begin
  MakeFolder(TestVolume, 'outer');
  MakeFolder(TestVolume, 'outer/inner');
  Expect(MountAt(Memory, TestVolume, 'outer/inner'), StatusSuccess, 'mounting below a folder');
  Check(MountPointIs(Memory, '/outer/inner'), 'the mount point''s path');

  { A subtree watch above the mount point sees into the mounted volume. }
  VolumePath(TestVolume, 'outer', Path);
  Expect(WatchPath(@Path[0], WatchNames or WatchSubtree, Watch), StatusSuccess, 'watching above a mount');
  VolumePath(TestVolume, 'outer/inner/seen.txt', Path);
  Expect(WriteText(@Path[0], 'seen'), StatusSuccess, 'writing on the mounted volume');
  Check(NextWatchRecordIs(Watch, WatchChangeCreated, 'inner/seen.txt'), 'a watch sees across the mount');

  Expect(RenameOn(TestVolume, 'outer', 'renamed'), StatusSuccess, 'renaming a folder above a mount point');
  Check(NextWatchRecordIs(Watch, WatchChangeWatchedItemMoved, 'renamed'), 'the watch follows the rename');
  Check(MountPointIs(Memory, '/renamed/inner'), 'the mount follows the rename');
  Check(IsOn(TestVolume, 'renamed/inner/seen.txt', Memory), 'the mount is reached by the new path');
  Check(not IsOn(TestVolume, 'renamed', Memory), 'the renamed folder stays on its volume');
  Expect(RenameOn(TestVolume, 'renamed/inner', 'renamed/other'), StatusInUse, 'renaming the mount point itself');

  DereferenceObject(Watch);
end;

procedure TestBindMounts(TestVolume, Memory: PVolume);
var
  Path: TPath;
  Other: TPath;
begin
  MakeFolder(TestVolume, 'source');
  MakeFolder(TestVolume, 'source/dir');
  MakeFolder(TestVolume, 'source/dir/sub');
  MakeFolder(TestVolume, 'bound');
  VolumePath(TestVolume, 'source/dir/file.txt', Path);
  Expect(WriteText(@Path[0], 'bound'), StatusSuccess, 'a file to bind');

  Expect(BindAt(TestVolume, 'source/dir', 'bound', False), StatusSuccess, 'a bind mount');
  VolumePath(TestVolume, 'bound/file.txt', Path);
  Check(ReadsAs(@Path[0], 'bound'), 'the folder shows at the bind mount');
  Check(BindRootIs(TestVolume, '/source/dir'), 'the bound folder listed');
  { A second bind on it is stacked and covers it until unmounted. }
  Expect(BindAt(TestVolume, 'source/dir/sub', 'bound', False), StatusSuccess, 'binding on a bind mount');
  Check(not ReadsAs(@Path[0], 'bound'), 'the stacked bind covers the first');
  Expect(UnmountAt(TestVolume, 'bound'), StatusSuccess, 'unmounting the stacked bind');
  Check(ReadsAs(@Path[0], 'bound'), 'the first bind shows again');

  { One volume, two views: names do not move between them. }
  VolumePath(TestVolume, 'source/moved.txt', Other);
  Expect(RenamePath(@Path[0], @Other[0]), StatusCrossesVolumes, 'renaming out of a bind mount');
  Expect(CreateHardLink(@Path[0], @Other[0]), StatusCrossesVolumes, 'a hard link out of a bind mount');
  Expect(RenameOn(TestVolume, 'bound/file.txt', 'bound/renamed.txt'), StatusSuccess, 'renaming inside it');
  VolumePath(TestVolume, 'source/dir/renamed.txt', Path);
  Check(ReadsAs(@Path[0], 'bound'), 'renamed in the bound folder');

  { A mount through the bind mount is the bind's alone. }
  Expect(BindAt(TestVolume, 'renamed/inner', 'bound/sub', False), StatusSuccess, 'mounting through a bind');
  Check(IsOn(TestVolume, 'bound/sub/seen.txt', Memory), 'seen through the bind');
  Check(not IsOn(TestVolume, 'source/dir/sub', Memory), 'not in the volume''s own view');

  { The bound folder renamed: the bind mount follows. }
  Expect(RenameOn(TestVolume, 'source', 'source2'), StatusSuccess, 'renaming the bound folder''s parent');
  Check(BindRootIs(TestVolume, '/source2/dir'), 'the bind follows the rename');

  Expect(UnmountAt(TestVolume, 'bound'), StatusInUse, 'unmounting a bind with a mount inside');
  Expect(UnmountAt(TestVolume, 'bound/sub'), StatusSuccess, 'unmounting the inner bind');
  Check(not Memory^.IsGone, 'the volume stays mounted where it was');
  Check(IsOn(TestVolume, 'renamed/inner', Memory), 'still at its mount point');
  Expect(UnmountAt(TestVolume, 'bound'), StatusSuccess, 'unmounting the bind');
  VolumePath(TestVolume, 'bound/renamed.txt', Path);
  Check(VolumeNumberOf(@Path[0]) = 0, 'the folder under the bind shows again');
end;

procedure TestPropagation(TestVolume: PVolume);
var
  Root: TPath;
  Extra: PVolume;
begin
  MakeFolder(TestVolume, 'shared-a');
  MakeFolder(TestVolume, 'shared-a/x');
  MakeFolder(TestVolume, 'shared-b');
  VolumePath(TestVolume, '', Root);
  Expect(ChangeMountPropagation(@Root[0], PropagationMakeShared, False), StatusSuccess, 'making the volume shared');
  { A bind of a shared mount is its peer. }
  Expect(BindAt(TestVolume, 'shared-a', 'shared-b', False), StatusSuccess, 'binding a shared folder');
  Extra := NewMemoryVolume;
  Expect(MountAt(Extra, TestVolume, 'shared-a/x'), StatusSuccess, 'mounting in a shared mount');
  Check(IsOn(TestVolume, 'shared-b/x', Extra), 'the mount passed on to the peer');
  Expect(UnmountAt(TestVolume, 'shared-a/x'), StatusSuccess, 'unmounting in a shared mount');
  Check(Extra^.IsGone, 'the volume went with its last mount');
  Check(not IsOn(TestVolume, 'shared-b/x', Extra), 'the copy went too');
  Expect(UnmountAt(TestVolume, 'shared-b'), StatusSuccess, 'unmounting the peer');
  Expect(ChangeMountPropagation(@Root[0], PropagationMakePrivate, False), StatusSuccess, 'private again');
end;

procedure TestMountNamespace(TestVolume, Memory: PVolume);
var
  SavedHook: TCurrentNamespaceHook;
  Copy: PMountNamespace;
begin
  Copy := CopyMountNamespace(InitialMountNamespace);
  Check(Copy <> nil, 'copying the namespace');
  SavedHook := CurrentNamespaceHook;
  TestNamespace := Copy;
  SetCurrentNamespaceHook(@TestNamespaceHook);
  Check(IsOn(TestVolume, 'renamed/inner', Memory), 'the copy has the mount');
  Expect(UnmountAt(TestVolume, 'renamed/inner'), StatusSuccess, 'unmounting in the copy');
  Check(not IsOn(TestVolume, 'renamed/inner', Memory), 'gone in the copy');
  Check(not Memory^.IsGone, 'the volume stays (mounted in the initial namespace)');
  SetCurrentNamespaceHook(SavedHook);
  Check(IsOn(TestVolume, 'renamed/inner', Memory), 'the initial namespace still has it');
  ReleaseMountNamespace(Copy);
  Check(IsOn(TestVolume, 'renamed/inner', Memory), 'and keeps it when the copy goes');
end;

procedure TestRemount(TestVolume, Memory: PVolume);
var
  Path: TPath;
  OpenedFile: POpenFile;
  Options: TMountOptions;
begin
  VolumePath(TestVolume, 'renamed/inner/remount.txt', Path);
  Expect(OpenFile(@Path[0], OpenForWriting or OpenCreate, OpenedFile), StatusSuccess, 'a file open for writing');
  Options := Memory^.Options;
  Options.ReadOnly := True;
  Expect(RemountVolume(Memory, Options), StatusInUse, 'remounting read-only with a writer');
  CloseFile(OpenedFile);
  Options := Memory^.Options;
  Options.ReadOnly := True;
  Expect(RemountVolume(Memory, Options), StatusSuccess, 'remounting read-only');
  Expect(WriteText(@Path[0], 'no'), StatusReadOnly, 'writing on a read-only remount');
  Options := Memory^.Options;
  Options.ReadOnly := False;
  Expect(RemountVolume(Memory, Options), StatusSuccess, 'remounting writable');
  Expect(WriteText(@Path[0], 'yes'), StatusSuccess, 'writing again');
end;

procedure TestUnmountReported(TestVolume, Memory: PVolume);
var
  Path: TPath;
  Watch: PWatch;
begin
  VolumePath(TestVolume, 'renamed', Path);
  Expect(WatchPath(@Path[0], WatchNames or WatchSubtree, Watch), StatusSuccess, 'watching again');
  Expect(UnmountAt(TestVolume, 'renamed/inner'), StatusSuccess, 'unmounting the memory volume');
  Check(NextWatchRecordIs(Watch, WatchChangeUnmounted, 'inner'), 'the watch hears of the unmount');
  DereferenceObject(Watch);
end;

procedure RemoveFolder(TestVolume: PVolume; Relative: PChar);
var
  Path: TPath;
begin
  Expect(RemoveTreeForTest(TestVolume, Relative), StatusSuccess, 'emptying a test folder');
  VolumePath(TestVolume, Relative, Path);
  Expect(RemovePath(@Path[0]), StatusSuccess, 'removing a test folder');
end;

procedure ReportPassed;
begin
  DebugBeginMessage;
  DebugWriteTag('selftest');
  DebugWrite('mount views (renames, binds, propagation, namespaces, remount, watches, stacks, moves, '
    + 'lazy unmounts, per-mount flags): ');
  DebugSetColor(ColorGreen);
  DebugWrite('passed');
  DebugResetColor;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure RunMountViewWriteTests(TestVolume: PVolume);
var
  Memory: PVolume;
begin
  Memory := NewMemoryVolume;
  TestRenameAboveMountPoint(TestVolume, Memory);
  TestBindMounts(TestVolume, Memory);
  TestPropagation(TestVolume);
  TestMountNamespace(TestVolume, Memory);
  TestRemount(TestVolume, Memory);
  TestUnmountReported(TestVolume, Memory);
  Check(Memory^.IsGone, 'the memory volume went');
  RunMountStackWriteTests(TestVolume);
  RemoveFolder(TestVolume, 'renamed');
  RemoveFolder(TestVolume, 'source2');
  RemoveFolder(TestVolume, 'bound');
  RemoveFolder(TestVolume, 'shared-a');
  RemoveFolder(TestVolume, 'shared-b');
  ReportPassed;
end;

end.
