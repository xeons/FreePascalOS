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

{ Animated images (GIF, APNG, WebP): each frame the layout's images and
  its frames' show the frame due (Web.Paint.AnimatedImages), which
  damages just where they are drawn; a timer brings the next frame when
  one is due. A hidden view does not get this far (RenderFrameSteps),
  and an animation the last paint did not draw waits until one does:
  Paint asks for a frame then. }

procedure TWebEngineView.AdvanceImageAnimations;
var
  NextDue: Int64;
begin
  NextDue := -1;
  FLayout.AdvanceImageAnimations(GetTickCount64, FReducedMotion, NextDue);
  if NextDue < 0 then
    Exit;
  FImageFrameTimer.Enabled := False;
  FImageFrameTimer.Interval := Max(1, NextDue);
  FImageFrameTimer.Enabled := True;
end;

procedure TWebEngineView.ImageFrameTimerFired(Sender: TTimer);
begin
  FImageFrameTimer.Enabled := False;
  RequestFrame;
end;
