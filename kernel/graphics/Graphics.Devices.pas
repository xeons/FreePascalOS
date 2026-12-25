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

  A device outlives its driver's stop as Linux's drm_dev_unplug lets it
  (Graphics.DeviceUnplug): every call through its nodes passes a gate
  (drm_dev_enter and drm_dev_exit) that the unplug closes and drains;
  its open files become husks that answer ErrorNoDevice until closed.
  The minor and the nodes are the node's: the next driver started on
  the same device node registers its device into them again (card0
  stays card0), so a program opens it again by the same name.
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

{ For Graphics.DeviceUnplug. Closes Device's nodes: no new call, then
  waits for those inside (False if some were still in after
  Milliseconds); the nodes and the minor wait for the next driver of
  the same device node. }
function CloseGraphicsNodes(Device: PGraphicsDevice; Milliseconds: QWord): Boolean;
{ Every open file of Device is let go of as if closed, and kept as a
  husk until its program closes it. }
procedure HuskGraphicsFiles(Device: PGraphicsDevice);

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.Clock,
  Kernel.Scheduler,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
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
  { A node's device object's extension: the kernel's, for good. }
  PGraphicsNode = ^TGraphicsNode;
  TGraphicsNode = record
    { nil while the minor has no driver. }
    Device: PGraphicsDevice;
    Kind: TGraphicsNodeKind;
    { Calls inside through this node now. }
    Calls: Int64;
  end;

  { A minor: its device now (nil: unplugged, waiting for the next driver
    of OwnerNode) and its nodes. }
  TGraphicsSlot = record
    Device: PGraphicsDevice;
    OwnerNode: LongWord;
    PrimaryNode: PDeviceObject;
    RenderNode: PDeviceObject;
  end;

var
  GraphicsDriver: PDriverObject;
  Slots: array[0..MaximumGraphicsDevices - 1] of TGraphicsSlot;
  RegisteredCount: LongInt;

function GraphicsDeviceCount: LongInt;
begin
  Result := RegisteredCount;
end;

function GraphicsDeviceAt(Index: LongInt): PGraphicsDevice;
begin
  if (Index < 0) or (Index >= RegisteredCount) then
    Exit(nil);
  Result := Slots[Index].Device;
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

{ drm_dev_enter: the node's device, counted as called into until
  LeaveNode; nil (nothing to leave) once it is unplugged. }
function EnterNode(Node: PGraphicsNode): PGraphicsDevice;
begin
  AtomicIncrement(Node^.Calls);
  FullMemoryBarrier;
  Result := Node^.Device;
  if (Result = nil) or Result^.Unplugged then
  begin
    AtomicDecrement(Node^.Calls);
    Result := nil;
  end;
end;

procedure LeaveNode(Node: PGraphicsNode);
begin
  AtomicDecrement(Node^.Calls);
end;

function OpenFileOf(Node: PGraphicsNode; Graphics: PGraphicsDevice; var Request: TIoRequest): LongInt; forward;

function OpenNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Node: PGraphicsNode;
  Graphics: PGraphicsDevice;
begin
  Node := NodeOf(Device);
  Graphics := EnterNode(Node);
  if Graphics = nil then
    Exit(ErrorNoDevice);
  Result := OpenFileOf(Node, Graphics, Request);
  LeaveNode(Node);
end;

function OpenFileOf(Node: PGraphicsNode; Graphics: PGraphicsDevice; var Request: TIoRequest): LongInt;
var
  File_: PGraphicsFile;
begin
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

{ What closing File_ lets go of (the record itself stays). }
procedure TearDownFile(Graphics: PGraphicsDevice; File_: PGraphicsFile);
begin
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
end;

function CloseNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Node: PGraphicsNode;
  Graphics: PGraphicsDevice;
  File_: PGraphicsFile;
begin
  Result := ErrorNone;
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  if File_ = nil then
    Exit;
  Node := NodeOf(Device);
  if not File_^.Husk then
  begin
    Graphics := EnterNode(Node);
    if Graphics <> nil then
    begin
      TearDownFile(Graphics, File_);
      LeaveNode(Node);
    end
    else
      { Its device is being unplugged: the unplug lets go of the file. }
      while not File_^.Husk do
        SleepMilliseconds(1);
  end;
  Request.OpenFile^.ReadyEvent := nil;
  Request.OpenFile^.Context := nil;
  FreeKernelMemory(File_);
end;

function ReadNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Node: PGraphicsNode;
  File_: PGraphicsFile;
  Bytes: Int64;
begin
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  Node := NodeOf(Device);
  if File_^.Husk or (EnterNode(Node) = nil) then
    Exit(ErrorNoDevice);
  Bytes := ReadGraphicsEvents(File_, Request.Buffer, Request.Length, False);
  LeaveNode(Node);
  if Bytes < 0 then
    Exit(LongInt(-Bytes));
  Request.Information := Bytes;
  Result := ErrorNone;
end;

function ControlNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Node: PGraphicsNode;
  File_: PGraphicsFile;
begin
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  Request.Information := 0;
  Node := NodeOf(Device);
  if File_^.Husk or (EnterNode(Node) = nil) then
    Exit(ErrorNoDevice);
  Result := DispatchGraphicsIoctl(File_^.Device, File_, Request.ControlCode, Request.Buffer, Request.Length);
  LeaveNode(Node);
end;

{ mmap at a buffer's fake offset: its pages, or its range of the BAR
  (device memory, write-combined), or what the driver says for the
  offset's kind. }
function MapBufferOf(File_: PGraphicsFile; var Request: TIoRequest): LongInt; forward;

function MapNode(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Node: PGraphicsNode;
  File_: PGraphicsFile;
begin
  File_ := PGraphicsFile(Request.OpenFile^.Context);
  Node := NodeOf(Device);
  if File_^.Husk or (EnterNode(Node) = nil) then
    Exit(ErrorNoDevice);
  Result := MapBufferOf(File_, Request);
  LeaveNode(Node);
end;

function MapBufferOf(File_: PGraphicsFile; var Request: TIoRequest): LongInt;
var
  Graphics: PGraphicsDevice;
  Buffer: PGraphicsBufferObject;
  Inside: QWord;
  Kind: LongWord;
begin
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
  { The node is the minor's, for good (the next driver gets it). }
  LedgerHandOver(DeviceLedgerDeviceFile, PtrUInt(Result), LedgerOwnerKernel);
  Node := NodeOf(Result);
  Node^.Device := Device;
  Node^.Kind := Kind;
end;

{ --- Unplugging ---------------------------------------------------------------------- }

function WaitForNodeCalls(Node: PDeviceObject; GiveUpAt: QWord): Boolean;
begin
  Result := True;
  if Node = nil then
    Exit;
  while NodeOf(Node)^.Calls <> 0 do
  begin
    if UptimeMilliseconds > GiveUpAt then
      Exit(False);
    SleepMilliseconds(1);
  end;
end;

procedure EmptyNode(Node: PDeviceObject);
begin
  if Node <> nil then
    NodeOf(Node)^.Device := nil;
end;

function CloseGraphicsNodes(Device: PGraphicsDevice; Milliseconds: QWord): Boolean;
var
  GiveUpAt: QWord;
begin
  Device^.Unplugged := True;
  FullMemoryBarrier;
  NoteKmsDisplaysLit(Device, True);
  GiveUpAt := UptimeMilliseconds + Milliseconds;
  Result := WaitForNodeCalls(Device^.PrimaryNode, GiveUpAt);
  Result := WaitForNodeCalls(Device^.RenderNode, GiveUpAt) and Result;
  EmptyNode(Device^.PrimaryNode);
  EmptyNode(Device^.RenderNode);
  if (Device^.Minor >= 0) and (Device^.Minor < RegisteredCount) and (Slots[Device^.Minor].Device = Device) then
    Slots[Device^.Minor].Device := nil;
end;

procedure HuskGraphicsFiles(Device: PGraphicsDevice);
var
  File_: PGraphicsFile;
begin
  while Device^.Files <> nil do
  begin
    File_ := Device^.Files;
    TearDownFile(Device, File_);
    File_^.Husk := True;
    { A program waiting for events wakes, to read ErrorNoDevice. }
    SignalEvent(File_^.Ready);
  end;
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

{ The minor the node of the current ledger owner had before its driver
  stopped (-1: none). }
function MinorOfCurrentOwner: LongInt;
var
  Owner: TLedgerOwner;
  Index: LongInt;
begin
  Result := -1;
  Owner := CurrentLedgerOwner;
  if Owner = LedgerOwnerKernel then
    Exit;
  for Index := 0 to RegisteredCount - 1 do
    if (Slots[Index].Device = nil) and (Slots[Index].OwnerNode = Owner) then
      Exit(Index);
end;

function MakeNodes(Device: PGraphicsDevice; Slot: LongInt): LongInt;
var
  Name: array[0..15] of Char;
  Digits: TNumberText;
begin
  if Slots[Slot].PrimaryNode = nil then
  begin
    CopyText(@Name[0], 'card', SizeOf(Name));
    CopyText(@Name[4], FormatDecimal(Device^.Minor, Digits), SizeOf(Name) - 4);
    Slots[Slot].PrimaryNode := MakeNode(Device, @Name[0], GraphicsNodePrimary, CardMode);
    if Slots[Slot].PrimaryNode = nil then
      Exit(ErrorOutOfMemory);
  end;
  if ((Device^.Features and GraphicsFeatureRender) <> 0) and (Slots[Slot].RenderNode = nil) then
  begin
    CopyText(@Name[0], 'renderD', SizeOf(Name));
    CopyText(@Name[7], FormatDecimal(DrmRenderMinorBase + Device^.Minor, Digits), SizeOf(Name) - 7);
    Slots[Slot].RenderNode := MakeNode(Device, @Name[0], GraphicsNodeRender, RenderMode);
  end;
  Device^.PrimaryNode := Slots[Slot].PrimaryNode;
  if (Device^.Features and GraphicsFeatureRender) <> 0 then
    Device^.RenderNode := Slots[Slot].RenderNode;
  Result := ErrorNone;
end;

function RegisterGraphicsDevice(Device: PGraphicsDevice): LongInt;
var
  Slot: LongInt;
  Again: Boolean;
begin
  { A driver started again on its node takes its minor back. }
  Slot := MinorOfCurrentOwner;
  Again := Slot >= 0;
  if not Again then
  begin
    if RegisteredCount = MaximumGraphicsDevices then
      Exit(ErrorNoSpace);
    Slot := RegisteredCount;
  end;
  if GraphicsDriver = nil then
    CreateGraphicsDriver;
  if GraphicsDriver = nil then
    Exit(ErrorOutOfMemory);
  Device^.Minor := Slot;
  Device^.Unplugged := False;
  Device^.OwnerNode := CurrentLedgerOwner;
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
  Result := MakeNodes(Device, Slot);
  if Result <> ErrorNone then
    Exit;
  Slots[Slot].OwnerNode := CurrentLedgerOwner;
  if not Again then
    Inc(RegisteredCount);
  FullMemoryBarrier;
  Slots[Slot].Device := Device;
  { The nodes lead to it now. }
  NodeOf(Device^.PrimaryNode)^.Device := Device;
  if Device^.RenderNode <> nil then
    NodeOf(Device^.RenderNode)^.Device := Device;
  RegisterPowerHandler(@Device^.Name[0], PowerStageServices, @SuspendGraphicsDevice, @ResumeGraphicsDevice,
    Device);
  { The state the driver found (the firmware's lit pipes). }
  if (Device^.Features and GraphicsFeatureModeset) <> 0 then
    NoteKmsDisplaysLit(Device, False);
  LogDevice(Device);
  Result := ErrorNone;
end;

end.
