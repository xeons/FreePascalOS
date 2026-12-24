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
  Registering a GPU and its nodes (docs/Graphics.md, "Devices and
  nodes", "Files"): a driver fills a TGraphicsDevice (Graphics.Types),
  calls PrepareGraphicsDevice, adds its KMS objects (Graphics.KmsObjects)
  and memory domains, and calls RegisterGraphicsDevice, which gives it
  a minor number and makes its nodes: cardN (everything) and
  renderD(128+N) (rendering only), I/O devices of the driver "graphics"
  that programs open as /dev/dri/cardN and /dev/dri/renderD128.

  Each open of a node is a graphics file: its handles, events, client
  capabilities and the driver's per-file state. The first file opened on
  the primary node becomes the master. Closing a file takes its
  framebuffers off the screen, gives the master back (the display
  emulation then shows again), and drops its handles.

  Suspending stops the device's commits and asks the driver to save its
  state; resuming commits the whole KMS state again.
}
unit Graphics.Devices;

{$mode objfpc}

interface

uses
  Graphics.Types;

{ Sets a device's defaults and its memory manager up, before the driver
  adds its KMS objects and memory domains. }
procedure PrepareGraphicsDevice(Device: PGraphicsDevice);
{ Finishes the KMS objects and makes the nodes; ErrorNone or an error
  (the device is then not usable). }
function RegisterGraphicsDevice(Device: PGraphicsDevice): LongInt;
function GraphicsDeviceCount: LongInt;
function GraphicsDeviceAt(Index: LongInt): PGraphicsDevice;
{ Commits the device's whole KMS state again (after a reset or waking
  up). The device's Lock is held. }
procedure RecommitKmsState(Device: PGraphicsDevice);

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Memory.Layout,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.Events,
  Memory.KernelHeap,
  Io.Manager,
  Io.PowerManagement,
  Debug.Output,
  Graphics.HandleTables,
  Graphics.Fences,
  Graphics.BufferObjects,
  Graphics.SyncObjects,
  Graphics.Events,
  Graphics.Ioctls,
  Graphics.CoreIoctls,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.KmsProperties,
  Graphics.KmsAtomic,
  Graphics.KmsVblank,
  Graphics.KmsCommitIoctls;

const
  CardMode = $1B0;   { rw-rw---- }
  RenderMode = $1B6; { rw-rw-rw- }

type
  PGraphicsNode = ^TGraphicsNode;
  TGraphicsNode = record
    Device: PGraphicsDevice;
    Kind: TGraphicsNodeKind;
  end;

var
  GraphicsDriver: PDriverObject;
  Devices: array[0..MaximumGraphicsDevices - 1] of PGraphicsDevice;
  RegisteredCount: LongInt;

function GraphicsDeviceCount: LongInt;
begin
  Result := RegisteredCount;
end;

function GraphicsDeviceAt(Index: LongInt): PGraphicsDevice;
begin
  if (Index < 0) or (Index >= RegisteredCount) then
    Exit(nil);
  Result := Devices[Index];
end;

function AllocateChunk(Bytes: QWord): Pointer;
begin
  Result := AllocateKernelMemory(Bytes);
end;

procedure FreeChunk(Block: Pointer);
begin
  FreeKernelMemory(Block);
end;

{ --- Files ---------------------------------------------------------------------- }

function NodeOf(Device: PDeviceObject): PGraphicsNode;
begin
  Result := PGraphicsNode(Device^.Extension);
end;

function OpenNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Node: PGraphicsNode;
  Graphics: PGraphicsDevice;
  File_: PGraphicsFile;
begin
  Node := NodeOf(Device);
  Graphics := Node^.Device;
  File_ := AllocateZeroedKernelMemory(SizeOf(TGraphicsFile));
  if File_ = nil then
    Exit(ErrorOutOfMemory);
  File_^.Device := Graphics;
  File_^.Node := Node^.Kind;
  File_^.OpenFile := Request.OpenFile;
  InitializeMutex(File_^.Lock);
  InitializeSpinLock(File_^.EventLock);
  InitializeEvent(File_^.Ready, EventKindNotification, False);
  InitializeHandleTable(File_^.Buffers, @AllocateChunk, @FreeChunk);
  InitializeHandleTable(File_^.SyncObjects, @AllocateChunk, @FreeChunk);
  Result := ErrorNone;
  if Assigned(Graphics^.Operations^.OpenFile) then
    Result := Graphics^.Operations^.OpenFile(Graphics, File_);
  if Result <> ErrorNone then
  begin
    FreeKernelMemory(File_);
    Exit;
  end;
  AcquireMutex(Graphics^.Lock);
  File_^.Next := Graphics^.Files;
  if Graphics^.Files <> nil then
    Graphics^.Files^.Previous := File_;
  Graphics^.Files := File_;
  Inc(Graphics^.FileCount);
  if (Node^.Kind = GraphicsNodePrimary) and (Graphics^.Master = nil) then
    TakeMaster(Graphics, File_);
  ReleaseMutex(Graphics^.Lock);
  Request.OpenFile^.Context := File_;
  Request.OpenFile^.ReadyEvent := @File_^.Ready;
