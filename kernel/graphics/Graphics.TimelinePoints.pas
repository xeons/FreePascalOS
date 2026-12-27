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
  The order of fences, and the points of a timeline sync object
  (docs/Graphics.md, "Fences, timelines and sync objects").

  Fences of one timeline signal in order of their sequence numbers, so
  whether one comes after another is a comparison of numbers; hardware
  keeps 32-bit numbers that wrap, which SequenceIsLater32 allows for.

  A timeline sync object is a 64-bit counter with points added in rising
  order, each a fence. Point N counts as signalled once its fence and
  every point before it have; waiting for N waits for the first point at
  or above N (a later point covers an earlier one that was never added).
  Signalled points at the front are pruned, their value kept as the
  timeline's SignaledValue. The points are nodes the caller allocates;
  the fences are opaque here (IsSignaled tells).

  No locking: the caller holds the sync object's lock. Pure logic,
  tested on the host (tools/GraphicsLogicTest).
}
unit Graphics.TimelinePoints;

{$mode objfpc}

interface

type
  PTimelinePoint = ^TTimelinePoint;
  TTimelinePoint = record
    Value: QWord;
    Fence: Pointer;
    Next: PTimelinePoint;
  end;

  TTimeline = record
    First: PTimelinePoint;
    Last: PTimelinePoint;
    { Every point up to here is known signalled (and pruned). }
    SignaledValue: QWord;
  end;

  TFenceSignaledQuery = function(Fence: Pointer): Boolean;

{ Whether sequence number A comes after B on one timeline. }
function SequenceIsLater(A, B: QWord): Boolean;
{ The same for 32-bit numbers that wrap around. }
function SequenceIsLater32(A, B: LongWord): Boolean;

procedure InitializeTimeline(out Timeline: TTimeline);
{ Adds Point (its Value and Fence set) at the end; False if its value is
  not above the last point's and the signalled value. }
function AddTimelinePoint(var Timeline: TTimeline; Point: PTimelinePoint): Boolean;
{ The highest point that is signalled, with every point before it. }
function LastSignaledPoint(const Timeline: TTimeline; IsSignaled: TFenceSignaledQuery): QWord;
{ The highest point added (signalled or not). }
function LastSubmittedPoint(const Timeline: TTimeline): QWord;
{ What waiting for Value waits for: the first point at or above it; nil
  when Value is signalled already (Signaled True) or no such point has
  been added yet (Signaled False). }
function FindTimelinePoint(const Timeline: TTimeline; Value: QWord; IsSignaled: TFenceSignaledQuery;
  out Signaled: Boolean): PTimelinePoint;
{ Takes the signalled points off the front (keeping their value) and
  returns them as a list (by Next) for the caller to free. }
function PruneTimeline(var Timeline: TTimeline; IsSignaled: TFenceSignaledQuery): PTimelinePoint;
{ Takes every point off (the sync object goes); returns them as a list. }
function TakeAllTimelinePoints(var Timeline: TTimeline): PTimelinePoint;

implementation

{ The differences wrap on purpose. }
{$push}
{$overflowchecks off}
{$rangechecks off}
function SequenceIsLater(A, B: QWord): Boolean;
begin
  Result := Int64(A - B) > 0;
end;

function SequenceIsLater32(A, B: LongWord): Boolean;
begin
  Result := LongInt(A - B) > 0;
end;
{$pop}

procedure InitializeTimeline(out Timeline: TTimeline);
begin
  Timeline.First := nil;
  Timeline.Last := nil;
  Timeline.SignaledValue := 0;
end;

function LastSubmittedPoint(const Timeline: TTimeline): QWord;
begin
  if Timeline.Last <> nil then
    Result := Timeline.Last^.Value
  else
    Result := Timeline.SignaledValue;
end;

function AddTimelinePoint(var Timeline: TTimeline; Point: PTimelinePoint): Boolean;
begin
  Result := Point^.Value > LastSubmittedPoint(Timeline);
  if not Result then
    Exit;
  Point^.Next := nil;
  if Timeline.Last = nil then
    Timeline.First := Point
  else
    Timeline.Last^.Next := Point;
  Timeline.Last := Point;
end;

function LastSignaledPoint(const Timeline: TTimeline; IsSignaled: TFenceSignaledQuery): QWord;
var
  Point: PTimelinePoint;
begin
  Result := Timeline.SignaledValue;
  Point := Timeline.First;
  while (Point <> nil) and IsSignaled(Point^.Fence) do
  begin
    Result := Point^.Value;
    Point := Point^.Next;
  end;
end;

function FindTimelinePoint(const Timeline: TTimeline; Value: QWord; IsSignaled: TFenceSignaledQuery;
  out Signaled: Boolean): PTimelinePoint;
begin
  Signaled := Value <= LastSignaledPoint(Timeline, IsSignaled);
  Result := nil;
  if Signaled then
    Exit;
  Result := Timeline.First;
  while (Result <> nil) and (Result^.Value < Value) do
    Result := Result^.Next;
end;

function PruneTimeline(var Timeline: TTimeline; IsSignaled: TFenceSignaledQuery): PTimelinePoint;
var
  Last: PTimelinePoint;
begin
  Result := nil;
  Last := nil;
  while (Timeline.First <> nil) and IsSignaled(Timeline.First^.Fence) do
  begin
    if Result = nil then
      Result := Timeline.First;
    Last := Timeline.First;
    Timeline.SignaledValue := Last^.Value;
    Timeline.First := Last^.Next;
  end;
  if Last <> nil then
    Last^.Next := nil;
  if Timeline.First = nil then
    Timeline.Last := nil;
end;

function TakeAllTimelinePoints(var Timeline: TTimeline): PTimelinePoint;
begin
  Result := Timeline.First;
  Timeline.First := nil;
  Timeline.Last := nil;
end;

end.
