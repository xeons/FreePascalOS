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

  The parameters and their rules follow Linux's
  drivers/gpu/drm/i915/gem/i915_gem_context.c:

  Copyright 2011-2012 Intel Corporation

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
  i915 contexts and address spaces of a file (docs/Graphics.md, "The i915
  interface served"): GEM_CONTEXT_CREATE_EXT (with SETPARAM extensions),
  DESTROY, GETPARAM and SETPARAM, GEM_VM_CREATE and DESTROY, and
  GET_RESET_STATS. Each context keeps what programs set (its address
  space, priority, recoverability, engines map); the contexts' hardware
  state and the address spaces' page tables come with the engines. Id 0
  is every file's default context.
}
unit Drivers.IntelContextIoctls;

{$mode objfpc}

interface

uses
  Graphics.Types;

{ The driver operations: a file's state made and freed. }
function OpenIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile): LongInt;
procedure CloseIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile);

function HandleContextCreateExt(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleContextDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleContextGetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleContextSetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleVmCreate(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleVmDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGetResetStats(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap,
  Io.Requester,
  Drivers.IntelGpuState;

const
  { A 48-bit address space per context. }
  PpgttSize = QWord(1) shl 48;
  MaximumExtensions = 16;
  DefaultContext = 0;

function FileState(File_: PGraphicsFile): PIntelFile;
begin
  Result := PIntelFile(File_^.DriverData);
end;

procedure SetDefaults(var Context: TIntelContext);
begin
  ZeroMemory(@Context, SizeOf(Context));
  Context.InUse := True;
  Context.Recoverable := True;
  Context.Bannable := True;
  Context.Persistence := True;
end;

function OpenIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile): LongInt;
var
  State: PIntelFile;
begin
  State := AllocateZeroedKernelMemory(SizeOf(TIntelFile));
  if State = nil then
    Exit(ErrorOutOfMemory);
  SetDefaults(State^.Contexts[DefaultContext]);
  File_^.DriverData := State;
  Result := ErrorNone;
end;

procedure CloseIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile);
begin
  if File_^.DriverData <> nil then
    FreeKernelMemory(File_^.DriverData);
  File_^.DriverData := nil;
end;

{ The file's context Id, or nil. File's Lock held. }
function ContextOf(State: PIntelFile; Id: LongWord): PIntelContext;
begin
  Result := nil;
  if (State <> nil) and (Id < MaximumIntelContexts) and State^.Contexts[Id].InUse then
    Result := @State^.Contexts[Id];
end;

function VmExists(State: PIntelFile; Id: QWord): Boolean;
begin
  Result := (Id >= 1) and (Id <= MaximumIntelVms) and State^.VmsInUse[Id];
end;

{ Sets one parameter of a context; ErrorNone or an Abi error. }
function SetParameter(State: PIntelFile; var Context: TIntelContext; const Parameter: TDrmI915GemContextParam):
  LongInt;
begin
  Result := ErrorNone;
  case Parameter.Param of
    I915ContextParamVm:
      if VmExists(State, Parameter.Value) then
        Context.VmId := LongWord(Parameter.Value)
      else
        Result := ErrorNotFound;
    I915ContextParamPriority:
      if (Int64(Parameter.Value) >= -1023) and (Int64(Parameter.Value) <= 1023) then
        Context.Priority := Int64(Parameter.Value)
      else
        Result := ErrorInvalidArgument;
    I915ContextParamRecoverable: Context.Recoverable := Parameter.Value <> 0;
    I915ContextParamBannable: Context.Bannable := Parameter.Value <> 0;
    I915ContextParamNoErrorCapture: Context.NoErrorCapture := Parameter.Value <> 0;
    I915ContextParamPersistence: Context.Persistence := Parameter.Value <> 0;
    { The engines map: an extensions word and engine class/instance pairs;
      kept as a count until engines run. }
    I915ContextParamEngines:
      if Parameter.Size = 0 then
        Context.EngineCount := 0
      else if (Parameter.Size >= SizeOf(QWord)) and
              ((Parameter.Size - SizeOf(QWord)) mod SizeOf(TI915EngineClassInstance) = 0) then
        Context.EngineCount := (Parameter.Size - SizeOf(QWord)) div SizeOf(TI915EngineClassInstance)
      else
        Result := ErrorInvalidArgument;
    I915ContextParamRingsize: ;
  else
    Result := ErrorInvalidArgument;
  end;
end;

function ApplyExtensions(State: PIntelFile; var Context: TIntelContext; Address: QWord): LongInt;
var
  Extension: TDrmI915GemContextCreateExtSetparam;
  Count: LongInt;
begin
  Result := ErrorNone;
  Count := 0;
  while Address <> 0 do
  begin
    Inc(Count);
    if Count > MaximumExtensions then
      Exit(ErrorInvalidArgument);
    Result := CopyFromRequester(@Extension, Address, SizeOf(Extension));
    if Result <> ErrorNone then
      Exit;
    if (Extension.Base.Name <> I915ContextCreateExtSetparam) or (Extension.Param.CtxId <> 0) then
      Exit(ErrorInvalidArgument);
    Result := SetParameter(State, Context, Extension.Param);
    if Result <> ErrorNone then
      Exit;
    Address := Extension.Base.NextExtension;
  end;
end;

function HandleContextCreateExt(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextCreateExt;
  State: PIntelFile;
  Id: LongWord;
  Context: TIntelContext;
begin
  Request := Data;
  if (Request^.Flags and not LongWord(I915ContextCreateFlagsUseExtensions or
     I915ContextCreateFlagsSingleTimeline)) <> 0 then
    Exit(ErrorInvalidArgument);
  State := FileState(File_);
  SetDefaults(Context);
  if (Request^.Flags and I915ContextCreateFlagsUseExtensions) <> 0 then
  begin
    AcquireMutex(File_^.Lock);
    Result := ApplyExtensions(State, Context, Request^.Extensions);
    ReleaseMutex(File_^.Lock);
    if Result <> ErrorNone then
      Exit;
  end;
  AcquireMutex(File_^.Lock);
  Result := ErrorTooManyHandles;
  for Id := 1 to MaximumIntelContexts - 1 do
    if not State^.Contexts[Id].InUse then
    begin
      State^.Contexts[Id] := Context;
      Request^.CtxId := Id;
      Result := ErrorNone;
      Break;
    end;
  ReleaseMutex(File_^.Lock);
end;

function HandleContextDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextDestroy;
  Context: PIntelContext;
begin
  Request := Data;
  if (Request^.Pad <> 0) or (Request^.CtxId = DefaultContext) then
    Exit(ErrorNotFound);
  AcquireMutex(File_^.Lock);
  Context := ContextOf(FileState(File_), Request^.CtxId);
  Result := ErrorNotFound;
  if Context <> nil then
  begin
    Context^.InUse := False;
    Result := ErrorNone;
  end;
  ReleaseMutex(File_^.Lock);
end;

function HandleContextGetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextParam;
  Context: PIntelContext;
begin
  Request := Data;
  AcquireMutex(File_^.Lock);
  Context := ContextOf(FileState(File_), Request^.CtxId);
  Result := ErrorNone;
  if Context = nil then
    Result := ErrorNotFound
  else
  begin
    Request^.Size := 0;
    case Request^.Param of
      I915ContextParamGttSize: Request^.Value := PpgttSize;
      I915ContextParamVm: Request^.Value := Context^.VmId;
      I915ContextParamPriority: Request^.Value := QWord(Context^.Priority);
      I915ContextParamRecoverable: Request^.Value := Ord(Context^.Recoverable);
      I915ContextParamBannable: Request^.Value := Ord(Context^.Bannable);
      I915ContextParamNoErrorCapture: Request^.Value := Ord(Context^.NoErrorCapture);
      I915ContextParamPersistence: Request^.Value := Ord(Context^.Persistence);
      I915ContextParamBanPeriod: Request^.Value := 0;
    else
      Result := ErrorInvalidArgument;
    end;
  end;
  ReleaseMutex(File_^.Lock);
end;

function HandleContextSetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextParam;
  State: PIntelFile;
  Context: PIntelContext;
begin
  Request := Data;
  AcquireMutex(File_^.Lock);
  State := FileState(File_);
  Context := ContextOf(State, Request^.CtxId);
  if Context = nil then
    Result := ErrorNotFound
  else
    Result := SetParameter(State, Context^, Request^);
  ReleaseMutex(File_^.Lock);
end;

function HandleVmCreate(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemVmControl;
  State: PIntelFile;
  Id: LongWord;
begin
  Request := Data;
  if (Request^.Flags <> 0) or (Request^.Extensions <> 0) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(File_^.Lock);
  State := FileState(File_);
  Result := ErrorTooManyHandles;
  for Id := 1 to MaximumIntelVms do
    if not State^.VmsInUse[Id] then
    begin
      State^.VmsInUse[Id] := True;
      Request^.VmId := Id;
      Result := ErrorNone;
      Break;
    end;
  ReleaseMutex(File_^.Lock);
end;

function HandleVmDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemVmControl;
  State: PIntelFile;
begin
  Request := Data;
  if (Request^.Flags <> 0) or (Request^.Extensions <> 0) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(File_^.Lock);
  State := FileState(File_);
  Result := ErrorNotFound;
  if VmExists(State, Request^.VmId) then
  begin
    State^.VmsInUse[Request^.VmId] := False;
    Result := ErrorNone;
  end;
  ReleaseMutex(File_^.Lock);
end;

function HandleGetResetStats(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915ResetStats;
begin
  Request := Data;
  if (Request^.Flags <> 0) or (Request^.Pad <> 0) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(File_^.Lock);
  if ContextOf(FileState(File_), Request^.CtxId) = nil then
    Result := ErrorNotFound
  else
  begin
    Request^.ResetCount := 0;
    Request^.BatchActive := 0;
    Request^.BatchPending := 0;
    Result := ErrorNone;
  end;
  ReleaseMutex(File_^.Lock);
end;

end.
