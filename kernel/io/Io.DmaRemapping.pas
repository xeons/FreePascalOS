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
  DMA remapping: which memory each PCI function may reach through the
  IOMMU (docs/architecture/iommu.md). The IOMMU drivers
  (Iommu.AmdDomains, Iommu.IntelDomains) program the hardware; this
  unit keeps the domains, the groups and the device addresses.

  A domain is what a set of requester ids sees: identity (physical
  addresses as they are), translated (its own page table and device
  address space, Io.IovaAllocator and Iommu.PageTables) or blocking
  (nothing). Functions that cannot be kept apart share one domain: a
  group is the functions whose DMA can come with each other's ids
  (Io.DmaAliases: bridges, quirks, the firmware's aliases) or reach
  each other without the IOMMU (no ACS), as Linux's pci_device_group.

  Io.Dma asks here: a translated function's buffers get device
  addresses from its domain (below 4 GiB first, as Linux's
  iommu_dma_alloc_iova; aligned to their size up to the alignment
  asked), the pages mapped with the access the direction needs. The
  device addresses of PCI windows (another function's BARs, reached
  peer to peer) and of the interrupt window (0xFEE00000-0xFEEFFFFF)
  are never given out; the firmware's reserved regions (Intel RMRRs,
  AMD IVMD unity ranges) are mapped one to one.

  Unmapping in strict mode (the default) invalidates the IOMMU's
  cache for the range before the device address may be given out
  again. Lazy mode (iommuflush=lazy) queues the freed ranges and
  invalidates the whole domain once for many (at 64 ranges, or 10 ms
  after the first): fewer invalidations, but a device may reach a
  freed page for up to 10 ms (Linux's iommu.strict=0 trade).

  Faults are read by the IOMMU driver on the "IommuFaults" thread
  (every 100 ms: the IOMMUs' interrupts are not used, the kernel has
  few device vectors) and reported here per function: logged (five
  lines, then one line a second with the count), the driver's handler
  called (its recovery), and a function whose DMA keeps faulting (32
  faults in a second) with no handler fenced: put in the blocking
  domain, with a log line.
}
unit Io.DmaRemapping;

{$mode objfpc}

interface

uses
  Io.IovaAllocator,
  Iommu.PageTables,
  Io.DmaAliases,
  Io.Pci,
  Kernel.SpinLock;

const
  { iommu=off|pt|on (off: no DMA remapping; pt: every function sees
    physical memory, except those behind hot plugged links; on: every
    function translated, graphics excepted while its drivers do not
    map). }
  OptionIommu = 'iommu';
  { iommuflush=strict|lazy. }
  OptionIommuFlush = 'iommuflush';

  MaximumDmaRemapDevices = MaximumPciDevices;
  LazyFlushCapacity = 64;
  LazyFlushMilliseconds = 10;

