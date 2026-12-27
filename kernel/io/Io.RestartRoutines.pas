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
  What drivers do to their devices just before the machine restarts
  (Linux's .shutdown with system_state == SYSTEM_RESTART): the shutdown
  thread runs every routine registered, last registered first, after the
  volumes were synchronized and before the reset (Processes.Shutdown).
  For a device that the firmware would trip over in the state it is left
  in (a UAS disk, which some firmware hangs on at boot: uas_shutdown).

  A routine runs at passive level and may wait (for transfers, commands);
  it must not take long. Up to MaximumRestartRoutines at once.
}
unit Io.RestartRoutines;

{$mode objfpc}

interface

type
  TRestartRoutine = procedure(Context: Pointer);

const
  MaximumRestartRoutines = 32;

{ Adds Routine (with Context); False if the table is full. }
function RegisterRestartRoutine(Routine: TRestartRoutine; Context: Pointer): Boolean;
{ Takes it off again (the driver let go of its device). }
procedure UnregisterRestartRoutine(Routine: TRestartRoutine; Context: Pointer);
{ The shutdown thread, before a restart. }
procedure RunRestartRoutines;

implementation

uses
  Kernel.PriorityLevel,
  Kernel.SpinLock;

type
  TRestartEntry = record
    Routine: TRestartRoutine;
    Context: Pointer;
  end;

var
  Entries: array[0..MaximumRestartRoutines - 1] of TRestartEntry;
  EntryCount: Integer;
  { Free when zero (LockIsFree), so usable before anything runs. }
  EntryLock: TSpinLock;

function RegisterRestartRoutine(Routine: TRestartRoutine; Context: Pointer): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(EntryLock);
  Result := EntryCount < MaximumRestartRoutines;
  if Result then
  begin
    Entries[EntryCount].Routine := Routine;
    Entries[EntryCount].Context := Context;
    Inc(EntryCount);
  end;
  ReleaseSpinLock(EntryLock, PreviousLevel);
end;

procedure UnregisterRestartRoutine(Routine: TRestartRoutine; Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Moved: Integer;
begin
  PreviousLevel := AcquireSpinLock(EntryLock);
  for Index := 0 to EntryCount - 1 do
    if (Entries[Index].Routine = Routine) and (Entries[Index].Context = Context) then
    begin
      for Moved := Index to EntryCount - 2 do
        Entries[Moved] := Entries[Moved + 1];
      Dec(EntryCount);
      Break;
    end;
  ReleaseSpinLock(EntryLock, PreviousLevel);
end;

procedure RunRestartRoutines;
var
  PreviousLevel: TPriorityLevel;
  Taken: array[0..MaximumRestartRoutines - 1] of TRestartEntry;
  Count: Integer;
  Index: Integer;
begin
  { Taken off the table, then run without the lock (they wait). }
  PreviousLevel := AcquireSpinLock(EntryLock);
  Count := EntryCount;
  for Index := 0 to Count - 1 do
    Taken[Index] := Entries[Index];
  EntryCount := 0;
  ReleaseSpinLock(EntryLock, PreviousLevel);
  for Index := Count - 1 downto 0 do
    Taken[Index].Routine(Taken[Index].Context);
end;

end.
