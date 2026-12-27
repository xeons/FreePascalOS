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
  The shared folder self test (sharedfolder.selftest=TAG, with
  make virtio-9p-qemu-test): what the shell cannot reach.

  On the 9P share named TAG, mounted on /volumes only:
  - extended attributes (set with XATTR_CREATE, a second create
    refused, the size asked for, read back, listed, removed, a missing
    one, a 3000-byte value through more than one message);
  - cache=none: a node held open takes the host's change at the next
    lookup; reads of 4 KiB each are one Tread each;
  - cache=loose: a node held open keeps its attributes when the host
    changes the file; 4 KiB reads come out of the read-ahead buffer.

  The host changes cache-file when the log says "ready N" and then
  makes the file host-signal-N, which the test waits for (a name not
  in use is looked up afresh in every mode). Says "[9p-selftest] done:
  P of C checks passed".
}
unit Kernel.SharedFolderSelfTest;

{$mode objfpc}

interface

procedure StartSharedFolderSelfTestIfAsked;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Options,
  Kernel.Scheduler,
  Processes.Thread,
  FileSystem.Types,
  FileSystem.MountOptions,
  FileSystem.Files,
  FileSystem.Mounts,
  FileSystem.NineP,
  Io.TextBuffers,
  Debug.Output;

const
  OptionName = 'sharedfolder.selftest';
  MountWaitMilliseconds = 60000;
  SignalWaitMilliseconds = 90000;
  ReadCount = 16;
  ReadBytes = 4096;
  LargeValueBytes = 3000;

var
  Tag: array[0..255] of Char;
  Passed: Integer;
  Checked: Integer;

