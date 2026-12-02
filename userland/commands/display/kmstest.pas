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
  kmstest - lists a graphics card's modesetting objects, or shows a
  pattern in a mode (in the manner of libdrm's modetest; docs/Graphics.md)

  kmstest [-d NUMBER]
  kmstest [-d NUMBER] -s [CONNECTOR:]WIDTHxHEIGHT [-p RRGGBB] [-t SECONDS]

  Without -s it prints the driver, the CRTCs, encoders, connectors (their
  status, size and modes), planes (their type and formats) and every
  object's properties with their values. With -s it sets the mode on the
  connector (its id; the first connected one by default) through an
  atomic commit, showing colour bars (or the colour -p names) in a dumb
  buffer, flips between two such buffers every second with flip events,
  and ends after SECONDS (5 by default); the kernel's display shows again
  when it ends.
}
program KmsTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Abi.Graphics,
  Sys.Errors,
  Sys.Objects,
  Sys.Graphics,
  Sys.Kms;

var
  Card: TGraphicsCard;

function FormatName(Format: LongWord): string;
begin
  Result := Chr(Format and $FF) + Chr((Format shr 8) and $FF) + Chr((Format shr 16) and $FF) +
    Chr((Format shr 24) and $FF);
end;

function ConnectionName(Connection: LongWord): string;
begin
  case Connection of
    DrmConnectionConnected: Result := 'connected';
    DrmConnectionDisconnected: Result := 'disconnected';
  else
    Result := 'unknown';
  end;
end;

procedure PrintProperties(ObjectId, ObjectType: LongWord);
var
  Properties: TKmsObjectProperties;
  Property_: TKmsProperty;
  Index: LongInt;
  Enum: LongInt;
  Text: string;
begin
  if GetKmsObjectProperties(Card, ObjectId, ObjectType, Properties) <> ErrorNone then
    Exit;
  for Index := 0 to High(Properties.Ids) do
  begin
    if GetKmsProperty(Card, Properties.Ids[Index], Property_) <> ErrorNone then
      Continue;
    Text := IntToStr(Int64(Properties.Values[Index]));
    for Enum := 0 to High(Property_.Enums) do
      if Property_.Enums[Enum].Value = Properties.Values[Index] then
        Text := Property_.Enums[Enum].Name;
    WriteLn('    ', Property_.Id, ' ', Property_.Name, ' = ', Text);
  end;
end;

procedure ListObjects;
var
  Version: TGraphicsVersion;
  Resources: TKmsResources;
  Connector: TKmsConnector;
  Encoder: TDrmModeGetEncoder;
  Crtc: TDrmModeCrtc;
  Planes: TIdArray;
  Plane: TKmsPlane;
  Index: LongInt;
  Mode: LongInt;
  Formats: string;
  Format: LongInt;
