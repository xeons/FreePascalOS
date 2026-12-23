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
  APEI's registers and its serialization instructions (ACPI 6.5,
  18.5.1 and 18.6.2), as Linux's apei-base.c runs them (behaviour only).

  A register is memory or I/O space (a generic address); a table's
  memory registers are mapped once, when it is prepared
  (PrepareApeiActions), so running an action later maps nothing - the
  ERST write at a panic runs with no lock and no heap.

  RunApeiAction runs the instructions of one action in order (GOTO and
  SKIP_NEXT_IF_TRUE move the instruction pointer), with Linux's
  semantics: a read shifts right by the register's bit offset and masks;
  a write masks, shifts left and keeps the other bits when the
  instruction says PRESERVE_REGISTER; stalls are at most 50 us each
  (Linux's FIRMWARE_MAX_STALL); STALL_WHILE_TRUE and the whole action
  give up after a second.
}
unit Io.ApeiRegisters;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.ApeiTables;

type
  TApeiContext = record
    Value: QWord;
    Variable1: QWord;
    Variable2: QWord;
    SourceBase: QWord;
    DestinationBase: QWord;
  end;

  TPreparedActions = record
    Actions: TApeiActionTable;
    Mapped: array[0..MaximumApeiInstructions - 1] of Pointer;
    Ready: Boolean;
  end;

  TApeiResult = (ApeiDone, ApeiNoSuchAction, ApeiBadInstruction, ApeiRegisterUnusable, ApeiTimedOut);

{ Maps the memory registers of a table. False if a register cannot be
  used (another address space, or a mapping failed). }
