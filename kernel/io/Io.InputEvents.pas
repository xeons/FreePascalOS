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
  Input events: every keyboard and pointing device as one stream of
  events (TAbiInputEvent), for the program that takes the input (a
  display server).

  The device is /dev/events. One program opens it at a time; while it is
  open, the keyboards' characters stop going to the text console (they
  come as events instead), and when it closes they go back. Drivers add
  events from any level, interrupt handlers included (AddInputEvent);
  nobody listening, they are dropped, but each switch's last value
  (the lid, tablet mode) is kept and told to the next program that
  opens it, before anything else (as evdev's EVIOCGSW gives the state
  at open), until the device that set it is gone (ForgetInputSource:
  a switch of it that was on is then told off, Io.SwitchStates). Each device gets a source number
  (NewInputSource) the events carry. Reads return whole events, as many
  as fit and have arrived, waiting for at least one.
}
unit Io.InputEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

procedure InitializeInputEvents;
{ A number for a new keyboard or pointing device. }
function NewInputSource: Word;
{ True while a program has the input (the console does not). }
function InputIsTaken: Boolean;
{ Queues Event (its time is filled in). Any level. }
procedure AddInputEvent(var Event: TAbiInputEvent);
{ The device numbered Source is gone (its driver stopped): the switch
  values it gave are no longer told to a new reader, and the reader
  there is hears each of them that was on turned off (0), as Linux's
  clients take a vanished switch device. Any level. }
procedure ForgetInputSource(Source: Word);

type
  { The keyboards' counts the input test reads at the end
    (Io.Startup.WriteKeyboardSummary). }
  TKeyboardCounter = (KeyboardCounterPs2Keys, KeyboardCounterUsbKeys,
    KeyboardCounterUsbRepeats, KeyboardCounterLightsReports);
  TKeyboardCounterRoutine = function: QWord;

{ A keyboard driver's count (at registration or start, before any key). }
procedure SetKeyboardCounter(Counter: TKeyboardCounter; Routine: TKeyboardCounterRoutine);
{ The count, 0 with no driver that keeps it. }
function ReadKeyboardCounter(Counter: TKeyboardCounter): QWord;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Events,
  Kernel.PriorityBoosts,
  Kernel.PriorityLevel,
  Kernel.Arch.Cpu,
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Clock,
  Io.Manager,
  Io.SwitchStates,
  Io.PointerDevices,
  Debug.Output;

const
  RingCapacity = 256;
  OwnerOnly = $180; { rw------- }

var
  Driver: PDriverObject;
  Lock: TSpinLock;
  Ring: array[0..RingCapacity - 1] of TAbiInputEvent;
  RingStart: LongWord;
  RingCount: LongWord;
  Dropped: QWord;
  WaitingReads: TRequestQueue;
  CompleteReads: TDeferredCall;
  Taken: Boolean;
  NextSource: Int64;
  KeyboardCounters: array[TKeyboardCounter] of TKeyboardCounterRoutine;
  { Signaled while events wait to be read. }
  Ready: TEvent;
  { Each switch's last value (InputSwitch*; -1 none yet), told again to
    a new reader: a convertible already folded into a tablet when the
    display server starts says so once, at boot, when nobody listens.
    Kept and read under Lock, so what a new reader is told and what
    comes after it are in order. }
  Switches: TSwitchStates;

{ Moves whole events into Request; Lock held. }
function TakeEventsLocked(var Request: TIoRequest): QWord;
var
  Destination: PAbiInputEvent;
  Count: QWord;
begin
  Destination := PAbiInputEvent(Request.Buffer);
  Count := 0;
  while ((Count + 1) * SizeOf(TAbiInputEvent) <= Request.Length) and (RingCount > 0) do
  begin
    Destination[Count] := Ring[RingStart];
    RingStart := (RingStart + 1) mod RingCapacity;
    Dec(RingCount);
    Inc(Count);
  end;
  if RingCount = 0 then
    ResetEvent(Ready);
  Result := Count * SizeOf(TAbiInputEvent);
end;

procedure CompleteWaitingReads(Context: Pointer);
var
  Request: PIoRequest;
  WereEnabled: Boolean;
begin
  repeat
    Request := nil;
    WereEnabled := SaveAndDisableInterrupts;
    AcquireSpinLockAtCurrentLevel(Lock);
    if RingCount > 0 then
    begin
      Request := TakeQueuedRequest(WaitingReads);
      if Request <> nil then
        Request^.Information := Int64(TakeEventsLocked(Request^));
    end;
    ReleaseSpinLockAtCurrentLevel(Lock);
    RestoreInterrupts(WereEnabled);
    if Request = nil then
      Break;
    CompleteRequestWithBoost(Request^, ErrorNone, BoostInput);
  until False;
  { Interrupt handlers add events but cannot signal (above dispatch
    level): it is done here, and reset by the reader that empties the
    ring, both under the lock, so a reset never undoes a newer signal. }
  WereEnabled := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Lock);
  if RingCount > 0 then
    SignalEventWithBoost(Ready, BoostInput);
  ReleaseSpinLockAtCurrentLevel(Lock);
  RestoreInterrupts(WereEnabled);
end;

procedure AddInputEvent(var Event: TAbiInputEvent);
var
  WereEnabled: Boolean;
begin
  Event.Time := UptimeMilliseconds;
  WereEnabled := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Lock);
  if Event.Kind = InputEventSwitch then
    NoteSwitch(Switches, Event.Code, Event.Source, Event.Value);
  if not Taken then
  begin
    ReleaseSpinLockAtCurrentLevel(Lock);
    RestoreInterrupts(WereEnabled);
    Exit;
  end;
  if RingCount < RingCapacity then
  begin
    Ring[(RingStart + RingCount) mod RingCapacity] := Event;
    Inc(RingCount);
  end
  else
    Inc(Dropped);
  ReleaseSpinLockAtCurrentLevel(Lock);
  RestoreInterrupts(WereEnabled);
  QueueDeferredCall(CompleteReads);
