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
  The AMD IOMMUs (AMD-Vi, the ACPI IVRS table) as interrupt remapping
  (Hal.AmdRemapping) and DMA remapping (Iommu.AmdDomains) both use
  them: one device table for every IOMMU of the segment, each IOMMU's
  command buffer and event log, and turning them on.

  The device table has 32 bytes per device id, for ids 0 to the last
  the IVRS names (rounded up to a power of two pages, at most 2 MiB),
  as Linux sizes it. An entry's interrupt half (its third word) and
  its translation half (the first two) are written by the two users
  under one lock; the bits the IVRS's device settings ask for (INIT,
  external interrupt, NMI, LINT0 and LINT1 passed through, the system
  management field, and erratum 63's IW for system management 01b) are
  part of every entry written, as Linux keeps them
  (amd_iommu_make_clear_dte).

  Turning an IOMMU on follows Linux's early_enable_iommu: off first,
  the control bits from the IVHD flags (HT tunnel, pass posted writes,
  response pass posted writes, isochronous), coherent table walks, the
  invalidation timeout at 1 s, enhanced PPR handling where the EFR
  says, the device table, a 512-entry command buffer and (for DMA
  remapping) a 512-entry event log, guest APIC (128-bit interrupt
  entries) and x2APIC ids when interrupts are remapped, then the
  IOMMU itself; then every cache invalidated (INVALIDATE_IOMMU_ALL
  where the EFR has IA, else each device entry and interrupt table).

  Commands are queued under the IOMMU's lock with room checked against
  the head register, and waited for with COMPLETION_WAIT storing an
  increasing number (Linux's cmd_sem), so callers on several
  processors can wait at once. Waits spin; none is made inside an
  interrupt handler.
}
unit Hal.AmdIommuUnits;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.IvrsTable,
  Kernel.SpinLock;

const
  MaximumAmdIommus = MaximumIvrsUnits;

  AmdCommandCompletionWait = 1;
  AmdCommandInvalidateDeviceEntry = 2;
  AmdCommandInvalidatePages = 3;
  AmdCommandInvalidateInterruptTable = 5;
  AmdCommandInvalidateAll = 8;

  { Extended feature register bits. }
  AmdFeatureExtendedIds = QWord(1) shl 2;
  AmdFeatureGuestApic = QWord(1) shl 7;
  AmdFeatureInvalidateAll = QWord(1) shl 6;
  AmdFeatureHostAddressSizeShift = 10;
  AmdFeatureEnhancedPageRequests = QWord(1) shl 50;

  { Device table entry, first word. }
  AmdEntryValid = QWord(1);
  AmdEntryTranslationValid = QWord(1) shl 1;
  AmdEntryModeShift = 9;
  AmdEntryRead = QWord(1) shl 61;
  AmdEntryWrite = QWord(1) shl 62;
  { Third word: the interrupt half. }
  AmdEntryInterruptValid = QWord(1);

type
  TAmdIommu = record
    Registers: PByte;
    DeviceId: Word;
    Segment: Word;
    CapabilityOffset: Word;
    IvhdFlags: Byte;
    Features: QWord;
    Commands: PByte;
    CommandsPhysical: QWord;
    CommandTail: LongWord;
    CommandHead: LongWord;
    Semaphore: PQWord;
    SemaphorePhysical: QWord;
    Sequence: QWord;
    Events: PByte;
    EventsPhysical: QWord;
    Lock: TSpinLock;
    { A command did not complete in time (reported once). }
    TimedOut: Boolean;
  end;
  PAmdIommu = ^TAmdIommu;

{ Reads the IVRS and maps the IOMMUs' registers (once); False if there
  is none. }
function FindAmdIommus: Boolean;
function AmdIvrs: PIvrsInformation;
function AmdIommuCount: Integer;
function AmdIommuAt(Index: Integer): PAmdIommu;
{ Turns every IOMMU on (once; again after a resume). ForInterrupts
  asks for the interrupt remapping controls (guest APIC, and x2APIC
  ids with ExtendedIds), ForDma for the event log. Both users call it;
  the second call adds what it needs. }
function StartAmdIommus(ForInterrupts, ExtendedIds, ForDma: Boolean): Boolean;
procedure ResumeAmdIommus;
function AmdIommusAreStarted: Boolean;

