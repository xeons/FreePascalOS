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

  The decoding follows Linux's drivers/gpu/drm/i915/gt/intel_sseu.c
  (gen12_sseu_info_init, gen9_sseu_info_init, intel_sseu_make_rpcs),
  gt/intel_gt_clock_utils.c (gen11_read_clock_frequency,
  gen9_read_clock_frequency) and i915_query.c (query_topology_info):

  Copyright 2019 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The GT's shape from its fuses (docs/architecture/intel-graphics.md, "The
  i915 interface served"; intel-graphics-gen9.md, "The GT"):

  - Gen12: one slice of up to six dual subslices (DSS), each with sixteen
    EUs enabled in pairs (GEN11_EU_DISABLE: a bit per pair, the same for
    every DSS);
  - Gen9 LP: one slice of up to three subslices (GEN8_FUSE2's disable
    field), each with up to eight EUs (GEN9_EU_DISABLE(0), a byte per
    subslice); with all three subslices the EUs are pooled (min_eu_in_pool
    by which subslice is fused off).

  The masks are what Mesa asks for with DRM_I915_QUERY_TOPOLOGY_INFO; the
  render context's power clock state (RPCS) follows from them; and the
  command streamer's timestamp frequency (I915_PARAM_CS_TIMESTAMP_FREQUENCY)
  comes from the crystal clock or the divider in TIMESTAMP_OVERRIDE.
  Pure: tested on the host.
}
unit Drivers.IntelGtTopology;

{$mode objfpc}

interface

const
  Gen12MaximumSlices = 1;
  Gen12MaximumSubslices = 6;
  Gen12MaximumEusPerSubslice = 16;
  Gen9LowPowerMaximumSlices = 1;
  Gen9LowPowerMaximumSubslices = 3;
  Gen9MaximumEusPerSubslice = 8;
  MaximumTopologySubslices = 8;

