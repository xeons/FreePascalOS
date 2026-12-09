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
  Seeking arithmetic for a player: the time under a point of a seek bar
  and the point of a time, steps forward and back kept within the
  media, and the length of one video frame.
}
unit Media.SeekPositions;

{$mode objfpc}
{$H+}

interface

uses
  Media.Packets;

{ The time at Offset pixels along a bar Length pixels long showing
  Duration (both microseconds); clamped to 0..Duration. }
function TimeAtOffset(Offset, Length: LongInt; Duration: Int64): Int64;
{ The pixel along a bar Length long where Time falls (0..Length). }
function OffsetOfTime(Time, Duration: Int64; Length: LongInt): LongInt;
{ Current moved by Step (negative: back), within 0..Duration (Duration
  below 0: not known, only 0 bounds it). }
function SteppedTime(Current, Step, Duration: Int64): Int64;
{ One frame of Track in microseconds: from its frame rate, else
  Fallback. }
function FrameDurationOf(Track: TMediaTrack; Fallback: Int64): Int64;
{ Where playback resumes when a remembered position is Remembered: 0
  near the start or the end (within Margin), else Remembered. }
function ResumePosition(Remembered, Duration, Margin: Int64): Int64;

implementation

function TimeAtOffset(Offset, Length: LongInt; Duration: Int64): Int64;
begin
  if (Length <= 0) or (Duration <= 0) or (Offset <= 0) then
    Exit(0);
  if Offset >= Length then
    Exit(Duration);
  Result := ScaleTime(Offset, Duration, Length);
end;

function OffsetOfTime(Time, Duration: Int64; Length: LongInt): LongInt;
begin
  if (Duration <= 0) or (Time <= 0) or (Length <= 0) then
    Exit(0);
  if Time >= Duration then
    Exit(Length);
  Result := LongInt(ScaleTime(Time, Length, Duration));
end;

function SteppedTime(Current, Step, Duration: Int64): Int64;
begin
  Result := Current + Step;
  if (Duration >= 0) and (Result > Duration) then
    Result := Duration;
  if Result < 0 then
    Result := 0;
end;

function FrameDurationOf(Track: TMediaTrack; Fallback: Int64): Int64;
begin
  Result := Fallback;
  if (Track <> nil) and (Track.FrameRateNumerator > 0) and (Track.FrameRateDenominator > 0) then
    Result := ScaleTime(1000000, Track.FrameRateDenominator, Track.FrameRateNumerator);
  if Result <= 0 then
    Result := Fallback;
end;

function ResumePosition(Remembered, Duration, Margin: Int64): Int64;
begin
  Result := Remembered;
  if Remembered < Margin then
    Exit(0);
  if (Duration > 0) and (Remembered > Duration - Margin) then
    Result := 0;
end;

end.
