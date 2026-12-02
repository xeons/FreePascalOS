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
  graphicstest - checks the graphics framework on the first graphics
  device (docs/Graphics.md, "Tests")

  graphicstest [-n]

  The version, capabilities and node; client capabilities; dumb buffers
  created, mapped, written and read back through a second mapping;
  buffers shared as handles (PRIME): imported again in this program and
  mapped through the shared handle, then given to a child (this program
  with --child), which imports it on its own open of the card, checks
  the picture and changes it; sync objects: waits without a fence, with
  WAIT_FOR_SUBMIT running out of time (ETIME), signalled, reset, created
  signalled; timelines: points signalled, queried, waited for, waited for
  before they exist, transferred to a binary object; a sync object
  shared and imported, its fence as a sync file put into another; and
  KMS: the resources, the connector and its modes, the planes and their
  types, atomic commits tested (good and bad) and made, a page flip with
  its event, the legacy page flip, the cursor, WAIT_VBLANK. -n leaves
  the KMS part out (another program has the screen).

  Each check prints a line; the last says how many passed; the exit
  status is 1 if any failed. Without a graphics device it says so and
  exits with 0.
}
program GraphicsTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Abi.Graphics,
  Sys.Errors,
  Sys.Kernel,
  Sys.Objects,
  Sys.Processes,
  Sys.Graphics,
  Sys.Kms;

const
  BufferWidth = 256;
  BufferHeight = 128;
  ChildPattern = $00C0FFEE;
  ParentPattern = $00ABCDEF;
  ShortWaitNanoseconds = 20000000;
  EventWaitMilliseconds = 2000;

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  Card: TGraphicsCard;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteLn('graphicstest: pass: ', Name)
  else
  begin
    WriteLn('graphicstest: FAIL: ', Name);
    Inc(Failures);
  end;
end;

procedure Fill(Pixels: PLongWord; Count: LongWord; Value: LongWord);
var
  Index: LongWord;
begin
  for Index := 0 to Count - 1 do
    Pixels[Index] := Value;
end;

function AllEqual(Pixels: PLongWord; Count: LongWord; Value: LongWord): Boolean;
var
  Index: LongWord;
begin
  for Index := 0 to Count - 1 do
    if Pixels[Index] <> Value then
      Exit(False);
  Result := True;
end;

{ --- The device --------------------------------------------------------------- }

procedure TestDevice;
var
  Version: TGraphicsVersion;
  Value: QWord;
  Node: TDrmFposNode;
begin
  Check('DRM_IOCTL_VERSION', (GetGraphicsVersion(Card, Version) = ErrorNone) and (Version.Name <> ''));
  WriteLn('graphicstest: driver ', Version.Name, ' ', Version.Major, '.', Version.Minor, '.', Version.Patchlevel,
    ' (', Version.Description, ')');
  Check('dumb buffers', (GetGraphicsCapability(Card, DrmCapDumbBuffer, Value) = ErrorNone) and (Value = 1));
  Check('PRIME import and export', (GetGraphicsCapability(Card, DrmCapPrime, Value) = ErrorNone) and
    (Value = DrmPrimeCapImport or DrmPrimeCapExport));
  Check('sync objects and timelines', (GetGraphicsCapability(Card, DrmCapSyncobj, Value) = ErrorNone) and
    (Value = 1) and (GetGraphicsCapability(Card, DrmCapSyncobjTimeline, Value) = ErrorNone) and (Value = 1));
  Check('a 64x64 cursor', (GetGraphicsCapability(Card, DrmCapCursorWidth, Value) = ErrorNone) and (Value = 64));
  Check('an unknown capability refused', GetGraphicsCapability(Card, $7777, Value) = ErrorInvalidArgument);
  Check('the node: card0 of a PCI device', (GetGraphicsNode(Card, Node) = ErrorNone) and
    (Node.NodeKind = DrmNodeKindPrimary) and (Node.Minor = 0) and (Node.Bus = DrmNodeBusPci) and
    (Node.VendorId <> 0));
  Check('client capabilities: universal planes, atomic',
    (SetGraphicsClientCapability(Card, DrmClientCapUniversalPlanes, 1) = ErrorNone) and
    (SetGraphicsClientCapability(Card, DrmClientCapAtomic, 1) = ErrorNone));
  Check('an unknown ioctl refused', GraphicsIoctlWithoutData(Card, DrmIoctlType or $9F) <> ErrorNone);
