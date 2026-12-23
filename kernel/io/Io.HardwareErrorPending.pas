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
  Hardware errors heard where nothing may be locked: the machine check
  handler (which interrupts anything, a spin lock's holder included), the
  NMI a firmware error source raises, the corrected error interrupts.
  They put the registers they read into a slot of a fixed array with
  atomic operations only - no lock, no heap, no event - and the hardware
  errors thread (Io.HardwareErrorService) takes them out in the order
  they were put in, decodes them and makes the records. Linux does the
  same with its lock-free gen_pool of struct mce and irq_work
  (arch/x86/kernel/cpu/mce/genpool.c).

  A slot is Free, Writing (one producer claimed it) or Ready. A full
  array counts the entry as dropped. Plain Pascal (host test).
}
unit Io.HardwareErrorPending;

{$mode objfpc}

interface

const
  PendingHardwareErrorSlots = 64;
  PendingHardwareErrorWords = 16;

  { TPendingHardwareError.Kind: which decoder makes its record. }
  PendingKindMachineCheck = 1;
  PendingKindFirmwareSource = 2;
  PendingKindPciExpress = 3;

type
  TPendingHardwareError = record
    Kind: LongWord;
    Processor: LongWord;
    TimeNanoseconds: QWord;
    { The producer's registers (each kind says which). }
    Words: array[0..PendingHardwareErrorWords - 1] of QWord;
  end;
  PPendingHardwareError = ^TPendingHardwareError;

{ Any level, from any context: True if it was put in (False: full, and
  counted as dropped). }
function PutPendingHardwareError(constref Entry: TPendingHardwareError): Boolean;
{ The oldest ready entry into Entry, and its slot freed: False if none.
  One consumer at a time (the hardware errors thread). }
function TakePendingHardwareError(out Entry: TPendingHardwareError): Boolean;
function PendingHardwareErrorsDropped: QWord;
{ True while some entry is ready (cheap: one read). }
function HardwareErrorsArePending: Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic;

const
  SlotFree = 0;
  SlotWriting = 1;
  SlotReady = 2;

type
  TPendingSlot = record
    State: PtrUInt;
    { The order it was put in. }
    Ticket: Int64;
    Entry: TPendingHardwareError;
  end;

var
  Slots: array[0..PendingHardwareErrorSlots - 1] of TPendingSlot;
  NextTicket: Int64 = 0;
  ReadyCount: Int64 = 0;
  DroppedCount: Int64 = 0;

function PutPendingHardwareError(constref Entry: TPendingHardwareError): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to PendingHardwareErrorSlots - 1 do
    if (Slots[Index].State = SlotFree) and
       (AtomicCompareExchange(Slots[Index].State, SlotWriting, SlotFree) = SlotFree) then
    begin
      Slots[Index].Ticket := AtomicIncrement(NextTicket);
      Slots[Index].Entry := Entry;
      FullMemoryBarrier;
      AtomicStore(Slots[Index].State, SlotReady);
      AtomicIncrement(ReadyCount);
      Exit(True);
    end;
  AtomicIncrement(DroppedCount);
  Result := False;
end;

function TakePendingHardwareError(out Entry: TPendingHardwareError): Boolean;
var
  Index: Integer;
  Oldest: Integer;
begin
  Oldest := -1;
  for Index := 0 to PendingHardwareErrorSlots - 1 do
    if AtomicLoad(Slots[Index].State) = SlotReady then
      if (Oldest < 0) or (Slots[Index].Ticket < Slots[Oldest].Ticket) then
        Oldest := Index;
  if Oldest < 0 then
  begin
    ZeroMemory(@Entry, SizeOf(Entry));
    Exit(False);
  end;
  Entry := Slots[Oldest].Entry;
  AtomicDecrement(ReadyCount);
  FullMemoryBarrier;
  AtomicStore(Slots[Oldest].State, SlotFree);
  Result := True;
end;

function PendingHardwareErrorsDropped: QWord;
begin
  Result := QWord(DroppedCount);
end;

function HardwareErrorsArePending: Boolean;
begin
  Result := ReadyCount > 0;
end;

end.
