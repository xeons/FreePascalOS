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
  The firmware's generic hardware error sources (GHES, ACPI 6.5,
  18.3.2.7) and its boot error region (BERT, 18.3.1), as Linux's ghes.c
  and bert.c read them (behaviour only).

  A GHES source is a register holding the physical address of an error
  status block: the firmware fills the block (CPER sections, Firmware.
  CperRecords) and tells the OS - by a poll interval, an SCI or GPIO
  event (a Notify on the "hardware error device", PNP0C33), an NMI, ...
  The hardware errors thread reads a block with an error, submits a
  record per section, clears the block's status and, for version 2
  sources, acknowledges the read in the firmware's register.

  - Polled: every poll interval the HEST gives (at least 1 s).
  - SCI and GPIO: on PNP0C33's Notify, every SCI/GPIO source is read.
  - NMI (x86): the NMI handler looks at its sources' blocks (mapped at
    start); a fatal one panics there, anything else is left for the
    thread's next round (it cannot be woken from an NMI: it reads them
    every second).
  - Others (external interrupt, GSIV, CMCI and MCE-notified sources;
    arm64's SEA, SEI and SDEI): read every second by the thread, Linux
    connects these to their interrupts (docs/architecture/hardware-
    errors.md).

  A fatal block panics (Linux's __ghes_panic), with its records printed
  and the first kept in the error record store for the next boot.
  Uncorrected memory errors with an address retire the page.

  BERT: at start, every error status block in the region is read as the
  previous boot's records (Source HardwareErrorSourceBootRecord).
}
unit Io.GenericErrorSources;

{$mode objfpc}
{$pointermath on}

interface

{ After the ACPI tables, the namespace and the hardware errors thread. }
procedure StartGenericErrorSources;
procedure ReadBootErrorRegion;
function GenericErrorSourceCount: LongWord;
function ConnectedGenericErrorSourceCount: LongWord;
function HestWasFound: Boolean;
function BertWasFound: Boolean;
{ The firmware handles PCIe errors first (an AER entry in the HEST with
  FIRMWARE_FIRST): native AER stays off. }
function FirmwareHandlesPciErrors: Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Runtime.Memory,
  Memory.DeviceMapping,
  Memory.KernelHeap,
  Memory.PhysicalPages,
  Firmware.Acpi,
  Firmware.AcpiDeviceIds,
  Firmware.AmlNamespace,
  Firmware.ApeiTables,
  Firmware.CperRecords,
  Kernel.Clock,
  Kernel.Panic,
  {$ifdef CPUX86_64}
  Kernel.Arch.TrapFrame,
  Kernel.Arch.Exceptions,
  {$endif}
  Debug.Output,
  Io.AcpiEvents,
  Io.ApeiRegisters,
  Io.HardwareErrorRecords,
  Io.HardwareErrorService,
  Io.HardwareErrorText;

const
  NanosecondsPerMillisecond = QWord(1000000);
  FallbackPollMilliseconds = 1000;
  { A block bigger than this is not read whole (Linux caps at 64 KB). }
  MaximumBlockLength = 65536;

type
  TGenericSource = record
    Info: TGenericSourceInfo;
    StatusRegister: Pointer;
    AcknowledgeRegister: Pointer;
    BlockPhysical: QWord;
    Block: PByte;
    BlockLength: LongWord;
    { Read when told (SCI, GPIO) or polled. }
    Notified: Boolean;
    Polled: Boolean;
    NextPoll: QWord;
    NmiPending: PtrUInt;
  end;
  PGenericSource = ^TGenericSource;

var
  Hest: THestSummary;
  Sources: array[0..MaximumGenericSources - 1] of TGenericSource;
  SourceCount: LongWord;
  ConnectedCount: LongWord;
  HestFound: Boolean;
  BertFound: Boolean;
  SciNotified: PtrUInt;
  {$ifdef CPUX86_64}
  NmiSourceCount: LongWord;
  {$endif}
  { The copy a block is read into (the thread's; the NMI path decodes in
    place). }
  BlockCopy: PByte;
  PanicEntry: TAbiHardwareErrorRecord;

function GenericErrorSourceCount: LongWord;
begin
  Result := SourceCount;
end;

function ConnectedGenericErrorSourceCount: LongWord;
begin
  Result := ConnectedCount;
end;

function HestWasFound: Boolean;
begin
  Result := HestFound;
end;

function BertWasFound: Boolean;
begin
  Result := BertFound;
end;

function FirmwareHandlesPciErrors: Boolean;
begin
  Result := HestFound and Hest.AerFirmwareFirst;
end;

{ Where the source's block is now, mapped (the address may change). }
function LocateBlock(var Source: TGenericSource): Boolean;
var
  Physical: QWord;
begin
  Result := False;
  if not ReadApeiRegister(Source.Info.ErrorStatusAddress, Source.StatusRegister, Physical) or (Physical = 0) then
    Exit;
  if (Source.Block <> nil) and (Physical = Source.BlockPhysical) then
    Exit(True);
  { Not from an NMI: mapping takes locks. }
  if Source.Block <> nil then
    UnmapDeviceMemory(Source.Block, Source.BlockLength);
  Source.BlockLength := Source.Info.ErrorBlockLength;
  if (Source.BlockLength < GenericStatusHeaderSize) or (Source.BlockLength > MaximumBlockLength) then
    Source.BlockLength := MaximumBlockLength;
  Source.Block := MapDeviceMemory(Physical, Source.BlockLength);
  Source.BlockPhysical := Physical;
  Result := Source.Block <> nil;
end;

procedure Acknowledge(var Source: TGenericSource);
var
  Value: QWord;
begin
  { Block Status 0: the OS has taken it. }
  PLongWord(Source.Block)^ := 0;
  if not Source.Info.Version2 or (Source.AcknowledgeRegister = nil) and
     (Source.Info.ReadAcknowledge.SpaceId = AddressSpaceMemory) then
    Exit;
  if ReadApeiRegister(Source.Info.ReadAcknowledge, Source.AcknowledgeRegister, Value) then
  begin
    Value := (Value and Source.Info.ReadAcknowledgePreserve) or Source.Info.ReadAcknowledgeWrite;
    WriteApeiRegister(Source.Info.ReadAcknowledge, Source.AcknowledgeRegister, Value);
  end;
end;

procedure NameSource(var Entry: TAbiHardwareErrorRecord; constref Source: TGenericSource);
begin
  BeginDetail(Entry, 'Firmware source');
  AppendDetail(Entry, 'GHES ');
  AppendDetailDecimal(Entry, Source.Info.SourceId);
  AppendDetail(Entry, ' (');
  AppendDetail(Entry, NotifyTypeName(Source.Info.NotifyType));
  AppendDetail(Entry, ')');
  EndDetail(Entry);
end;

{ Linux's ghes_do_proc for memory: memory_failure on uncorrected
  errors with an address. }
procedure RetireIfMemory(constref Entry: TAbiHardwareErrorRecord);
begin
  if (Entry.Component = HardwareErrorComponentMemory) and ((Entry.Flags and HardwareErrorFlagAddressValid) <> 0) and
     (Entry.Severity >= HardwareErrorSeverityRecoverable) then
    if RetirePhysicalPage(Entry.PhysicalAddress) in [PageRetiredNow, PageRetiredWhenFreed] then
    begin
      DebugBeginMessage;
      DebugWriteTag('hardware');
      DebugWrite('page 0x');
      DebugWriteHex(Entry.PhysicalAddress and not QWord($FFF), 1);
      DebugWriteLine(' taken out of use (memory error reported by the firmware)');
      DebugEndMessage;
    end;
end;

{ Prints a fatal block and panics (no heap, no lock). }
procedure PanicForBlock(Block: PByte; Length: LongWord; SourceId: Word); noreturn;
var
  Cursor: TGenericStatusCursor;
  Section: TCperSection;
  First: Boolean;
begin
  BeginKernelPanic(PanicHardwareError, 'fatal hardware error (reported by the firmware)');
  DebugWrite('  generic hardware error source ');
  DebugWriteDecimal(SourceId);
  DebugWriteLine('');
  First := True;
  if StartGenericStatusBlock(Block, Length, Cursor) then
    while NextGenericStatusSection(Cursor, Section) do
    begin
      DecodeCperSection(Section, HardwareErrorSourceFirmware, PanicEntry);
      PanicEntry.Flags := PanicEntry.Flags or HardwareErrorFlagPanicked;
      DebugWrite('  ');
      DebugWrite(@PanicEntry.Location[0]);
      DebugWrite(': ');
      DebugWriteLine(@PanicEntry.Summary[0]);
      DebugWrite(@PanicEntry.Details[0]);
      if First and (PanicEntry.Severity = HardwareErrorSeverityFatal) then
      begin
        if KeepFatalRecord(PanicEntry) then
          DebugWriteLine('  (kept in the firmware''s error record store for the next boot)');
        First := False;
      end;
    end;
  FinishKernelPanic;
end;

procedure ReadSource(var Source: TGenericSource);
var
  Cursor: TGenericStatusCursor;
  Section: TCperSection;
  Entry: TAbiHardwareErrorRecord;
  Length: LongWord;
begin
  if not LocateBlock(Source) then
    Exit;
  if PLongWord(Source.Block)^ = 0 then
    Exit;
  Length := GenericStatusBlockLength(Source.Block);
  if Length > Source.BlockLength then
    Length := Source.BlockLength;
  if GenericStatusBlockSeverity(Source.Block) = CperSeverityFatal then
    PanicForBlock(Source.Block, Length, Source.Info.SourceId);
  if BlockCopy = nil then
    Exit;
  CopyMemory(BlockCopy, Source.Block, Length);
  Acknowledge(Source);
  if not StartGenericStatusBlock(BlockCopy, Length, Cursor) then
    Exit;
  while NextGenericStatusSection(Cursor, Section) do
  begin
    DecodeCperSection(Section, HardwareErrorSourceFirmware, Entry);
    NameSource(Entry, Source);
    if Entry.Location[0] = #0 then
    begin
      AddLocation(Entry, 'firmware source ');
      AddLocationDecimal(Entry, Source.Info.SourceId);
    end;
    SubmitHardwareErrorRecord(Entry);
    RetireIfMemory(Entry);
  end;
end;

{ The thread's round: notified sources, NMI leftovers, polls. }
function PollSources(Now: QWord): QWord;
var
  Index: LongWord;
  Source: PGenericSource;
  Notified: Boolean;
  Interval: QWord;
begin
  Result := 0;
  Notified := AtomicCompareExchange(SciNotified, 0, 1) = 1;
  for Index := 1 to SourceCount do
  begin
    Source := @Sources[Index - 1];
    if (Notified and Source^.Notified) or (AtomicCompareExchange(Source^.NmiPending, 0, 1) = 1) or
       (Source^.Polled and (Now >= Source^.NextPoll)) then
      ReadSource(Source^);
    if Source^.Polled then
    begin
      if Now >= Source^.NextPoll then
      begin
        Interval := Source^.Info.PollIntervalMilliseconds;
        if (Interval < FallbackPollMilliseconds) or (Source^.Info.NotifyType <> NotifyPolled) then
          Interval := FallbackPollMilliseconds;
        Source^.NextPoll := Now + Interval * NanosecondsPerMillisecond;
      end;
      if (Result = 0) or (Source^.NextPoll < Result) then
        Result := Source^.NextPoll;
    end;
  end;
end;

{ PNP0C33, the hardware error device: its Notify says an SCI or GPIO
  source has something (Linux's ghes_notify_hed). }
function HandleNotify(Node: Pointer; Value: QWord): Boolean;
begin
  Result := False;
  if (Node = nil) or not DeviceHasId(PAmlNode(Node), 'PNP0C33') then
    Exit;
  AtomicStore(SciNotified, 1);
  WakeHardwareErrorService;
  Result := True;
end;

{$ifdef CPUX86_64}
{ NMI context: the blocks were mapped at start; only their status is
  looked at. }
function HandleNonMaskableInterrupt(Frame: PTrapFrame): Boolean;
var
  Index: LongWord;
  Source: PGenericSource;
  Physical: QWord;
  Length: LongWord;
begin
  Result := False;
  for Index := 1 to SourceCount do
  begin
    Source := @Sources[Index - 1];
    if (Source^.Info.NotifyType <> NotifyNmi) or (Source^.Block = nil) then
      Continue;
    if not ReadApeiRegister(Source^.Info.ErrorStatusAddress, Source^.StatusRegister, Physical) or
       (Physical <> Source^.BlockPhysical) then
      Continue;
    if PLongWord(Source^.Block)^ = 0 then
      Continue;
    Result := True;
    if GenericStatusBlockSeverity(Source^.Block) = CperSeverityFatal then
    begin
      Length := GenericStatusBlockLength(Source^.Block);
      if Length > Source^.BlockLength then
        Length := Source^.BlockLength;
      PanicForBlock(Source^.Block, Length, Source^.Info.SourceId);
    end;
    AtomicStore(Source^.NmiPending, 1);
  end;
end;
{$endif}

procedure WriteSourcesLine;
var
  Index: LongWord;
begin
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite('firmware error sources: ');
  DebugWriteDecimal(SourceCount);
  DebugWrite(' generic');
  for Index := 1 to SourceCount do
  begin
    if Index = 1 then
      DebugWrite(' (')
    else
      DebugWrite(', ');
    DebugWriteDecimal(Sources[Index - 1].Info.SourceId);
    DebugWrite(' ');
    DebugWrite(NotifyTypeName(Sources[Index - 1].Info.NotifyType));
    if Sources[Index - 1].Info.Version2 then
      DebugWrite(' v2');
  end;
  if SourceCount > 0 then
    DebugWrite(')');
  if Hest.AerFirmwareFirst then
    DebugWrite('; PCIe errors handled by the firmware first');
  if Hest.MachineCheckFirmwareFirst then
    DebugWrite('; machine checks handled by the firmware first');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ContributeSummary(var Summary: TAbiHardwareErrorSummary);
begin
  Summary.FirmwareSources := SourceCount;
  Summary.FirmwareSourcesActive := ConnectedCount;
  if HestFound then
    Summary.FirmwareTables := Summary.FirmwareTables or FirmwareErrorTableHest;
  if BertFound then
    Summary.FirmwareTables := Summary.FirmwareTables or FirmwareErrorTableBert;
end;

procedure StartGenericErrorSources;
var
  Table: PAcpiTableHeader;
  Index: LongWord;
  Source: PGenericSource;
  NeedsNotify: Boolean;
begin
  RegisterSummaryContributor(@ContributeSummary);
  Table := FindAcpiTable('HEST', 0);
  if Table = nil then
    Exit;
  if not ParseHest(PByte(Table), Table^.Length, Hest) then
    Exit;
  HestFound := True;
  BlockCopy := AllocateKernelMemory(MaximumBlockLength);
  NeedsNotify := False;
  SourceCount := 0;
  for Index := 1 to Hest.GenericCount do
  begin
    if not Hest.Generic[Index - 1].Enabled then
      Continue;
    Source := @Sources[SourceCount];
    ZeroMemory(Source, SizeOf(TGenericSource));
    Source^.Info := Hest.Generic[Index - 1];
    Source^.StatusRegister := MapApeiAddress(Source^.Info.ErrorStatusAddress);
    if Source^.Info.Version2 then
      Source^.AcknowledgeRegister := MapApeiAddress(Source^.Info.ReadAcknowledge);
    if (Source^.StatusRegister = nil) and (Source^.Info.ErrorStatusAddress.SpaceId = AddressSpaceMemory) then
      Continue;
    case Source^.Info.NotifyType of
      NotifyPolled:
        begin
          Source^.Polled := True;
          Inc(ConnectedCount);
        end;
      NotifySci, NotifyGpio:
        begin
          Source^.Notified := True;
          { Also polled, for firmware whose Notify never comes. }
          Source^.Polled := True;
          NeedsNotify := True;
          Inc(ConnectedCount);
        end;
      NotifyNmi:
        begin
          {$ifdef CPUX86_64}
          LocateBlock(Source^);
          Inc(NmiSourceCount);
          Inc(ConnectedCount);
          {$endif}
          Source^.Polled := True;
        end;
    else
      Source^.Polled := True;
    end;
    Inc(SourceCount);
  end;
  if NeedsNotify then
    RegisterNotifyHandler(@HandleNotify);
  {$ifdef CPUX86_64}
  if NmiSourceCount > 0 then
    AddNonMaskableInterruptHandler(@HandleNonMaskableInterrupt);
  {$endif}
  if SourceCount > 0 then
    RegisterHardwareErrorPoller(@PollSources);
  WriteSourcesLine;
end;

{ --- BERT --- }

procedure ReadBootErrorRegion;
var
  Table: PAcpiTableHeader;
  Address: QWord;
  RegionLength: LongWord;
  Region: PByte;
  Offset: LongWord;
  BlockLength: LongWord;
  Cursor: TGenericStatusCursor;
  Section: TCperSection;
  Entry: TAbiHardwareErrorRecord;
  Count: LongWord;
begin
  Table := FindAcpiTable('BERT', 0);
  if Table = nil then
    Exit;
  if not ParseBert(PByte(Table), Table^.Length, Address, RegionLength) then
    Exit;
  BertFound := True;
  if RegionLength > MaximumBlockLength then
    RegionLength := MaximumBlockLength;
  Region := MapDeviceMemory(Address, RegionLength);
  if Region = nil then
    Exit;
  Count := 0;
  Offset := 0;
  while Offset + GenericStatusHeaderSize <= RegionLength do
  begin
    if PLongWord(Region + Offset)^ = 0 then
      Break;
    BlockLength := GenericStatusBlockLength(Region + Offset);
    if (BlockLength < GenericStatusHeaderSize) or (BlockLength > RegionLength - Offset) then
      Break;
    if StartGenericStatusBlock(Region + Offset, BlockLength, Cursor) then
      while NextGenericStatusSection(Cursor, Section) do
      begin
        DecodeCperSection(Section, HardwareErrorSourceBootRecord, Entry);
        if Entry.Location[0] = #0 then
          AddLocation(Entry, 'previous boot');
        AddDetail(Entry, 'Reported by', 'the firmware''s boot error region (BERT)');
        SubmitHardwareErrorRecord(Entry);
        Inc(Count);
      end;
    Offset := Offset + BlockLength;
  end;
  UnmapDeviceMemory(Region, RegionLength);
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite('boot error region: ');
  DebugWriteDecimal(Count);
  DebugWriteLine(' records from the previous boot');
  DebugEndMessage;
end;

end.
