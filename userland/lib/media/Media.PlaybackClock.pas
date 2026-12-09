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
  The playback clock: the media time now, from an anchor (a media time
  and the system time it was true at) running at the playback speed.

  The audio, when there is any, sets the anchor each time it learns
  where the device has got to (Synchronize), so the clock follows what
  is heard and video frames follow it; between two of them the clock
  runs on the system's time. Without audio only Start, Pause and seeks
  set it. Pausing freezes it.

  Plain logic: the system time is given (microseconds, monotonic), so
  it is checked on the host (make media-test). The player keeps it
  behind a lock.
}
unit Media.PlaybackClock;

{$mode objfpc}
{$H+}

interface

type
  TPlaybackClock = class
  private
    FAnchorMedia: Int64;
    FAnchorSystem: Int64;
    FSpeed: Double;
    FRunning: Boolean;
  public
    constructor Create;
    { The media time at system time Now. }
    function MediaTime(Now: Int64): Int64;
    { The clock reads Media at system time Now (a seek, or the audio's
      position). }
    procedure Synchronize(Media, Now: Int64);
    procedure Start(Now: Int64);
    procedure Pause(Now: Int64);
    { Another speed (1: normal), from Now on. }
    procedure SetSpeed(Value: Double; Now: Int64);
    property Speed: Double read FSpeed;
    property Running: Boolean read FRunning;
  end;

implementation

constructor TPlaybackClock.Create;
begin
  inherited Create;
  FSpeed := 1;
end;

function TPlaybackClock.MediaTime(Now: Int64): Int64;
begin
  Result := FAnchorMedia;
  if FRunning and (Now > FAnchorSystem) then
    Result := FAnchorMedia + Round((Now - FAnchorSystem) * FSpeed);
end;

procedure TPlaybackClock.Synchronize(Media, Now: Int64);
begin
  FAnchorMedia := Media;
  FAnchorSystem := Now;
end;

procedure TPlaybackClock.Start(Now: Int64);
begin
  if FRunning then
    Exit;
  FAnchorSystem := Now;
  FRunning := True;
end;

procedure TPlaybackClock.Pause(Now: Int64);
begin
  if not FRunning then
    Exit;
  FAnchorMedia := MediaTime(Now);
  FAnchorSystem := Now;
  FRunning := False;
end;

procedure TPlaybackClock.SetSpeed(Value: Double; Now: Int64);
begin
  if Value <= 0 then
    Exit;
  FAnchorMedia := MediaTime(Now);
  FAnchorSystem := Now;
  FSpeed := Value;
end;

end.
