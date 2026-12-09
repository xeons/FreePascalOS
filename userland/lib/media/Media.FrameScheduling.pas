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
  When to show a decoded video frame, against the playback clock (the
  audio's, or the system's when there is no audio).

  A frame earlier than the clock by more than Tolerance waits (no more
  than MaximumWait at a time, so a seek or a pause is noticed); one
  within it is presented. A late frame is dropped when the frame after
  it is due already (the decoder is behind: showing it would only make
  the next later), but never more than MaximumConsecutiveDrops in a row,
  so a slow machine still shows a picture now and then; a late frame
  whose successor is not yet due is presented. The counters are what
  the player's information panel shows.

  Plain logic against the times it is given (checked on the host, make
  media-test).
}
unit Media.FrameScheduling;

{$mode objfpc}
{$H+}

interface

type
  TFrameDecision = (FramePresent, FrameWait, FrameDrop);

  TFrameScheduler = class
  private
    FTolerance: Int64;
    FMaximumWait: Int64;
    FMaximumConsecutiveDrops: LongInt;
    FConsecutiveDrops: LongInt;
    FPresented: Int64;
    FDropped: Int64;
    FLastLateness: Int64;
  public
    constructor Create;
    { What to do with a frame due at FrameTime, the one after it due at
      NextFrameTime (NoTimestamp: not decoded yet), the clock at Clock
      (all microseconds). FrameWait gives how long in Wait. The
      counters follow FramePresent and FrameDrop. }
    function Decide(FrameTime, NextFrameTime, Clock: Int64; out Wait: Int64): TFrameDecision;
    { Starting again (a new file); the counters to 0. }
    procedure Reset;
    { After a seek: the run of drops ends, the counters stay. }
    procedure Restart;
    property Tolerance: Int64 read FTolerance write FTolerance;
    property MaximumWait: Int64 read FMaximumWait write FMaximumWait;
    property MaximumConsecutiveDrops: LongInt read FMaximumConsecutiveDrops write FMaximumConsecutiveDrops;
    property Presented: Int64 read FPresented;
    property Dropped: Int64 read FDropped;
    { How late (positive) or early the last frame presented was. }
    property LastLateness: Int64 read FLastLateness;
  end;

implementation

uses
  Media.Packets;

constructor TFrameScheduler.Create;
begin
  inherited Create;
  FTolerance := 4000;
  FMaximumWait := 20000;
  FMaximumConsecutiveDrops := 7;
end;

procedure TFrameScheduler.Reset;
begin
  FConsecutiveDrops := 0;
  FPresented := 0;
  FDropped := 0;
  FLastLateness := 0;
end;

procedure TFrameScheduler.Restart;
begin
  FConsecutiveDrops := 0;
end;

function TFrameScheduler.Decide(FrameTime, NextFrameTime, Clock: Int64; out Wait: Int64): TFrameDecision;
begin
  Wait := 0;
  if (FrameTime <> NoTimestamp) and (FrameTime - Clock > FTolerance) then
  begin
    Wait := FrameTime - Clock;
    if Wait > FMaximumWait then
      Wait := FMaximumWait;
    Exit(FrameWait);
  end;
  if (FrameTime <> NoTimestamp) and (NextFrameTime <> NoTimestamp) and (NextFrameTime <= Clock) and
     (FConsecutiveDrops < FMaximumConsecutiveDrops) then
  begin
    Inc(FConsecutiveDrops);
    Inc(FDropped);
    Exit(FrameDrop);
  end;
  FConsecutiveDrops := 0;
  Inc(FPresented);
  if FrameTime <> NoTimestamp then
    FLastLateness := Clock - FrameTime;
  Result := FramePresent;
end;

end.
