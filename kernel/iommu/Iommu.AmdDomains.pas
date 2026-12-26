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
  DMA remapping on AMD-Vi: Io.DmaRemapping's domains as device table
  entries (Hal.AmdIommuUnits), the behaviour of Linux's amd_iommu
  (written from it and the AMD I/O Virtualization Technology
  specification, not translated: the Linux files are GPL-2.0-only).

  Domains: ids from 1 (0 is never used); a translated domain's entry
  is V, TV, IR, IW, mode 3 (a three-level v1 table, 39-bit device
  addresses, the depth Linux starts with) and the root table; the
  identity domain's is V, TV, IR, IW with mode 0; the blocking
  domain's V and TV only (no access: what Linux gives every device id
  it does not know). Page entries have FC set (coherent), 2 MiB pages
  where a mapping allows.

  Invalidation: INVALIDATE_IOMMU_PAGES for the domain id on every
  IOMMU, the address and size encoded as Linux's build_inv_address
  (S set, the low bits ones up to the size), PDE always set (cut
  2 MiB pages change directory entries), then COMPLETION_WAIT. IOMMUs
  that cache absent entries (NpCache, bit 26 of the capability header:
  emulated ones) are also told about new mappings.

  Reserved regions: the IVRS's IVMD unity ranges (types 20h all
  devices, 21h one, 22h a range) mapped one to one with their IR/IW;
  exclusion ranges likewise (Linux maps them as unity ranges too). The
  HyperTransport range 0xFD_0000_0000-0xFF_FFFF_FFFF lies above the
  39-bit space and needs no reservation.

  Faults: the event log (512 entries) read every 100 ms by the fault
  thread; IO_PAGE_FAULT events go to ReportDmaFault with the device
  id, address and RW flag; the others (illegal device table entry,
  table walk errors, illegal or failed commands, invalidation time-out)
  get a log line of their own. An overflowed log is restarted.

  The IOMMU's own PCI function and device ids the IVRS does not cover
  are not translated by it; ids with no PCI function behind them (the
  I/O APIC's and HPET's, ACPI-named devices) are left in the blocking
  domain: none of our drivers does DMA for them.
}
unit Iommu.AmdDomains;

{$mode objfpc}

interface