end;

function CloseNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Graphics: PGraphicsDevice;
  File_: PGraphicsFile;
begin
  Result := ErrorNone;
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  if File_ = nil then
    Exit;
  Graphics := File_^.Device;
  AcquireMutex(Graphics^.Lock);
  WaitForFileCommits(Graphics, File_);
  ForgetFileVblankWaiters(Graphics, File_);
  { Its framebuffers leave the screen and go, its blobs too. }
  while File_^.Framebuffers <> nil do
  begin
    TurnOffFramebuffer(Graphics, File_, File_^.Framebuffers);
    RemoveKmsFramebuffer(Graphics, File_^.Framebuffers);
  end;
  DiscardFileKmsObjects(Graphics, File_);
  if File_^.IsMaster then
    DropMaster(Graphics, File_);
  WaitForFileCommits(Graphics, File_);
  if File_^.Previous = nil then
    Graphics^.Files := File_^.Next
  else
    File_^.Previous^.Next := File_^.Next;
  if File_^.Next <> nil then
    File_^.Next^.Previous := File_^.Previous;
  Dec(Graphics^.FileCount);
  ReleaseMutex(Graphics^.Lock);
  if Assigned(Graphics^.Operations^.CloseFile) then
    Graphics^.Operations^.CloseFile(Graphics, File_);
  CloseAllBufferHandles(File_);
  DestroyAllSyncObjectHandles(File_);
  DiscardGraphicsEvents(File_);
  Request.OpenFile^.ReadyEvent := nil;
  Request.OpenFile^.Context := nil;
  FreeKernelMemory(File_);
end;

function ReadNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  File_: PGraphicsFile;
  Bytes: Int64;
begin
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  Bytes := ReadGraphicsEvents(File_, Request.Buffer, Request.Length, False);
  if Bytes < 0 then
    Exit(LongInt(-Bytes));
  Request.Information := Bytes;
  Result := ErrorNone;
end;

function ControlNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  File_: PGraphicsFile;
begin
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  Request.Information := 0;
  Result := DispatchGraphicsIoctl(File_^.Device, File_, Request.ControlCode, Request.Buffer, Request.Length);
end;

