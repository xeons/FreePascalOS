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
  Iommu.PageTables,
  Firmware.ViotTable,
  DeviceTree.Blob;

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


{ --- VIOT and the device tree's virtio IOMMU bindings ----------------------------- }

procedure PutNode(var Bytes: TBytes; Offset: Integer; Kind: Byte; Length: Word);
begin
  Bytes[Offset] := Kind;
  Put16(Bytes, Offset + 2, Length);
end;

{ QEMU's VIOT for q35 with virtio-iommu-pci at 00:02.0, plus an MMIO
  endpoint, a node of an unknown type and a range naming no IOMMU. }
procedure TestMadeViot;
var
  Table: TBytes;
  Information: TViotInformation;
  Iommu: Integer;
  Endpoint: LongWord;
  Segment: Word;
  RequesterId: Word;
begin
  SetLength(Table, 48 + 24 + 16 + 24 + 8 + 24 + 24);
  FillChar(Table[0], Length(Table), 0);
  Move(PChar('VIOT')^, Table[0], 4);
  Put32(Table, 4, Length(Table));
  Put16(Table, 36, 6);
  Put16(Table, 38, 48);
  { 48: PCI range, all of segment 0 to the IOMMU at 72. }
  PutNode(Table, 48, ViotNodePciRange, 24);
  Put32(Table, 52, 0);
  Put16(Table, 56, 0);
  Put16(Table, 58, 0);
  Put16(Table, 60, 0);
  Put16(Table, 62, $FFFF);
  Put16(Table, 64, 72);
  { 72: the IOMMU, 00:02.0. }
  PutNode(Table, 72, ViotNodeVirtioIommuPci, 16);
  Put16(Table, 76, 0);
  Put16(Table, 78, $0010);
  { 88: an MMIO endpoint. }
  PutNode(Table, 88, ViotNodeMmio, 24);
  Put32(Table, 92, 5);
  Put64(Table, 96, $FEB00000);
  Put16(Table, 104, 72);
  { 112: a type of the future. }
  PutNode(Table, 112, 9, 8);
  { 120: a range whose output node is not an IOMMU (the first range). }
  PutNode(Table, 120, ViotNodePciRange, 24);
  Put16(Table, 128, 1);
  Put16(Table, 130, 1);
  Put16(Table, 136, 48);
  { 144: segments 1 and 2, ids 100h-1FFh from endpoint 1000. }
  PutNode(Table, 144, ViotNodePciRange, 24);
  Put32(Table, 148, 1000);
  Put16(Table, 152, 1);
  Put16(Table, 154, 2);
  Put16(Table, 156, $100);
  Put16(Table, 158, $1FF);
  Put16(Table, 160, 72);
  Check(ParseViot(@Table[0], Length(Table), Information), 'VIOT read');
  CheckNumber(Information.IommuCount, 1, 'VIOT: one IOMMU (read once though named three times)');
  Check((Information.Iommus[0].Kind = ViotIommuPci) and (Information.Iommus[0].Bdf = $10), 'VIOT: the IOMMU at 00:02.0');
  CheckNumber(Information.PciRangeCount, 2, 'VIOT: two PCI ranges (the one naming no IOMMU left out)');
  CheckNumber(Information.MmioEndpointCount, 1, 'VIOT: one MMIO endpoint');
  CheckNumber(Information.ProblemCount, 2, 'VIOT: two problems');
  Check(StrComp(Information.Problems[0], 'unsupported node type') = 0, 'VIOT: the unknown node');
  Check(StrComp(Information.Problems[1], 'no IOMMU node found') = 0, 'VIOT: the range without an IOMMU');
  Check(ViotPciEndpoint(Information, 0, $0008, Iommu, Endpoint) and (Iommu = 0) and (Endpoint = 8),
    'VIOT: 00:01.0 is endpoint 8');
  Check(not ViotPciEndpoint(Information, 0, $0010, Iommu, Endpoint), 'VIOT: the IOMMU does not translate itself');
  Check(ViotPciEndpoint(Information, 2, $105, Iommu, Endpoint) and (Endpoint = (1 shl 16) + 5 + 1000),
    'VIOT: segment and id offsets (viot_pci_dev_iommu_init)');
  Check(not ViotPciEndpoint(Information, 3, $105, Iommu, Endpoint), 'VIOT: a segment no range has');
  Check(ViotPciRequester(Information, 0, (1 shl 16) + 5 + 1000, Segment, RequesterId) and (Segment = 2) and
    (RequesterId = $105), 'VIOT: an endpoint back to its requester');
  Check(ViotPciRequester(Information, 0, 8, Segment, RequesterId) and (Segment = 0) and (RequesterId = 8),
    'VIOT: endpoint 8 back to 00:01.0');
  Check(ViotMmioEndpoint(Information, $FEB00000, Iommu, Endpoint) and (Endpoint = 5), 'VIOT: the MMIO endpoint');

  { Broken tables: what was read before stays. }
  Put16(Table, 38, 48);
  Put16(Table, 36, 7);
  Check(ParseViot(@Table[0], Length(Table), Information), 'VIOT with a node too many read');
  Check(StrComp(Information.Problems[Information.ProblemCount - 1], 'node pointer overflows') = 0,
    'VIOT: a node past the end');
  CheckNumber(Information.PciRangeCount, 2, 'VIOT: the ranges before it kept');
  Put16(Table, 36, 6);
  PutNode(Table, 144, ViotNodePciRange, 20);
  Check(ParseViot(@Table[0], Length(Table), Information) and
    (StrComp(Information.Problems[Information.ProblemCount - 1], 'invalid PCI node size') = 0),
    'VIOT: a PCI range too short');
  PutNode(Table, 48, ViotNodePciRange, 2);
  Check(ParseViot(@Table[0], Length(Table), Information) and (Information.PciRangeCount = 0) and
    (StrComp(Information.Problems[0], 'empty node') = 0), 'VIOT: an empty node ends the reading');
  Check(not ParseViot(@Table[0], 40, Information), 'VIOT: too short for its header');
end;

{ A flattened device tree written here (big endian, as dtc writes). }
type
  TTreeWriter = record
    Structure: TBytes;
    Strings: TBytes;
  end;

procedure AppendBig32(var Bytes: TBytes; Value: LongWord);
var
  At: Integer;
begin
  At := Length(Bytes);
  SetLength(Bytes, At + 4);
  Bytes[At] := Byte(Value shr 24);
  Bytes[At + 1] := Byte(Value shr 16);
  Bytes[At + 2] := Byte(Value shr 8);
  Bytes[At + 3] := Byte(Value);
end;

procedure AppendPadded(var Bytes: TBytes; const Data: RawByteString);
var
  At: Integer;
begin
  At := Length(Bytes);
  SetLength(Bytes, At + ((Length(Data) + 3) and not 3));
  FillChar(Bytes[At], Length(Bytes) - At, 0);
  if Length(Data) > 0 then
    Move(Data[1], Bytes[At], Length(Data));
end;

procedure BeginTreeNode(var Writer: TTreeWriter; const Name: RawByteString);
begin
  AppendBig32(Writer.Structure, 1);
  AppendPadded(Writer.Structure, Name + #0);
end;

procedure EndTreeNode(var Writer: TTreeWriter);
begin
  AppendBig32(Writer.Structure, 2);
end;

procedure TreeProperty(var Writer: TTreeWriter; const Name, Value: RawByteString);
var
  At: Integer;
begin
  At := Length(Writer.Strings);
  SetLength(Writer.Strings, At + Length(Name) + 1);
  Move(Name[1], Writer.Strings[At], Length(Name));
  Writer.Strings[At + Length(Name)] := 0;
  AppendBig32(Writer.Structure, 3);
  AppendBig32(Writer.Structure, Length(Value));
  AppendBig32(Writer.Structure, At);
  AppendPadded(Writer.Structure, Value);
end;

function Cells(const Values: array of LongWord): RawByteString;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Values) do
    Result := Result + Chr(Values[Index] shr 24) + Chr((Values[Index] shr 16) and 255) +
      Chr((Values[Index] shr 8) and 255) + Chr(Values[Index] and 255);
end;

function FinishTree(var Writer: TTreeWriter): TBytes;
var
  Header: TBytes;
  StructureOffset: LongWord;
begin
  AppendBig32(Writer.Structure, 9);
  Header := nil;
  StructureOffset := 40 + 16;
  AppendBig32(Header, $D00DFEED);
  AppendBig32(Header, StructureOffset + LongWord(Length(Writer.Structure)) + LongWord(Length(Writer.Strings)));
  AppendBig32(Header, StructureOffset);
  AppendBig32(Header, StructureOffset + LongWord(Length(Writer.Structure)));
  AppendBig32(Header, 40);
  AppendBig32(Header, 17);
  AppendBig32(Header, 16);
  AppendBig32(Header, 0);
  AppendBig32(Header, Length(Writer.Strings));
  AppendBig32(Header, Length(Writer.Structure));
  SetLength(Header, 56);
  FillChar(Header[40], 16, 0);
  Result := Concat(Header, Writer.Structure, Writer.Strings);
end;

procedure TestDeviceTreeViot;
var
  Writer: TTreeWriter;
  Blob: TBytes;
  Tree: TDeviceTree;
  Information: TViotInformation;
  Iommu: Integer;
  Endpoint: LongWord;
begin
  Writer.Structure := nil;
  Writer.Strings := nil;
  BeginTreeNode(Writer, '');
  TreeProperty(Writer, '#address-cells', Cells([2]));
  TreeProperty(Writer, '#size-cells', Cells([2]));
  { QEMU's virt with virtio-iommu-pci at 00:01.0 (the binding's
    example): ids 0-7 and 9-FFFFh to it, 8 (itself) not. }
  BeginTreeNode(Writer, 'pcie@10000000');
  TreeProperty(Writer, 'device_type', 'pci'#0);
  TreeProperty(Writer, 'compatible', 'pci-host-ecam-generic'#0);
  TreeProperty(Writer, 'iommu-map', Cells([0, 1, 0, 8, 9, 1, 9, $FFF7]));
  BeginTreeNode(Writer, 'iommu@1,0');
  TreeProperty(Writer, 'compatible', 'pci1af4,1057'#0);
  TreeProperty(Writer, 'reg', Cells([$800, 0, 0, 0, 0]));
  TreeProperty(Writer, '#iommu-cells', Cells([1]));
  TreeProperty(Writer, 'phandle', Cells([1]));
  EndTreeNode(Writer);
  EndTreeNode(Writer);
  { A second host bridge, segment 1, ids masked to their device. }
  BeginTreeNode(Writer, 'pcie@20000000');
  TreeProperty(Writer, 'device_type', 'pci'#0);
  TreeProperty(Writer, 'linux,pci-domain', Cells([1]));
  TreeProperty(Writer, 'iommu-map', Cells([0, 1, $100, $10000]));
  TreeProperty(Writer, 'iommu-map-mask', Cells([$FFF8]));
  EndTreeNode(Writer);
  { A broken map: not whole entries. }
  BeginTreeNode(Writer, 'pcie@30000000');
  TreeProperty(Writer, 'device_type', 'pci'#0);
  TreeProperty(Writer, 'iommu-map', Cells([0, 1, 0]));
  EndTreeNode(Writer);
  { A platform device behind it. }
  BeginTreeNode(Writer, 'ethernet@a000000');
  TreeProperty(Writer, 'reg', Cells([0, $A000000, 0, $200]));
  TreeProperty(Writer, 'iommus', Cells([1, $20]));
  EndTreeNode(Writer);
  EndTreeNode(Writer);
  Blob := FinishTree(Writer);
  Check(OpenDeviceTree(@Blob[0], Tree), 'device tree made');
  Check(ReadDeviceTreeViot(Tree, Information), 'device tree: a virtio IOMMU');
  CheckNumber(Information.IommuCount, 1, 'device tree: one IOMMU');
  Check((Information.Iommus[0].Kind = ViotIommuPci) and (Information.Iommus[0].Bdf = 8) and
    (Information.Iommus[0].Segment = 0), 'device tree: the IOMMU at 00:01.0 from its reg');
  CheckNumber(Information.PciRangeCount, 3, 'device tree: three iommu-map entries');
  CheckNumber(Information.ProblemCount, 1, 'device tree: one problem');
  Check(StrComp(Information.Problems[0], 'bad iommu-map length') = 0, 'device tree: the broken map');
  Check(not ViotPciEndpoint(Information, 0, 8, Iommu, Endpoint), 'device tree: id 8, the IOMMU, not mapped');
  Check(ViotPciEndpoint(Information, 0, 7, Iommu, Endpoint) and (Endpoint = 7), 'device tree: id 7');
  Check(ViotPciEndpoint(Information, 0, $10, Iommu, Endpoint) and (Endpoint = $10), 'device tree: id 10h');
  Check(ViotPciEndpoint(Information, 1, $0F, Iommu, Endpoint) and (Endpoint = $108),
    'device tree: iommu-map-mask (of_map_id)');
  Check(ViotMmioEndpoint(Information, $A000000, Iommu, Endpoint) and (Endpoint = $20) and (Iommu = 0),
    'device tree: a platform node''s iommus');
end;

procedure TestNextMapping;
var
  Table: TIommuPageTable;
  Start: QWord;
  Physical: QWord;
  Bytes: QWord;
  Access: Byte;
  Index: Integer;
begin
  FakePages := TList.Create;
  Check(CreateIommuPageTable(Table, IommuTableIntelSecondLevel, 4, nil, @AllocateTestPage, @FreeTestPage,
    @TestPageAddress, nil), 'mapping walk: table made');
  Check(not NextIommuMapping(Table, 0, 0, Start, Physical, Bytes, Access), 'mapping walk: nothing mapped');
  MapIommuRange(Table, $1000, $5000, $2000, IommuAccessRead or IommuAccessWrite);
  MapIommuRange(Table, $3000, $9000, $1000, IommuAccessRead or IommuAccessWrite);
  MapIommuRange(Table, $4000, $A000, $1000, IommuAccessRead);
  Table.AllowLargePages := True;
  MapIommuRange(Table, QWord($40000000), QWord($80000000), $200000, IommuAccessRead or IommuAccessWrite);
  MapIommuRange(Table, QWord(1) shl 40, $7000, $1000, IommuAccessWrite);
  Check(NextIommuMapping(Table, 0, 0, Start, Physical, Bytes, Access) and (Start = $1000) and
    (Physical = $5000) and (Bytes = $2000) and (Access = 3), 'mapping walk: the first run, two pages');
  Check(NextIommuMapping(Table, $2000, 0, Start, Physical, Bytes, Access) and (Start = $2000) and
    (Physical = $6000) and (Bytes = $1000), 'mapping walk: from inside a run');
  Check(NextIommuMapping(Table, $3000, 0, Start, Physical, Bytes, Access) and (Start = $3000) and
    (Bytes = $1000), 'mapping walk: a page whose next one has other access');
  Check(NextIommuMapping(Table, $4000, 0, Start, Physical, Bytes, Access) and (Bytes = $1000) and
    (Access = IommuAccessRead), 'mapping walk: and where the access changes');
  Check(NextIommuMapping(Table, $5000, 0, Start, Physical, Bytes, Access) and (Start = $40000000) and
    (Physical = $80000000) and (Bytes = $200000), 'mapping walk: a 2 MiB page, empty tables skipped');
  Check(NextIommuMapping(Table, $40001000, $1000, Start, Physical, Bytes, Access) and (Start = $40001000) and
    (Physical = $80001000) and (Bytes = $1000), 'mapping walk: one page of it (a limit)');
  Check(NextIommuMapping(Table, $40200000, 0, Start, Physical, Bytes, Access) and (Start = QWord(1) shl 40) and
    (Physical = $7000), 'mapping walk: a page far away');
  Check(not NextIommuMapping(Table, (QWord(1) shl 40) + $1000, 0, Start, Physical, Bytes, Access),
    'mapping walk: nothing after it');
  DestroyIommuPageTable(Table);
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
  TestMadeViot;
  TestDeviceTreeViot;
  TestNextMapping;
  if Failures > 0 then
  begin
    WriteLn('IOMMU TEST FAILED: ', Failures, ' of ', Checks, ' checks');
    Halt(1);
  end;
  WriteLn('IOMMU TEST PASSED (', Checks, ' checks)');
end.
