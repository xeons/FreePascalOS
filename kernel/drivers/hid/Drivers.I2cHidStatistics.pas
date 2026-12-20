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
  How an I2C HID device's thread keeps up, for the boot log (a slow or
  jumpy pointer on a real laptop is otherwise not seen in it). Every
  ten seconds in which the device sent reports, one line:

    [i2c-hid] \_SB_.I2CD.TPAD: 10 s: 99 polls/s, 120 reports/s, 0 failed,
      longest gap 14 ms, slowest read 2 ms, most reads in a poll 2,
      120 attention interrupts/s, processor 5

  polls: turns of the thread's loop (a polled device's period is 10 ms,
  so about 100); reports: inputs that carried one; the longest gap
  between two turns (a starved thread, or a timer that woke it late,
  shows here); the slowest read (an I2C transfer that waited); the most
  reads one turn made (a device with a queue of reports); the attention
  line's interrupts (0 with reports coming: the line's interrupt does
  not arrive and the thread's 8 ms look finds them). The first
  attention interrupt is said once too. A gap over
  100 ms or a read over 50 ms is logged at once as well, at most once a
  second (with how many such were not logged).

  The line is written after the thread's I/O, never inside a transfer.
}
unit Drivers.I2cHidStatistics;

{$mode objfpc}

interface

type
  TI2cHidStatistics = record
    WindowStart: QWord;
    LastTurn: QWord;
    Polls: QWord;
    Reports: QWord;
    Failures: QWord;
    LongestGap: QWord;
    SlowestRead: QWord;
    MostReadsInTurn: LongWord;
    LastAlarm: QWord;
    AlarmsHeld: QWord;
    { The attention count when the window began. }
    AttentionsAtStart: QWord;
    FirstAttentionSaid: Boolean;
  end;

