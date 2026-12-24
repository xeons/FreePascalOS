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
  Connecting device interrupts to handlers.

  At startup the I/O APICs listed in the ACPI MADT are set up with every
  input masked (without a MADT, the standard single I/O APIC at
  0xFEC00000 is assumed). A driver then asks for its interrupt; it gets
  one of the device vectors (0x30-0x3F) and its handler runs there, at
  device level.

  Interrupts are spread over the processors: each connection goes to the
  next processor in turn, leaving out the boot processor (which also
  keeps time) when there are others. Drivers connect after the other
  processors were started, so they are all there to choose from.

  Global system interrupts (ConnectGlobalInterrupt), as PCI interrupt
  lines arrive on, can be shared: the vector's handler then calls every
  handler connected to the line.

  A PCI device can instead signal its interrupt by writing a message (a
  value to an address) that the processor's local APIC receives
  directly, with no I/O APIC in between. ConnectMessageInterrupt gives
  the address and value to program into the device
  (Io.PciMessageInterrupts).
}
unit Io.InterruptRouting;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Kernel.Interrupts;

type
  { Who connects an interrupt, for the Device Manager's interrupt
    sources (HardwareDataInterruptSource): a PCI function, a platform
    device, or a name (a constant string, kept). }
  TInterruptOwner = record
    { InterruptOwner*. }
    Kind: LongWord;
    Segment: LongWord;
    Id: LongWord;
    Name: PChar;
  end;

  { What a device writes, and where, to raise its interrupt. }
  TInterruptMessage = record
    Address: QWord;
    Data: LongWord;
  end;

  { A connected global system interrupt, for the log. }
  TGlobalInterruptState = record
    Gsi: LongWord;
    Vector: Byte;
    TargetProcessor: LongWord;
    LevelTriggered: Boolean;
    ActiveLow: Boolean;
    { How often its vector ran (whichever handler claimed it). }
    Fires: QWord;
    { Its I/O APIC redirection entry as it read (x86-64). }
    HasEntry: Boolean;
    EntryLow: LongWord;
    EntryHigh: LongWord;
  end;

procedure InitializeInterruptRouting;
function InterruptRoutingIsAvailable: Boolean;

{ Connects ISA IRQ Irq (0-15) to Handler. Returns False if no vector is
  free or the IRQ cannot be routed. }
