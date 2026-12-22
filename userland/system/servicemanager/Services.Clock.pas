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
  A battery backed clock that keeps local time, put right by the first
  service manager before any service starts.

  The kernel reads the battery backed clock at start as UTC. When the
  system's settings say it keeps local time (Time/HardwareClockLocalTime,
  for a machine that starts Windows too), the clock is hours off until
  the kernel is given the offset the reading was in; giving it here,
  before the log service, the network or any other service reads the
  clock, means no log record, file time or certificate check sees the
  wrong time. The zone is the kept one (Time/Zone; the system settings
  service gives the kernel its name a moment later). A clock that keeps
  UTC, the default, needs nothing: the time zone database is not even
  read. The system settings service does the same at its start in any
  case and keeps the offset current afterwards (SystemSettings.Clock).
}
unit Services.Clock;

{$mode objfpc}
{$H+}

interface

{ Gives the kernel the battery backed clock's offset when it keeps
  local time. }
procedure ApplyLocalHardwareClock;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.TimeZones,
  Sys.HardwareClock,
  Configuration.Settings,
  Configuration.Locations,
  Services.Logs;

function SignedText(Seconds: Int64): string;
begin
  if Seconds >= 0 then
    Result := '+' + IntToStr(Seconds)
  else
    Result := IntToStr(Seconds);
end;

procedure ApplyLocalHardwareClock;
var
  Store: TSettings;
  KeepsLocalTime: Boolean;
  ZoneName: string;
  Zone: PTimeZone;
  State: TAbiHardwareClockState;
  Wanted: LongInt;
  Given: Boolean;
  Error: LongInt;
begin
  Store := OpenSystemSettings;
  try
    KeepsLocalTime := Store.ReadBoolean('Time/HardwareClockLocalTime', False);
    ZoneName := Store.ReadString('Time/Zone', '');
  finally
    Store.Free;
  end;
  if not KeepsLocalTime then
    Exit;
  Zone := nil;
  if ZoneName <> '' then
    Zone := FindTimeZone(PChar(ZoneName));
  if Zone = nil then
    Zone := UtcTimeZone;
  Error := GiveHardwareClockOffset(True, Zone, True, Wanted, Given, State);
  if Error <> ErrorNone then
    Say(Format('the battery backed clock''s offset %d s was refused: %s', [Wanted, ErrorMessage(Error)]))
  else if (State.Flags and HardwareClockReadingCorrected) <> 0 then
    Say(Format('the battery backed clock keeps local time (%s, UTC%s s): the clock moved by %s s',
      [ZoneName, SignedText(Wanted), SignedText(State.MovedSeconds)]));
end;

end.
