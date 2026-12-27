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
  The sanity check of the processor's random number instruction that
  Linux's x86_init_rdrand (arch/x86/kernel/cpu/rdrand.c) makes on every
  processor, on any vendor: RDRAND has a self test of its own on every
  use, but past processor bugs made it return one value over and over
  (AMD's families 15h and 16h after waking with some firmware: all ones)
  while claiming success. Eight values are drawn; each must have been
  read, and at least five must differ from the one before. Pure, so
  the host checks it (make amd-zen-fixes-test).
}
unit Kernel.Arch.HardwareRandomSamples;

{$mode objfpc}

interface

const
  HardwareRandomSampleCount = 8;
  HardwareRandomMinimumChanges = 5;

type
  THardwareRandomSamples = record
    { How many were read before one failed (all of them if none did). }
    ReadCount: LongWord;
    Values: array[0..HardwareRandomSampleCount - 1] of QWord;
  end;

{ True if the samples pass: every one was read and enough changed. }
function HardwareRandomSamplesAreSound(constref Samples: THardwareRandomSamples): Boolean;

implementation

function HardwareRandomSamplesAreSound(constref Samples: THardwareRandomSamples): Boolean;
var
  Index: Integer;
  Changes: LongWord;
begin
  if Samples.ReadCount < HardwareRandomSampleCount then
    Exit(False);
  Changes := 0;
  for Index := 1 to HardwareRandomSampleCount - 1 do
    if Samples.Values[Index] <> Samples.Values[Index - 1] then
      Inc(Changes);
  Result := Changes >= HardwareRandomMinimumChanges;
end;

end.
