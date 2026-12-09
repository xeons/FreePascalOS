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
  The playback clock (Media.PlaybackClock) shared by the player's
  threads: the audio output sets it from what the device has played,
  the video presenter reads it to time frames, the window reads it for
  the seek bar and the time display. A lock keeps the readings whole;
  the system time is the monotonic clock.
}
unit MediaPlayer.SharedClock;

{$mode objfpc}
{$H+}

interface

uses
  Media.PlaybackClock;

type
  TSharedClock = class
  private
    FLock: TRTLCriticalSection;
    FClock: TPlaybackClock;
  public
    constructor Create;
    destructor Destroy; override;
    { Microseconds of the monotonic clock. }
    class function SystemNow: Int64;
    function Now: Int64;
    procedure Synchronize(Media: Int64);
    procedure Start;
    procedure Pause;
    procedure SetSpeed(Value: Double);
    function Speed: Double;
    function Running: Boolean;
  end;

implementation

uses
  Sys.Time;

constructor TSharedClock.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FClock := TPlaybackClock.Create;
end;

destructor TSharedClock.Destroy;
begin
  FClock.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

class function TSharedClock.SystemNow: Int64;
begin
  Result := Int64(MonotonicNanoseconds div 1000);
end;

function TSharedClock.Now: Int64;
begin
  EnterCriticalSection(FLock);
  Result := FClock.MediaTime(SystemNow);
  LeaveCriticalSection(FLock);
end;

procedure TSharedClock.Synchronize(Media: Int64);
begin
  EnterCriticalSection(FLock);
  FClock.Synchronize(Media, SystemNow);
  LeaveCriticalSection(FLock);
end;

procedure TSharedClock.Start;
begin
  EnterCriticalSection(FLock);
  FClock.Start(SystemNow);
  LeaveCriticalSection(FLock);
end;

procedure TSharedClock.Pause;
begin
  EnterCriticalSection(FLock);
  FClock.Pause(SystemNow);
  LeaveCriticalSection(FLock);
end;

procedure TSharedClock.SetSpeed(Value: Double);
begin
  EnterCriticalSection(FLock);
  FClock.SetSpeed(Value, SystemNow);
  LeaveCriticalSection(FLock);
end;

function TSharedClock.Speed: Double;
begin
  EnterCriticalSection(FLock);
  Result := FClock.Speed;
  LeaveCriticalSection(FLock);
end;

function TSharedClock.Running: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FClock.Running;
  LeaveCriticalSection(FLock);
end;

end.
