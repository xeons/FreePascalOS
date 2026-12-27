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
  The idle state tables of Intel's client processors, Nehalem to
  Panther Lake, as Linux's intel_idle has them: per state its name,
  MWAIT hint, exit latency and target residency in microseconds, and
  flags (Kernel.Arch.IntelIdleDefinitions). Data only; which models use
  which is in Kernel.Arch.IntelIdleModels. Westmere and Nehalem share
  NehalemStates; Kaby Lake uses SkylakeStates. Tiger Lake, Rocket
  Lake, Raptor Lake, Lunar and Arrow Lake have no table: the
  firmware's _CST gives their states.
}
unit Kernel.Arch.IntelIdleClientTables;

{$mode objfpc}

interface

uses
  Kernel.Arch.IntelIdleDefinitions;

const
  NehalemStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 3; ResidencyMicroseconds: 6;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 20; ResidencyMicroseconds: 80;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 200; ResidencyMicroseconds: 800;
     Flags: IntelIdleFlushesTlb));

  SandyBridgeStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 80; ResidencyMicroseconds: 211;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 104; ResidencyMicroseconds: 345;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7'; Hint: $30; ExitMicroseconds: 109; ResidencyMicroseconds: 345;
     Flags: IntelIdleFlushesTlb));

  IvyBridgeStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 59; ResidencyMicroseconds: 156;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 80; ResidencyMicroseconds: 300;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7'; Hint: $30; ExitMicroseconds: 87; ResidencyMicroseconds: 300;
     Flags: IntelIdleFlushesTlb));

  HaswellStates: array[0..7] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 33; ResidencyMicroseconds: 100;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 133; ResidencyMicroseconds: 400;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7s'; Hint: $32; ExitMicroseconds: 166; ResidencyMicroseconds: 500;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C8'; Hint: $40; ExitMicroseconds: 300; ResidencyMicroseconds: 900;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C9'; Hint: $50; ExitMicroseconds: 600; ResidencyMicroseconds: 1800;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 2600; ResidencyMicroseconds: 7700;
     Flags: IntelIdleFlushesTlb));

  BroadwellStates: array[0..7] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 40; ResidencyMicroseconds: 100;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 133; ResidencyMicroseconds: 400;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C7s'; Hint: $32; ExitMicroseconds: 166; ResidencyMicroseconds: 500;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C8'; Hint: $40; ExitMicroseconds: 300; ResidencyMicroseconds: 900;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C9'; Hint: $50; ExitMicroseconds: 600; ResidencyMicroseconds: 1800;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 2600; ResidencyMicroseconds: 7700;
     Flags: IntelIdleFlushesTlb));

  SkylakeStates: array[0..7] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 2; ResidencyMicroseconds: 2;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C3'; Hint: $10; ExitMicroseconds: 70; ResidencyMicroseconds: 100;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 85; ResidencyMicroseconds: 200;
     Flags: IntelIdleFlushesTlb or IntelIdleBranchRestriction),
    (Name: 'C7s'; Hint: $33; ExitMicroseconds: 124; ResidencyMicroseconds: 800;
     Flags: IntelIdleFlushesTlb or IntelIdleBranchRestriction),
    (Name: 'C8'; Hint: $40; ExitMicroseconds: 200; ResidencyMicroseconds: 800;
     Flags: IntelIdleFlushesTlb or IntelIdleBranchRestriction),
    (Name: 'C9'; Hint: $50; ExitMicroseconds: 480; ResidencyMicroseconds: 5000;
     Flags: IntelIdleFlushesTlb or IntelIdleBranchRestriction),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 890; ResidencyMicroseconds: 5000;
     Flags: IntelIdleFlushesTlb or IntelIdleBranchRestriction));

  AlderLakeStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: IntelIdleUnusable),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 2; ResidencyMicroseconds: 4;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 220; ResidencyMicroseconds: 600;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C8'; Hint: $40; ExitMicroseconds: 280; ResidencyMicroseconds: 800;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 680; ResidencyMicroseconds: 2000;
     Flags: IntelIdleFlushesTlb));

  AlderLakeMobileStates: array[0..4] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: IntelIdleUnusable),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 2; ResidencyMicroseconds: 4;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 170; ResidencyMicroseconds: 500;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C8'; Hint: $40; ExitMicroseconds: 200; ResidencyMicroseconds: 600;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 230; ResidencyMicroseconds: 700;
     Flags: IntelIdleFlushesTlb));

  MeteorLakeMobileStates: array[0..2] of TIntelIdleEntry = (
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6'; Hint: $20; ExitMicroseconds: 140; ResidencyMicroseconds: 420;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 310; ResidencyMicroseconds: 930;
     Flags: IntelIdleFlushesTlb));

  PantherLakeStates: array[0..3] of TIntelIdleEntry = (
    (Name: 'C1'; Hint: $00; ExitMicroseconds: 1; ResidencyMicroseconds: 1;
     Flags: 0),
    (Name: 'C1E'; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 10;
     Flags: IntelIdleAlwaysEnabled),
    (Name: 'C6S'; Hint: $21; ExitMicroseconds: 300; ResidencyMicroseconds: 300;
     Flags: IntelIdleFlushesTlb),
    (Name: 'C10'; Hint: $60; ExitMicroseconds: 370; ResidencyMicroseconds: 2500;
     Flags: IntelIdleFlushesTlb));

implementation

end.
