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
  System calls of the POSIX block for memory and threads (the C
  library's): CallMapMemory (mmap), CallUnmapMemory (munmap),
  CallProtectMapping (mprotect), CallDiscardMemory (madvise's
  MADV_DONTNEED), CallCreateThreadOnStack (a thread on a stack the
  caller made, as pthread_create wants) and CallCreateThreadStorage (the thread data of
  such a thread in a Pascal program, Processes.ThreadStorage). The
  mapping work is Processes.MemoryMapping's.
}
unit Processes.PosixMemoryCalls;

{$mode objfpc}

interface

function PerformMapMemory(Address, Length, Protection, Flags: QWord; Handle: Int64; Offset: QWord): Int64;
function PerformUnmapMemory(Address, Length: QWord): Int64;
{ CallProtectMapping (mprotect, Processes.MappingProtection). }
function PerformProtectMapping(Address, Length, Protection: QWord): Int64;
{ CallDiscardMemory (madvise MADV_DONTNEED). }
function PerformDiscardMemory(Address, Length: QWord): Int64;
function PerformCreateThreadOnStack(EntryPoint, Argument, StackPointer: QWord): Int64;
function PerformCreateThreadStorage: Int64;

implementation

uses
  Abi.SystemCalls,
  Memory.Layout,
  Memory.Arch.PageTables,
  Kernel.Mutex,
  Objects.Manager,
  Processes.Process,
  Processes.Thread,
  Processes.Handles,
  Processes.ObjectCalls,
  Processes.MappedFiles,
  Processes.MappedFileChanges,
  Processes.MemoryMapping,
  Processes.MappingProtection,
  Processes.UserThread,
  Processes.AddressSpace,
  Processes.MappingCalls,
  Processes.ThreadStorage,
  FileSystem.Files;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function PerformMapMemory(Address, Length, Protection, Flags: QWord; Handle: Int64; Offset: QWord): Int64;
var
  OpenDevice: Pointer;
  OpenedFile: POpenFile;
  MappedFile: PMappedFile;
  IsPrivate: Boolean;
  HandleIsWritable: Boolean;
  Error: LongInt;
  Start: QWord;
begin
  MappedFile := nil;
  IsPrivate := (Flags and PosixMapPrivate) <> 0;
  HandleIsWritable := False;
  if ((Flags and PosixMapAnonymous) <> 0) and ((Flags and PosixMapShared) <> 0) then
  begin
    { Shared anonymous memory: the same pages in the children fork
      makes (an anonymous mapped file, not copied on write). }
    if (Length = 0) or (Length > MaximumMappedFileBytes) then
      Exit(Failure(ErrorInvalidArgument));
    Error := CreateAnonymousMappedFile(Length, MappedFile);
    if Error <> ErrorNone then
      Exit(Failure(Error));
    HandleIsWritable := True;
    Offset := 0;
  end
  else if (Flags and PosixMapAnonymous) = 0 then
  begin
    { A device's memory (a graphics buffer object at its offset): a
      shared mapping wherever the kernel puts it. }
    OpenDevice := ReferenceHandleOfKind(Handle, HandleKindDevice);
    if OpenDevice <> nil then
    begin
      DereferenceObject(OpenDevice);
      if ((Flags and PosixMapFixed) <> 0) or ((Flags and PosixMapShared) = 0) then
        Exit(Failure(ErrorInvalidArgument));
      Exit(PerformMapHandle(Handle, Offset, Length, 0));
    end;
    OpenedFile := POpenFile(ReferenceHandleOfKind(Handle, HandleKindFile));
    if OpenedFile = nil then
      Exit(Failure(ErrorBadHandle));
    HandleIsWritable := (OpenedFile^.Flags and OpenForWriting) <> 0;
    Error := AcquireMappedFile(OpenedFile, IsPrivate, MappedFile);
    { A shared mapping through a writable handle may write the file
      (now, or after mprotect): the mapped file keeps a way to. }
    if (Error = ErrorNone) and not IsPrivate and HandleIsWritable then
    begin
      Error := PrepareMappedFileForWriting(MappedFile, OpenedFile);
      if Error <> ErrorNone then
        ReleaseMappedFile(MappedFile, IsPrivate);
    end;
    DereferenceObject(OpenedFile);
    if Error <> ErrorNone then
      Exit(Failure(Error));
  end;
  Error := MapMemory(CurrentProcess^.AddressSpace, Address, Length, Protection, Flags, MappedFile,
    Offset, HandleIsWritable, Start);
  if Error <> ErrorNone then
  begin
    if MappedFile <> nil then
      ReleaseMappedFile(MappedFile, IsPrivate);
    Exit(Failure(Error));
  end;
  { MAP_FIXED may have replaced a writable mapping. }
  FlushPendingMappedFileWriteBacks;
  Result := Int64(Start);
end;

function PerformUnmapMemory(Address, Length: QWord): Int64;
begin
  { A device's or a section's mapping goes whole (as CallFreeMemory). }
  if (Length <> 0) and IsWholeHandleMapping(CurrentProcess^.AddressSpace, Address, Length) then
    Exit(-Int64(FreeUserMemory(CurrentProcess^.AddressSpace, Address)));
  Result := -Int64(UnmapMemory(CurrentProcess^.AddressSpace, Address, Length));
  { What an unmapped writable mapping wrote reaches the file. }
  FlushPendingMappedFileWriteBacks;
end;

function PerformProtectMapping(Address, Length, Protection: QWord): Int64;
begin
  Result := -Int64(ProtectMapping(CurrentProcess^.AddressSpace, Address, Length, Protection));
end;

function PerformDiscardMemory(Address, Length: QWord): Int64;
begin
  Result := -Int64(DiscardMemory(CurrentProcess^.AddressSpace, Address, Length));
end;

function PerformCreateThreadOnStack(EntryPoint, Argument, StackPointer: QWord): Int64;
var
  Process: PProcess;
  Thread: PThread;
  Error: LongInt;
  Handle: Integer;
begin
  Process := CurrentProcess;
  if (EntryPoint = 0) or (EntryPoint >= UserSpaceLimit) or (StackPointer = 0) or
     (StackPointer >= UserSpaceLimit) or ((StackPointer and 15) <> 0) then
    Exit(Failure(ErrorInvalidArgument));
  { The handle first: a thread, once started, cannot be taken back, so
    the call must not fail after it. }
  AcquireMutex(Process^.Lock);
  Handle := ReserveHandle(Process^.Handles);
  ReleaseMutex(Process^.Lock);
  if Handle < 0 then
    Exit(Failure(ErrorTooManyHandles));
  { The stack is the caller's (StackStart 0): it stays when the thread
    ends. }
  Error := StartUserThread(Process, EntryPoint, StackPointer, Argument, 0, @Process^.Name[0], True, Thread);
  AcquireMutex(Process^.Lock);
  if Error = ErrorNone then
    FillReservedHandle(Process^.Handles, Handle, HandleKindThread, Thread)
  else
    CancelReservedHandle(Process^.Handles, Handle);
  ReleaseMutex(Process^.Lock);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  DereferenceObject(Thread);
  Result := Handle;
end;

function PerformCreateThreadStorage: Int64;
var
  RegionStart: QWord;
  ThreadPointer: QWord;
  Error: LongInt;
begin
  { Nobody releases the region but the process's end: the control block
    must outlive its thread for pthread_join (mlibc keeps them all). }
  Error := CreateThreadStorage(CurrentProcess, RegionStart, ThreadPointer);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := Int64(ThreadPointer);
end;

end.
