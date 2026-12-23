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
  What a machine check bank says, in words, and how bad it is.

  - The status register's bits (Intel SDM vol. 3B, 16.3.2.2; AMD APM
    vol. 2, 9.3 and the Family 19h PPR's MCA_STATUS), the address and
    misc registers (address mode and its least significant valid bit).
  - The architectural error code (MCACOD, bits 15:0): the simple codes
    and the compound ones - TLB, memory hierarchy, cache hierarchy, bus
    and interconnect, memory controller (SDM 16.9.2; AMD's error codes
    have the same layout: APM 9.3.3 "Error Codes").
  - AMD's scalable MCA (SMCA): the bank's type from MCA_IPID (hardware
    id and MCA type), its name, the instance, and the extended error
    code (MCA_STATUS[21:16]); the UMC's code 0 is a DRAM ECC error.
  - The severity, by Linux's rules (arch/x86/kernel/cpu/mce/severity.c:
    Intel's table, first match wins; AMD's PPR-based checks), which
    decide between log, kill the process and panic.

  Plain Pascal: no lock and no heap, so the machine check handler's
  panic path decodes with it too. Host test (tools/HardwareErrorTest).
}
unit Kernel.Arch.MachineCheckDecode;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

const
  { MCi_STATUS. }
  StatusValid = QWord(1) shl 63;
  StatusOverflow = QWord(1) shl 62;
  StatusUncorrected = QWord(1) shl 61;
  StatusEnabled = QWord(1) shl 60;
  StatusMiscValid = QWord(1) shl 59;
  StatusAddressValid = QWord(1) shl 58;
  StatusContextCorrupt = QWord(1) shl 57;
  { Intel with software error recovery: signaled, action required. }
  StatusSignaled = QWord(1) shl 56;
  StatusActionRequired = QWord(1) shl 55;
  { AMD. }
  StatusTaskContextCorrupt = QWord(1) shl 55;
  StatusSyndromeValid = QWord(1) shl 53;
  StatusDeferred = QWord(1) shl 44;
  StatusPoison = QWord(1) shl 43;
  StatusScrub = QWord(1) shl 40;
  StatusPhysicalAddressValid = QWord(1) shl 54;
  { Intel: corrected error count (52:38) and threshold status (54:53). }
  StatusCorrectedCountShift = 38;
  StatusCorrectedCountMask = $7FFF;

  ErrorCodeMask = $FFFF;

  { MCG_STATUS. }
  GlobalRestartIpValid = 1;
  GlobalErrorIpValid = 2;
  GlobalInProgress = 4;
  GlobalLocal = 8;

  { MCG_CAP. }
  CapabilityBankCountMask = $FF;
  CapabilityControlPresent = QWord(1) shl 8;
  CapabilityExtendedPresent = QWord(1) shl 9;
  CapabilityCorrectedInterrupt = QWord(1) shl 10;
  CapabilityThresholdStatus = QWord(1) shl 11;
  CapabilitySoftwareRecovery = QWord(1) shl 24;
  CapabilityLocal = QWord(1) shl 27;

  { MCi_MISC address modes (SDM table 16-3). }
  AddressModeSegmentOffset = 0;
  AddressModeLinear = 1;
  AddressModePhysical = 2;
  AddressModeMemory = 3;
  AddressModeGeneric = 7;

  { The error codes Linux's rules name (internal.h's MCACOD_*). }
  ErrorCodeScrub = $00C0;
  ErrorCodeScrubMask = $FFF0;
  ErrorCodeLastLevelWriteback = $017A;
  ErrorCodeDataRead = $0134;
  ErrorCodeInstructionFetch = $0150;

  MachineCheckVendorUnknown = MachineCheckVendorNone;