end;

{ --- Buffers ------------------------------------------------------------------- }

procedure TestBuffers;
var
  Buffer: TDumbBuffer;
  Second: Pointer;
  Shared: Int64;
  Imported: LongWord;
  SharedPixels: Int64;
  Options: TProcessOptions;
  Arguments: array[0..4] of PChar;
  HandleText: string;
  SizeText: string;
  Child: Int64;
  Passed: array[0..0] of Int64;
begin
  Check('a dumb buffer created and mapped', CreateDumbBuffer(Card, BufferWidth, BufferHeight, Buffer) = ErrorNone);
  if Buffer.Pixels = nil then
    Exit;
  Check('its pitch and size', (Buffer.Pitch >= BufferWidth * 4) and (Buffer.Size >= QWord(Buffer.Pitch) * BufferHeight));
  Fill(Buffer.Pixels, Buffer.Size div 4, ParentPattern);
  Check('mapped again: the same pixels',
    (MapBufferHandle(Card, Buffer.Handle, Buffer.Size, Second) = ErrorNone) and
    AllEqual(Second, Buffer.Size div 4, ParentPattern));
  if Second <> nil then
    KernelFreeMemory(Second);
  Check('a buffer shared as a handle', (ExportBuffer(Card, Buffer.Handle, Shared) = ErrorNone) and (Shared >= 0));
  Check('imported again: the same buffer handle', (ImportBuffer(Card, Shared, Imported) = ErrorNone) and
    (Imported = Buffer.Handle));
  SharedPixels := KernelMapHandle(Shared, 0, Buffer.Size);
  Check('the shared handle mapped: the same pixels', (SharedPixels > 0) and
    AllEqual(Pointer(PtrUInt(SharedPixels)), Buffer.Size div 4, ParentPattern));
  if SharedPixels > 0 then
    KernelFreeMemory(Pointer(PtrUInt(SharedPixels)));
  { A child imports it on its own open of the card. }
  HandleText := IntToStr(Shared);
  SizeText := IntToStr(Buffer.Size);
  Arguments[0] := 'graphicstest';
  Arguments[1] := '--child';
  Arguments[2] := PChar(HandleText);
  Arguments[3] := PChar(SizeText);
  Arguments[4] := nil;
  DefaultProcessOptions(Options);
  Passed[0] := Shared;
  Options.PassedHandles := @Passed[0];
  Options.PassedHandleCount := 1;
  Child := StartProgram('/bin/graphicstest', @Arguments[0], Options);
  Check('a child imports the shared buffer and changes it', (Child >= 0) and (WaitForProgram(Child) = 0) and
    AllEqual(Buffer.Pixels, Buffer.Size div 4, ChildPattern));
  CloseHandle(Shared);
  DestroyDumbBuffer(Card, Buffer);
  Check('a closed buffer handle cannot be closed again', CloseBufferHandle(Card, Buffer.Handle) <> ErrorNone);
end;

function RunChild(SharedHandle: Int64; Size: QWord): LongInt;
var
  Handle: LongWord;
  Pixels: Pointer;
begin
  Result := 1;
  if OpenGraphicsCard(Card, 0) <> ErrorNone then
    Exit;
  if (ImportBuffer(Card, SharedHandle, Handle) = ErrorNone) and
     (MapBufferHandle(Card, Handle, Size, Pixels) = ErrorNone) and AllEqual(Pixels, Size div 4, ParentPattern) then
  begin
    Fill(Pixels, Size div 4, ChildPattern);
    Result := 0;
  end;
  CloseGraphicsCard(Card);
end;

