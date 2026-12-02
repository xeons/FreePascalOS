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
  A display driven through KMS (docs/Graphics.md, "The display server as
  a KMS client"): when a display device is a graphics card's output
  (ControlDisplayGetGraphicsOutput), Sys.Display shows the program's
  picture through the card itself instead - the program becomes the
  card's master, its framebuffer is a dumb buffer of its own on the
  CRTC's primary plane (committed atomically), a flush is the
  framebuffer's damage (DIRTYFB), the pointer is the cursor plane
  (CURSOR2, with its hotspot) and a new mode is an atomic modeset. The
  kernel's own display of that output shows again when the program lets
  go of the card.

  The displays of one card in one program share one open of it (the
  master is one file).
}
unit Sys.DisplayKms;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Sys.Graphics;

type
  PKmsDisplay = ^TKmsDisplay;
  TKmsDisplay = record
    CardIndex: LongInt;
    Minor: LongInt;
    ConnectorId: LongWord;
    CrtcId: LongWord;
    PrimaryId: LongWord;
    CursorId: LongWord;
    Buffer: TDumbBuffer;
    FramebufferId: LongWord;
    ModeBlob: LongWord;
    Width: LongWord;
    Height: LongWord;
    Cursor: TDumbBuffer;
    CursorShown: Boolean;
    CursorX: LongInt;
    CursorY: LongInt;
    HotspotX: LongInt;
    HotspotY: LongInt;
  end;

{ Drives the output (Minor's card, ConnectorId) at Width x Height;
  ErrorNone with Display made, or an error (the caller keeps the
  display device then). }
function StartKmsDisplay(Minor: LongInt; ConnectorId, Width, Height: LongWord; out Display: PKmsDisplay): LongInt;
procedure StopKmsDisplay(var Display: PKmsDisplay);
function SetKmsDisplayMode(Display: PKmsDisplay; Width, Height: LongWord): LongInt;
function FlushKmsDisplay(Display: PKmsDisplay; X, Y, Width, Height: LongInt): LongInt;
{ The cursor's image is in Display^.Cursor.Pixels (DisplayCursorSize
  square). }
function SetKmsCursorImage(Display: PKmsDisplay; HotspotX, HotspotY: LongInt): LongInt;
function MoveKmsCursor(Display: PKmsDisplay; X, Y: LongInt): LongInt;
function ShowKmsCursor(Display: PKmsDisplay; Visible: Boolean): LongInt;

implementation

uses
  Sys.Kernel,
  Sys.Errors,
  Sys.Kms;

const
  MaximumCards = 4;

type
  TSharedCard = record
    Card: TGraphicsCard;
    Users: LongInt;
  end;

var
  Cards: array[0..MaximumCards - 1] of TSharedCard;

{ The program's open of card Minor (opened on first use); -1 if it
  cannot be had. }
function AcquireCard(Minor: LongInt): LongInt;
var
  Index: LongInt;
  Free: LongInt;
begin
  Free := -1;
  for Index := 0 to MaximumCards - 1 do
  begin
    if (Cards[Index].Users > 0) and (Cards[Index].Card.Minor = Minor) then
    begin
      Inc(Cards[Index].Users);
      Exit(Index);
    end;
    if (Cards[Index].Users = 0) and (Free < 0) then
      Free := Index;
  end;
  if Free < 0 then
    Exit(-1);
  if OpenGraphicsCard(Cards[Free].Card, Minor) <> ErrorNone then
    Exit(-1);
  if (SetGraphicsClientCapability(Cards[Free].Card, DrmClientCapUniversalPlanes, 1) <> ErrorNone) or
     (SetGraphicsClientCapability(Cards[Free].Card, DrmClientCapAtomic, 1) <> ErrorNone) or
     (SetGraphicsMaster(Cards[Free].Card) <> ErrorNone) then
  begin
    CloseGraphicsCard(Cards[Free].Card);
    Exit(-1);
  end;
  Cards[Free].Users := 1;
  Result := Free;
end;

procedure ReleaseCard(Index: LongInt);
begin
  if (Index < 0) or (Cards[Index].Users = 0) then
    Exit;
  Dec(Cards[Index].Users);
  if Cards[Index].Users = 0 then
    CloseGraphicsCard(Cards[Index].Card);
end;

function CardOf(Display: PKmsDisplay): TGraphicsCard;
begin
  Result := Cards[Display^.CardIndex].Card;
end;

function PropertyOf(Display: PKmsDisplay; ObjectId, ObjectType: LongWord; const Name: string): LongWord;
var
  Value: QWord;
begin
  Result := FindKmsProperty(CardOf(Display), ObjectId, ObjectType, Name, Value);
end;

{ The connector's CRTC (the first its encoder takes) and that CRTC's
  primary and cursor planes. }
function FindPipe(Display: PKmsDisplay): Boolean;
var
  Card: TGraphicsCard;
  Resources: TKmsResources;
  Connector: TKmsConnector;
  Encoder: TDrmModeGetEncoder;
  Planes: TIdArray;
  Plane: TKmsPlane;
  Index: LongInt;
  CrtcIndex: LongInt;
  Kind: LongInt;
