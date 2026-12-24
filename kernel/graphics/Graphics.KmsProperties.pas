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
  The standard KMS properties (docs/Graphics.md, "Properties"), with
  Linux's names, types and flags, and how each reads and writes a field
  of the atomic state:

    planes:     type, FB_ID, CRTC_ID, SRC_X, SRC_Y, SRC_W, SRC_H, CRTC_X,
                CRTC_Y, CRTC_W, CRTC_H, IN_FENCE_FD, IN_FORMATS,
                FB_DAMAGE_CLIPS, and HOTSPOT_X, HOTSPOT_Y on cursor planes
    CRTCs:      ACTIVE, MODE_ID, OUT_FENCE_PTR, VRR_ENABLED
    connectors: CRTC_ID, DPMS, EDID, link-status, non-desktop

  A state holds a reference to each framebuffer and blob it names
  (HoldStateReferences when a state is copied, ReleaseStateReferences
  when one is dropped). The device's Lock is held.
}
unit Graphics.KmsProperties;

{$mode objfpc}

interface

uses
  Graphics.KmsState,
  Graphics.Types;

const
  MaximumObjectProperties = 20;

type
  TKmsPropertyList = record
    Count: LongInt;
    Properties: array[0..MaximumObjectProperties - 1] of PKmsProperty;
  end;

