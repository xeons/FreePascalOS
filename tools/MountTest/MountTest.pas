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
  MountTest: the plain logic of mounting, on the host.

    * mount options (FileSystem.MountOptions): every option, umask
      setting both masks and fmask/dmask after it, sizes with k, m, g
      and %, wrong values refused at their position, the text mount
      lists;
    * owners and modes of formats without them (FileSystem.OwnerMapping):
      the masks, the read-only attribute on files but not folders;
    * the mount table (FileSystem.MountTable): finding a mount by its
      directory (in its namespace and view) and by its volume, the top
      of a chain, cycles detected, bind mounts as views of their own,
      propagation (peers, slaves, slaves of shared slaves, the groups of
      copies, the changes), a full table, removal;
    * the mount table file (Sys.MountTable): fields, comments, noauto
      and nofail taken out of the options, defaults, wrong lines.

  Prints FAIL lines and a summary; exit status 1 on any failure.
}
program MountTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  FileSystem.MountOptions,
  FileSystem.OwnerMapping,
  FileSystem.MountTable,
  Sys.MountTable;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const Name: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('FAIL: ', Name);
    Inc(Failures);
  end;
end;

function Parsed(const Text: string; out Options: TMountOptions; out ErrorPosition: Integer): Boolean;
begin
  SetDefaultMountOptions(Options);
  Result := ParseMountOptions(PChar(Text), Options, ErrorPosition);
end;

function Formatted(const Options: TMountOptions; OwnerOptions, SizeOptions: Boolean): string;
var
  Buffer: array[0..MountOptionsTextCapacity - 1] of Char;
begin
  FormatMountOptions(Options, OwnerOptions, SizeOptions, @Buffer[0], SizeOf(Buffer));
  Result := PChar(@Buffer[0]);
end;

procedure TestOptions;
var
  Options: TMountOptions;
  Position: Integer;
begin
  Check(Parsed('', Options, Position) and not Options.ReadOnly and (Options.FileMask = $5B) and
    (Options.DirectoryMask = $12), 'defaults');
  Check(Parsed('ro,noexec,nosuid,discard', Options, Position) and Options.ReadOnly and Options.NoExecute and
    Options.NoSetId and Options.Discard, 'flags');
  Check(Parsed('ro,rw,noexec,exec,nosuid,suid,discard,nodiscard', Options, Position) and not Options.ReadOnly and
    not Options.NoExecute and not Options.NoSetId and not Options.Discard, 'flags undone');
  Check(Parsed('', Options, Position) and not Options.ReadWriteRequested, 'writing not asked for by default');
  Check(Parsed('rw', Options, Position) and Options.ReadWriteRequested, 'rw asks for writing');
  Check(Parsed('rw,ro', Options, Position) and Options.ReadOnly and not Options.ReadWriteRequested,
    'ro after rw takes the request back');
  Check(Parsed('defaults,noatime,relatime,atime,,', Options, Position), 'ignored options and empty items');
  Check(Parsed('uid=1000,gid=100,umask=027', Options, Position) and (Options.OwnerId = 1000) and
    (Options.GroupId = 100) and (Options.FileMask = $17) and (Options.DirectoryMask = $17), 'owners and umask');
  Check(Parsed('umask=0,fmask=0133', Options, Position) and (Options.FileMask = $5B) and
    (Options.DirectoryMask = 0), 'fmask after umask');
  Check(Parsed('dmask=077', Options, Position) and (Options.DirectoryMask = $3F) and (Options.FileMask = $5B),
    'dmask alone');
  Check(Parsed('size=64m,mode=1777', Options, Position) and (Options.SizeLimitBytes = 64 * 1024 * 1024) and
    (Options.SizePercent = 0) and (Options.RootMode = $3FF), 'size and mode');
  Check(Parsed('size=4k', Options, Position) and (Options.SizeLimitBytes = 4096), 'size in KiB');
  Check(Parsed('size=2g', Options, Position) and (Options.SizeLimitBytes = QWord(2) shl 30), 'size in GiB');
  Check(Parsed('size=12345', Options, Position) and (Options.SizeLimitBytes = 12345), 'size in bytes');
  Check(Parsed('size=25%', Options, Position) and (Options.SizePercent = 25) and (Options.SizeLimitBytes = 0),
    'size as a share');
  Check(Parsed('commit=30', Options, Position) and (Options.CommitIntervalSeconds = 30), 'commit interval');
  Check(Parsed('', Options, Position) and (Options.CommitIntervalSeconds = 0), 'default commit interval');
  Check(not Parsed('commit=86401', Options, Position), 'commit interval too long');
  Check(not Parsed('ro,bogus', Options, Position) and (Position = 3), 'unknown option at its place');
  Check(not Parsed('uid=x', Options, Position) and (Position = 0), 'uid not a number');
  Check(not Parsed('umask=9', Options, Position), 'umask not octal');
  Check(not Parsed('umask=1000', Options, Position), 'umask too large');
  Check(not Parsed('size=0', Options, Position), 'size zero');
  Check(not Parsed('size=101%', Options, Position), 'share above 100');
  Check(not Parsed('ro=1', Options, Position), 'flag with a value');
  Check(not Parsed('uid', Options, Position), 'value option without a value');
  Check(not Parsed('uid=4294967295', Options, Position), 'uid out of range');

  Parsed('ro,nosuid,uid=1000,gid=1000,umask=022', Options, Position);
  Check(Formatted(Options, True, False) = 'ro,nosuid,uid=1000,gid=1000,fmask=0022,dmask=0022', 'listed owners');
  Parsed('', Options, Position);
  Check(Formatted(Options, False, True) = 'rw,size=50%,mode=1777', 'listed tmpfs defaults');
  Parsed('size=64m,mode=755', Options, Position);
  Check(Formatted(Options, False, True) = 'rw,size=64m,mode=0755', 'listed tmpfs size');
  Parsed('size=1536k', Options, Position);
  Check(Formatted(Options, False, True) = 'rw,size=1536k,mode=1777', 'listed size in KiB');
  Check(Formatted(Options, False, False) = 'rw', 'listed plain');
  Parsed('noexec,commit=15', Options, Position);
  Check(Formatted(Options, False, False) = 'rw,noexec,commit=15', 'listed commit interval');
