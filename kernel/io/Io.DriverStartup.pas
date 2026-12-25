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
  Driver start stages: the points of the kernel's start-up at which
  built-in drivers run a routine of their own, as Linux's initcall
  levels.

  Most drivers need nothing of the sort: the device manager starts them
  as their nodes appear and the services they need are ready
  (Io.DeviceManager). What is left are drivers that find their devices
  the old way (platform devices with no node, PC ports probed), class
  drivers that must be registered before a bus enumerates, and threads
  that start once the kernel's own are running. The built-in table
  (Io.BuiltinDrivers) registers their routines here, and the kernel's
  start-up (Io.Startup, Kernel.Startup) runs each stage where the old
  direct calls were, so the core names no driver.

  The routines of a stage run in the order they were registered, on the
  start-up thread; they may sleep, wait and take mutexes. Registration
  happens before the first stage runs and is not locked.
}
unit Io.DriverStartup;

{$mode objfpc}

interface

type
  TDriverStartupStage = (
    { Input devices, after the serial console's input (Io.Startup's
      InitializeBuses). }
    DriverStageInput,
    { Once the buses are up (Io.Startup.StartBusDrivers). }
    DriverStageBuses,
    { The board's firmware interface, first in InitializeIoSystem; a
      driver that finds it registers the board's clocks
      (Power.BoardClocks). }
    DriverStageBoardFirmware,
    { A hardware watchdog found no other way, when none is present yet. }
    DriverStageWatchdog,
    { Serial ports for programs. }
    DriverStageSerialPorts,
    { USB device, hub and class drivers, before xHCI enumerates. }
    DriverStageUsbDrivers,
    { After the I/O system's drivers are started: devices with no node
      (the old way), after the other drivers of their kinds. }
    DriverStageIoSystemStarted,
    { With the kernel's threads (Kernel.Startup): drivers' own threads. }
    DriverStageThreads,
    { After the self tests, with the relay's test device: the tests'
      virtual devices, when the options ask for them. }
    DriverStageTestDevices,
    { After the boot pass loaded the modules the devices there need
      (Modules.Requests), before the first program: what asks for a
      module by name (the tests' virtual camera, usb-video's). }
    DriverStageModulesLoaded);

  TDriverStartupRoutine = procedure;

{ Runs Routine when Stage comes; in registration order within a stage. }
procedure RegisterDriverStartup(Stage: TDriverStartupStage; Routine: TDriverStartupRoutine);
{ Runs Stage's routines (the kernel's start-up). }
procedure RunDriverStartup(Stage: TDriverStartupStage);

implementation

uses
  Kernel.Panic;

const
  MaximumStartupRoutines = 64;

var
  Routines: array[0..MaximumStartupRoutines - 1] of TDriverStartupRoutine;
  Stages: array[0..MaximumStartupRoutines - 1] of TDriverStartupStage;
  RoutineCount: Integer;

procedure RegisterDriverStartup(Stage: TDriverStartupStage; Routine: TDriverStartupRoutine);
begin
  if RoutineCount >= MaximumStartupRoutines then
    KernelPanicWithCode(PanicInitializationFailed, 'too many driver start routines', 0, 0, 0, 0);
  Routines[RoutineCount] := Routine;
  Stages[RoutineCount] := Stage;
  Inc(RoutineCount);
end;

procedure RunDriverStartup(Stage: TDriverStartupStage);
var
  Index: Integer;
begin
  for Index := 0 to RoutineCount - 1 do
    if Stages[Index] = Stage then
      Routines[Index]();
end;

end.
