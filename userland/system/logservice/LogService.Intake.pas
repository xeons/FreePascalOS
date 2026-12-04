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
  A record a writer sent, made into one the service keeps:

    - who wrote it is the kernel's word (TLogCaller): the process, its
      program, user and session replace whatever the record said and
      the record is marked attested; only a privileged writer (root)
      may write for another process (LogRecordFlagForwarded: the
      service manager for a service's output), and the record then
      names the forwarder in its field ForwardedBy;
    - the source must be a valid name; one registered to another user
      is not the writer's to use: the record is kept under the writer's
      program's name instead (or "unregistered" when that is somebody's
      source too), marked redirected, with ClaimedSource;
    - the channel is the one the record asks for, else its source's,
      else Application. Security takes only privileged writers; System,
      Setup and the sources' own channels take privileged writers and
      the sources registered for them; anything else goes to
      Application, marked redirected, with RequestedChannel;
    - debug records are dropped unless the source's debug switch is on;
    - a record without times gets the service's.
}
unit LogService.Intake;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords,
  LogService.Callers,
  LogService.Settings;

{ Makes LogRecord, sent by Caller, into what is kept; False if it is
  not kept at all (a debug record nobody asked for). }
function TakeRecord(const Caller: TLogCaller; Settings: TLogServiceSettings; var LogRecord: TLogRecord): Boolean;

implementation

uses
  SysUtils,
  Sys.Time;

const
  UnregisteredSource = 'unregistered';

procedure Redirect(var LogRecord: TLogRecord; const FieldName, Value: string);
begin
  LogRecord.Flags := LogRecord.Flags or LogRecordFlagRedirected;
  AddLogField(LogRecord, FieldName, Value);
end;

{ Whether Caller may write as Source (registered or not). }
function MayUseSource(const Caller: TLogCaller; Settings: TLogServiceSettings; const Source: string;
  out Registration: TSourceRegistration; out Registered: Boolean): Boolean;
begin
  Registered := Settings.FindSource(Source, Registration);
  Result := Caller.Privileged or not Registered or (Registration.OwnerId = Caller.UserId);
end;

procedure SettleSource(const Caller: TLogCaller; Settings: TLogServiceSettings; var LogRecord: TLogRecord;
  out Registration: TSourceRegistration; out Registered: Boolean);
var
  Claimed: string;
begin
  Claimed := LogRecord.Source;
  if Claimed = '' then
    LogRecord.Source := Caller.Executable;
  if not IsValidLogName(LogRecord.Source) then
    LogRecord.Source := UnregisteredSource;
  if MayUseSource(Caller, Settings, LogRecord.Source, Registration, Registered) then
    Exit;
  LogRecord.Source := Caller.Executable;
  if not IsValidLogName(LogRecord.Source) or
     not MayUseSource(Caller, Settings, LogRecord.Source, Registration, Registered) then
  begin
    LogRecord.Source := UnregisteredSource;
    Registered := False;
  end;
  Redirect(LogRecord, 'ClaimedSource', Claimed);
end;

procedure SettleChannel(const Caller: TLogCaller; const Registration: TSourceRegistration; Registered: Boolean;
  var LogRecord: TLogRecord);
var
  Requested: string;
  Allowed: Boolean;
begin
  Requested := CanonicalChannel(LogRecord.Channel);
  if Requested = '' then
  begin
    if Registered then
      Requested := Registration.Channel
    else
      Requested := ChannelApplication;
  end;
  if not IsValidLogName(Requested) then
    Allowed := False
  else if SameText(Requested, ChannelApplication) or Caller.Privileged then
    Allowed := True
  else if SameText(Requested, ChannelSecurity) then
    Allowed := False
  else
    Allowed := Registered and SameText(Registration.Channel, Requested);
  if Allowed then
    LogRecord.Channel := Requested
  else
  begin
    LogRecord.Channel := ChannelApplication;
    Redirect(LogRecord, 'RequestedChannel', Requested);
  end;
end;

procedure SettleIdentity(const Caller: TLogCaller; var LogRecord: TLogRecord);
begin
  if Caller.Privileged and ((LogRecord.Flags and LogRecordFlagForwarded) <> 0) then
  begin
    { For another process: its identity as the forwarder gives it. }
    LogRecord.Flags := (LogRecord.Flags and not (LogRecordFlagAttested or LogRecordFlagKernel)) or
      LogRecordFlagForwarded;
    if LogRecord.UserName = '' then
      LogRecord.UserName := UserNameOf(LogRecord.UserId);
    AddLogField(LogRecord, 'ForwardedBy', Format('%s[%d]', [Caller.Executable, Caller.ProcessId]));
    Exit;
  end;
  LogRecord.Flags := (LogRecord.Flags and LogRecordFlagRedirected) or LogRecordFlagAttested;
  LogRecord.ProcessId := Caller.ProcessId;
  LogRecord.Executable := Caller.Executable;
  LogRecord.UserId := Caller.UserId;
  LogRecord.UserName := Caller.UserName;
  LogRecord.SessionId := Caller.SessionId;
end;

function TakeRecord(const Caller: TLogCaller; Settings: TLogServiceSettings; var LogRecord: TLogRecord): Boolean;
var
  Registration: TSourceRegistration;
  Registered: Boolean;
begin
  SettleIdentity(Caller, LogRecord);
  SettleSource(Caller, Settings, LogRecord, Registration, Registered);
  if (LogRecord.Severity = SeverityDebug) and not Settings.SourceDebug(LogRecord.Source) then
    Exit(False);
  SettleChannel(Caller, Registration, Registered, LogRecord);
  if LogRecord.WallClockNanoseconds = 0 then
    LogRecord.WallClockNanoseconds := WallClockNanoseconds;
  if LogRecord.MonotonicNanoseconds = 0 then
    LogRecord.MonotonicNanoseconds := MonotonicNanoseconds;
  Result := True;
end;

end.