begin
  Result := False;
  Card := CardOf(Display);
  if (GetKmsResources(Card, Resources) <> ErrorNone) or
     (GetKmsConnector(Card, Display^.ConnectorId, Connector) <> ErrorNone) or (Length(Connector.Encoders) = 0) or
     (GetKmsEncoder(Card, Connector.Encoders[0], Encoder) <> ErrorNone) then
    Exit;
  CrtcIndex := -1;
  for Index := 0 to High(Resources.Crtcs) do
    if (Encoder.PossibleCrtcs and (LongWord(1) shl Index)) <> 0 then
    begin
      CrtcIndex := Index;
      Break;
    end;
  if (CrtcIndex < 0) or (GetKmsPlanes(Card, Planes) <> ErrorNone) then
    Exit;
  Display^.CrtcId := Resources.Crtcs[CrtcIndex];
  for Index := 0 to High(Planes) do
    if (GetKmsPlane(Card, Planes[Index], Plane) = ErrorNone) and
       ((Plane.PossibleCrtcs and (LongWord(1) shl CrtcIndex)) <> 0) then
    begin
      Kind := KmsPlaneType(Card, Planes[Index]);
      if (Kind = DrmPlaneTypePrimary) and (Display^.PrimaryId = 0) then
        Display^.PrimaryId := Planes[Index]
      else if (Kind = DrmPlaneTypeCursor) and (Display^.CursorId = 0) then
        Display^.CursorId := Planes[Index];
    end;
  Result := Display^.PrimaryId <> 0;
end;

{ The connector's mode of Width x Height. }
function FindMode(Display: PKmsDisplay; Width, Height: LongWord; out Mode: TDrmModeModeinfo): Boolean;
var
  Connector: TKmsConnector;
  Index: LongInt;
begin
  Result := False;
  if GetKmsConnector(CardOf(Display), Display^.ConnectorId, Connector) <> ErrorNone then
    Exit;
  for Index := 0 to High(Connector.Modes) do
    if (Connector.Modes[Index].Hdisplay = Width) and (Connector.Modes[Index].Vdisplay = Height) then
    begin
      Mode := Connector.Modes[Index];
      Exit(True);
    end;
end;

{ Shows a new framebuffer of Width x Height in its mode; on success it
  replaces the old one. }
function ShowMode(Display: PKmsDisplay; Width, Height: LongWord): LongInt;
var
  Card: TGraphicsCard;
  Mode: TDrmModeModeinfo;
  Buffer: TDumbBuffer;
  FramebufferId: LongWord;
  ModeBlob: LongWord;
  Request: TKmsAtomicRequest;
begin
  Card := CardOf(Display);
  if not FindMode(Display, Width, Height, Mode) then
    Exit(ErrorInvalidArgument);
  Result := CreateDumbBuffer(Card, Width, Height, Buffer);
  if Result <> ErrorNone then
    Exit;
  Result := AddKmsFramebuffer(Card, Width, Height, DrmFormatXrgb8888, Buffer.Handle, Buffer.Pitch, FramebufferId);
  if Result = ErrorNone then
    Result := CreateKmsBlob(Card, @Mode, SizeOf(Mode), ModeBlob);
  if Result <> ErrorNone then
  begin
    DestroyDumbBuffer(Card, Buffer);
    Exit;
  end;
  BeginKmsAtomic(Request);
  AddKmsAtomicProperty(Request, Display^.CrtcId, PropertyOf(Display, Display^.CrtcId, DrmModeObjectCrtc, 'MODE_ID'),
    ModeBlob);
  AddKmsAtomicProperty(Request, Display^.CrtcId, PropertyOf(Display, Display^.CrtcId, DrmModeObjectCrtc, 'ACTIVE'), 1);
  AddKmsAtomicProperty(Request, Display^.ConnectorId,
    PropertyOf(Display, Display^.ConnectorId, DrmModeObjectConnector, 'CRTC_ID'), Display^.CrtcId);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'FB_ID'), FramebufferId);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'CRTC_ID'), Display^.CrtcId);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'SRC_X'), 0);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'SRC_Y'), 0);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'SRC_W'), QWord(Width) shl 16);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'SRC_H'), QWord(Height) shl 16);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'CRTC_X'), 0);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'CRTC_Y'), 0);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'CRTC_W'), Width);
  AddKmsAtomicProperty(Request, Display^.PrimaryId,
    PropertyOf(Display, Display^.PrimaryId, DrmModeObjectPlane, 'CRTC_H'), Height);
  Result := CommitKmsAtomic(Card, Request, DrmModeAtomicAllowModeset, 0);
  if Result <> ErrorNone then
  begin
    DestroyKmsBlob(Card, ModeBlob);
    RemoveKmsFramebuffer(Card, FramebufferId);
    DestroyDumbBuffer(Card, Buffer);
    Exit;
  end;
  if Display^.FramebufferId <> 0 then
  begin
    RemoveKmsFramebuffer(Card, Display^.FramebufferId);
    DestroyKmsBlob(Card, Display^.ModeBlob);
    DestroyDumbBuffer(Card, Display^.Buffer);
  end;
  Display^.Buffer := Buffer;
  Display^.FramebufferId := FramebufferId;
  Display^.ModeBlob := ModeBlob;
  Display^.Width := Width;
  Display^.Height := Height;
