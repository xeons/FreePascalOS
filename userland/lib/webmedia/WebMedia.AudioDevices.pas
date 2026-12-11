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
  Where the players' sound goes: an audio stream of the system's
  output (each its own format and volume, mixed by the kernel with
  everything else that plays). The streams come from a provider
  (WebMedia.SystemAudio over libaudio on the system); without one, or
  when it has none left, a player plays silently on the system clock.
}
unit WebMedia.AudioDevices;

{$mode objfpc}
{$H+}

interface

type
  TMediaAudioStream = class
  public
    { 32-bit float samples, interleaved; False if refused. }
    function SetFormat(Rate, Channels: LongInt): Boolean; virtual; abstract;
    { Writes everything (waits while the stream's queue is full). }
    function Write(Data: Pointer; ByteCount: PtrUInt): Boolean; virtual; abstract;
    { Bytes written and not yet mixed. }
    function QueuedBytes: Int64; virtual; abstract;
    { Microseconds from mixing to being heard. }
    function LatencyMicroseconds: Int64; virtual; abstract;
    procedure Pause(Paused: Boolean); virtual; abstract;
    { Drops what is queued. }
    procedure Discard; virtual; abstract;
    { 0-100. }
    procedure SetVolume(Percent: LongInt); virtual; abstract;
  end;

  TMediaAudioProvider = class
  public
    { A stream for one player, nil when there is none. }
    function Acquire: TMediaAudioStream; virtual; abstract;
    { The player is done with Stream. }
    procedure Release(Stream: TMediaAudioStream); virtual; abstract;
  end;

var
  MediaAudioProvider: TMediaAudioProvider = nil;

function AcquireAudioStream: TMediaAudioStream;
procedure ReleaseAudioStream(Stream: TMediaAudioStream);

implementation

function AcquireAudioStream: TMediaAudioStream;
begin
  Result := nil;
  if MediaAudioProvider <> nil then
    Result := MediaAudioProvider.Acquire;
end;

procedure ReleaseAudioStream(Stream: TMediaAudioStream);
begin
  if (Stream <> nil) and (MediaAudioProvider <> nil) then
    MediaAudioProvider.Release(Stream);
end;

end.
