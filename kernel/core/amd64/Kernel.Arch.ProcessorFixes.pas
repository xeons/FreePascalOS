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
  A processor's errata fixes and checks, made on every processor as it
  starts and again when it wakes from suspend to RAM, as Linux's
  identify_cpu runs its vendor's init (init_amd) and then
  x86_init_rdrand on each processor:
  - AMD's (Kernel.Arch.AmdZenFixes);
  - on any vendor, the RDRAND sanity check (Kernel.Arch.HardwareRandomSamples):
    where it fails, the kernel stops using RDRAND and RDSEED on every
    processor, as Linux clears both features.
  Only the boot processor's start-up writes the fixes to the log (and
  a secondary processor's start-up a failed RDRAND check); the wake
  path is quiet.
}
unit Kernel.Arch.ProcessorFixes;

{$mode objfpc}

interface

{ On the boot processor, once its interrupt table is loaded (a missing
  register's #GP is recovered through it). }
procedure ApplyBootProcessorFixes;
{ On every other processor as it starts, after its interrupt table. }
procedure ApplySecondaryProcessorFixes(ProcessorIndex: LongWord);
{ On any processor woken from suspend to RAM. Quiet. }
procedure ReapplyProcessorFixesAfterWake;

implementation

uses
  Runtime.Memory,
  Kernel.Arch.Cpu,
  Kernel.Arch.ModelSpecificAccess,
  Kernel.Arch.AmdZenModels,
  Kernel.Arch.AmdZenFixes,
  Kernel.Arch.HardwareRandomSamples,
  Debug.Output;

{ x86_init_rdrand: False if RDRAND is there but failed the check (it is
  then withdrawn with RDSEED). }
function CheckHardwareRandom: Boolean;
var
  Samples: THardwareRandomSamples;
  Value: QWord;
  Index: Integer;
begin
  Result := True;
  if not HardwareRandomIsAvailable then
    Exit;
  ZeroMemory(@Samples, SizeOf(Samples));
  for Index := 0 to HardwareRandomSampleCount - 1 do
  begin
    if not ReadHardwareRandom(Value) then
      Break;
    Samples.Values[Index] := Value;
    Inc(Samples.ReadCount);
  end;
  Result := HardwareRandomSamplesAreSound(Samples);
  if Result then
    Exit;
  WithdrawHardwareRandom;
  WithdrawHardwareSeed;
end;

procedure ReportRandomFailure(ProcessorIndex: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('cpu');
  DebugWrite('processor ');
  DebugWriteDecimal(ProcessorIndex);
  DebugWriteLine(': RDRAND is not reliable (failed or repeated in 8 reads); RDRAND and RDSEED not used');
  DebugEndMessage;
end;

procedure WriteBitChange(Name: PChar; Change: TModelSpecificBitChange; Wanted: PChar);
begin
  DebugWrite(', ');
  DebugWrite(Name);
  case Change of
    ModelSpecificBitChanged: DebugWrite(' ');
    ModelSpecificBitAlreadyAsWanted: DebugWrite(' already ');
  else
    DebugWrite(' could not be ');
  end;
  DebugWrite(Wanted);
end;

procedure ReportAmdZenFixes(constref Results: TAmdZenFixResults);
var
  Facts: TAmdProcessorFacts;
  Plan: TAmdZenFixPlan;
begin
  Facts := AmdZenFacts;
  Plan := AmdZenPlan;
  if not Facts.IsAmd then
    Exit;
  if (Plan.Generation = AmdNotZen) and not Plan.HideRandomInstruction then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('cpu');
  DebugWrite('AMD ');
  DebugWrite(AmdZenGenerationName(Plan.Generation));
  DebugWrite(' (family ');
  DebugWriteHex(Facts.Family, 2);
  DebugWrite('h model ');
  DebugWriteHex(Facts.Model, 2);
  DebugWrite('h stepping ');
  DebugWriteDecimal(Facts.Stepping);
  DebugWrite(', microcode ');
  DebugWriteHex(Facts.MicrocodeRevision, 8);
  if Facts.UnderHypervisor then
    DebugWrite('h, under a hypervisor)')
  else
    DebugWrite('h)');
  if Plan.HideRandomInstruction then
  begin
    if Results.RandomHidden then
      DebugWrite(', RDRAND hidden (firmware may not restore it after waking; rdrand=force keeps it)')
    else if Results.RandomHideTried then
      DebugWrite(', RDRAND could not be hidden (the hypervisor lacks the register)');
  end;
  if Plan.SetFloatingPointDenormalFix then
    WriteBitChange('FPDSS fix', Results.FloatingPointDenormalFix, 'set');
  if Plan.ClearDividerOnUserReturn then
    DebugWrite(', DIV0: divider cleared before returning to programs (turn SMT off for full protection)');
  if Plan.SetSpectralChicken then
    WriteBitChange('spectral chicken bit', Results.SpectralChicken, 'set');
  case Plan.Zenbleed of
    ZenbleedSetChickenBit:
      WriteBitChange('Zenbleed chicken bit (microcode too old)', Results.ZenbleedChickenBit, 'set');
    ZenbleedClearChickenBit:
      WriteBitChange('Zenbleed chicken bit (microcode has the fix)', Results.ZenbleedChickenBit, 'clear');
  end;
  if Plan.HideSeedInstruction then
    WriteBitChange('RDSEED unreliable, its CPUID bit', Results.SeedHidden, 'cleared');
  if Plan.SetZen2BranchPredictorFix then
    WriteBitChange('branch predictor fix', Results.Zen2BranchPredictorFix, 'set');
  if Plan.SetZen4SharedBtbFix then
    WriteBitChange('shared BTB fix', Results.Zen4SharedBtbFix, 'set');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ApplyBootProcessorFixes;
var
  Results: TAmdZenFixResults;
begin
  ReadAmdZenFacts;
  ApplyAmdZenFixesOnThisProcessor(Results);
  ReportAmdZenFixes(Results);
  if not CheckHardwareRandom then
    ReportRandomFailure(0);
end;

procedure ApplySecondaryProcessorFixes(ProcessorIndex: LongWord);
var
  Results: TAmdZenFixResults;
begin
  ApplyAmdZenFixesOnThisProcessor(Results);
  if not CheckHardwareRandom then
    ReportRandomFailure(ProcessorIndex);
end;

procedure ReapplyProcessorFixesAfterWake;
var
  Results: TAmdZenFixResults;
begin
  ApplyAmdZenFixesOnThisProcessor(Results);
  CheckHardwareRandom;
end;

end.
