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
  DMA remapping on Intel VT-d: Io.DmaRemapping's domains as context
  entries of each unit's root table (Hal.IntelIommuUnits), the
  behaviour of Linux's intel-iommu in legacy mode (written from it and
  the VT-d specification, not translated: the Linux files are
  GPL-2.0-only).

  Which unit sees a requester: the DRHD whose device scope names it
  (an endpoint, or anything below a named bridge), else the segment's
  include-all unit, as dmar_find_matched_drhd_unit. Scope paths are
  walked through the bridges' secondary buses.

  Context entries (legacy, 128 bits): translated domains are TT 0
  with the second-level table, AW the table's depth and the domain id
  (from 2; 1 is the pass-through id, 0 kept for caching mode); the
  identity domain is TT 2 (pass-through) with the widest AW the unit
  has, or on units without pass-through a shared table mapping all
  memory one to one with 2 MiB pages; the blocking domain is no
  context entry at all (DMA faults). An entry replacing a present one
  is cleared first, with its context cache and IOTLB invalidated
  (device and domain selective); a new entry on a caching mode unit
  invalidates the device's context entry (domain 0) and the domain's
  IOTLB, else flushes the write buffer (context_present_cache_flush).

  Tables: 4 levels (48-bit) where every unit's SAGAW has it, else 3
  (39-bit) or 5; device addresses no wider than the smallest MGAW;
  2 MiB pages where SLLPS has them; written back with clflush where a
  unit does not snoop (ECAP.C 0). Invalidation: page selective (PSI)
  with the address and mask Linux computes
  (calculate_psi_aligned_address), domain selective where PSI is
  missing or the mask is above MAMV; drain reads and writes where the
  unit can; caching mode units are told about new mappings too.

  Reserved regions: each RMRR mapped one to one for the functions its
  scope names; the ISA bridge's first 16 MiB (Linux's floppy
  workaround). Quirks: the write buffer flush of the 4 Series
  chipsets (8086:2a40, 2e00-2e90, quirk_iommu_rwbf); translation that
  firmware left on is turned off first, except on the graphics unit
  of the parts whose graphics may hang (device ids 45xx, 46xx, 4cxx,
  4exx, 8axx, 98xx, 9axx, a7xx, 7dxx: igfx_skip_te_disable).

  Faults: the fault recording registers read every 100 ms by the fault
  thread (FSTS.PPF, from FRI, F cleared), each to ReportDmaFault with
  the source id, page address, read or write and the reason, then
  PFO, PPF and PRO cleared.
}
unit Iommu.IntelDomains;

{$mode objfpc}
{$asmmode intel}

interface

{ Turns translation on in every unit and starts Io.DmaRemapping in
  Mode (TDmaRemappingMode); False if there is no usable VT-d unit. }
function StartIntelDmaRemapping(Mode: Integer): Boolean;

implementation

uses
  Hal.InterruptRemapping,
  Runtime.Memory,
  Memory.Layout,
  Memory.PhysicalPages,
  Firmware.DmarTable,
  Hal.IntelIommuUnits,
  Io.Pci,
  Io.DmaAliases,
  Io.DmaRemapping,
  Iommu.PageTables,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Debug.Output;

const
  PassThroughDomainId = 1;
  FirstDomainId = 2;
  ContextPresent = QWord(1);
  ContextPassThrough = QWord(2) shl 2;
  RootPresent = QWord(1);
  IotlbGranularityDomain = QWord($20);
  IotlbGranularityPage = QWord($30);
  ContextGranularityDevice = QWord($30);
  IotlbDrainReads = QWord(1) shl 7;
  IotlbDrainWrites = QWord(1) shl 6;
  CacheLineBytes = 64;
  FaultRecordFlag = LongWord(1) shl 31;
  FloppyWindowBytes = QWord(16) shl 20;

type
  TUnitTables = record
    Root: PQWord;
    RootPhysical: QWord;
    Contexts: array[0..255] of PQWord;
    Coherent: Boolean;
    PassThrough: Boolean;
    IsGraphicsOnly: Boolean;
  end;

  TResolvedScope = record
    Valid: Boolean;
    Segment: Word;
    Id: Word;
    { A bridge: its buses [SecondaryBus, SubordinateBus]. }
    IsBridge: Boolean;
    SecondaryBus: Byte;
    SubordinateBus: Byte;
  end;

