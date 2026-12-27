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
  Ioctls on a graphics node (docs/Graphics.md, "Ioctls as device control
  requests"), dispatched as Linux's drm_ioctl does.

  A control request's code is Linux's ioctl number: its type must be
  'd'; its number (bits 0-7) picks the handler - the core's (00h-3Fh,
  A0h-EFh), the driver's (DrmCommandBase to DrmCommandEnd - 1, from its
  operations' table) or this system's (F0h-FFh). The record came with
  the request (CallControlHandleWithData copied it in); a record shorter
  than the handler's (an older program) is extended with zeros and a
  longer one's tail is left alone, as Linux does, and the result is
  copied back as far as the program's record goes.

  Each entry says where it may be used: render nodes take only
  IoctlRender ioctls; IoctlMaster ones need the master; IoctlModeset ones
  a modesetting device, and run with the device's Lock held.
}
unit Graphics.Ioctls;

{$mode objfpc}

interface

uses
  Graphics.Types;

{ Carries out the control request Code with Data (Length bytes, the
  request's copy of the record; nil for an ioctl without one) for File.
  ErrorNone or an Abi error; the request's result is 0. }
function DispatchGraphicsIoctl(Device: PGraphicsDevice; File_: PGraphicsFile; Code: QWord; Data: Pointer;
  Length: QWord): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap,
  Graphics.CoreIoctls,
  Graphics.SyncObjectIoctls,
  Graphics.KmsIoctls,
  Graphics.KmsCommitIoctls;

const
  LocalRecordBytes = 256;

{ The entry of a table with the same number (bits 0-7) as Code; nil if
  none. }
function FindIoctl(Table: PGraphicsIoctl; Count: LongInt; Code: QWord): PGraphicsIoctl;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if (Table[Index].Code and $FF) = (Code and $FF) then
      Exit(@Table[Index]);
  Result := nil;
end;

function LookUpIoctl(Device: PGraphicsDevice; Code: QWord): PGraphicsIoctl;
var
  Number: LongWord;
begin
  Number := Code and $FF;
  if (Number >= DrmCommandBase) and (Number < DrmCommandEnd) then
    Exit(FindIoctl(Device^.Operations^.Ioctls, Device^.Operations^.IoctlCount, Code));
  Result := FindIoctl(CoreIoctlTable, CoreIoctlCount, Code);
  if Result = nil then
    Result := FindIoctl(SyncObjectIoctlTable, SyncObjectIoctlCount, Code);
  if Result = nil then
    Result := FindIoctl(KmsIoctlTable, KmsIoctlCount, Code);
  if Result = nil then
    Result := FindIoctl(KmsCommitIoctlTable, KmsCommitIoctlCount, Code);
end;

function Permitted(Device: PGraphicsDevice; File_: PGraphicsFile; Entry: PGraphicsIoctl): LongInt;
begin
  Result := ErrorNone;
  if (File_^.Node = GraphicsNodeRender) and ((Entry^.Flags and IoctlRender) = 0) then
    Exit(ErrorAccessDenied);
  if ((Entry^.Flags and IoctlModeset) <> 0) and ((Device^.Features and GraphicsFeatureModeset) = 0) then
    Exit(ErrorUnsupported);
  if ((Entry^.Flags and IoctlMaster) <> 0) and not File_^.IsMaster then
    Exit(ErrorAccessDenied);
end;

function DispatchGraphicsIoctl(Device: PGraphicsDevice; File_: PGraphicsFile; Code: QWord; Data: Pointer;
  Length: QWord): LongInt;
var
  Entry: PGraphicsIoctl;
  Expected: QWord;
  Room: QWord;
  Local: array[0..LocalRecordBytes - 1] of Byte;
  Record_: PByte;
begin
  if ((Code shr 8) and $FF) <> DrmIoctlBase then
    Exit(ErrorInvalidArgument);
  Entry := LookUpIoctl(Device, Code);
  if (Entry = nil) or not Assigned(Entry^.Handler) then
    Exit(ErrorInvalidArgument);
  Result := Permitted(Device, File_, Entry);
  if Result <> ErrorNone then
    Exit;
  Expected := (Entry^.Code shr DrmIoctlSizeShift) and DrmIoctlSizeMask;
  Room := Expected;
  if Length > Room then
    Room := Length;
  if Room <= LocalRecordBytes then
    Record_ := @Local[0]
  else
  begin
    Record_ := AllocateKernelMemory(Room);
    if Record_ = nil then
      Exit(ErrorOutOfMemory);
  end;
  ZeroMemory(Record_, Room);
  if (Data <> nil) and (Length > 0) then
    CopyMemory(Record_, Data, Length);
  if (Entry^.Flags and IoctlLocked) <> 0 then
    AcquireMutex(Device^.Lock);
  Result := Entry^.Handler(Device, File_, Record_);
  if (Entry^.Flags and IoctlLocked) <> 0 then
    ReleaseMutex(Device^.Lock);
  if (Result = ErrorNone) and (Data <> nil) and (Length > 0) then
    CopyMemory(Data, Record_, Length);
  if Record_ <> @Local[0] then
    FreeKernelMemory(Record_);
end;

end.
