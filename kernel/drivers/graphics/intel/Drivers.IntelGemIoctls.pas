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

  What each ioctl accepts follows Linux's drivers/gpu/drm/i915/gem/
  i915_gem_create.c, i915_gem_mman.c, i915_gem_domain.c, i915_gem_tiling.c
  and i915_gem_wait.c:

  Copyright 2020 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The i915 buffer ioctls (docs/architecture/intel-graphics.md, "The i915 interface served"):
  GEM_CREATE and GEM_CREATE_EXT (system memory: the only memory region,
  and the extension saying so is accepted), GEM_MMAP_OFFSET (the
  buffer's fake offset; write-back, write-combining and uncached asks
  all map the pages cached, which these LLC chips keep coherent with
  the GPU, the display's buffers being flushed when shown), SET_DOMAIN,
  SET_CACHING and GET_CACHING, SET_TILING and GET_TILING (remembered for
  the buffer), MADVISE, BUSY and WAIT. No GPU work runs yet, so every
  buffer is idle.
}
unit Drivers.IntelGemIoctls;

{$mode objfpc}

interface

uses
  Graphics.Types;

function HandleGemCreate(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemCreateExt(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemMmapOffset(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemSetDomain(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemSetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemGetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemSetTiling(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemGetTiling(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemMadvise(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemBusy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGemWait(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Kernel.Mutex,
  Kernel.Clock,
  Io.Requester,
  Graphics.Fences,
  Graphics.BufferObjects,
  Graphics.BufferFences,
  Drivers.IntelGpuState,
  Drivers.IntelExeclists,
  Drivers.IntelBuffers;

const
  MaximumExtensions = 16;
  GttPageBytes = 4096;

{ Waits for the last job that wrote Buffer, and with Writing for the jobs
  reading it too. }
function WaitForJobs(Buffer: PGraphicsBufferObject; Writing: Boolean; Deadline: QWord): LongInt;
begin
  Result := WaitForBufferFences(Buffer, Writing, Deadline, True);
end;

type
  TBusyWord = record
    Value: LongWord;
  end;

{ i915_gem_busy.c's __busy_read_flag for a reader. }
procedure AddReader(Fence: PGraphicsFence; Context: Pointer);
var
  EngineClass: LongInt;
begin
  EngineClass := IntelFenceEngineClass(Fence);
  if EngineClass < 0 then
    TBusyWord(Context^).Value := TBusyWord(Context^).Value or $FFFF0000
  else
    TBusyWord(Context^).Value := TBusyWord(Context^).Value or (LongWord($10000) shl EngineClass);
end;

{ A new buffer of Size bytes (rounded to pages) with a handle of File's. }
function CreateHandle(Device: PGraphicsDevice; File_: PGraphicsFile; var Size: QWord; out Handle: LongWord): LongInt;
var
  Buffer: PGraphicsBufferObject;
begin
  Handle := 0;
  if Size = 0 then
    Exit(ErrorInvalidArgument);
  Size := (Size + GttPageBytes - 1) and not QWord(GttPageBytes - 1);
  Result := CreateBufferObject(Device, Size, 0, Buffer);
  if Result <> ErrorNone then
    Exit;
  if IntelBufferData(Buffer) = nil then
    Result := ErrorOutOfMemory
  else
  begin
    Handle := CreateBufferHandle(File_, Buffer);
    if Handle = 0 then
      Result := ErrorOutOfMemory;
  end;
  DereferenceBufferObject(Buffer);
end;

function HandleGemCreate(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemCreate;
begin
  Request := Data;
  Result := CreateHandle(Device, File_, Request^.Size, Request^.Handle);
end;

{ The memory regions extension: only system memory is there. }
function CheckMemoryRegions(Address: QWord): LongInt;
var
  Extension: TDrmI915GemCreateExtMemoryRegions;
  Region: TDrmI915GemMemoryClassInstance;
  Index: Integer;
begin
  Result := CopyFromRequester(@Extension, Address, SizeOf(Extension));
  if Result <> ErrorNone then
    Exit;
  if (Extension.NumRegions = 0) or (Extension.NumRegions > 8) or (Extension.Pad <> 0) then
    Exit(ErrorInvalidArgument);
  for Index := 0 to Extension.NumRegions - 1 do
  begin
    Result := CopyFromRequester(@Region, Extension.Regions + Index * SizeOf(Region), SizeOf(Region));
    if Result <> ErrorNone then
      Exit;
    if (Region.MemoryClass <> I915MemoryClassSystem) or (Region.MemoryInstance <> 0) then
      Exit(ErrorInvalidArgument);
  end;
end;

function HandleGemCreateExt(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemCreateExt;
  Extension: TI915UserExtension;
  Address: QWord;
  Count: LongInt;
begin
  Request := Data;
  if (Request^.Flags and not LongWord(I915GemCreateExtFlagNeedsCpuAccess)) <> 0 then
    Exit(ErrorInvalidArgument);
  Address := Request^.Extensions;
  Count := 0;
  while Address <> 0 do
  begin
    Inc(Count);
    if Count > MaximumExtensions then
      Exit(ErrorInvalidArgument);
    Result := CopyFromRequester(@Extension, Address, SizeOf(Extension));
    if Result <> ErrorNone then
      Exit;
    case Extension.Name of
      I915GemCreateExtMemoryRegions:
        begin
          Result := CheckMemoryRegions(Address);
          if Result <> ErrorNone then
            Exit;
        end;
      { The PAT index is the GPU's business: the pages stay cached. }
      I915GemCreateExtSetPat: ;
    else
      Exit(ErrorInvalidArgument);
    end;
    Address := Extension.NextExtension;
  end;
  Result := CreateHandle(Device, File_, Request^.Size, Request^.Handle);
end;

function HandleGemMmapOffset(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemMmapOffset;
  Buffer: PGraphicsBufferObject;
begin
  Request := Data;
  if (Request^.Extensions <> 0) or (Request^.Pad <> 0) then
    Exit(ErrorInvalidArgument);
  { Through the aperture (GTT) is not offered: Mesa maps Gen12 buffers
    directly. }
  { A case, not "in [...]": a set test of a 64-bit value looks at its
    low 32 bits only, so flags with high bits set were taken. }
  case Request^.Flags of
    I915MmapOffsetWc, I915MmapOffsetWb, I915MmapOffsetUc, I915MmapOffsetFixed: ;
  else
    Exit(ErrorNoDevice);
  end;
  Buffer := LookupBufferHandle(File_, Request^.Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Request^.Offset := BufferMapOffset(Buffer);
  DereferenceBufferObject(Buffer);
  if Request^.Offset = 0 then
    Exit(ErrorOutOfMemory);
  Result := ErrorNone;
end;

{ The buffer of a handle's Intel record, or nil (Buffer referenced). }
function LookUp(File_: PGraphicsFile; Handle: LongWord; out Buffer: PGraphicsBufferObject): PIntelBuffer;
begin
  Result := nil;
  Buffer := LookupBufferHandle(File_, Handle);
  if Buffer <> nil then
    Result := IntelBufferData(Buffer);
end;

function HandleGemSetDomain(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemSetDomain;
  Buffer: PGraphicsBufferObject;
begin
  Request := Data;
  if (Request^.WriteDomain <> 0) and (Request^.WriteDomain <> Request^.ReadDomains) then
    Exit(ErrorInvalidArgument);
  Buffer := LookupBufferHandle(File_, Request^.Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  { Writing waits for every job using it; reading for the writer. }
  Result := WaitForJobs(Buffer, Request^.WriteDomain <> 0, FenceDeadlineNever);
  DereferenceBufferObject(Buffer);
end;

function HandleGemSetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemCaching;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
begin
  Request := Data;
  if Request^.Caching > I915CachingDisplay then
    Exit(ErrorInvalidArgument);
  Intel := LookUp(File_, Request^.Handle, Buffer);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  if Intel <> nil then
    Intel^.Caching := Request^.Caching
  else
    Result := ErrorOutOfMemory;
  DereferenceBufferObject(Buffer);
end;

function HandleGemGetCaching(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemCaching;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
begin
  Request := Data;
  Intel := LookUp(File_, Request^.Handle, Buffer);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  if Intel <> nil then
    Request^.Caching := Intel^.Caching
  else
    Result := ErrorOutOfMemory;
  DereferenceBufferObject(Buffer);
end;

function HandleGemSetTiling(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemSetTiling;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
begin
  Request := Data;
  if Request^.TilingMode > I915TilingY then
    Exit(ErrorInvalidArgument);
  Intel := LookUp(File_, Request^.Handle, Buffer);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  if Intel <> nil then
  begin
    Intel^.Tiling := Request^.TilingMode;
    Intel^.TilingStride := Request^.Stride;
    if Request^.TilingMode = I915TilingNone then
      Intel^.TilingStride := 0;
    Request^.Stride := Intel^.TilingStride;
    Request^.SwizzleMode := I915Bit6SwizzleNone;
  end
  else
    Result := ErrorOutOfMemory;
  DereferenceBufferObject(Buffer);
end;

function HandleGemGetTiling(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemGetTiling;
  Buffer: PGraphicsBufferObject;
  Intel: PIntelBuffer;
begin
  Request := Data;
  Intel := LookUp(File_, Request^.Handle, Buffer);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  if Intel <> nil then
  begin
    Request^.TilingMode := Intel^.Tiling;
    Request^.SwizzleMode := I915Bit6SwizzleNone;
    Request^.PhysSwizzleMode := I915Bit6SwizzleNone;
  end
  else
    Result := ErrorOutOfMemory;
  DereferenceBufferObject(Buffer);
end;

function HandleGemMadvise(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemMadvise;
  Buffer: PGraphicsBufferObject;
begin
  Request := Data;
  if Request^.Madv > I915MadvDontneed then
    Exit(ErrorInvalidArgument);
  Buffer := LookupBufferHandle(File_, Request^.Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  { Pages are never purged: they are always retained. }
  Request^.Retained := 1;
  DereferenceBufferObject(Buffer);
  Result := ErrorNone;
end;

function HandleGemBusy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemBusy;
  Buffer: PGraphicsBufferObject;
  Busy: TBusyWord;
  Writer: PGraphicsFence;
  EngineClass: LongInt;
begin
  Request := Data;
  Buffer := LookupBufferHandle(File_, Request^.Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  { Linux's busy word: the writing engine's class + 1 in the low half (and
    its read flag), a flag per engine class reading in the high half. }
  Busy.Value := 0;
  AcquireMutex(Device^.BufferLock);
  Writer := Buffer^.WriteFence;
  if not FenceIsSignaled(Writer) then
  begin
    EngineClass := IntelFenceEngineClass(Writer);
    if EngineClass < 0 then
      Busy.Value := $FFFFFFFF
    else
      Busy.Value := LongWord(EngineClass + 1) or (LongWord($10000) shl EngineClass);
  end;
  VisitBufferReaders(Buffer, @AddReader, @Busy);
  ReleaseMutex(Device^.BufferLock);
  Request^.Busy := Busy.Value;
  DereferenceBufferObject(Buffer);
  Result := ErrorNone;
end;

function HandleGemWait(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemWait;
  Buffer: PGraphicsBufferObject;
begin
  Request := Data;
  if Request^.Flags <> 0 then
    Exit(ErrorInvalidArgument);
  Buffer := LookupBufferHandle(File_, Request^.BoHandle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  { timeout_ns is relative; negative waits for ever. }
  if Request^.TimeoutNs < 0 then
    Result := WaitForJobs(Buffer, True, FenceDeadlineNever)
  else
  begin
    Result := WaitForJobs(Buffer, True, ClockNanoseconds + QWord(Request^.TimeoutNs));
    if Result = ErrorTimedOut then
      Request^.TimeoutNs := 0;
  end;
  DereferenceBufferObject(Buffer);
end;

end.