type
  TIntelGtTopology = record
    MaxSlices: LongWord;
    MaxSubslices: LongWord;
    MaxEusPerSubslice: LongWord;
    SliceMask: LongWord;
    SubsliceMask: LongWord;
    { The EUs of each enabled DSS (bit N: EU N): Gen12's are all alike. }
    EuMask: LongWord;
    { Each subslice's EUs (both generations). }
    SubsliceEuMasks: array[0..MaximumTopologySubslices - 1] of LongWord;
    SubsliceCount: LongWord;
    EuTotal: LongWord;
    { Gen9: the EUs per subslice rounded up, subslice and EU power gating,
      the pooled EUs. }
    EuPerSubslice: LongWord;
    HasSubslicePowerGating: Boolean;
    HasEuPowerGating: Boolean;
    HasPooledEu: Boolean;
    MinEuInPool: LongWord;
  end;

procedure DecodeGtTopology(DssEnable, EuDisable: LongWord; out Topology: TIntelGtTopology);
{ Gen9 LP: GEN8_FUSE2 and GEN9_EU_DISABLE(0). }
procedure DecodeGen9LowPowerTopology(Fuse2, EuDisable: LongWord; out Topology: TIntelGtTopology);
{ The bytes of the topology query's answer (TDrmI915QueryTopologyInfo and
  its masks). }
function TopologyQueryBytes(const Topology: TIntelGtTopology): LongWord;
{ Writes the answer into Buffer (TopologyQueryBytes long). }
procedure BuildTopologyQuery(const Topology: TIntelGtTopology; Buffer: PByte);
{ The timestamp frequency in Hz (0 if the crystal is not known). }
function DecodeTimestampFrequency(RpmConfig0, CtcMode, TimestampOverride: LongWord): LongWord;
{ Gen9 LP: from CTC_MODE (the 19.2 MHz crystal, or the divider). }
function DecodeGen9TimestampFrequency(CtcMode, TimestampOverride: LongWord): LongWord;
{ intel_sseu_make_rpcs for Gen9 with the device's whole shape requested. }
function Gen9RenderPowerClockState(const Topology: TIntelGtTopology): LongWord;

implementation

uses
  Runtime.Memory,
  Abi.Graphics;

const
  EuDisableMask = $FF;
  { GEN8_FUSE2: GEN8_F2_S_ENA_MASK (27:25), GEN9_F2_SS_DIS_MASK (23:20). }
  Fuse2SliceEnableShift = 25;
  Fuse2SliceEnableMask = $7;
  Fuse2SubsliceDisableShift = 20;
  Fuse2SubsliceDisableMask = $F;
  { GEN8_R_PWR_CLK_STATE. }
  RpcsEnable = LongWord(1) shl 31;
  RpcsSubsliceCountEnable = 1 shl 11;
  RpcsSubsliceCountShift = 8;
  RpcsSubsliceCountMask = $7 shl RpcsSubsliceCountShift;
  RpcsEuMaximumShift = 4;
  RpcsEuMaximumMask = $F shl RpcsEuMaximumShift;
  RpcsEuMinimumShift = 0;
  RpcsEuMinimumMask = $F;

function CountBits(Value: LongWord): LongWord;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, Value and 1);
    Value := Value shr 1;
  end;
end;

function Stride(Count: LongWord): LongInt;
begin
  Result := LongInt((Count + 7) div 8);
end;

procedure DecodeGtTopology(DssEnable, EuDisable: LongWord; out Topology: TIntelGtTopology);
var
  Pairs: LongWord;
  Pair: LongWord;
  Subslice: LongWord;
begin
  ZeroMemory(@Topology, SizeOf(Topology));
  Topology.MaxSlices := Gen12MaximumSlices;
  Topology.MaxSubslices := Gen12MaximumSubslices;
  Topology.MaxEusPerSubslice := Gen12MaximumEusPerSubslice;
  Topology.SliceMask := 1;
  Topology.SubsliceMask := DssEnable and ((LongWord(1) shl Gen12MaximumSubslices) - 1);
  Pairs := not EuDisable and EuDisableMask;
  for Pair := 0 to Gen12MaximumEusPerSubslice div 2 - 1 do
    if (Pairs and (LongWord(1) shl Pair)) <> 0 then
      Topology.EuMask := Topology.EuMask or (LongWord(3) shl (Pair * 2));
  for Subslice := 0 to Gen12MaximumSubslices - 1 do
    if (Topology.SubsliceMask and (LongWord(1) shl Subslice)) <> 0 then
      Topology.SubsliceEuMasks[Subslice] := Topology.EuMask;
  Topology.SubsliceCount := CountBits(Topology.SubsliceMask);
  Topology.EuTotal := Topology.SubsliceCount * CountBits(Topology.EuMask);
end;

procedure DecodeGen9LowPowerTopology(Fuse2, EuDisable: LongWord; out Topology: TIntelGtTopology);
var
  Subslice: LongWord;
  Disabled: LongWord;

  function SubsliceDisabled(Index: LongWord): Boolean;
  begin
    Result := (Topology.SubsliceMask and (LongWord(1) shl Index)) = 0;
  end;

begin
  ZeroMemory(@Topology, SizeOf(Topology));
  Topology.MaxSlices := Gen9LowPowerMaximumSlices;
  Topology.MaxSubslices := Gen9LowPowerMaximumSubslices;
  Topology.MaxEusPerSubslice := Gen9MaximumEusPerSubslice;
  Topology.SliceMask := (Fuse2 shr Fuse2SliceEnableShift) and Fuse2SliceEnableMask;
  { The subslice disable field applies to each enabled slice; only slice
    0 exists here. }
  if (Topology.SliceMask and 1) <> 0 then
  begin
    Topology.SubsliceMask := ((LongWord(1) shl Gen9LowPowerMaximumSubslices) - 1) and
      not ((Fuse2 shr Fuse2SubsliceDisableShift) and Fuse2SubsliceDisableMask);
    for Subslice := 0 to Gen9LowPowerMaximumSubslices - 1 do
    begin
      if SubsliceDisabled(Subslice) then
        Continue;
      Disabled := (EuDisable shr (Subslice * 8)) and EuDisableMask;
      Topology.SubsliceEuMasks[Subslice] := not Disabled and EuDisableMask;
      Inc(Topology.EuTotal, CountBits(Topology.SubsliceEuMasks[Subslice]));
    end;
  end;
  Topology.SubsliceCount := CountBits(Topology.SubsliceMask);
  if Topology.SubsliceCount > 0 then
    Topology.EuPerSubslice := (Topology.EuTotal + Topology.SubsliceCount - 1) div Topology.SubsliceCount;
  { The first enabled subslice's, for the log. }
  for Subslice := 0 to Gen9LowPowerMaximumSubslices - 1 do
    if not SubsliceDisabled(Subslice) then
    begin
      Topology.EuMask := Topology.SubsliceEuMasks[Subslice];
      Break;
    end;
  Topology.HasSubslicePowerGating := Topology.SubsliceCount > 1;
  Topology.HasEuPowerGating := Topology.EuPerSubslice > 2;
  Topology.HasPooledEu := CountBits(Topology.SubsliceMask) = 3;
  if Topology.HasPooledEu then
  begin
    if SubsliceDisabled(2) or SubsliceDisabled(0) then
      Topology.MinEuInPool := 3
    else if SubsliceDisabled(1) then
      Topology.MinEuInPool := 6
    else
      Topology.MinEuInPool := 9;
  end;
end;

function TopologyQueryBytes(const Topology: TIntelGtTopology): LongWord;
begin
  Result := SizeOf(TDrmI915QueryTopologyInfo) + 1 + Topology.MaxSlices * LongWord(Stride(Topology.MaxSubslices)) +
    Topology.MaxSlices * Topology.MaxSubslices * LongWord(Stride(Topology.MaxEusPerSubslice));
end;

procedure BuildTopologyQuery(const Topology: TIntelGtTopology; Buffer: PByte);
var
  Header: ^TDrmI915QueryTopologyInfo;
  Data: PByte;
  Subslice: LongInt;
  Entry: PByte;
  Index: LongInt;
  SubsliceStride: LongInt;
  EuStride: LongInt;
  EuOffset: LongInt;
begin
  ZeroMemory(Buffer, TopologyQueryBytes(Topology));
  SubsliceStride := Stride(Topology.MaxSubslices);
  EuStride := Stride(Topology.MaxEusPerSubslice);
  { The slice mask is one byte (sizeof(sseu->slice_mask)). }
  EuOffset := 1 + LongInt(Topology.MaxSlices) * SubsliceStride;
  Header := Pointer(Buffer);
  Header^.MaxSlices := Topology.MaxSlices;
  Header^.MaxSubslices := Topology.MaxSubslices;
  Header^.MaxEusPerSubslice := Topology.MaxEusPerSubslice;
  Header^.SubsliceOffset := 1;
  Header^.SubsliceStride := SubsliceStride;
  Header^.EuOffset := EuOffset;
  Header^.EuStride := EuStride;
  Data := Buffer + SizeOf(TDrmI915QueryTopologyInfo);
  Data[0] := Topology.SliceMask;
  for Index := 0 to SubsliceStride - 1 do
    Data[1 + Index] := (Topology.SubsliceMask shr (Index * 8)) and $FF;
  for Subslice := 0 to LongInt(Topology.MaxSubslices) - 1 do
    if (Topology.SubsliceMask and (LongWord(1) shl Subslice)) <> 0 then
    begin
      Entry := Data + EuOffset + Subslice * EuStride;
      for Index := 0 to EuStride - 1 do
        Entry[Index] := (Topology.SubsliceEuMasks[Subslice] shr (Index * 8)) and $FF;
    end;
end;

function ReferenceTimestampFrequency(TimestampOverride: LongWord): LongWord;
var
  Base: LongWord;
  Fraction: LongWord;
begin
  { read_reference_ts_freq: whole megahertz plus a fraction of one. }
  Base := ((TimestampOverride and $3FF) + 1) * 1000000;
  Fraction := 1000000 div (((TimestampOverride shr 12) and $F) + 1);
  Result := Base + Fraction;
end;

function DecodeTimestampFrequency(RpmConfig0, CtcMode, TimestampOverride: LongWord): LongWord;
const
  CrystalShift = 3;
  CrystalMask = $7;
  CtcShiftShift = 1;
  CtcShiftMask = $3;
  Crystals: array[0..3] of LongWord = (24000000, 19200000, 38400000, 25000000);
var
  Crystal: LongWord;
begin
  if (CtcMode and 1) <> 0 then
    Exit(ReferenceTimestampFrequency(TimestampOverride));
  Crystal := (RpmConfig0 shr CrystalShift) and CrystalMask;
  if Crystal > High(Crystals) then
    Exit(0);
  Result := Crystals[Crystal] shr (3 - ((RpmConfig0 shr CtcShiftShift) and CtcShiftMask));
end;

function DecodeGen9TimestampFrequency(CtcMode, TimestampOverride: LongWord): LongWord;
const
  { CTC_SOURCE_DIVIDE_LOGIC (bit 0); CTC_SHIFT_PARAMETER_MASK (2:1). }
  CtcSourceDivideLogic = 1;
  CtcShiftShift = 1;
  CtcShiftMask = $3;
  Gen9LowPowerCrystal = 19200000;
begin
  if (CtcMode and CtcSourceDivideLogic) <> 0 then
    Exit(ReferenceTimestampFrequency(TimestampOverride));
  Result := Gen9LowPowerCrystal shr (3 - ((CtcMode shr CtcShiftShift) and CtcShiftMask));
end;

function Gen9RenderPowerClockState(const Topology: TIntelGtTopology): LongWord;
begin
  { No slice power gating on Gen9 LP (one slice); the request is the
    whole device: every subslice, max_eus_per_subslice EUs at least and at
    most. }
  Result := 0;
  if Topology.HasSubslicePowerGating then
    Result := Result or RpcsEnable or RpcsSubsliceCountEnable or
      ((CountBits(Topology.SubsliceMask) shl RpcsSubsliceCountShift) and RpcsSubsliceCountMask);
  if Topology.HasEuPowerGating then
    Result := Result or ((Topology.MaxEusPerSubslice shl RpcsEuMinimumShift) and RpcsEuMinimumMask) or
      ((Topology.MaxEusPerSubslice shl RpcsEuMaximumShift) and RpcsEuMaximumMask) or RpcsEnable;
end;

end.
