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
  A media element's player: libweb's TWebMediaPlayer over libmedia's
  pipeline, all of it off the page thread.

    control thread   opens the source (the headers may need the
                     network), picks the tracks, builds the rest, then
                     every 20 ms applies what the element asked for and
                     works out the snapshot (readiness, stalls, the end)
    packet reader    WebMedia.PacketReader: source -> packet queues
    audio decoding   libmedia's TAudioDecodeAhead (a second ahead)
    audio output     WebMedia.AudioOutput: the stream, the clock
    video decoding   libmedia's TVideoDecodeAhead (three frames ahead,
                     skipping to key frames when far behind)
    presenter        WebMedia.Presenter: frames to images on the clock

  The element's calls only record what is wanted and wake the control
  thread, so they never wait (not even while the source opens). The
  audio output is made when playing first starts (the stream it takes
  is one of a few), until then audio is only decoded ahead. A seek
  stalls the clock until both the first picture and the first sound at
  the target are there. Readiness: metadata once open; current data
  when the picture and the sound at the position are there; future data
  when more of both is decoded; enough data when the decoders are well
  ahead, or the source has all its data.

  Notify is called (on the control thread) whenever the snapshot changed
  in a way the element sees, and every 250 ms while playing.
}
unit WebMedia.Player;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Image.Model,
  Media.Packets,
  Media.PacketQueues,
  Media.AudioDecodeAhead,
  Media.VideoDecodeAhead,
  Web.Media.Backend,
  WebMedia.Clock,
  WebMedia.AudioDevices,
  WebMedia.AudioOutput,
  WebMedia.Presenter,
  WebMedia.PacketSources,
  WebMedia.PacketReader;

type
  TNativeMediaPlayer = class;

  TPlayerControlThread = class(TThread)
  private
    FPlayer: TNativeMediaPlayer;
  protected
    procedure Execute; override;
  public
    constructor Create(Player: TNativeMediaPlayer);
  end;

  TNativeMediaPlayer = class(TWebMediaPlayer)
  private
    FSource: TMediaPacketSource;
    FOwnsSource: Boolean;
    FClock: TMediaClock;
    FControl: TPlayerControlThread;
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    { Built by the control thread once open. }
    FAudioTrack, FVideoTrack: TMediaTrack;
    FAudioQueue, FVideoQueue: TMediaPacketQueue;
    FAudioDecoding: TAudioDecodeAhead;
    FVideoDecoding: TVideoDecodeAhead;
    FAudio: TMediaAudioOutput;
    FAudioStream: TMediaAudioStream;
    FPresenter: TMediaPresenter;
    FReader: TMediaPacketReader;
    { Wanted (any thread, under the lock). }
    FWantPlaying: Boolean;
    FWantVolume: Double;
    FWantMuted: Boolean;
    FWantRate: Double;
    FWantVisible: Boolean;
    FSeekRequest: LongInt;
    FSeekTarget: Int64;
    FReleaseWanted: Boolean;
    { Applied (control thread). }
    FPlaying: Boolean;
    FVolume: Double;
    FMuted: Boolean;
    FRate: Double;
    FVisible: Boolean;
    FSeekApplied: LongInt;
    FCurrentSeekTarget: Int64;
    FSeekingNow: Boolean;
    { The sound was primed (decoded at the position) when the output
      started: it stays so until the output has written it or a seek
      comes, or readiness would dip while the output starts. }
    FAudioPrimedAtStart: Boolean;
    FAudioSeekPending: Boolean;
    FEndedNow: Boolean;
    { The snapshot (under the lock). }
    FSnapshot: TMediaPlayerSnapshot;
    FLastNotify: QWord;
    procedure ControlLoop;
    function OpenSource: Boolean;
    procedure Build;
    procedure ApplyWanted;
    procedure StartSeek(Target: Int64; Request: LongInt);
    procedure StartAudioOutput;
    procedure Monitor;
    procedure Fail(Code: TMediaErrorCode; const Message: string);
    function ClockNow: Int64;
    function ReaderWaiting: Boolean;
    function AudioPrimed: Boolean;
    function AudioReady: Int64;
    function AudioEnded: Boolean;
  public
    { Source is owned when OwnsSource. }
    constructor Create(Source: TMediaPacketSource; OwnsSource: Boolean; OnChange: TMediaPlayerNotify);
    destructor Destroy; override;
    procedure Play; override;
    procedure Pause; override;
    procedure Seek(Seconds: Double; Fast: Boolean); override;
    procedure SetVolume(Volume: Double; Muted: Boolean); override;
    procedure SetRate(Rate: Double); override;
    procedure SetVisible(Visible: Boolean); override;
    procedure ReleaseMemory; override;
    function Snapshot: TMediaPlayerSnapshot; override;
    function FrameVersion: LongWord; override;
    function CurrentFrame: TImage; override;
  end;

