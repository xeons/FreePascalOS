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
  The Intel VT-d remapping units (the ACPI DMAR table) as interrupt
  remapping (Hal.IntelRemapping) and DMA remapping (Iommu.IntelDomains)
  both use them: their registers, the global command register, and the
  queued invalidation queue.

  The queue (256 descriptors, one page) is shared: descriptors go in
  under the unit's lock with room checked against the head register,
  and a wait descriptor stores an increasing number in the unit's
  status word, so callers on several processors can wait at once (as
  Linux's qi_submit_sync waits on its own slot's status). An invalid
  descriptor (FSTS.IQE) is overwritten by a wait so the queue goes on,
  and time-outs and completion errors (ITE, ICE) are cleared; each is
  counted on the unit.

  The global command register's one-shot commands (set root table
  pointer, set interrupt table pointer, write buffer flush) are sent
  with the kept-on commands read back from the status register, as
  Linux keeps iommu->gcmd. Waits spin; none is made inside an
  interrupt handler.
}
unit Hal.IntelIommuUnits;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.DmarTable,
  Kernel.SpinLock;

const
  MaximumIntelUnits = MaximumDmarUnits;

  RegisterIntelVersion = $00;
  RegisterIntelCapability = $08;
  RegisterIntelExtendedCapability = $10;
  RegisterIntelGlobalCommand = $18;
  RegisterIntelGlobalStatus = $1C;
  RegisterIntelRootTable = $20;
  RegisterIntelContextCommand = $28;
  RegisterIntelFaultStatus = $34;
  RegisterIntelFaultEventControl = $38;
  RegisterIntelProtectedMemoryEnable = $64;
  RegisterIntelQueueHead = $80;
  RegisterIntelQueueTail = $88;
  RegisterIntelQueueAddress = $90;
  RegisterIntelInterruptTable = $B8;

  IntelCommandTranslationEnable = LongWord(1) shl 31;
  IntelCommandSetRootTable = LongWord(1) shl 30;
  IntelCommandWriteBufferFlush = LongWord(1) shl 27;
  IntelCommandQueueEnable = LongWord(1) shl 26;
  IntelCommandRemapEnable = LongWord(1) shl 25;
  IntelCommandSetInterruptTable = LongWord(1) shl 24;
  IntelCommandCompatibilityFormat = LongWord(1) shl 23;

  { Capability register fields. }
  IntelCapabilityRequiredWriteBufferFlush = QWord(1) shl 4;
  IntelCapabilityCachingMode = QWord(1) shl 7;
  IntelCapabilityPageSelectiveInvalidation = QWord(1) shl 39;
  IntelCapabilityDrainWrites = QWord(1) shl 54;
  IntelCapabilityDrainReads = QWord(1) shl 55;
  { Extended capability register bits. }
  IntelExtendedCoherent = QWord(1);
  IntelExtendedQueuedInvalidation = QWord(1) shl 1;
  IntelExtendedDeviceTlb = QWord(1) shl 2;
  IntelExtendedInterruptRemapping = QWord(1) shl 3;
  IntelExtendedInterruptMode = QWord(1) shl 4;
  IntelExtendedPassThrough = QWord(1) shl 6;
  IntelExtendedScalableMode = QWord(1) shl 43;

  { Fault status register bits. }
  IntelFaultOverflow = LongWord(1);
  IntelFaultPending = LongWord(1) shl 1;
  IntelFaultQueueError = LongWord(1) shl 4;
  IntelFaultCompletionError = LongWord(1) shl 5;
  IntelFaultTimeOut = LongWord(1) shl 6;
  IntelFaultIndexShift = 8;

  { Invalidation descriptors' types. }
  IntelDescriptorContextCache = 1;
  IntelDescriptorIotlb = 2;
  IntelDescriptorDeviceIotlb = 3;
  IntelDescriptorInterruptEntryCache = 4;
  IntelDescriptorWait = 5;

type
  TIntelUnit = record
    Registers: PByte;
    Segment: Word;
    IncludesAll: Boolean;
    Capability: QWord;
    ExtendedCapability: QWord;
    Queue: PByte;
    QueuePhysical: QWord;
    QueueTail: LongWord;
    QueueHead: LongWord;
    QueueEnabled: Boolean;
    Status: PLongWord;
    StatusPhysical: QWord;
    Sequence: LongWord;
    Lock: TSpinLock;
    QueueErrors: LongWord;
    TimedOut: Boolean;
    { DMA remapping: the root table, and translation on. }
    RootTablePhysical: QWord;
    TranslationOn: Boolean;
  end;
  PIntelUnit = ^TIntelUnit;

{ Reads the DMAR and maps the units' registers (once); False if there
  is none. }
function FindIntelUnits: Boolean;
function IntelDmar: PDmarInformation;
function IntelUnitCount: Integer;
function IntelUnitAt(Index: Integer): PIntelUnit;

function ReadIntel32(var TheUnit: TIntelUnit; Offset: LongWord): LongWord;
procedure WriteIntel32(var TheUnit: TIntelUnit; Offset, Value: LongWord);
function ReadIntel64(var TheUnit: TIntelUnit; Offset: LongWord): QWord;
procedure WriteIntel64(var TheUnit: TIntelUnit; Offset: LongWord; Value: QWord);

{ Sends a kept-on command (TE, QIE, IRE, CFI) on or off and waits for
  its status bit. }
function SetIntelCommand(var TheUnit: TIntelUnit; Command: LongWord; TurnOn: Boolean): Boolean;
{ Sends a one-shot command (SRTP, SIRTP, WBF) and waits for it:
  SRTP and SIRTP set their status bit, WBF clears its. }
function RunIntelCommand(var TheUnit: TIntelUnit; Command: LongWord): Boolean;
{ Turns the invalidation queue on (once; again after a resume with
  Reset). }
function EnableIntelQueue(var TheUnit: TIntelUnit; Reset: Boolean): Boolean;
{ Queues a descriptor; the caller then calls WaitForIntelQueue. }
procedure QueueIntelDescriptor(var TheUnit: TIntelUnit; Low, High: QWord);
{ Queues a wait after what was queued and waits for it. }
function WaitForIntelQueue(var TheUnit: TIntelUnit): Boolean;
{ Flushes the write buffer where the unit needs it (CAP.RWBF or the
  quirk). }
procedure FlushIntelWriteBuffer(var TheUnit: TIntelUnit);
{ The chipset quirk that needs write-buffer flushes on units that do
  not say so (Linux's quirk_iommu_rwbf). }
procedure SetIntelWriteBufferQuirk;

{ Global context cache and IOTLB invalidations, waited for. }
procedure InvalidateIntelCachesGlobally(var TheUnit: TIntelUnit);
{ Points the unit at RootTablePhysical (legacy mode), throws every
  cached context and translation away, turns translation on and the
  protected memory regions off (Linux's iommu_enable_translation and
  iommu_disable_protect_mem_regions). }
function EnableIntelTranslation(var TheUnit: TIntelUnit; RootTablePhysical: QWord): Boolean;
{ Turns translation off (firmware left it on, or a failed start). }
procedure DisableIntelTranslation(var TheUnit: TIntelUnit);
{ After a resume: translation as it was, the queue reset first when
  interrupt remapping did not already. }
procedure ResumeIntelTranslation(QueueAlreadyReset: Boolean);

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
  RegisterWindow = $1000;
  QueueDescriptorBytes = 16;
  QueueEntries = 256;
  WaitSpins = 200000000;
  WaitStatusWrite = QWord(1) shl 5;
  WaitFenceFlag = QWord(1) shl 6;
  WriteBufferFlushStatus = LongWord(1) shl 27;
  { The status bits that stand for commands kept on (written back with
    every command): all but SRTP (30), FL (29), WBF (27), SIRTP (24). }
  PersistentStatus = LongWord($96FFFFFF);

var
  Dmar: TDmarInformation;
  DmarRead: Boolean = False;
  Units: array[0..MaximumIntelUnits - 1] of TIntelUnit;
  UnitCount: Integer = 0;
  WriteBufferQuirk: Boolean = False;

function ReadIntel32(var TheUnit: TIntelUnit; Offset: LongWord): LongWord;
begin
  Result := PLongWord(TheUnit.Registers + Offset)^;
end;

procedure WriteIntel32(var TheUnit: TIntelUnit; Offset, Value: LongWord);
begin
  PLongWord(TheUnit.Registers + Offset)^ := Value;
end;

function ReadIntel64(var TheUnit: TIntelUnit; Offset: LongWord): QWord;
begin
  Result := PQWord(TheUnit.Registers + Offset)^;
end;

procedure WriteIntel64(var TheUnit: TIntelUnit; Offset: LongWord; Value: QWord);
begin
  PQWord(TheUnit.Registers + Offset)^ := Value;
end;

function IntelDmar: PDmarInformation;
begin
  Result := @Dmar;
end;

function IntelUnitCount: Integer;
begin
  Result := UnitCount;
end;

function IntelUnitAt(Index: Integer): PIntelUnit;
begin
  Result := @Units[Index];
end;

procedure SetIntelWriteBufferQuirk;
begin
  WriteBufferQuirk := True;
end;

{ --- The global command register ------------------------------------------------ }

function WaitStatus(var TheUnit: TIntelUnit; Mask: LongWord; WantSet: Boolean): Boolean;
var
  Spins: QWord;
begin
  Spins := 0;
  while ((ReadIntel32(TheUnit, RegisterIntelGlobalStatus) and Mask) <> 0) <> WantSet do
  begin
    Inc(Spins);
    if Spins >= WaitSpins then
    begin
      TheUnit.TimedOut := True;
      Exit(False);
    end;
    CpuRelax;
  end;
  Result := True;
end;

function SetIntelCommand(var TheUnit: TIntelUnit; Command: LongWord; TurnOn: Boolean): Boolean;
var
  Kept: LongWord;
begin
  Kept := ReadIntel32(TheUnit, RegisterIntelGlobalStatus) and PersistentStatus;
  if TurnOn then
    Kept := Kept or Command
  else
    Kept := Kept and not Command;
  WriteIntel32(TheUnit, RegisterIntelGlobalCommand, Kept);
  Result := WaitStatus(TheUnit, Command, TurnOn);
end;

function RunIntelCommand(var TheUnit: TIntelUnit; Command: LongWord): Boolean;
begin
  WriteIntel32(TheUnit, RegisterIntelGlobalCommand,
    (ReadIntel32(TheUnit, RegisterIntelGlobalStatus) and PersistentStatus) or Command);
  if Command = IntelCommandWriteBufferFlush then
    Result := WaitStatus(TheUnit, WriteBufferFlushStatus, False)
  else
    Result := WaitStatus(TheUnit, Command, True);
end;

procedure FlushIntelWriteBuffer(var TheUnit: TIntelUnit);
var
  PreviousLevel: TPriorityLevel;
begin
  if ((TheUnit.Capability and IntelCapabilityRequiredWriteBufferFlush) = 0) and not WriteBufferQuirk then
    Exit;
  PreviousLevel := AcquireSpinLock(TheUnit.Lock);
  RunIntelCommand(TheUnit, IntelCommandWriteBufferFlush);
  ReleaseSpinLock(TheUnit.Lock, PreviousLevel);
end;

{ --- The invalidation queue ---------------------------------------------------- }

{ Caller holds the lock. An invalid descriptor at the head is
  overwritten by a wait so the queue goes on; time-outs and completion
  errors are cleared. }
procedure CheckQueueErrors(var TheUnit: TIntelUnit);
var
  FaultStatus: LongWord;
  Head: LongWord;
  Slot: PQWord;
begin
  FaultStatus := ReadIntel32(TheUnit, RegisterIntelFaultStatus);
  if (FaultStatus and (IntelFaultQueueError or IntelFaultTimeOut or IntelFaultCompletionError)) = 0 then
    Exit;
  Inc(TheUnit.QueueErrors);
  if (FaultStatus and IntelFaultQueueError) <> 0 then
  begin
    Head := LongWord((ReadIntel64(TheUnit, RegisterIntelQueueHead) shr 4) and (QueueEntries - 1));
    Slot := PQWord(TheUnit.Queue + Head * QueueDescriptorBytes);
    Slot[0] := IntelDescriptorWait;
    Slot[1] := 0;
    FullMemoryBarrier;
  end;
  WriteIntel32(TheUnit, RegisterIntelFaultStatus,
    FaultStatus and (IntelFaultQueueError or IntelFaultTimeOut or IntelFaultCompletionError));
end;

procedure QueueLocked(var TheUnit: TIntelUnit; Low, High: QWord);
var
  Slot: PQWord;
  NextTail: LongWord;
  Spins: QWord;
begin
  NextTail := (TheUnit.QueueTail + 1) mod QueueEntries;
  Spins := 0;
  while NextTail = TheUnit.QueueHead do
  begin
    TheUnit.QueueHead := LongWord((ReadIntel64(TheUnit, RegisterIntelQueueHead) shr 4) and (QueueEntries - 1));
    if NextTail <> TheUnit.QueueHead then
      Break;
    WriteIntel64(TheUnit, RegisterIntelQueueTail, QWord(TheUnit.QueueTail) * QueueDescriptorBytes);
    CheckQueueErrors(TheUnit);
    Inc(Spins);
    if Spins >= WaitSpins then
    begin
      TheUnit.TimedOut := True;
      Break;
    end;
    CpuRelax;
  end;
  Slot := PQWord(TheUnit.Queue + TheUnit.QueueTail * QueueDescriptorBytes);
  Slot[0] := Low;
  Slot[1] := High;
  TheUnit.QueueTail := NextTail;
end;

procedure QueueIntelDescriptor(var TheUnit: TIntelUnit; Low, High: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(TheUnit.Lock);
  QueueLocked(TheUnit, Low, High);
  ReleaseSpinLock(TheUnit.Lock, PreviousLevel);
end;

function WaitForIntelQueue(var TheUnit: TIntelUnit): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Wanted: LongWord;
  Spins: QWord;
begin
  PreviousLevel := AcquireSpinLock(TheUnit.Lock);
  {$push}{$Q-}{$R-} { the sequence number wraps }
  Inc(TheUnit.Sequence);
  {$pop}
  Wanted := TheUnit.Sequence;
  { Fence: what follows waits for what came before (Linux sets FN). }
  QueueLocked(TheUnit, IntelDescriptorWait or WaitStatusWrite or WaitFenceFlag or (QWord(Wanted) shl 32),
    TheUnit.StatusPhysical);
  FullMemoryBarrier;
  WriteIntel64(TheUnit, RegisterIntelQueueTail, QWord(TheUnit.QueueTail) * QueueDescriptorBytes);
  ReleaseSpinLock(TheUnit.Lock, PreviousLevel);
  Spins := 0;
  {$push}{$Q-}{$R-} { sequence numbers compared across a wrap }
  while LongInt(LongWord(AtomicLoad(PPtrUInt(TheUnit.Status)^)) - Wanted) < 0 do
  {$pop}
  begin
    Inc(Spins);
    if (Spins mod 4096) = 0 then
    begin
      PreviousLevel := AcquireSpinLock(TheUnit.Lock);
      CheckQueueErrors(TheUnit);
      ReleaseSpinLock(TheUnit.Lock, PreviousLevel);
    end;
    if Spins >= WaitSpins then
    begin
      TheUnit.TimedOut := True;
      Exit(False);
    end;
    CpuRelax;
  end;
  Result := True;
end;

function EnableIntelQueue(var TheUnit: TIntelUnit; Reset: Boolean): Boolean;
begin
  if TheUnit.QueueEnabled and not Reset then
    Exit(True);
  { Off first if firmware left it on (Linux's dmar_disable_qi waits for
    the queue to drain). }
  if (ReadIntel32(TheUnit, RegisterIntelGlobalStatus) and IntelCommandQueueEnable) <> 0 then
    SetIntelCommand(TheUnit, IntelCommandQueueEnable, False);
  TheUnit.QueueTail := 0;
  TheUnit.QueueHead := 0;
  TheUnit.Sequence := 0;
  TheUnit.Status^ := 0;
  ZeroMemory(TheUnit.Queue, QueueEntries * QueueDescriptorBytes);
  WriteIntel64(TheUnit, RegisterIntelQueueTail, 0);
  WriteIntel64(TheUnit, RegisterIntelQueueAddress, TheUnit.QueuePhysical);
  Result := SetIntelCommand(TheUnit, IntelCommandQueueEnable, True);
  TheUnit.QueueEnabled := Result;
end;

{ --- Translation ------------------------------------------------------------------ }

const
  ContextGranularityGlobal = QWord($10);
  IotlbGranularityGlobal = QWord($10);
  IotlbDrainReads = QWord(1) shl 7;
  IotlbDrainWrites = QWord(1) shl 6;
  ProtectedMemoryEnable = LongWord(1) shl 31;
  ProtectedRegionStatus = LongWord(1);

procedure InvalidateIntelCachesGlobally(var TheUnit: TIntelUnit);
var
  Low: QWord;
begin
  QueueIntelDescriptor(TheUnit, IntelDescriptorContextCache or ContextGranularityGlobal, 0);
  Low := IntelDescriptorIotlb or IotlbGranularityGlobal;
  if (TheUnit.Capability and IntelCapabilityDrainReads) <> 0 then
    Low := Low or IotlbDrainReads;
  if (TheUnit.Capability and IntelCapabilityDrainWrites) <> 0 then
    Low := Low or IotlbDrainWrites;
  QueueIntelDescriptor(TheUnit, Low, 0);
  WaitForIntelQueue(TheUnit);
end;

function EnableIntelTranslation(var TheUnit: TIntelUnit; RootTablePhysical: QWord): Boolean;
var
  Spins: QWord;
begin
  Result := False;
  TheUnit.RootTablePhysical := RootTablePhysical;
  if not EnableIntelQueue(TheUnit, False) then
    Exit;
  WriteIntel64(TheUnit, RegisterIntelRootTable, RootTablePhysical);
  if not RunIntelCommand(TheUnit, IntelCommandSetRootTable) then
    Exit;
  FlushIntelWriteBuffer(TheUnit);
  InvalidateIntelCachesGlobally(TheUnit);
  if not SetIntelCommand(TheUnit, IntelCommandTranslationEnable, True) then
    Exit;
  { The protected memory regions off once translation protects. }
  if (TheUnit.Capability and (QWord(3) shl 5)) <> 0 then
  begin
    WriteIntel32(TheUnit, RegisterIntelProtectedMemoryEnable,
      ReadIntel32(TheUnit, RegisterIntelProtectedMemoryEnable) and not ProtectedMemoryEnable);
    Spins := 0;
    while ((ReadIntel32(TheUnit, RegisterIntelProtectedMemoryEnable) and ProtectedRegionStatus) <> 0) and
          (Spins < WaitSpins) do
    begin
      Inc(Spins);
      CpuRelax;
    end;
  end;
  TheUnit.TranslationOn := True;
  Result := True;
end;

procedure DisableIntelTranslation(var TheUnit: TIntelUnit);
begin
  if (ReadIntel32(TheUnit, RegisterIntelGlobalStatus) and IntelCommandTranslationEnable) <> 0 then
    SetIntelCommand(TheUnit, IntelCommandTranslationEnable, False);
  TheUnit.TranslationOn := False;
end;

procedure ResumeIntelTranslation(QueueAlreadyReset: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to UnitCount - 1 do
    if Units[Index].TranslationOn then
    begin
      if not QueueAlreadyReset then
        EnableIntelQueue(Units[Index], True);
      EnableIntelTranslation(Units[Index], Units[Index].RootTablePhysical);
    end;
end;

{ --- Finding them -------------------------------------------------------------- }

function AddUnit(constref Source: TDmarUnit): Boolean;
var
  TheUnit: PIntelUnit;
begin
  Result := False;
  if UnitCount >= MaximumIntelUnits then
    Exit;
  TheUnit := @Units[UnitCount];
  TheUnit^.Registers := PByte(MapDeviceMemory(Source.RegisterBase, RegisterWindow));
  if TheUnit^.Registers = nil then
    Exit;
  TheUnit^.Segment := Source.Segment;
  TheUnit^.IncludesAll := (Source.Flags and DmarUnitIncludesAll) <> 0;
  TheUnit^.Capability := ReadIntel64(TheUnit^, RegisterIntelCapability);
  TheUnit^.ExtendedCapability := ReadIntel64(TheUnit^, RegisterIntelExtendedCapability);
  TheUnit^.QueuePhysical := AllocateZeroedPhysicalPage(PageUsageGeneral);
  TheUnit^.StatusPhysical := AllocateZeroedPhysicalPage(PageUsageGeneral);
  if (TheUnit^.QueuePhysical = 0) or (TheUnit^.StatusPhysical = 0) then
    Exit;
  TheUnit^.Queue := PByte(PhysicalToVirtual(TheUnit^.QueuePhysical));
  TheUnit^.Status := PLongWord(PhysicalToVirtual(TheUnit^.StatusPhysical));
  InitializeSpinLock(TheUnit^.Lock);
  Inc(UnitCount);
  Result := True;
end;

function FindIntelUnits: Boolean;
var
  Table: PAcpiTableHeader;
  Index: Integer;
begin
  if DmarRead then
    Exit(UnitCount > 0);
  DmarRead := True;
  Result := False;
  Table := FindAcpiTable('DMAR', 0);
  if (Table = nil) or not ParseDmar(PByte(Table), Table^.Length, Dmar) then
    Exit;
  for Index := 0 to Dmar.UnitCount - 1 do
    if not AddUnit(Dmar.Units[Index]) then
      Exit;
  Result := UnitCount > 0;
end;

end.
