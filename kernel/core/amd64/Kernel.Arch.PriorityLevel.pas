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

  The local APIC holds off every interrupt whose vector's priority class
  (vector div 16) is less than or equal to CR8 (the task priority
  register seen through a control register), so an interrupt at level L
  uses vectors L*16 .. L*16+15, and setting a level writes CR8.

  The level itself is kept in the processor's block (TProcessor.
  PriorityLevel, at GS:ProcessorPriorityLevelOffset; a variable until the
  boot processor's block is in place), and CR8 is never read back. KVM on
  AMD processors inside another hypervisor (Hyper-V, as on GitHub's
  runners) can enter the guest with an old CR8 after a write it trapped,
  so CR8 may say 15 at level 0, or 0 at level 15, until the next write.
  An interrupt let through that way is held and raised again later
  (Kernel.Interrupts, ArchPriorityRegisterMayBeStale).
}
unit Kernel.Arch.PriorityLevel;

{$mode objfpc}
{$asmmode intel}

interface

function ArchGetPriorityLevel: Byte;
procedure ArchSetPriorityLevel(Level: Byte);
function ArchPriorityLevelOfVector(Vector: Byte): Byte;

{ From now on the level is kept in the current processor's block, which
  is in place on every processor before it sets a level (the boot
  processor's level so far moves there). Once, on the boot processor,
  right after its block was made current. }
procedure ArchKeepPriorityLevelInProcessorBlocks;

{ For a self test: sets only the masking register (CR8) to Level, as a
  hypervisor bringing back an old value would. Interrupts disabled. }
procedure ArchMakePriorityRegisterStale(Level: Byte);

const
  { Whether the masking register may disagree with the level for a
    while (a hypervisor's doing), letting an interrupt through that the
    level holds off. }
  ArchPriorityRegisterMayBeStale = True;

implementation

uses
  Kernel.Arch.Cpu,
  Kernel.Arch.ProcessorBlock;

var
  LevelIsInProcessorBlocks: Boolean = False;
  LevelBeforeProcessorBlocks: Byte = 0;

function ReadBlockLevel: Byte; assembler; nostackframe;
asm
  movzx eax, byte ptr gs:[ProcessorPriorityLevelOffset]
end;

procedure WriteBlockLevel(Level: Byte); assembler; nostackframe;
asm
  mov byte ptr gs:[ProcessorPriorityLevelOffset], dil
end;

function ArchGetPriorityLevel: Byte;
begin
  if LevelIsInProcessorBlocks then
    Result := ReadBlockLevel
  else
    Result := LevelBeforeProcessorBlocks;
end;

{ The level and CR8 change together, with interrupts held off: an
  interrupt in between would end by setting both back to the level it
  found, leaving CR8 and the level apart. }
procedure ArchSetPriorityLevel(Level: Byte);
var
  WereEnabled: Boolean;
begin
  WereEnabled := SaveAndDisableInterrupts;
  if LevelIsInProcessorBlocks then
    WriteBlockLevel(Level)
  else
    LevelBeforeProcessorBlocks := Level;
  WriteTaskPriority(Level);
  RestoreInterrupts(WereEnabled);
end;

procedure ArchMakePriorityRegisterStale(Level: Byte);
begin
  WriteTaskPriority(Level);
end;

procedure ArchKeepPriorityLevelInProcessorBlocks;
begin
  WriteBlockLevel(LevelBeforeProcessorBlocks);
  LevelIsInProcessorBlocks := True;
end;

function ArchPriorityLevelOfVector(Vector: Byte): Byte;
begin
  Result := Vector shr 4;
end;

end.
