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
  Tests of what libmedia gives players: time text (shown and typed),
  seek arithmetic, the playback clock, frame scheduling against a
  simulated clock (a decoder keeping up, one falling behind, a pause),
  the playlist (order, shuffle, repeat, moves) and M3U, and the scaling
  YUV converter against ConvertFrameToBgra and known pixels.
}
unit MediaTest.Player;

{$mode objfpc}
{$H+}

interface

procedure RunPlayerTests;

implementation

uses
  SysUtils,
  TestChecks,
  Media.Frames,
  Media.Packets,
  Media.TimeText,
  Media.SeekPositions,
  Media.PlaybackClock,
  Media.FrameScheduling,
  Media.Playlists,
  Media.M3u,
  Media.VideoScaling;

procedure TestTimeText;
var
  Value: Int64;
begin
  Check(FormatPlaybackTime(0, False) = '00:00', 'time 0');
  Check(FormatPlaybackTime(83999999, False) = '01:23', 'time rounds down');
  Check(FormatPlaybackTime(3723000000, True) = '1:02:03', 'time with hours');
  Check(FormatPlaybackTime(-5, False) = '00:00', 'negative time');
  Check(FormatPreciseTime(83456789) = '00:01:23.456', 'precise time');
  Check(FormatTimeDisplay(83000000, 296000000) = '01:23 / 04:56', 'time display');
  Check(FormatTimeDisplay(83000000, 3600000000) = '0:01:23 / 1:00:00', 'time display with hours');
  Check(FormatTimeDisplay(83000000, -1) = '01:23', 'time display without total');
  Check(TimesNeedHours(3600000000) and not TimesNeedHours(3599999999), 'hours from an hour');
  Check(ParsePlaybackTime('90', Value) and (Value = 90000000), 'parse seconds');
  Check(ParsePlaybackTime('1:30', Value) and (Value = 90000000), 'parse minutes');
  Check(ParsePlaybackTime(' 0:01:30.5 ', Value) and (Value = 90500000), 'parse hours and fraction');
  Check(ParsePlaybackTime('1.25', Value) and (Value = 1250000), 'parse fraction of seconds');
  Check(ParsePlaybackTime('.5', Value) and (Value = 500000), 'parse bare fraction');
  Check(not ParsePlaybackTime('1:75', Value), 'refuse 75 seconds');
  Check(not ParsePlaybackTime('1:2:3:4', Value), 'refuse four parts');
  Check(not ParsePlaybackTime('abc', Value) and not ParsePlaybackTime('', Value), 'refuse words');
  Check(not ParsePlaybackTime('1:', Value), 'refuse empty part');
end;

procedure TestSeekPositions;
var
  Track: TMediaTrack;
begin
  Check(TimeAtOffset(50, 200, 100000000) = 25000000, 'time at a quarter');
  Check(TimeAtOffset(-3, 200, 100000000) = 0, 'time before the bar');
  Check(TimeAtOffset(250, 200, 100000000) = 100000000, 'time past the bar');
  Check(TimeAtOffset(10, 200, -1) = 0, 'time of unknown length');
  Check(OffsetOfTime(25000000, 100000000, 200) = 50, 'offset of a quarter');
  Check(OffsetOfTime(200000000, 100000000, 200) = 200, 'offset past the end');
  Check(SteppedTime(3000000, -5000000, 60000000) = 0, 'step back past the start');
  Check(SteppedTime(58000000, 5000000, 60000000) = 60000000, 'step past the end');
  Check(SteppedTime(58000000, 5000000, -1) = 63000000, 'step without a length');
  Track := TMediaTrack.Create;
  try
    Track.FrameRateNumerator := 30000;
    Track.FrameRateDenominator := 1001;
    Check(FrameDurationOf(Track, 40000) = 33366, 'frame of 29.97 fps');
    Track.FrameRateNumerator := 0;
    Check(FrameDurationOf(Track, 40000) = 40000, 'frame of unknown rate');
  finally
    Track.Free;
  end;
  Check(ResumePosition(2000000, 600000000, 5000000) = 0, 'resume near the start');
  Check(ResumePosition(598000000, 600000000, 5000000) = 0, 'resume near the end');
  Check(ResumePosition(300000000, 600000000, 5000000) = 300000000, 'resume in the middle');
end;

