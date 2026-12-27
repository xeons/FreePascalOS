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
  The machine check banks of each processor: finding them, enabling
  them, and reading the errors they hold (Linux's
  arch/x86/kernel/cpu/mce/core.c, intel.c and amd.c, behaviour only).

  At each processor's start (InitializeProcessorMachineCheckBanks):
  MCG_CAP gives the banks; every bank is enabled with all its error
  types (MCi_CTL all ones) except where a vendor quirk says otherwise;
  MCG_CTL is set when present; the errors left over from before the
  reset are queued for the log (Linux's bootlog, not on old AMD and
  pre-Yonah Intel); the banks' status is cleared; CR4.MCE is set.

  Then the vendor's corrected error interrupts:
  - Intel: CMCI, each bank claimed by the first processor that sets its
    CMCI_EN (threshold 1, as Linux's CMCI_THRESHOLD), the LVT CMCI entry
    on MachineCheckThresholdVector; a claimed bank is not polled. Local
    machine checks (LMCE) when MCG_CAP and the firmware allow them.
  - AMD with scalable MCA (Zen): MCA_CONFIG's MCAX acknowledged, the
    deferred error interrupt type set to APIC where the bank allows,
    the threshold interrupt enabled where present; the two extended
    LVT entries the firmware names in MSR C000_0410 point at
    MachineCheckThresholdVector and MachineCheckDeferredVector; each
    threshold block (MCA_MISC0..4) counts errors with the interrupt at
    the limit (Linux's THRESHOLD_MAX, 4095). The bank's type comes from
    MCA_IPID. Non-SMCA AMD processors are polled only.

  ReadBanks reads the banks of the processor it runs on (interrupts
  off, or from the interrupt): what should be logged goes, as raw
  registers, into Io.HardwareErrorPending; the bank is cleared; storms
  are tracked (Kernel.Arch.MachineCheckStorms).
}
unit Kernel.Arch.MachineCheckBanks;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.Arch.MachineCheckDecode,
  Kernel.Arch.MachineCheckStorms;

const
  MaximumMachineCheckBanks = 64;

  { MSRs. }
  MsrGlobalCapability = $179;
  MsrGlobalStatus = $17A;
  MsrGlobalControl = $17B;
  MsrGlobalExtendedControl = $4D0;
  MsrFeatureControl = $3A;
  MsrBankControlBase = $400;
  MsrBankControl2Base = $280;
  MsrSmcaBankBase = $C0002000;
  MsrAmdInterruptConfiguration = $C0000410;

  { The pending entry's words (Io.HardwareErrorPending). }
  WordStatus = 0;
  WordAddress = 1;
  WordMisc = 2;
  WordSyndrome = 3;
  WordInstanceId = 4;
  WordGlobalStatus = 5;
  WordInstructionPointer = 6;
  WordCodeSegment = 7;
  WordBank = 8;
  WordApicId = 9;
  WordFlags = 10;

  { WordFlags. }
  PendingFromException = 1;
  PendingFromDeferredStatus = 2;
  PendingPhysicalAddressFlag = 4;
  PendingStorm = 8;
  PendingProcessEnded = 16;
  PendingContextShift = 8;

type
  { Which banks a read looks at, and what it logs. }
  TBankRead = (
    { The poll: banks without an interrupt (and all of AMD's). }
    BankReadPoll,
    { Every bank, uncorrected errors included (the boot log). }
    BankReadEverything,
    BankReadThresholdInterrupt,
    BankReadDeferredInterrupt);

  TMachineCheckConfiguration = record
    Available: Boolean;
    Vendor: LongWord;
    Family: LongWord;
    Model: LongWord;
    Stepping: LongWord;
    Capability: QWord;
    SoftwareRecovery: Boolean;
    Local: Boolean;
    CorrectedInterrupt: Boolean;
    Scalable: Boolean;
    RecoverySupport: Boolean;
    OverflowRecovery: Boolean;
    { Intel: all processors see a machine check; they meet (Linux's
      monarch_timeout: one second). }
    Broadcast: Boolean;
    BootLog: Boolean;
    ZenFetchQuirk: Boolean;
    ThresholdInterruptCount: LongWord;
    DeferredInterruptCount: LongWord;
  end;

  TBankState = record
    Control: QWord;
    Enabled: Boolean;
    { Intel: this processor owns its CMCI. }
    InterruptOwned: Boolean;
    { Intel: CMCI_EN did not stick. }
    PollOnly: Boolean;
    { AMD. }
    ThresholdInterrupt: Boolean;
    DeferredInterrupt: Boolean;
    PhysicalAddressFlag: Boolean;
    BankType: TSmcaBankType;
    InstanceId: QWord;
    { AMD threshold blocks (MCA_MISCn MSRs) and their count. }
    ThresholdBlocks: array[0..4] of LongWord;
    ThresholdBlockCount: LongWord;
    Storm: TStormHistory;
  end;
  PBankState = ^TBankState;

  TProcessorBanks = record
    Initialized: Boolean;
    BankCount: LongWord;
    Banks: PBankState;
    StormBanks: LongWord;
  end;
  PProcessorBanks = ^TProcessorBanks;

var
  MachineCheckConfiguration: TMachineCheckConfiguration;

{ The boot processor, before any other: the configuration. }
procedure ReadMachineCheckConfiguration;
{ Each processor (the boot one too), interrupts off. }
procedure InitializeProcessorMachineCheckBanks;
function ProcessorMachineCheckBanks(ProcessorIndex: LongWord): LongWord;

{ Reads this processor's banks (see the unit comment); how many errors
  it queued. Interrupts off. }
function ReadBanks(Kind: TBankRead): LongWord;
{ True while some bank of some processor is in a storm. }
function MachineCheckStormActive: Boolean;

function BankStatusRegister(Bank: LongWord): LongWord;
function BankAddressRegister(Bank: LongWord): LongWord;
function BankMiscRegister(Bank: LongWord): LongWord;
function SmcaRegister(Bank, Offset: LongWord): LongWord;
{ The state of this processor's bank (nil if there is none). }
function CurrentBankState(Bank: LongWord): PBankState;
function CurrentBankCount: LongWord;
{ Clears a bank after its error was taken (AMD: MCA_DESTAT too). }
procedure ClearBank(Bank: LongWord; Status: QWord; FromDeferredStatus: Boolean);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Hal.InterruptVectors,
  Hal.LocalApic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Options,
  Kernel.Processors,
  Io.HardwareErrorPending;

const
  Cr4MachineCheckEnable = QWord(1) shl 6;
  CpuidMachineCheckException = LongWord(1) shl 7;
  CpuidMachineCheckArchitecture = LongWord(1) shl 14;
  { CPUID 8000_0007 EBX. }
  CpuidOverflowRecovery = 1;
  CpuidRecoverySupport = 2;
  CpuidScalable = 8;

  Control2InterruptEnable = QWord(1) shl 30;
  Control2ThresholdMask = QWord($7FFF);
  { Linux's CMCI_THRESHOLD and CMCI_STORM_THRESHOLD. }
  CorrectedInterruptThreshold = 1;
  CorrectedInterruptStormThreshold = 32749;

  FeatureControlLocked = 1;
  FeatureControlLocalMachineCheck = QWord(1) shl 20;
  ExtendedControlLocalEnable = 1;

  { MCA_CONFIG (SMCA). }
  ConfigurationMcaX = QWord(1) shl 32;
  ConfigurationDeferredTypeSupported = QWord(1) shl 5;
  ConfigurationDeferredTypeShift = 37;
  ConfigurationInterruptPresent = QWord(1) shl 10;
  ConfigurationInterruptEnable = QWord(1) shl 40;
  ConfigurationPhysicalAddressValid = QWord(1) shl 9;

  { MCA_MISC threshold blocks (AMD). }
  MiscValid = QWord(1) shl 63;
  MiscCounterPresent = QWord(1) shl 62;
  MiscLocked = QWord(1) shl 61;
  MiscInterruptPresent = QWord(1) shl 60;
  MiscCountEnable = QWord(1) shl 51;
  MiscInterruptTypeMask = QWord(3) shl 49;
  MiscInterruptTypeApic = QWord(1) shl 49;
  MiscOverflow = QWord(1) shl 48;
  MiscCountMask = QWord($FFF) shl 32;
  MiscBlockPointerMask = QWord($FF000000);
  ThresholdLimit = $FFF;

  SmcaStatus = 1;
  SmcaAddress = 2;
  SmcaMisc0 = 3;
  SmcaConfiguration = 4;
  SmcaInstance = 5;
  SmcaSyndrome = 6;
  SmcaDeferredStatus = 8;
  SmcaDeferredAddress = 9;
  SmcaMisc1 = $A;

var
  Processors: array[0..MaximumProcessors - 1] of TProcessorBanks;
  StormBankTotal: Int64 = 0;
  ThresholdEntryReady: Boolean;
  DeferredEntryReady: Boolean;

function SmcaRegister(Bank, Offset: LongWord): LongWord;
begin
  Result := MsrSmcaBankBase + $10 * Bank + Offset;
end;

function BankStatusRegister(Bank: LongWord): LongWord;
begin
  if MachineCheckConfiguration.Scalable then
    Result := SmcaRegister(Bank, SmcaStatus)
  else
    Result := MsrBankControlBase + 4 * Bank + 1;
end;

function BankAddressRegister(Bank: LongWord): LongWord;
begin
  if MachineCheckConfiguration.Scalable then
    Result := SmcaRegister(Bank, SmcaAddress)
  else
    Result := MsrBankControlBase + 4 * Bank + 2;
end;

function BankMiscRegister(Bank: LongWord): LongWord;
begin
  if MachineCheckConfiguration.Scalable then
    Result := SmcaRegister(Bank, SmcaMisc0)
  else
    Result := MsrBankControlBase + 4 * Bank + 3;
end;

function BankControlRegister(Bank: LongWord): LongWord;
begin
  if MachineCheckConfiguration.Scalable then
    Result := SmcaRegister(Bank, 0)
  else
    Result := MsrBankControlBase + 4 * Bank;
end;

function VendorFromCpuid: LongWord;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Registers);
  { "GenuineIntel", "AuthenticAMD", "HygonGenuine" by EBX. }
  case Registers.Ebx of
    $756E6547: Result := MachineCheckVendorIntel;
    $68747541, $6F677948: Result := MachineCheckVendorAmd;
  else
    Result := MachineCheckVendorNone;
  end;
end;

procedure ReadMachineCheckConfiguration;
var
  Registers: TCpuidResult;
  Signature: LongWord;
  Highest: LongWord;
begin
  ZeroMemory(@MachineCheckConfiguration, SizeOf(MachineCheckConfiguration));
  with MachineCheckConfiguration do
  begin
    Vendor := VendorFromCpuid;
    ExecuteCpuid(1, 0, Registers);
    Signature := Registers.Eax;
    Family := (Signature shr 8) and $F;
    Model := (Signature shr 4) and $F;
    Stepping := Signature and $F;
    if Family = $F then
      Family := Family + ((Signature shr 20) and $FF);
    if (Family = 6) or (Family >= $F) then
      Model := Model or (((Signature shr 16) and $F) shl 4);
    Available := ((Registers.Edx and CpuidMachineCheckException) <> 0) and
      ((Registers.Edx and CpuidMachineCheckArchitecture) <> 0) and (Vendor <> MachineCheckVendorNone) and
      not KernelOptionIsSet('mce=off');
    if not Available then
      Exit;
    Capability := ReadModelSpecificRegister(MsrGlobalCapability);
    SoftwareRecovery := (Capability and CapabilitySoftwareRecovery) <> 0;
    CorrectedInterrupt := (Vendor = MachineCheckVendorIntel) and
      ((Capability and CapabilityCorrectedInterrupt) <> 0) and not KernelOptionIsSet('mce=no_cmci');
    if Vendor = MachineCheckVendorAmd then
    begin
      ExecuteCpuid($80000000, 0, Registers);
      Highest := Registers.Eax;
      if Highest >= $80000007 then
      begin
        ExecuteCpuid($80000007, 0, Registers);
        OverflowRecovery := (Registers.Ebx and CpuidOverflowRecovery) <> 0;
        RecoverySupport := (Registers.Ebx and CpuidRecoverySupport) <> 0;
        Scalable := (Registers.Ebx and CpuidScalable) <> 0;
      end;
      { Linux's amd_apply_global_quirks. }
      if (Family = $15) and (Model <= $F) then
        OverflowRecovery := True;
      ZenFetchQuirk := (Family >= $17) and (Family <= $1A);
      BootLog := Family >= $11;
    end
    else
    begin
      { Linux's intel_apply_global_quirks: Yonah (family 6 model 0Eh)
        and later broadcast machine checks and keep sane boot logs. }
      Broadcast := (Family > 6) or ((Family = 6) and (Model >= $0E));
      BootLog := Broadcast;
      Local := SoftwareRecovery and ((Capability and CapabilityLocal) <> 0) and
        not KernelOptionIsSet('mce=no_lmce');
    end;
    if KernelOptionIsSet('mce=bootlog') then
      BootLog := True;
    if KernelOptionIsSet('mce=nobootlog') then
      BootLog := False;
  end;
end;

function CurrentProcessorBanks: PProcessorBanks;
var
  Index: LongWord;
begin
  Index := CurrentProcessorIndexOrZero;
  if Index >= MaximumProcessors then
    Index := 0;
  Result := @Processors[Index];
end;

function ProcessorMachineCheckBanks(ProcessorIndex: LongWord): LongWord;
begin
  Result := 0;
  if (ProcessorIndex < MaximumProcessors) and Processors[ProcessorIndex].Initialized then
    Result := Processors[ProcessorIndex].BankCount;
end;

function CurrentBankState(Bank: LongWord): PBankState;
var
  Own: PProcessorBanks;
begin
  Own := CurrentProcessorBanks;
  if not Own^.Initialized or (Bank >= Own^.BankCount) then
    Exit(nil);
  Result := @Own^.Banks[Bank];
end;

function CurrentBankCount: LongWord;
var
  Own: PProcessorBanks;
begin
  Own := CurrentProcessorBanks;
  Result := 0;
  if Own^.Initialized then
    Result := Own^.BankCount;
end;

function MachineCheckStormActive: Boolean;
begin
  Result := StormBankTotal > 0;
end;

{ --- Vendor setup --- }

procedure ApplyProcessorQuirks(Banks: PBankState; Count: LongWord);
begin
  with MachineCheckConfiguration do
    if Vendor = MachineCheckVendorAmd then
    begin
      { The GART table walk error reporting trips wrongly (K8). }
      if (Family = $F) and (Count > 4) then
        Banks[4].Control := Banks[4].Control and not (QWord(1) shl 10);
      { Broken bank 0 on K7s. }
      if (Family = 6) and (Count > 0) then
        Banks[0].Control := 0;
    end
    else if Vendor = MachineCheckVendorIntel then
    begin
      { Before Nehalem-EP (model 1Ah), MC0_CTL aliases a firmware
        register: not written. }
      if (Family = 6) and (Model < $1A) and (Count > 0) then
        Banks[0].Enabled := False;
    end;
end;

procedure ClaimCorrectedInterrupts(Banks: PBankState; Count: LongWord);
var
  Bank: LongWord;
  Value: QWord;
begin
  for Bank := 1 to Count do
  begin
    Value := ReadModelSpecificRegister(MsrBankControl2Base + Bank - 1);
    { Another processor sharing the bank owns it. }
    if (Value and Control2InterruptEnable) <> 0 then
    begin
      Banks[Bank - 1].InterruptOwned := False;
      Continue;
    end;
    Value := (Value and not Control2ThresholdMask) or CorrectedInterruptThreshold or Control2InterruptEnable;
    WriteModelSpecificRegister(MsrBankControl2Base + Bank - 1, Value);
    Value := ReadModelSpecificRegister(MsrBankControl2Base + Bank - 1);
    if (Value and Control2InterruptEnable) = 0 then
      Banks[Bank - 1].PollOnly := True
    else
      Banks[Bank - 1].InterruptOwned := True;
  end;
  LocalApicSetCorrectedMachineCheckVector(MachineCheckThresholdVector);
end;

procedure EnableLocalMachineChecks;
var
  Feature: QWord;
begin
  Feature := ReadModelSpecificRegister(MsrFeatureControl);
  if (Feature and (FeatureControlLocked or FeatureControlLocalMachineCheck)) <>
     (FeatureControlLocked or FeatureControlLocalMachineCheck) then
  begin
    MachineCheckConfiguration.Local := False;
    Exit;
  end;
  WriteModelSpecificRegister(MsrGlobalExtendedControl,
    ReadModelSpecificRegister(MsrGlobalExtendedControl) or ExtendedControlLocalEnable);
end;

procedure SetUpAmdInterruptEntries;
var
  Configuration: QWord;
begin
  ThresholdEntryReady := False;
  DeferredEntryReady := False;
  if not MachineCheckConfiguration.Scalable or not MachineCheckConfiguration.RecoverySupport then
    Exit;
  Configuration := ReadModelSpecificRegister(MsrAmdInterruptConfiguration);
  ThresholdEntryReady := LocalApicSetExtendedEntry(LongWord((Configuration shr 12) and $F),
    MachineCheckThresholdVector);
  DeferredEntryReady := LocalApicSetExtendedEntry(LongWord((Configuration shr 4) and $F),
    MachineCheckDeferredVector);
end;

procedure ConfigureScalableBank(var State: TBankState; Bank: LongWord);
var
  Configuration: QWord;
begin
  Configuration := ReadModelSpecificRegister(SmcaRegister(Bank, SmcaConfiguration));
  Configuration := Configuration or ConfigurationMcaX;
  if DeferredEntryReady and ((Configuration and ConfigurationDeferredTypeSupported) <> 0) and
     (((Configuration shr ConfigurationDeferredTypeShift) and 3) = 0) then
  begin
    Configuration := Configuration or (QWord(1) shl ConfigurationDeferredTypeShift);
    State.DeferredInterrupt := True;
  end;
  if ThresholdEntryReady and ((Configuration and ConfigurationInterruptPresent) <> 0) then
  begin
    Configuration := Configuration or ConfigurationInterruptEnable;
    State.ThresholdInterrupt := True;
  end;
  State.PhysicalAddressFlag := (Configuration and ConfigurationPhysicalAddressValid) <> 0;
  WriteModelSpecificRegister(SmcaRegister(Bank, SmcaConfiguration), Configuration);
  State.InstanceId := ReadModelSpecificRegister(SmcaRegister(Bank, SmcaInstance));
  State.BankType := SmcaBankTypeOf(State.InstanceId);
end;

{ Count from 0 to the limit, the interrupt at the limit (Linux's
  threshold_restart_block with set_lvt_off). }
procedure RestartThresholdBlock(Address: LongWord; InterruptEnable: Boolean);
var
  Value: QWord;
begin
  Value := ReadModelSpecificRegister(Address);
  Value := (Value and not (MiscCountMask or MiscOverflow)) or (QWord($FFF - ThresholdLimit) shl 32);
  Value := Value and not MiscInterruptTypeMask;
  if InterruptEnable then
    Value := Value or MiscInterruptTypeApic;
  WriteModelSpecificRegister(Address, Value or MiscCountEnable);
end;

procedure SetUpThresholdBlocks(var State: TBankState; Bank: LongWord);
var
  Block: LongWord;
  Address: LongWord;
  Value: QWord;
  First: QWord;
begin
  State.ThresholdBlockCount := 0;
  if not State.ThresholdInterrupt then
    Exit;
  First := 0;
  for Block := 0 to 4 do
  begin
    if Block = 0 then
      Address := SmcaRegister(Bank, SmcaMisc0)
    else
    begin
      if (First and MiscBlockPointerMask) = 0 then
        Break;
      Address := SmcaRegister(Bank, SmcaMisc1 + Block - 1);
    end;
    Value := ReadModelSpecificRegister(Address);
    if Block = 0 then
      First := Value;
    if (Value and MiscValid) = 0 then
      Continue;
    if ((Value and MiscCounterPresent) = 0) or ((Value and MiscLocked) <> 0) then
      Continue;
    State.ThresholdBlocks[State.ThresholdBlockCount] := Address;
    Inc(State.ThresholdBlockCount);
    RestartThresholdBlock(Address, True);
  end;
end;

{ --- Each processor --- }

procedure InitializeProcessorMachineCheckBanks;
var
  Own: PProcessorBanks;
  Count: LongWord;
  Bank: LongWord;
  State: PBankState;
begin
  if not MachineCheckConfiguration.Available then
    Exit;
  Own := CurrentProcessorBanks;
  Count := LongWord(ReadModelSpecificRegister(MsrGlobalCapability) and CapabilityBankCountMask);
  if Count > MaximumMachineCheckBanks then
    Count := MaximumMachineCheckBanks;
  if Own^.Banks = nil then
    Own^.Banks := PBankState(AllocateZeroedKernelMemory(QWord(MaximumMachineCheckBanks) * SizeOf(TBankState)));
  if Own^.Banks = nil then
    Exit;
  Own^.BankCount := Count;
  for Bank := 1 to Count do
  begin
    Own^.Banks[Bank - 1].Control := High(QWord);
    Own^.Banks[Bank - 1].Enabled := True;
  end;
  ApplyProcessorQuirks(Own^.Banks, Count);

  if (MachineCheckConfiguration.Capability and CapabilityControlPresent) <> 0 then
    WriteModelSpecificRegister(MsrGlobalControl, High(QWord));

  if MachineCheckConfiguration.Vendor = MachineCheckVendorAmd then
  begin
    SetUpAmdInterruptEntries;
    if MachineCheckConfiguration.Scalable then
      for Bank := 1 to Count do
        ConfigureScalableBank(Own^.Banks[Bank - 1], Bank - 1);
  end;
  Own^.Initialized := True;

  { What the banks held from before the reset. }
  if MachineCheckConfiguration.BootLog then
    ReadBanks(BankReadEverything);

  for Bank := 1 to Count do
  begin
    State := @Own^.Banks[Bank - 1];
    if not State^.Enabled then
      Continue;
    WriteModelSpecificRegister(BankControlRegister(Bank - 1), State^.Control);
    WriteModelSpecificRegister(BankStatusRegister(Bank - 1), 0);
    State^.Enabled := ReadModelSpecificRegister(BankControlRegister(Bank - 1)) <> 0;
  end;

  WriteControlRegister4(ReadControlRegister4 or Cr4MachineCheckEnable);

  if MachineCheckConfiguration.CorrectedInterrupt then
  begin
    ClaimCorrectedInterrupts(Own^.Banks, Count);
    { Linux's cmci_recheck: what came in meanwhile. }
    ReadBanks(BankReadThresholdInterrupt);
  end;
  if MachineCheckConfiguration.Local then
    EnableLocalMachineChecks;
  if MachineCheckConfiguration.Scalable then
    for Bank := 1 to Count do
    begin
      SetUpThresholdBlocks(Own^.Banks[Bank - 1], Bank - 1);
      { The summary counts the boot processor's banks. }
      if CurrentProcessorIndexOrZero = 0 then
      begin
        if Own^.Banks[Bank - 1].ThresholdBlockCount > 0 then
          Inc(MachineCheckConfiguration.ThresholdInterruptCount);
        if Own^.Banks[Bank - 1].DeferredInterrupt then
          Inc(MachineCheckConfiguration.DeferredInterruptCount);
      end;
    end;
  if MachineCheckConfiguration.CorrectedInterrupt and (CurrentProcessorIndexOrZero = 0) then
    for Bank := 1 to Count do
      if Own^.Banks[Bank - 1].InterruptOwned then
        Inc(MachineCheckConfiguration.ThresholdInterruptCount);
end;

{ --- Reading --- }

procedure ClearBank(Bank: LongWord; Status: QWord; FromDeferredStatus: Boolean);
var
  State: PBankState;
  Index: LongWord;
begin
  State := CurrentBankState(Bank);
  if MachineCheckConfiguration.Vendor = MachineCheckVendorAmd then
  begin
    if (State <> nil) and (State^.ThresholdBlockCount > 0) then
      for Index := 1 to State^.ThresholdBlockCount do
        if (ReadModelSpecificRegister(State^.ThresholdBlocks[Index - 1]) and MiscOverflow) <> 0 then
          RestartThresholdBlock(State^.ThresholdBlocks[Index - 1], not State^.Storm.InStorm);
    if MachineCheckConfiguration.Scalable then
    begin
      if (Status and StatusDeferred) <> 0 then
        WriteModelSpecificRegister(SmcaRegister(Bank, SmcaDeferredStatus), 0);
      if FromDeferredStatus then
        Exit;
    end;
  end;
  WriteModelSpecificRegister(BankStatusRegister(Bank), 0);
end;

{ Linux's should_log_poll_error. }
function ShouldLog(Kind: TBankRead; Bank: LongWord; var Status: QWord; out FromDeferred: Boolean): Boolean;
begin
  FromDeferred := False;
  if MachineCheckConfiguration.Scalable then
  begin
    if (Status and StatusValid) <> 0 then
      Exit(True);
    Status := ReadModelSpecificRegister(SmcaRegister(Bank, SmcaDeferredStatus));
    if (Status and StatusValid) <> 0 then
    begin
      FromDeferred := True;
      Exit(True);
    end;
    Exit(False);
  end;
  if (Status and StatusValid) = 0 then
    Exit(False);
  if (Kind = BankReadEverything) or ((Status and StatusUncorrected) = 0) then
    Exit(True);
  if MachineCheckConfiguration.SoftwareRecovery then
  begin
    if (Status and StatusEnabled) = 0 then
      Exit(True);
    { UCNA: uncorrected, not corrupt, not signaled. }
    Exit(((Status and StatusContextCorrupt) = 0) and ((Status and StatusSignaled) = 0));
  end;
  Result := False;
end;

function BankIsRead(Kind: TBankRead; constref State: TBankState): Boolean;
begin
  if not State.Enabled or (State.Control = 0) then
    Exit(False);
  case Kind of
    BankReadEverything:
      Result := True;
    BankReadThresholdInterrupt:
      if MachineCheckConfiguration.Vendor = MachineCheckVendorIntel then
        Result := State.InterruptOwned
      else
        Result := State.ThresholdInterrupt;
    BankReadDeferredInterrupt:
      Result := State.DeferredInterrupt;
  else
    { The poll: Intel's banks without CMCI (or in a storm); every AMD
      bank (Linux keeps them all in mce_poll_banks). }
    Result := (MachineCheckConfiguration.Vendor = MachineCheckVendorAmd) or not State.InterruptOwned or
      State.Storm.InStorm;
  end;
end;

procedure SetStormMode(Bank: LongWord; var State: TBankState; Storm: Boolean);
var
  Value: QWord;
  Index: LongWord;
begin
  if MachineCheckConfiguration.Vendor = MachineCheckVendorIntel then
  begin
    if not State.InterruptOwned then
      Exit;
    Value := ReadModelSpecificRegister(MsrBankControl2Base + Bank) and not Control2ThresholdMask;
    if Storm then
      Value := Value or CorrectedInterruptStormThreshold
    else
      Value := Value or CorrectedInterruptThreshold;
    WriteModelSpecificRegister(MsrBankControl2Base + Bank, Value);
  end
  else if State.ThresholdBlockCount > 0 then
    for Index := 1 to State.ThresholdBlockCount do
      RestartThresholdBlock(State.ThresholdBlocks[Index - 1], not Storm);
  if Storm then
    AtomicIncrement(StormBankTotal)
  else
    AtomicDecrement(StormBankTotal);
end;

function ReadBanks(Kind: TBankRead): LongWord;
var
  Own: PProcessorBanks;
  Bank: LongWord;
  State: PBankState;
  Status: QWord;
  FromDeferred: Boolean;
  Pending: TPendingHardwareError;
  Event: TMachineCheckEvent;
  Flags: QWord;
  Now: QWord;
begin
  Result := 0;
  Own := CurrentProcessorBanks;
  if not Own^.Initialized then
    Exit;
  Now := ClockNanoseconds;
  for Bank := 1 to Own^.BankCount do
  begin
    State := @Own^.Banks[Bank - 1];
    if not BankIsRead(Kind, State^) then
      Continue;
    Status := ReadModelSpecificRegister(BankStatusRegister(Bank - 1));
    if MachineCheckConfiguration.CorrectedInterrupt and not State^.PollOnly and (Kind <> BankReadEverything) then
      case TrackStorm(State^.Storm, Now, ((Status and StatusValid) <> 0) and ((Status and StatusUncorrected) = 0)) of
        StormBegan:
          begin
            SetStormMode(Bank - 1, State^, True);
            Inc(Own^.StormBanks);
          end;
        StormEnded:
          begin
            SetStormMode(Bank - 1, State^, False);
            if Own^.StormBanks > 0 then
              Dec(Own^.StormBanks);
          end;
      end;
    if not ShouldLog(Kind, Bank - 1, Status, FromDeferred) then
      Continue;

    ZeroMemory(@Pending, SizeOf(Pending));
    Pending.Kind := PendingKindMachineCheck;
    Pending.Processor := CurrentProcessorIndexOrZero;
    Pending.TimeNanoseconds := Now;
    Pending.Words[WordStatus] := Status;
    if (Status and StatusMiscValid) <> 0 then
      Pending.Words[WordMisc] := ReadModelSpecificRegister(BankMiscRegister(Bank - 1));
    if (Status and StatusAddressValid) <> 0 then
      if FromDeferred then
        Pending.Words[WordAddress] := ReadModelSpecificRegister(SmcaRegister(Bank - 1, SmcaDeferredAddress))
      else
        Pending.Words[WordAddress] := ReadModelSpecificRegister(BankAddressRegister(Bank - 1));
    if MachineCheckConfiguration.Scalable then
    begin
      Pending.Words[WordInstanceId] := State^.InstanceId;
      if (Status and StatusSyndromeValid) <> 0 then
        Pending.Words[WordSyndrome] := ReadModelSpecificRegister(SmcaRegister(Bank - 1, SmcaSyndrome));
    end;
    Pending.Words[WordBank] := Bank - 1;
    Pending.Words[WordApicId] := LocalApicId;
    Flags := 0;
    if FromDeferred then
      Flags := Flags or PendingFromDeferredStatus;
    if State^.PhysicalAddressFlag then
      Flags := Flags or PendingPhysicalAddressFlag;
    if State^.Storm.InStorm then
      Flags := Flags or PendingStorm;
    Pending.Words[WordFlags] := Flags;

    { Errata that report errors that are not (Linux's filter_mce). }
    ZeroMemory(@Event, SizeOf(Event));
    Event.Status := Status;
    Event.Bank := Bank - 1;
    Event.InstanceId := State^.InstanceId;
    Event.Vendor := MachineCheckConfiguration.Vendor;
    Event.Family := MachineCheckConfiguration.Family;
    Event.Model := MachineCheckConfiguration.Model;
    Event.Stepping := MachineCheckConfiguration.Stepping;
    Event.Scalable := MachineCheckConfiguration.Scalable;
    if not IsKnownBogusError(Event) then
    begin
      PutPendingHardwareError(Pending);
      Inc(Result);
    end;
    ClearBank(Bank - 1, Status, FromDeferred);
  end;
end;

end.