{ --- Sync objects --------------------------------------------------------------- }

function Soon: Int64;
begin
  Result := MonotonicNanoseconds + ShortWaitNanoseconds;
end;

procedure TestSyncObjects;
var
  Binary: LongWord;
  Signaled: LongWord;
  Timeline: LongWord;
  Target: LongWord;
  Imported: LongWord;
  First: LongWord;
  Shared: Int64;
  SyncFile: Int64;
  Points: array[0..0] of QWord;
begin
  Check('a sync object created', CreateSyncObject(Card, False, Binary) = ErrorNone);
  Check('waiting without a fence: EINVAL', WaitSyncObjects(Card, [Binary], 0, Soon, First) = ErrorInvalidArgument);
  Check('waiting for submission runs out of time: ETIME',
    WaitSyncObjects(Card, [Binary], DrmSyncobjWaitFlagsWaitForSubmit, Soon, First) = ErrorTimerExpired);
  Check('signalled, the wait is over', (SignalSyncObjects(Card, [Binary]) = ErrorNone) and
    (WaitSyncObjects(Card, [Binary], 0, Soon, First) = ErrorNone));
  Check('reset, nothing to wait for again', (ResetSyncObjects(Card, [Binary]) = ErrorNone) and
    (WaitSyncObjects(Card, [Binary], DrmSyncobjWaitFlagsWaitForSubmit, Soon, First) = ErrorTimerExpired));
  Check('one created signalled', (CreateSyncObject(Card, True, Signaled) = ErrorNone) and
    (WaitSyncObjects(Card, [Signaled], 0, 0, First) = ErrorNone));
  Check('any of two: the signalled one first',
    (WaitSyncObjects(Card, [Binary, Signaled], DrmSyncobjWaitFlagsWaitForSubmit, Soon, First) = ErrorNone) and
    (First = 1));
  Check('a timeline created', CreateSyncObject(Card, False, Timeline) = ErrorNone);
  Check('point 5 signalled and queried', (SignalTimelinePoints(Card, [Timeline], [5]) = ErrorNone) and
    (QueryTimelinePoints(Card, [Timeline], 0, Points) = ErrorNone) and (Points[0] = 5));
  Check('point 3 is signalled with 5', WaitTimelinePoints(Card, [Timeline], [3], 0, Soon, First) = ErrorNone);
  Check('point 7 not submitted: ETIME',
    WaitTimelinePoints(Card, [Timeline], [7], DrmSyncobjWaitFlagsWaitForSubmit, Soon, First) = ErrorTimerExpired);
  Check('point 4 refused below 5', SignalTimelinePoints(Card, [Timeline], [4]) <> ErrorNone);
  Check('point 7 signalled and waited for', (SignalTimelinePoints(Card, [Timeline], [7]) = ErrorNone) and
    (WaitTimelinePoints(Card, [Timeline], [7], 0, Soon, First) = ErrorNone));
  Check('point 7 transferred to a binary object', (CreateSyncObject(Card, False, Target) = ErrorNone) and
    (TransferSyncObject(Card, Timeline, 7, Target, 0) = ErrorNone) and
    (WaitSyncObjects(Card, [Target], 0, Soon, First) = ErrorNone));
  Check('a sync object shared and imported', (ExportSyncObject(Card, Signaled, 0, Shared) = ErrorNone) and
    (ImportSyncObject(Card, Shared, Imported) = ErrorNone) and
    (WaitSyncObjects(Card, [Imported], 0, 0, First) = ErrorNone));
  CloseHandle(Shared);
  Check('its fence as a sync file, put into another object',
    (ExportSyncObject(Card, Signaled, DrmSyncobjHandleToFdFlagsExportSyncFile, SyncFile) = ErrorNone) and
    (WaitForHandle(SyncFile, 0) = ErrorNone) and (ResetSyncObjects(Card, [Binary]) = ErrorNone) and
    (ImportSyncFile(Card, SyncFile, Binary) = ErrorNone) and
    (WaitSyncObjects(Card, [Binary], 0, 0, First) = ErrorNone));
  CloseHandle(SyncFile);
  Check('sync objects destroyed', (DestroySyncObject(Card, Binary) = ErrorNone) and
    (DestroySyncObject(Card, Signaled) = ErrorNone) and (DestroySyncObject(Card, Timeline) = ErrorNone) and
    (DestroySyncObject(Card, Target) = ErrorNone) and (DestroySyncObject(Card, Imported) = ErrorNone) and
    (DestroySyncObject(Card, Binary) <> ErrorNone));
