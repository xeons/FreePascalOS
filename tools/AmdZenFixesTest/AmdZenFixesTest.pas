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
  Host test of the AMD Zen fixes' decisions and the RDRAND sanity check
  (make amd-zen-fixes-test): family, model and stepping from CPUID 1's
  signature, the Zen generation of every range in Linux's bsp_init_amd,
  the Zenbleed and Zen 5 RDSEED microcode tables, the plan for each
  generation (with and without a hypervisor, AVX, new microcode) and
  x86_init_rdrand's verdict on canned samples. Prints each failure and
  exits 1 if there was one.
}
program AmdZenFixesTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Kernel.Arch.AmdZenModels,
  Kernel.Arch.HardwareRandomSamples;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(Failures);
  end;
end;

procedure CheckSignature(Signature, Family, Model, Stepping: LongWord);
var
  Name: string;
begin
  Name := 'signature ' + IntToHex(Signature, 8);
  Check(ProcessorFamilyFromSignature(Signature) = Family, Name + ' family');
  Check(ProcessorModelFromSignature(Signature) = Model, Name + ' model');
  Check(ProcessorSteppingFromSignature(Signature) = Stepping, Name + ' stepping');
end;

procedure TestSignatures;
begin
  { Ryzen 7 7840HS (Phoenix, the Framework 16). }
  CheckSignature($00A70F41, $19, $74, 1);
  { EPYC 7601 (Naples). }
  CheckSignature($00800F12, $17, $01, 2);
  { Ryzen 5 3600 (Matisse). }
  CheckSignature($00870F10, $17, $71, 0);
  { Athlon 5350 (Kabini, Jaguar). }
  CheckSignature($00700F01, $16, $00, 1);
  { Core i7-12700H: family 6 takes the extended model too. }
  CheckSignature($000906A3, 6, $9A, 3);
  { Family 5 does not. }
  CheckSignature($000F0543, 5, $4, 3);
end;

procedure CheckGeneration(Family, Model: LongWord; Expected: TAmdZenGeneration);
begin
  Check(AmdZenGenerationOf(Family, Model) = Expected,
    'family ' + IntToHex(Family, 2) + ' model ' + IntToHex(Model, 2) + ' is ' +
    AmdZenGenerationName(Expected) + ', got ' + AmdZenGenerationName(AmdZenGenerationOf(Family, Model)));
end;

procedure TestGenerations;
begin
  CheckGeneration($17, $00, AmdZen1);
  CheckGeneration($17, $2F, AmdZen1);
  CheckGeneration($17, $30, AmdZen2);
  CheckGeneration($17, $4F, AmdZen2);
  CheckGeneration($17, $50, AmdZen1);
  CheckGeneration($17, $5F, AmdZen1);
  CheckGeneration($17, $60, AmdZen2);
  CheckGeneration($17, $7F, AmdZen2);
  CheckGeneration($17, $80, AmdNotZen);
  CheckGeneration($17, $90, AmdZen2);
  CheckGeneration($17, $91, AmdZen2);
  CheckGeneration($17, $92, AmdNotZen);
  CheckGeneration($17, $A0, AmdZen2);
  CheckGeneration($17, $AF, AmdZen2);
  CheckGeneration($17, $B0, AmdNotZen);
  CheckGeneration($19, $00, AmdZen3);
  CheckGeneration($19, $0F, AmdZen3);
  CheckGeneration($19, $10, AmdZen4);
  CheckGeneration($19, $1F, AmdZen4);
  CheckGeneration($19, $20, AmdZen3);
  CheckGeneration($19, $5F, AmdZen3);
  CheckGeneration($19, $60, AmdZen4);
  CheckGeneration($19, $74, AmdZen4);
  CheckGeneration($19, $AF, AmdZen4);
  CheckGeneration($19, $B0, AmdNotZen);
  CheckGeneration($1A, $00, AmdZen5);
  CheckGeneration($1A, $2F, AmdZen5);
  CheckGeneration($1A, $30, AmdNotZen);
  CheckGeneration($1A, $40, AmdZen5);
  CheckGeneration($1A, $4F, AmdZen5);
  CheckGeneration($1A, $50, AmdZen6);
  CheckGeneration($1A, $5F, AmdZen6);
  CheckGeneration($1A, $60, AmdZen5);
  CheckGeneration($1A, $7F, AmdZen5);
  CheckGeneration($1A, $80, AmdZen6);
  CheckGeneration($1A, $AF, AmdZen6);
  CheckGeneration($1A, $B0, AmdNotZen);
  CheckGeneration($1A, $C0, AmdZen6);
  CheckGeneration($1A, $CF, AmdZen6);
  CheckGeneration($1A, $D0, AmdZen5);
  CheckGeneration($1A, $D7, AmdZen5);
  CheckGeneration($1A, $D8, AmdZen6);
  CheckGeneration($1A, $EF, AmdZen6);
  CheckGeneration($1A, $F0, AmdNotZen);
  CheckGeneration($16, $00, AmdNotZen);
  CheckGeneration($18, $00, AmdNotZen);
