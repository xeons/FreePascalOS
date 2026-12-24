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
  Self test of what the processor fixes rely on (Kernel.Arch.ProcessorFixes):
  - the safe MSR accessors: the time stamp counter (10h) reads and
    does not go back (QEMU's emulator may give one value twice); a
    register no processor has (FFFF_FFFFh) gives its #GP back
    as a failure instead of stopping the system (a processor and KVM
    raise it; QEMU's emulator reads 0); a bit past 63 is refused;
  - RDRAND, where the kernel still uses it, passes x86_init_rdrand's
    check again.
}
unit Kernel.Arch.ProcessorFixesSelfTest;

{$mode objfpc}

interface

procedure RunProcessorFixesSelfTest;

implementation

uses
  Kernel.Arch.Cpu,
  Kernel.Arch.ModelSpecificAccess,
  Kernel.Arch.HardwareRandomSamples,
  Kernel.SelfTest;

const
  MsrTimeStampCounter = $10;
  MsrThatNoProcessorHas = $FFFFFFFF;

procedure CheckSafeAccess;
var
  First: QWord;
  Second: QWord;
  Missing: QWord;
begin
  Check(ReadModelSpecificRegisterSafely(MsrTimeStampCounter, First), 'the TSC MSR reads safely');
  Check(ReadModelSpecificRegisterSafely(MsrTimeStampCounter, Second) and (Second >= First),
    'the TSC MSR does not go back between safe reads');
  if not ReadModelSpecificRegisterSafely(MsrThatNoProcessorHas, Missing) then
    Check(Missing = 0, 'a failed safe read gives 0');
  Check(SetModelSpecificBit(MsrTimeStampCounter, 64) = ModelSpecificBitFailed, 'bit 64 is refused');
end;

procedure CheckRandom;
var
  Samples: THardwareRandomSamples;
  Value: QWord;
  Index: Integer;
begin
  if not HardwareRandomIsAvailable then
    Exit;
  Samples.ReadCount := 0;
  for Index := 0 to HardwareRandomSampleCount - 1 do
  begin
    Samples.Values[Index] := 0;
    if not ReadHardwareRandom(Value) then
      Break;
    Samples.Values[Index] := Value;
    Inc(Samples.ReadCount);
  end;
  Check(HardwareRandomSamplesAreSound(Samples), 'RDRAND passes its sanity check again');
end;

procedure RunProcessorFixesSelfTest;
begin
  CheckSafeAccess;
  CheckRandom;
  ReportPassed('processor fixes (safe MSR access, a missing register''s #GP recovered, RDRAND sanity)');
end;

end.
