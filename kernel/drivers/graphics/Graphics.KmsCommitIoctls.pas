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
  The modesetting ioctls that change the state (docs/Graphics.md,
  "Atomic state and commits", "Vblank and page flips"): ATOMIC itself,
  and the legacy ones carried out as atomic commits as Linux's atomic
  helpers do - SETCRTC, SETPLANE, PAGE_FLIP, CURSOR and CURSOR2 (on the
  cursor plane), OBJ_SETPROPERTY and SETPROPERTY - with the vblank
  ioctls WAIT_VBLANK, CRTC_GET_SEQUENCE and CRTC_QUEUE_SEQUENCE.
}
unit Graphics.KmsCommitIoctls;

{$mode objfpc}
{$pointermath on}

interface

uses
  Graphics.Types;

function KmsCommitIoctlTable: PGraphicsIoctl;
function KmsCommitIoctlCount: LongInt;
{ Turns off the planes that show Framebuffer (its owner removes it), and
  the CRTC of a primary plane among them. The device's Lock is held. }
procedure TurnOffFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Framebuffer: PKmsFramebuffer);

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Memory.KernelHeap,
  Io.Requester,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.KmsProperties,
  Graphics.KmsAtomic,
  Graphics.KmsVblank,
  Graphics.Events,
  Graphics.BufferObjects;

const
  KmsFlags = IoctlModeset or IoctlLocked;
  MasterKmsFlags = IoctlModeset or IoctlLocked or IoctlMaster;
  { The most objects and properties one atomic commit names. }
  MaximumAtomicObjects = 128;
  MaximumAtomicProperties = 1024;
  VblankWaitMilliseconds = 1000;

{ Sets one property of an object in a commit, by role. }
function SetRole(Device: PGraphicsDevice; File_: PGraphicsFile; Commit: PKmsCommit; Item: PKmsObject;
  Role: TKmsPropertyRole; Value: QWord): LongInt;
begin
  Result := SetPropertyValue(Device, File_, Commit^.State, Item, Device^.Kms.Properties[Role], Value);
end;

{ --- ATOMIC ------------------------------------------------------------------------- }

function ObjectHasProperty(Device: PGraphicsDevice; Item: PKmsObject; Property_: PKmsProperty): Boolean;
var
  List: TKmsPropertyList;
  Index: LongInt;
begin
  ListObjectProperties(Device, Item, True, List);
  for Index := 0 to List.Count - 1 do
    if List.Properties[Index] = Property_ then
      Exit(True);
  Result := False;
end;

