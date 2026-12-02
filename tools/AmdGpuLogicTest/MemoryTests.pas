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
  AmdGpu.PageTables (entries of GMC 10 and 12 against values worked out
  from Linux's AMDGPU_PTE_* and AMDGPU_PDE_* macros, the level indexes,
  fragments), AmdGpu.InterruptRing (the IH's pointers, overflow, an
  entry decoded), AmdGpu.RingBuffer (room, wrap, padding, the doorbell's
  64-bit write pointer) and AmdGpu.RegisterTypes (fields).
}
unit MemoryTests;

{$mode objfpc}

interface

procedure RunPageTableTests;
procedure RunRingTests;
procedure RunRegisterTests;

implementation

uses
  AmdTestSupport,
  AmdGpu.PageTables,
  AmdGpu.InterruptRing,
  AmdGpu.RingBuffer,
  AmdGpu.RegisterTypes,
  AmdGpu.Reg.Nbio23;

procedure RunPageTableTests;
var
  Attributes: TAmdPageAttributes;
  Fragment: Byte;
  FragmentEnd: QWord;
begin
  FillChar(Attributes, SizeOf(Attributes), 0);
  Attributes.Readable := True;
  Attributes.Writeable := True;
  Attributes.Fragment := 9;
  Attributes.MemoryType := AmdMemoryTypeNonCoherent;
  CheckNumber(MakePageTableEntry(PageTablesGmc10, $12345000, Attributes), $123454E1, 'GMC 10 VRAM PTE, 2 MiB fragment');
  CheckNumber(MakePageTableEntry(PageTablesGmc12, $12345000, Attributes), QWord($80000000123454E1),
    'GMC 12 VRAM PTE (is-PTE bit)');
  Attributes.MemoryType := AmdMemoryTypeUncached;
  CheckNumber(MakePageTableEntry(PageTablesGmc10, $12345FFF, Attributes), QWord($00030000123454E1),
    'GMC 10 uncached, the address''s low bits dropped');
  CheckNumber(MakePageTableEntry(PageTablesGmc12, $12345000, Attributes), QWord($80C00000123454E1),
    'GMC 12 uncached');
  CheckNumber(MakeGartEntry(PageTablesGmc10, $ABCDE000), QWord($00030000ABCDE077), 'GMC 10 GART entry');
  CheckNumber(MakeGartEntry(PageTablesGmc12, $ABCDE000), QWord($80C00000ABCDE077), 'GMC 12 GART entry');
  CheckNumber(GetMemoryType(PageTablesGmc12, MakeGartEntry(PageTablesGmc12, 0)), AmdMemoryTypeUncached,
    'GMC 12 memory type read back');
  Attributes.PartiallyResident := True;
  Check((MakePageTableEntry(PageTablesGmc10, 0, Attributes) and AmdPteValid) = 0, 'a PRT page is not valid');
  Check((MakePageTableEntry(PageTablesGmc10, 0, Attributes) and AmdPtePrtGmc10) <> 0, 'GMC 10 PRT bit');
  Check((MakePageTableEntry(PageTablesGmc12, 0, Attributes) and AmdPtePrtGmc12) <> 0, 'GMC 12 PRT bit');

  CheckNumber(MakePageDirectoryEntry(PageTablesGmc10, PageLevelPdb2, $40001000, False, False, True), $40001001,
    'GMC 10 root PDE');
  CheckNumber(MakePageDirectoryEntry(PageTablesGmc10, PageLevelPdb1, $40001000, False, False, True),
    QWord($4800000040001001), 'GMC 10 PDB1 with the block fragment size');
  CheckNumber(MakePageDirectoryEntry(PageTablesGmc12, PageLevelPdb1, $40001000, False, False, True),
    QWord($2400000040001001), 'GMC 12 PDB1 with the block fragment size');
  CheckNumber(MakePageDirectoryEntry(PageTablesGmc10, PageLevelPdb0, $40001000, False, False, True),
    QWord($0100000040001001), 'GMC 10 PDB0: translate further');
  CheckNumber(MakePageDirectoryEntry(PageTablesGmc12, PageLevelPdb0, $40001000, False, False, True), $40001001,
    'GMC 12 PDB0');
  CheckNumber(MakePageDirectoryEntry(PageTablesGmc10, PageLevelPdb1, $40200000, False, True, False),
    QWord($0040000040200001), 'GMC 10 PDE acting as a PTE');
  CheckNumber(MakePageDirectoryEntry(PageTablesGmc10, PageLevelPdb0, $40200000, False, True, True), $40200001,
    'GMC 10 PDB0 PTE bit cleared in translate-further mode');
  CheckNumber(MakePageDirectoryEntry(PageTablesGmc12, PageLevelPdb2, $1000, True, False, False), $1003,
    'a PDE in system memory');

  CheckNumber(PageTableIndex(QWord($00007FFFFFFFF000), PageLevelPdb2), 255, 'PDB2 index of the top user page');
  CheckNumber(PageTableIndex(QWord($00007FFFFFFFF000), PageLevelPtb), 511, 'PTB index of the top user page');
  CheckNumber(PageTableIndex($40201000, PageLevelPdb0), 1, 'PDB0 index');
  CheckNumber(PageTableIndex($40201000, PageLevelPdb1), 1, 'PDB1 index');
  CheckNumber(PageTableEntrySpan(PageLevelPdb0), 2 * 1024 * 1024, 'a PDB0 entry covers 2 MiB');
  CheckNumber(PageTableEntrySpan(PageLevelPdb2), QWord(512) * 1024 * 1024 * 1024, 'a PDB2 entry covers 512 GiB');

  LargestFragment(0, 1024, 31, Fragment, FragmentEnd);
  Check((Fragment = 10) and (FragmentEnd = 1024), 'fragment of pages 0-1024');
  LargestFragment(3, 100, 31, Fragment, FragmentEnd);
  Check((Fragment = 0) and (FragmentEnd = 4), 'fragment of an odd start');
  LargestFragment(512, 2048, 9, Fragment, FragmentEnd);
  Check((Fragment = 9) and (FragmentEnd = 2048), 'fragment capped at the maximum');
  LargestFragment(512, 700, 31, Fragment, FragmentEnd);
  Check((Fragment = 7) and (FragmentEnd = 640), 'fragment limited by the size');