end;

procedure TestMicrocodeTables;
begin
  Check(Length(ZenbleedMicrocode) = 5, 'five Zenbleed entries');
  Check(Length(Zen5SeedMicrocode) = 9, 'nine Zen 5 RDSEED entries');
  Check(MicrocodeHasFix(ZenbleedMicrocode, $17, $71, 0, $08701033), 'Matisse at the fixed revision');
  Check(MicrocodeHasFix(ZenbleedMicrocode, $17, $71, 0, $08701040), 'Matisse past the fixed revision');
  Check(not MicrocodeHasFix(ZenbleedMicrocode, $17, $71, 0, $08701032), 'Matisse one revision short');
  Check(not MicrocodeHasFix(ZenbleedMicrocode, $17, $71, 1, $08701033), 'an unlisted stepping has no fix');
  Check(MicrocodeHasFix(ZenbleedMicrocode, $17, $31, 0, $0830107B), 'Rome at the fixed revision');
  Check(not MicrocodeHasFix(ZenbleedMicrocode, $17, $31, 0, $0830107A), 'Rome one short');
  Check(MicrocodeHasFix(ZenbleedMicrocode, $17, $60, 1, $0860010C), 'Renoir');
  Check(MicrocodeHasFix(ZenbleedMicrocode, $17, $68, 1, $08608107), 'Lucienne');
  Check(MicrocodeHasFix(ZenbleedMicrocode, $17, $A0, 0, $08A00009), 'Mendocino');
  Check(not MicrocodeHasFix(ZenbleedMicrocode, $17, $90, 1, $FFFFFFFF), 'Van Gogh is not listed');
  Check(not MicrocodeHasFix(ZenbleedMicrocode, $19, $71, 0, $FFFFFFFF), 'another family is not listed');
  Check(MicrocodeHasFix(Zen5SeedMicrocode, $1A, $44, 0, $0B404035), 'Granite Ridge B0');
  Check(not MicrocodeHasFix(Zen5SeedMicrocode, $1A, $44, 1, $0B404107), 'Granite Ridge B1 one short');
  Check(MicrocodeHasFix(Zen5SeedMicrocode, $1A, $44, 1, $0B404108), 'Granite Ridge B1');
  Check(MicrocodeHasFix(Zen5SeedMicrocode, $1A, $02, 1, $0B00215A), 'Turin');
  Check(MicrocodeHasFix(Zen5SeedMicrocode, $1A, $70, 0, $0B700037), 'Krackan');
  Check(not MicrocodeHasFix(Zen5SeedMicrocode, $1A, $45, 0, $FFFFFFFF), 'an unlisted Zen 5');
end;

function AmdFacts(Family, Model, Stepping, Revision: LongWord): TAmdProcessorFacts;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.IsAmd := True;
  Result.Family := Family;
  Result.Model := Model;
  Result.Stepping := Stepping;
  Result.MicrocodeRevision := Revision;
  Result.HasAvx := True;
end;

