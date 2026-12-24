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
  The idle states of Intel processors whose MWAIT hints and exit
  latencies are known by model, as Linux's intel_idle has them
  (drivers/idle/intel_idle.c): where a model has a table, it is used
  instead of the states guessed from CPUID leaf 5, and ACPI's _CST is
  not used.

  Goldmont and Goldmont Plus (Apollo Lake, Gemini Lake: the Celeron
  N4020 of the Asus E210MA), intel_idle's bxt_cstates: MWAIT 01h C1E,
  20h C6, 31h C7s, 40h C8, 50h C9 and 60h C10, whose exit takes up to
  10 ms. The processor's Interrupt Response Time Limit MSRs (package
  C6 to C10), where set, give the latency of their state and the
  target residency both (bxt_idle_state_table_update). Linux's C1 is
  MWAIT 00h; here state 0 stays HLT, the same C1.

  Only the hints whose C-state has sub-states in CPUID leaf 5 are used
  (intel_idle_verify_cstate).
}
unit Kernel.Arch.IntelIdleTables;

{$mode objfpc}

interface

type
  TIntelIdleEntry = record
    Name: PChar;
    { The C-state number maxcstate= compares (C7s is 7). }
    Number: LongWord;
    Hint: LongWord;
    ExitMicroseconds: LongWord;
    ResidencyMicroseconds: LongWord;
    { The IRTL MSR that overrides both, or 0. }
    LatencyRegister: LongWord;
  end;
  PIntelIdleEntry = ^TIntelIdleEntry;

{ This processor's table: True with its entries and their count if it
  has one. }
function FindIntelIdleTable(out Entries: PIntelIdleEntry; out Count: Integer): Boolean;

{ The entry's exit latency in microseconds: from its IRTL MSR where
  that is set, else the table's. Residency is the same where the MSR
  gives it. }
procedure IntelIdleEntryLatency(constref Entry: TIntelIdleEntry;
  out ExitMicroseconds, ResidencyMicroseconds: QWord);

{ An Interrupt Response Time Limit MSR's value in microseconds (0: not
  set). }
function IrtlToMicroseconds(Value: QWord): QWord;

implementation

uses
  Kernel.Arch.Cpu;

const
  { "GenuineIntel" }
  IntelEbx = $756E6547;
  IntelEdx = $49656E69;
  IntelEcx = $6C65746E;

  ModelGoldmont = $5C;
  ModelGoldmontPlus = $7A;

  PackageC6Irtl = $60B;
  PackageC7Irtl = $60C;
  PackageC8Irtl = $633;
  PackageC9Irtl = $634;
  PackageC10Irtl = $635;

  GoldmontStates: array[0..5] of TIntelIdleEntry = (
    (Name: 'C1E (MWAIT)'; Number: 1; Hint: $01; ExitMicroseconds: 10; ResidencyMicroseconds: 20;
     LatencyRegister: 0),
    (Name: 'C6 (MWAIT)'; Number: 6; Hint: $20; ExitMicroseconds: 133; ResidencyMicroseconds: 133;
     LatencyRegister: PackageC6Irtl),
    (Name: 'C7s (MWAIT)'; Number: 7; Hint: $31; ExitMicroseconds: 155; ResidencyMicroseconds: 155;
     LatencyRegister: PackageC7Irtl),
    (Name: 'C8 (MWAIT)'; Number: 8; Hint: $40; ExitMicroseconds: 1000; ResidencyMicroseconds: 1000;
     LatencyRegister: PackageC8Irtl),
    (Name: 'C9 (MWAIT)'; Number: 9; Hint: $50; ExitMicroseconds: 2000; ResidencyMicroseconds: 2000;
     LatencyRegister: PackageC9Irtl),
    (Name: 'C10 (MWAIT)'; Number: 10; Hint: $60; ExitMicroseconds: 10000; ResidencyMicroseconds: 10000;
     LatencyRegister: PackageC10Irtl));

  { IRTL time units (bits 10-12), in nanoseconds. }
  IrtlUnitNanoseconds: array[0..7] of QWord = (1, 32, 1024, 32768, 1048576, 33554432, 0, 0);

function IrtlToMicroseconds(Value: QWord): QWord;
begin
  if Value = 0 then
    Exit(0);
  Result := (Value and $3FF) * IrtlUnitNanoseconds[(Value shr 10) and 7] div 1000;
end;

function FindIntelIdleTable(out Entries: PIntelIdleEntry; out Count: Integer): Boolean;
var
  Registers: TCpuidResult;
  Family: LongWord;
  Model: LongWord;
begin
  Entries := nil;
  Count := 0;
  ExecuteCpuid(0, 0, Registers);
  if (Registers.Ebx <> IntelEbx) or (Registers.Edx <> IntelEdx) or (Registers.Ecx <> IntelEcx) then
    Exit(False);
  ExecuteCpuid(1, 0, Registers);
  Family := (Registers.Eax shr 8) and $F;
  Model := (Registers.Eax shr 4) and $F;
  if (Family = 6) or (Family = 15) then
    Model := Model or (((Registers.Eax shr 16) and $F) shl 4);
  Result := (Family = 6) and ((Model = ModelGoldmont) or (Model = ModelGoldmontPlus));
  if Result then
  begin
    Entries := @GoldmontStates[0];
    Count := Length(GoldmontStates);
  end;
end;

procedure IntelIdleEntryLatency(constref Entry: TIntelIdleEntry;
  out ExitMicroseconds, ResidencyMicroseconds: QWord);
var
  FromRegister: QWord;
begin
  ExitMicroseconds := Entry.ExitMicroseconds;
  ResidencyMicroseconds := Entry.ResidencyMicroseconds;
  if Entry.LatencyRegister = 0 then
    Exit;
  FromRegister := IrtlToMicroseconds(ReadModelSpecificRegister(Entry.LatencyRegister));
  if FromRegister <> 0 then
  begin
    ExitMicroseconds := FromRegister;
    ResidencyMicroseconds := FromRegister;
  end;
end;

end.