var
  Tables: array[0..MaximumIntelUnits - 1] of TUnitTables;
  Scopes: array[0..MaximumDmarScopes - 1] of TResolvedScope;
  TableLevels: Integer = 4;
  DeviceAddressBits: Integer = 48;
  AnyNonCoherent: Boolean = False;
  NextDomainId: LongWord = FirstDomainId;
  DomainIdLimit: LongWord = 256;
  Lock: TSpinLock;
  IdentityTable: TDmaDomain;
  IdentityTableMade: Boolean = False;

{ --- Cache lines ---------------------------------------------------------------- }

procedure FlushLine(Address: Pointer); assembler; nostackframe;
asm
  clflush [rdi]
end;

procedure FenceMemory; assembler; nostackframe;
asm
  mfence
end;

procedure FlushLines(Address: Pointer; Bytes: QWord);
var
  Line: PtrUInt;
  Last: PtrUInt;
begin
  if Bytes = 0 then
    Exit;
  FenceMemory;
  Line := PtrUInt(Address) and not PtrUInt(CacheLineBytes - 1);
  Last := PtrUInt(Address) + Bytes - 1;
  while Line <= Last do
  begin
    FlushLine(Pointer(Line));
    Line := Line + CacheLineBytes;
  end;
  FenceMemory;
end;

procedure FlushForUnit(UnitIndex: Integer; Address: Pointer; Bytes: QWord);
begin
  if not Tables[UnitIndex].Coherent then
    FlushLines(Address, Bytes);
end;

{ --- Which unit ----------------------------------------------------------------- }

procedure ResolveScopes;
var
  Index: Integer;
  Step: Integer;
  Bus: Byte;
  Pci: PPciDevice;
  Scope: TDmarScope;
begin
  for Index := 0 to IntelDmar^.ScopeCount - 1 do
  begin
    Scope := IntelDmar^.Scopes[Index];
    Scopes[Index].Valid := False;
    if (Scope.Kind <> DmarScopeEndpoint) and (Scope.Kind <> DmarScopeBridge) and
       (Scope.Kind <> DmarScopeNamespace) and (Scope.Kind <> DmarScopeIoApic) and (Scope.Kind <> DmarScopeHpet) then
      Continue;
    if Scope.PathLength < 1 then
      Continue;
    case Scope.OwnerKind of
      DmarOwnerUnit: Scopes[Index].Segment := IntelDmar^.Units[Scope.OwnerIndex].Segment;
      DmarOwnerReservedRegion: Scopes[Index].Segment := IntelDmar^.ReservedRegions[Scope.OwnerIndex].Segment;
    else
      Scopes[Index].Segment := 0;
    end;
    Bus := Scope.StartBus;
    Pci := nil;
    Step := 0;
    while Step < Scope.PathLength do
    begin
      Pci := FindPciFunction(Scopes[Index].Segment, Bus, Scope.Path[Step] shr 3, Scope.Path[Step] and 7);
      if Step = Scope.PathLength - 1 then
        Break;
      if Pci = nil then
        Break;
      Bus := PciRead8(Pci, $19);
      Inc(Step);
    end;
    if Step <> Scope.PathLength - 1 then
      Continue;
    Scopes[Index].Id := (Word(Bus) shl 8) or Scope.Path[Scope.PathLength - 1];
    Scopes[Index].Valid := True;
    Scopes[Index].IsBridge := (Scope.Kind = DmarScopeBridge) and (Pci <> nil);
    if Scopes[Index].IsBridge then
    begin
      Scopes[Index].SecondaryBus := PciRead8(Pci, $19);
      Scopes[Index].SubordinateBus := PciRead8(Pci, $1A);
    end;
  end;
end;

function ScopeCovers(Index: Integer; Segment, RequesterId: Word): Boolean;
begin
  Result := Scopes[Index].Valid and (Scopes[Index].Segment = Segment) and
    ((Scopes[Index].Id = RequesterId) or
     (Scopes[Index].IsBridge and (RequesterId shr 8 >= Scopes[Index].SecondaryBus) and
      (RequesterId shr 8 <= Scopes[Index].SubordinateBus)));
