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
  Host test of the hardware error decoding (docs/architecture/
  hardware-errors.md):

  - machine checks: Linux's severity rules for Intel (corrected, UCNA,
    SRAR in a program and in a user copy, SRAO, context corrupt,
    overflow) and AMD (deferred, uncorrected with and without SUCCOR,
    processor context corrupt), SMCA bank types from MCA_IPID, the
    decoded record (location, summary, address with MISC's lowest
    valid bit), the known bogus errors;
  - corrected error storms (five in the history begin one, thirty quiet
    polls end it);
  - the log rate limit and the device warning window;
  - CPER: a generic error status block with memory and PCIe sections,
    a CPER record built by the kernel read back, the BCD time stamp;
  - APEI tables: HEST with GHES (v1 and v2) and AER firmware-first
    entries, BERT, ERST;
  - PCIe AER status words and DPC reasons.

  Exits 0 when every check passed.
}
program HardwareErrorTest;

{$mode objfpc}
{$pointermath on}

uses
  SysUtils,
  Abi.SystemCalls,
  Io.HardwareErrorText,
  Io.HardwareErrorRates,
  Io.PciErrorDecode,
  Firmware.CperRecords,
  Firmware.ApeiTables,
  Kernel.Arch.MachineCheckDecode,
  Kernel.Arch.MachineCheckStorms;

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  { The status bits as variables: or-ing them as constants overflows
    Free Pascal's signed 64-bit constant arithmetic. }
  StatusValid, StatusOverflow, StatusUncorrected, StatusEnabled, StatusMiscValid, StatusAddressValid, StatusContextCorrupt, StatusSignaled, StatusActionRequired, StatusSyndromeValid, StatusDeferred, StatusPoison: QWord;

procedure LoadStatusBits;
begin
  StatusValid := Kernel.Arch.MachineCheckDecode.StatusValid;
  StatusOverflow := Kernel.Arch.MachineCheckDecode.StatusOverflow;
  StatusUncorrected := Kernel.Arch.MachineCheckDecode.StatusUncorrected;
  StatusEnabled := Kernel.Arch.MachineCheckDecode.StatusEnabled;
  StatusMiscValid := Kernel.Arch.MachineCheckDecode.StatusMiscValid;
  StatusAddressValid := Kernel.Arch.MachineCheckDecode.StatusAddressValid;
  StatusContextCorrupt := Kernel.Arch.MachineCheckDecode.StatusContextCorrupt;
  StatusSignaled := Kernel.Arch.MachineCheckDecode.StatusSignaled;
  StatusActionRequired := Kernel.Arch.MachineCheckDecode.StatusActionRequired;
  StatusSyndromeValid := Kernel.Arch.MachineCheckDecode.StatusSyndromeValid;
  StatusDeferred := Kernel.Arch.MachineCheckDecode.StatusDeferred;
  StatusPoison := Kernel.Arch.MachineCheckDecode.StatusPoison;
end;

procedure Check(Condition: Boolean; const Name: string);
begin
  Inc(Checks);
  if Condition then
    WriteLn('ok    ', Name)
  else
  begin
    WriteLn('FAIL  ', Name);
    Inc(Failures);
  end;
end;

function Has(const Text: array of Char; const Part: string): Boolean;
begin
  Result := Pos(Part, string(PChar(@Text[0]))) > 0;
end;

{ --- Machine checks --- }

function IntelEvent(Status, GlobalStatus: QWord; Context: TMachineCheckContext): TMachineCheckEvent;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Status := Status;
  Result.GlobalStatus := GlobalStatus;
  Result.Vendor := MachineCheckVendorIntel;
  Result.Family := 6;
  Result.Model := $9A;
  Result.Bank := 7;
  Result.FromException := (Status and StatusUncorrected) <> 0;
  Result.SoftwareRecovery := True;
  Result.Context := Context;
  { The exception sees MCG_STATUS.MCIP set. }
  if Result.FromException then
    Result.GlobalStatus := Result.GlobalStatus or GlobalInProgress;
end;

function AmdEvent(Status: QWord; InstanceId: QWord; Context: TMachineCheckContext): TMachineCheckEvent;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Status := Status;
  Result.Vendor := MachineCheckVendorAmd;
  Result.Family := $19;
  Result.Model := $74;
  Result.Bank := 15;
  Result.InstanceId := InstanceId;
  Result.Scalable := True;
  Result.RecoverySupport := True;
  Result.OverflowRecovery := True;
  Result.FromException := (Status and StatusUncorrected) <> 0;
  Result.Context := Context;
end;

procedure TestIntelGrades;
var
  Event: TMachineCheckEvent;
  Message: PChar;
  Severity: TMachineCheckSeverity;
  Entry: TAbiHardwareErrorRecord;
begin
  { A corrected memory read error with an address, physical in MISC,
    lowest valid bit 12. }
  Event := IntelEvent(StatusValid or StatusEnabled or StatusAddressValid or StatusMiscValid or $009F, 0,
    ContextKernel);
  Event.FromException := False;
  Event.Address := $12345678;
  Event.Misc := (AddressModePhysical shl 6) or 12;
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityKeep, 'Intel: a corrected error is kept (logged)');
  DecodeMachineCheck(Event, Entry);
  Check(Entry.Severity = HardwareErrorSeverityCorrected, 'Intel: its record is corrected');
  Check(Entry.Component = HardwareErrorComponentMemory, 'Intel: a memory controller error is a memory error');
  Check(((Entry.Flags and HardwareErrorFlagAddressValid) <> 0) and (Entry.PhysicalAddress = $12345000),
    'Intel: the address is masked below MISC''s lowest valid bit');
  Check(Has(Entry.Location, 'bank 7'), 'Intel: the location names the bank');
  Check(Has(Entry.Summary, 'memory'), 'Intel: the summary says memory');

  { UCNA: uncorrected, no action (not signaled). }
  Event := IntelEvent(StatusValid or StatusUncorrected or StatusEnabled or StatusAddressValid or StatusMiscValid or
    $009F, 0, ContextKernel);
  Event.FromException := False;
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityDeferred, 'Intel: UCNA is deferred (not signaled)');

  { SRAR: a data load in a program, EIPV without RIPV. }
  Event := IntelEvent(StatusValid or StatusUncorrected or StatusEnabled or StatusAddressValid or StatusMiscValid or
    StatusSignaled or StatusActionRequired or ErrorCodeDataRead, GlobalErrorIpValid, ContextUser);
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityActionRequired, 'Intel: SRAR data load in a program is action required');
  Check(RecordSeverityOf(Severity) = HardwareErrorSeverityRecoverable, 'Intel: and recoverable (the program ends)');

  { The same in a user copy of the kernel: there the restart IP is valid
    too (the copy's fixup continues), or it panics as Linux's rule does. }
  Event.Context := ContextKernelRecoverable;
  Event.GlobalStatus := GlobalInProgress or GlobalErrorIpValid or GlobalRestartIpValid;
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityActionRequired, 'Intel: SRAR data load in a user copy is action required');

  { The same in other kernel code: panic. }
  Event.Context := ContextKernel;
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityPanic, 'Intel: SRAR data load in the kernel panics');

  { SRAO: a patrol scrub error, signaled, no action required. }
  Event := IntelEvent(StatusValid or StatusUncorrected or StatusEnabled or StatusAddressValid or StatusMiscValid or
    StatusSignaled or ErrorCodeScrub, GlobalRestartIpValid, ContextKernel);
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityActionOptional, 'Intel: SRAO scrub error is action optional');

  { Processor context corrupt. }
  Event := IntelEvent(StatusValid or StatusUncorrected or StatusEnabled or StatusContextCorrupt or StatusSignaled or
    $0150, GlobalRestartIpValid, ContextUser);
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityPanic, 'Intel: processor context corrupt panics');
  DecodeMachineCheck(Event, Entry);
  Check(Entry.Severity = HardwareErrorSeverityFatal, 'Intel: and its record is fatal');

  { Overflow with an uncorrected signaled error: lost events. }
  Event := IntelEvent(StatusValid or StatusOverflow or StatusUncorrected or StatusEnabled or StatusSignaled or
    StatusActionRequired or StatusAddressValid or StatusMiscValid or ErrorCodeDataRead, GlobalErrorIpValid,
    ContextUser);
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityPanic, 'Intel: action required with lost events panics');
end;

