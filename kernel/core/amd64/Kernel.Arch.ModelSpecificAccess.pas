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
  Model specific registers that may not be there: reads and writes that
  return False instead of stopping the system on the #GP a missing
  register (or a refused value) raises, as Linux's rdmsrq_safe and
  wrmsrq_safe, and setting or clearing one bit as Linux's msr_set_bit
  and msr_clear_bit do. A hypervisor offers only some of the registers
  of the processor model it shows, so fixes for one model's errata use
  these (ModelSpecificAccess.s; the exception handler calls
  RecoverFromModelSpecificFault).

  Usable once the processor's interrupt table is loaded.
}
unit Kernel.Arch.ModelSpecificAccess;

{$mode objfpc}

interface

uses
  Kernel.Arch.TrapFrame;

type
  { What changing a bit did (msr_set_bit's and msr_clear_bit's < 0, 0
    and > 0). }
  TModelSpecificBitChange = (
    ModelSpecificBitFailed,
    ModelSpecificBitAlreadyAsWanted,
    ModelSpecificBitChanged);

function ReadModelSpecificRegisterSafely(Register: LongWord; out Value: QWord): Boolean;
function WriteModelSpecificRegisterSafely(Register: LongWord; Value: QWord): Boolean;
function SetModelSpecificBit(Register: LongWord; Bit: LongWord): TModelSpecificBitChange;
function ClearModelSpecificBit(Register: LongWord; Bit: LongWord): TModelSpecificBitChange;

{ True if Frame is a #GP raised inside the routines above; it then
  continues at their failure return. Takes no lock, logs nothing. }
function RecoverFromModelSpecificFault(Frame: PTrapFrame): Boolean;

implementation

const
  VectorGeneralProtection = 13;
  CodeSelectorPrivilegeMask = 3;

function ArchReadModelSpecificSafely(Register: LongWord; Destination: PQWord): Int64;
  external name 'ArchReadModelSpecificSafely';
function ArchWriteModelSpecificSafely(Register: LongWord; Value: QWord): Int64;
  external name 'ArchWriteModelSpecificSafely';
procedure ArchReadModelSpecificSafelyStart; external name 'ArchReadModelSpecificSafely';
procedure ArchReadModelSpecificSafelyEnd; external name 'ArchReadModelSpecificSafelyEnd';
procedure ArchWriteModelSpecificSafelyStart; external name 'ArchWriteModelSpecificSafely';
procedure ArchWriteModelSpecificSafelyEnd; external name 'ArchWriteModelSpecificSafelyEnd';
procedure ArchModelSpecificFault; external name 'ArchModelSpecificFault';

function ReadModelSpecificRegisterSafely(Register: LongWord; out Value: QWord): Boolean;
begin
  Value := 0;
  Result := ArchReadModelSpecificSafely(Register, @Value) = 0;
  if not Result then
    Value := 0;
end;

function WriteModelSpecificRegisterSafely(Register: LongWord; Value: QWord): Boolean;
begin
  Result := ArchWriteModelSpecificSafely(Register, Value) = 0;
end;

function ChangeModelSpecificBit(Register: LongWord; Bit: LongWord; MakeSet: Boolean): TModelSpecificBitChange;
var
  Value: QWord;
  Wanted: QWord;
begin
  if (Bit > 63) or not ReadModelSpecificRegisterSafely(Register, Value) then
    Exit(ModelSpecificBitFailed);
  if MakeSet then
    Wanted := Value or (QWord(1) shl Bit)
  else
    Wanted := Value and not (QWord(1) shl Bit);
  if Wanted = Value then
    Exit(ModelSpecificBitAlreadyAsWanted);
  if WriteModelSpecificRegisterSafely(Register, Wanted) then
    Result := ModelSpecificBitChanged
  else
    Result := ModelSpecificBitFailed;
end;

function SetModelSpecificBit(Register: LongWord; Bit: LongWord): TModelSpecificBitChange;
begin
  Result := ChangeModelSpecificBit(Register, Bit, True);
end;

function ClearModelSpecificBit(Register: LongWord; Bit: LongWord): TModelSpecificBitChange;
begin
  Result := ChangeModelSpecificBit(Register, Bit, False);
end;

function IsInside(Address: QWord; StartRoutine, EndRoutine: Pointer): Boolean;
begin
  Result := (Address >= QWord(StartRoutine)) and (Address < QWord(EndRoutine));
end;

function RecoverFromModelSpecificFault(Frame: PTrapFrame): Boolean;
begin
  Result := False;
  if (TrapFrameVector(Frame) <> VectorGeneralProtection) or
     ((Frame^.Cs and CodeSelectorPrivilegeMask) <> 0) then
    Exit;
  if not IsInside(Frame^.Rip, @ArchReadModelSpecificSafelyStart, @ArchReadModelSpecificSafelyEnd) and
     not IsInside(Frame^.Rip, @ArchWriteModelSpecificSafelyStart, @ArchWriteModelSpecificSafelyEnd) then
    Exit;
  { The routines push nothing, so the stack pointer is still at the
    return address: ArchModelSpecificFault returns -1. }
  Frame^.Rip := QWord(@ArchModelSpecificFault);
  Result := True;
end;

end.
