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
  The machine side of Intel's per-model idle states (Linux's
  intel_idle): which model this is (CPUID), the MSRs its table's update
  reads (Kernel.Arch.IntelIdleSelection decides with them), and the
  settings intel_idle makes at start-up:
  - on every processor, as it starts or wakes: the model's
    auto-demotion enables cleared in MSR_PKG_CST_CONFIG_CONTROL (E2h;
    Nehalem's C1 and C3, Lincroft's C6), so the processor does not turn
    a deep request into a shallower one by itself; and C1E promotion
    (MSR_IA32_POWER_CTL, 1FCh, bit 1) cleared where the model says so,
    so C1 stays C1 and C1E is entered only by its own hint;
  - once, on the boot processor: Bay Trail's and Cherry Trail's C6 and
    module C6 demotion policies (MSRs 668h and 669h) set to 0, as
    Linux's byt_cht_auto_demotion_disable (which also does it once).
  Only where the model's MWAIT states are used (Kernel.Arch.IdleStates
  decides: not under a hypervisor, not with idle=halt), as intel_idle
  only makes them once it loads.

  Called from the processor's start-up with interrupts disabled: MSR
  reads and writes only, no logging, locks or heap.
}
unit Kernel.Arch.IntelIdleHardware;

{$mode objfpc}

interface

uses
  Kernel.Arch.IntelIdleDefinitions,
  Kernel.Arch.IntelIdleSelection;

{ This processor's model entry (GenuineIntel, family 6, listed), or nil. }
function FindThisIntelIdleModel: PIntelIdleModel;

{ Reads into Facts the MSRs and CPUID bits the model's update needs
  (its other fields are the caller's). }
procedure ReadIntelIdleModelFacts(constref Model: TIntelIdleModel; var Facts: TIntelIdleFacts);

{ The settings made once, on the boot processor. }
procedure ApplyIntelIdleStartSettings(constref Model: TIntelIdleModel);

{ The settings every processor makes for itself. }
procedure ApplyIntelIdleProcessorSettings(constref Processor: TIntelIdleProcessor);

implementation

uses
  Kernel.Arch.Cpu,
  Kernel.Arch.IntelIdleModels,
  Kernel.ProcessorTopology,
  Kernel.Processors;

const
  { "GenuineIntel" }
  IntelEbx = $756E6547;
  IntelEdx = $49656E69;
  IntelEcx = $6C65746E;

  PackageCStateControlRegister = $E2;
  PowerControlRegister = $1FC;
  C1EPromotionBit = QWord(1) shl 1;
  FeatureControlRegister = $3A;
  C6DemotionPolicyRegister = $668;
  ModuleC6DemotionPolicyRegister = $669;
  { MSR_PKGC6_IRTL, MSR_PKGC7_IRTL, MSR_PKGC8_IRTL to MSR_PKGC10_IRTL. }
  ResponseLimitRegisters: array[0..4] of LongWord = ($60B, $60C, $633, $634, $635);

  StructuredFeaturesLeaf = 7;
  SgxFeatureBit = LongWord(1) shl 2;

function FindThisIntelIdleModel: PIntelIdleModel;
var
  Registers: TCpuidResult;
  Family: LongWord;
  Model: LongWord;
begin
  ExecuteCpuid(0, 0, Registers);
  if (Registers.Ebx <> IntelEbx) or (Registers.Edx <> IntelEdx) or (Registers.Ecx <> IntelEcx) then
    Exit(nil);
  ExecuteCpuid(1, 0, Registers);
  Family := (Registers.Eax shr 8) and $F;
  Model := (Registers.Eax shr 4) and $F;
  if (Family = 6) or (Family = 15) then
    Model := Model or (((Registers.Eax shr 16) and $F) shl 4);
  Result := FindIntelIdleModel(Family, Model);
end;

{ The packages of the processors known so far (Ivy Town's table
  depends on it, as Linux's count of the online processors' packages). }
function CountPackages: LongWord;
var
  Index: LongWord;
  Place: PProcessorPlace;
begin
  Result := 1;
  for Index := 0 to MaximumProcessors - 1 do
  begin
    Place := PlaceOf(Index);
    if Place^.Known and (Place^.PackageId + 1 > Result) then
      Result := Place^.PackageId + 1;
  end;
end;

procedure ReadIntelIdleModelFacts(constref Model: TIntelIdleModel; var Facts: TIntelIdleFacts);
var
  Registers: TCpuidResult;
  Index: Integer;
begin
  case Model.Update of
    IntelIdleIvyTownPackages:
      Facts.PackageCount := CountPackages;
    IntelIdleBroxtonResponseLimits:
      for Index := Low(ResponseLimitRegisters) to High(ResponseLimitRegisters) do
        Facts.ResponseLimits[Index] := ReadModelSpecificRegister(ResponseLimitRegisters[Index]);
    IntelIdleSkylakeDesktop:
      begin
        Facts.PackageCStateControl := ReadModelSpecificRegister(PackageCStateControlRegister);
        ExecuteCpuid(StructuredFeaturesLeaf, 0, Registers);
        Facts.SgxPresent := (Registers.Ebx and SgxFeatureBit) <> 0;
        if Facts.SgxPresent then
          Facts.FeatureControl := ReadModelSpecificRegister(FeatureControlRegister);
      end;
    IntelIdleSkylakeServer, IntelIdleSapphireRapids, IntelIdlePackageC6Redundant:
      Facts.PackageCStateControl := ReadModelSpecificRegister(PackageCStateControlRegister);
  else
    ;
  end;
end;

procedure ApplyIntelIdleStartSettings(constref Model: TIntelIdleModel);
begin
  if Model.Update = IntelIdleBayCherryTrailDemotion then
  begin
    WriteModelSpecificRegister(C6DemotionPolicyRegister, 0);
    WriteModelSpecificRegister(ModuleC6DemotionPolicyRegister, 0);
  end;
end;

procedure ApplyIntelIdleProcessorSettings(constref Processor: TIntelIdleProcessor);
var
  Value: QWord;
begin
  if Processor.AutoDemotionBits <> 0 then
  begin
    Value := ReadModelSpecificRegister(PackageCStateControlRegister);
    WriteModelSpecificRegister(PackageCStateControlRegister, Value and not Processor.AutoDemotionBits);
  end;
  if (Processor.Attributes and IntelIdleNoC1EPromotion) <> 0 then
  begin
    Value := ReadModelSpecificRegister(PowerControlRegister);
    WriteModelSpecificRegister(PowerControlRegister, Value and not C1EPromotionBit);
  end;
end;

end.
