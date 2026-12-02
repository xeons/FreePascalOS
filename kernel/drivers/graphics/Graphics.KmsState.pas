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
  The modesetting state of a device (docs/Graphics.md, "Atomic state and
  commits"): what each CRTC, plane and connector is doing, as one record
  a commit copies, changes and checks, and what each object can do (its
  description, fixed when the driver registers it).

  Objects are numbered by their index in the device (CRTC 0, 1...); the
  ids programs see are the KMS core's (Graphics.KmsObjects). A whole
  state is a few kilobytes: a commit works on a copy of all of it and
  marks what it changed.

  Pure declarations and the comparisons the checks need, tested on the
  host (tools/GraphicsLogicTest).
}
unit Graphics.KmsState;

{$mode objfpc}

interface

uses
  Abi.Graphics;

const
  MaximumKmsCrtcs = 8;
  MaximumKmsPlanes = 24;
  MaximumKmsConnectors = 16;
  MaximumPlaneFormats = 16;
  NoKmsCrtc = -1;

type
  { The values of a plane's "type" property, in that order. }
  TKmsPlaneKind = (KmsPlaneOverlay, KmsPlanePrimary, KmsPlaneCursor);

  TKmsPlaneDescription = record
    Kind: TKmsPlaneKind;
    { Bit N: CRTC N may show it. }
    PossibleCrtcs: LongWord;
    FormatCount: LongInt;
    Formats: array[0..MaximumPlaneFormats - 1] of LongWord;
    { May the destination differ in size from the source. }
    CanScale: Boolean;
    { The largest destination (a cursor's 64 x 64; 0: no limit). }
    MaximumWidth: LongWord;
    MaximumHeight: LongWord;
  end;

  TKmsConnectorDescription = record
    { The CRTCs its encoder can be driven by. }
    PossibleCrtcs: LongWord;
  end;

  TKmsDescription = record
    CrtcCount: LongInt;
    PlaneCount: LongInt;
    ConnectorCount: LongInt;
    Planes: array[0..MaximumKmsPlanes - 1] of TKmsPlaneDescription;
    Connectors: array[0..MaximumKmsConnectors - 1] of TKmsConnectorDescription;
  end;

  { What the checks need of a framebuffer. }
  TKmsFramebufferFacts = record
    Id: LongWord;
    Width: LongWord;
    Height: LongWord;
    PixelFormat: LongWord;
    { The framebuffer object (the KMS core's), for the driver. }
    Framebuffer: Pointer;
  end;

  TKmsPlaneState = record
    { Id 0: no framebuffer. }
    Framebuffer: TKmsFramebufferFacts;
    Crtc: LongInt;
    CrtcX: LongInt;
    CrtcY: LongInt;
    CrtcWidth: LongWord;
    CrtcHeight: LongWord;
    { 16.16 fixed point. }
    SourceX: LongWord;
    SourceY: LongWord;
    SourceWidth: LongWord;
    SourceHeight: LongWord;
    Rotation: LongWord;
    Zpos: LongWord;
    { A cursor plane's hotspot (virtual drivers). }
    HotspotX: LongInt;
    HotspotY: LongInt;
    { The blob of damage rectangles (FB_DAMAGE_CLIPS; 0: all of it), and
      the KMS core's blob record. }
    DamageBlob: LongWord;
    DamageBlobObject: Pointer;
    { A fence to wait for before showing it (a referenced fence). }
    InFence: Pointer;
    Changed: Boolean;
  end;

  TKmsCrtcState = record
    Enable: Boolean;
    Active: Boolean;
    Mode: TDrmModeModeinfo;
    { The blob the mode came from (0: none, the mode is off), and the
      KMS core's blob record. }
    ModeBlob: LongWord;
    ModeBlobObject: Pointer;
    { A flip completion event asked for, and its user data. }
    EventRequested: Boolean;
    EventUserData: QWord;
    { Where to write a sync file handle signalled when the commit shows
      (OUT_FENCE_PTR; 0: none). }
    OutFenceAddress: QWord;
    Changed: Boolean;
  end;

  TKmsConnectorState = record
    Crtc: LongInt;
    Dpms: LongWord;
    Changed: Boolean;
  end;

  PKmsState = ^TKmsState;
  TKmsState = record
    Crtcs: array[0..MaximumKmsCrtcs - 1] of TKmsCrtcState;
    Planes: array[0..MaximumKmsPlanes - 1] of TKmsPlaneState;
    Connectors: array[0..MaximumKmsConnectors - 1] of TKmsConnectorState;
  end;

{ A state with everything off. }
procedure InitializeKmsState(out State: TKmsState);
{ Clears the Changed marks and the requests that belong to one commit
  (events, out-fences, in-fences: the caller has taken them). }
procedure ForgetKmsCommitRequests(var State: TKmsState);
function SameMode(const First, Second: TDrmModeModeinfo): Boolean;
{ Whether the commit from Current to Proposed changes Crtc's mode, its
  being on, or the connectors on it. }
function CrtcNeedsModeset(const Description: TKmsDescription; const Current, Proposed: TKmsState;
  Crtc: LongInt): Boolean;
{ The planes / connectors on Crtc, as bits. }
function PlanesOnCrtc(const Description: TKmsDescription; const State: TKmsState; Crtc: LongInt): LongWord;
function ConnectorsOnCrtc(const Description: TKmsDescription; const State: TKmsState; Crtc: LongInt): LongWord;
{ The refresh rate of a mode in millihertz (0 if it has no timings). }
function ModeRefreshMillihertz(const Mode: TDrmModeModeinfo): QWord;

implementation

uses
  Runtime.Memory;

procedure InitializeKmsState(out State: TKmsState);
var
  Index: LongInt;
begin
  ZeroMemory(@State, SizeOf(State));
  for Index := 0 to MaximumKmsPlanes - 1 do
  begin
    State.Planes[Index].Crtc := NoKmsCrtc;
    State.Planes[Index].Rotation := DrmModeRotate0;
  end;
  for Index := 0 to MaximumKmsConnectors - 1 do
  begin
    State.Connectors[Index].Crtc := NoKmsCrtc;
    State.Connectors[Index].Dpms := DrmModeDpmsOn;
  end;
end;

procedure ForgetKmsCommitRequests(var State: TKmsState);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumKmsCrtcs - 1 do
  begin
    State.Crtcs[Index].Changed := False;
    State.Crtcs[Index].EventRequested := False;
    State.Crtcs[Index].EventUserData := 0;
    State.Crtcs[Index].OutFenceAddress := 0;
  end;
  for Index := 0 to MaximumKmsPlanes - 1 do
  begin
    State.Planes[Index].Changed := False;
    State.Planes[Index].InFence := nil;
    State.Planes[Index].DamageBlob := 0;
    State.Planes[Index].DamageBlobObject := nil;
  end;
  for Index := 0 to MaximumKmsConnectors - 1 do
    State.Connectors[Index].Changed := False;
end;

function SameMode(const First, Second: TDrmModeModeinfo): Boolean;
begin
  Result := (First.Clock = Second.Clock) and (First.Hdisplay = Second.Hdisplay) and
    (First.HsyncStart = Second.HsyncStart) and (First.HsyncEnd = Second.HsyncEnd) and
    (First.Htotal = Second.Htotal) and (First.Hskew = Second.Hskew) and (First.Vdisplay = Second.Vdisplay) and
    (First.VsyncStart = Second.VsyncStart) and (First.VsyncEnd = Second.VsyncEnd) and
    (First.Vtotal = Second.Vtotal) and (First.Vscan = Second.Vscan) and (First.Flags = Second.Flags);
end;

function ConnectorsOnCrtc(const Description: TKmsDescription; const State: TKmsState; Crtc: LongInt): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Description.ConnectorCount - 1 do
    if State.Connectors[Index].Crtc = Crtc then
      Result := Result or (LongWord(1) shl Index);
end;

function PlanesOnCrtc(const Description: TKmsDescription; const State: TKmsState; Crtc: LongInt): LongWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Description.PlaneCount - 1 do
    if State.Planes[Index].Crtc = Crtc then
      Result := Result or (LongWord(1) shl Index);
end;

function CrtcNeedsModeset(const Description: TKmsDescription; const Current, Proposed: TKmsState;
  Crtc: LongInt): Boolean;
var
  Before: TKmsCrtcState;
  After: TKmsCrtcState;
begin
  Before := Current.Crtcs[Crtc];
  After := Proposed.Crtcs[Crtc];
  Result := (Before.Enable <> After.Enable) or (Before.Active <> After.Active) or
    (After.Enable and not SameMode(Before.Mode, After.Mode)) or
    (ConnectorsOnCrtc(Description, Current, Crtc) <> ConnectorsOnCrtc(Description, Proposed, Crtc));
end;

function ModeRefreshMillihertz(const Mode: TDrmModeModeinfo): QWord;
begin
  if (Mode.Htotal = 0) or (Mode.Vtotal = 0) then
    Exit(0);
  Result := QWord(Mode.Clock) * 1000000 div (QWord(Mode.Htotal) * Mode.Vtotal);
end;

end.
