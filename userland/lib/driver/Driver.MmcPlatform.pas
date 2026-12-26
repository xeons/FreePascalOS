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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  What the kernel's MMC/SD core (kernel/drivers/mmc/Drivers.Mmc.Host,
  SdCard, SdSwitch, SdUhs, Voltage, MmcCard, Rescan, Transfer, built
  into libdriver with DRIVER_LIBRARY) takes from its surroundings, for
  a user-mode host: the host's claim (a critical section), the uptime
  in milliseconds, a sleep, and the light trigger (a host's activity
  light, which a user-mode host does not drive: a no-op). The names are
  the kernel's (Kernel.Mutex, Kernel.Clock, Kernel.Scheduler,
  Io.Lights), so the core's source is the same in both.
}
unit Driver.MmcPlatform;

{$mode objfpc}{$H+}

interface

type
  TMutex = record
    Section: TRTLCriticalSection;
  end;

procedure InitializeMutex(out Mutex: TMutex);
procedure AcquireMutex(var Mutex: TMutex);
procedure ReleaseMutex(var Mutex: TMutex);
function UptimeMilliseconds: QWord;
procedure SleepMilliseconds(Milliseconds: QWord);
{ A busy wait (the kernel's StallMicroseconds). }
procedure StallMicroseconds(Microseconds: QWord);
procedure SetLightTriggerState(Name: PChar; IsOn: Boolean);

implementation

uses
  SysUtils;

procedure InitializeMutex(out Mutex: TMutex);
begin
  InitCriticalSection(Mutex.Section);
end;

procedure AcquireMutex(var Mutex: TMutex);
begin
  EnterCriticalSection(Mutex.Section);
end;

procedure ReleaseMutex(var Mutex: TMutex);
begin
  LeaveCriticalSection(Mutex.Section);
end;

function UptimeMilliseconds: QWord;
begin
  Result := GetTickCount64;
end;

procedure SleepMilliseconds(Milliseconds: QWord);
begin
  Sleep(Milliseconds);
end;

procedure StallMicroseconds(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := GetTickCount64 + (Microseconds + 999) div 1000;
  while GetTickCount64 < Deadline do
    ;
end;

procedure SetLightTriggerState(Name: PChar; IsOn: Boolean);
begin
end;

end.