var
  { Bytes of packets a player's queues hold at most. }
  AudioQueueBytes: Int64 = 1024 * 1024;
  VideoQueueBytes: Int64 = 6 * 1024 * 1024;

implementation

uses
  Math,
  Media.Errors,
  Media.VideoDecoders;

const
  MonitorMilliseconds = 20;
  PlayingNotifyMilliseconds = 250;
  { Decoded sound ahead that counts as enough. }
  EnoughAudioMicroseconds = 700000;
  EnoughVideoFrames = 2;

{ Whether two durations are the same, NaN (not known) equal to itself.
  A NaN must not reach "=": the control thread runs with
  invalid-operation exceptions unmasked, and the trap would leave the
  snapshot's lock held. }
function SameDuration(A, B: Double): Boolean;
begin
  if IsNan(A) or IsNan(B) then
    Result := IsNan(A) and IsNan(B)
  else
    Result := A = B;
end;

{ TPlayerControlThread }

constructor TPlayerControlThread.Create(Player: TNativeMediaPlayer);
begin
  FPlayer := Player;
  inherited Create(False);
end;

procedure TPlayerControlThread.Execute;
begin
  FPlayer.ControlLoop;
end;

{ TNativeMediaPlayer }

constructor TNativeMediaPlayer.Create(Source: TMediaPacketSource; OwnsSource: Boolean; OnChange: TMediaPlayerNotify);
begin
  inherited Create(OnChange);
  FSource := Source;
  FOwnsSource := OwnsSource;
  FClock := TMediaClock.Create;
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  FWantVolume := 1;
  FWantRate := 1;
  FWantVisible := True;
  FVolume := 1;
  FRate := 1;
  FVisible := True;
  FSnapshot.Duration := NaN;
  FControl := TPlayerControlThread.Create(Self);
end;

destructor TNativeMediaPlayer.Destroy;
begin
  { Waits end: the source's reads first, then every thread. }
  FSource.Abort;
  FControl.Terminate;
  RTLEventSetEvent(FWake);
  FControl.WaitFor;
  FControl.Free;
  if FAudioQueue <> nil then
    FAudioQueue.Abort;
  if FVideoQueue <> nil then
    FVideoQueue.Abort;
  FReader.Free;
  FAudio.Free;
  ReleaseAudioStream(FAudioStream);
  FPresenter.Free;
  FAudioDecoding.Free;
  FVideoDecoding.Free;
  FAudioQueue.Free;
  FVideoQueue.Free;
  if FOwnsSource then
    FSource.Free;
  FClock.Free;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TNativeMediaPlayer.Play;
begin
  EnterCriticalSection(FLock);
  FWantPlaying := True;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TNativeMediaPlayer.Pause;
begin
  EnterCriticalSection(FLock);
  FWantPlaying := False;
  LeaveCriticalSection(FLock);
  { The clock stops at once (the position the element reads). }
  FClock.SetPlaying(False);
  RTLEventSetEvent(FWake);
end;

procedure TNativeMediaPlayer.Seek(Seconds: Double; Fast: Boolean);
begin
  EnterCriticalSection(FLock);
  Inc(FSeekRequest);
  FSeekTarget := Round(Seconds * 1000000);
  FSnapshot.Seeking := True;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TNativeMediaPlayer.SetVolume(Volume: Double; Muted: Boolean);
begin
  EnterCriticalSection(FLock);
  FWantVolume := Volume;
  FWantMuted := Muted;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TNativeMediaPlayer.SetRate(Rate: Double);
begin
  EnterCriticalSection(FLock);
  FWantRate := Rate;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TNativeMediaPlayer.SetVisible(Visible: Boolean);
begin
  EnterCriticalSection(FLock);
  FWantVisible := Visible;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

procedure TNativeMediaPlayer.ReleaseMemory;
begin
  EnterCriticalSection(FLock);
  FReleaseWanted := True;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FWake);
end;

function TNativeMediaPlayer.Snapshot: TMediaPlayerSnapshot;
begin
  EnterCriticalSection(FLock);
  Result := FSnapshot;
  Result.Buffered := Copy(FSnapshot.Buffered);
  Result.Seekable := Copy(FSnapshot.Seekable);
  LeaveCriticalSection(FLock);
end;

function TNativeMediaPlayer.FrameVersion: LongWord;
var
  Presenter: TMediaPresenter;
begin
  Presenter := FPresenter;
  if Presenter = nil then
    Exit(0);
  Result := Presenter.FrameVersion;
end;

function TNativeMediaPlayer.CurrentFrame: TImage;
var
  Presenter: TMediaPresenter;
begin
  Presenter := FPresenter;
  if Presenter = nil then
    Exit(nil);
  Result := Presenter.CurrentFrame;
end;

procedure TNativeMediaPlayer.Fail(Code: TMediaErrorCode; const Message: string);
begin
  EnterCriticalSection(FLock);
  if FSnapshot.Error = MediaErrorNone then
  begin
    FSnapshot.Error := Code;
    FSnapshot.ErrorMessage := Message;
  end;
  LeaveCriticalSection(FLock);
  Changed;
end;

function TNativeMediaPlayer.OpenSource: Boolean;
var
  Message: string;
begin
  Result := False;
  try
    FSource.Open;
    Result := True;
  except
    on Error: EMediaUnsupported do
      Fail(MediaErrorUnsupported, 'MEDIA_ELEMENT_ERROR: Format error: ' + Error.Message);
    on Error: EMediaError do
      Fail(MediaErrorUnsupported, 'MEDIA_ELEMENT_ERROR: Format error: ' + Error.Message);
    on Error: Exception do
    begin
      if FSource is TDemuxerPacketSource then
        if TDemuxerPacketSource(FSource).Input.Failed(Message) then
        begin
          Fail(MediaErrorNetwork, Message);
          Exit;
        end;
      if not FControl.Terminated then
        Fail(MediaErrorUnsupported, 'MEDIA_ELEMENT_ERROR: Format error: ' + Error.Message);
    end;
  end;
end;

{ The tracks to play: the first audio and video tracks with decoders. }
procedure TNativeMediaPlayer.Build;
var
  Index: Integer;
  Track: TMediaTrack;
  AudioIndex, VideoIndex: LongInt;
begin
  AudioIndex := -1;
  VideoIndex := -1;
  for Index := 0 to FSource.TrackCount - 1 do
  begin
    Track := FSource.Track(Index);
    if (Track.Kind = mkVideo) and (VideoIndex < 0) and VideoDecoderRegistered(Track.Codec) then
    begin
      FVideoQueue := TMediaPacketQueue.Create(VideoQueueBytes, 600);
      try
        FVideoDecoding := TVideoDecodeAhead.Create(FVideoQueue, Track, 3);
        FVideoTrack := Track;
        VideoIndex := Index;
      except
        on EMediaError do
          FreeAndNil(FVideoQueue);
      end;
    end
    else if (Track.Kind = mkAudio) and (AudioIndex < 0) then
    begin
      FAudioQueue := TMediaPacketQueue.Create(AudioQueueBytes, 2000);
      try
        FAudioDecoding := TAudioDecodeAhead.Create(FAudioQueue, Track, 1000000);
        FAudioTrack := Track;
        AudioIndex := Index;
      except
        on EMediaError do
          FreeAndNil(FAudioQueue);
      end;
    end;
  end;
  if (AudioIndex < 0) and (VideoIndex < 0) then
    raise EMediaUnsupported.Create('no track that can be decoded');
  if FVideoDecoding <> nil then
  begin
    FVideoDecoding.Clock := @ClockNow;
    FVideoDecoding.SkipLateness := 500000;
    FPresenter := TMediaPresenter.Create(FVideoDecoding, FClock);
    FPresenter.InputWaiting := @ReaderWaiting;
  end;
  FReader := TMediaPacketReader.Create(FSource, FAudioQueue, FVideoQueue, AudioIndex, VideoIndex);
end;

function TNativeMediaPlayer.ReaderWaiting: Boolean;
begin
  Result := (FReader <> nil) and FReader.Waiting;
end;

function TNativeMediaPlayer.ClockNow: Int64;
begin
  Result := FClock.Now;
end;

procedure TNativeMediaPlayer.StartAudioOutput;
begin
  if (FAudio <> nil) or (FAudioDecoding = nil) then
    Exit;
  FAudioPrimedAtStart := not FSeekingNow and ((FAudioDecoding.QueuedMicroseconds > 0) or FReader.Ended);
  FAudioStream := AcquireAudioStream;
  FAudio := TMediaAudioOutput.Create(FAudioDecoding, FClock, FAudioStream);
  FAudio.SetVolume(FVolume, FMuted);
  FAudio.SetSpeed(Max(0.0625, FRate));
  { A seek before: its flush is still in the decoded chunks. }
  if FAudioSeekPending then
    FAudio.BeginSeek(FCurrentSeekTarget);
  FAudioSeekPending := False;
end;

procedure TNativeMediaPlayer.StartSeek(Target: Int64; Request: LongInt);
begin
  FCurrentSeekTarget := Target;
  FSeekApplied := Request;
  FSeekingNow := True;
  FAudioPrimedAtStart := False;
  FEndedNow := False;
  FClock.SetStalled(True);
  FClock.Synchronize(Target);
  if FAudio <> nil then
    FAudio.BeginSeek(Target)
  else if FAudioDecoding <> nil then
    FAudioSeekPending := True;
  if FPresenter <> nil then
    FPresenter.BeginSeek(Target);
  if FAudioDecoding <> nil then
    FAudioDecoding.DiscardDecoded;
  if FVideoDecoding <> nil then
    FVideoDecoding.DiscardDecoded;
  FReader.Seek(Target);
end;

procedure TNativeMediaPlayer.ApplyWanted;
var
  WantPlaying, WantMuted, WantVisible, Release: Boolean;
  WantVolume, WantRate: Double;
  Request: LongInt;
  Target: Int64;
begin
  EnterCriticalSection(FLock);
  WantPlaying := FWantPlaying;
  WantVolume := FWantVolume;
  WantMuted := FWantMuted;
  WantRate := FWantRate;
  WantVisible := FWantVisible;
  Request := FSeekRequest;
  Target := FSeekTarget;
  Release := FReleaseWanted;
  FReleaseWanted := False;
  LeaveCriticalSection(FLock);
  if Request <> FSeekApplied then
    StartSeek(Target, Request);
  if (WantVolume <> FVolume) or (WantMuted <> FMuted) then
  begin
    FVolume := WantVolume;
    FMuted := WantMuted;
    if FAudio <> nil then
      FAudio.SetVolume(FVolume, FMuted);
  end;
  if WantRate <> FRate then
  begin
    FRate := WantRate;
    FClock.SetSpeed(Max(0, FRate));
    if FAudio <> nil then
      FAudio.SetSpeed(Max(0.0625, FRate));
  end;
  if WantVisible <> FVisible then
  begin
    FVisible := WantVisible;
    if FPresenter <> nil then
      FPresenter.SetVisible(FVisible);
    FReader.SetKeyFramesOnly(not FVisible);
  end;
  if WantPlaying and FEndedNow and not FSeekingNow then
    { Playing again at the end: the element seeks to the start first. }
    WantPlaying := False;
  if WantPlaying <> FPlaying then
  begin
    FPlaying := WantPlaying;
    if FPlaying then
      StartAudioOutput;
    if FAudio <> nil then
      FAudio.SetPlaying(FPlaying);
    FClock.SetPlaying(FPlaying and (FRate > 0));
  end;
  if Release and not FPlaying and (FPresenter <> nil) then
    FPresenter.ReleaseMemory;
end;

function TNativeMediaPlayer.AudioPrimed: Boolean;
begin
  if FAudio <> nil then
    Result := FAudio.Primed or FAudio.Ended or FAudioPrimedAtStart
  else
    Result := (FAudioDecoding.QueuedMicroseconds > 0) or FReader.Ended;
end;

function TNativeMediaPlayer.AudioReady: Int64;
begin
  if FAudio <> nil then
    Result := FAudio.ReadyMicroseconds
  else
    Result := FAudioDecoding.QueuedMicroseconds;
end;

function TNativeMediaPlayer.AudioEnded: Boolean;
begin
  if FAudio <> nil then
    Result := FAudio.Ended
  else
    Result := FReader.Ended and (FAudioDecoding.QueuedMicroseconds = 0);
end;

procedure TNativeMediaPlayer.Monitor;
var
  Next: TMediaPlayerSnapshot;
  HaveAudio, HaveVideo, Current, Future, Enough, Stalled, Ended, Material, ReaderEnded: Boolean;
  Width, Height: LongInt;
  Position, ReadStart, ReadEnd: Int64;
  Duration: Double;
  Message: string;
begin
  HaveAudio := FAudioDecoding <> nil;
  HaveVideo := FPresenter <> nil;
  ReaderEnded := FReader.Ended;
  { A seek is done when the picture and the sound at the target are in. }
  if FSeekingNow and (not HaveVideo or FPresenter.SeekDone) and (not HaveAudio or AudioPrimed) then
  begin
    FSeekingNow := False;
    FClock.SetStalled(False);
  end;
  Current := not FSeekingNow and (not HaveVideo or FPresenter.SeekDone) and (not HaveAudio or AudioPrimed);
  Future := Current and (not HaveVideo or FPresenter.HasNextFrame or ReaderEnded) and
    (not HaveAudio or (AudioReady > 0) or AudioEnded or ReaderEnded);
  Enough := Future and (ReaderEnded or FSource.Complete or
    ((not HaveAudio or (AudioReady >= EnoughAudioMicroseconds)) and
     (not HaveVideo or (FVideoDecoding.QueuedCount >= EnoughVideoFrames))));
  { Waiting for data while playing: the clock holds still. }
  Stalled := FPlaying and not FSeekingNow and
    ((HaveAudio and (FAudio <> nil) and FAudio.Starving and not FAudio.Ended) or
     (not HaveAudio and HaveVideo and FPresenter.Starving and not FPresenter.Ended));
  if not FSeekingNow then
    FClock.SetStalled(Stalled);
  Ended := ReaderEnded and (not HaveAudio or AudioEnded) and (not HaveVideo or FPresenter.Ended) and
    not FSeekingNow;
  if Ended and not FEndedNow then
  begin
    FEndedNow := True;
    FPlaying := False;
    if FAudio <> nil then
      FAudio.SetPlaying(False);
    FClock.SetPlaying(False);
  end;
  Duration := FSource.Duration;
  Position := ClockNow;
  if FSeekingNow then
    Position := FCurrentSeekTarget;
  if Position < 0 then
    Position := 0;
  if not IsNan(Duration) and not IsInfinite(Duration) and (Position > Duration * 1000000) then
    Position := Round(Duration * 1000000);
  if FEndedNow and not IsNan(Duration) and not IsInfinite(Duration) then
    Position := Round(Duration * 1000000);
  Width := 0;
  Height := 0;
  if HaveVideo then
  begin
    FPresenter.PictureSize(Width, Height);
    if (Width = 0) and (FVideoTrack <> nil) then
    begin
      Width := FVideoTrack.Width;
      Height := FVideoTrack.Height;
      if (FVideoTrack.DisplayWidth > 0) and (FVideoTrack.DisplayHeight > 0) then
      begin
        Width := FVideoTrack.DisplayWidth;
        Height := FVideoTrack.DisplayHeight;
      end;
    end;
  end;
  FReader.ReadSpan(ReadStart, ReadEnd);
  EnterCriticalSection(FLock);
  Next := FSnapshot;
  LeaveCriticalSection(FLock);
  if Enough then
    Next.Readiness := ReadyEnoughData
  else if Future then
    Next.Readiness := ReadyFutureData
  else if Current then
    Next.Readiness := ReadyCurrentData
  else
    Next.Readiness := ReadyMetadata;
  Next.Duration := Duration;
  Next.Position := Position / 1000000;
  Next.VideoWidth := Width;
  Next.VideoHeight := Height;
  Next.HasAudio := HaveAudio;
  Next.HasVideo := HaveVideo;
  Next.Ended := FEndedNow;
  Next.Complete := FSource.Complete;
  Next.Stalled := Stalled;
  Next.Buffered := FSource.Buffered(ReadStart, ReadEnd);
  Next.Seekable := FSource.Seekable;
  if HaveVideo then
  begin
    Next.FrameVersion := FPresenter.FrameVersion;
    FPresenter.Counts(Next.FramesPresented, Next.FramesDropped);
  end;
  if FReader.Failed(Message) and (Next.Error = MediaErrorNone) and not ReaderEnded then
  begin
    Next.Error := MediaErrorDecode;
    Next.ErrorMessage := Message;
  end;
  EnterCriticalSection(FLock);
  { A seek asked for meanwhile is still being done. }
  Next.Seeking := FSeekingNow or (FSeekRequest <> FSeekApplied);
  if not Next.Seeking then
    Next.SeeksDone := FSeekApplied;
  Material := (Next.Readiness <> FSnapshot.Readiness) or (Next.Seeking <> FSnapshot.Seeking) or
    (Next.SeeksDone <> FSnapshot.SeeksDone) or (Next.Ended <> FSnapshot.Ended) or
    (Next.Complete <> FSnapshot.Complete) or (Next.VideoWidth <> FSnapshot.VideoWidth) or
    (Next.VideoHeight <> FSnapshot.VideoHeight) or (Next.Error <> FSnapshot.Error) or
    (Next.Stalled <> FSnapshot.Stalled) or (Next.FrameVersion <> FSnapshot.FrameVersion) or
    not SameDuration(Next.Duration, FSnapshot.Duration) or
    (Length(Next.Buffered) <> Length(FSnapshot.Buffered));
  FSnapshot := Next;
  LeaveCriticalSection(FLock);
  if Material or (FPlaying and (GetTickCount64 - FLastNotify >= PlayingNotifyMilliseconds)) then
  begin
    FLastNotify := GetTickCount64;
    Changed;
  end;
end;

procedure TNativeMediaPlayer.ControlLoop;
begin
  if not OpenSource then
    Exit;
  try
    Build;
  except
    on Error: Exception do
    begin
      Fail(MediaErrorUnsupported, 'MEDIA_ELEMENT_ERROR: ' + Error.Message);
      Exit;
    end;
  end;
  FClock.Synchronize(0);
  EnterCriticalSection(FLock);
  FSnapshot.Readiness := ReadyMetadata;
  FSnapshot.Duration := FSource.Duration;
  LeaveCriticalSection(FLock);
  while not FControl.Terminated do
  begin
    try
      ApplyWanted;
      Monitor;
    except
      on Error: Exception do
        Fail(MediaErrorDecode, Error.Message);
    end;
    RTLEventWaitFor(FWake, MonitorMilliseconds);
  end;
end;

end.