end;

function UnitOf(Segment, RequesterId: Word; out UnitIndex: Integer): Boolean;
var
  Index: Integer;
  Scope: TDmarScope;
begin
  for Index := 0 to IntelDmar^.ScopeCount - 1 do
  begin
    Scope := IntelDmar^.Scopes[Index];
    if (Scope.OwnerKind = DmarOwnerUnit) and ((Scope.Kind = DmarScopeEndpoint) or (Scope.Kind = DmarScopeBridge)) and
       ScopeCovers(Index, Segment, RequesterId) then
    begin
      UnitIndex := Scope.OwnerIndex;
      Exit(True);
    end;
  end;
  for Index := 0 to IntelUnitCount - 1 do
    if IntelUnitAt(Index)^.IncludesAll and (IntelUnitAt(Index)^.Segment = Segment) then
    begin
      UnitIndex := Index;
      Exit(True);
    end;
  UnitIndex := -1;
  Result := False;
end;

{ --- Invalidation ----------------------------------------------------------------- }

function DrainBits(constref TheUnit: TIntelUnit): QWord;
begin
  Result := 0;
  if (TheUnit.Capability and IntelCapabilityDrainReads) <> 0 then
    Result := Result or IotlbDrainReads;
  if (TheUnit.Capability and IntelCapabilityDrainWrites) <> 0 then
    Result := Result or IotlbDrainWrites;
end;

procedure QueueDomainIotlb(var TheUnit: TIntelUnit; DomainId: LongWord);
begin
  QueueIntelDescriptor(TheUnit, IntelDescriptorIotlb or IotlbGranularityDomain or DrainBits(TheUnit) or
    (QWord(DomainId and $FFFF) shl 16), 0);
end;

{ calculate_psi_aligned_address: the naturally aligned power of two
  pages covering [Start, Start + Bytes), as an address and a mask. }
procedure PageSelectiveRange(Start, Bytes: QWord; out Address: QWord; out Mask: LongWord);
var
  Pages: QWord;
  Aligned: QWord;
  FirstPage: QWord;
  LastPage: QWord;
  Shared: QWord;
begin
  FirstPage := Start shr 12;
  LastPage := (Start + Bytes - 1) shr 12;
  Pages := LastPage - FirstPage + 1;
  Aligned := 1;
  Mask := 0;
  while Aligned < Pages do
  begin
    Aligned := Aligned * 2;
    Inc(Mask);
  end;
  if (FirstPage and (Aligned - 1)) <> 0 then
  begin
    Shared := not (FirstPage xor LastPage) and not (Aligned - 1);
    if Shared = 0 then
      Mask := 64
    else
    begin
      Mask := 0;
      while (Shared and (QWord(1) shl Mask)) = 0 do
        Inc(Mask);
    end;
  end;
  if Mask >= 52 then
    Address := 0
  else
    Address := (FirstPage shl 12) and not ((QWord(1) shl (12 + Mask)) - 1);
end;

procedure QueueRangeIotlb(var TheUnit: TIntelUnit; DomainId: LongWord; Start, Bytes: QWord);
var
  Address: QWord;
  Mask: LongWord;
  MaximumMask: LongWord;
begin
  MaximumMask := LongWord((TheUnit.Capability shr 48) and $3F);
  if (Bytes = 0) or ((TheUnit.Capability and IntelCapabilityPageSelectiveInvalidation) = 0) then
  begin
    QueueDomainIotlb(TheUnit, DomainId);
    Exit;
  end;
  PageSelectiveRange(Start, Bytes, Address, Mask);
  if Mask > MaximumMask then
    QueueDomainIotlb(TheUnit, DomainId)
  else
    QueueIntelDescriptor(TheUnit, IntelDescriptorIotlb or IotlbGranularityPage or DrainBits(TheUnit) or
      (QWord(DomainId and $FFFF) shl 16), Address or Mask);
end;

procedure FlushRange(Domain: PDmaDomain; Iova, Bytes: QWord);
var
  Index: Integer;
