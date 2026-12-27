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
  Interrupt objects: a user-mode driver's interrupts as a handle it
  waits on (HandleKindInterrupt, Abi.Drivers.inc).

  An interrupt source is what a device's interrupt comes from: a PCI
  function's line or message, a GPIO pin, the relay test device's
  software line. It offers Mask, Unmask and IsAsserting (for
  level-triggered sources) and calls InterruptSourceFired from its
  handler. That routine keeps to the interrupt-level rules: it masks a
  level-triggered source, counts the interrupt with an atomic add and
  queues a deferred call; nothing else (no event, no lock, no log, no
  heap). The deferred call moves the count into the object and signals
  its event (with the input boost), which wakes the driver's thread.

  The driver takes the count (ControlInterruptTake; the event resets),
  quiets its device and, for a level-triggered source, acknowledges
  (ControlInterruptAcknowledge): the source is unmasked, and fires again
  at once if the device still asserts. An edge source needs no
  acknowledge: one that fires while the driver works counts again.

  Objects are bound to the driver host's process that connected them;
  they cannot be passed on (Processes.ObjectCalls). Disconnecting (the
  relay fencing its device) masks the source and makes every call fail
  with ErrorNoDevice; the object lives on while handles name it.

  MaskedSince lets the relay find an interrupt left unacknowledged
  (a hang, after 2 s).
}
unit Relay.Interrupts;

{$mode objfpc}

interface

uses
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.SpinLock;

