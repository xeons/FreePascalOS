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
  timezone - show, list or set the system's time zone, and how the
             clock is kept

  timezone             the system's zone, and its offset and abbreviation
                       now:  Europe/Berlin +0100 CET
  timezone -l          every zone of the database, with its offset now
  timezone ZONE        makes ZONE the system's zone, remembered for the
                       next boot (Time/Zone in the system's settings),
                       through the system settings service: root may,
                       others are asked for an administrator's password
  timezone --clock     whether time synchronization is on (and the
                       timesync service's state) and what the battery
                       backed clock keeps, local time (with its offset
                       now) or UTC
  timezone --sync on|off
                       keeps the clock to time servers (SNTP, the
                       timesync service), or stops (TimeSync/Enabled)
  timezone --hardware-clock local|utc
                       the battery backed clock keeps local time (as
                       Windows keeps it: for a machine that starts
                       Windows too) or UTC, the default
                       (Time/HardwareClockLocalTime)
  The changes go through the system settings service as ZONE does, and
  --clock is printed after them.

  Zones are named as in the IANA database (Sys.TimeZones has the list
  and their daylight saving rules).
}
program timezone;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Time,
  Sys.TimeZones,
  Sys.LocalTime,
  Sys.SystemSettings,
  Util.CommandLine,
  Util.Messages,
  Sys.Streams,
  Util.SystemRequests,
  Sys.Kernel,
  Sys.ServiceControl,
  Configuration.Settings,
  Configuration.Locations;

const
  Usage = 'Usage: timezone [-l] [ZONE]'#10 +
    '       timezone [--clock] [--sync on|off] [--hardware-clock local|utc]'#10 +
    'Show the system''s time zone, list the zones (-l), or set the system''s zone.'#10 +
    '  --clock                  show time synchronization and what the hardware clock keeps'#10 +
    '  --sync on|off            keep the clock to time servers, or not'#10 +
    '  --hardware-clock local|utc'#10 +
    '                           the hardware clock keeps local time (dual boot with'#10 +
    '                           Windows) or UTC (the default)'#10;
  OptionList = 1;
  OptionClock = 2;
  OptionSync = 3;
  OptionHardwareClock = 4;

procedure WriteZone(Zone: PTimeZone);
var
  Local: TLocalTime;
begin
  DecodeTimeInZone(Zone, CurrentTime, Local);
  PrintStringLine(Format('%s %s %s', [Zone^.Name, FormatUtcOffset(Local.Offset), Local.Abbreviation]));
end;

procedure ListZones;
var
  Index: Integer;
begin
  for Index := 0 to TimeZoneCount - 1 do
    WriteZone(TimeZoneAt(Index));
end;

procedure SetZone(const Name: string);
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  if FindTimeZone(PChar(Name)) = nil then
    Fail(1, Format('unknown time zone ''%s'' (timezone -l lists them)', [Name]));
  Request := NewSystemSettingsRequest(SystemRequestSetTimeZone);
  SetRequestText(Request.Text, Name);
  Error := SendSystemRequest(Request, True);
  if Error <> ErrorNone then
    FailWithError(1, Error, 'cannot set the time zone');
end;

{ "on"/"off" (or "local"/"utc") as a boolean. }
function ReadChoice(const Option, Value, OnWord, OffWord: string): Boolean;
begin
  if LowerCase(Value) = OnWord then
    Result := True
  else if LowerCase(Value) = OffWord then
    Result := False
  else
  begin
    FailWithUsageHint(Format('--%s takes %s or %s, not ''%s''', [Option, OnWord, OffWord, Value]));
    Result := False;
  end;
end;

procedure SendClockRequest(Code: LongWord; Value: Boolean; const What: string);
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Request := NewSystemSettingsRequest(Code);
  Request.PlatformValue := Ord(Value);
  Error := SendSystemRequest(Request, True);
  if Error <> ErrorNone then
    FailWithError(1, Error, 'cannot change ' + What);
end;

function TimeSyncServiceState: string;
var
  Reply: TServiceReply;
begin
  Result := '';
  if (AskServiceManager('', ServiceRequestStatus, 'timesync', Reply) = ErrorNone) and
     (Reply.Error = ErrorNone) and (Reply.Count > 0) then
    Result := ' (the timesync service is ' + ServiceStateName(Reply.Services[0].State) + ')';
end;

procedure WriteClock;
var
  Settings: TSettings;
  SyncOn: Boolean;
  KeepsLocal: Boolean;
  State: TAbiHardwareClockState;
  Kept: string;
begin
  Settings := OpenSystemSettings;
  try
    SyncOn := Settings.ReadBoolean('TimeSync/Enabled', True);
    KeepsLocal := Settings.ReadBoolean('Time/HardwareClockLocalTime', False);
  finally
    Settings.Free;
  end;
  PrintStringLine('time synchronization: ' + BoolToStr(SyncOn, 'on', 'off') + TimeSyncServiceState);
  if KeepsLocal then
    Kept := 'local time'
  else
    Kept := 'UTC';
  if (KernelHardwareClockOffset(HardwareClockQuery, 0, State) >= 0) and
     ((State.Flags and HardwareClockOffsetGiven) <> 0) and (KeepsLocal or (State.OffsetSeconds <> 0)) then
    Kept := Kept + ' (UTC' + FormatUtcOffset(LongInt(State.OffsetSeconds)) + ' now)';
  PrintStringLine('hardware clock: ' + Kept);
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  List: Boolean;
  ShowClock: Boolean;
  SyncGiven, SyncOn: Boolean;
  HardwareClockGiven, HardwareClockLocal: Boolean;
begin
  List := False;
  ShowClock := False;
  SyncGiven := False;
  SyncOn := False;
  HardwareClockGiven := False;
  HardwareClockLocal := False;
  CommandLine := TCommandLine.Create([CommandOption('l', 'list', False, OptionList),
    CommandOption(#0, 'clock', False, OptionClock), CommandOption(#0, 'sync', True, OptionSync),
    CommandOption(#0, 'hardware-clock', True, OptionHardwareClock)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionList: List := True;
      OptionClock: ShowClock := True;
      OptionSync:
        begin
          SyncOn := ReadChoice('sync', Value, 'on', 'off');
          SyncGiven := True;
        end;
      OptionHardwareClock:
        begin
          HardwareClockLocal := ReadChoice('hardware-clock', Value, 'local', 'utc');
          HardwareClockGiven := True;
        end;
    end;
  if CommandLine.OperandCount > 1 then
    FailWithUsageHint(Format('extra operand ''%s''', [CommandLine.Operands[1]]));
  if SyncGiven or HardwareClockGiven or ShowClock then
  begin
    if CommandLine.OperandCount = 1 then
      SetZone(CommandLine.Operands[0]);
    if SyncGiven then
      SendClockRequest(SystemRequestSetTimeSync, SyncOn, 'time synchronization');
    if HardwareClockGiven then
      SendClockRequest(SystemRequestSetHardwareClockLocalTime, HardwareClockLocal, 'the hardware clock''s setting');
    WriteClock;
  end
  else if List then
    ListZones
  else if CommandLine.OperandCount = 1 then
  begin
    SetZone(CommandLine.Operands[0]);
    WriteZone(SystemTimeZone);
  end
  else
    WriteZone(SystemTimeZone);
end.
