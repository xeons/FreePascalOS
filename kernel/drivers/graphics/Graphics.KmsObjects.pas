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
  The KMS objects of a device (docs/Graphics.md, "Objects"): a driver
  adds its CRTCs, planes, encoders and connectors while it registers
  the device (AddKms*), gives each connector its modes, and then
  FinishKmsSetup makes the standard properties and the blobs. Every
  object gets an id from one id space (the device's handle table of
  mode objects); framebuffers and blobs come and go with the files that
  make them, reference counted (a framebuffer stays while a plane shows
  it, after its file removed it).

  The device's Lock is held around everything here once the device is
  registered.
}
unit Graphics.KmsObjects;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Graphics.KmsState,
  Graphics.Types;

{ The driver's setup, before RegisterGraphicsDevice: each returns the
  object's index, or -1 when there are too many. }
function AddKmsCrtc(Device: PGraphicsDevice): LongInt;
function AddKmsPlane(Device: PGraphicsDevice; Kind: TKmsPlaneKind; PossibleCrtcs: LongWord;
  const Formats: array of LongWord; CanScale: Boolean): LongInt;
function AddKmsEncoder(Device: PGraphicsDevice; EncoderType, PossibleCrtcs: LongWord): LongInt;
function AddKmsConnector(Device: PGraphicsDevice; ConnectorType: LongWord; Encoder: LongInt): LongInt;
{ A connector's status, modes (preferred first or flagged), size and
  EDID (EdidBytes 0: none). Also after registering (hotplug), under the
  device's Lock. }
procedure SetKmsConnectorModes(Device: PGraphicsDevice; Connector: LongInt; Status: LongWord;
  const Modes: array of TDrmModeModeinfo; WidthMillimetres, HeightMillimetres: LongWord; Edid: PByte;
  EdidBytes: LongWord);
{ A mode of Width x Height at about RefreshHertz with timings made up
  in the manner of CVT reduced blanking (for virtual outputs). }
function MakeKmsMode(Width, Height, RefreshHertz: LongWord; Preferred: Boolean): TDrmModeModeinfo;
{ Gives ids to every object, makes the standard properties and the
  planes' format blobs; ErrorNone or ErrorOutOfMemory. }
function FinishKmsSetup(Device: PGraphicsDevice): LongInt;
{ Frees what FinishKmsSetup made (a device that failed to register). }
procedure DiscardKmsObjects(Device: PGraphicsDevice);

{ The object with Id, if it is of Kind; nil otherwise. }
function LookupKmsObject(Device: PGraphicsDevice; Id: LongWord; Kind: TKmsObjectKind): PKmsObject;
{ Any object with Id (nil: none). }
function LookupAnyKmsObject(Device: PGraphicsDevice; Id: LongWord): PKmsObject;
{ The Linux object type of a kind (DrmModeObject*). }
function KmsObjectTypeOf(Kind: TKmsObjectKind): LongWord;
{ The index of a CRTC by id (-1: none). }
function CrtcIndexOfId(Device: PGraphicsDevice; Id: LongWord): LongInt;

{ Blobs: a new one of Length bytes copied from Data (one reference, the
  owner's when Owner is set); nil if memory or ids ran out. }
function CreateKmsBlob(Device: PGraphicsDevice; Data: Pointer; Length: LongWord; Owner: PGraphicsFile): PKmsBlob;
procedure ReferenceKmsBlob(Blob: PKmsBlob);
procedure DereferenceKmsBlob(Device: PGraphicsDevice; Blob: PKmsBlob);
{ A blob by id, referenced; nil if none. }
function LookupKmsBlob(Device: PGraphicsDevice; Id: LongWord): PKmsBlob;
{ The owner destroys its blob (DESTROYPROPBLOB, or closing). False if
  File does not own it. }
function DestroyKmsBlob(Device: PGraphicsDevice; File_: PGraphicsFile; Id: LongWord): Boolean;

{ Framebuffers: Framebuffer filled in (sizes, format, buffers referenced
  by the caller for it), given an id; ErrorNone or an error. }
function RegisterKmsFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer): LongInt;
procedure ReferenceKmsFramebuffer(Framebuffer: PKmsFramebuffer);
procedure DereferenceKmsFramebuffer(Framebuffer: PKmsFramebuffer);
{ A framebuffer by id, referenced; nil if none (or removed). }
function LookupKmsFramebuffer(Device: PGraphicsDevice; Id: LongWord): PKmsFramebuffer;
{ Its id goes (RMFB): no new uses; planes showing it keep it. }
procedure RemoveKmsFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer);
{ What a closing file made goes (its framebuffers are taken off the
  planes by the caller first). }
procedure DiscardFileKmsObjects(Device: PGraphicsDevice; File_: PGraphicsFile);

implementation

uses
  Runtime.Atomic,
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Graphics.HandleTables,
  Graphics.BufferObjects,
  Graphics.KmsProperties;

function AllocateChunk(Bytes: QWord): Pointer;
begin
  Result := AllocateKernelMemory(Bytes);
end;

procedure FreeChunk(Block: Pointer);
begin
  FreeKernelMemory(Block);
end;

{ --- Setup ------------------------------------------------------------------- }

function AddKmsCrtc(Device: PGraphicsDevice): LongInt;
begin
  Result := Device^.Kms.Description.CrtcCount;
  if Result >= MaximumKmsCrtcs then
    Exit(-1);
  Device^.Kms.Crtcs[Result].Header.Kind := KmsObjectCrtc;
  Device^.Kms.Crtcs[Result].Index := Result;
  Device^.Kms.Crtcs[Result].Device := Device;
  Inc(Device^.Kms.Description.CrtcCount);
end;

function AddKmsPlane(Device: PGraphicsDevice; Kind: TKmsPlaneKind; PossibleCrtcs: LongWord;
  const Formats: array of LongWord; CanScale: Boolean): LongInt;
var
  Description: ^TKmsPlaneDescription;
  Index: LongInt;
begin
  Result := Device^.Kms.Description.PlaneCount;
  if Result >= MaximumKmsPlanes then
    Exit(-1);
  Description := @Device^.Kms.Description.Planes[Result];
  Description^.Kind := Kind;
  Description^.PossibleCrtcs := PossibleCrtcs;
  Description^.CanScale := CanScale;
  for Index := 0 to High(Formats) do
    if Index < MaximumPlaneFormats then
    begin
      Description^.Formats[Index] := Formats[Index];
      Inc(Description^.FormatCount);
    end;
  if Kind = KmsPlaneCursor then
  begin
    Description^.MaximumWidth := Device^.Kms.CursorWidth;
    Description^.MaximumHeight := Device^.Kms.CursorHeight;
  end;
  Device^.Kms.Planes[Result].Header.Kind := KmsObjectPlane;
  Device^.Kms.Planes[Result].Index := Result;
  Inc(Device^.Kms.Description.PlaneCount);
end;

function AddKmsEncoder(Device: PGraphicsDevice; EncoderType, PossibleCrtcs: LongWord): LongInt;
begin
  Result := Device^.Kms.EncoderCount;
  if Result >= MaximumKmsEncoders then
    Exit(-1);
  Device^.Kms.Encoders[Result].Header.Kind := KmsObjectEncoder;
  Device^.Kms.Encoders[Result].Index := Result;
  Device^.Kms.Encoders[Result].EncoderType := EncoderType;
  Device^.Kms.Encoders[Result].PossibleCrtcs := PossibleCrtcs;
  Device^.Kms.Encoders[Result].PossibleClones := LongWord(1) shl Result;
  Inc(Device^.Kms.EncoderCount);
end;

function AddKmsConnector(Device: PGraphicsDevice; ConnectorType: LongWord; Encoder: LongInt): LongInt;
var
  Index: LongInt;
  TypeId: LongWord;
begin
  Result := Device^.Kms.Description.ConnectorCount;
  if (Result >= MaximumKmsConnectors) or (Encoder < 0) or (Encoder >= Device^.Kms.EncoderCount) then
    Exit(-1);
  TypeId := 1;
  for Index := 0 to Result - 1 do
    if Device^.Kms.Connectors[Index].ConnectorType = ConnectorType then
      Inc(TypeId);
  Device^.Kms.Connectors[Result].Header.Kind := KmsObjectConnector;
  Device^.Kms.Connectors[Result].Index := Result;
  Device^.Kms.Connectors[Result].ConnectorType := ConnectorType;
  Device^.Kms.Connectors[Result].ConnectorTypeId := TypeId;
  Device^.Kms.Connectors[Result].Status := DrmConnectionUnknown;
  Device^.Kms.Connectors[Result].Subpixel := DrmSubpixelUnknown;
  Device^.Kms.Connectors[Result].EncoderIndex := Encoder;
  Device^.Kms.Description.Connectors[Result].PossibleCrtcs := Device^.Kms.Encoders[Encoder].PossibleCrtcs;
  Inc(Device^.Kms.Description.ConnectorCount);
end;

procedure SetKmsConnectorModes(Device: PGraphicsDevice; Connector: LongInt; Status: LongWord;
  const Modes: array of TDrmModeModeinfo; WidthMillimetres, HeightMillimetres: LongWord; Edid: PByte;
  EdidBytes: LongWord);
var
  Target: PKmsConnector;
  Index: LongInt;
begin
  Target := @Device^.Kms.Connectors[Connector];
  Target^.Status := Status;
  Target^.WidthMillimetres := WidthMillimetres;
  Target^.HeightMillimetres := HeightMillimetres;
  Target^.ModeCount := 0;
  for Index := 0 to High(Modes) do
    if Index < MaximumConnectorModes then
    begin
      Target^.Modes[Index] := Modes[Index];
      Inc(Target^.ModeCount);
    end;
  if EdidBytes > MaximumEdidBytes then
    EdidBytes := MaximumEdidBytes;
  if Edid = nil then
    EdidBytes := 0;
  Target^.EdidBytes := EdidBytes;
  if EdidBytes > 0 then
    CopyMemory(@Target^.Edid[0], Edid, EdidBytes);
  if Target^.EdidBlob <> nil then
  begin
    DereferenceKmsBlob(Device, Target^.EdidBlob);
    Target^.EdidBlob := nil;
  end;
  { Before FinishKmsSetup there are no ids yet: it makes the blob. }
  if (EdidBytes > 0) and (Device^.Kms.Objects.Allocate <> nil) then
    Target^.EdidBlob := CreateKmsBlob(Device, @Target^.Edid[0], EdidBytes, nil);
end;

function MakeKmsMode(Width, Height, RefreshHertz: LongWord; Preferred: Boolean): TDrmModeModeinfo;
var
  VerticalBlank: LongWord;
  Name: TNumberText;
  Used: PtrUInt;
begin
  ZeroMemory(@Result, SizeOf(Result));
  if RefreshHertz = 0 then
    RefreshHertz := 60;
  VerticalBlank := Height div 25 + 6;
  Result.Hdisplay := Width;
  Result.HsyncStart := Width + 48;
  Result.HsyncEnd := Width + 80;
  Result.Htotal := Width + 160;
  Result.Vdisplay := Height;
  Result.VsyncStart := Height + 3;
  Result.VsyncEnd := Height + 9;
  Result.Vtotal := Height + VerticalBlank;
  Result.Clock := LongWord(QWord(Result.Htotal) * Result.Vtotal * RefreshHertz div 1000);
  Result.Vrefresh := RefreshHertz;
  Result.Flags := DrmModeFlagPhsync or DrmModeFlagNvsync;
  Result.ModeType := DrmModeTypeDriver;
  if Preferred then
    Result.ModeType := Result.ModeType or DrmModeTypePreferred;
  { "1024x768" }
  CopyText(@Result.Name[0], FormatDecimal(Width, Name), DrmDisplayModeLen);
  Used := TextLength(@Result.Name[0]);
  CopyText(@Result.Name[Used], 'x', DrmDisplayModeLen - Used);
  Used := TextLength(@Result.Name[0]);
  CopyText(@Result.Name[Used], FormatDecimal(Height, Name), DrmDisplayModeLen - Used);
end;

{ --- Ids -------------------------------------------------------------------- }

function GiveId(Device: PGraphicsDevice; Item: PKmsObject): Boolean;
begin
  Item^.Id := InsertGraphicsHandle(Device^.Kms.Objects, Item);
  Result := Item^.Id <> 0;
end;

procedure TakeId(Device: PGraphicsDevice; Item: PKmsObject);
begin
  if Item^.Id <> 0 then
    RemoveGraphicsHandle(Device^.Kms.Objects, Item^.Id);
  Item^.Id := 0;
end;

function LookupAnyKmsObject(Device: PGraphicsDevice; Id: LongWord): PKmsObject;
begin
  Result := PKmsObject(LookupGraphicsHandle(Device^.Kms.Objects, Id));
end;

function LookupKmsObject(Device: PGraphicsDevice; Id: LongWord; Kind: TKmsObjectKind): PKmsObject;
begin
  Result := LookupAnyKmsObject(Device, Id);
  if (Result <> nil) and (Result^.Kind <> Kind) then
    Result := nil;
end;

function KmsObjectTypeOf(Kind: TKmsObjectKind): LongWord;
begin
  case Kind of
    KmsObjectCrtc: Result := DrmModeObjectCrtc;
    KmsObjectConnector: Result := DrmModeObjectConnector;
    KmsObjectEncoder: Result := DrmModeObjectEncoder;
    KmsObjectPlane: Result := DrmModeObjectPlane;
    KmsObjectFramebuffer: Result := DrmModeObjectFb;
    KmsObjectProperty: Result := DrmModeObjectProperty;
  else
    Result := DrmModeObjectBlob;
  end;
end;

function CrtcIndexOfId(Device: PGraphicsDevice; Id: LongWord): LongInt;
var
  Item: PKmsObject;
begin
  Item := LookupKmsObject(Device, Id, KmsObjectCrtc);
  if Item = nil then
    Exit(-1);
  Result := PKmsCrtc(Item)^.Index;
end;

{ --- Blobs -------------------------------------------------------------------- }

function CreateKmsBlob(Device: PGraphicsDevice; Data: Pointer; Length: LongWord; Owner: PGraphicsFile): PKmsBlob;
begin
  Result := PKmsBlob(AllocateZeroedKernelMemory(SizeOf(TKmsBlob) + Length));
  if Result = nil then
    Exit;
  Result^.Header.Kind := KmsObjectBlob;
  Result^.References := 1;
  Result^.Length := Length;
  Result^.Data := PByte(Result) + SizeOf(TKmsBlob);
  if (Data <> nil) and (Length > 0) then
    CopyMemory(Result^.Data, Data, Length);
  if not GiveId(Device, @Result^.Header) then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Result^.Owner := Owner;
  if Owner <> nil then
  begin
    Result^.NextOfOwner := Owner^.Blobs;
    Owner^.Blobs := Result;
  end;
end;

procedure ReferenceKmsBlob(Blob: PKmsBlob);
begin
  if Blob <> nil then
    AtomicIncrement(Blob^.References);
end;

procedure DereferenceKmsBlob(Device: PGraphicsDevice; Blob: PKmsBlob);
begin
  if (Blob = nil) or (AtomicDecrement(Blob^.References) <> 0) then
    Exit;
  TakeId(Device, @Blob^.Header);
  FreeKernelMemory(Blob);
end;

function LookupKmsBlob(Device: PGraphicsDevice; Id: LongWord): PKmsBlob;
begin
  Result := PKmsBlob(LookupKmsObject(Device, Id, KmsObjectBlob));
  ReferenceKmsBlob(Result);
end;

procedure UnlinkFromOwner(Blob: PKmsBlob);
var
  Link: ^PKmsBlob;
begin
  if Blob^.Owner = nil then
    Exit;
  Link := @Blob^.Owner^.Blobs;
  while (Link^ <> nil) and (Link^ <> Blob) do
    Link := @Link^^.NextOfOwner;
  if Link^ = Blob then
    Link^ := Blob^.NextOfOwner;
  Blob^.Owner := nil;
end;

function DestroyKmsBlob(Device: PGraphicsDevice; File_: PGraphicsFile; Id: LongWord): Boolean;
var
  Blob: PKmsBlob;
begin
  Blob := PKmsBlob(LookupKmsObject(Device, Id, KmsObjectBlob));
  Result := (Blob <> nil) and (Blob^.Owner = File_) and (File_ <> nil);
  if not Result then
    Exit;
  UnlinkFromOwner(Blob);
  { Its id goes now; a state using it keeps the record. }
  TakeId(Device, @Blob^.Header);
  DereferenceKmsBlob(Device, Blob);
end;

{ --- Framebuffers ----------------------------------------------------------------- }

function RegisterKmsFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer): LongInt;
begin
  Framebuffer^.Header.Kind := KmsObjectFramebuffer;
  Framebuffer^.References := 1;
  Framebuffer^.Device := Device;
  if not GiveId(Device, @Framebuffer^.Header) then
    Exit(ErrorOutOfMemory);
  if Framebuffer^.Owner <> nil then
  begin
    Framebuffer^.NextOfOwner := Framebuffer^.Owner^.Framebuffers;
    Framebuffer^.Owner^.Framebuffers := Framebuffer;
  end;
  Result := ErrorNone;
end;

procedure ReferenceKmsFramebuffer(Framebuffer: PKmsFramebuffer);
begin
  if Framebuffer <> nil then
    AtomicIncrement(Framebuffer^.References);
end;

procedure DereferenceKmsFramebuffer(Framebuffer: PKmsFramebuffer);
var
  Index: LongInt;
begin
  if (Framebuffer = nil) or (AtomicDecrement(Framebuffer^.References) <> 0) then
    Exit;
  for Index := 0 to MaximumFramebufferPlanes - 1 do
    DereferenceBufferObject(Framebuffer^.Buffers[Index]);
  FreeKernelMemory(Framebuffer);
end;

function LookupKmsFramebuffer(Device: PGraphicsDevice; Id: LongWord): PKmsFramebuffer;
begin
  Result := PKmsFramebuffer(LookupKmsObject(Device, Id, KmsObjectFramebuffer));
  if (Result <> nil) and Result^.Removed then
    Result := nil;
  ReferenceKmsFramebuffer(Result);
end;

procedure RemoveKmsFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer);
var
  Link: ^PKmsFramebuffer;
begin
  if Framebuffer^.Removed then
    Exit;
  Framebuffer^.Removed := True;
  if Framebuffer^.Owner <> nil then
  begin
    Link := @Framebuffer^.Owner^.Framebuffers;
    while (Link^ <> nil) and (Link^ <> Framebuffer) do
      Link := @Link^^.NextOfOwner;
    if Link^ = Framebuffer then
      Link^ := Framebuffer^.NextOfOwner;
    Framebuffer^.Owner := nil;
  end;
  TakeId(Device, @Framebuffer^.Header);
  DereferenceKmsFramebuffer(Framebuffer);
end;

procedure DiscardFileKmsObjects(Device: PGraphicsDevice; File_: PGraphicsFile);
var
  Blob: PKmsBlob;
begin
  while File_^.Framebuffers <> nil do
    RemoveKmsFramebuffer(Device, File_^.Framebuffers);
  while File_^.Blobs <> nil do
  begin
    Blob := File_^.Blobs;
    DestroyKmsBlob(Device, File_, Blob^.Header.Id);
  end;
end;

{ --- Finishing -------------------------------------------------------------------- }

{ The IN_FORMATS blob of a plane: its formats, all with the linear
  modifier. }
function MakeFormatsBlob(Device: PGraphicsDevice; Plane: LongInt): PKmsBlob;
var
  Description: ^TKmsPlaneDescription;
  Bytes: LongWord;
  Data: PByte;
  Header: ^TDrmFormatModifierBlob;
  Modifier: ^TDrmFormatModifier;
begin
  Description := @Device^.Kms.Description.Planes[Plane];
  Bytes := SizeOf(TDrmFormatModifierBlob) + LongWord(Description^.FormatCount) * 4 + SizeOf(TDrmFormatModifier);
  Bytes := (Bytes + 7) and not LongWord(7);
  Data := AllocateZeroedKernelMemory(Bytes);
  if Data = nil then
    Exit(nil);
  Header := Pointer(Data);
  Header^.Version := FormatBlobCurrent;
  Header^.CountFormats := Description^.FormatCount;
  Header^.FormatsOffset := SizeOf(TDrmFormatModifierBlob);
  Header^.CountModifiers := 1;
  Header^.ModifiersOffset := (SizeOf(TDrmFormatModifierBlob) + LongWord(Description^.FormatCount) * 4 + 7) and
    not LongWord(7);
  CopyMemory(Data + Header^.FormatsOffset, @Description^.Formats[0], LongWord(Description^.FormatCount) * 4);
  Modifier := Pointer(Data + Header^.ModifiersOffset);
  Modifier^.Formats := (QWord(1) shl Description^.FormatCount) - 1;
  Modifier^.Modifier := DrmFormatModLinear;
  Result := CreateKmsBlob(Device, Data, Bytes, nil);
  FreeKernelMemory(Data);
end;

function FinishKmsSetup(Device: PGraphicsDevice): LongInt;
var
  Index: LongInt;
begin
  InitializeHandleTable(Device^.Kms.Objects, @AllocateChunk, @FreeChunk);
  InitializeKmsState(Device^.Kms.State);
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
    if not GiveId(Device, @Device^.Kms.Crtcs[Index].Header) then
      Exit(ErrorOutOfMemory);
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if not GiveId(Device, @Device^.Kms.Planes[Index].Header) then
      Exit(ErrorOutOfMemory);
  for Index := 0 to Device^.Kms.EncoderCount - 1 do
    if not GiveId(Device, @Device^.Kms.Encoders[Index].Header) then
      Exit(ErrorOutOfMemory);
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    if not GiveId(Device, @Device^.Kms.Connectors[Index].Header) then
      Exit(ErrorOutOfMemory);
  Result := CreateStandardProperties(Device);
  if Result <> ErrorNone then
    Exit;
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
  begin
    Device^.Kms.Planes[Index].FormatsBlob := MakeFormatsBlob(Device, Index);
    if Device^.Kms.Planes[Index].FormatsBlob = nil then
      Exit(ErrorOutOfMemory);
  end;
  { EDIDs given before the id space existed. }
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    if (Device^.Kms.Connectors[Index].EdidBytes > 0) and (Device^.Kms.Connectors[Index].EdidBlob = nil) then
      Device^.Kms.Connectors[Index].EdidBlob := CreateKmsBlob(Device, @Device^.Kms.Connectors[Index].Edid[0],
        Device^.Kms.Connectors[Index].EdidBytes, nil);
  Result := ErrorNone;
end;

procedure DiscardKmsObjects(Device: PGraphicsDevice);
begin
  if Device^.Kms.Objects.Allocate <> nil then
    EmptyHandleTable(Device^.Kms.Objects, nil, nil);
end;

end.
