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
  suspend - suspend the system

  suspend [--ram | --idle] [-t SECONDS] [--wake-after-ms MILLISECONDS]

  The machine sleeps with its memory kept and comes back where it was
  when woken (the power button, the lid, a key, or the platform's other
  wake sources: see powerstat); suspend then returns. By default the
  way the machine prefers: suspend to RAM (ACPI S3), or suspend to idle
  (every program frozen, the devices in low power, the processors in
  their deepest idle state) when the firmware asks for modern standby
  or offers no S3. --ram and --idle choose. With -t the battery backed
  clock's alarm wakes it SECONDS later (CallSetWakeAlarm; at most a day
  on a PC); --wake-after-ms (suspend to idle only, for tests) wakes it
  by a kernel timer. Only root may.
}
program suspend;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Errors,
  Util.CommandLine,
  Util.Messages;

const
  Usage = 'Usage: suspend [--ram | --idle] [-t SECONDS] [--wake-after-ms MILLISECONDS]'#10 +
    'Suspend the system until it is woken: the machine''s preferred way, to RAM'#10 +
    '(--ram, ACPI S3) or to idle (--idle). With -t, the clock''s alarm wakes it'#10 +
    'SECONDS later at the latest; with --wake-after-ms (suspend to idle only), a'#10 +
    'timer does.'#10;

var
  Status: Int64;
  Seconds: Int64;
  WakeAfter: Int64;
  Way: QWord;
  Index: Integer;
  Argument: string;

function NextNumber(const Option: string): Int64;
begin
  Inc(Index);
  if Index > ParamCount then
    FailWithUsageHint(Option + ' takes a number');
  Result := StrToInt64Def(ParamStr(Index), -1);
  if Result <= 0 then
    FailWithUsageHint(Option + ' takes a positive number');
end;

begin
  Seconds := 0;
  WakeAfter := 0;
  Way := SuspendWayAbiAutomatic;
  Index := 1;
  while Index <= ParamCount do
  begin
    Argument := ParamStr(Index);
    if (Argument = '--help') or (Argument = '-h') then
    begin
      Write(Usage);
      Halt(0);
    end
    else if Argument = '--ram' then
      Way := SuspendWayAbiRam
    else if Argument = '--idle' then
      Way := SuspendWayAbiIdle
    else if Argument = '-t' then
      Seconds := NextNumber('-t')
    else if Argument = '--wake-after-ms' then
      WakeAfter := NextNumber('--wake-after-ms')
    else
      FailWithUsageHint('unknown argument: ' + Argument);
    Inc(Index);
  end;
  if (WakeAfter > 0) and (Way <> SuspendWayAbiIdle) then
    FailWithUsageHint('--wake-after-ms needs --idle');
  if Seconds > 0 then
  begin
    Status := KernelSetWakeAlarm(QWord(Seconds));
    if Status < 0 then
      FailWithError(1, ErrorCodeOf(Status), 'cannot set the wake alarm');
  end;
  Status := KernelSuspendWay(Way, QWord(WakeAfter));
  if Status < 0 then
    FailWithError(1, ErrorCodeOf(Status), 'cannot suspend');
end.
