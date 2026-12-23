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
  How the display server keeps up, always measured and written to the
  system's log (Sys.Logging, source displayserver; on a live system also
  the boot medium's user-N.log: LogService.UserLogMirror), not to its
  output, where every ten seconds a line would land in the middle of
  whatever the terminal shows; --statistics (StatisticsOnOutput) writes
  them to the output as well, for tests that read them there. Every ten seconds in
  which something was presented or the pointer was moved, two lines:

    displayserver: 10 s: 58 frames/s, compose 450 us average, present
      310 us average, 4200 us slowest, 9000 pixels a frame; loop 92%
      waiting, longest turn 6 ms
    displayserver: pointer 10 s: 120 touchpad frames/s, 0 mouse
      motions/s, 118 moves/s; input to screen 4 ms last, 9 ms worst

  frames: turns of the loop that put something on a screen; compose:
  the time of drawing the damage into the back buffers, a frame that
  had any; present: the
  time of those copies to the framebuffer (a slow one is video memory
  written slowly, or a large one); the loop's waiting share and its
  longest turn (the work between two waits: input, programs' requests,
  composing, presenting); touchpad frames and mouse motions: what the
  kernel delivered (mouse motions count a tablet's positions too); moves: those that moved the pointer; input to
  screen: from the kernel's time of the input that moved the pointer to
  the end of the frame that showed it.

  A present over 50 ms, a turn over 100 ms or an input shown more than
  100 ms after it came are said at once as well, at most once a second
  (with how many more there were).
}
unit Server.FrameStatistics;

{$mode objfpc}
{$H+}

interface