begin
  for Index := 0 to IntelUnitCount - 1 do
  begin
    QueueRangeIotlb(IntelUnitAt(Index)^, Domain^.Id, Iova, Bytes);
    WaitForIntelQueue(IntelUnitAt(Index)^);
  end;
end;

procedure FlushAfterMap(Domain: PDmaDomain; Iova, Bytes: QWord);
var
  Index: Integer;
  TheUnit: PIntelUnit;
begin
  for Index := 0 to IntelUnitCount - 1 do
  begin
    TheUnit := IntelUnitAt(Index);
    if (TheUnit^.Capability and IntelCapabilityCachingMode) <> 0 then
    begin
      QueueRangeIotlb(TheUnit^, Domain^.Id, Iova, Bytes);
      WaitForIntelQueue(TheUnit^);
    end
    else
      FlushIntelWriteBuffer(TheUnit^);
  end;
end;

{ --- Domains ------------------------------------------------------------------------ }

procedure FlushTableLines(Address: Pointer; Bytes: QWord);
begin
  FlushLines(Address, Bytes);
end;

function CreateDomain(Domain: PDmaDomain): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Flush: TIommuFlushTableLines;
  Index: Integer;
begin
  Result := True;
  if Domain^.Kind = DmaDomainIdentity then
    Domain^.Id := PassThroughDomainId;
  if Domain^.Kind <> DmaDomainTranslated then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  Result := NextDomainId < DomainIdLimit;
  if Result then
  begin
    Domain^.Id := NextDomainId;
    Inc(NextDomainId);
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  if not Result then
    Exit;
  Flush := nil;
  if AnyNonCoherent then
    Flush := @FlushTableLines;
  Result := CreateDomainPageTable(Domain, IommuTableIntelSecondLevel, TableLevels, Flush);
  { SLLPS bit 0: 2 MiB pages on every unit. }
  Domain^.Table.AllowLargePages := True;
  for Index := 0 to IntelUnitCount - 1 do
    if (IntelUnitAt(Index)^.Capability and (QWord(1) shl 34)) = 0 then
      Domain^.Table.AllowLargePages := False;
end;

procedure DestroyDomain(Domain: PDmaDomain);
begin
  if Domain^.Kind = DmaDomainTranslated then
    DestroyIommuPageTable(Domain^.Table);
end;

{ The table units without pass-through use for the identity domain:
  all memory one to one. }
function IdentityFallback: PDmaDomain;
var
  Statistics: TPhysicalMemoryStatistics;
  Top: QWord;
begin
  Result := @IdentityTable;
  if IdentityTableMade then
    Exit;
  ZeroMemory(@IdentityTable, SizeOf(IdentityTable));
  IdentityTable.Kind := DmaDomainTranslated;
  IdentityTable.Id := PassThroughDomainId;
  if not CreateDomainPageTable(@IdentityTable, IommuTableIntelSecondLevel, TableLevels, nil) then
    Exit(nil);
  if AnyNonCoherent then
    IdentityTable.Table.FlushLines := @FlushTableLines;
  IdentityTable.Table.AllowLargePages := True;
  GetPhysicalMemoryStatistics(Statistics);
  Top := (Statistics.HighestPageFrameNumber + 1) * PageSize;
  if Top < QWord($100000000) then
    Top := QWord($100000000);
  Top := (Top + IommuLargePageSize - 1) and not (IommuLargePageSize - 1);
  if Top > IommuTableSpan(IdentityTable.Table) then
    Top := IommuTableSpan(IdentityTable.Table);
  MapIommuRange(IdentityTable.Table, 0, 0, Top, IommuAccessRead or IommuAccessWrite);
  IdentityTableMade := True;
end;

{ The context table of Bus on unit UnitIndex, made (and put in the
  root table) the first time. }
function ContextTableOf(UnitIndex: Integer; Bus: Byte): PQWord;
var
  Physical: QWord;
  Entry: PQWord;
