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
  More mount checks of the file system write test (run by
  Kernel.MountViewWriteTest): a mount stacked on another's root covers
  it until it is unmounted; a mount moved with what is mounted inside
  it, and refused a place inside itself; a lazy unmount taking a mount
  with one inside it away at once, the inner volume going when its last
  open file is closed; a bind mount read-only and noexec on its own
  while the folder it shows stays writable, made writable again, and
  refused read-only while a file opened through it is open for writing
  (writers through the folder itself do not count). A failure panics.
}
unit Kernel.MountStackWriteTest;

{$mode objfpc}

interface

uses
  FileSystem.Types;

procedure RunMountStackWriteTests(TestVolume: PVolume);

implementation

uses
  FileSystem.MountTable,
  FileSystem.Files,
  FileSystem.Volumes,
  FileSystem.Mounts,
  FileSystem.MountChanges,
  Kernel.MountWriteTest,
  Kernel.MountViewWriteTest;

function LazilyUnmountAt(TestVolume: PVolume; Relative: PChar): TFileSystemStatus;
var
  Path: TPath;
  Volume: PVolume;
begin
  VolumePath(TestVolume, Relative, Path);
  Result := UnmountAtPath(@Path[0], False, True, Volume);
end;

function MoveOn(TestVolume: PVolume; Source, Target: PChar): TFileSystemStatus;
var
  SourcePath: TPath;
  TargetPath: TPath;
begin
  VolumePath(TestVolume, Source, SourcePath);
  VolumePath(TestVolume, Target, TargetPath);
  Result := MoveMount(@SourcePath[0], @TargetPath[0]);
end;

function FlagsOn(TestVolume: PVolume; Relative: PChar; Flags: LongWord): TFileSystemStatus;
var
  Path: TPath;
begin
  VolumePath(TestVolume, Relative, Path);
  Result := ChangeMountFlags(@Path[0], Flags);
end;

function WriteOn(TestVolume: PVolume; Relative, Text: PChar): TFileSystemStatus;
var
  Path: TPath;
begin
  VolumePath(TestVolume, Relative, Path);
  Result := WriteText(@Path[0], Text);
end;

function VolumeFlagsOf(TestVolume: PVolume; Relative: PChar): LongWord;
var
  Path: TPath;
  Information: TNodeInformation;
begin
  VolumePath(TestVolume, Relative, Path);
  Expect(GetPathInformation(@Path[0], Information), StatusSuccess, Relative);
  Result := Information.VolumeFlags;
end;

procedure TestStackedMounts(TestVolume: PVolume);
var
  Lower: PVolume;
  Upper: PVolume;
begin
  MakeFolder(TestVolume, 'stack');
  Lower := NewMemoryVolume;
  Upper := NewMemoryVolume;
  Expect(MountAt(Lower, TestVolume, 'stack'), StatusSuccess, 'the lower mount');
  Expect(WriteOn(TestVolume, 'stack/lower.txt', 'lower'), StatusSuccess, 'a file on the lower mount');
  Expect(MountAt(Upper, TestVolume, 'stack'), StatusSuccess, 'a mount stacked on it');
  Check(IsOn(TestVolume, 'stack', Upper), 'the stacked mount covers the lower one');
  Check(not IsOn(TestVolume, 'stack/lower.txt', Lower), 'the lower mount''s files are covered');
  Check(MountPointIs(Upper, '/stack'), 'the stacked mount''s mount point');
  Expect(UnmountAt(TestVolume, 'stack'), StatusSuccess, 'unmounting the stacked mount');
  Check(Upper^.IsGone, 'the stacked volume went');
  Check(IsOn(TestVolume, 'stack/lower.txt', Lower), 'the lower mount shows again');
  Expect(UnmountAt(TestVolume, 'stack'), StatusSuccess, 'unmounting the lower one');
  Check(Lower^.IsGone, 'the lower volume went');
  { The test volume is mounted nowhere: nothing is stacked on its root. }
  Upper := NewMemoryVolume;
  Expect(MountAt(Upper, TestVolume, ''), StatusInUse, 'mounting on the root of a volume mounted nowhere');
  Expect(UnmountVolume(Upper, True), StatusSuccess, 'taking the spare volume away');
  RemoveFolder(TestVolume, 'stack');
end;

procedure TestMovedMount(TestVolume: PVolume);
var
  Outer: PVolume;
  Inner: PVolume;
begin
  MakeFolder(TestVolume, 'from');
  MakeFolder(TestVolume, 'to');
  Outer := NewMemoryVolume;
  Inner := NewMemoryVolume;
  Expect(MountAt(Outer, TestVolume, 'from'), StatusSuccess, 'a mount to move');
  MakeFolder(TestVolume, 'from/inner');
  Expect(MountAt(Inner, TestVolume, 'from/inner'), StatusSuccess, 'a mount inside it');
  Expect(MoveOn(TestVolume, 'from', 'to'), StatusSuccess, 'moving the mount');
  Check(IsOn(TestVolume, 'to', Outer), 'the mount is at its new place');
  Check(IsOn(TestVolume, 'to/inner', Inner), 'what is inside came along');
  Check(not IsOn(TestVolume, 'from', Outer), 'and left its old place');
  Check(MountPointIs(Outer, '/to'), 'listed at the new place');
  Check(MountPointIs(Inner, '/to/inner'), 'the inner mount listed below it');
  MakeFolder(TestVolume, 'to/inner/deeper');
  Expect(MoveOn(TestVolume, 'to', 'to/inner/deeper'), StatusInvalidPath, 'moving a mount inside itself');
  Expect(MoveOn(TestVolume, 'to/inner/deeper', 'from'), StatusInvalidPath, 'moving what is no mount''s root');
  Expect(UnmountAt(TestVolume, 'to/inner'), StatusSuccess, 'unmounting the inner mount');
  Expect(UnmountAt(TestVolume, 'to'), StatusSuccess, 'unmounting the moved mount');
  Check(Outer^.IsGone and Inner^.IsGone, 'both volumes went');
  RemoveFolder(TestVolume, 'from');
  RemoveFolder(TestVolume, 'to');
