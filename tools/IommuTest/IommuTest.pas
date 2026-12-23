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
  Host test of DMA remapping's pure parts (make iommu-test):
  - the IVRS reader on the Framework 16's own table
    (framework16-ivrs.dat: one IOMMU listed as blocks 10h, 11h and 40h,
    of which only the 40h one may be taken; devices 0003-FFFE, the
    alias range FF00-FFFF using 00A5, the I/O APICs 21h and 22h, the
    HPET, four ACPI-named UARTs, the DMA protection bit) and on a made
    table with memory definitions, extended and alias entries;
  - the DMAR reader on a made table shaped like an Alder Lake laptop's
    (a graphics unit, an include-all unit with I/O APIC and HPET
    scopes, a reserved region for the graphics' stolen memory, the
    opt-in flag);
  - the device address allocator: top-down, below a limit, alignment,
    boundaries, reservations joined, exact frees only, exhaustion;
  - the page tables of both formats: the entries' bit values, 2 MiB
    pages and cutting them, refusing to map over a mapping and undoing
    a half-made mapping, and translation.

  Prints every failed check; exits with 1 if there was one.
}
program IommuTest;

{$mode objfpc}
{$pointermath on}

uses
  SysUtils,
  Classes,
  Firmware.IvrsTable,
  Firmware.DmarTable,
  Io.IovaAllocator,
  Iommu.PageTables;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('IOMMU TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: QWord; const What: string);
begin
  Check(Actual = Expected, What + ' is 0x' + IntToHex(Actual, 1) + ', expected 0x' + IntToHex(Expected, 1));
end;

function LoadFile(const Name: string; out Bytes: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Bytes := nil;
  Result := FileExists(Name);
  if not Result then
    Exit;
  Stream := TFileStream.Create(Name, fmOpenRead);
  try
    SetLength(Bytes, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Bytes[0], Stream.Size);
  finally
    Stream.Free;
  end;
end;

{ --- IVRS ------------------------------------------------------------------------ }

procedure TestFrameworkIvrs;
var
  Bytes: TBytes;
  Info: TIvrsInformation;
  Settings: Byte;
  Index: Integer;
  FoundUart: Integer;
begin
  if not LoadFile(ExtractFilePath(ParamStr(0)) + '../../tools/IommuTest/framework16-ivrs.dat', Bytes) and
     not LoadFile('tools/IommuTest/framework16-ivrs.dat', Bytes) then
  begin
    Check(False, 'framework16-ivrs.dat found');
    Exit;
  end;
  Check(ParseIvrs(@Bytes[0], Length(Bytes), Info), 'the Framework IVRS is read');
  CheckNumber(Info.TargetBlockType, $40, 'Framework: the block type taken');
  CheckNumber(Info.UnitCount, 1, 'Framework: IOMMUs (each listed three times)');
  CheckNumber(Info.Units[0].RegisterBase, $C0200000, 'Framework: register base');
  CheckNumber(Info.Units[0].DeviceId, $0002, 'Framework: the IOMMU''s own function');
  CheckNumber(Info.Units[0].CapabilityOffset, $40, 'Framework: capability offset');
  CheckNumber(Info.Units[0].Flags, $30, 'Framework: IVHD flags (IOTLB, coherent)');
  CheckNumber(Info.Units[0].ExtendedFeatures, QWord($246577EFA2054ADA), 'Framework: EFR image');
  Check((Info.Info and IvrsInfoDmaProtection) <> 0, 'Framework: the platform protected DMA (IVinfo bit 1)');
  Check((Info.Info and IvrsInfoExtendedFeatures) <> 0, 'Framework: EFRSup');
  CheckNumber(Info.LastDeviceId, $FFFF, 'Framework: last device id');
  Check(IvrsSettingsOf(Info, $0003, Settings), 'Framework: 00:00.3 is covered');
  Check(IvrsSettingsOf(Info, $0400, Settings), 'Framework: 04:00.0 is covered');
  Check(not IvrsSettingsOf(Info, $0001, Settings) or (IvrsSpecialDeviceId(Info, IvrsSpecialIoApic, $22) = 1),
    'Framework: 00:00.1 only as the I/O APIC 22h');
  CheckNumber(IvrsUnitOf(Info, $0400), 0, 'Framework: 04:00.0 is behind IOMMU 0');
  CheckNumber(QWord(IvrsAliasOf(Info, $FF00)), $A5, 'Framework: FF00 uses 00A5');
  CheckNumber(QWord(IvrsAliasOf(Info, $FFFF)), $A5, 'Framework: FFFF uses 00A5');
  Check(IvrsAliasOf(Info, $0400) = NoIvrsAlias, 'Framework: 04:00.0 has no alias');
  CheckNumber(QWord(IvrsSpecialDeviceId(Info, IvrsSpecialIoApic, $21)), $A0, 'Framework: I/O APIC 21h is 00:14.0');
  CheckNumber(QWord(IvrsSpecialDeviceId(Info, IvrsSpecialIoApic, $22)), $01, 'Framework: I/O APIC 22h is 00:00.1');
  CheckNumber(QWord(IvrsSpecialDeviceId(Info, IvrsSpecialHpet, 0)), $A0, 'Framework: HPET 0 is 00:14.0');
  CheckNumber(Info.SpecialCount, 3, 'Framework: special devices of the 40h block only');
  Check(IvrsSettingsOf(Info, $00A0, Settings) and (Settings = $D7),
    'Framework: 00:14.0 has the I/O APIC''s settings (INIT, ExtInt, NMI, SysMgt, LINT0/1 pass)');
  CheckNumber(Info.AcpiDeviceCount, 4, 'Framework: ACPI-named devices');
  FoundUart := 0;
  for Index := 0 to Info.AcpiDeviceCount - 1 do
    if (StrPas(@Info.AcpiDevices[Index].HardwareId[0]) = 'AMDI0020') and (Info.AcpiDevices[Index].DeviceId = $A5) and
       (Pos('\_SB.FUR', StrPas(@Info.AcpiDevices[Index].UniqueId[0])) = 1) then
      Inc(FoundUart);
  CheckNumber(FoundUart, 4, 'Framework: the UARTs AMDI0020 \_SB.FURn on 00A5');
  CheckNumber(Info.MemoryDefinitionCount, 0, 'Framework: memory definitions');
  CheckNumber(Info.Dropped, 0, 'Framework: nothing dropped');
end;

procedure Put16(var Bytes: TBytes; Offset: Integer; Value: Word);
begin
  Bytes[Offset] := Value and $FF;
  Bytes[Offset + 1] := Value shr 8;
end;

procedure Put32(var Bytes: TBytes; Offset: Integer; Value: LongWord);
begin
  Put16(Bytes, Offset, Value and $FFFF);
  Put16(Bytes, Offset + 2, Value shr 16);
end;

procedure Put64(var Bytes: TBytes; Offset: Integer; Value: QWord);
begin
  Put32(Bytes, Offset, Value and $FFFFFFFF);
  Put32(Bytes, Offset + 4, Value shr 32);
end;

procedure TestMadeIvrs;
var
  Bytes: TBytes;
  Info: TIvrsInformation;
  Offset: Integer;
  Settings: Byte;
begin
  SetLength(Bytes, 48 + 24 + 32 + 32 + 32 + 32);
  FillChar(Bytes[0], Length(Bytes), 0);
  Move(PChar('IVRS')^, Bytes[0], 4);
  Put32(Bytes, 4, Length(Bytes));
  Put32(Bytes, 36, $00203041);
  { A type 10h block: select 00:08.0, extended select 00:10.0 (ext
    data 5), alias 01:00.0 -> 00:1E.0, a range 02:00.0-02:1F.7, pad. }
  Offset := 48;
  Bytes[Offset] := $10;
  Bytes[Offset + 1] := $20;
  Put16(Bytes, Offset + 2, 24 + 32);
  Put16(Bytes, Offset + 4, $0002);
  Put16(Bytes, Offset + 6, $40);
  Put64(Bytes, Offset + 8, $FEB80000);
  Offset := Offset + 24;
  Bytes[Offset] := $02; Put16(Bytes, Offset + 1, $0040); Bytes[Offset + 3] := $00;
  Bytes[Offset + 4] := $46; Put16(Bytes, Offset + 5, $0080); Bytes[Offset + 7] := $01; Put32(Bytes, Offset + 8, 5);
  Bytes[Offset + 12] := $42; Put16(Bytes, Offset + 13, $0100); Put16(Bytes, Offset + 17, $00F0);
  Bytes[Offset + 20] := $03; Put16(Bytes, Offset + 21, $0200);
  Bytes[Offset + 24] := $04; Put16(Bytes, Offset + 25, $02FF);
  Bytes[Offset + 28] := $00;
  Offset := Offset + 32;
  { IVMD 21h: 00:08.0 reaches 0xC0000-0xDFFFF read and write (unity);
    22h: 02:00.0-02:01.7 exclusion range at 0x1000000. }
  Bytes[Offset] := $21; Bytes[Offset + 1] := IvmdFlagUnity or IvmdFlagRead or IvmdFlagWrite;
  Put16(Bytes, Offset + 2, 32); Put16(Bytes, Offset + 4, $0040);
  Put64(Bytes, Offset + 16, $C0000); Put64(Bytes, Offset + 24, $20000);
  Offset := Offset + 32;
  Bytes[Offset] := $22; Bytes[Offset + 1] := IvmdFlagExclusionRange;
  Put16(Bytes, Offset + 2, 32); Put16(Bytes, Offset + 4, $0200); Put16(Bytes, Offset + 6, $020F);
  Put64(Bytes, Offset + 16, $1000000); Put64(Bytes, Offset + 24, $100000);
  Offset := Offset + 32;
  { An IVHD of an unknown type, stepped over. }
  Bytes[Offset] := $50; Put16(Bytes, Offset + 2, 32);
  Check(ParseIvrs(@Bytes[0], Length(Bytes), Info), 'made IVRS read');
  CheckNumber(Info.UnitCount, 1, 'made IVRS: IOMMUs');
  CheckNumber(Info.TargetBlockType, $10, 'made IVRS: block type');
  CheckNumber(Info.LastDeviceId, $02FF, 'made IVRS: last device id (the range end)');
  Check(IvrsSettingsOf(Info, $0040, Settings), 'made IVRS: select');
  Check(IvrsSettingsOf(Info, $0080, Settings) and (Settings = 1), 'made IVRS: extended select and its settings');
  CheckNumber(Info.Ranges[1].ExtendedSettings, 5, 'made IVRS: extended data');
  CheckNumber(QWord(IvrsAliasOf(Info, $0100)), $F0, 'made IVRS: alias');
  Check(IvrsSettingsOf(Info, $00F0, Settings), 'made IVRS: the alias target is covered too');
  Check(IvrsSettingsOf(Info, $0237, Settings), 'made IVRS: inside the range');
  Check(not IvrsSettingsOf(Info, $0300, Settings), 'made IVRS: past the range');
  CheckNumber(Info.MemoryDefinitionCount, 2, 'made IVRS: memory definitions');
  CheckNumber(Info.MemoryDefinitions[0].First, $40, 'made IVRS: IVMD 21h device');
  CheckNumber(Info.MemoryDefinitions[0].Start, $C0000, 'made IVRS: IVMD 21h start');
  CheckNumber(Info.MemoryDefinitions[0].Length, $20000, 'made IVRS: IVMD 21h length');
  CheckNumber(Info.MemoryDefinitions[1].Last, $020F, 'made IVRS: IVMD 22h last device');
  CheckNumber(Info.MemoryDefinitions[1].Flags, IvmdFlagExclusionRange, 'made IVRS: IVMD 22h flags');
  Check(not ParseIvrs(@Bytes[0], 40, Info), 'a short IVRS is refused');
end;

{ --- DMAR ------------------------------------------------------------------------- }

procedure TestMadeDmar;
var
  Bytes: TBytes;
  Info: TDmarInformation;
  Offset: Integer;
begin
  SetLength(Bytes, 48 + 24 + 32 + 32 + 16);
  FillChar(Bytes[0], Length(Bytes), 0);
  Move(PChar('DMAR')^, Bytes[0], 4);
  Put32(Bytes, 4, Length(Bytes));
  Bytes[36] := 38;
  Bytes[37] := DmarFlagInterruptRemapping or DmarFlagX2ApicOptOut or DmarFlagDmaControlOptIn;
  { DRHD for 00:02.0. }
  Offset := 48;
  Put16(Bytes, Offset, 0); Put16(Bytes, Offset + 2, 24);
  Put64(Bytes, Offset + 8, $FED90000);
  Bytes[Offset + 16] := DmarScopeEndpoint; Bytes[Offset + 17] := 8; Bytes[Offset + 21] := 0;
  Bytes[Offset + 22] := 2; Bytes[Offset + 23] := 0;
  { DRHD include-all with the I/O APIC 2 at 00:1E.7 and HPET 0 at 00:1E.6. }
  Offset := Offset + 24;
  Put16(Bytes, Offset, 0); Put16(Bytes, Offset + 2, 32); Bytes[Offset + 4] := DmarUnitIncludesAll;
  Put64(Bytes, Offset + 8, $FED91000);
  Bytes[Offset + 16] := DmarScopeIoApic; Bytes[Offset + 17] := 8; Bytes[Offset + 20] := 2;
  Bytes[Offset + 21] := 0; Bytes[Offset + 22] := $1E; Bytes[Offset + 23] := 7;
  Bytes[Offset + 24] := DmarScopeHpet; Bytes[Offset + 25] := 8; Bytes[Offset + 28] := 0;
  Bytes[Offset + 29] := 0; Bytes[Offset + 30] := $1E; Bytes[Offset + 31] := 6;
  { RMRR for 00:02.0: 0x7C800000-0x807FFFFF. }
  Offset := Offset + 32;
  Put16(Bytes, Offset, 1); Put16(Bytes, Offset + 2, 32);
  Put64(Bytes, Offset + 8, $7C800000); Put64(Bytes, Offset + 16, $807FFFFF);
  Bytes[Offset + 24] := DmarScopeEndpoint; Bytes[Offset + 25] := 8; Bytes[Offset + 29] := 0;
  Bytes[Offset + 30] := 2; Bytes[Offset + 31] := 0;
  { An ATSR for all root ports. }
  Offset := Offset + 32;
  Put16(Bytes, Offset, 2); Put16(Bytes, Offset + 2, 8); Bytes[Offset + 4] := DmarRootPortsAll;
  Check(ParseDmar(@Bytes[0], Length(Bytes), Info), 'made DMAR read');
  CheckNumber(Info.HostAddressWidth, 39, 'DMAR: host address width');
  Check((Info.Flags and DmarFlagDmaControlOptIn) <> 0, 'DMAR: the DMA control opt-in');
  CheckNumber(Info.UnitCount, 2, 'DMAR: units');
  CheckNumber(Info.Units[0].RegisterBase, $FED90000, 'DMAR: graphics unit base');
  CheckNumber(Info.Units[1].Flags, DmarUnitIncludesAll, 'DMAR: include-all unit');
  CheckNumber(Info.ReservedRegionCount, 1, 'DMAR: reserved regions');
  CheckNumber(Info.ReservedRegions[0].Limit, $807FFFFF, 'DMAR: RMRR limit');
  CheckNumber(Info.ScopeCount, 4, 'DMAR: scopes');
  CheckNumber(Info.Scopes[0].Path[0], $10, 'DMAR: graphics scope is 00:02.0');
  CheckNumber(QWord(DmarSpecialSourceId(Info, DmarScopeIoApic, 2)), $F7, 'DMAR: I/O APIC 2 is 00:1E.7');
  CheckNumber(QWord(DmarSpecialSourceId(Info, DmarScopeHpet, 0)), $F6, 'DMAR: HPET 0 is 00:1E.6');
  Check(DmarSpecialSourceId(Info, DmarScopeIoApic, 9) = -1, 'DMAR: an unknown I/O APIC');
  Check(Info.Scopes[3].OwnerKind = DmarOwnerReservedRegion, 'DMAR: the RMRR''s scope belongs to it');
  CheckNumber(Info.RootPortGroupCount, 1, 'DMAR: ATSR');
end;

{ --- The device address allocator ------------------------------------------------- }

function GrowRuns(Old: PIovaRun; Count, OldCapacity, NewCapacity: LongInt): PIovaRun;
begin
  Result := GetMem(NewCapacity * SizeOf(TIovaRun));
  if (Old <> nil) and (Count > 0) then
    Move(Old^, Result^, Count * SizeOf(TIovaRun));
  if Old <> nil then
    FreeMem(Old);
end;

procedure ReleaseRuns(Runs: PIovaRun; Capacity: LongInt);
begin
  FreeMem(Runs);
end;

procedure TestIovaAllocator;
var
  Space: TIovaSpace;
  First: QWord;
  Second: QWord;
  Index: Integer;
  Pages: array[0..199] of QWord;
  AllFound: Boolean;
begin
  { Pages 1 to 2^20 - 1 (4 GiB), the interrupt window reserved. }
  InitializeIovaSpace(Space, 1, $FFFFF, @GrowRuns, @ReleaseRuns);
  Check(ReserveIovaPages(Space, $FEE00, $FEEFF), 'reserve the interrupt window');
  Check(AllocateIovaPages(Space, 1, 1, 0, $FFFFF, First) and (First = $FFFFF), 'the first page comes from the top');
  Check(AllocateIovaPages(Space, 4, 4, 0, $FFFFF, Second) and (Second = $FFFF8), 'four aligned pages below it');
  Check(AllocateIovaPages(Space, 1, 1, 0, $7FFFF, First) and (First = $7FFFF), 'below a limit');
  Check(FreeIovaPages(Space, $7FFFF, 1), 'free it');
  Check(not FreeIovaPages(Space, $FFFF8, 2), 'a free of the wrong length is refused');
  Check(not FreeIovaPages(Space, $FEE00, $100), 'a reservation cannot be freed');
  Check(IovaPageIsAllocated(Space, $FFFF9), 'inside an allocation');
  Check(not IovaPageIsAllocated(Space, $FEE10), 'a reservation is not an allocation');
  { 16 pages that must not cross a 16-page boundary and need no
    alignment: placed at a multiple of 16 below what is taken. }
  Check(AllocateIovaPages(Space, 16, 1, 16, $FFFFF, First) and (First = $FFFE0), 'a 16-page boundary');
  Check(AllocateIovaPages(Space, 3, 1, 4, $FFFFF, First) and ((First div 4) = ((First + 2) div 4)),
    'three pages inside a 4-page boundary');
  Check(not AllocateIovaPages(Space, 5, 1, 4, $FFFFF, First), 'more than the boundary is refused');
  { The window itself is skipped: everything between FEF00 and the
    top filled, the next run lands below FEE00. }
  Check(AllocateIovaPages(Space, $FEF00, 1, 0, $FFFFF, First) = False, 'too much is refused');
  Check(AllocateIovaPages(Space, 8, 1, 0, $FFFFF, First) and (First = $FFFF0), 'fill the gap left by the boundary');
  Check(AllocateIovaPages(Space, $FFFE0 - $FEF00, 1, 0, $FFFFF, First) and (First = $FEF00), 'fill to the window');
  Check(AllocateIovaPages(Space, 2, 1, 0, $FFFFF, First) and (First = $FEDFE), 'the next run skips the window');
  { Joined reservations. }
  Check(ReserveIovaPages(Space, $100, $1FF) and ReserveIovaPages(Space, $200, $2FF) and
    ReserveIovaPages(Space, $180, $280), 'touching and overlapping reservations');
  Check(not AllocateIovaPages(Space, 1, 1, 0, $2FF, First) or (First < $100), 'no page inside the reservations');
  Check(not ReserveIovaPages(Space, $FFFF8, $FFFF8), 'a reservation over an allocation is refused');
  { Many small allocations and frees keep the list consistent. }
  for Index := 0 to High(Pages) do
    Check(AllocateIovaPages(Space, 1 + Index mod 3, 1, 0, $DFFFF, Pages[Index]), 'many: allocation');
  AllFound := True;
  for Index := 0 to High(Pages) do
    if not FreeIovaPages(Space, Pages[Index], 1 + Index mod 3) then
      AllFound := False;
  Check(AllFound, 'many: every allocation freed exactly');
  CheckNumber(IovaSizeAlignment(5), 8, 'size alignment of 5 pages');
  CheckNumber(IovaSizeAlignment(1), 1, 'size alignment of 1 page');
  CheckNumber(IovaSizeAlignment(64), 64, 'size alignment of 64 pages');
  ReleaseIovaSpace(Space);
  { A space whose lowest page is the only one left. }
  InitializeIovaSpace(Space, 1, 3, @GrowRuns, @ReleaseRuns);
  Check(AllocateIovaPages(Space, 3, 1, 0, 3, First) and (First = 1), 'the whole of a small space');
  Check(not AllocateIovaPages(Space, 1, 1, 0, 3, First), 'a full space');
  ReleaseIovaSpace(Space);
end;

{ --- Page tables ------------------------------------------------------------------- }

var
  FakePages: TList;

{ Heap pages stand in for physical ones: the "physical address" is the
  pointer itself (heap pointers are page aligned here by asking for
  two pages and rounding). }
function AllocateTestPage(Context: Pointer; out Physical: QWord): PQWord;
var
  Raw: Pointer;
begin
  Raw := AllocMem(8192);
  FakePages.Add(Raw);
  Result := PQWord((PtrUInt(Raw) + 4095) and not PtrUInt(4095));
  Physical := QWord(PtrUInt(Result));
end;

procedure FreeTestPage(Context: Pointer; Physical: QWord);
begin
  { Kept until the end (the list frees them). }
end;

function TestPageAddress(Context: Pointer; Physical: QWord): PQWord;
begin
  Result := PQWord(PtrUInt(Physical));
end;

var
  FlushedLines: Integer = 0;

procedure CountFlush(Address: Pointer; Bytes: QWord);
begin
  Inc(FlushedLines);
end;

{ The entry at Level for Iova, walking the fake tables. }
function RawEntry(constref Table: TIommuPageTable; Iova: QWord; Level: Integer): QWord;
var
  Entries: PQWord;
  Current: Integer;
begin
  Entries := Table.Root;
  Current := Table.Levels;
  while Current > Level do
  begin
    Entries := PQWord(PtrUInt(Entries[(Iova shr (12 + 9 * (Current - 1))) and 511] and $000FFFFFFFFFF000));
    if Entries = nil then
      Exit(0);
    Dec(Current);
  end;
  Result := Entries[(Iova shr (12 + 9 * (Level - 1))) and 511];
end;

procedure TestPageTables;
var
  Table: TIommuPageTable;
  Physical: QWord;
  Access: Byte;
  Index: Integer;
begin
  FakePages := TList.Create;
  { AMD v1, 3 levels (39-bit), FC set. }
  Check(CreateIommuPageTable(Table, IommuTableAmdV1, 3, nil, @AllocateTestPage, @FreeTestPage, @TestPageAddress,
    nil), 'AMD table made');
  Table.ForceCoherent := True;
  CheckNumber(IommuTableSpan(Table), QWord(1) shl 39, 'AMD 3 levels: 512 GiB');
  Check(MapIommuRange(Table, $1000, $12345000, $2000, IommuAccessRead or IommuAccessWrite), 'AMD: two pages');
  CheckNumber(RawEntry(Table, $1000, 1), $7000000012345001, 'AMD page entry: PR, FC, IR, IW, address, next level 0');
  CheckNumber(RawEntry(Table, $1000, 2) and $7000000000000E01, $6000000000000201,
    'AMD level 2 entry: PR, next level 1, IR, IW');
  CheckNumber(RawEntry(Table, $1000, 3) and $7000000000000E01, $6000000000000401, 'AMD level 3 entry: next level 2');
  Check(TranslateIommuAddress(Table, $2ABC, Physical, Access) and (Physical = $12346ABC) and (Access = 3),
    'AMD: translate inside the second page');
  Check(not MapIommuRange(Table, $2000, $5000, $1000, IommuAccessRead), 'AMD: over a mapping is refused');
  Check(MapIommuRange(Table, $10000, $9000, $1000, IommuAccessRead), 'AMD: a read-only page');
  CheckNumber(RawEntry(Table, $10000, 1), $3000000000009001, 'AMD read-only entry');
  CheckNumber(UnmapIommuRange(Table, $1000, $2000), 2, 'AMD: unmap two pages');
  Check(not TranslateIommuAddress(Table, $1000, Physical, Access), 'AMD: unmapped');
  { 2 MiB pages. }
  Table.AllowLargePages := True;
  Check(MapIommuRange(Table, $40000000, $80000000, $400000, IommuAccessRead or IommuAccessWrite), 'AMD: 4 MiB');
  CheckNumber(RawEntry(Table, $40000000, 2), $7000000080000001, 'AMD 2 MiB page entry: next level 0 at level 2');
  CheckNumber(Table.MappedPages, 1 + 1024, 'AMD: pages mapped');
  CheckNumber(UnmapIommuRange(Table, $40001000, $1000), 1, 'AMD: one page out of a 2 MiB page');
  Check(TranslateIommuAddress(Table, $40002000, Physical, Access) and (Physical = $80002000),
    'AMD: the rest of the cut page');
  Check(not TranslateIommuAddress(Table, $40001000, Physical, Access), 'AMD: the page cut out');
  Check(TranslateIommuAddress(Table, $40200000, Physical, Access) and (Physical = $80200000),
    'AMD: the other 2 MiB page');
  CheckNumber(UnmapIommuRange(Table, $40000000, $400000), 1023, 'AMD: the rest unmapped');
  { A mapping that runs into one undoes itself. }
  Check(MapIommuRange(Table, $5000, $1000, $1000, IommuAccessRead), 'AMD: a page in the way');
  Check(not MapIommuRange(Table, $3000, $20000, $3000, IommuAccessRead), 'AMD: mapping across it fails');
  Check(not TranslateIommuAddress(Table, $3000, Physical, Access) and
    not TranslateIommuAddress(Table, $4000, Physical, Access), 'AMD: the half-made mapping is undone');
  Check(not MapIommuRange(Table, QWord(1) shl 39, $1000, $1000, IommuAccessRead), 'AMD: past the span');
  DestroyIommuPageTable(Table);

  { Intel second level, 4 levels, not coherent (flushed lines). }
  FlushedLines := 0;
  Check(CreateIommuPageTable(Table, IommuTableIntelSecondLevel, 4, nil, @AllocateTestPage, @FreeTestPage,
    @TestPageAddress, @CountFlush), 'Intel table made');
  CheckNumber(IommuTableSpan(Table), QWord(1) shl 48, 'Intel 4 levels: 256 TiB');
  Check(MapIommuRange(Table, $FFFFF000, $ABC000, $1000, IommuAccessWrite), 'Intel: a write-only page');
  CheckNumber(RawEntry(Table, $FFFFF000, 1), $ABC002, 'Intel page entry: W and the address');
  CheckNumber(RawEntry(Table, $FFFFF000, 2) and $FFF, $003, 'Intel table entry: R and W');
  Check(FlushedLines > 0, 'Intel: lines written back for a unit that does not snoop');
  Table.AllowLargePages := True;
  Check(MapIommuRange(Table, $200000, $600000, $200000, IommuAccessRead), 'Intel: a 2 MiB page');
  CheckNumber(RawEntry(Table, $200000, 2), $600081, 'Intel 2 MiB entry: R, PS and the address');
  for Index := 0 to 3 do
    Check(MapIommuRange(Table, $10000000 + QWord(Index) * $1000, $20000000 + QWord(Index) * $3000, $1000,
      IommuAccessRead or IommuAccessWrite), 'Intel: scattered pages');
  Check(TranslateIommuAddress(Table, $10003008, Physical, Access) and (Physical = $20009008),
    'Intel: translate a scattered page');
  DestroyIommuPageTable(Table);
  CheckNumber(Table.TablePages, 0, 'Intel: every table page freed');
  for Index := 0 to FakePages.Count - 1 do
    FreeMem(FakePages[Index]);
  FakePages.Free;
end;

begin
  TestFrameworkIvrs;
  TestMadeIvrs;
  TestMadeDmar;
  TestIovaAllocator;
  TestPageTables;
  if Failures > 0 then
  begin
    WriteLn('IOMMU TEST FAILED: ', Failures, ' of ', Checks, ' checks');
    Halt(1);
  end;
  WriteLn('IOMMU TEST PASSED (', Checks, ' checks)');
end.