function NothingToDo(constref Plan: TAmdZenFixPlan): Boolean;
begin
  Result := not Plan.HideRandomInstruction and not Plan.SetFloatingPointDenormalFix and
    not Plan.ClearDividerOnUserReturn and not Plan.SetSpectralChicken and
    (Plan.Zenbleed = ZenbleedLeaveAlone) and not Plan.HideSeedInstruction and
    not Plan.SetZen2BranchPredictorFix and not Plan.SetZen4SharedBtbFix;
end;

procedure TestPlans;
var
  Facts: TAmdProcessorFacts;
  Plan: TAmdZenFixPlan;
begin
  { The Framework 16: the shared BTB fix only. }
  Facts := AmdFacts($19, $74, 1, $0A704108);
  Plan := PlanAmdZenFixes(Facts);
  Check(Plan.Generation = AmdZen4, 'Phoenix is Zen 4');
  Check(Plan.SetZen4SharedBtbFix, 'Phoenix gets the shared BTB fix');
  Plan.SetZen4SharedBtbFix := False;
  Check(NothingToDo(Plan), 'Phoenix gets nothing else');
  Facts.UnderHypervisor := True;
  Check(NothingToDo(PlanAmdZenFixes(Facts)), 'Phoenix under a hypervisor: nothing');

  { Zen 1 (EPYC 7601, QEMU's EPYC): FPDSS and DIV0, also virtualised. }
  Facts := AmdFacts($17, $01, 2, $0800126E);
  Facts.UnderHypervisor := True;
  Plan := PlanAmdZenFixes(Facts);
  Check(Plan.Generation = AmdZen1, 'Naples is Zen 1');
  Check(Plan.SetFloatingPointDenormalFix and Plan.ClearDividerOnUserReturn, 'Zen 1: FPDSS and DIV0');
  Plan.SetFloatingPointDenormalFix := False;
  Plan.ClearDividerOnUserReturn := False;
  Check(NothingToDo(Plan), 'Zen 1 gets nothing else');
  Check(PlanAmdZenFixes(AmdFacts($17, $18, 1, 0)).ClearDividerOnUserReturn, 'Raven Ridge has DIV0');

  { Zen 2 (Rome): chicken bits; Zenbleed by microcode. }
  Facts := AmdFacts($17, $31, 0, $08301038);
  Plan := PlanAmdZenFixes(Facts);
  Check(Plan.Generation = AmdZen2, 'Rome is Zen 2');
  Check(Plan.SetSpectralChicken and Plan.SetZen2BranchPredictorFix, 'Zen 2 chicken bits');
  Check(Plan.Zenbleed = ZenbleedSetChickenBit, 'old Rome microcode sets the Zenbleed bit');
  Check(not Plan.HideSeedInstruction and not Plan.ClearDividerOnUserReturn, 'Rome: RDSEED kept, no DIV0');
  Facts.MicrocodeRevision := $0830107B;
  Check(PlanAmdZenFixes(Facts).Zenbleed = ZenbleedClearChickenBit, 'fixed Rome microcode clears it');
  Facts.HasAvx := False;
  Check(PlanAmdZenFixes(Facts).Zenbleed = ZenbleedLeaveAlone, 'without AVX Zenbleed is left alone');
  Facts.HasAvx := True;
  Facts.UnderHypervisor := True;
  Check(NothingToDo(PlanAmdZenFixes(Facts)), 'Rome under a hypervisor: nothing');
  Check(PlanAmdZenFixes(AmdFacts($17, $90, 1, $FFFFFFFF)).Zenbleed = ZenbleedSetChickenBit,
    'an unlisted Zen 2 sets the Zenbleed bit');

  { Cyan Skillfish. }
  Check(PlanAmdZenFixes(AmdFacts($17, $47, 0, 0)).HideSeedInstruction, 'Cyan Skillfish hides RDSEED');
  Check(not PlanAmdZenFixes(AmdFacts($17, $47, 1, 0)).HideSeedInstruction, 'stepping 1 keeps it');
  Facts := AmdFacts($17, $47, 0, 0);
  Facts.UnderHypervisor := True;
  Check(PlanAmdZenFixes(Facts).HideSeedInstruction, 'also under a hypervisor');

  { Zen 3: nothing. Zen 6: nothing. }
  Check(NothingToDo(PlanAmdZenFixes(AmdFacts($19, $21, 0, 0))), 'Vermeer: nothing');
  Check(NothingToDo(PlanAmdZenFixes(AmdFacts($1A, $50, 0, 0))), 'Zen 6: nothing');

  { Zen 5 RDSEED. }
  Check(PlanAmdZenFixes(AmdFacts($1A, $44, 0, $0B404034)).HideSeedInstruction, 'old Zen 5 microcode hides RDSEED');
  Check(not PlanAmdZenFixes(AmdFacts($1A, $44, 0, $0B404035)).HideSeedInstruction, 'fixed Zen 5 keeps it');
  Check(PlanAmdZenFixes(AmdFacts($1A, $45, 0, $FFFFFFFF)).HideSeedInstruction, 'an unlisted Zen 5 hides it');
  Facts := AmdFacts($1A, $44, 0, $0B404035);
  Plan := PlanAmdZenFixes(Facts);
  Check(NothingToDo(Plan), 'fixed Zen 5: nothing else');

  { Families 15h and 16h hide RDRAND; nothing for other vendors. }
  Plan := PlanAmdZenFixes(AmdFacts($16, $00, 1, 0));
  Check(Plan.HideRandomInstruction and (Plan.Generation = AmdNotZen), 'Jaguar hides RDRAND');
  Check(PlanAmdZenFixes(AmdFacts($15, $02, 0, 0)).HideRandomInstruction, 'Bulldozer hides RDRAND');
  Check(not PlanAmdZenFixes(AmdFacts($17, $01, 2, 0)).HideRandomInstruction, 'Zen 1 keeps RDRAND');
  Facts := AmdFacts($16, $00, 1, 0);
  Facts.IsAmd := False;
  Check(NothingToDo(PlanAmdZenFixes(Facts)), 'not AMD: nothing');
  Facts := AmdFacts($17, $31, 0, 0);
  Facts.IsAmd := False;
  Plan := PlanAmdZenFixes(Facts);
  Check(NothingToDo(Plan) and (Plan.Generation = AmdNotZen), 'not AMD: not Zen either');
end;

function Samples(const Values: array of QWord): THardwareRandomSamples;
var
  Index: Integer;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.ReadCount := Length(Values);
  for Index := 0 to High(Values) do
    Result.Values[Index] := Values[Index];
end;

procedure TestRandomSamples;
begin
  Check(HardwareRandomSamplesAreSound(Samples([1, 2, 3, 4, 5, 6, 7, 8])), 'eight different values');
  Check(not HardwareRandomSamplesAreSound(Samples([QWord(-1), QWord(-1), QWord(-1), QWord(-1),
    QWord(-1), QWord(-1), QWord(-1), QWord(-1)])), 'all ones (the resume bug)');
  Check(not HardwareRandomSamplesAreSound(Samples([0, 0, 0, 0, 0, 0, 0, 0])), 'all zeros');
  Check(not HardwareRandomSamplesAreSound(Samples([1, 2, 3, 4, 5, 6, 7])), 'a read failed');
  Check(HardwareRandomSamplesAreSound(Samples([9, 9, 9, 1, 2, 3, 4, 5])), 'exactly five changes');
  Check(not HardwareRandomSamplesAreSound(Samples([9, 9, 9, 9, 1, 2, 3, 4])), 'four changes');
  Check(HardwareRandomSamplesAreSound(Samples([1, 2, 1, 2, 1, 2, 1, 2])), 'alternating values change every time');
end;

begin
  TestSignatures;
  TestGenerations;
  TestMicrocodeTables;
  TestPlans;
  TestRandomSamples;
  WriteLn('amd-zen-fixes-test: ', Checks, ' checks, ', Failures, ' failed');
  if Failures > 0 then
    Halt(1);
end.
