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
  Linux's fixes for AMD's Zen processors (init_amd_zen1 to init_amd_zen5
  in arch/x86/kernel/cpu/amd.c), and its hiding of RDRAND on families
  15h and 16h, whose firmware may not restore it after waking
  (clear_rdrand_cpuid_bit). Kernel.Arch.AmdZenModels decides which
  apply; here they are made, on every processor as it starts and again
  when it wakes from suspend to RAM (sleep resets the registers):

  - Zen 1: MSR_AMD64_FP_CFG (C001_1028h) bit 9 set (FPDSS); a division
    of 0 by 1 before every return to user mode (X86_BUG_DIV0: a
    division by zero could otherwise see the kernel's last quotient).
  - Zen 2, not under a hypervisor: MSR_ZEN2_SPECTRAL_CHICKEN
    (C001_10E3h) bit 1 set; MSR_ZEN4_BP_CFG (C001_102Eh) bit 33 set;
    with AVX, Zenbleed's chicken bit MSR_AMD64_DE_CFG (C001_1029h) bit 9
    set while the microcode is older than amd_zenbleed_microcode's
    revision for the model (or the model is not listed), cleared
    otherwise. Cyan Skillfish (model 47h stepping 0): RDSEED hidden.
  - Zen 4, not under a hypervisor: MSR_ZEN4_BP_CFG bit 5 set.
  - Zen 5 with microcode older than zen5_rdseed_microcode's (or not
    listed): RDSEED hidden, MSR_AMD64_CPUID_FN_7 (C001_1002h) bit 18.
  - Families 15h and 16h: RDRAND hidden, MSR_AMD64_CPUID_FN_1
    (C001_1004h) bit 62, unless rdrand=force; where CPUID still shows
    it afterwards (a hypervisor without the register) it stays in use.

  Every register is read and written through the safe accessors, as
  Linux's msr_set_bit and msr_clear_bit do, so a hypervisor lacking one
  costs nothing. The microcode revision (MSR_AMD64_PATCH_LEVEL, 8Bh) is
  the boot processor's, as Linux compares boot_cpu_data's. A hidden
  instruction is withdrawn from the kernel's own use too
  (Kernel.Arch.Cpu).
}
unit Kernel.Arch.AmdZenFixes;

{$mode objfpc}

interface

uses
  Kernel.Arch.ModelSpecificAccess,
  Kernel.Arch.AmdZenModels;

type
  { What one processor's fixes did, for the boot processor's report. }
  TAmdZenFixResults = record
    FloatingPointDenormalFix: TModelSpecificBitChange;
    SpectralChicken: TModelSpecificBitChange;
    ZenbleedChickenBit: TModelSpecificBitChange;
    Zen2BranchPredictorFix: TModelSpecificBitChange;
    Zen4SharedBtbFix: TModelSpecificBitChange;
    SeedHidden: TModelSpecificBitChange;
    { Families 15h and 16h: True if CPUID no longer shows RDRAND. }
    RandomHidden: Boolean;
    RandomHideTried: Boolean;
  end;

{ On the boot processor, first (reads the facts every processor uses,
  and the rdrand option). }
procedure ReadAmdZenFacts;
function AmdZenFacts: TAmdProcessorFacts;
function AmdZenPlan: TAmdZenFixPlan;

{ On every processor, at start-up and after waking. Quiet; takes no
  lock. }
procedure ApplyAmdZenFixesOnThisProcessor(out Results: TAmdZenFixResults);

implementation

uses
  Runtime.Memory,
  Kernel.Arch.Cpu,
  Kernel.Options,
  Runtime.Text;

const
  MsrAmdPatchLevel = $0000008B;
  MsrAmdCpuidFeatures7 = $C0011002;
  MsrAmdCpuidFeatures1 = $C0011004;
  MsrAmdFloatingPointConfiguration = $C0011028;
  MsrAmdDecodeConfiguration = $C0011029;
  MsrZenBranchPredictorConfiguration = $C001102E;
  MsrZen2SpectralChicken = $C00110E3;

  CpuidFeatures1RandomBit = 62;
  CpuidFeatures7SeedBit = 18;
  FloatingPointDenormalFixBit = 9;
  ZenbleedFloatingPointBackupFixBit = 9;
  Zen2BranchPredictorFixBit = 33;
  Zen4SharedBtbFixBit = 5;
  SpectralChickenBit = 1;

  CpuidRandomBit = LongWord(1) shl 30;
  CpuidAvxBit = LongWord(1) shl 28;
  CpuidHypervisorBit = LongWord(1) shl 31;

var
  Facts: TAmdProcessorFacts;
  Plan: TAmdZenFixPlan;
  RandomForced: Boolean = False;

  { 1 makes the ways back to user mode divide first
    (ModelSpecificAccess.s). }
  ClearDividerOnUserReturn: Byte; external name 'ArchClearDividerOnUserReturn';

