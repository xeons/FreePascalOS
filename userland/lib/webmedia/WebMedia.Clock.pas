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
  A player's media clock, shared by its threads: libmedia's
  TPlaybackClock under a lock, over the monotonic clock in
  microseconds. The audio output sets it from what the device has
  played (audio is the master); without audio it runs by itself.
  Stalling stops it while playback waits for data, without the player
  being paused.
}
unit WebMedia.Clock;

{$mode objfpc}
{$H+}

interface

uses
  Media.PlaybackClock;

type
  TMediaClock = class
  private
    FLock: TRTLCriticalSection;
    FClock: TPlaybackClock;
    FWanted: Boolean;
    FStalled: Boolean;
    procedure Apply(Now: Int64);
  public
    constructor Create;
    destructor Destroy; override;
    class function SystemNow: Int64;
    { The media time now (microseconds). }
    function Now: Int64;
    procedure Synchronize(Media: Int64);
    { Playing as far as the player is concerned. }
    procedure SetPlaying(Value: Boolean);
    { Waiting for data: the clock holds still meanwhile. }
    procedure SetStalled(Value: Boolean);
    procedure SetSpeed(Value: Double);
    function Running: Boolean;
    function Playing: Boolean;
    function Stalled: Boolean;
  end;

implementation

uses
  SysUtils;

constructor TMediaClock.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FClock := TPlaybackClock.Create;
end;

destructor TMediaClock.Destroy;
begin
  FClock.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

class function TMediaClock.SystemNow: Int64;
begin
  Result := Int64(GetTickCount64) * 1000;
end;

function TMediaClock.Now: Int64;
begin
  EnterCriticalSection(FLock);
  Result := FClock.MediaTime(SystemNow);
  LeaveCriticalSection(FLock);
end;

procedure TMediaClock.Synchronize(Media: Int64);
begin
  EnterCriticalSection(FLock);
  FClock.Synchronize(Media, SystemNow);
  LeaveCriticalSection(FLock);
end;

{ Lock held. }
procedure TMediaClock.Apply(Now: Int64);
var
  Run: Boolean;
begin
  Run := FWanted and not FStalled;
  if Run and not FClock.Running then
    FClock.Start(Now)
  else if not Run and FClock.Running then
    FClock.Pause(Now);
end;

procedure TMediaClock.SetPlaying(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  FWanted := Value;
  Apply(SystemNow);
  LeaveCriticalSection(FLock);
end;

procedure TMediaClock.SetStalled(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  FStalled := Value;
  Apply(SystemNow);
  LeaveCriticalSection(FLock);
end;

procedure TMediaClock.SetSpeed(Value: Double);
begin
  EnterCriticalSection(FLock);
  FClock.SetSpeed(Value, SystemNow);
  LeaveCriticalSection(FLock);
end;

function TMediaClock.Running: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FClock.Running;
  LeaveCriticalSection(FLock);
end;

function TMediaClock.Playing: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FWanted;
  LeaveCriticalSection(FLock);
end;

function TMediaClock.Stalled: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FStalled;
  LeaveCriticalSection(FLock);
end;

end.