begin
  Result := Tables[UnitIndex].Contexts[Bus];
  if Result <> nil then
    Exit;
  Physical := AllocateZeroedPhysicalPage(PageUsagePageTable);
  if Physical = 0 then
    Exit;
  Result := PQWord(PhysicalToVirtual(Physical));
  FlushForUnit(UnitIndex, Result, PageSize);
  Tables[UnitIndex].Contexts[Bus] := Result;
  Entry := @Tables[UnitIndex].Root[Bus * 2];
  Entry[1] := 0;
  Entry[0] := Physical or RootPresent;
  FlushForUnit(UnitIndex, Entry, 16);
  FlushIntelWriteBuffer(IntelUnitAt(UnitIndex)^);
end;

function WidestAddressWidth(constref TheUnit: TIntelUnit): QWord;
var
  Supported: QWord;
begin
  Supported := (TheUnit.Capability shr 8) and $1F;
  Result := 0;
  while (Result < 4) and ((Supported shr (Result + 1)) <> 0) do
    Inc(Result);
end;

function Attach(Domain: PDmaDomain; Segment, RequesterId: Word; UnitIndex: Integer): Boolean;
var
  TheUnit: PIntelUnit;
  Context: PQWord;
  Entry: PQWord;
  Low: QWord;
  High: QWord;
  OldDomainId: LongWord;
  Source: PDmaDomain;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  if (UnitIndex < 0) or (UnitIndex >= IntelUnitCount) then
    Exit;
  TheUnit := IntelUnitAt(UnitIndex);
  PreviousLevel := AcquireSpinLock(Lock);
  Context := ContextTableOf(UnitIndex, RequesterId shr 8);
  ReleaseSpinLock(Lock, PreviousLevel);
  if Context = nil then
    Exit;
  Entry := @Context[(RequesterId and $FF) * 2];
  { A present entry is taken away first, and what was cached of it. }
  if (Entry[0] and ContextPresent) <> 0 then
  begin
    OldDomainId := LongWord((Entry[1] shr 8) and $FFFF);
    Entry[0] := Entry[0] and not ContextPresent;
    FlushForUnit(UnitIndex, Entry, 16);
    QueueIntelDescriptor(TheUnit^, IntelDescriptorContextCache or ContextGranularityDevice or
      (QWord(OldDomainId) shl 16) or (QWord(RequesterId) shl 32), 0);
    QueueDomainIotlb(TheUnit^, OldDomainId);
    WaitForIntelQueue(TheUnit^);
    Entry[0] := 0;
    Entry[1] := 0;
    FlushForUnit(UnitIndex, Entry, 16);
  end;
  Result := True;
  if Domain^.Kind = DmaDomainBlocked then
    Exit;
  Source := Domain;
  if (Domain^.Kind = DmaDomainIdentity) and not Tables[UnitIndex].PassThrough then
  begin
    Source := IdentityFallback;
    if Source = nil then
      Exit(False);
  end;
  if Source^.Kind = DmaDomainIdentity then
  begin
    Low := ContextPresent or ContextPassThrough;
    High := WidestAddressWidth(TheUnit^) or (QWord(PassThroughDomainId) shl 8);
  end
  else
  begin
    Low := ContextPresent or Source^.Table.RootPhysical;
    High := QWord(Source^.Table.Levels - 2) or (QWord(Source^.Id and $FFFF) shl 8);
  end;
  Entry[1] := High;
  Entry[0] := Low;
  FlushForUnit(UnitIndex, Entry, 16);
  if (TheUnit^.Capability and IntelCapabilityCachingMode) <> 0 then
  begin
    QueueIntelDescriptor(TheUnit^, IntelDescriptorContextCache or ContextGranularityDevice or
      (QWord(RequesterId) shl 32), 0);
    QueueDomainIotlb(TheUnit^, LongWord((High shr 8) and $FFFF));
    WaitForIntelQueue(TheUnit^);
  end
  else
    FlushIntelWriteBuffer(TheUnit^);
end;

procedure AddReservedRegions(Domain: PDmaDomain; Segment, RequesterId: Word);
var
  Index: Integer;
  Region: TDmarReservedRegion;
  Pci: PPciDevice;
