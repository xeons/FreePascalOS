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
  CallMemoryBarrier: a memory barrier on other processors, for programs
  that keep the barriers out of a fast path and pay for them on the
  slow one (a Java VM's safepoints, read-copy-update). Every processor
  in the scope is interrupted and has answered when the call returns;
  taking an interrupt orders its memory accesses as a full barrier
  does, so whatever a thread there did before is seen by the caller,
  and whatever it does after sees what the caller did before.

  The interrupt is the translation shootdown request
  (Kernel.InterProcessor) with no pages: for the calling process's
  scope it reaches only the processors running its address space,
  like Linux's MEMBARRIER_CMD_PRIVATE_EXPEDITED.
}
unit Processes.MemoryBarrierCalls;

{$mode objfpc}

interface

function PerformMemoryBarrier(Scope: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Kernel.InterProcessor,
  Processes.Process,
  Processes.Thread,
  Processes.AddressSpace;

function PerformMemoryBarrier(Scope: QWord): Int64;
begin
  FullMemoryBarrier;
  case Scope of
    MemoryBarrierProcess:
      InvalidateRemoteTranslations(CurrentProcess^.AddressSpace^.Root, 0, 0);
    MemoryBarrierAllProcessors:
      InvalidateRemoteTranslations(0, 0, 0);
  else
    Exit(-Int64(ErrorInvalidArgument));
  end;
  FullMemoryBarrier;
  Result := 0;
end;

end.
