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
  (gen12_sseu_info_init), gt/intel_gt_clock_utils.c
  (gen11_read_clock_frequency) and i915_query.c (query_topology_info):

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
  The Gen12 GT's shape from its fuses (docs/architecture/intel-graphics.md, "The i915
  interface served"): one slice of up to six dual subslices (DSS), each
  with sixteen EUs enabled in pairs (GEN11_EU_DISABLE: a bit per pair,
  the same for every DSS), as Mesa asks for it with
  DRM_I915_QUERY_TOPOLOGY_INFO; and the command streamer's timestamp
  frequency (I915_PARAM_CS_TIMESTAMP_FREQUENCY) from the crystal clock in
  RPM_CONFIG0 or the divider in TIMESTAMP_OVERRIDE. Pure: tested on the
  host.
}
unit Drivers.IntelGtTopology;

{$mode objfpc}

interface

const
  Gen12MaximumSlices = 1;
  Gen12MaximumSubslices = 6;
  Gen12MaximumEusPerSubslice = 16;

type
  TIntelGtTopology = record
    SliceMask: LongWord;
    SubsliceMask: LongWord;
    { The EUs of each enabled DSS (bit N: EU N). }
    EuMask: LongWord;
    SubsliceCount: LongWord;
    EuTotal: LongWord;
  end;

procedure DecodeGtTopology(DssEnable, EuDisable: LongWord; out Topology: TIntelGtTopology);
{ The bytes of the topology query's answer (TDrmI915QueryTopologyInfo and
  its masks). }
function TopologyQueryBytes: LongWord;
{ Writes the answer into Buffer (TopologyQueryBytes long). }
procedure BuildTopologyQuery(const Topology: TIntelGtTopology; Buffer: PByte);
{ The timestamp frequency in Hz (0 if the crystal is not known). }
function DecodeTimestampFrequency(RpmConfig0, CtcMode, TimestampOverride: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Abi.Graphics;

const
  EuDisableMask = $FF;
  SubsliceStride = (Gen12MaximumSubslices + 7) div 8;
  EuStride = (Gen12MaximumEusPerSubslice + 7) div 8;
  SliceBytes = (Gen12MaximumSlices + 7) div 8;
  SubsliceOffset = SliceBytes;
  EuOffset = SubsliceOffset + Gen12MaximumSlices * SubsliceStride;
  DataBytes = EuOffset + Gen12MaximumSlices * Gen12MaximumSubslices * EuStride;

function CountBits(Value: LongWord): LongWord;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, Value and 1);
    Value := Value shr 1;
  end;
end;

procedure DecodeGtTopology(DssEnable, EuDisable: LongWord; out Topology: TIntelGtTopology);
var
  Pairs: LongWord;
  Pair: LongWord;
begin
  Topology.SliceMask := 1;
  Topology.SubsliceMask := DssEnable and ((LongWord(1) shl Gen12MaximumSubslices) - 1);
  Pairs := not EuDisable and EuDisableMask;
  Topology.EuMask := 0;
  for Pair := 0 to Gen12MaximumEusPerSubslice div 2 - 1 do
    if (Pairs and (LongWord(1) shl Pair)) <> 0 then
      Topology.EuMask := Topology.EuMask or (LongWord(3) shl (Pair * 2));
  Topology.SubsliceCount := CountBits(Topology.SubsliceMask);
  Topology.EuTotal := Topology.SubsliceCount * CountBits(Topology.EuMask);
end;

function TopologyQueryBytes: LongWord;
begin
  Result := SizeOf(TDrmI915QueryTopologyInfo) + DataBytes;
end;

procedure BuildTopologyQuery(const Topology: TIntelGtTopology; Buffer: PByte);
var
  Header: ^TDrmI915QueryTopologyInfo;
  Data: PByte;
  Subslice: LongInt;
  Entry: PByte;
begin
  ZeroMemory(Buffer, TopologyQueryBytes);
  Header := Pointer(Buffer);
  Header^.MaxSlices := Gen12MaximumSlices;
  Header^.MaxSubslices := Gen12MaximumSubslices;
  Header^.MaxEusPerSubslice := Gen12MaximumEusPerSubslice;
  Header^.SubsliceOffset := SubsliceOffset;
  Header^.SubsliceStride := SubsliceStride;
  Header^.EuOffset := EuOffset;
  Header^.EuStride := EuStride;
  Data := Buffer + SizeOf(TDrmI915QueryTopologyInfo);
  Data[0] := Topology.SliceMask;
  Data[SubsliceOffset] := Topology.SubsliceMask;
  for Subslice := 0 to Gen12MaximumSubslices - 1 do
    if (Topology.SubsliceMask and (LongWord(1) shl Subslice)) <> 0 then
    begin
      Entry := Data + EuOffset + Subslice * EuStride;
      Entry[0] := Topology.EuMask and $FF;
      Entry[1] := (Topology.EuMask shr 8) and $FF;
    end;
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
  Base: LongWord;
  Fraction: LongWord;
begin
  if (CtcMode and 1) <> 0 then
  begin
    { The divider: whole megahertz plus a fraction of one. }
    Base := ((TimestampOverride and $3FF) + 1) * 1000000;
    Fraction := 1000000 div (((TimestampOverride shr 12) and $F) + 1);
    Exit(Base + Fraction);
  end;
  Crystal := (RpmConfig0 shr CrystalShift) and CrystalMask;
  if Crystal > High(Crystals) then
    Exit(0);
  Result := Crystals[Crystal] shr (3 - ((RpmConfig0 shr CtcShiftShift) and CtcShiftMask));
end;

end.
