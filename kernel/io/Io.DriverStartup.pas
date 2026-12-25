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
  start-up thread; they may sleep, wait and take mutexes. A module's
  entries are registered here when the module is linked before their
  stage (the boot set's, Modules.Loader), with a context, and called at
  once when it has passed, as Linux runs a built-in driver's initcall
  at its level and a module's init at load. DriverStageRegistration is
  the built-in drivers' registration (Io.BuiltinDrivers), after which
  the start-up runs it for the modules' "register" entries.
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
    DriverStageModulesLoaded,
    { With the drivers' registration, before the buses make their nodes
      (Io.Startup.InitializeBuses, after Io.BuiltinDrivers'): the boot
      set's "register" entries. The modules' list (scripts/
      kernel_modules.py, STAGES) has the stages in this order. }
    DriverStageRegistration);

  TDriverStartupRoutine = procedure;
  TDriverStartupContextRoutine = procedure(Context: Pointer);

{ Runs Routine when Stage comes; in registration order within a stage. }
procedure RegisterDriverStartup(Stage: TDriverStartupStage; Routine: TDriverStartupRoutine);
{ A module's entry: registered for Stage with its context if the stage
  has not begun to run (True), else False and the caller calls it now.
  The check and the registration are one step, so no routine is missed
  by a stage that starts meanwhile. }
function DeferDriverStartup(Stage: TDriverStartupStage; Routine: TDriverStartupContextRoutine;
  Context: Pointer): Boolean;
{ Runs Stage's routines (the kernel's start-up), those registered while
  it runs too. }
procedure RunDriverStartup(Stage: TDriverStartupStage);
{ Stage is passed over (the start-up decided its built-in routines are
  not wanted: the watchdog stage with a watchdog already there). It
  counts as run from now on, and the modules' entries registered for it
  run all the same, as a module's init always runs: else they would wait
  for a stage that never comes, and every later module's entry for it
  too. }
procedure PassDriverStartup(Stage: TDriverStartupStage);
{ True once Stage has begun to run: a routine for it is called at once
  rather than registered. }
function DriverStartupStageHasRun(Stage: TDriverStartupStage): Boolean;

implementation

uses
  Kernel.Panic,
  Kernel.SpinLock,
  Kernel.PriorityLevel;

const
  MaximumStartupRoutines = 128;

type
  TStartupRoutine = record
    Plain: TDriverStartupRoutine;
    WithContext: TDriverStartupContextRoutine;
    Context: Pointer;
    Stage: TDriverStartupStage;
  end;

var
  Routines: array[0..MaximumStartupRoutines - 1] of TStartupRoutine;
  RoutineCount: Integer;
  StageRan: array[TDriverStartupStage] of Boolean;
  { Modules may register from the module thread while a stage runs. }
  RoutinesLock: TSpinLock;
  LockReady: Boolean;

procedure PrepareLock;
begin
  { The first registration is on the start-up thread, before any other
    thread registers. }
  if not LockReady then
  begin
    InitializeSpinLock(RoutinesLock);
    LockReady := True;
  end;
end;

{ Adds a routine; False (nothing added) when OnlyBeforeStage and the
  stage has begun to run. }
function AddRoutine(Stage: TDriverStartupStage; Plain: TDriverStartupRoutine;
  WithContext: TDriverStartupContextRoutine; Context: Pointer; OnlyBeforeStage: Boolean): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PrepareLock;
  PreviousLevel := AcquireSpinLock(RoutinesLock);
  if OnlyBeforeStage and StageRan[Stage] then
  begin
    ReleaseSpinLock(RoutinesLock, PreviousLevel);
    Exit(False);
  end;
  if RoutineCount >= MaximumStartupRoutines then
  begin
    ReleaseSpinLock(RoutinesLock, PreviousLevel);
    KernelPanicWithCode(PanicInitializationFailed, 'too many driver start routines', 0, 0, 0, 0);
  end;
  Routines[RoutineCount].Plain := Plain;
  Routines[RoutineCount].WithContext := WithContext;
  Routines[RoutineCount].Context := Context;
  Routines[RoutineCount].Stage := Stage;
  Inc(RoutineCount);
  ReleaseSpinLock(RoutinesLock, PreviousLevel);
  Result := True;
end;

procedure RegisterDriverStartup(Stage: TDriverStartupStage; Routine: TDriverStartupRoutine);
begin
  AddRoutine(Stage, Routine, nil, nil, False);
end;

function DeferDriverStartup(Stage: TDriverStartupStage; Routine: TDriverStartupContextRoutine;
  Context: Pointer): Boolean;
begin
  Result := AddRoutine(Stage, nil, Routine, Context, True);
end;

function DriverStartupStageHasRun(Stage: TDriverStartupStage): Boolean;
begin
  Result := StageRan[Stage];
end;

{ Runs Stage's routines, or only the modules' (ModulesOnly). }
procedure RunStageRoutines(Stage: TDriverStartupStage; ModulesOnly: Boolean);
var
  Index: Integer;
  Entry: TStartupRoutine;
  PreviousLevel: TPriorityLevel;
  Found: Boolean;
begin
  PrepareLock;
  PreviousLevel := AcquireSpinLock(RoutinesLock);
  StageRan[Stage] := True;
  ReleaseSpinLock(RoutinesLock, PreviousLevel);
  Index := 0;
  repeat
    { Each routine copied out under the lock and called without it. }
    PreviousLevel := AcquireSpinLock(RoutinesLock);
    Found := False;
    while (Index < RoutineCount) and not Found do
    begin
      if (Routines[Index].Stage = Stage) and not (ModulesOnly and Assigned(Routines[Index].Plain)) then
      begin
        Entry := Routines[Index];
        Found := True;
      end;
      Inc(Index);
    end;
    ReleaseSpinLock(RoutinesLock, PreviousLevel);
    if Found then
    begin
      if Assigned(Entry.Plain) then
        Entry.Plain()
      else
        Entry.WithContext(Entry.Context);
    end;
  until not Found;
end;

procedure RunDriverStartup(Stage: TDriverStartupStage);
begin
  RunStageRoutines(Stage, False);
end;

procedure PassDriverStartup(Stage: TDriverStartupStage);
begin
  RunStageRoutines(Stage, True);
end;

end.