end;

function StartKmsDisplay(Minor: LongInt; ConnectorId, Width, Height: LongWord; out Display: PKmsDisplay): LongInt;
begin
  New(Display);
  Display^ := Default(TKmsDisplay);
  Display^.Minor := Minor;
  Display^.ConnectorId := ConnectorId;
  Display^.CardIndex := AcquireCard(Minor);
  if Display^.CardIndex < 0 then
  begin
    Dispose(Display);
    Display := nil;
    Exit(ErrorBusy);
  end;
  if not FindPipe(Display) then
    Result := ErrorNotFound
  else
    Result := ShowMode(Display, Width, Height);
  if (Result = ErrorNone) and (Display^.CursorId <> 0) then
    if CreateDumbBuffer(CardOf(Display), DisplayCursorSize, DisplayCursorSize, Display^.Cursor) <> ErrorNone then
      Display^.CursorId := 0;
  if Result <> ErrorNone then
  begin
    ReleaseCard(Display^.CardIndex);
    Dispose(Display);
    Display := nil;
  end;
end;

procedure StopKmsDisplay(var Display: PKmsDisplay);
var
  Card: TGraphicsCard;
begin
  if Display = nil then
    Exit;
  Card := CardOf(Display);
  if Display^.Cursor.Handle <> 0 then
    DestroyDumbBuffer(Card, Display^.Cursor);
  { Closing the card (the last display of it) gives the screen back to
    the kernel's display. }
  if Display^.FramebufferId <> 0 then
  begin
    RemoveKmsFramebuffer(Card, Display^.FramebufferId);
    DestroyKmsBlob(Card, Display^.ModeBlob);
    DestroyDumbBuffer(Card, Display^.Buffer);
  end;
  ReleaseCard(Display^.CardIndex);
  Dispose(Display);
  Display := nil;
end;

function SetKmsDisplayMode(Display: PKmsDisplay; Width, Height: LongWord): LongInt;
begin
  Result := ShowMode(Display, Width, Height);
  if (Result = ErrorNone) and Display^.CursorShown then
    ShowKmsCursor(Display, True);
end;

function FlushKmsDisplay(Display: PKmsDisplay; X, Y, Width, Height: LongInt): LongInt;
var
  Clip: array[0..0] of TDrmModeRect;
begin
  Clip[0].X1 := X;
  Clip[0].Y1 := Y;
  Clip[0].X2 := X + Width;
  Clip[0].Y2 := Y + Height;
  Result := DirtyKmsFramebuffer(CardOf(Display), Display^.FramebufferId, Clip);
end;

function SendCursor(Display: PKmsDisplay; Flags: LongWord; Handle: LongWord): LongInt;
var
  Request: TDrmModeCursor2;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Flags := Flags;
  Request.CrtcId := Display^.CrtcId;
  Request.Handle := Handle;
  Request.Width := DisplayCursorSize;
  Request.Height := DisplayCursorSize;
  Request.X := Display^.CursorX - Display^.HotspotX;
  Request.Y := Display^.CursorY - Display^.HotspotY;
  Request.HotX := Display^.HotspotX;
  Request.HotY := Display^.HotspotY;
  Result := GraphicsIoctl(CardOf(Display), DrmIoctlModeCursor2, Request);
end;

function SetKmsCursorImage(Display: PKmsDisplay; HotspotX, HotspotY: LongInt): LongInt;
begin
  if Display^.CursorId = 0 then
    Exit(ErrorUnsupported);
  Display^.HotspotX := HotspotX;
  Display^.HotspotY := HotspotY;
  Result := ErrorNone;
  if Display^.CursorShown then
    Result := SendCursor(Display, DrmModeCursorBo or DrmModeCursorMove, Display^.Cursor.Handle);
end;

function MoveKmsCursor(Display: PKmsDisplay; X, Y: LongInt): LongInt;
begin
  if Display^.CursorId = 0 then
    Exit(ErrorUnsupported);
  Display^.CursorX := X;
  Display^.CursorY := Y;
  Result := ErrorNone;
  if Display^.CursorShown then
    Result := SendCursor(Display, DrmModeCursorMove, 0);
end;

function ShowKmsCursor(Display: PKmsDisplay; Visible: Boolean): LongInt;
begin
  if Display^.CursorId = 0 then
    Exit(ErrorUnsupported);
  Display^.CursorShown := Visible;
  if Visible then
    Result := SendCursor(Display, DrmModeCursorBo or DrmModeCursorMove, Display^.Cursor.Handle)
  else
    Result := SendCursor(Display, DrmModeCursorBo, 0);
end;

end.