end;

procedure RunRingTests;
var
  Ring: array[0..1023] of LongWord;
  Entry: TAmdInterruptEntry;
  WriteOffset: LongWord;
  RestartAt: LongWord;
  Overflowed: Boolean;
  Next: LongWord;
  CommandRing: TAmdRingState;
  Index: LongWord;
begin
  Check(InterruptRingSizeIsValid(65536), '64 KiB IH ring');
  Check(not InterruptRingSizeIsValid(65536 + 4096), 'not a power of two');
  CheckNumber(InterruptRingSizeField(65536), 14, 'RB_SIZE of 64 KiB');
  CheckNumber(InterruptRingSizeField(4096), 10, 'RB_SIZE of 4 KiB');
  ReadInterruptWritePointer($100, 4096, WriteOffset, Overflowed, RestartAt);
  Check((WriteOffset = $100) and not Overflowed, 'write pointer without overflow');
  ReadInterruptWritePointer($1100 or AmdInterruptWriteOverflow, 4096, WriteOffset, Overflowed, RestartAt);
  Check(Overflowed and (WriteOffset = $100) and (RestartAt = $120), 'overflow: restart after the write pointer');
  ReadInterruptWritePointer($FE0 or AmdInterruptWriteOverflow, 4096, WriteOffset, Overflowed, RestartAt);
  CheckNumber(RestartAt, 0, 'overflow at the ring''s end restarts at 0');
  CheckNumber(InterruptEntriesPending($FE0, $20, 4096), 2, 'entries pending across the wrap');
  CheckNumber(InterruptEntriesPending($40, $40, 4096), 0, 'nothing pending');

  FillChar(Ring, SizeOf(Ring), 0);
  Ring[1016] := $8A032A14;  { VMID 10 from the source, ring 3, source 42, client GRBM_CP }
  Ring[1017] := $89ABCDEF;
  Ring[1018] := $80001234;
  Ring[1019] := $00058001;
  Ring[1020] := 11;
  Ring[1023] := 44;
  Next := DecodeInterruptEntry(@Ring[0], 4096, 4064, Entry);
  CheckNumber(Entry.Client, AmdInterruptClientGrbmCp, 'entry client');
  CheckNumber(Entry.Source, $2A, 'entry source');
  CheckNumber(Entry.Ring, 3, 'entry ring');
  CheckNumber(Entry.Vmid, 10, 'entry VMID');
  Check(Entry.VmidFromSource and Entry.TimestampFromSource, 'entry flags');
  CheckNumber(Entry.Timestamp, QWord($123489ABCDEF), 'entry timestamp');
  CheckNumber(Entry.Pasid, $8001, 'entry PASID');
  CheckNumber(Entry.Node, 5, 'entry node');
  Check((Entry.Data[0] = 11) and (Entry.Data[3] = 44), 'entry data');
  CheckNumber(Next, 0, 'the read pointer wraps');

  { A command ring of 256 dwords. }
  InitializeRingState(CommandRing, 256, 7);
  CheckNumber(RingRoom(CommandRing), 255, 'an empty ring''s room');
  for Index := 1 to 250 do
    RingAdvance(CommandRing, 1);
  CheckNumber(RingRoom(CommandRing), 5, 'room after 250 dwords');
  RingConsumed(CommandRing, 250);
  CheckNumber(RingRoom(CommandRing), 255, 'room after the engine read them');
  CheckNumber(RingPaddingToAlign(CommandRing), 6, 'padding to an 8-dword boundary');
  RingAdvance(CommandRing, RingPaddingToAlign(CommandRing));
  CheckNumber(CommandRing.WritePointer, 256, 'the 64-bit write pointer runs on past the ring''s size');
  CheckNumber(RingSlot(CommandRing, CommandRing.WritePointer), 0, 'and the slot wraps');
  CheckNumber(RingSlot(CommandRing, CommandRing.WritePointer + 5), 5, 'slot 5 after the wrap');
  CheckNumber(RingRoom(CommandRing), 249, 'six dwords not read yet');
  RingSetHardwareReadPointer(CommandRing, 254);
  CheckNumber(CommandRing.ReadPointer, 254, 'the engine''s wrapped read pointer, two dwords behind');
  RingSetHardwareReadPointer(CommandRing, 0);
  CheckNumber(CommandRing.ReadPointer, 256, 'the engine caught up across the wrap');
  Check(not RingFits(CommandRing, 256), 'never the whole ring');
  Check(RingFits(CommandRing, 255), 'a ring less one dword');
end;

procedure RunRegisterTests;
var
  Value: LongWord;
begin
  Value := SetRegisterField(0, FieldRccConfigMemsizeConfigMemsize, 12288);
  CheckNumber(GetRegisterField(Value, FieldRccConfigMemsizeConfigMemsize), 12288, 'memory size field');
  CheckNumber(RegRccConfigMemsize.Offset, $00C3, 'RCC_CONFIG_MEMSIZE offset (generated)');
  CheckNumber(RegRccConfigMemsize.Segment, 2, 'RCC_CONFIG_MEMSIZE segment (generated)');
end;

end.