begin
  for Index := 0 to IntelDmar^.ScopeCount - 1 do
    if (IntelDmar^.Scopes[Index].OwnerKind = DmarOwnerReservedRegion) and ScopeCovers(Index, Segment, RequesterId) then
    begin
      Region := IntelDmar^.ReservedRegions[IntelDmar^.Scopes[Index].OwnerIndex];
      if Region.Limit > Region.Base then
        MapDmaIdentityRange(Domain, Region.Base, Region.Limit - Region.Base + 1, IommuAccessRead or IommuAccessWrite);
    end;
  { The floppy controller behind an ISA bridge does DMA below 16 MiB. }
  Pci := FindPciFunction(Segment, RequesterId shr 8, (RequesterId shr 3) and $1F, RequesterId and 7);
  if (Pci <> nil) and (Pci^.ClassCode = PciClassBridge) and (Pci^.Subclass = 1) then
    MapDmaIdentityRange(Domain, 0, FloppyWindowBytes, IommuAccessRead or IommuAccessWrite);
end;

{ --- Faults --------------------------------------------------------------------------- }

function ReasonText(Reason: LongWord): PChar;
begin
  case Reason of
    1: Result := '(root entry not present)';
    2: Result := '(context entry not present)';
    3: Result := '(invalid context entry)';
    4: Result := '(beyond the address width)';
    5: Result := '(page not writable)';
    6: Result := '(page not readable)';
    7: Result := '(bad next table pointer)';
    8: Result := '(bad root table address)';
    9: Result := '(bad context table pointer)';
    $A: Result := '(reserved bits in a root entry)';
    $B: Result := '(reserved bits in a context entry)';
    $C: Result := '(reserved bits in a page entry)';
    $D: Result := '(translation blocked)';
  else
    Result := nil;
  end;
end;

procedure PollUnit(var TheUnit: TIntelUnit);
var
  Status: LongWord;
  Index: LongWord;
  Count: LongWord;
  RecordOffset: LongWord;
  Data: LongWord;
  Source: Word;
  Address: QWord;
  Steps: LongWord;
begin
  Status := ReadIntel32(TheUnit, RegisterIntelFaultStatus);
  if (Status and (IntelFaultPending or IntelFaultOverflow)) = 0 then
    Exit;
  Count := LongWord((TheUnit.Capability shr 40) and $FF) + 1;
  RecordOffset := LongWord((TheUnit.Capability shr 24) and $3FF) * 16;
  Index := (Status shr IntelFaultIndexShift) and $FF;
  if Index >= Count then
    Index := 0;
  Steps := 0;
  while ((Status and IntelFaultPending) <> 0) and (Steps < Count) do
  begin
    Data := ReadIntel32(TheUnit, RecordOffset + Index * 16 + 12);
    if (Data and FaultRecordFlag) = 0 then
      Break;
    Source := Word(ReadIntel32(TheUnit, RecordOffset + Index * 16 + 8) and $FFFF);
    Address := ReadIntel64(TheUnit, RecordOffset + Index * 16) and not QWord($FFF);
    WriteIntel32(TheUnit, RecordOffset + Index * 16 + 12, FaultRecordFlag);
    ReportDmaFault(TheUnit.Segment, Source, Address, ((Data shr 30) and 1) = 0, Data and $FF,
      ReasonText(Data and $FF));
    Index := (Index + 1) mod Count;
    Inc(Steps);
  end;
  { PFO, PPF and PRO cleared. }
  WriteIntel32(TheUnit, RegisterIntelFaultStatus, IntelFaultOverflow or IntelFaultPending or (LongWord(1) shl 7));
end;

procedure PollFaults;
var
  Index: Integer;
begin
  for Index := 0 to IntelUnitCount - 1 do
    PollUnit(IntelUnitAt(Index)^);
end;

{ --- Starting ------------------------------------------------------------------------- }

procedure ApplyChipsetQuirks;
var
  Host: PPciDevice;
begin
  Host := FindPciFunction(0, 0, 0, 0);
  if (Host <> nil) and (Host^.VendorId = $8086) then
    case Host^.DeviceId of
      $2A40, $2E00, $2E10, $2E20, $2E30, $2E40, $2E90:
        SetIntelWriteBufferQuirk;
    end;
end;

{ igfx_skip_te_disable: the graphics may hang when its unit's
  translation is turned off under it. }
function GraphicsMustKeepTranslation: Boolean;
var
  Graphics: PPciDevice;