type
  TInterruptSourceOperations = record
    Mask: procedure(Context: Pointer);
    Unmask: procedure(Context: Pointer);
    IsAsserting: function(Context: Pointer): Boolean;
  end;
  PInterruptSourceOperations = ^TInterruptSourceOperations;

  PInterruptObject = ^TInterruptObject;

  PInterruptSource = ^TInterruptSource;
  TInterruptSource = record
    Operations: PInterruptSourceOperations;
    Context: Pointer;
    LevelTriggered: Boolean;
    { The object it delivers to; nil while none is connected. Set and
      cleared under the object's lock with the source masked. }
    Connected: PInterruptObject;
  end;

  { Told of every delivery and acknowledge (the relay's trace and
    counters); DispatchLevel for deliveries. }
  TInterruptNotify = procedure(Owner: Pointer; Resource: LongWord; Delivered: Boolean; Count: QWord);

  TInterruptObject = record
    Event: TEvent;
    Lock: TSpinLock;
    Source: PInterruptSource;
    Resource: LongWord;
    { Counted by the handler (atomically), moved into Count by the
      deferred call. }
    Fired: Int64;
    Count: QWord;
    Total: QWord;
    Deliver: TDeferredCall;
    BoundProcessId: QWord;
    Disconnected: Boolean;
    { Milliseconds since boot when a level-triggered source was masked
      for the driver; 0 while it is not. }
    MaskedSince: QWord;
    Owner: Pointer;
    Notify: TInterruptNotify;
    { Fault injection (driver.inject=): drop the Nth delivery, add one
      after the Nth. 0: none. }
    LoseAt: QWord;
    SpuriousAt: QWord;
  end;

procedure InitializeInterruptObjects;

{ A new object for Source (one reference, the caller's), connected and
  bound to ProcessId; nil if memory ran out or Source already has one. }
function ConnectInterruptObject(Source: PInterruptSource; Resource: LongWord; ProcessId: QWord;
  Owner: Pointer; Notify: TInterruptNotify): PInterruptObject;
{ Masks the source and cuts it off: calls fail from then on. }
procedure DisconnectInterruptObject(InterruptObject: PInterruptObject);

{ From the source's interrupt handler (any level). }
procedure InterruptSourceFired(Source: PInterruptSource);

{ The control requests (ControlInterrupt*) of process ProcessId:
  Information out, or minus an Abi error. }
function ControlInterruptObject(InterruptObject: PInterruptObject; ProcessId: QWord; Code: QWord;
  Data: Pointer; DataBytes: QWord): Int64;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Abi.SystemCalls,
  Objects.Manager,
  Kernel.Clock,
  Kernel.PriorityLevel,
  Kernel.PriorityBoosts;

var
  InterruptObjectType: TObjectType;

procedure DeleteInterruptObject(ObjectBody: Pointer);
begin
  DisconnectInterruptObject(PInterruptObject(ObjectBody));
  CancelDeferredCall(PInterruptObject(ObjectBody)^.Deliver);
end;

procedure InitializeInterruptObjects;
begin
  RegisterObjectType(InterruptObjectType, 'Interrupt', SizeOf(TInterruptObject), @DeleteInterruptObject);
end;

{ Deferred call: what the handler counted becomes the object's, and the
  waiting driver wakes. }
procedure DeliverInterrupts(Context: Pointer);
var
  InterruptObject: PInterruptObject;
  Fired: Int64;
  Delivered: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  InterruptObject := PInterruptObject(Context);
  Fired := AtomicExchange(PtrUInt(InterruptObject^.Fired), 0);
  if Fired <= 0 then
    Exit;
  PreviousLevel := AcquireSpinLock(InterruptObject^.Lock);
  Delivered := not InterruptObject^.Disconnected;
  if Delivered then
  begin
    Inc(InterruptObject^.Total, QWord(Fired));
    if (InterruptObject^.LoseAt <> 0) and (InterruptObject^.Total = InterruptObject^.LoseAt) then
      Delivered := False
    else
      Inc(InterruptObject^.Count, QWord(Fired));
    if (InterruptObject^.SpuriousAt <> 0) and (InterruptObject^.Total = InterruptObject^.SpuriousAt) then
      Inc(InterruptObject^.Count);
    if InterruptObject^.Source^.LevelTriggered and (InterruptObject^.MaskedSince = 0) then
      InterruptObject^.MaskedSince := UptimeMilliseconds;
  end;
  ReleaseSpinLock(InterruptObject^.Lock, PreviousLevel);
  if Delivered then
    SignalEventWithBoost(InterruptObject^.Event, BoostInput);
  if Assigned(InterruptObject^.Notify) then
    InterruptObject^.Notify(InterruptObject^.Owner, InterruptObject^.Resource, Delivered, QWord(Fired));
end;

function ConnectInterruptObject(Source: PInterruptSource; Resource: LongWord; ProcessId: QWord;
  Owner: Pointer; Notify: TInterruptNotify): PInterruptObject;
begin
  if Source^.Connected <> nil then
    Exit(nil);
  Result := PInterruptObject(CreateObject(InterruptObjectType, nil));
  if Result = nil then
    Exit;
  InitializeEvent(Result^.Event, EventKindNotification, False);
  InitializeSpinLock(Result^.Lock);
  InitializeDeferredCall(Result^.Deliver, @DeliverInterrupts, Result);
  Result^.Source := Source;
  Result^.Resource := Resource;
  Result^.BoundProcessId := ProcessId;
  Result^.Owner := Owner;
  Result^.Notify := Notify;
  { The object lives as long as the source names it: the relay holds a
    reference until it disconnects it. }
  Source^.Connected := Result;
  Source^.Operations^.Unmask(Source^.Context);
  if Source^.LevelTriggered and Source^.Operations^.IsAsserting(Source^.Context) then
    InterruptSourceFired(Source);
end;

procedure DisconnectInterruptObject(InterruptObject: PInterruptObject);
var
  Source: PInterruptSource;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(InterruptObject^.Lock);
  Source := nil;
  if not InterruptObject^.Disconnected then
  begin
    InterruptObject^.Disconnected := True;
    Source := InterruptObject^.Source;
  end;
  ReleaseSpinLock(InterruptObject^.Lock, PreviousLevel);
  if Source = nil then
    Exit;
  Source^.Operations^.Mask(Source^.Context);
  if Source^.Connected = InterruptObject then
    Source^.Connected := nil;
  { A waiting driver wakes and learns it is cut off. }
  SignalEvent(InterruptObject^.Event);
end;

procedure InterruptSourceFired(Source: PInterruptSource);
var
  InterruptObject: PInterruptObject;
begin
  InterruptObject := Source^.Connected;
  if Source^.LevelTriggered then
    Source^.Operations^.Mask(Source^.Context);
  if InterruptObject = nil then
    Exit;
  AtomicIncrement(InterruptObject^.Fired);
  QueueDeferredCall(InterruptObject^.Deliver);
end;

function TakeCount(InterruptObject: PInterruptObject; out Count: QWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  Count := 0;
  PreviousLevel := AcquireSpinLock(InterruptObject^.Lock);
  if InterruptObject^.Disconnected then
    Result := ErrorNoDevice
  else
  begin
    Count := InterruptObject^.Count;
    InterruptObject^.Count := 0;
    ResetEvent(InterruptObject^.Event);
    Result := ErrorNone;
  end;
  ReleaseSpinLock(InterruptObject^.Lock, PreviousLevel);
end;

function Acknowledge(InterruptObject: PInterruptObject): LongInt;
var
  Source: PInterruptSource;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(InterruptObject^.Lock);
  Source := InterruptObject^.Source;
  if InterruptObject^.Disconnected then
    Result := ErrorNoDevice
  else if not Source^.LevelTriggered then
    Result := ErrorInvalidArgument
  else
  begin
    InterruptObject^.MaskedSince := 0;
    Result := ErrorNone;
  end;
  ReleaseSpinLock(InterruptObject^.Lock, PreviousLevel);
  if Result <> ErrorNone then
    Exit;
  if Assigned(InterruptObject^.Notify) then
    InterruptObject^.Notify(InterruptObject^.Owner, InterruptObject^.Resource, False, 0);
  Source^.Operations^.Unmask(Source^.Context);
  { Still asserting: the cause was not cleared (or came again). }
  if Source^.Operations^.IsAsserting(Source^.Context) then
    InterruptSourceFired(Source);
end;

function ControlInterruptObject(InterruptObject: PInterruptObject; ProcessId: QWord; Code: QWord;
  Data: Pointer; DataBytes: QWord): Int64;
var
  State: TAbiInterruptState;
  Error: LongInt;
begin
  if InterruptObject^.BoundProcessId <> ProcessId then
    Exit(-Int64(ErrorAccessDenied));
  case Code of
    ControlInterruptTake:
      begin
        if DataBytes < SizeOf(State) then
          Exit(-Int64(ErrorInvalidArgument));
        FillMemory(@State, SizeOf(State), 0);
        State.Size := SizeOf(State);
        Error := TakeCount(InterruptObject, State.Count);
        if Error <> ErrorNone then
          Exit(-Int64(Error));
        CopyMemory(Data, @State, SizeOf(State));
        Result := 0;
      end;
    ControlInterruptAcknowledge:
      Result := -Int64(Acknowledge(InterruptObject));
  else
    Result := -Int64(ErrorUnsupported);
  end;
end;

end.
