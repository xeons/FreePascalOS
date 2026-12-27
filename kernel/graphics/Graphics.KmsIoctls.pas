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
  The modesetting ioctls that read the KMS objects or make framebuffers
  and blobs (docs/Graphics.md, "KMS"), as Linux's: GETRESOURCES,
  GETCONNECTOR, GETENCODER, GETCRTC, GETPLANERESOURCES, GETPLANE,
  GETPROPERTY, GETPROPBLOB, OBJ_GETPROPERTIES, CREATEPROPBLOB,
  DESTROYPROPBLOB, ADDFB, ADDFB2, GETFB, GETFB2, RMFB, CLOSEFB, DIRTYFB
  and the dumb buffers. The ones that change the state are in
  Graphics.KmsCommitIoctls.

  Arrays follow Linux's rule: the program says how many it has room for
  (a count and an address); the kernel copies them when they fit and
  always says how many there are, so a program asks twice.
}
unit Graphics.KmsIoctls;

{$mode objfpc}
{$pointermath on}

interface

uses
  Graphics.Types;

function KmsIoctlTable: PGraphicsIoctl;
function KmsIoctlCount: LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Io.Requester,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.KmsProperties,
  Graphics.KmsCommitIoctls,
  Graphics.BufferObjects;

const
  KmsFlags = IoctlModeset or IoctlLocked;
  MaximumBlobBytes = 65536;

{ Copies Count LongWords if the program has room (Room), and gives the
  count back in Room. }
function GiveIds(Ids: PLongWord; Count: LongWord; Address: QWord; var Room: LongWord): LongInt;
begin
  Result := ErrorNone;
  if (Room >= Count) and (Count > 0) and (Address <> 0) then
    Result := CopyToRequester(Address, Ids, QWord(Count) * SizeOf(LongWord));
  Room := Count;
end;