begin
  if GetGraphicsVersion(Card, Version) = ErrorNone then
    WriteLn('driver: ', Version.Name, ' ', Version.Major, '.', Version.Minor, '.', Version.Patchlevel, ' (',
      Version.Description, ')');
  SetGraphicsClientCapability(Card, DrmClientCapUniversalPlanes, 1);
  SetGraphicsClientCapability(Card, DrmClientCapAtomic, 1);
  if GetKmsResources(Card, Resources) <> ErrorNone then
  begin
    WriteLn('kmstest: no modesetting on this card');
    Exit;
  end;
  WriteLn('sizes: ', Resources.MinimumWidth, 'x', Resources.MinimumHeight, ' to ', Resources.MaximumWidth, 'x',
    Resources.MaximumHeight);
  WriteLn('CRTCs:');
  for Index := 0 to High(Resources.Crtcs) do
    if GetKmsCrtc(Card, Resources.Crtcs[Index], Crtc) = ErrorNone then
    begin
      Write('  ', Crtc.CrtcId, ': framebuffer ', Crtc.FbId);
      if Crtc.ModeValid <> 0 then
        WriteLn(', mode ', Crtc.Mode.Hdisplay, 'x', Crtc.Mode.Vdisplay, '@', Crtc.Mode.Vrefresh)
      else
        WriteLn(', off');
      PrintProperties(Crtc.CrtcId, DrmModeObjectCrtc);
    end;
  WriteLn('encoders:');
  for Index := 0 to High(Resources.Encoders) do
    if GetKmsEncoder(Card, Resources.Encoders[Index], Encoder) = ErrorNone then
      WriteLn('  ', Encoder.EncoderId, ': type ', Encoder.EncoderType, ', CRTC ', Encoder.CrtcId, ', possible CRTCs ',
        IntToHex(Encoder.PossibleCrtcs, 2));
  WriteLn('connectors:');
  for Index := 0 to High(Resources.Connectors) do
    if GetKmsConnector(Card, Resources.Connectors[Index], Connector) = ErrorNone then
    begin
      WriteLn('  ', Connector.Id, ': type ', Connector.ConnectorType, '-', Connector.ConnectorTypeId, ', ',
        ConnectionName(Connector.Connection), ', ', Connector.WidthMillimetres, 'x', Connector.HeightMillimetres,
        ' mm, encoder ', Connector.EncoderId, ', ', Length(Connector.Modes), ' modes');
      for Mode := 0 to High(Connector.Modes) do
      begin
        Write('    ', PChar(@Connector.Modes[Mode].Name[0]), ' ', Connector.Modes[Mode].Vrefresh, ' Hz, ',
          Connector.Modes[Mode].Clock, ' kHz');
        if (Connector.Modes[Mode].ModeType and DrmModeTypePreferred) <> 0 then
          Write(', preferred');
        WriteLn;
      end;
      PrintProperties(Connector.Id, DrmModeObjectConnector);
    end;
  WriteLn('planes:');
  if GetKmsPlanes(Card, Planes) = ErrorNone then
    for Index := 0 to High(Planes) do
      if GetKmsPlane(Card, Planes[Index], Plane) = ErrorNone then
      begin
        Formats := '';
        for Format := 0 to High(Plane.Formats) do
          Formats := Formats + ' ' + FormatName(Plane.Formats[Format]);
        WriteLn('  ', Plane.Id, ': CRTC ', Plane.CrtcId, ', framebuffer ', Plane.FramebufferId, ', possible CRTCs ',
          IntToHex(Plane.PossibleCrtcs, 2), ', formats', Formats);
        PrintProperties(Plane.Id, DrmModeObjectPlane);
      end;
end;

{ --- Showing a pattern ----------------------------------------------------------- }

const
  Bars: array[0..7] of LongWord = ($FFFFFF, $FFFF00, $00FFFF, $00FF00, $FF00FF, $FF0000, $0000FF, $000000);

procedure DrawPattern(const Buffer: TDumbBuffer; Color: Int64; Shift: LongWord);
var
  X: LongWord;
  Y: LongWord;
  Line: PLongWord;
begin
  for Y := 0 to Buffer.Height - 1 do
  begin
    Line := PLongWord(PByte(Buffer.Pixels) + PtrUInt(Y) * Buffer.Pitch);
    for X := 0 to Buffer.Width - 1 do
      if Color >= 0 then
        Line[X] := LongWord(Color)
      else if Y < Buffer.Height * 3 div 4 then
        Line[X] := Bars[((X * 8 div Buffer.Width) + Shift) mod 8]
      else
        Line[X] := (X * 255 div Buffer.Width) * $010101;
  end;
end;

function PropertyOf(ObjectId, ObjectType: LongWord; const Name: string): LongWord;
var
  Value: QWord;
begin
  Result := FindKmsProperty(Card, ObjectId, ObjectType, Name, Value);
end;

function FindConnector(Wanted: LongWord; out Connector: TKmsConnector): Boolean;
var
  Resources: TKmsResources;
  Index: LongInt;
begin
  Result := False;
  if GetKmsResources(Card, Resources) <> ErrorNone then
    Exit;
  for Index := 0 to High(Resources.Connectors) do
    if (GetKmsConnector(Card, Resources.Connectors[Index], Connector) = ErrorNone) and
       (((Wanted = 0) and (Connector.Connection = DrmConnectionConnected)) or (Connector.Id = Wanted)) then
      Exit(True);
end;

{ The CRTC the connector's encoder can take, and that CRTC's primary
  plane. }
function FindCrtcAndPlane(const Connector: TKmsConnector; out CrtcId, PlaneId: LongWord): Boolean;
var
  Resources: TKmsResources;
  Encoder: TDrmModeGetEncoder;
  Planes: TIdArray;
  Plane: TKmsPlane;
  Index: LongInt;
  CrtcIndex: LongInt;
