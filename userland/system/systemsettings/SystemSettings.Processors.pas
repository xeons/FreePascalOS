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
  The system settings service's requests about the processors and the
  scheduler (codes 15-23 of Sys.SystemSettings), carried out as root
  once the caller was found allowed (SystemSettings.Authorization): the
  power profile and the performance limits (applied and kept), a
  processor taken offline or back, scheduling groups (made, changed,
  removed, joined), a real-time policy for any thread, and the kernel
  options of the next boots in the boot volume's options file
  (Util.BootOptions) - the processors kept for their own threads
  (isolcpus) and the real-time safety limit (realtimelimit), and the
  Devices and drivers page's last known good (driver.last-known-good:
  on, or empty to take it out).
}
unit SystemSettings.Processors;

{$mode objfpc}
{$H+}

interface

uses
  Sys.SystemSettings;

function SetPowerProfileRequest(const Request: TSystemSettingsRequest): LongInt;
function SetPerformanceLimitsRequest(const Request: TSystemSettingsRequest): LongInt;
function SetProcessorOnlineRequest(const Request: TSystemSettingsRequest): LongInt;
function CreateGroupRequest(const Request: TSystemSettingsRequest): LongInt;
function DeleteGroupRequest(const Request: TSystemSettingsRequest): LongInt;
function SetGroupLimitsRequest(const Request: TSystemSettingsRequest): LongInt;
function MoveToGroupRequest(const Request: TSystemSettingsRequest): LongInt;
function SetThreadSchedulingRequest(const Request: TSystemSettingsRequest): LongInt;
function SetBootOptionRequest(const Request: TSystemSettingsRequest): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Processors,
  Sys.SchedulingGroups,
  Sys.Threads,
  Util.BootOptions,
  SystemSettings.Remembered,
  SystemSettings.Report;

{ A kernel call's 0 or minus an error as an error code. }
function CodeOf(Status: Int64): LongInt;
begin
  if Status >= 0 then
    Result := ErrorNone
  else
    Result := LongInt(-Status);
end;

function SetPowerProfileRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.Profile > PowerProfilePowerSaver then
    Exit(ErrorInvalidArgument);
  Result := CodeOf(SetPowerProfile(Request.Profile));
  if Result = ErrorNone then
    Result := RememberPowerProfile(Request.Profile);
  if Result = ErrorNone then
    Say('power profile ' + PowerProfileName(Request.Profile) + ' kept');
end;

function SetPerformanceLimitsRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if (Request.MaximumLevel > PerformanceLevelScale) or (Request.MinimumLevel > Request.MaximumLevel) then
    Exit(ErrorInvalidArgument);
  Result := CodeOf(SetPerformanceLimits(Request.MinimumLevel, Request.MaximumLevel));
  if Result = ErrorNone then
    Result := RememberPerformanceLimits(Request.MinimumLevel, Request.MaximumLevel);
  if Result = ErrorNone then
    Say(Format('performance limits %d-%d kept', [Request.MinimumLevel, Request.MaximumLevel]));
end;

function SetProcessorOnlineRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Online: Boolean;
begin
  Online := (Request.Flags and SystemFlagOnline) <> 0;
  Result := CodeOf(SetProcessorOnline(Request.ProcessorIndex, Online));
  if Result = ErrorNone then
    Say(Format('processor %d %s', [Request.ProcessorIndex, BoolToStr(Online, 'online', 'offline')]));
end;

{ A group's name: 1 to 31 letters, digits, '.', '-', '_'. }
function IsGroupName(const Name: string): Boolean;
var
  Index: Integer;
begin
  Result := (Length(Name) >= 1) and (Length(Name) <= 31);
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '.', '-', '_']) then
      Result := False;
end;

function CreateGroupRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Name: string;
begin
  Name := string(PChar(@Request.Text[0]));
  if not IsGroupName(Name) then
    Exit(ErrorInvalidArgument);
  Result := CodeOf(CreateSchedulingGroup(Name, Request.GroupId));
  if Result = ErrorNone then
    Say('scheduling group ' + Name + ' created');
end;

function DeleteGroupRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  Result := CodeOf(DeleteSchedulingGroup(Request.GroupId));
  if Result = ErrorNone then
    Say(Format('scheduling group %d deleted', [Request.GroupId]));
end;

function SetGroupLimitsRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  Result := CodeOf(SetSchedulingGroupLimits(Request.GroupId, Request.Weight, Request.QuotaNanoseconds,
    Request.PeriodNanoseconds));
  if Result = ErrorNone then
    Say(Format('scheduling group %d weight %d cap %d/%d', [Request.GroupId, Request.Weight,
      Request.QuotaNanoseconds, Request.PeriodNanoseconds]));
end;

function MoveToGroupRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.ProcessId = 0 then
    Exit(ErrorInvalidArgument);
  Result := CodeOf(MoveToSchedulingGroup(Request.ProcessId, Request.GroupId));
  if Result = ErrorNone then
    Say(Format('process %d in scheduling group %d', [Request.ProcessId, Request.GroupId]));
end;

function SetThreadSchedulingRequest(const Request: TSystemSettingsRequest): LongInt;
begin
  if Request.ProcessId = 0 then
    Exit(ErrorInvalidArgument);
  Result := CodeOf(SetProcessThreadScheduling(Request.ProcessId, Request.ThreadId, Request.Policy, Request.Priority,
    Request.RuntimeNanoseconds, Request.DeadlineNanoseconds, Request.PeriodNanoseconds));
  if Result = ErrorNone then
    Say(Format('process %d thread %d policy %d priority %d', [Request.ProcessId, Request.ThreadId, Request.Policy,
      Request.Priority]));
end;

{ isolcpus: a processor list without processor 0 (the boot processor
  keeps time and is never isolated); realtimelimit: 0-100. Empty values
  remove the option. }
function IsAcceptedBootOption(const Name, Value: string): Boolean;
var
  Mask: TProcessorMask;
  Percent: LongInt;
begin
  if Value = '' then
    Exit((Name = 'isolcpus') or (Name = 'realtimelimit') or (Name = 'driver.last-known-good'));
  if Name = 'driver.last-known-good' then
    Result := (Value = 'on') or (Value = 'off')
  else if Name = 'isolcpus' then
    Result := ParseProcessorList(Value, Mask) and not MaskHas(Mask, 0)
  else if Name = 'realtimelimit' then
    Result := TryStrToInt(Value, Percent) and (Percent >= 0) and (Percent <= 100)
  else
    Result := False;
end;

function SetBootOptionRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Word: string;
  Equals: Integer;
  Name, Value: string;
begin
  Word := string(PChar(@Request.Text[0]));
  Equals := Pos('=', Word);
  if Equals = 0 then
    Exit(ErrorInvalidArgument);
  Name := Copy(Word, 1, Equals - 1);
  Value := Copy(Word, Equals + 1, MaxInt);
  if not IsAcceptedBootOption(Name, Value) then
    Exit(ErrorInvalidArgument);
  Result := WriteBootOption(Name, Value);
  if Result = ErrorNone then
    Say('boot option ' + Word + ' written to ' + BootOptionsFile);
end;

end.
