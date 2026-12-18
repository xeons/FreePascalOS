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
  Game controllers for programs: /dev/gamepads (Abi.Gamepads.inc says
  what programs see).

  Unlike keyboards and pointers, which reach programs only through the
  display server (/dev/events, one reader, so the focused window alone
  gets the keys typed), game controllers are read by the games
  themselves, through their libraries (SDL, GLFW, RetroArch's joypad
  driver), as on other systems: /dev/gamepads may be opened by any
  program, any number of times, each open with events of its own.

  Drivers (Drivers.UsbGamepads, Drivers.VirtualGamepads) give each
  controller a slot (ConnectGamepad) with routines that pass rumble and
  lights on, and give its whole state after every report
  (UpdateGamepad). The state is compared with the last one: buttons,
  hats and the battery become events queued for every open; axes, touch
  points and motion only mark what changed, and a read gives their
  latest values (so a stream of stick motion cannot fill a queue).

  Everything is under one spin lock: drivers call in at dispatch level
  (from a report's deferred call), and the output routines are called
  with the lock held, so they must not wait - they queue what they send
  for a thread of their driver - and once DisconnectGamepad returns none
  runs or will run for that controller.
}
unit Io.Gamepads;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

type
  TGamepadRumbleRoutine = procedure(Context: Pointer; const Rumble: TAbiGamepadRumble);
  TGamepadLightsRoutine = procedure(Context: Pointer; const Lights: TAbiGamepadLights);

  TGamepadOutputRoutines = record
    { Either may be nil: the controller has no motors or no lights. }
    Rumble: TGamepadRumbleRoutine;
    Lights: TGamepadLightsRoutine;
  end;

{ Creates /dev/gamepads. }
procedure InitializeGamepads;
{ A controller arrived: its slot (Description's Slot, Generation,
  Connected and Player are filled in here), or -1 if every slot is taken. Up to
  dispatch level. }
function ConnectGamepad(const Description: TAbiGamepadDescription; const State: TAbiGamepadState;
  const Routines: TGamepadOutputRoutines; Context: Pointer): LongInt;
{ The controller in Slot reports State. Up to dispatch level. }
procedure UpdateGamepad(Slot: LongInt; const State: TAbiGamepadState);
{ It went away. Up to dispatch level. }
procedure DisconnectGamepad(Slot: LongInt);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Clock,
  Io.Manager,
  Debug.Output;

