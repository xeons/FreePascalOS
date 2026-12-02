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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Modesetting for Pascal programs (docs/Graphics.md, "KMS"): the KMS
  objects of a card read into records with dynamic arrays (each ioctl
  asked twice, as Linux's interface wants: how many, then the arrays),
  property ids found by name, framebuffers and blobs, atomic commits
  built up a property at a time, and the events read from the card (flip
  completions). What libdrm's xf86drmMode does for C programs.

  Every routine returns ErrorNone or an Abi error code.
}
unit Sys.Kms;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Sys.Graphics;

type
  TIdArray = array of LongWord;

  TKmsResources = record
    Framebuffers: TIdArray;
    Crtcs: TIdArray;
    Connectors: TIdArray;
    Encoders: TIdArray;
    MinimumWidth: LongWord;
    MaximumWidth: LongWord;
    MinimumHeight: LongWord;
    MaximumHeight: LongWord;
  end;

  TKmsConnector = record
    Id: LongWord;
    ConnectorType: LongWord;
    ConnectorTypeId: LongWord;
    Connection: LongWord;
    EncoderId: LongWord;
    WidthMillimetres: LongWord;
    HeightMillimetres: LongWord;
    Modes: array of TDrmModeModeinfo;
    Encoders: TIdArray;
  end;

  TKmsPlane = record
    Id: LongWord;
    CrtcId: LongWord;
    FramebufferId: LongWord;
    PossibleCrtcs: LongWord;
    Formats: TIdArray;
  end;

  TKmsPropertyEnum = record
    Value: QWord;
    Name: string;
  end;

  TKmsProperty = record
    Id: LongWord;
    Name: string;
    Flags: LongWord;
    Values: array of QWord;
    Enums: array of TKmsPropertyEnum;
  end;

  TKmsObjectProperties = record
    Ids: TIdArray;
    Values: array of QWord;
  end;

  { An atomic commit being built: objects, each with its properties. }
  TKmsAtomicRequest = record
    Objects: TIdArray;
    Counts: TIdArray;
    Properties: TIdArray;
    Values: array of QWord;
  end;

  { An event read from a card. }
  TKmsEvent = record
    EventType: LongWord;
    UserData: QWord;
    Sequence: LongWord;
    CrtcId: LongWord;
    TimeNanoseconds: QWord;
  end;
  TKmsEvents = array of TKmsEvent;