procedure TestAmdGrades;
var
  Event: TMachineCheckEvent;
  Message: PChar;
  Severity: TMachineCheckSeverity;
  Entry: TAbiHardwareErrorRecord;
  UmcInstance: QWord;
begin
  UmcInstance := (QWord($96) shl 32) or (QWord(0) shl 48) or $350F00;
  Check(SmcaBankTypeOf(UmcInstance) = SmcaMemoryController, 'SMCA: HWID 96h type 0 is the memory controller');
  Check(SmcaBankTypeOf(QWord($B0) shl 32) = SmcaLoadStore, 'SMCA: HWID B0h type 0 is load-store');
  Check(StrComp(SmcaBankShortName(SmcaMemoryController), 'umc') = 0, 'SMCA: the UMC''s short name');
  Check(SmcaBankTypeOf(QWord($ABC) shl 32) = SmcaUnknown, 'SMCA: an unknown identity is unknown');

  { A deferred DRAM ECC error in the UMC. }
  Event := AmdEvent(StatusValid or StatusDeferred or StatusAddressValid or StatusSyndromeValid, UmcInstance,
    ContextKernel);
  Event.FromException := False;
  Event.Address := $76543210;
  Severity := GradeMachineCheck(Event, Message);
  Check(Severity = SeverityDeferred, 'AMD: a deferred error is deferred');
  DecodeMachineCheck(Event, Entry);
  Check((Entry.Flags and HardwareErrorFlagDeferred) <> 0, 'AMD: its record says deferred');
  Check(Entry.Component = HardwareErrorComponentMemory, 'AMD: the UMC''s error is a memory error');
  Check(Has(Entry.Location, 'umc') or Has(Entry.Summary, 'memory'), 'AMD: the record names the UMC');

  { A corrected error. }
  Event := AmdEvent(StatusValid or StatusEnabled, UmcInstance, ContextKernel);
  Event.FromException := False;
  Check(GradeMachineCheck(Event, Message) = SeverityKeep, 'AMD: a corrected error is kept');

  { Uncorrected, processor context corrupt: panic. }
  Event := AmdEvent(StatusValid or StatusUncorrected or StatusEnabled or StatusContextCorrupt, QWord($B0) shl 32,
    ContextUser);
  Check(GradeMachineCheck(Event, Message) = SeverityPanic, 'AMD: processor context corrupt panics');

  { Uncorrected in a program, not corrupt, with SUCCOR: the program ends. }
  Event := AmdEvent(StatusValid or StatusUncorrected or StatusEnabled or StatusAddressValid or StatusPoison,
    QWord($B0) shl 32, ContextUser);
  Severity := GradeMachineCheck(Event, Message);
  Check((Severity >= SeverityUncorrected) and (Severity < SeverityPanic),
    'AMD: an uncorrected error in a program with SUCCOR is recoverable');

  { The same without SUCCOR: panic. }
  Event.RecoverySupport := False;
  Check(GradeMachineCheck(Event, Message) = SeverityPanic, 'AMD: without SUCCOR it panics');

  { The same in the kernel: panic. }
  Event.RecoverySupport := True;
  Event.Context := ContextKernel;
  Check(GradeMachineCheck(Event, Message) = SeverityPanic, 'AMD: uncorrected in the kernel panics');
