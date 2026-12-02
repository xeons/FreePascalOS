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
  The KMS core's checks (Graphics.KmsChecks) on a pretend device with two
  CRTCs, a primary and a cursor plane for each, and two connectors, the
  second of which only CRTC 1 can drive: a good configuration, then one
  broken thing at a time.
}
unit KmsCheckTests;

{$mode objfpc}

interface

procedure RunKmsCheckTests;

implementation

uses
  SysUtils,
  Abi.Graphics,
  GraphicsTestSupport,
  Graphics.KmsState,
  Graphics.KmsChecks;

var
  Description: TKmsDescription;

procedure DescribeDevice;
var
  Index: Integer;
begin
  FillChar(Description, SizeOf(Description), 0);
  Description.CrtcCount := 2;
  Description.PlaneCount := 4;
  Description.ConnectorCount := 2;
  for Index := 0 to 3 do
  begin
    Description.Planes[Index].PossibleCrtcs := LongWord(1) shl (Index div 2);
    Description.Planes[Index].FormatCount := 2;
    Description.Planes[Index].Formats[0] := DrmFormatXrgb8888;
    Description.Planes[Index].Formats[1] := DrmFormatArgb8888;
    if Index mod 2 = 0 then
      Description.Planes[Index].Kind := KmsPlanePrimary
    else
    begin
      Description.Planes[Index].Kind := KmsPlaneCursor;
      Description.Planes[Index].MaximumWidth := 64;
      Description.Planes[Index].MaximumHeight := 64;
    end;
  end;
  Description.Connectors[0].PossibleCrtcs := 3;
  Description.Connectors[1].PossibleCrtcs := 2;
end;

procedure SetMode(var Crtc: TKmsCrtcState; Width, Height: Word);
begin
  FillChar(Crtc.Mode, SizeOf(Crtc.Mode), 0);
  Crtc.Mode.Hdisplay := Width;
  Crtc.Mode.Vdisplay := Height;
  Crtc.Mode.Htotal := Width + 160;
  Crtc.Mode.Vtotal := Height + 45;
  Crtc.Mode.Clock := 65000;
  Crtc.ModeBlob := 100 + Width;
  Crtc.Enable := True;
  Crtc.Active := True;
end;

procedure ShowPlane(var Plane: TKmsPlaneState; Crtc: LongInt; Width, Height: LongWord);
begin
  Plane.Crtc := Crtc;
  Plane.Framebuffer.Id := 50;
  Plane.Framebuffer.Width := Width;
  Plane.Framebuffer.Height := Height;
  Plane.Framebuffer.PixelFormat := DrmFormatXrgb8888;
  Plane.CrtcX := 0;
  Plane.CrtcY := 0;
  Plane.CrtcWidth := Width;
  Plane.CrtcHeight := Height;
  Plane.SourceX := 0;
  Plane.SourceY := 0;
  Plane.SourceWidth := Width shl 16;
  Plane.SourceHeight := Height shl 16;
end;

{ CRTC 0 at 1024x768 on connector 0, its primary plane and a cursor. }
procedure GoodState(out State: TKmsState);
begin
  InitializeKmsState(State);
  SetMode(State.Crtcs[0], 1024, 768);
  State.Connectors[0].Crtc := 0;
  ShowPlane(State.Planes[0], 0, 1024, 768);
  ShowPlane(State.Planes[1], 0, 64, 64);
end;

procedure Expect(const Current, Proposed: TKmsState; AllowModeset: Boolean; Problem: TKmsProblem;
  const What: string);
var
  Outcome: TKmsCheckResult;
  Accepted: Boolean;
begin
  Accepted := CheckKmsState(Description, Current, Proposed, AllowModeset, Outcome);
  if Problem = KmsProblemNone then
    Check(Accepted, What + ': refused for ' + KmsProblemText(Outcome.Problem))
  else
    Check(not Accepted and (Outcome.Problem = Problem), What + ': ' + KmsProblemText(Outcome.Problem) +
      ', expected ' + KmsProblemText(Problem));
end;

procedure RunKmsCheckTests;
var
  Off: TKmsState;
  Good: TKmsState;
  Bad: TKmsState;
