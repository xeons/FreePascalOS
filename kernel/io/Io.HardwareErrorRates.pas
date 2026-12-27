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
  Rate limits of hardware error log lines, and the warning rate of a
  device's corrected errors.

  Log lines: at most LogBurst lines per key (a source and a device or
  bank) in LogIntervalNanoseconds, as Linux's ratelimit of the AER and
  machine check messages (DEFAULT_RATELIMIT_BURST 10 per
  DEFAULT_RATELIMIT_INTERVAL 5 s); the next line allowed says how many
  were left out. Records are always kept, whatever the log does.

  Warning: a device whose corrected errors number WarningCount within
  WarningWindowNanoseconds is shown with a warning (the design's "a
  warning state when corrected errors pass a rate"). Plain Pascal (host
  test); the caller serializes (Io.HardwareErrorRecords' lock).
}
unit Io.HardwareErrorRates;

{$mode objfpc}

interface

const
  LogBurst = 10;
  LogIntervalNanoseconds = QWord(5) * 1000 * 1000 * 1000;
  WarningCount = 10;
  WarningWindowNanoseconds = QWord(3600) * 1000 * 1000 * 1000;
  RateKeys = 32;

type
  TRateKey = record
    Key: QWord;
    WindowStart: QWord;
    InWindow: LongWord;
    LeftOut: LongWord;
    LastUse: QWord;
  end;

  TLogRateLimiter = record
    Keys: array[0..RateKeys - 1] of TRateKey;
    Used: Integer;
  end;

  { The times of a device's last WarningCount corrected errors. }
  TWarningWindow = record
    Times: array[0..WarningCount - 1] of QWord;
    Next: Integer;
    Filled: Integer;
  end;

procedure ClearLogRateLimiter(out Limiter: TLogRateLimiter);
{ True if a line for Key may be written at Now; LeftOut is how many
  were not written since the last that was (to say so in it). }
function PassLogRate(var Limiter: TLogRateLimiter; Key, Now: QWord; out LeftOut: LongWord): Boolean;

procedure ClearWarningWindow(out Window: TWarningWindow);
procedure NoteCorrectedError(var Window: TWarningWindow; Now: QWord);
{ True if WarningCount corrected errors came within the window before Now. }
function WarningRatePassed(constref Window: TWarningWindow; Now: QWord): Boolean;

implementation

uses
  Runtime.Memory;

procedure ClearLogRateLimiter(out Limiter: TLogRateLimiter);
begin
  ZeroMemory(@Limiter, SizeOf(Limiter));
end;

function FindKey(var Limiter: TLogRateLimiter; Key, Now: QWord): Integer;
var
  Index: Integer;
  Oldest: Integer;
begin
  for Index := 0 to Limiter.Used - 1 do
    if Limiter.Keys[Index].Key = Key then
      Exit(Index);
  if Limiter.Used < RateKeys then
  begin
    Result := Limiter.Used;
    Inc(Limiter.Used);
  end
  else
  begin
    { The key used longest ago makes room. }
    Oldest := 0;
    for Index := 1 to RateKeys - 1 do
      if Limiter.Keys[Index].LastUse < Limiter.Keys[Oldest].LastUse then
        Oldest := Index;
    Result := Oldest;
  end;
  Limiter.Keys[Result].Key := Key;
  Limiter.Keys[Result].WindowStart := Now;
  Limiter.Keys[Result].InWindow := 0;
  Limiter.Keys[Result].LeftOut := 0;
end;

function PassLogRate(var Limiter: TLogRateLimiter; Key, Now: QWord; out LeftOut: LongWord): Boolean;
var
  Entry: ^TRateKey;
begin
  Entry := @Limiter.Keys[FindKey(Limiter, Key, Now)];
  Entry^.LastUse := Now;
  if (Now < Entry^.WindowStart) or (Now - Entry^.WindowStart >= LogIntervalNanoseconds) then
  begin
    Entry^.WindowStart := Now;
    Entry^.InWindow := 0;
  end;
  if Entry^.InWindow < LogBurst then
  begin
    Inc(Entry^.InWindow);
    LeftOut := Entry^.LeftOut;
    Entry^.LeftOut := 0;
    Result := True;
  end
  else
  begin
    Inc(Entry^.LeftOut);
    LeftOut := 0;
    Result := False;
  end;
end;

procedure ClearWarningWindow(out Window: TWarningWindow);
begin
  ZeroMemory(@Window, SizeOf(Window));
end;

procedure NoteCorrectedError(var Window: TWarningWindow; Now: QWord);
begin
  Window.Times[Window.Next] := Now;
  Window.Next := (Window.Next + 1) mod WarningCount;
  if Window.Filled < WarningCount then
    Inc(Window.Filled);
end;

function WarningRatePassed(constref Window: TWarningWindow; Now: QWord): Boolean;
var
  OldestTime: QWord;
begin
  if Window.Filled < WarningCount then
    Exit(False);
  { Next is the oldest of a full window. }
  OldestTime := Window.Times[Window.Next];
  Result := (Now >= OldestTime) and (Now - OldestTime < WarningWindowNanoseconds);
end;

end.
