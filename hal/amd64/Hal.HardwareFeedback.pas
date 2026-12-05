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
  Intel's hardware feedback interface (HFI; with Thread Director its
  per-class extension): a table in memory the processor keeps current
  with each logical processor's performance and energy-efficiency
  capability (0-255), lowered when it runs hot or its power budget
  shrinks.

  - CPUID 6: EAX bit 19 says the interface exists (bit 23 Thread
    Director); EDX bits 0-1 which capabilities the table has, bits 8-11
    its size in pages less one, bits 16-31 the calling processor's row;
    ECX bits 8-15 the number of Thread Director classes.
  - The table: an 8-byte timestamp and a changed flag pair per class
    (rounded to 8 bytes), then a row per logical processor of a
    performance and an efficiency byte per class (rounded likewise).
  - IA32_HW_FEEDBACK_PTR (17Dh) takes its physical address with bit 0
    set, IA32_HW_FEEDBACK_CONFIG (17Eh) bit 0 turns it on; after each
    update the processor sets bit 26 of IA32_PACKAGE_THERM_STATUS
    (1B1h) and writes no more until that is cleared.

  One table per package, set up by the first of its processors to
  start. Class 0 (the one every thread is in without Thread Director)
  gives the capacities; updates are looked for, not interrupted for.
}
unit Hal.HardwareFeedback;

{$mode objfpc}

interface

{ Whether the processors have the interface (CPUID on the calling one). }
function HardwareFeedbackIsAvailable: Boolean;
{ On a processor as it starts: sets up its package's table if not done;
  False if it could not be. }
function StartHardwareFeedbackOnThisProcessor(PackageKey: LongWord): Boolean;
{ Row Row of the package's table: class 0's performance and efficiency
  capability. False if the package has no table. }
function ReadHardwareFeedback(PackageKey, Row: LongWord; out Performance, Efficiency: LongWord): Boolean;
{ On a processor of the package: True if the table changed since the
  last call, and lets the processor write it again. }
function TakeHardwareFeedbackUpdate: Boolean;

implementation

uses
  Memory.Layout,
  Memory.PhysicalPages,
  Kernel.Arch.Cpu;

const
  HardwareFeedbackPointerRegister = $17D;
  HardwareFeedbackConfigRegister = $17E;
  PackageThermalStatusRegister = $1B1;
  FeedbackPointerValid = 1;
  FeedbackEnable = 1;
  PackageStatusFeedbackUpdated = QWord(1) shl 26;
  PackageStatusLogBits = QWord($AAA);
  MaximumPackages = 8;

type
  TPackageTable = record
    PackageKey: LongWord;
    Table: PByte;
    RowsOffset: LongWord;
    RowSize: LongWord;
    Pages: LongWord;
  end;

var
  Tables: array[0..MaximumPackages - 1] of TPackageTable;
  TableCount: LongWord = 0;

function HardwareFeedbackIsAvailable: Boolean;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Registers);
  if Registers.Eax < 6 then
    Exit(False);
  ExecuteCpuid(6, 0, Registers);
  { It must give at least the performance capability. }
  Result := ((Registers.Eax and (1 shl 19)) <> 0) and ((Registers.Edx and 1) <> 0);
end;

function FindTable(PackageKey: LongWord): Integer;
var
  Index: LongWord;
begin
  Index := 0;
  while Index < TableCount do
  begin
    if Tables[Index].PackageKey = PackageKey then
      Exit(Index);
    Inc(Index);
  end;
  Result := -1;
end;

function RoundUpToEight(Value: LongWord): LongWord;
begin
  Result := (Value + 7) and not LongWord(7);
end;

function StartHardwareFeedbackOnThisProcessor(PackageKey: LongWord): Boolean;
var
  Registers: TCpuidResult;
  Classes: LongWord;
  Pages: LongWord;
  Physical: TPhysicalAddress;
begin
  if not HardwareFeedbackIsAvailable then
    Exit(False);
  if FindTable(PackageKey) >= 0 then
    Exit(True);
  if TableCount >= MaximumPackages then
    Exit(False);
  ExecuteCpuid(6, 0, Registers);
  Pages := ((Registers.Edx shr 8) and $F) + 1;
  Classes := 1;
  if (Registers.Eax and (1 shl 23)) <> 0 then
    Classes := (Registers.Ecx shr 8) and $FF;
  if Classes = 0 then
    Classes := 1;
  Physical := AllocateZeroedContiguousPhysicalPages(Pages, High(TPhysicalAddress), PageUsageGeneral);
  if Physical = 0 then
    Exit(False);
  Tables[TableCount].PackageKey := PackageKey;
  Tables[TableCount].Table := PByte(PhysicalToVirtual(Physical));
  Tables[TableCount].RowsOffset := RoundUpToEight(8 + Classes * 2);
  Tables[TableCount].RowSize := RoundUpToEight(Classes * 2);
  Tables[TableCount].Pages := Pages;
  { The processor writes it from now on. }
  WriteModelSpecificRegister(HardwareFeedbackPointerRegister, QWord(Physical) or FeedbackPointerValid);
  WriteModelSpecificRegister(HardwareFeedbackConfigRegister,
    ReadModelSpecificRegister(HardwareFeedbackConfigRegister) or FeedbackEnable);
  Inc(TableCount);
  Result := True;
end;

function ReadHardwareFeedback(PackageKey, Row: LongWord; out Performance, Efficiency: LongWord): Boolean;
var
  Index: Integer;
  Offset: QWord;
begin
  Performance := 0;
  Efficiency := 0;
  Index := FindTable(PackageKey);
  if Index < 0 then
    Exit(False);
  Offset := QWord(Tables[Index].RowsOffset) + QWord(Row) * Tables[Index].RowSize;
  if Offset + 2 > QWord(Tables[Index].Pages) * 4096 then
    Exit(False);
  Performance := Tables[Index].Table[Offset];
  Efficiency := Tables[Index].Table[Offset + 1];
  Result := True;
end;

function TakeHardwareFeedbackUpdate: Boolean;
var
  Status: QWord;
begin
  if TableCount = 0 then
    Exit(False);
  Status := ReadModelSpecificRegister(PackageThermalStatusRegister);
  Result := (Status and PackageStatusFeedbackUpdated) <> 0;
  { The log bits (1, 3, 5, 7, 9, 11) clear when written 0: written back
    as read so they stay; every other bit written 0 (the rest are read
    only or reserved), the update bit among them. }
  if Result then
    WriteModelSpecificRegister(PackageThermalStatusRegister, Status and PackageStatusLogBits);
end;

end.