end;

function NewInputSource: Word;
begin
  Result := Word(AtomicIncrement(NextSource) - 1);
end;

procedure SetKeyboardCounter(Counter: TKeyboardCounter; Routine: TKeyboardCounterRoutine);
begin
  KeyboardCounters[Counter] := Routine;
end;

function ReadKeyboardCounter(Counter: TKeyboardCounter): QWord;
begin
  if Assigned(KeyboardCounters[Counter]) then
    Result := KeyboardCounters[Counter]()
  else
    Result := 0;
end;

function InputIsTaken: Boolean;
begin
  Result := Taken;
end;

{ --- The device ------------------------------------------------------------- }

{ A switch event into the ring; Lock held. }
procedure QueueSwitchLocked(Code: LongWord; Source: Word; Value: LongInt; Time: QWord);
var
  Event: TAbiInputEvent;
begin
  if RingCount >= RingCapacity then
  begin
    Inc(Dropped);
    Exit;
  end;
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := InputEventSwitch;
  Event.Source := Source;
  Event.Code := Code;
  Event.Value := Value;
  Event.Time := Time;
  Ring[(RingStart + RingCount) mod RingCapacity] := Event;
  Inc(RingCount);
end;

procedure ForgetInputSource(Source: Word);
var
  WereEnabled: Boolean;
  Code: LongWord;
  WereOn: LongWord;
  Now: QWord;
  Queued: Boolean;
begin
  Now := UptimeMilliseconds;
  Queued := False;
  WereEnabled := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Lock);
  WereOn := ForgetSwitchSource(Switches, Source);
  { The reader hears a switch that was on turned off with its device,
    as Linux's clients take a switch device that vanished (tablet mode
    off: the display server turns the screen back). }
  if Taken then
    for Code := 0 to SwitchStateCodes - 1 do
      if (WereOn and (LongWord(1) shl Code)) <> 0 then
      begin
        QueueSwitchLocked(Code, Source, 0, Now);
        Queued := True;
      end;
  ReleaseSpinLockAtCurrentLevel(Lock);
  RestoreInterrupts(WereEnabled);
  if Queued then
    QueueDeferredCall(CompleteReads);
end;

{ Each switch's last value into the empty ring for a new reader, as
  evdev's EVIOCGSW gives the state at open; Lock held, so a switch
  moving meanwhile comes after it, not before. }
procedure ReplaySwitchesLocked(Time: QWord);
var
  Code: LongWord;
begin
  for Code := 0 to SwitchStateCodes - 1 do
    if SwitchValue(Switches, Code) >= 0 then
      QueueSwitchLocked(Code, SwitchSource(Switches, Code), SwitchValue(Switches, Code), Time);
end;

function OpenEvents(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  WereEnabled: Boolean;
  PreviousLevel: TPriorityLevel;
  Now: QWord;
begin
  if Taken then
    Exit(ErrorBusy);
  Now := UptimeMilliseconds;
  { At dispatch level, so resetting the event (which takes the
    dispatcher lock) cannot switch threads with the lock held. }
  PreviousLevel := RaisePriorityLevel(DispatchLevel);
  WereEnabled := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Lock);
  RingStart := 0;
  RingCount := 0;
  ResetEvent(Ready);
  { The taker hears where the switches stand first. }
  ReplaySwitchesLocked(Now);
  Taken := True;
  ReleaseSpinLockAtCurrentLevel(Lock);
  RestoreInterrupts(WereEnabled);
  LowerPriorityLevel(PreviousLevel);
  if RingCount > 0 then
    QueueDeferredCall(CompleteReads);
  { And how many mice there are (Io.PointerDevices). }
  AnnouncePointerDevices;
  Result := ErrorNone;
end;

function CloseEvents(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Taken := False;
  Result := ErrorNone;
end;

function ReadEvents(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  WereEnabled: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  if Request.Length < SizeOf(TAbiInputEvent) then
    Exit(ErrorInvalidArgument);
  { (At dispatch level for the same reason as in OpenEvents.) }
  PreviousLevel := RaisePriorityLevel(DispatchLevel);
  WereEnabled := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Lock);
  Request.Information := Int64(TakeEventsLocked(Request));
  ReleaseSpinLockAtCurrentLevel(Lock);
  RestoreInterrupts(WereEnabled);
  LowerPriorityLevel(PreviousLevel);
  if Request.Information > 0 then
    Exit(ErrorNone);
  if not QueueRequest(WaitingReads, Request) then
    Exit(ErrorInterrupted);
  QueueDeferredCall(CompleteReads);
  Result := StatusPending;
end;

procedure InitializeInputEvents;
var
  Dispatch: TDispatchTable;
  Device: PDeviceObject;
begin
  InitializeSpinLock(Lock);
  InitializeSwitchStates(Switches);
  InitializeEvent(Ready, EventKindNotification, False);
  InitializeRequestQueue(WaitingReads);
  InitializeDeferredCall(CompleteReads, @CompleteWaitingReads, nil);
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenEvents;
  Dispatch[IoFunctionClose] := @CloseEvents;
  Dispatch[IoFunctionRead] := @ReadEvents;
  Driver := CreateDriver('events', Dispatch);
  Device := CreateDevice(Driver, 'events', DeviceKindCharacter, OwnerOnly, 0);
  if Device <> nil then
    Device^.ReadyEvent := @Ready
  else
  begin
    DebugBeginMessage;
    DebugWriteTag('input');
    DebugWriteLine('could not create /dev/events');
    DebugEndMessage;
  end;
end;

end.