{ Turns the IOMMUs on for DMA and starts Io.DmaRemapping on them in
  Mode (Io.DmaRemapping's TDmaRemappingMode); False if there is no
  AMD IOMMU. }
function StartAmdDmaRemapping(Mode: Integer): Boolean;

implementation

uses
  Hal.InterruptRemapping,
  Runtime.Memory,
  Memory.Layout,
  Firmware.IvrsTable,
  Hal.AmdIommuUnits,
  Io.Pci,
  Io.DmaRemapping,
  Iommu.PageTables,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Debug.Output;

const
  TranslatedLevels = 3;
  TranslatedMode = 3;
  AddressBits = 39;
  CapabilityNpCache = LongWord(1) shl 26;
  AllPagesAddress = QWord($7FFFFFFFFFFFF000);
  InvalidateSize = 1;
  InvalidateDirectoryEntries = 2;
  EventIoPageFault = 2;
  EventFlagWrite = $020;
  EventFlagPresent = $010;
  EventFlagInterrupt = $008;
  EventLogBytes = AmdEventLogEntries * AmdEventBytes;
  MaximumDomainId = $FFFF;

var
  NextDomainId: LongWord = 1;
  DomainIdLock: TSpinLock;
  NpCache: Boolean = False;

{ --- Domains --------------------------------------------------------------------- }

function CreateDomain(Domain: PDmaDomain): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  PreviousLevel := AcquireSpinLock(DomainIdLock);
  if NextDomainId <= MaximumDomainId then
  begin
    Domain^.Id := NextDomainId;
    Inc(NextDomainId);
    Result := True;
  end;
  ReleaseSpinLock(DomainIdLock, PreviousLevel);
  if not Result or (Domain^.Kind <> DmaDomainTranslated) then
    Exit;
  Result := CreateDomainPageTable(Domain, IommuTableAmdV1, TranslatedLevels, nil);
  Domain^.Table.ForceCoherent := True;
  Domain^.Table.AllowLargePages := True;
end;

procedure DestroyDomain(Domain: PDmaDomain);
begin
  if Domain^.Kind = DmaDomainTranslated then
    DestroyIommuPageTable(Domain^.Table);
end;

function Attach(Domain: PDmaDomain; Segment, RequesterId: Word; UnitIndex: Integer): Boolean;
var
  Word0: QWord;
begin
  Result := RequesterId < AmdDeviceIdLimit;
  if not Result then
    Exit;
  case Domain^.Kind of
    DmaDomainTranslated:
      Word0 := AmdEntryValid or AmdEntryTranslationValid or AmdEntryRead or AmdEntryWrite or
        (QWord(TranslatedMode) shl AmdEntryModeShift) or Domain^.Table.RootPhysical;
    DmaDomainIdentity:
      Word0 := AmdEntryValid or AmdEntryTranslationValid or AmdEntryRead or AmdEntryWrite;
  else
    Word0 := AmdEntryValid or AmdEntryTranslationValid;
  end;
  SetAmdTranslationEntry(RequesterId, Word0, Domain^.Id and $FFFF);
end;

{ build_inv_address: [Address, Last] as one naturally aligned power of
  two range. }
function InvalidationAddress(Address, Last: QWord): QWord;
var
  Different: QWord;
  Bits: Integer;
begin
  Address := Address and not QWord($FFF);
  Different := Address xor Last;
  Bits := 0;
  while (Bits < 64) and ((Different shr Bits) <> 0) do
    Inc(Bits);
  if Bits <= 12 then
    Exit(Address);
  if Bits > 52 then
    Exit(AllPagesAddress or InvalidateSize);
  if Bits > 13 then
    Address := Address or (((QWord(1) shl (Bits - 1)) - 1) and not QWord($FFF));
  Result := Address or InvalidateSize;
end;

procedure InvalidatePages(Domain: PDmaDomain; Iova, Bytes: QWord);
var
  Address: QWord;
  Index: Integer;
begin
  if Bytes = 0 then
    Address := AllPagesAddress or InvalidateSize
  else
    Address := InvalidationAddress(Iova, Iova + Bytes - 1);
  Address := Address or InvalidateDirectoryEntries;
  for Index := 0 to AmdIommuCount - 1 do
  begin
    QueueAmdCommand(AmdIommuAt(Index)^, 0, (Domain^.Id and $FFFF) or (AmdCommandInvalidatePages shl 28),
      LongWord(Address), LongWord(Address shr 32));
    WaitForAmdCommands(AmdIommuAt(Index)^);
  end;
end;

procedure FlushRange(Domain: PDmaDomain; Iova, Bytes: QWord);
begin
  InvalidatePages(Domain, Iova, Bytes);
end;

procedure FlushAfterMap(Domain: PDmaDomain; Iova, Bytes: QWord);
begin
  if NpCache then
    InvalidatePages(Domain, Iova, Bytes);
end;

function UnitOf(Segment, RequesterId: Word; out UnitIndex: Integer): Boolean;
begin
  UnitIndex := IvrsUnitOf(AmdIvrs^, RequesterId);
  Result := (UnitIndex >= 0) and (AmdIvrs^.Units[UnitIndex].Segment = Segment) and
    (RequesterId <> AmdIvrs^.Units[UnitIndex].DeviceId);
end;

function FirmwareAliasOf(Segment, RequesterId: Word): LongInt;
begin
  Result := IvrsAliasOf(AmdIvrs^, RequesterId);
end;

procedure AddReservedRegions(Domain: PDmaDomain; Segment, RequesterId: Word);
var
  Index: Integer;
  Access: Byte;
  Definition: TIvrsMemoryDefinition;
begin
  for Index := 0 to AmdIvrs^.MemoryDefinitionCount - 1 do
  begin
    Definition := AmdIvrs^.MemoryDefinitions[Index];
    if (RequesterId < Definition.First) or (RequesterId > Definition.Last) then
      Continue;
    if (Definition.Flags and IvmdFlagExclusionRange) <> 0 then
      Access := IommuAccessRead or IommuAccessWrite
    else
    begin
      if (Definition.Flags and IvmdFlagUnity) = 0 then
        Continue;
      Access := 0;
      if (Definition.Flags and IvmdFlagRead) <> 0 then
        Access := Access or IommuAccessRead;
      if (Definition.Flags and IvmdFlagWrite) <> 0 then
        Access := Access or IommuAccessWrite;
    end;
    if Access <> 0 then
      MapDmaIdentityRange(Domain, Definition.Start, Definition.Length, Access);
  end;
end;

{ --- Faults ------------------------------------------------------------------------ }

function EventName(EventType: LongWord): PChar;
begin
  case EventType of
    1: Result := 'illegal device table entry';
    3: Result := 'device table hardware error';
    4: Result := 'page table hardware error';
    5: Result := 'illegal command';
    6: Result := 'command hardware error';
    7: Result := 'IOTLB invalidation time-out';
    8: Result := 'invalid device request';
    9: Result := 'invalid page request';
    $D: Result := 'RMP page fault';
  else
    Result := 'event';
  end;
end;

procedure WriteOtherEvent(EventType, DeviceId: LongWord; Address: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('iommu');
  DebugWrite('AMD-Vi ');
  DebugWrite(EventName(EventType));
  DebugWrite(' (type ');
  DebugWriteDecimal(EventType);
  DebugWrite(') from ');
  DebugWriteHex(DeviceId shr 8, 2);
  DebugWrite(':');
  DebugWriteHex((DeviceId shr 3) and $1F, 2);
  DebugWrite('.');
  DebugWriteDecimal(DeviceId and 7);
  DebugWrite(' at 0x');
  DebugWriteHex(Address, 1);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure PollIommu(var Iommu: TAmdIommu);
var
  Head: LongWord;
  Tail: LongWord;
  Entry: PLongWord;
  EventType: LongWord;
  DeviceId: LongWord;
  Flags: LongWord;
  Address: QWord;
  Status: QWord;
  Text: PChar;
begin
  Status := ReadAmdRegister(Iommu, RegisterAmdStatus);
  Head := LongWord(ReadAmdRegister(Iommu, RegisterAmdEventHead)) and (EventLogBytes - 1) and not $F;
  Tail := LongWord(ReadAmdRegister(Iommu, RegisterAmdEventTail)) and (EventLogBytes - 1) and not $F;
  while Head <> Tail do
  begin
    Entry := PLongWord(Iommu.Events + Head);
    EventType := (Entry[1] shr 28) and $F;
    { Not written out yet: next time. }
    if EventType = 0 then
      Break;
    DeviceId := Entry[0] and $FFFF;
    Flags := (Entry[1] shr 16) and $FFF;
    Address := QWord(Entry[2]) or (QWord(Entry[3]) shl 32);
    if EventType = EventIoPageFault then
    begin
      if (Flags and EventFlagInterrupt) <> 0 then
        Text := 'I/O page fault (interrupt request)'
      else if (Flags and EventFlagPresent) <> 0 then
        Text := 'I/O page fault (no permission)'
      else
        Text := 'I/O page fault (not mapped)';
      ReportDmaFault(Iommu.Segment, Word(DeviceId), Address, (Flags and EventFlagWrite) <> 0, Flags, Text);
    end
    else
      WriteOtherEvent(EventType, DeviceId, Address);
    Entry[0] := 0;
    Entry[1] := 0;
    Entry[2] := 0;
    Entry[3] := 0;
    Head := (Head + AmdEventBytes) mod EventLogBytes;
    WriteAmdRegister(Iommu, RegisterAmdEventHead, Head);
  end;
  if (Status and AmdStatusEventOverflow) <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('iommu');
    DebugWriteLine('AMD-Vi event log overflowed: restarted');
    DebugEndMessage;
    RestartAmdEventLog(Iommu);
  end
  else if (Status and AmdStatusEventInterrupt) <> 0 then
    WriteAmdRegister(Iommu, RegisterAmdStatus, AmdStatusEventInterrupt);
end;

procedure PollFaults;
var
  Index: Integer;
begin
  for Index := 0 to AmdIommuCount - 1 do
    PollIommu(AmdIommuAt(Index)^);
end;

{ --- Starting ------------------------------------------------------------------------ }

procedure ReadNpCache;
var
  Index: Integer;
  Iommu: PAmdIommu;
  Pci: PPciDevice;
begin
  for Index := 0 to AmdIommuCount - 1 do
  begin
    Iommu := AmdIommuAt(Index);
    Pci := FindPciFunction(Iommu^.Segment, Iommu^.DeviceId shr 8, (Iommu^.DeviceId shr 3) and $1F,
      Iommu^.DeviceId and 7);
    if (Pci <> nil) and (Iommu^.CapabilityOffset <> 0) and
       ((PciRead32(Pci, Iommu^.CapabilityOffset) and CapabilityNpCache) <> 0) then
      NpCache := True;
  end;
end;

procedure WriteUnitLine(Mode: Integer);
var
  Index: Integer;
  Iommu: PAmdIommu;
begin
  for Index := 0 to AmdIommuCount - 1 do
  begin
    Iommu := AmdIommuAt(Index);
    DebugBeginMessage;
    DebugWriteTag('iommu');
    DebugWrite('AMD-Vi at ');
    DebugWriteHex(Iommu^.DeviceId shr 8, 2);
    DebugWrite(':');
    DebugWriteHex((Iommu^.DeviceId shr 3) and $1F, 2);
    DebugWrite('.');
    DebugWriteDecimal(Iommu^.DeviceId and 7);
    DebugWrite(', IVHD type 0x');
    DebugWriteHex(AmdIvrs^.TargetBlockType, 2);
    DebugWrite(', EFR 0x');
    DebugWriteHex(Iommu^.Features, 16);
    DebugWrite(', ');
    DebugWriteDecimal(AmdDeviceIdLimit);
    DebugWrite(' device ids');
    if NpCache then
      DebugWrite(', caches absent entries');
    if (AmdIvrs^.Info and IvrsInfoDmaProtection) <> 0 then
      DebugWrite(', firmware asks for DMA protection');
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

function StartAmdDmaRemapping(Mode: Integer): Boolean;
var
  Operations: TDmaRemapOperations;
begin
  Result := False;
  InitializeSpinLock(DomainIdLock);
  if not FindAmdIommus then
    Exit;
  if not StartAmdIommus(False, False, True) then
  begin
    DebugBeginMessage;
    DebugWriteTag('iommu');
    DebugWriteLine('AMD-Vi did not start: DMA is not remapped');
    DebugEndMessage;
    Exit;
  end;
  ReadNpCache;
  WriteUnitLine(Mode);
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.Name := 'AMD-Vi';
  Operations.AddressBits := AddressBits;
  Operations.UnitOf := @UnitOf;
  Operations.FirmwareAliasOf := @FirmwareAliasOf;
  Operations.CreateDomain := @CreateDomain;
  Operations.DestroyDomain := @DestroyDomain;
  Operations.Attach := @Attach;
  Operations.FlushRange := @FlushRange;
  Operations.FlushAfterMap := @FlushAfterMap;
  Operations.AddReservedRegions := @AddReservedRegions;
  Operations.PollFaults := @PollFaults;
  Operations.RemapsInterrupts := InterruptRemappingKind = RemappingAmd;
  Result := StartDmaRemapping(Operations, TDmaRemappingMode(Mode));
  if Result then
    BlockUnusedAmdDeviceEntries;
end;

end.