type
  TMachineCheckSeverity = (
    SeverityNone,
    { AMD deferred, Intel uncorrected no action (UCNA). }
    SeverityDeferred,
    { Corrected (or not signaled): logged and left. }
    SeverityKeep,
    SeveritySome,
    { Action optional: the page may be retired, nothing else. }
    SeverityActionOptional,
    SeverityUncorrected,
    { Action required: the code that consumed it can't go on. }
    SeverityActionRequired,
    SeverityPanic);

  TMachineCheckContext = (ContextUnknown, ContextKernel, ContextUser, ContextKernelRecoverable);

  { One bank's registers, and what the handler or the poll knew. }
  TMachineCheckEvent = record
    Status: QWord;
    Address: QWord;
    Misc: QWord;
    Syndrome: QWord;
    InstanceId: QWord;
    GlobalStatus: QWord;
    InstructionPointer: QWord;
    CodeSegment: QWord;
    Bank: LongWord;
    Processor: LongWord;
    ApicId: LongWord;
    { MachineCheckVendor*. }
    Vendor: LongWord;
    Family: LongWord;
    Model: LongWord;
    Stepping: LongWord;
    { Seen by the exception handler (not the poll). }
    FromException: Boolean;
    SoftwareRecovery: Boolean;
    Scalable: Boolean;
    OverflowRecovery: Boolean;
    { AMD's "SUCCOR": recovery from uncorrected errors in user code. }
    RecoverySupport: Boolean;
    { The error came from MCA_DESTAT (deferred, AMD), not MCA_STATUS. }
    FromDeferredStatus: Boolean;
    { The bank's MCA_CONFIG says MCA_ADDR holds a physical address
      when MCA_STATUS[54] is set (AMD). }
    PhysicalAddressFlagValid: Boolean;
    Context: TMachineCheckContext;
  end;

  TSmcaBankType = (
    SmcaUnknown, SmcaLoadStore, SmcaLoadStoreV2, SmcaInstructionFetch, SmcaL2Cache, SmcaDecode, SmcaExecution,
    SmcaFloatingPoint, SmcaL3Cache, SmcaCoherentStation, SmcaCoherentStationV2, SmcaPowerInterrupts,
    SmcaMemoryController, SmcaMemoryControllerV2, SmcaParameterBlock, SmcaSecurityProcessor,
    SmcaSecurityProcessorV2, SmcaSystemManagement, SmcaSystemManagementV2, SmcaMicroprocessor5,
    SmcaMicroprocessorDma, SmcaNorthbridgeIo, SmcaPciExpress, SmcaPciExpressV2, SmcaPciExpressLink,
    SmcaInterconnectNbif, SmcaSata, SmcaUsb, SmcaSystemHub, SmcaGmiPcs, SmcaGmiPhy, SmcaXgmiPcs, SmcaXgmiPhy,
    SmcaWaflPhy, SmcaMaLlc, SmcaReserved, SmcaDieInterconnect, SmcaMpm, SmcaMpras, SmcaMpasp, SmcaMpaspV2,
    SmcaMpdacc, SmcaMpart, SmcaDaccFrontEnd, SmcaDaccBackEnd, SmcaEddr5Common, SmcaUserControlPlane,
    SmcaUserDataPlane);

function GradeMachineCheck(constref Event: TMachineCheckEvent; out Message: PChar): TMachineCheckSeverity;
{ The record's severity for Linux's grade. }
function RecordSeverityOf(Severity: TMachineCheckSeverity): LongWord;

function SmcaBankTypeOf(InstanceId: QWord): TSmcaBankType;
{ Linux's short name (sysfs: "umc", "load_store") and the long one. }
function SmcaBankShortName(BankType: TSmcaBankType): PChar;
function SmcaBankLongName(BankType: TSmcaBankType): PChar;
function ExtendedErrorCode(Status: QWord): LongWord;

{ The error code (MCACOD) in words, into Buffer. }
procedure DescribeErrorCode(Code: Word; Buffer: PChar; Capacity: PtrUInt);
function AddressModeName(Misc: QWord): PChar;
function AddressLowestBit(Misc: QWord): LongWord;
{ The address with the bits below the valid ones cleared (Linux's
  mce_read_aux with software recovery). }
function MaskedAddress(constref Event: TMachineCheckEvent): QWord;
{ Whether the address is a physical address one may act on (Linux's
  mce_usable_address: Intel's physical mode at page granularity; AMD's
  poison or the physical address flag). }
function AddressIsUsable(constref Event: TMachineCheckEvent): Boolean;
function IsMemoryError(constref Event: TMachineCheckEvent): Boolean;
{ Linux's filter_mce: errata that report errors that are not. }
function IsKnownBogusError(constref Event: TMachineCheckEvent): Boolean;

{ The whole record: location ("CPU 3 bank 15 (umc_0)"), summary, the
  decoded fields, the raw registers. }
procedure DecodeMachineCheck(constref Event: TMachineCheckEvent; out Entry: TAbiHardwareErrorRecord);

implementation

uses
  Io.TextBuffers,
  Io.HardwareErrorText;

type
  TSeverityRule = record
    Mask: QWord;
    Expected: QWord;
    GlobalMask: QWord;
    GlobalResult: QWord;
    { 0 any, 1 software recovery required, 2 must be absent. }
    Recovery: Byte;
    Context: TMachineCheckContext;
    { 0 any, 1 exception only, 2 never in the exception. }
    Exception: Byte;
    Severity: TMachineCheckSeverity;
    Message: PChar;
  end;

const
  UcS = StatusUncorrected or StatusSignaled;
  UcAr = StatusUncorrected or StatusActionRequired;
  UcSar = StatusUncorrected or StatusSignaled or StatusActionRequired;
  AddressAndMisc = StatusAddressValid or StatusMiscValid;

  { Linux's severities[] in order (CONFIG_MEMORY_FAILURE on; the
    Skylake patrol scrub and SEAM rules left out: no such machines). }
  IntelRules: array[0..23] of TSeverityRule = (
    (Mask: StatusValid; Expected: 0; GlobalMask: 0; GlobalResult: 0; Recovery: 0; Context: ContextUnknown;
     Exception: 0; Severity: SeverityNone; Message: 'Invalid'),
    (Mask: StatusEnabled; Expected: 0; GlobalMask: 0; GlobalResult: 0; Recovery: 0; Context: ContextUnknown;
     Exception: 1; Severity: SeverityNone; Message: 'Not enabled'),
    (Mask: StatusContextCorrupt; Expected: StatusContextCorrupt; GlobalMask: 0; GlobalResult: 0; Recovery: 0;
     Context: ContextUnknown; Exception: 0; Severity: SeverityPanic; Message: 'Processor context corrupt'),
    (Mask: 0; Expected: 0; GlobalMask: GlobalInProgress; GlobalResult: 0; Recovery: 0; Context: ContextUnknown;
     Exception: 1; Severity: SeverityPanic; Message: 'MCIP not set in MCA handler'),
    (Mask: 0; Expected: 0; GlobalMask: GlobalRestartIpValid or GlobalErrorIpValid; GlobalResult: 0; Recovery: 0;
     Context: ContextUnknown; Exception: 1; Severity: SeverityPanic; Message: 'Neither restart nor error IP'),
    (Mask: 0; Expected: 0; GlobalMask: GlobalRestartIpValid; GlobalResult: 0; Recovery: 0; Context: ContextKernel;
     Exception: 1; Severity: SeverityPanic; Message: 'In kernel and no restart IP'),
    (Mask: 0; Expected: 0; GlobalMask: GlobalRestartIpValid; GlobalResult: 0; Recovery: 0;
     Context: ContextKernelRecoverable; Exception: 1; Severity: SeverityPanic; Message: 'In kernel and no restart IP'),
    (Mask: StatusUncorrected; Expected: 0; GlobalMask: 0; GlobalResult: 0; Recovery: 2; Context: ContextUnknown;
     Exception: 0; Severity: SeverityKeep; Message: 'Corrected error'),
    (Mask: UcAr or ErrorCodeScrubMask; Expected: StatusUncorrected or ErrorCodeScrub; GlobalMask: 0; GlobalResult: 0;
     Recovery: 1; Context: ContextUnknown; Exception: 0; Severity: SeverityActionOptional;
     Message: 'Action optional: memory scrubbing error'),
    (Mask: UcAr or ErrorCodeMask; Expected: StatusUncorrected or ErrorCodeLastLevelWriteback; GlobalMask: 0;
     GlobalResult: 0; Recovery: 1; Context: ContextUnknown; Exception: 0; Severity: SeverityActionOptional;
     Message: 'Action optional: last level cache writeback error'),
    (Mask: UcSar; Expected: StatusUncorrected; GlobalMask: 0; GlobalResult: 0; Recovery: 1; Context: ContextUnknown;
     Exception: 0; Severity: SeverityDeferred; Message: 'Uncorrected no action required'),
    (Mask: StatusOverflow or UcSar; Expected: StatusUncorrected or StatusActionRequired; GlobalMask: 0;
     GlobalResult: 0; Recovery: 1; Context: ContextUnknown; Exception: 0; Severity: SeverityPanic;
     Message: 'Illegal combination (UCNA with AR=1)'),
    (Mask: StatusSignaled; Expected: 0; GlobalMask: 0; GlobalResult: 0; Recovery: 1; Context: ContextUnknown;
     Exception: 0; Severity: SeverityKeep; Message: 'Non signaled machine check'),
    (Mask: StatusOverflow or UcSar; Expected: StatusOverflow or UcSar; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextUnknown; Exception: 0; Severity: SeverityPanic; Message: 'Action required with lost events'),
    (Mask: StatusOverflow or UcSar or AddressAndMisc; Expected: UcSar or AddressAndMisc;
     GlobalMask: GlobalRestartIpValid or GlobalErrorIpValid; GlobalResult: GlobalRestartIpValid; Recovery: 1;
     Context: ContextUnknown; Exception: 0; Severity: SeverityKeep;
     Message: 'Action required but unaffected thread is continuable'),
    (Mask: StatusOverflow or UcSar or AddressAndMisc or ErrorCodeMask;
     Expected: UcSar or AddressAndMisc or ErrorCodeDataRead; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextKernelRecoverable; Exception: 0; Severity: SeverityActionRequired;
     Message: 'Action required: data load in error recoverable area of kernel'),
    (Mask: StatusOverflow or UcSar or AddressAndMisc or ErrorCodeMask;
     Expected: UcSar or AddressAndMisc or ErrorCodeDataRead; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextUser; Exception: 0; Severity: SeverityActionRequired;
     Message: 'Action required: data load error in a user process'),
    (Mask: StatusOverflow or UcSar or AddressAndMisc or ErrorCodeMask;
     Expected: UcSar or AddressAndMisc or ErrorCodeInstructionFetch; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextUser; Exception: 0; Severity: SeverityActionRequired;
     Message: 'Action required: instruction fetch error in a user process'),
    (Mask: StatusOverflow or UcSar or AddressAndMisc or ErrorCodeMask;
     Expected: UcSar or AddressAndMisc or ErrorCodeDataRead; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextKernel; Exception: 0; Severity: SeverityPanic;
     Message: 'Data load in unrecoverable area of kernel'),
    (Mask: StatusOverflow or UcSar or AddressAndMisc or ErrorCodeMask;
     Expected: UcSar or AddressAndMisc or ErrorCodeInstructionFetch; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextKernel; Exception: 0; Severity: SeverityPanic; Message: 'Instruction fetch error in kernel'),
    (Mask: StatusOverflow or UcSar; Expected: UcSar; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextUnknown; Exception: 0; Severity: SeverityPanic; Message: 'Action required: unknown MCACOD'),
    (Mask: StatusOverflow or UcSar; Expected: UcS; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextUnknown; Exception: 0; Severity: SeveritySome; Message: 'Action optional: unknown MCACOD'),
    (Mask: StatusOverflow or UcSar; Expected: StatusOverflow or UcS; GlobalMask: 0; GlobalResult: 0; Recovery: 1;
     Context: ContextUnknown; Exception: 0; Severity: SeveritySome; Message: 'Action optional with lost events'),
    (Mask: StatusOverflow or StatusUncorrected; Expected: StatusOverflow or StatusUncorrected; GlobalMask: 0;
     GlobalResult: 0; Recovery: 0; Context: ContextUnknown; Exception: 0; Severity: SeverityPanic;
     Message: 'Overflowed uncorrected'));

function ContextOf(constref Event: TMachineCheckEvent): TMachineCheckContext;
begin
  if Event.Context <> ContextUnknown then
    Exit(Event.Context);
  if (Event.CodeSegment and 3) = 3 then
    Exit(ContextUser);
  Result := ContextKernel;
end;

function GradeIntel(constref Event: TMachineCheckEvent; out Message: PChar): TMachineCheckSeverity;
var
  Index: Integer;
  Rule: ^TSeverityRule;
  Context: TMachineCheckContext;
begin
  Context := ContextOf(Event);
  for Index := 0 to High(IntelRules) do
  begin
    Rule := @IntelRules[Index];
    if (Event.Status and Rule^.Mask) <> Rule^.Expected then
      Continue;
    if (Event.GlobalStatus and Rule^.GlobalMask) <> Rule^.GlobalResult then
      Continue;
    if (Rule^.Recovery = 1) and not Event.SoftwareRecovery then
      Continue;
    if (Rule^.Recovery = 2) and Event.SoftwareRecovery then
      Continue;
    if (Rule^.Context <> ContextUnknown) and (Rule^.Context <> Context) then
      Continue;
    if (Rule^.Exception = 1) and not Event.FromException then
      Continue;
    if (Rule^.Exception = 2) and Event.FromException then
      Continue;
    Message := Rule^.Message;
    Exit(Rule^.Severity);
  end;
  { The two rules after the table (Linux's last ones). }
  if (Event.Status and StatusUncorrected) <> 0 then
  begin
    if Context = ContextKernel then
    begin
      Message := 'Uncorrected in kernel';
      Exit(SeverityPanic);
    end;
    Message := 'Uncorrected';
    Exit(SeverityUncorrected);
  end;
  Message := 'No match';
  Result := SeveritySome;
end;

function GradeAmd(constref Event: TMachineCheckEvent; out Message: PChar): TMachineCheckSeverity;
begin
  Message := nil;
  if (Event.Status and StatusContextCorrupt) <> 0 then
  begin
    Message := 'Processor Context Corrupt';
    Exit(SeverityPanic);
  end;
  if (Event.Status and StatusDeferred) <> 0 then
  begin
    Message := 'Deferred error';
    Exit(SeverityDeferred);
  end;
  if (Event.Status and StatusUncorrected) = 0 then
  begin
    Message := 'Corrected error';
    Exit(SeverityKeep);
  end;
  if ((Event.Status and StatusOverflow) <> 0) and not Event.OverflowRecovery then
  begin
    Message := 'Overflowed uncorrected error without MCA Overflow Recovery';
    Exit(SeverityPanic);
  end;
  if not Event.RecoverySupport then
  begin
    Message := 'Uncorrected error without MCA Recovery';
    Exit(SeverityPanic);
  end;
  if ContextOf(Event) = ContextKernel then
  begin
    Message := 'Uncorrected unrecoverable error in kernel context';
    Exit(SeverityPanic);
  end;
  Message := 'Uncorrected error, action required';
  Result := SeverityActionRequired;
end;

function GradeMachineCheck(constref Event: TMachineCheckEvent; out Message: PChar): TMachineCheckSeverity;
begin
  if (Event.Status and StatusValid) = 0 then
  begin
    Message := 'Invalid';
    Exit(SeverityNone);
  end;
  if Event.Vendor = MachineCheckVendorAmd then
    Result := GradeAmd(Event, Message)
  else
    Result := GradeIntel(Event, Message);
end;

function RecordSeverityOf(Severity: TMachineCheckSeverity): LongWord;
begin
  case Severity of
    SeverityNone, SeverityKeep:
      Result := HardwareErrorSeverityCorrected;
    SeverityPanic:
      Result := HardwareErrorSeverityFatal;
  else
    Result := HardwareErrorSeverityRecoverable;
  end;
end;

{ --- AMD's scalable MCA --- }

type
  TSmcaIdentity = record
    HardwareId: Word;
    McaType: Word;
    BankType: TSmcaBankType;
  end;

const
  { Linux's smca_hwid_mcatypes (amd.c): (hardware id, MCA type). }
  SmcaIdentities: array[0..46] of TSmcaIdentity = (
    (HardwareId: $2E; McaType: $0; BankType: SmcaCoherentStation),
    (HardwareId: $2E; McaType: $2; BankType: SmcaCoherentStationV2),
    (HardwareId: $164; McaType: $0; BankType: SmcaDaccBackEnd),
    (HardwareId: $157; McaType: $0; BankType: SmcaDaccFrontEnd),
    (HardwareId: $B0; McaType: $3; BankType: SmcaDecode),
    (HardwareId: $1E0; McaType: $0; BankType: SmcaEddr5Common),
    (HardwareId: $B0; McaType: $5; BankType: SmcaExecution),
    (HardwareId: $B0; McaType: $6; BankType: SmcaFloatingPoint),
    (HardwareId: $241; McaType: $0; BankType: SmcaGmiPcs),
    (HardwareId: $269; McaType: $0; BankType: SmcaGmiPhy),
    (HardwareId: $B0; McaType: $1; BankType: SmcaInstructionFetch),
    (HardwareId: $B0; McaType: $2; BankType: SmcaL2Cache),
    (HardwareId: $B0; McaType: $7; BankType: SmcaL3Cache),
    (HardwareId: $B0; McaType: $0; BankType: SmcaLoadStore),
    (HardwareId: $B0; McaType: $10; BankType: SmcaLoadStoreV2),
    (HardwareId: $2E; McaType: $4; BankType: SmcaMaLlc),
    (HardwareId: $01; McaType: $2; BankType: SmcaMicroprocessor5),
    (HardwareId: $FF; McaType: $2; BankType: SmcaMpart),
    (HardwareId: $FD; McaType: $0; BankType: SmcaMpasp),
    (HardwareId: $FD; McaType: $1; BankType: SmcaMpaspV2),
    (HardwareId: $BE; McaType: $0; BankType: SmcaMpdacc),
    (HardwareId: $01; McaType: $3; BankType: SmcaMicroprocessorDma),
    (HardwareId: $F9; McaType: $0; BankType: SmcaMpm),
    (HardwareId: $12; McaType: $0; BankType: SmcaMpras),
    (HardwareId: $6C; McaType: $0; BankType: SmcaInterconnectNbif),
    (HardwareId: $18; McaType: $0; BankType: SmcaNorthbridgeIo),
    (HardwareId: $05; McaType: $0; BankType: SmcaParameterBlock),
    (HardwareId: $46; McaType: $0; BankType: SmcaPciExpress),
    (HardwareId: $46; McaType: $1; BankType: SmcaPciExpressV2),
    (HardwareId: $1E1; McaType: $0; BankType: SmcaPciExpressLink),
    (HardwareId: $2E; McaType: $1; BankType: SmcaPowerInterrupts),
    (HardwareId: $FF; McaType: $0; BankType: SmcaSecurityProcessor),
    (HardwareId: $FF; McaType: $1; BankType: SmcaSecurityProcessorV2),
    (HardwareId: $00; McaType: $0; BankType: SmcaReserved),
    (HardwareId: $A8; McaType: $0; BankType: SmcaSata),
    (HardwareId: $80; McaType: $0; BankType: SmcaSystemHub),
    (HardwareId: $01; McaType: $0; BankType: SmcaSystemManagement),
    (HardwareId: $01; McaType: $1; BankType: SmcaSystemManagementV2),
    (HardwareId: $5C; McaType: $0; BankType: SmcaDieInterconnect),
    (HardwareId: $96; McaType: $0; BankType: SmcaMemoryController),
    (HardwareId: $96; McaType: $1; BankType: SmcaMemoryControllerV2),
    (HardwareId: $AA; McaType: $0; BankType: SmcaUsb),
    (HardwareId: $180; McaType: $0; BankType: SmcaUserControlPlane),
    (HardwareId: $170; McaType: $0; BankType: SmcaUserDataPlane),
    (HardwareId: $267; McaType: $0; BankType: SmcaWaflPhy),
    (HardwareId: $50; McaType: $0; BankType: SmcaXgmiPcs),
    (HardwareId: $259; McaType: $0; BankType: SmcaXgmiPhy));

function SmcaBankTypeOf(InstanceId: QWord): TSmcaBankType;
var
  HardwareId: Word;
  McaType: Word;
  Index: Integer;
begin
  { MCA_IPID: HardwareID [43:32], McaType [63:48]. }
  HardwareId := Word((InstanceId shr 32) and $FFF);
  McaType := Word((InstanceId shr 48) and $FFFF);
  for Index := 0 to High(SmcaIdentities) do
    if (SmcaIdentities[Index].HardwareId = HardwareId) and (SmcaIdentities[Index].McaType = McaType) then
      Exit(SmcaIdentities[Index].BankType);
  Result := SmcaUnknown;
end;

function SmcaBankShortName(BankType: TSmcaBankType): PChar;
begin
  case BankType of
    SmcaLoadStore, SmcaLoadStoreV2: Result := 'load_store';
    SmcaInstructionFetch: Result := 'insn_fetch';
    SmcaL2Cache: Result := 'l2_cache';
    SmcaDecode: Result := 'decode_unit';
    SmcaExecution: Result := 'execution_unit';
    SmcaFloatingPoint: Result := 'floating_point';
    SmcaL3Cache: Result := 'l3_cache';
    SmcaCoherentStation, SmcaCoherentStationV2: Result := 'coherent_station';
    SmcaPowerInterrupts: Result := 'pie';
    SmcaMemoryController: Result := 'umc';
    SmcaMemoryControllerV2: Result := 'umc_v2';
    SmcaParameterBlock: Result := 'param_block';
    SmcaSecurityProcessor, SmcaSecurityProcessorV2: Result := 'psp';
    SmcaSystemManagement, SmcaSystemManagementV2: Result := 'smu';
    SmcaMicroprocessor5: Result := 'mp5';
    SmcaMicroprocessorDma: Result := 'mpdma';
    SmcaNorthbridgeIo: Result := 'nbio';
    SmcaPciExpress, SmcaPciExpressV2: Result := 'pcie';
    SmcaPciExpressLink: Result := 'pcie_pl';
    SmcaInterconnectNbif: Result := 'nbif';
    SmcaSata: Result := 'sata';
    SmcaUsb: Result := 'usb';
    SmcaSystemHub: Result := 'shub';
    SmcaGmiPcs: Result := 'gmi_pcs';
    SmcaGmiPhy: Result := 'gmi_phy';
    SmcaXgmiPcs: Result := 'xgmi_pcs';
    SmcaXgmiPhy: Result := 'xgmi_phy';
    SmcaWaflPhy: Result := 'wafl_phy';
    SmcaMaLlc: Result := 'ma_llc';
    SmcaReserved: Result := 'reserved';
    SmcaDieInterconnect: Result := 'ssbdci';
    SmcaMpm: Result := 'mpm';
    SmcaMpras: Result := 'mpras';
    SmcaMpasp, SmcaMpaspV2: Result := 'mpasp';
    SmcaMpdacc: Result := 'mpdacc';
    SmcaMpart: Result := 'mpart';
    SmcaDaccFrontEnd: Result := 'dacc_fe';
    SmcaDaccBackEnd: Result := 'dacc_be';
    SmcaEddr5Common: Result := 'eddr5_cmn';
    SmcaUserControlPlane: Result := 'usr_cp';
    SmcaUserDataPlane: Result := 'usr_dp';
  else
    Result := 'unknown';
  end;
end;

function SmcaBankLongName(BankType: TSmcaBankType): PChar;
begin
  case BankType of
    SmcaLoadStore, SmcaLoadStoreV2: Result := 'Load Store Unit';
    SmcaInstructionFetch: Result := 'Instruction Fetch Unit';
    SmcaL2Cache: Result := 'L2 Cache';
    SmcaDecode: Result := 'Decode Unit';
    SmcaExecution: Result := 'Execution Unit';
    SmcaFloatingPoint: Result := 'Floating Point Unit';
    SmcaL3Cache: Result := 'L3 Cache';
    SmcaCoherentStation, SmcaCoherentStationV2: Result := 'Coherent Station';
    SmcaPowerInterrupts: Result := 'Power, Interrupts, etc.';
    SmcaMemoryController: Result := 'Unified Memory Controller';
    SmcaMemoryControllerV2: Result := 'Unified Memory Controller v2';
    SmcaParameterBlock: Result := 'Parameter Block';
    SmcaSecurityProcessor, SmcaSecurityProcessorV2: Result := 'Platform Security Processor';
    SmcaSystemManagement, SmcaSystemManagementV2: Result := 'System Management Unit';
    SmcaMicroprocessor5: Result := 'Microprocessor 5 Unit';
    SmcaMicroprocessorDma: Result := 'MPDMA Unit';
    SmcaNorthbridgeIo: Result := 'Northbridge IO Unit';
    SmcaPciExpress, SmcaPciExpressV2: Result := 'PCI Express Unit';
    SmcaPciExpressLink: Result := 'PCIe Link Unit';
    SmcaInterconnectNbif: Result := 'NBIF Unit';
    SmcaSata: Result := 'SATA Unit';
    SmcaUsb: Result := 'USB Unit';
    SmcaSystemHub: Result := 'System Hub Unit';
    SmcaGmiPcs: Result := 'Global Memory Interconnect PCS Unit';
    SmcaGmiPhy: Result := 'Global Memory Interconnect PHY Unit';
    SmcaXgmiPcs: Result := 'Ext Global Memory Interconnect PCS Unit';
    SmcaXgmiPhy: Result := 'Ext Global Memory Interconnect PHY Unit';
    SmcaWaflPhy: Result := 'WAFL PHY Unit';
    SmcaReserved: Result := 'Reserved';
    SmcaDieInterconnect: Result := 'Die to Die Interconnect Unit';
    SmcaEddr5Common: Result := 'eDDR5 CMN Unit';
  else
    Result := SmcaBankShortName(BankType);
  end;
end;

function ExtendedErrorCode(Status: QWord): LongWord;
begin
  Result := LongWord((Status shr 16) and $3F);
end;

{ --- The architectural error code --- }

const
  TransactionNames: array[0..3] of PChar = ('instruction', 'data', 'generic', 'reserved');
  LevelNames: array[0..3] of PChar = ('level 0', 'level 1', 'level 2', 'generic level');
  RequestNames: array[0..15] of PChar = ('generic', 'read', 'write', 'data read', 'data write',
    'instruction fetch', 'prefetch', 'eviction', 'snoop', 'request 9', 'request 10', 'request 11',
    'request 12', 'request 13', 'request 14', 'request 15');
  ParticipationNames: array[0..3] of PChar = ('originated by this processor', 'answered by this processor',
    'observed by this processor', 'generic participation');
  MemoryAccessNames: array[0..3] of PChar = ('memory', 'reserved', 'I/O', 'other');
  MemoryControllerNames: array[0..7] of PChar = ('generic', 'read', 'write', 'address/command',
    'memory scrubbing', 'operation 5', 'operation 6', 'operation 7');

procedure Add(Buffer: PChar; Capacity: PtrUInt; Text: PChar);
begin
  AppendText(Buffer, Capacity, Text);
end;

procedure DescribeErrorCode(Code: Word; Buffer: PChar; Capacity: PtrUInt);
var
  Simple: Word;
begin
  Simple := Code and $EFFF; { bit 12: correction report filtering }
  case Simple of
    $0000: Add(Buffer, Capacity, 'no error');
    $0001: Add(Buffer, Capacity, 'unclassified error');
    $0002: Add(Buffer, Capacity, 'microcode ROM parity error');
    $0003: Add(Buffer, Capacity, 'external error (another processor or a bus)');
    $0004: Add(Buffer, Capacity, 'functional redundancy check master/slave error');
    $0005: Add(Buffer, Capacity, 'internal parity error');
    $0006: Add(Buffer, Capacity, 'SMM handler code access violation');
    $0400: Add(Buffer, Capacity, 'internal timer error');
    $0E0B: Add(Buffer, Capacity, 'I/O error');
  else
    if (Simple and $FC00) = $0400 then
      Add(Buffer, Capacity, 'internal unclassified error')
    else if (Simple and $FFF0) = $0010 then
    begin
      Add(Buffer, Capacity, 'TLB error: ');
      Add(Buffer, Capacity, TransactionNames[(Simple shr 2) and 3]);
      Add(Buffer, Capacity, ', ');
      Add(Buffer, Capacity, LevelNames[Simple and 3]);
    end
    else if (Simple and $FF80) = $0080 then
    begin
      Add(Buffer, Capacity, 'memory controller error: ');
      Add(Buffer, Capacity, MemoryControllerNames[(Simple shr 4) and 7]);
      if (Simple and $F) = $F then
        Add(Buffer, Capacity, ', channel not given')
      else
      begin
        Add(Buffer, Capacity, ', channel ');
        AppendDecimalText(Buffer, Capacity, Simple and $F);
      end;
    end
    else if (Simple and $FF00) = $0100 then
    begin
      Add(Buffer, Capacity, 'cache hierarchy error: ');
      Add(Buffer, Capacity, RequestNames[(Simple shr 4) and $F]);
      Add(Buffer, Capacity, ', ');
      Add(Buffer, Capacity, TransactionNames[(Simple shr 2) and 3]);
      Add(Buffer, Capacity, ', ');
      Add(Buffer, Capacity, LevelNames[Simple and 3]);
    end
    else if (Simple and $F800) = $0800 then
    begin
      Add(Buffer, Capacity, 'bus/interconnect error: ');
      Add(Buffer, Capacity, RequestNames[(Simple shr 4) and $F]);
      Add(Buffer, Capacity, ' of ');
      Add(Buffer, Capacity, MemoryAccessNames[(Simple shr 2) and 3]);
      Add(Buffer, Capacity, ', ');
      Add(Buffer, Capacity, ParticipationNames[(Simple shr 9) and 3]);
      if (Simple and $100) <> 0 then
        Add(Buffer, Capacity, ', timed out');
      Add(Buffer, Capacity, ', ');
      Add(Buffer, Capacity, LevelNames[Simple and 3]);
    end
    else if (Simple and $FFF8) = $0008 then
    begin
      { Generic cache hierarchy: 0000 0000 0000 11LL in older manuals. }
      Add(Buffer, Capacity, 'generic cache hierarchy error, ');
      Add(Buffer, Capacity, LevelNames[Simple and 3]);
    end
    else
    begin
      Add(Buffer, Capacity, 'error code 0x');
      AppendHexText(Buffer, Capacity, Code, 4);
    end;
  end;
  if (Code and $1000) <> 0 then
    Add(Buffer, Capacity, ' (filtered)');
end;

function AddressModeName(Misc: QWord): PChar;
begin
  case (Misc shr 6) and 7 of
    AddressModeSegmentOffset: Result := 'segment offset';
    AddressModeLinear: Result := 'linear';
    AddressModePhysical: Result := 'physical';
    AddressModeMemory: Result := 'memory address';
    AddressModeGeneric: Result := 'generic';
  else
    Result := 'reserved';
  end;
end;

function AddressLowestBit(Misc: QWord): LongWord;
begin
  Result := LongWord(Misc and $3F);
end;

function MaskedAddress(constref Event: TMachineCheckEvent): QWord;
var
  Shift: LongWord;
begin
  Result := Event.Address;
  if Event.Scalable then
  begin
    { SMCA: MCA_ADDR[55:0] is the address, [61:56] its lowest valid bit
      (Linux's smca_extract_err_addr). }
    Shift := LongWord((Event.Address shr 56) and $3F);
    Result := Event.Address and ((QWord(1) shl 56) - 1);
    if Shift < 56 then
      Result := (Result shr Shift) shl Shift;
    Exit;
  end;
  if Event.SoftwareRecovery and ((Event.Status and StatusMiscValid) <> 0) then
  begin
    Shift := AddressLowestBit(Event.Misc);
    if Shift < 64 then
      Result := (Result shr Shift) shl Shift;
  end;
end;

function AddressIsUsable(constref Event: TMachineCheckEvent): Boolean;
begin
  if (Event.Status and StatusAddressValid) = 0 then
    Exit(False);
  if Event.Vendor = MachineCheckVendorAmd then
  begin
    if Event.PhysicalAddressFlagValid then
      Exit((Event.Status and StatusPhysicalAddressValid) <> 0);
    Exit((Event.Status and StatusPoison) <> 0);
  end;
  if (Event.Status and StatusMiscValid) = 0 then
    Exit(False);
  if AddressLowestBit(Event.Misc) > 12 then
    Exit(False);
  Result := ((Event.Misc shr 6) and 7) = AddressModePhysical;
end;

function IsMemoryError(constref Event: TMachineCheckEvent): Boolean;
var
  Code: Word;
begin
  if Event.Vendor = MachineCheckVendorAmd then
  begin
    if Event.Scalable then
      Exit((ExtendedErrorCode(Event.Status) = 0) and
        (SmcaBankTypeOf(Event.InstanceId) in [SmcaMemoryController, SmcaMemoryControllerV2]));
    Exit((Event.Bank = 4) and ((ExtendedErrorCode(Event.Status) and $1F) = 8));
  end;
  { Intel: a memory controller error, or a cache hierarchy error of
    memory (Linux's mce_is_memory_error). }
  Code := Word(Event.Status and $FFFF);
  Result := ((Code and $EF80) = $0080) or ((Code and $EF00) = $0100) or ((Code and $EFFC) = $000C);
end;

function IsKnownBogusError(constref Event: TMachineCheckEvent): Boolean;
begin
  Result := False;
  if Event.Vendor = MachineCheckVendorAmd then
  begin
    { Cezanne A0: errors that are not enabled. }
    if (Event.Family = $19) and (Event.Model = $50) and (Event.Stepping = 0) and
       ((Event.Status and StatusEnabled) = 0) then
      Exit(True);
    { Family 17h models 10h-2Fh erratum 1114: the instruction fetch
      unit's extended code 10. }
    if (Event.Family = $17) and (Event.Model >= $10) and (Event.Model <= $2F) and Event.Scalable and
       (SmcaBankTypeOf(Event.InstanceId) = SmcaInstructionFetch) and (ExtendedErrorCode(Event.Status) = 10) then
      Exit(True);
  end
  else if Event.Vendor = MachineCheckVendorIntel then
  begin
    { Haswell, Broadwell and Skylake-X errata (HSD131, BDM48, SKX37...). }
    if (Event.Family = 6) and (Event.Model in [$3C, $45, $46, $3D, $55]) and (Event.Bank = 0) and
       ((Event.Status and QWord($A0000000FFFFFFFF)) = QWord($80000000000F0005)) then
      Exit(True);
  end;
end;

procedure DescribeStatusBits(var Entry: TAbiHardwareErrorRecord; constref Event: TMachineCheckEvent);
begin
  BeginDetail(Entry, 'Status');
  AppendDetailHex(Entry, Event.Status, 16);
  AppendDetail(Entry, ' (');
  if (Event.Status and StatusValid) <> 0 then AppendDetail(Entry, 'valid');
  if (Event.Status and StatusOverflow) <> 0 then AppendDetail(Entry, ' overflow');
  if (Event.Status and StatusUncorrected) <> 0 then
    AppendDetail(Entry, ' uncorrected')
  else if (Event.Status and StatusDeferred) = 0 then
    AppendDetail(Entry, ' corrected');
  if (Event.Status and StatusEnabled) <> 0 then AppendDetail(Entry, ' enabled');
  if (Event.Status and StatusMiscValid) <> 0 then AppendDetail(Entry, ' misc-valid');
  if (Event.Status and StatusAddressValid) <> 0 then AppendDetail(Entry, ' address-valid');
  if (Event.Status and StatusContextCorrupt) <> 0 then AppendDetail(Entry, ' context-corrupt');
  if Event.Vendor = MachineCheckVendorAmd then
  begin
    if (Event.Status and StatusTaskContextCorrupt) <> 0 then AppendDetail(Entry, ' task-context-corrupt');
    if (Event.Status and StatusSyndromeValid) <> 0 then AppendDetail(Entry, ' syndrome-valid');
    if (Event.Status and StatusDeferred) <> 0 then AppendDetail(Entry, ' deferred');
    if (Event.Status and StatusPoison) <> 0 then AppendDetail(Entry, ' poison');
    if (Event.Status and StatusScrub) <> 0 then AppendDetail(Entry, ' scrub');
    case (Event.Status shr 45) and 3 of
      1: AppendDetail(Entry, ' uncorrectable-ecc');
      2: AppendDetail(Entry, ' correctable-ecc');
    end;
  end
  else if Event.SoftwareRecovery then
  begin
    if (Event.Status and StatusSignaled) <> 0 then AppendDetail(Entry, ' signaled');
    if (Event.Status and StatusActionRequired) <> 0 then AppendDetail(Entry, ' action-required');
  end;
  AppendDetail(Entry, ')');
  EndDetail(Entry);
end;

procedure AddLocationText(var Entry: TAbiHardwareErrorRecord; constref Event: TMachineCheckEvent;
  BankType: TSmcaBankType);
begin
  AddLocation(Entry, 'CPU ');
  AddLocationDecimal(Entry, Event.Processor);
  AddLocation(Entry, ' bank ');
  AddLocationDecimal(Entry, Event.Bank);
  if Event.Scalable and (BankType <> SmcaUnknown) then
  begin
    AddLocation(Entry, ' (');
    AddLocation(Entry, SmcaBankShortName(BankType));
    AddLocation(Entry, ')');
  end;
end;

procedure DecodeMachineCheck(constref Event: TMachineCheckEvent; out Entry: TAbiHardwareErrorRecord);
var
  Severity: TMachineCheckSeverity;
  Message: PChar;
  BankType: TSmcaBankType;
  Component: LongWord;
  Text: array[0..127] of Char;
  Raw: array[0..9] of QWord;
begin
  Severity := GradeMachineCheck(Event, Message);
  BankType := SmcaUnknown;
  if Event.Scalable then
    BankType := SmcaBankTypeOf(Event.InstanceId);
  if IsMemoryError(Event) then
    Component := HardwareErrorComponentMemory
  else if ((Event.Status and $EF00) = $0100) or ((Event.Status and $EFF8) = $0008) then
    Component := HardwareErrorComponentCache
  else
    Component := HardwareErrorComponentProcessor;
  StartHardwareErrorRecord(Entry, HardwareErrorSourceMachineCheck, RecordSeverityOf(Severity), Component);
  Entry.Processor := Event.Processor;
  if Severity = SeverityDeferred then
    Entry.Flags := Entry.Flags or HardwareErrorFlagDeferred;
  if (Event.Status and StatusOverflow) <> 0 then
    Entry.Flags := Entry.Flags or HardwareErrorFlagOverflow;
  if AddressIsUsable(Event) then
  begin
    Entry.Flags := Entry.Flags or HardwareErrorFlagAddressValid;
    Entry.PhysicalAddress := MaskedAddress(Event);
  end;
  AddLocationText(Entry, Event, BankType);

  { Summary: what failed, in words. }
  if Component = HardwareErrorComponentMemory then
    AddSummary(Entry, 'memory error')
  else if Event.Scalable and (BankType <> SmcaUnknown) then
  begin
    AddSummary(Entry, SmcaBankLongName(BankType));
    AddSummary(Entry, ' error');
  end
  else
  begin
    Text[0] := #0;
    DescribeErrorCode(Word(Event.Status and ErrorCodeMask), @Text[0], SizeOf(Text));
    AddSummary(Entry, @Text[0]);
  end;
  if (Entry.Flags and HardwareErrorFlagAddressValid) <> 0 then
  begin
    AddSummary(Entry, ' at 0x');
    AddSummaryHex(Entry, Entry.PhysicalAddress, 1);
  end;
  AddSummary(Entry, ': ');
  AddSummary(Entry, Message);

  { Details. }
  AddDetail(Entry, 'Severity', Message);
  DescribeStatusBits(Entry, Event);
  Text[0] := #0;
  DescribeErrorCode(Word(Event.Status and ErrorCodeMask), @Text[0], SizeOf(Text));
  AddDetail(Entry, 'Error code', @Text[0]);
  if Event.Scalable then
  begin
    AddDetail(Entry, 'Bank type', SmcaBankLongName(BankType));
    AddDetailHex(Entry, 'Instance', Event.InstanceId and $FFFFFFFF, 8);
    AddDetailDecimal(Entry, 'Extended error code', ExtendedErrorCode(Event.Status));
    if BankType in [SmcaMemoryController, SmcaMemoryControllerV2] then
      if ExtendedErrorCode(Event.Status) = 0 then
        AddDetail(Entry, 'Meaning', 'DRAM ECC error');
    AddDetailHex(Entry, 'IPID', Event.InstanceId, 16);
    if (Event.Status and StatusSyndromeValid) <> 0 then
      AddDetailHex(Entry, 'Syndrome', Event.Syndrome, 16);
  end
  else
  begin
    AddDetailHex(Entry, 'Model specific code', (Event.Status shr 16) and $FFFF, 4);
    if Event.Vendor = MachineCheckVendorIntel then
      AddDetailDecimal(Entry, 'Corrected error count', (Event.Status shr StatusCorrectedCountShift) and
        StatusCorrectedCountMask);
  end;
  if (Event.Status and StatusAddressValid) <> 0 then
    AddDetailHex(Entry, 'Address', Event.Address, 16);
  if (Event.Status and StatusMiscValid) <> 0 then
  begin
    BeginDetail(Entry, 'Misc');
    AppendDetailHex(Entry, Event.Misc, 16);
    if not Event.Scalable then
    begin
      AppendDetail(Entry, ' (');
      AppendDetail(Entry, AddressModeName(Event.Misc));
      AppendDetail(Entry, ' address, valid from bit ');
      AppendDetailDecimal(Entry, AddressLowestBit(Event.Misc));
      AppendDetail(Entry, ')');
    end;
    EndDetail(Entry);
  end;
  AddDetailHex(Entry, 'Global status', Event.GlobalStatus, 8);
  if Event.FromException then
  begin
    BeginDetail(Entry, 'Instruction');
    AppendDetailHex(Entry, Event.InstructionPointer, 16);
    if (Event.GlobalStatus and GlobalErrorIpValid) = 0 then
      AppendDetail(Entry, ' (not where the error was)');
    if (Event.CodeSegment and 3) = 3 then
      AppendDetail(Entry, ' in a program')
    else
      AppendDetail(Entry, ' in the kernel');
    EndDetail(Entry);
  end
  else
    AddDetail(Entry, 'Found by', 'polling or an interrupt');
  BeginDetail(Entry, 'Processor');
  AppendDetailDecimal(Entry, Event.Processor);
  AppendDetail(Entry, ', APIC ');
  AppendDetailDecimal(Entry, Event.ApicId);
  AppendDetail(Entry, ', family 0x');
  AppendHexText(@Entry.Details[0], SizeOf(Entry.Details), Event.Family, 2);
  AppendDetail(Entry, ' model 0x');
  AppendHexText(@Entry.Details[0], SizeOf(Entry.Details), Event.Model, 2);
  AppendDetail(Entry, ' stepping ');
  AppendDetailDecimal(Entry, Event.Stepping);
  EndDetail(Entry);

  Raw[0] := Event.Status;
  Raw[1] := Event.Address;
  Raw[2] := Event.Misc;
  Raw[3] := Event.Syndrome;
  Raw[4] := Event.InstanceId;
  Raw[5] := Event.GlobalStatus;
  Raw[6] := Event.InstructionPointer;
  Raw[7] := Event.CodeSegment;
  Raw[8] := Event.Bank;
  Raw[9] := Event.Processor;
  SetRaw(Entry, @Raw[0], SizeOf(Raw));
end;

end.