procedure Check(Condition: Boolean; What: PChar);
begin
  Inc(Checked);
  if Condition then
    Inc(Passed);
  DebugBeginMessage;
  DebugWriteTag('9p-selftest');
  if Condition then
    DebugWrite('PASS ')
  else
    DebugWrite('FAIL ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('9p-selftest');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function MountShare(DriverOptions: PChar): PVolume;
var
  Options: TMountOptions;
  Error: LongInt;
  Waited: QWord;
begin
  SetDefaultMountOptions(Options);
  Waited := 0;
  repeat
    Result := MountNinePVolume(@Tag[0], DriverOptions, Options, Error);
    if (Result <> nil) or (Error <> 2) or (Waited >= MountWaitMilliseconds) then
      Break;
    SleepMilliseconds(500);
    Inc(Waited, 500);
  until False;
end;

procedure PathOf(Volume: PVolume; Name: PChar; Path: PChar; Capacity: PtrUInt);
begin
  CopyText(Path, '/', Capacity);
  AppendText(Path, Capacity, @Volume^.Name[0]);
  AppendText(Path, Capacity, '/');
  AppendText(Path, Capacity, Name);
end;

function WaitForSignal(Volume: PVolume; Name: PChar): Boolean;
var
  Path: array[0..127] of Char;
  Information: TNodeInformation;
  Waited: QWord;
begin
  PathOf(Volume, Name, @Path[0], SizeOf(Path));
  Waited := 0;
  while Waited < SignalWaitMilliseconds do
  begin
    if GetPathInformation(@Path[0], Information) = StatusSuccess then
      Exit(True);
    SleepMilliseconds(250);
    Inc(Waited, 250);
  end;
  Result := False;
end;

procedure TestExtendedAttributes(Volume: PVolume);
var
  Path: array[0..127] of Char;
  Value: array[0..63] of Char;
  Names: array[0..511] of Char;
  Large: PByte;
  Back: PByte;
  Size: LongWord;
  Index: Integer;
  FoundKept: Boolean;
  FoundRemoved: Boolean;
  Position: LongWord;
begin
  PathOf(Volume, 'xattr-file', @Path[0], SizeOf(Path));
  Check(SetPathExtendedAttribute(@Path[0], True, 'user.fpos.kept', PChar('kept-value'), 10,
    ExtendedAttributeCreate) = StatusSuccess, 'xattr: user.fpos.kept is set (XATTR_CREATE)');
  Check(SetPathExtendedAttribute(@Path[0], True, 'user.fpos.kept', PChar('again'), 5,
    ExtendedAttributeCreate) = StatusAlreadyExists, 'xattr: a second XATTR_CREATE is refused (EEXIST)');
  Check((GetPathExtendedAttribute(@Path[0], True, 'user.fpos.kept', nil, 0, Size) = StatusSuccess) and
    (Size = 10), 'xattr: asking for the size gives 10');
  FillMemory(@Value[0], SizeOf(Value), 0);
  Check((GetPathExtendedAttribute(@Path[0], True, 'user.fpos.kept', @Value[0], SizeOf(Value), Size) =
    StatusSuccess) and (Size = 10) and MemoryIsEqual(@Value[0], PChar('kept-value'), 10),
    'xattr: the value reads back');
  Check(GetPathExtendedAttribute(@Path[0], True, 'user.fpos.kept', @Value[0], 4, Size) = StatusNoSpace,
    'xattr: a buffer too small is refused (ERANGE)');
  Check(SetPathExtendedAttribute(@Path[0], True, 'user.fpos.removed', PChar('gone'), 4, 0) = StatusSuccess,
    'xattr: user.fpos.removed is set');
  FillMemory(@Names[0], SizeOf(Names), 0);
  FoundKept := False;
  FoundRemoved := False;
  if ListPathExtendedAttributes(@Path[0], True, @Names[0], SizeOf(Names) - 1, Size) = StatusSuccess then
  begin
    Position := 0;
    while Position < Size do
    begin
      if TextIsEqual(@Names[Position], 'user.fpos.kept') then
        FoundKept := True;
      if TextIsEqual(@Names[Position], 'user.fpos.removed') then
        FoundRemoved := True;
      Inc(Position, TextLength(@Names[Position]) + 1);
    end;
  end;
  Check(FoundKept and FoundRemoved, 'xattr: both names are listed');
  Check(RemovePathExtendedAttribute(@Path[0], True, 'user.fpos.removed') = StatusSuccess,
    'xattr: user.fpos.removed is removed');
  Check(GetPathExtendedAttribute(@Path[0], True, 'user.fpos.removed', @Value[0], SizeOf(Value), Size) =
    StatusNotFound, 'xattr: the removed one is not found (ENODATA)');
  Check(GetPathExtendedAttribute(@Path[0], True, 'user.fpos.never', @Value[0], SizeOf(Value), Size) =
    StatusNotFound, 'xattr: one never set is not found');
  Large := AllocateKernelMemory(LargeValueBytes);
  Back := AllocateKernelMemory(LargeValueBytes);
  if (Large <> nil) and (Back <> nil) then
  begin
    for Index := 0 to LargeValueBytes - 1 do
      Large[Index] := Byte((Index * 7 + 3) and $FF);
    Check(SetPathExtendedAttribute(@Path[0], True, 'user.fpos.large', Large, LargeValueBytes, 0) =
      StatusSuccess, 'xattr: a 3000-byte value is set');
    Check((GetPathExtendedAttribute(@Path[0], True, 'user.fpos.large', Back, LargeValueBytes, Size) =
      StatusSuccess) and (Size = LargeValueBytes) and MemoryIsEqual(Large, Back, LargeValueBytes),
      'xattr: the 3000-byte value reads back');
  end;
  FreeKernelMemory(Large);
  FreeKernelMemory(Back);
end;

{ Holds cache-file open, waits for the host's change, then says whether
  the held node's size moved. Also counts the requests of 16 reads. }
procedure TestCacheMode(Volume: PVolume; Round: Integer; ExpectChange: Boolean; ExpectReadAhead: Boolean);
var
  Path: array[0..127] of Char;
  Signal: array[0..31] of Char;
  Ready: array[0..31] of Char;
  Opened: POpenFile;
  Before: TNodeInformation;
  After: TNodeInformation;
  Buffer: PByte;
  Index: Integer;
  Done: QWord;
  RequestsBefore: QWord;
  Requests: QWord;
  Status: TFileSystemStatus;
begin
  PathOf(Volume, 'cache-file', @Path[0], SizeOf(Path));
  Status := OpenFile(@Path[0], OpenRead, Opened);
  Check(Status = StatusSuccess, 'cache: cache-file opens');
  if Status <> StatusSuccess then
    Exit;
  GetFileInformation(Opened, Before);
  Buffer := AllocateKernelMemory(ReadBytes);
  RequestsBefore := NinePRequestCount(Volume);
  for Index := 0 to ReadCount - 1 do
    ReadFromFileAt(Opened, QWord(Index) * ReadBytes, Buffer, ReadBytes, Done);
  Requests := NinePRequestCount(Volume) - RequestsBefore;
  if ExpectReadAhead then
    { The clone, its Tlopen and one Tread of maxdata bytes. }
    Check(Requests <= 3, 'cache: 16 reads of 4 KiB come out of the read-ahead buffer')
  else
    Check(Requests >= ReadCount, 'cache: 16 reads of 4 KiB are 16 Treads');
  FreeKernelMemory(Buffer);
  CopyText(@Ready[0], 'ready ', SizeOf(Ready));
  AppendDecimalText(@Ready[0], SizeOf(Ready), Round);
  Say(@Ready[0]);
  CopyText(@Signal[0], 'host-signal-', SizeOf(Signal));
  AppendDecimalText(@Signal[0], SizeOf(Signal), Round);
  Check(WaitForSignal(Volume, @Signal[0]), 'cache: the host changed the file');
  { The held node is looked up again by its path. }
  GetPathInformation(@Path[0], After);
  if ExpectChange then
    Check(After.SizeInBytes <> Before.SizeInBytes, 'cache: the held node took the host''s new size')
  else
    Check(After.SizeInBytes = Before.SizeInBytes, 'cache: the held node kept its size (cache=loose)');
  CloseFile(Opened);
end;

procedure RunTest(Context: Pointer);
var
  Volume: PVolume;
  Text: array[0..63] of Char;
begin
  Passed := 0;
  Checked := 0;
  Say('start');
  Volume := MountShare('trans=virtio,version=9p2000.L');
  Check(Volume <> nil, 'the share mounts with cache=none');
  if Volume <> nil then
  begin
    TestExtendedAttributes(Volume);
    TestCacheMode(Volume, 1, True, False);
    Check(UnmountVolume(Volume, True) = StatusSuccess, 'the cache=none mount goes');
  end;
  Volume := MountShare('trans=virtio,version=9p2000.L,cache=loose');
  Check(Volume <> nil, 'the share mounts again with cache=loose');
  if Volume <> nil then
  begin
    TestCacheMode(Volume, 2, False, True);
    Check(UnmountVolume(Volume, True) = StatusSuccess, 'the cache=loose mount goes');
  end;
  CopyText(@Text[0], 'done: ', SizeOf(Text));
  AppendDecimalText(@Text[0], SizeOf(Text), Passed);
  AppendText(@Text[0], SizeOf(Text), ' of ');
  AppendDecimalText(@Text[0], SizeOf(Text), Checked);
  AppendText(@Text[0], SizeOf(Text), ' checks passed');
  Say(@Text[0]);
end;

procedure StartSharedFolderSelfTestIfAsked;
begin
  if not GetKernelOptionValue(OptionName, @Tag[0], SizeOf(Tag)) or (Tag[0] = #0) then
    Exit;
  CreateSystemThread(@RunTest, nil, 8, 'SharedFolderTest', False);
end;

end.