function VendorIsAmd: Boolean;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(0, 0, Registers);
  { "AuthenticAMD" in EBX, EDX, ECX. }
  Result := (Registers.Ebx = $68747541) and (Registers.Edx = $69746E65) and (Registers.Ecx = $444D4163);
end;

procedure ReadAmdZenFacts;
var
  Registers: TCpuidResult;
  Value: QWord;
  Text: array[0..15] of Char;
begin
  ZeroMemory(@Facts, SizeOf(Facts));
  Facts.IsAmd := VendorIsAmd;
  ExecuteCpuid(1, 0, Registers);
  Facts.Family := ProcessorFamilyFromSignature(Registers.Eax);
  Facts.Model := ProcessorModelFromSignature(Registers.Eax);
  Facts.Stepping := ProcessorSteppingFromSignature(Registers.Eax);
  Facts.UnderHypervisor := (Registers.Ecx and CpuidHypervisorBit) <> 0;
  Facts.HasAvx := (Registers.Ecx and CpuidAvxBit) <> 0;
  if Facts.IsAmd and ReadModelSpecificRegisterSafely(MsrAmdPatchLevel, Value) then
    Facts.MicrocodeRevision := LongWord(Value);
  RandomForced := GetKernelOptionValue('rdrand', @Text[0], SizeOf(Text)) and
    TextIsEqual(@Text[0], 'force');
  Plan := PlanAmdZenFixes(Facts);
  if Plan.ClearDividerOnUserReturn then
    ClearDividerOnUserReturn := 1;
end;

function AmdZenFacts: TAmdProcessorFacts;
begin
  Result := Facts;
end;

function AmdZenPlan: TAmdZenFixPlan;
begin
  Result := Plan;
end;

function CpuidShowsRandom: Boolean;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(1, 0, Registers);
  Result := (Registers.Ecx and CpuidRandomBit) <> 0;
end;

{ clear_rdrand_cpuid_bit. }
procedure HideRandomInstruction(var Results: TAmdZenFixResults);
begin
  if RandomForced or not CpuidShowsRandom then
    Exit;
  Results.RandomHideTried := True;
  ClearModelSpecificBit(MsrAmdCpuidFeatures1, CpuidFeatures1RandomBit);
  { A hypervisor may not have the register. }
  if CpuidShowsRandom then
    Exit;
  Results.RandomHidden := True;
  WithdrawHardwareRandom;
end;

procedure ApplyAmdZenFixesOnThisProcessor(out Results: TAmdZenFixResults);
begin
  ZeroMemory(@Results, SizeOf(Results));
  Results.FloatingPointDenormalFix := ModelSpecificBitAlreadyAsWanted;
  Results.SpectralChicken := ModelSpecificBitAlreadyAsWanted;
  Results.ZenbleedChickenBit := ModelSpecificBitAlreadyAsWanted;
  Results.Zen2BranchPredictorFix := ModelSpecificBitAlreadyAsWanted;
  Results.Zen4SharedBtbFix := ModelSpecificBitAlreadyAsWanted;
  Results.SeedHidden := ModelSpecificBitAlreadyAsWanted;
  if not Facts.IsAmd then
    Exit;
  if Plan.HideRandomInstruction then
    HideRandomInstruction(Results);
  if Plan.SetFloatingPointDenormalFix then
    Results.FloatingPointDenormalFix := SetModelSpecificBit(MsrAmdFloatingPointConfiguration,
      FloatingPointDenormalFixBit);
  if Plan.SetSpectralChicken then
    Results.SpectralChicken := SetModelSpecificBit(MsrZen2SpectralChicken, SpectralChickenBit);
  case Plan.Zenbleed of
    ZenbleedSetChickenBit:
      Results.ZenbleedChickenBit := SetModelSpecificBit(MsrAmdDecodeConfiguration,
        ZenbleedFloatingPointBackupFixBit);
    ZenbleedClearChickenBit:
      Results.ZenbleedChickenBit := ClearModelSpecificBit(MsrAmdDecodeConfiguration,
        ZenbleedFloatingPointBackupFixBit);
  end;
  if Plan.HideSeedInstruction then
  begin
    WithdrawHardwareSeed;
    Results.SeedHidden := ClearModelSpecificBit(MsrAmdCpuidFeatures7, CpuidFeatures7SeedBit);
  end;
  if Plan.SetZen2BranchPredictorFix then
    Results.Zen2BranchPredictorFix := SetModelSpecificBit(MsrZenBranchPredictorConfiguration,
      Zen2BranchPredictorFixBit);
  if Plan.SetZen4SharedBtbFix then
    Results.Zen4SharedBtbFix := SetModelSpecificBit(MsrZenBranchPredictorConfiguration,
      Zen4SharedBtbFixBit);
end;

end.