{ mmap at a buffer's fake offset: its pages, or its range of the BAR
  (device memory, write-combined), or what the driver says for the
  offset's kind. }
function MapNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  File_: PGraphicsFile;
  Graphics: PGraphicsDevice;
  Buffer: PGraphicsBufferObject;
  Inside: QWord;
  Kind: LongWord;
begin
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  Graphics := File_^.Device;
  Buffer := FindBufferAtOffset(Graphics, Request.Offset, Request.Length, Inside);
  if Buffer = nil then
    Exit(ErrorInvalidArgument);
  { Which of the buffer's offsets (one per kind, each Size bytes); the
    mapping must stay inside one. }
  Kind := Inside div Buffer^.Size;
  Inside := Inside mod Buffer^.Size;
  Result := ErrorNone;
  if Request.Length > Buffer^.Size - Inside then
    Result := ErrorInvalidArgument
  { The pages are referenced by the mapping right after this; the
    buffer's own handle keeps them meanwhile. }
  else if Assigned(Graphics^.Operations^.MapBuffer) then
    Result := Graphics^.Operations^.MapBuffer(Graphics, Buffer, Kind, Inside, Request.Length,
      Request.MapPhysical, Request.MapPages, Request.MapWriteCombining, Request.MapUncached)
  else if (Buffer^.Flags and BufferDeviceMemory) <> 0 then
  begin
    Request.MapPhysical := Buffer^.DeviceMemory.Physical + Inside;
    Request.MapWriteCombining := True;
  end
  else
    Request.MapPages := @Buffer^.Pages[Inside shr PageShift];
  DereferenceBufferObject(Buffer);
end;

procedure CreateGraphicsDriver;
var
  Dispatch: TDispatchTable;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenNode;
  Dispatch[IoFunctionClose] := @CloseNode;
  Dispatch[IoFunctionRead] := @ReadNode;
  Dispatch[IoFunctionControl] := @ControlNode;
  Dispatch[IoFunctionMap] := @MapNode;
  GraphicsDriver := CreateDriver('graphics', Dispatch);
end;

function MakeNode(Device: PGraphicsDevice; Name: PChar; Kind: TGraphicsNodeKind; Mode: LongWord): PDeviceObject;
var
  Node: PGraphicsNode;
begin
  Result := CreateDevice(GraphicsDriver, Name, DeviceKindCharacter, Mode, SizeOf(TGraphicsNode));
  if Result = nil then
    Exit;
  Node := NodeOf(Result);
  Node^.Device := Device;
  Node^.Kind := Kind;
end;

{ --- Power ---------------------------------------------------------------------- }

procedure RecommitKmsState(Device: PGraphicsDevice);
var
  Commit: PKmsCommit;
  Index: LongInt;
begin
  if (Device^.Features and GraphicsFeatureModeset) = 0 then
    Exit;
  Commit := BeginKmsCommit(Device, nil);
  if Commit = nil then
    Exit;
  { Every object, as if new: the hardware lost it all. }
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
    Commit^.State.Crtcs[Index].Changed := True;
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    Commit^.State.Planes[Index].Changed := True;
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    Commit^.State.Connectors[Index].Changed := True;
  ZeroMemory(@Commit^.Previous, SizeOf(Commit^.Previous));
  CommitKms(Device, Commit, DrmModeAtomicAllowModeset, 0);
end;

procedure SuspendGraphicsDevice(Context: Pointer);
var
  Device: PGraphicsDevice;
begin
  Device := PGraphicsDevice(Context);
  AcquireMutex(Device^.Lock);
  Device^.Suspended := True;
  ReleaseMutex(Device^.Lock);
  if Assigned(Device^.Operations^.Suspend) then
    Device^.Operations^.Suspend(Device);
end;

procedure ResumeGraphicsDevice(Context: Pointer);
var
  Device: PGraphicsDevice;
begin
  Device := PGraphicsDevice(Context);
  if Assigned(Device^.Operations^.Resume) then
    Device^.Operations^.Resume(Device);
  AcquireMutex(Device^.Lock);
  Device^.Suspended := False;
  RecommitKmsState(Device);
  ReleaseMutex(Device^.Lock);
end;

{ --- Registering ------------------------------------------------------------------ }

procedure PrepareGraphicsDevice(Device: PGraphicsDevice);
begin
  InitializeMutex(Device^.Lock);
  InitializeDeviceBuffers(Device);
  Device^.Minor := -1;
  Device^.Kms.MinimumWidth := 1;
  Device^.Kms.MinimumHeight := 1;
  Device^.Kms.MaximumWidth := 8192;
  Device^.Kms.MaximumHeight := 8192;
  Device^.Kms.CursorWidth := 64;
  Device^.Kms.CursorHeight := 64;
  Device^.Kms.PreferredDepth := 24;
end;

procedure LogDevice(Device: PGraphicsDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('graphics');
  DebugWrite(@Device^.Name[0]);
  DebugWrite(': card');
  DebugWriteDecimal(Device^.Minor);
  if Device^.RenderNode <> nil then
  begin
    DebugWrite(' and renderD');
    DebugWriteDecimal(DrmRenderMinorBase + Device^.Minor);
  end;
  DebugWrite(', ');
  DebugWriteDecimal(Device^.Kms.Description.CrtcCount);
  DebugWrite(' CRTCs, ');
  DebugWriteDecimal(Device^.Kms.Description.PlaneCount);
  DebugWrite(' planes, ');
  DebugWriteDecimal(Device^.Kms.Description.ConnectorCount);
  DebugWriteLine(' connectors');
  DebugEndMessage;
end;

function RegisterGraphicsDevice(Device: PGraphicsDevice): LongInt;
var
  Name: array[0..15] of Char;
  Digits: TNumberText;
begin
  if RegisteredCount = MaximumGraphicsDevices then
    Exit(ErrorNoSpace);
  if GraphicsDriver = nil then
    CreateGraphicsDriver;
  if GraphicsDriver = nil then
    Exit(ErrorOutOfMemory);
  Device^.Minor := RegisteredCount;
  Device^.CommitFenceContext := AllocateFenceContexts(1);
  if (Device^.Features and GraphicsFeatureModeset) <> 0 then
  begin
    Result := FinishKmsSetup(Device);
    if Result <> ErrorNone then
    begin
      DiscardKmsObjects(Device);
      Exit;
    end;
  end;
  StartKmsCommits(Device);
  CopyText(@Name[0], 'card', SizeOf(Name));
  CopyText(@Name[4], FormatDecimal(Device^.Minor, Digits), SizeOf(Name) - 4);
  Device^.PrimaryNode := MakeNode(Device, @Name[0], GraphicsNodePrimary, CardMode);
  if Device^.PrimaryNode = nil then
    Exit(ErrorOutOfMemory);
  if (Device^.Features and GraphicsFeatureRender) <> 0 then
  begin
    CopyText(@Name[0], 'renderD', SizeOf(Name));
    CopyText(@Name[7], FormatDecimal(DrmRenderMinorBase + Device^.Minor, Digits), SizeOf(Name) - 7);
    Device^.RenderNode := MakeNode(Device, @Name[0], GraphicsNodeRender, RenderMode);
  end;
  Devices[RegisteredCount] := Device;
  Inc(RegisteredCount);
  RegisterPowerHandler(@Device^.Name[0], PowerStageServices, @SuspendGraphicsDevice, @ResumeGraphicsDevice,
    Device);
  LogDevice(Device);
  Result := ErrorNone;
end;

end.