{ The loop's wait began and ended. }
procedure NoteWaitBegins;
procedure NoteWaitEnds;
{ Composing a frame's damage took Nanoseconds. }
procedure NoteCompose(Nanoseconds: Int64);
{ A present pass of Pixels pixels took Nanoseconds. }
procedure NotePresent(Pixels: Int64; Nanoseconds: Int64);
{ Input the kernel stamped at Time (its milliseconds since the start). }
procedure NoteTouchFrame;
procedure NoteMouseMotion;
{ The pointer moved, for input stamped Time. }
procedure NotePointerMoved(Time: QWord);
{ The frame is presented (after composing): input-to-screen delays end,
  and the summary is written when due. }
procedure EndFrame;

var
  { Also write the lines to the output (displayserver --statistics). }
  StatisticsOnOutput: Boolean = False;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Streams,
  Sys.LogRecords,
  Sys.Logging;

const
  SummaryMilliseconds = 10000;
  AlarmIntervalMilliseconds = 1000;
  SlowPresentNanoseconds = 50 * 1000000;
  SlowTurnMilliseconds = 100;
  SlowInputMilliseconds = 100;

type
  TWindowCounts = record
    Started: Int64;
    Frames: QWord;
    Composes: QWord;
    ComposeNanoseconds: Int64;
    PresentPasses: QWord;
    PresentNanoseconds: Int64;
    SlowestPresent: Int64;
    Pixels: QWord;
    WaitingNanoseconds: Int64;
    LongestTurnNanoseconds: Int64;
    TouchFrames: QWord;
    MouseMotions: QWord;
    PointerMoves: QWord;
    LastInputDelay: Int64;
    WorstInputDelay: Int64;
  end;

var
  Counts: TWindowCounts;
  WaitBegan: Int64;
  TurnBegan: Int64;
  { The oldest input whose pointer move is not on the screen yet (0: none). }
  PendingInputTime: QWord;
  PresentedThisTurn: Boolean;
  LastAlarm: Int64;
  AlarmsHeld: QWord;

function NowNanoseconds: Int64;
begin
  Result := KernelGetTime(TimeUptimeNanoseconds);
end;

function NowMilliseconds: Int64;
begin
  Result := KernelGetTime(TimeUptimeMilliseconds);
end;

procedure Say(const Text: string; Severity: TLogSeverity = SeverityInfo);
begin
  LogEvent('displayserver', Severity, 0, Text, []);
  if StatisticsOnOutput then
  begin
    WriteString(StandardOutput, 'displayserver: ' + Text + #10);
    FlushStream(StandardOutput);
  end;
end;

procedure Alarm(const Text: string);
var
  Now: Int64;
begin
  Now := NowMilliseconds;
  if (LastAlarm <> 0) and (Now - LastAlarm < AlarmIntervalMilliseconds) then
  begin
    Inc(AlarmsHeld);
    Exit;
  end;
  LastAlarm := Now;
  if AlarmsHeld > 0 then
    Say(Format('slow: %s (%u more not said)', [Text, AlarmsHeld]), SeverityWarning)
  else
    Say('slow: ' + Text, SeverityWarning);
  AlarmsHeld := 0;
end;

procedure NoteWaitBegins;
var
  Now: Int64;
  Turn: Int64;
begin
  Now := NowNanoseconds;
  WaitBegan := Now;
  if TurnBegan = 0 then
    Exit;
  Turn := Now - TurnBegan;
  if Turn > Counts.LongestTurnNanoseconds then
    Counts.LongestTurnNanoseconds := Turn;
  if Turn div 1000000 > SlowTurnMilliseconds then
    Alarm(Format('a turn of the loop took %d ms', [Turn div 1000000]));
end;

procedure NoteWaitEnds;
var
  Now: Int64;
begin
  Now := NowNanoseconds;
  if WaitBegan <> 0 then
    Inc(Counts.WaitingNanoseconds, Now - WaitBegan);
  TurnBegan := Now;
  if Counts.Started = 0 then
    Counts.Started := NowMilliseconds;
end;

procedure NotePresent(Pixels: Int64; Nanoseconds: Int64);
begin
  PresentedThisTurn := True;
  Inc(Counts.PresentPasses);
  Inc(Counts.PresentNanoseconds, Nanoseconds);
  Inc(Counts.Pixels, Pixels);
  if Nanoseconds > Counts.SlowestPresent then
    Counts.SlowestPresent := Nanoseconds;
  if Nanoseconds > SlowPresentNanoseconds then
    Alarm(Format('a present of %d pixels took %d ms', [Pixels, Nanoseconds div 1000000]));
end;

procedure NoteCompose(Nanoseconds: Int64);
begin
  Inc(Counts.Composes);
  Inc(Counts.ComposeNanoseconds, Nanoseconds);
end;

procedure NoteTouchFrame;
begin
  Inc(Counts.TouchFrames);
end;

procedure NoteMouseMotion;
begin
  Inc(Counts.MouseMotions);
end;

procedure NotePointerMoved(Time: QWord);
begin
  Inc(Counts.PointerMoves);
  if (PendingInputTime = 0) and (Time <> 0) then
    PendingInputTime := Time;
end;

function PerSecond(Count: QWord; Milliseconds: Int64): QWord;
begin
  if Milliseconds <= 0 then
    Exit(0);
  Result := (Count * 1000 + QWord(Milliseconds) div 2) div QWord(Milliseconds);
end;

procedure SaySummary(Window: Int64);
var
  Average: Int64;
  ComposeAverage: Int64;
  PerFrame: QWord;
  Waiting: Int64;
begin
  Average := 0;
  if Counts.PresentPasses > 0 then
    Average := Counts.PresentNanoseconds div Int64(Counts.PresentPasses);
  ComposeAverage := 0;
  if Counts.Composes > 0 then
    ComposeAverage := Counts.ComposeNanoseconds div Int64(Counts.Composes);
  PerFrame := 0;
  if Counts.Frames > 0 then
    PerFrame := Counts.Pixels div Counts.Frames;
  Waiting := (Counts.WaitingNanoseconds div 1000000) * 100 div Window;
  Say(Format('%d s: %u frames/s, compose %d us average, present %d us average, %d us slowest, %u pixels a frame; ' +
    'loop %d%% waiting, longest turn %d ms', [Window div 1000, PerSecond(Counts.Frames, Window),
    ComposeAverage div 1000, Average div 1000,
    Counts.SlowestPresent div 1000, PerFrame, Waiting, Counts.LongestTurnNanoseconds div 1000000]));
  if (Counts.TouchFrames > 0) or (Counts.MouseMotions > 0) or (Counts.PointerMoves > 0) then
    Say(Format('pointer %d s: %u touchpad frames/s, %u mouse motions/s, %u moves/s; input to screen %d ms last, ' +
      '%d ms worst', [Window div 1000, PerSecond(Counts.TouchFrames, Window), PerSecond(Counts.MouseMotions, Window),
      PerSecond(Counts.PointerMoves, Window), Counts.LastInputDelay, Counts.WorstInputDelay]));
end;

procedure EndFrame;
var
  Now: Int64;
  Delay: Int64;
  Window: Int64;
begin
  if PresentedThisTurn then
    Inc(Counts.Frames);
  Now := NowMilliseconds;
  if PendingInputTime <> 0 then
  begin
    Delay := Now - Int64(PendingInputTime);
    if Delay < 0 then
      Delay := 0;
    Counts.LastInputDelay := Delay;
    if Delay > Counts.WorstInputDelay then
      Counts.WorstInputDelay := Delay;
    PendingInputTime := 0;
    if Delay > SlowInputMilliseconds then
      Alarm(Format('the pointer was shown %d ms after its input', [Delay]));
  end;
  PresentedThisTurn := False;
  if Counts.Started = 0 then
    Exit;
  Window := Now - Counts.Started;
  if Window < SummaryMilliseconds then
    Exit;
  if (Counts.Frames > 0) or (Counts.PointerMoves > 0) or (Counts.TouchFrames > 0) or (Counts.MouseMotions > 0) then
    SaySummary(Window);
  Counts := Default(TWindowCounts);
  Counts.Started := Now;
end;

end.