begin
  Result := False;
  CrtcId := 0;
  PlaneId := 0;
  if (Length(Connector.Encoders) = 0) or (GetKmsResources(Card, Resources) <> ErrorNone) or
     (GetKmsEncoder(Card, Connector.Encoders[0], Encoder) <> ErrorNone) then
    Exit;
  CrtcIndex := -1;
  for Index := 0 to High(Resources.Crtcs) do
    if (Encoder.PossibleCrtcs and (LongWord(1) shl Index)) <> 0 then
    begin
      CrtcIndex := Index;
      Break;
    end;
  if CrtcIndex < 0 then
    Exit;
  CrtcId := Resources.Crtcs[CrtcIndex];
  if GetKmsPlanes(Card, Planes) <> ErrorNone then
    Exit;
  for Index := 0 to High(Planes) do
    if (GetKmsPlane(Card, Planes[Index], Plane) = ErrorNone) and
       ((Plane.PossibleCrtcs and (LongWord(1) shl CrtcIndex)) <> 0) and
       (KmsPlaneType(Card, Planes[Index]) = DrmPlaneTypePrimary) then
    begin
      PlaneId := Planes[Index];
      Exit(True);
    end;
end;

function ShowPattern(const Specification: string; Color: Int64; Seconds: LongInt): LongInt;
var
  ConnectorId: LongWord;
  Width: LongWord;
  Height: LongWord;
  Text: string;
  Connector: TKmsConnector;
  Mode: TDrmModeModeinfo;
  Index: LongInt;
  Found: Boolean;
  CrtcId: LongWord;
  PlaneId: LongWord;
  Buffers: array[0..1] of TDumbBuffer;
  Framebuffers: array[0..1] of LongWord;
  ModeBlob: LongWord;
  Request: TKmsAtomicRequest;
  Events: TKmsEvents;
  Shown: LongInt;
  Flips: LongInt;