procedure ResetI2cHidStatistics(var Statistics: TI2cHidStatistics);
{ A turn of the thread's loop begins (before its reads). }
procedure NoteI2cHidTurn(var Statistics: TI2cHidStatistics; Path: PChar);
{ A read took Nanoseconds; Report: it carried a report; Failed: it failed. }
procedure NoteI2cHidRead(var Statistics: TI2cHidStatistics; Path: PChar; Nanoseconds: QWord; Report, Failed: Boolean);
{ The turn made Reads reads; Attentions: the attention interrupts so far.
  The summary is written when due. }
procedure EndI2cHidTurn(var Statistics: TI2cHidStatistics; Path: PChar; Reads: LongWord; Attentions: QWord);

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Processors,
  Debug.Output;

const
  NanosecondsPerMillisecond = 1000000;
  WindowMilliseconds = 10000;
  GapAlarmMilliseconds = 100;
  ReadAlarmMilliseconds = 50;
  AlarmIntervalMilliseconds = 1000;

procedure ResetI2cHidStatistics(var Statistics: TI2cHidStatistics);
begin
  ZeroMemory(@Statistics, SizeOf(Statistics));
  Statistics.WindowStart := UptimeMilliseconds;
end;

procedure Alarm(var Statistics: TI2cHidStatistics; Path: PChar; What: PChar; Milliseconds: QWord);
var
  Now: QWord;
begin
  Now := UptimeMilliseconds;
  if (Statistics.LastAlarm <> 0) and (Now - Statistics.LastAlarm < AlarmIntervalMilliseconds) then
  begin
    Inc(Statistics.AlarmsHeld);
    Exit;
  end;
  Statistics.LastAlarm := Now;
  DebugBeginMessage;
  DebugWriteTag('i2c-hid');
  DebugWrite(Path);
  DebugWrite(': slow: ');
  DebugWrite(What);
  DebugWriteDecimal(Milliseconds);
  DebugWrite(' ms on processor ');
  DebugWriteDecimal(CurrentProcessorIndex);
  if Statistics.AlarmsHeld > 0 then
  begin
    DebugWrite(' (');
    DebugWriteDecimal(Statistics.AlarmsHeld);
    DebugWrite(' more not logged)');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  Statistics.AlarmsHeld := 0;
end;

procedure NoteI2cHidTurn(var Statistics: TI2cHidStatistics; Path: PChar);
var
  Now: QWord;
  Gap: QWord;
begin
  Now := UptimeMilliseconds;
  Inc(Statistics.Polls);
  if Statistics.LastTurn <> 0 then
  begin
    Gap := Now - Statistics.LastTurn;
    if Gap > Statistics.LongestGap then
      Statistics.LongestGap := Gap;
    if Gap > GapAlarmMilliseconds then
      Alarm(Statistics, Path, 'the thread''s turns were ', Gap);
  end;
  Statistics.LastTurn := Now;
end;

procedure NoteI2cHidRead(var Statistics: TI2cHidStatistics; Path: PChar; Nanoseconds: QWord; Report, Failed: Boolean);
var
  Milliseconds: QWord;
begin
  Milliseconds := Nanoseconds div NanosecondsPerMillisecond;
  if Milliseconds > Statistics.SlowestRead then
    Statistics.SlowestRead := Milliseconds;
  if Report then
    Inc(Statistics.Reports);
  if Failed then
    Inc(Statistics.Failures);
  if Milliseconds > ReadAlarmMilliseconds then
    Alarm(Statistics, Path, 'a read took ', Milliseconds);
end;

function PerSecond(Count, Milliseconds: QWord): QWord;
begin
  if Milliseconds = 0 then
    Exit(0);
  Result := (Count * 1000 + Milliseconds div 2) div Milliseconds;
end;

procedure EndI2cHidTurn(var Statistics: TI2cHidStatistics; Path: PChar; Reads: LongWord; Attentions: QWord);
var
  Now: QWord;
  Window: QWord;
begin
  if (Attentions > 0) and not Statistics.FirstAttentionSaid then
  begin
    Statistics.FirstAttentionSaid := True;
    DebugBeginMessage;
    DebugWriteTag('i2c-hid');
    DebugWrite(Path);
    DebugWriteLine(': the first attention interrupt came: the line works');
    DebugEndMessage;
  end;
  if Reads > Statistics.MostReadsInTurn then
    Statistics.MostReadsInTurn := Reads;
  Now := UptimeMilliseconds;
  Window := Now - Statistics.WindowStart;
  if Window < WindowMilliseconds then
    Exit;
  { Quiet windows (no finger on the pad) say nothing. }
  if (Statistics.Reports > 0) or (Statistics.Failures > 0) then
  begin
    DebugBeginMessage;
    DebugWriteTag('i2c-hid');
    DebugWrite(Path);
    DebugWrite(': ');
    DebugWriteDecimal(Window div 1000);
    DebugWrite(' s: ');
    DebugWriteDecimal(PerSecond(Statistics.Polls, Window));
    DebugWrite(' polls/s, ');
    DebugWriteDecimal(PerSecond(Statistics.Reports, Window));
    DebugWrite(' reports/s, ');
    DebugWriteDecimal(Statistics.Failures);
    DebugWrite(' failed, longest gap ');
    DebugWriteDecimal(Statistics.LongestGap);
    DebugWrite(' ms, slowest read ');
    DebugWriteDecimal(Statistics.SlowestRead);
    DebugWrite(' ms, most reads in a poll ');
    DebugWriteDecimal(Statistics.MostReadsInTurn);
    DebugWrite(', ');
    DebugWriteDecimal(PerSecond(Attentions - Statistics.AttentionsAtStart, Window));
    DebugWrite(' attention interrupts/s, processor ');
    DebugWriteDecimal(CurrentProcessorIndex);
    DebugWriteLine('');
    DebugEndMessage;
  end;
  Statistics.WindowStart := Now;
  Statistics.AttentionsAtStart := Attentions;
  Statistics.Polls := 0;
  Statistics.Reports := 0;
  Statistics.Failures := 0;
  Statistics.LongestGap := 0;
  Statistics.SlowestRead := 0;
  Statistics.MostReadsInTurn := 0;
end;

end.
