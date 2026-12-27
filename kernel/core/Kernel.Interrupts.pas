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
  Architecture independent interrupt dispatching.

  The architecture entry code calls DispatchInterrupt for every interrupt
  and exception. Processor exceptions are passed to the architecture's
  exception handler. Everything else is a hardware or software interrupt,
  which is handled like this:

    1. Raise the priority level to the interrupt's level, which holds off
       this interrupt and everything below it.
    2. Acknowledge the interrupt controller right away; the raised level
       already prevents re-entry.
    3. Re-enable interrupts so higher priority interrupts can nest.
    4. Run the registered handler.
    5. Disable interrupts and return to the previous level.

  A handler may switch threads (the dispatch interrupt does exactly that).
  The interrupted thread then finishes steps 5 and the interrupt return
  only once it is scheduled again, which is correct because each thread
  keeps its own interrupt frame on its own stack.
}
unit Kernel.Interrupts;

{$mode objfpc}

interface

uses
  Kernel.Arch.TrapFrame;

type
  TInterruptHandler = procedure(Frame: PTrapFrame; Context: Pointer);
  { Runs as an interrupt is about to return to user mode, with interrupts
    disabled at PassiveLevel. It may end the current thread. }
  TUserModeReturnHook = procedure(Frame: PTrapFrame);

procedure SetUserModeReturnHook(Hook: TUserModeReturnHook);

{ Installs Handler for Vector. Returns False if the vector already has one. }
function RegisterInterruptHandler(Vector: Byte; Handler: TInterruptHandler;
  Context: Pointer): Boolean;

procedure UnregisterInterruptHandler(Vector: Byte);
{ Returns once no processor runs Vector's handler any more (Linux's
  synchronize_irq): after a driver turned its device's interrupt off and
  took its handler away, the handler that may still have been running
  elsewhere has finished. Passive level; never from the handler. }
