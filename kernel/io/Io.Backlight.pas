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
  The system's backlight: one level (0 to BacklightLevelScale, 1000)
  for the built-in panel, whoever can set it.

  Drivers register what they can do (RegisterBacklight): a graphics
  driver the panel's own control (the AMD driver: the eDP panel's DPCD
  brightness or DMCUB's ABM on the PWM pin; BacklightPriorityNative),
  the platform code ACPI's video output (_BCL, _BCM, _BQC:
  BacklightPriorityFirmware), as Linux prefers a native backlight to
  acpi_video. The best one registered is used, and logged
  ("[backlight] using amd-dpcd"); a better one arriving later takes over
  at the level the first had. Every backend registered is kept, as
  Linux keeps each backlight device: when a driver stops it withdraws
  its own (UnregisterBacklight, backlight_device_unregister), which
  waits until the thread is out of its routine; the best one left takes
  over at the level wanted (a GPU driver's going leaves ACPI's).

  Setting it (SetBacklightLevel: the system call, the lid) only notes
  the level wanted and wakes the backlight's thread, which calls the
  backend: an ACPI method runs AML (a large stack, the interpreter's
  lock) and a panel's AUX transfer waits, neither of which a caller's
  thread may do. The level read back is the one wanted. Blanking (the
  lid closed) turns the backlight off without forgetting the level, and
  unblanking brings it back.
}
unit Io.Backlight;

{$mode objfpc}

interface

const
  BacklightPriorityFirmware = 10;
  BacklightPriorityNative = 20;
  BacklightNameCapacity = 32;

