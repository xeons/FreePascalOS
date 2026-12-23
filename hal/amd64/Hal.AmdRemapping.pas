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
  Interrupt remapping on AMD-Vi (the ACPI IVRS table).

  An AMD IOMMU looks each interrupt up by its source: the device table
  (Hal.AmdIommuUnits, shared with DMA remapping) gives each source an
  interrupt remapping table of its own (here 256 entries of 16 bytes,
  one page), and a message's data (an I/O APIC entry's vector field) is
  the index in it. Entries are the 128-bit kind (GAEn), whose
  destination is 32 bits wide with XTEn (the local APICs in x2APIC
  mode: what reaches ids above 255). Only the interrupt half of a
  device table entry is written here (IV, IntCtl remapped, the table);
  the IVRS's pass-through settings stay in it. A source without an
  entry passes its interrupts through unchanged.

  Changes are told to the IOMMUs through their command buffers
  (INVALIDATE_DEVTAB_ENTRY, INVALIDATE_INTERRUPT_TABLE) and waited for.
  The I/O APICs' requester ids come from the IVHD's special device
  entries. Suspend to RAM resets the IOMMUs: ResumeAmdRemapping turns
  them on again (the tables are in memory and kept).
}
unit Hal.AmdRemapping;

{$mode objfpc}
{$pointermath on}

interface

{ Reads the IVRS and turns the IOMMUs on for interrupts; False if there
  is none, or x2APIC ids are needed and an IOMMU cannot give them. }
function StartAmdRemapping(ExtendedIds: Boolean): Boolean;
procedure ResumeAmdRemapping;
{ An entry of source SourceId's table for Vector to processor
  Destination: index Preferred if it is free or already says the same,
  else the first free one; returns its index or -1. }
function AddAmdRemapEntry(SourceId: LongWord; Vector: Byte; Destination: LongWord; Preferred: LongInt): LongInt;
{ The requester id the IVRS gives the I/O APIC with this id, or
  High(LongWord). }
function AmdIoApicSourceId(IoApicId: Byte): LongWord;
function AmdRemappingUnitCount: Integer;
{ For the self test: the entry Index of SourceId's table. }
procedure ReadAmdRemapEntry(SourceId: LongWord; Index: LongInt; out Low, High: QWord);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Arch.Cpu,
  Firmware.IvrsTable,
  Hal.AmdIommuUnits;

const
  EntriesPerTable = 256;
  TableLengthField = 8;

  { The device table entry's third word. }
  EntryInterruptRemapped = QWord(2) shl 60;

  RemapEnable = QWord(1);
  DestinationLowShift = 8;
  DestinationHighShift = 56;

type
  TEntryBits = array[0..EntriesPerTable div 64 - 1] of QWord;

var
  SourceLimit: LongWord = 0;
  { Each source's table (made when first needed) and its entries in use,
    a bit per entry. }
  Tables: ^PQWord = nil;
  UsedEntries: ^TEntryBits = nil;
  Lock: TSpinLock;

function StartAmdRemapping(ExtendedIds: Boolean): Boolean;
begin
  Result := False;
  InitializeSpinLock(Lock);
  if not StartAmdIommus(True, ExtendedIds, False) then
    Exit;
  SourceLimit := AmdDeviceIdLimit;
  Tables := AllocateZeroedKernelMemory(QWord(SourceLimit) * SizeOf(PQWord));
  UsedEntries := AllocateZeroedKernelMemory(QWord(SourceLimit) * SizeOf(TEntryBits));
  Result := (Tables <> nil) and (UsedEntries <> nil);
end;

procedure ResumeAmdRemapping;
begin
  ResumeAmdIommus;
end;

{ SourceId's table, made (and named in its device table entry) the
  first time. }
function TableOf(SourceId: LongWord; out Made: Boolean; out Physical: QWord): PQWord;
begin
  Made := False;
  Physical := 0;
  Result := Tables[SourceId];
  if Result <> nil then
    Exit;
  Physical := AllocateZeroedPhysicalPage(PageUsageGeneral);
  if Physical = 0 then
    Exit;
  Result := PQWord(PhysicalToVirtual(Physical));
  Tables[SourceId] := Result;
  Made := True;
end;

function EntryIsUsed(SourceId: LongWord; Index: LongInt): Boolean;
begin
  Result := (UsedEntries[SourceId][Index div 64] and (QWord(1) shl (Index mod 64))) <> 0;
end;

function EntryLow(Destination: LongWord): QWord;
begin
  Result := RemapEnable or (QWord(Destination and $FFFFFF) shl DestinationLowShift);
end;

function EntryHigh(Vector: Byte; Destination: LongWord): QWord;
begin
  Result := Vector or (QWord(Destination shr 24) shl DestinationHighShift);
end;

function AddAmdRemapEntry(SourceId: LongWord; Vector: Byte; Destination: LongWord; Preferred: LongInt): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Table: PQWord;
  Low: QWord;
  High: QWord;
  Index: LongInt;
  Made: Boolean;
  Physical: QWord;
begin
  Result := -1;
  if (Tables = nil) or (SourceId >= SourceLimit) then
    Exit;
  Low := EntryLow(Destination);
  High := EntryHigh(Vector, Destination);
  PreviousLevel := AcquireSpinLock(Lock);
  Table := TableOf(SourceId, Made, Physical);
  if Table <> nil then
  begin
    if (Preferred >= 0) and (Preferred < EntriesPerTable) and
       (not EntryIsUsed(SourceId, Preferred) or
        ((Table[Preferred * 2] = Low) and (Table[Preferred * 2 + 1] = High))) then
      Result := Preferred
    else
      for Index := 0 to EntriesPerTable - 1 do
        if not EntryIsUsed(SourceId, Index) then
        begin
          Result := Index;
          Break;
        end;
    if Result >= 0 then
      UsedEntries[SourceId][Result div 64] := UsedEntries[SourceId][Result div 64] or
        (QWord(1) shl (Result mod 64));
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if Result < 0 then
    Exit;
  Table[Result * 2 + 1] := High;
  FullMemoryBarrier;
  Table[Result * 2] := Low;
  FullMemoryBarrier;
  if Made then
    SetAmdInterruptEntry(SourceId, AmdEntryInterruptValid or (QWord(TableLengthField) shl 1) or Physical or
      EntryInterruptRemapped)
  else
    InvalidateAmdDevice(SourceId, True);
end;

function AmdIoApicSourceId(IoApicId: Byte): LongWord;
var
  Found: LongInt;
begin
  Found := IvrsSpecialDeviceId(AmdIvrs^, IvrsSpecialIoApic, IoApicId);
  if Found < 0 then
    Exit(High(LongWord));
  Result := LongWord(Found);
end;

function AmdRemappingUnitCount: Integer;
begin
  Result := AmdIommuCount;
end;

procedure ReadAmdRemapEntry(SourceId: LongWord; Index: LongInt; out Low, High: QWord);
begin
  Low := 0;
  High := 0;
  if (Tables = nil) or (SourceId >= SourceLimit) or (Tables[SourceId] = nil) or (Index < 0) or
     (Index >= EntriesPerTable) then
    Exit;
  Low := Tables[SourceId][Index * 2];
  High := Tables[SourceId][Index * 2 + 1];
end;

end.