procedure TestPlaybackClock;
var
  Clock: TPlaybackClock;
begin
  Clock := TPlaybackClock.Create;
  try
    Clock.Synchronize(0, 1000);
    Check(Clock.MediaTime(5000) = 0, 'clock stopped at first');
    Clock.Start(1000);
    Check(Clock.MediaTime(41000) = 40000, 'clock runs');
    Clock.Synchronize(39000, 41000);
    Check(Clock.MediaTime(51000) = 49000, 'clock follows the audio');
    Clock.Pause(51000);
    Check(Clock.MediaTime(900000) = 49000, 'clock frozen while paused');
    Clock.Start(900000);
    Clock.SetSpeed(2, 900000);
    Check(Clock.MediaTime(910000) = 69000, 'clock at double speed');
    Clock.SetSpeed(0, 910000);
    Check(Clock.Speed = 2, 'speed 0 refused');
  finally
    Clock.Free;
  end;
end;

{ Simulated playback of 25 fps frames: decoding frame I takes
  SlowTime when I is a positive multiple of 25 (a key frame), else
  FastTime, the decoder working up to four frames ahead of the player,
  and showing a frame takes PresentTime; the clock is the simulated
  time. Counts what was presented and dropped over Frames frames, and
  the longest time without a new picture. }
procedure Simulate(SlowTime, FastTime, PresentTime: Int64; Frames: LongInt; out Presented, Dropped: Int64;
  out LongestGap: Int64);
const
  FrameTime = 40000;
  QueueLength = 4;
var
  Scheduler: TFrameScheduler;
  Ready, Taken: array of Int64;
  Known: LongInt;
  Now, Wait, LastShown, Next, Start, Cost: Int64;
  Index: LongInt;
  Decision: TFrameDecision;

  { When frame K is decoded: after frame K - 1, once there is room. }
  function ReadyAt(K: LongInt): Int64;
  begin
    while Known < K do
    begin
      Inc(Known);
      Start := 0;
      if Known > 0 then
        Start := Ready[Known - 1];
      if (Known >= QueueLength) and (Taken[Known - QueueLength] > Start) then
        Start := Taken[Known - QueueLength];
      if (Known > 0) and (Known mod 25 = 0) then
        Cost := SlowTime
      else
        Cost := FastTime;
      Ready[Known] := Start + Cost;
    end;
    Result := Ready[K];
  end;

begin
  Ready := nil;
  Taken := nil;
  SetLength(Ready, Frames + 1);
  SetLength(Taken, Frames + 1);
  Known := -1;
  Scheduler := TFrameScheduler.Create;
  try
    Now := ReadyAt(0);
    LastShown := Now;
    LongestGap := 0;
    for Index := 0 to Frames - 1 do
    begin
      if Now < ReadyAt(Index) then
        Now := ReadyAt(Index);
      Taken[Index] := Now;
      repeat
        { The next frame can only be decoded once this one was taken. }
        if (Index + 1 <= Frames) and (ReadyAt(Index + 1) <= Now) then
          Next := Int64(Index + 1) * FrameTime
        else
          Next := NoTimestamp;
        Decision := Scheduler.Decide(Int64(Index) * FrameTime, Next, Now, Wait);
        if Decision = FrameWait then
          Inc(Now, Wait);
      until Decision <> FrameWait;
      if Decision = FramePresent then
      begin
        if Now - LastShown > LongestGap then
          LongestGap := Now - LastShown;
        LastShown := Now;
        Inc(Now, PresentTime);
      end;
    end;
    Presented := Scheduler.Presented;
    Dropped := Scheduler.Dropped;
  finally
    Scheduler.Free;
  end;
end;

procedure TestFrameScheduling;
var
  Scheduler: TFrameScheduler;
  Wait, Presented, Dropped, Gap: Int64;
