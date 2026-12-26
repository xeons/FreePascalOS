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
  System calls for mounting (172-175): CallMountVolume,
  CallUnmountVolume, CallListMounts and CallGetFileTimes.

  Mounting and unmounting are root's. A volume is named by its device
  (/dev/disk1p2), its place in /volumes, or made afresh (tmpfs). Before
  an unmount that is not forced, a program working in the volume (its
  current directory there) makes it busy, besides the open files and
  folders the VFS counts (FileSystem.Mounts). Bind mounts, remounting,
  propagation, mount namespaces and the write policy of formats
  read-only by default (FileSystem.WritePolicy) go through
  CallMountVolume's flags;
  the VFS resolves paths in the caller's namespace through the hook
  installed here (InitializeMountCalls).
}
unit Processes.MountCalls;

{$mode objfpc}
{$pointermath on}

interface

{ Lets the VFS find the caller's mount namespace. }
procedure InitializeMountCalls;

function PerformMountVolume(RequestAddress: QWord; Flags: QWord): Int64;
function PerformUnmountVolume(PathAddress: QWord; Flags: QWord): Int64;
function PerformListMounts(Index: QWord; InformationAddress: QWord): Int64;
function PerformGetFileTimes(PathAddress: QWord; Handle: Int64; Flags: QWord; TimesAddress: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Mutex,
  Io.BlockDevice,
  FileSystem.Types,
  FileSystem.MountOptions,
  FileSystem.Files,
  FileSystem.Volumes,
  FileSystem.Mounts,
  FileSystem.MountChanges,
  FileSystem.MountTable,
  FileSystem.MountViews,
  FileSystem.MountNamespaces,
  FileSystem.NineP,
  FileSystem.Fuse,
  Processes.Process,
  Processes.Thread,
  Processes.Handles,
  Processes.Paths,
  Processes.UserAccess,
  Processes.FileCalls,
  Processes.FileAttributeCalls;

const
  DevicePrefix = '/dev/';
  VolumesPrefix = '/volumes/';
  MemoryTypeName = 'tmpfs';
  NinePTypeWord = '9p';
  VirtioFsTypeWord = 'virtiofs';

{ A shared folder's type: its source is a mount tag, its options partly
  the driver's own. }
function IsSharedFolderType(FileSystemType: PChar): Boolean;
begin
  Result := TextIsEqual(FileSystemType, NinePTypeWord) or TextIsEqual(FileSystemType, VirtioFsTypeWord);
end;

{ A shared folder driver's errno as the call returns it. }
function SharedFolderError(Error: LongInt): LongInt;
begin
  case Error of
    ErrorNotFound, ErrorBusy, ErrorInvalidArgument, ErrorOutOfMemory, ErrorAccessDenied, ErrorNotPermitted,
    ErrorUnsupported:
      Result := Error;
  else
    Result := ErrorIo;
  end;
end;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function CallerMountNamespace: PMountNamespace;
var
  Process: PProcess;
begin
  Process := CurrentProcess;
  if (Process = nil) or not Process^.IsUserProcess then
    Exit(nil);
  Result := PMountNamespace(Process^.MountNamespace);
end;

procedure InitializeMountCalls;
begin
  SetCurrentNamespaceHook(@CallerMountNamespace);
end;

function StartsWith(Text, Prefix: PChar): Boolean;
begin
  while Prefix^ <> #0 do
  begin
    if Text^ <> Prefix^ then
      Exit(False);
    Inc(Text);
    Inc(Prefix);
  end;
  Result := True;
end;

function FindBlockDeviceByName(Name: PChar): PBlockDevice;
var
  Index: Integer;
  Device: PBlockDevice;
begin
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Device := BlockDeviceAt(Index);
    if (Device <> nil) and TextIsEqual(@Device^.Name[0], Name) then
      Exit(Device);
  end;
  Result := nil;
end;

{ "vfat", "msdos" and "fat" stand for every FAT, "ntfs-3g" and "ntfs3"
  (Linux's names) for NTFS, "hfsplus" for HFSX too; "auto" or nothing
  for anything. }
function TypeMatches(Wanted, Actual: PChar): Boolean;
begin
  if (Wanted^ = #0) or TextIsEqual(Wanted, 'auto') then
    Exit(True);
  if TextIsEqual(Wanted, 'vfat') or TextIsEqual(Wanted, 'msdos') or TextIsEqual(Wanted, 'fat') then
    Exit(StartsWith(Actual, 'fat'));
  if TextIsEqual(Wanted, 'ntfs-3g') or TextIsEqual(Wanted, 'ntfs3') then
    Exit(TextIsEqual(Actual, 'ntfs'));
  if TextIsEqual(Wanted, 'hfsplus') or TextIsEqual(Wanted, 'hfs+') then
    Exit(TextIsEqual(Actual, 'hfsplus') or TextIsEqual(Actual, 'hfsx'));
  Result := TextIsEqual(Wanted, Actual);
end;

{ The volume a mount request names, made if need be (Created). }
function VolumeForRequest(const Request: TAbiMountRequest; var Options: TMountOptions; DriverOptions: PChar;
  out Volume: PVolume; out Created: Boolean): LongInt;
var
  Source: PChar;
  Device: PBlockDevice;
  Status: TFileSystemStatus;
  Error: LongInt;
begin
  Volume := nil;
  Created := False;
  Source := @Request.Source[0];
  { mount -t 9p TAG DIR, mount -t virtiofs TAG DIR: a new volume of the
    share whose channel is named TAG. }
  if TextIsEqual(@Request.FileSystemType[0], NinePTypeWord) then
  begin
    Volume := MountNinePVolume(Source, DriverOptions, Options, Error);
    if Volume = nil then
      Exit(SharedFolderError(Error));
    Created := True;
    Exit(ErrorNone);
  end;
  if TextIsEqual(@Request.FileSystemType[0], VirtioFsTypeWord) then
  begin
    Volume := MountVirtioFsVolume(Source, DriverOptions, Options, Error);
    if Volume = nil then
      Exit(SharedFolderError(Error));
    Created := True;
    Exit(ErrorNone);
  end;
  if TextIsEqual(@Request.FileSystemType[0], MemoryTypeName) then
  begin
    Volume := MountMemoryVolume(Options);
    if Volume = nil then
      Exit(ErrorOutOfMemory);
    Created := True;
    Exit(ErrorNone);
  end;

  if StartsWith(Source, VolumesPrefix) then
  begin
    Volume := FindVolumeByName(Source + Length(VolumesPrefix));
    if Volume = nil then
      Exit(ErrorNotFound);
  end
  else
  begin
    if StartsWith(Source, DevicePrefix) then
      Source := Source + Length(DevicePrefix);
    Device := FindBlockDeviceByName(Source);
    if Device = nil then
      Exit(ErrorNotFound);
    Volume := FindVolumeByDevice(Device);
    if Volume = nil then
    begin
      if DeviceHasLingeringVolume(Device) then
        Exit(ErrorBusy);
      Volume := MountVolumeReporting(Device, Options, Status);
      if Volume = nil then
      begin
        if Status = StatusReadOnly then
          Exit(ErrorReadOnly);
        Exit(ErrorUnsupported);
      end;
      Created := True;
    end;
  end;
  { Writing asked for, on a volume the write policy holds read-only. }
  if not Created and Options.ReadWriteRequested and not Options.ReadOnly and Volume^.HeldReadOnlyByPolicy then
    Exit(ErrorReadOnly);
  if not TypeMatches(@Request.FileSystemType[0], @Volume^.TypeName[0]) then
  begin
    if Created then
      UnmountVolume(Volume, True);
    Volume := nil;
    Exit(ErrorInvalidArgument);
  end;
  if not Created then
    ChangeVolumeOptions(Volume, Options);
  Result := ErrorNone;
end;

{ CallMountVolume with MountNewNamespace: the caller (a process) gets a
  copy of its namespace. }
function EnterNewNamespace: LongInt;
var
  Process: PProcess;
  Old: PMountNamespace;
  New: PMountNamespace;
begin
  Process := CurrentProcess;
  if (Process = nil) or not Process^.IsUserProcess then
    Exit(ErrorInvalidArgument);
  { Only the caller reads Process^.MountNamespace without a reference
    (CallerMountNamespace): another thread could still be using the old
    namespace after it is let go. Threads are only made by threads that
    are running, so with one there is none to race with. }
  if Process^.ActiveUserThreads > 1 then
    Exit(ErrorInvalidArgument);
  New := CopyMountNamespace(CurrentMountNamespace);
  if New = nil then
    Exit(ErrorOutOfMemory);
  AcquireMutex(Process^.Lock);
  Old := PMountNamespace(Process^.MountNamespace);
  Process^.MountNamespace := New;
  ReleaseMutex(Process^.Lock);
  ReleaseMountNamespace(Old);
  Result := ErrorNone;
end;

{ The one propagation change Flags asks for; False if none or several. }
function PropagationChangeOf(Flags: QWord; out Change: TPropagationChange): Boolean;
var
  Count: Integer;
begin
  Count := 0;
  Change := PropagationMakePrivate;
  if (Flags and MountMakeShared) <> 0 then
  begin
    Change := PropagationMakeShared;
    Inc(Count);
  end;
  if (Flags and MountMakeSlave) <> 0 then
  begin
    Change := PropagationMakeSlave;
    Inc(Count);
  end;
  if (Flags and MountMakePrivate) <> 0 then
  begin
    Change := PropagationMakePrivate;
    Inc(Count);
  end;
  if (Flags and MountMakeUnbindable) <> 0 then
  begin
    Change := PropagationMakeUnbindable;
    Inc(Count);
  end;
  Result := Count = 1;
end;

{ CallMountVolume with MountRemount. }
function RemountAt(TargetPath: PChar; var Options: TMountOptions): LongInt;
var
  Volume: PVolume;
  Status: TFileSystemStatus;
begin
  Status := VolumeAtMountRoot(TargetPath, Volume);
  if Status = StatusSuccess then
    Status := RemountVolume(Volume, Options);
  if Status = StatusInUse then
    Result := ErrorBusy
  else if Status = StatusInvalidPath then
    Result := ErrorInvalidArgument
  else
    Result := ErrorFromStatus(Status);
end;

{ The per-mount flags (MountFlag*) Options asks for. }
function MountFlagsOf(const Options: TMountOptions): LongWord;
begin
  Result := 0;
  if Options.ReadOnly then
    Result := Result or MountFlagReadOnly;
  if Options.NoExecute then
    Result := Result or MountFlagNoExecute;
  if Options.NoSetId then
    Result := Result or MountFlagNoSetId;
end;

function ErrorOfMountChange(Status: TFileSystemStatus): LongInt;
begin
  if Status = StatusInvalidPath then
    Result := ErrorInvalidArgument
  else if (Status = StatusInUse) or (Status = StatusNoSpace) then
    Result := ErrorBusy { StatusNoSpace: the mount table is full }
  else
    Result := ErrorFromStatus(Status);
end;

{ CallMountVolume with MountWritePolicy: Options "rw" allows writing
  the format FileSystemType, "ro" stops it. }
function ChangeWritePolicy(const Request: TAbiMountRequest; const Options: TMountOptions): LongInt;
var
  Status: TFileSystemStatus;
begin
  if (Request.FileSystemType[0] = #0) or (Options.ReadOnly = Options.ReadWriteRequested) then
    Exit(ErrorInvalidArgument);
  Status := SetFileSystemWritePolicy(@Request.FileSystemType[0], Options.ReadWriteRequested);
  Result := ErrorFromStatus(Status);
end;

{ The kinds of CallMountVolume request. }
function ApplyMountFlags(Flags: QWord; const Request: TAbiMountRequest; TargetPath: PChar;
  var Options: TMountOptions): LongInt;
const
  PropagationFlags = MountMakeShared or MountMakeSlave or MountMakePrivate or MountMakeUnbindable;
var
  SourcePath: TPathBuffer;
  Status: TFileSystemStatus;
  Change: TPropagationChange;
begin
  if (Flags and PropagationFlags) <> 0 then
  begin
    if ((Flags and not QWord(PropagationFlags or MountRecursive)) <> 0) or
       not PropagationChangeOf(Flags, Change) then
      Exit(ErrorInvalidArgument);
    Status := ChangeMountPropagation(TargetPath, Change, (Flags and MountRecursive) <> 0);
    if Status = StatusInvalidPath then
      Exit(ErrorInvalidArgument);
    if Status = StatusNoSpace then
      Exit(ErrorBusy);
    Exit(ErrorFromStatus(Status));
  end;
  if Flags = MountRemount or MountBind then
    Exit(ErrorOfMountChange(ChangeMountFlags(TargetPath, MountFlagsOf(Options))));
  if (Flags and MountRemount) <> 0 then
  begin
    if Flags <> MountRemount then
      Exit(ErrorInvalidArgument);
    Exit(RemountAt(TargetPath, Options));
  end;
  if (Flags and MountMove) <> 0 then
  begin
    if Flags <> MountMove then
      Exit(ErrorInvalidArgument);
    Result := TranslateUserPath(CurrentProcess, @Request.Source[0], @SourcePath[0], KernelPathCapacity);
    if Result = ErrorNone then
      Result := ErrorOfMountChange(MoveMount(@SourcePath[0], TargetPath));
    Exit;
  end;
  if (Flags and MountBind) = 0 then
    Exit(ErrorInvalidArgument); { MountRecursive alone }
  Result := TranslateUserPath(CurrentProcess, @Request.Source[0], @SourcePath[0], KernelPathCapacity);
  if Result <> ErrorNone then
    Exit;
  Status := BindAtDirectory(@SourcePath[0], TargetPath, (Flags and MountRecursive) <> 0, MountFlagsOf(Options));
  Result := ErrorOfMountChange(Status);
end;

function PerformMountVolume(RequestAddress: QWord; Flags: QWord): Int64;
const
  KnownFlags = MountBind or MountRecursive or MountRemount or MountMakeShared or MountMakeSlave or
    MountMakePrivate or MountMakeUnbindable or MountNewNamespace or MountMove or MountWritePolicy;
var
  Request: PAbiMountRequest;
  Options: TMountOptions;
  ErrorPosition: Integer;
  DriverOptions: array[0..AbiMountTextCapacity - 1] of Char;
  Volume: PVolume;
  Created: Boolean;
  KernelPath: TPathBuffer;
  Error: LongInt;
  Status: TFileSystemStatus;
begin
  if not CallerMaySetAnyAttributes then
    Exit(Failure(ErrorNotPermitted));
  if (Flags and not QWord(KnownFlags)) <> 0 then
    Exit(Failure(ErrorInvalidArgument));
  if (Flags and MountNewNamespace) <> 0 then
  begin
    if Flags <> MountNewNamespace then
      Exit(Failure(ErrorInvalidArgument));
    Exit(Failure(EnterNewNamespace));
  end;
  Request := PAbiMountRequest(AllocateKernelMemory(SizeOf(TAbiMountRequest)));
  if Request = nil then
    Exit(Failure(ErrorOutOfMemory));
  Error := CopyFromUser(Request, RequestAddress, SizeOf(TAbiMountRequest));
  if Error = ErrorNone then
  begin
    Request^.Source[AbiMountTextCapacity - 1] := #0;
    Request^.Target[AbiMountTextCapacity - 1] := #0;
    Request^.FileSystemType[AbiTextCapacity - 1] := #0;
    Request^.Options[AbiMountTextCapacity - 1] := #0;
    SetDefaultMountOptions(Options);
    DriverOptions[0] := #0;
    if IsSharedFolderType(@Request^.FileSystemType[0]) and (Flags = 0) then
    begin
      if not ParseMountOptionsKeepingRest(@Request^.Options[0], Options, @DriverOptions[0],
        SizeOf(DriverOptions), ErrorPosition) then
        Error := ErrorInvalidArgument;
    end
    else if not ParseMountOptions(@Request^.Options[0], Options, ErrorPosition) then
      Error := ErrorInvalidArgument;
  end;
  if (Error = ErrorNone) and (Flags = MountWritePolicy) then
  begin
    Error := ChangeWritePolicy(Request^, Options);
    FreeKernelMemory(Request);
    Exit(Failure(Error));
  end;
  if (Error = ErrorNone) and (Flags <> 0) and (Request^.Target[0] = #0) then
    Error := ErrorInvalidArgument;
  if (Error = ErrorNone) and (Request^.Target[0] <> #0) then
    Error := TranslateUserPath(CurrentProcess, @Request^.Target[0], @KernelPath[0], KernelPathCapacity);
  if (Error = ErrorNone) and (Flags <> 0) then
    Error := ApplyMountFlags(Flags, Request^, @KernelPath[0], Options)
  else if Error = ErrorNone then
  begin
    Error := VolumeForRequest(Request^, Options, @DriverOptions[0], Volume, Created);
    if (Error = ErrorNone) and (Request^.Target[0] <> #0) then
    begin
      Status := MountAtDirectory(Volume, @KernelPath[0]);
      if Status <> StatusSuccess then
      begin
        Error := ErrorFromStatus(Status);
        if Status = StatusNoSpace then
          Error := ErrorBusy; { the mount table is full }
        if Created then
          UnmountVolume(Volume, True);
      end;
    end;
  end;
  FreeKernelMemory(Request);
  Result := Failure(Error);
end;

{ --- Unmounting ------------------------------------------------------ }

type
  TWorkingInside = record
    Paths: array[0..1] of TPathBuffer;
    PathCount: Integer;
    Found: Boolean;
  end;
  PWorkingInside = ^TWorkingInside;

function PathIsWithin(Inner, Outer: PChar): Boolean;
var
  OuterLength: PtrUInt;
begin
  OuterLength := TextLength(Outer);
  if TextIsEqual(Outer, '/') then
    Exit(True);
  Result := MemoryIsEqual(Inner, Outer, OuterLength) and
    ((Inner[OuterLength] = #0) or (Inner[OuterLength] = '/'));
end;

{ Registry lock held: is Process's current directory inside one of the
  paths? (Read without the process's lock: a heuristic, as a directory
  changing meanwhile changes the answer anyway.) }
procedure VisitWorkingDirectory(Process: PProcess; Context: Pointer);
var
  Inside: PWorkingInside;
  Directory: TPathBuffer;
  Index: Integer;
begin
  Inside := PWorkingInside(Context);
  if not Process^.IsUserProcess or Inside^.Found then
    Exit;
  if TextIsEqual(@Process^.RootDirectory[0], '/') then
    CopyText(@Directory[0], @Process^.CurrentDirectory[0], ProcessPathCapacity)
  else
  begin
    CopyText(@Directory[0], @Process^.RootDirectory[0], ProcessPathCapacity);
    if not TextIsEqual(@Process^.CurrentDirectory[0], '/') then
      CopyText(@Directory[TextLength(@Directory[0])], @Process^.CurrentDirectory[0],
        ProcessPathCapacity - TextLength(@Directory[0]));
  end;
  for Index := 0 to Inside^.PathCount - 1 do
    if PathIsWithin(@Directory[0], @Inside^.Paths[Index][0]) then
      Inside^.Found := True;
end;

{ True if a program works in the volume: below its mount point or its
  place in /volumes (paths as programs see them). }
function SomeoneWorksIn(Volume: PVolume; MountPoint: PChar): Boolean;
var
  Inside: PWorkingInside;
begin
  Inside := PWorkingInside(AllocateZeroedKernelMemory(SizeOf(TWorkingInside)));
  if Inside = nil then
    Exit(False);
  CopyText(@Inside^.Paths[0][0], VolumesPrefix, ProcessPathCapacity);
  CopyText(@Inside^.Paths[0][Length(VolumesPrefix)], @Volume^.Name[0], ProcessPathCapacity - Length(VolumesPrefix));
  Inside^.PathCount := 1;
  if (MountPoint <> nil) and (MountPoint^ <> #0) then
  begin
    CopyText(@Inside^.Paths[1][0], MountPoint, ProcessPathCapacity);
    Inside^.PathCount := 2;
  end;
  LockProcessRegistry;
  VisitRunningProcessesLocked(@VisitWorkingDirectory, Inside);
  UnlockProcessRegistry;
  Result := Inside^.Found;
  FreeKernelMemory(Inside);
end;

function PerformUnmountVolume(PathAddress: QWord; Flags: QWord): Int64;
var
  UserPath: TPathBuffer;
  Unrooted: TPathBuffer;
  KernelPath: TPathBuffer;
  Volume: PVolume;
  Error: LongInt;
  Status: TFileSystemStatus;
  Force: Boolean;
  Lazy: Boolean;
begin
  if not CallerMaySetAnyAttributes then
    Exit(Failure(ErrorNotPermitted));
  if (Flags and not QWord(UnmountForce or UnmountLazy)) <> 0 then
    Exit(Failure(ErrorInvalidArgument));
  Force := (Flags and UnmountForce) <> 0;
  Lazy := (Flags and UnmountLazy) <> 0;
  Error := CopyStringFromUser(PathAddress, @UserPath[0], ProcessPathCapacity);
  if Error = ErrorNone then
    Error := UnrootedUserPath(CurrentProcess, @UserPath[0], @Unrooted[0], ProcessPathCapacity);
  if Error = ErrorNone then
    Error := TranslateUserPath(CurrentProcess, @UserPath[0], @KernelPath[0], KernelPathCapacity);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Status := VolumeAtMountRoot(@KernelPath[0], Volume);
  if Status <> StatusSuccess then
  begin
    if Status = StatusInvalidPath then
      Exit(Failure(ErrorInvalidArgument)); { only the root of a mount names it }
    Exit(Failure(ErrorFromStatus(Status)));
  end;
  if not Force and not Lazy and SomeoneWorksIn(Volume, @Unrooted[0]) then
    Exit(Failure(ErrorBusy));
  Status := UnmountAtPath(@KernelPath[0], Force, Lazy, Volume);
  if Status = StatusInvalidPath then
    Result := Failure(ErrorInvalidArgument)
  else
    Result := Failure(ErrorFromStatus(Status));
end;

{ --- Listing --------------------------------------------------------- }

procedure AppendText(Destination: PChar; Capacity: PtrUInt; Text: PChar);
var
  Length: PtrUInt;
begin
  Length := TextLength(Destination);
  CopyText(Destination + Length, Text, Capacity - Length);
end;

{ Where programs see a mount: its mount point's path from the top
  volume's root, the top volume being the system volume ("/tmp") or
  another one ("/volumes/NAME/tmp"). }
procedure UserMountPoint(const Description: TMountDescription; Path: PChar; Capacity: PtrUInt);
begin
  Path[0] := #0;
  if Description.Top <> SystemVolume then
  begin
    AppendText(Path, Capacity, VolumesPrefix);
    AppendText(Path, Capacity, @Description.Top^.Name[0]);
  end;
  AppendText(Path, Capacity, @Description.MountPoint[0]);
  if Path[0] = #0 then
    CopyText(Path, '/', Capacity);
end;

procedure DescribePropagation(const Description: TMountDescription; var Information: TAbiMountInformation);
begin
  Information.PeerGroup := Description.PeerGroup;
  Information.MasterGroup := Description.MasterGroup;
  Information.IsUnbindable := Ord(Description.IsUnbindable);
end;

{ Options as mount lists them: a memory volume's size and mode, a
  shared folder's own options after the common ones. }
procedure FormatVolumeOptions(Volume: PVolume; const Options: TMountOptions; var Information: TAbiMountInformation);
begin
  FormatMountOptions(Options, Volume^.Driver^.HasNoOwners,
    Volume^.Driver^.IsVirtual and (Volume^.DriverOptions[0] = #0),
    @Information.Options[0], AbiMountTextCapacity);
  if Volume^.DriverOptions[0] <> #0 then
  begin
    AppendText(@Information.Options[0], AbiMountTextCapacity, ',');
    AppendText(@Information.Options[0], AbiMountTextCapacity, @Volume^.DriverOptions[0]);
  end;
end;

{ The options of Volume as one mount with MountFlags shows them. }
procedure DescribeOptions(Volume: PVolume; MountFlags: LongWord; var Information: TAbiMountInformation);
var
  Options: TMountOptions;
begin
  Options := Volume^.Options;
  Options.ReadOnly := Options.ReadOnly or ((MountFlags and MountFlagReadOnly) <> 0);
  Options.NoExecute := Options.NoExecute or ((MountFlags and MountFlagNoExecute) <> 0);
  Options.NoSetId := Options.NoSetId or ((MountFlags and MountFlagNoSetId) <> 0);
  FormatVolumeOptions(Volume, Options, Information);
end;

{ Where the caller sees Volume. }
procedure DescribeMountPoint(Volume: PVolume; var Information: TAbiMountInformation);
var
  Description: PMountDescription;
begin
  Information.MountPoint[0] := #0;
  CopyText(@Information.Root[0], '/', AbiMountTextCapacity);
  Description := PMountDescription(AllocateZeroedKernelMemory(SizeOf(TMountDescription)));
  if (Description <> nil) and DescribeVolumeMount(CurrentMountNamespace, Volume, Description^) then
  begin
    DescribePropagation(Description^, Information);
    DescribeOptions(Volume, Description^.Flags, Information);
    if Description^.Kind = MountKindVolume then
    begin
      Information.IsAtDirectory := 1;
      UserMountPoint(Description^, @Information.MountPoint[0], AbiMountTextCapacity);
    end;
  end;
  FreeKernelMemory(Description);
  if Information.IsAtDirectory <> 0 then
    Exit;
  if Volume = SystemVolume then
    CopyText(@Information.MountPoint[0], '/', AbiMountTextCapacity)
  else
  begin
    AppendText(@Information.MountPoint[0], AbiMountTextCapacity, VolumesPrefix);
    AppendText(@Information.MountPoint[0], AbiMountTextCapacity, @Volume^.Name[0]);
  end;
end;

procedure DescribeVolume(Volume: PVolume; var Information: TAbiMountInformation);
begin
  CopyText(@Information.Name[0], @Volume^.Name[0], AbiTextCapacity);
  if Volume^.Device <> nil then
  begin
    CopyText(@Information.Source[0], DevicePrefix, AbiTextCapacity);
    AppendText(@Information.Source[0], AbiTextCapacity, @Volume^.Device^.Name[0]);
  end
  else if Volume^.Source[0] <> #0 then
    CopyText(@Information.Source[0], @Volume^.Source[0], AbiTextCapacity)
  else
    CopyText(@Information.Source[0], @Volume^.TypeName[0], AbiTextCapacity);
  CopyText(@Information.FileSystemType[0], @Volume^.TypeName[0], AbiTextCapacity);
  FormatVolumeOptions(Volume, Volume^.Options, Information);
  Information.VolumeNumber := Volume^.Number;
end;

{ The BindIndex-th bind mount of the caller's namespace; False after
  the last. }
function DescribeBindMount(BindIndex: QWord; var Information: TAbiMountInformation): Boolean;
var
  Description: PMountDescription;
  Index: Integer;
  Seen: QWord;
begin
  Result := False;
  Description := PMountDescription(AllocateZeroedKernelMemory(SizeOf(TMountDescription)));
  if Description = nil then
    Exit;
  Index := 0;
  Seen := 0;
  while DescribeMount(CurrentMountNamespace, Index, Description^) do
  begin
    if Description^.Kind = MountKindBind then
    begin
      if Seen = BindIndex then
      begin
        DescribeVolume(Description^.Child, Information);
        DescribeOptions(Description^.Child, Description^.Flags, Information);
        Information.IsAtDirectory := 1;
        Information.IsBindMount := 1;
        UserMountPoint(Description^, @Information.MountPoint[0], AbiMountTextCapacity);
        CopyText(@Information.Root[0], @Description^.Root[0], AbiMountTextCapacity);
        DescribePropagation(Description^, Information);
        Result := True;
        Break;
      end;
      Inc(Seen);
    end;
    Inc(Index);
  end;
  FreeKernelMemory(Description);
end;

function PerformListMounts(Index: QWord; InformationAddress: QWord): Int64;
var
  Volume: PVolume;
  Information: TAbiMountInformation;
  Count: QWord;
begin
  FillMemory(@Information, SizeOf(Information), 0);
  Count := QWord(VolumeCount);
  if Index < Count then
  begin
    Volume := VolumeAt(Integer(Index));
    if Volume = nil then
      Exit(0);
    DescribeVolume(Volume, Information);
    DescribeMountPoint(Volume, Information);
  end
  else if not DescribeBindMount(Index - Count, Information) then
    Exit(0);
  Result := Failure(CopyToUser(InformationAddress, @Information, SizeOf(Information)));
  if Result = 0 then
    Result := 1;
end;

{ --- File times ------------------------------------------------------- }

procedure SetPreciseTime(out Time: TAbiPreciseTime; Seconds: Int64; Nanoseconds: LongWord);
begin
  Time.Seconds := Seconds;
  Time.Nanoseconds := Nanoseconds;
  Time.Reserved := 0;
end;

function PerformGetFileTimes(PathAddress: QWord; Handle: Int64; Flags: QWord; TimesAddress: QWord): Int64;
var
  KernelPath: PPathBuffer;
  Information: TNodeInformation;
  Times: TAbiFileTimes;
  Status: TFileSystemStatus;
  Error: LongInt;
  Process: PProcess;
  Kind: THandleKind;
  ObjectBody: Pointer;
  Found: Boolean;
begin
  if PathAddress <> 0 then
  begin
    Error := FetchKernelPath(PathAddress, KernelPath);
    if Error <> ErrorNone then
      Exit(Failure(Error));
    Status := DescribePath(@KernelPath^[0], (Flags and FileTimesFollowLinks) <> 0, Information);
    FreeKernelMemory(KernelPath);
  end
  else
  begin
    Process := CurrentProcess;
    AcquireMutex(Process^.Lock);
    Found := LookupHandle(Process^.Handles, Handle, Kind, ObjectBody);
    ReleaseMutex(Process^.Lock);
    if not Found then
      Exit(Failure(ErrorBadHandle));
    if Kind <> HandleKindFile then
      Exit(Failure(ErrorUnsupported));
    Status := GetFileInformation(POpenFile(ObjectBody), Information);
  end;
  if Status <> StatusSuccess then
    Exit(Failure(ErrorFromStatus(Status)));
  FillMemory(@Times, SizeOf(Times), 0);
  SetPreciseTime(Times.Access, Information.AccessTime, Information.AccessNanoseconds);
  SetPreciseTime(Times.Modification, Information.ModificationTime, Information.ModificationNanoseconds);
  SetPreciseTime(Times.Change, Information.ChangeTime, Information.ChangeNanoseconds);
  SetPreciseTime(Times.Birth, Information.BirthTime, Information.BirthNanoseconds);
  if Information.BirthTime <> 0 then
    Times.Flags := FileTimesHasBirthTime;
  Result := Failure(CopyToUser(TimesAddress, @Times, SizeOf(Times)));
end;

end.
