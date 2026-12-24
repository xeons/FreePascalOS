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

  The device IDs and platform facts follow Linux's
  include/drm/intel/pciids.h, drivers/gpu/drm/i915/i915_pci.c and
  display/intel_pch.c (the south bridges):

  Copyright 2013 Intel Corporation
  All Rights Reserved.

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
  Which Intel graphics devices the driver takes (docs/architecture/intel-graphics.md, "The
  Intel driver"): Tiger Lake (graphics 12, display 12) and Alder Lake-P
  with its relatives that Linux describes with the same adl_p_info
  (Alder Lake-N, Raptor Lake-P and -U; graphics 12, display 13); and the
  Gen9 LP chips (docs/architecture/intel-graphics-gen9.md): Broxton /
  Apollo Lake (bxt_info, display 9) and Gemini Lake (glk_info, display
  10), GEN9_LP_FEATURES: no LLC, a separate eDP transcoder, three pipes
  and ports A to C, no GuC by default. Pure: the host tests use it too.
}
unit Drivers.IntelPlatforms;

{$mode objfpc}

interface

type
  TIntelPlatform = (IntelPlatformNone, IntelPlatformTigerLake, IntelPlatformAlderLakeP, IntelPlatformAlderLakeN,
    IntelPlatformRaptorLakeP, IntelPlatformRaptorLakeU, IntelPlatformBroxton, IntelPlatformGeminiLake);

  TIntelPlatformFacts = record
    Platform: TIntelPlatform;
    Name: PChar;
    GraphicsVersion: LongInt;
    DisplayVersion: LongInt;
    { GT1 or GT2 (Tiger Lake's two sizes; Alder Lake reports 2; Linux
      gives the Gen9 LP chips none: 0). }
    GtLevel: LongInt;
    { The GPU shares the processor's last-level cache (has_llc): not on
      Gen9 LP, whose buffers are snooped or written through WC. }
    HasLlc: Boolean;
    { Gen9 LP: GEN9_LP_FEATURES' platform (IS_GEN9_LP). }
    IsGen9LowPower: Boolean;
    { Display 9 to 11: the eDP transcoder beside A to C (TRANSCODER_EDP,
      fed by the pipe its DDI function names). }
    HasEdpTranscoder: Boolean;
    PipeCount: LongInt;
    { The DDI ports (A = 0 ...) that exist: BXT/GLK A to C. }
    PortMask: LongWord;
    { The DMC's largest payload (intel_dmc.c's *_DMC_MAX_FW_SIZE). }
    DmcMaximumBytes: LongWord;
    { The display scans tiled buffers through a display page table
      (display version 13). }
    HasDisplayPageTable: Boolean;
    { The DMC firmware files, newest naming first (Io.Firmware names). }
    DmcFirmware: PChar;
    DmcFallbackFirmware: PChar;
    GucFirmware: PChar;
    HucFirmware: PChar;
  end;

  { The south bridge (PCH) beside the GPU (display/intel_pch.c): its ISA
    bridge's device ID masked with FF80h names the family. }
  TIntelSouthBridge = (IntelSouthBridgeUnknown, IntelSouthBridgeTigerPoint, IntelSouthBridgeAlderPoint,
    IntelSouthBridgeOther);

{ The platform of an Intel display controller's device ID; False when the
  driver does not know it. }
function FindIntelPlatform(DeviceId: Word; out Facts: TIntelPlatformFacts): Boolean;
{ The family of a south bridge's device ID. }
function SouthBridgeOfDeviceId(DeviceId: Word): TIntelSouthBridge;
function SouthBridgeName(SouthBridge: TIntelSouthBridge): PChar;

implementation

const
  SouthBridgeFamilyMask = $FF80;
  TigerPointFamilies: array[0..2] of Word = ($A080, $4380, $4B00);
  AlderPointFamilies: array[0..3] of Word = ($7A80, $5180, $7A00, $5480);

const
  TigerLakeGt1Ids: array[0..2] of Word = ($9A60, $9A68, $9A70);
  TigerLakeGt2Ids: array[0..7] of Word = ($9A40, $9A49, $9A59, $9A78, $9AC0, $9AC9, $9AD9, $9AF8);
  AlderLakePIds: array[0..17] of Word = ($46A0, $46A1, $46A2, $46A3, $46A6, $46A8, $46AA, $462A, $4626,
    $4628, $46B0, $46B1, $46B2, $46B3, $46C0, $46C1, $46C2, $46C3);
  AlderLakeNIds: array[0..4] of Word = ($46D0, $46D1, $46D2, $46D3, $46D4);
  RaptorLakePIds: array[0..4] of Word = ($A720, $A7A0, $A7A8, $A7AA, $A7AB);
  RaptorLakeUIds: array[0..4] of Word = ($A721, $A7A1, $A7A9, $A7AC, $A7AD);
  { INTEL_BXT_IDS (5A84 HD Graphics 505, 5A85 HD Graphics 500) and
    INTEL_GLK_IDS. }
  BroxtonIds: array[0..4] of Word = ($0A84, $1A84, $1A85, $5A84, $5A85);
  GeminiLakeIds: array[0..1] of Word = ($3184, $3185);
  { intel_dmc.c. }
  Display12DmcMaximumBytes = $6000;
  Display13DmcMaximumBytes = $20000;
  GeminiLakeDmcMaximumBytes = $4000;
  BroxtonDmcMaximumBytes = $3000;

function Listed(DeviceId: Word; const Ids: array of Word): Boolean;
var
  Index: LongInt;
begin
  for Index := Low(Ids) to High(Ids) do
    if Ids[Index] = DeviceId then
      Exit(True);
  Result := False;
end;

procedure DescribeAlderLake(Platform: TIntelPlatform; Name: PChar; out Facts: TIntelPlatformFacts);
begin
  Facts.Platform := Platform;
  Facts.Name := Name;
  Facts.GraphicsVersion := 12;
  Facts.DisplayVersion := 13;
  Facts.GtLevel := 2;
  Facts.HasLlc := True;
  Facts.IsGen9LowPower := False;
  Facts.HasEdpTranscoder := False;
  Facts.PipeCount := 4;
  Facts.PortMask := $1FF;
  Facts.DmcMaximumBytes := Display13DmcMaximumBytes;
  Facts.HasDisplayPageTable := True;
  Facts.DmcFirmware := 'i915/adlp_dmc.bin';
  Facts.DmcFallbackFirmware := 'i915/adlp_dmc_ver2_16.bin';
  Facts.GucFirmware := 'i915/adlp_guc_70.bin';
  Facts.HucFirmware := 'i915/tgl_huc.bin';
end;

{ GEN9_LP_FEATURES with GEN9_LP_DISPLAY: graphics 9, display 9 (BXT) or
  10 (GLK); GuC and HuC not loaded (enable_guc defaults to 0 before
  Gen11). }
procedure DescribeGen9LowPower(Platform: TIntelPlatform; Name: PChar; out Facts: TIntelPlatformFacts);
begin
  Facts.Platform := Platform;
  Facts.Name := Name;
  Facts.GraphicsVersion := 9;
  Facts.GtLevel := 0;
  Facts.HasLlc := False;
  Facts.IsGen9LowPower := True;
  Facts.HasEdpTranscoder := True;
  Facts.PipeCount := 3;
  Facts.PortMask := $7;
  Facts.HasDisplayPageTable := False;
  Facts.DmcFallbackFirmware := nil;
  Facts.GucFirmware := nil;
  Facts.HucFirmware := nil;
  if Platform = IntelPlatformGeminiLake then
  begin
    Facts.DisplayVersion := 10;
    Facts.DmcFirmware := 'i915/glk_dmc_ver1_04.bin';
    Facts.DmcMaximumBytes := GeminiLakeDmcMaximumBytes;
  end
  else
  begin
    Facts.DisplayVersion := 9;
    Facts.DmcFirmware := 'i915/bxt_dmc_ver1_07.bin';
    Facts.DmcMaximumBytes := BroxtonDmcMaximumBytes;
  end;
end;

function FindIntelPlatform(DeviceId: Word; out Facts: TIntelPlatformFacts): Boolean;
begin
  Result := True;
  if Listed(DeviceId, TigerLakeGt1Ids) or Listed(DeviceId, TigerLakeGt2Ids) then
  begin
    Facts.Platform := IntelPlatformTigerLake;
    Facts.Name := 'Tiger Lake';
    Facts.GraphicsVersion := 12;
    Facts.DisplayVersion := 12;
    if Listed(DeviceId, TigerLakeGt1Ids) then
      Facts.GtLevel := 1
    else
      Facts.GtLevel := 2;
    Facts.HasLlc := True;
    Facts.IsGen9LowPower := False;
    Facts.HasEdpTranscoder := False;
    Facts.PipeCount := 4;
    Facts.PortMask := $1FF;
    Facts.DmcMaximumBytes := Display12DmcMaximumBytes;
    Facts.HasDisplayPageTable := False;
    Facts.DmcFirmware := 'i915/tgl_dmc_ver2_12.bin';
    Facts.DmcFallbackFirmware := nil;
    Facts.GucFirmware := 'i915/tgl_guc_70.bin';
    Facts.HucFirmware := 'i915/tgl_huc.bin';
  end
  else if Listed(DeviceId, AlderLakePIds) then
    DescribeAlderLake(IntelPlatformAlderLakeP, 'Alder Lake-P', Facts)
  else if Listed(DeviceId, AlderLakeNIds) then
    DescribeAlderLake(IntelPlatformAlderLakeN, 'Alder Lake-N', Facts)
  else if Listed(DeviceId, RaptorLakePIds) then
    DescribeAlderLake(IntelPlatformRaptorLakeP, 'Raptor Lake-P', Facts)
  else if Listed(DeviceId, RaptorLakeUIds) then
    DescribeAlderLake(IntelPlatformRaptorLakeU, 'Raptor Lake-U', Facts)
  else if Listed(DeviceId, BroxtonIds) then
    DescribeGen9LowPower(IntelPlatformBroxton, 'Broxton (Apollo Lake)', Facts)
  else if Listed(DeviceId, GeminiLakeIds) then
    DescribeGen9LowPower(IntelPlatformGeminiLake, 'Gemini Lake', Facts)
  else
  begin
    Facts.Platform := IntelPlatformNone;
    Facts.Name := nil;
    Facts.GraphicsVersion := 0;
    Facts.DisplayVersion := 0;
    Facts.GtLevel := 0;
    Facts.HasLlc := False;
    Facts.IsGen9LowPower := False;
    Facts.HasEdpTranscoder := False;
    Facts.PipeCount := 0;
    Facts.PortMask := 0;
    Facts.DmcMaximumBytes := 0;
    Facts.HasDisplayPageTable := False;
    Facts.DmcFirmware := nil;
    Facts.DmcFallbackFirmware := nil;
    Facts.GucFirmware := nil;
    Facts.HucFirmware := nil;
    Result := False;
  end;
end;

function SouthBridgeOfDeviceId(DeviceId: Word): TIntelSouthBridge;
var
  Family: Word;
begin
  Family := DeviceId and SouthBridgeFamilyMask;
  if Listed(Family, TigerPointFamilies) then
    Result := IntelSouthBridgeTigerPoint
  else if Listed(Family, AlderPointFamilies) then
    Result := IntelSouthBridgeAlderPoint
  else
    Result := IntelSouthBridgeOther;
end;

function SouthBridgeName(SouthBridge: TIntelSouthBridge): PChar;
begin
  case SouthBridge of
    IntelSouthBridgeTigerPoint: Result := 'Tiger Point';
    IntelSouthBridgeAlderPoint: Result := 'Alder Point';
    IntelSouthBridgeOther: Result := 'another';
  else
    Result := 'none found';
  end;
end;

end.