{ The device table: entries 0 to AmdDeviceIdLimit - 1. }
function AmdDeviceIdLimit: LongWord;
{ Sets the interrupt half (the third word) of DeviceId's entry and
  tells every IOMMU. }
procedure SetAmdInterruptEntry(DeviceId: LongWord; Value: QWord);
{ Sets the translation half (first two words) of DeviceId's entry,
  the IVRS's settings added, and tells every IOMMU; a valid entry is
  first made blocking, so the IOMMU never reads a mix of the two. }
procedure SetAmdTranslationEntry(DeviceId: LongWord; Word0, Word1: QWord);
{ Every entry not valid yet made valid with no access (V and TV, the
  IVRS's settings), then every IOMMU's caches thrown away: what Linux
  does for every device id (init_device_table_dma). }
procedure BlockUnusedAmdDeviceEntries;
{ The first word of DeviceId's entry (for the log and tests). }
function ReadAmdDeviceEntry(DeviceId: LongWord; WordIndex: Integer): QWord;

{ Queues a command (four 32-bit words) on Iommu; the caller then calls
  WaitForAmdCommands. }
procedure QueueAmdCommand(var Iommu: TAmdIommu; Word0, Word1, Word2, Word3: LongWord);
{ Queues a completion wait after what was queued and waits for it.
  False if it did not complete. }
function WaitForAmdCommands(var Iommu: TAmdIommu): Boolean;
{ Invalidates DeviceId's entry and its interrupt table on every IOMMU,
  and waits. }
procedure InvalidateAmdDevice(DeviceId: LongWord; InterruptTable: Boolean);

const
  AmdEventLogEntries = 512;
  AmdEventBytes = 16;
  RegisterAmdEventHead = $2010;
  RegisterAmdEventTail = $2018;
  RegisterAmdStatus = $2020;
  AmdStatusEventOverflow = 1;
  AmdStatusEventInterrupt = 2;

function ReadAmdRegister(var Iommu: TAmdIommu; Offset: LongWord): QWord;
procedure WriteAmdRegister(var Iommu: TAmdIommu; Offset: LongWord; Value: QWord);
{ Turns event logging off and on again (after an overflow). }
procedure RestartAmdEventLog(var Iommu: TAmdIommu);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.DeviceMapping,
  Kernel.PriorityLevel,
  Kernel.Arch.Cpu,
  Firmware.Acpi;

const
  RegisterWindow = $4000;
  RegisterDeviceTable = $0000;
  RegisterCommandBuffer = $0008;
  RegisterEventLog = $0010;
  RegisterControl = $0018;
  RegisterExtendedFeatures = $0030;
  RegisterCommandHead = $2000;
  RegisterCommandTail = $2008;

  ControlIommuEnable = 0;
  ControlHyperTransportTunnel = 1;
  ControlEventLogEnable = 2;
  ControlEventInterruptEnable = 3;
  ControlCompletionWaitInterrupt = 4;
  ControlInvalidationTimeout = 5;
  ControlPassPostedWrites = 8;
  ControlResponsePassPostedWrites = 9;
  ControlCoherent = 10;
  ControlIsochronous = 11;
  ControlCommandBufferEnable = 12;
  ControlPprLogEnable = 13;
  ControlPprInterruptEnable = 14;
  ControlPprEnable = 15;
  ControlGuestTranslation = 16;
  ControlGuestApic = 17;
  ControlGuestApicLog = 28;
  ControlGuestApicInterrupt = 29;
  ControlEnhancedPageRequests = 45;
  ControlExtendedIds = 50;
  { 4: one second (Linux's CTRL_INV_TO_1S). }
  InvalidationTimeoutOneSecond = 4;

  CommandEntries = 512;
  CommandBytes = 16;
  { log2 of the entries, in the base registers' bits 59:56. }
  RingLengthField = 9;
  WaitSpins = 200000000;
  DeviceEntryBytes = 32;

  SettingsSystemManagementShift = 40;

var
  Ivrs: TIvrsInformation;
  IvrsRead: Boolean = False;
  Iommus: array[0..MaximumAmdIommus - 1] of TAmdIommu;
  IommuCount: Integer = 0;
  DeviceTable: PQWord = nil;
  DeviceTablePhysical: QWord = 0;
  DeviceTablePages: QWord = 0;
  DeviceIdLimit: LongWord = 0;
  DeviceTableLock: TSpinLock;
  Started: Boolean = False;
  WantInterrupts: Boolean = False;
  WantExtendedIds: Boolean = False;
  WantDma: Boolean = False;

function ReadAmdRegister(var Iommu: TAmdIommu; Offset: LongWord): QWord;
begin
  Result := PQWord(Iommu.Registers + Offset)^;
end;

procedure WriteAmdRegister(var Iommu: TAmdIommu; Offset: LongWord; Value: QWord);
begin
  PQWord(Iommu.Registers + Offset)^ := Value;
end;

function AmdIvrs: PIvrsInformation;
begin
  Result := @Ivrs;
end;

function AmdIommuCount: Integer;
begin
  Result := IommuCount;
end;

function AmdIommuAt(Index: Integer): PAmdIommu;
begin
  Result := @Iommus[Index];
end;

function AmdDeviceIdLimit: LongWord;
begin
  Result := DeviceIdLimit;
end;

function AmdIommusAreStarted: Boolean;
begin
  Result := Started;
end;

{ --- Commands ---------------------------------------------------------------- }

{ Caller holds Iommu.Lock. }
procedure QueueLocked(var Iommu: TAmdIommu; Word0, Word1, Word2, Word3: LongWord);
var
  Slot: PLongWord;
  NextTail: LongWord;
  Spins: QWord;
begin
  NextTail := (Iommu.CommandTail + 1) mod CommandEntries;
  { Room left: the head read again while the buffer looks full. }
  Spins := 0;
  while NextTail = Iommu.CommandHead do
  begin
    Iommu.CommandHead := LongWord((ReadAmdRegister(Iommu, RegisterCommandHead) shr 4) and (CommandEntries - 1));
    if NextTail <> Iommu.CommandHead then
      Break;
    { What was queued must be sent for the head to move. }
    WriteAmdRegister(Iommu, RegisterCommandTail, QWord(Iommu.CommandTail) * CommandBytes);
    Inc(Spins);
    if Spins >= WaitSpins then
    begin
      Iommu.TimedOut := True;
      Break;
    end;
    CpuRelax;
  end;
  Slot := PLongWord(Iommu.Commands + Iommu.CommandTail * CommandBytes);
  Slot[0] := Word0;
  Slot[1] := Word1;
  Slot[2] := Word2;
  Slot[3] := Word3;
  Iommu.CommandTail := NextTail;
end;

procedure QueueAmdCommand(var Iommu: TAmdIommu; Word0, Word1, Word2, Word3: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Iommu.Lock);
  QueueLocked(Iommu, Word0, Word1, Word2, Word3);
  ReleaseSpinLock(Iommu.Lock, PreviousLevel);
end;

function WaitForAmdCommands(var Iommu: TAmdIommu): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Wanted: QWord;
  Spins: QWord;
begin
  { The number and its wait queued together, so the numbers stored
    only grow. }
  PreviousLevel := AcquireSpinLock(Iommu.Lock);
  Inc(Iommu.Sequence);
  Wanted := Iommu.Sequence;
  QueueLocked(Iommu, LongWord(Iommu.SemaphorePhysical and $FFFFFFF8) or 1,
    LongWord(Iommu.SemaphorePhysical shr 32) or (AmdCommandCompletionWait shl 28), LongWord(Wanted),
    LongWord(Wanted shr 32));
  FullMemoryBarrier;
  WriteAmdRegister(Iommu, RegisterCommandTail, QWord(Iommu.CommandTail) * CommandBytes);
  ReleaseSpinLock(Iommu.Lock, PreviousLevel);
  Spins := 0;
  {$push}{$Q-}{$R-} { sequence numbers compared across a wrap }
  while Int64(QWord(AtomicLoad(PPtrUInt(Iommu.Semaphore)^)) - Wanted) < 0 do
  {$pop}
  begin
    Inc(Spins);
    if Spins >= WaitSpins then
    begin
      Iommu.TimedOut := True;
      Exit(False);
    end;
    CpuRelax;
  end;
  Result := True;
end;

procedure InvalidateAmdDevice(DeviceId: LongWord; InterruptTable: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to IommuCount - 1 do
  begin
    QueueAmdCommand(Iommus[Index], DeviceId, AmdCommandInvalidateDeviceEntry shl 28, 0, 0);
    if InterruptTable then
      QueueAmdCommand(Iommus[Index], DeviceId, AmdCommandInvalidateInterruptTable shl 28, 0, 0);
    WaitForAmdCommands(Iommus[Index]);
  end;
end;

{ --- The device table ----------------------------------------------------- }

{ The bits the IVRS's settings for DeviceId put in words 0, 1 and 2. }
procedure SettingsBits(DeviceId: LongWord; out Word0, Word1, Word2: QWord);
var
  Settings: Byte;
  SystemManagement: QWord;
begin
  Word0 := 0;
  Word1 := 0;
  Word2 := 0;
  if (DeviceId > $FFFF) or not IvrsSettingsOf(Ivrs, Word(DeviceId), Settings) or (Settings = 0) then
    Exit;
  if (Settings and IvrsSettingInitPass) <> 0 then
    Word2 := Word2 or (QWord(1) shl 56);
  if (Settings and IvrsSettingExternalInterruptPass) <> 0 then
    Word2 := Word2 or (QWord(1) shl 57);
  if (Settings and IvrsSettingNmiPass) <> 0 then
    Word2 := Word2 or (QWord(1) shl 58);
  if (Settings and IvrsSettingLint0Pass) <> 0 then
    Word2 := Word2 or (QWord(1) shl 62);
  if (Settings and IvrsSettingLint1Pass) <> 0 then
    Word2 := Word2 or (QWord(1) shl 63);
  SystemManagement := (Settings and IvrsSettingSystemManagementMask) shr IvrsSettingSystemManagementShift;
  Word1 := SystemManagement shl SettingsSystemManagementShift;
  { Erratum 63: system management 01b also needs IW. }
  if SystemManagement = 1 then
    Word0 := AmdEntryWrite;
end;

procedure SetAmdInterruptEntry(DeviceId: LongWord; Value: QWord);
var
  PreviousLevel: TPriorityLevel;
  Word0: QWord;
  Word1: QWord;
  Word2: QWord;
begin
  if (DeviceTable = nil) or (DeviceId >= DeviceIdLimit) then
    Exit;
  SettingsBits(DeviceId, Word0, Word1, Word2);
  PreviousLevel := AcquireSpinLock(DeviceTableLock);
  DeviceTable[DeviceId * 4 + 2] := Value or Word2;
  FullMemoryBarrier;
  ReleaseSpinLock(DeviceTableLock, PreviousLevel);
  InvalidateAmdDevice(DeviceId, True);
end;

procedure SetAmdTranslationEntry(DeviceId: LongWord; Word0, Word1: QWord);
var
  PreviousLevel: TPriorityLevel;
  Settings0: QWord;
  Settings1: QWord;
  Settings2: QWord;
  WasValid: Boolean;
begin
  if (DeviceTable = nil) or (DeviceId >= DeviceIdLimit) then
    Exit;
  SettingsBits(DeviceId, Settings0, Settings1, Settings2);
  PreviousLevel := AcquireSpinLock(DeviceTableLock);
  WasValid := (DeviceTable[DeviceId * 4] and AmdEntryValid) <> 0;
  if WasValid then
    DeviceTable[DeviceId * 4] := AmdEntryValid or AmdEntryTranslationValid;
  ReleaseSpinLock(DeviceTableLock, PreviousLevel);
  if WasValid then
    InvalidateAmdDevice(DeviceId, False);
  PreviousLevel := AcquireSpinLock(DeviceTableLock);
  DeviceTable[DeviceId * 4 + 1] := Word1 or Settings1;
  FullMemoryBarrier;
  DeviceTable[DeviceId * 4] := Word0 or Settings0;
  FullMemoryBarrier;
  ReleaseSpinLock(DeviceTableLock, PreviousLevel);
  InvalidateAmdDevice(DeviceId, False);
end;

procedure InvalidateEverything(var Iommu: TAmdIommu); forward;

procedure BlockUnusedAmdDeviceEntries;
var
  PreviousLevel: TPriorityLevel;
  DeviceId: LongWord;
  Settings0: QWord;
  Settings1: QWord;
  Settings2: QWord;
  Index: Integer;
begin
  if DeviceTable = nil then
    Exit;
  DeviceId := 0;
  while DeviceId < DeviceIdLimit do
  begin
    if (DeviceTable[DeviceId * 4] and AmdEntryValid) = 0 then
    begin
      SettingsBits(DeviceId, Settings0, Settings1, Settings2);
      PreviousLevel := AcquireSpinLock(DeviceTableLock);
      DeviceTable[DeviceId * 4 + 1] := Settings1;
      FullMemoryBarrier;
      DeviceTable[DeviceId * 4] := AmdEntryValid or AmdEntryTranslationValid or Settings0;
      ReleaseSpinLock(DeviceTableLock, PreviousLevel);
    end;
    Inc(DeviceId);
  end;
  FullMemoryBarrier;
  for Index := 0 to IommuCount - 1 do
    InvalidateEverything(Iommus[Index]);
end;

function ReadAmdDeviceEntry(DeviceId: LongWord; WordIndex: Integer): QWord;
begin
  Result := 0;
  if (DeviceTable <> nil) and (DeviceId < DeviceIdLimit) and (WordIndex >= 0) and (WordIndex < 4) then
    Result := DeviceTable[DeviceId * 4 + LongWord(WordIndex)];
end;

{ --- Finding them ----------------------------------------------------------------- }

function MapUnit(var Iommu: TAmdIommu; constref Source: TIvrsUnit): Boolean;
begin
  Result := False;
  Iommu.Registers := PByte(MapDeviceMemory(Source.RegisterBase, RegisterWindow));
  if Iommu.Registers = nil then
    Exit;
  Iommu.DeviceId := Source.DeviceId;
  Iommu.Segment := Source.Segment;
  Iommu.CapabilityOffset := Source.CapabilityOffset;
  Iommu.IvhdFlags := Source.Flags;
  { The EFR the IVHD gives (11h, 40h), else the register's (Linux
    prefers the table's when it has one). }
  Iommu.Features := Source.ExtendedFeatures;
  if Iommu.Features = 0 then
    Iommu.Features := ReadAmdRegister(Iommu, RegisterExtendedFeatures);
  Iommu.CommandsPhysical := AllocateZeroedContiguousPhysicalPages(CommandEntries * CommandBytes div PageSize,
    High(TPhysicalAddress), PageUsageGeneral);
  Iommu.EventsPhysical := AllocateZeroedContiguousPhysicalPages(AmdEventLogEntries * AmdEventBytes div PageSize,
    High(TPhysicalAddress), PageUsageGeneral);
  Iommu.SemaphorePhysical := AllocateZeroedPhysicalPage(PageUsageGeneral);
  if (Iommu.CommandsPhysical = 0) or (Iommu.EventsPhysical = 0) or (Iommu.SemaphorePhysical = 0) then
    Exit;
  Iommu.Commands := PByte(PhysicalToVirtual(Iommu.CommandsPhysical));
  Iommu.Events := PByte(PhysicalToVirtual(Iommu.EventsPhysical));
  Iommu.Semaphore := PQWord(PhysicalToVirtual(Iommu.SemaphorePhysical));
  InitializeSpinLock(Iommu.Lock);
  Result := True;
end;

function FindAmdIommus: Boolean;
var
  Table: PAcpiTableHeader;
  Index: Integer;
  Bytes: QWord;
begin
  if IvrsRead then
    Exit(IommuCount > 0);
  IvrsRead := True;
  Result := False;
  InitializeSpinLock(DeviceTableLock);
  Table := FindAcpiTable('IVRS', 0);
  if (Table = nil) or not ParseIvrs(PByte(Table), Table^.Length, Ivrs) then
    Exit;
  for Index := 0 to Ivrs.UnitCount - 1 do
  begin
    if not MapUnit(Iommus[IommuCount], Ivrs.Units[Index]) then
      Exit;
    Inc(IommuCount);
  end;
  { The device table: ids 0 to the last named, a power of two pages. }
  DeviceIdLimit := LongWord(Ivrs.LastDeviceId) + 1;
  if Ivrs.LastDeviceId < 0 then
    DeviceIdLimit := 256;
  Bytes := PageSize;
  while Bytes < QWord(DeviceIdLimit) * DeviceEntryBytes do
    Bytes := Bytes * 2;
  DeviceTablePages := Bytes div PageSize;
  DeviceIdLimit := LongWord(Bytes div DeviceEntryBytes);
  DeviceTablePhysical := AllocateZeroedContiguousPhysicalPages(DeviceTablePages, High(TPhysicalAddress),
    PageUsageGeneral);
  if DeviceTablePhysical = 0 then
    Exit;
  DeviceTable := PQWord(PhysicalToVirtual(DeviceTablePhysical));
  Result := IommuCount > 0;
end;

{ --- Turning them on --------------------------------------------------------------- }

function ControlBit(Bit: Integer): QWord;
begin
  Result := QWord(1) shl Bit;
end;

procedure InvalidateEverything(var Iommu: TAmdIommu);
var
  DeviceId: LongWord;
begin
  if (Iommu.Features and AmdFeatureInvalidateAll) <> 0 then
    QueueAmdCommand(Iommu, 0, AmdCommandInvalidateAll shl 28, 0, 0)
  else
  begin
    DeviceId := 0;
    while DeviceId < DeviceIdLimit do
    begin
      QueueAmdCommand(Iommu, DeviceId, AmdCommandInvalidateDeviceEntry shl 28, 0, 0);
      QueueAmdCommand(Iommu, DeviceId, AmdCommandInvalidateInterruptTable shl 28, 0, 0);
      if (DeviceId mod 64) = 63 then
        WaitForAmdCommands(Iommu);
      Inc(DeviceId);
    end;
  end;
  WaitForAmdCommands(Iommu);
end;

function EnableIommu(var Iommu: TAmdIommu): Boolean;
var
  Control: QWord;
begin
  { Off, with everything it was doing (Linux's iommu_disable). }
  Control := ReadAmdRegister(Iommu, RegisterControl);
  Control := Control and not (ControlBit(ControlIommuEnable) or ControlBit(ControlCommandBufferEnable) or
    ControlBit(ControlEventLogEnable) or ControlBit(ControlEventInterruptEnable) or
    ControlBit(ControlCompletionWaitInterrupt) or ControlBit(ControlPprLogEnable) or
    ControlBit(ControlPprInterruptEnable) or ControlBit(ControlPprEnable) or ControlBit(ControlGuestTranslation) or
    ControlBit(ControlGuestApic) or ControlBit(ControlGuestApicLog) or ControlBit(ControlGuestApicInterrupt) or
    ControlBit(ControlExtendedIds));
  WriteAmdRegister(Iommu, RegisterControl, Control);
  { iommu_init_flags. }
  Control := Control and not (ControlBit(ControlHyperTransportTunnel) or ControlBit(ControlPassPostedWrites) or
    ControlBit(ControlResponsePassPostedWrites) or ControlBit(ControlIsochronous) or
    (QWord(7) shl ControlInvalidationTimeout));
  if (Iommu.IvhdFlags and IvhdFlagHyperTransportTunnel) <> 0 then
    Control := Control or ControlBit(ControlHyperTransportTunnel);
  if (Iommu.IvhdFlags and IvhdFlagPassPostedWrites) <> 0 then
    Control := Control or ControlBit(ControlPassPostedWrites);
  if (Iommu.IvhdFlags and IvhdFlagResponsePassPostedWrites) <> 0 then
    Control := Control or ControlBit(ControlResponsePassPostedWrites);
  if (Iommu.IvhdFlags and IvhdFlagIsochronous) <> 0 then
    Control := Control or ControlBit(ControlIsochronous);
  Control := Control or ControlBit(ControlCoherent) or
    (QWord(InvalidationTimeoutOneSecond) shl ControlInvalidationTimeout);
  if (Iommu.Features and AmdFeatureEnhancedPageRequests) <> 0 then
    Control := Control or ControlBit(ControlEnhancedPageRequests);
  WriteAmdRegister(Iommu, RegisterControl, Control);
  WriteAmdRegister(Iommu, RegisterDeviceTable, DeviceTablePhysical or (DeviceTablePages - 1));
  { The command buffer, empty. }
  WriteAmdRegister(Iommu, RegisterCommandBuffer, Iommu.CommandsPhysical or (QWord(RingLengthField) shl 56));
  WriteAmdRegister(Iommu, RegisterCommandHead, 0);
  WriteAmdRegister(Iommu, RegisterCommandTail, 0);
  Iommu.CommandTail := 0;
  Iommu.CommandHead := 0;
  Control := Control or ControlBit(ControlCommandBufferEnable);
  WriteAmdRegister(Iommu, RegisterControl, Control);
  if WantDma then
  begin
    WriteAmdRegister(Iommu, RegisterEventLog, Iommu.EventsPhysical or (QWord(RingLengthField) shl 56));
    WriteAmdRegister(Iommu, RegisterAmdEventHead, 0);
    WriteAmdRegister(Iommu, RegisterAmdEventTail, 0);
    Control := Control or ControlBit(ControlEventLogEnable);
    WriteAmdRegister(Iommu, RegisterControl, Control);
  end;
  if WantInterrupts then
  begin
    Control := Control or ControlBit(ControlGuestApic);
    if WantExtendedIds then
      Control := Control or ControlBit(ControlExtendedIds);
    WriteAmdRegister(Iommu, RegisterControl, Control);
  end;
  WriteAmdRegister(Iommu, RegisterControl, Control or ControlBit(ControlIommuEnable));
  InvalidateEverything(Iommu);
  Result := not Iommu.TimedOut;
end;

function StartAmdIommus(ForInterrupts, ExtendedIds, ForDma: Boolean): Boolean;
var
  Index: Integer;
  Changed: Boolean;
begin
  Result := False;
  if not FindAmdIommus then
    Exit;
  for Index := 0 to IommuCount - 1 do
  begin
    if ForInterrupts and ((Iommus[Index].Features and AmdFeatureGuestApic) = 0) then
      Exit;
    if ForInterrupts and ExtendedIds and ((Iommus[Index].Features and AmdFeatureExtendedIds) = 0) then
      Exit;
  end;
  Changed := not Started or (ForInterrupts and not WantInterrupts) or (ForDma and not WantDma);
  WantInterrupts := WantInterrupts or ForInterrupts;
  WantExtendedIds := WantExtendedIds or ExtendedIds;
  WantDma := WantDma or ForDma;
  if Changed then
    for Index := 0 to IommuCount - 1 do
      if not EnableIommu(Iommus[Index]) then
        Exit;
  Started := True;
  Result := True;
end;

procedure InvalidateValidEntries(var Iommu: TAmdIommu);
var
  DeviceId: LongWord;
  Queued: LongWord;
begin
  DeviceId := 0;
  Queued := 0;
  while DeviceId < DeviceIdLimit do
  begin
    if (DeviceTable[DeviceId * 4] and AmdEntryValid) <> 0 then
    begin
      QueueAmdCommand(Iommu, DeviceId, AmdCommandInvalidateDeviceEntry shl 28, 0, 0);
      Inc(Queued);
      if (Queued mod 64) = 0 then
        WaitForAmdCommands(Iommu);
    end;
    Inc(DeviceId);
  end;
  WaitForAmdCommands(Iommu);
end;

procedure ResumeAmdIommus;
var
  Index: Integer;
begin
  if not Started then
    Exit;
  for Index := 0 to IommuCount - 1 do
  begin
    EnableIommu(Iommus[Index]);
    { Every entry in use told again, one by one, even where INVALIDATE_ALL
      was enough: after a reset QEMU's AMD-Vi picks a device's address
      space (translated or not) only from an entry invalidation. }
    if WantDma then
      InvalidateValidEntries(Iommus[Index]);
  end;
end;

procedure RestartAmdEventLog(var Iommu: TAmdIommu);
var
  Control: QWord;
begin
  Control := ReadAmdRegister(Iommu, RegisterControl);
  WriteAmdRegister(Iommu, RegisterControl, Control and not ControlBit(ControlEventLogEnable));
  WriteAmdRegister(Iommu, RegisterAmdStatus, AmdStatusEventOverflow or AmdStatusEventInterrupt);
  WriteAmdRegister(Iommu, RegisterAmdEventHead, 0);
  WriteAmdRegister(Iommu, RegisterAmdEventTail, 0);
  WriteAmdRegister(Iommu, RegisterControl, Control or ControlBit(ControlEventLogEnable));
end;

end.
