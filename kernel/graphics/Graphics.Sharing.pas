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
  Buffers, sync objects and fences shared between processes as handles
  (docs/Graphics.md, "Sharing"): what Linux does with dma-buf, opaque
  sync object descriptors and sync_file.

  Each is a device file of one unnamed device of the framework
  ("graphicsshare"), whose context names what it shares and holds a
  reference to it. Its handle travels like any other (passed to a
  child, sent in a channel message or with SCM_RIGHTS); the other side
  imports it by its handle. A shared buffer maps (mmap at offset 0); a
  sync file is ready (poll) once its fence has signalled. Closing the
  last handle drops the reference.
}
unit Graphics.Sharing;

{$mode objfpc}

interface

uses
  Io.Manager,
  Graphics.Fences,
  Graphics.SyncObjects,
  Graphics.Types;

type
  TSharedKind = (SharedBuffer, SharedSyncObject, SharedSyncFile);

{ A handle of the requesting process for Buffer shared (exporting it
  again makes another; importing either gives the same buffer). The
  handle, or minus an Abi error. }
function ShareBufferObject(Buffer: PGraphicsBufferObject): Int64;
{ The buffer a requesting process's handle shares, referenced; nil if
  the handle shares none. }
function ImportSharedBuffer(Handle: Int64): PGraphicsBufferObject;
function ShareSyncObject(SyncObject: PGraphicsSyncObject): Int64;
function ImportSharedSyncObject(Handle: Int64): PGraphicsSyncObject;
{ A sync file for Fence (referenced again; nil: a signalled one). }
function ShareFence(Fence: PGraphicsFence): Int64;
{ The fence a sync file holds, referenced; nil if Handle is not one. }
function ImportSyncFile(Handle: Int64): PGraphicsFence;
{ For the sharing device's dispatch: whether an open device file is one
  of these. }
function IsSharedDeviceFile(OpenFile: PDeviceFile): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.Layout,
  Kernel.Mutex,
  Kernel.Events,
  Memory.KernelHeap,
  Objects.Manager,
  Io.DeviceFiles,
  Io.Requester,
  Graphics.BufferObjects;

type
  PSharedObject = ^TSharedObject;
  TSharedObject = record
    Kind: TSharedKind;
    Target: Pointer;
    { A sync file's readiness, signalled by its fence's callback. }
    Ready: TEvent;
    Signal: TFenceCallback;
  end;

var
  ShareDriver: PDriverObject;
  ShareDevice: PDeviceObject;
  ShareLock: TMutex;
  ShareReady: Boolean;