begin
  Result := False;
  Graphics := FindPciFunction(0, 0, 2, 0);
  if (Graphics = nil) or (Graphics^.VendorId <> $8086) or (Graphics^.ClassCode <> $03) then
    Exit;
  case Graphics^.DeviceId shr 8 of
    $45, $46, $4C, $4E, $8A, $98, $9A, $A7, $7D:
      Result := True;
  end;
end;

{ A unit whose scope is the graphics function alone. }
function UnitIsGraphicsOnly(Index: Integer): Boolean;
var
  Scope: Integer;
  Found: Integer;
  Pci: PPciDevice;
begin
  Found := 0;
  Result := False;
  for Scope := 0 to IntelDmar^.ScopeCount - 1 do
    if (IntelDmar^.Scopes[Scope].OwnerKind = DmarOwnerUnit) and (IntelDmar^.Scopes[Scope].OwnerIndex = Index) and
       ((IntelDmar^.Scopes[Scope].Kind = DmarScopeEndpoint) or (IntelDmar^.Scopes[Scope].Kind = DmarScopeBridge)) then
    begin
      Inc(Found);
      if not Scopes[Scope].Valid then
        Exit(False);
      Pci := FindPciFunction(Scopes[Scope].Segment, Scopes[Scope].Id shr 8, (Scopes[Scope].Id shr 3) and $1F,
        Scopes[Scope].Id and 7);
      if (Pci = nil) or (Pci^.ClassCode <> $03) then
        Exit(False);
    end;
  Result := Found > 0;
end;

function ChooseTables: Boolean;
var
  Index: Integer;
  All3: Boolean;
  All4: Boolean;
  All5: Boolean;
  Supported: QWord;
  Width: Integer;
  Smallest: Integer;
  TheUnit: PIntelUnit;
  Limit: LongWord;
begin
  All3 := True;
  All4 := True;
  All5 := True;
  Smallest := 64;
  DomainIdLimit := $10000;
  for Index := 0 to IntelUnitCount - 1 do
  begin
    TheUnit := IntelUnitAt(Index);
    Supported := (TheUnit^.Capability shr 8) and $1F;
    All3 := All3 and ((Supported and 2) <> 0);
    All4 := All4 and ((Supported and 4) <> 0);
    All5 := All5 and ((Supported and 8) <> 0);
    Width := Integer((TheUnit^.Capability shr 16) and $3F) + 1;
    if Width < Smallest then
      Smallest := Width;
    Limit := LongWord(1) shl (4 + 2 * (TheUnit^.Capability and 7));
    if Limit < DomainIdLimit then
      DomainIdLimit := Limit;
    Tables[Index].Coherent := (TheUnit^.ExtendedCapability and IntelExtendedCoherent) <> 0;
    Tables[Index].PassThrough := (TheUnit^.ExtendedCapability and IntelExtendedPassThrough) <> 0;
    if not Tables[Index].Coherent then
      AnyNonCoherent := True;
  end;
  if All4 then
    TableLevels := 4
  else if All3 then
    TableLevels := 3
  else if All5 then
    TableLevels := 5
  else
    Exit(False);
  DeviceAddressBits := 12 + 9 * TableLevels;
  if Smallest < DeviceAddressBits then
    DeviceAddressBits := Smallest;
  Result := True;
end;

function MakeRootTables: Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to IntelUnitCount - 1 do
  begin
    Tables[Index].RootPhysical := AllocateZeroedPhysicalPage(PageUsagePageTable);
    if Tables[Index].RootPhysical = 0 then
      Exit;
    Tables[Index].Root := PQWord(PhysicalToVirtual(Tables[Index].RootPhysical));
    FlushForUnit(Index, Tables[Index].Root, PageSize);
  end;
  Result := True;
end;

procedure WriteUnitLines;
var
  Index: Integer;
  TheUnit: PIntelUnit;