begin
  DescribeDevice;
  InitializeKmsState(Off);
  GoodState(Good);
  Expect(Off, Off, False, KmsProblemNone, 'everything off');
  Expect(Off, Good, True, KmsProblemNone, 'a mode with a plane and a cursor');
  Expect(Off, Good, False, KmsProblemModesetNotAllowed, 'the same without ALLOW_MODESET');
  Expect(Good, Good, False, KmsProblemNone, 'a flip that changes no mode');
  Check(CrtcNeedsModeset(Description, Off, Good, 0), 'turning a CRTC on is a modeset');
  Check(not CrtcNeedsModeset(Description, Good, Good, 0), 'keeping it on is not');

  Bad := Good;
  Bad.Planes[0].Crtc := NoKmsCrtc;
  Expect(Good, Bad, True, KmsProblemPlaneHalfSet, 'a framebuffer without a CRTC');
  Bad := Good;
  Bad.Planes[0].Framebuffer.Id := 0;
  Expect(Good, Bad, True, KmsProblemPlaneHalfSet, 'a CRTC without a framebuffer');
  Bad := Good;
  Bad.Planes[2] := Bad.Planes[0];
  Expect(Good, Bad, True, KmsProblemPlaneCrtcNotPossible, 'CRTC 1''s plane on CRTC 0');
  Bad := Good;
  ShowPlane(Bad.Planes[2], 1, 800, 600);
  Expect(Good, Bad, True, KmsProblemPlaneOnDisabledCrtc, 'a plane on a disabled CRTC');
  Bad := Good;
  Bad.Planes[0].SourceWidth := 1023 shl 16;
  Expect(Good, Bad, True, KmsProblemScalingNotSupported, 'a source a pixel narrower than shown');
  Bad := Good;
  Bad.Planes[0].SourceX := 10 shl 16;
  Bad.Planes[0].SourceWidth := 1024 shl 16;
  Expect(Good, Bad, True, KmsProblemSourceOutsideFramebuffer, 'a source past the framebuffer''s edge');
  Bad := Good;
  Bad.Planes[0].SourceHeight := 0;
  Expect(Good, Bad, True, KmsProblemEmptySource, 'an empty source');
  Bad := Good;
  Bad.Planes[0].CrtcWidth := 0;
  Expect(Good, Bad, True, KmsProblemEmptyDestination, 'an empty destination');
  Bad := Good;
  ShowPlane(Bad.Planes[1], 0, 128, 128);
  Expect(Good, Bad, True, KmsProblemDestinationTooLarge, 'a 128x128 cursor');
  Bad := Good;
  Bad.Planes[0].Framebuffer.PixelFormat := DrmFormatRgb565;
  Expect(Good, Bad, True, KmsProblemFormatNotSupported, 'a format the plane does not show');
  Bad := Good;
  Bad.Crtcs[0].Enable := False;
  Bad.Planes[0].Crtc := NoKmsCrtc;
  Bad.Planes[0].Framebuffer.Id := 0;
  Bad.Planes[1].Crtc := NoKmsCrtc;
  Bad.Planes[1].Framebuffer.Id := 0;
  Expect(Good, Bad, True, KmsProblemActiveWithoutEnable, 'active but not enabled');
  Bad.Crtcs[0].Active := False;
  Expect(Good, Bad, True, KmsProblemConnectorsOnDisabledCrtc, 'a connector left on a disabled CRTC');
  Bad.Connectors[0].Crtc := NoKmsCrtc;
  Expect(Good, Bad, True, KmsProblemNone, 'everything turned off');
  Bad := Good;
  Bad.Crtcs[0].ModeBlob := 0;
  Expect(Good, Bad, True, KmsProblemEnabledWithoutMode, 'enabled without a mode');
  Bad := Good;
  Bad.Connectors[0].Crtc := NoKmsCrtc;
  Expect(Good, Bad, True, KmsProblemEnabledWithoutConnectors, 'enabled without a connector');
  Bad := Good;
  Bad.Connectors[1].Crtc := 0;
  Expect(Good, Bad, True, KmsProblemConnectorCrtcNotPossible, 'connector 1 on CRTC 0');
  Bad := Good;
  SetMode(Bad.Crtcs[1], 800, 600);
  Bad.Connectors[1].Crtc := 1;
  ShowPlane(Bad.Planes[2], 1, 800, 600);
  Expect(Good, Bad, True, KmsProblemNone, 'a second monitor on CRTC 1');
  Expect(Good, Bad, False, KmsProblemModesetNotAllowed, 'the second monitor without ALLOW_MODESET');
  SetMode(Bad.Crtcs[0], 800, 600);
  ShowPlane(Bad.Planes[0], 0, 800, 600);
  Check(CrtcNeedsModeset(Description, Good, Bad, 0), 'a new mode is a modeset');
  CheckNumber(ModeRefreshMillihertz(Good.Crtcs[0].Mode), 65000000000 div ((1024 + 160) * (768 + 45)),
    'the refresh rate of the mode');
end;

end.
