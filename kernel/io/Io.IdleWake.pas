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
  What wakes the machine from suspend to idle.

  Suspended to idle, the machine keeps running: its processors idle in
  their deepest state and every interrupt still arrives. Most of them
  (the embedded controller's battery and fan events, a timer) are not
  reasons to wake; those that are say so here, from wherever they are
  noticed: the SCI handler (the power button, the clock's alarm, a wake
  device's GPE), the lid's Notify, a key press. Each request is a reason
  bit, callable at any level (an interrupt handler's too): the bits are
  kept and a deferred call signals the suspend thread, which waits in
  WaitForIdleWake.

  A reason may need checking before it counts (Linux's s2idle loop does
  the same): a lid Notify with the lid still closed is the embedded
  controller's chatter. The platform gives that check
  (SetIdleWakeCheck); the suspend thread calls it, and goes back to
  sleep when it says no.

  Outside suspend to idle nothing is armed and requests are ignored, so
  callers need not know whether the machine sleeps.
}
unit Io.IdleWake;

{$mode objfpc}

interface

const
  IdleWakePowerButton = $01;
  IdleWakeSleepButton = $02;
  IdleWakeLid = $04;
  IdleWakeAlarm = $08;
  { A wake device's GPE (a USB controller's PME). }
  IdleWakeDevice = $10;
  IdleWakeKeyboard = $20;
  { A request with no better name (a test, a debugger). }
  IdleWakeOther = $40;

type
  { True if Reason really is a reason to wake (the suspend thread calls
    it, at passive level: it may run AML). }
  TIdleWakeCheck = function(Reason: LongWord): Boolean;

{ Arms the requests (the suspend thread, before it sleeps). }
procedure ArmIdleWake;
procedure DisarmIdleWake;
function IdleWakeIsArmed: Boolean;
{ Any level. Detail: what (a GPE number) where there is something to say. }
procedure RequestIdleWake(Reason: LongWord; Detail: LongWord);
{ Waits until a request comes; the reasons (bits) since the last call,
  and the detail of the last one. }
function WaitForIdleWake(out Detail: LongWord): LongWord;
procedure SetIdleWakeCheck(Check: TIdleWakeCheck);
{ True if Reason is checked and the check says no. }
function IdleWakeIsSpurious(Reason: LongWord): Boolean;
{ The reasons' names, for the log ("the power button"). }
function IdleWakeReasonName(Reason: LongWord): PChar;

implementation

uses
  Runtime.Atomic,
  Kernel.Events,
  Kernel.DeferredCalls;

var
  Armed: PtrUInt = 0;
  Pending: PtrUInt = 0;
  LastDetail: PtrUInt = 0;
  Arrived: TEvent;
  SignalCall: TDeferredCall;
  Initialized: Boolean = False;
  WakeCheck: TIdleWakeCheck = nil;

procedure SignalArrival(Context: Pointer);
begin
  SignalEvent(Arrived);
end;

procedure ArmIdleWake;
begin
  if not Initialized then
  begin
    InitializeEvent(Arrived, EventKindSynchronization, False);
    InitializeDeferredCall(SignalCall, @SignalArrival, nil);
    Initialized := True;
  end;
  AtomicExchange(Pending, 0);
  ResetEvent(Arrived);
  AtomicExchange(Armed, 1);
end;

procedure DisarmIdleWake;
begin
  AtomicExchange(Armed, 0);
end;

function IdleWakeIsArmed: Boolean;
begin
  Result := AtomicLoad(Armed) <> 0;
end;

procedure RequestIdleWake(Reason: LongWord; Detail: LongWord);
begin
  if AtomicLoad(Armed) = 0 then
    Exit;
  AtomicExchange(LastDetail, Detail);
  AtomicOr(Pending, Reason);
  QueueDeferredCall(SignalCall);
end;

function WaitForIdleWake(out Detail: LongWord): LongWord;
begin
  repeat
    Result := LongWord(AtomicExchange(Pending, 0));
    if Result = 0 then
      WaitForEvent(Arrived);
  until Result <> 0;
  Detail := LongWord(AtomicLoad(LastDetail));
end;

procedure SetIdleWakeCheck(Check: TIdleWakeCheck);
begin
  WakeCheck := Check;
end;

function IdleWakeIsSpurious(Reason: LongWord): Boolean;
begin
  Result := Assigned(WakeCheck) and not WakeCheck(Reason);
end;

function IdleWakeReasonName(Reason: LongWord): PChar;
begin
  if (Reason and IdleWakePowerButton) <> 0 then
    Result := 'the power button'
  else if (Reason and IdleWakeLid) <> 0 then
    Result := 'the lid'
  else if (Reason and IdleWakeAlarm) <> 0 then
    Result := 'the alarm'
  else if (Reason and IdleWakeKeyboard) <> 0 then
    Result := 'a key'
  else if (Reason and IdleWakeDevice) <> 0 then
    Result := 'a wake device''s event'
  else if (Reason and IdleWakeSleepButton) <> 0 then
    Result := 'the sleep button'
  else
    Result := 'a request';
end;

end.
