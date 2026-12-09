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
  The player's audio output: a thread that takes the decoded audio
  (Media.AudioDecodeAhead) and writes it to the audio device, and keeps
  the playback clock on what the device has played.

  After each write the clock is set to where the stream is heard: the
  end of what was written, less what the device still holds (its queue,
  and the periods mixed ahead of the hardware). Pausing pauses the
  device's stream (what it holds is kept, so nothing is lost or
  repeated); a seek empties it and drops chunks until the decoder's
  flush chunk, after which the clock is set by the first write. The
  playback speed is the device's rate (the rate times the speed; the
  pitch follows). More than eight channels, or any above two when
  Downmix is set, go through libmedia's mixer.
}
unit MediaPlayer.AudioOutput;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Frames,
  Media.AudioConversion,
  Media.AudioDecodeAhead,
  MediaPlayer.SharedClock;

type
  TAudioOutputThread = class(TThread)
  private
    FSource: TAudioDecodeAhead;
    FClock: TSharedClock;
    FDevice: Int64;
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FPlaying: Boolean;
    FWaitingForFlush: Boolean;
    FClockSet: Boolean;
    FEnded: Boolean;
    FSpeed: Double;
    FDownmix: Boolean;
    FVolume: LongInt;
    FMuted: Boolean;
    FConverter: TAudioConverter;
    FRate, FChannels, FDeviceRate, FOutputChannels: LongInt;
    FBytesWritten: Int64;
    FFormatErrors: LongInt;
    FWriteErrors: LongInt;
    procedure Configure(Rate, Channels: LongInt);
    procedure Write(const Chunk: TDecodedAudio);
    procedure SynchronizeClock(EndTime: Int64);
    procedure ApplyVolume;
  protected
    procedure Execute; override;
  public
    { Opens DevicePath ('': the default output); raises EInOutError if
      it cannot. Starts paused. }
    constructor Create(Source: TAudioDecodeAhead; Clock: TSharedClock; const DevicePath: string; Downmix: Boolean);
    destructor Destroy; override;
    procedure SetPlaying(Value: Boolean);
    { A seek was asked for: what the device holds is dropped, and so is
      everything until the decoder's flush chunk. }
    procedure BeginSeek;
    procedure SetSpeed(Value: Double);
    procedure SetVolume(Percent: LongInt; Muted: Boolean);
    procedure Stop;
    { Bytes the device holds, not yet mixed. }
    function DeviceQueued: Int64;
    { The decoder's end chunk came and the device has played it all. }
    property Ended: Boolean read FEnded;
    property BytesWritten: Int64 read FBytesWritten;
    property DeviceRate: LongInt read FDeviceRate;
    property OutputChannels: LongInt read FOutputChannels;
  end;

implementation

uses
  Audio.Device,
  Audio.Formats,
  Media.Packets,
  Media.PacketQueues;

const
  MinimumDeviceRate = 8000;
  MaximumDeviceRate = 192000;
  MaximumDeviceChannels = 8;

constructor TAudioOutputThread.Create(Source: TAudioDecodeAhead; Clock: TSharedClock; const DevicePath: string;
  Downmix: Boolean);
begin
  FSource := Source;
  FClock := Clock;
  FDownmix := Downmix;
  FSpeed := 1;
  FVolume := 100;
  FDevice := OpenAudioOutput(DevicePath);
  if FDevice < 0 then
    raise EInOutError.CreateFmt('the audio device cannot be opened (error %d)', [-FDevice]);
  PauseAudio(FDevice, True);
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  inherited Create(False);
end;

destructor TAudioOutputThread.Destroy;
begin
  Stop;
  WaitFor;
  if FDevice >= 0 then
  begin
    { Closing waits for what is queued; none of it is wanted now. }
    DiscardAudio(FDevice);
    PauseAudio(FDevice, False);
    CloseAudioOutput(FDevice);
  end;
  FConverter.Free;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TAudioOutputThread.Stop;
begin
  Terminate;
  if FDevice >= 0 then
    DiscardAudio(FDevice);
  RTLEventSetEvent(FWake);
end;

function TAudioOutputThread.DeviceQueued: Int64;
begin
  Result := QueuedAudioBytes(FDevice);
end;

procedure TAudioOutputThread.SetPlaying(Value: Boolean);
begin
  EnterCriticalSection(FLock);
  FPlaying := Value;
  LeaveCriticalSection(FLock);
  PauseAudio(FDevice, not Value);
  RTLEventSetEvent(FWake);
end;

procedure TAudioOutputThread.BeginSeek;
begin
  EnterCriticalSection(FLock);
  FWaitingForFlush := True;
  FClockSet := False;
  FEnded := False;
  LeaveCriticalSection(FLock);
  DiscardAudio(FDevice);
  RTLEventSetEvent(FWake);
end;

procedure TAudioOutputThread.SetSpeed(Value: Double);
begin
  EnterCriticalSection(FLock);
  FSpeed := Value;
  LeaveCriticalSection(FLock);
end;

procedure TAudioOutputThread.ApplyVolume;
begin
  if FMuted then
    SetAudioVolume(FDevice, 0)
  else
    SetAudioVolume(FDevice, FVolume);
end;

procedure TAudioOutputThread.SetVolume(Percent: LongInt; Muted: Boolean);
begin
  FVolume := Percent;
  FMuted := Muted;
  ApplyVolume;
end;

procedure TAudioOutputThread.Configure(Rate, Channels: LongInt);
var
  Format: TAudioFormat;
  Speed: Double;
begin
  EnterCriticalSection(FLock);
  Speed := FSpeed;
  LeaveCriticalSection(FLock);
  FreeAndNil(FConverter);
  FOutputChannels := Channels;
  if (Channels > MaximumDeviceChannels) or (FDownmix and (Channels > 2)) then
    FOutputChannels := 2;
  if FOutputChannels <> Channels then
    FConverter := TAudioConverter.Create(Rate, Channels, Rate, FOutputChannels, OutputFloat32);
  FDeviceRate := Round(Rate * Speed);
  if FDeviceRate < MinimumDeviceRate then
    FDeviceRate := MinimumDeviceRate;
  if FDeviceRate > MaximumDeviceRate then
    FDeviceRate := MaximumDeviceRate;
  Format.Rate := FDeviceRate;
  Format.Channels := FOutputChannels;
  Format.Kind := SampleFloat32;
  if SetAudioFormat(FDevice, Format) <> 0 then
    Inc(FFormatErrors);
  FRate := Rate;
  FChannels := Channels;
end;

procedure TAudioOutputThread.SynchronizeClock(EndTime: Int64);
var
  Queued, Latency, Heard: Int64;
  Speed: Double;
begin
  if (FRate <= 0) or (FOutputChannels <= 0) then
    Exit;
  Queued := QueuedAudioBytes(FDevice);
  if Queued < 0 then
    Queued := 0;
  Latency := AudioLatencyMicroseconds(FDevice);
  Speed := FDeviceRate / FRate;
  { Queued frames are of the source's rate (the device plays them
    faster or slower); the latency is time at the device. }
  Heard := EndTime - (Queued div (FOutputChannels * SizeOf(Single))) * 1000000 div FRate - Round(Latency * Speed);
  FClock.Synchronize(Heard);
  if not FClockSet then
  begin
    FClockSet := True;
    EnterCriticalSection(FLock);
    if FPlaying then
      FClock.Start;
    LeaveCriticalSection(FLock);
  end;
end;

procedure TAudioOutputThread.Write(const Chunk: TDecodedAudio);
var
  Bytes: TBytes;
  Speed: Double;
  Error: LongInt;
begin
  EnterCriticalSection(FLock);
  Speed := FSpeed;
  LeaveCriticalSection(FLock);
  if (Chunk.Buffer.SampleRate <> FRate) or (Chunk.Buffer.Channels <> FChannels) or
     (Round(Chunk.Buffer.SampleRate * Speed) <> FDeviceRate) then
    Configure(Chunk.Buffer.SampleRate, Chunk.Buffer.Channels);
  if FConverter <> nil then
    Bytes := FConverter.Convert(Chunk.Buffer)
  else
  begin
    Bytes := nil;
    SetLength(Bytes, Length(Chunk.Buffer.Samples) * SizeOf(Single));
    Move(Chunk.Buffer.Samples[0], Bytes[0], Length(Bytes));
  end;
  if Length(Bytes) = 0 then
    Exit;
  Error := WriteAudio(FDevice, @Bytes[0], Length(Bytes));
  if Error <> 0 then
  begin
    Inc(FWriteErrors);
    Exit;
  end;
  Inc(FBytesWritten, Length(Bytes));
end;

procedure TAudioOutputThread.Execute;
var
  Chunk: TDecodedAudio;
  Playing, Waiting: Boolean;
  EndTime: Int64;
begin
  ApplyVolume;
  while not Terminated do
  begin
    EnterCriticalSection(FLock);
    Playing := FPlaying;
    LeaveCriticalSection(FLock);
    { Paused: the device holds its stream; nothing more is written until
      there is room, which there is not while it is paused, except after
      a seek emptied it (the first chunks are written, ready to play). }
    if not Playing and FClockSet then
    begin
      RTLEventWaitFor(FWake, 20);
      Continue;
    end;
    if FEnded then
    begin
      RTLEventWaitFor(FWake, 20);
      Continue;
    end;
    if not FSource.Take(Chunk, 20) then
      Continue;
    EnterCriticalSection(FLock);
    Waiting := FWaitingForFlush;
    if Waiting and (Chunk.Kind = QueuedFlush) then
      FWaitingForFlush := False;
    LeaveCriticalSection(FLock);
    if Waiting then
    begin
      { What went in before the flush (a write the seek interrupted). }
      if Chunk.Kind = QueuedFlush then
        DiscardAudio(FDevice);
      Continue;
    end;
    case Chunk.Kind of
      QueuedFlush:
        begin
          DiscardAudio(FDevice);
          FClockSet := False;
        end;
      QueuedEnd:
        begin
          { Wait for the device to play what it holds. }
          while not Terminated and not FWaitingForFlush and (QueuedAudioBytes(FDevice) > 0) do
            RTLEventWaitFor(FWake, 20);
          if not FWaitingForFlush then
            FEnded := True;
        end;
      QueuedPacket:
        begin
          EndTime := Chunk.StartTime + Int64(Chunk.Frames) * 1000000 div Chunk.Buffer.SampleRate;
          Write(Chunk);
          if not FWaitingForFlush then
            SynchronizeClock(EndTime);
        end;
    end;
  end;
end;

end.