type
  { Level 0 to BacklightLevelScale; True if the backend took it. On the
    backlight's thread. }
  TBacklightSetRoutine = function(Context: Pointer; Level: LongWord): Boolean;

{ A backend; Steps: its distinct levels (0 if not known); Level: the
  level it is at now (as far as it knows). }
procedure RegisterBacklight(Name: PChar; Priority: Integer; Steps: LongWord; Level: LongWord;
  SetLevel: TBacklightSetRoutine; Context: Pointer);
{ Withdraws the backend registered with SetLevel and Context; when
  this returns the routine is not running and is not called again. }
procedure UnregisterBacklight(SetLevel: TBacklightSetRoutine; Context: Pointer);
function BacklightIsPresent: Boolean;
{ The level wanted (BacklightLevelScale when there is no backlight). }
function BacklightLevel: LongWord;
{ Asks for Level (clamped to the scale); False without a backlight. }
function SetBacklightLevel(Level: LongWord): Boolean;
{ Off (Blanked) or back to the level, the level kept. }
procedure SetBacklightBlanked(Blanked: Boolean);
function BacklightIsBlanked: Boolean;
{ The backend's name ('' if none) and its steps. }
procedure DescribeBacklight(Name: PChar; Capacity: Integer; out Steps: LongWord);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Scheduler,
  Processes.Thread,
  Kernel.LedgerOwners,
  Debug.Output;

const
  BacklightStackSize = 256 * 1024;
  BacklightThreadPriority = 18;
  MaximumBacklights = 4;
  BackendWaitMilliseconds = 1;

type
  TBacklightBackend = record
    Name: array[0..BacklightNameCapacity - 1] of Char;
    Priority: Integer;
    Steps: LongWord;
    SetLevel: TBacklightSetRoutine;
    Context: Pointer;
  end;

var
  Lock: TSpinLock;
  Present: Boolean = False;
  { Every backend registered; the one in use is copied below. }
  Backends: array[0..MaximumBacklights - 1] of TBacklightBackend;
  BackendCount: LongInt;
  { The thread is in BackendSet (under Lock to set and clear). }
  RoutineRunning: Boolean;
  BackendName: array[0..BacklightNameCapacity - 1] of Char;
  BackendPriority: Integer;
  BackendSteps: LongWord;
  BackendSet: TBacklightSetRoutine;
  BackendContext: Pointer;
  WantedLevel: LongWord = BacklightLevelScale;
  Blanked: Boolean = False;
  { The level the backend was last given (High(LongWord): none yet). }
  AppliedLevel: LongWord = High(LongWord);
  Failures: LongWord;
  WorkArrived: TEvent;
  ThreadStarting: PtrUInt = 0;
  ThreadReady: Boolean = False;

procedure Say(Text: PChar; Level: LongWord; ShowLevel: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('backlight');
  DebugWrite(Text);
  if ShowLevel then
  begin
    DebugWriteDecimal(Level div 10);
    DebugWrite('.');
    DebugWriteDecimal(Level mod 10);
    DebugWrite('%');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ The backlight's thread: gives the backend the level wanted (0 while
  blanked) whenever it changes. }
procedure RunBacklight(Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
  Target: LongWord;
  Routine: TBacklightSetRoutine;
  RoutineContext: Pointer;
  Taken: Boolean;
  Current: Boolean;
begin
  while True do
  begin
    WaitForEvent(WorkArrived);
    repeat
      PreviousLevel := AcquireSpinLock(Lock);
      Target := WantedLevel;
      if Blanked then
        Target := 0;
      Routine := BackendSet;
      RoutineContext := BackendContext;
      RoutineRunning := (Routine <> nil) and (Target <> AppliedLevel);
      ReleaseSpinLock(Lock, PreviousLevel);
      if not RoutineRunning then
        Break;
      Taken := Routine(RoutineContext, Target);
      PreviousLevel := AcquireSpinLock(Lock);
      RoutineRunning := False;
      { A backend withdrawn meanwhile: the level went to the old one. }
      Current := (BackendSet = Routine) and (BackendContext = RoutineContext);
      if Taken and Current then
        AppliedLevel := Target;
      ReleaseSpinLock(Lock, PreviousLevel);
      if Taken then
        Continue
      else
      begin
        Inc(Failures);
        { Logged the first times only: a backend that refuses refuses
          every key press. }
        if Failures <= 3 then
          Say('the backend did not take the level ', Target, True);
        Break;
      end;
    until False;
  end;
end;

{ Once, by the first backend (drivers may register from two threads);
  the kernel's thread, not that driver's. }
procedure StartThread;
var
  PreviousOwner: TLedgerOwner;
begin
  if AtomicExchange(ThreadStarting, 1) <> 0 then
    Exit;
  InitializeEvent(WorkArrived, EventKindSynchronization, False);
  ThreadReady := True;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  CreateSystemThread(@RunBacklight, nil, BacklightThreadPriority, 'Backlight', False, BacklightStackSize);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure WakeThread;
begin
  if ThreadReady then
    SignalEvent(WorkArrived);
end;

{ Backend Index becomes the one in use (Lock held). }
procedure UseBackend(Index: LongInt);
begin
  CopyText(@BackendName[0], @Backends[Index].Name[0], SizeOf(BackendName));
  BackendPriority := Backends[Index].Priority;
  BackendSteps := Backends[Index].Steps;
  BackendSet := Backends[Index].SetLevel;
  BackendContext := Backends[Index].Context;
end;

procedure RegisterBacklight(Name: PChar; Priority: Integer; Steps: LongWord; Level: LongWord;
  SetLevel: TBacklightSetRoutine; Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
  Taken: Boolean;
  WasPresent: Boolean;
  Kept: Boolean;
begin
  if Level > BacklightLevelScale then
    Level := BacklightLevelScale;
  StartThread;
  PreviousLevel := AcquireSpinLock(Lock);
  Kept := BackendCount < MaximumBacklights;
  if Kept then
  begin
    CopyText(@Backends[BackendCount].Name[0], Name, BacklightNameCapacity);
    Backends[BackendCount].Priority := Priority;
    Backends[BackendCount].Steps := Steps;
    Backends[BackendCount].SetLevel := SetLevel;
    Backends[BackendCount].Context := Context;
    Inc(BackendCount);
  end;
  WasPresent := Present;
  Taken := Kept and (not Present or (Priority > BackendPriority));
  if Taken then
  begin
    UseBackend(BackendCount - 1);
    { A first backend starts where it is; one taking over is given the
      level the system had. }
    if not WasPresent then
    begin
      WantedLevel := Level;
      AppliedLevel := Level;
    end
    else
      AppliedLevel := High(LongWord);
    Present := True;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  DebugBeginMessage;
  DebugWriteTag('backlight');
  if Taken then
    DebugWrite('using ')
  else if not Kept then
    DebugWrite('no room for another backend: ')
  else
    DebugWrite('also offered, not used (a better one is): ');
  DebugWrite(Name);
  DebugWrite(' (');
  if Steps > 0 then
  begin
    DebugWriteDecimal(Steps);
    DebugWrite(' levels, ');
  end;
  DebugWrite('now ');
  DebugWriteDecimal(Level div 10);
  DebugWriteLine('%)');
  DebugEndMessage;
  if Taken and WasPresent then
    WakeThread;
end;

procedure UnregisterBacklight(SetLevel: TBacklightSetRoutine; Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Best: LongInt;
  WasInUse: Boolean;
  Running: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Lock);
  WasInUse := Present and (BackendSet = SetLevel) and (BackendContext = Context);
  Index := 0;
  while Index < BackendCount do
    if (Backends[Index].SetLevel = SetLevel) and (Backends[Index].Context = Context) then
    begin
      Dec(BackendCount);
      Backends[Index] := Backends[BackendCount];
    end
    else
      Inc(Index);
  if WasInUse then
  begin
    Best := -1;
    for Index := 0 to BackendCount - 1 do
      if (Best < 0) or (Backends[Index].Priority > Backends[Best].Priority) then
        Best := Index;
    Present := Best >= 0;
    if Present then
      UseBackend(Best)
    else
    begin
      BackendName[0] := #0;
      BackendSteps := 0;
      BackendSet := nil;
      BackendContext := nil;
    end;
    { The one taking over is given the level wanted. }
    AppliedLevel := High(LongWord);
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if not WasInUse then
    Exit;
  { The thread may be in the routine taken before the change. }
  repeat
    PreviousLevel := AcquireSpinLock(Lock);
    Running := RoutineRunning;
    ReleaseSpinLock(Lock, PreviousLevel);
    if Running then
      SleepMilliseconds(BackendWaitMilliseconds);
  until not Running;
  DebugBeginMessage;
  DebugWriteTag('backlight');
  if Present then
  begin
    DebugWrite('a backend withdrawn; using ');
    DebugWriteLine(@BackendName[0]);
  end
  else
    DebugWriteLine('the backend withdrawn; no backlight left');
  DebugEndMessage;
  if Present then
    WakeThread;
end;

function BacklightIsPresent: Boolean;
begin
  Result := Present;
end;

function BacklightLevel: LongWord;
begin
  Result := WantedLevel;
end;

function SetBacklightLevel(Level: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  if not Present then
    Exit(False);
  if Level > BacklightLevelScale then
    Level := BacklightLevelScale;
  PreviousLevel := AcquireSpinLock(Lock);
  WantedLevel := Level;
  ReleaseSpinLock(Lock, PreviousLevel);
  WakeThread;
  Result := True;
end;

procedure SetBacklightBlanked(Blanked: Boolean);
var
  PreviousLevel: TPriorityLevel;
begin
  if not Present then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  Io.Backlight.Blanked := Blanked;
  ReleaseSpinLock(Lock, PreviousLevel);
  if Blanked then
    Say('off (blanked)', 0, False)
  else
    Say('back on at ', WantedLevel, True);
  WakeThread;
end;

function BacklightIsBlanked: Boolean;
begin
  Result := Blanked;
end;

procedure DescribeBacklight(Name: PChar; Capacity: Integer; out Steps: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Lock);
  if Present then
    CopyText(Name, @BackendName[0], Capacity)
  else if Capacity > 0 then
    Name[0] := #0;
  Steps := BackendSteps;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

end.