begin
  Scheduler := TFrameScheduler.Create;
  try
    Check(Scheduler.Decide(100000, 140000, 50000, Wait) = FrameWait, 'early frame waits');
    Check(Wait = 20000, 'a wait is at most MaximumWait');
    Check(Scheduler.Decide(100000, 140000, 98000, Wait) = FramePresent, 'frame within tolerance shown');
    Check(Scheduler.Decide(100000, 140000, 120000, Wait) = FramePresent, 'late frame shown when the next is not due');
    Check(Scheduler.Decide(100000, 140000, 150000, Wait) = FrameDrop, 'late frame dropped when the next is due');
    Check(Scheduler.Decide(100000, NoTimestamp, 150000, Wait) = FramePresent, 'late frame shown without a next');
    Check((Scheduler.Presented = 3) and (Scheduler.Dropped = 1), 'counters');
    Scheduler.Reset;
    Check((Scheduler.Presented = 0) and (Scheduler.Dropped = 0), 'counters reset');
  finally
    Scheduler.Free;
  end;
  { A decoder keeping up drops nothing. }
  Simulate(10000, 10000, 5000, 250, Presented, Dropped, Gap);
  Check((Presented = 250) and (Dropped = 0), 'fast decoder: every frame shown');
  { Slow key frames (300 ms), fast others (10 ms) and 20 ms to show a frame:
    after each key frame the frames due meanwhile are dropped to catch
    up, every frame is decided
    and pictures keep coming. }
  Simulate(300000, 10000, 20000, 250, Presented, Dropped, Gap);
  Check(Dropped > 0, 'bursty decoder: frames dropped (' + IntToStr(Dropped) + ')');
  Check(Presented + Dropped = 250, 'bursty decoder: every frame decided');
  Check(Dropped < 100, 'bursty decoder: most frames shown (' + IntToStr(Presented) + ')');
  Check(Gap <= 300000 + 2 * 40000, 'bursty decoder: no long gap (' + IntToStr(Gap) + ' us)');
end;

procedure TestPlaylist;
var
  List: TPlaylist;
  Seen: array[0..4] of Boolean;
  Index, Step, Next: LongInt;
  AllSeen: Boolean;
  Copy: TPlaylist;
  Text: string;