function OpenShare(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Result := ErrorNone;
end;

procedure ReleaseTarget(Shared: PSharedObject);
begin
  case Shared^.Kind of
    SharedBuffer:
      DereferenceBufferObject(PGraphicsBufferObject(Shared^.Target));
    SharedSyncObject:
      DereferenceSyncObject(PGraphicsSyncObject(Shared^.Target));
    SharedSyncFile:
      begin
        RemoveFenceCallback(PGraphicsFence(Shared^.Target), @Shared^.Signal);
        DereferenceFence(PGraphicsFence(Shared^.Target));
      end;
  end;
end;

function CloseShare(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Shared: PSharedObject;
begin
  Shared := PSharedObject(Request.OpenFile^.Context);
  if Shared <> nil then
  begin
    AcquireMutex(ShareLock);
    ReleaseTarget(Shared);
    ReleaseMutex(ShareLock);
    FreeKernelMemory(Shared);
  end;
  Result := ErrorNone;
end;

{ A shared buffer maps its pages (or its device memory) from offset 0. }
function MapShare(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Shared: PSharedObject;
  Buffer: PGraphicsBufferObject;
begin
  Shared := PSharedObject(Request.OpenFile^.Context);
  if (Shared = nil) or (Shared^.Kind <> SharedBuffer) then
    Exit(ErrorUnsupported);
  Buffer := PGraphicsBufferObject(Shared^.Target);
  if (Request.Offset >= Buffer^.Size) or (Request.Length > Buffer^.Size - Request.Offset) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
  { Device memory: the range of the BAR, write-combined. }
  if (Buffer^.Flags and BufferDeviceMemory) <> 0 then
  begin
    Request.MapPhysical := Buffer^.DeviceMemory.Physical + Request.Offset;
    Request.MapWriteCombining := True;
    Exit;
  end;
  Request.MapPages := @Buffer^.Pages[Request.Offset shr PageShift];
end;

procedure EnsureShareDevice;
var
  Dispatch: TDispatchTable;
begin
  if ShareReady then
    Exit;
  InitializeMutex(ShareLock);
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenShare;
  Dispatch[IoFunctionClose] := @CloseShare;
  Dispatch[IoFunctionMap] := @MapShare;
  ShareDriver := CreateDriver('graphicsshare', Dispatch);
  if ShareDriver <> nil then
    ShareDevice := CreateDevice(ShareDriver, nil, DeviceKindCharacter, $1B6, 0);
  ShareReady := ShareDevice <> nil;
end;

procedure SyncFileSignaled(Fence: PGraphicsFence; Callback: PFenceCallback);
begin
  SignalEvent(PSharedObject(Callback^.Context)^.Ready);
end;

{ Makes a device file for Shared and a handle of the requester for it. }
function OpenSharedHandle(Shared: PSharedObject): Int64;
var
  OpenFile: PDeviceFile;
  Error: LongInt;
begin
  Error := OpenDevice(ShareDevice, OpenRead or OpenWrite, OpenFile);
  if Error <> ErrorNone then
    Exit(-Int64(Error));
  OpenFile^.Context := Shared;
  if Shared^.Kind = SharedSyncFile then
  begin
    InitializeEvent(Shared^.Ready, EventKindNotification, False);
    OpenFile^.ReadyEvent := @Shared^.Ready;
    if not AddFenceCallback(PGraphicsFence(Shared^.Target), @Shared^.Signal, @SyncFileSignaled, Shared) then
      SignalEvent(Shared^.Ready);
  end;
  Result := OpenRequesterHandle(OpenFile);
  { The handle holds its own reference; on failure this closes it. }
  DereferenceObject(OpenFile);
end;

function Share(Kind: TSharedKind; Target: Pointer): Int64;
var
  Shared: PSharedObject;
begin
  EnsureShareDevice;
  if not ShareReady then
    Exit(-Int64(ErrorNoDevice));
  Shared := PSharedObject(AllocateZeroedKernelMemory(SizeOf(TSharedObject)));
  if Shared = nil then
    Exit(-Int64(ErrorOutOfMemory));
  Shared^.Kind := Kind;
  Shared^.Target := Target;
  case Kind of
    SharedBuffer: ReferenceBufferObject(PGraphicsBufferObject(Target));
    SharedSyncObject: ReferenceSyncObject(PGraphicsSyncObject(Target));
    SharedSyncFile: ReferenceFence(PGraphicsFence(Target));
  end;
  Result := OpenSharedHandle(Shared);
end;

function IsSharedDeviceFile(OpenFile: PDeviceFile): Boolean;
begin
  Result := ShareReady and (OpenFile <> nil) and (OpenFile^.Device = ShareDevice) and (OpenFile^.Context <> nil);
end;

{ What Handle shares if it is of Kind (referenced); nil otherwise. }
function Import(Handle: Int64; Kind: TSharedKind): Pointer;
var
  OpenFile: PDeviceFile;
  Shared: PSharedObject;
begin
  Result := nil;
  OpenFile := ReferenceRequesterDeviceFile(Handle);
  if OpenFile = nil then
    Exit;
  if IsSharedDeviceFile(OpenFile) then
  begin
    Shared := PSharedObject(OpenFile^.Context);
    if Shared^.Kind = Kind then
    begin
      Result := Shared^.Target;
      case Kind of
        SharedBuffer: ReferenceBufferObject(PGraphicsBufferObject(Result));
        SharedSyncObject: ReferenceSyncObject(PGraphicsSyncObject(Result));
        SharedSyncFile: ReferenceFence(PGraphicsFence(Result));
      end;
    end;
  end;
  DereferenceObject(OpenFile);
end;

function ShareBufferObject(Buffer: PGraphicsBufferObject): Int64;
begin
  Result := Share(SharedBuffer, Buffer);
end;

function ImportSharedBuffer(Handle: Int64): PGraphicsBufferObject;
begin
  Result := PGraphicsBufferObject(Import(Handle, SharedBuffer));
end;

function ShareSyncObject(SyncObject: PGraphicsSyncObject): Int64;
begin
  Result := Share(SharedSyncObject, SyncObject);
end;

function ImportSharedSyncObject(Handle: Int64): PGraphicsSyncObject;
begin
  Result := PGraphicsSyncObject(Import(Handle, SharedSyncObject));
end;

function ShareFence(Fence: PGraphicsFence): Int64;
var
  Stub: PGraphicsFence;
begin
  if Fence <> nil then
    Exit(Share(SharedSyncFile, Fence));
  Stub := CreateSignaledFence;
  if Stub = nil then
    Exit(-Int64(ErrorOutOfMemory));
  Result := Share(SharedSyncFile, Stub);
  DereferenceFence(Stub);
end;

function ImportSyncFile(Handle: Int64): PGraphicsFence;
begin
  Result := PGraphicsFence(Import(Handle, SharedSyncFile));
end;

end.