end;

procedure TestStorms;
var
  Storm: TStormHistory;
  Index: Integer;
  Began, Ended: Boolean;
  Now: QWord;
begin
  FillChar(Storm, SizeOf(Storm), 0);
  Began := False;
  Now := 100 * NanosecondsPerSecond;
  for Index := 1 to 5 do
  begin
    Now := Now + NanosecondsPerSecond div 2;
    if TrackStorm(Storm, Now, True) = StormBegan then
      Began := True;
  end;
  Check(Began and Storm.InStorm, 'storm: five corrected errors within the history begin a storm');
  Ended := False;
  for Index := 1 to 29 do
    if TrackStorm(Storm, Now + QWord(Index) * NanosecondsPerSecond, False) = StormEnded then
      Ended := True;
  Check(not Ended, 'storm: 29 quiet polls do not end it');
  Check(TrackStorm(Storm, Now + 30 * NanosecondsPerSecond, False) = StormEnded, 'storm: the 30th quiet poll ends it');

  FillChar(Storm, SizeOf(Storm), 0);
  Began := False;
  Now := 0;
  for Index := 1 to 5 do
  begin
    Now := Now + 120 * NanosecondsPerSecond;
    if TrackStorm(Storm, Now, True) = StormBegan then
      Began := True;
  end;
  Check(not Began, 'storm: five errors two minutes apart are no storm');
