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
  What a processor says of where it sits, as the architecture reads it
  on that processor (Kernel.Arch.ProcessorTopology: CPUID on x86-64, the
  device tree on AArch64). The keys are the hardware's own numbers -
  equal for processors that share the package, core or cache - which
  Kernel.ProcessorTopology turns into small ids.
}
unit Kernel.TopologyDefinitions;

{$mode objfpc}

interface

const
  { A key or value the hardware did not give. }
  TopologyNotKnown = $FFFFFFFF;

  { TRawProcessorTopology.CoreType (as the ABI's ProcessorCoreType*). }
  CoreTypeUnknown = 0;
  CoreTypePerformance = 1;
  CoreTypeEfficient = 2;

type
  TRawProcessorTopology = record
    HardwareId: LongWord;
    PackageKey: LongWord;
    CoreKey: LongWord;
    ThreadInCore: LongWord;
    { Hardware threads per core (1 without SMT). }
    ThreadsPerCore: LongWord;
    Level2Key: LongWord;
    Level3Key: LongWord;
    Level2KiB: LongWord;
    Level3KiB: LongWord;
    CoreType: LongWord;
    { Relative speed the firmware gives (the device tree's
      capacity-dmips-mhz), 0 if none. }
    CapacityHint: LongWord;
    { The memory node the firmware gives with the processor (the device
      tree's numa-node-id), TopologyNotKnown if none. }
    NodeHint: LongWord;
    { Its row in the hardware feedback table (Intel HFI, CPUID 6 EDX
      bits 16-31), TopologyNotKnown without one. }
    FeedbackRow: LongWord;
    { Where the layout came from, for the boot log. }
    Source: PChar;
  end;

procedure ClearRawTopology(out Raw: TRawProcessorTopology);

implementation

procedure ClearRawTopology(out Raw: TRawProcessorTopology);
begin
  Raw.HardwareId := TopologyNotKnown;
  Raw.PackageKey := 0;
  Raw.CoreKey := TopologyNotKnown;
  Raw.ThreadInCore := 0;
  Raw.ThreadsPerCore := 1;
  Raw.Level2Key := TopologyNotKnown;
  Raw.Level3Key := TopologyNotKnown;
  Raw.Level2KiB := 0;
  Raw.Level3KiB := 0;
  Raw.CoreType := CoreTypeUnknown;
  Raw.CapacityHint := 0;
  Raw.NodeHint := TopologyNotKnown;
  Raw.FeedbackRow := TopologyNotKnown;
  Raw.Source := 'none';
end;

end.
