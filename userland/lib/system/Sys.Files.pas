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
  Files and directories.

  Thin, typed layer over the file system calls. Functions returning Int64
  give a handle (or count) on success and a negative error code on
  failure; functions returning LongInt give 0 or an error code.
}
unit Sys.Files;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

type
  TFileInformation = TAbiFileInformation;
  TDirectoryEntry = TAbiDirectoryEntry;

const
  PathCapacity = 1024;

function OpenFile(Path: PChar; Flags: LongWord): Int64;
procedure CloseFile(Handle: Int64);
function ReadFile(Handle: Int64; Buffer: Pointer; Count: QWord): Int64;
function WriteFile(Handle: Int64; Buffer: Pointer; Count: QWord): Int64;
{ Writes everything (retrying partial writes); 0 or an error code. }
function WriteAll(Handle: Int64; Buffer: Pointer; Count: QWord): LongInt;
function SeekFile(Handle: Int64; Offset: Int64; Origin: LongWord): Int64;
function SetFileSize(Handle: Int64; Size: QWord): LongInt;
{ Reads or writes Count bytes at Offset of the file without moving the
  handle's position (pread, pwrite); the bytes moved or a negative error
  code. }
function ReadFileAt(Handle: Int64; Buffer: Pointer; Count, Offset: QWord): Int64;
function WriteFileAt(Handle: Int64; Buffer: Pointer; Count, Offset: QWord): Int64;

function GetFileInformation(Path: PChar; out Information: TFileInformation): LongInt;
{ Describes a symbolic link itself rather than what it points to. }
function GetLinkInformation(Path: PChar; out Information: TFileInformation): LongInt;
function GetHandleInformation(Handle: Int64; out Information: TFileInformation): LongInt;
function PathExists(Path: PChar): Boolean;
function IsDirectory(Path: PChar): Boolean;

{ Reads the next entry; returns False at the end (or on an error). }
function ReadDirectoryEntry(Handle: Int64; out Entry: TDirectoryEntry): Boolean;

function CreateDirectory(Path: PChar): LongInt;
function RemovePath(Path: PChar): LongInt;
function RenamePath(SourcePath, TargetPath: PChar): LongInt;
function CreateSymbolicLink(Target, Path: PChar): LongInt;
function ReadSymbolicLink(Path: PChar; Buffer: PChar; Capacity: QWord): LongInt;
{ What the symbolic link Path points to; 0 or an error code. }
function ReadLinkTarget(const Path: string; out Target: string): LongInt;

function GetCurrentDirectory(Buffer: PChar; Capacity: QWord): LongInt;
{ The current directory; 0 or an error code. }
function CurrentDirectoryPath(out Path: string): LongInt;
function ChangeDirectory(Path: PChar): LongInt;

function SyncFileSystems: LongInt;
{ Waits until what was written to the file behind Handle is on the disk
  (DataOnly: its contents, as fdatasync). }
function SyncFile(Handle: Int64; DataOnly: Boolean = False): LongInt;

type
  TAttributeChanges = TAbiAttributeChanges;

{ Applies Changes (see the Change* flags). FollowLinks decides whether a
  final symbolic link or what it points to is changed. }
function SetPathAttributes(Path: PChar; const Changes: TAttributeChanges;
  FollowLinks: Boolean): LongInt;
function ChangeMode(Path: PChar; Mode: LongWord): LongInt;
function ChangeOwner(Path: PChar; OwnerId, GroupId: Int64; FollowLinks: Boolean): LongInt;
{ Times in seconds since 1970; a negative value leaves that time alone. }
function SetFileTimes(Path: PChar; ModificationTime, AccessTime: Int64;
  FollowLinks: Boolean): LongInt;
{ Sets the chosen times to the current time; this is allowed to anyone
  who may write the file, not just its owner. }
function SetFileTimesToNow(Path: PChar; ChangeModification, ChangeAccess: Boolean;
  FollowLinks: Boolean): LongInt;