end;

procedure TestRates;
var
  Limiter: TLogRateLimiter;
  Window: TWarningWindow;
  Index: Integer;
  Passed: Integer;
  LeftOut: LongWord;
  Second: QWord;
begin
  Second := 1000000000;
  ClearLogRateLimiter(Limiter);
  Passed := 0;
  for Index := 1 to 25 do
    if PassLogRate(Limiter, 42, 10 * Second + QWord(Index), LeftOut) then
      Inc(Passed);
  Check(Passed = 10, 'rate: ten lines of a kind in five seconds');
  Check(PassLogRate(Limiter, 7, 10 * Second, LeftOut), 'rate: another kind is counted apart');
  Check(PassLogRate(Limiter, 42, 16 * Second, LeftOut) and (LeftOut = 15),
    'rate: the next window''s line says fifteen were left out');

  ClearWarningWindow(Window);
  for Index := 1 to 9 do
    NoteCorrectedError(Window, QWord(Index) * 60 * Second);
  Check(not WarningRatePassed(Window, 10 * 60 * Second), 'warning: nine corrected errors in an hour are not');
  NoteCorrectedError(Window, 10 * 60 * Second);
  Check(WarningRatePassed(Window, 10 * 60 * Second), 'warning: ten in an hour are');
  Check(not WarningRatePassed(Window, 2 * 3600 * Second), 'warning: and an hour later no longer');
end;

{ --- CPER --- }

procedure PutWord(Data: PByte; Offset: Integer; Value: Word);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
end;

procedure PutLong(Data: PByte; Offset: Integer; Value: LongWord);
begin
  PutWord(Data, Offset, Word(Value));
  PutWord(Data, Offset + 2, Word(Value shr 16));
end;

procedure PutQuad(Data: PByte; Offset: Integer; Value: QWord);
begin
  PutLong(Data, Offset, LongWord(Value));
  PutLong(Data, Offset + 4, LongWord(Value shr 32));
end;

procedure TestCper;
var
  Block: array[0..1023] of Byte;
  Cursor: TGenericStatusCursor;
  Section: TCperSection;
  Entry, Back: TAbiHardwareErrorRecord;
  Offset: Integer;
  Count: Integer;
  RecordBuffer: array[0..4095] of Byte;
  Length: LongWord;
  RecordCursor: TCperRecordCursor;
  Memory, Pcie: PByte;
