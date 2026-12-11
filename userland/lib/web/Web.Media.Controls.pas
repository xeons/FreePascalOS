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
  The native media controls (HTML 4.8.11.13, the controls attribute):
  what they show, where their parts are and what is under a point. The
  platform script (platform/79-media-controls.js) keeps the state from
  the element and the pointer (natives.mediaControls), the painter
  draws it (Web.Paint.MediaControls) and hit tests go through the same
  geometry, so what is drawn is what is clicked.

  The parts, in CSS px of the element's content box: a bar 40 px high
  along the bottom of a video (a floating rounded bar 6 px in from the
  edges when the video is big enough), filling an audio element; in it
  the play button, the seek bar (played and buffered), the time, the
  mute button, the volume bar and the fullscreen button, the less
  important ones left out as the bar gets narrow. A paused video big
  enough has a round play button in the middle of its picture.
}
unit Web.Media.Controls;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom;

type
  TMediaControlPart = (PartNone, PartPicture, PartBar, PartPlay, PartSeek, PartTime, PartMute, PartVolume,
    PartFullscreen, PartCenterPlay);

  { What the native controls show. }
  TMediaControlsState = record
    Shown: Boolean;
    Playing: Boolean;
    Position, Duration: Double;
    BufferedEnd: Double;
    Volume: Double;
    Muted: Boolean;
    HasAudio: Boolean;
    Fullscreen: Boolean;
    { The part under the pointer (Ord of TMediaControlPart). }
    HoverPart: Integer;
    { The bar is shown (the pointer is over the element, it has the
      focus, or it is paused). }
    BarVisible: Boolean;
    { The part being dragged (the seek or volume bar), Ord; 0: none. }
    DragPart: Integer;
    { The element has the focus (a ring around the hovered part). }
    Focused: Boolean;
  end;

  TMediaControlRectangle = record
    Left, Top, Width, Height: Single;
    Shown: Boolean;
  end;

  TMediaControlsGeometry = record
    Parts: array[TMediaControlPart] of TMediaControlRectangle;
    { What the time part says. }
    TimeText: string;
  end;

  { The controls' state of an element (Web.Media.Elements answers):
    False when it has no media session yet. }
  TMediaControlsLookup = function(Element: TElement; out State: TMediaControlsState): Boolean;

