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
  x86-64 implementation of interrupt priority levels.

  The priority level is stored directly in CR8, the task priority register.
  The local APIC holds off every interrupt whose vector's priority class
  (vector div 16) is less than or equal to CR8, so an interrupt at level L
  uses vectors L*16 .. L*16+15.

  CR8 is the local APIC's task priority register (bits 7..4) seen through
  a control register. Some nested hypervisors lose a CR8 write when the
  guest leaves for them next (the value from the exit before comes back),
  so the HAL checks it once at start (ControlRegisterKeepsPriority) and
  otherwise has the level kept in the APIC's register itself, whose
  writes the hypervisor sees (KeepPriorityLevelInInterruptController).
}
unit Kernel.Arch.PriorityLevel;

{$mode objfpc}

interface

function ArchGetPriorityLevel: Byte;
procedure ArchSetPriorityLevel(Level: Byte);
function ArchPriorityLevelOfVector(Vector: Byte): Byte;

type
  TReadPriorityRegister = function: Byte;
  TWritePriorityRegister = procedure(Level: Byte);

{ Whether a CR8 value written after one exit to a hypervisor is still
  there after the next ones (always on real processors). Interrupts
  disabled; the level is left as it was. }
function ControlRegisterKeepsPriority: Boolean;
{ From now on the level is read and written through Read and Write (the
  interrupt controller's task priority register) instead of CR8, on
  every processor. Interrupts disabled, at start. }
procedure KeepPriorityLevelInInterruptController(Read: TReadPriorityRegister;
  Write: TWritePriorityRegister);
function PriorityLevelIsInInterruptController: Boolean;

implementation

uses
  Kernel.Arch.Cpu;

var
  ReadRegister: TReadPriorityRegister = nil;
  WriteRegister: TWritePriorityRegister = nil;

function ArchGetPriorityLevel: Byte;
begin
  if ReadRegister <> nil then
    Result := ReadRegister()
  else
    Result := Byte(ReadTaskPriority);
end;

procedure ArchSetPriorityLevel(Level: Byte);
begin
  if WriteRegister <> nil then
    WriteRegister(Level)
  else
    WriteTaskPriority(Level);
end;

{ CPUID always leaves for the hypervisor, under either virtualization
  extension. }
procedure LeaveForHypervisor;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Registers);
end;

function ControlRegisterKeepsPriority: Boolean;
const
  MaskEverything = 15;
var
  Saved: Byte;
begin
  Saved := Byte(ReadTaskPriority);
  WriteTaskPriority(MaskEverything);
  LeaveForHypervisor;
  WriteTaskPriority(Saved);
  LeaveForHypervisor;
  LeaveForHypervisor;
  Result := Byte(ReadTaskPriority) = Saved;
  WriteTaskPriority(Saved);
end;

procedure KeepPriorityLevelInInterruptController(Read: TReadPriorityRegister;
  Write: TWritePriorityRegister);
var
  Level: Byte;
begin
  Level := Byte(ReadTaskPriority);
  Write(Level);
  ReadRegister := Read;
  WriteRegister := Write;
end;

function PriorityLevelIsInInterruptController: Boolean;
begin
  Result := WriteRegister <> nil;
end;

function ArchPriorityLevelOfVector(Vector: Byte): Byte;
begin
  Result := Vector shr 4;
end;

end.
