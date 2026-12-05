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
  An x86 processor's place from what CPUID says, read on that processor.
  Pure: the leaves come through a routine, so the host checks it with
  the tables of real processors (tools/SchedulerPolicyTest).

  * Packages, cores and SMT siblings: the extended topology leaves 1Fh
    or 0Bh (each level gives how many bits of the x2APIC id lie below
    the next level: the SMT level's shift splits off the sibling
    number, the last level's the package); without them, leaf 1's
    logical processor count and leaf 4's (Intel) or 8000_0008h's (AMD)
    core count.
  * Caches: the deterministic cache leaf (4 on Intel, 8000_001Dh on
    AMD with topology extensions): each level's size and how many
    logical processors share it, which gives how many low bits of the
    APIC id the sharers differ in.
  * Hybrid processors (Intel, leaf 7 EDX bit 15): leaf 1Ah's core type,
    20h for an efficient (Atom) core, 40h for a performance core; with
    the hardware feedback interface (leaf 6 EAX bit 19) the processor's
    row in its table (EDX bits 16-31).
}
unit Kernel.CpuidTopology;

{$mode objfpc}

interface

uses
  Kernel.TopologyDefinitions;

type
  TCpuidRegisters = record
    Eax: LongWord;
    Ebx: LongWord;
    Ecx: LongWord;
    Edx: LongWord;
  end;

  { CPUID of Leaf and Subleaf on the processor described. }
  TCpuidQuery = function(Leaf, Subleaf: LongWord; Context: Pointer): TCpuidRegisters;

procedure DecodeCpuidTopology(Query: TCpuidQuery; Context: Pointer; out Raw: TRawProcessorTopology);

{ The smallest S with 2^S >= Count. }
function CeilingLog2(Count: LongWord): LongWord;

implementation

const
  AmdVendorEbx = $68747541; { 'Auth' }
  HygonVendorEbx = $6F677948; { 'Hygo' }
  LevelTypeSmt = 1;
  CoreTypeAtom = $20;
  CoreTypeCore = $40;

function CeilingLog2(Count: LongWord): LongWord;
begin
  Result := 0;
  while (Result < 32) and ((QWord(1) shl Result) < Count) do
    Inc(Result);
end;

procedure DecodeCaches(Query: TCpuidQuery; Context: Pointer; Leaf: LongWord; Id: LongWord;
  var Raw: TRawProcessorTopology);
var
  Subleaf: LongWord;
  R: TCpuidRegisters;
  CacheType: LongWord;
  Level: LongWord;
  Sharing: LongWord;
  Key: LongWord;
  SizeKiB: QWord;
begin
  for Subleaf := 0 to 15 do
  begin
    R := Query(Leaf, Subleaf, Context);
    CacheType := R.Eax and $1F;
    if CacheType = 0 then
      Break;
    { Instruction caches say nothing of where data is shared. }
    if CacheType = 2 then
      Continue;
    Level := (R.Eax shr 5) and 7;
    Sharing := ((R.Eax shr 14) and $FFF) + 1;
    Key := Id shr CeilingLog2(Sharing);
    SizeKiB := QWord(((R.Ebx shr 22) and $3FF) + 1) * QWord(((R.Ebx shr 12) and $3FF) + 1) *
      QWord((R.Ebx and $FFF) + 1) * QWord(R.Ecx + 1) div 1024;
    if Level = 2 then
    begin
      Raw.Level2Key := Key;
      Raw.Level2KiB := LongWord(SizeKiB);
    end
    else if Level = 3 then
    begin
      Raw.Level3Key := Key;
      Raw.Level3KiB := LongWord(SizeKiB);
    end;
  end;
end;

procedure DecodeCpuidTopology(Query: TCpuidQuery; Context: Pointer; out Raw: TRawProcessorTopology);
var
  MaximumLeaf: LongWord;
  MaximumExtended: LongWord;
  IsAmd: Boolean;
  R: TCpuidRegisters;
  TopologyLeaf: LongWord;
  Subleaf: LongWord;
  LevelType: LongWord;
  SmtShift: LongWord;
  PackageShift: LongWord;
  SmtCount: LongWord;
  Id: LongWord;
  Logical: LongWord;
  CoresPerPackage: LongWord;
  CoreType: LongWord;