begin
  Result := 1;
  Text := Specification;
  ConnectorId := 0;
  if Pos(':', Text) > 0 then
  begin
    ConnectorId := StrToIntDef(Copy(Text, 1, Pos(':', Text) - 1), 0);
    Delete(Text, 1, Pos(':', Text));
  end;
  Width := StrToIntDef(Copy(Text, 1, Pos('x', Text) - 1), 0);
  Height := StrToIntDef(Copy(Text, Pos('x', Text) + 1, Length(Text)), 0);
  SetGraphicsClientCapability(Card, DrmClientCapUniversalPlanes, 1);
  if SetGraphicsClientCapability(Card, DrmClientCapAtomic, 1) <> ErrorNone then
  begin
    WriteLn('kmstest: the card has no atomic modesetting');
    Exit;
  end;
  if not FindConnector(ConnectorId, Connector) or not FindCrtcAndPlane(Connector, CrtcId, PlaneId) then
  begin
    WriteLn('kmstest: no such connector, or nothing to drive it with');
    Exit;
  end;
  Found := False;
  for Index := 0 to High(Connector.Modes) do
    if (Connector.Modes[Index].Hdisplay = Width) and (Connector.Modes[Index].Vdisplay = Height) then
    begin
      Mode := Connector.Modes[Index];
      Found := True;
      Break;
    end;
  if not Found then
  begin
    WriteLn('kmstest: connector ', Connector.Id, ' has no mode ', Width, 'x', Height);
    Exit;
  end;
  for Index := 0 to 1 do
  begin
    if (CreateDumbBuffer(Card, Width, Height, Buffers[Index]) <> ErrorNone) or
       (AddKmsFramebuffer(Card, Width, Height, DrmFormatXrgb8888, Buffers[Index].Handle, Buffers[Index].Pitch,
        Framebuffers[Index]) <> ErrorNone) then
    begin
      WriteLn('kmstest: no framebuffer of ', Width, 'x', Height);
      Exit;
    end;
    DrawPattern(Buffers[Index], Color, Index);
  end;
  CreateKmsBlob(Card, @Mode, SizeOf(Mode), ModeBlob);
  BeginKmsAtomic(Request);
  AddKmsAtomicProperty(Request, CrtcId, PropertyOf(CrtcId, DrmModeObjectCrtc, 'MODE_ID'), ModeBlob);
  AddKmsAtomicProperty(Request, CrtcId, PropertyOf(CrtcId, DrmModeObjectCrtc, 'ACTIVE'), 1);
  AddKmsAtomicProperty(Request, Connector.Id, PropertyOf(Connector.Id, DrmModeObjectConnector, 'CRTC_ID'), CrtcId);
  AddKmsAtomicProperty(Request, PlaneId, PropertyOf(PlaneId, DrmModeObjectPlane, 'FB_ID'), Framebuffers[0]);
  AddKmsAtomicProperty(Request, PlaneId, PropertyOf(PlaneId, DrmModeObjectPlane, 'CRTC_ID'), CrtcId);
  AddKmsAtomicProperty(Request, PlaneId, PropertyOf(PlaneId, DrmModeObjectPlane, 'SRC_W'), QWord(Width) shl 16);
  AddKmsAtomicProperty(Request, PlaneId, PropertyOf(PlaneId, DrmModeObjectPlane, 'SRC_H'), QWord(Height) shl 16);
  AddKmsAtomicProperty(Request, PlaneId, PropertyOf(PlaneId, DrmModeObjectPlane, 'CRTC_W'), Width);
  AddKmsAtomicProperty(Request, PlaneId, PropertyOf(PlaneId, DrmModeObjectPlane, 'CRTC_H'), Height);
  Result := CommitKmsAtomic(Card, Request, DrmModeAtomicAllowModeset, 0);
  if Result <> ErrorNone then
  begin
    WriteLn('kmstest: the mode was refused (', ErrorMessage(Result), ')');
    Exit(1);
  end;
  WriteLn('kmstest: connector ', Connector.Id, ' at ', Width, 'x', Height, ' on CRTC ', CrtcId, ', plane ', PlaneId);
  { One flip a second between the two buffers, each confirmed by its
    event. }
  Shown := 0;
  Flips := 0;
  for Index := 1 to Seconds do
  begin
    Sleep(1000);
    if Color >= 0 then
      Continue;
    Shown := 1 - Shown;
    BeginKmsAtomic(Request);
    AddKmsAtomicProperty(Request, PlaneId, PropertyOf(PlaneId, DrmModeObjectPlane, 'FB_ID'), Framebuffers[Shown]);
    if (CommitKmsAtomic(Card, Request, DrmModeAtomicNonblock or DrmModePageFlipEvent, Index) = ErrorNone) and
       (WaitForHandle(Card.Handle, 1000) = ErrorNone) and (ReadKmsEvents(Card, Events) = ErrorNone) and
       (Length(Events) > 0) and (Events[0].EventType = DrmEventFlipComplete) then
      Inc(Flips);
  end;
  if Color < 0 then
    WriteLn('kmstest: ', Flips, ' flips with their events');
  Result := 0;
end;

var
  Number: LongInt;
  Specification: string;
  Color: Int64;
  Seconds: LongInt;
  Index: LongInt;
  Error: LongInt;
begin
  Number := 0;
  Specification := '';
  Color := -1;
  Seconds := 5;
  Index := 1;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '-d') and (Index < ParamCount) then
    begin
      Inc(Index);
      Number := StrToIntDef(ParamStr(Index), 0);
    end
    else if (ParamStr(Index) = '-s') and (Index < ParamCount) then
    begin
      Inc(Index);
      Specification := ParamStr(Index);
    end
    else if (ParamStr(Index) = '-p') and (Index < ParamCount) then
    begin
      Inc(Index);
      Color := StrToInt64Def('$' + ParamStr(Index), -1);
    end
    else if (ParamStr(Index) = '-t') and (Index < ParamCount) then
    begin
      Inc(Index);
      Seconds := StrToIntDef(ParamStr(Index), 5);
    end
    else
    begin
      WriteLn('usage: kmstest [-d NUMBER] [-s [CONNECTOR:]WIDTHxHEIGHT [-p RRGGBB] [-t SECONDS]]');
      Halt(2);
    end;
    Inc(Index);
  end;
  Error := OpenGraphicsCard(Card, Number);
  if Error <> ErrorNone then
  begin
    WriteLn('kmstest: /dev/dri/card', Number, ': ', ErrorMessage(Error));
    Halt(1);
  end;
  if Specification = '' then
    ListObjects
  else
    Halt(ShowPattern(Specification, Color, Seconds));
  CloseGraphicsCard(Card);
end.