const
  ReaderQueueCapacity = 256;
  { rw-rw-rw-: any program may read the controllers. }
  EveryoneReadWrite = $1B6;
  { A reader's marks of what changed, per slot: the axes in bits 0-15. }
  ChangedTouchFirst = 16;
  ChangedGyroscope = 18;
  ChangedAccelerometer = 19;

type
  PGamepadSlot = ^TGamepadSlot;
  TGamepadSlot = record
    InUse: Boolean;
    Description: TAbiGamepadDescription;
    State: TAbiGamepadState;
    Routines: TGamepadOutputRoutines;
    Context: Pointer;
    { The open whose rumble the motors run with (nil: stopped), so that
      closing it stops them: a game that exits or crashes mid-rumble
      leaves no pad shaking. }
    RumbleOwner: Pointer;
  end;

  PGamepadReader = ^TGamepadReader;
  TGamepadReader = record
    Next: PGamepadReader;
    Previous: PGamepadReader;
    Ready: TEvent;
    Queue: array[0..ReaderQueueCapacity - 1] of TAbiGamepadEvent;
    QueueStart: LongWord;
    QueueCount: LongWord;
    Dropped: QWord;
    Changed: array[0..GamepadSlots - 1] of LongWord;
  end;

var
  Lock: TSpinLock;
  Slots: array[0..GamepadSlots - 1] of TGamepadSlot;
  Readers: PGamepadReader;
  Generation: LongWord;

{ --- Events for readers (Lock held) ------------------------------------------------- }

function ReaderHasInput(Reader: PGamepadReader): Boolean;
var
  Slot: Integer;
begin
  if Reader^.QueueCount > 0 then
    Exit(True);
  for Slot := 0 to GamepadSlots - 1 do
    if Reader^.Changed[Slot] <> 0 then
      Exit(True);
  Result := False;
end;

procedure QueueForReader(Reader: PGamepadReader; const Event: TAbiGamepadEvent);
begin
  if Reader^.QueueCount = ReaderQueueCapacity then
  begin
    { The oldest goes: a reader that fell this far behind wants what
      is happening now. }
    Reader^.QueueStart := (Reader^.QueueStart + 1) mod ReaderQueueCapacity;
    Dec(Reader^.QueueCount);
    Inc(Reader^.Dropped);
  end;
  Reader^.Queue[(Reader^.QueueStart + Reader^.QueueCount) mod ReaderQueueCapacity] := Event;
  Inc(Reader^.QueueCount);
  SignalEvent(Reader^.Ready);
end;

procedure MakeEvent(out Event: TAbiGamepadEvent; Slot: LongInt; Kind, Code: Word; Value: LongInt);
begin
  ZeroMemory(@Event, SizeOf(Event));
  Event.Time := UptimeMilliseconds;
  Event.Slot := Word(Slot);
  Event.Kind := Kind;
  Event.Code := Code;
  Event.Value := Value;
end;

procedure QueueForEveryone(Slot: LongInt; Kind, Code: Word; Value: LongInt);
var
  Event: TAbiGamepadEvent;
  Reader: PGamepadReader;
begin
  MakeEvent(Event, Slot, Kind, Code, Value);
  Reader := Readers;
  while Reader <> nil do
  begin
    QueueForReader(Reader, Event);
    Reader := Reader^.Next;
  end;
end;

procedure MarkForEveryone(Slot: LongInt; Bits: LongWord);
var
  Reader: PGamepadReader;
begin
  if Bits = 0 then
    Exit;
  Reader := Readers;
  while Reader <> nil do
  begin
    Reader^.Changed[Slot] := Reader^.Changed[Slot] or Bits;
    SignalEvent(Reader^.Ready);
    Reader := Reader^.Next;
  end;
end;

function TouchDiffers(const First, Second: TAbiGamepadTouch): Boolean;
begin
  Result := (First.Down <> Second.Down) or (First.X <> Second.X) or (First.Y <> Second.Y);
end;

{ The events between Before and After. }
procedure ReportChanges(Slot: LongInt; const Before, After: TAbiGamepadState);
var
  Index: LongWord;
  Changed: QWord;
  Marks: LongWord;
begin
  Changed := Before.Buttons xor After.Buttons;
  Index := 0;
  while Changed <> 0 do
  begin
    if (Changed and 1) <> 0 then
      QueueForEveryone(Slot, GamepadEventButton, Word(Index), Ord(((After.Buttons shr Index) and 1) <> 0));
    Changed := Changed shr 1;
    Inc(Index);
  end;
  for Index := 0 to GamepadMaximumHats - 1 do
    if Before.Hats[Index] <> After.Hats[Index] then
      QueueForEveryone(Slot, GamepadEventHat, Word(Index), LongInt(After.Hats[Index]));
  Marks := 0;
  for Index := 0 to GamepadMaximumAxes - 1 do
    if Before.Axes[Index] <> After.Axes[Index] then
      Marks := Marks or (LongWord(1) shl Index);
  for Index := 0 to GamepadMaximumTouches - 1 do
    if TouchDiffers(Before.Touches[Index], After.Touches[Index]) then
      Marks := Marks or (LongWord(1) shl (ChangedTouchFirst + Index));
  if (Before.Gyroscope[0] <> After.Gyroscope[0]) or (Before.Gyroscope[1] <> After.Gyroscope[1]) or
     (Before.Gyroscope[2] <> After.Gyroscope[2]) then
    Marks := Marks or (LongWord(1) shl ChangedGyroscope);
  if (Before.Accelerometer[0] <> After.Accelerometer[0]) or (Before.Accelerometer[1] <> After.Accelerometer[1]) or
     (Before.Accelerometer[2] <> After.Accelerometer[2]) then
    Marks := Marks or (LongWord(1) shl ChangedAccelerometer);
  MarkForEveryone(Slot, Marks);
  if (Before.BatteryLevel <> After.BatteryLevel) or (Before.BatteryState <> After.BatteryState) then
    QueueForEveryone(Slot, GamepadEventBattery, Word(After.BatteryState), After.BatteryLevel);
end;

{ --- What drivers call ----------------------------------------------------------- }

procedure WriteSlotMessage(Slot: LongInt; const Description: TAbiGamepadDescription; Connected: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('input');
  DebugWrite('Game controller ');
  DebugWriteDecimal(Slot);
  if Connected then
    DebugWrite(' connected: ')
  else
    DebugWrite(' disconnected: ');
  DebugWrite(@Description.Name[0]);
  DebugWrite(' (');
  DebugWriteHex(Description.Vendor, 4);
  DebugWrite(':');
  DebugWriteHex(Description.Product, 4);
  DebugWriteLine(')');
  DebugEndMessage;
end;

function ConnectGamepad(const Description: TAbiGamepadDescription; const State: TAbiGamepadState;
  const Routines: TGamepadOutputRoutines; Context: Pointer): LongInt;
var
  Slot: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  Result := -1;
  PreviousLevel := AcquireSpinLock(Lock);
  for Slot := 0 to GamepadSlots - 1 do
    if not Slots[Slot].InUse then
    begin
      Slots[Slot].InUse := True;
      Slots[Slot].Description := Description;
      Slots[Slot].Description.Slot := LongWord(Slot);
      Slots[Slot].Description.Connected := 1;
      { The pad's lights show its slot until a program says otherwise
        (the host sends them on connecting). }
      Slots[Slot].Description.Player := Slot;
      Inc(Generation);
      Slots[Slot].Description.Generation := Generation;
      Slots[Slot].State := State;
      Slots[Slot].State.Slot := LongWord(Slot);
      Slots[Slot].Routines := Routines;
      Slots[Slot].RumbleOwner := nil;
      Slots[Slot].Context := Context;
      QueueForEveryone(Slot, GamepadEventConnected, 0, 0);
      Result := Slot;
      Break;
    end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if Result >= 0 then
    WriteSlotMessage(Result, Description, True);
end;

procedure UpdateGamepad(Slot: LongInt; const State: TAbiGamepadState);
var
  PreviousLevel: TPriorityLevel;
  Before: TAbiGamepadState;
begin
  if (Slot < 0) or (Slot >= GamepadSlots) then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  if Slots[Slot].InUse then
  begin
    Before := Slots[Slot].State;
    Slots[Slot].State := State;
    Slots[Slot].State.Slot := LongWord(Slot);
    ReportChanges(Slot, Before, Slots[Slot].State);
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure DisconnectGamepad(Slot: LongInt);
var
  PreviousLevel: TPriorityLevel;
  Reader: PGamepadReader;
  Description: TAbiGamepadDescription;
  WasInUse: Boolean;
begin
  if (Slot < 0) or (Slot >= GamepadSlots) then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  WasInUse := Slots[Slot].InUse;
  Description := Slots[Slot].Description;
  if WasInUse then
  begin
    ZeroMemory(@Slots[Slot], SizeOf(TGamepadSlot));
    Reader := Readers;
    while Reader <> nil do
    begin
      Reader^.Changed[Slot] := 0;
      Reader := Reader^.Next;
    end;
    QueueForEveryone(Slot, GamepadEventDisconnected, 0, 0);
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if WasInUse then
    WriteSlotMessage(Slot, Description, False);
end;

{ --- The device ------------------------------------------------------------- }

function OpenGamepads(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Reader: PGamepadReader;
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
  Event: TAbiGamepadEvent;
begin
  Reader := PGamepadReader(AllocateZeroedKernelMemory(SizeOf(TGamepadReader)));
  if Reader = nil then
    Exit(ErrorOutOfMemory);
  InitializeEvent(Reader^.Ready, EventKindNotification, False);
  PreviousLevel := AcquireSpinLock(Lock);
  for Slot := 0 to GamepadSlots - 1 do
    if Slots[Slot].InUse then
    begin
      MakeEvent(Event, Slot, GamepadEventConnected, 0, 0);
      QueueForReader(Reader, Event);
    end;
  Reader^.Next := Readers;
  if Readers <> nil then
    Readers^.Previous := Reader;
  Readers := Reader;
  ReleaseSpinLock(Lock, PreviousLevel);
  Request.OpenFile^.Context := Reader;
  Request.OpenFile^.ReadyEvent := @Reader^.Ready;
  Result := ErrorNone;
end;

{ Stops the motors an open left running (Lock held). }
procedure StopRumbleOf(Reader: PGamepadReader);
var
  Slot: LongInt;
  Stop: TAbiGamepadRumble;
begin
  for Slot := 0 to GamepadSlots - 1 do
    if Slots[Slot].InUse and (Slots[Slot].RumbleOwner = Pointer(Reader)) then
    begin
      Slots[Slot].RumbleOwner := nil;
      Stop.Slot := LongWord(Slot);
      Stop.LowFrequency := 0;
      Stop.HighFrequency := 0;
      Stop.LeftTrigger := 0;
      Stop.RightTrigger := 0;
      if Assigned(Slots[Slot].Routines.Rumble) then
        Slots[Slot].Routines.Rumble(Slots[Slot].Context, Stop);
    end;
end;

function CloseGamepads(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Reader: PGamepadReader;
  PreviousLevel: TPriorityLevel;
begin
  Result := ErrorNone;
  Reader := PGamepadReader(Request.OpenFile^.Context);
  if Reader = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  StopRumbleOf(Reader);
  if Reader^.Previous = nil then
    Readers := Reader^.Next
  else
    Reader^.Previous^.Next := Reader^.Next;
  if Reader^.Next <> nil then
    Reader^.Next^.Previous := Reader^.Previous;
  ReleaseSpinLock(Lock, PreviousLevel);
  Request.OpenFile^.ReadyEvent := nil;
  Request.OpenFile^.Context := nil;
  FreeKernelMemory(Reader);
end;

{ The latest value of a changed item as an event (Lock held). }
procedure MakeChangeEvent(out Event: TAbiGamepadEvent; Slot: LongInt; Bit: LongWord);
var
  State: PAbiGamepadState;
  Touch: LongWord;
begin
  State := @Slots[Slot].State;
  if Bit < GamepadMaximumAxes then
    MakeEvent(Event, Slot, GamepadEventAxis, Word(Bit), State^.Axes[Bit])
  else if Bit < ChangedGyroscope then
  begin
    Touch := Bit - ChangedTouchFirst;
    MakeEvent(Event, Slot, GamepadEventTouch, Word(Touch), LongInt(State^.Touches[Touch].Down));
    Event.X := State^.Touches[Touch].X;
    Event.Y := State^.Touches[Touch].Y;
  end
  else
  begin
    if Bit = ChangedGyroscope then
    begin
      MakeEvent(Event, Slot, GamepadEventGyroscope, 0, 0);
      Event.X := State^.Gyroscope[0];
      Event.Y := State^.Gyroscope[1];
      Event.Z := State^.Gyroscope[2];
    end
    else
    begin
      MakeEvent(Event, Slot, GamepadEventAccelerometer, 0, 0);
      Event.X := State^.Accelerometer[0];
      Event.Y := State^.Accelerometer[1];
      Event.Z := State^.Accelerometer[2];
    end;
  end;
end;

{ The number of the lowest bit set in Value (not 0). }
function LowestBit(Value: LongWord): LongWord;
begin
  Result := 0;
  while (Value and 1) = 0 do
  begin
    Value := Value shr 1;
    Inc(Result);
  end;
end;

{ Moves whole events into Buffer: the queue's first, then what changed;
  returns how many (Lock held). }
function TakeEvents(Reader: PGamepadReader; Buffer: PAbiGamepadEvent; Capacity: QWord): QWord;
var
  Slot: LongInt;
  Bit: LongWord;
begin
  Result := 0;
  while (Result < Capacity) and (Reader^.QueueCount > 0) do
  begin
    Buffer[Result] := Reader^.Queue[Reader^.QueueStart];
    Reader^.QueueStart := (Reader^.QueueStart + 1) mod ReaderQueueCapacity;
    Dec(Reader^.QueueCount);
    Inc(Result);
  end;
  for Slot := 0 to GamepadSlots - 1 do
    while (Result < Capacity) and (Reader^.Changed[Slot] <> 0) do
    begin
      Bit := LowestBit(Reader^.Changed[Slot]);
      Reader^.Changed[Slot] := Reader^.Changed[Slot] and not (LongWord(1) shl Bit);
      if Slots[Slot].InUse then
      begin
        MakeChangeEvent(Buffer[Result], Slot, Bit);
        Inc(Result);
      end;
    end;
  if not ReaderHasInput(Reader) then
    ResetEvent(Reader^.Ready);
end;

function ReadGamepads(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Reader: PGamepadReader;
  PreviousLevel: TPriorityLevel;
  Count: QWord;
begin
  Reader := PGamepadReader(Request.OpenFile^.Context);
  if Request.Length < SizeOf(TAbiGamepadEvent) then
    Exit(ErrorInvalidArgument);
  PreviousLevel := AcquireSpinLock(Lock);
  Count := TakeEvents(Reader, PAbiGamepadEvent(Request.Buffer), Request.Length div SizeOf(TAbiGamepadEvent));
  ReleaseSpinLock(Lock, PreviousLevel);
  if Count = 0 then
    Exit(ErrorWouldBlock);
  Request.Information := Int64(Count * SizeOf(TAbiGamepadEvent));
  Result := ErrorNone;
end;

function SlotOfRecord(Buffer: Pointer; Length, Needed: QWord; out Slot: LongInt): Boolean;
begin
  Slot := -1;
  if (Buffer = nil) or (Length <> Needed) then
    Exit(False);
  Slot := LongInt(PLongWord(Buffer)^);
  Result := (Slot >= 0) and (Slot < GamepadSlots);
end;

function DescribeSlot(var Request: TIoRequest): LongInt;
var
  Slot: LongInt;
  Description: PAbiGamepadDescription;
  PreviousLevel: TPriorityLevel;
begin
  if not SlotOfRecord(Request.Buffer, Request.Length, SizeOf(TAbiGamepadDescription), Slot) then
    Exit(ErrorInvalidArgument);
  Description := PAbiGamepadDescription(Request.Buffer);
  PreviousLevel := AcquireSpinLock(Lock);
  if Slots[Slot].InUse then
    Description^ := Slots[Slot].Description
  else
  begin
    ZeroMemory(Description, SizeOf(TAbiGamepadDescription));
    Description^.Slot := LongWord(Slot);
    Description^.Player := -1;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  Result := ErrorNone;
end;

function GetSlotState(var Request: TIoRequest): LongInt;
var
  Slot: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  if not SlotOfRecord(Request.Buffer, Request.Length, SizeOf(TAbiGamepadState), Slot) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
  PreviousLevel := AcquireSpinLock(Lock);
  if Slots[Slot].InUse then
    PAbiGamepadState(Request.Buffer)^ := Slots[Slot].State
  else
    Result := ErrorNotFound;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

function RumbleRunning(const Rumble: TAbiGamepadRumble): Boolean;
begin
  Result := (Rumble.LowFrequency <> 0) or (Rumble.HighFrequency <> 0) or (Rumble.LeftTrigger <> 0) or
    (Rumble.RightTrigger <> 0);
end;

function SetSlotRumble(var Request: TIoRequest): LongInt;
var
  Slot: LongInt;
  PreviousLevel: TPriorityLevel;
  Rumble: PAbiGamepadRumble;
begin
  if not SlotOfRecord(Request.Buffer, Request.Length, SizeOf(TAbiGamepadRumble), Slot) then
    Exit(ErrorInvalidArgument);
  Rumble := PAbiGamepadRumble(Request.Buffer);
  Result := ErrorNone;
  PreviousLevel := AcquireSpinLock(Lock);
  if not Slots[Slot].InUse then
    Result := ErrorNotFound
  else if not Assigned(Slots[Slot].Routines.Rumble) then
    Result := ErrorUnsupported
  else
  begin
    Slots[Slot].Routines.Rumble(Slots[Slot].Context, Rumble^);
    if RumbleRunning(Rumble^) then
      Slots[Slot].RumbleOwner := Request.OpenFile^.Context
    else
      Slots[Slot].RumbleOwner := nil;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

function SetSlotLights(var Request: TIoRequest): LongInt;
var
  Slot: LongInt;
  PreviousLevel: TPriorityLevel;
  Lights: PAbiGamepadLights;
begin
  if not SlotOfRecord(Request.Buffer, Request.Length, SizeOf(TAbiGamepadLights), Slot) then
    Exit(ErrorInvalidArgument);
  Lights := PAbiGamepadLights(Request.Buffer);
  Result := ErrorNone;
  PreviousLevel := AcquireSpinLock(Lock);
  if not Slots[Slot].InUse then
    Result := ErrorNotFound
  else if not Assigned(Slots[Slot].Routines.Lights) then
    Result := ErrorUnsupported
  else
  begin
    if (Lights^.Flags and GamepadLightsPlayer) <> 0 then
      Slots[Slot].Description.Player := Lights^.Player;
    Slots[Slot].Routines.Lights(Slots[Slot].Context, Lights^);
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

function ListConnected: Int64;
var
  Slot: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  Result := 0;
  PreviousLevel := AcquireSpinLock(Lock);
  for Slot := 0 to GamepadSlots - 1 do
    if Slots[Slot].InUse then
      Result := Result or (Int64(1) shl Slot);
  ReleaseSpinLock(Lock, PreviousLevel);
end;

function ControlGamepads(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.Information := 0;
  case Request.ControlCode of
    ControlGamepadDescribe: Result := DescribeSlot(Request);
    ControlGamepadGetState: Result := GetSlotState(Request);
    ControlGamepadSetRumble: Result := SetSlotRumble(Request);
    ControlGamepadSetLights: Result := SetSlotLights(Request);
    ControlGamepadListConnected:
      begin
        Request.Information := ListConnected;
        Result := ErrorNone;
      end;
  else
    Result := ErrorUnsupported;
  end;
end;

procedure InitializeGamepads;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  InitializeSpinLock(Lock);
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenGamepads;
  Dispatch[IoFunctionClose] := @CloseGamepads;
  Dispatch[IoFunctionRead] := @ReadGamepads;
  Dispatch[IoFunctionControl] := @ControlGamepads;
  Driver := CreateDriver('gamepads', Dispatch);
  if CreateDevice(Driver, 'gamepads', DeviceKindCharacter, EveryoneReadWrite, 0) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('input');
    DebugWriteLine('could not create /dev/gamepads');
    DebugEndMessage;
  end;
end;

end.