begin
  ClearRawTopology(Raw);
  R := Query(0, 0, Context);
  MaximumLeaf := R.Eax;
  IsAmd := (R.Ebx = AmdVendorEbx) or (R.Ebx = HygonVendorEbx);
  MaximumExtended := Query($80000000, 0, Context).Eax;
  if MaximumExtended < $80000000 then
    MaximumExtended := 0;

  TopologyLeaf := 0;
  if (MaximumLeaf >= $1F) and (Query($1F, 0, Context).Ebx <> 0) then
    TopologyLeaf := $1F
  else if (MaximumLeaf >= $0B) and (Query($0B, 0, Context).Ebx <> 0) then
    TopologyLeaf := $0B;

  SmtShift := 0;
  PackageShift := 0;
  SmtCount := 1;
  if TopologyLeaf <> 0 then
  begin
    Id := Query(TopologyLeaf, 0, Context).Edx;
    for Subleaf := 0 to 7 do
    begin
      R := Query(TopologyLeaf, Subleaf, Context);
      LevelType := (R.Ecx shr 8) and $FF;
      if LevelType = 0 then
        Break;
      if LevelType = LevelTypeSmt then
      begin
        SmtShift := R.Eax and $1F;
        SmtCount := R.Ebx and $FFFF;
      end;
      PackageShift := R.Eax and $1F;
    end;
    Raw.Source := 'CPUID extended topology';
  end
  else
  begin
    R := Query(1, 0, Context);
    Id := R.Ebx shr 24;
    Logical := 1;
    if (R.Edx and (1 shl 28)) <> 0 then
      Logical := (R.Ebx shr 16) and $FF;
    if Logical = 0 then
      Logical := 1;
    CoresPerPackage := 1;
    if IsAmd and (MaximumExtended >= $80000008) then
      CoresPerPackage := (Query($80000008, 0, Context).Ecx and $FF) + 1
    else if not IsAmd and (MaximumLeaf >= 4) then
      CoresPerPackage := ((Query(4, 0, Context).Eax shr 26) and $3F) + 1;
    if CoresPerPackage > Logical then
      CoresPerPackage := Logical;
    PackageShift := CeilingLog2(Logical);
    SmtCount := Logical div CoresPerPackage;
    if IsAmd and (MaximumExtended >= $8000001E) then
      SmtCount := ((Query($8000001E, 0, Context).Ebx shr 8) and $FF) + 1;
    if SmtCount = 0 then
      SmtCount := 1;
    SmtShift := CeilingLog2(SmtCount);
    Raw.Source := 'CPUID leaf 1';
  end;

  Raw.HardwareId := Id;
  Raw.PackageKey := Id shr PackageShift;
  Raw.CoreKey := Id shr SmtShift;
  Raw.ThreadInCore := Id and ((LongWord(1) shl SmtShift) - 1);
  if SmtCount = 0 then
    SmtCount := 1;
  Raw.ThreadsPerCore := SmtCount;

  if IsAmd and (MaximumExtended >= $8000001D) and
     ((Query($80000001, 0, Context).Ecx and (1 shl 22)) <> 0) then
    DecodeCaches(Query, Context, $8000001D, Id, Raw)
  else if MaximumLeaf >= 4 then
    DecodeCaches(Query, Context, 4, Id, Raw);

  { The hardware feedback interface's row of this processor. }
  if MaximumLeaf >= 6 then
  begin
    R := Query(6, 0, Context);
    if ((R.Eax and (1 shl 19)) <> 0) and ((R.Edx and 1) <> 0) then
      Raw.FeedbackRow := R.Edx shr 16;
  end;

  if (MaximumLeaf >= $1A) and ((Query(7, 0, Context).Edx and (1 shl 15)) <> 0) then
  begin
    CoreType := Query($1A, 0, Context).Eax shr 24;
    if CoreType = CoreTypeAtom then
      Raw.CoreType := CoreTypeEfficient
    else if CoreType = CoreTypeCore then
      Raw.CoreType := CoreTypePerformance;
  end;
end;

end.
