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
  Where the picture goes in the video area: its shape (the video's
  display aspect, or the one chosen on the View menu) and its size by
  the video frame mode (half, normal or double size, fit inside the
  area, fill it cropping the edges, or stretched over it), centred; and
  the window size that shows the video at a zoom (Alt+1/2/3).

  Pixels throughout; plain logic, checked on the host (make apps-test).
}
unit MediaPlayer.VideoGeometry;

{$mode objfpc}
{$H+}

interface

type
  TFrameMode = (FrameHalf, FrameNormal, FrameDouble, FrameFit, FrameFill, FrameStretch);
  TAspectOverride = (AspectDefault, Aspect4By3, Aspect16By9, Aspect235By1, Aspect1By1);

  TPictureBox = record
    Left, Top, Width, Height: LongInt;
  end;

{ Width / height of the picture: the override's, else the display size
  the track names (DisplayWidth, DisplayHeight; 0 if none), else the
  coded size. }
function PictureAspect(Width, Height, DisplayWidth, DisplayHeight: LongInt; Override: TAspectOverride): Double;
{ The picture's place in an area AreaWidth x AreaHeight (it may reach
  past the area's edges: zoomed in, or filling). }
function PlacePicture(AreaWidth, AreaHeight, VideoWidth, VideoHeight: LongInt; Aspect: Double;
  Mode: TFrameMode): TPictureBox;
{ The picture's size at Zoom (1: a pixel a pixel), the width following
  the aspect. }
procedure ZoomedSize(VideoWidth, VideoHeight: LongInt; Aspect, Zoom: Double; out Width, Height: LongInt);
function AspectName(Override: TAspectOverride): string;
function FrameModeName(Mode: TFrameMode): string;

implementation

function PictureAspect(Width, Height, DisplayWidth, DisplayHeight: LongInt; Override: TAspectOverride): Double;
begin
  case Override of
    Aspect4By3: Exit(4 / 3);
    Aspect16By9: Exit(16 / 9);
    Aspect235By1: Exit(2.35);
    Aspect1By1: Exit(1);
  end;
  if (DisplayWidth > 0) and (DisplayHeight > 0) then
    Exit(DisplayWidth / DisplayHeight);
  if (Width > 0) and (Height > 0) then
    Exit(Width / Height);
  Result := 16 / 9;
end;

procedure ZoomedSize(VideoWidth, VideoHeight: LongInt; Aspect, Zoom: Double; out Width, Height: LongInt);
begin
  Height := Round(VideoHeight * Zoom);
  Width := Round(VideoHeight * Aspect * Zoom);
  if Height < 1 then
    Height := 1;
  if Width < 1 then
    Width := 1;
end;

function PlacePicture(AreaWidth, AreaHeight, VideoWidth, VideoHeight: LongInt; Aspect: Double;
  Mode: TFrameMode): TPictureBox;
var
  Scale: Double;
begin
  Result := Default(TPictureBox);
  if (AreaWidth <= 0) or (AreaHeight <= 0) or (VideoWidth <= 0) or (VideoHeight <= 0) or (Aspect <= 0) then
    Exit;
  case Mode of
    FrameHalf: ZoomedSize(VideoWidth, VideoHeight, Aspect, 0.5, Result.Width, Result.Height);
    FrameNormal: ZoomedSize(VideoWidth, VideoHeight, Aspect, 1, Result.Width, Result.Height);
    FrameDouble: ZoomedSize(VideoWidth, VideoHeight, Aspect, 2, Result.Width, Result.Height);
    FrameStretch:
      begin
        Result.Width := AreaWidth;
        Result.Height := AreaHeight;
      end;
  else
    begin
      { Fit touches the area from inside, Fill from outside. }
      if Mode = FrameFit then
      begin
        Scale := AreaHeight;
        if AreaWidth / Aspect < Scale then
          Scale := AreaWidth / Aspect;
      end
      else
      begin
        Scale := AreaHeight;
        if AreaWidth / Aspect > Scale then
          Scale := AreaWidth / Aspect;
      end;
      Result.Height := Round(Scale);
      Result.Width := Round(Scale * Aspect);
      { Rounding must not leave a one pixel seam where it should touch. }
      if (Mode = FrameFit) and (Abs(Result.Width - AreaWidth) <= 1) then
        Result.Width := AreaWidth;
      if (Mode = FrameFit) and (Abs(Result.Height - AreaHeight) <= 1) then
        Result.Height := AreaHeight;
      if Result.Width < 1 then
        Result.Width := 1;
      if Result.Height < 1 then
        Result.Height := 1;
    end;
  end;
  Result.Left := (AreaWidth - Result.Width) div 2;
  Result.Top := (AreaHeight - Result.Height) div 2;
end;

function AspectName(Override: TAspectOverride): string;
const
  Names: array[TAspectOverride] of string = ('Default', '4:3', '16:9', '2.35:1', '1:1');
begin
  Result := Names[Override];
end;

function FrameModeName(Mode: TFrameMode): string;
const
  Names: array[TFrameMode] of string = ('half', 'normal', 'double', 'fit', 'fill', 'stretch');
begin
  Result := Names[Mode];
end;

end.
