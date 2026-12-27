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
  The KMS core's checks of a proposed state, before the driver's
  (docs/Graphics.md, "Atomic state and commits", step 4) - the rules
  Linux's atomic core and helpers apply:

    * a plane has a framebuffer and a CRTC, or neither; the CRTC is one
      it may serve and is enabled; its source rectangle is not empty and
      lies inside the framebuffer; its destination is not empty, fits a
      plane with a size limit (a cursor) and has the source's size on a
      plane that cannot scale; the framebuffer's format is one the plane
      shows;
    * an active CRTC is enabled; an enabled CRTC has a mode and at least
      one connector, a disabled one none;
    * a connector is driven only by a CRTC its encoder can take;
    * a change of mode, of a CRTC being on, or of the connectors on it
      needs ALLOW_MODESET.

  Pure logic, tested on the host (tools/GraphicsLogicTest).
}
unit Graphics.KmsChecks;

{$mode objfpc}

interface

uses
  Graphics.KmsState;

type
  TKmsProblem = (KmsProblemNone, KmsProblemPlaneHalfSet, KmsProblemPlaneCrtcNotPossible,
    KmsProblemPlaneOnDisabledCrtc, KmsProblemEmptySource, KmsProblemSourceOutsideFramebuffer,
    KmsProblemEmptyDestination, KmsProblemDestinationTooLarge, KmsProblemScalingNotSupported,
    KmsProblemFormatNotSupported, KmsProblemActiveWithoutEnable, KmsProblemEnabledWithoutMode,
    KmsProblemEnabledWithoutConnectors, KmsProblemConnectorsOnDisabledCrtc, KmsProblemConnectorCrtcNotPossible,
    KmsProblemModesetNotAllowed);

  TKmsCheckResult = record
    Problem: TKmsProblem;
    { The plane, CRTC or connector (by index) it is about. }
    ObjectIndex: LongInt;
  end;

{ Checks Proposed (reached from Current); True if it may be committed. }
function CheckKmsState(const Description: TKmsDescription; const Current, Proposed: TKmsState;
  AllowModeset: Boolean; out Outcome: TKmsCheckResult): Boolean;
{ A short description of a problem, for the kernel log. }
function KmsProblemText(Problem: TKmsProblem): PChar;

implementation

function Fail(out Outcome: TKmsCheckResult; Problem: TKmsProblem; ObjectIndex: LongInt): Boolean;
begin
  Outcome.Problem := Problem;
  Outcome.ObjectIndex := ObjectIndex;
  Result := False;
end;