end;

{ --- KMS --------------------------------------------------------------------------- }

type
  TOutput = record
    CrtcId: LongWord;
    ConnectorId: LongWord;
    PrimaryId: LongWord;
    CursorId: LongWord;
    Mode: TDrmModeModeinfo;
  end;

function FindOutput(out Output: TOutput): Boolean;
var
  Resources: TKmsResources;
  Connector: TKmsConnector;
  Planes: TIdArray;
  Index: LongInt;
  Kind: LongInt;
begin
  Output := Default(TOutput);
  Result := False;
  Check('KMS resources: CRTCs and connectors', (GetKmsResources(Card, Resources) = ErrorNone) and
    (Length(Resources.Crtcs) > 0) and (Length(Resources.Connectors) > 0));
  if (Length(Resources.Crtcs) = 0) or (Length(Resources.Connectors) = 0) then
    Exit;
  Check('the connector: connected, with modes', (GetKmsConnector(Card, Resources.Connectors[0], Connector) = ErrorNone)
    and (Connector.Connection = DrmConnectionConnected) and (Length(Connector.Modes) > 0) and
    ((Connector.Modes[0].ModeType and DrmModeTypePreferred) <> 0));
  if Length(Connector.Modes) = 0 then
    Exit;
  Output.CrtcId := Resources.Crtcs[0];
  Output.ConnectorId := Connector.Id;
  Output.Mode := Connector.Modes[0];
  WriteLn('graphicstest: connector ', Connector.Id, ': ', Length(Connector.Modes), ' modes, preferred ',
    Output.Mode.Hdisplay, 'x', Output.Mode.Vdisplay);
  Check('planes', (GetKmsPlanes(Card, Planes) = ErrorNone) and (Length(Planes) >= 2));
  for Index := 0 to High(Planes) do
  begin
    Kind := KmsPlaneType(Card, Planes[Index]);
    if (Kind = DrmPlaneTypePrimary) and (Output.PrimaryId = 0) then
      Output.PrimaryId := Planes[Index]
    else if (Kind = DrmPlaneTypeCursor) and (Output.CursorId = 0) then
      Output.CursorId := Planes[Index];
  end;
  Check('a primary and a cursor plane', (Output.PrimaryId <> 0) and (Output.CursorId <> 0));
  Result := Output.PrimaryId <> 0;
end;

function PropertyOf(ObjectId, ObjectType: LongWord; const Name: string): LongWord;
var
  Value: QWord;
begin
  Result := FindKmsProperty(Card, ObjectId, ObjectType, Name, Value);
end;

{ The whole output: mode, connector, primary plane showing Framebuffer. }
procedure DescribeOutput(var Request: TKmsAtomicRequest; const Output: TOutput; ModeBlob, Framebuffer: LongWord;
  WithCrtc: Boolean);
var
  Width: LongWord;
  Height: LongWord;
begin
  Width := Output.Mode.Hdisplay;
  Height := Output.Mode.Vdisplay;
  AddKmsAtomicProperty(Request, Output.CrtcId, PropertyOf(Output.CrtcId, DrmModeObjectCrtc, 'MODE_ID'), ModeBlob);
  AddKmsAtomicProperty(Request, Output.CrtcId, PropertyOf(Output.CrtcId, DrmModeObjectCrtc, 'ACTIVE'), 1);
  AddKmsAtomicProperty(Request, Output.ConnectorId,
    PropertyOf(Output.ConnectorId, DrmModeObjectConnector, 'CRTC_ID'), Output.CrtcId);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'FB_ID'),
    Framebuffer);
  if WithCrtc then
    AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'CRTC_ID'),
      Output.CrtcId)
  else
    AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'CRTC_ID'), 0);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'SRC_X'), 0);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'SRC_Y'), 0);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'SRC_W'),
    QWord(Width) shl 16);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'SRC_H'),
    QWord(Height) shl 16);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'CRTC_X'), 0);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'CRTC_Y'), 0);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'CRTC_W'), Width);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'CRTC_H'),
    Height);