function PrepareApeiActions(var Prepared: TPreparedActions): Boolean;
function HasApeiAction(constref Prepared: TPreparedActions; Action: Byte): Boolean;
function RunApeiAction(var Prepared: TPreparedActions; Action: Byte; var Context: TApeiContext): TApeiResult;
{ Runs an action that may be missing (Linux's apei_exec_run_optional). }
function RunOptionalApeiAction(var Prepared: TPreparedActions; Action: Byte; var Context: TApeiContext): TApeiResult;

{ A single generic address (memory: Mapped, from MapApeiAddress). }
function MapApeiAddress(constref Address: TApeiAddress): Pointer;
function ReadApeiRegister(constref Address: TApeiAddress; Mapped: Pointer; out Value: QWord): Boolean;
function WriteApeiRegister(constref Address: TApeiAddress; Mapped: Pointer; Value: QWord): Boolean;
function ApeiRegisterBytes(constref Address: TApeiAddress): LongWord;

procedure StallApeiMicroseconds(Microseconds: QWord);

implementation

uses
  Runtime.Memory,
  Memory.DeviceMapping,
  Hal.PortIo,
  Kernel.Clock;

const
  MaximumStallMicroseconds = 50;
  ActionTimeoutNanoseconds = QWord(1000000000);
  MaximumSteps = 100000;

function ApeiRegisterBytes(constref Address: TApeiAddress): LongWord;
begin
  { Access size 1..4 is 1, 2, 4 or 8 bytes; 0 (legacy) by the width. }
  case Address.AccessSize of
    1: Result := 1;
    2: Result := 2;
    3: Result := 4;
    4: Result := 8;
  else
    case Address.BitWidth of
      8: Result := 1;
      16: Result := 2;
      32: Result := 4;
    else
      Result := 8;
    end;
  end;
end;

function MapApeiAddress(constref Address: TApeiAddress): Pointer;
begin
  Result := nil;
  if (Address.SpaceId = AddressSpaceMemory) and (Address.Address <> 0) then
    Result := MapDeviceMemory(Address.Address, ApeiRegisterBytes(Address));
end;

function ReadApeiRegister(constref Address: TApeiAddress; Mapped: Pointer; out Value: QWord): Boolean;
var
  Bytes: LongWord;
begin
  Value := 0;
  Bytes := ApeiRegisterBytes(Address);
  case Address.SpaceId of
    AddressSpaceMemory:
      begin
        if Mapped = nil then
          Exit(False);
        case Bytes of
          1: Value := PByte(Mapped)^;
          2: Value := PWord(Mapped)^;
          4: Value := PLongWord(Mapped)^;
        else
          Value := PQWord(Mapped)^;
        end;
      end;
    AddressSpaceIo:
      case Bytes of
        1: Value := ReadPortByte(Word(Address.Address));
        2: Value := ReadPortWord(Word(Address.Address));
        4: Value := ReadPortLongWord(Word(Address.Address));
      else
        Exit(False);
      end;
  else
    Exit(False);
  end;
  Result := True;
end;

function WriteApeiRegister(constref Address: TApeiAddress; Mapped: Pointer; Value: QWord): Boolean;
var
  Bytes: LongWord;
begin
  Bytes := ApeiRegisterBytes(Address);
  case Address.SpaceId of
    AddressSpaceMemory:
      begin
        if Mapped = nil then
          Exit(False);
        case Bytes of
          1: PByte(Mapped)^ := Byte(Value);
          2: PWord(Mapped)^ := Word(Value);
          4: PLongWord(Mapped)^ := LongWord(Value);
        else
          PQWord(Mapped)^ := Value;
        end;
      end;
    AddressSpaceIo:
      case Bytes of
        1: WritePortByte(Word(Address.Address), Byte(Value));
        2: WritePortWord(Word(Address.Address), Word(Value));
        4: WritePortLongWord(Word(Address.Address), LongWord(Value));
      else
        Exit(False);
      end;
  else
    Exit(False);
  end;
  Result := True;
end;

procedure StallApeiMicroseconds(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    ;
end;

function PrepareApeiActions(var Prepared: TPreparedActions): Boolean;
var
  Index: LongWord;
  Instruction: ^TApeiInstruction;
begin
  Prepared.Ready := False;
  for Index := 1 to Prepared.Actions.Count do
  begin
    Instruction := @Prepared.Actions.Instructions[Index - 1];
    Prepared.Mapped[Index - 1] := nil;
    if Instruction^.Instruction in [ApeiNoOperation, ApeiAdd, ApeiSubtract, ApeiStall, ApeiGoto] then
      Continue;
    case Instruction^.Register.SpaceId of
      AddressSpaceMemory:
        begin
          Prepared.Mapped[Index - 1] := MapApeiAddress(Instruction^.Register);
          if Prepared.Mapped[Index - 1] = nil then
            Exit(False);
        end;
      AddressSpaceIo:
        ;
    else
      Exit(False);
    end;
  end;
  Prepared.Ready := True;
  Result := True;
end;

function HasApeiAction(constref Prepared: TPreparedActions; Action: Byte): Boolean;
var
  Index: LongWord;
begin
  for Index := 1 to Prepared.Actions.Count do
    if Prepared.Actions.Instructions[Index - 1].Action = Action then
      Exit(True);
  Result := False;
end;

function ReadInstructionRegister(var Prepared: TPreparedActions; Index: LongWord; out Value: QWord): Boolean;
var
  Instruction: ^TApeiInstruction;
begin
  Instruction := @Prepared.Actions.Instructions[Index];
  Result := ReadApeiRegister(Instruction^.Register, Prepared.Mapped[Index], Value);
  Value := (Value shr Instruction^.Register.BitOffset) and Instruction^.Mask;
end;

function WriteInstructionRegister(var Prepared: TPreparedActions; Index: LongWord; Value: QWord): Boolean;
var
  Instruction: ^TApeiInstruction;
  Old: QWord;
begin
  Instruction := @Prepared.Actions.Instructions[Index];
  Value := (Value and Instruction^.Mask) shl Instruction^.Register.BitOffset;
  if (Instruction^.Flags and ApeiPreserveRegister) <> 0 then
  begin
    if not ReadApeiRegister(Instruction^.Register, Prepared.Mapped[Index], Old) then
      Exit(False);
    Value := Value or (Old and not (Instruction^.Mask shl Instruction^.Register.BitOffset));
  end;
  Result := WriteApeiRegister(Instruction^.Register, Prepared.Mapped[Index], Value);
end;

{ MOVE_DATA: copies Variable2 bytes from SourceBase + offset to
  DestinationBase + offset (the register holds the offset). Maps, so
  not on the panic path (Linux refuses it in interrupt context too). }
function MoveData(var Prepared: TPreparedActions; Index: LongWord; constref Context: TApeiContext): Boolean;
var
  Offset: QWord;
  Source, Destination: Pointer;
begin
  if not ReadInstructionRegister(Prepared, Index, Offset) or (Context.Variable2 = 0) then
    Exit(False);
  Source := MapDeviceMemory(Context.SourceBase + Offset, Context.Variable2);
  Destination := MapDeviceMemory(Context.DestinationBase + Offset, Context.Variable2);
  Result := (Source <> nil) and (Destination <> nil);
  if Result then
    MoveMemory(Destination, Source, Context.Variable2);
  if Source <> nil then
    UnmapDeviceMemory(Source, Context.Variable2);
  if Destination <> nil then
    UnmapDeviceMemory(Destination, Context.Variable2);
end;

type
  TStep = (StepNext, StepSetPointer, StepFailed, StepTimedOut);

function RunInstruction(var Prepared: TPreparedActions; Index: LongWord; var Context: TApeiContext;
  var NextInstruction: LongWord; Deadline: QWord): TStep;
var
  Instruction: ^TApeiInstruction;
  Value: QWord;
  Stall: QWord;
begin
  Result := StepNext;
  Instruction := @Prepared.Actions.Instructions[Index];
  {$push}{$Q-}{$R-} { ADD and SUBTRACT wrap as the firmware's 64-bit arithmetic does }
  case Instruction^.Instruction of
    ApeiReadRegister:
      if not ReadInstructionRegister(Prepared, Index, Context.Value) then
        Result := StepFailed;
    ApeiReadRegisterValue:
      if ReadInstructionRegister(Prepared, Index, Value) then
        Context.Value := Ord(Value = Instruction^.Value)
      else
        Result := StepFailed;
    ApeiWriteRegister:
      if not WriteInstructionRegister(Prepared, Index, Context.Value) then
        Result := StepFailed;
    ApeiWriteRegisterValue:
      if not WriteInstructionRegister(Prepared, Index, Instruction^.Value) then
        Result := StepFailed;
    ApeiNoOperation:
      ;
    ApeiLoadVariable1:
      if not ReadInstructionRegister(Prepared, Index, Context.Variable1) then
        Result := StepFailed;
    ApeiLoadVariable2:
      if not ReadInstructionRegister(Prepared, Index, Context.Variable2) then
        Result := StepFailed;
    ApeiStoreVariable1:
      if not WriteInstructionRegister(Prepared, Index, Context.Variable1) then
        Result := StepFailed;
    ApeiAdd:
      Context.Variable1 := Context.Variable1 + Context.Variable2;
    ApeiSubtract:
      Context.Variable1 := Context.Variable1 - Context.Variable2;
    ApeiAddValue, ApeiSubtractValue:
      if ReadInstructionRegister(Prepared, Index, Value) then
      begin
        if Instruction^.Instruction = ApeiAddValue then
          Value := Value + Instruction^.Value
        else
          Value := Value - Instruction^.Value;
        if not WriteInstructionRegister(Prepared, Index, Value) then
          Result := StepFailed;
      end
      else
        Result := StepFailed;
    ApeiStall:
      begin
        Stall := Context.Value;
        if Stall > MaximumStallMicroseconds then
          Stall := MaximumStallMicroseconds;
        StallApeiMicroseconds(Stall);
      end;
    ApeiStallWhileTrue:
      begin
        Stall := Context.Variable1;
        if Stall > MaximumStallMicroseconds then
          Stall := MaximumStallMicroseconds;
        while True do
        begin
          if not ReadInstructionRegister(Prepared, Index, Value) then
            Exit(StepFailed);
          if Value <> Context.Value then
            Break;
          if ClockNanoseconds > Deadline then
            Exit(StepTimedOut);
          StallApeiMicroseconds(Stall);
        end;
      end;
    ApeiSkipNextIfTrue:
      if ReadInstructionRegister(Prepared, Index, Value) then
      begin
        if Value = Instruction^.Value then
        begin
          NextInstruction := NextInstruction + 2;
          Result := StepSetPointer;
        end;
      end
      else
        Result := StepFailed;
    ApeiGoto:
      begin
        NextInstruction := LongWord(Instruction^.Value);
        Result := StepSetPointer;
      end;
    ApeiSetSourceBase:
      if not ReadInstructionRegister(Prepared, Index, Context.SourceBase) then
        Result := StepFailed;
    ApeiSetDestinationBase:
      if not ReadInstructionRegister(Prepared, Index, Context.DestinationBase) then
        Result := StepFailed;
    ApeiMoveData:
      if not MoveData(Prepared, Index, Context) then
        Result := StepFailed;
  else
    Result := StepFailed;
  end;
  {$pop}
end;

{ Linux's __apei_exec_run: NextInstruction counts the action's own instructions. }
function RunAction(var Prepared: TPreparedActions; Action: Byte; var Context: TApeiContext;
  Optional: Boolean): TApeiResult;
var
  Index: LongWord;
  Position: LongWord;
  NextInstruction: LongWord;
  Found: Boolean;
  Steps: LongWord;
  Deadline: QWord;
begin
  if not Prepared.Ready then
    Exit(ApeiRegisterUnusable);
  Deadline := ClockNanoseconds + ActionTimeoutNanoseconds;
  NextInstruction := 0;
  Found := False;
  Steps := 0;
  repeat
    Position := 0;
    Index := 0;
    while Index < Prepared.Actions.Count do
    begin
      if Prepared.Actions.Instructions[Index].Action = Action then
      begin
        if Position = NextInstruction then
        begin
          Found := True;
          Inc(Steps);
          if Steps > MaximumSteps then
            Exit(ApeiTimedOut);
          if Prepared.Actions.Instructions[Index].Instruction >= ApeiInstructionCount then
            Exit(ApeiBadInstruction);
          case RunInstruction(Prepared, Index, Context, NextInstruction, Deadline) of
            StepNext:
              Inc(NextInstruction);
            StepSetPointer:
              ;
            StepFailed:
              Exit(ApeiRegisterUnusable);
            StepTimedOut:
              Exit(ApeiTimedOut);
          end;
        end;
        Inc(Position);
        { A jump back: start over. }
        if NextInstruction < Position then
          Break;
      end;
      Inc(Index);
    end;
  until Index >= Prepared.Actions.Count;
  if not Found and not Optional then
    Exit(ApeiNoSuchAction);
  Result := ApeiDone;
end;

function RunApeiAction(var Prepared: TPreparedActions; Action: Byte; var Context: TApeiContext): TApeiResult;
begin
  Result := RunAction(Prepared, Action, Context, False);
end;

function RunOptionalApeiAction(var Prepared: TPreparedActions; Action: Byte; var Context: TApeiContext): TApeiResult;
begin
  Result := RunAction(Prepared, Action, Context, True);
end;

end.
