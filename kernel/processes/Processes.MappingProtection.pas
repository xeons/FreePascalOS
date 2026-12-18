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
  mprotect (CallProtectMapping): POSIX's view of protection over the
  kernel's reservations and commitment (Processes.VirtualMemory).

  To POSIX a mapping made with PROT_NONE is memory like any other, just
  not accessible, and mprotect makes it accessible: programs reserve
  address space that way and open it up a piece at a time (a Java
  virtual machine its heap, its code cache and the guard zones of its
  thread stacks). To the kernel such a mapping is a reservation, address
  space without memory. So here, over a range that may run across
  several mappings:

    * pieces that are memory (committed) get the new protection, and
      keep what they hold when it is PROT_NONE;
    * reserved pieces are committed with the protection (counted against
      the commit limit, zeros when touched), unless it is PROT_NONE:
      then they stay as they are.

  A program image's own pages (its file's copied on write, its zero
  filled data: Processes.VirtualMemory) are protected like committed
  memory. A gap in the range is ErrorOutOfMemory (Linux's ENOMEM);
  other memory (an image's shared pages, stacks) is ErrorAccessDenied. A failure part way leaves the pieces before it
  changed, as on Linux.
}
unit Processes.MappingProtection;

{$mode objfpc}

interface

uses
  Processes.AddressSpace;

function ProtectMapping(Space: PAddressSpace; Address, Length, Protection: QWord): LongInt;

implementation

uses
  Abi.SystemCalls,
  Memory.Layout,
  Memory.Arch.PageTables,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Processes.UserRegions,
  Processes.VirtualMemory;

type
  TPieceKind = (PieceCommitted, PieceReserved);

{ Checks that every page of [Address, Finish) is mapped by allocations,
  file mappings or a program image's own pages. Caller holds the lock. }
function CheckCoverageLocked(Space: PAddressSpace; Address, Finish: QWord): LongInt;
var
  Position: QWord;
  Region: PUserRegion;
begin
  Position := Address;
  while Position < Finish do
  begin
    Region := FindRegionLocked(Space, Position);
    if Region = nil then
      Exit(ErrorOutOfMemory);
    if (Region^.Kind <> RegionKindAllocation) and (Region^.Kind <> RegionKindFileMapping) and
       not ImageRegionIsProtectable(Region^) then
      Exit(ErrorAccessDenied);
    Position := Region^.Start + Region^.Length;
  end;
  Result := ErrorNone;
end;

function KindOfPiece(Region: PUserRegion): TPieceKind;
begin
  if (Region^.Kind = RegionKindAllocation) and not Region^.CommitsOnDemand then
    Result := PieceReserved
  else
    Result := PieceCommitted;
end;

{ From Position: the end of the run of pieces of one allocation (or one
  image load) that are alike (all committed or all reserved), at most
  Finish. Caller holds the lock. }
function RunEndLocked(Space: PAddressSpace; Position, Finish: QWord; out Kind: TPieceKind): QWord;
var
  Region: PUserRegion;
  Base: QWord;
  LoadTag: QWord;
begin
  Region := FindRegionLocked(Space, Position);
  Kind := KindOfPiece(Region);
  Base := Region^.AllocationBase;
  LoadTag := Region^.LoadTag;
  Result := Region^.Start + Region^.Length;
  while Result < Finish do
  begin
    Region := FindRegionLocked(Space, Result);
    if (Region = nil) or (Region^.AllocationBase <> Base) or (Region^.LoadTag <> LoadTag) or
       (KindOfPiece(Region) <> Kind) then
      Break;
    Result := Region^.Start + Region^.Length;
  end;
  if Result > Finish then
    Result := Finish;
end;

function ProtectMapping(Space: PAddressSpace; Address, Length, Protection: QWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Position: QWord;
  Finish: QWord;
  RunEnd: QWord;
  Kind: TPieceKind;
  Previous: LongWord;
begin
  if ((Address and PageOffsetMask) <> 0) or (Address = 0) or (Address >= UserSpaceLimit) or
     (Length > UserSpaceLimit - Address) then
    Exit(ErrorInvalidArgument);
  if (Protection and not QWord(MemoryRead or MemoryWrite or MemoryExecute)) <> 0 then
    Exit(ErrorInvalidArgument);
  if Length = 0 then
    Exit(ErrorNone);
  Finish := Address + RoundUpToPage(Length);
  PreviousLevel := AcquireSpinLock(Space^.Lock);
  Result := CheckCoverageLocked(Space, Address, Finish);
  ReleaseSpinLock(Space^.Lock, PreviousLevel);
  Position := Address;
  while (Result = ErrorNone) and (Position < Finish) do
  begin
    { The run is looked at again under the lock each time: the calls
      below take it themselves. }
    PreviousLevel := AcquireSpinLock(Space^.Lock);
    if FindRegionLocked(Space, Position) = nil then
    begin
      ReleaseSpinLock(Space^.Lock, PreviousLevel);
      Exit(ErrorOutOfMemory);
    end;
    RunEnd := RunEndLocked(Space, Position, Finish, Kind);
    ReleaseSpinLock(Space^.Lock, PreviousLevel);
    if Kind = PieceCommitted then
      Result := ProtectAddressRange(Space, Position, RunEnd - Position, LongWord(Protection), Previous)
    else if Protection <> MemoryNoAccess then
      Result := CommitAddressRange(Space, Position, RunEnd - Position, LongWord(Protection));
    Position := RunEnd;
  end;
end;

end.
