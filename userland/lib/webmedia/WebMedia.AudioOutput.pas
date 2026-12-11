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
  A player's sound: decoded chunks (libmedia's TAudioDecodeAhead) to an
  audio stream, the media clock following what is heard (the Media
  Player's way: after each write the clock is the end of what was
  written less what the stream still holds and its latency).

  Without a stream (none to be had, or the host's tests) it plays
  silently: chunks are let go as the clock, then running by itself,
  passes them, so decoding and the end of the media keep their timing.

  A seek empties the stream and drops chunks up to the decoder's flush;
  after it, what lies before the seek target is cut off (the decoder
  started at the packet before). While the source has nothing for it
  the output is starving: the player stalls the clock. Pausing pauses
  the stream; a paused output after a seek still writes its first
  chunks, so playing starts at once.
}
unit WebMedia.AudioOutput;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Frames,
  Media.AudioConversion,
  Media.AudioDecodeAhead,
  WebMedia.Clock,
  WebMedia.AudioDevices;

type
  TMediaAudioOutput = class(TThread)
  private
    FSource: TAudioDecodeAhead;
    FClock: TMediaClock;
    FStream: TMediaAudioStream;
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FPlaying: Boolean;
    FWaitingForFlush: Boolean;
    FSeekTarget: Int64;
    FPrimed: Boolean;
    FEnded: Boolean;
    FStarving: Boolean;
    FSpeed: Double;
    FVolume: Double;
    FMuted: Boolean;
    FConverter: TAudioConverter;
    FRate, FChannels, FStreamRate, FOutputChannels: LongInt;
    FHeld: TDecodedAudio;
    FHolding: Boolean;
    FLastEnd: Int64;
    procedure Configure(Rate, Channels: LongInt);
    procedure WriteChunk(const Chunk: TDecodedAudio);
    procedure SynchronizeClock(EndTime: Int64);
    procedure ApplyVolume;
    procedure SetStarving(Value: Boolean);
    function StreamHeldMicroseconds: Int64;
    procedure PlaySilently;
    procedure PlayToStream;
    function TakeChunk(out Chunk: TDecodedAudio; Milliseconds: LongInt): Boolean;
  protected
    procedure Execute; override;
  public
    { Stream may be nil (silent); it is the caller's. Starts paused. }
    constructor Create(Source: TAudioDecodeAhead; Clock: TMediaClock; Stream: TMediaAudioStream);
    destructor Destroy; override;
    procedure SetPlaying(Value: Boolean);
    { A seek to Target (microseconds) was asked for. }
    procedure BeginSeek(Target: Int64);
    procedure SetSpeed(Value: Double);
    procedure SetVolume(Volume: Double; Muted: Boolean);
    procedure Stop;
    { Microseconds of sound ready to play (decoded and in the stream). }
    function ReadyMicroseconds: Int64;
    { The first chunk after the last seek (or the start) is in. }
    function Primed: Boolean;
    function Starving: Boolean;
    { The end came and everything was heard. }
    function Ended: Boolean;
    function HasStream: Boolean;
  end;

implementation

uses
  Math,
  Media.Packets,
  Media.PacketQueues;

const
  MinimumStreamRate = 8000;
  MaximumStreamRate = 192000;
  MaximumStreamChannels = 8;
  { The stream holding less than this is about to run dry. }
  StarvingMicroseconds = 30000;

constructor TMediaAudioOutput.Create(Source: TAudioDecodeAhead; Clock: TMediaClock; Stream: TMediaAudioStream);
begin
  FSource := Source;
  FClock := Clock;
  FStream := Stream;
  FSpeed := 1;
  FVolume := 1;
  FSeekTarget := 0;
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  if FStream <> nil then
    FStream.Pause(True);
  inherited Create(False);
end;

destructor TMediaAudioOutput.Destroy;
begin
  Stop;
  WaitFor;
  FConverter.Free;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TMediaAudioOutput.Stop;
begin
  Terminate;
  if FStream <> nil then
    FStream.Discard;
  RTLEventSetEvent(FWake);
end;

function TMediaAudioOutput.HasStream: Boolean;
begin
  Result := FStream <> nil;
end;

procedure TMediaAudioOutput.SetPlaying(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  FPlaying := Value;
  LeaveCriticalSection(FLock);
  if FStream <> nil then
    FStream.Pause(not Value);
  RTLEventSetEvent(FWake);
end;

procedure TMediaAudioOutput.BeginSeek(Target: Int64);
begin
  EnterCriticalSection(FLock);
  FWaitingForFlush := True;
  FSeekTarget := Target;
  FPrimed := False;
  FEnded := False;
  FHolding := False;
  LeaveCriticalSection(FLock);
  if FStream <> nil then
    FStream.Discard;
  RTLEventSetEvent(FWake);
end;

procedure TMediaAudioOutput.SetSpeed(Value: Double);
begin
  EnterCriticalSection(FLock);
  FSpeed := Value;
  LeaveCriticalSection(FLock);
end;

procedure TMediaAudioOutput.ApplyVolume;
begin
  if FStream = nil then
    Exit;
  if FMuted then
    FStream.SetVolume(0)
  else
    FStream.SetVolume(Round(FVolume * 100));
end;

procedure TMediaAudioOutput.SetVolume(Volume: Double; Muted: Boolean);
begin
  EnterCriticalSection(FLock);
  FVolume := Volume;
  FMuted := Muted;
  LeaveCriticalSection(FLock);
  ApplyVolume;
end;

procedure TMediaAudioOutput.SetStarving(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  FStarving := Value;
  LeaveCriticalSection(FLock);
end;

function TMediaAudioOutput.Starving: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FStarving;
  LeaveCriticalSection(FLock);
end;

function TMediaAudioOutput.Primed: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FPrimed;
  LeaveCriticalSection(FLock);
end;

function TMediaAudioOutput.Ended: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FEnded;
  LeaveCriticalSection(FLock);
end;

function TMediaAudioOutput.StreamHeldMicroseconds: Int64;
begin
  Result := 0;
  if (FStream = nil) or (FRate <= 0) or (FOutputChannels <= 0) then
    Exit;
  Result := (FStream.QueuedBytes div (FOutputChannels * SizeOf(Single))) * 1000000 div FRate;
end;

function TMediaAudioOutput.ReadyMicroseconds: Int64;
begin
  Result := FSource.QueuedMicroseconds + StreamHeldMicroseconds;
end;

procedure TMediaAudioOutput.Configure(Rate, Channels: LongInt);
var
  Speed: Double;
begin
  EnterCriticalSection(FLock);
  Speed := FSpeed;
  LeaveCriticalSection(FLock);
  FreeAndNil(FConverter);
  FOutputChannels := Channels;
  if Channels > MaximumStreamChannels then
    FOutputChannels := 2;
  if FOutputChannels <> Channels then
    FConverter := TAudioConverter.Create(Rate, Channels, Rate, FOutputChannels, OutputFloat32);
  FStreamRate := EnsureRange(Round(Rate * Speed), MinimumStreamRate, MaximumStreamRate);
  if FStream <> nil then
    FStream.SetFormat(FStreamRate, FOutputChannels);
  FRate := Rate;
  FChannels := Channels;
end;

procedure TMediaAudioOutput.SynchronizeClock(EndTime: Int64);
var
  Heard: Int64;
  Speed: Double;
begin
  if (FRate <= 0) or (FOutputChannels <= 0) then
    Exit;
  Speed := FStreamRate / FRate;
  Heard := EndTime - StreamHeldMicroseconds - Round(FStream.LatencyMicroseconds * Speed);
  FClock.Synchronize(Heard);
end;

procedure TMediaAudioOutput.WriteChunk(const Chunk: TDecodedAudio);
var
  Bytes: TBytes;
  Speed: Double;
  Buffer: TAudioBuffer;
  Skip, Channels: LongInt;
begin
  EnterCriticalSection(FLock);
  Speed := FSpeed;
  LeaveCriticalSection(FLock);
  if (Chunk.Buffer.SampleRate <> FRate) or (Chunk.Buffer.Channels <> FChannels) or
     (Round(Chunk.Buffer.SampleRate * Speed) <> FStreamRate) then
    Configure(Chunk.Buffer.SampleRate, Chunk.Buffer.Channels);
  Buffer := Chunk.Buffer;
  Channels := Max(1, Buffer.Channels);
  { The part before the seek target is not heard. }
  Skip := 0;
  if (Chunk.StartTime <> NoTimestamp) and (Chunk.StartTime < FSeekTarget) then
    Skip := Min(Int64(Chunk.Frames), (FSeekTarget - Chunk.StartTime) * Buffer.SampleRate div 1000000);
  if Skip > 0 then
    Buffer.Samples := Copy(Buffer.Samples, Skip * Channels, MaxInt);
  if Length(Buffer.Samples) = 0 then
    Exit;
  if FConverter <> nil then
    Bytes := FConverter.Convert(Buffer)
  else
  begin
    Bytes := nil;
    SetLength(Bytes, Length(Buffer.Samples) * SizeOf(Single));
    Move(Buffer.Samples[0], Bytes[0], Length(Bytes));
  end;
  if Length(Bytes) > 0 then
    FStream.Write(@Bytes[0], Length(Bytes));
end;

{ The oldest chunk: one held back, else the source's. }
function TMediaAudioOutput.TakeChunk(out Chunk: TDecodedAudio; Milliseconds: LongInt): Boolean;
begin
  if FHolding then
  begin
    Chunk := FHeld;
    FHolding := False;
    Exit(True);
  end;
  Result := FSource.Take(Chunk, Milliseconds);
end;

procedure TMediaAudioOutput.PlayToStream;
var
  Chunk: TDecodedAudio;
  Playing, Waiting: Boolean;
  EndTime: Int64;
begin
  EnterCriticalSection(FLock);
  Playing := FPlaying;
  LeaveCriticalSection(FLock);
  { Paused and primed: the stream holds what it holds. }
  if (not Playing and FPrimed) or FEnded then
  begin
    SetStarving(False);
    RTLEventWaitFor(FWake, 20);
    Exit;
  end;
  if not TakeChunk(Chunk, 20) then
  begin
    SetStarving(Playing and FPrimed and (StreamHeldMicroseconds < StarvingMicroseconds));
    Exit;
  end;
  EnterCriticalSection(FLock);
  Waiting := FWaitingForFlush;
  if Waiting and (Chunk.Kind = QueuedFlush) then
    FWaitingForFlush := False;
  LeaveCriticalSection(FLock);
  if Waiting then
  begin
    if Chunk.Kind = QueuedFlush then
      FStream.Discard;
    Exit;
  end;
  case Chunk.Kind of
    QueuedFlush:
      FStream.Discard;
    QueuedEnd:
      begin
        EnterCriticalSection(FLock);
        FPrimed := True;
        LeaveCriticalSection(FLock);
        while not Terminated and not FWaitingForFlush and (FStream.QueuedBytes > 0) do
        begin
          SetStarving(False);
          RTLEventWaitFor(FWake, 20);
          if not FPlaying then
          begin
            { Paused at the end: the end chunk waits. }
            FHeld := Chunk;
            FHolding := True;
            Exit;
          end;
        end;
        EnterCriticalSection(FLock);
        if not FWaitingForFlush then
          FEnded := True;
        LeaveCriticalSection(FLock);
      end;
    QueuedPacket:
      begin
        EndTime := Chunk.StartTime + Int64(Chunk.Frames) * 1000000 div Max(1, Chunk.Buffer.SampleRate);
        if EndTime <= FSeekTarget then
          Exit;
        WriteChunk(Chunk);
        SetStarving(False);
        EnterCriticalSection(FLock);
        FPrimed := True;
        Waiting := FWaitingForFlush;
        LeaveCriticalSection(FLock);
        if not Waiting then
          SynchronizeClock(EndTime);
      end;
  end;
end;

{ No stream: chunks go as the clock passes their end. }
procedure TMediaAudioOutput.PlaySilently;
var
  Chunk: TDecodedAudio;
  Waiting: Boolean;
  EndTime: Int64;
begin
  if FEnded then
  begin
    SetStarving(False);
    RTLEventWaitFor(FWake, 20);
    Exit;
  end;
  if not TakeChunk(Chunk, 20) then
  begin
    SetStarving(FClock.Playing and FPrimed and (FClock.Now >= FLastEnd));
    Exit;
  end;
  EnterCriticalSection(FLock);
  Waiting := FWaitingForFlush;
  if Waiting and (Chunk.Kind = QueuedFlush) then
    FWaitingForFlush := False;
  LeaveCriticalSection(FLock);
  if Waiting or (Chunk.Kind = QueuedFlush) then
    Exit;
  if Chunk.Kind = QueuedEnd then
  begin
    { Heard once the clock is past the last chunk. }
    if FClock.Now < FLastEnd then
    begin
      FHeld := Chunk;
      FHolding := True;
      RTLEventWaitFor(FWake, 10);
      Exit;
    end;
    EnterCriticalSection(FLock);
    FPrimed := True;
    if not FWaitingForFlush then
      FEnded := True;
    LeaveCriticalSection(FLock);
    Exit;
  end;
  EndTime := Chunk.StartTime + Int64(Chunk.Frames) * 1000000 div Max(1, Chunk.Buffer.SampleRate);
  if EndTime <= FSeekTarget then
    Exit;
  EnterCriticalSection(FLock);
  FPrimed := True;
  LeaveCriticalSection(FLock);
  SetStarving(False);
  { Wait while the clock has not reached the chunk's end. }
  if FClock.Now < EndTime - 200000 then
  begin
    FHeld := Chunk;
    FHolding := True;
    FLastEnd := Max(FLastEnd, EndTime);
    RTLEventWaitFor(FWake, 10);
    Exit;
  end;
  FLastEnd := Max(FLastEnd, EndTime);
end;

procedure TMediaAudioOutput.Execute;
begin
  ApplyVolume;
  while not Terminated do
    if FStream <> nil then
      PlayToStream
    else
      PlaySilently;
end;

end.
