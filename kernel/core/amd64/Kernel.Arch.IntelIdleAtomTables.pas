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
  The idle state tables of Intel's Atom cores, as Linux's intel_idle
  has them: Bonnell and Saltwell, Silvermont (Bay Trail, Merrifield's
  Tangier, Avoton), Airmont (Cherry Trail), Goldmont and Goldmont Plus
  (Apollo Lake, Gemini Lake: Broxton's table), Goldmont D (Denverton),
  Tremont D (Snow Ridge), Gracemont (Alder Lake N) and Crestmont
  (Grand Ridge, Sierra Forest; Clearwater Forest uses Sierra Forest's).
  Per state its name, MWAIT hint, exit latency and target residency in
  microseconds, and flags (Kernel.Arch.IntelIdleDefinitions). Data
  only; Tremont (Elkhart Lake, Jasper Lake) has no table and takes the
  firmware's _CST.
}
unit Kernel.Arch.IntelIdleAtomTables;

{$mode objfpc}

interface

uses
  Kernel.Arch.IntelIdleDefinitions;

const
  BonnellStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1E'; Hint: $00; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: 0),
    (Name: 'C2'; Hint: $10; ExitMicroseconds: 20; ResidencyMicroseconds: 80;
     Flags: 0),
    (Name: 'C4'; Hint: $30; ExitMicroseconds: 100; ResidencyMicroseconds: 400;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $52; ExitMicroseconds: 140; ResidencyMicroseconds: 560;
     Flags: IntelIdleFlushesTlb));

  TangierStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 4;
     Flags: 0),
    (Name: 'C4'; Hint: $30; ExitMicroseconds: 100; ResidencyMicroseconds: 400;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $52; ExitMicroseconds: 140; ResidencyMicroseconds: 560;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7'; Hint: $60; ExitMicroseconds: 1200; ResidencyMicroseconds: 4000;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C9'; Hint: $64; ExitMicroseconds: 10000; ResidencyMicroseconds: 20000;
     Flags: IntelIdleFlushesTlb));

  BayTrailStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C6N'; Hint: $58; ExitMicroseconds: 300; ResidencyMicroseconds: 275;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6S'; Hint: $52; ExitMicroseconds: 500; ResidencyMicroseconds: 560;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7'; Hint: $60; ExitMicroseconds: 1200; ResidencyMicroseconds: 4000;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7S'; Hint: $64; ExitMicroseconds: 10000; ResidencyMicroseconds: 20000;
     Flags: IntelIdleFlushesTlb));

  CherryTrailStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C6N'; Hint: $58; ExitMicroseconds: 80; ResidencyMicroseconds: 275;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6S'; Hint: $52; ExitMicroseconds: 200; ResidencyMicroseconds: 560;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7'; Hint: $60; ExitMicroseconds: 1200; ResidencyMicroseconds: 4000;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7S'; Hint: $64; ExitMicroseconds: 10000; ResidencyMicroseconds: 20000;
     Flags: IntelIdleFlushesTlb));

  AvotonStates: array[0..1] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C6'; Hint: $51; ExitMicroseconds: 15; ResidencyMicroseconds: 45;
     Flags: IntelIdleFlushesTlb));

  BroxtonStates: array[0..6] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 133; ResidencyMicroseconds: 133;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7s'; Hint: $31; ExitMicroseconds: 155; ResidencyMicroseconds: 155;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C8'; Hint: $40; ExitMicroseconds: 1000; ResidencyMicroseconds: 1000;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C9'; Hint: $50; ExitMicroseconds: 2000; ResidencyMicroseconds: 2000;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 10000; ResidencyMicroseconds: 10000;
     Flags: IntelIdleFlushesTlb));

  DenvertonStates: array[0..2] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 50; ResidencyMicroseconds: 500;
     Flags: IntelIdleFlushesTlb));

  SnowRidgeStates: array[0..2] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 15; ResidencyMicroseconds: 25;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 130; ResidencyMicroseconds: 500;
     Flags: IntelIdleFlushesTlb));

  GracemontStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: IntelIdleUnusable),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 2; ResidencyMicroseconds: 4;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 195; ResidencyMicroseconds: 585;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C8'; Hint: $40; ExitMicroseconds: 260; ResidencyMicroseconds: 1040;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 660; ResidencyMicroseconds: 1980;
     Flags: IntelIdleFlushesTlb));

  GrandRidgeStates: array[0..2] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 2; ResidencyMicroseconds: 10;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6S'; Hint: $22; ExitMicroseconds: 140; ResidencyMicroseconds: 500;
     Flags: IntelIdleFlushesTlb));

  SierraForestStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 2; ResidencyMicroseconds: 10;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6S'; Hint: $22; ExitMicroseconds: 270; ResidencyMicroseconds: 700;
     Flags: IntelIdleFlushesTlb or IntelIdlePartialHintMatch),
    (Name: 'C6SP'; Hint: $23; ExitMicroseconds: 310; ResidencyMicroseconds: 900;
     Flags: IntelIdleFlushesTlb or IntelIdlePartialHintMatch));

implementation

end.