begin
  for Index := 0 to IntelUnitCount - 1 do
  begin
    TheUnit := IntelUnitAt(Index);
    DebugBeginMessage;
    DebugWriteTag('iommu');
    DebugWrite('VT-d unit ');
    DebugWriteDecimal(Index);
    DebugWrite(' at 0x');
    DebugWriteHex(IntelDmar^.Units[Index].RegisterBase, 1);
    DebugWrite(': CAP 0x');
    DebugWriteHex(TheUnit^.Capability, 16);
    DebugWrite(', ECAP 0x');
    DebugWriteHex(TheUnit^.ExtendedCapability, 16);
    if TheUnit^.IncludesAll then
      DebugWrite(', include-all');
    if Tables[Index].IsGraphicsOnly then
      DebugWrite(', graphics');
    if (TheUnit^.Capability and IntelCapabilityCachingMode) <> 0 then
      DebugWrite(', caching mode');
    if not Tables[Index].Coherent then
      DebugWrite(', not coherent');
    if not Tables[Index].PassThrough then
      DebugWrite(', no pass-through');
    DebugWriteLine('');
    DebugEndMessage;
  end;
  DebugBeginMessage;
  DebugWriteTag('iommu');
  DebugWriteDecimal(TableLevels);
  DebugWrite('-level tables, ');
  DebugWriteDecimal(IntelDmar^.ReservedRegionCount);
  DebugWrite(' reserved regions');
  if (IntelDmar^.Flags and DmarFlagDmaControlOptIn) <> 0 then
    DebugWrite(', firmware asks for DMA protection');
  DebugWriteLine('');
  DebugEndMessage;
end;

function StartIntelDmaRemapping(Mode: Integer): Boolean;
var
  Operations: TDmaRemapOperations;
  Index: Integer;
  TheUnit: PIntelUnit;
  KeepGraphics: Boolean;
begin
  Result := False;
  InitializeSpinLock(Lock);
  if not FindIntelUnits then
    Exit;
  for Index := 0 to IntelUnitCount - 1 do
    if (IntelUnitAt(Index)^.ExtendedCapability and IntelExtendedQueuedInvalidation) = 0 then
    begin
      DebugBeginMessage;
      DebugWriteTag('iommu');
      DebugWriteLine('a VT-d unit has no queued invalidation: DMA is not remapped');
      DebugEndMessage;
      Exit;
    end;
  if not ChooseTables or not MakeRootTables then
    Exit;
  ResolveScopes;
  ApplyChipsetQuirks;
  KeepGraphics := GraphicsMustKeepTranslation;
  for Index := 0 to IntelUnitCount - 1 do
    Tables[Index].IsGraphicsOnly := UnitIsGraphicsOnly(Index);
  WriteUnitLines;
  { Translation firmware left on is turned off first. }
  for Index := 0 to IntelUnitCount - 1 do
  begin
    TheUnit := IntelUnitAt(Index);
    if (ReadIntel32(TheUnit^, RegisterIntelGlobalStatus) and IntelCommandTranslationEnable) <> 0 then
      if not (KeepGraphics and Tables[Index].IsGraphicsOnly) then
        DisableIntelTranslation(TheUnit^);
  end;
  { Every function's context entry before translation goes on, so no
    known function faults while it is turned on. }
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.Name := 'VT-d';
  Operations.AddressBits := DeviceAddressBits;
  Operations.UnitOf := @UnitOf;
  Operations.CreateDomain := @CreateDomain;
  Operations.DestroyDomain := @DestroyDomain;
  Operations.Attach := @Attach;
  Operations.FlushRange := @FlushRange;
  Operations.FlushAfterMap := @FlushAfterMap;
  Operations.AddReservedRegions := @AddReservedRegions;
  Operations.PollFaults := @PollFaults;
  Operations.RemapsInterrupts := InterruptRemappingKind = RemappingIntel;
  for Index := 0 to IntelUnitCount - 1 do
    EnableIntelQueue(IntelUnitAt(Index)^, False);
  if not StartDmaRemapping(Operations, TDmaRemappingMode(Mode)) then
    Exit;
  for Index := 0 to IntelUnitCount - 1 do
    if not EnableIntelTranslation(IntelUnitAt(Index)^, Tables[Index].RootPhysical) then
    begin
      DebugBeginMessage;
      DebugWriteTag('iommu');
      DebugWrite('VT-d unit ');
      DebugWriteDecimal(Index);
      DebugWriteLine(' did not turn translation on');
      DebugEndMessage;
    end;
  Result := True;
end;

end.
