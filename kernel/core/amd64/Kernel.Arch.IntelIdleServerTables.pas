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
  The idle state tables of Intel's Xeon processors and Xeon Phi, as
  Linux's intel_idle has them: Ivy Town (Ivy Bridge EP/EX, a table for
  one or two packages, three or four, five and more), Sky Lake and
  Cascade Lake Xeon, Ice Lake Xeon, Sapphire and Emerald Rapids,
  Granite Rapids (X and D) and Knights Landing / Knights Mill. The
  Xeons of Nehalem, Sandy Bridge, Haswell and Broadwell use the client
  tables. Per state its name, MWAIT hint, exit latency and target
  residency in microseconds, and flags
  (Kernel.Arch.IntelIdleDefinitions). Data only.
}
unit Kernel.Arch.IntelIdleServerTables;

{$mode objfpc}

interface

uses
  Kernel.Arch.IntelIdleDefinitions;

const
  IvyTownStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 80;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 59; ResidencyMicroseconds: 156;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 82; ResidencyMicroseconds: 300;
     Flags: IntelIdleFlushesTlb));

  IvyTownFourPackageStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 250;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 59; ResidencyMicroseconds: 300;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 84; ResidencyMicroseconds: 400;
     Flags: IntelIdleFlushesTlb));

  IvyTownEightPackageStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 500;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 59; ResidencyMicroseconds: 600;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 88; ResidencyMicroseconds: 700;
     Flags: IntelIdleFlushesTlb));

  SkylakeServerStates: array[0..2] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: IntelIdleInterruptsOn),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 133; ResidencyMicroseconds: 600;
     Flags: IntelIdleFlushesTlb or IntelIdleBranchRestriction));

  IceLakeServerStates: array[0..2] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: IntelIdleInterruptsOn),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 4; ResidencyMicroseconds: 4;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 170; ResidencyMicroseconds: 600;
     Flags: IntelIdleFlushesTlb));

  SapphireRapidsStates: array[0..2] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 2; ResidencyMicroseconds: 4;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 290; ResidencyMicroseconds: 800;
     Flags: IntelIdleFlushesTlb or IntelIdleClearsExtendedState));

  GraniteRapidsStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 4; ResidencyMicroseconds: 4;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 170; ResidencyMicroseconds: 650;
     Flags: IntelIdleFlushesTlb or IntelIdleClearsExtendedState or IntelIdlePartialHintMatch),
    (Name: 'C6P'; Hint: $21; ExitMicroseconds: 210; ResidencyMicroseconds: 1000;
     Flags: IntelIdleFlushesTlb or IntelIdleClearsExtendedState or IntelIdlePartialHintMatch));

  GraniteRapidsDStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 4; ResidencyMicroseconds: 4;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 220; ResidencyMicroseconds: 650;
     Flags: IntelIdleFlushesTlb or IntelIdleClearsExtendedState or IntelIdlePartialHintMatch),
    (Name: 'C6P'; Hint: $21; ExitMicroseconds: 240; ResidencyMicroseconds: 750;
     Flags: IntelIdleFlushesTlb or IntelIdleClearsExtendedState or IntelIdlePartialHintMatch));

  KnightsLandingStates: array[0..1] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C6'; Hint: $10; ExitMicroseconds: 120; ResidencyMicroseconds: 500;
     Flags: IntelIdleFlushesTlb));

implementation

end.