function PlaneTakesFormat(const Plane: TKmsPlaneDescription; PixelFormat: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Plane.FormatCount - 1 do
    if Plane.Formats[Index] = PixelFormat then
      Exit(True);
  Result := False;
end;

function CheckPlane(const Description: TKmsDescription; const Proposed: TKmsState; Index: LongInt;
  out Outcome: TKmsCheckResult): Boolean;
var
  Plane: TKmsPlaneState;
  What: TKmsPlaneDescription;
begin
  Result := True;
  Plane := Proposed.Planes[Index];
  What := Description.Planes[Index];
  if (Plane.Framebuffer.Id = 0) and (Plane.Crtc = NoKmsCrtc) then
    Exit;
  if (Plane.Framebuffer.Id = 0) or (Plane.Crtc = NoKmsCrtc) then
    Exit(Fail(Outcome, KmsProblemPlaneHalfSet, Index));
  if (Plane.Crtc < 0) or (Plane.Crtc >= Description.CrtcCount) or
     ((What.PossibleCrtcs and (LongWord(1) shl Plane.Crtc)) = 0) then
    Exit(Fail(Outcome, KmsProblemPlaneCrtcNotPossible, Index));
  if not Proposed.Crtcs[Plane.Crtc].Enable then
    Exit(Fail(Outcome, KmsProblemPlaneOnDisabledCrtc, Index));
  if (Plane.SourceWidth = 0) or (Plane.SourceHeight = 0) then
    Exit(Fail(Outcome, KmsProblemEmptySource, Index));
  if (QWord(Plane.SourceX) + Plane.SourceWidth > QWord(Plane.Framebuffer.Width) shl 16) or
     (QWord(Plane.SourceY) + Plane.SourceHeight > QWord(Plane.Framebuffer.Height) shl 16) then
    Exit(Fail(Outcome, KmsProblemSourceOutsideFramebuffer, Index));
  if (Plane.CrtcWidth = 0) or (Plane.CrtcHeight = 0) then
    Exit(Fail(Outcome, KmsProblemEmptyDestination, Index));
  if ((What.MaximumWidth <> 0) and (Plane.CrtcWidth > What.MaximumWidth)) or
     ((What.MaximumHeight <> 0) and (Plane.CrtcHeight > What.MaximumHeight)) then
    Exit(Fail(Outcome, KmsProblemDestinationTooLarge, Index));
  if not What.CanScale and ((QWord(Plane.CrtcWidth) shl 16 <> Plane.SourceWidth) or
     (QWord(Plane.CrtcHeight) shl 16 <> Plane.SourceHeight)) then
    Exit(Fail(Outcome, KmsProblemScalingNotSupported, Index));
  if not PlaneTakesFormat(What, Plane.Framebuffer.PixelFormat) then
    Exit(Fail(Outcome, KmsProblemFormatNotSupported, Index));
end;

function CheckKmsState(const Description: TKmsDescription; const Current, Proposed: TKmsState;
  AllowModeset: Boolean; out Outcome: TKmsCheckResult): Boolean;
var
  Index: LongInt;
  Crtc: TKmsCrtcState;
  Connector: LongInt;
begin
  Outcome.Problem := KmsProblemNone;
  Outcome.ObjectIndex := -1;
  for Index := 0 to Description.PlaneCount - 1 do
    if not CheckPlane(Description, Proposed, Index, Outcome) then
      Exit(False);
  for Connector := 0 to Description.ConnectorCount - 1 do
  begin
    Index := Proposed.Connectors[Connector].Crtc;
    if Index = NoKmsCrtc then
      Continue;
    if (Index < 0) or (Index >= Description.CrtcCount) or
       ((Description.Connectors[Connector].PossibleCrtcs and (LongWord(1) shl Index)) = 0) then
      Exit(Fail(Outcome, KmsProblemConnectorCrtcNotPossible, Connector));
  end;
  for Index := 0 to Description.CrtcCount - 1 do
  begin
    Crtc := Proposed.Crtcs[Index];
    if Crtc.Active and not Crtc.Enable then
      Exit(Fail(Outcome, KmsProblemActiveWithoutEnable, Index));
    if Crtc.Enable and (Crtc.ModeBlob = 0) then
      Exit(Fail(Outcome, KmsProblemEnabledWithoutMode, Index));
    if Crtc.Enable and (ConnectorsOnCrtc(Description, Proposed, Index) = 0) then
      Exit(Fail(Outcome, KmsProblemEnabledWithoutConnectors, Index));
    if not Crtc.Enable and (ConnectorsOnCrtc(Description, Proposed, Index) <> 0) then
      Exit(Fail(Outcome, KmsProblemConnectorsOnDisabledCrtc, Index));
    if not AllowModeset and CrtcNeedsModeset(Description, Current, Proposed, Index) then
      Exit(Fail(Outcome, KmsProblemModesetNotAllowed, Index));
  end;
  Result := True;
end;

function KmsProblemText(Problem: TKmsProblem): PChar;
begin
  case Problem of
    KmsProblemNone: Result := 'none';
    KmsProblemPlaneHalfSet: Result := 'a plane with a framebuffer and no CRTC, or the other way round';
    KmsProblemPlaneCrtcNotPossible: Result := 'a plane on a CRTC it cannot serve';
    KmsProblemPlaneOnDisabledCrtc: Result := 'a plane on a disabled CRTC';
    KmsProblemEmptySource: Result := 'an empty source rectangle';
    KmsProblemSourceOutsideFramebuffer: Result := 'a source rectangle outside the framebuffer';
    KmsProblemEmptyDestination: Result := 'an empty destination rectangle';
    KmsProblemDestinationTooLarge: Result := 'a destination larger than the plane takes';
    KmsProblemScalingNotSupported: Result := 'scaling on a plane that cannot scale';
    KmsProblemFormatNotSupported: Result := 'a format the plane does not show';
    KmsProblemActiveWithoutEnable: Result := 'an active CRTC that is not enabled';
    KmsProblemEnabledWithoutMode: Result := 'an enabled CRTC without a mode';
    KmsProblemEnabledWithoutConnectors: Result := 'an enabled CRTC without connectors';
    KmsProblemConnectorsOnDisabledCrtc: Result := 'connectors on a disabled CRTC';
    KmsProblemConnectorCrtcNotPossible: Result := 'a connector on a CRTC its encoder cannot take';
    KmsProblemModesetNotAllowed: Result := 'a modeset without ALLOW_MODESET';
  else
    Result := 'unknown';
  end;
end;

end.