end;

procedure TestLazyUnmount(TestVolume: PVolume);
var
  Outer: PVolume;
  Inner: PVolume;
  Path: TPath;
  OpenedFile: POpenFile;
  Buffer: array[0..15] of Char;
  BytesRead: QWord;
begin
  MakeFolder(TestVolume, 'lazy');
  Outer := NewMemoryVolume;
  Inner := NewMemoryVolume;
  Expect(MountAt(Outer, TestVolume, 'lazy'), StatusSuccess, 'a mount to unmount lazily');
  MakeFolder(TestVolume, 'lazy/in');
  Expect(MountAt(Inner, TestVolume, 'lazy/in'), StatusSuccess, 'a mount inside it');
  Expect(WriteOn(TestVolume, 'lazy/in/open.txt', 'still open'), StatusSuccess, 'a file on the inner mount');
  VolumePath(TestVolume, 'lazy/in/open.txt', Path);
  Expect(OpenPath(@Path[0], OpenedFile), StatusSuccess, 'opening it');
  Expect(UnmountAt(TestVolume, 'lazy'), StatusInUse, 'unmounting with a mount inside');
  Expect(LazilyUnmountAt(TestVolume, 'lazy'), StatusSuccess, 'unmounting lazily');
  Check(not IsOn(TestVolume, 'lazy', Outer), 'the mount is gone from its place');
  Check(Outer^.IsGone, 'the idle outer volume went at once');
  Check(not Inner^.IsGone, 'the inner volume stays while its file is open');
  Check(FindVolumeByName(@Inner^.Name[0]) = nil, 'but is off the list');
  Expect(ReadFromFile(OpenedFile, @Buffer[0], 10, BytesRead), StatusSuccess, 'the open file still reads');
  Check(BytesRead = 10, 'all of it');
  CloseFile(OpenedFile);
  Check(Inner^.IsGone, 'the inner volume went with its last open file');
  RemoveFolder(TestVolume, 'lazy');
end;

procedure TestPerMountFlags(TestVolume: PVolume);
var
  Path: TPath;
  OpenedFile: POpenFile;
begin
  MakeFolder(TestVolume, 'flags-source');
  MakeFolder(TestVolume, 'flags-view');
  Expect(WriteOn(TestVolume, 'flags-source/file.txt', 'flags'), StatusSuccess, 'a file to show');
  Expect(BindAt(TestVolume, 'flags-source', 'flags-view', False), StatusSuccess, 'a bind to make read-only');
  Expect(FlagsOn(TestVolume, 'flags-view', MountFlagReadOnly or MountFlagNoExecute), StatusSuccess,
    'making the bind read-only and noexec');
  Expect(WriteOn(TestVolume, 'flags-view/new.txt', 'no'), StatusReadOnly, 'writing through the read-only bind');
  VolumePath(TestVolume, 'flags-view/file.txt', Path);
  Expect(OpenFile(@Path[0], OpenForWriting, OpenedFile), StatusReadOnly, 'opening for writing through it');
  Check(ReadsAs(@Path[0], 'flags'), 'reading through it');
  Check((VolumeFlagsOf(TestVolume, 'flags-view/file.txt') and VolumeFlagNoExecute) <> 0, 'noexec through the bind');
  Check((VolumeFlagsOf(TestVolume, 'flags-source/file.txt') and VolumeFlagNoExecute) = 0, 'not in the folder itself');
  Expect(WriteOn(TestVolume, 'flags-source/new.txt', 'yes'), StatusSuccess, 'the folder itself stays writable');
  Expect(FlagsOn(TestVolume, 'flags-view', 0), StatusSuccess, 'making the bind writable');
  Expect(WriteOn(TestVolume, 'flags-view/new.txt', 'again'), StatusSuccess, 'writing through it again');
  VolumePath(TestVolume, 'flags-view/new.txt', Path);
  Expect(OpenFile(@Path[0], OpenForWriting, OpenedFile), StatusSuccess, 'a file open for writing through it');
  Expect(FlagsOn(TestVolume, 'flags-view', MountFlagReadOnly), StatusInUse, 'read-only refused with a writer');
  CloseFile(OpenedFile);
  VolumePath(TestVolume, 'flags-source/new.txt', Path);
  Expect(OpenFile(@Path[0], OpenForWriting, OpenedFile), StatusSuccess, 'a file open for writing in the folder');
  Expect(FlagsOn(TestVolume, 'flags-view', MountFlagReadOnly), StatusSuccess,
    'read-only with writers through other mounts only');
  CloseFile(OpenedFile);
  Expect(FlagsOn(TestVolume, 'flags-source', MountFlagReadOnly), StatusInvalidPath, 'flags on no mount''s root');
  Expect(UnmountAt(TestVolume, 'flags-view'), StatusSuccess, 'unmounting the bind');
  RemoveFolder(TestVolume, 'flags-source');
  RemoveFolder(TestVolume, 'flags-view');
end;

procedure RunMountStackWriteTests(TestVolume: PVolume);
begin
  TestStackedMounts(TestVolume);
  TestMovedMount(TestVolume);
  TestLazyUnmount(TestVolume);
  TestPerMountFlags(TestVolume);
end;

end.