procedure WaitForInterruptHandler(Vector: Byte);
{ True if Vector's handler is Handler with Context. }
function InterruptHandlerIs(Vector: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
{ Vectors whose handler was registered for Owner (the resource ledger:
  Kernel.LedgerOwners), and the first. }
function CountInterruptVectorsOf(Owner: LongWord; out FirstVector: LongInt): LongInt;
{ A vector serving several owners (a shared line's dispatcher) is the
  kernel's: the line's sharers are counted by their routing code. }
procedure SetInterruptVectorOwner(Vector: Byte; Owner: LongWord);

{ Called by the architecture specific entry code. }
procedure DispatchInterrupt(Frame: PTrapFrame);

function InterruptCountForVector(Vector: Byte): QWord;
{ The interrupts so far of the vectors registered for Owner (a device
  node's ledger owner; Io.DeviceCounters). }
function InterruptCountOfOwner(Owner: LongWord): QWord;

{ Raises again the interrupts this processor held (an interrupt that came
  in at or below its level: ArchPriorityRegisterMayBeStale) whose level is
  above Level, the processor's new one. Called as the level is lowered. }
procedure RaiseHeldInterrupts(Level: Byte);
{ Says once in the log that interrupts were held, if any were. At
  PassiveLevel. }
procedure ReportHeldInterrupts;
{ Leaves Count held interrupts out of that report (a test's own). }
procedure DiscountHeldInterrupts(Count: Int64);
{ How many interrupts were held so far (less those discounted). }
function HeldInterruptCount: Int64;

implementation

uses
  Runtime.Atomic,
  Hal.InterruptVectors,
  Hal.Platform,
  Kernel.Arch.Cpu,
  Kernel.Arch.PriorityLevel,
  Kernel.Arch.Exceptions,
  Kernel.Arch.UserMode,
  Kernel.PriorityLevel,
  Kernel.Panic,
  Kernel.ProcessorTime,
  Kernel.Processors,
  Kernel.LedgerOwners,
  Kernel.Arch.ProcessorBlock,
  Kernel.Threads,
  Debug.Output;

type
  TInterruptRegistration = record
    Handler: TInterruptHandler;
    Context: Pointer;
    Count: Int64;
    { The resource ledger's owner of the connection (Kernel.LedgerOwners). }
    Owner: LongWord;
  end;

var
  Registrations: array[0..255] of TInterruptRegistration;
  { Handlers of each vector running now, on any processor. }
  Running: array[0..255] of Int64;
  UserModeReturnHook: TUserModeReturnHook = nil;

procedure SetUserModeReturnHook(Hook: TUserModeReturnHook);
begin
  UserModeReturnHook := Hook;
end;

function RegisterInterruptHandler(Vector: Byte; Handler: TInterruptHandler;
  Context: Pointer): Boolean;
var
  WereEnabled: Boolean;
  Owner: LongWord;
begin
  Owner := CurrentLedgerOwner;
  WereEnabled := SaveAndDisableInterrupts;
  Result := Registrations[Vector].Handler = nil;
  if Result then
  begin
    Registrations[Vector].Owner := Owner;
    Registrations[Vector].Context := Context;
    Registrations[Vector].Handler := Handler;
  end;
  RestoreInterrupts(WereEnabled);
end;

procedure UnregisterInterruptHandler(Vector: Byte);
var
  WereEnabled: Boolean;
begin
  WereEnabled := SaveAndDisableInterrupts;
  Registrations[Vector].Handler := nil;
  Registrations[Vector].Context := nil;
  Registrations[Vector].Owner := 0;
  RestoreInterrupts(WereEnabled);
end;

procedure WaitForInterruptHandler(Vector: Byte);
begin
  while Running[Vector] <> 0 do
    CpuRelax;
end;

function InterruptHandlerIs(Vector: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
begin
  Result := (Registrations[Vector].Handler = Handler) and (Registrations[Vector].Context = Context);
end;

function CountInterruptVectorsOf(Owner: LongWord; out FirstVector: LongInt): LongInt;
var
  Vector: Integer;
begin
  Result := 0;
  FirstVector := -1;
  for Vector := 0 to 255 do
    if Assigned(Registrations[Vector].Handler) and (Registrations[Vector].Owner = Owner) then
    begin
      if Result = 0 then
        FirstVector := Vector;
      Inc(Result);
    end;
end;

procedure SetInterruptVectorOwner(Vector: Byte; Owner: LongWord);
begin
  Registrations[Vector].Owner := Owner;
end;

function InterruptCountForVector(Vector: Byte): QWord;
begin
  Result := QWord(Registrations[Vector].Count);
end;

function InterruptCountOfOwner(Owner: LongWord): QWord;
var
  Vector: Integer;
begin
  Result := 0;
  if Owner = 0 then
    Exit;
  for Vector := 0 to 255 do
    if Assigned(Registrations[Vector].Handler) and (Registrations[Vector].Owner = Owner) then
      Inc(Result, QWord(Registrations[Vector].Count));
end;

var
  HeldInterruptTotal: Int64 = 0;
  HeldInterruptsReported: PtrUInt = 0;

procedure HoldInterrupt(Vector: Byte);
var
  Processor: PProcessor;
begin
  Processor := CurrentProcessor;
  Processor^.HeldInterrupts[Vector shr 6] :=
    Processor^.HeldInterrupts[Vector shr 6] or (QWord(1) shl (Vector and 63));
  AtomicIncrement(HeldInterruptTotal);
end;

function AnyHeld(Processor: PProcessor): Boolean;
begin
  Result := (Processor^.HeldInterrupts[0] or Processor^.HeldInterrupts[1] or
    Processor^.HeldInterrupts[2] or Processor^.HeldInterrupts[3]) <> 0;
end;

procedure RaiseHeldInterrupts(Level: Byte);
var
  WereEnabled: Boolean;
  Processor: PProcessor;
  Word, Bit: Integer;
  Vector: Byte;
begin
  if not ArchPriorityRegisterMayBeStale or not ProcessorBlocksAreReady then
    Exit;
  if not AnyHeld(CurrentProcessor) then
    Exit;
  WereEnabled := SaveAndDisableInterrupts;
  Processor := CurrentProcessor;
  for Word := 0 to 3 do
    for Bit := 0 to 63 do
      if (Processor^.HeldInterrupts[Word] and (QWord(1) shl Bit)) <> 0 then
      begin
        Vector := Byte(Word * 64 + Bit);
        if ArchPriorityLevelOfVector(Vector) > Level then
        begin
          Processor^.HeldInterrupts[Word] :=
            Processor^.HeldInterrupts[Word] and not (QWord(1) shl Bit);
          HalRaiseInterruptAgain(Vector);
        end;
      end;
  RestoreInterrupts(WereEnabled);
end;

procedure DiscountHeldInterrupts(Count: Int64);
begin
  AtomicFetchAndAdd(HeldInterruptTotal, -Count);
end;

function HeldInterruptCount: Int64;
begin
  { An aligned 64-bit read is whole on both architectures. }
  Result := PInt64(@HeldInterruptTotal)^;
end;

procedure ReportHeldInterrupts;
var
  Total: Int64;
begin
  Total := HeldInterruptCount;
  if (Total <= 0) or (HeldInterruptsReported <> 0) then
    Exit;
  if AtomicCompareExchange(HeldInterruptsReported, 1, 0) <> 0 then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('interrupts');
  DebugWriteDecimal(Total);
  DebugWriteLine(' came in below the priority level (the hypervisor brought back an old CR8) and were held for when it dropped');
  DebugEndMessage;
end;

procedure ReportUnexpectedInterrupt(Vector: Byte);
begin
  DebugBeginMessage;
  DebugWriteTag('interrupt');
  DebugWrite('No handler for vector 0x');
  DebugWriteHex(Vector, 2);
  DebugWriteLine(', ignoring');
  DebugEndMessage;
end;

const
  { How much of the dead stack below an interrupt's dispatch is cleared
    after its handler (with the deferred calls and timer routines it
    ran): the depth they use, with room. }
  HandlerStackEraseBytes = 8192;

{ What the handler left below the stack pointer (its frames, a driver's
  routine addresses and data pointers in them) is cleared, interrupts
  off: frames built over it later (the switch the dispatch may make
  now, a wait the interrupted thread enters) would hold those values in
  slots they never write, and the module unloader's stack scan would
  read them as references into the driver's module. }
procedure EraseHandlerStack;
var
  Thread: PThreadControlBlock;
begin
  Thread := PThreadControlBlock(ArchCurrentThreadBlock);
  if (Thread <> nil) and (Thread^.StackBase <> 0) then
    EraseDeadStack(Thread^.StackBase, Thread^.StackTop, HandlerStackEraseBytes);
end;

procedure DispatchHardwareInterrupt(Frame: PTrapFrame; Vector: Byte);
var
  PreviousLevel: TPriorityLevel;
  InterruptLevel: TPriorityLevel;
  Handler: TInterruptHandler;
begin
  { Spurious interrupts must not be acknowledged. }
  if IsSpuriousInterruptVector(Vector) then
    Exit;

  InterruptLevel := ArchPriorityLevelOfVector(Vector);
  PreviousLevel := ArchGetPriorityLevel;
  if InterruptLevel <= PreviousLevel then
  begin
    { A per-architecture constant: compiled in or out, not tested. }
    {$if not ArchPriorityRegisterMayBeStale}
    KernelPanicWithCode(PanicInvalidPriorityLevel,
      'interrupt delivered at or below the current priority level',
      Vector, PreviousLevel, 0, 0);
    {$endif}
    { The masking register was behind the level: held for later, and the
      register set to the level again. }
    HoldInterrupt(Vector);
    ArchSetPriorityLevel(PreviousLevel);
    HalEndOfInterrupt;
    Exit;
  end;

  ArchSetPriorityLevel(InterruptLevel);
  HalEndOfInterrupt;
  AtomicIncrement(Registrations[Vector].Count);

  { Counted from before the handler is read, so a driver taking it away
    can wait for this one (WaitForInterruptHandler). }
  AtomicIncrement(Running[Vector]);
  EnableInterrupts;

  Handler := Registrations[Vector].Handler;
  if Handler <> nil then
    Handler(Frame, Registrations[Vector].Context)
  else
    ReportUnexpectedInterrupt(Vector);

  DisableInterrupts;
  EraseHandlerStack;
  AtomicDecrement(Running[Vector]);
  RaiseHeldInterrupts(PreviousLevel);
  ArchSetPriorityLevel(PreviousLevel);
end;

procedure DispatchInterrupt(Frame: PTrapFrame);
var
  Vector: Byte;
  FromUserMode: Boolean;
begin
  { Timed while the tick is deferred (Kernel.ProcessorTime). }
  FromUserMode := ArchFrameIsFromUserMode(Frame);
  if FromUserMode then
    NoteKernelEntryFromUser;
  Vector := TrapFrameVector(Frame);
  if IsProcessorException(Vector) then
    HandleProcessorException(Frame)
  else
    DispatchHardwareInterrupt(Frame, Vector);

  if ArchFrameIsFromUserMode(Frame) and Assigned(UserModeReturnHook) then
    UserModeReturnHook(Frame);
  if ArchFrameIsFromUserMode(Frame) then
    NoteReturnToUser;
end;

end.