type
  { What to do with one time (utimensat): leave it, make it the current
    time, or give it to the nanosecond. }
  TFileTimeChoice = (FileTimeUnchanged, FileTimeNow, FileTimeGiven);
  TFileTimeSetting = record
    Choice: TFileTimeChoice;
    Seconds: Int64;
    Nanoseconds: LongWord;
  end;

function FileTimeUnchangedSetting: TFileTimeSetting;
function FileTimeNowSetting: TFileTimeSetting;
function FileTimeGivenSetting(Seconds: Int64; Nanoseconds: LongWord = 0): TFileTimeSetting;
{ Sets the access and modification times of Path to the nanosecond
  (ErrorInvalidArgument for nanoseconds past 999999999). When every time
  changed is "now", anyone who may write the file may do it. }
function SetFileTimesPrecisely(Path: PChar; const AccessTime, ModificationTime: TFileTimeSetting;
  FollowLinks: Boolean): LongInt;
{ The same for the file behind an open handle. }
function SetHandleFileTimes(Handle: Int64; const AccessTime, ModificationTime: TFileTimeSetting): LongInt;
{ Creates a named pipe. }
function CreateFifo(Path: PChar): LongInt;
{ The permission bits taken away from files this program creates. }
function CurrentUmask: LongWord;
function CreateHardLink(ExistingPath, NewPath: PChar): LongInt;

{ An advisory lock on the whole file or directory behind Handle
  (FileLockShared or FileLockExclusive, with FileLockNoWait not to wait;
  see ControlLockFile). It lasts until UnlockFile or until the handle
  (and every copy of it) is closed. 0 or an error code: ErrorWouldBlock
  when FileLockNoWait is given and the lock is taken. }
function LockFile(Handle: Int64; Flags: LongWord): LongInt;
function UnlockFile(Handle: Int64): LongInt;