end;

procedure TestOwnerMapping;
var
  Options: TMountOptions;
  Position: Integer;
begin
  Parsed('', Options, Position);
  Check(OwnerlessMode(False, False, Options) = $1A4, 'file rw-r--r--');
  Check(OwnerlessMode(True, False, Options) = $1ED, 'folder rwxr-xr-x');
  Check(OwnerlessMode(False, True, Options) = $124, 'read-only file r--r--r--');
  Check(OwnerlessMode(True, True, Options) = $1ED, 'read-only attribute ignored on folders');
  Parsed('umask=027', Options, Position);
  Check(OwnerlessMode(False, False, Options) = $1E8, 'umask=027 file');
  Check(OwnerlessMode(False, True, Options) = $168, 'umask=027 read-only file');
  Check(ModeMeansReadOnly($124) and not ModeMeansReadOnly($1A4), 'driver modes');
end;

function AddRecord(var Table: TMountTable; Kind: TMountKind; Namespace, Parent: Pointer;
  ParentMount: PMountRecord; NodeNumber: QWord; Child: Pointer): PMountRecord;
begin
  Result := NewMountRecord(Table, Kind, Namespace);
  if Result = nil then
    Exit;
  Result^.Parent := Parent;
  Result^.ParentMount := ParentMount;
  Result^.MountPointNumber := NodeNumber;
  Result^.Child := Child;
end;