begin
  List := TPlaylist.Create;
  try
    List.Add('/v/a.webm');
    List.Add('/v/b.mkv', 'Second', 61000000);
    List.Add('/v/c.mp4');
    Check(List.Count = 3, 'playlist count');
    Check(List.NextIndex = 0, 'first comes first');
    List.Current := 2;
    Check(List.NextIndex = -1, 'end without repeat');
    List.RepeatMode := RepeatPlaylist;
    Check(List.NextIndex = 0, 'repeat goes round');
    List.Current := 0;
    Check(List.PreviousIndex = 2, 'repeat goes round backwards');
    List.RepeatMode := RepeatOne;
    Check(List.NextIndex = 0, 'repeat one');
    List.RepeatMode := RepeatOff;
    List.Current := 1;
    List.Move(1, 0);
    Check((List.Current = 0) and (List[0].Path = '/v/b.mkv'), 'moved entry stays current');
    List.Move(2, 0);
    Check((List.Current = 1) and (List[0].Path = '/v/c.mp4'), 'current follows a move before it');
    List.Delete(0);
    Check((List.Current = 0) and (List.Count = 2), 'current follows a delete before it');
    List.Delete(0);
    Check(List.Current = -1, 'deleting the current entry');
    Check(List.DisplayName(0) = 'a.webm', 'display name from the file');
    List.Clear;
    for Index := 0 to 4 do
      List.Add('/v/' + IntToStr(Index));
    List.Reseed(12345);
    List.Current := 3;
    List.Shuffle := True;
    for Index := 0 to 4 do
      Seen[Index] := False;
    Seen[3] := True;
    for Step := 1 to 4 do
    begin
      Next := List.NextIndex;
      if Next >= 0 then
      begin
        Seen[Next] := True;
        List.Current := Next;
      end;
    end;
    AllSeen := True;
    for Index := 0 to 4 do
      AllSeen := AllSeen and Seen[Index];
    Check(AllSeen, 'shuffle plays every entry');
    Check(List.NextIndex = -1, 'shuffle ends without repeat');
    { M3U both ways. }
    List.Shuffle := False;
    List.Clear;
    List.Add('/v/first.webm', 'First clip', 93000000);
    List.Add('/v/second.mkv');
    Text := WriteM3u(List);
    Check(Text = '#EXTM3U'#10'#EXTINF:93,First clip'#10'/v/first.webm'#10'#EXTINF:-1,second.mkv'#10 +
      '/v/second.mkv'#10, 'M3U written');
    Copy := TPlaylist.Create;
    try
      Check(ReadM3u(#$EF#$BB#$BF'#EXTM3U'#13#10'#EXTINF:12.5,Title one'#13#10'one.webm'#13#10#13#10 +
        '# a comment'#10'/abs/two.mp3'#10'http://host/three.ogg'#10, '/music', Copy) = 3, 'M3U read');
      Check((Copy[0].Path = '/music/one.webm') and (Copy[0].Title = 'Title one') and (Copy[0].Duration = 12500000),
        'M3U extended entry');
      Check((Copy[1].Path = '/abs/two.mp3') and (Copy[1].Duration = -1), 'M3U absolute entry');
      Check(Copy[2].Path = 'http://host/three.ogg', 'M3U URL kept');
    finally
      Copy.Free;
    end;
  finally
    List.Free;
  end;
end;

{ A 4:2:0 frame of Width x Height with a gradient and coloured chroma. }
procedure MakeFrame(out Frame: TVideoFrame; Width, Height, BitDepth: LongInt; Layout: TPixelLayout);
var
  X, Y, Plane, Value: LongInt;
begin
  AllocateVideoFrame(Frame, Width, Height, BitDepth, Layout);
  Frame.MatrixCoefficients := MatrixBt709;
  for Plane := 0 to 2 do
    for Y := 0 to Frame.Planes[Plane].Height - 1 do
      for X := 0 to Frame.Planes[Plane].Width - 1 do
      begin
        if Plane = 0 then
          Value := 16 + (X * 7 + Y * 3) mod 220
        else if Plane = 1 then
          Value := 40 + (X * 11) mod 180
        else
          Value := 60 + (Y * 13) mod 160;
        if BitDepth > 8 then
        begin
          Value := Value shl (BitDepth - 8);
          Frame.Planes[Plane].Data[Y * Frame.Planes[Plane].Stride + X * 2] := Value and $FF;
          Frame.Planes[Plane].Data[Y * Frame.Planes[Plane].Stride + X * 2 + 1] := Value shr 8;
        end
        else
          Frame.Planes[Plane].Data[Y * Frame.Planes[Plane].Stride + X] := Value;
      end;
end;

function LargestDifference(const First, Second: array of LongWord): LongInt;
var
  Index, Channel, Difference: LongInt;
begin
  Result := 0;
  for Index := 0 to High(First) do
    for Channel := 0 to 2 do
    begin
      Difference := Abs(LongInt((First[Index] shr (Channel * 8)) and $FF) -
        LongInt((Second[Index] shr (Channel * 8)) and $FF));
      if Difference > Result then
        Result := Difference;
    end;
end;

procedure TestVideoScaling;
var
  Frame: TVideoFrame;
  Reference, Scaled: array of LongWord;
  Scaler: TVideoScaler;
  Index, X, Y: LongInt;
  Uniform: Boolean;
  Layout: TPixelLayout;
begin
  Scaler := TVideoScaler.Create;
  try
    for Layout in [pl420, pl422, pl444] do
    begin
      MakeFrame(Frame, 37, 21, 8, Layout);
      Reference := nil;
      Scaled := nil;
      SetLength(Reference, 37 * 21);
      SetLength(Scaled, 37 * 21);
      ConvertFrameToBgra(Frame, @Reference[0], 37 * 4);
      Scaler.Convert(Frame, @Scaled[0], 37 * 4, 37, 21, ScaleNearest);
      Check(LargestDifference(Reference, Scaled) <= 1, 'scaler at its own size, layout ' + IntToStr(Ord(Layout)));
      Scaler.Convert(Frame, @Scaled[0], 37 * 4, 37, 21, ScaleBilinear);
      Check(LargestDifference(Reference, Scaled) <= 1, 'bilinear at its own size, layout ' + IntToStr(Ord(Layout)));
    end;
    { Part of a zoomed picture equals that part of the whole. }
    MakeFrame(Frame, 37, 21, 8, pl420);
    SetLength(Reference, 90 * 50);
    SetLength(Scaled, 30 * 20);
    Scaler.Convert(Frame, @Reference[0], 90 * 4, 90, 50, ScaleBilinear);
    Scaler.Prepare(Frame, 90, 50, ScaleBilinear, 40, 17, 30, 20);
    Scaler.ConvertRows(Frame, @Scaled[0], 30 * 4, 0, 20);
    Uniform := True;
    for Y := 0 to 19 do
      for X := 0 to 29 do
        Uniform := Uniform and (Scaled[Y * 30 + X] = Reference[(Y + 17) * 90 + X + 40]);
    Check(Uniform, 'visible part of a zoomed picture');
    MakeFrame(Frame, 32, 16, 10, pl420);
    SetLength(Reference, 32 * 16);
    SetLength(Scaled, 32 * 16);
    ConvertFrameToBgra(Frame, @Reference[0], 32 * 4);
    Scaler.Convert(Frame, @Scaled[0], 32 * 4, 32, 16, ScaleNearest);
    Check(LargestDifference(Reference, Scaled) <= 1, 'scaler with 10-bit samples');
    { BT.709 limited range: Y 235 with neutral chroma is white, Y 16 is
      black; a uniform frame scales to a uniform picture. }
    AllocateVideoFrame(Frame, 16, 8, 8, pl420);
    Frame.MatrixCoefficients := MatrixBt709;
    FillChar(Frame.Planes[0].Data[0], Length(Frame.Planes[0].Data), 235);
    FillChar(Frame.Planes[1].Data[0], Length(Frame.Planes[1].Data), 128);
    FillChar(Frame.Planes[2].Data[0], Length(Frame.Planes[2].Data), 128);
    SetLength(Scaled, 50 * 30);
    Scaler.Convert(Frame, @Scaled[0], 50 * 4, 50, 30, ScaleBilinear);
    Uniform := True;
    for Index := 0 to High(Scaled) do
      Uniform := Uniform and (Scaled[Index] = $FFFFFFFF);
    Check(Uniform, 'white frame scaled up stays white');
    FillChar(Frame.Planes[0].Data[0], Length(Frame.Planes[0].Data), 16);
    SetLength(Scaled, 5 * 3);
    Scaler.Convert(Frame, @Scaled[0], 5 * 4, 5, 3, ScaleNearest);
    Check(Scaled[7] = $FF000000, 'black frame scaled down stays black');
    { Pure red in BT.709 limited range: Y 63, Cb 102, Cr 240. }
    FillChar(Frame.Planes[0].Data[0], Length(Frame.Planes[0].Data), 63);
    FillChar(Frame.Planes[1].Data[0], Length(Frame.Planes[1].Data), 102);
    FillChar(Frame.Planes[2].Data[0], Length(Frame.Planes[2].Data), 240);
    Scaler.Convert(Frame, @Scaled[0], 5 * 4, 5, 3, ScaleBilinear);
    Check((Scaled[0] and $FFFFFF) shr 16 >= 253, 'red stays red (red)');
    Check(((Scaled[0] shr 8) and $FF) <= 2, 'red stays red (green)');
    Check((Scaled[0] and $FF) <= 2, 'red stays red (blue)');
    { Upscaling a two-column frame 2x with nearest gives the columns
      doubled. }
    AllocateVideoFrame(Frame, 2, 2, 8, pl444);
    Frame.MatrixCoefficients := MatrixBt709;
    FillChar(Frame.Planes[1].Data[0], Length(Frame.Planes[1].Data), 128);
    FillChar(Frame.Planes[2].Data[0], Length(Frame.Planes[2].Data), 128);
    for Y := 0 to 1 do
    begin
      Frame.Planes[0].Data[Y * Frame.Planes[0].Stride] := 16;
      Frame.Planes[0].Data[Y * Frame.Planes[0].Stride + 1] := 235;
    end;
    SetLength(Scaled, 4 * 4);
    Scaler.Convert(Frame, @Scaled[0], 4 * 4, 4, 4, ScaleNearest);
    Uniform := True;
    for Y := 0 to 3 do
      for X := 0 to 3 do
        if X < 2 then
          Uniform := Uniform and (Scaled[Y * 4 + X] = $FF000000)
        else
          Uniform := Uniform and (Scaled[Y * 4 + X] = $FFFFFFFF);
    Check(Uniform, 'nearest doubling');
  finally
    Scaler.Free;
  end;
end;

procedure RunPlayerTests;
begin
  TestTimeText;
  TestSeekPositions;
  TestPlaybackClock;
  TestFrameScheduling;
  TestPlaylist;
  TestVideoScaling;
end;

end.