end;

{ Waits for the card's events and finds a flip completion with UserData. }
function FlipEventCame(const Output: TOutput; UserData: QWord): Boolean;
var
  Events: TKmsEvents;
  Index: LongInt;
begin
  Result := False;
  if WaitForHandle(Card.Handle, EventWaitMilliseconds) <> ErrorNone then
    Exit;
  if ReadKmsEvents(Card, Events) <> ErrorNone then
    Exit;
  for Index := 0 to High(Events) do
    if (Events[Index].EventType = DrmEventFlipComplete) and (Events[Index].UserData = UserData) and
       (Events[Index].CrtcId = Output.CrtcId) then
      Exit(True);
end;

procedure TestKms;
var
  Output: TOutput;
  Front: TDumbBuffer;
  Back: TDumbBuffer;
  Cursor: TDumbBuffer;
  FrontId: LongWord;
  BackId: LongWord;
  RefusedId: LongWord;
  ModeBlob: LongWord;
  Request: TKmsAtomicRequest;
  Plane: TKmsPlane;
  CursorRequest: TDrmModeCursor2;
  Vblank: TDrmWaitVblankRequest;
  Before: LongWord;
begin
  if not FindOutput(Output) then
    Exit;
  Check('the master', SetGraphicsMaster(Card) = ErrorNone);
  Check('two framebuffers', (CreateDumbBuffer(Card, Output.Mode.Hdisplay, Output.Mode.Vdisplay, Front) = ErrorNone) and
    (CreateDumbBuffer(Card, Output.Mode.Hdisplay, Output.Mode.Vdisplay, Back) = ErrorNone) and
    (AddKmsFramebuffer(Card, Front.Width, Front.Height, DrmFormatXrgb8888, Front.Handle, Front.Pitch,
     FrontId) = ErrorNone) and
    (AddKmsFramebuffer(Card, Back.Width, Back.Height, DrmFormatXrgb8888, Back.Handle, Back.Pitch,
     BackId) = ErrorNone));
  if (Front.Pixels = nil) or (Back.Pixels = nil) then
    Exit;
  Fill(Front.Pixels, Front.Size div 4, $00336699);
  Fill(Back.Pixels, Back.Size div 4, $00996633);
  Check('a mode blob', CreateKmsBlob(Card, @Output.Mode, SizeOf(Output.Mode), ModeBlob) = ErrorNone);
  BeginKmsAtomic(Request);
  DescribeOutput(Request, Output, ModeBlob, FrontId, False);
  Check('a commit with a plane but no CRTC tested: EINVAL',
    CommitKmsAtomic(Card, Request, DrmModeAtomicTestOnly or DrmModeAtomicAllowModeset, 0) = ErrorInvalidArgument);
  BeginKmsAtomic(Request);
  DescribeOutput(Request, Output, ModeBlob, FrontId, True);
  Check('the output tested', CommitKmsAtomic(Card, Request, DrmModeAtomicTestOnly or DrmModeAtomicAllowModeset,
    0) = ErrorNone);
  Check('the output committed', CommitKmsAtomic(Card, Request, DrmModeAtomicAllowModeset, 0) = ErrorNone);
  BeginKmsAtomic(Request);
  AddKmsAtomicProperty(Request, Output.PrimaryId, PropertyOf(Output.PrimaryId, DrmModeObjectPlane, 'FB_ID'), BackId);
  Check('a nonblocking flip with an event', (CommitKmsAtomic(Card, Request,
    DrmModeAtomicNonblock or DrmModePageFlipEvent, $1234) = ErrorNone) and FlipEventCame(Output, $1234));
  Check('a legacy page flip with an event', (PageFlipKms(Card, Output.CrtcId, FrontId, DrmModePageFlipEvent,
    $5678) = ErrorNone) and FlipEventCame(Output, $5678));
  Check('a framebuffer of no buffer refused', AddKmsFramebuffer(Card, 64, 64, DrmFormatXrgb8888, 9999, 256,
    RefusedId) <> ErrorNone);
  Check('a cursor buffer', CreateDumbBuffer(Card, 64, 64, Cursor) = ErrorNone);
  if Cursor.Pixels <> nil then
  begin
    Fill(Cursor.Pixels, 64 * 64, $FFFF0000);
    FillChar(CursorRequest, SizeOf(CursorRequest), 0);
    CursorRequest.Flags := DrmModeCursorBo or DrmModeCursorMove;
    CursorRequest.CrtcId := Output.CrtcId;
    CursorRequest.Handle := Cursor.Handle;
    CursorRequest.Width := 64;
    CursorRequest.Height := 64;
    CursorRequest.X := 100;
    CursorRequest.Y := 80;
    CursorRequest.HotX := 2;
    CursorRequest.HotY := 3;
    Check('the cursor set and moved (CURSOR2)', (GraphicsIoctl(Card, DrmIoctlModeCursor2, CursorRequest) = ErrorNone)
      and (GetKmsPlane(Card, Output.CursorId, Plane) = ErrorNone) and (Plane.FramebufferId <> 0) and
      (Plane.CrtcId = Output.CrtcId));
    CursorRequest.Flags := DrmModeCursorBo;
    CursorRequest.Handle := 0;
    Check('the cursor hidden', (GraphicsIoctl(Card, DrmIoctlModeCursor2, CursorRequest) = ErrorNone) and
      (GetKmsPlane(Card, Output.CursorId, Plane) = ErrorNone) and (Plane.FramebufferId = 0));
    DestroyDumbBuffer(Card, Cursor);
  end;
  FillChar(Vblank, SizeOf(Vblank), 0);
  Vblank.SequenceType := DrmVblankRelative;
  Vblank.Sequence := 0;
  GraphicsIoctl(Card, DrmIoctlWaitVblank, Vblank);
  Before := Vblank.Sequence;
  FillChar(Vblank, SizeOf(Vblank), 0);
  Vblank.SequenceType := DrmVblankRelative;
  Vblank.Sequence := 2;
  Check('WAIT_VBLANK for two vblanks', (GraphicsIoctl(Card, DrmIoctlWaitVblank, Vblank) = ErrorNone) and
    (Vblank.Sequence >= Before + 2));
  Check('the framebuffers removed', (RemoveKmsFramebuffer(Card, BackId) = ErrorNone) and
    (RemoveKmsFramebuffer(Card, FrontId) = ErrorNone) and (DestroyKmsBlob(Card, ModeBlob) = ErrorNone));
  DestroyDumbBuffer(Card, Front);
  DestroyDumbBuffer(Card, Back);
  Check('the master given up', DropGraphicsMaster(Card) = ErrorNone);
end;

var
  Error: LongInt;
begin
  if (ParamCount = 3) and (ParamStr(1) = '--child') then
    Halt(RunChild(StrToInt64(ParamStr(2)), StrToQWord(ParamStr(3))));
  Error := OpenGraphicsCard(Card, 0);
  if Error <> ErrorNone then
  begin
    WriteLn('graphicstest: no graphics device (', ErrorMessage(Error), '): 0 checks passed');
    Halt(0);
  end;
  TestDevice;
  TestBuffers;
  TestSyncObjects;
  if not ((ParamCount = 1) and (ParamStr(1) = '-n')) then
    TestKms;
  CloseGraphicsCard(Card);
  if Failures > 0 then
  begin
    WriteLn('graphicstest: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('graphicstest: all ', Checks, ' checks passed');
end.
