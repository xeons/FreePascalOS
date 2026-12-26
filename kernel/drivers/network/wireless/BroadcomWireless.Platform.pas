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
  The time the brcmfmac port's bus and chip code waits with: the
  kernel's clock and sleep, or Driver.MmcPlatform's when the units are
  built into a host test (DRIVER_LIBRARY).
}
unit BroadcomWireless.Platform;

{$mode objfpc}

interface

function BroadcomUptimeMilliseconds: QWord;
procedure BroadcomSleepMilliseconds(Milliseconds: QWord);
{ A busy wait (udelay, SPINWAIT's polls). }
procedure MicrosecondDelay(Microseconds: QWord);

implementation

uses
  {$ifdef DRIVER_LIBRARY}Driver.MmcPlatform{$else}Kernel.Clock, Kernel.Scheduler, Kernel.Arch.Cpu{$endif};

function BroadcomUptimeMilliseconds: QWord;
begin
  Result := UptimeMilliseconds;
end;

procedure BroadcomSleepMilliseconds(Milliseconds: QWord);
begin
  SleepMilliseconds(Milliseconds);
end;

procedure MicrosecondDelay(Microseconds: QWord);
{$ifndef DRIVER_LIBRARY}
var
  Deadline: QWord;
{$endif}
begin
  {$ifdef DRIVER_LIBRARY}
  StallMicroseconds(Microseconds);
  {$else}
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
  {$endif}
end;

end.
