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
  The system settings service's part in keeping the clock: time
  synchronization and a battery backed clock that keeps local time
  (codes 32 and 33 of Sys.SystemSettings), kept in the system's
  settings:

    TimeSync/Enabled            the timesync service keeps the clock
                                to time servers (true by default: the
                                file the system ships says so)
    Time/HardwareClockLocalTime true: the battery backed clock keeps
                                the system zone's local time, as
                                Windows keeps it (false: UTC, as Linux
                                and macOS keep it)

  The kernel knows no zones and reads the battery backed clock as UTC
  at start. The service manager gives it the offset the reading was in
  before any service starts, when the clock keeps local time
  (Services.Clock); ApplyHardwareClock (at this service's start, right
  after the zone) does it again in any case, finding it given or giving
  0 for UTC (Sys.HardwareClock, CallHardwareClockOffset's
  HardwareClockReinterpret: with local time the reading's own offset,
  Sys.HardwareClockZone, which moves the wall clock that much). Changing
  the setting does the same: while the clock is still the reading it
  moves, once it was set (timesync, by hand) the battery backed clock is
  written in the new offset instead. Then the service keeps the offset
  current (FollowHardwareClock, HardwareClockSet: at each change of the
  zone's offset, daylight saving beginning or ending, at a new zone and
  at least hourly, as the wait does not count time asleep), and the
  kernel writes the battery backed clock with each new offset, so it
  keeps showing local time across restarts as Windows expects.
}
unit SystemSettings.Clock;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Settings,
  Sys.SystemSettings;

const
  HardwareClockLocalTimeSetting = 'Time/HardwareClockLocalTime';
  TimeSyncEnabledSetting = 'TimeSync/Enabled';

{ At start: the battery backed clock's offset, from the kept setting. }
procedure ApplyHardwareClock(Store: TSettings);
{ Gives the kernel a new offset when the zone's has changed. }
procedure FollowHardwareClock;
{ How long the service may wait before FollowHardwareClock is due
  (milliseconds; InfiniteWait when the clock keeps UTC). }
function HardwareClockWaitMilliseconds: Int64;

function SetTimeSyncRequest(const Request: TSystemSettingsRequest): LongInt;
function SetHardwareClockLocalTimeRequest(const Request: TSystemSettingsRequest): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Runtime.Time,
  Sys.Time,
  Sys.Errors,
  Sys.TimeZones,
  Sys.LocalTime,
  Sys.HardwareClock,
  Sys.HardwareClockZone,
  Sys.ServiceControl,
  Configuration.Locations,
  SystemSettings.Report;

const
  TimeSyncServiceName = 'timesync';
  { The wait never counts time asleep: look again at least this often. }
  LongestWaitSeconds = 3600;

var
  KeepsLocalTime: Boolean = False;

function SignedText(Seconds: Int64): string;
begin
  if Seconds >= 0 then
    Result := '+' + IntToStr(Seconds)
  else
    Result := IntToStr(Seconds);
end;

{ Gives the kernel the offset the setting and the zone want, if it
  holds another (or none was given yet): Reinterpret, as the offset the
  battery backed clock's reading was in (at start, a changed setting),
  else as the offset from now on (the zone's changed). }
procedure UpdateHardwareClockOffset(Reinterpret: Boolean);
var
  State: TAbiHardwareClockState;
  Wanted: LongInt;
  Given: Boolean;
  Error: LongInt;
begin
  Error := GiveHardwareClockOffset(KeepsLocalTime, SystemTimeZone, Reinterpret, Wanted, Given, State);
  if Error <> ErrorNone then
  begin
    Say(Format('the battery backed clock''s offset %s s was refused: %s', [SignedText(Wanted),
      ErrorMessage(Error)]));
    Exit;
  end;
  if not Given then
    Exit;
  if (State.Flags and HardwareClockReadingCorrected) <> 0 then
    Say(Format('the battery backed clock''s reading was in UTC%s s: the clock moved by %s s',
      [SignedText(Wanted), SignedText(State.MovedSeconds)]))
  else if (State.Flags and HardwareClockRewritten) <> 0 then
    Say(Format('the battery backed clock written in UTC%s s', [SignedText(Wanted)]))
  else if KeepsLocalTime then
    Say(Format('the battery backed clock keeps local time (UTC%s s)', [SignedText(Wanted)]));
end;

procedure ApplyHardwareClock(Store: TSettings);
begin
  KeepsLocalTime := Store.ReadBoolean(HardwareClockLocalTimeSetting, False);
  UpdateHardwareClockOffset(True);
end;

procedure FollowHardwareClock;
begin
  if KeepsLocalTime then
    UpdateHardwareClockOffset(False);
end;

function HardwareClockWaitMilliseconds: Int64;
var
  Now: TUnixTime;
  At: Int64;
  Seconds: Int64;
begin
  if not KeepsLocalTime then
    Exit(InfiniteWait);
  Now := CurrentTime;
  Seconds := LongestWaitSeconds;
  if NextHardwareClockOffsetChange(ZoneRulesOf(SystemTimeZone), Now, At) and (At - Now < Seconds) then
    Seconds := At - Now;
  { A second past the change, so that the offset after it is found. }
  Result := (Seconds + 1) * 1000;
end;

function Keep(Store: TSettings): LongInt;
begin
  Result := Store.Flush;
  Store.Free;
end;

function SetTimeSyncRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Store: TSettings;
  Enabled: Boolean;
  Reply: TServiceReply;
  Code: LongWord;
begin
  if Request.PlatformValue > 1 then
    Exit(ErrorInvalidArgument);
  Enabled := Request.PlatformValue = 1;
  Store := OpenSystemSettings;
  Store.WriteBoolean(TimeSyncEnabledSetting, Enabled, ScopeSystem);
  Result := Keep(Store);
  if Result <> ErrorNone then
    Exit;
  { Started or stopped at once; without a service manager (a test's
    own service) the setting is kept all the same. }
  if Enabled then
    Code := ServiceRequestStart
  else
    Code := ServiceRequestStop;
  if (AskServiceManager('', Code, TimeSyncServiceName, Reply) = ErrorNone) and (Reply.Error <> ErrorNone) and
     Enabled then
    Say(Format('the timesync service could not be started: %s', [ErrorMessage(Reply.Error)]));
  Say('time synchronization ' + BoolToStr(Enabled, 'on', 'off'));
end;

function SetHardwareClockLocalTimeRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Store: TSettings;
begin
  if Request.PlatformValue > 1 then
    Exit(ErrorInvalidArgument);
  Store := OpenSystemSettings;
  Store.WriteBoolean(HardwareClockLocalTimeSetting, Request.PlatformValue = 1, ScopeSystem);
  Result := Keep(Store);
  if Result <> ErrorNone then
    Exit;
  KeepsLocalTime := Request.PlatformValue = 1;
  Say('the battery backed clock keeps ' + BoolToStr(KeepsLocalTime, 'local time', 'UTC'));
  UpdateHardwareClockOffset(True);
end;

end.
