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
  Interrupt remapping on Intel VT-d (the ACPI DMAR table).

  Each remapping unit (DRHD) gets the same interrupt remapping table
  (4096 entries of 16 bytes): an I/O APIC entry or a message names an
  entry (its "handle") instead of a processor, and the entry holds the
  vector, the destination - a full 32-bit x2APIC id in extended
  interrupt mode (EIME, used when the local APICs are in x2APIC mode) -
  the trigger mode and the source allowed to use it (the requester id
  of the PCI function, or the I/O APIC's from the DMAR's device scope;
  SVT 1 verifies it).

  Turning it on, per unit: the invalidation queue (Hal.IntelIommuUnits,
  shared with DMA remapping; changing an entry needs the interrupt
  entry cache invalidated, which only the queue can ask), the table's
  address (SIRTP), a global interrupt entry cache invalidation waited
  for, then IRE. DMA remapping (Iommu.IntelDomains) turns translation
  on separately. Suspend to RAM resets the units: ResumeIntelRemapping
  does it all again (the table is in memory and kept).

  Entries are given out once and kept (connections are made at start
  and rarely after), each changed entry invalidated by index.
}
unit Hal.IntelRemapping;

{$mode objfpc}
{$pointermath on}

interface

{ Reads the DMAR and turns remapping on in every unit; False if there
  is none or a unit cannot remap interrupts. ExtendedIds: the local
  APICs are in x2APIC mode. }
function StartIntelRemapping(ExtendedIds: Boolean): Boolean;
procedure ResumeIntelRemapping;
{ A new entry for Vector to processor Destination from source SourceId
  (High(LongWord): unknown, not verified); returns its handle or -1. }
function AddIntelRemapEntry(Vector: Byte; Destination: LongWord; LevelTriggered: Boolean;
  SourceId: LongWord): LongInt;
{ The source id the DMAR gives the I/O APIC with this id, or
  High(LongWord). }
function IntelIoApicSourceId(IoApicId: Byte): LongWord;
function IntelRemappingUnitCount: Integer;
{ The entry for (the self test) handle Handle, as its two words. }
procedure ReadIntelRemapEntry(Handle: LongInt; out Low, High: QWord);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.Layout,
  Memory.PhysicalPages,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Arch.Cpu,
  Firmware.DmarTable,
  Hal.IntelIommuUnits;

const
  { 4096 entries (S = 11: 2^(S+1)). }
  EntrySizeField = 11;
  EntryCount = 4096;
  EntryTablePages = EntryCount * 16 div 4096;

  TableExtendedMode = QWord(1) shl 11;

  DescriptorEntryCacheIndexed = QWord(1) shl 4;

  EntryPresent = QWord(1);
  EntryLevelTriggered = QWord(1) shl 4;
  EntryVectorShift = 16;
  EntryDestinationShift = 32;
  EntryLegacyDestinationShift = 40;
  { High word: verify the source id exactly (SVT 1, SQ 0). }
  EntryVerifySource = QWord(1) shl 18;

var
  Table: PQWord = nil;
  TablePhysical: QWord = 0;
  NextEntry: LongInt = 0;
  Extended: Boolean = False;
  Started: Boolean = False;
  Lock: TSpinLock;

function EnableUnit(var TheUnit: TIntelUnit; Reset: Boolean): Boolean;
var
  TableValue: QWord;
begin
  Result := EnableIntelQueue(TheUnit, Reset);
  if not Result then
    Exit;
  TableValue := TablePhysical or EntrySizeField;
  if Extended then
    TableValue := TableValue or TableExtendedMode;
  WriteIntel64(TheUnit, RegisterIntelInterruptTable, TableValue);
  Result := RunIntelCommand(TheUnit, IntelCommandSetInterruptTable);
  if not Result then
    Exit;
  { Every cached entry thrown away. }
  QueueIntelDescriptor(TheUnit, IntelDescriptorInterruptEntryCache, 0);
  Result := WaitForIntelQueue(TheUnit) and SetIntelCommand(TheUnit, IntelCommandRemapEnable, True);
end;

function StartIntelRemapping(ExtendedIds: Boolean): Boolean;
var
  Index: Integer;
  TheUnit: PIntelUnit;
begin
  Result := False;
  InitializeSpinLock(Lock);
  Extended := ExtendedIds;
  if not FindIntelUnits then
    Exit;
  for Index := 0 to IntelUnitCount - 1 do
  begin
    TheUnit := IntelUnitAt(Index);
    if ((TheUnit^.ExtendedCapability and IntelExtendedInterruptRemapping) = 0) or
       ((TheUnit^.ExtendedCapability and IntelExtendedQueuedInvalidation) = 0) then
      Exit;
    if Extended and ((TheUnit^.ExtendedCapability and IntelExtendedInterruptMode) = 0) then
      Exit;
  end;
  TablePhysical := AllocateZeroedContiguousPhysicalPages(EntryTablePages, High(TPhysicalAddress), PageUsageGeneral);
  if TablePhysical = 0 then
    Exit;
  Table := PQWord(PhysicalToVirtual(TablePhysical));
  for Index := 0 to IntelUnitCount - 1 do
    if not EnableUnit(IntelUnitAt(Index)^, False) then
      Exit;
  Started := True;
  Result := True;
end;

procedure ResumeIntelRemapping;
var
  Index: Integer;
begin
  if not Started then
    Exit;
  for Index := 0 to IntelUnitCount - 1 do
    EnableUnit(IntelUnitAt(Index)^, True);
end;

function AddIntelRemapEntry(Vector: Byte; Destination: LongWord; LevelTriggered: Boolean;
  SourceId: LongWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Low: QWord;
  High: QWord;
  Index: Integer;
begin
  PreviousLevel := AcquireSpinLock(Lock);
  Result := -1;
  if NextEntry < EntryCount then
  begin
    Result := NextEntry;
    Inc(NextEntry);
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if Result < 0 then
    Exit;
  Low := EntryPresent or (QWord(Vector) shl EntryVectorShift);
  if LevelTriggered then
    Low := Low or EntryLevelTriggered;
  if Extended then
    Low := Low or (QWord(Destination) shl EntryDestinationShift)
  else
    Low := Low or (QWord(Destination and $FF) shl EntryLegacyDestinationShift);
  High := 0;
  if SourceId <= $FFFF then
    High := EntryVerifySource or SourceId;
  Table[Result * 2 + 1] := High;
  FullMemoryBarrier;
  Table[Result * 2] := Low;
  FullMemoryBarrier;
  for Index := 0 to IntelUnitCount - 1 do
  begin
    QueueIntelDescriptor(IntelUnitAt(Index)^, IntelDescriptorInterruptEntryCache or DescriptorEntryCacheIndexed or
      (QWord(Result) shl 32), 0);
    WaitForIntelQueue(IntelUnitAt(Index)^);
  end;
end;

function IntelIoApicSourceId(IoApicId: Byte): LongWord;
var
  Found: LongInt;
begin
  Found := DmarSpecialSourceId(IntelDmar^, DmarScopeIoApic, IoApicId);
  if Found < 0 then
    Exit(High(LongWord));
  Result := LongWord(Found);
end;

function IntelRemappingUnitCount: Integer;
begin
  Result := IntelUnitCount;
end;

procedure ReadIntelRemapEntry(Handle: LongInt; out Low, High: QWord);
begin
  Low := 0;
  High := 0;
  if (Table = nil) or (Handle < 0) or (Handle >= EntryCount) then
    Exit;
  Low := Table[Handle * 2];
  High := Table[Handle * 2 + 1];
end;

end.
