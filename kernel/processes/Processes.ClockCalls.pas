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
  System calls for the clock and the time zone (CallSetWallClock,
  CallGetTimeZone, CallSetTimeZone, CallGetPreciseTime,
  CallAdjustWallClock, CallHardwareClockOffset).

  The wall clock is the kernel's (Kernel.Clock); setting it writes the
  battery backed clock too, so the time survives a restart. The time
  zone is only a name here: the kernel never shows local times, and the
  zones' rules (offsets, daylight saving) are libsystem's
  (Sys.TimeZones), which every program reads the name for. Keeping it
  in the kernel, as other systems keep their time zone with the clock,
  lets every program find it with one call and no file to parse, and a
  change reaches every program at once. Both changes are root's: the
  system settings service makes them for users who may.

  For the same reason the kernel does not work out the battery backed
  clock's offset from UTC when it keeps local time: the system settings
  service gives it (CallHardwareClockOffset) from the zone's rules at
  start and at each change of the zone's offset (Kernel.WallClock).
}
unit Processes.ClockCalls;

{$mode objfpc}

interface

function PerformSetWallClock(Time: Int64): Int64;
function PerformGetTimeZone(BufferAddress, Capacity: QWord): Int64;
function PerformSetTimeZone(NameAddress: QWord): Int64;
function PerformGetPreciseTime(Which, TimeAddress: QWord): Int64;
function PerformAdjustWallClock(OffsetNanoseconds: Int64; Flags, RemainingAddress: QWord): Int64;
function PerformHardwareClockOffset(Operation: QWord; OffsetSeconds: Int64; StateAddress: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Kernel.WallClock,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess,
  Debug.Output;

const
  { 2000-01-01 and 2099-12-31: what the battery backed clock can hold. }
  EarliestSettableTime = 946684800;
  LatestSettableTime = 4102444799;

var
  { A zeroed spin lock is free. }
  ZoneLock: TSpinLock;
  ZoneName: array[0..TimeZoneNameCapacity - 1] of Char = 'UTC';

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function CallerIsRoot: Boolean;
begin
  Result := CurrentProcess^.Credentials.EffectiveUserId = RootUserId;
end;

function PerformSetWallClock(Time: Int64): Int64;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  if (Time < EarliestSettableTime) or (Time > LatestSettableTime) then
    Exit(Failure(ErrorInvalidArgument));
  SetWallClockTime(Time);
  Result := 0;
end;

function PerformGetTimeZone(BufferAddress, Capacity: QWord): Int64;
var
  Copy: array[0..TimeZoneNameCapacity - 1] of Char;
  PreviousLevel: TPriorityLevel;
  Length: QWord;
begin
  PreviousLevel := AcquireSpinLock(ZoneLock);
  CopyText(@Copy[0], @ZoneName[0], TimeZoneNameCapacity);
  ReleaseSpinLock(ZoneLock, PreviousLevel);
  Length := TextLength(@Copy[0]);
  if Capacity < Length + 1 then
    Exit(Failure(ErrorNameTooLong));
  Result := -Int64(CopyToUser(BufferAddress, @Copy[0], Length + 1));
  if Result = 0 then
    Result := Int64(Length);
end;

function PerformSetTimeZone(NameAddress: QWord): Int64;
var
  Name: array[0..TimeZoneNameCapacity - 1] of Char;
  PreviousLevel: TPriorityLevel;
  Error: LongInt;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  Error := CopyStringFromUser(NameAddress, @Name[0], TimeZoneNameCapacity);
  if Error = ErrorNameTooLong then
    Exit(Failure(ErrorInvalidArgument));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  if Name[0] = #0 then
    Exit(Failure(ErrorInvalidArgument));
  PreviousLevel := AcquireSpinLock(ZoneLock);
  CopyText(@ZoneName[0], @Name[0], TimeZoneNameCapacity);
  ReleaseSpinLock(ZoneLock, PreviousLevel);
  Result := 0;
end;

function PerformGetPreciseTime(Which, TimeAddress: QWord): Int64;
var
  Time: TAbiPreciseTime;
  Nanoseconds: Int64;
begin
  case Which of
    TimeWallClock:
      Nanoseconds := WallClockNanoseconds;
    TimeUptimeNanoseconds:
      Nanoseconds := Int64(ClockNanoseconds);
  else
    Exit(Failure(ErrorInvalidArgument));
  end;
  { Whole seconds rounded down, the nanoseconds past them positive (for
    times before 1970 too). }
  Time.Seconds := Nanoseconds div NanosecondsPerSecond;
  if (Nanoseconds mod NanosecondsPerSecond) < 0 then
  begin
    Time.Seconds := Time.Seconds - 1;
    Time.Nanoseconds := LongWord(NanosecondsPerSecond + Nanoseconds mod NanosecondsPerSecond);
  end
  else
    Time.Nanoseconds := LongWord(Nanoseconds mod NanosecondsPerSecond);
  Time.Reserved := 0;
  Result := -Int64(CopyToUser(TimeAddress, @Time, SizeOf(Time)));
end;

{ A line in the kernel log for every change of the clock. }
procedure ReportAdjustment(OffsetNanoseconds: Int64; Gradually: Boolean);
var
  Magnitude: QWord;
begin
  DebugBeginMessage;
  DebugWriteTag('clock');
  if Gradually then
    DebugWrite('slewing the wall clock by ')
  else
    DebugWrite('stepped the wall clock by ');
  if OffsetNanoseconds < 0 then
  begin
    DebugWrite('-');
    Magnitude := QWord(-OffsetNanoseconds);
  end
  else
    Magnitude := QWord(OffsetNanoseconds);
  DebugWriteDecimal(Magnitude div 1000000);
  DebugWrite('.');
  DebugWriteDecimal((Magnitude mod 1000000) div 100000);
  DebugWrite(' ms (process ');
  DebugWriteDecimal(CurrentProcess^.ProcessId);
  DebugWriteLine(')');
  DebugEndMessage;
end;

function PerformAdjustWallClock(OffsetNanoseconds: Int64; Flags, RemainingAddress: QWord): Int64;
var
  Remaining: Int64;
begin
  if (Flags and not QWord(AdjustGradually or AdjustQueryOnly)) <> 0 then
    Exit(Failure(ErrorInvalidArgument));
  if (Flags and AdjustQueryOnly) = 0 then
  begin
    if not CallerIsRoot then
      Exit(Failure(ErrorNotPermitted));
    if not AdjustWallClock(OffsetNanoseconds, (Flags and AdjustGradually) <> 0) then
      Exit(Failure(ErrorInvalidArgument));
    ReportAdjustment(OffsetNanoseconds, (Flags and AdjustGradually) <> 0);
  end;
  Result := 0;
  if RemainingAddress <> 0 then
  begin
    Remaining := WallClockAdjustmentRemaining;
    Result := -Int64(CopyToUser(RemainingAddress, @Remaining, SizeOf(Remaining)));
  end;
end;

function Magnitude(Value: Int64): QWord;
begin
  if Value < 0 then
    Result := QWord(-Value)
  else
    Result := QWord(Value);
end;

{ A line in the kernel log when the battery backed clock's reading was
  taken again in another offset: the clock stepped by hours. }
procedure ReportCorrectedReading(MovedSeconds, OffsetSeconds: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('clock');
  DebugWrite('the battery backed clock''s reading is in UTC');
  if OffsetSeconds < 0 then
    DebugWrite('-')
  else
    DebugWrite('+');
  DebugWriteDecimal(Magnitude(OffsetSeconds));
  DebugWrite(' s: stepped the wall clock by ');
  if MovedSeconds < 0 then
    DebugWrite('-');
  DebugWriteDecimal(Magnitude(MovedSeconds));
  DebugWrite(' s (process ');
  DebugWriteDecimal(CurrentProcess^.ProcessId);
  DebugWriteLine(')');
  DebugEndMessage;
end;

function PerformHardwareClockOffset(Operation: QWord; OffsetSeconds: Int64; StateAddress: QWord): Int64;
var
  State: TAbiHardwareClockState;
  Given: Boolean;
  IsReading: Boolean;
  Change: THardwareClockOffsetChange;
begin
  ZeroMemory(@State, SizeOf(State));
  case Operation of
    HardwareClockQuery: ;
    HardwareClockSet, HardwareClockReinterpret:
      begin
        if not CallerIsRoot then
          Exit(Failure(ErrorNotPermitted));
        if (OffsetSeconds < -HardwareClockMaximumOffset) or (OffsetSeconds > HardwareClockMaximumOffset) then
          Exit(Failure(ErrorInvalidArgument));
        Change := SetHardwareClockOffset(OffsetSeconds, Operation = HardwareClockReinterpret, State.MovedSeconds);
        case Change of
          OffsetChangeCorrectedReading:
            begin
              State.Flags := State.Flags or HardwareClockReadingCorrected;
              ReportCorrectedReading(State.MovedSeconds, OffsetSeconds);
            end;
          OffsetChangeRewroteClock:
            State.Flags := State.Flags or HardwareClockRewritten;
        end;
      end;
  else
    Exit(Failure(ErrorInvalidArgument));
  end;
  ReadHardwareClockOffset(State.OffsetSeconds, Given, IsReading);
  if Given then
    State.Flags := State.Flags or HardwareClockOffsetGiven;
  if IsReading then
    State.Flags := State.Flags or HardwareClockIsReading;
  Result := 0;
  if StateAddress <> 0 then
    Result := -Int64(CopyToUser(StateAddress, @State, SizeOf(State)));
end;

end.