function HandleGetResources(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Resources: ^TDrmModeCardRes;
  Ids: array[0..63] of LongWord;
  Count: LongWord;
  Index: LongInt;
  Framebuffer: PKmsFramebuffer;
begin
  Resources := Data;
  Count := 0;
  Framebuffer := File_^.Framebuffers;
  while (Framebuffer <> nil) and (Count < Length(Ids)) do
  begin
    Ids[Count] := Framebuffer^.Header.Id;
    Inc(Count);
    Framebuffer := Framebuffer^.NextOfOwner;
  end;
  Result := GiveIds(@Ids[0], Count, Resources^.FbIdPtr, Resources^.CountFbs);
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
    Ids[Index] := Device^.Kms.Crtcs[Index].Header.Id;
  if Result = ErrorNone then
    Result := GiveIds(@Ids[0], Device^.Kms.Description.CrtcCount, Resources^.CrtcIdPtr, Resources^.CountCrtcs);
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    Ids[Index] := Device^.Kms.Connectors[Index].Header.Id;
  if Result = ErrorNone then
    Result := GiveIds(@Ids[0], Device^.Kms.Description.ConnectorCount, Resources^.ConnectorIdPtr,
      Resources^.CountConnectors);
  for Index := 0 to Device^.Kms.EncoderCount - 1 do
    Ids[Index] := Device^.Kms.Encoders[Index].Header.Id;
  if Result = ErrorNone then
    Result := GiveIds(@Ids[0], Device^.Kms.EncoderCount, Resources^.EncoderIdPtr, Resources^.CountEncoders);
  Resources^.MinWidth := Device^.Kms.MinimumWidth;
  Resources^.MaxWidth := Device^.Kms.MaximumWidth;
  Resources^.MinHeight := Device^.Kms.MinimumHeight;
  Resources^.MaxHeight := Device^.Kms.MaximumHeight;
end;

function IsAtomicClient(File_: PGraphicsFile): Boolean;
begin
  Result := (File_^.ClientCaps and ClientCapAtomic) <> 0;
end;

{ An object's properties and values into a program's two arrays. }
function GiveProperties(Device: PGraphicsDevice; File_: PGraphicsFile; Item: PKmsObject; PropsAddress,
  ValuesAddress: QWord; var Room: LongWord): LongInt;
var
  List: TKmsPropertyList;
  Ids: array[0..MaximumObjectProperties - 1] of LongWord;
  Values: array[0..MaximumObjectProperties - 1] of QWord;
  Index: LongInt;
begin
  ListObjectProperties(Device, Item, IsAtomicClient(File_), List);
  Result := ErrorNone;
  if (Room >= LongWord(List.Count)) and (List.Count > 0) then
  begin
    for Index := 0 to List.Count - 1 do
    begin
      Ids[Index] := List.Properties[Index]^.Header.Id;
      Values[Index] := GetPropertyValue(Device, Device^.Kms.State, Item, List.Properties[Index]);
    end;
    Result := CopyToRequester(PropsAddress, @Ids[0], QWord(List.Count) * SizeOf(LongWord));
    if Result = ErrorNone then
      Result := CopyToRequester(ValuesAddress, @Values[0], QWord(List.Count) * SizeOf(QWord));
  end;
  Room := List.Count;
end;

function HandleGetConnector(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeGetConnector;
  Connector: PKmsConnector;
  EncoderId: LongWord;
  Crtc: LongInt;
begin
  Request := Data;
  Connector := PKmsConnector(LookupKmsObject(Device, Request^.ConnectorId, KmsObjectConnector));
  if Connector = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  if (Request^.CountModes >= LongWord(Connector^.ModeCount)) and (Connector^.ModeCount > 0) then
    Result := CopyToRequester(Request^.ModesPtr, @Connector^.Modes[0],
      QWord(Connector^.ModeCount) * SizeOf(TDrmModeModeinfo));
  Request^.CountModes := Connector^.ModeCount;
  EncoderId := Device^.Kms.Encoders[Connector^.EncoderIndex].Header.Id;
  if Result = ErrorNone then
    Result := GiveIds(@EncoderId, 1, Request^.EncodersPtr, Request^.CountEncoders);
  if Result = ErrorNone then
    Result := GiveProperties(Device, File_, @Connector^.Header, Request^.PropsPtr, Request^.PropValuesPtr,
      Request^.CountProps);
  Crtc := Device^.Kms.State.Connectors[Connector^.Index].Crtc;
  if Crtc = NoKmsCrtc then
    Request^.EncoderId := 0
  else
    Request^.EncoderId := EncoderId;
  Request^.ConnectorType := Connector^.ConnectorType;
  Request^.ConnectorTypeId := Connector^.ConnectorTypeId;
  Request^.Connection := Connector^.Status;
  Request^.MmWidth := Connector^.WidthMillimetres;
  Request^.MmHeight := Connector^.HeightMillimetres;
  Request^.Subpixel := Connector^.Subpixel;
end;

function HandleGetEncoder(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeGetEncoder;
  Encoder: PKmsEncoder;
  Index: LongInt;
  Crtc: LongInt;
begin
  Request := Data;
  Encoder := PKmsEncoder(LookupKmsObject(Device, Request^.EncoderId, KmsObjectEncoder));
  if Encoder = nil then
    Exit(ErrorNotFound);
  Request^.EncoderType := Encoder^.EncoderType;
  Request^.PossibleCrtcs := Encoder^.PossibleCrtcs;
  Request^.PossibleClones := Encoder^.PossibleClones;
  Request^.CrtcId := 0;
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
  begin
    Crtc := Device^.Kms.State.Connectors[Index].Crtc;
    if (Device^.Kms.Connectors[Index].EncoderIndex = Encoder^.Index) and (Crtc <> NoKmsCrtc) then
      Request^.CrtcId := Device^.Kms.Crtcs[Crtc].Header.Id;
  end;
  Result := ErrorNone;
end;

{ The primary plane of a CRTC (-1: none). }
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

function HandleGetCrtc(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeCrtc;
  Crtc: LongInt;
  Plane: LongInt;
begin
  Request := Data;
  Crtc := CrtcIndexOfId(Device, Request^.CrtcId);
  if Crtc < 0 then
    Exit(ErrorNotFound);
  Request^.FbId := 0;
  Request^.X := 0;
  Request^.Y := 0;
  Plane := PrimaryPlaneOf(Device, Crtc);
  if (Plane >= 0) and (Device^.Kms.State.Planes[Plane].Crtc = Crtc) then
  begin
    Request^.FbId := Device^.Kms.State.Planes[Plane].Framebuffer.Id;
    Request^.X := Device^.Kms.State.Planes[Plane].SourceX shr 16;
    Request^.Y := Device^.Kms.State.Planes[Plane].SourceY shr 16;
  end;
  Request^.GammaSize := Device^.Kms.Crtcs[Crtc].GammaSize;
  Request^.ModeValid := Ord(Device^.Kms.State.Crtcs[Crtc].Enable);
  if Device^.Kms.State.Crtcs[Crtc].Enable then
    Request^.Mode := Device^.Kms.State.Crtcs[Crtc].Mode
  else
    ZeroMemory(@Request^.Mode, SizeOf(Request^.Mode));
  Result := ErrorNone;
end;

function HandleGetPlaneResources(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeGetPlaneRes;
  Ids: array[0..MaximumKmsPlanes - 1] of LongWord;
  Count: LongWord;
  Index: LongInt;
begin
  Request := Data;
  Count := 0;
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if ((File_^.ClientCaps and ClientCapUniversalPlanes) <> 0) or
       (Device^.Kms.Description.Planes[Index].Kind = KmsPlaneOverlay) then
    begin
      Ids[Count] := Device^.Kms.Planes[Index].Header.Id;
      Inc(Count);
    end;
  Result := GiveIds(@Ids[0], Count, Request^.PlaneIdPtr, Request^.CountPlanes);
end;

function HandleGetPlane(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeGetPlane;
  Plane: PKmsPlane;
  Description: ^TKmsPlaneDescription;
  Crtc: LongInt;
begin
  Request := Data;
  Plane := PKmsPlane(LookupKmsObject(Device, Request^.PlaneId, KmsObjectPlane));
  if Plane = nil then
    Exit(ErrorNotFound);
  Description := @Device^.Kms.Description.Planes[Plane^.Index];
  Crtc := Device^.Kms.State.Planes[Plane^.Index].Crtc;
  if Crtc = NoKmsCrtc then
    Request^.CrtcId := 0
  else
    Request^.CrtcId := Device^.Kms.Crtcs[Crtc].Header.Id;
  Request^.FbId := Device^.Kms.State.Planes[Plane^.Index].Framebuffer.Id;
  Request^.PossibleCrtcs := Description^.PossibleCrtcs;
  Request^.GammaSize := 0;
  Result := GiveIds(@Description^.Formats[0], Description^.FormatCount, Request^.FormatTypePtr,
    Request^.CountFormatTypes);
end;

function HandleGetProperty(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeGetProperty;
  Property_: PKmsProperty;
  Values: array[0..MaximumPropertyEnums - 1] of QWord;
  Enums: array[0..MaximumPropertyEnums - 1] of TDrmModePropertyEnum;
  ValueCount: LongWord;
  EnumCount: LongWord;
  Index: LongInt;
begin
  Request := Data;
  Property_ := PKmsProperty(LookupKmsObject(Device, Request^.PropId, KmsObjectProperty));
  if Property_ = nil then
    Exit(ErrorNotFound);
  CopyText(@Request^.Name[0], @Property_^.Name[0], DrmPropNameLen);
  Request^.Flags := Property_^.Flags;
  ValueCount := 0;
  EnumCount := 0;
  if ((Property_^.Flags and DrmModePropRange) <> 0) or
     ((Property_^.Flags and DrmModePropExtendedType) = DrmModePropSignedRange) then
  begin
    Values[0] := QWord(Property_^.Minimum);
    Values[1] := QWord(Property_^.Maximum);
    ValueCount := 2;
  end
  else if (Property_^.Flags and DrmModePropExtendedType) = DrmModePropObject then
  begin
    Values[0] := Property_^.ObjectType;
    ValueCount := 1;
  end
  else if (Property_^.Flags and (DrmModePropEnum or DrmModePropBitmask)) <> 0 then
  begin
    for Index := 0 to Property_^.EnumCount - 1 do
    begin
      Values[Index] := Property_^.Enums[Index].Value;
      Enums[Index].Value := Property_^.Enums[Index].Value;
      CopyMemory(@Enums[Index].Name[0], @Property_^.Enums[Index].Name[0], DrmPropNameLen);
    end;
    ValueCount := Property_^.EnumCount;
    EnumCount := Property_^.EnumCount;
  end;
  Result := ErrorNone;
  if (Request^.CountValues >= ValueCount) and (ValueCount > 0) then
    Result := CopyToRequester(Request^.ValuesPtr, @Values[0], QWord(ValueCount) * SizeOf(QWord));
  Request^.CountValues := ValueCount;
  if (Result = ErrorNone) and (Request^.CountEnumBlobs >= EnumCount) and (EnumCount > 0) then
    Result := CopyToRequester(Request^.EnumBlobPtr, @Enums[0], QWord(EnumCount) * SizeOf(TDrmModePropertyEnum));
  Request^.CountEnumBlobs := EnumCount;
end;

function HandleGetPropertyBlob(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeGetBlob;
  Blob: PKmsBlob;
begin
  Request := Data;
  Blob := LookupKmsBlob(Device, Request^.BlobId);
  if Blob = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  if (Request^.Length >= Blob^.Length) and (Request^.Data <> 0) then
    Result := CopyToRequester(Request^.Data, Blob^.Data, Blob^.Length);
  Request^.Length := Blob^.Length;
  DereferenceKmsBlob(Device, Blob);
end;

function HandleObjectGetProperties(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeObjGetProperties;
  Item: PKmsObject;
begin
  Request := Data;
  Item := LookupAnyKmsObject(Device, Request^.ObjId);
  if (Item = nil) or ((Request^.ObjType <> DrmModeObjectAny) and (KmsObjectTypeOf(Item^.Kind) <> Request^.ObjType)) then
    Exit(ErrorNotFound);
  Result := GiveProperties(Device, File_, Item, Request^.PropsPtr, Request^.PropValuesPtr, Request^.CountProps);
end;

function HandleCreatePropertyBlob(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeCreateBlob;
  Bytes: PByte;
  Blob: PKmsBlob;
begin
  Request := Data;
  if (Request^.Length = 0) or (Request^.Length > MaximumBlobBytes) then
    Exit(ErrorInvalidArgument);
  Bytes := AllocateKernelMemory(Request^.Length);
  if Bytes = nil then
    Exit(ErrorOutOfMemory);
  Result := CopyFromRequester(Bytes, Request^.Data, Request^.Length);
  if Result = ErrorNone then
  begin
    Blob := CreateKmsBlob(Device, Bytes, Request^.Length, File_);
    if Blob = nil then
      Result := ErrorOutOfMemory
    else
      Request^.BlobId := Blob^.Header.Id;
  end;
  FreeKernelMemory(Bytes);
end;

function HandleDestroyPropertyBlob(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  if DestroyKmsBlob(Device, File_, PLongWord(Data)^) then
    Result := ErrorNone
  else
    Result := ErrorInvalidArgument;
end;

{ --- Framebuffers --------------------------------------------------------------- }

{ Bytes per pixel of the formats framebuffers may have (0: not one). }
function FormatBytesPerPixel(PixelFormat: LongWord): LongWord;
begin
  case PixelFormat of
    DrmFormatXrgb8888, DrmFormatArgb8888, DrmFormatXbgr8888, DrmFormatAbgr8888: Result := 4;
    DrmFormatRgb565: Result := 2;
  else
    Result := 0;
  end;
end;

function AddFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; var Command: TDrmModeFbCmd2): LongInt;
var
  Framebuffer: PKmsFramebuffer;
  Buffer: PGraphicsBufferObject;
  BytesPerPixel: LongWord;
begin
  BytesPerPixel := FormatBytesPerPixel(Command.PixelFormat);
  if (BytesPerPixel = 0) or (Command.Width = 0) or (Command.Height = 0) or
     (Command.Width > Device^.Kms.MaximumWidth) or (Command.Height > Device^.Kms.MaximumHeight) then
    Exit(ErrorInvalidArgument);
  if ((Command.Flags and not LongWord(DrmModeFbModifiers)) <> 0) or
     (((Command.Flags and DrmModeFbModifiers) <> 0) and (Command.Modifier[0] <> DrmFormatModLinear)) then
    Exit(ErrorInvalidArgument);
  if Command.Pitches[0] < Command.Width * BytesPerPixel then
    Exit(ErrorInvalidArgument);
  Buffer := LookupBufferHandle(File_, Command.Handles[0]);
  if Buffer = nil then
    Exit(ErrorNotFound);
  if QWord(Command.Offsets[0]) + QWord(Command.Pitches[0]) * Command.Height > Buffer^.Size then
  begin
    DereferenceBufferObject(Buffer);
    Exit(ErrorInvalidArgument);
  end;
  Framebuffer := AllocateZeroedKernelMemory(SizeOf(TKmsFramebuffer));
  if Framebuffer = nil then
  begin
    DereferenceBufferObject(Buffer);
    Exit(ErrorOutOfMemory);
  end;
  Framebuffer^.Width := Command.Width;
  Framebuffer^.Height := Command.Height;
  Framebuffer^.PixelFormat := Command.PixelFormat;
  Framebuffer^.Flags := Command.Flags;
  Framebuffer^.Buffers[0] := Buffer;
  Framebuffer^.Pitches[0] := Command.Pitches[0];
  Framebuffer^.Offsets[0] := Command.Offsets[0];
  Framebuffer^.Modifier := DrmFormatModLinear;
  Framebuffer^.Owner := File_;
  Result := RegisterKmsFramebuffer(Device, Framebuffer);
  if Result <> ErrorNone then
  begin
    DereferenceBufferObject(Buffer);
    FreeKernelMemory(Framebuffer);
    Exit;
  end;
  Command.FbId := Framebuffer^.Header.Id;
end;

function HandleAddFramebuffer2(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  Result := AddFramebuffer(Device, File_, TDrmModeFbCmd2(Data^));
end;

function HandleAddFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Legacy: ^TDrmModeFbCmd;
  Command: TDrmModeFbCmd2;
begin
  Legacy := Data;
  ZeroMemory(@Command, SizeOf(Command));
  if (Legacy^.Bpp = 32) and (Legacy^.Depth = 24) then
    Command.PixelFormat := DrmFormatXrgb8888
  else if (Legacy^.Bpp = 32) and (Legacy^.Depth = 32) then
    Command.PixelFormat := DrmFormatArgb8888
  else if (Legacy^.Bpp = 16) and (Legacy^.Depth = 16) then
    Command.PixelFormat := DrmFormatRgb565
  else
    Exit(ErrorInvalidArgument);
  Command.Width := Legacy^.Width;
  Command.Height := Legacy^.Height;
  Command.Handles[0] := Legacy^.Handle;
  Command.Pitches[0] := Legacy^.Pitch;
  Result := AddFramebuffer(Device, File_, Command);
  Legacy^.FbId := Command.FbId;
end;

function OwnedFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Id: LongWord): PKmsFramebuffer;
begin
  Result := PKmsFramebuffer(LookupKmsObject(Device, Id, KmsObjectFramebuffer));
  if (Result <> nil) and ((Result^.Owner <> File_) or Result^.Removed) then
    Result := nil;
end;

function HandleRemoveFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Framebuffer: PKmsFramebuffer;
begin
  Framebuffer := OwnedFramebuffer(Device, File_, PLongWord(Data)^);
  if Framebuffer = nil then
    Exit(ErrorNotFound);
  { The planes showing it are turned off first, as Linux does. }
  TurnOffFramebuffer(Device, File_, Framebuffer);
  RemoveKmsFramebuffer(Device, Framebuffer);
  Result := ErrorNone;
end;

function HandleCloseFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Framebuffer: PKmsFramebuffer;
begin
  Framebuffer := OwnedFramebuffer(Device, File_, TDrmModeClosefb(Data^).FbId);
  if Framebuffer = nil then
    Exit(ErrorNotFound);
  RemoveKmsFramebuffer(Device, Framebuffer);
  Result := ErrorNone;
end;

function HandleGetFramebuffer2(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Command: ^TDrmModeFbCmd2;
  Framebuffer: PKmsFramebuffer;
begin
  Command := Data;
  Framebuffer := LookupKmsFramebuffer(Device, Command^.FbId);
  if Framebuffer = nil then
    Exit(ErrorNotFound);
  Command^.Width := Framebuffer^.Width;
  Command^.Height := Framebuffer^.Height;
  Command^.PixelFormat := Framebuffer^.PixelFormat;
  Command^.Flags := Framebuffer^.Flags;
  Command^.Pitches[0] := Framebuffer^.Pitches[0];
  Command^.Offsets[0] := Framebuffer^.Offsets[0];
  Command^.Modifier[0] := Framebuffer^.Modifier;
  { Its buffer for the master only, as Linux gives it. }
  Command^.Handles[0] := 0;
  if File_^.IsMaster and (Framebuffer^.Buffers[0] <> nil) then
    Command^.Handles[0] := CreateBufferHandle(File_, Framebuffer^.Buffers[0]);
  DereferenceKmsFramebuffer(Framebuffer);
  Result := ErrorNone;
end;

function HandleGetFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Legacy: ^TDrmModeFbCmd;
  Command: TDrmModeFbCmd2;
begin
  Legacy := Data;
  ZeroMemory(@Command, SizeOf(Command));
  Command.FbId := Legacy^.FbId;
  Result := HandleGetFramebuffer2(Device, File_, @Command);
  if Result <> ErrorNone then
    Exit;
  Legacy^.Width := Command.Width;
  Legacy^.Height := Command.Height;
  Legacy^.Pitch := Command.Pitches[0];
  Legacy^.Bpp := FormatBytesPerPixel(Command.PixelFormat) * 8;
  Legacy^.Depth := 24;
  if Command.PixelFormat = DrmFormatArgb8888 then
    Legacy^.Depth := 32
  else if Command.PixelFormat = DrmFormatRgb565 then
    Legacy^.Depth := 16;
  Legacy^.Handle := Command.Handles[0];
end;

function HandleDirtyFramebuffer(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Command: ^TDrmModeFbDirtyCmd;
  Framebuffer: PKmsFramebuffer;
  Clips: PDrmModeRect;
begin
  Command := Data;
  if Command^.NumClips > DrmModeFbDirtyMaxClips then
    Exit(ErrorInvalidArgument);
  Framebuffer := LookupKmsFramebuffer(Device, Command^.FbId);
  if Framebuffer = nil then
    Exit(ErrorNotFound);
  Clips := nil;
  Result := ErrorNone;
  if Command^.NumClips > 0 then
  begin
    Clips := AllocateKernelMemory(QWord(Command^.NumClips) * SizeOf(TDrmModeRect));
    if Clips = nil then
      Result := ErrorOutOfMemory
    else
      Result := CopyFromRequester(Clips, Command^.ClipsPtr, QWord(Command^.NumClips) * SizeOf(TDrmModeRect));
  end;
  if (Result = ErrorNone) and Assigned(Device^.Operations^.DirtyFramebuffer) then
    Result := Device^.Operations^.DirtyFramebuffer(Device, Framebuffer, Clips, Command^.NumClips);
  if Clips <> nil then
    FreeKernelMemory(Clips);
  DereferenceKmsFramebuffer(Framebuffer);
end;

{ --- Dumb buffers -------------------------------------------------------------------- }

function HandleCreateDumb(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeCreateDumb;
  Buffer: PGraphicsBufferObject;
  Pitch: QWord;
  Alignment: QWord;
begin
  Request := Data;
  if (Request^.Width = 0) or (Request^.Height = 0) or (Request^.Flags <> 0) or
     not ((Request^.Bpp = 8) or (Request^.Bpp = 16) or (Request^.Bpp = 24) or (Request^.Bpp = 32)) or
     (Request^.Width > 16384) or (Request^.Height > 16384) then
    Exit(ErrorInvalidArgument);
  { Lines aligned as the device wants (64 bytes unless it says). }
  Alignment := Device^.Kms.DumbPitchAlignment;
  if Alignment = 0 then
    Alignment := 64;
  Pitch := (QWord(Request^.Width) * ((Request^.Bpp + 7) div 8) + Alignment - 1) div Alignment * Alignment;
  if Device^.Kms.ScanoutInDeviceMemory then
    Result := CreateBufferObject(Device, Pitch * Request^.Height, BufferDumb or BufferDeviceMemory, Buffer)
  else if Device^.Kms.ScanoutContiguous then
    Result := CreateBufferObject(Device, Pitch * Request^.Height, BufferDumb or BufferContiguous, Buffer)
  else
    Result := CreateBufferObject(Device, Pitch * Request^.Height, BufferDumb, Buffer);
  if Result <> ErrorNone then
    Exit;
  Buffer^.Pitch := LongWord(Pitch);
  Buffer^.Width := Request^.Width;
  Buffer^.Height := Request^.Height;
  Request^.Handle := CreateBufferHandle(File_, Buffer);
  Request^.Pitch := LongWord(Pitch);
  Request^.Size := Buffer^.Size;
  DereferenceBufferObject(Buffer);
  if Request^.Handle = 0 then
    Exit(ErrorOutOfMemory);
end;

function HandleMapDumb(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmModeMapDumb;
  Buffer: PGraphicsBufferObject;
begin
  Request := Data;
  Buffer := LookupBufferHandle(File_, Request^.Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Request^.Offset := BufferMapOffset(Buffer);
  DereferenceBufferObject(Buffer);
  if Request^.Offset = 0 then
    Exit(ErrorOutOfMemory);
  Result := ErrorNone;
end;

function HandleDestroyDumb(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  if CloseBufferHandle(File_, PLongWord(Data)^) then
    Result := ErrorNone
  else
    Result := ErrorInvalidArgument;
end;

const
  Table: array[0..20] of TGraphicsIoctl = (
    (Code: DrmIoctlModeGetResources; Handler: @HandleGetResources; Flags: KmsFlags),
    (Code: DrmIoctlModeGetConnector; Handler: @HandleGetConnector; Flags: KmsFlags),
    (Code: DrmIoctlModeGetEncoder; Handler: @HandleGetEncoder; Flags: KmsFlags),
    (Code: DrmIoctlModeGetCrtc; Handler: @HandleGetCrtc; Flags: KmsFlags),
    (Code: DrmIoctlModeGetPlaneResources; Handler: @HandleGetPlaneResources; Flags: KmsFlags),
    (Code: DrmIoctlModeGetPlane; Handler: @HandleGetPlane; Flags: KmsFlags),
    (Code: DrmIoctlModeGetProperty; Handler: @HandleGetProperty; Flags: KmsFlags),
    (Code: DrmIoctlModeGetPropertyBlob; Handler: @HandleGetPropertyBlob; Flags: KmsFlags),
    (Code: DrmIoctlModeObjectGetProperties; Handler: @HandleObjectGetProperties; Flags: KmsFlags),
    (Code: DrmIoctlModeCreatePropertyBlob; Handler: @HandleCreatePropertyBlob; Flags: KmsFlags),
    (Code: DrmIoctlModeDestroyPropertyBlob; Handler: @HandleDestroyPropertyBlob; Flags: KmsFlags),
    (Code: DrmIoctlModeAddFramebuffer; Handler: @HandleAddFramebuffer; Flags: KmsFlags),
    (Code: DrmIoctlModeAddFramebuffer2; Handler: @HandleAddFramebuffer2; Flags: KmsFlags),
    (Code: DrmIoctlModeGetFramebuffer; Handler: @HandleGetFramebuffer; Flags: KmsFlags),
    (Code: DrmIoctlModeGetFramebuffer2; Handler: @HandleGetFramebuffer2; Flags: KmsFlags),
    (Code: DrmIoctlModeRemoveFramebuffer; Handler: @HandleRemoveFramebuffer; Flags: KmsFlags),
    (Code: DrmIoctlModeCloseFramebuffer; Handler: @HandleCloseFramebuffer; Flags: KmsFlags),
    (Code: DrmIoctlModeDirtyFramebuffer; Handler: @HandleDirtyFramebuffer; Flags: KmsFlags),
    (Code: DrmIoctlModeCreateDumb; Handler: @HandleCreateDumb; Flags: IoctlModeset),
    (Code: DrmIoctlModeMapDumb; Handler: @HandleMapDumb; Flags: IoctlModeset),
    (Code: DrmIoctlModeDestroyDumb; Handler: @HandleDestroyDumb; Flags: IoctlModeset));

function KmsIoctlTable: PGraphicsIoctl;
begin
  Result := @Table[0];
end;

function KmsIoctlCount: LongInt;
begin
  Result := Length(Table);
end;

end.