const
  MediaBarHeight = 40;
  MediaButtonSize = 32;
  { The seek and volume bars' tracks keep this far from their ends (the
    thumb's radius). }
  MediaTrackInset = 6;
  { An audio element with controls: Firefox's size. }
  AudioControlsWidth = 300;
  AudioControlsHeight = 40;

var
  MediaControlsLookup: TMediaControlsLookup = nil;

{ The default state: paused at the start, nothing known. }
function DefaultMediaControlsState: TMediaControlsState;
{ The state to draw for Element: its session's, else the default. }
function MediaControlsStateOf(Element: TElement): TMediaControlsState;
{ "1:23 / 4:56" ("1:02:03" past an hour; the position alone for an
  unknown or endless duration). }
function MediaTimeText(Position, Duration: Double): string;
function MediaControlsGeometry(Width, Height: Single; IsVideo: Boolean;
  const State: TMediaControlsState): TMediaControlsGeometry;
{ The part at (X, Y) of the content box, and for the seek and volume
  bars how far along the track (0 to 1) X is. }
function MediaControlPartAt(const Geometry: TMediaControlsGeometry; X, Y: Single;
  out Fraction: Double): TMediaControlPart;
function TrackFraction(const Part: TMediaControlRectangle; X: Single): Double;

implementation

uses
  SysUtils,
  Math,
  Web.Text.FontInstances;

const
  { A video's bar floats this far from the edges when the video is at
    least FloatingMinimum wide and high. }
  BarMargin = 6;
  FloatingMinimumWidth = 200;
  FloatingMinimumHeight = 90;
  BarPadding = 4;
  PartGap = 4;
  VolumeWidth = 64;
  CenterPlaySize = 64;

function DefaultMediaControlsState: TMediaControlsState;
begin
  Result := Default(TMediaControlsState);
  Result.Shown := True;
  Result.Duration := NaN;
  Result.Volume := 1;
  Result.HasAudio := True;
  Result.HoverPart := Ord(PartNone);
  Result.BarVisible := True;
end;

function MediaControlsStateOf(Element: TElement): TMediaControlsState;
begin
  if not Assigned(MediaControlsLookup) or not MediaControlsLookup(Element, Result) then
    Result := DefaultMediaControlsState;
end;

function ClockText(Seconds: Double; WithHours: Boolean): string;
var
  Whole, Hours, Minutes, Rest: Int64;
begin
  if IsNan(Seconds) or IsInfinite(Seconds) or (Seconds < 0) then
    Seconds := 0;
  Whole := Trunc(Seconds);
  Hours := Whole div 3600;
  Minutes := (Whole div 60) mod 60;
  Rest := Whole mod 60;
  if WithHours then
    Result := Format('%d:%.2d:%.2d', [Hours, Minutes, Rest])
  else
    Result := Format('%d:%.2d', [Whole div 60, Rest]);
end;

function MediaTimeText(Position, Duration: Double): string;
var
  WithHours: Boolean;
begin
  if IsNan(Duration) or IsInfinite(Duration) then
  begin
    WithHours := not IsNan(Position) and (Position >= 3600);
    Exit(ClockText(Position, WithHours));
  end;
  WithHours := Duration >= 3600;
  Result := ClockText(Position, WithHours) + ' / ' + ClockText(Duration, WithHours);
end;

function Rectangle(Left, Top, Width, Height: Single): TMediaControlRectangle;
begin
  Result.Left := Left;
  Result.Top := Top;
  Result.Width := Width;
  Result.Height := Height;
  Result.Shown := (Width > 0) and (Height > 0);
end;

function TimeTextWidth(const Text: string): Single;
begin
  Result := ControlTextFont.MeasureText(Text, 1, Length(Text));
end;

function MediaControlsGeometry(Width, Height: Single; IsVideo: Boolean;
  const State: TMediaControlsState): TMediaControlsGeometry;
var
  Bar: TMediaControlRectangle;
  Left, Right, Middle, TimeWidth: Single;
  Part: TMediaControlPart;
begin
  for Part := Low(TMediaControlPart) to High(TMediaControlPart) do
    Result.Parts[Part] := Rectangle(0, 0, 0, 0);
  Result.TimeText := MediaTimeText(State.Position, State.Duration);
  if (Width <= 0) or (Height <= 0) then
    Exit;
  if IsVideo then
    Result.Parts[PartPicture] := Rectangle(0, 0, Width, Height);
  if IsVideo and (Width >= FloatingMinimumWidth) and (Height >= FloatingMinimumHeight) then
    Bar := Rectangle(BarMargin, Height - BarMargin - MediaBarHeight, Width - 2 * BarMargin, MediaBarHeight)
  else if IsVideo then
    Bar := Rectangle(0, Max(0, Height - MediaBarHeight), Width, Min(Height, MediaBarHeight))
  else
    Bar := Rectangle(0, 0, Width, Height);
  if IsVideo and not State.Playing and (Width >= 2 * CenterPlaySize) and
     (Height >= 2 * CenterPlaySize + MediaBarHeight) then
    Result.Parts[PartCenterPlay] := Rectangle((Width - CenterPlaySize) / 2, (Bar.Top - CenterPlaySize) / 2,
      CenterPlaySize, CenterPlaySize);
  if IsVideo and not State.BarVisible then
    Exit;
  Result.Parts[PartBar] := Bar;
  Middle := Bar.Top + Bar.Height / 2;
  Left := Bar.Left + BarPadding;
  Right := Bar.Left + Bar.Width - BarPadding;
  if Right - Left < MediaButtonSize then
    Exit;
  Result.Parts[PartPlay] := Rectangle(Left, Middle - MediaButtonSize / 2, MediaButtonSize, MediaButtonSize);
  Left := Left + MediaButtonSize + PartGap;
  if IsVideo and (Bar.Width >= 160) then
  begin
    Right := Right - MediaButtonSize;
    Result.Parts[PartFullscreen] := Rectangle(Right, Middle - MediaButtonSize / 2, MediaButtonSize,
      MediaButtonSize);
    Right := Right - PartGap;
  end;
  if State.HasAudio and (Bar.Width >= 300) then
  begin
    Right := Right - VolumeWidth;
    Result.Parts[PartVolume] := Rectangle(Right, Middle - MediaButtonSize / 2, VolumeWidth, MediaButtonSize);
  end;
  if State.HasAudio and (Bar.Width >= 120) then
  begin
    Right := Right - MediaButtonSize;
    Result.Parts[PartMute] := Rectangle(Right, Middle - MediaButtonSize / 2, MediaButtonSize, MediaButtonSize);
    Right := Right - PartGap;
  end;
  if Bar.Width >= 220 then
  begin
    TimeWidth := Ceil(TimeTextWidth(Result.TimeText)) + 2 * PartGap;
    if Right - Left - TimeWidth >= 48 then
    begin
      Right := Right - TimeWidth;
      Result.Parts[PartTime] := Rectangle(Right, Middle - MediaButtonSize / 2, TimeWidth, MediaButtonSize);
      Right := Right - PartGap;
    end;
  end;
  if Right - Left >= 2 * MediaTrackInset + 12 then
    Result.Parts[PartSeek] := Rectangle(Left, Middle - MediaButtonSize / 2, Right - Left, MediaButtonSize);
end;

function Inside(const Part: TMediaControlRectangle; X, Y: Single): Boolean;
begin
  Result := Part.Shown and (X >= Part.Left) and (X < Part.Left + Part.Width) and (Y >= Part.Top) and
    (Y < Part.Top + Part.Height);
end;

function TrackFraction(const Part: TMediaControlRectangle; X: Single): Double;
var
  Travel: Single;
begin
  Travel := Part.Width - 2 * MediaTrackInset;
  if Travel <= 0 then
    Exit(0);
  Result := EnsureRange((X - Part.Left - MediaTrackInset) / Travel, 0, 1);
end;

function MediaControlPartAt(const Geometry: TMediaControlsGeometry; X, Y: Single;
  out Fraction: Double): TMediaControlPart;
const
  Order: array[0..7] of TMediaControlPart = (PartPlay, PartSeek, PartTime, PartMute, PartVolume, PartFullscreen,
    PartBar, PartCenterPlay);
var
  Index: Integer;
begin
  Fraction := 0;
  for Index := Low(Order) to High(Order) do
    if Inside(Geometry.Parts[Order[Index]], X, Y) then
    begin
      Result := Order[Index];
      if Result in [PartSeek, PartVolume] then
        Fraction := TrackFraction(Geometry.Parts[Result], X);
      Exit;
    end;
  if Inside(Geometry.Parts[PartPicture], X, Y) then
    Exit(PartPicture);
  Result := PartNone;
end;

end.
