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
  The calling processor's place on x86-64: CPUID, decoded by
  Kernel.CpuidTopology. Run on each processor as it starts.
}
unit Kernel.Arch.ProcessorTopology;

{$mode objfpc}

interface

uses
  Kernel.TopologyDefinitions;

procedure ArchReadProcessorTopology(out Raw: TRawProcessorTopology);

implementation

uses
  Kernel.Arch.Cpu,
  Kernel.CpuidTopology;

function QueryThisProcessor(Leaf, Subleaf: LongWord; Context: Pointer): TCpuidRegisters;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(Leaf, Subleaf, Registers);
  Result.Eax := Registers.Eax;
  Result.Ebx := Registers.Ebx;
  Result.Ecx := Registers.Ecx;
  Result.Edx := Registers.Edx;
end;

procedure ArchReadProcessorTopology(out Raw: TRawProcessorTopology);
begin
  DecodeCpuidTopology(@QueryThisProcessor, nil, Raw);
end;

end.