const
  { What CheckPathAccess asks for (or'ed). }
  PathAccessRead = 4;
  PathAccessWrite = 2;
  PathAccessExecute = 1;

{ Whether this program's (real) user may read, write or execute what
  Path names, by its mode, owner and group as the kernel checks them
  (POSIX's access()): ErrorNone, ErrorAccessDenied, or the error that
  kept Path from being looked at (ErrorNotFound ...). Root may read and
  write anything, and execute what has an execute bit (or is a
  directory). A volume mounted read-only is not looked at. }
function CheckPathAccess(Path: PChar; Access: LongWord): LongInt;

implementation

uses
  Runtime.Memory,
  Sys.Kernel,
  Sys.Errors;

function OpenFile(Path: PChar; Flags: LongWord): Int64;
begin
  Result := KernelOpen(Path, Flags);
end;

procedure CloseFile(Handle: Int64);
begin
  KernelClose(Handle);
end;

function ReadFile(Handle: Int64; Buffer: Pointer; Count: QWord): Int64;
begin
  Result := KernelRead(Handle, Buffer, Count);
end;

function WriteFile(Handle: Int64; Buffer: Pointer; Count: QWord): Int64;
begin
  Result := KernelWrite(Handle, Buffer, Count);
end;

function WriteAll(Handle: Int64; Buffer: Pointer; Count: QWord): LongInt;
var
  Written: QWord;
  WriteResult: Int64;
begin
  Written := 0;
  while Written < Count do
  begin
    WriteResult := KernelWrite(Handle, PByte(Buffer) + Written, Count - Written);
    if WriteResult < 0 then
      Exit(ErrorCodeOf(WriteResult));
    if WriteResult = 0 then
      Exit(ErrorIo);
    Written := Written + QWord(WriteResult);
  end;
  Result := ErrorNone;
end;

function SeekFile(Handle: Int64; Offset: Int64; Origin: LongWord): Int64;
begin
  Result := KernelSeek(Handle, Offset, Origin);
end;

function SetFileSize(Handle: Int64; Size: QWord): LongInt;
begin
  Result := ErrorCodeOf(KernelSetFileSize(Handle, Size));
end;

function ReadFileAt(Handle: Int64; Buffer: Pointer; Count, Offset: QWord): Int64;
begin
  Result := SystemCall(CallReadAt, QWord(Handle), QWord(Buffer), Count, Offset, 0, 0);
end;

function WriteFileAt(Handle: Int64; Buffer: Pointer; Count, Offset: QWord): Int64;
begin
  Result := SystemCall(CallWriteAt, QWord(Handle), QWord(Buffer), Count, Offset, 0, 0);
end;

function GetFileInformation(Path: PChar; out Information: TFileInformation): LongInt;
begin
  Result := ErrorCodeOf(KernelGetPathInformation(Path, Information, True));
end;

function GetLinkInformation(Path: PChar; out Information: TFileInformation): LongInt;
begin
  Result := ErrorCodeOf(KernelGetPathInformation(Path, Information, False));
end;

function GetHandleInformation(Handle: Int64; out Information: TFileInformation): LongInt;
begin
  Result := ErrorCodeOf(KernelGetHandleInformation(Handle, Information));
end;

function PathExists(Path: PChar): Boolean;
var
  Information: TFileInformation;
begin
  Result := GetLinkInformation(Path, Information) = ErrorNone;
end;

function IsDirectory(Path: PChar): Boolean;
var
  Information: TFileInformation;
begin
  Result := (GetFileInformation(Path, Information) = ErrorNone) and (Information.Kind = KindDirectory);
end;

function ReadDirectoryEntry(Handle: Int64; out Entry: TDirectoryEntry): Boolean;
begin
  Result := KernelReadDirectory(Handle, Entry) > 0;
end;

function CreateDirectory(Path: PChar): LongInt;
begin
  Result := ErrorCodeOf(KernelCreateDirectory(Path));
end;

function RemovePath(Path: PChar): LongInt;
begin
  Result := ErrorCodeOf(KernelRemove(Path));
end;

function RenamePath(SourcePath, TargetPath: PChar): LongInt;
begin
  Result := ErrorCodeOf(KernelRename(SourcePath, TargetPath));
end;

function CreateSymbolicLink(Target, Path: PChar): LongInt;
begin
  Result := ErrorCodeOf(KernelCreateSymbolicLink(Target, Path));
end;

function ReadSymbolicLink(Path: PChar; Buffer: PChar; Capacity: QWord): LongInt;
begin
  Result := ErrorCodeOf(KernelReadSymbolicLink(Path, Buffer, Capacity));
end;

function ReadLinkTarget(const Path: string; out Target: string): LongInt;
var
  Buffer: array[0..PathCapacity - 1] of Char;
begin
  Target := '';
  Result := ReadSymbolicLink(PChar(Path), @Buffer[0], PathCapacity);
  if Result = ErrorNone then
    Target := PChar(@Buffer[0]);
end;

function CurrentDirectoryPath(out Path: string): LongInt;
var
  Buffer: array[0..PathCapacity - 1] of Char;
begin
  Path := '';
  Result := GetCurrentDirectory(@Buffer[0], PathCapacity);
  if Result = ErrorNone then
    Path := PChar(@Buffer[0]);
end;

function GetCurrentDirectory(Buffer: PChar; Capacity: QWord): LongInt;
begin
  Result := ErrorCodeOf(KernelGetCurrentDirectory(Buffer, Capacity));
end;

function ChangeDirectory(Path: PChar): LongInt;
begin
  Result := ErrorCodeOf(KernelSetCurrentDirectory(Path));
end;

function SyncFileSystems: LongInt;
begin
  Result := ErrorCodeOf(KernelSync);
end;

function SyncFile(Handle: Int64; DataOnly: Boolean): LongInt;
var
  Flags: QWord;
begin
  Flags := 0;
  if DataOnly then
    Flags := SyncHandleDataOnly;
  Result := ErrorCodeOf(SystemCall(CallSyncHandle, QWord(Handle), Flags, 0, 0, 0, 0));
end;

function SetPathAttributes(Path: PChar; const Changes: TAttributeChanges;
  FollowLinks: Boolean): LongInt;
begin
  Result := ErrorCodeOf(KernelSetPathAttributes(Path, Changes, FollowLinks));
end;

function ChangeMode(Path: PChar; Mode: LongWord): LongInt;
var
  Changes: TAttributeChanges;
begin
  ZeroMemory(@Changes, SizeOf(Changes));
  Changes.Fields := ChangeFieldMode;
  Changes.Mode := Mode;
  Result := SetPathAttributes(Path, Changes, True);
end;

{ A negative id leaves that one alone. }
function ChangeOwner(Path: PChar; OwnerId, GroupId: Int64; FollowLinks: Boolean): LongInt;
var
  Changes: TAttributeChanges;
begin
  ZeroMemory(@Changes, SizeOf(Changes));
  if OwnerId >= 0 then
  begin
    Changes.Fields := Changes.Fields or ChangeFieldOwner;
    Changes.OwnerId := LongWord(OwnerId);
  end;
  if GroupId >= 0 then
  begin
    Changes.Fields := Changes.Fields or ChangeFieldGroup;
    Changes.GroupId := LongWord(GroupId);
  end;
  if Changes.Fields = 0 then
    Exit(ErrorNone);
  Result := SetPathAttributes(Path, Changes, FollowLinks);
end;

function SetFileTimesToNow(Path: PChar; ChangeModification, ChangeAccess: Boolean;
  FollowLinks: Boolean): LongInt;
var
  Changes: TAttributeChanges;
begin
  ZeroMemory(@Changes, SizeOf(Changes));
  Changes.Fields := ChangeFieldTimesAreNow;
  if ChangeModification then
    Changes.Fields := Changes.Fields or ChangeFieldModificationTime;
  if ChangeAccess then
    Changes.Fields := Changes.Fields or ChangeFieldAccessTime;
  Result := ErrorCodeOf(KernelSetPathAttributes(Path, Changes, FollowLinks));
end;

function FileTimeUnchangedSetting: TFileTimeSetting;
begin
  Result.Choice := FileTimeUnchanged;
  Result.Seconds := 0;
  Result.Nanoseconds := 0;
end;

function FileTimeNowSetting: TFileTimeSetting;
begin
  Result.Choice := FileTimeNow;
  Result.Seconds := 0;
  Result.Nanoseconds := 0;
end;

function FileTimeGivenSetting(Seconds: Int64; Nanoseconds: LongWord): TFileTimeSetting;
begin
  Result.Choice := FileTimeGiven;
  Result.Seconds := Seconds;
  Result.Nanoseconds := Nanoseconds;
end;

{ The changes for two time settings; False for nanoseconds out of range. }
function TimeChangesOf(const AccessTime, ModificationTime: TFileTimeSetting;
  out Changes: TAttributeChanges): Boolean;
begin
  ZeroMemory(@Changes, SizeOf(Changes));
  Result := ((AccessTime.Choice <> FileTimeGiven) or (AccessTime.Nanoseconds <= 999999999)) and
    ((ModificationTime.Choice <> FileTimeGiven) or (ModificationTime.Nanoseconds <= 999999999));
  if not Result then
    Exit;
  Changes.Fields := ChangeFieldNanoseconds;
  case AccessTime.Choice of
    FileTimeNow: Changes.Fields := Changes.Fields or ChangeFieldAccessTimeIsNow;
    FileTimeGiven:
      begin
        Changes.Fields := Changes.Fields or ChangeFieldAccessTime;
        Changes.AccessTime := AccessTime.Seconds;
        Changes.AccessNanoseconds := AccessTime.Nanoseconds;
      end;
  end;
  case ModificationTime.Choice of
    FileTimeNow: Changes.Fields := Changes.Fields or ChangeFieldModificationTimeIsNow;
    FileTimeGiven:
      begin
        Changes.Fields := Changes.Fields or ChangeFieldModificationTime;
        Changes.ModificationTime := ModificationTime.Seconds;
        Changes.ModificationNanoseconds := ModificationTime.Nanoseconds;
      end;
  end;
end;

function SetFileTimesPrecisely(Path: PChar; const AccessTime, ModificationTime: TFileTimeSetting;
  FollowLinks: Boolean): LongInt;
var
  Changes: TAttributeChanges;
begin
  if not TimeChangesOf(AccessTime, ModificationTime, Changes) then
    Exit(ErrorInvalidArgument);
  if Changes.Fields = ChangeFieldNanoseconds then
    Exit(ErrorNone);
  Result := ErrorCodeOf(KernelSetPathAttributes(Path, Changes, FollowLinks));
end;

function SetHandleFileTimes(Handle: Int64; const AccessTime, ModificationTime: TFileTimeSetting): LongInt;
var
  Changes: TAttributeChanges;
begin
  if not TimeChangesOf(AccessTime, ModificationTime, Changes) then
    Exit(ErrorInvalidArgument);
  if Changes.Fields = ChangeFieldNanoseconds then
    Exit(ErrorNone);
  Result := ErrorCodeOf(SystemCall(CallSetHandleAttributes, QWord(Handle), QWord(@Changes), 0, 0, 0, 0));
end;

function CurrentUmask: LongWord;
begin
  { The only way to read the mask is to set it and put it back. }
  Result := LongWord(KernelSetUmask(0));
  KernelSetUmask(Result);
end;

function CreateFifo(Path: PChar): LongInt;
begin
  Result := ErrorCodeOf(KernelCreateFifo(Path));
end;

function SetFileTimes(Path: PChar; ModificationTime, AccessTime: Int64;
  FollowLinks: Boolean): LongInt;
var
  Changes: TAttributeChanges;
begin
  ZeroMemory(@Changes, SizeOf(Changes));
  if ModificationTime >= 0 then
  begin
    Changes.Fields := Changes.Fields or ChangeFieldModificationTime;
    Changes.ModificationTime := ModificationTime;
  end;
  if AccessTime >= 0 then
  begin
    Changes.Fields := Changes.Fields or ChangeFieldAccessTime;
    Changes.AccessTime := AccessTime;
  end;
  if Changes.Fields = 0 then
    Exit(ErrorNone);
  Result := SetPathAttributes(Path, Changes, FollowLinks);
end;

function CreateHardLink(ExistingPath, NewPath: PChar): LongInt;
begin
  Result := ErrorCodeOf(KernelCreateHardLink(ExistingPath, NewPath));
end;

function LockFile(Handle: Int64; Flags: LongWord): LongInt;
begin
  Result := ErrorCodeOf(KernelControlHandle(Handle, ControlLockFile, Flags));
end;

function UnlockFile(Handle: Int64): LongInt;
begin
  Result := ErrorCodeOf(KernelControlHandle(Handle, ControlUnlockFile, 0));
end;

function CheckPathAccess(Path: PChar; Access: LongWord): LongInt;
var
  Information: TFileInformation;
  Credentials: TAbiCredentials;
  Allowed: LongWord;
  Index: LongInt;
  InGroup: Boolean;
begin
  Result := GetFileInformation(Path, Information);
  if Result <> ErrorNone then
    Exit;
  if KernelGetCredentials(Credentials) < 0 then
    Exit(ErrorNone);
  if Credentials.RealUserId = 0 then
  begin
    if ((Access and PathAccessExecute) <> 0) and ((Information.Mode and &111) = 0)
      and (Information.Kind <> KindDirectory) then
      Exit(ErrorAccessDenied);
    Exit(ErrorNone);
  end;
  if Credentials.RealUserId = Information.OwnerId then
    Allowed := (Information.Mode shr 6) and 7
  else
  begin
    InGroup := Credentials.RealGroupId = Information.GroupId;
    Index := 0;
    while not InGroup and (Index < LongInt(Credentials.GroupCount)) and (Index <= High(Credentials.Groups)) do
    begin
      InGroup := Credentials.Groups[Index] = Information.GroupId;
      Inc(Index);
    end;
    if InGroup then
      Allowed := (Information.Mode shr 3) and 7
    else
      Allowed := Information.Mode and 7;
  end;
  if (Access and 7 and not Allowed) <> 0 then
    Result := ErrorAccessDenied
  else
    Result := ErrorNone;
end;

end.
