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
  Playing one file: the pipeline of threads behind the Media Player's
  window.

    demuxing thread  ->  audio packets  ->  audio decoding  ->  audio output  (device; sets the clock)
    (Media.DemuxThread)  video packets  ->  video decoding  ->  presenter     (times frames by the clock,
                                                                              converts, tells the view)

  The engine opens the file and picks the tracks (the default audio
  track, else the first one libmedia decodes; the first video track a
  registered decoder decodes), starts the threads, and passes the
  window's commands on: play and pause (the clock, the device's stream
  and the presenter together), seeks (the demuxer moves, everything
  queued is dropped up to the flush markers), frame steps, the volume,
  the speed and another audio track. Ended says when both outputs have
  played to the end.
}
unit MediaPlayer.Engine;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Windowing.Messages,
  Drawing.Surfaces,
  Media.Packets,
  Media.Demuxers,
  Media.PacketQueues,
  Media.DemuxThread,
  Media.AudioDecodeAhead,
  Media.VideoDecodeAhead,
  MediaPlayer.SharedClock,
  MediaPlayer.AudioOutput,
  MediaPlayer.Presenter,
  MediaPlayer.Subtitles,
  MediaPlayer.VideoGeometry;

type
  TPlayState = (StateClosed, StateStopped, StatePlaying, StatePaused);

  TPlaybackStatistics = record
    FramesPresented, FramesDropped, FramesSkipped, FramesDecoded: Int64;
    VideoErrors, AudioErrors: LongInt;
    { Frames the decoder manages per second of its own time. }
    DecodeRate: Double;
    { Milliseconds per picture converted. }
    ConversionTime: Double;
    AudioAhead: Int64;
    VideoQueued: LongInt;
    PacketBytes: Int64;
    AudioBytesWritten: Int64;
    DeviceRate, DeviceChannels: LongInt;
    DeviceQueued: Int64;
    Lateness: Int64;
  end;

  TPlaybackEngine = class
  private
    FView: TMessageReceiver;
    FClock: TSharedClock;
    FDemuxer: TMediaDemuxer;
    FPath: string;
    FAudioQueue, FVideoQueue, FSubtitleQueue: TMediaPacketQueue;
    FSubtitleCues: TSubtitleCues;
    FReader: TMediaDemuxThread;
    FAudioDecoding: TAudioDecodeAhead;
    FVideoDecoding: TVideoDecodeAhead;
    FAudioOutput: TAudioOutputThread;
    FPresenter: TVideoPresenter;
    FAudioTrack, FVideoTrack: TMediaTrack;
    FState: TPlayState;
    FVolume: LongInt;
    FMuted: Boolean;
    FSpeed: Double;
    FAudioDevice: string;
    FDownmix: Boolean;
    FAudioProblem: string;
    FAreaWidth, FAreaHeight: LongInt;
    FFrameMode: TFrameMode;
    FAspect: TAspectOverride;
    FSubtitleTrack: LongInt;
    procedure StartAudio(Track: TMediaTrack);
    procedure StopAudio;
    procedure SetRunning(Value: Boolean);
    function GetDuration: Int64;
    function ClockNow: Int64;
  public
    constructor Create(View: TMessageReceiver);
    destructor Destroy; override;
    { Opens Path, paused at StartPosition; False with Problem if it
      cannot be read. }
    function Open(const Path: string; StartPosition: Int64; out Problem: string): Boolean;
    procedure Close;
    procedure Play;
    procedure Pause;
    { Back to the start, paused. }
    procedure Stop;
    procedure Seek(Microseconds: Int64);
    procedure StepFrame;
    procedure SetVolume(Percent: LongInt; Muted: Boolean);
    procedure SetSpeed(Value: Double);
    procedure SelectAudioTrack(Index: LongInt);
    procedure SelectSubtitleTrack(Index: LongInt);
    { Takes in the subtitle packets the demuxer handed out (the window
      calls it as it updates); the text showing now. }
    function CurrentSubtitle: string;
    procedure SetGeometry(AreaWidth, AreaHeight: LongInt; Mode: TFrameMode; Aspect: TAspectOverride);
    { The playback position, within 0..Duration. }
    function Position: Int64;
    function Ended: Boolean;
    function Statistics: TPlaybackStatistics;
    function HasVideo: Boolean;
    function HasAudio: Boolean;
    { For the view's painting. }
    function LockPicture(out Picture: TSurface; out Box: TPictureBox): Boolean;
    procedure UnlockPicture;
    property State: TPlayState read FState;
    property Path: string read FPath;
    property Demuxer: TMediaDemuxer read FDemuxer;
    property AudioTrack: TMediaTrack read FAudioTrack;
    property VideoTrack: TMediaTrack read FVideoTrack;
    property SubtitleTrack: LongInt read FSubtitleTrack;
    property Duration: Int64 read GetDuration;
    property Speed: Double read FSpeed;
    { Why there is no sound, if there is none ('' otherwise). }
    property AudioProblem: string read FAudioProblem;
    property AudioDevice: string read FAudioDevice write FAudioDevice;
    property Downmix: Boolean read FDownmix write FDownmix;
  end;

implementation

uses
  Media.Errors,
  Media.Containers,
  Media.AudioCodecs,
  Media.VideoDecoders;

const
  PacketQueueBytes = 32 * 1024 * 1024;
  PacketQueueCount = 600;
  VideoFramesAhead = 4;

constructor TPlaybackEngine.Create(View: TMessageReceiver);
begin
  inherited Create;
  FView := View;
  FClock := TSharedClock.Create;
  FVolume := 100;
  FSpeed := 1;
  FFrameMode := FrameFit;
  FSubtitleTrack := -1;
  FSubtitleCues := TSubtitleCues.Create;
end;

destructor TPlaybackEngine.Destroy;
begin
  Close;
  FSubtitleCues.Free;
  FClock.Free;
  inherited Destroy;
end;

function TPlaybackEngine.ClockNow: Int64;
begin
  Result := FClock.Now;
end;

function ChooseAudioTrack(Demuxer: TMediaDemuxer): TMediaTrack;
var
  Index: LongInt;
  Track: TMediaTrack;
begin
  Result := nil;
  for Index := 0 to Demuxer.TrackCount - 1 do
  begin
    Track := Demuxer.Tracks[Index];
    if (Track.Kind = mkAudio) and (AudioDecoderClassOf(Track.Codec) <> nil) then
    begin
      if Result = nil then
        Result := Track;
      if Track.DefaultTrack then
        Exit(Track);
    end;
  end;
end;

function ChooseVideoTrack(Demuxer: TMediaDemuxer): TMediaTrack;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to Demuxer.TrackCount - 1 do
    if (Demuxer.Tracks[Index].Kind = mkVideo) and VideoDecoderRegistered(Demuxer.Tracks[Index].Codec) then
      Exit(Demuxer.Tracks[Index]);
end;

procedure TPlaybackEngine.StartAudio(Track: TMediaTrack);
begin
  FAudioProblem := '';
  try
    FAudioDecoding := TAudioDecodeAhead.Create(FAudioQueue, Track);
  except
    on Error: EMediaError do
    begin
      FAudioProblem := Error.Message;
      Exit;
    end;
  end;
  try
    FAudioOutput := TAudioOutputThread.Create(FAudioDecoding, FClock, FAudioDevice, FDownmix);
    FAudioOutput.SetVolume(FVolume, FMuted);
    FAudioOutput.SetSpeed(FSpeed);
  except
    on Error: EInOutError do
    begin
      FAudioProblem := Error.Message;
      FreeAndNil(FAudioDecoding);
      Exit;
    end;
  end;
  FAudioTrack := Track;
end;

procedure TPlaybackEngine.StopAudio;
begin
  FreeAndNil(FAudioOutput);
  FreeAndNil(FAudioDecoding);
  FAudioTrack := nil;
end;

function TPlaybackEngine.Open(const Path: string; StartPosition: Int64; out Problem: string): Boolean;
var
  AudioChoice, VideoChoice: TMediaTrack;
  AudioIndex, VideoIndex, Index: LongInt;
begin
  Close;
  Problem := '';
  try
    FDemuxer := OpenMediaFile(Path);
  except
    on Error: Exception do
    begin
      Problem := Error.Message;
      Exit(False);
    end;
  end;
  AudioChoice := ChooseAudioTrack(FDemuxer);
  VideoChoice := ChooseVideoTrack(FDemuxer);
  if (AudioChoice = nil) and (VideoChoice = nil) then
  begin
    Problem := 'there is no audio or video here that this system decodes';
    FreeAndNil(FDemuxer);
    Exit(False);
  end;
  FPath := Path;
  if StartPosition > 0 then
    try
      if not FDemuxer.SeekTo(StartPosition) then
        StartPosition := 0;
    except
      on EMediaError do
        StartPosition := 0;
    end;
  FClock.Pause;
  FClock.Synchronize(StartPosition);
  FClock.SetSpeed(FSpeed);
  FAudioQueue := TMediaPacketQueue.Create(PacketQueueBytes, PacketQueueCount);
  FVideoQueue := TMediaPacketQueue.Create(PacketQueueBytes, PacketQueueCount);
  if AudioChoice <> nil then
    StartAudio(AudioChoice);
  if VideoChoice <> nil then
    try
      FVideoDecoding := TVideoDecodeAhead.Create(FVideoQueue, VideoChoice, VideoFramesAhead);
      FVideoDecoding.Clock := @ClockNow;
      FVideoTrack := VideoChoice;
      FPresenter := TVideoPresenter.Create(FVideoDecoding, FClock, FView, FAudioTrack = nil, TThread.ProcessorCount);
      FPresenter.SetVideoSize(VideoChoice.Width, VideoChoice.Height);
      if (VideoChoice.DisplayWidth > 0) and (VideoChoice.DisplayHeight > 0) then
        FPresenter.SetVideoSize(Round(VideoChoice.Height * VideoChoice.DisplayWidth / VideoChoice.DisplayHeight),
          VideoChoice.Height);
      FPresenter.SetGeometry(FAreaWidth, FAreaHeight, FFrameMode, FAspect);
    except
      on Error: EMediaError do
      begin
        FreeAndNil(FVideoDecoding);
        FVideoTrack := nil;
      end;
    end;
  if (FAudioTrack = nil) and (FVideoTrack = nil) then
  begin
    Problem := FAudioProblem;
    Close;
    Exit(False);
  end;
  AudioIndex := -1;
  VideoIndex := -1;
  if FAudioTrack <> nil then
    AudioIndex := FAudioTrack.Index;
  if FVideoTrack <> nil then
    VideoIndex := FVideoTrack.Index;
  FSubtitleQueue := TMediaPacketQueue.Create(1024 * 1024, 100000);
  FSubtitleCues.Clear;
  { Subtitles show by themselves: the first text track flagged default,
    else the first text track. }
  for Index := FDemuxer.TrackCount - 1 downto 0 do
    if (FDemuxer.Tracks[Index].Kind = mkSubtitle) and IsTextSubtitle(FDemuxer.Tracks[Index].CodecName) and
       ((FSubtitleTrack < 0) or FDemuxer.Tracks[Index].DefaultTrack or
       not FDemuxer.Tracks[FSubtitleTrack].DefaultTrack) then
      FSubtitleTrack := Index;
  FReader := TMediaDemuxThread.Create(FDemuxer, FAudioQueue, FVideoQueue, AudioIndex, VideoIndex, FSubtitleTrack,
    FSubtitleQueue);
  FState := StatePaused;
  Result := True;
end;

procedure TPlaybackEngine.Close;
begin
  if FAudioQueue <> nil then
    FAudioQueue.Abort;
  if FVideoQueue <> nil then
    FVideoQueue.Abort;
  if FSubtitleQueue <> nil then
    FSubtitleQueue.Abort;
  FreeAndNil(FReader);
  FreeAndNil(FPresenter);
  FreeAndNil(FVideoDecoding);
  StopAudio;
  FreeAndNil(FAudioQueue);
  FreeAndNil(FVideoQueue);
  FreeAndNil(FSubtitleQueue);
  FSubtitleCues.Clear;
  FreeAndNil(FDemuxer);
  FVideoTrack := nil;
  FSubtitleTrack := -1;
  FPath := '';
  FState := StateClosed;
end;

procedure TPlaybackEngine.SetRunning(Value: Boolean);
begin
  if Value then
    FClock.Start
  else
    FClock.Pause;
  if FAudioOutput <> nil then
    FAudioOutput.SetPlaying(Value);
  if FPresenter <> nil then
    FPresenter.SetPlaying(Value);
end;

procedure TPlaybackEngine.Play;
begin
  if FState = StateClosed then
    Exit;
  if Ended then
    Seek(0);
  SetRunning(True);
  FState := StatePlaying;
end;

procedure TPlaybackEngine.Pause;
begin
  if FState = StateClosed then
    Exit;
  SetRunning(False);
  FState := StatePaused;
end;

procedure TPlaybackEngine.Stop;
begin
  if FState = StateClosed then
    Exit;
  SetRunning(False);
  Seek(0);
  FState := StateStopped;
end;

procedure TPlaybackEngine.Seek(Microseconds: Int64);
begin
  if (FState = StateClosed) or (FReader = nil) then
    Exit;
  if (Duration > 0) and (Microseconds > Duration) then
    Microseconds := Duration;
  if Microseconds < 0 then
    Microseconds := 0;
  { The clock holds still until the audio says where the seek landed. }
  if FAudioOutput <> nil then
  begin
    FClock.Pause;
    FAudioOutput.BeginSeek;
    FAudioDecoding.DiscardDecoded;
  end;
  FClock.Synchronize(Microseconds);
  if FPresenter <> nil then
  begin
    FPresenter.BeginSeek;
    FVideoDecoding.DiscardDecoded;
    { Without audio the clock runs on from the first frame. }
    if (FAudioOutput = nil) and (FState = StatePlaying) then
      FClock.Start;
  end;
  FReader.Seek(Microseconds);
end;

procedure TPlaybackEngine.StepFrame;
begin
  if (FState = StateClosed) or (FPresenter = nil) then
    Exit;
  if FState = StatePlaying then
    Pause;
  FPresenter.StepFrame;
end;

procedure TPlaybackEngine.SetVolume(Percent: LongInt; Muted: Boolean);
begin
  FVolume := Percent;
  FMuted := Muted;
  if FAudioOutput <> nil then
    FAudioOutput.SetVolume(Percent, Muted);
end;

procedure TPlaybackEngine.SetSpeed(Value: Double);
begin
  if Value < 0.25 then
    Value := 0.25;
  if Value > 4 then
    Value := 4;
  FSpeed := Value;
  FClock.SetSpeed(Value);
  if FAudioOutput <> nil then
    FAudioOutput.SetSpeed(Value);
end;

procedure TPlaybackEngine.SelectAudioTrack(Index: LongInt);
var
  WasPlaying: Boolean;
  Here: Int64;
begin
  if (FDemuxer = nil) or (Index < 0) or (Index >= FDemuxer.TrackCount) or
     (FDemuxer.Tracks[Index].Kind <> mkAudio) or (FAudioTrack = FDemuxer.Tracks[Index]) or (FAudioTrack = nil) then
    Exit;
  WasPlaying := FState = StatePlaying;
  Here := Position;
  Pause;
  StopAudio;
  FReader.SelectAudioTrack(Index);
  StartAudio(FDemuxer.Tracks[Index]);
  if FAudioTrack = nil then
    FReader.SelectAudioTrack(-1);
  Seek(Here);
  if WasPlaying then
    Play;
end;

procedure TPlaybackEngine.SelectSubtitleTrack(Index: LongInt);
begin
  if (FDemuxer = nil) or (FReader = nil) then
    Exit;
  if (Index < 0) or (Index >= FDemuxer.TrackCount) or (FDemuxer.Tracks[Index].Kind <> mkSubtitle) or
     not IsTextSubtitle(FDemuxer.Tracks[Index].CodecName) then
    Index := -1;
  FSubtitleTrack := Index;
  FSubtitleCues.Clear;
  if Index < 0 then
  begin
    FReader.SelectSubtitleTrack(-1, nil);
    Exit;
  end;
  FReader.SelectSubtitleTrack(Index, FSubtitleQueue);
  { Read again from here, so the cues showing now come. }
  Seek(Position);
end;

function TPlaybackEngine.CurrentSubtitle: string;
var
  Item: TQueuedItem;
  Track: TMediaTrack;
  Text: string;
  CueLength: Int64;
begin
  Result := '';
  if (FSubtitleQueue = nil) or (FSubtitleTrack < 0) then
    Exit;
  Track := FDemuxer.Tracks[FSubtitleTrack];
  while FSubtitleQueue.Take(Item, 0) do
    if (Item.Kind = QueuedPacket) and (Item.Packet.TrackIndex = FSubtitleTrack) and
       (Item.Packet.PresentationTime <> NoTimestamp) then
    begin
      Text := '';
      SetLength(Text, Length(Item.Packet.Data));
      if Length(Text) > 0 then
        Move(Item.Packet.Data[0], Text[1], Length(Text));
      CueLength := 0;
      if Item.Packet.Duration <> NoTimestamp then
        CueLength := Track.ToMicroseconds(Item.Packet.Duration);
      FSubtitleCues.Add(Track.ToMicroseconds(Item.Packet.PresentationTime), CueLength,
        SubtitleText(Text, Track.CodecName));
    end;
  Result := FSubtitleCues.TextAt(Position);
end;

procedure TPlaybackEngine.SetGeometry(AreaWidth, AreaHeight: LongInt; Mode: TFrameMode; Aspect: TAspectOverride);
begin
  FAreaWidth := AreaWidth;
  FAreaHeight := AreaHeight;
  FFrameMode := Mode;
  FAspect := Aspect;
  if FPresenter <> nil then
    FPresenter.SetGeometry(AreaWidth, AreaHeight, Mode, Aspect);
end;

function TPlaybackEngine.GetDuration: Int64;
begin
  Result := -1;
  if FDemuxer <> nil then
    Result := FDemuxer.Duration;
end;

function TPlaybackEngine.Position: Int64;
begin
  if FState = StateClosed then
    Exit(0);
  Result := FClock.Now;
  if (Duration > 0) and (Result > Duration) then
    Result := Duration;
  if Result < 0 then
    Result := 0;
end;

function TPlaybackEngine.Ended: Boolean;
begin
  Result := (FState <> StateClosed) and ((FAudioOutput = nil) or FAudioOutput.Ended) and
    ((FPresenter = nil) or FPresenter.Ended);
end;

function TPlaybackEngine.HasVideo: Boolean;
begin
  Result := FPresenter <> nil;
end;

function TPlaybackEngine.HasAudio: Boolean;
begin
  Result := FAudioOutput <> nil;
end;

function TPlaybackEngine.Statistics: TPlaybackStatistics;
begin
  Result := Default(TPlaybackStatistics);
  if FPresenter <> nil then
  begin
    Result.FramesPresented := FPresenter.Scheduler.Presented;
    Result.FramesDropped := FPresenter.Scheduler.Dropped;
    Result.Lateness := FPresenter.Scheduler.LastLateness;
    if FPresenter.Conversions > 0 then
      Result.ConversionTime := FPresenter.ConversionMicroseconds / FPresenter.Conversions / 1000;
  end;
  if FVideoDecoding <> nil then
  begin
    Result.FramesSkipped := FVideoDecoding.Skipped;
    Result.FramesDecoded := FVideoDecoding.Decoded;
    Result.VideoErrors := FVideoDecoding.Errors;
    Result.VideoQueued := FVideoDecoding.QueuedCount;
    if FVideoDecoding.DecodeMicroseconds > 0 then
      Result.DecodeRate := FVideoDecoding.Decoded * 1000000 / FVideoDecoding.DecodeMicroseconds;
  end;
  if FAudioDecoding <> nil then
  begin
    Result.AudioErrors := FAudioDecoding.Errors;
    Result.AudioAhead := FAudioDecoding.QueuedMicroseconds;
  end;
  if FAudioOutput <> nil then
  begin
    Result.AudioBytesWritten := FAudioOutput.BytesWritten;
    Result.DeviceRate := FAudioOutput.DeviceRate;
    Result.DeviceChannels := FAudioOutput.OutputChannels;
    Result.DeviceQueued := FAudioOutput.DeviceQueued;
  end;
  if FAudioQueue <> nil then
    Inc(Result.PacketBytes, FAudioQueue.Bytes);
  if FVideoQueue <> nil then
    Inc(Result.PacketBytes, FVideoQueue.Bytes);
end;

function TPlaybackEngine.LockPicture(out Picture: TSurface; out Box: TPictureBox): Boolean;
begin
  Picture := Default(TSurface);
  Box := Default(TPictureBox);
  Result := False;
  if FPresenter = nil then
    Exit;
  Result := FPresenter.LockPicture(Picture, Box);
  if not Result then
    FPresenter.UnlockPicture;
end;

procedure TPlaybackEngine.UnlockPicture;
begin
  if FPresenter <> nil then
    FPresenter.UnlockPicture;
end;

end.
