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
  Mapping a handle's memory into the program.

  CallMapHandle maps Length bytes at Offset of what a handle stands for:
  a device that offers memory (the display's framebuffer), or a section.
  For a device, the driver says which physical memory that is and
  whether writes may be combined (Io.DeviceFiles.QueryDeviceMapping);
  the pages go into a device region of the address space
  (Processes.AddressSpace), writable if the handle was opened for
  writing - or, for a device whose memory is ordinary pages (a graphics
  buffer object), which pages, mapped like a section's. A section's pages are mapped writable, each with a reference
  of its own. A regular file is mapped through its mapped file
  (Processes.MappedFiles): shared (writable with MapWritable if the
  handle was opened for writing: what is written reaches the file), or
  copy on write (MapPrivate, writable with MapWritable), its pages read
  when first touched (Processes.VirtualMemory). The program unmaps it with
  CallFreeMemory, and it goes with the address space otherwise; the
  device's memory is never freed by either.
}
unit Processes.MappingCalls;

{$mode objfpc}

interface

function PerformMapHandle(Handle: Int64; Offset, Length, Flags: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Memory.Layout,
  Memory.Arch.PageTables,
  Kernel.Mutex,
  Io.Manager,
  Io.DeviceFiles,
  Objects.Manager,
  Processes.Handles,
  Processes.Process,
  Processes.Thread,
  Processes.AddressSpace,
  Processes.ObjectCalls,
  Processes.MappedFiles,
  Processes.VirtualMemory,
  Processes.DeviceMappings,
  FileSystem.Files,
  Objects.Sections;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

{ The device file behind Handle, referenced; nil if it is not one. }
function ReferenceDeviceFile(Handle: Int64): PDeviceFile;
var
  Process: PProcess;
  Kind: THandleKind;
  ObjectBody: Pointer;
begin
  Result := nil;
  Process := CurrentProcess;
  AcquireMutex(Process^.Lock);
  if LookupHandle(Process^.Handles, Handle, Kind, ObjectBody) and (Kind = HandleKindDevice) then
  begin
    ReferenceObject(ObjectBody);
    Result := PDeviceFile(ObjectBody);
  end;
  ReleaseMutex(Process^.Lock);
end;

function MapSection(Handle: Int64; Offset, Length: QWord): Int64;
var
  Section: PSectionObject;
  Error: LongInt;
  Start: QWord;
  FirstPage: QWord;
begin
  Section := PSectionObject(ReferenceHandleOfKind(Handle, HandleKindSection));
  if Section = nil then
    Exit(Failure(ErrorBadHandle));
  FirstPage := Offset shr PageShift;
  if (FirstPage >= Section^.PageCount) or ((Length shr PageShift) > Section^.PageCount - FirstPage) then
    Error := ErrorInvalidArgument
  else
    Error := MapPagesIntoAddressSpace(CurrentProcess^.AddressSpace, Section^.Pages + FirstPage,
      Length shr PageShift, True, 0, Start);
  DereferenceObject(Section);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := Int64(Start);
end;

{ A regular file: its mapped file's pages. }
function MapFile(OpenedFile: POpenFile; Offset, Length, Flags: QWord): Int64;
var
  MappedFile: PMappedFile;
  IsPrivate: Boolean;
  HandleIsWritable: Boolean;
  Error: LongInt;
  Start: QWord;
begin
  if Flags > High(LongWord) then
    Exit(Failure(ErrorInvalidArgument));
  IsPrivate := (Flags and MapPrivate) <> 0;
  HandleIsWritable := (OpenedFile^.Flags and OpenForWriting) <> 0;
  Error := AcquireMappedFile(OpenedFile, IsPrivate, MappedFile);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  if not IsPrivate and HandleIsWritable then
    Error := PrepareMappedFileForWriting(MappedFile, OpenedFile);
  if Error = ErrorNone then
    Error := MapFileIntoAddressSpace(CurrentProcess^.AddressSpace, MappedFile, Offset, Length,
      LongWord(Flags), HandleIsWritable, Start);
  if Error <> ErrorNone then
  begin
    ReleaseMappedFile(MappedFile, IsPrivate);
    Exit(Failure(Error));
  end;
  Result := Int64(Start);
end;

function PerformMapHandle(Handle: Int64; Offset, Length, Flags: QWord): Int64;
var
  OpenFile: PDeviceFile;
  OpenedFile: POpenFile;
  Physical: QWord;
  WriteCombining: Boolean;
  Uncached: Boolean;
  Pages: Pointer;
  Error: LongInt;
  Start: QWord;
  CacheMapping: LongWord;
begin
  if (Offset and PageOffsetMask) <> 0 then
    Exit(Failure(ErrorInvalidArgument));
  OpenedFile := POpenFile(ReferenceHandleOfKind(Handle, HandleKindFile));
  if OpenedFile <> nil then
  begin
    Result := MapFile(OpenedFile, Offset, Length, Flags);
    DereferenceObject(OpenedFile);
    Exit;
  end;
  if Length = 0 then
    Exit(Failure(ErrorInvalidArgument));
  Length := RoundUpToPage(Length);
  OpenFile := ReferenceDeviceFile(Handle);
  if OpenFile = nil then
    Exit(MapSection(Handle, Offset, Length));
  { The driver's answer and the mapping together, before any redirection
    of the device's memory (Processes.DeviceMappings). }
  BeginDeviceMapping;
  Error := QueryDeviceMapping(OpenFile, Offset, Length, Physical, WriteCombining, Uncached, Pages);
  CacheMapping := 0;
  if WriteCombining then
    CacheMapping := MappingWriteCombining
  else if Uncached then
    CacheMapping := MappingUncached;
  if (Error = ErrorNone) and (Pages <> nil) then
    { Ordinary pages (a graphics buffer object's): referenced, like a
      section's, cached as the driver said. }
    Error := MapPagesIntoAddressSpace(CurrentProcess^.AddressSpace, PPhysicalAddress(Pages),
      Length shr PageShift, (OpenFile^.OpenFlags and OpenWrite) <> 0, CacheMapping, Start)
  else if Error = ErrorNone then
    Error := MapDeviceIntoAddressSpace(CurrentProcess^.AddressSpace, Physical, Length,
      (OpenFile^.OpenFlags and OpenWrite) <> 0, WriteCombining, Start);
  EndDeviceMapping;
  DereferenceObject(OpenFile);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := Int64(Start);
end;

end.