type
  { An atomic request's arrays, copied in. }
  TAtomicArrays = record
    Objects: PLongWord;
    Counts: PLongWord;
    Properties: PLongWord;
    Values: PQWord;
    Total: QWord;
  end;

procedure FreeAtomicArrays(var Arrays: TAtomicArrays);
begin
  if Arrays.Objects <> nil then
    FreeKernelMemory(Arrays.Objects);
  if Arrays.Counts <> nil then
    FreeKernelMemory(Arrays.Counts);
  if Arrays.Properties <> nil then
    FreeKernelMemory(Arrays.Properties);
  if Arrays.Values <> nil then
    FreeKernelMemory(Arrays.Values);
end;

function FetchAtomicArrays(const Request: TDrmModeAtomic; out Arrays: TAtomicArrays): LongInt;
var
  Index: LongWord;
begin
  ZeroMemory(@Arrays, SizeOf(Arrays));
  if Request.CountObjs = 0 then
    Exit(ErrorNone);
  Arrays.Objects := AllocateKernelMemory(QWord(Request.CountObjs) * SizeOf(LongWord));
  Arrays.Counts := AllocateKernelMemory(QWord(Request.CountObjs) * SizeOf(LongWord));
  if (Arrays.Objects = nil) or (Arrays.Counts = nil) then
    Exit(ErrorOutOfMemory);
  Result := CopyFromRequester(Arrays.Objects, Request.ObjsPtr, QWord(Request.CountObjs) * SizeOf(LongWord));
  if Result = ErrorNone then
    Result := CopyFromRequester(Arrays.Counts, Request.CountPropsPtr, QWord(Request.CountObjs) * SizeOf(LongWord));
  if Result <> ErrorNone then
    Exit;
  for Index := 0 to Request.CountObjs - 1 do
    Inc(Arrays.Total, Arrays.Counts[Index]);
  if Arrays.Total > MaximumAtomicProperties then
    Exit(ErrorInvalidArgument);
  if Arrays.Total = 0 then
    Exit;
  Arrays.Properties := AllocateKernelMemory(Arrays.Total * SizeOf(LongWord));
  Arrays.Values := AllocateKernelMemory(Arrays.Total * SizeOf(QWord));
  if (Arrays.Properties = nil) or (Arrays.Values = nil) then
    Exit(ErrorOutOfMemory);
  Result := CopyFromRequester(Arrays.Properties, Request.PropsPtr, Arrays.Total * SizeOf(LongWord));
  if Result = ErrorNone then
    Result := CopyFromRequester(Arrays.Values, Request.PropValuesPtr, Arrays.Total * SizeOf(QWord));
end;

{ Sets every property the arrays name in the commit. }
function ApplyAtomicArrays(Device: PGraphicsDevice; File_: PGraphicsFile; Commit: PKmsCommit;
  const Arrays: TAtomicArrays; ObjectCount: LongWord): LongInt;
var
  ObjectIndex: LongWord;
  PropertyIndex: LongWord;
  Position: QWord;
  Item: PKmsObject;
  Property_: PKmsProperty;
begin
  Result := ErrorNone;
  Position := 0;
  if ObjectCount = 0 then
    Exit;
  for ObjectIndex := 0 to ObjectCount - 1 do
  begin
    Item := LookupAnyKmsObject(Device, Arrays.Objects[ObjectIndex]);
    if Item = nil then
      Exit(ErrorNotFound);
    for PropertyIndex := 1 to Arrays.Counts[ObjectIndex] do
    begin
      Property_ := PKmsProperty(LookupKmsObject(Device, Arrays.Properties[Position], KmsObjectProperty));
      if (Property_ = nil) or not ObjectHasProperty(Device, Item, Property_) then
        Exit(ErrorNotFound);
      Result := SetPropertyValue(Device, File_, Commit^.State, Item, Property_, Arrays.Values[Position]);
      if Result <> ErrorNone then
        Exit;
      Inc(Position);
    end;
  end;
end;

function HandleAtomic(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeAtomic;
  Arrays: TAtomicArrays;
  Commit: PKmsCommit;
begin
  Request := Data;
  if (File_^.ClientCaps and ClientCapAtomic) = 0 then
    Exit(ErrorInvalidArgument);
  if ((Request^.Flags and not LongWord(DrmModeAtomicFlags)) <> 0) or (Request^.Reserved <> 0) or
     (((Request^.Flags and DrmModeAtomicTestOnly) <> 0) and ((Request^.Flags and DrmModePageFlipEvent) <> 0)) or
     ((Request^.Flags and DrmModePageFlipAsync) <> 0) or (Request^.CountObjs > MaximumAtomicObjects) then
    Exit(ErrorInvalidArgument);
  Result := FetchAtomicArrays(Request^, Arrays);
  Commit := nil;
  if Result = ErrorNone then
  begin
    Commit := BeginKmsCommit(Device, File_);
    if Commit = nil then
      Result := ErrorOutOfMemory;
  end;
  if Result = ErrorNone then
    Result := ApplyAtomicArrays(Device, File_, Commit, Arrays, Request^.CountObjs);
  if Result = ErrorNone then
    Result := CommitKms(Device, Commit, Request^.Flags, Request^.UserData)
  else if Commit <> nil then
    AbandonKmsCommit(Device, Commit);
  FreeAtomicArrays(Arrays);
end;

{ --- Legacy modesetting ----------------------------------------------------------------- }

function PrimaryPlaneOf(Device: PGraphicsDevice; Crtc: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if (Device^.Kms.Description.Planes[Index].Kind = KmsPlanePrimary) and
       ((Device^.Kms.Description.Planes[Index].PossibleCrtcs and (LongWord(1) shl Crtc)) <> 0) then
      Exit(Index);
  Result := -1;
end;

function CursorPlaneOf(Device: PGraphicsDevice; Crtc: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if (Device^.Kms.Description.Planes[Index].Kind = KmsPlaneCursor) and
       ((Device^.Kms.Description.Planes[Index].PossibleCrtcs and (LongWord(1) shl Crtc)) <> 0) then
      Exit(Index);
  Result := -1;
end;

{ Shows a framebuffer (Id; 0: none) on a plane over the whole of Width x
  Height of a CRTC, from (X, Y) of the framebuffer. }
function ShowOnPlane(Device: PGraphicsDevice; File_: PGraphicsFile; Commit: PKmsCommit; Plane, Crtc: LongInt;
  FramebufferId: LongWord; X, Y: LongInt; Width, Height: LongWord): LongInt;
var
  Item: PKmsObject;
begin
  Item := @Device^.Kms.Planes[Plane].Header;
  if FramebufferId = 0 then
  begin
    Result := SetRole(Device, File_, Commit, Item, KmsRoleFbId, 0);
    if Result = ErrorNone then
      Result := SetRole(Device, File_, Commit, Item, KmsRoleCrtcId, 0);
    Exit;
  end;
  Result := SetRole(Device, File_, Commit, Item, KmsRoleFbId, FramebufferId);
  if Result = ErrorNone then
    Result := SetRole(Device, File_, Commit, Item, KmsRoleCrtcId, Device^.Kms.Crtcs[Crtc].Header.Id);
  if Result <> ErrorNone then
    Exit;
  SetRole(Device, File_, Commit, Item, KmsRoleSrcX, QWord(LongWord(X)) shl 16);
  SetRole(Device, File_, Commit, Item, KmsRoleSrcY, QWord(LongWord(Y)) shl 16);
  SetRole(Device, File_, Commit, Item, KmsRoleSrcW, QWord(Width) shl 16);
  SetRole(Device, File_, Commit, Item, KmsRoleSrcH, QWord(Height) shl 16);
  SetRole(Device, File_, Commit, Item, KmsRoleCrtcX, 0);
  SetRole(Device, File_, Commit, Item, KmsRoleCrtcY, 0);
  SetRole(Device, File_, Commit, Item, KmsRoleCrtcW, Width);
  Result := SetRole(Device, File_, Commit, Item, KmsRoleCrtcH, Height);
end;

function HandleSetCrtc(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeCrtc;
  Crtc: LongInt;
  Plane: LongInt;
  Commit: PKmsCommit;
  Connectors: array[0..MaximumKmsConnectors - 1] of LongWord;
  Index: LongInt;
  Listed: LongInt;
  Item: PKmsObject;
  Blob: PKmsBlob;
  FramebufferId: LongWord;
begin
  Request := Data;
  Crtc := CrtcIndexOfId(Device, Request^.CrtcId);
  if Crtc < 0 then
    Exit(ErrorNotFound);
  if Request^.CountConnectors > MaximumKmsConnectors then
    Exit(ErrorInvalidArgument);
  Result := CopyFromRequester(@Connectors[0], Request^.SetConnectorsPtr,
    QWord(Request^.CountConnectors) * SizeOf(LongWord));
  if Result <> ErrorNone then
    Exit;
  Plane := PrimaryPlaneOf(Device, Crtc);
  Commit := BeginKmsCommit(Device, File_);
  if Commit = nil then
    Exit(ErrorOutOfMemory);
  Item := @Device^.Kms.Crtcs[Crtc].Header;
  { The connectors on it now go; those listed come. }
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    if Commit^.State.Connectors[Index].Crtc = Crtc then
      SetRole(Device, File_, Commit, @Device^.Kms.Connectors[Index].Header, KmsRoleConnectorCrtcId, 0);
  if (Request^.ModeValid = 0) or (Request^.CountConnectors = 0) then
  begin
    { Off. }
    SetRole(Device, File_, Commit, Item, KmsRoleActive, 0);
    SetRole(Device, File_, Commit, Item, KmsRoleModeId, 0);
    if Plane >= 0 then
      ShowOnPlane(Device, File_, Commit, Plane, Crtc, 0, 0, 0, 0, 0);
    Plane := CursorPlaneOf(Device, Crtc);
    if (Plane >= 0) and (Commit^.State.Planes[Plane].Crtc = Crtc) then
      ShowOnPlane(Device, File_, Commit, Plane, Crtc, 0, 0, 0, 0, 0);
    Exit(CommitKms(Device, Commit, DrmModeAtomicAllowModeset, 0));
  end;
  Blob := CreateKmsBlob(Device, @Request^.Mode, SizeOf(TDrmModeModeinfo), nil);
  if Blob = nil then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit(ErrorOutOfMemory);
  end;
  Result := SetRole(Device, File_, Commit, Item, KmsRoleModeId, Blob^.Header.Id);
  DereferenceKmsBlob(Device, Blob);
  SetRole(Device, File_, Commit, Item, KmsRoleActive, 1);
  for Listed := 0 to LongInt(Request^.CountConnectors) - 1 do
  begin
    Item := LookupKmsObject(Device, Connectors[Listed], KmsObjectConnector);
    if Item = nil then
      Result := ErrorNotFound
    else if Result = ErrorNone then
      Result := SetRole(Device, File_, Commit, Item, KmsRoleConnectorCrtcId, Request^.CrtcId);
  end;
  { fb_id -1: the framebuffer it shows now. }
  FramebufferId := Request^.FbId;
  if (FramebufferId = $FFFFFFFF) and (Plane >= 0) then
    FramebufferId := Commit^.State.Planes[Plane].Framebuffer.Id;
  if (Result = ErrorNone) and (Plane >= 0) then
    Result := ShowOnPlane(Device, File_, Commit, Plane, Crtc, FramebufferId, Request^.X, Request^.Y,
      Request^.Mode.Hdisplay, Request^.Mode.Vdisplay);
  if Result <> ErrorNone then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit;
  end;
  Result := CommitKms(Device, Commit, DrmModeAtomicAllowModeset, 0);
end;

function HandleSetPlane(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeSetPlane;
  Plane: PKmsPlane;
  Commit: PKmsCommit;
  Item: PKmsObject;
begin
  Request := Data;
  Plane := PKmsPlane(LookupKmsObject(Device, Request^.PlaneId, KmsObjectPlane));
  if Plane = nil then
    Exit(ErrorNotFound);
  Commit := BeginKmsCommit(Device, File_);
  if Commit = nil then
    Exit(ErrorOutOfMemory);
  Item := @Plane^.Header;
  if Request^.FbId = 0 then
  begin
    Result := SetRole(Device, File_, Commit, Item, KmsRoleFbId, 0);
    if Result = ErrorNone then
      Result := SetRole(Device, File_, Commit, Item, KmsRoleCrtcId, 0);
  end
  else
  begin
    Result := SetRole(Device, File_, Commit, Item, KmsRoleFbId, Request^.FbId);
    if Result = ErrorNone then
      Result := SetRole(Device, File_, Commit, Item, KmsRoleCrtcId, Request^.CrtcId);
    SetRole(Device, File_, Commit, Item, KmsRoleCrtcX, QWord(Int64(Request^.CrtcX)));
    SetRole(Device, File_, Commit, Item, KmsRoleCrtcY, QWord(Int64(Request^.CrtcY)));
    SetRole(Device, File_, Commit, Item, KmsRoleCrtcW, Request^.CrtcW);
    SetRole(Device, File_, Commit, Item, KmsRoleCrtcH, Request^.CrtcH);
    SetRole(Device, File_, Commit, Item, KmsRoleSrcX, Request^.SrcX);
    SetRole(Device, File_, Commit, Item, KmsRoleSrcY, Request^.SrcY);
    SetRole(Device, File_, Commit, Item, KmsRoleSrcW, Request^.SrcW);
    SetRole(Device, File_, Commit, Item, KmsRoleSrcH, Request^.SrcH);
  end;
  if Result <> ErrorNone then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit;
  end;
  Result := CommitKms(Device, Commit, 0, 0);
end;

function HandlePageFlip(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeCrtcPageFlip;
  Crtc: LongInt;
  Plane: LongInt;
  Commit: PKmsCommit;
  Flags: LongWord;
begin
  Request := Data;
  if ((Request^.Flags and not LongWord(DrmModePageFlipFlags)) <> 0) or
     ((Request^.Flags and DrmModePageFlipTarget) <> 0) or
     (((Request^.Flags and DrmModePageFlipAsync) <> 0) and not Device^.Kms.AsyncPageFlip) then
    Exit(ErrorInvalidArgument);
  Crtc := CrtcIndexOfId(Device, Request^.CrtcId);
  if Crtc < 0 then
    Exit(ErrorNotFound);
  Plane := PrimaryPlaneOf(Device, Crtc);
  if (Plane < 0) or not Device^.Kms.State.Crtcs[Crtc].Active or (Device^.Kms.State.Planes[Plane].Crtc <> Crtc) then
    Exit(ErrorInvalidArgument);
  Commit := BeginKmsCommit(Device, File_);
  if Commit = nil then
    Exit(ErrorOutOfMemory);
  Result := SetRole(Device, File_, Commit, @Device^.Kms.Planes[Plane].Header, KmsRoleFbId, Request^.FbId);
  if Result <> ErrorNone then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit;
  end;
  Flags := DrmModeAtomicNonblock or (Request^.Flags and DrmModePageFlipEvent);
  Result := CommitKms(Device, Commit, Flags, Request^.UserData);
end;

{ The cursor plane: a framebuffer of the buffer (kernel's, its id gone as
  soon as it shows) and its place. }
function SetCursor(Device: PGraphicsDevice; File_: PGraphicsFile; const Request: TDrmModeCursor2;
  WithHotspot: Boolean): LongInt;
var
  Crtc: LongInt;
  Plane: LongInt;
  Commit: PKmsCommit;
  Item: PKmsObject;
  Framebuffer: PKmsFramebuffer;
  Buffer: PGraphicsBufferObject;
begin
  if (Request.Flags and not LongWord(DrmModeCursorFlags)) <> 0 then
    Exit(ErrorInvalidArgument);
  Crtc := CrtcIndexOfId(Device, Request.CrtcId);
  if Crtc < 0 then
    Exit(ErrorNotFound);
  Plane := CursorPlaneOf(Device, Crtc);
  if Plane < 0 then
    Exit(ErrorUnsupported);
  Item := @Device^.Kms.Planes[Plane].Header;
  Commit := BeginKmsCommit(Device, File_);
  if Commit = nil then
    Exit(ErrorOutOfMemory);
  Framebuffer := nil;
  Result := ErrorNone;
  if (Request.Flags and DrmModeCursorBo) <> 0 then
  begin
    if Request.Handle = 0 then
    begin
      SetRole(Device, File_, Commit, Item, KmsRoleFbId, 0);
      SetRole(Device, File_, Commit, Item, KmsRoleCrtcId, 0);
    end
    else
    begin
      if (Request.Width = 0) or (Request.Height = 0) or (Request.Width > Device^.Kms.CursorWidth) or
         (Request.Height > Device^.Kms.CursorHeight) then
        Result := ErrorInvalidArgument
      else
      begin
        Buffer := LookupBufferHandle(File_, Request.Handle);
        if (Buffer = nil) or (Buffer^.Size < QWord(Request.Width) * Request.Height * 4) then
          Result := ErrorInvalidArgument
        else
        begin
          Framebuffer := AllocateZeroedKernelMemory(SizeOf(TKmsFramebuffer));
          if Framebuffer = nil then
            Result := ErrorOutOfMemory;
        end;
        if Result <> ErrorNone then
          DereferenceBufferObject(Buffer)
        else
        begin
          Framebuffer^.Width := Request.Width;
          Framebuffer^.Height := Request.Height;
          Framebuffer^.PixelFormat := DrmFormatArgb8888;
          Framebuffer^.Buffers[0] := Buffer;
          Framebuffer^.Pitches[0] := Request.Width * 4;
          Result := RegisterKmsFramebuffer(Device, Framebuffer);
          if Result <> ErrorNone then
          begin
            DereferenceBufferObject(Buffer);
            FreeKernelMemory(Framebuffer);
            Framebuffer := nil;
          end;
        end;
      end;
      if Result = ErrorNone then
      begin
        SetRole(Device, File_, Commit, Item, KmsRoleFbId, Framebuffer^.Header.Id);
        Result := SetRole(Device, File_, Commit, Item, KmsRoleCrtcId, Request.CrtcId);
        SetRole(Device, File_, Commit, Item, KmsRoleSrcX, 0);
        SetRole(Device, File_, Commit, Item, KmsRoleSrcY, 0);
        SetRole(Device, File_, Commit, Item, KmsRoleSrcW, QWord(Request.Width) shl 16);
        SetRole(Device, File_, Commit, Item, KmsRoleSrcH, QWord(Request.Height) shl 16);
        SetRole(Device, File_, Commit, Item, KmsRoleCrtcW, Request.Width);
        SetRole(Device, File_, Commit, Item, KmsRoleCrtcH, Request.Height);
        if WithHotspot then
        begin
          SetRole(Device, File_, Commit, Item, KmsRoleHotspotX, QWord(Int64(Request.HotX)));
          SetRole(Device, File_, Commit, Item, KmsRoleHotspotY, QWord(Int64(Request.HotY)));
        end;
      end;
    end;
  end;
  if (Result = ErrorNone) and ((Request.Flags and DrmModeCursorMove) <> 0) then
  begin
    SetRole(Device, File_, Commit, Item, KmsRoleCrtcX, QWord(Int64(Request.X)));
    SetRole(Device, File_, Commit, Item, KmsRoleCrtcY, QWord(Int64(Request.Y)));
  end;
  if Result = ErrorNone then
    Result := CommitKms(Device, Commit, KmsCommitImmediate, 0)
  else
    AbandonKmsCommit(Device, Commit);
  { The state holds the framebuffer now; its id and the reference made
    with it go. }
  if Framebuffer <> nil then
    RemoveKmsFramebuffer(Device, Framebuffer);
end;

function HandleCursor(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: TDrmModeCursor2;
begin
  ZeroMemory(@Request, SizeOf(Request));
  CopyMemory(@Request, Data, SizeOf(TDrmModeCursor));
  Result := SetCursor(Device, File_, Request, False);
end;

function HandleCursor2(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  Result := SetCursor(Device, File_, TDrmModeCursor2(Data^), True);
end;

function SetObjectProperty(Device: PGraphicsDevice; File_: PGraphicsFile; ObjectId, ObjectType, PropertyId: LongWord;
  Value: QWord): LongInt;
var
  Item: PKmsObject;
  Property_: PKmsProperty;
  Commit: PKmsCommit;
begin
  Item := LookupAnyKmsObject(Device, ObjectId);
  Property_ := PKmsProperty(LookupKmsObject(Device, PropertyId, KmsObjectProperty));
  if (Item = nil) or (Property_ = nil) or
     ((ObjectType <> DrmModeObjectAny) and (KmsObjectTypeOf(Item^.Kind) <> ObjectType)) or
     not ObjectHasProperty(Device, Item, Property_) then
    Exit(ErrorNotFound);
  if ((Property_^.Flags and DrmModePropAtomic) <> 0) and ((File_^.ClientCaps and ClientCapAtomic) = 0) then
    Exit(ErrorNotFound);
  Commit := BeginKmsCommit(Device, File_);
  if Commit = nil then
    Exit(ErrorOutOfMemory);
  Result := SetPropertyValue(Device, File_, Commit^.State, Item, Property_, Value);
  if Result <> ErrorNone then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit;
  end;
  Result := CommitKms(Device, Commit, DrmModeAtomicAllowModeset, 0);
end;

function HandleObjectSetProperty(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeObjSetProperty;
begin
  Request := Data;
  Result := SetObjectProperty(Device, File_, Request^.ObjId, Request^.ObjType, Request^.PropId, Request^.Value);
end;

function HandleConnectorSetProperty(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeConnectorSetProperty;
begin
  Request := Data;
  Result := SetObjectProperty(Device, File_, Request^.ConnectorId, DrmModeObjectConnector, Request^.PropId,
    Request^.Value);
end;

function HandleGamma(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  { No gamma tables yet (gamma_size 0). }
  Result := ErrorInvalidArgument;
end;

procedure TurnOffFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Framebuffer: PKmsFramebuffer);
var
  Commit: PKmsCommit;
  Index: LongInt;
  Crtc: LongInt;
  Connector: LongInt;
  Shown: Boolean;
begin
  Shown := False;
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if Device^.Kms.State.Planes[Index].Framebuffer.Framebuffer = Framebuffer then
      Shown := True;
  if not Shown then
    Exit;
  Commit := BeginKmsCommit(Device, File_);
  if Commit = nil then
    Exit;
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
  begin
    if Commit^.State.Planes[Index].Framebuffer.Framebuffer <> Framebuffer then
      Continue;
    Crtc := Commit^.State.Planes[Index].Crtc;
    SetRole(Device, File_, Commit, @Device^.Kms.Planes[Index].Header, KmsRoleFbId, 0);
    SetRole(Device, File_, Commit, @Device^.Kms.Planes[Index].Header, KmsRoleCrtcId, 0);
    if (Device^.Kms.Description.Planes[Index].Kind = KmsPlanePrimary) and (Crtc <> NoKmsCrtc) then
    begin
      SetRole(Device, File_, Commit, @Device^.Kms.Crtcs[Crtc].Header, KmsRoleActive, 0);
      SetRole(Device, File_, Commit, @Device^.Kms.Crtcs[Crtc].Header, KmsRoleModeId, 0);
      for Connector := 0 to Device^.Kms.Description.ConnectorCount - 1 do
        if Commit^.State.Connectors[Connector].Crtc = Crtc then
          SetRole(Device, File_, Commit, @Device^.Kms.Connectors[Connector].Header, KmsRoleConnectorCrtcId, 0);
    end;
  end;
  CommitKms(Device, Commit, DrmModeAtomicAllowModeset, 0);
end;

{ --- Vblank ----------------------------------------------------------------------- }

function VblankCrtcOf(SequenceType: LongWord): LongInt;
begin
  if (SequenceType and DrmVblankSecondary) <> 0 then
    Exit(1);
  Result := LongInt((SequenceType and DrmVblankHighCrtcMask) shr DrmVblankHighCrtcShift);
end;

{ Waits until Crtc's count reaches Target (the device's Lock is let go
  meanwhile). }
function WaitForVblankCount(Device: PGraphicsDevice; Crtc: LongInt; Target: QWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Count: QWord;
  Time: QWord;
begin
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  Inc(Device^.Kms.Crtcs[Crtc].Vblank.Users);
  RequestVblanksLocked(Device, Crtc);
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
  ReleaseMutex(Device^.Lock);
  Result := ErrorNone;
  while True do
  begin
    GetVblankCount(Device, Crtc, Count, Time);
    if Count >= Target then
      Break;
    case WaitForEventWithOptions(Device^.VblankSeen, VblankWaitMilliseconds, True) of
      WaitTimedOut:
        begin
          Result := ErrorBusy;
          Break;
        end;
      WaitAlerted:
        begin
          Result := ErrorInterrupted;
          Break;
        end;
    end;
  end;
  AcquireMutex(Device^.Lock);
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  Dec(Device^.Kms.Crtcs[Crtc].Vblank.Users);
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
end;

function HandleWaitVblank(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmWaitVblankRequest;
  Reply: ^TDrmWaitVblankReply;
  Crtc: LongInt;
  Count: QWord;
  Time: QWord;
  Target: QWord;
  Waiter: PVblankWaiter;
begin
  Request := Data;
  Reply := Data;
  Crtc := VblankCrtcOf(Request^.SequenceType);
  if (Crtc >= Device^.Kms.Description.CrtcCount) or not Device^.Kms.State.Crtcs[Crtc].Active then
    Exit(ErrorInvalidArgument);
  GetVblankCount(Device, Crtc, Count, Time);
  if (Request^.SequenceType and DrmVblankRelative) <> 0 then
    Target := Count + Request^.Sequence
  else
    Target := (Count and not QWord($FFFFFFFF)) or Request^.Sequence;
  if ((Request^.SequenceType and DrmVblankNextOnMiss) <> 0) and (Target <= Count) then
    Target := Count + 1;
  if (Request^.SequenceType and DrmVblankEvent) <> 0 then
  begin
    if not ReserveEventSpace(File_, SizeOf(TDrmEventVblank)) then
      Exit(ErrorOutOfMemory);
    Waiter := NewVblankWaiter;
    if Waiter = nil then
    begin
      ReleaseEventSpace(File_, SizeOf(TDrmEventVblank));
      Exit(ErrorOutOfMemory);
    end;
    Waiter^.Kind := VblankWaiterEvent;
    Waiter^.Target := Target;
    Waiter^.File_ := File_;
    Waiter^.UserData := Request^.Signal;
    QueueVblankWaiter(Device, Crtc, Waiter);
    Reply^.Sequence := LongWord(Target);
    Reply^.TvalSec := Int64(Time div 1000000000);
    Reply^.TvalUsec := Int64((Time mod 1000000000) div 1000);
    Exit(ErrorNone);
  end;
  Result := WaitForVblankCount(Device, Crtc, Target);
  GetVblankCount(Device, Crtc, Count, Time);
  Reply^.Sequence := LongWord(Count);
  Reply^.TvalSec := Int64(Time div 1000000000);
  Reply^.TvalUsec := Int64((Time mod 1000000000) div 1000);
end;

function HandleCrtcGetSequence(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmCrtcGetSequence;
  Crtc: LongInt;
  Count: QWord;
  Time: QWord;
begin
  Request := Data;
  Crtc := CrtcIndexOfId(Device, Request^.CrtcId);
  if Crtc < 0 then
    Exit(ErrorNotFound);
  GetVblankCount(Device, Crtc, Count, Time);
  Request^.Active := Ord(Device^.Kms.State.Crtcs[Crtc].Active);
  Request^.Sequence := Count;
  Request^.SequenceNs := Int64(Time);
  Result := ErrorNone;
end;

function HandleCrtcQueueSequence(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmCrtcQueueSequence;
  Crtc: LongInt;
  Count: QWord;
  Time: QWord;
  Waiter: PVblankWaiter;
begin
  Request := Data;
  Crtc := CrtcIndexOfId(Device, Request^.CrtcId);
  if Crtc < 0 then
    Exit(ErrorNotFound);
  if not Device^.Kms.State.Crtcs[Crtc].Active then
    Exit(ErrorInvalidArgument);
  GetVblankCount(Device, Crtc, Count, Time);
  if (Request^.Flags and DrmCrtcSequenceRelative) <> 0 then
    Request^.Sequence := Count + Request^.Sequence;
  if ((Request^.Flags and DrmCrtcSequenceNextOnMiss) <> 0) and (Request^.Sequence <= Count) then
    Request^.Sequence := Count + 1;
  if not ReserveEventSpace(File_, SizeOf(TDrmEventCrtcSequence)) then
    Exit(ErrorOutOfMemory);
  Waiter := NewVblankWaiter;
  if Waiter = nil then
  begin
    ReleaseEventSpace(File_, SizeOf(TDrmEventCrtcSequence));
    Exit(ErrorOutOfMemory);
  end;
  Waiter^.Kind := VblankWaiterSequence;
  Waiter^.Target := Request^.Sequence;
  Waiter^.File_ := File_;
  Waiter^.UserData := Request^.UserData;
  QueueVblankWaiter(Device, Crtc, Waiter);
  Result := ErrorNone;
end;

const
  Table: array[0..12] of TGraphicsIoctl = (
    (Code: DrmIoctlModeAtomic; Handler: @HandleAtomic; Flags: MasterKmsFlags),
    (Code: DrmIoctlModeSetCrtc; Handler: @HandleSetCrtc; Flags: MasterKmsFlags),
    (Code: DrmIoctlModeSetPlane; Handler: @HandleSetPlane; Flags: MasterKmsFlags),
    (Code: DrmIoctlModePageFlip; Handler: @HandlePageFlip; Flags: MasterKmsFlags),
    (Code: DrmIoctlModeCursor; Handler: @HandleCursor; Flags: MasterKmsFlags),
    (Code: DrmIoctlModeCursor2; Handler: @HandleCursor2; Flags: MasterKmsFlags),
    (Code: DrmIoctlModeObjectSetProperty; Handler: @HandleObjectSetProperty; Flags: MasterKmsFlags),
    (Code: DrmIoctlModeSetProperty; Handler: @HandleConnectorSetProperty; Flags: MasterKmsFlags),
    (Code: DrmIoctlModeGetGamma; Handler: @HandleGamma; Flags: KmsFlags),
    (Code: DrmIoctlModeSetGamma; Handler: @HandleGamma; Flags: MasterKmsFlags),
    (Code: DrmIoctlWaitVblank; Handler: @HandleWaitVblank; Flags: KmsFlags),
    (Code: DrmIoctlCrtcGetSequence; Handler: @HandleCrtcGetSequence; Flags: KmsFlags),
    (Code: DrmIoctlCrtcQueueSequence; Handler: @HandleCrtcQueueSequence; Flags: KmsFlags));

function KmsCommitIoctlTable: PGraphicsIoctl;
begin
  Result := @Table[0];
end;

function KmsCommitIoctlCount: LongInt;
begin
  Result := Length(Table);
end;

end.
