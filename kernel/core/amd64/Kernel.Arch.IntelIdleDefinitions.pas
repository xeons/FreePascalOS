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
  What the per-model idle state tables of Intel processors are made of
  (the facts of Linux's intel_idle, drivers/idle/intel_idle.c): a
  state's name, MWAIT hint, exit latency and target residency in
  microseconds and its flags; a processor kind's table and the
  start-up settings that go with it; and the models that use each.

  The tables themselves are in Kernel.Arch.IntelIdleClientTables,
  Kernel.Arch.IntelIdleAtomTables and Kernel.Arch.IntelIdleServerTables,
  the models in Kernel.Arch.IntelIdleModels. Plain data, built by the
  host test too (tools/IntelIdleTest).
}
unit Kernel.Arch.IntelIdleDefinitions;

{$mode objfpc}

interface

const
  { TIntelIdleEntry.Flags. }
  { The state flushes the TLB (told, not acted on: nothing here
    shortens a shootdown for it). }
  IntelIdleFlushesTlb = $01;
  { Used even where the firmware's _CST does not list its hint (models
    that check their table against _CST). }
  IntelIdleAlwaysEnabled = $02;
  { Not used at all: on Alder Lake C1 is either C1E (promotion on) or
    C1E is C1 (promotion off), so the table keeps C1E only; Sky Lake
    H's C8 and C9 where PC10 is allowed; the PC6-only states where PC6
    is off. }
  IntelIdleUnusable = $04;
  { Linux enters it with interrupts on; this kernel always enters
    MWAIT that way (STI just before it). }
  IntelIdleInterruptsOn = $08;
  { Linux turns IBRS off across it where the kernel runs with IBRS;
    this kernel does not use IBRS. }
  IntelIdleBranchRestriction = $10;
  { Linux clears the large extended state (AMX tiles) first, which
    would keep the core out of C6; this kernel does not enable AMX. }
  IntelIdleClearsExtendedState = $20;
  { The firmware's hint matches with any sub-state (the low four
    bits), for models whose _CST and table spell C6 differently. }
  IntelIdlePartialHintMatch = $40;

  { TIntelIdleProcessor.Attributes. }
  { Clear C1E promotion (MSR_IA32_POWER_CTL bit 1) on every processor:
    C1 stays C1, C1E is asked for by its own hint. }
  IntelIdleNoC1EPromotion = $01;
  { Check the table against the firmware's _CST: a state whose hint
    _CST does not list is off (unless always enabled). }
  IntelIdleChecksFirmware = $02;
  { The processor can demote C6 requests to C1 (Linux's sysfs switch;
    told, not changed here). }
  IntelIdleC1Demotion = $04;

  { Auto-demotion enables in MSR_PKG_CST_CONFIG_CONTROL (E2h) that
    TIntelIdleProcessor.AutoDemotionBits clears. }
  NehalemC3AutoDemotion = QWord(1) shl 25;
  NehalemC1AutoDemotion = QWord(1) shl 26;
  LincroftC6AutoDemotion = QWord(1) shl 25;

  { The most entries a table has. }
  MaximumIntelIdleEntries = 10;

type
  TIntelIdleEntry = record
    { Linux's name of the state ("C6S", "C10"). }
    Name: PChar;
    { MWAIT's EAX: C-state in bits 4-7 (0 is C1), sub-state in 0-3. }
    Hint: LongWord;
    ExitMicroseconds: LongWord;
    ResidencyMicroseconds: LongWord;
    { IntelIdle* entry flags. }
    Flags: LongWord;
  end;
  PIntelIdleEntry = ^TIntelIdleEntry;

  { A table changed at start-up from what the machine reports (Linux's
    *_idle_state_table_update and the like), by model. }
  TIntelIdleUpdate = (
    IntelIdleNoUpdate,
    { Ivy Bridge EP/EX (Ivy Town): another table on three or four
      packages, and on five or more. }
    IntelIdleIvyTownPackages,
    { Goldmont, Goldmont Plus: the package C-state IRTL MSRs give the
      latency (and residency) of C6 to C10 where set. }
    IntelIdleBroxtonResponseLimits,
    { Sky Lake S/H (5Eh): C8 and C9 left out where PC10 is the package
      limit and SGX is off. }
    IntelIdleSkylakeDesktop,
    { Sky Lake / Cascade Lake Xeon: core C6 figures where the package
      C-state limit stops short of PC6. }
    IntelIdleSkylakeServer,
    { Sapphire and Emerald Rapids: as Sky Lake Xeon, other figures. }
    IntelIdleSapphireRapids,
    { Bay Trail, Cherry Trail: the C6 and module C6 demotion policies
      turned off (once, MSRs 668h and 669h). }
    IntelIdleBayCherryTrailDemotion,
    { Granite Rapids, Sierra Forest, Clearwater Forest: the last state
      (there only for package C6) is dropped where PC6 is off. }
    IntelIdlePackageC6Redundant);

  { One kind of processor (Linux's struct idle_cpu). }
  TIntelIdleProcessor = record
    { The table, or nil: the firmware's _CST gives the states. }
    Entries: PIntelIdleEntry;
    Count: LongWord;
    AutoDemotionBits: QWord;
    { IntelIdle* attribute flags. }
    Attributes: LongWord;
  end;
  PIntelIdleProcessor = ^TIntelIdleProcessor;

  { A family 6 model and its kind. }
  TIntelIdleModel = record
    Model: LongWord;
    Processor: PIntelIdleProcessor;
    Update: TIntelIdleUpdate;
  end;
  PIntelIdleModel = ^TIntelIdleModel;

implementation

end.