function GetKmsResources(const Card: TGraphicsCard; out Resources: TKmsResources): LongInt;
function GetKmsConnector(const Card: TGraphicsCard; Id: LongWord; out Connector: TKmsConnector): LongInt;
function GetKmsEncoder(const Card: TGraphicsCard; Id: LongWord; out Encoder: TDrmModeGetEncoder): LongInt;
function GetKmsCrtc(const Card: TGraphicsCard; Id: LongWord; out Crtc: TDrmModeCrtc): LongInt;
function GetKmsPlanes(const Card: TGraphicsCard; out Planes: TIdArray): LongInt;
function GetKmsPlane(const Card: TGraphicsCard; Id: LongWord; out Plane: TKmsPlane): LongInt;
function GetKmsProperty(const Card: TGraphicsCard; Id: LongWord; out Property_: TKmsProperty): LongInt;
function GetKmsObjectProperties(const Card: TGraphicsCard; ObjectId, ObjectType: LongWord;
  out Properties: TKmsObjectProperties): LongInt;
{ The id of an object's property called Name (0: none), and its value. }
function FindKmsProperty(const Card: TGraphicsCard; ObjectId, ObjectType: LongWord; const Name: string;
  out Value: QWord): LongWord;
{ A plane's type (DrmPlaneType*); -1 if it cannot be read. }
function KmsPlaneType(const Card: TGraphicsCard; PlaneId: LongWord): LongInt;

function AddKmsFramebuffer(const Card: TGraphicsCard; Width, Height, PixelFormat, Handle, Pitch: LongWord;
  out FramebufferId: LongWord): LongInt;
function RemoveKmsFramebuffer(const Card: TGraphicsCard; FramebufferId: LongWord): LongInt;
function CreateKmsBlob(const Card: TGraphicsCard; Data: Pointer; Length: LongWord; out BlobId: LongWord): LongInt;
function DestroyKmsBlob(const Card: TGraphicsCard; BlobId: LongWord): LongInt;
{ Damage on a framebuffer (DIRTYFB). }
function DirtyKmsFramebuffer(const Card: TGraphicsCard; FramebufferId: LongWord;
  const Clips: array of TDrmModeRect): LongInt;

procedure BeginKmsAtomic(out Request: TKmsAtomicRequest);
procedure AddKmsAtomicProperty(var Request: TKmsAtomicRequest; ObjectId, PropertyId: LongWord; Value: QWord);
function CommitKmsAtomic(const Card: TGraphicsCard; const Request: TKmsAtomicRequest; Flags: LongWord;
  UserData: QWord): LongInt;
function PageFlipKms(const Card: TGraphicsCard; CrtcId, FramebufferId, Flags: LongWord; UserData: QWord): LongInt;

{ Reads the events waiting (blocking until one comes unless the card
  says none waits: wait on the card's handle first). }
function ReadKmsEvents(const Card: TGraphicsCard; out Events: TKmsEvents): LongInt;

implementation

uses
  Sys.Kernel,
  Sys.Errors;

function GetKmsResources(const Card: TGraphicsCard; out Resources: TKmsResources): LongInt;
var
  Request: TDrmModeCardRes;
  Attempt: LongInt;
begin
  Resources := Default(TKmsResources);
  for Attempt := 1 to 3 do
  begin
    FillChar(Request, SizeOf(Request), 0);
    Request.CountFbs := Length(Resources.Framebuffers);
    Request.CountCrtcs := Length(Resources.Crtcs);
    Request.CountConnectors := Length(Resources.Connectors);
    Request.CountEncoders := Length(Resources.Encoders);
    if Request.CountFbs > 0 then
      Request.FbIdPtr := QWord(@Resources.Framebuffers[0]);
    if Request.CountCrtcs > 0 then
      Request.CrtcIdPtr := QWord(@Resources.Crtcs[0]);
    if Request.CountConnectors > 0 then
      Request.ConnectorIdPtr := QWord(@Resources.Connectors[0]);
    if Request.CountEncoders > 0 then
      Request.EncoderIdPtr := QWord(@Resources.Encoders[0]);
    Result := GraphicsIoctl(Card, DrmIoctlModeGetResources, Request);
    if Result <> ErrorNone then
      Exit;
    if (Request.CountFbs = LongWord(Length(Resources.Framebuffers))) and
       (Request.CountCrtcs = LongWord(Length(Resources.Crtcs))) and
       (Request.CountConnectors = LongWord(Length(Resources.Connectors))) and
       (Request.CountEncoders = LongWord(Length(Resources.Encoders))) and (Attempt > 1) then
      Break;
    SetLength(Resources.Framebuffers, Request.CountFbs);
    SetLength(Resources.Crtcs, Request.CountCrtcs);
    SetLength(Resources.Connectors, Request.CountConnectors);
    SetLength(Resources.Encoders, Request.CountEncoders);
  end;
  Resources.MinimumWidth := Request.MinWidth;
  Resources.MaximumWidth := Request.MaxWidth;
  Resources.MinimumHeight := Request.MinHeight;
  Resources.MaximumHeight := Request.MaxHeight;
end;

function GetKmsConnector(const Card: TGraphicsCard; Id: LongWord; out Connector: TKmsConnector): LongInt;
var
  Request: TDrmModeGetConnector;
  Attempt: LongInt;
begin
  Connector := Default(TKmsConnector);
  for Attempt := 1 to 3 do
  begin
    FillChar(Request, SizeOf(Request), 0);
    Request.ConnectorId := Id;
    Request.CountModes := Length(Connector.Modes);
    Request.CountEncoders := Length(Connector.Encoders);
    if Request.CountModes > 0 then
      Request.ModesPtr := QWord(@Connector.Modes[0]);
    if Request.CountEncoders > 0 then
      Request.EncodersPtr := QWord(@Connector.Encoders[0]);
    Result := GraphicsIoctl(Card, DrmIoctlModeGetConnector, Request);
    if Result <> ErrorNone then
      Exit;
    if (Attempt > 1) and (Request.CountModes = LongWord(Length(Connector.Modes))) and
       (Request.CountEncoders = LongWord(Length(Connector.Encoders))) then
      Break;
    SetLength(Connector.Modes, Request.CountModes);
    SetLength(Connector.Encoders, Request.CountEncoders);
  end;
  Connector.Id := Id;
  Connector.ConnectorType := Request.ConnectorType;
  Connector.ConnectorTypeId := Request.ConnectorTypeId;
  Connector.Connection := Request.Connection;
  Connector.EncoderId := Request.EncoderId;
  Connector.WidthMillimetres := Request.MmWidth;
  Connector.HeightMillimetres := Request.MmHeight;
end;

function GetKmsEncoder(const Card: TGraphicsCard; Id: LongWord; out Encoder: TDrmModeGetEncoder): LongInt;
begin
  FillChar(Encoder, SizeOf(Encoder), 0);
  Encoder.EncoderId := Id;
  Result := GraphicsIoctl(Card, DrmIoctlModeGetEncoder, Encoder);
end;

function GetKmsCrtc(const Card: TGraphicsCard; Id: LongWord; out Crtc: TDrmModeCrtc): LongInt;
begin
  FillChar(Crtc, SizeOf(Crtc), 0);
  Crtc.CrtcId := Id;
  Result := GraphicsIoctl(Card, DrmIoctlModeGetCrtc, Crtc);
end;

function GetKmsPlanes(const Card: TGraphicsCard; out Planes: TIdArray): LongInt;
var
  Request: TDrmModeGetPlaneRes;
begin
  Planes := nil;
  FillChar(Request, SizeOf(Request), 0);
  Result := GraphicsIoctl(Card, DrmIoctlModeGetPlaneResources, Request);
  if (Result <> ErrorNone) or (Request.CountPlanes = 0) then
    Exit;
  SetLength(Planes, Request.CountPlanes);
  Request.PlaneIdPtr := QWord(@Planes[0]);
  Result := GraphicsIoctl(Card, DrmIoctlModeGetPlaneResources, Request);
  SetLength(Planes, Request.CountPlanes);
end;

function GetKmsPlane(const Card: TGraphicsCard; Id: LongWord; out Plane: TKmsPlane): LongInt;
var
  Request: TDrmModeGetPlane;
begin
  Plane := Default(TKmsPlane);
  FillChar(Request, SizeOf(Request), 0);
  Request.PlaneId := Id;
  Result := GraphicsIoctl(Card, DrmIoctlModeGetPlane, Request);
  if Result <> ErrorNone then
    Exit;
  SetLength(Plane.Formats, Request.CountFormatTypes);
  if Request.CountFormatTypes > 0 then
  begin
    Request.FormatTypePtr := QWord(@Plane.Formats[0]);
    Result := GraphicsIoctl(Card, DrmIoctlModeGetPlane, Request);
  end;
  Plane.Id := Id;
  Plane.CrtcId := Request.CrtcId;
  Plane.FramebufferId := Request.FbId;
  Plane.PossibleCrtcs := Request.PossibleCrtcs;
end;

function GetKmsProperty(const Card: TGraphicsCard; Id: LongWord; out Property_: TKmsProperty): LongInt;
var
  Request: TDrmModeGetProperty;
  Enums: array of TDrmModePropertyEnum;
  Index: LongInt;
begin
  Property_ := Default(TKmsProperty);
  FillChar(Request, SizeOf(Request), 0);
  Request.PropId := Id;
  Result := GraphicsIoctl(Card, DrmIoctlModeGetProperty, Request);
  if Result <> ErrorNone then
    Exit;
  SetLength(Property_.Values, Request.CountValues);
  Enums := nil;
  SetLength(Enums, Request.CountEnumBlobs);
  if Request.CountValues > 0 then
    Request.ValuesPtr := QWord(@Property_.Values[0]);
  if Request.CountEnumBlobs > 0 then
    Request.EnumBlobPtr := QWord(@Enums[0]);
  Result := GraphicsIoctl(Card, DrmIoctlModeGetProperty, Request);
  if Result <> ErrorNone then
    Exit;
  Property_.Id := Id;
  Property_.Name := PChar(@Request.Name[0]);
  Property_.Flags := Request.Flags;
  SetLength(Property_.Enums, Length(Enums));
  for Index := 0 to High(Enums) do
  begin
    Property_.Enums[Index].Value := Enums[Index].Value;
    Property_.Enums[Index].Name := PChar(@Enums[Index].Name[0]);
  end;
end;

function GetKmsObjectProperties(const Card: TGraphicsCard; ObjectId, ObjectType: LongWord;
  out Properties: TKmsObjectProperties): LongInt;
var
  Request: TDrmModeObjGetProperties;
begin
  Properties := Default(TKmsObjectProperties);
  FillChar(Request, SizeOf(Request), 0);
  Request.ObjId := ObjectId;
  Request.ObjType := ObjectType;
  Result := GraphicsIoctl(Card, DrmIoctlModeObjectGetProperties, Request);
  if (Result <> ErrorNone) or (Request.CountProps = 0) then
    Exit;
  SetLength(Properties.Ids, Request.CountProps);
  SetLength(Properties.Values, Request.CountProps);
  Request.PropsPtr := QWord(@Properties.Ids[0]);
  Request.PropValuesPtr := QWord(@Properties.Values[0]);
  Result := GraphicsIoctl(Card, DrmIoctlModeObjectGetProperties, Request);
end;

function FindKmsProperty(const Card: TGraphicsCard; ObjectId, ObjectType: LongWord; const Name: string;
  out Value: QWord): LongWord;
var
  Properties: TKmsObjectProperties;
  Property_: TKmsProperty;
  Index: LongInt;
begin
  Result := 0;
  Value := 0;
  if GetKmsObjectProperties(Card, ObjectId, ObjectType, Properties) <> ErrorNone then
    Exit;
  for Index := 0 to High(Properties.Ids) do
    if (GetKmsProperty(Card, Properties.Ids[Index], Property_) = ErrorNone) and (Property_.Name = Name) then
    begin
      Value := Properties.Values[Index];
      Exit(Properties.Ids[Index]);
    end;
end;

function KmsPlaneType(const Card: TGraphicsCard; PlaneId: LongWord): LongInt;
var
  Value: QWord;
begin
  if FindKmsProperty(Card, PlaneId, DrmModeObjectPlane, 'type', Value) = 0 then
    Exit(-1);
  Result := LongInt(Value);
end;

{ --- Framebuffers and blobs ------------------------------------------------------------- }

function AddKmsFramebuffer(const Card: TGraphicsCard; Width, Height, PixelFormat, Handle, Pitch: LongWord;
  out FramebufferId: LongWord): LongInt;
var
  Request: TDrmModeFbCmd2;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Width := Width;
  Request.Height := Height;
  Request.PixelFormat := PixelFormat;
  Request.Handles[0] := Handle;
  Request.Pitches[0] := Pitch;
  Result := GraphicsIoctl(Card, DrmIoctlModeAddFramebuffer2, Request);
  FramebufferId := Request.FbId;
end;

function RemoveKmsFramebuffer(const Card: TGraphicsCard; FramebufferId: LongWord): LongInt;
begin
  Result := GraphicsIoctl(Card, DrmIoctlModeRemoveFramebuffer, FramebufferId);
end;

function CreateKmsBlob(const Card: TGraphicsCard; Data: Pointer; Length: LongWord; out BlobId: LongWord): LongInt;
var
  Request: TDrmModeCreateBlob;
begin
  Request.Data := QWord(Data);
  Request.Length := Length;
  Request.BlobId := 0;
  Result := GraphicsIoctl(Card, DrmIoctlModeCreatePropertyBlob, Request);
  BlobId := Request.BlobId;
end;

function DestroyKmsBlob(const Card: TGraphicsCard; BlobId: LongWord): LongInt;
begin
  Result := GraphicsIoctl(Card, DrmIoctlModeDestroyPropertyBlob, BlobId);
end;

function DirtyKmsFramebuffer(const Card: TGraphicsCard; FramebufferId: LongWord;
  const Clips: array of TDrmModeRect): LongInt;
var
  Request: TDrmModeFbDirtyCmd;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.FbId := FramebufferId;
  Request.NumClips := Length(Clips);
  if Length(Clips) > 0 then
    Request.ClipsPtr := QWord(@Clips[0]);
  Result := GraphicsIoctl(Card, DrmIoctlModeDirtyFramebuffer, Request);
end;

{ --- Atomic commits ------------------------------------------------------------------------ }

procedure BeginKmsAtomic(out Request: TKmsAtomicRequest);
begin
  Request := Default(TKmsAtomicRequest);
end;

procedure AddKmsAtomicProperty(var Request: TKmsAtomicRequest; ObjectId, PropertyId: LongWord; Value: QWord);
var
  Index: LongInt;
  Position: LongInt;
  Last: LongInt;
begin
  { The properties of one object together, its objects in order. }
  Position := 0;
  for Index := 0 to High(Request.Objects) do
  begin
    Inc(Position, Request.Counts[Index]);
    if Request.Objects[Index] = ObjectId then
    begin
      SetLength(Request.Properties, Length(Request.Properties) + 1);
      SetLength(Request.Values, Length(Request.Values) + 1);
      for Last := High(Request.Properties) downto Position + 1 do
      begin
        Request.Properties[Last] := Request.Properties[Last - 1];
        Request.Values[Last] := Request.Values[Last - 1];
      end;
      Request.Properties[Position] := PropertyId;
      Request.Values[Position] := Value;
      Inc(Request.Counts[Index]);
      Exit;
    end;
  end;
  SetLength(Request.Objects, Length(Request.Objects) + 1);
  SetLength(Request.Counts, Length(Request.Counts) + 1);
  Request.Objects[High(Request.Objects)] := ObjectId;
  Request.Counts[High(Request.Counts)] := 1;
  SetLength(Request.Properties, Length(Request.Properties) + 1);
  SetLength(Request.Values, Length(Request.Values) + 1);
  Request.Properties[High(Request.Properties)] := PropertyId;
  Request.Values[High(Request.Values)] := Value;
end;

function CommitKmsAtomic(const Card: TGraphicsCard; const Request: TKmsAtomicRequest; Flags: LongWord;
  UserData: QWord): LongInt;
var
  Atomic: TDrmModeAtomic;
begin
  FillChar(Atomic, SizeOf(Atomic), 0);
  Atomic.Flags := Flags;
  Atomic.CountObjs := Length(Request.Objects);
  if Length(Request.Objects) > 0 then
  begin
    Atomic.ObjsPtr := QWord(@Request.Objects[0]);
    Atomic.CountPropsPtr := QWord(@Request.Counts[0]);
    Atomic.PropsPtr := QWord(@Request.Properties[0]);
    Atomic.PropValuesPtr := QWord(@Request.Values[0]);
  end;
  Atomic.UserData := UserData;
  Result := GraphicsIoctl(Card, DrmIoctlModeAtomic, Atomic);
end;

function PageFlipKms(const Card: TGraphicsCard; CrtcId, FramebufferId, Flags: LongWord; UserData: QWord): LongInt;
var
  Request: TDrmModeCrtcPageFlip;
begin
  Request.CrtcId := CrtcId;
  Request.FbId := FramebufferId;
  Request.Flags := Flags;
  Request.Reserved := 0;
  Request.UserData := UserData;
  Result := GraphicsIoctl(Card, DrmIoctlModePageFlip, Request);
end;

{ --- Events -------------------------------------------------------------------------------- }

function ReadKmsEvents(const Card: TGraphicsCard; out Events: TKmsEvents): LongInt;
var
  Buffer: array[0..1023] of Byte;
  Bytes: Int64;
  Position: Int64;
  Header: ^TDrmEvent;
  Vblank: ^TDrmEventVblank;
  Sequence: ^TDrmEventCrtcSequence;
  Event: TKmsEvent;
begin
  Events := nil;
  Bytes := KernelRead(Card.Handle, @Buffer[0], SizeOf(Buffer));
  if Bytes < 0 then
    Exit(ErrorCodeOf(Bytes));
  Position := 0;
  while Position + SizeOf(TDrmEvent) <= Bytes do
  begin
    Header := @Buffer[Position];
    if (Header^.Length < SizeOf(TDrmEvent)) or (Position + Header^.Length > Bytes) then
      Break;
    Event := Default(TKmsEvent);
    Event.EventType := Header^.EventType;
    if ((Header^.EventType = DrmEventVblank) or (Header^.EventType = DrmEventFlipComplete)) and
       (Header^.Length >= SizeOf(TDrmEventVblank)) then
    begin
      Vblank := Pointer(Header);
      Event.UserData := Vblank^.UserData;
      Event.Sequence := Vblank^.Sequence;
      Event.CrtcId := Vblank^.CrtcId;
      Event.TimeNanoseconds := QWord(Vblank^.TvSec) * 1000000000 + QWord(Vblank^.TvUsec) * 1000;
    end
    else if (Header^.EventType = DrmEventCrtcSequence) and (Header^.Length >= SizeOf(TDrmEventCrtcSequence)) then
    begin
      Sequence := Pointer(Header);
      Event.UserData := Sequence^.UserData;
      Event.Sequence := LongWord(Sequence^.Sequence);
      Event.TimeNanoseconds := QWord(Sequence^.TimeNs);
    end;
    SetLength(Events, Length(Events) + 1);
    Events[High(Events)] := Event;
    Inc(Position, Header^.Length);
  end;
  Result := ErrorNone;
end;

end.
