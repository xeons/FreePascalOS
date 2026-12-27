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
  Which AMD processors need which of Linux's Zen fixes (init_amd_zen1 to
  init_amd_zen5 and clear_rdrand_cpuid_bit in arch/x86/kernel/cpu/amd.c),
  decided from facts alone so the host can check it (make
  amd-zen-fixes-test); Kernel.Arch.AmdZenFixes reads the facts and makes
  the changes.

  - Family, model and stepping from CPUID 1 EAX as x86_family,
    x86_model and x86_stepping (arch/x86/lib/cpu.c) compute them.
  - The Zen generation from family and model, as bsp_init_amd's table.
  - A microcode table matches the first entry of the same family, model
    and stepping; the fix is in when the processor's revision is at
    least that entry's (x86_match_min_microcode_rev). A processor not in
    the table counts as without the fix.
}
unit Kernel.Arch.AmdZenModels;

{$mode objfpc}

interface

type
  TAmdZenGeneration = (AmdNotZen, AmdZen1, AmdZen2, AmdZen3, AmdZen4, AmdZen5, AmdZen6);

  TAmdMicrocodeFix = record
    Family: Byte;
    Model: Byte;
    Stepping: Byte;
    Revision: LongWord;
  end;

  TAmdProcessorFacts = record
    IsAmd: Boolean;
    Family: LongWord;
    Model: LongWord;
    Stepping: LongWord;
    { MSR_AMD64_PATCH_LEVEL (8Bh), low 32 bits, read on the boot
      processor (0 where it could not be read). }
    MicrocodeRevision: LongWord;
    { CPUID 1 ECX bit 31. }
    UnderHypervisor: Boolean;
    { CPUID 1 ECX bit 28. }
    HasAvx: Boolean;
  end;

  TZenbleedAction = (ZenbleedLeaveAlone, ZenbleedSetChickenBit, ZenbleedClearChickenBit);

  { What to do on every processor (each a step of Linux's init_amd). }
  TAmdZenFixPlan = record
    Generation: TAmdZenGeneration;
    { Families 15h and 16h (init_amd_bd, init_amd_jg): hide RDRAND
      (MSR_AMD64_CPUID_FN_1 bit 62), unless rdrand=force or CPUID
      already shows none. }
    HideRandomInstruction: Boolean;
    { Zen 1: MSR_AMD64_FP_CFG bit 9 (the FPDSS fix). }
    SetFloatingPointDenormalFix: Boolean;
    { Zen 1: X86_BUG_DIV0, a division before every return to user mode. }
    ClearDividerOnUserReturn: Boolean;
    { Zen 2, not under a hypervisor: MSR_ZEN2_SPECTRAL_CHICKEN bit 1. }
    SetSpectralChicken: Boolean;
    { Zen 2 with AVX, not under a hypervisor: MSR_AMD64_DE_CFG bit 9. }
    Zenbleed: TZenbleedAction;
    { Zen 2 Cyan Skillfish (model 47h stepping 0) and Zen 5 with older
      microcode: hide RDSEED (MSR_AMD64_CPUID_FN_7 bit 18). }
    HideSeedInstruction: Boolean;
    { Zen 2, not under a hypervisor: MSR_ZEN4_BP_CFG bit 33. }
    SetZen2BranchPredictorFix: Boolean;
    { Zen 4, not under a hypervisor: MSR_ZEN4_BP_CFG bit 5. }
    SetZen4SharedBtbFix: Boolean;
  end;

const
  { amd_zenbleed_microcode. }
  ZenbleedMicrocode: array[0..4] of TAmdMicrocodeFix = (
    (Family: $17; Model: $31; Stepping: $0; Revision: $0830107B),
    (Family: $17; Model: $60; Stepping: $1; Revision: $0860010C),
    (Family: $17; Model: $68; Stepping: $1; Revision: $08608107),
    (Family: $17; Model: $71; Stepping: $0; Revision: $08701033),
    (Family: $17; Model: $A0; Stepping: $0; Revision: $08A00009));

  { zen5_rdseed_microcode. }
  Zen5SeedMicrocode: array[0..8] of TAmdMicrocodeFix = (
    (Family: $1A; Model: $02; Stepping: $1; Revision: $0B00215A),
    (Family: $1A; Model: $08; Stepping: $1; Revision: $0B008121),
    (Family: $1A; Model: $11; Stepping: $0; Revision: $0B101054),
    (Family: $1A; Model: $24; Stepping: $0; Revision: $0B204037),
    (Family: $1A; Model: $44; Stepping: $0; Revision: $0B404035),
    (Family: $1A; Model: $44; Stepping: $1; Revision: $0B404108),
    (Family: $1A; Model: $60; Stepping: $0; Revision: $0B600037),
    (Family: $1A; Model: $68; Stepping: $0; Revision: $0B608038),
    (Family: $1A; Model: $70; Stepping: $0; Revision: $0B700037));

function ProcessorFamilyFromSignature(Signature: LongWord): LongWord;
function ProcessorModelFromSignature(Signature: LongWord): LongWord;
function ProcessorSteppingFromSignature(Signature: LongWord): LongWord;

function AmdZenGenerationOf(Family, Model: LongWord): TAmdZenGeneration;

{ True if the table has the processor and its revision is at least the
  entry's. }
function MicrocodeHasFix(constref Table: array of TAmdMicrocodeFix;
  Family, Model, Stepping, Revision: LongWord): Boolean;

function PlanAmdZenFixes(constref Facts: TAmdProcessorFacts): TAmdZenFixPlan;

function AmdZenGenerationName(Generation: TAmdZenGeneration): PChar;

implementation

uses
  Runtime.Memory;

function ProcessorFamilyFromSignature(Signature: LongWord): LongWord;
begin
  Result := (Signature shr 8) and $F;
  if Result = $F then
    Result := Result + ((Signature shr 20) and $FF);
end;

function ProcessorModelFromSignature(Signature: LongWord): LongWord;
begin
  Result := (Signature shr 4) and $F;
  if ProcessorFamilyFromSignature(Signature) >= 6 then
    Result := Result or (((Signature shr 16) and $F) shl 4);
end;

function ProcessorSteppingFromSignature(Signature: LongWord): LongWord;
begin
  Result := Signature and $F;
end;

function AmdZenGenerationOf(Family, Model: LongWord): TAmdZenGeneration;
begin
  Result := AmdNotZen;
  case Family of
    $17:
      case Model of
        $00..$2F, $50..$5F: Result := AmdZen1;
        $30..$4F, $60..$7F, $90..$91, $A0..$AF: Result := AmdZen2;
      end;
    $19:
      case Model of
        $00..$0F, $20..$5F: Result := AmdZen3;
        $10..$1F, $60..$AF: Result := AmdZen4;
      end;
    $1A:
      case Model of
        $00..$2F, $40..$4F, $60..$7F, $D0..$D7: Result := AmdZen5;
        $50..$5F, $80..$AF, $C0..$CF, $D8..$EF: Result := AmdZen6;
      end;
  end;
end;

function MicrocodeHasFix(constref Table: array of TAmdMicrocodeFix;
  Family, Model, Stepping, Revision: LongWord): Boolean;
var
  Index: Integer;
begin
  for Index := Low(Table) to High(Table) do
    if (Table[Index].Family = Family) and (Table[Index].Model = Model) and
       (Table[Index].Stepping = Stepping) then
      Exit(Revision >= Table[Index].Revision);
  Result := False;
end;

function PlanAmdZenFixes(constref Facts: TAmdProcessorFacts): TAmdZenFixPlan;
const
  CyanSkillfishModel = $47;
begin
  ZeroMemory(@Result, SizeOf(Result));
  Result.Zenbleed := ZenbleedLeaveAlone;
  if not Facts.IsAmd then
    Exit;
  Result.HideRandomInstruction := (Facts.Family = $15) or (Facts.Family = $16);
  Result.Generation := AmdZenGenerationOf(Facts.Family, Facts.Model);
  case Result.Generation of
    AmdZen1:
      begin
        Result.ClearDividerOnUserReturn := True;
        Result.SetFloatingPointDenormalFix := True;
      end;
    AmdZen2:
      begin
        Result.SetSpectralChicken := not Facts.UnderHypervisor;
        if not Facts.UnderHypervisor and Facts.HasAvx then
          if MicrocodeHasFix(ZenbleedMicrocode, Facts.Family, Facts.Model, Facts.Stepping,
             Facts.MicrocodeRevision) then
            Result.Zenbleed := ZenbleedClearChickenBit
          else
            Result.Zenbleed := ZenbleedSetChickenBit;
        Result.HideSeedInstruction := (Facts.Model = CyanSkillfishModel) and (Facts.Stepping = 0);
        Result.SetZen2BranchPredictorFix := not Facts.UnderHypervisor;
      end;
    AmdZen4:
      Result.SetZen4SharedBtbFix := not Facts.UnderHypervisor;
    AmdZen5:
      Result.HideSeedInstruction := not MicrocodeHasFix(Zen5SeedMicrocode, Facts.Family, Facts.Model,
        Facts.Stepping, Facts.MicrocodeRevision);
  end;
end;

function AmdZenGenerationName(Generation: TAmdZenGeneration): PChar;
begin
  case Generation of
    AmdZen1: Result := 'Zen 1';
    AmdZen2: Result := 'Zen 2';
    AmdZen3: Result := 'Zen 3';
    AmdZen4: Result := 'Zen 4';
    AmdZen5: Result := 'Zen 5';
    AmdZen6: Result := 'Zen 6';
  else
    Result := 'not Zen';
  end;
end;

end.