{ Makes the standard properties of a device (FinishKmsSetup). }
function CreateStandardProperties(Device: PGraphicsDevice): LongInt;
{ The properties an object has, as a client with Atomic sees them. }
procedure ListObjectProperties(Device: PGraphicsDevice; Item: PKmsObject; Atomic: Boolean;
  out List: TKmsPropertyList);
{ A property's value for an object in State. }
function GetPropertyValue(Device: PGraphicsDevice; const State: TKmsState; Item: PKmsObject;
  Property_: PKmsProperty): QWord;
{ Sets a property of an object in State (a commit's), checking the value
  against the property and resolving ids (framebuffers, blobs, CRTCs,
  sync files of File); ErrorNone, ErrorInvalidArgument, or ErrorNotFound
  for an id that names nothing. }
function SetPropertyValue(Device: PGraphicsDevice; File_: PGraphicsFile; var State: TKmsState; Item: PKmsObject;
  Property_: PKmsProperty; Value: QWord): LongInt;
{ The references a state holds (framebuffers, mode and damage blobs,
  in-fences). }
procedure HoldStateReferences(const State: TKmsState);
procedure ReleaseStateReferences(Device: PGraphicsDevice; var State: TKmsState);

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Graphics.HandleTables,
  Graphics.Fences,
  Graphics.Sharing,
  Graphics.KmsObjects;

const
  Unsigned32Maximum = $FFFFFFFF;
  Signed32Minimum = -2147483648;
  Signed32Maximum = 2147483647;

function NewProperty(Device: PGraphicsDevice; Name: PChar; Flags: LongWord; Role: TKmsPropertyRole;
  Minimum, Maximum: Int64): PKmsProperty;
begin
  Result := PKmsProperty(AllocateZeroedKernelMemory(SizeOf(TKmsProperty)));
  if Result = nil then
    Exit;
  Result^.Header.Kind := KmsObjectProperty;
  CopyText(@Result^.Name[0], Name, DrmPropNameLen);
  Result^.Flags := Flags;
  Result^.Role := Role;
  Result^.Minimum := Minimum;
  Result^.Maximum := Maximum;
  Result^.Header.Id := InsertGraphicsHandle(Device^.Kms.Objects, Result);
  if Result^.Header.Id = 0 then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Device^.Kms.Properties[Role] := Result;
end;

procedure AddEnum(Property_: PKmsProperty; Value: QWord; Name: PChar);
begin
  if (Property_ = nil) or (Property_^.EnumCount >= MaximumPropertyEnums) then
    Exit;
  Property_^.Enums[Property_^.EnumCount].Value := Value;
  CopyText(@Property_^.Enums[Property_^.EnumCount].Name[0], Name, DrmPropNameLen);
  Inc(Property_^.EnumCount);
end;

function CreateStandardProperties(Device: PGraphicsDevice): LongInt;
var
  Property_: PKmsProperty;
  Role: TKmsPropertyRole;
begin
  Property_ := NewProperty(Device, 'type', DrmModePropEnum or DrmModePropImmutable, KmsRolePlaneType, 0, 0);
  AddEnum(Property_, DrmPlaneTypeOverlay, 'Overlay');
  AddEnum(Property_, DrmPlaneTypePrimary, 'Primary');
  AddEnum(Property_, DrmPlaneTypeCursor, 'Cursor');
  NewProperty(Device, 'FB_ID', DrmModePropObject or DrmModePropAtomic, KmsRoleFbId, 0, 0)^.ObjectType :=
    DrmModeObjectFb;
  NewProperty(Device, 'CRTC_ID', DrmModePropObject or DrmModePropAtomic, KmsRoleCrtcId, 0, 0)^.ObjectType :=
    DrmModeObjectCrtc;
  NewProperty(Device, 'SRC_X', DrmModePropRange or DrmModePropAtomic, KmsRoleSrcX, 0, Unsigned32Maximum);
  NewProperty(Device, 'SRC_Y', DrmModePropRange or DrmModePropAtomic, KmsRoleSrcY, 0, Unsigned32Maximum);
  NewProperty(Device, 'SRC_W', DrmModePropRange or DrmModePropAtomic, KmsRoleSrcW, 0, Unsigned32Maximum);
  NewProperty(Device, 'SRC_H', DrmModePropRange or DrmModePropAtomic, KmsRoleSrcH, 0, Unsigned32Maximum);
  NewProperty(Device, 'CRTC_X', DrmModePropSignedRange or DrmModePropAtomic, KmsRoleCrtcX, Signed32Minimum,
    Signed32Maximum);
  NewProperty(Device, 'CRTC_Y', DrmModePropSignedRange or DrmModePropAtomic, KmsRoleCrtcY, Signed32Minimum,
    Signed32Maximum);
  NewProperty(Device, 'CRTC_W', DrmModePropRange or DrmModePropAtomic, KmsRoleCrtcW, 0, Signed32Maximum);
  NewProperty(Device, 'CRTC_H', DrmModePropRange or DrmModePropAtomic, KmsRoleCrtcH, 0, Signed32Maximum);
  NewProperty(Device, 'IN_FENCE_FD', DrmModePropSignedRange or DrmModePropAtomic, KmsRoleInFenceFd, -1,
    Signed32Maximum);
  NewProperty(Device, 'IN_FORMATS', DrmModePropBlob or DrmModePropImmutable, KmsRoleInFormats, 0, 0);
  NewProperty(Device, 'FB_DAMAGE_CLIPS', DrmModePropBlob or DrmModePropAtomic, KmsRoleDamageClips, 0, 0);
  NewProperty(Device, 'HOTSPOT_X', DrmModePropSignedRange or DrmModePropAtomic, KmsRoleHotspotX, Signed32Minimum,
    Signed32Maximum);
  NewProperty(Device, 'HOTSPOT_Y', DrmModePropSignedRange or DrmModePropAtomic, KmsRoleHotspotY, Signed32Minimum,
    Signed32Maximum);
  NewProperty(Device, 'ACTIVE', DrmModePropRange or DrmModePropAtomic, KmsRoleActive, 0, 1);
  NewProperty(Device, 'MODE_ID', DrmModePropBlob or DrmModePropAtomic, KmsRoleModeId, 0, 0);
  NewProperty(Device, 'OUT_FENCE_PTR', DrmModePropRange or DrmModePropAtomic, KmsRoleOutFencePtr, 0, -1);
  NewProperty(Device, 'VRR_ENABLED', DrmModePropRange, KmsRoleVrrEnabled, 0, 1);
  NewProperty(Device, 'CRTC_ID', DrmModePropObject or DrmModePropAtomic, KmsRoleConnectorCrtcId, 0, 0)^.ObjectType :=
    DrmModeObjectCrtc;
  Property_ := NewProperty(Device, 'DPMS', DrmModePropEnum, KmsRoleDpms, 0, 0);
  AddEnum(Property_, DrmModeDpmsOn, 'On');
  AddEnum(Property_, DrmModeDpmsStandby, 'Standby');
  AddEnum(Property_, DrmModeDpmsSuspend, 'Suspend');
  AddEnum(Property_, DrmModeDpmsOff, 'Off');
  NewProperty(Device, 'EDID', DrmModePropBlob or DrmModePropImmutable, KmsRoleEdid, 0, 0);
  Property_ := NewProperty(Device, 'link-status', DrmModePropEnum, KmsRoleLinkStatus, 0, 0);
  AddEnum(Property_, DrmModeLinkStatusGood, 'Good');
  AddEnum(Property_, DrmModeLinkStatusBad, 'Bad');
  NewProperty(Device, 'non-desktop', DrmModePropRange or DrmModePropImmutable, KmsRoleNonDesktop, 0, 1);
  for Role := Succ(KmsRoleNone) to High(TKmsPropertyRole) do
    if (Role <> KmsRoleRotation) and (Role <> KmsRoleZpos) and (Device^.Kms.Properties[Role] = nil) then
      Exit(ErrorOutOfMemory);
  Result := ErrorNone;
end;

procedure Add(var List: TKmsPropertyList; Device: PGraphicsDevice; Role: TKmsPropertyRole; Atomic: Boolean);
var
  Property_: PKmsProperty;
begin
  Property_ := Device^.Kms.Properties[Role];
  if (Property_ = nil) or (List.Count >= MaximumObjectProperties) then
    Exit;
  if not Atomic and ((Property_^.Flags and DrmModePropAtomic) <> 0) then
    Exit;
  List.Properties[List.Count] := Property_;
  Inc(List.Count);
end;

procedure ListObjectProperties(Device: PGraphicsDevice; Item: PKmsObject; Atomic: Boolean;
  out List: TKmsPropertyList);
var
  Plane: LongInt;
begin
  List.Count := 0;
  case Item^.Kind of
    KmsObjectPlane:
      begin
        Plane := PKmsPlane(Item)^.Index;
        Add(List, Device, KmsRolePlaneType, Atomic);
        Add(List, Device, KmsRoleFbId, Atomic);
        Add(List, Device, KmsRoleCrtcId, Atomic);
        Add(List, Device, KmsRoleSrcX, Atomic);
        Add(List, Device, KmsRoleSrcY, Atomic);
        Add(List, Device, KmsRoleSrcW, Atomic);
        Add(List, Device, KmsRoleSrcH, Atomic);
        Add(List, Device, KmsRoleCrtcX, Atomic);
        Add(List, Device, KmsRoleCrtcY, Atomic);
        Add(List, Device, KmsRoleCrtcW, Atomic);
        Add(List, Device, KmsRoleCrtcH, Atomic);
        Add(List, Device, KmsRoleInFenceFd, Atomic);
        Add(List, Device, KmsRoleInFormats, Atomic);
        Add(List, Device, KmsRoleDamageClips, Atomic);
        if Device^.Kms.Description.Planes[Plane].Kind = KmsPlaneCursor then
        begin
          Add(List, Device, KmsRoleHotspotX, Atomic);
          Add(List, Device, KmsRoleHotspotY, Atomic);
        end;
      end;
    KmsObjectCrtc:
      begin
        Add(List, Device, KmsRoleActive, Atomic);
        Add(List, Device, KmsRoleModeId, Atomic);
        Add(List, Device, KmsRoleOutFencePtr, Atomic);
        Add(List, Device, KmsRoleVrrEnabled, Atomic);
      end;
    KmsObjectConnector:
      begin
        Add(List, Device, KmsRoleConnectorCrtcId, Atomic);
        Add(List, Device, KmsRoleDpms, Atomic);
        Add(List, Device, KmsRoleEdid, Atomic);
        Add(List, Device, KmsRoleLinkStatus, Atomic);
        Add(List, Device, KmsRoleNonDesktop, Atomic);
      end;
  end;
end;

function CrtcId(Device: PGraphicsDevice; Index: LongInt): QWord;
begin
  if Index = NoKmsCrtc then
    Exit(0);
  Result := Device^.Kms.Crtcs[Index].Header.Id;
end;

function GetPropertyValue(Device: PGraphicsDevice; const State: TKmsState; Item: PKmsObject;
  Property_: PKmsProperty): QWord;
var
  Index: LongInt;
begin
  Result := 0;
  case Item^.Kind of
    KmsObjectPlane:
      begin
        Index := PKmsPlane(Item)^.Index;
        case Property_^.Role of
          KmsRolePlaneType: Result := Ord(Device^.Kms.Description.Planes[Index].Kind);
          KmsRoleFbId: Result := State.Planes[Index].Framebuffer.Id;
          KmsRoleCrtcId: Result := CrtcId(Device, State.Planes[Index].Crtc);
          KmsRoleSrcX: Result := State.Planes[Index].SourceX;
          KmsRoleSrcY: Result := State.Planes[Index].SourceY;
          KmsRoleSrcW: Result := State.Planes[Index].SourceWidth;
          KmsRoleSrcH: Result := State.Planes[Index].SourceHeight;
          KmsRoleCrtcX: Result := QWord(Int64(State.Planes[Index].CrtcX));
          KmsRoleCrtcY: Result := QWord(Int64(State.Planes[Index].CrtcY));
          KmsRoleCrtcW: Result := State.Planes[Index].CrtcWidth;
          KmsRoleCrtcH: Result := State.Planes[Index].CrtcHeight;
          KmsRoleInFenceFd: Result := QWord(Int64(-1));
          KmsRoleInFormats: Result := Device^.Kms.Planes[Index].FormatsBlob^.Header.Id;
          KmsRoleDamageClips: Result := 0;
          KmsRoleHotspotX: Result := QWord(Int64(State.Planes[Index].HotspotX));
          KmsRoleHotspotY: Result := QWord(Int64(State.Planes[Index].HotspotY));
        end;
      end;
    KmsObjectCrtc:
      begin
        Index := PKmsCrtc(Item)^.Index;
        case Property_^.Role of
          KmsRoleActive: Result := Ord(State.Crtcs[Index].Active);
          KmsRoleModeId: Result := State.Crtcs[Index].ModeBlob;
          KmsRoleOutFencePtr: Result := 0;
          KmsRoleVrrEnabled: Result := 0;
        end;
      end;
    KmsObjectConnector:
      begin
        Index := PKmsConnector(Item)^.Index;
        case Property_^.Role of
          KmsRoleConnectorCrtcId: Result := CrtcId(Device, State.Connectors[Index].Crtc);
          KmsRoleDpms: Result := State.Connectors[Index].Dpms;
          KmsRoleEdid:
            if Device^.Kms.Connectors[Index].EdidBlob <> nil then
              Result := Device^.Kms.Connectors[Index].EdidBlob^.Header.Id;
          KmsRoleLinkStatus: Result := DrmModeLinkStatusGood;
          KmsRoleNonDesktop: Result := 0;
        end;
      end;
  end;
end;

{ --- Setting ----------------------------------------------------------------- }

function InRange(Property_: PKmsProperty; Value: QWord): Boolean;
var
  Index: LongInt;
begin
  if (Property_^.Flags and DrmModePropRange) <> 0 then
    Exit((Property_^.Maximum = -1) or ((Value >= QWord(Property_^.Minimum)) and (Value <= QWord(Property_^.Maximum))));
  if (Property_^.Flags and DrmModePropExtendedType) = DrmModePropSignedRange then
    Exit((Int64(Value) >= Property_^.Minimum) and (Int64(Value) <= Property_^.Maximum));
  if (Property_^.Flags and DrmModePropEnum) <> 0 then
  begin
    for Index := 0 to Property_^.EnumCount - 1 do
      if Property_^.Enums[Index].Value = Value then
        Exit(True);
    Exit(False);
  end;
  Result := True;
end;

function SetPlaneFramebuffer(Device: PGraphicsDevice; var Plane: TKmsPlaneState; Id: QWord): LongInt;
var
  Framebuffer: PKmsFramebuffer;
begin
  Framebuffer := nil;
  if Id <> 0 then
  begin
    Framebuffer := LookupKmsFramebuffer(Device, LongWord(Id));
    if Framebuffer = nil then
      Exit(ErrorNotFound);
  end;
  DereferenceKmsFramebuffer(PKmsFramebuffer(Plane.Framebuffer.Framebuffer));
  ZeroMemory(@Plane.Framebuffer, SizeOf(Plane.Framebuffer));
  if Framebuffer <> nil then
  begin
    Plane.Framebuffer.Id := Framebuffer^.Header.Id;
    Plane.Framebuffer.Width := Framebuffer^.Width;
    Plane.Framebuffer.Height := Framebuffer^.Height;
    Plane.Framebuffer.PixelFormat := Framebuffer^.PixelFormat;
    Plane.Framebuffer.Framebuffer := Framebuffer;
  end;
  Result := ErrorNone;
end;

function ResolveCrtc(Device: PGraphicsDevice; Id: QWord; out Index: LongInt): LongInt;
begin
  Index := NoKmsCrtc;
  if Id = 0 then
    Exit(ErrorNone);
  Index := CrtcIndexOfId(Device, LongWord(Id));
  if Index < 0 then
  begin
    Index := NoKmsCrtc;
    Exit(ErrorNotFound);
  end;
  Result := ErrorNone;
end;

function SetModeBlob(Device: PGraphicsDevice; var Crtc: TKmsCrtcState; Id: QWord): LongInt;
var
  Blob: PKmsBlob;
begin
  Blob := nil;
  if Id <> 0 then
  begin
    Blob := LookupKmsBlob(Device, LongWord(Id));
    if Blob = nil then
      Exit(ErrorNotFound);
    if Blob^.Length <> SizeOf(TDrmModeModeinfo) then
    begin
      DereferenceKmsBlob(Device, Blob);
      Exit(ErrorInvalidArgument);
    end;
  end;
  DereferenceKmsBlob(Device, PKmsBlob(Crtc.ModeBlobObject));
  Crtc.ModeBlobObject := Blob;
  if Blob = nil then
  begin
    Crtc.ModeBlob := 0;
    ZeroMemory(@Crtc.Mode, SizeOf(Crtc.Mode));
    Crtc.Enable := False;
  end
  else
  begin
    Crtc.ModeBlob := Blob^.Header.Id;
    CopyMemory(@Crtc.Mode, Blob^.Data, SizeOf(TDrmModeModeinfo));
    Crtc.Enable := True;
  end;
  Result := ErrorNone;
end;

function SetDamageBlob(Device: PGraphicsDevice; var Plane: TKmsPlaneState; Id: QWord): LongInt;
var
  Blob: PKmsBlob;
begin
  Blob := nil;
  if Id <> 0 then
  begin
    Blob := LookupKmsBlob(Device, LongWord(Id));
    if Blob = nil then
      Exit(ErrorNotFound);
    if (Blob^.Length mod SizeOf(TDrmModeRect)) <> 0 then
    begin
      DereferenceKmsBlob(Device, Blob);
      Exit(ErrorInvalidArgument);
    end;
  end;
  DereferenceKmsBlob(Device, PKmsBlob(Plane.DamageBlobObject));
  Plane.DamageBlobObject := Blob;
  if Blob = nil then
    Plane.DamageBlob := 0
  else
    Plane.DamageBlob := Blob^.Header.Id;
  Result := ErrorNone;
end;

function SetInFence(var Plane: TKmsPlaneState; Value: QWord): LongInt;
var
  Fence: PGraphicsFence;
begin
  if Int64(Value) = -1 then
    Exit(ErrorNone);
  Fence := ImportSyncFile(Int64(Value));
  if Fence = nil then
    Exit(ErrorInvalidArgument);
  DereferenceFence(PGraphicsFence(Plane.InFence));
  Plane.InFence := Fence;
  Result := ErrorNone;
end;

function SetPropertyValue(Device: PGraphicsDevice; File_: PGraphicsFile; var State: TKmsState; Item: PKmsObject;
  Property_: PKmsProperty; Value: QWord): LongInt;
var
  Index: LongInt;
  CrtcIndex: LongInt;
begin
  if (Property_^.Flags and DrmModePropImmutable) <> 0 then
    Exit(ErrorInvalidArgument);
  if not InRange(Property_, Value) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
  case Item^.Kind of
    KmsObjectPlane:
      begin
        Index := PKmsPlane(Item)^.Index;
        State.Planes[Index].Changed := True;
        case Property_^.Role of
          KmsRoleFbId: Result := SetPlaneFramebuffer(Device, State.Planes[Index], Value);
          KmsRoleCrtcId:
            begin
              Result := ResolveCrtc(Device, Value, CrtcIndex);
              if Result = ErrorNone then
              begin
                if State.Planes[Index].Crtc <> NoKmsCrtc then
                  State.Crtcs[State.Planes[Index].Crtc].Changed := True;
                State.Planes[Index].Crtc := CrtcIndex;
                if CrtcIndex <> NoKmsCrtc then
                  State.Crtcs[CrtcIndex].Changed := True;
              end;
            end;
          KmsRoleSrcX: State.Planes[Index].SourceX := LongWord(Value);
          KmsRoleSrcY: State.Planes[Index].SourceY := LongWord(Value);
          KmsRoleSrcW: State.Planes[Index].SourceWidth := LongWord(Value);
          KmsRoleSrcH: State.Planes[Index].SourceHeight := LongWord(Value);
          KmsRoleCrtcX: State.Planes[Index].CrtcX := LongInt(Int64(Value));
          KmsRoleCrtcY: State.Planes[Index].CrtcY := LongInt(Int64(Value));
          KmsRoleCrtcW: State.Planes[Index].CrtcWidth := LongWord(Value);
          KmsRoleCrtcH: State.Planes[Index].CrtcHeight := LongWord(Value);
          KmsRoleInFenceFd: Result := SetInFence(State.Planes[Index], Value);
          KmsRoleDamageClips: Result := SetDamageBlob(Device, State.Planes[Index], Value);
          KmsRoleHotspotX: State.Planes[Index].HotspotX := LongInt(Int64(Value));
          KmsRoleHotspotY: State.Planes[Index].HotspotY := LongInt(Int64(Value));
        else
          Result := ErrorInvalidArgument;
        end;
      end;
    KmsObjectCrtc:
      begin
        Index := PKmsCrtc(Item)^.Index;
        State.Crtcs[Index].Changed := True;
        case Property_^.Role of
          KmsRoleActive: State.Crtcs[Index].Active := Value <> 0;
          KmsRoleModeId: Result := SetModeBlob(Device, State.Crtcs[Index], Value);
          KmsRoleOutFencePtr: State.Crtcs[Index].OutFenceAddress := Value;
          KmsRoleVrrEnabled: ;
        else
          Result := ErrorInvalidArgument;
        end;
      end;
    KmsObjectConnector:
      begin
        Index := PKmsConnector(Item)^.Index;
        State.Connectors[Index].Changed := True;
        case Property_^.Role of
          KmsRoleConnectorCrtcId:
            begin
              Result := ResolveCrtc(Device, Value, CrtcIndex);
              if Result = ErrorNone then
              begin
                if State.Connectors[Index].Crtc <> NoKmsCrtc then
                  State.Crtcs[State.Connectors[Index].Crtc].Changed := True;
                State.Connectors[Index].Crtc := CrtcIndex;
                if CrtcIndex <> NoKmsCrtc then
                  State.Crtcs[CrtcIndex].Changed := True;
              end;
            end;
          KmsRoleDpms: State.Connectors[Index].Dpms := LongWord(Value);
          KmsRoleLinkStatus: ;
        else
          Result := ErrorInvalidArgument;
        end;
      end;
  else
    Result := ErrorInvalidArgument;
  end;
end;

{ --- References ------------------------------------------------------------------ }

procedure HoldStateReferences(const State: TKmsState);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumKmsPlanes - 1 do
  begin
    ReferenceKmsFramebuffer(PKmsFramebuffer(State.Planes[Index].Framebuffer.Framebuffer));
    ReferenceKmsBlob(PKmsBlob(State.Planes[Index].DamageBlobObject));
    ReferenceFence(PGraphicsFence(State.Planes[Index].InFence));
  end;
  for Index := 0 to MaximumKmsCrtcs - 1 do
    ReferenceKmsBlob(PKmsBlob(State.Crtcs[Index].ModeBlobObject));
end;

procedure ReleaseStateReferences(Device: PGraphicsDevice; var State: TKmsState);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumKmsPlanes - 1 do
  begin
    DereferenceKmsFramebuffer(PKmsFramebuffer(State.Planes[Index].Framebuffer.Framebuffer));
    State.Planes[Index].Framebuffer.Framebuffer := nil;
    DereferenceKmsBlob(Device, PKmsBlob(State.Planes[Index].DamageBlobObject));
    State.Planes[Index].DamageBlobObject := nil;
    DereferenceFence(PGraphicsFence(State.Planes[Index].InFence));
    State.Planes[Index].InFence := nil;
  end;
  for Index := 0 to MaximumKmsCrtcs - 1 do
  begin
    DereferenceKmsBlob(Device, PKmsBlob(State.Crtcs[Index].ModeBlobObject));
    State.Crtcs[Index].ModeBlobObject := nil;
  end;
end;

end.