type
  TDmaRemappingMode = (DmaRemappingOff, DmaRemappingPassThrough, DmaRemappingTranslated);
  TDmaDomainKind = (DmaDomainIdentity, DmaDomainTranslated, DmaDomainBlocked);
  { The direction of a transfer: what the device does with the memory. }
  TDmaDirection = (DmaToDevice, DmaFromDevice, DmaBidirectional);

  TDmaPendingFree = record
    FirstPage: QWord;
    PageCount: QWord;
  end;

  PDmaDomain = ^TDmaDomain;
  TDmaDomain = record
    Kind: TDmaDomainKind;
    { The IOMMU's domain id (AMD's DomainID, Intel's DID). }
    Id: LongWord;
    Table: TIommuPageTable;
    Space: TIovaSpace;
    Lock: TSpinLock;
    PendingCount: Integer;
    PendingSince: QWord;
    Pending: array[0..LazyFlushCapacity - 1] of TDmaPendingFree;
    DeviceCount: Integer;
    { Invalidated at every unmap even in lazy mode (functions behind
      hot plugged links, as Linux treats untrusted devices). }
    AlwaysStrict: Boolean;
    VendorData: Pointer;
    MapCount: QWord;
    UnmapCount: QWord;
    FlushCount: QWord;
  end;

  PDmaRemapDevice = ^TDmaRemapDevice;
  { Called on the fault thread for each fault of Device (rate limited
    to the first in 100 ms). }
  TDmaFaultHandler = procedure(Device: PDmaRemapDevice; Address: QWord; IsWrite: Boolean; Context: Pointer);

  TDmaRemapDevice = record
    Pci: PPciDevice;
    Segment: Word;
    RequesterId: Word;
    Aliases: TDmaAliasList;
    UnitIndex: Integer;
    Group: Integer;
    { The domain the function's mappings are in (kept while fenced). }
    Domain: PDmaDomain;
    { Behind a hot plugged link: always translated. }
    External: Boolean;
    Fenced: Boolean;
    { Why the function sees physical memory, for the log; nil if it
      does not. }
    DirectReason: PChar;
    FaultCount: QWord;
    FaultsInWindow: LongWord;
    WindowStart: QWord;
    LinesInWindow: LongWord;
    SuppressedLines: QWord;
    FaultHandler: TDmaFaultHandler;
    FaultContext: Pointer;
    { A user-mode driver's DMA (EnterGrantDmaDomain): the translated
      domain of the function's own it has while a host drives it (kept
      for the function's next grant), and the domain it had before. }
    GrantDomain: PDmaDomain;
    DomainBeforeGrant: PDmaDomain;
  end;

  TDmaRemapOperations = record
    Name: PChar;
    { Device address bits of a translated domain. }
    AddressBits: Integer;
    { The IOMMU unit that sees requester Id; False if none does (its
      DMA is not translated). }
    UnitOf: function(Segment, RequesterId: Word; out UnitIndex: Integer): Boolean;
    { An id the firmware says requester Id's DMA also has, or -1. }
    FirmwareAliasOf: function(Segment, RequesterId: Word): LongInt;
    { The hardware side of a new domain: its id and, translated, its
      page table (Domain^.Table). }
    CreateDomain: function(Domain: PDmaDomain): Boolean;
    DestroyDomain: procedure(Domain: PDmaDomain);
    { Requester Id on unit UnitIndex now sees Domain. }
    Attach: function(Domain: PDmaDomain; Segment, RequesterId: Word; UnitIndex: Integer): Boolean;
    { Throws away what the IOMMUs cached of [Iova, Iova + Bytes) of
      Domain (Bytes 0: all of it), and waits. }
    FlushRange: procedure(Domain: PDmaDomain; Iova, Bytes: QWord);
    { After a mapping, where the IOMMU caches absent entries (Intel
      caching mode, AMD NpCache); nil if never. }
    FlushAfterMap: procedure(Domain: PDmaDomain; Iova, Bytes: QWord);
    { Told of every unmap of a translated domain at once, before any
      invalidation (the virtio IOMMU's UNMAP request: it keeps its own
      mappings, not the table); nil if the IOMMU reads the table. }
    UnmapRange: procedure(Domain: PDmaDomain; Iova, Bytes: QWord);
    { Maps the firmware's reserved regions for requester Id into a new
      translated domain (MapDmaIdentityRange, ReserveDmaRange). }
    AddReservedRegions: procedure(Domain: PDmaDomain; Segment, RequesterId: Word);
    { Reads the fault logs; ReportDmaFault for each. On the fault
      thread. }
    PollFaults: procedure;
    { Interrupt remapping is on through these IOMMUs (a DMA write to
      the interrupt window cannot forge an interrupt). }
    RemapsInterrupts: Boolean;
  end;
  PDmaRemapOperations = ^TDmaRemapOperations;

  { A built-in IOMMU driver the firmware tables of Iommu.Startup do not
    name (the virtio IOMMU, found by VIOT or the device tree): starts
    DMA remapping in Mode if it finds its IOMMU. }
  TDmaRemapStarter = function(Mode: TDmaRemappingMode): Boolean;

{ The virtio IOMMU's driver registers its start (Io.BuiltinDrivers,
  before Iommu.Startup runs). }
procedure RegisterVirtualIommuStarter(Starter: TDmaRemapStarter);
{ Iommu.Startup: no IVRS and no DMAR; the registered starter's answer,
  False if none. }
function StartVirtualIommu(Mode: TDmaRemappingMode): Boolean;

{ The mode the options ask for, DefaultMode if they do not. }
function DmaRemappingModeFromOptions(DefaultMode: TDmaRemappingMode): TDmaRemappingMode;
function DmaRemappingModeText(Mode: TDmaRemappingMode): PChar;

{ After the IOMMUs are on (the IOMMU driver): every PCI function in
  its group's domain, the fault thread started. }
function StartDmaRemapping(constref Operations: TDmaRemapOperations; Mode: TDmaRemappingMode): Boolean;
function DmaRemappingIsActive: Boolean;
function DmaRemappingMode: TDmaRemappingMode;
{ Functions found after boot (Io.PciHotplug): in domains before their
  drivers start; External: behind a hot plugged link. }
procedure AddDmaRemapFunctions(const Functions: array of PPciDevice; Count: Integer; External: Boolean);

{ Pci's remapping record (Io.PlatformDevices puts it in the DMA
  attributes), nil if its DMA is not remapped. }
function DmaRemapDeviceOf(Pci: PPciDevice): PDmaRemapDevice;
function FindDmaRemapDevice(Segment, RequesterId: Word): PDmaRemapDevice;
{ True if Device's mappings get device addresses of their own. }
function DmaRemapDeviceIsTranslated(Device: PDmaRemapDevice): Boolean;
{ The group Device is in (its first member's index; the device manager
  shows it), -1 for nil. }
function DmaRemapGroupOf(Device: PDmaRemapDevice): Integer;

{ A graphics or other driver that hands the device physical addresses
  asks for the identity domain (its group's), with a log line naming
  Reason; False once a translated mapping was made. }
function RequestDirectDma(Pci: PPciDevice; Reason: PChar): Boolean;

{ A user-mode driver's DMA (U5, Relay.PciDevices;
  docs/architecture/driver-framework-user-mode.md, "DMA"): Pci, alone in
  its group, is put in a translated domain of its own, empty but for
  the firmware's reserved regions (the same domain for the function's
  every grant: what one host mapped is unmapped before the next). nil
  and Refusal (GrantDmaRefused*) when that cannot be: no translation
  (DmaRemappingOff, pass-through, a function whose group sees physical
  memory), no interrupt remapping, a group of several functions, no
  memory for the domain. Passive level; bus mastering off. }
function EnterGrantDmaDomain(Pci: PPciDevice; out Refusal: LongWord): PDmaRemapDevice;
{ The grant ended (its buffers unmapped): Pci back in the domain it had
  before. }
procedure LeaveGrantDmaDomain(Pci: PPciDevice);
{ Whether the IOMMUs remap interrupts too. }
function DmaRemappingCoversInterrupts: Boolean;

{ Maps [Physical, Physical + Bytes) for Device: DeviceAddress the
  first byte's device address (offset kept). AlignmentBytes,
  BoundaryBytes and Limit (first device address it cannot use; 0
  none) as Io.Dma's attributes. }
function MapDmaPages(Device: PDmaRemapDevice; Physical, Bytes: QWord; Direction: TDmaDirection;
  AlignmentBytes, BoundaryBytes, Limit: QWord; out DeviceAddress: QWord): Boolean;
{ Maps scattered pages (Pages[0..PageCount-1], each 4 KiB) to one run
  of device addresses; DeviceAddress the first page's. }
function MapDmaPageList(Device: PDmaRemapDevice; Pages: PQWord; PageCount: QWord;
  Direction: TDmaDirection; BoundaryBytes, Limit: QWord; out DeviceAddress: QWord): Boolean;
{ Unmaps what MapDmaPages or MapDmaPageList gave (DeviceAddress and
  Bytes as given then: whole pages are taken). }
procedure UnmapDmaPages(Device: PDmaRemapDevice; DeviceAddress, Bytes: QWord);
{ For the IOMMU driver's CreateDomain: Domain's page table, its pages
  from physical memory. FlushLines nil when the IOMMU snoops. }
function CreateDomainPageTable(Domain: PDmaDomain; Format: TIommuTableFormat; Levels: Integer;
  FlushLines: TIommuFlushTableLines): Boolean;
{ For the IOMMU driver: [Start, Start + Bytes) reachable one to one in
  translated Domain (reserved, never given out). }
function MapDmaIdentityRange(Domain: PDmaDomain; Start, Bytes: QWord; Access: Byte): Boolean;

{ For the IOMMU driver: device addresses [Start, Start + Bytes) of
  translated Domain are never given out (and not mapped: the virtio
  IOMMU's reserved and MSI regions). }
procedure ReserveDmaRange(Domain: PDmaDomain; Start, Bytes: QWord);

{ For the IOMMU driver's fault reading: a fault of requester Id. }
procedure ReportDmaFault(Segment, RequesterId: Word; Address: QWord; IsWrite: Boolean; Reason: LongWord;
  ReasonText: PChar);
{ Drivers: Handler is called for faults of Pci's DMA (nil: none). }
procedure SetDmaFaultHandler(Pci: PPciDevice; Handler: TDmaFaultHandler; Context: Pointer);
{ Puts Pci's group in the blocking domain (its DMA reaches nothing)
  or back. }
function FenceDmaDevice(Pci: PPciDevice; Reason: PChar): Boolean;
function UnfenceDmaDevice(Pci: PPciDevice): Boolean;
{ Faults counted for Pci so far. }
function DmaFaultCount(Pci: PPciDevice): QWord;

{ Io.Dma: a buffer at Physical was mapped for Device at DeviceAddress
  (found again when freed, whoever rebuilt the buffer record); and
  the record taken back (False if Physical has none). }
function RememberDmaBuffer(Physical: QWord; Device: PDmaRemapDevice; DeviceAddress, Bytes: QWord): Boolean;
function ForgetDmaBuffer(Physical: QWord; out Device: PDmaRemapDevice; out DeviceAddress, Bytes: QWord): Boolean;

{ For the self test: the mode of flushing, and the domain counters. }
function DmaRemappingFlushIsLazy: Boolean;
procedure SetDmaRemappingFlushLazy(Lazy: Boolean);
{ Writes each function's group and domain (the debug shell). }
procedure WriteDmaRemappingSummary;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Abi.SystemCalls,
  Memory.Layout,
  Memory.PhysicalPages,
  Kernel.PriorityLevel,
  Kernel.Options,
  Kernel.Clock,
  Kernel.Scheduler,
  Processes.Thread,
  Debug.Output;

const
  InterruptWindowStart = QWord($FEE00000);
  InterruptWindowLast = QWord($FEEFFFFF);
  FourGibibytes = QWord($100000000);
  FaultPollMilliseconds = 100;
  FaultLinesPerWindow = 5;
  FaultWindowMilliseconds = 1000;
  FaultStormCount = 32;
  FaultThreadPriority = 20;
  MaximumWindows = 256;

type
  TPciWindow = record
    Segment: Word;
    First: QWord;
    Last: QWord;
  end;

  { A buffer Io.Dma allocated in a translated domain, found again by
    its physical address when it is freed. }
  TBufferRecord = record
    Physical: QWord;
    Device: PDmaRemapDevice;
    DeviceAddress: QWord;
    Bytes: QWord;
  end;
  PBufferRecord = ^TBufferRecord;

var
  Driver: TDmaRemapOperations;
  Active: Boolean = False;
  CurrentMode: TDmaRemappingMode = DmaRemappingOff;
  FlushLazy: Boolean = False;
  Devices: array[0..MaximumDmaRemapDevices - 1] of TDmaRemapDevice;
  DeviceCount: Integer = 0;
  DevicesLock: TSpinLock;
  IdentityDomain: TDmaDomain;
  BlockedDomain: TDmaDomain;
  GroupDomains: array[0..MaximumDmaRemapDevices - 1] of PDmaDomain;
  Windows: array[0..MaximumWindows - 1] of TPciWindow;
  WindowCount: Integer = 0;

{ --- Options ---------------------------------------------------------------------- }

var
  VirtualIommuStarter: TDmaRemapStarter = nil;

procedure RegisterVirtualIommuStarter(Starter: TDmaRemapStarter);
begin
  VirtualIommuStarter := Starter;
end;

function StartVirtualIommu(Mode: TDmaRemappingMode): Boolean;
begin
  Result := Assigned(VirtualIommuStarter) and VirtualIommuStarter(Mode);
end;

function DmaRemappingModeFromOptions(DefaultMode: TDmaRemappingMode): TDmaRemappingMode;
var
  Value: array[0..15] of Char;
begin
  Result := DefaultMode;
  if not GetKernelOptionValue(OptionIommu, @Value[0], SizeOf(Value)) then
    Exit;
  if TextIsEqual(@Value[0], 'off') or TextIsEqual(@Value[0], '0') then
    Result := DmaRemappingOff
  else if TextIsEqual(@Value[0], 'pt') or TextIsEqual(@Value[0], 'passthrough') then
    Result := DmaRemappingPassThrough
  else if TextIsEqual(@Value[0], 'on') or TextIsEqual(@Value[0], '1') or TextIsEqual(@Value[0], 'strict') then
    Result := DmaRemappingTranslated;
end;

function DmaRemappingModeText(Mode: TDmaRemappingMode): PChar;
begin
  case Mode of
    DmaRemappingOff: Result := 'off';
    DmaRemappingPassThrough: Result := 'pass-through';
  else
    Result := 'translated';
  end;
end;

function DmaRemappingIsActive: Boolean;
begin
  Result := Active;
end;

function DmaRemappingMode: TDmaRemappingMode;
begin
  Result := CurrentMode;
end;

function DmaRemappingFlushIsLazy: Boolean;
begin
  Result := FlushLazy;
end;

procedure SetDmaRemappingFlushLazy(Lazy: Boolean);
begin
  FlushLazy := Lazy;
end;

{ --- Storage for the device address lists ------------------------------------------ }

{ Runs live in physical pages (the lists grow under spin locks). }
function GrowRuns(Old: PIovaRun; Count, OldCapacity, NewCapacity: LongInt): PIovaRun;
var
  Pages: QWord;
  Physical: QWord;
begin
  Pages := (QWord(NewCapacity) * SizeOf(TIovaRun) + PageSize - 1) div PageSize;
  Physical := AllocateZeroedContiguousPhysicalPages(Pages, High(TPhysicalAddress), PageUsageGeneral);
  if Physical = 0 then
    Exit(nil);
  Result := PIovaRun(PhysicalToVirtual(Physical));
  if Old <> nil then
  begin
    if Count > 0 then
      CopyMemory(Result, Old, QWord(Count) * SizeOf(TIovaRun));
    FreePhysicalRun(WindowVirtualToPhysical(Old), (QWord(OldCapacity) * SizeOf(TIovaRun) + PageSize - 1) div PageSize);
  end;
end;

procedure ReleaseRuns(Runs: PIovaRun; Capacity: LongInt);
begin
  if Runs <> nil then
    FreePhysicalRun(WindowVirtualToPhysical(Runs), (QWord(Capacity) * SizeOf(TIovaRun) + PageSize - 1) div PageSize);
end;

{ --- The buffer records ------------------------------------------------------------- }

var
  Records: PBufferRecord = nil;
  RecordCount: LongInt = 0;
  RecordCapacity: LongInt = 0;
  RecordsLock: TSpinLock;

function RecordPages(Capacity: LongInt): QWord;
begin
  Result := (QWord(Capacity) * SizeOf(TBufferRecord) + PageSize - 1) div PageSize;
end;

{ The index of the first record at or above Physical. Lock held. }
function RecordSlot(Physical: QWord): LongInt;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  Low := 0;
  High := RecordCount;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if Records[Middle].Physical < Physical then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Result := Low;
end;

function AddBufferRecord(Physical: QWord; Device: PDmaRemapDevice; DeviceAddress, Bytes: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
  Grown: PBufferRecord;
  NewCapacity: LongInt;
  GrownPhysical: QWord;
begin
  Result := False;
  PreviousLevel := AcquireSpinLock(RecordsLock);
  if RecordCount >= RecordCapacity then
  begin
    NewCapacity := RecordCapacity * 2;
    if NewCapacity < 256 then
      NewCapacity := 256;
    GrownPhysical := AllocateZeroedContiguousPhysicalPages(RecordPages(NewCapacity), High(TPhysicalAddress),
      PageUsageGeneral);
    if GrownPhysical = 0 then
    begin
      ReleaseSpinLock(RecordsLock, PreviousLevel);
      Exit;
    end;
    Grown := PBufferRecord(PhysicalToVirtual(GrownPhysical));
    if Records <> nil then
    begin
      CopyMemory(Grown, Records, QWord(RecordCount) * SizeOf(TBufferRecord));
      FreePhysicalRun(WindowVirtualToPhysical(Records), RecordPages(RecordCapacity));
    end;
    Records := Grown;
    RecordCapacity := NewCapacity;
  end;
  Slot := RecordSlot(Physical);
  if Slot < RecordCount then
    MoveMemory(@Records[Slot + 1], @Records[Slot], QWord(RecordCount - Slot) * SizeOf(TBufferRecord));
  Records[Slot].Physical := Physical;
  Records[Slot].Device := Device;
  Records[Slot].DeviceAddress := DeviceAddress;
  Records[Slot].Bytes := Bytes;
  Inc(RecordCount);
  ReleaseSpinLock(RecordsLock, PreviousLevel);
  Result := True;
end;

function TakeBufferRecord(Physical: QWord; out Taken: TBufferRecord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: LongInt;
begin
  Result := False;
  if RecordCount = 0 then
    Exit;
  PreviousLevel := AcquireSpinLock(RecordsLock);
  Slot := RecordSlot(Physical);
  if (Slot < RecordCount) and (Records[Slot].Physical = Physical) then
  begin
    Taken := Records[Slot];
    if Slot < RecordCount - 1 then
      MoveMemory(@Records[Slot], @Records[Slot + 1], QWord(RecordCount - Slot - 1) * SizeOf(TBufferRecord));
    Dec(RecordCount);
    Result := True;
  end;
  ReleaseSpinLock(RecordsLock, PreviousLevel);
end;

function RememberDmaBuffer(Physical: QWord; Device: PDmaRemapDevice; DeviceAddress, Bytes: QWord): Boolean;
begin
  Result := AddBufferRecord(Physical, Device, DeviceAddress, Bytes);
end;

function ForgetDmaBuffer(Physical: QWord; out Device: PDmaRemapDevice; out DeviceAddress, Bytes: QWord): Boolean;
var
  Taken: TBufferRecord;
begin
  Device := nil;
  DeviceAddress := 0;
  Bytes := 0;
  Result := TakeBufferRecord(Physical, Taken);
  if not Result then
    Exit;
  Device := Taken.Device;
  DeviceAddress := Taken.DeviceAddress;
  Bytes := Taken.Bytes;
end;

{ --- Page table pages ---------------------------------------------------------------- }

function AllocateTablePage(Context: Pointer; out Physical: QWord): PQWord;
begin
  Physical := AllocateZeroedPhysicalPage(PageUsagePageTable);
  if Physical = 0 then
    Exit(nil);
  Result := PQWord(PhysicalToVirtual(Physical));
end;

procedure FreeTablePage(Context: Pointer; Physical: QWord);
begin
  FreePhysicalPage(Physical);
end;

function TablePageAddress(Context: Pointer; Physical: QWord): PQWord;
begin
  Result := PQWord(PhysicalToVirtual(Physical));
end;

function CreateDomainPageTable(Domain: PDmaDomain; Format: TIommuTableFormat; Levels: Integer;
  FlushLines: TIommuFlushTableLines): Boolean;
begin
  Result := CreateIommuPageTable(Domain^.Table, Format, Levels, Domain, @AllocateTablePage, @FreeTablePage,
    @TablePageAddress, FlushLines);
end;

{ --- Domains ------------------------------------------------------------------------- }

procedure ReserveWindows(Domain: PDmaDomain; Segment: Word);
var
  Index: Integer;
begin
  ReserveIovaPages(Domain^.Space, InterruptWindowStart div IommuPageSize, InterruptWindowLast div IommuPageSize);
  for Index := 0 to WindowCount - 1 do
    if (Windows[Index].Segment = Segment) and (Windows[Index].First div IommuPageSize <= Domain^.Space.HighestPage) then
      ReserveIovaPages(Domain^.Space, Windows[Index].First div IommuPageSize, Windows[Index].Last div IommuPageSize);
end;

function NewTranslatedDomain(Segment, RequesterId: Word): PDmaDomain;
var
  Physical: QWord;
  Highest: QWord;
begin
  Result := nil;
  Physical := AllocateZeroedContiguousPhysicalPages((SizeOf(TDmaDomain) + PageSize - 1) div PageSize,
    High(TPhysicalAddress), PageUsageGeneral);
  if Physical = 0 then
    Exit;
  Result := PDmaDomain(PhysicalToVirtual(Physical));
  Result^.Kind := DmaDomainTranslated;
  InitializeSpinLock(Result^.Lock);
  if not Driver.CreateDomain(Result) then
  begin
    FreePhysicalRun(Physical, (SizeOf(TDmaDomain) + PageSize - 1) div PageSize);
    Exit(nil);
  end;
  Highest := IommuTableSpan(Result^.Table);
  if (Driver.AddressBits > 0) and (Driver.AddressBits < 64) and
     (Highest > (QWord(1) shl Driver.AddressBits)) then
    Highest := QWord(1) shl Driver.AddressBits;
  { Page 0 is never given out (a zero device address is a bug's). }
  InitializeIovaSpace(Result^.Space, 1, Highest div IommuPageSize - 1, @GrowRuns, @ReleaseRuns);
  ReserveWindows(Result, Segment);
  if Assigned(Driver.AddReservedRegions) then
    Driver.AddReservedRegions(Result, Segment, RequesterId);
end;

function MapDmaIdentityRange(Domain: PDmaDomain; Start, Bytes: QWord; Access: Byte): Boolean;
var
  First: QWord;
  Last: QWord;
  PreviousLevel: TPriorityLevel;
  Page: QWord;
  Physical: QWord;
  Existing: Byte;
begin
  Result := False;
  if (Domain = nil) or (Domain^.Kind <> DmaDomainTranslated) or (Bytes = 0) then
    Exit;
  First := Start div IommuPageSize;
  Last := (Start + Bytes - 1) div IommuPageSize;
  if Last > Domain^.Space.HighestPage then
    Exit;
  PreviousLevel := AcquireSpinLock(Domain^.Lock);
  ReserveIovaPages(Domain^.Space, First, Last);
  Result := True;
  Page := First;
  while Page <= Last do
  begin
    if not TranslateIommuAddress(Domain^.Table, Page * IommuPageSize, Physical, Existing) then
      if not MapIommuRange(Domain^.Table, Page * IommuPageSize, Page * IommuPageSize, IommuPageSize, Access) then
        Result := False;
    Inc(Page);
  end;
  ReleaseSpinLock(Domain^.Lock, PreviousLevel);
end;

procedure ReserveDmaRange(Domain: PDmaDomain; Start, Bytes: QWord);
var
  First: QWord;
  Last: QWord;
  PreviousLevel: TPriorityLevel;
begin
  if (Domain = nil) or (Domain^.Kind <> DmaDomainTranslated) or (Bytes = 0) then
    Exit;
  First := Start div IommuPageSize;
  Last := (Start + Bytes - 1) div IommuPageSize;
  if Last < Start div IommuPageSize then
    Last := High(QWord) div IommuPageSize;
  if First > Domain^.Space.HighestPage then
    Exit;
  if Last > Domain^.Space.HighestPage then
    Last := Domain^.Space.HighestPage;
  PreviousLevel := AcquireSpinLock(Domain^.Lock);
  ReserveIovaPages(Domain^.Space, First, Last);
  ReleaseSpinLock(Domain^.Lock, PreviousLevel);
end;

{ --- Groups ------------------------------------------------------------------------------ }

function GroupRoot(Index: Integer): Integer;
begin
  Result := Index;
  while Devices[Result].Group <> Result do
    Result := Devices[Result].Group;
end;

procedure JoinGroups(First, Second: Integer);
var
  RootFirst: Integer;
  RootSecond: Integer;
begin
  RootFirst := GroupRoot(First);
  RootSecond := GroupRoot(Second);
  if RootFirst = RootSecond then
    Exit;
  if RootFirst < RootSecond then
    Devices[RootSecond].Group := RootFirst
  else
    Devices[RootFirst].Group := RootSecond;
end;

function IndexOfPci(Pci: PPciDevice): Integer;
var
  Index: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
    if Devices[Index].Pci = Pci then
      Exit(Index);
  Result := -1;
end;

function SharesAlias(First, Second: Integer): Boolean;
var
  A: Integer;
  B: Integer;
begin
  if Devices[First].Segment <> Devices[Second].Segment then
    Exit(False);
  for A := 0 to Devices[First].Aliases.Count - 1 do
    for B := 0 to Devices[Second].Aliases.Count - 1 do
      if Devices[First].Aliases.Ids[A] = Devices[Second].Aliases.Ids[B] then
        Exit(True);
  Result := False;
end;

{ True if every bridge from Bridge up to the root bus is isolated
  (pci_acs_path_enabled). }
function PathIsIsolated(Bridge: PPciDevice): Boolean;
var
  Hops: Integer;
begin
  Hops := 0;
  while (Bridge <> nil) and (Hops < 32) do
  begin
    if not PciFunctionIsIsolated(Bridge) then
      Exit(False);
    Bridge := PciBridgeAbove(Bridge^.Segment, Bridge^.Bus);
    Inc(Hops);
  end;
  Result := True;
end;

{ Device Index joins the groups Linux's pci_device_group would put it
  in. }
procedure GroupDevice(Index: Integer);
var
  Pci: PPciDevice;
  Bridge: PPciDevice;
  Other: Integer;
  Hops: Integer;
begin
  Pci := Devices[Index].Pci;
  { Up the buses while ACS does not isolate the path. }
  Bridge := PciBridgeAbove(Pci^.Segment, Pci^.Bus);
  Hops := 0;
  while (Bridge <> nil) and (Hops < 32) and not PathIsIsolated(Bridge) do
  begin
    Other := IndexOfPci(Bridge);
    if Other >= 0 then
      JoinGroups(Index, Other);
    Bridge := PciBridgeAbove(Bridge^.Segment, Bridge^.Bus);
    Inc(Hops);
  end;
  for Other := 0 to DeviceCount - 1 do
  begin
    if Other = Index then
      Continue;
    if SharesAlias(Index, Other) then
      JoinGroups(Index, Other);
    { The functions of a multifunction device without ACS. }
    if (Devices[Other].Segment = Pci^.Segment) and (Devices[Other].Pci^.Bus = Pci^.Bus) and
       (Devices[Other].Pci^.Device = Pci^.Device) and
       (PciFunctionIsMultifunction(Pci) or PciFunctionIsMultifunction(Devices[Other].Pci)) and
       not PciFunctionIsIsolated(Pci) and not PciFunctionIsIsolated(Devices[Other].Pci) then
      JoinGroups(Index, Other);
  end;
end;

{ --- Policy --------------------------------------------------------------------------- }

function IsGraphics(Pci: PPciDevice): Boolean;
begin
  { virtio-gpu maps its buffers (Drivers.VirtioGpuResources). }
  Result := (Pci^.ClassCode = $03) and (Pci^.VendorId <> $1AF4);
end;

{ Why Pci should see physical memory in translated mode; nil if it
  should not. }
function DirectReasonOf(Pci: PPciDevice): PChar;
begin
  Result := nil;
  if IsGraphics(Pci) then
    Exit('graphics drivers hand out physical addresses');
  { Linux's IDENTMAP_AZALIA: the ICH10 HD Audio (8086:3a3e) of
    systems whose firmware leaves it out of the DMAR. }
  if (Pci^.VendorId = $8086) and (Pci^.DeviceId = $3A3E) then
    Exit('ICH10 HD Audio quirk');
end;

function AttachRequesters(Index: Integer; Domain: PDmaDomain): Boolean;
var
  Alias: Integer;
  UnitIndex: Integer;
begin
  Result := True;
  for Alias := 0 to Devices[Index].Aliases.Count - 1 do
  begin
    UnitIndex := Devices[Index].UnitIndex;
    if not Driver.UnitOf(Devices[Index].Segment, Devices[Index].Aliases.Ids[Alias], UnitIndex) then
      UnitIndex := Devices[Index].UnitIndex;
    if not Driver.Attach(Domain, Devices[Index].Segment, Devices[Index].Aliases.Ids[Alias], UnitIndex) then
      Result := False;
  end;
end;

procedure WriteRequester(Segment, RequesterId: Word);
begin
  if Segment <> 0 then
  begin
    DebugWriteHex(Segment, 4);
    DebugWrite(':');
  end;
  DebugWriteHex(RequesterId shr 8, 2);
  DebugWrite(':');
  DebugWriteHex((RequesterId shr 3) and $1F, 2);
  DebugWrite('.');
  DebugWriteDecimal(RequesterId and 7);
end;

procedure WriteDevicePrefix(constref Device: TDmaRemapDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('iommu');
  WriteRequester(Device.Segment, Device.RequesterId);
  DebugWrite(' [');
  DebugWriteHex(Device.Pci^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Device.Pci^.DeviceId, 4);
  DebugWrite('] ');
end;

{ Puts every group in its domain (Mode decides). }
procedure AssignDomains(FirstIndex: Integer);
var
  Index: Integer;
  Root: Integer;
  Member: Integer;
  Reason: PChar;
  IsExternal: Boolean;
  Domain: PDmaDomain;
  Members: Integer;
begin
  for Index := FirstIndex to DeviceCount - 1 do
  begin
    Root := GroupRoot(Index);
    if (Root < Index) and (Devices[Root].Domain <> nil) then
    begin
      Devices[Index].Domain := Devices[Root].Domain;
      Devices[Index].DirectReason := Devices[Root].DirectReason;
      Inc(Devices[Index].Domain^.DeviceCount);
      AttachRequesters(Index, Devices[Index].Domain);
      Continue;
    end;
    if Root <> Index then
      Continue;
    { The group's members decide together. }
    Reason := nil;
    IsExternal := False;
    Members := 0;
    for Member := Index to DeviceCount - 1 do
      if GroupRoot(Member) = Index then
      begin
        Inc(Members);
        if Devices[Member].External then
          IsExternal := True;
        if (Reason = nil) and (DirectReasonOf(Devices[Member].Pci) <> nil) then
          Reason := DirectReasonOf(Devices[Member].Pci);
      end;
    if CurrentMode = DmaRemappingPassThrough then
      Reason := 'pass-through mode';
    if IsExternal then
      Reason := nil;
    Domain := nil;
    if Reason = nil then
    begin
      Domain := NewTranslatedDomain(Devices[Index].Segment, Devices[Index].RequesterId);
      if Domain <> nil then
        Domain^.AlwaysStrict := IsExternal;
    end;
    if Domain = nil then
    begin
      if Reason = nil then
        Reason := 'no memory for a translated domain';
      Domain := @IdentityDomain;
    end;
    GroupDomains[Index] := Domain;
    for Member := Index to DeviceCount - 1 do
      if GroupRoot(Member) = Index then
      begin
        Devices[Member].Domain := Domain;
        if Domain^.Kind = DmaDomainIdentity then
          Devices[Member].DirectReason := Reason;
        Inc(Domain^.DeviceCount);
        AttachRequesters(Member, Domain);
      end;
    if (Domain^.Kind = DmaDomainIdentity) and (Reason <> nil) and (CurrentMode <> DmaRemappingPassThrough) then
    begin
      WriteDevicePrefix(Devices[Index]);
      DebugWrite('sees physical memory: ');
      DebugWriteLine(Reason);
      DebugEndMessage;
    end;
  end;
end;

procedure CollectWindows;
var
  Index: Integer;
  Bar: Integer;
  Pci: PPciDevice;
  Value: TPciBar;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Pci := PciDeviceAt(Index);
    if Pci^.Removed or ((Pci^.HeaderType and $7F) > 1) then
      Continue;
    Bar := 0;
    while Bar < 6 do
    begin
      if ((Pci^.HeaderType and $7F) = 1) and (Bar >= 2) then
        Break;
      if PciReadBar(Pci, Bar, Value) and not Value.IsIoPort and (Value.SizeInBytes > 0) and
         (WindowCount < MaximumWindows) then
      begin
        Windows[WindowCount].Segment := Pci^.Segment;
        Windows[WindowCount].First := Value.PhysicalAddress and not (IommuPageSize - 1);
        Windows[WindowCount].Last := Value.PhysicalAddress + Value.SizeInBytes - 1;
        Inc(WindowCount);
      end;
      if Value.Is64Bit then
        Inc(Bar);
      Inc(Bar);
    end;
  end;
end;

{ Records the functions of Functions not known yet; returns the index
  of the first new one. }
function RecordFunctions(const Functions: array of PPciDevice; Count: Integer; External: Boolean): Integer;
var
  Index: Integer;
  Pci: PPciDevice;
  UnitIndex: Integer;
  Alias: LongInt;
  Device: PDmaRemapDevice;
begin
  Result := DeviceCount;
  for Index := 0 to Count - 1 do
  begin
    Pci := Functions[Index];
    if (Pci = nil) or Pci^.Removed or (IndexOfPci(Pci) >= 0) or (DeviceCount >= MaximumDmaRemapDevices) then
      Continue;
    if not Driver.UnitOf(Pci^.Segment, PciRequesterId(Pci), UnitIndex) then
      Continue;
    Device := @Devices[DeviceCount];
    ZeroMemory(Device, SizeOf(TDmaRemapDevice));
    Device^.Pci := Pci;
    Device^.Segment := Pci^.Segment;
    Device^.RequesterId := PciRequesterId(Pci);
    Device^.UnitIndex := UnitIndex;
    Device^.Group := DeviceCount;
    Device^.External := External;
    CollectDmaAliases(Pci, Device^.Aliases);
    if Assigned(Driver.FirmwareAliasOf) then
    begin
      Alias := Driver.FirmwareAliasOf(Pci^.Segment, Device^.RequesterId);
      if (Alias >= 0) and (Device^.Aliases.Count < MaximumDmaAliases) then
      begin
        Device^.Aliases.Ids[Device^.Aliases.Count] := Word(Alias);
        Inc(Device^.Aliases.Count);
      end;
    end;
    Inc(DeviceCount);
  end;
  for Index := Result to DeviceCount - 1 do
    GroupDevice(Index);
end;

procedure WriteStartLine(Groups, Translated, Direct: Integer);
begin
  DebugBeginMessage;
  DebugWriteTag('iommu');
  DebugWrite('DMA remapping on (');
  DebugWrite(Driver.Name);
  DebugWrite(', ');
  DebugWrite(DmaRemappingModeText(CurrentMode));
  DebugWrite(', ');
  if FlushLazy then
    DebugWrite('lazy')
  else
    DebugWrite('strict');
  DebugWrite(' invalidation): ');
  DebugWriteDecimal(DeviceCount);
  DebugWrite(' functions in ');
  DebugWriteDecimal(Groups);
  DebugWrite(' groups, ');
  DebugWriteDecimal(Translated);
  DebugWrite(' translated, ');
  DebugWriteDecimal(Direct);
  DebugWrite(' seeing physical memory; ');
  DebugWriteDecimal(Driver.AddressBits);
  DebugWriteLine('-bit device addresses');
  DebugEndMessage;
end;

procedure RunFaultThread(Context: Pointer); forward;

function StartDmaRemapping(constref Operations: TDmaRemapOperations; Mode: TDmaRemappingMode): Boolean;
var
  All: array[0..MaximumPciDevices - 1] of PPciDevice;
  Index: Integer;
  Count: Integer;
  Groups: Integer;
  Translated: Integer;
  Direct: Integer;
  Value: array[0..15] of Char;
begin
  Result := False;
  if Active or (Mode = DmaRemappingOff) then
    Exit;
  Driver := Operations;
  CurrentMode := Mode;
  InitializeSpinLock(DevicesLock);
  InitializeSpinLock(RecordsLock);
  if GetKernelOptionValue(OptionIommuFlush, @Value[0], SizeOf(Value)) then
    FlushLazy := TextIsEqual(@Value[0], 'lazy');
  ZeroMemory(@IdentityDomain, SizeOf(IdentityDomain));
  IdentityDomain.Kind := DmaDomainIdentity;
  InitializeSpinLock(IdentityDomain.Lock);
  ZeroMemory(@BlockedDomain, SizeOf(BlockedDomain));
  BlockedDomain.Kind := DmaDomainBlocked;
  InitializeSpinLock(BlockedDomain.Lock);
  if not Driver.CreateDomain(@IdentityDomain) or not Driver.CreateDomain(@BlockedDomain) then
    Exit;
  CollectWindows;
  Count := 0;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    All[Count] := PciDeviceAt(Index);
    Inc(Count);
  end;
  RecordFunctions(All, Count, False);
  AssignDomains(0);
  Active := True;
  Groups := 0;
  Translated := 0;
  Direct := 0;
  for Index := 0 to DeviceCount - 1 do
  begin
    if GroupRoot(Index) = Index then
      Inc(Groups);
    if Devices[Index].Domain^.Kind = DmaDomainTranslated then
      Inc(Translated)
    else
      Inc(Direct);
  end;
  WriteStartLine(Groups, Translated, Direct);
  CreateSystemThread(@RunFaultThread, nil, FaultThreadPriority, 'IommuFaults', False);
  Result := True;
end;

procedure AddDmaRemapFunctions(const Functions: array of PPciDevice; Count: Integer; External: Boolean);
var
  First: Integer;
begin
  if not Active then
    Exit;
  First := RecordFunctions(Functions, Count, External);
  AssignDomains(First);
end;

function DmaRemapDeviceOf(Pci: PPciDevice): PDmaRemapDevice;
var
  Index: Integer;
begin
  Result := nil;
  if not Active or (Pci = nil) then
    Exit;
  Index := IndexOfPci(Pci);
  if Index >= 0 then
    Result := @Devices[Index];
end;

function FindDmaRemapDevice(Segment, RequesterId: Word): PDmaRemapDevice;
var
  Index: Integer;
  Alias: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
    if (Devices[Index].Segment = Segment) and (Devices[Index].RequesterId = RequesterId) then
      Exit(@Devices[Index]);
  for Index := 0 to DeviceCount - 1 do
    if Devices[Index].Segment = Segment then
      for Alias := 0 to Devices[Index].Aliases.Count - 1 do
        if Devices[Index].Aliases.Ids[Alias] = RequesterId then
          Exit(@Devices[Index]);
  Result := nil;
end;

function DmaRemapGroupOf(Device: PDmaRemapDevice): Integer;
var
  Index: Integer;
begin
  Result := -1;
  if Device = nil then
    Exit;
  Index := (PtrUInt(Device) - PtrUInt(@Devices[0])) div SizeOf(TDmaRemapDevice);
  Result := GroupRoot(Integer(Index));
end;

function DmaRemapDeviceIsTranslated(Device: PDmaRemapDevice): Boolean;
begin
  Result := (Device <> nil) and (Device^.Domain <> nil) and (Device^.Domain^.Kind = DmaDomainTranslated);
end;

function RequestDirectDma(Pci: PPciDevice; Reason: PChar): Boolean;
var
  Index: Integer;
  Root: Integer;
  Member: Integer;
  Domain: PDmaDomain;
begin
  Result := True;
  Index := IndexOfPci(Pci);
  if Index < 0 then
    Exit;
  Domain := Devices[Index].Domain;
  if Domain^.Kind = DmaDomainIdentity then
    Exit;
  if (Domain^.MapCount <> 0) or Devices[Index].External then
    Exit(False);
  Root := GroupRoot(Index);
  for Member := 0 to DeviceCount - 1 do
    if GroupRoot(Member) = Root then
    begin
      Devices[Member].Domain := @IdentityDomain;
      Devices[Member].DirectReason := Reason;
      if not Devices[Member].Fenced then
        AttachRequesters(Member, @IdentityDomain);
    end;
  WriteDevicePrefix(Devices[Index]);
  DebugWrite('sees physical memory: ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

{ --- User-mode drivers' domains ---------------------------------------------------------- }

function DmaRemappingCoversInterrupts: Boolean;
begin
  Result := Active and Driver.RemapsInterrupts;
end;

function GroupMemberCount(Index: Integer): Integer;
var
  Root: Integer;
  Member: Integer;
begin
  Root := GroupRoot(Index);
  Result := 0;
  for Member := 0 to DeviceCount - 1 do
    if GroupRoot(Member) = Root then
      Inc(Result);
end;

function EnterGrantDmaDomain(Pci: PPciDevice; out Refusal: LongWord): PDmaRemapDevice;
var
  Index: Integer;
  Device: PDmaRemapDevice;
begin
  Result := nil;
  Refusal := GrantDmaRefusedNoIommu;
  if not Active or (CurrentMode <> DmaRemappingTranslated) then
    Exit;
  Index := IndexOfPci(Pci);
  if Index < 0 then
    Exit;
  Device := @Devices[Index];
  if Device^.Domain = nil then
    Exit;
  if (Device^.Domain <> Device^.GrantDomain) and (Device^.Domain^.Kind <> DmaDomainTranslated) then
    Exit;
  if not Driver.RemapsInterrupts then
  begin
    Refusal := GrantDmaRefusedNoInterruptRemapping;
    Exit;
  end;
  if GroupMemberCount(Index) <> 1 then
  begin
    Refusal := GrantDmaRefusedSharedGroup;
    Exit;
  end;
  if Device^.Domain = Device^.GrantDomain then
  begin
    Refusal := 0;
    Exit(Device);
  end;
  if Device^.GrantDomain = nil then
    Device^.GrantDomain := NewTranslatedDomain(Device^.Segment, Device^.RequesterId);
  if Device^.GrantDomain = nil then
  begin
    Refusal := GrantDmaRefusedNoDomain;
    Exit;
  end;
  Device^.GrantDomain^.AlwaysStrict := True;
  Device^.DomainBeforeGrant := Device^.Domain;
  Dec(Device^.Domain^.DeviceCount);
  Device^.Domain := Device^.GrantDomain;
  Inc(Device^.Domain^.DeviceCount);
  if not Device^.Fenced then
    AttachRequesters(Index, Device^.Domain);
  { What the earlier domain's mappings left in the caches. }
  Driver.FlushRange(Device^.Domain, 0, 0);
  WriteDevicePrefix(Device^);
  DebugWriteLine('in a translated domain of its own for a user-mode driver');
  DebugEndMessage;
  Refusal := 0;
  Result := Device;
end;

procedure LeaveGrantDmaDomain(Pci: PPciDevice);
var
  Index: Integer;
  Device: PDmaRemapDevice;
begin
  Index := IndexOfPci(Pci);
  if Index < 0 then
    Exit;
  Device := @Devices[Index];
  if (Device^.GrantDomain = nil) or (Device^.Domain <> Device^.GrantDomain) or
     (Device^.DomainBeforeGrant = nil) then
    Exit;
  Dec(Device^.Domain^.DeviceCount);
  Device^.Domain := Device^.DomainBeforeGrant;
  Device^.DomainBeforeGrant := nil;
  Inc(Device^.Domain^.DeviceCount);
  if not Device^.Fenced then
    AttachRequesters(Index, Device^.Domain);
  Driver.FlushRange(Device^.GrantDomain, 0, 0);
end;

{ --- Mapping ----------------------------------------------------------------------------- }

function AccessOf(Direction: TDmaDirection): Byte;
begin
  case Direction of
    DmaToDevice: Result := IommuAccessRead;
    DmaFromDevice: Result := IommuAccessWrite;
  else
    Result := IommuAccessRead or IommuAccessWrite;
  end;
end;

function LimitPageOf(constref Domain: TDmaDomain; Limit: QWord): QWord;
begin
  Result := Domain.Space.HighestPage;
  if (Limit <> 0) and (Limit div IommuPageSize - 1 < Result) then
    Result := Limit div IommuPageSize - 1;
end;

{ Device addresses for PageCount pages: below 4 GiB first (where
  32-bit devices and short descriptors work best), then anywhere the
  device reaches. Domain locked. }
function AllocateAddresses(var Domain: TDmaDomain; PageCount, AlignmentPages, BoundaryPages, Limit: QWord;
  out FirstPage: QWord): Boolean;
var
  LimitPage: QWord;
begin
  LimitPage := LimitPageOf(Domain, Limit);
  if LimitPage > FourGibibytes div IommuPageSize - 1 then
    if AllocateIovaPages(Domain.Space, PageCount, AlignmentPages, BoundaryPages, FourGibibytes div IommuPageSize - 1,
      FirstPage) then
      Exit(True);
  Result := AllocateIovaPages(Domain.Space, PageCount, AlignmentPages, BoundaryPages, LimitPage, FirstPage);
end;

{ Lazy mode: the ranges waiting for one invalidation, invalidated and
  given back. Domain locked. }
procedure FlushPendingLocked(var Domain: TDmaDomain);
var
  Index: Integer;
begin
  if Domain.PendingCount = 0 then
    Exit;
  Driver.FlushRange(@Domain, 0, 0);
  Inc(Domain.FlushCount);
  for Index := 0 to Domain.PendingCount - 1 do
    FreeIovaPages(Domain.Space, Domain.Pending[Index].FirstPage, Domain.Pending[Index].PageCount);
  Domain.PendingCount := 0;
end;

function Clamp(Value, Limit: QWord): QWord;
begin
  Result := Value;
  if Result > Limit then
    Result := Limit;
end;

function MapDmaPages(Device: PDmaRemapDevice; Physical, Bytes: QWord; Direction: TDmaDirection;
  AlignmentBytes, BoundaryBytes, Limit: QWord; out DeviceAddress: QWord): Boolean;
var
  Domain: PDmaDomain;
  First: QWord;
  PageCount: QWord;
  PreviousLevel: TPriorityLevel;
  Offset: QWord;
  Alignment: QWord;
begin
  Result := False;
  DeviceAddress := 0;
  if not DmaRemapDeviceIsTranslated(Device) or (Bytes = 0) then
    Exit;
  Domain := Device^.Domain;
  Offset := Physical and (IommuPageSize - 1);
  PageCount := (Offset + Bytes + IommuPageSize - 1) div IommuPageSize;
  { Aligned to the size (power of two pages) up to what was asked, as
    Linux's iova allocator aligns. }
  Alignment := Clamp(IovaSizeAlignment(PageCount), 512);
  if AlignmentBytes div IommuPageSize > Alignment then
    Alignment := AlignmentBytes div IommuPageSize;
  PreviousLevel := AcquireSpinLock(Domain^.Lock);
  if not AllocateAddresses(Domain^, PageCount, Alignment, BoundaryBytes div IommuPageSize, Limit, First) then
  begin
    { Lazy ranges held back may be what is missing. }
    FlushPendingLocked(Domain^);
    if not AllocateAddresses(Domain^, PageCount, Alignment, BoundaryBytes div IommuPageSize, Limit, First) and
       not AllocateAddresses(Domain^, PageCount, 1, BoundaryBytes div IommuPageSize, Limit, First) then
    begin
      ReleaseSpinLock(Domain^.Lock, PreviousLevel);
      Exit;
    end;
  end;
  if not MapIommuRange(Domain^.Table, First * IommuPageSize, Physical - Offset, PageCount * IommuPageSize,
    AccessOf(Direction)) then
  begin
    FreeIovaPages(Domain^.Space, First, PageCount);
    ReleaseSpinLock(Domain^.Lock, PreviousLevel);
    Exit;
  end;
  Inc(Domain^.MapCount);
  if Assigned(Driver.FlushAfterMap) then
    Driver.FlushAfterMap(Domain, First * IommuPageSize, PageCount * IommuPageSize);
  ReleaseSpinLock(Domain^.Lock, PreviousLevel);
  DeviceAddress := First * IommuPageSize + Offset;
  Result := True;
end;

function MapDmaPageList(Device: PDmaRemapDevice; Pages: PQWord; PageCount: QWord;
  Direction: TDmaDirection; BoundaryBytes, Limit: QWord; out DeviceAddress: QWord): Boolean;
var
  Domain: PDmaDomain;
  First: QWord;
  Index: QWord;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  DeviceAddress := 0;
  if not DmaRemapDeviceIsTranslated(Device) or (PageCount = 0) or (Pages = nil) then
    Exit;
  Domain := Device^.Domain;
  PreviousLevel := AcquireSpinLock(Domain^.Lock);
  if not AllocateAddresses(Domain^, PageCount, 1, BoundaryBytes div IommuPageSize, Limit, First) then
  begin
    FlushPendingLocked(Domain^);
    if not AllocateAddresses(Domain^, PageCount, 1, BoundaryBytes div IommuPageSize, Limit, First) then
    begin
      ReleaseSpinLock(Domain^.Lock, PreviousLevel);
      Exit;
    end;
  end;
  Index := 0;
  while Index < PageCount do
  begin
    if not MapIommuRange(Domain^.Table, (First + Index) * IommuPageSize,
      Pages[Index] and not (IommuPageSize - 1), IommuPageSize, AccessOf(Direction)) then
    begin
      if Index > 0 then
        UnmapIommuRange(Domain^.Table, First * IommuPageSize, Index * IommuPageSize);
      FreeIovaPages(Domain^.Space, First, PageCount);
      ReleaseSpinLock(Domain^.Lock, PreviousLevel);
      Exit;
    end;
    Inc(Index);
  end;
  Inc(Domain^.MapCount);
  if Assigned(Driver.FlushAfterMap) then
    Driver.FlushAfterMap(Domain, First * IommuPageSize, PageCount * IommuPageSize);
  ReleaseSpinLock(Domain^.Lock, PreviousLevel);
  DeviceAddress := First * IommuPageSize;
  Result := True;
end;

procedure UnmapDmaPages(Device: PDmaRemapDevice; DeviceAddress, Bytes: QWord);
var
  Domain: PDmaDomain;
  First: QWord;
  PageCount: QWord;
  PreviousLevel: TPriorityLevel;
begin
  if not DmaRemapDeviceIsTranslated(Device) or (Bytes = 0) then
    Exit;
  Domain := Device^.Domain;
  First := DeviceAddress div IommuPageSize;
  PageCount := ((DeviceAddress and (IommuPageSize - 1)) + Bytes + IommuPageSize - 1) div IommuPageSize;
  PreviousLevel := AcquireSpinLock(Domain^.Lock);
  if not IovaPageIsAllocated(Domain^.Space, First) then
  begin
    ReleaseSpinLock(Domain^.Lock, PreviousLevel);
    Exit;
  end;
  UnmapIommuRange(Domain^.Table, First * IommuPageSize, PageCount * IommuPageSize);
  if Assigned(Driver.UnmapRange) then
    Driver.UnmapRange(Domain, First * IommuPageSize, PageCount * IommuPageSize);
  Inc(Domain^.UnmapCount);
  if FlushLazy and not Domain^.AlwaysStrict then
  begin
    if Domain^.PendingCount >= LazyFlushCapacity then
      FlushPendingLocked(Domain^);
    if Domain^.PendingCount = 0 then
      Domain^.PendingSince := UptimeMilliseconds;
    Domain^.Pending[Domain^.PendingCount].FirstPage := First;
    Domain^.Pending[Domain^.PendingCount].PageCount := PageCount;
    Inc(Domain^.PendingCount);
  end
  else
  begin
    Driver.FlushRange(Domain, First * IommuPageSize, PageCount * IommuPageSize);
    Inc(Domain^.FlushCount);
    FreeIovaPages(Domain^.Space, First, PageCount);
  end;
  ReleaseSpinLock(Domain^.Lock, PreviousLevel);
end;

{ --- Fences and faults -------------------------------------------------------------------- }

procedure SetDmaFaultHandler(Pci: PPciDevice; Handler: TDmaFaultHandler; Context: Pointer);
var
  Device: PDmaRemapDevice;
begin
  Device := DmaRemapDeviceOf(Pci);
  if Device = nil then
    Exit;
  Device^.FaultContext := Context;
  Device^.FaultHandler := Handler;
end;

function DmaFaultCount(Pci: PPciDevice): QWord;
var
  Device: PDmaRemapDevice;
begin
  Result := 0;
  Device := DmaRemapDeviceOf(Pci);
  if Device <> nil then
    Result := Device^.FaultCount;
end;

function SetGroupFenced(Index: Integer; Fenced: Boolean): Boolean;
var
  Root: Integer;
  Member: Integer;
begin
  Result := True;
  Root := GroupRoot(Index);
  for Member := 0 to DeviceCount - 1 do
    if GroupRoot(Member) = Root then
    begin
      Devices[Member].Fenced := Fenced;
      if Fenced then
        Result := AttachRequesters(Member, @BlockedDomain) and Result
      else
        Result := AttachRequesters(Member, Devices[Member].Domain) and Result;
    end;
end;

function FenceDmaDevice(Pci: PPciDevice; Reason: PChar): Boolean;
var
  Index: Integer;
begin
  Index := IndexOfPci(Pci);
  if Index < 0 then
    Exit(False);
  if Devices[Index].Fenced then
    Exit(True);
  Result := SetGroupFenced(Index, True);
  WriteDevicePrefix(Devices[Index]);
  DebugWrite('fenced (its group''s DMA now reaches nothing): ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

function UnfenceDmaDevice(Pci: PPciDevice): Boolean;
var
  Index: Integer;
begin
  Index := IndexOfPci(Pci);
  if (Index < 0) or not Devices[Index].Fenced then
    Exit(False);
  Result := SetGroupFenced(Index, False);
  WriteDevicePrefix(Devices[Index]);
  DebugWriteLine('no longer fenced');
  DebugEndMessage;
end;

procedure WriteFaultLine(constref Device: TDmaRemapDevice; RequesterId: Word; Address: QWord; IsWrite: Boolean;
  Reason: LongWord; ReasonText: PChar);
begin
  WriteDevicePrefix(Device);
  DebugWrite('DMA fault: ');
  if IsWrite then
    DebugWrite('write to ')
  else
    DebugWrite('read of ');
  DebugWrite('0x');
  DebugWriteHex(Address, 1);
  if RequesterId <> Device.RequesterId then
  begin
    DebugWrite(' (as ');
    WriteRequester(Device.Segment, RequesterId);
    DebugWrite(')');
  end;
  DebugWrite(', reason 0x');
  DebugWriteHex(Reason, 2);
  if ReasonText <> nil then
  begin
    DebugWrite(' ');
    DebugWrite(ReasonText);
  end;
  if Device.SuppressedLines > 0 then
  begin
    DebugWrite('; ');
    DebugWriteDecimal(Device.SuppressedLines);
    DebugWrite(' more since the last line');
  end;
  DebugWrite('; ');
  DebugWriteDecimal(Device.FaultCount);
  DebugWriteLine(' in all');
  DebugEndMessage;
end;

procedure ReportDmaFault(Segment, RequesterId: Word; Address: QWord; IsWrite: Boolean; Reason: LongWord;
  ReasonText: PChar);
var
  Device: PDmaRemapDevice;
  Now: QWord;
begin
  Device := FindDmaRemapDevice(Segment, RequesterId);
  if Device = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('iommu');
    DebugWrite('DMA fault from ');
    WriteRequester(Segment, RequesterId);
    DebugWrite(' (no known function) at 0x');
    DebugWriteHex(Address, 1);
    DebugWrite(', reason 0x');
    DebugWriteHex(Reason, 2);
    if ReasonText <> nil then
    begin
      DebugWrite(' ');
      DebugWrite(ReasonText);
    end;
    DebugWriteLine('');
    DebugEndMessage;
    Exit;
  end;
  Inc(Device^.FaultCount);
  Now := UptimeMilliseconds;
  if (Device^.WindowStart = 0) or (Now - Device^.WindowStart >= FaultWindowMilliseconds) then
  begin
    Device^.WindowStart := Now;
    Device^.FaultsInWindow := 0;
    Device^.LinesInWindow := 0;
  end;
  Inc(Device^.FaultsInWindow);
  if (Device^.LinesInWindow < FaultLinesPerWindow) or (Device^.FaultCount <= FaultLinesPerWindow) then
  begin
    Inc(Device^.LinesInWindow);
    WriteFaultLine(Device^, RequesterId, Address, IsWrite, Reason, ReasonText);
    Device^.SuppressedLines := 0;
  end
  else
    Inc(Device^.SuppressedLines);
  if Assigned(Device^.FaultHandler) then
  begin
    if Device^.FaultsInWindow = 1 then
      Device^.FaultHandler(Device, Address, IsWrite, Device^.FaultContext);
  end
  else if (Device^.FaultsInWindow >= FaultStormCount) and not Device^.Fenced then
    FenceDmaDevice(Device^.Pci, 'its DMA keeps faulting and no driver handles it');
end;

procedure FlushOldPending;
var
  Index: Integer;
  Root: Integer;
  Domain: PDmaDomain;
  PreviousLevel: TPriorityLevel;
begin
  for Index := 0 to DeviceCount - 1 do
  begin
    Root := GroupRoot(Index);
    if Root <> Index then
      Continue;
    Domain := Devices[Index].Domain;
    if (Domain = nil) or (Domain^.Kind <> DmaDomainTranslated) or (Domain^.PendingCount = 0) then
      Continue;
    PreviousLevel := AcquireSpinLock(Domain^.Lock);
    if (Domain^.PendingCount > 0) and (UptimeMilliseconds - Domain^.PendingSince >= LazyFlushMilliseconds) then
      FlushPendingLocked(Domain^);
    ReleaseSpinLock(Domain^.Lock, PreviousLevel);
  end;
end;

procedure RunFaultThread(Context: Pointer);
var
  Elapsed: QWord;
begin
  Elapsed := 0;
  repeat
    if FlushLazy then
    begin
      SleepMilliseconds(LazyFlushMilliseconds);
      Elapsed := Elapsed + LazyFlushMilliseconds;
      FlushOldPending;
    end
    else
    begin
      SleepMilliseconds(FaultPollMilliseconds);
      Elapsed := FaultPollMilliseconds;
      { Ranges queued before a switch to strict. }
      FlushOldPending;
    end;
    if Elapsed >= FaultPollMilliseconds then
    begin
      Elapsed := 0;
      if Assigned(Driver.PollFaults) then
        Driver.PollFaults;
    end;
  until False;
end;

{ --- Io.Dma's side ------------------------------------------------------------------- }

procedure WriteDmaRemappingSummary;
var
  Index: Integer;
  Domain: PDmaDomain;
begin
  if not Active then
  begin
    DebugBeginMessage;
    DebugWriteTag('iommu');
    DebugWriteLine('DMA remapping is off');
    DebugEndMessage;
    Exit;
  end;
  for Index := 0 to DeviceCount - 1 do
  begin
    Domain := Devices[Index].Domain;
    WriteDevicePrefix(Devices[Index]);
    DebugWrite('group ');
    DebugWriteDecimal(GroupRoot(Index));
    case Domain^.Kind of
      DmaDomainIdentity: DebugWrite(', physical');
      DmaDomainBlocked: DebugWrite(', blocked');
    else
      begin
        DebugWrite(', domain ');
        DebugWriteDecimal(Domain^.Id);
        DebugWrite(', ');
        DebugWriteDecimal(Domain^.Space.AllocatedPages);
        DebugWrite(' pages mapped, ');
        DebugWriteDecimal(Domain^.MapCount);
        DebugWrite(' maps, ');
        DebugWriteDecimal(Domain^.FlushCount);
        DebugWrite(' invalidations');
      end;
    end;
    if Devices[Index].Aliases.Count > 1 then
    begin
      DebugWrite(', also ');
      WriteRequester(Devices[Index].Segment, Devices[Index].Aliases.Ids[1]);
    end;
    if Devices[Index].External then
      DebugWrite(', external');
    if Devices[Index].Fenced then
      DebugWrite(', fenced');
    if Devices[Index].FaultCount > 0 then
    begin
      DebugWrite(', ');
      DebugWriteDecimal(Devices[Index].FaultCount);
      DebugWrite(' faults');
    end;
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

end.