begin
  FillChar(Block, SizeOf(Block), 0);
  { Header: uncorrectable status with 2 entries; data length later. }
  PutLong(@Block[0], 0, GenericStatusUncorrectable or (2 shl GenericStatusEntryCountShift));
  PutLong(@Block[0], 16, CperSeverityRecoverable);
  Offset := GenericStatusHeaderSize;
  { Entry 1: platform memory, revision 3 (with time), FRU text. }
  Move(SectionPlatformMemory, Block[Offset], 16);
  PutLong(@Block[0], Offset + 16, CperSeverityRecoverable);
  PutWord(@Block[0], Offset + 20, $0300);
  Block[Offset + 22] := 2 or 4;
  PutLong(@Block[0], Offset + 24, 80);
  Move(PChar('DIMM_A1')^, Block[Offset + 44], 7);
  { 2026-12-23 10:20:30 in BCD. }
  PutQuad(@Block[0], Offset + 72, QWord($30) or (QWord($20) shl 8) or (QWord($10) shl 16) or (QWord($23) shl 32) or
    (QWord($12) shl 40) or (QWord($26) shl 48) or (QWord($20) shl 56));
  Memory := @Block[Offset + GenericDataEntrySizeWithTime];
  { Validation: status, address, node, bank, row, column, type. }
  PutQuad(Memory, 0, $1 or $2 or $8 or $40 or $100 or $200 or $4000);
  PutQuad(Memory, 16, $1F2E3D4C000);
  PutWord(Memory, 32, 1);
  PutWord(Memory, 38, 3);
  PutWord(Memory, 42, 1234);
  PutWord(Memory, 44, 56);
  Memory[72] := 3;
  Offset := Offset + GenericDataEntrySizeWithTime + 80;
  { Entry 2: PCIe, revision 2 (no time). }
  Move(SectionPciExpress, Block[Offset], 16);
  PutLong(@Block[0], Offset + 16, CperSeverityCorrected);
  PutWord(@Block[0], Offset + 20, $0201);
  PutLong(@Block[0], Offset + 24, 208);
  Pcie := @Block[Offset + GenericDataEntrySize];
  PutQuad(Pcie, 0, $1 or $8 or $80);
  PutLong(Pcie, 8, 4);
  PutWord(Pcie, 24, $8086);
  PutWord(Pcie, 26, $A0BC);
  Pcie[31] := 2;
  Pcie[32] := 3;
  PutWord(Pcie, 33, 0);
  Pcie[35] := 4;
  { AER: correctable bad TLP. }
  PutLong(Pcie, 112 + AerCorrectableStatus, $40);
  Offset := Offset + GenericDataEntrySize + 208;
  PutLong(@Block[0], 12, Offset - GenericStatusHeaderSize);

  Check(GenericStatusBlockLength(@Block[0]) = LongWord(Offset), 'CPER: the block''s length');
  Check(StartGenericStatusBlock(@Block[0], SizeOf(Block), Cursor), 'CPER: a block with an error');
  Count := 0;
  while NextGenericStatusSection(Cursor, Section) do
  begin
    Inc(Count);
    DecodeCperSection(Section, HardwareErrorSourceFirmware, Entry);
    if Count = 1 then
    begin
      Check(Entry.Component = HardwareErrorComponentMemory, 'CPER: the memory section is a memory error');
      Check(Entry.Severity = HardwareErrorSeverityRecoverable, 'CPER: recoverable');
      Check(((Entry.Flags and HardwareErrorFlagAddressValid) <> 0) and (Entry.PhysicalAddress = $1F2E3D4C000),
        'CPER: its physical address');
      Check(Has(Entry.Summary, 'multi-bit ECC'), 'CPER: its type (multi-bit ECC)');
      Check(Has(Entry.Details, 'Row: 1234') and Has(Entry.Details, 'Column: 56'), 'CPER: its row and column');
      Check(Has(Entry.Location, 'DIMM_A1'), 'CPER: the FRU text is the location');
      Check(Entry.WallSeconds = 1798021230, 'CPER: the BCD time stamp');
    end
    else
    begin
      Check(Entry.Component = HardwareErrorComponentPciDevice, 'CPER: the PCIe section is a PCI device''s');
      Check(((Entry.Flags and HardwareErrorFlagPciValid) <> 0) and (Entry.PciBus = 4) and (Entry.PciDevice = 3) and
        (Entry.PciFunction = 2), 'CPER: its function 0000:04:03.2');
      Check(Has(Entry.Details, 'root port'), 'CPER: its port type');
      Check(Has(Entry.Details, 'bad TLP'), 'CPER: its AER correctable status decoded');
    end;
  end;
  Check(Count = 2, 'CPER: two sections');
  PutLong(@Block[0], 0, 0);
  Check(not StartGenericStatusBlock(@Block[0], SizeOf(Block), Cursor), 'CPER: a cleared block holds nothing');

  { The kernel's own record, through a CPER record and back. }
  StartHardwareErrorRecord(Entry, HardwareErrorSourceMachineCheck, HardwareErrorSeverityFatal,
    HardwareErrorComponentProcessor);
  AddLocation(Entry, 'processor 3, bank 5');
  AddSummary(Entry, 'test machine check');
  Entry.WallSeconds := 1798021230;
  Length := BuildKernelCperRecord(Entry, $1234, @RecordBuffer[0], SizeOf(RecordBuffer));
  Check(Length = CperRecordHeaderSize + CperSectionDescriptorSize + SizeOf(TAbiHardwareErrorRecord),
    'CPER: the kernel''s record''s length');
  Check(CperRecordIdentifier(@RecordBuffer[0]) = $1234, 'CPER: its record id');
  Check(StartCperRecord(@RecordBuffer[0], Length, RecordCursor), 'CPER: it reads as a CPER record');
  Check(NextCperRecordSection(RecordCursor, Section) and GuidsEqual(Section.SectionType, KernelRecordSection),
    'CPER: with the kernel''s section');
  DecodeCperSection(Section, HardwareErrorSourceStoredRecord, Back);
  Check((Back.Source = HardwareErrorSourceStoredRecord) and ((Back.Flags and HardwareErrorFlagPreviousBoot) <> 0),
    'CPER: read back as the previous boot''s stored record');
  Check(Has(Back.Location, 'processor 3, bank 5') and Has(Back.Summary, 'test machine check') and
    (Back.Severity = HardwareErrorSeverityFatal) and (Back.WallSeconds = 1798021230), 'CPER: with what was written');
  RecordBuffer[0] := Ord('X');
  Check(not StartCperRecord(@RecordBuffer[0], Length, RecordCursor), 'CPER: no signature, no record');
end;

{ --- APEI tables --- }

procedure TestApeiTables;
var
  Table: array[0..511] of Byte;
  Summary: THestSummary;
  Offset: Integer;
  Address: QWord;
  RegionLength: LongWord;
  Actions: TApeiActionTable;
begin
  FillChar(Table, SizeOf(Table), 0);
  Move(PChar('HEST')^, Table[0], 4);
  PutLong(@Table[0], 36, 3);
  Offset := 40;
  { GHES v1, polled every 5000 ms. }
  PutWord(@Table[0], Offset, HestGenericError);
  PutWord(@Table[0], Offset + 2, 7);
  Table[Offset + 7] := 1;
  PutLong(@Table[0], Offset + 16, 256);
  Table[Offset + 20] := AddressSpaceMemory;
  Table[Offset + 21] := 64;
  Table[Offset + 23] := 4;
  PutQuad(@Table[0], Offset + 24, $7FFF0000);
  Table[Offset + 32] := NotifyPolled;
  PutLong(@Table[0], Offset + 36, 5000);
  PutLong(@Table[0], Offset + 60, 4096);
  Offset := Offset + 64;
  { GHES v2, SCI, with its read acknowledge register. }
  PutWord(@Table[0], Offset, HestGenericErrorVersion2);
  PutWord(@Table[0], Offset + 2, 8);
  Table[Offset + 7] := 1;
  Table[Offset + 32] := NotifySci;
  PutLong(@Table[0], Offset + 60, 4096);
  Table[Offset + 64] := AddressSpaceMemory;
  PutQuad(@Table[0], Offset + 68, $7FFF1000);
  PutQuad(@Table[0], Offset + 76, $FFFFFFFE);
  PutQuad(@Table[0], Offset + 84, 1);
  Offset := Offset + 92;
  { AER root port, firmware first. }
  PutWord(@Table[0], Offset, HestAerRootPort);
  Table[Offset + 6] := HestFlagFirmwareFirst;
  Offset := Offset + 48;
  PutLong(@Table[0], 4, Offset);
  Check(ParseHest(@Table[0], Offset, Summary), 'HEST: parsed');
  Check(Summary.GenericCount = 2, 'HEST: two generic sources');
  Check((Summary.Generic[0].SourceId = 7) and (Summary.Generic[0].NotifyType = NotifyPolled) and
    (Summary.Generic[0].PollIntervalMilliseconds = 5000) and (Summary.Generic[0].ErrorStatusAddress.Address =
    $7FFF0000) and not Summary.Generic[0].Version2, 'HEST: the polled one''s fields');
  Check(Summary.Generic[1].Version2 and (Summary.Generic[1].NotifyType = NotifySci) and
    (Summary.Generic[1].ReadAcknowledge.Address = $7FFF1000) and (Summary.Generic[1].ReadAcknowledgeWrite = 1),
    'HEST: the v2 one''s read acknowledge register');
  Check(Summary.AerFirmwareFirst and (Summary.TypeCounts[HestAerRootPort] = 1), 'HEST: AER is firmware first');
  Check(StrComp(NotifyTypeName(NotifyGpio), 'GPIO') = 0, 'HEST: notification names');

  FillChar(Table, SizeOf(Table), 0);
  PutLong(@Table[0], 36, 8192);
  PutQuad(@Table[0], 40, $7FFE0000);
  Check(ParseBert(@Table[0], 48, Address, RegionLength) and (Address = $7FFE0000) and (RegionLength = 8192),
    'BERT: the boot error region');

  FillChar(Table, SizeOf(Table), 0);
  PutLong(@Table[0], 36, 48);
  PutLong(@Table[0], 44, 2);
  Table[48] := ErstBeginWrite;
  Table[49] := ApeiWriteRegisterValue;
  Table[52] := AddressSpaceMemory;
  Table[53] := 32;
  Table[55] := 3;
  PutQuad(@Table[0], 56, $FED40000);
  PutQuad(@Table[0], 64, 1);
  PutQuad(@Table[0], 72, $FFFFFFFF);
  Table[80] := ErstCheckBusyStatus;
  Table[81] := ApeiReadRegisterValue;
  Table[82] := ApeiPreserveRegister;
  Check(ParseErst(@Table[0], 112, Actions) and (Actions.Count = 2), 'ERST: two instructions');
  Check((Actions.Instructions[0].Action = ErstBeginWrite) and (Actions.Instructions[0].Instruction =
    ApeiWriteRegisterValue) and (Actions.Instructions[0].Register.Address = $FED40000) and
    (Actions.Instructions[0].Value = 1) and (Actions.Instructions[0].Mask = $FFFFFFFF), 'ERST: the first one''s fields');
  Check(Actions.Instructions[1].Flags = ApeiPreserveRegister, 'ERST: the preserve flag');
end;

{ --- AER and DPC --- }

procedure TestAer;
var
  Entry: TAbiHardwareErrorRecord;
  HeaderLog: array[0..3] of LongWord;
begin
  HeaderLog[0] := $4A000001;
  HeaderLog[1] := $01000004;
  HeaderLog[2] := $FEE00000;
  HeaderLog[3] := 0;
  StartHardwareErrorRecord(Entry, HardwareErrorSourcePciExpress, HardwareErrorSeverityRecoverable,
    HardwareErrorComponentPciDevice);
  { Unsupported request (non-fatal) and malformed TLP (fatal), first
    error pointer 20. }
  DescribeAerStatus(Entry, AerUncorrectableUnsupportedRequest or AerUncorrectableMalformedTlp, 0,
    AerUncorrectableMalformedTlp, 0, 0, 20, @HeaderLog[0]);
  Check(Has(Entry.Details, 'Uncorrectable (fatal): 0x00040000 (malformed TLP)'), 'AER: the fatal bits by severity');
  Check(Has(Entry.Details, 'Uncorrectable (non-fatal): 0x00100000 (unsupported request)'),
    'AER: the non-fatal bits');
  Check(Has(Entry.Details, 'First error: unsupported request'), 'AER: the first error pointer');
  Check(Has(Entry.Details, '4A000001 01000004 FEE00000 00000000'), 'AER: the TLP header log');
  Check(AerUncorrectableIsFatal(AerUncorrectableMalformedTlp, 0, AerUncorrectableMalformedTlp) and
    not AerUncorrectableIsFatal(AerUncorrectableMalformedTlp, AerUncorrectableMalformedTlp,
    AerUncorrectableMalformedTlp), 'AER: masked errors are not fatal');

  StartHardwareErrorRecord(Entry, HardwareErrorSourcePciExpress, HardwareErrorSeverityCorrected,
    HardwareErrorComponentPciDevice);
  DescribeAerStatus(Entry, 0, 0, 0, $40 or $1000 or $2000, $2000, 0, nil);
  Check(Has(Entry.Details, 'Correctable: 0x00001040 (bad TLP, replay timer timeout)'),
    'AER: correctable bits, masked ones left out');

  StartHardwareErrorRecord(Entry, HardwareErrorSourcePortContainment, HardwareErrorSeverityRecoverable,
    HardwareErrorComponentPciDevice);
  DescribeDpcStatus(Entry, DpcStatusTrigger or (2 shl DpcStatusReasonShift), $0310);
  Check(Has(Entry.Details, 'after an ERR_FATAL message'), 'DPC: the trigger reason');
  Check(Has(Entry.Details, 'Containment source: 03:02.0'), 'DPC: the source''s requester id');
end;

begin
  LoadStatusBits;
  TestIntelGrades;
  TestAmdGrades;
  TestStorms;
  TestRates;
  TestCper;
  TestApeiTables;
  TestAer;
  WriteLn;
  WriteLn(Format('%d checks, %d failed', [Checks, Failures]));
  if Failures > 0 then
    Halt(1);
end.