function ListHolds(const List: TMountRecordList; MountRecord: PMountRecord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to List.Count - 1 do
    if List.Items[Index] = MountRecord then
      Exit(True);
  Result := False;
end;

procedure TestTable;
var
  Table: TMountTable;
  Initial: Integer;
  Other: Integer;
  System: Integer;
  Memory: Integer;
  Usb: Integer;
  Spare: Integer;
  First: PMountRecord;
  Second: PMountRecord;
  Bind: PMountRecord;
  Copy: PMountRecord;
  Generation: QWord;
  Joined: array[0..MaximumMountPathBytes - 1] of Char;
  Index: Integer;
  Full: Boolean;
  Targets: TMountRecordList;
  PeerGroup: LongWord;
  MasterGroup: LongWord;
begin
  InitializeMountTable(Table);
  First := AddRecord(Table, MountKindVolume, @Initial, @System, nil, 12, @Memory);
  Check(First <> nil, 'adding a mount');
  Check(FindMountAt(Table, @Initial, @System, nil, 12) = First, 'found by its directory');
  Check(FindMountAt(Table, @Initial, @System, nil, 13) = nil, 'another directory');
  Check(FindMountAt(Table, @Initial, @Memory, nil, 12) = nil, 'another volume');
  Check(FindMountAt(Table, @Other, @System, nil, 12) = nil, 'another namespace');
  Check(FindPrimaryMount(Table, @Initial, @Memory) = First, 'found by its volume');
  Check(TopVolumeOf(Table, @Initial, @Memory, nil) = @System, 'top of the chain');
  Check(TopVolumeOf(Table, @Initial, @System, nil) = @System, 'a volume mounted nowhere is its own top');
  Check(TopVolumeOf(Table, @Other, @Memory, nil) = @Memory, 'mounted nowhere in another namespace');

  Second := AddRecord(Table, MountKindVolume, @Initial, @Memory, nil, 5, @Usb);
  Check(TopVolumeOf(Table, @Initial, @Usb, nil) = @System, 'top of a nested chain');
  Check(IsMountedBelow(Table, @Initial, @Usb, nil, @System) and IsMountedBelow(Table, @Initial, @Usb, nil, @Memory) and
    IsMountedBelow(Table, @Initial, @Usb, nil, @Usb), 'mounted below its ancestors');
  Check(not IsMountedBelow(Table, @Initial, @System, nil, @Usb) and
    not IsMountedBelow(Table, @Initial, @Spare, nil, @System), 'not below others');
  Check(CountMountsOn(Table, @System) = 1, 'one mount on the system volume');
  Check(MountAt(Table, @Initial, 1) = Second, 'listed in order');
  Check(MountAt(Table, @Initial, 2) = nil, 'listing ends');
  Check(MountAt(Table, @Other, 0) = nil, 'another namespace lists nothing');

  { A bind mount is a view of its own: what is mounted through it is
    not mounted on the folder as the volume's own view shows it. }
  Bind := AddRecord(Table, MountKindBind, @Initial, @System, nil, 40, @Memory);
  Check(CountMountsOf(Table, @Memory) = 2, 'a volume shown twice');
  Copy := AddRecord(Table, MountKindVolume, @Initial, @Memory, Bind, 7, @Spare);
  Check(FindMountAt(Table, @Initial, @Memory, Bind, 7) = Copy, 'found in the bind''s view');
  Check(FindMountAt(Table, @Initial, @Memory, nil, 7) = nil, 'not in the volume''s own view');
  Check(TopVolumeOf(Table, @Initial, @Memory, Bind) = @System, 'the top of a bind''s view');
  Check(CountMountsThrough(Table, Bind) = 1, 'one mount through the bind');
  Check(ContainingRecord(Table, @Initial, @Memory, Bind) = Bind, 'a bind contains its view');
  Check(ContainingRecord(Table, @Initial, @Memory, nil) = First, 'the primary mount contains the own view');
  Check(ContainingRecord(Table, @Initial, @System, nil) = nil, 'nothing contains the top without a top record');
  RemoveMount(Table, Copy);

  { Propagation. }
  ChangePropagation(Table, First, PropagationMakeShared);
  Check(First^.PeerGroup <> 0, 'shared: a peer group');
  Copy := AddRecord(Table, MountKindVolume, @Other, @System, nil, 12, @Memory);
  Copy^.PeerGroup := First^.PeerGroup;
  Bind^.MasterGroup := First^.PeerGroup;
  PropagationTargets(Table, First, Targets);
  Check((Targets.Count = 2) and ListHolds(Targets, Copy) and ListHolds(Targets, Bind),
    'peers and slaves receive');
  PropagationTargets(Table, Bind, Targets);
  Check(Targets.Count = 0, 'a slave passes nothing on');
  ChangePropagation(Table, Bind, PropagationMakeShared);
  Second^.MasterGroup := Bind^.PeerGroup;
  PropagationTargets(Table, First, Targets);
  Check(ListHolds(Targets, Second), 'the slaves of a slave that is shared receive too');
  PropagatedGroups(Table, First, Copy, 99, PeerGroup, MasterGroup);
  Check((PeerGroup = 99) and (MasterGroup = 0), 'a copy at a peer is a peer');
  PropagatedGroups(Table, First, Bind, 99, PeerGroup, MasterGroup);
  Check((PeerGroup = 0) and (MasterGroup = 99), 'a copy at a slave is a slave');
  ChangePropagation(Table, Copy, PropagationMakeSlave);
  Check((Copy^.PeerGroup = 0) and (Copy^.MasterGroup = First^.PeerGroup), 'a shared mount made a slave');
  ChangePropagation(Table, Copy, PropagationMakeUnbindable);
  Check(Copy^.IsUnbindable and (Copy^.MasterGroup = 0), 'unbindable is private');
  ChangePropagation(Table, First, PropagationMakePrivate);
  PropagationTargets(Table, First, Targets);
  Check((First^.PeerGroup = 0) and (Targets.Count = 0), 'private passes nothing on');

  Generation := Second^.Generation;
  RemoveMount(Table, Second);
  Check(FindPrimaryMount(Table, @Initial, @Usb) = nil, 'removed');
  Check(Second^.Generation <> Generation, 'a removed record gets a new generation');
  Check(CountMountsOn(Table, @Memory) = 0, 'nothing on it any more');

  InitializeMountTable(Table);
  Full := True;
  for Index := 1 to MaximumMounts do
    if AddRecord(Table, MountKindVolume, @Initial, @System, nil, 100 + Index, @Spare) = nil then
      Full := False;
  Check(Full, 'the table holds MaximumMounts');
  Check(NewMountRecord(Table, MountKindBind, @Initial) = nil, 'a full table refuses');

  JoinMountPath('', '', @Joined[0], SizeOf(Joined));
  Check(StrPas(PChar(@Joined[0])) = '/', 'joining nothing');
  JoinMountPath('/a/', '/b', @Joined[0], SizeOf(Joined));
  Check(StrPas(PChar(@Joined[0])) = '/a/b', 'joining without doubled separators');
  Check(not JoinMountPath('/abc', 'def', @Joined[0], 6), 'a join that does not fit');
end;

{ Stacked mounts and moves: a mount on the root of another is found
  where that root is entered, and IsInsideMount tells which views a
  mount may not be moved into. }
procedure TestStackingAndMoving;
var
  Table: TMountTable;
  Initial: Integer;
  Other: Integer;
  System: Integer;
  Memory: Integer;
  Usb: Integer;
  Spare: Integer;
  Lower: PMountRecord;
  Upper: PMountRecord;
  Inner: PMountRecord;
  Bind: PMountRecord;
begin
  InitializeMountTable(Table);
  { Memory on /mnt (node 7 of the system volume), Usb stacked on
    Memory's root (node 1), Spare on Usb's folder 30. }
  Lower := AddRecord(Table, MountKindVolume, @Initial, @System, nil, 7, @Memory);
  Upper := AddRecord(Table, MountKindVolume, @Initial, @Memory, nil, 1, @Usb);
  Inner := AddRecord(Table, MountKindVolume, @Initial, @Usb, nil, 30, @Spare);
  Check(FindMountAt(Table, @Initial, @System, nil, 7) = Lower, 'the lower mount at the directory');
  Check(FindMountAt(Table, @Initial, @Memory, nil, 1) = Upper, 'the stacked one on its root');
  Check(TopVolumeOf(Table, @Initial, @Usb, nil) = @System, 'a stacked mount leads up to the top');
  Check(IsMountedBelow(Table, @Initial, @Usb, nil, @Memory), 'the stacked volume is below the one it covers');
  Check(IsInsideMount(Table, @Initial, @Usb, nil, Upper), 'the stacked mount''s own view is inside it');
  Check(IsInsideMount(Table, @Initial, @Spare, nil, Upper), 'a mount inside it is inside it');
  Check(IsInsideMount(Table, @Initial, @Spare, nil, Lower), 'and inside the one it covers');
  Check(not IsInsideMount(Table, @Initial, @System, nil, Lower), 'the top is inside no mount');
  Check(not IsInsideMount(Table, @Initial, @Memory, nil, Upper), 'the covered volume is not inside the cover');
  Check(not IsInsideMount(Table, @Other, @Spare, nil, Upper), 'another namespace has none of them');
  { A bind of Usb's folder on the system volume: its view is its own. }
  Bind := AddRecord(Table, MountKindBind, @Initial, @System, nil, 9, @Usb);
  Check(IsInsideMount(Table, @Initial, @Usb, Bind, Bind), 'a bind''s view is inside the bind');
  Check(not IsInsideMount(Table, @Initial, @Usb, Bind, Upper), 'and not inside the volume''s own mount');
  { The flags a record keeps. }
  Bind^.Flags := MountFlagReadOnly or MountFlagNoExecute;
  Check(ContainingRecord(Table, @Initial, @Usb, Bind)^.Flags = MountFlagReadOnly or MountFlagNoExecute,
    'a bind keeps its own flags');
  Check(Upper^.Flags = 0, 'a new record has no flags');
end;

procedure TestTableFile;
var
  Entries: TMountTableEntries;
  Problems: TMountTableProblems;
  Entry: TMountTableEntry;
  Problem: string;
begin
  ParseMountTable('# comment'#10 +
    'tmpfs /tmp tmpfs mode=1777,size=50% 0 0'#10 +
    #10 +
    '   LABEL=DATA'#9'/mnt/data  vfat  defaults,nofail,uid=1000,noauto  # trailing'#10 +
    '/dev/disk1p2 /mnt ext4'#10 +
    'only-two /x'#10 +
    'bad relative ext4 defaults'#10, Entries, Problems);
  Check(Length(Entries) = 3, 'three entries');
  Check(Length(Problems) = 2, 'two problems');
  if Length(Entries) = 3 then
  begin
    Check((Entries[0].Source = 'tmpfs') and (Entries[0].Target = '/tmp') and (Entries[0].FileSystemType = 'tmpfs') and
      (Entries[0].Options = 'mode=1777,size=50%') and (Entries[0].LineNumber = 2), 'tmpfs entry');
    Check((Entries[1].Source = 'LABEL=DATA') and (Entries[1].Target = '/mnt/data') and
      (Entries[1].Options = 'uid=1000') and Entries[1].NoFail and Entries[1].NoAuto and
      (Entries[1].LineNumber = 4), 'entry with table options');
    Check((Entries[2].Options = '') and not Entries[2].NoAuto, 'entry without options');
  end;
  if Length(Problems) = 2 then
  begin
    Check(Problems[0] = 'line 6: needs a source, a target and a type', 'too few fields');
    Check(Problems[1] = 'line 7: the target must be an absolute path', 'relative target');
  end;
  Check(not ParseMountTableLine('  # nothing', Entry, Problem) and (Problem = ''), 'comment line');
  Check(not ParseMountTableLine('a /b c d 0 0 extra', Entry, Problem) and (Problem = 'too many fields'),
    'too many fields');
  Check(ParseMountTableLine('/volumes/disk1p1 none auto ro', Entry, Problem) and (Entry.Target = 'none'),
    'a volume mounted at /volumes only');
end;

begin
  TestOptions;
  TestOwnerMapping;
  TestTable;
  TestStackingAndMoving;
  TestTableFile;
  if Failures > 0 then
  begin
    WriteLn('MOUNT TEST FAILED: ', Failures, ' of ', Checks, ' checks');
    Halt(1);
  end;
  WriteLn('MOUNT TEST PASSED: ', Checks, ' checks');
end.