function ConnectIsaInterrupt(Irq: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
{ ConnectIsaInterrupt on a line of its own kind (triggered and
  polarized as the MADT routes the IRQ), so its driver can disconnect it
  (DisconnectIsaLineInterrupt) and connect it again after a stop
  (docs/architecture/stop-and-start.md): the PS/2 ports'. }
function ConnectIsaLineInterrupt(Irq: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
function DisconnectIsaLineInterrupt(Irq: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;

{ Connects global system interrupt Gsi (an I/O APIC input) to Handler,
  triggered and polarized as given. A line may be shared: several
  handlers on one interrupt are all called each time it fires (each
  must check whether its device raised it). False if no vector is free,
  the interrupt cannot be routed, or a sharer wants it triggered
  differently. }
function ConnectGlobalInterrupt(Gsi: LongWord; LevelTriggered, ActiveLow: Boolean; Handler: TInterruptHandler;
  Context: Pointer): Boolean;
{ ConnectGlobalInterrupt, saying who connects it. }
function ConnectOwnedGlobalInterrupt(Gsi: LongWord; LevelTriggered, ActiveLow: Boolean; Handler: TInterruptHandler;
  Context: Pointer; constref Owner: TInterruptOwner): Boolean;
{ ConnectOwnedGlobalInterrupt for a line one handler has to itself and
  may mask while a thread serves its device (Linux's IRQF_ONESHOT
  without IRQF_SHARED: an I2C HID device's level line, quieted only by
  an I2C read). False if another handler is on the line, if the line
  cannot be masked here (GlobalInterruptLinesCanBeMasked), or as
  ConnectGlobalInterrupt; while it is connected no other handler is
  let on. Connected again after a disconnect, the line is unmasked. }
function ConnectExclusiveGlobalInterrupt(Gsi: LongWord; LevelTriggered, ActiveLow: Boolean;
  Handler: TInterruptHandler; Context: Pointer; constref Owner: TInterruptOwner): Boolean;
{ Masks or unmasks an exclusive line (ConnectExclusiveGlobalInterrupt)
  at the interrupt controller; from its handler too. False for any other
  line. }
function SetExclusiveGlobalInterruptMasked(Gsi: LongWord; Masked: Boolean): Boolean;
function GlobalInterruptLinesCanBeMasked: Boolean;
{ The owner of a PCI function's interrupt (Id: bus, device, function as
  a requester id), of platform device Index's, of a named one. }
function PciInterruptOwner(Segment: Word; RequesterId: LongWord): TInterruptOwner;
function PlatformInterruptOwner(Index: Integer): TInterruptOwner;
function NamedInterruptOwner(Name: PChar): TInterruptOwner;
{ Interrupt source Index (from 0): the device vectors in use, then the
  clock's and the processors' messages. False past the last. }
function DescribeInterruptSource(Index: Integer; out Item: TAbiInterruptSource): Boolean;
{ The global system interrupt ISA IRQ Irq arrives on. }
function GlobalInterruptOfIsaIrq(Irq: Byte): LongWord;

{ Writes every shared line: its vector, handlers and how often it fired
  (the kernel debug shell's "interrupts"). }
procedure WriteSharedLineSummary;
{ Handlers on shared lines connected for Owner (the resource ledger,
  Kernel.LedgerOwners), and the first one's line. }
function CountSharedLineHandlersOf(Owner: LongWord; out FirstGsi: LongInt): LongInt;
{ Gsi's connection and its entry as the interrupt controller has it now;
  False if nothing connected it. Not inside a log message (it reads the
  controller). }
function GetGlobalInterruptState(Gsi: LongWord; out State: TGlobalInterruptState): Boolean;
{ " GSI 6 vector 0x37 processor 8 edge active high, fired 0 times,
  entry 0x08000037 (unmasked, idle)" into a message begun by the caller. }
procedure WriteGlobalInterruptState(constref State: TGlobalInterruptState);

{ Connects a message signalled interrupt of the device with PCI
  requester id RequesterId (bus, device, function: what a GICv3 ITS
  tells devices apart by) to Handler. Returns False if no vector is
  free. }
function ConnectMessageInterrupt(RequesterId: LongWord; Handler: TInterruptHandler; Context: Pointer;
  out Message: TInterruptMessage): Boolean;
{ ConnectMessageInterrupt, saying who connects it. }
function ConnectOwnedMessageInterrupt(RequesterId: LongWord; Handler: TInterruptHandler; Context: Pointer;
  constref Owner: TInterruptOwner; out Message: TInterruptMessage): Boolean;

{ A driver's stop (docs/architecture/stop-and-start.md): Handler with
  Context no longer runs for the shared line Gsi once this returns (a
  dispatch on another processor is waited for); the place is the
  kernel's, taken again by the next driver connecting it. False if it
  was not connected. }
function DisconnectGlobalInterrupt(Gsi: LongWord; Handler: TInterruptHandler; Context: Pointer): Boolean;
{ The same for the message interrupts of the device with RequesterId
  (every vector connected with Handler and Context): each vector is
  parked, ignored until the device's next driver connects again and
  gets it back with the message it had (the device vectors are few). }
function DisconnectMessageInterrupt(RequesterId: LongWord; Handler: TInterruptHandler; Context: Pointer): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.ProcessorIsolation,
  Runtime.Atomic,
  Kernel.Arch.TrapFrame,
  Hal.InterruptVectors,
  Hal.InterruptController,
  Firmware.Madt,
  Kernel.Processors,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.LedgerOwners,
  Io.LineInterruptStorms,
  Debug.Output;

var
  Available: Boolean = False;
  { Connections may come from several drivers' threads at once: the
    vector count, the round robin target, the shared lines and the
    handler registrations they make are changed under it. }
  RoutingLock: TSpinLock;
  { The processor the last interrupt was given to. }
  LastTargetIndex: LongWord = 0;
  NextVector: Integer = DeviceInterruptVectorFirst;

type
  { What each device vector was connected for (under RoutingLock). }
  TVectorSource = record
    Kind: LongWord;
    Number: LongWord;
    TargetProcessor: LongWord;
    Flags: LongWord;
    OwnerCount: Integer;
    Owners: array[0..InterruptSourceOwners - 1] of TInterruptOwner;
    { A message vector its driver disconnected, kept for the requester
      (DisconnectMessageInterrupt) with the message it had. }
    Parked: Boolean;
    Message: TInterruptMessage;
  end;

var
  VectorSources: array[0..DeviceInterruptVectorCount - 1] of TVectorSource;

const
  NoOwner: TInterruptOwner = (Kind: InterruptOwnerUnknown; Segment: 0; Id: 0; Name: nil);

{ Notes what Vector (just connected) is for. Caller holds RoutingLock. }
procedure NoteVectorSource(Vector: Byte; Kind, Number, TargetProcessor, Flags: LongWord);
var
  Slot: Integer;
begin
  Slot := Integer(Vector) - DeviceInterruptVectorFirst;
  if (Slot < 0) or (Slot >= DeviceInterruptVectorCount) then
    Exit;
  VectorSources[Slot].Kind := Kind;
  VectorSources[Slot].Number := Number;
  VectorSources[Slot].TargetProcessor := TargetProcessor;
  VectorSources[Slot].Flags := Flags;
  VectorSources[Slot].OwnerCount := 0;
end;

{ Adds Owner to Vector's owners. Caller holds RoutingLock. }
procedure NoteVectorOwner(Vector: Byte; constref Owner: TInterruptOwner);
var
  Slot: Integer;
  Index: Integer;
begin
  Slot := Integer(Vector) - DeviceInterruptVectorFirst;
  if (Slot < 0) or (Slot >= DeviceInterruptVectorCount) or
     (VectorSources[Slot].OwnerCount >= InterruptSourceOwners) then
    Exit;
  { A driver connecting again (after a stop) is the same owner. }
  for Index := 0 to VectorSources[Slot].OwnerCount - 1 do
    if (VectorSources[Slot].Owners[Index].Kind = Owner.Kind) and
       (VectorSources[Slot].Owners[Index].Segment = Owner.Segment) and
       (VectorSources[Slot].Owners[Index].Id = Owner.Id) and
       (VectorSources[Slot].Owners[Index].Name = Owner.Name) then
      Exit;
  VectorSources[Slot].Owners[VectorSources[Slot].OwnerCount] := Owner;
  Inc(VectorSources[Slot].OwnerCount);
end;

function LineFlags(LevelTriggered, ActiveLow: Boolean): LongWord;
begin
  Result := 0;
  if LevelTriggered then
    Result := Result or InterruptLevelTriggered;
  if ActiveLow then
    Result := Result or InterruptActiveLow;
end;

function PciInterruptOwner(Segment: Word; RequesterId: LongWord): TInterruptOwner;
begin
  Result := NoOwner;
  Result.Kind := InterruptOwnerPci;
  Result.Segment := Segment;
  Result.Id := RequesterId;
end;

function PlatformInterruptOwner(Index: Integer): TInterruptOwner;
begin
  Result := NoOwner;
  Result.Kind := InterruptOwnerPlatform;
  Result.Id := LongWord(Index);
end;

function NamedInterruptOwner(Name: PChar): TInterruptOwner;
begin
  Result := NoOwner;
  Result.Kind := InterruptOwnerNamed;
  Result.Name := Name;
end;

procedure InitializeInterruptRouting;
begin
  InitializeSpinLock(RoutingLock);
  Available := InitializeDeviceInterruptRouting(ParseMadt);
  WriteDeviceInterruptRouting;
end;

function InterruptRoutingIsAvailable: Boolean;
begin
  Result := Available;
end;

{ The next processor to take a device interrupt. }
function ChooseTargetProcessor: PProcessor;
var
  Steps: LongWord;
begin
  if OnlineProcessorCount <= 1 then
    Exit(CurrentProcessor);
  Steps := 0;
  repeat
    LastTargetIndex := (LastTargetIndex + 1) mod ProcessorTotal;
    Result := ProcessorByIndex(LastTargetIndex);
    Inc(Steps);
  { Not the boot processor while there are others, nor an isolated one
    (Kernel.ProcessorIsolation). }
  until ((LastTargetIndex <> 0) and Result^.IsOnline and not Result^.SchedulingOffline and
         not ProcessorIsIsolated(LastTargetIndex)) or
    (Steps > ProcessorTotal);
  if not Result^.IsOnline or ProcessorIsIsolated(Result^.Index) then
    Result := ProcessorByIndex(0);
end;

procedure ReportConnection(Source: PChar; Number: LongInt; Vector: Byte; Target: PProcessor);
begin
  DebugBeginMessage;
  DebugWriteTag('interrupts');
  DebugWrite(Source);
  if Number >= 0 then
  begin
    DebugWrite(' ');
    DebugWriteDecimal(Number);
  end;
  DebugWrite(' on vector 0x');
  DebugWriteHex(Vector, 2);
  DebugWrite(', processor ');
  DebugWriteDecimal(Target^.Index);
  DebugWriteLine('');
  DebugEndMessage;
end;

function AllocateVector(Handler: TInterruptHandler; Context: Pointer; out Vector: Byte): Boolean;
begin
  Vector := 0;
  if NextVector >= DeviceInterruptVectorFirst + DeviceInterruptVectorCount then
    Exit(False);
  Vector := Byte(NextVector);
  if not RegisterInterruptHandler(Vector, Handler, Context) then
    Exit(False);
  Inc(NextVector);
  Result := True;
end;

{ Gives back the vector just allocated. }
procedure ReleaseLastVector(Vector: Byte);
begin
  UnregisterInterruptHandler(Vector);
  Dec(NextVector);
end;

function ConnectIsaInterruptLocked(Irq: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
var
  Routing: TIsaInterruptRouting;
  Vector: Byte;
  Target: PProcessor;
begin
  if not Available or not AllocateVector(Handler, Context, Vector) then
    Exit(False);
  Routing := RoutingOfIsaInterrupt(Irq);
  Target := ChooseTargetProcessor;
  if not RouteDeviceInterrupt(Routing.GlobalInterrupt, Vector, Target^.ApicId,
    Routing.ActiveLow, Routing.LevelTriggered) then
  begin
    ReleaseLastVector(Vector);
    Exit(False);
  end;
  NoteVectorSource(Vector, InterruptSourceIsaIrq, Irq, Target^.Index,
    LineFlags(Routing.LevelTriggered, Routing.ActiveLow) or InterruptIsaIrq);
  ReportConnection('IRQ', Irq, Vector, Target);
  Result := True;
end;

function ConnectIsaInterrupt(Irq: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RoutingLock);
  Result := ConnectIsaInterruptLocked(Irq, Handler, Context);
  ReleaseSpinLock(RoutingLock, PreviousLevel);
end;

const
  MaximumSharedLines = 16;
  MaximumSharers = 8;

type
  PSharedLine = ^TSharedLine;
  TSharedLine = record
    Gsi: LongWord;
    Vector: Byte;
    LevelTriggered: Boolean;
    ActiveLow: Boolean;
    TargetProcessor: LongWord;
    Count: Integer;
    Handlers: array[0..MaximumSharers - 1] of TInterruptHandler;
    Contexts: array[0..MaximumSharers - 1] of Pointer;
    { The resource ledger's owner of each handler (Kernel.LedgerOwners). }
    LedgerOwners: array[0..MaximumSharers - 1] of LongWord;
    StormWatch: TLineStormWatch;
    { One handler has it to itself and masks it while its device is
      served (ConnectExclusiveGlobalInterrupt). }
    Exclusive: Boolean;
    { Its exclusive handler left: masked until a handler comes. }
    LeftMasked: Boolean;
  end;

var
  SharedLines: array[0..MaximumSharedLines - 1] of TSharedLine;
  SharedLineCount: Integer;

{ The vector's handler for a line: every handler on it. }
{ A sharer's place its driver gave up (DisconnectGlobalInterrupt):
  kept, doing nothing, until another handler takes it. }
procedure IgnoreLeftLine(Frame: PTrapFrame; Context: Pointer);
begin
end;

procedure DispatchSharedLine(Frame: PTrapFrame; Context: Pointer);
var
  Line: PSharedLine;
  Index: Integer;
begin
  Line := PSharedLine(Context);
  NoteLineInterrupt(Line^.StormWatch, Line^.Gsi, Line^.Vector);
  for Index := 0 to Line^.Count - 1 do
    Line^.Handlers[Index](Frame, Line^.Contexts[Index]);
end;

function GlobalInterruptOfIsaIrq(Irq: Byte): LongWord;
begin
  Result := RoutingOfIsaInterrupt(Irq).GlobalInterrupt;
end;

{ Handlers on Line other than the places stopped drivers left. }
function ActiveSharers(Line: PSharedLine): Integer;
var
  Sharer: Integer;
begin
  Result := 0;
  for Sharer := 0 to Line^.Count - 1 do
    if Line^.Handlers[Sharer] <> @IgnoreLeftLine then
      Inc(Result);
end;

function ConnectGlobalInterruptLocked(Gsi: LongWord; LevelTriggered, ActiveLow: Boolean;
  Handler: TInterruptHandler; Context: Pointer; constref Owner: TInterruptOwner; Exclusive: Boolean): Boolean;
var
  Index: Integer;
  Sharer: Integer;
  Line: PSharedLine;
  Vector: Byte;
  Target: PProcessor;
begin
  Result := False;
  if not Available then
    Exit;
  for Index := 0 to SharedLineCount - 1 do
    if SharedLines[Index].Gsi = Gsi then
    begin
      Line := @SharedLines[Index];
      if (Line^.LevelTriggered <> LevelTriggered) or (Line^.ActiveLow <> ActiveLow) then
        Exit;
      { An exclusive line takes no sharer, and is taken only alone. }
      if (Line^.Exclusive or Exclusive) and (ActiveSharers(Line) > 0) then
        Exit;
      { A place a stopped driver left: the dispatcher calls it already,
        so the context goes first, then the handler. }
      Result := False;
      for Sharer := 0 to Line^.Count - 1 do
        if Line^.Handlers[Sharer] = @IgnoreLeftLine then
        begin
          Line^.LedgerOwners[Sharer] := CurrentLedgerOwner;
          Line^.Contexts[Sharer] := Context;
          FullMemoryBarrier;
          Line^.Handlers[Sharer] := Handler;
          Result := True;
          Break;
        end;
      if not Result then
      begin
        if Line^.Count = MaximumSharers then
          Exit;
        { The handler before the count, so the dispatcher never calls an
          empty slot. }
        Line^.Handlers[Line^.Count] := Handler;
        Line^.Contexts[Line^.Count] := Context;
        Line^.LedgerOwners[Line^.Count] := CurrentLedgerOwner;
        FullMemoryBarrier;
        Inc(Line^.Count);
        Result := True;
      end;
      NoteVectorOwner(Line^.Vector, Owner);
      Line^.Exclusive := Exclusive;
      { Masked when an exclusive handler left: unmasked now a handler
        is on it again. }
      if Line^.LeftMasked then
      begin
        Line^.LeftMasked := False;
        SetDeviceInterruptMasked(Gsi, False);
      end;
      Exit;
    end;
  if SharedLineCount = MaximumSharedLines then
    Exit;
  Line := @SharedLines[SharedLineCount];
  Line^.Gsi := Gsi;
  Line^.LevelTriggered := LevelTriggered;
  Line^.ActiveLow := ActiveLow;
  Line^.Handlers[0] := Handler;
  Line^.Contexts[0] := Context;
  Line^.LedgerOwners[0] := CurrentLedgerOwner;
  Line^.Count := 1;
  Line^.Exclusive := Exclusive;
  Line^.LeftMasked := False;
  if not AllocateVector(@DispatchSharedLine, Line, Vector) then
    Exit;
  { The line's vector is the kernel's; each handler on it its owner's. }
  SetInterruptVectorOwner(Vector, 0);
  Line^.Vector := Vector;
  Target := ChooseTargetProcessor;
  Line^.TargetProcessor := Target^.Index;
  if not RouteDeviceInterrupt(Gsi, Vector, Target^.ApicId, ActiveLow, LevelTriggered) then
  begin
    ReleaseLastVector(Vector);
    Exit;
  end;
  Inc(SharedLineCount);
  NoteVectorSource(Vector, InterruptSourceGlobal, Gsi, Target^.Index, LineFlags(LevelTriggered, ActiveLow));
  NoteVectorOwner(Vector, Owner);
  ReportConnection('GSI', Gsi, Vector, Target);
  Result := True;
end;

function ConnectOwnedGlobalInterrupt(Gsi: LongWord; LevelTriggered, ActiveLow: Boolean; Handler: TInterruptHandler;
  Context: Pointer; constref Owner: TInterruptOwner): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RoutingLock);
  Result := ConnectGlobalInterruptLocked(Gsi, LevelTriggered, ActiveLow, Handler, Context, Owner, False);
  ReleaseSpinLock(RoutingLock, PreviousLevel);
end;

function GlobalInterruptLinesCanBeMasked: Boolean;
begin
  Result := Available and DeviceInterruptsCanBeMasked;
end;

function ConnectExclusiveGlobalInterrupt(Gsi: LongWord; LevelTriggered, ActiveLow: Boolean;
  Handler: TInterruptHandler; Context: Pointer; constref Owner: TInterruptOwner): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  if not GlobalInterruptLinesCanBeMasked then
    Exit(False);
  PreviousLevel := AcquireSpinLock(RoutingLock);
  Result := ConnectGlobalInterruptLocked(Gsi, LevelTriggered, ActiveLow, Handler, Context, Owner, True);
  ReleaseSpinLock(RoutingLock, PreviousLevel);
end;

{ No lock (it runs in the line's handler): a connected line's entry
  stays where it is, and only its handler masks an exclusive one. }
function SetExclusiveGlobalInterruptMasked(Gsi: LongWord; Masked: Boolean): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to SharedLineCount - 1 do
    if SharedLines[Index].Gsi = Gsi then
    begin
      if SharedLines[Index].Exclusive then
        Result := SetDeviceInterruptMasked(Gsi, Masked);
      Exit;
    end;
end;

function ConnectGlobalInterrupt(Gsi: LongWord; LevelTriggered, ActiveLow: Boolean; Handler: TInterruptHandler;
  Context: Pointer): Boolean;
begin
  Result := ConnectOwnedGlobalInterrupt(Gsi, LevelTriggered, ActiveLow, Handler, Context, NoOwner);
end;

function ConnectIsaLineInterrupt(Irq: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
var
  Routing: TIsaInterruptRouting;
begin
  Routing := RoutingOfIsaInterrupt(Irq);
  Result := ConnectOwnedGlobalInterrupt(Routing.GlobalInterrupt, Routing.LevelTriggered, Routing.ActiveLow, Handler,
    Context, NoOwner);
end;

function DisconnectIsaLineInterrupt(Irq: Byte; Handler: TInterruptHandler; Context: Pointer): Boolean;
begin
  Result := DisconnectGlobalInterrupt(RoutingOfIsaInterrupt(Irq).GlobalInterrupt, Handler, Context);
end;

function DisconnectGlobalInterrupt(Gsi: LongWord; Handler: TInterruptHandler; Context: Pointer): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Sharer: Integer;
  Line: PSharedLine;
  Vector: LongInt;
begin
  Vector := -1;
  PreviousLevel := AcquireSpinLock(RoutingLock);
  for Index := 0 to SharedLineCount - 1 do
    if SharedLines[Index].Gsi = Gsi then
    begin
      Line := @SharedLines[Index];
      for Sharer := 0 to Line^.Count - 1 do
        if (Line^.Handlers[Sharer] = Handler) and (Line^.Contexts[Sharer] = Context) then
        begin
          { The handler first: a dispatch already past it may still
            read the context, which stays valid until the wait below. }
          Line^.Handlers[Sharer] := @IgnoreLeftLine;
          FullMemoryBarrier;
          Line^.LedgerOwners[Sharer] := LedgerOwnerKernel;
          Vector := Line^.Vector;
          { Nobody quiets the device now: an exclusive line is masked
            until its next handler connects (and unmasks it). }
          if Line^.Exclusive then
          begin
            SetDeviceInterruptMasked(Gsi, True);
            Line^.Exclusive := False;
            Line^.LeftMasked := True;
          end;
          Break;
        end;
      Break;
    end;
  ReleaseSpinLock(RoutingLock, PreviousLevel);
  Result := Vector >= 0;
  if Result then
    WaitForInterruptHandler(Byte(Vector));
end;

function CountSharedLineHandlersOf(Owner: LongWord; out FirstGsi: LongInt): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Sharer: Integer;
begin
  Result := 0;
  FirstGsi := -1;
  PreviousLevel := AcquireSpinLock(RoutingLock);
  for Index := 0 to SharedLineCount - 1 do
    for Sharer := 0 to SharedLines[Index].Count - 1 do
      if SharedLines[Index].LedgerOwners[Sharer] = Owner then
      begin
        if Result = 0 then
          FirstGsi := SharedLines[Index].Gsi;
        Inc(Result);
      end;
  ReleaseSpinLock(RoutingLock, PreviousLevel);
end;

procedure WriteSharedLineSummary;
var
  Index: Integer;
  Line: PSharedLine;
begin
  DebugBeginMessage;
  for Index := 0 to SharedLineCount - 1 do
  begin
    Line := @SharedLines[Index];
    DebugWrite('GSI ');
    DebugWriteDecimal(Line^.Gsi);
    DebugWrite(' on vector 0x');
    DebugWriteHex(Line^.Vector, 2);
    DebugWrite(': ');
    DebugWriteDecimal(Line^.Count);
    DebugWrite(' handlers, fired ');
    DebugWriteDecimal(Line^.StormWatch.Fires);
    DebugWriteLine(' times');
  end;
  DebugEndMessage;
end;

function GetGlobalInterruptState(Gsi: LongWord; out State: TGlobalInterruptState): Boolean;
var
  Index: Integer;
begin
  ZeroMemory(@State, SizeOf(State));
  State.Gsi := Gsi;
  Result := False;
  for Index := 0 to SharedLineCount - 1 do
    if SharedLines[Index].Gsi = Gsi then
    begin
      State.Vector := SharedLines[Index].Vector;
      State.TargetProcessor := SharedLines[Index].TargetProcessor;
      State.LevelTriggered := SharedLines[Index].LevelTriggered;
      State.ActiveLow := SharedLines[Index].ActiveLow;
      State.Fires := SharedLines[Index].StormWatch.Fires;
      Result := True;
      Break;
    end;
  if Result then
    State.HasEntry := ReadDeviceInterruptEntry(Gsi, State.EntryLow, State.EntryHigh);
end;

procedure WriteGlobalInterruptState(constref State: TGlobalInterruptState);
const
  EntryPending = $00001000;
  EntryActiveLow = $00002000;
  EntryRemoteIrr = $00004000;
  EntryLevel = $00008000;
  EntryMasked = $00010000;
begin
  DebugWrite(' GSI ');
  DebugWriteDecimal(State.Gsi);
  DebugWrite(' vector 0x');
  DebugWriteHex(State.Vector, 2);
  DebugWrite(' processor ');
  DebugWriteDecimal(State.TargetProcessor);
  if State.LevelTriggered then
    DebugWrite(' level')
  else
    DebugWrite(' edge');
  if State.ActiveLow then
    DebugWrite(' active low')
  else
    DebugWrite(' active high');
  DebugWrite(', fired ');
  DebugWriteDecimal(State.Fires);
  DebugWrite(' times');
  if not State.HasEntry then
    Exit;
  DebugWrite(', I/O APIC entry 0x');
  DebugWriteHex(State.EntryHigh, 8);
  DebugWriteHex(State.EntryLow, 8);
  DebugWrite(' (vector 0x');
  DebugWriteHex(State.EntryLow and $FF, 2);
  if (State.EntryLow and EntryLevel) <> 0 then
    DebugWrite(' level')
  else
    DebugWrite(' edge');
  if (State.EntryLow and EntryActiveLow) <> 0 then
    DebugWrite(' low')
  else
    DebugWrite(' high');
  if (State.EntryLow and EntryMasked) <> 0 then
    DebugWrite(' MASKED')
  else
    DebugWrite(' unmasked');
  if (State.EntryLow and EntryRemoteIrr) <> 0 then
    DebugWrite(' remote-IRR');
  if (State.EntryLow and EntryPending) <> 0 then
    DebugWrite(' send-pending');
  DebugWrite(' destination ');
  DebugWriteDecimal(State.EntryHigh shr 24);
  DebugWrite(')');
end;

{ The parked vector of RequesterId's, -1 if none. RoutingLock held. }
function ParkedVectorSlotOf(RequesterId: LongWord): Integer;
var
  Slot: Integer;
begin
  for Slot := 0 to DeviceInterruptVectorCount - 1 do
    if VectorSources[Slot].Parked and (VectorSources[Slot].Kind = InterruptSourceMessage) and
       (VectorSources[Slot].Number = RequesterId) then
      Exit(Slot);
  Result := -1;
end;

{ What a parked vector runs: its device was told not to raise it, so
  nothing (an interrupt already on its way finds no driver). }
procedure IgnoreParkedInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
end;

function ConnectMessageInterruptLocked(RequesterId: LongWord; Handler: TInterruptHandler; Context: Pointer;
  constref Owner: TInterruptOwner; out Message: TInterruptMessage): Boolean;
var
  Vector: Byte;
  Target: PProcessor;
  Slot: Integer;
begin
  Message.Address := 0;
  Message.Data := 0;
  Slot := ParkedVectorSlotOf(RequesterId);
  if Slot >= 0 then
  begin
    Vector := Byte(DeviceInterruptVectorFirst + Slot);
    UnregisterInterruptHandler(Vector);
    if not RegisterInterruptHandler(Vector, Handler, Context) then
      Exit(False);
    VectorSources[Slot].Parked := False;
    Message := VectorSources[Slot].Message;
    NoteVectorOwner(Vector, Owner);
    Exit(True);
  end;
  if not AllocateVector(Handler, Context, Vector) then
    Exit(False);
  Target := ChooseTargetProcessor;
  if not ComposeMessageInterrupt(RequesterId, Vector, Target^.ApicId, Message.Address, Message.Data) then
  begin
    ReleaseLastVector(Vector);
    Exit(False);
  end;
  NoteVectorSource(Vector, InterruptSourceMessage, RequesterId, Target^.Index, 0);
  NoteVectorOwner(Vector, Owner);
  Slot := Integer(Vector) - DeviceInterruptVectorFirst;
  if (Slot >= 0) and (Slot < DeviceInterruptVectorCount) then
  begin
    VectorSources[Slot].Parked := False;
    VectorSources[Slot].Message := Message;
  end;
  ReportConnection('Message interrupt', -1, Vector, Target);
  Result := True;
end;

function DisconnectMessageInterrupt(RequesterId: LongWord; Handler: TInterruptHandler; Context: Pointer): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: Integer;
  Found: Integer;
  Vector: Byte;
  Previous: LongWord;
begin
  Found := -1;
  PreviousLevel := AcquireSpinLock(RoutingLock);
  for Slot := 0 to DeviceInterruptVectorCount - 1 do
    if not VectorSources[Slot].Parked and (VectorSources[Slot].Kind = InterruptSourceMessage) and
       (VectorSources[Slot].Number = RequesterId) and
       InterruptHandlerIs(Byte(DeviceInterruptVectorFirst + Slot), Handler, Context) then
    begin
      Found := Slot;
      Break;
    end;
  if Found >= 0 then
  begin
    Vector := Byte(DeviceInterruptVectorFirst + Found);
    UnregisterInterruptHandler(Vector);
    { The parked vector is the kernel's, not the stopped driver's. }
    Previous := EnterLedgerOwner(LedgerOwnerKernel);
    RegisterInterruptHandler(Vector, @IgnoreParkedInterrupt, nil);
    LeaveLedgerOwner(Previous);
    VectorSources[Found].Parked := True;
  end;
  ReleaseSpinLock(RoutingLock, PreviousLevel);
  Result := Found >= 0;
  if Result then
    WaitForInterruptHandler(Byte(DeviceInterruptVectorFirst + Found));
end;

function ConnectOwnedMessageInterrupt(RequesterId: LongWord; Handler: TInterruptHandler; Context: Pointer;
  constref Owner: TInterruptOwner; out Message: TInterruptMessage): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RoutingLock);
  Result := ConnectMessageInterruptLocked(RequesterId, Handler, Context, Owner, Message);
  ReleaseSpinLock(RoutingLock, PreviousLevel);
end;

function ConnectMessageInterrupt(RequesterId: LongWord; Handler: TInterruptHandler; Context: Pointer;
  out Message: TInterruptMessage): Boolean;
begin
  Result := ConnectOwnedMessageInterrupt(RequesterId, Handler, Context, NoOwner, Message);
end;

procedure CopyOwner(constref Owner: TInterruptOwner; var Destination: TAbiInterruptOwner);
var
  Index: Integer;
begin
  Destination.Kind := Owner.Kind;
  Destination.Segment := Owner.Segment;
  Destination.Id := Owner.Id;
  if Owner.Name = nil then
    Exit;
  Index := 0;
  while (Owner.Name[Index] <> #0) and (Index < InterruptOwnerNameCapacity - 1) do
  begin
    Destination.Name[Index] := Owner.Name[Index];
    Inc(Index);
  end;
end;

procedure DescribeSystemVector(Vector: Byte; Name: PChar; out Item: TAbiInterruptSource);
begin
  Item.Vector := Vector;
  Item.Kind := InterruptSourceSystem;
  Item.OwnerCount := 1;
  CopyOwner(NamedInterruptOwner(Name), Item.Owners[0]);
  Item.Count := InterruptCountForVector(Vector);
end;

function DescribeInterruptSource(Index: Integer; out Item: TAbiInterruptSource): Boolean;
var
  PreviousLevel: TPriorityLevel;
  InUse: Integer;
  Source: TVectorSource;
  OwnerIndex: Integer;
begin
  ZeroMemory(@Item, SizeOf(Item));
  if Index < 0 then
    Exit(False);
  PreviousLevel := AcquireSpinLock(RoutingLock);
  InUse := NextVector - DeviceInterruptVectorFirst;
  if Index < InUse then
    Source := VectorSources[Index];
  ReleaseSpinLock(RoutingLock, PreviousLevel);
  Result := True;
  if Index < InUse then
  begin
    Item.Vector := LongWord(DeviceInterruptVectorFirst + Index);
    Item.Kind := Source.Kind;
    Item.Number := Source.Number;
    Item.TargetProcessor := Source.TargetProcessor;
    Item.Flags := Source.Flags;
    Item.OwnerCount := LongWord(Source.OwnerCount);
    for OwnerIndex := 0 to Source.OwnerCount - 1 do
      CopyOwner(Source.Owners[OwnerIndex], Item.Owners[OwnerIndex]);
    Item.Count := InterruptCountForVector(Byte(Item.Vector));
  end
  else if Index = InUse then
    DescribeSystemVector(ClockInterruptVector, 'clock', Item)
  else if Index = InUse + 1 then
    DescribeSystemVector(InterProcessorInterruptVector, 'processors', Item)
  else
    Result := False;
end;

end.
